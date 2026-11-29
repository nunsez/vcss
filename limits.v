module vcss

// Hard limits shared by the lexer, parser, evaluator and CLI.
const max_block_depth = 32
const max_module_depth = 128
const max_expr_depth = 32
const max_cond_depth = 32
const max_source_bytes = 16 * 1024 * 1024
const max_loaded_bytes = 64 * 1024 * 1024
const max_output_bytes = 64 * 1024 * 1024
const max_eval_steps = 1_000_000
const max_collection_items = 100_000
const max_parent_refs = 32
const max_selector_expansions = 10_000
const max_mixin_depth = 32
const max_content_depth = 32
const max_range_items = 10_000
const max_snippet_runes = 200
const snippet_context_runes = 80
