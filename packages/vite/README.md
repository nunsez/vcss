# @vcss/vite

Vite plugin for [vcss](https://github.com/vcss-lang/vcss). It compiles
`.vcss` files to CSS and leaves targets, minification and prefixes to Vite and
Lightning CSS.

```sh
npm install -D @vcss/vite
```

`vcss` must be available on `PATH`, or set `VCSS_BIN` / `command`.

```js
// vite.config.js
import { defineConfig } from 'vite'
import vcss from '@vcss/vite'

export default defineConfig({
  plugins: [vcss()],
  css: {
    transformer: 'lightningcss',
  },
})
```

```js
// src/main.js
import './app.vcss'
```

The plugin:

- resolves `.vcss` to a virtual CSS module so Vite's CSS pipeline handles it;
- calls `vcss transform --json` with the file contents;
- returns the CSS and source map;
- registers `@use`/`@forward` dependencies with `addWatchFile`;
- invalidates importers when a dependency changes.

Options:

```js
vcss({
  command: '/usr/local/bin/vcss',
  config: 'ci/.vcss.json5',
  root: 'src',
  aliases: { tokens: 'src/tokens' },
})
```

`.vcss.json5` discovery works per input file. Explicit `root`/`aliases` win.
