module langserver

import json2
import lint
import os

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
fn apply_lsp_settings(mut config ServerConfig, settings json2.Any) {
	root := any_map(settings)
	vcss := if 'vcss' in root { any_get(settings, 'vcss') } else { settings }
	css := any_get(vcss, 'css')
	if severity := parse_unknown_property_severity(any_get(css, 'unknownProperties')) {
		config.unknown_properties = severity
	}
	lint_settings := any_get(vcss, 'lint')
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
		path := os.join_path(root, 'vcss-lint.json')
		if os.exists(path) {
			return path
		}
	}
	if os.exists('vcss-lint.json') {
		return 'vcss-lint.json'
	}
	return none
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
		return settings
	}
	cfg := lint.load_config(path) or { return settings }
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
	mut out := []json2.Any{}
	for d in lint.lint_parsed(doc.parsed,
		rules:                   settings.rules
		severity:                settings.severity
		known_custom_properties: settings.known_custom_properties
		used_custom_properties:  settings.used_custom_properties
	) {
		if d.rule in settings.ignore {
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
