# vcss for VS Code

This extension provides the `.vcss` language and a client for `vcss-lsp`.

## Settings

The extension contributes `vcss.css.unknownProperties`, `vcss.lint.enabled`,
`vcss.lint.rules`, `vcss.lint.ignore`, `vcss.lint.severity` and
`vcss.lint.config`. They are sent to the language server as the `vcss`
configuration section. The extension also validates `vcss-lint.json` against
`schema/lint-config-v1.schema.json`.

## Development

```sh
cd editors/vscode
npm install
```

Build or install `vcss-lsp` and put it on `PATH`:

```sh
v -prod -o vcss-lsp ./cmd/lsp
```

Then open this directory in VS Code and press `F5` (Run Extension), or package
it with `vsce package`.
