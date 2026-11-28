module vcss

import encoding.utf8
import os

// CompileOptions controls compile-time I/O and limits.
pub struct CompileOptions {
pub:
	// root, when set, restricts @use/@forward to this directory (including subdirs).
	root string
	// no_io disables file modules; only the in-memory source is compiled.
	no_io bool
	// flatten converts nested rules and `&` into flat CSS.
	flatten bool
	// indent is the CSS indentation unit; empty means two spaces unless
	// indent_set is true.
	indent     string
	indent_set bool
	// source_map requests a minimal standard source map.
	source_map bool
	// cache, when set, reuses evaluated modules across compilations.
	cache ?&ModuleCache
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

// CompileResult is the compiled CSS plus every file read through @use/@forward.
pub struct CompileResult {
pub:
	css           string
	deps          []string
	source_map    string
	warnings      []string
	warning_items []CompileWarning
}

// compile compiles vcss source. `filename` is used for diagnostics and for
// resolving relative @use/@forward paths.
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
	mut ctx := EvalCtx{
		filename:          filename
		lines:             lines
		scopes:            [map[string]Value{}]
		root:              root
		no_io:             opts.no_io
		flatten:           opts.flatten
		mixins:            map[string]MixinDir{}
		segment_cache:     map[string]CachedSegments{}
		expr_cache:        map[string]CachedExpr{}
		deps_seen:         map[string]bool{}
		registry:          &ModuleRegistry{
			modules: map[string]Module{}
			emitted: map[string]bool{}
		}
		uses:              map[string]string{}
		forwarded_exports: map[string]ModuleExport{}
		module_deps:       []string{}
		incoming_config:   map[string]Value{}
		consumed_config:   map[string]bool{}
		emit_module_css:   true
		track_source_map:  opts.source_map
		cache:             opts.cache
	}
	ctx.add_dep(filename)
	if filename != '<stdin>' && os.exists(filename) {
	}
	indent_unit := if !opts.indent_set && opts.indent == '' { '  ' } else { opts.indent }
	ctx.indent_unit = indent_unit
	mut emitter := Emitter{
		indent_unit: indent_unit
		flatten:     opts.flatten
		track_map:   opts.source_map
	}
	for idx, chunk in split_top_level_chunks(norm) {
		if idx > 0 && idx % 384 == 0 {
			gc_collect()
		}
		if chunk.text.trim_space() == '' {
			continue
		}
		items, mut errs := parse_chunk(chunk, filename, lines)
		if errs.len > 0 {
			sort_errors(mut errs)
			return IError(CompileErrors{
				errors: errs
			})
		}
		emitter.emit_items(mut ctx, items, EvalOpts{
			container: 'root'
		}, '') or {
			return err
		}
	}
	emitter.finish()
	css := emitter.b.str()
	if css.len > max_output_bytes {
		return compile_error(filename, .io, 'output is too large (max ${max_output_bytes} bytes)')
	}
	mut source_map := ''
	if opts.source_map {
		source_map = build_source_map(emitter.entries, emitter.pos.line + 1)
	}
	return CompileResult{
		css:           css
		deps:          ctx.deps
		source_map:    source_map
		warnings:      ctx.warnings
		warning_items: ctx.warning_items
	}
}

// CheckResult contains all diagnostics found by check_source.
pub struct CheckResult {
pub:
	errors   []CompileError
	warnings []CompileWarning
}

// check_source collects all syntax errors in the file, then compiles it to
// collect warnings and the first evaluation error. Unlike compile_result it
// does not stop after the first top-level chunk with syntax errors.
pub fn check_source(src string, filename string, opts CompileOptions) CheckResult {
	if src.len > max_source_bytes {
		return CheckResult{
			errors: [CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
				category: .io
				message:  'input is too large (max ${max_source_bytes} bytes)'
			}]
		}
	}
	norm := normalize_source(src)
	if !utf8.validate_str(norm) {
		return CheckResult{
			errors: [CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
				category: .lexical
				message:  'input is not valid UTF-8'
			}]
		}
	}
	lines := norm.split_into_lines()
	mut errors := []CompileError{}
	for chunk in split_top_level_chunks(norm) {
		if chunk.text.trim_space() == '' {
			continue
		}
		_, mut errs := parse_chunk(chunk, filename, lines)
		errors << errs
	}
	if errors.len > 0 {
		sort_errors(mut errors)
		return CheckResult{
			errors: errors
		}
	}
	result := compile_result(src, filename, opts) or {
		if err is CompileErrors {
			return CheckResult{
				errors: err.errors
			}
		}
		return CheckResult{
			errors: [CompileError{
				path:     filename
				span:     Span{ line: 1, col: 1 }
				category: .io
				message:  err.msg()
			}]
		}
	}
	return CheckResult{
		warnings: result.warning_items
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
