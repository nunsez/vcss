module vcss

// This file owns the low-level source scanning rules shared by the lexer,
// chunker, parser, selector scanner and pragma reader. Every construct that can contain arbitrary text
// (strings, raw literals, comments and `#{...}` expressions) is scanned by one
// implementation here, so the three front-end stages cannot disagree about
// quotes, escapes or nested interpolation.

struct ScanRange {
	end    int
	closed bool
}

struct QuotedScan {
	end     int
	closed  bool
	newline int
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

// scan_escape skips one backslash escape. A backslash before a newline is a
// CSS line continuation and consumes the newline as well.
fn scan_escape(src string, i int) int {
	if i + 1 >= src.len {
		return src.len
	}
	if src[i + 1] == `\r` && i + 2 < src.len && src[i + 2] == `\n` {
		return i + 3
	}
	if src[i + 1] == `\n` {
		return i + 2
	}
	return i + 1 + rune_len_at(src, i + 1)
}

fn scan_comment(src string, i int) int {
	mut j := i + 2
	for j + 1 < src.len {
		if src[j] == `*` && src[j + 1] == `/` {
			return j + 2
		}
		j++
	}
	return src.len
}

fn scan_raw(src string, start int) ScanRange {
	mut i := start
	for i < src.len {
		c := src[i]
		if c == `\\` {
			i = scan_escape(src, i)
			continue
		}
		if c == `#` && i + 1 < src.len && src[i + 1] == `{` {
			r := scan_interpolation(src, i + 2)
			if !r.closed {
				return ScanRange{ end: src.len, closed: false }
			}
			i = r.end
			continue
		}
		if c == rune(96) {
			return ScanRange{ end: i + 1, closed: true }
		}
		i++
	}
	return ScanRange{ end: src.len, closed: false }
}

fn scan_interpolation(src string, start int) ScanRange {
	mut depth := 1
	mut i := start
	for i < src.len {
		c := src[i]
		if c == `\\` {
			i = scan_escape(src, i)
			continue
		}
		if c == `"` || c == `'` {
			r := scan_quoted(src, i + 1, c, false)
			if !r.closed {
				return ScanRange{ end: src.len, closed: false }
			}
			i = r.end
			continue
		}
		if c == rune(96) {
			r := scan_raw(src, i + 1)
			if !r.closed {
				return ScanRange{ end: src.len, closed: false }
			}
			i = r.end
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			i = scan_comment(src, i)
			continue
		}
		if c == `{` {
			depth++
		} else if c == `}` {
			depth--
			if depth == 0 {
				return ScanRange{ end: i + 1, closed: true }
			}
		}
		i++
	}
	return ScanRange{ end: src.len, closed: false }
}

// scan_quoted scans the body of a quoted literal. `start` points after the
// opening quote. Interpolation is scanned as a nested expression, so quotes,
// braces and comments inside `#{...}` cannot terminate the outer literal.
// When stop_at_newline is true, an unescaped newline ends the scan and is
// reported through `newline` (the lexer turns it into a diagnostic).
fn scan_quoted(src string, start int, quote u8, stop_at_newline bool) QuotedScan {
	mut i := start
	for i < src.len {
		c := src[i]
		if c == `\\` {
			i = scan_escape(src, i)
			continue
		}
		if c == `#` && i + 1 < src.len && src[i + 1] == `{` {
			r := scan_interpolation(src, i + 2)
			if !r.closed {
				return QuotedScan{ end: src.len, closed: false, newline: -1 }
			}
			i = r.end
			continue
		}
		if c == quote {
			return QuotedScan{ end: i + 1, closed: true, newline: -1 }
		}
		if stop_at_newline && c == `\n` {
			return QuotedScan{ end: i, closed: false, newline: i }
		}
		i++
	}
	return QuotedScan{ end: src.len, closed: false, newline: -1 }
}

// scan_advance_pos updates a 1-based line/column pair while walking src from
// `start` to `end`. Columns count Unicode code points, matching Span.
fn scan_advance_pos(src string, start int, end int, line int, col int) (int, int) {
	mut l := line
	mut c := col
	mut i := start
	for i < end && i < src.len {
		b := src[i]
		if b == `\n` {
			l++
			c = 1
			i++
			continue
		}
		if b & 0xC0 != 0x80 {
			c++
		}
		i += rune_len_at(src, i)
	}
	return l, c
}
