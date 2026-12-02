module vcsscli

import json2
import lint
import vcss

const lint_help_text = 'usage: vcss lint [options] <path>\n\narguments:\n  <path>               path to a .vcss file, or - for stdin\n\noptions:\n  --rules <list>       comma-separated rules (default: unknown-property,\n                       duplicate-property,empty-rule); all selects every rule\n  --ignore <list>      comma-separated rules to suppress\n  --format <format>    text (default) or json\n  --max-warnings <n>   exit 1 only when findings exceed <n>\n  --filename <path>    virtual filename for stdin diagnostics\n  -h, --help           show this help\n  --                   end of options; everything after is <path>\n\nlint is opt-in: vcss build, --check and --warnings-as-errors never run it.\n'

struct LintCliOptions {
mut:
	input        string
	has_input    bool
	rules        []string
	ignore       []string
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
	if o.input != '-' && o.input != '' && !o.input.ends_with('.vcss') {
		return lint_usage_error('input must be a .vcss file (or - for stdin)')
	}
	return o
}

fn run_lint(args []string) !int {
	o := parse_lint_args(args)!
	if o.help {
		print(lint_help_text)
		return 0
	}
	source := if o.input == '-' {
		read_stdin() or { return error(err.msg()) }
	} else {
		read_source_file(o.input) or { return error(err.msg()) }
	}
	filename := if o.input == '-' && o.filename != '' {
		o.filename
	} else if o.input == '-' {
		'<stdin>'
	} else {
		o.input
	}
	tune_gc(source.len)
	parsed := vcss.parse_source(source, filename)
	if parsed.errors.len > 0 {
		for e in parsed.errors {
			eprintln(e.msg())
		}
		return 1
	}
	diagnostics := lint.lint_parsed(parsed, rules: o.rules)
	mut findings := []lint.LintDiagnostic{cap: diagnostics.len}
	for d in diagnostics {
		if d.rule in o.ignore {
			continue
		}
		findings << d
	}
	if o.format == 'json' {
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
	} else {
		for d in findings {
			println('${d.path}:${d.span.line}:${d.span.col}: ${d.severity.str()}: ${d.message} [${d.rule}]')
		}
	}
	if max := o.max_warnings {
		if findings.len > max {
			return 1
		}
		return 0
	}
	return if findings.len > 0 { 1 } else { 0 }
}
