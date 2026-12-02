module tests

import os
import vcss

fn flat_cc(src string) string {
	return vcss.compile(src, '<stdin>') or { panic(err.msg()) }
}

fn flat_out(src string) string {
	return vcss.compile(src, '<stdin>', flatten: true) or { panic(err.msg()) }
}

fn test_flatten_bem_and_media() {
	src := '.card, .panel {\n  color: red;\n  &__title { font-weight: bold; }\n  &--wide { width: 100%; }\n  &:hover { color: blue; }\n  & + & { margin: 0; }\n  @media (min-width: 40rem) {\n    color: green;\n    .icon { width: 2em; }\n  }\n}\n'
	out := flat_out(src)
	assert out.contains('.card__title, .panel__title { font-weight: bold; }')
	assert out.contains('.card--wide, .panel--wide { width: 100%; }')
	assert out.contains('.card:hover, .panel:hover { color: blue; }')
	assert out.contains('.card + .card, .card + .panel, .panel + .card, .panel + .panel { margin: 0; }')
	assert out.contains('@media (min-width: 40rem) {')
	assert out.contains('.card .icon, .panel .icon { width: 2em; }')
}

fn test_flatten_media_indentation() {
	src := '.card {\n  color: red;\n  @media (min-width: 40rem) {\n    color: green;\n    .icon { width: 2em; }\n  }\n}\n'
	out := flat_out(src)
	expected := '.card {\n  color: red;\n}\n@media (min-width: 40rem) {\n  .card {\n    color: green;\n  }\n  .card .icon { width: 2em; }\n}\n'
	assert out == expected
}

fn test_flatten_starting_style_is_group() {
	src := '.a { color: red; @starting-style { color: blue; } }\n'
	out := flat_out(src)
	assert out.contains('@starting-style {')
	assert out.contains('.a {')
	assert out.contains('color: blue;')
}

fn test_flatten_preserves_empty_rules() {
	src := '.a {}\n@media (min-width: 1px) {}\n.b {$x := 1; }\n.c { @if 1 == 2 { x: y; } }\n'
	out := flat_out(src)
	assert out.contains('.a {\n}')
	assert out.contains('@media (min-width: 1px) {\n}')
	assert out.contains('.b {\n}')
	assert out.contains('.c {\n}')
}

fn test_flatten_preserves_root_atrule_order() {
	src := '@charset "utf-8";\n@import url("reset.css");\n@namespace svg url("http://www.w3.org/2000/svg");\n/* first */\n@font-face { font-family: X; src: url(x.woff2); }\n.a { x: y; }\n@keyframes k { from { opacity: 0; } to { opacity: 1; } }\n/* last */\n'
	out := flat_out(src)
	charset := out.index('@charset') or { -1 }
	import_at := out.index('@import') or { -1 }
	namespace_at := out.index('@namespace') or { -1 }
	first_comment := out.index('/* first */') or { -1 }
	font_face := out.index('@font-face') or { -1 }
	rule := out.index('.a {') or { -1 }
	keyframes := out.index('@keyframes') or { -1 }
	last_comment := out.index('/* last */') or { -1 }
	assert charset >= 0
	assert charset < import_at
	assert import_at < namespace_at
	assert namespace_at < first_comment
	assert first_comment < font_face
	assert font_face < rule
	assert rule < keyframes
	assert keyframes < last_comment
}

fn test_flatten_preserves_root_comment_order() {
	src := '/* first */\n.a { x: y; }\n/* last */\n'
	out := flat_out(src)
	first := out.index('/* first */') or { -1 }
	rule := out.index('.a {') or { -1 }
	last := out.index('/* last */') or { -1 }
	assert first >= 0
	assert first < rule
	assert rule < last
}

fn test_flatten_is_idempotent() {
	src := '.a { color: red; .b { x: y; } }\n'
	once := flat_out(src)
	twice := flat_out(once)
	assert once == twice
}

fn test_flatten_rejects_root_amp() {
	if _ := vcss.compile('& { color: red; }\n', '<stdin>', flatten: true) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('not allowed at the root')
	}
}

fn test_arithmetic_precedence_and_units() {
	src := '$base := 4px;\n$gap := #{$base * 2 + 1px};\n$ratio := #{16px / 8px};\n$mod := #{7 % 3};\n$x := #{(1 + 2) * 3};\n.a { gap: #{$gap}; ratio: #{$ratio}; mod: #{$mod}; x: #{$x}; }\n'
	out := flat_cc(src)
	assert out.contains('gap: 9px;')
	assert out.contains('ratio: 2;')
	assert out.contains('mod: 1;')
	assert out.contains('x: 9;')
}

fn test_arithmetic_errors() {
	if _ := vcss.compile('$x := #{1px + 1em};\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('different units')
	}
	if _ := vcss.compile('$x := #{1 / 0};\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('division by zero')
	}
	if _ := vcss.compile('$x := #{1.5 % 2};\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('integer')
	}
}

fn test_slice_and_negative_index() {
	src := '$l := [a, b, c, d, e];\n$s := #{$l[2..4]};\n.x { a: #{$l[-1]}; b: #{$s[1]}; c: #{$s[-1]}; }\n'
	out := flat_cc(src)
	assert out.contains('a: e;')
	assert out.contains('b: b;')
	assert out.contains('c: d;')
}

fn test_mixin_defaults_and_scope() {
	src := '@mixin button($bg: #333, $fg: #fff) {\n  background: #{$bg};\n  color: #{$fg};\n}\n.btn { @include button; }\n.btn-primary { @include button(#06c); }\n'
	out := flat_cc(src)
	assert out.contains('.btn {')
	assert out.contains('background: #333;')
	assert out.contains('.btn-primary {')
	assert out.contains('background: #06c;')
	assert out.contains('color: #fff;')
}

fn test_mixin_arity_error() {
	if _ := vcss.compile('@mixin m($a) { x: #{$a}; }\n.a { @include m; }\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('missing required argument')
	}
	if _ := vcss.compile('@mixin m($a) { x: #{$a}; }\n.a { @include m(1, 2); }\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('expects at most 1')
	}
}

fn test_mixin_does_not_see_caller_locals() {
	src := '@mixin m { color: #{$local}; }\n.a {\n$local := red;\n  @include m;\n}\n'
	if _ := vcss.compile(src, '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('not defined')
	}
}

fn test_format_idempotent() {
	src := '.a{\ncolor:red;\n.b{\nx:y;\n}\n}\n'
	once := vcss.format_source(src, '<stdin>', '  ')!
	twice := vcss.format_source(once, '<stdin>', '  ')!
	assert once == twice
	assert once.contains('  color:red;')
	assert once.contains('    x:y;')
}

fn test_format_empty_file_stays_empty() {
	assert vcss.format_source('', '<stdin>', '\t')! == ''
}

fn test_format_normalizes_bom_and_crlf() {
	src := '\uFEFF.a {\r\n\tx: y;\r\n}\r\n'
	out := vcss.format_source(src, '<stdin>', '\t')!
	assert out == '.a {\n\tx: y;\n}\n'
}

fn test_format_continuations_and_comments() {
	src := '$m := (\na: 1,\n);\n$l := [\n1,\n];\n.a {\ncolor:\nred;\n/* block */\n// line\n}\n'
	out := vcss.format_source(src, '<stdin>', '  ')!
	assert out.contains('  a: 1,')
	assert out.contains('  1,')
	assert out.contains('    red;')
	assert out.contains('  /* block */')
	assert out.contains('  // line')
	assert vcss.format_source(out, '<stdin>', '  ')! == out
}

fn test_format_preserves_raw_literal() {
	src := '$x := `a\n  b`;\n.a { v: $x; }\n'
	out := vcss.format_source(src, '<stdin>', '  ')!
	expected := '$x := `a\n  b`;\n.a { v: $x; }\n'
	assert out == expected
	assert vcss.format_source(out, '<stdin>', '  ')! == out
	src2 := '.a { v: `a\nb`; }\n.c { x: y; }\n'
	assert vcss.format_source(src2, '<stdin>', '  ')! == src2
}

fn test_format_preserves_multiline_comment() {
	src := '/* comment\n   trailing spaces   \n*/\n.a { x: y; }\n'
	out := vcss.format_source(src, '<stdin>', '  ')!
	assert out == src
	assert vcss.format_source(out, '<stdin>', '  ')! == out
}

fn test_format_preserves_multiline_string() {
	src := "$s := 'a\\\n    b';\n.a { content: $s; }\n"
	out := vcss.format_source(src, '<stdin>', '\t')!
	assert out.contains("'a\\\n    b'")
	assert vcss.format_source(out, '<stdin>', '\t')! == out
}

fn test_format_preserves_multiline_url() {
	src := '.a { background: url(\n    "x.png"\n); }\n.b { x: y; }\n'
	out := vcss.format_source(src, '<stdin>', '\t')!
	assert out.contains('url(\n    "x.png"\n)')
	assert vcss.format_source(out, '<stdin>', '\t')! == out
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
	os.write_file(main, '@use "part.vcss";\n') or { panic(err.msg()) }
	res := vcss.compile_file_result(main)!
	assert res.deps.len == 2
	assert res.deps[0].ends_with('main.vcss')
	assert res.deps[1].ends_with('part.vcss')
}

fn test_source_map_is_generated() {
	res := vcss.compile_result('.a {\n  color: red;\n}\n', '<stdin>', source_map: true)!
	assert res.source_map.contains('"version":3')
	assert res.source_map.contains('"mappings":"')
}

fn test_escaped_interpolation_is_literal() {
	src := '$x := 1;\n.a { content: "\\#{$x}"; background: url("\\#{$x}.png"); }\n.b-\\#{$x} { x: y; }\n$v := "\\#{$x}";\n.c { v: #{$v}; }\n'
	out := flat_cc(src)
	assert out.contains('content: "\\#{$x}";')
	assert out.contains('url("\\#{$x}.png")')
	assert out.contains('.b-\\#{$x} {')
	assert out.contains('v: \\#{$x};')
	assert flat_cc(out) == out
}

fn test_unquoted_interpolation_decodes_string_escapes() {
	src := '$s := "a \\"b\\"";\n$h := "\\41\\42";\n.x { content: #{$s}; }\n.y { content: "#{$s}"; }\n.z { v: #{$h}; }\n'
	out := flat_cc(src)
	assert out.contains('content: a "b";')
	assert out.contains('content: "a \\"b\\"";')
	assert out.contains('v: AB;')
	assert flat_cc(out) == out
}

fn test_empty_declaration_keeps_space_after_colon() {
	src := '.x {\n\t--a:;\n\t--b: ;\n}\n'
	out := flat_cc(src)
	assert out.contains('--a: ;')
	assert out.contains('--b: ;')
	assert flat_cc(out) == out
}

fn test_css_text_as_a_value() {
	src := "$t := (\n\ta: 'color-mix(in srgb, white 80%, var(--p))',\n);\n:root {\n\t@each $name, $v in $t {\n\t\t--#{$name}: #{$v};\n\t}\n}\n@mixin r($v) {\n\tborder-radius: #{$v};\n}\n.x { @include r('var(--r)'); }\n"
	out := flat_cc(src)
	assert out.contains('--a: color-mix(in srgb, white 80%, var(--p));')
	assert out.contains('border-radius: var(--r);')
}

fn test_raw_literal_holds_multiline_text() {
	src := '$font := `system-ui,\n  "Segoe UI", sans-serif`;\n.x { font-family: $font; }\n'
	out := flat_cc(src)
	assert out.contains('font-family: system-ui,')
	assert out.contains('"Segoe UI", sans-serif;')
}

fn test_adjacent_literals_are_not_concatenated() {
	dir := os.join_path(os.temp_dir(), 'vcss-cont-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	same := os.join_path(dir, 'same.vcss')
	os.write_file(same, "$v := 'a' 'b';\n") or { panic(err.msg()) }
	if _ := vcss.compile_file(same) {
		assert false, 'same-line adjacency must not concatenate'
	} else {
		assert err.msg().contains('string literals cannot be concatenated')
	}
	// A directive path is a single literal, not an expression.
	path := os.join_path(dir, 'path.vcss')
	os.write_file(path, "@use 'a'\n\t'b';\n") or { panic(err.msg()) }
	if _ := vcss.compile_file(path) {
		assert false, 'a directive path must not continue on the next line'
	} else {
		assert err.msg().contains('expected')
	}
}

fn test_format_raw_multiline_value() {
	src := '$font := `system-ui,\n  "Segoe UI", sans-serif`;\n'
	out := vcss.format_source(src, '<stdin>', '\t')!
	assert out.contains('`system-ui,')
	assert vcss.format_source(out, '<stdin>', '\t')! == out
}

fn test_arithmetic_spacing_grid_rem_negative() {
	src := '$base := 4px;\n$spacing := [#{$base * 2}, #{$base * 3}, #{$base * 4}];\n$cols := 12;\n$gutter := 16px;\n.grid { width: #{$cols * 8.333}%; margin: #{-$gutter}; }\n@each $i, $v in $spacing { .s-#{$i} { padding: #{$v}; } }\n'
	out := flat_cc(src)
	assert out.contains('width: 99.996%;')
	assert out.contains('margin: -16px;')
	assert out.contains('padding: 8px;')
	assert out.contains('padding: 12px;')
	assert out.contains('padding: 16px;')
}

fn test_range_filter() {
	src := '@each $i in [1..12] { @if $i % 2 == 0 { .even-#{$i} { x: y; } } }\n@each $i in [1..12] { @if $i % 3 == 0 { .three-#{$i} { x: y; } } }\n'
	out := flat_cc(src)
	assert out.contains('.even-2 {')
	assert out.contains('.even-12 {')
	assert !out.contains('.even-3 {')
	assert out.contains('.three-3 {')
	assert out.contains('.three-12 {')
	assert !out.contains('.three-4 {')
}

fn test_nested_mixin_include() {
	src := '@mixin inner { color: red; }\n@mixin outer { @include inner; background: white; }\n.a { @include outer; }\n'
	out := flat_cc(src)
	assert out.contains('color: red;')
	assert out.contains('background: white;')
}

fn test_single_line_rules_are_preserved() {
	assert flat_cc('.a { color: red; }\n') == '.a { color: red; }\n'
	assert flat_cc('.a {\n  color: red;\n}\n') == '.a {\n  color: red;\n}\n'
	out := flat_cc('@each $i in [1..2] { .a-#{$i} { x: y; } }\n')
	assert out == '.a-1 { x: y; }\n.a-2 { x: y; }\n'
}

fn test_streaming_matches_plain_emitter() {
	src := '$c := #06c;\n@mixin box($p: 4px) { padding: #{$p}; }\n@media (min-width: 40em) {\n  .a { @include box(8px); .b { color: #{$c}; } }\n}\n@each $i in [1..3] { .x-#{$i} { width: #{$i}px; } }\n'
	stream := vcss.compile_result(src, '<stdin>')!
	ast := vcss.compile_result(src, '<stdin>', source_map: true)!
	assert stream.css == ast.css
}

fn test_format_modules_and_content() {
	src := '@use "x";\n@forward "y" show $a;\n@mixin m($a) {\n@content($a);\n}\n@include m(1) using ($x) {\n.a { v: #{$x}; }\n}\n'
	out := vcss.format_source(src, '<stdin>', '  ')!
	assert out.contains('  @content($a);')
	assert out.contains('  .a { v: #{$x}; }')
}

fn test_flatten_parent_ref_depth_limit() {
	// The public limit is 32 parent references; 33 must fail.
	src := '.a { ' + '& '.repeat(33) + '{ x: y; } }\n'
	if _ := vcss.compile(src, '<stdin>', flatten: true) {
		assert false, 'expected a depth limit'
	} else {
		assert err.msg().contains('`&` nesting is too deep')
	}
}

fn test_flatten_selector_expansion_limit() {
	src := '.a, .b { ' + '& '.repeat(14) + '{ x: y; } }\n'
	if _ := vcss.compile(src, '<stdin>', flatten: true) {
		assert false, 'expected an expansion limit'
	} else {
		assert err.msg().contains('selector expansion is too large')
	}
}

fn test_flatten_parent_with_only_group_atrule_emits_once() {
	src := '.a { @media (min-width: 1px) { color: red; } }\n'
	out := flat_out(src)
	assert out == '@media (min-width: 1px) {\n  .a {\n    color: red;\n  }\n}\n'
}

fn test_format_collapses_blank_lines() {
	src := '.a {\n\n\n\n\tx: y;\n}\n\n\n.b { x: y; }\n'
	out := vcss.format_source(src, '<stdin>', '\t')!
	assert out == '.a {\n\n\tx: y;\n}\n\n.b { x: y; }\n'
	assert vcss.format_source(out, '<stdin>', '\t')! == out
}

fn test_format_keeps_raw_literal_blank_lines() {
	src := '$x := `a\n\n\nb`;\n'
	out := vcss.format_source(src, '<stdin>', '\t')!
	assert out == src
}

fn test_format_normalizes_vcss_separators_only() {
	src := '$x := 1   ;\n$m := ( $a : 1 , $b : 2 )   ;\n@include m( 1 , 2 )   ;\n@mixin m( $a : 1 ) { }\n.a {\n\tcolor : red   ;\n}\n'
	out := vcss.format_source(src, '<stdin>', '\t')!
	assert out.contains('$x := 1;')
	assert out.contains('$m := ($a: 1, $b: 2);')
	assert out.contains('@include m(1, 2);')
	assert out.contains('@mixin m($a: 1) { }')
	assert out.contains('color : red   ;')
	assert vcss.format_source(out, '<stdin>', '\t')! == out
}

fn test_format_keeps_colons_in_vcss_values() {
	src := '$sel := .a :hover;\n$decl := $sel :focus;\n'
	out := vcss.format_source(src, '<stdin>', '\t')!
	assert out == '$sel := .a :hover;\n$decl := $sel :focus;\n'
}
