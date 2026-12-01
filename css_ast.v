module vcss

// This file owns the syntax-preserving CSS component-value tree. It mirrors
// the flat arena used by the V compiler: nodes live in one array and edges in
// a second array of indexes, so there is no pointer chasing and no recursive
// sum type. Parsed node text is a zero-copy slice of the normalized source.

pub const css_empty_node = i32(-1)
// cv_flag_unclosed marks a block or function whose closing delimiter is
// missing. Such a node serializes without a closing delimiter, so a broken
// input still round-trips exactly.
pub const cv_flag_unclosed = u8(1)

// CssTokenKind classifies a preserved CSS token. The structural kinds are
// produced by the tokenizer; the component-value parser turns `{`, `[` and
// `(` into simple blocks and `name(` into a function.
pub enum CssTokenKind as u8 {
	whitespace
	comment
	ident
	function
	at_keyword
	hash
	string
	bad_string
	url
	bad_url
	delim
	number
	percentage
	dimension
	colon
	semicolon
	comma
	cdo
	cdc
	lbrace
	rbrace
	lbracket
	rbracket
	lparen
	rparen
	// eof is a parser sentinel; the tokenizer never produces it.
	eof
}

// CvKind is the component-value node kind.
pub enum CvKind as u8 {
	preserved_token
	function
	simple_block
	// lang_ref and lang_interp are bridge nodes used by the language AST. A
	// pure CSS tree never contains them; `bridge` indexes CssTree.bridges.
	lang_ref
	lang_interp
}

// CssPos is a byte range into CssTree.src. Line and column are resolved only
// for diagnostics; nodes never store them.
pub struct CssPos {
pub:
	start int
	end   int
}

// CvNode is one component value. A preserved token carries its own text; a
// function carries its `name(` text and children up to the closing `)`; a
// simple block carries its opening delimiter in `text` and children up to the
// matching closing delimiter.
pub struct CvNode {
pub mut:
	kind           CvKind
	token_kind     CssTokenKind
	text           string
	pre_ws         string
	children_start i32
	children_count i32
	close_pre_ws   string
	flags          u8
	pos            CssPos
	span           Span
	source         string
	lang_kind      TokenKind
	inner          string
	inner_span     Span
	cache_key      string
	bridge         i32 = -1
}

// as_token reconstructs the language token payload of a preserved node.
// Pure CSS nodes have no language payload, so their fields are zero.
@[inline]
fn (n &CvNode) as_token() Token {
	return Token{
		kind:       n.lang_kind
		text:       n.text
		pre_ws:     n.pre_ws
		source:     n.source
		span:       n.span
		inner:      n.inner
		inner_span: n.inner_span
		cache_key:  n.cache_key
	}
}

// is_unclosed reports whether a block or function has no closing delimiter.
@[inline]
pub fn (n &CvNode) is_unclosed() bool {
	return n.flags & cv_flag_unclosed != 0
}

// CssTree is the flat arena of one parsed CSS text. `root_start` and
// `root_count` index the top-level component values in `children`.
pub struct CssTree {
pub mut:
	src        string
	nodes      []CvNode
	children   []i32
	bridges    []CvBridge
	root_start i32
	root_count i32
}

const css_empty_cv_node = CvNode{}

// node returns the node for id, or an empty node for an invalid id.
@[direct_array_access]
pub fn (t &CssTree) node(id i32) &CvNode {
	if id < 0 || int(id) >= t.nodes.len {
		return &css_empty_cv_node
	}
	return unsafe { &t.nodes[int(id)] }
}

// children_of returns the direct children of n as a slice of node ids.
pub fn (t &CssTree) children_of(n &CvNode) []i32 {
	if n.children_count <= 0 || n.children_start < 0 {
		return []
	}
	start := int(n.children_start)
	end := start + int(n.children_count)
	if start >= t.children.len {
		return []
	}
	if end > t.children.len {
		return t.children[start..]
	}
	return t.children[start..end]
}

// add_node appends a node and returns its id.
fn (mut t CssTree) add_node(n CvNode) i32 {
	t.nodes << n
	return i32(t.nodes.len - 1)
}

// add_children appends a contiguous list of child ids and returns its start.
fn (mut t CssTree) add_children(ids []i32) i32 {
	start := i32(t.children.len)
	t.children << ids
	return start
}

// cv_kind_name returns the stable JSON name of a component-value kind.
fn cv_kind_name(kind CvKind) string {
	return match kind {
		.preserved_token { 'preserved_token' }
		.function { 'function' }
		.simple_block { 'simple_block' }
		.lang_ref { 'lang_ref' }
		.lang_interp { 'lang_interp' }
	}
}

// css_token_kind_name returns the stable JSON name of a token kind.
fn css_token_kind_name(kind CssTokenKind) string {
	return match kind {
		.whitespace { 'whitespace' }
		.comment { 'comment' }
		.ident { 'ident' }
		.function { 'function' }
		.at_keyword { 'at_keyword' }
		.hash { 'hash' }
		.string { 'string' }
		.bad_string { 'bad_string' }
		.url { 'url' }
		.bad_url { 'bad_url' }
		.delim { 'delim' }
		.number { 'number' }
		.percentage { 'percentage' }
		.dimension { 'dimension' }
		.colon { 'colon' }
		.semicolon { 'semicolon' }
		.comma { 'comma' }
		.cdo { 'cdo' }
		.cdc { 'cdc' }
		.lbrace { 'lbrace' }
		.rbrace { 'rbrace' }
		.lbracket { 'lbracket' }
		.rbracket { 'rbracket' }
		.lparen { 'lparen' }
		.rparen { 'rparen' }
		.eof { 'eof' }
	}
}
