module vcss

import math
import os
import strings

// Value is a runtime value (§5). There are no booleans: comparisons only live
// inside @if / @else if.
type Value = VNumber | VText | VList | VMap

struct VNumber {
pub:
	text  string
	value f64
	unit  string
}

struct VText {
pub:
	text string
	raw  bool
}

struct VList {
pub:
	items []Value
}

struct VMapEntry {
pub:
	key   Value
	value Value
}

struct VMap {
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
	if t.cache_key != '' {
		return t.cache_key
	}
	return '${t.source}\x00${t.inner_span.offset}\x00${t.inner}'
}

fn simple_ref_name(inner string) string {
	s := inner.trim_space()
	if s.len < 2 || s[0] != `$` {
		return ''
	}
	name := s[1..]
	for i := 0; i < name.len; i++ {
		c := name[i]
		if c & 0x80 != 0 {
			return ''
		}
		if i == 0 {
			if !is_ident_start(rune(c)) {
				return ''
			}
		} else if !is_ident_char(rune(c)) {
			return ''
		}
	}
	return name
}

// ContainerKind is the kind of block the emitter is currently inside. It
// decides which declarations and directives are legal at this position.
enum ContainerKind {
	root
	rule
	group
	keyframes
	other
}

struct EvalOpts {
	rule_depth int
	// container is set explicitly at every construction site. The default is the
	// strictest position: a forgotten field reports root-level errors instead of
	// emitting wrong CSS.
	container ContainerKind = .root
}

type ModuleExport = ExportVar | ExportMixin | ExportFunction

struct ExportVar {
pub:
	name        string
	value       Value
	module_key  string
	source_name string
}

struct ExportMixin {
pub:
	name string
	def  MixinDir
}

struct ExportFunction {
pub:
	name         string
	module_key   string
	builtin_name string
}

struct Module {
pub mut:
	key            string
	path           string
	root           map[string]Value
	mixins         map[string]MixinDir
	uses           map[string]string
	exports        map[string]ModuleExport
	deps           []string
	own_css        string
	flatten        bool
	flatten_pinned bool
	config_sig     string
	cache_key      string
	dep_cache_keys map[string]string
	map_entries    []SourceMapEntry
	warning_items  []CompileWarning
	dep_sigs       map[string]string
	dep_order      []string
	cacheable      bool
}

// ModuleCache is an in-memory cache of evaluated modules. It is not
// thread-safe; use one cache per workspace/worker.
pub struct ModuleCache {
mut:
	entries map[string]ModuleCacheEntry
	// by_path maps a module key (real absolute path) to every cache key that
	// stores it, including inspect-only variants.
	by_path map[string][]string
	hits    int
	misses  int
}

// hits returns the number of cache hits.
pub fn (c &ModuleCache) hits() int {
	return c.hits
}

// misses returns the number of cache misses.
pub fn (c &ModuleCache) misses() int {
	return c.misses
}

// clear drops every cached module and resets the hit/miss counters.
pub fn (mut c ModuleCache) clear() {
	c.entries.clear()
	c.by_path.clear()
	c.hits = 0
	c.misses = 0
}

fn (mut c ModuleCache) remove_key(key string) {
	entry := c.entries[key] or { return }
	path_keys := c.by_path[entry.mod.key] or { []string{} }
	mut kept := []string{cap: path_keys.len}
	for path_key in path_keys {
		if path_key != key {
			kept << path_key
		}
	}
	if kept.len == 0 {
		c.by_path.delete(entry.mod.key)
	} else {
		c.by_path[entry.mod.key] = kept
	}
	c.entries.delete(key)
}

// invalidate drops cached entries that were loaded from path. Dependents are
// not deleted; the next cache hit revalidates the dependency closure and
// reloads a dependent module when this entry is missing.
pub fn (mut c ModuleCache) invalidate(path string) {
	resolved := if os.exists(path) {
		os.real_path(path)
	} else {
		os.norm_path(os.abs_path(path))
	}
	keys := c.by_path[resolved] or { []string{} }
	for key in keys {
		c.remove_key(key)
	}
	c.by_path.delete(resolved)
}

struct ModuleCacheEntry {
	mod Module
}

// new_module_cache creates an in-memory module cache for watch/tooling.
pub fn new_module_cache() &ModuleCache {
	return &ModuleCache{
		entries: map[string]ModuleCacheEntry{}
		by_path: map[string][]string{}
	}
}

struct ModuleRegistry {
mut:
	modules      map[string]Module
	order        []string
	loading      []string
	emitted      map[string]bool
	loaded_bytes int
}

struct ContentFrame {
	body                 []Node
	scopes               []map[string]Value
	filename             string
	lines                []string
	mixins               map[string]MixinDir
	uses                 map[string]string
	module_key           string
	has_content          bool
	using                []string
	parent_content_stack []ContentFrame
}

struct EvalCtx {
mut:
	filename          string
	lines             []string
	scopes            []map[string]Value
	scope_pool        []map[string]Value
	root              string
	flatten           bool
	indent_unit       string
	mixins            map[string]MixinDir
	segment_cache     map[string]CachedSegments
	expr_cache        map[string]CachedExpr
	mixin_depth       int
	content_stack     []ContentFrame
	content_depth     int
	warning_items     []CompileWarning
	track_source_map  bool
	cache             ?&ModuleCache
	fs                SourceProvider
	registry          &ModuleRegistry = unsafe { nil }
	module_key        string
	uses              map[string]string
	forwarded_exports map[string]ModuleExport
	module_deps       []string
	incoming_config   map[string]Value
	consumed_config   map[string]bool
	emit_module_css   bool
	inspect_only      bool
	uses_closed       bool
	deps              []string
	deps_seen         map[string]bool
	steps             int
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

// undefined_var_message explains a missing variable. `$` consumes the whole
// identifier, so `$name-suffix` is one name, not `$name` followed by text. If a
// hyphen prefix is defined, the author most likely wanted `#{$name}-suffix`.
fn (ctx &EvalCtx) undefined_var_message(name string) string {
	msg := 'variable $${name} is not defined'
	for i := 1; i < name.len; i++ {
		if name[i] != `-` {
			continue
		}
		prefix := name[..i]
		if _ := ctx.lookup(prefix) {
			return '${msg}; `$` takes the whole name, so if you meant $${prefix} followed by ${name[i..]}, write #{$${prefix}}${name[i..]}'
		}
	}
	return msg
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
	mut paren := 0
	mut brack := 0
	mut in_q := u8(0)
	mut i := 0
	for i < text.len {
		c := text[i]
		if c == `#` && i + 1 < text.len && text[i + 1] == `{` {
			mut depth := 1
			i += 2
			for i < text.len && depth > 0 {
				if text[i] == `{` {
					depth++
				} else if text[i] == `}` {
					depth--
				}
				i++
			}
			if depth != 0 {
				return ctx.err(span, .structure, 'interpolated value contains an unclosed #{...}')
			}
			continue
		}
		if c == `/` && i + 1 < text.len && text[i + 1] == `*` {
			i += 2
			mut closed := false
			for i + 1 < text.len {
				if text[i] == `*` && text[i + 1] == `/` {
					i += 2
					closed = true
					break
				}
				i++
			}
			if !closed {
				return ctx.err(span, .structure, 'interpolated value contains an unclosed comment')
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
				v := ctx.eval_expr(Expr(seg.ref))!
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
				if ks != '' && ks in index {
					return ctx.err(expr_span(ent.key), .name, 'duplicate map key')
				}
				for ex in entries {
					eq := values_equal(k, ex.key) or { false }
					if eq {
						return ctx.err(expr_span(ent.key), .name, 'duplicate map key')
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
		CallExpr {
			mut args := []Value{}
			for a in e.args {
				args << ctx.eval_expr(a)!
			}
			return ctx.call_builtin(e.namespace, e.name, args, e.span)
		}
		RefExpr {
			v := if e.namespace != '' {
				ctx.lookup_module_var(e.namespace, e.name, e.span)!
			} else {
				ctx.lookup(e.name) or {
					return ctx.err(e.span, .name, ctx.undefined_var_message(e.name))
				}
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
		VNumber { return 'n:' + v.text }
		VText { return 't:' + v.text }
		else { return '' }
	}
}

// map_entry_index finds an entry by value semantics, not only by the textual
// fast-path key. This keeps `map.get`, `map.set` and `$map[$key]` consistent
// for equivalent keys such as `1` and `1.0`.
fn map_entry_index(m VMap, key Value) ?int {
	k := map_key(key)
	if k != '' && k in m.index {
		return m.index[k]
	}
	for i, ent in m.entries {
		if values_equal(key, ent.key) or { false } {
			return i
		}
	}
	return none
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
			if i + 1 >= text.len {
				return ctx.err(span, .structure, 'interpolated value ends with a backslash')
			}
			i += 2
			continue
		}
		if c == `/` && i + 1 < text.len && text[i + 1] == `*` {
			i += 2
			mut closed := false
			for i + 1 < text.len {
				if text[i] == `*` && text[i + 1] == `/` {
					i += 2
					closed = true
					break
				}
				i++
			}
			if !closed {
				return ctx.err(span, .structure, 'interpolated value contains an unclosed comment')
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
	ctx.check_string_insert_byte(text, quote[0], span)!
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

// ref_index_source rebuilds the source of `$name[...]` or `ns.$name[...]` from
// tokens and returns the index just past the closing bracket.
fn ref_index_source(tokens []Token, start int, ns string, name string) ?(string, int) {
	mut b := strings.Builder{}
	if ns != '' {
		b.write_string(ns)
		b.write_u8(`.`)
	}
	b.write_u8(`$`)
	b.write_string(name)
	mut depth := 0
	mut i := start + 2
	for i < tokens.len {
		t := tokens[i]
		b.write_string(t.pre_ws)
		b.write_string(t.text)
		if t.kind == .punct {
			if t.text == '[' {
				depth++
			} else if t.text == ']' {
				depth--
				if depth == 0 {
					return b.str(), i + 1
				}
			}
		}
		i++
	}
	return none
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
					mut v := Value(VText{})
					mut sub_span := t.span
					mut sub_pre_ws := t.pre_ws
					if i + 2 < tokens.len && tokens[i + 2].kind == .punct
						&& tokens[i + 2].text == '[' && tokens[i + 2].pre_ws == '' {
						inner, next_i := ref_index_source(tokens, i, ns, name) or {
							return ctx.err(t.span, .parse, 'unterminated index in CSS text')
						}
						temp := Token{
							kind:       .interp
							inner:      inner
							inner_span: t.span
							source:     t.source
							span:       t.span
							pre_ws:     t.pre_ws
						}
						v = ctx.eval_interp_token(temp)!
						consumed = next_i - i
						if qualified {
							out.pop()
							out.pop()
							sub_span = tokens[i - 2].span
							sub_pre_ws = tokens[i - 2].pre_ws
						}
					} else {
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
						}
					}
					tok = Token{
						kind:   .raw
						text:   ctx.substitution_text(v, sub_span, check_value)!
						pre_ws: sub_pre_ws
						span:   sub_span
					}
					if consumed == 1 {
						consumed = 2
					}
				}
			}
			.interp {
				v := ctx.eval_interp_token(t)!
				tok = Token{
					kind:   .raw
					text:   ctx.substitution_text(v, t.span, check_value)!
					pre_ws: t.pre_ws
					span:   t.span
				}
			}
			.str_lit {
				tok.text = ctx.resolve_string_token(t)!
			}
			.raw_lit {
				tok.text = ctx.resolve_raw_token(t)!
			}
			.url {
				tok.text = ctx.resolve_url_token(t)!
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

fn (ctx &EvalCtx) check_selector_structure(text string, span Span) ! {
	scan := scan_selector_list(text)
	if !scan.valid {
		return ctx.err(span, .structure, scan.error)
	}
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
