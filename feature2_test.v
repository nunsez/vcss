module vcss

fn c2(src string) string {
	return compile(src, '<stdin>') or { panic(err.msg()) }
}

fn test_each_map_keys() {
	src := '$colors: { primary: #06c, danger: #c00 };\n@each $k in $colors { .t-#{$k} { x: y; } }\n'
	out := c2(src)
	assert out.contains('.t-primary {')
	assert out.contains('.t-danger {')
}

fn test_range_var_splice() {
	src := '$n: 3;\n$l: [1..$n, 10];\n@each $i in $l { .c-#{$i} { x: y; } }\n'
	out := c2(src)
	assert out.contains('.c-1 {')
	assert out.contains('.c-3 {')
	assert out.contains('.c-10 {')
}

fn test_parallel_lists() {
	src := '$names: [sm, md];\n$sizes: [4px, 8px];\n@each $i, $n in $names { .m-#{$n} { margin: #{$sizes[$i]}; } }\n'
	out := c2(src)
	assert out.contains('.m-sm {')
	assert out.contains('margin: 4px;')
	assert out.contains('margin: 8px;')
}

fn test_nested_with() {
	src := '$x: 1;\n@with { $x: 2; @with { $x: 3; .a { v: #{$x}; } } .b { v: #{$x}; } }\n.c { v: #{$x}; }\n'
	out := c2(src)
	assert out.contains('.a {\n  v: 3;')
	assert out.contains('.b {\n  v: 2;')
	assert out.contains('.c {\n  v: 1;')
}

fn test_url_interp() {
	src := '$cdn: "https://x";\n.a { background: url(#{$cdn}/img.png); }\n'
	assert c2(src).contains('url(https://x/img.png)')
}

fn test_atrule_prelude_interp() {
	src := '$bp: 40em;\n@media (min-width: #{$bp}) { .a { x: y; } }\n'
	assert c2(src).contains('@media (min-width: 40em) {')
}

fn test_escaped_interp() {
	src := '.a { content: "\\#{$x}"; }\n'
	once := c2(src)
	assert once.contains('"\\#{$x}"')
	assert c2(once) == once
}

fn test_name_from_string() {
	src := '$n: "foo";\n.#{$n} { x: y; }\n'
	assert c2(src).contains('.foo {')
}

fn test_number_text_preserved() {
	src := '$a: 1.0;\n$b: .5em;\n.x { a: #{$a}; b: #{$b}; }\n'
	out := c2(src)
	assert out.contains('a: 1.0;')
	assert out.contains('b: .5em;')
}

fn test_important_in_value() {
	src := '.a { color: red !important; }\n'
	assert c2(src).contains('color: red !important;')
}

fn test_custom_property_braces() {
	src := ':root { --foo: { color: red }; --sizes: { sm: 1rem, md: 2rem }; }\n'
	out := c2(src)
	assert out.contains('--foo: { color: red };')
	assert out.contains('--sizes: { sm: 1rem, md: 2rem };')
}

fn test_comments_in_expr_and_condition() {
	src := '$x: 1;\n@if /*a*/ 1 == 1 /*b*/ { .a { y: #{/*c*/ $x}; } }\n'
	out := c2(src)
	assert out.contains('.a {')
	assert out.contains('y: 1;')
}

fn test_keyframes_and_import() {
	src := '@keyframes spin { from { opacity: 0; } to { opacity: 1; } }\n@import url("reset.css");\n'
	out := c2(src)
	assert out.contains('@keyframes spin {')
	assert out.contains('@import url("reset.css");')
}

fn test_map_hash_and_number_keys() {
	src := '$m: { #06c: blue, 4px: big };\n.a { c: #{$m[#06c]}; s: #{$m[4px]}; }\n'
	out := c2(src)
	assert out.contains('c: blue;')
	assert out.contains('s: big;')
}

fn test_empty_collections() {
	src := '@each $x in [] { .a { x: y; } }\n@each $x in {} { .b { x: y; } }\n.c { x: y; }\n'
	out := c2(src)
	assert !out.contains('.a {')
	assert !out.contains('.b {')
	assert out.contains('.c {')
}

fn test_single_element_list() {
	src := '$l: [a];\n.a { v: #{$l[1]}; }\n'
	assert c2(src).contains('v: a;')
}

fn test_empty_text() {
	src := '$s: "";\n.a { content: "#{$s}"; }\n'
	assert c2(src).contains('content: "";')
}

fn test_default_not_evaluated_when_defined() {
	src := '$x: 1;\n$x: $undefined !default;\n.a { v: #{$x}; }\n'
	assert c2(src).contains('v: 1;')
}

fn test_error_message_interpolation() {
	if _ := compile('$x: 42;\n@error "bad #{$x}";\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('bad 42')
	}
}

fn test_bom_and_crlf_input() {
	src := '\xEF\xBB\xBF.a {\r\n  x: y;\r\n}\r\n'
	assert c2(src) == '.a {\n  x: y;\n}\n'
}

fn test_trailing_commas() {
	src := '$l: [a, b,];\n$m: { a: 1, };\n.x { l: #{$l[2]}; m: #{$m[a]}; }\n'
	out := c2(src)
	assert out.contains('l: b;')
	assert out.contains('m: 1;')
}

fn test_short_circuit() {
	out := c2('@if 1 == 2 and $undef == 1 { .a { x: y; } } @else { .b { x: y; } }\n')
	assert out.contains('.b {')
	out2 := c2('@if 1 == 1 or $undef == 1 { .c { x: y; } }\n')
	assert out2.contains('.c {')
}

fn test_else_if_chain() {
	src := '$x: 2;\n@if $x == 1 { .a { v: 1; } } @else if $x == 2 { .b { v: 2; } } @else { .c { v: 3; } }\n'
	out := c2(src)
	assert out.contains('.b {')
	assert !out.contains('.a {')
	assert !out.contains('.c {')
}
