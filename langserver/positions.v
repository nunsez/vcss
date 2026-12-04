module langserver

import json2
import os
import vcss

// lsp_range_width builds a range from UTF-16 columns.
fn lsp_range_width(line int, col int, width int) map[string]json2.Any {
	return map[string]json2.Any{
		'start': map[string]json2.Any{
			'line':      line
			'character': col
		}
		'end':   map[string]json2.Any{
			'line':      line
			'character': col + width
		}
	}
}

fn utf16_width(r rune) int {
	return if r > 0xFFFF { 2 } else { 1 }
}

fn rune_utf8_len(r rune) int {
	c := int(r)
	if c < 0x80 {
		return 1
	}
	if c < 0x800 {
		return 2
	}
	if c < 0x10000 {
		return 3
	}
	return 4
}

// rune_col_for_byte_index converts a byte offset inside a line to a rune index.
fn rune_col_for_byte_index(line string, byte int) int {
	mut n := 0
	mut b := 0
	for r in line.runes() {
		if b >= byte {
			break
		}
		b += rune_utf8_len(r)
		n++
	}
	return n
}

// utf16_to_rune_col converts an LSP UTF-16 column to a rune index.
fn utf16_to_rune_col(line []rune, utf16_col int) int {
	if utf16_col <= 0 {
		return 0
	}
	mut units := 0
	for i, r in line {
		width := utf16_width(r)
		if units + width > utf16_col {
			return i
		}
		units += width
		if units == utf16_col {
			return i + 1
		}
	}
	return line.len
}

// rune_to_utf16_col converts a rune index to an LSP UTF-16 column.
fn rune_to_utf16_col(line []rune, rune_col int) int {
	mut units := 0
	for i, r in line {
		if i >= rune_col {
			break
		}
		units += utf16_width(r)
	}
	return units
}

fn utf16_to_rune_col_at(runes [][]rune, line int, utf16_col int) int {
	if line < 0 || line >= runes.len {
		return utf16_col
	}
	return utf16_to_rune_col(runes[line], utf16_col)
}

fn utf16_to_rune_col_at_lines(lines []string, line int, utf16_col int) int {
	if line < 0 || line >= lines.len {
		return utf16_col
	}
	return utf16_to_rune_col(lines[line].runes(), utf16_col)
}

fn diagnostic_range_from_runes(line int, line_runes []rune, span vcss.Span) map[string]json2.Any {
	mut col := if span.col > 0 { span.col - 1 } else { 0 }
	mut width := 1
	if line_runes.len == 0 {
		col = 0
	} else {
		if col >= line_runes.len {
			col = line_runes.len - 1
		}
		width = diagnostic_token_width(line_runes, col)
	}
	start := rune_to_utf16_col(line_runes, col)
	end := rune_to_utf16_col(line_runes, col + width)
	return lsp_range_width(line, start, end - start)
}

fn diagnostic_range(runes [][]rune, span vcss.Span) map[string]json2.Any {
	line := if span.line > 0 { span.line - 1 } else { 0 }
	line_runes := if line >= 0 && line < runes.len { runes[line] } else { []rune{} }
	return diagnostic_range_from_runes(line, line_runes, span)
}

fn diagnostic_range_lines(lines []string, span vcss.Span) map[string]json2.Any {
	line := if span.line > 0 { span.line - 1 } else { 0 }
	line_runes := if line >= 0 && line < lines.len { lines[line].runes() } else { []rune{} }
	return diagnostic_range_from_runes(line, line_runes, span)
}

fn lsp_source_text(path string, fs ?vcss.SourceProvider) string {
	if provider := fs {
		if src := provider.load(path) {
			return src.text
		}
		return ''
	}
	return os.read_file(path) or { '' }
}

// lsp_range_for_source converts a rune-based source position to an LSP range.
fn lsp_range_for_source(path string, line int, col int, width int, fs ?vcss.SourceProvider) map[string]json2.Any {
	line_idx := line - 1
	lines := lsp_source_text(path, fs).split_into_lines()
	if line_idx < 0 || line_idx >= lines.len {
		return lsp_range_width(if line_idx < 0 { 0 } else { line_idx }, if col > 0 {
			col - 1
		} else {
			0
		}, width)
	}
	runes := lines[line_idx].runes()
	start_rune := if col > 0 { col - 1 } else { 0 }
	start := rune_to_utf16_col(runes, start_rune)
	end := rune_to_utf16_col(runes, start_rune + width)
	return lsp_range_width(line_idx, start, end - start)
}

fn diagnostic_token_width(runes []rune, start int) int {
	c := runes[start]
	if c == `$` || c == `@` {
		mut end := start + 1
		for end < runes.len && vcss.is_css_ident_char(runes[end]) {
			end++
		}
		return if end > start + 1 { end - start } else { 1 }
	}
	if c == `"` || c == `'` {
		mut end := start + 1
		for end < runes.len {
			if runes[end] == `\\` {
				end += 2
				continue
			}
			if runes[end] == c {
				end++
				break
			}
			end++
		}
		return end - start
	}
	if c == `/` && start + 1 < runes.len && runes[start + 1] == `*` {
		return runes.len - start
	}
	if vcss.is_css_ident_char(c) {
		mut end := start + 1
		for end < runes.len && vcss.is_css_ident_char(runes[end]) {
			end++
		}
		return end - start
	}
	return 1
}

enum LspTaskKind {
	diagnostics
	completion
	hover
	definition
	signature_help
	document_symbol
	folding_range
	document_link
	completion_resolve
	invalidate
}

// position_is_code reports whether the cursor is in code rather than in a
// comment, quoted string, raw literal or url literal. Interpolation inside a
// quoted string (`#{...}`) is code and remains enabled.
fn position_is_code(doc Document, line int, character int) bool {
	offset := doc_offset(doc, line, character)
	if offset < 0 || offset >= doc.code_mask.len {
		return true
	}
	return doc.code_mask[offset]
}

fn doc_offset(doc Document, line int, character int) int {
	if line < 0 || line >= doc.lines.len {
		return -1
	}
	mut offset := 0
	for i in 0 .. line {
		offset += doc.lines[i].len + 1
	}
	return offset + byte_index_for_rune_col(doc.lines[line], character)
}

fn source_lines(text string) [][]rune {
	mut lines := [][]rune{}
	for line in text.split_into_lines() {
		lines << line.runes()
	}
	return lines
}
