module vcss

// SelectorResolution is the lexical selector context of one rule. `fragments`
// are the comma-separated selectors authored on the rule, and `selectors[i]`
// is the full resolved selector list for `fragments[i]`.
// SelectorMapEntry is one evaluated rule selector recorded by the silent
// selector-map pass. Multiple entries can share a span when a mixin or loop is
// expanded more than once.
pub struct SelectorMapEntry {
pub:
	span           Span
	source         string
	fragment_index int
	selectors      []string
}

pub struct SelectorResolution {
pub:
	prelude   string
	parents   []string
	fragments []string
	selectors [][]string
}

// Specificity is a selector specificity triple. The fields match the usual
// (ids, classes, elements) order used by MDN and browser devtools.
pub struct Specificity {
pub mut:
	ids      int
	classes  int
	elements int
}

// add returns the component-wise sum of two specificity triples.
pub fn (a Specificity) add(b Specificity) Specificity {
	return Specificity{
		ids:      a.ids + b.ids
		classes:  a.classes + b.classes
		elements: a.elements + b.elements
	}
}

// max returns the lexicographically larger specificity triple.
pub fn (a Specificity) max(b Specificity) Specificity {
	if a.ids != b.ids {
		return if a.ids > b.ids { a } else { b }
	}
	if a.classes != b.classes {
		return if a.classes > b.classes { a } else { b }
	}
	return if a.elements >= b.elements { a } else { b }
}

// format renders the triple as `(ids, classes, elements)`.
pub fn (s Specificity) format() string {
	return '(${s.ids}, ${s.classes}, ${s.elements})'
}

// resolve_selector_context walks the lexical parent chain of a rule and
// combines the authored selectors with their ancestors. It stops at a mixin
// declaration: lexical tooling cannot know the caller's selector, so the
// evaluator-based selector map is responsible for that case.
pub fn resolve_selector_context(src string, index &SourceIndex, statement SourceStatement) ?SelectorResolution {
	if statement.kind != .rule {
		return none
	}
	mut chain := []SourceStatement{}
	mut current := statement
	mut guard := 0
	for {
		chain << current
		if current.parent < 0 || current.parent >= index.statements.len {
			break
		}
		parent := index.statements[current.parent]
		match parent.kind {
			.rule {
				current = parent
			}
			.mixin {
				break
			}
			.at_rule, .if_branch, .each {
				current = parent
			}
			else {
				break
			}
		}
		guard++
		if guard > index.statements.len {
			break
		}
	}

	mut parents := []string{}
	mut combined := []string{}
	for i := chain.len - 1; i >= 0; i-- {
		st := chain[i]
		if st.kind != .rule {
			continue
		}
		prelude := selector_statement_text(src, st) or { return none }
		if i == 0 {
			scan := scan_selector_list(prelude)
			if !scan.valid || scan.parts.len == 0 {
				return none
			}
			mut fragments := scan.parts.clone()
			mut resolved := [][]string{}
			for fragment in fragments {
				selectors := combine_selector_text(combined, fragment) or { return none }
				resolved << selectors
			}
			return SelectorResolution{
				prelude:   prelude
				parents:   parents
				fragments: fragments
				selectors: resolved
			}
		}
		parents << prelude
		combined = combine_selector_text(combined, prelude) or { return none }
	}
	return none
}

fn selector_statement_text(src string, st SourceStatement) ?string {
	start := st.header_start
	end := st.header_end
	if start < 0 || end < start || end > src.len {
		return none
	}
	text := src[start..end].trim_space()
	if text == '' {
		return none
	}
	return text
}

// selector_specificity computes specificity for an authored selector fragment.
// It follows Selectors Level 4 for :where, :is, :not, :has and the `of S`
// form of :nth-child/:nth-last-child.
pub fn selector_specificity(selector string) Specificity {
	mut result := Specificity{}
	mut i := 0
	mut expect_element := true
	for i < selector.len {
		c := selector[i]
		if c == ` ` || c == `\t` || c == `\n` || c == `\r` || c == `>` || c == `+`
			|| c == `~` || c == `,` {
			expect_element = true
			i++
			continue
		}
		if c == `/` && i + 1 < selector.len && selector[i + 1] == `*` {
			i = skip_comment(selector, i)
			continue
		}
		if c == `"` || c == `'` {
			i = skip_string(selector, i)
			continue
		}
		if c == `|` && i + 1 < selector.len && selector[i + 1] == `|` {
			expect_element = true
			i += 2
			continue
		}
		if c == `|` {
			i++
			continue
		}
		if c == `*` {
			expect_element = false
			i++
			continue
		}
		if c == `#` {
			i++
			i = skip_ident(selector, i)
			result.ids++
			expect_element = false
			continue
		}
		if c == `.` || c == `%` {
			i++
			i = skip_ident(selector, i)
			result.classes++
			expect_element = false
			continue
		}
		if c == `[` {
			i = skip_balanced(selector, i, `[`, `]`)
			result.classes++
			expect_element = false
			continue
		}
		if c == `:` {
			i++
			mut pseudo_element := false
			if i < selector.len && selector[i] == `:` {
				pseudo_element = true
				i++
			}
			start := i
			i = skip_ident(selector, i)
			name := selector[start..i].to_lower()
			mut args := ''
			if i < selector.len && selector[i] == `(` {
				end := skip_balanced(selector, i, `(`, `)`)
				args = selector[i + 1..end - 1]
				i = end
			}
			if pseudo_element || name in ['before', 'after', 'first-line', 'first-letter', 'selection',
				'placeholder', 'marker', 'backdrop'] {
				result.elements++
			} else {
				match name {
					'where' {}
					'is', 'not', 'has' {
						result = result.add(most_specific_selector(args))
					}
					'nth-child', 'nth-last-child' {
						result.classes++
						if of := nth_of_selector(args) {
							result = result.add(most_specific_selector(of))
						}
					}
					'host', 'host-context' {
						result.classes++
						result = result.add(most_specific_selector(args))
					}
					else {
						result.classes++
					}
				}
			}
			expect_element = false
			continue
		}
		if is_css_ident_start(c) || (c >= `0` && c <= `9`) {
			i = skip_ident(selector, i)
			if expect_element {
				result.elements++
			}
			expect_element = false
			continue
		}
		i++
	}
	return result
}

fn skip_ident(s string, start int) int {
	mut i := start
	for i < s.len && is_css_ident_char(s[i]) {
		i++
	}
	return i
}

fn skip_string(s string, start int) int {
	quote := s[start]
	mut i := start + 1
	for i < s.len {
		if s[i] == `\\` {
			i += 2
			continue
		}
		if s[i] == quote {
			return i + 1
		}
		i++
	}
	return s.len
}

fn skip_comment(s string, start int) int {
	mut i := start + 2
	for i + 1 < s.len {
		if s[i] == `*` && s[i + 1] == `/` {
			return i + 2
		}
		i++
	}
	return s.len
}

fn skip_balanced(s string, start int, open u8, close u8) int {
	mut depth := 0
	mut i := start
	for i < s.len {
		c := s[i]
		if c == `"` || c == `'` {
			i = skip_string(s, i)
			continue
		}
		if c == `/` && i + 1 < s.len && s[i + 1] == `*` {
			i = skip_comment(s, i)
			continue
		}
		if c == open {
			depth++
		} else if c == close {
			depth--
			if depth == 0 {
				return i + 1
			}
		}
		i++
	}
	return s.len
}

fn split_selector_arguments(s string) []string {
	mut parts := []string{}
	mut start := 0
	mut paren := 0
	mut bracket := 0
	mut i := 0
	for i < s.len {
		c := s[i]
		if c == `"` || c == `'` {
			i = skip_string(s, i)
			continue
		}
		if c == `/` && i + 1 < s.len && s[i + 1] == `*` {
			i = skip_comment(s, i)
			continue
		}
		if c == `(` {
			paren++
		} else if c == `)` {
			paren--
		} else if c == `[` {
			bracket++
		} else if c == `]` {
			bracket--
		} else if c == `,` && paren == 0 && bracket == 0 {
			part := s[start..i].trim_space()
			if part != '' {
				parts << part
			}
			start = i + 1
		}
		i++
	}
	part := s[start..].trim_space()
	if part != '' {
		parts << part
	}
	return parts
}

fn most_specific_selector(args string) Specificity {
	mut best := Specificity{}
	for part in split_selector_arguments(args) {
		best = best.max(selector_specificity(part))
	}
	return best
}

fn nth_of_selector(args string) ?string {
	lower := args.to_lower()
	mut depth := 0
	mut i := 0
	for i + 1 < lower.len {
		c := lower[i]
		if c == `(` || c == `[` {
			depth++
		} else if c == `)` || c == `]` {
			if depth > 0 {
				depth--
			}
		} else if depth == 0 && c == ` ` && i + 2 < lower.len && lower[i + 1] == `o`
			&& lower[i + 2] == `f` && (i + 3 == lower.len || lower[i + 3] == ` `) {
			rest := args[i + 3..].trim_space()
			if rest != '' {
				return rest
			}
			return none
		}
		i++
	}
	return none
}
