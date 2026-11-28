module vcss

// Workspace is a long-lived, in-process compilation session.
// It owns a ModuleCache and SourceCache, so repeated diagnostics/completion/
// watch rebuilds reuse unchanged modules and parsed indexes.
//
// A Workspace is not thread-safe: use one workspace per goroutine/worker.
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
			root:            opts.root
			no_io:           opts.no_io
			flatten:         opts.flatten
			indent:          opts.indent
			source_map:      opts.source_map
			source_map_file: opts.source_map_file
			source_map_base: opts.source_map_base
			cache:           cache
		}
		cache:   cache
		sources: new_source_cache()
	}
}

// compile compiles an in-memory document using the workspace cache.
pub fn (w &Workspace) compile(src string, filename string) !CompileResult {
	return compile_result(src, filename, w.opts)
}

// compile_parsed_result compiles an already parsed document using the workspace cache.
pub fn (w &Workspace) compile_parsed_result(parsed ParsedSource) !CompileResult {
	return compile_parsed_result(parsed, w.opts)
}

// compile_parsed is an alias for compile_parsed_result.
pub fn (w &Workspace) compile_parsed(parsed ParsedSource) !CompileResult {
	return w.compile_parsed_result(parsed)
}

// parse parses a document and builds its tooling index.
pub fn (w &Workspace) parse(src string, filename string) ParsedSource {
	return parse_source(src, filename)
}

// source_index returns the tooling index for source text.
pub fn (w &Workspace) source_index(src string, filename string) SourceIndex {
	return source_index(src, filename)
}

// format_source formats source text without touching the filesystem.
pub fn (w &Workspace) format_source(src string, filename string, indent string) !string {
	return format_source(src, filename, indent)
}

// check_source collects all syntax errors plus warnings for diagnostics.
pub fn (w &Workspace) check_source(src string, filename string) CheckResult {
	return check_source(src, filename, w.opts)
}

// check_parsed checks an already parsed document without reparsing it.
pub fn (w &Workspace) check_parsed(parsed ParsedSource) CheckResult {
	return check_parsed(parsed, w.opts)
}

// source_index_file returns the cached tooling index for a module file.
pub fn (mut w Workspace) source_index_file(path string) !SourceIndex {
	return w.sources.load(path) or { return error('cannot index ${path}') }
}

// compile_file reads and compiles a file using the workspace cache.
pub fn (w &Workspace) compile_file(path string) !CompileResult {
	return compile_file_result(path, w.opts)
}

// inspect_module returns public exports of a module using the workspace cache.
pub fn (w &Workspace) inspect_module(path string) !ModuleExports {
	return inspect_module_cached(path, w.cache)
}

// invalidate drops cached state for one file so the next request rereads it.
pub fn (mut w Workspace) invalidate(path string) {
	w.cache.invalidate(path)
	w.sources.remove(path)
}

// reset drops every cached module and parsed index.
pub fn (mut w Workspace) reset() {
	w.cache.clear()
	w.sources.clear()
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
