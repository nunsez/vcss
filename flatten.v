module vcss

// flatten converts nested rules and `&` references into flat CSS rules.
// Group at-rules are bubbled out of their parent rule.
pub fn flatten(items []Node, filename string) ![]Node {
	mut out := []Node{}
	flatten_body(mut out, items, []string{}, filename)!
	return out
}

fn flatten_error(filename string, span Span, msg string) IError {
	return IError(CompileErrors{
		errors: [CompileError{
			path:     filename
			span:     span
			category: .structure
			message:  msg
		}]
	})
}

fn flat_rule(span Span, source string, selectors []string, body []Node) Rule {
	return Rule{
		span:    span
		source:  source
		prelude: [Token{
			kind: .raw
			text: selectors.join(', ')
		}]
		body:    body
	}
}

fn flatten_body(mut out []Node, body []Node, selectors []string, filename string) ! {
	mut direct := []Node{}
	for n in body {
		match n {
			Rule {
				nested := flatten_rule(n, selectors, filename)!
				out << nested
			}
			AtRule {
				if n.has_body && is_group_atrule(n.name) {
					mut group_body := []Node{}
					flatten_body(mut group_body, n.body, selectors, filename)!
					out << Node(AtRule{
						span:     n.span
						source:   n.source
						name:     n.name
						prelude:  n.prelude
						has_body: true
						body:     group_body
					})
				} else {
					direct << n
				}
			}
			Declaration, CommentNode, RawNode {
				direct << n
			}
			else {
				direct << n
			}
		}
	}
	if direct.len > 0 {
		if selectors.len == 0 {
			// Top-level declarations/comments are legal only as comments or raw
			// inserts; eval already rejects top-level declarations.
			for d in direct {
				out << d
			}
		} else {
			out.prepend(Node(flat_rule(body_span(body), body_source(body), selectors, direct)))
		}
	}
}

fn body_source(body []Node) string {
	if body.len > 0 {
		match body[0] {
			Rule { return body[0].source }
			Declaration { return body[0].source }
			AtRule { return body[0].source }
			else {}
		}
	}
	return ''
}

fn body_span(body []Node) Span {
	if body.len > 0 {
		match body[0] {
			Rule, Declaration, VarDecl, CommentNode, AtRule, LoadDir, WithDir, IfDir, EachDir,
			ErrorDir, MixinDir, IncludeDir, RawNode {
				return body[0].span
			}
		}
	}
	return Span{ line: 1, col: 1 }
}

fn flatten_rule(rule Rule, parents []string, filename string) ![]Node {
	selectors := combine_selectors(parents, rule.prelude, rule.span, filename)!
	mut out := []Node{}
	flatten_body(mut out, rule.body, selectors, filename)!
	return out
}

fn combine_selectors(parents []string, prelude []Token, span Span, filename string) ![]string {
	text := tokens_text_strip_first(prelude).trim_space()
	children := split_selector_list(text)
	if children.len == 0 {
		return flatten_error(filename, span, 'empty selector')
	}
	if parents.len == 0 {
		for child in children {
			if has_parent_ref(child) {
				return flatten_error(filename, span, '`&` is not allowed at the root')
			}
		}
		return children
	}
	mut out := []string{}
	for child in children {
		if has_parent_ref(child) {
			out << expand_parent_refs(child, parents)
		} else {
			for parent in parents {
				out << '${parent} ${child}'
			}
		}
	}
	return out
}

fn split_selector_list(s string) []string {
	mut out := []string{}
	mut start := 0
	mut depth := 0
	mut in_q := u8(0)
	mut i := 0
	for i < s.len {
		c := s[i]
		if in_q != 0 {
			if c == `\\` {
				i += 2
				continue
			}
			if c == in_q {
				in_q = 0
			}
			i++
			continue
		}
		if c == `\\` {
			i += 2
			continue
		}
		if c == `"` || c == `'` {
			in_q = c
			i++
			continue
		}
		if c == `/` && i + 1 < s.len && s[i + 1] == `*` {
			i += 2
			for i + 1 < s.len {
				if s[i] == `*` && s[i + 1] == `/` {
					i += 2
					break
				}
				i++
			}
			continue
		}
		if c == `(` || c == `[` {
			depth++
			i++
			continue
		}
		if c == `)` || c == `]` {
			if depth > 0 {
				depth--
			}
			i++
			continue
		}
		if c == `,` && depth == 0 {
			part := s[start..i].trim_space()
			if part != '' {
				out << part
			}
			start = i + 1
		}
		i++
	}
	part := s[start..].trim_space()
	if part != '' {
		out << part
	}
	return out
}

fn first_parent_ref_index(s string) int {
	mut in_q := u8(0)
	mut bracket := 0
	mut i := 0
	for i < s.len {
		c := s[i]
		if in_q != 0 {
			if c == `\\` {
				i += 2
				continue
			}
			if c == in_q {
				in_q = 0
			}
			i++
			continue
		}
		if c == `\\` {
			i += 2
			continue
		}
		if c == `"` || c == `'` {
			in_q = c
			i++
			continue
		}
		if c == `[` {
			bracket++
			i++
			continue
		}
		if c == `]` {
			if bracket > 0 {
				bracket--
			}
			i++
			continue
		}
		if c == `&` && bracket == 0 {
			return i
		}
		i++
	}
	return -1
}

fn has_parent_ref(s string) bool {
	return first_parent_ref_index(s) >= 0
}

fn expand_parent_refs(s string, parents []string) []string {
	idx := first_parent_ref_index(s)
	if idx < 0 {
		return [s]
	}
	mut out := []string{}
	for parent in parents {
		next := s[..idx] + parent + s[idx + 1..]
		out << expand_parent_refs(next, parents)
	}
	return out
}
