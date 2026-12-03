module vcss

fn test_fmt_cst_canonical_layout() {
	out := format_source('.a{color:red;}\n', '<stdin>', '  ')!
	assert out == '.a {\n  color: red;\n}\n'
	assert format_source(out, '<stdin>', '  ')! == out
}

fn test_fmt_cst_nested_blocks_and_comments() {
	src := '/* top */\n.a{\n// note\ncolor:red;\n.b{x:y;}\n}\n'
	out := format_source(src, '<stdin>', '\t')!
	assert out == '/* top */\n.a {\n\t// note\n\tcolor: red;\n\t.b {\n\t\tx: y;\n\t}\n}\n'
	assert format_source(out, '<stdin>', '\t')! == out
}

fn test_fmt_cst_preserves_raw_and_string_contents() {
	src := '$s := `a   b\\nc`;\n.a { content: "x  y"; }\n'
	out := format_source(src, '<stdin>', '  ')!
	assert out.contains('`a   b\\nc`')
	assert out.contains('"x  y"')
}

fn test_fmt_cst_control_flow() {
	src := '@if $x==1{.a{x:y;}}@else{.b{z:w;}}\n'
	out := format_source(src, '<stdin>', '  ')!
	assert out.contains('@if $x==1 {')
	assert out.contains('@else {')
	assert format_source(out, '<stdin>', '  ')! == out
}
