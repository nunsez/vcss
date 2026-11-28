module vcss

import encoding.utf8

// format_source re-indents structural blocks while preserving line contents.
// It only changes leading whitespace, so comments, selectors and values keep
// their internal spacing.
pub fn format_source(src string, filename string, indent string) !string {
	if src.len > max_source_bytes {
		return IError(CompileErrors{
			errors: [CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
				category: .io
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
	mut line_has_sig := []bool{len: n + 1}
	mut prev := Token{}
	mut brace_stack := []bool{}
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
			for ln := start; ln <= end && ln <= n; ln++ {
				in_comment[ln] = true
			}
			continue
		}
		if t.kind == .punct && t.text == '{' {
			is_map := prev.kind == .punct
				&& (prev.text == ':' || prev.text == '[' || prev.text == ',' || prev.text == '(')
			brace_stack << is_map
			if !is_map {
				opens[t.span.line]++
			}
		} else if t.kind == .punct && t.text == '}' {
			is_map := if brace_stack.len > 0 { brace_stack.pop() } else { false }
			if !is_map {
				closes[t.span.line]++
				if !line_has_sig[t.span.line] {
					leading_closes[t.span.line]++
				}
			}
		}
		if !line_has_sig[t.span.line] {
			line_has_sig[t.span.line] = true
		}
		prev = t
	}
	mut out := []string{}
	mut depth := 0
	for ln := 1; ln <= n; ln++ {
		raw := lines[ln - 1]
		if in_comment[ln] {
			out << raw.trim_right(' \t')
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
		out << indent.repeat(line_depth) + content
		depth += opens[ln] - closes[ln]
		if depth < 0 {
			depth = 0
		}
	}
	return out.join('\n') + '\n'
}
