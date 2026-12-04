module langserver

import cssdata
import json2
import vcss

enum CssValueKind {
	keyword
	function
}

struct CssValueCandidate {
	text   string
	kind   CssValueKind
	detail string
}

// property_value_candidates expands the MDN property syntax into concrete
// keywords and function names. It resolves <type> and <'property'> references
// through the syntax table with a depth and visited guard.
fn property_value_candidates(property string) []CssValueCandidate {
	p := cssdata.property(property.to_lower()) or { return [] }
	mut out := []CssValueCandidate{}
	mut seen := map[string]bool{}
	mut visited := map[string]bool{}
	collect_css_syntax(p.syntax, 0, mut visited, mut seen, mut out)
	return out
}

fn collect_css_syntax(syntax string, depth int, mut visited map[string]bool, mut seen map[string]bool, mut out []CssValueCandidate) {
	if depth > 6 || out.len > 400 {
		return
	}
	mut i := 0
	for i < syntax.len {
		c := syntax[i]
		if c == ` ` || c == `\t` || c == `\n` || c == `\r` || c == `|` || c == `&` || c == `,`
			|| c == `/` || c == `[` || c == `]` || c == `?` || c == `*` || c == `+`
			|| c == `#` || c == `{` || c == `}` || c == `!` {
			i++
			continue
		}
		if c == `<` {
			rel := syntax[i + 1..].index_u8(`>`)
			if rel < 0 {
				return
			}
			end := i + 1 + rel
			inner := syntax[i + 1..end].trim_space()
			i = end + 1
			if inner == '' {
				continue
			}
			if inner.starts_with("'") {
				quote_rel := inner[1..].index_u8(`'`)
				if quote_rel < 0 {
					continue
				}
				ref_end := 1 + quote_rel
				ref := inner[1..ref_end]
				key := 'property:${ref}'
				if visited[key] {
					continue
				}
				visited[key] = true
				if ref_prop := cssdata.property(ref.to_lower()) {
					collect_css_syntax(ref_prop.syntax, depth + 1, mut visited, mut seen,
						mut out)
				}
				continue
			}
			name := inner.split(' ')[0].trim_space()
			key := 'syntax:${name}'
			if visited[key] {
				continue
			}
			visited[key] = true
			if s := cssdata.css_syntax(name) {
				collect_css_syntax(s.syntax, depth + 1, mut visited, mut seen, mut out)
			}
			continue
		}
		if vcss.is_css_ident_start(rune(c)) || c == `-` {
			start := i
			i++
			for i < syntax.len && vcss.is_css_ident_char(rune(syntax[i])) {
				i++
			}
			name := syntax[start..i]
			if i < syntax.len && syntax[i] == `(` {
				i = skip_value_balanced(syntax, i, `(`, `)`)
				add_css_value_candidate('${name}(', .function, mut seen, mut out)
			} else {
				add_css_value_candidate(name, .keyword, mut seen, mut out)
			}
			continue
		}
		if c == `"` || c == `'` {
			i = skip_value_string(syntax, i)
			continue
		}
		i++
	}
}

fn add_css_value_candidate(text string, kind CssValueKind, mut seen map[string]bool, mut out []CssValueCandidate) {
	if text == '' || seen[text] {
		return
	}
	seen[text] = true
	out << CssValueCandidate{
		text:   text
		kind:   kind
		detail: if kind == .function { 'CSS function' } else { 'CSS value' }
	}
}

fn skip_value_balanced(s string, start int, open u8, close u8) int {
	mut depth := 0
	mut i := start
	for i < s.len {
		c := s[i]
		if c == `"` || c == `'` {
			i = skip_value_string(s, i)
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

fn skip_value_string(s string, start int) int {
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

fn declaration_property_at(doc Document, line int, character int) ?string {
	offset := doc_offset(doc, line, character)
	if offset < 0 {
		return none
	}
	st := doc.parsed.index.statement_at(offset) or { return none }
	if st.kind != .declaration {
		return none
	}
	name := st.name.trim_space()
	if name == '' || name.contains('$') || name.contains('#') || name.starts_with('--') {
		return none
	}
	return name
}

// completion_value_needs_leading_space reports whether a value is inserted
// directly after `:` with no whitespace, so the completion must add one to
// avoid `font:bold`.
fn completion_value_needs_leading_space(doc Document, line int, token_start int) bool {
	if line < 0 || line >= doc.lines.len || token_start <= 0 {
		return false
	}
	line_text := doc.lines[line]
	if token_start > line_text.len {
		return false
	}
	return line_text[token_start - 1] == `:`
}

fn completion_property_value_items(doc Document, line int, character int, token_start int, prefix string, property string, snippets bool) []json2.Any {
	typed := prefix[token_start..].to_lower()
	if typed.starts_with('$') || typed.starts_with('@') || typed.starts_with('#')
		|| typed.contains('(') {
		return []
	}
	space := if completion_value_needs_leading_space(doc, line, token_start) { ' ' } else { '' }
	mut items := []json2.Any{}
	for candidate in property_value_candidates(property) {
		if typed != '' && !candidate.text.to_lower().starts_with(typed) {
			continue
		}
		mut item := map[string]json2.Any{}
		item['label'] = candidate.text
		item['kind'] = 14
		item['detail'] = candidate.detail
		item['sortText'] = completion_sort_text(.value_keyword, candidate.text)
		if candidate.kind == .function && snippets {
			item['insertText'] = space + candidate.text + '\${1})'
			item['insertTextFormat'] = 2
		} else if space != '' {
			item['insertText'] = space + candidate.text
		}
		items << completion_item(doc, line, character, token_start, item)
	}
	if property_allows_color(property) {
		for name, hex in css_named_colors {
			if typed != '' && !name.starts_with(typed) {
				continue
			}
			mut item := map[string]json2.Any{}
			item['label'] = name
			item['kind'] = 16
			item['detail'] = 'CSS color ${hex}'
			item['sortText'] = completion_sort_text(.value_keyword, name)
			if space != '' {
				item['insertText'] = space + name
			}
			items << completion_item(doc, line, character, token_start, item)
		}
	}
	return items
}

fn css_value_hover_at(doc Document, line int, character int) ?(string, string) {
	if line < 0 || line >= doc.lines.len {
		return none
	}
	bounds := word_bounds_at(doc, line, character)
	if bounds.word == '' {
		return none
	}
	offset := doc_offset(doc, line, character)
	if offset < 0 {
		return none
	}
	st := doc.parsed.index.statement_at(offset) or { return none }
	if st.kind != .declaration {
		return none
	}
	property := st.name.trim_space()
	if property == '' {
		return none
	}
	word := bounds.word.to_lower()
	for candidate in property_value_candidates(property) {
		text := candidate.text.trim_right('(').to_lower()
		if text == word {
			return property, candidate.text
		}
	}
	return none
}

fn css_value_markdown(property string, value string) string {
	mut lines := []string{}
	lines << 'CSS value `${value}` for `${property}`'
	lines << ''
	lines << '```css\n${property}: ${value};\n```'
	if p := cssdata.property(property.to_lower()) {
		if p.mdn_url != '' {
			lines << ''
			lines << '[MDN](${p.mdn_url})'
		}
	}
	return lines.join('\n')
}

// property_allows_percentage follows type and property references until it
// finds a <percentage> or <length-percentage> token. Unknown properties keep
// the permissive default so future CSS still gets `%`.
fn property_allows_percentage(property string) bool {
	p := cssdata.property(property.to_lower()) or { return true }
	mut visited := map[string]bool{}
	return syntax_allows_percentage(p.syntax, 0, mut visited)
}

fn property_allows_color(property string) bool {
	p := cssdata.property(property.to_lower()) or { return false }
	mut visited := map[string]bool{}
	return syntax_mentions_color(p.syntax, 0, mut visited)
}

fn syntax_mentions_color(syntax string, depth int, mut visited map[string]bool) bool {
	if depth > 6 {
		return false
	}
	lower := syntax.to_lower()
	if lower.contains('color') {
		return true
	}
	mut i := 0
	for i < syntax.len {
		if syntax[i] != `<` {
			i++
			continue
		}
		rel := syntax[i + 1..].index_u8(`>`)
		if rel < 0 {
			return false
		}
		end := i + 1 + rel
		inner := syntax[i + 1..end].trim_space()
		i = end + 1
		if inner == '' || inner.starts_with("'") {
			continue
		}
		name := inner.split(' ')[0].trim_space()
		if visited[name] {
			continue
		}
		visited[name] = true
		if s := cssdata.css_syntax(name) {
			if syntax_mentions_color(s.syntax, depth + 1, mut visited) {
				return true
			}
		}
	}
	return false
}

fn syntax_allows_percentage(syntax string, depth int, mut visited map[string]bool) bool {
	if depth > 6 {
		return false
	}
	if syntax.to_lower().contains('percentage') {
		return true
	}
	mut i := 0
	for i < syntax.len {
		if syntax[i] != `<` {
			i++
			continue
		}
		rel := syntax[i + 1..].index_u8(`>`)
		if rel < 0 {
			return false
		}
		end := i + 1 + rel
		inner := syntax[i + 1..end].trim_space()
		i = end + 1
		if inner == '' {
			continue
		}
		if inner.starts_with("'") {
			quote_rel := inner[1..].index_u8(`'`)
			if quote_rel < 0 {
				continue
			}
			ref := inner[1..1 + quote_rel]
			key := 'property:${ref}'
			if visited[key] {
				continue
			}
			visited[key] = true
			if p := cssdata.property(ref.to_lower()) {
				if syntax_allows_percentage(p.syntax, depth + 1, mut visited) {
					return true
				}
			}
			continue
		}
		name := inner.split(' ')[0].trim_space()
		key := 'syntax:${name}'
		if visited[key] {
			continue
		}
		visited[key] = true
		if s := cssdata.css_syntax(name) {
			if syntax_allows_percentage(s.syntax, depth + 1, mut visited) {
				return true
			}
		}
	}
	return false
}

fn css_type_hover_at(doc Document, line int, character int) ?string {
	if line < 0 || line >= doc.lines.len {
		return none
	}
	runes := doc.rune_line(line)
	bounds := word_bounds_at(doc, line, character)
	if bounds.word == '' {
		return none
	}
	if bounds.start == 0 || bounds.start - 1 >= runes.len || runes[bounds.start - 1] != `<` {
		return none
	}
	if bounds.end >= runes.len || runes[bounds.end] != `>` {
		return none
	}
	name := runes[bounds.start..bounds.end].string()
	if t := cssdata.css_type(name) {
		return css_type_markdown(t)
	}
	if s := cssdata.css_syntax(name) {
		return css_syntax_markdown(s)
	}
	return none
}

fn css_type_markdown(t cssdata.CssType) string {
	mut lines := []string{}
	lines << 'CSS type `${t.name}`'
	lines << ''
	lines << '```css\n<${t.name}>\n```'
	if t.status != '' {
		lines << ''
		lines << 'Status: `${t.status}`'
	}
	if t.groups.len > 0 {
		lines << ''
		lines << 'Groups: ${t.groups.join(', ')}'
	}
	if t.mdn_url != '' {
		lines << ''
		lines << '[MDN](${t.mdn_url})'
	}
	return lines.join('\n')
}

fn css_syntax_markdown(s cssdata.CssSyntax) string {
	mut lines := []string{}
	lines << 'CSS syntax `${s.name}`'
	lines << ''
	lines << '```css\n${s.syntax}\n```'
	return lines.join('\n')
}
