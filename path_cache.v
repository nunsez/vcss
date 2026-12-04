module vcss

import os
import sync

// PathCache memoises canonical filesystem paths. Workspace tooling visits the
// same files on every request; resolving a path with os.exists/os.real_path
// each time dominates a large scan.
const max_path_cache_entries = 4096

@[heap]
pub struct PathCache {
mut:
	keys        map[string]string
	order       []string
	max_entries int
	mutex       sync.Mutex
}

// new_path_cache creates an empty path cache.
pub fn new_path_cache() &PathCache {
	return &PathCache{
		keys:        map[string]string{}
		max_entries: max_path_cache_entries
	}
}

// key returns the canonical path for path, computing it once. The cache is
// safe for concurrent readers; correctness does not depend on a hit.
pub fn (mut c PathCache) key(path string) string {
	norm := os.norm_path(os.abs_path(path))
	c.mutex.lock()
	cached := c.keys[norm] or { '' }
	c.mutex.unlock()
	if cached != '' {
		return cached
	}
	key := canonical_path(norm, false)
	c.mutex.lock()
	defer {
		c.mutex.unlock()
	}
	if cached_now := c.keys[norm] {
		return cached_now
	}
	c.keys[norm] = key
	c.order << norm
	limit := if c.max_entries > 0 { c.max_entries } else { max_path_cache_entries }
	for c.order.len > limit {
		oldest := c.order[0]
		c.order.delete(0)
		c.keys.delete(oldest)
	}
	return key
}

// invalidate drops one path. Callers that observe a filesystem change use it
// when a path may now resolve to a different target.
pub fn (mut c PathCache) invalidate(path string) {
	norm := os.norm_path(os.abs_path(path))
	c.mutex.lock()
	defer {
		c.mutex.unlock()
	}
	c.keys.delete(norm)
	cache_order_remove(mut c.order, norm)
}

// clear drops every cached path.
pub fn (mut c PathCache) clear() {
	c.mutex.lock()
	defer {
		c.mutex.unlock()
	}
	c.keys.clear()
	c.order.clear()
}
