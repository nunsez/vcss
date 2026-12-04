module vcss

import encoding.utf8
import strings

fn format_limit_error(filename string, message string) IError {
	return IError(CompileErrors{
		errors: [CompileError{
			path:     filename
			span:     Span{
				line: 1
				col:  1
			}
			category: .limit
			message:  message
		}]
	})
}

fn is_fmt_space(b u8) bool {
	return b == ` ` || b == `\t` || b == `\n` || b == `\r`
}

// collapse_code_ws normalizes whitespace only where it is code. Whitespace
// inside strings, raw literals, URLs and comments is preserved verbatim.
fn collapse_code_ws(text string) string {
	mask := build_code_mask(text)
	mut out := []u8{cap: text.len}
	mut i := 0
	for i < text.len {
		if is_fmt_space(text[i]) && mask[i] {
			mut j := i
			for j < text.len && is_fmt_space(text[j]) && mask[j] {
				j++
			}
			if out.len > 0 && j < text.len && out[out.len - 1] != ` ` {
				out << ` `
			}
			i = j
			continue
		}
		out << text[i]
		i++
	}
	return out.bytestr().trim_space()
}

struct CstFormatter {
mut:
	src                string
	filename           string
	indent             string
	out                strings.Builder
	depth              int
	max_bytes          int
	at_container_start bool
}

fn (mut f CstFormatter) write(text string) ! {
	if f.out.len + text.len > f.max_bytes {
		return IError(CompileErrors{
			errors: [CompileError{
				path:     f.filename
				span:     Span{
					line: 1
					col:  1
				}
				category: .limit
				message:  'formatted output is too large (max ${f.max_bytes} bytes)'
			}]
		})
	}
	f.out.write_string(text)
}

fn (mut f CstFormatter) line(text string) ! {
	f.write(f.indent.repeat(f.depth) + text + '\n')!
}

struct TriviaLine {
	blank bool
	block bool
	text  string
}

// parse_trivia turns leading/trailing trivia into blank and line-comment
// entries. The first and last whitespace-only lines are the tail of the
// previous line and the indentation/trailing newline before the next one, so
// they are dropped. Consecutive blank lines collapse into one.
fn parse_trivia(text string) []TriviaLine {
	raw := text.split('\n')
	mut lines := []string{}
	for i, line in raw {
		if (i == 0 || i == raw.len - 1) && line.trim_space() == '' {
			continue
		}
		lines << line
	}
	mut out := []TriviaLine{}
	mut i := 0
	for i < lines.len {
		mut line := lines[i]
		mut t := line.trim_space()
		if t == '' {
			if out.len == 0 || !out.last().blank {
				out << TriviaLine{ blank: true }
			}
			i++
			continue
		}
		if t.starts_with('//') {
			out << TriviaLine{ text: t }
			i++
			continue
		}
		if t.starts_with('/*') {
			mut comment_lines := [line]
			for !t.contains('*/') && i + 1 < lines.len {
				i++
				line = lines[i]
				t = line.trim_space()
				comment_lines << line
			}
			out << TriviaLine{
				block: true
				text:  comment_lines.join('\n')
			}
			i++
			continue
		}
		i++
	}
	return out
}

fn (mut f CstFormatter) pre_ws(text string) ! {
	if text != '' {
		lines := parse_trivia(text)
		mut first := true
		for line in lines {
			if line.blank {
				if first && f.at_container_start {
					continue
				}
				f.write('\n')!
			} else if line.block {
				f.comment(line.text, '')!
			} else {
				f.line(line.text)!
			}
			first = false
		}
	}
	f.at_container_start = false
}

// trailing emits the trivia between the last child and a closing `}` (or the
// end of the file). Comments are kept; trailing blank lines are removed.
fn (mut f CstFormatter) trailing(text string, has_children bool) ! {
	if text == '' {
		return
	}
	mut lines := parse_trivia(text)
	for lines.len > 0 && lines.last().blank {
		lines.pop()
	}
	mut first := true
	for line in lines {
		if line.blank {
			if first && !has_children {
				continue
			}
			f.write('\n')!
		} else if line.block {
			f.comment(line.text, '')!
		} else {
			f.line(line.text)!
		}
		first = false
	}
}

fn source_line_indent(src string, offset int) string {
	mut start := if offset < src.len { offset } else { src.len }
	for start > 0 && src[start - 1] != `\n` && src[start - 1] != `\r` {
		start--
	}
	mut end := start
	for end < offset && end < src.len && (src[end] == ` ` || src[end] == `\t`) {
		end++
	}
	return src[start..end]
}

fn strip_indent(line string, indent string) string {
	if indent == '' {
		return line
	}
	if line.starts_with(indent) {
		return line[indent.len..]
	}
	mut i := 0
	for i < line.len && (line[i] == ` ` || line[i] == `\t`) {
		i++
	}
	return line[i..]
}

// comment emits a block comment, preserving the relative indentation of its
// continuation lines. `base` is the source indentation of the comment's first
// line; it is empty for trivia parsed from a gap between statements.
fn (mut f CstFormatter) comment(text string, base string) ! {
	lines := text.split_into_lines()
	if lines.len == 0 {
		return
	}
	f.line(lines[0].trim_space())!
	for line in lines[1..] {
		f.line(strip_indent(line, base).trim_right(' \t\r'))!
	}
}

fn (mut f CstFormatter) block(cst &Cst, id i32, n &CvNode, header_end int) ! {
	mut start := n.span.offset
	if n.cst_kind == .if_branch && start > 0 && f.src[start - 1] == `@` {
		start--
	}
	if header_end <= start {
		f.statement(n.text)!
		return
	}
	header := f.src[start..header_end].trim_space()
	f.line(block_header(header))!
	f.depth++
	children := cst_language_children(cst, id)
	f.at_container_start = true
	for child in children {
		f.node(cst, child)!
	}
	f.trailing(n.close_pre_ws, children.len > 0)!
	f.depth--
	f.line('}')!
	f.at_container_start = false
}

fn block_header(header string) string {
	text := collapse_code_ws(header)
	if text.ends_with('{') {
		return text[..text.len - 1].trim_space() + ' {'
	}
	return text
}

fn (mut f CstFormatter) statement(text string) ! {
	mut line := collapse_code_ws(text)
	if line == '' {
		return
	}
	if !line.ends_with(';') && !line.ends_with('}') {
		line += ';'
	}
	f.line(line)!
}

fn (mut f CstFormatter) declaration(cst &Cst, id i32) ! {
	prelude := cst_child_kind(cst, id, .prelude) or { -1 }
	value := cst_child_kind(cst, id, .value) or { -1 }
	property := if prelude >= 0 {
		collapse_code_ws(cst_fragment_text_strip_first(cst, prelude))
	} else {
		''
	}
	text := if value >= 0 {
		collapse_code_ws(cst_fragment_text_strip_first(cst, value))
	} else {
		''
	}
	f.line('${property}: ${text};')!
}

fn (mut f CstFormatter) node(cst &Cst, id i32) ! {
	n := cst.node(id)
	payload := cst.cst_payload_of(n)
	f.pre_ws(n.pre_ws)!
	match n.cst_kind {
		.comment {
			f.comment(n.text, source_line_indent(f.src, n.span.offset))!
		}
		.declaration {
			f.declaration(cst, id)!
		}
		.rule, .at_rule, .mixin, .each {
			if payload.header_end > 0 {
				f.block(cst, id, n, payload.header_end)!
			} else {
				f.statement(n.text)!
			}
		}
		.include {
			if payload.header_end > 0 {
				f.block(cst, id, n, payload.header_end)!
			} else {
				f.statement(n.text)!
			}
		}
		.if_chain {
			for child in cst_children_kind(cst, id, .if_branch) {
				f.node(cst, child)!
			}
		}
		.if_branch {
			if payload.header_end > 0 {
				f.block(cst, id, n, payload.header_end)!
			} else {
				f.statement(n.text)!
			}
		}
		.var_decl, .use, .forward, .warn, .error, .content {
			f.statement(n.text)!
		}
		else {
			for child in cst_language_children(cst, id) {
				f.node(cst, child)!
			}
		}
	}
}

fn check_fmt_depth(src string, filename string) ! {
	mask := build_code_mask(src)
	mut depth := 0
	for i, c in src {
		if !mask[i] {
			continue
		}
		if c == `{` || c == `[` || c == `(` {
			depth++
			if depth > max_fmt_depth {
				return format_limit_error(filename,
					'nesting is too deep (max ${max_fmt_depth})')
			}
		} else if c == `}` || c == `]` || c == `)` {
			if depth > 0 {
				depth--
			}
		}
	}
}

// format_source formats a document from its lossless CST. It canonicalizes
// block layout and code whitespace, keeps strings, raw literals and comments
// verbatim, and never re-tokenizes a statement on its own.
pub fn format_source(src string, filename string, indent string) !string {
	if src.len > max_source_bytes {
		return IError(CompileErrors{
			errors: [CompileError{
				path:     filename
				span:     Span{
					line: 1
					col:  1
				}
				category: .limit
				message:  'input is too large (max ${max_source_bytes} bytes)'
			}]
		})
	}
	norm := normalize_source(src)
	if norm == '' {
		return ''
	}
	if !utf8.validate_str(norm) {
		return IError(CompileErrors{
			errors: [CompileError{
				path:     filename
				span:     Span{
					line: 1
					col:  1
				}
				category: .lexical
				message:  'input is not valid UTF-8'
			}]
		})
	}
	if indent.len > max_fmt_indent_bytes {
		return format_limit_error(filename,
			'indent is too long (max ${max_fmt_indent_bytes} bytes)')
	}
	check_fmt_depth(norm, filename)!
	lines := norm.split_into_lines()
	if lines.len > max_fmt_lines {
		return format_limit_error(filename,
			'input has too many lines (max ${max_fmt_lines})')
	}
	doc := parse_document(norm, filename, .root, true, false)
	mut lexical := []CompileError{}
	for e in doc.errors {
		if e.category == .lexical {
			lexical << e
		}
	}
	if lexical.len > 0 {
		sort_errors(mut lexical)
		return IError(CompileErrors{
			errors: lexical
		})
	}
	cst := cst_from_document(doc, false)
	root := cst_root_id(&cst)
	mut f := CstFormatter{
		src:       norm
		filename:  filename
		indent:    indent
		max_bytes: max_output_bytes
	}
	children := cst_language_children(&cst, root)
	f.at_container_start = true
	for child in children {
		f.node(&cst, child)!
	}
	f.trailing(cst.node(root).close_pre_ws, children.len > 0)!
	return f.out.str()
}
