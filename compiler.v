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
mut:
	indexes            IndexCache
	selector_maps      map[string]SelectorMapCache
	selector_map_order []string
}

// selector_map_file_limit bounds the per-file selector-map cache. The LSP
// normally touches a handful of documents; the limit only protects long-lived
// workspace sessions from unbounded growth.
const selector_map_file_limit = 64

struct SelectorMapCache {
	hash    int
	entries []SelectorMapEntry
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
		options:            resolved
		fs:                 fs
		cache:              cache
		indexes:            new_index_cache()
		selector_maps:      map[string]SelectorMapCache{}
		selector_map_order: []string{}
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

// check_parsed checks an already parsed document.
pub fn (c &Compiler) check_parsed(parsed ParsedSource) CheckResult {
	return check_parsed(parsed, c.compile_options())
}

// compile_file reads and compiles a file through the provider.
pub fn (c &Compiler) compile_file(path string) !CompileResult {
	return compile_file_result(path, c.compile_options())
}

// build_selector_map returns the cached evaluated selector map for a parsed
// document. Only the latest normalized source per file is retained, and the
// number of files is bounded by selector_map_file_limit.
pub fn (mut c Compiler) build_selector_map(parsed ParsedSource) ![]SelectorMapEntry {
	key := parsed.filename
	hash := parsed.norm.hash()
	if cache := c.selector_maps[key] {
		if cache.hash == hash {
			c.touch_selector_map(key)
			return cache.entries
		}
	}
	entries := build_selector_map(parsed, c.compile_options())!
	if key !in c.selector_maps && c.selector_maps.len >= selector_map_file_limit {
		for c.selector_maps.len >= selector_map_file_limit && c.selector_map_order.len > 0 {
			oldest := c.selector_map_order[0]
			c.selector_map_order.delete(0)
			c.selector_maps.delete(oldest)
		}
	}
	c.selector_maps[key] = SelectorMapCache{
		hash:    hash
		entries: entries
	}
	c.touch_selector_map(key)
	return entries
}

fn (mut c Compiler) touch_selector_map(key string) {
	idx := c.selector_map_order.index(key)
	if idx >= 0 {
		c.selector_map_order.delete(idx)
	}
	c.selector_map_order << key
}

// inspect_module returns public exports of a module.
pub fn (c &Compiler) inspect_module(path string) !ModuleExports {
	return inspect_module_with_provider(path, c.cache, c.fs)
}

// source_index_file returns the cached tooling index for a module file.
fn (mut c Compiler) source_index_file(path string) !SourceIndex {
	return c.indexes.load_with(path, c.fs) or { return error('cannot index ${path}') }
}

// invalidate drops cached state for one file. Unsaved Overlay buffers are
// intentionally kept: invalidation is about stale disk/cache data, not about
// closing an editor document.
pub fn (mut c Compiler) invalidate(path string) {
	c.cache.invalidate(path, virtual: c.fs.is_virtual())
	c.indexes.remove_with(path, c.fs)
	// Selector maps are keyed by the root document but depend on every module
	// it uses. Drop all of them rather than trying to track reverse edges.
	c.selector_maps.clear()
	c.selector_map_order.clear()
	c.fs.invalidate(path)
}

// reset drops every cached module and parsed index. Unsaved Overlay buffers
// are intentionally kept; use Overlay.remove_all() to close the workspace.
pub fn (mut c Compiler) reset() {
	c.cache.clear()
	c.indexes.clear()
	c.selector_maps.clear()
	c.selector_map_order.clear()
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
