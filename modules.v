module vcss

import encoding.utf8
import os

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

fn is_private_name(name string) bool {
	return name.starts_with('_') || name.starts_with('-')
}

fn value_signature(v Value) string {
	match v {
		VNumber { return 'n:${v.text}|${v.unit}' }
		VText { return 't:${v.text}' }
		else { return '?' }
	}
}

fn config_signature(config map[string]Value) string {
	mut keys := config.keys()
	keys.sort()
	mut out := ''
	for key in keys {
		v := config[key] or { continue }
		out += key + '=' + value_signature(v) + ';'
	}
	return out
}

fn (mut ctx EvalCtx) eval_config_map(entries []ConfigEntry) !map[string]Value {
	mut out := map[string]Value{}
	for e in entries {
		if e.name in out {
			return ctx.err(e.span, .name, 'duplicate configuration variable "$${e.name}"')
		}
		v := ctx.eval_expr(e.value)!
		match v {
			VNumber, VText {}
			else {
				return ctx.err(e.span, .type_, 'configuration values must be scalars')
			}
		}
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
			return ctx.err(span, .io, 'unknown builtin module "${path}"')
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
	if key in ctx.registry.modules {
		mod := ctx.registry.modules[key]
		sig := config_signature(config)
		if mod.config_sig != sig {
			return ctx.err(span, .structure,
				'module "${resolved}" was already loaded with a different configuration')
		}
		return mod
	}
	if key in ctx.registry.loading {
		return ctx.err(span, .io, 'module cycle detected: "${resolved}"')
	}
	src := os.read_file(resolved) or {
		return ctx.err(span, .io, 'cannot read file "${resolved}": ${err.msg()}')
	}
	if ctx.registry.loaded_bytes + src.len > max_loaded_bytes {
		return ctx.err(span, .io, 'total module size exceeds ${max_loaded_bytes} bytes')
	}
	ctx.registry.loaded_bytes += src.len
	ctx.add_dep(resolved)
	norm := normalize_source(src)
	if !utf8.validate_str(norm) {
		return ctx.err(span, .io, 'file "${resolved}" is not valid UTF-8')
	}
	ext := os.file_ext(resolved).to_lower()
	if ext != '.vcss' {
		if config.len > 0 {
			return ctx.err(span, .structure, 'raw CSS module "${resolved}" cannot be configured')
		}
		mod := Module{
			key:     key
			path:    resolved
			root:    map[string]Value{}
			mixins:  map[string]MixinDir{}
			uses:    map[string]string{}
			exports: map[string]ModuleExport{}
			own_css: norm
		}
		ctx.registry.modules[key] = mod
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
		flatten:           ctx.flatten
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
		track_source_map:  ctx.track_source_map
		deps_seen:         map[string]bool{}
	}
	mut emitter := Emitter{
		indent_unit: child.indent_unit
		flatten:     child.flatten
		track_map:   child.track_source_map
	}
	ctx.registry.loading << key
	emitter.emit_items(mut child, items, EvalOpts{
		container: 'root'
	}, '') or {
		ctx.registry.loading.pop()
		return err
	}
	emitter.finish()
	for dep in child.deps {
		ctx.add_dep(dep)
	}
	ctx.warnings << child.warnings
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
		if name in exports {
			ctx.registry.loading.pop()
			return ctx.err(span, .name, 'duplicate export "${name}" in module "${resolved}"')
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
		if name in exports {
			ctx.registry.loading.pop()
			return ctx.err(span, .name, 'duplicate export "${name}" in module "${resolved}"')
		}
		exports[name] = ExportVar{
			name:        name
			value:       v
			module_key:  key
			source_name: name
		}
	}
	mod := Module{
		key:         key
		path:        resolved
		root:        child.scopes[0]
		mixins:      child.mixins
		uses:        child.uses
		exports:     exports
		deps:        child.module_deps
		own_css:     emitter.b.str()
		config_sig:  config_signature(config)
		map_entries: emitter.entries
	}
	ctx.registry.modules[key] = mod
	ctx.registry.loading.pop()
	return mod
}

fn (mut e Emitter) emit_module_css(mut ctx EvalCtx, key string) ! {
	if key in ctx.registry.emitted {
		return
	}
	ctx.registry.emitted[key] = true
	mod := ctx.registry.modules[key]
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
	for name, exp in mod.exports {
		mut is_var := false
		match exp {
			ExportVar { is_var = true }
			ExportMixin {}
			ExportFunction {}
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
		if out_name in ctx.forwarded_exports {
			return ctx.err(n.span, .name, 'duplicate forwarded export "${out_name}"')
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
}

fn (mut ctx EvalCtx) forward_config(entries []ConfigEntry) !(map[string]Value, []string) {
	mut eff := map[string]Value{}
	mut passed := []string{}
	for e in entries {
		if e.name in eff {
			return ctx.err(e.span, .name, 'duplicate configuration variable "$${e.name}"')
		}
		mut v := ctx.eval_expr(e.value)!
		match v {
			VNumber, VText {}
			else {
				return ctx.err(e.span, .type_, 'configuration values must be scalars')
			}
		}
		if e.default {
			if incoming := ctx.incoming_config[e.name] {
				v = incoming
				if !ctx.consumed_config[e.name] {
					passed << e.name
				}
			}
		} else if e.name in ctx.incoming_config && !ctx.consumed_config[e.name] {
			return ctx.err(e.span, .structure,
				'variable "$${e.name}" is not configurable by downstream @use')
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
}

// inspect_module loads a module and returns its public exports. It is intended
// for tooling (LSP); builtin `vcss:*` modules are supported.
pub fn inspect_module(path string) !ModuleExports {
	mut ctx := EvalCtx{
		filename:          path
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
	}
	mod := ctx.load_module(Span{}, path, map[string]Value{}, 'module')!
	mut variables := []string{}
	mut mixins := []string{}
	mut functions := []string{}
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
	}
}
