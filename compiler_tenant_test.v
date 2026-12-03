module vcss

fn test_compiler_module_caches_are_isolated() {
	mut first_overlay := new_overlay(EmptyProvider{})
	first_overlay.set('theme.vcss', '$brand := red;\n')
	mut first := new_compiler(CompileOptions{
		fs: SourceProvider(first_overlay)
	})
	first_css := first.compile('@use "theme.vcss";\n.a { color: theme.$brand; }\n',
		'app.vcss')!

	mut second_overlay := new_overlay(EmptyProvider{})
	second_overlay.set('theme.vcss', '$brand := blue;\n')
	mut second := new_compiler(CompileOptions{
		fs: SourceProvider(second_overlay)
	})
	second_css := second.compile('@use "theme.vcss";\n.a { color: theme.$brand; }\n',
		'app.vcss')!

	assert first_css.css.contains('red')
	assert second_css.css.contains('blue')
}
