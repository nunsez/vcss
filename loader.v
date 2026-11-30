module vcss

import os

// resolve_module_path resolves a @use/@forward path relative to the file that
// contains it. `vcss:` paths and absolute paths are returned unchanged. The
// result is normalized to the native path separator, so the same module always
// maps to the same key.
pub fn resolve_module_path(base_file string, path string) string {
	if path.starts_with('vcss:') {
		return path
	}
	slashed := path.replace('\\', '/')
	if os.is_abs_path(path) || (slashed.len >= 3 && slashed[1] == `:` && slashed[2] == `/`) {
		return os.norm_path(path)
	}
	base := if base_file == '' || base_file == '<stdin>' {
		os.getwd()
	} else {
		os.dir(base_file)
	}
	if base == '' || base == '.' {
		return os.norm_path(path)
	}
	return os.norm_path(os.join_path(base, path))
}

fn (ctx &EvalCtx) resolve_load_path(p string) string {
	return resolve_module_path(ctx.filename, p)
}

// path_within_root reports whether p is root itself or lives under it. Paths
// are compared in slash form because Windows uses `\` natively while --root is
// usually written with `/`; the comparison is case-insensitive on Windows,
// where the filesystem is.
fn path_within_root(root string, p string) bool {
	if root == '' {
		return true
	}
	candidate := os.to_slash(if os.exists(p) {
		os.real_path(p)
	} else {
		os.norm_path(os.abs_path(p))
	})
	base := os.to_slash(os.norm_path(root)).trim_right('/')
	$if windows {
		c := candidate.to_lower()
		r := base.to_lower()
		return c == r || c.starts_with(r + '/')
	}
	return candidate == base || candidate.starts_with(base + '/')
}

fn (ctx &EvalCtx) path_within_root(p string) bool {
	return path_within_root(ctx.root, p)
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
	mut fs := provider_or_disk(opts.fs)
	mut out := []string{}
	mut seen := map[string]bool{}
	mut queued := map[string]bool{}
	mut texts := map[string]string{}
	mut queue := []string{}
	root := if opts.root != '' && os.is_dir(opts.root) {
		os.real_path(opts.root)
	} else if opts.root != '' {
		os.norm_path(os.abs_path(opts.root))
	} else {
		''
	}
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
		current := queue[i]
		i++
		text := texts[current] or { fs.load(current) or { Source{} }.text }
		if text == '' {
			continue
		}
		parsed := parse_source(text, current)
		mut refs := []string{}
		for u in parsed.index.uses {
			refs << u.path
		}
		for f in parsed.index.forwards {
			refs << f.path
		}
		for ref in refs {
			if ref.starts_with('vcss:') {
				continue
			}
			resolved := resolve_module_path(current, ref)
			if !path_within_root(root, resolved) {
				continue
			}
			if resolved !in seen {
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
