module tests

import os
import vcss

fn config_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-config-${name}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn test_load_config_parses_lint_section() {
	dir := config_temp_dir('parse')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'vcss.config')
	os.write_file(path, '# project\n[lint]\npasses = important, naming\ndisable = naming\n') or {
		panic(err.msg())
	}
	cfg := vcss.load_config(path) or { panic(err.msg()) }
	assert cfg.lint.passes == ['important', 'naming']
	assert cfg.lint.disable == ['naming']
	assert cfg.lint.resolve(vcss.default_lint_pass_names()) == ['important']
}

fn test_config_resolve_uses_defaults_without_passes() {
	cfg := vcss.LintConfig{
		passes:  []
		disable: ['unused']
	}
	assert cfg.resolve(vcss.default_lint_pass_names()) == ['important']
}

fn test_load_config_rejects_unknown_section() {
	dir := config_temp_dir('section')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'vcss.config')
	os.write_file(path, '[nope]\npasses = important\n') or { panic(err.msg()) }
	vcss.load_config(path) or {
		assert err.msg().contains('unknown section')
		return
	}
	assert false, 'expected an unknown section error'
}

fn test_load_config_rejects_unknown_key() {
	dir := config_temp_dir('key')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'vcss.config')
	os.write_file(path, '[lint]\nnope = 1\n') or { panic(err.msg()) }
	vcss.load_config(path) or {
		assert err.msg().contains('unknown key')
		return
	}
	assert false, 'expected an unknown key error'
}

fn test_load_config_rejects_unknown_pass() {
	dir := config_temp_dir('pass')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'vcss.config')
	os.write_file(path, '[lint]\npasses = nope\n') or { panic(err.msg()) }
	vcss.load_config(path) or {
		assert err.msg().contains('unknown lint pass')
		return
	}
	assert false, 'expected an unknown pass error'
}

fn test_find_config_walks_up_to_root() {
	dir := config_temp_dir('find')
	defer {
		os.rmdir_all(dir) or {}
	}
	sub := os.join_path(dir, 'a', 'b')
	os.mkdir_all(sub, os.MkdirParams{}) or { panic(err.msg()) }
	path := os.join_path(dir, 'vcss.config')
	os.write_file(path, '[lint]\npasses = important\n') or { panic(err.msg()) }
	found := vcss.find_config(sub, dir) or { panic('config not found') }
	assert found == path
	// A config outside the root boundary is not discovered.
	other := os.join_path(dir, 'a')
	if _ := vcss.find_config(sub, other) {
		assert false, 'config outside root should not be found'
	}
}

fn test_config_accepts_tokens_lint_pass() {
	path := os.join_path(os.temp_dir(), 'vcss-config-tokens-${os.getpid()}.ini')
	defer {
		os.rm(path) or {}
	}
	os.write_file(path, '[lint]\npasses = tokens\n') or { panic(err.msg()) }
	cfg := vcss.load_config(path) or { panic(err.msg()) }
	assert cfg.lint.passes == ['tokens']
}
