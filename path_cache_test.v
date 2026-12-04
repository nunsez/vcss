module vcss

fn test_path_cache_is_bounded() {
	mut cache := new_path_cache()
	for i in 0 .. max_path_cache_entries + 100 {
		cache.key('/tmp/vcss-path-cache-${i}')
	}
	assert cache.keys.len == max_path_cache_entries
	assert cache.order.len == max_path_cache_entries
	cache.invalidate('/tmp/vcss-path-cache-${max_path_cache_entries + 99}')
	assert cache.keys.len == max_path_cache_entries - 1
	assert cache.order.len == max_path_cache_entries - 1
	cache.clear()
	assert cache.keys.len == 0
	assert cache.order.len == 0
}
