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

fn collect_map_entries(items []Node, depth int, indent string, mut entries []SourceMapEntry,
	mut pos MapPos) {
	pad := indent.repeat(depth)
	for n in items {
		match n {
			Rule {
				entries << SourceMapEntry{
					gen_line: pos.line
					gen_col:  pos.col
					source:   n.source
					src_line: n.span.line - 1
					src_col:  n.span.col - 1
				}
				if rule_is_inline(n) {
					advance_pos(pad + tokens_text_strip_first(n.prelude) + ' { ', mut pos)
					for i, child in n.body {
						if i > 0 {
							advance_pos(' ', mut pos)
						}
						match child {
							Declaration {
								entries << SourceMapEntry{
									gen_line: pos.line
									gen_col:  pos.col
									source:   child.source
									src_line: child.span.line - 1
									src_col:  child.span.col - 1
								}
								advance_pos(inline_declaration_text(child), mut pos)
							}
							else {}
						}
					}
					advance_pos(' }\n', mut pos)
				} else {
					advance_pos(pad + tokens_text_strip_first(n.prelude) + ' {\n', mut pos)
					collect_map_entries(n.body, depth + 1, indent, mut entries, mut pos)
					advance_pos(pad + '}\n', mut pos)
				}
			}
			Declaration {
				entries << SourceMapEntry{
					gen_line: pos.line
					gen_col:  pos.col
					source:   n.source
					src_line: n.span.line - 1
					src_col:  n.span.col - 1
				}
				mut text := pad + tokens_text_strip_first(n.prelude) + ':'
				if n.value.len > 0 {
					text += ' ' + tokens_text_strip_first(n.value)
				}
				advance_pos(text + ';\n', mut pos)
			}
			CommentNode {
				advance_pos(pad + n.text + '\n', mut pos)
			}
			AtRule {
				entries << SourceMapEntry{
					gen_line: pos.line
					gen_col:  pos.col
					source:   n.source
					src_line: n.span.line - 1
					src_col:  n.span.col - 1
				}
				mut text := pad + '@' + n.name
				if n.prelude.len > 0 {
					text += tokens_text(n.prelude)
				}
				if n.has_body {
					advance_pos(text + ' {\n', mut pos)
					collect_map_entries(n.body, depth + 1, indent, mut entries, mut pos)
					advance_pos(pad + '}\n', mut pos)
				} else {
					advance_pos(text + ';\n', mut pos)
				}
			}
			RawNode {
				advance_pos(n.text, mut pos)
			}
			else {
				panic('source_map: unexpected node kind')
			}
		}
	}
}

fn json_escape(s string) string {
	return s.replace('\\', '\\\\').replace('"', '\\"')
}

// build_source_map creates a minimal standard source map for rule and
// declaration starts. Literal @load inserts are intentionally unmapped.
fn build_source_map(items []Node, indent string) string {
	mut entries := []SourceMapEntry{}
	mut pos := MapPos{}
	collect_map_entries(items, 0, indent, mut entries, mut pos)
	mut sources := []string{}
	mut source_index := map[string]int{}
	for e in entries {
		src := if e.source == '' { '<unknown>' } else { e.source }
		if src !in source_index {
			source_index[src] = sources.len
			sources << src
		}
	}
	mut out_lines := []string{len: pos.line + 1}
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
		si := source_index[src]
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
