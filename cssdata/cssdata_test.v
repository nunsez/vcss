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
