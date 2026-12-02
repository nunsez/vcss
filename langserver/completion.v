module langserver

import cssdata
import json2
import os
import strings
import vcss

fn span_in_scope(span vcss.Span, scope vcss.SourceScope) bool {
	if scope.depth == 0 {
		return true
	}
	if span.line < scope.start.line || span.line > scope.end.line {
		return false
	}
	if span.line == scope.start.line && span.col < scope.start.col {
		return false
	}
	if span.line == scope.end.line && span.col > scope.end.col {
		return false
	}
	return true
}

fn completion_payload(doc Document, uri string, line int, character int, mut comp vcss.Compiler, mut export_cache map[string]LspExportEntry, roots []string, snippets bool) string {
	return completion_payload_cached(doc, uri, line, character, mut comp, mut export_cache,
		roots, snippets, unsafe { nil })
}

fn completion_payload_cached(doc Document, uri string, line int, character int, mut comp vcss.Compiler, mut export_cache map[string]LspExportEntry, roots []string, snippets bool, cache &vcss.WorkspaceCache) string {
	line_text := if line >= 0 && line < doc.lines.len { doc.lines[line] } else { '' }
	prefix := line_text[..byte_index_for_rune_col(line_text, character)]
	if comment := line_comment_before(doc, line, character) {
		return json2.encode(completion_pragma_items(doc, line, character, comment))
	}
	use_path := use_path_context(prefix)
	if completion_use_keyword_in_code(doc, line, character) {
		if use_path.found {
			return json2.encode(completion_use_path_items(doc, uri, line, character, use_path, roots))
		}
		if with := use_with_context(prefix) {
			at := vcss.Span{
				line: line + 1
				col:  character + 1
			}
			token_start := if with.close >= 0 {
				start := last_config_token_start(line_text, with.open + 1, with.close)
				if start >= 0 { start } else { with.close }
			} else {
				completion_token_start(prefix)
			}
			end_byte := if with.close >= 0 {
				with.close
			} else {
				byte_index_for_rune_col(line_text, character)
			}
			mut items := []json2.Any{}
			for item in completion_config_keys(doc, uri, at, mut comp, mut export_cache) {
				items << completion_item_range(doc, line, token_start, end_byte, any_map(item))
			}
			return json2.encode(items)
		}
		if clause := use_clause_statement(prefix) {
			return json2.encode(completion_use_clause_items(doc, line, character, clause))
		}
	}
	if !position_is_code(doc, line, character) {
		if completion_in_string(doc, line, character) {
			return json2.encode(completion_string_items(snippets))
		}
		return '[]'
	}
	fcall := function_call_at(doc, line, character) or { IncludeCall{} }
	include_call := include_call_at(doc, line, character) or { IncludeCall{} }
	same_call := fcall.name == include_call.name && fcall.namespace == include_call.namespace
	if include_call.name != '' && (fcall.namespace == '' || same_call) {
		token_start := completion_token_start(prefix)
		typed := prefix[token_start..]
		if typed == '' || typed.starts_with('$') {
			if sig := mixin_signature(doc, uri, include_call, mut comp) {
				params := signature_params(sig)
				if params.len > 0 {
					mut items := []json2.Any{cap: params.len}
					for param in params {
						name := param.all_before(':').trim_space().trim_left('$')
						if name == '' {
							continue
						}
						label := '$' + name
						items << completion_item(doc, line, character, token_start, map[string]json2.Any{
							'label':      label
							'kind':       6
							'detail':     'vcss mixin parameter'
							'insertText': label + ': '
							'sortText':   completion_sort_text(.variable, label)
						})
					}
					if items.len > 0 {
						return json2.encode(items)
					}
				}
			}
		}
	}
	// A directive, variable or namespace is being typed: the completion must
	// replace that token instead of appending to it, otherwise `@` + `@use`
	// becomes `@@use`.
	token_start := completion_token_start(prefix)
	// Inside a qualified reference (`tokens.`, `tokens.$br`) only the members of
	// that module are meaningful: directives, local variables and other
	// namespaces would just push them down the list.
	if ns := namespace_context(prefix) {
		ns_start := completion_namespace_start(prefix, token_start)
		// `@include ns.` only accepts mixins; a value accepts variables and
		// functions as well.
		mode := if completion_include_start(prefix, ns_start) < ns_start {
			NamespaceItemMode.mixin
		} else {
			NamespaceItemMode.all
		}
		if module_items := completion_module_member_items(doc, uri, line, character, ns,
			prefix, token_start, mode, mut comp, mut export_cache, snippets)
		{
			return json2.encode(module_items)
		}
	}
	ctx := completion_context(doc, line, character, prefix)
	if at_rule_body_context(doc, line, character) != none {
		typed := prefix[token_start..]
		if !prefix.contains(':') && !typed.starts_with('$') && !typed.starts_with('@') {
			if descriptors := completion_at_rule_descriptor_items(doc, line, character,
				token_start) {
				mut items := descriptors.clone()
				items << completion_local_variable_items(doc, line, character, token_start)
				return json2.encode(items)
			}
		}
	}
	match ctx {
		.directive {
			block := completion_block(doc, line, character)
			return json2.encode(completion_directive_items(doc, line, character, token_start,
				block, snippets))
		}
		.variable, .selector {
			if at_rule := at_rule_body_context(doc, line, character) {
				if at_rule == 'keyframes' {
					return json2.encode(completion_keyframe_selector_items(doc, line, character,
						token_start))
				}
			}
			if pseudo := pseudo_completion_context(prefix) {
				return json2.encode(completion_css_pseudo_items(doc, line, character, pseudo, snippets))
			}
			mut items := completion_local_variable_items(doc, line, character, token_start)
			// An unfinished declaration parses as a nested selector (`h1 { fon`).
			// Inside a declaration block a plain identifier may still be a CSS
			// property, so offer both. `.foo`, `&`, `#id` and `:hover` stay
			// selectors.
			if ctx == .selector && completion_selector_may_be_property(prefix, token_start) {
				block := completion_block(doc, line, character)
				if block.declarations {
					items << completion_css_property_items(doc, line, character, token_start)
				}
			}
			return json2.encode(items)
		}
		.property {
			typed := prefix[token_start..]
			if typed.starts_with('$') {
				return json2.encode(completion_local_variable_items(doc, line, character, token_start))
			}
			if descriptors := completion_at_rule_descriptor_items(doc, line, character,
				token_start) {
				mut items := descriptors.clone()
				items << completion_local_variable_items(doc, line, character, token_start)
				return json2.encode(items)
			}
			mut items := completion_css_property_items(doc, line, character, token_start)
			items << completion_local_variable_items(doc, line, character, token_start)
			return json2.encode(items)
		}
		.include_name {
			mut items := completion_local_mixin_items(doc, line, character, prefix, token_start,
				snippets)
			items << completion_namespace_member_items(doc, uri, line, character, prefix,
				token_start, .mixin, mut comp, mut export_cache, snippets)
			return json2.encode(items)
		}
		.value {
			if prelude := completion_at_rule_prelude_items(doc, line, character, token_start,
				prefix, snippets) {
				mut items := prelude.clone()
				items << completion_local_variable_items(doc, line, character, token_start)
				return json2.encode(completion_dedupe_items(items))
			}
			if descriptor := at_rule_descriptor_value_items(doc, line, character, token_start) {
				return json2.encode(descriptor)
			}
			if custom := css_custom_completion_context(prefix) {
				workspace := vcss.collect_css_custom_property_workspace(
					roots: roots
					cache: cache
				)
				return json2.encode(css_custom_property_items(doc, line, character, custom,
					workspace.declarations))
			}
			if args := completion_css_function_argument_items(doc, line, character, token_start,
				prefix) {
				return json2.encode(args)
			}
			mut items := completion_local_variable_items(doc, line, character, token_start)
			items << completion_namespace_member_items(doc, uri, line, character, prefix,
				token_start, .expression, mut comp, mut export_cache, snippets)
			if property := declaration_property_at(doc, line, character) {
				items << completion_property_value_items(doc, line, character, token_start,
					prefix, property, snippets)
			}
			items << completion_css_function_items(doc, line, character, token_start, prefix,
				snippets)
			if unit := unit_completion_context(prefix) {
				property := declaration_property_at(doc, line, character) or { '' }
				items << completion_css_unit_items(doc, line, character, unit, property)
			}
			return json2.encode(completion_dedupe_items(items))
		}
		.none {
			return '[]'
		}
		.string {
			return json2.encode(completion_string_items(snippets))
		}
		.statement {
			// The general list below covers a statement start.
		}
	}
	mut items := completion_local_variable_items(doc, line, character, token_start)
	items << completion_local_mixin_items(doc, line, character, prefix, token_start, snippets)
	items << completion_namespace_member_items(doc, uri, line, character, prefix, token_start,
		.all, mut comp, mut export_cache, snippets)
	block := completion_block(doc, line, character)
	items << completion_directive_items(doc, line, character, token_start, block, snippets)
	// Directives keep the `0`/`0a` prefixes and stay above properties (`0b`),
	// which otherwise could sort first for vendor-prefixed names (`-moz-*`).
	if block.declarations {
		items << completion_css_property_items(doc, line, character, token_start)
	}
	return json2.encode(items)
}

// completion_local_variable_items lists the variable-like declarations visible
// at the cursor: variables, mixin parameters, `@each` variables and
// `@include ... using` parameters.
fn completion_local_variable_items(doc Document, line int, character int, token_start int) []json2.Any {
	at := vcss.Span{
		line: line + 1
		col:  character + 1
	}
	mut items := []json2.Any{}
	mut seen := map[string]bool{}
	for decl in doc.parsed.index.declarations {
		if !vcss.is_variable_kind(decl.kind) || seen[decl.name] || !span_in_scope(at, decl.scope) {
			continue
		}
		seen[decl.name] = true
		label := '\$${decl.name}'
		mut item := map[string]json2.Any{
			'label':    label
			'kind':     6
			'detail':   'vcss variable'
			'sortText': completion_sort_text(.variable, label)
		}
		if decl.doc != '' {
			item['documentation'] = completion_documentation(hover_markdown(decl, ''))
		}
		items << completion_item(doc, line, character, token_start, item)
	}
	return items
}

// completion_local_mixin_items lists the mixins declared in the current file.
fn completion_local_mixin_items(doc Document, line int, character int, prefix string, token_start int, snippets bool) []json2.Any {
	mixin_start := completion_include_start(prefix, token_start)
	mut items := []json2.Any{}
	mut seen := map[string]bool{}
	for decl in doc.parsed.index.declarations {
		if decl.kind != .mixin || seen[decl.name] {
			continue
		}
		seen[decl.name] = true
		label := '@include ${decl.name}'
		mut item := map[string]json2.Any{
			'label':    label
			'kind':     3
			'detail':   'vcss mixin'
			'sortText': completion_sort_text(.mixin, label)
		}
		if text := mixin_call_snippet(label, decl.signature, snippets) {
			item['insertText'] = text
			item['insertTextFormat'] = 2
		}
		if decl.doc != '' {
			item['documentation'] = completion_documentation(hover_markdown(decl, ''))
		}
		items << completion_item(doc, line, character, mixin_start, item)
	}
	return items
}

// NamespaceItemMode selects which members of the `@use`d modules are listed.
enum NamespaceItemMode {
	// all lists the namespace, its variables, mixins and functions.
	all
	// expression lists variables and functions: mixins are statements and a
	// bare `ns.` is not an expression.
	expression
	// mixin lists the namespace and its mixins.
	mixin
}

// completion_namespace_member_items lists the `@use`d modules and the members
// selected by mode.
fn completion_namespace_member_items(doc Document, uri string, line int, character int, prefix string, token_start int, mode NamespaceItemMode, mut comp vcss.Compiler, mut export_cache map[string]LspExportEntry, snippets bool) []json2.Any {
	ns_start := completion_namespace_start(prefix, token_start)
	mixin_start := completion_include_start(prefix, ns_start)
	mut items := []json2.Any{}
	mut seen_ns := map[string]bool{}
	for use in doc.parsed.index.uses {
		ns := use.namespace
		if ns == '' || seen_ns[ns] {
			continue
		}
		seen_ns[ns] = true
		if mode != .expression {
			items << completion_item(doc, line, character, ns_start, map[string]json2.Any{
				'label':    '${ns}.'
				'kind':     9
				'detail':   'vcss module namespace'
				'sortText': completion_sort_text(.namespace, '${ns}.')
			})
		}
		resolved := if use.path.starts_with('vcss:') {
			use.path
		} else {
			resolve_relative_path(uri_path(uri), use.path)
		}
		if resolved == '' {
			continue
		}
		if exports := cached_exports(resolved, mut export_cache, mut comp) {
			if mode != .mixin {
				for name in exports.variables {
					label := '${ns}.\$${name}'
					items << completion_item(doc, line, character, ns_start, map[string]json2.Any{
						'label':    label
						'kind':     6
						'detail':   'vcss module variable'
						'sortText': completion_sort_text(.namespace, label)
						'data':     completion_resolve_data(resolved, name, 'variable')
					})
				}
			}
			if mode != .expression {
				for name in exports.mixins {
					label := '@include ${ns}.${name}'
					mut item := map[string]json2.Any{
						'label':    label
						'kind':     3
						'detail':   'vcss module mixin'
						'sortText': completion_sort_text(.namespace, label)
						'data':     completion_resolve_data(resolved, name, 'mixin')
					}
					if text := mixin_call_snippet(label, '', snippets) {
						item['insertText'] = text
						item['insertTextFormat'] = 2
					}
					items << completion_item(doc, line, character, mixin_start, item)
				}
			}
			if mode != .mixin {
				for name in exports.functions {
					label := '${ns}.${name}('
					items << completion_item(doc, line, character, ns_start,
						call_completion_item(label, 'vcss module function', snippets, resolved, name))
				}
			}
		} else if mode != .mixin {
			for func in builtin_functions(ns) {
				label := '${ns}.${func}('
				items << completion_item(doc, line, character, ns_start,
					call_completion_item(label, 'vcss builtin function', snippets, resolved, func))
			}
		}
	}
	return items
}

// completion_directive_allowed reports whether a vcss directive is legal in
// the given block. Placement-sensitive directives follow the evaluator:
// `@use`, `@forward` and `@mixin` are top-level only, `@content` only runs in a
// mixin body.
fn completion_directive_allowed(kw string, block CompletionBlock) bool {
	return match kw {
		'@use', '@forward', '@mixin' { block.top_level }
		'@content' { block.in_mixin }
		else { true }
	}
}

// completion_directive_items lists the directives that may start a statement.
fn completion_directive_items(doc Document, line int, character int, token_start int, block CompletionBlock, snippets bool) []json2.Any {
	mut items := []json2.Any{}
	for kw in ['@use', '@forward', '@mixin', '@include', '@content', '@if', '@each', '@warn', '@error'] {
		if !completion_directive_allowed(kw, block) {
			continue
		}
		mut item := map[string]json2.Any{
			'label':    kw
			'kind':     14
			'detail':   'vcss directive'
			'sortText': completion_sort_text(.directive, kw)
		}
		if snippets && kw == '@mixin' {
			item['insertText'] = '@mixin \${1:name}(\${2:\$arg}) { \$0 }'
			item['insertTextFormat'] = 2
		}
		items << completion_item(doc, line, character, token_start, item)
	}
	for item in completion_css_at_rule_items(doc, line, character, token_start) {
		// These three are placement-sensitive and rejected inside blocks.
		if !block.top_level
			&& any_str(any_mget(any_map(item), 'label')) in ['@charset', '@import', '@namespace'] {
			continue
		}
		items << item
	}
	return items
}

// completion_string_items offers `#{}` inside a quoted literal, where `$name` is
// literal text and interpolation is the only way to substitute a value.
fn completion_string_items(snippets bool) []json2.Any {
	mut item := map[string]json2.Any{
		'label':  '#{}'
		'kind':   15
		'detail': 'vcss interpolation'
	}
	if snippets {
		item['insertText'] = '#{\${1}}'
		item['insertTextFormat'] = 2
	} else {
		item['insertText'] = '#{}'
	}
	return [json2.Any(item)]
}

// completion_selector_may_be_property reports whether the token being typed in
// a selector position can also be a CSS property name. A leading selector
// sigil (`.`, `#`, `&`, `:`, `[`, `*`, combinator) rules that out, including
// the sigil just before the token start.
fn completion_selector_may_be_property(prefix string, token_start int) bool {
	if token_start < 0 || token_start > prefix.len {
		return false
	}
	if token_start > 0 && prefix[token_start - 1].ascii_str() in ['.', '#', '&', ':', '[', '*',
		'>', '+', '~', ','] {
		return false
	}
	typed := prefix[token_start..]
	if typed == '' {
		return true
	}
	return vcss.is_css_ident_start(typed.runes()[0])
}

// completion_token_start returns the byte offset where the token under the
// cursor begins. A leading `@` or `$` is part of the token so selecting a
// completion replaces it rather than appending to it.
fn completion_token_start(prefix string) int {
	mut i := prefix.len
	for i > 0 && vcss.is_css_ident_char(prefix[i - 1]) {
		i--
	}
	if i > 0 && (prefix[i - 1] == `@` || prefix[i - 1] == `$`) {
		i--
	}
	return i
}

// namespace_context returns the module namespace when the cursor sits in a
// qualified reference: `ns.` with an optional partial member after the dot
// (`ns.$br`, `ns.pri`, `@include ns.pr`). It returns none for anything else, so
// the caller keeps the general completion list.
fn namespace_context(prefix string) ?string {
	mut i := prefix.len
	for i > 0 && (vcss.is_css_ident_char(prefix[i - 1]) || prefix[i - 1] == `$`) {
		i--
	}
	if i == 0 || prefix[i - 1] != `.` {
		return none
	}
	mut end := i - 1
	mut start := end
	for start > 0 && vcss.is_css_ident_char(prefix[start - 1]) {
		start--
	}
	if start == end {
		return none
	}
	return prefix[start..end]
}

// completion_module_member_items lists the exports of the namespace bound by
// `@use`. It returns none when the identifier before the dot is not a module
// namespace, so the caller can fall back to the general completion list.
fn completion_module_member_items(doc Document, uri string, line int, character int, ns string, prefix string, token_start int, mode NamespaceItemMode, mut comp vcss.Compiler, mut export_cache map[string]LspExportEntry, snippets bool) ?[]json2.Any {
	mut use_path := ''
	for use in doc.parsed.index.uses {
		if use.namespace == ns {
			use_path = use.path
			break
		}
	}
	if use_path == '' {
		return none
	}
	resolved := if use_path.starts_with('vcss:') {
		use_path
	} else {
		resolve_relative_path(uri_path(uri), use_path)
	}
	if resolved == '' {
		return none
	}
	ns_start := completion_namespace_start(prefix, token_start)
	mixin_start := completion_include_start(prefix, ns_start)
	mut items := []json2.Any{}
	if exports := cached_exports(resolved, mut export_cache, mut comp) {
		if mode != .mixin {
			for name in exports.variables {
				label := '${ns}.\$${name}'
				items << completion_item(doc, line, character, ns_start, map[string]json2.Any{
					'label':    label
					'kind':     6
					'detail':   'vcss module variable'
					'sortText': completion_sort_text(.namespace, label)
					'data':     completion_resolve_data(resolved, name, 'variable')
				})
			}
		}
		for name in exports.mixins {
			label := '@include ${ns}.${name}'
			mut item := map[string]json2.Any{
				'label':    label
				'kind':     3
				'detail':   'vcss module mixin'
				'sortText': completion_sort_text(.namespace, label)
				'data':     completion_resolve_data(resolved, name, 'mixin')
			}
			if text := mixin_call_snippet(label, '', snippets) {
				item['insertText'] = text
				item['insertTextFormat'] = 2
			}
			items << completion_item(doc, line, character, mixin_start, item)
		}
		if mode != .mixin {
			for name in exports.functions {
				label := '${ns}.${name}('
				items << completion_item(doc, line, character, ns_start,
					call_completion_item(label, 'vcss module function', snippets, resolved, name))
			}
		}
	} else if mode != .mixin {
		for func in builtin_functions(ns) {
			label := '${ns}.${func}('
			items << completion_item(doc, line, character, ns_start,
				call_completion_item(label, 'vcss builtin function', snippets, resolved, func))
		}
	}
	return items
}

// completion_namespace_start extends the token start over `ns.` segments so
// accepting `tokens.$brand` replaces the whole qualified prefix.
fn completion_namespace_start(prefix string, token_start int) int {
	mut i := token_start
	for i > 0 && prefix[i - 1] == `.` {
		mut j := i - 1
		for j > 0 && vcss.is_css_ident_char(prefix[j - 1]) {
			j--
		}
		if j == i - 1 {
			break
		}
		i = j
	}
	return i
}

// completion_include_start extends a start position over a preceding
// `@include` keyword, so a module mixin replaces `@include ns.member`.
fn completion_include_start(prefix string, start int) int {
	mut end := start
	for end > 0 && (prefix[end - 1] == ` ` || prefix[end - 1] == `\t`) {
		end--
	}
	if end >= 8 && prefix[end - 8..end] == '@include' {
		if end == 8 || !vcss.is_css_ident_char(prefix[end - 9]) {
			return end - 8
		}
	}
	return start
}

// completion_documentation wraps markdown text in the LSP documentation shape.
fn completion_documentation(markdown string) map[string]json2.Any {
	return {
		'kind':  'markdown'
		'value': markdown
	}
}

// completion_resolve_data records what `completionItem/resolve` needs to build
// the documentation for a module member. Local symbols carry their docs
// directly, so only module members use this.
fn completion_resolve_data(path string, name string, kind string) map[string]json2.Any {
	return {
		'path': path
		'name': name
		'kind': kind
	}
}

// completion_resolve_payload implements completionItem/resolve. Documentation is
// resolved lazily, so a completion request never walks @forward chains for every
// member: only the highlighted item is resolved.
fn completion_resolve_payload(item_json string, mut comp vcss.Compiler) string {
	item := json2.decode[map[string]json2.Any](item_json) or { return item_json }
	data := any_map(any_mget(item, 'data'))
	css_name := any_str(any_mget(data, 'cssProperty'))
	if css_name != '' {
		if markdown := css_property_markdown_by_name(css_name) {
			return completion_item_with_documentation(item_json, markdown)
		}
		return item_json
	}
	css_function := any_str(any_mget(data, 'cssFunction'))
	if css_function != '' {
		if markdown := css_function_markdown_by_name(css_function) {
			return completion_item_with_documentation(item_json, markdown)
		}
		return item_json
	}
	css_at_rule := any_str(any_mget(data, 'cssAtRule'))
	if css_at_rule != '' {
		if markdown := css_at_rule_markdown_by_name(css_at_rule) {
			return completion_item_with_documentation(item_json, markdown)
		}
		return item_json
	}
	css_pseudo := any_str(any_mget(data, 'cssPseudo'))
	if css_pseudo != '' {
		if p := cssdata.selector(css_pseudo) {
			return completion_item_with_documentation(item_json, css_pseudo_markdown(p))
		}
		return item_json
	}
	css_unit := any_str(any_mget(data, 'cssUnit'))
	if css_unit != '' {
		markdown := css_unit_markdown(css_unit)
		if markdown != '' {
			return completion_item_with_documentation(item_json, markdown)
		}
		return item_json
	}
	path := any_str(any_mget(data, 'path'))
	name := any_str(any_mget(data, 'name'))
	if path == '' || name == '' {
		return item_json
	}
	markdown := member_documentation(path, name, any_str(any_mget(data, 'kind')), mut comp)
	if markdown == '' {
		return item_json
	}
	return completion_item_with_documentation(item_json, markdown)
}

// completion_item_with_documentation clones a completion item and attaches
// markdown documentation. Decoding again avoids aliasing the map being
// returned to the caller.
fn completion_item_with_documentation(item_json string, markdown string) string {
	mut out := json2.decode[map[string]json2.Any](item_json) or { return item_json }
	out['documentation'] = completion_documentation(markdown)
	return json2.encode(out)
}

// member_documentation renders the hover text of one module member.
fn member_documentation(path string, name string, kind string, mut comp vcss.Compiler) string {
	if path.starts_with('vcss:') {
		sig := vcss.builtin_signature(path, name)
		if sig == '' {
			return ''
		}
		return 'vcss builtin function\n\n```vcss\n${sig}\n```\n\npath: `${path}`'
	}
	decl_kind := if kind == 'variable' {
		vcss.DeclarationKind.variable
	} else {
		vcss.DeclarationKind.mixin
	}
	res := vcss.resolve_module_member(path, name, decl_kind, mut comp) or { return '' }
	return hover_markdown(res.decl, res.path)
}

// mixin_call_snippet builds `@include name($1, $2)` placeholders from a mixin
// signature. An empty signature means the parameters are unknown (a module
// mixin), so a single generic placeholder is offered. It returns none when the
// client does not support snippets or the mixin takes no arguments.
fn mixin_call_snippet(label string, signature string, snippets bool) ?string {
	if !snippets {
		return none
	}
	if signature == '' {
		return '${label}(\${1})'
	}
	params := signature_params(signature)
	if params.len == 0 {
		return none
	}
	mut out := strings.Builder{}
	out.write_string('${label}(')
	for i, param in params {
		if i > 0 {
			out.write_string(', ')
		}
		name := param.all_before(':').trim_space().trim_left('$')
		out.write_string('\${${i + 1}:${name}}')
	}
	out.write_string(')')
	return out.str()
}

// call_completion_item builds the item for a function call, adding a single
// argument placeholder when snippets are supported.
fn call_completion_item(label string, detail string, snippets bool, path string, name string) map[string]json2.Any {
	mut item := map[string]json2.Any{
		'label':    label
		'kind':     3
		'detail':   detail
		'sortText': completion_sort_text(.namespace, label)
		'data':     completion_resolve_data(path, name, 'function')
	}
	if snippets {
		item['insertText'] = label + '\${1})'
		item['insertTextFormat'] = 2
	}
	return item
}

// CompletionGroup orders the general completion list: directives first, then
// module namespaces and their members, mixins and finally variables. Without an
// explicit sortText the client falls back to the label, which mixes `@if` with
// `@include name`.
enum CompletionGroup {
	directive
	namespace
	mixin
	variable
	at_rule
	property
	value_keyword
	css_function
	pseudo
	unit
}

fn completion_sort_text(group CompletionGroup, label string) string {
	prefix := match group {
		.directive { '0' }
		.at_rule { '0a' }
		.namespace { '1' }
		.mixin { '2' }
		.variable { '3' }
		.property { '0b' }
		.value_keyword { '4a' }
		.css_function { '4b' }
		.pseudo { '0' }
		.unit { '5' }
	}
	return '${prefix}${label}'
}

fn completion_dedupe_items(items []json2.Any) []json2.Any {
	mut out := []json2.Any{}
	mut seen := map[string]bool{}
	for item in items {
		label := any_str(any_mget(any_map(item), 'label'))
		if label != '' && seen[label] {
			continue
		}
		if label != '' {
			seen[label] = true
		}
		out << item
	}
	return out
}

// completion_ident_end extends a cursor position over the rest of the current
// identifier, so completing in the middle of `$br|and` replaces the whole
// token instead of leaving `and` behind.
fn completion_ident_end(line_text string, cursor_byte int) int {
	mut end := cursor_byte
	for end < line_text.len && vcss.is_css_ident_char(line_text[end]) {
		end++
	}
	return end
}

// completion_item_inserts_call reports whether accepting the item inserts a
// function call, so an existing `(` after the typed token is replaced rather
// than duplicated (`rgb` + `(` -> `rgb(`, not `rgb((`).
fn completion_item_inserts_call(item map[string]json2.Any) bool {
	return any_str(any_mget(item, 'label')).ends_with('(')
		|| any_str(any_mget(item, 'insertText')).ends_with('(')
}

// completion_item_call_text returns the plain call opening of an item. When a
// call already exists in the document its snippet must not be inserted, or its
// closing `)` would leave the existing arguments stranded. Any leading
// whitespace (the space after a property colon) is preserved.
fn completion_item_call_text(item map[string]json2.Any) string {
	insert := any_str(any_mget(item, 'insertText'))
	if insert.ends_with('(') {
		return insert
	}
	label := any_str(any_mget(item, 'label'))
	if label.ends_with('(') {
		trimmed := insert.trim_left(' \t')
		return insert[..insert.len - trimmed.len] + label
	}
	return ''
}

// completion_token_end returns the byte just after the token under the cursor.
// It consumes the identifier tail and, when the inserted text opens a call, an
// existing `(`.
fn completion_token_end(line_text string, cursor_byte int, inserts_call bool) int {
	mut end := completion_ident_end(line_text, cursor_byte)
	if inserts_call && end < line_text.len && line_text[end] == `(` {
		end++
	}
	return end
}

// completion_item attaches a textEdit that replaces the partially typed token
// when there is one. Without a token the client inserts the label at the
// cursor, which is the desired behaviour.
fn completion_item(doc Document, line int, character int, token_start int, item map[string]json2.Any) json2.Any {
	line_text := if line >= 0 && line < doc.lines.len { doc.lines[line] } else { '' }
	cursor_byte := byte_index_for_rune_col(line_text, character)
	if token_start < 0 || token_start >= cursor_byte {
		return json2.Any(item.clone())
	}
	mut end_byte := completion_ident_end(line_text, cursor_byte)
	if completion_item_inserts_call(item) && end_byte < line_text.len
		&& line_text[end_byte] == `(` {
		// The call already exists: replace its name and `(`, keep its arguments
		// and do not insert a snippet with a second `)`.
		end_byte++
		call_text := completion_item_call_text(item)
		if call_text != '' {
			mut overridden := item.clone()
			overridden['insertText'] = call_text
			return completion_item_range(doc, line, token_start, end_byte, overridden)
		}
	}
	return completion_item_range(doc, line, token_start, end_byte, item)
}

fn completion_item_range(doc Document, line int, start_byte int, end_byte int, item map[string]json2.Any) json2.Any {
	line_text := if line >= 0 && line < doc.lines.len { doc.lines[line] } else { '' }
	mut out := item.clone()
	if start_byte >= 0 && start_byte <= end_byte && 'textEdit' !in out {
		start := utf16_col_at_byte(line_text, start_byte)
		end := utf16_col_at_byte(line_text, end_byte)
		new_text := if 'insertText' in out {
			any_str(any_mget(out, 'insertText'))
		} else {
			any_str(any_mget(out, 'label'))
		}
		out['textEdit'] = map[string]json2.Any{
			'range':   lsp_range_map(line, start, line, end)
			'newText': new_text
		}
	}
	return json2.Any(out)
}

fn utf16_col_at_byte(line string, byte int) int {
	return rune_to_utf16_col(line.runes(), rune_col_for_byte_index(line, byte))
}

// line_comment_before returns the text after `//` when the cursor sits inside a
// line comment. `//` inside a string, raw literal or block comment is not a
// line comment and returns none.
fn line_comment_before(doc Document, line int, character int) ?string {
	if line < 0 || line >= doc.lines.len {
		return none
	}
	line_text := doc.lines[line]
	cursor_byte := byte_index_for_rune_col(line_text, character)
	prefix := line_text[..cursor_byte]
	idx := prefix.last_index('//') or { return none }
	offset := doc_offset(doc, line, 0) + idx
	if offset >= doc.code_mask.len || doc.code_mask[offset] {
		return none
	}
	if offset > 0 && (offset - 1 >= doc.code_mask.len || !doc.code_mask[offset - 1]) {
		return none
	}
	return prefix[idx + 2..]
}

// completion_pragma_items offers the `@vcss` header pragma inside comments.
// Ordinary code completions are not useful there, so this replaces them.
fn completion_pragma_items(doc Document, line int, character int, comment string) []json2.Any {
	line_text := if line >= 0 && line < doc.lines.len { doc.lines[line] } else { '' }
	cursor_byte := byte_index_for_rune_col(line_text, character)
	comment_start := cursor_byte - comment.len
	leading := comment.len - comment.trim_left(' \t').len
	at_byte := comment_start + leading
	if at_byte >= cursor_byte {
		return []
	}
	typed := line_text[at_byte..cursor_byte]
	if !typed.starts_with('@') {
		return []
	}
	mut items := []json2.Any{}
	labels := if pragma_has_clause(typed) {
		['@vcss flatten', '@vcss no-flatten']
	} else {
		['@vcss', '@vcss flatten', '@vcss no-flatten']
	}
	start := utf16_col_at_byte(line_text, at_byte)
	end_col := utf16_col_at_byte(line_text, completion_token_end(line_text, cursor_byte, false))
	for label in labels {
		items << json2.Any(map[string]json2.Any{
			'label':    label
			'kind':     14
			'detail':   'vcss pragma'
			'textEdit': map[string]json2.Any{
				'range':   lsp_range_map(line, start, line, end_col)
				'newText': label
			}
		})
	}
	return items
}

// pragma_has_clause reports whether the typed pragma already has a separator
// after `@vcss` (space, or a colon so completion can rewrite the old form).
fn pragma_has_clause(typed string) bool {
	if typed.len <= '@vcss'.len || !typed.starts_with('@vcss') {
		return false
	}
	c := typed['@vcss'.len]
	return c == ` ` || c == `\t` || c == `:`
}

struct UsePathContext {
	found      bool
	quote_byte int
	quote      u8
}

// completion_use_keyword_in_code reports whether the last `@use`/`@forward`
// before the cursor is real code. The text heuristics below must not treat
// `"@use "` inside an ordinary string or a block comment as a module path.
fn completion_use_keyword_in_code(doc Document, line int, character int) bool {
	if line < 0 || line >= doc.lines.len {
		return false
	}
	line_text := doc.lines[line]
	cursor_byte := byte_index_for_rune_col(line_text, character)
	prefix := line_text[..cursor_byte]
	mut best := -1
	for kw in ['@use', '@forward'] {
		idx := prefix.last_index(kw) or { continue }
		if idx <= best || (idx > 0 && vcss.is_css_ident_char(prefix[idx - 1])) {
			continue
		}
		end := idx + kw.len
		if end < prefix.len && vcss.is_css_ident_char(prefix[end]) {
			continue
		}
		best = idx
	}
	if best < 0 {
		return false
	}
	src := if doc.parsed.norm.len > 0 { doc.parsed.norm } else { doc.text }
	offset := doc_offset(doc, line, 0) + best
	match vcss.source_region_at(src, offset) {
		.code { return true }
		else { return false }
	}
}

// use_path_context recognises a cursor inside an `@use`/`@forward` path. It
// returns the byte offset of the opening quote (or -1 when the quote is not
// typed yet) so the caller can replace the whole partial path.
fn use_path_context(prefix string) UsePathContext {
	mut best := -1
	mut quote_pos := -1
	mut quote := u8(0)
	for kw in ['@use "', "@use '", '@forward "', "@forward '"] {
		if idx := prefix.last_index(kw) {
			rest := prefix[idx + kw.len..]
			if !rest.contains('"') && !rest.contains("'") && idx > best {
				best = idx
				quote_pos = idx + kw.len - 1
				quote = kw[kw.len - 1]
			}
		}
	}
	if best >= 0 {
		return UsePathContext{
			found:      true
			quote_byte: quote_pos
			quote:      quote
		}
	}
	trimmed := prefix.trim_right(' ')
	if trimmed.ends_with('@use') || trimmed.ends_with('@forward') {
		return UsePathContext{
			found:      true
			quote_byte: -1
			quote:      `"`
		}
	}
	return UsePathContext{}
}

struct UseClause {
	forward    bool
	rest       string
	rest_start int
}

// use_statement_rest recognises a cursor that sits after a closed path in an
// `@use` or `@forward` statement and returns the text between the path and the
// cursor. An unterminated path is handled by use_path_context.
fn use_statement_rest(prefix string) ?UseClause {
	mut best := -1
	mut forward := false
	for kw in ['@use', '@forward'] {
		idx := prefix.last_index(kw) or { continue }
		if idx <= best {
			continue
		}
		if idx > 0 && vcss.is_css_ident_char(prefix[idx - 1]) {
			continue
		}
		end := idx + kw.len
		if end < prefix.len && vcss.is_css_ident_char(prefix[end]) {
			continue
		}
		best = idx
		forward = kw == '@forward'
	}
	if best < 0 {
		return none
	}
	mut i := best + if forward { '@forward'.len } else { '@use'.len }
	for i < prefix.len && (prefix[i] == ` ` || prefix[i] == `\t`) {
		i++
	}
	if i >= prefix.len {
		return none
	}
	quote := prefix[i]
	if quote != `"` && quote != `'` {
		return none
	}
	i++
	mut closed := -1
	for i < prefix.len {
		c := prefix[i]
		if c == `\\` {
			i += 2
			continue
		}
		if c == quote {
			closed = i
			break
		}
		i++
	}
	if closed < 0 {
		return none
	}
	rest_start := closed + 1
	return UseClause{
		forward:    forward
		rest:       prefix[rest_start..]
		rest_start: rest_start
	}
}

// use_clause_statement is use_statement_rest restricted to the clause area: a
// statement that already ended at a semicolon is not a clause context.
fn use_clause_statement(prefix string) ?UseClause {
	clause := use_statement_rest(prefix) or { return none }
	if clause.rest.contains(';') {
		return none
	}
	return clause
}

// in_use_with_statement reports whether the cursor is inside a `with (...)`
// clause of the current @use/@forward statement, including right after the
// closing parenthesis or the trailing semicolon.
struct UseWith {
	open  int
	close int
}

// use_with_context reports whether the cursor is inside a `with (...)` clause of
// the current @use/@forward statement, including right after the closing
// parenthesis or the trailing semicolon. Byte offsets are relative to the line.
fn use_with_context(prefix string) ?UseWith {
	clause := use_statement_rest(prefix) or { return none }
	rest := clause.rest
	idx := use_last_top_word_index(rest, 'with')
	if idx < 0 {
		return none
	}
	mut i := idx + 'with'.len
	for i < rest.len && (rest[i] == ` ` || rest[i] == `\t`) {
		i++
	}
	if i >= rest.len || rest[i] != `(` {
		return none
	}
	open := clause.rest_start + i
	close := use_matching_paren(rest, i)
	if close < 0 {
		return UseWith{
			open:  open
			close: -1
		}
	}
	tail := rest[close + 1..].trim_left(' \t')
	if tail != '' && !tail.starts_with(';') {
		return none
	}
	return UseWith{
		open:  open
		close: clause.rest_start + close
	}
}

// last_config_token_start finds the last `$name` token inside a closed `with`
// argument list so a config completion replaces it instead of appending after
// the closing parenthesis.
fn last_config_token_start(text string, start int, end int) int {
	mut best := -1
	mut i := start
	for i < end {
		c := text[i]
		if c == `"` || c == `'` {
			i = use_skip_string(text, i)
			continue
		}
		if c == `/` && i + 1 < end && text[i + 1] == `*` {
			i = use_skip_block_comment(text, i)
			continue
		}
		if c == `$` && i + 1 < end && vcss.is_css_ident_char(text[i + 1]) {
			best = i
		}
		i++
	}
	return best
}

fn use_last_top_word_index(text string, word string) int {
	mut best := -1
	mut depth := 0
	mut i := 0
	for i < text.len {
		c := text[i]
		if c == `"` || c == `'` {
			i = use_skip_string(text, i)
			continue
		}
		if c == `/` && i + 1 < text.len && text[i + 1] == `/` {
			break
		}
		if c == `/` && i + 1 < text.len && text[i + 1] == `*` {
			i = use_skip_block_comment(text, i)
			continue
		}
		if c == `(` || c == `[` {
			depth++
			i++
			continue
		}
		if c == `)` || c == `]` {
			if depth > 0 {
				depth--
			}
			i++
			continue
		}
		if depth == 0 && vcss.is_css_ident_char(c) && (i == 0 || !vcss.is_css_ident_char(text[i - 1])) {
			mut end := i
			for end < text.len && vcss.is_css_ident_char(text[end]) {
				end++
			}
			if text[i..end] == word {
				best = i
			}
			i = end
			continue
		}
		i++
	}
	return best
}

fn use_matching_paren(text string, open int) int {
	mut depth := 0
	mut i := open
	for i < text.len {
		c := text[i]
		if c == `"` || c == `'` {
			i = use_skip_string(text, i)
			continue
		}
		if c == `/` && i + 1 < text.len && text[i + 1] == `*` {
			i = use_skip_block_comment(text, i)
			continue
		}
		if c == `(` {
			depth++
		}
		if c == `)` {
			depth--
			if depth == 0 {
				return i
			}
		}
		i++
	}
	return -1
}

fn use_skip_string(text string, start int) int {
	quote := text[start]
	mut i := start + 1
	for i < text.len {
		if text[i] == `\\` {
			i += 2
			continue
		}
		if text[i] == quote {
			return i + 1
		}
		i++
	}
	return text.len
}

fn use_skip_block_comment(text string, start int) int {
	mut i := start + 2
	for i + 1 < text.len {
		if text[i] == `*` && text[i + 1] == `/` {
			return i + 2
		}
		i++
	}
	return text.len
}

// completion_use_clause_items offers the clauses that may follow a module path.
// Inside a clause argument (after `as`, `show` or `hide`) nothing is offered:
// the namespace, prefix or name is user-defined.
fn completion_use_clause_items(doc Document, line int, character int, clause UseClause) []json2.Any {
	rest := clause.rest
	mut token_start := rest.len
	for token_start > 0 && vcss.is_css_ident_char(rest[token_start - 1]) {
		token_start--
	}
	before := rest[..token_start]
	words := use_clause_words(before)
	if words.len > 0 && words[words.len - 1] in ['as', 'show', 'hide'] {
		return []
	}
	line_text := if line >= 0 && line < doc.lines.len { doc.lines[line] } else { '' }
	start := utf16_col_at_byte(line_text, clause.rest_start + token_start)
	keywords := if clause.forward {
		['show', 'hide', 'as', 'with']
	} else {
		['as', 'with']
	}
	detail := if clause.forward { 'vcss @forward clause' } else { 'vcss @use clause' }
	cursor_byte := byte_index_for_rune_col(line_text, character)
	mut items := []json2.Any{}
	for kw in keywords {
		if kw in words {
			continue
		}
		new_text := if kw == 'with' { 'with (' } else { kw + ' ' }
		end_col := utf16_col_at_byte(line_text, completion_token_end(line_text, cursor_byte,
			new_text.ends_with('(')))
		items << json2.Any(map[string]json2.Any{
			'label':    kw
			'kind':     14
			'detail':   detail
			'textEdit': map[string]json2.Any{
				'range':   lsp_range_map(line, start, line, end_col)
				'newText': new_text
			}
		})
	}
	return items
}

// use_clause_words returns the top-level identifiers in text, ignoring strings
// and parenthesised argument lists.
fn use_clause_words(text string) []string {
	mut out := []string{}
	mut depth := 0
	mut i := 0
	for i < text.len {
		c := text[i]
		if c == `(` || c == `[` {
			depth++
			i++
			continue
		}
		if c == `)` || c == `]` {
			if depth > 0 {
				depth--
			}
			i++
			continue
		}
		if c == `"` || c == `'` {
			quote := c
			i++
			for i < text.len {
				if text[i] == `\\` {
					i += 2
					continue
				}
				if text[i] == quote {
					i++
					break
				}
				i++
			}
			continue
		}
		if depth == 0 && vcss.is_css_ident_char(c) && (i == 0 || !vcss.is_css_ident_char(text[i - 1])) {
			mut end := i
			for end < text.len && vcss.is_css_ident_char(text[end]) {
				end++
			}
			out << text[i..end]
			i = end
			continue
		}
		i++
	}
	return out
}

fn in_use_path(prefix string) bool {
	return use_path_context(prefix).found
}

fn in_use_with(prefix string) bool {
	mut idx := -1
	for marker in ['with (', 'with('] {
		if found := prefix.last_index(marker) {
			if found > idx {
				idx = found
			}
		}
	}
	if idx < 0 {
		return false
	}
	marker_len := if prefix[idx..].starts_with('with (') { 'with ('.len } else { 'with('.len }
	rest := prefix[idx + marker_len..]
	return !rest.contains(')')
}

// use_path_key normalises a path so the same entry found through the document
// directory and through a workspace root is offered only once. It mirrors the
// module key used by `@use` resolution: symlinks are resolved when the target
// exists.
fn use_path_key(path string) string {
	return if os.exists(path) { os.real_path(path) } else { os.norm_path(os.abs_path(path)) }
}

// use_path_walks_up reports whether a typed path prefix leaves the document
// directory. Such a prefix is resolved from the document only, so workspace
// roots must not be joined onto it.
fn use_path_walks_up(dir_part string) bool {
	for part in dir_part.split('/') {
		if part == '..' {
			return true
		}
	}
	return false
}

// use_path_searches_roots reports whether workspace roots should contribute
// entries for the current path. Roots are a search convenience, not a browse
// source: an empty segment (just `@use "`) or an explicit relative/hidden
// prefix (`.`, `..`) must list the document directory only, otherwise the
// user is offered `../<root-dir>/` entries they did not ask for.
fn use_path_searches_roots(dir_part string, segment string) bool {
	if use_path_walks_up(dir_part) {
		return false
	}
	return segment != '' && !segment.starts_with('.')
}

// completion_use_path_names lists the entries of dir that continue the typed
// path. Names are relative to dir: directories carry a trailing `/` so the next
// completion can descend into them, files are plain names. Hidden entries are
// only offered once a `.` is typed.
fn completion_use_path_names(dir string, prefix string, exclude string) []string {
	mut out := []string{}
	show_hidden := prefix.starts_with('.')
	excluded := use_path_key(exclude)
	for name in os.ls(dir) or { []string{} } {
		if !name.starts_with(prefix) {
			continue
		}
		if name.starts_with('.') && !show_hidden {
			continue
		}
		full := os.join_path(dir, name)
		if os.is_dir(full) {
			out << '${name}/'
			continue
		}
		lower := name.to_lower()
		if !lower.ends_with('.vcss') && !lower.ends_with('.css') {
			continue
		}
		if use_path_key(full) == excluded {
			continue
		}
		out << name
	}
	return out
}

// completion_use_builtin_names returns the built-in `vcss:*` modules that match
// the typed path prefix. A prefix with a directory separator never matches:
// built-in modules live in a flat namespace.
fn completion_use_builtin_names(typed string) []string {
	if typed.contains('/') || typed.contains('\\') {
		return []string{}
	}
	mut out := []string{}
	for path in vcss.builtin_modules() {
		if path.starts_with(typed) {
			out << path
		}
	}
	out.sort()
	return out
}

// use_path_needs_semicolon reports whether the completed path must terminate
// the statement. A clause that follows the path (`as`, `with`, `show`, `hide`)
// means the `;` belongs at the end of that clause, not right after the path.
fn use_path_needs_semicolon(tail string) bool {
	for stop in [';', 'with', 'as', 'show', 'hide'] {
		if tail.starts_with(stop) {
			return false
		}
	}
	return true
}

fn completion_use_path_item(line int, start_col int, end_col int, ctx UsePathContext, name string, detail string, filter_text string, kind int, sort_text string, new_text string) json2.Any {
	mut item := map[string]json2.Any{
		'label':      name
		'kind':       kind
		'detail':     detail
		'filterText': filter_text
		'sortText':   sort_text
	}
	if ctx.quote_byte >= 0 {
		item['textEdit'] = map[string]json2.Any{
			'range':   lsp_range_map(line, start_col, line, end_col)
			'newText': new_text
		}
	} else {
		item['insertText'] = new_text
	}
	return json2.Any(item)
}

// completion_use_path_filter_text returns the part of a path the client matches
// against the typed text: the last segment, without a trailing slash.
fn completion_use_path_filter_text(name string) string {
	return name.trim_right('/').all_after_last('/')
}

fn completion_use_path_items(doc Document, uri string, line int, character int, ctx UsePathContext, roots []string) []json2.Any {
	line_text := if line >= 0 && line < doc.lines.len { doc.lines[line] } else { '' }
	cursor_byte := byte_index_for_rune_col(line_text, character)
	// Editors auto-close quotes, so the buffer may already contain the closing
	// quote right after the cursor. Consume the rest of the path up to that
	// quote: replacing in the middle of `"vc|vcss:list"` must not leave the
	// old tail behind.
	mut end_byte := cursor_byte
	if ctx.quote_byte >= 0 {
		mut scan := cursor_byte
		for scan < line_text.len {
			if line_text[scan] == ctx.quote {
				end_byte = scan + 1
				break
			}
			scan++
		}
	}
	tail := line_text[end_byte..].trim_left(' \t')
	need_semicolon := use_path_needs_semicolon(tail)
	end_col := utf16_col_at_byte(line_text, end_byte)
	typed := if ctx.quote_byte >= 0 && ctx.quote_byte + 1 <= cursor_byte {
		line_text[ctx.quote_byte + 1..cursor_byte]
	} else {
		''
	}
	slash := typed.last_index('/') or { -1 }
	dir_part := if slash >= 0 { typed[..slash + 1] } else { '' }
	mut segment := if slash >= 0 { typed[slash + 1..] } else { typed }
	path := uri_path(uri)
	file_dir := os.dir(path)
	mut local_dir := if dir_part == '' { file_dir } else { os.join_path(file_dir, dir_part) }
	mut name_prefix := dir_part
	// `..` without a trailing slash is already a directory step: list the
	// parent directory so `@use "..` can continue with `/`, matching what
	// `@use "../` offers. Roots are never joined onto a relative step.
	if segment == '..' {
		local_dir = os.join_path(local_dir, '..')
		name_prefix = '${dir_part}../'
		segment = ''
	}
	mut seen := map[string]bool{}
	mut names := []string{}
	// The document directory is the base `@use` paths are resolved against, so
	// its entries are offered with the typed prefix verbatim.
	for name in completion_use_path_names(local_dir, segment, path) {
		key := use_path_key(os.join_path(local_dir, name.trim_right('/')))
		if key in seen {
			continue
		}
		seen[key] = true
		names << name_prefix + name
	}
	// Workspace roots are a search convenience, not part of the resolution
	// rule: their entries are re-anchored to the document directory so the
	// inserted path compiles from the importing file. They only join the list
	// once the user starts typing a name; an empty or relative prefix browses
	// the document directory alone.
	if use_path_searches_roots(dir_part, segment) {
		for root in roots {
			dir := if dir_part == '' { root } else { os.join_path(root, dir_part) }
			for name in completion_use_path_names(dir, segment, path) {
				target := os.join_path(dir, name.trim_right('/'))
				key := use_path_key(target)
				if key in seen {
					continue
				}
				seen[key] = true
				rel := relative_path_from(file_dir, target)
				if rel == '' {
					continue
				}
				names << if name.ends_with('/') { '${rel}/' } else { rel }
			}
		}
	}
	names.sort()
	q := ctx.quote.ascii_str()
	start_col := if ctx.quote_byte >= 0 {
		rune_to_utf16_col(line_text.runes(), rune_col_for_byte_index(line_text, ctx.quote_byte))
	} else {
		0
	}
	cursor_col := utf16_col_at_byte(line_text, cursor_byte)
	mut items := []json2.Any{}
	// Local entries win over built-ins: `@use` usually targets a project module.
	// Directories come first because they are a step in path navigation. The
	// `sortText` prefixes keep this order even when the client re-sorts.
	for name in names {
		if !name.ends_with('/') {
			continue
		}
		// A directory is not a complete path: keep the cursor inside the
		// quotes so the user can keep typing (`@use "sub/`).
		new_text := if ctx.quote_byte >= 0 { '${q}${name}' } else { '${q}${name}${q}' }
		items << completion_use_path_item(line, start_col, cursor_col, ctx, name,
			'vcss directory', completion_use_path_filter_text(name), 19, '0${name}', new_text)
	}
	for name in names {
		if name.ends_with('/') {
			continue
		}
		quoted := '${q}${name}${q}'
		new_text := if need_semicolon { '${quoted};' } else { quoted }
		items << completion_use_path_item(line, start_col, end_col, ctx, name, 'vcss module',
			completion_use_path_filter_text(name), 9, '1${name}', new_text)
	}
	for name in completion_use_builtin_names(typed) {
		quoted := '${q}${name}${q}'
		new_text := if need_semicolon { '${quoted};' } else { quoted }
		items << completion_use_path_item(line, start_col, end_col, ctx, name,
			'vcss builtin module', name, 9, '2${name}', new_text)
	}
	return items
}

fn completion_config_keys(doc Document, uri string, at vcss.Span, mut comp vcss.Compiler, mut export_cache map[string]LspExportEntry) []json2.Any {
	mut best_line := 0
	mut best_col := 0
	mut best_path := ''
	for use in doc.parsed.index.uses {
		if use.span.line > at.line || (use.span.line == at.line && use.span.col > at.col) {
			continue
		}
		if use.span.line > best_line || (use.span.line == best_line && use.span.col > best_col) {
			best_line = use.span.line
			best_col = use.span.col
			best_path = use.path
		}
	}
	for fwd in doc.parsed.index.forwards {
		if fwd.span.line > at.line || (fwd.span.line == at.line && fwd.span.col > at.col) {
			continue
		}
		if fwd.span.line > best_line || (fwd.span.line == best_line && fwd.span.col > best_col) {
			best_line = fwd.span.line
			best_col = fwd.span.col
			best_path = fwd.path
		}
	}
	if best_path == '' {
		return []
	}
	resolved := if best_path.starts_with('vcss:') {
		best_path
	} else {
		resolve_relative_path(uri_path(uri), best_path)
	}
	if resolved == '' {
		return []
	}
	exports := cached_exports(resolved, mut export_cache, mut comp) or { return [] }
	mut out := []json2.Any{}
	for name in exports.config_variables {
		out << json2.Any(map[string]json2.Any{
			'label':      '$' + name
			'kind':       6
			'detail':     'vcss config key'
			'insertText': '$' + name + ': '
		})
	}
	return out
}

fn word_at(doc Document, line int, character int) string {
	return word_bounds_at(doc, line, character).word
}

fn variable_at(doc Document, line int, character int) string {
	word := word_at(doc, line, character)
	if word.starts_with('$') && word.len > 1 {
		return word[1..]
	}
	return ''
}

struct LspQualified {
	ns     string
	member string
	is_var bool
}

fn qualified_at(doc Document, line int, character int) LspQualified {
	if line < 0 || line >= doc.runes.len {
		return LspQualified{}
	}
	runes := doc.runes[line]
	if character < 0 || character > runes.len {
		return LspQualified{}
	}
	mut start := character
	for start > 0 && (vcss.is_css_ident_char(runes[start - 1]) || runes[start - 1] == `$`) {
		start--
	}
	mut end := character
	for end < runes.len && (vcss.is_css_ident_char(runes[end]) || runes[end] == `$`) {
		end++
	}
	word := runes[start..end].string()
	mut member := word
	mut member_start := start
	mut is_var := false
	if word.starts_with('$') {
		is_var = true
		member = word[1..]
	} else if start > 0 && runes[start - 1] == `$` {
		is_var = true
		member_start = start - 1
	}
	if member_start > 0 && runes[member_start - 1] == `.` {
		mut ns_end := member_start - 1
		mut ns_start := ns_end
		for ns_start > 0 && vcss.is_css_ident_char(runes[ns_start - 1]) {
			ns_start--
		}
		return LspQualified{
			ns:     runes[ns_start..ns_end].string()
			member: member
			is_var: is_var
		}
	}
	if end < runes.len && runes[end] == `.` {
		mut next_start := end + 1
		mut next_end := next_start
		for next_end < runes.len && vcss.is_css_ident_char(runes[next_end]) {
			next_end++
		}
		return LspQualified{
			ns:     runes[start..end].string()
			member: runes[next_start..next_end].string()
		}
	}
	return LspQualified{}
}

fn builtin_signature(ns string, name string) string {
	return vcss.builtin_signature('vcss:${ns}', name)
}

fn module_hover(doc Document, line int, character int) string {
	word := word_at(doc, line, character)
	qualified := qualified_at(doc, line, character)
	for use in doc.parsed.index.uses {
		if use.namespace == module_namespace_name(word) {
			return 'vcss module `${use.namespace}`\n\npath: `${use.path}`'
		}
		if use.namespace == module_namespace_name(qualified.ns) {
			if use.path.starts_with('vcss:') {
				builtin := use.path[5..]
				sig := builtin_signature(builtin, qualified.member)
				if sig != '' {
					return 'vcss builtin `${builtin}.${qualified.member}`\n\n`${sig}`'
				}
			} else {
				return 'vcss module `${use.namespace}`\n\npath: `${use.path}`\n\nmember: `${qualified.member}`'
			}
		}
	}
	return ''
}

struct LspExportEntry {
	sig     string
	exports vcss.ModuleExports
}

fn lsp_sig(paths []string, mut comp vcss.Compiler) string {
	mut out := strings.Builder{}
	for path in paths {
		sig := comp.fs.sig(path).str()
		out.write_string('${path.len}:${path}${sig.len}:${sig}')
	}
	return out.str()
}

fn cached_exports(path string, mut cache map[string]LspExportEntry, mut comp vcss.Compiler) ?vcss.ModuleExports {
	if path.starts_with('vcss:') {
		key := 'builtin:${path}'
		if entry := cache[key] {
			return entry.exports
		}
		exports := comp.inspect_module(path) or { return none }
		cache[key] = LspExportEntry{
			sig:     ''
			exports: exports
		}
		return exports
	}
	if entry := cache[path] {
		if lsp_sig(entry.exports.deps, mut comp) == entry.sig {
			return entry.exports
		}
		cache.delete(path)
	}
	exports := comp.inspect_module(path) or { return none }
	if cache.len >= 1024 {
		cache.clear()
	}
	cache[path] = LspExportEntry{
		sig:     lsp_sig(exports.deps, mut comp)
		exports: exports
	}
	return exports
}

fn builtin_functions(ns string) []string {
	return vcss.builtin_functions('vcss:${ns}')
}
