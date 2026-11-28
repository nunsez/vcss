module vcss

// Selector combination helpers used by the streaming emitter.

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
