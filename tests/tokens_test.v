module tests

import os
import vcss

fn token_report(src string) []vcss.DesignToken {
	res := vcss.compile_result(src, '<stdin>', tokens: true) or { panic(err.msg()) }
	return res.tokens
}

fn test_tokens_types_and_order() {
	toks := token_report('$b: 2px;\n$a: #06c;\n$c: 50%;\n$d: 1;\n$e: "x";\n')
	assert toks.len == 5
	assert toks[0].name == 'a'
	assert toks[0].type_ == 'text'
	assert toks[0].value == '#06c'
	assert toks[1].name == 'b'
	assert toks[1].type_ == 'dimension'
	assert toks[2].name == 'c'
	assert toks[2].type_ == 'percentage'
	assert toks[3].name == 'd'
	assert toks[3].type_ == 'number'
	assert toks[4].name == 'e'
	assert toks[4].type_ == 'text'
	assert toks[4].value == 'x'
}

fn test_tokens_list_and_map_values() {
	toks := token_report('$sizes: [sm, md, lg];\n$colors: { primary: #06c, danger: #c00 };\n')
	assert toks.len == 2
	assert toks[0].name == 'colors'
	assert toks[0].type_ == 'map'
	assert toks[0].value == '{primary: #06c, danger: #c00}'
	assert toks[1].name == 'sizes'
	assert toks[1].type_ == 'list'
	assert toks[1].value == 'sm, md, lg'
}

fn test_tokens_last_assignment_wins() {
	toks := token_report('$x: 1;\n$x: 2;\n')
	assert toks.len == 1
	assert toks[0].value == '2'
}

fn test_tokens_off_by_default() {
	res := vcss.compile_result('$x: 1;\n', '<stdin>')!
	assert res.tokens.len == 0
}

fn test_tokens_are_deterministic() {
	src := '$b: 2px;\n$a: #06c;\n'
	first := token_report(src)
	second := token_report(src)
	assert first.len == second.len
	for i in 0 .. first.len {
		assert first[i] == second[i]
	}
}

fn test_tokens_from_modules_and_config_override() {
	dir := os.join_path(os.temp_dir(), 'vcss-tokens-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	mod := os.join_path(dir, 'tokens.vcss')
	entry := os.join_path(dir, 'main.vcss')
	os.write_file(mod, '$brand: blue !default;\n$_private: 1;\n$gap: 8px;\n') or {
		panic(err.msg())
	}
	os.write_file(entry, '@use "tokens.vcss" with ($brand: red);\n.a { color: tokens.$brand; }\n') or {
		panic(err.msg())
	}
	res := vcss.compile_file_result(entry, tokens: true) or { panic(err.msg()) }
	assert res.tokens.len == 2
	assert res.tokens[0].name == 'brand'
	assert res.tokens[0].value == 'red'
	assert res.tokens[0].type_ == 'text'
	assert res.tokens[1].name == 'gap'
	assert res.tokens[1].value == '8px'
	assert res.tokens[1].type_ == 'dimension'
	for token in res.tokens {
		assert token.name != '_private'
	}
}

fn test_tokens_global_assignment_updates_root_value() {
	toks := token_report('$x: 0;\n@mixin m { $x: 1 !global; }\n@include m;\n')
	assert toks.len == 1
	assert toks[0].name == 'x'
	assert toks[0].value == '1'
}

fn test_tokens_exclude_private_names_in_entry_file() {
	toks := token_report('$_private: 1px;\n$public: 2px;\n')
	assert toks.len == 1
	assert toks[0].name == 'public'
}
