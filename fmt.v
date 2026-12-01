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

// format_source re-indents structural blocks while preserving line contents.
// It only changes leading whitespace, so comments, selectors and values keep
// their internal spacing. Braces, brackets and parentheses all open a
// continuation level, which keeps maps, lists and wrapped arguments aligned.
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
	for ln := 1; ln <= n; ln++ {
		raw := lines[ln - 1]
		if in_raw[ln] || in_string[ln] || in_url[ln] {
			out_bytes += raw.len + 1
			if out_bytes > max_output_bytes {
				return format_limit_error(filename,
					'formatted output is too large (max ${max_output_bytes} bytes)')
			}
			out << raw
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
			out_bytes++
			if out_bytes > max_output_bytes {
				return format_limit_error(filename,
					'formatted output is too large (max ${max_output_bytes} bytes)')
			}
			out << ''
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
		line := indent.repeat(line_depth) + content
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
