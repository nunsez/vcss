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
	ignore                  []string
	severity                map[string]LintSeverity
	known_custom_properties []string
	used_custom_properties  []string
}

pub const default_lint_rules = ['unknown-property', 'duplicate-property', 'empty-rule']

pub const all_lint_rules = ['unknown-property', 'duplicate-property', 'empty-rule', 'important',
	'unused-variable', 'unknown-at-rule', 'undefined-custom-property', 'unused-custom-property']

const max_baseline_findings = 100_000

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
	if opts.ignore.len > 0 {
		mut kept := []LintDiagnostic{cap: out.len}
		for d in out {
			if d.rule !in opts.ignore {
				kept << d
			}
		}
		out = kept.clone()
	}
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
	idx := line.last_index('//') or { return none }
	if vcss.source_region_at(line, idx) != .code
		|| vcss.source_region_at(line, idx + 1) != .comment {
		return none
	}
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

// unknown_property_name returns the normalized static property name when it
// is absent from the MDN data, or none when it is known or dynamic.
pub fn unknown_property_name(decl vcss.SourceCssDeclaration) ?string {
	if decl.descriptor_context {
		return none
	}
	property := decl.property.trim_space().to_lower()
	if !vcss.css_property_is_static_name(property) {
		return none
	}
	if cssdata.property(property) != none {
		return none
	}
	return property
}

fn unknown_property_diagnostics(parsed vcss.ParsedSource) []LintDiagnostic {
	mut out := []LintDiagnostic{}
	for decl in parsed.index.css_decls {
		property := unknown_property_name(decl) or { continue }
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
			span:     vcss.span_at_offset(parsed.index.line_offsets, parsed.lines, st.header_start)
			message:  'Empty CSS rule'
		}
	}
	return out
}

fn is_css_space(c u8) bool {
	return c == ` ` || c == `\t` || c == `\n` || c == `\r` || c == 0x0c
}

fn skip_css_ws_comments(text string, start int) int {
	mut i := start
	for i < text.len {
		if is_css_space(text[i]) {
			i++
			continue
		}
		if i + 1 < text.len && text[i] == `/` && text[i + 1] == `*` {
			i += 2
			for i + 1 < text.len && !(text[i] == `*` && text[i + 1] == `/`) {
				i++
			}
			i = if i + 1 < text.len { i + 2 } else { text.len }
			continue
		}
		break
	}
	return i
}

fn contains_code_important(text string) bool {
	mask := vcss.build_code_mask(text)
	mut pos := 0
	for pos < text.len {
		if text[pos] != `!` || pos >= mask.len || !mask[pos] {
			pos++
			continue
		}
		i := skip_css_ws_comments(text, pos + 1)
		if i + 9 <= text.len && text[i..i + 9].to_lower() == 'important' {
			mut code := true
			for j in i .. i + 9 {
				if j >= mask.len || !mask[j] {
					code = false
					break
				}
			}
			if code && (i + 9 == text.len || !vcss.is_css_ident_char(text[i + 9])) {
				return true
			}
		}
		pos++
	}
	return false
}

fn important_diagnostics(parsed vcss.ParsedSource) []LintDiagnostic {
	mut out := []LintDiagnostic{}
	for decl in parsed.index.css_decls {
		if decl.value_text == '' || decl.value_span.offset <= 0 {
			continue
		}
		start := decl.value_span.offset
		end := decl.value_end.offset
		if end <= start || end > parsed.norm.len {
			continue
		}
		if !contains_code_important(parsed.norm[start..end]) {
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
		if name == '' || vcss.is_vcss_at_rule(name) || name.contains('$')
			|| name.contains('#') || name.contains('{') || is_vendor_prefixed_at_rule(name) {
			continue
		}
		if cssdata.at_rule(name) != none {
			continue
		}
		out << LintDiagnostic{
			rule:     'unknown-at-rule'
			severity: .warning
			path:     parsed.filename
			span:     vcss.span_at_offset(parsed.index.line_offsets, parsed.lines, st.header_start)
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
	mut references_by_name := map[string][]vcss.SourceReference{}
	for reference in parsed.index.references {
		if reference.kind != .variable && reference.kind != .parameter {
			continue
		}
		references_by_name[reference.name] << reference
	}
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
		if references := references_by_name[decl.name] {
			for reference in references {
				if scope_contains(decl.scope, reference.scope) {
					used = true
					break
				}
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
	// CSS custom properties inherit across DOM scopes, so a reference in a
	// sibling rule can still consume a declaration in :root. Build one name set
	// instead of scanning every reference for every declaration; false
	// negatives are safer than false unused warnings.
	mut used := map[string]bool{}
	for name in known_used {
		used[name] = true
	}
	for reference in parsed.index.css_custom_refs {
		used[reference.name] = true
	}
	mut out := []LintDiagnostic{}
	for decl in parsed.index.css_decls {
		property := decl.property.trim_space()
		if !property.starts_with('--') || decl.scope.depth == 0 {
			continue
		}
		if property in used {
			continue
		}
		out << LintDiagnostic{
			rule:     'unused-custom-property'
			severity: .warning
			path:     parsed.filename
			span:     decl.span
			message:  "Unused CSS custom property '${property}'"
		}
	}
	return out
}

// LintConfig is the in-memory lint configuration. The CLI and LSP build it
// from the `lint` section of `.vcss.json5`; rule names are validated by the
// caller so the file format stays a thin data container.
// LintOverride applies rules, ignores and severities to matching files.
pub struct LintOverride {
pub:
	files    []string
	rules    []string
	ignore   []string
	severity map[string]string
}

pub struct LintConfig {
pub mut:
	rules     []string
	ignore    []string
	severity  map[string]string
	overrides []LintOverride
}

// config_from_project converts the project lint block into a LintConfig.
pub fn config_from_project(project vcss.ProjectLint) LintConfig {
	mut overrides := []LintOverride{cap: project.overrides.len}
	for override in project.overrides {
		overrides << LintOverride{
			files:    override.files
			rules:    override.rules
			ignore:   override.ignore
			severity: override.severity.clone()
		}
	}
	return LintConfig{
		rules:     project.rules
		ignore:    project.ignore
		severity:  project.severity.clone()
		overrides: overrides
	}
}

// LintBaselineEntry is one finding recorded in a baseline file.
pub struct LintBaselineEntry {
pub:
	rule    string
	path    string
	message string
}

// LintBaseline is the JSON shape of `vcss-lint-baseline.json`.
pub struct LintBaseline {
pub:
	version  int
	findings []LintBaselineEntry
}

// BaselineOptions controls path normalization when applying a baseline.
// `base_dir` is the absolute directory that contains the baseline file;
// relative entry paths are resolved against it.
@[params]
pub struct BaselineOptions {
pub:
	base_dir string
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

// validate_config rejects unknown rule names and malformed overrides. The CLI
// and the LSP share it so both reject the same documents.
pub fn validate_config(cfg LintConfig) ! {
	for rule in cfg.rules {
		if rule != 'all' && !is_known_rule(rule) {
			return error('unknown lint rule "${rule}"')
		}
	}
	for rule in cfg.ignore {
		if !is_known_rule(rule) {
			return error('unknown lint rule "${rule}"')
		}
	}
	for rule, value in cfg.severity {
		if !is_known_rule(rule) {
			return error('unknown lint rule "${rule}"')
		}
		if parse_severity(value) == none {
			return error('unknown severity "${value}" for "${rule}"')
		}
	}
	for override in cfg.overrides {
		if override.files.len == 0 {
			return error('lint override needs a non-empty "files" list')
		}
		for rule in override.rules {
			if rule != 'all' && !is_known_rule(rule) {
				return error('unknown lint rule "${rule}"')
			}
		}
		for rule in override.ignore {
			if !is_known_rule(rule) {
				return error('unknown lint rule "${rule}"')
			}
		}
		for rule, value in override.severity {
			if !is_known_rule(rule) {
				return error('unknown lint rule "${rule}"')
			}
			if parse_severity(value) == none {
				return error('unknown severity "${value}" for "${rule}"')
			}
		}
	}
}

// find_baseline_file searches start_dir and its parents for the default lint
// baseline name.
pub fn find_baseline_file(start_dir string) ?string {
	mut dir := os.abs_path(start_dir)
	for {
		candidate := os.join_path(dir, 'vcss-lint-baseline.json')
		if os.exists(candidate) {
			return candidate
		}
		parent := os.dir(dir)
		if parent == '' || parent == dir {
			break
		}
		dir = parent
	}
	return none
}

// parse_baseline decodes a baseline document and validates its version.
pub fn parse_baseline(src string) !LintBaseline {
	baseline := json2.decode[LintBaseline](src) or {
		return error('invalid lint baseline: ${err.msg()}')
	}
	if baseline.version != 1 {
		return error('unsupported lint baseline version ${baseline.version}; expected 1')
	}
	if baseline.findings.len > max_baseline_findings {
		return error('lint baseline has too many findings (${baseline.findings.len}, max ${max_baseline_findings})')
	}
	return baseline
}

// load_baseline reads and decodes a baseline file.
pub fn load_baseline(path string) !LintBaseline {
	src := os.read_file(path) or { return error('cannot read lint baseline ${path}: ${err.msg()}') }
	return parse_baseline(src) or {
		return error('invalid lint baseline ${path}: ${err.msg()}')
	}
}

fn baseline_entry_path(path string, base_dir string) string {
	if path == '<stdin>' {
		return path
	}
	if os.is_abs_path(path) {
		return os.norm_path(os.abs_path(path))
	}
	if base_dir != '' {
		return os.norm_path(os.abs_path(os.join_path(base_dir, path)))
	}
	return os.norm_path(os.abs_path(path))
}

fn baseline_diag_path(path string) string {
	if path == '<stdin>' {
		return path
	}
	return os.norm_path(os.abs_path(path))
}

fn baseline_key(rule string, path string, message string) string {
	return '${rule}\x00${path}\x00${message}'
}

// apply_baseline removes findings recorded in baseline. Matching is by rule,
// normalized path and message, so line moves do not invalidate the baseline.
pub fn apply_baseline(diags []LintDiagnostic, baseline LintBaseline, opts BaselineOptions) []LintDiagnostic {
	if baseline.findings.len == 0 || diags.len == 0 {
		return diags
	}
	mut counts := map[string]int{}
	for entry in baseline.findings {
		key := baseline_key(entry.rule, baseline_entry_path(entry.path, opts.base_dir),
			entry.message)
		counts[key] = (counts[key] or { 0 }) + 1
	}
	mut out := []LintDiagnostic{cap: diags.len}
	for d in diags {
		key := baseline_key(d.rule, baseline_diag_path(d.path), d.message)
		count := counts[key] or { 0 }
		if count > 0 {
			counts[key] = count - 1
			continue
		}
		out << d
	}
	return out
}

const max_glob_steps = 100_000

struct GlobSteps {
mut:
	count int
}

// match_glob matches a slash-separated path against a small glob language:
// `*`, `?` and `**`. It is used by lint config overrides.
pub fn match_glob(pattern string, path string) bool {
	pat := pattern.replace('\\', '/').trim_space()
	text := path.replace('\\', '/').trim_space()
	mut steps := GlobSteps{}
	return glob_match(pat, 0, text, 0, mut steps)
}

fn glob_match(pat string, pi int, text string, ti int, mut steps GlobSteps) bool {
	steps.count++
	if steps.count > max_glob_steps {
		return false
	}
	mut p := pi
	mut t := ti
	for p < pat.len {
		if pat[p] == `*` {
			if p + 1 < pat.len && pat[p + 1] == `*` {
				p += 2
				if p < pat.len && pat[p] == `/` {
					p++
				}
				if p >= pat.len {
					return true
				}
				for k := t; k <= text.len; k++ {
					if glob_match(pat, p, text, k, mut steps) {
						return true
					}
				}
				return false
			}
			mut k := t
			for k <= text.len {
				if glob_match(pat, p + 1, text, k, mut steps) {
					return true
				}
				if k < text.len && text[k] == `/` {
					break
				}
				k++
			}
			return false
		}
		if t >= text.len {
			return false
		}
		if pat[p] != `?` && pat[p] != text[t] {
			return false
		}
		p++
		t++
	}
	return t == text.len
}

// config_for_path applies matching overrides to a config. Later overrides win.
pub fn config_for_path(cfg LintConfig, path string) LintConfig {
	mut out := LintConfig{
		rules:    cfg.rules.clone()
		ignore:   cfg.ignore.clone()
		severity: cfg.severity.clone()
	}
	for override in cfg.overrides {
		mut matched := false
		for pattern in override.files {
			if match_glob(pattern, path) {
				matched = true
				break
			}
		}
		if !matched {
			continue
		}
		if override.rules.len > 0 {
			out.rules = override.rules.clone()
		}
		for rule in override.ignore {
			if rule !in out.ignore {
				out.ignore << rule
			}
		}
		for rule, value in override.severity {
			out.severity[rule] = value
		}
	}
	return out
}

// diagnostics_from_lint converts lint findings into the shared diagnostic
// envelope. The lint JSON output remains a compatibility view over this.
pub fn diagnostics_from_lint(findings []LintDiagnostic) []vcss.Diagnostic {
	mut out := []vcss.Diagnostic{cap: findings.len}
	for d in findings {
		severity := match d.severity {
			.error { vcss.DiagnosticSeverity.error }
			.warning { vcss.DiagnosticSeverity.warning }
			.hint { vcss.DiagnosticSeverity.hint }
			.off { vcss.DiagnosticSeverity.hint }
		}
		pos := vcss.DiagnosticPosition{
			line:   d.span.line
			column: d.span.col
		}
		out << vcss.Diagnostic{
			severity: severity
			code:     d.rule
			source:   'vcss-lint'
			category: 'lint'
			path:     d.path
			range:    vcss.DiagnosticRange{
				start: pos
				end:   pos
			}
			message:  d.message
		}
	}
	return out
}

// EffectiveLint is the per-path rule set after project overrides are applied.
pub struct EffectiveLint {
pub:
	rules    []string
	ignore   []string
	severity map[string]LintSeverity
}

// parse_severity_map decodes config severity strings, dropping invalid values.
pub fn parse_severity_map(values map[string]string) map[string]LintSeverity {
	mut out := map[string]LintSeverity{}
	for rule, value in values {
		if level := parse_severity(value) {
			out[rule] = level
		}
	}
	return out
}

// effective_config applies config overrides for path to the caller's base
// settings. CLI flags and LSP settings both use this so their precedence
// cannot drift.
pub fn effective_config(cfg LintConfig, path string, base_rules []string, base_ignore []string, base_severity map[string]LintSeverity, rules_explicit bool) EffectiveLint {
	effective := config_for_path(cfg, path)
	rules := if rules_explicit || (cfg.rules.len == 0 && cfg.overrides.len == 0) {
		base_rules
	} else {
		effective.rules
	}
	mut ignore := base_ignore.clone()
	for rule in effective.ignore {
		if rule !in ignore {
			ignore << rule
		}
	}
	mut severity := base_severity.clone()
	for rule, value in effective.severity {
		if level := parse_severity(value) {
			severity[rule] = level
		}
	}
	return EffectiveLint{
		rules:    rules
		ignore:   ignore
		severity: severity
	}
}
