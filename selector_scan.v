module vcss

import strings

// SelectorScan is the result of scanning one selector list. Selector
// splitting, `&` detection and structural validation all run on the shared CSS
// tokenizer, so quote, escape and comment rules cannot drift between the
// lexer, the selector scanner and the component-value parser.

struct SelectorScan {
	parts       []string
	parent_refs []int
	text        string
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
		text:        s
		valid:       true
	}
}

struct SelectorFragmentState {
mut:
	text        strings.Builder
	offset      int
	paren       int
	bracket     int
	commas      []int
	parent_refs []int
	invalid     bool
	error       string
}

fn (mut st SelectorFragmentState) write(s string) {
	st.text.write_string(s)
	st.offset += s.len
}

fn (mut st SelectorFragmentState) walk(tree &CssTree, id i32) {
	n := tree.node(id)
	st.write(n.pre_ws)
	match n.kind {
		.preserved_token {
			if n.token_kind == .comment && !n.text.ends_with('*/') {
				st.invalid = true
				st.error = 'selector contains an unclosed comment'
			} else if n.token_kind == .bad_string {
				st.invalid = true
				st.error = 'selector contains an unclosed string'
			}
			match n.token_kind {
				.comma {
					if st.paren == 0 && st.bracket == 0 {
						st.commas << st.offset
					}
				}
				.lbrace, .rbrace, .semicolon {
					st.invalid = true
				}
				.lbracket {
					st.bracket++
				}
				.rbracket {
					st.bracket--
					if st.bracket < 0 {
						st.invalid = true
					}
				}
				.lparen, .function {
					st.paren++
				}
				.rparen {
					st.paren--
					if st.paren < 0 {
						st.invalid = true
					}
				}
				.delim {
					if n.text == '&' && st.bracket == 0 {
						st.parent_refs << st.offset
					}
				}
				else {}
			}
			st.write(n.text)
		}
		.function, .simple_block {
			close := if n.kind == .function { ')' } else { css_open_close(n.text) }
			if n.kind == .simple_block && n.text == '[' {
				st.bracket++
			} else if n.kind == .simple_block && n.text == '(' {
				st.paren++
			} else if n.kind == .simple_block && n.text == '{' {
				st.invalid = true
			}
			st.write(n.text)
			for child in tree.children_of(n) {
				st.walk(tree, child)
			}
			if !n.is_unclosed() {
				st.write(n.close_pre_ws)
				if close == ']' {
					st.bracket--
					if st.bracket < 0 {
						st.invalid = true
					}
				} else if close == ')' {
					st.paren--
					if st.paren < 0 {
						st.invalid = true
					}
				}
				st.write(close)
			} else {
				st.invalid = true
			}
		}
		.lang_ref, .lang_interp {
			st.write(n.text)
		}
	}
}

// scan_selector_fragment scans a resolved selector fragment directly on the
// component-value tree. It keeps the same `&` and top-level comma rules as the
// text scanner, but never re-tokenizes the selector.
fn scan_selector_fragment(f CssFragment) SelectorScan {
	mut st := SelectorFragmentState{}
	if f.tree.root_count > 0 && f.tree.root_start >= 0 {
		start := int(f.tree.root_start)
		end := start + int(f.tree.root_count)
		for i in start .. end {
			if i >= f.tree.children.len {
				break
			}
			st.walk(&f.tree, f.tree.children[i])
		}
	}
	text := st.text.str()
	if st.invalid || st.paren != 0 || st.bracket != 0 {
		return SelectorScan{
			valid: false
			error: if st.error != '' {
				st.error
			} else {
				'selector breaks the surrounding structure'
			}
		}
	}
	if css_has_odd_trailing_backslash(text) {
		return SelectorScan{
			valid: false
			error: 'selector ends with a backslash'
		}
	}
	mut parts := []string{}
	mut start := 0
	for comma in st.commas {
		part := text[start..comma].trim_space()
		if part != '' {
			parts << part
		}
		start = comma + 1
	}
	part := text[start..].trim_space()
	if part != '' {
		parts << part
	}
	return SelectorScan{
		parts:       parts
		parent_refs: st.parent_refs
		text:        text
		valid:       true
	}
}

fn split_selector_fragment(f CssFragment) []string {
	return scan_selector_fragment(f).parts
}

// max_selector_map_expansions bounds tooling-only selector expansion. Native
// nesting keeps `&` in the output; this limit only protects hover/index maps
// from combinatorial selectors.
const max_selector_map_expansions = 10_000

// combine_selector_text combines already-split parent selectors with one
// authored selector string. It is the tooling entry point for selector hover
// and selector maps.
pub fn combine_selector_text(parents []string, child string) ![]string {
	scan := scan_selector_list(child)
	if !scan.valid {
		return error(scan.error)
	}
	if parents.len == 0 {
		for part in scan.parts {
			if scan_selector_list(part).parent_refs.len > 0 {
				return error('`&` is not allowed at the root')
			}
		}
		return scan.parts
	}
	mut out := []string{}
	mut budget := SelectorBudget{
		left: max_selector_map_expansions
	}
	for part in scan.parts {
		refs := scan_selector_list(part).parent_refs
		if refs.len == 0 {
			for parent in parents {
				if budget.left <= 0 {
					return error('selector expansion is too large')
				}
				budget.left--
				out << '${parent} ${part}'
			}
		} else {
			expand_parent_refs_text(part, refs, parents, 0, '', mut budget, mut out)!
		}
	}
	return out
}

struct SelectorBudget {
mut:
	left int
}

fn expand_parent_refs_text(s string, refs []int, parents []string, start int, acc string,
	mut budget SelectorBudget, mut out []string) ! {
	if refs.len == 0 {
		out << acc + s[start..]
		return
	}
	pos := refs[0]
	for parent in parents {
		if budget.left <= 0 {
			return error('selector expansion is too large')
		}
		budget.left--
		expand_parent_refs_text(s, refs[1..], parents, pos + 1, acc + s[start..pos] + parent,
			mut budget, mut out)!
	}
}
