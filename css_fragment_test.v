module vcss

import strings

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
	return fragment_from_tokens(out, '<stdin>')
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
	assert interp.tree.nodes[0].lang_kind == .str_lit
}

fn test_fragment_block_close_whitespace() {
	f := fragment_of('{ color: red }')
	assert fragment_text(f) == '{ color: red }'
	block := f.tree.node(f.tree.children[int(f.tree.root_start)])
	assert block.close_pre_ws == ' '
	assert !block.is_unclosed()
}

fn test_fragment_empty() {
	f := fragment_from_tokens([]Token{}, '<stdin>')
	assert fragment_empty(f)
	assert fragment_text(f) == ''
	assert fragment_text_strip_first(f) == ''
}

fn fragment_invariants(f &CssFragment) []string {
	mut errs := []string{}
	tree := &f.tree
	if tree.root_count > 0 {
		if tree.root_start < 0 || int(tree.root_start) + int(tree.root_count) > tree.children.len {
			errs << 'root range is outside children'
		}
	}
	for i, child in tree.children {
		if child < 0 || int(child) >= tree.nodes.len {
			errs << 'children[${i}] points outside nodes'
		}
	}
	for i, n in tree.nodes {
		if n.children_count < 0 {
			errs << 'node ${i} has negative children_count'
		}
		if n.children_count > 0 {
			if n.children_start < 0 || int(n.children_start) + int(n.children_count) > tree.children.len {
				errs << 'node ${i} children range is outside children'
			}
		}
		if n.kind == .lang_ref || n.kind == .lang_interp {
			if n.bridge < 0 || int(n.bridge) >= tree.bridges.len {
				errs << 'node ${i} has an invalid bridge'
			}
		}
		if n.close_pre_ws != '' && n.kind != .simple_block && n.kind != .function {
			errs << 'node ${i} has close_pre_ws but is not a block'
		}
	}
	return errs
}

fn fragment_source_text(tokens []Token) string {
	mut b := strings.Builder{}
	for t in tokens {
		b.write_string(t.pre_ws)
		b.write_string(t.text)
	}
	return b.str()
}

const fragment_fuzz_chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789$@#{}[]();:,."\'\\/ \t\n-_%+*'

struct FragmentFuzzState {
mut:
	value u64
}

fn (mut s FragmentFuzzState) next() u64 {
	s.value ^= s.value << 13
	s.value ^= s.value >> 7
	s.value ^= s.value << 17
	return s.value
}

fn random_fragment_source(mut state FragmentFuzzState, max_len int) string {
	mut src := ''
	length := int(state.next() % u64(max_len + 1))
	for _ in 0 .. length {
		state.next()
		idx := int(state.next() % u64(fragment_fuzz_chars.len))
		src += fragment_fuzz_chars[idx..idx + 1]
	}
	return src
}

fn test_fragment_invariants() {
	for src in ['a', 'a, b', 'ns.$x', '"a#{$x}b"', '{ color: red }', 'calc(1px + 2px)',
		'--x: { color: red }'] {
		f := fragment_of(src)
		errs := fragment_invariants(&f)
		assert errs.len == 0, '${src}: ${errs}'
	}
}

fn test_fragment_fuzz_roundtrip() {
	mut state := FragmentFuzzState{
		value: u64(0x243f6a8885a308d3)
	}
	for _ in 0 .. 2000 {
		src := random_fragment_source(mut state, 80)
		lines := src.split_into_lines()
		mut lx := new_lexer(src, '<fuzz>', 0, 1, 1, lines)
		toks := lx.tokenize()
		mut body := []Token{}
		for t in toks {
			if t.kind != .eof {
				body << t
			}
		}
		f := fragment_from_tokens(body, '<stdin>')
		errs := fragment_invariants(&f)
		assert errs.len == 0, '${src}: ${errs}'
		assert fragment_text(f) == fragment_source_text(body), 'round-trip mismatch: ${src}'
	}
}

fn test_pure_css_tree_has_no_language_nodes() {
	for src in ['a { color: red; }', 'a { x: calc(1px + 2px); }', '/* c */ a { x: "y"; }'] {
		res := parse_css(src)
		assert res.errors.len == 0
		for n in res.tree.nodes {
			assert n.kind != .lang_ref && n.kind != .lang_interp
		}
		assert fragment_invariants(&CssFragment{
			tree: res.tree
		}).len == 0
	}
}
