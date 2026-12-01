module tests

import os
import vcss

const fuzz_chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789$@#{}[]();:,."\'\\/ \t\n-_%+*'

struct FuzzState {
mut:
	value u64
}

fn (mut s FuzzState) next() u64 {
	s.value ^= s.value << 13
	s.value ^= s.value >> 7
	s.value ^= s.value << 17
	return s.value
}

fn test_fuzz_short_inputs_do_not_panic() {
	mut state := FuzzState{
		value: u64(0x9e3779b97f4a7c15)
	}
	iters := os.getenv('FUZZ_ITERS').int()
	count := if iters > 0 { iters } else { 5000 }
	for _ in 0 .. count {
		state.next()
		length := int(state.next() % 64)
		mut src := ''
		for _ in 0 .. length {
			state.next()
			idx := int(state.next() % u64(fuzz_chars.len))
			src += fuzz_chars[idx..idx + 1]
		}
		_ := vcss.compile(src, '<fuzz>') or { continue }
	}
}

fn test_fuzz_module_directives_do_not_panic() {
	dir := os.join_path(os.temp_dir(), 'vcss-fuzz-modules-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'a.vcss'), '$x: 1 !default;\n@mixin m($v: 1) { .a { v: #{$v}; } }\n') or {
		panic(err.msg())
	}
	os.write_file(os.join_path(dir, 'b.vcss'), '@forward "a.vcss" show $x, m;\n.b { v: 2; }\n') or {
		panic(err.msg())
	}
	os.write_file(os.join_path(dir, 'raw.css'), '.raw { x: y; }\n') or { panic(err.msg()) }
	seeds := [
		'@use "a.vcss";\n',
		'@use "a.vcss" as t;\n',
		'@use "a.vcss" with ($x: 2);\n',
		'@use "b.vcss";\n',
		'@use "raw.css";\n',
		'@use "vcss:list";\n',
		'@forward "a.vcss" show $x;\n',
		'@forward "a.vcss" as p-*;\n',
		'@mixin c { @content; }\n',
		'@mixin d($v) { @content($v); }\n',
		'@include c { .c { v: 1; } }\n',
		'@include d(2) using ($v) { .d { v: #{$v}; } }\n',
		'$l: [1, 2, 3];\n',
		'.x { v: #{list.to-text($l, "-")}; }\n',
		'@each $i in [1..2] { .e-#{$i} { v: #{$i}; } }\n',
		'@content;\n',
		'@include nope;\n',
		'@use "missing.vcss";\n',
	]
	mut state := FuzzState{
		value: u64(0x2545f4914f6cdd1d)
	}
	mut count := os.getenv('FUZZ_ITERS').int()
	if count <= 0 {
		count = 1500
	}
	main := os.join_path(dir, 'main.vcss')
	for _ in 0 .. count {
		state.next()
		mut src := ''
		parts := 1 + int(state.next() % 6)
		for _ in 0 .. parts {
			state.next()
			src += seeds[int(state.next() % u64(seeds.len))]
		}
		_ := vcss.compile_result(src, main) or { continue }
	}
}
