module vcss

import os

// file_signature returns the change detector used by the module cache,
// --watch and the LSP. The content hash is always included: stat metadata
// alone can miss a same-size edit when the filesystem has coarse timestamps.
// Callers that only need a cheap existence check should use os.stat directly.
pub fn file_signature(path string) string {
	st := os.stat(path) or { return 'missing' }
	content := os.read_file(path) or { return 'missing' }
	return '${st.mtime}:${st.size}:${st.inode}:${content.hash()}'
}
