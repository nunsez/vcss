module vcss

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
	mut out := ''
	for {
		mut digit := v & 31
		v >>= 5
		if v > 0 {
			digit |= 32
		}
		out += source_map_b64[digit..digit + 1]
		if v == 0 {
			break
		}
	}
	return out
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

fn json_escape(s string) string {
	return s.replace('\\', '\\\\').replace('"', '\\"')
}

// build_source_map creates a minimal standard source map for rule and
// declaration starts. Raw CSS modules are intentionally unmapped.
fn build_source_map(entries []SourceMapEntry, line_count int) string {
	mut sources := []string{}
	mut source_positions := map[string]int{}
	for e in entries {
		src := if e.source == '' { '<unknown>' } else { e.source }
		if src !in source_positions {
			source_positions[src] = sources.len
			sources << src
		}
	}
	mut out_lines := []string{len: line_count}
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
		if out_lines[current_line] == '' {
			out_lines[current_line] = seg
		} else {
			out_lines[current_line] += ',' + seg
		}
	}
	mut src_parts := []string{}
	for s in sources {
		src_parts << '"' + json_escape(s) + '"'
	}
	return '{"version":3,"file":"","sources":[' + src_parts.join(',') + '],"names":[],"mappings":"' +
		out_lines.join(';') + '"}'
}
