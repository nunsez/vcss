module vcss

import os
import sync

// PathCache memoises canonical filesystem paths. Workspace tooling visits the
// same files on every request; resolving a path with os.exists/os.real_path
// each time dominates a large scan.
@[heap]
pub struct PathCache {
mut:
	keys  map[string]string
	mutex sync.Mutex
}

// new_path_cache creates an empty path cache.
pub fn new_path_cache() &PathCache {
	return &PathCache{
		keys: map[string]string{}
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
	c.keys[norm] = key
	c.mutex.unlock()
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
}

// clear drops every cached path.
pub fn (mut c PathCache) clear() {
	c.mutex.lock()
	defer {
		c.mutex.unlock()
	}
	c.keys.clear()
}
