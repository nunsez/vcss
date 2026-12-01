module vcss

// Pragma holds the per-file directives parsed from the header of a document.
// Fields are typed option values (`?bool`, `?string`, ...): a field is applied
// by Pragma.apply, which is the only place that maps directives to behaviour.
// A directive does not have to correspond to a CompileOptions field.
pub struct Pragma {
pub mut:
	// flatten converts nested rules and `&` into flat CSS for this file.
	flatten ?bool
}

// is_empty reports whether the document declares no directives.
pub fn (p Pragma) is_empty() bool {
	$for f in Pragma.fields {
		if _ := p.$(f.name) {
			return false
		}
	}
	return true
}

// ParsedSource is a parsed document that can be indexed, checked or compiled
// without reparsing. Lines are normalized (LF) and shared with the parser.
// `index` is populated by parse_source and is empty for compile-only parses.
pub struct ParsedSource {
pub:
	filename string
	index    SourceIndex
	errors   []CompileError
	// warnings holds header-directive diagnostics; compile-time warnings are
	// returned by CompileResult.
	warnings []CompileWarning
	// pragma holds the header directives that affect compilation.
	pragma Pragma
	// norm is the normalized source (LF line endings, no BOM).
	norm  string
	lines []string
mut:
	chunks [][]Node
}
