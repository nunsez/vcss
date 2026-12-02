module lint

import cssdata
import json2
import os
import vcss

// LintSeverity is the severity of one lint finding. Lint v2 only emits
// warnings; the enum keeps the JSON shape stable for future error rules.
pub enum LintSeverity {
	off
	hint
	warning
	error
}

// str returns the wire spelling used by text and JSON output.
pub fn (s LintSeverity) str() string {
	return match s {
		.off { 'off' }
		.hint { 'hint' }
		.warning { 'warning' }
		.error { 'error' }
	}
}

// LintDiagnostic is one finding from the opt-in lint pass. It is intentionally
// independent from CompileError: lint never changes compiler diagnostics.
pub struct LintDiagnostic {
pub:
	rule     string
	severity LintSeverity
	path     string
	span     vcss.Span
	message  string
}

// LintOptions selects rules. An empty list means the default rules.
@[params]
pub struct LintOptions {
pub:
	rules                   []string
	severity                map[string]LintSeverity
	known_custom_properties []string
	used_custom_properties  []string
}

pub const default_lint_rules = ['unknown-property', 'duplicate-property', 'empty-rule']

pub const all_lint_rules = ['unknown-property', 'duplicate-property', 'empty-rule', 'important',
	'unused-variable', 'unknown-at-rule', 'undefined-custom-property', 'unused-custom-property']

// is_known_rule reports whether name is a rule implemented by lint.
pub fn is_known_rule(name string) bool {
	return name in all_lint_rules
}

fn selected_rules(opts LintOptions) []string {
	if opts.rules.len == 0 {
		return default_lint_rules.clone()
	}
	mut out := []string{}
	for rule in opts.rules {
		names := if rule == 'all' { all_lint_rules } else { [rule] }
		for name in names {
			if name in all_lint_rules && name !in out {
				out << name
			}
		}
	}
	return out
}

// lint_source parses and lints a source string. Syntax errors are not lint
// findings; callers that need them should use vcss.parse_source/check_source.
pub fn lint_source(src string, filename string, opts LintOptions) []LintDiagnostic {
	parsed := vcss.parse_source(src, filename)
	if parsed.errors.len > 0 {
		return []
	}
	return lint_parsed(parsed, opts)
}

// lint_parsed lints an already parsed source. The caller is responsible for
// handling parse errors first.
pub fn lint_parsed(parsed vcss.ParsedSource, opts LintOptions) []LintDiagnostic {
	rules := selected_rules(opts)
	mut out := []LintDiagnostic{}
	for rule in rules {
		match rule {
			'unknown-property' { out << unknown_property_diagnostics(parsed) }
			'duplicate-property' { out << duplicate_property_diagnostics(parsed) }
			'empty-rule' { out << empty_rule_diagnostics(parsed) }
			'important' { out << important_diagnostics(parsed) }
			'unused-variable' { out << unused_variable_diagnostics(parsed) }
			'unknown-at-rule' { out << unknown_at_rule_diagnostics(parsed) }
			'undefined-custom-property' {
				out << undefined_custom_property_diagnostics(parsed, opts.known_custom_properties)
			}
			'unused-custom-property' {
				out << unused_custom_property_diagnostics(parsed, opts.used_custom_properties)
			}
			else {}
		}
	}
	out = apply_lint_suppressions(parsed, out)
	if opts.severity.len > 0 {
		mut adjusted := []LintDiagnostic{cap: out.len}
		for d in out {
			severity := opts.severity[d.rule] or { d.severity }
			if severity == .off {
				continue
			}
			adjusted << LintDiagnostic{
				rule:     d.rule
				severity: severity
				path:     d.path
				span:     d.span
				message:  d.message
			}
		}
		out = adjusted.clone()
	}
	out.sort_with_compare(fn (a &LintDiagnostic, b &LintDiagnostic) int {
		if a.span.line != b.span.line {
			return a.span.line - b.span.line
		}
		if a.span.col != b.span.col {
			return a.span.col - b.span.col
		}
		return a.rule.compare(b.rule)
	})
	return out
}

fn lint_suppression_rules(line string, directive string) ?[]string {
	idx := line.index('//') or { return none }
	comment := line[idx + 2..].trim_space()
	if !comment.starts_with(directive) {
		return none
	}
	rest := comment[directive.len..].trim_space()
	mut rules := []string{}
	for part in rest.split(',') {
		name := part.trim_space()
		if name != '' {
			rules << name
		}
	}
	return rules
}

fn apply_lint_suppressions(parsed vcss.ParsedSource, diags []LintDiagnostic) []LintDiagnostic {
	if parsed.lines.len == 0 || diags.len == 0 {
		return diags
	}
	mut out := []LintDiagnostic{cap: diags.len}
	for d in diags {
		line_index := d.span.line - 1
		if line_index < 0 || line_index >= parsed.lines.len {
			out << d
			continue
		}
		mut suppressed := false
		if line_index > 0 {
			if rules := lint_suppression_rules(parsed.lines[line_index - 1],
				'vcss-lint-disable-next-line') {
				if rules.len == 0 || d.rule in rules {
					suppressed = true
				}
			}
		}
		if !suppressed {
			if rules := lint_suppression_rules(parsed.lines[line_index],
				'vcss-lint-disable-line') {
				if rules.len == 0 || d.rule in rules {
					suppressed = true
				}
			}
		}
		if !suppressed {
			out << d
		}
	}
	return out
}

fn is_vendor_prefixed_property(name string) bool {
	return name.starts_with('-webkit-') || name.starts_with('-moz-') || name.starts_with('-ms-')
		|| name.starts_with('-o-')
}

fn is_static_property(name string) bool {
	if name == '' || name.starts_with('--') || is_vendor_prefixed_property(name) {
		return false
	}
	if name.contains('$') || name.contains('#') || name.contains('{') || name.contains('}') {
		return false
	}
	for r in name.runes() {
		if r == ` ` || r == `\t` || r == `\n` || r == `\r` {
			return false
		}
	}
	return true
}

fn unknown_property_diagnostics(parsed vcss.ParsedSource) []LintDiagnostic {
	mut out := []LintDiagnostic{}
	for decl in parsed.index.css_decls {
		property := decl.property.trim_space().to_lower()
		if !is_static_property(property) {
			continue
		}
		if cssdata.property(property) != none {
			continue
		}
		out << LintDiagnostic{
			rule:     'unknown-property'
			severity: .warning
			path:     parsed.filename
			span:     decl.span
			message:  "Unknown CSS property '${property}'"
		}
	}
	return out
}

fn scope_key(scope vcss.SourceScope) string {
	return '${scope.start.line}:${scope.start.col}:${scope.end.line}:${scope.end.col}'
}

fn duplicate_property_diagnostics(parsed vcss.ParsedSource) []LintDiagnostic {
	mut out := []LintDiagnostic{}
	mut seen := map[string]map[string]bool{}
	for decl in parsed.index.css_decls {
		property := decl.property.trim_space().to_lower()
		if property == '' || property.starts_with('--') {
			continue
		}
		key := scope_key(decl.scope)
		if !(key in seen) {
			seen[key] = map[string]bool{}
		}
		if seen[key][property] {
			out << LintDiagnostic{
				rule:     'duplicate-property'
				severity: .warning
				path:     parsed.filename
				span:     decl.span
				message:  "Duplicate CSS property '${property}' in this scope"
			}
		} else {
			seen[key][property] = true
		}
	}
	return out
}

fn body_is_empty(src string, start int, end int) bool {
	mut i := start
	if i < end && src[i] == `{` {
		i++
	}
	mut stop := end
	if stop > i && src[stop - 1] == `}` {
		stop--
	}
	for i < stop {
		c := src[i]
		if c == ` ` || c == `\t` || c == `\n` || c == `\r` {
			i++
			continue
		}
		if c == `/` && i + 1 < stop && src[i + 1] == `*` {
			i += 2
			for i + 1 < stop && !(src[i] == `*` && src[i + 1] == `/`) {
				i++
			}
			i += 2
			continue
		}
		if c == `/` && i + 1 < stop && src[i + 1] == `/` {
			for i < stop && src[i] != `\n` {
				i++
			}
			continue
		}
		return false
	}
	return true
}

fn span_at_offset(src string, offset int) vcss.Span {
	line := 1 + src[..offset].count('\n')
	line_start := (src[..offset].last_index('\n') or { -1 }) + 1
	col := src[line_start..offset].runes().len + 1
	return vcss.Span{
		offset: offset
		line:   line
		col:    col
	}
}

fn empty_rule_diagnostics(parsed vcss.ParsedSource) []LintDiagnostic {
	mut out := []LintDiagnostic{}
	for st in parsed.index.statements {
		if st.kind != .rule || st.body_start <= 0 || st.body_end <= st.body_start {
			continue
		}
		if st.body_end > parsed.norm.len {
			continue
		}
		if !body_is_empty(parsed.norm, st.body_start, st.body_end) {
			continue
		}
		out << LintDiagnostic{
			rule:     'empty-rule'
			severity: .warning
			path:     parsed.filename
			span:     span_at_offset(parsed.norm, st.header_start)
			message:  'Empty CSS rule'
		}
	}
	return out
}

fn important_diagnostics(parsed vcss.ParsedSource) []LintDiagnostic {
	mut out := []LintDiagnostic{}
	for decl in parsed.index.css_decls {
		if !decl.value_text.to_lower().contains('!important') {
			continue
		}
		out << LintDiagnostic{
			rule:     'important'
			severity: .warning
			path:     parsed.filename
			span:     decl.value_span
			message:  "Avoid !important on '${decl.property.trim_space()}'"
		}
	}
	return out
}

fn is_vendor_prefixed_at_rule(name string) bool {
	return name.starts_with('-webkit-') || name.starts_with('-moz-') || name.starts_with('-ms-')
		|| name.starts_with('-o-')
}

fn unknown_at_rule_diagnostics(parsed vcss.ParsedSource) []LintDiagnostic {
	mut out := []LintDiagnostic{}
	for st in parsed.index.statements {
		if st.kind != .at_rule {
			continue
		}
		name := st.name.trim_space().to_lower()
		if name == '' || name.contains('$') || name.contains('#') || name.contains('{')
			|| is_vendor_prefixed_at_rule(name) {
			continue
		}
		if cssdata.at_rule(name) != none {
			continue
		}
		out << LintDiagnostic{
			rule:     'unknown-at-rule'
			severity: .warning
			path:     parsed.filename
			span:     span_at_offset(parsed.norm, st.header_start)
			message:  "Unknown CSS at-rule '@${name}'"
		}
	}
	return out
}

fn scope_contains(outer vcss.SourceScope, inner vcss.SourceScope) bool {
	if inner.start.line < outer.start.line || inner.end.line > outer.end.line {
		return false
	}
	if inner.start.line == outer.start.line && inner.start.col < outer.start.col {
		return false
	}
	if inner.end.line == outer.end.line && inner.end.col > outer.end.col {
		return false
	}
	return true
}

fn unused_variable_diagnostics(parsed vcss.ParsedSource) []LintDiagnostic {
	mut out := []LintDiagnostic{}
	for decl in parsed.index.declarations {
		if decl.kind != .variable && decl.kind != .loop_variable {
			continue
		}
		if decl.name == '' || decl.name.starts_with('_') {
			continue
		}
		if decl.kind == .variable && decl.scope.depth == 0 {
			continue
		}
		mut used := false
		for reference in parsed.index.references {
			if reference.name != decl.name {
				continue
			}
			if reference.kind != .variable && reference.kind != .parameter {
				continue
			}
			if scope_contains(decl.scope, reference.scope) {
				used = true
				break
			}
		}
		if used {
			continue
		}
		out << LintDiagnostic{
			rule:     'unused-variable'
			severity: .warning
			path:     parsed.filename
			span:     decl.span
			message:  "Unused variable '\$${decl.name}'"
		}
	}
	return out
}

fn undefined_custom_property_diagnostics(parsed vcss.ParsedSource, known []string) []LintDiagnostic {
	mut declared := map[string]bool{}
	for decl in parsed.index.css_decls {
		property := decl.property.trim_space()
		if property.starts_with('--') {
			declared[property] = true
		}
	}
	for registration in parsed.index.css_custom_registrations {
		declared[registration.name] = true
	}
	for name in known {
		declared[name] = true
	}
	mut out := []LintDiagnostic{}
	for reference in parsed.index.css_custom_refs {
		if declared[reference.name] {
			continue
		}
		out << LintDiagnostic{
			rule:     'undefined-custom-property'
			severity: .warning
			path:     parsed.filename
			span:     reference.name_span
			message:  "Undefined CSS custom property '${reference.name}'"
		}
	}
	return out
}

fn unused_custom_property_diagnostics(parsed vcss.ParsedSource, known_used []string) []LintDiagnostic {
	mut out := []LintDiagnostic{}
	for decl in parsed.index.css_decls {
		property := decl.property.trim_space()
		if !property.starts_with('--') || decl.scope.depth == 0 {
			continue
		}
		if property in known_used {
			continue
		}
		mut used := false
		for reference in parsed.index.css_custom_refs {
			if reference.name == property && scope_contains(decl.scope, reference.scope) {
				used = true
				break
			}
		}
		if used {
			continue
		}
		out << LintDiagnostic{
			rule:     'unused-custom-property'
			severity: .warning
			path:     parsed.filename
			span:     decl.span
			message:  "Unused CSS custom property '${property}' in this scope"
		}
	}
	return out
}

// LintConfig is the JSON shape accepted by `--config` and discovered as
// `vcss-lint.json` in the current directory. Rule names are validated by the
// caller so the file format stays a thin data container.
pub struct LintConfig {
pub:
	rules    []string
	ignore   []string
	severity map[string]string
}

// parse_severity decodes one config severity spelling.
pub fn parse_severity(value string) ?LintSeverity {
	return match value {
		'off' { .off }
		'hint' { .hint }
		'warning' { .warning }
		'error' { .error }
		else { none }
	}
}

// parse_config decodes a lint config document.
pub fn parse_config(src string) !LintConfig {
	return json2.decode[LintConfig](src)
}

// load_config reads and decodes a lint config file.
pub fn load_config(path string) !LintConfig {
	src := os.read_file(path) or { return error('cannot read lint config ${path}: ${err.msg()}') }
	return parse_config(src) or {
		return error('invalid lint config ${path}: ${err.msg()}')
	}
}
