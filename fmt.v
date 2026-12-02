module vcss

import encoding.utf8

fn leading_whitespace(line string) string {
	mut i := 0
	for i < line.len && (line[i] == ` ` || line[i] == `\t`) {
		i++
	}
	return line[..i]
}

fn format_limit_error(filename string, message string) IError {
	return IError(CompileErrors{
		errors: [CompileError{
			path:     filename
			span:     Span{ line: 1, col: 1 }
			category: .limit
			message:  message
		}]
	})
}

// fmt_vcss_directives are the at-rules whose lines are vcss statements. Their
// separators are normalized; ordinary CSS is left untouched.
const fmt_vcss_directives = ['use', 'forward', 'mixin', 'include', 'content', 'if', 'else', 'each',
	'warn', 'error']!

// is_fmt_space reports whether b is inline whitespace.
fn is_fmt_space(b u8) bool {
	return b == ` ` || b == `\t`
}

// is_vcss_statement_line reports whether content starts a vcss statement whose
// inline separators may be normalized.
fn is_vcss_statement_line(content string) bool {
	if content.starts_with('$') {
		return content.len > 1 && is_css_ident_start(content[1])
	}
	if !content.starts_with('@') {
		return false
	}
	mut i := 1
	for i < content.len && is_css_ident_char(content[i]) {
		i++
	}
	return content[1..i].to_lower() in fmt_vcss_directives
}

// normalize_vcss_line removes inline whitespace before separators in a vcss
// statement. Strings, raw literals and comments keep their contents because the
// code mask marks them as non-code.
fn normalize_vcss_line(line string) string {
	mask := build_code_mask(line)
	mut out := []u8{cap: line.len}
	mut i := 0
	for i < line.len {
		c := line[i]
		if is_fmt_space(c) && mask[i] {
			mut j := i
			for j < line.len && is_fmt_space(line[j]) && mask[j] {
				j++
			}
			mut remove := i > 0 && (line[i - 1] == `(` || line[i - 1] == `[`)
				&& mask[i - 1]
			if !remove && j < line.len && mask[j] {
				remove = line[j] in [`;`, `,`, `)`, `]`]
				if !remove && line[j] == `:` {
					// `:=` is an operator, not a name/value separator.
					if j + 1 < line.len && line[j + 1] == `=` {
						remove = false
					} else {
						remove = is_vcss_colon_context(line, i, mask)
					}
				}
			}
			if !remove {
				for k := i; k < j; k++ {
					out << line[k]
				}
			}
			i = j
			continue
		}
		out << c
		i++
	}
	return out.bytestr()
}

// is_vcss_colon_context reports whether whitespace before a colon separates a
// vcss variable/parameter/config key from its value. A colon in a value (for
// example a selector stored in a variable) must keep its whitespace.
fn is_vcss_colon_context(line string, ws int, mask []bool) bool {
	mut k := ws - 1
	if k < 0 || !is_css_ident_char(line[k]) || !mask[k] {
		return false
	}
	for k >= 0 && is_css_ident_char(line[k]) {
		k--
	}
	if k < 0 || line[k] != `$` || !mask[k] {
		return false
	}
	mut p := k - 1
	for p >= 0 && is_fmt_space(line[p]) {
		p--
	}
	return p < 0 || line[p] == `(` || line[p] == `[` || line[p] == `,`
}

// format_source re-indents structural blocks, collapses consecutive blank
// lines to one and normalizes separators in vcss statements. Ordinary CSS
// lines keep their internal spacing, and comments, strings and raw literals are
// never rewritten. Braces, brackets and parentheses all open a continuation
// level, which keeps maps, lists and wrapped arguments aligned.
pub fn format_source(src string, filename string, indent string) !string {
	if src.len > max_source_bytes {
		return IError(CompileErrors{
			errors: [CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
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
				span:     Span{ line: 1, col: 1 }
				category: .lexical
				message:  'input is not valid UTF-8'
			}]
		})
	}
	if indent.len > max_fmt_indent_bytes {
		return format_limit_error(filename,
			'indent is too long (max ${max_fmt_indent_bytes} bytes)')
	}
	lines := norm.split_into_lines()
	if lines.len > max_fmt_lines {
		return format_limit_error(filename,
			'input has too many lines (max ${max_fmt_lines})')
	}
	mut lx := new_lexer(norm, filename, 0, 1, 1, lines)
	toks := lx.tokenize()
	if lx.errors.len > 0 {
		mut errs := lx.errors.clone()
		sort_errors(mut errs)
		return IError(CompileErrors{
			errors: errs
		})
	}
	n := lines.len
	mut opens := []int{len: n + 1}
	mut closes := []int{len: n + 1}
	mut leading_closes := []int{len: n + 1}
	mut in_comment := []bool{len: n + 1}
	mut multiline_comment := []bool{len: n + 1}
	mut in_raw := []bool{len: n + 1}
	mut trailing_raw := []bool{len: n + 1}
	mut in_string := []bool{len: n + 1}
	mut in_url := []bool{len: n + 1}
	mut comment_base := []string{len: n + 1}
	mut line_has_sig := []bool{len: n + 1}
	mut line_last_token := []string{len: n + 1}
	mut line_first_str := []bool{len: n + 1}
	mut line_last_str := []bool{len: n + 1}
	for t in toks {
		if t.kind == .eof {
			break
		}
		if t.span.line < 1 || t.span.line > n {
			continue
		}
		if t.kind == .comment {
			start := t.span.line
			end := start + t.text.count('\n')
			base := leading_whitespace(lines[start - 1])
			for ln := start; ln <= end && ln <= n; ln++ {
				in_comment[ln] = true
				comment_base[ln] = base
				if end > start {
					multiline_comment[ln] = true
				}
			}
			continue
		}
		if t.kind == .raw_lit {
			start := t.span.line
			end := start + t.text.count('\n')
			for ln := start + 1; ln <= end && ln <= n; ln++ {
				in_raw[ln] = true
			}
			// The start line ends inside the literal when the literal spans
			// lines, so its trailing whitespace is part of the value.
			for ln := start; ln < end && ln <= n; ln++ {
				trailing_raw[ln] = true
			}
		}
		if t.kind == .str_lit || t.kind == .url {
			start := t.span.line
			end := start + t.text.count('\n')
			for ln := start + 1; ln <= end && ln <= n; ln++ {
				if t.kind == .str_lit {
					in_string[ln] = true
				} else {
					in_url[ln] = true
				}
			}
		}
		if t.kind == .punct {
			match t.text {
				'{', '[', '(' {
					opens[t.span.line]++
				}
				'}', ']', ')' {
					closes[t.span.line]++
					if !line_has_sig[t.span.line] {
						leading_closes[t.span.line]++
					}
				}
				else {}
			}
		}
		if !line_has_sig[t.span.line] {
			line_has_sig[t.span.line] = true
			line_first_str[t.span.line] = t.kind == .str_lit
		}
		line_last_token[t.span.line] = t.text
		line_last_str[t.span.line] = t.kind == .str_lit
	}
	// last_sig[ln] is the last line at or before ln that holds a real token, so
	// a comment line between two parts of a value does not break the lookup.
	mut last_sig := []int{len: n + 1}
	for ln := 1; ln <= n; ln++ {
		last_sig[ln] = if line_has_sig[ln] { ln } else { last_sig[ln - 1] }
	}
	mut next_sig := []int{len: n + 2}
	for ln := n; ln >= 1; ln-- {
		next_sig[ln] = if line_has_sig[ln] { ln } else { next_sig[ln + 1] }
	}
	mut out := []string{}
	mut out_bytes := 0
	mut depth := 0
	mut prev_blank := false
	for ln := 1; ln <= n; ln++ {
		raw := lines[ln - 1]
		if multiline_comment[ln] {
			out_bytes += raw.len + 1
			if out_bytes > max_output_bytes {
				return format_limit_error(filename,
					'formatted output is too large (max ${max_output_bytes} bytes)')
			}
			out << raw
			prev_blank = false
			depth += opens[ln] - closes[ln]
			if depth < 0 {
				depth = 0
			}
			if depth > max_fmt_depth {
				return format_limit_error(filename,
					'nesting is too deep (max ${max_fmt_depth})')
			}
			continue
		}
		if in_raw[ln] || in_string[ln] || in_url[ln] {
			out_bytes += raw.len + 1
			if out_bytes > max_output_bytes {
				return format_limit_error(filename,
					'formatted output is too large (max ${max_output_bytes} bytes)')
			}
			out << raw
			prev_blank = false
			depth += opens[ln] - closes[ln]
			if depth < 0 {
				depth = 0
			}
			if depth > max_fmt_depth {
				return format_limit_error(filename,
					'nesting is too deep (max ${max_fmt_depth})')
			}
			continue
		}
		if in_comment[ln] && !line_has_sig[ln] {
			trimmed := raw.trim_right(' \t')
			base := comment_base[ln]
			content := if trimmed.starts_with(base) {
				trimmed[base.len..]
			} else {
				trimmed.trim_space()
			}
			if content == '' {
				out_bytes++
				if out_bytes > max_output_bytes {
					return format_limit_error(filename,
						'formatted output is too large (max ${max_output_bytes} bytes)')
				}
				out << ''
				prev_blank = false
			} else {
				// A comment between two parts of a continued text value stays
				// with that value.
				mut level := depth
				prev := last_sig[ln - 1]
				next := next_sig[ln + 1]
				if prev > 0 && next > 0 && line_last_str[prev] && line_first_str[next] {
					level++
				}
				line := indent.repeat(level) + content
				out_bytes += line.len + 1
				if out_bytes > max_output_bytes {
					return format_limit_error(filename,
						'formatted output is too large (max ${max_output_bytes} bytes)')
				}
				out << line
				prev_blank = false
			}
			depth += opens[ln] - closes[ln]
			if depth < 0 {
				depth = 0
			}
			if depth > max_fmt_depth {
				return format_limit_error(filename,
					'nesting is too deep (max ${max_fmt_depth})')
			}
			continue
		}
		content := if trailing_raw[ln] { raw.trim_left(' \t') } else { raw.trim_space() }
		if content == '' {
			if prev_blank {
				continue
			}
			out_bytes++
			if out_bytes > max_output_bytes {
				return format_limit_error(filename,
					'formatted output is too large (max ${max_output_bytes} bytes)')
			}
			out << ''
			prev_blank = true
			continue
		}
		mut line_depth := depth - leading_closes[ln]
		if line_depth < 0 {
			line_depth = 0
		}
		if ln > 1 && leading_closes[ln] == 0 && opens[ln - 1] - closes[ln - 1] <= 0 {
			prev := last_sig[ln - 1]
			// A text literal continued on the next line gets one level, so the
			// formatter and the parser agree on where a value continues.
			if line_first_str[ln] && prev > 0 && line_last_str[prev] {
				line_depth++
			} else if !in_comment[ln] {
				last := line_last_token[ln - 1]
				if last == ':' || last in ['+', '-', '*', '/', '%', '==', '!=', '<', '>', '<=',
					'>='] {
					line_depth++
				}
			}
		}
		formatted := if is_vcss_statement_line(content) {
			normalize_vcss_line(content)
		} else {
			content
		}
		line := indent.repeat(line_depth) + formatted
		prev_blank = false
		out_bytes += line.len + 1
		if out_bytes > max_output_bytes {
			return format_limit_error(filename,
				'formatted output is too large (max ${max_output_bytes} bytes)')
		}
		out << line
		depth += opens[ln] - closes[ln]
		if depth < 0 {
			depth = 0
		}
		if depth > max_fmt_depth {
			return format_limit_error(filename,
				'nesting is too deep (max ${max_fmt_depth})')
		}
	}
	return out.join('\n') + '\n'
}
