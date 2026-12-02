module vcss

fn body_is_declarations(items []Node) bool {
	if items.len == 0 {
		return false
	}
	for n in items {
		if n !is Declaration {
			return false
		}
	}
	return true
}

fn (mut ctx EvalCtx) resolve_declaration(n Declaration, opts EvalOpts) !Declaration {
	if opts.container == .root {
		return ctx.err(n.span, .structure,
			'declaration is not allowed at the top level of a stylesheet')
	}
	if opts.container == .keyframes {
		return ctx.err(n.span, .structure,
			'declaration is not allowed directly inside @keyframes')
	}
	if opts.container == .group && opts.rule_depth == 0 {
		return ctx.err(n.span, .structure,
			'declaration is not allowed directly inside a group at-rule without a rule ancestor')
	}
	prelude := ctx.resolve_fragment(n.prelude, false)!
	prop := fragment_text_strip_first(prelude).trim_space()
	if fragment_has_substitution(n.prelude) && !is_valid_ident(prop) {
		return ctx.err(n.span, .type_,
			'interpolated property name is not a valid identifier')
	}
	value := ctx.resolve_fragment(n.value, true)!
	if fragment_empty(value) && !prop.starts_with('--') {
		return ctx.err(n.span, .structure, 'declaration value is empty')
	}
	return Declaration{
		span:    n.span
		source:  ctx.filename
		prelude: prelude
		value:   value
	}
}

fn (mut e Emitter) push_selector_map(selectors []string) {
	if e.collect_selectors {
		e.selector_stack << selectors
	}
}

fn (mut e Emitter) pop_selector_map() {
	if e.collect_selectors && e.selector_stack.len > 0 {
		e.selector_stack.pop()
	}
}

fn (mut e Emitter) emit_rule(mut ctx EvalCtx, n Rule, opts EvalOpts, pad string) ! {
	prelude := ctx.resolve_fragment(n.prelude, false)!
	scan := scan_selector_fragment(prelude)
	ctx.check_selector_scan(scan, n.span)!
	if opts.rule_depth == 0 && scan.parent_refs.len > 0 {
		return ctx.err(n.span, .structure, '`&` is not allowed at the root')
	}
	child := EvalOpts{
		rule_depth: opts.rule_depth + 1
		container:  .rule
	}
	source := if n.source == '' { ctx.filename } else { n.source }
	mut map_selectors := []string{}
	if e.collect_selectors {
		parents := if e.selector_stack.len == 0 {
			[]string{}
		} else {
			e.selector_stack[e.selector_stack.len - 1]
		}
		for i, part in scan.parts {
			selectors := if parents.len == 0 {
				[part]
			} else {
				combine_selector_text(parents, part)!
			}
			e.selector_entries << SelectorMapEntry{
				span:           n.span
				source:         source
				fragment_index: i
				selectors:      selectors
			}
			map_selectors << selectors
		}
	}
	if e.flatten && !(e.selectors.len == 0 && body_is_declarations(n.body)) {
		root := e.selectors.len == 0
		selectors := if root {
			scan.parts
		} else {
			combine_selectors(e.selectors, prelude, n.span, source)!
		}
		old_selectors := e.selectors
		rule_pad := if e.frames.len > 0 { e.frames[e.frames.len - 1].pad } else { pad }
		mut display := ''
		mut display_entries := []SourceMapEntry{}
		if root {
			mut temp := Emitter{
				indent_unit: e.indent_unit
				track_map:   e.track_map
				silent:      e.silent
			}
			temp.write_fragment_mapped(prelude, true, pad, false)
			display = temp.b.str()
			display_entries = temp.entries
		}
		e.selectors = selectors
		e.mark_flat_nested()
		e.flush_current()
		e.frames << FlatFrame{
			selectors:       selectors
			display:         display
			display_entries: display_entries
			multiline:       fragment_has_newline(prelude)
			inline:          n.layout.mode == .inline && body_is_declarations(n.body)
			span:            n.span
			source:          source
			pad:             rule_pad
			keep_empty:      true
		}
		ctx.push_scope()
		e.push_selector_map(map_selectors)
		e.emit_items(mut ctx, n.body, child, rule_pad + e.indent_unit) or {
			e.pop_selector_map()
			ctx.pop_scope()
			return err
		}
		e.pop_selector_map()
		ctx.pop_scope()
		e.pop_frame()
		e.selectors = old_selectors
		return
	}
	ctx.push_scope()
	if n.layout.mode == .inline && body_is_declarations(n.body) {
		for i, child_node in n.body {
			match child_node {
				Declaration {
					decl := ctx.resolve_declaration(child_node, child) or {
						ctx.pop_scope()
						return err
					}
					if i == 0 {
						e.mark(n.span, source)
						e.write(pad)
						e.write_fragment_mapped(prelude, true, pad, false)
						e.write(' { ')
					} else {
						e.write(' ')
					}
					e.write_declaration(decl, pad)
				}
				else {}
			}
		}
		e.write(' }\n')
		ctx.pop_scope()
		return
	}
	if n.layout.mode == .inline {
		e.push_selector_map(map_selectors)
		e.emit_inline_body(mut ctx, n, child, pad, prelude, source) or {
			e.pop_selector_map()
			ctx.pop_scope()
			return err
		}
		e.pop_selector_map()
		ctx.pop_scope()
		return
	}
	e.mark(n.span, source)
	e.write(pad)
	e.write_fragment_mapped(prelude, true, pad, false)
	e.write(' {\n')
	e.push_selector_map(map_selectors)
	e.emit_items(mut ctx, n.body, child, pad + e.indent_unit) or {
		e.pop_selector_map()
		ctx.pop_scope()
		return err
	}
	e.pop_selector_map()
	ctx.pop_scope()
	e.write(pad)
	e.write('}\n')
}

// emit_inline_body resolves an inline-layout rule body whose nodes are not
// statically all declarations. Declarations are buffered until the body is
// known to be declaration-only (then written on one line) or a real block node
// appears (then flushed as a normal block). This replaces the old second
// evaluator: directives are executed exactly once by emit_items.
fn (mut e Emitter) emit_inline_body(mut ctx EvalCtx, n Rule, child EvalOpts, pad string,
	prelude CssFragment, source string) ! {
	mut temp := Emitter{
		indent_unit:       e.indent_unit
		track_map:         e.track_map
		silent:            e.silent
		pos:               e.pos
		inline_buffer:     true
		collect_selectors: e.collect_selectors
		selector_stack:    e.selector_stack.clone()
	}
	temp.mark(n.span, source)
	temp.write(pad)
	temp.write_fragment_mapped(prelude, true, pad, false)
	temp.write(' {\n')
	temp.emit_items(mut ctx, n.body, child, pad + e.indent_unit)!
	if e.collect_selectors {
		for entry in temp.selector_entries {
			e.selector_entries << entry
		}
	}
	if !temp.non_decl && temp.buffered_decls.len > 0 {
		e.mark(n.span, source)
		e.write(pad)
		e.write_fragment_mapped(prelude, true, pad, false)
		e.write(' { ')
		for i, bd in temp.buffered_decls {
			if i > 0 {
				e.write(' ')
			}
			e.write_declaration(bd.decl, bd.pad)
		}
		e.write(' }\n')
		return
	}
	chunk := temp.b.str()
	if !e.silent && chunk != '' {
		if e.b.len + chunk.len > max_output_bytes {
			e.overflow = true
		} else {
			e.b.write_string(chunk)
			if e.track_map {
				e.pos = temp.pos
			}
		}
	}
	if e.track_map {
		for ent in temp.entries {
			e.entries << ent
		}
	}
	e.write(pad)
	e.write('}\n')
}

fn (mut e Emitter) render_atrule(mut ctx EvalCtx, n AtRule, opts EvalOpts, pad string) !RenderedAtRule {
	mut temp := Emitter{
		indent_unit: e.indent_unit
		track_map:   e.track_map
		silent:      e.silent
	}
	temp.emit_atrule(mut ctx, n, opts, pad)!
	return RenderedAtRule{
		text:    temp.b.str()
		entries: temp.entries
	}
}

fn (mut e Emitter) emit_atrule(mut ctx EvalCtx, n AtRule, opts EvalOpts, pad string) ! {
	prelude := ctx.resolve_fragment(n.prelude, true)!
	source := if n.source == '' { ctx.filename } else { n.source }
	name_lower := n.name.to_lower()
	is_group := is_group_atrule(name_lower)
	if e.flatten && n.has_body && is_group {
		at_pad := if e.frames.len > 0 { e.frames[e.frames.len - 1].pad } else { pad }
		e.mark_flat_nested()
		e.flush_current()
		e.mark(n.span, source)
		e.write(at_pad)
		e.write('@' + n.name)
		e.write_fragment_mapped(prelude, false, at_pad, false)
		e.write(' {\n')
		e.frames << FlatFrame{
			selectors: e.selectors
			span:      n.span
			source:    source
			pad:       at_pad + e.indent_unit
		}
		ctx.push_scope()
		container := ContainerKind.group
		e.emit_items(mut ctx, n.body, EvalOpts{
			rule_depth: opts.rule_depth
			container:  container
		}, at_pad + e.indent_unit) or {
			ctx.pop_scope()
			return err
		}
		ctx.pop_scope()
		e.pop_frame()
		e.write(at_pad)
		e.write('}\n')
		return
	}
	if e.flatten && e.frames.len > 0 {
		// Non-group at-rules inside a flat rule are part of its body.
		e.mark_flat_non_decl()
		at_pad := e.frames[e.frames.len - 1].pad
		rendered := e.render_atrule(mut ctx, n, opts, at_pad + e.indent_unit)!
		e.add_flat_entry(FlatEntry{
			text:    rendered.text
			span:    n.span
			source:  source
			mark:    true
			entries: rendered.entries
		})
		return
	}
	e.mark(n.span, source)
	e.write(pad)
	e.write('@' + n.name)
	e.write_fragment_mapped(prelude, false, pad, false)
	if n.has_body {
		container := if is_group {
			ContainerKind.group
		} else if name_lower == 'keyframes' {
			ContainerKind.keyframes
		} else {
			ContainerKind.other
		}
		e.write(' {\n')
		ctx.push_scope()
		old_flatten := e.flatten
		if !is_group {
			e.flatten = false
		}
		e.emit_items(mut ctx, n.body, EvalOpts{
			rule_depth: opts.rule_depth
			container:  container
		}, pad + e.indent_unit) or {
			e.flatten = old_flatten
			ctx.pop_scope()
			return err
		}
		e.flatten = old_flatten
		ctx.pop_scope()
		e.write(pad)
		e.write('}\n')
	} else {
		e.write(';\n')
	}
}

fn (mut e Emitter) check_atrule_placement(mut ctx EvalCtx, n AtRule, opts EvalOpts) ! {
	name := n.name.to_lower()
	is_prelude := is_css_prelude_atrule(name)
	if is_prelude {
		if ctx.module_key != '' {
			return ctx.err(n.span, .structure, '@${name} is only allowed in the entry file')
		}
		if opts.container != .root || ctx.scopes.len != 1 || opts.conditional_depth > 0 {
			return ctx.err(n.span, .structure, '@${name} is only allowed at the top level')
		}
	}
	if opts.container != .root {
		return
	}
	if name == 'charset' {
		if e.seen_charset {
			return ctx.err(n.span, .structure, 'duplicate @charset')
		}
		if e.seen_css || e.seen_style || e.seen_use {
			return ctx.err(n.span, .structure, '@charset must be the first CSS rule')
		}
		e.seen_charset = true
	} else if name == 'import' {
		if e.seen_style || e.seen_namespace || e.seen_other_at || e.seen_use {
			return ctx.err(n.span, .structure, '@import must come before style rules and @use')
		}
	} else if name == 'namespace' {
		if e.seen_style || e.seen_other_at || e.seen_use {
			return ctx.err(n.span, .structure, '@namespace must come before style rules and @use')
		}
		e.seen_namespace = true
	} else if !(name == 'layer' && !n.has_body) {
		e.seen_other_at = true
	}
	e.seen_css = true
}

fn (mut e Emitter) emit_items(mut ctx EvalCtx, items []Node, opts EvalOpts, pad string) ! {
	for n in items {
		ctx.steps++
		if opts.container == .root {
			match n {
				Rule, Declaration {
					e.seen_style = true
					e.seen_css = true
				}
				UseDir, ForwardDir {
					e.seen_use = true
					e.seen_css = true
				}
				AtRule {
					e.check_atrule_placement(mut ctx, n, opts)!
				}
				else {}
			}
			if ctx.scopes.len == 1 {
				match n {
					UseDir, ForwardDir, CommentNode, VarDecl {}
					AtRule {
						name := n.name.to_lower()
						if name != 'charset' && name != 'import' && name != 'namespace' {
							ctx.uses_closed = true
						}
					}
					else { ctx.uses_closed = true }
				}
			}
		} else {
			match n {
				AtRule {
					e.check_atrule_placement(mut ctx, n, opts)!
				}
				else {}
			}
		}
		if ctx.steps > max_eval_steps {
			return ctx.err(node_span(n), .limit, 'evaluation step limit exceeded (max ${max_eval_steps})')
		}
		match n {
			VarDecl {
				if n.is_assignment {
					v := ctx.eval_expr(*n.expr)!
					if !ctx.assign_existing(n.name, v) {
						return ctx.err(n.name_span, .name,
							'cannot assign to undefined variable $${n.name}; use ":=" to declare it')
					}
					continue
				}
				// A configured top-level initializer is replaced by the config
				// value already seeded into the module root.
				if ctx.scopes.len == 1 && n.name in ctx.incoming_config
					&& ctx.consumed_config[n.name] {
					continue
				}
				if n.name in ctx.scopes[ctx.scopes.len - 1] {
					return ctx.err(n.name_span, .name,
						'redefinition of variable $${n.name}; use "=" to assign')
				}
				v := ctx.eval_expr(*n.expr)!
				ctx.declare(n.name, v)
			}
			Rule {
				e.ensure_block()
				e.emit_rule(mut ctx, n, opts, pad)!
			}
			Declaration {
				decl := ctx.resolve_declaration(n, opts)!
				if e.silent {
					continue
				}
				if e.inline_buffer {
					e.buffered_decls << BufferedDecl{
						decl: decl
						pad:  pad
					}
				} else if e.flatten && e.frames.len > 0 {
					mut temp := Emitter{
						indent_unit: e.indent_unit
						track_map:   e.track_map
						silent:      e.silent
					}
					temp.write(e.flat_entry_pad(pad))
					temp.write_declaration(decl, pad)
					temp.write('\n')
					e.add_flat_entry(FlatEntry{
						text:    temp.b.str()
						span:    decl.span
						source:  decl.source
						mark:    false
						entries: temp.entries
					})
				} else {
					e.write(pad)
					e.write_declaration(decl, pad)
					e.write('\n')
				}
			}
			CommentNode {
				if e.silent {
					continue
				}
				e.ensure_block()
				if e.flatten && e.frames.len > 0 {
					e.mark_flat_non_decl()
					e.add_flat_entry(FlatEntry{
						text: e.flat_entry_pad(pad) + n.text + '\n'
						span: n.span
					})
				} else {
					e.write(pad)
					e.write(n.text)
					e.write('\n')
				}
			}
			AtRule {
				e.ensure_block()
				e.emit_atrule(mut ctx, n, opts, pad)!
			}
			UseDir {
				if opts.container != .root || ctx.scopes.len != 1 || opts.conditional_depth > 0 {
					return ctx.err(n.span, .structure, '@use is only allowed at the top level')
				}
				if ctx.uses_closed {
					return ctx.err(n.span, .structure, '@use must come before other rules')
				}
				ns := if n.namespace != '' { n.namespace } else { module_default_namespace(n.path) }
				if !is_valid_ident(ns) {
					return ctx.err(n.span, .name, 'invalid module namespace "${ns}"; use @use ... as <name>')
				}
				config := ctx.eval_config_map(n.config)!
				mod := ctx.load_module(n.span, n.path, config, '@use')!
				old := ctx.uses[ns] or { '' }
				if old != '' && old != mod.key {
					return ctx.err(n.span, .name, 'module namespace "${ns}" is already used')
				}
				ctx.uses[ns] = mod.key
				if mod.key !in ctx.module_deps {
					ctx.module_deps << mod.key
				}
				if ctx.emit_module_css {
					e.emit_module_css(mut ctx, mod.key)!
				}
			}
			ForwardDir {
				if opts.container != .root || ctx.scopes.len != 1 || opts.conditional_depth > 0 {
					return ctx.err(n.span, .structure, '@forward is only allowed at the top level')
				}
				if ctx.uses_closed {
					return ctx.err(n.span, .structure, '@forward must come before other rules')
				}
				eff, passed := ctx.forward_config(n.config)!
				mod := ctx.load_module(n.span, n.path, eff, '@forward')!
				for name in passed {
					ctx.consumed_config[name] = true
				}
				if mod.key !in ctx.module_deps {
					ctx.module_deps << mod.key
				}
				if ctx.emit_module_css {
					e.emit_module_css(mut ctx, mod.key)!
				}
				ctx.forward_exports(n, mod)!
			}
			IfDir {
				for br in n.branches {
					mut take := true
					if cond := br.cond {
						take = ctx.eval_condition(cond)!
					}
					if take {
						child := EvalOpts{
							rule_depth:        opts.rule_depth
							conditional_depth: opts.conditional_depth + 1
							container:         opts.container
						}
						ctx.push_scope()
						e.emit_items(mut ctx, br.body, child, pad) or {
							ctx.pop_scope()
							return err
						}
						ctx.pop_scope()
						break
					}
				}
			}
			EachDir {
				src := ctx.eval_expr(*n.source)!
				match src {
					VList {
						for i, item in src.items {
							ctx.push_scope()
							if n.names.len >= 2 {
								ctx.each_bind(n.names, Value(VNumber{
									text:  '${i + 1}'
									value: f64(i + 1)
									unit:  ''
								}), item)
							} else {
								ctx.each_bind(n.names, item, none)
							}
							e.emit_items(mut ctx, n.body, opts, pad) or {
								ctx.pop_scope()
								return err
							}
							ctx.pop_scope()
						}
					}
					VMap {
						if n.names.len < 2 {
							return ctx.err(n.span, .type_,
								'@each over a map needs two variables: $key, $value')
						}
						for ent in src.entries {
							ctx.push_scope()
							ctx.each_bind(n.names, ent.key, ent.value)
							e.emit_items(mut ctx, n.body, opts, pad) or {
								ctx.pop_scope()
								return err
							}
							ctx.pop_scope()
						}
					}
					else {
						return ctx.err(n.span, .type_, '@each source must be a list or a map')
					}
				}
			}
			MixinDir {
				if opts.container != .root || ctx.scopes.len != 1 || opts.conditional_depth > 0 {
					return ctx.err(n.span, .structure,
						'mixin definitions are only allowed at the top level')
				}
				if n.name in ctx.mixins {
					return ctx.err(n.span, .name, 'mixin "${n.name}" is already defined')
				}
				mut def := n
				def.module_key = ctx.module_key
				def.root = ctx.scopes[0]
				def.uses = ctx.uses
				ctx.mixins[n.name] = def
			}
			IncludeDir {
				e.emit_mixin(mut ctx, n, opts, pad)!
			}
			ContentDir {
				if ctx.content_stack.len == 0 {
					return ctx.err(n.span, .structure, '@content is only allowed inside a mixin')
				}
				frame := ctx.content_stack[ctx.content_stack.len - 1]
				if frame.has_content {
					mut values := []Value{}
					mut present := []bool{}
					for _ in frame.using {
						values << Value(VText{ text: '' })
						present << false
					}
					mut positional := 0
					for i, arg in n.args {
						name := if n.arg_names.len == n.args.len { n.arg_names[i] } else { '' }
						if name == '' {
							if positional >= frame.using.len {
								return ctx.err(n.span, .type_,
									'@content expects ${frame.using.len} argument(s), got ${n.args.len}')
							}
							values[positional] = ctx.eval_expr(arg)!
							present[positional] = true
							positional++
							continue
						}
						mut found := -1
						for j, using_name in frame.using {
							if using_name == name {
								found = j
								break
							}
						}
						span := if i < n.arg_spans.len { n.arg_spans[i] } else { n.span }
						if found < 0 {
							return ctx.err(span, .name,
								'@content has no parameter named "$${name}"')
						}
						if present[found] {
							return ctx.err(span, .name, 'duplicate argument for parameter "$${name}"')
						}
						values[found] = ctx.eval_expr(arg)!
						present[found] = true
					}
					for i, name in frame.using {
						if !present[i] {
							return ctx.err(n.span, .type_,
								'@content is missing required argument "$${name}"')
						}
					}
					ctx.content_depth++
					if ctx.content_depth > max_content_depth {
						ctx.content_depth--
						return ctx.err(n.span, .structure, 'content nesting is too deep (max ${max_content_depth})')
					}
					old_scopes := ctx.scopes
					old_filename := ctx.filename
					old_lines := ctx.lines
					old_mixins := ctx.mixins
					old_uses := ctx.uses
					old_module_key := ctx.module_key
					ctx.scopes = frame.scopes
					ctx.mixins = frame.mixins
					ctx.uses = frame.uses
					ctx.module_key = frame.module_key
					ctx.push_scope()
					for i, name in frame.using {
						ctx.declare(name, values[i])
					}
					ctx.filename = frame.filename
					ctx.lines = frame.lines
					old_content_stack := ctx.content_stack
					ctx.content_stack = frame.parent_content_stack
					e.emit_items(mut ctx, frame.body, opts, pad) or {
						ctx.content_stack = old_content_stack
						ctx.pop_scope()
						ctx.scopes = old_scopes
						ctx.filename = old_filename
						ctx.lines = old_lines
						ctx.mixins = old_mixins
						ctx.uses = old_uses
						ctx.module_key = old_module_key
						ctx.content_depth--
						return err
					}
					ctx.content_stack = old_content_stack
					ctx.pop_scope()
					ctx.scopes = old_scopes
					ctx.filename = old_filename
					ctx.lines = old_lines
					ctx.mixins = old_mixins
					ctx.uses = old_uses
					ctx.module_key = old_module_key
					ctx.content_depth--
				}
			}
			WarnDir {
				msg := segments_text(mut ctx, n.segments)!
				ctx.warning_items << CompileWarning{
					path:     ctx.filename
					span:     n.span
					category: .user
					message:  msg
				}
			}
			ErrorDir {
				msg := segments_text(mut ctx, n.segments)!
				return ctx.err(n.span, .user, msg)
			}
		}
	}
	if e.overflow {
		return ctx.err(Span{}, .limit, 'output is too large (max ${max_output_bytes} bytes)')
	}
}
