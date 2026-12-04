module vcss

import strings

// source_index_from_cst builds the tooling index by walking the lossless CST.
// Semantic payloads still come from the parsed language nodes, but all scope
// and child traversal follows the CST, so there is one structural pass.
fn source_index_from_cst(cst &Cst, doc &ParsedDocument, filename string) SourceIndex {
	mut out := SourceIndex{}
	out.statements = doc.statements
	out.source_len = doc.norm.len
	mut offsets := []int{len: doc.lines.len}
	mut off := 0
	for i, line in doc.lines {
		offsets[i] = off
		off += line.len + 1
	}
	root_end := Span{
		offset: doc.norm.len
		line:   if doc.lines.len > 0 { doc.lines.len } else { 1 }
		col:    if doc.lines.len > 0 { doc.lines[doc.lines.len - 1].runes().len + 1 } else { 1 }
	}
	root := SourceScope{
		start: Span{
			offset: 0
			line:   1
			col:    1
		}
		end:   root_end
		depth: 0
	}
	line_docs := line_doc_map(doc.lines, doc.line_comments)
	root_id := cst_root_id(cst)
	for child in cst.children_of(cst.node(root_id)) {
		collect_source_cst(cst, child, root, filename, doc.lines, offsets, line_docs,
			false, mut out)
	}
	out.line_offsets = offsets
	return out
}

fn cst_root_id(cst &Cst) i32 {
	if cst.root_count <= 0 || cst.root_start < 0 || int(cst.root_start) >= cst.children.len {
		return -1
	}
	return cst.children[int(cst.root_start)]
}

fn collect_source_cst(cst &Cst, id i32, scope SourceScope, filename string, lines []string, offsets []int, line_docs map[int]string, descriptor_context bool, mut out SourceIndex) {
	n := cst.node(id)
	payload := cst.cst_payload_of(n)
	if payload.node_id < 0 || payload.node_id >= cst.source_nodes.len {
		for child in cst.children_of(n) {
			collect_source_cst(cst, child, scope, filename, lines, offsets, line_docs,
				descriptor_context, mut out)
		}
		return
	}
	node := cst.source_nodes[payload.node_id]
	match node {
		CommentNode {}
		VarDecl {
			if node.is_assignment {
				add_reference(mut out, .variable, node.name, node.name_span, '', Span{}, scope)
			} else {
				doc := line_doc_comment(line_docs, node.span.line)
				out.declarations << make_source_declaration(.variable, node.name, node.span,
					node.name_span, doc, lines, scope)
			}
			collect_expr_refs(*node.expr, scope, mut out)
		}
		MixinDir {
			doc := line_doc_comment(line_docs, node.span.line)
			out.declarations << make_source_declaration(.mixin, node.name, node.span,
				node.name_span, doc, lines, scope)
			mixin_scope := SourceScope{
				start: node.span
				end:   scope_end(node.end_span, scope)
				depth: scope.depth + 1
			}
			for param in node.params {
				out.declarations << make_parameter_declaration(param, mixin_scope, lines)
				if param.has_default {
					collect_expr_refs(param.default, mixin_scope, mut out)
				}
			}
			collect_cst_body(cst, id, mixin_scope, filename, lines, offsets, line_docs,
				descriptor_context, mut out)
		}
		Rule {
			if prelude := cst_child_kind(cst, id, .prelude) {
				collect_fragment_refs_cst(cst, prelude, scope, filename, lines, mut out)
			}
			if node.body_start.line > 0 {
				body_scope := SourceScope{
					start: node.body_start
					end:   scope_end(node.end_span, scope)
					depth: scope.depth + 1
				}
				collect_cst_body(cst, id, body_scope, filename, lines, offsets, line_docs,
					descriptor_context, mut out)
			}
		}
		AtRule {
			if prelude := cst_child_kind(cst, id, .prelude) {
				collect_fragment_refs_cst(cst, prelude, scope, filename, lines, mut out)
				if node.name.trim_space().to_lower() == 'property' {
					collect_css_custom_registration_cst(cst, prelude, filename, lines, offsets,
						mut out)
				}
			}
			if node.has_body && node.body_start.line > 0 {
				body_scope := SourceScope{
					start: node.body_start
					end:   scope_end(node.end_span, scope)
					depth: scope.depth + 1
				}
				child_descriptor := descriptor_context || at_rule_has_descriptors(node.name)
				collect_cst_body(cst, id, body_scope, filename, lines, offsets, line_docs,
					child_descriptor, mut out)
			}
		}
		Declaration {
			prelude := cst_child_kind(cst, id, .prelude) or { -1 }
			value := cst_child_kind(cst, id, .value) or { -1 }
			if prelude >= 0 {
				collect_fragment_refs_cst(cst, prelude, scope, filename, lines, mut out)
			}
			if value >= 0 {
				collect_fragment_refs_cst(cst, value, scope, filename, lines, mut out)
			}
			decl := make_css_declaration_cst(cst, id, node, scope, filename, lines, offsets,
				descriptor_context)
			out.css_decls << decl
			collect_css_custom_refs(decl, filename, lines, offsets, mut out)
		}
		IfDir {
			branches := cst_children_kind(cst, id, .if_branch)
			for i, branch in node.branches {
				if cond := branch.cond {
					collect_condition_refs(cond, scope, mut out)
				}
				if i >= branches.len {
					continue
				}
				if branch.body_start.line > 0 {
					branch_scope := SourceScope{
						start: branch.body_start
						end:   scope_end(branch.end_span, scope)
						depth: scope.depth + 1
					}
					collect_cst_body(cst, branches[i], branch_scope, filename, lines, offsets,
						line_docs, descriptor_context, mut out)
				} else {
					collect_cst_body(cst, branches[i], scope, filename, lines, offsets,
						line_docs, descriptor_context, mut out)
				}
			}
		}
		EachDir {
			collect_expr_refs(*node.source, scope, mut out)
			if node.body_start.line > 0 {
				each_scope := SourceScope{
					start: node.body_start
					end:   scope_end(node.end_span, scope)
					depth: scope.depth + 1
				}
				for i, name in node.names {
					if i < node.dollar_spans.len && i < node.name_spans.len {
						out.declarations << make_loop_declaration(name, node.dollar_spans[i],
							node.name_spans[i], each_scope)
					}
				}
				collect_cst_body(cst, id, each_scope, filename, lines, offsets, line_docs,
					descriptor_context, mut out)
			} else {
				collect_cst_body(cst, id, scope, filename, lines, offsets, line_docs,
					descriptor_context, mut out)
			}
		}
		IncludeDir {
			add_reference(mut out, .mixin, node.name, node.name_span, node.namespace,
				node.namespace_span, scope)
			for i, arg in node.args {
				collect_expr_refs(arg, scope, mut out)
				if node.arg_names.len == node.args.len && i < node.arg_spans.len {
					name := node.arg_names[i]
					if name != '' {
						add_parameter_reference(mut out, name, node.arg_spans[i], node.name,
							node.namespace, node.namespace_span, scope)
					}
				}
			}
			// cst_language_children already drops the argument expressions;
			// everything it returns belongs to the @content body.
			body := cst_language_children(cst, id)
			if node.has_content && node.content_start.line > 0 {
				content_scope := SourceScope{
					start: node.content_start
					end:   scope_end(node.content_end, scope)
					depth: scope.depth + 1
				}
				for child in body {
					collect_source_cst(cst, child, content_scope, filename, lines, offsets,
						line_docs, descriptor_context, mut out)
				}
			} else {
				for child in body {
					collect_source_cst(cst, child, scope, filename, lines, offsets, line_docs,
						descriptor_context, mut out)
				}
			}
		}
		ContentDir {}
		WarnDir {
			collect_seg_refs(node.segments, scope, mut out)
		}
		ErrorDir {
			collect_seg_refs(node.segments, scope, mut out)
		}
		UseDir {
			out.uses << make_source_use(node)
			for entry in node.config {
				collect_expr_refs(entry.value, scope, mut out)
				add_config_key(mut out, entry, node.path, scope)
			}
		}
		ForwardDir {
			out.forwards << make_source_forward(node)
		}
	}
}

fn collect_cst_body(cst &Cst, id i32, scope SourceScope, filename string, lines []string, offsets []int, line_docs map[int]string, descriptor_context bool, mut out SourceIndex) {
	for child in cst_language_children(cst, id) {
		collect_source_cst(cst, child, scope, filename, lines, offsets, line_docs,
			descriptor_context, mut out)
	}
}

fn cst_child_kind(cst &Cst, id i32, kind CstKind) ?i32 {
	for child in cst.children_of(cst.node(id)) {
		if cst.node(child).cst_kind == kind {
			return child
		}
	}
	return none
}

fn cst_children_kind(cst &Cst, id i32, kind CstKind) []i32 {
	mut out := []i32{}
	for child in cst.children_of(cst.node(id)) {
		if cst.node(child).cst_kind == kind {
			out << child
		}
	}
	return out
}

fn cst_language_children(cst &Cst, id i32) []i32 {
	mut out := []i32{}
	for child in cst.children_of(cst.node(id)) {
		match cst.node(child).cst_kind {
			.prelude, .value, .expression, .if_branch, .body {}
			else { out << child }
		}
	}
	return out
}

fn cst_fragment_text(cst &Cst, id i32) string {
	n := cst.node(id)
	mut b := strings.Builder{}
	cst.write_nodes(mut b, n.children_start, n.children_count)
	return b.str()
}

fn cst_fragment_text_strip_first(cst &Cst, id i32) string {
	n := cst.node(id)
	if n.children_count == 1 && n.children_start >= 0 {
		start := int(n.children_start)
		if start < cst.children.len {
			child := cst.node(cst.children[start])
			if child.kind == .preserved_token || child.kind == .lang_ref
				|| child.kind == .lang_interp {
				return child.text
			}
		}
	}
	text := cst_fragment_text(cst, id)
	mut i := 0
	for i < text.len {
		c := text[i]
		if c == ` ` || c == `\t` || c == `\n` || c == `\r` {
			i++
		} else {
			break
		}
	}
	return text[i..]
}

fn cst_first_span(cst &Cst, id i32) ?Span {
	n := cst.node(id)
	mut best := n.span
	mut found := n.span.line > 0
	for child in cst.children_of(n) {
		if s := cst_first_span(cst, child) {
			if !found || s.offset < best.offset {
				best = s
				found = true
			}
		}
	}
	if !found {
		return none
	}
	return best
}

fn cst_last_end_offset(cst &Cst, id i32) int {
	n := cst.node(id)
	mut best := n.pos.end
	for child in cst.children_of(n) {
		end := cst_last_end_offset(cst, child)
		if end > best {
			best = end
		}
	}
	return best
}

fn collect_fragment_refs_cst(cst &Cst, id i32, scope SourceScope, filename string, lines []string, mut out SourceIndex) {
	n := cst.node(id)
	for child in cst.children_of(n) {
		collect_fragment_node_refs(cst, child, scope, filename, lines, mut out)
	}
}

fn collect_css_custom_registration_cst(cst &Cst, prelude i32, filename string, lines []string, offsets []int, mut out SourceIndex) {
	text := cst_fragment_text_strip_first(cst, prelude)
	if text == '' {
		return
	}
	first := cst_first_span(cst, prelude) or { return }
	start := text.index('--') or { return }
	mut end := start + 2
	for end < text.len && is_css_ident_char(rune(text[end])) {
		end++
	}
	if end <= start + 2 {
		return
	}
	name_span := span_at_offset(offsets, lines, first.offset + start)
	out.css_custom_registrations << SourceCssCustomRegistration{
		name:      text[start..end]
		span:      name_span
		name_span: name_span
		path:      filename
	}
}

fn make_css_declaration_cst(cst &Cst, id i32, node Declaration, scope SourceScope, filename string, lines []string, offsets []int, descriptor_context bool) SourceCssDeclaration {
	indent := if node.span.line >= 1 && node.span.line <= lines.len {
		line_indent(lines[node.span.line - 1])
	} else {
		''
	}
	prelude := cst_child_kind(cst, id, .prelude) or { -1 }
	value := cst_child_kind(cst, id, .value) or { -1 }
	property := if prelude >= 0 { cst_fragment_text_strip_first(cst, prelude) } else { '' }
	if value < 0 || cst.node(value).children_count <= 0 {
		return SourceCssDeclaration{
			span:               node.span
			property:           property
			indent:             indent
			scope:              scope
			path:               filename
			descriptor_context: descriptor_context
		}
	}
	first := cst_first_span(cst, value) or { node.span }
	end_offset := cst_last_end_offset(cst, value)
	return SourceCssDeclaration{
		span:               node.span
		property:           property
		value_span:         first
		value_end:          span_at_offset(offsets, lines, end_offset)
		value_text:         cst_fragment_text_strip_first(cst, value)
		indent:             indent
		scope:              scope
		path:               filename
		descriptor_context: descriptor_context
	}
}
