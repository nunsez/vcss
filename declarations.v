module vcss

import encoding.utf8
import strings

// DeclarationKind identifies a navigable declaration in vcss source.
pub enum DeclarationKind {
	variable
	mixin
	parameter
	loop_variable
	content_parameter
}

// SourceDeclaration is a navigable declaration together with its lexical
// scope. It is intended for tooling such as the LSP.
pub struct SourceDeclaration {
pub:
	kind      DeclarationKind
	name      string
	span      Span
	name_span Span
	doc       string
	signature string
	scope     SourceScope
}

// SourceScope is the lexical range in which a declaration is visible.
// `depth` is 0 for top-level declarations and increases for nested blocks.
pub struct SourceScope {
pub:
	start Span
	end   Span
	depth int
}

// SourceUse is a parsed @use directive as seen by tooling.
pub struct SourceUse {
pub:
	path           string
	namespace      string
	span           Span
	end_span       Span
	path_span      Span
	namespace_span Span
}

// ReferenceKind identifies a renamable reference in vcss source.
pub enum ReferenceKind {
	variable
	mixin
	parameter
	config_key
	forward_member
}

// SourceReference is one occurrence of a symbol name, together with the
// lexical scope in which it appears. `name_span` is the identifier itself, so
// a rename replaces the name without touching `$`, `@include` or `ns.`.
pub struct SourceReference {
pub:
	kind           ReferenceKind
	name           string
	namespace      string
	name_span      Span
	namespace_span Span
	scope          SourceScope
	module_path    string
	owner          string
	is_var         bool
}

// SourceCssDeclaration is one emitted CSS declaration as seen by tooling.
pub struct SourceCssDeclaration {
pub:
	span               Span
	property           string
	value_span         Span
	value_end          Span
	value_text         string
	indent             string
	scope              SourceScope
	path               string
	descriptor_context bool
}

// SourceCssCustomReference is one `var(--name)` reference in a CSS value.
pub struct SourceCssCustomReference {
pub:
	name      string
	span      Span
	name_span Span
	scope     SourceScope
	path      string
}

// SourceCssCustomRegistration is one `@property --name { ... }` declaration.
pub struct SourceCssCustomRegistration {
pub:
	name      string
	span      Span
	name_span Span
	path      string
}

// SourceStatementKind identifies one parsed statement in a source file.
pub enum SourceStatementKind {
	comment
	rule
	at_rule
	declaration
	variable
	mixin
	include
	each
	if_branch
	content
	warn
	error
}

// SourceStatement is one parsed statement with the byte ranges completion and
// other tooling need to classify a cursor position. The parser records these
// while it parses, so they are exact even when the source is incomplete and
// contain syntax errors. Offsets are byte offsets; -1 means "not present".
pub struct SourceStatement {
pub mut:
	kind SourceStatementKind
	// start and end bound the whole statement; end is exclusive.
	start int
	end   int
	// closed is true when the parser saw the statement terminator (`;` or `}`).
	// An unclosed statement at the end of the file still owns the cursor.
	closed bool
	// header_start/header_end bound the part before the body: a rule or
	// at-rule prelude, a declaration property, a mixin/include name.
	header_start int
	header_end   int
	// body_start/body_end bound a block body or a declaration value.
	body_start int
	body_end   int
	// name_start/name_end bound the identifier that names the statement:
	// a mixin/include name, an @each variable or a variable declaration.
	name_start int
	name_end   int
	// args_start/args_end bound the parenthesised argument list of
	// @include/@mixin/@content.
	args_start int
	args_end   int
	// using_start/using_end bound an `@include ... using (...)` list.
	using_start int
	using_end   int
	// parent is the index of the enclosing statement in SourceIndex.statements,
	// or -1 for a top-level statement.
	parent int
	// name is the at-rule name without `@` or the declaration property.
	name string
}

// SourceIndex is the tooling index of one source file.
pub struct SourceIndex {
pub mut:
	declarations             []SourceDeclaration
	references               []SourceReference
	forwards                 []SourceForward
	uses                     []SourceUse
	css_decls                []SourceCssDeclaration
	css_custom_refs          []SourceCssCustomReference
	css_custom_registrations []SourceCssCustomRegistration
	statements               []SourceStatement
	// line_offsets are byte offsets of line starts, used for O(log n) spans.
	line_offsets []int
	// source_len is the length of the parsed source. A cursor at the end of an
	// unfinished statement sits exactly on its exclusive end.
	source_len int
}

// statement_at returns the innermost statement that contains offset. A cursor
// in a block body belongs to the block's statement; a cursor between
// statements belongs to their parent.
pub fn (index &SourceIndex) statement_at(offset int) ?SourceStatement {
	mut best := -1
	for i, st in index.statements {
		if st.start > offset {
			break
		}
		if offset > st.end || (offset == st.end && (st.closed || st.end != index.source_len)) {
			continue
		}
		if best < 0 || st.start >= index.statements[best].start {
			best = i
		}
	}
	if best < 0 {
		return none
	}
	return index.statements[best]
}

// assign_statement_parents sorts statements by position and fills `parent` from
// span containment. The parser records statements in post-order (children
// before parents), so the order is fixed here once per file.
fn assign_statement_parents(mut statements []SourceStatement) {
	statements.sort_with_compare(fn (a &SourceStatement, b &SourceStatement) int {
		if a.start != b.start {
			return if a.start < b.start { -1 } else { 1 }
		}
		if a.end != b.end {
			return if a.end > b.end { -1 } else { 1 }
		}
		return 0
	})
	mut stack := []int{}
	for i in 0 .. statements.len {
		st := statements[i]
		for stack.len > 0 && statements[stack[stack.len - 1]].end <= st.start {
			stack.pop()
		}
		statements[i].parent = if stack.len > 0 { stack[stack.len - 1] } else { -1 }
		stack << i
	}
}

enum ParseMode {
	root
	module
	raw
}

struct ParsedDocument {
	norm          string
	lines         []string
	pragma        Pragma
	warnings      []CompileWarning
	chunks        [][]Node
	errors        []CompileError
	line_comments []LineComment
	statements    []SourceStatement
}

// single_pass_parse_limit is the hybrid cut-off: ordinary files are lexed and
// parsed once, while very large files keep the chunked path to bound temporary
// token/parser memory. The AST is chunked after parsing either way.
const single_pass_parse_limit = 8 * 1024 * 1024

// parse_chunk_group keeps top-level nodes grouped after a single-pass parse.
// Chunking exists for emit/GC, not for re-lexing, so a group of statements is
// enough; one chunk per statement would trigger a full GC too often on large
// files.
const parse_chunk_group = 64

// parse_whole_items parses the normalized source in one pass. It uses the same
// chunk parser with a full-source chunk, so there is only one lexer/parser
// setup path to maintain.
fn parse_whole_items(norm string, filename string, lines []string, keep_line_comments bool, collect_statements bool) ChunkParse {
	return parse_chunk(SourceChunk{
		text:   norm
		offset: 0
		line:   1
		col:    1
	}, filename, lines, keep_line_comments, collect_statements)
}

// parse_document is the single parsing pipeline for entry files, modules and
// raw CSS. It applies the source-size and UTF-8 limits before any other work,
// parses header directives once, and returns every syntax error instead of
// stopping at the first chunk. Callers decide how to consume chunks or items.
fn parse_document(src string, filename string, mode ParseMode, keep_line_comments bool, collect_statements bool) ParsedDocument {
	if src.len > max_source_bytes {
		return ParsedDocument{
			errors: [CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
				category: .limit
				message:  'input is too large (max ${max_source_bytes} bytes)'
			}]
		}
	}
	norm := normalize_source(src)
	if !utf8.validate_str(norm) {
		return ParsedDocument{
			errors: [CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
				category: .lexical
				message:  'input is not valid UTF-8'
			}]
		}
	}
	lines := norm.split_into_lines()
	if mode == .raw {
		return ParsedDocument{
			norm:  norm
			lines: lines
		}
	}
	pragma, warnings := parse_pragma(norm, filename)
	mut chunks := [][]Node{}
	mut errors := []CompileError{}
	mut statements := []SourceStatement{}
	if norm.len <= single_pass_parse_limit {
		parsed := parse_whole_items(norm, filename, lines, keep_line_comments,
			collect_statements)
		items := parsed.items
		mut errs := parsed.errors.clone()
		line_comments := parsed.line_comments
		statements = parsed.statements
		if errs.len > max_errors {
			errs = errs[..max_errors]
			errs << CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
				category: .limit
				message:  'too many syntax errors (max ${max_errors}); parsing stopped'
			}
		}
		mut group := []Node{cap: parse_chunk_group}
		for item in items {
			group << item
			if group.len == parse_chunk_group {
				chunks << group
				group = []Node{cap: parse_chunk_group}
			}
		}
		if group.len > 0 {
			chunks << group
		}
		if errs.len > 0 {
			sort_errors(mut errs)
		}
		if collect_statements {
			assign_statement_parents(mut statements)
		}
		return ParsedDocument{
			norm:          norm
			lines:         lines
			pragma:        pragma
			warnings:      warnings
			chunks:        chunks
			errors:        errs
			line_comments: line_comments
			statements:    statements
		}
	}
	mut line_comments := []LineComment{}
	mut batch := []SourceChunk{}
	for chunk in split_top_level_chunks(norm) {
		if chunk.text.trim_space() == '' {
			continue
		}
		batch << chunk
		if batch.len < parse_chunk_group {
			continue
		}
		parsed := parse_chunk_batch(batch, norm, filename, lines, keep_line_comments,
			collect_statements)
		errors << parsed.errors
		chunks << parsed.items
		line_comments << parsed.line_comments
		statements << parsed.statements
		batch.clear()
		if errors.len >= max_errors {
			errors = errors[..max_errors]
			errors << CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
				category: .limit
				message:  'too many syntax errors (max ${max_errors}); parsing stopped'
			}
			break
		}
	}
	if batch.len > 0 && errors.len < max_errors {
		parsed := parse_chunk_batch(batch, norm, filename, lines, keep_line_comments,
			collect_statements)
		errors << parsed.errors
		chunks << parsed.items
		line_comments << parsed.line_comments
		statements << parsed.statements
	}
	if errors.len > 0 {
		sort_errors(mut errors)
	}
	if collect_statements {
		assign_statement_parents(mut statements)
	}
	return ParsedDocument{
		norm:          norm
		lines:         lines
		pragma:        pragma
		warnings:      warnings
		chunks:        chunks
		errors:        errors
		line_comments: line_comments
		statements:    statements
	}
}

// parse_source parses src once and builds the tooling index. Syntax errors are
// collected across all top-level chunks; valid chunks remain available for
// compile_parsed_result/check_parsed.
pub fn parse_source(src string, filename string) ParsedSource {
	return parse_source_impl(src, filename, true)
}

// parse_source_compile parses src for compilation and skips the tooling index.
fn parse_source_compile(src string, filename string) ParsedSource {
	return parse_source_impl(src, filename, false)
}

fn parse_source_impl(src string, filename string, build_index bool) ParsedSource {
	// The tooling index needs line comments for doc-comment hover; compilation
	// does not, so build_index also selects the lexer mode.
	keep_line_comments := build_index
	doc := parse_document(src, filename, .root, keep_line_comments, build_index)
	mut out := SourceIndex{}
	mut offsets := []int{}
	mut root := SourceScope{}
	if build_index {
		out.statements = doc.statements
		out.source_len = doc.norm.len
		offsets = []int{len: doc.lines.len}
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
		root = SourceScope{
			start: Span{
				offset: 0
				line:   1
				col:    1
			}
			end:   root_end
			depth: 0
		}
		// Index the whole top-level stream at once so a declaration and the
		// `//` documentation above it are handled even when they land in
		// different parse chunks.
		mut items := []Node{}
		for chunk in doc.chunks {
			items << chunk
		}
		line_docs := line_doc_map(doc.lines, doc.line_comments)
		collect_source_index(items, root, filename, doc.lines, offsets, line_docs,
			false, mut out)
		out.line_offsets = offsets
	}
	return ParsedSource{
		filename: filename
		index:    out
		errors:   doc.errors
		warnings: doc.warnings
		pragma:   doc.pragma
		norm:     doc.norm
		lines:    doc.lines
		chunks:   doc.chunks
	}
}

// source_index parses src once and returns its declarations, @forward and @use
// directives. Doc comments are the `//` lines directly above a declaration; a
// blank line, code or a `/* ... */` comment breaks the association.
pub fn source_index(src string, filename string) SourceIndex {
	return parse_source(src, filename).index
}

// source_declarations returns the navigable declarations of src.
pub fn source_declarations(src string, filename string) []SourceDeclaration {
	return source_index(src, filename).declarations
}

fn make_source_use(node UseDir) SourceUse {
	return SourceUse{
		path:           node.path
		namespace:      use_namespace(node.path, node.namespace)
		span:           node.span
		end_span:       node.end_span
		path_span:      node.path_span
		namespace_span: node.namespace_span
	}
}

fn make_source_forward(node ForwardDir) SourceForward {
	mut show := []SourceForwardName{}
	mut hide := []SourceForwardName{}
	for name in node.show {
		show << SourceForwardName{
			name:   name.name
			is_var: name.is_var
		}
	}
	for name in node.hide {
		hide << SourceForwardName{
			name:   name.name
			is_var: name.is_var
		}
	}
	return SourceForward{
		span:     node.span
		end_span: node.end_span
		path:     node.path
		prefix:   node.prefix
		show:     show
		hide:     hide
	}
}

struct SourceDirectives {
mut:
	uses     []SourceUse
	forwards []SourceForward
}

// source_directives parses a file only far enough to collect its top-level
// @use/@forward edges. Dependency discovery does not need declarations, scopes
// or doc comments, so it must not pay for the full tooling index.
fn source_directives(src string, filename string) SourceDirectives {
	doc := parse_document(src, filename, .root, false, false)
	mut out := SourceDirectives{}
	for items in doc.chunks {
		for node in items {
			match node {
				UseDir { out.uses << make_source_use(node) }
				ForwardDir { out.forwards << make_source_forward(node) }
				else {}
			}
		}
	}
	return out
}

// span_at_offset converts a byte offset into a 1-based line and rune column
// using precomputed line starts.
pub fn span_at_offset(offsets []int, lines []string, offset int) Span {
	mut line := 1
	mut lo := 0
	mut hi := offsets.len - 1
	for lo <= hi {
		mid := lo + (hi - lo) / 2
		if offsets[mid] <= offset {
			line = mid + 1
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	if line < 1 || line > lines.len {
		return Span{
			offset: offset
			line:   line
			col:    1
		}
	}
	start := offsets[line - 1]
	if offset < start {
		return Span{
			offset: offset
			line:   line
			col:    1
		}
	}
	mut end := offset - start
	if end < 0 {
		end = 0
	}
	if end > lines[line - 1].len {
		end = lines[line - 1].len
	}
	mut col := 1
	line_text := lines[line - 1]
	for i in 0 .. end {
		if line_text[i] & 0xC0 != 0x80 {
			col++
		}
	}
	return Span{
		offset: offset
		line:   line
		col:    col
	}
}

fn line_indent(line string) string {
	mut i := 0
	for i < line.len && (line[i] == ` ` || line[i] == `\t`) {
		i++
	}
	return line[..i]
}

fn make_css_declaration(node Declaration, scope SourceScope, filename string, lines []string, offsets []int, descriptor_context bool) SourceCssDeclaration {
	indent := if node.span.line >= 1 && node.span.line <= lines.len {
		line_indent(lines[node.span.line - 1])
	} else {
		''
	}
	property := fragment_text_strip_first(node.prelude)
	if fragment_empty(node.value) {
		return SourceCssDeclaration{
			span:               node.span
			property:           property
			indent:             indent
			scope:              scope
			path:               filename
			descriptor_context: descriptor_context
		}
	}
	first := fragment_first_span(node.value) or { node.span }
	end_offset := fragment_last_end_offset(node.value)
	return SourceCssDeclaration{
		span:               node.span
		property:           property
		value_span:         first
		value_end:          span_at_offset(offsets, lines, end_offset)
		value_text:         fragment_text_strip_first(node.value)
		indent:             indent
		scope:              scope
		path:               filename
		descriptor_context: descriptor_context
	}
}

fn skip_css_custom_string(s string, start int) int {
	quote := s[start]
	mut i := start + 1
	for i < s.len {
		if s[i] == `\\` {
			i += 2
			continue
		}
		if s[i] == quote {
			return i + 1
		}
		i++
	}
	return s.len
}

fn collect_css_custom_registration(prelude CssFragment, filename string, lines []string, offsets []int, mut out SourceIndex) {
	text := fragment_text_strip_first(prelude)
	if text == '' {
		return
	}
	first := fragment_first_span(prelude) or { return }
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

fn collect_css_custom_refs(decl SourceCssDeclaration, filename string, lines []string, offsets []int, mut out SourceIndex) {
	value := decl.value_text
	if value == '' || decl.value_span.offset <= 0 {
		return
	}
	mut i := 0
	for i < value.len {
		if value[i] == `"` || value[i] == `'` {
			i = skip_css_custom_string(value, i)
			continue
		}
		if value[i] == `/` && i + 1 < value.len && value[i + 1] == `*` {
			i += 2
			for i + 1 < value.len && !(value[i] == `*` && value[i + 1] == `/`) {
				i++
			}
			i += 2
			continue
		}
		if value[i] == `/` && i + 1 < value.len && value[i + 1] == `/` {
			for i < value.len && value[i] != `\n` {
				i++
			}
			continue
		}
		if !is_css_ident_start(rune(value[i])) {
			i++
			continue
		}
		start := i
		i++
		for i < value.len && is_css_ident_char(rune(value[i])) {
			i++
		}
		name := value[start..i]
		if name.to_lower() != 'var' {
			continue
		}
		mut j := i
		for j < value.len && (value[j] == ` ` || value[j] == `\t` || value[j] == `\n` || value[j] == `\r`) {
			j++
		}
		if j >= value.len || value[j] != `(` {
			continue
		}
		j++
		for j < value.len && (value[j] == ` ` || value[j] == `\t` || value[j] == `\n` || value[j] == `\r`) {
			j++
		}
		if j + 1 >= value.len || value[j] != `-` || value[j + 1] != `-` {
			continue
		}
		name_start := j
		j += 2
		for j < value.len && is_css_ident_char(rune(value[j])) {
			j++
		}
		custom_name := value[name_start..j]
		if custom_name.len <= 2 {
			continue
		}
		name_span := span_at_offset(offsets, lines, decl.value_span.offset + name_start)
		out.css_custom_refs << SourceCssCustomReference{
			name:      custom_name
			span:      name_span
			name_span: name_span
			scope:     decl.scope
			path:      filename
		}
	}
}

fn is_vendor_prefixed_property(name string) bool {
	return name.starts_with('-webkit-') || name.starts_with('-moz-') || name.starts_with('-ms-')
		|| name.starts_with('-o-')
}

// css_property_is_static_name reports whether a declaration name is a literal
// CSS property that can be looked up in cssdata. Interpolated, custom and
// vendor-prefixed names are intentionally skipped.
pub fn css_property_is_static_name(name string) bool {
	if name == '' || name.starts_with('--') || is_vendor_prefixed_property(name) {
		return false
	}
	if name.contains('$') || name.contains('#') || name.contains('{') || name.contains('}') {
		return false
	}
	for r in name.runes() {
		if r == ` ` || r == `\t` || r == `\n` || r == `\r` {
			return false
		}
	}
	return true
}

// is_vcss_at_rule reports whether name is a language directive rather than a
// CSS at-rule. Lint must not look these names up in the CSS database.
pub fn is_vcss_at_rule(name string) bool {
	return name.trim_space().to_lower() in ['use', 'forward', 'mixin', 'include', 'content', 'function',
		'return', 'extend', 'error', 'warn', 'debug', 'at-root', 'if', 'else', 'each', 'for', 'while']
}

// at_rule_has_descriptors reports whether the at-rule body uses descriptors
// rather than CSS properties. Lint and LSP must not look these names up in the
// property database.
pub fn at_rule_has_descriptors(name string) bool {
	return name.trim_space().to_lower() in ['font-face', 'font-palette-values', 'counter-style',
		'property', 'page', 'viewport', 'color-profile', 'position-try', 'view-transition',
		'font-feature-values', 'swash', 'ornaments', 'annotation', 'stylistic', 'styleset',
		'character-variant']
}

fn collect_source_index(nodes []Node, scope SourceScope, filename string, lines []string, offsets []int, line_docs map[int]string, descriptor_context bool, mut out SourceIndex) {
	for node in nodes {
		match node {
			CommentNode {}
			VarDecl {
				if node.is_assignment {
					add_reference(mut out, .variable, node.name, node.name_span, '', Span{},
						scope)
				} else {
					doc := line_doc_comment(line_docs, node.span.line)
					out.declarations << make_source_declaration(.variable, node.name,
						node.span, node.name_span, doc, lines, scope)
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
				collect_source_index(node.body, mixin_scope, filename, lines, offsets,
					line_docs, descriptor_context, mut out)
			}
			Rule {
				collect_fragment_refs(node.prelude, scope, filename, lines, mut out)
				if node.body_start.line > 0 {
					body_scope := SourceScope{
						start: node.body_start
						end:   scope_end(node.end_span, scope)
						depth: scope.depth + 1
					}
					collect_source_index(node.body, body_scope, filename, lines, offsets,
						line_docs, descriptor_context, mut out)
				}
			}
			AtRule {
				collect_fragment_refs(node.prelude, scope, filename, lines, mut out)
				if node.name.trim_space().to_lower() == 'property' {
					collect_css_custom_registration(node.prelude, filename, lines, offsets,
						mut out)
				}
				if node.has_body && node.body_start.line > 0 {
					body_scope := SourceScope{
						start: node.body_start
						end:   scope_end(node.end_span, scope)
						depth: scope.depth + 1
					}
					child_descriptor := descriptor_context
						|| at_rule_has_descriptors(node.name)
					collect_source_index(node.body, body_scope, filename, lines, offsets,
						line_docs, child_descriptor, mut out)
				}
			}
			Declaration {
				collect_fragment_refs(node.prelude, scope, filename, lines, mut out)
				collect_fragment_refs(node.value, scope, filename, lines, mut out)
				decl := make_css_declaration(node, scope, filename, lines, offsets,
					descriptor_context)
				out.css_decls << decl
				collect_css_custom_refs(decl, filename, lines, offsets, mut out)
			}
			IfDir {
				for branch in node.branches {
					if cond := branch.cond {
						collect_condition_refs(cond, scope, mut out)
					}
					if branch.body_start.line > 0 {
						branch_scope := SourceScope{
							start: branch.body_start
							end:   scope_end(branch.end_span, scope)
							depth: scope.depth + 1
						}
						collect_source_index(branch.body, branch_scope,
							filename, lines, offsets, line_docs, descriptor_context, mut out)
					} else {
						collect_source_index(branch.body, scope, filename, lines,
							offsets, line_docs, descriptor_context, mut out)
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
					collect_source_index(node.body, each_scope, filename, lines, offsets,
						line_docs, descriptor_context, mut out)
				} else {
					collect_source_index(node.body, scope, filename, lines, offsets,
						line_docs, descriptor_context, mut out)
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
							add_parameter_reference(mut out, name, node.arg_spans[i],
								node.name, node.namespace, node.namespace_span, scope)
						}
					}
				}
				if node.has_content && node.content_start.line > 0 {
					content_scope := SourceScope{
						start: node.content_start
						end:   scope_end(node.content_end, scope)
						depth: scope.depth + 1
					}
					for i, name in node.using {
						if i < node.using_dollar_spans.len && i < node.using_spans.len {
							out.declarations << make_content_parameter(name, node.using_dollar_spans[i],
								node.using_spans[i], content_scope)
						}
					}
					collect_source_index(node.content, content_scope, filename, lines, offsets,
						line_docs, descriptor_context, mut out)
				} else {
					collect_source_index(node.content, scope, filename, lines, offsets,
						line_docs, descriptor_context, mut out)
				}
			}
			ContentDir {
				for arg in node.args {
					collect_expr_refs(arg, scope, mut out)
				}
			}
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
				for name in node.show {
					add_forward_member(mut out, name, node.path, scope)
				}
				for name in node.hide {
					add_forward_member(mut out, name, node.path, scope)
				}
				for entry in node.config {
					collect_expr_refs(entry.value, scope, mut out)
					add_config_key(mut out, entry, node.path, scope)
				}
			}
		}
	}
}

fn use_namespace(path string, explicit string) string {
	if explicit != '' {
		return explicit
	}
	return module_default_namespace(path)
}

fn scope_end(end_span Span, parent SourceScope) Span {
	if end_span.line > 0 {
		return end_span
	}
	return parent.end
}

// line_doc_map keeps the full-line `//` comments that can document a
// declaration, keyed by their 1-based line. Trailing comments and `@vcss`
// pragmas are not documentation.
fn line_doc_map(lines []string, comments []LineComment) map[int]string {
	mut out := map[int]string{}
	for c in comments {
		if c.line < 1 || c.line > lines.len {
			continue
		}
		line := lines[c.line - 1]
		if line.trim_left(' \t') != c.text {
			continue
		}
		body := c.text[2..].trim_space()
		if body.starts_with(pragma_marker) {
			continue
		}
		out[c.line] = body
	}
	return out
}

// line_doc_comment returns the contiguous `//` block directly above decl_line.
// A blank line, code or a `/* ... */` comment breaks the association.
fn line_doc_comment(line_docs map[int]string, decl_line int) string {
	mut parts := []string{}
	mut ln := decl_line - 1
	for ln >= 1 {
		if ln !in line_docs {
			break
		}
		parts << line_docs[ln]
		ln--
	}
	parts = parts.reverse()
	mut start := 0
	mut end := parts.len
	for start < end && parts[start] == '' {
		start++
	}
	for end > start && parts[end - 1] == '' {
		end--
	}
	return parts[start..end].join('\n')
}

fn make_source_declaration(kind DeclarationKind, name string, span Span, name_span Span, doc string, lines []string, scope SourceScope) SourceDeclaration {
	return SourceDeclaration{
		kind:      kind
		name:      name
		span:      span
		name_span: name_span
		doc:       doc
		signature: source_signature(kind, span.line, lines)
		scope:     scope
	}
}

fn make_parameter_declaration(param MixinParam, scope SourceScope, lines []string) SourceDeclaration {
	return SourceDeclaration{
		kind:      .parameter
		name:      param.name
		span:      param.dollar_span
		name_span: param.span
		signature: parameter_signature(param.dollar_span, lines)
		scope:     scope
	}
}

fn make_loop_declaration(name string, dollar_span Span, name_span Span, scope SourceScope) SourceDeclaration {
	return SourceDeclaration{
		kind:      .loop_variable
		name:      name
		span:      dollar_span
		name_span: name_span
		signature: '$' + name
		scope:     scope
	}
}

fn make_content_parameter(name string, dollar_span Span, name_span Span, scope SourceScope) SourceDeclaration {
	return SourceDeclaration{
		kind:      .content_parameter
		name:      name
		span:      dollar_span
		name_span: name_span
		signature: '$' + name
		scope:     scope
	}
}

fn add_reference(mut out SourceIndex, kind ReferenceKind, name string, name_span Span, namespace string, namespace_span Span, scope SourceScope) {
	if name == '' || name_span.line == 0 {
		return
	}
	out.references << SourceReference{
		kind:           kind
		name:           name
		namespace:      namespace
		name_span:      name_span
		namespace_span: namespace_span
		scope:          scope
	}
}

fn add_parameter_reference(mut out SourceIndex, name string, name_span Span, owner string, namespace string, namespace_span Span, scope SourceScope) {
	if name == '' || name_span.line == 0 || owner == '' {
		return
	}
	out.references << SourceReference{
		kind:           .parameter
		name:           name
		namespace:      namespace
		name_span:      name_span
		namespace_span: namespace_span
		scope:          scope
		owner:          owner
	}
}

fn add_config_key(mut out SourceIndex, entry ConfigEntry, module_path string, scope SourceScope) {
	if entry.name == '' || entry.name_span.line == 0 {
		return
	}
	out.references << SourceReference{
		kind:        .config_key
		name:        entry.name
		name_span:   entry.name_span
		scope:       scope
		module_path: module_path
		is_var:      true
	}
}

fn add_forward_member(mut out SourceIndex, name ForwardName, module_path string, scope SourceScope) {
	if name.name == '' || name.name_span.line == 0 {
		return
	}
	out.references << SourceReference{
		kind:        .forward_member
		name:        name.name
		name_span:   name.name_span
		scope:       scope
		module_path: module_path
		is_var:      name.is_var
	}
}

fn collect_seg_refs(segs []StringSeg, scope SourceScope, mut out SourceIndex) {
	for seg in segs {
		match seg {
			StrExpr { collect_expr_refs(seg.expr, scope, mut out) }
			StrText {}
		}
	}
}

fn collect_condition_refs(c Condition, scope SourceScope, mut out SourceIndex) {
	match c {
		CmpCond {
			collect_expr_refs(c.left, scope, mut out)
			collect_expr_refs(c.right, scope, mut out)
		}
		AndCond {
			for item in c.items {
				collect_condition_refs(item, scope, mut out)
			}
		}
		OrCond {
			for item in c.items {
				collect_condition_refs(item, scope, mut out)
			}
		}
		NotCond {
			for item in c.inner {
				collect_condition_refs(item, scope, mut out)
			}
		}
		InvalidCond {}
	}
}

fn collect_expr_refs(e Expr, scope SourceScope, mut out SourceIndex) {
	match e {
		RefExpr {
			add_reference(mut out, .variable, e.name, e.name_span, e.namespace, e.namespace_span,
				scope)
			for item in e.index {
				collect_expr_refs(item, scope, mut out)
			}
			for item in e.slice {
				collect_expr_refs(item, scope, mut out)
			}
		}
		StringLit {
			collect_seg_refs(e.segments, scope, mut out)
		}
		RawLit {
			collect_seg_refs(e.segments, scope, mut out)
		}
		ListVal {
			for item in e.items {
				collect_expr_refs(item, scope, mut out)
			}
		}
		MapVal {
			for entry in e.entries {
				collect_expr_refs(entry.key, scope, mut out)
				collect_expr_refs(entry.value, scope, mut out)
			}
		}
		CallExpr {
			for arg in e.args {
				collect_expr_refs(arg, scope, mut out)
			}
		}
		RangeVal {
			match e.start {
				RefExpr {
					collect_expr_refs(Expr(e.start), scope, mut out)
				}
				else {}
			}
			match e.end {
				RefExpr {
					collect_expr_refs(Expr(e.end), scope, mut out)
				}
				else {}
			}
		}
		ArithExpr {
			for term in e.terms {
				collect_expr_refs(term, scope, mut out)
			}
		}
		CssTextVal {
			collect_fragment_refs(e.fragment, scope, '', []string{}, mut out)
		}
		else {}
	}
}

fn collect_fragment_node_refs(tree &CssTree, id i32, scope SourceScope, filename string, lines []string, mut out SourceIndex) {
	n := tree.node(id)
	match n.kind {
		.lang_ref {
			if n.bridge >= 0 && int(n.bridge) < tree.bridges.len {
				b := tree.bridges[int(n.bridge)]
				add_reference(mut out, .variable, b.name, b.name_span, b.namespace,
					b.namespace_span, scope)
			}
		}
		.lang_interp {
			if n.bridge >= 0 && int(n.bridge) < tree.bridges.len {
				b := tree.bridges[int(n.bridge)]
				e, _ := parse_expr_source(b.token.inner(), b.token.inner_span(), filename, lines)
				collect_expr_refs(e, scope, mut out)
			}
		}
		.preserved_token {
			t := n.as_token(tree)
			if t.kind == .url || t.kind == .str_lit || t.kind == .raw_lit {
				if has_unescaped_interp(t.inner()) {
					segs, _ := split_segments_source(t.inner(), t.inner_span(), filename, lines)
					collect_seg_refs(segs, scope, mut out)
				}
			}
		}
		.function, .simple_block {
			if n.children_count > 0 && n.children_start >= 0 {
				start := int(n.children_start)
				end := start + int(n.children_count)
				for i in start .. end {
					if i >= tree.children.len {
						break
					}
					collect_fragment_node_refs(tree, tree.children[i], scope, filename,
						lines, mut out)
				}
			}
		}
	}
}

fn collect_fragment_refs(f CssFragment, scope SourceScope, filename string, lines []string, mut out SourceIndex) {
	if f.tree.root_count <= 0 || f.tree.root_start < 0 {
		return
	}
	start := int(f.tree.root_start)
	end := start + int(f.tree.root_count)
	for i in start .. end {
		if i >= f.tree.children.len {
			break
		}
		collect_fragment_node_refs(&f.tree, f.tree.children[i], scope, filename, lines, mut out)
	}
}

fn parameter_signature(start Span, lines []string) string {
	if start.line < 1 || start.line > lines.len {
		return ''
	}
	mut out := strings.Builder{}
	mut depth := 0
	mut quote := u8(0)
	for i := start.line - 1; i < lines.len && i < start.line + 3; i++ {
		runes := lines[i].runes()
		mut j := if i == start.line - 1 { start.col - 1 } else { 0 }
		if j < 0 {
			j = 0
		}
		if j > runes.len {
			j = runes.len
		}
		for j < runes.len {
			c := runes[j]
			if quote != 0 {
				out.write_rune(c)
				if c == `\\` && j + 1 < runes.len {
					j++
					out.write_rune(runes[j])
				} else if c == rune(quote) {
					quote = 0
				}
				j++
				continue
			}
			if c == `"` || c == `'` {
				quote = u8(c)
			} else if c == `(` || c == `[` || c == `{` {
				depth++
			} else if c == `)` {
				if depth == 0 {
					return out.str().trim_space()
				}
				depth--
			} else if c == `]` || c == `}` {
				if depth > 0 {
					depth--
				}
			} else if c == `,` && depth == 0 {
				return out.str().trim_space()
			}
			out.write_rune(c)
			j++
		}
		out.write_u8(` `)
	}
	return out.str().trim_space()
}

fn span_cmp(a Span, b Span) int {
	if a.line != b.line {
		return a.line - b.line
	}
	return a.col - b.col
}

// find_export_declaration returns a top-level variable or mixin declaration.
pub fn find_export_declaration(decls []SourceDeclaration, kind DeclarationKind, name string) ?SourceDeclaration {
	for d in decls {
		if d.kind == kind && d.name == name && d.scope.depth == 0 {
			return d
		}
	}
	return none
}

// find_variable_at returns the variable, mixin parameter, @each variable or
// content parameter visible at `at` (1-based line and column).
pub fn find_variable_at(decls []SourceDeclaration, name string, at Span) ?SourceDeclaration {
	mut best := SourceDeclaration{}
	mut found := false
	for d in decls {
		if d.kind != .variable && d.kind != .parameter && d.kind != .loop_variable
			&& d.kind != .content_parameter {
			continue
		}
		if d.name != name {
			continue
		}
		on_declaration := at.line == d.span.line && at.line == d.name_span.line
			&& at.col >= d.span.col && at.col < d.name_span.col + d.name.runes().len
		if !on_declaration {
			if span_cmp(at, d.scope.start) < 0 || span_cmp(at, d.scope.end) > 0 {
				continue
			}
		}
		if span_cmp(d.span, at) > 0 {
			continue
		}
		if !found || d.scope.depth > best.scope.depth
			|| (d.scope.depth == best.scope.depth && span_cmp(d.span, best.span) > 0) {
			best = d
			found = true
		}
	}
	if found {
		return best
	}
	return none
}

fn source_signature(kind DeclarationKind, start_line int, lines []string) string {
	if start_line < 1 || start_line > lines.len {
		return ''
	}
	mut parts := []string{}
	mut i := start_line - 1
	mut budget := 4
	for i < lines.len && budget > 0 {
		mut l := lines[i].trim_space()
		mut stop := false
		if idx := signature_terminator(l, kind) {
			if kind == .mixin {
				l = l[..idx].trim_space()
			} else {
				l = l[..idx + 1].trim_space()
			}
			stop = true
		}
		if l != '' {
			parts << l
		}
		if stop {
			break
		}
		i++
		budget--
	}
	return parts.join(' ')
}

fn signature_terminator(line string, kind DeclarationKind) ?int {
	terminator := if kind == .mixin { u8(`{`) } else { u8(`;`) }
	mut quote := u8(0)
	mut parens := 0
	mut i := 0
	for i < line.len {
		c := line[i]
		if quote != 0 {
			if c == `\\` {
				i += 2
				continue
			}
			if c == quote {
				quote = 0
			}
			i++
			continue
		}
		if c == `"` || c == `'` {
			quote = c
			i++
			continue
		}
		if c == `/` && i + 1 < line.len && line[i + 1] == `*` {
			i += 2
			for i + 1 < line.len && !(line[i] == `*` && line[i + 1] == `/`) {
				i++
			}
			i += 2
			continue
		}
		if c == `(` {
			parens++
		} else if c == `)` && parens > 0 {
			parens--
		} else if c == terminator && parens == 0 {
			return i
		}
		i++
	}
	return none
}

// SourceForwardName is one `show`/`hide` member with its kind. Keeping the
// kind lets tooling distinguish `$brand` from `brand` in a forward chain.
pub struct SourceForwardName {
pub:
	name   string
	is_var bool
}

// SourceForward is a `@forward` directive as seen by tooling.
pub struct SourceForward {
pub:
	span     Span
	end_span Span
	path     string
	prefix   string
	show     []SourceForwardName
	hide     []SourceForwardName
}

// source_forwards returns the `@forward` directives of src.
pub fn source_forwards(src string, filename string) []SourceForward {
	return source_index(src, filename).forwards
}

const max_source_forward_depth = 32

// ResolvedDeclaration is a declaration together with the file that owns it.
pub struct ResolvedDeclaration {
pub:
	path string
	decl SourceDeclaration
}

// resolve_module_member finds a public variable or mixin through @forward
// chains. `name` is the exposed name; prefixes are stripped on the way down.
pub fn resolve_module_member(path string, name string, kind DeclarationKind, mut comp Compiler) ?ResolvedDeclaration {
	mut visited := map[string]bool{}
	return resolve_module_member_inner(path, name, kind, mut comp, mut visited, 0)
}

fn resolve_module_member_inner(path string, name string, kind DeclarationKind, mut comp Compiler, mut visited map[string]bool, depth int) ?ResolvedDeclaration {
	if depth > max_source_forward_depth {
		return none
	}
	key := normalize_path(path, comp.fs.is_virtual())
	if key in visited {
		return none
	}
	visited[key] = true
	defer {
		visited.delete(key)
	}
	module := comp.source_index_file(path) or { return none }
	if d := find_export_declaration(module.declarations, kind, name) {
		return ResolvedDeclaration{
			path: path
			decl: d
		}
	}
	want_var := kind == .variable
	for fwd in module.forwards {
		mut member := name
		if fwd.prefix != '' {
			if !member.starts_with(fwd.prefix) {
				continue
			}
			member = member[fwd.prefix.len..]
		}
		if fwd.show.len > 0 {
			mut keep := false
			for item in fwd.show {
				if item.name == member && item.is_var == want_var {
					keep = true
					break
				}
			}
			if !keep {
				continue
			}
		}
		mut hidden := false
		for item in fwd.hide {
			if item.name == member && item.is_var == want_var {
				hidden = true
				break
			}
		}
		if hidden {
			continue
		}
		next := resolve_module_path(path, fwd.path, virtual: comp.fs.is_virtual())
		if next == '' || next.starts_with('vcss:') {
			continue
		}
		if res := resolve_module_member_inner(next, member, kind, mut comp, mut visited, depth + 1) {
			return res
		}
	}
	return none
}
