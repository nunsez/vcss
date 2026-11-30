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

fn segments_text(mut ctx EvalCtx, segments []StringSeg) !string {
	mut b := strings.Builder{}
	for seg in segments {
		match seg {
			StrText {
				b.write_string(decode_css_escapes(seg.text))
			}
			StrExpr {
				v := ctx.eval_expr(seg.expr)!
				if v is VText && v.raw {
					b.write_string(v.text)
				} else {
					b.write_string(ctx.value_to_text(v, expr_span(seg.expr))!)
				}
			}
		}
	}
	return b.str()
}

// raw_segments_text concatenates a raw literal: literal parts are verbatim
// (except the `\`` delimiter escape), interpolations keep their text as is.
fn raw_segments_text(mut ctx EvalCtx, segments []StringSeg) !string {
	mut b := strings.Builder{}
	for seg in segments {
		match seg {
			StrText {
				b.write_string(unescape_raw_backticks(seg.text))
			}
			StrExpr {
				v := ctx.eval_expr(seg.expr)!
				b.write_string(ctx.value_to_text(v, expr_span(seg.expr))!)
			}
		}
	}
	return b.str()
}

fn unescape_raw_backticks(s string) string {
	if !s.contains('\\`') {
		return s
	}
	return s.replace('\\`', '`')
}

fn inline_declaration_text(n Declaration, pad string) string {
	mut b := strings.Builder{}
	b.write_string(render_tokens(n.prelude, true, pad, '  ', false))
	b.write_string(': ')
	b.write_string(render_tokens(n.value, true, pad, '  ', true))
	b.write_u8(`;`)
	return b.str()
}

// reindent_ws rewrites the whitespace before a token when it starts a new
// source line. Selector/prelude continuations align with the construct's pad;
// value continuations grow by one unit per open bracket/paren. The source
// indentation is never copied into the output.
fn reindent_ws(pre_ws string, base_pad string, indent_unit string, value_mode bool, depth int) string {
	if !pre_ws.contains('\n') {
		return pre_ws
	}
	mut newlines := 0
	for c in pre_ws {
		if c == `\n` {
			newlines++
		}
	}
	mut indent := base_pad
	if value_mode {
		for _ in 0 .. depth {
			indent += indent_unit
		}
	}
	mut out := strings.Builder{}
	for _ in 0 .. newlines {
		out.write_u8(`\n`)
	}
	out.write_string(indent)
	return out.str()
}

// render_tokens serializes tokens with emitter-controlled continuation
// indentation. `strip_first` drops the leading whitespace of the first token.
fn render_tokens(tokens []Token, strip_first bool, base_pad string, indent_unit string, value_mode bool) string {
	mut b := strings.Builder{}
	mut depth := 0
	for i, t in tokens {
		mut line_depth := depth
		if value_mode && t.kind == .punct {
			if t.text == ')' || t.text == ']' || t.text == '}' {
				if line_depth > 0 {
					line_depth--
				}
			}
		}
		if !(strip_first && i == 0) {
			b.write_string(reindent_ws(t.pre_ws, base_pad, indent_unit, value_mode, line_depth))
		}
		b.write_string(t.text)
		if value_mode && t.kind == .punct {
			match t.text {
				'(', '[', '{' {
					depth++
				}
				')', ']', '}' {
					if depth > 0 {
						depth--
					}
				}
				else {}
			}
		}
	}
	return b.str()
}

struct FlatEntry {
	text    string
	span    Span
	source  string
	mark    bool
	entries []SourceMapEntry
}

struct RenderedAtRule {
	text    string
	entries []SourceMapEntry
}

struct FlatFrame {
mut:
	selectors []string
	// display is the authored selector text for a root rule. It preserves the
	// author's line breaks and comma spacing when no expansion is needed.
	display      string
	multiline    bool
	inline       bool
	has_non_decl bool
	span         Span
	source       string
	pad          string
	entries      []FlatEntry
	keep_empty   bool
}

struct BufferedDecl {
	decl Declaration
	pad  string
}

struct Emitter {
mut:
	b           strings.Builder
	indent_unit string
	// silent evaluates nodes without building CSS or source maps. It is used
	// by inspect_module, where only exports and diagnostics matter.
	silent    bool
	track_map bool
	entries   []SourceMapEntry
	pos       MapPos
	flatten   bool
	selectors []string
	frames    []FlatFrame
	// inline_buffer defers declarations while an inline-layout rule body is
	// being resolved. If only declarations are produced, they are written on
	// one line; otherwise they are flushed as a normal block.
	inline_buffer  bool
	buffered_decls []BufferedDecl
	non_decl       bool
	seen_css       bool
	seen_style     bool
	seen_use       bool
	seen_charset   bool
	seen_namespace bool
	seen_other_at  bool
}

fn (mut e Emitter) write(text string) {
	if e.silent {
		return
	}
	e.b.write_string(text)
	if e.track_map {
		advance_pos(text, mut e.pos)
	}
}

fn (mut e Emitter) write_tokens(tokens []Token, strip_first bool, base_pad string, value_mode bool) {
	e.write(render_tokens(tokens, strip_first, base_pad, e.indent_unit, value_mode))
}

fn (mut e Emitter) write_declaration(decl Declaration, pad string) {
	e.write_tokens(decl.prelude, true, pad, false)
	// Always a space after the colon: an empty custom property is `--x: ;`,
	// because `--x:;` has no value token and is not a valid declaration.
	e.write(': ')
	e.write_tokens(decl.value, true, pad, true)
	e.write(';')
}

// ensure_block flushes deferred inline declarations before a non-declaration
// node is written. After the first non-declaration the body is a normal block.
fn (mut e Emitter) ensure_block() {
	if e.silent || !e.inline_buffer {
		return
	}
	e.non_decl = true
	e.inline_buffer = false
	for bd in e.buffered_decls {
		e.mark(bd.decl.span, bd.decl.source)
		e.write(bd.pad)
		e.write_declaration(bd.decl, bd.pad)
		e.write('\n')
	}
	e.buffered_decls.clear()
}

fn (mut e Emitter) mark(span Span, source string) {
	if e.silent || !e.track_map {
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

// write_flat_entry writes a buffered flat entry and rebases any source-map
// entries collected while rendering it onto the final output position.
fn (mut e Emitter) write_flat_entry(entry FlatEntry) {
	if e.silent {
		return
	}
	if entry.mark {
		e.mark(entry.span, entry.source)
	}
	base_line := e.pos.line
	base_col := e.pos.col
	e.write(entry.text)
	if e.track_map {
		for ent in entry.entries {
			e.entries << SourceMapEntry{
				gen_line: base_line + ent.gen_line
				gen_col:  if ent.gen_line == 0 { base_col + ent.gen_col } else { ent.gen_col }
				source:   ent.source
				src_line: ent.src_line
				src_col:  ent.src_col
			}
		}
	}
}

fn (mut e Emitter) add_flat_entry(entry FlatEntry) {
	if e.silent || e.frames.len == 0 {
		return
	}
	mut frame := e.frames.pop()
	frame.entries << entry
	e.frames << frame
}

// flat_entry_pad returns the indentation for declarations, comments and raw
// nodes inside the current flat frame. The frame's pad is the indentation of
// the selector/at-rule that opened it, so body entries are one level deeper.
fn (e &Emitter) flat_entry_pad(fallback string) string {
	if e.frames.len > 0 {
		return e.frames[e.frames.len - 1].pad + e.indent_unit
	}
	return fallback
}

fn prelude_has_newline(prelude []Token) bool {
	for i, t in prelude {
		if i == 0 {
			continue
		}
		if t.pre_ws.contains('\n') {
			return true
		}
	}
	return false
}

fn (e &Emitter) flat_selectors_text(frame FlatFrame) string {
	if frame.display != '' {
		return frame.display
	}
	if frame.multiline {
		return frame.selectors.join(',\n' + frame.pad)
	}
	return frame.selectors.join(', ')
}

fn (mut e Emitter) flush_current() {
	if e.frames.len == 0 {
		return
	}
	mut frame := e.frames.pop()
	if frame.entries.len == 0 {
		if frame.keep_empty && frame.selectors.len > 0 {
			e.mark(frame.span, frame.source)
			e.write(frame.pad)
			e.write(e.flat_selectors_text(frame))
			e.write(' {\n')
			e.write(frame.pad)
			e.write('}\n')
		}
		frame.keep_empty = false
		e.frames << frame
		return
	}
	if frame.selectors.len == 0 {
		for entry in frame.entries {
			e.write_flat_entry(entry)
		}
	} else if frame.inline && !frame.has_non_decl {
		e.mark(frame.span, frame.source)
		e.write(frame.pad)
		e.write(e.flat_selectors_text(frame))
		e.write(' { ')
		for i, entry in frame.entries {
			if i > 0 {
				e.write(' ')
			}
			e.write(entry.text.trim_space())
		}
		e.write(' }\n')
	} else {
		e.mark(frame.span, frame.source)
		e.write(frame.pad)
		e.write(e.flat_selectors_text(frame))
		e.write(' {\n')
		for entry in frame.entries {
			e.write_flat_entry(entry)
		}
		e.write(frame.pad)
		e.write('}\n')
	}
	frame.entries.clear()
	frame.keep_empty = false
	e.frames << frame
}

// mark_flat_non_decl makes the current flat frame ineligible for inline layout.
fn (mut e Emitter) mark_flat_non_decl() {
	if e.frames.len == 0 {
		return
	}
	mut frame := e.frames.pop()
	frame.inline = false
	frame.has_non_decl = true
	e.frames << frame
}

// mark_flat_nested records that a rule is hoisted out of the current frame. A
// parent that becomes empty only because of hoisted children is not emitted.
fn (mut e Emitter) mark_flat_nested() {
	if e.frames.len == 0 {
		return
	}
	mut frame := e.frames.pop()
	frame.inline = false
	frame.keep_empty = false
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
	prelude := ctx.resolve_tokens(n.prelude, false)!
	prop := tokens_text_strip_first(prelude).trim_space()
	if tokens_have_substitution(n.prelude) && !is_valid_ident(prop) {
		return ctx.err(n.span, .type_,
			'interpolated property name is not a valid identifier')
	}
	value := ctx.resolve_tokens(n.value, true)!
	if value.len == 0 && !prop.starts_with('--') {
		return ctx.err(n.span, .structure, 'declaration value is empty')
	}
	return Declaration{
		span:    n.span
		source:  ctx.filename
		prelude: prelude
		value:   value
	}
}

fn (mut e Emitter) emit_rule(mut ctx EvalCtx, n Rule, opts EvalOpts, pad string) ! {
	prelude := ctx.resolve_tokens(n.prelude, false)!
	selector := tokens_text_strip_first(prelude)
	rendered_selector := render_tokens(prelude, true, pad, e.indent_unit, false)
	ctx.check_selector_text(selector, n.span)!
	if opts.rule_depth == 0 && has_parent_ref(selector) {
		return ctx.err(n.span, .structure, '`&` is not allowed at the root')
	}
	child := EvalOpts{
		rule_depth: opts.rule_depth + 1
		container:  .rule
	}
	source := if n.source == '' { ctx.filename } else { n.source }
	if e.flatten && !(e.selectors.len == 0 && body_is_declarations(n.body)) {
		root := e.selectors.len == 0
		selectors := if root {
			split_selector_list(selector)
		} else {
			combine_selectors(e.selectors, prelude, n.span, source)!
		}
		old_selectors := e.selectors
		rule_pad := if e.frames.len > 0 { e.frames[e.frames.len - 1].pad } else { pad }
		e.selectors = selectors
		e.mark_flat_nested()
		e.flush_current()
		e.frames << FlatFrame{
			selectors:  selectors
			display:    if root { rendered_selector } else { '' }
			multiline:  prelude_has_newline(prelude)
			inline:     n.layout.mode == .inline && body_is_declarations(n.body)
			span:       n.span
			source:     source
			pad:        rule_pad
			keep_empty: true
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
						e.write(rendered_selector)
						e.write(' { ')
					} else {
						e.write(' ')
					}
					e.mark(decl.span, decl.source)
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
		e.emit_inline_body(mut ctx, n, child, pad, rendered_selector, source) or {
			ctx.pop_scope()
			return err
		}
		ctx.pop_scope()
		return
	}
	e.mark(n.span, source)
	e.write(pad)
	e.write(rendered_selector)
	e.write(' {\n')
	e.emit_items(mut ctx, n.body, child, pad + e.indent_unit) or {
		ctx.pop_scope()
		return err
	}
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
	selector string, source string) ! {
	mut temp := Emitter{
		indent_unit:   e.indent_unit
		track_map:     e.track_map
		silent:        e.silent
		pos:           e.pos
		inline_buffer: true
	}
	temp.mark(n.span, source)
	temp.write(pad)
	temp.write(selector)
	temp.write(' {\n')
	temp.emit_items(mut ctx, n.body, child, pad + e.indent_unit)!
	if !temp.non_decl && temp.buffered_decls.len > 0 {
		e.mark(n.span, source)
		e.write(pad)
		e.write(selector)
		e.write(' { ')
		for i, bd in temp.buffered_decls {
			if i > 0 {
				e.write(' ')
			}
			e.mark(bd.decl.span, bd.decl.source)
			e.write_declaration(bd.decl, bd.pad)
		}
		e.write(' }\n')
		return
	}
	e.b.write_string(temp.b.str())
	if e.track_map {
		for ent in temp.entries {
			e.entries << ent
		}
	}
	e.pos = temp.pos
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
	prelude := ctx.resolve_tokens(n.prelude, true)!
	source := if n.source == '' { ctx.filename } else { n.source }
	mut text := '@' + n.name
	if prelude.len > 0 {
		text += render_tokens(prelude, false, pad, e.indent_unit, false)
	}
	name_lower := n.name.to_lower()
	is_group := is_group_atrule(name_lower)
	if e.flatten && n.has_body && is_group {
		at_pad := if e.frames.len > 0 { e.frames[e.frames.len - 1].pad } else { pad }
		e.mark_flat_nested()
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
	e.write(text)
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
		ctx.assign(names[0], first)
		if v := second {
			ctx.assign(names[1], v)
		}
	} else if names.len == 1 {
		ctx.assign(names[0], first)
	}
}

fn (mut ctx EvalCtx) eval_mixin_args(n IncludeDir, def MixinDir) ![]Value {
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
	return values
}

fn (mut ctx EvalCtx) bind_mixin_params(def MixinDir, values []Value) ! {
	ctx.scopes = [def.root, map[string]Value{}]
	for i, param in def.params {
		if i < values.len {
			ctx.scopes[1][param.name] = values[i]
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
	values := ctx.eval_mixin_args(n, def) or { return err }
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
	ctx.bind_mixin_params(def, values) or {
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

fn (mut e Emitter) check_atrule_placement(mut ctx EvalCtx, n AtRule, opts EvalOpts) ! {
	name := n.name.to_lower()
	is_prelude := name == 'charset' || name == 'import' || name == 'namespace'
	if is_prelude {
		if ctx.module_key != '' {
			return ctx.err(n.span, .structure, '@${name} is only allowed in the entry file')
		}
		if opts.container != .root || ctx.scopes.len != 1 {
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
				if n.is_default {
					if _ := ctx.lookup(n.name) {
						continue
					}
				}
				v := ctx.eval_expr(n.expr)!
				if n.is_global {
					ctx.scopes[0][n.name] = v
				} else {
					ctx.assign(n.name, v)
				}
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
					e.add_flat_entry(FlatEntry{
						text:   e.flat_entry_pad(pad) + inline_declaration_text(decl, pad) + '\n'
						span:   decl.span
						source: decl.source
						mark:   true
					})
				} else {
					e.mark(decl.span, decl.source)
					e.write(pad)
					e.write_declaration(decl, pad)
					e.write('\n')
				}
			}
			CommentNode {
				if e.silent {
					continue
				}
				if is_pragma_comment(n.text) {
					// Directives are compile-time metadata, never CSS.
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
				if opts.container != .root || ctx.scopes.len != 1 {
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
				if opts.container != .root || ctx.scopes.len != 1 {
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
				if opts.container != .root || ctx.scopes.len != 1 {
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
					if n.args.len != frame.using.len {
						return ctx.err(n.span, .type_,
							'@content expects ${frame.using.len} argument(s), got ${n.args.len}')
					}
					mut values := []Value{}
					for arg in n.args {
						values << ctx.eval_expr(arg)!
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
						ctx.assign(name, values[i])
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
}
