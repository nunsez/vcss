# CLI reference

```
vcss [options] <input>
vcss build [options] <input>   # compile (default)
vcss check [options] <input>   # validate only
vcss deps [options] <input>    # dependency graph
```

| option | meaning |
|---|---|
| `-o, --out <path>` | write output; `-` means stdout |
| `--root <dir>` | restrict file modules to `<dir>` |
| `--config <path>` | use an explicit `.vcss.json5` |
| `--check` | validate only (no CSS or source map); exit 1 on error |
| `--max-warnings <n>` | exit 1 when there are more than `<n>` warnings; `0` means any warning fails |
| `--warnings-as-errors` | print warnings with `error:` severity and exit 1 if any warning exists |
| `--diagnostics=json` | write errors and warnings as JSON to stdout; implies check-only and writes no CSS |
| `--json` | machine-readable output for build/check/deps (alias of the JSON mode) |
| `--deps` | print a Make/Ninja depfile (no CSS is written; works on broken sources) |
| `--deps=json` | print dependencies as JSON (no CSS is written; works on broken sources) |
| `--source-map` | write `<out>.map`; requires `-o <path>`; cannot be combined with `--check`; raw CSS modules map 1:1 per line |
| `--filename <path>` | virtual filename for stdin only |
| `-h, --help` | help |
| `-V, --version` | version |

Subcommands:

```sh
vcss fmt <path>...          # print formatted source to stdout
vcss fmt -w <path>...       # format files in place
vcss fmt --verify <path>... # exit 1 if a file is not formatted
vcss fmt - < styles.vcss    # read from stdin
vcss fmt --filename styles.vcss - < styles.vcss
vcss lint <path>            # opt-in lint (not part of a build)
vcss lint --format=json <path>
vcss transform --json       # JSON request on stdin, JSON response on stdout
vcss lsp                    # only when built with -d langserver
```

`fmt -w` and `fmt --verify` are mutually exclusive. `fmt -w -` is rejected
because stdin has no file to rewrite. `--filename` gives stdin a virtual name
for diagnostics (and is rejected for file input), and `--` ends option parsing
so a path may start with `-`. By default a single input is printed to stdout;
multiple inputs require `-w` or `--verify`.

`fmt` normalizes line endings to LF, strips a UTF-8 BOM, guarantees a final
newline and formats from the lossless CST: canonical blocks and declarations,
collapsed code whitespace, preserved strings/raw literals/comments. Blank
lines between statements are kept (at most one in a row); trailing line
comments are preserved. An empty file stays empty, so `fmt --verify` succeeds
on it.

`fmt` is syntax-only: it formats a syntactically valid document even when the
compiler would later reject it for a semantic error. Use `vcss --check` or a
compile when the goal is semantic validation; `--verify` only answers whether
formatting is up to date.

`lsp` is not part of the default `vcss` build. Either embed it:

```sh
v -d langserver build -prod -o vcss ./cmd/cli
```

or build the standalone language server:

```sh
v -prod -o vcss-lsp ./cmd/lsp
```

`vcss-lsp` speaks LSP over stdio directly and does not need a subcommand.

`vcss transform --json` is the embedding contract for Vite/Rollup: it reads one
JSON request from stdin, writes CSS + source map + deps + diagnostics, and never
touches the filesystem. See [Embedding](INTEGRATION.md#vcss-transform---json).

Exit codes: `0` success, `1` compile/I/O error or a failed warning gate,
`2` usage error. `--deps` and `--deps=json` build the graph with the parser
without compiling, so they also work when the source has syntax errors or
missing modules. Add `--check` to validate as well.

`--deps` keeps the entry path exactly as written on the command line; module
paths are resolved and printed in the same relative or absolute form returned by
`resolve_module_path`. `compile_result.deps` in the API follows the same rule.
If the graph hits the dependency-file or loaded-byte limit, `--deps` fails
instead of printing a partial rebuild set.

## One input

`vcss` compiles exactly one entry file. Without `-o` the CSS goes to stdout;
with `-o <path>` it goes to that file. Use Vite/Rollup for multi-entry builds,
output naming, hashing and cleaning. This keeps the CLI a preprocessor, not a
bundler.

## Bundling

A bundle is one entry file plus everything it reaches through `@use` and
`@forward`:

```sh
vcss src/index.vcss -o dist/bundle.css
```

Each reachable module contributes its CSS once, dependencies first, so a barrel
file that only `@forward`s other modules still produces one stylesheet. Raw
`.css` modules are inserted verbatim and `@import` is emitted as written, never
resolved or read. Use `--deps` to list the `@use`/`@forward` files a bundle
actually reads and `--source-map` to map the result back to them.

`.css` modules are raw `@use` data, not lint or format targets: `vcss lint`
and `vcss fmt` accept `.vcss` files and directories. A directory lint still
reads `.css` modules to make custom properties from `@use "file.css"` visible
to the `.vcss` files that include them. Build and check reject `.css` as the
entry file; raw CSS remains an `@use` input.

## Lint

`vcss lint` is opt-in: `vcss build`, `--check` and `--warnings-as-errors`
never run it. Lint has eight rules:

| rule | finding |
|---|---|
| `unknown-property` | a static CSS property name is absent from the MDN tables |
| `duplicate-property` | the same property is declared twice in one scope |
| `empty-rule` | a rule body has no declarations or nested statements (comments do not count) |
| `important` | a declaration uses `!important` |
| `unused-variable` | a local variable or loop variable is never referenced; top-level variables and `_` names are ignored |
| `unknown-at-rule` | a static CSS at-rule name is absent from the MDN tables |
| `undefined-custom-property` | a `var(--name)` reference has no declaration in the file |
| `unused-custom-property` | a nested `--name` declaration is never referenced in its scope |

```sh
vcss lint src/app.vcss
vcss lint src/                  # recursive; every .vcss file
vcss lint --rules unknown-property,empty-rule src/app.vcss
vcss lint --rules=all src/app.vcss
vcss lint --ignore duplicate-property src/app.vcss
vcss lint --config ci/.vcss.json5 src/
vcss lint --baseline vcss-lint-baseline.json src/
vcss lint --write-baseline vcss-lint-baseline.json src/
vcss lint --format=json src/app.vcss
vcss lint --json src/app.vcss
vcss lint --max-warnings=10 src/app.vcss
```

Text output is `path:line:column: severity: message [rule]`, where severity is
the configured `hint`, `warning` or `error`. Exit code is `1`
when findings exist (or a file cannot be parsed/read), `0` when the target is
clean, and `2` for usage errors. `--max-warnings <n>` changes the failure
threshold to `> n` findings.

A directory is walked recursively and only `.vcss` files are linted; output is
stable by path. `--filename` is valid only for stdin.

### Config

`--config <path>` loads an explicit `.vcss.json5`. Without the flag,
`vcss lint` discovers `.vcss.json5` from the first input and its parents. The
same file supplies `root`, aliases and warning defaults for build/check; see
[Project config](CONFIG.md). CLI `--rules` overrides config `rules`; CLI
`--ignore` and config `ignore` are merged. `lint.overrides` applies rules,
ignores and severities to matching slash-separated globs (`*`, `?`, `**`);
later overrides win:

```json5
{
  lint: {
    rules: ["unknown-property", "duplicate-property", "important"],
    ignore: ["empty-rule"],
    severity: {
      important: "error",
      unused-variable: "hint",
    },
    overrides: [
      {
        files: ["src/legacy/**"],
        ignore: ["important"],
        severity: { unused-variable: "off" },
      },
    ],
  },
}
```

`lint.rules` is optional; an empty list means the default three rules. `all`
is only valid in `rules`; `ignore` and `severity` take explicit rule names.
`lint.severity` accepts `off`, `hint`, `warning` or `error`; `off` suppresses
the rule. Unknown rule names or severities are a config/usage error.
`lint.maxWarnings` applies to lint findings; the compiler warning gate remains
CLI `--max-warnings`.

Inline suppression comments apply to lint output and the LSP:

```vcss
// vcss-lint-disable-next-line important
.a { color: red !important; }

.b { color: red !important; } // vcss-lint-disable-line important
```

An empty rule list disables every rule on that line. Schema:
[`schema/lint-config-v1.schema.json`](schema/lint-config-v1.schema.json).

The LSP reads the same `.vcss.json5` from workspace roots when lint is enabled.
Its settings are `vcss.lint.enabled`, `vcss.lint.rules`, `vcss.lint.ignore`,
`vcss.lint.severity`, `vcss.lint.config` and `vcss.lint.baseline`. Settings
that the client does not send fall back to `.vcss.json5`; an explicit client
setting wins. `vcss.lint.enabled` is tri-state: omitted means "use the project
config", while `true`/`false` explicitly enables or disables lint.

### Baseline

`--write-baseline <path>` records current findings and exits `0`. A baseline
matches by rule, path and message, so moving a line does not invalidate it.
Entry paths are relative to the baseline file's directory; the same base is
used when applying the baseline, including absolute lint targets and a
baseline stored outside the project. With `--format=json`, `--write-baseline`
prints `{version, path, findings}` instead of a text confirmation.
`--baseline <path>` suppresses recorded
findings; without the flag,
`lint.baseline` from `.vcss.json5` is used, or `vcss-lint-baseline.json` next to
the config (or in the current directory) when present. The LSP applies the same
baseline. Schema:
[`schema/lint-baseline-v1.schema.json`](schema/lint-baseline-v1.schema.json).

Directory runs collect custom properties from every `.vcss` file before linting,
so `undefined-custom-property` and `unused-custom-property` are workspace-aware.

JSON output is one document:

```json
{
  "version": 1,
  "diagnostic_count": 1,
  "diagnostics": [
    {
      "rule": "unknown-property",
      "severity": "warning",
      "path": "src/app.vcss",
      "line": 2,
      "column": 3,
      "message": "Unknown CSS property 'colr'"
    }
  ]
}
```

Custom properties (`--*`), vendor-prefixed names and interpolated property
names are skipped by `unknown-property`, matching the LSP. The CLI has no
`--fix`; the LSP offers quick fixes for duplicate declarations, `!important`
and lint suppression. Schema for JSON output:
[`schema/lint-report-v1.schema.json`](schema/lint-report-v1.schema.json).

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
      "source": "vcss",
      "category": "user",
      "code": "user",
      "path": "src/app.vcss",
      "line": 1,
      "column": 1,
      "end_line": 1,
      "end_column": 1,
      "message": "deprecated token",
      "snippet": "",
      "includes": [],
      "includes_truncated": false
    }
  ]
}
```

`category` keeps the internal spelling (`type_`); `code` is the wire spelling
tooling should use. Field-by-field semantics and the schema live in
[JSON.md](JSON.md).

`--diagnostics=json` is mutually exclusive with `-o`, `--deps`, `--deps=json`
and `--source-map`. `--max-warnings` and `--warnings-as-errors` still
control the exit code. With `--warnings-as-errors`, warnings are reported with
`"severity": "error"`.

This JSON is an internal stable format, not a GitHub/GitLab native annotation
format.

## Security

`@use`/`@forward` read files relative to the importing file. Pass `--root <dir>`
when compiling untrusted sources so a module cannot escape the project
directory. `--source-map` embeds the source text of every dependency in
`sourcesContent`; treat the map as source code.
