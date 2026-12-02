module vcss

import json2
import os
import time

fn inspect_module(path string) !ModuleExports {
	return inspect_module_with_provider(path, new_module_cache(), new_disk_provider())
}

fn inspect_module_cached(path string, cache &ModuleCache) !ModuleExports {
	return inspect_module_with_provider(path, cache, new_disk_provider())
}

fn temp_root(name string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-test-${os.getpid()}-${name}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn write(path string, content string) {
	os.write_file(path, content) or { panic(err.msg()) }
}

fn test_file_signature_detects_same_size_edit() {
	dir := temp_root('file-signature')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'a.vcss')
	os.write_file(path, '.a { x: 1; }\n') or { panic(err.msg()) }
	old := time.now().unix() - 30
	os.utime(path, old, old) or { panic(err.msg()) }
	first := file_signature(path)
	os.write_file(path, '.a { x: 2; }\n') or { panic(err.msg()) }
	os.utime(path, old, old) or { panic(err.msg()) }
	second := file_signature(path)
	assert first != second
}

fn test_use_missing() {
	dir := temp_root('use-missing')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "nope.vcss";\n')
	if _ := compile_file(main) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('cannot read file')
	}
}

fn test_use_without_extension_is_raw() {
	dir := temp_root('use-noext')
	write(os.join_path(dir, 'raw'), '.raw { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "raw";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out == '.raw { x: y; }\n'
}

fn test_use_raw_bom_crlf() {
	dir := temp_root('use-bom')
	write(os.join_path(dir, 'lit.css'), '\xEF\xBB\xBF.x {\r\n  y: z;\r\n}\r\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "lit.css";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out == '.x {\n  y: z;\n}\n'
}

fn test_use_uppercase_extension_parsed() {
	dir := temp_root('use-upper')
	write(os.join_path(dir, 'up.VCSS'), '.u { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "up.VCSS";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out == '.u { x: y; }\n'
}

fn test_mixin_error_points_to_definition_file() {
	dir := temp_root('mixin-error')
	sub := os.join_path(dir, 'sub')
	os.mkdir_all(sub, os.MkdirParams{}) or { panic(err.msg()) }
	write(os.join_path(sub, 'part.vcss'), '@mixin box { color: #{$missing}; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "sub/part.vcss";\n.a { @include part.box; }\n')
	if _ := compile_file(main) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('part.vcss:1:')
		assert err.msg().contains('included from')
	}
}

fn test_mixin_source_map_uses_definition_file() {
	dir := temp_root('mixin-source-map')
	write(os.join_path(dir, 'part.vcss'), '@mixin m { .i { color: red; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n.a { @include part.m; }\n')
	res := compile_file_result(main, source_map: true) or { panic(err.msg()) }
	assert res.source_map.contains('part.vcss')
}

fn test_compile_root_blocks_use_escape() {
	dir := temp_root('root-escape')
	root := os.join_path(dir, 'root')
	os.mkdir_all(root, os.MkdirParams{}) or { panic(err.msg()) }
	write(os.join_path(dir, 'outside.vcss'), '.o { x: y; }\n')
	main := os.join_path(root, 'main.vcss')
	write(main, '@use "../outside.vcss";\n')
	if _ := compile_file(main, root: root) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('outside --root')
	}
}

fn test_compile_root_allows_use_inside() {
	dir := temp_root('root-inside')
	root := os.join_path(dir, 'root')
	os.mkdir_all(os.join_path(root, 'parts'), os.MkdirParams{}) or { panic(err.msg()) }
	write(os.join_path(root, 'parts', 'p.vcss'), '.p { x: y; }\n')
	main := os.join_path(root, 'main.vcss')
	write(main, '@use "parts/p.vcss";\n')
	out := compile_file(main, root: root) or {
		panic(err.msg())
	}
	assert out.contains('.p {')
}

fn test_empty_provider_blocks_use() {
	dir := temp_root('empty-provider')
	write(os.join_path(dir, 'p.vcss'), '.p { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "p.vcss";\n')
	if _ := compile_file(main, fs: EmptyProvider{}) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('cannot read file')
	}
}

fn test_use_namespace_var_and_mixin() {
	dir := temp_root('use-ns')
	write(os.join_path(dir, 'tokens.vcss'), '$brand: #06c !default;\n@mixin button($bg: $brand) { .btn { color: #{$bg}; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "tokens.vcss";\n.a { color: #{tokens.$brand}; }\n@include tokens.button;\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('color: #06c;')
	assert out.contains('.btn {')
}

fn test_use_namespace_var_in_css_text() {
	dir := temp_root('use-ns-bare')
	write(os.join_path(dir, 'tokens.vcss'), '$brand: #06c;\n$bp: 40em;\n$tag: a;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "tokens.vcss" as t;\nt.$tag { color: t.$brand; }\n@media (min-width: t.$bp) { .y { z: t.$brand; } }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('a { color: #06c; }')
	assert out.contains('@media (min-width: 40em)')
	assert out.contains('z: #06c;')
}

fn test_use_with_config() {
	dir := temp_root('use-with')
	write(os.join_path(dir, 'tokens.vcss'), '$brand: #06c !default;\n.a { color: #{$brand}; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "tokens.vcss" with ($brand: red);\n.b { c: #{tokens.$brand}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('color: red;')
	assert out.contains('c: red;')
}

fn test_use_css_once() {
	dir := temp_root('use-once')
	write(os.join_path(dir, 'base.vcss'), '.base { color: red; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "base.vcss";\n@use "base.vcss" as b;\n.a { x: y; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.count('.base {') == 1
	assert out.contains('.a {')
}

fn test_module_mode_is_fixed_by_first_use() {
	dir := temp_root('module-mode')
	write(os.join_path(dir, 'm.vcss'), '.m { .n { color: red; } }\n')
	write(os.join_path(dir, 'a.vcss'), '// @vcss flatten\n@use "m.vcss";\n.a { x: y; }\n')
	write(os.join_path(dir, 'b.vcss'), '@use "m.vcss";\n.b { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "a.vcss";\n@use "b.vcss";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('.m .n {')
	assert out.count('color: red') == 1
	assert out.contains('.a {')
	assert out.contains('.b {')
}

fn test_module_no_flatten_pragma_avoids_flatten_cache_miss() {
	dir := temp_root('module-no-flatten-cache')
	write(os.join_path(dir, 'm.vcss'), '// @vcss no-flatten\n.m { .n { color: red; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "m.vcss";\n')
	mut cache := new_module_cache()
	first := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	hits_before := cache.hits()
	second := compile_file_result(main, flatten: true, cache: cache) or { panic(err.msg()) }
	assert cache.hits() == hits_before + 1
	assert second.css == first.css
}

fn test_module_pragma_avoids_flatten_cache_miss() {
	dir := temp_root('module-pragma-cache')
	write(os.join_path(dir, 'm.vcss'), '// @vcss flatten\n.m { .n { color: red; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "m.vcss";\n')
	mut cache := new_module_cache()
	compile_file_result(main, cache: cache) or { panic(err.msg()) }
	first_hits := cache.hits()
	first_misses := cache.misses()
	compile_file_result(main, flatten: true, cache: cache) or { panic(err.msg()) }
	assert cache.hits() == first_hits + 1
	assert cache.misses() == first_misses
}

fn test_use_private_members() {
	dir := temp_root('use-private')
	write(os.join_path(dir, 'part.vcss'), '$_x: 1;\n$y: 2;\n@mixin _m { .m { x: y; } }\n@mixin m { .m { x: y; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n.a { y: #{part.$y}; }\n@include part.m;\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('y: 2;')
	assert out.contains('.m {')
	if _ := compile_file(os.join_path(dir, 'bad.vcss')) {
		assert false
	} else {
	}
}

fn test_use_raw_css_once() {
	dir := temp_root('use-raw')
	write(os.join_path(dir, 'reset.css'), '.x { color: red; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "reset.css";\n@use "reset.css" as r;\n.a { x: y; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.count('.x {') == 1
	assert out.contains('.a {')
}

fn test_forward_show_and_prefix() {
	dir := temp_root('forward-show')
	write(os.join_path(dir, 'theme.vcss'), '$brand: #06c !default;\n$radius: 4px !default;\n@mixin button { .btn { color: #{$brand}; } }\n')
	write(os.join_path(dir, 'index.vcss'), '@forward "theme.vcss" show $brand, button as th-*;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "index.vcss";\n.a { color: #{index.$th-brand}; }\n@include index.th-button;\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('color: #06c;')
	assert out.contains('.btn {')
}

fn test_forward_transitive_and_config() {
	dir := temp_root('forward-config')
	write(os.join_path(dir, 'theme.vcss'), '$brand: #06c !default;\n.a { color: #{$brand}; }\n')
	write(os.join_path(dir, 'index.vcss'), '@forward "theme.vcss" with ($brand: #333 !default);\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "index.vcss" with ($brand: red);\n.b { color: #{index.$brand}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('color: red;')
	assert out.contains('.a {')
}

fn test_forward_transitive_exports() {
	dir := temp_root('forward-transitive')
	write(os.join_path(dir, 'a.vcss'), '$x: 1;\n')
	write(os.join_path(dir, 'b.vcss'), '@forward "a.vcss";\n$y: 2;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "b.vcss";\n.a { x: #{b.$x}; y: #{b.$y}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('x: 1;')
	assert out.contains('y: 2;')
}

fn test_forward_collision_names_both_modules() {
	dir := temp_root('forward-collision')
	write(os.join_path(dir, 'a.vcss'), '$x: 1;\n')
	write(os.join_path(dir, 'b.vcss'), '$x: 2;\n')
	write(os.join_path(dir, 'index.vcss'), '@forward "a.vcss";\n@forward "b.vcss";\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "index.vcss";\n')
	msg := use_err(main)
	assert msg.contains('duplicate forwarded export "x"')
	assert msg.contains('a.vcss')
	assert msg.contains('b.vcss')
}

fn test_local_export_collision_names_both_modules() {
	dir := temp_root('local-export-collision')
	write(os.join_path(dir, 'a.vcss'), '$x: 1;\n')
	write(os.join_path(dir, 'index.vcss'), '@forward "a.vcss";\n$x: 2;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "index.vcss";\n')
	msg := use_err(main)
	assert msg.contains('duplicate export "x"')
	assert msg.contains('a.vcss')
	assert msg.contains('index.vcss')
}

fn test_use_cycle() {
	dir := temp_root('use-cycle')
	write(os.join_path(dir, 'a.vcss'), '@use "b.vcss";\n')
	write(os.join_path(dir, 'b.vcss'), '@use "a.vcss";\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "a.vcss";\n')
	if _ := compile_file(main) {
		assert false, 'expected a cycle error'
	} else {
		assert err.msg().contains('cycle')
	}
}

fn test_module_mixin_uses_module_scope() {
	dir := temp_root('use-mixin-scope')
	write(os.join_path(dir, 'part.vcss'), '$c: red;\n@mixin inner { color: #{$c}; }\n@mixin outer { @include inner; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n.a { @include part.outer; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('color: red;')
}

fn test_mixin_used_inside_its_own_module_sees_module_namespaces() {
	dir := temp_root('use-mixin-self-scope')
	write(os.join_path(dir, 'config.vcss'), '$n: 1;\n')
	write(os.join_path(dir, 'lib.vcss'), '@use "config.vcss" as cfg;\n\n@mixin m() {\n\t.x {\n\t\tc: #{cfg.$n};\n\t}\n}\n\n.y {\n\t@include m();\n}\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "lib.vcss";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('c: 1;')
}

fn test_mixin_used_inside_its_own_module_sees_sibling_mixins() {
	dir := temp_root('use-mixin-self-sibling')
	write(os.join_path(dir, 'part.vcss'), '$c: red;\n@mixin inner { color: #{$c}; }\n@mixin outer { @include inner; }\n.a { @include outer; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('color: red;')
}

fn use_err(path string) string {
	compile_file(path) or { return err.msg() }
	return ''
}

fn test_use_private_access_errors() {
	dir := temp_root('use-private-err')
	write(os.join_path(dir, 'part.vcss'), '$_x: 1;\n@mixin _m { .m { x: y; } }\n')
	bad_var := os.join_path(dir, 'bad_var.vcss')
	write(bad_var, '@use "part.vcss";\n.a { x: #{part.$_x}; }\n')
	assert use_err(bad_var).contains('not exported')
	bad_mixin := os.join_path(dir, 'bad_mixin.vcss')
	write(bad_mixin, '@use "part.vcss";\n@include part._m;\n')
	assert use_err(bad_mixin).contains('not exported')
}

fn test_forward_show_hides_other_members() {
	dir := temp_root('forward-show-hide')
	write(os.join_path(dir, 'theme.vcss'), '$brand: #06c;\n$radius: 4px;\n')
	write(os.join_path(dir, 'index.vcss'), '@forward "theme.vcss" show $brand;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "index.vcss";\n.a { x: #{index.$radius}; }\n')
	assert use_err(main).contains('not exported')
}

fn test_use_unknown_config() {
	dir := temp_root('use-unknown-config')
	write(os.join_path(dir, 'tokens.vcss'), '$brand: #06c !default;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "tokens.vcss" with ($nope: 1);\n')
	assert use_err(main).contains('no configurable variable')
}

fn test_use_non_default_config() {
	dir := temp_root('use-non-default')
	write(os.join_path(dir, 'tokens.vcss'), '$x: 1;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "tokens.vcss" with ($x: 2);\n')
	assert use_err(main).contains('not configurable')
}

fn test_use_after_rule_errors() {
	dir := temp_root('use-after-rule')
	write(os.join_path(dir, 'tokens.vcss'), '$x: 1;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '.a { x: y; }\n@use "tokens.vcss";\n')
	assert use_err(main).contains('before other rules')
}

fn test_use_as_star_rejected() {
	dir := temp_root('use-as-star')
	write(os.join_path(dir, 'tokens.vcss'), '$x: 1;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "tokens.vcss" as *;\n')
	assert use_err(main).contains('as * is not supported')
}

fn test_forward_show_and_hide_rejected() {
	dir := temp_root('forward-show-hide-both')
	write(os.join_path(dir, 'theme.vcss'), '$brand: #06c;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@forward "theme.vcss" show $brand hide $brand;\n')
	assert use_err(main).contains('both show and hide')
}

fn test_use_different_config_errors() {
	dir := temp_root('use-diff-config')
	write(os.join_path(dir, 'tokens.vcss'), '$brand: #06c !default;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "tokens.vcss" with ($brand: red);\n@use "tokens.vcss" with ($brand: blue);\n')
	assert use_err(main).contains('different configuration')
}

fn test_module_content_uses_caller_scope() {
	dir := temp_root('use-content-caller')
	write(os.join_path(dir, 'part.vcss'), '@mixin wrap { .w { @content; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n.a { $c: red; @include part.wrap { color: #{$c}; } }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('.w {')
	assert out.contains('color: red;')
}

fn test_forward_default_without_override() {
	dir := temp_root('forward-default')
	write(os.join_path(dir, 'theme.vcss'), '$brand: #06c !default;\n.a { color: #{$brand}; }\n')
	write(os.join_path(dir, 'index.vcss'), '@forward "theme.vcss" with ($brand: #333 !default);\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "index.vcss";\n.b { color: #{index.$brand}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('color: #333;')
}

fn test_use_config_from_caller_var() {
	dir := temp_root('use-config-var')
	write(os.join_path(dir, 'tokens.vcss'), '$brand: #06c !default;\n.a { color: #{$brand}; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '$b: red;\n@use "tokens.vcss" with ($brand: $b);\n.b { color: #{tokens.$brand}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('color: red;')
}

fn test_module_css_order() {
	dir := temp_root('module-css-order')
	write(os.join_path(dir, 'dep.vcss'), '.dep { x: 1; }\n')
	write(os.join_path(dir, 'theme.vcss'), '.theme { x: 2; }\n')
	write(os.join_path(dir, 'index.vcss'), '@use "dep.vcss";\n@forward "theme.vcss";\n.index { x: 3; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "index.vcss";\n')
	out := compile_file(main) or { panic(err.msg()) }
	di := out.index('.dep {') or { -1 }
	ti := out.index('.theme {') or { -1 }
	ii := out.index('.index {') or { -1 }
	assert di >= 0 && ti > di && ii > ti
}

fn test_forward_builtin_show() {
	dir := temp_root('builtin-forward')
	write(os.join_path(dir, 'index.vcss'), '@forward "vcss:list" show length;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "index.vcss";\n$l: [a, b];\n.a { v: #{index.length($l)}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('v: 2;')
}

fn test_module_mixin_global_accumulator_is_live() {
	dir := temp_root('module-global-live')
	write(os.join_path(dir, 'part.vcss'), '@use "vcss:list";\n$acc: [];\n@mixin add($v) { $acc: #{list.append($acc, $v)} !global; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n@use "vcss:list";\n@include part.add(a);\n@include part.add(b);\n.a { v: #{list.to-text(part.$acc, "-")}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('v: a-b;')
}

fn test_warn_from_module_is_collected() {
	dir := temp_root('warn-module')
	write(os.join_path(dir, 'part.vcss'), '@warn "module warning";\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n')
	res := compile_file_result(main) or { panic(err.msg()) }
	assert res.warnings.len == 1
	assert res.warnings[0].message.contains('module warning')
	assert res.warnings[0].includes.len == 1
	assert res.warnings[0].includes[0].path == main
	assert res.warnings[0].includes[0].line == 1
}

fn test_mixin_warning_has_include_site() {
	src := '@mixin m {\n\t@warn "inside";\n}\n@include m;\n'
	res := compile_result(src, 'test.vcss')!
	assert res.warnings.len == 1
	assert res.warnings[0].includes.len == 1
	assert res.warnings[0].includes[0].line == 4
}

fn test_module_css_source_map_uses_module_file() {
	dir := temp_root('module-source-map')
	write(os.join_path(dir, 'part.vcss'), '.p { color: red; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n.m { color: blue; }\n')
	res := compile_file_result(main, source_map: true) or { panic(err.msg()) }
	assert res.source_map.contains('part.vcss')
	assert res.source_map.contains('main.vcss')
}

fn test_source_map_multiple_modules_and_raw_css() {
	dir := temp_root('source-map-multi')
	write(os.join_path(dir, 'raw.css'), '.raw { color: red; }\n')
	write(os.join_path(dir, 'dep.vcss'), '.dep { color: blue; }\n')
	write(os.join_path(dir, 'index.vcss'), '@use "dep.vcss";\n@forward "raw.css";\n.index { color: green; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "index.vcss";\n.main { color: black; }\n')
	res := compile_file_result(main, source_map: true) or { panic(err.msg()) }
	assert res.css.count('.raw {') == 1
	assert res.css.contains('.dep {')
	assert res.source_map.contains('dep.vcss')
	assert res.source_map.contains('index.vcss')
	assert res.source_map.contains('main.vcss')
	// Raw CSS is inserted verbatim and is intentionally not mapped.
	decoded := json2.decode[SourceMapJson](res.source_map) or { panic(err.msg()) }
	assert !decoded.sources.contains('raw.css')
}

fn test_inspect_module_exports() {
	dir := temp_root('inspect')
	write(os.join_path(dir, 'tokens.vcss'), '$pub: 1;\n$_priv: 2;\n@mixin pub-mix { color: red; }\n@mixin _priv-mix { color: blue; }\n')
	exports := inspect_module(os.join_path(dir, 'tokens.vcss')) or { panic(err.msg()) }
	assert exports.variables == ['pub']
	assert exports.mixins == ['pub-mix']
	assert exports.functions.len == 0
	builtin := inspect_module('vcss:list') or { panic(err.msg()) }
	assert 'to-text' in builtin.functions
	assert 'length' in builtin.functions
}

fn test_forward_unknown_member_rejected() {
	dir := temp_root('forward-unknown')
	write(os.join_path(dir, 'm.vcss'), '$brand: red;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@forward "m.vcss" show $missing;\n')
	if _ := compile_file_result(main) {
		assert false, 'expected an unknown @forward member error'
	} else {
		assert err.msg().contains('unknown member')
	}
}

fn test_forward_default_skips_undefined_when_configured() {
	dir := temp_root('forward-lazy-default')
	write(os.join_path(dir, 'b.vcss'), '$x: 0 !default;\n.b { v: $x; }\n')
	write(os.join_path(dir, 'a.vcss'), '@forward "b.vcss" with ($x: $undefined !default);\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "a.vcss" with ($x: 1);\n')
	out := compile_file_result(main) or { panic(err.msg()) }
	assert out.css.contains('v: 1;')
}

fn test_inspect_module_evaluates_top_level_and_does_not_poison_css_cache() {
	dir := temp_root('inspect-eval')
	module := os.join_path(dir, 'm.vcss')
	write(module, '$x: 1;\n@if 1 == 1 { $y: 2; }\n@mixin m { .m { v: #{$y}; } }\n.m { color: red; }\n')
	mut cache := new_module_cache()
	exports := inspect_module_cached(module, cache) or { panic(err.msg()) }
	assert exports.variables == ['x', 'y']
	assert exports.mixins == ['m']
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "m.vcss";\n.main { x: y; }\n')
	out := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	assert out.css.contains('.m { color: red; }')
	assert out.css.contains('.main {')
}

fn test_inspect_module_relative_path() {
	dir := temp_root('inspect-relative')
	write(os.join_path(dir, 'tokens.vcss'), '$pub: 1;\n')
	old := os.getwd()
	os.chdir(dir) or { panic(err.msg()) }
	defer {
		os.chdir(old) or {}
	}
	exports := inspect_module('tokens.vcss') or { panic(err.msg()) }
	assert exports.variables == ['pub']
}

fn test_module_cache_reuses_and_invalidates_by_mtime() {
	dir := temp_root('cache-mtime')
	part := os.join_path(dir, 'part.vcss')
	write(part, '$x: 1;\n.p { v: #{$x}; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n.a { v: #{part.$x}; }\n')
	cache := new_module_cache()
	opts := CompileOptions{
		cache: cache
	}
	first := compile_file_result(main, opts) or { panic(err.msg()) }
	assert first.css.contains('v: 1;')
	second := compile_file_result(main, opts) or { panic(err.msg()) }
	assert second.css == first.css
	assert cache.hits() > 0
	write(part, '$x: 2;\n.p { v: #{$x}; }\n')
	third := compile_file_result(main, opts) or { panic(err.msg()) }
	assert third.css.contains('v: 2;')
}

fn test_module_cache_invalidate_forces_miss() {
	dir := temp_root('cache-invalidate-miss')
	part := os.join_path(dir, 'part.vcss')
	write(part, '$x: 1;\n.p { v: #{$x}; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n.a { v: #{part.$x}; }\n')
	mut cache := new_module_cache()
	_ := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	_ := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	misses_before := cache.misses()
	cache.invalidate(part)
	_ := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	assert cache.misses() == misses_before + 1
}

fn test_module_cache_invalidate_removes_inspect_entries() {
	dir := temp_root('cache-invalidate-inspect')
	part := os.join_path(dir, 'part.vcss')
	write(part, '$x: 1;\n.p { v: #{$x}; }\n')
	mut cache := new_module_cache()
	_ := inspect_module_cached(part, cache) or { panic(err.msg()) }
	_ := inspect_module_cached(part, cache) or { panic(err.msg()) }
	assert cache.hits() > 0
	misses_before := cache.misses()
	cache.invalidate(part)
	_ := inspect_module_cached(part, cache) or { panic(err.msg()) }
	assert cache.misses() == misses_before + 1
}

fn test_module_without_pragma_does_not_reuse_flatten_variant() {
	dir := temp_root('cache-flatten-variant')
	write(os.join_path(dir, 'm.vcss'), '.m { .n { color: red; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "m.vcss";\n')
	mut cache := new_module_cache()
	_ := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	hits_before := cache.hits()
	misses_before := cache.misses()
	_ := compile_file_result(main, flatten: true, cache: cache) or { panic(err.msg()) }
	assert cache.hits() == hits_before
	assert cache.misses() == misses_before + 1
}

fn test_raw_css_cache_reuses_across_flatten_modes() {
	dir := temp_root('cache-raw-flatten')
	write(os.join_path(dir, 'r.css'), '.raw { color: red; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "r.css";\n')
	mut cache := new_module_cache()
	first := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	hits_before := cache.hits()
	second := compile_file_result(main, flatten: true, cache: cache) or { panic(err.msg()) }
	assert cache.hits() == hits_before + 1
	assert second.css == first.css
}

fn test_module_cache_keeps_different_configs_separate() {
	dir := temp_root('cache-config')
	write(os.join_path(dir, 'part.vcss'), '$x: red !default;\n.p { v: #{$x}; }\n')
	main_red := os.join_path(dir, 'red.vcss')
	write(main_red, '@use "part.vcss" with ($x: red);\n')
	main_blue := os.join_path(dir, 'blue.vcss')
	write(main_blue, '@use "part.vcss" with ($x: blue);\n')
	cache := new_module_cache()
	red := compile_file_result(main_red, cache: cache) or { panic(err.msg()) }
	blue := compile_file_result(main_blue, cache: cache) or { panic(err.msg()) }
	assert red.css.contains('v: red;')
	assert blue.css.contains('v: blue;')
}

fn test_module_cache_skips_mutable_global_modules() {
	dir := temp_root('cache-global')
	write(os.join_path(dir, 'part.vcss'), '@use "vcss:list";\n$acc: [];\n@mixin add($v) { $acc: #{list.append($acc, $v)} !global; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n@use "vcss:list";\n@include part.add(a);\n.a { v: #{list.to-text(part.$acc, "-")}; }\n')
	cache := new_module_cache()
	first := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	second := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	assert first.css.contains('v: a;')
	assert second.css == first.css
}

fn test_module_cache_keeps_transitive_css() {
	dir := temp_root('cache-transitive')
	write(os.join_path(dir, 'dep.vcss'), '.dep { x: 1; }\n')
	write(os.join_path(dir, 'part.vcss'), '@use "dep.vcss";\n.part { x: 2; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n')
	cache := new_module_cache()
	first := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	second := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	assert first.css.contains('.dep {')
	assert first.css.contains('.part {')
	assert second.css == first.css
}

fn test_module_cache_keeps_builtin_dependencies() {
	dir := temp_root('cache-builtin')
	write(os.join_path(dir, 'part.vcss'), '@use "vcss:list";\n@mixin show($l) { .x { v: #{list.length($l)}; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n@include part.show([a, b]);\n')
	cache := new_module_cache()
	first := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	second := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	assert first.css.contains('v: 2;')
	assert second.css == first.css
}

fn test_module_depth_limit() {
	dir := temp_root('module-depth')
	for i in 0 .. 130 {
		next := if i + 1 < 130 { '@use "m${i + 1}.vcss";\n' } else { '' }
		write(os.join_path(dir, 'm${i}.vcss'), next + '.x${i} { v: ${i}; }\n')
	}
	main := os.join_path(dir, 'm0.vcss')
	_ := compile_file_result(main) or {
		assert err.msg().contains('module nesting exceeds')
		return
	}
	assert false, 'expected module depth error'
}

fn test_workspace_reuses_modules_and_exports() {
	dir := temp_root('workspace')
	write(os.join_path(dir, 'part.vcss'), '$x: 1;\n.p { v: #{$x}; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n.a { v: #{part.$x}; }\n')
	mut comp := new_compiler(CompileOptions{ fs: SourceProvider(new_disk_provider()) })
	first := comp.compile_file(main) or { panic(err.msg()) }
	second := comp.compile_file(main) or { panic(err.msg()) }
	assert first.css == second.css
	assert comp.cache_hits() > 0
	exports := comp.inspect_module(os.join_path(dir, 'part.vcss')) or { panic(err.msg()) }
	assert 'x' in exports.variables
}

fn test_collect_dependencies_uses_the_parser() {
	dir := temp_root('collect-deps')
	write(os.join_path(dir, 'tokens.vcss'), '$brand: #06c;\n')
	write(os.join_path(dir, 'reset.css'), '.reset { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main,
		'/* @use "commented.vcss"; */\n@use "tokens.vcss";\n@use\n  "reset.css";\n@use "missing.vcss";\n')
	src := os.read_file(main) or { panic(err.msg()) }
	deps := collect_dependencies(src, main)
	assert deps[0] == main
	assert os.join_path(dir, 'tokens.vcss') in deps
	assert os.join_path(dir, 'reset.css') in deps
	assert os.join_path(dir, 'missing.vcss') in deps
	assert os.join_path(dir, 'commented.vcss') !in deps
}

fn test_collect_dependencies_transitive() {
	dir := temp_root('collect-transitive')
	write(os.join_path(dir, 'a.vcss'), '@use "b.vcss";\n')
	write(os.join_path(dir, 'b.vcss'), '.b { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "a.vcss";\n')
	src := os.read_file(main) or { panic(err.msg()) }
	deps := collect_dependencies(src, main)
	assert deps == [main, os.join_path(dir, 'a.vcss'), os.join_path(dir, 'b.vcss')]
}

fn test_collect_dependencies_respects_root() {
	dir := temp_root('collect-root')
	root := os.join_path(dir, 'root')
	os.mkdir_all(root, os.MkdirParams{}) or { panic(err.msg()) }
	write(os.join_path(root, 'inside.vcss'), '.inside { x: y; }\n')
	write(os.join_path(dir, 'outside.vcss'), '.outside { x: y; }\n')
	main := os.join_path(root, 'main.vcss')
	write(main, '@use "inside.vcss";\n@use "../outside.vcss";\n')
	src := os.read_file(main) or { panic(err.msg()) }
	deps := collect_dependencies(src, main, root: root)
	assert deps[0] == main
	assert os.join_path(root, 'inside.vcss') in deps
	assert os.join_path(dir, 'outside.vcss') !in deps
}

fn warning_messages(warnings []CompileWarning) []string {
	mut out := []string{}
	for w in warnings {
		out << w.message
	}
	return out
}

fn test_use_with_list_and_map_values() {
	dir := temp_root('config-collections')
	write(os.join_path(dir, 'm.vcss'), '$items: [] !default;\n$cfg: {} !default;\n.m { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main,
		'@use "vcss:list";\n@use "vcss:map";\n@use "m.vcss" as m with ($items: [a, b], $cfg: { a: 7 });\n.main { n: #{list.length(m.$items)}; v: #{map.get(m.$cfg, a, 0)}; }\n')
	out := compile_file_result(main) or { panic(err.msg()) }
	assert out.css.contains('n: 2;')
	assert out.css.contains('v: 7;')
}

fn test_module_css_prelude_is_rejected() {
	dir := temp_root('module-prelude')
	write(os.join_path(dir, 'm.vcss'), '@import url("x.css");\n.m { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "m.vcss";\n')
	if _ := compile_file_result(main) {
		assert false, 'expected a module prelude error'
	} else {
		assert err.msg().contains('only allowed in the entry file')
	}
}

fn test_raw_css_module_prelude_is_rejected() {
	dir := temp_root('raw-prelude')
	write(os.join_path(dir, 'reset.css'), '@import url("x.css");\n.reset { margin: 0; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "reset.css";\n')
	if _ := compile_file_result(main) {
		assert false, 'expected a raw CSS prelude error'
	} else {
		assert err.msg().contains('placement-sensitive')
	}
}

fn test_entry_prelude_before_use() {
	dir := temp_root('entry-prelude')
	write(os.join_path(dir, 'm.vcss'), '.m { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@import url("reset.css");\n@use "m.vcss";\n.main { x: y; }\n')
	out := compile_file_result(main) or { panic(err.msg()) }
	i_import := out.css.index('@import') or { -1 }
	i_module := out.css.index('.m {') or { -1 }
	i_main := out.css.index('.main {') or { -1 }
	assert i_import >= 0 && i_import < i_module && i_module < i_main, out.css
}

fn test_config_signature_does_not_collide() {
	dir := temp_root('config-signature')
	write(os.join_path(dir, 'm.vcss'), '$a: 1 !default;\n$b: 2 !default;\n.m { a: $a; b: $b; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main,
		'@use "m.vcss" as m1 with ($a: "x", $b: "y");\n@use "m.vcss" as m2 with ($a: "x;b=t:0:y");\n.x { a: m1.$a; b: m1.$b; c: m2.$a; d: m2.$b; }\n')
	if _ := compile_file_result(main) {
		assert false, 'expected a configuration conflict, not a signature collision'
	} else {
		assert err.msg().contains('already loaded with a different configuration')
	}
}

fn test_config_signature_canonicalizes_numbers() {
	dir := temp_root('config-number-signature')
	write(os.join_path(dir, 'm.vcss'), '$x: 1 !default;\n.m { x: $x; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "m.vcss" as a with ($x: 1);\n@use "m.vcss" as b with ($x: 1.0);\n.x { a: a.$x; b: b.$x; }\n')
	res := compile_file_result(main) or { panic(err.msg()) }
	assert res.css.contains('x: 1;')
}

fn test_uppercase_vcss_extension_is_a_module() {
	dir := temp_root('uppercase-extension')
	write(os.join_path(dir, 'm.VCSS'), '.m { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "m.VCSS";\n.a { x: y; }\n')
	res := compile_file_result(main) or { panic(err.msg()) }
	assert res.css.contains('.m { x: y; }')
}

fn test_config_signature_distinguishes_quotes() {
	dir := temp_root('config-quote-signature')
	write(os.join_path(dir, 'm.vcss'), '$x: 1 !default;\n.m { x: $x; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "m.vcss" as a with ($x: "x");\n@use "m.vcss" as b with ($x: x);\n.x { a: a.$x; b: b.$x; }\n')
	if _ := compile_file_result(main) {
		assert false, 'expected quoted and unquoted configuration to differ'
	} else {
		assert err.msg().contains('already loaded with a different configuration')
	}
}

fn test_cache_revalidates_dependency_configuration() {
	dir := temp_root('cache-config')
	write(os.join_path(dir, 'b.vcss'), '$x: 1 !default;\n.b { v: $x; }\n')
	write(os.join_path(dir, 'a.vcss'), '$a: 5;\n@use "b.vcss" with ($x: 2);\n.a { v: b.$x; }\n')
	write(os.join_path(dir, 'w.vcss'), '@use "a.vcss";\n.w { v: a.$a; }\n')
	write(os.join_path(dir, 'main.vcss'),
		'@use "b.vcss" with ($x: 3);\n@use "a.vcss";\n.m { v: b.$x; }\n')
	cache := new_module_cache()
	_ := compile_file_result(os.join_path(dir, 'w.vcss'), cache: cache) or { panic(err.msg()) }
	if _ := compile_file_result(os.join_path(dir, 'main.vcss'), cache: cache) {
		assert false, 'expected a configuration conflict on a cache hit'
	} else {
		assert err.msg().contains('already loaded with a different configuration')
	}
}

fn test_cache_invalidate_dependency_keeps_css() {
	dir := temp_root('cache-invalidate')
	write(os.join_path(dir, 'b.vcss'), '$b: blue;\n.b { color: $b; }\n')
	write(os.join_path(dir, 'a.vcss'), '@use "b.vcss";\n$a: red;\n.a { color: b.$b; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "a.vcss";\n.main { color: a.$a; }\n')
	cache := new_module_cache()
	first := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	cache.invalidate(os.join_path(dir, 'b.vcss'))
	second := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	assert first.css == second.css
	assert second.css.contains('.b {')
	assert first.deps == second.deps
}

fn test_cache_warnings_are_not_replayed() {
	dir := temp_root('cache-warnings')
	write(os.join_path(dir, 'b.vcss'), '@warn "from b";\n.b { x: y; }\n')
	write(os.join_path(dir, 'a.vcss'), '@use "b.vcss";\n@warn "from a";\n.a { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "a.vcss";\n.main { x: y; }\n')
	cache := new_module_cache()
	first := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	second := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	assert warning_messages(first.warnings) == ['from b', 'from a']
	assert warning_messages(second.warnings) == ['from b', 'from a']
	assert first.deps == second.deps
}

fn test_raw_css_module_gets_a_trailing_newline() {
	dir := temp_root('raw-newline')
	write(os.join_path(dir, 'r.css'), '.raw { x: y; }')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "r.css";\n.a { b: c; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out == '.raw { x: y; }\n.a { b: c; }\n'
}

fn test_module_using_builtin_is_cacheable() {
	dir := temp_root('builtin-cache')
	write(os.join_path(dir, 'a.vcss'), '@use "vcss:list";\n$a: #{list.length([1, 2])};\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "a.vcss";\n.main { x: y; }\n')
	cache := new_module_cache()
	_ := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	_ := compile_file_result(main, cache: cache) or { panic(err.msg()) }
	assert cache.hits() > 0
}

fn test_module_parse_error_has_include_frame() {
	dir := temp_root('module-parse-frame')
	write(os.join_path(dir, 'bad.vcss'), '.x { color: ; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '/* header */\n\n@use "bad.vcss";\n')
	if _ := compile_file_result(main) {
		assert false, 'expected module parse error'
	} else {
		assert err.msg().contains('declaration value is empty')
		assert err.msg().contains('included from')
		assert err.msg().contains('main.vcss:3:1')
	}
}

fn test_module_source_size_is_checked_before_reading() {
	dir := temp_root('module-size')
	big := os.join_path(dir, 'big.vcss')
	os.write_file(big, 'x'.repeat(max_source_bytes + 1)) or { panic(err.msg()) }
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "big.vcss";\n')
	if _ := compile_file_result(main) {
		assert false, 'expected module size limit'
	} else {
		assert err.msg().contains('too large')
	}
}
