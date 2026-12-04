module vcss

// Cst is the lossless concrete syntax tree. It reuses the component-value
// arena so language nodes, CSS component values, comments and trivia live in
// one flat tree with byte spans. `text` on a language node is an exact source
// slice; child ids expose structure and preserve the original trivia.
pub type Cst = CssTree

// parse_cst parses a document into the lossless CST. The parser and AST remain
// the single parsing implementation; this builder attaches the already parsed
// language nodes and merges each CSS fragment into one arena.
pub fn parse_cst(src string, filename string) Cst {
	doc := parse_document(src, filename, .root, true, false)
	return cst_from_document(doc, true)
}

fn cst_from_document(doc ParsedDocument, keep_source_nodes bool) Cst {
	mut b := new_cst_builder(doc.norm, keep_source_nodes)
	mut items := []Node{}
	for chunk in doc.chunks {
		items << chunk
	}
	roots, root_trailing := b.add_nodes(items, 0, doc.norm.len)
	b.set_trailing(0, root_trailing)
	b.set_children(0, roots)
	b.tree.root_start = i32(b.tree.children.len)
	b.tree.children << 0
	b.tree.root_count = 1
	if keep_source_nodes {
		b.tree.source_nodes = b.nodes
	}
	return b.tree
}

struct CstBuilder {
mut:
	tree  CssTree
	src   string
	nodes []Node
	// keep_source_nodes mirrors AST nodes into CssTree.source_nodes for
	// tooling. Formatting passes false to avoid retaining a second copy.
	keep_source_nodes bool
}

fn new_cst_builder(src string, keep_source_nodes bool) CstBuilder {
	mut b := CstBuilder{
		src:               src
		keep_source_nodes: keep_source_nodes
		tree:              CssTree{
			src: src
		}
	}
	// The document root owns the exact source spelling. Its children expose
	// the language structure; CSS serialization therefore still round-trips.
	b.tree.add_node(CvNode{
		kind:     .preserved_token
		text:     src
		cst_kind: .document
		span:     Span{
			line: 1
			col:  1
		}
	})
	return b
}

fn (mut b CstBuilder) add_nodes(items []Node, parent_start int, parent_end int) ([]i32, string) {
	mut out := []i32{}
	mut prev := parent_start
	for i, n in items {
		start := node_start(n)
		mut end := node_end(n, parent_end)
		if i + 1 < items.len {
			next_start := node_start(items[i + 1])
			if end <= start || end > next_start {
				end = next_start
			}
		}
		if end > parent_end {
			end = parent_end
		}
		if start < parent_start {
			prev = start
		}
		pre_ws := if start > prev { b.src[prev..start] } else { '' }
		node_id := if b.keep_source_nodes { b.nodes.len } else { -1 }
		if b.keep_source_nodes {
			b.nodes << n
		}
		out << b.add_node(n, node_id, pre_ws, start, end)
		prev = end
	}
	// Anything after the last child (or the whole body of an empty block) is
	// trailing trivia. It stays on the container so the formatter can emit
	// trailing line comments before `}`.
	trailing := if prev < parent_end { b.src[prev..parent_end] } else { '' }
	return out, trailing
}

// header_end_of returns the byte offset just after an opening `{`. A zero
// span means the node has no body, so the formatter treats it as a statement.
fn header_end_of(open Span) int {
	return if open.offset > 0 { open.offset + 1 } else { 0 }
}

fn (mut b CstBuilder) add_node(n Node, node_id int, pre_ws string, start int, end int) i32 {
	match n {
		Rule {
			mut children := []i32{}
			children << b.add_fragment_node(n.prelude, .prelude)
			body_start := if n.body_start.offset > 0 { n.body_start.offset + 1 } else { start }
			body_end := if n.end_span.offset > 0 { n.end_span.offset } else { end }
			body, trailing := b.add_nodes(n.body, body_start, body_end)
			children << body
			id := b.add_lang_node(.rule, n.span, pre_ws, start, end, CstPayload{
				node_id:    node_id
				header_end: header_end_of(n.body_start)
			})
			b.set_trailing(id, trailing)
			b.set_children(id, children)
			return id
		}
		Declaration {
			mut children := []i32{}
			children << b.add_fragment_node(n.prelude, .prelude)
			children << b.add_fragment_node(n.value, .value)
			id := b.add_lang_node(.declaration, n.span, pre_ws, start, end, CstPayload{ node_id: node_id })
			b.set_children(id, children)
			return id
		}
		AtRule {
			mut children := []i32{}
			children << b.add_fragment_node(n.prelude, .prelude)
			mut trailing := ''
			if n.has_body {
				body_start := if n.body_start.offset > 0 { n.body_start.offset + 1 } else { start }
				body_end := if n.end_span.offset > 0 { n.end_span.offset } else { end }
				body, body_trailing := b.add_nodes(n.body, body_start, body_end)
				children << body
				trailing = body_trailing
			}
			id := b.add_lang_node(.at_rule, n.span, pre_ws, start, end, CstPayload{
				node_id:    node_id
				header_end: header_end_of(n.body_start)
			})
			b.set_trailing(id, trailing)
			b.set_children(id, children)
			return id
		}
		VarDecl {
			mut children := []i32{}
			children << b.add_expr_node(*n.expr, end)
			id := b.add_lang_node(.var_decl, n.span, pre_ws, start, end, CstPayload{
				name:      n.name
				name_span: n.name_span
				node_id:   node_id
			})
			b.set_children(id, children)
			return id
		}
		CommentNode {
			return b.add_lang_node(.comment, n.span, pre_ws, start, end, CstPayload{ node_id: node_id })
		}
		UseDir {
			mut children := []i32{}
			for entry in n.config {
				children << b.add_expr_node(entry.value, end)
			}
			id := b.add_lang_node(.use, n.span, pre_ws, start, end, CstPayload{
				name:      n.path
				name_span: n.path_span
				node_id:   node_id
			})
			b.set_children(id, children)
			return id
		}
		ForwardDir {
			return b.add_lang_node(.forward, n.span, pre_ws, start, end, CstPayload{
				name:      n.path
				name_span: n.path_span
				node_id:   node_id
			})
		}
		IfDir {
			mut children := []i32{}
			mut prev_end := start
			for i, branch in n.branches {
				branch_start := if branch.span.offset > 0 { branch.span.offset } else { start }
				branch_end := if branch.end_span.offset > 0 {
					branch.end_span.offset + 1
				} else {
					end
				}
				body_start := if branch.body_start.offset > 0 {
					branch.body_start.offset + 1
				} else {
					branch_start
				}
				body_end := if branch.end_span.offset > 0 {
					branch.end_span.offset
				} else {
					branch_end
				}
				mut branch_pre_ws := ''
				if i > 0 {
					ws_end := if branch.span.offset > 0 {
						branch.span.offset - 1
					} else {
						branch_start
					}
					if ws_end > prev_end {
						branch_pre_ws = b.src[prev_end..ws_end]
					}
				}
				mut skip := 0
				for skip < branch.body.len {
					if branch.body[skip] is CommentNode && node_start(branch.body[skip]) < branch_start {
						skip++
						continue
					}
					break
				}
				body_items := if skip > 0 { branch.body[skip..] } else { branch.body }
				body, body_trailing := b.add_nodes(body_items, body_start, body_end)
				bid := b.add_lang_node(.if_branch, branch.span, branch_pre_ws, branch_start,
					branch_end, CstPayload{
						header_end: header_end_of(branch.body_start)
					})
				b.set_trailing(bid, body_trailing)
				b.set_children(bid, body)
				children << bid
				prev_end = branch_end
			}
			id := b.add_lang_node(.if_chain, n.span, pre_ws, start, end, CstPayload{ node_id: node_id })
			b.set_children(id, children)
			return id
		}
		EachDir {
			mut children := []i32{}
			children << b.add_expr_node(*n.source, end)
			body_start := if n.body_start.offset > 0 { n.body_start.offset + 1 } else { start }
			body_end := if n.end_span.offset > 0 { n.end_span.offset } else { end }
			body, trailing := b.add_nodes(n.body, body_start, body_end)
			children << body
			id := b.add_lang_node(.each, n.span, pre_ws, start, end, CstPayload{
				names:      n.names
				node_id:    node_id
				header_end: header_end_of(n.body_start)
			})
			b.set_trailing(id, trailing)
			b.set_children(id, children)
			return id
		}
		WarnDir {
			return b.add_lang_node(.warn, n.span, pre_ws, start, end, CstPayload{ node_id: node_id })
		}
		ErrorDir {
			return b.add_lang_node(.error, n.span, pre_ws, start, end, CstPayload{ node_id: node_id })
		}
		MixinDir {
			mut children := []i32{}
			body_start := if n.body_start.offset > 0 { n.body_start.offset + 1 } else { start }
			body_end := if n.end_span.offset > 0 { n.end_span.offset } else { end }
			body, trailing := b.add_nodes(n.body, body_start, body_end)
			children << body
			id := b.add_lang_node(.mixin, n.span, pre_ws, start, end, CstPayload{
				name:       n.name
				name_span:  n.name_span
				node_id:    node_id
				header_end: header_end_of(n.body_start)
			})
			b.set_trailing(id, trailing)
			b.set_children(id, children)
			return id
		}
		IncludeDir {
			mut children := []i32{}
			for arg in n.args {
				children << b.add_expr_node(arg, end)
			}
			mut trailing := ''
			if n.has_content {
				content_start := if n.content_start.offset > 0 {
					n.content_start.offset + 1
				} else {
					start
				}
				content_end := if n.content_end.offset > 0 { n.content_end.offset } else { end }
				content, content_trailing := b.add_nodes(n.content, content_start, content_end)
				children << content
				trailing = content_trailing
			}
			id := b.add_lang_node(.include, n.span, pre_ws, start, end, CstPayload{
				name:       n.name
				name_span:  n.name_span
				node_id:    node_id
				header_end: header_end_of(n.content_start)
			})
			b.set_trailing(id, trailing)
			b.set_children(id, children)
			return id
		}
		ContentDir {
			return b.add_lang_node(.content, n.span, pre_ws, start, end, CstPayload{ node_id: node_id })
		}
	}
}

fn (mut b CstBuilder) add_fragment_node(f CssFragment, kind CstKind) i32 {
	roots := b.merge_fragment(f)
	span := if roots.len > 0 { b.tree.node(roots[0]).span } else { Span{} }
	id := b.add_lang_node(kind, span, '', 0, 0, CstPayload{})
	b.set_children(id, roots)
	return id
}

fn (mut b CstBuilder) add_expr_node(e Expr, end_fallback int) i32 {
	span := expr_span(e)
	start := if span.offset > 0 { span.offset } else { 0 }
	end := if end_fallback > start { end_fallback } else { start }
	return b.add_lang_node(.expression, span, '', start, end, CstPayload{
		expr: e
	})
}

fn (mut b CstBuilder) add_lang_node(kind CstKind, span Span, pre_ws string, start int, end int, payload CstPayload) i32 {
	mut s := start
	mut e := end
	if s < 0 {
		s = 0
	}
	if s > b.src.len {
		s = b.src.len
	}
	if e < s {
		e = s
	}
	if e > b.src.len {
		e = b.src.len
	}
	payload_index := b.add_cst_payload(payload)
	return b.tree.add_node(CvNode{
		kind:        .preserved_token
		token_kind:  .delim
		text:        b.src[s..e]
		pre_ws:      pre_ws
		span:        span
		source:      ''
		cst_kind:    kind
		cst_payload: payload_index
	})
}

fn (mut b CstBuilder) set_trailing(id i32, text string) {
	if id >= 0 && int(id) < b.tree.nodes.len {
		b.tree.nodes[int(id)].close_pre_ws = text
	}
}

fn (mut b CstBuilder) add_cst_payload(payload CstPayload) i32 {
	if payload.name == '' && payload.name_span.offset == 0 && payload.names.len == 0
		&& payload.node_id < 0 && payload.header_end == 0 && !expr_present(payload.expr) {
		return -1
	}
	if b.tree.cst_payloads == unsafe { nil } {
		b.tree.cst_payloads = &CstPayloadArena{}
	}
	b.tree.cst_payloads.items << payload
	return i32(b.tree.cst_payloads.items.len - 1)
}

fn expr_present(e Expr) bool {
	return !(e is InvalidExpr)
}

fn (mut b CstBuilder) set_children(id i32, children []i32) {
	if id < 0 || int(id) >= b.tree.nodes.len {
		return
	}
	start := b.tree.children.len
	b.tree.children << children
	b.tree.nodes[int(id)].children_start = i32(start)
	b.tree.nodes[int(id)].children_count = i32(children.len)
}

fn (mut b CstBuilder) merge_fragment(f CssFragment) []i32 {
	tree := &f.tree
	if tree.nodes.len == 0 {
		return []
	}
	mut id_map := []i32{len: tree.nodes.len, init: -1}
	for i, n in tree.nodes {
		mut nn := n
		if n.payload >= 0 {
			nn.payload = b.copy_token_payload(tree, int(n.payload))
		}
		if n.bridge >= 0 {
			nn.bridge = b.copy_bridge(tree, int(n.bridge))
		}
		nn.cst_payload = -1
		id_map[i] = b.tree.add_node(nn)
	}
	for i, n in tree.nodes {
		if n.children_count <= 0 || n.children_start < 0 {
			continue
		}
		start := b.tree.children.len
		for j in int(n.children_start) .. int(n.children_start + n.children_count) {
			if j >= 0 && j < tree.children.len {
				b.tree.children << id_map[int(tree.children[j])]
			}
		}
		b.tree.nodes[int(id_map[i])].children_start = i32(start)
	}
	mut roots := []i32{}
	for i in int(tree.root_start) .. int(tree.root_start + tree.root_count) {
		if i >= 0 && i < tree.children.len {
			roots << id_map[int(tree.children[i])]
		}
	}
	return roots
}

fn (mut b CstBuilder) copy_token_payload(tree &CssTree, index int) i32 {
	if tree.payloads == unsafe { nil } || index < 0 || index >= tree.payloads.items.len {
		return -1
	}
	if b.tree.payloads == unsafe { nil } {
		b.tree.payloads = &TokenPayloadArena{}
	}
	b.tree.payloads.items << tree.payloads.items[index]
	return i32(b.tree.payloads.items.len - 1)
}

fn (mut b CstBuilder) copy_bridge(tree &CssTree, index int) i32 {
	if index < 0 || index >= tree.bridges.len {
		return -1
	}
	b.tree.bridges << tree.bridges[index]
	return i32(b.tree.bridges.len - 1)
}

fn node_start(n Node) int {
	return match n {
		Rule { n.span.offset }
		Declaration { n.span.offset }
		AtRule { n.span.offset }
		VarDecl { n.span.offset }
		CommentNode { n.span.offset }
		UseDir { n.span.offset }
		ForwardDir { n.span.offset }
		IfDir { n.span.offset }
		EachDir { n.span.offset }
		WarnDir { n.span.offset }
		ErrorDir { n.span.offset }
		MixinDir { n.span.offset }
		IncludeDir { n.span.offset }
		ContentDir { n.span.offset }
	}
}

fn node_end(n Node, fallback int) int {
	return match n {
		Rule {
			if n.end_span.offset > 0 { n.end_span.offset + 1 } else { fallback }
		}
		Declaration {
			if n.end_offset > 0 { n.end_offset } else { fallback }
		}
		AtRule {
			if n.end_span.offset > 0 { n.end_span.offset + 1 } else { fallback }
		}
		VarDecl {
			if n.end_offset > 0 { n.end_offset } else { fallback }
		}
		CommentNode { n.span.offset + n.text.len }
		UseDir {
			if n.end_span.offset > 0 { n.end_span.offset + 1 } else { fallback }
		}
		ForwardDir {
			if n.end_span.offset > 0 { n.end_span.offset + 1 } else { fallback }
		}
		IfDir {
			if n.branches.len > 0 && n.branches.last().end_span.offset > 0 {
				n.branches.last().end_span.offset + 1
			} else {
				fallback
			}
		}
		EachDir {
			if n.end_span.offset > 0 { n.end_span.offset + 1 } else { fallback }
		}
		WarnDir {
			if n.end_offset > 0 { n.end_offset } else { fallback }
		}
		ErrorDir {
			if n.end_offset > 0 { n.end_offset } else { fallback }
		}
		MixinDir {
			if n.end_span.offset > 0 { n.end_span.offset + 1 } else { fallback }
		}
		IncludeDir {
			if n.has_content && n.content_end.offset > 0 {
				n.content_end.offset + 1
			} else {
				fallback
			}
		}
		ContentDir {
			if n.end_offset > 0 { n.end_offset } else { fallback }
		}
	}
}

// top_level_span_at returns the span of the top-level statement that owns
// offset. It is the incremental reparse boundary for a language server: a
// change inside one statement never requires reparsing its siblings.
pub fn (cst &Cst) top_level_span_at(offset int) ?Span {
	root := cst_root_id(cst)
	for child in cst.children_of(cst.node(root)) {
		n := cst.node(child)
		start := n.span.offset
		end := start + n.text.len
		if offset >= start && offset <= end {
			return Span{
				offset: start
				line:   n.span.line
				col:    n.span.col
			}
		}
	}
	return none
}

// reparse_end returns the exclusive byte end of the top-level statement that
// owns offset, or -1 when the offset is in leading/trailing trivia.
pub fn (cst &Cst) reparse_end(offset int) int {
	root := cst_root_id(cst)
	for child in cst.children_of(cst.node(root)) {
		n := cst.node(child)
		start := n.span.offset
		end := start + n.text.len
		if offset >= start && offset <= end {
			return end
		}
	}
	return -1
}
