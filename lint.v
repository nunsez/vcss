module vcss

import os

// Lint is an opt-in advisory layer. A lint pass never blocks emit and never
// changes CSS: it only adds warnings with `layer: .lint`. Lint facts are
// collected during evaluation so a warning points at the authored source, not
// at the generated output.

// LintPass is one advisory pass.
pub enum LintPass {
	important
	naming
	unused
	tokens
}

// str returns the pass name used in config files and diagnostics.
pub fn (p LintPass) str() string {
	return match p {
		.important { 'important' }
		.naming { 'naming' }
		.unused { 'unused' }
		.tokens { 'tokens' }
	}
}

fn parse_lint_pass(name string) ?LintPass {
	return match name {
		'important' { LintPass.important }
		'naming' { LintPass.naming }
		'unused' { LintPass.unused }
		'tokens' { LintPass.tokens }
		else { none }
	}
}

// default_lint_passes run when --lint is set and the config names no passes.
fn default_lint_passes() []LintPass {
	return [LintPass.important, LintPass.unused]
}

// default_lint_pass_names is the public spelling of the default set.
pub fn default_lint_pass_names() []string {
	return ['important', 'unused']
}

// all_lint_pass_names is the closed set accepted by the config loader.
fn all_lint_pass_names() []string {
	return ['important', 'naming', 'unused', 'tokens']
}

enum LintMemberKind {
	var_
	mixin
}

struct LintMember {
	name string
	kind LintMemberKind
	span Span
	path string
}

// LintModule is the per-module fact set. The empty key is the entry file.
@[heap]
struct LintModule {
mut:
	defined []LintMember
	used    map[string]bool
}

struct LintRuleFact {
	selectors []string
	span      Span
	path      string
}

struct LintDeclFact {
	prop       string
	value      []Token
	span       Span
	path       string
	module_key string
}

struct LintUse {
	namespace string
	source    string
}

// LintFacts is shared by the entry context and every module context.
@[heap]
struct LintFacts {
mut:
	modules map[string]&LintModule
	uses    map[string][]LintUse
	rules   []LintRuleFact
	decls   []LintDeclFact
	tokens  []DesignToken
}

fn resolve_lint_passes(filename string, enabled bool, names []string) ![]LintPass {
	if !enabled {
		return []
	}
	if names.len == 0 {
		return default_lint_passes()
	}
	if names.len == 1 && names[0] == 'none' {
		return []LintPass{}
	}
	mut out := []LintPass{}
	for name in names {
		p := parse_lint_pass(name) or {
			return compile_error(filename, .user, 'unknown lint pass "${name}"')
		}
		if p !in out {
			out << p
		}
	}
	return out
}

fn new_lint_facts() &LintFacts {
	return &LintFacts{
		modules: map[string]&LintModule{}
		uses:    map[string][]LintUse{}
	}
}

fn (mut f LintFacts) module(key string) &LintModule {
	if m := f.modules[key] {
		return m
	}
	m := &LintModule{
		used: map[string]bool{}
	}
	f.modules[key] = m
	return m
}

fn (mut f LintFacts) define(key string, member LintMember) {
	f.module(key).defined << member
}

fn (mut f LintFacts) mark_used(key string, name string) {
	f.module(key).used[name] = true
}

fn (mut f LintFacts) add_use(key string, namespace string, source string) {
	mut uses := f.uses[key] or { []LintUse{} }
	uses << LintUse{
		namespace: namespace
		source:    source
	}
	f.uses[key] = uses
}

fn lint_warning(path string, span Span, pass string, message string) CompileWarning {
	return CompileWarning{
		path:     path
		span:     span
		category: .lint
		layer:    .lint
		pass:     pass
		message:  message
	}
}

fn run_lint(facts &LintFacts, passes []LintPass) []CompileWarning {
	mut out := []CompileWarning{}
	for pass in passes {
		match pass {
			.important { out << lint_important(facts) }
			.naming { out << lint_naming(facts) }
			.unused { out << lint_unused(facts) }
			.tokens { out << lint_tokens(facts) }
		}
	}
	mut seen := map[string]bool{}
	mut deduped := []CompileWarning{cap: out.len}
	for w in out {
		key := '${w.path}\x00${w.span.line}\x00${w.span.col}\x00${w.message}'
		if key in seen {
			continue
		}
		seen[key] = true
		deduped << w
	}
	deduped.sort_with_compare(fn (a &CompileWarning, b &CompileWarning) int {
		if a.path != b.path {
			return if a.path < b.path { -1 } else { 1 }
		}
		if a.span.line != b.span.line {
			return a.span.line - b.span.line
		}
		if a.span.col != b.span.col {
			return a.span.col - b.span.col
		}
		if a.message != b.message {
			return if a.message < b.message { -1 } else { 1 }
		}
		return 0
	})
	return deduped
}

fn lint_important(facts &LintFacts) []CompileWarning {
	mut out := []CompileWarning{}
	for d in facts.decls {
		if declaration_has_important(d.value) {
			out << lint_warning(d.path, d.span, 'important',
				'declaration uses !important; prefer a more specific selector')
		}
	}
	return out
}

// declaration_has_important checks the trailing `!important` tokens. Comments
// between the two tokens are allowed; a raw substituted value is checked by
// text because it is already opaque CSS.
fn declaration_has_important(tokens []Token) bool {
	mut i := tokens.len - 1
	for i >= 0 && tokens[i].kind == .comment {
		i--
	}
	if i < 0 {
		return false
	}
	t := tokens[i]
	if t.kind == .raw {
		return t.text.trim_space().to_lower().ends_with('!important')
	}
	if t.kind != .ident || t.text.to_lower() != 'important' {
		return false
	}
	mut j := i - 1
	for j >= 0 && tokens[j].kind == .comment {
		j--
	}
	return j >= 0 && tokens[j].kind == .punct && tokens[j].text == '!'
}

fn lint_naming(facts &LintFacts) []CompileWarning {
	mut out := []CompileWarning{}
	for r in facts.rules {
		for sel in r.selectors {
			// A nested selector is not a final class name until CSS nesting or
			// flatten resolves it.
			if sel.contains('&') {
				continue
			}
			for name in selector_class_names(sel) {
				if name.contains('\\') {
					continue
				}
				if !is_kebab_class_name(name) {
					out << lint_warning(r.path, r.span, 'naming',
						'class name ".${name}" is not lowercase kebab-case')
				}
			}
		}
	}
	return out
}

fn selector_class_names(sel string) []string {
	toks, _ := css_tokenize(sel, .physical)
	mut names := []string{}
	for i := 0; i + 1 < toks.len; i++ {
		if toks[i].kind == .delim && sel[toks[i].start..toks[i].end] == '.'
			&& toks[i + 1].kind == .ident {
			names << sel[toks[i + 1].start..toks[i + 1].end]
		}
	}
	return names
}

// is_kebab_class_name allows lowercase letters, digits, hyphens and underscores
// so BEM `__`/`--` suffixes stay valid.
fn is_kebab_class_name(name string) bool {
	if name == '' {
		return false
	}
	for c in name {
		if (c >= `a` && c <= `z`) || (c >= `0` && c <= `9`) || c == `-` || c == `_` {
			continue
		}
		return false
	}
	return true
}

fn lint_path_key(path string) string {
	real := os.real_path(path)
	if real != '' {
		return os.norm_path(real)
	}
	return os.norm_path(os.abs_path(path))
}

fn lint_tokens(facts &LintFacts) []CompileWarning {
	mut out := []CompileWarning{}
	for d in facts.decls {
		mut visible := map[string]string{}
		for use in facts.uses[d.module_key] or { []LintUse{} } {
			visible[lint_path_key(use.source)] = use.namespace
		}
		for t in d.value {
			mut value := ''
			mut type_ := ''
			match t.kind {
				.number {
					value = t.text
					type_ = number_literal_type(t.text)
				}
				.hash {
					value = t.text
					type_ = 'text'
				}
				.ident {
					value = t.text
					type_ = 'text'
				}
				.str_lit {
					value = t.inner
					type_ = 'text'
				}
				else {
					continue
				}
			}
			mut same_ref := ''
			mut imported_ref := ''
			self_path := lint_path_key(d.path)
			for token in facts.tokens {
				if token.type_ != type_ || token.value != value {
					continue
				}
				source := lint_path_key(token.source)
				if source == self_path {
					same_ref = '\$${token.name}'
					break
				}
				if imported_ref == '' {
					if ns := visible[source] {
						imported_ref = '${ns}.\$${token.name}'
					}
				}
			}
			if same_ref != '' {
				out << lint_warning(d.path, t.span, 'tokens',
					'literal "${value}" matches token ${same_ref}; use the token')
			} else if imported_ref != '' {
				out << lint_warning(d.path, t.span, 'tokens',
					'literal "${value}" matches token ${imported_ref}; use the token')
			}
		}
	}
	return out
}

fn lint_unused(facts &LintFacts) []CompileWarning {
	mut out := []CompileWarning{}
	mut keys := facts.modules.keys()
	keys.sort()
	for key in keys {
		m := facts.modules[key] or { continue }
		for d in m.defined {
			if m.used[d.name] {
				continue
			}
			// Public module members are API and may be used by an importer that
			// is not part of this compilation. Only the entry file and private
			// (underscore) module members can be proven unused here.
			if key != '' && !is_private_name(d.name) {
				continue
			}
			what := if d.kind == .mixin { 'mixin' } else { 'variable' }
			out << lint_warning(d.path, d.span, 'unused', 'unused ${what} "${d.name}"')
		}
	}
	return out
}
