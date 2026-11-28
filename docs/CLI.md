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
| `--deps` | print a Make/Ninja depfile |
| `--deps=json` | print dependencies as JSON |
| `--debug` | print the module graph to stderr |
| `--watch` | recompile when a dependency changes; uses an in-memory module cache, adaptive 50–200 ms polling and watches missing modules |
| `--source-map` | write `<out>.map` (requires `-o`); raw CSS modules are unmapped |
| `--filename <path>` | virtual filename for stdin |
| `-h, --help` | help |
| `-V, --version` | version |

Subcommands:

```sh
vcss fmt <path>
vcss fmt --verify <path>
vcss fmt - < styles.vcss
vcss lsp          # only when built with -d langserver
```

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
