module vcss

// `\#{` is an escaped interpolation, so the brace after it opens a normal block
// and the chunker must split at the closing brace. Before the escape was
// checked, the chunker entered interpolation mode and swallowed the boundary.
fn test_escaped_interpolation_does_not_hide_chunk_boundary() {
	chunks := split_top_level_chunks('.a\\#{x}.b { y: z; }')
	assert chunks.len == 2
	assert chunks[0].text == '.a\\#{x}'
	assert chunks[1].text == '.b { y: z; }'
}

// `\\#{` is an escaped backslash followed by a real interpolation.
fn test_double_backslash_starts_interpolation() {
	chunks := split_top_level_chunks('.a\\\\#{x}.b { y: z; }')
	assert chunks.len == 1
}

fn test_is_escaped_at_counts_backslashes() {
	assert !is_escaped_at('#', 0)
	assert is_escaped_at('\\#', 1)
	assert !is_escaped_at('\\\\#', 2)
	assert is_escaped_at('\\\\\\#', 3)
}

// Raw CSS text is opaque: structural characters inside backticks must not
// split a chunk, otherwise valid raw values with `;` or `}` fail to parse.
fn test_raw_literal_semicolon_is_opaque() {
	chunks := split_top_level_chunks('$x := `color: red;`;\n.a { v: $x; }\n')
	assert chunks.len == 3
	assert chunks[0].text == '$x := `color: red;`;'
	assert chunks[1].text == '\n.a { v: $x; }'
	assert chunks[2].text == '\n'
}

fn test_raw_literal_brace_is_opaque() {
	chunks := split_top_level_chunks('.a { content: `a}b`; x: y; }\n')
	assert chunks.len == 2
	assert chunks[0].text == '.a { content: `a}b`; x: y; }'
	assert chunks[1].text == '\n'
}

fn test_raw_literal_escaped_backtick() {
	chunks := split_top_level_chunks('$x := `a\\`b;c`;\n.a { v: $x; }\n')
	assert chunks.len == 3
	assert chunks[0].text == '$x := `a\\`b;c`;'
	assert chunks[1].text == '\n.a { v: $x; }'
	assert chunks[2].text == '\n'
}

// A `//` comment is silent and may contain structural characters. The chunker
// must skip it so a `;` or `}` inside the comment cannot split a chunk.
fn test_line_comment_semicolon_is_opaque() {
	chunks := split_top_level_chunks('.a { color: red; // x; y\n}\n.b { z: w; }\n')
	assert chunks.len == 3
	assert chunks[0].text == '.a { color: red; // x; y\n}'
	assert chunks[1].text == '\n.b { z: w; }'
	assert chunks[2].text == '\n'
}

fn test_line_comment_brace_is_opaque() {
	chunks := split_top_level_chunks('.a { color: red; // }\n}\n')
	assert chunks.len == 2
	assert chunks[0].text == '.a { color: red; // }\n}'
}

// `//` inside `url(...)` is part of the URL, not a comment.
fn test_line_comment_inside_url_does_not_swallow_chunk() {
	chunks := split_top_level_chunks('.a { background: url(http://x); color: red; }\n')
	assert chunks.len == 2
	assert chunks[0].text == '.a { background: url(http://x); color: red; }'
}
