module vcss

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

fn new_lexer(src string, filename string, base_off int, base_line int, base_col int, lines []string) Lexer {
	r := src.runes()
	mut offs := []int{cap: r.len + 1}
	mut b := base_off
	for ch in r {
		offs << b
		b += ch.str().len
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
		mut pre_ws := ''
		for l.i < l.n && is_ws(l.runes[l.i]) {
			pre_ws += l.advance().str()
		}
		if l.i >= l.n {
			l.tokens << Token{
				kind:   .eof
				pre_ws: pre_ws
				span:   l.pos()
			}
			break
		}
		ch := l.runes[l.i]
		mut tok := Token{}
		if ch == `/` && l.peek(1) == `*` {
			tok = l.scan_comment(pre_ws)
		} else if ch == `"` || ch == `'` {
			tok = l.scan_string(pre_ws)
		} else if ch == `#` && l.peek(1) == `{` {
			tok = l.scan_interp(pre_ws)
		} else if ch == `#` {
			tok = l.scan_hash(pre_ws)
		} else if ch == `.` && l.peek(1) == `.` {
			tok = l.scan_dots(pre_ws)
		} else if ch == `\\` {
			tok = l.scan_escape(pre_ws)
		} else if is_number_start(l, l.i) {
			tok = l.scan_number(pre_ws)
		} else if is_ident_start(ch) {
			tok = l.scan_ident_or_url(pre_ws)
		} else {
			tok = l.scan_punct(pre_ws)
		}
		l.tokens << tok
	}
	return l.tokens
}

fn (mut l Lexer) scan_comment(pre_ws string) Token {
	start := l.pos()
	mut text := ''
	text += l.advance().str() // '/'
	text += l.advance().str() // '*'
	mut terminated := false
	for l.i < l.n {
		if l.runes[l.i] == `*` && l.peek(1) == `/` {
			text += l.advance().str()
			text += l.advance().str()
			terminated = true
			break
		}
		text += l.advance().str()
	}
	if !terminated {
		l.error(start, 'unclosed comment')
	}
	return Token{
		kind:   .comment
		text:   text
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_string(pre_ws string) Token {
	start := l.pos()
	q := l.runes[l.i]
	l.advance()
	inner_start := l.pos()
	mut inner := ''
	mut terminated := false
	for l.i < l.n {
		ch := l.runes[l.i]
		if ch == `\n` {
			l.error(l.pos(), 'unescaped newline in string')
			break
		}
		if ch == `\\` {
			inner += l.advance().str()
			if l.i < l.n {
				inner += l.advance().str()
			}
			continue
		}
		if ch == q {
			l.advance()
			terminated = true
			break
		}
		inner += l.advance().str()
	}
	if !terminated && l.i >= l.n {
		l.error(start, 'unclosed string')
	}
	text := q.str() + inner + if terminated { q.str() } else { '' }
	return Token{
		kind:       .str_lit
		text:       text
		pre_ws:     pre_ws
		span:       start
		inner:      inner
		inner_span: inner_start
	}
}

fn (mut l Lexer) scan_interp(pre_ws string) Token {
	start := l.pos()
	l.advance() // '#'
	l.advance() // '{'
	inner_start := l.pos()
	mut inner := ''
	mut depth := 1
	mut terminated := false
	for l.i < l.n {
		ch := l.runes[l.i]
		if ch == `"` || ch == `'` {
			q := ch
			inner += l.advance().str()
			for l.i < l.n {
				c := l.runes[l.i]
				if c == `\\` {
					inner += l.advance().str()
					if l.i < l.n {
						inner += l.advance().str()
					}
					continue
				}
				inner += l.advance().str()
				if c == q {
					break
				}
			}
			continue
		}
		if ch == `/` && l.peek(1) == `*` {
			inner += l.advance().str()
			inner += l.advance().str()
			for l.i < l.n {
				if l.runes[l.i] == `*` && l.peek(1) == `/` {
					inner += l.advance().str()
					inner += l.advance().str()
					break
				}
				inner += l.advance().str()
			}
			continue
		}
		if ch == `\\` {
			inner += l.advance().str()
			if l.i < l.n {
				inner += l.advance().str()
			}
			continue
		}
		if ch == `{` {
			depth++
			inner += l.advance().str()
			continue
		}
		if ch == `}` {
			depth--
			if depth == 0 {
				l.advance()
				terminated = true
				break
			}
			inner += l.advance().str()
			continue
		}
		inner += l.advance().str()
	}
	if !terminated {
		l.error(start, 'unclosed interpolation')
	}
	text := '#{' + inner + if terminated { '}' } else { '' }
	return Token{
		kind:       .interp
		text:       text
		pre_ws:     pre_ws
		span:       start
		inner:      inner
		inner_span: inner_start
	}
}

fn (mut l Lexer) scan_url(pre_ws string, start Span) Token {
	l.advance() // '('
	inner_start := l.pos()
	mut inner := ''
	mut depth := 1
	mut terminated := false
	for l.i < l.n {
		ch := l.runes[l.i]
		if ch == `"` || ch == `'` {
			q := ch
			inner += l.advance().str()
			for l.i < l.n {
				c := l.runes[l.i]
				if c == `\\` {
					inner += l.advance().str()
					if l.i < l.n {
						inner += l.advance().str()
					}
					continue
				}
				inner += l.advance().str()
				if c == q {
					break
				}
			}
			continue
		}
		if ch == `\\` {
			inner += l.advance().str()
			if l.i < l.n {
				inner += l.advance().str()
			}
			continue
		}
		if ch == `(` {
			depth++
			inner += l.advance().str()
			continue
		}
		if ch == `)` {
			depth--
			if depth == 0 {
				l.advance()
				terminated = true
				break
			}
			inner += l.advance().str()
			continue
		}
		inner += l.advance().str()
	}
	if !terminated {
		l.error(start, 'unclosed url(')
	}
	text := 'url(' + inner + if terminated { ')' } else { '' }
	return Token{
		kind:       .url
		text:       text
		pre_ws:     pre_ws
		span:       start
		inner:      inner
		inner_span: inner_start
	}
}

fn (mut l Lexer) scan_ident_or_url(pre_ws string) Token {
	start := l.pos()
	mut s := ''
	for l.i < l.n && is_ident_char(l.runes[l.i]) {
		s += l.advance().str()
	}
	if s.to_lower() == 'url' && l.i < l.n && l.runes[l.i] == `(` {
		return l.scan_url(pre_ws, start)
	}
	return Token{
		kind:   .ident
		text:   s
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_hash(pre_ws string) Token {
	start := l.pos()
	l.advance() // '#'
	if l.i < l.n && is_hash_char(l.runes[l.i]) {
		mut text := '#'
		for l.i < l.n && is_hash_char(l.runes[l.i]) {
			text += l.advance().str()
		}
		return Token{
			kind:   .hash
			text:   text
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
	mut text := '\\'
	l.advance() // '\'
	if l.i >= l.n {
		return Token{
			kind:   .escape
			text:   text
			pre_ws: pre_ws
			span:   start
		}
	}
	if l.runes[l.i] == `#` && l.peek(1) == `{` {
		text += l.advance().str()
		text += l.advance().str()
		mut depth := 1
		for l.i < l.n {
			ch := l.runes[l.i]
			if ch == `\\` {
				text += l.advance().str()
				if l.i < l.n {
					text += l.advance().str()
				}
				continue
			}
			if ch == `{` {
				depth++
			}
			if ch == `}` {
				depth--
				text += l.advance().str()
				if depth == 0 {
					break
				}
				continue
			}
			text += l.advance().str()
		}
	} else {
		text += l.advance().str()
	}
	return Token{
		kind:   .escape
		text:   text
		pre_ws: pre_ws
		span:   start
	}
}

fn (mut l Lexer) scan_number(pre_ws string) Token {
	start := l.pos()
	mut num := ''
	if l.runes[l.i] == `+` || l.runes[l.i] == `-` {
		num += l.advance().str()
	}
	for l.i < l.n && is_digit(l.runes[l.i]) {
		num += l.advance().str()
	}
	if l.i < l.n && l.runes[l.i] == `.` && is_digit(l.peek(1)) {
		num += l.advance().str()
		for l.i < l.n && is_digit(l.runes[l.i]) {
			num += l.advance().str()
		}
	}
	mut unit := ''
	if l.i < l.n && l.runes[l.i] == `%` {
		unit = '%'
		l.advance()
	} else if l.i < l.n && is_ident_start(l.runes[l.i]) {
		for l.i < l.n && is_unit_char(l.runes[l.i]) {
			unit += l.advance().str()
		}
	}
	return Token{
		kind:      .number
		text:      num + unit
		pre_ws:    pre_ws
		span:      start
		num_value: num.f64()
		num_unit:  unit.to_lower()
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
