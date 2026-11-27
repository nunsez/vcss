# Editor support

- `vscode/` — VS Code language extension (`.vcss`): TextMate grammar and
  language configuration.
- `nvim/` — Vim/Neovim syntax file, filetype detection and a Tree-sitter query
  stub.
- `zed/` — Zed language extension: Tree-sitter grammar, highlighting,
  brackets, indentation and outline queries.

## Zed

Install `editors/zed` as a dev extension (`zed: install dev extension`) or
publish it as a normal Zed extension. The extension downloads the grammar from
the `vcss` repository at the revision pinned in `extension.toml`, so after
changing `editors/zed/grammar/` update both `rev` and `path` if needed.

The grammar is **vcss-specific**, not the SCSS grammar. vcss deliberately does
not support SCSS `//` comments, `@function`, `@while`, `@for`, `@extend`,
`@at-root` or `@debug`; those directives are parsed but should be treated as
unsupported by tooling.
