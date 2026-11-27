module vcss

// Group at-rules from §12: declarations directly inside them are only valid
// when a rule ancestor exists.
const group_atrules = ['media', 'supports', 'container', 'layer', 'scope']!

fn is_group_atrule(name string) bool {
	return name.to_lower() in group_atrules
}

// atrules.v is intentionally just a name table; it does not affect parsing or
// the AST shape (see §4).
