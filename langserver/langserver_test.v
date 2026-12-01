module langserver

import json2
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
	mut cache := new_lsp_config_cache()
	return diagnostics_payload(doc, uri, version, mut comp, mut cache, [])
}

fn hover_at(text string, uri string, line int, character int, mut comp vcss.Compiler) string {
	return hover_text(doc_for(text, uri), uri, line, character, mut comp)
}

fn definition_at(text string, uri string, line int, character int, mut comp vcss.Compiler) ?map[string]json2.Any {
	return definition_result(doc_for(text, uri), uri, line, character, mut comp)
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

fn test_lsp_module_completions() {
	index := vcss.source_index('@use "tokens.vcss";\n@use "vcss:list" as l;\n@forward "theme.vcss";\n', 'test.vcss')
	mut names := []string{}
	for use in index.uses {
		names << use.namespace
	}
	assert 'tokens' in names
	assert 'l' in names
	assert 'theme' !in names
	assert builtin_functions('list').len == 5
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

fn test_lsp_exports_cache_invalidates_by_mtime() {
	dir := temp_test_dir('cache')
	defer { remove_test_dir(dir) }
	dep := os.join_path(dir, 'dep.vcss')
	part := os.join_path(dir, 'part.vcss')
	os.write_file(dep, '$x: 1;\n') or { panic(err.msg()) }
	os.write_file(part, '@forward "dep.vcss";\n') or { panic(err.msg()) }
	mut cache := map[string]LspExportEntry{}
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	first := cached_exports(part, mut cache, mut comp) or { panic('inspect failed') }
	assert first.variables == ['x']
	second := cached_exports(part, mut cache, mut comp) or { panic('inspect failed') }
	assert second.variables == ['x']
	os.write_file(dep, '$y: 2;\n') or { panic(err.msg()) }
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
	os.write_file(main_file, '/* Brand */\n$brand: red;\n.a { color: #{$brand}; }\n') or { panic(err.msg()) }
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
				'text':       '/* Brand */\n$brand: red;\n.a { color: #{$brand}; }\n'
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
				'text': '/* Changed */\n$brand: red;\n.a { color: #{$brand}; }\n'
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
	text := '/* Brand color */\n$brand: #06c;\n\n/* Button */\n@mixin button($bg: #333) {\n  color: $bg;\n}\n.a {\n  color: #{$brand};\n  @include button(#333);\n}\n'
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
	os.write_file(base, '/* Base brand */\n$brand: #06c;\n') or { panic(err.msg()) }
	os.write_file(index, '@forward "base.vcss" as p-*;\n') or { panic(err.msg()) }
	text := '@use "index.vcss";\n.a { color: #{$index.$p-brand}; }\n'
	uri := path_to_uri(main)
	mut prov := vcss.new_disk_provider()
	mut cache := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	col := text.split_into_lines()[1].index('$p-brand') or { panic('no member') }
	assert hover_at(text, uri, 1, col + 1, mut cache).contains('Base brand')
	loc := definition_at(text, uri, 1, col + 1, mut cache) or { panic('no forwarded definition') }
	assert any_str(any_mget(loc, 'uri')).ends_with('base.vcss')
}

fn test_lsp_forward_show_hide_limits_definition() {
	dir := temp_test_dir('forward-show')
	defer { remove_test_dir(dir) }
	base := os.join_path(dir, 'base.vcss')
	index := os.join_path(dir, 'index.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(base, '/* A */\n$a: 1;\n/* B */\n$b: 2;\n') or { panic(err.msg()) }
	os.write_file(index, '@forward "base.vcss" show $a;\n') or { panic(err.msg()) }
	text := '@use "index.vcss";\n.a { x: #{$index.$a}; y: #{$index.$b}; }\n'
	uri := path_to_uri(main)
	mut prov := vcss.new_disk_provider()
	mut cache := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	line := text.split_into_lines()[1]
	a_col := line.index('$a') or { panic('no a') }
	b_col := line.index('$b') or { panic('no b') }
	assert definition_at(text, uri, 1, a_col + 1, mut cache) != none
	assert definition_at(text, uri, 1, b_col + 1, mut cache) == none
}

fn test_lsp_forward_show_distinguishes_kind() {
	dir := temp_test_dir('forward-kind')
	defer { remove_test_dir(dir) }
	base := os.join_path(dir, 'base.vcss')
	index := os.join_path(dir, 'index.vcss')
	os.write_file(base, '$brand: 1;\n@mixin brand { x: y; }\n') or { panic(err.msg()) }
	os.write_file(index, '@forward "base.vcss" show $brand;\n') or { panic(err.msg()) }
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	assert vcss.resolve_module_member(index, 'brand', .variable, mut comp) != none
	assert vcss.resolve_module_member(index, 'brand', .mixin, mut comp) == none
}

fn test_lsp_module_mixin_hover_and_definition() {
	dir := temp_test_dir('module-mixin')
	defer { remove_test_dir(dir) }
	parts := os.join_path(dir, 'parts.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(parts, '/* Primary button */\n@mixin primary($c) { color: $c; }\n') or {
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

fn test_module_decl_cache_invalidates_by_signature() {
	dir := temp_test_dir('decl-cache')
	defer { remove_test_dir(dir) }
	file := os.join_path(dir, 'mod.vcss')
	os.write_file(file, '/* A */\n$a: 1;\n') or { panic(err.msg()) }
	mut cache := vcss.new_source_cache()
	first := cache.load(file) or { panic('first load failed') }
	assert first.declarations[0].name == 'a'
	second := cache.load(file) or { panic('second load failed') }
	assert second.declarations[0].name == 'a'
	os.write_file(file, '/* B */\n$b: 2;\n') or { panic(err.msg()) }
	third := cache.load(file) or { panic('third load failed') }
	assert third.declarations[0].name == 'b'
}

fn test_lsp_hover_and_definition_for_mixin_parameters() {
	text := '@mixin m($bg: #333, $fg: white) {\n  color: $bg;\n  .x { background: $fg; }\n}\n$bg: red;\n.a { color: $bg; }\n'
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
	first := cache.document(uri, '$a: 1;\n', 1).parsed.index.declarations
	assert first.len == 1
	assert first[0].name == 'a'
	second := cache.document(uri, '$a: 1;\n', 1).parsed.index.declarations
	assert second.len == 1
	assert second[0].name == 'a'
	changed := cache.document(uri, '$b: 2;\n', 1).parsed.index.declarations
	assert changed.len == 1
	assert changed[0].name == 'b'
	bumped := cache.document(uri, '$c: 3;\n', 2).parsed.index.declarations
	assert bumped.len == 1
	assert bumped[0].name == 'c'
	cache.remove(uri)
	assert cache.document(uri, '$d: 4;\n', 3).parsed.index.declarations.len == 1
}

fn test_lsp_hover_and_definition_for_include_using() {
	text := '@include m using ($x, $y) {\n  .a { v: #{$x}; w: #{$y}; }\n}\n.b { v: #{$x}; }\n'
	uri := 'file:///tmp/vcss-lsp-using.vcss'
	mut prov := vcss.new_disk_provider()
	mut cache := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	lines := text.split_into_lines()
	x_col := lines[1].index('$x') or { panic('no x usage') }
	assert hover_at(text, uri, 1, x_col + 1, mut cache).contains('content parameter')
	loc := definition_at(text, uri, 1, x_col + 1, mut cache) or {
		panic('no content parameter definition')
	}
	range := any_map(any_mget(loc, 'range'))
	start := any_map(any_mget(range, 'start'))
	assert any_int(any_mget(start, 'line')) == 0
	assert any_int(any_mget(start, 'character')) == lines[0].index('$x') or { -1 }
	y_col := lines[1].index('$y') or { panic('no y usage') }
	y_loc := definition_at(text, uri, 1, y_col + 1, mut cache) or {
		panic('no second content parameter definition')
	}
	y_range := any_map(any_mget(y_loc, 'range'))
	y_start := any_map(any_mget(y_range, 'start'))
	assert any_int(any_mget(y_start, 'line')) == 0
	assert any_int(any_mget(y_start, 'character')) == lines[0].index('$y') or { -1 }
	outside_col := lines[3].index('$x') or { panic('no outside usage') }
	assert definition_at(text, uri, 3, outside_col + 1, mut cache) == none
}

fn test_lsp_content_arguments_resolve_mixin_locals() {
	text := '@mixin m($a: 1) {\n  @content($a);\n}\n@include m(2) using ($x) {\n  .a { v: #{$x}; }\n}\n'
	uri := 'file:///tmp/vcss-lsp-content-args.vcss'
	mut prov := vcss.new_disk_provider()
	mut cache := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	lines := text.split_into_lines()
	a_col := lines[1].index('$a') or { panic('no content argument') }
	assert hover_at(text, uri, 1, a_col + 1, mut cache).contains('mixin parameter')
	loc := definition_at(text, uri, 1, a_col + 1, mut cache) or {
		panic('no mixin parameter definition')
	}
	range := any_map(any_mget(loc, 'range'))
	start := any_map(any_mget(range, 'start'))
	assert any_int(any_mget(start, 'line')) == 0
	assert any_int(any_mget(start, 'character')) == lines[0].index('$a') or { -1 }
}

fn test_lsp_diagnostics_collect_all_syntax_errors() {
	text := '$x: ;\n$y: ;\n'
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
	text := '@warn "deprecated";\n$brand: red;\n'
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
	text := '$brand: red;\n@mixin button($size: 1px) { color: red; }\n'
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

fn test_lsp_publishes_lint_warnings() {
	text := '.a { color: red !important; }\n'
	uri := 'file:///tmp/vcss-lsp-lint.vcss'
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{
		fs:   vcss.SourceProvider(prov)
		lint: true
	})
	payload := diagnostics_for(doc_for(text, uri), uri, 1, mut comp)
	params := json2.decode[map[string]json2.Any](payload) or { panic('invalid diagnostics JSON') }
	diags := params['diagnostics'] or { json2.Any(json2.Null{}) }
	assert diags is []json2.Any
	if diags is []json2.Any {
		assert diags.len == 1
		d := any_map(diags[0])
		assert any_int(any_mget(d, 'severity')) == 2
		assert any_str(any_mget(d, 'code')) == 'lint'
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
	os.write_file(part, '$ok: 1;\n.p { x: 1; }\n@error "boom";\n') or { panic(err.msg()) }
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
	doc := doc_for('$x: ;\n', uri)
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

fn test_lsp_completion_uses_parsed_declarations() {
	text := '// $fake: red;\n$real: 1;\n@mixin m() {}\n'
	uri := 'file:///tmp/vcss-lsp-completion.vcss'
	doc := doc_for(text, uri)
	mut prov := vcss.new_disk_provider()
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(prov) })
	mut exports := map[string]LspExportEntry{}
	payload := completion_payload(doc, uri, 0, 0, mut comp, mut exports)
	items := json2.decode[[]json2.Any](payload) or { panic('invalid completion JSON') }
	mut labels := []string{}
	for item in items {
		labels << any_str(any_mget(any_map(item), 'label'))
	}
	assert '$real' in labels
	assert '$fake' !in labels
	assert '@include m' in labels
}

fn test_lsp_utf16_positions() {
	line := '.a😀 { color: $missing; }'.runes()
	assert rune_to_utf16_col(line, 13) == 14
	assert utf16_to_rune_col(line, 14) == 13
	assert utf16_to_rune_col_at([line], 0, 14) == 13
	doc := doc_for('.a😀 { color: $missing; }\n', 'file:///tmp/vcss-lsp-utf16.vcss')
	range := diagnostic_range(doc.runes, vcss.Span{ line: 1, col: 14 })
	start := any_map(any_mget(range, 'start'))
	assert any_int(any_mget(start, 'character')) == 14
	end := any_map(any_mget(whole_document('a😀\n'), 'end'))
	assert any_int(any_mget(end, 'character')) == 3
}

fn test_lsp_diagnostics_use_overlay_module() {
	dir := temp_test_dir('overlay')
	defer { remove_test_dir(dir) }
	main := os.join_path(dir, 'main.vcss')
	tokens := os.join_path(dir, 'tokens.vcss')
	os.write_file(tokens, '$other: 1;\n') or { panic(err.msg()) }
	text := '@use "tokens.vcss";\n.a { color: tokens.$brand; }\n'
	os.write_file(main, text) or { panic(err.msg()) }
	uri := path_to_uri(main)
	mut prov := vcss.new_disk_provider()
	mut overlay := vcss.new_overlay(prov)
	overlay.set(tokens, '$brand: blue;\n')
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
	os.write_file(tokens_file, '$other: 1;\n') or { panic(err.msg()) }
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
				'text':       '$brand: blue;\n'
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
	os.write_file(tokens, '$other: 1;\n') or { panic(err.msg()) }
	os.write_file(main, main_text) or { panic(err.msg()) }
	tokens_uri := path_to_uri(tokens)
	main_uri := path_to_uri(main)
	mut overlay := vcss.new_overlay(vcss.new_disk_provider())
	mut comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(overlay) })
	mut cache := map[string]LspExportEntry{}
	mut config_cache := new_lsp_config_cache()
	mut results := chan LspResult{cap: 1}
	process_task(LspTask{
		kind:    .diagnostics
		uri:     tokens_uri
		doc:     doc_for('$brand: blue;\n', tokens_uri)
		version: 1
		text:    '$brand: blue;\n'
	}, mut comp, mut overlay, mut cache, mut config_cache, results)
	_ := <-results
	process_task(LspTask{
		kind:    .diagnostics
		uri:     tokens_uri
		doc:     doc_for('', tokens_uri)
		version: 2
		text:    ''
	}, mut comp, mut overlay, mut cache, mut config_cache, results)
	_ := <-results
	payload := diagnostics_payload(doc_for(main_text, main_uri), main_uri, 1, mut comp,
		mut config_cache, [])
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
	mut config_cache := new_lsp_config_cache()
	payload := diagnostics_payload(doc_for(text, uri), uri, 1, mut comp, mut config_cache, [])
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
	src := '$brand: red;\n'
	os.write_file(main, src) or { panic(err.msg()) }
	res := lsp_prepare_rename(main, src, 0, 1, [dir], map[string]string{}) or {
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
	os.write_file(tokens, '$brand: red;\n') or { panic(err.msg()) }
	os.write_file(main, '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n') or {
		panic(err.msg())
	}
	src := os.read_file(main) or { panic(err.msg()) }
	payload := lsp_rename(main, src, 1, 15, 'primary', [dir], map[string]string{}) or {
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
	os.write_file(tokens, '$brand: red;\n') or { panic(err.msg()) }
	src := '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n'
	os.write_file(main, src) or { panic(err.msg()) }
	res := lsp_prepare_rename(main, src, 1, 15, [dir], map[string]string{}) or {
		panic('expected a rename target')
	}
	assert any_str(any_mget(res, 'placeholder')) == 'brand'
	range_ := any_map(any_mget(res, 'range'))
	start := any_map(any_mget(range_, 'start'))
	assert any_int(any_mget(start, 'line')) == 1
	assert any_int(any_mget(start, 'character')) == 15
}

struct SemanticPayload {
	data []int
}

fn test_lsp_semantic_tokens_variable() {
	src := '$brand: red;\n.a { color: $brand; }\n'
	index := vcss.source_index(src, 'main.vcss')
	payload := semantic_tokens_payload(index, src)
	raw := json2.encode(payload)
	decoded := json2.decode[SemanticPayload](raw) or { panic(err.msg()) }
	assert decoded.data.len == 10
	// declaration: line 0, col 1, length 5, type variable, modifier declaration
	assert decoded.data[0] == 0
	assert decoded.data[1] == 1
	assert decoded.data[2] == 5
	assert decoded.data[3] == 0
	assert decoded.data[4] == 1
	// reference: line 1, delta col 15, length 5, type variable
	assert decoded.data[5] == 1
	assert decoded.data[6] == 13
	assert decoded.data[7] == 5
	assert decoded.data[8] == 0
	assert decoded.data[9] == 0
}

fn test_lsp_semantic_tokens_namespace() {
	src := '@use "tokens.vcss" as t;\n.a { color: t.$brand; }\n'
	index := vcss.source_index(src, 'main.vcss')
	payload := semantic_tokens_payload(index, src)
	raw := json2.encode(payload)
	decoded := json2.decode[SemanticPayload](raw) or { panic(err.msg()) }
	assert decoded.data.len % 5 == 0
	mut namespaces := 0
	mut variables := 0
	for i := 0; i < decoded.data.len; i += 5 {
		if decoded.data[i + 3] == 3 {
			namespaces++
		}
		if decoded.data[i + 3] == 0 {
			variables++
		}
	}
	assert namespaces == 2
	assert variables == 1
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
		index, map[string]string{}, json2.Any(map[string]json2.Any{}))
	titles := action_titles(actions)
	assert titles.any(it.contains('as tokens'))
	edits := action_edits(actions, 0, path_to_uri(main))
	assert edits.len == 1
	item := any_map(edits[0])
	assert any_str(any_mget(item, 'newText')) == ' as tokens'
}

fn test_lsp_code_action_extract_value() {
	dir := temp_test_dir('action-extract')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '.a { color: red; }\n'
	index := vcss.source_index(src, main)
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(0, 12, 0, 15)),
		index, map[string]string{}, json2.Any(map[string]json2.Any{}))
	titles := action_titles(actions)
	assert titles.any(it.contains('Extract value to $extracted'))
	mut extract_index := -1
	for i, title in titles {
		if title.contains('Extract value') {
			extract_index = i
			break
		}
	}
	assert extract_index >= 0
	edits := action_edits(actions, extract_index, path_to_uri(main))
	assert edits.len == 2
	mut saw_decl := false
	mut saw_ref := false
	for edit in edits {
		text := any_str(any_mget(any_map(edit), 'newText'))
		if text.contains('$extracted: red;') {
			saw_decl = true
		}
		if text == '$extracted' {
			saw_ref = true
		}
	}
	assert saw_decl
	assert saw_ref
}

fn test_lsp_code_action_use_token() {
	dir := temp_test_dir('action-token')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '$brand: red;\n.a { color: red; }\n'
	index := vcss.source_index(src, main)
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(1, 12, 1, 15)),
		index, map[string]string{}, json2.Any(map[string]json2.Any{}))
	titles := action_titles(actions)
	assert titles.any(it.contains('Use token $brand'))
}

fn test_lsp_code_action_remove_unused_variable() {
	dir := temp_test_dir('action-unused')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '$_unused: 1;\n.a { color: red; }\n'
	index := vcss.source_index(src, main)
	mut diagnostics := []json2.Any{}
	diagnostics << json2.Any(map[string]json2.Any{
		'code':    'lint'
		'message': 'unused variable "_unused"'
		'range':   lsp_range_map(0, 0, 0, 8)
	})
	context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any(diagnostics)
	})
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(0, 0, 0, 8)),
		index, map[string]string{}, context)
	titles := action_titles(actions)
	assert titles.any(it.contains('Remove unused variable "_unused"'))
}

fn test_lsp_code_action_use_token_rejects_later_declaration() {
	dir := temp_test_dir('action-token-later')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '.a { color: red; }\n$brand: red;\n'
	index := vcss.source_index(src, main)
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(0, 12, 0, 15)),
		index, map[string]string{}, json2.Any(map[string]json2.Any{}))
	titles := action_titles(actions)
	assert !titles.any(it.contains('Use token $brand'))
}

fn test_lsp_code_action_add_use_for_unimported_token() {
	dir := temp_test_dir('action-add-use')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand: red;\n') or {
		panic(err.msg())
	}
	src := '.a { color: red; }\n'
	index := vcss.source_index(src, main)
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(0, 12, 0, 15)),
		index, map[string]string{}, json2.Any(map[string]json2.Any{}))
	titles := action_titles(actions)
	assert titles.any(it.contains('Add @use and use token tokens.$brand'))
	mut action_index := -1
	for i, title in titles {
		if title.contains('Add @use and use token') {
			action_index = i
			break
		}
	}
	assert action_index >= 0
	edits := action_edits(actions, action_index, path_to_uri(main))
	assert edits.len == 2
	mut saw_use := false
	mut saw_ref := false
	for edit in edits {
		text := any_str(any_mget(any_map(edit), 'newText'))
		if text.contains('@use "tokens.vcss" as tokens;') {
			saw_use = true
		}
		if text == 'tokens.$brand' {
			saw_ref = true
		}
	}
	assert saw_use
	assert saw_ref
}

fn test_lsp_code_action_create_token() {
	dir := temp_test_dir('action-create-token')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '$brand: red;\n.a { color: blue; }\n'
	index := vcss.source_index(src, main)
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(1, 12, 1, 16)),
		index, map[string]string{}, json2.Any(map[string]json2.Any{}))
	titles := action_titles(actions)
	assert titles.any(it.contains('Create token $color-blue'))
	mut action_index := -1
	for i, title in titles {
		if title.contains('Create token') {
			action_index = i
			break
		}
	}
	assert action_index >= 0
	edits := action_edits(actions, action_index, path_to_uri(main))
	assert edits.len == 2
	mut saw_decl := false
	mut saw_ref := false
	for edit in edits {
		text := any_str(any_mget(any_map(edit), 'newText'))
		if text == '$color-blue: blue;\n' {
			saw_decl = true
		}
		if text == '$color-blue' {
			saw_ref = true
		}
	}
	assert saw_decl
	assert saw_ref
}

fn test_lsp_code_action_remove_important() {
	dir := temp_test_dir('action-important')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '.a { color: red !important; }\n'
	index := vcss.source_index(src, main)
	mut diagnostics := []json2.Any{}
	diagnostics << json2.Any(map[string]json2.Any{
		'code':    'lint'
		'message': 'declaration uses !important; prefer a more specific selector'
		'range':   lsp_range_map(0, 5, 0, 10)
	})
	context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any(diagnostics)
	})
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(0, 12, 0, 23)),
		index, map[string]string{}, context)
	titles := action_titles(actions)
	assert titles.any(it.contains('Remove !important'))
	mut action_index := -1
	for i, title in titles {
		if title.contains('Remove !important') {
			action_index = i
			break
		}
	}
	assert action_index >= 0
	edits := action_edits(actions, action_index, path_to_uri(main))
	assert edits.len == 1
	assert any_str(any_mget(any_map(edits[0]), 'newText')) == 'red'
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

fn test_lsp_completion_use_paths() {
	dir := temp_test_dir('completion-paths')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	os.write_file(os.join_path(dir, 'tokens.vcss'), '$brand: red;\n') or {
		panic(err.msg())
	}
	items := completion_use_paths(path_to_uri(main))
	assert items.len == 1
	assert any_str(any_mget(any_map(items[0]), 'label')) == 'tokens.vcss'
}

fn test_lsp_config_cache_discovers_and_invalidates() {
	dir := temp_test_dir('config-cache')
	defer { remove_test_dir(dir) }
	main := os.join_path(dir, 'main.vcss')
	os.write_file(main, '.a { color: red; }\n') or { panic(err.msg()) }
	cfg := os.join_path(dir, 'vcss.config')
	os.write_file(cfg, '[lint]\npasses = naming\n') or { panic(err.msg()) }
	mut cache := new_lsp_config_cache()
	first := cache.resolve(main, [dir])
	assert first.path == cfg
	assert first.enabled
	assert first.passes == ['naming']
	assert first.error_message == ''

	os.write_file(cfg, '[lint]\npasses = tokens\n') or { panic(err.msg()) }
	second := cache.resolve(main, [dir])
	assert second.passes == ['tokens']

	os.write_file(cfg, '[lint]\npasses = nope\n') or { panic(err.msg()) }
	third := cache.resolve(main, [dir])
	assert third.error_message != ''
	assert third.passes == vcss.default_lint_pass_names()
}

fn test_lsp_diagnostics_use_project_config() {
	dir := temp_test_dir('config-diag')
	defer { remove_test_dir(dir) }
	main := os.join_path(dir, 'main.vcss')
	text := '.BadClass { color: red; }\n'
	os.write_file(main, text) or { panic(err.msg()) }
	cfg := os.join_path(dir, 'vcss.config')
	os.write_file(cfg, '[lint]\npasses = naming\n') or { panic(err.msg()) }
	uri := path_to_uri(main)
	doc := new_document(uri, text, 1, text.hash())
	mut cache := new_lsp_config_cache()
	mut comp := vcss.new_compiler(vcss.CompileOptions{
		lint: true
	})
	with_naming := diagnostics_payload(doc, uri, 1, mut comp, mut cache, [dir])
	assert with_naming.contains('kebab-case')

	os.write_file(cfg, '[lint]\ndisable = naming\n') or { panic(err.msg()) }
	without_naming := diagnostics_payload(doc, uri, 1, mut comp, mut cache, [dir])
	assert !without_naming.contains('kebab-case')
}

fn test_lsp_diagnostics_report_config_errors() {
	dir := temp_test_dir('config-error')
	defer { remove_test_dir(dir) }
	main := os.join_path(dir, 'main.vcss')
	text := '.a { color: red; }\n'
	os.write_file(main, text) or { panic(err.msg()) }
	os.write_file(os.join_path(dir, 'vcss.config'), '[lint]\npasses = nope\n') or {
		panic(err.msg())
	}
	uri := path_to_uri(main)
	doc := new_document(uri, text, 1, text.hash())
	mut cache := new_lsp_config_cache()
	mut comp := vcss.new_compiler(vcss.CompileOptions{
		lint: true
	})
	payload := diagnostics_payload(doc, uri, 1, mut comp, mut cache, [dir])
	assert payload.contains('vcss.config:')
}

fn test_lsp_code_action_enable_flatten() {
	dir := temp_test_dir('action-flatten')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '.card {\n  &__title { color: red; }\n}\n'
	index := vcss.source_index(src, main)
	mut diagnostics := []json2.Any{}
	diagnostics << json2.Any(map[string]json2.Any{
		'code':    'unsupported'
		'message': '`&` concatenation (BEM) requires --flatten or a `/* @vcss: flatten */` header directive'
		'range':   lsp_range_map(1, 2, 1, 10)
	})
	context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any(diagnostics)
	})
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(1, 2, 1, 10)),
		index, map[string]string{}, context)
	titles := action_titles(actions)
	assert titles.any(it.contains('Enable flatten'))
	mut action_index := -1
	for i, title in titles {
		if title.contains('Enable flatten') {
			action_index = i
			break
		}
	}
	edits := action_edits(actions, action_index, path_to_uri(main))
	assert edits.len == 1
	item := any_map(edits[0])
	assert any_str(any_mget(item, 'newText')) == '/* @vcss: flatten */\n'
	start := any_map(any_mget(any_map(any_mget(item, 'range')), 'start'))
	assert any_int(any_mget(start, 'line')) == 0
}

fn test_lsp_code_action_enable_flatten_is_idempotent() {
	dir := temp_test_dir('action-flatten-existing')
	defer {
		remove_test_dir(dir)
	}
	main := os.join_path(dir, 'main.vcss')
	src := '/* @vcss: flatten */\n.card {\n  &__title { color: red; }\n}\n'
	index := vcss.source_index(src, main)
	mut diagnostics := []json2.Any{}
	diagnostics << json2.Any(map[string]json2.Any{
		'code':    'unsupported'
		'message': '`&` concatenation (BEM) requires --flatten or a `/* @vcss: flatten */` header directive'
		'range':   lsp_range_map(2, 2, 2, 10)
	})
	context := json2.Any(map[string]json2.Any{
		'diagnostics': json2.Any(diagnostics)
	})
	actions := code_actions_payload(main, src, json2.Any(lsp_range_map(2, 2, 2, 10)),
		index, map[string]string{}, context)
	assert !action_titles(actions).any(it.contains('Enable flatten'))
}

fn test_lsp_config_watch_republishes_open_documents() {
	dir := temp_test_dir('config-watch')
	defer { remove_test_dir(dir) }
	main := os.join_path(dir, 'main.vcss')
	text := '.a { color: red; }\n'
	os.write_file(main, text) or { panic(err.msg()) }
	uri := path_to_uri(main)
	mut docs := map[string]string{}
	docs[uri] = text
	mut versions := map[string]int{}
	versions[uri] = 3
	mut doc_cache := new_document_cache()
	mut roots := [dir]
	mut workspace_cache := vcss.new_workspace_cache()
	tasks := chan LspTask{cap: 4}
	mut state := ServerState{}
	params := json2.Any(map[string]json2.Any{
		'changes': json2.Any([
			json2.Any(map[string]json2.Any{
				'uri':  path_to_uri(os.join_path(dir, 'vcss.config'))
				'type': 2
			}),
		])
	})
	handle_lsp_message(RpcIn{
		method: 'workspace/didChangeWatchedFiles'
		params: params
	}, mut docs, mut versions, mut doc_cache, mut roots, mut workspace_cache, tasks, '0.1.0',
		mut state)
	task := <-tasks
	assert task.kind == .diagnostics
	assert task.uri == uri
	assert task.version == 3
	assert task.text == text
	assert task.roots == roots

	// A change to an unrelated file must not enqueue diagnostics.
	other := json2.Any(map[string]json2.Any{
		'changes': json2.Any([
			json2.Any(map[string]json2.Any{
				'uri':  path_to_uri(os.join_path(dir, 'other.vcss'))
				'type': 2
			}),
		])
	})
	handle_lsp_message(RpcIn{
		method: 'workspace/didChangeWatchedFiles'
		params: other
	}, mut docs, mut versions, mut doc_cache, mut roots, mut workspace_cache, tasks, '0.1.0',
		mut state)
	mut pending := LspTask{}
	assert tasks.try_pop(mut pending) == .not_ready
}
