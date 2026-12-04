module langserver

fn test_document_cache_order_tracks_lru() {
	mut cache := new_document_cache()
	mut text := ''
	for i in 0 .. 100 {
		text = 'a { color: red; /* ${i} */ }\n'
		cache.document('file:///x.vcss', text, i + 1)
	}
	assert cache.entries.len == 1
	assert cache.order == ['file:///x.vcss']
	assert cache.bytes == text.len
}

fn test_document_rune_line_is_lazy() {
	doc := new_document('file:///x.vcss', '.a { color: red; }\n', 1, 0)
	assert doc.rune_line(0).len == '.a { color: red; }'.len
	assert doc.rune_line(-1).len == 0
	assert doc.rune_line(99).len == 0
}

fn test_document_cache_evicts_over_byte_budget() {
	mut cache := new_document_cache()
	cache.document('file:///a.vcss', 'a { color: red; }\n', 1)
	cache.bytes = max_document_cache_bytes - 1
	cache.document('file:///b.vcss', 'b { color: blue; }\n', 1)
	assert 'file:///a.vcss' !in cache.entries
	assert 'file:///b.vcss' in cache.entries
}
