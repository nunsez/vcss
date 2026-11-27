module vcss

import os

// file_signature returns a cheap change detector for a file.
// Windows currently falls back to V's second-resolution stat.
pub fn file_signature(path string) string {
	st := os.stat(path) or { return 'missing' }
	return '${st.mtime}:${st.size}:${st.inode}'
}
