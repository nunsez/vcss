module main

import json2
import os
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

fn send_notification(method string, params json2.Any) {
	send_json(map[string]json2.Any{
		'jsonrpc': '2.0'
		'method':  method
		'params':  params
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
	return map[string]json2.Any{
		'start': map[string]json2.Any{
			'line':      line
			'character': col
		}
		'end':   map[string]json2.Any{
			'line':      line
			'character': col + 1
		}
	}
}

fn diagnostics_for(text string, filename string, cache ?&vcss.ModuleCache) []json2.Any {
	mut out := []json2.Any{}
	_ := vcss.compile_result(text, filename, vcss.CompileOptions{
		cache: cache
	}) or {
		if err is vcss.CompileErrors {
			for e in err.errors {
				line := if e.span.line > 0 { e.span.line - 1 } else { 0 }
				col := if e.span.col > 0 { e.span.col - 1 } else { 0 }
				out << json2.Any(map[string]json2.Any{
					'range':    lsp_range(line, col)
					'severity': 1
					'source':   'vcss'
					'message':  e.message
				})
			}
		}
		return out
	}
	return out
}

fn word_at(text string, line int, character int) string {
	lines := text.split_into_lines()
	if line < 0 || line >= lines.len {
		return ''
	}
	runes := lines[line].runes()
	if character < 0 || character > runes.len {
		return ''
	}
	mut start := character
	for (start > 0) && (lsp_is_ident_char(runes[start - 1]) || runes[start - 1] == `$`) {
		start--
	}
	mut end := character
	for (end < runes.len) && (lsp_is_ident_char(runes[end]) || runes[end] == `$`) {
		end++
	}
	return runes[start..end].string()
}

fn variable_at(text string, line int, character int) string {
	word := word_at(text, line, character)
	if word.starts_with('$') && word.len > 1 {
		return word[1..]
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

fn run_lsp() {
	mut docs := map[string]string{}
	mut export_cache := map[string]LspExportEntry{}
	mut diag_cache := vcss.new_module_cache()
	for {
		body := read_message() or { break }
		msg := json2.decode[RpcIn](body) or { continue }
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
							'version': version_string()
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
				exit(0)
			}
			'textDocument/didOpen' {
				params := msg.params or { continue }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				text := any_str(any_mget(td, 'text'))
				docs[uri] = text
				path := uri_path(uri)
				send_notification('textDocument/publishDiagnostics', map[string]json2.Any{
					'uri':         uri
					'diagnostics': diagnostics_for(text, path, diag_cache)
				})
			}
			'textDocument/didChange' {
				params := msg.params or { continue }
				td := any_map(any_get(params, 'textDocument'))
				uri := any_str(any_mget(td, 'uri'))
				changes := any_get(params, 'contentChanges')
				if changes is []json2.Any && changes.len > 0 {
					docs[uri] = any_str(any_get(changes[0], 'text'))
				}
				path := uri_path(uri)
				send_notification('textDocument/publishDiagnostics', map[string]json2.Any{
					'uri':         uri
					'diagnostics': diagnostics_for(docs[uri] or { '' }, path, diag_cache)
				})
			}
			'textDocument/hover' {
				if id := msg.id {
					params := msg.params or { continue }
					td := any_map(any_get(params, 'textDocument'))
					pos := any_map(any_get(params, 'position'))
					uri := any_str(any_mget(td, 'uri'))
					text := docs[uri] or { '' }
					name := variable_at(text, any_int(any_mget(pos, 'line')), any_int(any_mget(pos, 'character')))
					if name == '' {
						send_response(id, json2.Any(json2.Null{}))
					} else {
						send_response(id, map[string]json2.Any{
							'contents': map[string]json2.Any{
								'kind':  'markdown'
								'value': 'vcss variable `\$${name}`'
							}
						})
					}
				}
			}
			'textDocument/definition' {
				if id := msg.id {
					params := msg.params or { continue }
					td := any_map(any_get(params, 'textDocument'))
					pos := any_map(any_get(params, 'position'))
					uri := any_str(any_mget(td, 'uri'))
					text := docs[uri] or { '' }
					name := variable_at(text, any_int(any_mget(pos, 'line')), any_int(any_mget(pos, 'character')))
					mut found := false
					mut loc := map[string]json2.Any{}
					if name != '' {
						for ln, line in text.split_into_lines() {
							if idx := line.index('$' + name + ':') {
								loc = map[string]json2.Any{
									'uri':   uri
									'range': lsp_range(ln, idx)
								}
								found = true
								break
							}
						}
					}
					if found {
						send_response(id, loc)
					} else {
						send_response(id, json2.Any(json2.Null{}))
					}
				}
			}
			'textDocument/completion' {
				if id := msg.id {
					params := msg.params or { continue }
					td := any_map(any_get(params, 'textDocument'))
					uri := any_str(any_mget(td, 'uri'))
					text := docs[uri] or { '' }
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
						if exports := cached_exports(resolved, mut export_cache, diag_cache) {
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
					for kw in ['@use', '@forward', '@mixin', '@include', '@content', '@if', '@each',
						'@warn', '@error'] {
						items << json2.Any(map[string]json2.Any{
							'label':  kw
							'kind':   14
							'detail': 'vcss directive'
						})
					}
					send_response(id, items)
				}
			}
			'textDocument/formatting' {
				if id := msg.id {
					params := msg.params or { continue }
					td := any_map(any_get(params, 'textDocument'))
					uri := any_str(any_mget(td, 'uri'))
					text := docs[uri] or { '' }
					formatted := vcss.format_source(text, uri_path(uri), '  ') or {
						send_error(id, -32603, err.msg())
						continue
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
	}
}
