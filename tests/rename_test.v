module tests

import os
import vcss

fn rename_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-rename-${os.getpid()}-${name}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn write_rename_files(dir string, files map[string]string) {
	for rel, text in files {
		path := os.join_path(dir, rel)
		os.mkdir_all(os.dir(path), os.MkdirParams{}) or { panic(err.msg()) }
		os.write_file(path, text) or { panic(err.msg()) }
	}
}

fn col_of(src string, line int, needle string) int {
	lines := src.split_into_lines()
	l := lines[line - 1]
	idx := l.index(needle) or { panic('missing "${needle}" on line ${line}') }
	return l[..idx].runes().len + 1
}

fn rename_edits(dir string, file string, src string, line int, col int, new_name string) ![]vcss.RenameEdit {
	path := os.join_path(dir, file)
	res := vcss.rename_symbol(path, src, line, col, new_name, roots: [dir])!
	return res.edits
}

fn abs_norm(path string) string {
	return os.norm_path(os.abs_path(path))
}

fn test_rename_local_variable() {
	dir := rename_temp_dir('local')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$brand := red;\n.a { color: $brand; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'brand'), 'primary')!
	assert edits.len == 2
	assert edits[0].text == 'primary'
	assert edits[0].span.line == 1
	assert edits[1].span.line == 2
}

fn test_rename_respects_shadowing() {
	dir := rename_temp_dir('shadow')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$x := 1;\n.a {$x := 2; color: $x; }\n.b { color: $x; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 2, col_of(src, 2, 'x'), 'y')!
	assert edits.len == 2
	for edit in edits {
		assert edit.span.line == 2
	}
}

fn test_rename_parameter() {
	dir := rename_temp_dir('param')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '@mixin m($size: 1px) { width: $size; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'size'), 'width')!
	assert edits.len == 2
}

fn test_rename_parameter_updates_named_argument() {
	dir := rename_temp_dir('param-named')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '@mixin m($size: 1px) { width: $size; }\n.a { @include m($size: 2px); }\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'size'), 'gap')!
	assert edits.len == 3
	mut named := false
	for edit in edits {
		if edit.span.line == 2 {
			assert edit.text == 'gap'
			named = true
		}
	}
	assert named
}

fn test_rename_namespaced_parameter_updates_named_argument() {
	dir := rename_temp_dir('param-ns')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'tokens.vcss': '@mixin button($bg: #333) { color: $bg; }\n'
		'main.vcss':   '@use "tokens.vcss" as t;\n.a { @include t.button($bg: red); }\n'
	})
	src := os.read_file(os.join_path(dir, 'tokens.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'tokens.vcss', src, 1, col_of(src, 1, 'bg'), 'background')!
	assert edits.len == 3
	mut named := false
	for edit in edits {
		if edit.path == abs_norm(os.join_path(dir, 'main.vcss')) {
			assert edit.text == 'background'
			named = true
		}
	}
	assert named
}

fn test_rename_forwarded_parameter_updates_named_argument() {
	dir := rename_temp_dir('param-forward')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'base.vcss': '@mixin button($bg: #333) { color: $bg; }\n'
		'lib.vcss':  '@forward "base.vcss";\n'
		'main.vcss': '@use "lib.vcss" as l;\n.a { @include l.button($bg: red); }\n'
	})
	src := os.read_file(os.join_path(dir, 'base.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'base.vcss', src, 1, col_of(src, 1, 'bg'), 'background')!
	assert edits.len == 3
	mut named := false
	for edit in edits {
		if edit.path == abs_norm(os.join_path(dir, 'main.vcss')) {
			assert edit.text == 'background'
			named = true
		}
	}
	assert named
}

fn test_find_references_includes_named_argument() {
	dir := rename_temp_dir('param-refs')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '@mixin m($size: 1px) { width: $size; }\n.a { @include m($size: 2px); }\n'
	path := os.join_path(dir, 'main.vcss')
	refs := vcss.find_references(path, src, 1, col_of(src, 1, 'size'), roots: [dir])!
	assert refs.len == 3
	mut named := false
	for ref in refs {
		if ref.span.line == 2 {
			named = true
		}
	}
	assert named
}

fn test_prepare_rename_from_named_argument() {
	dir := rename_temp_dir('param-prepare')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '@mixin m($size: 1px) { width: $size; }\n.a { @include m($size: 2px); }\n'
	path := os.join_path(dir, 'main.vcss')
	res := vcss.prepare_rename(path, src, 2, col_of(src, 2, 'size'), roots: [dir]) or {
		panic('no symbol')
	}
	assert res.placeholder == 'size'
	assert res.span.line == 2
}

fn test_rename_loop_variable() {
	dir := rename_temp_dir('loop')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '@each $i in [1, 2] { .a { width: $i; } }\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'i'), 'index')!
	assert edits.len == 2
}

fn test_rename_content_parameter() {
	dir := rename_temp_dir('content')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '@mixin m { @content; }\n@include m using ($x) { width: $x; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 2, col_of(src, 2, 'x'), 'value')!
	assert edits.len == 2
}

fn test_rename_mixin() {
	dir := rename_temp_dir('mixin')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '@mixin button { color: red; }\n.a { @include button; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'button'), 'btn')!
	assert edits.len == 2
	assert edits[1].text == 'btn'
}

fn test_rename_namespaced_variable_across_files() {
	dir := rename_temp_dir('ns')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'tokens.vcss': '$brand := red;\n'
		'main.vcss':   '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n'
	})
	src := os.read_file(os.join_path(dir, 'main.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'main.vcss', src, 2, col_of(src, 2, 'brand'), 'primary')!
	assert edits.len == 2
	assert edits[0].path == abs_norm(os.join_path(dir, 'main.vcss'))
	assert edits[0].text == 'primary'
	assert edits[1].path == abs_norm(os.join_path(dir, 'tokens.vcss'))
}

fn test_rename_use_with_config_key() {
	dir := rename_temp_dir('config')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'tokens.vcss': '$brand := red;\n'
		'main.vcss':   '@use "tokens.vcss" with ($brand: blue);\n.a { color: tokens.$brand; }\n'
	})
	src := os.read_file(os.join_path(dir, 'tokens.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'tokens.vcss', src, 1, col_of(src, 1, 'brand'), 'primary')!
	assert edits.len == 3
	mut config_edit := false
	for edit in edits {
		if edit.path == abs_norm(os.join_path(dir, 'main.vcss')) && edit.span.line == 1 {
			config_edit = true
			assert edit.text == 'primary'
		}
	}
	assert config_edit
}

fn test_rename_forward_prefix() {
	dir := rename_temp_dir('prefix')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'base.vcss': '$gap := 4px;\n'
		'lib.vcss':  '@forward "base.vcss" as p-*;\n'
		'main.vcss': '@use "lib.vcss" as l;\n.a { margin: l.$p-gap; }\n'
	})
	src := os.read_file(os.join_path(dir, 'base.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'base.vcss', src, 1, col_of(src, 1, 'gap'), 'space')!
	assert edits.len == 2
	mut ref_edit := false
	for edit in edits {
		if edit.path == abs_norm(os.join_path(dir, 'main.vcss')) {
			ref_edit = true
			assert edit.text == 'p-space'
		}
	}
	assert ref_edit
}

fn test_rename_forward_show_and_hide() {
	dir := rename_temp_dir('forward-names')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'base.vcss': '$gap := 4px;\n'
		'lib.vcss':  '@forward "base.vcss" show $gap;\n@forward "base.vcss" hide $gap;\n'
	})
	src := os.read_file(os.join_path(dir, 'base.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'base.vcss', src, 1, col_of(src, 1, 'gap'), 'space')!
	assert edits.len == 3
	mut forward_edits := 0
	for edit in edits {
		if edit.path == abs_norm(os.join_path(dir, 'lib.vcss')) {
			forward_edits++
			assert edit.text == 'space'
		}
	}
	assert forward_edits == 2
}

fn test_rename_namespaced_mixin() {
	dir := rename_temp_dir('ns-mixin')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'mix.vcss':  '@mixin button { color: red; }\n'
		'main.vcss': '@use "mix.vcss" as m;\n.a { @include m.button; }\n'
	})
	src := os.read_file(os.join_path(dir, 'main.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'main.vcss', src, 2, col_of(src, 2, 'button'), 'btn')!
	assert edits.len == 2
	assert edits[0].path == abs_norm(os.join_path(dir, 'main.vcss'))
	assert edits[1].path == abs_norm(os.join_path(dir, 'mix.vcss'))
}

fn test_rename_namespace_alias() {
	dir := rename_temp_dir('alias')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'tokens.vcss': '$brand := red;\n'
		'main.vcss':   '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n'
	})
	src := os.read_file(os.join_path(dir, 'main.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 't;'), 'tokens')!
	assert edits.len == 2
	for edit in edits {
		assert edit.text == 'tokens'
		assert edit.path == abs_norm(os.join_path(dir, 'main.vcss'))
	}
}

fn test_rename_rejects_collision() {
	dir := rename_temp_dir('collision')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$a := 1;\n$b := 2;\n'
	path := os.join_path(dir, 'main.vcss')
	vcss.rename_symbol(path, src, 1, col_of(src, 1, 'a'), 'b', roots: [dir]) or {
		assert err.msg().contains('already defined')
		return
	}
	assert false, 'expected a collision error'
}

fn test_rename_rejects_invalid_identifier() {
	dir := rename_temp_dir('invalid')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$a := 1;\n'
	path := os.join_path(dir, 'main.vcss')
	vcss.rename_symbol(path, src, 1, col_of(src, 1, 'a'), '1bad', roots: [dir]) or {
		assert err.msg().contains('invalid identifier')
		return
	}
	assert false, 'expected an invalid identifier error'
}

fn test_prepare_rename_returns_none_off_symbol() {
	dir := rename_temp_dir('prepare')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'main.vcss')
	if _ := vcss.prepare_rename(path, '  \n', 1, 1, roots: [dir]) {
		assert false, 'expected no symbol'
	}
}

fn test_prepare_rename_placeholder() {
	dir := rename_temp_dir('prepare-ok')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$brand := red;\n'
	path := os.join_path(dir, 'main.vcss')
	res := vcss.prepare_rename(path, src, 1, col_of(src, 1, 'brand'), roots: [dir]) or {
		panic('no symbol')
	}
	assert res.placeholder == 'brand'
	assert res.edits.len == 0
	assert res.span.line == 1
}

fn test_rename_assignment_target() {
	dir := rename_temp_dir('assignment')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$x := 1;\n.a { $x = 2; color: $x; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'x'), 'y')!
	assert edits.len == 3
}

fn test_rename_use_with_prefixed_key() {
	dir := rename_temp_dir('config-prefix')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'base.vcss': '$gap := 4px;\n'
		'lib.vcss':  '@forward "base.vcss" as p-*;\n'
		'main.vcss': '@use "lib.vcss" with ($p-gap: 8px);\n.a { margin: lib.$p-gap; }\n'
	})
	src := os.read_file(os.join_path(dir, 'base.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'base.vcss', src, 1, col_of(src, 1, 'gap'), 'space')!
	assert edits.len == 3
	for edit in edits {
		if edit.path == abs_norm(os.join_path(dir, 'main.vcss')) {
			assert edit.text == 'p-space'
		}
	}
}

fn test_rename_forward_with_config_key() {
	dir := rename_temp_dir('forward-config')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'base.vcss': '$gap := 4px;\n'
		'lib.vcss':  '@forward "base.vcss" with ($gap: 8px);\n'
	})
	src := os.read_file(os.join_path(dir, 'base.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'base.vcss', src, 1, col_of(src, 1, 'gap'), 'space')!
	assert edits.len == 2
	for edit in edits {
		if edit.path == abs_norm(os.join_path(dir, 'lib.vcss')) {
			assert edit.text == 'space'
		}
	}
}

fn test_rename_forward_show_mixin() {
	dir := rename_temp_dir('forward-mixin')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'base.vcss': '@mixin button { color: red; }\n'
		'lib.vcss':  '@forward "base.vcss" show button;\n'
	})
	src := os.read_file(os.join_path(dir, 'base.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'base.vcss', src, 1, col_of(src, 1, 'button'), 'btn')!
	assert edits.len == 2
	for edit in edits {
		if edit.path == abs_norm(os.join_path(dir, 'lib.vcss')) {
			assert edit.text == 'btn'
		}
	}
}

fn test_rename_prefixed_mixin_include() {
	dir := rename_temp_dir('prefix-mixin')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'base.vcss': '@mixin button { color: red; }\n'
		'lib.vcss':  '@forward "base.vcss" as p-*;\n'
		'main.vcss': '@use "lib.vcss" as l;\n.a { @include l.p-button; }\n'
	})
	src := os.read_file(os.join_path(dir, 'base.vcss')) or { panic(err.msg()) }
	edits := rename_edits(dir, 'base.vcss', src, 1, col_of(src, 1, 'button'), 'btn')!
	assert edits.len == 2
	for edit in edits {
		if edit.path == abs_norm(os.join_path(dir, 'main.vcss')) {
			assert edit.text == 'p-btn'
		}
	}
}

fn test_rename_inside_url_and_string_interpolation() {
	dir := rename_temp_dir('url')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$path := "a.png";\n.a { background: url(#{$path}); content: "#{$path}"; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'path'), 'file')!
	assert edits.len == 3
}

fn test_rename_inside_url_in_variable_value() {
	dir := rename_temp_dir('url-value')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$path := "a.png";\n$bg := url(#{$path});\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'path'), 'file')!
	assert edits.len == 2
}

fn test_rename_without_roots_uses_current_directory() {
	dir := rename_temp_dir('no-roots')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'tokens.vcss': '$brand := red;\n'
		'main.vcss':   '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n'
	})
	main := os.join_path(dir, 'main.vcss')
	src := os.read_file(main) or { panic(err.msg()) }
	res := vcss.rename_symbol(main, src, 2, col_of(src, 2, 'brand'), 'primary')!
	assert res.edits.len == 2
}

fn test_rename_allows_unreferenced_loop_shadow() {
	dir := rename_temp_dir('precise-loop-ok')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$a := 1;\n@each $b in [1] { .x { width: $b; } }\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'a'), 'b')!
	assert edits.len == 1
}

fn test_rename_rejects_loop_capture() {
	dir := rename_temp_dir('precise-loop-bad')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$a := 1;\n@each $b in [1] { .x { color: $a; } }\n'
	path := os.join_path(dir, 'main.vcss')
	vcss.rename_symbol(path, src, 1, col_of(src, 1, 'a'), 'b', roots: [dir]) or {
		assert err.msg().contains('change the meaning')
		return
	}
	assert false, 'expected a capture error'
}

fn test_rename_rejects_outer_capture() {
	dir := rename_temp_dir('precise-outer')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$b := 0;\n.a {$a := 1; color: $b; }\n'
	path := os.join_path(dir, 'main.vcss')
	vcss.rename_symbol(path, src, 2, col_of(src, 2, 'a :='), 'b', roots: [dir]) or {
		assert err.msg().contains('change the meaning')
		return
	}
	assert false, 'expected a capture error'
}

fn test_rename_allows_unreferenced_outer_shadow() {
	dir := rename_temp_dir('precise-outer-ok')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$b := 0;\n.a {$a := 1; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 2, col_of(src, 2, 'a :='), 'b')!
	assert edits.len == 1
}

fn test_rename_rejects_parameter_capture() {
	dir := rename_temp_dir('precise-param')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$a := 1;\n@mixin m($b) { color: $a; }\n'
	path := os.join_path(dir, 'main.vcss')
	vcss.rename_symbol(path, src, 1, col_of(src, 1, 'a'), 'b', roots: [dir]) or {
		assert err.msg().contains('change the meaning')
		return
	}
	assert false, 'expected a capture error'
}

fn test_rename_allows_unreferenced_parameter_shadow() {
	dir := rename_temp_dir('precise-param-ok')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$a := 1;\n@mixin m($b) { color: red; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'a'), 'b')!
	assert edits.len == 1
}

fn test_rename_allows_shadowing_outer_name() {
	dir := rename_temp_dir('precise-shadow-ok')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$b := 0;\n.a {$a := 1; color: $a; }\n'
	edits := rename_edits(dir, 'main.vcss', src, 2, col_of(src, 2, 'a :='), 'b')!
	assert edits.len == 2
}

fn test_rename_inside_selector_and_property_interpolation() {
	dir := rename_temp_dir('interp-sites')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$name := foo;\n$prop := color;\n.#{$name} { #{$prop}: red; }\n'
	name_edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'name'), 'bar')!
	assert name_edits.len == 2
	prop_edits := rename_edits(dir, 'main.vcss', src, 2, col_of(src, 2, 'prop'), 'attribute')!
	assert prop_edits.len == 2
}

fn test_rename_inside_warn_interpolation() {
	dir := rename_temp_dir('interp-warn')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$x := 1;\n@warn "x=#{$x}";\n'
	edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'x'), 'value')!
	assert edits.len == 2
}

fn test_rename_parameter_default() {
	dir := rename_temp_dir('param-default')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$base := 1;\n@mixin m($x: $base) { width: $x; }\n'
	base_edits := rename_edits(dir, 'main.vcss', src, 1, col_of(src, 1, 'base'), 'root')!
	assert base_edits.len == 2
	param_edits := rename_edits(dir, 'main.vcss', src, 2, col_of(src, 2, 'x:'), 'size')!
	assert param_edits.len == 2
}

fn test_find_references_across_modules() {
	dir := rename_temp_dir('refs-module')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'tokens.vcss': '$brand := red;\n'
		'main.vcss':   '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n'
	})
	tokens_src := '$brand := red;\n'
	tokens_path := os.join_path(dir, 'tokens.vcss')
	refs := vcss.find_references(tokens_path, tokens_src, 1, col_of(tokens_src, 1, 'brand'),
		roots: [dir]
	)!
	assert refs.len == 2
	mut paths := []string{}
	for r in refs {
		paths << os.file_name(r.path)
	}
	assert 'tokens.vcss' in paths
	assert 'main.vcss' in paths
	without_decl := vcss.find_references(tokens_path, tokens_src, 1, col_of(tokens_src, 1,
		'brand'),
		roots:               [dir]
		include_declaration: false
	)!
	assert without_decl.len == 1
}

fn test_document_highlights_local() {
	dir := rename_temp_dir('highlights')
	defer {
		os.rmdir_all(dir) or {}
	}
	src := '$x := 1;\n.a { color: $x; }\n'
	path := os.join_path(dir, 'main.vcss')
	spans := vcss.document_highlights(path, src, 2, col_of(src, 2, 'x'))!
	assert spans.len == 2
	assert spans[0].line == 1
	assert spans[1].line == 2
}

fn test_workspace_symbols_query() {
	dir := rename_temp_dir('symbols')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'tokens.vcss': '$brand := red;\n$space := 4px;\n'
		'main.vcss':   '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n'
	})
	symbols := vcss.workspace_symbols('brand', roots: [dir])!
	assert symbols.len == 1
	assert symbols[0].name == 'brand'
	assert os.file_name(symbols[0].path) == 'tokens.vcss'
}

fn test_workspace_cache_invalidates_changed_file() {
	dir := rename_temp_dir('cache')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'tokens.vcss': '$brand := red;\n'
	})
	mut cache := vcss.new_workspace_cache()
	first := vcss.workspace_symbols('brand', roots: [dir], cache: cache)!
	assert first.len == 1
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$other := blue;\n') or {
		panic(err.msg())
	}
	second := vcss.workspace_symbols('other', roots: [dir], cache: cache)!
	assert second.len == 1
	assert second[0].name == 'other'
	old := vcss.workspace_symbols('brand', roots: [dir], cache: cache)!
	assert old.len == 0
}

fn test_rename_public_to_private_is_rejected() {
	dir := rename_temp_dir('public-private')
	defer {
		os.rmdir_all(dir) or {}
	}
	write_rename_files(dir, {
		'lib.vcss': '$brand := red;\n'
		'app.vcss': '@use "lib.vcss";\n.a { color: lib.$brand; }\n'
	})
	path := os.join_path(dir, 'lib.vcss')
	src := os.read_file(path) or { panic(err.msg()) }
	vcss.rename_symbol(path, src, 1, col_of(src, 1, 'brand'), '_brand', roots: [dir]) or {
		assert err.msg().contains('private name')
		return
	}
	assert false, 'expected a public-to-private rename error'
}

fn test_root_for_path_never_returns_empty_for_a_real_file() {
	dir := rename_temp_dir('root-outside')
	defer {
		os.rmdir_all(dir) or {}
	}
	inside := os.join_path(dir, 'a.vcss')
	assert vcss.root_for_path([dir], inside) == os.real_path(dir)
	outside := os.join_path(os.temp_dir(), 'outside-root-probe.vcss')
	assert vcss.root_for_path([dir], outside) == os.real_path(os.temp_dir())
}
