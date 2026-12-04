module vcss

// This file owns the low-level source scanning rules shared by the lexer,
// chunker, parser and selector scanner. Every construct that can contain arbitrary text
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

// scan_line_comment returns the offset of the newline that ends a `//`
// comment, or src.len. The newline is not part of the comment, so the next
// token keeps it as leading whitespace.
fn scan_line_comment(src string, i int) int {
	mut j := i + 2
	for j < src.len && src[j] != `\n` {
		j++
	}
	return j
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
		if c == `/` && i + 1 < src.len && src[i + 1] == `/` {
			i = scan_line_comment(src, i)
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

// literal_code_at reports whether offset is inside an interpolation expression
// of a quoted or raw literal. Nested literals and comments inside that
// interpolation are not code.
fn literal_code_at(src string, start int, quote u8, offset int) bool {
	mut i := start + 1
	for i < src.len {
		c := src[i]
		if c == `\\` {
			i = scan_escape(src, i)
			continue
		}
		if c == `#` && i + 1 < src.len && src[i + 1] == `{` {
			r := scan_interpolation(src, i + 2)
			if offset >= i + 1 && offset <= r.end {
				return interpolation_code_at(src, i + 2, r.end, offset)
			}
			i = r.end
			continue
		}
		if c == quote {
			return false
		}
		if i >= offset {
			return false
		}
		i++
	}
	return false
}

// quoted_code_at reports whether offset is inside an interpolation expression
// of a quoted literal.
fn quoted_code_at(src string, start int, quote u8, offset int) bool {
	return literal_code_at(src, start, quote, offset)
}

// raw_code_at is quoted_code_at for backtick literals.
fn raw_code_at(src string, start int, offset int) bool {
	return literal_code_at(src, start, 96, offset)
}

// interpolation_code_at reports whether offset is code inside an interpolation
// expression. Nested strings, raw literals and comments are not code; their own
// interpolations are.
fn interpolation_code_at(src string, start int, end int, offset int) bool {
	mut i := start
	for i < end && i < src.len {
		c := src[i]
		if c == `\\` {
			i = scan_escape(src, i)
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			next := scan_comment(src, i)
			if offset >= i && offset < next {
				return false
			}
			i = next
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `/` {
			next := scan_line_comment(src, i)
			if offset >= i && offset < next {
				return false
			}
			i = next
			continue
		}
		if c == `"` || c == `'` {
			q := scan_quoted(src, i + 1, c, false)
			if offset >= i && offset < q.end {
				return literal_code_at(src, i, c, offset)
			}
			i = q.end
			continue
		}
		if c == rune(96) {
			r := scan_raw(src, i + 1)
			if offset >= i && offset < r.end {
				return literal_code_at(src, i, 96, offset)
			}
			i = r.end
			continue
		}
		i++
	}
	return true
}

// scan_url scans an unquoted or quoted url() body. `start` points after `(`.
fn scan_url(src string, start int) ScanRange {
	mut i := start
	for i < src.len {
		c := src[i]
		if c == `\\` {
			i = scan_escape(src, i)
			continue
		}
		if c == `"` || c == `'` {
			q := scan_quoted(src, i + 1, c, false)
			i = q.end
			continue
		}
		if c == `#` && i + 1 < src.len && src[i + 1] == `{` {
			r := scan_interpolation(src, i + 2)
			i = r.end
			continue
		}
		if c == `)` {
			return ScanRange{ end: i + 1, closed: true }
		}
		i++
	}
	return ScanRange{ end: src.len, closed: false }
}

fn url_start_at(src string, i int) bool {
	if i + 4 > src.len || (src[i] != `u` && src[i] != `U`) {
		return false
	}
	if i > 0 && is_css_ident_char(src[i - 1]) {
		return false
	}
	return src[i..i + 4].to_lower() == 'url('
}

fn url_code_at(src string, start int, end int, offset int) bool {
	mut i := start
	for i < end && i < src.len {
		c := src[i]
		if c == `\\` {
			i = scan_escape(src, i)
			continue
		}
		if c == `#` && i + 1 < src.len && src[i + 1] == `{` {
			r := scan_interpolation(src, i + 2)
			if offset >= i + 1 && offset <= r.end {
				return interpolation_code_at(src, i + 2, r.end, offset)
			}
			i = r.end
			continue
		}
		i++
	}
	return false
}

// is_code_comment_boundary reports whether a byte before `//` can start a line
// comment for tooling. Requiring a boundary keeps `http://` inside url-like
// text treated as code while still recognising ordinary comments.
fn is_code_comment_boundary(b u8) bool {
	return b == ` ` || b == `\t` || b == `\n` || b == `\r` || b == `;` || b == `{`
		|| b == `}` || b == `)` || b == `,`
}

// build_code_mask marks every byte that is code. Tooling builds it once per
// document so a hover or completion does not rescan the file from the start.
// Comments, quoted literals and raw literals are not code; interpolation
// inside a literal is.
pub fn build_code_mask(src string) []bool {
	mut mask := []bool{len: src.len, init: true}
	mut i := 0
	for i < src.len {
		c := src[i]
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			end := scan_comment(src, i)
			mark_range(mut mask, i, end, false)
			i = end
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `/`
			&& (i == 0 || is_code_comment_boundary(src[i - 1])) {
			end := scan_line_comment(src, i)
			mark_range(mut mask, i, end, false)
			i = end
			continue
		}
		if c == `"` || c == `'` {
			end := scan_quoted(src, i + 1, c, false).end
			mark_literal_body(src, i, end, mut mask)
			i = end
			continue
		}
		if c == rune(96) {
			end := scan_raw(src, i + 1).end
			mark_literal_body(src, i, end, mut mask)
			i = end
			continue
		}
		if url_start_at(src, i) {
			r := scan_url(src, i + 4)
			mark_literal_body(src, i, r.end, mut mask)
			i = r.end
			continue
		}
		i++
	}
	return mask
}

fn mark_range(mut mask []bool, start int, end int, value bool) {
	mut i := if start < 0 { 0 } else { start }
	for i < end && i < mask.len {
		mask[i] = value
		i++
	}
}

// mark_literal_body marks a literal (or url() body) as non-code, then marks
// its interpolation expressions as code while recursively masking any nested
// literals and comments inside them.
fn mark_literal_body(src string, start int, end int, mut mask []bool) {
	mark_range(mut mask, start, end, false)
	mut i := start + 1
	for i < end && i < src.len {
		c := src[i]
		if c == `\\` {
			i = scan_escape(src, i)
			continue
		}
		if c == `#` && i + 1 < src.len && src[i + 1] == `{` {
			r := scan_interpolation(src, i + 2)
			mark_range(mut mask, i + 1, r.end, true)
			mark_interpolation_literals(src, i + 2, r.end, mut mask)
			i = r.end
			continue
		}
		i++
	}
}

fn mark_interpolation_literals(src string, start int, end int, mut mask []bool) {
	mut i := start
	for i < end && i < src.len {
		c := src[i]
		if c == `\\` {
			i = scan_escape(src, i)
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			next := scan_comment(src, i)
			mark_range(mut mask, i, next, false)
			i = next
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `/` {
			next := scan_line_comment(src, i)
			mark_range(mut mask, i, next, false)
			i = next
			continue
		}
		if c == `"` || c == `'` {
			q := scan_quoted(src, i + 1, c, false)
			mark_literal_body(src, i, q.end, mut mask)
			i = q.end
			continue
		}
		if c == rune(96) {
			r := scan_raw(src, i + 1)
			mark_literal_body(src, i, r.end, mut mask)
			i = r.end
			continue
		}
		i++
	}
}

// SourceRegion classifies the kind of source text at a byte offset. Tooling
// uses it to distinguish a quoted literal (where `#{}` is the only way to
// substitute a value) from comments and raw literals.
pub enum SourceRegion {
	code
	comment
	string
	raw
	interpolation
}

// source_region_at returns the kind of construct that contains offset.
// Interpolation inside a quoted or raw literal is reported as `interpolation`
// so tooling can treat only that range as an expression. A construct's own
// delimiters are reported as code so a cursor sitting on a quote or a comment
// marker is not treated as its body.
pub fn source_region_at(src string, offset int) SourceRegion {
	if offset < 0 {
		return .code
	}
	end := if offset > src.len { src.len } else { offset }
	mut i := 0
	for i < end {
		c := src[i]
		if c == `#` && i + 1 < src.len && src[i + 1] == `{` {
			r := scan_interpolation(src, i + 2)
			if end > i && (end < r.end || (!r.closed && end <= r.end)) {
				return .interpolation
			}
			i = r.end
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			next := scan_comment(src, i)
			if end > i && end < next {
				return .comment
			}
			i = next
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `/`
			&& (i == 0 || is_code_comment_boundary(src[i - 1])) {
			next := scan_line_comment(src, i)
			if end > i && end < next {
				return .comment
			}
			i = next
			continue
		}
		if c == `"` || c == `'` {
			q := scan_quoted(src, i + 1, c, false)
			if end > i && end < q.end {
				return if quoted_code_at(src, i, c, end) { .interpolation } else { .string }
			}
			i = q.end
			continue
		}
		if c == rune(96) {
			r := scan_raw(src, i + 1)
			if end > i && end < r.end {
				return if raw_code_at(src, i, end) { .interpolation } else { .raw }
			}
			i = r.end
			continue
		}
		if url_start_at(src, i) {
			r := scan_url(src, i + 4)
			if end > i && end < r.end {
				return if url_code_at(src, i + 4, r.end, end) { .interpolation } else { .raw }
			}
			i = r.end
			continue
		}
		i++
	}
	return .code
}

// is_code_offset reports whether a byte offset is in code rather than inside a
// comment, quoted literal or raw literal. Interpolation inside a literal counts
// as code.
pub fn is_code_offset(src string, offset int) bool {
	mut end := offset
	if end < 0 {
		return true
	}
	if end > src.len {
		end = src.len
	}
	mut i := 0
	for i < end {
		c := src[i]
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			next := scan_comment(src, i)
			if end <= next {
				return false
			}
			i = next
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `/`
			&& (i == 0 || is_code_comment_boundary(src[i - 1])) {
			next := scan_line_comment(src, i)
			if end <= next {
				return false
			}
			i = next
			continue
		}
		if c == `"` || c == `'` {
			q := scan_quoted(src, i + 1, c, false)
			if end <= q.end {
				return quoted_code_at(src, i, c, end)
			}
			i = q.end
			continue
		}
		if c == rune(96) {
			r := scan_raw(src, i + 1)
			if end <= r.end {
				return raw_code_at(src, i, end)
			}
			i = r.end
			continue
		}
		if url_start_at(src, i) {
			r := scan_url(src, i + 4)
			if end <= r.end {
				return url_code_at(src, i + 4, r.end, end)
			}
			i = r.end
			continue
		}
		i++
	}
	return true
}
