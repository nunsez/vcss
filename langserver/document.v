module langserver

import vcss

// Document is one open LSP document: text, line/column caches and a single
// parsed representation shared by diagnostics, hover, definition and
// completion.
struct Document {
	uri       string
	version   int
	hash      int
	text      string
	lines     []string
	runes     [][]rune
	parsed    vcss.ParsedSource
	code_mask []bool
}

struct DocumentCache {
mut:
	entries map[string]Document
}

fn new_document_cache() DocumentCache {
	return DocumentCache{
		entries: map[string]Document{}
	}
}

fn new_document(uri string, text string, version int, hash int) Document {
	parsed := vcss.parse_source(text, uri_path(uri))
	lines := if parsed.lines.len > 0 { parsed.lines } else { text.split_into_lines() }
	mut runes := [][]rune{cap: lines.len}
	for line in lines {
		runes << line.runes()
	}
	mask_src := if parsed.norm.len > 0 { parsed.norm } else { text }
	return Document{
		uri:       uri
		version:   version
		hash:      hash
		text:      text
		lines:     lines
		runes:     runes
		parsed:    parsed
		code_mask: vcss.build_code_mask(mask_src)
	}
}

fn (mut c DocumentCache) document(uri string, text string, version int) Document {
	hash := text.hash()
	if entry := c.entries[uri] {
		if entry.version == version && entry.hash == hash {
			return entry
		}
	}
	doc := new_document(uri, text, version, hash)
	c.entries[uri] = doc
	return doc
}

fn (mut c DocumentCache) remove(uri string) {
	c.entries.delete(uri)
}
