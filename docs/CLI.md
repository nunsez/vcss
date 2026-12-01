# CLI reference

```
vcss [options] <input>
```

| option | meaning |
|---|---|
| `-o, --out <path>` | write output; `-` means stdout |
| `--root <dir>` | restrict file modules to `<dir>` |
| `--flatten` | emit flat CSS and resolve `&` |
| `--no-flatten` | keep nested CSS (the default); a `@vcss:` header directive in a file still wins for that file |
| `--check` | compile only; exit 1 on error |
| `--max-warnings <n>` | exit 1 when there are more than `<n>` warnings; `0` means any warning fails |
| `--warnings-as-errors` | print warnings with `error:` severity and exit 1 if any warning exists |
| `--diagnostics=json` | write errors and warnings as JSON to stdout; implies check-only and writes no CSS |
| `--lint` | enable opt-in lint warnings (never blocks emit and never changes CSS) |
| `--config <path>` | read lint config from `<path>` instead of discovering `vcss.config` |
| `--no-config` | disable `vcss.config` discovery; `--lint` then uses the default passes |
| `--deps` | print a Make/Ninja depfile (no CSS is written; works on broken sources) |
| `--deps=json` | print dependencies as JSON (no CSS is written; works on broken sources) |
| `--debug` | print dependency paths to stderr |
| `--ast` | print the emitted CSS component-value tree as JSON (debug aid; writes no CSS) |
| `--watch` | recompile when a dependency changes; requires a file input (not `-`), uses an in-memory module cache, adaptive 50–200 ms polling, and discovers dependencies with the parser so missing modules are watched too; cannot be combined with `--deps`/`--deps=json` |
| `--source-map` | write `<out>.map` (requires `-o` when CSS is written); raw CSS modules are unmapped |
| `--filename <path>` | virtual filename for stdin only |
| `-h, --help` | help |
| `-V, --version` | version |

Subcommands:

```sh
vcss fmt <path>             # print formatted source to stdout
vcss fmt -w <path>          # format the file in place
vcss fmt --verify <path>    # exit 1 if the file is not formatted
vcss fmt - < styles.vcss    # read from stdin
vcss fmt --filename styles.vcss - < styles.vcss
vcss tokens <input>         # print resolved design tokens as JSON
vcss tokens -o tokens.json <input>
vcss lsp                    # only when built with -d langserver
```

`fmt -w` and `fmt --verify` are mutually exclusive. `fmt -w -` is rejected
because stdin has no file to rewrite. `--filename` gives stdin a virtual name
for diagnostics (and is rejected for file input), and `--` ends option parsing
so a path may start with `-`.

`fmt` normalizes line endings to LF, strips a UTF-8 BOM and guarantees a final
newline. An empty file stays empty, so `fmt --verify` succeeds on it. Input
without a final newline is rewritten, and `--verify` reports it as unformatted.

`fmt` is deliberately syntax-only. It formats a syntactically valid document
even when the compiler would later reject it for a semantic error (for example
an empty normal declaration). Use `vcss --check` or a normal compile when the
goal is semantic validation; `--verify` only answers whether formatting is
up to date.

`lsp` is not part of the default `vcss` build. Either embed it:

```sh
v -d langserver build -prod -o vcss ./cmd/cli
```

or build the standalone language server:

```sh
v -prod -o vcss-lsp ./cmd/lsp
```

`vcss-lsp` speaks LSP over stdio directly and does not need a subcommand.

Exit codes: `0` success, `1` compile/I/O error or a failed warning gate,
`2` usage error. `--deps` and `--deps=json` build the graph with the parser
without compiling, so they also work when the source has syntax errors or
missing modules. Add `--check` to validate as well.

`--deps` keeps the entry path exactly as written on the command line; module
paths are resolved and canonicalized. `compile_result.deps` in the API follows
the same rule. `--debug` prints the dependency paths to stderr.

## Diagnostics JSON

`--diagnostics=json` writes one JSON document to stdout and never writes CSS.
It works for both successful and failed compilations, so CI can consume the
same shape in every case:

```sh
vcss --diagnostics=json src/app.vcss > diagnostics.json
```

```json
{
  "version": 1,
  "error_count": 0,
  "warning_count": 1,
  "diagnostics": [
    {
      "severity": "warning",
      "category": "user",
      "code": "user",
      "layer": "core",
      "pass": "",
      "path": "src/app.vcss",
      "line": 1,
      "column": 1,
      "message": "deprecated token",
      "snippet": "",
      "includes": [],
      "includes_truncated": false
    }
  ]
}
```

`category` keeps the internal spelling (`type_`), while `code` is the stable
wire spelling (`type`) used by tooling. `layer` is `core` for compiler
warnings and `lint` for opt-in lint advisories; `pass` names the lint pass
(empty for core warnings). Errors carry `snippet` and `includes`; warnings have
an empty `snippet` and may carry `includes` when they cross a module or mixin
boundary.

`--diagnostics=json` is mutually exclusive with `-o`, `--deps`, `--deps=json`,
`--watch` and `--source-map`. `--max-warnings` and `--warnings-as-errors` still
control the exit code. With `--warnings-as-errors`, warnings are reported with
`"severity": "error"`.

This JSON is an internal stable format, not a GitHub/GitLab native annotation
format. SARIF and GitLab Code Quality adapters can be added on top of it later.

## Lint

Lint is opt-in and advisory. `--lint` enables it; a lint warning never blocks
emit and never changes the generated CSS. The default passes are `important`
(`!important` in a declaration) and `unused` (a top-level variable or mixin
that is never referenced; in a module only private `_` members are provable).
The opt-in `tokens` pass warns when a declaration literal already has a design
token with the same structural type and value. A token from a module imported
with `@use` is suggested as `ns.$token`; tokens from a module that is not
imported are not guessed.

Passes can be selected with a `vcss.config` file. Discovery walks upward from
the input file to `--root` (or the filesystem root) and uses the first file
found. `--config` reads an explicit file; `--no-config` disables discovery.

```ini
# vcss.config
[lint]
passes = important, naming
# `disable` removes a pass from the default or selected set.
disable = naming
```

The LSP discovers the same file from the open document up to the workspace
root, so editor diagnostics and `vcss --lint` agree. It watches `vcss.config`
through `workspace/didChangeWatchedFiles` and republishes diagnostics for open
documents when the file changes. A malformed config is reported as a diagnostic
on the open document instead of being ignored.

The format is strict: unknown sections, keys, duplicate keys and unknown pass
names are errors. `naming` checks class selectors for lowercase kebab-case
(BEM `__`/`--` suffixes are allowed) and is not in the default set because it
is opinionated.

## Design tokens

`vcss tokens <input>` resolves top-level variables and prints a deterministic
JSON report. It is a structural view, not a CSS-semantic one: a text value is
reported as `text`, never guessed to be a color or a keyword.

```sh
vcss tokens src/tokens.vcss > tokens.json
vcss tokens --format=json -o build/tokens.json src/tokens.vcss
```

```json
{
  "version": 1,
  "tokens": [
    {"name": "color-primary", "type": "text", "value": "#06c", "source": "src/tokens.vcss"},
    {"name": "space-sm", "type": "dimension", "value": "4px", "source": "src/tokens.vcss"}
  ]
}
```

Tokens from `@use`d modules are included with their resolved value (including
`@use ... with` overrides). Private `_` members are excluded. Tokens are sorted
by name and then by source, so the output is stable across runs and machines.
Types are `number`, `dimension`, `percentage`, `text`, `list` and `map`.
The JSON schema and the diagnostics schema are documented in
[JSON.md](JSON.md).

## Bundling

A bundle is not a separate command: one input — one output, and `@use` /
`@forward` pull the rest of the tree into that single file. The entry file is
the bundle.

```vcss
/* src/index.vcss */
@use "tokens.vcss";
@use "layout/header.vcss";
@use "layout/footer.vcss";
```

```sh
vcss src/index.vcss -o dist/bundle.css
```

Guarantees:

- The output order is the textual order of `@use` / `@forward` in each file; a
  module's own CSS follows the CSS of its dependencies.
- A module is emitted once per compilation, keyed by its resolved path, so a
  shared dependency is never duplicated.
- A `.css` module is inserted verbatim once, at the position of its first
  `@use` / `@forward`.
- `--source-map`, `--deps`, `--deps=json`, `--watch` and `--root`
  work on the whole graph. Raw `.css` modules are not mapped.
- Source maps are token-level for selectors, at-rule preludes, declaration
  properties and values, including interpolated values. Comments and raw CSS
  are intentionally unmapped. Flattening and mixins map back to the source
  token that produced the output.

A barrel of `@forward` concatenates CSS without creating namespaces, so files
that export the same names can be bundled together:

```vcss
/* src/index.vcss — pure CSS concatenation */
@forward "reset.css";
@forward "layout/header.vcss";
@forward "layout/footer.vcss";
```

A barrel of `@use` creates one namespace per module (the file name without the
extension); use `as` when two files share a name:

```vcss
@use "components/button.vcss" as component-button;
@use "legacy/button.vcss" as legacy-button;
```

To bundle without adding an entry file, feed it through stdin. `--filename`
sets the directory the module paths are resolved against:

```sh
printf '@use "a.vcss";\n@use "b.vcss";\n' |
	vcss --filename src/index.vcss - -o dist/bundle.css
```

A working barrel lives in [examples/index.vcss](../examples/index.vcss).

Not covered by design: glob imports (`@use "components/*.vcss"`), tree shaking,
several entry points per run (one entry per output), and `@import` resolution.
Generate a barrel with a script when the list is long, and keep the order
explicit.

## Header directives

A `.vcss` file may start with directive comments that override the build
defaults for that file only:

```vcss
/* @vcss: flatten */
.card {
	&__title { font-weight: bold; }
}
```

Grammar: `/* @vcss: name */` or `/* @vcss: name = value */`. Directives are
read only from the file header (before the first non-comment content); a
directive anywhere else is ignored with a warning. Unknown or malformed
directives warn and are ignored, so a file written for a newer release still
compiles. Directives never reach the CSS output.

`--flatten` / `--no-flatten` set the default; a directive overrides that
default for its own file, including files pulled in with `@use`. A module
without a directive inherits the mode of the file that includes it, so a
component keeps one output mode together with its helpers. A mixin body is
emitted with the mode of the file that includes it, not of the file that
defines it. Available directives:

| directive | meaning |
|---|---|
| `flatten` | flatten nesting and resolve `&` for this file |
| `no-flatten` | keep nesting for this file |

`flatten = true` and `flatten = false` are equivalent to the two forms above.
