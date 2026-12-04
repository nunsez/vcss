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
	// aliases maps an explicit `name:` prefix to a directory. No globbing and
	// no extension guessing: `tokens:colors.vcss` is the only accepted form.
	aliases map[string]string
}

// norm_virtual_path normalises a path that belongs to a virtual tree. Such a
// path is a logical name, not an OS path: the result always uses `/` as the
// separator, so the same tree resolves identically on Windows and POSIX and
// provider keys written with `/` keep matching. No filesystem call is made.
fn norm_virtual_path(path string) string {
	// os.norm_path resolves `.`, `..` and repeated separators; undo its
	// platform-specific separator so Windows keys stay in slash form.
	return os.norm_path(path.replace('\\', '/')).replace('\\', '/')
}

// canonical_path normalises a path into the key used by the module registry,
// the module cache and `@use` resolution. Disk mode resolves symlinks so the
// same file always maps to one key; virtual mode never touches the filesystem
// and keeps a platform-independent slash form.
pub fn canonical_path(path string, virtual bool) string {
	if virtual {
		return norm_virtual_path(path)
	}
	return if os.exists(path) { os.real_path(path) } else { os.norm_path(os.abs_path(path)) }
}

// normalize_path normalises a path according to the provider mode it belongs
// to: the native separator for disk paths, the slash form for virtual ones.
fn normalize_path(path string, virtual bool) string {
	return if virtual { norm_virtual_path(path) } else { os.norm_path(path) }
}

// resolve_module_path resolves a @use/@forward path relative to the file that
// contains it. `vcss:` paths and absolute paths are returned unchanged. The
// result is normalized to the native path separator, so the same module always
// maps to the same key. In virtual mode the separator is always `/`: virtual
// paths are logical names and must not depend on the host platform.
pub fn resolve_module_path(base_file string, path string, opts PathOptions) string {
	if path.starts_with('vcss:') {
		return path
	}
	slashed := path.replace('\\', '/')
	colon := slashed.index(':') or { -1 }
	if colon > 0 {
		key := slashed[..colon]
		if key in opts.aliases {
			rest := slashed[colon + 1..]
			return normalize_path(os.join_path(opts.aliases[key], rest), opts.virtual)
		}
	}
	if os.is_abs_path(path) || (slashed.len >= 3 && slashed[1] == `:` && slashed[2] == `/`) {
		return normalize_path(path, opts.virtual)
	}
	base := if base_file == '' || base_file == '<stdin>' {
		if opts.virtual { '' } else { os.getwd() }
	} else {
		os.dir(base_file)
	}
	if base == '' || base == '.' {
		return normalize_path(path, opts.virtual)
	}
	return normalize_path(os.join_path(base, path), opts.virtual)
}

fn (ctx &EvalCtx) resolve_load_path(p string) string {
	return resolve_module_path(ctx.filename, p, virtual: ctx.virtual, aliases: ctx.aliases)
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

// DependencyGraph is the result of collect_dependency_graph. A truncated graph
// is partial: callers must not treat it as a complete rebuild set.
pub struct DependencyGraph {
pub:
	paths     []string
	truncated bool
}

// collect_dependencies returns just the paths from collect_dependency_graph.
pub fn collect_dependencies(src string, filename string, opts CompileOptions) []string {
	return collect_dependency_graph(src, filename, opts).paths
}

// collect_dependency_graph returns the dependency graph of a document without
// compiling it. Paths are resolved like `@use`/`@forward`: built-in `vcss:*`
// modules are skipped, missing files are kept so tooling can wait for them,
// and raw CSS modules are listed without being parsed. `@import` is CSS
// passthrough and is deliberately not a dependency edge. `root` is enforced:
// paths outside it are skipped. The result is deduplicated and starts with
// `filename` unless it is stdin. Parse errors are tolerated: the graph is
// best-effort, which is what incremental rebuilders need after a failed
// compilation. Hitting max_dependency_files or max_loaded_bytes sets
// `truncated` instead of silently returning a complete-looking partial graph.
pub fn collect_dependency_graph(src string, filename string, opts CompileOptions) DependencyGraph {
	fs := provider_or_disk(opts.fs)
	virtual := fs.is_virtual()
	mut out := []string{}
	mut seen := map[string]bool{}
	mut queued := map[string]bool{}
	mut texts := map[string]string{}
	mut queue := []string{}
	mut loaded_bytes := 0
	mut truncated := false
	max_deps := opts.limit_dependency_files()
	max_bytes := opts.limit_loaded_bytes()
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
		if out.len >= max_deps {
			truncated = true
			break
		}
		current := queue[i]
		i++
		text := texts[current] or { load_dependency_text(fs, current) }
		if text == '' {
			continue
		}
		loaded_bytes += text.len
		if loaded_bytes > max_bytes {
			truncated = true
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
			resolved := resolve_module_path(current, ref, virtual: virtual, aliases: opts.aliases)
			if !path_within_root(root, resolved, virtual) {
				continue
			}
			if resolved !in seen {
				if out.len >= max_deps {
					truncated = true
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
	return DependencyGraph{
		paths:     out
		truncated: truncated
	}
}
