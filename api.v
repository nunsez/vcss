module vcss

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
	// indent is the CSS indentation unit. It defaults to two spaces;
	// `indent: ''` disables indentation.
	indent string = '  '
	// source_map requests a minimal standard source map.
	source_map bool
	// source_map_file is written to the `file` field of the source map.
	source_map_file string
	// source_map_base, when set, is used to make source paths in the map
	// relative to this directory (usually the output directory).
	source_map_base string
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

// CompileResult is the compiled CSS plus the root file and every module file
// read through @use/@forward.
pub struct CompileResult {
pub:
	css        string
	deps       []string
	source_map string
	warnings   []CompileWarning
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

fn resolve_compile_root(filename string, opts CompileOptions) !string {
	mut root := opts.root
	if root != '' {
		if !os.is_dir(root) {
			return compile_error(filename, .io, '--root is not a directory: ${root}')
		}
		root = os.real_path(root)
	}
	return root
}

// compile_result compiles and returns CSS plus the dependency graph.
pub fn compile_result(src string, filename string, opts CompileOptions) !CompileResult {
	root := resolve_compile_root(filename, opts)!
	parsed := parse_source_compile(src, filename)
	return compile_parsed_with_root(parsed, opts, root)
}

// compile_parsed_result compiles an already parsed source without reparsing it.
pub fn compile_parsed_result(parsed ParsedSource, opts CompileOptions) !CompileResult {
	root := resolve_compile_root(parsed.filename, opts)!
	return compile_parsed_with_root(parsed, opts, root)
}

fn compile_parsed_with_root(parsed ParsedSource, opts CompileOptions, root string) !CompileResult {
	filename := parsed.filename
	if parsed.errors.len > 0 {
		return IError(CompileErrors{
			errors: parsed.errors
		})
	}
	lines := parsed.lines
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
	indent_unit := opts.indent
	ctx.indent_unit = indent_unit
	mut emitter := Emitter{
		indent_unit: indent_unit
		flatten:     opts.flatten
		track_map:   opts.source_map
	}
	for idx, items in parsed.chunks {
		if idx > 0 && idx % 384 == 0 {
			gc_collect()
		}
		emitter.emit_items(mut ctx, items, EvalOpts{
			container: 'root'
		}, '') or {
			return attach_warnings(err, ctx.warning_items)
		}
	}
	emitter.finish()
	css := emitter.b.str()
	if css.len > max_output_bytes {
		return compile_error(filename, .limit, 'output is too large (max ${max_output_bytes} bytes)')
	}
	mut source_map := ''
	if opts.source_map {
		source_map = build_source_map(emitter.entries, emitter.pos.line + 1, opts.source_map_file,
			opts.source_map_base, filename, parsed.lines.join('\n'))
	}
	return CompileResult{
		css:        css
		deps:       ctx.deps
		source_map: source_map
		warnings:   ctx.warning_items
	}
}

// CheckResult contains all diagnostics found by check_source/check_parsed.
pub struct CheckResult {
pub:
	errors   []CompileError
	warnings []CompileWarning
}

// check_parsed checks an already parsed source without reparsing it.
pub fn check_parsed(parsed ParsedSource, opts CompileOptions) CheckResult {
	if parsed.errors.len > 0 {
		return CheckResult{
			errors: parsed.errors
		}
	}
	result := compile_parsed_result(parsed, opts) or {
		if err is CompileErrors {
			return CheckResult{
				errors:   err.errors
				warnings: err.warnings
			}
		}
		return CheckResult{
			errors: [CompileError{
				path:     parsed.filename
				span:     Span{ line: 1, col: 1 }
				category: .structure
				message:  err.msg()
			}]
		}
	}
	return CheckResult{
		warnings: result.warnings
	}
}

// check_source collects all syntax errors in the file, then compiles it to
// collect warnings and the first evaluation error.
pub fn check_source(src string, filename string, opts CompileOptions) CheckResult {
	return check_parsed(parse_source_compile(src, filename), opts)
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
