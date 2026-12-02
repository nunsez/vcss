module vcss

fn cerr(src string) string {
	compile(src, '<stdin>') or { return err.msg() }
	return ''
}

fn expect_err(src string, needle string) {
	msg := cerr(src)
	assert msg != '', 'expected an error for: ${src}'
	assert msg.contains(needle), 'expected "${needle}" in:\n${msg}'
}

fn test_decl_at_root() {
	expect_err('color: red;\n', 'top level')
}

fn test_decl_in_media_without_rule() {
	expect_err('@media (x: y) { color: red; }\n', 'group at-rule')
}

fn test_decl_in_nested_media_ok() {
	out := compile('.a { @media (x: y) { color: red; } }\n', '<stdin>')!
	assert out.contains('color: red;')
}

fn test_dangling_else() {
	expect_err('@else { .a { x: y; } }\n', 'unexpected @else')
}

fn test_equality_with_incompatible_units_is_false() {
	out := compile('@if 1px == 1 { .a { x: y; } }\n', '<stdin>')!
	assert !out.contains('.a')
}

fn test_bem_concat() {
	expect_err('.a { &__el { x: y; } }\n', 'concatenation')
}

fn test_root_parent_ref_rejected() {
	expect_err('& { color: red; }\n', 'not allowed at the root')
	expect_err('@media (x: y) { & { color: red; } }\n', 'not allowed at the root')
}

fn test_arith_with_spaces() {
	expect_err('$a := 1;\n.x { w: #{$a - 12px}; }\n', 'different units')
}

fn test_arith_no_spaces_is_name() {
	expect_err('$a := 1;\n.x { w: #{$a-12px}; }\n', 'variable $a-12px is not defined')
	expect_err('$a := 1;\n.x { w: #{$a-12px}; }\n', 'write #{$a}-12px')
}

fn test_range_units() {
	expect_err('$x := [1px..3px];\n', 'unitless')
}

fn test_range_start_gt_end() {
	expect_err('$x := [3..1];\n', 'greater')
}

fn test_range_too_long() {
	expect_err('$x := [1..10001];\n', 'too long')
}

fn test_index_out_of_range() {
	expect_err('$l := [a, b];\n.x { y: #{$l[3]}; }\n', 'out of range')
}

fn test_property_not_ident() {
	expect_err('$n := "a b";\n.x { #{$n}: red; }\n', 'not a valid identifier')
}

fn test_interp_breaks_value() {
	expect_err('$n := "a;b";\n.x { color: #{$n}; }\n', 'breaks the surrounding structure')
}

fn test_inclusive_range_rejected() {
	expect_err('$l := [1..=3];\n', 'inclusive ranges')
}

fn test_forward_prefix_requires_dash() {
	expect_err('@forward "x.vcss" as foo*;\n', 'prefix must end with')
	expect_err('@forward "x.vcss" as _p-*;\n', 'private names')
}

fn test_duplicate_use_clauses_rejected() {
	expect_err('@use "vcss:list" as a as b;\n', 'duplicate "as" clause in @use')
	expect_err('@use "vcss:list" with ($x: 1) with ($x: 2);\n', 'duplicate "with" clause in @use')
	expect_err('@forward "vcss:list" show length show length;\n',
		'duplicate "show" clause in @forward')
}

fn test_import_after_rule_rejected() {
	expect_err('@keyframes spin { from { opacity: 0; } }\n@import url("reset.css");\n',
		'@import must come before')
}

fn test_charset_after_rule_rejected() {
	expect_err('.a { x: y; }\n@charset "utf-8";\n', '@charset must be the first')
}

fn test_duplicate_charset_rejected() {
	expect_err('@charset "utf-8";\n@charset "utf-8";\n', 'duplicate @charset')
}

fn test_prelude_inside_rule_rejected() {
	expect_err('.a { @import url("x.css"); }\n', 'only allowed at the top level')
}

fn test_line_after_string_continuation() {
	msg := cerr("$x := 'a\\\n  b';\n.y { bad }\n")
	assert msg.contains(':3:'), msg
}

fn test_interp_selector_breaks_structure() {
	expect_err('$s := "a; b";\n.#{$s} { x: y; }\n', 'selector breaks the surrounding structure')
	expect_err('$s := "a}";\n.#{$s} { x: y; }\n', 'selector breaks the surrounding structure')
	expect_err('$s := "a/*";\n.#{$s} { x: y; }\n', 'unclosed comment')
}

fn test_interp_value_unclosed_comment() {
	expect_err('$s := "/*";\n.a { x: #{$s}; }\n', 'unclosed comment')
}

fn test_interp_string_raw_newline() {
	expect_err('$s := `a\nb`;\n.a { content: "#{$s}"; }\n', 'raw newline')
}

fn test_bare_var_list_rejected() {
	expect_err('$l := [a, b];\n.x { y: $l; }\n', 'got a list')
	expect_err('$l := [a, b];\n.x { y: #{$l}; }\n', 'got a list')
}

fn test_bare_var_map_rejected() {
	expect_err('$m := (a: 1);\n.x { y: $m; }\n', 'got a map')
}

fn test_bare_var_breaks_value() {
	out := compile('$n := "a;b";\n.x { y: $n; }\n', '<stdin>')!
	assert out.contains('y: "a;b";')
	expect_err('$n := "a;b";\n.x { y: #{$n}; }\n', 'breaks the surrounding structure')
}

fn test_bare_var_index_in_css_text_requires_interpolation() {
	expect_err('$l := [a, b];\n.x { y: $l[2]; }\n', 'indexing in a value position requires #{}')
	out := compile('$l := [a, b];\n.x { y: #{$l[2]}; }\n', '<stdin>')!
	assert out.contains('y: b;')
	expect_err('$s := "abc";\n.x { y: #{$s[1]}; }\n', 'cannot index a scalar value')
}

fn test_bare_var_qualified_requires_export() {
	expect_err('@use "vcss:list" as t;\n$b := red;\n.x { y: t.$b; }\n',
		'is not exported')
}

fn test_bare_var_qualified_unknown_namespace() {
	expect_err('.x { y: nope.$b; }\n', 'unknown module namespace')
}

fn test_bare_var_in_url_rejected() {
	expect_err('$p := "x";\n.a { background: url($p); }\n',
		'not substituted in url()')
}

fn test_quoted_dollar_in_url_is_literal() {
	out := compile('$p := "x";\n.a { background: url("$p"); }\n', '<stdin>') or {
		panic(err.msg())
	}
	assert out.contains('url("$p")')
}

fn test_bare_var_name_boundary_hint() {
	expect_err('$name := a;\n.x { y: $name-suffix; }\n', 'write #{$name}-suffix')
}

fn test_dollar_attribute_selector_ok() {
	out := compile('.a[href$=".pdf"] { y: z; }\n', '<stdin>')!
	assert out.contains('[href$=".pdf"]')
}

fn test_unclosed_raw_literal() {
	expect_err('$x := `abc;\n', 'unclosed raw text')
}

fn test_unclosed_url() {
	expect_err('.x { background: url(a.png; }\n', 'unclosed url(')
}

fn test_newline_in_string() {
	expect_err('$x := "a\nb";\n', 'newline in string')
}

fn test_css_text_is_a_value() {
	out := compile('$x := red !important;\n.a { color: $x; }\n', '<stdin>')!
	assert out.contains('color: red !important;')
	out2 := compile('$x := 1px solid red;\n.a { border: $x; }\n', '<stdin>')!
	assert out2.contains('border: 1px solid red;')
	out3 := compile('$x := 12px/1.5;\n.a { font: $x; }\n', '<stdin>')!
	assert out3.contains('font: 12px/1.5;')
}

fn test_css_text_in_value_positions() {
	out := compile('@mixin m($v) { a: $v; }\n.a { @include m(red !important); }\n',
		'<stdin>')!
	assert out.contains('a: red !important;')
	out2 := compile('$m := (a: red !important);\n.a { color: #{$m[a]}; }\n', '<stdin>')!
	assert out2.contains('color: red !important;')
	out3 := compile('$l := [1, red !important];\n.a { x: #{$l[2]}; }\n', '<stdin>')!
	assert out3.contains('x: red !important;')
}

fn test_css_text_in_expression_positions_is_rejected() {
	hint := 'CSS text is not allowed in an expression position'
	expect_err('@if 1px solid red { .a { x: y; } }\n', hint)
	expect_err('$l := [1];\n.a { x: #{$l[red !important]}; }\n', hint)
	expect_err('@each $y in (red !important) { .a { b: $y; } }\n', hint)
	expect_err('@mixin m($v: red !important) { b: $v; }\n', hint)
}

fn test_value_arithmetic_requires_interpolation() {
	out := compile('$x := 1px + 2px;\n.a { x: $x; }\n', '<stdin>')!
	assert out.contains('x: 1px + 2px;')
	out2 := compile('$x := #{1px + 2px};\n.a { x: $x; }\n', '<stdin>')!
	assert out2.contains('x: 3px;')
	expect_err('$x := (1px + 2px);\n', 'must be written #{...}')
	// Expression positions keep arithmetic.
	expect_err('@if 1px + 1em == 2px { .a { x: y; } }\n', 'different units')
}

fn test_adjacent_string_literals_are_rejected() {
	adjacent := 'string literals cannot be concatenated'
	expect_err("$x := 'a' 'b';\n", adjacent)
	expect_err("@include m('a' 'b');\n", adjacent)
	expect_err('$x := `a``b`;\n', adjacent)
}

fn test_quoted_text_inside_css_value() {
	out := compile('$x := "red" !important;\n.a { color: $x; }\n', '<stdin>')!
	assert out.contains('color: "red" !important;')
}

fn test_quoted_css_text_is_valid() {
	out := compile('$c := `red !important`;\n.a { color: $c; }\n', '<stdin>')!
	assert out.contains('color: red !important;')
	out2 := compile('$c := `1px solid red`;\n.a { border: $c; }\n', '<stdin>')!
	assert out2.contains('border: 1px solid red;')
}

fn test_quoted_string_value_preserves_quotes() {
	out := compile('$s := "Helvetica Neue";\n.a { font-family: $s; content: $s; }\n', '<stdin>')!
	assert out.contains('font-family: "Helvetica Neue";')
	assert out.contains('content: "Helvetica Neue";')
}

fn test_quoted_string_interpolation_is_unquoted() {
	out := compile('$s := "Helvetica Neue";\n.a { content: #{$s}; }\n', '<stdin>')!
	assert out.contains('content: Helvetica Neue;')
}

fn test_math_pow_non_finite_rejected() {
	expect_err('@use "vcss:math";\n.a { x: #{math.pow(10, 1000)}; }\n', 'not finite')
	expect_err('@use "vcss:math";\n.a { x: #{math.pow(-1, 0.5)}; }\n', 'not finite')
}

fn test_math_round_non_finite_rejected() {
	expect_err('@use "vcss:math";\n.a { x: #{math.round(1e999)}; }\n', 'not finite')
}

fn test_math_percentage_rejects_units() {
	expect_err('@use "vcss:math";\n.a { x: #{math.percentage(50%)}; }\n', 'unitless')
}

fn test_map_missing_comma_rejected() {
	expect_err('$m := (a: 1 b: 2);\n', 'expected "," or ")" in map')
}

fn test_braces_are_not_map_literals() {
	expect_err('$m := { a: 1 };\n', 'map literals use "(key: value)"')
}

fn test_parenthesized_list_is_rejected() {
	expect_err('$l := (a, b);\n', 'list literals use "[a, b]"')
}

fn test_use_config_rejects_default_flag() {
	expect_err('@use "vcss:math" with ($x: 1 !default);\n', 'language flags were removed')
}

fn test_value_position_space_index_rejected() {
	expect_err('$name := foo;\n.a { x: $name [attr]; }\n', 'indexing in a value position requires #{}')
}

fn test_error_executed() {
	expect_err('@if 1 == 1 { @error "boom"; }\n', 'boom')
}

fn test_error_not_executed() {
	out := compile('@if 1 == 2 { @error "boom"; }\n.a { x: y; }\n', '<stdin>')!
	assert out.contains('.a {')
}

fn test_bare_value_in_if() {
	expect_err('$x := 1;\n@if $x { .a { y: z; } }\n', 'comparison operator')
}

fn test_mixed_and_or() {
	expect_err('@if 1 == 1 and 2 == 2 or 3 == 3 { .a { x: y; } }\n', 'cannot mix')
}

fn test_not_without_parens() {
	expect_err('@if not 1 == 1 { .a { x: y; } }\n', 'requires parentheses')
}

fn test_comparison_not_assoc() {
	expect_err('@if 1 < 2 < 3 { .a { x: y; } }\n', 'expected "{"')
}

fn test_property_dash_only() {
	expect_err('$n := "-";\n.x { #{$n}: red; }\n', 'not a valid identifier')
	expect_err('$n := "-1";\n.x { #{$n}: red; }\n', 'not a valid identifier')
}

fn test_duplicate_map_key() {
	expect_err('$m := ( a: 1, "a": 2 );\n', 'duplicate map key')
	expect_err('$m := ( 1: a, 1.0: b );\n', 'duplicate map key')
	expect_err('$m := ( 0: a, -0: b );\n', 'duplicate map key')
}

fn test_index_unit() {
	expect_err('$l := [a, b];\n.x { y: #{$l[1px]}; }\n', 'unitless')
}

fn test_index_string() {
	expect_err('$s := "abc";\n.x { y: #{$s[1]}; }\n', 'cannot index a scalar')
}

fn test_forward_reference() {
	expect_err('.x { y: #{$later}; }\n$later := 1;\n', 'is not defined')
}

fn test_multiple_else() {
	expect_err('@if 1 == 1 { .a { x: y; } } @else { .b { x: y; } } @else { .c { x: y; } }\n', 'multiple @else')
}

fn test_list_equality_is_deep() {
	out := compile('@if [1] == [1] { .a { x: y; } }\n', '<stdin>')!
	assert out.contains('.a')
}

fn test_range_bad_bound() {
	expect_err('$x := ["a"..3];\n', 'range bounds')
}

fn test_number_adjacent_is_css_text_in_value() {
	out := compile('$x := 1px-2px;\n.a { x: $x; }\n', '<stdin>')!
	assert out.contains('x: 1px-2px;')
}

fn test_deep_collection() {
	mut s := '$x := '
	for _ in 0 .. 34 {
		s += '['
	}
	s += '1'
	for _ in 0 .. 34 {
		s += ']'
	}
	s += ';\n'
	expect_err(s, 'collection nesting is too deep')
}

fn test_empty_rule_prelude() {
	expect_err('{ color: red; }\n', 'expected selector')
}

fn test_invalid_utf8() {
	expect_err('.a { content: "\xFF"; }\n', 'not valid UTF-8')
}

fn test_lexer_columns_count_code_points() {
	res := check_source('.a😀 { content: "unterminated; }\n', '<stdin>', CompileOptions{})
	assert res.errors.len > 0
	assert res.errors[0].category == .lexical
	assert res.errors[0].span.line == 1
	assert res.errors[0].span.col == 32
}

fn test_deep_condition_limit() {
	src := '@if ' + '('.repeat(100) + '1 == 1' + ')'.repeat(100) + ' { .a { x: y; } }\n'
	expect_err(src, 'condition nesting is too deep')
}

fn test_deep_block_limit() {
	src := '.a{'.repeat(100) + 'x:y;' + '}'.repeat(100)
	expect_err(src, 'block nesting is too deep')
}

fn test_max_allowed_depth_serializes() {
	mut src := ''
	for _ in 0 .. 32 {
		src += '.a { '
	}
	src += 'color: red;'
	for _ in 0 .. 32 {
		src += ' }'
	}
	out := compile(src, '<stdin>')!
	assert out.contains('color: red;')
}

fn test_content_outside_mixin() {
	expect_err('@content;\n', 'only allowed inside a mixin')
}

fn test_content_arity_too_few() {
	expect_err('@mixin m { @content(1); }\n.a { @include m { color: red; } }\n', 'expects 0 argument(s), got 1')
}

fn test_content_arity_too_many() {
	expect_err('@mixin m { @content; }\n.a { @include m using ($x) { color: red; } }\n', 'is missing required argument "$x"')
}

fn test_content_not_accepted() {
	expect_err('@mixin m { color: red; }\n.a { @include m { color: blue; } }\n', 'does not accept a content block')
}

fn test_using_requires_content_block() {
	expect_err('@mixin m { @content; }\n.a { @include m using ($x); }\n', 'requires a content block')
}

fn test_duplicate_using_param() {
	expect_err('@mixin m { @content; }\n.a { @include m using ($x, $x) { color: red; } }\n', 'duplicate content parameter')
}

fn test_load_removed() {
	expect_err('@load "x.vcss";\n', '@load was removed')
}

fn test_with_removed() {
	expect_err('@with { .a { x: y; } }\n', '@with was removed')
}

fn test_builtin_to_text_requires_separator() {
	expect_err('@use "vcss:list";\n.a { x: #{list.to-text([a, b])}; }\n', 'expects 2 argument(s)')
}

fn test_builtin_to_text_empty_list() {
	expect_err('@use "vcss:list";\n.a { x: #{list.to-text([], ", ")}; }\n', 'empty list')
}

fn test_builtin_to_text_nested_list() {
	expect_err('@use "vcss:list";\n.a { x: #{list.to-text([[a]], ", ")}; }\n', 'expected a scalar')
}

fn test_builtin_list_get_bad_index() {
	expect_err('@use "vcss:list";\n.a { x: #{list.get([a], 1.5, 0)}; }\n', 'unitless integer')
}

fn test_builtin_map_get_bad_key() {
	expect_err('@use "vcss:map";\n.a { x: #{map.get((a: 1), [a], 0)}; }\n', 'number or text')
}

fn test_builtin_map_set_bad_key() {
	expect_err('@use "vcss:map";\n.a { x: #{map.set((a: 1), [a], 2)}; }\n', 'number or text')
}

fn test_builtin_map_merge_requires_maps() {
	expect_err('@use "vcss:map";\n.a { x: #{map.merge((a: 1), b)}; }\n', 'expects maps')
}

fn test_builtin_string_replace_empty_pattern() {
	expect_err('@use "vcss:string";\n.a { x: #{string.replace(a, "", b)}; }\n',
		'pattern must not be empty')
}

fn test_builtin_string_slice_out_of_range() {
	expect_err('@use "vcss:string";\n.a { x: #{string.slice(abc, 2, 9)}; }\n',
		'out of range')
}

fn test_builtin_string_slice_bad_bound() {
	expect_err('@use "vcss:string";\n.a { x: #{string.slice(abc, 1.5, 2)}; }\n',
		'unitless integer')
}

fn test_builtin_append_nested_list() {
	out := compile('@use "vcss:list";\n.a { x: #{list.length(list.append([a], [b]))}; }\n',
		'<stdin>')!
	assert out.contains('x: 2;')
}

fn test_builtin_join_requires_lists() {
	expect_err('@use "vcss:list";\n.a { x: #{list.length(list.join([a], b))}; }\n', 'expects lists')
}

fn test_builtin_math_requires_number() {
	expect_err('@use "vcss:math";\n.a { x: #{math.round(a)}; }\n', 'expects a number')
}

fn test_builtin_unknown_function() {
	expect_err('@use "vcss:list";\n.a { x: #{list.nope([a])}; }\n', 'unknown function')
}

fn test_global_and_default_flags_are_removed() {
	expect_err('$x := 1 !global;\n', 'language flags were removed')
}

fn test_extend_removed() {
	expect_err('.a { @extend .b; }\n', '@extend is not supported')
}

fn test_at_root_removed() {
	expect_err('.a { @at-root .b { x: y; } }\n', '@at-root is not supported')
}

fn test_debug_removed() {
	expect_err('@debug "x";\n', '@debug is not supported')
}

fn test_function_removed() {
	expect_err('@function f() { @return 1; }\n', '@function is not supported')
}

fn test_while_removed() {
	expect_err('@while 1 == 1 { .a { x: y; } }\n', '@while is not supported')
}

fn test_for_removed() {
	expect_err('@for $i from 1 to 3 { .a { x: y; } }\n', '@for is not supported')
}

fn test_unknown_builtin_module() {
	expect_err('@use "vcss:color";\n', 'unknown builtin module')
}

fn test_diagnostic_messages_strip_control_chars() {
	msg := cerr('@error "boom \x1b[31mred";\n')
	assert !msg.contains('\x1b')
	res := compile_result('@warn "hi \x1b[31mred";\n', '<stdin>') or {
		panic(err.msg())
	}
	assert res.warnings.len == 1
	assert !res.warnings[0].msg().contains('\x1b')
}

fn test_deep_parentheses_is_a_limit_error() {
	expect_err('$x := #{' + '('.repeat(200) + '1' + ')'.repeat(200) + '};\n', 'expression nesting is too deep')
}

fn test_deep_unary_minus_is_a_limit_error() {
	expect_err('$x := ' + '- '.repeat(200) + '1;\n', 'expression nesting is too deep')
}

fn test_value_position_rejects_unwrapped_computed_atoms() {
	expect_err('$l := [a];\n$x := $l[1];\n', 'indexing in a value position requires #{}')
	expect_err('$l := [a, b];\n$x := $l[1..2];\n', 'indexing in a value position requires #{}')
	expect_err('@use "vcss:list";\n$x := list.length([1]);\n',
		'function calls in a value position must be written #{...}')
	expect_err('$a := 1px;\n$x := -$a;\n',
		'computed value in a value position must be written #{...}')
	out := compile('$l := [a];\n$x := #{$l[1]};\n.a { v: $x; }\n', '<stdin>')!
	assert out.contains('v: a;')
	negative := compile('$x := -1px;\n.a { v: $x; }\n', '<stdin>')!
	assert negative.contains('v: -1px;')
}

fn test_empty_normal_declaration_is_rejected() {
	if _ := compile('.x { color: ; }\n', '<stdin>') {
		assert false, 'expected empty declaration error'
	} else {
		assert err.msg().contains('declaration value is empty')
	}
}

fn test_prelude_atrule_inside_if_is_rejected() {
	if _ := compile('@if 1 == 1 { @charset "utf-8"; }\n.a { x: y; }\n', '<stdin>') {
		assert false, 'expected @charset placement error'
	} else {
		assert err.msg().contains('@charset is only allowed at the top level')
	}
}

fn test_global_syntax_error_cap() {
	res := check_source('}\n'.repeat(max_errors + 50), '<stdin>')
	assert res.errors.len <= max_errors + 1
	assert res.errors.any(it.category == .limit)
}

fn test_mixin_inside_if_is_rejected() {
	if _ := compile('@if 1 == 1 { @mixin m { x: y; } }\n', '<stdin>') {
		assert false, 'expected mixin placement error'
	} else {
		assert err.msg().contains('mixin definitions are only allowed at the top level')
	}
}

fn test_map_literal_rejects_non_scalar_keys() {
	if _ := compile('$k := [1, 2];\n$m := ($k: value );\n', '<stdin>') {
		assert false, 'expected map key type error'
	} else {
		assert err.msg().contains('map keys must be numbers or text')
	}
}

fn test_builtin_list_contains_incomparable_units_is_false() {
	out := compile('@use "vcss:list";\n.a { x: #{list.contains([1px], 1)}; }\n', '<stdin>')!
	assert out.contains('x: 0;')
}

fn test_builtin_list_index_nested_list() {
	out := compile('@use "vcss:list";\n.a { x: #{list.index([[a]], [a])}; }\n', '<stdin>')!
	assert out.contains('x: 1;')
}

fn test_placeholder_selector_is_rejected() {
	expect_err('%button { color: red; }\n', 'placeholders are not supported')
}

fn test_placeholder_in_selector_list_is_rejected() {
	expect_err('.a, %b { color: red; }\n', 'placeholders are not supported')
}

fn test_nested_property_block_is_rejected() {
	expect_err('.a { font: { family: x; } }\n', 'nested property blocks are not supported')
}

fn test_stray_selector_does_not_swallow_at_rule() {
	// A bare selector without a body must end before the following at-rule
	// instead of absorbing `@each $i, ...` into its selector text.
	msg := cerr('foo\n@each $i in [1, 2] { .m-$i { x: $i; } }\n')
	assert msg.contains('rule without body')
	assert !msg.contains('variable $i is not defined')
}

fn test_missing_semicolon_before_at_rule_ends_declaration() {
	out := compile('.x { color: red\n@each $i in [1, 2] { .m-$i { y: $i; } } }\n', '<stdin>')!
	assert out.contains('.m-1')
	assert out.contains('color: red;')
}

fn test_missing_semicolon_before_at_rule_reports_once() {
	msg := cerr('$a := 1\n@each $i in [1, 2] { .m-$i { y: $i; } }\n')
	assert msg.contains('expected ";"')
	assert !msg.contains('variable $i is not defined')
}

fn test_missing_semicolon_after_use_does_not_swallow_at_rule() {
	msg := cerr('@use "vcss:list"\n@each $i in [1, 2] { .m-$i { y: $i; } }\n')
	assert msg.contains('expected ";"')
	assert !msg.contains('variable $i is not defined')
}

fn test_each_duplicate_loop_variable_rejected() {
	expect_err('@each $a, $a in [x, y] { .a-$a { v: $a; } }\n', 'duplicate loop variable "a"')
}
