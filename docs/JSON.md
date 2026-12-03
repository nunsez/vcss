# Machine-readable JSON

vcss exposes two stable JSON documents: compiler diagnostics and lint
findings. Both carry `"version": 1` and are compatibility views over the shared
`Diagnostic` envelope in `diagnostics.v`. The compiler and lint build that
model directly; the LSP converts it to protocol diagnostics.

## Diagnostics

```sh
vcss --check --diagnostics=json app.vcss
```

The report contains `error_count`, `warning_count` and a flat `diagnostics`
array. Every item has:

| Field | Meaning |
| --- | --- |
| `severity` | `error` or `warning` |
| `source` | `vcss`, `vcss-lint` or `vcss-css` |
| `category` | `lexical`, `parse`, `structure`, `name`, `type_`, `io`, `limit`, `user` or `unsupported` |
| `code` | Diagnostic code; `type_` is spelled as `type` |
| `path`, `line`, `column` | Source location, 1-based |
| `end_line`, `end_column` | End of the range, 1-based; equal to the start when a token has no width |
| `message`, `snippet` | Human-readable text |
| `includes` | `included from` frames, each `{path, line, column}` |
| `includes_truncated` | True when the include chain was cut at the limit |

Errors carry `snippet` and `includes`; warnings have an empty `snippet` and may
carry `includes` when they cross a module or mixin boundary.

Schema: [`schema/diagnostics-v1.schema.json`](schema/diagnostics-v1.schema.json).

## Lint

```sh
vcss lint --format=json src/app.vcss
```

The report contains `diagnostic_count` and a flat `diagnostics` array. Every
item has:

| Field | Meaning |
| --- | --- |
| `rule` | lint rule name |
| `severity` | `hint`, `warning` or `error` from config; `off` findings are omitted |
| `path`, `line`, `column` | Source location, 1-based |
| `end_line`, `end_column` | End of the range, 1-based; equal to the start when a token has no width |
| `message` | Human-readable text |

A baseline is the same finding identity without locations:

```json
{
  "version": 1,
  "findings": [
    {
      "rule": "important",
      "path": "src/app.vcss",
      "message": "Avoid !important on 'color'"
    }
  ]
}
```

Lint JSON is separate from compiler diagnostics: lint is opt-in and never
changes `--diagnostics=json`. Schemas:
[`schema/lint-report-v1.schema.json`](schema/lint-report-v1.schema.json),
[`schema/lint-config-v1.schema.json`](schema/lint-config-v1.schema.json) and
[`schema/lint-baseline-v1.schema.json`](schema/lint-baseline-v1.schema.json).
