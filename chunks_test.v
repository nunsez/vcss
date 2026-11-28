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
