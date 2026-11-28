module vcss

import encoding.utf8

fn leading_whitespace(line string) string {
	mut i := 0
	for i < line.len && (line[i] == ` ` || line[i] == `\t`) {
		i++
	}
	return line[..i]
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
	lines := norm.split_into_lines()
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
	mut comment_base := []string{len: n + 1}
	mut line_has_sig := []bool{len: n + 1}
	mut line_last_token := []string{len: n + 1}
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
		}
		line_last_token[t.span.line] = t.text
	}
	mut out := []string{}
	mut depth := 0
	for ln := 1; ln <= n; ln++ {
		raw := lines[ln - 1]
		if in_comment[ln] && !line_has_sig[ln] {
			trimmed := raw.trim_right(' \t')
			base := comment_base[ln]
			content := if trimmed.starts_with(base) {
				trimmed[base.len..]
			} else {
				trimmed.trim_space()
			}
			if content == '' {
				out << ''
			} else {
				out << indent.repeat(depth) + content
			}
			depth += opens[ln] - closes[ln]
			if depth < 0 {
				depth = 0
			}
			continue
		}
		content := raw.trim_space()
		if content == '' {
			out << ''
			continue
		}
		mut line_depth := depth - leading_closes[ln]
		if line_depth < 0 {
			line_depth = 0
		}
		if ln > 1 && !in_comment[ln] && leading_closes[ln] == 0
			&& opens[ln - 1] - closes[ln - 1] <= 0 {
			last := line_last_token[ln - 1]
			if last == ':' || last in ['+', '-', '*', '/', '%', '==', '!=', '<', '>', '<=', '>='] {
				line_depth++
			}
		}
		out << indent.repeat(line_depth) + content
		depth += opens[ln] - closes[ln]
		if depth < 0 {
			depth = 0
		}
	}
	return out.join('\n') + '\n'
}
