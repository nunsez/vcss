# vcss — specification

A CSS preprocessor written in V: variables, conditionals, loops, mixins,
modules, and interpolation. One binary, zero dependencies, no Node.

Status: **0.1.0, implemented**. This document describes current behavior, not
a plan.

---

## 1. Goals and principles

1. **Predictability.** One input — one output. No "smart" optimization.
2. **20/80.** A feature exists only if most framework authors need it and it
   cannot be solved by an external tool.
3. **Strictness.** An error is better than a guess. No silent fallbacks.
4. **Transparency.** The output is readable CSS; golden tests pin its shape.
5. **Compactness.** One binary, instant startup.

Non-goals: minifier, autoprefixer, CSS validator, full Sass replacement.

---

## 2. Language model

- The language is `.vcss` and stdin. A file with any other extension is **not
  parsed**: on `@use`/`@forward` it is inserted into the output as raw CSS once.
- The default output preserves nesting (native CSS Nesting). `--flatten`
  flattens selectors and resolves `&`.
- Encoding is UTF-8. BOM is stripped; `\r\n`/`\r` are normalized to `\n`.
- The scope is the module. The file root is the module root scope.

---

## 3. Lexical structure

- Comments `/* ... */` are opaque to the scanner.
- Strings: `"..."` and `'...'`; `\#{` is an escaped interpolation.
- Interpolation: `#{expr}` in selectors, properties, values, strings, `url()`,
  and at-rule preludes. Interpolation is forbidden in `@use`/`@forward` paths.
- Numbers: integers/fractions, units (`px`, `%`, `rem`, ...).
- Lists: `[a, b, c]`, strictly comma-separated. Empty list: `[]`.
- Maps: `{ key: value, ... }`; keys are numbers or text.
- Ranges: `[1..3]`, `[1..=3]`.

---

## 4. Grammar (abridged)

```ebnf
stylesheet   = { item } EOF ;
item         = var-decl | directive | at-rule | rule | declaration | comment ;

var-decl     = "$" ident ":" expr [ "!" ( "default" | "global" ) ] ";" ;
declaration  = prelude ":" value ";" ;
rule         = prelude block ;

directive    = use | forward | if-chain | each | mixin | include | content
             | error-dir | warn-dir ;
use          = "@use" string [ "as" ident ] [ "with" "(" config ")" ] ";" ;
forward      = "@forward" string [ "as" ident "-*" ]
               [ "show" names | "hide" names ] [ "with" "(" config ")" ] ";" ;
mixin        = "@mixin" ident [ "(" params ")" ] block ;
include      = "@include" [ ident "." ] ident [ "(" args ")" ]
               [ "using" "(" params ")" ] [ block ] ";" ;
content      = "@content" [ "(" args ")" ] ";" ;
warn-dir     = "@warn" string ";" ;
error-dir    = "@error" string ";" ;

if-chain     = "@if" condition block { "@else" "if" condition block }
               [ "@else" block ] ;
each         = "@each" "$" ident [ "," "$" ident ] "in" expr block ;
block        = "{" { item } "}" ;
```

The final `;` before `}` may be omitted.

---

## 5. Types and values

| type | example | note |
|---|---|---|
| number | `8px`, `1.5`, `50%` | the unit is stored separately |
| text | `dark`, `"Helvetica Neue"` | quotes are part of the text |
| list | `[sm, md, lg]` | comma only |
| map | `{ primary: #06c }` | number/text keys |
| hash | `#06c` | scalar |

`#{$value}` substitutes only a scalar. A list/map inside `#{}` is an error.
To serialize a list, use `list.to-text($list, $sep)`.

Arithmetic (`+ - * / %`) is allowed in expressions, not in CSS values.
`+`/`-` require matching units; `*` requires at least one unitless operand;
division by zero is an error; `%` works on unitless integers.

---

## 6. Variables

```vcss
$brand: #06c;
$gap: 8px;
$brand: red !default;   /* only if not defined yet */
$acc: [] !global;       /* write to the current module root */
```

- Variables are module-local. External modules are not visible without `@use`.
- `!default` evaluates the RHS only if the name is not yet defined in visible
  scopes.
- `!global` writes to `scopes[0]` of the current module. In a mixin this is the
  definition module root; in `@content` it is the caller module root.
- `!default` and `!global` are mutually exclusive.
- `@if` does not create a scope. Rules, at-rules, `@mixin`, and `@each` do.
- Private names (starting with `_` or `-`) are not exported from a module.

---

## 7. Directives

### 7.1 `@use`

```vcss
@use "tokens.vcss";
@use "tokens.vcss" as t;
@use "tokens.vcss" with ($brand: #06c);
@use "reset.css";
@use "vcss:list";
```

- Top-level only, and before other rules.
- The path is exact: no automatic extension, `_partial`, `index`, or globs.
- `.vcss` is parsed as a module; any other extension or no extension is raw
  CSS, inserted once.
- The default namespace is the file name without the extension. `as` sets an
  explicit namespace. `as *` is not supported.
- `with` configures only top-level `!default` variables; an unknown name or a
  non-default variable is an error.
- A module is loaded once per compilation. Its CSS is emitted once, before the
  current module's CSS.
- Cycles are an error. Private members are not exported.
- `--root <dir>` restricts file modules; `--no-io` disables them, but `vcss:*`
  modules still work.
- `@import` is CSS passthrough; it does not read the disk.

### 7.2 `@forward`

```vcss
@forward "tokens.vcss";
@forward "tokens.vcss" show $brand, button;
@forward "tokens.vcss" hide $internal;
@forward "tokens.vcss" as t-*;
@forward "tokens.vcss" with ($brand: #06c);
```

- Re-exports for barrel files. `show`/`hide` filter variables, mixins, and
  functions; `as prefix-*` adds a prefix; `with` forwards configuration.
- Transitive `@forward` is supported.
- CSS from forwarded modules is emitted once, dependencies first.
- `show` and `hide` together are an error. Export collisions are an error.

### 7.3 `@mixin` / `@include` / `@content`

```vcss
@mixin button($bg: #333, $fg: #fff) {
  background: #{$bg};
  color: #{$fg};
  @content;
}

.btn { @include button; }
.btn-primary { @include button(#06c); }
```

- Positional arguments and defaults only. Arity is checked.
- Arguments are evaluated in the call scope; defaults in the definition scope.
- The mixin body runs in the definition module root; `@content` runs in the
  caller's scope and file.
- `@content(args)` + `@include ... using ($a, $b) { ... }`:
  - `@content` arguments are evaluated in the mixin scope;
  - `using` parameters are bound to them;
  - the `@content` body runs in the caller's scope;
  - arity must match; `using` without a block is an error.
- A `@content` block passed to a mixin without `@content` is an error.
- Mixin/content nesting is limited to 32.
- Qualified call: `@include ns.button`.

### 7.4 `@if` / `@else if` / `@else`

```vcss
@if $gap > 4px { .a { gap: #{$gap}; } }
@else if $gap == 4px { .b { gap: 4px; } }
@else { .c { gap: 0; } }
```

Operators: `== != < > <= >= and or not`. Mixing `and`/`or` without parentheses
is not allowed. `@if` does not create a scope.

### 7.5 `@each`

```vcss
@each $i in [1..12] { .col-#{$i} { width: #{$i * 8.333}%; } }
@each $name, $value in $colors { .text-#{$name} { color: #{$value}; } }
@each $i, $s in $sizes { .m-#{$i}-#{$s} { margin: #{$s}; } }
```

- List: `$i` is the 1-based index, `$s` is the value.
- Map: `$k` is the key, `$v` is the value.
- Loop variables are fresh on each iteration and are not visible after the loop.

### 7.6 `@warn` / `@error`

```vcss
@warn "deprecated #{$name}";
@error "missing token";
```

`@warn` does not stop compilation; the message is added to
`CompileResult.warnings` (and `CheckResult.warnings`) and printed by the
CLI to stderr. `@error` stops compilation with a source position.

### 7.7 Built-in modules

```vcss
@use "vcss:list";
@use "vcss:map";
@use "vcss:math";
```

- `vcss:list`: `length($list)`, `get($list, $index, $default)`,
  `join($a, $b)`, `append($list, $value)`, `to-text($list, $sep)`.
- `vcss:map`: `get($map, $key, $default)`.
- `vcss:math`: `round($n)`, `floor($n)`, `ceil($n)`, `abs($n)`.
- `get` requires a default; `to-text` requires a separator; an empty list or
  nested lists in `to-text` are an error.
- Built-in modules work with `--no-io`, do not read the disk, and emit no CSS.
- `vcss:color` and `vcss:string` are not supported.

---

## 8. Selectors, `&`, and output

- By default, nesting is preserved; `&` is allowed in nested rules.
- `--flatten`:
  - joins selectors and resolves `&` (`&__title`, `&:hover`, `& + &`);
  - `&` at the root is an error;
  - group at-rules (`@media`, `@supports`, `@container`, `@layer`, `@scope`)
    are bubbled out of the parent rule.
- Empty blocks are not emitted.
- Format: 2 spaces by default; API `CompileOptions.indent` changes it
  (`indent: ''` disables indentation).
- Simple rules preserve the author's layout (one-line/multi-line).

---

## 9. CLI

```
vcss [options] <input>
vcss fmt [--verify] <path>
vcss lsp          # only when built with -d langserver
```

| option | meaning |
|---|---|
| `-o, --out <path>` | output; `-` = stdout |
| `--root <dir>` | restrict file modules |
| `--no-io` | disable file modules; `vcss:*` still works |
| `--flatten` | flat CSS + `&` |
| `--check` | check only |
| `--deps`, `--deps=json` | dependency graph |
| `--debug` | module graph to stderr |
| `--watch` | rebuild on mtime+size changes |
| `--source-map` | `<out>.map` (requires `-o`) |
| `--filename <path>` | name for stdin |
| `-h`, `-V` | help/version |

Exit codes: `0` success, `1` compile/I/O error, `2` usage error.
A `.css` input is exit code 2; raw CSS is included via `@use`.

---

## 10. Errors and limits

An error contains a path, line, column, category, and snippet. Categories:
`lexical`, `parse`, `structure`, `name`, `type_`, `io`, `limit`, `user`,
`unsupported`.

| limit | value |
|---|---|
| input size | 16 MiB |
| total module size | 64 MiB |
| output size | 64 MiB |
| block depth | 32 |
| condition depth | 32 |
| expression/collection depth | 32 |
| collection elements | 100,000 |
| evaluation steps | 1,000,000 |
| mixin/content nesting | 32 |
| snippet | 200 runes |

---

## 11. Unsupported features

Explicit errors, not silent passthrough:

- `@extend`, `@at-root`, `@debug`;
- user-defined `@function`, `@while`, `@for`;
- `@use ... as *`;
- `boolean`/`null` as separate types;
- named/variadic arguments;
- merging nested `@media` (left to lightningcss/cssnano);
- `vcss:color`, `vcss:string`;
- `_partial`, `index`, extension autocompletion, globs.

---

## 12. Architecture

| file | role |
|---|---|
| `lexer.v` | tokens |
| `parser.v` | AST, chunked parsing |
| `ast.v` | nodes and values |
| `eval.v` | context, scopes, expressions |
| `stream.v` | streaming emitter, scopes, `@content` |
| `modules.v` | `@use`, `@forward`, registry, exports |
| `builtins.v` | `vcss:list/map/math` |
| `flatten.v` | `--flatten` |
| `source_map.v` | source map |
| `fmt.v` | formatter |
| `api.v` | public API |
| `workspace.v` | long-lived sessions, shared caches |
| `declarations.v` | tooling source index, `parse_source` |
| `source_cache.v` | cached tooling indexes |
| `errors.v` | diagnostics |
| `vcsscli/` | CLI: arguments, compilation, watch, formatter |
| `langserver/` | LSP server (enabled with `-d langserver`) |
| `cmd/cli/` | thin launcher |

Memory: chunked parsing and a streaming emitter; the AST is not kept in full.
Modules are cached in `ModuleRegistry` and emitted once. Recursive module
loading is limited to depth 128. `Workspace` reuses `ModuleCache` across
compilations in LSP and watch. `ModuleCache` reuses modules across compilations
(`--watch`, API), invalidating by mtime+size, configuration, and emitter
options.
