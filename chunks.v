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
		if j + 1 < src.len && src[j] == `/` && src[j + 1] == `/` {
			j = scan_line_comment(src, j)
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
	// Do not slice src[j..] here: V copies the slice, and this function runs
	// once per top-level `}`, which would make the chunker quadratic.
	if j + 5 <= src.len && src[j..j + 5] == '@else' {
		if j + 5 == src.len {
			return true
		}
		next := src[j + 5]
		if next == ` ` || next == `\t` || next == `\n` || next == `\r` || next == `{` {
			return true
		}
		return false
	}
	if j + 1 < src.len {
		pair := src[j..j + 2]
		if pair == '==' || pair == '!=' {
			return true
		}
	}
	c := src[j]
	return c == `<` || c == `>` || c == `=` || c == `!`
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
	for i < src.len {
		c := src[i]
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			end := scan_comment(src, i)
			line, col = scan_advance_pos(src, i, end, line, col)
			i = end
			continue
		}
		// A `//` inside parentheses may be part of a `url(...)` value, so only
		// treat it as a comment at the top level of the chunk.
		if c == `/` && i + 1 < src.len && src[i + 1] == `/` && paren == 0 {
			end := scan_line_comment(src, i)
			line, col = scan_advance_pos(src, i, end, line, col)
			i = end
			continue
		}
		if c == `"` || c == `'` {
			scan := scan_quoted(src, i + 1, c, false)
			line, col = scan_advance_pos(src, i, scan.end, line, col)
			i = scan.end
			continue
		}
		if c == rune(96) {
			scan := scan_raw(src, i + 1)
			line, col = scan_advance_pos(src, i, scan.end, line, col)
			i = scan.end
			continue
		}
		if c == `#` && i + 1 < src.len && src[i + 1] == `{` && !is_escaped_at(src, i) {
			scan := scan_interpolation(src, i + 2)
			line, col = scan_advance_pos(src, i, scan.end, line, col)
			i = scan.end
			continue
		}
		if c == `\\` {
			end := scan_escape(src, i)
			line, col = scan_advance_pos(src, i, end, line, col)
			i = end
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
		delim := i
		next := i + rune_len_at(src, i)
		line, col = scan_advance_pos(src, i, next, line, col)
		i = next
		top := brace == 0 && paren == 0 && bracket == 0
		if top && (c == `;` || (c == `}` && !next_keeps_block(src, delim))) {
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

// ChunkParse is the result of parsing one source chunk: the AST items, their
// errors, the line comments kept for tooling and the statement ranges.
struct ChunkParse {
	items         []Node
	errors        []CompileError
	line_comments []LineComment
	statements    []SourceStatement
}

fn parse_chunk(chunk SourceChunk, filename string, lines []string, keep_line_comments bool, collect_statements bool) ChunkParse {
	mut lx := new_lexer(chunk.text, filename, chunk.offset, chunk.line, chunk.col, lines)
	lx.keep_line_comments = keep_line_comments
	toks := lx.tokenize()
	mut errs := lx.errors.clone()
	mut p := Parser{
		tokens:             toks
		filename:           filename
		lines:              lines
		collect_statements: collect_statements
	}
	items := p.parse_items(false)
	errs << p.errors
	return ChunkParse{
		items:         items
		errors:        errs
		line_comments: lx.line_comments
		statements:    p.statements
	}
}

// parse_chunk_batch parses several adjacent top-level chunks with one lexer and
// parser. It keeps the chunker's memory bound while avoiding one parser setup
// per statement on large files.
fn parse_chunk_batch(batch []SourceChunk, src string, filename string, lines []string, keep_line_comments bool, collect_statements bool) ChunkParse {
	first := batch[0]
	last := batch[batch.len - 1]
	end := last.offset + last.text.len
	return parse_chunk(SourceChunk{
		text:   src[first.offset..end]
		offset: first.offset
		line:   first.line
		col:    first.col
	}, filename, lines, keep_line_comments, collect_statements)
}
