module langserver

import json2

// apply_lsp_changes applies the `contentChanges` of a `textDocument/didChange`
// notification. A change without a range replaces the whole document, which is
// also the fallback for a malformed range so the buffer never silently drifts.
fn apply_lsp_changes(text string, changes []json2.Any) string {
	mut out := text
	for change in changes {
		out = apply_lsp_change(out, any_map(change))
	}
	return out
}

fn apply_lsp_change(text string, change map[string]json2.Any) string {
	new_text := any_str(any_mget(change, 'text'))
	range_ := any_mget(change, 'range')
	if range_ !is map[string]json2.Any {
		return new_text
	}
	r := any_map(range_)
	lines := text.split_into_lines()
	start := lsp_offset(text, lines, any_map(any_mget(r, 'start')))
	end := lsp_offset(text, lines, any_map(any_mget(r, 'end')))
	if start < 0 || end < start {
		return new_text
	}
	return text[..start] + new_text + text[end..]
}

// lsp_offset converts an LSP position (0-based line, UTF-16 character) into a
// byte offset in text.
fn lsp_offset(text string, lines []string, pos map[string]json2.Any) int {
	line := any_int(any_mget(pos, 'line'))
	character := any_int(any_mget(pos, 'character'))
	if line < 0 || character < 0 {
		return -1
	}
	if line >= lines.len {
		// The position is the empty line after the final newline.
		return text.len
	}
	mut offset := 0
	for i := 0; i < line; i++ {
		// `split_into_lines` keeps a trailing `\r` on CRLF input, so the line
		// length already covers everything but the `\n`.
		offset += lines[i].len + 1
	}
	line_runes := [lines[line].runes()]
	rune_col := utf16_to_rune_col_at(line_runes, 0, character)
	return offset + byte_index_for_rune_col(lines[line], rune_col)
}
