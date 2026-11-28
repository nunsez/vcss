module vcss

import os
import time

// portable_file_signature is the platform-independent change detector used by
// the module cache, --watch and the LSP. It combines stat metadata with a
// content hash for files modified in the last two seconds, so same-size edits
// are still detected without reading every stable file on every poll.
fn portable_file_signature(path string) string {
	st := os.stat(path) or { return 'missing' }
	mut signature := '${st.mtime}:${st.size}:${st.inode}'
	if time.now().unix() - st.mtime <= 2 {
		signature += ':${os.read_file(path) or { '' }.hash()}'
	}
	return signature
}
