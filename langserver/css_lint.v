module langserver

import json2
import lint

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
}

// LintSettings is the LSP-side lint configuration. Rules empty means the lint
// module's default rule set.
struct LintSettings {
mut:
	enabled bool
	rules   []string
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

fn (config ServerConfig) lint_settings() LintSettings {
	return LintSettings{
		enabled: config.lint_enabled
		rules:   config.lint_rules
	}
}

fn lint_owns_unknown_property(settings LintSettings) bool {
	if !settings.enabled {
		return false
	}
	rules := if settings.rules.len == 0 { lint.default_lint_rules } else { settings.rules }
	return 'unknown-property' in rules
}

fn lint_lsp_diagnostics(doc Document, settings LintSettings) []json2.Any {
	if !settings.enabled {
		return []
	}
	mut out := []json2.Any{}
	for d in lint.lint_parsed(doc.parsed, rules: settings.rules) {
		out << json2.Any(map[string]json2.Any{
			'range':    diagnostic_range(doc.runes, d.span)
			'severity': 2
			'source':   'vcss'
			'code':     'lint/${d.rule}'
			'message':  d.message
		})
	}
	return out
}
