# Editor support

- `vscode/` — VS Code language extension (`.vcss`): TextMate grammar and
  language configuration.
- `nvim/` — Vim/Neovim syntax file, filetype detection and a Tree-sitter query
  stub.

Install by copying the directory into your editor's extension/plugin path.

The grammar is **vcss-specific**, not the SCSS grammar. vcss deliberately does
not support SCSS `//` comments, `@function`, `@while`, `@for`, `@extend`,
`@at-root` or `@debug`; those directives are marked as invalid instead of being
highlighted as valid SCSS.
