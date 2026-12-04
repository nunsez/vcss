module vcss

import os
import sync

// SigOrigin records where a source signature came from. Tooling (CI,
// editor integrations) uses it to tell an unsaved buffer from a file on disk;
// the compiler itself only compares signatures for equality.
pub enum SigOrigin {
	missing
	disk
	overlay
}

// SourceSig is a content signature plus its provenance. `hash` is the only
// field that matters for change detection (see same_content); `mtime` and
// `size` are carried for tools that want cheap metadata without re-hashing.
pub struct SourceSig {
pub:
	origin SigOrigin
	hash   string
	mtime  i64
	size   i64
}

// missing_sig is the signature of a path a provider does not serve.
pub const missing_sig = SourceSig{
	origin: .missing
}

// is_missing reports whether the provider does not serve this path.
pub fn (s SourceSig) is_missing() bool {
	return s.origin == .missing
}

// same_content reports whether two signatures describe the same bytes. Caches
// reuse entries when this is true: `mtime` and `size` are heuristics that may
// change without an edit (touch, copy, checkout), while `hash` is authoritative.
pub fn (s SourceSig) same_content(other SourceSig) bool {
	if s.is_missing() || other.is_missing() {
		return false
	}
	return s.hash == other.hash
}

// str returns a stable textual form:
// `missing`, `disk:<hash>:<mtime>:<size>` or `overlay:<hash>`. The format is
// part of the public contract: tools may use it
// as a cache key or compare it across processes.
pub fn (s SourceSig) str() string {
	return match s.origin {
		.missing { 'missing' }
		.disk { 'disk:${s.hash}:${s.mtime}:${s.size}' }
		.overlay { 'overlay:${s.hash}' }
	}
}

// Source is one file read through a SourceProvider.
pub struct Source {
pub:
	path string
	text string
	sig  SourceSig
}

// SourceProvider is the only way the compiler reads files. A long-lived
// session can replace the disk with an overlay of unsaved editor buffers, or
// with a fully virtual tree. Methods do not take a mutable receiver, so one
// provider can be shared by several compilers and goroutines; implementations
// that mutate internal state must synchronize it themselves. CachedProvider and
// Overlay do so with a mutex.
//
// `is_virtual` tells the compiler whether the provider serves content that
// does not exist on the local filesystem. When it returns true the compiler
// never touches the filesystem: roots are compared as strings and paths are
// normalised without realpath/stat.
pub interface SourceProvider {
	load(path string) ?Source
	sig(path string) SourceSig
	// size returns the byte length without reading the content when the
	// provider can determine it. Callers use it to enforce max_source_bytes
	// before allocating a potentially huge file.
	size(path string) ?i64
	invalidate(path string)
	clear()
	is_virtual() bool
	// revision changes whenever the provider's visible content can change
	// without an explicit invalidate call. CachedProvider uses it to drop
	// stale signatures when an overlay is updated.
	revision() int
}

// ProviderChanges describes the paths a provider changed since the last call.
// `all` is set by a full clear, where per-path invalidation is not enough.
pub struct ProviderChanges {
pub:
	paths []string
	all   bool
}

// ChangeTrackingProvider is implemented by providers that can report which
// paths changed, so CachedProvider can invalidate selectively instead of
// dropping the whole signature cache on every edit.
pub interface ChangeTrackingProvider {
	take_changes() ProviderChanges
}

fn provider_changes(base SourceProvider) ProviderChanges {
	if base is ChangeTrackingProvider {
		return base.take_changes()
	}
	return ProviderChanges{}
}

// DiskProvider reads files from disk. It holds no state, so it can be shared
// freely; wrap it in CachedProvider to memoise signatures for a session.
pub struct DiskProvider {}

// new_disk_provider returns a provider that reads files from disk.
pub fn new_disk_provider() &DiskProvider {
	return &DiskProvider{}
}

// load reads a file and its signature in one pass.
pub fn (p &DiskProvider) load(path string) ?Source {
	if !os.is_file(path) {
		return none
	}
	st := os.stat(path) or { return none }
	if st.size > max_source_bytes {
		return none
	}
	text := os.read_file(path) or { return none }
	return Source{
		path: path
		text: text
		sig:  disk_sig(st, text)
	}
}

// size returns the on-disk size without reading the file.
pub fn (p &DiskProvider) size(path string) ?i64 {
	st := os.stat(path) or { return none }
	return st.size
}

// sig hashes the file on every call. Use CachedProvider to avoid re-hashing.
pub fn (p &DiskProvider) sig(path string) SourceSig {
	if !os.is_file(path) {
		return missing_sig
	}
	return file_signature(path)
}

// invalidate is a no-op: DiskProvider keeps no cached state.
pub fn (p &DiskProvider) invalidate(path string) {}

// clear is a no-op: DiskProvider keeps no cached state.
pub fn (p &DiskProvider) clear() {}

// is_virtual is false: content comes from the local filesystem.
pub fn (p &DiskProvider) is_virtual() bool {
	return false
}

// revision is always 0: disk content changes are reported through invalidate.
pub fn (p &DiskProvider) revision() int {
	return 0
}

// EmptyProvider provides no files. It is useful in tests and in tools that
// want to compile only an in-memory document.
pub struct EmptyProvider {}

// load never provides a file.
pub fn (p &EmptyProvider) load(path string) ?Source {
	return none
}

// sig always reports a missing file.
pub fn (p &EmptyProvider) sig(path string) SourceSig {
	return missing_sig
}

// size never provides a file.
pub fn (p &EmptyProvider) size(path string) ?i64 {
	return none
}

// invalidate is a no-op for an empty provider.
pub fn (p &EmptyProvider) invalidate(path string) {}

// clear is a no-op for an empty provider.
pub fn (p &EmptyProvider) clear() {}

// is_virtual is true: an empty provider serves no filesystem content.
pub fn (p &EmptyProvider) is_virtual() bool {
	return true
}

// revision is always 0: an empty provider never changes.
pub fn (p &EmptyProvider) revision() int {
	return 0
}

// SigCache memoises provider signatures for one session. Its mutex makes the
// cache safe to share between readers even though the SourceProvider interface
// deliberately has non-mut methods.
@[heap]
pub struct SigCache {
mut:
	entries map[string]SourceSig
	order   []string
	mutex   sync.Mutex
}

// new_sig_cache creates an empty signature cache.
pub fn new_sig_cache() &SigCache {
	return &SigCache{
		entries: map[string]SourceSig{}
		order:   []string{}
	}
}

// get returns the cached signature for path.
pub fn (mut c SigCache) get(path string) ?SourceSig {
	c.mutex.lock()
	defer {
		c.mutex.unlock()
	}
	if sig := c.entries[os.norm_path(path)] {
		return sig
	}
	return none
}

// put stores the signature for path.
pub fn (mut c SigCache) put(path string, sig SourceSig) {
	c.mutex.lock()
	defer {
		c.mutex.unlock()
	}
	key := os.norm_path(path)
	if key !in c.entries {
		c.order << key
	}
	c.entries[key] = sig
	if c.order.len > max_sig_cache_entries {
		oldest := c.order[0]
		c.order.delete(0)
		c.entries.delete(oldest)
	}
}

// invalidate drops the cached signature for path.
pub fn (mut c SigCache) invalidate(path string) {
	c.mutex.lock()
	defer {
		c.mutex.unlock()
	}
	key := os.norm_path(path)
	cache_order_remove(mut c.order, key)
	c.entries.delete(key)
}

// clear drops every cached signature.
pub fn (mut c SigCache) clear() {
	c.mutex.lock()
	defer {
		c.mutex.unlock()
	}
	c.entries.clear()
	c.order.clear()
}

// len returns the number of cached signatures.
pub fn (mut c SigCache) len() int {
	c.mutex.lock()
	defer {
		c.mutex.unlock()
	}
	return c.entries.len
}

@[heap]
struct CachedState {
mut:
	last_revision int
	mutex         sync.Mutex
}

fn (mut s CachedState) set_revision(revision int) {
	s.last_revision = revision
}

// CachedProvider memoises signatures of a base provider. Mutable state lives
// behind pointers, so the SourceProvider interface can keep non-mut methods
// while the cache remains safe for concurrent readers.
pub struct CachedProvider {
pub:
	base  SourceProvider
	cache &SigCache
mut:
	state &CachedState
}

// new_cached_provider wraps base with an explicit signature cache.
pub fn new_cached_provider(base SourceProvider, cache &SigCache) &CachedProvider {
	return &CachedProvider{
		base:  base
		cache: cache
		state: &CachedState{
			last_revision: base.revision()
		}
	}
}

// cached_provider wraps base with a fresh signature cache.
pub fn cached_provider(base SourceProvider) &CachedProvider {
	return new_cached_provider(base, new_sig_cache())
}

// refresh clears the cache when the base provider's revision changed. It does
// not hold the state mutex while the base provider does I/O.
fn (p &CachedProvider) refresh() {
	rev := p.base.revision()
	p.state.mutex.lock()
	defer {
		p.state.mutex.unlock()
	}
	if rev == p.state.last_revision {
		return
	}
	changes := provider_changes(p.base)
	if changes.all || changes.paths.len == 0 {
		p.cache.clear()
	} else {
		for path in changes.paths {
			p.cache.invalidate(p.key(path))
		}
	}
	p.state.set_revision(rev)
}

// key normalises path into the key handed to the base provider and the
// signature cache. A virtual provider serves logical slash-separated names, so
// its keys must not pick up the host platform's separator.
fn (p &CachedProvider) key(path string) string {
	if p.base.is_virtual() {
		return norm_virtual_path(path)
	}
	return canonical_path(path, false)
}

// load reads through the base provider and refreshes the cached signature.
pub fn (p &CachedProvider) load(path string) ?Source {
	p.refresh()
	key := p.key(path)
	src := p.base.load(key) or { return none }
	p.cache.put(key, src.sig)
	return src
}

// load_key is load for a key that is already canonical.
pub fn (p &CachedProvider) load_key(key string) ?Source {
	p.refresh()
	src := p.base.load(key) or { return none }
	p.cache.put(key, src.sig)
	return src
}

// sig returns the memoised signature or hashes the base provider on a miss.
pub fn (p &CachedProvider) sig(path string) SourceSig {
	p.refresh()
	return p.sig_key(p.key(path))
}

// sig_key is sig for a key that is already canonical.
pub fn (p &CachedProvider) sig_key(key string) SourceSig {
	p.refresh()
	if sig := p.cache.get(key) {
		return sig
	}
	sig := p.base.sig(key)
	p.cache.put(key, sig)
	return sig
}

// size delegates to the base provider.
pub fn (p &CachedProvider) size(path string) ?i64 {
	return p.base.size(p.key(path))
}

// size_key is size for a key that is already canonical.
pub fn (p &CachedProvider) size_key(key string) ?i64 {
	return p.base.size(key)
}

// clear drops every memoised signature and clears the base provider.
pub fn (p &CachedProvider) clear() {
	p.cache.clear()
	p.base.clear()
	rev := p.base.revision()
	p.state.mutex.lock()
	defer {
		p.state.mutex.unlock()
	}
	p.state.set_revision(rev)
}

// invalidate drops the cached signature and forwards to the base provider.
pub fn (p &CachedProvider) invalidate(path string) {
	key := p.key(path)
	p.cache.invalidate(key)
	p.base.invalidate(key)
	rev := p.base.revision()
	p.state.mutex.lock()
	defer {
		p.state.mutex.unlock()
	}
	p.state.set_revision(rev)
}

// is_virtual delegates to the base provider.
pub fn (p &CachedProvider) is_virtual() bool {
	return p.base.is_virtual()
}

// revision delegates to the base provider.
pub fn (p &CachedProvider) revision() int {
	return p.base.revision()
}

// take_changes delegates to the base provider when it supports change tracking.
pub fn (p &CachedProvider) take_changes() ProviderChanges {
	return provider_changes(p.base)
}

@[heap]
struct OverlayState {
mut:
	files    map[string]Source
	changes  map[string]bool
	all      bool
	mutex    sync.Mutex
	revision int
}

fn (mut s OverlayState) get(key string) ?Source {
	s.mutex.lock()
	defer {
		s.mutex.unlock()
	}
	if src := s.files[key] {
		return src
	}
	return none
}

fn (mut s OverlayState) put(key string, src Source) {
	s.mutex.lock()
	defer {
		s.mutex.unlock()
	}
	if existing := s.files[key] {
		if existing.text == src.text {
			return
		}
	}
	s.files[key] = src
	s.changes[key] = true
	s.revision++
}

fn (mut s OverlayState) remove(key string) {
	s.mutex.lock()
	defer {
		s.mutex.unlock()
	}
	s.files.delete(key)
	s.changes[key] = true
	s.revision++
}

fn (mut s OverlayState) clear_all() {
	s.mutex.lock()
	defer {
		s.mutex.unlock()
	}
	s.files.clear()
	s.changes.clear()
	s.all = true
	s.revision++
}

fn (mut s OverlayState) take_changes() ProviderChanges {
	s.mutex.lock()
	defer {
		s.mutex.unlock()
	}
	mut paths := []string{cap: s.changes.len}
	for path, _ in s.changes {
		paths << path
	}
	changes := ProviderChanges{
		paths: paths
		all:   s.all
	}
	s.changes.clear()
	s.all = false
	return changes
}

fn (mut s OverlayState) current_revision() int {
	s.mutex.lock()
	defer {
		s.mutex.unlock()
	}
	return s.revision
}

// Overlay serves unsaved editor buffers first and falls back to a base
// provider. The compiler always sees the same text for a path, whether it is
// opened, changed, or loaded through @use.
pub struct Overlay {
pub:
	base  SourceProvider
	state &OverlayState
}

// new_overlay wraps a provider with unsaved editor buffers.
pub fn new_overlay(base SourceProvider) &Overlay {
	return &Overlay{
		base:  base
		state: &OverlayState{
			files:   map[string]Source{}
			changes: map[string]bool{}
		}
	}
}

fn (o &Overlay) key(path string) string {
	// Match the compiler's path canonicalisation. A disk-backed overlay must
	// key symlinked editor buffers by real path; a virtual tree keeps plain
	// normalised strings.
	return canonical_path(path, o.base.is_virtual())
}

// file_by_key returns an overlay buffer by its already canonical key.
fn (o &Overlay) file_by_key(key string) ?Source {
	return o.state.get(key)
}

// contains reports whether path has an unsaved buffer.
pub fn (o &Overlay) contains(path string) bool {
	return o.file_by_key(o.key(path)) != none
}

// set stores an unsaved buffer for path.
pub fn (mut o Overlay) set(path string, text string) {
	key := o.key(path)
	o.state.put(key, Source{
		path: key
		text: text
		sig:  SourceSig{
			origin: .overlay
			hash:   text.hash().str()
			size:   text.len
		}
	})
}

// remove drops an unsaved buffer and invalidates the base provider.
pub fn (mut o Overlay) remove(path string) {
	key := o.key(path)
	o.state.remove(key)
	o.base.invalidate(key)
}

// load serves the overlay first, then the base provider.
pub fn (o &Overlay) load(path string) ?Source {
	key := o.key(path)
	if src := o.file_by_key(key) {
		return src
	}
	return o.base.load(key)
}

// sig returns the overlay signature or the base signature.
pub fn (o &Overlay) sig(path string) SourceSig {
	key := o.key(path)
	if src := o.file_by_key(key) {
		return src.sig
	}
	return o.base.sig(key)
}

// size returns the overlay buffer length or the base provider size.
pub fn (o &Overlay) size(path string) ?i64 {
	key := o.key(path)
	if src := o.file_by_key(key) {
		return src.text.len
	}
	return o.base.size(key)
}

// invalidate drops cached base-provider state for path but keeps any unsaved
// buffer. Use remove() when the editor closes a document.
pub fn (o &Overlay) invalidate(path string) {
	o.base.invalidate(o.key(path))
}

// clear drops cached base-provider state but keeps every unsaved buffer. Use
// remove_all() when the editor closes the whole workspace.
pub fn (o &Overlay) clear() {
	o.base.clear()
}

// remove_all drops every unsaved buffer and clears the base provider.
pub fn (mut o Overlay) remove_all() {
	o.state.clear_all()
	o.base.clear()
}

// is_virtual delegates to the base provider.
pub fn (o &Overlay) is_virtual() bool {
	return o.base.is_virtual()
}

// revision changes whenever an overlay buffer is added, removed or cleared.
pub fn (o &Overlay) revision() int {
	return o.state.current_revision()
}

// take_changes returns and clears the paths changed since the last call.
pub fn (o &Overlay) take_changes() ProviderChanges {
	return o.state.take_changes()
}

fn provider_or_disk(fs ?SourceProvider) SourceProvider {
	if provider := fs {
		if provider is &CachedProvider {
			return provider
		}
		return cached_provider(provider)
	}
	// One-shot compiles still read many dependency signatures (module cache
	// revalidation). Memoise them for the duration of the compile; the cache is
	// per call and is never shared between compilations.
	return cached_provider(new_disk_provider())
}

// options_virtual reports whether opts selects a provider that serves no
// filesystem content. A nil provider means the disk.
fn options_virtual(opts CompileOptions) bool {
	if fs := opts.fs {
		return fs.is_virtual()
	}
	return false
}
