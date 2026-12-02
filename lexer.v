module vcss

struct Lexer {
mut:
	src                string
	runes              []rune
	base_off           int
	lines              []string
	filename           string
	i                  int
	n                  int
	line               int
	col                int
	byte_off           int
	tokens             []Token
	errors             []CompileError
	keep_line_comments bool
	line_comments      []LineComment
}

// LineComment is a `//` comment captured for tooling. The compiler discards
// them; the source index uses them as documentation for declarations.
struct LineComment {
	line int
	text string
}

fn normalize_source(src string) string {
	mut s := src
	if s.starts_with('\xEF\xBB\xBF') {
		s = s[3..]
	}
	if s.contains('\r') {
		s = s.replace('\r\n', '\n').replace('\r', '\n')
	}
	return s
}

fn rune_byte_len(ch rune) int {
	c := int(ch)
	if c < 0x80 {
		return 1
	}
	if c < 0x800 {
		return 2
	}
	if c < 0x10000 {
		return 3
	}
	return 4
}

fn new_lexer(src string, filename string, base_off int, base_line int, base_col int, lines []string) Lexer {
	r := src.runes()
	return Lexer{
		src:      src
		base_off: base_off
		runes:    r
		lines:    lines
		filename: filename
		n:        r.len
		line:     base_line
		col:      base_col
		byte_off: base_off
	}
}

fn (l &Lexer) src_slice(start int, end int) string {
	return l.src[start - l.base_off..end - l.base_off]
}

fn is_ws(ch rune) bool {
	return ch == ` ` || ch == `\t` || ch == `\n` || ch == `\r`
}

fn is_digit(ch rune) bool {
	return ch >= `0` && ch <= `9`
}

// is_css_ident_start reports whether ch can start a CSS/vcss identifier.
pub fn is_css_ident_start(ch rune) bool {
	return (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || ch == `_` || ch == `-`
}

// is_css_ident_char reports whether ch can continue a CSS/vcss identifier.
pub fn is_css_ident_char(ch rune) bool {
	return is_css_ident_start(ch) || (ch >= `0` && ch <= `9`)
}

fn is_ident_start(ch rune) bool {
	return is_css_ident_start(ch)
}

fn is_ident_char(ch rune) bool {
	return is_css_ident_char(ch)
}

fn is_hash_char(ch rune) bool {
	return is_ident_char(ch)
}

fn is_unit_char(ch rune) bool {
	return is_digit(ch) || (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || ch == `_`
}

fn (l &Lexer) peek(k int) rune {
	idx := l.i + k
	if idx < l.n {
		return l.runes[idx]
	}
	return rune(-1)
}

fn (l &Lexer) peek_at(idx int) rune {
	if idx >= 0 && idx < l.n {
		return l.runes[idx]
	}
	return rune(-1)
}

fn (l &Lexer) pos() Span {
	return Span{
		offset: l.byte_off
		line:   l.line
		col:    l.col
	}
}

fn (mut l Lexer) advance() rune {
	ch := l.runes[l.i]
	l.i++
	l.byte_off += rune_byte_len(ch)
	if ch == `\n` {
		l.line++
		l.col = 1
	} else {
		l.col++
	}
	return ch
}

fn (mut l Lexer) advance_to_byte(target int) {
	for l.i < l.n && l.byte_off < target {
		l.advance()
	}
}

fn (mut l Lexer) error(span Span, msg string) {
	if l.errors.len > max_errors {
		return
	}
	snippet := if span.line >= 1 && span.line <= l.lines.len {
		l.lines[span.line - 1]
	} else {
		''
	}
	if l.errors.len == max_errors {
		l.errors << CompileError{
			path:     l.filename
			span:     span
			category: .limit
			message:  'too many lexical errors (max ${max_errors})'
			snippet:  snippet
		}
		return
	}
	l.errors << CompileError{
		path:     l.filename
		span:     span
		category: .lexical
		message:  msg
		snippet:  snippet
	}
}

fn is_number_start(l &Lexer, idx int) bool {
	ch := l.peek_at(idx)
	if is_digit(ch) {
		return true
	}
	if ch == `.` {
		if l.peek_at(idx + 1) == `.` {
			return false
		}
		return is_digit(l.peek_at(idx + 1))
	}
	if ch == `+` || ch == `-` {
		nc := l.peek_at(idx + 1)
		if is_digit(nc) {
			return true
		}
		if nc == `.` && l.peek_at(idx + 2) != `.` {
			return is_digit(l.peek_at(idx + 2))
		}
	}
	return false
}

fn (mut l Lexer) tokenize() []Token {
	for {
		pre_ws_start := l.byte_off
		for l.i < l.n && is_ws(l.runes[l.i]) {
			l.advance()
		}
		pre_ws_str := l.src_slice(pre_ws_start, l.byte_off)
		if l.i >= l.n {
			l.tokens << Token{
				kind:   .eof
				pre_ws: pre_ws_str
				span:   l.pos()
			}
			break
		}
		ch := l.runes[l.i]
		mut tok := Token{}
		if ch == `/` && l.peek(1) == `*` {
			tok = l.scan_comment(pre_ws_str)
		} else if ch == `/` && l.peek(1) == `/` {
			// `//` comments are silent: they never reach the AST or output.
			l.skip_line_comment()
			continue
		} else if ch == `"` || ch == `'` {
			tok = l.scan_string(pre_ws_str)
		} else if ch == rune(96) {
			tok = l.scan_raw(pre_ws_str)
		} else if ch == `#` && l.peek(1) == `{` {
			tok = l.scan_interp(pre_ws_str)
		} else if ch == `#` {
			tok = l.scan_hash(pre_ws_str)
		} else if ch == `.` && l.peek(1) == `.` {
			tok = l.scan_dots(pre_ws_str)
		} else if ch == `\\` {
			tok = l.scan_escape(pre_ws_str)
		} else if is_number_start(l, l.i) {
			tok = l.scan_number(pre_ws_str)
		} else if is_ident_start(ch) {
			tok = l.scan_ident_or_url(pre_ws_str)
		} else {
			tok = l.scan_punct(pre_ws_str)
		}
		l.tokens << tok
	}
	return l.tokens
}

fn (mut l Lexer) skip_line_comment() {
	start := l.pos()
	start_off := l.byte_off
	l.advance() // '/'
	l.advance() // '/'
	for l.i < l.n && l.runes[l.i] != `\n` {
		l.advance()
	}
	if l.keep_line_comments {
		l.line_comments << LineComment{
			line: start.line
			text: l.src_slice(start_off, l.byte_off)
		}
	}
}

fn (mut l Lexer) scan_comment(pre_ws string) Token {
	start := l.pos()
	l.advance() // '/'
	l.advance() // '*'
	mut terminated := false
	for l.i < l.n {
		if l.runes[l.i] == `*` && l.peek(1) == `/` {
			l.advance()
			l.advance()
			terminated = true
			break
		}
		l.advance()
	}
	if !terminated {
		l.error(start, 'unclosed comment')
	}
	return Token{
		kind:   .comment
		text:   l.src_slice(start.offset, l.byte_off)
		pre_ws: pre_ws
		span:   start
	}
}

fn (l &Lexer) cache_key(inner string, span Span) string {
	return '${l.filename}\x00${span.offset}\x00${inner}'
}

fn (l &Lexer) token_payload(inner string, span Span) &TokenPayload {
	return &TokenPayload{
		inner:      inner
		inner_span: span
		cache_key:  l.cache_key(inner, span)
	}
}

fn (mut l Lexer) scan_string(pre_ws string) Token {
	start := l.pos()
	q := l.runes[l.i]
	l.advance()
	inner_start := l.pos()
	rel_start := l.byte_off - l.base_off
	scan := scan_quoted(l.src, rel_start, u8(q), true)
	target := l.base_off + scan.end
	mut inner_end := target
	if scan.newline >= 0 {
		l.advance_to_byte(target)
		l.error(l.pos(), 'unescaped newline in string')
		inner_end = l.byte_off
	} else {
		l.advance_to_byte(target)
		if scan.closed {
			inner_end = target - 1
		} else {
			l.error(start, 'unclosed string')
			inner_end = l.byte_off
		}
	}
	return Token{
		kind:    .str_lit
		text:    l.src_slice(start.offset, l.byte_off)
		pre_ws:  pre_ws
		span:    start
		payload: l.token_payload(l.src_slice(inner_start.offset, inner_end), inner_start)
	}
}

fn (mut l Lexer) scan_raw(pre_ws string) Token {
	start := l.pos()
	l.advance() // backtick
	inner_start := l.pos()
	rel_start := l.byte_off - l.base_off
	scan := scan_raw(l.src, rel_start)
	target := l.base_off + scan.end
	l.advance_to_byte(target)
	mut inner_end := target
	if scan.closed {
		inner_end = target - 1
	} else {
		l.error(start, 'unclosed raw text')
		inner_end = l.byte_off
	}
	return Token{
		kind:    .raw_lit
		text:    l.src_slice(start.offset, l.byte_off)
		pre_ws:  pre_ws
		span:    start
		payload: l.token_payload(l.src_slice(inner_start.offset, inner_end), inner_start)
	}
}

fn (mut l Lexer) scan_interp(pre_ws string) Token {
	start := l.pos()
	l.advance() // '#'
	l.advance() // '{'
	inner_start := l.pos()
	rel_start := l.byte_off - l.base_off
	scan := scan_interpolation(l.src, rel_start)
	target := l.base_off + scan.end
	l.advance_to_byte(target)
	mut inner_end := target
	if scan.closed {
		inner_end = target - 1
	} else {
		l.error(start, 'unclosed interpolation')
		inner_end = l.byte_off
	}
	return Token{
		kind:    .interp
		text:    l.src_slice(start.offset, l.byte_off)
		pre_ws:  pre_ws
		span:    start
		payload: l.token_payload(l.src_slice(inner_start.offset, inner_end), inner_start)
	}
}

fn (mut l Lexer) scan_url(pre_ws string, start Span) Token {
	l.advance() // '('
	inner_start := l.pos()
	mut inner_end := l.byte_off
	mut depth := 1
	mut terminated := false
	for l.i < l.n {
		ch := l.runes[l.i]
		if ch == `"` || ch == `'` || ch == rune(96) {
			q := ch
			l.advance()
			rel := l.byte_off - l.base_off
			scan := scan_quoted(l.src, rel, u8(q), false)
			l.advance_to_byte(l.base_off + scan.end)
			continue
		}
		if ch == `#` && l.peek(1) == `{` {
			l.advance()
			l.advance()
			rel := l.byte_off - l.base_off
			scan := scan_interpolation(l.src, rel)
			l.advance_to_byte(l.base_off + scan.end)
			continue
		}
		if ch == `\\` {
			rel := l.byte_off - l.base_off
			l.advance_to_byte(l.base_off + scan_escape(l.src, rel))
			continue
		}
		if ch == `(` {
			depth++
			l.advance()
			continue
		}
		if ch == `)` {
			depth--
			if depth == 0 {
				inner_end = l.byte_off
				l.advance()
				terminated = true
				break
			}
			l.advance()
			continue
		}
		l.advance()
	}
	if !terminated {
		l.error(start, 'unclosed url(')
		inner_end = l.byte_off
	}
	return Token{
		kind:    .url
		text:    l.src_slice(start.offset, l.byte_off)
		pre_ws:  pre_ws
		span:    start
		payload: l.token_payload(l.src_slice(inner_start.offset, inner_end), inner_start)
	}
}

fn (mut l Lexer) scan_ident_or_url(pre_ws string) Token {
	start := l.pos()
	for l.i < l.n && is_ident_char(l.runes[l.i]) {
		l.advance()
	}
	ident := l.src_slice(start.offset, l.byte_off)
	if ident.to_lower() == 'url' && l.i < l.n && l.runes[l.i] == `(` {
		return l.scan_url(pre_ws, start)
	}
	return Token{
		kind:   .ident
		text:   ident
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_hash(pre_ws string) Token {
	start := l.pos()
	l.advance() // '#'
	if l.i < l.n && is_hash_char(l.runes[l.i]) {
		for l.i < l.n && is_hash_char(l.runes[l.i]) {
			l.advance()
		}
		return Token{
			kind:   .hash
			text:   l.src_slice(start.offset, l.byte_off)
			pre_ws: pre_ws
			span:   start
		}
	}
	return Token{
		kind:   .punct
		text:   '#'
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_dots(pre_ws string) Token {
	start := l.pos()
	l.advance()
	l.advance()
	return Token{
		kind:   .dots
		text:   '..'
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_escape(pre_ws string) Token {
	start := l.pos()
	l.advance() // '\\'
	if l.i < l.n && l.runes[l.i] == `#` && l.peek(1) == `{` {
		l.advance()
		l.advance()
		rel := l.byte_off - l.base_off
		scan := scan_interpolation(l.src, rel)
		l.advance_to_byte(l.base_off + scan.end)
	} else if l.i < l.n {
		l.advance()
	}
	return Token{
		kind:   .escape
		text:   l.src_slice(start.offset, l.byte_off)
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_number(pre_ws string) Token {
	start := l.pos()
	if l.runes[l.i] == `+` || l.runes[l.i] == `-` {
		l.advance()
	}
	for l.i < l.n && is_digit(l.runes[l.i]) {
		l.advance()
	}
	if l.i < l.n && l.runes[l.i] == `.` && is_digit(l.peek(1)) {
		l.advance()
		for l.i < l.n && is_digit(l.runes[l.i]) {
			l.advance()
		}
	}
	if l.i < l.n && (l.runes[l.i] == `e` || l.runes[l.i] == `E`) {
		mut j := l.i + 1
		if j < l.n && (l.runes[j] == `+` || l.runes[j] == `-`) {
			j++
		}
		if j < l.n && is_digit(l.runes[j]) {
			l.advance()
			if l.i < l.n && (l.runes[l.i] == `+` || l.runes[l.i] == `-`) {
				l.advance()
			}
			for l.i < l.n && is_digit(l.runes[l.i]) {
				l.advance()
			}
		}
	}
	if l.i < l.n && l.runes[l.i] == `%` {
		l.advance()
	} else if l.i < l.n && is_ident_start(l.runes[l.i]) {
		for l.i < l.n && is_unit_char(l.runes[l.i]) {
			l.advance()
		}
	}
	return Token{
		kind:   .number
		text:   l.src_slice(start.offset, l.byte_off)
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_punct(pre_ws string) Token {
	start := l.pos()
	l.advance()
	return Token{
		kind:   .punct
		text:   l.src_slice(start.offset, l.byte_off)
		pre_ws: pre_ws
		span:   start
	}
}
