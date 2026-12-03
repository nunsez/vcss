module vcss

fn test_parse_project_config_json5() {
	cfg := parse_project_config('{
		// root is relative to the config file
		root: "src",
		aliases: { tokens: "src/tokens" },
		targetBrowsers: ["last 2 versions"],
		output: { dir: "dist", sourceMap: true, },
		lint: { rules: ["important"], ignore: ["empty-rule"], maxWarnings: 0, },
		warnings: { asErrors: true, },
	}')!
	assert cfg.root == 'src'
	assert cfg.aliases['tokens'] == 'src/tokens'
	assert cfg.target_browsers == ['last 2 versions']
	assert cfg.output.dir == 'dist'
	assert cfg.output.source_map
	assert cfg.lint.max_warnings == 0
	assert cfg.warnings.as_errors
}

fn test_parse_project_config_accepts_single_quotes() {
	cfg := parse_project_config("{ root: 'src', aliases: { tokens: 'src/tokens' } }")!
	assert cfg.root == 'src'
	assert cfg.aliases['tokens'] == 'src/tokens'
}

fn test_parse_project_config_rejects_glob_alias() {
	if _ := parse_project_config('{ "aliases": { "src/*": "x" } }') {
		assert false, 'expected glob alias to be rejected'
	} else {
		assert err.msg().contains('not globs')
	}
}

fn test_project_config_resolve_path() {
	cfg := ProjectConfig{
		path: '/tmp/project/vcss.json5'
	}
	assert cfg.resolve_project_path('src') == '/tmp/project/src'
	assert cfg.resolve_project_path('/abs') == '/abs'
}
