module vcss

import strings

fn tokens_text(tokens []Token) string {
	mut b := strings.Builder{}
	for t in tokens {
		b.write_string(t.pre_ws)
		b.write_string(t.text)
	}
	return b.str()
}

fn tokens_text_strip_first(tokens []Token) string {
	mut b := strings.Builder{}
	for i, t in tokens {
		if i > 0 {
			b.write_string(t.pre_ws)
		}
		b.write_string(t.text)
	}
	return b.str()
}

fn inline_declaration_text(n Declaration) string {
	mut s := tokens_text_strip_first(n.prelude) + ':'
	if n.value.len > 0 {
		s += ' ' + tokens_text_strip_first(n.value)
	}
	return s + ';'
}

struct FlatEntry {
	text   string
	span   Span
	source string
	mark   bool
}

struct FlatFrame {
mut:
	selectors []string
	span      Span
	source    string
	pad       string
	entries   []FlatEntry
}

struct Emitter {
mut:
	b           strings.Builder
	indent_unit string
	track_map   bool
	entries     []SourceMapEntry
	pos         MapPos
	flatten     bool
	selectors   []string
	frames      []FlatFrame
	root_direct []FlatEntry
}

fn (mut e Emitter) write(text string) {
	e.b.write_string(text)
	if e.track_map {
		advance_pos(text, mut e.pos)
	}
}

fn (mut e Emitter) write_tokens(tokens []Token, strip_first bool) {
	for i, t in tokens {
		if !(strip_first && i == 0) {
			e.write(t.pre_ws)
		}
		e.write(t.text)
	}
}

fn (mut e Emitter) write_declaration(decl Declaration) {
	e.write_tokens(decl.prelude, true)
	e.write(':')
	if decl.value.len > 0 {
		e.write(' ')
		e.write_tokens(decl.value, true)
	}
	e.write(';')
}

fn (mut e Emitter) mark(span Span, source string) {
	if !e.track_map {
		return
	}
	e.entries << SourceMapEntry{
		gen_line: e.pos.line
		gen_col:  e.pos.col
		source:   source
		src_line: span.line - 1
		src_col:  span.col - 1
	}
}

fn (mut e Emitter) finish() {
	for entry in e.root_direct {
		if entry.mark {
			e.mark(entry.span, entry.source)
		}
		e.write(entry.text)
	}
	e.root_direct.clear()
}

fn (mut e Emitter) add_flat_entry(entry FlatEntry) {
	if e.frames.len == 0 {
		return
	}
	mut frame := e.frames.pop()
	frame.entries << entry
	e.frames << frame
}

fn (mut e Emitter) flush_current() {
	if e.frames.len == 0 {
		return
	}
	mut frame := e.frames.pop()
	if frame.entries.len == 0 {
		e.frames << frame
		return
	}
	if frame.selectors.len == 0 {
		for entry in frame.entries {
			if entry.mark {
				e.mark(entry.span, entry.source)
			}
			e.write(entry.text)
		}
	} else {
		e.mark(frame.span, frame.source)
		e.write(frame.pad)
		e.write(frame.selectors.join(', '))
		e.write(' {\n')
		for entry in frame.entries {
			if entry.mark {
				e.mark(entry.span, entry.source)
			}
			e.write(entry.text)
		}
		e.write(frame.pad)
		e.write('}\n')
	}
	frame.entries.clear()
	e.frames << frame
}

fn (mut e Emitter) pop_frame() {
	e.flush_current()
	if e.frames.len > 0 {
		e.frames.pop()
	}
}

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

fn (mut e Emitter) emit_inline_decls(span Span, source string, prelude []Token, body []Node,
	pad string) {
	e.mark(span, source)
	e.write(pad)
	e.write_tokens(prelude, true)
	e.write(' { ')
	for i, child in body {
		match child {
			Declaration {
				if i > 0 {
					e.write(' ')
				}
				e.mark(child.span, child.source)
				e.write_declaration(child)
			}
			else {}
		}
	}
	e.write(' }\n')
}

fn (mut e Emitter) emit_rule(mut ctx EvalCtx, n Rule, opts EvalOpts, pad string) ! {
	prelude := ctx.resolve_tokens(n.prelude, .selector)!
	selector := tokens_text_strip_first(prelude)
	ctx.check_selector_text(selector, n.span)!
	child := EvalOpts{
		rule_depth: opts.rule_depth + 1
		container:  'rule'
	}
	source := if n.source == '' { ctx.filename } else { n.source }
	if e.flatten {
		selectors := combine_selectors(e.selectors, prelude, n.span, source)!
		old_selectors := e.selectors
		rule_pad := if e.frames.len > 0 { e.frames[e.frames.len - 1].pad } else { pad }
		e.selectors = selectors
		e.flush_current()
		e.frames << FlatFrame{
			selectors: selectors
			span:      n.span
			source:    source
			pad:       rule_pad
		}
		ctx.push_scope()
		e.emit_items(mut ctx, n.body, child, rule_pad + e.indent_unit) or {
			ctx.pop_scope()
			return err
		}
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
						e.write(selector)
						e.write(' { ')
					} else {
						e.write(' ')
					}
					e.mark(decl.span, decl.source)
					e.write_declaration(decl)
				}
				else {}
			}
		}
		e.write(' }\n')
		ctx.pop_scope()
		return
	}
	if n.layout.mode == .inline {
		body := ctx.eval_items(n.body, child) or {
			ctx.pop_scope()
			return err
		}
		ctx.pop_scope()
		if body_is_declarations(body) {
			e.emit_inline_decls(n.span, source, prelude, body, pad)
		} else {
			e.mark(n.span, source)
			e.write(pad)
			e.write(selector)
			e.write(' {\n')
			e.emit_items(mut ctx, body, child, pad + e.indent_unit)!
			e.write(pad)
			e.write('}\n')
		}
		return
	}
	e.mark(n.span, source)
	e.write(pad)
	e.write(selector)
	e.write(' {\n')
	e.emit_items(mut ctx, n.body, child, pad + e.indent_unit) or {
		ctx.pop_scope()
		return err
	}
	ctx.pop_scope()
	e.write(pad)
	e.write('}\n')
}

fn (mut e Emitter) render_atrule(mut ctx EvalCtx, n AtRule, opts EvalOpts, pad string) !string {
	mut temp := Emitter{
		indent_unit: e.indent_unit
	}
	temp.emit_atrule(mut ctx, n, opts, pad)!
	return temp.b.str()
}

fn (mut e Emitter) emit_atrule(mut ctx EvalCtx, n AtRule, opts EvalOpts, pad string) ! {
	prelude := ctx.resolve_tokens(n.prelude, .value)!
	source := if n.source == '' { ctx.filename } else { n.source }
	mut text := '@' + n.name
	if prelude.len > 0 {
		text += tokens_text(prelude)
	}
	name_lower := n.name.to_lower()
	is_group := is_group_atrule(name_lower)
	if e.flatten && n.has_body && is_group {
		at_pad := if e.frames.len > 0 { e.frames[e.frames.len - 1].pad } else { pad }
		e.flush_current()
		e.mark(n.span, source)
		e.write(at_pad)
		e.write(text)
		e.write(' {\n')
		e.frames << FlatFrame{
			selectors: e.selectors
			span:      n.span
			source:    source
			pad:       at_pad + e.indent_unit
		}
		ctx.push_scope()
		container := 'group'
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
		at_pad := e.frames[e.frames.len - 1].pad
		rendered := e.render_atrule(mut ctx, n, opts, at_pad + e.indent_unit)!
		e.add_flat_entry(FlatEntry{
			text:   rendered
			span:   n.span
			source: source
			mark:   true
		})
		return
	}
	if e.flatten && e.frames.len == 0 && !is_group {
		rendered := e.render_atrule(mut ctx, n, opts, '')!
		e.root_direct << FlatEntry{
			text:   rendered
			span:   n.span
			source: source
			mark:   true
		}
		return
	}
	e.mark(n.span, source)
	e.write(pad)
	e.write(text)
	if n.has_body {
		container := if is_group {
			'group'
		} else if name_lower == 'keyframes' {
			'keyframes'
		} else {
			'other'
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

fn (mut e Emitter) emit_mixin(mut ctx EvalCtx, n IncludeDir, opts EvalOpts, pad string) ! {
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
	e.emit_items(mut ctx, def.body, opts, pad) or {
		ctx.mixin_depth--
		ctx.scopes = old_scopes
		return err
	}
	ctx.mixin_depth--
	ctx.scopes = old_scopes
}

fn (mut e Emitter) emit_items(mut ctx EvalCtx, items []Node, opts EvalOpts, pad string) ! {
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
				e.emit_rule(mut ctx, n, opts, pad)!
			}
			Declaration {
				decl := ctx.resolve_declaration(n, opts)!
				if e.flatten {
					if e.frames.len > 0 {
						e.add_flat_entry(FlatEntry{
							text:   pad + inline_declaration_text(decl) + '\n'
							span:   decl.span
							source: decl.source
							mark:   true
						})
					}
				} else {
					e.mark(decl.span, decl.source)
					e.write(pad)
					e.write_declaration(decl)
					e.write('\n')
				}
			}
			CommentNode {
				if e.flatten && e.frames.len > 0 {
					e.add_flat_entry(FlatEntry{
						text: pad + n.text + '\n'
						span: n.span
					})
				} else if e.flatten {
					e.root_direct << FlatEntry{
						text: pad + n.text + '\n'
						span: n.span
					}
				} else {
					e.write(pad)
					e.write(n.text)
					e.write('\n')
				}
			}
			AtRule {
				e.emit_atrule(mut ctx, n, opts, pad)!
			}
			LoadDir {
				ctx.emit_load(mut e, n, opts, pad) or {
					return add_include(err, IncludeFrame{
						path: ctx.filename
						line: n.span.line
						col:  n.span.col
					})
				}
			}
			WithDir {
				ctx.push_scope()
				e.emit_items(mut ctx, n.body, opts, pad) or {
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
						e.emit_items(mut ctx, br.body, opts, pad)!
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
							e.emit_items(mut ctx, n.body, opts, pad) or {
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
				e.emit_mixin(mut ctx, n, opts, pad)!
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
				if e.flatten && e.frames.len > 0 {
					e.add_flat_entry(FlatEntry{
						text: n.text
						span: n.span
					})
				} else if e.flatten {
					e.root_direct << FlatEntry{
						text: n.text
						span: n.span
					}
				} else {
					e.write(n.text)
				}
			}
		}
	}
}
