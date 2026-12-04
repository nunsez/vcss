module langserver

import vcss

// Document is one open LSP document: text, line/column caches and a single
// parsed representation shared by diagnostics, hover, definition and
// completion.
struct Document {
	uri string
mut:
	version   int
	hash      int
	text      string
	lines     []string
	runes     [][]rune
	parsed    vcss.ParsedSource
	code_mask []bool
}

const max_document_cache_entries = 256

struct DocumentCache {
mut:
	entries map[string]Document
	order   []string
}

fn new_document_cache() DocumentCache {
	return DocumentCache{
		entries: map[string]Document{}
	}
}

fn new_document(uri string, text string, version int, hash int) Document {
	if text.len > vcss.max_source_bytes {
		path := uri_path(uri)
		parsed := vcss.ParsedSource{
			filename: path
			errors:   [vcss.CompileError{
				path:     path
				span:     vcss.Span{
					line: 1
					col:  1
				}
				category: .limit
				message:  'document is too large (max ${vcss.max_source_bytes} bytes)'
			}]
		}
		return Document{
			uri:     uri
			version: version
			hash:    hash
			text:    text
			parsed:  parsed
		}
	}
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
	if entry := c.entries[uri] {
		if entry.version == version {
			return entry
		}
	}
	hash := text.hash()
	if entry := c.entries[uri] {
		if entry.hash == hash {
			mut updated := entry
			updated.version = version
			c.entries[uri] = updated
			return updated
		}
	}
	doc := new_document(uri, text, version, hash)
	if c.entries.len >= max_document_cache_entries {
		mut evict := ''
		for key in c.order {
			if key in c.entries {
				evict = key
				break
			}
		}
		if evict == '' {
			for key, _ in c.entries {
				evict = key
				break
			}
		}
		if evict != '' {
			c.entries.delete(evict)
			c.order = c.order.filter(it != evict)
		}
	}
	c.entries[uri] = doc
	c.order << uri
	return doc
}

fn (mut c DocumentCache) remove(uri string) {
	c.entries.delete(uri)
	c.order = c.order.filter(it != uri)
}
