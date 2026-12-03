module vcss

import os

fn test_parse_project_config_json5() {
	cfg := parse_project_config('{
		// root is relative to the config file
		root: "src",
		aliases: { tokens: "src/tokens" },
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
	assert cfg.root == 'src'
	assert cfg.aliases['tokens'] == 'src/tokens'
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
	assert cfg.root == ''
	assert cfg.lint.enabled
	assert cfg.lint.max_warnings == -1
}

fn test_parse_project_config_accepts_single_quotes() {
	cfg := parse_project_config("{ aliases: { tokens: 'src/tokens' } }")!
	assert cfg.aliases['tokens'] == 'src/tokens'
}

fn test_parse_project_config_rejects_glob_alias() {
	if _ := parse_project_config('{ "aliases": { "src/*": "x" } }') {
		assert false, 'expected glob alias to be rejected'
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
	base := os.join_path(os.temp_dir(), 'project')
	cfg := ProjectConfig{
		path: os.join_path(base, '.vcss.json5')
	}
	assert cfg.resolve_project_path('src') == os.norm_path(os.join_path(base, 'src'))
	assert cfg.resolve_project_path('/abs') == '/abs'
}
