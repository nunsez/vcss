module vcss

fn test_check_source_collects_all_syntax_errors() {
	src := '$x := ;\n$y := ;\n'
	res := check_source(src, 'test.vcss')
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
	res := check_source('@warn "deprecated";\n$brand := red;\n', 'test.vcss')
	assert res.errors.len == 0
	assert res.warnings.len == 1
	assert res.warnings[0].message == 'deprecated'
	assert res.warnings[0].category == .user
	assert res.warnings[0].span.line == 1
}

fn test_same_file_mixin_error_has_include_frame() {
	res := check_source('@mixin bad { @error "boom"; }\n.a { @include bad; }\n', 'test.vcss')
	assert res.errors.len > 0
	assert res.errors[0].includes.len == 1
	assert res.errors[0].includes[0].line == 2
}

fn test_parsed_source_indexes_uses_and_compiles_once() {
	use_index := parse_source('@use "tokens.vcss";\n', 'test.vcss').index
	assert use_index.uses.len == 1
	assert use_index.uses[0].namespace == 'tokens'
	parsed := parse_source('$a := red;\n.x { color: #{$a}; }\n', 'test.vcss')
	assert parsed.errors.len == 0
	assert parsed.index.declarations.len == 1
	result := compile_parsed_result(parsed) or {
		panic(err.msg())
	}
	assert result.css.contains('color: red')
}

fn test_check_parsed_keeps_warnings_before_eval_error() {
	res := check_source('@warn "deprecated";\n@error "boom";\n', 'test.vcss')
	assert res.errors.len == 1
	assert res.warnings.len == 1
	assert res.warnings[0].message == 'deprecated'
}

fn test_diagnostic_code_is_stable_for_tooling() {
	assert ErrCategory.type_.str() == 'type_'
	assert ErrCategory.type_.diagnostic_code() == 'type'
	assert ErrCategory.parse.diagnostic_code() == 'parse'
}

fn test_sanitize_snippet_strips_bidi_and_c1_controls() {
	got := sanitize_snippet('a\x7fb\u0085c\u202ed')
	assert got == 'a?b?c?d'
}
