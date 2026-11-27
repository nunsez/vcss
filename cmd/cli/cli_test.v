module main

import os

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
}
