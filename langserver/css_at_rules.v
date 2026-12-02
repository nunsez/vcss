module langserver

import cssdata
import json2

const media_features = ['width', 'min-width', 'max-width', 'height', 'min-height', 'max-height',
	'aspect-ratio', 'min-aspect-ratio', 'max-aspect-ratio', 'orientation', 'resolution',
	'min-resolution', 'max-resolution', 'hover', 'any-hover', 'pointer', 'any-pointer',
	'prefers-color-scheme', 'prefers-reduced-motion', 'prefers-contrast', 'display-mode', 'color-gamut',
	'scripting', 'forced-colors', 'update', 'overflow-block', 'overflow-inline', 'grid', 'scan']

const media_types = ['all', 'print', 'screen']

const media_feature_values = {
	'orientation':            ['portrait', 'landscape']
	'hover':                  ['none', 'hover']
	'any-hover':              ['none', 'hover']
	'pointer':                ['none', 'coarse', 'fine']
	'any-pointer':            ['none', 'coarse', 'fine']
	'prefers-color-scheme':   ['light', 'dark']
	'prefers-reduced-motion': ['no-preference', 'reduce']
	'prefers-contrast':       ['no-preference', 'more', 'less', 'custom']
	'display-mode':           ['browser', 'fullscreen', 'standalone', 'minimal-ui']
	'color-gamut':            ['srgb', 'p3', 'rec2020']
	'scripting':              ['none', 'initial-only', 'enabled']
	'forced-colors':          ['none', 'active']
	'update':                 ['none', 'slow', 'fast']
	'overflow-block':         ['none', 'scroll', 'optional-paged', 'paged']
	'overflow-inline':        ['none', 'scroll']
	'grid':                   ['0', '1']
}

const font_face_descriptors = ['font-family', 'src', 'font-style', 'font-weight', 'font-stretch',
	'font-display', 'unicode-range', 'font-feature-settings', 'font-variation-settings',
	'ascent-override', 'descent-override', 'line-gap-override', 'size-adjust']

const property_descriptors = ['syntax', 'inherits', 'initial-value']

fn at_rule_prelude_context(doc Document, line int, character int) ?string {
	offset := doc_offset(doc, line, character)
	if offset < 0 {
		return none
	}
	st := doc.parsed.index.statement_at(offset) or { return none }
	if st.kind != .at_rule || offset <= st.name_end {
		return none
	}
	if st.body_start > 0 && offset >= st.body_start {
		return none
	}
	return st.name.trim_space().to_lower()
}

fn at_rule_body_context(doc Document, line int, character int) ?string {
	offset := doc_offset(doc, line, character)
	if offset < 0 {
		return none
	}
	st := doc.parsed.index.statement_at(offset) or { return none }
	if st.kind == .at_rule {
		return none
	}
	mut parent_index := st.parent
	for parent_index >= 0 && parent_index < doc.parsed.index.statements.len {
		parent := doc.parsed.index.statements[parent_index]
		if parent.kind == .at_rule {
			return parent.name.trim_space().to_lower()
		}
		if parent.parent == parent_index {
			break
		}
		parent_index = parent.parent
	}
	return none
}

fn at_rule_item(doc Document, line int, character int, token_start int, label string, detail string, insert string) json2.Any {
	mut item := map[string]json2.Any{}
	item['label'] = label
	item['kind'] = 14
	item['detail'] = detail
	item['sortText'] = completion_sort_text(.property, label)
	if insert != '' {
		item['insertText'] = insert
	}
	return completion_item(doc, line, character, token_start, item)
}

fn media_feature_items(doc Document, line int, character int, token_start int) []json2.Any {
	mut items := []json2.Any{cap: media_features.len}
	for feature in media_features {
		items << at_rule_item(doc, line, character, token_start, feature,
			'CSS media feature', '${feature}: ')
	}
	return items
}

fn media_type_items(doc Document, line int, character int, token_start int) []json2.Any {
	mut items := []json2.Any{cap: media_types.len + 3}
	for name in media_types {
		items << at_rule_item(doc, line, character, token_start, name, 'CSS media type', name)
	}
	for op in ['and', 'not', 'only'] {
		items << at_rule_item(doc, line, character, token_start, op, 'CSS media operator', op)
	}
	return items
}

fn media_feature_value_items(doc Document, line int, character int, token_start int, feature string) []json2.Any {
	values := media_feature_values[feature] or { return [] }
	mut items := []json2.Any{cap: values.len}
	for value in values {
		items << at_rule_item(doc, line, character, token_start, value,
			'CSS media feature value', value)
	}
	return items
}

fn last_open_paren_before_colon(prefix string) ?string {
	open := prefix.last_index('(') or { return none }
	rest := prefix[open + 1..]
	if _ := rest.last_index(')') {
		return none
	}
	if colon := rest.last_index(':') {
		return rest[..colon].trim_space()
	}
	return none
}

fn inside_unclosed_paren(prefix string) bool {
	open := prefix.last_index('(') or { return false }
	if close := prefix.last_index(')') {
		return open > close
	}
	return true
}

fn completion_media_items(doc Document, line int, character int, token_start int, prefix string) []json2.Any {
	if feature := last_open_paren_before_colon(prefix) {
		return media_feature_value_items(doc, line, character, token_start, feature)
	}
	if inside_unclosed_paren(prefix) {
		return media_feature_items(doc, line, character, token_start)
	}
	return media_type_items(doc, line, character, token_start)
}

fn completion_supports_items(doc Document, line int, character int, token_start int, prefix string, snippets bool) []json2.Any {
	if property := last_open_paren_before_colon(prefix) {
		return completion_property_value_items(doc, line, character, token_start, prefix,
			property, snippets)
	}
	if !inside_unclosed_paren(prefix) {
		return []
	}
	mut items := []json2.Any{cap: cssdata.properties().len}
	for p in cssdata.properties() {
		if p.name == '--*' {
			continue
		}
		items << at_rule_item(doc, line, character, token_start, p.name,
			'CSS property in @supports', '${p.name}: ')
	}
	return items
}

fn completion_at_rule_prelude_items(doc Document, line int, character int, token_start int, prefix string, snippets bool) ?[]json2.Any {
	name := at_rule_prelude_context(doc, line, character) or { return none }
	return match name {
		'media' { completion_media_items(doc, line, character, token_start, prefix) }
		'supports' {
			completion_supports_items(doc, line, character, token_start, prefix, snippets)
		}
		else { none }
	}
}

fn descriptor_items(doc Document, line int, character int, token_start int, names []string) []json2.Any {
	mut items := []json2.Any{cap: names.len}
	for name in names {
		items << at_rule_item(doc, line, character, token_start, name, 'CSS descriptor',
			'${name}: ')
	}
	return items
}

fn completion_at_rule_descriptor_items(doc Document, line int, character int, token_start int) ?[]json2.Any {
	name := at_rule_body_context(doc, line, character) or { return none }
	return match name {
		'font-face' { descriptor_items(doc, line, character, token_start, font_face_descriptors) }
		'property' { descriptor_items(doc, line, character, token_start, property_descriptors) }
		else { none }
	}
}

// at_rule_descriptor_value_items completes descriptor values inside
// @font-face and @property bodies.
fn at_rule_descriptor_value_items(doc Document, line int, character int, token_start int) ?[]json2.Any {
	name := at_rule_body_context(doc, line, character) or { return none }
	offset := doc_offset(doc, line, character)
	st := doc.parsed.index.statement_at(offset) or { return none }
	property := st.name.trim_space().to_lower()
	return match name {
		'font-face' {
			return match property {
				'font-display' {
					keyword_at_rule_items(doc, line, character, token_start, ['auto', 'block',
						'swap', 'fallback', 'optional'], 'CSS font-display value')
				}
				'font-style' {
					keyword_at_rule_items(doc, line, character, token_start, ['normal', 'italic',
						'oblique'], 'CSS font-style value')
				}
				else { none }
			}
		}
		'property' {
			return match property {
				'inherits' {
					keyword_at_rule_items(doc, line, character, token_start, ['true', 'false'], 'CSS @property inherits value')
				}
				else { none }
			}
		}
		else { none }
	}
}

fn keyword_at_rule_items(doc Document, line int, character int, token_start int, values []string, detail string) []json2.Any {
	mut items := []json2.Any{cap: values.len}
	for value in values {
		items << at_rule_item(doc, line, character, token_start, value, detail, value)
	}
	return items
}

// at_rule_context_kind is a small diagnostic helper for tests.
fn at_rule_context_kind(doc Document, line int, character int) string {
	if name := at_rule_prelude_context(doc, line, character) {
		return 'prelude:${name}'
	}
	if name := at_rule_body_context(doc, line, character) {
		return 'body:${name}'
	}
	return ''
}
