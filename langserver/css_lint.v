module langserver

import json2
import lint
import os
import vcss

// UnknownPropertySeverity controls the LSP-only unknown-property diagnostic.
// The compiler never reports CSS property errors; this setting only changes
// what the language server publishes.
enum UnknownPropertySeverity {
	off
	hint
	warning
}

fn parse_unknown_property_severity(v json2.Any) ?UnknownPropertySeverity {
	match any_str(v) {
		'off' { return .off }
		'hint' { return .hint }
		'warning' { return .warning }
		else { return none }
	}
}

// apply_lsp_settings reads `vcss.css.unknownProperties` from an LSP settings
// object. Unknown or malformed values leave the current setting unchanged.

// apply_project_config merges vcss.json5 lint defaults into the LSP settings.
// Explicit client settings win because this runs before apply_lsp_settings.
fn apply_project_config(mut config ServerConfig, roots []string) {
	for root in roots {
		cfg := vcss.project_config_for(root) or { continue }
		if cfg.lint.rules.len > 0 {
			config.lint_rules = cfg.lint.rules
			config.lint_enabled = true
		}
		if cfg.lint.ignore.len > 0 {
			config.lint_ignore = cfg.lint.ignore
		}
		return
	}
}

fn apply_lsp_settings(mut config ServerConfig, settings json2.Any) {
	root := any_map(settings)
	vcss_settings := if 'vcss' in root { any_get(settings, 'vcss') } else { settings }
	css := any_get(vcss_settings, 'css')
	if severity := parse_unknown_property_severity(any_get(css, 'unknownProperties')) {
		config.unknown_properties = severity
	}
	lint_settings := any_get(vcss_settings, 'lint')
	enabled := any_get(lint_settings, 'enabled')
	if enabled is bool {
		config.lint_enabled = enabled
	}
	rules := any_get(lint_settings, 'rules')
	if rules is []json2.Any || rules is string {
		config.lint_rules = parse_lint_rule_list(rules)
	}
	ignore := any_get(lint_settings, 'ignore')
	if ignore is []json2.Any || ignore is string {
		config.lint_ignore = parse_lint_rule_list(ignore)
	}
	severity := any_get(lint_settings, 'severity')
	if severity is map[string]json2.Any {
		config.lint_severity = parse_lint_severity_map(severity)
	}
	config_path := any_str(any_get(lint_settings, 'config'))
	if config_path != '' {
		config.lint_config_path = config_path
	}
	baseline_path := any_str(any_get(lint_settings, 'baseline'))
	if baseline_path != '' {
		config.lint_baseline_path = baseline_path
	}
}

// LintSettings is the LSP-side lint configuration. Rules empty means the lint
// module's default rule set.
struct LintSettings {
mut:
	enabled                 bool
	rules                   []string
	ignore                  []string
	severity                map[string]lint.LintSeverity
	known_custom_properties []string
	used_custom_properties  []string
	config                  lint.LintConfig
	config_dir              string
	rules_explicit          bool
	baseline                lint.LintBaseline
	baseline_dir            string
}

fn parse_lint_rule_list(v json2.Any) []string {
	mut raw := []string{}
	if v is []json2.Any {
		for item in v {
			name := any_str(item).trim_space()
			if name != '' {
				raw << name
			}
		}
	} else {
		text := any_str(v)
		if text != '' {
			for part in text.split(',') {
				name := part.trim_space()
				if name != '' {
					raw << name
				}
			}
		}
	}
	mut out := []string{}
	for name in raw {
		if name == 'all' {
			for rule in lint.all_lint_rules {
				if rule !in out {
					out << rule
				}
			}
			continue
		}
		if lint.is_known_rule(name) && name !in out {
			out << name
		}
	}
	return out
}

fn parse_lint_severity_map(v json2.Any) map[string]lint.LintSeverity {
	mut out := map[string]lint.LintSeverity{}
	if v is map[string]json2.Any {
		for rule, value in v {
			if level := lint.parse_severity(any_str(value)) {
				out[rule] = level
			}
		}
	}
	return out
}

fn find_lint_config(roots []string) ?string {
	for root in roots {
		if path := lint.find_config_file(root) {
			return path
		}
	}
	return lint.find_config_file(os.getwd())
}

fn load_lsp_baseline(mut settings LintSettings, config ServerConfig, roots []string) {
	mut path := config.lint_baseline_path
	if path == '' && settings.config_dir != '' {
		path = lint.find_baseline_file(settings.config_dir) or { '' }
	}
	if path == '' {
		for root in roots {
			path = lint.find_baseline_file(root) or { '' }
			if path != '' {
				break
			}
		}
	}
	if path == '' {
		path = lint.find_baseline_file(os.getwd()) or { '' }
	}
	if path == '' || !os.exists(path) {
		return
	}
	settings.baseline = lint.load_baseline(path) or { lint.LintBaseline{} }
	base_dir := os.dir(path)
	settings.baseline_dir = if base_dir == '' { settings.config_dir } else { os.abs_path(base_dir) }
}

fn (config ServerConfig) lint_settings(roots []string) LintSettings {
	mut settings := LintSettings{
		enabled:  config.lint_enabled
		rules:    config.lint_rules.clone()
		ignore:   config.lint_ignore.clone()
		severity: config.lint_severity.clone()
	}
	path := if config.lint_config_path != '' {
		config.lint_config_path
	} else {
		find_lint_config(roots) or { '' }
	}
	if path == '' {
		load_lsp_baseline(mut settings, config, roots)
		return settings
	}
	cfg := lint.load_config(path) or { return settings }
	settings.config = cfg
	dir := os.dir(path)
	settings.config_dir = if dir == '' { os.getwd() } else { os.abs_path(dir) }
	if settings.rules.len > 0 {
		settings.rules_explicit = true
	}
	if settings.rules.len == 0 {
		settings.rules = cfg.rules.clone()
	}
	for rule in cfg.ignore {
		if rule !in settings.ignore {
			settings.ignore << rule
		}
	}
	for rule, value in cfg.severity {
		if level := lint.parse_severity(value) {
			settings.severity[rule] = level
		}
	}
	load_lsp_baseline(mut settings, config, roots)
	return settings
}

fn lint_owns_unknown_property(settings LintSettings) bool {
	if !settings.enabled {
		return false
	}
	if level := settings.severity['unknown-property'] {
		if level == .off {
			return false
		}
	}
	rules := if settings.rules.len == 0 { lint.default_lint_rules } else { settings.rules }
	return 'unknown-property' in rules
}

fn lsp_lint_severity(severity lint.LintSeverity) int {
	return match severity {
		.error { 1 }
		.warning { 2 }
		.hint { 4 }
		.off { 0 }
	}
}

fn lint_lsp_diagnostics(doc Document, settings LintSettings) []json2.Any {
	if !settings.enabled {
		return []
	}
	mut rules := settings.rules.clone()
	mut ignore := settings.ignore.clone()
	mut severity_levels := settings.severity.clone()
	if settings.config.overrides.len > 0 {
		relative := os.path_rel(settings.config_dir, os.abs_path(doc.parsed.filename)) or {
			doc.parsed.filename
		}
		effective := lint.config_for_path(settings.config, relative)
		if !settings.rules_explicit {
			rules = effective.rules
		}
		for rule in effective.ignore {
			if rule !in ignore {
				ignore << rule
			}
		}
		for rule, value in effective.severity {
			if level := lint.parse_severity(value) {
				severity_levels[rule] = level
			}
		}
	}
	mut diags := lint.lint_parsed(doc.parsed,
		rules:                   rules
		severity:                severity_levels
		known_custom_properties: settings.known_custom_properties
		used_custom_properties:  settings.used_custom_properties
	)
	if settings.baseline.findings.len > 0 {
		diags = lint.apply_baseline(diags, settings.baseline, base_dir: settings.baseline_dir)
	}
	mut out := []json2.Any{}
	for d in diags {
		if d.rule in ignore {
			continue
		}
		severity := lsp_lint_severity(d.severity)
		if severity == 0 {
			continue
		}
		out << json2.Any(map[string]json2.Any{
			'range':    diagnostic_range(doc.runes, d.span)
			'severity': severity
			'source':   'vcss'
			'code':     'lint/${d.rule}'
			'message':  d.message
		})
	}
	return out
}
