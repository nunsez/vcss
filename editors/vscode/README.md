# vcss for VS Code

This extension provides the `.vcss` language and a client for `vcss-lsp`.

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
