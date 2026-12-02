module langserver

import json2

const css_argument_functions = ['rgb', 'rgba', 'hsl', 'hsla', 'calc', 'clamp', 'var']

// css_function_argument_context returns the innermost unclosed CSS function
// call in the current line prefix.
fn css_function_argument_context(prefix string) ?string {
	mut best_name := ''
	mut best_open := -1
	for name in css_argument_functions {
		open := prefix.last_index('${name}(') or { continue }
		if open > best_open {
			rest := prefix[open + name.len + 1..]
			if close := rest.last_index(')') {
				_ = close
				continue
			}
			best_open = open
			best_name = name
		}
	}
	if best_name == '' {
		return none
	}
	return best_name
}

fn css_custom_var_items(doc Document, line int, character int, token_start int) []json2.Any {
	mut items := []json2.Any{}
	mut seen := map[string]bool{}
	for decl in doc.parsed.index.css_decls {
		name := decl.property.trim_space()
		if !name.starts_with('--') || name == '--' || seen[name] {
			continue
		}
		seen[name] = true
		label := 'var(${name})'
		mut item := map[string]json2.Any{}
		item['label'] = label
		item['kind'] = 6
		item['detail'] = 'CSS custom property'
		item['sortText'] = completion_sort_text(.variable, label)
		item['insertText'] = label
		items << completion_item(doc, line, character, token_start, item)
	}
	return items
}

fn css_argument_function_items(doc Document, line int, character int, token_start int) []json2.Any {
	mut items := []json2.Any{}
	for name in ['min', 'max', 'clamp', 'var'] {
		label := '${name}('
		mut item := map[string]json2.Any{}
		item['label'] = label
		item['kind'] = 3
		item['detail'] = 'CSS function'
		item['sortText'] = completion_sort_text(.css_function, label)
		items << completion_item(doc, line, character, token_start, item)
	}
	return items
}

fn completion_css_function_argument_items(doc Document, line int, character int, token_start int, prefix string) ?[]json2.Any {
	name := css_function_argument_context(prefix) or { return none }
	if name == 'var' {
		return none
	}
	mut items := completion_local_variable_items(doc, line, character, token_start)
	items << css_custom_var_items(doc, line, character, token_start)
	if name == 'calc' || name == 'clamp' {
		items << css_argument_function_items(doc, line, character, token_start)
	}
	return completion_dedupe_items(items)
}
