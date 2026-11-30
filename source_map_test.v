module vcss

import json2

fn test_source_map_is_structural_json() {
	entries := [SourceMapEntry{
		gen_line: 1
		gen_col:  0
		source:   'a"b\\c.vcss'
		src_line: 1
		src_col:  0
	}]
	mut fs := new_disk_provider()
	text := build_source_map(entries, 2, 'out.css', '', '', '', mut fs)
	decoded := json2.decode[SourceMapJson](text) or { panic(err.msg()) }
	assert decoded.version == 3
	assert decoded.file == 'out.css'
	assert decoded.sources == ['a"b\\c.vcss']
	assert decoded.sources_content == ['']
	assert decoded.names.len == 0
	assert decoded.mappings.len > 0
}

fn test_source_map_includes_root_content() {
	entries := [SourceMapEntry{
		gen_line: 1
		gen_col:  0
		source:   'app.vcss'
		src_line: 0
		src_col:  0
	}]
	mut fs := new_disk_provider()
	text := build_source_map(entries, 2, 'out.css', '', 'app.vcss', '.a { b: c; }', mut fs)
	decoded := json2.decode[SourceMapJson](text) or { panic(err.msg()) }
	assert decoded.sources_content == ['.a { b: c; }']
}

fn test_source_map_in_memory_compile_has_sources_content() {
	src := '$x: 1px;\n.a { w: #{$x}; }\n'
	res := compile_result(src, 'app.vcss', source_map: true)!
	decoded := json2.decode[SourceMapJson](res.source_map) or { panic(err.msg()) }
	assert decoded.sources == ['app.vcss']
	assert decoded.sources_content.len == 1
	assert decoded.sources_content[0].contains('.a { w:')
}

fn test_source_map_utf16_columns() {
	assert utf16_col('a😀b', 0) == 0
	assert utf16_col('a😀b', 1) == 1
	assert utf16_col('a😀b', 2) == 3
	assert utf16_col('a😀b', 3) == 4
	mut pos := MapPos{}
	advance_pos('a😀b', mut pos)
	assert pos.col == 4
}

fn test_source_map_covers_flattened_nested_atrule_body() {
	src := '.a {\n  @keyframes spin {\n    from { opacity: 0; }\n    to { opacity: 1; }\n  }\n}\n'
	res := compile_result(src, 'app.vcss', flatten: true, source_map: true)!
	decoded := json2.decode[SourceMapJson](res.source_map) or { panic(err.msg()) }
	lines := decoded.mappings.split(';')
	assert lines.len >= 4
	assert lines[2] != ''
	assert lines[3] != ''
}
