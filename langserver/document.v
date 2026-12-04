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
	parsed    vcss.ParsedSource
	code_mask []bool
}

const max_document_cache_entries = 256
const max_document_cache_bytes = 64 * 1024 * 1024

// rune_line decodes one line on demand. Keeping a per-document [][]rune matrix
// for every open file multiplies memory by up to 4x; LSP requests need at most
// one or two lines at a time.
fn (doc Document) rune_line(line int) []rune {
	if line < 0 || line >= doc.lines.len {
		return []rune{}
	}
	return doc.lines[line].runes()
}

struct DocumentCache {
mut:
	entries map[string]Document
	order   []string
	bytes   int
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
	mask_src := if parsed.norm.len > 0 { parsed.norm } else { text }
	return Document{
		uri:       uri
		version:   version
		hash:      hash
		text:      text
		lines:     lines
		parsed:    parsed
		code_mask: vcss.build_code_mask(mask_src)
	}
}

fn (mut c DocumentCache) document(uri string, text string, version int) Document {
	if entry := c.entries[uri] {
		if entry.version == version {
			c.touch(uri)
			return entry
		}
	}
	hash := text.hash()
	if entry := c.entries[uri] {
		if entry.hash == hash {
			mut updated := entry
			updated.version = version
			c.entries[uri] = updated
			c.touch(uri)
			return updated
		}
	}
	doc := new_document(uri, text, version, hash)
	if old := c.entries[uri] {
		c.bytes -= old.text.len
		c.entries.delete(uri)
	}
	for c.entries.len >= max_document_cache_entries || (c.bytes + doc.text.len > max_document_cache_bytes && c.entries.len > 0) {
		if !c.evict_lru() {
			break
		}
	}
	c.entries[uri] = doc
	c.bytes += doc.text.len
	c.touch(uri)
	return doc
}

fn (mut c DocumentCache) touch(uri string) {
	c.order = c.order.filter(it != uri)
	c.order << uri
}

fn (mut c DocumentCache) evict_lru() bool {
	for key in c.order {
		if entry := c.entries[key] {
			c.entries.delete(key)
			c.bytes -= entry.text.len
			c.order = c.order.filter(it != key)
			return true
		}
	}
	for key, entry in c.entries {
		c.entries.delete(key)
		c.bytes -= entry.text.len
		c.order = c.order.filter(it != key)
		return true
	}
	return false
}

fn (mut c DocumentCache) remove(uri string) {
	if entry := c.entries[uri] {
		c.bytes -= entry.text.len
	}
	c.entries.delete(uri)
	c.order = c.order.filter(it != uri)
}
