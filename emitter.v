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
	display         string
	display_entries []SourceMapEntry
	multiline       bool
	inline          bool
	has_non_decl    bool
	span            Span
	source          string
	pad             string
	entries         []FlatEntry
	keep_empty      bool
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
	overflow       bool
}

fn (mut e Emitter) write(text string) {
	if e.silent || text == '' || e.overflow {
		return
	}
	if e.b.len + text.len > max_output_bytes {
		e.overflow = true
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

// write_tokens_mapped writes tokens with the same layout as render_tokens and
// records a source-map entry before every token that carries a source span.
// This is what makes value and property mappings point at the authored token
// instead of only at the declaration start.
fn (mut e Emitter) write_tokens_mapped(tokens []Token, strip_first bool, base_pad string, value_mode bool) {
	if e.silent || tokens.len == 0 {
		return
	}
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
			e.write(reindent_ws(t.pre_ws, base_pad, e.indent_unit, value_mode, line_depth))
		}
		if t.source != '' && t.span.line > 0 {
			e.mark(t.span, t.source)
		}
		e.write(t.text)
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
}

// render_fragment serializes a component-value fragment with the same
// continuation indentation as render_tokens.
fn render_fragment(f CssFragment, strip_first bool, base_pad string, indent_unit string, value_mode bool) string {
	mut temp := Emitter{
		indent_unit: indent_unit
	}
	temp.write_fragment_mapped(f, strip_first, base_pad, value_mode)
	return temp.b.str()
}

struct FragmentWriterState {
mut:
	depth int
	first bool
}

fn (mut e Emitter) write_fragment_node(tree &CssTree, id i32, strip_first bool, base_pad string, value_mode bool, mut st FragmentWriterState) {
	n := tree.node(id)
	if !(strip_first && st.first) {
		e.write(reindent_ws(n.pre_ws, base_pad, e.indent_unit, value_mode, st.depth))
	}
	st.first = false
	if n.source != '' && n.span.line > 0 {
		e.mark(n.span, n.source)
	}
	e.write(n.text)
	match n.kind {
		.simple_block, .function {
			st.depth++
			children := tree.children_of(n)
			for child in children {
				e.write_fragment_node(tree, child, false, base_pad, value_mode, mut st)
			}
			if st.depth > 0 {
				st.depth--
			}
			if !n.is_unclosed() {
				e.write(reindent_ws(n.close_pre_ws, base_pad, e.indent_unit, value_mode, st.depth))
				e.write(if n.kind == .function { ')' } else { css_open_close(n.text) })
			}
		}
		else {}
	}
}

// write_fragment_mapped writes a component-value fragment and records a
// source-map entry before every node that carries an authored span.
fn (mut e Emitter) write_fragment_mapped(f CssFragment, strip_first bool, base_pad string, value_mode bool) {
	if e.silent || f.tree.root_count <= 0 || f.tree.root_start < 0 {
		return
	}
	mut st := FragmentWriterState{
		first: true
	}
	children := if f.tree.root_start >= 0 {
		start := int(f.tree.root_start)
		mut end := start + int(f.tree.root_count)
		if end > f.tree.children.len {
			end = f.tree.children.len
		}
		f.tree.children[start..end]
	} else {
		[]i32{}
	}
	for child in children {
		e.write_fragment_node(&f.tree, child, strip_first, base_pad, value_mode, mut st)
	}
}

fn (mut e Emitter) write_declaration(decl Declaration, pad string) {
	e.write_fragment_mapped(decl.prelude, true, pad, false)
	// Always a space after the colon: an empty custom property is `--x: ;`,
	// because `--x:;` has no value token and is not a valid declaration.
	e.write(': ')
	e.write_fragment_mapped(decl.value, true, pad, true)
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

fn prelude_has_newline(prelude CssFragment) bool {
	return fragment_has_newline(prelude)
}

fn unused_prelude_has_newline(prelude []Token) bool {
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

fn (mut e Emitter) write_entries(entries []SourceMapEntry) {
	if !e.track_map || entries.len == 0 {
		return
	}
	base_line := e.pos.line
	base_col := e.pos.col
	for ent in entries {
		e.entries << SourceMapEntry{
			gen_line: base_line + ent.gen_line
			gen_col:  if ent.gen_line == 0 { base_col + ent.gen_col } else { ent.gen_col }
			source:   ent.source
			src_line: ent.src_line
			src_col:  ent.src_col
		}
	}
}

// write_flat_selectors writes the selector text and, for a root rule, the
// token-level entries captured when the authored selector was rendered.
fn (mut e Emitter) write_flat_selectors(frame &FlatFrame) {
	if frame.display != '' && frame.display_entries.len > 0 {
		e.write_entries(frame.display_entries)
		e.write(frame.display)
	} else {
		e.write(e.flat_selectors_text(frame))
	}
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
			e.write_flat_selectors(frame)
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
		e.write_flat_selectors(frame)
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
		e.write_flat_selectors(frame)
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
