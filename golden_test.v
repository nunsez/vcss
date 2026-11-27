module vcss

import os

fn test_golden() {
	dir := os.join_path(os.dir(@FILE), 'tests', 'golden')
	files := os.ls(dir) or { panic(err.msg()) }
	mut names := files.filter(it.ends_with('.vcss'))
	names.sort()
	assert names.len > 0, 'no golden inputs found'
	for name in names {
		inp := os.join_path(dir, name)
		exp := inp[..inp.len - 5] + '.expected.css'
		got := compile_file(inp) or { panic('${name}: ${err.msg()}') }
		want := os.read_file(exp) or { panic('${name}: ${err.msg()}') }
		assert got == want, '${name}: output does not match ${exp}'
		again := compile(want, '<golden>') or { panic('${name}: ${err.msg()}') }
		assert again == want, '${name}: output is not idempotent'
	}
}

fn test_forward_golden() {
	base := os.join_path(os.dir(@FILE), 'tests', 'golden')
	for name in ['forward_show', 'forward_hide', 'forward_transitive'] {
		dir := os.join_path(base, name)
		inp := os.join_path(dir, 'main.vcss')
		exp := os.join_path(dir, 'expected.css')
		got := compile_file(inp) or { panic('${name}: ${err.msg()}') }
		want := os.read_file(exp) or { panic('${name}: ${err.msg()}') }
		assert got == want, '${name}: output does not match ${exp}'
		again := compile(want, '<golden>') or { panic('${name}: ${err.msg()}') }
		assert again == want, '${name}: output is not idempotent'
	}
}
