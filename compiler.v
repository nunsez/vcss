module vcss

// Compiler owns a source provider and the caches for one session. It is not
// thread-safe: use one compiler per goroutine/worker. Its options are the same
// CompileOptions used by the one-shot API, so there is only one configuration
// vocabulary in the project.
pub struct Compiler {
pub mut:
	options CompileOptions
	fs      SourceProvider
	cache   &ModuleCache
	sources SourceCache
}

// new_compiler creates a compiler from the same options as the one-shot API.
// `opts.fs` selects the provider; `opts.cache` reuses a module cache.
pub fn new_compiler(opts CompileOptions) &Compiler {
	fs := provider_or_disk(opts.fs)
	cache := opts.cache or { new_module_cache() }
	mut resolved := opts
	resolved.fs = fs
	resolved.cache = cache
	return &Compiler{
		options: resolved
		fs:      fs
		cache:   cache
		sources: new_source_cache()
	}
}

fn (c &Compiler) compile_options() CompileOptions {
	mut opts := c.options
	opts.fs = c.fs
	opts.cache = c.cache
	return opts
}

// compile compiles an in-memory document.
pub fn (c &Compiler) compile(src string, filename string) !CompileResult {
	return compile_result(src, filename, c.compile_options())
}

// compile_parsed_result compiles an already parsed document.
pub fn (c &Compiler) compile_parsed_result(parsed ParsedSource) !CompileResult {
	return compile_parsed_result(parsed, c.compile_options())
}

// compile_parsed is an alias for compile_parsed_result.
pub fn (c &Compiler) compile_parsed(parsed ParsedSource) !CompileResult {
	return c.compile_parsed_result(parsed)
}

// parse parses a document and builds its tooling index.
pub fn (c &Compiler) parse(src string, filename string) ParsedSource {
	return parse_source(src, filename)
}

// source_index returns the tooling index for source text.
pub fn (c &Compiler) source_index(src string, filename string) SourceIndex {
	return source_index(src, filename)
}

// format_source formats source text without touching the filesystem.
pub fn (c &Compiler) format_source(src string, filename string, indent string) !string {
	return format_source(src, filename, indent)
}

// check_source collects syntax errors and warnings for diagnostics.
pub fn (c &Compiler) check_source(src string, filename string) CheckResult {
	return check_source(src, filename, c.compile_options())
}

// check_parsed checks an already parsed document.
pub fn (c &Compiler) check_parsed(parsed ParsedSource) CheckResult {
	return check_parsed(parsed, c.compile_options())
}

// compile_file reads and compiles a file through the provider.
pub fn (c &Compiler) compile_file(path string) !CompileResult {
	return compile_file_result(path, c.compile_options())
}

// inspect_module returns public exports of a module.
pub fn (c &Compiler) inspect_module(path string) !ModuleExports {
	return inspect_module_with_provider(path, c.cache, c.fs)
}

// source_index_file returns the cached tooling index for a module file.
pub fn (mut c Compiler) source_index_file(path string) !SourceIndex {
	return c.sources.load_with(path, c.fs) or { return error('cannot index ${path}') }
}

// invalidate drops cached state for one file.
pub fn (mut c Compiler) invalidate(path string) {
	c.cache.invalidate(path, virtual: c.fs.is_virtual())
	c.sources.remove_with(path, c.fs)
	c.fs.invalidate(path)
}

// reset drops every cached module and parsed index.
pub fn (mut c Compiler) reset() {
	c.cache.clear()
	c.sources.clear()
	c.fs.clear()
}

// cache_hits returns the number of module-cache hits.
pub fn (c &Compiler) cache_hits() int {
	return c.cache.hits()
}

// cache_misses returns the number of module-cache misses.
pub fn (c &Compiler) cache_misses() int {
	return c.cache.misses()
}
