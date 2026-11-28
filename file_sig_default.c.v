module vcss

// file_signature returns a cheap change detector for a file.
pub fn file_signature(path string) string {
	return portable_file_signature(path)
}
