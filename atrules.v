module vcss

// atrules.v is a name table only; it does not affect parsing or the AST shape.

// Group at-rules from §8: declarations directly inside them are only valid
// when a rule ancestor exists.
const group_atrules = ['media', 'supports', 'container', 'layer', 'scope', 'starting-style']!

// is_group_atrule reports whether a name is a group at-rule: one whose body
// holds rules rather than declarations unless a rule ancestor exists.
pub fn is_group_atrule(name string) bool {
	return name.to_lower() in group_atrules
}

// css_prelude_atrules are CSS at-rules that must stay in the entry file's
// prelude, before style rules and @use. Names are lowercase and without `@`.
pub const css_prelude_atrules = ['charset', 'import', 'namespace']!

// is_css_prelude_atrule reports whether text starts with one of the
// placement-sensitive CSS prelude at-rules. The leading `@` is optional and
// arguments after the keyword are ignored.
pub fn is_css_prelude_atrule(text string) bool {
	mut i := 0
	if i < text.len && text[i] == `@` {
		i++
	}
	mut end := i
	for end < text.len && is_css_ident_char(text[end]) {
		end++
	}
	return text[i..end].to_lower() in css_prelude_atrules
}
