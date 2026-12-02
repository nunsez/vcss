# Contributing to vcss

Thanks for taking a look. vcss is a small, dependency-free V project: one
compiler, one CLI, one language server. The process is deliberately
lightweight.

## Requirements

- V 0.5.x (`v version`). CI pins the exact compiler commit used for the 0.1.0
  release, so a matching local V is the safest choice.
- No C, JS or external module dependencies. The compiler and the LSP are pure
  V plus libc.

## Before you send a change

```sh
v fmt -w .          # formatting is mandatory
v ci.vsh            # fast gate: fmt, vet, test
v ci.vsh all        # full gate: fast gate + both binaries
```

- Formatting: `v fmt -w` on every `.v` file; tabs, LF endings. `.vcss`
  sources use tabs too (`vcss fmt` and the LSP both emit tabs).
- Public API: every public function, type and constant needs a doc comment
  that starts with its name. The comments are the input of `v doc`.
- Errors: return `!`/`?` and a structured `CompileError`. A library call never
  panics on user input; hard limits become diagnostics, not crashes.
- No global mutable state. `ModuleCache`, the compiler index cache and `Compiler` are
  explicit objects; a `Compiler` (and a mutable `CachedProvider`/`Overlay`) is
  not thread-safe, so use one per goroutine/worker.
- Keep the public API stable within a minor version. Renames and signature
  changes need a note in the pull request.
- Options structs: mark the struct with `@[params]` and keep a single function.
  A `@[params]` argument is optional, so callers omit it or pass named fields
  (`compile(src, 'app.vcss', flatten: true)`); a `CompileOptions{...}` literal is
  still accepted when a value is built once and reused. Do not add a
  `*_with_options` twin or any other function that exists only to pass the
  options struct explicitly. Two V constraints: the params struct must be the
  last parameter, and it cannot be a `mut` parameter (`mut opts CompileOptions`
  is rejected) — return the updated value instead of mutating it.

## Tests

- Golden tests live in `tests/golden/`. A single-file case is
  `<name>.vcss` + `<name>.expected.css`; a module case is a directory with
  `main.vcss` and `expected.css` (plus the modules it uses).
- Negative cases live in `negative_test.v` and assert the error category.
- Loader tests cover `@use`/`@forward`, configuration, cycles and `--root`.
- Fuzz tests generate random input and module directives; they must not panic
  or overflow the stack.
- CLI and LSP integration tests are in `vcsscli/` and `langserver/`; POSIX-only
  cases are skipped on Windows through `VCSS_SKIP_POSIX_TESTS`.
- New behaviour needs a test; a test must assert something meaningful. Add a
  golden case when the change affects output shape, and a unit test when it
  affects a helper.
- Assert messages read `'<case>: expected X, got Y'`.

## Documentation

- `README.md` is the user-facing guide, `SPECIFICATION.md` is the normative language and
  behaviour reference, and `docs/` holds the language, API and CLI references.
- Keep a fact in one place and link to it. Do not copy a section from one
  document into another.
- Doc comments explain the code and its invariants, not the plan. Keep them to
  two sentences unless the contract is genuinely complex.
- Do not list implementation files in `SPECIFICATION.md`: describe the pipeline, not the
  current layout.

## Editors

- `editors/` contains VS Code, Zed and Helix support. Highlighting is
  vcss-specific, not the SCSS grammar.
- The Zed and Helix manifests pin the grammar revision
  (`editors/zed/extension.toml`, `editors/helix/languages.toml`). After
  changing `editors/zed/grammar/`, regenerate the parser and update **both**
  `rev` fields to the commit that contains the change.
- The grammar is generated: edit `grammar.js` or `scanner.c`, then run
  `npx tree-sitter generate` as described in `editors/zed/grammar/README.md`.
  Do not hand-edit `src/parser.c`, `src/grammar.json` or `src/node-types.json`.

## Commits

- One commit = one logical change.
- Message style: `area: short imperative summary`, for example
  `parser: handle escaped braces in selectors`.
- Do not commit binaries, editor metadata or `.env` files.
- Open a pull request; releases are cut from tags by CI.

## Releases

- A tag `v*` runs the release workflow: the gate (`v ci.vsh ci`) must pass
  before the binaries are built and published.
- Keep `v.mod` and the editor manifests on the same version.
