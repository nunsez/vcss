# CLI reference

```
vcss [options] <input>
```

| option | meaning |
|---|---|
| `-o, --out <path>` | write output; `-` means stdout |
| `--root <dir>` | restrict `@load` to `<dir>` |
| `--no-io` | disable `@load` |
| `--flatten` | emit flat CSS and resolve `&` |
| `--indent <n>` | `0`, `2`, `4`, or `tab` |
| `--check` | compile only; exit 1 on error |
| `--deps` | print a Make/Ninja depfile |
| `--deps=json` | print dependencies as JSON |
| `--debug` | print the `@load` graph to stderr |
| `--watch` | recompile when a dependency changes |
| `--source-map` | write `<out>.map` (requires `-o`); literal `@load` inserts are unmapped |
| `--filename <path>` | virtual filename for stdin |
| `-h, --help` | help |
| `-V, --version` | version |

Subcommands:

```sh
vcss fmt <path>
vcss fmt --verify <path>
vcss fmt --indent tab <path>
vcss lsp
```

Exit codes: `0` success, `1` compile/I/O error, `2` usage error.
