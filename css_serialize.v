module vcss

import strings

// This file serializes the component-value tree back to CSS text. Because the
// tokenizer keeps every byte, serialization is exact: a parsed tree always
// reproduces its source.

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
				b.write_string(')')
			}
		}
		.simple_block {
			b.write_string(n.text)
			t.write_nodes(mut b, n.children_start, n.children_count)
			if !n.is_unclosed() {
				b.write_string(n.close_pre_ws)
				b.write_string(css_open_close(n.text))
			}
		}
	}
}
