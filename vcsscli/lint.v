module vcsscli

import json2
import lint
import os
import vcss

const lint_help_text = 'usage: vcss lint [options] <path>\n\narguments:\n  <path>               a .vcss file, a directory, or - for stdin\n\noptions:\n  --rules <list>       comma-separated rules (default: unknown-property,\n                       duplicate-property,empty-rule); all selects every rule\n  --ignore <list>      comma-separated rules to suppress\n  --config <path>      JSON config; defaults to vcss-lint.json when present\n  --format <format>    text (default) or json\n  --max-warnings <n>   exit 1 only when findings exceed <n>\n  --filename <path>    virtual filename for stdin diagnostics\n  -h, --help           show this help\n  --                   end of options; everything after is <path>\n\nrules: unknown-property, duplicate-property, empty-rule, important,\n       unused-variable, unknown-at-rule\n\nlint is opt-in: vcss build, --check and --warnings-as-errors never run it.\n'

struct LintCliOptions {
mut:
	input        string
	has_input    bool
	rules        []string
	ignore       []string
	config       string
	format       string = 'text'
	max_warnings ?int
	filename     string
	help         bool
}

struct LintJsonDiagnostic {
	rule     string
	severity string
	path     string
	line     int
	column   int
	message  string
}

struct LintJsonReport {
	version          int
	diagnostic_count int @[json: 'diagnostic_count']
	diagnostics      []LintJsonDiagnostic
}

struct LintAccumulator {
mut:
	findings  []lint.LintDiagnostic
	had_error bool
}

fn lint_usage_error(msg string) IError {
	return CliError{
		code:    2
		message: msg
		usage:   lint_help_text
	}
}

fn parse_lint_rules(value string) ![]string {
	mut out := []string{}
	for part in value.split(',') {
		rule := part.trim_space()
		if rule == '' {
			continue
		}
		if rule == 'all' || lint.is_known_rule(rule) {
			out << rule
		} else {
			return lint_usage_error('unknown lint rule "${rule}"')
		}
	}
	return out
}

fn parse_lint_format(value string) !string {
	if value == 'text' || value == 'json' {
		return value
	}
	return lint_usage_error('unknown lint format "${value}"; supported: text, json')
}

fn parse_lint_args(args []string) !LintCliOptions {
	mut o := LintCliOptions{}
	mut i := 0
	mut end_flags := false
	for i < args.len {
		a := args[i]
		if !end_flags {
			if a == '--' {
				end_flags = true
				i++
				continue
			}
			if a == '-h' || a == '--help' {
				o.help = true
				i++
				continue
			}
			if a == '--rules' {
				if i + 1 >= args.len {
					return lint_usage_error('option ${a} requires a value')
				}
				o.rules << parse_lint_rules(args[i + 1])!
				i += 2
				continue
			}
			if a.starts_with('--rules=') {
				o.rules << parse_lint_rules(a['--rules='.len..])!
				i++
				continue
			}
			if a == '--ignore' {
				if i + 1 >= args.len {
					return lint_usage_error('option ${a} requires a value')
				}
				o.ignore << parse_lint_rules(args[i + 1])!
				i += 2
				continue
			}
			if a.starts_with('--ignore=') {
				o.ignore << parse_lint_rules(a['--ignore='.len..])!
				i++
				continue
			}
			if a == '--config' {
				if i + 1 >= args.len {
					return lint_usage_error('option ${a} requires a value')
				}
				o.config = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--config=') {
				o.config = a['--config='.len..]
				i++
				continue
			}
			if a == '--format' {
				if i + 1 >= args.len {
					return lint_usage_error('option ${a} requires a value')
				}
				o.format = parse_lint_format(args[i + 1])!
				i += 2
				continue
			}
			if a.starts_with('--format=') {
				o.format = parse_lint_format(a['--format='.len..])!
				i++
				continue
			}
			if a == '--max-warnings' {
				if i + 1 >= args.len {
					return lint_usage_error('option ${a} requires a value')
				}
				o.max_warnings = parse_max_warnings(args[i + 1])!
				i += 2
				continue
			}
			if a.starts_with('--max-warnings=') {
				o.max_warnings = parse_max_warnings(a['--max-warnings='.len..])!
				i++
				continue
			}
			if a == '--filename' {
				if i + 1 >= args.len {
					return lint_usage_error('option ${a} requires a value')
				}
				o.filename = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--filename=') {
				o.filename = a['--filename='.len..]
				i++
				continue
			}
			if a.len > 1 && a.starts_with('-') && a != '-' {
				return lint_usage_error('unknown lint option "${a}"')
			}
		}
		if o.has_input {
			return lint_usage_error('unexpected extra argument "${a}"')
		}
		o.input = a
		o.has_input = true
		i++
	}
	if o.help {
		return o
	}
	if !o.has_input {
		return lint_usage_error('lint requires <path> or -')
	}
	if o.filename != '' && o.input != '-' {
		return lint_usage_error('--filename is only valid with stdin (-)')
	}
	if o.input != '-' && o.input != '' && !o.input.ends_with('.vcss') && !os.is_dir(o.input) {
		return lint_usage_error('input must be a .vcss file, a directory, or - for stdin')
	}
	return o
}

fn lint_config_path(o LintCliOptions) ?string {
	if o.config != '' {
		return o.config
	}
	if os.exists('vcss-lint.json') {
		return 'vcss-lint.json'
	}
	return none
}

fn validate_lint_config(cfg lint.LintConfig, path string) ! {
	for rule in cfg.rules {
		if rule != 'all' && !lint.is_known_rule(rule) {
			return lint_usage_error('unknown lint rule "${rule}" in ${path}')
		}
	}
	for rule in cfg.ignore {
		if rule != 'all' && !lint.is_known_rule(rule) {
			return lint_usage_error('unknown lint rule "${rule}" in ${path}')
		}
	}
	for rule, value in cfg.severity {
		if rule != 'all' && !lint.is_known_rule(rule) {
			return lint_usage_error('unknown lint rule "${rule}" in ${path}')
		}
		if lint.parse_severity(value) == none {
			return lint_usage_error('unknown severity "${value}" for "${rule}" in ${path}')
		}
	}
}

fn resolve_lint_rules(o LintCliOptions) !([]string, []string, map[string]lint.LintSeverity) {
	mut rules := o.rules.clone()
	mut ignore := o.ignore.clone()
	mut severity := map[string]lint.LintSeverity{}
	if path := lint_config_path(o) {
		cfg := lint.load_config(path) or { return lint_usage_error(err.msg()) }
		validate_lint_config(cfg, path)!
		if rules.len == 0 {
			rules = cfg.rules.clone()
		}
		for rule in cfg.ignore {
			if rule !in ignore {
				ignore << rule
			}
		}
		for rule, value in cfg.severity {
			if level := lint.parse_severity(value) {
				severity[rule] = level
			}
		}
	}
	mut deduped := []string{}
	for rule in rules {
		if rule !in deduped {
			deduped << rule
		}
	}
	return deduped, ignore, severity
}

fn collect_lint_files(dir string) ![]string {
	mut out := []string{}
	mut entries := os.ls(dir) or { return error('cannot read directory ${dir}: ${err.msg()}') }
	entries.sort()
	for name in entries {
		if name.starts_with('.') {
			continue
		}
		path := os.join_path(dir, name)
		if os.is_dir(path) {
			out << collect_lint_files(path)!
		} else if name.ends_with('.vcss') {
			out << path
		}
	}
	return out
}

fn lint_into(mut acc LintAccumulator, source string, filename string, rules []string, ignore []string, severity map[string]lint.LintSeverity) {
	tune_gc(source.len)
	parsed := vcss.parse_source(source, filename)
	if parsed.errors.len > 0 {
		for e in parsed.errors {
			eprintln(e.msg())
		}
		acc.had_error = true
		return
	}
	for d in lint.lint_parsed(parsed, rules: rules, severity: severity) {
		if d.rule in ignore {
			continue
		}
		acc.findings << d
	}
}

fn lint_path_into(mut acc LintAccumulator, path string, rules []string, ignore []string, severity map[string]lint.LintSeverity) {
	source := read_source_file(path) or {
		eprintln('vcss: ${err.msg()}')
		acc.had_error = true
		return
	}
	lint_into(mut acc, source, path, rules, ignore, severity)
}

fn print_lint_findings(findings []lint.LintDiagnostic, format string) {
	if format == 'json' {
		mut items := []LintJsonDiagnostic{cap: findings.len}
		for d in findings {
			items << LintJsonDiagnostic{
				rule:     d.rule
				severity: d.severity.str()
				path:     d.path
				line:     d.span.line
				column:   d.span.col
				message:  d.message
			}
		}
		report := LintJsonReport{
			version:          1
			diagnostic_count: findings.len
			diagnostics:      items
		}
		println(json2.encode(report, escape_unicode: true, time_as_unix: true))
		return
	}
	for d in findings {
		println('${d.path}:${d.span.line}:${d.span.col}: ${d.severity.str()}: ${d.message} [${d.rule}]')
	}
}

fn run_lint(args []string) !int {
	o := parse_lint_args(args)!
	if o.help {
		print(lint_help_text)
		return 0
	}
	rules, ignore, severity := resolve_lint_rules(o)!
	mut acc := LintAccumulator{}
	if o.input == '-' {
		source := read_stdin() or { return error(err.msg()) }
		filename := if o.filename != '' { o.filename } else { '<stdin>' }
		lint_into(mut acc, source, filename, rules, ignore, severity)
	} else if os.is_dir(o.input) {
		files := collect_lint_files(o.input)!
		for file in files {
			lint_path_into(mut acc, file, rules, ignore, severity)
		}
	} else {
		lint_path_into(mut acc, o.input, rules, ignore, severity)
	}
	print_lint_findings(acc.findings, o.format)
	if acc.had_error {
		return 1
	}
	if max := o.max_warnings {
		if acc.findings.len > max {
			return 1
		}
		return 0
	}
	return if acc.findings.len > 0 { 1 } else { 0 }
}
