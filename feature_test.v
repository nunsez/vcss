module vcss

fn cc(src string) string {
	return compile(src, '<stdin>') or { panic(err.msg()) }
}

fn test_vars_interp() {
	assert cc('$c: #06c;\n.a { color: #{$c}; }\n') == '.a {\n  color: #06c;\n}\n'
}

fn test_string_value() {
	src := '$f: "Helvetica Neue";\n.a { font-family: "#{$f}"; }\n'
	assert cc(src) == '.a {\n  font-family: "Helvetica Neue";\n}\n'
}

fn test_list_map_each() {
	src := '$sizes: [sm, md, lg];\n$colors: { primary: #06c, danger: #c00 };\n@each $i, $s in $sizes { .m-#{$i}-#{$s} { margin: #{$s}; } }\n@each $k, $v in $colors { .text-#{$k} { color: #{$v}; } }\n'
	out := cc(src)
	assert out.contains('.m-1-sm {')
	assert out.contains('.m-3-lg {')
	assert out.contains('.text-primary {')
	assert out.contains('color: #06c;')
	assert out.contains('color: #c00;')
}

fn test_if_assignment() {
	src := '$cols: 12;\n$gap: 8px;\n@if $cols > 6 { $gap: 16px; }\n.card { gap: #{$gap}; }\n'
	assert cc(src) == '.card {\n  gap: 16px;\n}\n'
}

fn test_range() {
	src := '@each $i in [1..3] { .c-#{$i} { width: #{$i}px; } }\n'
	out := cc(src)
	assert out.contains('.c-1 {')
	assert out.contains('width: 1px;')
	assert out.contains('width: 3px;')
}

fn test_default_and_with() {
	src := '$color: red;\n@with {\n  $color: blue;\n  .a { color: #{$color}; }\n}\n.b { color: #{$color}; }\n'
	out := cc(src)
	assert out == '.a {\n  color: blue;\n}\n.b {\n  color: red;\n}\n'
}

fn test_idempotent() {
	src := '$c: #06c;\n.a { color: #{$c}; margin: 1px  solid   red; }\n'
	once := cc(src)
	twice := cc(once)
	assert once == twice
}

fn test_string_comparison() {
	src := '$t: dark;\n@if $t == "dark" { .a { x: y; } }\n'
	assert cc(src).contains('.a {')
}

fn test_zero_unit_compat() {
	src := '@if 0 == 0px { .a { x: y; } }\n@if 8px > 0 { .b { x: y; } }\n'
	out := cc(src)
	assert out.contains('.a {')
	assert out.contains('.b {')
}

fn test_interp_value_with_comment() {
	src := '$v: "a /* ) */";\n.x { y: #{$v}; }\n'
	assert cc(src).contains('y: a /* ) */;')
}
