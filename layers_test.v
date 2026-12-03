module vcss

import os

fn layer_root(name string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-layer-${name}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err.msg()) }
	return dir
}

fn layer_write(path string, text string) {
	os.write_file(path, text) or { panic(err.msg()) }
}

fn test_use_layer_wraps_only_module_css() {
	dir := layer_root('own')
	defer {
		os.rmdir_all(dir) or {}
	}
	layer_write(os.join_path(dir, 'dep.vcss'), '.dep { color: red; }\n')
	layer_write(os.join_path(dir, 'part.vcss'), '@use "dep.vcss";\n.part { color: blue; }\n')
	main := os.join_path(dir, 'main.vcss')
	layer_write(main, '@use "part.vcss" layer(components);\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('.dep {\n  color: red;\n}\n')
	assert out.contains('@layer components {\n  .part {\n    color: blue;\n  }\n}\n')
	assert !out.contains('@layer components {\n  .dep {')
}

fn test_use_layer_raw_css() {
	dir := layer_root('raw')
	defer {
		os.rmdir_all(dir) or {}
	}
	layer_write(os.join_path(dir, 'reset.css'), '.reset { margin: 0; }\n')
	main := os.join_path(dir, 'main.vcss')
	layer_write(main, '@use "reset.css" layer(base);\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out == '@layer base {\n  .reset { margin: 0; }\n}\n'
}

fn test_use_layer_dotted_name_is_literal() {
	dir := layer_root('dotted')
	defer {
		os.rmdir_all(dir) or {}
	}
	layer_write(os.join_path(dir, 'part.vcss'), '.part { color: red; }\n')
	main := os.join_path(dir, 'main.vcss')
	layer_write(main, '@use "part.vcss" layer(vendor.components);\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('@layer vendor.components {')
}

fn test_use_and_forward_same_module_shares_layer() {
	dir := layer_root('forward')
	defer {
		os.rmdir_all(dir) or {}
	}
	layer_write(os.join_path(dir, 'part.vcss'), '$x := 1;\n.part { color: red; }\n')
	layer_write(os.join_path(dir, 'index.vcss'),
		'@use "part.vcss" layer(base);\n@forward "part.vcss";\n')
	main := os.join_path(dir, 'main.vcss')
	layer_write(main, '@use "index.vcss";\n.a { x: #{index.$x}; }\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.contains('@layer base {\n  .part {')
	assert out.contains('.a {\n  x: 1;\n}')
}

fn test_use_same_module_same_layer_is_loaded_once() {
	dir := layer_root('same')
	defer {
		os.rmdir_all(dir) or {}
	}
	layer_write(os.join_path(dir, 'part.vcss'), '.part { color: red; }\n')
	main := os.join_path(dir, 'main.vcss')
	layer_write(main,
		'@use "part.vcss" as a layer(base);\n@use "part.vcss" as b layer(base);\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.count('@layer base {') == 1
	assert out.count('.part {') == 1
}

fn test_use_same_module_different_layer_is_an_error() {
	dir := layer_root('conflict')
	defer {
		os.rmdir_all(dir) or {}
	}
	layer_write(os.join_path(dir, 'part.vcss'), '.part { color: red; }\n')
	main := os.join_path(dir, 'main.vcss')
	layer_write(main,
		'@use "part.vcss" as a layer(base);\n@use "part.vcss" as b layer(theme);\n')
	if _ := compile_file_result(main) {
		assert false, 'expected a layer conflict'
	} else {
		assert err.msg().contains('already loaded in layer "base"')
	}
}

fn test_layer_statement_before_use_is_allowed() {
	dir := layer_root('order')
	defer {
		os.rmdir_all(dir) or {}
	}
	layer_write(os.join_path(dir, 'part.vcss'), '.part { color: red; }\n')
	main := os.join_path(dir, 'main.vcss')
	layer_write(main, '@layer base, components;\n@use "part.vcss" layer(components);\n')
	out := compile_file(main) or { panic(err.msg()) }
	assert out.starts_with('@layer base, components;\n@layer components {')
}

fn test_forward_layer_clause_is_rejected() {
	if _ := compile('@forward "x.vcss" layer(base);\n', '<stdin>') {
		assert false, 'expected a parse error'
	} else {
		assert err.msg().contains('expected ";"')
	}
}

fn test_builtin_module_cannot_be_layered() {
	if _ := compile('@use "vcss:list" layer(base);\n', '<stdin>') {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('cannot be layered')
	}
}
