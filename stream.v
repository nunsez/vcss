module vcss

import strings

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
	return Declaration{
		span:    n.span
		source:  ctx.filename
		prelude: prelude
		value:   value
	}
}

fn (mut ctx EvalCtx) emit_inline_rule(n Rule, prelude []Token, opts EvalOpts, mut b strings.Builder,
	pad string) ! {
	b.write_string(pad)
	b.write_string(tokens_text_strip_first(prelude))
	b.write_string(' { ')
	for i, child in n.body {
		match child {
			Declaration {
				decl := ctx.resolve_declaration(child, opts)!
				if i > 0 {
					b.write_string(' ')
				}
				b.write_string(inline_declaration_text(decl))
			}
			else {}
		}
	}
	b.write_string(' }\n')
}

fn (mut ctx EvalCtx) emit_rule(n Rule, opts EvalOpts, mut b strings.Builder, pad string,
	indent_unit string) ! {
	prelude := ctx.resolve_tokens(n.prelude, .selector)!
	ctx.check_selector(prelude, n.span)!
	child := EvalOpts{
		rule_depth: opts.rule_depth + 1
		container:  'rule'
	}
	ctx.push_scope()
	if n.layout.mode == .inline && body_is_declarations(n.body) {
		ctx.emit_inline_rule(n, prelude, child, mut b, pad) or {
			ctx.pop_scope()
			return err
		}
		ctx.pop_scope()
		return
	}
	if n.layout.mode == .inline {
		// Directives inside an inline rule need evaluation before we know
		// whether the generated body is still inline.
		body := ctx.eval_items(n.body, child) or {
			ctx.pop_scope()
			return err
		}
		ctx.pop_scope()
		serialize_node(mut b, Node(Rule{
			span:    n.span
			source:  ctx.filename
			layout:  n.layout
			prelude: prelude
			body:    body
		}), pad, indent_unit)
		return
	}
	b.write_string(pad)
	b.write_string(tokens_text_strip_first(prelude))
	b.write_string(' {\n')
	ctx.emit_items(n.body, child, mut b, pad + indent_unit, indent_unit) or {
		ctx.pop_scope()
		return err
	}
	ctx.pop_scope()
	b.write_string(pad)
	b.write_string('}\n')
}

fn (mut ctx EvalCtx) emit_mixin(n IncludeDir, opts EvalOpts, mut b strings.Builder, pad string,
	indent_unit string) ! {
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
	ctx.emit_items(def.body, opts, mut b, pad, indent_unit) or {
		ctx.mixin_depth--
		ctx.scopes = old_scopes
		return err
	}
	ctx.mixin_depth--
	ctx.scopes = old_scopes
}

fn (mut ctx EvalCtx) emit_items(items []Node, opts EvalOpts, mut b strings.Builder, pad string,
	indent_unit string) ! {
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
				ctx.emit_rule(n, opts, mut b, pad, indent_unit)!
			}
			Declaration {
				decl := ctx.resolve_declaration(n, opts)!
				b.write_string(pad)
				b.write_string(inline_declaration_text(decl))
				b.write_string('\n')
			}
			CommentNode {
				b.write_string(pad)
				b.write_string(n.text)
				b.write_string('\n')
			}
			AtRule {
				prelude := ctx.resolve_tokens(n.prelude, .value)!
				b.write_string(pad)
				b.write_string('@')
				b.write_string(n.name)
				if prelude.len > 0 {
					b.write_string(tokens_text(prelude))
				}
				if n.has_body {
					name_lower := n.name.to_lower()
					container := if is_group_atrule(name_lower) {
						'group'
					} else if name_lower == 'keyframes' {
						'keyframes'
					} else {
						'other'
					}
					b.write_string(' {\n')
					ctx.push_scope()
					ctx.emit_items(n.body, EvalOpts{
						rule_depth: opts.rule_depth
						container:  container
					}, mut b, pad + indent_unit, indent_unit) or {
						ctx.pop_scope()
						return err
					}
					ctx.pop_scope()
					b.write_string(pad)
					b.write_string('}\n')
				} else {
					b.write_string(';\n')
				}
			}
			LoadDir {
				res := ctx.handle_load(n, opts) or {
					return add_include(err, IncludeFrame{
						path: ctx.filename
						line: n.span.line
						col:  n.span.col
					})
				}
				serialize_items(mut b, res, pad, indent_unit)
			}
			WithDir {
				ctx.push_scope()
				ctx.emit_items(n.body, opts, mut b, pad, indent_unit) or {
					ctx.pop_scope()
					return err
				}
				ctx.pop_scope()
			}
			IfDir {
				for br in n.branches {
					mut take := true
					if cond := br.cond {
						take = ctx.eval_condition(cond)!
					}
					if take {
						ctx.emit_items(br.body, opts, mut b, pad, indent_unit)!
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
							ctx.emit_items(n.body, opts, mut b, pad, indent_unit) or {
								ctx.pop_scope()
								return err
							}
							ctx.pop_scope()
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
							ctx.emit_items(n.body, opts, mut b, pad, indent_unit) or {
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
				ctx.emit_mixin(n, opts, mut b, pad, indent_unit)!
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
				b.write_string(n.text)
			}
		}
	}
}
