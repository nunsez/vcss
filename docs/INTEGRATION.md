# Embedding vcss

vcss is a preprocessor, not a bundler. It owns the vcss language, module
resolution, source maps and diagnostics. Vite/Rollup own bundling, dev server,
HMR and output naming. Lightning CSS owns browser targets, prefixes,
minification and lowering.

```text
.vcss → vcss → CSS + map + deps → Vite/Rollup → Lightning CSS → production
```

## `vcss transform --json`

`transform` is the stable headless contract for tools. It reads one JSON
request from stdin and writes one JSON response to stdout. It writes no files.

```sh
printf '%s' '{"filename":"src/app.vcss","source":".a { color: red; }"}' \
  | vcss transform --json
```

Request:

```json
{
  "version": 1,
  "filename": "src/app.vcss",
  "source": ".a { color: red; }",
  "root": "src",
  "aliases": { "tokens": "src/tokens" },
  "sourceMap": true,
  "config": ".vcss.json5"
}
```

Only `filename` and `source` are required. `version` is optional and defaults
to `1`; any other value is rejected. Unknown request fields are rejected so
typos do not silently change the result. `config` selects an explicit
`.vcss.json5`; otherwise it is discovered from `filename`. Explicit `root` and
`aliases` override the config.

`filename`, `root`, `aliases` and `config` are local-tool inputs. The transform
protocol trusts the caller and may read files reachable from those paths; do not
expose it as a network service without an explicit sandbox.

Response:

```json
{
  "version": 1,
  "css": ".a { color: red; }\n",
  "sourceMap": "{\"version\":3,...}",
  "deps": ["/abs/src/app.vcss"],
  "depsTruncated": false,
  "warnings": [],
  "errors": []
}
```

`sourceMap` is a JSON string (empty when disabled or unavailable). `deps`
contains the entry and every resolved `@use`/`@forward` file. Diagnostics use
the same shape as `--diagnostics=json`.

Exit codes: `0` success, `1` compile error, `2` invalid request/usage. On
`1`/`2` stdout still contains a JSON response with `errors`.

## Vite

`@vcss/vite` is a thin adapter over `transform --json`:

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

The plugin resolves `.vcss` to a virtual CSS module, calls
`vcss transform --json`, returns CSS and the source map, registers dependencies
with `addWatchFile`, and invalidates importers when a dependency changes.

Options:

```js
vcss({
  command: '/usr/local/bin/vcss',
  config: 'ci/.vcss.json5',
  root: 'src',
  aliases: { tokens: 'src/tokens' },
})
```

`vcss` must be on `PATH` or `VCSS_BIN` must point to it. See
[`packages/vite`](../packages/vite/README.md) and the
[example](../examples/vite-lightningcss).

## Lightning CSS

Use Lightning CSS after vcss. Do not ask vcss to lower syntax, add prefixes or
minify: it emits standard CSS and leaves those decisions to the post-processor.

```js
import browserslist from 'browserslist'
import { browserslistToTargets } from 'lightningcss'

export default defineConfig({
  css: {
    transformer: 'lightningcss',
    lightningcss: {
      targets: browserslistToTargets(browserslist('>= 0.5%')),
    },
  },
})
```

This keeps source maps chained: vcss maps generated CSS back to `.vcss`,
Lightning CSS maps its output back to vcss's CSS, and Vite composes the chain.

## Standalone CLI

The same boundary works without Node:

```sh
vcss src/app.vcss -o build/app.css
lightningcss --minify --targets '>= 0.5%' build/app.css -o dist/app.css
```

`--deps`/`--deps=json` remain available for Make/Ninja and custom watchers.
`--watch` was removed: use Vite HMR, `watchexec` or `entr`.
