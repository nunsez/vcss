module vcss

import os
import time

// file_signature returns a cheap change detector used by the module cache,
// --watch and the LSP. It combines stat metadata with a content hash for files
// modified in the last two seconds, so same-size edits are still detected
// without reading every stable file on every poll.
pub fn file_signature(path string) string {
	st := os.stat(path) or { return 'missing' }
	mut signature := '${st.mtime}:${st.size}:${st.inode}'
	if time.now().unix() - st.mtime <= 2 {
		signature += ':${os.read_file(path) or { '' }.hash()}'
	}
	return signature
}
