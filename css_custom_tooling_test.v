module vcss

import os

fn css_custom_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vcss-css-custom-${os.getpid()}-${name}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	return dir
}

fn test_css_custom_property_references_and_rename() {
	dir := css_custom_temp_dir('tooling')
	defer {
		os.rmdir_all(dir) or {}
	}
	main := os.join_path(dir, 'main.vcss')
	other := os.join_path(dir, 'other.vcss')
	main_src := '.a {\n  --brand: #06c;\n  color: var(--brand, red);\n}\n'
	other_src := '.b { background: var(--brand); }\n'
	os.write_file(main, main_src) or { panic(err.msg()) }
	os.write_file(other, other_src) or { panic(err.msg()) }
	registered := os.join_path(dir, 'registered.vcss')
	os.write_file(registered, '@property --space { syntax: "<length>"; inherits: false; }\n') or {
		panic(err.msg())
	}

	assert css_custom_property_name_at(main, main_src, 2, 4) or { '' } == '--brand'
	workspace := collect_css_custom_property_workspace(roots: [dir])
	assert '--brand' in workspace.declarations
	assert '--space' in workspace.declarations
	assert '--brand' in workspace.references
	refs := find_css_custom_property_references(main, main_src, 2, 4, ReferenceOptions{
		roots: [dir]
	})!
	assert refs.len == 3
	prepared := prepare_css_custom_property_rename(main, main_src, 2, 4, RenameOptions{
		roots: [dir]
	}) or { panic('missing rename target') }
	assert prepared.placeholder == '--brand'
	renamed := rename_css_custom_property(main, main_src, 2, 4, '--accent', RenameOptions{
		roots: [dir]
	})!
	assert renamed.edits.len == 3
	for edit in renamed.edits {
		assert edit.text == '--accent'
	}
	if _ := rename_css_custom_property(main, main_src, 2, 4, 'accent', RenameOptions{
		roots: [dir]
	}) {
		assert false
	} else {
		assert err.msg().contains('invalid CSS custom property name')
	}
}

fn test_css_custom_property_workspace_overlay_and_truncation() {
	dir := css_custom_temp_dir('overlay')
	defer {
		os.rmdir_all(dir) or {}
	}
	first := os.join_path(dir, 'first.vcss')
	second := os.join_path(dir, 'second.vcss')
	workspace := collect_css_custom_property_workspace(
		roots:     [dir]
		overlay:   {
			first:  ':root { --remote: red; }\n'
			second: ':root { --other: blue; }\n'
		}
		max_files: 1
	)
	assert '--remote' in workspace.declarations
	assert workspace.truncated
}
