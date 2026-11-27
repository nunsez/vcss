module vcss

import math
import os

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
	index   map[string]int
}

struct CachedSegments {
	segs []StringSeg
	errs []CompileError
}

struct CachedExpr {
	expr Expr
	errs []CompileError
}

fn token_cache_key(t Token) string {
	return '${t.source}\x00${t.inner_span.offset}\x00${t.inner}'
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
	filename      string
	lines         []string
	scopes        []map[string]Value
	scope_pool    []map[string]Value
	load_stack    []string
	root          string
	no_io         bool
	flatten       bool
	loaded_bytes  int
	mixins        map[string]MixinDir
	segment_cache map[string]CachedSegments
	expr_cache    map[string]CachedExpr
	mixin_depth   int
	deps          []string
	deps_seen     map[string]bool
	steps         int
}

fn (mut ctx EvalCtx) add_dep(path string) {
	if path == '' || path == '<stdin>' {
		return
	}
	resolved := if os.exists(path) { os.real_path(path) } else { os.norm_path(os.abs_path(path)) }
	if resolved in ctx.deps_seen {
		return
	}
	ctx.deps_seen[resolved] = true
	ctx.deps << resolved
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
	if ctx.scope_pool.len > 0 {
		ctx.scopes << ctx.scope_pool.pop()
	} else {
		ctx.scopes << map[string]Value{}
	}
}

fn (mut ctx EvalCtx) pop_scope() {
	if ctx.scopes.len > 1 {
		mut scope := ctx.scopes.pop()
		scope.clear()
		ctx.scope_pool << scope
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
			mut index := map[string]int{}
			for ent in e.entries {
				if entries.len >= max_collection_items {
					return ctx.err(e.span, .type_, 'map has too many entries (max ${max_collection_items})')
				}
				k := ctx.eval_expr(ent.key)!
				ks := map_key(k)
				if ks != '' {
					if ks in index {
						return ctx.err(expr_span(ent.key), .name, 'duplicate map key')
					}
				} else {
					for ex in entries {
						eq := values_equal(k, ex.key) or { false }
						if eq {
							return ctx.err(expr_span(ent.key), .name, 'duplicate map key')
						}
					}
				}
				v := ctx.eval_expr(ent.value)!
				if ks != '' {
					index[ks] = entries.len
				}
				entries << VMapEntry{
					key:   k
					value: v
				}
			}
			return Value(VMap{
				entries: entries
				index:   index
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
			if e.is_slice && e.slice.len == 2 {
				cur = ctx.slice_value(cur, e.slice[0], e.slice[1], e.span)!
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
		ArithExpr {
			return ctx.eval_arith(e)
		}
		InvalidExpr {
			return ctx.err(e.span, .parse, 'invalid expression')
		}
	}
}

fn arith_precedence(op string) int {
	if op == '*' || op == '/' || op == '%' {
		return 2
	}
	return 1
}

fn number_text(value f64, unit string) string {
	mut v := value
	if math.abs(v) < 1e15 {
		v = math.round(v * 1e10) / 1e10
	}
	mut s := v.str()
	if s.ends_with('.0') {
		s = s[..s.len - 2]
	}
	return s + unit
}

fn (mut ctx EvalCtx) eval_arith(e ArithExpr) !Value {
	mut values := []Value{}
	mut ops := []string{}
	values << ctx.eval_expr(e.terms[0])!
	for i, op in e.ops {
		for ops.len > 0 && arith_precedence(ops.last()) >= arith_precedence(op) {
			r := values.pop()
			l := values.pop()
			o := ops.pop()
			values << ctx.apply_arith(o, l, r, e.span)!
		}
		ops << op
		values << ctx.eval_expr(e.terms[i + 1])!
	}
	for ops.len > 0 {
		r := values.pop()
		l := values.pop()
		o := ops.pop()
		values << ctx.apply_arith(o, l, r, e.span)!
	}
	return values[0]
}

fn (mut ctx EvalCtx) apply_arith(op string, a Value, b Value, span Span) !Value {
	an := value_as_number(a) or {
		return ctx.err(span, .type_, 'arithmetic requires numbers')
	}
	bn := value_as_number(b) or {
		return ctx.err(span, .type_, 'arithmetic requires numbers')
	}
	mut unit := ''
	mut value := f64(0)
	match op {
		'+', '-' {
			unit = an.unit
			if an.unit != bn.unit {
				if an.value == 0 && an.unit == '' {
					unit = bn.unit
				} else if bn.value == 0 && bn.unit == '' {
					unit = an.unit
				} else {
					return ctx.err(span, .type_,
						'cannot add/subtract numbers with different units: "${an.unit}" and "${bn.unit}"')
				}
			}
			value = if op == '+' { an.value + bn.value } else { an.value - bn.value }
		}
		'*' {
			if an.unit != '' && bn.unit != '' {
				return ctx.err(span, .type_, 'multiplication requires at least one unitless operand')
			}
			unit = if an.unit != '' { an.unit } else { bn.unit }
			value = an.value * bn.value
		}
		'/' {
			if bn.value == 0 {
				return ctx.err(span, .type_, 'division by zero')
			}
			if bn.unit != '' {
				if an.unit != bn.unit {
					return ctx.err(span, .type_,
						'cannot divide numbers with different units: "${an.unit}" and "${bn.unit}"')
				}
				unit = ''
			} else {
				unit = an.unit
			}
			value = an.value / bn.value
		}
		'%' {
			if an.unit != '' || bn.unit != '' {
				return ctx.err(span, .type_, 'modulo requires unitless operands')
			}
			if !is_safe_int(an.value) || !is_safe_int(bn.value)
				|| an.value != f64(int(an.value)) || bn.value != f64(int(bn.value)) {
				return ctx.err(span, .type_, 'modulo requires integer operands')
			}
			if int(bn.value) == 0 {
				return ctx.err(span, .type_, 'modulo by zero')
			}
			value = f64(int(an.value) % int(bn.value))
		}
		else {
			return ctx.err(span, .type_, 'unknown arithmetic operator "${op}"')
		}
	}
	if !math.is_finite(value) {
		return ctx.err(span, .type_, 'arithmetic overflow')
	}
	return Value(VNumber{
		text:  number_text(value, unit)
		value: value
		unit:  unit
	})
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

fn map_key(v Value) string {
	match v {
		VNumber { return 'n:' + v.text }
		VText { return 't:' + v.text }
		else { return '' }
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
			mut i := int(n.value)
			if i < 0 {
				i = coll.items.len + i + 1
			}
			if i < 1 || i > coll.items.len {
				return ctx.err(span, .name, 'list index ${i} is out of range (1..${coll.items.len})')
			}
			return coll.items[i - 1]
		}
		VMap {
			k := map_key(key)
			if k != '' && k in coll.index {
				return coll.entries[coll.index[k]].value
			}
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

fn (mut ctx EvalCtx) slice_value(coll Value, start_expr Expr, end_expr Expr, span Span) !Value {
	list := match coll {
		VList { coll }
		else {
			return ctx.err(span, .type_, 'cannot slice a scalar value')
		}
	}
	start_v := ctx.eval_expr(start_expr)!
	end_v := ctx.eval_expr(end_expr)!
	start_n := value_as_number(start_v) or {
		return ctx.err(span, .type_, 'slice bounds must be numbers')
	}
	end_n := value_as_number(end_v) or {
		return ctx.err(span, .type_, 'slice bounds must be numbers')
	}
	if start_n.unit != '' || end_n.unit != '' {
		return ctx.err(span, .type_, 'slice bounds must be unitless integers')
	}
	if !is_safe_int(start_n.value) || !is_safe_int(end_n.value)
		|| start_n.value != f64(int(start_n.value)) || end_n.value != f64(int(end_n.value)) {
		return ctx.err(span, .type_, 'slice bounds must be integers')
	}
	mut start := int(start_n.value)
	mut end := int(end_n.value)
	if start < 0 {
		start = list.items.len + start + 1
	}
	if end < 0 {
		end = list.items.len + end + 1
	}
	if start < 1 || end > list.items.len || start > end {
		return ctx.err(span, .name,
			'slice ${start}..${end} is out of range (1..${list.items.len})')
	}
	return Value(VList{
		items: list.items[start - 1..end].clone()
	})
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
	key := token_cache_key(t)
	mut e := Expr(InvalidExpr{})
	mut errs := []CompileError{}
	if key in ctx.expr_cache {
		cached := ctx.expr_cache[key]
		e = cached.expr
		errs = cached.errs
	} else {
		e, errs = parse_expr_source(t.inner, t.inner_span, t.source, ctx.lines)
		ctx.expr_cache[key] = CachedExpr{
			expr: e
			errs: errs
		}
	}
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
			if i + 2 < text.len && text[i + 1] == `#` && text[i + 2] == `{` {
				mut depth := 1
				i += 3
				for i < text.len && depth > 0 {
					if text[i] == `{` {
						depth++
					} else if text[i] == `}` {
						depth--
					}
					i++
				}
				continue
			}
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

fn (mut ctx EvalCtx) cached_segments(t Token) CachedSegments {
	key := token_cache_key(t)
	if key in ctx.segment_cache {
		return ctx.segment_cache[key]
	}
	segs, errs := split_segments_source(t.inner, t.inner_span, t.source, ctx.lines)
	cached := CachedSegments{
		segs: segs
		errs: errs
	}
	ctx.segment_cache[key] = cached
	return cached
}

fn (mut ctx EvalCtx) resolve_string_token(t Token) !string {
	cached := ctx.cached_segments(t)
	if cached.errs.len > 0 {
		return IError(CompileErrors{
			errors: cached.errs
		})
	}
	segs := cached.segs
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
	cached := ctx.cached_segments(t)
	if cached.errs.len > 0 {
		return IError(CompileErrors{
			errors: cached.errs
		})
	}
	segs := cached.segs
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

fn tokens_need_resolve(tokens []Token) bool {
	for t in tokens {
		if t.kind == .interp || t.kind == .str_lit || t.kind == .url {
			if t.kind != .str_lit && t.kind != .url {
				return true
			}
			if has_unescaped_interp(t.inner) {
				return true
			}
		}
		if t.kind == .punct && t.text == '$' {
			return true
		}
	}
	return false
}

fn (mut ctx EvalCtx) resolve_tokens(tokens []Token, kind TokenContext) ![]Token {
	if !tokens_need_resolve(tokens) {
		return tokens
	}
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
		if c == `&` && in_bracket == 0 && !ctx.flatten {
			if i + 1 < text.len && is_ident_char(rune(text[i + 1])) {
				return ctx.err(span, .unsupported,
					'`&` concatenation (BEM) requires --flatten')
			}
		}
		i++
	}
}

fn (mut ctx EvalCtx) eval_items(items []Node, opts EvalOpts) ![]Node {
	mut out := []Node{}
	for n in items {
		ctx.steps++
		if ctx.steps > max_eval_steps {
			return ctx.err(node_span(n), .type_, 'evaluation step limit exceeded (max ${max_eval_steps})')
		}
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
					source:  ctx.filename
					layout:  n.layout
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
					source:  ctx.filename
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
					source:   ctx.filename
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
			MixinDir {
				if opts.container != 'root' || ctx.scopes.len != 1 {
					return ctx.err(n.span, .structure,
						'mixin definitions are only allowed at the top level')
				}
				if n.name in ctx.mixins {
					return ctx.err(n.span, .name, 'mixin "${n.name}" is already defined')
				}
				ctx.mixins[n.name] = n
			}
			IncludeDir {
				if n.name !in ctx.mixins {
					return ctx.err(n.span, .name, 'unknown mixin "${n.name}"')
				}
				def := ctx.mixins[n.name]
				mut required := 0
				for param in def.params {
					if !param.has_default {
						required++
					}
				}
				if n.args.len < required {
					return ctx.err(n.span, .type_,
						'mixin "${n.name}" expects at least ${required} argument(s), got ${n.args.len}')
				}
				if n.args.len > def.params.len {
					return ctx.err(n.span, .type_,
						'mixin "${n.name}" expects at most ${def.params.len} argument(s), got ${n.args.len}')
				}
				mut values := []Value{}
				for arg in n.args {
					values << ctx.eval_expr(arg)!
				}
				old_scopes := ctx.scopes
				ctx.scopes = [old_scopes[0], map[string]Value{}]
				for i, param in def.params {
					if i < values.len {
						ctx.scopes[1][param.name] = values[i]
					} else {
						v := ctx.eval_expr(param.default) or {
							ctx.scopes = old_scopes
							return err
						}
						ctx.scopes[1][param.name] = v
					}
				}
				ctx.mixin_depth++
				if ctx.mixin_depth > 32 {
					ctx.mixin_depth--
					ctx.scopes = old_scopes
					return ctx.err(n.span, .structure, 'mixin nesting is too deep (max 32)')
				}
				body := ctx.eval_items(def.body, opts) or {
					ctx.mixin_depth--
					ctx.scopes = old_scopes
					return err
				}
				ctx.mixin_depth--
				ctx.scopes = old_scopes
				out << body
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

fn node_span(n Node) Span {
	match n {
		VarDecl { return n.span }
		Rule { return n.span }
		Declaration { return n.span }
		CommentNode { return n.span }
		AtRule { return n.span }
		RawNode { return n.span }
		else { return Span{} }
	}
}
