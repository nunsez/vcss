module vcss

// SelectorScan is the result of scanning one selector list. Selector
// splitting, `&` detection and structural validation all run on the shared CSS
// tokenizer, so quote, escape and comment rules cannot drift between the
// lexer, the selector scanner and the component-value parser.

struct SelectorScan {
	parts       []string
	parent_refs []int
	valid       bool
	error       string
}

fn scan_selector_list(s string) SelectorScan {
	toks, errs := css_tokenize(s, .physical)
	for e in errs {
		if e.msg == 'unclosed comment' {
			return SelectorScan{
				valid: false
				error: 'selector contains an unclosed comment'
			}
		}
	}
	if errs.len > 0 {
		return SelectorScan{
			valid: false
			error: 'selector breaks the surrounding structure'
		}
	}
	mut parts := []string{}
	mut parent_refs := []int{}
	mut paren := 0
	mut bracket := 0
	mut start := 0
	for t in toks {
		text := s[t.start..t.end]
		match t.kind {
			.lparen, .function {
				paren++
			}
			.rparen {
				paren--
				if paren < 0 {
					return SelectorScan{
						valid: false
						error: 'selector breaks the surrounding structure'
					}
				}
			}
			.lbracket {
				bracket++
			}
			.rbracket {
				bracket--
				if bracket < 0 {
					return SelectorScan{
						valid: false
						error: 'selector breaks the surrounding structure'
					}
				}
			}
			.lbrace, .rbrace, .semicolon {
				return SelectorScan{
					valid: false
					error: 'selector breaks the surrounding structure'
				}
			}
			.comma {
				if paren == 0 && bracket == 0 {
					part := s[start..t.start].trim_space()
					if part != '' {
						parts << part
					}
					start = t.end
				}
			}
			.delim {
				if text == '&' && bracket == 0 {
					parent_refs << t.start
				}
			}
			else {}
		}
	}
	if paren != 0 || bracket != 0 {
		return SelectorScan{
			valid: false
			error: 'selector breaks the surrounding structure'
		}
	}
	if css_has_odd_trailing_backslash(s) {
		return SelectorScan{
			valid: false
			error: 'selector ends with a backslash'
		}
	}
	part := s[start..].trim_space()
	if part != '' {
		parts << part
	}
	return SelectorScan{
		parts:       parts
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
