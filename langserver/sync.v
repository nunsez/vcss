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
	start := lsp_offset(text, any_map(any_mget(r, 'start')))
	end := lsp_offset(text, any_map(any_mget(r, 'end')))
	if start < 0 || end < start {
		return new_text
	}
	return text[..start] + new_text + text[end..]
}

// lsp_offset converts an LSP position (0-based line, UTF-16 character) into a
// byte offset in text. Line endings are scanned in the original text so CRLF
// and lone CR lines keep their byte length.
fn lsp_offset(text string, pos map[string]json2.Any) int {
	line := any_int(any_mget(pos, 'line'))
	character := any_int(any_mget(pos, 'character'))
	if line < 0 || character < 0 {
		return -1
	}
	mut line_start := 0
	mut current := 0
	mut i := 0
	for i < text.len && current < line {
		if text[i] == `\r` {
			i += if i + 1 < text.len && text[i + 1] == `\n` { 2 } else { 1 }
			current++
			line_start = i
			continue
		}
		if text[i] == `\n` {
			i++
			current++
			line_start = i
			continue
		}
		i++
	}
	if current < line {
		// The position is past the final line; clamp to the end of the text.
		return text.len
	}
	mut line_end := line_start
	for line_end < text.len && text[line_end] != `\n` && text[line_end] != `\r` {
		line_end++
	}
	line_text := text[line_start..line_end]
	rune_col := utf16_to_rune_col(line_text.runes(), character)
	return line_start + byte_index_for_rune_col(line_text, rune_col)
}
