module vcss

// Workspace is the compatibility wrapper around Compiler. New code should use
// Compiler directly; Workspace remains for existing callers during migration.
pub struct Workspace {
mut:
	compiler &Compiler
}

// new_workspace creates a workspace. If opts.cache is set, it is reused.
// method delegates to Compiler.
pub fn new_workspace(opts CompileOptions) &Workspace {
	config := Config{
		root:            opts.root
		flatten:         opts.flatten
		source_map:      opts.source_map
		source_map_file: opts.source_map_file
		source_map_base: opts.source_map_base
	}
	mut compiler := new_compiler(config, provider_or_disk(opts.fs))
	if cache := opts.cache {
		compiler.cache = cache
	}
	return &Workspace{
		compiler: compiler
	}
}

// compile delegates to Compiler.
pub fn (w &Workspace) compile(src string, filename string) !CompileResult {
	return w.compiler.compile(src, filename)
}

// compile_parsed_result delegates to Compiler.
pub fn (w &Workspace) compile_parsed_result(parsed ParsedSource) !CompileResult {
	return w.compiler.compile_parsed_result(parsed)
}

// compile_parsed delegates to Compiler.
pub fn (w &Workspace) compile_parsed(parsed ParsedSource) !CompileResult {
	return w.compiler.compile_parsed(parsed)
}

// parse delegates to Compiler.
pub fn (w &Workspace) parse(src string, filename string) ParsedSource {
	return w.compiler.parse(src, filename)
}

// source_index delegates to Compiler.
pub fn (w &Workspace) source_index(src string, filename string) SourceIndex {
	return w.compiler.source_index(src, filename)
}

// format_source delegates to Compiler.
pub fn (w &Workspace) format_source(src string, filename string, indent string) !string {
	return w.compiler.format_source(src, filename, indent)
}

// check_source delegates to Compiler.
pub fn (w &Workspace) check_source(src string, filename string) CheckResult {
	return w.compiler.check_source(src, filename)
}

// check_parsed delegates to Compiler.
pub fn (w &Workspace) check_parsed(parsed ParsedSource) CheckResult {
	return w.compiler.check_parsed(parsed)
}

// source_index_file delegates to Compiler.
pub fn (mut w Workspace) source_index_file(path string) !SourceIndex {
	return w.compiler.source_index_file(path)
}

// compile_file delegates to Compiler.
pub fn (w &Workspace) compile_file(path string) !CompileResult {
	return w.compiler.compile_file(path)
}

// inspect_module delegates to Compiler.
pub fn (w &Workspace) inspect_module(path string) !ModuleExports {
	return w.compiler.inspect_module(path)
}

// invalidate delegates to Compiler.
pub fn (mut w Workspace) invalidate(path string) {
	w.compiler.invalidate(path)
}

// reset delegates to Compiler.
pub fn (mut w Workspace) reset() {
	w.compiler.reset()
}

// module_cache delegates to Compiler.
pub fn (w &Workspace) module_cache() &ModuleCache {
	return w.compiler.cache
}

// cache_hits delegates to Compiler.
pub fn (w &Workspace) cache_hits() int {
	return w.compiler.cache_hits()
}

// cache_misses delegates to Compiler.
pub fn (w &Workspace) cache_misses() int {
	return w.compiler.cache_misses()
}
