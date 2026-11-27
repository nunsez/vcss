module vcss

pub enum ErrCategory {
	lexical
	parse
	structure
	name
	type_
	io
	user
	unsupported
}

// str returns the diagnostic category name.
pub fn (c ErrCategory) str() string {
	return match c {
		.lexical { 'lexical' }
		.parse { 'parse' }
		.structure { 'structure' }
		.name { 'name' }
		.type_ { 'type' }
		.io { 'io' }
		.user { 'user' }
		.unsupported { 'unsupported' }
	}
}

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

const max_snippet_runes = 200
const snippet_context_runes = 80

// sanitize_snippet makes control characters visible so source text cannot
// inject ANSI escapes into terminal/CI logs.
fn sanitize_snippet(s string) string {
	mut out := []rune{}
	for r in s.runes() {
		if r == `\t` || r >= ` ` {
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

// msg renders the diagnostic in the format from §12.
pub fn (e CompileError) msg() string {
	mut b := []string{}
	b << '${sanitize_snippet(e.path)}:${e.span.line}:${e.span.col}: error: ${e.message}'
	if e.snippet != '' {
		disp, caret_col := snippet_view(e.snippet, e.span.col)
		line_no := '${e.span.line}'
		w := if line_no.len > 5 { line_no.len } else { 5 }
		b << '${pad_left(line_no, w)} | ${disp.replace('\t', ' ')}'
		b << '${' '.repeat(w)} | ${' '.repeat(caret_col - 1)}^'
	}
	for f in e.includes {
		b << '   included from ${f.path}:${f.line}:${f.col}'
	}
	if e.includes_truncated {
		b << '   included from ...'
	}
	return b.join('\n')
}

// CompileErrors aggregates diagnostics. It implements IError.
pub struct CompileErrors {
pub:
	errors []CompileError
}

// code implements IError.
pub fn (e CompileErrors) code() int {
	return 1
}

// msg renders all diagnostics.
pub fn (e CompileErrors) msg() string {
	mut parts := []string{}
	for err in e.errors {
		parts << err.msg()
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
	if err is CompileErrors {
		mut out := []CompileError{}
		for e in err.errors {
			if e.path == frame.path {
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
		return CompileErrors{
			errors: out
		}
	}
	if err is CompileError {
		if err.path == frame.path {
			return err
		}
		mut inc := err.includes.clone()
		mut truncated := err.includes_truncated
		if inc.len < 5 {
			inc << frame
		} else {
			truncated = true
		}
		return CompileError{
			...err
			includes:           inc
			includes_truncated: truncated
		}
	}
	return err
}
