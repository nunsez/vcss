module vcsscli

import json2
import os

fn sh(cmd string) os.Result {
	return os.exec(['sh', '-c', cmd])
}

fn skip_posix_tests() bool {
	return os.getenv('VCSS_SKIP_POSIX_TESTS') != ''
}

fn cli_src_dir() string {
	return os.join_path(@VMODROOT, 'cmd', 'cli')
}

fn test_cli() {
	if skip_posix_tests() {
		return
	}
	dir := os.join_path(os.temp_dir(), 'vcss-cli-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	bin := os.join_path(dir, 'vcss')
	src_dir := cli_src_dir()
	build := sh('${@VEXE} -o "${bin}" "${src_dir}"')
	assert build.exit_code == 0, build.output

	// --version / --help
	r := sh('"${bin}" -V')
	assert r.exit_code == 0
	assert r.output.trim_space() == '0.1.0'
	r2 := sh('"${bin}" -h')
	assert r2.exit_code == 0
	assert r2.output.contains('@import')
	r2b := sh('"${bin}" lsp')
	assert r2b.exit_code == 2
	assert r2b.output.contains('not compiled in')

	// stdin -> stdout
	inp := os.join_path(dir, 'a.vcss')
	os.write_file(inp, '$c := #06c;\n.a { color: #{$c}; }\n') or { panic(err.msg()) }
	r3 := sh('cat "${inp}" | "${bin}" -')
	assert r3.exit_code == 0
	assert r3.output.contains('color: #06c;')
	r3_limit := sh('head -c 16777217 /dev/zero | "${bin}" -')
	assert r3_limit.exit_code == 1
	assert r3_limit.output.contains('input is too large')
	r3_fmt_limit := sh('head -c 16777217 /dev/zero | "${bin}" fmt -')
	assert r3_fmt_limit.exit_code == 1
	assert r3_fmt_limit.output.contains('input is too large')

	// transform --json is the embedding contract
	transform_req := os.join_path(dir, 'transform.json')
	os.write_file(transform_req, json2.encode(TransformRequest{
		filename:   inp
		source:     '$c := #06c;\n.a { color: #{$c}; }\n'
		source_map: true
	})) or { panic(err.msg()) }
	tr := sh('"${bin}" transform --json < "${transform_req}"')
	assert tr.exit_code == 0, tr.output
	tr_resp := json2.decode[TransformResponse](tr.output) or { panic(err.msg()) }
	assert tr_resp.css == '.a {\n  color: #06c;\n}\n'
	assert tr_resp.source_map != ''
	assert tr_resp.deps.len > 0
	assert tr_resp.errors.len == 0
	bad_req := os.join_path(dir, 'transform-bad.json')
	os.write_file(bad_req, json2.encode(TransformRequest{
		filename: inp
		source:   '.a { color: ; }'
	})) or { panic(err.msg()) }
	tb := sh('"${bin}" transform --json < "${bad_req}"')
	assert tb.exit_code == 1
	tb_resp := json2.decode[TransformResponse](tb.output) or { panic(err.msg()) }
	assert tb_resp.errors.len == 1
	assert tb_resp.errors[0].message.contains('declaration value is empty')
	ti := sh('printf \'{}\' | "${bin}" transform --json')
	assert ti.exit_code == 2
	ti_resp := json2.decode[TransformResponse](ti.output) or { panic(err.msg()) }
	assert ti_resp.errors.len == 1
	missing_source := sh('printf \'{"filename":"x.vcss"}\' | "${bin}" transform --json')
	assert missing_source.exit_code == 2
	missing_source_resp := json2.decode[TransformResponse](missing_source.output) or {
		panic(err.msg())
	}
	assert missing_source_resp.errors.len == 1
	assert missing_source_resp.errors[0].message.contains('source')
	unknown_req := os.join_path(dir, 'transform-unknown.json')
	os.write_file(unknown_req, '{"filename":"x.vcss","source":"","sorce":"typo"}') or {
		panic(err.msg())
	}
	unknown := sh('"${bin}" transform --json < "${unknown_req}"')
	assert unknown.exit_code == 2
	unknown_resp := json2.decode[TransformResponse](unknown.output) or { panic(err.msg()) }
	assert unknown_resp.errors.len == 1
	assert unknown_resp.errors[0].message.contains('unknown transform request field')
	version_req := os.join_path(dir, 'transform-version.json')
	os.write_file(version_req, '{"version":2,"filename":"x.vcss","source":""}') or {
		panic(err.msg())
	}
	version := sh('"${bin}" transform --json < "${version_req}"')
	assert version.exit_code == 2
	version_resp := json2.decode[TransformResponse](version.output) or { panic(err.msg()) }
	assert version_resp.errors.len == 1
	assert version_resp.errors[0].message.contains('version')

	// transform discovers .vcss.json5 root/aliases from the filename
	transform_cfg_dir := os.join_path(dir, 'transform-project')
	os.mkdir_all(os.join_path(transform_cfg_dir, 'src', 'tokens'), os.MkdirParams{}) or {
		panic(err.msg())
	}
	os.write_file(os.join_path(transform_cfg_dir, '.vcss.json5'),
		"{ root: 'src', aliases: { tokens: 'src/tokens' } }") or { panic(err.msg()) }
	os.write_file(os.join_path(transform_cfg_dir, 'src', 'tokens', 'colors.vcss'),
		'$brand := #0b5fff;\n') or { panic(err.msg()) }
	cfg_req := os.join_path(dir, 'transform-config.json')
	os.write_file(cfg_req, json2.encode(TransformRequest{
		filename: os.join_path(transform_cfg_dir, 'src', 'app.vcss')
		source:   '@use "tokens:colors.vcss" as c;\n.a { color: c.$brand; }\n'
	})) or { panic(err.msg()) }
	tc := sh('"${bin}" transform --json < "${cfg_req}"')
	assert tc.exit_code == 0, tc.output
	tc_resp := json2.decode[TransformResponse](tc.output) or { panic(err.msg()) }
	assert tc_resp.css.contains('#0b5fff')
	assert tc_resp.deps.len == 2

	// -o creates parent dirs
	out := os.join_path(dir, 'sub', 'a.css')
	r4 := sh('"${bin}" "${inp}" -o "${out}"')
	assert r4.exit_code == 0
	assert os.read_file(out) or { '' } == '.a {\n  color: #06c;\n}\n'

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
	assert r12.output.contains('\tcolor: red;')
	r13 := sh('"${bin}" fmt --verify "${fmt_src}"')
	assert r13.exit_code == 1
	formatted := os.join_path(dir, 'formatted.vcss')
	os.write_file(formatted, r12.output) or { panic(err.msg()) }
	r14 := sh('"${bin}" fmt --verify "${formatted}"')
	assert r14.exit_code == 0
	empty_fmt := os.join_path(dir, 'empty.vcss')
	os.write_file(empty_fmt, '') or { panic(err.msg()) }
	r_empty_fmt := sh('"${bin}" fmt --verify "${empty_fmt}"')
	assert r_empty_fmt.exit_code == 0
	r_empty_out := sh('"${bin}" fmt "${empty_fmt}"')
	assert r_empty_out.exit_code == 0
	assert r_empty_out.output == ''

	fmt_write := os.join_path(dir, 'fmt-write.vcss')
	os.write_file(fmt_write, '.a{\ncolor:red;\n}\n') or { panic(err.msg()) }
	r14w := sh('"${bin}" fmt -w "${fmt_write}"')
	assert r14w.exit_code == 0
	assert (os.read_file(fmt_write) or { '' }).contains('\tcolor: red;')
	r14v := sh('"${bin}" fmt --verify "${fmt_write}"')
	assert r14v.exit_code == 0

	// output files use normal permissions, not the 0600 temp-file mode
	perm_out := os.join_path(dir, 'perm.css')
	r_perm := sh('"${bin}" "${inp}" -o "${perm_out}"')
	assert r_perm.exit_code == 0
	perm_stat := os.stat(perm_out) or { panic(err.msg()) }
	assert int(perm_stat.mode) & 0o777 == 0o644

	// a restrictive umask applies to newly created output files
	umask_out := os.join_path(dir, 'umask.css')
	r_umask := sh('umask 077; "${bin}" "${inp}" -o "${umask_out}"')
	assert r_umask.exit_code == 0
	umask_stat := os.stat(umask_out) or { panic(err.msg()) }
	assert int(umask_stat.mode) & 0o777 == 0o600

	// deps JSON and source map
	r15 := sh('"${bin}" --deps=json "${inp}"')
	assert r15.exit_code == 0
	assert r15.output.contains('a.vcss')
	deps_out := os.join_path(dir, 'deps.css')
	r15b := sh('"${bin}" --deps -o "${deps_out}" "${inp}"')
	assert r15b.exit_code == 0
	assert !os.exists(deps_out)
	r15c := sh('"${bin}" --check --deps "${inp}"')
	assert r15c.exit_code == 0
	assert r15c.output.contains('a.vcss')
	r15d := sh('"${bin}" --deps --check "${inp}"')
	assert r15d.exit_code == 0
	map_out := os.join_path(dir, 'mapped.css')
	r16 := sh('"${bin}" --source-map -o "${map_out}" "${inp}"')
	assert r16.exit_code == 0
	assert os.exists(map_out + '.map')
	assert (os.read_file(map_out) or { '' }).contains('sourceMappingURL=')
	map_text := os.read_file(map_out + '.map') or { '' }
	assert map_text.contains('sourcesContent')
	assert map_text.contains('"a.vcss"')
	map_sub := os.join_path(dir, 'dist')
	os.mkdir_all(map_sub) or { panic(err.msg()) }
	map_sub_out := os.join_path(map_sub, 'out.css')
	r16b := sh('"${bin}" --source-map -o "${map_sub_out}" "${inp}"')
	assert r16b.exit_code == 0
	assert (os.read_file(map_sub_out + '.map') or { '' }).contains('../a.vcss')

	// a source map must not overwrite a raw CSS dependency
	map_dep := os.join_path(dir, 'protected.css.map')
	os.write_file(map_dep, 'KEEP') or { panic(err.msg()) }
	map_dep_entry := os.join_path(dir, 'mapdep.vcss')
	os.write_file(map_dep_entry, '@use "protected.css.map";\n') or { panic(err.msg()) }
	r_map_dep := sh('"${bin}" --source-map -o "${os.join_path(dir, 'protected.css')}" "${map_dep_entry}"')
	assert r_map_dep.exit_code == 2
	assert (os.read_file(map_dep) or { '' }) == 'KEEP'

	bad_out := os.join_path(dir, 'bad-out')
	os.mkdir_all(bad_out) or { panic(err.msg()) }
	bad_map := bad_out + '.map'
	os.write_file(bad_map, 'old map') or { panic(err.msg()) }
	r_map_rollback := sh('"${bin}" --source-map -o "${bad_out}" "${inp}"')
	assert r_map_rollback.exit_code == 1
	assert (os.read_file(bad_map) or { '' }) == 'old map'

	// --root is enforced by the CLI
	loaded := os.join_path(dir, 'loaded.vcss')
	os.write_file(loaded, '@use "a.vcss";\n') or { panic(err.msg()) }
	r18 := sh('"${bin}" --root "${dir}" "${loaded}"')
	assert r18.exit_code == 0
	r19 := sh('"${bin}" "${loaded}" -o "${inp}"')
	assert r19.exit_code == 2
	assert (os.read_file(inp) or { '' }).contains('#06c')

	// warnings are kept when a hard error follows
	warn_bad := os.join_path(dir, 'warn-bad.vcss')
	os.write_file(warn_bad, '@warn "careful";\n@error "boom";\n') or { panic(err.msg()) }
	r_warn_bad := sh('"${bin}" "${warn_bad}"')
	assert r_warn_bad.exit_code == 1
	assert r_warn_bad.output.contains('warning: careful')
	assert r_warn_bad.output.contains('error: boom')

	// --max-warnings and --warnings-as-errors
	warn_ok := os.join_path(dir, 'warn-ok.vcss')
	os.write_file(warn_ok, '@warn "careful";\n.a { color: red; }\n') or { panic(err.msg()) }
	r_warn_check := sh('"${bin}" --check "${warn_ok}"')
	assert r_warn_check.exit_code == 0
	assert r_warn_check.output.contains('warning: careful')
	r_warn_max0 := sh('"${bin}" --check --max-warnings=0 "${warn_ok}"')
	assert r_warn_max0.exit_code == 1
	assert r_warn_max0.output.contains('too many warnings: 1 (max 0)')
	r_warn_max1 := sh('"${bin}" --check --max-warnings=1 "${warn_ok}"')
	assert r_warn_max1.exit_code == 0
	r_warn_werr := sh('"${bin}" --check --warnings-as-errors "${warn_ok}"')
	assert r_warn_werr.exit_code == 1
	assert r_warn_werr.output.contains('error: careful')
	assert r_warn_werr.output.contains('warnings treated as errors')
	warn_out := os.join_path(dir, 'warn-out.css')
	r_warn_write := sh('"${bin}" --max-warnings=0 "${warn_ok}" -o "${warn_out}"')
	assert r_warn_write.exit_code == 1
	assert !os.exists(warn_out)
	r_warn_bad_max := sh('"${bin}" --max-warnings=-1 "${warn_ok}"')
	assert r_warn_bad_max.exit_code == 2
	r_warn_bad_max2 := sh('"${bin}" --max-warnings=abc "${warn_ok}"')
	assert r_warn_bad_max2.exit_code == 2

	// --diagnostics=json
	r_diag := sh('"${bin}" --diagnostics=json "${warn_ok}"')
	assert r_diag.exit_code == 0
	diag := json2.decode[JsonDiagnosticsReport](r_diag.output) or {
		panic('bad diagnostics json: ${r_diag.output}')
	}
	assert diag.version == 1
	assert diag.error_count == 0
	assert diag.warning_count == 1
	assert diag.diagnostics.len == 1
	assert diag.diagnostics[0].severity == 'warning'
	assert diag.diagnostics[0].category == 'user'
	assert diag.diagnostics[0].code == 'user'
	assert diag.diagnostics[0].message == 'careful'
	assert diag.diagnostics[0].path.ends_with('warn-ok.vcss')
	diag_warn_part := os.join_path(dir, 'diag-warn-part.vcss')
	diag_warn_main := os.join_path(dir, 'diag-warn-main.vcss')
	os.write_file(diag_warn_part, '@warn "from module";\n') or { panic(err.msg()) }
	os.write_file(diag_warn_main, '@use "diag-warn-part.vcss";\n') or { panic(err.msg()) }
	r_diag_warn_mod := sh('"${bin}" --diagnostics=json "${diag_warn_main}"')
	assert r_diag_warn_mod.exit_code == 0
	diag_warn_mod := json2.decode[JsonDiagnosticsReport](r_diag_warn_mod.output) or {
		panic('bad diagnostics json: ${r_diag_warn_mod.output}')
	}
	assert diag_warn_mod.warning_count == 1
	assert diag_warn_mod.diagnostics[0].includes.len == 1
	assert diag_warn_mod.diagnostics[0].includes[0].path.ends_with('diag-warn-main.vcss')
	assert diag_warn_mod.diagnostics[0].includes[0].line == 1

	r_diag_clean := sh('"${bin}" --diagnostics=json "${inp}"')
	assert r_diag_clean.exit_code == 0
	diag_clean := json2.decode[JsonDiagnosticsReport](r_diag_clean.output) or {
		panic('bad diagnostics json: ${r_diag_clean.output}')
	}
	assert diag_clean.error_count == 0
	assert diag_clean.warning_count == 0
	assert diag_clean.diagnostics.len == 0
	diag_err_file := os.join_path(dir, 'diag-err.vcss')
	os.write_file(diag_err_file, '@error "boom";\n') or { panic(err.msg()) }
	r_diag_err := sh('"${bin}" --diagnostics=json "${diag_err_file}"')
	assert r_diag_err.exit_code == 1
	diag_err := json2.decode[JsonDiagnosticsReport](r_diag_err.output) or {
		panic('bad diagnostics json: ${r_diag_err.output}')
	}
	assert diag_err.error_count == 1
	assert diag_err.warning_count == 0
	assert diag_err.diagnostics[0].severity == 'error'
	assert diag_err.diagnostics[0].code == 'user'
	assert diag_err.diagnostics[0].message == 'boom'
	r_diag_werr := sh('"${bin}" --diagnostics=json --warnings-as-errors "${warn_ok}"')
	assert r_diag_werr.exit_code == 1
	diag_werr := json2.decode[JsonDiagnosticsReport](r_diag_werr.output) or {
		panic('bad diagnostics json: ${r_diag_werr.output}')
	}
	assert diag_werr.warning_count == 1
	assert diag_werr.diagnostics[0].severity == 'error'
	r_diag_max := sh('"${bin}" --diagnostics=json --max-warnings=0 "${warn_ok}"')
	assert r_diag_max.exit_code == 1
	diag_max := json2.decode[JsonDiagnosticsReport](r_diag_max.output) or {
		panic('bad diagnostics json: ${r_diag_max.output}')
	}
	assert diag_max.warning_count == 1
	assert diag_max.diagnostics[0].severity == 'warning'
	r_diag_out := sh('"${bin}" --diagnostics=json -o "${dir}/diag.json" "${warn_ok}"')
	assert r_diag_out.exit_code == 2
	r_diag_deps := sh('"${bin}" --diagnostics=json --deps "${warn_ok}"')
	assert r_diag_deps.exit_code == 2
	r_diag_bad := sh('"${bin}" --diagnostics=xml "${warn_ok}"')
	assert r_diag_bad.exit_code == 2

	// --deps works on sources that do not compile
	deps_bad := os.join_path(dir, 'deps-bad.vcss')
	os.write_file(deps_bad, '@use "missing.vcss";\n') or { panic(err.msg()) }
	r_deps_bad := sh('"${bin}" --deps "${deps_bad}"')
	assert r_deps_bad.exit_code == 0
	assert r_deps_bad.output.contains('missing.vcss')
	r_deps_bad_json := sh('"${bin}" --deps=json "${deps_bad}"')
	assert r_deps_bad_json.exit_code == 0
	assert r_deps_bad_json.output.contains('missing.vcss')
	r_deps_bad_check := sh('"${bin}" --check --deps "${deps_bad}"')
	assert r_deps_bad_check.exit_code == 1
	assert r_deps_bad_check.output.contains('missing.vcss')

	// --deps respects --root
	root_dir := os.join_path(dir, 'root')
	os.mkdir_all(root_dir, os.MkdirParams{}) or { panic(err.msg()) }
	rooted := os.join_path(root_dir, 'main.vcss')
	os.write_file(rooted, '@use "../outside.vcss";\n') or { panic(err.msg()) }
	r_deps_root := sh('"${bin}" --deps --root "${root_dir}" "${rooted}"')
	assert r_deps_root.exit_code == 0
	assert !r_deps_root.output.contains('outside.vcss')

	// --filename is stdin-only
	r_filename := sh('"${bin}" --filename virtual.vcss "${inp}"')
	assert r_filename.exit_code == 2
	assert r_filename.output.contains('--filename')

	// fmt usage errors show fmt-specific help
	r_fmt_usage := sh('"${bin}" fmt --nope')
	assert r_fmt_usage.exit_code == 2
	assert r_fmt_usage.output.contains('usage: vcss fmt')
	fmt_css := os.join_path(dir, 'fmt.css')
	os.write_file(fmt_css, '.a{color:red;}\n') or { panic(err.msg()) }
	r_fmt_css := sh('"${bin}" fmt "${fmt_css}"')
	assert r_fmt_css.exit_code == 2
	assert r_fmt_css.output.contains('input must be a .vcss file')
	r_fmt_css_stdin := sh('echo \'.a{color:red;}\' | "${bin}" fmt - --filename app.css')
	assert r_fmt_css_stdin.exit_code == 0
	assert r_fmt_css_stdin.output.contains('.a {')

	// normalized subcommands and one --json switch
	r_build := sh('"${bin}" build "${inp}"')
	assert r_build.exit_code == 0
	assert r_build.output.contains('.a {')
	r_check := sh('"${bin}" check "${inp}"')
	assert r_check.exit_code == 0
	r_check_json := sh('"${bin}" check --json "${inp}"')
	assert r_check_json.exit_code == 0
	assert r_check_json.output.contains('"version"')
	r_deps_json := sh('"${bin}" deps --json "${inp}"')
	assert r_deps_json.exit_code == 0
	assert r_deps_json.output.contains(inp)
	r_lint_json_alias := sh('"${bin}" lint --json "${inp}"')
	assert r_lint_json_alias.exit_code == 0
	assert r_lint_json_alias.output.contains('"diagnostic_count"')

	// source maps require a written CSS file
	r_sm_check := sh('"${bin}" --check --source-map "${inp}"')
	assert r_sm_check.exit_code == 2
	assert r_sm_check.output.contains('cannot be combined')
	r_sm_deps := sh('"${bin}" --deps --source-map "${inp}"')
	assert r_sm_deps.exit_code == 0

	// .vcss.json5 is discovered from the input path and gates warnings
	cfg_dir := os.join_path(dir, 'project')
	cfg_src := os.join_path(cfg_dir, 'src')
	os.mkdir_all(cfg_src, os.MkdirParams{}) or { panic(err.msg()) }
	os.write_file(os.join_path(cfg_dir, '.vcss.json5'), '{
		// JSON5 comments, unquoted keys and a trailing comma are accepted
		"root": "src",
		"aliases": { "tokens": "src/tokens" },
		"warnings": { "asErrors": true },
	}') or { panic(err.msg()) }
	os.mkdir_all(os.join_path(cfg_src, 'tokens'), os.MkdirParams{}) or {
		panic(err.msg())
	}
	os.write_file(os.join_path(cfg_src, 'tokens', 'colors.vcss'), '$brand := red;\n') or {
		panic(err.msg())
	}
	cfg_app := os.join_path(cfg_src, 'app.vcss')
	os.write_file(cfg_app, '@warn "config warning";\n.a { x: y; }\n') or {
		panic(err.msg())
	}
	r_cfg := sh('"${bin}" --check "${cfg_app}"')
	assert r_cfg.exit_code == 1
	assert r_cfg.output.contains('config warning')
	alias_app := os.join_path(cfg_src, 'alias.vcss')
	os.write_file(alias_app, '@use "tokens:colors.vcss" as t;\n.a { color: t.$brand; }\n') or {
		panic(err.msg())
	}
	r_alias := sh('"${bin}" --check "${alias_app}"')
	assert r_alias.exit_code == 0, r_alias.output

	// root & is rejected
	root_amp := os.join_path(dir, 'root-amp.vcss')
	os.write_file(root_amp, '& { color: red; }\n') or { panic(err.msg()) }
	r_root_amp := sh('"${bin}" "${root_amp}"')
	assert r_root_amp.exit_code == 1
	assert r_root_amp.output.contains('not allowed at the root')

	// lint is opt-in and does not change a normal build
	lint_src := os.join_path(dir, 'lint.vcss')
	os.write_file(lint_src, 'a {\n\tcolr: red;\n\tcolor: red;\n\tcolor: blue;\n}\nb { }\n') or {
		panic(err.msg())
	}
	r_build_lint := sh('"${bin}" "${lint_src}"')
	assert r_build_lint.exit_code == 0
	lint_css := os.join_path(dir, 'lint.css')
	os.write_file(lint_css, '.a { colr: red; }\n') or { panic(err.msg()) }
	r_lint_css := sh('"${bin}" lint "${lint_css}"')
	assert r_lint_css.exit_code == 2
	assert r_lint_css.output.contains('input must be a .vcss file')
	r_lint := sh('"${bin}" lint "${lint_src}"')
	assert r_lint.exit_code == 1
	assert r_lint.output.contains('[unknown-property]')
	assert r_lint.output.contains('[duplicate-property]')
	assert r_lint.output.contains('[empty-rule]')
	r_lint_filename := sh('printf \'a { colr: red; }\\n\' | "${bin}" lint --filename src/app.vcss -')
	assert r_lint_filename.exit_code == 1
	assert r_lint_filename.output.contains('src/app.vcss:1:')
	assert !r_lint_filename.output.contains('<stdin>')
	filename_cfg := os.join_path(dir, 'filename-config.vcss.json5')
	os.write_file(filename_cfg, '{ lint: { rules: ["unknown-property"], overrides: [{ files: ["src/*.vcss"], rules: ["important"] }] } }') or {
		panic(err.msg())
	}
	r_lint_filename_override := sh('cd "${dir}" && printf \'a { color: red !important; }\\n\' | "${bin}" lint --config filename-config.vcss.json5 --filename src/app.vcss -')
	assert r_lint_filename_override.exit_code == 1
	assert r_lint_filename_override.output.contains('src/app.vcss:1:')
	assert r_lint_filename_override.output.contains('[important]')
	r_lint_empty := sh('"${bin}" lint --rules empty-rule "${lint_src}"')
	assert r_lint_empty.exit_code == 1
	assert r_lint_empty.output.contains('[empty-rule]')
	assert !r_lint_empty.output.contains('[unknown-property]')
	r_lint_ignore := sh('"${bin}" lint --ignore empty-rule "${lint_src}"')
	assert r_lint_ignore.exit_code == 1
	assert !r_lint_ignore.output.contains('[empty-rule]')
	r_lint_json := sh('"${bin}" lint --format=json "${lint_src}"')
	assert r_lint_json.exit_code == 1
	lint_report := json2.decode[LintJsonReport](r_lint_json.output) or {
		panic('invalid lint JSON')
	}
	assert lint_report.diagnostic_count == 3
	r_lint_max := sh('"${bin}" lint --max-warnings=3 "${lint_src}"')
	assert r_lint_max.exit_code == 0
	r_lint_max_one := sh('"${bin}" lint --max-warnings=1 "${lint_src}"')
	assert r_lint_max_one.exit_code == 1
	r_lint_bad_rule := sh('"${bin}" lint --rules nope "${lint_src}"')
	assert r_lint_bad_rule.exit_code == 2
	lint_bad := os.join_path(dir, 'lint-bad.vcss')
	os.write_file(lint_bad, 'a { color: red; } }\n') or { panic(err.msg()) }
	r_lint_bad := sh('"${bin}" lint "${lint_bad}"')
	assert r_lint_bad.exit_code == 1

	lint_v2 := os.join_path(dir, 'lint-v2.vcss')
	os.write_file(lint_v2, 'a {\n\t$unused := 1;\n\tcolor: red !important;\n}\n@made-up {\n\tb { color: red; }\n}\n') or {
		panic(err.msg())
	}
	r_lint_v2 := sh('"${bin}" lint --rules=all "${lint_v2}"')
	assert r_lint_v2.exit_code == 1
	assert r_lint_v2.output.contains('[important]')
	assert r_lint_v2.output.contains('[unused-variable]')
	assert r_lint_v2.output.contains('[unknown-at-rule]')
	lint_cfg := os.join_path(dir, '.vcss.json5')
	os.write_file(lint_cfg, '{ lint: { rules: ["important"], ignore: [] } }') or { panic(err.msg()) }
	r_lint_cfg := sh('"${bin}" lint --config "${lint_cfg}" "${lint_v2}"')
	assert r_lint_cfg.exit_code == 1
	assert r_lint_cfg.output.contains('[important]')
	assert !r_lint_cfg.output.contains('[unused-variable]')
	r_lint_cfg_discover := sh('cd "${dir}" && "${bin}" lint lint-v2.vcss')
	assert r_lint_cfg_discover.exit_code == 1
	assert r_lint_cfg_discover.output.contains('[important]')
	assert !r_lint_cfg_discover.output.contains('[unknown-at-rule]')
	lint_bad_cfg := os.join_path(dir, 'bad-config.vcss.json5')
	os.write_file(lint_bad_cfg, '{ lint: { rules: ["nope"] } }') or { panic(err.msg()) }
	r_lint_bad_cfg := sh('"${bin}" lint --config "${lint_bad_cfg}" "${lint_v2}"')
	assert r_lint_bad_cfg.exit_code == 2
	lint_sev_cfg := os.join_path(dir, 'severity-config.vcss.json5')
	os.write_file(lint_sev_cfg, '{ lint: { rules: ["important"], severity: { important: "error" } } }') or {
		panic(err.msg())
	}
	r_lint_sev := sh('"${bin}" lint --config "${lint_sev_cfg}" "${lint_v2}"')
	assert r_lint_sev.exit_code == 1
	assert r_lint_sev.output.contains('error:')
	lint_hint_cfg := os.join_path(dir, 'hint-config.vcss.json5')
	os.write_file(lint_hint_cfg, '{ lint: { rules: ["important"], severity: { important: "hint" } } }') or {
		panic(err.msg())
	}
	r_lint_hint := sh('"${bin}" lint --config "${lint_hint_cfg}" "${lint_v2}"')
	assert r_lint_hint.exit_code == 1
	assert r_lint_hint.output.contains('hint:')
	lint_off_cfg := os.join_path(dir, 'off-config.vcss.json5')
	os.write_file(lint_off_cfg, '{ lint: { rules: ["important"], severity: { important: "off" } } }') or {
		panic(err.msg())
	}
	r_lint_off := sh('"${bin}" lint --config "${lint_off_cfg}" "${lint_v2}"')
	assert r_lint_off.exit_code == 0
	lint_bad_sev := os.join_path(dir, 'bad-severity.vcss.json5')
	os.write_file(lint_bad_sev, '{ lint: { rules: ["important"], severity: { important: "nope" } } }') or {
		panic(err.msg())
	}
	r_lint_bad_sev := sh('"${bin}" lint --config "${lint_bad_sev}" "${lint_v2}"')
	assert r_lint_bad_sev.exit_code == 2
	lint_dir := os.join_path(dir, 'lint-dir')
	os.mkdir_all(os.join_path(lint_dir, 'nested'), os.MkdirParams{}) or { panic(err.msg()) }
	os.write_file(os.join_path(lint_dir, 'a.vcss'), 'a { color: red !important; }\n') or {
		panic(err.msg())
	}
	os.write_file(os.join_path(lint_dir, 'nested', 'b.vcss'), 'b { color: blue !important; }\n') or {
		panic(err.msg())
	}
	r_lint_dir := sh('"${bin}" lint --rules=important "${lint_dir}"')
	assert r_lint_dir.exit_code == 1
	assert r_lint_dir.output.contains('a.vcss')
	assert r_lint_dir.output.contains('b.vcss')
	r_lint_dir_json := sh('"${bin}" lint --rules=important --format=json "${lint_dir}"')
	assert r_lint_dir_json.exit_code == 1
	dir_report := json2.decode[LintJsonReport](r_lint_dir_json.output) or {
		panic('invalid directory lint JSON')
	}
	assert dir_report.diagnostic_count == 2

	parent_dir := os.join_path(dir, 'parent-config')
	child_dir := os.join_path(parent_dir, 'child')
	os.mkdir_all(child_dir, os.MkdirParams{}) or { panic(err.msg()) }
	os.write_file(os.join_path(parent_dir, '.vcss.json5'), '{ lint: { rules: ["important"] } }') or {
		panic(err.msg())
	}
	child_file := os.join_path(child_dir, 'child.vcss')
	os.write_file(child_file, 'a { color: red !important; }\n') or { panic(err.msg()) }
	r_parent_cfg := sh('cd "${child_dir}" && "${bin}" lint child.vcss')
	assert r_parent_cfg.exit_code == 1
	assert r_parent_cfg.output.contains('[important]')
	assert !r_parent_cfg.output.contains('[unknown-property]')

	override_file := os.join_path(dir, 'override.vcss')
	os.write_file(override_file, 'a { colr: red !important; }\n') or { panic(err.msg()) }
	override_cfg := os.join_path(dir, 'override-config.vcss.json5')
	os.write_file(override_cfg, '{ lint: { rules: ["important"], overrides: [{ files: ["override.vcss"], rules: ["unknown-property"] }] } }') or {
		panic(err.msg())
	}
	r_override := sh('"${bin}" lint --config "${override_cfg}" "${override_file}"')
	assert r_override.exit_code == 1
	assert r_override.output.contains('[unknown-property]')
	assert !r_override.output.contains('[important]')
	// A relative --config path must still resolve override globs.
	r_override_rel := sh('cd "${dir}" && "${bin}" lint --config ./override-config.vcss.json5 override.vcss')
	assert r_override_rel.exit_code == 1
	assert r_override_rel.output.contains('[unknown-property]')
	assert !r_override_rel.output.contains('[important]')

	baseline := os.join_path(dir, 'lint-baseline.json')
	r_write_baseline := sh('"${bin}" lint --rules=all --write-baseline "${baseline}" "${lint_v2}"')
	assert r_write_baseline.exit_code == 0
	assert os.exists(baseline)
	r_baseline := sh('"${bin}" lint --rules=all --baseline "${baseline}" "${lint_v2}"')
	assert r_baseline.exit_code == 0
	assert r_baseline.output.trim_space() == ''

	baseline_dir := os.join_path(dir, 'baselines')
	os.mkdir_all(baseline_dir, os.MkdirParams{}) or { panic(err.msg()) }
	nested_baseline := os.join_path(baseline_dir, 'lint-baseline.json')
	r_write_nested := sh('"${bin}" lint --rules=all --write-baseline "${nested_baseline}" "${lint_v2}"')
	assert r_write_nested.exit_code == 0
	r_nested_baseline := sh('"${bin}" lint --rules=all --baseline "${nested_baseline}" "${lint_v2}"')
	assert r_nested_baseline.exit_code == 0
	assert r_nested_baseline.output.trim_space() == ''
	json_baseline := os.join_path(baseline_dir, 'lint-baseline-json.json')
	r_json_baseline := sh('"${bin}" lint --rules=all --format=json --write-baseline "${json_baseline}" "${lint_v2}"')
	assert r_json_baseline.exit_code == 0
	assert r_json_baseline.output.contains(json_baseline)
	assert r_json_baseline.output.contains('"findings"')

	workspace_dir := os.join_path(dir, 'workspace-custom')
	os.mkdir_all(workspace_dir, os.MkdirParams{}) or { panic(err.msg()) }
	os.write_file(os.join_path(workspace_dir, 'tokens.vcss'), ':root { --brand: red; }\n') or {
		panic(err.msg())
	}
	os.write_file(os.join_path(workspace_dir, 'use.vcss'), 'a { color: var(--brand); }\n') or {
		panic(err.msg())
	}
	r_workspace := sh('"${bin}" lint --rules=undefined-custom-property "${workspace_dir}"')
	assert r_workspace.exit_code == 0
}

fn test_depfile_escapes_make_specials() {
	assert depfile('out file.css', ['a b.vcss', 'a#b.vcss', 'a$b.vcss']) == 'out\\ file.css: a\\ b.vcss a\\#b.vcss a$$b.vcss'
}

fn test_run_returns_exit_codes() {
	assert run(['vcss', '-V']) == 0
	assert run(['vcss', '--nope']) == 2
	assert run(['vcss', 'lsp']) == 2
}

fn test_dep_escape_backslash_first() {
	assert dep_escape('C:\\styles\\a b.vcss') == 'C:\\\\styles\\\\a\\ b.vcss'
}

fn test_apply_project_config_aliases() {
	dir := os.join_path(os.temp_dir(), 'vcss-cli-config-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'src'), os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, '.vcss.json5'), "{ aliases: { tokens: 'src/tokens' } }") or {
		panic(err.msg())
	}
	input := os.join_path(dir, 'src', 'a.vcss')
	os.write_file(input, '.a { x: y; }') or { panic(err.msg()) }
	mut opts := Options{
		inputs: [input]
	}
	apply_project_config(mut opts)!
	assert opts.aliases['tokens'] == os.join_path(dir, 'src', 'tokens')
}
