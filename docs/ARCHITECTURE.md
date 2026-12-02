# Architecture and source layout

vcss is one V module: `import vcss` exposes the compiler, the tooling index and
the provider/cache layer. The root directory is the module; entry points and
integration tests live in subdirectories.

## Why the core is a flat module

In V a directory is a module. A subdirectory is a *separate* package, not an
internal namespace. Moving the compiler into `vcss.core` would force every
public type through a second package, and the layers are mutually dependent:

- the parser produces the language AST and the CSS fragment tree;
- evaluation needs both, plus module loading;
- the emitter needs evaluation facts, the CSS tree and source maps;
- tooling (`SourceIndex`, rename) reads the same parse and the
  same resolver as the compiler.

Splitting those into packages would either create import cycles or duplicate
the resolver, which is exactly what ADR-003 forbids.

`tests/` is a separate `tests` module. It contains integration tests that use
only the public `vcss` API. Root `*_test.v` files stay in the root module
because they exercise private helpers and invariants.

## Layers

| layer | files | responsibility |
|---|---|---|
| syntax | `lexer.v`, `scan.v`, `chunks.v`, `parser.v`, `ast.v`, `source.v`, `pragma.v` | source normalization, tokens, hybrid parse/chunks, language AST, header directives |
| diagnostics | `errors.v`, `limits.v` | error categories, snippets, include frames, hard limits |
| CSS component values | `css_ast.v`, `css_parse.v`, `css_serialize.v`, `css_fragment.v`, `selector_scan.v` | syntax-preserving CSS tree, fragments, selector scanning |
| evaluation | `eval.v`, `evaluator.v`, `context.v`, `atrules.v`, `mixins.v`, `builtins.v` | scopes, expressions, control flow, modules, builtins |
| emit | `emitter.v`, `flatten.v`, `source_map.v` | CSS text, flattening, token-level source maps |
| modules and caches | `loader.v`, `modules.v`, `compiler.v`, `api.v`, `provider.v`, `file_sig.v`, `index_cache.v` | `@use`/`@forward`, module cache, providers, public API |
| tooling | `declarations.v`, `rename.v`, `fmt.v` | `SourceIndex`, rename/references, formatter |
| entry points | `cmd/cli`, `cmd/lsp`, `vcsscli/`, `langserver/` | CLI, LSP transport and protocol adapters |
| tests | `*_test.v`, `tests/*.v`, `tests/golden/` | unit invariants, public-API integration, golden output |
| support | `bench/`, `scripts/`, `editors/`, `docs/` | benchmarks, version checks, editor grammars, documentation |

Parsing is hybrid: files up to 8 MiB are parsed once, larger files use batched
chunk parsing (ADR-007).

## CSS component-value arena

The component-value tree is short-lived: it is built for every substituted value
and selector, validated and dropped. A pointer graph would allocate one object
per node and make traversal cache-hostile; a process-wide arena would leak
across compilations. One `CssTree` therefore owns flat arrays
`nodes []CvNode`, `children []i32` and `bridges []CvBridge`, plus a pointer to a
`CvPayloadArena` for literal-only token data. `NodeId` is an `i32` (`-1` is the
empty id) and a node stores its first child plus a child count into the shared
child array, so traversal is sequential and there are no per-node allocations or
cycles. Positions are byte offsets; line and column are computed only when a
diagnostic needs them. The tree is never shared across threads, so it needs no
lock or global table, and `serialize()` walks the arena to reproduce the source
exactly, broken input included.

## Dependency direction

```
lexer / scan / chunks / source / pragma
        ↓
parser → ast → css_fragment → selector_scan
        ↓
eval / evaluator / modules / loader
        ↓
emitter / flatten / source_map
        ↓
compiler / api

declarations / rename / fmt  →  api
```

Rules of thumb:

- A new syntax rule belongs in the lexer/parser, not in a feature file.
- A new CSS structural check belongs in `css_*` or `selector_scan.v`, never in
  a property-specific validator.
- Tooling must read `SourceIndex` or the public API; it must not re-resolve
  names or re-tokenize CSS on its own.
- A new public function belongs in the layer that owns the fact, not in the
  CLI or LSP adapter.
