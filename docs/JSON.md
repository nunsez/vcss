# Machine-readable JSON

vcss exposes two stable JSON documents. Both carry `"version": 1`; fields are
only added, never renamed or removed.

## Diagnostics

```sh
vcss --check --diagnostics=json app.vcss
vcss check --diagnostics=json app.vcss
```

The report contains `error_count`, `warning_count` and a flat `diagnostics`
array. Every item has:

| Field | Meaning |
| --- | --- |
| `severity` | `error` or `warning` |
| `category` | `lexical`, `parse`, `structure`, `name`, `type`, `io`, `limit`, `user`, `unsupported` or `lint` |
| `code` | Diagnostic code; `type` is spelled without the trailing underscore |
| `layer` | `core` (always runs, can block emit) or `lint` (opt-in, never blocks emit) |
| `pass` | Lint pass name (`important`, `naming`, `unused`, `tokens`) or `""` for core |
| `path`, `line`, `column` | Source location, 1-based |
| `message`, `snippet` | Human-readable text |
| `includes` | `included from` frames, each `{path, line, column}` |
| `includes_truncated` | True when the include chain was cut at the limit |

Schema: [`schema/diagnostics-v1.schema.json`](schema/diagnostics-v1.schema.json).

## Design tokens

```sh
vcss tokens --format=json app.vcss
vcss tokens --format=json -o tokens.json app.vcss
```

The report contains a deterministically ordered `tokens` array. Every item has
`name` (without `$`), `type`, `value` and `source`.

`type` is structural, not semantic: `number`, `dimension`, `percentage`,
`text`, `list` or `map`. A text value is never guessed to be a color or a CSS
keyword.

Schema: [`schema/tokens-v1.schema.json`](schema/tokens-v1.schema.json).

## Stability

- The `version` field is the compatibility contract.
- Consumers should ignore unknown fields.
- Ordering is deterministic: diagnostics are sorted by path, line, column and
  message; tokens by name and source.
