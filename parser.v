module vcss

struct Parser {
mut:
	tokens      []Token
	i           int
	filename    string
	lines       []string
	errors      []CompileError
	block_depth int
	expr_depth  int
	cond_depth  int
	aborted     bool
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
	if p.aborted {
		return
	}
	snippet := if span.line >= 1 && span.line <= p.lines.len {
		p.lines[span.line - 1]
	} else {
		''
	}
	p.errors << CompileError{
		path:     p.filename
		span:     span
		category: .parse
		message:  msg
		snippet:  snippet
	}
}

fn (mut p Parser) error_cat(span Span, cat ErrCategory, msg string) {
	if p.aborted {
		return
	}
	snippet := if span.line >= 1 && span.line <= p.lines.len {
		p.lines[span.line - 1]
	} else {
		''
	}
	p.errors << CompileError{
		path:     p.filename
		span:     span
		category: cat
		message:  msg
		snippet:  snippet
	}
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
	for {
		if p.aborted {
			break
		}
		tt := p.peek()
		if tt.kind == .eof {
			break
		}
		if tt.kind == .punct && (tt.text == ';' || tt.text == '}') {
			if tt.text == ';' {
				p.advance()
			}
			break
		}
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
			nodes << Node(CommentNode{
				span: t.span
				text: t.text
			})
			continue
		}
		if t.kind == .punct && t.text == '$' {
			nodes << Node(p.parse_var_decl())
			continue
		}
		if t.kind == .punct && t.text == '@' {
			nodes << p.parse_at()
			continue
		}
		nodes << Node(p.parse_prelude_item())
	}
	return nodes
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
	close := p.tokens[p.i - 1].span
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
	name := p.expect_ident()
	p.skip_comments()
	p.expect_punct(':')
	expr := p.parse_expr()
	p.skip_comments()
	mut is_default := false
	mut is_global := false
	t := p.peek()
	if t.kind == .punct && t.text == '!' {
		bang := p.advance()
		nt := p.peek()
		if nt.kind == .ident && nt.text == 'default' {
			p.advance()
			is_default = true
		} else if nt.kind == .ident && nt.text == 'global' {
			p.advance()
			is_global = true
		} else {
			p.error(bang.span, 'expected "default" or "global" after "!" in variable declaration')
		}
		p.skip_comments()
		if p.peek().kind == .punct && p.peek().text == '!' {
			p.error(p.peek().span, 'only one of !default or !global is allowed')
		}
	} else if is_arith_token(t) {
		p.error_cat(t.span, .unsupported,
			'arithmetic is only allowed in expressions; use calc() for CSS values')
	}
	p.consume_semicolon()
	return VarDecl{
		span:       dollar.span
		name:       name
		expr:       expr
		is_default: is_default
		is_global:  is_global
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
	if has_unescaped_interp(t.inner) {
		p.error(t.span, '@use path must be a whole string without interpolation')
	}
	mut namespace := ''
	mut config := []ConfigEntry{}
	for {
		p.skip_comments()
		nt := p.peek()
		if nt.kind == .ident && nt.text == 'as' {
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
			continue
		}
		if nt.kind == .ident && nt.text == 'with' {
			p.advance()
			p.skip_comments()
			config = p.parse_config_entries()
			continue
		}
		break
	}
	p.consume_semicolon()
	return UseDir{
		span:      at.span
		path:      t.inner
		path_span: t.span
		namespace: namespace
		config:    config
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
	if has_unescaped_interp(t.inner) {
		p.error(t.span, '@forward path must be a whole string without interpolation')
	}
	mut show := []ForwardName{}
	mut hide := []ForwardName{}
	mut prefix := ''
	mut config := []ConfigEntry{}
	for {
		p.skip_comments()
		nt := p.peek()
		if nt.kind == .ident && (nt.text == 'show' || nt.text == 'hide') {
			is_show := nt.text == 'show'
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
			if !prefix.ends_with('-') {
				prefix += '-'
			}
			continue
		}
		if nt.kind == .ident && nt.text == 'with' {
			p.advance()
			p.skip_comments()
			config = p.parse_config_entries()
			continue
		}
		break
	}
	p.consume_semicolon()
	return ForwardDir{
		span:      at.span
		path:      t.inner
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
		mut is_var := false
		if t.kind == .punct && t.text == '$' {
			p.advance()
			p.skip_comments()
			name = p.expect_ident()
			is_var = true
		} else if t.kind == .ident {
			name = p.advance().text
		} else {
			p.error(t.span, 'expected member name in @forward show/hide')
			break
		}
		out << ForwardName{
			name:   name
			is_var: is_var
			span:   t.span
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
		name := p.expect_ident()
		p.skip_comments()
		p.expect_punct(':')
		value := p.parse_expr()
		p.skip_comments()
		mut is_default := false
		if p.peek().kind == .punct && p.peek().text == '!' {
			bang := p.advance()
			nt := p.peek()
			if nt.kind == .ident && nt.text == 'default' {
				p.advance()
				is_default = true
			} else {
				p.error(bang.span, 'expected "default" after "!" in configuration')
			}
		}
		out << ConfigEntry{
			name:    name
			value:   value
			default: is_default
			span:    t.span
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
	segs, errs := split_segments_source(t.inner, t.inner_span, p.filename, p.lines)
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
	segs, errs := split_segments_source(t.inner, t.inner_span, p.filename, p.lines)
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
	body := p.parse_block().body
	branches << IfBranch{
		span: at.span
		cond: cond
		body: body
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
			b := p.parse_block().body
			mut bb := pending
			bb << b
			branches << IfBranch{
				span: else_tok.span
				cond: c
				body: bb
			}
		} else {
			saw_else = true
			b := p.parse_block().body
			mut bb := pending
			bb << b
			branches << IfBranch{
				span: else_tok.span
				body: bb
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
		names << p.expect_ident()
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
	source := p.parse_expr()
	if is_arith_token(p.peek()) {
		p.error_cat(p.peek().span, .unsupported,
			'arithmetic is only allowed in expressions; use calc() for CSS values')
	}
	block := p.parse_block()
	return EachDir{
		span:         at.span
		body_start:   block.open
		end_span:     block.close
		names:        names
		name_spans:   name_spans
		dollar_spans: dollar_spans
		source:       source
		body:         block.body
	}
}

fn (mut p Parser) parse_mixin(at Token) Node {
	p.skip_comments()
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
				default = p.parse_expr()
				has_default = true
				saw_default = true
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
		params:     params
		body:       block.body
	}
}

fn (mut p Parser) parse_include(at Token) Node {
	p.skip_comments()
	mut name := p.expect_ident()
	mut namespace := ''
	p.skip_comments()
	if p.peek().kind == .punct && p.peek().text == '.' {
		p.advance()
		p.skip_comments()
		namespace = name
		name = p.expect_ident()
		p.skip_comments()
	}
	args := p.parse_call_args('@include arguments')
	p.skip_comments()
	mut using := []string{}
	mut using_spans := []Span{}
	mut using_dollar_spans := []Span{}
	if p.peek().kind == .ident && p.peek().text == 'using' {
		p.advance()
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
		name:               name
		args:               args
		content:            content
		has_content:        has_content
		using:              using
		using_spans:        using_spans
		using_dollar_spans: using_dollar_spans
	}
}

fn (mut p Parser) parse_content(at Token) Node {
	p.skip_comments()
	args := p.parse_call_args('@content arguments')
	p.consume_semicolon()
	return ContentDir{
		span: at.span
		args: args
	}
}

fn (mut p Parser) parse_call_args(what string) []Expr {
	mut args := []Expr{}
	if p.peek().kind != .punct || p.peek().text != '(' {
		return args
	}
	p.advance()
	for {
		p.skip_comments()
		if p.peek().kind == .punct && p.peek().text == ')' {
			p.advance()
			break
		}
		args << p.parse_expr()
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
	return args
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
}

// scan_prelude consumes a statement prelude up to a top-level block, semicolon
// or closing brace. custom_props enables CSS custom-property brace tracking.
fn (mut p Parser) scan_prelude(custom_props bool, eof_msg string) PreludeScan {
	first := p.peek()
	mut depth_paren := 0
	mut depth_brack := 0
	mut depth_brace := 0
	mut is_custom := custom_props && first.kind == .ident && first.text.starts_with('--')
	mut has_colon := false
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
	}
}

fn (mut p Parser) parse_generic_at(at Token, name string) Node {
	start_idx := p.i
	scan := p.scan_prelude(false, 'unexpected end of file in at-rule')
	prelude := unsafe { p.tokens[start_idx..scan.end_idx] }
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
	scan := p.scan_prelude(true, '')
	prelude := unsafe { p.tokens[start_idx..scan.end_idx] }
	if scan.ended == 'block' {
		if prelude.len == 0 {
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
	if scan.ended == 'rbrace' && !scan.has_colon {
		p.error(first.span, 'rule without body')
		return Rule{
			span:    first.span
			prelude: prelude
			body:    []Node{}
		}
	}
	mut colon_idx := -1
	mut dp := 0
	mut db := 0
	mut dbr := 0
	for i, t in prelude {
		if t.kind == .punct {
			match t.text {
				'(' {
					dp++
				}
				')' {
					if dp > 0 {
						dp--
					}
				}
				'[' {
					db++
				}
				']' {
					if db > 0 {
						db--
					}
				}
				'{' {
					dbr++
				}
				'}' {
					if dbr > 0 {
						dbr--
					}
				}
				':' {
					if dp == 0 && db == 0 && dbr == 0 {
						colon_idx = i
						break
					}
				}
				else {}
			}
		}
	}
	if colon_idx < 0 {
		p.error(first.span, 'expected ":" in declaration')
		return Declaration{
			span:    first.span
			prelude: prelude
			value:   []Token{}
		}
	}
	return Declaration{
		span:    first.span
		prelude: unsafe { prelude[..colon_idx] }
		value:   unsafe { prelude[colon_idx + 1..] }
	}
}

fn token_number(t Token) (f64, string) {
	text := t.text
	mut i := 0
	if text.len > 0 && (text[0] == `+` || text[0] == `-`) {
		i++
	}
	for i < text.len && (is_digit(rune(text[i])) || text[i] == `.`) {
		i++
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
		inner := p.parse_primary()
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
		.ident {
			if p.peek_ahead(1).kind == .punct && p.peek_ahead(1).text == '.'
				&& p.peek_ahead(2).kind == .punct && p.peek_ahead(2).text == '$' {
				ns := p.advance().text
				p.advance() // '.'
				return p.parse_ref_ns(ns)
			}
			if p.peek_ahead(1).kind == .punct && p.peek_ahead(1).text == '.'
				&& p.peek_ahead(2).kind == .ident && p.peek_ahead(3).kind == .punct
				&& p.peek_ahead(3).text == '(' {
				ns := p.advance().text
				p.advance() // '.'
				name := p.advance().text
				p.skip_comments()
				args := p.parse_call_args('function arguments')
				return CallExpr{
					namespace: ns
					name:      name
					args:      args
					span:      t.span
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
				p.advance()
				inner := p.parse_expr()
				p.skip_comments()
				p.expect_punct(')')
				return inner
			}
			if t.text == '[' {
				return p.parse_list()
			}
			if t.text == '{' {
				return p.parse_map()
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
	return p.parse_ref_ns('')
}

fn (mut p Parser) parse_ref_ns(ns string) Expr {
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
	for p.peek().kind == .punct && p.peek().text == '[' {
		p.advance()
		start := p.parse_expr()
		p.skip_comments()
		if p.peek().kind == .dots {
			p.advance()
			end := p.parse_expr()
			p.skip_comments()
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
	return RefExpr{
		namespace: ns
		name:      name
		index:     index
		slice:     slice
		is_slice:  is_slice
		span:      dollar.span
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
		items << p.parse_list_item()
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

fn (mut p Parser) parse_list_item() Expr {
	e := p.parse_expr()
	p.skip_comments()
	if p.peek().kind == .dots {
		p.advance()
		end := p.parse_expr()
		if !(e is NumberVal) && !(e is RefExpr) {
			p.error(expr_span(e), 'range bounds must be numbers or variable references')
		}
		if !(end is NumberVal) && !(end is RefExpr) {
			p.error(expr_span(end), 'range bounds must be numbers or variable references')
		}
		start_bound := expr_to_range_bound(e)
		end_bound := expr_to_range_bound(end)
		return RangeVal{
			start: start_bound
			end:   end_bound
			span:  expr_span(e)
		}
	}
	return e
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

fn (mut p Parser) parse_map() Expr {
	open := p.advance() // '{'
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
		if t.kind == .punct && t.text == '}' {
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
				if tt.kind == .punct && (tt.text == ',' || tt.text == '}') {
					break
				}
				p.advance()
			}
		}
		value := p.parse_expr()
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
		if t2.kind == .punct && t2.text == '}' {
			p.advance()
			break
		}
		p.error(t2.span, 'expected "," or "}" in map')
		for {
			if p.aborted {
				break
			}
			tt := p.peek()
			if tt.kind == .eof {
				break
			}
			if tt.kind == .punct && (tt.text == ',' || tt.text == '}') {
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
		.ident {
			if p.peek_ahead(1).kind == .punct && p.peek_ahead(1).text == '.'
				&& p.peek_ahead(2).kind == .punct && p.peek_ahead(2).text == '$' {
				ns := p.advance().text
				p.advance() // '.'
				return p.parse_ref_ns(ns)
			}
			if p.peek_ahead(1).kind == .punct && p.peek_ahead(1).text == '.'
				&& p.peek_ahead(2).kind == .ident && p.peek_ahead(3).kind == .punct
				&& p.peek_ahead(3).text == '(' {
				ns := p.advance().text
				p.advance() // '.'
				name := p.advance().text
				p.skip_comments()
				args := p.parse_call_args('function arguments')
				return CallExpr{
					namespace: ns
					name:      name
					args:      args
					span:      t.span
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
	if t.kind == .punct && t.text == '(' {
		p.advance()
		inner := p.parse_condition()
		p.expect_punct(')')
		return inner
	}
	left := p.parse_expr()
	op := p.parse_cmp_op()
	if op == '' {
		p.error(expr_span(left), 'expected comparison operator in condition')
		return InvalidCond{
			span: expr_span(left)
		}
	}
	right := p.parse_expr()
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
		ListVal { e.span }
		MapVal { e.span }
		RefExpr { e.span }
		CallExpr { e.span }
		RangeVal { e.span }
		ArithExpr { e.span }
		InvalidExpr { e.span }
	}
}

// parse_string_lit builds a text literal from t and appends the literals that
// continue it. A literal that starts on a new line continues the previous one,
// so a long value can be wrapped. Same-line adjacency stays an error: in a CSS
// position `'a' 'b'` is two CSS strings, so one spelling would mean two
// different things depending on where it appears.
fn (mut p Parser) parse_string_lit(t Token) StringLit {
	mut segs, mut errs := split_segments_source(t.inner, t.inner_span, p.filename, p.lines)
	for {
		more := p.continuation_string() or { break }
		more_segs, more_errs := split_segments_source(more.inner, more.inner_span, p.filename,
			p.lines)
		segs << more_segs
		errs << more_errs
	}
	p.errors << errs
	quote := if t.text.len > 0 { t.text[0..1] } else { '"' }
	return StringLit{
		segments: segs
		quote:    quote
		span:     t.span
	}
}

// continuation_string consumes comments and returns the next token when it is a
// string literal that starts on a new line.
fn (mut p Parser) continuation_string() ?Token {
	mut newline := false
	for {
		t := p.peek()
		if t.kind == .comment {
			newline = newline || t.pre_ws.contains('\n')
			p.advance()
			continue
		}
		if t.kind != .str_lit {
			return none
		}
		if !newline && !t.pre_ws.contains('\n') {
			return none
		}
		return p.advance()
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
			i += 2
			continue
		}
		if ch == `#` && i + 1 < inner.len && inner[i + 1] == `{` {
			if i > text_start {
				segs << StringSeg(StrText{
					text: inner[text_start..i]
				})
			}
			start_idx := i + 2
			mut depth := 1
			mut j := start_idx
			mut closed := false
			for j < inner.len {
				c := inner[j]
				if c == `\\` {
					j += 2
					continue
				}
				if c == `"` || c == `'` {
					q := c
					j++
					for j < inner.len {
						ch2 := inner[j]
						if ch2 == `\\` {
							j += 2
							continue
						}
						j++
						if ch2 == q {
							break
						}
					}
					continue
				}
				if c == `/` && j + 1 < inner.len && inner[j + 1] == `*` {
					j += 2
					for j + 1 < inner.len {
						if inner[j] == `*` && inner[j + 1] == `/` {
							j += 2
							break
						}
						j++
					}
					continue
				}
				if c == `{` {
					depth++
				}
				if c == `}` {
					depth--
					if depth == 0 {
						closed = true
						break
					}
				}
				j++
			}
			if !closed {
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
			expr_src := inner[start_idx..j]
			sp := position_at(base, inner, start_idx)
			e, es := parse_expr_source(expr_src, sp, filename, lines)
			errs << es
			segs << StringSeg(StrExpr{
				expr: e
			})
			i = j + 1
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
