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
		'$m := (a: 1, b: 2);\n.lib { @each $k, $v in $m { #{$k}: $v; } }\n') or {
		panic(err.msg())
	}
	one := os.join_path(dir, 'one.vcss')
	two := os.join_path(dir, 'two.vcss')
	os.write_file(one, '@use "lib.vcss" with ($m: (a: 1, b: 2));\n') or { panic(err.msg()) }
	os.write_file(two, '@use "lib.vcss" with ($m: (b: 2, a: 1));\n') or { panic(err.msg()) }
	cache := vcss.new_module_cache()
	first := vcss.compile_file_result(one, cache: cache) or { panic(err.msg()) }
	second := vcss.compile_file_result(two, cache: cache) or { panic(err.msg()) }
	assert first.css.contains('a: 1;\n  b: 2;')
	assert second.css.contains('b: 2;\n  a: 1;')
}

fn test_module_cache_uses_aliases_for_transitive_imports() {
	dir := os.join_path(os.temp_dir(), 'vcss-alias-cache-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'a')) or { panic(err.msg()) }
	os.mkdir_all(os.join_path(dir, 'b')) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'a', 'x.vcss'), '.a { color: red; }\n') or {
		panic(err.msg())
	}
	os.write_file(os.join_path(dir, 'b', 'x.vcss'), '.b { color: blue; }\n') or {
		panic(err.msg())
	}
	os.write_file(os.join_path(dir, 'part.vcss'), '@use "tokens:x.vcss";\n') or {
		panic(err.msg())
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(main, '@use "part.vcss";\n') or { panic(err.msg()) }
	cache := vcss.new_module_cache()
	first := vcss.compile_file_result(main,
		cache:   cache
		aliases: {
			'tokens': os.join_path(dir, 'a')
		}
	) or { panic(err.msg()) }
	second := vcss.compile_file_result(main,
		cache:   cache
		aliases: {
			'tokens': os.join_path(dir, 'b')
		}
	) or { panic(err.msg()) }
	assert first.css.contains('.a {'), 'first compile: expected alias a, got ${first.css}'
	assert second.css.contains('.b {'), 'second compile: expected alias b, got ${second.css}'
	assert !second.css.contains('.a {'), 'second compile reused alias a: ${second.css}'
}

fn test_module_cache_replays_transitive_layers() {
	dir := os.join_path(os.temp_dir(), 'vcss-layer-cache-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'dep.vcss'), '.dep { color: red; }\n') or {
		panic(err.msg())
	}
	os.write_file(os.join_path(dir, 'part.vcss'), '@use "dep.vcss" layer(base);\n') or {
		panic(err.msg())
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(main, '@use "part.vcss";\n') or { panic(err.msg()) }
	cache := vcss.new_module_cache()
	first := vcss.compile_file_result(main, cache: cache) or { panic(err.msg()) }
	second := vcss.compile_file_result(main, cache: cache) or { panic(err.msg()) }
	assert first.css.contains('@layer base {\n  .dep {'), 'first compile: ${first.css}'
	assert second.css.contains('@layer base {\n  .dep {'), 'cached compile lost layer: ${second.css}'
}
