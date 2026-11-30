module vcss

// Config is the long-lived compiler configuration. It deliberately does not
// include caches or providers: those belong to Compiler.
pub struct Config {
pub mut:
	root            string
	flatten         bool
	source_map      bool
	source_map_file string
	source_map_base string
}

// Compiler owns a source provider and the caches for one session. It is not
// thread-safe: use one compiler per goroutine/worker.
//
// Signature memoisation is not added here: caching must wrap the layer that
// actually performs I/O, and an Overlay must stay above it. Compose explicitly,
// e.g. `new_compiler(config, new_overlay(cached_provider(new_disk_provider())))`.
pub struct Compiler {
pub mut:
	config  Config
	fs      SourceProvider
	cache   &ModuleCache
	sources SourceCache
}

// new_compiler creates a compiler with fresh module and source caches.
pub fn new_compiler(config Config, fs SourceProvider) &Compiler {
	return &Compiler{
		config:  config
		fs:      fs
		cache:   new_module_cache()
		sources: new_source_cache()
	}
}

fn (c &Compiler) options() CompileOptions {
	return CompileOptions{
		root:            c.config.root
		flatten:         c.config.flatten
		source_map:      c.config.source_map
		source_map_file: c.config.source_map_file
		source_map_base: c.config.source_map_base
		cache:           c.cache
		fs:              c.fs
	}
}

// compile compiles an in-memory document.
pub fn (c &Compiler) compile(src string, filename string) !CompileResult {
	return compile_result(src, filename, c.options())
}

// compile_parsed_result compiles an already parsed document.
pub fn (c &Compiler) compile_parsed_result(parsed ParsedSource) !CompileResult {
	return compile_parsed_result(parsed, c.options())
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
	return check_source(src, filename, c.options())
}

// check_parsed checks an already parsed document.
pub fn (c &Compiler) check_parsed(parsed ParsedSource) CheckResult {
	return check_parsed(parsed, c.options())
}

// compile_file reads and compiles a file through the provider.
pub fn (c &Compiler) compile_file(path string) !CompileResult {
	return compile_file_result(path, c.options())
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
	c.sources.remove(path)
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
