module vcss

fn test_check_source_collects_all_syntax_errors() {
	src := '$x: ;\n$y: ;\n'
	res := check_source(src, 'test.vcss', CompileOptions{})
	assert res.errors.len >= 2
	mut lines := []int{}
	for e in res.errors {
		if e.span.line !in lines {
			lines << e.span.line
		}
	}
	assert 1 in lines
	assert 2 in lines
}

fn test_check_source_returns_structured_warnings() {
	res := check_source('@warn "deprecated";\n$brand: red;\n', 'test.vcss', CompileOptions{})
	assert res.errors.len == 0
	assert res.warnings.len == 1
	assert res.warnings[0].message == 'deprecated'
	assert res.warnings[0].category == .user
	assert res.warnings[0].span.line == 1
}
