module langserver

import json2
import os
import vcss

const max_forward_depth = 32

struct ResolvedDeclaration {
	path string
	decl vcss.SourceDeclaration
}

struct ModuleSource {
	signature    string
	declarations []vcss.SourceDeclaration
	forwards     []vcss.SourceForward
}

struct ModuleDeclCache {
mut:
	entries map[string]ModuleSource
}

fn new_module_decl_cache() ModuleDeclCache {
	return ModuleDeclCache{
		entries: map[string]ModuleSource{}
	}
}

struct DocumentDeclEntry {
	version      int
	hash         int
	declarations []vcss.SourceDeclaration
}

struct DocumentDeclCache {
mut:
	entries map[string]DocumentDeclEntry
}

fn new_document_decl_cache() DocumentDeclCache {
	return DocumentDeclCache{
		entries: map[string]DocumentDeclEntry{}
	}
}

fn (mut c DocumentDeclCache) declarations(uri string, text string, version int) []vcss.SourceDeclaration {
	hash := text.hash()
	if entry := c.entries[uri] {
		if entry.version == version && entry.hash == hash {
			return entry.declarations
		}
	}
	declarations := vcss.source_declarations(text, uri_path(uri))
	c.entries[uri] = DocumentDeclEntry{
		version:      version
		hash:         hash
		declarations: declarations
	}
	return declarations
}

fn (mut c DocumentDeclCache) remove(uri string) {
	c.entries.delete(uri)
}

fn (mut c ModuleDeclCache) load(path string) ?ModuleSource {
	key := os.norm_path(path)
	signature := vcss.file_signature(path)
	if signature == 'missing' {
		c.entries.delete(key)
		return none
	}
	if entry := c.entries[key] {
		if entry.signature == signature {
			return entry
		}
		c.entries.delete(key)
	}
	src := os.read_file(path) or { return none }
	index := vcss.source_index(src, path)
	entry := ModuleSource{
		signature:    signature
		declarations: index.declarations
		forwards:     index.forwards
	}
	c.entries[key] = entry
	return entry
}

struct MixinRef {
	namespace string
	name      string
}

fn module_path_for_namespace(text string, uri string, ns string) ?string {
	for entry in collect_namespaces(text) {
		if entry.ns != ns {
			continue
		}
		if entry.path.starts_with('vcss:') {
			return none
		}
		base := os.dir(uri_path(uri))
		if base == '' {
			return entry.path
		}
		return os.join_path(base, entry.path)
	}
	return none
}

fn resolve_relative_path(base_path string, rel string) string {
	if rel == '' || rel.starts_with('vcss:') {
		return ''
	}
	if os.is_abs_path(rel) {
		return os.norm_path(rel)
	}
	base := os.dir(base_path)
	if base == '' {
		return os.norm_path(rel)
	}
	return os.norm_path(os.join_path(base, rel))
}

fn resolve_module_member(path string, name string, kind vcss.DeclarationKind, mut cache ModuleDeclCache) ?ResolvedDeclaration {
	mut visited := map[string]bool{}
	return resolve_module_member_inner(path, name, kind, mut cache, mut visited, 0)
}

fn resolve_module_member_inner(path string, name string, kind vcss.DeclarationKind, mut cache ModuleDeclCache, mut visited map[string]bool, depth int) ?ResolvedDeclaration {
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
	for fwd in module.forwards {
		mut member := name
		if fwd.prefix != '' {
			if !member.starts_with(fwd.prefix) {
				continue
			}
			member = member[fwd.prefix.len..]
		}
		if fwd.show.len > 0 && member !in fwd.show {
			continue
		}
		if member in fwd.hide {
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

fn word_bounds_at(text string, line int, character int) WordBounds {
	lines := text.split_into_lines()
	if line < 0 || line >= lines.len {
		return WordBounds{}
	}
	runes := lines[line].runes()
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

fn mixin_ref_at(text string, line int, character int) ?MixinRef {
	bounds := word_bounds_at(text, line, character)
	if bounds.word == '' {
		return none
	}
	lines := text.split_into_lines()
	if line < 0 || line >= lines.len {
		return none
	}
	runes := lines[line].runes()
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

fn declaration_range(decl vcss.SourceDeclaration) map[string]json2.Any {
	if decl.kind == .mixin {
		return lsp_range_width(decl.name_span.line - 1, decl.name_span.col - 1,
			decl.name.runes().len)
	}
	return lsp_range_width(decl.span.line - 1, decl.span.col - 1, 1 + decl.name.runes().len)
}

fn declaration_location(path string, decl vcss.SourceDeclaration) map[string]json2.Any {
	return map[string]json2.Any{
		'uri':   path_to_uri(path)
		'range': declaration_range(decl)
	}
}

fn path_to_uri(path string) string {
	p := path.replace('\\', '/')
	if p.starts_with('//') {
		return 'file:' + p
	}
	if p.starts_with('/') {
		return 'file://' + p
	}
	return 'file:///' + p
}

fn cursor_on_namespace(text string, line int, character int, q LspQualified) bool {
	if q.ns == '' {
		return false
	}
	bounds := word_bounds_at(text, line, character)
	if bounds.word == '' {
		return false
	}
	lines := text.split_into_lines()
	if line < 0 || line >= lines.len {
		return false
	}
	runes := lines[line].runes()
	return bounds.word == q.ns && bounds.end < runes.len && runes[bounds.end] == `.`
}

fn qualified_hover(text string, uri string, q LspQualified, mut cache ModuleDeclCache) ?string {
	if q.ns == '' {
		return none
	}
	path := module_path_for_namespace(text, uri, q.ns) or { return none }
	kind := if q.is_var { vcss.DeclarationKind.variable } else { vcss.DeclarationKind.mixin }
	if res := resolve_module_member(path, q.member, kind, mut cache) {
		return hover_markdown(res.decl, res.path)
	}
	return none
}

fn mixin_hover(text string, uri string, r MixinRef, decls []vcss.SourceDeclaration, mut cache ModuleDeclCache) ?string {
	if r.namespace != '' {
		path := module_path_for_namespace(text, uri, r.namespace) or { return none }
		if res := resolve_module_member(path, r.name, .mixin, mut cache) {
			return hover_markdown(res.decl, res.path)
		}
		return none
	}
	if decl := vcss.find_export_declaration(decls, .mixin, r.name) {
		return hover_markdown(decl, '')
	}
	return none
}

fn hover_text(text string, uri string, line int, character int, decls []vcss.SourceDeclaration, mut cache ModuleDeclCache) string {
	q := qualified_at(text, line, character)
	if q.ns != '' && !cursor_on_namespace(text, line, character, q) {
		if hover := qualified_hover(text, uri, q, mut cache) {
			return hover
		}
		return module_hover(text, line, character)
	}
	if r := mixin_ref_at(text, line, character) {
		if hover := mixin_hover(text, uri, r, decls, mut cache) {
			return hover
		}
	}
	name := variable_at(text, line, character)
	if name != '' {
		at := vcss.Span{
			line: line + 1
			col:  character + 1
		}
		if decl := vcss.find_variable_at(decls, name, at) {
			return hover_markdown(decl, '')
		}
		return 'vcss variable `\$${name}`'
	}
	return module_hover(text, line, character)
}

fn definition_result(text string, uri string, line int, character int, decls []vcss.SourceDeclaration, mut cache ModuleDeclCache) ?map[string]json2.Any {
	q := qualified_at(text, line, character)
	if q.ns != '' {
		if cursor_on_namespace(text, line, character, q) {
			return none
		}
		path := module_path_for_namespace(text, uri, q.ns) or { return none }
		kind := if q.is_var { vcss.DeclarationKind.variable } else { vcss.DeclarationKind.mixin }
		if res := resolve_module_member(path, q.member, kind, mut cache) {
			return declaration_location(res.path, res.decl)
		}
		return none
	}
	if r := mixin_ref_at(text, line, character) {
		if r.namespace != '' {
			path := module_path_for_namespace(text, uri, r.namespace) or { return none }
			if res := resolve_module_member(path, r.name, .mixin, mut cache) {
				return declaration_location(res.path, res.decl)
			}
			return none
		}
		if decl := vcss.find_export_declaration(decls, .mixin, r.name) {
			return declaration_location(uri_path(uri), decl)
		}
		return none
	}
	name := variable_at(text, line, character)
	if name != '' {
		at := vcss.Span{
			line: line + 1
			col:  character + 1
		}
		if decl := vcss.find_variable_at(decls, name, at) {
			return declaration_location(uri_path(uri), decl)
		}
	}
	return none
}
