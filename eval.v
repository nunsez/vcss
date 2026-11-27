module vcss

// Value is a runtime value (§6). There are no booleans: comparisons only live
// inside @if / @else if.
pub type Value = VNumber | VText | VList | VMap

pub struct VNumber {
pub:
	text  string
	value f64
	unit  string
}

pub struct VText {
pub:
	text string
}

pub struct VList {
pub:
	items []Value
}

pub struct VMapEntry {
pub:
	key   Value
	value Value
}

pub struct VMap {
pub:
	entries []VMapEntry
}

enum TokenContext {
	selector
	property
	value
}

struct EvalOpts {
	rule_depth int
	container  string // root | rule | group | keyframes | other
}

struct EvalCtx {
mut:
	filename     string
	lines        []string
	scopes       []map[string]Value
	load_stack   []string
	root         string
	no_io        bool
	loaded_bytes int
}

fn (ctx &EvalCtx) line_text(line int) string {
	if line >= 1 && line <= ctx.lines.len {
		return ctx.lines[line - 1]
	}
	return ''
}

fn (ctx &EvalCtx) err(span Span, cat ErrCategory, msg string) IError {
	return IError(CompileErrors{
		errors: [CompileError{
			path:     ctx.filename
			span:     span
			category: cat
			message:  msg
			snippet:  ctx.line_text(span.line)
		}]
	})
}

fn (mut ctx EvalCtx) push_scope() {
	ctx.scopes << map[string]Value{}
}

fn (mut ctx EvalCtx) pop_scope() {
	if ctx.scopes.len > 1 {
		ctx.scopes.pop()
	}
}

fn (ctx &EvalCtx) lookup(name string) ?Value {
	for i := ctx.scopes.len - 1; i >= 0; i-- {
		if name in ctx.scopes[i] {
			return ctx.scopes[i][name] or { continue }
		}
	}
	return none
}

fn (mut ctx EvalCtx) assign(name string, v Value) {
	ctx.scopes[ctx.scopes.len - 1][name] = v
}

fn (ctx &EvalCtx) value_to_text(v Value, span Span) !string {
	match v {
		VNumber {
			return v.text
		}
		VText {
			return v.text
		}
		VList {
			return ctx.err(span, .type_, 'expected a scalar value (number or text), got a list')
		}
		VMap {
			return ctx.err(span, .type_, 'expected a scalar value (number or text), got a map')
		}
	}
}

fn values_equal(a Value, b Value) !bool {
	match a {
		VNumber {
			match b {
				VNumber {
					ua := a.unit
					ub := b.unit
					if ua != ub {
						if ua == '' && a.value == 0 {
							// zero without unit is compatible with any unit
						} else if ub == '' && b.value == 0 {
							// ditto
						} else {
							return error('cannot compare numbers with different units: "${a.unit}" and "${b.unit}"')
						}
					}
					return a.value == b.value
				}
				else {
					return false
				}
			}
		}
		VText {
			match b {
				VText {
					return a.text == b.text
				}
				else {
					return false
				}
			}
		}
		VList {
			match b {
				VList {
					return error('lists cannot be compared in v1')
				}
				else {
					return false
				}
			}
		}
		VMap {
			return error('maps cannot be compared')
		}
	}
}

fn compare_numbers(a VNumber, b VNumber) !int {
	if a.unit != b.unit {
		if a.unit == '' && a.value == 0 {
			// compatible
		} else if b.unit == '' && b.value == 0 {
			// compatible
		} else {
			return error('cannot compare numbers with different units: "${a.unit}" and "${b.unit}"')
		}
	}
	if a.value < b.value {
		return -1
	}
	if a.value > b.value {
		return 1
	}
	return 0
}

fn is_safe_int(f f64) bool {
	return f >= -9007199254740991.0 && f <= 9007199254740991.0
}

fn value_as_number(v Value) ?VNumber {
	match v {
		VNumber {
			return v
		}
		else {
			return none
		}
	}
}

fn (mut ctx EvalCtx) eval_expr(e Expr) !Value {
	match e {
		NumberVal {
			return Value(VNumber{
				text:  e.text
				value: e.value
				unit:  e.unit
			})
		}
		TextVal {
			return Value(VText{
				text: e.text
			})
		}
		HashVal {
			return Value(VText{
				text: e.text
			})
		}
		StringLit {
			mut s := ''
			for seg in e.segments {
				match seg {
					StrText {
						s += seg.text
					}
					StrExpr {
						v := ctx.eval_expr(seg.expr)!
						s += ctx.value_to_text(v, expr_span(seg.expr))!
					}
				}
			}
			return Value(VText{
				text: s
			})
		}
		ListVal {
			mut items := []Value{}
			for it in e.items {
				if it is RangeVal {
					rv := ctx.eval_expr(it)!
					match rv {
						VList {
							for x in rv.items {
								items << x
							}
						}
						else {}
					}
				} else {
					items << ctx.eval_expr(it)!
				}
			}
			return Value(VList{
				items: items
			})
		}
		MapVal {
			mut entries := []VMapEntry{}
			for ent in e.entries {
				k := ctx.eval_expr(ent.key)!
				mut dup := false
				for ex in entries {
					eq := values_equal(k, ex.key) or { false }
					if eq {
						dup = true
						break
					}
				}
				if dup {
					return ctx.err(expr_span(ent.key), .name, 'duplicate map key')
				}
				v := ctx.eval_expr(ent.value)!
				entries << VMapEntry{
					key:   k
					value: v
				}
			}
			return Value(VMap{
				entries: entries
			})
		}
		RefExpr {
			v := ctx.lookup(e.name) or {
				return ctx.err(e.span, .name, 'variable $${e.name} is not defined')
			}
			mut cur := v
			for idx in e.index {
				k := ctx.eval_expr(idx)!
				cur = ctx.index_value(cur, k, e.span)!
			}
			return cur
		}
		RangeVal {
			s := ctx.eval_range_bound(e.start)!
			en := ctx.eval_range_bound(e.end)!
			if s.unit != '' || en.unit != '' {
				return ctx.err(e.span, .structure, 'range bounds must be unitless integers')
			}
			if !is_safe_int(s.value) || !is_safe_int(en.value) {
				return ctx.err(e.span, .structure, 'range bounds are out of range')
			}
			if s.value != f64(int(s.value)) || en.value != f64(int(en.value)) {
				return ctx.err(e.span, .structure, 'range bounds must be integers')
			}
			si := int(s.value)
			ei := int(en.value)
			if si > ei {
				return ctx.err(e.span, .structure, 'range start must not be greater than its end')
			}
			if ei - si + 1 > 10000 {
				return ctx.err(e.span, .structure, 'range is too long (max 10000 elements)')
			}
			mut items := []Value{}
			for k := si; k <= ei; k++ {
				items << Value(VNumber{
					text:  '${k}'
					value: f64(k)
					unit:  ''
				})
			}
			return Value(VList{
				items: items
			})
		}
		InvalidExpr {
			return ctx.err(e.span, .parse, 'invalid expression')
		}
	}
}

fn (mut ctx EvalCtx) eval_range_bound(b RangeBound) !VNumber {
	match b {
		NumberVal {
			return VNumber{
				text:  b.text
				value: b.value
				unit:  b.unit
			}
		}
		RefExpr {
			v := ctx.eval_expr(Expr(b))!
			n := value_as_number(v) or {
				return ctx.err(b.span, .type_, 'range bound must be a number')
			}
			return n
		}
	}
}

fn (mut ctx EvalCtx) index_value(coll Value, key Value, span Span) !Value {
	match coll {
		VList {
			n := value_as_number(key) or {
				return ctx.err(span, .type_, 'list index must be a number')
			}
			if n.unit != '' {
				return ctx.err(span, .type_, 'list index must be a unitless integer')
			}
			if !is_safe_int(n.value) {
				return ctx.err(span, .name, 'list index is out of range')
			}
			if n.value != f64(int(n.value)) {
				return ctx.err(span, .type_, 'list index must be an integer')
			}
			i := int(n.value)
			if i < 1 || i > coll.items.len {
				return ctx.err(span, .name, 'list index ${i} is out of range (1..${coll.items.len})')
			}
			return coll.items[i - 1]
		}
		VMap {
			for ent in coll.entries {
				eq := values_equal(key, ent.key) or { false }
				if eq {
					return ent.value
				}
			}
			return ctx.err(span, .name, 'map key not found')
		}
		else {
			return ctx.err(span, .type_, 'cannot index a scalar value')
		}
	}
}

fn (mut ctx EvalCtx) eval_condition(c Condition) !bool {
	match c {
		CmpCond {
			l := ctx.eval_expr(c.left)!
			r := ctx.eval_expr(c.right)!
			match c.op {
				'==' {
					return values_equal(l, r) or { return ctx.err(c.span, .type_, err.msg()) }
				}
				'!=' {
					eq := values_equal(l, r) or { return ctx.err(c.span, .type_, err.msg()) }
					return !eq
				}
				'<', '>', '<=', '>=' {
					ln := value_as_number(l) or {
						return ctx.err(c.span, .type_, 'ordering comparison requires numbers')
					}
					rn := value_as_number(r) or {
						return ctx.err(c.span, .type_, 'ordering comparison requires numbers')
					}
					cmp := compare_numbers(ln, rn) or { return ctx.err(c.span, .type_, err.msg()) }
					match c.op {
						'<' { return cmp < 0 }
						'>' { return cmp > 0 }
						'<=' { return cmp <= 0 }
						else { return cmp >= 0 }
					}
				}
				else {
					return ctx.err(c.span, .parse, 'unknown comparison operator')
				}
			}
		}
		AndCond {
			for it in c.items {
				ok := ctx.eval_condition(it)!
				if !ok {
					return false
				}
			}
			return true
		}
		OrCond {
			for it in c.items {
				ok := ctx.eval_condition(it)!
				if ok {
					return true
				}
			}
			return false
		}
		NotCond {
			if c.inner.len == 0 {
				return ctx.err(c.span, .parse, 'invalid "not" condition')
			}
			inner := ctx.eval_condition(c.inner[0])!
			return !inner
		}
		InvalidCond {
			return ctx.err(c.span, .parse, 'invalid condition')
		}
	}
}

fn (mut ctx EvalCtx) eval_interp_token(t Token) !Value {
	e, errs := parse_expr_source(t.inner, t.inner_span, ctx.filename, ctx.lines)
	if errs.len > 0 {
		return IError(CompileErrors{
			errors: errs
		})
	}
	return ctx.eval_expr(e)
}

fn (ctx &EvalCtx) check_structure(text string, span Span) ! {
	mut paren := 0
	mut brack := 0
	mut in_q := u8(0)
	mut i := 0
	for i < text.len {
		c := text[i]
		if c == `\\` {
			i += 2
			continue
		}
		if c == `/` && i + 1 < text.len && text[i + 1] == `*` {
			i += 2
			for i + 1 < text.len {
				if text[i] == `*` && text[i + 1] == `/` {
					i += 2
					break
				}
				i++
			}
			continue
		}
		if in_q != 0 {
			if c == in_q {
				in_q = 0
			}
			i++
			continue
		}
		if c == `"` || c == `'` {
			in_q = c
			i++
			continue
		}
		if c == `;` || c == `{` || c == `}` {
			return ctx.err(span, .structure, 'interpolated value breaks the surrounding structure')
		}
		if c == `(` {
			paren++
		}
		if c == `)` {
			paren--
			if paren < 0 {
				return ctx.err(span, .structure, 'interpolated value breaks the surrounding structure')
			}
		}
		if c == `[` {
			brack++
		}
		if c == `]` {
			brack--
			if brack < 0 {
				return ctx.err(span, .structure, 'interpolated value breaks the surrounding structure')
			}
		}
		i++
	}
	if paren != 0 || brack != 0 || in_q != 0 {
		return ctx.err(span, .structure, 'interpolated value breaks the surrounding structure')
	}
}

fn (ctx &EvalCtx) check_string_insert(text string, quote string, span Span) ! {
	if quote == '' {
		return
	}
	q := quote[0]
	mut i := 0
	for i < text.len {
		if text[i] == `\\` {
			i += 2
			continue
		}
		if text[i] == q {
			return ctx.err(span, .structure, 'interpolated value contains the string delimiter')
		}
		i++
	}
}

fn (mut ctx EvalCtx) resolve_string_token(t Token) !string {
	segs, errs := split_segments_source(t.inner, t.inner_span, ctx.filename, ctx.lines)
	if errs.len > 0 {
		return IError(CompileErrors{
			errors: errs
		})
	}
	quote := if t.text.len > 0 { t.text[0..1] } else { '"' }
	mut b := quote
	for seg in segs {
		match seg {
			StrText {
				b += seg.text
			}
			StrExpr {
				v := ctx.eval_expr(seg.expr)!
				s := ctx.value_to_text(v, expr_span(seg.expr))!
				ctx.check_string_insert(s, quote, expr_span(seg.expr))!
				b += s
			}
		}
	}
	b += quote
	return b
}

fn (mut ctx EvalCtx) resolve_url_token(t Token) !string {
	segs, errs := split_segments_source(t.inner, t.inner_span, ctx.filename, ctx.lines)
	if errs.len > 0 {
		return IError(CompileErrors{
			errors: errs
		})
	}
	mut b := 'url('
	for seg in segs {
		match seg {
			StrText {
				b += seg.text
			}
			StrExpr {
				v := ctx.eval_expr(seg.expr)!
				s := ctx.value_to_text(v, expr_span(seg.expr))!
				ctx.check_structure(s, expr_span(seg.expr))!
				b += s
			}
		}
	}
	b += ')'
	return b
}

fn (mut ctx EvalCtx) resolve_tokens(tokens []Token, kind TokenContext) ![]Token {
	mut out := []Token{cap: tokens.len}
	for t in tokens {
		mut tok := t
		match t.kind {
			.punct {
				if t.text == '$' {
					return ctx.err(t.span, .unsupported, '`$var` is not allowed here; use `#{$var}`')
				}
			}
			.interp {
				v := ctx.eval_interp_token(t)!
				text := ctx.value_to_text(v, t.span)!
				if kind == .value {
					ctx.check_structure(text, t.span)!
				}
				tok = Token{
					kind:   .raw
					text:   text
					pre_ws: t.pre_ws
					span:   t.span
				}
			}
			.str_lit {
				tok.text = ctx.resolve_string_token(t)!
			}
			.url {
				tok.text = ctx.resolve_url_token(t)!
			}
			else {}
		}
		out << tok
	}
	return out
}

fn is_valid_ident(s string) bool {
	if s == '' || s == '-' || s == '--' {
		return false
	}
	r := s.runes()
	if !is_ident_start(r[0]) {
		return false
	}
	for i in 1 .. r.len {
		if !is_ident_char(r[i]) {
			return false
		}
	}
	return true
}

fn tokens_have_interp(tokens []Token) bool {
	for t in tokens {
		if t.kind == .interp {
			return true
		}
		if (t.kind == .str_lit || t.kind == .url) && has_unescaped_interp(t.inner) {
			return true
		}
	}
	return false
}

fn (ctx &EvalCtx) check_selector(tokens []Token, span Span) ! {
	text := tokens_text_strip_first(tokens)
	mut i := 0
	mut in_q := u8(0)
	mut in_bracket := 0
	for i < text.len {
		c := text[i]
		if in_q != 0 {
			if c == `\\` {
				i += 2
				continue
			}
			if c == in_q {
				in_q = 0
			}
			i++
			continue
		}
		if c == `\\` {
			i += 2
			continue
		}
		if c == `"` || c == `'` {
			in_q = c
			i++
			continue
		}
		if c == `/` && i + 1 < text.len && text[i + 1] == `*` {
			i += 2
			for i + 1 < text.len {
				if text[i] == `*` && text[i + 1] == `/` {
					i += 2
					break
				}
				i++
			}
			continue
		}
		if c == `[` {
			in_bracket++
			i++
			continue
		}
		if c == `]` {
			if in_bracket > 0 {
				in_bracket--
			}
			i++
			continue
		}
		if c == `&` && in_bracket == 0 {
			if i + 1 < text.len && is_ident_char(rune(text[i + 1])) {
				return ctx.err(span, .unsupported,
					'`&` concatenation (BEM) is not supported in v1; requires flatten mode (planned)')
			}
		}
		i++
	}
}

fn (mut ctx EvalCtx) eval_items(items []Node, opts EvalOpts) ![]Node {
	mut out := []Node{}
	for n in items {
		match n {
			VarDecl {
				if n.is_default {
					if _ := ctx.lookup(n.name) {
						continue
					}
				}
				v := ctx.eval_expr(n.expr)!
				ctx.assign(n.name, v)
			}
			Rule {
				prelude := ctx.resolve_tokens(n.prelude, .selector)!
				ctx.check_selector(prelude, n.span)!
				ctx.push_scope()
				body := ctx.eval_items(n.body, EvalOpts{
					rule_depth: opts.rule_depth + 1
					container:  'rule'
				}) or {
					ctx.pop_scope()
					return err
				}
				ctx.pop_scope()
				out << Node(Rule{
					span:    n.span
					prelude: prelude
					body:    body
				})
			}
			Declaration {
				if opts.container == 'root' {
					return ctx.err(n.span, .structure,
						'declaration is not allowed at the top level of a stylesheet')
				}
				if opts.container == 'keyframes' {
					return ctx.err(n.span, .structure,
						'declaration is not allowed directly inside @keyframes')
				}
				if opts.container == 'group' && opts.rule_depth == 0 {
					return ctx.err(n.span, .structure,
						'declaration is not allowed directly inside a group at-rule without a rule ancestor')
				}
				prelude := ctx.resolve_tokens(n.prelude, .property)!
				if tokens_have_interp(n.prelude) {
					prop := tokens_text_strip_first(prelude).trim_space()
					if !is_valid_ident(prop) {
						return ctx.err(n.span, .type_,
							'interpolated property name is not a valid identifier')
					}
				}
				value := ctx.resolve_tokens(n.value, .value)!
				out << Node(Declaration{
					span:    n.span
					prelude: prelude
					value:   value
				})
			}
			CommentNode {
				out << Node(n)
			}
			AtRule {
				prelude := ctx.resolve_tokens(n.prelude, .value)!
				mut body := []Node{}
				if n.has_body {
					name_lower := n.name.to_lower()
					container := if is_group_atrule(name_lower) {
						'group'
					} else if name_lower == 'keyframes' {
						'keyframes'
					} else {
						'other'
					}
					child := EvalOpts{
						rule_depth: opts.rule_depth
						container:  container
					}
					ctx.push_scope()
					body = ctx.eval_items(n.body, child) or {
						ctx.pop_scope()
						return err
					}
					ctx.pop_scope()
				}
				out << Node(AtRule{
					span:     n.span
					name:     n.name
					prelude:  prelude
					has_body: n.has_body
					body:     body
				})
			}
			LoadDir {
				res := ctx.handle_load(n, opts) or {
					return add_include(err, IncludeFrame{
						path: ctx.filename
						line: n.span.line
						col:  n.span.col
					})
				}
				out << res
			}
			WithDir {
				ctx.push_scope()
				body := ctx.eval_items(n.body, opts) or {
					ctx.pop_scope()
					return err
				}
				ctx.pop_scope()
				out << body
			}
			IfDir {
				for br in n.branches {
					mut take := true
					if cond := br.cond {
						take = ctx.eval_condition(cond)!
					}
					if take {
						body := ctx.eval_items(br.body, opts)!
						out << body
						break
					}
				}
			}
			EachDir {
				src := ctx.eval_expr(n.source)!
				match src {
					VList {
						for i, item in src.items {
							ctx.push_scope()
							if n.names.len >= 2 {
								ctx.assign(n.names[0], Value(VNumber{
									text:  '${i + 1}'
									value: f64(i + 1)
									unit:  ''
								}))
								ctx.assign(n.names[1], item)
							} else if n.names.len == 1 {
								ctx.assign(n.names[0], item)
							}
							body := ctx.eval_items(n.body, opts) or {
								ctx.pop_scope()
								return err
							}
							ctx.pop_scope()
							out << body
						}
					}
					VMap {
						for ent in src.entries {
							ctx.push_scope()
							if n.names.len >= 2 {
								ctx.assign(n.names[0], ent.key)
								ctx.assign(n.names[1], ent.value)
							} else if n.names.len == 1 {
								ctx.assign(n.names[0], ent.key)
							}
							body := ctx.eval_items(n.body, opts) or {
								ctx.pop_scope()
								return err
							}
							ctx.pop_scope()
							out << body
						}
					}
					else {
						return ctx.err(n.span, .type_, '@each source must be a list or a map')
					}
				}
			}
			ErrorDir {
				mut msg := ''
				for seg in n.segments {
					match seg {
						StrText {
							msg += seg.text
						}
						StrExpr {
							v := ctx.eval_expr(seg.expr)!
							msg += ctx.value_to_text(v, expr_span(seg.expr))!
						}
					}
				}
				return ctx.err(n.span, .user, msg)
			}
			RawNode {
				out << Node(n)
			}
		}
	}
	return out
}
