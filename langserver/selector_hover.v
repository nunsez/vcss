module langserver

import vcss

const specificity_url = 'https://developer.mozilla.org/docs/Web/CSS/Specificity'

fn selector_hover_text(doc Document, line int, character int, mut comp vcss.Compiler) ?string {
	offset := doc_offset(doc, line, character)
	if offset < 0 {
		return none
	}
	st := doc.parsed.index.statement_at(offset) or { return none }
	if st.kind != .rule || offset < st.header_start || offset > st.header_end {
		return none
	}
	src := if doc.parsed.norm.len > 0 { doc.parsed.norm } else { doc.text }
	relative := offset - st.header_start
	mut authored_prelude := ''
	if st.header_end > st.header_start && st.header_end <= src.len {
		authored_prelude = src[st.header_start..st.header_end].trim_space()
	}
	fragments := split_selector_fragments(authored_prelude)
	index := selector_fragment_index(authored_prelude, relative)
	fragment := if index >= 0 && index < fragments.len { fragments[index] } else { '' }

	// The evaluated map is the accurate source: it knows about mixins, loops,
	// @if branches and @content. It is cached by the compiler per document.
	if entries := comp.build_selector_map(doc.parsed) {
		st_span := doc_span_at_offset(doc, st.header_start)
		mut selectors := []string{}
		for entry in entries {
			if entry.span.line == st_span.line && entry.span.col == st_span.col
				&& entry.fragment_index == index
				&& (entry.source == '' || entry.source == doc.parsed.filename) {
				for selector in entry.selectors {
					if selector !in selectors {
						selectors << selector
					}
				}
			}
		}
		if selectors.len > 0 {
			return render_selector_hover(if fragment != '' { fragment } else { authored_prelude },
				selectors)
		}
	}

	if resolved := vcss.resolve_selector_context(src, &doc.parsed.index, st) {
		lexical_index := selector_fragment_index(resolved.prelude, relative)
		if lexical_index >= 0 && lexical_index < resolved.fragments.len
			&& lexical_index < resolved.selectors.len {
			return render_selector_hover(resolved.fragments[lexical_index],
				resolved.selectors[lexical_index])
		}
	}
	// Incomplete or invalid selectors still get a lexical card: the authored
	// fragment is useful even when `&` cannot be expanded.
	if fragments.len > 0 {
		fallback := if fragment != '' { fragment } else { fragments[0] }
		selectors := vcss.combine_selector_text([], fallback) or { [fallback] }
		return render_selector_hover(fallback, selectors)
	}
	return none
}

fn doc_span_at_offset(doc Document, offset int) vcss.Span {
	mut start := 0
	for i, line in doc.lines {
		if offset <= start + line.len {
			prefix := if offset >= start { line[..offset - start] } else { '' }
			return vcss.Span{
				offset: offset
				line:   i + 1
				col:    prefix.runes().len + 1
			}
		}
		start += line.len + 1
	}
	return vcss.Span{
		offset: offset
		line:   doc.lines.len
		col:    1
	}
}

fn render_selector_hover(fragment string, selectors []string) string {
	resolved := if selectors.len > 0 { selectors } else { [fragment] }
	mut blocks := []string{}
	for selector in resolved {
		blocks << '```html\n${render_selector_tree(selector)}\n```'
	}
	fragment_specificity := vcss.selector_specificity(fragment)
	mut lines := []string{}
	lines << blocks.join('\n\n')
	lines << ''
	lines << '[Selector Specificity](${specificity_url}): ${fragment_specificity.format()}'
	mut resolved_specificities := []string{}
	for selector in resolved {
		spec := vcss.selector_specificity(selector)
		if spec.format() != fragment_specificity.format() && spec.format() !in resolved_specificities {
			resolved_specificities << spec.format()
		}
	}
	if resolved_specificities.len > 0 {
		lines << 'Resolved specificity: ${resolved_specificities.join(', ')}'
	}
	return lines.join('\n')
}

// selector_fragment_index returns the comma-separated fragment containing the
// byte offset. Offsets inside parentheses, brackets and strings do not split.
fn selector_fragment_index(prelude string, offset int) int {
	if offset <= 0 {
		return 0
	}
	mut index := 0
	mut paren := 0
	mut bracket := 0
	mut i := 0
	for i < prelude.len && i < offset {
		c := prelude[i]
		if c == `"` || c == `'` {
			i = skip_selector_string(prelude, i)
			continue
		}
		if c == `/` && i + 1 < prelude.len && prelude[i + 1] == `*` {
			i = skip_selector_comment(prelude, i)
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
			index++
		}
		i++
	}
	return index
}

fn split_selector_fragments(prelude string) []string {
	mut parts := []string{}
	mut start := 0
	mut paren := 0
	mut bracket := 0
	mut i := 0
	for i < prelude.len {
		c := prelude[i]
		if c == `"` || c == `'` {
			i = skip_selector_string(prelude, i)
			continue
		}
		if c == `/` && i + 1 < prelude.len && prelude[i + 1] == `*` {
			i = skip_selector_comment(prelude, i)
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
			part := prelude[start..i].trim_space()
			if part != '' {
				parts << part
			}
			start = i + 1
		}
		i++
	}
	part := prelude[start..].trim_space()
	if part != '' {
		parts << part
	}
	return parts
}

enum SelectorPartKind {
	compound
	descendant
	child
	adjacent
	sibling
}

struct SelectorPart {
	kind SelectorPartKind
	text string
}

fn selector_parts(selector string) []SelectorPart {
	mut parts := []SelectorPart{}
	mut buf := []u8{}
	mut paren := 0
	mut bracket := 0
	mut i := 0
	for i < selector.len {
		c := selector[i]
		if c == `"` || c == `'` {
			end := skip_selector_string(selector, i)
			buf << selector[i..end].bytes()
			i = end
			continue
		}
		if c == `/` && i + 1 < selector.len && selector[i + 1] == `*` {
			end := skip_selector_comment(selector, i)
			i = end
			continue
		}
		if c == `(` {
			paren++
			buf << c
			i++
			continue
		}
		if c == `)` {
			if paren > 0 {
				paren--
			}
			buf << c
			i++
			continue
		}
		if c == `[` {
			bracket++
			buf << c
			i++
			continue
		}
		if c == `]` {
			if bracket > 0 {
				bracket--
			}
			buf << c
			i++
			continue
		}
		if paren == 0 && bracket == 0 {
			if c == ` ` || c == `\t` || c == `\n` || c == `\r` {
				flush_selector_part(mut parts, mut buf)
				i++
				continue
			}
			if c == `>` || c == `+` || c == `~` || (c == `|` && i + 1 < selector.len
				&& selector[i + 1] == `|`) {
				flush_selector_part(mut parts, mut buf)
				kind := match c {
					`>` { SelectorPartKind.child }
					`+` { SelectorPartKind.adjacent }
					`~` { SelectorPartKind.sibling }
					else { SelectorPartKind.descendant }
				}
				parts << SelectorPart{
					kind: kind
				}
				i += if c == `|` { 2 } else { 1 }
				continue
			}
		}
		buf << c
		i++
	}
	flush_selector_part(mut parts, mut buf)
	// Insert a descendant marker where whitespace separated two compounds.
	mut out := []SelectorPart{}
	for idx, part in parts {
		if idx > 0 && part.kind == .compound && parts[idx - 1].kind == .compound {
			out << SelectorPart{
				kind: .descendant
			}
		}
		out << part
	}
	return out
}

fn flush_selector_part(mut parts []SelectorPart, mut buf []u8) {
	text := buf.bytestr().trim_space()
	if text != '' {
		parts << SelectorPart{
			kind: .compound
			text: text
		}
	}
	buf.clear()
}

fn render_selector_tree(selector string) string {
	parts := selector_parts(selector)
	mut lines := []string{}
	mut depth := 0
	mut previous_depth := 0
	mut first := true
	mut pending := SelectorPartKind.descendant
	for part in parts {
		match part.kind {
			.compound {
				if first {
					depth = 0
					first = false
				} else {
					match pending {
						.descendant {
							depth = previous_depth + 1
							lines << '  '.repeat(depth) + '…'
							depth++
						}
						.child {
							depth = previous_depth + 1
						}
						.adjacent, .sibling {
							depth = previous_depth
						}
						else {
							depth = previous_depth
						}
					}
				}
				lines << '  '.repeat(depth) + compound_html(part.text)
				previous_depth = depth
				pending = .descendant
			}
			else {
				pending = part.kind
			}
		}
	}
	return lines.join('\n')
}

fn compound_html(compound string) string {
	mut tag := ''
	mut attrs := []string{}
	mut i := 0
	if i < compound.len && compound[i] == `*` {
		tag = 'element'
		i++
	} else if i < compound.len && (vcss.is_css_ident_start(compound[i]) || (compound[i] >= `0`
		&& compound[i] <= `9`)) {
		mut start := i
		i = skip_selector_ident(compound, i)
		if i < compound.len && compound[i] == `|` && i + 1 < compound.len
			&& compound[i + 1] != `=` && compound[i + 1] != `|` {
			i++
			start = i
			i = skip_selector_ident(compound, i)
		}
		tag = compound[start..i]
	}
	for i < compound.len {
		c := compound[i]
		if c == `.` || c == `%` {
			i++
			start := i
			i = skip_selector_ident(compound, i)
			attrs << 'class="${html_escape(compound[start..i])}"'
			continue
		}
		if c == `#` {
			i++
			start := i
			i = skip_selector_ident(compound, i)
			attrs << 'id="${html_escape(compound[start..i])}"'
			continue
		}
		if c == `[` {
			end := skip_selector_balanced(compound, i, `[`, `]`)
			inner := compound[i + 1..end - 1].trim_space()
			attrs << attribute_html(inner)
			i = end
			continue
		}
		if c == `:` {
			i++
			if i < compound.len && compound[i] == `:` {
				i++
			}
			start := i
			i = skip_selector_ident(compound, i)
			mut name := compound[start..i]
			if i < compound.len && compound[i] == `(` {
				end := skip_selector_balanced(compound, i, `(`, `)`)
				name += compound[i..end]
				i = end
			}
			attrs << html_escape(':' + name).replace(' ', '_')
			continue
		}
		i++
	}
	if tag == '' {
		tag = 'element'
	}
	mut line := '<${tag}'
	for attr in attrs {
		line += ' ${attr}'
	}
	line += '>'
	return line
}

fn attribute_html(inner string) string {
	mut i := 0
	for i < inner.len && vcss.is_css_ident_char(inner[i]) {
		i++
	}
	name := inner[..i]
	if name == '' {
		return html_escape(inner)
	}
	mut rest := inner[i..].trim_space()
	if rest == '' {
		return name
	}
	for op in ['~=', '|=', '^=', '$=', '*=', '='] {
		if rest.starts_with(op) {
			value := rest[op.len..].trim_space().trim('\'"')
			if value == '' {
				return name
			}
			return '${name}="${html_escape(value)}"'
		}
	}
	return name
}

fn html_escape(s string) string {
	return s.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;').replace('"',
		'&quot;')
}

fn skip_selector_ident(s string, start int) int {
	mut i := start
	for i < s.len && vcss.is_css_ident_char(s[i]) {
		i++
	}
	return i
}

fn skip_selector_string(s string, start int) int {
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

fn skip_selector_comment(s string, start int) int {
	mut i := start + 2
	for i + 1 < s.len {
		if s[i] == `*` && s[i + 1] == `/` {
			return i + 2
		}
		i++
	}
	return s.len
}

fn skip_selector_balanced(s string, start int, open u8, close u8) int {
	mut depth := 0
	mut i := start
	for i < s.len {
		c := s[i]
		if c == `"` || c == `'` {
			i = skip_selector_string(s, i)
			continue
		}
		if c == `/` && i + 1 < s.len && s[i + 1] == `*` {
			i = skip_selector_comment(s, i)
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
