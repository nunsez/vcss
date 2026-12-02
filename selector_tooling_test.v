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

fn all_map_selectors(entries []SelectorMapEntry) []string {
	mut out := []string{}
	for entry in entries {
		for selector in entry.selectors {
			if selector !in out {
				out << selector
			}
		}
	}
	return out
}

fn test_selector_map_nested_rules() {
	src := '.a {\n  .b { color: red; }\n}\n'
	parsed := parse_source(src, 'test.vcss')
	entries := build_selector_map(parsed, CompileOptions{}) or { panic(err.msg()) }

	selectors := all_map_selectors(entries)
	assert '.a' in selectors
	assert '.a .b' in selectors
}

fn test_selector_map_expands_mixin_include() {
	src := '@mixin card {\n  .title { color: red; }\n}\n.panel {\n  @include card;\n}\n'
	parsed := parse_source(src, 'test.vcss')
	entries := build_selector_map(parsed, CompileOptions{}) or { panic(err.msg()) }
	selectors := all_map_selectors(entries)
	assert '.panel .title' in selectors
}

fn test_selector_map_expands_each_loop() {
	src := '$names := [a, b];\n@each $name in $names {\n  .#{$name} { color: red; }\n}\n'
	parsed := parse_source(src, 'test.vcss')
	entries := build_selector_map(parsed, CompileOptions{}) or { panic(err.msg()) }
	selectors := all_map_selectors(entries)
	assert '.a' in selectors
	assert '.b' in selectors
}

fn test_selector_map_skips_untaken_if_branch() {
	src := '$on := true;\n@if $on == true {\n  .yes { color: red; }\n} @else {\n  .no { color: red; }\n}\n'
	parsed := parse_source(src, 'test.vcss')
	entries := build_selector_map(parsed, CompileOptions{}) or { panic(err.msg()) }
	selectors := all_map_selectors(entries)
	assert '.yes' in selectors
	assert '.no' !in selectors
}

fn test_selector_map_expands_content_block() {
	src := '@mixin wrap {\n  .inner { @content; }\n}\n.outer {\n  @include wrap {\n    .leaf { color: red; }\n  }\n}\n'
	parsed := parse_source(src, 'test.vcss')
	entries := build_selector_map(parsed, CompileOptions{}) or { panic(err.msg()) }
	selectors := all_map_selectors(entries)
	assert '.outer .inner' in selectors
	assert '.outer .inner .leaf' in selectors
}
