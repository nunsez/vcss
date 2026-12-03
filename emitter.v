module vcss

import strings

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

struct Emitter {
mut:
	out_css      CssTree
	out_len      int
	pending_span Span
	pending_src  string
	indent_unit  string
	// silent evaluates nodes without building CSS or source maps. It is used
	// by inspect_module, where only exports and diagnostics matter.
	silent            bool
	track_map         bool
	entries           []SourceMapEntry
	pos               MapPos
	collect_selectors bool
	selector_stack    [][]string
	selector_entries  []SelectorMapEntry
	seen_css          bool
	seen_style        bool
	seen_use          bool
	seen_charset      bool
	seen_namespace    bool
	seen_other_at     bool
	overflow          bool
	max_output_bytes  int
}

fn (e &Emitter) limit_output_bytes() int {
	return if e.max_output_bytes > 0 { e.max_output_bytes } else { max_output_bytes }
}

fn (mut e Emitter) write(text string) {
	if e.silent || text == '' || e.overflow {
		return
	}
	if e.out_len + text.len > e.limit_output_bytes() {
		e.overflow = true
		return
	}
	id := e.out_css.add_node(CvNode{
		kind:   .preserved_token
		text:   text
		span:   e.pending_span
		source: e.pending_src
		pos:    CssPos{
			start: e.out_len
			end:   e.out_len + text.len
		}
	})
	e.out_css.children << id
	e.out_css.root_count++
	e.out_len += text.len
	e.pending_span = Span{}
	e.pending_src = ''
	if e.track_map {
		advance_pos(text, mut e.pos)
	}
}

// output returns the emitted CSS from the output CST.
fn (e &Emitter) output() string {
	return e.out_css.serialize()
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

// write_raw_css writes a raw module line by line and marks every line with its
// authored span. The bytes stay untouched; source maps become 1:1 per line.
fn (mut e Emitter) write_raw_css(text string, source string, indent string) {
	mut start := 0
	mut line := 1
	for i, c in text {
		if c != `\n` {
			continue
		}
		e.write(indent)
		e.mark(Span{
			line: line
			col:  1
		}, source)
		e.write(text[start..i + 1])
		start = i + 1
		line++
	}
	if start < text.len {
		e.write(indent)
		e.mark(Span{
			line: line
			col:  1
		}, source)
		e.write(text[start..])
	}
}

// append_layered_entries rebases module source-map entries inside an @layer
// block: every line is shifted right by the layer indentation.
fn (mut e Emitter) append_layered_entries(entries []SourceMapEntry, base_line int, indent_len int) {
	for ent in entries {
		e.entries << SourceMapEntry{
			gen_line: base_line + ent.gen_line
			gen_col:  ent.gen_col + indent_len
			source:   ent.source
			src_line: ent.src_line
			src_col:  ent.src_col
		}
	}
}

fn (mut e Emitter) mark(span Span, source string) {
	if e.silent || !e.track_map {
		return
	}
	e.pending_span = span
	e.pending_src = source
}

// cst_entries derives token-level source-map entries from the output CST.
// Every marked write becomes one node carrying its authored span.
fn (e &Emitter) cst_entries() []SourceMapEntry {
	mut out := []SourceMapEntry{}
	if !e.track_map || e.out_css.nodes.len == 0 {
		return out
	}
	text := e.out_css.serialize()
	mut line_starts := []int{}
	line_starts << 0
	for i, c in text {
		if c == `\n` {
			line_starts << i + 1
		}
	}
	for n in e.out_css.nodes {
		if n.span.line <= 0 || n.source == '' {
			continue
		}
		mut gen_line := 0
		mut line_start := 0
		for i, start in line_starts {
			if start > n.pos.start {
				break
			}
			gen_line = i
			line_start = start
		}
		line_end := if gen_line + 1 < line_starts.len {
			line_starts[gen_line + 1]
		} else {
			text.len
		}
		prefix := utf16_prefix(text[line_start..line_end])
		runes := text[line_start..n.pos.start].runes().len
		out << SourceMapEntry{
			gen_line: gen_line
			gen_col:  utf16_col_from_prefix(prefix, runes)
			source:   n.source
			src_line: n.span.line - 1
			src_col:  n.span.col - 1
		}
	}
	return out
}

// all_entries merges CST-derived entries with entries rebased from included
// modules and sorts them by generated position.
fn (e &Emitter) all_entries() []SourceMapEntry {
	mut out := e.cst_entries()
	out << e.entries
	out.sort_with_compare(fn (a &SourceMapEntry, b &SourceMapEntry) int {
		if a.gen_line != b.gen_line {
			return if a.gen_line < b.gen_line { -1 } else { 1 }
		}
		if a.gen_col != b.gen_col {
			return if a.gen_col < b.gen_col { -1 } else { 1 }
		}
		return 0
	})
	return out
}

// append_rebased_entries copies source-map entries collected in a temporary
// emitter onto the final output position. `col_shift` adjusts first-line
// columns when leading whitespace was trimmed.
fn (mut e Emitter) append_rebased_entries(entries []SourceMapEntry, base_line int, base_col int, col_shift int) {
	for ent in entries {
		mut gen_col := ent.gen_col
		if ent.gen_line == 0 {
			gen_col += col_shift
			if gen_col < 0 {
				gen_col = 0
			}
			gen_col += base_col
		}
		e.entries << SourceMapEntry{
			gen_line: base_line + ent.gen_line
			gen_col:  gen_col
			source:   ent.source
			src_line: ent.src_line
			src_col:  ent.src_col
		}
	}
}
