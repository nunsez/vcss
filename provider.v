module vcss

import os

// Source is one file read through a SourceProvider. `sig` is an opaque change
// detector: the module cache compares it before reusing a cached module.
pub struct Source {
pub:
	path string
	text string
	sig  string
}

// SourceProvider is the only way the compiler reads files. A long-lived
// session can replace the disk with an overlay of unsaved editor buffers.
// Implementations are not required to be thread-safe.
pub interface SourceProvider {
mut:
	load(path string) ?Source
	sig(path string) string
	invalidate(path string)
}

// DiskProvider reads files from disk and caches their signatures. Call
// invalidate after an external change (save, watcher event, didSave).
pub struct DiskProvider {
mut:
	sigs map[string]string
}

// new_disk_provider returns a provider that reads files from disk.
pub fn new_disk_provider() &DiskProvider {
	return &DiskProvider{
		sigs: map[string]string{}
	}
}

// load reads a file and caches its signature.
pub fn (mut p DiskProvider) load(path string) ?Source {
	sig := p.sig(path)
	if sig == 'missing' {
		return none
	}
	text := os.read_file(path) or { return none }
	return Source{
		path: path
		text: text
		sig:  sig
	}
}

// sig returns the cached signature, hashing the file on a miss.
pub fn (mut p DiskProvider) sig(path string) string {
	key := os.norm_path(path)
	if sig := p.sigs[key] {
		return sig
	}
	sig := file_signature(path)
	p.sigs[key] = sig
	return sig
}

// invalidate drops the cached signature for path.
pub fn (mut p DiskProvider) invalidate(path string) {
	p.sigs.delete(os.norm_path(path))
}

// EmptyProvider provides no files. It is useful in tests and in tools that
// want to compile only an in-memory document.
pub struct EmptyProvider {}

// load never provides a file.
pub fn (mut p EmptyProvider) load(path string) ?Source {
	return none
}

// sig always reports a missing file.
pub fn (mut p EmptyProvider) sig(path string) string {
	return 'missing'
}

// invalidate is a no-op for an empty provider.
pub fn (mut p EmptyProvider) invalidate(path string) {}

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

// set stores an unsaved buffer for path.
pub fn (mut o Overlay) set(path string, text string) {
	key := os.norm_path(path)
	o.files[key] = Source{
		path: key
		text: text
		sig:  'overlay:${text.hash()}'
	}
}

// remove drops an unsaved buffer and invalidates the base provider.
pub fn (mut o Overlay) remove(path string) {
	key := os.norm_path(path)
	o.files.delete(key)
	o.base.invalidate(key)
}

// load serves the overlay first, then the base provider.
pub fn (mut o Overlay) load(path string) ?Source {
	key := os.norm_path(path)
	if src := o.files[key] {
		return src
	}
	return o.base.load(key)
}

// sig returns the overlay signature or the base signature.
pub fn (mut o Overlay) sig(path string) string {
	key := os.norm_path(path)
	if src := o.files[key] {
		return src.sig
	}
	return o.base.sig(key)
}

// invalidate drops the overlay entry and forwards to the base provider.
pub fn (mut o Overlay) invalidate(path string) {
	key := os.norm_path(path)
	o.files.delete(key)
	o.base.invalidate(key)
}

fn provider_or_disk(fs ?SourceProvider) SourceProvider {
	return fs or { new_disk_provider() }
}
