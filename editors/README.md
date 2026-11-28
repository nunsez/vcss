# Editor support

- `vscode/` — VS Code language extension (`.vcss`): TextMate grammar,
  language configuration and an LSP client for `vcss-lsp`.
- `nvim/` — Vim/Neovim syntax file, filetype detection and an LSP autostart
  plugin for `vcss-lsp`.
- `zed/` — Zed language extension: Tree-sitter grammar, highlighting,
  brackets, indentation, outline queries and a `vcss-lsp` language server.
- `helix/` — Helix `languages.toml` snippet and Tree-sitter queries for
  highlighting, indentation, textobjects and comment injection.

## Zed

Install `editors/zed` as a dev extension (`zed: install dev extension`) or
publish it as a normal Zed extension. The extension downloads the grammar from
the `vcss` repository at the revision pinned in `extension.toml`, so after
changing `editors/zed/grammar/` update both `rev` and `path` if needed.

The grammar is **vcss-specific**, not the SCSS grammar. vcss deliberately does
not support SCSS `//` comments, `@function`, `@while`, `@for`, `@extend`,
`@at-root` or `@debug`; those directives are parsed but should be treated as
unsupported by tooling.

The extension starts `vcss-lsp` from `PATH`. Build it with:

```sh
v -prod -o vcss-lsp ./cmd/lsp
```

## Neovim

Copy `editors/nvim/` into your runtimepath (for example with a plugin manager)
and install `vcss-lsp` on `PATH`:

```sh
v -prod -o vcss-lsp ./cmd/lsp
```

The plugin starts the server on the `vcss` filetype. If you prefer a manual
setup, add this to your config:

```lua
vim.lsp.start({
  name = "vcss-lsp",
  cmd = { "vcss-lsp" },
  root_dir = vim.fn.getcwd(),
})
```

## VS Code

Open `editors/vscode`, run `npm install`, then press `F5` to launch the
extension development host. The extension starts `vcss-lsp` from `PATH`.
Package it with `vsce package` for distribution.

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
