module vcss

fn mixin_uses_content(items []Node) bool {
	for n in items {
		match n {
			ContentDir { return true }
			Rule {
				if mixin_uses_content(n.body) {
					return true
				}
			}
			AtRule {
				if mixin_uses_content(n.body) {
					return true
				}
			}
			IfDir {
				for br in n.branches {
					if mixin_uses_content(br.body) {
						return true
					}
				}
			}
			EachDir {
				if mixin_uses_content(n.body) {
					return true
				}
			}
			IncludeDir {
				if n.has_content && mixin_uses_content(n.content) {
					return true
				}
			}
			else {}
		}
	}
	return false
}

fn (mut ctx EvalCtx) each_bind(names []string, first Value, second ?Value) {
	if names.len >= 2 {
		ctx.declare(names[0], first)
		if v := second {
			ctx.declare(names[1], v)
		}
	} else if names.len == 1 {
		ctx.declare(names[0], first)
	}
}

struct MixinArgs {
	values  []Value
	present []bool
}

fn (mut ctx EvalCtx) eval_mixin_args(n IncludeDir, def MixinDir) !MixinArgs {
	mut values := []Value{}
	mut present := []bool{}
	for _ in def.params {
		values << Value(VText{ text: '' })
		present << false
	}
	mut positional := 0
	for i, arg in n.args {
		name := if n.arg_names.len == n.args.len { n.arg_names[i] } else { '' }
		if name == '' {
			if positional >= def.params.len {
				return ctx.err(n.span, .type_,
					'mixin "${n.name}" expects at most ${def.params.len} argument(s), got ${n.args.len}')
			}
			values[positional] = ctx.eval_expr(arg)!
			present[positional] = true
			positional++
			continue
		}
		mut found := -1
		for j, param in def.params {
			if param.name == name {
				found = j
				break
			}
		}
		span := if i < n.arg_spans.len { n.arg_spans[i] } else { n.span }
		if found < 0 {
			return ctx.err(span, .name,
				'mixin "${n.name}" has no parameter named "$${name}"')
		}
		if present[found] {
			return ctx.err(span, .name, 'duplicate argument for parameter "$${name}"')
		}
		values[found] = ctx.eval_expr(arg)!
		present[found] = true
	}
	for i, param in def.params {
		if !present[i] && !param.has_default {
			return ctx.err(n.span, .type_,
				'mixin "${n.name}" is missing required argument "$${param.name}"')
		}
	}
	return MixinArgs{
		values:  values
		present: present
	}
}

fn (mut ctx EvalCtx) bind_mixin_params(def MixinDir, args MixinArgs) ! {
	ctx.scopes = [def.root, map[string]Value{}]
	for i, param in def.params {
		if args.present[i] {
			ctx.scopes[1][param.name] = args.values[i]
		} else {
			ctx.scopes[1][param.name] = ctx.eval_expr(param.default)!
		}
	}
}

fn (mut e Emitter) emit_mixin(mut ctx EvalCtx, n IncludeDir, opts EvalOpts, pad string) ! {
	mut def := MixinDir{}
	if n.namespace != '' {
		def = ctx.module_export_mixin(n.namespace, n.name, n.span)!
	} else {
		def = ctx.mixins[n.name] or {
			return ctx.err(n.span, .name, 'unknown mixin "${n.name}"')
		}
	}
	if n.has_content && !mixin_uses_content(def.body) {
		return ctx.err(n.span, .structure,
			'mixin "${n.name}" does not accept a content block')
	}
	// Arguments are evaluated at the call site, before switching to the
	// mixin's definition module and file.
	args := ctx.eval_mixin_args(n, def) or { return err }
	old_scopes := ctx.scopes
	old_filename := ctx.filename
	old_lines := ctx.lines
	old_mixins := ctx.mixins
	old_uses := ctx.uses
	old_module_key := ctx.module_key
	parent_content_stack := ctx.content_stack.clone()
	ctx.content_stack << ContentFrame{
		body:                 n.content
		scopes:               old_scopes
		filename:             old_filename
		lines:                old_lines
		mixins:               old_mixins
		uses:                 old_uses
		module_key:           old_module_key
		has_content:          n.has_content
		using:                n.using
		parent_content_stack: parent_content_stack
	}
	if def.module_key != '' {
		// Switch to the scope of the module that defines the mixin. `uses` is
		// captured when the mixin is defined, so this works even while the
		// defining module is still being rendered and not yet registered.
		ctx.uses = def.uses
		if def.module_key != ctx.module_key {
			if mod := ctx.registry.modules[def.module_key] {
				ctx.mixins = mod.mixins
			}
			ctx.module_key = def.module_key
		}
	}
	if def.source != '' {
		ctx.filename = def.source
		ctx.lines = def.lines
	}
	ctx.bind_mixin_params(def, args) or {
		ctx.content_stack.pop()
		ctx.scopes = old_scopes
		ctx.filename = old_filename
		ctx.lines = old_lines
		ctx.mixins = old_mixins
		ctx.uses = old_uses
		ctx.module_key = old_module_key
		return err
	}
	ctx.mixin_depth++
	if ctx.mixin_depth > max_mixin_depth {
		ctx.mixin_depth--
		ctx.content_stack.pop()
		ctx.scopes = old_scopes
		ctx.filename = old_filename
		ctx.lines = old_lines
		ctx.mixins = old_mixins
		ctx.uses = old_uses
		ctx.module_key = old_module_key
		return ctx.err(n.span, .structure, 'mixin nesting is too deep (max ${max_mixin_depth})')
	}
	warn_start := ctx.warning_items.len
	frame := IncludeFrame{
		path: old_filename
		line: n.span.line
		col:  n.span.col
	}
	e.emit_items(mut ctx, def.body, opts, pad) or {
		ctx.warning_items = add_warning_includes(ctx.warning_items, warn_start, frame)
		ctx.mixin_depth--
		ctx.content_stack.pop()
		ctx.scopes = old_scopes
		ctx.filename = old_filename
		ctx.lines = old_lines
		ctx.mixins = old_mixins
		ctx.uses = old_uses
		ctx.module_key = old_module_key
		return add_include(err, frame)
	}
	ctx.warning_items = add_warning_includes(ctx.warning_items, warn_start, frame)
	ctx.mixin_depth--
	ctx.content_stack.pop()
	ctx.scopes = old_scopes
	ctx.filename = old_filename
	ctx.lines = old_lines
	ctx.mixins = old_mixins
	ctx.uses = old_uses
	ctx.module_key = old_module_key
}
