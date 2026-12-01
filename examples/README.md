# Examples

- `tokens.vcss` — shared variables. It only declares variables, so compiling it
alone produces empty CSS; use it from another file via `@use`.
- `bem.vcss` — BEM component with `&`; it declares `/* @vcss: flatten */`, so it
needs no flag.
- `utilities.vcss` — utility classes with `@each`.
- `theme.vcss` — mixin + conditional theme.
- `index.vcss` — barrel file: `@use` of all of the above, so one compile
  produces the whole bundle.

The `.vcss` sources are formatted with `vcss fmt`, so they use tabs; the
compiler emits CSS with two spaces.

```sh
vcss examples/bem.vcss -o /tmp/bem.css
vcss examples/index.vcss -o /tmp/examples.css
```
