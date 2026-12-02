module langserver

import vcss

// CompletionContextKind classifies the syntactic position of a completion
// request. The payload builder offers only the symbols that are valid at that
// position.
enum CompletionContextKind {
	// statement is the start of a statement (top level or inside a block):
	// directives, declarations, mixins and namespace members all apply.
	statement
	// directive is the `@name` token itself.
	directive
	// variable is a `$name` token.
	variable
	// include_name is the mixin name in `@include `.
	include_name
	// value is an expression: a declaration value, an at-rule prelude, an
	// interpolation, an assignment right-hand side or a mixin default.
	value
	// selector is a rule prelude, where only variables apply.
	selector
	// property is a declaration header, where CSS properties and local
	// variables apply.
	property
	// string is inside a quoted literal, where `#{}` is the only substitution.
	string
	// none is a position where the user defines a name: `@mixin name`,
	// `@each $x`, `@include ... using (...)` or a mixin parameter name.
	none
}

// completion_context classifies the cursor position from the statement ranges
// recorded by the parser. There is no second scanner: the compiler's view of
// the source is the only source of truth, including for incomplete statements.
fn completion_context(doc Document, line int, character int, prefix string) CompletionContextKind {
	offset := doc_offset(doc, line, character)
	token_start := completion_token_start(prefix)
	typed := prefix[token_start..]
	src := if doc.parsed.norm.len > 0 { doc.parsed.norm } else { doc.text }
	match vcss.source_region_at(src, offset) {
		.string {
			return .string
		}
		.comment, .raw {
			return .none
		}
		.interpolation {
			return .value
		}
		.code {}
	}
	st := doc.parsed.index.statement_at(offset) or {
		// No statement covers the cursor: it is a statement start.
		if typed.starts_with('@') {
			return .directive
		}
		if typed.starts_with('$') {
			return .variable
		}
		return .statement
	}
	kind := completion_statement_context(st, src, offset)
	if kind == .statement {
		// The cursor is between statements. A partial directive or variable
		// token still selects its own item kind.
		if typed.starts_with('@') {
			return .directive
		}
		if typed.starts_with('$') {
			return .variable
		}
	}
	return kind
}

// completion_statement_context maps the innermost statement and the offset
// inside it to a completion context.
fn completion_statement_context(st vcss.SourceStatement, src string, offset int) CompletionContextKind {
	if offset <= st.start {
		// The cursor is at the first character of a statement: a new statement
		// may start here, so the general list applies.
		return .statement
	}
	match st.kind {
		.comment {
			return .none
		}
		.rule {
			if completion_in_body(st, src, offset) {
				return .statement
			}
			return .selector
		}
		.at_rule {
			if completion_in_body(st, src, offset) {
				return .statement
			}
			if offset <= st.name_end {
				// The cursor is still in the at-rule name, including an
				// unknown or incomplete directive such as `@m`.
				return .directive
			}
			if st.name == 'use' || st.name == 'forward' {
				return .none
			}
			return .value
		}
		.declaration {
			if offset <= st.header_end {
				// Property names take CSS properties and variables
				// (`--bs-$name`), but not mixins.
				return .property
			}
			return .value
		}
		.variable {
			if offset <= st.header_end {
				return .variable
			}
			return .value
		}
		.mixin {
			if completion_in_body(st, src, offset) {
				return .statement
			}
			return completion_mixin_context(st, src, offset)
		}
		.include {
			if completion_in_body(st, src, offset) {
				return .statement
			}
			return completion_include_context(st, offset)
		}
		.each {
			if completion_in_body(st, src, offset) {
				return .statement
			}
			// Until at least one name is parsed the header still defines
			// names (`@each $`), and before the `in` expression the cursor is
			// still in the header, so nothing is offered.
			if st.name_end <= st.start || offset <= st.name_end {
				return .none
			}
			if st.args_start < 0 || offset < st.args_start {
				return .none
			}
			return .value
		}
		.if_branch {
			if completion_in_body(st, src, offset) {
				return .statement
			}
			return .value
		}
		.content, .warn, .error {
			return .value
		}
	}
}

// completion_body_end_exclusive returns the offset just past the positions that
// count as inside a block body. Rule-like bodies record body_end at the closing
// brace, so the cursor directly before `}` is still inside. An unclosed block
// runs to the end of the source, even though the parser may have recorded the
// last statement as its body end.
fn completion_body_end_exclusive(st vcss.SourceStatement, src string) int {
	if st.kind == .if_branch {
		return if st.closed { st.body_end } else { src.len + 1 }
	}
	if st.body_end > 0 && st.body_end < src.len && src[st.body_end] == `}` {
		return st.body_end + 1
	}
	return src.len + 1
}

// completion_in_body reports whether offset is inside a block body. A body is
// only meaningful when the parser opened it.
fn completion_in_body(st vcss.SourceStatement, src string, offset int) bool {
	return st.body_start > 0 && st.body_end > st.body_start && offset >= st.body_start
		&& offset < completion_body_end_exclusive(st, src)
}

// completion_include_context classifies `@include`: the name is a mixin, the
// arguments are an expression and `using (...)` names are user-defined.
fn completion_include_context(st vcss.SourceStatement, offset int) CompletionContextKind {
	if offset <= st.name_end {
		return .include_name
	}
	if st.using_start >= 0 && offset >= st.using_start && offset <= st.using_end {
		return .none
	}
	if st.args_end > st.args_start && offset > st.args_start && offset <= st.args_end {
		return .value
	}
	return .include_name
}

// completion_mixin_context classifies `@mixin`: the name and parameter names
// are user-defined, a parameter default is an expression.
fn completion_mixin_context(st vcss.SourceStatement, src string, offset int) CompletionContextKind {
	if offset <= st.name_end {
		return .none
	}
	if st.args_end > st.args_start && offset > st.args_start && offset <= st.args_end {
		if completion_default_after_colon(src, st.args_start, offset) {
			return .value
		}
		return .none
	}
	return .none
}

// completion_default_after_colon reports whether the cursor is after the `:` of
// the current mixin parameter. Top-level commas separate parameters, and
// nested parentheses, strings and comments are skipped.
fn completion_default_after_colon(src string, start int, end int) bool {
	mut depth := 0
	mut colon := false
	mut i := start
	if i < end && src[i] == `(` {
		// The parameter list's own parentheses are not a nested group.
		i++
	}
	for i < end {
		c := src[i]
		if c == `"` || c == `'` {
			i = use_skip_string(src, i)
			continue
		}
		if c == `/` && i + 1 < end && src[i + 1] == `*` {
			i = use_skip_block_comment(src, i)
			continue
		}
		if c == `/` && i + 1 < end && src[i + 1] == `/` {
			break
		}
		if c == `(` || c == `[` || c == `{` {
			depth++
			i++
			continue
		}
		if c == `)` || c == `]` || c == `}` {
			if depth > 0 {
				depth--
			}
			i++
			continue
		}
		if depth == 0 && c == `,` {
			colon = false
		} else if depth == 0 && c == `:` {
			colon = true
		}
		i++
	}
	return colon
}

// completion_in_string reports whether the cursor is inside a quoted literal.
// Comments and raw literals are not strings: `$name` is literal there and `#{}`
// is not a substitution.
fn completion_in_string(doc Document, line int, character int) bool {
	src := if doc.parsed.norm.len > 0 { doc.parsed.norm } else { doc.text }
	return vcss.source_region_at(src, doc_offset(doc, line, character)) == .string
}

// CompletionContainer mirrors the compiler's ContainerKind for the block that
// encloses a completion position.
enum CompletionContainer {
	root
	rule
	mixin
	group
	keyframes
	other
}

// CompletionBlock describes the block around the cursor. Completion uses it to
// offer only the directives and declarations that can actually appear there.
struct CompletionBlock {
	// declarations is true when a CSS declaration may appear directly here.
	declarations bool
	// top_level is true at the module root, outside every block.
	top_level bool
	// in_mixin is true inside a mixin body, where `@content` is legal.
	in_mixin bool
}

fn completion_statement_is_block(kind vcss.SourceStatementKind) bool {
	return match kind {
		.rule, .at_rule, .mixin, .if_branch, .each, .include { true }
		else { false }
	}
}

// completion_block classifies the innermost block that contains the cursor by
// walking the statement parents. It follows the evaluator: declarations live in
// rule and mixin bodies and in non-group at-rules, while a group at-rule only
// accepts them below a rule ancestor.
fn completion_block(doc Document, line int, character int) CompletionBlock {
	mut offset := doc_offset(doc, line, character)
	if offset < 0 {
		// A client may put the cursor on the empty line after a trailing
		// newline; that position is the end of the document.
		if line == doc.lines.len && character == 0 {
			offset = doc.parsed.index.source_len
		} else {
			return CompletionBlock{ top_level: true }
		}
	}
	index := doc.parsed.index
	src := if doc.parsed.norm.len > 0 { doc.parsed.norm } else { doc.text }
	mut best := -1
	mut best_start := -1
	for i, st in index.statements {
		if !completion_statement_is_block(st.kind) || st.body_start <= 0 {
			continue
		}
		// An unclosed block runs to the end of the file, so the cursor at EOF is
		// still inside it even when the parser recorded the last statement as the
		// body end. The closing brace itself is part of the body position.
		body_end := completion_body_end_exclusive(st, src)
		if body_end <= st.body_start {
			continue
		}
		if offset < st.body_start || offset >= body_end {
			continue
		}
		if st.body_start > best_start {
			best_start = st.body_start
			best = i
		}
	}
	if best < 0 {
		return CompletionBlock{ top_level: true }
	}
	mut container := CompletionContainer.root
	mut container_found := false
	mut rule_depth := 0
	mut in_mixin := false
	mut has_enclosing := false
	mut idx := best
	for idx >= 0 && idx < index.statements.len {
		st := index.statements[idx]
		has_enclosing = true
		match st.kind {
			.rule {
				if !container_found {
					container = .rule
					container_found = true
				} else {
					rule_depth++
				}
			}
			.mixin {
				in_mixin = true
				if !container_found {
					container = .mixin
					container_found = true
				} else {
					rule_depth++
				}
			}
			.at_rule {
				if !container_found {
					name := st.name.trim_space().to_lower()
					container = if vcss.is_group_atrule(name) {
						CompletionContainer.group
					} else if name == 'keyframes' {
						CompletionContainer.keyframes
					} else {
						CompletionContainer.other
					}
					container_found = true
				}
			}
			else {}
		}
		if st.parent == idx {
			break
		}
		idx = st.parent
	}
	declarations := match container {
		.rule, .mixin, .other { true }
		.group { rule_depth > 0 }
		.keyframes, .root { false }
	}
	return CompletionBlock{
		declarations: declarations
		top_level:    !has_enclosing
		in_mixin:     in_mixin
	}
}
