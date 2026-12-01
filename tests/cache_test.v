module tests

import os
import vcss

fn test_module_cache_preserves_map_order() {
	dir := os.join_path(os.temp_dir(), 'vcss-map-order-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'lib.vcss'),
		'$m: {a: 1, b: 2} !default;\n.lib { @each $k, $v in $m { #{$k}: $v; } }\n') or {
		panic(err.msg())
	}
	one := os.join_path(dir, 'one.vcss')
	two := os.join_path(dir, 'two.vcss')
	os.write_file(one, '@use "lib.vcss" with ($m: {a: 1, b: 2});\n') or { panic(err.msg()) }
	os.write_file(two, '@use "lib.vcss" with ($m: {b: 2, a: 1});\n') or { panic(err.msg()) }
	cache := vcss.new_module_cache()
	first := vcss.compile_file_result(one, cache: cache) or { panic(err.msg()) }
	second := vcss.compile_file_result(two, cache: cache) or { panic(err.msg()) }
	assert first.css.contains('a: 1; b: 2;')
	assert second.css.contains('b: 2; a: 1;')
}
