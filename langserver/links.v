module langserver

import json2

// document_links_payload implements textDocument/documentLink: every `@use` and
// `@forward` path becomes a clickable link to the module file. Builtin
// `vcss:*` modules have no file, so they are skipped.
fn document_links_payload(doc Document, uri string) []json2.Any {
	mut out := []json2.Any{}
	for use in doc.parsed.index.uses {
		if link := module_link(doc, uri, use.path, use.path_span.line, use.path_span.col - 1) {
			out << link
		}
	}
	for forward in doc.parsed.index.forwards {
		// `SourceForward` does not carry the path span, so the path is the first
		// quoted literal after the directive keyword.
		if forward.span.line < 1 || forward.span.line > doc.lines.len {
			continue
		}
		runes := doc.rune_line(forward.span.line - 1)
		if quote := quoted_start_after(runes, forward.span.col - 1) {
			if link := module_link(doc, uri, forward.path, forward.span.line, quote) {
				out << link
			}
		}
	}
	return out
}

// module_link builds a link for the quoted path whose opening quote sits at
// line/quote_col (both 1-based for the line, 0-based for the column).
fn module_link(doc Document, uri string, path string, line int, quote_col int) ?json2.Any {
	if path.starts_with('vcss:') {
		return none
	}
	resolved := resolve_relative_path(uri_path(uri), path)
	if resolved == '' {
		return none
	}
	if line < 1 || line > doc.lines.len {
		return none
	}
	runes := doc.rune_line(line - 1)
	if quote_col < 0 || quote_col >= runes.len {
		return none
	}
	end := quoted_end(runes, quote_col)
	if end <= quote_col + 1 {
		return none
	}
	// The link covers the path itself, without the quotes.
	start_col := rune_to_utf16_col(runes, quote_col + 1)
	end_col := rune_to_utf16_col(runes, end)
	return json2.Any(map[string]json2.Any{
		'range':   lsp_range_map(line - 1, start_col, line - 1, end_col)
		'target':  path_to_uri(resolved)
		'tooltip': 'Open ${path}'
	})
}
