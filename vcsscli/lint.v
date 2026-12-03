module vcsscli

import json2
import lint
import os
import vcss

const lint_help_text = 'usage: vcss lint [options] [paths...]\n\narguments:\n  <paths...>             .vcss/.css files, directories, or - for stdin\n\noptions:\n  --rules <list>         comma-separated rules (default: unknown-property,\n                         duplicate-property,empty-rule); all selects every rule\n  --ignore <list>        comma-separated rules to suppress\n  --config <path>        explicit .vcss.json5 (discovers one from parent dirs)\n  --baseline <path>      suppress findings recorded in a baseline file\n  --write-baseline <path> write current findings as a baseline and exit 0\n  --format <format>      text (default) or json
  --json                 shorthand for --format json\n  --max-warnings <n>     exit 1 only when findings exceed <n>\n  --filename <path>      virtual filename for stdin diagnostics\n  -h, --help             show this help\n  --                     end of options; everything after is <path>\n\nrules: unknown-property, duplicate-property, empty-rule, important,\n       unused-variable, unknown-at-rule, undefined-custom-property,\n       unused-custom-property\n\nlint is opt-in: vcss build, --check and --warnings-as-errors never run it.\n'

struct LintCliOptions {
mut:
	inputs         []string
	rules          []string
	ignore         []string
	config         string
	baseline       string
	write_baseline string
	format         string = 'text'
	max_warnings   ?int
	filename       string
	help           bool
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

struct LintResolvedConfig {
mut:
	config        lint.LintConfig
	config_dir    string
	cli_rules     []string
	cli_ignore    []string
	baseline_path string
	baseline      lint.LintBaseline
	max_warnings  ?int
	inputs        []string
}

struct LintCache {
mut:
	parsed map[string]vcss.ParsedSource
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
			if a == '--baseline' {
				if i + 1 >= args.len {
					return lint_usage_error('option ${a} requires a value')
				}
				o.baseline = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--baseline=') {
				o.baseline = a['--baseline='.len..]
				i++
				continue
			}
			if a == '--write-baseline' {
				if i + 1 >= args.len {
					return lint_usage_error('option ${a} requires a value')
				}
				o.write_baseline = args[i + 1]
				i += 2
				continue
			}
			if a.starts_with('--write-baseline=') {
				o.write_baseline = a['--write-baseline='.len..]
				i++
				continue
			}
			if a == '--json' {
				o.format = 'json'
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
		o.inputs << a
		i++
	}
	if o.help {
		return o
	}
	if o.filename != '' && (o.inputs.len != 1 || o.inputs[0] != '-') {
		return lint_usage_error('--filename is only valid with a single stdin input (-)')
	}
	for input in o.inputs {
		if input != '-' && !input.to_lower().ends_with('.vcss')
			&& !input.to_lower().ends_with('.css') && !os.is_dir(input) {
			return lint_usage_error('input must be a .vcss/.css file, a directory, or - for stdin')
		}
	}
	return o
}

fn lint_start_dir(o LintCliOptions) string {
	if o.inputs.len == 0 || o.inputs[0] == '-' {
		return os.getwd()
	}
	input := o.inputs[0]
	if os.is_dir(input) {
		return os.abs_path(input)
	}
	dir := os.dir(input)
	return if dir == '' { os.getwd() } else { os.abs_path(dir) }
}

struct LoadedLintProject {
mut:
	found bool
	cfg   vcss.ProjectConfig
}

fn load_lint_project(o LintCliOptions) !LoadedLintProject {
	mut path := o.config
	if path == '' {
		path = vcss.find_project_config(lint_start_dir(o)) or {
			return LoadedLintProject{}
		}
	}
	cfg := vcss.load_project_config(path) or {
		return lint_usage_error(err.msg())
	}
	return LoadedLintProject{
		found: true
		cfg:   cfg
	}
}

fn lint_config_from_project(project vcss.ProjectLint) lint.LintConfig {
	mut overrides := []lint.LintOverride{cap: project.overrides.len}
	for override in project.overrides {
		overrides << lint.LintOverride{
			files:    override.files
			rules:    override.rules
			ignore:   override.ignore
			severity: override.severity.clone()
		}
	}
	return lint.LintConfig{
		rules:     project.rules
		ignore:    project.ignore
		severity:  project.severity.clone()
		overrides: overrides
	}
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
	for override in cfg.overrides {
		if override.files.len == 0 {
			return lint_usage_error('lint override in ${path} needs a non-empty "files" list')
		}
		for rule in override.rules {
			if rule != 'all' && !lint.is_known_rule(rule) {
				return lint_usage_error('unknown lint rule "${rule}" in ${path}')
			}
		}
		for rule in override.ignore {
			if rule != 'all' && !lint.is_known_rule(rule) {
				return lint_usage_error('unknown lint rule "${rule}" in ${path}')
			}
		}
		for rule, value in override.severity {
			if rule != 'all' && !lint.is_known_rule(rule) {
				return lint_usage_error('unknown lint rule "${rule}" in ${path}')
			}
			if lint.parse_severity(value) == none {
				return lint_usage_error('unknown severity "${value}" for "${rule}" in ${path}')
			}
		}
	}
}

fn resolve_lint_config(o LintCliOptions) !LintResolvedConfig {
	loaded := load_lint_project(o)!
	mut resolved := LintResolvedConfig{
		config_dir:   os.getwd()
		cli_rules:    o.rules.clone()
		cli_ignore:   o.ignore.clone()
		max_warnings: o.max_warnings
	}
	mut project := vcss.ProjectConfig{}
	if loaded.found {
		project = loaded.cfg
		resolved.config = lint_config_from_project(project.lint)
		resolved.config_dir = project.config_dir()
		if resolved.max_warnings == none && project.lint.max_warnings >= 0 {
			resolved.max_warnings = project.lint.max_warnings
		}
		if o.inputs.len == 0 {
			for input in project.input {
				resolved.inputs << project.resolve_project_path(input)
			}
		}
	}
	if o.inputs.len > 0 {
		resolved.inputs = o.inputs.clone()
	}
	if resolved.inputs.len == 0 {
		return lint_usage_error('lint requires <path> or a non-empty input in .vcss.json5')
	}
	config_path := if loaded.found { project.path } else { '' }
	if config_path != '' {
		validate_lint_config(resolved.config, config_path)!
	}
	if o.baseline != '' {
		if !os.exists(o.baseline) {
			return lint_usage_error('cannot read lint baseline ${o.baseline}')
		}
		resolved.baseline_path = o.baseline
	} else if loaded.found && project.lint.baseline != '' {
		resolved.baseline_path = project.resolve_project_path(project.lint.baseline)
	} else if baseline_path := lint.find_baseline_file(resolved.config_dir) {
		resolved.baseline_path = baseline_path
	}
	if resolved.baseline_path != '' {
		resolved.baseline = lint.load_baseline(resolved.baseline_path) or {
			return lint_usage_error(err.msg())
		}
	}
	return resolved
}

fn severity_map(values map[string]string) map[string]lint.LintSeverity {
	mut out := map[string]lint.LintSeverity{}
	for rule, value in values {
		if level := lint.parse_severity(value) {
			out[rule] = level
		}
	}
	return out
}

fn lint_options_for_path(resolved LintResolvedConfig, path string, known []string, used []string) lint.LintOptions {
	relative := os.path_rel(resolved.config_dir, os.abs_path(path)) or { path }
	effective := lint.config_for_path(resolved.config, relative)
	rules := if resolved.cli_rules.len > 0 { resolved.cli_rules } else { effective.rules }
	mut ignore := resolved.cli_ignore.clone()
	for rule in effective.ignore {
		if rule !in ignore {
			ignore << rule
		}
	}
	return lint.LintOptions{
		rules:                   rules
		ignore:                  ignore
		severity:                severity_map(effective.severity)
		known_custom_properties: known
		used_custom_properties:  used
	}
}

const lint_max_files = 20000

fn collect_lint_files(dir string) ![]string {
	result := vcss.collect_files(
		roots:      [dir]
		extensions: ['.vcss', '.css']
		max_files:  lint_max_files
	)
	if result.truncated {
		return error('directory has more than ${lint_max_files} source files; lint a narrower path')
	}
	return result.paths
}

fn collect_custom_property_files(dir string) ![]string {
	result := vcss.collect_files(
		roots:      [dir]
		extensions: ['.vcss', '.css']
		max_files:  lint_max_files
	)
	if result.truncated {
		return error('directory has more than ${lint_max_files} source files; lint a narrower path')
	}
	return result.paths
}

// collect_direct_custom_properties gathers custom properties from the @use
// graph of a single lint target. Raw .css modules are also lint targets, and
// their declarations must be visible to the including .vcss file.
fn collect_direct_custom_properties(path string, source string, mut declarations map[string]bool, mut references map[string]bool) {
	current := os.norm_path(os.abs_path(path))
	for dep in vcss.collect_dependencies(source, path, vcss.CompileOptions{}) {
		if os.norm_path(os.abs_path(dep)) == current {
			continue
		}
		text := read_source_file(dep) or { continue }
		parsed := vcss.parse_source(text, dep)
		if parsed.errors.len > 0 {
			continue
		}
		add_workspace_custom_properties(parsed, mut declarations, mut references)
	}
}

fn (mut cache LintCache) load(path string) !vcss.ParsedSource {
	if parsed := cache.parsed[path] {
		return parsed
	}
	source := read_source_file(path) or { return error(err.msg()) }
	parsed := vcss.parse_source(source, path)
	cache.parsed[path] = parsed
	return parsed
}

fn add_workspace_custom_properties(parsed vcss.ParsedSource, mut declarations map[string]bool, mut references map[string]bool) {
	for decl in parsed.index.css_decls {
		property := decl.property.trim_space()
		if property.starts_with('--') && property != '--' {
			declarations[property] = true
		}
	}
	for registration in parsed.index.css_custom_registrations {
		declarations[registration.name] = true
	}
	for reference in parsed.index.css_custom_refs {
		references[reference.name] = true
	}
}

fn lint_parsed_into(mut acc LintAccumulator, parsed vcss.ParsedSource, opts lint.LintOptions) {
	tune_gc(parsed.norm.len)
	for d in lint.lint_parsed(parsed, opts) {
		acc.findings << d
	}
}

fn lint_path_into(mut acc LintAccumulator, path string, opts lint.LintOptions) {
	source := read_source_file(path) or {
		eprintln('vcss: ${err.msg()}')
		acc.had_error = true
		return
	}
	tune_gc(source.len)
	parsed := vcss.parse_source(source, path)
	if parsed.errors.len > 0 {
		for e in parsed.errors {
			eprintln(e.msg())
		}
		acc.had_error = true
		return
	}
	lint_parsed_into(mut acc, parsed, opts)
}

fn print_lint_findings(findings []lint.LintDiagnostic, format string) {
	if format == 'json' {
		model := lint.diagnostics_from_lint(findings)
		mut items := []LintJsonDiagnostic{cap: model.len}
		for d in model {
			items << LintJsonDiagnostic{
				rule:     d.code
				severity: d.severity.str()
				path:     d.path
				line:     d.range.start.line
				column:   d.range.start.column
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

fn write_lint_baseline(path string, findings []lint.LintDiagnostic, config_dir string) ! {
	mut entries := []lint.LintBaselineEntry{cap: findings.len}
	for d in findings {
		diag_path := if os.is_abs_path(d.path) {
			os.path_rel(config_dir, d.path) or { d.path }
		} else {
			d.path
		}
		entries << lint.LintBaselineEntry{
			rule:    d.rule
			path:    diag_path
			message: d.message
		}
	}
	baseline := lint.LintBaseline{
		version:  1
		findings: entries
	}
	os.write_file(path, json2.encode(baseline, escape_unicode: true, time_as_unix: true) + '\n') or {
		return error('cannot write lint baseline ${path}: ${err.msg()}')
	}
}

fn lint_target_into(mut acc LintAccumulator, resolved LintResolvedConfig, target string) ! {
	if target == '-' {
		source := read_stdin() or { return error(err.msg()) }
		filename := if resolved.inputs.len == 1 { '<stdin>' } else { '<stdin>' }
		parsed := vcss.parse_source(source, filename)
		if parsed.errors.len > 0 {
			for e in parsed.errors {
				eprintln(e.msg())
			}
			acc.had_error = true
		} else {
			opts := lint_options_for_path(resolved, filename, []string{}, []string{})
			lint_parsed_into(mut acc, parsed, opts)
		}
		return
	}
	if os.is_dir(target) {
		files := collect_lint_files(target)!
		custom_files := collect_custom_property_files(target)!
		mut lint_set := map[string]bool{}
		for file in files {
			lint_set[file] = true
		}
		mut cache := LintCache{}
		mut declarations := map[string]bool{}
		mut references := map[string]bool{}
		mut parsed_files := []string{}
		for file in custom_files {
			parsed := cache.load(file) or {
				eprintln('vcss: ${err.msg()}')
				if file in lint_set {
					acc.had_error = true
				}
				continue
			}
			if parsed.errors.len > 0 {
				// Raw CSS is a supported @use target, but lint itself only owns
				// .vcss files. A parser error in .css must not fail the run.
				if file in lint_set {
					for e in parsed.errors {
						eprintln(e.msg())
					}
					acc.had_error = true
				}
				continue
			}
			add_workspace_custom_properties(parsed, mut declarations, mut references)
			if file in lint_set {
				parsed_files << file
			}
		}
		known := declarations.keys()
		used := references.keys()
		for file in parsed_files {
			parsed := cache.parsed[file] or { continue }
			opts := lint_options_for_path(resolved, file, known, used)
			lint_parsed_into(mut acc, parsed, opts)
		}
		return
	}
	source := read_source_file(target) or { return error(err.msg()) }
	mut declarations := map[string]bool{}
	mut references := map[string]bool{}
	collect_direct_custom_properties(target, source, mut declarations, mut references)
	opts := lint_options_for_path(resolved, target, declarations.keys(), references.keys())
	lint_path_into(mut acc, target, opts)
}

fn run_lint(args []string) !int {
	o := parse_lint_args(args)!
	if o.help {
		print(lint_help_text)
		return 0
	}
	resolved := resolve_lint_config(o)!
	mut acc := LintAccumulator{}
	for target in resolved.inputs {
		lint_target_into(mut acc, resolved, target)!
	}
	if o.write_baseline != '' {
		if acc.had_error {
			print_lint_findings(acc.findings, o.format)
			return 1
		}
		write_lint_baseline(o.write_baseline, acc.findings, resolved.config_dir)!
		println('wrote lint baseline ${o.write_baseline}')
		return 0
	}
	if resolved.baseline_path != '' && resolved.baseline.findings.len > 0 {
		base_dir := os.dir(resolved.baseline_path)
		acc.findings = lint.apply_baseline(acc.findings, resolved.baseline,
			base_dir: if base_dir == '' { resolved.config_dir } else { base_dir }
		)
	}
	print_lint_findings(acc.findings, o.format)
	if acc.had_error {
		return 1
	}
	if max := resolved.max_warnings {
		if acc.findings.len > max {
			return 1
		}
		return 0
	}
	return if acc.findings.len > 0 { 1 } else { 0 }
}
