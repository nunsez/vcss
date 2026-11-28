module vcss

// ParsedSource is a parsed document that can be indexed, checked or compiled
// without reparsing. Lines are normalized (LF) and shared with the parser.
// `index` is populated by parse_source and is empty for compile-only parses.
pub struct ParsedSource {
pub:
	filename string
	index    SourceIndex
	errors   []CompileError
	lines    []string
mut:
	chunks [][]Node
}
