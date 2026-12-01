module tests

import os
import vcss

fn lint_warnings(src string, passes []string) []vcss.CompileWarning {
	res := vcss.compile_result(src, '<stdin>', lint: true, lint_passes: passes) or {
		panic(err.msg())
	}
	return res.warnings
}

fn test_lint_important() {
	w := lint_warnings('.a { color: red !important; }\n', ['important'])
	assert w.len == 1
	assert w[0].message.contains('!important')
	assert w[0].layer == .lint
	assert w[0].category == .lint
}

fn test_lint_important_ignores_strings() {
	w := lint_warnings('.a { content: "!important"; }\n', ['important'])
	assert w.len == 0
}

fn test_lint_important_allows_comment_between_tokens() {
	w := lint_warnings('.a { color: red ! /* why */ important; }\n', ['important'])
	assert w.len == 1
}

fn test_lint_unused_variable() {
	w := lint_warnings('$used: 1;\n$dead: 2;\n.a { x: $used; }\n', ['unused'])
	assert w.len == 1
	assert w[0].message.contains('unused variable "dead"')
	assert w[0].span.line == 2
}

fn test_lint_unused_mixin() {
	w := lint_warnings('@mixin dead { x: y; }\n.a { color: red; }\n', ['unused'])
	assert w.len == 1
	assert w[0].message.contains('unused mixin "dead"')
}

fn test_lint_used_mixin_is_not_reported() {
	w := lint_warnings('@mixin m { x: y; }\n.a { @include m; }\n', ['unused'])
	assert w.len == 0
}

fn test_lint_naming() {
	w := lint_warnings('.Foo, .foo-bar, .foo__el, .foo--wide { color: red; }\n', ['naming'])
	assert w.len == 1
	assert w[0].message.contains('".Foo"')
}

fn test_lint_default_passes() {
	w := lint_warnings('$dead: 1;\n.a { color: red !important; }\n', [])
	assert w.len == 2
	mut messages := []string{}
	for item in w {
		messages << item.message
	}
	mut has_unused := false
	mut has_important := false
	for message in messages {
		if message.contains('unused variable') {
			has_unused = true
		}
		if message.contains('!important') {
			has_important = true
		}
	}
	assert has_unused
	assert has_important
}

fn test_lint_is_off_by_default() {
	res := vcss.compile_result('$dead: 1;\n.a { color: red !important; }\n', '<stdin>')!
	assert res.warnings.len == 0
}

fn test_lint_never_changes_css() {
	src := '$dead: 1;\n.a { color: red !important; }\n'
	plain := vcss.compile(src, '<stdin>')!
	linted := vcss.compile(src, '<stdin>', lint: true)!
	assert plain == linted
}

fn test_unknown_lint_pass_is_an_error() {
	_ := vcss.compile_result('.a { color: red; }\n', '<stdin>',
		lint:        true
		lint_passes: [
			'nope',
		]
	) or {
		assert err.msg().contains('unknown lint pass')
		return
	}
	assert false, 'expected an unknown lint pass error'
}

fn test_lint_survives_module_cache() {
	dir := os.join_path(os.temp_dir(), 'vcss-lint-cache-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	mod := os.join_path(dir, 'm.vcss')
	entry := os.join_path(dir, 'main.vcss')
	os.write_file(mod, '$_dead: 1;\n') or { panic(err.msg()) }
	os.write_file(entry, '@use "m.vcss";\n.a { color: red; }\n') or { panic(err.msg()) }
	mut cache := vcss.new_module_cache()
	first := vcss.compile_file_result(entry, cache: cache, lint: true) or { panic(err.msg()) }
	second := vcss.compile_file_result(entry, cache: cache, lint: true) or { panic(err.msg()) }
	for res in [first, second] {
		mut found := false
		for w in res.warnings {
			if w.message.contains('unused variable "_dead"') {
				found = true
			}
		}
		assert found, 'lint warning missing: ${res.warnings}'
	}
}

fn test_lint_tokens() {
	w := lint_warnings('$brand: red;\n.a { color: red; }\n', ['tokens'])
	assert w.len == 1
	assert w[0].message.contains('matches token $brand')
	assert w[0].pass == 'tokens'
}

fn test_lint_tokens_ignores_unrelated_values() {
	w := lint_warnings('$brand: red;\n.a { color: blue; }\n', ['tokens'])
	assert w.len == 0
}

fn test_lint_tokens_imported_namespace() {
	dir := os.join_path(os.temp_dir(), 'vcss-lint-tokens-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	tokens_path := os.join_path(dir, 'tokens.vcss')
	main_path := os.join_path(dir, 'main.vcss')
	os.write_file(tokens_path, '$brand: red;\n') or { panic(err.msg()) }
	src := '@use "tokens.vcss" as t;\n.a { color: red; }\n'
	res := vcss.compile_result(src, main_path, lint: true, lint_passes: ['tokens']) or {
		panic(err.msg())
	}
	assert res.warnings.len == 1
	assert res.warnings[0].message.contains('t.$brand')
	assert res.warnings[0].pass == 'tokens'
}
