module vcss

fn selector_resolution_for(src string, needle string) SelectorResolution {
	parsed := parse_source(src, 'test.vcss')
	offset := src.index(needle) or { panic('missing ${needle}') }
	st := parsed.index.statement_at(offset) or { panic('no statement at ${needle}') }
	return resolve_selector_context(parsed.norm, &parsed.index, st) or {
		panic('cannot resolve ${needle}')
	}
}

fn test_selector_resolution_nested_parent_and_ampersand() {
	src := '.a {\n  > .b {\n    &:hover { color: red; }\n  }\n}\n'
	res := selector_resolution_for(src, '&:hover')
	assert res.fragments == ['&:hover']
	assert res.selectors.len == 1
	assert res.selectors[0] == ['.a > .b:hover']
}

fn test_selector_resolution_parent_list_and_descendant() {
	src := '.a, .b {\n  .c {\n    color: red;\n  }\n}\n'
	res := selector_resolution_for(src, '.c')
	assert res.fragments == ['.c']
	assert res.selectors[0] == ['.a .c', '.b .c']
}

fn test_selector_resolution_stops_at_mixin() {
	src := '.outer {\n  @mixin inner {\n    .leaf { color: red; }\n  }\n}\n'
	res := selector_resolution_for(src, '.leaf')
	assert res.parents.len == 0
	assert res.selectors[0] == ['.leaf']
}

fn test_selector_resolution_at_rule_does_not_break_chain() {
	src := '.a {\n  @media (min-width: 1px) {\n    .b { color: red; }\n  }\n}\n'
	res := selector_resolution_for(src, '.b')
	assert res.selectors[0] == ['.a .b']
}

fn test_selector_specificity_basics() {
	assert selector_specificity('.clas').format() == '(0, 1, 0)'
	assert selector_specificity('& > h1').format() == '(0, 0, 1)'
	assert selector_specificity('h1.foo#bar').format() == '(1, 1, 1)'
	assert selector_specificity('*').format() == '(0, 0, 0)'
	assert selector_specificity('[data-x="a"]').format() == '(0, 1, 0)'
	assert selector_specificity('::before').format() == '(0, 0, 1)'
}

fn test_selector_specificity_level_four_pseudos() {
	assert selector_specificity(':where(#a, .b) .c').format() == '(0, 1, 0)'
	assert selector_specificity(':is(#a, .b)').format() == '(1, 0, 0)'
	assert selector_specificity(':not(.a, #b)').format() == '(1, 0, 0)'
	assert selector_specificity(':has(> .a)').format() == '(0, 1, 0)'
	assert selector_specificity(':nth-child(2n of .a, #b)').format() == '(1, 1, 0)'
	assert selector_specificity(':nth-child(2n)').format() == '(0, 1, 0)'
}
