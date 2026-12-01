module langserver

import json2
import vcss

struct IncludeCall {
	namespace string
	name      string
	arg_index int
}

// signature_help_payload implements textDocument/signatureHelp for @include.
// It finds the innermost include call around the cursor, counts top-level
// commas to pick the active parameter, and renders the mixin signature from the
// tooling index. @content uses the enclosing mixin's `using` list and is not
// resolved here.
fn signature_help_payload(doc Document, uri string, line int, character int, mut comp vcss.Compiler) string {
	if !position_is_code(doc, line, character) {
		return 'null'
	}
	call := include_call_at(doc, line, character) or { return 'null' }
	sig := mixin_signature(doc, uri, call, mut comp) or { return 'null' }
	params := signature_params(sig)
	mut param_items := []json2.Any{cap: params.len}
	for p in params {
		param_items << json2.Any(map[string]json2.Any{
			'label': p
		})
	}
	active := if params.len == 0 {
		0
	} else if call.arg_index < params.len {
		call.arg_index
	} else {
		params.len - 1
	}
	sig_item := map[string]json2.Any{
		'label':      sig
		'parameters': param_items
	}
	signatures := [json2.Any(sig_item)]
	payload := map[string]json2.Any{
		'signatures':      signatures
		'activeSignature': 0
		'activeParameter': active
	}
	return json2.encode(payload)
}

fn include_call_at(doc Document, line int, character int) ?IncludeCall {
	offset := doc_offset(doc, line, character)
	if offset < 0 {
		return none
	}
	norm := doc.parsed.norm
	if offset > norm.len {
		return none
	}
	before := norm[..offset]
	at := before.last_index('@include') or { return none }
	mut i := at + '@include'.len
	for i < norm.len && (norm[i] == ` ` || norm[i] == `\t` || norm[i] == `\n` || norm[i] == `\r`) {
		i++
	}
	name_start := i
	for i < norm.len && (vcss.is_css_ident_char(rune(norm[i])) || norm[i] == `.`) {
		i++
	}
	qualified := norm[name_start..i]
	if qualified == '' {
		return none
	}
	for i < norm.len && (norm[i] == ` ` || norm[i] == `\t` || norm[i] == `\n` || norm[i] == `\r`) {
		i++
	}
	if i >= norm.len || norm[i] != `(` {
		return none
	}
	open := i
	mut depth := 0
	mut commas := 0
	mut j := open + 1
	mut closed := false
	for j < norm.len {
		if next := skip_signature_opaque(norm, j) {
			j = next
			continue
		}
		c := norm[j]
		if c == `(` {
			depth++
		} else if c == `)` {
			if depth == 0 {
				closed = true
				break
			}
			depth--
		} else if c == `,` && depth == 0 {
			if j < offset {
				commas++
			}
		}
		j++
	}
	if offset <= open {
		return none
	}
	if closed && offset > j {
		return none
	}
	mut namespace := ''
	mut name := qualified
	if dot := qualified.last_index('.') {
		namespace = qualified[..dot]
		name = qualified[dot + 1..]
	}
	return IncludeCall{
		namespace: namespace
		name:      name
		arg_index: commas
	}
}

// skip_signature_opaque returns the offset after a string, raw literal or
// comment starting at i, or none when i is ordinary code.
fn skip_signature_opaque(s string, i int) ?int {
	if i >= s.len {
		return none
	}
	c := s[i]
	if c == `"` || c == `'` {
		return skip_signature_quoted(s, i, c)
	}
	if c == rune(96) {
		return skip_signature_raw(s, i)
	}
	if c == `/` && i + 1 < s.len && s[i + 1] == `*` {
		mut j := i + 2
		for j + 1 < s.len {
			if s[j] == `*` && s[j + 1] == `/` {
				return j + 2
			}
			j++
		}
		return s.len
	}
	if c == `/` && i + 1 < s.len && s[i + 1] == `/`
		&& (i == 0 || signature_comment_boundary(s[i - 1])) {
		mut j := i + 2
		for j < s.len && s[j] != `\n` {
			j++
		}
		return j
	}
	return none
}

fn signature_comment_boundary(b u8) bool {
	return b == ` ` || b == `\t` || b == `\n` || b == `\r` || b == `;` || b == `{`
		|| b == `}` || b == `)` || b == `,`
}

fn skip_signature_quoted(s string, i int, quote u8) int {
	mut j := i + 1
	for j < s.len {
		if s[j] == `\\` {
			j += 2
			continue
		}
		if s[j] == quote {
			return j + 1
		}
		j++
	}
	return s.len
}

fn skip_signature_raw(s string, i int) int {
	mut j := i + 1
	for j < s.len {
		if s[j] == `\\` {
			j += 2
			continue
		}
		if s[j] == rune(96) {
			return j + 1
		}
		j++
	}
	return s.len
}

fn mixin_signature(doc Document, uri string, call IncludeCall, mut comp vcss.Compiler) ?string {
	if call.namespace != '' {
		path := module_path_for_namespace(doc.parsed.index, uri, call.namespace) or { return none }
		res := vcss.resolve_module_member(path, call.name, .mixin, mut comp) or { return none }
		if res.decl.signature != '' {
			return res.decl.signature
		}
		return none
	}
	if decl := vcss.find_export_declaration(doc.parsed.index.declarations, .mixin, call.name) {
		if decl.signature != '' {
			return decl.signature
		}
	}
	return none
}

// signature_params splits a signature like `@mixin m($a, $b: [1, 2])` into its
// top-level parameter labels.
fn signature_params(sig string) []string {
	open := sig.index('(') or { return []string{} }
	close := sig.last_index(')') or { return []string{} }
	if close <= open {
		return []string{}
	}
	body := sig[open + 1..close].trim_space()
	if body == '' {
		return []string{}
	}
	mut out := []string{}
	mut depth := 0
	mut start := 0
	mut i := 0
	for i < body.len {
		if next := skip_signature_opaque(body, i) {
			i = next
			continue
		}
		c := body[i]
		if c == `(` || c == `[` || c == `{` {
			depth++
		} else if c == `)` || c == `]` || c == `}` {
			if depth > 0 {
				depth--
			}
		} else if c == `,` && depth == 0 {
			out << body[start..i].trim_space()
			start = i + 1
		}
		i++
	}
	out << body[start..].trim_space()
	return out
}
