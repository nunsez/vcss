module langserver

import json2
import os
import strings
import vcss

const max_forward_depth = 32

struct ResolvedDeclaration {
	path string
	decl vcss.SourceDeclaration
}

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

fn resolve_relative_path(base_path string, rel string) string {
	if rel == '' || rel.starts_with('vcss:') {
		return ''
	}
	return vcss.resolve_module_path(base_path, rel)
}

fn resolve_module_member(path string, name string, kind vcss.DeclarationKind, mut cache vcss.SourceCache) ?ResolvedDeclaration {
	mut visited := map[string]bool{}
	return resolve_module_member_inner(path, name, kind, mut cache, mut visited, 0)
}

fn resolve_module_member_inner(path string, name string, kind vcss.DeclarationKind, mut cache vcss.SourceCache, mut visited map[string]bool, depth int) ?ResolvedDeclaration {
	if depth > max_forward_depth {
		return none
	}
	key := os.norm_path(path)
	if key in visited {
		return none
	}
	visited[key] = true
	defer {
		visited.delete(key)
	}
	module := cache.load(path) or { return none }
	if d := vcss.find_export_declaration(module.declarations, kind, name) {
		return ResolvedDeclaration{
			path: path
			decl: d
		}
	}
	want_var := kind == .variable
	for fwd in module.forwards {
		mut member := name
		if fwd.prefix != '' {
			if !member.starts_with(fwd.prefix) {
				continue
			}
			member = member[fwd.prefix.len..]
		}
		if fwd.show.len > 0 {
			mut keep := false
			for item in fwd.show {
				if item.name == member && item.is_var == want_var {
					keep = true
					break
				}
			}
			if !keep {
				continue
			}
		}
		mut hidden := false
		for item in fwd.hide {
			if item.name == member && item.is_var == want_var {
				hidden = true
				break
			}
		}
		if hidden {
			continue
		}
		next := resolve_relative_path(path, fwd.path)
		if next == '' {
			continue
		}
		if res := resolve_module_member_inner(next, member, kind, mut cache, mut visited, depth + 1) {
			return res
		}
	}
	return none
}

struct WordBounds {
	start int
	end   int
	word  string
}

fn word_bounds_at(doc Document, line int, character int) WordBounds {
	if line < 0 || line >= doc.runes.len {
		return WordBounds{}
	}
	runes := doc.runes[line]
	if character < 0 || character > runes.len {
		return WordBounds{}
	}
	mut start := character
	for start > 0 && (lsp_is_ident_char(runes[start - 1]) || runes[start - 1] == `$`) {
		start--
	}
	mut end := character
	for end < runes.len && (lsp_is_ident_char(runes[end]) || runes[end] == `$`) {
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
	if line < 0 || line >= doc.runes.len {
		return none
	}
	runes := doc.runes[line]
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
		.content_parameter {
			lines << 'vcss content parameter `\$${decl.name}`'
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

fn declaration_location_file(path string, decl vcss.SourceDeclaration) map[string]json2.Any {
	lines := os.read_file(path) or { '' }.split_into_lines()
	return declaration_location(path, decl, lines)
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
	if line < 0 || line >= doc.runes.len {
		return false
	}
	runes := doc.runes[line]
	return bounds.word == q.ns && bounds.end < runes.len && runes[bounds.end] == `.`
}

fn qualified_hover(doc Document, uri string, q LspQualified, mut cache vcss.SourceCache) ?string {
	if q.ns == '' {
		return none
	}
	path := module_path_for_namespace(doc.parsed.index, uri, q.ns) or { return none }
	kind := if q.is_var { vcss.DeclarationKind.variable } else { vcss.DeclarationKind.mixin }
	if res := resolve_module_member(path, q.member, kind, mut cache) {
		return hover_markdown(res.decl, res.path)
	}
	return none
}

fn mixin_hover(doc Document, uri string, r MixinRef, mut cache vcss.SourceCache) ?string {
	if r.namespace != '' {
		path := module_path_for_namespace(doc.parsed.index, uri, r.namespace) or { return none }
		if res := resolve_module_member(path, r.name, .mixin, mut cache) {
			return hover_markdown(res.decl, res.path)
		}
		return none
	}
	if decl := vcss.find_export_declaration(doc.parsed.index.declarations, .mixin, r.name) {
		return hover_markdown(decl, '')
	}
	return none
}

fn hover_text(doc Document, uri string, line int, character int, mut cache vcss.SourceCache) string {
	q := qualified_at(doc, line, character)
	if q.ns != '' && !cursor_on_namespace(doc, line, character, q) {
		if hover := qualified_hover(doc, uri, q, mut cache) {
			return hover
		}
		return module_hover(doc, line, character)
	}
	if r := mixin_ref_at(doc, line, character) {
		if hover := mixin_hover(doc, uri, r, mut cache) {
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
	return module_hover(doc, line, character)
}

fn definition_result(doc Document, uri string, line int, character int, mut cache vcss.SourceCache) ?map[string]json2.Any {
	q := qualified_at(doc, line, character)
	if q.ns != '' {
		if cursor_on_namespace(doc, line, character, q) {
			return none
		}
		path := module_path_for_namespace(doc.parsed.index, uri, q.ns) or { return none }
		kind := if q.is_var { vcss.DeclarationKind.variable } else { vcss.DeclarationKind.mixin }
		if res := resolve_module_member(path, q.member, kind, mut cache) {
			return declaration_location_file(res.path, res.decl)
		}
		return none
	}
	if r := mixin_ref_at(doc, line, character) {
		if r.namespace != '' {
			path := module_path_for_namespace(doc.parsed.index, uri, r.namespace) or { return none }
			if res := resolve_module_member(path, r.name, .mixin, mut cache) {
				return declaration_location_file(res.path, res.decl)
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
	return none
}
