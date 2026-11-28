module langserver

import json2
import os
import time
import vcss

struct RpcIn {
	id     ?json2.Any
	method string
	params ?json2.Any
}

fn lsp_is_ident_start(ch rune) bool {
	return (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || ch == `_` || ch == `-`
}

fn lsp_is_ident_char(ch rune) bool {
	return lsp_is_ident_start(ch) || (ch >= `0` && ch <= `9`)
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
		p = p[7..]
	}
	return p.replace('%20', ' ')
}

fn send_json(v json2.Any) {
	body := json2.encode(v, escape_unicode: true, time_as_unix: true)
	print('Content-Length: ${body.len}\r\n\r\n${body}')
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
	if length < 0 {
		return none
	}
	return read_stdin_exact(length) or { none }
}

fn lsp_range(line int, col int) map[string]json2.Any {
	return lsp_range_width(line, col, 1)
}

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

fn diagnostic_range(text string, span vcss.Span) map[string]json2.Any {
	lines := text.split_into_lines()
	line := if span.line > 0 { span.line - 1 } else { 0 }
	mut col := if span.col > 0 { span.col - 1 } else { 0 }
	mut width := 1
	if line >= 0 && line < lines.len {
		runes := lines[line].runes()
		if runes.len == 0 {
			col = 0
		} else {
			if col >= runes.len {
				col = runes.len - 1
			}
			width = diagnostic_token_width(runes, col)
		}
	}
	return lsp_range_width(line, col, width)
}

fn diagnostic_token_width(runes []rune, start int) int {
	c := runes[start]
	if c == `$` || c == `@` {
		mut end := start + 1
		for end < runes.len && lsp_is_ident_char(runes[end]) {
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
	if lsp_is_ident_char(c) {
		mut end := start + 1
		for end < runes.len && lsp_is_ident_char(runes[end]) {
			end++
		}
		return end - start
	}
	return 1
}

enum LspTaskKind {
	diagnostics
	completion
}

struct LspTask {
	kind      LspTaskKind
	id_json   string
	uri       string
	filename  string
	text      string
	version   int
	line      int
	character int
	debounce  bool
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
	print('Content-Length: ${body.len}\r\n\r\n${body}')
}

fn send_raw_response(id_json string, result_json string) {
	body := '{"jsonrpc":"2.0","id":${id_json},"result":${result_json}}'
	print('Content-Length: ${body.len}\r\n\r\n${body}')
}

fn diagnostics_json(uri string, diagnostics []json2.Any) string {
	mut params := map[string]json2.Any{}
	params['uri'] = uri
	params['diagnostics'] = json2.Any(diagnostics)
	return json2.encode(params)
}

fn diagnostic_item(text string, span vcss.Span, severity int, category vcss.ErrCategory, message string) json2.Any {
	return json2.Any(map[string]json2.Any{
		'range':    diagnostic_range(text, span)
		'severity': severity
		'source':   'vcss'
		'code':     category.str()
		'message':  message
	})
}

fn diagnostics_payload(text string, filename string, uri string, mut ws vcss.Workspace) string {
	mut out := []json2.Any{}
	check := ws.check(text, filename)
	for e in check.errors {
		out << diagnostic_item(text, e.span, 1, e.category, e.message)
	}
	for w in check.warnings {
		out << diagnostic_item(text, w.span, 2, w.category, w.message)
	}
	return diagnostics_json(uri, out)
}

fn completion_payload(text string, uri string, line int, character int, mut ws vcss.Workspace, mut export_cache map[string]LspExportEntry) string {
	_ = line
	_ = character
	mut items := []json2.Any{}
	for name in collect_variables(text) {
		items << json2.Any(map[string]json2.Any{
			'label':  '\$${name}'
			'kind':   6
			'detail': 'vcss variable'
		})
	}
	for name in collect_mixins(text) {
		items << json2.Any(map[string]json2.Any{
			'label':  '@include ${name}'
			'kind':   3
			'detail': 'vcss mixin'
		})
	}
	for entry in collect_namespaces(text) {
		ns := entry.ns
		items << json2.Any(map[string]json2.Any{
			'label':  '${ns}.'
			'kind':   9
			'detail': 'vcss module namespace'
		})
		resolved := if entry.path.starts_with('vcss:') {
			entry.path
		} else {
			base := os.dir(uri_path(uri))
			if base == '' { entry.path } else { os.join_path(base, entry.path) }
		}
		if exports := cached_exports(resolved, mut export_cache, ws.module_cache()) {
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

fn process_task(task LspTask, mut ws vcss.Workspace, mut export_cache map[string]LspExportEntry, results chan LspResult) {
	match task.kind {
		.diagnostics {
			payload := diagnostics_payload(task.text, task.filename, task.uri, mut ws)
			results <- LspResult{
				kind:    .diagnostics
				uri:     task.uri
				version: task.version
				payload: payload
			}
		}
		.completion {
			payload := completion_payload(task.text, task.uri, task.line, task.character, mut ws, mut export_cache)
			results <- LspResult{
				kind:    .completion
				id_json: task.id_json
				payload: payload
			}
		}
	}
}

fn lsp_worker(tasks chan LspTask, results chan LspResult) {
	mut ws := vcss.new_workspace(vcss.CompileOptions{})
	mut export_cache := map[string]LspExportEntry{}
	for {
		task := <-tasks
		if task.kind == .diagnostics {
			mut latest := task
			if task.debounce {
				// Debounce bursts of didChange events, then keep only the newest
				// diagnostics request. Completion requests are not dropped.
				time.sleep(10 * time.millisecond)
				for {
					mut next := LspTask{}
					if tasks.try_pop(mut next) == .success {
						if next.kind == .diagnostics {
							latest = next
						} else {
							process_task(next, mut ws, mut export_cache, results)
						}
					} else {
						break
					}
				}
			}
			process_task(latest, mut ws, mut export_cache, results)
		} else {
			process_task(task, mut ws, mut export_cache, results)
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

fn word_at(text string, line int, character int) string {
	return word_bounds_at(text, line, character).word
}

fn variable_at(text string, line int, character int) string {
	word := word_at(text, line, character)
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

fn qualified_at(text string, line int, character int) LspQualified {
	lines := text.split_into_lines()
	if line < 0 || line >= lines.len {
		return LspQualified{}
	}
	runes := lines[line].runes()
	if character < 0 || character > runes.len {
		return LspQualified{}
	}
	mut start := character
	for start > 0 && (lsp_is_ident_char(runes[start - 1]) || runes[start - 1] == `$`) {
		start--
	}
	mut end := character
	for end < runes.len && (lsp_is_ident_char(runes[end]) || runes[end] == `$`) {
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
		for ns_start > 0 && lsp_is_ident_char(runes[ns_start - 1]) {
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
		for next_end < runes.len && lsp_is_ident_char(runes[next_end]) {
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
	match ns {
		'list' {
			match name {
				'length' { return 'length($list)' }
				'get' { return 'get($list, $index, $default)' }
				'join' { return 'join($a, $b)' }
				'append' { return 'append($list, $value)' }
				'to-text' { return 'to-text($list, $sep)' }
				else {}
			}
		}
		'map' {
			if name == 'get' {
				return 'get($map, $key, $default)'
			}
		}
		'math' {
			match name {
				'round' { return 'round($n)' }
				'floor' { return 'floor($n)' }
				'ceil' { return 'ceil($n)' }
				'abs' { return 'abs($n)' }
				else {}
			}
		}
		else {}
	}
	return ''
}

fn module_hover(text string, line int, character int) string {
	word := word_at(text, line, character)
	qualified := qualified_at(text, line, character)
	for entry in collect_namespaces(text) {
		if entry.ns == word {
			return 'vcss module `${entry.ns}`\n\npath: `${entry.path}`'
		}
		if entry.ns == qualified.ns {
			if entry.path.starts_with('vcss:') {
				builtin := entry.path[5..]
				sig := builtin_signature(builtin, qualified.member)
				if sig != '' {
					return 'vcss builtin `${builtin}.${qualified.member}`\n\n`${sig}`'
				}
			} else {
				return 'vcss module `${entry.ns}`\n\npath: `${entry.path}`\n\nmember: `${qualified.member}`'
			}
		}
	}
	return ''
}

fn collect_variables(text string) []string {
	mut seen := map[string]bool{}
	mut out := []string{}
	for line in text.split_into_lines() {
		mut i := 0
		for i < line.len {
			if line[i] == `$` && (i + 1 < line.len) && lsp_is_ident_start(rune(line[i + 1])) {
				mut j := i + 2
				for (j < line.len) && lsp_is_ident_char(rune(line[j])) {
					j++
				}
				name := line[i + 1..j]
				if !seen[name] {
					seen[name] = true
					out << name
				}
				i = j
				continue
			}
			i++
		}
	}
	return out
}

struct LspNamespace {
	ns   string
	path string
}

fn collect_namespaces(text string) []LspNamespace {
	mut seen := map[string]bool{}
	mut out := []LspNamespace{}
	for line in text.split_into_lines() {
		t := line.trim_space()
		if !t.starts_with('@use ') {
			continue
		}
		q := if t.contains('"') { '"' } else { "'" }
		first := t.index(q) or { continue }
		rest := t[first + 1..]
		second := rest.index(q) or { continue }
		path := rest[..second]
		mut ns := ''
		after := rest[second + 1..].trim_space()
		if after.starts_with('as ') {
			parts := after[3..].fields()
			if parts.len > 0 {
				name := parts[0].trim_right(';')
				if name != '*' {
					ns = name
				}
			}
		} else if path.starts_with('vcss:') {
			ns = path[5..]
		} else {
			base := path.all_after_last('/')
			ns = base.all_before_last('.')
		}
		if ns != '' && !seen[ns] {
			seen[ns] = true
			out << LspNamespace{
				ns:   ns
				path: path
			}
		}
	}
	return out
}

struct LspExportEntry {
	sig     string
	exports vcss.ModuleExports
}

fn lsp_sig(paths []string) string {
	mut parts := []string{}
	for path in paths {
		parts << '${path}:${vcss.file_signature(path)}'
	}
	return parts.join('|')
}

fn cached_exports(path string, mut cache map[string]LspExportEntry, module_cache &vcss.ModuleCache) ?vcss.ModuleExports {
	if path.starts_with('vcss:') {
		key := 'builtin:${path}'
		if entry := cache[key] {
			return entry.exports
		}
		exports := vcss.inspect_module_cached(path, module_cache) or { return none }
		cache[key] = LspExportEntry{
			sig:     ''
			exports: exports
		}
		return exports
	}
	if entry := cache[path] {
		if lsp_sig(entry.exports.deps) == entry.sig {
			return entry.exports
		}
		cache.delete(path)
	}
	exports := vcss.inspect_module_cached(path, module_cache) or { return none }
	cache[path] = LspExportEntry{
		sig:     lsp_sig(exports.deps)
		exports: exports
	}
	return exports
}

fn collect_mixins(text string) []string {
	mut seen := map[string]bool{}
	mut out := []string{}
	for line in text.split_into_lines() {
		t := line.trim_space()
		if !t.starts_with('@mixin ') {
			continue
		}
		rest := t[7..].trim_space()
		mut end := 0
		for end < rest.len && (lsp_is_ident_char(rune(rest[end])) || rest[end] == `-`) {
			end++
		}
		if end > 0 {
			name := rest[..end]
			if !seen[name] {
				seen[name] = true
				out << name
			}
		}
	}
	return out
}

fn builtin_functions(ns string) []string {
	match ns {
		'list' { return ['length', 'get', 'join', 'append', 'to-text'] }
		'map' { return ['get'] }
		'math' { return ['round', 'floor', 'ceil', 'abs'] }
		else {}
	}
	return []
}

fn whole_document(text string) map[string]json2.Any {
	lines := text.split_into_lines()
	last := if lines.len > 0 { lines.len - 1 } else { 0 }
	last_len := if lines.len > 0 { lines[last].runes().len } else { 0 }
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

fn handle_lsp_message(msg RpcIn, mut docs map[string]string, mut versions map[string]int, mut decl_cache ModuleDeclCache, mut doc_cache DocumentDeclCache, tasks chan LspTask, server_version string) bool {
	match msg.method {
		'initialize' {
			if id := msg.id {
				send_response(id, map[string]json2.Any{
					'capabilities': map[string]json2.Any{
						'textDocumentSync':           1
						'hoverProvider':              true
						'definitionProvider':         true
						'documentFormattingProvider': true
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
			tasks <- LspTask{
				kind:     .diagnostics
				uri:      uri
				filename: uri_path(uri)
				text:     text
				version:  version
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
			tasks <- LspTask{
				kind:     .diagnostics
				uri:      uri
				filename: uri_path(uri)
				text:     docs[uri] or { '' }
				version:  version
				debounce: true
			}
		}
		'textDocument/didClose' {
			params := msg.params or { return false }
			td := any_map(any_get(params, 'textDocument'))
			uri := any_str(any_mget(td, 'uri'))
			docs.delete(uri)
			versions.delete(uri)
			doc_cache.remove(uri)
		}
		'textDocument/hover' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				line := any_int(any_mget(pos, 'line'))
				character := any_int(any_mget(pos, 'character'))
				version := versions[uri] or { 0 }
				decls := doc_cache.declarations(uri, text, version)
				hover := hover_text(text, uri, line, character, decls, mut decl_cache)
				if hover != '' {
					send_response(id, map[string]json2.Any{
						'contents': map[string]json2.Any{
							'kind':  'markdown'
							'value': hover
						}
					})
				} else {
					send_response(id, json2.Any(json2.Null{}))
				}
			}
		}
		'textDocument/definition' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				line := any_int(any_mget(pos, 'line'))
				character := any_int(any_mget(pos, 'character'))
				version := versions[uri] or { 0 }
				decls := doc_cache.declarations(uri, text, version)
				if loc := definition_result(text, uri, line, character, decls, mut decl_cache) {
					send_response(id, loc)
				} else {
					send_response(id, json2.Any(json2.Null{}))
				}
			}
		}
		'textDocument/completion' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				tasks <- LspTask{
					kind:      .completion
					id_json:   json2.encode(id)
					uri:       uri
					text:      docs[uri] or { '' }
					line:      any_int(any_mget(pos, 'line'))
					character: any_int(any_mget(pos, 'character'))
				}
			}
		}
		'textDocument/formatting' {
			if id := msg.id {
				params := msg.params or { return false }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				text := docs[uri] or { '' }
				formatted := vcss.format_source(text, uri_path(uri), '  ') or {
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
	mut docs := map[string]string{}
	mut versions := map[string]int{}
	mut decl_cache := new_module_decl_cache()
	mut doc_cache := new_document_decl_cache()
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
					if handle_lsp_message(msg, mut docs, mut versions, mut decl_cache, mut doc_cache, tasks, version) {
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
					.completion {
						send_raw_response(res.id_json, res.payload)
					}
				}
			}
		}
	}
}
