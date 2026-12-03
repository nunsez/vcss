module vcss

import os
import time

// CompileOptions controls compile-time I/O and limits. Fields are mutable so
// header directives can overlay them for a single document. The struct is
// `@[params]`, so callers omit it entirely or pass named fields instead of a
// struct literal.
@[params]
pub struct CompileOptions {
pub mut:
	// root, when set, restricts @use/@forward to this directory (including subdirs).
	root string
	// flatten converts nested rules and `&` into flat CSS.
	flatten bool
	// source_map requests a minimal standard source map.
	source_map bool
	// source_map_file is written to the `file` field of the source map.
	source_map_file string
	// source_map_base, when set, is used to make source paths in the map
	// relative to this directory (usually the output directory).
	source_map_base string
	// cache, when set, reuses evaluated modules across compilations.
	cache ?&ModuleCache
	// fs supplies module files. When nil, a disk provider is used.
	fs ?SourceProvider
	// timeout_ms aborts evaluation and emission after this many milliseconds.
	// 0 disables the deadline. Parsing is bounded by the input-size limit.
	timeout_ms int
	// max_eval_steps bounds evaluator steps for this compilation.
	max_eval_steps int = 1_000_000
	// max_output_bytes bounds generated CSS and source-map output.
	max_output_bytes int = 64 * 1024 * 1024
	// max_loaded_bytes bounds the total size of loaded modules.
	max_loaded_bytes int = 64 * 1024 * 1024
	// max_dependency_files bounds dependency scans.
	max_dependency_files int = 20_000
	// max_module_depth bounds nested @use/@forward loading.
	max_module_depth int = 128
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
	css          string
	deps         []string
	source_map   string
	warnings     []CompileWarning
	selector_map []SelectorMapEntry
}

// compile compiles vcss source. `filename` is used for diagnostics and for
// resolving relative @use/@forward paths. Options are optional named fields:
// `compile(src, 'app.vcss', flatten: true)`.
pub fn compile(src string, filename string, opts CompileOptions) !string {
	result := compile_result(src, filename, opts)!
	return result.css
}

fn resolve_compile_root(filename string, opts CompileOptions) !string {
	root := opts.root
	if root == '' {
		return ''
	}
	virtual := options_virtual(opts)
	// A virtual provider has no filesystem to validate against: the root is a
	// string prefix, checked when a module path is resolved.
	if !virtual && !os.is_dir(root) {
		return compile_error(filename, .io, '--root is not a directory: ${root}')
	}
	return canonical_path(root, virtual)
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

// apply returns the compile options with the document's header directives
// overlaid. Directives override the defaults for this file only. Every Pragma
// field must be applied here; a directive that is not a compile option simply
// has no line.
fn (p Pragma) apply(opts CompileOptions) CompileOptions {
	mut resolved := opts
	if v := p.flatten {
		resolved.flatten = v
	}
	return resolved
}

fn compile_parsed_with_root(parsed ParsedSource, opts CompileOptions, root string) !CompileResult {
	return compile_parsed_internal(parsed, opts, root, true, false)
}

// compile_parsed_check evaluates a parsed source without building CSS or a
// source map. Diagnostics and warnings are identical to a full compile.
fn compile_parsed_check(parsed ParsedSource, opts CompileOptions, root string) !CompileResult {
	return compile_parsed_internal(parsed, opts, root, false, false)
}

fn compile_parsed_internal(parsed ParsedSource, opts CompileOptions, root string, emit_css bool, collect_selectors bool) !CompileResult {
	filename := parsed.filename
	fs := provider_or_disk(opts.fs)
	if parsed.errors.len > 0 {
		return IError(CompileErrors{
			errors:   parsed.errors
			warnings: parsed.warnings
		})
	}
	mut resolved := parsed.pragma.apply(opts)
	if collect_selectors {
		// The selector map is lexical tooling: flattening would change which
		// rules are visible to the collector.
		resolved.flatten = false
	}
	lines := parsed.lines
	deadline_ms := if resolved.timeout_ms > 0 {
		time.now().unix_milli() + resolved.timeout_ms
	} else {
		i64(0)
	}
	mut ctx := EvalCtx{
		filename:          filename
		lines:             lines
		scopes:            [map[string]Value{}]
		root:              root
		flatten:           resolved.flatten
		mixins:            map[string]MixinDir{}
		segment_cache:     map[string]CachedSegments{}
		expr_cache:        map[string]CachedExpr{}
		deps_seen:         map[string]bool{}
		registry:          &ModuleRegistry{
			modules: map[string]&Module{}
			emitted: map[string]bool{}
		}
		uses:              map[string]string{}
		forwarded_exports: map[string]ModuleExport{}
		module_deps:       []string{}
		incoming_config:   map[string]Value{}
		consumed_config:   map[string]bool{}
		emit_module_css:   true
		track_source_map:  resolved.source_map && emit_css
		inspect_only:      !emit_css
		cache:             resolved.cache
		fs:                fs
		virtual:           fs.is_virtual()
		max_eval_steps:    resolved.max_eval_steps
		max_output_bytes:  resolved.max_output_bytes
		max_loaded_bytes:  resolved.max_loaded_bytes
		max_module_depth:  resolved.max_module_depth
		deadline_ms:       deadline_ms
		timeout_ms:        resolved.timeout_ms
	}
	ctx.add_dep(filename)
	indent_unit := '  '
	ctx.indent_unit = indent_unit
	mut emitter := Emitter{
		indent_unit:       indent_unit
		flatten:           resolved.flatten
		track_map:         resolved.source_map && emit_css
		silent:            !emit_css
		collect_selectors: collect_selectors
		max_output_bytes:  resolved.max_output_bytes
	}
	for idx, items in parsed.chunks {
		if idx > 0 && idx % gc_collect_every == 0 {
			gc_collect()
		}
		emitter.emit_items(mut ctx, items, EvalOpts{
			container: .root
		}, '') or {
			failed_warnings := ctx.all_warnings(parsed.warnings)
			return attach_warnings(err, failed_warnings)
		}
	}
	css := emitter.b.str()
	if css.len > resolved.limit_output_bytes() {
		return compile_error(filename, .limit,
			'output is too large (max ${resolved.limit_output_bytes()} bytes)')
	}
	mut source_map := ''
	if resolved.source_map && emit_css {
		source_map = build_source_map_with_limit(emitter.entries, emitter.pos.line + 1,
			resolved.source_map_file, resolved.source_map_base, filename, parsed.norm, fs,
			resolved.limit_output_bytes()) or { return err }
	}
	mut warnings := ctx.all_warnings(parsed.warnings)
	return CompileResult{
		css:          css
		deps:         ctx.deps
		source_map:   source_map
		warnings:     warnings
		selector_map: emitter.selector_entries
	}
}

// build_selector_map evaluates a parsed source in silent mode and records the
// resolved selectors of every rule. It is tooling-only: the compiler never runs
// this pass unless a caller asks for it.
pub fn build_selector_map(parsed ParsedSource, opts CompileOptions) ![]SelectorMapEntry {
	root := resolve_compile_root(parsed.filename, opts)!
	result := compile_parsed_internal(parsed, opts, root, false, true)!
	return result.selector_map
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
			errors:   parsed.errors
			warnings: parsed.warnings
		}
	}
	root := resolve_compile_root(parsed.filename, opts) or {
		return CheckResult{
			errors: [CompileError{
				path:     parsed.filename
				span:     Span{ line: 1, col: 1 }
				category: .io
				message:  err.msg()
			}]
		}
	}
	result := compile_parsed_check(parsed, opts, root) or {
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
pub fn compile_file(path string, opts CompileOptions) !string {
	result := compile_file_result(path, opts)!
	return result.css
}

// compile_file_result reads and compiles a .vcss file and returns its deps.
pub fn compile_file_result(path string, opts CompileOptions) !CompileResult {
	fs := provider_or_disk(opts.fs)
	if size := fs.size(path) {
		if size > max_source_bytes {
			return compile_error(path, .limit, 'input is too large (max ${max_source_bytes} bytes)')
		}
	}
	source := fs.load(path) or {
		return IError(CompileErrors{
			errors: [CompileError{
				path:     path
				span:     Span{ line: 1, col: 1 }
				category: .io
				message:  'cannot read file'
			}]
		})
	}
	mut effective := opts
	effective.fs = fs
	return compile_result(source.text, path, effective)
}
