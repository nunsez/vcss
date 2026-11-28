module vcss

import os

// resolve_module_path resolves a @use/@forward path relative to the file that
// contains it. `vcss:` paths and absolute paths are returned unchanged.
pub fn resolve_module_path(base_file string, path string) string {
	p := path.replace('\\', '/')
	if p.starts_with('vcss:') {
		return p
	}
	if os.is_abs_path(p) || (p.len >= 3 && p[1] == `:` && p[2] == `/`) {
		return p
	}
	base := if base_file == '' || base_file == '<stdin>' {
		os.getwd()
	} else {
		os.dir(base_file)
	}
	if base == '' || base == '.' {
		return p
	}
	return os.norm_path(base.trim_right('/') + '/' + p)
}

fn (ctx &EvalCtx) resolve_load_path(p string) string {
	return resolve_module_path(ctx.filename, p)
}

fn (ctx &EvalCtx) path_within_root(p string) bool {
	if ctx.root == '' {
		return true
	}
	candidate := if os.exists(p) { os.real_path(p) } else { os.norm_path(os.abs_path(p)) }
	root := ctx.root.trim_right('/')
	return candidate == root || candidate.starts_with(root + '/')
}
