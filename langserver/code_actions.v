module langserver

import json2
import os
import strings
import vcss

struct RuneRange {
	start_line int
	start_col  int
	end_line   int
	end_col    int
}

struct CodeEdit {
	path       string
	start_line int
	start_col  int
	end_line   int
	end_col    int
	text       string
}

fn pos_lt(l1 int, c1 int, l2 int, c2 int) bool {
	return l1 < l2 || (l1 == l2 && c1 < c2)
}

fn range_intersects(a RuneRange, b RuneRange) bool {
	return !pos_lt(a.end_line, a.end_col, b.start_line, b.start_col)
		&& !pos_lt(b.end_line, b.end_col, a.start_line, a.start_col)
}

fn lsp_rune_range(range_ json2.Any, lines [][]rune) RuneRange {
	r := any_map(range_)
	start := any_map(any_mget(r, 'start'))
	end := any_map(any_mget(r, 'end'))
	sl := any_int(any_mget(start, 'line'))
	sc := any_int(any_mget(start, 'character'))
	el := any_int(any_mget(end, 'line'))
	ec := any_int(any_mget(end, 'character'))
	return RuneRange{
		start_line: sl
		start_col:  utf16_to_rune_col_at(lines, sl, sc)
		end_line:   el
		end_col:    utf16_to_rune_col_at(lines, el, ec)
	}
}

fn lsp_range_map(sl int, sc int, el int, ec int) map[string]json2.Any {
	return {
		'start': map[string]json2.Any{
			'line':      sl
			'character': sc
		}
		'end':   map[string]json2.Any{
			'line':      el
			'character': ec
		}
	}
}

fn changes_from_code_edits(edits []CodeEdit) map[string]json2.Any {
	mut grouped := map[string][]CodeEdit{}
	for e in edits {
		mut list := grouped[e.path] or { []CodeEdit{} }
		list << e
		grouped[e.path] = list
	}
	mut changes := map[string]json2.Any{}
	for path, list in grouped {
		mut sorted := list.clone()
		sorted.sort_with_compare(fn (a &CodeEdit, b &CodeEdit) int {
			if a.start_line != b.start_line {
				return b.start_line - a.start_line
			}
			return b.start_col - a.start_col
		})
		mut arr := []json2.Any{cap: sorted.len}
		for e in sorted {
			arr << json2.Any(map[string]json2.Any{
				'range':   lsp_range_map(e.start_line, e.start_col, e.end_line, e.end_col)
				'newText': e.text
			})
		}
		changes[path_to_uri(path)] = json2.Any(arr)
	}
	return changes
}

fn code_action_json(title string, kind string, preferred bool, edits []CodeEdit) json2.Any {
	return json2.Any(map[string]json2.Any{
		'title':       title
		'kind':        kind
		'isPreferred': preferred
		'edit':        map[string]json2.Any{
			'changes': changes_from_code_edits(edits)
		}
	})
}

// quoted_token_end_col returns the 1-based column just after the closing quote
// of a string token that starts at `start_col` (also 1-based). Escaped quotes
// and escaped backslashes are skipped, so the returned column is a real source
// position even when the decoded path is shorter than its source text.
fn quoted_token_end_col(line string, start_col int) int {
	start := byte_index_for_rune_col(line, start_col - 1)
	if start < 0 || start >= line.len {
		return start_col
	}
	quote := line[start]
	mut i := start + 1
	for i < line.len {
		c := line[i]
		if c == `\\` {
			i += 2
			continue
		}
		if c == quote {
			return line[..i + 1].runes().len + 1
		}
		i++
	}
	return line.len + 1
}

fn byte_index_for_rune_col(line string, col int) int {
	mut n := 0
	mut byte := 0
	for r in line.runes() {
		if n >= col {
			return byte
		}
		byte += if r < 0x80 {
			1
		} else if r < 0x800 {
			2
		} else if r < 0x10000 {
			3
		} else {
			4
		}
		n++
	}
	return line.len
}

fn unique_extract_name(index vcss.SourceIndex, d vcss.SourceCssDeclaration) string {
	mut n := 1
	for {
		candidate := if n == 1 { 'extracted' } else { 'extracted-${n}' }
		mut conflict := false
		for decl in index.declarations {
			if decl.name == candidate && vcss.same_scope(decl.scope, d.scope) {
				conflict = true
				break
			}
		}
		if !conflict {
			if _ := vcss.find_variable_at(index.declarations, candidate, d.span) {
				conflict = true
			}
		}
		if !conflict {
			return candidate
		}
		n++
	}
	return 'extracted'
}

fn suggest_namespace(path string, index vcss.SourceIndex, current vcss.SourceUse) string {
	raw := vcss.default_module_namespace(path)
	mut out := strings.Builder{}
	for i, r in raw.runes() {
		if i == 0 {
			out.write_rune(if vcss.is_css_ident_start(r) { r } else { `_` })
		} else {
			out.write_rune(if vcss.is_css_ident_char(r) { r } else { `_` })
		}
	}
	mut base := out.str()
	if base == '' || base == '-' || base == '--' {
		base = 'module'
	}
	mut candidate := base
	mut n := 2
	for {
		mut taken := false
		for use in index.uses {
			if use.span.line == current.span.line && use.span.col == current.span.col {
				continue
			}
			if use.namespace == candidate {
				taken = true
				break
			}
		}
		if !taken {
			return candidate
		}
		candidate = '${base}_${n}'
		n++
	}
	return base
}

fn source_text_for_path(path string, docs map[string]string) string {
	if text := docs[path_to_uri(path)] {
		return text
	}
	if st := os.stat(path) {
		if st.size > vcss.max_source_bytes {
			return ''
		}
	}
	return os.read_file(path) or { '' }
}

fn location_json(path string, span vcss.Span, docs map[string]string) json2.Any {
	lines := source_lines(source_text_for_path(path, docs))
	return json2.Any(map[string]json2.Any{
		'uri':   path_to_uri(path)
		'range': diagnostic_range(lines, span)
	})
}

fn workspace_symbol_kind(kind vcss.DeclarationKind) int {
	return match kind {
		.mixin { 12 }
		else { 13 }
	}
}

fn directive_insert_line(index vcss.SourceIndex, text string) int {
	mut line := 0
	for use in index.uses {
		end := if use.end_span.line > 0 { use.end_span.line } else { use.span.line }
		if end > line {
			line = end
		}
	}
	for fwd in index.forwards {
		end := if fwd.end_span.line > 0 { fwd.end_span.line } else { fwd.span.line }
		if end > line {
			line = end
		}
	}
	if line > 0 {
		return line
	}
	lines := text.split_into_lines()
	mut i := 0
	for i < lines.len {
		trimmed := lines[i].trim_space()
		if trimmed == '' || trimmed.starts_with('//') {
			i++
			continue
		}
		if trimmed.starts_with('/*') {
			for i < lines.len {
				if lines[i].contains('*/') {
					i++
					break
				}
				i++
			}
			continue
		}
		if trimmed.starts_with('@charset') || trimmed.starts_with('@namespace')
			|| trimmed.starts_with('@import') {
			i++
			continue
		}
		break
	}
	return i
}

fn strip_important(text string) string {
	res := vcss.parse_css(text)
	if res.errors.len > 0 {
		return text
	}
	tree := res.tree
	mut significant := []i32{}
	for i in 0 .. int(tree.root_count) {
		idx := int(tree.root_start) + i
		if idx < 0 || idx >= tree.children.len {
			break
		}
		id := tree.children[idx]
		n := tree.node(id)
		if n.token_kind == .whitespace || n.token_kind == .comment {
			continue
		}
		significant << id
	}
	if significant.len < 2 {
		return text
	}
	last := tree.node(significant[significant.len - 1])
	prev := tree.node(significant[significant.len - 2])
	if last.token_kind != .ident || last.text.to_lower() != 'important' {
		return text
	}
	if prev.token_kind != .delim || prev.text != '!' {
		return text
	}
	return text[..prev.pos.start].trim_right(' \t\n\r')
}

fn has_flatten_directive(text string, path string) bool {
	return vcss.file_pragma(text, path).flatten or { false }
}

fn namespace_from_message(message string) string {
	marker := 'unknown module namespace "'
	idx := message.index(marker) or { return '' }
	rest := message[idx + marker.len..]
	end := rest.index('"') or { return '' }
	return rest[..end]
}

fn add_use_actions(path string, text string, index vcss.SourceIndex, roots []string, docs map[string]string, ns string) []json2.Any {
	mut actions := []json2.Any{}
	line := directive_insert_line(index, text)
	mut count := 0
	for cand in find_module_candidates(roots, path, ns, docs) {
		if count >= 5 {
			break
		}
		rel := relative_path_from(os.dir(path), cand)
		if rel == '' {
			continue
		}
		insert := if vcss.default_module_namespace(cand) == ns {
			'@use "${rel}";\n'
		} else {
			'@use "${rel}" as ${ns};\n'
		}
		actions << code_action_json('Add @use "${rel}"', 'quickfix', true, [
			CodeEdit{
				path:       path
				start_line: line
				start_col:  0
				end_line:   line
				end_col:    0
				text:       insert
			},
		])
		count++
	}
	return actions
}

fn find_module_candidates(roots []string, path string, ns string, docs map[string]string) []string {
	mut dirs := [os.dir(path)]
	for root in roots {
		dirs << root
	}
	mut files := []string{}
	mut seen := map[string]bool{}
	for dir in dirs {
		collect_vcss_files(dir, 0, mut files, mut seen)
	}
	for uri in docs.keys() {
		p := uri_path(uri)
		if p.ends_with('.vcss') && p !in seen {
			seen[p] = true
			files << p
		}
	}
	mut out := []string{}
	for f in files {
		if f == path {
			continue
		}
		if vcss.default_module_namespace(f) == ns {
			out << f
		}
	}
	return out
}

fn collect_vcss_files(dir string, depth int, mut out []string, mut seen map[string]bool) {
	if depth > 16 || out.len >= 2000 {
		return
	}
	for name in os.ls(dir) or { []string{} } {
		if name.starts_with('.') {
			continue
		}
		full := os.join_path(dir, name)
		if os.is_dir(full) {
			collect_vcss_files(full, depth + 1, mut out, mut seen)
			continue
		}
		if !name.ends_with('.vcss') || full in seen {
			continue
		}
		seen[full] = true
		out << full
	}
}

fn relative_path_from(from_dir string, to string) string {
	from := os.norm_path(from_dir).replace('\\', '/')
	target := os.norm_path(to).replace('\\', '/')
	from_parts := from.split('/')
	to_parts := target.split('/')
	mut i := 0
	for i < from_parts.len && i < to_parts.len && from_parts[i] == to_parts[i] {
		i++
	}
	mut parts := []string{}
	for _ in i .. from_parts.len {
		parts << '..'
	}
	for j in i .. to_parts.len {
		parts << to_parts[j]
	}
	return parts.join('/')
}

fn code_actions_payload(path string, text string, range_ json2.Any, index vcss.SourceIndex, context json2.Any, roots []string, docs map[string]string) []json2.Any {
	lines := source_lines(text)
	text_lines := text.split_into_lines()
	rr := lsp_rune_range(range_, lines)
	mut actions := []json2.Any{}
	// Add an explicit `as <ns>` to a bare @use. This also makes the namespace
	// renamable, because a default namespace has no alias token.
	for use in index.uses {
		if use.namespace_span.line > 0 || use.span.line <= 0 || use.path_span.line <= 0 {
			continue
		}
		path_line_text := text_lines[use.path_span.line - 1]
		path_end_col := quoted_token_end_col(path_line_text, use.path_span.col)
		directive := RuneRange{
			start_line: use.span.line - 1
			start_col:  use.span.col - 1
			end_line:   use.path_span.line - 1
			end_col:    path_end_col
		}
		if !range_intersects(rr, directive) {
			continue
		}
		ns := suggest_namespace(use.path, index, use)
		line := use.path_span.line - 1
		col := rune_to_utf16_col(lines[line], path_end_col - 1)
		actions << code_action_json('Add explicit namespace "as ${ns}"', 'quickfix', true, [
			CodeEdit{
				path:       path
				start_line: line
				start_col:  col
				end_line:   line
				end_col:    col
				text:       ' as ${ns}'
			},
		])
	}
	// Extract a declaration value into a variable. The declaration is inserted
	// immediately before the target declaration, so the value sees exactly the
	// same scope it saw before.
	for d in index.css_decls {
		if d.value_text.trim_space() == '' || d.value_span.line <= 0 || d.value_end.line <= 0 {
			continue
		}
		start_line := d.value_span.line - 1
		end_line := d.value_end.line - 1
		if start_line < 0 || start_line >= lines.len || end_line < 0 || end_line >= lines.len {
			continue
		}
		value_range := RuneRange{
			start_line: start_line
			start_col:  rune_to_utf16_col(lines[start_line], d.value_span.col - 1)
			end_line:   end_line
			end_col:    rune_to_utf16_col(lines[end_line], d.value_end.col - 1)
		}
		if !range_intersects(rr, value_range) {
			continue
		}
		name := unique_extract_name(index, d)
		decl_line := text_lines[d.span.line - 1]
		prefix := decl_line[..byte_index_for_rune_col(decl_line, d.span.col - 1)]
		mut edits := []CodeEdit{}
		edits << CodeEdit{
			path:       path
			start_line: value_range.start_line
			start_col:  value_range.start_col
			end_line:   value_range.end_line
			end_col:    value_range.end_col
			text:       '$' + name
		}
		if prefix.trim_space() == '' {
			edits << CodeEdit{
				path:       path
				start_line: d.span.line - 1
				start_col:  0
				end_line:   d.span.line - 1
				end_col:    0
				text:       '${d.indent}\$${name}: ${d.value_text};\n'
			}
		} else if !d.value_text.contains('\n') {
			line := d.span.line - 1
			col := rune_to_utf16_col(lines[line], d.span.col - 1)
			edits << CodeEdit{
				path:       path
				start_line: line
				start_col:  col
				end_line:   line
				end_col:    col
				text:       '\$${name}: ${d.value_text}; '
			}
		} else {
			continue
		}
		actions << code_action_json('Extract value to \$${name}', 'refactor.extract', false,
			edits)
	}
	// Remove !important from a declaration under the cursor. This is a
	// standalone refactor: it does not depend on a diagnostic.
	for d in index.css_decls {
		if d.value_text.trim_space() == '' || d.value_span.line <= 0 || d.value_end.line <= 0 {
			continue
		}
		start_line := d.value_span.line - 1
		end_line := d.value_end.line - 1
		if start_line < 0 || start_line >= lines.len || end_line < 0 || end_line >= lines.len {
			continue
		}
		value_range := RuneRange{
			start_line: start_line
			start_col:  rune_to_utf16_col(lines[start_line], d.value_span.col - 1)
			end_line:   end_line
			end_col:    rune_to_utf16_col(lines[end_line], d.value_end.col - 1)
		}
		if !range_intersects(rr, value_range) {
			continue
		}
		new_value := strip_important(d.value_text)
		if new_value == d.value_text || new_value.trim_space() == '' {
			continue
		}
		actions << code_action_json('Remove !important', 'quickfix', true, [
			CodeEdit{
				path:       path
				start_line: value_range.start_line
				start_col:  value_range.start_col
				end_line:   value_range.end_line
				end_col:    value_range.end_col
				text:       new_value
			},
		])
	}
	// Quick fixes for compiler diagnostics.
	diagnostics := any_get(context, 'diagnostics')
	mut handled_namespaces := map[string]bool{}
	if diagnostics is []json2.Any {
		for diagnostic in diagnostics {
			item := any_map(diagnostic)
			message := any_str(any_mget(item, 'message'))
			if message.contains('unknown module namespace "') {
				ns := namespace_from_message(message)
				if ns != '' && ns !in handled_namespaces {
					handled_namespaces[ns] = true
					actions << add_use_actions(path, text, index, roots, docs, ns)
				}
				continue
			}
			if any_str(any_mget(item, 'code')) == 'unsupported'
				&& message.contains('`&` concatenation') {
				if !has_flatten_directive(text, path) {
					actions << code_action_json('Enable flatten for this file', 'quickfix',
						true, [
							CodeEdit{
								path:       path
								start_line: 0
								start_col:  0
								end_line:   0
								end_col:    0
								text:       '/* @vcss: flatten */\n'
							},
						])
				}
				continue
			}
		}
	}
	return actions
}
