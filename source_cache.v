module vcss

// SourceCache caches parsed source indexes for module files. Entries are
// invalidated by the provider's SourceSig. It is not thread-safe.
pub struct SourceCache {
mut:
	entries map[string]SourceCacheEntry
}

struct SourceCacheEntry {
	signature SourceSig
	index     SourceIndex
}

// new_source_cache creates an empty source index cache.
pub fn new_source_cache() SourceCache {
	return SourceCache{
		entries: map[string]SourceCacheEntry{}
	}
}

// load returns the cached index for path, parsing it on a miss. It reads from
// disk; long-lived sessions should use load_with and pass their provider.
pub fn (mut c SourceCache) load(path string) ?SourceIndex {
	fs := new_disk_provider()
	return c.load_with(path, fs)
}

// load_with returns the cached index for path through a source provider.
pub fn (mut c SourceCache) load_with(path string, fs SourceProvider) ?SourceIndex {
	if size := fs.size(path) {
		if size > max_source_bytes {
			return none
		}
	}
	key := canonical_path(path, fs.is_virtual())
	signature := fs.sig(path)
	if signature.is_missing() {
		c.entries.delete(key)
		return none
	}
	if entry := c.entries[key] {
		if entry.signature.same_content(signature) {
			return entry.index
		}
		c.entries.delete(key)
	}
	source := fs.load(path) or { return none }
	index := source_index(source.text, path)
	c.entries[key] = SourceCacheEntry{
		signature: source.sig
		index:     index
	}
	return index
}

// remove drops one cached entry using disk path canonicalisation.
pub fn (mut c SourceCache) remove(path string) {
	c.remove_with(path, new_disk_provider())
}

// remove_with drops one cached entry using the provider's path rules.
pub fn (mut c SourceCache) remove_with(path string, fs SourceProvider) {
	c.entries.delete(canonical_path(path, fs.is_virtual()))
}

// clear drops every cached entry.
pub fn (mut c SourceCache) clear() {
	c.entries.clear()
}
