module langserver

import json2
import lint
import os
import time
import vcss

fn sh(cmd string) os.Result {
	return os.exec(['sh', '-c', cmd])
}

fn skip_posix_tests() bool {
	return os.getenv('VCSS_SKIP_POSIX_TESTS') != ''
}

fn cli_src_dir() string {
	return os.join_path(@VMODROOT, 'cmd', 'cli')
}

fn lsp_src_dir() string {
	return os.join_path(@VMODROOT, 'cmd', 'lsp')
}

fn doc_for(text string, uri string) Document {
	return new_document(uri, text, 0, text.hash())
}

fn diagnostics_for(doc Document, uri string, version int, mut comp vcss.Compiler) string {
	return diagnostics_payload(doc, uri, version, mut comp, .off, LintSettings{})
}

fn hover_at(text string, uri string, line int, character int, mut comp vcss.Compiler) string {
	return hover_text(doc_for(text, uri), uri, line, character, mut comp)
}

fn definition_at(text string, uri string, line int, character int, mut comp vcss.Compiler) ?map[string]json2.Any {
	return definition_result(doc_for(text, uri), uri, line, character, mut comp)
}

// item_by_label finds a completion item by its label.
fn item_by_label(items []json2.Any, label string) map[string]json2.Any {
	for it in items {
		item := any_map(it)
		if any_str(any_mget(item, 'label')) == label {
			return item.clone()
		}
	}
	return map[string]json2.Any{}
}

// completion_labels runs a completion request and returns the item labels.
fn completion_labels(doc Document, uri string, line int, character int, mut comp vcss.Compiler, snippets bool) []string {
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, line, character, mut comp, mut exports, []string{}, snippets)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut labels := []string{}
	for it in items {
		labels << any_str(any_mget(any_map(it), 'label'))
	}
	return labels
}

fn temp_test_dir(prefix string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-lsp-${prefix}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn remove_test_dir(dir string) {
	os.rmdir_all(dir) or {}
}

fn test_uri_path_handles_localhost_and_unc() {
	assert uri_path('file:///tmp/a%20b.vcss') == '/tmp/a b.vcss'
	assert uri_path('file://localhost/tmp/a.vcss') == '/tmp/a.vcss'
	assert uri_path('file://server/share/a.vcss') == '//server/share/a.vcss'
	assert path_to_uri('/tmp/a b.vcss') == 'file:///tmp/a%20b.vcss'
	assert path_to_uri('//server/share/a.vcss') == 'file://server/share/a.vcss'
	assert path_to_uri('rel/a.vcss') == path_to_uri(os.abs_path('rel/a.vcss'))
}

fn test_lsp_completion_task_carries_document_version() {
	uri := 'file:///tmp/versioned.vcss'
	mut docs := map[string]string{}
	docs[uri] = 'a { color: red; }'
	mut versions := map[string]int{}
	versions[uri] = 5
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	msg := RpcIn{
		id:     json2.Any(1)
		method: 'textDocument/completion'
		params: json2.Any(map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri': uri
			}
			'position':     map[string]json2.Any{
				'line':      0
				'character': 3
			}
		})
	}
	mut config := ServerConfig{}
	assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled, mut config,
		tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	task := <-tasks
	assert task.version == 5
}

fn test_lsp_incremental_change_replaces_a_range() {
	text := '.a { color: red; }\n'
	change := map[string]json2.Any{
		'range': map[string]json2.Any{
			'start': map[string]json2.Any{
				'line':      0
				'character': 12
			}
			'end':   map[string]json2.Any{
				'line':      0
				'character': 15
			}
		}
		'text':  'blue'
	}
	assert apply_lsp_change(text, change) == '.a { color: blue; }\n'
}

fn test_lsp_incremental_change_spans_lines() {
	text := '.a {\n  color: red;\n}\n'
	change := map[string]json2.Any{
		'range': map[string]json2.Any{
			'start': map[string]json2.Any{
				'line':      1
				'character': 2
			}
			'end':   map[string]json2.Any{
				'line':      2
				'character': 1
			}
		}
		'text':  'x: y;'
	}
	// The edit starts after the indentation and consumes the closing brace.
	assert apply_lsp_change(text, change) == '.a {\n  x: y;\n'
}

fn test_lsp_incremental_change_handles_crlf() {
	text := '.a {\r\n  color: red;\r\n}\r\n'
	change := map[string]json2.Any{
		'range': map[string]json2.Any{
			'start': map[string]json2.Any{
				'line':      1
				'character': 9
			}
			'end':   map[string]json2.Any{
				'line':      1
				'character': 12
			}
		}
		'text':  'blue'
	}
	assert apply_lsp_change(text, change) == '.a {\r\n  color: blue;\r\n}\r\n'
}

fn test_lsp_incremental_change_handles_lone_cr() {
	text := '.a {\r  color: red;\r}\r'
	change := map[string]json2.Any{
		'range': map[string]json2.Any{
			'start': map[string]json2.Any{
				'line':      1
				'character': 9
			}
			'end':   map[string]json2.Any{
				'line':      1
				'character': 12
			}
		}
		'text':  'blue'
	}
	assert apply_lsp_change(text, change) == '.a {\r  color: blue;\r}\r'
}

fn test_lsp_incremental_change_uses_utf16_columns() {
	// The emoji is one rune but two UTF-16 code units, so the range in UTF-16
	// columns must not slice it in half.
	text := '.a { content: "😀"; }\n'
	change := map[string]json2.Any{
		'range': map[string]json2.Any{
			'start': map[string]json2.Any{
				'line':      0
				'character': 15
			}
			'end':   map[string]json2.Any{
				'line':      0
				'character': 17
			}
		}
		'text':  'x'
	}
	assert apply_lsp_change(text, change) == '.a { content: "x"; }\n'
}

fn test_lsp_change_without_range_replaces_the_document() {
	change := map[string]json2.Any{
		'text': '.b { x: y; }\n'
	}
	assert apply_lsp_change('.a { x: y; }\n', change) == '.b { x: y; }\n'
	// A malformed range also falls back to the full text, never to a partial
	// buffer that would drift from the editor.
	broken := map[string]json2.Any{
		'range': map[string]json2.Any{
			'start': map[string]json2.Any{
				'line':      -1
				'character': 0
			}
			'end':   map[string]json2.Any{
				'line':      0
				'character': 0
			}
		}
		'text':  'z'
	}
	assert apply_lsp_change('abc', broken) == 'z'
}

fn test_lsp_did_change_applies_incremental_edits() {
	uri := 'file:///tmp/vcss-incremental.vcss'
	mut docs := map[string]string{}
	docs[uri] = '.a { color: red; }\n'
	mut versions := map[string]int{}
	versions[uri] = 1
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	mut config := ServerConfig{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	msg := RpcIn{
		method: 'textDocument/didChange'
		params: json2.Any(map[string]json2.Any{
			'textDocument':   map[string]json2.Any{
				'uri':     uri
				'version': 2
			}
			'contentChanges': [
				json2.Any(map[string]json2.Any{
					'range': map[string]json2.Any{
						'start': map[string]json2.Any{
							'line':      0
							'character': 12
						}
						'end':   map[string]json2.Any{
							'line':      0
							'character': 15
						}
					}
					'text':  'blue'
				}),
			]
		})
	}
	assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled, mut config,
		tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	assert docs[uri] == '.a { color: blue; }\n'
	task := <-tasks
	assert task.text == '.a { color: blue; }\n'
	assert task.version == 2
}

fn test_lsp_result_is_stale_by_version() {
	mut versions := map[string]int{}
	versions['file:///a.vcss'] = 2
	assert !result_is_stale('file:///a.vcss', 2, versions)
	assert result_is_stale('file:///a.vcss', 1, versions)
	assert !result_is_stale('file:///a.vcss', 0, versions)
	assert !result_is_stale('', 1, versions)
}

fn test_lsp_cancel_request_records_id() {
	assert request_key(json2.Any(7)) == '7'
	assert request_key(json2.Any('abc')) == '"abc"'
	mut docs := map[string]string{}
	mut versions := map[string]int{}
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	msg := RpcIn{
		id:     json2.Any(7)
		method: '$/cancelRequest'
		params: json2.Any(map[string]json2.Any{
			'id': 7
		})
	}
	mut config := ServerConfig{}
	assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled, mut config,
		tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	assert cancelled['7']
}

fn test_lsp_cancel_map_keeps_newest_ids() {
	mut docs := map[string]string{}
	mut versions := map[string]int{}
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	mut config := ServerConfig{}
	for i in 0 .. 513 {
		msg := RpcIn{
			id:     json2.Any(i)
			method: '$/cancelRequest'
			params: json2.Any(map[string]json2.Any{
				'id': i
			})
		}
		assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled,
			mut config, tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	}
	assert cancelled.len == 512
	assert cancelled['512']
}

fn test_completion_directory_listing_is_bounded() {
	dir := temp_test_dir('completion-dir-limit')
	defer {
		remove_test_dir(dir)
	}
	for i in 0 .. vcss.max_completion_dir_entries + 5 {
		os.write_file(os.join_path(dir, 'm${i}.vcss'), '') or { panic(err.msg()) }
	}
	names := completion_use_path_names(dir, '', '')
	assert names.len == vcss.max_completion_dir_entries
}

fn test_lsp_module_completions() {
	index := vcss.source_index('@use "tokens.vcss";\n@use "vcss:list" as l;\n@forward "theme.vcss";\n', 'test.vcss')
	mut names := []string{}
	for use in index.uses {
		names << use.namespace
	}
	assert 'tokens' in names
	assert 'l' in names
	assert 'theme' !in names
	assert builtin_functions('list').len == 7
	assert builtin_functions('unknown').len == 0
	mixin_index := vcss.source_index('@mixin button($bg: #333) { color: red; }\n', 'test.vcss')
	mut mixins := []string{}
	for decl in mixin_index.declarations {
		if decl.kind == .mixin {
			mixins << decl.name
		}
	}
	assert 'button' in mixins
}

fn test_lsp_hover_for_modules_and_builtins() {
	text := '@use "tokens.vcss";\n.a { color: #{tokens.$brand}; }'
	assert module_hover(doc_for(text, 'file:///tmp/vcss-hover.vcss'), 1, 15).contains('tokens.vcss')
	builtin := '@use "vcss:list";\n.a { v: #{list.length($l)}; }'
	assert module_hover(doc_for(builtin, 'file:///tmp/vcss-hover.vcss'), 1, 11).contains('vcss module `list`')
	assert module_hover(doc_for(builtin, 'file:///tmp/vcss-hover.vcss'), 1, 16).contains('length($list)')
	q := qualified_at(doc_for(builtin, 'file:///tmp/vcss-hover.vcss'), 1, 16)
	assert q.ns == 'list'
	assert q.member == 'length'
}

fn test_lsp_hover_for_dollar_namespace_form() {
	dir := temp_test_dir('hover-dollar-ns')
	defer {
		remove_test_dir(dir)
	}
	base := os.join_path(dir, 'base.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(base, '// Brand colour\n$brand := red;\n') or { panic(err.msg()) }
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	uri := path_to_uri(main)
	text := '@use "base.vcss";\n.a { color: #{$base.$brand}; }\n'
	// The `$ns.$var` form names the module `base` too: the namespace shows the
	// module and the member shows its declaration.
	assert hover_at(text, uri, 1, 15, mut comp).contains('vcss module `base`')
	assert hover_at(text, uri, 1, 22, mut comp).contains('Brand colour')
}

fn test_lsp_exports_cache_invalidates_by_mtime() {
	dir := temp_test_dir('cache')
	defer { remove_test_dir(dir) }
	dep := os.join_path(dir, 'dep.vcss')
	part := os.join_path(dir, 'part.vcss')
	os.write_file(dep, '$x := 1;\n') or { panic(err.msg()) }
	os.write_file(part, '@forward "dep.vcss";\n') or { panic(err.msg()) }
	mut cache := map[string]LspExportEntry{}
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	first := cached_exports(part, mut cache, mut comp) or { panic('inspect failed') }
	assert first.variables == ['x']
	second := cached_exports(part, mut cache, mut comp) or { panic('inspect failed') }
	assert second.variables == ['x']
	os.write_file(dep, '$y := 2;\n') or { panic(err.msg()) }
	mut prov2 := vcss.new_disk_provider()
	comp = vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov2) })
	third := cached_exports(part, mut cache, mut comp) or { panic('inspect failed') }
	assert third.variables == ['y']
	builtin := cached_exports('vcss:list', mut cache, mut comp) or { panic('inspect failed') }
	assert 'length' in builtin.functions
}

fn lsp_frame(obj map[string]json2.Any) string {
	body := json2.encode(obj)
	return 'Content-Length: ${body.len}\r\n\r\n${body}'
}

fn wait_for_output(mut p os.Process, needle string) string {
	mut out := ''
	deadline := time.now().add(8 * time.second)
	for time.now() < deadline {
		out += p.stdout_read()
		if out.contains(needle) {
			return out
		}
		time.sleep(20 * time.millisecond)
	}
	return out
}

fn wait_for_output_count(mut p os.Process, needle string, count int) string {
	mut out := ''
	deadline := time.now().add(8 * time.second)
	for time.now() < deadline {
		out += p.stdout_read()
		if out.count(needle) >= count {
			return out
		}
		time.sleep(20 * time.millisecond)
	}
	return out
}

fn test_lsp_background_diagnostics_and_completion() {
	if skip_posix_tests() {
		return
	}
	dir := temp_test_dir('bg')
	defer { remove_test_dir(dir) }
	bin := os.join_path(dir, 'vcss')
	build := sh('${@VEXE} -d langserver -o "${bin}" "${cli_src_dir()}"')
	assert build.exit_code == 0, build.output
	main_file := os.join_path(dir, 'main.vcss')
	os.write_file(main_file, '// Brand\n$brand := red;\n.a { color: #{$brand}; }\n') or { panic(err.msg()) }
	uri := path_to_uri(main_file)
	mut p := os.new_process(bin)
	p.set_args(['lsp'])
	p.set_redirect_stdio()
	p.run()
	defer {
		p.signal_kill()
	}
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      1
		'method':  'initialize'
		'params':  map[string]json2.Any{
			'capabilities': map[string]json2.Any{}
		}
	}))
	assert wait_for_output(mut p, 'capabilities').contains('capabilities')
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'method':  'textDocument/didOpen'
		'params':  map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri':        uri
				'languageId': 'vcss'
				'version':    1
				'text':       '// Brand\n$brand := red;\n.a { color: #{$brand}; }\n'
			}
		}
	}))
	assert wait_for_output(mut p, 'publishDiagnostics').contains('publishDiagnostics')
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      2
		'method':  'textDocument/completion'
		'params':  map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri': uri
			}
			'position':     map[string]json2.Any{
				'line':      2
				'character': 0
			}
		}
	}))
	out := wait_for_output(mut p, '"id":2')
	assert out.contains('vcss variable')
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      4
		'method':  'textDocument/hover'
		'params':  map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri': uri
			}
			'position':     map[string]json2.Any{
				'line':      2
				'character': 16
			}
		}
	}))
	hover_out := wait_for_output(mut p, '"id":4')
	assert hover_out.contains('Brand')
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      5
		'method':  'textDocument/definition'
		'params':  map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri': uri
			}
			'position':     map[string]json2.Any{
				'line':      2
				'character': 16
			}
		}
	}))
	def_out := wait_for_output(mut p, '"id":5')
	assert def_out.contains('"uri"')
	assert def_out.contains('"line":1')
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'method':  'textDocument/didChange'
		'params':  map[string]json2.Any{
			'textDocument':   map[string]json2.Any{
				'uri':     uri
				'version': 2
			}
			'contentChanges': [map[string]json2.Any{
				'text': '// Changed\n$brand := red;\n.a { color: #{$brand}; }\n'
			}]
		}
	}))
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      6
		'method':  'textDocument/hover'
		'params':  map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri': uri
			}
			'position':     map[string]json2.Any{
				'line':      2
				'character': 16
			}
		}
	}))
	changed_out := wait_for_output(mut p, '"id":6')
	assert changed_out.contains('Changed')
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'method':  'textDocument/didClose'
		'params':  map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri': uri
			}
		}
	}))
	close_out := wait_for_output(mut p, '"diagnostics":[]')
	assert close_out.contains('"diagnostics":[]')
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      3
		'method':  'shutdown'
		'params':  map[string]json2.Any{}
	}))
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'method':  'exit'
		'params':  map[string]json2.Any{}
	}))
	p.wait()
}

fn test_lsp_standalone_binary() {
	if skip_posix_tests() {
		return
	}
	dir := temp_test_dir('standalone')
	defer { remove_test_dir(dir) }
	bin := os.join_path(dir, 'vcss-lsp')
	build := sh('${@VEXE} -o "${bin}" "${lsp_src_dir()}"')
	assert build.exit_code == 0, build.output
	mut p := os.new_process(bin)
	p.set_redirect_stdio()
	p.run()
	defer {
		p.signal_kill()
	}
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      1
		'method':  'initialize'
		'params':  map[string]json2.Any{
			'capabilities': map[string]json2.Any{}
		}
	}))
	assert wait_for_output(mut p, 'capabilities').contains('capabilities')
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      2
		'method':  'shutdown'
		'params':  map[string]json2.Any{}
	}))
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'method':  'exit'
		'params':  map[string]json2.Any{}
	}))
	p.wait()
}

fn test_lsp_hover_and_definition_for_local_declarations() {
	text := '// Brand color\n$brand := #06c;\n\n// Button\n@mixin button($bg: #333) {\n  color: $bg;\n}\n.a {\n  color: #{$brand};\n  @include button(#333);\n}\n'
	uri := 'file:///tmp/vcss-lsp-local.vcss'
	mut prov := vcss.new_disk_provider()
	mut cache := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	assert hover_at(text, uri, 8, 15, mut cache).contains('Brand color')
	assert hover_at(text, uri, 9, 12, mut cache).contains('Button')
	loc := definition_at(text, uri, 8, 15, mut cache) or { panic('no variable definition') }
	range := any_map(any_mget(loc, 'range'))
	start := any_map(any_mget(range, 'start'))
	assert any_int(any_mget(start, 'line')) == 1
	assert any_int(any_mget(start, 'character')) == 0
	end := any_map(any_mget(range, 'end'))
	assert any_int(any_mget(end, 'character')) == 6
	mixin_loc := definition_at(text, uri, 9, 12, mut cache) or { panic('no mixin definition') }
	mixin_range := any_map(any_mget(mixin_loc, 'range'))
	mixin_start := any_map(any_mget(mixin_range, 'start'))
	assert any_int(any_mget(mixin_start, 'line')) == 4
	assert any_int(any_mget(mixin_start, 'character')) == 7
}

fn test_lsp_qualified_variable() {
	q := qualified_at(doc_for('@use "t.vcss";\n.a { x: #{$t.$brand}; }\n', 'file:///tmp/vcss-qualified.vcss'), 1, 15)
	assert q.ns == 't'
	assert q.member == 'brand'
	assert q.is_var
}

fn test_lsp_definition_follows_forward_chain() {
	dir := temp_test_dir('forward')
	defer { remove_test_dir(dir) }
	base := os.join_path(dir, 'base.vcss')
	index := os.join_path(dir, 'index.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(base, '// Base brand\n$brand := #06c;\n') or { panic(err.msg()) }
	os.write_file(index, '@forward "base.vcss";\n') or { panic(err.msg()) }
	text := '@use "index.vcss";\n.a { color: #{$index.$brand}; }\n'
	uri := path_to_uri(main)
	mut prov := vcss.new_disk_provider()
	mut cache := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	col := text.split_into_lines()[1].index('$brand') or { panic('no member') }
	assert hover_at(text, uri, 1, col + 1, mut cache).contains('Base brand')
	loc := definition_at(text, uri, 1, col + 1, mut cache) or { panic('no forwarded definition') }
	assert any_str(any_mget(loc, 'uri')).ends_with('base.vcss')
}

fn test_lsp_module_mixin_hover_and_definition() {
	dir := temp_test_dir('module-mixin')
	defer { remove_test_dir(dir) }
	parts := os.join_path(dir, 'parts.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(parts, '// Primary button\n@mixin primary($c) { color: $c; }\n') or {
		panic(err.msg())
	}
	text := '@use "parts.vcss";\n.a { @include parts.primary(#06c); }\n'
	uri := path_to_uri(main)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	col := text.split_into_lines()[1].index('primary') or { panic('no mixin') }
	assert hover_at(text, uri, 1, col + 1, mut comp).contains('Primary button')
	loc := definition_at(text, uri, 1, col + 1, mut comp) or { panic('no module mixin definition') }
	assert any_str(any_mget(loc, 'uri')).ends_with('parts.vcss')
	range := any_map(any_mget(loc, 'range'))
	start := any_map(any_mget(range, 'start'))
	assert any_int(any_mget(start, 'line')) == 1
	assert any_int(any_mget(start, 'character')) == 7
}

fn test_lsp_forward_cycle_returns_none() {
	dir := temp_test_dir('cycle')
	defer { remove_test_dir(dir) }
	a := os.join_path(dir, 'a.vcss')
	b := os.join_path(dir, 'b.vcss')
	os.write_file(a, '@forward "b.vcss";\n') or { panic(err.msg()) }
	os.write_file(b, '@forward "a.vcss";\n') or { panic(err.msg()) }
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	assert vcss.resolve_module_member(a, 'missing', .variable, mut comp) == none
}

fn test_lsp_hover_and_definition_for_mixin_parameters() {
	text := '@mixin m($bg: #333, $fg: white) {\n  color: $bg;\n  .x { background: $fg; }\n}\n$bg := red;\n.a { color: $bg; }\n'
	uri := 'file:///tmp/vcss-lsp-params.vcss'
	mut prov := vcss.new_disk_provider()
	mut cache := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	lines := text.split_into_lines()
	bg_col := lines[1].index('$bg') or { panic('no bg usage') }
	assert hover_at(text, uri, 1, bg_col + 1, mut cache).contains('mixin parameter')
	loc := definition_at(text, uri, 1, bg_col + 1, mut cache) or {
		panic('no parameter definition')
	}
	range := any_map(any_mget(loc, 'range'))
	start := any_map(any_mget(range, 'start'))
	assert any_int(any_mget(start, 'line')) == 0
	assert any_int(any_mget(start, 'character')) == lines[0].index('$bg') or { -1 }
	fg_col := lines[2].index('$fg') or { panic('no fg usage') }
	fg_loc := definition_at(text, uri, 2, fg_col + 1, mut cache) or {
		panic('no second parameter definition')
	}
	fg_range := any_map(any_mget(fg_loc, 'range'))
	fg_start := any_map(any_mget(fg_range, 'start'))
	assert any_int(any_mget(fg_start, 'line')) == 0
	assert any_int(any_mget(fg_start, 'character')) == lines[0].index('$fg') or { -1 }
	top_col := lines[5].index('$bg') or { panic('no top-level usage') }
	top_loc := definition_at(text, uri, 5, top_col + 1, mut cache) or {
		panic('no top-level definition')
	}
	top_range := any_map(any_mget(top_loc, 'range'))
	top_start := any_map(any_mget(top_range, 'start'))
	assert any_int(any_mget(top_start, 'line')) == 4
}

fn test_lsp_hover_and_definition_for_each_variables() {
	text := '@each $item, $i in $items {\n  .x-#{$i} { color: $item; }\n}\n.a { color: $item; }\n'
	uri := 'file:///tmp/vcss-lsp-each.vcss'
	mut prov := vcss.new_disk_provider()
	mut cache := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	lines := text.split_into_lines()
	item_col := lines[1].index('$item') or { panic('no item usage') }
	assert hover_at(text, uri, 1, item_col + 1, mut cache).contains('@each variable')
	loc := definition_at(text, uri, 1, item_col + 1, mut cache) or {
		panic('no @each definition')
	}
	range := any_map(any_mget(loc, 'range'))
	start := any_map(any_mget(range, 'start'))
	assert any_int(any_mget(start, 'line')) == 0
	assert any_int(any_mget(start, 'character')) == lines[0].index('$item') or { -1 }
	i_col := lines[1].index('$i') or { panic('no i usage') }
	i_loc := definition_at(text, uri, 1, i_col + 1, mut cache) or {
		panic('no second @each definition')
	}
	i_range := any_map(any_mget(i_loc, 'range'))
	i_start := any_map(any_mget(i_range, 'start'))
	assert any_int(any_mget(i_start, 'line')) == 0
	i_decl_col := lines[0].index(', $i') or { panic('no second @each declaration') } + 2
	assert any_int(any_mget(i_start, 'character')) == i_decl_col
	outside_col := lines[3].index('$item') or { panic('no outside usage') }
	assert definition_at(text, uri, 3, outside_col + 1, mut cache) == none
}

fn test_document_decl_cache_by_version_and_hash() {
	mut cache := new_document_cache()
	uri := 'file:///tmp/vcss-doc-cache.vcss'
	first := cache.document(uri, '$a := 1;\n', 1).parsed.index.declarations
	assert first.len == 1
	assert first[0].name == 'a'
	second := cache.document(uri, '$a := 1;\n', 1).parsed.index.declarations
	assert second.len == 1
	assert second[0].name == 'a'
	changed := cache.document(uri, '$b := 2;\n', 2).parsed.index.declarations
	assert changed.len == 1
	assert changed[0].name == 'b'
	bumped := cache.document(uri, '$c := 3;\n', 3).parsed.index.declarations
	assert bumped.len == 1
	assert bumped[0].name == 'c'
	cache.remove(uri)
	assert cache.document(uri, '$d := 4;\n', 4).parsed.index.declarations.len == 1
}

fn test_oversized_document_skips_line_caches() {
	uri := 'file:///tmp/vcss-too-large.vcss'
	text := 'a'.repeat(vcss.max_source_bytes + 1)
	doc := new_document(uri, text, 1, text.hash())
	assert doc.lines.len == 0
	assert doc.lines.len == 0
	assert doc.code_mask.len == 0
	assert doc.parsed.errors.len == 1
	assert doc.parsed.errors[0].category == .limit
	assert doc.parsed.errors[0].message.contains('too large')
}

fn test_lsp_diagnostics_collect_all_syntax_errors() {
	text := '$x := ;\n$y := ;\n'
	uri := 'file:///tmp/vcss-lsp-all-errors.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	payload := diagnostics_for(doc_for(text, uri), uri, 1, mut comp)
	params := json2.decode[map[string]json2.Any](payload) or { panic('invalid diagnostics JSON') }
	assert any_int(any_mget(params, 'version')) == 1
	diags := params['diagnostics'] or { json2.Any(json2.Null{}) }
	assert diags is []json2.Any
	if diags is []json2.Any {
		assert diags.len >= 2
		mut lines := []int{}
		for d in diags {
			m := any_map(d)
			r := any_map(any_mget(m, 'range'))
			start := any_map(any_mget(r, 'start'))
			line := any_int(any_mget(start, 'line'))
			if line !in lines {
				lines << line
			}
			assert any_int(any_mget(m, 'severity')) == 1
			assert any_str(any_mget(m, 'code')) != ''
		}
		assert 0 in lines
		assert 1 in lines
	}
}

fn test_lsp_diagnostics_publish_warnings() {
	text := '@warn "deprecated";\n$brand := red;\n'
	uri := 'file:///tmp/vcss-lsp-warnings.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	payload := diagnostics_for(doc_for(text, uri), uri, 1, mut comp)
	params := json2.decode[map[string]json2.Any](payload) or { panic('invalid diagnostics JSON') }
	diags := params['diagnostics'] or { json2.Any(json2.Null{}) }
	assert diags is []json2.Any
	if diags is []json2.Any {
		assert diags.len == 1
		d := any_map(diags[0])
		assert any_int(any_mget(d, 'severity')) == 2
		assert any_str(any_mget(d, 'code')) == 'user'
		assert any_str(any_mget(d, 'message')) == 'deprecated'
		r := any_map(any_mget(d, 'range'))
		start := any_map(any_mget(r, 'start'))
		end := any_map(any_mget(r, 'end'))
		assert any_int(any_mget(end, 'character')) > any_int(any_mget(start, 'character'))
	}
}

fn test_lsp_document_symbols() {
	text := '$brand := red;\n@mixin button($size: 1px) { color: red; }\n'
	uri := 'file:///tmp/vcss-lsp-symbols.vcss'
	index := vcss.source_index(text, uri_path(uri))
	payload := document_symbols_payload(index, text)
	assert payload.len >= 2
	mut names := []string{}
	mut kinds := []int{}
	for item in payload {
		m := any_map(item)
		names << any_str(any_mget(m, 'name'))
		kinds << any_int(any_mget(m, 'kind'))
	}
	assert 'brand' in names
	assert 'button' in names
	assert 13 in kinds
	assert 12 in kinds
}

fn test_lsp_document_symbols_include_modules() {
	text := '@use "tokens.vcss";\n@forward "theme.vcss";\n$brand := red;\n'
	uri := 'file:///tmp/vcss-lsp-symbols-modules.vcss'
	index := vcss.source_index(text, uri_path(uri))
	payload := document_symbols_payload(index, text)
	assert payload.len == 3
	first := any_map(payload[0])
	assert any_str(any_mget(first, 'name')) == 'tokens.vcss'
	assert any_int(any_mget(first, 'kind')) == 2
	assert any_str(any_mget(first, 'detail')) == 'vcss @use'
	second := any_map(payload[1])
	assert any_str(any_mget(second, 'name')) == 'theme.vcss'
	assert any_str(any_mget(second, 'detail')) == 'vcss @forward'
	third := any_map(payload[2])
	assert any_str(any_mget(third, 'name')) == 'brand'
}

fn test_lsp_document_symbols_nest_by_scope_depth() {
	text := '$top := 1;\n.a {\n$inner := 2;\n  @mixin nested() { x: y; }\n}\n'
	uri := 'file:///tmp/vcss-lsp-symbols-nested.vcss'
	index := vcss.source_index(text, uri_path(uri))
	payload := document_symbols_payload(index, text)
	mut top := map[string]json2.Any{}
	for item in payload {
		m := any_map(item)
		if any_str(any_mget(m, 'name')) == 'top' {
			top = m.clone()
		}
	}
	assert top.len > 0
	kids := any_mget(top, 'children')
	assert kids is []json2.Any
	if kids is []json2.Any {
		assert kids.len == 2
		names := [any_str(any_mget(any_map(kids[0]), 'name')),
			any_str(any_mget(any_map(kids[1]), 'name'))]
		assert names == ['inner', 'nested']
	}
}

fn test_lsp_module_warning_points_at_include_site() {
	dir := temp_test_dir('module-warning')
	part := os.join_path(dir, 'part.vcss')
	os.write_file(part, '@warn "module warning";\n') or { panic(err.msg()) }
	main := os.join_path(dir, 'main.vcss')
	os.write_file(main, '@use "part.vcss";\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	text := os.read_file(main) or { panic(err.msg()) }
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	payload := diagnostics_for(doc_for(text, uri), uri, 1, mut comp)
	params := json2.decode[map[string]json2.Any](payload) or { panic('invalid diagnostics JSON') }
	diags := params['diagnostics'] or { json2.Any(json2.Null{}) }
	assert diags is []json2.Any
	if diags is []json2.Any {
		assert diags.len == 1
		d := any_map(diags[0])
		assert any_int(any_mget(d, 'severity')) == 2
		assert any_str(any_mget(d, 'message')).contains('part.vcss')
		r := any_map(any_mget(d, 'range'))
		start := any_map(any_mget(r, 'start'))
		assert any_int(any_mget(start, 'line')) == 0
		related := d['relatedInformation'] or { json2.Any(json2.Null{}) }
		assert related is []json2.Any
		if related is []json2.Any {
			assert related.len == 1
		}
	}
	remove_test_dir(dir)
}

fn test_lsp_module_error_points_at_include_site() {
	dir := temp_test_dir('module-error')
	part := os.join_path(dir, 'part.vcss')
	os.write_file(part, '$ok := 1;\n.p { x: 1; }\n@error "boom";\n') or { panic(err.msg()) }
	main := os.join_path(dir, 'main.vcss')
	os.write_file(main, '@use "part.vcss";\n.a { color: red; }\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	text := os.read_file(main) or { panic(err.msg()) }
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	payload := diagnostics_for(doc_for(text, uri), uri, 1, mut comp)
	params := json2.decode[map[string]json2.Any](payload) or { panic('invalid diagnostics JSON') }
	diags := params['diagnostics'] or { json2.Any(json2.Null{}) }
	assert diags is []json2.Any
	if diags is []json2.Any {
		assert diags.len == 1
		d := any_map(diags[0])
		assert any_str(any_mget(d, 'message')).contains('part.vcss')
		r := any_map(any_mget(d, 'range'))
		start := any_map(any_mget(r, 'start'))
		assert any_int(any_mget(start, 'line')) == 0
	}
	remove_test_dir(dir)
}

fn test_lsp_diagnostic_related_information() {
	uri := 'file:///tmp/vcss-lsp-related.vcss'
	doc := doc_for('$x := ;\n', uri)
	item := diagnostic_item(doc, vcss.Span{ line: 1, col: 1 }, 1, .parse, 'bad declaration',
		[vcss.IncludeFrame{ path: '/tmp/base.vcss', line: 2, col: 3 }], none)
	m := any_map(item)
	related := any_mget(m, 'relatedInformation')
	assert related is []json2.Any
	if related is []json2.Any {
		assert related.len == 1
		location := any_map(any_mget(any_map(related[0]), 'location'))
		assert any_str(any_mget(location, 'uri')).contains('base.vcss')
	}
}

fn test_lsp_format_indent_options() {
	assert lsp_format_indent(map[string]json2.Any{}) == '\t'
	assert lsp_format_indent(map[string]json2.Any{
		'insertSpaces': true
		'tabSize':      4
	}) == '    '
	assert lsp_format_indent(map[string]json2.Any{
		'insertSpaces': true
		'tabSize':      0
	}) == '  '
}

fn test_lsp_completion_uses_parsed_declarations() {
	text := '// $fake: red;\n/* $block: 1; */\n$real := 1;\n@mixin m() {}\n'
	uri := 'file:///tmp/vcss-lsp-completion.vcss'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 2, 0, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut labels := []string{}
	for item in items {
		labels << any_str(any_mget(any_map(item), 'label'))
	}
	assert '$real' in labels
	assert '$fake' !in labels
	assert '$block' !in labels
	assert '@include m' in labels
}

fn test_lsp_utf16_positions() {
	line := '.a😀 { color: $missing; }'.runes()
	assert rune_to_utf16_col(line, 13) == 14
	assert utf16_to_rune_col(line, 14) == 13
	assert utf16_to_rune_col_at([line], 0, 14) == 13
	doc := doc_for('.a😀 { color: $missing; }\n', 'file:///tmp/vcss-lsp-utf16.vcss')
	range := diagnostic_range_lines(doc.lines, vcss.Span{ line: 1, col: 14 })
	start := any_map(any_mget(range, 'start'))
	assert any_int(any_mget(start, 'character')) == 14
	end := any_map(any_mget(whole_document('a😀\n'), 'end'))
	assert any_int(any_mget(end, 'line')) == 1
	assert any_int(any_mget(end, 'character')) == 0
}

fn test_lsp_whole_document_covers_trailing_newline() {
	texts := ['', 'a', 'a\n', 'a\n\n', 'a\r\n']
	want_lines := [0, 0, 1, 2, 1]
	want_chars := [0, 1, 0, 0, 0]
	for i, text in texts {
		end := any_map(any_mget(whole_document(text), 'end'))
		assert any_int(any_mget(end, 'line')) == want_lines[i]
		assert any_int(any_mget(end, 'character')) == want_chars[i]
	}
}

fn test_lsp_diagnostics_use_overlay_module() {
	dir := temp_test_dir('overlay')
	defer { remove_test_dir(dir) }
	main := os.join_path(dir, 'main.vcss')
	tokens := os.join_path(dir, 'tokens.vcss')
	os.write_file(tokens, '$other := 1;\n') or { panic(err.msg()) }
	text := '@use "tokens.vcss";\n.a { color: tokens.$brand; }\n'
	os.write_file(main, text) or { panic(err.msg()) }
	uri := path_to_uri(main)
	mut prov := vcss.new_disk_provider()
	mut overlay := vcss.new_overlay(prov)
	overlay.set(tokens, '$brand := blue;\n')
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(overlay) })
	payload := diagnostics_for(doc_for(text, uri), uri, 1, mut comp)
	params := json2.decode[map[string]json2.Any](payload) or { panic('invalid diagnostics JSON') }
	diags := params['diagnostics'] or { json2.Any(json2.Null{}) }
	assert diags is []json2.Any
	if diags is []json2.Any {
		assert diags.len == 0, 'unsaved module must be visible: ${payload}'
	}
}

fn test_lsp_worker_uses_unsaved_module_overlay() {
	if skip_posix_tests() {
		return
	}
	dir := temp_test_dir('overlay-bg')
	defer { remove_test_dir(dir) }
	bin := os.join_path(dir, 'vcss')
	build := sh('${@VEXE} -d langserver -o "${bin}" "${cli_src_dir()}"')
	assert build.exit_code == 0, build.output
	main_file := os.join_path(dir, 'main.vcss')
	tokens_file := os.join_path(dir, 'tokens.vcss')
	main_text := '@use "tokens.vcss";\n.a { color: tokens.$brand; }\n'
	os.write_file(main_file, main_text) or { panic(err.msg()) }
	os.write_file(tokens_file, '$other := 1;\n') or { panic(err.msg()) }
	main_uri := path_to_uri(main_file)
	tokens_uri := path_to_uri(tokens_file)
	mut p := os.new_process(bin)
	p.set_args(['lsp'])
	p.set_redirect_stdio()
	p.run()
	defer {
		p.signal_kill()
	}
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      1
		'method':  'initialize'
		'params':  map[string]json2.Any{
			'capabilities': map[string]json2.Any{}
		}
	}))
	assert wait_for_output(mut p, 'capabilities').contains('capabilities')
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'method':  'textDocument/didOpen'
		'params':  map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri':        tokens_uri
				'languageId': 'vcss'
				'version':    1
				'text':       '$brand := blue;\n'
			}
		}
	}))
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'method':  'textDocument/didOpen'
		'params':  map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri':        main_uri
				'languageId': 'vcss'
				'version':    1
				'text':       main_text
			}
		}
	}))
	mut out := wait_for_output(mut p, 'publishDiagnostics')
	for i := 0; i < 100 && out.split('publishDiagnostics').len < 3; i++ {
		out += p.stdout_read()
		time.sleep(20 * time.millisecond)
	}
	assert out.split('publishDiagnostics').len >= 3, out
	assert !out.contains('not exported'), out
	assert out.contains('"diagnostics":[]'), out
}

fn test_lsp_empty_overlay_replaces_previous_buffer() {
	dir := temp_test_dir('empty-overlay')
	defer { remove_test_dir(dir) }
	main := os.join_path(dir, 'main.vcss')
	tokens := os.join_path(dir, 'tokens.vcss')
	main_text := '@use "tokens.vcss";\n.a { color: tokens.$brand; }\n'
	os.write_file(tokens, '$other := 1;\n') or { panic(err.msg()) }
	os.write_file(main, main_text) or { panic(err.msg()) }
	tokens_uri := path_to_uri(tokens)
	main_uri := path_to_uri(main)
	mut overlay := vcss.new_overlay(vcss.new_disk_provider())
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(overlay) })
	mut cache := map[string]LspExportEntry{}
	mut doc_cache := new_document_cache()
	mut results := chan LspResult{cap: 1}
	process_task(LspTask{
		kind:    .diagnostics
		uri:     tokens_uri
		version: 1
		text:    '$brand := blue;\n'
	}, mut comp, mut overlay, mut cache, mut doc_cache, results)
	_ := <-results
	process_task(LspTask{
		kind:    .diagnostics
		uri:     tokens_uri
		version: 2
		text:    ''
	}, mut comp, mut overlay, mut cache, mut doc_cache, results)
	_ := <-results
	payload := diagnostics_payload(doc_for(main_text, main_uri), main_uri, 1, mut comp, .off, LintSettings{})
	assert payload.contains('not exported') || payload.contains('brand'), payload
}

fn test_lsp_module_parse_error_points_at_later_include_site() {
	dir := temp_test_dir('module-parse-error')
	defer { remove_test_dir(dir) }
	bad := os.join_path(dir, 'bad.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(bad, '.x { color: ; }\n') or { panic(err.msg()) }
	text := '/* header */\n\n@use "bad.vcss";\n'
	os.write_file(main, text) or { panic(err.msg()) }
	uri := path_to_uri(main)
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(vcss.new_disk_provider()) })
	payload := diagnostics_payload(doc_for(text, uri), uri, 1, mut comp, .off, LintSettings{})
	params := json2.decode[map[string]json2.Any](payload) or { panic('invalid diagnostics JSON') }
	diags := params['diagnostics'] or { json2.Any(json2.Null{}) }
	assert diags is []json2.Any
	if diags is []json2.Any {
		assert diags.len == 1, payload
		item := any_map(diags[0])
		range := any_map(any_mget(item, 'range'))
		start := any_map(any_mget(range, 'start'))
		assert any_int(any_mget(start, 'line')) == 2, payload
	}
}

fn test_lsp_prepare_rename() {
	dir := temp_test_dir('prepare-rename')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '$brand := red;\n'
	os.write_file(main, src) or { panic(err.msg()) }
	mut cache := vcss.new_workspace_cache()
	res := lsp_prepare_rename(main, src, 0, 1, [dir], map[string]string{}, map[string]string{}, cache, vcss.new_sig_cache(), vcss.new_path_cache()) or {
		panic('expected a rename target')
	}
	assert any_str(any_mget(res, 'placeholder')) == 'brand'
	range_ := any_map(any_mget(res, 'range'))
	start := any_map(any_mget(range_, 'start'))
	assert any_int(any_mget(start, 'character')) == 1
}

fn test_lsp_rename_namespaced_variable() {
	dir := temp_test_dir('rename')
	defer {
		remove_test_dir(dir)
	}
	tokens := os.join_path(dir, 'tokens.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(tokens, '$brand := red;\n') or { panic(err.msg()) }
	os.write_file(main, '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n') or {
		panic(err.msg())
	}
	src := os.read_file(main) or { panic(err.msg()) }
	mut cache := vcss.new_workspace_cache()
	payload := lsp_rename(main, src, 1, 15, 'primary', [dir], map[string]string{}, map[string]string{}, cache, vcss.new_sig_cache(), vcss.new_path_cache()) or {
		panic(err.msg())
	}
	changes := any_map(payload['changes'] or { json2.Any(json2.Null{}) })
	assert changes.len == 2
	mut total := 0
	for _, value in changes {
		if value is []json2.Any {
			total += value.len
			for item in value {
				assert any_str(any_mget(any_map(item), 'newText')) == 'primary'
			}
		}
	}
	assert total == 2
}

fn test_lsp_prepare_rename_on_namespaced_reference() {
	dir := temp_test_dir('prepare-ns')
	defer {
		remove_test_dir(dir)
	}
	tokens := os.join_path(dir, 'tokens.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(tokens, '$brand := red;\n') or { panic(err.msg()) }
	src := '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n'
	os.write_file(main, src) or { panic(err.msg()) }
	mut cache := vcss.new_workspace_cache()
	res := lsp_prepare_rename(main, src, 1, 15, [dir], map[string]string{}, map[string]string{}, cache, vcss.new_sig_cache(), vcss.new_path_cache()) or {
		panic('expected a rename target')
	}
	assert any_str(any_mget(res, 'placeholder')) == 'brand'
	range_ := any_map(any_mget(res, 'range'))
	start := any_map(any_mget(range_, 'start'))
	assert any_int(any_mget(start, 'line')) == 1
	assert any_int(any_mget(start, 'character')) == 15
}

fn action_titles(actions []json2.Any) []string {
	mut out := []string{}
	for action in actions {
		out << any_str(any_mget(any_map(action), 'title'))
	}
	return out
}

fn action_edits(actions []json2.Any, action_index int, uri string) []json2.Any {
	action := any_map(actions[action_index])
	edit := any_map(any_mget(action, 'edit'))
	changes := any_map(any_mget(edit, 'changes'))
	value := changes[uri] or { json2.Any([]json2.Any{}) }
	if value is []json2.Any {
		return value
	}
	return []
}

fn test_lsp_code_action_add_namespace_alias() {
	dir := temp_test_dir('action-alias')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '@use "tokens.vcss";\n.a { color: tokens.$brand; }\n'
	index := vcss.source_index(src, main)
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(0, 0, 0, 5)),
		index, json2.Any(map[string]json2.Any{}), []string{}, map[string]string{})
	titles := action_titles(actions)
	assert titles.any(it.contains('as tokens'))
	edits := action_edits(actions, 0, path_to_uri(main))
	assert edits.len == 1
	item := any_map(edits[0])
	assert any_str(any_mget(item, 'newText')) == ' as tokens'
}

fn test_lsp_completion_context_helpers() {
	assert in_use_path('@use "')
	assert in_use_path("@forward 'to")
	assert in_use_path('@use ')
	assert !in_use_path('@use "tokens"')
	assert in_use_with('@use "x" with (')
	assert in_use_with('@use "x" with(')
	assert !in_use_with('@use "x" with ($brand: red)')
}

fn test_lsp_completion_use_path_edits_the_quoted_path() {
	dir := temp_test_dir('completion-path-edit')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	text := '@use "to\n'
	uri := path_to_uri(main)
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 8, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	assert items.len == 1
	item := any_map(items[0])
	assert any_str(any_mget(item, 'label')) == 'tokens.vcss'
	edit := any_map(any_mget(item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == '"tokens.vcss";'
	range_ := any_map(any_mget(edit, 'range'))
	start := any_map(any_mget(range_, 'start'))
	assert any_int(any_mget(start, 'character')) == 5
}

fn test_lsp_completion_use_path_replaces_mid_path() {
	dir := temp_test_dir('completion-path-mid')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(main, '') or { panic(err.msg()) }
	uri := path_to_uri(main)
	// The cursor sits after `vc`, in the middle of the old path.
	text := '@use "vcvcss:list";\n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 8, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	item := item_by_label(items, 'vcss:map')
	assert item.len > 0
	edit := any_map(any_mget(item, 'textEdit'))
	// The range covers the whole old path, including both quotes.
	assert any_str(any_mget(edit, 'newText')) == '"vcss:map"'
	range_ := any_map(any_mget(edit, 'range'))
	start := any_map(any_mget(range_, 'start'))
	end := any_map(any_mget(range_, 'end'))
	assert any_int(any_mget(start, 'character')) == 5
	assert any_int(any_mget(end, 'character')) == 18
}

fn test_lsp_completion_replaces_mid_token() {
	uri := 'file:///tmp/vcss-mid-token.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })

	// Variable reference in a value: `$br|and`.
	mut var_exports := map[string]LspExportEntry{}
	var_payload := completion_payload(doc_for('$brand := red;\n.a { color: $brand; }\n', uri), uri,
		1, 15, mut comp, mut var_exports, []string{}, false)
	var_items := json2.decode[[]json2.Any](var_payload) or { panic('invalid completion JSON') }
	var_edit := any_map(any_mget(item_by_label(var_items, '$brand'), 'textEdit'))
	assert any_str(any_mget(var_edit, 'newText')) == '$brand'
	var_range := any_map(any_mget(var_edit, 'range'))
	assert any_int(any_mget(any_map(any_mget(var_range, 'start')), 'character')) == 12
	assert any_int(any_mget(any_map(any_mget(var_range, 'end')), 'character')) == 18

	// Property name in a declaration header: `co|lor`.
	mut prop_exports := map[string]LspExportEntry{}
	prop_payload := completion_payload(doc_for('.a { color: red; }\n', uri), uri, 0, 7, mut comp,
		mut prop_exports, []string{}, false)
	prop_items := json2.decode[[]json2.Any](prop_payload) or { panic('invalid completion JSON') }
	prop_edit := any_map(any_mget(item_by_label(prop_items, 'color'), 'textEdit'))
	assert any_str(any_mget(prop_edit, 'newText')) == 'color'
	prop_range := any_map(any_mget(prop_edit, 'range'))
	assert any_int(any_mget(any_map(any_mget(prop_range, 'start')), 'character')) == 5
	assert any_int(any_mget(any_map(any_mget(prop_range, 'end')), 'character')) == 10

	// Value keyword: `fl|ex`.
	mut val_exports := map[string]LspExportEntry{}
	val_payload := completion_payload(doc_for('.a { display: flex; }\n', uri), uri, 0, 16, mut comp,
		mut val_exports, []string{}, false)
	val_items := json2.decode[[]json2.Any](val_payload) or { panic('invalid completion JSON') }
	val_edit := any_map(any_mget(item_by_label(val_items, 'flex'), 'textEdit'))
	assert any_str(any_mget(val_edit, 'newText')) == 'flex'
	val_range := any_map(any_mget(val_edit, 'range'))
	assert any_int(any_mget(any_map(any_mget(val_range, 'start')), 'character')) == 14
	assert any_int(any_mget(any_map(any_mget(val_range, 'end')), 'character')) == 18

	// A CSS function consumes an existing `(`: `rgb|a(`.
	mut fn_exports := map[string]LspExportEntry{}
	fn_payload := completion_payload(doc_for('.a { color: rgba(0 0 0); }\n', uri), uri, 0, 15,
		mut comp, mut fn_exports, []string{}, false)
	fn_items := json2.decode[[]json2.Any](fn_payload) or { panic('invalid completion JSON') }
	fn_edit := any_map(any_mget(item_by_label(fn_items, 'rgba('), 'textEdit'))
	assert any_str(any_mget(fn_edit, 'newText')) == 'rgba('
	fn_range := any_map(any_mget(fn_edit, 'range'))
	assert any_int(any_mget(any_map(any_mget(fn_range, 'start')), 'character')) == 12
	assert any_int(any_mget(any_map(any_mget(fn_range, 'end')), 'character')) == 17

	// With snippets enabled the existing call is kept, not replaced by a second
	// `)`, so only the plain call opening is inserted.
	mut snip_exports := map[string]LspExportEntry{}
	snip_payload := completion_payload(doc_for('.a { color: rgba(0 0 0); }\n', uri), uri, 0, 15,
		mut comp, mut snip_exports, []string{}, true)
	snip_items := json2.decode[[]json2.Any](snip_payload) or { panic('invalid completion JSON') }
	snip_edit := any_map(any_mget(item_by_label(snip_items, 'rgba('), 'textEdit'))
	assert any_str(any_mget(snip_edit, 'newText')) == 'rgba('

	// The same when the cursor is just before `(`: `rgb|(`.
	mut before_exports := map[string]LspExportEntry{}
	before_payload := completion_payload(doc_for('.a { color: rgb(0 0 0); }\n', uri), uri, 0, 15,
		mut comp, mut before_exports, []string{}, false)
	before_items := json2.decode[[]json2.Any](before_payload) or {
		panic('invalid completion JSON')
	}
	before_edit := any_map(any_mget(item_by_label(before_items, 'rgb('), 'textEdit'))
	assert any_str(any_mget(before_edit, 'newText')) == 'rgb('
	before_range := any_map(any_mget(before_edit, 'range'))
	assert any_int(any_mget(any_map(any_mget(before_range, 'start')), 'character')) == 12
	assert any_int(any_mget(any_map(any_mget(before_range, 'end')), 'character')) == 16

	// The space after a property colon survives the existing-call shortcut.
	mut space_exports := map[string]LspExportEntry{}
	space_payload := completion_payload(doc_for('.a { color:rgba(0 0 0); }\n', uri), uri, 0, 14,
		mut comp, mut space_exports, []string{}, true)
	space_items := json2.decode[[]json2.Any](space_payload) or { panic('invalid completion JSON') }
	space_edit := any_map(any_mget(item_by_label(space_items, 'rgba('), 'textEdit'))
	assert any_str(any_mget(space_edit, 'newText')) == ' rgba('
	space_range := any_map(any_mget(space_edit, 'range'))
	assert any_int(any_mget(any_map(any_mget(space_range, 'start')), 'character')) == 11
	assert any_int(any_mget(any_map(any_mget(space_range, 'end')), 'character')) == 16
}

fn test_lsp_completion_use_path_without_quote_inserts_quoted_path() {
	dir := temp_test_dir('completion-path-insert')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	doc := doc_for('@use ', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 5, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut local := []json2.Any{}
	for it in items {
		if any_str(any_mget(any_map(it), 'detail')) == 'vcss module' {
			local << it
		}
	}
	assert local.len == 1
	item := any_map(local[0])
	assert any_str(any_mget(item, 'insertText')) == '"tokens.vcss";'
}

fn test_lsp_completion_use_path_offers_builtin_modules() {
	dir := temp_test_dir('completion-path-builtin')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'variables.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	doc := doc_for('@use "v\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 7, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut labels := []string{}
	mut builtin_labels := []string{}
	for it in items {
		item := any_map(it)
		label := any_str(any_mget(item, 'label'))
		labels << label
		if any_str(any_mget(item, 'detail')) == 'vcss builtin module' {
			builtin_labels << label
		}
	}
	mut expected := vcss.builtin_modules()
	expected.sort()
	assert builtin_labels == expected
	assert 'variables.vcss' in labels
	// Local entries win over built-ins, and their `sortText` keeps that order
	// even when the client re-sorts.
	assert labels[0] == 'variables.vcss'
	assert labels[labels.len - 1] == builtin_labels[builtin_labels.len - 1]
	local_item := any_map(items[0])
	assert any_str(any_mget(local_item, 'sortText')) == '1variables.vcss'
	mut builtin_item := map[string]json2.Any{}
	for it in items {
		item := any_map(it)
		if any_str(any_mget(item, 'label')) == 'vcss:list' {
			builtin_item = item.clone()
		}
	}
	assert any_str(any_mget(builtin_item, 'sortText')) == '2vcss:list'
	edit := any_map(any_mget(builtin_item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == '"vcss:list";'
	range_ := any_map(any_mget(edit, 'range'))
	start := any_map(any_mget(range_, 'start'))
	assert any_int(any_mget(start, 'character')) == 5
}

fn test_lsp_completion_use_path_filters_builtin_modules_by_prefix() {
	dir := temp_test_dir('completion-path-builtin-prefix')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	uri := path_to_uri(main)
	// A directory prefix must not match the flat `vcss:*` namespace.
	for text in ['@use "vcss:m\n', '@use "sub/v\n'] {
		doc := doc_for(text, uri)
		mut prov := vcss.new_disk_provider()
		mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
		mut exports := map[string]LspExportEntry{}
		cursor := text.len - 1
		payload := completion_payload(doc, uri, 0, cursor, mut comp, mut exports, []string{}, false)
		items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
		mut builtin_labels := []string{}
		for it in items {
			item := any_map(it)
			if any_str(any_mget(item, 'detail')) == 'vcss builtin module' {
				builtin_labels << any_str(any_mget(item, 'label'))
			}
		}
		if text.starts_with('@use "vcss:m') {
			assert builtin_labels == ['vcss:map']
		} else {
			assert builtin_labels.len == 0
		}
	}
}

fn test_lsp_completion_use_path_offers_matching_files_and_directories() {
	dir := temp_test_dir('completion-path-local-prefix')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'variables.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	os.mkdir_all(os.join_path(dir, 'vendor'), os.MkdirParams{}) or { panic(err.msg()) }
	os.mkdir_all(os.join_path(dir, 'parts'), os.MkdirParams{}) or { panic(err.msg()) }
	os.mkdir_all(os.join_path(dir, '.cache'), os.MkdirParams{}) or { panic(err.msg()) }
	uri := path_to_uri(main)
	doc := doc_for('@use "v\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 7, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut local := []string{}
	for it in items {
		item := any_map(it)
		if any_str(any_mget(item, 'detail')) in ['vcss module', 'vcss directory'] {
			local << any_str(any_mget(item, 'label'))
		}
	}
	// Only entries starting with the typed prefix; hidden directories are not
	// offered until a `.` is typed. Directories come before files.
	assert local == ['vendor/', 'variables.vcss']
	assert any_str(any_mget(any_map(items[0]), 'sortText')) == '0vendor/'
}

fn test_lsp_completion_use_path_directory_keeps_cursor_inside_quotes() {
	dir := temp_test_dir('completion-path-dir-descend')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.mkdir_all(os.join_path(dir, 'vendor'), os.MkdirParams{}) or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'vendor', 'vars.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	// The editor auto-closed the quote: the cursor sits before the final `"`.
	doc := doc_for('@use "v"\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 7, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut dir_item := map[string]json2.Any{}
	for it in items {
		item := any_map(it)
		if any_str(any_mget(item, 'detail')) == 'vcss directory' {
			dir_item = item.clone()
		}
	}
	assert any_str(any_mget(dir_item, 'label')) == 'vendor/'
	assert any_str(any_mget(dir_item, 'filterText')) == 'vendor'
	assert any_int(any_mget(dir_item, 'kind')) == 19
	assert any_str(any_mget(dir_item, 'sortText')) == '0vendor/'
	edit := any_map(any_mget(dir_item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == '"vendor/'
	range_ := any_map(any_mget(edit, 'range'))
	end := any_map(any_mget(range_, 'end'))
	assert any_int(any_mget(end, 'character')) == 7

	// Descending into the directory lists its modules.
	doc2 := doc_for('@use "vendor/\n', uri)
	payload2 := completion_payload(doc2, uri, 0, 13, mut comp, mut exports, []string{}, false)
	items2 := json2.decode[[]json2.Any](payload2) or { panic('invalid completion JSON') }
	mut labels2 := []string{}
	for it in items2 {
		labels2 << any_str(any_mget(any_map(it), 'label'))
	}
	assert labels2 == ['vendor/vars.vcss']
	edit2 := any_map(any_mget(any_map(items2[0]), 'textEdit'))
	assert any_str(any_mget(edit2, 'newText')) == '"vendor/vars.vcss";'
}

fn test_lsp_completion_use_path_keeps_following_clause() {
	dir := temp_test_dir('completion-path-clause')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	for src in ['@use "to" as t\n'] {
		doc := doc_for(src, uri)
		mut prov := vcss.new_disk_provider()
		mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
		mut exports := map[string]LspExportEntry{}
		quote := src.index('"') or { panic('no quote') }
		payload := completion_payload(doc, uri, 0, quote + 3, mut comp, mut exports, []string{}, false)
		items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
		mut found := false
		for it in items {
			item := any_map(it)
			if any_str(any_mget(item, 'label')) == 'tokens.vcss' {
				found = true
				edit := any_map(any_mget(item, 'textEdit'))
				assert any_str(any_mget(edit, 'newText')) == '"tokens.vcss"'
			}
		}
		assert found
	}
}

fn test_lsp_completion_use_path_needs_semicolon() {
	assert use_path_needs_semicolon('')
	assert use_path_needs_semicolon(' ')
	assert !use_path_needs_semicolon(';')
	assert !use_path_needs_semicolon('with (')
	assert !use_path_needs_semicolon('as t')
}

fn test_lsp_definition_follows_use_and_forward_paths() {
	dir := temp_test_dir('definition-path')
	defer {
		remove_test_dir(dir)
	}
	base := os.join_path(dir, 'base.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(base, '$brand := red;\n') or { panic(err.msg()) }
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	uri := path_to_uri(main)
	for src in ['@use "base.vcss";\n', "@use 'base.vcss';\n", '@forward "base.vcss";\n'] {
		quote := src.index('"') or { src.index("'") or { panic('no quote') } }
		// Cursor anywhere inside the quoted path resolves to the module file.
		for offset in [1, 5, 9] {
			loc := definition_at(src, uri, 0, quote + offset, mut comp) or {
				panic('no definition for ${src.trim_space()} at ${quote + offset}')
			}
			assert any_str(any_mget(loc, 'uri')).ends_with('base.vcss')
		}
		// Past the closing quote the path no longer matches.
		assert definition_at(src, uri, 0, quote + 11, mut comp) == none
	}
	// Built-in modules have no file to jump to.
	assert definition_at('@use "vcss:list";\n', uri, 0, 10, mut comp) == none
	// Outside the path nothing is resolved.
	assert definition_at('@use "base.vcss";\n', uri, 0, 2, mut comp) == none
}

fn test_lsp_definition_on_namespace_opens_module() {
	dir := temp_test_dir('definition-namespace')
	defer {
		remove_test_dir(dir)
	}
	base := os.join_path(dir, 'base.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(base, '$brand := red;\n') or { panic(err.msg()) }
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	uri := path_to_uri(main)
	text := '@use "base.vcss";\n.a { color: #{$base.$brand}; }\n'
	col := text.split_into_lines()[1].index('$base') or { panic('no namespace') }
	loc := definition_at(text, uri, 1, col + 1, mut comp) or { panic('no module definition') }
	assert any_str(any_mget(loc, 'uri')).ends_with('base.vcss')
	range_ := any_map(any_mget(loc, 'range'))
	start := any_map(any_mget(range_, 'start'))
	assert any_int(any_mget(start, 'line')) == 0
	assert any_int(any_mget(start, 'character')) == 0
}

fn test_lsp_completion_orders_general_items_by_group() {
	dir := temp_test_dir('completion-sort')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '$brand := red;\n@mixin primary($c) { color: $c; }\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	text := '@use "lib.vcss";\n$local := 1;\n@mixin mine() { x: y; }\n.a {\n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	// The cursor is at the start of a statement inside `.a`: directives that are
	// valid there and CSS properties are offered, but top-level directives are
	// not.
	payload := completion_payload(doc, uri, 4, 0, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut by_group := map[string][]string{}
	for it in items {
		item := any_map(it)
		sort_text := any_str(any_mget(item, 'sortText'))
		assert sort_text != ''
		by_group[sort_text[..1]] << any_str(any_mget(item, 'label'))
	}
	// 0 directives and properties, 1 namespaces and members, 2 mixins,
	// 3 variables.
	assert '@use' !in by_group['0']
	assert '@content' !in by_group['0']
	assert '@include' in by_group['0']
	assert 'color' in by_group['0']
	assert 'lib.' in by_group['1']
	assert 'lib.$brand' in by_group['1']
	assert '@include lib.primary' in by_group['1']
	assert '@include mine' in by_group['2']
	assert '$local' in by_group['3']
}

fn test_lsp_completion_namespace_member_replaces_qualified_prefix() {
	dir := temp_test_dir('completion-ns-prefix')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '$brand := red;\n@mixin primary($c) { color: $c; }\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	text := '@use "lib.vcss";\n.a { color: lib.$br'
	lines := text.split_into_lines()
	character := lines[1].len
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 1, character, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	item := item_by_label(items, 'lib.$brand')
	assert item.len > 0
	edit := any_map(any_mget(item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == 'lib.$brand'
	range_ := any_map(any_mget(edit, 'range'))
	start := any_map(any_mget(range_, 'start'))
	end := any_map(any_mget(range_, 'end'))
	assert any_int(any_mget(start, 'character')) == (lines[1].index('lib.$br') or { panic('no prefix') })
	assert any_int(any_mget(end, 'character')) == character
}

fn test_lsp_completion_namespace_and_mixin_replace_qualified_prefix() {
	dir := temp_test_dir('completion-ns-edit')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '$brand := red;\n@mixin primary($c) { color: $c; }\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	// `lib.` -> only module members: no directives, no local symbols and no
	// bare `lib.` namespace item.
	text := '@use "lib.vcss";\nlib.'
	doc := doc_for(text, uri)
	payload := completion_payload(doc, uri, 1, 4, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	item := item_by_label(items, 'lib.$brand')
	assert item.len > 0
	edit := any_map(any_mget(item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == 'lib.$brand'
	range_ := any_map(any_mget(edit, 'range'))
	assert any_int(any_mget(any_map(any_mget(range_, 'start')), 'character')) == 0
	assert any_int(any_mget(any_map(any_mget(range_, 'end')), 'character')) == 4
	assert item_by_label(items, 'lib.').len == 0
	assert item_by_label(items, '@use').len == 0
	for it in items {
		label := any_str(any_mget(any_map(it), 'label'))
		assert label.starts_with('lib.') || label.starts_with('@include lib.')
	}
	// `@include lib.pr` -> `@include lib.primary`
	text2 := '@use "lib.vcss";\n.a { @include lib.pr'
	lines2 := text2.split_into_lines()
	character2 := lines2[1].len
	doc2 := doc_for(text2, uri)
	payload2 := completion_payload(doc2, uri, 1, character2, mut comp, mut exports, []string{}, false)
	items2 := json2.decode[[]json2.Any](payload2) or { panic('invalid completion JSON') }
	item2 := item_by_label(items2, '@include lib.primary')
	assert item2.len > 0
	edit2 := any_map(any_mget(item2, 'textEdit'))
	assert any_str(any_mget(edit2, 'newText')) == '@include lib.primary'
	range2 := any_map(any_mget(edit2, 'range'))
	assert any_int(any_mget(any_map(any_mget(range2, 'start')), 'character')) == (lines2[1].index('@include') or { panic('no include') })
	assert any_int(any_mget(any_map(any_mget(range2, 'end')), 'character')) == character2
}

fn test_lsp_reads_project_config_lint_defaults() {
	dir := os.join_path(os.temp_dir(), 'vcss-lsp-config-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, '.vcss.json5'), '{
		lint: { rules: ["important"], ignore: ["empty-rule"] }
	}') or { panic(err.msg()) }
	mut docs := map[string]string{}
	mut versions := map[string]int{}
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	mut config := ServerConfig{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	msg := RpcIn{
		id:     json2.Any(1)
		method: 'initialize'
		params: json2.Any(map[string]json2.Any{
			'capabilities': map[string]json2.Any{}
			'rootUri':      path_to_uri(dir)
		})
	}
	assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled, mut config,
		tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	project := config.project_for_uri(roots, os.join_path(dir, 'a.vcss'))
	assert project.lint.rules == ['important']
	assert project.lint.ignore == ['empty-rule']
	settings := config.lint_settings_for_uri(roots, os.join_path(dir, 'a.vcss'))
	assert settings.enabled
	assert settings.rules == ['important']
	assert settings.ignore == ['empty-rule']
}

fn test_lsp_snippet_support_is_negotiated() {
	mut docs := map[string]string{}
	mut versions := map[string]int{}
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	mut config := ServerConfig{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	msg := RpcIn{
		id:     json2.Any(1)
		method: 'initialize'
		params: json2.Any(map[string]json2.Any{
			'capabilities': map[string]json2.Any{
				'textDocument': map[string]json2.Any{
					'completion': map[string]json2.Any{
						'completionItem': map[string]json2.Any{
							'snippetSupport': true
						}
					}
				}
			}
		})
	}
	assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled, mut config,
		tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	assert config.snippets
	assert !config.dynamic_file_watchers
	// The flag travels with the completion task.
	completion := RpcIn{
		id:     json2.Any(2)
		method: 'textDocument/completion'
		params: json2.Any(map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri': 'file:///tmp/a.vcss'
			}
			'position':     map[string]json2.Any{
				'line':      0
				'character': 0
			}
		})
	}
	assert !handle_lsp_message(completion, mut docs, mut versions, mut roots, mut cancelled,
		mut config, tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	task := <-tasks
	assert task.snippets
}

fn test_lsp_capabilities_advertise_utf16_and_incremental_sync() {
	mut docs := map[string]string{}
	mut versions := map[string]int{}
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	mut config := ServerConfig{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	msg := RpcIn{
		id:     json2.Any(1)
		method: 'initialize'
		params: json2.Any(map[string]json2.Any{
			'capabilities': map[string]json2.Any{
				'workspace': map[string]json2.Any{
					'didChangeWatchedFiles': map[string]json2.Any{
						'dynamicRegistration': true
					}
				}
			}
		})
	}
	assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled, mut config,
		tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	assert config.dynamic_file_watchers
}

fn test_lsp_file_watcher_registration_is_valid_json() {
	params := file_watcher_registration_params()
	decoded := json2.decode[json2.Any](params) or { panic('invalid registration JSON') }
	root := any_map(decoded)
	registrations := any_mget(root, 'registrations')
	assert registrations is []json2.Any
	if registrations is []json2.Any {
		assert registrations.len == 1
		registration := any_map(registrations[0])
		assert any_str(any_mget(registration, 'id')) == 'vcss-file-watch'
		assert any_str(any_mget(registration, 'method')) == 'workspace/didChangeWatchedFiles'
		options := any_map(any_mget(registration, 'registerOptions'))
		watchers := any_mget(options, 'watchers')
		assert watchers is []json2.Any
		if watchers is []json2.Any {
			assert watchers.len == 4
			mut globs := []string{}
			for watcher in watchers {
				globs << any_str(any_mget(any_map(watcher), 'globPattern'))
			}
			assert '**/*.vcss' in globs
			assert '**/*.css' in globs
			assert '**/.vcss.json5' in globs
			assert '**/vcss-lint-baseline.json' in globs
		}
	}
}

fn test_lsp_did_save_revalidates_the_buffer() {
	uri := 'file:///tmp/vcss-did-save.vcss'
	mut docs := map[string]string{}
	docs[uri] = '.a { x: y; }\n'
	mut versions := map[string]int{}
	versions[uri] = 3
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	mut config := ServerConfig{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	msg := RpcIn{
		method: 'textDocument/didSave'
		params: json2.Any(map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri': uri
			}
		})
	}
	assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled, mut config,
		tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	task := <-tasks
	assert task.kind == .diagnostics
	assert task.text == '.a { x: y; }\n'
	assert task.version == 3
}

fn test_lsp_completion_documents_local_symbols_inline() {
	uri := 'file:///tmp/vcss-completion-local-docs.vcss'
	text := '// Brand colour\n$brand := red;\n// Draws the button\n@mixin button($c) { color: $c; }\n.a {\n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 5, 0, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	variable := item_by_label(items, '$brand')
	assert variable.len > 0
	assert any_str(any_mget(any_map(any_mget(variable, 'documentation')), 'value')).contains('Brand colour')
	mixin := item_by_label(items, '@include button')
	assert mixin.len > 0
	mixin_docs := any_str(any_mget(any_map(any_mget(mixin, 'documentation')), 'value'))
	assert mixin_docs.contains('Draws the button')
	assert mixin_docs.contains('button($c)')
	// Local symbols need no resolve round trip.
	assert 'data' !in variable
}

fn test_lsp_completion_resolve_documents_module_variables() {
	dir := temp_test_dir('completion-resolve-var')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '// Brand colour\n$brand := red;\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	text := '@use "lib.vcss";\n.a { x: \n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 1, 8, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	item := item_by_label(items, 'lib.$brand')
	assert item.len > 0
	// The item itself stays cheap: only resolve data, no documentation.
	assert 'documentation' !in item
	data := any_map(any_mget(item, 'data'))
	assert any_str(any_mget(data, 'name')) == 'brand'
	assert any_str(any_mget(data, 'kind')) == 'variable'
	resolved := any_map(json2.decode[json2.Any](completion_resolve_payload(json2.encode(item), mut comp)) or {
		panic('invalid resolved JSON')
	})
	docs := any_map(any_mget(resolved, 'documentation'))
	assert any_str(any_mget(docs, 'kind')) == 'markdown'
	value := any_str(any_mget(docs, 'value'))
	assert value.contains('Brand colour')
	assert value.contains('$brand')
	// The label survives the round trip.
	assert any_str(any_mget(resolved, 'label')) == 'lib.$brand'
}

fn test_lsp_completion_resolve_documents_builtin_functions() {
	uri := 'file:///tmp/vcss-resolve-builtin.vcss'
	text := '@use "vcss:list";\n.a { x: \n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 1, 8, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	item := item_by_label(items, 'list.get(')
	assert item.len > 0
	resolved := any_map(json2.decode[json2.Any](completion_resolve_payload(json2.encode(item), mut comp)) or {
		panic('invalid resolved JSON')
	})
	value := any_str(any_mget(any_map(any_mget(resolved, 'documentation')), 'value'))
	assert value.contains('get($list, $index, $default)')
	assert value.contains('vcss:list')
}

fn test_lsp_completion_resolve_leaves_plain_items_alone() {
	uri := 'file:///tmp/vcss-resolve-plain.vcss'
	text := '@mixin m() { x: y; }\n.a {\n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 2, 0, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	directive := item_by_label(items, '@include')
	assert directive.len > 0
	assert 'data' !in directive
	// No data means nothing to resolve: the item is returned unchanged.
	encoded := json2.encode(directive)
	assert completion_resolve_payload(encoded, mut comp) == encoded
}

fn test_lsp_completion_resolve_task_has_no_document() {
	uri := 'file:///tmp/vcss-resolve-task.vcss'
	mut docs := map[string]string{}
	mut versions := map[string]int{}
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	mut config := ServerConfig{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	msg := RpcIn{
		id:     json2.Any(5)
		method: 'completionItem/resolve'
		params: json2.Any(map[string]json2.Any{
			'label': 'list.get('
			'data':  map[string]json2.Any{
				'path': 'vcss:list'
				'name': 'get'
				'kind': 'function'
			}
		})
	}
	assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled, mut config,
		tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	task := <-tasks
	assert task.kind == .completion_resolve
	assert task.uri == ''
	assert task.item.contains('vcss:list')
}

fn test_lsp_completion_mixin_snippets() {
	dir := temp_test_dir('completion-snippets')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '@mixin primary($c, $w: 1px) { color: $c; }\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	text := '@use "lib.vcss";\n@mixin mine($a) { x: $a; }\n.a {\n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 3, 0, mut comp, mut exports, []string{}, true)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	local := item_by_label(items, '@include mine')
	assert local.len > 0
	assert any_int(any_mget(local, 'insertTextFormat')) == 2
	assert any_str(any_mget(local, 'insertText')) == '@include mine(\${1:a})'
	module := item_by_label(items, '@include lib.primary')
	assert module.len > 0
	assert any_str(any_mget(module, 'insertText')) == '@include lib.primary(\${1})'
	// Without snippet support the items stay plain text.
	payload_plain := completion_payload(doc, uri, 3, 0, mut comp, mut exports, []string{}, false)
	plain := json2.decode[[]json2.Any](payload_plain) or { panic('invalid completion JSON') }
	for it in plain {
		item := any_map(it)
		if any_str(any_mget(item, 'label')) == '@include mine' {
			assert 'insertTextFormat' !in item
			assert 'insertText' !in item
		}
	}
}

fn test_lsp_completion_named_mixin_arguments() {
	dir := temp_test_dir('completion-named-args')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '@mixin primary($c, $w: 1px) { color: $c; }\n') or { panic(err.msg()) }
	text := '@use "lib.vcss";\n@mixin mine($a, $b: 2) {}\n.a { @include mine() }\n.b { @include lib.primary() }\n'
	uri := path_to_uri(main)
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	line_local := '.a { @include mine() }'
	local_col := line_local.index('(') or { panic('missing (') } + 1
	payload := completion_payload(doc, uri, 2, local_col, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	assert item_by_label(items, '$a').len > 0
	assert item_by_label(items, '$b').len > 0
	assert any_str(any_mget(item_by_label(items, '$b'), 'insertText')) == '$b: '
	line_module := '.b { @include lib.primary() }'
	module_col := line_module.index('(') or { panic('missing (') } + 1
	payload2 := completion_payload(doc, uri, 3, module_col, mut comp, mut exports, []string{}, false)
	items2 := json2.decode[[]json2.Any](payload2) or { panic('invalid completion JSON') }
	assert item_by_label(items2, '$c').len > 0
	assert item_by_label(items2, '$w').len > 0
}

fn test_lsp_completion_function_and_mixin_directive_snippets() {
	uri := 'file:///tmp/vcss-snippets.vcss'
	text := '@use "vcss:list";\n.a { x: \n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 1, 8, mut comp, mut exports, []string{}, true)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	func_item := item_by_label(items, 'list.get(')
	assert func_item.len > 0
	assert any_str(any_mget(func_item, 'insertText')) == 'list.get(\${1})'
	assert any_int(any_mget(func_item, 'insertTextFormat')) == 2
	// Directives are offered at the start of a statement, not in a value.
	// `@mixin` is top-level only, so use the module root here.
	doc2 := doc_for('@use "vcss:list";\n', uri)
	payload2 := completion_payload(doc2, uri, 1, 0, mut comp, mut exports, []string{}, true)
	items2 := json2.decode[[]json2.Any](payload2) or { panic('invalid completion JSON') }
	directive := item_by_label(items2, '@mixin')
	assert directive.len > 0
	assert any_str(any_mget(directive, 'insertText')) == '@mixin \${1:name}(\${2:\$arg}) { \$0 }'
}

fn test_lsp_completion_context_offers_only_directives_after_at() {
	uri := 'file:///tmp/vcss-ctx-directive.vcss'
	doc := doc_for('.a {\n  @m\n}\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 4, mut comp, false)
	// `@mixin` is top-level only; inside a rule the other directives apply.
	assert '@mixin' !in labels
	assert '@include' in labels
	assert '@use' !in labels
	assert '@content' !in labels
	for label in labels {
		assert label.starts_with('@')
	}
	// At the module root the definition directives are valid.
	top := doc_for('@m\n', uri)
	top_labels := completion_labels(top, uri, 0, 2, mut comp, false)
	assert '@mixin' in top_labels
	assert '@use' in top_labels
	assert '@content' !in top_labels
}

fn test_lsp_completion_context_offers_only_variables_after_dollar() {
	uri := 'file:///tmp/vcss-ctx-variable.vcss'
	doc := doc_for('$brand := red;\n.a { color: $b }\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 14, mut comp, false)
	assert '$brand' in labels
	assert '@use' !in labels
	assert '@include mine' !in labels
}

fn test_lsp_completion_context_offers_only_mixins_after_include() {
	dir := temp_test_dir('ctx-include')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '@mixin primary($c) { color: $c; }\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	doc := doc_for('@use "lib.vcss";\n@mixin mine() {}\n@include \n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 2, 9, mut comp, false)
	assert '@include mine' in labels
	assert '@include lib.primary' in labels
	assert '@use' !in labels
	for label in labels {
		assert label.starts_with('@include') || label == 'lib.'
	}
}

fn test_lsp_completion_context_include_namespace_offers_mixins_only() {
	dir := temp_test_dir('ctx-include-ns')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '$brand := red;\n@mixin primary($c) { color: $c; }\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	doc := doc_for('@use "lib.vcss";\n@include lib.\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 13, mut comp, false)
	assert '@include lib.primary' in labels
	assert 'lib.$brand' !in labels
	assert 'lib.' !in labels
}

fn test_lsp_completion_context_value_offers_expressions_only() {
	dir := temp_test_dir('ctx-value')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '$brand := red;\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	doc := doc_for('@use "lib.vcss";\n@use "vcss:list";\n$local := 1;\n.a { color: \n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 3, 12, mut comp, false)
	assert '$local' in labels
	assert 'lib.$brand' in labels
	assert 'list.get(' in labels
	assert '@use' !in labels
	assert 'lib.' !in labels
	assert '@include lib.primary' !in labels
}

fn test_lsp_completion_context_selector_offers_variables_only() {
	dir := temp_test_dir('ctx-selector')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '$brand := red;\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	doc := doc_for('@use "lib.vcss";\n$local := 1;\n.lib-\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 2, 5, mut comp, false)
	assert '$local' in labels
	assert 'lib.$brand' !in labels
	assert '@use' !in labels
}

fn test_lsp_completion_context_interpolation_offers_expressions() {
	dir := temp_test_dir('ctx-interp')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '$brand := red;\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	doc := doc_for('@use "lib.vcss";\n.a-#{\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 5, mut comp, false)
	assert 'lib.$brand' in labels
	assert '@use' !in labels
}

fn test_lsp_completion_context_at_rule_prelude_offers_expressions() {
	uri := 'file:///tmp/vcss-ctx-media.vcss'
	doc := doc_for('$gap := 8px;\n@media (min-width: \n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 19, mut comp, false)
	assert '$gap' in labels
	assert '@use' !in labels
}

fn test_lsp_completion_context_user_defined_names_are_not_offered() {
	uri := 'file:///tmp/vcss-ctx-none.vcss'
	doc := doc_for('@mixin \n@each $x \n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	assert completion_labels(doc, uri, 0, 7, mut comp, false) == []
	assert completion_labels(doc, uri, 1, 9, mut comp, false) == []
}

fn test_lsp_completion_string_offers_interpolation_snippet() {
	uri := 'file:///tmp/vcss-ctx-string.vcss'
	doc := doc_for('.a { content: "x" }\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 16, mut comp, mut exports, []string{}, true)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	assert items.len == 1
	item := any_map(items[0])
	assert any_str(any_mget(item, 'label')) == '#{}'
	assert any_str(any_mget(item, 'insertText')) == '#{\${1}}'
	assert any_int(any_mget(item, 'insertTextFormat')) == 2
	// Without snippets the braces are inserted as plain text.
	payload_plain := completion_payload(doc, uri, 0, 16, mut comp, mut exports, []string{}, false)
	plain := json2.decode[[]json2.Any](payload_plain) or { panic('invalid completion JSON') }
	assert any_str(any_mget(any_map(plain[0]), 'insertText')) == '#{}'
}

fn test_lsp_completion_trigger_characters_include_path_syntax() {
	assert lsp_completion_triggers().contains('/')
	assert lsp_completion_triggers().contains('"')
	assert lsp_completion_triggers().contains(':')
}

fn test_lsp_completion_use_path_consumes_auto_closed_quote() {
	dir := temp_test_dir('completion-path-autoclose')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	// The editor auto-closed the quote: the cursor sits before the final `"`.
	doc := doc_for('@use "t"\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 7, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	assert items.len == 1
	edit := any_map(any_mget(any_map(items[0]), 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == '"tokens.vcss";'
	range_ := any_map(any_mget(edit, 'range'))
	start := any_map(any_mget(range_, 'start'))
	end := any_map(any_mget(range_, 'end'))
	assert any_int(any_mget(start, 'character')) == 5
	assert any_int(any_mget(end, 'character')) == 8
}

fn test_lsp_completion_replaces_typed_directive_sigil() {
	uri := 'file:///tmp/vcss-lsp-at.vcss'
	doc := doc_for('@', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 1, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut use_item := map[string]json2.Any{}
	for item in items {
		m := any_map(item)
		if any_str(any_mget(m, 'label')) == '@use' {
			use_item = m.clone()
		}
	}
	assert use_item.len > 0
	edit := any_map(any_mget(use_item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == '@use'
	start := any_map(any_mget(any_map(any_mget(edit, 'range')), 'start'))
	assert any_int(any_mget(start, 'character')) == 0
}

fn test_lsp_completion_ignores_plain_comments() {
	uri := 'file:///tmp/vcss-lsp-comment.vcss'
	doc := doc_for('// hello', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 8, mut comp, mut exports, []string{}, false)
	assert payload == '[]'
}

fn test_directive_insert_line_after_multiline_use_and_charset() {
	src := '@use "x.vcss" with (\n\t$brand: red\n);\n.a { x: y; }\n'
	assert directive_insert_line(vcss.source_index(src, 'a.vcss'), src) == 3
	charset := '@charset "UTF-8";\n.a { x: y; }\n'
	assert directive_insert_line(vcss.source_index(charset, 'a.vcss'), charset) == 1
}

fn test_watched_file_invalidation_refreshes_module_cache() {
	dir := temp_test_dir('watched-invalidate')
	defer { remove_test_dir(dir) }
	lib := os.join_path(dir, 'lib.vcss')
	app := os.join_path(dir, 'app.vcss')
	app_text := '@use "lib.vcss";\n.a { color: lib.$brand; }\n'
	os.write_file(lib, '$brand := red;\n') or { panic(err.msg()) }
	os.write_file(app, app_text) or { panic(err.msg()) }
	mut overlay := vcss.new_overlay(vcss.cached_provider(vcss.new_disk_provider()))
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(overlay) })
	mut cache := map[string]LspExportEntry{}
	mut doc_cache := new_document_cache()
	mut results := chan LspResult{cap: 4}
	process_task(LspTask{
		kind:    .diagnostics
		uri:     path_to_uri(app)
		version: 1
		text:    app_text
	}, mut comp, mut overlay, mut cache, mut doc_cache, results)
	first := (<-results).payload
	assert !first.contains('error'), first
	os.write_file(lib, '$brand := blue;\n') or { panic(err.msg()) }
	process_task(LspTask{
		kind:  .invalidate
		paths: [lib]
	}, mut comp, mut overlay, mut cache, mut doc_cache, results)
	process_task(LspTask{
		kind:    .diagnostics
		uri:     path_to_uri(app)
		version: 2
		text:    app_text
	}, mut comp, mut overlay, mut cache, mut doc_cache, results)
	second := (<-results).payload
	assert !second.contains('error'), second
	compiled := comp.compile_file(app) or { panic(err.msg()) }
	assert compiled.css.contains('blue')
}

fn test_lsp_position_is_code_uses_mask() {
	doc := doc_for('.a { color: red; // note\n}\n', 'file:///x.vcss')
	assert position_is_code(doc, 0, 0)
	assert !position_is_code(doc, 0, 20)
	doc2 := doc_for('.a { content: "x"; }\n', 'file:///x.vcss')
	assert !position_is_code(doc2, 0, 15)
	assert position_is_code(doc2, 0, 4)
}

fn test_lsp_completion_use_path_supports_parent_dir() {
	dir := temp_test_dir('completion-path-parent')
	defer {
		remove_test_dir(dir)
	}
	sub := os.join_path(dir, 'sub')
	os.mkdir_all(sub, os.MkdirParams{}) or { panic(err.msg()) }
	main := os.join_path(sub, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	doc := doc_for('@use "../to\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 11, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	assert items.len == 1
	item := any_map(items[0])
	assert any_str(any_mget(item, 'label')) == '../tokens.vcss'
	assert any_str(any_mget(item, 'filterText')) == 'tokens.vcss'
	edit := any_map(any_mget(item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == '"../tokens.vcss";'

	// `..` without a trailing slash already lists the parent directory, so the
	// user can keep typing `/` to descend.
	items2 := use_path_local_items(use_path_items_for('@use "..\n', uri, 0, 8, []string{}))
	mut labels := []string{}
	for it in items2 {
		labels << any_str(any_mget(it, 'label'))
	}
	assert labels == ['../sub/', '../tokens.vcss']
}

// use_path_items_for runs an `@use` path completion request against the given
// workspace roots and returns the decoded items.
fn use_path_items_for(text string, uri string, line int, character int, roots []string) []json2.Any {
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc_for(text, uri), uri, line, character, mut comp, mut exports,
		roots, false)
	return json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
}

// use_path_local_items keeps the document-relative items, dropping built-in
// `vcss:` modules.
fn use_path_local_items(items []json2.Any) []map[string]json2.Any {
	mut out := []map[string]json2.Any{}
	for it in items {
		item := any_map(it)
		if any_str(any_mget(item, 'detail')) in ['vcss module', 'vcss directory'] {
			out << item.clone()
		}
	}
	return out
}

fn test_lsp_completion_use_path_offers_root_modules_relative_to_file() {
	dir := temp_test_dir('completion-path-root-relative')
	defer {
		remove_test_dir(dir)
	}
	sub := os.join_path(dir, 'sub')
	os.mkdir_all(sub, os.MkdirParams{}) or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or { panic(err.msg()) }
	os.mkdir_all(os.join_path(dir, 'parts'), os.MkdirParams{}) or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'parts', 'vars.vcss'), '$gap := 1px;\n') or {
		panic(err.msg())
	}
	main := os.join_path(sub, 'main.vcss')
	os.write_file(main, '') or { panic(err.msg()) }
	uri := path_to_uri(main)

	// `@use` resolves relative to the importing file, so a module that lives in
	// the workspace root must be offered as `../tokens.vcss`, not `tokens.vcss`.
	// An empty prefix browses the document directory only: the workspace root
	// is a search convenience and must not surface as `../<root-dir>/` here.
	items := use_path_local_items(use_path_items_for('@use "\n', uri, 0, 6, [dir]))
	assert items.len == 0

	// Once a name prefix is typed, root modules join the list, anchored relative
	// to the importing file.
	items2 := use_path_local_items(use_path_items_for('@use "to\n', uri, 0, 8, [dir]))
	assert items2.len == 1
	assert any_str(any_mget(items2[0], 'label')) == '../tokens.vcss'
	assert any_str(any_mget(items2[0], 'filterText')) == 'tokens.vcss'
	edit := any_map(any_mget(items2[0], 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == '"../tokens.vcss";'

	// Descending into a root-only directory keeps the same anchoring.
	items3 := use_path_local_items(use_path_items_for('@use "../parts/\n', uri, 0, 15, [dir]))
	assert items3.len == 1
	assert any_str(any_mget(items3[0], 'label')) == '../parts/vars.vcss'
}

fn test_lsp_completion_use_path_does_not_apply_parent_dir_to_roots() {
	dir := temp_test_dir('completion-path-root-parent')
	defer {
		remove_test_dir(dir)
	}
	sub := os.join_path(dir, 'sub')
	os.mkdir_all(sub, os.MkdirParams{}) or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or { panic(err.msg()) }
	main := os.join_path(sub, 'main.vcss')
	os.write_file(main, '') or { panic(err.msg()) }
	uri := path_to_uri(main)

	// `../` walks up from the document: joining it onto a workspace root would
	// escape the root and offer paths that do not exist.
	items := use_path_local_items(use_path_items_for('@use "../to\n', uri, 0, 11, [dir]))
	assert items.len == 1
	assert any_str(any_mget(items[0], 'label')) == '../tokens.vcss'
}

fn test_lsp_completion_use_path_deduplicates_local_and_root_entries() {
	dir := temp_test_dir('completion-path-root-dedupe')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(main, '') or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or { panic(err.msg()) }
	os.mkdir_all(os.join_path(dir, 'parts'), os.MkdirParams{}) or { panic(err.msg()) }
	uri := path_to_uri(main)

	// The document sits in the root, so the same entries are reachable through
	// both searches and must be listed once.
	items := use_path_local_items(use_path_items_for('@use "\n', uri, 0, 6, [dir]))
	mut labels := []string{}
	for item in items {
		labels << any_str(any_mget(item, 'label'))
	}
	assert labels == ['parts/', 'tokens.vcss']
}

fn test_lsp_folding_ranges_for_blocks() {
	text := '.a {\n  color: red;\n  .b {\n    x: y;\n  }\n}\n'
	items := folding_ranges_payload(doc_for(text, 'file:///tmp/fold.vcss'))
	assert items.len == 2
	outer := any_map(items[0])
	assert any_int(any_mget(outer, 'startLine')) == 0
	assert any_int(any_mget(outer, 'endLine')) == 5
	inner := any_map(items[1])
	assert any_int(any_mget(inner, 'startLine')) == 2
	assert any_int(any_mget(inner, 'endLine')) == 4
	assert any_str(any_mget(inner, 'kind')) == 'region'
}

fn test_lsp_folding_ranges_ignore_braces_in_literals_and_comments() {
	text := '.a {\n  content: "}";\n  /* } */\n  x: y;\n}\n'
	items := folding_ranges_payload(doc_for(text, 'file:///tmp/fold-lit.vcss'))
	mut blocks := []json2.Any{}
	for it in items {
		if any_str(any_mget(any_map(it), 'kind')) == 'region' {
			blocks << it
		}
	}
	assert blocks.len == 1
	assert any_int(any_mget(any_map(blocks[0]), 'endLine')) == 4
}

fn test_lsp_folding_ranges_for_comments() {
	text := '// one\n// two\n// three\n.a { x: y; }\n/* a\n b */\n'
	items := folding_ranges_payload(doc_for(text, 'file:///tmp/fold-comment.vcss'))
	mut line_run := any_map(items[0])
	assert any_str(any_mget(line_run, 'kind')) == 'comment'
	assert any_int(any_mget(line_run, 'startLine')) == 0
	assert any_int(any_mget(line_run, 'endLine')) == 2
	mut block := any_map(items[1])
	assert any_int(any_mget(block, 'startLine')) == 4
	assert any_int(any_mget(block, 'endLine')) == 5
}

fn test_lsp_folding_ranges_count_escaped_newlines_in_strings() {
	// The literal continues on the next line, so the block comment starts on
	// line 3 and not on line 2.
	text := '.a {\n  content: "a\\\n b";\n  /* one\n     two */\n}\n'
	items := folding_ranges_payload(doc_for(text, 'file:///tmp/fold-escape.vcss'))
	mut comment := map[string]json2.Any{}
	for it in items {
		m := any_map(it)
		if any_str(any_mget(m, 'kind')) == 'comment' {
			comment = m.clone()
		}
	}
	assert any_int(any_mget(comment, 'startLine')) == 3
	assert any_int(any_mget(comment, 'endLine')) == 4
}

fn test_lsp_folding_ranges_skip_single_line_blocks() {
	assert folding_ranges_payload(doc_for('.a { x: y; }\n', 'file:///tmp/fold-one.vcss')).len == 0
}

fn test_lsp_document_links_for_module_paths() {
	dir := temp_test_dir('document-links')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'a.vcss'), '$x := 1;\n') or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'b.vcss'), '$y := 2;\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	text := '@use "a.vcss";\n@forward "b.vcss";\n@use "vcss:list";\n'
	links := document_links_payload(doc_for(text, uri), uri)
	// Builtin modules have no file to link to.
	assert links.len == 2
	first := any_map(links[0])
	assert any_str(any_mget(first, 'target')).ends_with('a.vcss')
	range_ := any_map(any_mget(first, 'range'))
	start := any_map(any_mget(range_, 'start'))
	end := any_map(any_mget(range_, 'end'))
	assert any_int(any_mget(start, 'line')) == 0
	assert any_int(any_mget(start, 'character')) == 6
	assert any_int(any_mget(end, 'character')) == 12
	second := any_map(links[1])
	assert any_str(any_mget(second, 'target')).ends_with('b.vcss')
	second_range := any_map(any_mget(second, 'range'))
	second_start := any_map(any_mget(second_range, 'start'))
	assert any_int(any_mget(second_start, 'line')) == 1
	assert any_int(any_mget(second_start, 'character')) == 10
}

fn test_lsp_document_links_use_single_quotes() {
	dir := temp_test_dir('document-links-single')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'a.vcss'), '$x := 1;\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	links := document_links_payload(doc_for("@use 'a.vcss';\n", uri), uri)
	assert links.len == 1
	range_ := any_map(any_mget(any_map(links[0]), 'range'))
	start := any_map(any_mget(range_, 'start'))
	end := any_map(any_mget(range_, 'end'))
	assert any_int(any_mget(start, 'character')) == 6
	assert any_int(any_mget(end, 'character')) == 12
}

fn test_lsp_signature_help_include() {
	uri := 'file:///tmp/vcss-sig.vcss'
	text := '@mixin m($a, $b: 1px) { x: $a; }\n.a { @include m(1, 2); }\n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	payload := signature_help_payload(doc, uri, 1, 19, mut comp)
	assert payload != 'null'
	root := any_map(json2.decode[json2.Any](payload) or { panic('invalid signature JSON') })
	assert any_int(any_mget(root, 'activeParameter')) == 1
	sigs := any_mget(root, 'signatures')
	assert sigs is []json2.Any
	if sigs is []json2.Any {
		assert sigs.len == 1
		sig := any_map(sigs[0])
		assert any_str(any_mget(sig, 'label')) == '@mixin m($a, $b: 1px)'
		params := any_mget(sig, 'parameters')
		assert params is []json2.Any
		if params is []json2.Any {
			assert params.len == 2
			assert any_str(any_mget(any_map(params[0]), 'label')) == '$a'
			assert any_str(any_mget(any_map(params[1]), 'label')) == '$b: 1px'
		}
	}
}

fn test_lsp_signature_help_for_builtin_functions() {
	uri := 'file:///tmp/vcss-sig-builtin.vcss'
	text := '@use "vcss:list";\n.a { x: #{list.get($l, 1)}; }\n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	// Cursor after the second argument.
	col := text.split_into_lines()[1].index('list.get(') or { panic('no call') } + 'list.get('.len + 3
	payload := signature_help_payload(doc, uri, 1, col, mut comp)
	assert payload != 'null'
	root := any_map(json2.decode[json2.Any](payload) or { panic('invalid signature JSON') })
	assert any_int(any_mget(root, 'activeParameter')) == 1
	sigs := any_mget(root, 'signatures')
	assert sigs is []json2.Any
	if sigs is []json2.Any {
		assert sigs.len == 1
		sig := any_map(sigs[0])
		assert any_str(any_mget(sig, 'label')) == 'get($list, $index, $default)'
		params := any_mget(sig, 'parameters')
		assert params is []json2.Any
		if params is []json2.Any {
			assert params.len == 3
		}
	}
}

fn test_lsp_signature_help_for_builtin_function_without_arguments() {
	uri := 'file:///tmp/vcss-sig-builtin-empty.vcss'
	text := '@use "vcss:list";\n.a { x: #{list.length(}; }\n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	col := text.split_into_lines()[1].index('list.length(') or { panic('no call') } + 'list.length('.len
	payload := signature_help_payload(doc, uri, 1, col, mut comp)
	assert payload != 'null'
	root := any_map(json2.decode[json2.Any](payload) or { panic('invalid signature JSON') })
	assert any_int(any_mget(root, 'activeParameter')) == 0
	// Unknown functions have no signature, but the call is still recognised.
	unknown := '@use "vcss:list";\n.a { x: #{list.nope(}; }\n'
	unknown_col := unknown.split_into_lines()[1].index('list.nope(') or { panic('no call') } + 'list.nope('.len
	unknown_doc := doc_for(unknown, uri)
	assert function_call_at(unknown_doc, 1, unknown_col) != none
	assert signature_help_payload(unknown_doc, uri, 1, unknown_col, mut comp) == 'null'
}

fn test_lsp_signature_help_prefers_the_innermost_call() {
	uri := 'file:///tmp/vcss-sig-nested.vcss'
	text := '@mixin m($a) { x: $a; }\n@use "vcss:list";\n.a { @include m(#{list.get($l, 1)}); }\n'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	col := text.split_into_lines()[2].index('list.get(') or { panic('no call') } + 'list.get('.len + 3
	payload := signature_help_payload(doc, uri, 2, col, mut comp)
	assert payload != 'null'
	root := any_map(json2.decode[json2.Any](payload) or { panic('invalid signature JSON') })
	assert any_int(any_mget(root, 'activeParameter')) == 1
	sigs := any_mget(root, 'signatures')
	if sigs is []json2.Any {
		assert any_str(any_mget(any_map(sigs[0]), 'label')) == 'get($list, $index, $default)'
	}
}

fn test_lsp_code_action_adds_use_for_unknown_namespace() {
	dir := temp_test_dir('code-action-use')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or { panic(err.msg()) }
	src := '.a { color: tokens.$brand; }\n'
	index := vcss.source_index(src, main)
	diagnostics := [json2.Any(map[string]json2.Any{
		'message': 'unknown module namespace "tokens"'
		'code':    'name'
	})]
	context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any(diagnostics)
	})
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(0, 12, 0, 18)),
		index, context, [dir], map[string]string{})
	titles := action_titles(actions)
	assert titles.any(it.contains('Add @use "tokens.vcss"'))
}

fn test_lsp_completion_use_clause_after_path() {
	dir := temp_test_dir('completion-clause')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	doc := doc_for('@use "tokens.vcss" w\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 20, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut labels := []string{}
	for item in items {
		labels << any_str(any_mget(any_map(item), 'label'))
	}
	assert 'with' in labels
	assert 'as' in labels
	assert '@warn' !in labels
	assert '@forward' !in labels
	mut with_item := map[string]json2.Any{}
	for item in items {
		m := any_map(item)
		if any_str(any_mget(m, 'label')) == 'with' {
			with_item = m.clone()
		}
	}
	edit := any_map(any_mget(with_item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == 'with ('
	start := any_map(any_mget(any_map(any_mget(edit, 'range')), 'start'))
	assert any_int(any_mget(start, 'character')) == 19
}

fn test_lsp_completion_use_as_argument_offers_no_clauses() {
	uri := 'file:///tmp/vcss-lsp-clause-as.vcss'
	doc := doc_for('@use "tokens.vcss" as t\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 23, mut comp, mut exports, []string{}, false)
	assert payload == '[]'
}

fn test_lsp_completion_use_with_offers_config_keys() {
	dir := temp_test_dir('completion-clause-with')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n$other := 1px;\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	doc := doc_for('@use "tokens.vcss" with (\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 25, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut labels := []string{}
	for item in items {
		labels << any_str(any_mget(any_map(item), 'label'))
	}
	assert '$brand' in labels
	assert '$other' in labels
}

fn test_lsp_completion_config_key_replaces_partial() {
	dir := temp_test_dir('completion-clause-config-partial')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n$other := 1px;\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	doc := doc_for('@use "tokens.vcss" with ($b\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 27, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut brand_item := map[string]json2.Any{}
	for item in items {
		m := any_map(item)
		if any_str(any_mget(m, 'label')) == '$brand' {
			brand_item = m.clone()
		}
	}
	assert brand_item.len > 0
	edit := any_map(any_mget(brand_item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == '$brand: '
	start := any_map(any_mget(any_map(any_mget(edit, 'range')), 'start'))
	assert any_int(any_mget(start, 'character')) == 25
}

fn test_lsp_completion_completed_with_offers_only_default_config_keys() {
	dir := temp_test_dir('completion-clause-with-closed')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand := red;\n$other := 1px;\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	doc := doc_for('@use "tokens.vcss" with ($va);\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 31, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut labels := []string{}
	for item in items {
		labels << any_str(any_mget(any_map(item), 'label'))
	}
	assert '$brand' in labels
	assert '$other' in labels
	assert 'tokens.$brand' !in labels
	assert 'tokens.' !in labels
	assert '@use' !in labels
	mut brand_item := map[string]json2.Any{}
	for item in items {
		m := any_map(item)
		if any_str(any_mget(m, 'label')) == '$brand' {
			brand_item = m.clone()
		}
	}
	edit := any_map(any_mget(brand_item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == '$brand: '
	start := any_map(any_mget(any_map(any_mget(edit, 'range')), 'start'))
	assert any_int(any_mget(start, 'character')) == 25
}

fn test_lsp_completion_context_include_without_space() {
	dir := temp_test_dir('ctx-include-nospace')
	defer {
		remove_test_dir(dir)
	}
	lib := os.join_path(dir, 'lib.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(lib, '@mixin primary($c) { color: $c; }\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	doc := doc_for('@use "lib.vcss";\n@mixin mine() {}\n@include', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 2, 8, mut comp, false)
	assert '@include mine' in labels
	assert '@include lib.primary' in labels
	assert '@use' !in labels
}

fn test_lsp_completion_context_mixin_parameter_names_and_defaults() {
	uri := 'file:///tmp/vcss-ctx-mixin-params.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	doc_default := doc_for('$local := 1;\n@mixin m($a: \n', uri)
	defaults := completion_labels(doc_default, uri, 1, 13, mut comp, false)
	assert '$local' in defaults
	assert '@use' !in defaults
	doc_param := doc_for('@mixin n($\n', uri)
	assert completion_labels(doc_param, uri, 0, 10, mut comp, false) == []
	doc_each := doc_for('@each $\n', uri)
	assert completion_labels(doc_each, uri, 0, 7, mut comp, false) == []
}

fn test_lsp_completion_context_pseudo_selector_offers_pseudos() {
	uri := 'file:///tmp/vcss-ctx-pseudo.vcss'
	doc := doc_for('$local := 1;\n.a { b:hover { \n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 12, mut comp, false)
	assert ':hover' in labels
	assert ':focus-visible' in labels
	assert '$local' !in labels
	assert '@use' !in labels
	assert '@include mine' !in labels
}

fn test_lsp_unknown_property_setting() {
	mut config := ServerConfig{
		unknown_properties: .warning
	}
	settings := json2.decode[json2.Any]('{"vcss":{"css":{"unknownProperties":"hint"}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, settings)
	assert config.unknown_properties == .hint
	off := json2.decode[json2.Any]('{"vcss":{"css":{"unknownProperties":"off"}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, off)
	assert config.unknown_properties == .off
	invalid := json2.decode[json2.Any]('{"vcss":{"css":{"unknownProperties":"nope"}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, invalid)
	assert config.unknown_properties == .off
	warning := json2.decode[json2.Any]('{"vcss":{"css":{"unknownProperties":"warning"}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, warning)
	assert config.unknown_properties == .warning
	lint_settings := json2.decode[json2.Any]('{"vcss":{"lint":{"enabled":true,"rules":["duplicate-property","empty-rule"]}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, lint_settings)
	assert config.lint_enabled or { false }
	assert config.lint_rules == ['duplicate-property', 'empty-rule']
	all_rules := json2.decode[json2.Any]('{"vcss":{"lint":{"rules":"all"}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, all_rules)
	assert 'unknown-property' in config.lint_rules
	assert 'empty-rule' in config.lint_rules
	flat := json2.decode[json2.Any]('{"css":{"unknownProperties":"hint"},"lint":{"enabled":true,"rules":["important"]}}') or {
		panic('invalid flat settings JSON')
	}
	apply_lsp_settings(mut config, flat)
	assert config.unknown_properties == .hint
	assert config.lint_enabled or { false }
	assert config.lint_rules == ['important']
}

fn test_lsp_lint_project_config_without_client_settings() {
	dir := temp_test_dir('lint-project-defaults')
	defer {
		remove_test_dir(dir)
	}
	cfg := os.join_path(dir, '.vcss.json5')
	os.write_file(cfg, '{ lint: { enabled: true, rules: ["important"] } }') or {
		panic(err.msg())
	}
	mut config := ServerConfig{
		lint_config_path: cfg
	}
	enabled := json2.decode[json2.Any]('{"vcss":{"lint":{"enabled":true}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, enabled)
	assert config.lint_enabled or { false }
	empty := json2.decode[json2.Any]('{"vcss":{"lint":{}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, empty)
	assert config.lint_enabled == none
	settings := config.lint_settings([dir])
	assert settings.enabled
	assert settings.rules == ['important']

	mut disabled := ServerConfig{
		lint_config_path: cfg
		lint_enabled:     false
	}
	assert !disabled.lint_settings([dir]).enabled
}

fn diagnostic_codes(payload string) []string {
	root := json2.decode[map[string]json2.Any](payload) or { panic('invalid diagnostics JSON') }
	items := any_mget(root, 'diagnostics')
	if items !is []json2.Any {
		panic('invalid diagnostics array')
	}
	mut codes := []string{}
	for item in items {
		codes << any_str(any_mget(any_map(item), 'code'))
	}
	return codes
}

fn test_lsp_lint_settings_severity_and_config() {
	mut config := ServerConfig{}
	settings := json2.decode[json2.Any]('{"vcss":{"lint":{"enabled":true,"rules":["important"],"ignore":["unused-variable"],"severity":{"important":"hint"}}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, settings)
	assert config.lint_enabled or { false }
	assert config.lint_rules == ['important']
	assert config.lint_ignore == ['unused-variable']
	if level := config.lint_severity['important'] {
		assert level == .hint
	} else {
		assert false
	}

	dir := temp_test_dir('lint-config')
	defer {
		remove_test_dir(dir)
	}
	os.write_file(os.join_path(dir, '.vcss.json5'), '{ lint: { rules: ["empty-rule"], ignore: ["empty-rule"], severity: { important: "error" } } }') or {
		panic(err.msg())
	}
	discovered := config.lint_settings([dir])
	// Explicit client settings win over the project config.
	assert discovered.rules == ['important']
	assert 'empty-rule' !in discovered.ignore
	assert 'unused-variable' in discovered.ignore
	if level := discovered.severity['important'] {
		assert level == .hint
	} else {
		assert false
	}
}

fn test_lsp_lint_diagnostics_severity_and_ignore() {
	uri := 'file:///tmp/vcss-lint-severity.vcss'
	text := 'a { color: red !important; }\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	settings := LintSettings{
		enabled:  true
		rules:    ['important']
		severity: {
			'important': lint.LintSeverity.hint
		}
	}
	payload := diagnostics_payload(doc_for(text, uri), uri, 1, mut comp, .warning, settings)
	root := json2.decode[map[string]json2.Any](payload) or { panic('invalid diagnostics JSON') }
	items := any_mget(root, 'diagnostics')
	assert items is []json2.Any
	if items is []json2.Any {
		assert items.len == 1
		first := any_map(items[0])
		assert any_int(any_mget(first, 'severity')) == 4
	}
	off := LintSettings{
		enabled:  true
		rules:    ['important']
		severity: {
			'important': lint.LintSeverity.off
		}
	}
	off_payload := diagnostics_payload(doc_for(text, uri), uri, 1, mut comp, .warning, off)
	off_codes := diagnostic_codes(off_payload)
	assert 'lint/important' !in off_codes
	ignored := LintSettings{
		enabled: true
		rules:   ['important']
		ignore:  ['important']
	}
	ignored_codes := diagnostic_codes(diagnostics_payload(doc_for(text, uri), uri, 1, mut comp,
		.warning, ignored))
	assert 'lint/important' !in ignored_codes
}

fn test_lsp_lint_diagnostics_and_unknown_property_suppression() {
	uri := 'file:///tmp/vcss-lint-lsp.vcss'
	text := 'a {\n  color: red;\n  color: blue;\n  colr: red;\n}\nb { }\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	settings := LintSettings{
		enabled: true
		rules:   ['unknown-property', 'duplicate-property', 'empty-rule']
	}
	payload := diagnostics_payload(doc_for(text, uri), uri, 1, mut comp, .warning, settings)
	codes := diagnostic_codes(payload)
	assert 'lint/unknown-property' in codes
	assert 'lint/duplicate-property' in codes
	assert 'lint/empty-rule' in codes
	assert 'css-unknown-property' !in codes
	assert codes.filter(it == 'lint/unknown-property').len == 1
	// The old path still works when lint does not own unknown-property.
	old := diagnostics_payload(doc_for(text, uri), uri, 1, mut comp, .warning,
		LintSettings{
			enabled: true
			rules:   ['empty-rule']
		})
	old_codes := diagnostic_codes(old)
	assert 'css-unknown-property' in old_codes
	assert 'lint/unknown-property' !in old_codes
}

fn test_lsp_completion_property_offers_css_properties_and_variables() {
	uri := 'file:///tmp/vcss-css-property-completion.vcss'
	doc := doc_for('$local := 1;\n.a {\n  col: red;\n}\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 2, 5, mut comp, false)
	assert 'color' in labels
	assert '$local' in labels
	assert '@use' !in labels
	assert 'calc(' !in labels
}

fn test_lsp_completion_selector_does_not_offer_css_properties() {
	uri := 'file:///tmp/vcss-css-selector-completion.vcss'
	doc := doc_for('$local := 1;\n.lib- {\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 5, mut comp, false)
	assert '$local' in labels
	assert 'color' !in labels
}

fn test_lsp_completion_block_offers_properties_and_valid_directives() {
	uri := 'file:///tmp/vcss-block-completion.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	// Empty rule body: properties appear, top-level directives do not.
	doc := doc_for('.a {\n  \n}\n', uri)
	labels := completion_labels(doc, uri, 1, 2, mut comp, false)
	assert 'color' in labels
	assert 'font-family' in labels
	assert '@include' in labels
	assert '@use' !in labels
	assert '@mixin' !in labels
	assert '@content' !in labels
	assert '@charset' !in labels
	// A bare identifier inside a rule is treated as a property prefix.
	prefixed := doc_for('.a {\n  fon\n}\n', uri)
	prefixed_labels := completion_labels(prefixed, uri, 1, 5, mut comp, false)
	assert 'font' in prefixed_labels
	assert 'font-family' in prefixed_labels
	assert '@use' !in prefixed_labels
	// A nested selector prefix is not a property.
	selector := doc_for('.a {\n  .chi\n}\n', uri)
	selector_labels := completion_labels(selector, uri, 1, 6, mut comp, false)
	assert 'color' !in selector_labels
}

fn test_lsp_completion_use_path_ignores_strings_and_comments() {
	uri := 'file:///tmp/vcss-use-path-context.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	// `@use` inside an ordinary string is not a module path.
	string_doc := doc_for('$x := "@use ";\n', uri)
	string_labels := completion_labels(string_doc, uri, 0, 12, mut comp, false)
	assert string_labels == ['#{}']
	// Neither is `@use` inside a block comment.
	comment := doc_for('/* @use " */\n', uri)
	comment_labels := completion_labels(comment, uri, 0, 9, mut comp, false)
	assert comment_labels.len == 0
}

fn test_lsp_completion_at_closing_brace_offers_properties() {
	uri := 'file:///tmp/vcss-closing-brace.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	// Empty braces on one line: the position between them is inside the rule.
	empty := doc_for('.a {}\n', uri)
	empty_labels := completion_labels(empty, uri, 0, 4, mut comp, false)
	assert 'color' in empty_labels
	assert '@use' !in empty_labels
	// The position directly before the closing brace is still in the body.
	before := doc_for('.a { color: red; }\n', uri)
	before_labels := completion_labels(before, uri, 0, 17, mut comp, false)
	assert 'color' in before_labels
	assert '@use' !in before_labels
	// An unclosed rule runs to EOF even after a complete declaration.
	open := doc_for('.a {\n  color: red;\n', uri)
	open_labels := completion_labels(open, uri, 2, 0, mut comp, false)
	assert 'color' in open_labels
	assert '@use' !in open_labels
	// An empty mixin body still offers its own directives and declarations.
	mixin := doc_for('@mixin m() {}\n', uri)
	mixin_labels := completion_labels(mixin, uri, 0, 12, mut comp, false)
	assert '@content' in mixin_labels
	assert 'color' in mixin_labels
	assert '@use' !in mixin_labels
}

fn test_lsp_completion_mixin_body_offers_content() {
	uri := 'file:///tmp/vcss-mixin-completion.vcss'
	doc := doc_for('@mixin m() {\n  \n}\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 2, mut comp, false)
	assert '@content' in labels
	assert 'color' in labels
	assert '@use' !in labels
	assert '@mixin' !in labels
}

fn test_lsp_completion_group_at_rule_context() {
	uri := 'file:///tmp/vcss-group-completion.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	// Directly inside a top-level group at-rule there are no declarations.
	doc := doc_for('@media screen {\n  \n}\n', uri)
	labels := completion_labels(doc, uri, 1, 2, mut comp, false)
	assert 'color' !in labels
	assert '@use' !in labels
	assert '@include' in labels
	// A rule nested in the group restores declarations.
	nested := doc_for('@media screen {\n  .a {\n    \n  }\n}\n', uri)
	nested_labels := completion_labels(nested, uri, 2, 4, mut comp, false)
	assert 'color' in nested_labels
	// A group nested in a rule also allows declarations.
	in_rule := doc_for('.a {\n  @media screen {\n    \n  }\n}\n', uri)
	in_rule_labels := completion_labels(in_rule, uri, 2, 4, mut comp, false)
	assert 'color' in in_rule_labels
}

fn test_lsp_completion_directive_offers_css_at_rules() {
	uri := 'file:///tmp/vcss-css-at-rule-completion.vcss'
	doc := doc_for('@\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 0, 1, mut comp, false)
	assert '@use' in labels
	assert '@media' in labels
	assert '@supports' in labels
}

fn test_lsp_completion_value_offers_css_functions() {
	uri := 'file:///tmp/vcss-css-function-completion.vcss'
	doc := doc_for('$local := 1;\n.a { width: \n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 12, mut comp, false)
	assert '$local' in labels
	assert 'calc(' in labels
	assert 'var(' in labels
}

fn test_lsp_hover_css_property() {
	uri := 'file:///tmp/vcss-css-property-hover.vcss'
	text := '.a {\n  color: red;\n}\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	hover := hover_at(text, uri, 1, 3, mut comp)
	assert hover.contains('CSS property `color`')
	assert hover.contains('Inherited: yes')
	assert hover.contains('developer.mozilla.org')
}

fn test_lsp_hover_css_at_rule_and_function() {
	uri := 'file:///tmp/vcss-css-at-rule-hover.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	rule_hover := hover_at('@media (min-width: 1px) {}\n', uri, 0, 2, mut comp)
	assert rule_hover.contains('CSS at-rule `@media`')
	assert rule_hover.contains('developer.mozilla.org')
	function_hover := hover_at('.a { width: calc(1px + 2px); }\n', uri, 0, 15, mut comp)
	assert function_hover.contains('CSS function `calc()`')
}

fn test_lsp_unknown_property_diagnostics() {
	uri := 'file:///tmp/vcss-css-unknown-property.vcss'
	doc := doc_for('.a {\n  colr: red;\n  color: blue;\n  --brand: red;\n  -webkit-thing: 1;\n  $name: red;\n}\n',
		uri)
	warnings := unknown_property_diagnostics(doc, .warning)
	assert warnings.len == 1
	item := any_map(warnings[0])
	assert any_str(any_mget(item, 'message')).contains('colr')
	assert any_int(any_mget(item, 'severity')) == 2
	assert any_str(any_mget(item, 'code')) == 'css-unknown-property'
	hints := unknown_property_diagnostics(doc, .hint)
	assert hints.len == 1
	assert any_int(any_mget(any_map(hints[0]), 'severity')) == 4
	assert unknown_property_diagnostics(doc, .off).len == 0
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	payload := diagnostics_payload(doc, uri, 1, mut comp, .warning, LintSettings{})
	assert payload.contains('css-unknown-property')
	assert payload.contains('colr')
}

fn test_lsp_completion_resolve_css_property_documentation() {
	uri := 'file:///tmp/vcss-css-resolve.vcss'
	mut item := map[string]json2.Any{}
	item['label'] = 'color'
	item['kind'] = 10
	item['data'] = completion_css_data('cssProperty', 'color')
	item_json := json2.encode(item)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	resolved := completion_resolve_payload(item_json, mut comp)
	assert resolved.contains('CSS property `color`')
	assert resolved.contains('documentation')
}

fn test_lsp_hover_selector_tree_and_specificity() {
	uri := 'file:///tmp/vcss-selector-hover.vcss'
	text := '.as {\n  > h1 {\n    .clas { color: red; }\n  }\n}\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	hover := hover_at(text, uri, 2, 6, mut comp)
	assert hover.contains('<element class="as">')
	assert hover.contains('<h1>')
	assert hover.contains('<element class="clas">')
	assert hover.contains('[Selector Specificity]')
	assert hover.contains('(0, 1, 0)')
	assert hover.contains('Resolved specificity: (0, 2, 1)')
}

fn test_lsp_hover_selector_descendant_marker() {
	uri := 'file:///tmp/vcss-selector-descendant.vcss'
	text := '.as {\n  .clas { color: red; }\n}\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	hover := hover_at(text, uri, 1, 5, mut comp)
	assert hover.contains('…')
	assert hover.contains('(0, 1, 0)')
	assert hover.contains('Resolved specificity: (0, 2, 0)')
}

fn test_lsp_hover_selector_list_uses_fragment_under_cursor() {
	uri := 'file:///tmp/vcss-selector-list.vcss'
	text := '.a, .b {\n  .c { color: red; }\n}\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	hover := hover_at(text, uri, 1, 5, mut comp)
	assert hover.contains('<element class="a">')
	assert hover.contains('<element class="b">')
	assert hover.contains('<element class="c">')
	assert hover.contains('(0, 1, 0)')
	assert hover.contains('Resolved specificity: (0, 2, 0)')
}

fn test_lsp_hover_selector_uses_evaluated_mixin_map() {
	uri := 'file:///tmp/vcss-selector-mixin.vcss'
	text := '@mixin card {\n  .title { color: red; }\n}\n.panel {\n  @include card;\n}\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	hover := hover_at(text, uri, 1, 4, mut comp)
	assert hover.contains('<element class="panel">')
	assert hover.contains('<element class="title">')
	assert hover.contains('Resolved specificity: (0, 2, 0)')
}

fn test_lsp_hover_selector_uses_evaluated_loop_map() {
	uri := 'file:///tmp/vcss-selector-loop.vcss'
	text := '$names := [a, b];\n@each $name in $names {\n  .#{$name} { color: red; }\n}\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	hover := hover_at(text, uri, 2, 4, mut comp)
	assert hover.contains('<element class="a">')
	assert hover.contains('<element class="b">')
}

fn test_lsp_completion_pseudo_class_and_element() {
	uri := 'file:///tmp/vcss-pseudo-completion.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	doc := doc_for(':ho {\n}\n', uri)
	labels := completion_labels(doc, uri, 0, 3, mut comp, false)
	assert ':hover' in labels
	assert ':focus-visible' in labels
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 3, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	item := item_by_label(items, ':hover')
	edit := any_map(any_mget(item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == ':hover'
	start := any_map(any_mget(any_map(any_mget(edit, 'range')), 'start'))
	assert any_int(any_mget(start, 'character')) == 0

	doc_elem := doc_for('::be {\n}\n', uri)
	elem_labels := completion_labels(doc_elem, uri, 0, 4, mut comp, false)
	assert '::before' in elem_labels
	assert ':hover' !in elem_labels

	snippet_doc := doc_for(':no {\n}\n', uri)
	mut snippet_exports := map[string]LspExportEntry{}
	snippet_payload := completion_payload(snippet_doc, uri, 0, 3, mut comp, mut snippet_exports, []string{}, true)
	snippet_items := json2.decode[[]json2.Any](snippet_payload) or {
		panic('invalid completion JSON')
	}
	not_item := item_by_label(snippet_items, ':not()')
	not_edit := any_map(any_mget(not_item, 'textEdit'))
	assert any_str(any_mget(not_edit, 'newText')) == ':not(\${1})'
	assert any_int(any_mget(not_item, 'insertTextFormat')) == 2
}

fn test_lsp_hover_pseudo_class_and_element() {
	uri := 'file:///tmp/vcss-pseudo-hover.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	hover := hover_at(':hover { color: red; }\n', uri, 0, 3, mut comp)
	assert hover.contains('CSS pseudo-class `:hover`')
	assert hover.contains('MDN')
	elem := hover_at('::before { content: ""; }\n', uri, 0, 4, mut comp)
	assert elem.contains('CSS pseudo-element `::before`')
}

fn test_lsp_completion_and_hover_units() {
	uri := 'file:///tmp/vcss-unit.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	doc := doc_for('a { width: 10p; }\n', uri)
	labels := completion_labels(doc, uri, 0, 14, mut comp, false)
	assert 'px' in labels
	assert 'pt' in labels
	assert '%' in labels
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 14, mut comp, mut exports, []string{}, false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	item := item_by_label(items, 'px')
	edit := any_map(any_mget(item, 'textEdit'))
	assert any_str(any_mget(edit, 'newText')) == 'px'
	start := any_map(any_mget(any_map(any_mget(edit, 'range')), 'start'))
	assert any_int(any_mget(start, 'character')) == 13

	hover := hover_at('a { width: 10px; }\n', uri, 0, 14, mut comp)
	assert hover.contains('CSS unit `px`')

	no_percent_doc := doc_for('a { z-index: 10; }\n', uri)
	no_percent := completion_labels(no_percent_doc, uri, 0, 15, mut comp, false)
	assert 'px' in no_percent
	assert '%' !in no_percent
	percent_doc := doc_for('a { width: 10; }\n', uri)
	percent := completion_labels(percent_doc, uri, 0, 13, mut comp, false)
	assert '%' in percent
}

fn test_lsp_css_function_signature_help() {
	uri := 'file:///tmp/vcss-css-signature.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	doc := doc_for('a { width: calc(10px + 1); }\n', uri)
	payload := signature_help_payload(doc, uri, 0, 16, mut comp)
	root := any_map(json2.decode[json2.Any](payload) or { panic('invalid signature JSON') })
	sigs := any_mget(root, 'signatures')
	assert sigs is []json2.Any
	if sigs is []json2.Any {
		first := any_map(sigs[0])
		assert any_str(any_mget(first, 'label')).contains('calc')
		params := any_mget(first, 'parameters')
		assert params is []json2.Any
		if params is []json2.Any {
			assert params.len == 1
		}
	}
}

fn test_lsp_property_value_completion_and_hover() {
	uri := 'file:///tmp/vcss-values.vcss'
	text := '.a {\n  display: fl;\n  border-style: da;\n  color: tra;\n  color: rg;\n  display: flex;\n}\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	doc := doc_for(text, uri)
	display := completion_labels(doc, uri, 1, 13, mut comp, true)
	assert 'flex' in display
	assert 'flow' in display
	border := completion_labels(doc, uri, 2, 18, mut comp, true)
	assert 'dashed' in border
	color := completion_labels(doc, uri, 3, 12, mut comp, true)
	assert 'transparent' in color
	functions := completion_labels(doc, uri, 4, 11, mut comp, true)
	assert 'rgb(' in functions
	assert 'rgba(' in functions
	hover := hover_at(text, uri, 5, 13, mut comp)
	assert hover.contains('CSS value `flex` for `display`')
	type_hover := hover_at('a { width: <length>; }\n', uri, 0, 14, mut comp)
	assert type_hover.contains('CSS type `length`')
	candidates := property_value_candidates('display')
	assert candidates.len > 0
	assert candidates.len < 400
	assert 'block' in candidates.map(it.text)
	assert property_value_candidates('color').len > 0
}

fn test_lsp_completion_property_value_adds_space_after_colon() {
	uri := 'file:///tmp/vcss-value-space.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })

	// Nothing typed after the colon: the value must carry the leading space.
	mut empty_exports := map[string]LspExportEntry{}
	empty_payload := completion_payload(doc_for('.a {\n  display:\n}\n', uri), uri, 1, 10,
		mut comp, mut empty_exports, []string{}, false)
	empty_items := json2.decode[[]json2.Any](empty_payload) or {
		panic('invalid completion JSON')
	}
	flex := item_by_label(empty_items, 'flex')
	assert any_str(any_mget(flex, 'insertText')) == ' flex'

	// A partial value glued to the colon is replaced with a spaced one.
	mut glued_exports := map[string]LspExportEntry{}
	glued_payload := completion_payload(doc_for('.a {\n  display:fl\n}\n', uri), uri, 1, 12,
		mut comp, mut glued_exports, []string{}, false)
	glued_items := json2.decode[[]json2.Any](glued_payload) or {
		panic('invalid completion JSON')
	}
	glued := any_map(any_mget(item_by_label(glued_items, 'flex'), 'textEdit'))
	assert any_str(any_mget(glued, 'newText')) == ' flex'

	// An existing space is kept as-is, without a second one.
	mut spaced_exports := map[string]LspExportEntry{}
	spaced_payload := completion_payload(doc_for('.a {\n  display: fl\n}\n', uri), uri, 1, 13,
		mut comp, mut spaced_exports, []string{}, false)
	spaced_items := json2.decode[[]json2.Any](spaced_payload) or {
		panic('invalid completion JSON')
	}
	spaced := any_map(any_mget(item_by_label(spaced_items, 'flex'), 'textEdit'))
	assert any_str(any_mget(spaced, 'newText')) == 'flex'

	// CSS functions follow the same rule.
	mut fn_exports := map[string]LspExportEntry{}
	fn_payload := completion_payload(doc_for('.a {\n  color:rg\n}\n', uri), uri, 1, 10,
		mut comp, mut fn_exports, []string{}, false)
	fn_items := json2.decode[[]json2.Any](fn_payload) or { panic('invalid completion JSON') }
	fn_edit := any_map(any_mget(item_by_label(fn_items, 'rgb('), 'textEdit'))
	assert any_str(any_mget(fn_edit, 'newText')) == ' rgb('
}

fn test_lsp_css_custom_properties() {
	dir := os.join_path(os.temp_dir(), 'vcss-custom-props-${os.getpid()}')
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'custom.vcss')
	uri := path_to_uri(path)
	text := '.a {\n  --brand: #06c;\n  color: var(--br);\n  border-color: var(--brand);\n}\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	doc := doc_for(text, uri)
	labels := completion_labels(doc, uri, 2, 17, mut comp, false)
	assert '--brand' in labels
	assert css_custom_completion_context('var(--x, ') == none
	assert css_custom_completion_context('var(--x)') == none
	decl_hover := hover_at(text, uri, 1, 4, mut comp)
	assert decl_hover.contains('CSS custom property `--brand`')
	assert decl_hover.contains('#06c')
	ref_hover := hover_at(text, uri, 3, 21, mut comp)
	assert ref_hover.contains('CSS custom property `--brand`')
	missing := hover_at('.a { color: var(--missing, red); }\n', uri, 0, 22, mut comp)
	assert missing.contains('Not declared in this document')
	location := definition_at(text, uri, 3, 21, mut comp) or {
		panic('missing custom property definition')
	}
	assert any_str(any_mget(location, 'uri')) == uri
	range := any_map(any_mget(location, 'range'))
	start := any_map(any_mget(range, 'start'))
	assert any_int(any_mget(start, 'line')) == 1
	highlights := vcss.document_css_custom_property_highlights(doc.parsed.index, 2, 5) or {
		panic('missing custom property highlights')
	}
	assert highlights.len == 2
	mut cache := vcss.new_workspace_cache()
	prepared := lsp_prepare_rename(path, text, 1, 4, [dir], map[string]string{}, map[string]string{}, cache, vcss.new_sig_cache(), vcss.new_path_cache()) or {
		panic('missing custom property prepareRename')
	}
	assert any_str(any_mget(prepared, 'placeholder')) == '--brand'
	renamed := lsp_rename(path, text, 1, 4, '--accent', [dir], map[string]string{}, map[string]string{
		uri: text
	}, cache, vcss.new_sig_cache(), vcss.new_path_cache()) or { panic(err.msg()) }
	changes := any_map(any_mget(renamed, 'changes'))
	edits := any_mget(changes, uri)
	assert edits is []json2.Any
	if edits is []json2.Any {
		assert edits.len == 2
	}
}

fn test_lsp_at_rule_contexts() {
	uri := 'file:///tmp/vcss-at-rules.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	media := doc_for('@media (\n', uri)
	media_labels := completion_labels(media, uri, 0, 8, mut comp, false)
	assert 'min-width' in media_labels
	assert 'orientation' in media_labels
	media_value := doc_for('@media (orientation: \n', uri)
	media_values := completion_labels(media_value, uri, 0, 21, mut comp, false)
	assert 'landscape' in media_values
	supports := doc_for('@supports (disp\n', uri)
	supports_labels := completion_labels(supports, uri, 0, 15, mut comp, false)
	assert 'display' in supports_labels
	supports_value := doc_for('@supports (display: fl\n', uri)
	supports_values := completion_labels(supports_value, uri, 0, 23, mut comp, false)
	assert 'flex' in supports_values
	font_face := doc_for('@font-face {\n  font-f\n}\n', uri)
	font_labels := completion_labels(font_face, uri, 1, 8, mut comp, false)
	assert 'font-family' in font_labels
	assert 'color' !in font_labels
	font_value := doc_for('@font-face {\n  font-display: sw\n}\n', uri)
	font_values := completion_labels(font_value, uri, 1, 20, mut comp, false)
	assert 'swap' in font_values
	property := doc_for('@property --x {\n  inh\n}\n', uri)
	property_labels := completion_labels(property, uri, 1, 5, mut comp, false)
	assert 'inherits' in property_labels
	property_value := doc_for('@property --x {\n  inherits: \n}\n', uri)
	property_values := completion_labels(property_value, uri, 1, 13, mut comp, false)
	assert 'true' in property_values
	assert 'false' in property_values
	keyframes := doc_for('@keyframes fade {\n  fr\n}\n', uri)
	keyframe_labels := completion_labels(keyframes, uri, 1, 4, mut comp, false)
	assert 'from' in keyframe_labels
	assert '50%' in keyframe_labels
	container := doc_for('@container (\n', uri)
	container_labels := completion_labels(container, uri, 0, 12, mut comp, false)
	assert 'inline-size' in container_labels
	container_value := doc_for('@container (orientation: \n', uri)
	container_values := completion_labels(container_value, uri, 0, 25, mut comp, false)
	assert 'landscape' in container_values
	page := doc_for('@page \n', uri)
	page_labels := completion_labels(page, uri, 0, 6, mut comp, false)
	assert ':first' in page_labels
	page_body := doc_for('@page {\n  mar\n}\n', uri)
	page_body_labels := completion_labels(page_body, uri, 1, 5, mut comp, false)
	assert 'margin' in page_body_labels
	assert 'color' !in page_body_labels
	page_value := doc_for('@page {\n  page-orientation: ro\n}\n', uri)
	page_values := completion_labels(page_value, uri, 1, 22, mut comp, false)
	assert 'rotate-left' in page_values
	counter := doc_for('@counter-style thumbs {\n  sys\n}\n', uri)
	counter_labels := completion_labels(counter, uri, 1, 5, mut comp, false)
	assert 'system' in counter_labels
	counter_value := doc_for('@counter-style thumbs {\n  system: cy\n}\n', uri)
	counter_values := completion_labels(counter_value, uri, 1, 12, mut comp, false)
	assert 'cyclic' in counter_values
	palette := doc_for('@font-palette-values --x {\n  base\n}\n', uri)
	palette_labels := completion_labels(palette, uri, 1, 6, mut comp, false)
	assert 'base-palette' in palette_labels
	transition := doc_for('@view-transition {\n  nav\n}\n', uri)
	transition_labels := completion_labels(transition, uri, 1, 5, mut comp, false)
	assert 'navigation' in transition_labels
	transition_value := doc_for('@view-transition {\n  navigation: no\n}\n', uri)
	transition_values := completion_labels(transition_value, uri, 1, 16, mut comp, false)
	assert 'none' in transition_values
	layers := doc_for('@layer base, components;\n@layer \n', uri)
	layer_labels := completion_labels(layers, uri, 1, 7, mut comp, false)
	assert 'base' in layer_labels
	assert 'components' in layer_labels
}

fn test_lsp_completion_and_hover_use_layer_names() {
	uri := 'file:///tmp/vcss-layer-use.vcss'
	doc := doc_for('@use "part.vcss" layer(components);\n@layer \n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	labels := completion_labels(doc, uri, 1, 7, mut comp, false)
	assert 'components' in labels
	text := '@use "part.vcss" layer(components);\n'
	col := text.index('components') or { panic('no layer name') }
	assert hover_at(text, uri, 0, col + 2, mut comp).contains('cascade layer')
}

fn test_lsp_css_colors_and_function_arguments() {
	uri := 'file:///tmp/vcss-colors.vcss'
	text := '.a {\n  --brand: #06c;\n  color: #06c;\n  background: rgb(255, 0, 0);\n  border-color: hsl(210, 50%, 40%);\n}\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	doc := doc_for(text, uri)
	colors := document_colors(doc)
	assert colors.len == 4
	assert colors[0].text == '#06c'
	payload := document_color_payload(doc)
	assert payload.len == 4
	params := json2.decode[json2.Any]('{"color":{"red":1,"green":0,"blue":0,"alpha":1},"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":4}}}') or {
		panic('invalid color params')
	}
	presentations := color_presentations_payload(params)
	assert presentations.len == 3
	assert any_str(any_mget(any_map(presentations[0]), 'label')) == '#ff0000'
	hover := hover_at(text, uri, 2, 10, mut comp)
	assert hover.contains('CSS color `#06c`')
	modern := '.a {\n  color: rebeccapurple;\n  outline-color: oklch(70% 0.1 200);\n  border-color: lab(50% 40 20);\n  background: color-mix(in srgb, red 50%, blue);\n  background-image: linear-gradient(red, hsl(210, 50%, 40%));\n}\n'
	modern_doc := doc_for(modern, uri)
	modern_colors := document_colors(modern_doc)
	assert modern_colors.any(it.text == 'rebeccapurple')
	assert modern_colors.any(it.text.starts_with('oklch('))
	assert modern_colors.any(it.text.starts_with('lab('))
	assert modern_colors.any(it.text.starts_with('color-mix('))
	assert modern_colors.any(it.text == 'red')
	named_doc := doc_for('.a {\n  color: re\n}\n', uri)
	named_labels := completion_labels(named_doc, uri, 1, 11, mut comp, false)
	assert 'red' in named_labels
	assert 'rebeccapurple' in named_labels
	calc_doc := doc_for('.a {\n  --gap: 8px;\n  width: calc(\n}\n', uri)
	calc_labels := completion_labels(calc_doc, uri, 2, 14, mut comp, false)
	assert 'var(--gap)' in calc_labels
	rgb_doc := doc_for('.a {\n  --brand: #06c;\n  color: rgb(\n}\n', uri)
	rgb_labels := completion_labels(rgb_doc, uri, 2, 14, mut comp, false)
	assert 'var(--brand)' in rgb_labels
}

fn test_lsp_lint_code_actions() {
	dir := temp_test_dir('lint-actions')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	important_src := 'a { color: red !important; }\n'
	important_index := vcss.source_index(important_src, main)
	important_context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any([
			json2.Any(map[string]json2.Any{
				'code':  'lint/important'
				'range': lsp_range_map(0, 12, 0, 23)
			}),
		])
	})
	actions := code_actions_payload(main, important_src, json2.Any(lsp_range_map(0, 0, 0, 28)),
		important_index, important_context, []string{}, map[string]string{})
	titles := action_titles(actions)
	assert titles.any(it.contains('Remove !important'))
	assert titles.any(it.contains('Suppress lint rule "important"'))
	for i, title in titles {
		if title.contains('Remove !important') {
			edits := action_edits(actions, i, path_to_uri(main))
			assert edits.len == 1
			assert any_str(any_mget(any_map(edits[0]), 'newText')) == ''
		}
		if title.contains('Suppress lint rule') {
			edits := action_edits(actions, i, path_to_uri(main))
			assert edits.len == 1
			assert any_str(any_mget(any_map(edits[0]), 'newText')) == '// vcss-lint-disable-next-line important\n'
		}
	}
	duplicate_src := 'a { color: red; color: blue; }\n'
	duplicate_index := vcss.source_index(duplicate_src, main)
	duplicate_context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any([
			json2.Any(map[string]json2.Any{
				'code':  'lint/duplicate-property'
				'range': lsp_range_map(0, 16, 0, 27)
			}),
		])
	})
	duplicate_actions := code_actions_payload(main, duplicate_src,
		json2.Any(lsp_range_map(0, 0, 0, 28)), duplicate_index, duplicate_context,
		[]string{}, map[string]string{})
	assert action_titles(duplicate_actions).any(it.contains('Remove duplicate declaration'))
}

fn test_lsp_code_action_declare_custom_property() {
	dir := temp_test_dir('lint-custom-action')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '.a {\n  color: var(--missing);\n}\n'
	index := vcss.source_index(src, main)
	context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any([
			json2.Any(map[string]json2.Any{
				'code':    'lint/undefined-custom-property'
				'message': "Undefined CSS custom property '--missing'"
				'range':   lsp_range_map(1, 15, 1, 24)
			}),
		])
	})
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(1, 0, 1, 25)), index,
		context, []string{}, map[string]string{})
	titles := action_titles(actions)
	assert titles.any(it.contains('Declare "--missing"'))
	for i, title in titles {
		if title.contains('Declare "--missing"') {
			edits := action_edits(actions, i, path_to_uri(main))
			assert edits.len == 1
			assert any_str(any_mget(any_map(edits[0]), 'newText')) == '  --missing: ;\n'
		}
	}
}

fn test_lsp_custom_property_registration_hover() {
	uri := 'file:///tmp/vcss-custom-registration.vcss'
	text := '@property --space {\n  syntax: "<length>";\n  inherits: false;\n}\n.a { margin: var(--space); }\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	hover := hover_at(text, uri, 4, 19, mut comp)
	assert hover.contains('CSS custom property `--space`')
	assert hover.contains('Registered with')
	assert hover.contains('syntax')
}

fn test_lsp_workspace_custom_property_completion() {
	dir := temp_test_dir('custom-workspace-completion')
	defer {
		remove_test_dir(dir)
	}
	other := os.join_path(dir, 'tokens.vcss')
	os.write_file(other, ':root { --remote: red; }\n') or { panic(err.msg()) }
	main := os.join_path(dir, 'main.vcss')
	uri := path_to_uri(main)
	doc := doc_for('.a {\n  color: var(--);\n}\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 1, 15, mut comp, mut exports, [dir], false)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut labels := []string{}
	for item in items {
		labels << any_str(any_mget(any_map(item), 'label'))
	}
	assert '--remote' in labels
}

fn test_lsp_lint_baseline_and_overrides() {
	dir := temp_test_dir('lint-baseline-overrides')
	defer {
		remove_test_dir(dir)
	}
	cfg := os.join_path(dir, '.vcss.json5')
	os.write_file(cfg, '{ lint: { rules: ["important"], overrides: [{ files: ["**/*.vcss"], rules: ["unknown-property"] }] } }') or {
		panic(err.msg())
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(main, 'a { colr: red !important; }\n') or { panic(err.msg()) }
	mut config := ServerConfig{
		lint_enabled:     true
		lint_config_path: cfg
	}
	settings := config.lint_settings([dir])
	diags := lint_lsp_diagnostics(doc_for('a { colr: red !important; }\n', path_to_uri(main)),
		settings)
	codes := diags.map(any_str(any_mget(any_map(it), 'code')))
	assert 'lint/unknown-property' in codes
	assert 'lint/important' !in codes

	baseline_dir := temp_test_dir('lint-baseline-lsp')
	defer {
		remove_test_dir(baseline_dir)
	}
	baseline_cfg := os.join_path(baseline_dir, '.vcss.json5')
	os.write_file(baseline_cfg, '{ lint: { rules: ["important"] } }') or { panic(err.msg()) }
	os.write_file(os.join_path(baseline_dir, 'vcss-lint-baseline.json'), '{"version":1,"findings":[{"rule":"important","path":"main.vcss","message":"Avoid !important on \'color\'"}]}') or {
		panic(err.msg())
	}
	baseline_main := os.join_path(baseline_dir, 'main.vcss')
	mut baseline_config := ServerConfig{
		lint_enabled:     true
		lint_config_path: baseline_cfg
	}
	baseline_settings := baseline_config.lint_settings([baseline_dir])
	baseline_diags := lint_lsp_diagnostics(doc_for('a { color: red !important; }\n',
		path_to_uri(baseline_main)), baseline_settings)
	assert baseline_diags.len == 0
}

fn test_lsp_lint_client_config_path() {
	config_dir := temp_test_dir('lint-client-config')
	defer {
		remove_test_dir(config_dir)
	}
	cfg := os.join_path(config_dir, '.vcss.json5')
	os.write_file(cfg, '{ lint: { enabled: false, rules: ["important"] } }') or {
		panic(err.msg())
	}
	workspace := temp_test_dir('lint-client-workspace')
	defer {
		remove_test_dir(workspace)
	}
	mut config := ServerConfig{}
	cfg_json := json2.encode(cfg)
	settings := json2.decode[json2.Any]('{"vcss":{"lint":{"config":${cfg_json}}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, settings)
	main := os.join_path(workspace, 'main.vcss')
	effective := config.lint_settings_for_uri([workspace], main)
	assert effective.rules == ['important']
	assert !effective.enabled
	assert effective.config_dir == os.abs_path(config_dir)
}

fn test_lsp_lint_client_enabled_wins_over_project() {
	dir := temp_test_dir('lint-client-enabled')
	defer {
		remove_test_dir(dir)
	}
	os.write_file(os.join_path(dir, '.vcss.json5'), '{ lint: { enabled: true, rules: ["important"] } }') or {
		panic(err.msg())
	}
	mut config := ServerConfig{}
	settings := json2.decode[json2.Any]('{"vcss":{"lint":{"enabled":false}}}') or {
		panic('invalid settings JSON')
	}
	apply_lsp_settings(mut config, settings)
	main := os.join_path(dir, 'main.vcss')
	effective := config.lint_settings_for_uri([dir], main)
	assert !effective.enabled
	assert effective.rules == ['important']
}

fn test_lsp_lint_uses_project_baseline_path() {
	dir := temp_test_dir('lint-project-baseline')
	defer {
		remove_test_dir(dir)
	}
	os.write_file(os.join_path(dir, '.vcss.json5'),
		'{ lint: { rules: ["important"], baseline: "custom-baseline.json" } }') or {
		panic(err.msg())
	}
	os.write_file(os.join_path(dir, 'custom-baseline.json'),
		'{"version":1,"findings":[{"rule":"important","path":"main.vcss","message":"Avoid !important on \'color\'"}]}') or {
		panic(err.msg())
	}
	main := os.join_path(dir, 'main.vcss')
	config := ServerConfig{}
	settings := config.lint_settings_for_uri([dir], main)
	diags := lint_lsp_diagnostics(doc_for('a { color: red !important; }\n', path_to_uri(main)),
		settings)
	assert diags.len == 0, 'project baseline was not applied: ${diags}'
}

fn test_lsp_task_docs_make_unsaved_dependencies_visible() {
	dir := temp_test_dir('task-docs-deps')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	tokens := os.join_path(dir, 'tokens.vcss')
	main_text := '@use "tokens.vcss";\n.a { color: tokens.$brand; }\n'
	os.write_file(main, main_text) or { panic(err.msg()) }
	os.write_file(tokens, '$other := 1;\n') or { panic(err.msg()) }
	mut overlay := vcss.new_overlay(vcss.new_disk_provider())
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(overlay) })
	mut export_cache := map[string]LspExportEntry{}
	mut doc_cache := new_document_cache()
	cache := vcss.new_workspace_cache()
	mut results := chan LspResult{cap: 1}
	main_uri := path_to_uri(main)
	tokens_uri := path_to_uri(tokens)
	process_task_cached(LspTask{
		kind:    .diagnostics
		uri:     main_uri
		version: 1
		text:    main_text
		roots:   [dir]
		docs:    {
			main_uri:   main_text
			tokens_uri: '$brand := blue;\n'
		}
	}, mut comp, mut overlay, mut export_cache, mut doc_cache, cache, results)
	result := <-results
	assert !result.payload.contains('not exported'), result.payload
}

fn test_lsp_custom_property_workspace_uses_task_docs() {
	dir := temp_test_dir('task-docs-custom')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	other := os.join_path(dir, 'tokens.vcss')
	main_text := '.a { color: var(--remote); }\n'
	other_text := ':root { --remote: red; }\n'
	os.write_file(main, main_text) or { panic(err.msg()) }
	mut overlay := vcss.new_overlay(vcss.new_disk_provider())
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(overlay) })
	mut export_cache := map[string]LspExportEntry{}
	mut doc_cache := new_document_cache()
	cache := vcss.new_workspace_cache()
	mut results := chan LspResult{cap: 1}
	main_uri := path_to_uri(main)
	other_uri := path_to_uri(other)
	process_task_cached(LspTask{
		kind:          .diagnostics
		uri:           main_uri
		version:       1
		text:          main_text
		roots:         [dir]
		docs:          {
			main_uri:  main_text
			other_uri: other_text
		}
		lint_settings: LintSettings{
			enabled: true
			rules:   ['undefined-custom-property']
		}
	}, mut comp, mut overlay, mut export_cache, mut doc_cache, cache, results)
	result := <-results
	assert !result.payload.contains('lint/undefined-custom-property'), result.payload
}

fn test_lint_custom_workspace_gate() {
	assert !lint_needs_custom_property_workspace(LintSettings{
		enabled: true
	})
	assert lint_needs_custom_property_workspace(LintSettings{
		enabled: true
		rules:   ['undefined-custom-property']
	})
	assert !lint_needs_custom_property_workspace(LintSettings{
		enabled:  true
		rules:    ['undefined-custom-property']
		severity: {
			'undefined-custom-property': lint.LintSeverity.off
		}
	})
}

fn test_lsp_document_color_uses_utf16_columns() {
	uri := 'file:///tmp/vcss-color-utf16.vcss'
	text := '.a { content: "😀"; color: #fff; }\n'
	doc := doc_for(text, uri)
	payload := document_color_payload(doc)
	assert payload.len == 1
	range_ := any_map(any_mget(any_map(payload[0]), 'range'))
	start := any_map(any_mget(range_, 'start'))
	end := any_map(any_mget(range_, 'end'))
	assert any_int(any_mget(start, 'character')) == 27
	assert any_int(any_mget(end, 'character')) == 31
}

fn test_heavy_worker_handles_document_color_and_highlight() {
	tasks := chan HeavyTask{cap: 4}
	results := chan HeavyResult{cap: 4}
	go heavy_worker(tasks, results, vcss.new_sig_cache(), vcss.new_path_cache())
	uri := 'file:///tmp/vcss-heavy-color.vcss'
	tasks <- HeavyTask{
		kind:    .document_color
		id_json: '1'
		path:    uri_path(uri)
		text:    '.a { color: #fff; }\n'
		uri:     uri
		version: 1
	}
	color_result := <-results
	assert color_result.payload.contains('"red"'), color_result.payload
	highlight_uri := 'file:///tmp/vcss-heavy-highlight.vcss'
	highlight_text := '$x := 1;\n.a { color: $x; }\n'
	tasks <- HeavyTask{
		kind:      .document_highlight
		id_json:   '2'
		path:      uri_path(highlight_uri)
		text:      highlight_text
		uri:       highlight_uri
		version:   1
		line:      0
		character: 1
	}
	highlight_result := <-results
	highlights := json2.decode[[]json2.Any](highlight_result.payload) or {
		panic('invalid highlight payload: ${highlight_result.payload}')
	}
	assert highlights.len == 2
}

fn test_lsp_declare_custom_property_inside_single_line_rule() {
	dir := temp_test_dir('lint-custom-action-single-line')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '.a { color: var(--missing); }\n'
	index := vcss.source_index(src, main)
	context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any([
			json2.Any(map[string]json2.Any{
				'code':    'lint/undefined-custom-property'
				'message': "Undefined CSS custom property '--missing'"
				'range':   lsp_range_map(0, 15, 0, 24)
			}),
		])
	})
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(0, 0, 0, 29)), index,
		context, []string{}, map[string]string{})
	titles := action_titles(actions)
	for i, title in titles {
		if title.contains('Declare "--missing"') {
			edits := action_edits(actions, i, path_to_uri(main))
			assert edits.len == 1
			edit := any_map(edits[0])
			assert any_str(any_mget(edit, 'newText')) == ' --missing: ;'
			range_ := any_map(any_mget(edit, 'range'))
			start := any_map(any_mget(range_, 'start'))
			assert any_int(any_mget(start, 'line')) == 0
			assert any_int(any_mget(start, 'character')) == 4
			return
		}
	}
	assert false
}

fn test_lsp_property_registration_is_a_custom_property_target() {
	uri := 'file:///tmp/vcss-property-target.vcss'
	text := '@property --x {\n  syntax: "<color>";\n  inherits: false;\n}\n.a { color: var(--x); }\n'
	doc := doc_for(text, uri)
	highlights := vcss.document_css_custom_property_highlights(doc.parsed.index, 1, 12) or {
		panic('missing registration highlights')
	}
	assert highlights.len == 2
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	location := definition_at(text, uri, 4, 18, mut comp) or {
		panic('missing registration definition')
	}
	range_ := any_map(any_mget(location, 'range'))
	start := any_map(any_mget(range_, 'start'))
	assert any_int(any_mget(start, 'line')) == 0
	assert any_int(any_mget(start, 'character')) == 10
}

fn test_lsp_ignores_pure_css_documents() {
	uri := 'file:///tmp/vcss-pure.css'
	text := '.a { colr: red; color: blue; }\n'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	payload := diagnostics_payload(doc_for(text, uri), uri, 1, mut comp, .warning,
		LintSettings{})
	assert diagnostic_codes(payload).len == 0
}

fn test_lsp_diagnostics_coalesce_per_uri() {
	if skip_posix_tests() {
		return
	}
	dir := temp_test_dir('coalesce')
	defer { remove_test_dir(dir) }
	bin := os.join_path(dir, 'vcss')
	build := sh('${@VEXE} -d langserver -o "${bin}" "${cli_src_dir()}"')
	assert build.exit_code == 0, build.output
	a_file := os.join_path(dir, 'a.vcss')
	b_file := os.join_path(dir, 'b.vcss')
	a_uri := path_to_uri(a_file)
	b_uri := path_to_uri(b_file)
	mut p := os.new_process(bin)
	p.set_args(['lsp'])
	p.set_redirect_stdio()
	p.run()
	defer {
		p.signal_kill()
	}
	p.stdin_write(lsp_frame({
		'jsonrpc': '2.0'
		'id':      1
		'method':  'initialize'
		'params':  map[string]json2.Any{
			'capabilities': map[string]json2.Any{}
		}
	}))
	assert wait_for_output(mut p, 'capabilities').contains('capabilities')
	for item in [a_uri, b_uri] {
		p.stdin_write(lsp_frame({
			'jsonrpc': '2.0'
			'method':  'textDocument/didOpen'
			'params':  map[string]json2.Any{
				'textDocument': map[string]json2.Any{
					'uri':        item
					'languageId': 'vcss'
					'version':    1
					'text':       '.x { color: red; }\n'
				}
			}
		}))
	}
	wait_for_output(mut p, 'publishDiagnostics')
	for item in [a_uri, b_uri] {
		p.stdin_write(lsp_frame({
			'jsonrpc': '2.0'
			'method':  'textDocument/didChange'
			'params':  map[string]json2.Any{
				'textDocument':   map[string]json2.Any{
					'uri':     item
					'version': 2
				}
				'contentChanges': [map[string]json2.Any{
					'text': '.x { colr-coalesce: red; }\n'
				}]
			}
		}))
	}
	out := wait_for_output_count(mut p, 'colr-coalesce', 2)
	assert out.count('colr-coalesce') >= 2, out
}

fn test_lsp_project_config_roots_aliases_and_errors() {
	dir := temp_test_dir('lsp-project-config')
	defer {
		remove_test_dir(dir)
	}
	os.write_file(os.join_path(dir, '.vcss.json5'), '{
		root: "src",
		aliases: { tokens: "src/tokens" },
		lint: { enabled: false, rules: ["important"] },
	}') or { panic(err.msg()) }
	mut config := ServerConfig{}
	errors := apply_project_config(mut config, [dir])
	assert errors.len == 0
	cfg := config.project_for_uri([dir], os.join_path(dir, 'src', 'a.vcss'))
	assert cfg.root == 'src'
	assert cfg.aliases['tokens'] == 'src/tokens'
	assert !cfg.lint.enabled
	settings := config.lint_settings_for_uri([dir], os.join_path(dir, 'src', 'a.vcss'))
	assert !settings.enabled
	assert settings.rules == ['important']

	bad := temp_test_dir('lsp-project-config-bad')
	defer {
		remove_test_dir(bad)
	}
	os.write_file(os.join_path(bad, '.vcss.json5'), '{ aliases: { "src/*": "x" } }') or {
		panic(err.msg())
	}
	mut bad_config := ServerConfig{}
	bad_errors := apply_project_config(mut bad_config, [bad])
	assert bad_errors.len == 1
	assert bad_errors[0].contains('.vcss.json5')
}

fn test_lsp_custom_property_completion_uses_unsaved_overlay() {
	dir := temp_test_dir('custom-overlay-completion')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	uri := path_to_uri(main)
	doc := doc_for('.a {\n  color: var(--);\n}\n', uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	overlay := {
		os.join_path(dir, 'unsaved.vcss'): ':root { --unsaved: red; }\n'
	}
	payload := completion_payload_cached(doc, uri, 1, 15, mut comp, mut exports, [dir],
		false, unsafe { nil }, overlay)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut labels := []string{}
	for item in items {
		labels << any_str(any_mget(any_map(item), 'label'))
	}
	assert '--unsaved' in labels
}

fn test_lsp_unknown_property_ownership_follows_overrides() {
	dir := temp_test_dir('lint-ownership')
	defer {
		remove_test_dir(dir)
	}
	settings := LintSettings{
		enabled:    true
		rules:      ['important']
		config:     lint.LintConfig{
			rules:     ['important']
			overrides: [
				lint.LintOverride{
					files: ['a.vcss']
					rules: ['unknown-property']
				},
			]
		}
		config_dir: dir
	}
	assert lint_owns_unknown_property(settings, os.join_path(dir, 'a.vcss'))
	assert !lint_owns_unknown_property(settings, os.join_path(dir, 'sub', 'a.vcss'))
}

fn test_lsp_remove_important_uses_diagnostic_occurrence() {
	main := '/tmp/vcss-second-important.vcss'
	src := 'a { color: red !important; background: blue !important; }\n'
	index := vcss.source_index(src, main)
	context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any([
			json2.Any(map[string]json2.Any{
				'code':  'lint/important'
				'range': lsp_range_map(0, 39, 0, 43)
			}),
		])
	})
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(0, 39, 0, 43)), index,
		context, []string{}, map[string]string{})
	titles := action_titles(actions)
	for i, title in titles {
		if title.contains('Remove !important') {
			edits := action_edits(actions, i, path_to_uri(main))
			assert edits.len == 1
			r := any_map(any_mget(any_map(edits[0]), 'range'))
			start := any_map(any_mget(r, 'start'))
			end := any_map(any_mget(r, 'end'))
			assert any_int(any_mget(start, 'character')) == 44
			assert any_int(any_mget(end, 'character')) == 54
			return
		}
	}
	assert false
}

fn test_lsp_did_save_uses_included_text() {
	uri := 'file:///tmp/vcss-did-save-text.vcss'
	mut docs := map[string]string{}
	docs[uri] = '.a { x: y; }\n'
	mut versions := map[string]int{}
	versions[uri] = 4
	mut roots := []string{}
	mut cancelled := map[string]bool{}
	mut config := ServerConfig{}
	tasks := chan LspTask{cap: 1}
	heavy := chan HeavyTask{cap: 1}
	msg := RpcIn{
		method: 'textDocument/didSave'
		params: json2.Any(map[string]json2.Any{
			'textDocument': map[string]json2.Any{
				'uri': uri
			}
			'text':         '.b { z: w; }\n'
		})
	}
	assert !handle_lsp_message(msg, mut docs, mut versions, mut roots, mut cancelled, mut config,
		tasks, heavy, vcss.new_sig_cache(), vcss.new_path_cache(), 'test')
	task := <-tasks
	assert task.text == '.b { z: w; }\n'
	assert docs[uri] == '.b { z: w; }\n'
}
