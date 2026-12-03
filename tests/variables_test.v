module tests

import vcss

fn vars_cc(src string) string {
	return vcss.compile(src, '<stdin>') or { panic(err.msg()) }
}

fn test_vars_interp() {
	assert vars_cc('$c := #06c;\n.a { color: #{$c}; }\n') == '.a {\n  color: #06c;\n}\n'
}

fn test_bare_var_substitution() {
	src := '$gutter := 8px;\n$name := primary;\n$i := 3;\n$c := #06c;\n:root { --bs-#{$name}: $gutter; }\n.a { padding: 0 #{$gutter}; color: $c; }\n.col-#{$i} { width: #{$i * 8.333}%; }\n@media (min-width: #{$gutter}) { .b { x: y; } }\n'
	out := vars_cc(src)
	assert out.contains('--bs-primary: 8px;')
	assert out.contains('padding: 0 8px;')
	assert out.contains('color: #06c;')
	assert out.contains('.col-3 {')
	assert out.contains('min-width: 8px')
}

fn test_bare_var_matches_interp() {
	plain := vars_cc('$c := #06c;\n.a { color: $c; }\n')
	interp := vars_cc('$c := #06c;\n.a { color: #{$c}; }\n')
	assert plain == interp
}

fn test_bare_var_name_is_whole_ident() {
	src := '$name := primary;\n$name-suffix := secondary;\n:root { --bs-#{$name-suffix}: 1px; }\n'
	assert vars_cc(src).contains('--bs-secondary: 1px;')
}

fn test_interp_boundary_after_name() {
	src := '$name := primary;\n:root { --bs-#{$name}-suffix: 1px; }\n'
	assert vars_cc(src).contains('--bs-primary-suffix: 1px;')
}

fn test_dollar_literal_in_string_and_url() {
	src := '$f := "x";\n.a { content: "$f"; background: url("$f"); }\n'
	out := vars_cc(src)
	assert out.contains('content: "$f";')
	assert out.contains('url("$f")')
}

fn test_var_before_dot_var() {
	out := vars_cc('$a := x;\n$b := y;\n.a { v: #{$a}.#{$b}; }\n')
	assert out.contains('v: x.y;')
}

fn test_string_value() {
	src := '$f := "Helvetica Neue";\n.a { font-family: "#{$f}"; }\n'
	assert vars_cc(src) == '.a {\n  font-family: "Helvetica Neue";\n}\n'
}

fn test_list_map_each() {
	src := '$sizes := [sm, md, lg];\n$colors := ( primary: #06c, danger: #c00 );\n@each $i, $s in $sizes { .m-#{$i}-#{$s} { margin: #{$s}; } }\n@each $k, $v in $colors { .text-#{$k} { color: #{$v}; } }\n'
	out := vars_cc(src)
	assert out.contains('.m-1-sm {')
	assert out.contains('.m-3-lg {')
	assert out.contains('.text-primary {')
	assert out.contains('color: #06c;')
	assert out.contains('color: #c00;')
}

fn test_if_assignment() {
	src := '$cols := 12;\n$gap := 8px;\n@if $cols > 6 {$gap = 16px; }\n.card { gap: #{$gap}; }\n'
	assert vars_cc(src) == '.card {\n  gap: 16px;\n}\n'
}

fn test_range() {
	src := '@each $i in [1..3] { .c-#{$i} { width: #{$i}px; } }\n'
	out := vars_cc(src)
	assert out.contains('.c-1 {')
	assert out.contains('width: 1px;')
	assert out.contains('width: 3px;')
}

fn test_idempotent() {
	src := '$c := #06c;\n.a { color: #{$c}; margin: 1px  solid   red; }\n'
	once := vars_cc(src)
	twice := vars_cc(once)
	assert once == twice
}

fn test_string_comparison() {
	src := '$t := dark;\n@if $t == "dark" { .a { x: y; } }\n'
	assert vars_cc(src).contains('.a {')
}

fn test_zero_unit_equality_is_strict() {
	src := '@if 0 == 0px { .a { x: y; } }\n@if 8px > 0 { .b { x: y; } }\n'
	out := vars_cc(src)
	assert !out.contains('.a {')
	assert out.contains('.b {')
}

fn test_interp_value_with_comment() {
	src := '$v := "a /* ) */";\n.x { y: #{$v}; }\n'
	assert vars_cc(src).contains('y: a /* ) */;')
}

fn test_value_at_sign_same_line_is_preserved() {
	// A same-line `@` is part of the value, not a new at-rule.
	assert vars_cc('$a := @foo;\n.x { x: $a; }\n').contains('x: @foo;')
}

fn test_nested_control_directives_in_rule() {
	src := '.x {\n$v := 2;\n  @if $v == 2 { color: red; }\n  @each $i in [1, 2] { .m-#{$i} { y: $i; } }\n}\n'
	out := vars_cc(src)
	assert out.contains('color: red;')
	assert out.contains('.m-1 {')
	assert out.contains('y: 1;')
}
