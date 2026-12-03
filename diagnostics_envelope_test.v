module vcss

fn test_diagnostic_envelope_from_check() {
	src := '@warn "careful";\n.a { color: red; }\n'
	result := check_source(src, 'app.vcss', CompileOptions{})
	report := diagnostics_from_check(result, true)
	assert report.version == 1
	assert report.error_count == 0
	assert report.warning_count == 1
	d := report.diagnostics[0]
	assert d.severity == .error
	assert d.source == 'vcss'
	assert d.code == 'user'
	assert d.category == 'user'
	assert d.path == 'app.vcss'
	assert d.range.start.line == 1
	assert d.message == 'careful'
}

fn test_diagnostic_envelope_from_compile_error() {
	result := check_source('.a { color: ; }\n', 'bad.vcss', CompileOptions{})
	report := diagnostics_from_check(result, false)
	assert report.error_count == 1
	d := report.diagnostics[0]
	assert d.severity == .error
	assert d.source == 'vcss'
	assert d.code != ''
	assert d.range.start.line == 1
}
