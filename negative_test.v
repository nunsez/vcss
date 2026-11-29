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

fn test_unit_mismatch() {
	expect_err('@if 1px == 1 { .a { x: y; } }\n', 'different units')
}

fn test_bem_concat() {
	expect_err('.a { &__el { x: y; } }\n', 'concatenation')
}

fn test_root_parent_ref_rejected() {
	expect_err('& { color: red; }\n', 'not allowed at the root')
	expect_err('@media (x: y) { & { color: red; } }\n', 'not allowed at the root')
}

fn test_arith_with_spaces() {
	expect_err('$a: 1;\n.x { w: #{$a - 12px}; }\n', 'different units')
}

fn test_arith_no_spaces_is_name() {
	expect_err('$a: 1;\n.x { w: #{$a-12px}; }\n', 'variable $a-12px is not defined')
	expect_err('$a: 1;\n.x { w: #{$a-12px}; }\n', 'write #{$a}-12px')
}

fn test_range_units() {
	expect_err('$x: [1px..3px];\n', 'unitless')
}

fn test_range_start_gt_end() {
	expect_err('$x: [3..1];\n', 'greater')
}

fn test_range_too_long() {
	expect_err('$x: [1..10001];\n', 'too long')
}

fn test_index_out_of_range() {
	expect_err('$l: [a, b];\n.x { y: #{$l[3]}; }\n', 'out of range')
}

fn test_property_not_ident() {
	expect_err('$n: "a b";\n.x { #{$n}: red; }\n', 'not a valid identifier')
}

fn test_interp_breaks_value() {
	expect_err('$n: "a;b";\n.x { color: #{$n}; }\n', 'breaks the surrounding structure')
}

fn test_inclusive_range_rejected() {
	expect_err('$l: [1..=3];\n', 'inclusive ranges')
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
	msg := cerr("$x: 'a\\\n  b';\n.y { bad }\n")
	assert msg.contains(':3:'), msg
}

fn test_interp_selector_breaks_structure() {
	expect_err('$s: "a; b";\n.#{$s} { x: y; }\n', 'selector breaks the surrounding structure')
	expect_err('$s: "a}";\n.#{$s} { x: y; }\n', 'selector breaks the surrounding structure')
	expect_err('$s: "a/*";\n.#{$s} { x: y; }\n', 'unclosed comment')
}

fn test_interp_value_unclosed_comment() {
	expect_err('$s: "/*";\n.a { x: $s; }\n', 'unclosed comment')
}

fn test_interp_value_trailing_backslash() {
	expect_err('$s: "a\\\\";\n.a { x: $s; }\n', 'ends with a backslash')
}

fn test_interp_string_raw_newline() {
	expect_err('$s: `a\nb`;\n.a { content: "#{$s}"; }\n', 'raw newline')
}

fn test_interp_unquoted_url_quote_rejected() {
	expect_err('$x: \'a"b"\';\n.a { background: url(#{$x}); }\n', 'url()')
}

fn test_bare_var_list_rejected() {
	expect_err('$l: [a, b];\n.x { y: $l; }\n', 'got a list')
	expect_err('$l: [a, b];\n.x { y: #{$l}; }\n', 'got a list')
}

fn test_bare_var_map_rejected() {
	expect_err('$m: {a: 1};\n.x { y: $m; }\n', 'got a map')
}

fn test_bare_var_breaks_value() {
	expect_err('$n: "a;b";\n.x { y: $n; }\n', 'breaks the surrounding structure')
	expect_err('$n: "a;b";\n.x { y: #{$n}; }\n', 'breaks the surrounding structure')
}

fn test_bare_var_index_needs_interp() {
	expect_err('$l: [a, b];\n.x { y: $l[2]; }\n', 'is not supported in CSS text')
	expect_err('$s: "abc";\n.x { y: $s[1]; }\n', 'is not supported in CSS text')
}

fn test_bare_var_qualified_requires_export() {
	expect_err('@use "vcss:list" as t;\n$b: red;\n.x { y: t.$b; }\n',
		'is not exported')
}

fn test_bare_var_qualified_unknown_namespace() {
	expect_err('.x { y: nope.$b; }\n', 'unknown module namespace')
}

fn test_bare_var_in_url_rejected() {
	expect_err('$p: "x";\n.a { background: url($p); }\n',
		'not substituted in url()')
}

fn test_quoted_dollar_in_url_is_literal() {
	out := compile('$p: "x";\n.a { background: url("$p"); }\n', '<stdin>') or {
		panic(err.msg())
	}
	assert out.contains('url("$p")')
}

fn test_bare_var_name_boundary_hint() {
	expect_err('$name: a;\n.x { y: $name-suffix; }\n', 'write #{$name}-suffix')
}

fn test_dollar_attribute_selector_ok() {
	out := compile('.a[href$=".pdf"] { y: z; }\n', '<stdin>')!
	assert out.contains('[href$=".pdf"]')
}

fn test_unclosed_raw_literal() {
	expect_err('$x: `abc;\n', 'unclosed raw text')
}

fn test_unclosed_url() {
	expect_err('.x { background: url(a.png; }\n', 'unclosed url(')
}

fn test_newline_in_string() {
	expect_err('$x: "a\nb";\n', 'newline in string')
}

fn test_important_in_var_decl() {
	// `!important` is CSS text: in an expression position it must be quoted.
	expect_err('$x: red !important;\n',
		'CSS text is not allowed in an expression position; write it as a quoted string: "red !important"')
}

fn test_css_text_in_expression_position() {
	// Every expression position points at the value and echoes it in the fix.
	hint := 'write it as a quoted string: "red !important"'
	expect_err('$x: 1px solid red;\n', 'write it as a quoted string: "1px solid red"')
	expect_err('$x: red ! important;\n', hint)
	expect_err('$x: red!important;\n', hint)
	expect_err('@include m(red !important);\n', hint)
	expect_err('@use "a" with ($x: red !important);\n', hint)
	expect_err('$m: {a: red !important};\n', hint)
	expect_err('$l: [1, red !important];\n', hint)
	expect_err('$x: (red !important);\n', hint)
	expect_err('@each $y in (red !important) { .a { b: $y; } }\n', hint)
	expect_err('@if $x == red !important { .a { b: c; } }\n', hint)
	expect_err('@mixin m($v: red !important) { b: $v; }\n', hint)
	expect_err('$l: [1, 2];\n$x: $l[red !important];\n', hint)
}

fn test_arith_diagnostic_is_the_same_in_every_expression_position() {
	// A leftover operator is arithmetic everywhere, not CSS text.
	arith := 'arithmetic is only allowed in expressions'
	expect_err('$x: 1px-2px;\n', arith)
	expect_err('$l: [1px-2px];\n', arith)
	expect_err('$m: {a: 1px-2px};\n', arith)
	expect_err('@include m(1px-2px);\n', arith)
	expect_err('@each $y in 1px-2px { .a { b: $y; } }\n', arith)
}

fn test_adjacent_string_literals_need_a_newline() {
	// Two strings on one line are a continuation mistake, not CSS text.
	adjacent := 'a string literal continues a value only when it starts on a new line'
	expect_err("$x: 'a' 'b';\n", adjacent)
	expect_err("@include m('a' 'b');\n", adjacent)
}

fn test_css_text_in_expr_reports_one_error() {
	msg := cerr('$x: red !important;\n')
	assert msg.count('error:') == 1, msg
}

fn test_css_text_hint_drops_outer_quotes() {
	expect_err('$x: "red" !important;\n', 'write it as a quoted string: "red !important"')
}

fn test_quoted_css_text_is_valid() {
	out := compile('$c: "red !important";\n.a { color: $c; }\n', '<stdin>')!
	assert out.contains('color: red !important;')
	out2 := compile('$c: "1px solid red";\n.a { border: $c; }\n', '<stdin>')!
	assert out2.contains('border: 1px solid red;')
}

fn test_error_executed() {
	expect_err('@if 1 == 1 { @error "boom"; }\n', 'boom')
}

fn test_error_not_executed() {
	out := compile('@if 1 == 2 { @error "boom"; }\n.a { x: y; }\n', '<stdin>')!
	assert out.contains('.a {')
}

fn test_bare_value_in_if() {
	expect_err('$x: 1;\n@if $x { .a { y: z; } }\n', 'comparison operator')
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
	expect_err('$n: "-";\n.x { #{$n}: red; }\n', 'not a valid identifier')
	expect_err('$n: "-1";\n.x { #{$n}: red; }\n', 'not a valid identifier')
}

fn test_duplicate_map_key() {
	expect_err('$m: { a: 1, "a": 2 };\n', 'duplicate map key')
	expect_err('$m: { 1: a, 1.0: b };\n', 'duplicate map key')
}

fn test_index_unit() {
	expect_err('$l: [a, b];\n.x { y: #{$l[1px]}; }\n', 'unitless')
}

fn test_index_string() {
	expect_err('$s: "abc";\n.x { y: #{$s[1]}; }\n', 'cannot index a scalar')
}

fn test_forward_reference() {
	expect_err('.x { y: #{$later}; }\n$later: 1;\n', 'is not defined')
}

fn test_multiple_else() {
	expect_err('@if 1 == 1 { .a { x: y; } } @else { .b { x: y; } } @else { .c { x: y; } }\n', 'multiple @else')
}

fn test_list_comparison() {
	expect_err('@if [1] == [1] { .a { x: y; } }\n', 'lists cannot be compared')
}

fn test_range_bad_bound() {
	expect_err('$x: ["a"..3];\n', 'range bounds')
}

fn test_number_adjacent_arithmetic() {
	expect_err('$x: 1px-2px;\n', 'arithmetic is only allowed in expressions')
}

fn test_deep_collection() {
	mut s := '$x: '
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
	expect_err('@mixin m { @content; }\n.a { @include m using ($x) { color: red; } }\n', 'expects 1 argument(s), got 0')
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
	expect_err('@use "vcss:map";\n.a { x: #{map.get({a: 1}, [a], 0)}; }\n', 'number or text')
}

fn test_builtin_map_set_bad_key() {
	expect_err('@use "vcss:map";\n.a { x: #{map.set({a: 1}, [a], 2)}; }\n', 'number or text')
}

fn test_builtin_map_merge_requires_maps() {
	expect_err('@use "vcss:map";\n.a { x: #{map.merge({a: 1}, b)}; }\n', 'expects maps')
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
	expect_err('@use "vcss:list";\n.a { x: #{list.length(list.append([a], [b]))}; }\n', 'must be a scalar')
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

fn test_global_and_default_are_exclusive() {
	expect_err('$x: 1 !global !default;\n', 'only one of !default or !global')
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
	expect_err('$x: ' + '('.repeat(200) + '1' + ')'.repeat(200) + ';\n', 'expression nesting is too deep')
}

fn test_deep_unary_minus_is_a_limit_error() {
	expect_err('$x: ' + '- '.repeat(200) + '1;\n', 'expression nesting is too deep')
}
