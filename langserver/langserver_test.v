module langserver

import json2
import os
import time
import vcss

fn sh(cmd string) os.Result {
	return os.exec(['sh', '-c', cmd])
}

fn cli_src_dir() string {
	return os.join_path(@VMODROOT, 'cmd', 'cli')
}

fn test_lsp_module_completions() {
	ns := collect_namespaces('@use "tokens.vcss";\n@use "vcss:list" as l;\n@forward "theme.vcss";\n')
	mut names := []string{}
	for n in ns {
		names << n.ns
	}
	assert 'tokens' in names
	assert 'l' in names
	assert 'theme' !in names
	assert builtin_functions('list').len == 5
	assert builtin_functions('unknown').len == 0
	assert 'button' in collect_mixins('@mixin button($bg: #333) { color: red; }\n')
}

fn test_lsp_hover_for_modules_and_builtins() {
	text := '@use "tokens.vcss";\n.a { color: #{tokens.$brand}; }'
	assert module_hover(text, 1, 15).contains('tokens.vcss')
	builtin := '@use "vcss:list";\n.a { v: #{list.length($l)}; }'
	assert module_hover(builtin, 1, 11).contains('vcss module `list`')
	assert module_hover(builtin, 1, 16).contains('length($list)')
	q := qualified_at(builtin, 1, 16)
	assert q.ns == 'list'
	assert q.member == 'length'
}

fn test_lsp_exports_cache_invalidates_by_mtime() {
	dir := os.join_path(os.temp_dir(), 'vcss-lsp-cache-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	dep := os.join_path(dir, 'dep.vcss')
	part := os.join_path(dir, 'part.vcss')
	os.write_file(dep, '$x: 1;\n') or { panic(err.msg()) }
	os.write_file(part, '@forward "dep.vcss";\n') or { panic(err.msg()) }
	mut cache := map[string]LspExportEntry{}
	module_cache := vcss.new_module_cache()
	first := cached_exports(part, mut cache, module_cache) or { panic('inspect failed') }
	assert first.variables == ['x']
	second := cached_exports(part, mut cache, module_cache) or { panic('inspect failed') }
	assert second.variables == ['x']
	os.write_file(dep, '$y: 2;\n') or { panic(err.msg()) }
	third := cached_exports(part, mut cache, module_cache) or { panic('inspect failed') }
	assert third.variables == ['y']
	builtin := cached_exports('vcss:list', mut cache, module_cache) or { panic('inspect failed') }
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

fn test_lsp_background_diagnostics_and_completion() {
	dir := os.join_path(os.temp_dir(), 'vcss-lsp-bg-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	bin := os.join_path(dir, 'vcss')
	build := sh('${@VEXE} -d langserver -o "${bin}" "${cli_src_dir()}"')
	assert build.exit_code == 0, build.output
	main_file := os.join_path(dir, 'main.vcss')
	os.write_file(main_file, '$brand: red;\n.a { color: #{$brand}; }\n') or { panic(err.msg()) }
	uri := 'file://${main_file}'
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
				'text':       '$brand: red;\n.a { color: #{$brand}; }\n'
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
				'line':      0
				'character': 0
			}
		}
	}))
	out := wait_for_output(mut p, '"id":2')
	assert out.contains('vcss variable')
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
