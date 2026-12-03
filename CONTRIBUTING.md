# Contributing to vcss

Thanks for taking a look. vcss is a small, dependency-free V project: one
compiler, one CLI, one language server.

## Requirements

- V 0.5.x (`v version`). CI pins the compiler commit used for 0.1.0, so a
  matching local V is safest.
- No C, JS or external dependencies: the compiler and the LSP are pure V plus
  libc.

## Before you send a change

```sh
v fmt -w .          # formatting is mandatory
v ci.vsh            # fast gate: fmt, vet, test
v ci.vsh all        # full gate: fast gate + both binaries
```

- Formatting: `v fmt -w` on every `.v` file; tabs, LF endings. `.vcss`
  sources use tabs too (`vcss fmt` and the LSP both emit tabs).
- Public API: every public function, type and constant needs a doc comment
  starting with its name; `v doc` reads them.
- Errors: return `!`/`?` with a structured `CompileError`. Never panic on user
  input; hard limits become diagnostics.
- No global mutable state. `ModuleCache`, the compiler index cache and
  `Compiler` are explicit objects. A `Compiler` (and a mutable
  `CachedProvider`/`Overlay`) is not thread-safe: one per goroutine or worker.
- Keep the public API stable within a minor version. Renames and signature
  changes need a note in the pull request.
- Options structs: mark the struct `@[params]` and keep one function. Callers
  omit it or pass named fields (`compile(src, 'app.vcss', source_map: true)`); a
  `CompileOptions{...}` literal is fine when the value is built once and reused.
  No `*_with_options` twin, or any function that only passes the options
  struct. V constraints: the params struct goes last and cannot be `mut` —
  return the updated value instead.

## Tests

- Golden tests live in `tests/golden/`: a single-file case is `<name>.vcss` +
  `<name>.expected.css`, a module case is a directory with `main.vcss`,
  `expected.css` and its modules.
- Negative cases live in `negative_test.v` and assert the error category.
- Loader tests cover `@use`/`@forward`, configuration, cycles and `--root`.
- Fuzz tests generate random input and module directives; they must not panic
  or overflow the stack.
- CLI and LSP integration tests live in `vcsscli/` and `langserver/`; POSIX-only
  cases are skipped on Windows via `VCSS_SKIP_POSIX_TESTS`.
- New behaviour needs a meaningful test: a golden case when output shape
  changes, a unit test for a helper.
- Assert messages read `'<case>: expected X, got Y'`.

## Documentation

- `README.md` is the user guide, `SPECIFICATION.md` the normative language and
  behaviour reference, `docs/` the language, API and CLI references.
- Keep a fact in one place and link to it.
- Doc comments describe code and invariants, not plans. Two sentences unless the
  contract is complex.
- Do not list implementation files in `SPECIFICATION.md`: describe the pipeline,
  not the layout.

## Editors

- `editors/` holds VS Code, Zed and Helix support. Highlighting is
  vcss-specific, not the SCSS grammar.
- `editors/zed/extension.toml` and `editors/helix/languages.toml` pin the
  grammar revision. After changing `editors/zed/grammar/`, regenerate the
  parser and update **both** `rev` fields to the commit with the change.
- The grammar is generated: edit `grammar.js` or `scanner.c`, then run
  `npx tree-sitter generate` per `editors/zed/grammar/README.md`. Do not
  hand-edit `src/parser.c`, `src/grammar.json` or `src/node-types.json`.

## Commits

- One commit = one logical change.
- Message style: `area: short imperative summary`, for example
  `parser: handle escaped braces in selectors`.
- Area: the subsystem, lowercase, one word — `parser`, `eval`, `builtins`,
  `atrules`, `modules`, `lsp`, `langserver`, `cli`, `fmt`, `editors`, `bench`,
  `docs`, `tests`, `ci`. Use a hyphen instead of a space (`source-maps: …`);
  add a new area only when none fits.
- No type prefix: no `feat:`, `fix:`, `chore:`, `feat(scope):`.
- Summary: imperative, no trailing period, aim for 72 characters.
- Body: optional, after a blank line, wrapped at 72. Explain why; the diff
  shows what.
- Do not rewrite existing commits to match this style.
- Do not commit binaries, editor metadata or `.env` files.
- Open a pull request; releases are cut from tags by CI.

## Releases

- A tag `v*` runs the release workflow: the gate (`v ci.vsh ci`) must pass
  before the binaries are built and published.
- Keep `v.mod` and the editor manifests on the same version.
