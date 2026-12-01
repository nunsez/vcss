module vcss

fn scan_fragment_of(src string) CssFragment {
	lines := src.split_into_lines()
	mut lx := new_lexer(src, '<stdin>', 0, 1, 1, lines)
	toks := lx.tokenize()
	mut out := []Token{}
	for t in toks {
		if t.kind != .eof {
			out << t
		}
	}
	return fragment_from_tokens(out, '<stdin>')
}

fn test_scan_selector_fragment_splits_top_level_commas() {
	scan := scan_selector_fragment(scan_fragment_of('.a, .b, .c'))
	assert scan.valid
	assert scan.parts == ['.a', '.b', '.c']
	assert scan.parent_refs.len == 0
}

fn test_scan_selector_fragment_keeps_commas_inside_functions() {
	scan := scan_selector_fragment(scan_fragment_of(':is(.a, .b), .c'))
	assert scan.valid
	assert scan.parts == [':is(.a, .b)', '.c']
}

fn test_scan_selector_fragment_finds_parent_refs() {
	scan := scan_selector_fragment(scan_fragment_of('&:hover, .x'))
	assert scan.valid
	assert scan.parts == ['&:hover', '.x']
	assert scan.parent_refs.len == 1
	assert scan.text[scan.parent_refs[0]] == `&`

	attr := scan_selector_fragment(scan_fragment_of('[data-x="&"]'))
	assert attr.valid
	assert attr.parent_refs.len == 0
}

fn test_scan_selector_fragment_rejects_structure() {
	scan := scan_selector_fragment(scan_fragment_of('a; b'))
	assert !scan.valid
	assert scan.error.contains('structure')
}

fn test_compile_flatten_keeps_is_arguments_together() {
	out := compile('.a, .b { &:is(.x, .y) { color: red; } }', '<stdin>', flatten: true)!
	assert out.contains('.a:is(.x, .y), .b:is(.x, .y) { color: red; }')
}
