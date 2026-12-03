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

fn lsp_prepare_rename(path string, text string, line int, character int, roots []string, docs map[string]string, aliases map[string]string, cache &vcss.WorkspaceCache, sig_cache &vcss.SigCache, path_cache &vcss.PathCache) ?map[string]json2.Any {
	lines := source_lines(text)
	rune_col := utf16_to_rune_col_at(lines, line, character) + 1
	opts := vcss.RenameOptions{
		roots:      roots
		overlay:    overlay_from_docs(docs)
		aliases:    aliases
		cache:      cache
		sig_cache:  sig_cache
		path_cache: path_cache
	}
	res := if _ := vcss.css_custom_property_name_at(path, text, line + 1, rune_col) {
		vcss.prepare_css_custom_property_rename(path, text, line + 1, rune_col, opts) or {
			return none
		}
	} else {
		vcss.prepare_rename(path, text, line + 1, rune_col, opts) or { return none }
	}
	return map[string]json2.Any{
		'range':       diagnostic_range(lines, res.span)
		'placeholder': res.placeholder
	}
}

fn lsp_rename(path string, text string, line int, character int, new_name string, roots []string, docs map[string]string, aliases map[string]string, cache &vcss.WorkspaceCache, sig_cache &vcss.SigCache, path_cache &vcss.PathCache) !map[string]json2.Any {
	lines := source_lines(text)
	rune_col := utf16_to_rune_col_at(lines, line, character) + 1
	opts := vcss.RenameOptions{
		roots:      roots
		overlay:    overlay_from_docs(docs)
		aliases:    aliases
		cache:      cache
		sig_cache:  sig_cache
		path_cache: path_cache
	}
	res := if _ := vcss.css_custom_property_name_at(path, text, line + 1, rune_col) {
		vcss.rename_css_custom_property(path, text, line + 1, rune_col, new_name, opts)!
	} else {
		vcss.rename_symbol(path, text, line + 1, rune_col, new_name, opts)!
	}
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

// SymbolEntry is one outline node before the hierarchy is assembled.
struct SymbolEntry {
	kind      int
	name      string
	detail    string
	range     map[string]json2.Any
	selection map[string]json2.Any
	depth     int
	line      int
	character int
}

// document_symbols_payload implements textDocument/documentSymbol. Variables and
// mixins are nested by their scope depth, and every `@use`/`@forward` appears as
// a module node so the outline shows the file's dependencies.
fn document_symbols_payload(index vcss.SourceIndex, text string) []json2.Any {
	mut runes := [][]rune{}
	for line in text.split_into_lines() {
		runes << line.runes()
	}
	mut entries := []SymbolEntry{}
	for use in index.uses {
		entries << module_symbol(use.path, 'vcss @use', runes, use.span, use.path_span)
	}
	for forward in index.forwards {
		entries << module_symbol(forward.path, 'vcss @forward', runes, forward.span,
			forward.span)
	}
	for decl in index.declarations {
		if decl.kind != .variable && decl.kind != .mixin {
			continue
		}
		range_ := diagnostic_range(runes, decl.span)
		entries << SymbolEntry{
			kind:      if decl.kind == .variable { 13 } else { 12 }
			name:      decl.name
			detail:    decl.signature
			range:     range_
			selection: diagnostic_range(runes, decl.name_span)
			depth:     decl.scope.depth
			line:      range_start(range_, 'line')
			character: range_start(range_, 'character')
		}
	}
	entries.sort_with_compare(fn (a &SymbolEntry, b &SymbolEntry) int {
		if a.line != b.line {
			return if a.line < b.line { -1 } else { 1 }
		}
		if a.character != b.character {
			return if a.character < b.character { -1 } else { 1 }
		}
		return 0
	})
	return symbols_tree(entries)
}

fn module_symbol(path string, detail string, runes [][]rune, span vcss.Span, selection_span vcss.Span) SymbolEntry {
	range_ := diagnostic_range(runes, span)
	return SymbolEntry{
		kind:      2
		name:      path
		detail:    detail
		range:     range_
		selection: diagnostic_range(runes, selection_span)
		depth:     0
		line:      range_start(range_, 'line')
		character: range_start(range_, 'character')
	}
}

fn range_start(range_ map[string]json2.Any, key string) int {
	return any_int(any_mget(any_map(any_mget(range_, 'start')), key))
}

// symbols_tree nests the entries by their scope depth. Entries are already in
// source order, so a stack of open parents is enough.
fn symbols_tree(entries []SymbolEntry) []json2.Any {
	mut items := []map[string]json2.Any{cap: entries.len}
	mut parents := []int{cap: entries.len}
	mut stack := []int{}
	for i, entry in entries {
		for stack.len > 0 && entries[stack.last()].depth >= entry.depth {
			stack.pop()
		}
		parents << if stack.len > 0 { stack.last() } else { -1 }
		items << map[string]json2.Any{
			'name':           entry.name
			'kind':           entry.kind
			'detail':         entry.detail
			'range':          entry.range
			'selectionRange': entry.selection
		}
		stack << i
	}
	// Children have larger indexes than their parents, so a reverse pass collects
	// every subtree before it is attached.
	mut kids := [][]json2.Any{len: entries.len, init: []json2.Any{}}
	for i := entries.len - 1; i >= 0; i-- {
		parent := parents[i]
		if parent >= 0 {
			kids[parent] << json2.Any(items[i])
		}
	}
	for i := entries.len - 1; i >= 0; i-- {
		if kids[i].len > 0 {
			kids[i].reverse_in_place()
			items[i]['children'] = json2.Any(kids[i])
		}
	}
	mut out := []json2.Any{cap: entries.len}
	for i, parent in parents {
		if parent < 0 {
			out << json2.Any(items[i])
		}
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
