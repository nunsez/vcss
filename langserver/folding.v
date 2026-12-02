module langserver

import json2

// Fold is one folding range before it is encoded for the client.
struct Fold {
	start int
	end   int
	kind  string
}

// folding_ranges_payload implements textDocument/foldingRange for `{ ... }`
// blocks and multi-line comments. It runs on the already parsed document, so no
// extra parsing happens per request.
fn folding_ranges_payload(doc Document) []json2.Any {
	mut folds := []Fold{}
	append_brace_folds(doc, mut folds)
	append_comment_folds(doc, mut folds)
	// Outermost first, then by length, so nested blocks stay after their parent.
	folds.sort_with_compare(fn (a &Fold, b &Fold) int {
		if a.start != b.start {
			return if a.start < b.start { -1 } else { 1 }
		}
		if a.end != b.end {
			return if a.end > b.end { -1 } else { 1 }
		}
		return 0
	})
	mut out := []json2.Any{cap: folds.len}
	for fold in folds {
		mut item := map[string]json2.Any{
			'startLine': fold.start
			'endLine':   fold.end
		}
		if fold.kind != '' {
			item['kind'] = fold.kind
		}
		out << json2.Any(item)
	}
	return out
}

// append_brace_folds folds every `{ ... }` block that spans more than one line.
// Braces inside strings, raw literals and comments are skipped through the
// document code mask.
fn append_brace_folds(doc Document, mut folds []Fold) {
	mut stack := []int{}
	mut offset := 0
	for line_idx, line in doc.lines {
		mut byte_pos := offset
		for r in line.runes() {
			if byte_pos < doc.code_mask.len && doc.code_mask[byte_pos] {
				if r == `{` {
					stack << line_idx
				} else if r == `}` && stack.len > 0 {
					start := stack.pop()
					if line_idx > start {
						folds << Fold{
							start: start
							end:   line_idx
							kind:  'region'
						}
					}
				}
			}
			byte_pos += rune_utf8_len(r)
		}
		// `split_into_lines` keeps a trailing `\r` on CRLF input, so the line
		// length already covers everything but the `\n`.
		offset += line.len + 1
	}
}

// append_comment_folds folds runs of `//` lines and multi-line `/* ... */`
// blocks.
fn append_comment_folds(doc Document, mut folds []Fold) {
	mut run_start := -1
	for i, line in doc.lines {
		if line.trim_left(' \t').starts_with('//') {
			if run_start < 0 {
				run_start = i
			}
			continue
		}
		if run_start >= 0 && i - 1 > run_start {
			folds << Fold{
				start: run_start
				end:   i - 1
				kind:  'comment'
			}
		}
		run_start = -1
	}
	if run_start >= 0 && doc.lines.len - 1 > run_start {
		folds << Fold{
			start: run_start
			end:   doc.lines.len - 1
			kind:  'comment'
		}
	}
	append_block_comment_folds(doc.parsed.norm, mut folds)
}

fn append_block_comment_folds(src string, mut folds []Fold) {
	mut line := 0
	mut i := 0
	for i < src.len {
		c := src[i]
		if c == `\n` {
			line++
			i++
			continue
		}
		if c == `"` || c == `'` || c == rune(96) {
			quote := c
			i++
			for i < src.len {
				if src[i] == `\n` {
					line++
				} else if src[i] == `\\` {
					// An escaped newline continues the literal on the next line.
					if i + 1 < src.len && src[i + 1] == `\n` {
						line++
					}
					i += 2
					continue
				} else if src[i] == quote {
					i++
					break
				}
				i++
			}
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `/` {
			for i < src.len && src[i] != `\n` {
				i++
			}
			continue
		}
		if c == `/` && i + 1 < src.len && src[i + 1] == `*` {
			start := line
			i += 2
			for i < src.len {
				if src[i] == `\n` {
					line++
				} else if src[i] == `*` && i + 1 < src.len && src[i + 1] == `/` {
					i += 2
					break
				}
				i++
			}
			if line > start {
				folds << Fold{
					start: start
					end:   line
					kind:  'comment'
				}
			}
			continue
		}
		i++
	}
}
