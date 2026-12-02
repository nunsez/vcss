module vcss

// pragma_marker is the literal marker of a file-header directive comment. The
// directive name follows after whitespace.
const pragma_marker = '@vcss'

const pragma_malformed_message = 'malformed @vcss directive; expected `@vcss name` or `@vcss name = value`'

// PragmaDirective is one parsed `// @vcss name [= value]` line comment.
struct PragmaDirective {
	name      string
	value     string
	has_value bool
	offset    int
}

// parse_pragma reads per-file directives from the header of src. A directive is
// a line comment of the form `// @vcss name` or `// @vcss name = value` that
// appears before the first non-comment content. A directive found later is
// ignored with a warning, so a misplaced pragma is never silently active.
//
// Block comments are ordinary CSS comments: they are emitted and never act as
// directives. A block comment that looks like an old `/* @vcss: ... */` pragma
// gets a migration warning.
fn parse_pragma(src string, filename string) (Pragma, []CompileWarning) {
	mut p := Pragma{}
	mut warnings := []CompileWarning{}
	mut seen := map[string]bool{}
	mut in_header := true
	mut i := 0
	for i < src.len {
		c := src[i]
		if c == ` ` || c == `\t` || c == `\n` || c == `\r` {
			i++
			continue
		}
		if c == `"` || c == `'` {
			// Skip string contents: `"// @vcss x"` is not a directive.
			in_header = false
			i = skip_pragma_string(src, i)
			continue
		}
		if c == `\`` {
			// Raw CSS text is opaque: `// @vcss x` inside backticks is not a
			// directive and must not produce a misplaced-directive warning.
			in_header = false
			i = skip_pragma_raw(src, i)
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `/`
			&& (i == 0 || is_code_comment_boundary(src[i - 1])) {
			end := scan_line_comment(src, i)
			apply_pragma_line(src[i + 2..end], i, in_header, src, filename, mut p, mut seen,
				mut warnings)
			i = end
			if warnings.len >= max_errors {
				break
			}
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			end := pragma_comment_end(src, i + 2)
			if end < 0 {
				// Unclosed comment: reported by the parser, nothing to read.
				break
			}
			if in_header && normalize_pragma_comment(src[i + 2..end]).starts_with(pragma_marker) {
				warnings << pragma_warning(src, filename, i, '@vcss directives use // comments; this block comment is emitted as CSS')
			}
			i = end + 2
			if warnings.len >= max_errors {
				break
			}
			continue
		}
		in_header = false
		i++
	}
	return p, warnings
}

// apply_pragma_line parses one `//` comment body. Non-directive comments are
// ignored; a directive after the header is reported instead of applied.
fn apply_pragma_line(body string, offset int, in_header bool, src string, filename string, mut p Pragma, mut seen map[string]bool, mut warnings []CompileWarning) {
	trimmed := body.trim_space()
	if !trimmed.starts_with(pragma_marker) {
		return
	}
	if !in_header {
		warnings << pragma_warning(src, filename, offset, '@vcss directive must be at the top of the file; directive ignored')
		return
	}
	d := parse_pragma_directive(trimmed, offset) or {
		warnings << pragma_warning(src, filename, offset, pragma_malformed_message)
		return
	}
	key := if d.name.starts_with('no-') { d.name[3..] } else { d.name }
	if seen[key] {
		warnings << pragma_warning(src, filename, offset, 'duplicate @vcss directive "${key}"; the last one wins')
	}
	seen[key] = true
	if !p.set_from_directive(d, src, filename, mut warnings) {
		warnings << pragma_warning(src, filename, offset, 'unknown @vcss directive "${d.name}"; directive ignored')
	}
}

// pragma_comment_end returns the offset of the closing `*/` for a comment whose
// body starts at start, or -1. It scans in place; slicing src[start..] would
// copy the rest of the file for every comment and make pragma parsing quadratic.
fn pragma_comment_end(src string, start int) int {
	mut j := start
	for j + 1 < src.len {
		if src[j] == `*` && src[j + 1] == `/` {
			return j
		}
		j++
	}
	return -1
}

// parse_pragma_directive parses the body of a directive comment. It returns
// none when the body is not a syntactically valid directive.
fn normalize_pragma_comment(body string) string {
	mut parts := []string{}
	for line in body.split_into_lines() {
		mut text := line.trim_space()
		if text.starts_with('*') {
			text = text[1..].trim_space()
		}
		if text != '' {
			parts << text
		}
	}
	return parts.join(' ')
}

fn parse_pragma_directive(body string, offset int) ?PragmaDirective {
	text := normalize_pragma_comment(body)
	if !text.starts_with(pragma_marker) {
		return none
	}
	mut i := pragma_marker.len
	// The marker must be followed by whitespace: `@vcssflatten` and the old
	// `@vcss: flatten` form are malformed.
	if i >= text.len || (text[i] != ` ` && text[i] != `\t`) {
		return none
	}
	rest := text[i..].trim_space()
	mut j := 0
	for j < rest.len && is_pragma_name_byte(rest[j]) {
		j++
	}
	name := rest[..j]
	if name == '' || !is_pragma_name_start(name[0]) {
		return none
	}
	after := rest[j..].trim_space()
	if after == '' {
		return PragmaDirective{
			name:   name
			offset: offset
		}
	}
	if after[0] != `=` {
		return none
	}
	value := pragma_unquote(after[1..].trim_space())
	if value == '' {
		return none
	}
	return PragmaDirective{
		name:      name
		value:     value
		has_value: true
		offset:    offset
	}
}

// set_from_directive applies one directive to p and reports whether the name is
// known. Values are validated by field type, so a new bool directive needs a
// field in Pragma and a line in Pragma.apply. A directive of another type also
// needs a matching `$if f.typ is ?T` branch here.
fn (mut p Pragma) set_from_directive(d PragmaDirective, src string, filename string, mut warnings []CompileWarning) bool {
	negated := d.name.starts_with('no-')
	name := if negated { d.name[3..] } else { d.name }
	mut found := false
	$for f in Pragma.fields {
		if f.name == name {
			$if f.typ is ?bool {
				if negated {
					if d.has_value {
						warnings << pragma_warning(src, filename, d.offset, 'directive "${d.name}" does not take a value; directive ignored')
					} else {
						p.$(f.name) = ?bool(false)
					}
				} else if value := pragma_bool_value(d.value) {
					p.$(f.name) = ?bool(value)
				} else {
					warnings << pragma_warning(src, filename, d.offset, 'invalid value for directive "${d.name}": expected true or false; directive ignored')
				}
				found = true
			}
		}
	}
	return found
}

// pragma_bool_value parses a boolean directive value. A directive without a
// value (`@vcss flatten`) enables the option.
fn pragma_bool_value(value string) ?bool {
	match value {
		'', 'true' { return true }
		'false' { return false }
		else { return none }
	}
}

fn pragma_unquote(value string) string {
	if value.len >= 2 {
		first := value[0]
		last := value[value.len - 1]
		if (first == `"` && last == `"`) || (first == `'` && last == `'`) {
			return value[1..value.len - 1]
		}
	}
	return value
}

fn is_pragma_name_start(b u8) bool {
	return b >= `a` && b <= `z`
}

fn is_pragma_name_byte(b u8) bool {
	return is_pragma_name_start(b) || (b >= `0` && b <= `9`) || b == `-`
}

// skip_pragma_string returns the offset just past the string starting at start.
fn skip_pragma_string(src string, start int) int {
	return scan_quoted(src, start + 1, src[start], false).end
}

// skip_pragma_raw returns the offset just past the raw literal starting at start.
fn skip_pragma_raw(src string, start int) int {
	return scan_raw(src, start + 1).end
}

fn pragma_warning(src string, filename string, offset int, message string) CompileWarning {
	return CompileWarning{
		path:     filename
		span:     pragma_span(src, offset)
		category: .structure
		message:  message
	}
}

// pragma_span converts a byte offset into a 1-based line/column span without
// copying a prefix of the source for every warning.
fn pragma_span(src string, offset int) Span {
	end := if offset < src.len { offset } else { src.len }
	mut line := 1
	mut col := 1
	mut i := 0
	for i < end {
		b := src[i]
		if b == `\n` {
			line++
			col = 1
			i++
			continue
		}
		if b == `\r` {
			i++
			continue
		}
		col++
		i += rune_len_at(src, i)
	}
	return Span{
		offset: offset
		line:   line
		col:    col
	}
}

// file_pragma exposes the parsed header directives without warnings. Tooling
// uses it when it only needs a directive value and has no diagnostic sink.
pub fn file_pragma(src string, filename string) Pragma {
	p, _ := parse_pragma(src, filename)
	return p
}
