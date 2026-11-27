module vcss

import encoding.utf8
import os

struct LoadedFile {
	path  string
	norm  string
	lines []string
	real  string
	raw   bool
}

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

fn (ctx &EvalCtx) load_missing_err(n LoadDir, resolved string, reason string) IError {
	mut msg := 'cannot read file "${resolved}": ${reason}'
	if !resolved.to_lower().ends_with('.vcss') && os.exists(resolved + '.vcss') {
		msg += '; did you mean "${resolved}.vcss"?'
	}
	return ctx.err(n.span, .io, msg)
}

fn (mut ctx EvalCtx) prepare_load(n LoadDir) !LoadedFile {
	if ctx.no_io {
		return ctx.err(n.span, .io, '@load is disabled (--no-io)')
	}
	resolved := ctx.resolve_load_path(n.path)
	if !ctx.path_within_root(resolved) {
		return ctx.err(n.span, .io, 'path "${resolved}" is outside --root')
	}
	ctx.add_dep(resolved)
	ext := os.file_ext(resolved).to_lower()
	src := os.read_file(resolved) or { return ctx.load_missing_err(n, resolved, err.msg()) }
	if ctx.loaded_bytes + src.len > max_loaded_bytes {
		return ctx.err(n.span, .io, 'total @load size exceeds ${max_loaded_bytes} bytes')
	}
	ctx.loaded_bytes += src.len
	norm := normalize_source(src)
	if !utf8.validate_str(norm) {
		return ctx.err(n.span, .io, 'file "${resolved}" is not valid UTF-8')
	}
	if ext != '.vcss' {
		return LoadedFile{
			path: resolved
			norm: norm
			raw:  true
		}
	}
	real := os.real_path(resolved)
	for f in ctx.load_stack {
		if f == real {
			return ctx.err(n.span, .io, 'include cycle detected: "${resolved}"')
		}
	}
	if ctx.load_stack.len >= 64 {
		return ctx.err(n.span, .io, 'maximum @load depth (64) exceeded')
	}
	return LoadedFile{
		path:  resolved
		norm:  norm
		lines: norm.split_into_lines()
		real:  real
	}
}

fn (mut ctx EvalCtx) enter_load(lf LoadedFile) (string, []string) {
	old_filename := ctx.filename
	old_lines := ctx.lines
	ctx.filename = lf.path
	ctx.lines = lf.lines
	ctx.load_stack << lf.real
	return old_filename, old_lines
}

fn (mut ctx EvalCtx) leave_load(old_filename string, old_lines []string) {
	ctx.load_stack.pop()
	ctx.filename = old_filename
	ctx.lines = old_lines
}

fn (mut ctx EvalCtx) handle_load(n LoadDir, opts EvalOpts) ![]Node {
	lf := ctx.prepare_load(n)!
	if lf.raw {
		return [Node(RawNode{
			span: n.span
			text: lf.norm
		})]
	}
	mut lx := new_lexer(lf.norm, lf.path, 0, 1, 1, lf.lines)
	toks := lx.tokenize()
	mut errs := lx.errors.clone()
	mut p := Parser{
		tokens:   toks
		filename: lf.path
		lines:    lf.lines
	}
	items := p.parse_items(false)
	errs << p.errors
	if errs.len > 0 {
		sort_errors(mut errs)
		return IError(CompileErrors{
			errors: errs
		})
	}
	old_filename, old_lines := ctx.enter_load(lf)
	res := ctx.eval_items(items, opts) or {
		ctx.leave_load(old_filename, old_lines)
		return err
	}
	ctx.leave_load(old_filename, old_lines)
	return res
}

fn (mut ctx EvalCtx) emit_load(mut e Emitter, n LoadDir, opts EvalOpts, pad string) ! {
	lf := ctx.prepare_load(n)!
	if lf.raw {
		if e.flatten && e.frames.len > 0 {
			e.add_flat_entry(FlatEntry{
				text: lf.norm
				span: n.span
			})
		} else {
			e.write(lf.norm)
		}
		return
	}
	old_filename, old_lines := ctx.enter_load(lf)
	for idx, chunk in split_top_level_chunks(lf.norm) {
		if idx > 0 && idx % 384 == 0 {
			gc_collect()
		}
		if chunk.text.trim_space() == '' {
			continue
		}
		items, mut errs := parse_chunk(chunk, lf.path, lf.lines)
		if errs.len > 0 {
			sort_errors(mut errs)
			ctx.leave_load(old_filename, old_lines)
			return IError(CompileErrors{
				errors: errs
			})
		}
		e.emit_items(mut ctx, items, opts, pad) or {
			ctx.leave_load(old_filename, old_lines)
			return err
		}
	}
	ctx.leave_load(old_filename, old_lines)
}
