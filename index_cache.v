module vcss

// IndexCache caches parsed source indexes for module files. Entries are
// invalidated by the provider's SourceSig. It is an implementation detail of
// Compiler and is not thread-safe.
struct IndexCache {
mut:
	entries map[string]IndexCacheEntry
}

struct IndexCacheEntry {
	signature SourceSig
	index     SourceIndex
}

fn new_index_cache() IndexCache {
	return IndexCache{
		entries: map[string]IndexCacheEntry{}
	}
}

fn (mut c IndexCache) load_with(path string, fs SourceProvider) ?SourceIndex {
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
	c.entries[key] = IndexCacheEntry{
		signature: source.sig
		index:     index
	}
	return index
}

fn (mut c IndexCache) remove_with(path string, fs SourceProvider) {
	c.entries.delete(canonical_path(path, fs.is_virtual()))
}

fn (mut c IndexCache) clear() {
	c.entries.clear()
}
