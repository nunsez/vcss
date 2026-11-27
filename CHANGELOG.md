# Changelog

## 0.1.0

- Первый v1: лексер, парсер, evaluator, `@load`, `@with`, `@if`/`@else`,
  `@each`, `@error`, коллекции, range, интерполяция, pretty-вывод.
- Публичный API: `vcss.compile()`, `vcss.compile_file()`.
- CLI `vcss` с `-o`, stdin/stdout, кодами возврата 0/1/2.

## 0.2.0

- `--flatten`: BEM `&`, cartesian selector lists, bubbling group at-rules.
- Arithmetic in expressions with strict unit checks.
- `@mixin` / `@include` with defaults and arity checks.
- List slices and negative indexes.
- `vcss fmt` with fixed tab indentation, `--verify`, `--deps`, `--deps=json`, `--debug`, `--watch`,
  `--source-map`, `--filename`.
- `CompileResult { css, deps, source_map }` and `format_source`.
- Single-line simple rules stay single-line; generated rules are emitted one per line.
- Streaming eval → serialize for the default path (no second AST); AST path is kept for `--flatten` and `--source-map`.
- Faster serialization, scope reuse, interpolation caching, and unchanged-token fast path.
- `--indent` removed from the CLI; `vcss fmt` uses tabs.
- `vcss lsp`, npm wrapper, editor syntax files, docs and examples.
- Safer writes (`O_EXCL`, fsync), `--root`, `--no-io`, resource limits.
