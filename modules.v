module vcss

import encoding.utf8
import os
import strings

fn module_default_namespace(path string) string {
	if path.starts_with('vcss:') {
		return path[5..]
	}
	return default_namespace(path)
}

fn default_namespace(path string) string {
	base := os.file_name(path)
	stem := base.all_before_last('.')
	if stem == '' {
		return base
	}
	return stem
}

fn with_trailing_newline(s string) string {
	if s == '' || s.ends_with('\n') {
		return s
	}
	return s + '\n'
}

fn is_private_name(name string) bool {
	return name.starts_with('_') || name.starts_with('-')
}

fn signature_part(s string) string {
	return '${s.len}:${s}'
}

fn value_signature(v Value) string {
	match v {
		VNumber {
			return 'n' + signature_part(v.text) + signature_part(v.unit)
		}
		VText {
			raw := if v.raw { '1' } else { '0' }
			return 't' + raw + signature_part(v.text)
		}
		VList {
			mut out := strings.Builder{}
			out.write_string('l${v.items.len}')
			for item in v.items {
				out.write_string(value_signature(item))
			}
			return out.str()
		}
		VMap {
			mut entries := []string{}
			for entry in v.entries {
				entries << value_signature(entry.key) + value_signature(entry.value)
			}
			entries.sort()
			mut out := strings.Builder{}
			out.write_string('m${entries.len}')
			for entry in entries {
				out.write_string(entry)
			}
			return out.str()
		}
	}
}

fn config_signature(config map[string]Value) string {
	mut keys := config.keys()
	keys.sort()
	mut out := strings.Builder{}
	for key in keys {
		v := config[key] or { continue }
		out.write_string(signature_part(key))
		out.write_string(value_signature(v))
	}
	return out.str()
}

fn (mut ctx EvalCtx) eval_config_map(entries []ConfigEntry) !map[string]Value {
	mut out := map[string]Value{}
	for e in entries {
		if e.name in out {
			return ctx.err(e.span, .name, 'duplicate configuration variable "$${e.name}"')
		}
		v := ctx.eval_expr(e.value)!
		out[e.name] = v
	}
	return out
}

fn (ctx &EvalCtx) lookup_module_var(ns string, name string, span Span) !Value {
	key := ctx.uses[ns] or {
		return ctx.err(span, .name, 'unknown module namespace "${ns}"')
	}
	mod := ctx.registry.modules[key]
	exp := mod.exports[name] or {
		return ctx.err(span, .name, 'variable $${ns}.$${name} is not exported')
	}
	match exp {
		ExportVar {
			if exp.module_key != '' {
				src := ctx.registry.modules[exp.module_key]
				return src.root[exp.source_name] or {
					return ctx.err(span, .name, 'variable $${ns}.$${name} is not exported')
				}
			}
			return exp.value
		}
		ExportMixin {
			return ctx.err(span, .name, '$${ns}.$${name} is a mixin, not a variable')
		}
		ExportFunction {
			return ctx.err(span, .name, '$${ns}.$${name} is a function, not a variable')
		}
	}
}

fn (ctx &EvalCtx) module_export_mixin(ns string, name string, span Span) !MixinDir {
	key := ctx.uses[ns] or {
		return ctx.err(span, .name, 'unknown module namespace "${ns}"')
	}
	mod := ctx.registry.modules[key]
	exp := mod.exports[name] or {
		return ctx.err(span, .name, 'mixin "${ns}.${name}" is not exported')
	}
	match exp {
		ExportMixin { return exp.def }
		ExportVar {
			return ctx.err(span, .name, '"${ns}.${name}" is a variable, not a mixin')
		}
		ExportFunction {
			return ctx.err(span, .name, '"${ns}.${name}" is a function, not a mixin')
		}
	}
}

fn module_cache_key(ctx &EvalCtx, key string, config_sig string, flatten bool) string {
	mut out := strings.Builder{}
	for part in [key, config_sig, ctx.root, '${ctx.no_io}', '${flatten}', ctx.indent_unit,
		'${ctx.track_source_map}', '${ctx.inspect_only}'] {
		out.write_string(signature_part(part))
	}
	return out.str()
}

fn module_dep_sigs(paths []string) map[string]string {
	mut out := map[string]string{}
	for path in paths {
		out[path] = file_signature(path)
	}
	return out
}

fn clone_mixin(d MixinDir) MixinDir {
	mut root := map[string]Value{}
	for k, v in d.root {
		root[k] = v
	}
	mut uses := map[string]string{}
	for k, v in d.uses {
		uses[k] = v
	}
	return MixinDir{
		span:       d.span
		source:     d.source
		lines:      d.lines.clone()
		name:       d.name
		params:     d.params.clone()
		body:       d.body.clone()
		module_key: d.module_key
		root:       root
		uses:       uses
	}
}

fn clone_module(mod Module) Module {
	mut root := map[string]Value{}
	for k, v in mod.root {
		root[k] = v
	}
	mut mixins := map[string]MixinDir{}
	for k, v in mod.mixins {
		mixins[k] = clone_mixin(v)
	}
	mut uses := map[string]string{}
	for k, v in mod.uses {
		uses[k] = v
	}
	mut exports := map[string]ModuleExport{}
	for k, v in mod.exports {
		exports[k] = match v {
			ExportVar {
				ModuleExport(ExportVar{
					name:        v.name
					value:       v.value
					module_key:  v.module_key
					source_name: v.source_name
				})
			}
			ExportMixin {
				ModuleExport(ExportMixin{
					name: v.name
					def:  clone_mixin(v.def)
				})
			}
			ExportFunction {
				ModuleExport(ExportFunction{
					name:         v.name
					module_key:   v.module_key
					builtin_name: v.builtin_name
				})
			}
		}
	}
	mut dep_sigs := map[string]string{}
	for k, v in mod.dep_sigs {
		dep_sigs[k] = v
	}
	return Module{
		key:            mod.key
		path:           mod.path
		root:           root
		mixins:         mixins
		uses:           uses
		exports:        exports
		deps:           mod.deps.clone()
		own_css:        mod.own_css
		flatten:        mod.flatten
		flatten_pinned: mod.flatten_pinned
		config_sig:     mod.config_sig
		cache_key:      mod.cache_key
		dep_cache_keys: mod.dep_cache_keys.clone()
		map_entries:    mod.map_entries.clone()
		warning_items:  mod.warning_items.clone()
		dep_sigs:       dep_sigs
		dep_order:      mod.dep_order.clone()
		cacheable:      mod.cacheable
	}
}

fn (mut c ModuleCache) peek(key string) ?Module {
	entry := c.entries[key] or { return none }
	for path, sig in entry.mod.dep_sigs {
		if file_signature(path) != sig {
			c.remove_key(key)
			return none
		}
	}
	return clone_module(entry.mod)
}

fn (mut c ModuleCache) get(key string) ?Module {
	mod := c.peek(key) or {
		c.misses++
		return none
	}
	c.hits++
	return mod
}

// cached_closure_compatible reports whether a cached module and its transitive
// dependencies can be reused in the current evaluation. A module cached with a
// dependency loaded under a different `with (...)` configuration must be
// reloaded: reusing it would silently mix configurations.
fn (mut ctx EvalCtx) cached_closure_compatible(mod Module, mut seen map[string]bool) bool {
	for dep_key, dep_cache_key in mod.dep_cache_keys {
		if dep_key.starts_with('vcss:') {
			// Builtins are stateless and have no cache entry of their own.
			continue
		}
		if dep_key in ctx.registry.modules {
			if ctx.registry.modules[dep_key].cache_key != dep_cache_key {
				return false
			}
			continue
		}
		if dep_cache_key in seen {
			continue
		}
		seen[dep_cache_key] = true
		mut cache := ctx.cache or { return false }
		dep_mod := cache.peek(dep_cache_key) or { return false }
		if !ctx.cached_closure_compatible(dep_mod, mut seen) {
			return false
		}
	}
	return true
}

fn (mut ctx EvalCtx) register_cached(mod Module) ! {
	if mod.key in ctx.registry.modules {
		return
	}
	// Register dependencies first so registry order and warning order match a
	// cold compile (children before parents). `mod.deps` is ordered; iterating
	// the dep_cache_keys map directly would make the order nondeterministic.
	for dep_key in mod.deps {
		if dep_key in ctx.registry.modules {
			continue
		}
		if dep_key.starts_with('vcss:') {
			if builtin := builtin_module(dep_key) {
				ctx.registry.modules[dep_key] = builtin
			}
			continue
		}
		cache_key := mod.dep_cache_keys[dep_key] or { continue }
		if cache := ctx.cache {
			if dep_mod := cache.get(cache_key) {
				ctx.register_cached(dep_mod)!
			}
		}
	}
	ctx.registry.modules[mod.key] = mod
	ctx.registry.order << mod.key
}

fn (mut c ModuleCache) put(key string, mod Module) {
	c.remove_key(key)
	c.entries[key] = ModuleCacheEntry{
		mod: clone_module(mod)
	}
	if mod.key != '' {
		mut keys := c.by_path[mod.key] or { []string{} }
		keys << key
		c.by_path[mod.key] = keys
	}
}

fn nodes_have_global(items []Node) bool {
	for n in items {
		match n {
			VarDecl {
				if n.is_global {
					return true
				}
			}
			Rule {
				if nodes_have_global(n.body) {
					return true
				}
			}
			AtRule {
				if nodes_have_global(n.body) {
					return true
				}
			}
			IfDir {
				for branch in n.branches {
					if nodes_have_global(branch.body) {
						return true
					}
				}
			}
			EachDir {
				if nodes_have_global(n.body) {
					return true
				}
			}
			MixinDir {
				if nodes_have_global(n.body) {
					return true
				}
			}
			IncludeDir {
				if nodes_have_global(n.content) {
					return true
				}
			}
			else {}
		}
	}
	return false
}

fn export_module_key(exp ModuleExport) string {
	match exp {
		ExportVar { return exp.module_key }
		ExportMixin { return exp.def.module_key }
		ExportFunction { return exp.module_key }
	}
}

fn (mut ctx EvalCtx) lookup_cached_module(key string, config_sig string) ?Module {
	mut cache := ctx.cache or { return none }
	mut tried := map[string]bool{}
	for flatten in [ctx.flatten, !ctx.flatten] {
		cache_key := module_cache_key(ctx, key, config_sig, flatten)
		if cache_key in tried {
			continue
		}
		tried[cache_key] = true
		cached := cache.peek(cache_key) or { continue }
		if cached.flatten != flatten {
			continue
		}
		// A module without a flatten pragma belongs to the caller's mode. A
		// pragma-pinned module (and raw CSS, which is mode-independent) may be
		// reused from the opposite caller mode.
		if flatten != ctx.flatten && !cached.flatten_pinned {
			continue
		}
		mut seen := map[string]bool{}
		seen[cache_key] = true
		if ctx.cached_closure_compatible(cached, mut seen) {
			cache.hits++
			for dep in cached.dep_order {
				ctx.add_dep(dep)
			}
			return cached
		}
	}
	cache.misses++
	return none
}

fn (mut ctx EvalCtx) load_module(span Span, path string, config map[string]Value, what string) !Module {
	if path.starts_with('vcss:') {
		if config.len > 0 {
			return ctx.err(span, .structure, 'builtin module "${path}" cannot be configured')
		}
		key := path
		if key in ctx.registry.modules {
			return ctx.registry.modules[key]
		}
		mod := builtin_module(path) or {
			supported := builtin_modules().join(', ')
			return ctx.err(span, .io,
				'unknown builtin module "${path}" (supported: ${supported})')
		}
		ctx.registry.modules[key] = mod
		return mod
	}
	if ctx.no_io {
		return ctx.err(span, .io, '${what} is disabled (--no-io)')
	}
	resolved := ctx.resolve_load_path(path)
	if !ctx.path_within_root(resolved) {
		return ctx.err(span, .io, 'path "${resolved}" is outside --root')
	}
	key := if os.exists(resolved) { os.real_path(resolved) } else { resolved }
	config_sig := config_signature(config)
	if key in ctx.registry.modules {
		mod := ctx.registry.modules[key]
		if mod.config_sig != config_sig {
			return ctx.err(span, .structure,
				'module "${resolved}" was already loaded with a different configuration')
		}
		return mod
	}
	if key in ctx.registry.loading {
		return ctx.err(span, .io, 'module cycle detected: "${resolved}"')
	}
	if cached := ctx.lookup_cached_module(key, config_sig) {
		ctx.register_cached(cached)!
		return cached
	}
	src := os.read_file(resolved) or {
		return ctx.err(span, .io, 'cannot read file "${resolved}": ${err.msg()}')
	}
	norm := normalize_source(src)
	if !utf8.validate_str(norm) {
		return ctx.err(span, .io, 'file "${resolved}" is not valid UTF-8')
	}
	ext := os.file_ext(resolved).to_lower()
	mut effective_flatten := ctx.flatten
	mut flatten_pinned := false
	mut pragma := Pragma{}
	mut pragma_warnings := []CompileWarning{}
	if ext == '.vcss' {
		pragma, pragma_warnings = parse_pragma(norm, resolved)
		effective_flatten = pragma.flatten or { ctx.flatten }
		flatten_pinned = pragma.flatten != none
	}
	cache_key := module_cache_key(ctx, key, config_sig, effective_flatten)
	if ctx.registry.loaded_bytes + src.len > max_loaded_bytes {
		return ctx.err(span, .limit, 'total module size exceeds ${max_loaded_bytes} bytes')
	}
	ctx.registry.loaded_bytes += src.len
	ctx.add_dep(resolved)
	if ext != '.vcss' {
		if config.len > 0 {
			return ctx.err(span, .structure, 'raw CSS module "${resolved}" cannot be configured')
		}
		for line in norm.split_into_lines() {
			trimmed := line.trim_space()
			if trimmed.starts_with('@charset') || trimmed.starts_with('@import')
				|| trimmed.starts_with('@namespace') {
				return ctx.err(span, .structure,
					'raw CSS module "${resolved}" contains a placement-sensitive at-rule; the CSS prelude belongs to the entry file')
			}
		}
		mod := Module{
			key:            key
			path:           resolved
			root:           map[string]Value{}
			mixins:         map[string]MixinDir{}
			uses:           map[string]string{}
			exports:        map[string]ModuleExport{}
			own_css:        with_trailing_newline(norm)
			flatten:        ctx.flatten
			flatten_pinned: true
			config_sig:     config_sig
			cache_key:      cache_key
			dep_sigs:       {
				resolved: file_signature(resolved)
			}
			dep_order:      [resolved]
			cacheable:      true
		}
		ctx.registry.modules[key] = mod
		ctx.registry.order << key
		if cache := ctx.cache {
			cache.put(cache_key, mod)
		}
		return mod
	}
	lines := norm.split_into_lines()
	mut items := []Node{}
	for chunk in split_top_level_chunks(norm) {
		if chunk.text.trim_space() == '' {
			continue
		}
		parsed, mut errs := parse_chunk(chunk, resolved, lines)
		if errs.len > 0 {
			sort_errors(mut errs)
			return IError(CompileErrors{
				errors: errs
			})
		}
		items << parsed
	}
	mut cacheable := !nodes_have_global(items)
	mut defaults := map[string]bool{}
	mut nondefaults := map[string]bool{}
	for item in items {
		match item {
			VarDecl {
				if item.is_default {
					defaults[item.name] = true
				} else {
					nondefaults[item.name] = true
				}
			}
			else {}
		}
	}
	mut root := map[string]Value{}
	mut consumed := map[string]bool{}
	for name, v in config {
		if name in defaults {
			root[name] = v
			consumed[name] = true
		} else if name in nondefaults {
			return ctx.err(span, .structure,
				'variable "$${name}" in module "${resolved}" is not configurable (!default)')
		}
	}
	mut child := EvalCtx{
		filename:          resolved
		lines:             lines
		scopes:            [root]
		root:              ctx.root
		no_io:             ctx.no_io
		flatten:           effective_flatten
		indent_unit:       ctx.indent_unit
		mixins:            map[string]MixinDir{}
		segment_cache:     map[string]CachedSegments{}
		expr_cache:        map[string]CachedExpr{}
		registry:          ctx.registry
		module_key:        key
		uses:              map[string]string{}
		forwarded_exports: map[string]ModuleExport{}
		module_deps:       []string{}
		incoming_config:   config
		consumed_config:   consumed
		emit_module_css:   false
		inspect_only:      ctx.inspect_only
		track_source_map:  ctx.track_source_map
		cache:             ctx.cache
		deps_seen:         map[string]bool{}
		warning_items:     pragma_warnings
	}
	mut emitter := Emitter{
		indent_unit: child.indent_unit
		flatten:     child.flatten
		track_map:   child.track_source_map
		silent:      child.inspect_only
	}
	if ctx.registry.loading.len >= max_module_depth {
		return ctx.err(span, .limit, 'module nesting exceeds ${max_module_depth}')
	}
	ctx.registry.loading << key
	emitter.emit_items(mut child, items, EvalOpts{
		container: .root
	}, '') or {
		ctx.registry.loading.pop()
		if span.line > 0 && child.warning_items.len > 0 {
			child.warning_items = add_warning_includes(child.warning_items, 0, IncludeFrame{
				path: ctx.filename
				line: span.line
				col:  span.col
			})
		}
		return attach_warnings(err, child.warning_items)
	}
	for dep in child.deps {
		ctx.add_dep(dep)
	}
	mut unconsumed := []string{}
	for name in config.keys() {
		if !(name in child.consumed_config) {
			unconsumed << name
		}
	}
	if unconsumed.len > 0 {
		ctx.registry.loading.pop()
		return ctx.err(span, .name,
			'no configurable variable named "$${unconsumed[0]}" in module "${resolved}"')
	}
	mut exports := map[string]ModuleExport{}
	for name, exp in child.forwarded_exports {
		exports[name] = exp
	}
	for name, def in child.mixins {
		if is_private_name(name) {
			continue
		}
		if exp := exports[name] {
			prev := export_module_key(exp)
			ctx.registry.loading.pop()
			return ctx.err(span, .name,
				'duplicate export "${name}": already exported by module "${prev}", also defined by module "${key}"')
		}
		exports[name] = ExportMixin{
			name: name
			def:  def
		}
	}
	for name, v in child.scopes[0] {
		if is_private_name(name) {
			continue
		}
		if exp := exports[name] {
			prev := export_module_key(exp)
			ctx.registry.loading.pop()
			return ctx.err(span, .name,
				'duplicate export "${name}": already exported by module "${prev}", also defined by module "${key}"')
		}
		exports[name] = ExportVar{
			name:        name
			value:       v
			module_key:  key
			source_name: name
		}
	}
	for dep in child.module_deps {
		if dep.starts_with('vcss:') {
			// Builtins are stateless and always safe to reuse.
			continue
		}
		if dep_mod := ctx.registry.modules[dep] {
			if !dep_mod.cacheable {
				cacheable = false
			}
		} else {
			cacheable = false
		}
	}
	mut cache_deps := child.deps.clone()
	cache_deps << resolved
	mut dep_order := [resolved]
	dep_order << child.deps
	mut dep_cache_keys := map[string]string{}
	for dep in child.module_deps {
		if dep_mod := ctx.registry.modules[dep] {
			dep_cache_keys[dep] = dep_mod.cache_key
		}
	}
	if child.warning_items.len > 0 {
		if span.line > 0 {
			child.warning_items = add_warning_includes(child.warning_items, 0, IncludeFrame{
				path: ctx.filename
				line: span.line
				col:  span.col
			})
		}
		// Warnings carry an include site. Caching them would replay the first
		// site for later includers, so modules with warnings stay uncached.
		cacheable = false
	}
	mod := Module{
		key:            key
		path:           resolved
		root:           child.scopes[0]
		mixins:         child.mixins
		uses:           child.uses
		exports:        exports
		deps:           child.module_deps
		own_css:        emitter.b.str()
		flatten:        effective_flatten
		flatten_pinned: flatten_pinned
		config_sig:     config_sig
		cache_key:      cache_key
		dep_cache_keys: dep_cache_keys
		map_entries:    emitter.entries
		warning_items:  child.warning_items.clone()
		dep_sigs:       module_dep_sigs(cache_deps)
		dep_order:      dep_order
		cacheable:      cacheable
	}
	ctx.registry.modules[key] = mod
	ctx.registry.order << key
	if cache := ctx.cache {
		if mod.cacheable {
			cache.put(cache_key, mod)
		}
	}
	ctx.registry.loading.pop()
	return mod
}

// all_warnings collects warnings exactly once: header directives first, then
// each loaded module in deterministic registration order (children before
// parents), then warnings produced by the root file itself. Warnings are owned
// by the module whose evaluation produced them, so a cached module is never
// replayed through its parents.
fn (ctx &EvalCtx) all_warnings(parsed_warnings []CompileWarning) []CompileWarning {
	mut out := parsed_warnings.clone()
	for key in ctx.registry.order {
		if mod := ctx.registry.modules[key] {
			out << mod.warning_items
		}
	}
	out << ctx.warning_items
	return out
}

fn (mut e Emitter) emit_module_css(mut ctx EvalCtx, key string) ! {
	if key in ctx.registry.emitted {
		return
	}
	mod := ctx.registry.modules[key] or { return }
	ctx.registry.emitted[key] = true
	for dep in mod.deps {
		e.emit_module_css(mut ctx, dep)!
	}
	if mod.own_css != '' {
		e.ensure_block()
		base_line := e.pos.line
		base_col := e.pos.col
		for ent in mod.map_entries {
			e.entries << SourceMapEntry{
				gen_line: base_line + ent.gen_line
				gen_col:  if ent.gen_line == 0 { base_col + ent.gen_col } else { ent.gen_col }
				source:   ent.source
				src_line: ent.src_line
				src_col:  ent.src_col
			}
		}
		e.write(mod.own_css)
	}
}

fn (mut ctx EvalCtx) forward_exports(n ForwardDir, mod Module) ! {
	if n.show.len > 0 && n.hide.len > 0 {
		return ctx.err(n.span, .structure, '@forward cannot use both show and hide')
	}
	mut matched_show := map[string]bool{}
	mut matched_hide := map[string]bool{}
	for name, exp in mod.exports {
		mut is_var := false
		match exp {
			ExportVar { is_var = true }
			ExportMixin {}
			ExportFunction {}
		}
		for item in n.show {
			if item.name == name && item.is_var == is_var {
				matched_show[forward_name_key(item)] = true
			}
		}
		for item in n.hide {
			if item.name == name && item.is_var == is_var {
				matched_hide[forward_name_key(item)] = true
			}
		}
		if n.show.len > 0 {
			mut keep := false
			for item in n.show {
				if item.name == name && item.is_var == is_var {
					keep = true
					break
				}
			}
			if !keep {
				continue
			}
		}
		mut hidden := false
		for item in n.hide {
			if item.name == name && item.is_var == is_var {
				hidden = true
				break
			}
		}
		if hidden {
			continue
		}
		out_name := n.prefix + name
		if prev_exp := ctx.forwarded_exports[out_name] {
			prev := export_module_key(prev_exp)
			return ctx.err(n.span, .name,
				'duplicate forwarded export "${out_name}": already exported by module "${prev}", also exported by module "${mod.key}"')
		}
		match exp {
			ExportVar {
				ctx.forwarded_exports[out_name] = ModuleExport(ExportVar{
					name:        out_name
					value:       exp.value
					module_key:  exp.module_key
					source_name: exp.source_name
				})
			}
			ExportMixin {
				ctx.forwarded_exports[out_name] = ModuleExport(ExportMixin{
					name: out_name
					def:  exp.def
				})
			}
			ExportFunction {
				ctx.forwarded_exports[out_name] = ModuleExport(ExportFunction{
					name:         out_name
					module_key:   exp.module_key
					builtin_name: exp.builtin_name
				})
			}
		}
	}
	for item in n.show {
		if !matched_show[forward_name_key(item)] {
			return ctx.err(item.span, .name,
				'@forward show names unknown member "${item.name}"')
		}
	}
	for item in n.hide {
		if !matched_hide[forward_name_key(item)] {
			return ctx.err(item.span, .name,
				'@forward hide names unknown member "${item.name}"')
		}
	}
}

fn forward_name_key(item ForwardName) string {
	return if item.is_var { '$' + item.name } else { item.name }
}

fn (mut ctx EvalCtx) forward_config(entries []ConfigEntry) !(map[string]Value, []string) {
	mut eff := map[string]Value{}
	mut passed := []string{}
	for e in entries {
		if e.name in eff {
			return ctx.err(e.span, .name, 'duplicate configuration variable "$${e.name}"')
		}
		mut v := Value(VText{ text: '' })
		if e.default {
			if incoming := ctx.incoming_config[e.name] {
				v = incoming
				if !ctx.consumed_config[e.name] {
					passed << e.name
				}
			} else {
				v = ctx.eval_expr(e.value)!
			}
		} else {
			v = ctx.eval_expr(e.value)!
			if e.name in ctx.incoming_config && !ctx.consumed_config[e.name] {
				return ctx.err(e.span, .structure,
					'variable "$${e.name}" is not configurable by downstream @use')
			}
		}
		eff[e.name] = v
	}
	for name, v in ctx.incoming_config {
		if ctx.consumed_config[name] || name in eff {
			continue
		}
		eff[name] = v
		passed << name
	}
	return eff, passed
}

// ModuleExports is a read-only view of a module's public exports.
pub struct ModuleExports {
pub:
	variables []string
	mixins    []string
	functions []string
	deps      []string
}

// inspect_module loads a module and returns its public exports. It is intended
// for tooling (LSP); builtin `vcss:*` modules are supported.
pub fn inspect_module(path string) !ModuleExports {
	return inspect_module_cached(path, new_module_cache())
}

// inspect_module_cached is inspect_module with a shared ModuleCache.
pub fn inspect_module_cached(path string, cache &ModuleCache) !ModuleExports {
	resolved := resolve_module_path('', path)
	mut ctx := EvalCtx{
		filename:          resolved
		indent_unit:       '  '
		scopes:            [map[string]Value{}]
		root:              ''
		mixins:            map[string]MixinDir{}
		segment_cache:     map[string]CachedSegments{}
		expr_cache:        map[string]CachedExpr{}
		registry:          &ModuleRegistry{
			modules: map[string]Module{}
			emitted: map[string]bool{}
		}
		uses:              map[string]string{}
		forwarded_exports: map[string]ModuleExport{}
		module_deps:       []string{}
		incoming_config:   map[string]Value{}
		consumed_config:   map[string]bool{}
		deps_seen:         map[string]bool{}
		cache:             cache
		inspect_only:      true
	}
	mod := ctx.load_module(Span{}, resolved, map[string]Value{}, 'module')!
	mut variables := []string{}
	mut mixins := []string{}
	mut functions := []string{}
	mut deps := []string{}
	for _, loaded in ctx.registry.modules {
		if !loaded.path.starts_with('vcss:') {
			deps << loaded.path
		}
	}
	deps.sort()
	for name, exp in mod.exports {
		match exp {
			ExportVar { variables << name }
			ExportMixin { mixins << name }
			ExportFunction { functions << name }
		}
	}
	variables.sort()
	mixins.sort()
	functions.sort()
	return ModuleExports{
		variables: variables
		mixins:    mixins
		functions: functions
		deps:      deps
	}
}
