module main

import json2
import os
import time
import vcss

fn sh(cmd string) os.Result {
	return os.exec(['sh', '-c', cmd])
}

fn test_cli() {
	dir := os.join_path(os.temp_dir(), 'vcss-cli-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	bin := os.join_path(dir, 'vcss')
	src_dir := os.dir(@FILE)
	build := sh('${@VEXE} -o "${bin}" "${src_dir}"')
	assert build.exit_code == 0, build.output

	// --version / --help
	r := sh('"${bin}" -V')
	assert r.exit_code == 0
	assert r.output.trim_space() == '0.1.0'
	r2 := sh('"${bin}" -h')
	assert r2.exit_code == 0
	assert r2.output.contains('@import')

	// stdin -> stdout
	inp := os.join_path(dir, 'a.vcss')
	os.write_file(inp, '$c: #06c;\n.a { color: #{$c}; }\n') or { panic(err.msg()) }
	r3 := sh('cat "${inp}" | "${bin}" -')
	assert r3.exit_code == 0
	assert r3.output.contains('color: #06c;')

	// -o creates parent dirs
	out := os.join_path(dir, 'sub', 'a.css')
	r4 := sh('"${bin}" "${inp}" -o "${out}"')
	assert r4.exit_code == 0
	assert os.read_file(out) or { '' } == '.a { color: #06c; }\n'

	// .css input is a usage error (code 2)
	css := os.join_path(dir, 'x.css')
	os.write_file(css, '.x { y: z; }') or { panic(err.msg()) }
	r5 := sh('"${bin}" "${css}"')
	assert r5.exit_code == 2

	// -o == input, including via ./ and a symlink (code 2)
	r6 := sh('"${bin}" "${inp}" -o "${inp}"')
	assert r6.exit_code == 2
	dot := os.join_path(dir, '.', 'a.vcss')
	r7 := sh('"${bin}" "${inp}" -o "${dot}"')
	assert r7.exit_code == 2
	link := os.join_path(dir, 'link.vcss')
	os.symlink(inp, link) or { panic(err.msg()) }
	r8 := sh('"${bin}" "${inp}" -o "${link}"')
	assert r8.exit_code == 2

	// compile error: output file is not touched (code 1)
	bad := os.join_path(dir, 'bad.vcss')
	os.write_file(bad, 'color: red;\n') or { panic(err.msg()) }
	keep := os.join_path(dir, 'keep.css')
	os.write_file(keep, 'KEEP') or { panic(err.msg()) }
	r9 := sh('"${bin}" "${bad}" -o "${keep}"')
	assert r9.exit_code == 1
	assert os.read_file(keep) or { '' } == 'KEEP'

	// unknown flag (code 2)
	r10 := sh('"${bin}" --nope "${inp}"')
	assert r10.exit_code == 2

	// empty --out is a usage error (code 2)
	r10b := sh('"${bin}" "${inp}" --out=')
	assert r10b.exit_code == 2

	// -- ends flags
	r11 := sh('"${bin}" -- "${inp}"')
	assert r11.exit_code == 0

	// fmt: stdout, --verify and idempotence
	fmt_src := os.join_path(dir, 'fmt.vcss')
	os.write_file(fmt_src, '.a{\ncolor:red;\n}\n') or { panic(err.msg()) }
	r12 := sh('"${bin}" fmt "${fmt_src}"')
	assert r12.exit_code == 0
	assert r12.output.contains('\tcolor:red;')
	r13 := sh('"${bin}" fmt --verify "${fmt_src}"')
	assert r13.exit_code == 1
	formatted := os.join_path(dir, 'formatted.vcss')
	os.write_file(formatted, r12.output) or { panic(err.msg()) }
	r14 := sh('"${bin}" fmt --verify "${formatted}"')
	assert r14.exit_code == 0

	// deps JSON and source map
	r15 := sh('"${bin}" --deps=json "${inp}"')
	assert r15.exit_code == 0
	assert r15.output.contains('a.vcss')
	map_out := os.join_path(dir, 'mapped.css')
	r16 := sh('"${bin}" --source-map -o "${map_out}" "${inp}"')
	assert r16.exit_code == 0
	assert os.exists(map_out + '.map')
	assert (os.read_file(map_out) or { '' }).contains('sourceMappingURL=')

	// --no-io and --root are enforced by the CLI
	loaded := os.join_path(dir, 'loaded.vcss')
	os.write_file(loaded, '@use "a.vcss";\n') or { panic(err.msg()) }
	r17 := sh('"${bin}" --no-io "${loaded}"')
	assert r17.exit_code == 1
	r18 := sh('"${bin}" --root "${dir}" "${loaded}"')
	assert r18.exit_code == 0
	r19 := sh('"${bin}" "${loaded}" -o "${inp}"')
	assert r19.exit_code == 2
	assert (os.read_file(inp) or { '' }).contains('#06c')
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

fn test_watch_picks_up_new_module_and_rebuilds() {
	dir := os.join_path(os.temp_dir(), 'vcss-watch-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	bin := os.join_path(dir, 'vcss')
	build := sh('${@VEXE} -o "${bin}" "${os.dir(@FILE)}"')
	assert build.exit_code == 0, build.output
	main_file := os.join_path(dir, 'main.vcss')
	part := os.join_path(dir, 'part.vcss')
	out := os.join_path(dir, 'out.css')
	os.write_file(main_file, '@use "part.vcss";\n.a { color: #{part.$brand}; }\n') or {
		panic(err.msg())
	}
	start := sh('"${bin}" --watch "${main_file}" -o "${out}" >"${dir}/log" 2>&1 & echo $!')
	pid := start.output.trim_space()
	defer {
		sh('kill ${pid} 2>/dev/null')
	}
	time.sleep(900 * time.millisecond)
	assert !os.exists(out)
	os.write_file(part, '$brand: red;\n.p { color: #{$brand}; }\n') or { panic(err.msg()) }
	time.sleep(1200 * time.millisecond)
	assert os.exists(out)
	assert (os.read_file(out) or { '' }).contains('color: red;')
	os.write_file(part, '$brand: blue;\n.p { color: #{$brand}; }\n') or { panic(err.msg()) }
	time.sleep(1200 * time.millisecond)
	assert (os.read_file(out) or { '' }).contains('color: blue;')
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
	build := sh('${@VEXE} -o "${bin}" "${os.dir(@FILE)}"')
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
