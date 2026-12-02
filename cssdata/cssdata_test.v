module cssdata

fn test_property_lookup() {
	color := property('color') or { panic('color is missing') }
	assert color.syntax != ''
	assert color.inherited
	assert color.mdn_url.contains('color')
	assert property('--*') or { panic('custom property wildcard is missing') }.inherited
	assert property('display') or { panic('display is missing') }.inherited == false
	assert property('not-a-real-property') == none
}

fn test_function_and_at_rule_lookup() {
	calc := css_function('calc') or { panic('calc is missing') }
	assert calc.syntax.contains('calc')
	assert css_function('calc()') or { panic('calc() is missing') }.name == calc.name
	rgb := css_function('rgb') or { panic('rgb is missing') }
	assert rgb.syntax != ''
	media := at_rule('media') or { panic('media is missing') }
	assert media.syntax.contains('@media')
	assert at_rule('@media') or { panic('@media is missing') }.name == media.name
	assert at_rule('not-a-real-rule') == none
}

fn test_tables_are_populated() {
	assert properties().len > 600
	assert functions().len > 100
	assert at_rules().len >= 19
	assert mdn_data_version == '2.38.1'
}

fn test_pseudo_and_unit_lookup() {
	hover := selector(':hover') or { panic(':hover is missing') }
	assert hover.syntax == ':hover'
	assert pseudo_classes().len > 60
	before := selector('::before') or { panic('::before is missing') }
	assert before.syntax == '::before'
	assert pseudo_elements().len > 20
	assert selector(':not()') or { panic(':not() is missing') }.syntax.contains(':not')
	assert selector('not-a-real-selector') == none
	px := unit('px') or { panic('px is missing') }
	assert px.groups.len > 0
	assert units().len >= 30
	assert unit('not-a-real-unit') == none
}

fn test_type_and_syntax_lookup() {
	length := css_type('length') or { panic('length is missing') }
	assert length.mdn_url.contains('length')
	assert css_types().len >= 39
	assert css_type('not-a-real-type') == none
	calc := css_syntax('calc()') or { panic('calc() syntax is missing') }
	assert calc.syntax.contains('calc')
	assert css_syntaxes().len > 300
	assert css_syntax('not-a-real-syntax') == none
}
