module vcss

// SelectorScan is the single scanner used for selector splitting, `&`
// detection and structural validation. Keeping one scanner prevents the
// flattening and validation paths from disagreeing about quotes, comments,
// escapes, parentheses and brackets.
struct SelectorScan {
	parts       []string
	parent_refs []int
	valid       bool
	error       string
}

fn scan_selector_list(s string) SelectorScan {
	mut out := []string{}
	mut parent_refs := []int{}
	mut start := 0
	mut paren := 0
	mut bracket := 0
	mut in_q := u8(0)
	mut valid := true
	mut error_msg := ''
	mut i := 0
	for i < s.len {
		c := s[i]
		if in_q != 0 {
			if c == `\\` {
				if i + 1 >= s.len {
					valid = false
					error_msg = 'selector ends with a backslash'
					break
				}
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
			if i + 2 < s.len && s[i + 1] == `#` && s[i + 2] == `{` {
				mut depth := 1
				i += 3
				for i < s.len && depth > 0 {
					if s[i] == `{` {
						depth++
					} else if s[i] == `}` {
						depth--
					}
					i++
				}
				if depth != 0 {
					valid = false
					error_msg = 'selector contains an unclosed #{...}'
					break
				}
				continue
			}
			if i + 1 >= s.len {
				valid = false
				error_msg = 'selector ends with a backslash'
				break
			}
			i += 2
			continue
		}
		if c == `/` && i + 1 < s.len && s[i + 1] == `*` {
			i += 2
			mut closed := false
			for i + 1 < s.len {
				if s[i] == `*` && s[i + 1] == `/` {
					i += 2
					closed = true
					break
				}
				i++
			}
			if !closed {
				valid = false
				error_msg = 'selector contains an unclosed comment'
				break
			}
			continue
		}
		if c == `"` || c == `'` {
			in_q = c
			i++
			continue
		}
		if c == `;` || c == `{` || c == `}` {
			valid = false
			error_msg = 'selector breaks the surrounding structure'
			break
		}
		if c == `(` {
			paren++
			i++
			continue
		}
		if c == `)` {
			if paren == 0 {
				valid = false
				error_msg = 'selector breaks the surrounding structure'
				break
			}
			paren--
			i++
			continue
		}
		if c == `[` {
			bracket++
			i++
			continue
		}
		if c == `]` {
			if bracket == 0 {
				valid = false
				error_msg = 'selector breaks the surrounding structure'
				break
			}
			bracket--
			i++
			continue
		}
		if c == `&` && bracket == 0 {
			parent_refs << i
		}
		if c == `,` && paren == 0 && bracket == 0 {
			part := s[start..i].trim_space()
			if part != '' {
				out << part
			}
			start = i + 1
		}
		i++
	}
	if !valid {
		return SelectorScan{
			valid: false
			error: error_msg
		}
	}
	if in_q != 0 || paren != 0 || bracket != 0 {
		return SelectorScan{
			valid: false
			error: 'selector breaks the surrounding structure'
		}
	}
	part := s[start..].trim_space()
	if part != '' {
		out << part
	}
	return SelectorScan{
		parts:       out
		parent_refs: parent_refs
		valid:       true
	}
}

fn split_selector_list(s string) []string {
	return scan_selector_list(s).parts
}

fn first_parent_ref_index(s string) int {
	refs := scan_selector_list(s).parent_refs
	if refs.len == 0 {
		return -1
	}
	return refs[0]
}

fn has_parent_ref(s string) bool {
	return first_parent_ref_index(s) >= 0
}
