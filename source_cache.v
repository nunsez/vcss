module vcss

import os

// SourceCache caches parsed source indexes for module files. Entries are
// invalidated by file signature (mtime, size, inode and a short-lived content
// hash). It is not thread-safe.
pub struct SourceCache {
mut:
	entries map[string]SourceCacheEntry
}

struct SourceCacheEntry {
	signature string
	index     SourceIndex
}

// new_source_cache creates an empty source index cache.
pub fn new_source_cache() SourceCache {
	return SourceCache{
		entries: map[string]SourceCacheEntry{}
	}
}

// load returns the cached index for path, parsing it on a miss.
pub fn (mut c SourceCache) load(path string) ?SourceIndex {
	key := os.norm_path(path)
	signature := file_signature(path)
	if signature == 'missing' {
		c.entries.delete(key)
		return none
	}
	if entry := c.entries[key] {
		if entry.signature == signature {
			return entry.index
		}
		c.entries.delete(key)
	}
	src := os.read_file(path) or { return none }
	index := source_index(src, path)
	c.entries[key] = SourceCacheEntry{
		signature: signature
		index:     index
	}
	return index
}

// remove drops one cached entry.
pub fn (mut c SourceCache) remove(path string) {
	c.entries.delete(os.norm_path(path))
}

// clear drops every cached entry.
pub fn (mut c SourceCache) clear() {
	c.entries.clear()
}
