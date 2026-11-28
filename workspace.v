module vcss

import os

// Workspace is a long-lived, in-process compilation session.
// It owns a ModuleCache and SourceCache, so repeated diagnostics/completion/
// watch rebuilds reuse unchanged modules and parsed indexes.
pub struct Workspace {
mut:
	opts    CompileOptions
	cache   &ModuleCache
	sources SourceCache
}

// new_workspace creates a workspace. If opts.cache is set, it is reused.
pub fn new_workspace(opts CompileOptions) &Workspace {
	cache := opts.cache or { new_module_cache() }
	return &Workspace{
		opts:    CompileOptions{
			root:       opts.root
			no_io:      opts.no_io
			flatten:    opts.flatten
			indent:     opts.indent
			indent_set: opts.indent_set
			source_map: opts.source_map
			cache:      cache
		}
		cache:   cache
		sources: new_source_cache()
	}
}

// compile compiles an in-memory document using the workspace cache.
pub fn (mut w Workspace) compile(src string, filename string) !CompileResult {
	return compile_result(src, filename, w.opts)
}

// check collects all syntax errors plus warnings for diagnostics.
pub fn (mut w Workspace) check(src string, filename string) CheckResult {
	return check_source(src, filename, w.opts)
}

// diagnose checks an already parsed document without reparsing it.
pub fn (mut w Workspace) diagnose(parsed ParsedSource, filename string) CheckResult {
	return check_parsed(parsed, filename, w.opts)
}

// source_index returns the cached tooling index for a module file.
pub fn (mut w Workspace) source_index(path string) ?SourceIndex {
	return w.sources.load(path)
}

// compile_file reads and compiles a file using the workspace cache.
pub fn (mut w Workspace) compile_file(path string) !CompileResult {
	src := os.read_file(path) or { return error('cannot read "${path}": ${err.msg()}') }
	return w.compile(src, path)
}

// inspect_module returns public exports of a module using the workspace cache.
pub fn (mut w Workspace) inspect_module(path string) !ModuleExports {
	return inspect_module_cached(path, w.cache)
}

// module_cache returns the workspace's module cache.
pub fn (w &Workspace) module_cache() &ModuleCache {
	return w.cache
}

// cache_hits returns the number of module-cache hits in this workspace.
pub fn (w &Workspace) cache_hits() int {
	return w.cache.hits()
}

// cache_misses returns the number of module-cache misses in this workspace.
pub fn (w &Workspace) cache_misses() int {
	return w.cache.misses()
}
