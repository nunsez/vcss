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
	fs := new_disk_provider()
	text := build_source_map(entries, 2, 'out.css', '', '', '', fs)!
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
	fs := new_disk_provider()
	text := build_source_map(entries, 2, 'out.css', '', 'app.vcss', '.a { b: c; }', fs)!
	decoded := json2.decode[SourceMapJson](text) or { panic(err.msg()) }
	assert decoded.sources_content == ['.a { b: c; }']
}

fn test_source_map_in_memory_compile_has_sources_content() {
	src := '$x := 1px;\n.a { w: #{$x}; }\n'
	res := compile_result(src, 'app.vcss', source_map: true)!
	decoded := json2.decode[SourceMapJson](res.source_map) or { panic(err.msg()) }
	assert decoded.sources == ['app.vcss']
	assert decoded.sources_content.len == 1
	assert decoded.sources_content[0].contains('.a { w:')
}

// utf16_col mirrors what the source map does per line: build the prefix table
// once, then look up a rune column. It lives here because only the tests need
// the single-line wrapper; production code always reuses one prefix per line.
fn utf16_col(line string, rune_col int) int {
	return utf16_col_from_prefix(utf16_prefix(line), rune_col)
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

fn test_source_map_limit_is_enforced_while_building() {
	entries := [SourceMapEntry{
		gen_line: 1
		gen_col:  0
		source:   'app.vcss'
		src_line: 0
		src_col:  0
	}]
	if _ := build_source_map_with_limit(entries, 2, 'out.css', '', 'app.vcss', '.a { b: c; }',
		new_disk_provider(), 20) {
		assert false, 'expected source map limit error'
	} else {
		assert err.msg().contains('source map is too large')
	}
}

fn test_source_map_escapes_json_control_characters() {
	root := '.a { content: "quote\\" slash\\\\ newline\n tab\t control\x01"; }'
	entries := [SourceMapEntry{
		gen_line: 1
		gen_col:  0
		source:   'app.vcss'
		src_line: 0
		src_col:  0
	}]
	text := build_source_map(entries, 2, 'out.css', '', 'app.vcss', root, new_disk_provider())!
	decoded := json2.decode[SourceMapJson](text) or { panic(err.msg()) }
	assert decoded.sources_content == [root]
}

struct MapSegment {
	gen_line int
	gen_col  int
	source   int
	src_line int
	src_col  int
}

fn decode_vlq_values(text string) []int {
	base64 := 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
	mut out := []int{}
	mut shift := 0
	mut value := 0
	for c in text {
		digit := base64.index_u8(c)
		if digit < 0 {
			continue
		}
		continuation := (digit & 32) != 0
		value += (digit & 31) << shift
		if continuation {
			shift += 5
		} else {
			negative := (value & 1) != 0
			value >>= 1
			out << if negative { -value } else { value }
			shift = 0
			value = 0
		}
	}
	return out
}

fn decode_mappings(mappings string) []MapSegment {
	mut out := []MapSegment{}
	mut source := 0
	mut src_line := 0
	mut src_col := 0
	for gen_line, line in mappings.split(';') {
		mut gen_col := 0
		for segment in line.split(',') {
			if segment == '' {
				continue
			}
			values := decode_vlq_values(segment)
			if values.len < 4 {
				continue
			}
			gen_col += values[0]
			source += values[1]
			src_line += values[2]
			src_col += values[3]
			out << MapSegment{
				gen_line: gen_line
				gen_col:  gen_col
				source:   source
				src_line: src_line
				src_col:  src_col
			}
		}
	}
	return out
}

fn test_source_map_maps_value_tokens() {
	src := '.a { color: red; }\n'
	res := compile_result(src, 'app.vcss', source_map: true)!
	decoded := json2.decode[SourceMapJson](res.source_map) or { panic(err.msg()) }
	segments := decode_mappings(decoded.mappings)
	mut found := false
	for seg in segments {
		if seg.gen_line == 0 && seg.gen_col == 12 {
			assert seg.src_line == 0
			assert seg.src_col == 12
			found = true
		}
	}
	assert found, 'expected a mapping for the value token'
}

fn test_source_map_maps_interpolated_value_to_interpolation() {
	src := '$x := 1px;\n.a { w: #{$x}; }\n'
	res := compile_result(src, 'app.vcss', source_map: true)!
	decoded := json2.decode[SourceMapJson](res.source_map) or { panic(err.msg()) }
	segments := decode_mappings(decoded.mappings)
	// The generated value is `1px`; it must point at the `#{...}` source span,
	// not at an empty or unknown source.
	mut found := false
	for seg in segments {
		if seg.gen_line == 0 && seg.gen_col == 8 {
			assert seg.src_line == 1
			assert seg.src_col == 8
			found = true
		}
	}
	assert found, 'expected a mapping for the interpolated value'
}

fn test_source_map_maps_flat_root_selector_tokens() {
	src := '.a {\n  color: red;\n  .b { color: blue; }\n}\n'
	res := compile_result(src, 'app.vcss', flatten: true, source_map: true)!
	decoded := json2.decode[SourceMapJson](res.source_map) or { panic(err.msg()) }
	segments := decode_mappings(decoded.mappings)
	mut found := false
	for seg in segments {
		if seg.gen_line == 0 && seg.gen_col == 1 {
			assert seg.src_line == 0
			assert seg.src_col == 1
			found = true
		}
	}
	assert found, 'expected a mapping for the flat root selector token'
}

fn test_source_map_sources_content_keeps_final_newline() {
	src := '$x := 1px;\n.a { w: #{$x}; }\n'
	res := compile_result(src, 'app.vcss', source_map: true)!
	decoded := json2.decode[SourceMapJson](res.source_map) or { panic(err.msg()) }
	assert decoded.sources_content[0].ends_with('\n')
}
