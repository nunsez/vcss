module vcss

import os

// file_signature returns the change detector used by the module cache,
// --watch and the LSP. The content hash is authoritative: stat metadata alone
// can miss a same-size edit when the filesystem has coarse timestamps.
// Callers that only need a cheap existence check should use os.stat directly.
pub fn file_signature(path string) SourceSig {
	st := os.stat(path) or { return missing_sig }
	if st.size > max_source_bytes {
		return missing_sig
	}
	content := os.read_file(path) or { return missing_sig }
	return disk_sig(st, content)
}

// disk_sig builds a disk signature from stat metadata and already-read content.
fn disk_sig(st os.Stat, content string) SourceSig {
	return SourceSig{
		origin: .disk
		hash:   content.hash().str()
		mtime:  st.mtime
		size:   st.size
	}
}
