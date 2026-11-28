# Changelog

## Unreleased

### Modules

- `@use` with namespaces, `as`, `with`, exact paths, load-once CSS and raw
  `.css` modules.
- Full `@forward`: `show`/`hide`, `as prefix-*`, `with`, transitive forwards.
- `@forward` collision errors now name both modules involved.
- Removed `@load` and `@with`; use `@use`/`@forward` and `@use ... with`.
- Source maps for module CSS; formatter/docs/tests updated for modules.
- `--watch` watches missing module paths and picks up newly created modules.
- In-memory `ModuleCache` reuses evaluated modules across watch rebuilds;
  invalidated by mtime+size, config, emitter options and transitive deps.
- Module nesting is capped at 128 to fail fast instead of overflowing the stack.
- Added `vcss.Workspace` for shared in-process compilation/cache sessions.
- Public `vcss.inspect_module()` for tooling.

### Language and builtins

- `@content(args)` + `@include ... using (...)`.
- Builtin modules: `vcss:list`, `vcss:map`, `vcss:math`.
- `!global` writes to the current module root.
- `@warn` and `CompileResult.warnings`.
- Explicit errors for unsupported `@extend`, `@at-root`, `@debug`, `@function`,
  `@while`, `@for`, `@use ... as *`, `vcss:color`, `vcss:string`.

### Tooling

- Added `vcss.parse_source` / `compile_parsed` / `check_parsed` for parse-once
  tooling, plus `SourceIndex.uses` and `SourceCache`.
- LSP keeps one parsed document per version and shares it between diagnostics,
  hover, definition and completion.
- `publishDiagnostics` now includes the document version and
  `relatedInformation` for `included from` frames.
- Completion is built from `SourceIndex` declarations/uses with scope
  filtering instead of ad-hoc line scanners.
- Warnings collected before an evaluation error are attached to
  `CompileErrors.warnings`.
- String-heavy compiler paths now use `strings.Builder`; source maps are
  encoded as structured JSON with `json2`.
- LSP completion for module namespaces, builtin functions, mixins and
  directives, including `ns.$var` / `ns.mixin` from actual module exports.
- LSP hover for modules and builtin functions.
- LSP hover now includes doc comments and declaration signatures for variables
  and mixins; module members resolve through `@forward` chains.
- LSP hover and go-to-definition for mixin parameters, `@each` variables and
  `@include ... using (...)` content parameters, with lexical scope and
  shadowing.
- LSP go-to-definition for variables, mixins and module members, following
  `@forward` `show`/`hide`/`as` with cycle and depth protection.
- LSP caches parsed module declarations/`@forward` directives and the current
  open document; entries are invalidated by file signature or document
  version/hash.
- New tooling API: `vcss.source_index` (declarations + `@forward` in one
  parse), `vcss.source_declarations`, `vcss.source_forwards`,
  `vcss.find_variable_at` and `vcss.find_export_declaration`.
- Standalone `vcss-lsp` binary from `cmd/lsp`; `vcss lsp` remains available
  when `vcss` is built with `-d langserver`.
- LSP export cache invalidated by mtime of all module dependencies.
- LSP diagnostics now collect all syntax errors in the file, publish `@warn`
  as severity 2, include the error category as `code`, and use token-length
  ranges instead of single-character ranges.
- Added `vcss.check_source` / `Workspace.check` and structured
  `CompileWarning` / `CompileResult.warning_items` for tooling.
- LSP diagnostics reuse the same `ModuleCache`; warm didChange is now
  proportional to root-document parsing, not module re-evaluation.
- LSP runs diagnostics/completion in a background worker with debounce and
  stale-result suppression; the main loop stays responsive.
- `file_signature` uses nanosecond mtime on macOS/Linux; `--watch` polls at 50 ms.
- `--watch` uses adaptive polling: 50 ms while active, 200 ms when idle.
- CLI moved to the root `vcsscli` module; `cmd/cli` is now only a launcher.
- LSP moved to the separate `langserver` module, enabled with `-d langserver`.
- Added `bench/modules.vsh` for 120-module time and RSS measurements.
- Benchmarks are now V scripts (`bench/*.vsh`); removed the Python and shell helpers.

### Editors

- Dedicated vcss syntax highlighting for VS Code, Vim/Neovim and Zed;
  unsupported SCSS directives are marked invalid.
- Zed grammar scanner now skips `#{...}` interpolation when distinguishing
  pseudo-class selectors from declarations.
- Helix support: `languages.toml` snippet with `vcss-lsp`, plus Tree-sitter
  highlighting, indentation, textobjects and comment injection queries.

## 0.1.0

- First v1: lexer, parser, evaluator, `@load`, `@with`, `@if`/`@else`,
  `@each`, `@error`, collections, ranges, interpolation, pretty output.
- Public API: `vcss.compile()`, `vcss.compile_file()`.
- `vcss` CLI with `-o`, stdin/stdout, and exit codes 0/1/2.

## 0.2.0

- `--flatten`: BEM `&`, cartesian selector lists, bubbling group at-rules.
- Arithmetic in expressions with strict unit checks.
- `@mixin` / `@include` with defaults and arity checks.
- List slices and negative indexes.
- `vcss fmt` with fixed tab indentation, `--verify`, `--deps`, `--deps=json`, `--debug`, `--watch`,
  `--source-map`, `--filename`.
- `CompileResult { css, deps, source_map }` and `format_source`.
- Single-line simple rules stay single-line; generated rules are emitted one per line.
- One streaming eval → CSS emitter for all modes; `--flatten` and `--source-map` are emitter features, not separate AST passes.
- Faster serialization, scope reuse, interpolation caching, and unchanged-token fast path.
- Lexer tokens now reference source slices; parser stores token ranges instead of copying preludes; smaller tokens.
- Top-level parse/eval/emit streaming: only one top-level chunk is kept alive at a time; periodic GC keeps RSS bounded.
- `@load` of `.vcss` files uses the same chunked parser, so included files are not kept as a whole AST either.
- `--indent` removed from the CLI; `vcss fmt` uses tabs.
- `vcss lsp`, npm wrapper, editor syntax files, docs and examples.
- Safer writes (`O_EXCL`, fsync), `--root`, `--no-io`, resource limits.
