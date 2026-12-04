module langserver

import cssdata
import json2
import os
import strings
import vcss

struct MixinRef {
	namespace string
	name      string
}

fn module_path_for_namespace(index vcss.SourceIndex, uri string, ns string) ?string {
	for use in index.uses {
		if use.namespace != ns {
			continue
		}
		if use.path.starts_with('vcss:') {
			return none
		}
		return resolve_relative_path(uri_path(uri), use.path)
	}
	return none
}

// module_namespace_name normalises a namespace reference: the `$ns.$var` form
// and the `ns.$var` form both name the module `ns`.
fn module_namespace_name(ns string) string {
	return if ns.starts_with('$') { ns[1..] } else { ns }
}

fn resolve_relative_path(base_path string, rel string) string {
	if rel == '' || rel.starts_with('vcss:') {
		return ''
	}
	return vcss.resolve_module_path(base_path, rel)
}

struct WordBounds {
	start int
	end   int
	word  string
}

fn word_bounds_at(doc Document, line int, character int) WordBounds {
	if line < 0 || line >= doc.lines.len {
		return WordBounds{}
	}
	runes := doc.rune_line(line)
	if character < 0 || character > runes.len {
		return WordBounds{}
	}
	mut start := character
	for start > 0 && (vcss.is_css_ident_char(runes[start - 1]) || runes[start - 1] == `$`) {
		start--
	}
	mut end := character
	for end < runes.len && (vcss.is_css_ident_char(runes[end]) || runes[end] == `$`) {
		end++
	}
	return WordBounds{
		start: start
		end:   end
		word:  runes[start..end].string()
	}
}

fn mixin_ref_at(doc Document, line int, character int) ?MixinRef {
	bounds := word_bounds_at(doc, line, character)
	if bounds.word == '' {
		return none
	}
	if line < 0 || line >= doc.lines.len {
		return none
	}
	runes := doc.rune_line(line)
	if bounds.end < runes.len && runes[bounds.end] == `.` {
		return none
	}
	prefix := runes[..bounds.start].string()
	mut at := -1
	mut keyword := ''
	if idx := prefix.last_index('@include') {
		at = idx
		keyword = '@include'
	}
	if idx := prefix.last_index('@mixin') {
		if idx > at {
			at = idx
			keyword = '@mixin'
		}
	}
	if at < 0 {
		return none
	}
	between := prefix[at + keyword.len..]
	if between.contains(';') || between.contains('{') {
		return none
	}
	rest := between.trim_space()
	mut ns := ''
	if keyword == '@include' {
		if dot := rest.last_index('.') {
			ns = rest[..dot].trim_space()
		}
	}
	return MixinRef{
		namespace: ns
		name:      bounds.word
	}
}

fn hover_markdown(decl vcss.SourceDeclaration, path string) string {
	mut lines := []string{}
	match decl.kind {
		.variable {
			lines << 'vcss variable `\$${decl.name}`'
		}
		.parameter {
			lines << 'vcss mixin parameter `\$${decl.name}`'
		}
		.loop_variable {
			lines << 'vcss @each variable `\$${decl.name}`'
		}
		.mixin {
			lines << 'vcss mixin `${decl.name}`'
		}
	}
	if decl.signature != '' {
		lines << ''
		lines << '```vcss'
		lines << decl.signature
		lines << '```'
	}
	if decl.doc != '' {
		lines << ''
		lines << decl.doc
	}
	if path != '' {
		lines << ''
		lines << 'path: `${path}`'
	}
	return lines.join('\n')
}

fn declaration_range(decl vcss.SourceDeclaration, lines []string) map[string]json2.Any {
	span := if decl.kind == .mixin { decl.name_span } else { decl.span }
	line_idx := if span.line > 0 { span.line - 1 } else { 0 }
	mut line_runes := []rune{}
	if line_idx >= 0 && line_idx < lines.len {
		line_runes = lines[line_idx].runes()
	}
	width := if decl.kind == .mixin { decl.name.runes().len } else { 1 + decl.name.runes().len }
	start_rune := if span.col > 0 { span.col - 1 } else { 0 }
	start := rune_to_utf16_col(line_runes, start_rune)
	end := rune_to_utf16_col(line_runes, start_rune + width)
	return lsp_range_width(line_idx, start, end - start)
}

fn declaration_location(path string, decl vcss.SourceDeclaration, lines []string) map[string]json2.Any {
	return map[string]json2.Any{
		'uri':   path_to_uri(path)
		'range': declaration_range(decl, lines)
	}
}

fn declaration_location_file(path string, decl vcss.SourceDeclaration, fs vcss.SourceProvider) map[string]json2.Any {
	text := fs.load(path) or { vcss.Source{} }.text
	return declaration_location(path, decl, text.split_into_lines())
}

fn path_to_uri(path string) string {
	absolute := if os.is_abs_path(path) { path } else { os.abs_path(path) }
	p := absolute.replace('\\', '/')
	encoded := uri_encode_path(p)
	if encoded.starts_with('//') {
		return 'file:' + encoded
	}
	if encoded.starts_with('/') {
		return 'file://' + encoded
	}
	return 'file:///' + encoded
}

fn uri_encode_path(path string) string {
	mut out := strings.Builder{}
	for b in path.bytes() {
		if (b >= `A` && b <= `Z`) || (b >= `a` && b <= `z`) || (b >= `0` && b <= `9`)
			|| b == `/` || b == `:` || b == `-` || b == `.` || b == `_` || b == `~`
			|| b == `@` || b == `+` || b == `,` || b == `;` || b == `=` || b == `!`
			|| b == `$` || b == `&` || b == `'` || b == `(` || b == `)` || b == `*` {
			out.write_u8(b)
		} else {
			out.write_string('%' + b.hex())
		}
	}
	return out.str()
}

fn cursor_on_namespace(doc Document, line int, character int, q LspQualified) bool {
	if q.ns == '' {
		return false
	}
	bounds := word_bounds_at(doc, line, character)
	if bounds.word == '' {
		return false
	}
	if line < 0 || line >= doc.lines.len {
		return false
	}
	runes := doc.rune_line(line)
	return bounds.word == q.ns && bounds.end < runes.len && runes[bounds.end] == `.`
}

fn qualified_hover(doc Document, uri string, q LspQualified, mut comp vcss.Compiler) ?string {
	if q.ns == '' {
		return none
	}
	path := module_path_for_namespace(doc.parsed.index, uri, module_namespace_name(q.ns)) or {
		return none
	}
	kind := if q.is_var { vcss.DeclarationKind.variable } else { vcss.DeclarationKind.mixin }
	if res := vcss.resolve_module_member(path, q.member, kind, mut comp) {
		return hover_markdown(res.decl, res.path)
	}
	return none
}

fn mixin_hover(doc Document, uri string, r MixinRef, mut comp vcss.Compiler) ?string {
	if r.namespace != '' {
		path := module_path_for_namespace(doc.parsed.index, uri, r.namespace) or { return none }
		if res := vcss.resolve_module_member(path, r.name, .mixin, mut comp) {
			return hover_markdown(res.decl, res.path)
		}
		return none
	}
	if decl := vcss.find_export_declaration(doc.parsed.index.declarations, .mixin, r.name) {
		return hover_markdown(decl, '')
	}
	return none
}

fn hover_text(doc Document, uri string, line int, character int, mut comp vcss.Compiler) string {
	if !position_is_code(doc, line, character) {
		return ''
	}
	q := qualified_at(doc, line, character)
	if q.ns != '' {
		// A namespace alone shows the module; a member shows its declaration.
		if cursor_on_namespace(doc, line, character, q) {
			return module_hover(doc, line, character)
		}
		if hover := qualified_hover(doc, uri, q, mut comp) {
			return hover
		}
		return module_hover(doc, line, character)
	}
	if r := mixin_ref_at(doc, line, character) {
		if hover := mixin_hover(doc, uri, r, mut comp) {
			return hover
		}
	}
	name := variable_at(doc, line, character)
	if name != '' {
		at := vcss.Span{
			line: line + 1
			col:  character + 1
		}
		if decl := vcss.find_variable_at(doc.parsed.index.declarations, name, at) {
			return hover_markdown(decl, '')
		}
		return 'vcss variable `\$${name}`'
	}
	if pseudo := css_pseudo_at(doc, line, character) {
		if p := cssdata.selector(pseudo) {
			return css_pseudo_markdown(p)
		}
	}
	if selector := selector_hover_text(doc, line, character, mut comp) {
		return selector
	}
	if custom := css_custom_property_at(doc, line, character) {
		return css_custom_property_markdown(doc, custom)
	}
	if color := css_color_hover_at(doc, line, character) {
		return color
	}
	if property := css_property_at(doc, line, character) {
		if markdown := css_property_markdown_by_name(property) {
			return markdown
		}
	}
	if layer := layer_name_at(doc, line, character) {
		return 'CSS cascade layer `${layer}`'
	}
	if rule := at_rule_at(doc, line, character) {
		if markdown := css_at_rule_markdown_by_name(rule) {
			return markdown
		}
	}
	if function := css_function_at(doc, line, character) {
		if markdown := css_function_markdown_by_name(function) {
			return markdown
		}
	}
	if unit := css_unit_at(doc, line, character) {
		markdown := css_unit_markdown(unit)
		if markdown != '' {
			return markdown
		}
	}
	if markdown := css_type_hover_at(doc, line, character) {
		return markdown
	}
	if property, value := css_value_hover_at(doc, line, character) {
		return css_value_markdown(property, value)
	}
	return module_hover(doc, line, character)
}

fn module_location(path string) ?map[string]json2.Any {
	if path == '' || path.starts_with('vcss:') {
		return none
	}
	return map[string]json2.Any{
		'uri':   path_to_uri(path)
		'range': lsp_range_map(0, 0, 0, 0)
	}
}

// use_path_at returns the module path when the cursor sits inside the quoted
// path of an `@use` or `@forward` statement.
fn use_path_at(doc Document, line int, character int) ?string {
	if line < 0 || line >= doc.lines.len {
		return none
	}
	runes := doc.rune_line(line)
	for use in doc.parsed.index.uses {
		if use.path_span.line != line + 1 {
			continue
		}
		if cursor_in_path_literal(runes, use.path_span.col - 1, character) {
			return use.path
		}
	}
	for forward in doc.parsed.index.forwards {
		if forward.span.line != line + 1 {
			continue
		}
		// `SourceForward` does not carry the path span, so the path is the first
		// quoted literal after the directive keyword.
		if start := quoted_start_after(runes, forward.span.col - 1) {
			if cursor_in_path_literal(runes, start, character) {
				return forward.path
			}
		}
	}
	return none
}

fn cursor_in_path_literal(runes []rune, start int, character int) bool {
	if start < 0 || start >= runes.len || (runes[start] != `"` && runes[start] != `'`) {
		return false
	}
	end := quoted_end(runes, start)
	return character > start && character <= end
}

// quoted_start_after returns the index of the first quote at or after start.
fn quoted_start_after(runes []rune, start int) ?int {
	mut i := if start < 0 { 0 } else { start }
	for i < runes.len {
		if runes[i] == `"` || runes[i] == `'` {
			return i
		}
		i++
	}
	return none
}

// quoted_end returns the index of the quote that closes the literal opening at
// start, or the last index of the line when the literal is unterminated.
fn quoted_end(runes []rune, start int) int {
	quote := runes[start]
	mut i := start + 1
	for i < runes.len {
		if runes[i] == `\\` {
			i += 2
			continue
		}
		if runes[i] == quote {
			return i
		}
		i++
	}
	return runes.len - 1
}

fn definition_result(doc Document, uri string, line int, character int, mut comp vcss.Compiler) ?map[string]json2.Any {
	// A module path is a string literal, so it is masked out as non-code.
	if path := use_path_at(doc, line, character) {
		return module_location(resolve_relative_path(uri_path(uri), path))
	}
	if !position_is_code(doc, line, character) {
		return none
	}
	q := qualified_at(doc, line, character)
	if q.ns != '' {
		ns := module_namespace_name(q.ns)
		if cursor_on_namespace(doc, line, character, q) {
			return module_location(module_path_for_namespace(doc.parsed.index, uri, ns) or {
				return none
			})
		}
		path := module_path_for_namespace(doc.parsed.index, uri, ns) or { return none }
		kind := if q.is_var { vcss.DeclarationKind.variable } else { vcss.DeclarationKind.mixin }
		if res := vcss.resolve_module_member(path, q.member, kind, mut comp) {
			return declaration_location_file(res.path, res.decl, comp.fs)
		}
		return none
	}
	if r := mixin_ref_at(doc, line, character) {
		if r.namespace != '' {
			path := module_path_for_namespace(doc.parsed.index, uri, r.namespace) or { return none }
			if res := vcss.resolve_module_member(path, r.name, .mixin, mut comp) {
				return declaration_location_file(res.path, res.decl, comp.fs)
			}
			return none
		}
		if decl := vcss.find_export_declaration(doc.parsed.index.declarations, .mixin, r.name) {
			return declaration_location(uri_path(uri), decl, doc.lines)
		}
		return none
	}
	name := variable_at(doc, line, character)
	if name != '' {
		at := vcss.Span{
			line: line + 1
			col:  character + 1
		}
		if decl := vcss.find_variable_at(doc.parsed.index.declarations, name, at) {
			return declaration_location(uri_path(uri), decl, doc.lines)
		}
	}
	if custom := css_custom_property_at(doc, line, character) {
		if decl := css_custom_property_declaration(doc, custom) {
			return css_custom_property_location(doc, uri, decl)
		}
		if registration := css_custom_property_registration(doc, custom) {
			return css_custom_property_registration_location(doc, uri, registration)
		}
	}
	return none
}
