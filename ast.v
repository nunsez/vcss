module vcss

// Span is a 1-based source position. `offset` is a byte offset into the file.
pub struct Span {
pub:
	offset int
	line   int
	col    int
}

pub enum TokenKind {
	eof
	comment
	str_lit
	url
	interp
	number
	ident
	hash
	dots
	escape
	punct
	// raw is used by the evaluator for already-resolved tokens.
	raw
}

pub struct Token {
pub mut:
	kind   TokenKind
	text   string
	pre_ws string
	source string
	span   Span
	// inner content of str_lit / url / interp tokens
	inner      string
	inner_span Span
	// cache_key is precomputed for tokens that can be cached by the evaluator.
	cache_key string
}

// StringSeg is a piece of a string literal: literal text or an interpolation.
pub type StringSeg = StrText | StrExpr

pub struct StrText {
pub:
	text string
}

pub struct StrExpr {
pub:
	expr Expr
}

// Expr is the expression grammar of §5.
pub type Expr = NumberVal
	| TextVal
	| HashVal
	| StringLit
	| ListVal
	| MapVal
	| RefExpr
	| CallExpr
	| RangeVal
	| ArithExpr
	| InvalidExpr

pub struct NumberVal {
pub:
	text  string
	value f64
	unit  string
	span  Span
}

pub struct TextVal {
pub:
	text string
	span Span
}

pub struct HashVal {
pub:
	text string
	span Span
}

pub struct StringLit {
pub:
	segments []StringSeg
	quote    string
	span     Span
}

pub struct ListVal {
pub:
	items []Expr
	span  Span
}

pub struct MapEntry {
pub:
	key   Expr
	value Expr
}

pub struct MapVal {
pub:
	entries []MapEntry
	span    Span
}

pub struct RefExpr {
pub:
	namespace string
	name      string
	index     []Expr
	slice     []Expr
	is_slice  bool
	span      Span
}

// Range bounds are numbers or variable references (§6).
pub struct CallExpr {
pub:
	namespace string
	name      string
	args      []Expr
	span      Span
}

pub type RangeBound = NumberVal | RefExpr

pub struct RangeVal {
pub:
	start RangeBound
	end   RangeBound
	span  Span
}

pub struct ArithExpr {
pub:
	terms []Expr
	ops   []string
	span  Span
}

pub struct InvalidExpr {
pub:
	span Span
}

// Condition is the condition grammar of §5 (only used by @if / @else if).
// Recursion is broken with slices, as V forbids inline recursive sum types.
pub type Condition = CmpCond | AndCond | OrCond | NotCond | InvalidCond

pub struct CmpCond {
pub:
	op    string
	left  Expr
	right Expr
	span  Span
}

pub struct AndCond {
pub:
	items []Condition
}

pub struct OrCond {
pub:
	items []Condition
}

pub struct NotCond {
pub:
	inner []Condition
	span  Span
}

pub struct InvalidCond {
pub:
	span Span
}

// Node is the AST of §4/§5.
pub type Node = Rule
	| Declaration
	| VarDecl
	| CommentNode
	| AtRule
	| UseDir
	| ForwardDir
	| IfDir
	| EachDir
	| ErrorDir
	| WarnDir
	| MixinDir
	| IncludeDir
	| ContentDir
	| RawNode

pub enum NodeLayout {
	inline
	multiline
}

// Layout is source-formatting metadata. It is not semantics and is copied
// through transformations so generated nodes keep their template's style.
pub struct Layout {
pub:
	mode NodeLayout = .multiline
}

pub struct Rule {
pub:
	span       Span
	body_start Span
	end_span   Span
	source     string
	layout     Layout
	prelude    []Token
	body       []Node
}

pub struct Declaration {
pub:
	span    Span
	source  string
	prelude []Token
	value   []Token
}

pub struct VarDecl {
pub:
	span       Span
	name       string
	expr       Expr
	is_default bool
	is_global  bool
}

pub struct CommentNode {
pub:
	span Span
	text string
}

pub struct AtRule {
pub:
	span       Span
	body_start Span
	end_span   Span
	source     string
	name       string
	prelude    []Token
	has_body   bool
	body       []Node
}

pub struct ConfigEntry {
pub:
	name    string
	value   Expr
	default bool
	span    Span
}

pub struct ForwardName {
pub:
	name   string
	is_var bool
	span   Span
}

pub struct UseDir {
pub:
	span      Span
	path      string
	path_span Span
	namespace string
	config    []ConfigEntry
}

pub struct ForwardDir {
pub:
	span      Span
	path      string
	path_span Span
	show      []ForwardName
	hide      []ForwardName
	prefix    string
	config    []ConfigEntry
}

pub struct IfBranch {
pub:
	span Span
	cond ?Condition
	body []Node
}

pub struct IfDir {
pub:
	span     Span
	branches []IfBranch
}

pub struct EachDir {
pub:
	span         Span
	body_start   Span
	end_span     Span
	names        []string
	name_spans   []Span
	dollar_spans []Span
	source       Expr
	body         []Node
}

pub struct WarnDir {
pub:
	span     Span
	segments []StringSeg
	quote    string
}

pub struct ErrorDir {
pub:
	span     Span
	segments []StringSeg
	quote    string
}

pub struct MixinParam {
pub:
	name        string
	dollar_span Span
	default     Expr
	has_default bool
	span        Span
}

pub struct MixinDir {
pub mut:
	span       Span
	body_start Span
	end_span   Span
	source     string
	lines      []string
	name       string
	params     []MixinParam
	body       []Node
	module_key string
	root       map[string]Value
	uses       map[string]string
}

pub struct IncludeDir {
pub:
	span               Span
	content_start      Span
	content_end        Span
	namespace          string
	name               string
	args               []Expr
	content            []Node
	has_content        bool
	using              []string
	using_spans        []Span
	using_dollar_spans []Span
}

pub struct ContentDir {
pub:
	span Span
	args []Expr
}

pub struct RawNode {
pub:
	span Span
	text string
}
