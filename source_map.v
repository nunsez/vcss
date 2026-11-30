module vcss

import json2
import os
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
			pos.col += if c > 0xFFFF { 2 } else { 1 }
		}
	}
}

fn utf16_col(line string, rune_col int) int {
	mut n := 0
	mut i := 0
	for r in line.runes() {
		if i >= rune_col {
			break
		}
		n += if r > 0xFFFF { 2 } else { 1 }
		i++
	}
	return n
}

struct SourceMapJson {
	version         int
	file            string
	sources         []string
	sources_content []string @[json: 'sourcesContent']
	names           []string
	mappings        string
}

fn source_key(source string) string {
	return if source == '' { '<unknown>' } else { source }
}

fn map_source(source string, base_dir string) string {
	if source == '<unknown>' || source == '<stdin>' || base_dir == '' {
		return source
	}
	return os.path_rel(os.abs_path(base_dir), os.abs_path(source)) or { source }
}

// build_source_map creates a minimal standard source map for rule and
// declaration starts. Raw CSS modules are intentionally unmapped.
// `base_dir` relativizes source paths (usually the output directory).
// `root_source` and `root_text` supply the in-memory document, so its
// `sourcesContent` entry is exact even when the file is not on disk.
fn build_source_map(entries []SourceMapEntry, line_count int, file string, base_dir string, root_source string, root_text string, mut fs SourceProvider) string {
	mut sources := []string{}
	mut originals := map[string]string{}
	mut source_positions := map[string]int{}
	for e in entries {
		orig := source_key(e.source)
		src := map_source(orig, base_dir)
		if src !in source_positions {
			source_positions[src] = sources.len
			sources << src
			originals[src] = orig
		}
	}
	mut contents := []string{len: sources.len}
	mut source_lines := map[string][]string{}
	for i, src in sources {
		orig := originals[src]
		if orig == root_source {
			contents[i] = root_text
			source_lines[src] = root_text.split_into_lines()
			continue
		}
		if orig == '<unknown>' || orig == '<stdin>' {
			continue
		}
		text := fs.load(orig) or { Source{} }.text
		contents[i] = text
		source_lines[src] = text.split_into_lines()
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
		src := map_source(source_key(e.source), base_dir)
		si := source_positions[src]
		mut scol := e.src_col
		if lines := source_lines[src] {
			if e.src_line >= 0 && e.src_line < lines.len {
				scol = utf16_col(lines[e.src_line], e.src_col)
			}
		}
		seg := vlq(e.gen_col - prev_gcol) + vlq(si - prev_src) +
			vlq(e.src_line - prev_oline) + vlq(scol - prev_ocol)
		prev_gcol = e.gen_col
		prev_src = si
		prev_oline = e.src_line
		prev_ocol = scol
		out_lines[current_line] << seg
	}
	mut mapping_lines := []string{len: line_count}
	for i in 0 .. line_count {
		mapping_lines[i] = out_lines[i].join(',')
	}
	return json2.encode(SourceMapJson{
		version:         3
		file:            file
		sources:         sources
		sources_content: contents
		names:           []
		mappings:        mapping_lines.join(';')
	})
}
