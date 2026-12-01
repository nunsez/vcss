module langserver

import json2
import os
import strconv
import time
import vcss

const max_lsp_message_body = 16 * 1024 * 1024

struct RpcIn {
	id     ?json2.Any
	method string
	params ?json2.Any
}

fn any_map(v json2.Any) map[string]json2.Any {
	if v is map[string]json2.Any {
		return v
	}
	return map[string]json2.Any{}
}

fn any_get(v json2.Any, key string) json2.Any {
	m := any_map(v)
	return m[key] or { json2.Any(json2.Null{}) }
}

fn any_mget(m map[string]json2.Any, key string) json2.Any {
	return m[key] or { json2.Any(json2.Null{}) }
}

fn any_str(v json2.Any) string {
	if v is string {
		return v
	}
	return ''
}

fn any_int(v json2.Any) int {
	if v is int {
		return v
	}
	if v is i64 {
		return int(v)
	}
	if v is f64 {
		return int(v)
	}
	return 0
}

fn uri_path(uri string) string {
	mut p := uri
	if p.starts_with('file://') {
		rest := p[7..]
		if rest.starts_with('/') {
			p = rest
		} else {
			slash := rest.index('/') or { rest.len }
			host := rest[..slash]
			path := rest[slash..]
			if host == '' || host == 'localhost' {
				p = path
			} else {
				p = '//' + host + path
			}
		}
	}
	p = uri_decode(p)
	$if windows {
		if p.len >= 3 && p[0] == `/` && p[2] == `:` {
			p = p[1..]
		}
	}
	return p
}

fn uri_decode(s string) string {
	mut out := []u8{cap: s.len}
	mut i := 0
	for i < s.len {
		if s[i] == `%` && i + 2 < s.len {
			value := strconv.parse_int(s[i + 1..i + 3], 16, 8) or { -1 }
			if value >= 0 {
				out << u8(value)
				i += 3
				continue
			}
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

fn send_body(body string) {
	if body.len > max_lsp_message_body {
		eprintln('vcss-lsp: dropping oversized message (${body.len} bytes)')
		return
	}
	print('Content-Length: ${body.len}\r\n\r\n${body}')
}

fn send_json(v json2.Any) {
	body := json2.encode(v, escape_unicode: true, time_as_unix: true)
	send_body(body)
}

fn send_response(id json2.Any, result json2.Any) {
	send_json(map[string]json2.Any{
		'jsonrpc': '2.0'
		'id':      id
		'result':  result
	})
}

fn send_error(id json2.Any, code int, message string) {
	send_json(map[string]json2.Any{
		'jsonrpc': '2.0'
		'id':      id
		'error':   map[string]json2.Any{
			'code':    code
			'message': message
		}
	})
}

fn read_message() ?string {
	mut header := ''
	for {
		ch := read_stdin_exact(1) or { return none }
		header += ch
		if header.ends_with('\r\n\r\n') {
			break
		}
		if header.len > 8192 {
			return none
		}
	}
	mut length := -1
	for line in header.split_into_lines() {
		if line.to_lower().starts_with('content-length:') {
			length = line[15..].trim_space().int()
		}
	}
	if length < 0 || length > max_lsp_message_body {
		return none
	}
	return read_stdin_exact(length) or { none }
}

// lsp_range_width builds a range from UTF-16 columns.
fn lsp_range_width(line int, col int, width int) map[string]json2.Any {
	return map[string]json2.Any{
		'start': map[string]json2.Any{
			'line':      line
			'character': col
		}
		'end':   map[string]json2.Any{
			'line':      line
			'character': col + width
		}
	}
}

fn utf16_width(r rune) int {
	return if r > 0xFFFF { 2 } else { 1 }
}

// utf16_to_rune_col converts an LSP UTF-16 column to a rune index.
fn utf16_to_rune_col(line []rune, utf16_col int) int {
	if utf16_col <= 0 {
		return 0
	}
	mut units := 0
	for i, r in line {
		width := utf16_width(r)
		if units + width > utf16_col {
			return i
		}
		units += width
		if units == utf16_col {
			return i + 1
		}
	}
	return line.len
}

// rune_to_utf16_col converts a rune index to an LSP UTF-16 column.
fn rune_to_utf16_col(line []rune, rune_col int) int {
	mut units := 0
	for i, r in line {
		if i >= rune_col {
			break
		}
		units += utf16_width(r)
	}
	return units
}

fn utf16_to_rune_col_at(runes [][]rune, line int, utf16_col int) int {
	if line < 0 || line >= runes.len {
		return utf16_col
	}
	return utf16_to_rune_col(runes[line], utf16_col)
}

fn diagnostic_range(runes [][]rune, span vcss.Span) map[string]json2.Any {
	line := if span.line > 0 { span.line - 1 } else { 0 }
	mut col := if span.col > 0 { span.col - 1 } else { 0 }
	mut width := 1
	mut line_runes := []rune{}
	if line >= 0 && line < runes.len {
		line_runes = runes[line]
		if line_runes.len == 0 {
			col = 0
		} else {
			if col >= line_runes.len {
				col = line_runes.len - 1
			}
			width = diagnostic_token_width(line_runes, col)
		}
	}
	start := rune_to_utf16_col(line_runes, col)
	end := rune_to_utf16_col(line_runes, col + width)
	return lsp_range_width(line, start, end - start)
}

fn lsp_source_text(path string, fs ?vcss.SourceProvider) string {
	if provider := fs {
		if src := provider.load(path) {
			return src.text
		}
		return ''
	}
	return os.read_file(path) or { '' }
}

// lsp_range_for_source converts a rune-based source position to an LSP range.
fn lsp_range_for_source(path string, line int, col int, width int, fs ?vcss.SourceProvider) map[string]json2.Any {
	line_idx := line - 1
	lines := lsp_source_text(path, fs).split_into_lines()
	if line_idx < 0 || line_idx >= lines.len {
		return lsp_range_width(if line_idx < 0 { 0 } else { line_idx }, if col > 0 {
			col - 1
		} else {
			0
		}, width)
	}
	runes := lines[line_idx].runes()
	start_rune := if col > 0 { col - 1 } else { 0 }
	start := rune_to_utf16_col(runes, start_rune)
	end := rune_to_utf16_col(runes, start_rune + width)
	return lsp_range_width(line_idx, start, end - start)
}

fn diagnostic_token_width(runes []rune, start int) int {
	c := runes[start]
	if c == `$` || c == `@` {
		mut end := start + 1
		for end < runes.len && vcss.is_css_ident_char(runes[end]) {
			end++
		}
		return if end > start + 1 { end - start } else { 1 }
	}
	if c == `"` || c == `'` {
		mut end := start + 1
		for end < runes.len {
			if runes[end] == `\\` {
				end += 2
				continue
			}
			if runes[end] == c {
				end++
				break
			}
			end++
		}
		return end - start
	}
	if c == `/` && start + 1 < runes.len && runes[start + 1] == `*` {
		return runes.len - start
	}
	if vcss.is_css_ident_char(c) {
		mut end := start + 1
		for end < runes.len && vcss.is_css_ident_char(runes[end]) {
			end++
		}
		return end - start
	}
	return 1
}

enum LspTaskKind {
	diagnostics
	completion
	hover
	definition
}

struct LspTask {
	kind      LspTaskKind
	id_json   string
	uri       string
	doc       Document
	version   int
	line      int
	character int
	debounce  bool
	text      string
	closed    bool
}

struct LspResult {
	kind    LspTaskKind
	id_json string
	uri     string
	version int
	payload string
}

fn send_raw_notification(method string, params_json string) {
	body := '{"jsonrpc":"2.0","method":"${method}","params":${params_json}}'
	send_body(body)
}

fn send_raw_response(id_json string, result_json string) {
	body := '{"jsonrpc":"2.0","id":${id_json},"result":${result_json}}'
	send_body(body)
}

fn diagnostics_json(uri string, version int, diagnostics []json2.Any) string {
	mut params := map[string]json2.Any{}
	params['uri'] = uri
	params['version'] = version
	params['diagnostics'] = json2.Any(diagnostics)
	return json2.encode(params)
}

fn diagnostic_item(doc Document, span vcss.Span, severity int, category vcss.ErrCategory, message string, includes []vcss.IncludeFrame, fs ?vcss.SourceProvider) json2.Any {
	mut item := map[string]json2.Any{
		'range':    diagnostic_range(doc.runes, span)
		'severity': severity
		'source':   'vcss'
		'code':     category.diagnostic_code()
		'message':  message
	}
	if includes.len > 0 {
		mut related := []json2.Any{}
		for inc in includes {
			related << json2.Any(map[string]json2.Any{
				'location': map[string]json2.Any{
					'uri':   path_to_uri(inc.path)
					'range': lsp_range_for_source(inc.path, inc.line, inc.col, 1, fs)
				}
				'message':  'included from'
			})
		}
		item['relatedInformation'] = json2.Any(related)
	}
	return json2.Any(item)
}

fn diagnostics_payload(doc Document, uri string, version int, mut comp vcss.Compiler) string {
	mut out := []json2.Any{}
	check := comp.check_parsed(doc.parsed)
	doc_path := doc.parsed.filename
	for e in check.errors {
		if e.path == doc_path || e.path == '' {
			out << diagnostic_item(doc, e.span, 1, e.category, e.message, e.includes, comp.fs)
			continue
		}
		// Errors from imported modules have a span in that module. Point at the
		// include site in the open document instead of drawing the range on an
		// unrelated line.
		mut span := vcss.Span{
			line: 1
			col:  1
		}
		for inc in e.includes {
			if inc.path == doc_path {
				span = vcss.Span{
					line: inc.line
					col:  inc.col
				}
				break
			}
		}
		out << diagnostic_item(doc, span, 1, e.category, '${e.path}: ${e.message}', e.includes, comp.fs)
	}
	for w in check.warnings {
		if w.path == doc_path || w.path == '' {
			out << diagnostic_item(doc, w.span, 2, w.category, w.message, w.includes, comp.fs)
		} else {
			mut span := vcss.Span{
				line: 1
				col:  1
			}
			for inc in w.includes {
				if inc.path == doc_path {
					span = vcss.Span{
						line: inc.line
						col:  inc.col
					}
					break
				}
			}
			out << diagnostic_item(doc, span, 2, w.category, '${w.path}: ${w.message}', w.includes, comp.fs)
		}
	}
	return diagnostics_json(uri, version, out)
}

fn is_variable_kind(kind vcss.DeclarationKind) bool {
	return kind == .variable || kind == .parameter || kind == .loop_variable
		|| kind == .content_parameter
}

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

fn completion_payload(doc Document, uri string, line int, character int, mut comp vcss.Compiler, mut export_cache map[string]LspExportEntry) string {
	at := vcss.Span{
		line: line + 1
		col:  character + 1
	}
	mut items := []json2.Any{}
	mut seen_vars := map[string]bool{}
	for decl in doc.parsed.index.declarations {
		if !is_variable_kind(decl.kind) || seen_vars[decl.name] || !span_in_scope(at, decl.scope) {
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
	return json2.encode(items)
}

fn process_task(task LspTask, mut comp vcss.Compiler, mut overlay vcss.Overlay, mut export_cache map[string]LspExportEntry, results chan LspResult) {
	if task.closed {
		overlay.remove(uri_path(task.uri))
		results <- LspResult{
			kind:    .diagnostics
			uri:     task.uri
			version: 0
			payload: diagnostics_json(task.uri, 0, []json2.Any{})
		}
		return
	}
	// Every non-closed task carries the current document text, including an
	// intentionally empty buffer. Always refresh the overlay: an empty module
	// must not leave stale unsaved content visible to other documents.
	overlay.set(uri_path(task.uri), task.text)
	match task.kind {
		.diagnostics {
			payload := diagnostics_payload(task.doc, task.uri, task.version, mut comp)
			results <- LspResult{
				kind:    .diagnostics
				uri:     task.uri
				version: task.version
				payload: payload
			}
		}
		.completion {
			character := utf16_to_rune_col_at(task.doc.runes, task.line, task.character)
			payload := completion_payload(task.doc, task.uri, task.line, character, mut comp, mut export_cache)
			results <- LspResult{
				kind:    .completion
				id_json: task.id_json
				payload: payload
			}
		}
		.hover {
			character := utf16_to_rune_col_at(task.doc.runes, task.line, task.character)
			hover := hover_text(task.doc, task.uri, task.line, character, mut comp)
			payload := if hover != '' {
				json2.encode(map[string]json2.Any{
					'contents': map[string]json2.Any{
						'kind':  'markdown'
						'value': hover
					}
				})
			} else {
				'null'
			}
			results <- LspResult{
				kind:    .hover
				id_json: task.id_json
				payload: payload
			}
		}
		.definition {
			character := utf16_to_rune_col_at(task.doc.runes, task.line, task.character)
			payload := if loc := definition_result(task.doc, task.uri, task.line, character, mut comp) {
				json2.encode(loc)
			} else {
				'null'
			}
			results <- LspResult{
				kind:    .definition
				id_json: task.id_json
				payload: payload
			}
		}
	}
}

fn lsp_worker(tasks chan LspTask, results chan LspResult) {
	// The signature cache wraps the disk, so it sits below the overlay:
	// unsaved buffers must never be memoised as if they were disk content.
	mut overlay := vcss.new_overlay(vcss.cached_provider(vcss.new_disk_provider()))
	mut comp := vcss.new_compiler(vcss.CompileOptions{
		fs:   vcss.SourceProvider(overlay)
		lint: true
	})
	mut export_cache := map[string]LspExportEntry{}
	for {
		task := <-tasks
		if task.kind == .diagnostics && !task.closed {
			mut latest := task
			if task.debounce {
				// Debounce bursts of didChange events, then keep only the newest
				// diagnostics request. Completion requests are not dropped.
				time.sleep(10 * time.millisecond)
				for {
					mut next := LspTask{}
					if tasks.try_pop(mut next) == .success {
						if next.kind == .diagnostics && !next.closed {
							latest = next
						} else {
							process_task(next, mut comp, mut overlay, mut export_cache, results)
						}
					} else {
						break
					}
				}
			}
			process_task(latest, mut comp, mut overlay, mut export_cache, results)
		} else {
			process_task(task, mut comp, mut overlay, mut export_cache, results)
		}
	}
}

fn lsp_reader(input chan string) {
	for {
		body := read_message() or {
			input <- ''
			return
		}
		input <- body
	}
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
	mut out := ''
	for path in paths {
		sig := comp.fs.sig(path).str()
		out += '${path.len}:${path}${sig.len}:${sig}'
	}
	return out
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

fn source_lines(text string) [][]rune {
	mut lines := [][]rune{}
	for line in text.split_into_lines() {
		lines << line.runes()
	}
	return lines
}

fn overlay_from_docs(docs map[string]string) map[string]string {
	mut out := map[string]string{}
	for uri, text in docs {
		out[uri_path(uri)] = text
	}
	return out
}

fn lsp_prepare_rename(path string, text string, line int, character int, roots []string, docs map[string]string) ?map[string]json2.Any {
	lines := source_lines(text)
	rune_col := utf16_to_rune_col_at(lines, line, character) + 1
	res := vcss.prepare_rename(path, text, line + 1, rune_col, vcss.RenameOptions{
		roots:   roots
		overlay: overlay_from_docs(docs)
	}) or { return none }
	return map[string]json2.Any{
		'range':       diagnostic_range(lines, res.span)
		'placeholder': res.placeholder
	}
}

fn lsp_rename(path string, text string, line int, character int, new_name string, roots []string, docs map[string]string) !map[string]json2.Any {
	lines := source_lines(text)
	rune_col := utf16_to_rune_col_at(lines, line, character) + 1
	res := vcss.rename_symbol(path, text, line + 1, rune_col, new_name, vcss.RenameOptions{
		roots:   roots
		overlay: overlay_from_docs(docs)
	})!
	return map[string]json2.Any{
		'changes': rename_changes(res.edits, docs)
	}
}

fn rename_changes(edits []vcss.RenameEdit, docs map[string]string) map[string]json2.Any {
	mut grouped := map[string][]vcss.RenameEdit{}
	for edit in edits {
		path := os.norm_path(os.abs_path(edit.path))
		mut list := grouped[path] or { []vcss.RenameEdit{} }
		list << edit
		grouped[path] = list
	}
	mut changes := map[string]json2.Any{}
	for path, list in grouped {
		uri := path_to_uri(path)
		text := docs[uri] or { os.read_file(path) or { '' } }
		lines := source_lines(text)
		mut text_edits := []json2.Any{cap: list.len}
		for edit in list {
			text_edits << json2.Any(map[string]json2.Any{
				'range':   diagnostic_range(lines, edit.span)
				'newText': edit.text
			})
		}
		changes[uri] = json2.Any(text_edits)
	}
	return changes
}

fn document_symbols_payload(index vcss.SourceIndex, text string) []json2.Any {
	mut runes := [][]rune{}
	for line in text.split_into_lines() {
		runes << line.runes()
	}
	mut out := []json2.Any{}
	for decl in index.declarations {
		if decl.kind != .variable && decl.kind != .mixin {
			continue
		}
		kind := if decl.kind == .variable { 13 } else { 12 }
		out << json2.Any(map[string]json2.Any{
			'name':           decl.name
			'kind':           kind
			'detail':         decl.signature
			'range':          diagnostic_range(runes, decl.span)
			'selectionRange': diagnostic_range(runes, decl.name_span)
		})
	}
	return out
}

fn whole_document(text string) map[string]json2.Any {
	lines := text.split_into_lines()
	last := if lines.len > 0 { lines.len - 1 } else { 0 }
	last_len := if lines.len > 0 {
		rune_to_utf16_col(lines[last].runes(), lines[last].runes().len)
	} else {
		0
	}
	return map[string]json2.Any{
		'start': map[string]json2.Any{
			'line':      0
			'character': 0
		}
		'end':   map[string]json2.Any{
			'line':      last
			'character': last_len
		}
	}
}

fn handle_lsp_message(msg RpcIn, mut docs map[string]string, mut versions map[string]int, mut doc_cache DocumentCache, mut roots []string, tasks chan LspTask, server_version string) bool {
	match msg.method {
		'initialize' {
			if id := msg.id {
				params := msg.params or { json2.Any(json2.Null{}) }
				root_uri := any_str(any_mget(any_map(params), 'rootUri'))
				if root_uri != '' {
					roots << uri_path(root_uri)
				}
				folders := any_get(params, 'workspaceFolders')
				if folders is []json2.Any {
					for folder in folders {
						uri := any_str(any_mget(any_map(folder), 'uri'))
						if uri != '' {
							roots << uri_path(uri)
						}
					}
				}
				send_response(id, map[string]json2.Any{
					'capabilities': map[string]json2.Any{
						'textDocumentSync':           1
						'hoverProvider':              true
						'definitionProvider':         true
						'documentFormattingProvider': true
						'documentSymbolProvider':     true
						'renameProvider':             map[string]json2.Any{
							'prepareProvider': true
						}
						'completionProvider':         map[string]json2.Any{
							'triggerCharacters': ['$', '@']
						}
					}
					'serverInfo':   map[string]json2.Any{
						'name':    'vcss'
						'version': server_version
					}
				})
			}
		}
		'initialized', '$/cancelRequest' {}
		'shutdown' {
			if id := msg.id {
				send_response(id, json2.Any(json2.Null{}))
			}
		}
		'exit' {
			return true
		}
		'textDocument/didOpen' {
			params := msg.params or { return false }
			td := any_map(any_get(params, 'textDocument'))
			uri := any_str(any_mget(td, 'uri'))
			text := any_str(any_mget(td, 'text'))
			docs[uri] = text
			version := any_int(any_mget(td, 'version'))
			versions[uri] = version
			doc := doc_cache.document(uri, text, version)
			tasks <- LspTask{
				kind:    .diagnostics
				uri:     uri
				doc:     doc
				version: version
				text:    text
			}
		}
		'textDocument/didChange' {
			params := msg.params or { return false }
			td := any_map(any_get(params, 'textDocument'))
			uri := any_str(any_mget(td, 'uri'))
			changes := any_get(params, 'contentChanges')
			if changes is []json2.Any && changes.len > 0 {
				docs[uri] = any_str(any_get(changes[0], 'text'))
			}
			mut version := any_int(any_mget(td, 'version'))
			if version == 0 {
				version = (versions[uri] or { 0 }) + 1
			}
			versions[uri] = version
			text := docs[uri] or { '' }
			doc := doc_cache.document(uri, text, version)
			tasks <- LspTask{
				kind:     .diagnostics
				uri:      uri
				doc:      doc
				version:  version
				debounce: true
				text:     text
			}
		}
		'textDocument/didClose' {
			params := msg.params or { return false }
			td := any_map(any_get(params, 'textDocument'))
			uri := any_str(any_mget(td, 'uri'))
			docs.delete(uri)
			versions.delete(uri)
			doc_cache.remove(uri)
			tasks <- LspTask{
				kind:   .diagnostics
				uri:    uri
				closed: true
			}
		}
		'textDocument/hover' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				version := versions[uri] or { 0 }
				doc := doc_cache.document(uri, docs[uri] or { '' }, version)
				tasks <- LspTask{
					kind:      .hover
					id_json:   json2.encode(id)
					uri:       uri
					doc:       doc
					line:      any_int(any_mget(pos, 'line'))
					character: any_int(any_mget(pos, 'character'))
					text:      docs[uri] or { '' }
				}
			}
		}
		'textDocument/definition' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				version := versions[uri] or { 0 }
				doc := doc_cache.document(uri, docs[uri] or { '' }, version)
				tasks <- LspTask{
					kind:      .definition
					id_json:   json2.encode(id)
					uri:       uri
					doc:       doc
					line:      any_int(any_mget(pos, 'line'))
					character: any_int(any_mget(pos, 'character'))
					text:      docs[uri] or { '' }
				}
			}
		}
		'textDocument/completion' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				version := versions[uri] or { 0 }
				doc := doc_cache.document(uri, docs[uri] or { '' }, version)
				tasks <- LspTask{
					kind:      .completion
					id_json:   json2.encode(id)
					uri:       uri
					doc:       doc
					line:      any_int(any_mget(pos, 'line'))
					character: any_int(any_mget(pos, 'character'))
					text:      docs[uri] or { '' }
				}
			}
		}
		'textDocument/formatting' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				formatted := vcss.format_source(text, uri_path(uri), '\t') or {
					send_error(id, -32603, err.msg())
					return false
				}
				send_response(id, [
					json2.Any(map[string]json2.Any{
						'range':   whole_document(text)
						'newText': formatted
					}),
				])
			}
		}
		'textDocument/documentSymbol' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				index := vcss.source_index(text, uri_path(uri))
				send_response(id, document_symbols_payload(index, text))
			}
		}
		'textDocument/prepareRename' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				line := any_int(any_mget(pos, 'line'))
				character := any_int(any_mget(pos, 'character'))
				payload := lsp_prepare_rename(uri_path(uri), text, line, character, roots, docs)
				if p := payload {
					send_response(id, p)
				} else {
					send_response(id, json2.Any(json2.Null{}))
				}
			}
		}
		'textDocument/rename' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				new_name := any_str(any_get(params, 'newName'))
				line := any_int(any_mget(pos, 'line'))
				character := any_int(any_mget(pos, 'character'))
				payload := lsp_rename(uri_path(uri), text, line, character, new_name, roots,
					docs) or {
					send_error(id, -32603, err.msg())
					return false
				}
				send_response(id, payload)
			}
		}
		else {
			if id := msg.id {
				send_error(id, -32601, 'method not found: ${msg.method}')
			}
		}
	}
	return false
}

// run serves LSP over stdin/stdout until shutdown or EOF.
pub fn run(version string) {
	init_stdin_binary()
	mut docs := map[string]string{}
	mut versions := map[string]int{}
	mut roots := []string{}
	mut doc_cache := new_document_cache()
	input := chan string{cap: 64}
	tasks := chan LspTask{cap: 128}
	results := chan LspResult{cap: 64}
	spawn lsp_reader(input)
	spawn lsp_worker(tasks, results)
	mut running := true
	for running {
		select {
			body := <-input {
				if body == '' {
					running = false
				} else if msg := json2.decode[RpcIn](body) {
					if handle_lsp_message(msg, mut docs, mut versions, mut doc_cache, mut roots, tasks, version) {
						running = false
					}
				}
			}
			res := <-results {
				match res.kind {
					.diagnostics {
						if (versions[res.uri] or { 0 }) == res.version {
							send_raw_notification('textDocument/publishDiagnostics', res.payload)
						}
					}
					.completion, .hover, .definition {
						send_raw_response(res.id_json, res.payload)
					}
				}
			}
		}
	}
}
