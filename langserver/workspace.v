module langserver

import json2
import os
import vcss

fn overlay_from_docs(docs map[string]string) map[string]string {
	mut out := map[string]string{}
	for uri, text in docs {
		out[uri_path(uri)] = text
	}
	return out
}

fn lsp_prepare_rename(path string, text string, line int, character int, roots []string, docs map[string]string) ?map[string]json2.Any {
	lines := source_lines(text)
	rune_col := utf16_to_rune_col_at(lines, line, character) + 1
	res := vcss.prepare_rename(path, text, line + 1, rune_col, vcss.RenameOptions{
		roots:   roots
		overlay: overlay_from_docs(docs)
	}) or { return none }
	return map[string]json2.Any{
		'range':       diagnostic_range(lines, res.span)
		'placeholder': res.placeholder
	}
}

fn lsp_rename(path string, text string, line int, character int, new_name string, roots []string, docs map[string]string) !map[string]json2.Any {
	lines := source_lines(text)
	rune_col := utf16_to_rune_col_at(lines, line, character) + 1
	res := vcss.rename_symbol(path, text, line + 1, rune_col, new_name, vcss.RenameOptions{
		roots:   roots
		overlay: overlay_from_docs(docs)
	})!
	return map[string]json2.Any{
		'changes': rename_changes(res.edits, docs)
	}
}

fn rename_changes(edits []vcss.RenameEdit, docs map[string]string) map[string]json2.Any {
	mut grouped := map[string][]vcss.RenameEdit{}
	for edit in edits {
		path := os.norm_path(os.abs_path(edit.path))
		mut list := grouped[path] or { []vcss.RenameEdit{} }
		list << edit
		grouped[path] = list
	}
	mut changes := map[string]json2.Any{}
	for path, list in grouped {
		uri := path_to_uri(path)
		text := docs[uri] or { os.read_file(path) or { '' } }
		lines := source_lines(text)
		mut text_edits := []json2.Any{cap: list.len}
		for edit in list {
			text_edits << json2.Any(map[string]json2.Any{
				'range':   diagnostic_range(lines, edit.span)
				'newText': edit.text
			})
		}
		changes[uri] = json2.Any(text_edits)
	}
	return changes
}

fn document_symbols_payload(index vcss.SourceIndex, text string) []json2.Any {
	mut runes := [][]rune{}
	for line in text.split_into_lines() {
		runes << line.runes()
	}
	mut out := []json2.Any{}
	for decl in index.declarations {
		if decl.kind != .variable && decl.kind != .mixin {
			continue
		}
		kind := if decl.kind == .variable { 13 } else { 12 }
		out << json2.Any(map[string]json2.Any{
			'name':           decl.name
			'kind':           kind
			'detail':         decl.signature
			'range':          diagnostic_range(runes, decl.span)
			'selectionRange': diagnostic_range(runes, decl.name_span)
		})
	}
	return out
}

fn whole_document(text string) map[string]json2.Any {
	lines := text.split_into_lines()
	// split_into_lines drops the final line break, but an LSP range must cover
	// it: otherwise a full-document replacement leaves the old trailing newline
	// in place and every save appends another one.
	mut last := if lines.len > 0 { lines.len - 1 } else { 0 }
	mut last_len := 0
	if text.ends_with('\n') || text.ends_with('\r') {
		last = lines.len
	} else if lines.len > 0 {
		line := lines[last].runes()
		last_len = rune_to_utf16_col(line, line.len)
	}
	return map[string]json2.Any{
		'start': map[string]json2.Any{
			'line':      0
			'character': 0
		}
		'end':   map[string]json2.Any{
			'line':      last
			'character': last_len
		}
	}
}
