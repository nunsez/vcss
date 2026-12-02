# Machine-readable JSON

vcss exposes one stable JSON document: diagnostics. It carries `"version": 1`.

## Diagnostics

```sh
vcss --check --diagnostics=json app.vcss
```

The report contains `error_count`, `warning_count` and a flat `diagnostics`
array. Every item has:

| Field | Meaning |
| --- | --- |
| `severity` | `error` or `warning` |
| `category` | `lexical`, `parse`, `structure`, `name`, `type_`, `io`, `limit`, `user` or `unsupported` |
| `code` | Diagnostic code; `type_` is spelled as `type` |
| `path`, `line`, `column` | Source location, 1-based |
| `message`, `snippet` | Human-readable text |
| `includes` | `included from` frames, each `{path, line, column}` |
| `includes_truncated` | True when the include chain was cut at the limit |

Errors carry `snippet` and `includes`; warnings have an empty `snippet` and may
carry `includes` when they cross a module or mixin boundary.

Schema: [`schema/diagnostics-v1.schema.json`](schema/diagnostics-v1.schema.json).
