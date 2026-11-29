module vcss

// SourceChunk is one top-level statement together with its absolute position.
// It lets the compiler parse/evaluate/emit one statement at a time instead of
// keeping the tokens of the whole file alive. The parsed AST of each chunk is
// retained in ParsedSource for tooling and re-compilation.
struct SourceChunk {
	text   string
	offset int
	line   int
	col    int
}

fn rune_len_at(src string, i int) int {
	if i >= src.len {
		return 0
	}
	c := src[i]
	if c & 0x80 == 0 {
		return 1
	}
	if c & 0xE0 == 0xC0 {
		return 2
	}
	if c & 0xF0 == 0xE0 {
		return 3
	}
	return 4
}

// is_escaped_at reports whether the byte at idx is escaped, that is whether it
// is preceded by an odd number of backslashes. `\#{` is a literal, while
// `\\#{` starts an interpolation.
fn is_escaped_at(src string, idx int) bool {
	mut backslashes := 0
	mut j := idx - 1
	for j >= 0 && src[j] == `\\` {
		backslashes++
		j--
	}
	return backslashes % 2 == 1
}

fn next_keeps_block(src string, i int) bool {
	mut j := i + 1
	for {
		for j < src.len && (src[j] == ` ` || src[j] == `\t` || src[j] == `\n` || src[j] == `\r`) {
			j++
		}
		if j + 1 < src.len && src[j] == `/` && src[j + 1] == `*` {
			j += 2
			mut closed := false
			for j + 1 < src.len {
				if src[j] == `*` && src[j + 1] == `/` {
					j += 2
					closed = true
					break
				}
				j++
			}
			if !closed {
				return false
			}
			continue
		}
		break
	}
	if j >= src.len {
		return false
	}
	if src[j] == `;` || src[j] == `{` {
		return true
	}
	rest := src[j..]
	if rest.starts_with('@else') || rest.starts_with('==') || rest.starts_with('!=')
		|| rest.starts_with('<') || rest.starts_with('>') || rest.starts_with('=') || rest.starts_with('!') {
		return true
	}
	return false
}

fn split_top_level_chunks(src string) []SourceChunk {
	mut out := []SourceChunk{}
	mut start := 0
	mut start_line := 1
	mut start_col := 1
	mut line := 1
	mut col := 1
	mut i := 0
	mut brace := 0
	mut paren := 0
	mut bracket := 0
	mut quote := u8(0)
	mut in_comment := false
	mut interp_depth := 0
	mut in_raw := false
	for i < src.len {
		c := src[i]
		if in_comment {
			if c == `*` && i + 1 < src.len && src[i + 1] == `/` {
				i += 2
				col += 2
				in_comment = false
				continue
			}
			if c == `\n` {
				line++
				col = 1
			} else if c & 0xC0 != 0x80 {
				col++
			}
			i++
			continue
		}
		if quote != 0 {
			if c == `\\` {
				if i + 1 < src.len && src[i + 1] == `\n` {
					line++
					col = 1
					i += 2
					continue
				}
				i += rune_len_at(src, i + 1) + 1
				col += 2
				continue
			}
			if c == quote {
				quote = 0
			}
			if c == `\n` {
				line++
				col = 1
			} else if c & 0xC0 != 0x80 {
				col++
			}
			i++
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			in_comment = true
			i += 2
			col += 2
			continue
		}
		if c == `"` || c == `'` {
			quote = c
			i++
			col++
			continue
		}
		if interp_depth > 0 {
			if c == `{` {
				interp_depth++
			} else if c == `}` {
				interp_depth--
			}
			if c == `\n` {
				line++
				col = 1
			} else if c & 0xC0 != 0x80 {
				col++
			}
			i++
			continue
		}
		if in_raw {
			if c == `\\` {
				i++
				col++
				if i < src.len {
					if src[i] == `\n` {
						line++
						col = 1
					} else if src[i] & 0xC0 != 0x80 {
						col++
					}
					i += rune_len_at(src, i)
				}
				continue
			}
			if c == `\`` {
				in_raw = false
				i++
				col++
				continue
			}
			if c == `\n` {
				line++
				col = 1
			} else if c & 0xC0 != 0x80 {
				col++
			}
			i++
			continue
		}
		if c == `\`` {
			// Raw CSS text is opaque until its closing backtick: structural
			// characters and comments inside it must not split the chunk.
			in_raw = true
			i++
			col++
			continue
		}
		if c == `{` && i > 0 && src[i - 1] == `#` && !is_escaped_at(src, i - 1) {
			interp_depth = 1
			i++
			col++
			continue
		}
		if c == `\\` {
			if i + 1 < src.len && src[i + 1] == `\n` {
				line++
				col = 1
				i += 2
				continue
			}
			i += rune_len_at(src, i + 1) + 1
			col += 2
			continue
		}
		match c {
			`{` {
				brace++
			}
			`}` {
				if brace > 0 {
					brace--
				}
			}
			`(` {
				paren++
			}
			`)` {
				if paren > 0 {
					paren--
				}
			}
			`[` {
				bracket++
			}
			`]` {
				if bracket > 0 {
					bracket--
				}
			}
			else {}
		}
		if c == `\n` {
			line++
			col = 1
		} else if c & 0xC0 != 0x80 {
			col++
		}
		i++
		top := brace == 0 && paren == 0 && bracket == 0
		if top && (c == `;` || (c == `}` && !next_keeps_block(src, i - 1))) {
			out << SourceChunk{
				text:   src[start..i]
				offset: start
				line:   start_line
				col:    start_col
			}
			start = i
			start_line = line
			start_col = col
		}
	}
	if start < src.len {
		out << SourceChunk{
			text:   src[start..]
			offset: start
			line:   start_line
			col:    start_col
		}
	}
	return out
}

fn parse_chunk(chunk SourceChunk, filename string, lines []string) ([]Node, []CompileError) {
	mut lx := new_lexer(chunk.text, filename, chunk.offset, chunk.line, chunk.col, lines)
	toks := lx.tokenize()
	mut errs := lx.errors.clone()
	mut p := Parser{
		tokens:   toks
		filename: filename
		lines:    lines
	}
	items := p.parse_items(false)
	errs << p.errors
	return items, errs
}
