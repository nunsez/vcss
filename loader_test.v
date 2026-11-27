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
