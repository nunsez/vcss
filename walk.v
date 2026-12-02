module vcss

import os

// CollectFilesOptions bounds a tooling directory walk. The walker is shared by
// lint, workspace tooling and completion so symlink handling, hidden entries,
// extension matching and file limits cannot drift between features.
@[params]
pub struct CollectFilesOptions {
pub:
	roots           []string
	extensions      []string = ['.vcss']
	max_depth       int      = 32
	max_files       int      = 20000
	skip_hidden     bool     = true
	follow_symlinks bool
	skip_dirs       []string = ['.git', '.hg', '.svn', 'node_modules']
}

pub struct CollectFilesResult {
pub:
	paths     []string
	truncated bool
}

// collect_files walks roots and returns matching files. Directories are
// visited once by real path, so symlink cycles cannot recurse even when
// follow_symlinks is enabled. A truncated result means the caller must report
// the limit instead of treating the partial list as complete.
pub fn collect_files(opts CollectFilesOptions) CollectFilesResult {
	mut extensions := []string{cap: opts.extensions.len}
	for ext in opts.extensions {
		extensions << ext.to_lower()
	}
	mut skip_dirs := map[string]bool{}
	for name in opts.skip_dirs {
		skip_dirs[name] = true
	}
	mut out := []string{}
	mut seen := map[string]bool{}
	mut seen_dirs := map[string]bool{}
	mut queue := []string{cap: opts.roots.len}
	for root in opts.roots {
		queue << os.norm_path(os.abs_path(root))
	}
	mut truncated := false
	mut cursor := 0
	for cursor < queue.len {
		path := queue[cursor]
		cursor++
		if os.is_dir(path) {
			real := os.real_path(path)
			if real in seen_dirs {
				continue
			}
			seen_dirs[real] = true
			if opts.max_depth > 0 && directory_depth(path, opts.roots) >= opts.max_depth {
				continue
			}
			for name in os.ls(path) or { []string{} } {
				if opts.skip_hidden && name.starts_with('.') {
					continue
				}
				full := os.join_path(path, name)
				if !opts.follow_symlinks && os.is_link(full) {
					continue
				}
				if os.is_dir(full) {
					if name in skip_dirs {
						continue
					}
					queue << full
					continue
				}
				if !file_matches(full, extensions) {
					continue
				}
				key := os.norm_path(os.abs_path(full))
				if key in seen {
					continue
				}
				if opts.max_files > 0 && out.len >= opts.max_files {
					truncated = true
					break
				}
				seen[key] = true
				out << key
			}
			if truncated {
				break
			}
			continue
		}
		if !file_matches(path, extensions) {
			continue
		}
		key := os.norm_path(os.abs_path(path))
		if key in seen {
			continue
		}
		if opts.max_files > 0 && out.len >= opts.max_files {
			truncated = true
			break
		}
		seen[key] = true
		out << key
	}
	out.sort()
	return CollectFilesResult{
		paths:     out
		truncated: truncated
	}
}

fn file_matches(path string, extensions []string) bool {
	ext := os.file_ext(path).to_lower()
	return ext in extensions
}

// directory_depth is the number of path components below the matching root.
// Roots themselves have depth 0; an unrelated root is treated as depth 0.
fn directory_depth(path string, roots []string) int {
	norm := os.norm_path(path)
	for root in roots {
		base := os.norm_path(os.abs_path(root))
		if norm == base {
			return 0
		}
		prefix := base + os.path_separator
		if norm.starts_with(prefix) {
			rel := norm[prefix.len..]
			if rel == '' {
				return 0
			}
			return rel.count(os.path_separator) + 1
		}
	}
	return 0
}

// is_css_path reports whether path has the .css extension, case-insensitively.
// Pure CSS files are data for vcss tooling, not LSP or lint targets.
pub fn is_css_path(path string) bool {
	return os.file_ext(path).to_lower() == '.css'
}
