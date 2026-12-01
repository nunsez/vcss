module tests

import os
import vcss

fn test_golden() {
	dir := os.join_path(os.dir(@FILE), 'golden')
	files := os.ls(dir) or { panic(err.msg()) }
	mut names := files.filter(it.ends_with('.vcss'))
	names.sort()
	assert names.len > 0, 'no golden inputs found'
	for name in names {
		inp := os.join_path(dir, name)
		exp := inp[..inp.len - 5] + '.expected.css'
		got := vcss.compile_file(inp) or { panic('${name}: ${err.msg()}') }
		want := os.read_file(exp) or { panic('${name}: ${err.msg()}') }
		assert got == want, '${name}: output does not match ${exp}'
		again := vcss.compile(want, '<golden>') or { panic('${name}: ${err.msg()}') }
		assert again == want, '${name}: output is not idempotent'
	}
}

fn test_forward_golden() {
	base := os.join_path(os.dir(@FILE), 'golden')
	for name in ['forward_show', 'forward_hide', 'forward_transitive'] {
		dir := os.join_path(base, name)
		inp := os.join_path(dir, 'main.vcss')
		exp := os.join_path(dir, 'expected.css')
		got := vcss.compile_file(inp) or { panic('${name}: ${err.msg()}') }
		want := os.read_file(exp) or { panic('${name}: ${err.msg()}') }
		assert got == want, '${name}: output does not match ${exp}'
		again := vcss.compile(want, '<golden>') or { panic('${name}: ${err.msg()}') }
		assert again == want, '${name}: output is not idempotent'
	}
}

// A bundle is one entry file plus @use/@forward: the golden pins the output
// order, load-once dedupe and the position of a raw .css module.
fn test_bundle_golden() {
	dir := os.join_path(os.dir(@FILE), 'golden', 'bundle')
	inp := os.join_path(dir, 'main.vcss')
	exp := os.join_path(dir, 'expected.css')
	got := vcss.compile_file(inp) or { panic('bundle: ${err.msg()}') }
	want := os.read_file(exp) or { panic('bundle: ${err.msg()}') }
	assert got == want, 'bundle: output does not match ${exp}'
	again := vcss.compile(want, '<golden>') or { panic('bundle: ${err.msg()}') }
	assert again == want, 'bundle: output is not idempotent'
}
