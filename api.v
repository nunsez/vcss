module vcss

import encoding.utf8
import os
import strings

// CompileOptions controls compile-time I/O and limits.
pub struct CompileOptions {
pub:
	// root, when set, restricts @load to this directory (including subdirs).
	root string
	// no_io disables @load entirely; only the in-memory source is compiled.
	no_io bool
	// flatten converts nested rules and `&` into flat CSS.
	flatten bool
	// indent is the CSS indentation unit; empty means two spaces unless
	// indent_set is true.
	indent     string
	indent_set bool
	// source_map requests a minimal standard source map.
	source_map bool
}

fn compile_error(filename string, cat ErrCategory, msg string) IError {
	return IError(CompileErrors{
		errors: [CompileError{
			path:     filename
			span:     Span{ line: 1, col: 1 }
			category: cat
			message:  msg
		}]
	})
}

// CompileResult is the compiled CSS plus every file read through @load.
pub struct CompileResult {
pub:
	css        string
	deps       []string
	source_map string
}

// compile compiles vcss source. `filename` is used for diagnostics and for
// resolving relative @load paths.
pub fn compile(src string, filename string) !string {
	return compile_with_options(src, filename, CompileOptions{})
}

// compile_with_options compiles vcss source with explicit I/O options.
pub fn compile_with_options(src string, filename string, opts CompileOptions) !string {
	result := compile_result(src, filename, opts)!
	return result.css
}

// compile_result compiles and returns CSS plus the dependency graph.
pub fn compile_result(src string, filename string, opts CompileOptions) !CompileResult {
	if src.len > max_source_bytes {
		return compile_error(filename, .io, 'input is too large (max ${max_source_bytes} bytes)')
	}
	mut root := opts.root
	if root != '' {
		if !os.is_dir(root) {
			return compile_error(filename, .io, '--root is not a directory: ${root}')
		}
		root = os.real_path(root)
	}
	norm := normalize_source(src)
	if !utf8.validate_str(norm) {
		return IError(CompileErrors{
			errors: [CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
				category: .lexical
				message:  'input is not valid UTF-8'
			}]
		})
	}
	lines := norm.split_into_lines()
	mut lx := new_lexer(norm, filename, 0, 1, 1, lines)
	toks := lx.tokenize()
	mut errs := lx.errors.clone()
	mut p := Parser{
		tokens:   toks
		filename: filename
		lines:    lines
	}
	items := p.parse_items(false)
	errs << p.errors
	if errs.len > 0 {
		sort_errors(mut errs)
		return IError(CompileErrors{
			errors: errs
		})
	}
	mut ctx := EvalCtx{
		filename:      filename
		lines:         lines
		scopes:        [map[string]Value{}]
		root:          root
		no_io:         opts.no_io
		flatten:       opts.flatten
		loaded_bytes:  norm.len
		mixins:        map[string]MixinDir{}
		segment_cache: map[string]CachedSegments{}
		expr_cache:    map[string]CachedExpr{}
		deps_seen:     map[string]bool{}
	}
	ctx.add_dep(filename)
	if filename != '<stdin>' && os.exists(filename) {
		ctx.load_stack << os.real_path(filename)
	}
	indent_unit := if !opts.indent_set && opts.indent == '' { '  ' } else { opts.indent }
	if !opts.flatten && !opts.source_map {
		mut b := strings.Builder{}
		ctx.emit_items(items, EvalOpts{
			container: 'root'
		}, mut b, '', indent_unit) or {
			return err
		}
		css := b.str()
		if css.len > max_output_bytes {
			return compile_error(filename, .io, 'output is too large (max ${max_output_bytes} bytes)')
		}
		return CompileResult{
			css:  css
			deps: ctx.deps
		}
	}
	mut resolved := ctx.eval_items(items, EvalOpts{
		container: 'root'
	}) or {
		return err
	}
	if opts.flatten {
		resolved = flatten(resolved, filename)!
	}
	css := serialize_with_indent(resolved, indent_unit)
	if css.len > max_output_bytes {
		return compile_error(filename, .io, 'output is too large (max ${max_output_bytes} bytes)')
	}
	mut source_map := ''
	if opts.source_map {
		source_map = build_source_map(resolved, indent_unit)
	}
	return CompileResult{
		css:        css
		deps:       ctx.deps
		source_map: source_map
	}
}

// compile_file reads and compiles a .vcss file.
pub fn compile_file(path string) !string {
	return compile_file_with_options(path, CompileOptions{})
}

// compile_file_with_options reads and compiles a .vcss file with explicit options.
pub fn compile_file_with_options(path string, opts CompileOptions) !string {
	result := compile_file_result(path, opts)!
	return result.css
}

// compile_file_result reads and compiles a .vcss file and returns its deps.
pub fn compile_file_result(path string, opts CompileOptions) !CompileResult {
	src := os.read_file(path) or {
		return IError(CompileErrors{
			errors: [CompileError{
				path:     path
				span:     Span{ line: 1, col: 1 }
				category: .io
				message:  'cannot read file: ${err.msg()}'
			}]
		})
	}
	return compile_result(src, path, opts)
}
