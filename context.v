module vcss

import time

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
	text        string
	source      string // raw source spelling for tooling and literal emit
	source_safe bool   // source has no interpolation and can be emitted as is
	raw         bool
	quote       u8 // 0 = unquoted, otherwise the literal quote byte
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

fn token_cache_key(t Token, source string) string {
	if t.cache_key() != '' {
		return t.cache_key()
	}
	return '${source}\x00${t.inner_span().offset}\x00${t.inner()}'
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
	// conditional_depth counts @if branches that are still emitted into the
	// root container. They are not top-level for placement-sensitive
	// directives such as @use, @charset, @import and @namespace.
	conditional_depth int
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

@[heap]
struct Module {
pub:
	key            string
	path           string
	root           map[string]Value
	config_names   []string
	mixins         map[string]MixinDir
	uses           map[string]string
	exports        map[string]ModuleExport
	deps           []string
	own_css        string
	raw_css        bool
	config_sig     string
	cache_key      string
	dep_cache_keys map[string]string
	map_entries    []SourceMapEntry
	warning_items  []CompileWarning
	dep_sigs       map[string]SourceSig
	dep_order      []string
	cacheable      bool
	layer          string
}

// ModuleCache is an in-memory cache of evaluated modules. It is not
// thread-safe; use one cache per workspace/worker.
pub struct ModuleCache {
mut:
	entries map[string]ModuleCacheEntry
	// by_path maps a module key (real absolute path) to every cache key that
	// stores it, including inspect-only variants.
	by_path map[string][]string
	order   []string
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
	c.order.clear()
	c.hits = 0
	c.misses = 0
}

fn cache_order_remove(mut order []string, key string) {
	idx := order.index(key)
	if idx >= 0 {
		order.delete(idx)
	}
}

fn (mut c ModuleCache) remove_key(key string) {
	entry := c.entries[key] or { return }
	cache_order_remove(mut c.order, key)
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
pub fn (mut c ModuleCache) invalidate(path string, opts PathOptions) {
	resolved := canonical_path(path, opts.virtual)
	keys := c.by_path[resolved] or { []string{} }
	for key in keys {
		c.remove_key(key)
	}
	c.by_path.delete(resolved)
}

struct ModuleCacheEntry {
	mod &Module
}

// new_module_cache creates an in-memory module cache for tooling.
pub fn new_module_cache() &ModuleCache {
	return &ModuleCache{
		entries: map[string]ModuleCacheEntry{}
		by_path: map[string][]string{}
		order:   []string{}
	}
}

struct ModuleRegistry {
mut:
	collection_items int
	modules          map[string]&Module
	order            []string
	loading          []string
	emitted          map[string]bool
	layers           map[string]string
	loaded_bytes     int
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
	parent_content_stack []ContentFrame
}

struct EvalCtx {
mut:
	filename          string
	lines             []string
	scopes            []map[string]Value
	scope_pool        []map[string]Value
	root              string
	aliases           map[string]string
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
	registry          &ModuleRegistry
	module_key        string
	uses              map[string]string
	forwarded_exports map[string]ModuleExport
	module_deps       []string
	incoming_config   map[string]Value
	consumed_config   map[string]bool
	emit_module_css   bool
	inspect_only      bool
	virtual           bool
	uses_closed       bool
	deps              []string
	deps_seen         map[string]bool
	steps             int
	max_eval_steps    int
	max_output_bytes  int
	max_loaded_bytes  int
	max_module_depth  int
	deadline_ms       i64
	timeout_ms        int
}

// EvalSnapshot captures the module and file context that mixin and @content
// expansion temporarily replaces.
struct EvalSnapshot {
	scopes     []map[string]Value
	filename   string
	lines      []string
	mixins     map[string]MixinDir
	uses       map[string]string
	module_key string
}

fn (ctx &EvalCtx) save_state() EvalSnapshot {
	return EvalSnapshot{
		scopes:     ctx.scopes
		filename:   ctx.filename
		lines:      ctx.lines
		mixins:     ctx.mixins
		uses:       ctx.uses
		module_key: ctx.module_key
	}
}

fn (mut ctx EvalCtx) restore_state(state EvalSnapshot) {
	ctx.scopes = state.scopes
	ctx.filename = state.filename
	ctx.lines = state.lines
	ctx.mixins = state.mixins
	ctx.uses = state.uses
	ctx.module_key = state.module_key
}

fn (mut ctx EvalCtx) add_dep(path string) {
	if path == '' || path == '<stdin>' {
		return
	}
	resolved := canonical_path(path, ctx.virtual)
	if resolved in ctx.deps_seen {
		return
	}
	ctx.deps_seen[resolved] = true
	ctx.deps << resolved
}

fn (ctx &EvalCtx) limit_eval_steps() int {
	return if ctx.max_eval_steps > 0 { ctx.max_eval_steps } else { max_eval_steps }
}

fn (ctx &EvalCtx) limit_output_bytes() int {
	return if ctx.max_output_bytes > 0 { ctx.max_output_bytes } else { max_output_bytes }
}

fn (ctx &EvalCtx) limit_loaded_bytes() int {
	return if ctx.max_loaded_bytes > 0 { ctx.max_loaded_bytes } else { max_loaded_bytes }
}

fn (ctx &EvalCtx) limit_module_depth() int {
	return if ctx.max_module_depth > 0 { ctx.max_module_depth } else { max_module_depth }
}

fn (ctx &EvalCtx) deadline_expired() bool {
	return ctx.deadline_ms > 0 && time.now().unix_milli() > ctx.deadline_ms
}

fn (ctx &EvalCtx) timeout_error(span Span) IError {
	msg := if ctx.timeout_ms > 0 {
		'compilation timed out after ${ctx.timeout_ms} ms'
	} else {
		'compilation timed out'
	}
	return ctx.err(span, .limit, msg)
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

fn (mut ctx EvalCtx) declare(name string, v Value) {
	ctx.scopes[ctx.scopes.len - 1][name] = v
}

fn (mut ctx EvalCtx) assign_existing(name string, v Value) bool {
	for i := ctx.scopes.len - 1; i >= 0; i-- {
		if name in ctx.scopes[i] {
			ctx.scopes[i][name] = v
			return true
		}
	}
	return false
}
