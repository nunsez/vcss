module vcss

import math
import strings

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

// decode_css_escapes resolves CSS escapes in a text value that is interpolated
// into an unquoted position: `\` followed by up to six hex digits is that code
// point, `\` followed by any other character is that character. The vcss-level
// `\#{` escape is kept as is, so a literal `#` survives in the emitted CSS.
fn decode_css_escapes(s string) string {
	if !s.contains('\\') {
		return s
	}
	runes := s.runes()
	mut b := strings.Builder{}
	mut i := 0
	for i < runes.len {
		r := runes[i]
		if r != `\\` {
			b.write_rune(r)
			i++
			continue
		}
		if i + 1 >= runes.len {
			b.write_rune(rune(0xfffd))
			break
		}
		if runes[i + 1] == `#` && i + 2 < runes.len && runes[i + 2] == `{` {
			b.write_rune(`#`)
			b.write_rune(`{`)
			i += 3
			continue
		}
		mut j := i + 1
		mut hex := ''
		for hex.len < 6 && j < runes.len && is_css_hex_digit(runes[j]) {
			hex += runes[j].str()
			j++
		}
		if hex != '' {
			if j < runes.len && is_css_space(runes[j]) {
				j += if runes[j] == `\r` && j + 1 < runes.len && runes[j + 1] == `\n` {
					2
				} else {
					1
				}
			}
			b.write_rune(css_escape_rune(hex.parse_int(16, 0) or { -1 }))
			i = j
			continue
		}
		next := runes[i + 1]
		if is_css_newline(next) {
			// A backslash before a newline is a line continuation.
			i += if next == `\r` && i + 2 < runes.len && runes[i + 2] == `\n` {
				3
			} else {
				2
			}
			continue
		}
		b.write_rune(next)
		i += 2
	}
	return b.str()
}

fn is_css_hex_digit(r rune) bool {
	return (r >= `0` && r <= `9`) || (r >= `a` && r <= `f`) || (r >= `A` && r <= `F`)
}

fn is_css_space(r rune) bool {
	return r == ` ` || r == `\t` || r == `\n` || r == `\r` || r == rune(0x0c)
}

fn is_css_newline(r rune) bool {
	return r == `\n` || r == `\r` || r == rune(0x0c)
}

// css_escape_rune maps an escape code point to a rune, replacing the code
// points CSS does not allow with U+FFFD.
fn css_escape_rune(cp i64) rune {
	if cp <= 0 || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff) {
		return rune(0xfffd)
	}
	return rune(int(cp))
}

// serialize_quoted renders a logical string as a CSS quoted string. The
// logical text is already decoded; this layer only escapes characters that
// would change the CSS structure.
fn serialize_quoted(s string, quote u8) string {
	runes := s.runes()
	mut b := strings.Builder{}
	for i, r in runes {
		if r == `\\` {
			b.write_string('\\\\')
		} else if r == quote {
			b.write_u8(`\\`)
			b.write_rune(r)
		} else if r == `\n` {
			b.write_string('\\a ')
		} else if r == `\r` {
			b.write_string('\\d ')
		} else if r == rune(0x0c) {
			b.write_string('\\c ')
		} else if r == rune(0) {
			b.write_string('\\fffd ')
		} else if r == `#` && i + 1 < runes.len && runes[i + 1] == `{` {
			b.write_string('\\#')
		} else {
			b.write_rune(r)
		}
	}
	return b.str()
}

// serialize_unquoted renders a logical string for a CSS value or selector.
// Structural characters are rejected by the checker before this function, so
// they are not escaped here.
fn serialize_unquoted(s string) string {
	runes := s.runes()
	mut b := strings.Builder{}
	for i, r in runes {
		if r == `\\` {
			b.write_string('\\\\')
		} else if r == `\n` {
			b.write_string('\\a ')
		} else if r == `\r` {
			b.write_string('\\d ')
		} else if r == rune(0x0c) {
			b.write_string('\\c ')
		} else if r == rune(0) {
			b.write_string('\\fffd ')
		} else if r == `#` && i + 1 < runes.len && runes[i + 1] == `{` {
			b.write_string('\\#')
		} else {
			b.write_rune(r)
		}
	}
	return b.str()
}

fn serialize_url_quoted(s string, quote u8) string {
	return serialize_quoted(s, quote)
}

// serialize_url_unquoted escapes the characters that cannot appear literally
// in a CSS url-token. Semicolons are allowed, which keeps data URLs working.
fn serialize_url_unquoted(s string) string {
	runes := s.runes()
	mut b := strings.Builder{}
	for i, r in runes {
		if r == `\\` {
			b.write_string('\\\\')
		} else if r == ` ` || r == `\t` {
			b.write_u8(`\\`)
			b.write_rune(r)
		} else if r == `\n` {
			b.write_string('\\a ')
		} else if r == `\r` {
			b.write_string('\\d ')
		} else if r == rune(0x0c) {
			b.write_string('\\c ')
		} else if r == rune(0) {
			b.write_string('\\fffd ')
		} else if r == `"` || r == `'` || r == `(` || r == `)` || r == `{` || r == `}`
			|| r == `#` && i + 1 < runes.len && runes[i + 1] == `{` {
			b.write_u8(`\\`)
			b.write_rune(r)
		} else {
			b.write_rune(r)
		}
	}
	return b.str()
}

// check_logical_structure validates a logical (decoded) text value before it
// is serialized into an unquoted position. A backslash is literal text here,
// not a CSS escape, so it must not hide a structural character.
fn (ctx &EvalCtx) check_logical_structure(text string, span Span) ! {
	if msg := validate_css_fragment(text, .logical) {
		return ctx.err(span, .structure, msg)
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
			match b {
				VMap {
					return error('maps cannot be compared')
				}
				else {
					return false
				}
			}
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

fn (mut ctx EvalCtx) eval_css_text(e CssTextVal) !Value {
	mut b := strings.Builder{}
	for idx, seg in e.segs {
		match seg {
			CssTokens {
				resolved := ctx.resolve_tokens(seg.tokens, true)!
				if idx == 0 {
					b.write_string(tokens_text_strip_first(resolved))
				} else {
					b.write_string(tokens_text(resolved))
				}
			}
			CssRef {
				mut v := Value(VText{})
				if seg.namespace != '' {
					v = ctx.lookup_module_var(seg.namespace, seg.name, seg.span)!
				} else {
					v = ctx.lookup(seg.name) or {
						return ctx.err(seg.span, .name, ctx.undefined_var_message(seg.name))
					}
					ctx.mark_used(seg.name)
				}
				if idx > 0 {
					b.write_string(seg.pre_ws)
				}
				b.write_string(ctx.substitution_text(v, seg.span, true)!)
			}
			CssInterp {
				v := ctx.eval_expr(seg.expr)!
				if idx > 0 {
					b.write_string(seg.pre_ws)
				}
				b.write_string(ctx.substitution_text(v, seg.span, true)!)
			}
		}
	}
	return Value(VText{
		text: b.str()
		raw:  true
	})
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
			return Value(VText{
				text: segments_text(mut ctx, e.segments)!
			})
		}
		RawLit {
			return Value(VText{
				text: raw_segments_text(mut ctx, e.segments)!
				raw:  true
			})
		}
		CssTextVal {
			return ctx.eval_css_text(e)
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
				if ks == '' {
					return ctx.err(expr_span(ent.key), .type_, 'map keys must be numbers or text')
				}
				if _ := map_entry_index(VMap{
					entries: entries
					index:   index
				}, k) {
					return ctx.err(expr_span(ent.key), .name, 'duplicate map key')
				}
				v := ctx.eval_expr(ent.value)!
				index[ks] = entries.len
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
		CallExpr {
			mut args := []Value{}
			for a in e.args {
				args << ctx.eval_expr(a)!
			}
			return ctx.call_builtin(e.namespace, e.name, args, e.span)
		}
		RefExpr {
			mut v := Value(VText{})
			if e.namespace != '' {
				v = ctx.lookup_module_var(e.namespace, e.name, e.span)!
			} else {
				v = ctx.lookup(e.name) or {
					return ctx.err(e.span, .name, ctx.undefined_var_message(e.name))
				}
				ctx.mark_used(e.name)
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
			if ei - si + 1 > max_range_items {
				return ctx.err(e.span, .structure, 'range is too long (max ${max_range_items} elements)')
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
		VNumber { return 'n:' + v.value.str() + ':' + v.unit }
		VText { return 't:' + v.text }
		else { return '' }
	}
}

fn zero_key_compatible(a Value, b Value) bool {
	match a {
		VNumber {
			match b {
				VNumber {
					return a.value == 0 && b.value == 0
						&& (a.unit == b.unit || a.unit == '' || b.unit == '')
				}
				else { return false }
			}
		}
		else { return false }
	}
}

// map_entry_index finds an entry by value semantics. The index is canonical,
// so equivalent spellings (`1`, `1.0`) share one slot and lookup stays O(1).
// Unitless zero is compatible with any unit, matching values_equal; that
// fallback only scans zero-valued entries.
fn map_entry_index(m VMap, key Value) ?int {
	k := map_key(key)
	if k != '' && k in m.index {
		return m.index[k]
	}
	match key {
		VNumber {
			if key.value == 0 {
				for i, ent in m.entries {
					if zero_key_compatible(key, ent.key) {
						return i
					}
				}
			}
		}
		else {}
	}
	return none
}

fn map_replace_at(mut entries []VMapEntry, mut index map[string]int, idx int, ent VMapEntry) {
	old_key := map_key(entries[idx].key)
	new_key := map_key(ent.key)
	if old_key != new_key {
		index.delete(old_key)
	}
	index[new_key] = idx
	entries[idx] = ent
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
			if idx := map_entry_index(coll, key) {
				return coll.entries[idx].value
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
	name := simple_ref_name(t.inner)
	if name != '' {
		if v := ctx.lookup(name) {
			ctx.mark_used(name)
			return v
		}
	}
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
	if msg := validate_css_fragment(text, .physical) {
		return ctx.err(span, .structure, msg)
	}
}

fn (ctx &EvalCtx) check_string_insert_byte(text string, q u8, span Span) ! {
	mut i := 0
	for i < text.len {
		if text[i] == `\\` {
			if i + 1 >= text.len {
				return ctx.err(span, .structure, 'interpolated value ends with a backslash')
			}
			i += 2
			continue
		}
		if text[i] == q {
			return ctx.err(span, .structure, 'interpolated value contains the string delimiter')
		}
		if text[i] == `\n` || text[i] == `\r` {
			return ctx.err(span, .structure, 'interpolated value contains a raw newline')
		}
		i++
	}
}

fn (ctx &EvalCtx) check_url_unquoted_insert(text string, span Span) ! {
	mut i := 0
	for i < text.len {
		c := text[i]
		if c == `\\` {
			if i + 1 >= text.len {
				return ctx.err(span, .structure, 'interpolated value ends with a backslash')
			}
			i += 2
			continue
		}
		if c == `;` {
			i++
			continue
		}
		if c == `"` || c == `'` || c == `(` || c == `)` || c == `{` || c == `}`
			|| c <= 0x20 || c == 0x7f {
			return ctx.err(span, .structure, 'interpolated value breaks the surrounding url()')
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
	q := quote[0]
	mut b := strings.Builder{}
	b.write_string(quote)
	for seg in segs {
		match seg {
			StrText {
				b.write_string(serialize_quoted(decode_css_escapes(seg.text), q))
			}
			StrExpr {
				v := ctx.eval_expr(seg.expr)!
				match v {
					VText {
						if v.raw {
							ctx.check_string_insert_byte(v.text, q, expr_span(seg.expr))!
							b.write_string(v.text)
						} else {
							b.write_string(serialize_quoted(v.text, q))
						}
					}
					else {
						text := ctx.value_to_text(v, expr_span(seg.expr))!
						b.write_string(serialize_quoted(text, q))
					}
				}
			}
		}
	}
	b.write_string(quote)
	return b.str()
}

fn (mut ctx EvalCtx) resolve_url_token(t Token) !string {
	cached := ctx.cached_segments(t)
	if cached.errs.len > 0 {
		return IError(CompileErrors{
			errors: cached.errs
		})
	}
	segs := cached.segs
	mut b := strings.Builder{}
	b.write_string('url(')
	mut quote := u8(0)
	for seg in segs {
		match seg {
			StrText {
				if name := find_bare_url_var(seg.text) {
					return ctx.err(t.span, .type_, 'bare `$${name}` is not substituted in url(); use `#{$${name}}`')
				}
				mut i := 0
				for i < seg.text.len {
					c := seg.text[i]
					if c == `\\` {
						i += 2
						continue
					}
					if quote != 0 {
						if c == quote {
							quote = 0
						}
					} else if c == `"` || c == `'` {
						quote = c
					}
					i++
				}
				b.write_string(seg.text)
			}
			StrExpr {
				v := ctx.eval_expr(seg.expr)!
				match v {
					VText {
						if v.raw {
							if quote != 0 {
								ctx.check_string_insert_byte(v.text, quote, expr_span(seg.expr))!
							} else {
								ctx.check_url_unquoted_insert(v.text, expr_span(seg.expr))!
							}
							b.write_string(v.text)
						} else if quote != 0 {
							b.write_string(serialize_url_quoted(v.text, quote))
						} else {
							b.write_string(serialize_url_unquoted(v.text))
						}
					}
					else {
						text := ctx.value_to_text(v, expr_span(seg.expr))!
						if quote != 0 {
							b.write_string(serialize_url_quoted(text, quote))
						} else {
							b.write_string(serialize_url_unquoted(text))
						}
					}
				}
			}
		}
	}
	if quote != 0 {
		return ctx.err(t.span, .structure, 'unclosed string in url()')
	}
	b.write_u8(`)`)
	return b.str()
}

// find_bare_url_var reports a `$name` outside quotes in url(), where only `#{}`
// is substituted. A quoted `"$name"` stays literal.
fn find_bare_url_var(s string) ?string {
	mut i := 0
	mut quote := u8(0)
	for i < s.len {
		c := s[i]
		if quote != 0 {
			if c == `\\` {
				i += 2
				continue
			}
			if c == quote {
				quote = 0
			}
			i++
			continue
		}
		if c == `"` || c == `'` {
			quote = c
			i++
			continue
		}
		if c == `\\` {
			i += 2
			continue
		}
		if c == `$` && i + 1 < s.len && byte_is_ident_start(s[i + 1]) {
			mut j := i + 1
			for j < s.len && byte_is_ident_char(s[j]) {
				j++
			}
			return s[i + 1..j]
		}
		i++
	}
	return none
}

fn byte_is_ident_start(b u8) bool {
	return b == `_` || (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`)
}

fn byte_is_ident_char(b u8) bool {
	return byte_is_ident_start(b) || (b >= `0` && b <= `9`) || b == `-`
}

fn (mut ctx EvalCtx) resolve_raw_token(t Token) !string {
	cached := ctx.cached_segments(t)
	if cached.errs.len > 0 {
		return IError(CompileErrors{
			errors: cached.errs
		})
	}
	return raw_segments_text(mut ctx, cached.segs)
}

fn tokens_need_resolve(tokens []Token) bool {
	for t in tokens {
		if t.kind == .raw_lit {
			return true
		}
		if t.kind == .interp {
			return true
		}
		if t.kind == .str_lit || t.kind == .url {
			if has_unescaped_interp(t.inner) {
				return true
			}
		}
		if t.kind == .url {
			if _ := find_bare_url_var(t.inner) {
				return true
			}
		}
		if t.kind == .punct && t.text == '$' {
			return true
		}
	}
	return false
}

// substitution_text serializes a substituted value for a CSS text position.
// Both `$var` and `#{$var}` go through this, so the type and structure rules
// cannot diverge between the two spellings.
fn (ctx &EvalCtx) substitution_text(v Value, span Span, check_value bool) !string {
	text := ctx.value_to_text(v, span)!
	if v is VText {
		if v.raw {
			// Raw CSS text is emitted verbatim: no escaping and no structure
			// check. The author opted out of both.
			return text
		}
		if check_value {
			ctx.check_logical_structure(text, span)!
		}
		return serialize_unquoted(text)
	}
	if check_value {
		ctx.check_structure(text, span)!
	}
	return text
}

fn (mut ctx EvalCtx) resolve_fragment_node(src &CssTree, id i32, next_id i32, check_value bool, mut out CssTree) !i32 {
	n := src.node(id)
	match n.kind {
		.lang_ref {
			if n.bridge < 0 || int(n.bridge) >= src.bridges.len {
				return ctx.err(n.span, .structure, 'invalid variable bridge')
			}
			b := src.bridges[int(n.bridge)]
			if check_value && next_id >= 0 {
				next := src.node(next_id)
				if next.kind == .simple_block && next.text == '[' && next.pre_ws == '' {
					mut hint := '#{'
					if b.namespace != '' {
						hint += '${b.namespace}.'
					}
					hint += '$' + b.name + '[...]}'
					return ctx.err(next.span, .parse,
						'indexing in a value position requires #{}; write ${hint}')
				}
			}
			mut v := Value(VText{})
			if b.namespace != '' {
				v = ctx.lookup_module_var(b.namespace, b.name, b.span)!
			} else {
				v = ctx.lookup(b.name) or {
					return ctx.err(b.span, .name, ctx.undefined_var_message(b.name))
				}
				ctx.mark_used(b.name)
			}
			text := ctx.substitution_text(v, b.span, check_value)!
			tok := Token{
				kind:   .raw
				text:   text
				pre_ws: n.pre_ws
				span:   b.span
				source: n.source
			}
			nn := CvNode{
				kind:       .preserved_token
				token_kind: .delim
				text:       text
				pre_ws:     n.pre_ws
				pos:        n.pos
				span:       b.span
				source:     n.source
				token:      tok
			}
			out.nodes << nn
			return i32(out.nodes.len - 1)
		}
		.lang_interp {
			if n.bridge < 0 || int(n.bridge) >= src.bridges.len {
				return ctx.err(n.span, .structure, 'invalid interpolation bridge')
			}
			b := src.bridges[int(n.bridge)]
			v := ctx.eval_interp_token(b.token)!
			text := ctx.substitution_text(v, b.span, check_value)!
			tok := Token{
				kind:   .raw
				text:   text
				pre_ws: n.pre_ws
				span:   b.span
				source: n.source
			}
			nn := CvNode{
				kind:       .preserved_token
				token_kind: .delim
				text:       text
				pre_ws:     n.pre_ws
				pos:        n.pos
				span:       b.span
				source:     n.source
				token:      tok
			}
			out.nodes << nn
			return i32(out.nodes.len - 1)
		}
		.preserved_token {
			mut nn := *n
			t := n.token
			if t.kind == .str_lit && has_unescaped_interp(t.inner) {
				text := ctx.resolve_string_token(t)!
				nn.text = text
				nn.token.text = text
			} else if t.kind == .raw_lit {
				text := ctx.resolve_raw_token(t)!
				nn.text = text
				nn.token.text = text
			} else if t.kind == .url
				&& (has_unescaped_interp(t.inner) || find_bare_url_var(t.inner) != none) {
				text := ctx.resolve_url_token(t)!
				nn.text = text
				nn.token.text = text
			}
			out.nodes << nn
			return i32(out.nodes.len - 1)
		}
		.function, .simple_block {
			children := src.children_of(n)
			mut ids := []i32{cap: children.len}
			for i, child in children {
				next := if i + 1 < children.len { children[i + 1] } else { i32(-1) }
				ids << ctx.resolve_fragment_node(src, child, next, check_value, mut out)!
			}
			start := i32(out.children.len)
			out.children << ids
			mut nn := *n
			nn.children_start = start
			nn.children_count = i32(ids.len)
			out.nodes << nn
			return i32(out.nodes.len - 1)
		}
	}
}

// resolve_fragment substitutes language bridges and interpolated strings in a
// component-value fragment, returning a tree with only preserved CSS values.
fn (mut ctx EvalCtx) resolve_fragment(f CssFragment, check_value bool) !CssFragment {
	if !fragment_has_substitution(f) {
		return f
	}
	mut out := CssTree{
		src: f.tree.src
	}
	mut ids := []i32{}
	children := if f.tree.root_count > 0 && f.tree.root_start >= 0 {
		start := int(f.tree.root_start)
		mut end := start + int(f.tree.root_count)
		if end > f.tree.children.len {
			end = f.tree.children.len
		}
		f.tree.children[start..end]
	} else {
		[]i32{}
	}
	for i, child in children {
		next := if i + 1 < children.len { children[i + 1] } else { i32(-1) }
		ids << ctx.resolve_fragment_node(&f.tree, child, next, check_value, mut out)!
	}
	out.root_start = i32(out.children.len)
	out.children << ids
	out.root_count = i32(ids.len)
	return CssFragment{
		tree: out
	}
}

fn (mut ctx EvalCtx) resolve_tokens(tokens []Token, check_value bool) ![]Token {
	if !tokens_need_resolve(tokens) {
		return tokens
	}
	mut out := []Token{cap: tokens.len}
	mut i := 0
	for i < tokens.len {
		t := tokens[i]
		mut tok := t
		mut consumed := 1
		match t.kind {
			.punct {
				// `$name` in a CSS text position substitutes the variable. A lone
				// `$` is left as text: `[href$=".pdf"]` is valid CSS.
				if t.text == '$' && i + 1 < tokens.len && tokens[i + 1].kind == .ident
					&& tokens[i + 1].pre_ws == '' {
					name := tokens[i + 1].text
					qualified := i >= 2 && t.pre_ws == '' && tokens[i - 1].kind == .punct
						&& tokens[i - 1].text == '.' && tokens[i - 1].pre_ws == ''
						&& tokens[i - 2].kind == .ident && out.len >= 2
						&& out[out.len - 1].kind == .punct && out[out.len - 1].text == '.'
						&& out[out.len - 2].kind == .ident
						&& out[out.len - 2].text == tokens[i - 2].text
					ns := if qualified { tokens[i - 2].text } else { '' }
					if check_value && i + 2 < tokens.len && tokens[i + 2].kind == .punct
						&& tokens[i + 2].text == '[' && tokens[i + 2].pre_ws == '' {
						mut hint := '#{'
						if ns != '' {
							hint += '${ns}.'
						}
						hint += '$' + name + '[...]}'
						return ctx.err(tokens[i + 2].span, .parse,
							'indexing in a value position requires #{}; write ${hint}')
					}
					mut v := Value(VText{})
					mut sub_span := t.span
					mut sub_pre_ws := t.pre_ws
					if qualified {
						v = ctx.lookup_module_var(ns, name, t.span)!
						// The namespace and dot are already in `out`; drop them
						// and put the value in their place.
						out.pop()
						out.pop()
						sub_span = tokens[i - 2].span
						sub_pre_ws = tokens[i - 2].pre_ws
					} else {
						v = ctx.lookup(name) or {
							return ctx.err(t.span, .name, ctx.undefined_var_message(name))
						}
						ctx.mark_used(name)
					}
					tok = Token{
						kind:   .raw
						text:   ctx.substitution_text(v, sub_span, check_value)!
						pre_ws: sub_pre_ws
						span:   sub_span
						source: if qualified { tokens[i - 2].source } else { t.source }
					}
					consumed = 2
				}
			}
			.interp {
				v := ctx.eval_interp_token(t)!
				tok = Token{
					kind:   .raw
					text:   ctx.substitution_text(v, t.span, check_value)!
					pre_ws: t.pre_ws
					span:   t.span
					source: t.source
				}
			}
			.str_lit {
				// A plain string in CSS text is opaque. Only rebuild it when it
				// contains interpolation; otherwise a `$` elsewhere in the same
				// value would strip its quotes or normalize its escapes.
				if has_unescaped_interp(t.inner) {
					tok.text = ctx.resolve_string_token(t)!
				}
			}
			.raw_lit {
				tok.text = ctx.resolve_raw_token(t)!
			}
			.url {
				if has_unescaped_interp(t.inner) || find_bare_url_var(t.inner) != none {
					tok.text = ctx.resolve_url_token(t)!
				}
			}
			else {}
		}
		out << tok
		i += consumed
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
	if r[0] == `-` && r.len > 1 && is_digit(r[1]) {
		return false
	}
	for i in 1 .. r.len {
		if !is_ident_char(r[i]) {
			return false
		}
	}
	return true
}

// tokens_have_substitution reports whether the tokens contain any substitution,
// so a property name built from it must still be a valid identifier.
fn tokens_have_substitution(tokens []Token) bool {
	for i, t in tokens {
		if t.kind == .interp {
			return true
		}
		if (t.kind == .str_lit || t.kind == .raw_lit || t.kind == .url)
			&& has_unescaped_interp(t.inner) {
			return true
		}
		if t.kind == .punct && t.text == '$' && i + 1 < tokens.len && tokens[i + 1].kind == .ident
			&& tokens[i + 1].pre_ws == '' {
			return true
		}
	}
	return false
}

fn (ctx &EvalCtx) check_selector_text(text string, span Span) ! {
	scan := scan_selector_list(text)
	if !scan.valid {
		return ctx.err(span, .structure, scan.error)
	}
	if ctx.flatten {
		return
	}
	for idx in scan.parent_refs {
		if idx + 1 < text.len && is_ident_char(rune(text[idx + 1])) {
			mut msg := '`&` concatenation (BEM) requires --flatten or a `/* @vcss: flatten */` header directive'
			if ctx.mixin_depth > 0 {
				msg += '; this rule comes from a mixin, so flatten must be enabled in the file that includes it'
			}
			return ctx.err(span, .unsupported, msg)
		}
	}
}

fn node_span(n Node) Span {
	match n {
		VarDecl { return n.span }
		Rule { return n.span }
		Declaration { return n.span }
		CommentNode { return n.span }
		AtRule { return n.span }
		IncludeDir { return n.span }
		ContentDir { return n.span }
		UseDir { return n.span }
		ForwardDir { return n.span }
		else { return Span{} }
	}
}
