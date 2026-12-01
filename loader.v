module vcss

import os

// PathOptions tunes path resolution. The struct is `@[params]`, so callers
// that do not care about virtual trees keep calling
// `resolve_module_path(base, path)`.
@[params]
pub struct PathOptions {
pub:
	// virtual disables every filesystem call: paths are normalised as strings
	// and a relative path with an empty base is returned as-is instead of being
	// anchored to the process working directory.
	virtual bool
}

// canonical_path normalises a path into the key used by the module registry,
// the module cache and `@use` resolution. Disk mode resolves symlinks so the
// same file always maps to one key; virtual mode never touches the filesystem.
fn canonical_path(path string, virtual bool) string {
	if virtual {
		return os.norm_path(path)
	}
	return if os.exists(path) { os.real_path(path) } else { os.norm_path(os.abs_path(path)) }
}

// resolve_module_path resolves a @use/@forward path relative to the file that
// contains it. `vcss:` paths and absolute paths are returned unchanged. The
// result is normalized to the native path separator, so the same module always
// maps to the same key.
pub fn resolve_module_path(base_file string, path string, opts PathOptions) string {
	if path.starts_with('vcss:') {
		return path
	}
	slashed := path.replace('\\', '/')
	if os.is_abs_path(path) || (slashed.len >= 3 && slashed[1] == `:` && slashed[2] == `/`) {
		return os.norm_path(path)
	}
	base := if base_file == '' || base_file == '<stdin>' {
		if opts.virtual { '' } else { os.getwd() }
	} else {
		os.dir(base_file)
	}
	if base == '' || base == '.' {
		return os.norm_path(path)
	}
	return os.norm_path(os.join_path(base, path))
}

fn (ctx &EvalCtx) resolve_load_path(p string) string {
	return resolve_module_path(ctx.filename, p, virtual: ctx.virtual)
}

// path_within_root reports whether p is root itself or lives under it. Paths
// are compared in slash form because Windows uses `\` natively while --root is
// usually written with `/`; the comparison is case-insensitive on Windows,
// where the filesystem is. In virtual mode both sides are normalised as plain
// strings: whether the root exists on disk must not change the result.
fn path_within_root(root string, p string, virtual bool) bool {
	if root == '' {
		return true
	}
	candidate := os.to_slash(canonical_path(p, virtual))
	base := os.to_slash(os.norm_path(root)).trim_right('/')
	$if windows {
		c := candidate.to_lower()
		r := base.to_lower()
		return c == r || c.starts_with(r + '/')
	}
	return candidate == base || candidate.starts_with(base + '/')
}

fn (ctx &EvalCtx) path_within_root(p string) bool {
	return path_within_root(ctx.root, p, ctx.virtual)
}

fn load_dependency_text(fs SourceProvider, path string) string {
	if size := fs.size(path) {
		if size > max_source_bytes {
			return ''
		}
	}
	return fs.load(path) or { Source{} }.text
}

// collect_dependencies returns the dependency graph of a document without
// compiling it. Paths are resolved like `@use`/`@forward`: built-in `vcss:*`
// modules are skipped, missing files are kept so watch tools can wait for them,
// and raw CSS modules are listed without being parsed. `root` is enforced:
// paths outside it are skipped. The result is deduplicated and starts with
// `filename` unless it is stdin. Parse errors are tolerated: the graph is
// best-effort, which is what incremental rebuilders need after a failed
// compilation.
pub fn collect_dependencies(src string, filename string, opts CompileOptions) []string {
	fs := provider_or_disk(opts.fs)
	virtual := fs.is_virtual()
	mut out := []string{}
	mut seen := map[string]bool{}
	mut queued := map[string]bool{}
	mut texts := map[string]string{}
	mut queue := []string{}
	mut loaded_bytes := 0
	root := if opts.root != '' { canonical_path(opts.root, virtual) } else { '' }
	start := if filename == '' { '<stdin>' } else { filename }
	if start != '<stdin>' {
		seen[start] = true
		out << start
	}
	queued[start] = true
	queue << start
	texts[start] = src
	mut i := 0
	for i < queue.len {
		if out.len >= max_dependency_files {
			break
		}
		current := queue[i]
		i++
		text := texts[current] or { load_dependency_text(fs, current) }
		if text == '' {
			continue
		}
		loaded_bytes += text.len
		if loaded_bytes > max_loaded_bytes {
			break
		}
		directives := source_directives(text, current)
		mut refs := []string{}
		for u in directives.uses {
			refs << u.path
		}
		for f in directives.forwards {
			refs << f.path
		}
		for ref in refs {
			if ref.starts_with('vcss:') {
				continue
			}
			resolved := resolve_module_path(current, ref, virtual: virtual)
			if !path_within_root(root, resolved, virtual) {
				continue
			}
			if resolved !in seen {
				if out.len >= max_dependency_files {
					break
				}
				seen[resolved] = true
				out << resolved
			}
			if resolved in queued || os.file_ext(resolved).to_lower() != '.vcss' {
				continue
			}
			queued[resolved] = true
			queue << resolved
		}
	}
	return out
}
