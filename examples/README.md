# Examples

- `tokens.vcss` — design tokens. It only declares variables, so compiling it
alone produces empty CSS; use it from another file via `@use`.
- `bem.vcss` — BEM component with `&` (use `--flatten`).
- `utilities.vcss` — utility classes with `@each`.
- `theme.vcss` — mixin + conditional theme.

The `.vcss` sources are formatted with `vcss fmt`, so they use tabs; the
compiler emits CSS with two spaces by default.

```sh
vcss --flatten examples/bem.vcss -o /tmp/bem.css
```
