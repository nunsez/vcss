module langserver

import json2
import vcss

struct CssCustomCompletion {
	start int
}

// css_custom_completion_context recognizes the first argument of `var(`. The
// fallback after a comma is deliberately not treated as a property name.
fn css_custom_completion_context(prefix string) ?CssCustomCompletion {
	open := prefix.last_index('var(') or { return none }
	rest := prefix[open + 4..]
	if rest.contains(')') || rest.contains(',') {
		return none
	}
	mut start := open + 4
	for start < prefix.len && (prefix[start] == ` ` || prefix[start] == `\t`) {
		start++
	}
	typed := prefix[start..]
	if typed != '' && !typed.starts_with('--') {
		return none
	}
	for c in typed {
		if c != `-` && c != `_` && !vcss.is_css_ident_char(c) {
			return none
		}
	}
	return CssCustomCompletion{
		start: start
	}
}

fn css_custom_property_items(doc Document, line int, character int, context CssCustomCompletion, extra_names []string) []json2.Any {
	mut items := []json2.Any{}
	mut seen := map[string]bool{}
	for decl in doc.parsed.index.css_decls {
		name := decl.property.trim_space()
		if !name.starts_with('--') || name == '--' || seen[name] {
			continue
		}
		seen[name] = true
		items << completion_item(doc, line, character, context.start, map[string]json2.Any{
			'label':    name
			'kind':     6
			'detail':   'CSS custom property'
			'sortText': completion_sort_text(.variable, name)
		})
	}
	for name in extra_names {
		if !name.starts_with('--') || name == '--' || seen[name] {
			continue
		}
		seen[name] = true
		items << completion_item(doc, line, character, context.start, map[string]json2.Any{
			'label':    name
			'kind':     6
			'detail':   'CSS custom property'
			'sortText': completion_sort_text(.variable, name)
		})
	}
	items.sort_with_compare(fn (a &json2.Any, b &json2.Any) int {
		left := any_str(any_mget(any_map(a), 'label'))
		right := any_str(any_mget(any_map(b), 'label'))
		return left.compare(right)
	})
	return items
}

fn css_custom_property_at(doc Document, line int, character int) ?string {
	bounds := word_bounds_at(doc, line, character)
	if bounds.word == '' || !bounds.word.starts_with('--') || bounds.word == '--' {
		return none
	}
	return bounds.word
}

fn css_custom_property_declaration(doc Document, name string) ?vcss.SourceCssDeclaration {
	for decl in doc.parsed.index.css_decls {
		if decl.property.trim_space() == name {
			return decl
		}
	}
	return none
}

fn css_custom_property_registration(doc Document, name string) ?vcss.SourceCssCustomRegistration {
	for registration in doc.parsed.index.css_custom_registrations {
		if registration.name == name {
			return registration
		}
	}
	return none
}

fn css_custom_property_registration_markdown(doc Document, name string) string {
	for registration in doc.parsed.index.css_custom_registrations {
		if registration.name != name {
			continue
		}
		st := doc.parsed.index.statement_at(registration.span.offset) or { continue }
		if st.start >= 0 && st.end <= doc.parsed.norm.len {
			text := doc.parsed.norm[st.start..st.end].trim_space()
			if text != '' {
				return '\n\nRegistered with:\n\n```css\n${text}\n```'
			}
		}
		return '\n\nRegistered with `@property`.'
	}
	return ''
}

fn css_custom_property_markdown(doc Document, name string) string {
	registration := css_custom_property_registration_markdown(doc, name)
	if decl := css_custom_property_declaration(doc, name) {
		value := decl.value_text.trim_space()
		if value == '' {
			return 'CSS custom property `${name}`${registration}'
		}
		return 'CSS custom property `${name}`\n\n```css\n${name}: ${value};\n```${registration}'
	}
	if registration != '' {
		return 'CSS custom property `${name}`${registration}'
	}
	return 'CSS custom property `${name}`\n\nNot declared in this document.'
}

fn css_custom_property_location(doc Document, uri string, decl vcss.SourceCssDeclaration) map[string]json2.Any {
	return css_custom_location(doc, uri, decl.span, decl.property.runes().len)
}

fn css_custom_property_registration_location(doc Document, uri string, registration vcss.SourceCssCustomRegistration) map[string]json2.Any {
	return css_custom_location(doc, uri, registration.name_span, registration.name.runes().len)
}

fn css_custom_location(doc Document, uri string, span vcss.Span, width int) map[string]json2.Any {
	line := if span.line > 0 { span.line - 1 } else { 0 }
	mut start := if span.col > 0 { span.col - 1 } else { 0 }
	if line >= 0 && line < doc.lines.len {
		start = rune_to_utf16_col(doc.rune_line(line), start)
	}
	return map[string]json2.Any{
		'uri':   uri
		'range': lsp_range_width(line, start, width)
	}
}
