module vcss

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

const json_hex = '0123456789abcdef'

fn source_map_limit_error(source string, limit int) IError {
	return compile_error(source, .limit, 'source map is too large (max ${limit} bytes)')
}

fn append_limited(mut b strings.Builder, text string, limit int, source string) ! {
	if b.len + text.len > limit {
		return source_map_limit_error(source, limit)
	}
	b.write_string(text)
}

fn append_byte_limited(mut b strings.Builder, c u8, limit int, source string) ! {
	if b.len + 1 > limit {
		return source_map_limit_error(source, limit)
	}
	b.write_u8(c)
}

// append_json_string_limited writes a JSON string without building an
// intermediate escaped copy. UTF-8 bytes are valid JSON and are copied as-is;
// only quotes, backslashes and control bytes need escaping.
fn append_json_string_limited(mut b strings.Builder, s string, limit int, source string) ! {
	append_limited(mut b, '"', limit, source)!
	mut start := 0
	for i, c in s {
		if c != `"` && c != `\\` && c >= 0x20 {
			continue
		}
		append_limited(mut b, s[start..i], limit, source)!
		match c {
			`"` {
				append_limited(mut b, '\\"', limit, source)!
			}
			`\\` {
				append_limited(mut b, '\\\\', limit, source)!
			}
			`\n` {
				append_limited(mut b, '\\n', limit, source)!
			}
			`\r` {
				append_limited(mut b, '\\r', limit, source)!
			}
			`\t` {
				append_limited(mut b, '\\t', limit, source)!
			}
			else {
				append_limited(mut b, '\\u00', limit, source)!
				append_byte_limited(mut b, json_hex[int(c >> 4)], limit, source)!
				append_byte_limited(mut b, json_hex[int(c & 0x0f)], limit, source)!
			}
		}
		start = i + 1
	}
	append_limited(mut b, s[start..], limit, source)!
	append_limited(mut b, '"', limit, source)!
}

// build_source_map creates a minimal standard source map for rule and
// declaration starts. Raw CSS modules are intentionally unmapped.
// `base_dir` relativizes source paths (usually the output directory).
// `root_source` and `root_text` supply the in-memory document, so its
// `sourcesContent` entry is exact even when the file is not on disk.
fn build_source_map(entries []SourceMapEntry, line_count int, file string, base_dir string, root_source string, root_text string, fs SourceProvider) !string {
	return build_source_map_with_limit(entries, line_count, file, base_dir, root_source,
		root_text, fs, max_output_bytes)
}

fn build_source_map_with_limit(entries []SourceMapEntry, line_count int, file string,
	base_dir string, root_source string, root_text string, fs SourceProvider, limit int) !string {
	error_source := if root_source != '' { root_source } else { file }
	if line_count > limit {
		return source_map_limit_error(error_source, limit)
	}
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
		if size := fs.size(orig) {
			if size > limit {
				return source_map_limit_error(error_source, limit)
			}
		}
		text := fs.load(orig) or { Source{} }.text
		if text.len > limit {
			return source_map_limit_error(error_source, limit)
		}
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
	mut b := strings.Builder{}
	append_limited(mut b, '{"version":3,"file":', limit, error_source)!
	append_json_string_limited(mut b, file, limit, error_source)!
	append_limited(mut b, ',"sources":[', limit, error_source)!
	for i, src in sources {
		if i > 0 {
			append_limited(mut b, ',', limit, error_source)!
		}
		append_json_string_limited(mut b, src, limit, error_source)!
	}
	append_limited(mut b, '],"sourcesContent":[', limit, error_source)!
	for i, content in contents {
		if i > 0 {
			append_limited(mut b, ',', limit, error_source)!
		}
		append_json_string_limited(mut b, content, limit, error_source)!
	}
	append_limited(mut b, '],"names":[],"mappings":"', limit, error_source)!
	for i in 0 .. line_count {
		if i > 0 {
			append_limited(mut b, ';', limit, error_source)!
		}
		for j, seg in out_lines[i] {
			if j > 0 {
				append_limited(mut b, ',', limit, error_source)!
			}
			append_limited(mut b, seg, limit, error_source)!
		}
	}
	append_limited(mut b, '"}', limit, error_source)!
	return b.str()
}
