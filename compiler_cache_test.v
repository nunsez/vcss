module vcss

import os

fn test_selector_map_invalidated_when_dependency_changes() {
	dir := os.join_path(os.temp_dir(), 'vcss-selector-cache-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir, os.MkdirParams{}) or { panic(err.msg()) }
	defer {
		os.rmdir_all(dir) or {}
	}
	dep := os.join_path(dir, 'dep.vcss')
	main := os.join_path(dir, 'main.vcss')
	os.write_file(dep, '@mixin m { .inner { color: red; } }\n') or { panic(err.msg()) }
	os.write_file(main, '@use "dep.vcss" as d;\n.root { @include d.m; }\n') or {
		panic(err.msg())
	}
	mut comp := new_compiler(CompileOptions{ fs: SourceProvider(new_disk_provider()) })
	parsed := parse_source(os.read_file(main) or { panic(err.msg()) }, main)
	first := comp.build_selector_map(parsed) or { panic(err.msg()) }
	mut first_text := ''
	for entry in first {
		first_text += entry.selectors.join(' ')
	}
	assert first_text.contains('inner')

	os.write_file(dep, '@mixin m { .changed { color: red; } }\n') or { panic(err.msg()) }
	comp.invalidate(dep)
	second := comp.build_selector_map(parsed) or { panic(err.msg()) }
	mut second_text := ''
	for entry in second {
		second_text += entry.selectors.join(' ')
	}
	assert second_text.contains('changed')
	assert !second_text.contains('inner')
}
