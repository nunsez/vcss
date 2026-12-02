module vcss

fn test_is_css_prelude_atrule() {
	assert is_css_prelude_atrule('charset')
	assert is_css_prelude_atrule('@charset')
	assert is_css_prelude_atrule('@import url("reset.css")')
	assert is_css_prelude_atrule('@NAMESPACE svg url("http://www.w3.org/2000/svg")')
	assert is_css_prelude_atrule('@charset"utf-8"')
	assert !is_css_prelude_atrule('')
	assert !is_css_prelude_atrule('@media')
	assert !is_css_prelude_atrule('@imports')
	assert !is_css_prelude_atrule('@import-extra')
}
