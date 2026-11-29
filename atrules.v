module vcss

// atrules.v is a name table only; it does not affect parsing or the AST shape.

// Group at-rules from §8: declarations directly inside them are only valid
// when a rule ancestor exists.
const group_atrules = ['media', 'supports', 'container', 'layer', 'scope', 'starting-style']!

fn is_group_atrule(name string) bool {
	return name.to_lower() in group_atrules
}
