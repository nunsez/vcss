module vcss

import json2
import strings

const source_map_b64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

struct MapPos {
mut:
	line int
	col  int
}

struct SourceMapEntry {
	gen_line int
	gen_col  int
	source   string
	src_line int
	src_col  int
}

fn vlq(value int) string {
	mut v := value << 1
	if value < 0 {
		v = ((-value) << 1) | 1
	}
	mut out := strings.Builder{}
	for {
		mut digit := v & 31
		v >>= 5
		if v > 0 {
			digit |= 32
		}
		out.write_u8(source_map_b64[digit])
		if v == 0 {
			break
		}
	}
	return out.str()
}

fn advance_pos(text string, mut pos MapPos) {
	for c in text.runes() {
		if c == `\n` {
			pos.line++
			pos.col = 0
		} else {
			pos.col++
		}
	}
}

struct SourceMapJson {
	version  int
	file     string
	sources  []string
	names    []string
	mappings string
}

// build_source_map creates a minimal standard source map for rule and
// declaration starts. Raw CSS modules are intentionally unmapped.
fn build_source_map(entries []SourceMapEntry, line_count int, file string) string {
	mut sources := []string{}
	mut source_positions := map[string]int{}
	for e in entries {
		src := if e.source == '' { '<unknown>' } else { e.source }
		if src !in source_positions {
			source_positions[src] = sources.len
			sources << src
		}
	}
	mut out_lines := [][]string{len: line_count}
	mut prev_src := 0
	mut prev_oline := 0
	mut prev_ocol := 0
	mut current_line := 0
	mut prev_gcol := 0
	for e in entries {
		for current_line < e.gen_line {
			current_line++
			prev_gcol = 0
		}
		src := if e.source == '' { '<unknown>' } else { e.source }
		si := source_positions[src]
		seg := vlq(e.gen_col - prev_gcol) + vlq(si - prev_src) +
			vlq(e.src_line - prev_oline) + vlq(e.src_col - prev_ocol)
		prev_gcol = e.gen_col
		prev_src = si
		prev_oline = e.src_line
		prev_ocol = e.src_col
		out_lines[current_line] << seg
	}
	mut mapping_lines := []string{len: line_count}
	for i in 0 .. line_count {
		mapping_lines[i] = out_lines[i].join(',')
	}
	return json2.encode(SourceMapJson{
		version:  3
		file:     file
		sources:  sources
		names:    []
		mappings: mapping_lines.join(';')
	})
}
