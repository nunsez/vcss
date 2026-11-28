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
	text := build_source_map(entries, 2, 'out.css', '')
	decoded := json2.decode[SourceMapJson](text) or { panic(err.msg()) }
	assert decoded.version == 3
	assert decoded.file == 'out.css'
	assert decoded.sources == ['a"b\\c.vcss']
	assert decoded.sources_content == ['']
	assert decoded.names.len == 0
	assert decoded.mappings.len > 0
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
