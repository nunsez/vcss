module vcss

// Span is a 1-based source position. `offset` is a byte offset into the file.
pub struct Span {
pub:
	offset int
	line   int
	col    int
}

enum TokenKind {
	eof
	comment
	str_lit
	raw_lit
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

// TokenPayload holds the literal-only part of a token. Most tokens have no
// payload; keeping it behind a pointer shrinks every Token by 48 bytes.
pub struct TokenPayload {
pub:
	// inner content of str_lit / raw_lit / url / interp tokens
	inner      string
	inner_span Span
	// cache_key is precomputed for tokens that can be cached by the evaluator.
	cache_key string
}

struct Token {
pub mut:
	kind    TokenKind
	text    string
	pre_ws  string
	span    Span
	payload &TokenPayload = unsafe { nil }
}

const empty_token_payload = TokenPayload{}

@[inline]
fn (t &Token) payload_data() &TokenPayload {
	if t.payload == unsafe { nil } {
		return &empty_token_payload
	}
	return t.payload
}

@[inline]
fn (t &Token) inner() string {
	return t.payload_data().inner
}

@[inline]
fn (t &Token) inner_span() Span {
	return t.payload_data().inner_span
}

@[inline]
fn (t &Token) cache_key() string {
	return t.payload_data().cache_key
}

// StringSeg is a piece of a string literal: literal text or an interpolation.
type StringSeg = StrText | StrExpr

struct StrText {
pub:
	text string
}

struct StrExpr {
pub:
	expr Expr
}

// Expr is the expression grammar of §5.
type Expr = NumberVal
	| TextVal
	| HashVal
	| StringLit
	| RawLit
	| ListVal
	| MapVal
	| RefExpr
	| CallExpr
	| RangeVal
	| ArithExpr
	| CssTextVal
	| InvalidExpr

struct NumberVal {
pub:
	text  string
	value f64
	unit  string
	span  Span
}

struct TextVal {
pub:
	text string
	span Span
}

struct HashVal {
pub:
	text string
	span Span
}

struct StringLit {
pub:
	segments []StringSeg
	quote    string
	span     Span
}

struct RawLit {
pub:
	segments []StringSeg
	span     Span
}

// CssTextVal is a value that is emitted as CSS text: literal parts are
// verbatim, references and interpolations are substituted.
struct CssTextVal {
pub:
	fragment CssFragment
	span     Span
}

struct ListVal {
pub:
	items []Expr
	span  Span
}

struct MapEntry {
pub:
	key   Expr
	value Expr
}

struct MapVal {
pub:
	entries []MapEntry
	span    Span
}

struct RefExpr {
pub:
	namespace      string
	name           string
	index          []Expr
	slice          []Expr
	is_slice       bool
	span           Span
	name_span      Span
	namespace_span Span
}

struct CallExpr {
pub:
	namespace      string
	name           string
	args           []Expr
	span           Span
	name_span      Span
	namespace_span Span
}

// Range bounds are numbers or variable references (§6).
type RangeBound = NumberVal | RefExpr

struct RangeVal {
pub:
	start RangeBound
	end   RangeBound
	span  Span
}

struct ArithExpr {
pub:
	terms []Expr
	ops   []string
	span  Span
}

struct InvalidExpr {
pub:
	span Span
}

// Condition is the condition grammar of §5 (only used by @if / @else if).
// Recursion is broken with slices, as V forbids inline recursive sum types.
type Condition = CmpCond | AndCond | OrCond | NotCond | InvalidCond

struct CmpCond {
pub:
	op    string
	left  Expr
	right Expr
	span  Span
}

struct AndCond {
pub:
	items []Condition
}

struct OrCond {
pub:
	items []Condition
}

struct NotCond {
pub:
	inner []Condition
	span  Span
}

struct InvalidCond {
pub:
	span Span
}

// Node is the AST of §4/§5.
//
// V 0.5.2 miscompiles `field as &Variant` when a pointer sum type is stored in
// a struct field, so `Node` cannot be converted to
// `&Rule | &Declaration | ...` yet. Instead, the largest inline fields
// (`Expr` in VarDecl/EachDir) are behind pointers: this keeps `Node` at 424 B
// instead of 768 B. When the V bug is fixed, pointerize Node/Expr directly and
// remove these workarounds.
type Node = Rule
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

enum NodeLayout {
	inline
	multiline
}

// Layout is source-formatting metadata. It is not semantics and is copied
// through transformations so generated nodes keep their template's style.
struct Layout {
pub:
	mode NodeLayout = .multiline
}

struct Rule {
pub:
	span       Span
	body_start Span
	end_span   Span
	source     string
	layout     Layout
	prelude    CssFragment
	body       []Node
}

struct Declaration {
pub:
	span    Span
	source  string
	prelude CssFragment
	value   CssFragment
}

struct VarDecl {
pub:
	span      Span
	name      string
	name_span Span
	// Pointer workaround for the V pointer-sum-type bug.
	expr          &Expr
	is_assignment bool
}

struct CommentNode {
pub:
	span Span
	text string
}

struct AtRule {
pub:
	span       Span
	body_start Span
	end_span   Span
	source     string
	name       string
	prelude    CssFragment
	has_body   bool
	body       []Node
}

struct ConfigEntry {
pub:
	name      string
	name_span Span
	value     Expr
	span      Span
}

struct ForwardName {
pub:
	name      string
	name_span Span
	is_var    bool
	span      Span
}

struct UseDir {
pub:
	span           Span
	end_span       Span
	path           string
	path_span      Span
	namespace      string
	namespace_span Span
	config         []ConfigEntry
}

struct ForwardDir {
pub:
	span      Span
	end_span  Span
	path      string
	path_span Span
	show      []ForwardName
	hide      []ForwardName
	prefix    string
	config    []ConfigEntry
}

struct IfBranch {
pub:
	span       Span
	cond       ?Condition
	body       []Node
	body_start Span
	end_span   Span
}

struct IfDir {
pub:
	span     Span
	branches []IfBranch
}

struct EachDir {
pub:
	span         Span
	body_start   Span
	end_span     Span
	names        []string
	name_spans   []Span
	dollar_spans []Span
	// Pointer workaround for the V pointer-sum-type bug.
	source &Expr
	body   []Node
}

struct WarnDir {
pub:
	span     Span
	segments []StringSeg
	quote    string
}

struct ErrorDir {
pub:
	span     Span
	segments []StringSeg
	quote    string
}

struct MixinParam {
pub:
	name        string
	dollar_span Span
	default     Expr
	has_default bool
	span        Span
}

struct MixinDir {
pub mut:
	span       Span
	body_start Span
	end_span   Span
	source     string
	lines      []string
	name       string
	name_span  Span
	params     []MixinParam
	body       []Node
	module_key string
	root       map[string]Value
	uses       map[string]string
}

struct IncludeDir {
pub:
	span               Span
	content_start      Span
	content_end        Span
	namespace          string
	namespace_span     Span
	name               string
	name_span          Span
	args               []Expr
	arg_names          []string
	arg_spans          []Span
	content            []Node
	has_content        bool
	using_start        Span
	using              []string
	using_spans        []Span
	using_dollar_spans []Span
}

struct ContentDir {
pub:
	span      Span
	args      []Expr
	arg_names []string
	arg_spans []Span
}
