module vcss

// ErrCategory is the stable diagnostic category used by the CLI and tooling.
pub enum ErrCategory {
	lexical
	parse
	structure
	name
	type_
	io
	limit
	user
	unsupported
	lint
}

// str returns the diagnostic category name.
pub fn (c ErrCategory) str() string {
	return match c {
		.lexical { 'lexical' }
		.parse { 'parse' }
		.structure { 'structure' }
		.name { 'name' }
		.type_ { 'type_' }
		.io { 'io' }
		.limit { 'limit' }
		.user { 'user' }
		.unsupported { 'unsupported' }
		.lint { 'lint' }
	}
}

// DiagnosticLayer separates always-on compiler diagnostics from opt-in lint
// advisories. Lint never blocks emit and never changes CSS.
pub enum DiagnosticLayer {
	core
	lint
}

// str returns the diagnostic layer name.
pub fn (l DiagnosticLayer) str() string {
	return match l {
		.core { 'core' }
		.lint { 'lint' }
	}
}

// diagnostic_code returns the stable machine-readable code used by tooling,
// such as the LSP `code` field. It differs from str() only for `type_`, which
// is spelled `type` on the wire.
pub fn (c ErrCategory) diagnostic_code() string {
	return if c == .type_ { 'type' } else { c.str() }
}

// IncludeFrame is one `included from` location attached to a diagnostic.
pub struct IncludeFrame {
pub:
	path string
	line int
	col  int
}

// CompileError is a single diagnostic. It implements IError so it can be
// propagated through V's `!` mechanism.
pub struct CompileError {
pub mut:
	path               string
	span               Span
	category           ErrCategory
	message            string
	snippet            string
	includes           []IncludeFrame
	includes_truncated bool
}

// code implements IError.
pub fn (e CompileError) code() int {
	return 1
}

// CompileWarning is a non-fatal diagnostic produced by @warn or a lint pass.
pub struct CompileWarning {
pub:
	path               string
	span               Span
	category           ErrCategory
	layer              DiagnosticLayer
	pass               string
	message            string
	includes           []IncludeFrame
	includes_truncated bool
}

fn warning_include_lines(w CompileWarning) []string {
	mut b := []string{}
	for f in w.includes {
		b << '   included from ${sanitize_snippet(f.path)}:${f.line}:${f.col}'
	}
	if w.includes_truncated {
		b << '   included from ...'
	}
	return b
}

// msg renders the warning in the same `path:line:col: warning: message`
// format used by the CLI.
pub fn (w CompileWarning) msg() string {
	mut b := []string{}
	b << '${sanitize_snippet(w.path)}:${w.span.line}:${w.span.col}: warning: ${sanitize_snippet(w.message)}'
	b << warning_include_lines(w)
	return b.join('\n')
}

// error_msg renders the warning with error severity for --warnings-as-errors.
pub fn (w CompileWarning) error_msg() string {
	mut b := []string{}
	b << '${sanitize_snippet(w.path)}:${w.span.line}:${w.span.col}: error: ${sanitize_snippet(w.message)}'
	b << warning_include_lines(w)
	return b.join('\n')
}

// add_warning_includes appends an include frame to warnings from start onward.
// A frame equal to the warning location is skipped, matching error handling.
fn add_warning_includes(warnings []CompileWarning, start int, frame IncludeFrame) []CompileWarning {
	mut out := warnings.clone()
	for i := start; i < out.len; i++ {
		w := out[i]
		if w.path == frame.path && w.span.line == frame.line && w.span.col == frame.col {
			continue
		}
		mut inc := w.includes.clone()
		mut truncated := w.includes_truncated
		if inc.len < 5 {
			inc << frame
		} else {
			truncated = true
		}
		out[i] = CompileWarning{
			...w
			includes:           inc
			includes_truncated: truncated
		}
	}
	return out
}

fn is_unsafe_format_rune(r rune) bool {
	c := int(r)
	return c == 0x061c || c == 0xfeff || (c >= 0x200b && c <= 0x200f)
		|| (c >= 0x202a && c <= 0x202e) || (c >= 0x2060 && c <= 0x206f)
}

// sanitize_snippet makes control characters visible so source text cannot
// inject ANSI escapes or Unicode bidi/format controls into terminal/CI logs.
fn sanitize_snippet(s string) string {
	mut out := []rune{}
	for r in s.runes() {
		c := int(r)
		if r == `\t` || (r >= ` ` && c != 0x7f && !(c >= 0x80 && c <= 0x9f)
			&& !is_unsafe_format_rune(r)) {
			out << r
		} else {
			out << `?`
		}
	}
	return out.string()
}

// snippet_view returns a bounded window around col and the adjusted caret.
fn snippet_view(s string, col int) (string, int) {
	clean := sanitize_snippet(s)
	runes := clean.runes()
	mut c := col
	if c < 1 {
		c = 1
	}
	if c > runes.len {
		c = runes.len
	}
	if runes.len <= max_snippet_runes {
		return clean, c
	}
	mut start := c - 1 - snippet_context_runes
	if start < 0 {
		start = 0
	}
	if start + max_snippet_runes > runes.len {
		start = runes.len - max_snippet_runes
	}
	end := start + max_snippet_runes
	mut disp := runes[start..end].string()
	mut caret := c - start
	if start > 0 {
		disp = '…' + disp
		caret++
	}
	if end < runes.len {
		disp += '…'
	}
	return disp, caret
}

// msg renders the diagnostic in the format from §10.
pub fn (e CompileError) msg() string {
	mut b := []string{}
	b << '${sanitize_snippet(e.path)}:${e.span.line}:${e.span.col}: error: ${sanitize_snippet(e.message)}'
	if e.snippet != '' {
		disp, caret_col := snippet_view(e.snippet, e.span.col)
		line_no := '${e.span.line}'
		w := if line_no.len > 5 { line_no.len } else { 5 }
		b << '${pad_left(line_no, w)} | ${disp.replace('\t', ' ')}'
		b << '${' '.repeat(w)} | ${' '.repeat(caret_col - 1)}^'
	}
	for f in e.includes {
		b << '   included from ${sanitize_snippet(f.path)}:${f.line}:${f.col}'
	}
	if e.includes_truncated {
		b << '   included from ...'
	}
	return b.join('\n')
}

// CompileErrors aggregates diagnostics. It implements IError.
pub struct CompileErrors {
pub:
	errors   []CompileError
	warnings []CompileWarning
}

// attach_warnings preserves warnings collected before an evaluation error.
fn attach_warnings(err IError, warnings []CompileWarning) IError {
	if warnings.len == 0 {
		return err
	}
	if err is CompileErrors {
		mut all := err.warnings.clone()
		all << warnings
		return IError(CompileErrors{
			errors:   err.errors
			warnings: all
		})
	}
	if err is CompileError {
		return IError(CompileErrors{
			errors:   [err]
			warnings: warnings
		})
	}
	return err
}

// code implements IError.
pub fn (e CompileErrors) code() int {
	return 1
}

// msg renders all errors followed by all warnings.
pub fn (e CompileErrors) msg() string {
	mut parts := []string{}
	for err in e.errors {
		parts << err.msg()
	}
	for warning in e.warnings {
		parts << warning.msg()
	}
	return parts.join('\n')
}

fn pad_left(s string, width int) string {
	if s.len >= width {
		return s
	}
	return ' '.repeat(width - s.len) + s
}

fn sort_errors(mut errs []CompileError) {
	errs.sort_with_compare(fn (a &CompileError, b &CompileError) int {
		if a.includes.len != b.includes.len {
			return a.includes.len - b.includes.len
		}
		if a.path != b.path {
			return if a.path < b.path { -1 } else { 1 }
		}
		if a.span.line != b.span.line {
			return a.span.line - b.span.line
		}
		return a.span.col - b.span.col
	})
}

// add_include appends an include frame to every diagnostic in the error.
fn add_include(err IError, frame IncludeFrame) IError {
	mut list := []CompileError{}
	mut warnings := []CompileWarning{}
	mut multi := false
	if err is CompileErrors {
		multi = true
		list = err.errors.clone()
		warnings = err.warnings
	} else if err is CompileError {
		list = [err]
	} else {
		return err
	}
	mut out := []CompileError{cap: list.len}
	for e in list {
		if e.path == frame.path && e.span.line == frame.line && e.span.col == frame.col {
			out << e
			continue
		}
		mut inc := e.includes.clone()
		mut truncated := e.includes_truncated
		if inc.len < 5 {
			inc << frame
		} else {
			truncated = true
		}
		out << CompileError{
			...e
			includes:           inc
			includes_truncated: truncated
		}
	}
	if multi {
		return CompileErrors{
			errors:   out
			warnings: warnings
		}
	}
	return out[0]
}
