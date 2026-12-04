module langserver

import json2
import lint
import os
import strconv
import time
import vcss

const max_lsp_message_body = 16 * 1024 * 1024

struct RpcIn {
	id     ?json2.Any
	method ?string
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

// lsp_completion_triggers lists the characters that open the completion list.
// `"` starts a module path and `/` descends into a directory, so accepting a
// directory item re-triggers the list.
fn lsp_completion_triggers() []string {
	return ['$', '@', '.', ':', '"', '/']
}

fn send_body(body string) {
	if body.len > max_lsp_message_body {
		eprintln('vcss-lsp: dropping oversized message (${body.len} bytes)')
		return
	}
	print('Content-Length: ${body.len}\r\n\r\n${body}')
}

// enqueue_lsp and enqueue_heavy bound how long the message loop can block on a
// full worker queue. A worker that is waiting for the result channel can no
// longer deadlock the server: the enqueue times out, and request tasks get an
// explicit error instead of leaving the client waiting forever.
fn enqueue_lsp(tasks chan LspTask, mut config ServerConfig, task LspTask, docs map[string]string) {
	mut next := task
	// The worker reads this map while the main loop may still be applying
	// didChange/didOpen/didClose updates to it, so it needs its own snapshot.
	next.docs = docs.clone()
	if next.uri != '' {
		if next.kind == .diagnostics {
			next.lint_settings = config.cached_lint_settings_for_uri(next.roots, uri_path(next.uri))
		}
		cfg := config.project_for_uri(next.roots, uri_path(next.uri))
		if cfg.root != '' {
			next.project_root = cfg.resolve_project_path(cfg.root)
		}
		next.project_aliases = resolved_project_aliases(cfg)
	}
	// Diagnostics and cache invalidation are notifications: dropping them leaves
	// the client with stale results, so they get a longer backpressure window.
	// Request tasks still fail fast with a JSON-RPC error.
	timeout := if next.kind == .diagnostics || next.kind == .invalidate {
		2 * time.second
	} else {
		100 * time.millisecond
	}
	select {
		tasks <- next {
		}
		timeout {
			if task.id_json != '' {
				send_raw_error(task.id_json, -32603, 'server busy')
			}
		}
	}
}

fn resolved_project_aliases(cfg vcss.ProjectConfig) map[string]string {
	if cfg.aliases.len == 0 {
		return map[string]string{}
	}
	mut aliases := map[string]string{}
	for key, target in cfg.aliases {
		aliases[key] = cfg.resolve_project_path(target)
	}
	return aliases
}

fn project_aliases_for(config &ServerConfig, roots []string, path string) map[string]string {
	return resolved_project_aliases(config.project_for_uri(roots, path))
}

fn enqueue_heavy(heavy chan HeavyTask, task HeavyTask) {
	select {
		heavy <- task {
		}
		100 * time.millisecond {
			if task.id_json != '' {
				send_raw_error(task.id_json, -32603, 'server busy')
			}
		}
	}
}

fn send_json(v json2.Any) {
	body := json2.encode(v, escape_unicode: true, time_as_unix: true)
	send_body(body)
}

fn send_response(id json2.Any, result json2.Any) {
	body := json2.encode(json2.Any(map[string]json2.Any{
		'jsonrpc': '2.0'
		'id':      id
		'result':  result
	}), escape_unicode: true, time_as_unix: true)
	if body.len > max_lsp_message_body {
		send_raw_error(json2.encode(id), -32603, 'response is too large')
		return
	}
	send_body(body)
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

struct LspInput {
mut:
	buf   []u8
	start int
}

fn (mut r LspInput) available() int {
	return r.buf.len - r.start
}

fn (mut r LspInput) compact() {
	if r.start == 0 {
		return
	}
	if r.start == r.buf.len {
		r.buf.clear()
		r.start = 0
	} else if r.start > 65536 {
		r.buf = r.buf[r.start..].clone()
		r.start = 0
	}
}

fn (mut r LspInput) fill() ! {
	chunk := read_stdin_some(8192)!
	if chunk.len == 0 {
		return error('eof')
	}
	r.buf << chunk.bytes()
}

fn (mut r LspInput) read_exact(n int) !string {
	for r.available() < n {
		r.fill()!
	}
	out := r.buf[r.start..r.start + n].bytestr()
	r.start += n
	r.compact()
	return out
}

// discard_exact drains an oversized message without allocating its body.
fn (mut r LspInput) discard_exact(n int) ! {
	mut left := n
	for left > 0 {
		if r.available() == 0 {
			r.fill()!
		}
		take := if left < r.available() { left } else { r.available() }
		r.start += take
		left -= take
		r.compact()
	}
}

fn find_header_end(buf []u8, start int) ?int {
	mut i := start
	for i + 3 < buf.len {
		if buf[i] == `\r` && buf[i + 1] == `\n` && buf[i + 2] == `\r` && buf[i + 3] == `\n` {
			return i
		}
		i++
	}
	return none
}

fn (mut r LspInput) read_header() ?string {
	for {
		if idx := find_header_end(r.buf, r.start) {
			header := r.buf[r.start..idx + 4].bytestr()
			r.start = idx + 4
			r.compact()
			return header
		}
		if r.available() > 8192 {
			return none
		}
		r.fill() or { return none }
	}
}

fn read_message(mut input LspInput) ?string {
	header := input.read_header() or { return none }
	mut length := -1
	for line in header.split_into_lines() {
		if line.to_lower().starts_with('content-length:') {
			length = line[15..].trim_space().int()
		}
	}
	if length < 0 {
		return none
	}
	if length > max_lsp_message_body {
		// Drain the body and return a valid no-op message. Exiting here would
		// silently kill the server on one oversized request.
		input.discard_exact(length) or { return none }
		return '{}'
	}
	return input.read_exact(length) or { none }
}

struct LspTask {
	kind               LspTaskKind
	id_json            string
	uri                string
	version            int
	line               int
	character          int
	debounce           bool
	text               string
	roots              []string
	closed             bool
	paths              []string
	snippets           bool
	unknown_properties UnknownPropertySeverity
mut:
	docs            map[string]string
	lint_settings   LintSettings
	project_root    string
	project_aliases map[string]string
	// item is the raw CompletionItem JSON for completionItem/resolve.
	item string
}

struct LspResult {
	kind    LspTaskKind
	id_json string
	uri     string
	version int
	payload string
}

enum HeavyTaskKind {
	references
	workspace_symbol
	code_action
	prepare_rename
	rename
	format
	document_color
	document_highlight
}

// ServerConfig is the subset of client capabilities that changes the shape of
// our responses. It is negotiated once in `initialize`.
struct ServerConfig {
mut:
	snippets               bool
	dynamic_file_watchers  bool
	unknown_properties     UnknownPropertySeverity = .warning
	lint_enabled           ?bool
	lint_rules             []string
	lint_rules_set         bool
	lint_ignore            []string
	lint_ignore_set        bool
	lint_severity          map[string]lint.LintSeverity
	lint_severity_set      bool
	lint_config            lint.LintConfig
	lint_config_dir        string
	lint_config_path       string
	lint_baseline_path     string
	project_configs        map[string]vcss.ProjectConfig
	reported_config_errors map[string]bool
	lint_settings_cache    map[string]LintSettings
}

struct HeavyTask {
	kind            HeavyTaskKind
	id_json         string
	path            string
	text            string
	docs            map[string]string
	roots           []string
	project_aliases map[string]string
	uri             string
	version         int
	line            int
	character       int
	include         bool
	query           string
	range           json2.Any
	context         json2.Any
	new_name        string
	indent          string
}

struct HeavyResult {
	id_json       string
	payload       string
	error_message string
	uri           string
	version       int
}

fn heavy_ok(task HeavyTask, payload string) HeavyResult {
	return HeavyResult{
		id_json: task.id_json
		uri:     task.uri
		version: task.version
		payload: payload
	}
}

fn heavy_error(task HeavyTask, message string) HeavyResult {
	return HeavyResult{
		id_json:       task.id_json
		uri:           task.uri
		version:       task.version
		error_message: message
	}
}

fn send_raw_notification(method string, params_json string) {
	body := '{"jsonrpc":"2.0","method":"${method}","params":${params_json}}'
	send_body(body)
}

fn notify_document_too_large(uri string) {
	send_raw_notification('window/showMessage', json2.encode(map[string]json2.Any{
		'type':    json2.Any(1)
		'message': json2.Any('vcss: document is too large (max ${vcss.max_source_bytes} bytes): ${uri}')
	}))
}

fn send_raw_response(id_json string, result_json string) {
	body := '{"jsonrpc":"2.0","id":${id_json},"result":${result_json}}'
	if body.len > max_lsp_message_body {
		send_raw_error(id_json, -32603, 'response is too large')
		return
	}
	send_body(body)
}

fn send_raw_error(id_json string, code int, message string) {
	body := '{"jsonrpc":"2.0","id":${id_json},"error":{"code":${code},"message":${json2.encode(message)}}}'
	send_body(body)
}

fn send_raw_cancelled(id_json string) {
	body := '{"jsonrpc":"2.0","id":${id_json},"error":{"code":-32800,"message":"Request cancelled"}}'
	send_body(body)
}

fn send_raw_content_modified(id_json string) {
	body := '{"jsonrpc":"2.0","id":${id_json},"error":{"code":-32801,"message":"Content modified"}}'
	send_body(body)
}

fn request_key(id json2.Any) string {
	return json2.encode(id)
}

fn result_is_stale(uri string, version int, versions map[string]int) bool {
	if uri == '' || version == 0 {
		return false
	}
	return (versions[uri] or { 0 }) != version
}

fn send_raw_request(id_json string, method string, params_json string) {
	body := '{"jsonrpc":"2.0","id":${id_json},"method":"${method}","params":${params_json}}'
	send_body(body)
}

// lsp_format_indent maps LSP formatting options to the formatter's indent
// unit. Clients that do not negotiate options keep the vcss tab default.
fn lsp_format_indent(options map[string]json2.Any) string {
	if any_bool(any_mget(options, 'insertSpaces')) {
		tab_size := any_int(any_mget(options, 'tabSize'))
		n := if tab_size >= 1 && tab_size <= 16 { tab_size } else { 2 }
		return ' '.repeat(n)
	}
	return '\t'
}

// file_watcher_registration_params is the client/registerCapability payload
// for dynamic workspace/didChangeWatchedFiles registration.
fn file_watcher_registration_params() string {
	return '{"registrations":[{"id":"vcss-file-watch","method":"workspace/didChangeWatchedFiles","registerOptions":{"watchers":[{"globPattern":"**/*.vcss"},{"globPattern":"**/*.css"},{"globPattern":"**/.vcss.json5"},{"globPattern":"**/vcss-lint-baseline.json"}]}}]}'
}

fn diagnostics_json(uri string, version int, diagnostics []json2.Any) string {
	mut params := map[string]json2.Any{}
	params['uri'] = uri
	params['version'] = version
	params['diagnostics'] = json2.Any(diagnostics)
	return json2.encode(params)
}

fn diagnostic_item_model(doc Document, d vcss.Diagnostic, span vcss.Span, message string, fs ?vcss.SourceProvider) json2.Any {
	severity := match d.severity {
		.error { 1 }
		.warning { 2 }
		.info { 3 }
		.hint { 4 }
	}
	mut item := map[string]json2.Any{
		'range':    diagnostic_range_lines(doc.lines, span)
		'severity': severity
		'source':   d.source
		'code':     d.code
		'message':  message
	}
	if d.related.len > 0 {
		mut related := []json2.Any{}
		for frame in d.related {
			line := frame.range.start.line
			col := frame.range.start.column
			related << json2.Any(map[string]json2.Any{
				'location': map[string]json2.Any{
					'uri':   path_to_uri(frame.path)
					'range': lsp_range_for_source(frame.path, line, col, 1, fs)
				}
				'message':  frame.message
			})
		}
		item['relatedInformation'] = json2.Any(related)
	}
	return json2.Any(item)
}

fn diagnostic_item(doc Document, span vcss.Span, severity int, category vcss.ErrCategory, message string, includes []vcss.IncludeFrame, fs ?vcss.SourceProvider) json2.Any {
	mut related := []vcss.DiagnosticRelated{cap: includes.len}
	for frame in includes {
		pos := vcss.DiagnosticPosition{
			line:   frame.line
			column: frame.col
		}
		related << vcss.DiagnosticRelated{
			path:    frame.path
			range:   vcss.DiagnosticRange{
				start: pos
				end:   pos
			}
			message: 'included from'
		}
	}
	d := vcss.Diagnostic{
		severity: if severity == 1 { .error } else { .warning }
		code:     category.diagnostic_code()
		source:   'vcss'
		category: category.str()
		range:    vcss.DiagnosticRange{
			start: vcss.DiagnosticPosition{
				line:   span.line
				column: span.col
			}
			end:   vcss.DiagnosticPosition{
				line:   span.line
				column: span.col
			}
		}
		message:  message
		related:  related
	}
	return diagnostic_item_model(doc, d, span, message, fs)
}

fn diagnostics_payload(doc Document, uri string, version int, mut comp vcss.Compiler, unknown_properties UnknownPropertySeverity, lint_settings LintSettings) string {
	mut out := []json2.Any{}
	// The language server targets `.vcss` documents only. Raw `.css` modules
	// remain data for `@use`, never a tooling target.
	if os.file_ext(doc.parsed.filename).to_lower() != '.vcss' {
		return diagnostics_json(uri, version, out)
	}
	check := comp.check_parsed(doc.parsed)
	doc_path := doc.parsed.filename
	for e in check.errors {
		if e.path == doc_path || e.path == '' {
			d := vcss.diagnostic_from_compile_error(e)
			out << diagnostic_item_model(doc, d, e.span, d.message, comp.fs)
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
		d := vcss.diagnostic_from_compile_error(e)
		out << diagnostic_item_model(doc, d, span, '${e.path}: ${d.message}', comp.fs)
	}
	for w in check.warnings {
		if w.path == doc_path || w.path == '' {
			d := vcss.diagnostic_from_compile_warning(w, false)
			out << diagnostic_item_model(doc, d, w.span, d.message, comp.fs)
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
			d := vcss.diagnostic_from_compile_warning(w, false)
			out << diagnostic_item_model(doc, d, span, '${w.path}: ${d.message}', comp.fs)
		}
	}
	if !lint_owns_unknown_property(lint_settings, doc.parsed.filename) {
		out << unknown_property_diagnostics(doc, unknown_properties)
	}
	out << lint_lsp_diagnostics(doc, lint_settings)
	return diagnostics_json(uri, version, out)
}

fn process_task(task LspTask, mut comp vcss.Compiler, mut overlay vcss.Overlay, mut export_cache map[string]LspExportEntry, mut doc_cache DocumentCache, results chan LspResult) {
	process_task_cached(task, mut comp, mut overlay, mut export_cache, mut doc_cache,
		unsafe { nil }, results)
}

fn process_task_cached(task LspTask, mut comp vcss.Compiler, mut overlay vcss.Overlay, mut export_cache map[string]LspExportEntry, mut doc_cache DocumentCache, cache &vcss.WorkspaceCache, results chan LspResult) {
	if task.kind == .invalidate {
		for path in task.paths {
			comp.invalidate(path)
		}
		export_cache.clear()
		return
	}
	if task.kind == .completion_resolve {
		results <- LspResult{
			kind:    .completion_resolve
			id_json: task.id_json
			payload: completion_resolve_payload(task.item, mut comp)
		}
		return
	}
	if task.closed {
		doc_cache.remove(task.uri)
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
	comp.options.root = if task.project_root != '' {
		task.project_root
	} else {
		vcss.root_for_path(task.roots, uri_path(task.uri))
	}
	comp.options.aliases = task.project_aliases
	workspace_overlay := overlay_from_docs(task.docs)
	// Every document is synced by its own didOpen/didChange task. Only seed
	// paths that are not in the overlay yet, so a keystroke does not re-hash
	// every open document.
	for path, text in workspace_overlay {
		if !overlay.contains(path) {
			overlay.set(path, text)
		}
	}
	overlay.set(uri_path(task.uri), task.text)
	doc := doc_cache.document(task.uri, task.text, task.version)
	match task.kind {
		.diagnostics {
			mut lint_settings := task.lint_settings
			if task.roots.len > 0 && lint_needs_custom_property_workspace(lint_settings) {
				workspace := vcss.collect_css_custom_property_workspace(
					roots:   task.roots
					overlay: workspace_overlay
					cache:   cache
				)
				lint_settings.known_custom_properties = workspace.declarations
				lint_settings.used_custom_properties = workspace.references
				lint_settings.workspace_truncated = workspace.truncated
			}
			payload := diagnostics_payload(doc, task.uri, task.version, mut comp,
				task.unknown_properties, lint_settings)
			results <- LspResult{
				kind:    .diagnostics
				uri:     task.uri
				version: task.version
				payload: payload
			}
		}
		.completion {
			character := utf16_to_rune_col_at_lines(doc.lines, task.line, task.character)
			payload := completion_payload_cached(doc, task.uri, task.line, character, mut comp,
				mut export_cache, task.roots, task.snippets, cache, workspace_overlay)
			results <- LspResult{
				kind:    .completion
				id_json: task.id_json
				uri:     task.uri
				version: task.version
				payload: payload
			}
		}
		.signature_help {
			character := utf16_to_rune_col_at_lines(doc.lines, task.line, task.character)
			payload := signature_help_payload(doc, task.uri, task.line, character, mut comp)
			results <- LspResult{
				kind:    .signature_help
				id_json: task.id_json
				uri:     task.uri
				version: task.version
				payload: payload
			}
		}
		.hover {
			character := utf16_to_rune_col_at_lines(doc.lines, task.line, task.character)
			hover := hover_text(doc, task.uri, task.line, character, mut comp)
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
				uri:     task.uri
				version: task.version
				payload: payload
			}
		}
		.definition {
			character := utf16_to_rune_col_at_lines(doc.lines, task.line, task.character)
			payload := if loc := definition_result(doc, task.uri, task.line, character, mut comp) {
				json2.encode(loc)
			} else {
				'null'
			}
			results <- LspResult{
				kind:    .definition
				id_json: task.id_json
				uri:     task.uri
				version: task.version
				payload: payload
			}
		}
		.document_symbol {
			results <- LspResult{
				kind:    .document_symbol
				id_json: task.id_json
				uri:     task.uri
				version: task.version
				payload: json2.encode(json2.Any(document_symbols_payload(doc.parsed.index, task.text)))
			}
		}
		.folding_range {
			results <- LspResult{
				kind:    .folding_range
				id_json: task.id_json
				uri:     task.uri
				version: task.version
				payload: json2.encode(json2.Any(folding_ranges_payload(doc)))
			}
		}
		.document_link {
			results <- LspResult{
				kind:    .document_link
				id_json: task.id_json
				uri:     task.uri
				version: task.version
				payload: json2.encode(json2.Any(document_links_payload(doc, task.uri)))
			}
		}
	}
}

fn lsp_worker(tasks chan LspTask, results chan LspResult) {
	// The signature cache wraps the disk, so it sits below the overlay:
	// unsaved buffers must never be memoised as if they were disk content.
	mut overlay := vcss.new_overlay(vcss.cached_provider(vcss.new_disk_provider()))
	mut comp := vcss.new_compiler(vcss.CompileOptions{
		fs: vcss.SourceProvider(overlay)
	})
	mut export_cache := map[string]LspExportEntry{}
	mut workspace_cache := vcss.new_workspace_cache()
	mut doc_cache := new_document_cache()
	for {
		task := <-tasks
		if task.kind == .diagnostics {
			// Coalesce bursts per URI: keep the newest diagnostics task for each
			// document, so editing one file cannot drop diagnostics for another.
			// Closed tasks participate too, so the latest state wins.
			mut pending := map[string]LspTask{}
			pending[task.uri] = task
			if task.debounce {
				time.sleep(10 * time.millisecond)
			}
			mut drained := 0
			for drained < 4096 {
				mut next := LspTask{}
				if tasks.try_pop(mut next) != .success {
					break
				}
				drained++
				if next.kind == .diagnostics {
					pending[next.uri] = next
				} else {
					process_task_cached(next, mut comp, mut overlay, mut export_cache, mut doc_cache,
						workspace_cache, results)
				}
			}
			for _, diag_task in pending {
				process_task_cached(diag_task, mut comp, mut overlay, mut export_cache, mut doc_cache,
					workspace_cache, results)
			}
		} else {
			process_task_cached(task, mut comp, mut overlay, mut export_cache, mut doc_cache,
				workspace_cache, results)
		}
	}
}

fn lsp_reader(input chan string) {
	mut reader := LspInput{}
	for {
		body := read_message(mut reader) or {
			input <- ''
			return
		}
		input <- body
	}
}

// LspServer owns the mutable state of one language-server session.
struct LspServer {
mut:
	docs           map[string]string
	versions       map[string]int
	roots          []string
	cancelled      map[string]bool
	config         ServerConfig
	tasks          chan LspTask
	heavy          chan HeavyTask
	sig_cache      &vcss.SigCache
	path_cache     &vcss.PathCache
	server_version string
}

// handle_lsp_message adapts the session state to the old call shape used by
// tests and the main loop.
fn handle_lsp_message(msg RpcIn, mut docs map[string]string, mut versions map[string]int, mut roots []string, mut cancelled map[string]bool, mut config ServerConfig, tasks chan LspTask, heavy chan HeavyTask, sig_cache &vcss.SigCache, path_cache &vcss.PathCache, server_version string) bool {
	mut server := LspServer{
		docs:           docs
		versions:       versions
		roots:          roots
		cancelled:      cancelled
		config:         config
		tasks:          tasks
		heavy:          heavy
		sig_cache:      sig_cache
		path_cache:     path_cache
		server_version: server_version
	}
	result := server.handle(msg)
	docs = server.docs
	versions = server.versions
	roots = server.roots
	cancelled = server.cancelled
	config = server.config
	return result
}

fn (mut s LspServer) handle(msg RpcIn) bool {
	method := msg.method or { '' }
	match method {
		'initialize' {
			s.initialize(msg)
		}
		'$/cancelRequest' {
			params := msg.params or { return false }
			key := request_key(any_get(params, 'id'))
			if key != 'null' {
				if key !in s.cancelled && s.cancelled.len >= 512 {
					// Keep the newest cancellations instead of dropping every
					// pending request when the client floods this map.
					for old, _ in s.cancelled {
						s.cancelled.delete(old)
						break
					}
				}
				s.cancelled[key] = true
			}
		}
		'shutdown' {
			if id := msg.id {
				send_response(id, json2.Any(json2.Null{}))
			}
		}
		'exit' {
			return true
		}
		'initialized' {
			if !s.config.dynamic_file_watchers {
				return false
			}
			send_raw_request('"vcss-file-watch"', 'client/registerCapability',
				file_watcher_registration_params())
		}
		'workspace/didChangeWorkspaceFolders', 'workspace/didChangeConfiguration',
		'workspace/didChangeWatchedFiles' {
			s.workspace_notification(msg, method)
		}
		'textDocument/didOpen', 'textDocument/didChange', 'textDocument/didSave',
		'textDocument/didClose' {
			s.document_sync(msg, method)
		}
		else {
			s.handle_request(msg, method)
		}
	}
	return false
}

fn (mut s LspServer) initialize(msg RpcIn) {
	if id := msg.id {
		params := msg.params or { json2.Any(json2.Null{}) }
		completion_caps := any_map(any_get(any_get(any_get(params, 'capabilities'), 'textDocument'),
			'completion'))
		item_caps := any_map(any_mget(completion_caps, 'completionItem'))
		s.config.snippets = any_bool(any_mget(item_caps, 'snippetSupport'))
		watchers := any_map(any_get(any_get(any_get(params, 'capabilities'), 'workspace'),
			'didChangeWatchedFiles'))
		s.config.dynamic_file_watchers = any_bool(any_mget(watchers, 'dynamicRegistration'))
		apply_lsp_settings(mut s.config, any_mget(any_map(params), 'initializationOptions'))
		root_uri := any_str(any_mget(any_map(params), 'rootUri'))
		if root_uri != '' {
			s.roots << uri_path(root_uri)
		}
		folders := any_get(params, 'workspaceFolders')
		if folders is []json2.Any {
			for folder in folders {
				uri := any_str(any_mget(any_map(folder), 'uri'))
				if uri != '' {
					s.roots << uri_path(uri)
				}
			}
		}
		config_errors := apply_project_config(mut s.config, s.roots)
		send_response(id, map[string]json2.Any{
			'capabilities': map[string]json2.Any{
				// Positions are converted to and from UTF-16 code units.
				'positionEncoding':           'utf-16'
				'textDocumentSync':           map[string]json2.Any{
					'openClose': true
					// 2 = incremental: the client sends ranges instead of the
					// whole buffer on every keystroke.
					'change':    2
					'save':      true
				}
				'hoverProvider':              true
				'colorProvider':              true
				'definitionProvider':         true
				'documentFormattingProvider': true
				'documentSymbolProvider':     true
				'foldingRangeProvider':       true
				'documentLinkProvider':       map[string]json2.Any{
					'resolveProvider': false
				}
				'renameProvider':             map[string]json2.Any{
					'prepareProvider': true
				}
				'referencesProvider':         true
				'documentHighlightProvider':  true
				'workspaceSymbolProvider':    true
				'codeActionProvider':         map[string]json2.Any{
					'codeActionKinds': ['quickfix']
				}
				'completionProvider':         map[string]json2.Any{
					'triggerCharacters': lsp_completion_triggers()
					'resolveProvider':   true
				}
				'signatureHelpProvider':      map[string]json2.Any{
					'triggerCharacters': ['(', ',']
				}
			}
			'serverInfo':   map[string]json2.Any{
				'name':    'vcss'
				'version': s.server_version
			}
		})
		report_config_errors(config_errors)
	}
}

fn (mut s LspServer) workspace_notification(msg RpcIn, method string) {
	match method {
		'workspace/didChangeWorkspaceFolders' {
			params := msg.params or { return }
			event := any_map(any_get(params, 'event'))
			added := any_get(event, 'added')
			if added is []json2.Any {
				for folder in added {
					uri := any_str(any_mget(any_map(folder), 'uri'))
					if uri != '' {
						path := uri_path(uri)
						if path !in s.roots {
							s.roots << path
						}
					}
				}
			}
			removed := any_get(event, 'removed')
			if removed is []json2.Any {
				for folder in removed {
					uri := any_str(any_mget(any_map(folder), 'uri'))
					if uri != '' {
						path := uri_path(uri)
						s.roots = s.roots.filter(it != path)
					}
				}
			}
			mut config_errors := apply_project_config(mut s.config, s.roots)
			report_config_errors(config_errors)
			for uri, text in s.docs {
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:               .diagnostics
					unknown_properties: s.config.unknown_properties
					lint_settings:      s.config.cached_lint_settings(s.roots)
					uri:                uri
					version:            version
					text:               text
					roots:              s.roots
				}, s.docs)
			}
		}
		'workspace/didChangeConfiguration' {
			params := msg.params or { return }
			apply_lsp_settings(mut s.config, any_mget(any_map(params), 'settings'))
			for uri, text in s.docs {
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:               .diagnostics
					unknown_properties: s.config.unknown_properties
					lint_settings:      s.config.cached_lint_settings(s.roots)
					uri:                uri
					version:            version
					text:               text
					roots:              s.roots
				}, s.docs)
			}
		}
		'workspace/didChangeWatchedFiles' {
			params := msg.params or { return }
			mut changed := []string{}
			changes := any_get(params, 'changes')
			if changes is []json2.Any {
				for change in changes {
					uri := any_str(any_mget(any_map(change), 'uri'))
					if uri != '' {
						changed << uri_path(uri)
					}
				}
			}
			if changed.len > 0 {
				// Workspace caches validate entries against this signature cache.
				// Clearing it forces a re-read and reparse on the next request.
				s.sig_cache.clear()
				s.path_cache.clear()
				mut config_changed := false
				for path in changed {
					name := os.file_name(path)
					if name == '.vcss.json5' || name == 'vcss-lint-baseline.json' {
						config_changed = true
					}
				}
				if config_changed {
					report_config_errors(apply_project_config(mut s.config, s.roots))
				}
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:  .invalidate
					paths: changed
				}, s.docs)
			}
			for uri, text in s.docs {
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:               .diagnostics
					unknown_properties: s.config.unknown_properties
					lint_settings:      s.config.cached_lint_settings(s.roots)
					uri:                uri
					version:            version
					text:               text
					roots:              s.roots
				}, s.docs)
			}
		}
	}
}

fn (mut s LspServer) document_sync(msg RpcIn, method string) {
	match method {
		'textDocument/didOpen' {
			params := msg.params or { return }
			td := any_map(any_get(params, 'textDocument'))
			uri := any_str(any_mget(td, 'uri'))
			text := any_str(any_mget(td, 'text'))
			if text.len > vcss.max_source_bytes {
				notify_document_too_large(uri)
				return
			}
			s.docs[uri] = text
			version := any_int(any_mget(td, 'version'))
			s.versions[uri] = version
			enqueue_lsp(s.tasks, mut s.config, LspTask{
				kind:               .diagnostics
				unknown_properties: s.config.unknown_properties
				lint_settings:      s.config.cached_lint_settings(s.roots)
				uri:                uri
				version:            version
				text:               text
				roots:              s.roots
			}, s.docs)
		}
		'textDocument/didChange' {
			params := msg.params or { return }
			td := any_map(any_get(params, 'textDocument'))
			uri := any_str(any_mget(td, 'uri'))
			changes := any_get(params, 'contentChanges')
			if changes is []json2.Any && changes.len > 0 {
				new_text := apply_lsp_changes(s.docs[uri] or { '' }, changes)
				if new_text.len > vcss.max_source_bytes {
					notify_document_too_large(uri)
					return
				}
				s.docs[uri] = new_text
			}
			mut version := any_int(any_mget(td, 'version'))
			if version == 0 {
				version = (s.versions[uri] or { 0 }) + 1
			}
			s.versions[uri] = version
			text := s.docs[uri] or { '' }
			enqueue_lsp(s.tasks, mut s.config, LspTask{
				kind:               .diagnostics
				unknown_properties: s.config.unknown_properties
				lint_settings:      s.config.cached_lint_settings(s.roots)
				uri:                uri
				version:            version
				debounce:           true
				text:               text
				roots:              s.roots
			}, s.docs)
		}
		'textDocument/didSave' {
			params := msg.params or { return }
			params_map := any_map(params)
			td := any_map(any_get(params, 'textDocument'))
			uri := any_str(any_mget(td, 'uri'))
			if 'text' in params_map {
				saved := any_str(any_mget(params_map, 'text'))
				if saved.len > vcss.max_source_bytes {
					notify_document_too_large(uri)
					return
				}
				s.docs[uri] = saved
			}
			version := s.versions[uri] or { 0 }
			enqueue_lsp(s.tasks, mut s.config, LspTask{
				kind:               .diagnostics
				unknown_properties: s.config.unknown_properties
				lint_settings:      s.config.cached_lint_settings(s.roots)
				uri:                uri
				version:            version
				text:               s.docs[uri] or { '' }
				roots:              s.roots
			}, s.docs)
		}
		'textDocument/didClose' {
			params := msg.params or { return }
			td := any_map(any_get(params, 'textDocument'))
			uri := any_str(any_mget(td, 'uri'))
			s.docs.delete(uri)
			s.versions.delete(uri)
			enqueue_lsp(s.tasks, mut s.config, LspTask{
				kind:               .diagnostics
				unknown_properties: s.config.unknown_properties
				lint_settings:      s.config.cached_lint_settings(s.roots)
				uri:                uri
				closed:             true
			}, s.docs)
		}
	}
}

fn (mut s LspServer) handle_request(msg RpcIn, method string) {
	match method {
		'textDocument/documentColor' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				enqueue_heavy(s.heavy, HeavyTask{
					kind:    .document_color
					id_json: json2.encode(id)
					path:    uri_path(uri)
					text:    s.docs[uri] or { '' }
					uri:     uri
					version: s.versions[uri] or { 0 }
				})
			}
		}
		'textDocument/colorPresentation' {
			if id := msg.id {
				params := msg.params or { return }
				send_response(id, json2.Any(color_presentations_payload(params)))
			}
		}
		'textDocument/hover' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:      .hover
					id_json:   json2.encode(id)
					uri:       uri
					version:   version
					line:      any_int(any_mget(pos, 'line'))
					character: any_int(any_mget(pos, 'character'))
					text:      s.docs[uri] or { '' }
					roots:     s.roots
				}, s.docs)
			}
		}
		'textDocument/definition' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:      .definition
					id_json:   json2.encode(id)
					uri:       uri
					version:   version
					line:      any_int(any_mget(pos, 'line'))
					character: any_int(any_mget(pos, 'character'))
					text:      s.docs[uri] or { '' }
					roots:     s.roots
				}, s.docs)
			}
		}
		'textDocument/completion' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:      .completion
					id_json:   json2.encode(id)
					uri:       uri
					version:   version
					line:      any_int(any_mget(pos, 'line'))
					character: any_int(any_mget(pos, 'character'))
					text:      s.docs[uri] or { '' }
					roots:     s.roots
					snippets:  s.config.snippets
				}, s.docs)
			}
		}
		'textDocument/signatureHelp' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:      .signature_help
					id_json:   json2.encode(id)
					uri:       uri
					version:   version
					line:      any_int(any_mget(pos, 'line'))
					character: any_int(any_mget(pos, 'character'))
					text:      s.docs[uri] or { '' }
					roots:     s.roots
				}, s.docs)
			}
		}
		'textDocument/formatting' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				options := any_map(any_get(params, 'options'))
				enqueue_heavy(s.heavy, HeavyTask{
					kind:    .format
					id_json: json2.encode(id)
					path:    uri_path(uri)
					text:    s.docs[uri] or { '' }
					uri:     uri
					version: s.versions[uri] or { 0 }
					indent:  lsp_format_indent(options)
				})
			}
		}
		'textDocument/documentSymbol' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:    .document_symbol
					id_json: json2.encode(id)
					uri:     uri
					version: version
					text:    s.docs[uri] or { '' }
					roots:   s.roots
				}, s.docs)
			}
		}
		'completionItem/resolve' {
			if id := msg.id {
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:    .completion_resolve
					id_json: json2.encode(id)
					item:    json2.encode(msg.params or { json2.Any(json2.Null{}) })
				}, s.docs)
			}
		}
		'textDocument/foldingRange' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:    .folding_range
					id_json: json2.encode(id)
					uri:     uri
					version: version
					text:    s.docs[uri] or { '' }
					roots:   s.roots
				}, s.docs)
			}
		}
		'textDocument/documentLink' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				version := s.versions[uri] or { 0 }
				enqueue_lsp(s.tasks, mut s.config, LspTask{
					kind:    .document_link
					id_json: json2.encode(id)
					uri:     uri
					version: version
					text:    s.docs[uri] or { '' }
					roots:   s.roots
				}, s.docs)
			}
		}
		'textDocument/references' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				text := s.docs[uri] or { '' }
				pos := any_map(any_get(params, 'position'))
				context := any_map(any_get(params, 'context'))
				enqueue_heavy(s.heavy, HeavyTask{
					kind:            .references
					id_json:         json2.encode(id)
					path:            uri_path(uri)
					text:            text
					docs:            s.docs.clone()
					roots:           s.roots.clone()
					project_aliases: project_aliases_for(s.config, s.roots, uri_path(uri))
					uri:             uri
					version:         s.versions[uri] or { 0 }
					line:            any_int(any_mget(pos, 'line'))
					character:       any_int(any_mget(pos, 'character'))
					include:         any_bool(any_mget(context, 'includeDeclaration'))
				})
			}
		}
		'textDocument/documentHighlight' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				enqueue_heavy(s.heavy, HeavyTask{
					kind:      .document_highlight
					id_json:   json2.encode(id)
					path:      uri_path(uri)
					text:      s.docs[uri] or { '' }
					uri:       uri
					version:   s.versions[uri] or { 0 }
					line:      any_int(any_mget(pos, 'line'))
					character: any_int(any_mget(pos, 'character'))
				})
			}
		}
		'workspace/symbol' {
			if id := msg.id {
				params := msg.params or { return }
				enqueue_heavy(s.heavy, HeavyTask{
					kind:            .workspace_symbol
					id_json:         json2.encode(id)
					query:           any_str(any_mget(any_map(params), 'query'))
					docs:            s.docs.clone()
					roots:           s.roots.clone()
					project_aliases: project_aliases_for(s.config, s.roots, '')
				})
			}
		}
		'textDocument/codeAction' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				enqueue_heavy(s.heavy, HeavyTask{
					kind:            .code_action
					id_json:         json2.encode(id)
					path:            uri_path(uri)
					text:            s.docs[uri] or { '' }
					uri:             uri
					version:         s.versions[uri] or { 0 }
					range:           any_get(params, 'range')
					context:         any_get(params, 'context')
					roots:           s.roots.clone()
					docs:            s.docs.clone()
					project_aliases: project_aliases_for(s.config, s.roots, uri_path(uri))
				})
			}
		}
		'textDocument/prepareRename' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				enqueue_heavy(s.heavy, HeavyTask{
					kind:            .prepare_rename
					id_json:         json2.encode(id)
					path:            uri_path(uri)
					text:            s.docs[uri] or { '' }
					docs:            s.docs.clone()
					roots:           s.roots.clone()
					project_aliases: project_aliases_for(s.config, s.roots, uri_path(uri))
					uri:             uri
					version:         s.versions[uri] or { 0 }
					line:            any_int(any_mget(pos, 'line'))
					character:       any_int(any_mget(pos, 'character'))
				})
			}
		}
		'textDocument/rename' {
			if id := msg.id {
				params := msg.params or { return }
				td := any_map(any_get(params, 'textDocument'))
				pos := any_map(any_get(params, 'position'))
				uri := any_str(any_mget(td, 'uri'))
				enqueue_heavy(s.heavy, HeavyTask{
					kind:            .rename
					id_json:         json2.encode(id)
					path:            uri_path(uri)
					text:            s.docs[uri] or { '' }
					docs:            s.docs.clone()
					roots:           s.roots.clone()
					project_aliases: project_aliases_for(s.config, s.roots, uri_path(uri))
					uri:             uri
					version:         s.versions[uri] or { 0 }
					line:            any_int(any_mget(pos, 'line'))
					character:       any_int(any_mget(pos, 'character'))
					new_name:        any_str(any_get(params, 'newName'))
				})
			}
		}
		else {
			if id := msg.id {
				// A response to a server request has an id but no method.
				if unknown_method := msg.method {
					send_error(id, -32601, 'method not found: ${unknown_method}')
				}
			}
		}
	}
}

fn document_highlight_payload(path string, text string, line int, character int) []json2.Any {
	doc := new_document(path_to_uri(path), text, 0, text.hash())
	rune_col := utf16_to_rune_col_at_lines(doc.lines, line, character) + 1
	spans := if _ := vcss.css_custom_property_name_at(path, text, line + 1, rune_col) {
		vcss.document_css_custom_property_highlights(doc.parsed.index, line + 1,
			rune_col) or { []vcss.Span{} }
	} else {
		vcss.document_highlights_from_index(path, text, doc.parsed.index, line + 1,
			rune_col) or { []vcss.Span{} }
	}
	mut out := []json2.Any{cap: spans.len}
	for span in spans {
		out << json2.Any(map[string]json2.Any{
			'range': diagnostic_range_lines(doc.lines, span)
			'kind':  1
		})
	}
	return out
}

fn heavy_worker(tasks chan HeavyTask, results chan HeavyResult, sig_cache &vcss.SigCache, path_cache &vcss.PathCache) {
	mut cache := vcss.new_workspace_cache()
	for {
		task := <-tasks
		match task.kind {
			.references {
				mut location_cache := map[string][][]rune{}
				lines := source_lines(task.text)
				rune_col := utf16_to_rune_col_at(lines, task.line, task.character) + 1
				mut err_msg := ''
				refs := if _ := vcss.css_custom_property_name_at(task.path, task.text,
					task.line + 1, rune_col) {
					vcss.find_css_custom_property_references(task.path, task.text, task.line + 1,
						rune_col,
						roots:               task.roots
						overlay:             overlay_from_docs(task.docs)
						aliases:             task.project_aliases
						include_declaration: task.include
						cache:               &cache
						sig_cache:           sig_cache
						path_cache:          path_cache
					) or {
						err_msg = err.msg()
						[]vcss.ReferenceLocation{}
					}
				} else {
					vcss.find_references(task.path, task.text, task.line + 1, rune_col,
						roots:               task.roots
						overlay:             overlay_from_docs(task.docs)
						aliases:             task.project_aliases
						include_declaration: task.include
						cache:               &cache
						sig_cache:           sig_cache
						path_cache:          path_cache
					) or {
						err_msg = err.msg()
						[]vcss.ReferenceLocation{}
					}
				}
				if err_msg != '' {
					results <- heavy_error(task, err_msg)
					continue
				}
				mut out := []json2.Any{cap: refs.len}
				for r in refs {
					out << location_json(r.path, r.span, task.docs, mut location_cache)
				}
				results <- heavy_ok(task, json2.encode(json2.Any(out)))
			}
			.workspace_symbol {
				mut location_cache := map[string][][]rune{}
				mut err_msg := ''
				symbols := vcss.workspace_symbols(task.query,
					roots:      task.roots
					overlay:    overlay_from_docs(task.docs)
					aliases:    task.project_aliases
					cache:      &cache
					sig_cache:  sig_cache
					path_cache: path_cache
				) or {
					err_msg = err.msg()
					[]vcss.WorkspaceSymbol{}
				}
				if err_msg != '' {
					results <- heavy_error(task, err_msg)
					continue
				}
				mut out := []json2.Any{cap: symbols.len}
				for symbol in symbols {
					out << json2.Any(map[string]json2.Any{
						'name':     symbol.name
						'kind':     workspace_symbol_kind(symbol.kind)
						'location': location_json(symbol.path, symbol.span, task.docs, mut location_cache)
					})
				}
				results <- heavy_ok(task, json2.encode(json2.Any(out)))
			}
			.code_action {
				index := vcss.source_index(task.text, task.path)
				actions := code_actions_payload(task.path, task.text, task.range, index,
					task.context, task.roots, task.docs)
				results <- heavy_ok(task, json2.encode(json2.Any(actions)))
			}
			.format {
				indent := if task.indent != '' { task.indent } else { '\t' }
				if formatted := vcss.format_source(task.text, task.path, indent) {
					payload := json2.encode(json2.Any([
						json2.Any(map[string]json2.Any{
							'range':   whole_document(task.text)
							'newText': formatted
						}),
					]))
					results <- heavy_ok(task, payload)
				} else {
					results <- heavy_error(task, err.msg())
				}
			}
			.document_color {
				doc := new_document(task.uri, task.text, task.version, task.text.hash())
				results <- heavy_ok(task, json2.encode(json2.Any(document_color_payload(doc))))
			}
			.document_highlight {
				payload := document_highlight_payload(task.path, task.text, task.line,
					task.character)
				results <- heavy_ok(task, json2.encode(json2.Any(payload)))
			}
			.prepare_rename {
				payload := lsp_prepare_rename(task.path, task.text, task.line, task.character,
					task.roots, task.docs, task.project_aliases, cache, sig_cache, path_cache)
				results <- heavy_ok(task, if p := payload { json2.encode(p) } else { 'null' })
			}
			.rename {
				if payload := lsp_rename(task.path, task.text, task.line, task.character,
					task.new_name, task.roots, task.docs, task.project_aliases, cache, sig_cache,
					path_cache) {
					results <- heavy_ok(task, json2.encode(payload))
				} else {
					results <- heavy_error(task, err.msg())
				}
			}
		}
	}
}

// run serves LSP over stdin/stdout until shutdown or EOF.
pub fn run(version string) {
	init_stdin_binary()
	mut docs := map[string]string{}
	mut versions := map[string]int{}
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	input := chan string{cap: 64}
	tasks := chan LspTask{cap: 128}
	results := chan LspResult{cap: 64}
	heavy := chan HeavyTask{cap: 64}
	heavy_results := chan HeavyResult{cap: 64}
	sig_cache := vcss.new_sig_cache()
	path_cache := vcss.new_path_cache()
	spawn lsp_reader(input)
	spawn lsp_worker(tasks, results)
	// Two heavy workers keep rename/references/code actions from serializing on
	// one goroutine. Each owns its workspace index cache; they share only the
	// thread-safe signature cache so a watched-file change can clear it once.
	spawn heavy_worker(heavy, heavy_results, sig_cache, path_cache)
	spawn heavy_worker(heavy, heavy_results, sig_cache, path_cache)
	mut running := true
	mut config := ServerConfig{
		unknown_properties: .warning
	}
	for running {
		select {
			body := <-input {
				if body == '' {
					running = false
				} else if msg := json2.decode[RpcIn](body) {
					if handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled,
						mut config, tasks, heavy, sig_cache, path_cache, version)
					{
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
					.completion, .hover, .definition, .signature_help, .document_symbol,
					.folding_range, .document_link, .completion_resolve {
						if cancelled[res.id_json] {
							cancelled.delete(res.id_json)
							send_raw_cancelled(res.id_json)
						} else if result_is_stale(res.uri, res.version, versions) {
							send_raw_content_modified(res.id_json)
						} else {
							send_raw_response(res.id_json, res.payload)
						}
					}
				}
			}
			heavy_res := <-heavy_results {
				if cancelled[heavy_res.id_json] {
					cancelled.delete(heavy_res.id_json)
					send_raw_cancelled(heavy_res.id_json)
				} else if result_is_stale(heavy_res.uri, heavy_res.version, versions) {
					send_raw_content_modified(heavy_res.id_json)
				} else if heavy_res.error_message != '' {
					send_raw_error(heavy_res.id_json, -32603, heavy_res.error_message)
				} else {
					send_raw_response(heavy_res.id_json, heavy_res.payload)
				}
			}
		}
	}
}
