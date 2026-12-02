# vcss Tree-sitter grammar

This grammar is derived from
[`tree-sitter-scss`](https://github.com/tree-sitter-grammars/tree-sitter-scss)
(MIT, Copyright (c) 2024 Amaan Qureshi) and adapted for vcss:

- vcss lists use `[...]`;
- vcss maps use `(...)`, including the empty map `()`, and `{}` is always a
  block;
- backtick raw literals are one `raw_string` token, so their braces and
  newlines never look like structure;
- `//` line comments reuse the inherited `js_comment` node, so editors can
  highlight them without a custom rule;
- `$name := value` / `$name = value`, `@use ... as` / `with`, `@forward`,
  `@include ns.mixin` with named arguments, `@content(...)` with named
  arguments, and `@include ... using (...)` are supported;
- unsupported SCSS directives are still parsed so editors can highlight them.

Only the files needed by Zed are kept here:

```text
grammar.js
tree-sitter.json
LICENSE
src/parser.c
src/scanner.c
src/grammar.json
src/node-types.json
src/tree_sitter/
```

To regenerate the parser, install `tree-sitter-cli` and `tree-sitter-css`,
then run:

```sh
npm install --no-save tree-sitter-cli tree-sitter-css@0.23.2
npx tree-sitter generate
```

`tree-sitter-css@0.23.2` must be resolvable by `grammar.js`. Newer releases
switched to ESM and no longer load through the CommonJS `require` in
`grammar.js` without changes.

`src/scanner.c` is based on the upstream scanner, but the pseudo-class and
descendant-operator lookahead skips `#{...}` interpolation. Without this,
`background: #{$bg};` is mistaken for a pseudo-class selector because the
interpolation brace looks like a block opener. The concatenation scanner also
accepts `$`, so `.col-$i` and `--bs-$name` join a variable to an identifier.

Quick check against the examples:

```sh
tree-sitter parse -p . ../../../examples/*.vcss
```
