module lint

fn rules_of(diags []LintDiagnostic) []string {
	mut out := []string{}
	for d in diags {
		out << d.rule
	}
	return out
}

fn test_unknown_property_rule() {
	src := 'a {\n  colr: red;\n  color: blue;\n  --custom: 1;\n  -webkit-foo: 1;\n}\n'
	diags := lint_source(src, 'test.vcss', rules: ['unknown-property'])
	assert diags.len == 1
	assert diags[0].rule == 'unknown-property'
	assert diags[0].span.line == 2
	assert diags[0].message.contains('colr')
}

fn test_duplicate_property_is_scoped() {
	src := 'a {\n  color: red;\n  color: blue;\n  b { color: green; }\n}\n'
	diags := lint_source(src, 'test.vcss', rules: ['duplicate-property'])
	assert diags.len == 1
	assert diags[0].span.line == 3
	assert diags[0].message.contains('color')
}

fn test_empty_rule_ignores_comments() {
	src := 'a { }\nb { /* nothing */ }\nc { color: red; }\n'
	diags := lint_source(src, 'test.vcss', rules: ['empty-rule'])
	assert diags.len == 2
	assert diags[0].span.line == 1
	assert diags[1].span.line == 2
}

fn test_default_rules_and_selection() {
	src := 'a { colr: red; color: red; color: blue; }\n'
	all := lint_source(src, 'test.vcss', rules: ['all'])
	assert 'unknown-property' in rules_of(all)
	assert 'duplicate-property' in rules_of(all)
	only := lint_source(src, 'test.vcss', rules: ['empty-rule'])
	assert only.len == 0
	assert is_known_rule('unknown-property')
	assert !is_known_rule('not-a-rule')
}
