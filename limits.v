module vcss

// Hard limits shared by the lexer, parser, evaluator and CLI.
const max_block_depth = 32
const max_module_depth = 128
const max_expr_depth = 32
const max_cond_depth = 32
pub const max_source_bytes = 16 * 1024 * 1024
// gc_collect_every is a chunk-count interval, not a byte count. Benchmarks on
// a 60k-rule file showed 384 causes frequent full collections; 2048 cuts the
// runtime by ~44% for ~9% more peak RSS.
const gc_collect_every = 2048
const max_loaded_bytes = 64 * 1024 * 1024
const max_dependency_files = 20_000
const max_output_bytes = 64 * 1024 * 1024
const max_eval_steps = 1_000_000
const max_collection_items = 100_000
const max_total_collection_items = 1_000_000
const max_mixin_depth = 32
const max_content_depth = 32
const max_range_items = 10_000
const max_fmt_depth = 256
const max_fmt_lines = 1_000_000
const max_fmt_indent_bytes = 64
const max_errors = 1000
// CSS component values are a separate syntax tree; their nesting limit is
// independent of the vcss block depth.
const max_css_component_depth = 256
const max_snippet_runes = 200
const snippet_context_runes = 80
// Directory listings are for completion only; a huge directory must not turn
// one keystroke into an unbounded sort/allocation.
pub const max_completion_dir_entries = 1000
// Long-lived tooling caches are bounded so an editor session cannot grow them
// without limit. Eviction is FIFO; correctness never depends on a cache hit.
pub const max_module_cache_entries = 2048
pub const max_index_cache_entries = 1024
pub const max_sig_cache_entries = 4096
pub const max_workspace_cache_entries = 2048
// max_walk_files bounds a tooling directory walk. It is separate from the
// dependency limit because fmt and lint may visit files outside a module graph.
pub const max_walk_files = 20_000

fn (opts CompileOptions) limit_eval_steps() int {
	return if opts.max_eval_steps > 0 { opts.max_eval_steps } else { max_eval_steps }
}

fn (opts CompileOptions) limit_output_bytes() int {
	return if opts.max_output_bytes > 0 { opts.max_output_bytes } else { max_output_bytes }
}

fn (opts CompileOptions) limit_loaded_bytes() int {
	return if opts.max_loaded_bytes > 0 { opts.max_loaded_bytes } else { max_loaded_bytes }
}

fn (opts CompileOptions) limit_dependency_files() int {
	return if opts.max_dependency_files > 0 {
		opts.max_dependency_files
	} else {
		max_dependency_files
	}
}

fn (opts CompileOptions) limit_module_depth() int {
	return if opts.max_module_depth > 0 { opts.max_module_depth } else { max_module_depth }
}
