module vcss

import os

fn regression_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-${name}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn test_block_comment_is_preserved_in_css() {
	src := '/* keep me */\n.a { color: red; }\n'
	out := compile(src, '<stdin>')!
	assert out.contains('/* keep me */')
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

fn test_module_cache_hit_keeps_output() {
	dir := regression_temp_dir('token-cache')
	defer { os.rmdir_all(dir) or {} }
	os.write_file(os.join_path(dir, 'm.vcss'), '$x := red;\n') or { panic(err.msg()) }
	entry := os.join_path(dir, 'main.vcss')
	src := '@use "m.vcss";\n.a { color: m.$x; }\n'
	cache := new_module_cache()
	first := compile_result(src, entry, cache: cache)!
	second := compile_result(src, entry, cache: cache)!
	assert first.css == second.css
	assert first.deps.len == second.deps.len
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
	mut src := '$l := ['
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

fn test_line_comment_is_silent() {
	src := '// c1\n.a { x: y; }\n// c2\n.b { z: w; }\n'
	out := compile(src, '<stdin>')!
	assert !out.contains('//')
	assert out.contains('.a')
	assert out.contains('.b')
}

fn test_line_comment_between_declarations_is_silent() {
	src := '.a {\n  color: red;\n  // note\n  width: 1px;\n}\n'
	out := compile(src, '<stdin>')!
	assert !out.contains('//')
	assert out.contains('color: red;')
	assert out.contains('width: 1px;')
}

fn test_line_comment_inside_url_string_and_raw_is_literal() {
	out := compile('.a { background: url(//cdn/x.png); content: "a//b"; }\n', '<stdin>')!
	assert out.contains('url(//cdn/x.png)')
	assert out.contains('"a//b"')
	raw := compile('$x := `a // b`;\n.a { x: $x; }\n', '<stdin>')!
	assert raw.contains('a // b')
}

fn test_is_code_offset_line_comment() {
	src := '.a { color: red; // note\n}\n'
	idx := src.index('note') or { -1 }
	assert idx > 0
	assert !is_code_offset(src, idx)
	assert is_code_offset(src, 0)
	url := '.a { background: url(http://x); }\n'
	uidx := url.index('http') or { -1 }
	assert uidx > 0
	assert !is_code_offset(url, uidx)
	interp_url := '.a { background: url(#{$x}); }\n'
	iidx := interp_url.index('$x') or { -1 }
	assert iidx > 0
	assert is_code_offset(interp_url, iidx)
}

fn test_fmt_preserves_raw_literal_trailing_space() {
	src := '$font := `system-ui,   \n\t"Segoe UI"`;\n'
	out := format_source(src, '<stdin>', '\t')!
	assert out == src
}

fn test_fmt_strips_trailing_space_outside_raw_literal() {
	out := format_source('.a {   \n\tx: y;\n}\n', '<stdin>', '\t')!
	assert out == '.a {\n\tx: y;\n}\n'
}

fn test_build_code_mask_marks_comments_and_literals() {
	src := '.a { x: "a#{$v}b"; /* c */ y: `r//s`; }\n'
	mask := build_code_mask(src)
	interp := src.index('$v') or { -1 }
	assert interp > 0
	assert mask[interp]
	literal := src.index('a#') or { -1 }
	assert literal > 0
	assert !mask[literal]
	block := src.index(' c ') or { -1 }
	assert block > 0
	assert !mask[block]
	raw := src.index('r//s') or { -1 }
	assert raw > 0
	assert !mask[raw]
}

fn test_source_region_at_distinguishes_strings_and_comments() {
	src := '.a { x: "a#{$v}b"; /* c */ y: `r`; // n\n}\n'
	string_body := src.index('a#') or { -1 }
	assert source_region_at(src, string_body) == .string
	interp := src.index('$v') or { -1 }
	assert source_region_at(src, interp) == .interpolation
	block := src.index(' c ') or { -1 }
	assert source_region_at(src, block) == .comment
	line := src.index(' n') or { -1 }
	assert source_region_at(src, line) == .comment
	raw := src.index('r`') or { -1 }
	assert source_region_at(src, raw) == .raw
	code := src.index('.a') or { -1 }
	assert source_region_at(src, code) == .code
}

fn test_default_namespace_sanitizes_dotted_name() {
	assert default_module_namespace('foo.bar.vcss') == 'foo-bar'
	assert default_module_namespace('foo bar.vcss') == 'foo-bar'
	assert default_module_namespace('123.vcss') == '_23'
	assert default_module_namespace('--.vcss') == 'module'
	assert default_module_namespace('vcss:list') == 'list'
}

fn test_collect_files_ignores_symlink_cycles_and_hidden_entries() {
	dir := regression_temp_dir('collect-files')
	defer { os.rmdir_all(dir) or {} }
	os.write_file(os.join_path(dir, 'a.vcss'), '.a { x: y; }\n') or { panic(err.msg()) }
	os.write_file(os.join_path(dir, '.hidden.vcss'), '.b { x: y; }\n') or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'tokens.VCSS'), '$x := red;\n') or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'tokens.css'), '--x: red;\n') or { panic(err.msg()) }
	sub := os.join_path(dir, 'sub')
	os.mkdir_all(sub, os.MkdirParams{}) or { panic(err.msg()) }
	os.symlink(dir, os.join_path(sub, 'up')) or { return }
	result := collect_files(
		roots:           [dir]
		extensions:      ['.vcss', '.css']
		follow_symlinks: true
	)
	assert !result.truncated
	assert result.paths.len == 3
	assert result.paths.any(it.ends_with('a.vcss'))
	assert result.paths.any(it.ends_with('tokens.VCSS'))
	assert result.paths.any(it.ends_with('tokens.css'))
}

fn test_use_css_module_is_inserted_verbatim() {
	dir := regression_temp_dir('use-css')
	defer { os.rmdir_all(dir) or {} }
	os.write_file(os.join_path(dir, 'tokens.css'), '--brand: #06c;\n.base { color: var(--brand); }\n') or {
		panic(err.msg())
	}
	entry := os.join_path(dir, 'app.vcss')
	os.write_file(entry, '@use "tokens.css";\n.app { color: var(--brand); }\n') or {
		panic(err.msg())
	}
	result := compile_file_result(entry)!
	assert result.css.contains('--brand: #06c;')
	assert result.css.contains('.base { color: var(--brand); }')
	assert result.deps.any(it.ends_with('tokens.css'))
}

fn test_build_code_mask_recurses_into_nested_interpolation_literals() {
	src := '.a { content: "x #{string.replace("a  b", "c  d")} y"; }\n'
	mask := build_code_mask(src)
	nested := src.index('a  b') or { -1 }
	assert nested > 0
	assert !mask[nested]
	outer_interp := src.index('string.replace') or { -1 }
	assert outer_interp > 0
	assert mask[outer_interp]
	url := '.a { background: url(foo  bar); }\n'
	umask := build_code_mask(url)
	body := url.index('foo') or { -1 }
	assert body > 0
	assert !umask[body]
}

fn test_source_region_at_inside_nested_interpolation_literal() {
	src := '.a { content: "x #{string.replace("a  b", "c  d")} y"; }\n'
	nested := src.index('a  b') or { -1 }
	assert nested > 0
	assert source_region_at(src, nested) == .string
	interp := src.index('string.replace') or { -1 }
	assert interp > 0
	assert source_region_at(src, interp) == .interpolation
	url := '.a { background: url(foo  bar); }\n'
	body := url.index('foo') or { -1 }
	assert body > 0
	assert source_region_at(url, body) == .raw
}
