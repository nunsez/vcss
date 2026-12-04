module lint

import vcss

fn rules_of(diags []LintDiagnostic) []string {
	mut out := []string{}
	for d in diags {
		out << d.rule
	}
	return out
}

fn test_unknown_property_rule() {
	src := 'a {\n  colr: red;\n  color: blue;\n  --custom: 1;\n  -webkit-foo: 1;\n}\n'
	diags := lint_source(src, 'test.vcss', rules: ['unknown-property'])
	assert diags.len == 1
	assert diags[0].rule == 'unknown-property'
	assert diags[0].span.line == 2
	assert diags[0].message.contains('colr')
}

fn test_duplicate_property_is_scoped() {
	src := 'a {\n  color: red;\n  color: blue;\n  b { color: green; }\n}\n'
	diags := lint_source(src, 'test.vcss', rules: ['duplicate-property'])
	assert diags.len == 1
	assert diags[0].span.line == 3
	assert diags[0].message.contains('color')
}

fn test_empty_rule_ignores_comments() {
	src := 'a { }\nb { /* nothing */ }\nc { color: red; }\n'
	diags := lint_source(src, 'test.vcss', rules: ['empty-rule'])
	assert diags.len == 2
	assert diags[0].span.line == 1
	assert diags[1].span.line == 2
}

fn test_default_rules_and_selection() {
	src := 'a { colr: red; color: red; color: blue; }\n'
	all := lint_source(src, 'test.vcss', rules: ['all'])
	assert 'unknown-property' in rules_of(all)
	assert 'duplicate-property' in rules_of(all)
	only := lint_source(src, 'test.vcss', rules: ['empty-rule'])
	assert only.len == 0
	assert is_known_rule('unknown-property')
	assert !is_known_rule('not-a-rule')
}

fn test_important_rule() {
	src := 'a {\n  color: red !important;\n  width: 1px;\n}\n'
	diags := lint_source(src, 'test.vcss', rules: ['important'])
	assert diags.len == 1
	assert diags[0].rule == 'important'
	assert diags[0].span.line == 2
}

fn test_unknown_at_rule() {
	src := '@media (min-width: 1px) {\n  a { color: red; }\n}\n@made-up {\n  b { color: red; }\n}\n'
	diags := lint_source(src, 'test.vcss', rules: ['unknown-at-rule'])
	assert diags.len == 1
	assert diags[0].message.contains('@made-up')
}

fn test_unused_variable_rule() {
	src := 'a {\n  $used := 1;\n  $unused := 2;\n  color: $used;\n}\n'
	parsed := vcss.parse_source(src, 'test.vcss')
	assert parsed.errors.len == 0
	assert unused_variable_diagnostics(parsed).len == 1
	assert lint_parsed(parsed, rules: ['unused-variable']).len == 1
	diags := lint_source(src, 'test.vcss', rules: ['unused-variable'])
	assert diags.len == 1
	assert diags[0].message.contains('$unused')
	top := lint_source('$exported := 1;\n', 'test.vcss', rules: ['unused-variable'])
	assert top.len == 0
	loop := lint_source('@each $item in [a] {\n  b { color: red; }\n}\n', 'test.vcss',
		rules: [
			'unused-variable',
		]
	)
	assert loop.len == 1
	assert loop[0].message.contains('$item')
}

fn test_lint_config_parse() {
	cfg := parse_config('{"rules":["important"],"ignore":["empty-rule"]}') or {
		panic('invalid config')
	}
	assert cfg.rules == ['important']
	assert cfg.ignore == ['empty-rule']
	assert parse_config('{"rules":["nope"]}') or { LintConfig{} }.rules == ['nope']
}

fn test_severity_override_and_off() {
	src := 'a { color: red !important; }\n'
	hint := lint_source(src, 'test.vcss',
		rules:    ['important']
		severity: {
			'important': .hint
		}
	)
	assert hint.len == 1
	assert hint[0].severity == .hint
	off := lint_source(src, 'test.vcss',
		rules:    ['important']
		severity: {
			'important': .off
		}
	)
	assert off.len == 0
	cfg := parse_config('{"severity":{"important":"error"}}') or { panic('invalid config') }
	assert cfg.severity['important'] == 'error'
	assert parse_severity('nope') == none
}

fn test_custom_property_rules() {
	src := '.a {\n  --used: red;\n  --unused: blue;\n  color: var(--used);\n  background: var(--missing, red);\n}\n'
	undefined := lint_source(src, 'test.vcss', rules: ['undefined-custom-property'])
	assert undefined.len == 1
	assert undefined[0].message.contains('--missing')
	unused := lint_source(src, 'test.vcss', rules: ['unused-custom-property'])
	assert unused.len == 1
	assert unused[0].message.contains('--unused')
	assert 'undefined-custom-property' in all_lint_rules
	assert 'unused-custom-property' in all_lint_rules
}

fn test_lint_suppression_comments() {
	next_line := '// vcss-lint-disable-next-line important\na { color: red !important; }\n'
	assert lint_source(next_line, 'test.vcss', rules: ['important']).len == 0
	line := 'a { color: red !important; } // vcss-lint-disable-line important\n'
	assert lint_source(line, 'test.vcss', rules: ['important']).len == 0
	all := '// vcss-lint-disable-next-line\na { color: red !important; }\n'
	assert lint_source(all, 'test.vcss', rules: ['important']).len == 0
	other := '// vcss-lint-disable-next-line empty-rule\na { color: red !important; }\n'
	assert lint_source(other, 'test.vcss', rules: ['important']).len == 1
}

fn test_custom_property_workspace_options() {
	undefined := lint_source('.a { color: var(--remote); }\n', 'test.vcss',
		rules:                   ['undefined-custom-property']
		known_custom_properties: ['--remote']
	)
	assert undefined.len == 0
	unused := lint_source('.a {\n  --local: red;\n}\n', 'test.vcss',
		rules:                  ['unused-custom-property']
		used_custom_properties: ['--local']
	)
	assert unused.len == 0
	registered := lint_source('@property --space { syntax: "<length>"; inherits: false; }\n.a { margin: var(--space); }\n',
		'test.vcss',
		rules: ['undefined-custom-property']
	)
	assert registered.len == 0
}

fn test_glob_and_config_overrides() {
	assert match_glob('**/*.vcss', 'src/a.vcss')
	assert match_glob('src/**/*.vcss', 'src/nested/a.vcss')
	assert match_glob('*.vcss', 'a.vcss')
	assert !match_glob('*.vcss', 'src/a.vcss')
	assert match_glob('src/?.vcss', 'src/a.vcss')
	cfg := parse_config('{"rules":["important"],"overrides":[{"files":["src/**"],"rules":["unknown-property"],"severity":{"unknown-property":"error"}}]}')!
	override := config_for_path(cfg, 'src/a.vcss')
	assert override.rules == ['unknown-property']
	assert override.severity['unknown-property'] == 'error'
	base := config_for_path(cfg, 'other/a.vcss')
	assert base.rules == ['important']
}

fn test_override_ignore_is_merged_with_base() {
	cfg := LintConfig{
		ignore:    ['important']
		overrides: [
			LintOverride{
				files:  ['src/**']
				rules:  ['important']
				ignore: []
			},
		]
	}
	out := config_for_path(cfg, 'src/a.vcss')
	assert 'important' in out.ignore
}

fn test_lint_baseline() {
	diags := [
		LintDiagnostic{
			rule:     'important'
			severity: .warning
			path:     '/tmp/a.vcss'
			span:     vcss.Span{
				line: 1
				col:  1
			}
			message:  'Avoid !important'
		},
	]
	baseline := LintBaseline{
		version:  1
		findings: [
			LintBaselineEntry{
				rule:    'important'
				path:    'a.vcss'
				message: 'Avoid !important'
			},
		]
	}
	kept := apply_baseline(diags, baseline, base_dir: '/tmp')
	assert kept.len == 0
	other := apply_baseline(diags, baseline, base_dir: '/other')
	assert other.len == 1
}

fn test_lint_baseline_rejects_unknown_version() {
	if _ := parse_baseline('{"version":2,"findings":[]}') {
		assert false
	} else {
		assert err.msg().contains('expected 1')
	}
}

fn test_lint_baseline_normalizes_relative_paths() {
	diags := [
		LintDiagnostic{
			rule:     'important'
			severity: .warning
			path:     '/tmp/src/a.vcss'
			span:     vcss.Span{
				line: 1
				col:  1
			}
			message:  'Avoid !important'
		},
	]
	baseline := LintBaseline{
		version:  1
		findings: [
			LintBaselineEntry{
				rule:    'important'
				path:    'a.vcss'
				message: 'Avoid !important'
			},
		]
	}
	kept := apply_baseline(diags, baseline, base_dir: '/tmp/src')
	assert kept.len == 0
}

fn test_unknown_property_skips_at_rule_descriptors() {
	src := '@property --x {\n  syntax: "<color>";\n  inherits: false;\n  initial-value: red;\n}\n@font-face {\n  font-family: X;\n  src: url(x.woff2);\n  font-display: swap;\n}\n@page {\n  size: A4;\n  margin: 1cm;\n}\n.a { color: red; }\n'
	diags := lint_source(src, 'test.vcss', rules: ['unknown-property'])
	assert diags.len == 0
}

fn test_unused_custom_property_inherits_across_scopes() {
	src := ':root { --brand: red; }\n.a { color: var(--brand); }\n'
	diags := lint_source(src, 'test.vcss', rules: ['unused-custom-property'])
	assert diags.len == 0
}

fn test_important_ignores_strings_and_comments() {
	src := '.a { content: "!important"; }\n.b { color: red /* !important */; }\n.c { color: red !important; }\n'
	diags := lint_source(src, 'test.vcss', rules: ['important'])
	assert diags.len == 1
	assert diags[0].span.line == 3
}

fn test_important_accepts_whitespace_and_comments() {
	src := '.a { color: red ! important; }\n.b { color: red !/* comment */important; }\n.c { color: red ! "important"; }\n'
	diags := lint_source(src, 'test.vcss', rules: ['important'])
	assert diags.len == 2
	assert diags[0].span.line == 1
	assert diags[1].span.line == 2
}

fn test_suppression_ignores_strings_and_block_comments() {
	src := '.a { content: "// vcss-lint-disable-next-line important"; }\n.b { color: red !important; }\n/* // vcss-lint-disable-next-line important */\n.c { color: blue !important; }\n// vcss-lint-disable-next-line important\n.d { color: green !important; }\n'
	diags := lint_source(src, 'test.vcss', rules: ['important'])
	assert diags.len == 2
	assert diags[0].span.line == 2
	assert diags[1].span.line == 4
}

fn test_unknown_at_rule_skips_vcss_directives() {
	src := '@use "tokens.css";\n@mixin m { color: red; }\n.a { @include m; }\n@media (min-width: 1px) { .b { color: red; } }\n'
	diags := lint_source(src, 'test.vcss', rules: ['unknown-at-rule'])
	assert diags.len == 0
}

fn test_lint_diagnostics_envelope() {
	findings := lint_source('.a { color: red !important; }\n', 'a.vcss', LintOptions{
		rules: ['important']
	})
	diags := diagnostics_from_lint(findings)
	assert diags.len == 1
	assert diags[0].source == 'vcss-lint'
	assert diags[0].code == 'important'
	assert diags[0].category == 'lint'
	assert diags[0].severity == vcss.DiagnosticSeverity.warning
}

fn test_include_content_body_is_linted() {
	src := '@mixin box($x) { @content; }\n.a { @include box(1) { colr: red; } }\n'
	unknown := lint_source(src, 'test.vcss', rules: ['unknown-property'])
	assert unknown.len == 1
	assert unknown[0].rule == 'unknown-property'
	duplicate := lint_source('@mixin box($x) { @content; }\n.a { @include box(1) { color: red; color: blue; } }\n',
		'test.vcss',
		rules: ['duplicate-property']
	)
	assert duplicate.len == 1
}

fn test_unused_variable_sees_reference_in_include_content() {
	src := '@mixin box($x) { @content; }\n.a { $color := red; @include box(1) { color: $color; } }\n'
	diags := lint_source(src, 'test.vcss', rules: ['unused-variable'])
	assert diags.len == 0
}
