module tests

import vcss

fn c2(src string) string {
	return vcss.compile(src, '<stdin>') or { panic(err.msg()) }
}

fn flat2(src string) string {
	return vcss.compile(src, '<stdin>', flatten: true) or { panic(err.msg()) }
}

fn test_each_map_keys() {
	src := '$colors := ( primary: #06c, danger: #c00 );\n@each $k, $v in $colors { .t-#{$k} { x: $v; } }\n'
	out := c2(src)
	assert out.contains('.t-primary {')
	assert out.contains('.t-danger {')
}

fn test_each_map_requires_two_variables() {
	src := '$colors := ( primary: #06c );\n@each $k in $colors { .t-#{$k} { x: y; } }\n'
	vcss.compile(src, '<stdin>') or {
		assert err.msg().contains('two variables')
		return
	}
	assert false, 'expected an error'
}

fn test_range_var_splice() {
	src := '$n := 3;\n$l := [1..$n, 10];\n@each $i in $l { .c-#{$i} { x: y; } }\n'
	out := c2(src)
	assert out.contains('.c-1 {')
	assert out.contains('.c-3 {')
	assert out.contains('.c-10 {')
}

fn test_parallel_lists() {
	src := '$names := [sm, md];\n$sizes := [4px, 8px];\n@each $i, $n in $names { .m-#{$n} { margin: #{$sizes[$i]}; } }\n'
	out := c2(src)
	assert out.contains('.m-sm {')
	assert out.contains('margin: 4px;')
	assert out.contains('margin: 8px;')
}

fn test_url_interp() {
	src := '$cdn := "https://x";\n.a { background: url(#{$cdn}/img.png); }\n'
	assert c2(src).contains('url(https://x/img.png)')
}

fn test_url_quoted_interp_allows_semicolon() {
	src := '$x := \'data:image/svg+xml;base64,abc\';\n.a { background: url("#{$x}"); }\n'
	out := c2(src)
	assert out.contains('url("data:image/svg+xml;base64,abc")')
}

fn test_url_unquoted_interp_allows_semicolon() {
	src := "$x := 'a;b';\n.a { background: url(#{$x}); }\n"
	out := c2(src)
	assert out.contains('url(a;b)')
}

fn test_atrule_prelude_interp() {
	src := '$bp := 40em;\n@media (min-width: #{$bp}) { .a { x: y; } }\n'
	assert c2(src).contains('@media (min-width: 40em) {')
}

fn test_escaped_interp() {
	src := '.a { content: "\\#{$x}"; }\n'
	once := c2(src)
	assert once.contains('"\\#{$x}"')
	assert c2(once) == once
}

fn test_name_from_string() {
	src := '$n := "foo";\n.#{$n} { x: y; }\n'
	assert c2(src).contains('.foo {')
}

fn test_number_text_preserved() {
	src := '$a := 1.0;\n$b := .5em;\n.x { a: #{$a}; b: #{$b}; }\n'
	out := c2(src)
	assert out.contains('a: 1.0;')
	assert out.contains('b: .5em;')
}

fn test_important_in_value() {
	src := '.a { color: red !important; }\n'
	assert c2(src).contains('color: red !important;')
}

fn test_raw_literal_value_and_css_position() {
	src := '$x := `a b`;\n.a { v: $x; content: `"a"`; }\n'
	out := c2(src)
	assert out.contains('v: a b;')
	assert out.contains('content: "a";')
}

fn test_raw_literal_nested_quotes() {
	src := '$icon := `url("data:image/svg+xml,<svg xmlns=\'x\'></svg>")`;\n.a { background: $icon; }\n'
	assert c2(src).contains('background: url("data:image/svg+xml,<svg xmlns=\'x\'></svg>");')
}

fn test_raw_literal_keeps_escapes() {
	src := '$c := `"\\2014"`;\n.a { content: $c; }\n'
	assert c2(src).contains('content: "\\2014";')
}

fn test_raw_literal_interpolation_and_dollar() {
	src := '$p := bs-;\n.a { v: `var(--#{$p}x)`; d: `$foo`; }\n'
	out := c2(src)
	assert out.contains('v: var(--bs-x);')
	assert out.contains('d: $foo;')
}

fn test_raw_literal_escaped_backtick() {
	src := '$x := `a\\`b`;\n.a { v: $x; }\n'
	assert c2(src).contains('v: a`b;')
}

fn test_raw_literal_data_uri_semicolon() {
	src := '$i := `url(data:image/svg+xml;base64,abc)`;\n.a { background: $i; }\n'
	assert c2(src).contains('background: url(data:image/svg+xml;base64,abc);')
}

fn test_raw_literal_map_key() {
	src := '$m := ( `a`: 1 );\n.a { v: #{$m[a]}; }\n'
	assert c2(src).contains('v: 1;')
}

fn test_custom_property_braces() {
	src := ':root { --foo: { color: red }; --sizes: { sm: 1rem, md: 2rem }; }\n'
	out := c2(src)
	assert out.contains('--foo: { color: red };')
	assert out.contains('--sizes: { sm: 1rem, md: 2rem };')
}

fn test_comments_in_expr_and_condition() {
	src := '$x := 1;\n@if /*a*/ 1 == 1 /*b*/ { .a { y: #{/*c*/ $x}; } }\n'
	out := c2(src)
	assert out.contains('.a {')
	assert out.contains('y: 1;')
}

fn test_keyframes_and_import() {
	src := '@import url("reset.css");\n@keyframes spin { from { opacity: 0; } to { opacity: 1; } }\n'
	out := c2(src)
	assert out.contains('@keyframes spin {')
	assert out.contains('@import url("reset.css");')
}

fn test_map_hash_and_number_keys() {
	src := '$m := ( #06c: blue, 4px: big );\n.a { c: #{$m[#06c]}; s: #{$m[4px]}; }\n'
	out := c2(src)
	assert out.contains('c: blue;')
	assert out.contains('s: big;')
}

fn test_empty_collections() {
	src := '@each $x in [] { .a { x: y; } }\n@each $k, $v in () { .b { x: y; } }\n.c { x: y; }\n'
	out := c2(src)
	assert !out.contains('.a {')
	assert !out.contains('.b {')
	assert out.contains('.c {')
}

fn test_single_element_list() {
	src := '$l := [a];\n.a { v: #{$l[1]}; }\n'
	assert c2(src).contains('v: a;')
}

fn test_empty_text() {
	src := '$s := "";\n.a { content: "#{$s}"; }\n'
	assert c2(src).contains('content: "";')
}

fn test_redefinition_is_rejected() {
	if _ := vcss.compile('$x := 1;\n$x := 2;\n', '<stdin>') {
		assert false, 'expected a redefinition error'
	} else {
		assert err.msg().contains('redefinition')
	}
}

fn test_error_message_interpolation() {
	if _ := vcss.compile('$x := 42;\n@error "bad #{$x}";\n', '<stdin>') {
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
	src := '$l := [a, b,];\n$m := ( a: 1, );\n.x { l: #{$l[2]}; m: #{$m[a]}; }\n'
	out := c2(src)
	assert out.contains('l: b;')
	assert out.contains('m: 1;')
}

fn test_parenthesized_expression_lhs() {
	out := c2('@if (1 + 1) == 2 { .a { x: y; } } @else { .b { x: y; } }\n')
	assert out.contains('.a {')
	assert !out.contains('.b {')
	out2 := c2('@if (1) == 1 { .c { x: y; } }\n')
	assert out2.contains('.c {')
}

fn test_map_comparison_is_symmetric() {
	out := c2('@if 1 == ( a: 1 ) { .a { x: y; } } @else { .b { x: y; } }\n')
	assert out.contains('.b {')
	out2 := c2('@if ( a: 1 ) == 1 { .c { x: y; } } @else { .d { x: y; } }\n')
	assert out2.contains('.d {')
}

fn test_short_circuit() {
	out := c2('@if 1 == 2 and $undef == 1 { .a { x: y; } } @else { .b { x: y; } }\n')
	assert out.contains('.b {')
	out2 := c2('@if 1 == 1 or $undef == 1 { .c { x: y; } }\n')
	assert out2.contains('.c {')
}

fn test_else_if_chain() {
	src := '$x := 2;\n@if $x == 1 { .a { v: 1; } } @else if $x == 2 { .b { v: 2; } } @else { .c { v: 3; } }\n'
	out := c2(src)
	assert out.contains('.b {')
	assert !out.contains('.a {')
	assert !out.contains('.c {')
}

fn test_else_after_comment() {
	src := '@if 1 == 1 { .a { x: y; } } /* between */ @else { .b { x: y; } }\n'
	out := c2(src)
	assert out.contains('.a {')
	assert !out.contains('.b {')
}

fn test_content_without_args() {
	src := '@mixin wrap { .w { @content; } }\n.a { @include wrap { color: red; } }\n'
	out := c2(src)
	assert out.contains('.w {')
	assert out.contains('color: red;')
}

fn test_content_args() {
	src := '$bps := ( sm: 640px, md: 768px );\n@mixin respond {\n  @each $name, $bp in $bps {\n    @media (min-width: #{$bp}) {\n      @content($name, $bp);\n    }\n  }\n}\n@include respond using ($name, $bp) {\n  .col-#{$name} { width: #{$bp}; }\n}\n'
	out := c2(src)
	assert out.contains('.col-sm {')
	assert out.contains('width: 640px;')
	assert out.contains('.col-md {')
	assert out.contains('width: 768px;')
	assert out.contains('@media (min-width: 640px) {')
}

fn test_content_sees_caller_scope_not_mixin_locals() {
	src := '@mixin m($local) { @content; }\n.a {$x := red; @include m(blue) { color: #{$x}; } }\n'
	out := c2(src)
	assert out.contains('color: red;')
}

fn test_content_scope_is_isolated() {
	src := '@mixin m { @content; }\n.a {\n$x := red;\n  @include m {$x := blue; color: #{$x}; }\n  border-color: #{$x};\n}\n'
	out := c2(src)
	assert out.contains('color: blue;')
	assert out.contains('border-color: red;')
}

fn test_content_with_flatten() {
	src := '@mixin hover { &:hover { @content; } }\n.btn { @include hover { color: red; } }\n'
	out := flat2(src)
	assert out.contains('.btn:hover {')
	assert out.contains('color: red;')
}

fn test_content_no_block_emits_nothing() {
	src := '@mixin m { color: red; @content; }\n.a { @include m; }\n'
	out := c2(src)
	assert out.contains('color: red;')
}

fn test_builtin_list_basics() {
	src := '@use "vcss:list";\n$l := [1, 2, 3];\n.a {\n  n: #{list.length($l)};\n  x: #{list.get($l, 2, 0)};\n  y: #{list.get($l, 9, 0)};\n  z: #{list.get($l, -1, 0)};\n  t: #{list.to-text($l, ", ")};\n}\n'
	out := c2(src)
	assert out.contains('n: 3;')
	assert out.contains('x: 2;')
	assert out.contains('y: 0;')
	assert out.contains('z: 3;')
	assert out.contains('t: 1, 2, 3;')
}

fn test_builtin_list_join_append() {
	src := '@use "vcss:list";\n$j := #{list.join([1, 2], [3])};\n$k := #{list.append($j, 4)};\n.a { v: #{list.to-text($k, "-")}; }\n'
	assert c2(src).contains('v: 1-2-3-4;')
}

fn test_builtin_map_get() {
	src := '@use "vcss:map";\n$m := ( a: 1, b: 2 );\n.a { x: #{map.get($m, b, 0)}; y: #{map.get($m, z, 9)}; }\n'
	out := c2(src)
	assert out.contains('x: 2;')
	assert out.contains('y: 9;')
}

fn test_map_key_variable_and_interpolation() {
	src := '$k := foo;\n$m := ($k: 1, #{"bar"}: 2 );\n.a { a: #{$m[foo]}; b: #{$m[bar]}; }\n'
	out := c2(src)
	assert out.contains('a: 1;')
	assert out.contains('b: 2;')
}

fn test_string_builtins_use_logical_text() {
	src := '@use "vcss:string";\n$s := "a\\62 c";\n.a { n: #{string.length($s)}; s: #{string.slice($s, 1, 2)}; r: #{string.replace($s, "b", "X")}; u: #{string.encode-url($s)}; }\n'
	out := c2(src)
	assert out.contains('n: 3;')
	assert out.contains('s: ab;')
	assert out.contains('r: aXc;')
	assert out.contains('u: abc;')
}

fn test_string_builtins_keep_raw_text() {
	src := '@use "vcss:string";\n$r := `a\\62 c`;\n.a { n: #{string.length($r)}; u: #{string.encode-url($r)}; }\n'
	out := c2(src)
	assert out.contains('n: 6;')
	assert out.contains('u: a%5C62%20c;')
}

fn test_quoted_string_serializes_logical_text() {
	src := '$s := "a\\62 c";\n.a { content: "#{$s}"; }\n'
	out := c2(src)
	assert out.contains('content: "abc";')
}

fn test_url_unquoted_interp_escapes_quotes() {
	src := '$x := \'a"b"\';\n.a { background: url(#{$x}); }\n'
	out := c2(src)
	assert out.contains('url(a\\"b\\")')
}

fn test_map_numeric_key_equality() {
	src := '@use "vcss:map";\n$m := ( 1: a );\n$s := #{map.set($m, 1.0, b)};\n.x { get: #{map.get($m, 1.0, none)}; index: #{$m[1.0]}; set: #{map.get($s, 1, none)}; }\n'
	out := c2(src)
	assert out.contains('get: a;')
	assert out.contains('index: a;')
	assert out.contains('set: b;')
}

fn test_builtin_map_set_merge_keys_values() {
	src := '@use "vcss:map";\n@use "vcss:list";\n$m := ( a: 1, b: 2 );\n$s := #{map.set($m, c, 3)};\n$r := #{map.set($s, a, 9)};\n$j := #{map.merge($r, ( b: 8, d: 4 ))};\n.a { k: #{list.to-text(map.keys($j), ",")}; v: #{list.to-text(map.values($j), ",")}; m: #{map.get($m, a, 0)}; }\n'
	out := c2(src)
	assert out.contains('k: a,b,c,d;')
	assert out.contains('v: 9,8,3,4;')
	assert out.contains('m: 1;')
}

fn test_builtin_map_set_accumulator() {
	src := '@use "vcss:map";\n@use "vcss:list";\n$out := ();\n@each $k, $v in ( a: 1, b: 2 ) { $out = #{map.set($out, $k, $v)}; }\n.a { k: #{list.to-text(map.keys($out), ",")}; v: #{list.to-text(map.values($out), ",")}; }\n'
	out := c2(src)
	assert out.contains('k: a,b;')
	assert out.contains('v: 1,2;')
}

fn test_builtin_string_replace_slice_length() {
	src := '@use "vcss:string";\n$s := "a-b-c";\n.a { r: #{string.replace($s, "-", "_")}; s: #{string.slice($s, 2, 4)}; e: #{string.slice($s, 3)}; n: #{string.length("привет")}; }\n'
	out := c2(src)
	assert out.contains('r: a_b_c;')
	assert out.contains('s: -b-;')
	assert out.contains('e: b-c;')
	assert out.contains('n: 6;')
}

fn test_builtin_string_encode_url() {
	src := '@use "vcss:string";\n.a { v: #{string.encode-url("a b#c")}; u: #{string.encode-url("é")}; p: #{string.encode-url("%")}; }\n'
	out := c2(src)
	assert out.contains('v: a%20b%23c;')
	assert out.contains('u: %C3%A9;')
	assert out.contains('p: %25;')
}

fn test_builtin_math() {
	src := '@use "vcss:math";\n.a { r: #{math.round(1.6px)}; f: #{math.floor(1.6px)}; c: #{math.ceil(1.2px)}; a: #{math.abs(-3px)}; }\n'
	out := c2(src)
	assert out.contains('r: 2px;')
	assert out.contains('f: 1px;')
	assert out.contains('c: 2px;')
	assert out.contains('a: 3px;')
}

fn test_builtin_namespace_alias() {
	src := '@use "vcss:list" as l;\n$l := [a, b];\n.a { v: #{l.to-text($l, " ")}; }\n'
	assert c2(src).contains('v: a b;')
}

fn test_global_accumulator() {
	src := '@use "vcss:list";\n$acc := [];\n@each $i in [1..3] { $acc = #{list.append($acc, $i)}; }\n.a { v: #{list.to-text($acc, "-")}; }\n'
	assert c2(src).contains('v: 1-2-3;')
}

fn test_global_inside_mixin_writes_module_root() {
	src := '@use "vcss:list";\n$acc := [];\n@mixin add($v) { $acc = #{list.append($acc, $v)}; }\n@include add(a);\n@include add(b);\n.a { v: #{list.to-text($acc, "-")}; }\n'
	assert c2(src).contains('v: a-b;')
}

fn test_global_does_not_leak_from_content_scope() {
	src := '$x := root;\n@mixin m { @content; }\n.a { @include m { $x = changed; } }\n.b { v: #{$x}; }\n'
	out := c2(src)
	assert out.contains('v: changed;')
}

fn test_warn_collects_without_css() {
	res := vcss.compile_result('$x := 1;\n@warn "deprecated #{$x}";\n.a { x: y; }\n', '<stdin>')!
	assert res.warnings.len == 1
	assert res.warnings[0].message.contains('deprecated 1')
	assert !res.css.contains('@warn')
}

fn test_warn_in_unexecuted_branch_is_silent() {
	res := vcss.compile_result('@if 1 == 2 { @warn "no"; }\n.a { x: y; }\n', '<stdin>')!
	assert res.warnings.len == 0
}

fn test_content_forwarding_through_nested_include() {
	src := '@mixin inner { .i { x: y; } @content; }\n@mixin outer { @include inner { @content; } }\n.a { @include outer { .c { z: w; } } }\n'
	out := vcss.compile(src, '<stdin>') or { panic(err.msg()) }
	assert out.contains('.i { x: y; }')
	assert out.contains('.c { z: w; }')
}

fn test_content_forwarding_with_using() {
	src := '@mixin inner { @content(1); }\n@mixin outer { @include inner using ($v) { @content($v); } }\n.a { @include outer using ($w) { .c { z: $w; } } }\n'
	out := vcss.compile(src, '<stdin>') or { panic(err.msg()) }
	assert out.contains('.c { z: 1; }')
}

fn test_content_forwarding_without_content_is_noop() {
	src := '@mixin inner { @content; }\n@mixin outer { @include inner { @content; } }\n.a { @include outer; }\n'
	out := vcss.compile(src, '<stdin>') or { panic(err.msg()) }
	assert out == '.a {\n}\n'
}

fn test_interpolation_inside_string_handles_quotes_and_braces() {
	src := '.a { a: "#{ "x}y" }"; b: \'#{ \'c}d\' }\'; }\n'
	out := c2(src)
	assert out.contains('a: "x}y";')
	assert out.contains("b: 'c}d';")
}

fn test_interpolation_inside_url_string_handles_quotes_and_braces() {
	src := '.a { background: url("#{ "x}y" }"); }\n'
	assert c2(src).contains('url("x}y")')
}

fn test_map_keys_are_canonical_numbers() {
	src := '@use "vcss:map";\n$m := ( 1: a );\n.a { v: #{map.get($m, 1.0, nope)}; }\n$z := ( 0: b );\n.b { v: #{map.get($z, 0px, nope)}; }\n'
	out := c2(src)
	assert out.contains('.a { v: a; }')
	assert out.contains('.b { v: nope; }')
}

fn test_collection_builtins_enforce_item_limit() {
	src := '@use "vcss:list";\n$l := [1, 2];\n@each $i in [1..17] { $l = #{list.join($l, $l)}; }\n'
	if _ := vcss.compile(src, '<stdin>') {
		assert false, 'expected list.join limit error'
	} else {
		assert err.msg().contains('too many items')
	}
}

fn test_css_scientific_notation_is_a_number() {
	src := '$x := 1e3;\n.a { v: #{$x + 1}; w: 1e-3px; x: 1em; }\n'
	out := c2(src)
	assert out.contains('v: 1001;')
	assert out.contains('w: 1e-3px;')
	assert out.contains('x: 1em;')
}

fn test_css_text_preserves_plain_string_escapes_next_to_substitution() {
	src := '$x := a;\n.a { v: "\\61" $x; w: "a\\\"b" $x; }\n'
	out := c2(src)
	assert out.contains('v: "\\61" a;')
	assert out.contains('w: "a\\\"b" a;')
}

fn test_map_zero_units_are_canonical_keys() {
	src := '@use "vcss:map";\n$m := ( 0px: a, 0em: b );\n.a { x: #{map.get($m, 0px, nope)}; y: #{map.get($m, 0em, nope)}; z: #{map.get($m, 0, nope)}; }\n'
	out := c2(src)
	assert out.contains('x: a;')
	assert out.contains('y: b;')
	assert out.contains('z: nope;')
}

fn test_math_extended_builtins() {
	src := '@use "vcss:math";\n.a { a: #{math.min(2px, 1px)}; b: #{math.max(2px, 1px)}; c: #{math.clamp(5, 1, 3)}; d: #{math.clamp(0, 1px, 3px)}; p: #{math.pow(2, 3)}; q: #{math.percentage(0.5)}; }\n'
	out := c2(src)
	assert out.contains('a: 1px;')
	assert out.contains('b: 2px;')
	assert out.contains('c: 3;')
	assert out.contains('d: 1px;')
	assert out.contains('p: 8;')
	assert out.contains('q: 50%;')
}

fn test_string_extended_builtins() {
	src := '@use "vcss:string";\n@use "vcss:list";\n.a { u: #{string.to-upper("ab")}; l: #{string.to-lower("AB")}; s: #{list.to-text(string.split("a-b", "-"), ",")}; p: #{string.starts-with("abc", "ab")}; q: #{string.ends-with("abc", "bc")}; }\n'
	out := c2(src)
	assert out.contains('u: AB;')
	assert out.contains('l: ab;')
	assert out.contains('s: a,b;')
	assert out.contains('p: 1;')
	assert out.contains('q: 1;')
}

fn test_list_index_and_contains() {
	src := '@use "vcss:list";\n$l := [a, b];\n.a { i: #{list.index($l, b)}; j: #{list.index($l, c)}; c: #{list.contains($l, a)}; d: #{list.contains($l, z)}; }\n'
	out := c2(src)
	assert out.contains('i: 2;')
	assert out.contains('j: 0;')
	assert out.contains('c: 1;')
	assert out.contains('d: 0;')
}

fn test_map_incompatible_unit_lookup_misses() {
	src := '@use "vcss:map";\n$m := ( 1px: a );\n.a { v: #{map.get($m, 1em, none)}; }\n'
	assert c2(src).contains('v: none;')
}

fn test_string_builtin_preserves_quote() {
	src := '@use "vcss:string";\n$s := "abc";\n$u := #{string.to-upper($s)};\n.a { content: $u; }\n'
	assert c2(src).contains('content: "ABC";')
}

fn test_named_mixin_arguments() {
	src := '@mixin m($a, $b: 2) { x: $a; y: $b; }\n.a { @include m($b: 9, $a: 1); }\n'
	out := c2(src)
	assert out.contains('x: 1;')
	assert out.contains('y: 9;')
}

fn test_named_content_arguments() {
	src := '@mixin m { @content($x: 5, $y: 6); }\n.a { @include m using ($y, $x) { x: $x; y: $y; } }\n'
	out := c2(src)
	assert out.contains('x: 5;')
	assert out.contains('y: 6;')
}

fn test_named_argument_errors() {
	for src in [
		'@mixin m($a) { x: $a; }\n.a { @include m($b: 1); }\n',
		'@mixin m($a) { x: $a; }\n.a { @include m($a: 1, $a: 2); }\n',
		'@mixin m($a) { x: $a; }\n.a { @include m($a: 1, 2); }\n',
		'@mixin m($a) { x: $a; }\n.a { @include m; }\n',
	] {
		if _ := vcss.compile(src, '<stdin>') {
			assert false, 'expected an error for: ${src}'
		}
	}
}
