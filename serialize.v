module vcss

import strings

// serialize renders an evaluated AST as pretty CSS (§10.1).
pub fn serialize(items []Node) string {
	mut b := strings.Builder{}
	serialize_items(mut b, items, 0)
	return b.str()
}

fn serialize_items(mut b strings.Builder, items []Node, indent int) {
	for n in items {
		serialize_node(mut b, n, indent)
	}
}

fn serialize_node(mut b strings.Builder, n Node, indent int) {
	pad := '  '.repeat(indent)
	match n {
		Rule {
			b.write_string(pad)
			b.write_string(tokens_text_strip_first(n.prelude))
			b.write_string(' {\n')
			serialize_items(mut b, n.body, indent + 1)
			b.write_string(pad)
			b.write_string('}\n')
		}
		Declaration {
			b.write_string(pad)
			b.write_string(tokens_text_strip_first(n.prelude))
			b.write_string(':')
			if n.value.len > 0 {
				b.write_string(' ')
				b.write_string(tokens_text_strip_first(n.value))
			}
			b.write_string(';\n')
		}
		CommentNode {
			b.write_string(pad)
			b.write_string(n.text)
			b.write_string('\n')
		}
		AtRule {
			b.write_string(pad)
			b.write_string('@')
			b.write_string(n.name)
			if n.prelude.len > 0 {
				b.write_string(tokens_text(n.prelude))
			}
			if n.has_body {
				b.write_string(' {\n')
				serialize_items(mut b, n.body, indent + 1)
				b.write_string(pad)
				b.write_string('}\n')
			} else {
				b.write_string(';\n')
			}
		}
		RawNode {
			b.write_string(n.text)
		}
		else {
			panic('serialize: unexpected node kind')
		}
	}
}

fn tokens_text(tokens []Token) string {
	mut b := strings.Builder{}
	for t in tokens {
		b.write_string(t.pre_ws)
		b.write_string(t.text)
	}
	return b.str()
}

fn tokens_text_strip_first(tokens []Token) string {
	mut b := strings.Builder{}
	for i, t in tokens {
		if i > 0 {
			b.write_string(t.pre_ws)
		}
		b.write_string(t.text)
	}
	return b.str()
}
