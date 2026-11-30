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
	mut valid := true
	mut error_msg := ''
	mut i := 0
	for i < s.len {
		c := s[i]
		if c == `\\` {
			if i + 2 < s.len && s[i + 1] == `#` && s[i + 2] == `{` {
				r := scan_interpolation(s, i + 3)
				if !r.closed {
					valid = false
					error_msg = 'selector contains an unclosed #{...}'
					break
				}
				i = r.end
				continue
			}
			if i + 1 >= s.len {
				valid = false
				error_msg = 'selector ends with a backslash'
				break
			}
			i = scan_escape(s, i)
			continue
		}
		if c == `/` && i + 1 < s.len && s[i + 1] == `*` {
			end := scan_comment(s, i)
			if end == s.len && !(s.len >= 2 && s[end - 2..end] == '*/') {
				valid = false
				error_msg = 'selector contains an unclosed comment'
				break
			}
			i = end
			continue
		}
		if c == `"` || c == `'` {
			r := scan_quoted(s, i + 1, c, false)
			if !r.closed {
				valid = false
				error_msg = 'selector breaks the surrounding structure'
				break
			}
			i = r.end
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
	if paren != 0 || bracket != 0 {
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
