module vcss

// IndexCache caches parsed source indexes for module files. Entries are
// invalidated by the provider's SourceSig. It is an implementation detail of
// Compiler and is not thread-safe.
struct IndexCache {
mut:
	entries map[string]IndexCacheEntry
	order   []string
}

struct IndexCacheEntry {
	signature SourceSig
	index     SourceIndex
}

fn new_index_cache() IndexCache {
	return IndexCache{
		entries: map[string]IndexCacheEntry{}
		order:   []string{}
	}
}

fn (mut c IndexCache) load_with(path string, fs SourceProvider) ?SourceIndex {
	if size := fs.size(path) {
		if size > max_source_bytes {
			return none
		}
	}
	key := canonical_path(path, fs.is_virtual())
	if entry := c.entries[key] {
		signature := fs.sig(path)
		if signature.is_missing() {
			c.remove_key(key)
			return none
		}
		if entry.signature.same_content(signature) {
			return entry.index
		}
		c.remove_key(key)
	}
	source := fs.load(path) or { return none }
	index := source_index(source.text, path)
	c.entries[key] = IndexCacheEntry{
		signature: source.sig
		index:     index
	}
	c.order << key
	if c.order.len > max_index_cache_entries {
		oldest := c.order[0]
		c.order.delete(0)
		c.remove_key(oldest)
	}
	return index
}

fn (mut c IndexCache) remove_key(key string) {
	cache_order_remove(mut c.order, key)
	c.entries.delete(key)
}

fn (mut c IndexCache) remove_with(path string, fs SourceProvider) {
	c.remove_key(canonical_path(path, fs.is_virtual()))
}

fn (mut c IndexCache) clear() {
	c.entries.clear()
	c.order.clear()
}
