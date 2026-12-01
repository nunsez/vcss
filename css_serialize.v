module vcss

import strings

// This file serializes the component-value tree back to CSS text. Because the
// tokenizer keeps every byte, serialization is exact: a parsed tree always
// reproduces its source. The same tree drives the debug JSON dump.

const css_hex_digits = '0123456789abcdef'

fn css_close_delim(open string) u8 {
	if open.len == 0 {
		return 0
	}
	return match open[0] {
		`{` { `}` }
		`[` { `]` }
		else { `)` }
	}
}

// serialize returns the exact CSS text the tree was parsed from.
pub fn (t &CssTree) serialize() string {
	mut b := strings.Builder{}
	t.write_nodes(mut b, t.root_start, t.root_count)
	return b.str()
}

fn (t &CssTree) write_nodes(mut b strings.Builder, start i32, count i32) {
	if count <= 0 || start < 0 {
		return
	}
	first := int(start)
	if first >= t.children.len {
		return
	}
	mut last := first + int(count)
	if last > t.children.len {
		last = t.children.len
	}
	for i in first .. last {
		t.write_node(mut b, t.children[i])
	}
}

fn (t &CssTree) write_node(mut b strings.Builder, id i32) {
	if id < 0 || int(id) >= t.nodes.len {
		return
	}
	n := t.nodes[int(id)]
	b.write_string(n.pre_ws)
	match n.kind {
		.preserved_token, .lang_ref, .lang_interp {
			b.write_string(n.text)
		}
		.function {
			b.write_string(n.text)
			t.write_nodes(mut b, n.children_start, n.children_count)
			if !n.is_unclosed() {
				b.write_string(n.close_pre_ws)
				b.write_u8(`)`)
			}
		}
		.simple_block {
			b.write_string(n.text)
			t.write_nodes(mut b, n.children_start, n.children_count)
			if !n.is_unclosed() {
				b.write_string(n.close_pre_ws)
				b.write_u8(css_close_delim(n.text))
			}
		}
	}
}

fn css_write_json_string(mut b strings.Builder, s string) {
	b.write_u8(`"`)
	for r in s.runes() {
		match r {
			`"` { b.write_string('\\"') }
			`\\` { b.write_string('\\\\') }
			`\n` { b.write_string('\\n') }
			`\r` { b.write_string('\\r') }
			`\t` { b.write_string('\\t') }
			else {
				if int(r) < 0x20 {
					b.write_string('\\u00')
					b.write_u8(css_hex_digits[int(r) >> 4])
					b.write_u8(css_hex_digits[int(r) & 0xf])
				} else {
					b.write_rune(r)
				}
			}
		}
	}
	b.write_u8(`"`)
}

fn (t &CssTree) write_json_node(mut b strings.Builder, id i32, depth int) {
	if depth > max_css_json_depth {
		b.write_string('{"kind":"truncated"}')
		return
	}
	if id < 0 || int(id) >= t.nodes.len {
		b.write_string('null')
		return
	}
	n := t.nodes[int(id)]
	b.write_string('{"kind":"')
	b.write_string(cv_kind_name(n.kind))
	b.write_string('","token_kind":"')
	b.write_string(css_token_kind_name(n.token_kind))
	b.write_string('","text":')
	css_write_json_string(mut b, n.text)
	b.write_string(',"pos":[')
	b.write_string(n.pos.start.str())
	b.write_u8(`,`)
	b.write_string(n.pos.end.str())
	b.write_string('],"children":[')
	if n.children_count > 0 && n.children_start >= 0 {
		first := int(n.children_start)
		for k in 0 .. int(n.children_count) {
			idx := first + k
			if idx < 0 || idx >= t.children.len {
				continue
			}
			if k > 0 {
				b.write_u8(`,`)
			}
			t.write_json_node(mut b, t.children[idx], depth + 1)
		}
	}
	b.write_string(']}')
}

// css_tree_json renders the tree as a nested JSON document for debugging.
pub fn css_tree_json(tree &CssTree) string {
	mut b := strings.Builder{}
	b.write_string('{"kind":"root","children":[')
	first := int(tree.root_start)
	for k in 0 .. int(tree.root_count) {
		idx := first + k
		if idx < 0 || idx >= tree.children.len {
			continue
		}
		if k > 0 {
			b.write_u8(`,`)
		}
		tree.write_json_node(mut b, tree.children[idx], 0)
	}
	b.write_string(']}')
	return b.str()
}
