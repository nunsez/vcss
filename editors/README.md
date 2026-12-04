# Editor support

- `vscode/` — VS Code language extension (`.vcss`): TextMate grammar,
  language configuration and an LSP client for `vcss-lsp`.
- `zed/` — Zed language extension: Tree-sitter grammar, highlighting,
  brackets, indentation, outline queries and a `vcss-lsp` language server.
- `helix/` — Helix `languages.toml` snippet and Tree-sitter queries for
  highlighting, indentation, textobjects and comment injection.

All three highlight `$name` in values, selectors (`.col-$i`) and at-rule
preludes; `#{expr}` keeps its own scope. Quoted and backtick raw strings are
recognized, including raw strings that span lines. The editor grammars follow
the current syntax: `$x := value` declares, `$x = value` assigns, maps use
`(key: value)` / `()`, and named arguments use `$name: value`. The removed
`!default` / `!global` flags are not highlighted. VS Code splits a custom
property name like `--bs-$name` into a property prefix and a variable; the
Tree-sitter grammars keep it one `property_name` token.

## Zed

Install `editors/zed` as a dev extension (`zed: install dev extension`) or
publish it as a normal Zed extension. The extension downloads the grammar from
the `vcss` repository at the revision pinned in `extension.toml`, so after
changing `editors/zed/grammar/` update both `rev` and `path` if needed.

The grammar is **vcss-specific**, not the SCSS grammar. vcss supports `//`
line comments (parsed as `js_comment`) and `/* ... */` block comments. It
deliberately does not support `@function`, `@while`, `@for`, `@extend`,
`@at-root` or `@debug`; those directives are parsed so editors can highlight
them, but the compiler rejects them.

The extension starts `vcss-lsp` from `PATH`. Build it with:

```sh
v -prod -o vcss-lsp ./cmd/lsp
```

## VS Code

Open `editors/vscode`, run `npm install`, then press `F5` to launch the
extension development host. The extension starts `vcss-lsp` from `PATH`.
Package it with `vsce package` for distribution.

## LSP settings

The same settings work in every editor. VS Code exposes them under
`Settings > vcss`; Zed and Helix pass them as LSP `initializationOptions`.

| setting | values | default | meaning |
|---|---|---|---|
| `vcss.css.unknownProperties` | `off`, `hint`, `warning` | `warning` | unknown CSS property diagnostics |
| `vcss.lint.enabled` | boolean | unset (project config) | publish opt-in lint findings |
| `vcss.lint.rules` | array of rule names | unset (project config) | rules used when lint is enabled; `[]` means the default rules |
| `vcss.lint.ignore` | array of rule names | unset (project config) | rules to suppress |
| `vcss.lint.severity` | object: rule -> `off`/`hint`/`warning`/`error` | unset (project config) | per-rule severity |
| `vcss.lint.config` | path | `""` (discover) | explicit `.vcss.json5`; empty searches workspace roots and parents |
| `vcss.lint.baseline` | path | `""` (discover) | explicit baseline; empty discovers `vcss-lint-baseline.json` next to the config |

Lint rules: `unknown-property`, `duplicate-property`, `empty-rule`,
`important`, `unused-variable`, `unknown-at-rule`,
`undefined-custom-property`, `unused-custom-property`. Inline
`// vcss-lint-disable-next-line` and `// vcss-lint-disable-line` comments are
honoured by both the CLI and the LSP.

Zed `settings.json`:

```json
{
  "lsp": {
    "vcss-lsp": {
      "settings": {
        "vcss": {
          "css": { "unknownProperties": "warning" },
          "lint": {
            "enabled": true,
            "rules": ["unknown-property", "important"],
            "severity": { "important": "error" },
            "baseline": ""
          }
        }
      }
    }
  }
}
```

Helix `languages.toml` (also present in `helix/languages.toml`):

```toml
[language-server.vcss-lsp.config.vcss.css]
unknownProperties = "warning"

[language-server.vcss-lsp.config.vcss.lint]
enabled = true
rules = ["unknown-property", "important"]
baseline = ""

[language-server.vcss-lsp.config.vcss.lint.severity]
important = "error"
```

## Helix

Helix has no extension mechanism, so the language is installed into the user
config:

1. Append `editors/helix/languages.toml` to `~/.config/helix/languages.toml`.
2. Copy `editors/helix/runtime/queries/vcss/` to
   `~/.config/helix/runtime/queries/vcss/`.
3. Build the grammar:

   ```sh
   hx --grammar fetch
   hx --grammar build
   ```

4. Verify with `hx --health vcss`.

Helix reuses the Zed Tree-sitter grammar through the `subpath` field in
`languages.toml`; after changing `editors/zed/grammar/`, update `rev` there as
well.

The LSP server is enabled through `vcss-lsp`. Build the standalone binary:

```sh
v -prod -o vcss-lsp ./cmd/lsp
```

and put it on `PATH`. Alternatively, embed the LSP in `vcss` with
`-d langserver` and change the Helix server entry to `command = "vcss"` with
`args = ["lsp"]`. Formatting is available with `:format` (the LSP uses tabs,
matching `vcss fmt`).
