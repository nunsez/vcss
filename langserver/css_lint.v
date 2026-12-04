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

// apply_project_config loads `.vcss.json5` for every workspace root. It returns
// read/parse errors so initialize can report them without failing the server.
fn project_root_key(path string) string {
	return vcss.canonical_path(path, false)
}

fn apply_project_config(mut config ServerConfig, roots []string) []string {
	mut errors := []string{}
	config.lint_settings_cache = map[string]LintSettings{}
	if config.project_configs.len == 0 {
		config.project_configs = map[string]vcss.ProjectConfig{}
	}
	for root in roots {
		path := vcss.find_project_config(root) or { continue }
		cfg := vcss.load_project_config(path) or {
			if !config.reported_config_errors[path] {
				config.reported_config_errors[path] = true
				errors << 'vcss: ${path}: ${err.msg()}'
			}
			continue
		}
		lint.validate_config(lint.config_from_project(cfg.lint)) or {
			if !config.reported_config_errors[path] {
				config.reported_config_errors[path] = true
				errors << 'vcss: ${path}: ${err.msg()}'
			}
			continue
		}
		key := project_root_key(root)
		config.project_configs[key] = cfg
		config.project_configs[os.norm_path(os.abs_path(root))] = cfg
	}
	return errors
}

fn parse_lint_severity_map_strings(values map[string]string) map[string]lint.LintSeverity {
	mut out := map[string]lint.LintSeverity{}
	for rule, value in values {
		if level := lint.parse_severity(value) {
			out[rule] = level
		}
	}
	return out
}

fn report_config_errors(errors []string) {
	for message in errors {
		send_raw_notification('window/showMessage', json2.encode(map[string]json2.Any{
			'type':    json2.Any(1)
			'message': json2.Any(message)
		}))
		send_raw_notification('window/logMessage', json2.encode(map[string]json2.Any{
			'type':    json2.Any(1)
			'message': json2.Any(message)
		}))
	}
}

fn (config &ServerConfig) project_for_uri(roots []string, path string) vcss.ProjectConfig {
	path_abs := os.norm_path(os.abs_path(path))
	for root in roots {
		root_abs := os.norm_path(os.abs_path(root))
		if path_abs == root_abs || path_abs.starts_with(root_abs + os.path_separator) {
			for key in [project_root_key(root), root_abs] {
				if cfg := config.project_configs[key] {
					return cfg
				}
			}
		}
	}
	root := vcss.root_for_path(roots, path)
	key := project_root_key(root)
	if cfg := config.project_configs[key] {
		return cfg
	}
	if config.project_configs.len == 0 {
		if cfg := vcss.project_config_for(path) {
			return cfg
		}
	}
	return vcss.ProjectConfig{}
}

fn (config &ServerConfig) lint_settings_for_uri(roots []string, path string) LintSettings {
	cfg := config.project_for_uri(roots, path)
	if cfg.path == '' {
		return config.lint_settings(roots)
	}
	return config.lint_settings_for_project(roots, cfg)
}

fn apply_lsp_settings(mut config ServerConfig, settings json2.Any) {
	config.lint_settings_cache = map[string]LintSettings{}
	// Each settings payload is authoritative for the lint overrides: a key
	// that is absent falls back to the project config instead of keeping a
	// stale value from a previous workspace/editor configuration.
	config.lint_enabled = none
	config.lint_rules = []
	config.lint_rules_set = false
	config.lint_ignore = []
	config.lint_ignore_set = false
	config.lint_severity = map[string]lint.LintSeverity{}
	config.lint_severity_set = false
	config.lint_baseline_path = ''
	config.lint_config_path = ''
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
		config.lint_rules_set = true
	}
	ignore := any_get(lint_settings, 'ignore')
	if ignore is []json2.Any || ignore is string {
		config.lint_ignore = parse_lint_rule_list(ignore)
		config.lint_ignore_set = true
	}
	severity := any_get(lint_settings, 'severity')
	if severity is map[string]json2.Any {
		config.lint_severity = parse_lint_severity_map(severity)
		config.lint_severity_set = true
	}
	baseline_path := any_str(any_get(lint_settings, 'baseline'))
	if baseline_path != '' {
		config.lint_baseline_path = baseline_path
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
	config                  lint.LintConfig
	config_dir              string
	rules_explicit          bool
	baseline                lint.LintBaseline
	baseline_dir            string
	workspace_truncated     bool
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

fn load_lsp_baseline(mut settings LintSettings, config ServerConfig, roots []string, project_baseline string) {
	mut path := config.lint_baseline_path
	if path == '' {
		path = project_baseline
	}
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

fn (mut config ServerConfig) cached_lint_settings(roots []string) LintSettings {
	key := 'roots|' + roots.join('\x1f') + '|' + config.lint_config_path
	if settings := config.lint_settings_cache[key] {
		return settings
	}
	settings := config.lint_settings(roots)
	if config.lint_settings_cache.len == 0 {
		config.lint_settings_cache = map[string]LintSettings{}
	}
	config.lint_settings_cache[key] = settings
	return settings
}

fn (mut config ServerConfig) cached_lint_settings_for_uri(roots []string, path string) LintSettings {
	cfg := config.project_for_uri(roots, path)
	if cfg.path == '' {
		return config.cached_lint_settings(roots)
	}
	key := 'uri|' + cfg.path + '|' + roots.join('\x1f') + '|' + config.lint_config_path
	if settings := config.lint_settings_cache[key] {
		return settings
	}
	settings := config.lint_settings_for_project(roots, cfg)
	if config.lint_settings_cache.len == 0 {
		config.lint_settings_cache = map[string]LintSettings{}
	}
	config.lint_settings_cache[key] = settings
	return settings
}

fn (config ServerConfig) lint_settings(roots []string) LintSettings {
	mut cfg := vcss.ProjectConfig{}
	if config.lint_config_path != '' {
		cfg = vcss.load_project_config(config.lint_config_path) or {
			vcss.ProjectConfig{}
		}
	} else {
		for root in roots {
			path := vcss.find_project_config(root) or { continue }
			cfg = vcss.load_project_config(path) or { continue }
			break
		}
	}
	return config.lint_settings_for_project(roots, cfg)
}

fn (config ServerConfig) lint_settings_for_project(roots []string, project vcss.ProjectConfig) LintSettings {
	mut cfg := project
	if config.lint_config_path != '' {
		cfg = vcss.load_project_config(config.lint_config_path) or { project }
	}
	mut settings := LintSettings{
		enabled:        config.lint_enabled or { false }
		rules:          config.lint_rules.clone()
		ignore:         config.lint_ignore.clone()
		severity:       config.lint_severity.clone()
		rules_explicit: config.lint_rules_set
	}
	if cfg.path != '' {
		if config.lint_enabled == none {
			settings.enabled = cfg.lint.enabled
		}
		if !config.lint_rules_set {
			settings.rules = cfg.lint.rules.clone()
		}
		if !config.lint_ignore_set {
			settings.ignore = cfg.lint.ignore.clone()
		}
		if !config.lint_severity_set {
			settings.severity = parse_lint_severity_map_strings(cfg.lint.severity)
		}
		settings.config = lint.config_from_project(cfg.lint)
		settings.config_dir = cfg.config_dir()
	} else {
		settings.config = config.lint_config
		settings.config_dir = config.lint_config_dir
	}
	mut project_baseline := ''
	if cfg.path != '' && cfg.lint.baseline != '' {
		project_baseline = cfg.resolve_project_path(cfg.lint.baseline)
	}
	load_lsp_baseline(mut settings, config, roots, project_baseline)
	return settings
}

fn lint_owns_unknown_property(settings LintSettings, path string) bool {
	if !settings.enabled {
		return false
	}
	relative := os.path_rel(settings.config_dir, os.abs_path(path)) or { path }
	effective := lint.effective_config(settings.config, relative, settings.rules,
		settings.ignore, settings.severity, settings.rules_explicit)
	if 'unknown-property' in effective.ignore {
		return false
	}
	if level := effective.severity['unknown-property'] {
		if level == .off {
			return false
		}
	}
	rules := if effective.rules.len == 0 { lint.default_lint_rules } else { effective.rules }
	return 'unknown-property' in rules
}

fn lint_rule_active(settings LintSettings, rule string) bool {
	if rule in settings.ignore {
		return false
	}
	rules := if settings.rules.len == 0 { lint.default_lint_rules } else { settings.rules }
	if rule !in rules {
		return false
	}
	if level := settings.severity[rule] {
		return level != .off
	}
	return true
}

fn lint_needs_custom_property_workspace(settings LintSettings) bool {
	if !settings.enabled {
		return false
	}
	custom_rules := ['undefined-custom-property', 'unused-custom-property']
	for rule in custom_rules {
		if lint_rule_active(settings, rule) {
			return true
		}
	}
	for override in settings.config.overrides {
		for rule in custom_rules {
			if rule in override.ignore {
				continue
			}
			if 'all' in override.rules || rule in override.rules {
				if level := override.severity[rule] {
					if lint.parse_severity(level) or { lint.LintSeverity.warning } == .off {
						continue
					}
				}
				return true
			}
		}
	}
	return false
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
	relative := os.path_rel(settings.config_dir, os.abs_path(doc.parsed.filename)) or {
		doc.parsed.filename
	}
	effective := lint.effective_config(settings.config, relative, settings.rules,
		settings.ignore, settings.severity, settings.rules_explicit)
	mut diags := lint.lint_parsed(doc.parsed,
		rules:                   effective.rules
		ignore:                  effective.ignore
		severity:                effective.severity
		known_custom_properties: settings.known_custom_properties
		used_custom_properties:  settings.used_custom_properties
	)
	if settings.baseline.findings.len > 0 {
		diags = lint.apply_baseline(diags, settings.baseline, base_dir: settings.baseline_dir)
	}
	mut out := []json2.Any{}
	for d in diags {
		if d.rule in effective.ignore {
			continue
		}
		severity := lsp_lint_severity(d.severity)
		if severity == 0 {
			continue
		}
		out << json2.Any(map[string]json2.Any{
			'range':    diagnostic_range_lines(doc.lines, d.span)
			'severity': severity
			'source':   'vcss'
			'code':     'lint/${d.rule}'
			'message':  d.message
		})
	}
	if settings.workspace_truncated {
		out << json2.Any(map[string]json2.Any{
			'range':    diagnostic_range_lines(doc.lines, vcss.Span{ line: 1, col: 1 })
			'severity': 2
			'source':   'vcss'
			'code':     'lint/workspace-truncated'
			'message':  'lint workspace scan was truncated; custom-property results may be incomplete'
		})
	}
	return out
}
