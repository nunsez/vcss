# vcss + Vite + Lightning CSS

This example shows the intended boundary:

```text
.vcss  →  @vcss/vite  →  CSS  →  Vite/Lightning CSS  →  production CSS
```

- `vcss` resolves `@use`/`@forward`, variables and mixins.
- `@vcss/vite` compiles `.vcss` to CSS and wires dependencies/HMR.
- Lightning CSS handles browser targets, prefixes and minification.

```sh
npm install
npm run dev
npm run build
```

`vcss` must be on `PATH`, or set `VCSS_BIN`:

```sh
VCSS_BIN=/path/to/vcss npm run dev
```
