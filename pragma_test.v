module vcss

import os

fn pragma_dir(prefix string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-pragma-${prefix}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn test_pragma_is_empty() {
	assert Pragma{}.is_empty()
	mut p := Pragma{}
	p.flatten = ?bool(true)
	assert !p.is_empty()
}

fn test_pragma_flatten_enables_bem() {
	src := '// @vcss flatten\n.card {\n\tcolor: red;\n\t&__title { font-weight: bold; }\n}\n'
	out := compile(src, '<stdin>')!
	assert out == '.card {\n  color: red;\n}\n.card__title { font-weight: bold; }\n'
}

fn test_pragma_no_flatten_overrides_option() {
	src := '// @vcss no-flatten\n.a {\n\tcolor: red;\n\t.b { color: blue; }\n}\n'
	out := compile(src, '<stdin>', flatten: true)!
	assert out == '.a {\n  color: red;\n  .b { color: blue; }\n}\n'
}

fn test_pragma_explicit_values() {
	on := '// @vcss flatten = true\n.a { &__b { x: y; } }\n'
	assert compile(on, '<stdin>')!.contains('.a__b')
	off := '// @vcss flatten = false\n.a { color: red; }\n'
	assert compile(off, '<stdin>')!.contains('.a { color: red; }')
	quoted := '// @vcss flatten = "true"\n.a { &__b { x: y; } }\n'
	assert compile(quoted, '<stdin>')!.contains('.a__b')
	single := "// @vcss flatten = 'true'\n.a { &__b { x: y; } }\n"
	assert compile(single, '<stdin>')!.contains('.a__b')
}

fn test_pragma_is_not_emitted() {
	src := '// @vcss flatten\n/* keep me */\n.a { color: red; }\n'
	out := compile(src, '<stdin>')!
	assert !out.contains('@vcss')
	assert out.contains('/* keep me */')
}

fn test_pragma_warnings() {
	cases := [
		'// @vcss foo\n',
		'// @vcss flatten = maybe\n',
		'// @vcss no-flatten = 1\n',
		'// @vcss\n',
		'// @vcss: flatten\n',
		'// @vcssflatten\n',
	]
	for src in cases {
		res := compile_result(src, '<stdin>')!
		assert res.warnings.len == 1, '${src}: ${res.warnings}'
	}
}

fn test_pragma_duplicate_warns() {
	src := '// @vcss flatten\n// @vcss no-flatten\n.a { color: red; }\n'
	res := compile_result(src, '<stdin>')!
	assert res.warnings.len == 1
	assert res.warnings[0].message.contains('duplicate')
}

fn test_pragma_must_be_at_top() {
	src := '.a { color: red; }\n// @vcss flatten\n.b { &__x { color: blue; } }\n'
	check := check_source(src, '<stdin>')
	assert check.warnings.len == 1
	assert check.warnings[0].message.contains('top of the file')
	assert check.errors.len == 1
	assert check.errors[0].message.contains('requires --flatten')
}

fn test_pragma_inside_string_is_ignored() {
	src := '.a { content: "// @vcss flatten"; }\n.b { &__x { color: red; } }\n'
	check := check_source(src, '<stdin>')
	assert check.warnings.len == 0
	assert check.errors.len == 1
}

fn test_pragma_survives_after_leading_comments() {
	src := '/* copyright */\n\n// @vcss flatten\n.a { &__b { x: y; } }\n'
	out := compile(src, '<stdin>')!
	assert out.contains('.a__b')
	assert out.contains('/* copyright */')
}

fn test_workspace_diagnostics_respect_pragma() {
	parsed := parse_source('// @vcss flatten\n.card { &__el { color: red; } }\n', 'app.vcss')
	mut comp := new_compiler(CompileOptions{ fs: SourceProvider(new_disk_provider()) })
	check := comp.check_parsed(parsed)
	assert check.errors.len == 0
	assert check.warnings.len == 0
}

fn test_pragma_module_overrides_entry_mode() {
	dir := pragma_dir('modules')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'flat.vcss'), '// @vcss flatten\n.flat {\n\tcolor: red;\n\t&__el { color: blue; }\n}\n')!
	os.write_file(os.join_path(dir, 'nested.vcss'), '// @vcss no-flatten\n.nested {\n\tcolor: red;\n\t.child { color: blue; }\n}\n')!
	entry := os.join_path(dir, 'entry.vcss')
	os.write_file(entry, '@use "flat.vcss";\n@use "nested.vcss";\n.app {\n\tcolor: green;\n\t.legacy { color: black; }\n}\n')!
	out := compile_file(entry)!
	assert out.contains('.flat__el {')
	assert out.contains('  .child { color: blue; }')
	assert out.contains('  .legacy { color: black; }')
}

fn test_pragma_module_cache_keeps_modes_apart() {
	dir := pragma_dir('cache')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'plain.vcss'), '.plain {\n\tcolor: red;\n\t.el { color: blue; }\n}\n')!
	entry := os.join_path(dir, 'entry.vcss')
	entry_src := '@use "plain.vcss";\n'
	cache := new_module_cache()
	flat := compile_result(entry_src, entry, flatten: true, cache: cache)!
	nested := compile_result(entry_src, entry, cache: cache)!
	assert flat.css.contains('.plain .el {'), flat.css
	assert nested.css.contains('  .el { color: blue; }'), nested.css
	again := compile_result(entry_src, entry, flatten: true, cache: cache)!
	assert again.css == flat.css
}

fn test_pragma_in_module_is_not_emitted() {
	dir := pragma_dir('strip')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'mod.vcss'), '// @vcss flatten\n.mod {\n\t&__el { color: red; }\n}\n')!
	entry := os.join_path(dir, 'entry.vcss')
	os.write_file(entry, '@use "mod.vcss";\n')!
	out := compile_file(entry)!
	assert !out.contains('@vcss')
	assert out.contains('.mod__el')
}

fn test_pragma_is_inherited_by_included_modules() {
	dir := pragma_dir('inherit')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'helper.vcss'), '.helper {\n\t.inner { color: blue; }\n}\n')!
	os.write_file(os.join_path(dir, 'comp.vcss'), '// @vcss flatten\n@use "helper.vcss";\n.comp {\n\t&__el { color: red; }\n}\n')!
	entry := os.join_path(dir, 'entry.vcss')
	os.write_file(entry, '@use "comp.vcss";\n')!
	out := compile_file(entry)!
	assert out.contains('.helper .inner {')
	assert out.contains('.comp__el {')
}

fn test_pragma_mixin_hint_points_at_including_file() {
	dir := pragma_dir('mixin')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'mix.vcss'), '// @vcss flatten\n@mixin bem {\n\t&__el { color: red; }\n}\n')!
	entry := os.join_path(dir, 'entry.vcss')
	os.write_file(entry, '@use "mix.vcss";\n.card { @include mix.bem; }\n')!
	if _ := compile_file(entry) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('comes from a mixin')
	}
	// Enabling flatten in the including file fixes it, even though the mixin
	// lives in a file without a directive.
	os.write_file(entry, '// @vcss flatten\n@use "mix.vcss";\n.card { @include mix.bem; }\n')!
	out := compile_file(entry)!
	assert out.contains('.card__el {')
}

fn test_pragma_inside_raw_literal_is_ignored() {
	src := '$x := `// @vcss flatten`;\n.a { &__b { x: y; } }\n'
	_, warnings := parse_pragma(src, '<stdin>')
	assert warnings.len == 0
}

fn test_block_comment_pragma_is_emitted_and_warns() {
	src := '/* @vcss flatten */\n.a { color: red; }\n'
	res := compile_result(src, '<stdin>')!
	assert res.warnings.len == 1
	assert res.warnings[0].message.contains('use // comments')
	assert res.css.contains('/* @vcss flatten */')
}

fn test_block_comment_pragma_does_not_enable_flatten() {
	src := '/* @vcss flatten */\n.a { &__b { x: y; } }\n'
	check := check_source(src, '<stdin>')
	assert check.warnings.len == 1
	assert check.errors.len == 1
	assert check.errors[0].message.contains('requires --flatten')
}

fn test_jsdoc_style_block_comment_is_emitted_and_warns() {
	src := '/*\n * @vcss flatten\n */\n.a { color: red; }\n'
	res := compile_result(src, '<stdin>')!
	assert res.warnings.len == 1
	assert res.warnings[0].message.contains('use // comments')
	assert res.css.contains('@vcss flatten')
}

fn test_pragma_warnings_are_capped() {
	mut src := '.a { x: y; }\n'
	for _ in 0 .. 2000 {
		src += '// @vcss flatten\n'
	}
	_, warnings := parse_pragma(src, 'a.vcss')
	assert warnings.len <= max_errors
}

fn test_line_comment_pragma_is_a_directive() {
	src := '// @vcss flatten\n.a { &__b { x: y; } }\n'
	p, warnings := parse_pragma(src, '<stdin>')
	assert warnings.len == 0
	assert p.flatten or { false }
}

fn test_block_comment_does_not_end_header() {
	src := '/* note */\n// @vcss flatten\n.a { &__b { x: y; } }\n'
	p, warnings := parse_pragma(src, '<stdin>')
	assert warnings.len == 0
	assert p.flatten or { false }
}
