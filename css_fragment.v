module vcss

import strings

// CvBridgeKind classifies a language bridge inside a component-value tree.
pub enum CvBridgeKind as u8 {
	variable
	interpolation
}

// CvBridge is the language payload of a lang_ref or lang_interp node. It is
// kept out of CvNode so a pure CSS tree stays small and payload-free.
struct CvBridge {
pub:
	kind           CvBridgeKind
	namespace      string
	name           string
	name_span      Span
	namespace_span Span
	span           Span
	token          Token
}

// CssFragment is a component-value tree plus its language bridges. Rule
// preludes, declaration names/values and at-rule preludes use it instead of
// token slices.
struct CssFragment {
pub:
	tree CssTree
}

fn token_css_kind(t Token) CssTokenKind {
	return match t.kind {
		.comment { .comment }
		.str_lit { .string }
		.url { .url }
		.interp { .delim }
		.number {
			if t.text.contains('%') {
				.percentage
			} else if t.text.runes().any((it >= `a` && it <= `z`) || (it >= `A` && it <= `Z`)) {
				.dimension
			} else {
				.number
			}
		}
		.ident { .ident }
		.hash { .hash }
		.dots { .delim }
		.escape { .delim }
		.raw_lit { .delim }
		.raw { .delim }
		.punct {
			match t.text {
				':' { .colon }
				';' { .semicolon }
				',' { .comma }
				'{' { .lbrace }
				'}' { .rbrace }
				'[' { .lbracket }
				']' { .rbracket }
				'(' { .lparen }
				')' { .rparen }
				else { .delim }
			}
		}
		else { .delim }
	}
}

fn css_open_close(open string) string {
	return match open {
		'{' { '}' }
		'[' { ']' }
		else { ')' }
	}
}

struct FragmentBuilder {
mut:
	tree   CssTree
	i      int
	source string
}

struct QualifiedNs {
	namespace      string
	namespace_span Span
	dot_span       Span
	pre_ws         string
}

fn (mut b FragmentBuilder) add_node(n CvNode) i32 {
	b.tree.nodes << n
	return i32(b.tree.nodes.len - 1)
}

fn (mut b FragmentBuilder) add_children(ids []i32) i32 {
	start := i32(b.tree.children.len)
	b.tree.children << ids
	return start
}

fn (mut b FragmentBuilder) qualified_namespace(ids []i32, t Token) ?QualifiedNs {
	if ids.len < 2 || t.pre_ws != '' {
		return none
	}
	dot := b.tree.node(ids[ids.len - 1])
	ns := b.tree.node(ids[ids.len - 2])
	if dot.kind != .preserved_token || dot.text != '.' || dot.pre_ws != '' {
		return none
	}
	if ns.kind != .preserved_token || ns.lang_kind != .ident {
		return none
	}
	return QualifiedNs{
		namespace:      ns.text
		namespace_span: ns.span
		dot_span:       dot.span
		pre_ws:         ns.pre_ws
	}
}

// add_cv_payload stores the literal-only part of a token and returns its
// index. Most CSS tokens have no payload, so they keep the compact default.
fn (mut tree CssTree) add_cv_payload(t Token) i32 {
	if t.cache_key() == '' && t.inner() == '' && t.inner_span().offset == 0 {
		return -1
	}
	if tree.payloads == unsafe { nil } {
		tree.payloads = &TokenPayloadArena{}
	}
	tree.payloads.items << TokenPayload{
		inner:      t.inner()
		inner_span: t.inner_span()
		cache_key:  t.cache_key()
	}
	return i32(tree.payloads.items.len - 1)
}

// preserved_cv_node builds the tree node for a token that is emitted verbatim.
// It is shared by the general builder and the single-token fast path so both
// produce identical nodes.
fn preserved_cv_node(t Token, payload i32, source string) CvNode {
	return CvNode{
		kind:       .preserved_token
		token_kind: token_css_kind(t)
		text:       t.text
		pre_ws:     t.pre_ws
		pos:        CssPos{
			start: t.span.offset
			end:   t.span.offset + t.text.len
		}
		span:       t.span
		source:     source
		lang_kind:  t.kind
		payload:    payload
	}
}

fn (mut b FragmentBuilder) build_until(tokens []Token, close string) (i32, i32, bool, string) {
	mut ids := []i32{}
	mut closed := close == ''
	mut close_pre_ws := ''
	for b.i < tokens.len {
		t := tokens[b.i]
		if close != '' && t.kind == .punct && t.text == close {
			closed = true
			close_pre_ws = t.pre_ws
			b.i++
			break
		}
		if t.kind == .punct && (t.text == '(' || t.text == '[' || t.text == '{') {
			open := t.text
			b.i++
			child_start, child_count, child_closed, child_close_pre_ws := b.build_until(tokens, css_open_close(open))
			mut flags := u8(0)
			if !child_closed {
				flags |= cv_flag_unclosed
			}
			id := b.add_node(CvNode{
				kind:           .simple_block
				token_kind:     token_css_kind(t)
				text:           open
				pre_ws:         t.pre_ws
				children_start: child_start
				children_count: child_count
				close_pre_ws:   child_close_pre_ws
				flags:          flags
				pos:            CssPos{
					start: t.span.offset
					end:   t.span.offset + t.text.len
				}
				span:           t.span
				source:         b.source
			})
			ids << id
			continue
		}
		if t.kind == .interp {
			bridge := b.tree.bridges.len
			b.tree.bridges << CvBridge{
				kind:  .interpolation
				span:  t.span
				token: t
			}
			id := b.add_node(CvNode{
				kind:       .lang_interp
				token_kind: .delim
				text:       t.text
				pre_ws:     t.pre_ws
				pos:        CssPos{
					start: t.span.offset
					end:   t.span.offset + t.text.len
				}
				span:       t.span
				source:     b.source
				bridge:     i32(bridge)
			})
			ids << id
			b.i++
			continue
		}
		if t.kind == .punct && t.text == '$' && b.i + 1 < tokens.len
			&& tokens[b.i + 1].kind == .ident && tokens[b.i + 1].pre_ws == '' {
			name_tok := tokens[b.i + 1]
			mut namespace := ''
			mut namespace_span := Span{}
			mut bridge_span := t.span
			mut bridge_pre_ws := t.pre_ws
			if q := b.qualified_namespace(ids, t) {
				namespace = q.namespace
				namespace_span = q.namespace_span
				// Drop the namespace and dot nodes: the bridge replaces them.
				ids.pop()
				ids.pop()
				bridge_span = namespace_span
				bridge_pre_ws = q.pre_ws
			}
			text := if namespace != '' {
				'${namespace}.${t.text}${name_tok.text}'
			} else {
				'${t.text}${name_tok.text}'
			}
			bridge := b.tree.bridges.len
			b.tree.bridges << CvBridge{
				kind:           .variable
				namespace:      namespace
				name:           name_tok.text
				name_span:      name_tok.span
				namespace_span: namespace_span
				span:           bridge_span
			}
			id := b.add_node(CvNode{
				kind:       .lang_ref
				token_kind: .delim
				text:       text
				pre_ws:     bridge_pre_ws
				pos:        CssPos{
					start: bridge_span.offset
					end:   name_tok.span.offset + name_tok.text.len
				}
				span:       bridge_span
				source:     b.source
				bridge:     i32(bridge)
			})
			ids << id
			b.i += 2
			continue
		}
		id := b.add_node(preserved_cv_node(t, b.tree.add_cv_payload(t), b.source))
		ids << id
		b.i++
	}
	start := b.add_children(ids)
	return start, i32(ids.len), closed, close_pre_ws
}

// flat_token_fragment handles token sequences that contain no nesting and no
// language bridge. Most declaration values (`red`, `4px`, `1px solid #ccc`) and
// many selectors take this path, so they avoid FragmentBuilder's temporary id
// slice and recursive walk.
fn flat_token_fragment(tokens []Token, source string) ?CssFragment {
	for i, t in tokens {
		if t.kind == .interp {
			return none
		}
		if t.kind == .punct {
			match t.text {
				'(', '[', '{' {
					return none
				}
				'$' {
					if i + 1 < tokens.len && tokens[i + 1].kind == .ident
						&& tokens[i + 1].pre_ws == '' {
						return none
					}
				}
				else {}
			}
		}
	}
	mut tree := CssTree{
		nodes:      []CvNode{cap: tokens.len}
		children:   []i32{cap: tokens.len}
		root_start: 0
		root_count: i32(tokens.len)
	}
	for i, t in tokens {
		payload := tree.add_cv_payload(t)
		tree.nodes << preserved_cv_node(t, payload, source)
		tree.children << i32(i)
	}
	return CssFragment{
		tree: tree
	}
}

// fragment_from_tokens converts a language token slice into a component-value
// tree. Whitespace stays in `pre_ws`, so serialization is byte-exact.
fn fragment_from_tokens(tokens []Token, source string) CssFragment {
	if f := flat_token_fragment(tokens, source) {
		return f
	}
	// Most fragments are short declaration values. Reserving the token count
	// avoids repeated growth of the arena arrays without retaining extra
	// capacity beyond one node/child per token.
	mut b := FragmentBuilder{
		tree:   CssTree{
			nodes:    []CvNode{cap: tokens.len}
			children: []i32{cap: tokens.len}
		}
		source: source
	}
	start, count, _, _ := b.build_until(tokens, '')
	b.tree.root_start = start
	b.tree.root_count = count
	return CssFragment{
		tree: b.tree
	}
}

fn fragment_empty(f CssFragment) bool {
	return f.tree.root_count <= 0
}

fn write_fragment_text(mut b strings.Builder, tree &CssTree, id i32) {
	n := tree.node(id)
	b.write_string(n.pre_ws)
	match n.kind {
		.preserved_token, .lang_ref, .lang_interp {
			b.write_string(n.text)
		}
		.function, .simple_block {
			b.write_string(n.text)
			if n.children_count > 0 && n.children_start >= 0 {
				start := int(n.children_start)
				end := start + int(n.children_count)
				for i in start .. end {
					if i >= tree.children.len {
						break
					}
					write_fragment_text(mut b, tree, tree.children[i])
				}
			}
			if !n.is_unclosed() {
				b.write_string(n.close_pre_ws)
				b.write_string(if n.kind == .function { ')' } else { css_open_close(n.text) })
			}
		}
	}
}

fn fragment_text(f CssFragment) string {
	mut b := strings.Builder{}
	if f.tree.root_count > 0 && f.tree.root_start >= 0 {
		start := int(f.tree.root_start)
		end := start + int(f.tree.root_count)
		for i in start .. end {
			if i >= f.tree.children.len {
				break
			}
			write_fragment_text(mut b, &f.tree, f.tree.children[i])
		}
	}
	return b.str()
}

fn fragment_text_strip_first(f CssFragment) string {
	// Declaration property names are overwhelmingly one preserved token. Their
	// leading whitespace lives in `pre_ws`, so avoid building the whole fragment
	// text just to strip it again.
	if f.tree.root_count == 1 && f.tree.root_start >= 0 {
		start := int(f.tree.root_start)
		if start < f.tree.children.len {
			n := f.tree.node(f.tree.children[start])
			if n.kind == .preserved_token || n.kind == .lang_ref || n.kind == .lang_interp {
				return n.text
			}
		}
	}
	text := fragment_text(f)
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

fn fragment_node_has_newline(tree &CssTree, id i32, skip_pre_ws bool) bool {
	n := tree.node(id)
	if !skip_pre_ws && n.pre_ws.contains('\n') {
		return true
	}
	if n.kind == .function || n.kind == .simple_block {
		for child in tree.children_of(n) {
			if fragment_node_has_newline(tree, child, false) {
				return true
			}
		}
	}
	return false
}

fn fragment_has_newline(f CssFragment) bool {
	if f.tree.root_count <= 0 || f.tree.root_start < 0 {
		return false
	}
	start := int(f.tree.root_start)
	end := start + int(f.tree.root_count)
	for i in start .. end {
		if i >= f.tree.children.len {
			break
		}
		if fragment_node_has_newline(&f.tree, f.tree.children[i], i == start) {
			return true
		}
	}
	return false
}

fn fragment_has_substitution(f CssFragment) bool {
	for n in f.tree.nodes {
		if n.kind == .lang_ref || n.kind == .lang_interp {
			return true
		}
		if n.kind == .preserved_token {
			t := n.as_token(&f.tree)
			if t.kind == .raw_lit || t.kind == .interp {
				// Raw literals always lose their backticks during resolution.
				return true
			}
			if (t.kind == .str_lit || t.kind == .url) && has_unescaped_interp(t.inner()) {
				return true
			}
			if t.kind == .url && find_bare_url_var(t.inner()) != none {
				return true
			}
		}
	}
	return false
}

fn fragment_first_span(f CssFragment) ?Span {
	mut best := Span{}
	mut found := false
	for n in f.tree.nodes {
		if n.span.line <= 0 {
			continue
		}
		if !found || n.span.offset < best.offset {
			best = n.span
			found = true
		}
	}
	if !found {
		return none
	}
	return best
}

fn fragment_last_end_offset(f CssFragment) int {
	mut best := 0
	for n in f.tree.nodes {
		if n.span.line <= 0 {
			continue
		}
		mut end := n.pos.end
		if (n.kind == .function || n.kind == .simple_block) && !n.is_unclosed() {
			end++
		}
		if end > best {
			best = end
		}
	}
	return best
}

fn collect_fragment_tokens(tree &CssTree, id i32, mut out []Token) {
	n := tree.node(id)
	if n.kind == .preserved_token {
		out << n.as_token(tree)
		return
	}
	if n.kind == .function || n.kind == .simple_block {
		for child in tree.children_of(n) {
			collect_fragment_tokens(tree, child, mut out)
		}
	}
}

fn fragment_tokens(f CssFragment) []Token {
	mut out := []Token{}
	if f.tree.root_count > 0 && f.tree.root_start >= 0 {
		start := int(f.tree.root_start)
		end := start + int(f.tree.root_count)
		for i in start .. end {
			if i >= f.tree.children.len {
				break
			}
			collect_fragment_tokens(&f.tree, f.tree.children[i], mut out)
		}
	}
	return out
}
