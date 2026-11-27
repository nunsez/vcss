module vcss

import strings

struct Lexer {
mut:
	runes    []rune
	offs     []int
	lines    []string
	filename string
	i        int
	n        int
	line     int
	col      int
	tokens   []Token
	errors   []CompileError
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

fn (mut l Lexer) advance_to(mut b strings.Builder) rune {
	ch := l.advance()
	b.write_rune(ch)
	return ch
}

fn new_lexer(src string, filename string, base_off int, base_line int, base_col int, lines []string) Lexer {
	r := src.runes()
	mut offs := []int{cap: r.len + 1}
	mut b := base_off
	for ch in r {
		offs << b
		b += rune_byte_len(ch)
	}
	offs << b
	return Lexer{
		runes:    r
		offs:     offs
		lines:    lines
		filename: filename
		n:        r.len
		line:     base_line
		col:      base_col
	}
}

fn is_ws(ch rune) bool {
	return ch == ` ` || ch == `\t` || ch == `\n` || ch == `\r`
}

fn is_digit(ch rune) bool {
	return ch >= `0` && ch <= `9`
}

fn is_ident_start(ch rune) bool {
	return (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || ch == `_` || ch == `-`
}

fn is_ident_char(ch rune) bool {
	return is_ident_start(ch) || is_digit(ch)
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
		offset: l.offs[l.i]
		line:   l.line
		col:    l.col
	}
}

fn (mut l Lexer) advance() rune {
	ch := l.runes[l.i]
	l.i++
	if ch == `\n` {
		l.line++
		l.col = 1
	} else {
		l.col++
	}
	return ch
}

fn (mut l Lexer) error(span Span, msg string) {
	snippet := if span.line >= 1 && span.line <= l.lines.len {
		l.lines[span.line - 1]
	} else {
		''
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
		mut pre_ws := strings.new_builder(8)
		for l.i < l.n && is_ws(l.runes[l.i]) {
			pre_ws.write_rune(l.advance())
		}
		if l.i >= l.n {
			l.tokens << Token{
				kind:   .eof
				pre_ws: pre_ws.str()
				span:   l.pos()
			}
			break
		}
		ch := l.runes[l.i]
		pre_ws_str := pre_ws.str()
		mut tok := Token{}
		if ch == `/` && l.peek(1) == `*` {
			tok = l.scan_comment(pre_ws_str)
		} else if ch == `"` || ch == `'` {
			tok = l.scan_string(pre_ws_str)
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

fn (mut l Lexer) scan_comment(pre_ws string) Token {
	start := l.pos()
	mut text := strings.new_builder(16)
	l.advance_to(mut text) // '/'
	l.advance_to(mut text) // '*'
	mut terminated := false
	for l.i < l.n {
		if l.runes[l.i] == `*` && l.peek(1) == `/` {
			l.advance_to(mut text)
			l.advance_to(mut text)
			terminated = true
			break
		}
		l.advance_to(mut text)
	}
	if !terminated {
		l.error(start, 'unclosed comment')
	}
	return Token{
		kind:   .comment
		text:   text.str()
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_string(pre_ws string) Token {
	start := l.pos()
	q := l.runes[l.i]
	l.advance()
	inner_start := l.pos()
	mut inner := strings.new_builder(16)
	mut terminated := false
	for l.i < l.n {
		ch := l.runes[l.i]
		if ch == `\n` {
			l.error(l.pos(), 'unescaped newline in string')
			break
		}
		if ch == `\\` {
			l.advance_to(mut inner)
			if l.i < l.n {
				l.advance_to(mut inner)
			}
			continue
		}
		if ch == q {
			l.advance()
			terminated = true
			break
		}
		l.advance_to(mut inner)
	}
	if !terminated && l.i >= l.n {
		l.error(start, 'unclosed string')
	}
	inner_str := inner.str()
	text := q.str() + inner_str + if terminated { q.str() } else { '' }
	return Token{
		kind:       .str_lit
		text:       text
		pre_ws:     pre_ws
		span:       start
		inner:      inner_str
		inner_span: inner_start
	}
}

fn (mut l Lexer) scan_interp(pre_ws string) Token {
	start := l.pos()
	l.advance() // '#'
	l.advance() // '{'
	inner_start := l.pos()
	mut inner := strings.new_builder(16)
	mut depth := 1
	mut terminated := false
	for l.i < l.n {
		ch := l.runes[l.i]
		if ch == `"` || ch == `'` {
			q := ch
			l.advance_to(mut inner)
			for l.i < l.n {
				c := l.runes[l.i]
				if c == `\\` {
					l.advance_to(mut inner)
					if l.i < l.n {
						l.advance_to(mut inner)
					}
					continue
				}
				l.advance_to(mut inner)
				if c == q {
					break
				}
			}
			continue
		}
		if ch == `/` && l.peek(1) == `*` {
			l.advance_to(mut inner)
			l.advance_to(mut inner)
			for l.i < l.n {
				if l.runes[l.i] == `*` && l.peek(1) == `/` {
					l.advance_to(mut inner)
					l.advance_to(mut inner)
					break
				}
				l.advance_to(mut inner)
			}
			continue
		}
		if ch == `\\` {
			l.advance_to(mut inner)
			if l.i < l.n {
				l.advance_to(mut inner)
			}
			continue
		}
		if ch == `{` {
			depth++
			l.advance_to(mut inner)
			continue
		}
		if ch == `}` {
			depth--
			if depth == 0 {
				l.advance()
				terminated = true
				break
			}
			l.advance_to(mut inner)
			continue
		}
		l.advance_to(mut inner)
	}
	if !terminated {
		l.error(start, 'unclosed interpolation')
	}
	inner_str := inner.str()
	text := '#{' + inner_str + if terminated { '}' } else { '' }
	return Token{
		kind:       .interp
		text:       text
		pre_ws:     pre_ws
		span:       start
		inner:      inner_str
		inner_span: inner_start
	}
}

fn (mut l Lexer) scan_url(pre_ws string, start Span) Token {
	l.advance() // '('
	inner_start := l.pos()
	mut inner := strings.new_builder(16)
	mut depth := 1
	mut terminated := false
	for l.i < l.n {
		ch := l.runes[l.i]
		if ch == `"` || ch == `'` {
			q := ch
			l.advance_to(mut inner)
			for l.i < l.n {
				c := l.runes[l.i]
				if c == `\\` {
					l.advance_to(mut inner)
					if l.i < l.n {
						l.advance_to(mut inner)
					}
					continue
				}
				l.advance_to(mut inner)
				if c == q {
					break
				}
			}
			continue
		}
		if ch == `\\` {
			l.advance_to(mut inner)
			if l.i < l.n {
				l.advance_to(mut inner)
			}
			continue
		}
		if ch == `(` {
			depth++
			l.advance_to(mut inner)
			continue
		}
		if ch == `)` {
			depth--
			if depth == 0 {
				l.advance()
				terminated = true
				break
			}
			l.advance_to(mut inner)
			continue
		}
		l.advance_to(mut inner)
	}
	if !terminated {
		l.error(start, 'unclosed url(')
	}
	inner_str := inner.str()
	text := 'url(' + inner_str + if terminated { ')' } else { '' }
	return Token{
		kind:       .url
		text:       text
		pre_ws:     pre_ws
		span:       start
		inner:      inner_str
		inner_span: inner_start
	}
}

fn (mut l Lexer) scan_ident_or_url(pre_ws string) Token {
	start := l.pos()
	mut s := strings.new_builder(16)
	for l.i < l.n && is_ident_char(l.runes[l.i]) {
		l.advance_to(mut s)
	}
	ident := s.str()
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
		mut text := strings.new_builder(16)
		text.write_rune(`#`)
		for l.i < l.n && is_hash_char(l.runes[l.i]) {
			l.advance_to(mut text)
		}
		return Token{
			kind:   .hash
			text:   text.str()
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
	mut text := strings.new_builder(16)
	text.write_rune(`\\`)
	l.advance() // '\'
	if l.i >= l.n {
		return Token{
			kind:   .escape
			text:   text.str()
			pre_ws: pre_ws
			span:   start
		}
	}
	if l.runes[l.i] == `#` && l.peek(1) == `{` {
		l.advance_to(mut text)
		l.advance_to(mut text)
		mut depth := 1
		for l.i < l.n {
			ch := l.runes[l.i]
			if ch == `\\` {
				l.advance_to(mut text)
				if l.i < l.n {
					l.advance_to(mut text)
				}
				continue
			}
			if ch == `{` {
				depth++
			}
			if ch == `}` {
				depth--
				l.advance_to(mut text)
				if depth == 0 {
					break
				}
				continue
			}
			l.advance_to(mut text)
		}
	} else {
		l.advance_to(mut text)
	}
	return Token{
		kind:   .escape
		text:   text.str()
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_number(pre_ws string) Token {
	start := l.pos()
	mut num := strings.new_builder(8)
	if l.runes[l.i] == `+` || l.runes[l.i] == `-` {
		l.advance_to(mut num)
	}
	for l.i < l.n && is_digit(l.runes[l.i]) {
		l.advance_to(mut num)
	}
	if l.i < l.n && l.runes[l.i] == `.` && is_digit(l.peek(1)) {
		l.advance_to(mut num)
		for l.i < l.n && is_digit(l.runes[l.i]) {
			l.advance_to(mut num)
		}
	}
	mut unit := strings.new_builder(4)
	if l.i < l.n && l.runes[l.i] == `%` {
		unit.write_rune(`%`)
		l.advance()
	} else if l.i < l.n && is_ident_start(l.runes[l.i]) {
		for l.i < l.n && is_unit_char(l.runes[l.i]) {
			l.advance_to(mut unit)
		}
	}
	num_str := num.str()
	unit_str := unit.str()
	return Token{
		kind:      .number
		text:      num_str + unit_str
		pre_ws:    pre_ws
		span:      start
		num_value: num_str.f64()
		num_unit:  unit_str.to_lower()
	}
}

fn (mut l Lexer) scan_punct(pre_ws string) Token {
	start := l.pos()
	text := l.advance().str()
	return Token{
		kind:   .punct
		text:   text
		pre_ws: pre_ws
		span:   start
	}
}
