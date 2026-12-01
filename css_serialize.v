module vcss

import strings

// This file serializes the component-value tree back to CSS text. Because the
// tokenizer keeps every byte, serialization is exact: a parsed tree always
// reproduces its source.

fn css_close_delim(open string) u8 {
	if open == '' {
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
