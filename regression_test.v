module vcss

import os

fn regression_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-${name}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn test_jsdoc_pragma_comment_is_removed_from_css() {
	src := '/*\n * @vcss: flatten\n */\n.a { &__b { x: y; } }\n'
	out := compile(src, '<stdin>')!
	assert !out.contains('@vcss')
	assert out.contains('.a__b')
}

fn test_raw_css_comment_does_not_trigger_placement_check() {
	dir := regression_temp_dir('raw-comment')
	defer { os.rmdir_all(dir) or {} }
	os.write_file(os.join_path(dir, 'x.css'), '/*\n@import url("x");\n*/\n.a { color: red; }\n') or {
		panic(err.msg())
	}
	entry := os.join_path(dir, 'main.vcss')
	os.write_file(entry, '@use "x.css";\n') or { panic(err.msg()) }
	out := compile_file_result(entry)!
	assert out.css.contains('color: red')
}

fn test_raw_css_real_import_is_still_rejected() {
	dir := regression_temp_dir('raw-import')
	defer { os.rmdir_all(dir) or {} }
	os.write_file(os.join_path(dir, 'x.css'), '@import url("x");\n.a { color: red; }\n') or {
		panic(err.msg())
	}
	entry := os.join_path(dir, 'main.vcss')
	os.write_file(entry, '@use "x.css";\n') or { panic(err.msg()) }
	if _ := compile_file_result(entry) {
		assert false, 'expected placement-sensitive at-rule error'
	} else {
		assert err.msg().contains('placement-sensitive')
	}
}

fn test_tokens_survive_module_cache_hit() {
	dir := regression_temp_dir('token-cache')
	defer { os.rmdir_all(dir) or {} }
	os.write_file(os.join_path(dir, 'm.vcss'), '$x: red;\n') or { panic(err.msg()) }
	entry := os.join_path(dir, 'main.vcss')
	src := '@use "m.vcss";\n.a { color: m.$x; }\n'
	cache := new_module_cache()
	first := compile_result(src, entry, cache: cache, tokens: true)!
	second := compile_result(src, entry, cache: cache, tokens: true)!
	assert first.tokens.len == 1
	assert second.tokens.len == 1
	assert first.tokens[0].name == 'x'
	assert second.tokens[0].name == 'x'
}

fn test_collect_workspace_files_respects_max_files() {
	dir := regression_temp_dir('workspace-max')
	defer { os.rmdir_all(dir) or {} }
	for i in 0 .. 5 {
		os.write_file(os.join_path(dir, 'f${i}.vcss'), '.a { x: y; }\n') or { panic(err.msg()) }
	}
	files, truncated := collect_workspace_files([dir], map[string]string{}, 2)
	assert files.len <= 2
	assert truncated
}

fn test_total_collection_limit_catches_nested_ranges() {
	mut src := '$l: ['
	for i in 0 .. 120 {
		if i > 0 {
			src += ', '
		}
		src += '[1..10000]'
	}
	src += '];\n.a { x: y; }\n'
	if _ := compile(src, '<stdin>') {
		assert false, 'expected total collection limit error'
	} else {
		assert err.msg().contains('total collection limit')
	}
}

fn test_fmt_depth_limit() {
	if _ := format_source('{'.repeat(max_fmt_depth + 1), '<stdin>', '  ') {
		assert false, 'expected formatter depth limit error'
	} else {
		assert err.msg().contains('nesting is too deep')
	}
}

fn test_fmt_indent_limit() {
	if _ := format_source('.a { x: y; }\n', '<stdin>', ' '.repeat(max_fmt_indent_bytes + 1)) {
		assert false, 'expected formatter indent limit error'
	} else {
		assert err.msg().contains('indent is too long')
	}
}
