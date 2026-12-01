module vcss

import os

fn css_golden_css_files() []string {
	base := os.join_path(os.dir(@FILE), 'tests', 'golden')
	mut out := []string{}
	mut stack := [base]
	for stack.len > 0 {
		dir := stack.pop()
		entries := os.ls(dir) or { []string{} }
		for entry in entries {
			path := os.join_path(dir, entry)
			if os.is_dir(path) {
				stack << path
			} else if entry.ends_with('.css') {
				out << path
			}
		}
	}
	out.sort()
	return out
}

fn test_css_roundtrip_golden() {
	files := css_golden_css_files()
	assert files.len > 0, 'no CSS golden files found'
	for path in files {
		src := os.read_file(path) or { panic(err.msg()) }
		res := parse_css(src)
		assert res.errors.len == 0, '${path}: ${res.errors}'
		assert res.tree.serialize() == src, '${path}: round-trip mismatch'
	}
}

fn test_css_roundtrip_cases() {
	cases := [
		'',
		'a',
		'  a  ',
		'/* c */ .a { color: red; }',
		'@media (min-width: 40em) { .a { color: red; } }',
		r'a { content: "x\""; }',
		r"a { content: 'x'; }",
		r'a { background: url("x.png") no-repeat; }',
		r'a { background: url(x.png); }',
		'a { width: calc(100% - 8px); }',
		':root { --x: { color: red }; }',
		r'a { x: \62 c; }',
		r'a::before { content: "\2014"; }',
		'<!-- a -->',
		'a { x: 1e3px; }',
		'a { x: .5%; }',
		'a { x: -1.5em; }',
		r'.link[href$=".pdf"] { x: y; }',
		r'@font-face { font-family: "X"; src: url(x.woff2); }',
		r'a { x: #06c; }',
		r'a { x: 0 1px 2px rgb(0 0 0 / 20%); }',
	]
	for src in cases {
		res := parse_css(src)
		assert res.errors.len == 0, '${src}: ${res.errors}'
		assert res.tree.serialize() == src, 'round-trip mismatch: ${src}'
		again := parse_css(res.tree.serialize())
		assert again.errors.len == 0, '${src}: reparse errors ${again.errors}'
		assert again.tree.serialize() == src, 'reparse mismatch: ${src}'
	}
}

fn test_css_tree_shape() {
	res := parse_css('a { width: calc(100% - 8px); }')
	assert res.errors.len == 0
	mut functions := 0
	mut blocks := 0
	for n in res.tree.nodes {
		match n.kind {
			.function {
				functions++
				assert n.text == 'calc('
				assert n.children_count == 5, 'calc children: ${n.children_count}'
			}
			.simple_block {
				blocks++
			}
			else {}
		}
	}
	assert functions == 1
	assert blocks == 1
}

fn test_css_parse_errors() {
	for src in ['a { color: red;', 'a { content: "x; }', '/* x', 'a { width: calc(1px; }'] {
		res := parse_css(src)
		assert res.errors.len > 0, 'expected an error for: ${src}'
		assert res.tree.serialize() == src, 'broken input must still round-trip: ${src}'
	}
}

fn test_css_tree_bounds() {
	t := CssTree{}
	assert t.node(0).kind == .preserved_token
	assert t.node(-1).kind == .preserved_token
	assert t.children_of(t.node(0)).len == 0
	assert t.serialize() == ''
}

fn test_css_tree_json() {
	res := parse_css('a { width: calc(1px); }')
	assert res.errors.len == 0
	doc := css_tree_json(res.tree)
	assert doc.starts_with('{"kind":"root","children":[')
	assert doc.ends_with(']}')
	assert doc.contains('"kind":"function"')
	assert doc.contains('"kind":"simple_block"')
	assert doc.contains('"text":"calc("')
}

fn test_css_deep_nesting_is_bounded() {
	mut src := ''
	for _ in 0 .. max_css_component_depth + 8 {
		src += '('
	}
	res := parse_css(src)
	assert res.errors.len > 0
	assert res.tree.serialize() == src
}

struct CssFuzzState {
mut:
	value u64
}

fn (mut s CssFuzzState) next() u64 {
	s.value ^= s.value << 13
	s.value ^= s.value >> 7
	s.value ^= s.value << 17
	return s.value
}

// Round-trip is an unconditional invariant: any input, valid or broken, must
// serialize back to itself.
fn test_validate_css_fragment_physical() {
	assert (validate_css_fragment('0 1px 2px', .physical) or { '' }) == ''
	assert (validate_css_fragment('calc(1px)', .physical) or { '' }) == ''
	assert (validate_css_fragment('a\\;b', .physical) or { '' }) == ''
	assert (validate_css_fragment('a\\', .physical) or { '' }) == 'interpolated value ends with a backslash'
	assert (validate_css_fragment('a\\\\', .physical) or { '' }) == ''
	assert (validate_css_fragment('a;b', .physical) or { '' }) == 'interpolated value breaks the surrounding structure'
	assert (validate_css_fragment('a{b}', .physical) or { '' }) == 'interpolated value breaks the surrounding structure'
	assert (validate_css_fragment('a]b', .physical) or { '' }) == 'interpolated value breaks the surrounding structure'
	assert (validate_css_fragment('a/*', .physical) or { '' }) == 'interpolated value contains an unclosed comment'
}

fn test_validate_css_fragment_logical() {
	assert (validate_css_fragment('0 1px 2px', .logical) or { '' }) == ''
	assert (validate_css_fragment('#{a}', .logical) or { '' }) == ''
	assert (validate_css_fragment('#{a{b}}', .logical) or { '' }) == ''
	assert (validate_css_fragment('a;b', .logical) or { '' }) == 'interpolated value breaks the surrounding structure'
	// A backslash is literal in logical text, so it cannot hide a semicolon.
	assert (validate_css_fragment('a\\;b', .logical) or { '' }) == 'interpolated value breaks the surrounding structure'
	assert (validate_css_fragment('a{b}', .logical) or { '' }) == 'interpolated value breaks the surrounding structure'
	assert (validate_css_fragment('a\\', .logical) or { '' }) == 'interpolated value ends with a backslash'
}

fn test_css_roundtrip_random() {
	mut state := CssFuzzState{
		value: u64(0x2545f4914f6cdd1d)
	}
	alphabet := 'abc{}[]()"\'\\/:;,@#.+-%0123456789 \t\n*!'
	for _ in 0 .. 5000 {
		state.next()
		length := int(state.next() % 48)
		mut src := ''
		for _ in 0 .. length {
			state.next()
			idx := int(state.next() % u64(alphabet.len))
			src += alphabet[idx..idx + 1]
		}
		res := parse_css(src)
		assert res.tree.serialize() == src, 'round-trip mismatch: ${src}'
	}
}
