module vcss

import os

// SigOrigin records where a source signature came from. Tooling (watch, CI,
// editor integrations) uses it to tell an unsaved buffer from a file on disk;
// the compiler itself only compares signatures for equality.
pub enum SigOrigin {
	missing
	disk
	overlay
	virtual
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
// `missing`, `disk:<hash>:<mtime>:<size>`, `overlay:<hash>` or
// `virtual:<hash>`. The format is part of the public contract: tools may use it
// as a cache key or compare it across processes.
pub fn (s SourceSig) str() string {
	return match s.origin {
		.missing { 'missing' }
		.disk { 'disk:${s.hash}:${s.mtime}:${s.size}' }
		.overlay { 'overlay:${s.hash}' }
		.virtual { 'virtual:${s.hash}' }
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
// provider can be shared by several compilers and goroutines as long as the
// implementation is itself safe to share; see SigCache for memoisation.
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
	st := os.stat(path) or { return none }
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

// SigCache memoises provider signatures for one session. It is not
// thread-safe: give each worker its own cache. Invalidate a path after an
// external change, exactly like a DiskProvider without a cache would require.
@[heap]
pub struct SigCache {
mut:
	entries map[string]SourceSig
}

// new_sig_cache creates an empty signature cache.
pub fn new_sig_cache() &SigCache {
	return &SigCache{
		entries: map[string]SourceSig{}
	}
}

// get returns the cached signature for path.
pub fn (mut c SigCache) get(path string) ?SourceSig {
	if sig := c.entries[os.norm_path(path)] {
		return sig
	}
	return none
}

// put stores the signature for path.
pub fn (mut c SigCache) put(path string, sig SourceSig) {
	c.entries[os.norm_path(path)] = sig
}

// invalidate drops the cached signature for path.
pub fn (mut c SigCache) invalidate(path string) {
	c.entries.delete(os.norm_path(path))
}

// clear drops every cached signature.
pub fn (mut c SigCache) clear() {
	c.entries.clear()
}

// len returns the number of cached signatures.
pub fn (c &SigCache) len() int {
	return c.entries.len
}

// CachedProvider memoises signatures of a base provider. The cache is a
// pointer field, so `sig` stays a non-mut interface method while still
// populating the cache; the compiler is the only writer.
pub struct CachedProvider {
pub:
	base  SourceProvider
	cache &SigCache
}

// new_cached_provider wraps base with an explicit signature cache.
pub fn new_cached_provider(base SourceProvider, cache &SigCache) &CachedProvider {
	return &CachedProvider{
		base:  base
		cache: cache
	}
}

// cached_provider wraps base with a fresh signature cache.
pub fn cached_provider(base SourceProvider) &CachedProvider {
	return new_cached_provider(base, new_sig_cache())
}

// load reads through the base provider and refreshes the cached signature.
pub fn (p &CachedProvider) load(path string) ?Source {
	key := os.norm_path(path)
	src := p.base.load(key) or { return none }
	p.cache.put(key, src.sig)
	return src
}

// sig returns the memoised signature or hashes the base provider on a miss.
pub fn (p &CachedProvider) sig(path string) SourceSig {
	key := os.norm_path(path)
	if sig := p.cache.get(key) {
		return sig
	}
	sig := p.base.sig(key)
	p.cache.put(key, sig)
	return sig
}

// size delegates to the base provider.
pub fn (p &CachedProvider) size(path string) ?i64 {
	return p.base.size(os.norm_path(path))
}

// clear drops every memoised signature and clears the base provider.
pub fn (p &CachedProvider) clear() {
	p.cache.clear()
	p.base.clear()
}

// invalidate drops the cached signature and forwards to the base provider.
pub fn (p &CachedProvider) invalidate(path string) {
	key := os.norm_path(path)
	p.cache.invalidate(key)
	p.base.invalidate(key)
}

// is_virtual delegates to the base provider.
pub fn (p &CachedProvider) is_virtual() bool {
	return p.base.is_virtual()
}

// Overlay serves unsaved editor buffers first and falls back to a base
// provider. The compiler always sees the same text for a path, whether it is
// opened, changed, or loaded through @use.
pub struct Overlay {
pub mut:
	base  SourceProvider
	files map[string]Source
}

// new_overlay wraps a provider with unsaved editor buffers.
pub fn new_overlay(base SourceProvider) &Overlay {
	return &Overlay{
		base:  base
		files: map[string]Source{}
	}
}

fn (o &Overlay) key(path string) string {
	// Match the compiler's path canonicalisation. A disk-backed overlay must
	// key symlinked editor buffers by real path; a virtual tree keeps plain
	// normalised strings.
	return canonical_path(path, o.base.is_virtual())
}

// set stores an unsaved buffer for path.
pub fn (mut o Overlay) set(path string, text string) {
	key := o.key(path)
	o.files[key] = Source{
		path: key
		text: text
		sig:  SourceSig{
			origin: .overlay
			hash:   text.hash().str()
			size:   text.len
		}
	}
}

// remove drops an unsaved buffer and invalidates the base provider.
pub fn (mut o Overlay) remove(path string) {
	key := o.key(path)
	o.files.delete(key)
	o.base.invalidate(key)
}

// load serves the overlay first, then the base provider.
pub fn (o &Overlay) load(path string) ?Source {
	key := o.key(path)
	if src := o.files[key] {
		return src
	}
	return o.base.load(key)
}

// sig returns the overlay signature or the base signature.
pub fn (o &Overlay) sig(path string) SourceSig {
	key := o.key(path)
	if src := o.files[key] {
		return src.sig
	}
	return o.base.sig(key)
}

// size returns the overlay buffer length or the base provider size.
pub fn (o &Overlay) size(path string) ?i64 {
	key := o.key(path)
	if src := o.files[key] {
		return src.text.len
	}
	return o.base.size(key)
}

// invalidate drops the overlay entry and forwards to the base provider.
pub fn (o &Overlay) invalidate(path string) {
	key := os.norm_path(path)
	o.files.delete(key)
	o.base.invalidate(key)
}

// clear drops every unsaved buffer and clears the base provider.
pub fn (o &Overlay) clear() {
	o.files.clear()
	o.base.clear()
}

// is_virtual delegates to the base provider.
pub fn (o &Overlay) is_virtual() bool {
	return o.base.is_virtual()
}

fn provider_or_disk(fs ?SourceProvider) SourceProvider {
	if provider := fs {
		return provider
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
