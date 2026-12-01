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
const max_parent_refs = 32
const max_selector_expansions = 10_000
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
const max_css_json_depth = 256
const max_snippet_runes = 200
const snippet_context_runes = 80
