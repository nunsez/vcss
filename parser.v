module vcss

import strings

struct Parser {
mut:
	tokens             []Token
	i                  int
	filename           string
	lines              []string
	errors             []CompileError
	block_depth        int
	expr_depth         int
	cond_depth         int
	aborted            bool
	collect_statements bool
	statements         []SourceStatement
}

// limit_error records the first hard-limit violation and stops parsing.
// Continuing after a limit would recurse past the allowed depth.
fn (mut p Parser) limit_error(span Span, msg string) {
	if p.aborted {
		return
	}
	p.error_cat(span, .limit, msg)
	p.aborted = true
}

fn (p &Parser) peek() Token {
	return p.tokens[p.i]
}

fn (p &Parser) peek_ahead(k int) Token {
	idx := p.i + k
	if idx < p.tokens.len {
		return p.tokens[idx]
	}
	return p.tokens[p.tokens.len - 1]
}

fn (mut p Parser) advance() Token {
	t := p.tokens[p.i]
	if p.i < p.tokens.len - 1 {
		p.i++
	}
	return t
}

fn (mut p Parser) error(span Span, msg string) {
	p.error_cat(span, .parse, msg)
}

fn (mut p Parser) error_cat(span Span, cat ErrCategory, msg string) {
	if p.aborted {
		return
	}
	if p.errors.len > max_errors {
		return
	}
	snippet := if span.line >= 1 && span.line <= p.lines.len {
		p.lines[span.line - 1]
	} else {
		''
	}
	if p.errors.len == max_errors {
		p.errors << CompileError{
			path:     p.filename
			span:     span
			category: .limit
			message:  'too many parse errors (max ${max_errors})'
			snippet:  snippet
		}
		p.aborted = true
		return
	}
	p.errors << CompileError{
		path:     p.filename
		span:     span
		category: cat
		message:  msg
		snippet:  snippet
	}
}

// max_suggestion_runes bounds the value echoed in a diagnostic hint so a long
// value cannot flood the message.
const max_suggestion_runes = 40

// is_css_text_token reports whether t can only be CSS text in an expression
// position: a bare word, number, hash, string, url, interpolation or one of
// the punctuation marks that start CSS text. A lone `!` is not included: it is
// reported as a flag problem, while `!important` is CSS text.
fn is_css_text_token(t Token) bool {
	match t.kind {
		.ident, .number, .hash, .str_lit, .url, .interp, .escape {
			return true
		}
		.punct {
			return t.text == '-' || t.text == '#' || t.text == '%' || t.text == '+'
				|| t.text == '*' || t.text == '/'
		}
		else {
			return false
		}
	}
}

// expr_source_text rebuilds the source of the tokens in [start_idx, end_idx)
// so a diagnostic can echo the value that has to be quoted.
fn (p &Parser) expr_source_text(start_idx int, end_idx int) string {
	mut end := end_idx
	if end > p.tokens.len {
		end = p.tokens.len
	}
	if start_idx < 0 || start_idx >= end {
		return ''
	}
	mut b := SuggestionBuilder{}
	for i in start_idx .. end {
		t := p.tokens[i]
		if i > start_idx {
			b.append(t.pre_ws)
		}
		b.append(t.text)
		if b.truncated {
			break
		}
	}
	mut out := b.b.str().trim_space()
	if b.truncated {
		out += '…'
	}
	return out
}

// SuggestionBuilder appends text with CSS whitespace collapsed. It stops after
// max_suggestion_runes written runes so a pathological expression cannot
// allocate a huge diagnostic.
struct SuggestionBuilder {
mut:
	b          strings.Builder
	prev_space bool
	written    int
	truncated  bool
}

fn (mut s SuggestionBuilder) append(text string) {
	for r in text.runes() {
		c := if r == `\n` || r == `\r` || r == `\t` { ` ` } else { r }
		if c == ` ` {
			if !s.prev_space && s.written > 0 {
				if s.written >= max_suggestion_runes {
					s.truncated = true
					return
				}
				s.b.write_string(' ')
				s.written++
			}
			s.prev_space = true
			continue
		}
		s.prev_space = false
		if s.written >= max_suggestion_runes {
			s.truncated = true
			return
		}
		s.b.write_rune(c)
		s.written++
	}
}

// css_text_hint builds the message for CSS text found where an expression was
// expected, quoting the value so the fix is obvious. Outer quotes of an
// already-quoted value are dropped: the fix is to move the rest inside them.
fn css_text_hint(value string) string {
	base := 'CSS text is not allowed in an expression position'
	mut text := value
	if text.len >= 2 && (text[0] == `"` || text[0] == `'`) && text[text.len - 1] == text[0] {
		text = text[1..text.len - 1]
	}
	if text == '' {
		return base + '; write it as a quoted string'
	}
	if text.contains('"') && !text.contains("'") {
		return base + '; write it as a quoted string: ' + "'" + text + "'"
	}
	escaped := text.replace('"', '\\"')
	return base + '; write it as a quoted string: "' + escaped + '"'
}

// skip_to_delims advances up to the next top-level delimiter without consuming
// it. Parentheses and brackets are tracked so a nested call keeps its commas.
// A top-level `@` also stops recovery: it starts the next statement, and
// swallowing it would turn one missing semicolon into a bogus error inside a
// later at-rule.
fn (mut p Parser) skip_to_delims(delims []string) {
	mut paren := 0
	mut brack := 0
	for {
		if p.aborted {
			return
		}
		t := p.peek()
		if t.kind == .eof {
			return
		}
		if t.kind == .punct {
			if t.text == '(' {
				paren++
				p.advance()
				continue
			}
			if t.text == ')' && paren > 0 {
				paren--
				p.advance()
				continue
			}
			if t.text == '[' {
				brack++
				p.advance()
				continue
			}
			if t.text == ']' && brack > 0 {
				brack--
				p.advance()
				continue
			}
			if paren == 0 && brack == 0 {
				if t.text == '}' || t.text == '@' {
					return
				}
				for d in delims {
					if t.text == d {
						return
					}
				}
			}
		}
		p.advance()
	}
}

// css_text_error_text reports CSS text that is already known to sit where an
// expression was expected, using an explicit suggestion instead of the source
// range. It does not consume tokens: callers either recover with
// skip_to_delims or keep parsing a flag.
fn (mut p Parser) css_text_error_text(value string) {
	p.error_cat(p.peek().span, .parse, css_text_hint(value))
}

// important_suggestion builds the fix for `!important` written after a value:
// move the flag inside the quoted string instead of quoting the quotes. The
// expression range excludes `!ident`, so `1 !global !important` suggests
// `"1 !important"` rather than echoing the unsupported token.
fn (p &Parser) important_suggestion(start_idx int, end_idx int) string {
	if end_idx == start_idx + 1 {
		t := p.tokens[start_idx]
		if t.kind == .str_lit && t.text.len >= 2 {
			quote := t.text[0..1]
			return quote + t.inner() + ' !important' + quote
		}
	}
	return p.expr_source_text(start_idx, end_idx) + ' !important'
}

// css_text_in_expr reports the CSS text left where an expression was expected
// and skips to the next delimiter, so one mistake yields one diagnostic. The
// arithmetic case keeps its own wording, and a string literal right after a
// string is the same-line continuation mistake, not CSS text.
fn (mut p Parser) css_text_in_expr(start_idx int, delims []string) bool {
	t := p.peek()
	if !p.starts_css_text() {
		return false
	}
	if is_arith_token(t) {
		p.skip_to_delims(delims)
		p.error_cat(t.span, .unsupported,
			'arithmetic is only allowed in expressions; use calc() for CSS values')
		return true
	}
	if t.kind == .str_lit && p.tokens[start_idx].kind == .str_lit {
		p.skip_to_delims(delims)
		p.error_cat(t.span, .parse,
			'a string literal continues a value only when it starts on a new line')
		return true
	}
	mut value := ''
	if p.bang_important() {
		value = p.important_suggestion(start_idx, p.i)
	}
	p.skip_to_delims(delims)
	if value == '' {
		value = p.expr_source_text(start_idx, p.i)
	}
	p.error_cat(t.span, .parse, css_text_hint(value))
	return true
}

// starts_css_text reports whether the current token starts CSS text that was
// left where an expression was expected. `!important` counts as CSS text,
// while a lone `!` is a flag problem and keeps its own diagnostic.
fn (p &Parser) starts_css_text() bool {
	if p.bang_important() {
		return true
	}
	return is_css_text_token(p.peek())
}

// bang_important reports whether the tokens at the current position spell
// `!important`, which is CSS text rather than a variable flag.
fn (p &Parser) bang_important() bool {
	return p.peek().kind == .punct && p.peek().text == '!'
		&& p.peek_ahead(1).kind == .ident && p.peek_ahead(1).text == 'important'
}

// is_cond_joiner reports whether the next token joins condition clauses, so it
// is not CSS text left over from a value.
fn (p &Parser) is_cond_joiner() bool {
	t := p.peek()
	return t.kind == .ident && (t.text == 'and' || t.text == 'or')
}

fn (mut p Parser) expect_punct(text string) bool {
	t := p.peek()
	if t.kind == .punct && t.text == text {
		p.advance()
		return true
	}
	p.error(t.span, 'expected "${text}"')
	return false
}

fn (mut p Parser) expect_ident() string {
	t := p.peek()
	if t.kind == .ident {
		p.advance()
		return t.text
	}
	p.error(t.span, 'expected identifier')
	return ''
}

fn is_arith_token(t Token) bool {
	if t.kind == .punct && (t.text == '*' || t.text == '/' || t.text == '%' || t.text == '+') {
		return true
	}
	if t.kind == .ident && (t.text == '-' || t.text == '+') {
		return true
	}
	if t.kind == .number && (t.text.starts_with('-') || t.text.starts_with('+')) {
		return true
	}
	return false
}

fn (mut p Parser) consume_semicolon() {
	p.skip_comments()
	t := p.peek()
	if t.kind == .punct && t.text == ';' {
		p.advance()
		return
	}
	if t.kind == .eof {
		return
	}
	if t.kind == .punct && t.text == '}' {
		return
	}
	if is_arith_token(t) {
		p.error_cat(t.span, .unsupported,
			'arithmetic is only allowed in expressions; use calc() for CSS values')
	} else {
		p.error(t.span, 'expected ";"')
	}
	p.skip_to_delims([';'])
	if p.peek().kind == .punct && p.peek().text == ';' {
		p.advance()
	}
}

fn (mut p Parser) skip_comments() {
	for p.peek().kind == .comment {
		p.advance()
	}
}

fn (mut p Parser) parse_items(in_block bool) []Node {
	mut nodes := []Node{}
	for {
		if p.aborted {
			break
		}
		t := p.peek()
		if t.kind == .eof {
			if in_block {
				p.error(t.span, 'unexpected end of file, expected "}"')
			}
			break
		}
		if t.kind == .punct && t.text == '}' {
			if in_block {
				p.advance()
				break
			}
			p.error(t.span, 'unexpected "}"')
			p.advance()
			continue
		}
		if t.kind == .comment {
			p.advance()
			node := Node(CommentNode{
				span: t.span
				text: t.text
			})
			p.record_statement(node, t.span.offset + t.text.len, true)
			nodes << node
			continue
		}
		start_idx := p.i
		if t.kind == .punct && t.text == '$' {
			node := Node(p.parse_var_decl())
			p.record_statement(node, p.statement_end(start_idx), p.statement_closed(start_idx))
			nodes << node
			continue
		}
		if t.kind == .punct && t.text == '@' {
			at_nodes := p.parse_at()
			for j, node in at_nodes {
				end := if j + 1 < at_nodes.len {
					at_nodes[j + 1].span.offset
				} else {
					p.statement_end(start_idx)
				}
				p.record_statement(node, end, p.statement_closed(start_idx))
			}
			nodes << at_nodes
			continue
		}
		node := Node(p.parse_prelude_item())
		p.record_statement(node, p.statement_end(start_idx), p.statement_closed(start_idx))
		nodes << node
	}
	return nodes
}

// statement_end returns the exclusive byte offset of the statement that started
// at start_idx. A statement terminated by `;` or `}` ends after that token;
// an incomplete one extends to the next token, so a cursor at the end of an
// unfinished construct still belongs to it.
fn (p &Parser) statement_end(start_idx int) int {
	if p.i <= start_idx {
		return p.peek().span.offset
	}
	last := p.tokens[p.i - 1]
	end := last.span.offset + last.text.len
	if last.kind == .punct && (last.text == ';' || last.text == '}') {
		return end
	}
	return p.peek().span.offset
}

// statement_closed reports whether the statement that started at start_idx
// ended with its terminator instead of running into the next token.
fn (p &Parser) statement_closed(start_idx int) bool {
	if p.i <= start_idx {
		return false
	}
	last := p.tokens[p.i - 1]
	return last.kind == .punct && (last.text == ';' || last.text == '}')
}

// record_statement adds the tooling statement range for one parsed node. The
// parser is the source of truth for the ranges: incomplete statements still
// produce a node, so completion never has to re-scan the source.
fn (mut p Parser) record_statement(node Node, end int, closed bool) {
	if !p.collect_statements {
		return
	}
	match node {
		CommentNode {
			p.add_statement(SourceStatement{
				kind:         .comment
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   end
				args_start:   -1
				args_end:     -1
				using_start:  -1
				using_end:    -1
			})
		}
		VarDecl {
			name_end := node.name_span.offset + node.name.len
			p.add_statement(SourceStatement{
				kind:         .variable
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   name_end
				body_start:   name_end
				body_end:     end
				name_start:   node.name_span.offset
				name_end:     name_end
				args_start:   -1
				args_end:     -1
				using_start:  -1
				using_end:    -1
				name:         node.name
			})
		}
		Declaration {
			prelude_end := fragment_last_end_offset(node.prelude)
			value_end := fragment_last_end_offset(node.value)
			header_end := if prelude_end > 0 { prelude_end } else { node.span.offset }
			p.add_statement(SourceStatement{
				kind:         .declaration
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   header_end
				body_start:   header_end
				body_end:     if value_end > 0 { value_end } else { end }
				name_start:   -1
				name_end:     -1
				args_start:   -1
				args_end:     -1
				using_start:  -1
				using_end:    -1
				name:         fragment_text_strip_first(node.prelude)
			})
		}
		Rule {
			body_start := node.body_start.offset
			body_end := if node.end_span.offset > 0 { node.end_span.offset } else { end }
			p.add_statement(SourceStatement{
				kind:         .rule
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   if body_start > 0 { body_start } else { end }
				body_start:   body_start
				body_end:     body_end
				name_start:   -1
				name_end:     -1
				args_start:   -1
				args_end:     -1
				using_start:  -1
				using_end:    -1
			})
		}
		AtRule {
			body_start := node.body_start.offset
			body_end := if node.end_span.offset > 0 { node.end_span.offset } else { end }
			p.add_statement(SourceStatement{
				kind:         .at_rule
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   if body_start > 0 { body_start } else { end }
				body_start:   body_start
				body_end:     body_end
				name_start:   node.span.offset + 1
				name_end:     node.span.offset + 1 + node.name.len
				args_start:   -1
				args_end:     -1
				using_start:  -1
				using_end:    -1
				name:         node.name
			})
		}
		MixinDir {
			name_end := node.name_span.offset + node.name.len
			body_start := node.body_start.offset
			header_end := if body_start > 0 { body_start } else { end }
			p.add_statement(SourceStatement{
				kind:         .mixin
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   header_end
				body_start:   body_start
				body_end:     if node.end_span.offset > 0 { node.end_span.offset } else { end }
				name_start:   node.name_span.offset
				name_end:     name_end
				args_start:   name_end
				args_end:     header_end
				using_start:  -1
				using_end:    -1
				name:         node.name
			})
		}
		IncludeDir {
			name_end := node.name_span.offset + node.name.len
			body_start := if node.has_content { node.content_start.offset } else { 0 }
			header_end := if node.has_content { node.content_start.offset } else { end }
			using_start := if node.using_start.offset > 0 { node.using_start.offset } else { -1 }
			using_end := if using_start >= 0 { header_end } else { -1 }
			p.add_statement(SourceStatement{
				kind:         .include
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   header_end
				body_start:   body_start
				body_end:     if node.has_content { node.content_end.offset } else { 0 }
				name_start:   node.name_span.offset
				name_end:     name_end
				args_start:   name_end
				args_end:     header_end
				using_start:  using_start
				using_end:    using_end
				name:         node.name
			})
		}
		EachDir {
			mut name_start := node.span.offset
			mut name_end := node.span.offset
			if node.dollar_spans.len > 0 {
				name_start = node.dollar_spans[0].offset
			}
			if node.name_spans.len > 0 && node.names[node.names.len - 1] != '' {
				last := node.name_spans[node.name_spans.len - 1]
				name_end = last.offset + node.names[node.names.len - 1].len
			}
			body_start := node.body_start.offset
			header_end := if body_start > 0 { body_start } else { end }
			source_start := match *node.source {
				InvalidExpr { -1 }
				else { expr_span(*node.source).offset }
			}
			p.add_statement(SourceStatement{
				kind:         .each
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   header_end
				body_start:   body_start
				body_end:     if node.end_span.offset > 0 { node.end_span.offset } else { end }
				name_start:   name_start
				name_end:     name_end
				args_start:   source_start
				args_end:     source_start
				using_start:  -1
				using_end:    -1
			})
		}
		IfDir {
			for branch in node.branches {
				body_start := branch.body_start.offset
				body_end := if branch.end_span.offset > 0 {
					branch.end_span.offset + 1
				} else {
					end
				}
				p.add_statement(SourceStatement{
					kind:         .if_branch
					closed:       branch.end_span.offset > 0
					start:        branch.span.offset
					end:          body_end
					header_start: branch.span.offset
					header_end:   if body_start > 0 { body_start } else { end }
					body_start:   body_start
					body_end:     body_end
					name_start:   -1
					name_end:     -1
					args_start:   -1
					args_end:     -1
					using_start:  -1
					using_end:    -1
				})
			}
		}
		ContentDir {
			p.add_statement(SourceStatement{
				kind:         .content
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   end
				body_start:   node.span.offset + '@content'.len
				body_end:     end
				name_start:   node.span.offset + 1
				name_end:     node.span.offset + '@content'.len
				args_start:   node.span.offset + '@content'.len
				args_end:     end
				using_start:  -1
				using_end:    -1
				name:         'content'
			})
		}
		WarnDir {
			p.add_statement(SourceStatement{
				kind:         .warn
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   end
				body_start:   node.span.offset + '@warn'.len
				body_end:     end
				name_start:   node.span.offset + 1
				name_end:     node.span.offset + '@warn'.len
				args_start:   -1
				args_end:     -1
				using_start:  -1
				using_end:    -1
				name:         'warn'
			})
		}
		ErrorDir {
			p.add_statement(SourceStatement{
				kind:         .error
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   end
				body_start:   node.span.offset + '@error'.len
				body_end:     end
				name_start:   node.span.offset + 1
				name_end:     node.span.offset + '@error'.len
				args_start:   -1
				args_end:     -1
				using_start:  -1
				using_end:    -1
				name:         'error'
			})
		}
		UseDir {
			p.add_statement(SourceStatement{
				kind:         .at_rule
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   end
				name_start:   node.span.offset + 1
				name_end:     node.span.offset + 'use'.len + 1
				args_start:   -1
				args_end:     -1
				using_start:  -1
				using_end:    -1
				name:         'use'
			})
		}
		ForwardDir {
			p.add_statement(SourceStatement{
				kind:         .at_rule
				closed:       closed
				start:        node.span.offset
				end:          end
				header_start: node.span.offset
				header_end:   end
				name_start:   node.span.offset + 1
				name_end:     node.span.offset + 'forward'.len + 1
				args_start:   -1
				args_end:     -1
				using_start:  -1
				using_end:    -1
				name:         'forward'
			})
		}
	}
}

fn (mut p Parser) add_statement(st SourceStatement) {
	p.statements << st
}

fn (mut p Parser) parse_block_items() []Node {
	p.block_depth++
	if p.block_depth > max_block_depth {
		p.limit_error(p.peek().span, 'block nesting is too deep (max ${max_block_depth})')
		p.block_depth--
		return []Node{}
	}
	body := p.parse_items(true)
	p.block_depth--
	return body
}

struct ParsedBlock {
	body  []Node
	open  Span
	close Span
}

fn (mut p Parser) parse_block() ParsedBlock {
	mut pending := []Node{}
	for p.peek().kind == .comment {
		c := p.advance()
		pending << Node(CommentNode{
			span: c.span
			text: c.text
		})
	}
	if !p.expect_punct('{') {
		return ParsedBlock{
			body: pending
		}
	}
	open := p.tokens[p.i - 1].span
	body := p.parse_block_items()
	close := if p.i > 0 && p.tokens[p.i - 1].kind == .punct && p.tokens[p.i - 1].text == '}' {
		p.tokens[p.i - 1].span
	} else {
		p.peek().span
	}
	mut out := pending
	out << body
	return ParsedBlock{
		body:  out
		open:  open
		close: close
	}
}

fn (mut p Parser) parse_var_decl() Node {
	dollar := p.advance() // '$'
	p.skip_comments()
	name_tok := p.peek()
	name := p.expect_ident()
	p.skip_comments()
	t := p.peek()
	mut is_assignment := false
	if t.kind == .punct && t.text == ':' {
		p.advance()
		p.skip_comments()
		if p.peek().kind == .punct && p.peek().text == '=' {
			p.advance()
		} else {
			p.error(t.span,
				'variable declarations use ":="; ":" is only for maps, configuration and arguments')
		}
	} else if t.kind == .punct && t.text == '=' {
		p.advance()
		is_assignment = true
	} else {
		p.error(t.span, 'expected ":=" or "=" after variable name')
	}
	p.skip_comments()
	expr := p.parse_value([';'], false, false)
	p.consume_semicolon()
	return VarDecl{
		span:          dollar.span
		name:          name
		name_span:     name_tok.span
		expr:          &expr
		is_assignment: is_assignment
	}
}

fn (mut p Parser) skip_removed_directive() {
	for p.peek().kind != .eof {
		t := p.peek()
		if t.kind == .punct && t.text == ';' {
			p.advance()
			return
		}
		if t.kind == .punct && t.text == '{' {
			p.parse_block()
			return
		}
		if t.kind == .punct && t.text == '}' {
			return
		}
		p.advance()
	}
}

fn (mut p Parser) parse_at() []Node {
	at := p.advance() // '@'
	nt := p.peek()
	if nt.kind != .ident {
		p.error(nt.span, 'expected at-rule name after "@"')
		p.consume_semicolon()
		return []Node{}
	}
	name := p.advance().text
	match name {
		'load' {
			p.error_cat(at.span, .unsupported, '@load was removed; use @use')
			p.skip_removed_directive()
			return []Node{}
		}
		'use' { return [Node(p.parse_use(at))] }
		'forward' { return [Node(p.parse_forward(at))] }
		'with' {
			p.error_cat(at.span, .unsupported, '@with was removed; use @use ... with or @mixin')
			p.skip_removed_directive()
			return []Node{}
		}
		'if' { return p.parse_if(at) }
		'else' { return p.parse_dangling_else(at) }
		'each' { return [Node(p.parse_each(at))] }
		'error' { return [Node(p.parse_error_dir(at))] }
		'warn' { return [Node(p.parse_warn_dir(at))] }
		'mixin' { return [Node(p.parse_mixin(at))] }
		'include' { return [Node(p.parse_include(at))] }
		'content' { return [Node(p.parse_content(at))] }
		'function' {
			p.error_cat(at.span, .unsupported, '@function is not supported; use @mixin or builtin functions')
			p.skip_removed_directive()
			return []Node{}
		}
		'extend' {
			p.error_cat(at.span, .unsupported, '@extend is not supported; use @mixin/@include or a utility class')
			p.skip_removed_directive()
			return []Node{}
		}
		'at-root' {
			p.error_cat(at.span, .unsupported, '@at-root is not supported; write the rule at the top level')
			p.skip_removed_directive()
			return []Node{}
		}
		'debug' {
			p.error_cat(at.span, .unsupported, '@debug is not supported; use @warn or @error')
			p.skip_removed_directive()
			return []Node{}
		}
		'while' {
			p.error_cat(at.span, .unsupported, '@while is not supported; use @each with a range')
			p.skip_removed_directive()
			return []Node{}
		}
		'for' {
			p.error_cat(at.span, .unsupported, '@for is not supported; use @each with a range')
			p.skip_removed_directive()
			return []Node{}
		}
		else { return [Node(p.parse_generic_at(at, name))] }
	}
}

fn (mut p Parser) parse_use(at Token) Node {
	p.skip_comments()
	t := p.peek()
	if t.kind != .str_lit {
		p.error(t.span, 'expected string path after @use')
		p.consume_semicolon()
		return UseDir{
			span:      at.span
			path_span: t.span
		}
	}
	p.advance()
	if has_unescaped_interp(t.inner()) {
		p.error(t.span, '@use path must be a whole string without interpolation')
	}
	mut namespace := ''
	mut namespace_span := Span{}
	mut config := []ConfigEntry{}
	mut seen_as := false
	mut seen_with := false
	for {
		p.skip_comments()
		nt := p.peek()
		if nt.kind == .ident && nt.text == 'as' {
			if seen_as {
				p.error(nt.span, 'duplicate "as" clause in @use')
			}
			seen_as = true
			p.advance()
			p.skip_comments()
			ns := p.peek()
			if ns.kind == .punct && ns.text == '*' {
				p.error(ns.span, '@use ... as * is not supported; use a namespace')
				p.advance()
				continue
			}
			if ns.kind != .ident {
				p.error(ns.span, 'expected namespace after @use ... as')
				break
			}
			namespace = p.advance().text
			namespace_span = ns.span
			continue
		}
		if nt.kind == .ident && nt.text == 'with' {
			if seen_with {
				p.error(nt.span, 'duplicate "with" clause in @use')
			}
			seen_with = true
			p.advance()
			p.skip_comments()
			config = p.parse_config_entries()
			continue
		}
		break
	}
	p.consume_semicolon()
	end_span := if p.i > 0 { p.tokens[p.i - 1].span } else { at.span }
	return UseDir{
		span:           at.span
		end_span:       end_span
		path:           t.inner()
		path_span:      t.span
		namespace:      namespace
		namespace_span: namespace_span
		config:         config
	}
}

fn (mut p Parser) parse_forward(at Token) Node {
	p.skip_comments()
	t := p.peek()
	if t.kind != .str_lit {
		p.error(t.span, 'expected string path after @forward')
		p.consume_semicolon()
		return ForwardDir{
			span:      at.span
			path_span: t.span
		}
	}
	p.advance()
	if has_unescaped_interp(t.inner()) {
		p.error(t.span, '@forward path must be a whole string without interpolation')
	}
	mut show := []ForwardName{}
	mut hide := []ForwardName{}
	mut prefix := ''
	mut config := []ConfigEntry{}
	mut seen_show := false
	mut seen_hide := false
	mut seen_as := false
	mut seen_with := false
	for {
		p.skip_comments()
		nt := p.peek()
		if nt.kind == .ident && (nt.text == 'show' || nt.text == 'hide') {
			is_show := nt.text == 'show'
			if is_show {
				if seen_show {
					p.error(nt.span, 'duplicate "show" clause in @forward')
				}
				seen_show = true
			} else {
				if seen_hide {
					p.error(nt.span, 'duplicate "hide" clause in @forward')
				}
				seen_hide = true
			}
			p.advance()
			names := p.parse_forward_names()
			if is_show {
				show = names.clone()
			} else {
				hide = names.clone()
			}
			continue
		}
		if nt.kind == .ident && nt.text == 'as' {
			if seen_as {
				p.error(nt.span, 'duplicate "as" clause in @forward')
			}
			seen_as = true
			p.advance()
			p.skip_comments()
			pt := p.peek()
			if pt.kind != .ident {
				p.error(pt.span, 'expected prefix before "*" in @forward ... as')
				break
			}
			prefix = p.advance().text
			p.skip_comments()
			if !(p.peek().kind == .punct && p.peek().text == '*') {
				p.error(p.peek().span, 'expected "*" after @forward prefix')
				break
			}
			p.advance()
			if prefix.starts_with('_') {
				p.error(pt.span, '@forward prefix must not create private names')
			}
			if !prefix.ends_with('-') {
				p.error(pt.span, '@forward prefix must end with "-" before "*"')
				prefix += '-'
			}
			continue
		}
		if nt.kind == .ident && nt.text == 'with' {
			if seen_with {
				p.error(nt.span, 'duplicate "with" clause in @forward')
			}
			seen_with = true
			p.advance()
			p.skip_comments()
			config = p.parse_config_entries()
			continue
		}
		break
	}
	p.consume_semicolon()
	end_span := if p.i > 0 { p.tokens[p.i - 1].span } else { at.span }
	return ForwardDir{
		span:      at.span
		end_span:  end_span
		path:      t.inner()
		path_span: t.span
		show:      show
		hide:      hide
		prefix:    prefix
		config:    config
	}
}

fn (mut p Parser) parse_forward_names() []ForwardName {
	mut out := []ForwardName{}
	for {
		p.skip_comments()
		t := p.peek()
		if t.kind == .eof || (t.kind == .punct && t.text == ';') {
			break
		}
		if t.kind == .ident && (t.text == 'as' || t.text == 'with' || t.text == 'show' || t.text == 'hide') {
			break
		}
		mut name := ''
		mut name_span := t.span
		mut is_var := false
		if t.kind == .punct && t.text == '$' {
			p.advance()
			p.skip_comments()
			name_tok := p.peek()
			name = p.expect_ident()
			name_span = name_tok.span
			is_var = true
		} else if t.kind == .ident {
			name_tok := p.advance()
			name = name_tok.text
			name_span = name_tok.span
		} else {
			p.error(t.span, 'expected member name in @forward show/hide')
			break
		}
		out << ForwardName{
			name:      name
			name_span: name_span
			is_var:    is_var
			span:      t.span
		}
		p.skip_comments()
		if p.peek().kind == .punct && p.peek().text == ',' {
			p.advance()
			continue
		}
		break
	}
	return out
}

fn (mut p Parser) parse_config_entries() []ConfigEntry {
	mut out := []ConfigEntry{}
	p.expect_punct('(')
	for {
		p.skip_comments()
		t := p.peek()
		if t.kind == .punct && t.text == ')' {
			p.advance()
			break
		}
		p.expect_punct('$')
		name_tok := p.peek()
		name := p.expect_ident()
		p.skip_comments()
		p.expect_punct(':')
		value := p.parse_value([',', ')', ':'], true, false)
		out << ConfigEntry{
			name:      name
			name_span: name_tok.span
			value:     value
			span:      t.span
		}
		p.skip_comments()
		if p.peek().kind == .punct && p.peek().text == ',' {
			p.advance()
			continue
		}
		if p.peek().kind == .punct && p.peek().text == ')' {
			p.advance()
			break
		}
		p.error(p.peek().span, 'expected "," or ")" in configuration')
		break
	}
	return out
}

fn (mut p Parser) parse_error_dir(at Token) Node {
	p.skip_comments()
	t := p.peek()
	if t.kind != .str_lit {
		p.error(t.span, 'expected string message after @error')
		p.consume_semicolon()
		return ErrorDir{
			span:     at.span
			segments: []StringSeg{}
			quote:    '"'
		}
	}
	p.advance()
	segs, errs := split_segments_source(t.inner(), t.inner_span(), p.filename, p.lines)
	p.errors << errs
	p.consume_semicolon()
	quote := if t.text.len > 0 { t.text[0..1] } else { '"' }
	return ErrorDir{
		span:     at.span
		segments: segs
		quote:    quote
	}
}

fn (mut p Parser) parse_warn_dir(at Token) Node {
	p.skip_comments()
	t := p.peek()
	if t.kind != .str_lit {
		p.error(t.span, 'expected string message after @warn')
		p.consume_semicolon()
		return WarnDir{
			span:     at.span
			segments: []StringSeg{}
			quote:    '"'
		}
	}
	p.advance()
	segs, errs := split_segments_source(t.inner(), t.inner_span(), p.filename, p.lines)
	p.errors << errs
	p.consume_semicolon()
	quote := if t.text.len > 0 { t.text[0..1] } else { '"' }
	return WarnDir{
		span:     at.span
		segments: segs
		quote:    quote
	}
}

fn (mut p Parser) parse_dangling_else(at Token) []Node {
	p.error(at.span, 'unexpected @else without @if')
	if p.peek().kind == .ident && p.peek().text == 'if' {
		p.advance()
		p.parse_condition()
	}
	if p.peek().kind == .punct && p.peek().text == '{' {
		p.parse_block()
	}
	return []Node{}
}

fn (mut p Parser) parse_if(at Token) []Node {
	mut branches := []IfBranch{}
	cond := p.parse_condition()
	first := p.parse_block()
	branches << IfBranch{
		span:       at.span
		cond:       cond
		body:       first.body
		body_start: first.open
		end_span:   first.close
	}
	mut extra := []Node{}
	mut saw_else := false
	for {
		if p.aborted {
			break
		}
		mut pending := []Node{}
		for p.peek().kind == .comment {
			c := p.advance()
			pending << Node(CommentNode{
				span: c.span
				text: c.text
			})
		}
		t := p.peek()
		nt := p.peek_ahead(1)
		if !(t.kind == .punct && t.text == '@' && nt.kind == .ident && nt.text == 'else') {
			extra = pending.clone()
			break
		}
		if saw_else {
			p.error(t.span, 'multiple @else for a single @if')
		}
		p.advance() // '@'
		else_tok := p.advance() // 'else'
		p.skip_comments()
		if p.peek().kind == .ident && p.peek().text == 'if' {
			if saw_else {
				// still parse the branch to recover
			}
			p.advance()
			c := p.parse_condition()
			b := p.parse_block()
			mut bb := pending
			bb << b.body
			branches << IfBranch{
				span:       else_tok.span
				cond:       c
				body:       bb
				body_start: b.open
				end_span:   b.close
			}
		} else {
			saw_else = true
			b := p.parse_block()
			mut bb := pending
			bb << b.body
			branches << IfBranch{
				span:       else_tok.span
				body:       bb
				body_start: b.open
				end_span:   b.close
			}
		}
	}
	mut result := []Node{}
	result << Node(IfDir{
		span:     at.span
		branches: branches
	})
	result << extra
	return result
}

fn (mut p Parser) parse_each(at Token) Node {
	p.skip_comments()
	dollar1 := p.peek()
	p.expect_punct('$')
	name_tok1 := p.peek()
	name1 := p.expect_ident()
	mut names := [name1]
	mut name_spans := [name_tok1.span]
	mut dollar_spans := [dollar1.span]
	p.skip_comments()
	if p.peek().kind == .punct && p.peek().text == ',' {
		p.advance()
		dollar2 := p.peek()
		p.expect_punct('$')
		name_tok2 := p.peek()
		name2 := p.expect_ident()
		if name2 == name1 {
			p.error(name_tok2.span, 'duplicate loop variable "${name2}"')
		}
		names << name2
		name_spans << name_tok2.span
		dollar_spans << dollar2.span
	}
	p.skip_comments()
	t := p.peek()
	if t.kind == .ident && t.text == 'in' {
		p.advance()
	} else {
		p.error(t.span, 'expected "in" in @each')
	}
	source_start := p.i
	source := p.parse_expr()
	p.css_text_in_expr(source_start, ['{'])
	block := p.parse_block()
	return EachDir{
		span:         at.span
		body_start:   block.open
		end_span:     block.close
		names:        names
		name_spans:   name_spans
		dollar_spans: dollar_spans
		source:       &source
		body:         block.body
	}
}

fn (mut p Parser) parse_mixin(at Token) Node {
	p.skip_comments()
	name_tok := p.peek()
	name := p.expect_ident()
	mut params := []MixinParam{}
	mut seen := map[string]bool{}
	p.skip_comments()
	if p.peek().kind == .punct && p.peek().text == '(' {
		p.advance()
		mut saw_default := false
		for {
			p.skip_comments()
			if p.peek().kind == .punct && p.peek().text == ')' {
				p.advance()
				break
			}
			dollar_tok := p.peek()
			p.expect_punct('$')
			param_tok := p.peek()
			param_name := p.expect_ident()
			if seen[param_name] {
				p.error(param_tok.span, 'duplicate mixin parameter "' + param_name + '"')
			}
			seen[param_name] = true
			p.skip_comments()
			mut has_default := false
			mut default := Expr(InvalidExpr{ span: param_tok.span })
			if p.peek().kind == .punct && p.peek().text == ':' {
				p.advance()
				default_start := p.i
				default = p.parse_expr()
				has_default = true
				saw_default = true
				p.css_text_in_expr(default_start, [',', ')'])
			} else if saw_default {
				p.error(param_tok.span,
					'required mixin parameters must come before parameters with defaults')
			}
			params << MixinParam{
				name:        param_name
				dollar_span: dollar_tok.span
				default:     default
				has_default: has_default
				span:        param_tok.span
			}
			p.skip_comments()
			if p.peek().kind == .punct && p.peek().text == ',' {
				p.advance()
				continue
			}
			if p.peek().kind == .punct && p.peek().text == ')' {
				p.advance()
				break
			}
			p.error(p.peek().span, 'expected "," or ")" in mixin parameters')
			break
		}
	}
	block := p.parse_block()
	return MixinDir{
		span:       at.span
		body_start: block.open
		end_span:   block.close
		source:     p.filename
		lines:      p.lines
		name:       name
		name_span:  name_tok.span
		params:     params
		body:       block.body
	}
}

fn (mut p Parser) parse_include(at Token) Node {
	p.skip_comments()
	name_tok := p.peek()
	mut name := p.expect_ident()
	mut namespace := ''
	mut namespace_span := Span{}
	mut name_span := name_tok.span
	p.skip_comments()
	if p.peek().kind == .punct && p.peek().text == '.' {
		p.advance()
		p.skip_comments()
		namespace = name
		namespace_span = name_tok.span
		name_tok2 := p.peek()
		name = p.expect_ident()
		name_span = name_tok2.span
		p.skip_comments()
	}
	parsed_args := p.parse_call_args('@include arguments', true, true)
	p.skip_comments()
	mut using := []string{}
	mut using_start := Span{}
	mut using_spans := []Span{}
	mut using_dollar_spans := []Span{}
	if p.peek().kind == .ident && p.peek().text == 'using' {
		using_start = p.advance().span
		p.skip_comments()
		parsed_using := p.parse_using_list()
		using = parsed_using.names
		using_spans = parsed_using.name_spans
		using_dollar_spans = parsed_using.dollar_spans
	}
	p.skip_comments()
	mut content := []Node{}
	mut has_content := false
	mut content_start := Span{}
	mut content_end := Span{}
	if p.peek().kind == .punct && p.peek().text == '{' {
		block := p.parse_block()
		content = block.body
		content_start = block.open
		content_end = block.close
		has_content = true
	} else {
		if using.len > 0 {
			p.error(p.peek().span, '@include using requires a content block')
		}
		p.consume_semicolon()
	}
	return IncludeDir{
		span:               at.span
		content_start:      content_start
		content_end:        content_end
		namespace:          namespace
		namespace_span:     namespace_span
		name:               name
		name_span:          name_span
		args:               parsed_args.values
		arg_names:          parsed_args.names
		arg_spans:          parsed_args.spans
		content:            content
		has_content:        has_content
		using_start:        using_start
		using:              using
		using_spans:        using_spans
		using_dollar_spans: using_dollar_spans
	}
}

fn (mut p Parser) parse_content(at Token) Node {
	p.skip_comments()
	parsed_args := p.parse_call_args('@content arguments', false, true)
	p.consume_semicolon()
	return ContentDir{
		span:      at.span
		args:      parsed_args.values
		arg_names: parsed_args.names
		arg_spans: parsed_args.spans
	}
}

struct ParsedCallArgs {
pub:
	values []Expr
	names  []string
	spans  []Span
}

fn (mut p Parser) parse_call_args(what string, value_args bool, allow_named bool) ParsedCallArgs {
	mut values := []Expr{}
	mut names := []string{}
	mut spans := []Span{}
	if p.peek().kind != .punct || p.peek().text != '(' {
		return ParsedCallArgs{}
	}
	p.advance()
	mut saw_named := false
	for {
		p.skip_comments()
		if p.peek().kind == .punct && p.peek().text == ')' {
			p.advance()
			break
		}
		mut arg_name := ''
		mut arg_span := Span{}
		if allow_named && p.peek().kind == .punct && p.peek().text == '$'
			&& p.peek_ahead(1).kind == .ident && p.peek_ahead(2).kind == .punct
			&& p.peek_ahead(2).text == ':' {
			p.advance() // '$'
			name_tok := p.peek()
			arg_name = p.expect_ident()
			arg_span = name_tok.span
			p.advance() // ':'
			p.skip_comments()
			saw_named = true
		} else if saw_named {
			p.error(p.peek().span, 'positional arguments must come before named arguments')
		}
		if value_args {
			values << p.parse_value([',', ')'], true, false)
		} else {
			values << p.parse_expr()
		}
		if arg_name != '' || names.len > 0 {
			if names.len == 0 {
				for _ in 0 .. values.len - 1 {
					names << ''
					spans << Span{}
				}
			}
			names << arg_name
			spans << arg_span
		}
		p.skip_comments()
		if p.peek().kind == .punct && p.peek().text == ',' {
			p.advance()
			continue
		}
		if p.peek().kind == .punct && p.peek().text == ')' {
			p.advance()
			break
		}
		p.error(p.peek().span, 'expected "," or ")" in ${what}')
		break
	}
	return ParsedCallArgs{
		values: values
		names:  names
		spans:  spans
	}
}

struct ParsedUsing {
	names        []string
	name_spans   []Span
	dollar_spans []Span
}

fn (mut p Parser) parse_using_list() ParsedUsing {
	mut names := []string{}
	mut name_spans := []Span{}
	mut dollar_spans := []Span{}
	mut seen := map[string]bool{}
	p.expect_punct('(')
	for {
		p.skip_comments()
		if p.peek().kind == .punct && p.peek().text == ')' {
			p.advance()
			break
		}
		dollar_tok := p.peek()
		p.expect_punct('$')
		t := p.peek()
		name := p.expect_ident()
		if seen[name] {
			p.error(t.span, 'duplicate content parameter "' + name + '"')
		}
		seen[name] = true
		names << name
		name_spans << t.span
		dollar_spans << dollar_tok.span
		p.skip_comments()
		if p.peek().kind == .punct && p.peek().text == ',' {
			p.advance()
			continue
		}
		if p.peek().kind == .punct && p.peek().text == ')' {
			p.advance()
			break
		}
		p.error(p.peek().span, 'expected "," or ")" in content parameters')
		break
	}
	return ParsedUsing{
		names:        names
		name_spans:   name_spans
		dollar_spans: dollar_spans
	}
}

struct PreludeScan {
	end_idx   int
	ended     string
	has_colon bool
	colon_idx int
}

// scan_prelude consumes a statement prelude up to a top-level block, semicolon
// or closing brace. custom_props enables CSS custom-property brace tracking.
// stop_at_rule ends the prelude before a top-level `@`, so a selector cannot
// swallow a following at-rule; at-rule preludes pass false.
fn (mut p Parser) scan_prelude(custom_props bool, eof_msg string, stop_at_rule bool) PreludeScan {
	first := p.peek()
	start_i := p.i
	mut depth_paren := 0
	mut depth_brack := 0
	mut depth_brace := 0
	mut is_custom := custom_props && first.kind == .ident && first.text.starts_with('--')
	mut has_colon := false
	mut colon_idx := -1
	mut ended := ''
	for {
		if p.aborted {
			break
		}
		t := p.peek()
		if t.kind == .eof {
			if eof_msg != '' {
				p.error(t.span, eof_msg)
			}
			ended = 'eof'
			break
		}
		if t.kind == .punct {
			if stop_at_rule && t.text == '@' && p.i > start_i && depth_paren == 0
				&& depth_brack == 0 && depth_brace == 0 && !(is_custom && has_colon) {
				ended = 'at'
				break
			}
			match t.text {
				'(' {
					depth_paren++
					p.advance()
				}
				')' {
					if depth_paren > 0 {
						depth_paren--
					}
					p.advance()
				}
				'[' {
					depth_brack++
					p.advance()
				}
				']' {
					if depth_brack > 0 {
						depth_brack--
					}
					p.advance()
				}
				':' {
					if depth_paren == 0 && depth_brack == 0 && depth_brace == 0 {
						has_colon = true
						if colon_idx < 0 {
							colon_idx = p.i
						}
					}
					p.advance()
				}
				'{' {
					if is_custom && has_colon {
						depth_brace++
						p.advance()
					} else if depth_paren == 0 && depth_brack == 0 && depth_brace == 0 {
						p.advance()
						ended = 'block'
						break
					} else {
						p.advance()
					}
				}
				'}' {
					if depth_brace > 0 {
						depth_brace--
						p.advance()
					} else if depth_paren == 0 && depth_brack == 0 {
						ended = 'rbrace'
						break
					} else {
						p.advance()
					}
				}
				';' {
					if depth_paren == 0 && depth_brack == 0 && depth_brace == 0 {
						p.advance()
						ended = 'semi'
						break
					}
					p.advance()
				}
				else {
					p.advance()
				}
			}
		} else {
			p.advance()
		}
	}
	end_idx := if ended == 'block' || ended == 'semi' { p.i - 1 } else { p.i }
	return PreludeScan{
		end_idx:   end_idx
		ended:     ended
		has_colon: has_colon
		colon_idx: colon_idx
	}
}

fn (mut p Parser) parse_generic_at(at Token, name string) Node {
	start_idx := p.i
	scan := p.scan_prelude(false, 'unexpected end of file in at-rule', false)
	// p.tokens is immutable while parsing and fragment_from_tokens copies the
	// text it needs, so the slice does not need an implicit defensive clone.
	prelude_tokens := unsafe { p.tokens[start_idx..scan.end_idx] }
	prelude := fragment_from_tokens(prelude_tokens, p.filename)
	if scan.ended == 'block' {
		body_start := p.tokens[p.i - 1].span
		body := p.parse_block_items()
		end_span := p.tokens[p.i - 1].span
		return AtRule{
			span:       at.span
			body_start: body_start
			end_span:   end_span
			name:       name
			prelude:    prelude
			has_body:   true
			body:       body
		}
	}
	return AtRule{
		span:     at.span
		name:     name
		prelude:  prelude
		has_body: false
	}
}

fn (mut p Parser) parse_prelude_item() Node {
	first := p.peek()
	start_idx := p.i
	scan := p.scan_prelude(true, '', true)
	prelude_tokens := unsafe { p.tokens[start_idx..scan.end_idx] }
	if scan.ended == 'block' {
		p.check_rule_prelude(prelude_tokens)
		prelude := fragment_from_tokens(prelude_tokens, p.filename)
		if prelude_tokens.len == 0 {
			p.error(first.span, 'expected selector before "{"')
		}
		body_start := p.tokens[p.i - 1].span
		body := p.parse_block_items()
		end_span := p.tokens[p.i - 1].span
		close_line := if p.i > 0 { p.tokens[p.i - 1].span.line } else { first.span.line }
		return Rule{
			span:       first.span
			body_start: body_start
			end_span:   end_span
			layout:     Layout{
				mode: if first.span.line == close_line { .inline } else { .multiline }
			}
			prelude:    prelude
			body:       body
		}
	}
	if (scan.ended == 'rbrace' || scan.ended == 'at') && !scan.has_colon {
		p.error(first.span, 'rule without body')
		return Rule{
			span:    first.span
			prelude: fragment_from_tokens(prelude_tokens, p.filename)
			body:    []Node{}
		}
	}
	colon_idx := if scan.colon_idx >= 0 { scan.colon_idx - start_idx } else { -1 }
	if colon_idx < 0 {
		p.error(first.span, 'expected ":" in declaration')
		return Declaration{
			span:    first.span
			prelude: fragment_from_tokens(prelude_tokens, p.filename)
			value:   fragment_from_tokens([]Token{}, p.filename)
		}
	}
	return Declaration{
		span:    first.span
		prelude: fragment_from_tokens(prelude_tokens[..colon_idx], p.filename)
		value:   fragment_from_tokens(prelude_tokens[colon_idx + 1..], p.filename)
	}
}

// check_rule_prelude rejects Sass constructs that would otherwise be emitted
// as invalid CSS: `%placeholder` selectors and nested property blocks
// (`font: { ... }`). Keyframe selectors such as `0%` are numbers, not `%`
// tokens, so they are unaffected.
fn (mut p Parser) check_rule_prelude(tokens []Token) {
	mut depth := 0
	mut part_start := true
	mut last_sig := -1
	for i, t in tokens {
		if t.kind == .comment {
			continue
		}
		last_sig = i
		if part_start && depth == 0 && t.kind == .punct && t.text == '%' {
			if next := next_significant_token(tokens, i + 1) {
				if tokens[next].kind == .ident {
					p.error_cat(t.span, .unsupported,
						'placeholders are not supported; use @mixin/@include or a utility class')
				}
			}
		}
		if t.kind == .punct {
			match t.text {
				'(', '[' {
					depth++
					part_start = false
				}
				')', ']' {
					if depth > 0 {
						depth--
					}
					part_start = false
				}
				',' {
					part_start = depth == 0
				}
				else {
					part_start = false
				}
			}
		} else {
			part_start = false
		}
	}
	if last_sig >= 0 && tokens[last_sig].kind == .punct && tokens[last_sig].text == ':' {
		p.error_cat(tokens[last_sig].span, .unsupported,
			'nested property blocks are not supported; write the full property name')
	}
}

fn next_significant_token(tokens []Token, start int) ?int {
	mut i := start
	for i < tokens.len {
		if tokens[i].kind != .comment {
			return i
		}
		i++
	}
	return none
}

fn token_number(t Token) (f64, string) {
	text := t.text
	mut i := 0
	if text.len > 0 && (text[0] == `+` || text[0] == `-`) {
		i++
	}
	for i < text.len && is_digit(rune(text[i])) {
		i++
	}
	if i < text.len && text[i] == `.` {
		i++
		for i < text.len && is_digit(rune(text[i])) {
			i++
		}
	}
	if i < text.len && (text[i] == `e` || text[i] == `E`) {
		mut j := i + 1
		if j < text.len && (text[j] == `+` || text[j] == `-`) {
			j++
		}
		if j < text.len && is_digit(rune(text[j])) {
			i = j + 1
			for i < text.len && is_digit(rune(text[i])) {
				i++
			}
		}
	}
	return text[..i].f64(), text[i..].to_lower()
}

fn arith_op(t Token) string {
	if t.kind == .punct && (t.text == '+' || t.text == '-' || t.text == '*' || t.text == '/' || t.text == '%') {
		return t.text
	}
	if t.kind == .ident && (t.text == '+' || t.text == '-') {
		return t.text
	}
	return ''
}

fn can_start_primary(t Token) bool {
	match t.kind {
		.number, .str_lit, .raw_lit, .ident, .hash, .interp { return true }
		.punct { return t.text == '$' || t.text == '[' || t.text == '-' }
		else { return false }
	}
}

fn (p &Parser) at_value_end(delims []string, comma_is_delim bool) bool {
	t := p.peek()
	if t.kind == .eof {
		return true
	}
	if t.kind == .punct {
		if t.text == ';' || t.text == ')' || t.text == ']' || t.text == '}' {
			return true
		}
		if comma_is_delim && t.text == ',' {
			return true
		}
		for d in delims {
			if t.text == d {
				return true
			}
		}
		if t.text == '!' && !p.bang_important() {
			return true
		}
	}
	return false
}

// scan_value_end returns the index of the first token that is not part of the
// value. It does not consume anything.
fn (mut p Parser) scan_value_end(delims []string, comma_is_delim bool) int {
	mut i := p.i
	mut paren := 0
	mut brack := 0
	mut brace := 0
	for i < p.tokens.len {
		t := p.tokens[i]
		if t.kind == .eof {
			return i
		}
		if t.kind == .punct {
			match t.text {
				'(' {
					paren++
				}
				')' {
					if paren > 0 {
						paren--
					} else if brack == 0 && brace == 0 {
						return i
					}
				}
				'[' {
					brack++
				}
				']' {
					if brack > 0 {
						brack--
					} else if paren == 0 && brace == 0 {
						return i
					}
				}
				'{' {
					brace++
				}
				'}' {
					if brace > 0 {
						brace--
					} else if paren == 0 && brack == 0 {
						return i
					}
				}
				';' {
					if paren == 0 && brack == 0 && brace == 0 {
						return i
					}
				}
				',' {
					if comma_is_delim && paren == 0 && brack == 0 && brace == 0 {
						return i
					}
				}
				'!' {
					if paren == 0 && brack == 0 && brace == 0 {
						nt := if i + 1 < p.tokens.len { p.tokens[i + 1] } else { t }
						if !(nt.kind == .ident && nt.text == 'important') {
							return i
						}
					}
				}
				'@' {
					// A top-level `@` at the start of a line starts the next
					// statement: without this, a value missing its `;` swallows a
					// following at-rule. A same-line `@` stays part of the value.
					if paren == 0 && brack == 0 && brace == 0 && t.pre_ws.contains('\n') {
						return i
					}
				}
				else {
					if paren == 0 && brack == 0 && brace == 0 {
						for d in delims {
							if t.text == d {
								return i
							}
						}
					}
				}
			}
		}
		i++
	}
	return i
}

fn (mut p Parser) parse_css_value(delims []string, comma_is_delim bool) Expr {
	p.skip_comments()
	start := p.i
	end := p.scan_value_end(delims, comma_is_delim)
	mut last_literal := false
	mut i := start
	for i < end {
		t := p.tokens[i]
		if t.kind == .comment {
			i++
			continue
		}
		if t.kind == .str_lit || t.kind == .raw_lit {
			if last_literal {
				p.error(t.span,
					'string literals cannot be concatenated; use a single raw literal with a newline')
			}
			last_literal = true
			i++
			continue
		}
		last_literal = false
		if t.kind == .punct && t.text == '$' && i + 1 < end && p.tokens[i + 1].kind == .ident
			&& p.tokens[i + 1].pre_ws == '' {
			name := p.tokens[i + 1].text
			mut ns := ''
			if i >= 2 && t.pre_ws == '' && p.tokens[i - 1].kind == .punct
				&& p.tokens[i - 1].text == '.' && p.tokens[i - 1].pre_ws == ''
				&& p.tokens[i - 2].kind == .ident {
				ns = p.tokens[i - 2].text
			}
			if i + 2 < end && p.tokens[i + 2].kind == .punct && p.tokens[i + 2].text == '[' {
				p.error(p.tokens[i + 2].span,
					'indexing in CSS text requires #{}; write ${p.css_index_hint(ns, name)}')
			}
			i += 2
			continue
		}
		if t.kind == .interp {
			_, errs := parse_expr_source(t.inner(), t.inner_span(), p.filename, p.lines)
			p.errors << errs
		}
		i++
	}
	p.i = end
	if start >= end || start >= p.tokens.len {
		span := if start < p.tokens.len { p.tokens[start].span } else { Span{} }
		p.error(span, 'expected value')
		return InvalidExpr{
			span: span
		}
	}
	first_span := p.tokens[start].span
	return CssTextVal{
		fragment: fragment_from_tokens(unsafe { p.tokens[start..end] }, p.filename)
		span:     first_span
	}
}

// parse_value parses a value position: either one primary expression atom or a
// CSS-text value. Arithmetic in a value position is written with #{...}.
// is_negative_number reports whether e is the unary-minus form of a numeric
// literal, so `-1px` stays a literal while `-$x` is a computed value.
fn is_negative_number(e ArithExpr) bool {
	if e.ops.len != 1 || e.ops[0] != '-' || e.terms.len != 2 {
		return false
	}
	zero := e.terms[0]
	match zero {
		NumberVal {
			if zero.text != '0' || zero.value != 0 {
				return false
			}
		}
		else {
			return false
		}
	}
	return e.terms[1] is NumberVal
}

// check_value_atom enforces the strict value rule: an unwrapped value is a
// literal or CSS text; index, slice, call and arithmetic need #{...}.
fn (mut p Parser) check_value_atom(e Expr) {
	match e {
		RefExpr {
			if e.index.len > 0 || e.slice.len > 0 || e.is_slice {
				p.error(e.span,
					'indexing in a value position requires #{}; write ${p.css_index_hint(e.namespace, e.name)}')
			}
		}
		CallExpr {
			p.error(e.span, 'function calls in a value position must be written #{...}')
		}
		ArithExpr {
			if !is_negative_number(e) {
				p.error(e.span, 'computed value in a value position must be written #{...}')
			}
		}
		else {}
	}
}

fn (mut p Parser) parse_value(delims []string, comma_is_delim bool, allow_range bool) Expr {
	p.skip_comments()
	start := p.i
	t := p.peek()
	if t.kind == .punct && t.text == '(' {
		if p.paren_is_map() {
			result := p.parse_map()
			if !p.at_value_end(delims, comma_is_delim) {
				p.error(p.peek().span, 'unexpected token after map literal')
			}
			return result
		}
		if p.paren_has_top_level_comma() {
			p.error_cat(t.span, .parse,
				'list literals use "[a, b]"; parentheses are only for maps and grouping')
		} else {
			p.error_cat(t.span, .parse,
				'parenthesized expression in a value position must be written #{...}')
		}
		_ := p.parse_css_value(delims, comma_is_delim)
		return InvalidExpr{
			span: t.span
		}
	}
	if t.kind == .punct && t.text == '{' {
		p.error(t.span, 'map literals use "(key: value)"; "{" starts a block')
		p.skip_balanced_braces()
		return InvalidExpr{
			span: t.span
		}
	}
	if t.kind == .punct && t.text == '!' && !p.bang_important() {
		p.error(t.span, 'unexpected "!"; language flags were removed (use ":=" and module configuration)')
		return InvalidExpr{
			span: t.span
		}
	}
	mut result := Expr(InvalidExpr{
		span: t.span
	})
	wrapped := t.kind == .interp
	if can_start_primary(t) {
		result = p.parse_primary()
		if !wrapped {
			p.check_value_atom(result)
		}
		if allow_range && p.peek().kind == .dots {
			p.advance()
			if p.peek().kind == .punct && p.peek().text == '=' {
				p.error(p.peek().span, 'inclusive ranges [1..=3] are not supported; use [1..3]')
				p.advance()
			}
			end := p.parse_primary()
			if !(result is NumberVal) && !(result is RefExpr) {
				p.error(expr_span(result), 'range bounds must be numbers or variable references')
			}
			if !(end is NumberVal) && !(end is RefExpr) {
				p.error(expr_span(end), 'range bounds must be numbers or variable references')
			}
			return RangeVal{
				start: expr_to_range_bound(result)
				end:   expr_to_range_bound(end)
				span:  expr_span(result)
			}
		}
		if p.at_value_end(delims, comma_is_delim) {
			if p.peek().kind == .punct && p.peek().text == '!' && !p.bang_important() {
				p.error(p.peek().span,
					'unexpected "!"; language flags were removed (use ":=" and module configuration)')
				p.skip_to_delims(delims)
			}
			return result
		}
		p.i = start
	}
	result = p.parse_css_value(delims, comma_is_delim)
	if p.peek().kind == .punct && p.peek().text == '!' && !p.bang_important() {
		p.error(p.peek().span,
			'unexpected "!"; language flags were removed (use ":=" and module configuration)')
		p.skip_to_delims(delims)
	}
	return result
}

fn (mut p Parser) parse_expr() Expr {
	p.skip_comments()
	first := p.parse_primary()
	mut terms := [first]
	mut ops := []string{}
	for {
		p.skip_comments()
		op := arith_op(p.peek())
		if op == '' {
			break
		}
		p.advance()
		terms << p.parse_primary()
		ops << op
	}
	if ops.len == 0 {
		return first
	}
	return ArithExpr{
		terms: terms
		ops:   ops
		span:  expr_span(first)
	}
}

fn (mut p Parser) parse_primary() Expr {
	p.skip_comments()
	t := p.peek()
	if (t.kind == .punct || t.kind == .ident) && t.text == '-' {
		p.advance()
		p.expr_depth++
		if p.expr_depth > max_expr_depth {
			p.expr_depth--
			p.limit_error(t.span, 'expression nesting is too deep (max ${max_expr_depth})')
			return InvalidExpr{
				span: t.span
			}
		}
		inner := p.parse_primary()
		p.expr_depth--
		return ArithExpr{
			terms: [
				Expr(NumberVal{
					text:  '0'
					value: 0
					unit:  ''
					span:  t.span
				}),
				inner,
			]
			ops:   ['-']
			span:  t.span
		}
	}
	match t.kind {
		.number {
			p.advance()
			num_value, num_unit := token_number(t)
			return NumberVal{
				text:  t.text
				value: num_value
				unit:  num_unit
				span:  t.span
			}
		}
		.str_lit {
			p.advance()
			return p.parse_string_lit(t)
		}
		.raw_lit {
			p.advance()
			return p.parse_raw_lit(t)
		}
		.interp {
			p.advance()
			expr, errs := parse_expr_source(t.inner(), t.inner_span(), p.filename, p.lines)
			p.errors << errs
			return expr
		}
		.ident {
			if p.peek_ahead(1).kind == .punct && p.peek_ahead(1).text == '.'
				&& p.peek_ahead(2).kind == .punct && p.peek_ahead(2).text == '$' {
				ns_tok := p.peek()
				ns := p.advance().text
				p.advance() // '.'
				return p.parse_ref_ns(ns, ns_tok.span, true)
			}
			if p.peek_ahead(1).kind == .punct && p.peek_ahead(1).text == '.'
				&& p.peek_ahead(2).kind == .ident && p.peek_ahead(3).kind == .punct
				&& p.peek_ahead(3).text == '(' {
				ns_tok := p.peek()
				ns := p.advance().text
				p.advance() // '.'
				name_tok := p.peek()
				name := p.advance().text
				p.skip_comments()
				parsed_args := p.parse_call_args('function arguments', false, false)
				return CallExpr{
					namespace:      ns
					name:           name
					args:           parsed_args.values
					span:           t.span
					name_span:      name_tok.span
					namespace_span: ns_tok.span
				}
			}
			p.advance()
			return TextVal{
				text: t.text
				span: t.span
			}
		}
		.hash {
			p.advance()
			return HashVal{
				text: t.text
				span: t.span
			}
		}
		.punct {
			if t.text == '$' {
				return p.parse_ref()
			}
			if t.text == '(' {
				if p.paren_is_map() {
					return p.parse_map()
				}
				p.advance()
				p.expr_depth++
				if p.expr_depth > max_expr_depth {
					p.expr_depth--
					p.limit_error(t.span, 'expression nesting is too deep (max ${max_expr_depth})')
					return InvalidExpr{
						span: t.span
					}
				}
				inner_start := p.i
				inner := p.parse_expr()
				p.skip_comments()
				if p.css_text_in_expr(inner_start, [')']) {
					if p.peek().kind == .punct && p.peek().text == ')' {
						p.advance()
					}
				} else {
					p.expect_punct(')')
				}
				p.expr_depth--
				return inner
			}
			if t.text == '[' {
				return p.parse_list()
			}
			if t.text == '{' {
				p.error(t.span, 'map literals use "(key: value)"; "{" starts a block')
				p.advance()
				return InvalidExpr{
					span: t.span
				}
			}
			if t.text == '*' || t.text == '/' || t.text == '%' || t.text == '+' {
				p.error_cat(t.span, .unsupported,
					'arithmetic is only allowed in expressions; use calc() for CSS values')
				p.advance()
				return InvalidExpr{
					span: t.span
				}
			}
		}
		else {}
	}
	p.error(t.span, 'expected expression')
	if t.kind != .eof {
		p.advance()
	}
	return InvalidExpr{
		span: t.span
	}
}

fn (mut p Parser) parse_ref() Expr {
	return p.parse_ref_ns('', Span{}, true)
}

// css_index_hint builds the suggested interpolation for an indexed reference.
fn (p &Parser) css_index_hint(ns string, name string) string {
	mut hint := '#{'
	if ns != '' {
		hint += '${ns}.'
	}
	hint += '$' + name + '[...]}'
	return hint
}

// check_css_ref_index rejects `$name[...]` in CSS text: indexing is an
// expression form and must be written as #{...}.
fn (mut p Parser) check_css_ref_index(ns string, name string) {
	if p.peek().kind != .punct || p.peek().text != '[' || p.peek().pre_ws != '' {
		return
	}
	p.error(p.peek().span, 'indexing in CSS text requires #{}; write ${p.css_index_hint(ns, name)}')
}

fn (mut p Parser) parse_ref_ns(ns string, ns_span Span, allow_index bool) Expr {
	dollar := p.advance() // '$'
	p.skip_comments()
	nt := p.peek()
	if nt.kind != .ident {
		p.error(nt.span, 'expected variable name after "$"')
		return InvalidExpr{
			span: dollar.span
		}
	}
	name := p.advance().text
	mut index := []Expr{}
	mut slice := []Expr{}
	mut is_slice := false
	if allow_index {
		for p.peek().kind == .punct && p.peek().text == '[' && p.peek().pre_ws == '' {
			p.advance()
			start_idx := p.i
			start := p.parse_expr()
			p.skip_comments()
			if p.css_text_in_expr(start_idx, [']']) {
				if p.peek().kind == .punct && p.peek().text == ']' {
					p.advance()
				}
				index << start
				break
			}
			if p.peek().kind == .dots {
				p.advance()
				if p.peek().kind == .punct && p.peek().text == '=' {
					p.error(p.peek().span, 'inclusive ranges [1..=3] are not supported; use [1..3]')
					p.advance()
				}
				end_idx := p.i
				end := p.parse_expr()
				p.skip_comments()
				p.css_text_in_expr(end_idx, [']'])
				p.expect_punct(']')
				slice = [start, end]
				is_slice = true
				break
			}
			index << start
			p.skip_comments()
			if !p.expect_punct(']') {
				break
			}
		}
	}
	return RefExpr{
		namespace:      ns
		name:           name
		index:          index
		slice:          slice
		is_slice:       is_slice
		span:           dollar.span
		name_span:      nt.span
		namespace_span: ns_span
	}
}

fn (mut p Parser) parse_list() Expr {
	open := p.advance() // '['
	p.expr_depth++
	if p.expr_depth > max_expr_depth {
		p.limit_error(open.span, 'collection nesting is too deep (max ${max_expr_depth})')
		p.expr_depth--
		return ListVal{
			items: []Expr{}
			span:  open.span
		}
	}
	mut items := []Expr{}
	for {
		if p.aborted {
			break
		}
		p.skip_comments()
		t := p.peek()
		if t.kind == .eof {
			p.error(t.span, 'unexpected end of file in list')
			break
		}
		if t.kind == .punct && t.text == ']' {
			p.advance()
			break
		}
		if items.len >= max_collection_items {
			p.limit_error(t.span, 'list has too many items (max ${max_collection_items})')
			break
		}
		items << p.parse_value([',', ']'], true, true)
		p.skip_comments()
		t2 := p.peek()
		if t2.kind == .punct && t2.text == ',' {
			p.advance()
			continue
		}
		if t2.kind == .punct && t2.text == ']' {
			p.advance()
			break
		}
		p.error(t2.span, 'expected "," or "]" in list')
		for {
			if p.aborted {
				break
			}
			tt := p.peek()
			if tt.kind == .eof {
				break
			}
			if tt.kind == .punct && (tt.text == ',' || tt.text == ']') {
				if tt.text == ',' {
					p.advance()
				}
				break
			}
			p.advance()
		}
	}
	p.expr_depth--
	return ListVal{
		items: items
		span:  open.span
	}
}

fn expr_to_range_bound(e Expr) RangeBound {
	return match e {
		NumberVal { RangeBound(e) }
		RefExpr { RangeBound(e) }
		else {
			NumberVal{
				text:  '0'
				value: 0
				unit:  ''
				span:  expr_span(e)
			}
		}
	}
}

fn (p &Parser) paren_has_top_level_comma() bool {
	mut depth := 0
	mut i := p.i
	for i < p.tokens.len {
		t := p.tokens[i]
		if t.kind == .eof {
			return false
		}
		if t.kind == .punct {
			match t.text {
				'(' {
					depth++
				}
				')' {
					depth--
					if depth == 0 {
						return false
					}
				}
				',' {
					if depth == 1 {
						return true
					}
				}
				else {}
			}
		}
		i++
	}
	return false
}

// paren_is_map reports whether the '(' at p.i starts a map literal rather
// than a grouping expression. A map has a top-level ':' before its matching
// ')'; an empty '()' is the empty map.
fn (p &Parser) paren_is_map() bool {
	mut depth := 0
	mut i := p.i
	for i < p.tokens.len {
		t := p.tokens[i]
		if t.kind == .comment {
			i++
			continue
		}
		if t.kind == .eof {
			return false
		}
		if t.kind == .punct {
			match t.text {
				'(' {
					depth++
					if depth == 1 && i == p.i {
						next := p.tokens[i + 1]
						if next.kind == .punct && next.text == ')' {
							return true
						}
					}
				}
				')' {
					depth--
					if depth == 0 {
						return false
					}
				}
				'[' {
					depth++
				}
				']' {
					depth--
				}
				'{' {
					depth++
				}
				'}' {
					depth--
				}
				':' {
					if depth == 1 {
						return true
					}
				}
				else {}
			}
		}
		i++
	}
	return false
}

fn (mut p Parser) skip_balanced_braces() {
	if !(p.peek().kind == .punct && p.peek().text == '{') {
		return
	}
	mut depth := 0
	for !p.aborted {
		t := p.peek()
		if t.kind == .eof {
			return
		}
		p.advance()
		if t.kind == .punct && t.text == '{' {
			depth++
		} else if t.kind == .punct && t.text == '}' {
			depth--
			if depth <= 0 {
				return
			}
		}
	}
}

fn (mut p Parser) parse_map() Expr {
	open := p.advance() // '('
	p.expr_depth++
	if p.expr_depth > max_expr_depth {
		p.limit_error(open.span, 'collection nesting is too deep (max ${max_expr_depth})')
		p.expr_depth--
		return MapVal{
			entries: []MapEntry{}
			span:    open.span
		}
	}
	mut entries := []MapEntry{}
	for {
		if p.aborted {
			break
		}
		p.skip_comments()
		t := p.peek()
		if t.kind == .eof {
			p.error(t.span, 'unexpected end of file in map')
			break
		}
		if t.kind == .punct && t.text == ')' {
			p.advance()
			break
		}
		if entries.len >= max_collection_items {
			p.limit_error(t.span, 'map has too many entries (max ${max_collection_items})')
			break
		}
		key := p.parse_map_key()
		p.skip_comments()
		if !p.expect_punct(':') {
			for {
				if p.aborted {
					break
				}
				tt := p.peek()
				if tt.kind == .eof {
					break
				}
				if tt.kind == .punct && (tt.text == ',' || tt.text == ')') {
					break
				}
				p.advance()
			}
		}
		value := p.parse_value([',', ')', ':'], true, false)
		entries << MapEntry{
			key:   key
			value: value
		}
		p.skip_comments()
		t2 := p.peek()
		if t2.kind == .punct && t2.text == ',' {
			p.advance()
			continue
		}
		if t2.kind == .punct && t2.text == ')' {
			p.advance()
			break
		}
		p.error(t2.span, 'expected "," or ")" in map')
		for {
			if p.aborted {
				break
			}
			tt := p.peek()
			if tt.kind == .eof {
				break
			}
			if tt.kind == .punct && (tt.text == ',' || tt.text == ')') {
				if tt.text == ',' {
					p.advance()
				}
				break
			}
			p.advance()
		}
	}
	p.expr_depth--
	return MapVal{
		entries: entries
		span:    open.span
	}
}

fn (mut p Parser) parse_map_key() Expr {
	t := p.peek()
	match t.kind {
		.interp {
			p.advance()
			e, errs := parse_expr_source(t.inner(), t.inner_span(), p.filename, p.lines)
			p.errors << errs
			return e
		}
		.ident {
			if p.peek_ahead(1).kind == .punct && p.peek_ahead(1).text == '.'
				&& p.peek_ahead(2).kind == .punct && p.peek_ahead(2).text == '$' {
				ns_tok := p.peek()
				ns := p.advance().text
				p.advance() // '.'
				return p.parse_ref_ns(ns, ns_tok.span, true)
			}
			if p.peek_ahead(1).kind == .punct && p.peek_ahead(1).text == '.'
				&& p.peek_ahead(2).kind == .ident && p.peek_ahead(3).kind == .punct
				&& p.peek_ahead(3).text == '(' {
				ns_tok := p.peek()
				ns := p.advance().text
				p.advance() // '.'
				name_tok := p.peek()
				name := p.advance().text
				p.skip_comments()
				parsed_args := p.parse_call_args('function arguments', false, false)
				return CallExpr{
					namespace:      ns
					name:           name
					args:           parsed_args.values
					span:           t.span
					name_span:      name_tok.span
					namespace_span: ns_tok.span
				}
			}
			p.advance()
			return TextVal{
				text: t.text
				span: t.span
			}
		}
		.str_lit {
			p.advance()
			return p.parse_string_lit(t)
		}
		.raw_lit {
			p.advance()
			return p.parse_raw_lit(t)
		}
		.hash {
			p.advance()
			return HashVal{
				text: t.text
				span: t.span
			}
		}
		.number {
			p.advance()
			num_value, num_unit := token_number(t)
			return NumberVal{
				text:  t.text
				value: num_value
				unit:  num_unit
				span:  t.span
			}
		}
		.punct {
			if t.text == '$' {
				return p.parse_ref()
			}
		}
		else {}
	}
	p.error(t.span, 'expected map key')
	if t.kind != .eof {
		p.advance()
	}
	return InvalidExpr{
		span: t.span
	}
}

fn (mut p Parser) parse_condition() Condition {
	if p.aborted {
		return InvalidCond{
			span: p.peek().span
		}
	}
	p.cond_depth++
	defer {
		p.cond_depth--
	}
	if p.cond_depth > max_cond_depth {
		p.limit_error(p.peek().span, 'condition nesting is too deep (max ${max_cond_depth})')
		return InvalidCond{
			span: p.peek().span
		}
	}
	p.skip_comments()
	first := p.parse_clause()
	mut items := []Condition{}
	items << first
	mut op := ''
	for {
		if p.aborted {
			break
		}
		p.skip_comments()
		t := p.peek()
		if t.kind == .ident && (t.text == 'and' || t.text == 'or') {
			if op == '' {
				op = t.text
			} else if op != t.text {
				p.error(t.span, 'cannot mix "and" and "or" without parentheses')
			}
			p.advance()
			items << p.parse_clause()
			continue
		}
		break
	}
	if items.len == 1 {
		return first
	}
	if op == 'and' {
		return AndCond{
			items: items
		}
	}
	return OrCond{
		items: items
	}
}

fn (p &Parser) paren_looks_like_condition() bool {
	mut depth := 0
	mut i := p.i
	for i < p.tokens.len {
		t := p.tokens[i]
		if t.kind == .punct {
			if t.text == '(' {
				depth++
			} else if t.text == ')' {
				depth--
				if depth == 0 {
					return false
				}
			} else if depth > 0
				&& (t.text == '=' || t.text == '!' || t.text == '<' || t.text == '>') {
				return true
			}
		}
		if depth > 0 && t.kind == .ident && (t.text == 'and' || t.text == 'or') {
			return true
		}
		i++
	}
	return false
}

fn (mut p Parser) parse_clause() Condition {
	if p.aborted {
		return InvalidCond{
			span: p.peek().span
		}
	}
	p.skip_comments()
	t := p.peek()
	if t.kind == .ident && t.text == 'not' {
		not_tok := p.advance()
		p.skip_comments()
		if !(p.peek().kind == .punct && p.peek().text == '(') {
			p.error(not_tok.span, '"not" requires parentheses')
			return InvalidCond{
				span: not_tok.span
			}
		}
		p.advance() // '('
		inner := p.parse_condition()
		p.skip_comments()
		p.expect_punct(')')
		return NotCond{
			inner: [inner]
			span:  not_tok.span
		}
	}
	if t.kind == .punct && t.text == '(' && p.paren_looks_like_condition() {
		p.advance()
		inner := p.parse_condition()
		p.expect_punct(')')
		return inner
	}
	left_start := p.i
	left := p.parse_expr()
	if !p.is_cond_joiner() && !(left is MapVal) && !(left is ListVal) {
		if p.css_text_in_expr(left_start, ['{', ')']) {
			return InvalidCond{
				span: expr_span(left)
			}
		}
	}
	op := p.parse_cmp_op()
	if op == '' {
		p.error(expr_span(left), 'expected comparison operator in condition')
		return InvalidCond{
			span: expr_span(left)
		}
	}
	right_start := p.i
	right := p.parse_expr()
	if !p.is_cond_joiner() && !(right is MapVal) && !(right is ListVal) {
		p.css_text_in_expr(right_start, ['{', ')'])
	}
	return CmpCond{
		op:    op
		left:  left
		right: right
		span:  expr_span(left)
	}
}

fn (mut p Parser) parse_cmp_op() string {
	p.skip_comments()
	t := p.peek()
	if t.kind != .punct {
		return ''
	}
	nt := p.peek_ahead(1)
	match t.text {
		'=' {
			if nt.kind == .punct && nt.text == '=' {
				p.advance()
				p.advance()
				return '=='
			}
		}
		'!' {
			if nt.kind == .punct && nt.text == '=' {
				p.advance()
				p.advance()
				return '!='
			}
		}
		'<' {
			if nt.kind == .punct && nt.text == '=' {
				p.advance()
				p.advance()
				return '<='
			}
			p.advance()
			return '<'
		}
		'>' {
			if nt.kind == .punct && nt.text == '=' {
				p.advance()
				p.advance()
				return '>='
			}
			p.advance()
			return '>'
		}
		else {}
	}
	return ''
}

fn expr_span(e Expr) Span {
	return match e {
		NumberVal { e.span }
		TextVal { e.span }
		HashVal { e.span }
		StringLit { e.span }
		RawLit { e.span }
		ListVal { e.span }
		MapVal { e.span }
		RefExpr { e.span }
		CallExpr { e.span }
		RangeVal { e.span }
		ArithExpr { e.span }
		CssTextVal { e.span }
		InvalidExpr { e.span }
	}
}

// parse_string_lit builds a text literal from one string token. Adjacent
// literals are never concatenated; use a single raw literal for multi-line CSS.
fn (mut p Parser) parse_string_lit(t Token) StringLit {
	segs, errs := split_segments_source(t.inner(), t.inner_span(), p.filename, p.lines)
	p.errors << errs
	quote := if t.text.len > 0 { t.text[0..1] } else { '"' }
	return StringLit{
		segments: segs
		quote:    quote
		span:     t.span
	}
}

fn (mut p Parser) parse_raw_lit(t Token) RawLit {
	segs, errs := split_segments_source(t.inner(), t.inner_span(), p.filename, p.lines)
	p.errors << errs
	return RawLit{
		segments: segs
		span:     t.span
	}
}

fn has_unescaped_interp(s string) bool {
	mut i := 0
	for i < s.len {
		if s[i] == `\\` {
			i += 2
			continue
		}
		if s[i] == `#` && i + 1 < s.len && s[i + 1] == `{` {
			return true
		}
		i++
	}
	return false
}

fn position_at(base Span, s string, byte_idx int) Span {
	prefix := s[..byte_idx]
	mut line := base.line
	mut col := base.col
	for ch in prefix.runes() {
		if ch == `\n` {
			line++
			col = 1
		} else {
			col++
		}
	}
	return Span{
		offset: base.offset + byte_idx
		line:   line
		col:    col
	}
}

fn split_segments_source(inner string, base Span, filename string, lines []string) ([]StringSeg, []CompileError) {
	mut segs := []StringSeg{}
	mut errs := []CompileError{}
	mut i := 0
	mut text_start := 0
	for i < inner.len {
		ch := inner[i]
		if ch == `\\` {
			i = scan_escape(inner, i)
			continue
		}
		if ch == `#` && i + 1 < inner.len && inner[i + 1] == `{` {
			if i > text_start {
				segs << StringSeg(StrText{
					text: inner[text_start..i]
				})
			}
			start_idx := i + 2
			scan := scan_interpolation(inner, start_idx)
			if !scan.closed {
				snippet := if base.line >= 1 && base.line <= lines.len {
					lines[base.line - 1]
				} else {
					''
				}
				errs << CompileError{
					path:     filename
					span:     base
					category: .lexical
					message:  'unclosed interpolation'
					snippet:  snippet
				}
				break
			}
			expr_end := scan.end - 1
			expr_src := inner[start_idx..expr_end]
			sp := position_at(base, inner, start_idx)
			e, es := parse_expr_source(expr_src, sp, filename, lines)
			errs << es
			segs << StringSeg(StrExpr{
				expr: e
			})
			i = scan.end
			text_start = i
			continue
		}
		i++
	}
	if text_start < inner.len {
		segs << StringSeg(StrText{
			text: inner[text_start..]
		})
	}
	return segs, errs
}

fn parse_expr_source(src string, base Span, filename string, lines []string) (Expr, []CompileError) {
	mut lx := new_lexer(src, filename, base.offset, base.line, base.col, lines)
	toks := lx.tokenize()
	mut errs := lx.errors.clone()
	mut p := Parser{
		tokens:   toks
		filename: filename
		lines:    lines
	}
	e := p.parse_expr()
	p.skip_comments()
	if p.peek().kind != .eof {
		t := p.peek()
		if is_arith_token(t) {
			p.error_cat(t.span, .unsupported,
				'arithmetic is only allowed in expressions; use calc() for CSS values')
		} else {
			p.error(t.span, 'unexpected token after expression')
		}
	}
	errs << p.errors
	return e, errs
}
