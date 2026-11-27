module vcss

import os

fn cc(src string) string {
	return compile(src, '<stdin>') or { panic(err.msg()) }
}

fn flat(src string) string {
	return compile_with_options(src, '<stdin>', CompileOptions{
		flatten: true
	}) or { panic(err.msg()) }
}

fn test_flatten_bem_and_media() {
	src := '.card, .panel {\n  color: red;\n  &__title { font-weight: bold; }\n  &--wide { width: 100%; }\n  &:hover { color: blue; }\n  & + & { margin: 0; }\n  @media (min-width: 40rem) {\n    color: green;\n    .icon { width: 2em; }\n  }\n}\n'
	out := flat(src)
	assert out.contains('.card__title, .panel__title {')
	assert out.contains('.card--wide, .panel--wide {')
	assert out.contains('.card:hover, .panel:hover {')
	assert out.contains('.card + .card, .card + .panel, .panel + .card, .panel + .panel {')
	assert out.contains('@media (min-width: 40rem) {')
	assert out.contains('.card .icon, .panel .icon {')
}

fn test_flatten_is_idempotent() {
	src := '.a { color: red; .b { x: y; } }\n'
	once := flat(src)
	twice := flat(once)
	assert once == twice
}

fn test_flatten_rejects_root_amp() {
	if _ := compile_with_options('& { color: red; }\n', '<stdin>', CompileOptions{
		flatten: true
	}) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('not allowed at the root')
	}
}

fn test_arithmetic_precedence_and_units() {
	src := '$base: 4px;\n$gap: $base * 2 + 1px;\n$ratio: 16px / 8px;\n$mod: 7 % 3;\n$x: (1 + 2) * 3;\n.a { gap: #{$gap}; ratio: #{$ratio}; mod: #{$mod}; x: #{$x}; }\n'
	out := cc(src)
	assert out.contains('gap: 9px;')
	assert out.contains('ratio: 2;')
	assert out.contains('mod: 1;')
	assert out.contains('x: 9;')
}

fn test_arithmetic_errors() {
	if _ := compile('$x: 1px + 1em;\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('different units')
	}
	if _ := compile('$x: 1 / 0;\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('division by zero')
	}
	if _ := compile('$x: 1.5 % 2;\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('integer')
	}
}

fn test_slice_and_negative_index() {
	src := '$l: [a, b, c, d, e];\n$s: $l[2..4];\n.x { a: #{$l[-1]}; b: #{$s[1]}; c: #{$s[-1]}; }\n'
	out := cc(src)
	assert out.contains('a: e;')
	assert out.contains('b: b;')
	assert out.contains('c: d;')
}

fn test_mixin_defaults_and_scope() {
	src := '@mixin button($bg: #333, $fg: #fff) {\n  background: #{$bg};\n  color: #{$fg};\n}\n.btn { @include button; }\n.btn-primary { @include button(#06c); }\n'
	out := cc(src)
	assert out.contains('.btn {')
	assert out.contains('background: #333;')
	assert out.contains('.btn-primary {')
	assert out.contains('background: #06c;')
	assert out.contains('color: #fff;')
}

fn test_mixin_arity_error() {
	if _ := compile('@mixin m($a) { x: #{$a}; }\n.a { @include m; }\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('expects at least 1')
	}
	if _ := compile('@mixin m($a) { x: #{$a}; }\n.a { @include m(1, 2); }\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('expects at most 1')
	}
}

fn test_mixin_does_not_see_caller_locals() {
	src := '@mixin m { color: #{$local}; }\n.a {\n  $local: red;\n  @include m;\n}\n'
	if _ := compile(src, '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('not defined')
	}
}

fn test_format_idempotent() {
	src := '.a{\ncolor:red;\n.b{\nx:y;\n}\n}\n'
	once := format_source(src, '<stdin>', '  ')!
	twice := format_source(once, '<stdin>', '  ')!
	assert once == twice
	assert once.contains('  color:red;')
	assert once.contains('    x:y;')
}

fn test_compile_result_deps() {
	dir := os.join_path(os.temp_dir(), 'vcss-deps-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	part := os.join_path(dir, 'part.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(part, '.p { x: y; }\n') or { panic(err.msg()) }
	os.write_file(main, '@load "part.vcss";\n') or { panic(err.msg()) }
	res := compile_file_result(main, CompileOptions{})!
	assert res.deps.len == 2
	assert res.deps[0].ends_with('main.vcss')
	assert res.deps[1].ends_with('part.vcss')
}
