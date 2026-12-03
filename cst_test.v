module vcss

fn cst_root(cst &Cst) i32 {
	if cst.root_count <= 0 || cst.root_start < 0 || int(cst.root_start) >= cst.children.len {
		return -1
	}
	return cst.children[int(cst.root_start)]
}

fn cst_walk(cst &Cst, id i32, mut out []CstKind) {
	n := cst.node(id)
	out << n.cst_kind
	for child in cst.children_of(n) {
		cst_walk(cst, child, mut out)
	}
}

fn test_cst_round_trips_exact_source() {
	src := '/* hi */\n$x := 1;\n.a {\n  color: #{$x};\n}\n'
	cst := parse_cst(src, 'x.vcss')
	assert cst.serialize() == src
	assert cst.root_count == 1
	assert cst.node(cst_root(&cst)).cst_kind == .document
}

fn test_cst_owns_language_and_css_nodes() {
	src := '$x := 1;\n.a {\n  color: #{$x};\n}\n'
	cst := parse_cst(src, 'x.vcss')
	root := cst_root(&cst)
	mut kinds := []CstKind{}
	for child in cst.children_of(cst.node(root)) {
		cst_walk(&cst, child, mut kinds)
	}
	assert kinds.any(it == .var_decl)
	assert kinds.any(it == .rule)
	assert kinds.any(it == .declaration)
	assert kinds.any(it == .prelude)
	assert kinds.any(it == .value)
	assert find_cv_kind(&cst, root, .lang_interp) >= 0
}

fn test_cst_payload_and_bridge_spans() {
	src := '$x := 1;\n.a { color: #{$x}; }\n'
	cst := parse_cst(src, 'x.vcss')
	root := cst_root(&cst)
	mut var_id := i32(-1)
	mut interp_id := i32(-1)
	for child in cst.children_of(cst.node(root)) {
		if cst.node(child).cst_kind == .var_decl {
			var_id = child
		}
		if cst.node(child).cst_kind == .rule {
			interp_id = find_cv_kind(&cst, child, .lang_interp)
		}
	}
	assert var_id >= 0
	payload := cst.cst_payload_of(cst.node(var_id))
	assert payload.name == 'x'
	assert payload.name_span.line == 1
	assert interp_id >= 0
	n := cst.node(interp_id)
	assert n.bridge >= 0
	assert cst.bridges[int(n.bridge)].kind == .interpolation
}

fn find_cv_kind(cst &Cst, id i32, kind CvKind) i32 {
	n := cst.node(id)
	if n.kind == kind {
		return id
	}
	for child in cst.children_of(n) {
		found := find_cv_kind(cst, child, kind)
		if found >= 0 {
			return found
		}
	}
	return -1
}

fn test_cst_preserves_leading_trivia() {
	src := '/* a */\n\n$x := 1;\n'
	cst := parse_cst(src, 'x.vcss')
	root := cst_root(&cst)
	mut var_node := &CvNode{}
	for child in cst.children_of(cst.node(root)) {
		if cst.node(child).cst_kind == .var_decl {
			var_node = cst.node(child)
		}
	}
	assert var_node.pre_ws.contains('\n')
	assert var_node.text.starts_with('$x')
	assert var_node.span.line == 3
}

fn test_cst_incremental_reparse_boundary() {
	src := '.a { x: y; }\n.b { z: w; }\n'
	cst := parse_cst(src, 'x.vcss')
	offset := src.index('.b') or { -1 }
	span := cst.top_level_span_at(offset) or { panic('no boundary') }
	assert span.offset == offset
	// The final newline is trailing trivia, not part of the statement.
	assert cst.reparse_end(offset) == src.len - 1
	assert cst.top_level_span_at(src.len + 1) == none
}
