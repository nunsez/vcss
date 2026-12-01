module vcss

// This file owns the CSS Syntax Level 3 tokenizer and the component-value
// parser. It is a syntax-preserving layer: it never interprets property
// grammar, it keeps every byte of the input, and it round-trips unknown or
// future constructs untouched. Comments and whitespace are preserved tokens,
// so serialization is exact.

// CssParseError is one structural error found while tokenizing or parsing.
pub struct CssParseError {
pub:
	start int
	msg   string
}

// CssParseResult is a parsed component-value tree plus every structural error.
pub struct CssParseResult {
pub:
	tree   CssTree
	errors []CssParseError
}

// CssFragmentMode selects how a fragment is read. `physical` is real CSS text,
// where a backslash is a CSS escape. `logical` is already-decoded text, where
// a backslash is literal and `#{...}` markers are opaque.
enum CssFragmentMode {
	physical
	logical
}

struct CssToken {
	kind  CssTokenKind
	start int
	end   int
}

fn css_is_ws(b u8) bool {
	return b == ` ` || b == `\t` || b == `\n` || b == `\r` || b == u8(0x0c)
}

fn css_is_digit(b u8) bool {
	return b >= `0` && b <= `9`
}

fn css_is_hex(b u8) bool {
	return css_is_digit(b) || (b >= `a` && b <= `f`) || (b >= `A` && b <= `F`)
}

// css_is_name_start follows the CSS Syntax name-start code point: a letter,
// an underscore or any non-ASCII code point.
fn css_is_name_start(b u8) bool {
	return (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || b == `_` || b >= 0x80
}

fn css_is_name(b u8) bool {
	return css_is_name_start(b) || css_is_digit(b) || b == `-`
}

fn css_valid_escape(src string, i int, escapes bool) bool {
	if !escapes || i + 1 >= src.len || src[i] != `\\` {
		return false
	}
	return src[i + 1] != `\n` && src[i + 1] != `\r`
}

fn css_would_start_ident(src string, i int, escapes bool) bool {
	if i >= src.len {
		return false
	}
	c := src[i]
	if c == `-` {
		if i + 1 >= src.len {
			return false
		}
		n := src[i + 1]
		return css_is_name_start(n) || n == `-` || css_valid_escape(src, i + 1, escapes)
	}
	if css_is_name_start(c) {
		return true
	}
	return css_valid_escape(src, i, escapes)
}

fn css_would_start_number(src string, i int) bool {
	if i >= src.len {
		return false
	}
	c := src[i]
	if c == `+` || c == `-` {
		if i + 1 < src.len && css_is_digit(src[i + 1]) {
			return true
		}
		return i + 2 < src.len && src[i + 1] == `.` && css_is_digit(src[i + 2])
	}
	if c == `.` {
		return i + 1 < src.len && css_is_digit(src[i + 1])
	}
	return css_is_digit(c)
}

// css_consume_escape returns the index after a CSS escape that starts at `i`.
fn css_consume_escape(src string, i int) int {
	if i + 1 >= src.len {
		return src.len
	}
	j := i + 1
	if css_is_hex(src[j]) {
		mut k := j
		mut count := 0
		for k < src.len && count < 6 && css_is_hex(src[k]) {
			k++
			count++
		}
		if k < src.len && css_is_ws(src[k]) {
			if src[k] == `\r` && k + 1 < src.len && src[k + 1] == `\n` {
				k += 2
			} else {
				k++
			}
		}
		return k
	}
	if src[j] == `\r` && j + 1 < src.len && src[j + 1] == `\n` {
		return j + 2
	}
	return j + rune_len_at(src, j)
}

fn css_consume_name(src string, i int, escapes bool) int {
	mut j := i
	for j < src.len {
		if css_is_name(src[j]) {
			j++
			continue
		}
		if src[j] == `\\` && j + 2 < src.len && src[j + 1] == `#` && src[j + 2] == `{` {
			// An escaped interpolation is a separate literal unit, not part of
			// the name.
			break
		}
		if src[j] == `\\` && css_valid_escape(src, j, escapes) {
			j = css_consume_escape(src, j)
			continue
		}
		break
	}
	return j
}

fn css_consume_number(src string, i int) int {
	mut j := i
	if j < src.len && (src[j] == `+` || src[j] == `-`) {
		j++
	}
	for j < src.len && css_is_digit(src[j]) {
		j++
	}
	if j + 1 < src.len && src[j] == `.` && css_is_digit(src[j + 1]) {
		j++
		for j < src.len && css_is_digit(src[j]) {
			j++
		}
	}
	if j < src.len && (src[j] == `e` || src[j] == `E`) {
		mut k := j + 1
		if k < src.len && (src[k] == `+` || src[k] == `-`) {
			k++
		}
		if k < src.len && css_is_digit(src[k]) {
			j = k
			for j < src.len && css_is_digit(src[j]) {
				j++
			}
		}
	}
	return j
}

// css_consume_string returns the index after the string and whether it closed
// before a newline or end of input. Strings always honour escapes: a backslash
// hides the following code point, even in logical mode.
fn css_consume_string(src string, i int, quote u8) (int, bool) {
	mut j := i + 1
	for j < src.len {
		c := src[j]
		if c == `\\` {
			j = css_consume_escape(src, j)
			continue
		}
		if c == quote {
			return j + 1, true
		}
		if c == `\n` || c == `\r` || c == u8(0x0c) {
			return j, false
		}
		j++
	}
	return j, false
}

// css_consume_url consumes an unquoted url() body. `i` points after `(`. It
// always stops at the matching `)`, so the input round-trips even when the
// body is a bad-url token.
fn css_consume_url(src string, i int, escapes bool) (int, bool) {
	mut j := i
	for j < src.len && css_is_ws(src[j]) {
		j++
	}
	mut bad := false
	for j < src.len {
		c := src[j]
		if c == `)` {
			return j + 1, bad
		}
		if c == `\\` && css_valid_escape(src, j, escapes) {
			j = css_consume_escape(src, j)
			continue
		}
		if c == `"` || c == `'` || c == `(` || c < 0x20 {
			bad = true
			j++
			continue
		}
		if css_is_ws(c) {
			// Trailing whitespace before `)` is allowed; anything after it is
			// a bad-url token.
			mut k := j
			for k < src.len && css_is_ws(src[k]) {
				k++
			}
			if k < src.len && src[k] == `)` {
				return k + 1, bad
			}
			bad = true
			j = k
			continue
		}
		j++
	}
	return j, true
}

fn css_consume_ident_like(src string, i int, escapes bool) (CssToken, int) {
	start := i
	end := css_consume_name(src, i, escapes)
	if end < src.len && src[end] == `(` {
		name := src[start..end]
		if name.to_lower() == 'url' {
			mut k := end + 1
			for k < src.len && css_is_ws(src[k]) {
				k++
			}
			if k < src.len && (src[k] == `"` || src[k] == `'`) {
				return CssToken{
					kind:  .function
					start: start
					end:   end + 1
				}, end + 1
			}
			body_end, bad := css_consume_url(src, end + 1, escapes)
			return CssToken{
				kind:  if bad { .bad_url } else { .url }
				start: start
				end:   body_end
			}, body_end
		}
		return CssToken{
			kind:  .function
			start: start
			end:   end + 1
		}, end + 1
	}
	return CssToken{
		kind:  .ident
		start: start
		end:   end
	}, end
}

fn css_consume_numeric(src string, i int, escapes bool) (CssToken, int) {
	start := i
	mut j := css_consume_number(src, i)
	if j < src.len && src[j] == `%` {
		return CssToken{
			kind:  .percentage
			start: start
			end:   j + 1
		}, j + 1
	}
	if css_would_start_ident(src, j, escapes) {
		j = css_consume_name(src, j, escapes)
		return CssToken{
			kind:  .dimension
			start: start
			end:   j
		}, j
	}
	return CssToken{
		kind:  .number
		start: start
		end:   j
	}, j
}

// css_tokenize splits src into syntax-preserving tokens. Every byte of src
// belongs to exactly one token, so the component-value tree can reconstruct
// the input exactly.
fn css_tokenize(src string, mode CssFragmentMode) ([]CssToken, []CssParseError) {
	escapes := mode == .physical
	mut toks := []CssToken{}
	mut errors := []CssParseError{}
	mut i := 0
	for i < src.len {
		c := src[i]
		if css_is_ws(c) {
			start := i
			for i < src.len && css_is_ws(src[i]) {
				i++
			}
			toks << CssToken{
				kind:  .whitespace
				start: start
				end:   i
			}
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			start := i
			mut j := i + 2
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
				j = src.len
				errors << CssParseError{
					start: start
					msg:   'unclosed comment'
				}
			}
			toks << CssToken{
				kind:  .comment
				start: start
				end:   j
			}
			i = j
			continue
		}
		if c == `"` || c == `'` {
			start := i
			end, closed := css_consume_string(src, i, c)
			if !closed {
				errors << CssParseError{
					start: start
					msg:   'unclosed string'
				}
			}
			toks << CssToken{
				kind:  if closed { .string } else { .bad_string }
				start: start
				end:   end
			}
			i = end
			continue
		}
		if c == `\\` && i + 2 < src.len && src[i + 1] == `#` && src[i + 2] == `{` {
			// An escaped interpolation is a literal unit: its braces are not
			// CSS structure.
			start := i
			scan := scan_interpolation(src, i + 3)
			i = if scan.closed { scan.end } else { src.len }
			toks << CssToken{
				kind:  .delim
				start: start
				end:   i
			}
			continue
		}
		if mode == .logical && c == `#` && i + 1 < src.len && src[i + 1] == `{` {
			// In logical text a remaining `#{...}` came from an escaped
			// interpolation. It is literal, not CSS structure.
			start := i
			scan := scan_interpolation(src, i + 2)
			i = if scan.closed { scan.end } else { src.len }
			toks << CssToken{
				kind:  .delim
				start: start
				end:   i
			}
			continue
		}
		if c == `#` {
			start := i
			if i + 1 < src.len
				&& (css_is_name(src[i + 1]) || css_valid_escape(src, i + 1, escapes)) {
				i++
				i = css_consume_name(src, i, escapes)
				toks << CssToken{
					kind:  .hash
					start: start
					end:   i
				}
			} else {
				i++
				toks << CssToken{
					kind:  .delim
					start: start
					end:   i
				}
			}
			continue
		}
		if c == `(` || c == `)` || c == `[` || c == `]` || c == `{` || c == `}` {
			kind := match c {
				`(` { CssTokenKind.lparen }
				`)` { .rparen }
				`[` { .lbracket }
				`]` { .rbracket }
				`{` { .lbrace }
				else { .rbrace }
			}
			toks << CssToken{
				kind:  kind
				start: i
				end:   i + 1
			}
			i++
			continue
		}
		if c == `,` || c == `:` || c == `;` {
			kind := match c {
				`,` { CssTokenKind.comma }
				`:` { .colon }
				else { .semicolon }
			}
			toks << CssToken{
				kind:  kind
				start: i
				end:   i + 1
			}
			i++
			continue
		}
		if c == `<` && i + 4 <= src.len && src[i..i + 4] == '<!--' {
			toks << CssToken{
				kind:  .cdo
				start: i
				end:   i + 4
			}
			i += 4
			continue
		}
		if c == `-` && i + 3 <= src.len && src[i..i + 3] == '-->' {
			toks << CssToken{
				kind:  .cdc
				start: i
				end:   i + 3
			}
			i += 3
			continue
		}
		if c == `@` {
			start := i
			if css_would_start_ident(src, i + 1, escapes) {
				i++
				i = css_consume_name(src, i, escapes)
				toks << CssToken{
					kind:  .at_keyword
					start: start
					end:   i
				}
			} else {
				i++
				toks << CssToken{
					kind:  .delim
					start: start
					end:   i
				}
			}
			continue
		}
		if c == `\\` && css_valid_escape(src, i, escapes) {
			tok, next := css_consume_ident_like(src, i, escapes)
			toks << tok
			i = next
			continue
		}
		if css_would_start_number(src, i) {
			tok, next := css_consume_numeric(src, i, escapes)
			toks << tok
			i = next
			continue
		}
		if css_would_start_ident(src, i, escapes) {
			tok, next := css_consume_ident_like(src, i, escapes)
			toks << tok
			i = next
			continue
		}
		// A delimiter is one code point.
		start := i
		i += rune_len_at(src, i)
		toks << CssToken{
			kind:  .delim
			start: start
			end:   i
		}
	}
	return toks, errors
}

struct CvParser {
mut:
	src    string
	toks   []CssToken
	i      int
	tree   CssTree
	errors []CssParseError
}

fn (mut p CvParser) add_preserved(t CssToken) i32 {
	return p.tree.add_node(CvNode{
		kind:       .preserved_token
		token_kind: t.kind
		text:       p.src[t.start..t.end]
		pos:        CssPos{
			start: t.start
			end:   t.end
		}
	})
}

fn (mut p CvParser) parse_list(until CssTokenKind, depth int) []i32 {
	mut ids := []i32{}
	for p.i < p.toks.len {
		if p.toks[p.i].kind == until {
			break
		}
		id := p.parse_component(depth)
		if id != css_empty_node {
			ids << id
		}
	}
	return ids
}

fn (mut p CvParser) parse_component(depth int) i32 {
	t := p.toks[p.i]
	if depth >= max_css_component_depth {
		p.errors << CssParseError{
			start: t.start
			msg:   'CSS component values are nested too deeply'
		}
		p.i++
		return p.add_preserved(t)
	}
	if t.kind == .lbrace || t.kind == .lbracket || t.kind == .lparen {
		close := match t.kind {
			.lbrace { CssTokenKind.rbrace }
			.lbracket { .rbracket }
			else { .rparen }
		}
		p.i++
		children := p.parse_list(close, depth + 1)
		mut end := t.end
		mut flags := u8(0)
		if p.i < p.toks.len && p.toks[p.i].kind == close {
			end = p.toks[p.i].end
			p.i++
		} else {
			flags |= cv_flag_unclosed
			p.errors << CssParseError{
				start: t.start
				msg:   'unclosed CSS block'
			}
		}
		start := p.tree.add_children(children)
		return p.tree.add_node(CvNode{
			kind:           .simple_block
			token_kind:     t.kind
			text:           p.src[t.start..t.end]
			children_start: start
			children_count: i32(children.len)
			flags:          flags
			pos:            CssPos{
				start: t.start
				end:   end
			}
		})
	}
	if t.kind == .function {
		p.i++
		children := p.parse_list(.rparen, depth + 1)
		mut end := t.end
		mut flags := u8(0)
		if p.i < p.toks.len && p.toks[p.i].kind == .rparen {
			end = p.toks[p.i].end
			p.i++
		} else {
			flags |= cv_flag_unclosed
			p.errors << CssParseError{
				start: t.start
				msg:   'unclosed CSS function'
			}
		}
		start := p.tree.add_children(children)
		return p.tree.add_node(CvNode{
			kind:           .function
			token_kind:     .function
			text:           p.src[t.start..t.end]
			children_start: start
			children_count: i32(children.len)
			flags:          flags
			pos:            CssPos{
				start: t.start
				end:   end
			}
		})
	}
	p.i++
	return p.add_preserved(t)
}

fn parse_css_mode(src string, mode CssFragmentMode) CssParseResult {
	toks, mut errors := css_tokenize(src, mode)
	mut p := CvParser{
		src:  src
		toks: toks
		tree: CssTree{
			src: src
		}
	}
	root := p.parse_list(.eof, 0)
	p.tree.root_start = p.tree.add_children(root)
	p.tree.root_count = i32(root.len)
	errors << p.errors
	return CssParseResult{
		tree:   p.tree
		errors: errors
	}
}

// parse_css parses CSS text into a syntax-preserving component-value tree.
// Structural errors are reported but never stop the parse, so the tree always
// covers the whole input.
pub fn parse_css(src string) CssParseResult {
	return parse_css_mode(src, .physical)
}

// css_fragment_breaks reports whether a parsed fragment would break out of the
// CSS context it is substituted into: a top-level semicolon, an unmatched
// closing delimiter, or a brace block.
fn css_fragment_breaks(tree &CssTree) bool {
	return css_node_list_breaks(tree, tree.root_start, tree.root_count)
}

fn css_node_list_breaks(tree &CssTree, start i32, count i32) bool {
	if count <= 0 || start < 0 {
		return false
	}
	first := int(start)
	if first >= tree.children.len {
		return false
	}
	mut last := first + int(count)
	if last > tree.children.len {
		last = tree.children.len
	}
	for i in first .. last {
		id := tree.children[i]
		if id < 0 || int(id) >= tree.nodes.len {
			continue
		}
		n := tree.nodes[int(id)]
		match n.kind {
			.preserved_token {
				if n.token_kind == .semicolon || n.token_kind == .rbrace
					|| n.token_kind == .rbracket || n.token_kind == .rparen {
					return true
				}
			}
			.simple_block {
				if n.text == '{' {
					return true
				}
				if css_node_list_breaks(tree, n.children_start, n.children_count) {
					return true
				}
			}
			.function {
				if css_node_list_breaks(tree, n.children_start, n.children_count) {
					return true
				}
			}
			else {}
		}
	}
	return false
}

fn css_has_odd_trailing_backslash(text string) bool {
	mut count := 0
	mut i := text.len
	for i > 0 && text[i - 1] == `\\` {
		count++
		i--
	}
	return count % 2 == 1
}

// validate_css_fragment checks that a substituted value cannot break out of
// the surrounding CSS structure. It is the tree-based replacement for the
// hand-written structure scanners.
fn validate_css_fragment(text string, mode CssFragmentMode) ?string {
	res := parse_css_mode(text, mode)
	if res.errors.len > 0 {
		for e in res.errors {
			if e.msg == 'unclosed comment' {
				return 'interpolated value contains an unclosed comment'
			}
		}
		return 'interpolated value breaks the surrounding structure'
	}
	if css_fragment_breaks(res.tree) {
		return 'interpolated value breaks the surrounding structure'
	}
	if css_has_odd_trailing_backslash(text) {
		return 'interpolated value ends with a backslash'
	}
	return none
}
