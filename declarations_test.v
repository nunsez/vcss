module vcss

fn test_source_declarations_docs_and_spans() {
	src := '// Brand color\n$brand := #06c;\n\n// Button\n@mixin button($bg: #333) {\n  color: $bg;\n}\n'
	decls := source_declarations(src, 'test.vcss')
	assert decls.len == 3
	assert decls[0].kind == .variable
	assert decls[0].name == 'brand'
	assert decls[0].doc == 'Brand color'
	assert decls[0].signature == '$brand := #06c;'
	assert decls[0].span.line == 2
	assert decls[0].span.col == 1
	assert decls[0].name_span.line == 2
	assert decls[0].name_span.col == 2
	assert decls[1].kind == .mixin
	assert decls[1].name == 'button'
	assert decls[1].doc == 'Button'
	assert decls[1].signature == '@mixin button($bg: #333)'
	assert decls[1].name_span.line == 5
	assert decls[1].name_span.col == 8
	assert decls[2].kind == .parameter
	assert decls[2].name == 'bg'
	assert decls[2].signature == '$bg: #333'
	assert decls[2].span.line == 5
	assert decls[2].span.col == 15
	assert decls[2].name_span.col == 16
}

fn test_source_declarations_blank_line_breaks_doc() {
	decls := source_declarations('// old\n\n// new\n$x := 1;\n', 'test.vcss')
	assert decls.len == 1
	assert decls[0].doc == 'new'
}

fn test_source_declarations_merges_adjacent_comments() {
	decls := source_declarations('// first\n// second\n$x := 1;\n', 'test.vcss')
	assert decls.len == 1
	assert decls[0].doc == 'first\nsecond'
}

fn test_source_declarations_ignores_map_keys_and_finds_nested() {
	src := '$map := ($key: 1);\n.a {$nested := 2; color: $nested; }\n$key := 3;\n'
	decls := source_declarations(src, 'test.vcss')
	mut names := []string{}
	for d in decls {
		names << d.name
	}
	assert names == ['map', 'nested', 'key']
}

fn test_source_declarations_multiline_doc() {
	src := '// Line one.\n// Line two.\n$brand := red;\n'
	decls := source_declarations(src, 'test.vcss')
	assert decls.len == 1
	assert decls[0].doc == 'Line one.\nLine two.'
}

fn test_source_declarations_block_comment_is_not_doc() {
	decls := source_declarations('/* Brand color */\n$brand := red;\n', 'test.vcss')
	assert decls.len == 1
	assert decls[0].doc == ''
}

fn test_source_declarations_line_doc_without_space() {
	decls := source_declarations('//Brand\n$brand := red;\n', 'test.vcss')
	assert decls[0].doc == 'Brand'
}

fn test_source_declarations_line_doc_breaks_on_block_comment() {
	after := source_declarations('// text\n/* css */\n$x := 1;\n', 'test.vcss')
	assert after[0].doc == ''
	before := source_declarations('/* css */\n// text\n$x := 1;\n', 'test.vcss')
	assert before[0].doc == 'text'
}

fn test_source_declarations_pragma_is_not_doc() {
	decls := source_declarations('// @vcss flatten\n$x := 1;\n', 'test.vcss')
	assert decls[0].doc == ''
}

fn test_source_declarations_indented_line_doc() {
	decls := source_declarations('.a {\n\t// Nested\n\t$nested := 1;\n}\n', 'test.vcss')
	assert decls.len == 1
	assert decls[0].doc == 'Nested'
}

fn test_source_declarations_trailing_comment_is_not_doc() {
	decls := source_declarations('$a := 1; // note\n$b := 2;\n', 'test.vcss')
	assert decls.len == 2
	assert decls[1].doc == ''
}

fn test_source_forwards() {
	fwds := source_forwards('@forward "x.vcss" as p-* show $a, b hide c;\n', 'test.vcss')
	assert fwds.len == 1
	assert fwds[0].path == 'x.vcss'
	assert fwds[0].prefix == 'p-'
	assert fwds[0].show.len == 2
	assert fwds[0].show[0].name == 'a'
	assert fwds[0].show[0].is_var
	assert fwds[0].show[1].name == 'b'
	assert !fwds[0].show[1].is_var
	assert fwds[0].hide.len == 1
	assert fwds[0].hide[0].name == 'c'
	assert !fwds[0].hide[0].is_var
}

fn test_source_declarations_signature_ignores_terminators_in_strings() {
	decls := source_declarations('$x := "a;b";\n@mixin m($v: "a;b") { color: $v; }\n', 'test.vcss')
	assert decls.len == 3
	assert decls[0].signature == '$x := "a;b";'
	assert decls[1].signature == '@mixin m($v: "a;b")'
	assert decls[2].signature == '$v: "a;b"'
}

fn test_find_variable_at_respects_scope() {
	src := '$x := 1;\n.a {\n$x := 2;\n  color: $x;\n}\n.b { color: $x; }\n'
	decls := source_declarations(src, 'test.vcss')
	inner := find_variable_at(decls, 'x', Span{
		line: 4
		col:  10
	}) or { panic('no inner x') }
	assert inner.span.line == 3
	outer := find_variable_at(decls, 'x', Span{
		line: 6
		col:  13
	}) or { panic('no outer x') }
	assert outer.span.line == 1
}

fn test_find_variable_at_mixin_parameter() {
	src := '@mixin m($bg: red) {\n  color: $bg;\n}\n$bg := blue;\n'
	decls := source_declarations(src, 'test.vcss')
	param := find_variable_at(decls, 'bg', Span{
		line: 2
		col:  11
	}) or { panic('no mixin parameter') }
	assert param.kind == .parameter
	assert param.signature == '$bg: red'
	top := find_variable_at(decls, 'bg', Span{
		line: 4
		col:  1
	}) or { panic('no top-level variable') }
	assert top.kind == .variable
}

fn test_find_variable_at_each_scope() {
	src := '@each $item in $items {\n  .x { color: $item; }\n}\n.a { color: $item; }\n'
	decls := source_declarations(src, 'test.vcss')
	inside := find_variable_at(decls, 'item', Span{
		line: 2
		col:  16
	}) or { panic('no @each variable') }
	assert inside.kind == .loop_variable
	header := find_variable_at(decls, 'item', Span{
		line: 1
		col:  8
	}) or { panic('no @each declaration') }
	assert header.kind == .loop_variable
	assert find_variable_at(decls, 'item', Span{
		line: 4
		col:  16
	}) == none
}

fn test_find_variable_at_if_scope() {
	src := '@if true {\n  $x := 1;\n  .a { color: $x; }\n}\n.b { color: $x; }\n'
	decls := source_declarations(src, 'test.vcss')
	lines := src.split_into_lines()
	inside := find_variable_at(decls, 'x', Span{
		line: 3
		col:  (lines[2].index('$x') or { panic('no inner x') }) + 1
	}) or { panic('no @if-local x') }
	assert inside.span.line == 2
	assert inside.scope.depth == 1
	assert find_variable_at(decls, 'x', Span{
		line: 5
		col:  (lines[4].index('$x') or { panic('no outer x') }) + 1
	}) == none
	assert find_export_declaration(decls, .variable, 'x') == none
}

fn test_find_variable_at_else_scope() {
	src := '@if false {\n  $a := 1;\n} @else {\n  $b := 2;\n}\n.x { color: $b; }\n'
	decls := source_declarations(src, 'test.vcss')
	assert find_variable_at(decls, 'b', Span{
		line: 6
		col:  15
	}) == none
	assert find_export_declaration(decls, .variable, 'b') == none
}

fn test_parameter_signature_handles_map_defaults() {
	decls := source_declarations('@mixin m($x: (a: 1, b: 2), $y: red) {\n}\n', 'test.vcss')
	mut params := []SourceDeclaration{}
	for d in decls {
		if d.kind == .parameter {
			params << d
		}
	}
	assert params.len == 2
	assert params[0].signature == '$x: (a: 1, b: 2)'
	assert params[1].signature == '$y: red'
}

fn test_find_export_declaration_ignores_local_declarations() {
	src := '@mixin m($p: 1) {$local := 2; }\n@each $i in $xs {$loop := 3; }\n$top := 4;\n'
	decls := source_declarations(src, 'test.vcss')
	assert find_export_declaration(decls, .variable, 'top') != none
	assert find_export_declaration(decls, .variable, 'p') == none
	assert find_export_declaration(decls, .variable, 'local') == none
	assert find_export_declaration(decls, .variable, 'loop') == none
}

fn test_find_variable_at_each_source_does_not_see_loop_variable() {
	decls := source_declarations('@each $item in $item {\n  color: $item;\n}\n', 'test.vcss')
	assert find_variable_at(decls, 'item', Span{
		line: 1
		col:  20
	}) == none
	body := find_variable_at(decls, 'item', Span{
		line: 2
		col:  12
	}) or { panic('no body @each variable') }
	assert body.kind == .loop_variable
}

fn test_find_variable_at_include_using_scope() {
	src := '@include m using ($x, $y) {\n  .a { v: #{$x}; w: #{$y}; }\n}\n.b { v: #{$x}; }\n'
	decls := source_declarations(src, 'test.vcss')
	lines := src.split_into_lines()
	inside_x := find_variable_at(decls, 'x', Span{
		line: 2
		col:  lines[1].index('$x') or { 0 } + 1
	}) or { panic('no content parameter x') }
	assert inside_x.kind == .content_parameter
	assert inside_x.signature == '$x'
	inside_y := find_variable_at(decls, 'y', Span{
		line: 2
		col:  lines[1].index('$y') or { 0 } + 1
	}) or { panic('no content parameter y') }
	assert inside_y.kind == .content_parameter
	header_x := find_variable_at(decls, 'x', Span{
		line: 1
		col:  lines[0].index('$x') or { 0 } + 1
	}) or { panic('no header content parameter') }
	assert header_x.kind == .content_parameter
	assert find_variable_at(decls, 'x', Span{
		line: 4
		col:  lines[3].index('$x') or { 0 } + 1
	}) == none
}

fn test_include_using_shadows_outer_variable() {
	src := '$x := red;\n@include m using ($x) {\n  .a { v: #{$x}; }\n}\n.b { v: #{$x}; }\n'
	decls := source_declarations(src, 'test.vcss')
	lines := src.split_into_lines()
	inside := find_variable_at(decls, 'x', Span{
		line: 3
		col:  lines[2].index('$x') or { 0 } + 1
	}) or { panic('no content parameter') }
	assert inside.kind == .content_parameter
	outside := find_variable_at(decls, 'x', Span{
		line: 5
		col:  lines[4].index('$x') or { 0 } + 1
	}) or { panic('no outer variable') }
	assert outside.kind == .variable
}

fn test_use_namespace_matches_compiler() {
	assert use_namespace('tokens.vcss', '') == 'tokens'
	assert use_namespace('vcss:list', '') == 'list'
	assert use_namespace('dir/tokens.vcss', '') == 'tokens'
	assert use_namespace('dir\\tokens.vcss', '') == default_namespace('dir\\tokens.vcss')
	assert use_namespace('.hidden', '') == '_hidden'
	assert use_namespace('tokens.vcss', 'custom') == 'custom'
}

fn reference_names(src string) []string {
	index := source_index(src, 'test.vcss')
	mut names := []string{}
	for r in index.references {
		names << r.name
	}
	return names
}

fn test_source_references_variables_and_scopes() {
	index := source_index('$a := 1;\n.a {$b := 2; color: $b; margin: $a; }\n', 'test.vcss')
	assert index.references.len == 2
	assert index.references[0].name == 'b'
	assert index.references[0].scope.depth == 1
	assert index.references[1].name == 'a'
	assert index.references[1].scope.depth == 1
}

fn test_source_references_namespaced() {
	index := source_index('@use "x" as x;\n.a { color: x.$brand; }\n', 'test.vcss')
	assert index.references.len == 1
	r := index.references[0]
	assert r.kind == .variable
	assert r.name == 'brand'
	assert r.namespace == 'x'
	assert r.namespace_span.line == 2
	assert r.name_span.line == 2
	assert r.name_span.col > r.namespace_span.col
}

fn test_source_references_interpolation() {
	names := reference_names('$a := 1;\n.a { width: #{$a + 1}px; content: "#{$a}"; }\n')
	assert 'a' in names
	assert names.len >= 2
}

fn test_source_references_mixins_and_directives() {
	index := source_index('@use "x" as x with ($brand: red);\n@forward "y" show $gap, button;\n@include x.button($brand);\n',
		'test.vcss')
	mut kinds := []ReferenceKind{}
	for r in index.references {
		kinds << r.kind
	}
	assert ReferenceKind.config_key in kinds
	assert ReferenceKind.forward_member in kinds
	assert ReferenceKind.mixin in kinds
}

fn test_source_references_named_mixin_arguments() {
	index := source_index('@mixin m($a, $b) { x: $a; }\n.a { @include m($b: 1, $a: 2); }\n',
		'test.vcss')
	mut params := []string{}
	for r in index.references {
		if r.kind == .parameter {
			params << '${r.owner}:${r.name}'
		}
	}
	assert params == ['m:b', 'm:a']
}

fn test_source_references_parameter_defaults() {
	names := reference_names('$base := 1;\n@mixin m($x: $base) { color: $x; }\n')
	assert names == ['base', 'x']
}

fn test_source_references_loop_vars() {
	names := reference_names('$items := [1];\n@each $i in $items { .a { width: $i; } }\n')
	assert names == ['items', 'i']
}

fn test_source_references_content_parameters() {
	names := reference_names('@mixin m { @content; }\n@include m using ($x) { width: $x; }\n')
	assert names == ['m', 'x']
}

fn test_source_index_css_declarations() {
	index := source_index('.a {\n\tcolor: #06c 4px;\n}\n', 'test.vcss')
	assert index.css_decls.len == 1
	decl := index.css_decls[0]
	assert decl.property == 'color'
	assert decl.value_text == '#06c 4px'
	assert decl.value_span.line == 2
	assert decl.value_span.col == 9
	assert decl.indent == '\t'
}

fn test_source_index_statements() {
	src := '.a { color: red; }\n@include lib.m($x);\n'
	index := source_index(src, 'test.vcss')
	assert index.statements.len == 3
	rule := index.statements[0]
	assert rule.kind == .rule
	assert rule.parent == -1
	assert rule.closed
	assert rule.header_end == (src.index('{') or { 0 })
	decl := index.statements[1]
	assert decl.kind == .declaration
	assert decl.parent == 0
	assert decl.closed
	assert src[decl.header_start..decl.header_end] == 'color'
	// The body starts at the colon so a cursor right after it is a value.
	assert src[decl.body_start..decl.body_end] == ': red'
	inc := index.statements[2]
	assert inc.kind == .include
	assert inc.name == 'm'
	assert inc.closed
	assert src[inc.name_start..inc.name_end] == 'm'
	assert src[inc.args_start..inc.args_end] == '($x);'
	// statement_at returns the innermost statement that contains the cursor.
	assert index.statement_at(src.index('color') or { 0 })?.kind == .declaration
	assert index.statement_at(src.index('red') or { 0 })?.kind == .declaration
	assert index.statement_at(src.index('{') or { 0 })?.kind == .rule
}

fn test_source_index_statements_incomplete() {
	index := source_index('.a { color: ', 'test.vcss')
	decl := index.statement_at(11) or { panic('no statement') }
	assert decl.kind == .declaration
	assert !decl.closed
	include_index := source_index('@include ', 'test.vcss')
	include := include_index.statement_at(9) or { panic('no include') }
	assert include.kind == .include
	assert include.name_start == 9
	assert include.name_end == 9
	assert !include.closed
	mixin := source_index('@mixin m($a: ', 'test.vcss').statement_at(13) or {
		panic('no mixin')
	}
	assert mixin.kind == .mixin
	assert mixin.args_start < 13
	assert 13 <= mixin.args_end
}

fn test_source_index_if_branches_and_using() {
	src := '@if $x { .a { } } @else if $y { .b { } } @else { .c { } }'
	index := source_index(src, 'test.vcss')
	mut branches := []SourceStatement{}
	for st in index.statements {
		if st.kind == .if_branch {
			branches << st
		}
	}
	assert branches.len == 3
	assert branches[0].closed
	assert branches[1].parent == -1
	cond := src.index('$y') or { 0 }
	st := index.statement_at(cond) or { panic('no statement') }
	assert st.kind == .if_branch
	assert cond < st.header_end
	include := source_index('@include m() using ($x) {', 'test.vcss').statements[0]
	assert include.kind == .include
	assert include.using_start > 0
	assert include.using_end > include.using_start
}
