module vcss

import os

fn temp_root(name string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-test-${os.getpid()}-${name}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn write(path string, content string) {
	os.write_file(path, content) or { panic(err.msg()) }
}

fn test_load_vcss_parsed() {
	dir := temp_root('parsed')
	write(os.join_path(dir, 'tokens.vcss'), '$color: red;\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '$color: blue;\n@load "tokens.vcss";\n.a { c: #{$color}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('c: red;')
}

fn test_load_css_literal() {
	dir := temp_root('literal')
	write(os.join_path(dir, 'reset.css'), '.x { color: blue; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "reset.css";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out == '.x { color: blue; }\n'
}

fn test_load_without_extension_is_literal() {
	dir := temp_root('noext')
	write(os.join_path(dir, 'raw'), '#{not_interp} $x\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "raw";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out == '#{not_interp} $x\n'
}

fn test_load_missing_hint() {
	dir := temp_root('hint')
	write(os.join_path(dir, 'nope.vcss'), '.n { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "nope";\n')
	if _ := compile_file(main) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('did you mean')
	}
}

fn test_load_missing() {
	dir := temp_root('missing')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "nope.vcss";\n')
	if _ := compile_file(main) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('cannot read file')
	}
}

fn test_load_cycle() {
	dir := temp_root('cycle')
	a := os.join_path(dir, 'a.vcss')
	b := os.join_path(dir, 'b.vcss')
	write(a, '@load "b.vcss";\n')
	write(b, '@load "a.vcss";\n')
	if _ := compile_file(a) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('include cycle')
	}
}

fn test_repeated_load() {
	dir := temp_root('repeat')
	write(os.join_path(dir, 'part.vcss'), '.p { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "part.vcss";\n@load "part.vcss";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.count('.p {') == 2
}

fn test_literal_bom_crlf() {
	dir := temp_root('bom')
	write(os.join_path(dir, 'lit.css'), '\xEF\xBB\xBF.x {\r\n  y: z;\r\n}\r\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "lit.css";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out == '.x {\n  y: z;\n}\n'
}

fn test_uppercase_extension_parsed() {
	dir := temp_root('upper')
	write(os.join_path(dir, 'up.VCSS'), '.u { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "up.VCSS";\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out == '.u { x: y; }\n'
}

fn test_load_depth() {
	dir := temp_root('depth')
	for i in 0 .. 70 {
		path := os.join_path(dir, 'f${i}.vcss')
		next := if i < 69 { '@load "f${i + 1}.vcss";\n' } else { '.end { x: y; }\n' }
		write(path, next)
	}
	if _ := compile_file(os.join_path(dir, 'f0.vcss')) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('maximum @load depth')
	}
}

fn test_with_partial_default() {
	dir := temp_root('with')
	write(os.join_path(dir, 'card.vcss'), '$color: red !default;\n.card { color: #{$color}; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main,
		'$color: black;\n@with { $color: #06c; @load "card.vcss"; }\n.out { color: #{$color}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('.card { color: #06c;')
	assert out.contains('.out { color: black;')
}

fn test_mixin_error_points_to_definition_file() {
	dir := temp_root('mixin-error')
	sub := os.join_path(dir, 'sub')
	os.mkdir_all(sub, os.MkdirParams{}) or { panic(err.msg()) }
	write(os.join_path(sub, 'part.vcss'), '@mixin box { color: #{$missing}; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "sub/part.vcss";\n.a { @include box; }\n')
	if _ := compile_file(main) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('part.vcss:1:')
		assert err.msg().contains('included from')
	}
}

fn test_mixin_load_is_relative_to_definition() {
	dir := temp_root('mixin-load-rel')
	sub := os.join_path(dir, 'sub')
	other := os.join_path(dir, 'other')
	os.mkdir_all(sub, os.MkdirParams{}) or { panic(err.msg()) }
	os.mkdir_all(other, os.MkdirParams{}) or { panic(err.msg()) }
	write(os.join_path(sub, 'part.vcss'), '@mixin m { @load "inner.vcss"; }\n')
	write(os.join_path(sub, 'inner.vcss'), '.i { color: red; }\n')
	main := os.join_path(other, 'main.vcss')
	write(main, '@load "../sub/part.vcss";\n.a { @include m; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('.i {')
	assert out.contains('color: red;')
}

fn test_mixin_source_map_uses_definition_file() {
	dir := temp_root('mixin-source-map')
	write(os.join_path(dir, 'part.vcss'), '@mixin m { .i { color: red; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "part.vcss";\n.a { @include m; }\n')
	res := compile_file_result(main, CompileOptions{
		source_map: true
	}) or { panic(err.msg()) }
	assert res.source_map.contains('part.vcss')
}

fn test_compile_root_blocks_escape() {
	dir := temp_root('root-escape')
	root := os.join_path(dir, 'root')
	os.mkdir_all(root, os.MkdirParams{}) or { panic(err.msg()) }
	write(os.join_path(dir, 'outside.vcss'), '.o { x: y; }\n')
	main := os.join_path(root, 'main.vcss')
	write(main, '@load "../outside.vcss";\n')
	if _ := compile_file_with_options(main, CompileOptions{ root: root }) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('outside --root')
	}
}

fn test_compile_root_allows_inside() {
	dir := temp_root('root-inside')
	root := os.join_path(dir, 'root')
	os.mkdir_all(os.join_path(root, 'parts'), os.MkdirParams{}) or { panic(err.msg()) }
	write(os.join_path(root, 'parts', 'p.vcss'), '.p { x: y; }\n')
	main := os.join_path(root, 'main.vcss')
	write(main, '@load "parts/p.vcss";\n')
	out := compile_file_with_options(main, CompileOptions{ root: root }) or {
		panic(err.msg())
	}
	assert out.contains('.p {')
}

fn test_compile_no_io_blocks_load() {
	dir := temp_root('no-io')
	write(os.join_path(dir, 'p.vcss'), '.p { x: y; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "p.vcss";\n')
	if _ := compile_file_with_options(main, CompileOptions{ no_io: true }) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('@load is disabled')
	}
}

fn test_include_chain_truncated() {
	dir := temp_root('chain')
	for i in 0 .. 8 {
		path := os.join_path(dir, 'f${i}.vcss')
		body := if i < 7 { '@load "f${i + 1}.vcss";\n' } else { '.x { y: #{$missing}; }\n' }
		write(path, body)
	}
	if _ := compile_file(os.join_path(dir, 'f0.vcss')) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('included from ...')
	}
}

fn test_content_load_is_relative_to_caller() {
	dir := temp_root('content-load-caller')
	sub := os.join_path(dir, 'sub')
	os.mkdir_all(sub, os.MkdirParams{}) or { panic(err.msg()) }
	write(os.join_path(sub, 'part.vcss'), '@mixin m { @content; }\n')
	write(os.join_path(dir, 'inner.vcss'), '.i { color: red; }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@load "sub/part.vcss";\n.a { @include m { @load "inner.vcss"; } }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('.i {')
	assert out.contains('color: red;')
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

fn test_use_private_members() {
	dir := temp_root('use-private')
	write(os.join_path(dir, 'part.vcss'), '$_x: 1;\n$y: 2;\n@mixin _m { .m { x: y; } }\n@mixin m { .m { x: y; } }\n')
	main := os.join_path(dir, 'main.vcss')
	write(main, '@use "part.vcss";\n.a { y: #{part.$y}; }\n@include part.m;\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('y: 2;')
	assert out.contains('.m {')
	if _ := compile_file_with_options(os.join_path(dir, 'bad.vcss'), CompileOptions{}) {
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
