module langserver

import json2
import os
import strconv
import strings
import time
import vcss

const max_lsp_message_body = 16 * 1024 * 1024

struct RpcIn {
	id     ?json2.Any
	method ?string
	params ?json2.Any
}

struct ServerState {
mut:
	watch_dynamic bool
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

fn any_bool(v json2.Any) bool {
	if v is bool {
		return v
	}
	return false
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
	roots     []string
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

fn send_raw_request(id_json string, method string, params_json string) {
	body := '{"jsonrpc":"2.0","id":${id_json},"method":"${method}","params":${params_json}}'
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

fn diagnostics_payload(doc Document, uri string, version int, mut comp vcss.Compiler, mut config_cache LspConfigCache, roots []string) string {
	config := config_cache.resolve(doc.parsed.filename, roots)
	if config.path != '' {
		comp.options.lint = config.enabled
		comp.options.lint_passes = config.passes
	} else {
		// A removed config must not leave stale pass selection behind.
		comp.options.lint_passes = []
	}
	mut out := []json2.Any{}
	if config.error_message != '' {
		out << diagnostic_item(doc, vcss.Span{
			line: 1
			col:  1
		}, 1, .user, 'vcss.config: ${config.error_message}', []vcss.IncludeFrame{}, comp.fs)
	}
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
	line_text := if line >= 0 && line < doc.lines.len { doc.lines[line] } else { '' }
	prefix := line_text[..byte_index_for_rune_col(line_text, character)]
	if in_use_path(prefix) {
		items << completion_use_paths(uri)
	}
	if in_use_with(prefix) {
		items << completion_config_keys(doc, uri, at, mut comp, mut export_cache)
	}
	return json2.encode(items)
}

fn in_use_path(prefix string) bool {
	for kw in ['@use "', "@use '", '@forward "', "@forward '"] {
		if idx := prefix.last_index(kw) {
			rest := prefix[idx + kw.len..]
			if !rest.contains('"') && !rest.contains("'") {
				return true
			}
		}
	}
	trimmed := prefix.trim_right(' ')
	return trimmed.ends_with('@use') || trimmed.ends_with('@forward')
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

fn completion_use_paths(uri string) []json2.Any {
	dir := os.dir(uri_path(uri))
	mut out := []json2.Any{}
	for name in os.ls(dir) or { []string{} } {
		if !name.ends_with('.vcss') {
			continue
		}
		if os.join_path(dir, name) == uri_path(uri) {
			continue
		}
		out << json2.Any(map[string]json2.Any{
			'label':      name
			'kind':       9
			'detail':     'vcss module'
			'insertText': name
		})
	}
	return out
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

fn process_task(task LspTask, mut comp vcss.Compiler, mut overlay vcss.Overlay, mut export_cache map[string]LspExportEntry, mut config_cache LspConfigCache, results chan LspResult) {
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
			payload := diagnostics_payload(task.doc, task.uri, task.version, mut comp,
				mut config_cache, task.roots)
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
	mut config_cache := new_lsp_config_cache()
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
							process_task(next, mut comp, mut overlay, mut export_cache, mut config_cache,
								results)
						}
					} else {
						break
					}
				}
			}
			process_task(latest, mut comp, mut overlay, mut export_cache, mut config_cache,
				results)
		} else {
			process_task(task, mut comp, mut overlay, mut export_cache, mut config_cache, results)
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

const semantic_token_types = ['variable', 'mixin', 'parameter', 'namespace']!
const semantic_token_modifiers = ['declaration']!

struct SemToken {
	line     int
	col      int
	length   int
	type_idx int
	mods     int
}

fn utf16_len(runes []rune) int {
	mut n := 0
	for r in runes {
		n += utf16_width(r)
	}
	return n
}

fn sem_add(mut tokens []SemToken, lines [][]rune, span vcss.Span, name string, type_idx int, mods int) {
	if span.line <= 0 || span.col <= 0 || name == '' {
		return
	}
	line := span.line - 1
	if line < 0 || line >= lines.len {
		return
	}
	col := rune_to_utf16_col(lines[line], span.col - 1)
	length := utf16_len(name.runes())
	if length <= 0 {
		return
	}
	tokens << SemToken{
		line:     line
		col:      col
		length:   length
		type_idx: type_idx
		mods:     mods
	}
}

fn semantic_tokens_payload(index vcss.SourceIndex, text string) map[string]json2.Any {
	lines := source_lines(text)
	mut tokens := []SemToken{}
	for d in index.declarations {
		type_idx := match d.kind {
			.variable { 0 }
			.mixin { 1 }
			else { 2 }
		}
		sem_add(mut tokens, lines, d.name_span, d.name, type_idx, 1)
	}
	for r in index.references {
		type_idx := match r.kind {
			.variable { 0 }
			.mixin { 1 }
			.config_key { 0 }
			.forward_member {
				if r.is_var { 0 } else { 1 }
			}
		}
		sem_add(mut tokens, lines, r.name_span, r.name, type_idx, 0)
		if r.namespace_span.line > 0 {
			sem_add(mut tokens, lines, r.namespace_span, r.namespace, 3, 0)
		}
	}
	for use in index.uses {
		if use.namespace_span.line > 0 {
			sem_add(mut tokens, lines, use.namespace_span, use.namespace, 3, 0)
		}
	}
	tokens.sort_with_compare(fn (a &SemToken, b &SemToken) int {
		if a.line != b.line {
			return a.line - b.line
		}
		if a.col != b.col {
			return a.col - b.col
		}
		if a.length != b.length {
			return a.length - b.length
		}
		if a.type_idx != b.type_idx {
			return a.type_idx - b.type_idx
		}
		return a.mods - b.mods
	})
	mut data := []int{cap: tokens.len * 5}
	mut prev_line := 0
	mut prev_col := 0
	mut prev := SemToken{}
	mut has_prev := false
	for t in tokens {
		if has_prev && t.line == prev.line && t.col == prev.col && t.length == prev.length
			&& t.type_idx == prev.type_idx && t.mods == prev.mods {
			continue
		}
		delta_line := t.line - prev_line
		delta_col := if delta_line == 0 { t.col - prev_col } else { t.col }
		data << delta_line
		data << delta_col
		data << t.length
		data << t.type_idx
		data << t.mods
		prev_line = t.line
		prev_col = t.col
		prev = t
		has_prev = true
	}
	return {
		'data': json2.Any(data)
	}
}

struct RuneRange {
	start_line int
	start_col  int
	end_line   int
	end_col    int
}

struct CodeEdit {
	path       string
	start_line int
	start_col  int
	end_line   int
	end_col    int
	text       string
}

fn pos_lt(l1 int, c1 int, l2 int, c2 int) bool {
	return l1 < l2 || (l1 == l2 && c1 < c2)
}

fn range_intersects(a RuneRange, b RuneRange) bool {
	return !pos_lt(a.end_line, a.end_col, b.start_line, b.start_col)
		&& !pos_lt(b.end_line, b.end_col, a.start_line, a.start_col)
}

fn lsp_rune_range(range_ json2.Any, lines [][]rune) RuneRange {
	r := any_map(range_)
	start := any_map(any_mget(r, 'start'))
	end := any_map(any_mget(r, 'end'))
	sl := any_int(any_mget(start, 'line'))
	sc := any_int(any_mget(start, 'character'))
	el := any_int(any_mget(end, 'line'))
	ec := any_int(any_mget(end, 'character'))
	return RuneRange{
		start_line: sl
		start_col:  utf16_to_rune_col_at(lines, sl, sc)
		end_line:   el
		end_col:    utf16_to_rune_col_at(lines, el, ec)
	}
}

fn range_for_span_text(span vcss.Span, text string, lines [][]rune) RuneRange {
	line := span.line - 1
	if line < 0 || line >= lines.len {
		return RuneRange{}
	}
	col := rune_to_utf16_col(lines[line], span.col - 1)
	return RuneRange{
		start_line: line
		start_col:  col
		end_line:   line
		end_col:    col + utf16_len(text.runes())
	}
}

fn lsp_range_map(sl int, sc int, el int, ec int) map[string]json2.Any {
	return {
		'start': map[string]json2.Any{
			'line':      sl
			'character': sc
		}
		'end':   map[string]json2.Any{
			'line':      el
			'character': ec
		}
	}
}

fn changes_from_code_edits(edits []CodeEdit) map[string]json2.Any {
	mut grouped := map[string][]CodeEdit{}
	for e in edits {
		mut list := grouped[e.path] or { []CodeEdit{} }
		list << e
		grouped[e.path] = list
	}
	mut changes := map[string]json2.Any{}
	for path, list in grouped {
		mut sorted := list.clone()
		sorted.sort_with_compare(fn (a &CodeEdit, b &CodeEdit) int {
			if a.start_line != b.start_line {
				return b.start_line - a.start_line
			}
			return b.start_col - a.start_col
		})
		mut arr := []json2.Any{cap: sorted.len}
		for e in sorted {
			arr << json2.Any(map[string]json2.Any{
				'range':   lsp_range_map(e.start_line, e.start_col, e.end_line, e.end_col)
				'newText': e.text
			})
		}
		changes[path_to_uri(path)] = json2.Any(arr)
	}
	return changes
}

fn code_action_json(title string, kind string, preferred bool, edits []CodeEdit) json2.Any {
	return json2.Any(map[string]json2.Any{
		'title':       title
		'kind':        kind
		'isPreferred': preferred
		'edit':        map[string]json2.Any{
			'changes': changes_from_code_edits(edits)
		}
	})
}

// quoted_token_end_col returns the 1-based column just after the closing quote
// of a string token that starts at `start_col` (also 1-based). Escaped quotes
// and escaped backslashes are skipped, so the returned column is a real source
// position even when the decoded path is shorter than its source text.
fn quoted_token_end_col(line string, start_col int) int {
	start := byte_index_for_rune_col(line, start_col - 1)
	if start < 0 || start >= line.len {
		return start_col
	}
	quote := line[start]
	mut i := start + 1
	for i < line.len {
		c := line[i]
		if c == `\\` {
			i += 2
			continue
		}
		if c == quote {
			return line[..i + 1].runes().len + 1
		}
		i++
	}
	return line.len + 1
}

fn byte_index_for_rune_col(line string, col int) int {
	mut n := 0
	mut byte := 0
	for r in line.runes() {
		if n >= col {
			return byte
		}
		byte += r.str().len
		n++
	}
	return line.len
}

fn same_scope(a vcss.SourceScope, b vcss.SourceScope) bool {
	return a.depth == b.depth && a.start.offset == b.start.offset
		&& a.end.offset == b.end.offset
}

fn unique_extract_name(index vcss.SourceIndex, d vcss.SourceCssDeclaration) string {
	mut n := 1
	for {
		candidate := if n == 1 { 'extracted' } else { 'extracted-${n}' }
		mut conflict := false
		for decl in index.declarations {
			if decl.name == candidate && same_scope(decl.scope, d.scope) {
				conflict = true
				break
			}
		}
		if !conflict {
			if _ := vcss.find_variable_at(index.declarations, candidate, d.span) {
				conflict = true
			}
		}
		if !conflict {
			return candidate
		}
		n++
	}
	return 'extracted'
}

fn suggest_namespace(path string, index vcss.SourceIndex, current vcss.SourceUse) string {
	raw := vcss.default_module_namespace(path)
	mut out := strings.Builder{}
	for i, r in raw.runes() {
		if i == 0 {
			out.write_rune(if vcss.is_css_ident_start(r) { r } else { `_` })
		} else {
			out.write_rune(if vcss.is_css_ident_char(r) { r } else { `_` })
		}
	}
	mut base := out.str()
	if base == '' || base == '-' || base == '--' {
		base = 'module'
	}
	mut candidate := base
	mut n := 2
	for {
		mut taken := false
		for use in index.uses {
			if use.span.line == current.span.line && use.span.col == current.span.col {
				continue
			}
			if use.namespace == candidate {
				taken = true
				break
			}
		}
		if !taken {
			return candidate
		}
		candidate = '${base}_${n}'
		n++
	}
	return base
}

fn use_for_source(path string, index vcss.SourceIndex, source string) ?vcss.SourceUse {
	target := os.norm_path(os.abs_path(source))
	for use in index.uses {
		if use.path.starts_with('vcss:') {
			continue
		}
		resolved := vcss.resolve_module_path(path, use.path)
		if os.norm_path(os.abs_path(resolved)) == target {
			return use
		}
	}
	return none
}

fn token_visible(index vcss.SourceIndex, name string, at vcss.Span) bool {
	if d := vcss.find_variable_at(index.declarations, name, at) {
		return d.kind == .variable && d.scope.depth == 0
	}
	// No visible declaration. A top-level variable with the same name may be
	// declared later; using it here would introduce a name error.
	for d in index.declarations {
		if d.kind == .variable && d.scope.depth == 0 && d.name == name {
			return false
		}
	}
	return true
}

fn collect_design_tokens(path string, text string, docs map[string]string) []vcss.DesignToken {
	mut overlay := vcss.new_overlay(vcss.new_disk_provider())
	for uri, t in docs {
		overlay.set(uri_path(uri), t)
	}
	overlay.set(path, text)
	mut out := []vcss.DesignToken{}
	if res := vcss.compile_result(text, path, tokens: true, fs: vcss.SourceProvider(overlay)) {
		for token in res.tokens {
			out << token
		}
	}
	// A token from a module that is not imported yet is still a useful code
	// action, so include tokens from the rest of the workspace. The scan is
	// bounded; if it is too large, current-file tokens remain available.
	workspace := vcss.workspace_tokens(
		roots:     [os.dir(os.abs_path(path))]
		overlay:   overlay_from_docs(docs)
		max_files: 2000
	) or { []vcss.DesignToken{} }
	for token in workspace {
		out << token
	}
	return out
}

fn source_text_for_path(path string, docs map[string]string) string {
	if text := docs[path_to_uri(path)] {
		return text
	}
	return os.read_file(path) or { '' }
}

fn location_json(path string, span vcss.Span, docs map[string]string) json2.Any {
	lines := source_lines(source_text_for_path(path, docs))
	return json2.Any(map[string]json2.Any{
		'uri':   path_to_uri(path)
		'range': diagnostic_range(lines, span)
	})
}

fn workspace_symbol_kind(kind vcss.DeclarationKind) int {
	return match kind {
		.mixin { 12 }
		else { 13 }
	}
}

fn sanitize_ident(raw string) string {
	mut out := strings.Builder{}
	for i, r in raw.runes() {
		if i == 0 {
			out.write_rune(if vcss.is_css_ident_start(r) { r } else { `_` })
		} else {
			out.write_rune(if vcss.is_css_ident_char(r) { r } else { `-` })
		}
	}
	mut text := out.str()
	if text.starts_with('--') {
		text = 'token' + text
	}
	if text == '' || text == '-' {
		return 'token'
	}
	return text
}

fn relative_module_path(from_file string, target string) string {
	from_dir := os.norm_path(os.abs_path(os.dir(from_file)))
	to := os.norm_path(os.abs_path(target))
	sep := os.path_separator
	if to == from_dir {
		return os.file_name(to)
	}
	prefix := from_dir + sep
	if to.starts_with(prefix) {
		return to[prefix.len..].replace(sep, '/')
	}
	from_parts := from_dir.split(sep)
	to_parts := to.split(sep)
	mut common := 0
	for common < from_parts.len && common < to_parts.len
		&& from_parts[common] == to_parts[common] {
		common++
	}
	mut parts := []string{}
	for _ in common .. from_parts.len {
		parts << '..'
	}
	for i in common .. to_parts.len {
		parts << to_parts[i]
	}
	return parts.join('/')
}

fn directive_insert_line(index vcss.SourceIndex, text string) int {
	mut line := 0
	for use in index.uses {
		if use.span.line > line {
			line = use.span.line
		}
	}
	for fwd in index.forwards {
		if fwd.span.line > line {
			line = fwd.span.line
		}
	}
	if line > 0 {
		return line
	}
	lines := text.split_into_lines()
	mut i := 0
	for i < lines.len {
		trimmed := lines[i].trim_space()
		if trimmed == '' || trimmed.starts_with('//') {
			i++
			continue
		}
		if trimmed.starts_with('/*') {
			for i < lines.len {
				if lines[i].contains('*/') {
					i++
					break
				}
				i++
			}
			continue
		}
		break
	}
	return i
}

fn unique_token_name(index vcss.SourceIndex, base string, at vcss.Span) string {
	mut n := 1
	for {
		candidate := if n == 1 { base } else { '${base}-${n}' }
		mut conflict := false
		for d in index.declarations {
			if d.scope.depth == 0 && d.name == candidate {
				conflict = true
				break
			}
		}
		if !conflict {
			if _ := vcss.find_variable_at(index.declarations, candidate, at) {
				conflict = true
			}
		}
		if !conflict {
			return candidate
		}
		n++
	}
	return base
}

fn code_edit_for_range(path string, range RuneRange, text string) CodeEdit {
	return CodeEdit{
		path:       path
		start_line: range.start_line
		start_col:  range.start_col
		end_line:   range.end_line
		end_col:    range.end_col
		text:       text
	}
}

fn strip_important(text string) string {
	lower := text.to_lower()
	imp := lower.last_index('important') or { return text }
	bang := text.last_index('!') or { return text }
	if bang > imp {
		return text
	}
	mut start := bang
	for start > 0 {
		c := text[start - 1]
		if c == ` ` || c == `\t` || c == `\n` || c == `\r` {
			start--
		} else {
			break
		}
	}
	end := imp + 'important'.len
	return text[..start] + text[end..]
}

fn has_flatten_directive(text string, path string) bool {
	parsed := vcss.parse_source(text, path)
	if _ := parsed.pragma.flatten {
		return true
	}
	return false
}

fn code_actions_payload(path string, text string, range_ json2.Any, index vcss.SourceIndex, docs map[string]string, context json2.Any) []json2.Any {
	lines := source_lines(text)
	rr := lsp_rune_range(range_, lines)
	mut actions := []json2.Any{}
	// Add an explicit `as <ns>` to a bare @use. This also makes the namespace
	// renamable, because a default namespace has no alias token.
	for use in index.uses {
		if use.namespace_span.line > 0 || use.span.line <= 0 || use.path_span.line <= 0 {
			continue
		}
		path_line_text := text.split_into_lines()[use.path_span.line - 1]
		path_end_col := quoted_token_end_col(path_line_text, use.path_span.col)
		directive := RuneRange{
			start_line: use.span.line - 1
			start_col:  use.span.col - 1
			end_line:   use.path_span.line - 1
			end_col:    path_end_col
		}
		if !range_intersects(rr, directive) {
			continue
		}
		ns := suggest_namespace(use.path, index, use)
		line := use.path_span.line - 1
		col := rune_to_utf16_col(lines[line], path_end_col - 1)
		actions << code_action_json('Add explicit namespace "as ${ns}"', 'quickfix', true, [
			CodeEdit{
				path:       path
				start_line: line
				start_col:  col
				end_line:   line
				end_col:    col
				text:       ' as ${ns}'
			},
		])
	}
	// Extract a declaration value into a variable. The declaration is inserted
	// immediately before the target declaration, so the value sees exactly the
	// same scope it saw before.
	for d in index.css_decls {
		if d.value_text.trim_space() == '' || d.value_span.line <= 0 || d.value_end.line <= 0 {
			continue
		}
		start_line := d.value_span.line - 1
		end_line := d.value_end.line - 1
		if start_line < 0 || start_line >= lines.len || end_line < 0 || end_line >= lines.len {
			continue
		}
		value_range := RuneRange{
			start_line: start_line
			start_col:  rune_to_utf16_col(lines[start_line], d.value_span.col - 1)
			end_line:   end_line
			end_col:    rune_to_utf16_col(lines[end_line], d.value_end.col - 1)
		}
		if !range_intersects(rr, value_range) {
			continue
		}
		name := unique_extract_name(index, d)
		decl_line := text.split_into_lines()[d.span.line - 1]
		prefix := decl_line[..byte_index_for_rune_col(decl_line, d.span.col - 1)]
		mut edits := []CodeEdit{}
		edits << CodeEdit{
			path:       path
			start_line: value_range.start_line
			start_col:  value_range.start_col
			end_line:   value_range.end_line
			end_col:    value_range.end_col
			text:       '$' + name
		}
		if prefix.trim_space() == '' {
			edits << CodeEdit{
				path:       path
				start_line: d.span.line - 1
				start_col:  0
				end_line:   d.span.line - 1
				end_col:    0
				text:       '${d.indent}\$${name}: ${d.value_text};\n'
			}
		} else if !d.value_text.contains('\n') {
			line := d.span.line - 1
			col := rune_to_utf16_col(lines[line], d.span.col - 1)
			edits << CodeEdit{
				path:       path
				start_line: line
				start_col:  col
				end_line:   line
				end_col:    col
				text:       '\$${name}: ${d.value_text}; '
			}
		} else {
			continue
		}
		actions << code_action_json('Extract value to \$${name}', 'refactor.extract', false,
			edits)
	}
	// Replace a literal with an existing design token. Tokens from the current
	// file are preferred; a token from an imported module is offered as
	// ns.$token. When the module is not imported yet, the action also inserts a
	// minimal @use. When no token matches, a new token can be created.
	mut tokens := []vcss.DesignToken{}
	mut tokens_loaded := false
	mut seen_refs := map[string]bool{}
	for d in index.css_decls {
		for lit in d.literals {
			lit_range := range_for_span_text(lit.span, lit.source_text, lines)
			if !range_intersects(rr, lit_range) {
				continue
			}
			if !tokens_loaded {
				tokens = collect_design_tokens(path, text, docs)
				tokens_loaded = true
			}
			mut matched := false
			for token in tokens {
				if token.value != lit.text || token.type_ != lit.type_ {
					continue
				}
				matched = true
				mut reference := ''
				mut title := ''
				mut edits := []CodeEdit{}
				if os.norm_path(os.abs_path(token.source)) == os.norm_path(os.abs_path(path)) {
					if !token_visible(index, token.name, lit.span) {
						continue
					}
					reference = '$' + token.name
					title = 'Use token \$${token.name}'
					edits << code_edit_for_range(path, lit_range, reference)
				} else {
					if use := use_for_source(path, index, token.source) {
						reference = '${use.namespace}.$' + token.name
						title = 'Use token ${use.namespace}.\$${token.name}'
						edits << code_edit_for_range(path, lit_range, reference)
					} else {
						if token.source.starts_with('vcss:') {
							continue
						}
						rel := relative_module_path(path, token.source)
						if rel == '' {
							continue
						}
						ns := suggest_namespace(token.source, index, vcss.SourceUse{})
						reference = '${ns}.$' + token.name
						title = 'Add @use and use token ${ns}.\$${token.name}'
						insert_line := directive_insert_line(index, text)
						edits << CodeEdit{
							path:       path
							start_line: insert_line
							start_col:  0
							end_line:   insert_line
							end_col:    0
							text:       '@use "${rel}" as ${ns};\n'
						}
						edits << code_edit_for_range(path, lit_range, reference)
					}
				}
				if reference in seen_refs {
					continue
				}
				seen_refs[reference] = true
				actions << code_action_json(title, 'refactor.rewrite', false, edits)
			}
			if !matched && d.property != '' && lit.source_text != '' {
				base := sanitize_ident('${d.property}-${lit.text}')
				name := unique_token_name(index, base, lit.span)
				insert_line := directive_insert_line(index, text)
				actions << code_action_json('Create token \$${name}', 'refactor.extract',
					false, [
						CodeEdit{
							path:       path
							start_line: insert_line
							start_col:  0
							end_line:   insert_line
							end_col:    0
							text:       '\$${name}: ${lit.source_text};\n'
						},
						code_edit_for_range(path, lit_range, '$' + name),
					])
			}
		}
	}
	// Remove a private variable flagged by the unused lint pass. Only a
	// single-line declaration at the start of its line is safe to delete.
	diagnostics := any_get(context, 'diagnostics')
	if diagnostics is []json2.Any {
		for diagnostic in diagnostics {
			item := any_map(diagnostic)
			message := any_str(any_mget(item, 'message'))
			if any_str(any_mget(item, 'code')) == 'unsupported'
				&& message.contains('`&` concatenation') {
				if !has_flatten_directive(text, path) {
					actions << code_action_json('Enable flatten for this file', 'quickfix',
						true, [
							CodeEdit{
								path:       path
								start_line: 0
								start_col:  0
								end_line:   0
								end_col:    0
								text:       '/* @vcss: flatten */\n'
							},
						])
				}
				continue
			}
			if any_str(any_mget(item, 'code')) != 'lint' {
				continue
			}
			dr := any_map(any_mget(item, 'range'))
			start := any_map(any_mget(dr, 'start'))
			line := any_int(any_mget(start, 'line'))
			character := any_int(any_mget(start, 'character'))
			if line < 0 || line >= lines.len {
				continue
			}
			rune_col := utf16_to_rune_col_at(lines, line, character) + 1
			if message.contains('!important') {
				mut decl_fact := vcss.SourceCssDeclaration{}
				mut found_decl := false
				for d in index.css_decls {
					if d.span.line == line + 1 && d.span.col == rune_col {
						decl_fact = d
						found_decl = true
						break
					}
				}
				if !found_decl {
					continue
				}
				new_value := strip_important(decl_fact.value_text)
				if new_value == decl_fact.value_text || new_value.trim_space() == '' {
					continue
				}
				start_line := decl_fact.value_span.line - 1
				end_line := decl_fact.value_end.line - 1
				if start_line < 0 || start_line >= lines.len || end_line < 0
					|| end_line >= lines.len {
					continue
				}
				actions << code_action_json('Remove !important', 'quickfix', true, [
					CodeEdit{
						path:       path
						start_line: start_line
						start_col:  rune_to_utf16_col(lines[start_line],
							decl_fact.value_span.col - 1)
						end_line:   end_line
						end_col:    rune_to_utf16_col(lines[end_line],
							decl_fact.value_end.col - 1)
						text:       new_value
					},
				])
				continue
			}
			if !message.starts_with('unused variable "') {
				continue
			}
			mut target := vcss.SourceDeclaration{}
			mut found := false
			for decl in index.declarations {
				if decl.kind == .variable && decl.span.line == line + 1
					&& decl.span.col == rune_col {
					target = decl
					found = true
					break
				}
			}
			if !found {
				continue
			}
			line_text := text.split_into_lines()[line]
			prefix := line_text[..byte_index_for_rune_col(line_text, target.span.col - 1)]
			if prefix.trim_space() != '' || !line_text.trim_space().ends_with(';') {
				continue
			}
			mut end_line := line + 1
			mut end_col := 0
			if end_line >= lines.len {
				end_line = line
				end_col = utf16_len(lines[line])
			}
			actions << code_action_json('Remove unused variable "${target.name}"', 'quickfix',
				true, [
					CodeEdit{
						path:       path
						start_line: line
						start_col:  0
						end_line:   end_line
						end_col:    end_col
						text:       ''
					},
				])
		}
	}
	return actions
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

fn config_changed(changes []json2.Any) bool {
	for change in changes {
		path := uri_path(any_str(any_mget(any_map(change), 'uri')))
		if path != '' && os.base(path) == 'vcss.config' {
			return true
		}
	}
	return false
}

fn handle_lsp_message(msg RpcIn, mut docs map[string]string, mut versions map[string]int, mut doc_cache DocumentCache, mut roots []string, mut workspace_cache vcss.WorkspaceCache, tasks chan LspTask, server_version string, mut state ServerState) bool {
	match msg.method or { '' } {
		'initialize' {
			if id := msg.id {
				params := msg.params or { json2.Any(json2.Null{}) }
				caps := any_map(any_get(params, 'capabilities'))
				workspace_caps := any_map(any_get(caps, 'workspace'))
				watch_caps := any_map(any_get(workspace_caps, 'didChangeWatchedFiles'))
				state.watch_dynamic = any_bool(any_mget(watch_caps, 'dynamicRegistration'))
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
						'referencesProvider':         true
						'documentHighlightProvider':  true
						'workspaceSymbolProvider':    true
						'codeActionProvider':         map[string]json2.Any{
							'codeActionKinds': ['quickfix', 'refactor.extract', 'refactor.rewrite']
						}
						'semanticTokensProvider':     map[string]json2.Any{
							'legend': map[string]json2.Any{
								'tokenTypes':     semantic_token_types[..]
								'tokenModifiers': semantic_token_modifiers[..]
							}
							'full':   true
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
		'initialized' {
			if state.watch_dynamic {
				send_raw_request('"vcss-config-watch"', 'client/registerCapability',
					'{"registrations":[{"id":"vcss-config-watch","method":"workspace/didChangeWatchedFiles","registerOptions":{"watchers":[{"globPattern":"**/vcss.config"}]}}]}')
			}
		}
		'$/cancelRequest' {}
		'shutdown' {
			if id := msg.id {
				send_response(id, json2.Any(json2.Null{}))
			}
		}
		'exit' {
			return true
		}
		'workspace/didChangeWatchedFiles' {
			params := msg.params or { return false }
			changes := any_get(params, 'changes')
			if changes is []json2.Any && config_changed(changes) {
				for uri, text in docs {
					version := versions[uri] or { 0 }
					doc := doc_cache.document(uri, text, version)
					tasks <- LspTask{
						kind:    .diagnostics
						uri:     uri
						doc:     doc
						version: version
						text:    text
						roots:   roots
					}
				}
			}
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
				roots:   roots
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
				roots:    roots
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
		'textDocument/references' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				path := uri_path(uri)
				pos := any_map(any_get(params, 'position'))
				line := any_int(any_mget(pos, 'line'))
				character := any_int(any_mget(pos, 'character'))
				lines := source_lines(text)
				rune_col := utf16_to_rune_col_at(lines, line, character) + 1
				context := any_map(any_get(params, 'context'))
				include := any_bool(any_mget(context, 'includeDeclaration'))
				refs := vcss.find_references(path, text, line + 1, rune_col,
					roots:               roots
					overlay:             overlay_from_docs(docs)
					include_declaration: include
					cache:               &workspace_cache
				) or { []vcss.ReferenceLocation{} }
				mut out := []json2.Any{cap: refs.len}
				for r in refs {
					out << location_json(r.path, r.span, docs)
				}
				send_response(id, json2.Any(out))
			}
		}
		'textDocument/documentHighlight' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				path := uri_path(uri)
				pos := any_map(any_get(params, 'position'))
				line := any_int(any_mget(pos, 'line'))
				character := any_int(any_mget(pos, 'character'))
				lines := source_lines(text)
				rune_col := utf16_to_rune_col_at(lines, line, character) + 1
				spans := vcss.document_highlights(path, text, line + 1, rune_col) or {
					[]vcss.Span{}
				}
				mut out := []json2.Any{cap: spans.len}
				for span in spans {
					out << json2.Any(map[string]json2.Any{
						'range': diagnostic_range(lines, span)
						'kind':  1
					})
				}
				send_response(id, json2.Any(out))
			}
		}
		'workspace/symbol' {
			if id := msg.id {
				params := msg.params or { return false }
				query := any_str(any_mget(any_map(params), 'query'))
				symbols := vcss.workspace_symbols(query,
					roots:   roots
					overlay: overlay_from_docs(docs)
					cache:   &workspace_cache
				) or { []vcss.WorkspaceSymbol{} }
				mut out := []json2.Any{cap: symbols.len}
				for symbol in symbols {
					out << json2.Any(map[string]json2.Any{
						'name':     symbol.name
						'kind':     workspace_symbol_kind(symbol.kind)
						'location': location_json(symbol.path, symbol.span, docs)
					})
				}
				send_response(id, json2.Any(out))
			}
		}
		'textDocument/codeAction' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				index := vcss.source_index(text, uri_path(uri))
				actions := code_actions_payload(uri_path(uri), text, any_get(params, 'range'),
					index, docs, any_get(params, 'context'))
				send_response(id, json2.Any(actions))
			}
		}
		'textDocument/semanticTokens/full' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				index := vcss.source_index(text, uri_path(uri))
				send_response(id, semantic_tokens_payload(index, text))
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
				// A response to a server request has an id but no method.
				if method := msg.method {
					send_error(id, -32601, 'method not found: ${method}')
				}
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
	mut workspace_cache := vcss.new_workspace_cache()
	mut state := ServerState{}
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
					if handle_lsp_message(msg, mut docs, mut versions, mut doc_cache, mut roots, mut workspace_cache, tasks, version,
						mut state) {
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
