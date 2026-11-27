module vcss

import os

fn (ctx &EvalCtx) base_dir() string {
	if ctx.filename == '<stdin>' {
		return os.getwd()
	}
	return os.dir(ctx.filename)
}

fn (ctx &EvalCtx) resolve_load_path(p string) string {
	path := p.replace('\\', '/')
	if path.starts_with('/')
		|| (path.len >= 3 && path[1] == `:` && path[2] == `/`) {
		return path
	}
	base := ctx.base_dir()
	if base == '' || base == '.' {
		return path
	}
	return base.trim_right('/') + '/' + path
}

fn (ctx &EvalCtx) path_within_root(p string) bool {
	if ctx.root == '' {
		return true
	}
	candidate := if os.exists(p) { os.real_path(p) } else { os.norm_path(os.abs_path(p)) }
	root := ctx.root.trim_right('/')
	return candidate == root || candidate.starts_with(root + '/')
}
