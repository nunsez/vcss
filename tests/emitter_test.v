module tests

import os
import vcss

fn test_continuation_selector_is_reindented() {
	src := '.a {\n\t&:disabled,\n\t&[readonly] {\n\t\topacity: .6;\n\t}\n}\n'
	out := vcss.compile(src, '<stdin>')!
	assert out.contains('  &:disabled,\n  &[readonly] {')
	assert !out.contains('\t')
}

fn test_continuation_value_tracks_bracket_depth() {
	src := '.a {\n\tbackground: linear-gradient(\n\t\trgb(\n\t\t\t0 0 0 / .5\n\t\t),\n\t\tblue\n\t);\n}\n'
	out := vcss.compile(src, '<stdin>')!
	assert out.contains('  background: linear-gradient(\n    rgb(\n      0 0 0 / .5\n    ),\n    blue\n  );')
}

fn test_flatten_simple_file_is_byte_identical() {
	src := '/* head */\n.a { color: red; }\n.b,\n.c {\n  x: y;\n}\n@media (min-width: 1px) {\n  .d { e: f; }\n}\n'
	normal := vcss.compile(src, '<stdin>')!
	flat := vcss.compile(src, '<stdin>', flatten: true)!
	assert normal == flat
}

fn test_flatten_drops_parent_emptied_by_nesting() {
	src := '.a { .b { color: red; } }\n'
	out := vcss.compile(src, '<stdin>', flatten: true)!
	assert !out.contains('.a {')
	assert out.contains('.a .b { color: red; }')
}

fn test_flatten_preserves_inline_and_explicit_empty() {
	src := '.a { color: red; .b { color: blue; } }\n.c {}\n'
	out := vcss.compile(src, '<stdin>', flatten: true)!
	assert out.contains('.a {\n  color: red;\n}')
	assert out.contains('.a .b { color: blue; }')
	assert out.contains('.c {\n}')
}

fn test_overlay_is_used_for_use_and_source_index() {
	dir := os.join_path(os.temp_dir(), 'vcss-overlay-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer { os.rmdir_all(dir) or {} }
	main := os.join_path(dir, 'main.vcss')
	tokens := os.join_path(dir, 'tokens.vcss')
	os.write_file(tokens, '$other := 1;\n') or { panic(err.msg()) }
	os.write_file(main, '@use "tokens.vcss";\n.a { color: tokens.$brand; }\n') or {
		panic(err.msg())
	}
	mut base := vcss.new_disk_provider()
	mut overlay := vcss.new_overlay(base)
	overlay.set(tokens, '$brand := blue;\n')
	mut compiler := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(overlay) })
	out := compiler.compile_file(main)!
	assert out.css.contains('color: blue;')
	loaded := overlay.load(tokens) or { panic('overlay load failed') }
	index := vcss.source_index(loaded.text, tokens)
	assert index.declarations.len == 1
	assert index.declarations[0].name == 'brand'
}
