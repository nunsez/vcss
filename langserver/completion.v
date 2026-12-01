module langserver

import json2
import os
import strings
import vcss

fn span_in_scope(span vcss.Span, scope vcss.SourceScope) bool {
	if scope.depth == 0 {
		return true
	}
	if span.line < scope.start.line || span.line > scope.end.line {
		return false
	}
	if span.line == scope.start.line && span.col < scope.start.col {
		return false
	}
	if span.line == scope.end.line && span.col > scope.end.col {
		return false
	}
	return true
}

fn completion_payload(doc Document, uri string, line int, character int, mut comp vcss.Compiler, mut export_cache map[string]LspExportEntry, roots []string) string {
	line_text := if line >= 0 && line < doc.lines.len { doc.lines[line] } else { '' }
	prefix := line_text[..byte_index_for_rune_col(line_text, character)]
	use_path := use_path_context(prefix)
	if use_path.found {
		return json2.encode(completion_use_path_items(doc, uri, line, character, use_path, roots))
	}
	if !position_is_code(doc, line, character) {
		return '[]'
	}
	at := vcss.Span{
		line: line + 1
		col:  character + 1
	}
	mut items := []json2.Any{}
	mut seen_vars := map[string]bool{}
	for decl in doc.parsed.index.declarations {
		if !vcss.is_variable_kind(decl.kind) || seen_vars[decl.name] || !span_in_scope(at, decl.scope) {
			continue
		}
		seen_vars[decl.name] = true
		items << json2.Any(map[string]json2.Any{
			'label':  '\$${decl.name}'
			'kind':   6
			'detail': 'vcss variable'
		})
	}
	mut seen_mixins := map[string]bool{}
	for decl in doc.parsed.index.declarations {
		if decl.kind != .mixin || seen_mixins[decl.name] {
			continue
		}
		seen_mixins[decl.name] = true
		items << json2.Any(map[string]json2.Any{
			'label':  '@include ${decl.name}'
			'kind':   3
			'detail': 'vcss mixin'
		})
	}
	mut seen_ns := map[string]bool{}
	for use in doc.parsed.index.uses {
		ns := use.namespace
		if ns == '' || seen_ns[ns] {
			continue
		}
		seen_ns[ns] = true
		items << json2.Any(map[string]json2.Any{
			'label':  '${ns}.'
			'kind':   9
			'detail': 'vcss module namespace'
		})
		resolved := if use.path.starts_with('vcss:') {
			use.path
		} else {
			resolve_relative_path(uri_path(uri), use.path)
		}
		if resolved == '' {
			continue
		}
		if exports := cached_exports(resolved, mut export_cache, mut comp) {
			for name in exports.variables {
				items << json2.Any(map[string]json2.Any{
					'label':  '${ns}.\$${name}'
					'kind':   6
					'detail': 'vcss module variable'
				})
			}
			for name in exports.mixins {
				items << json2.Any(map[string]json2.Any{
					'label':  '@include ${ns}.${name}'
					'kind':   3
					'detail': 'vcss module mixin'
				})
			}
			for name in exports.functions {
				items << json2.Any(map[string]json2.Any{
					'label':  '${ns}.${name}('
					'kind':   3
					'detail': 'vcss module function'
				})
			}
		} else {
			for func in builtin_functions(ns) {
				items << json2.Any(map[string]json2.Any{
					'label':  '${ns}.${func}('
					'kind':   3
					'detail': 'vcss builtin function'
				})
			}
		}
	}
	for kw in ['@use', '@forward', '@mixin', '@include', '@content', '@if', '@each', '@warn', '@error'] {
		items << json2.Any(map[string]json2.Any{
			'label':  kw
			'kind':   14
			'detail': 'vcss directive'
		})
	}
	if in_use_with(prefix) {
		items << completion_config_keys(doc, uri, at, mut comp, mut export_cache)
	}
	return json2.encode(items)
}

struct UsePathContext {
	found      bool
	quote_byte int
	quote      u8
}

// use_path_context recognises a cursor inside an `@use`/`@forward` path. It
// returns the byte offset of the opening quote (or -1 when the quote is not
// typed yet) so the caller can replace the whole partial path.
fn use_path_context(prefix string) UsePathContext {
	mut best := -1
	mut quote_pos := -1
	mut quote := u8(0)
	for kw in ['@use "', "@use '", '@forward "', "@forward '"] {
		if idx := prefix.last_index(kw) {
			rest := prefix[idx + kw.len..]
			if !rest.contains('"') && !rest.contains("'") && idx > best {
				best = idx
				quote_pos = idx + kw.len - 1
				quote = kw[kw.len - 1]
			}
		}
	}
	if best >= 0 {
		return UsePathContext{
			found:      true
			quote_byte: quote_pos
			quote:      quote
		}
	}
	trimmed := prefix.trim_right(' ')
	if trimmed.ends_with('@use') || trimmed.ends_with('@forward') {
		return UsePathContext{
			found:      true
			quote_byte: -1
			quote:      `"`
		}
	}
	return UsePathContext{}
}

fn in_use_path(prefix string) bool {
	return use_path_context(prefix).found
}

fn in_use_with(prefix string) bool {
	mut idx := -1
	for marker in ['with (', 'with('] {
		if found := prefix.last_index(marker) {
			if found > idx {
				idx = found
			}
		}
	}
	if idx < 0 {
		return false
	}
	marker_len := if prefix[idx..].starts_with('with (') { 'with ('.len } else { 'with('.len }
	rest := prefix[idx + marker_len..]
	return !rest.contains(')')
}

fn completion_use_path_names(dir string, dir_part string, exclude string) []string {
	mut out := []string{}
	for name in os.ls(dir) or { []string{} } {
		if !name.ends_with('.vcss') {
			continue
		}
		if os.join_path(dir, name) == exclude {
			continue
		}
		out << dir_part + name
	}
	return out
}

fn completion_use_paths(uri string) []string {
	mut out := completion_use_path_names(os.dir(uri_path(uri)), '', uri_path(uri))
	out.sort()
	return out
}

fn completion_use_path_items(doc Document, uri string, line int, character int, ctx UsePathContext, roots []string) []json2.Any {
	line_text := if line >= 0 && line < doc.lines.len { doc.lines[line] } else { '' }
	cursor_byte := byte_index_for_rune_col(line_text, character)
	typed := if ctx.quote_byte >= 0 && ctx.quote_byte + 1 <= cursor_byte {
		line_text[ctx.quote_byte + 1..cursor_byte]
	} else {
		''
	}
	slash := typed.last_index('/') or { -1 }
	dir_part := if slash >= 0 { typed[..slash + 1] } else { '' }
	mut dirs := [os.join_path(os.dir(uri_path(uri)), dir_part)]
	for root in roots {
		dirs << os.join_path(root, dir_part)
	}
	mut seen := map[string]bool{}
	mut names := []string{}
	for dir in dirs {
		for name in completion_use_path_names(dir, dir_part, uri_path(uri)) {
			if name in seen {
				continue
			}
			seen[name] = true
			names << name
		}
	}
	names.sort()
	mut items := []json2.Any{}
	for name in names {
		q := ctx.quote.ascii_str()
		quoted := '${q}${name}${q}'
		basename := name.all_after_last('/')
		mut item := map[string]json2.Any{
			'label':      name
			'kind':       9
			'detail':     'vcss module'
			'filterText': basename
		}
		if ctx.quote_byte >= 0 {
			start_rune := rune_col_for_byte_index(line_text, ctx.quote_byte)
			start := rune_to_utf16_col(line_text.runes(), start_rune)
			item['textEdit'] = map[string]json2.Any{
				'range':   lsp_range_map(line, start, line, character)
				'newText': quoted
			}
		} else {
			item['insertText'] = quoted
		}
		items << json2.Any(item)
	}
	return items
}

fn completion_config_keys(doc Document, uri string, at vcss.Span, mut comp vcss.Compiler, mut export_cache map[string]LspExportEntry) []json2.Any {
	mut best_line := 0
	mut best_col := 0
	mut best_path := ''
	for use in doc.parsed.index.uses {
		if use.span.line > at.line || (use.span.line == at.line && use.span.col > at.col) {
			continue
		}
		if use.span.line > best_line || (use.span.line == best_line && use.span.col > best_col) {
			best_line = use.span.line
			best_col = use.span.col
			best_path = use.path
		}
	}
	for fwd in doc.parsed.index.forwards {
		if fwd.span.line > at.line || (fwd.span.line == at.line && fwd.span.col > at.col) {
			continue
		}
		if fwd.span.line > best_line || (fwd.span.line == best_line && fwd.span.col > best_col) {
			best_line = fwd.span.line
			best_col = fwd.span.col
			best_path = fwd.path
		}
	}
	if best_path == '' {
		return []
	}
	resolved := if best_path.starts_with('vcss:') {
		best_path
	} else {
		resolve_relative_path(uri_path(uri), best_path)
	}
	if resolved == '' {
		return []
	}
	exports := cached_exports(resolved, mut export_cache, mut comp) or { return [] }
	mut out := []json2.Any{}
	for name in exports.variables {
		out << json2.Any(map[string]json2.Any{
			'label':      '$' + name
			'kind':       6
			'detail':     'vcss config key'
			'insertText': '$' + name + ': '
		})
	}
	return out
}

fn word_at(doc Document, line int, character int) string {
	return word_bounds_at(doc, line, character).word
}

fn variable_at(doc Document, line int, character int) string {
	word := word_at(doc, line, character)
	if word.starts_with('$') && word.len > 1 {
		return word[1..]
	}
	return ''
}

struct LspQualified {
	ns     string
	member string
	is_var bool
}

fn qualified_at(doc Document, line int, character int) LspQualified {
	if line < 0 || line >= doc.runes.len {
		return LspQualified{}
	}
	runes := doc.runes[line]
	if character < 0 || character > runes.len {
		return LspQualified{}
	}
	mut start := character
	for start > 0 && (vcss.is_css_ident_char(runes[start - 1]) || runes[start - 1] == `$`) {
		start--
	}
	mut end := character
	for end < runes.len && (vcss.is_css_ident_char(runes[end]) || runes[end] == `$`) {
		end++
	}
	word := runes[start..end].string()
	mut member := word
	mut member_start := start
	mut is_var := false
	if word.starts_with('$') {
		is_var = true
		member = word[1..]
	} else if start > 0 && runes[start - 1] == `$` {
		is_var = true
		member_start = start - 1
	}
	if member_start > 0 && runes[member_start - 1] == `.` {
		mut ns_end := member_start - 1
		mut ns_start := ns_end
		for ns_start > 0 && vcss.is_css_ident_char(runes[ns_start - 1]) {
			ns_start--
		}
		return LspQualified{
			ns:     runes[ns_start..ns_end].string()
			member: member
			is_var: is_var
		}
	}
	if end < runes.len && runes[end] == `.` {
		mut next_start := end + 1
		mut next_end := next_start
		for next_end < runes.len && vcss.is_css_ident_char(runes[next_end]) {
			next_end++
		}
		return LspQualified{
			ns:     runes[start..end].string()
			member: runes[next_start..next_end].string()
		}
	}
	return LspQualified{}
}

fn builtin_signature(ns string, name string) string {
	return vcss.builtin_signature('vcss:${ns}', name)
}

fn module_hover(doc Document, line int, character int) string {
	word := word_at(doc, line, character)
	qualified := qualified_at(doc, line, character)
	for use in doc.parsed.index.uses {
		if use.namespace == word {
			return 'vcss module `${use.namespace}`\n\npath: `${use.path}`'
		}
		if use.namespace == qualified.ns {
			if use.path.starts_with('vcss:') {
				builtin := use.path[5..]
				sig := builtin_signature(builtin, qualified.member)
				if sig != '' {
					return 'vcss builtin `${builtin}.${qualified.member}`\n\n`${sig}`'
				}
			} else {
				return 'vcss module `${use.namespace}`\n\npath: `${use.path}`\n\nmember: `${qualified.member}`'
			}
		}
	}
	return ''
}

struct LspExportEntry {
	sig     string
	exports vcss.ModuleExports
}

fn lsp_sig(paths []string, mut comp vcss.Compiler) string {
	mut out := strings.Builder{}
	for path in paths {
		sig := comp.fs.sig(path).str()
		out.write_string('${path.len}:${path}${sig.len}:${sig}')
	}
	return out.str()
}

fn cached_exports(path string, mut cache map[string]LspExportEntry, mut comp vcss.Compiler) ?vcss.ModuleExports {
	if path.starts_with('vcss:') {
		key := 'builtin:${path}'
		if entry := cache[key] {
			return entry.exports
		}
		exports := comp.inspect_module(path) or { return none }
		cache[key] = LspExportEntry{
			sig:     ''
			exports: exports
		}
		return exports
	}
	if entry := cache[path] {
		if lsp_sig(entry.exports.deps, mut comp) == entry.sig {
			return entry.exports
		}
		cache.delete(path)
	}
	exports := comp.inspect_module(path) or { return none }
	if cache.len >= 1024 {
		cache.clear()
	}
	cache[path] = LspExportEntry{
		sig:     lsp_sig(exports.deps, mut comp)
		exports: exports
	}
	return exports
}

fn builtin_functions(ns string) []string {
	return vcss.builtin_functions('vcss:${ns}')
}
