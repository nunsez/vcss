module vcss

fn fragment_of(src string) CssFragment {
	lines := src.split_into_lines()
	mut lx := new_lexer(src, '<stdin>', 0, 1, 1, lines)
	toks := lx.tokenize()
	mut out := []Token{}
	for t in toks {
		if t.kind != .eof {
			out << t
		}
	}
	return fragment_from_tokens(out)
}

fn test_fragment_roundtrips_exact_text() {
	for src in ['color: red', '--x: { color: red }', 'calc(100% - 8px)', '&:hover,\n&:focus',
		'"a#{$x}b"'] {
		f := fragment_of(src)
		assert fragment_text(f) == src
	}
}

fn test_fragment_bridge_namespace_and_interpolation() {
	f := fragment_of('ns.$brand')
	assert fragment_has_substitution(f)
	assert f.tree.bridges.len == 1
	assert f.tree.bridges[0].namespace == 'ns'
	assert f.tree.bridges[0].name == 'brand'
	assert fragment_tokens(f).len == 0
	assert fragment_text(f) == 'ns.$brand'

	interp := fragment_of('"a#{$x}b"')
	assert fragment_has_substitution(interp)
	assert interp.tree.bridges.len == 0
	assert interp.tree.nodes[0].token.kind == .str_lit
}

fn test_fragment_block_close_whitespace() {
	f := fragment_of('{ color: red }')
	assert fragment_text(f) == '{ color: red }'
	block := f.tree.node(f.tree.children[int(f.tree.root_start)])
	assert block.close_pre_ws == ' '
	assert !block.is_unclosed()
}

fn test_fragment_empty() {
	f := fragment_from_tokens([]Token{})
	assert fragment_empty(f)
	assert fragment_text(f) == ''
	assert fragment_text_strip_first(f) == ''
}
