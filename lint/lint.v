module lint

import cssdata
import vcss

// LintSeverity is the severity of one lint finding. Lint v1 only emits
// warnings; the enum keeps the JSON shape stable for future error rules.
pub enum LintSeverity {
	warning
	error
}

// str returns the wire spelling used by text and JSON output.
pub fn (s LintSeverity) str() string {
	return match s {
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
	rules []string
}

pub const default_lint_rules = ['unknown-property', 'duplicate-property', 'empty-rule']

pub const all_lint_rules = ['unknown-property', 'duplicate-property', 'empty-rule']

// is_known_rule reports whether name is a rule implemented by lint v1.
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
			else {}
		}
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
