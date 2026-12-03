module vcss

fn test_parse_project_config_json5() {
	cfg := parse_project_config('{
		// root is relative to the config file
		input: ["src/main.vcss", "src/admin.vcss"],
		root: "src",
		aliases: { tokens: "src/tokens" },
		output: { dir: "public", fileNames: "[dir]/[name]-[hash:8].css", sourceMap: true, clean: true, },
		lint: {
			enabled: false,
			rules: ["important"],
			ignore: ["empty-rule"],
			maxWarnings: 0,
			severity: { important: "error" },
			overrides: [{ files: ["legacy/**"], rules: ["important"] }],
			baseline: "vcss-lint-baseline.json",
		},
		warnings: { asErrors: true, },
	}')!
	assert cfg.input == ['src/main.vcss', 'src/admin.vcss']
	assert cfg.root == 'src'
	assert cfg.aliases['tokens'] == 'src/tokens'
	assert cfg.output.dir == 'public'
	assert cfg.output.file_names == '[dir]/[name]-[hash:8].css'
	assert cfg.output.source_map
	assert cfg.output.clean
	assert !cfg.lint.enabled
	assert cfg.lint.rules == ['important']
	assert cfg.lint.ignore == ['empty-rule']
	assert cfg.lint.max_warnings == 0
	assert cfg.lint.severity['important'] == 'error'
	assert cfg.lint.overrides[0].files == ['legacy/**']
	assert cfg.lint.baseline == 'vcss-lint-baseline.json'
	assert cfg.warnings.as_errors
}

fn test_parse_project_config_defaults() {
	cfg := parse_project_config('{}')!
	assert cfg.input.len == 0
	assert cfg.output.dir == 'dist'
	assert cfg.output.file_names == '[name].css'
	assert !cfg.output.source_map
	assert !cfg.output.clean
	assert cfg.lint.enabled
	assert cfg.lint.max_warnings == -1
}

fn test_parse_project_config_accepts_single_quotes() {
	cfg := parse_project_config("{ input: ['src/main.vcss'], aliases: { tokens: 'src/tokens' } }")!
	assert cfg.input == ['src/main.vcss']
	assert cfg.aliases['tokens'] == 'src/tokens'
}

fn test_parse_project_config_rejects_glob_alias() {
	if _ := parse_project_config('{ "aliases": { "src/*": "x" } }') {
		assert false, 'expected glob alias to be rejected'
	}
}

fn test_parse_project_config_rejects_bad_output_template() {
	for template in ['main.css', '[name', '[bogus]/[name].css', '[hash:x]/[name].css'] {
		if _ := parse_project_config('{ output: { fileNames: "${template}" } }') {
			assert false, 'expected template "${template}" to be rejected'
		}
	}
}

fn test_parse_project_config_rejects_bad_lint_override() {
	if _ := parse_project_config('{ lint: { overrides: [{ rules: ["important"] }] } }') {
		assert false, 'expected empty override files to be rejected'
	}
	if _ := parse_project_config('{ lint: { severity: { important: "nope" } } }') {
		assert false, 'expected bad severity to be rejected'
	}
}

fn test_project_config_resolve_path() {
	cfg := ProjectConfig{
		path: '/tmp/project/.vcss.json5'
	}
	assert cfg.resolve_project_path('src') == '/tmp/project/src'
	assert cfg.resolve_project_path('/abs') == '/abs'
}
