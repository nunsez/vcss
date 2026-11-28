# CLI reference

```
vcss [options] <input>
```

| option | meaning |
|---|---|
| `-o, --out <path>` | write output; `-` means stdout |
| `--root <dir>` | restrict file modules to `<dir>` |
| `--no-io` | disable file modules; `vcss:*` still works |
| `--flatten` | emit flat CSS and resolve `&` |
| `--check` | compile only; exit 1 on error |
| `--deps` | print a Make/Ninja depfile (no CSS is written; works on broken sources) |
| `--deps=json` | print dependencies as JSON (no CSS is written; works on broken sources) |
| `--debug` | print dependency paths to stderr |
| `--watch` | recompile when a dependency changes; requires a file input (not `-`), uses an in-memory module cache, adaptive 50–200 ms polling, and discovers dependencies with the parser so missing modules are watched too |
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
vcss lsp                    # only when built with -d langserver
```

`fmt -w` and `fmt --verify` are mutually exclusive. `fmt -w -` is rejected
because stdin has no file to rewrite. `--filename` gives stdin a virtual name
for diagnostics (and is rejected for file input), and `--` ends option parsing
so a path may start with `-`.

`lsp` is not part of the default `vcss` build. Either embed it:

```sh
v -d langserver build -prod -o vcss ./cmd/cli
```

or build the standalone language server:

```sh
v -prod -o vcss-lsp ./cmd/lsp
```

`vcss-lsp` speaks LSP over stdio directly and does not need a subcommand.

Exit codes: `0` success, `1` compile/I/O error, `2` usage error.
`--deps` and `--deps=json` build the graph with the parser without compiling,
so they also work when the source has syntax errors or missing modules. Add
`--check` to validate as well.
