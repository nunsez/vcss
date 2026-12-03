# vcss

A CSS preprocessor written in V: variables, conditionals, loops, mixins,
modules and interpolation — plus a typed, tooling-first compile layer. It
validates its own language and CSS *structure* (balanced blocks, safe
interpolation, selector shape), never CSS property grammar or browser support.
The core is one binary with zero dependencies; the optional Vite plugin is a
thin adapter over `vcss transform --json`.

Language specification: [SPECIFICATION.md](SPECIFICATION.md). Architecture decisions:
[docs/ADR.md](docs/ADR.md). Source layout:
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Toolchain integration:
[docs/INTEGRATION.md](docs/INTEGRATION.md).

## Install

Prebuilt binaries for macOS, Linux and Windows are published in
[Releases](https://github.com/nunsez/vcss/releases).

From source:

```sh
git clone https://github.com/nunsez/vcss
cd vcss
v build -prod -o vcss ./cmd/cli

# with embedded LSP:
v -d langserver build -prod -o vcss ./cmd/cli

# standalone LSP:
v -prod -o vcss-lsp ./cmd/lsp
```

## Usage

```
vcss [options] <input>

  <input>              path to a .vcss file, or - for stdin
  -o, --out <path>     write to a file; - = stdout (default)
  -h, --help           help
  -V, --version        version
  --                   end of flags
```

```sh
vcss app.vcss                 # stdout
vcss app.vcss -o app.css      # atomic write to a file
vcss - -o app.css             # stdin -> file
```

For Vite/Rollup, use the `transform --json` contract or `@vcss/vite`; see
[docs/INTEGRATION.md](docs/INTEGRATION.md).

`-o` creates parent directories. On a compile error, the output file is left
untouched.

## Example

```vcss
$brand := #06c;
$names := [sm, md, lg];
$sizes := [4px, 8px, 16px];

@each $i, $name in $names {
	.m-#{$name} { margin: #{$sizes[$i]}; }
}

.card {
	color: $brand;
	padding: 0 16px;
	@media (min-width: 40em) {
		padding: 0 24px;
	}
}
```

```sh
vcss example.vcss
```

```css
.m-sm {
  margin: 4px;
}
.m-md {
  margin: 8px;
}
.m-lg {
  margin: 16px;
}
.card {
  color: #06c;
  padding: 0 16px;
  @media (min-width: 40em) {
    padding: 0 24px;
  }
}
```

The output preserves native CSS nesting. `&` is allowed inside a rule and
rejected at the root; it must be followed by a combinator, pseudo-class,
attribute selector or `.`/`#`. Concatenation such as `&__title` is not
supported. The compiler emits every rule, at-rule and declaration as a
multi-line block with two-space indentation.

BEM users should write the flat selector or use `@scope`:

```vcss
.card {
	&:hover { box-shadow: 0 2px 8px rgb(0 0 0 / 15%); }
}
.card__title { font-weight: bold; }
```

## `@use`, `@forward`, and `@import`

- `@use "x.vcss"` loads a module once. Its variables, mixins, and (builtin)
  functions are reachable only through a namespace: `x.$brand`,
  `@include x.button`, `list.length($items)`. Unqualified access is an error.
- `@use "x.vcss" as t` sets an explicit namespace.
- `@use "x.vcss" with ($brand: #06c)` configures top-level `:=` variables at
  compile time; values may be numbers, text, lists, or maps. Use `@property` +
  `var()` + `color-mix()`/`light-dark()` for runtime theming.
- `@use "reset.css"` is a raw CSS module, inserted once without parsing.
- `@use "x.vcss" layer(components)` wraps only that module's own CSS in
  `@layer components { ... }`. Dependencies keep their own layers; the same
  module must use one layer. `@layer name;` statements may precede `@use`.
- `@forward "x.vcss"` re-exports all public members of a module for barrel
  files. A module is one public API; `_name` is private. To export a subset,
  split the module or re-export it from a dedicated module.
- `@import` is plain CSS passthrough. vcss emits it verbatim and does not
  resolve, load, or reorder it. It is allowed only in the entry file, before
  `@use`/`@forward` and ordinary rules; `@charset` and `@namespace` follow the
  same prelude policy.

```vcss
/* tokens.vcss */
$brand := #06c;
@mixin button { color: $brand; }

/* app.vcss */
@use "tokens.vcss" with ($brand: #c00);
.btn { @include tokens.button; }
```

A module is loaded once per compilation: its CSS is not duplicated. To insert
CSS again, use `@mixin` + `@include`.

One entry file plus `@use`/`@forward` is the bundle:
`vcss src/index.vcss -o dist/bundle.css`. See
[Bundling](docs/CLI.md#bundling) and [examples/index.vcss](examples/index.vcss).

Built-in modules are `vcss:list`, `vcss:map` and `vcss:string`. See
[SPECIFICATION §7.8](SPECIFICATION.md#78-built-in-modules) for the complete
function list and signatures. Numeric CSS math belongs to CSS itself
(`calc()`, `min()`, `max()`, `clamp()`, `round()`, `mod()`, `rem()`).

## Target browsers

v1 output targets browsers with native CSS Nesting and declarations after
nested rules:

- Chrome 120+
- Safari 17.2+
- Firefox 117+

If `@scope` is used, Chrome 118+, Safari 17.4+, and Firefox 128+ are required.
Check caniuse for exact versions.

## Compatibility notes (0.1.0)

- Non-raw strings are logical text: CSS escapes are decoded once and string
  builtins operate on the decoded value. A direct `$var` substitution keeps a
  quoted string quoted; `#{...}` inserts unquoted text. Use backticks when
  verbatim CSS text with escapes is required.
- Empty blocks are preserved.
- `@charset`, `@import` and `@namespace` are accepted only in the entry file
  and before style rules.
- `@use ... with` accepts numbers, strings, lists and maps. Quoted and
  unquoted text are distinct configuration values.
- Map literals use parentheses: `(a: 1, b: 2)`, and `()` is the empty map. Map
  keys are canonical values: `1` and `1.0` are the same key, while `1px`,
  `1em`, `0` and `0px` are different keys.

## Known limitations

- Source maps are token-level for selectors, at-rule preludes, declaration
  properties and values. Comments and raw `.css` modules are intentionally
  mapped line by line.
- Long-lived caches (module, index, signature, workspace and selector map) are
  bounded and evict entries FIFO. Call `invalidate(path)` to drop state for a
  file you know changed, or `reset()` to drop everything. Both keep unsaved
  `Overlay` buffers.

## Tests

```sh
v test . ./tests
```

The tests include a golden suite (`tests/golden/`), idempotence checks,
negative cases by error category, loader tests, and CLI tests.

Tooling smoke benchmark:

```sh
v run scripts/bench_tooling.vsh
v run scripts/bench_tooling.vsh important,unused-variable
```

## Features

- Native CSS Nesting — nested rules and `&` are emitted as written.
- Arithmetic `+ - * / %` in expressions with unit checks.
- Built-in modules `vcss:list`, `vcss:map` and `vcss:string`; CSS math stays in CSS.
- `@mixin` / `@include` with positional arguments and default values.
- List slices and negative indexes: `$list[2..4]`, `$list[-1]`.
- `vcss fmt` — idempotent formatting; `-w` writes in place, `--verify` for CI.
  It checks syntax/formatting only; use `--check` or a compile for semantics.
- `vcss lint` — opt-in CSS lint (`unknown-property`, `duplicate-property`,
  `empty-rule`, `important`, `unused-variable`, `unknown-at-rule`,
  `undefined-custom-property`, `unused-custom-property`) with text/JSON output,
  rule selection, severities, inline suppressions, the `lint` section of
  `.vcss.json5`, glob overrides, baselines and recursive directory mode. It is
  separate from builds, `--check` and `--warnings-as-errors`. CSS metadata is
  generated from pinned `mdn-data`; `scripts/check_cssdata.vsh` verifies the
  committed table and runs in CI.
- `--deps`, `--deps=json`, `--check`.
- `vcss transform --json` — headless CSS + source map + deps + diagnostics for
  Vite/Rollup and other tools.
- `@vcss/vite` — Vite plugin with source maps, dependency watching and HMR
  invalidation; pair it with Lightning CSS for targets/minification.
- `--max-warnings=N`, `--warnings-as-errors`, `--diagnostics=json` for CI.
- `--source-map` (sidecar `<out>.map`) with token-level mappings for selectors,
  at-rule preludes, declaration properties and values, including interpolated
  values.
- `--root` for safe compilation; `SourceProvider`/`Overlay` for editor buffers.
- `vcss lsp` / `vcss-lsp` — diagnostics (all syntax errors, `@warn` as
  warnings, optional unknown-CSS-property hints), hover on doc comments, CSS
  properties, at-rules, functions, colors and nested selectors (with the
  resolved tree and specificity), go-to-definition (mixin parameters, `@each`
  variables, `@forward` chains, namespaces, module paths, CSS custom
  properties), completion (context-aware: directives
  and CSS at-rules after `@`, variables after `$`, workspace CSS custom
  properties inside `var()`, mixins after `@include`, `ns.` members, CSS
  properties and `@font-face`/`@property`/`@page`/`@counter-style`/
  `@font-palette-values`/`@view-transition` descriptors in declaration
  position, property-specific value keywords/functions/named colors,
  media/supports/container features, keyframe/page selectors, layer names,
  pseudo-classes/elements after `:`/`::`, units after numbers, `@use` paths and
  `with (...)` keys), signature help for vcss and CSS functions, color
  provider/presentation (hex, named, `rgb`, `hsl`, `lab`, `lch`, `oklab`,
  `oklch`, `color()`, `color-mix()`), hover/definition for CSS custom
  properties and colors, formatting, document symbols, document highlights,
  workspace references and symbols, folding, clickable module links,
  incremental sync, live refresh on watched files, quick-fix actions (add
  `@use`, add a namespace, remove duplicate declarations,
  remove `!important`, suppress lint, declare an undefined custom property) and
  workspace-wide rename that follows the compiler's scope and `@forward` rules.
  Set `vcss.css.unknownProperties` to `off`, `hint` or `warning` (default).
  `.css` modules are raw `@use` data, not a tooling target: they feed
  custom-property data and `@use` completion inside `.vcss` files, while
  `fmt`, `lint` and the language server operate on `.vcss` documents.
  Lint diagnostics are opt-in with `vcss.lint.enabled`, `vcss.lint.rules`,
  `vcss.lint.ignore`, `vcss.lint.severity` and `vcss.lint.config`; project
  defaults come from the `lint` section of `.vcss.json5`. Use `vcss lsp`
  when `vcss` is built with `-d langserver`, or `vcss-lsp`.
- Syntax highlighting for VS Code, Zed, and Helix in `editors/`.

```sh
vcss app.vcss -o app.css
vcss --deps=json app.vcss
vcss --check app.vcss
vcss fmt --verify app.vcss
```

## What vcss deliberately does not do

- No built-in lint in the build pipeline. `.vcss.json5` is a small project
  config (`root`, aliases, warning gates and lint defaults), not a build system.
  `vcss lint` remains an opt-in CSS check; use an external linter for naming and
  broader style policy.
- No multi-entry build, output naming, hashing or cleaning. Use Vite/Rollup for
  that and run Lightning CSS after vcss for targets, minification and prefixes.
- No CSS semantic validation; unknown CSS round-trips untouched. The LSP can
  optionally hint at unknown property names, but the compiler never rejects
  them.
- No `@function`, `@for`, `@while`, `@extend`, `@at-root` or `@debug`. These
  emit explicit unsupported errors with suggestions instead of silently
  miscompiling. `%placeholder` selectors and nested property blocks
  (`font: { ... }`) are rejected for the same reason.
- No dynamic plugin ABI. The LSP and the public V API are the integration
  surfaces; built-in modules are compile-time.

More: [docs/](docs/), [examples](examples/), [CONTRIBUTING.md](CONTRIBUTING.md).
