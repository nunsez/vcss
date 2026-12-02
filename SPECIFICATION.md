# vcss — specification

A CSS preprocessor written in V: variables, conditionals, loops, mixins,
modules, and interpolation. One binary, zero dependencies, no Node.

Status: **0.1.0, implemented**. This document describes current behavior, not
a plan.

This is the **normative reference**. The examples-first guide is
[`docs/LANGUAGE.md`](docs/LANGUAGE.md); if the two disagree, this file wins.

---

## 1. Goals and principles

1. **Predictability.** One input — one output. No "smart" optimization.
2. **20/80.** A feature exists only if most framework authors need it and it
   cannot be solved by an external tool.
3. **Strictness.** An error is better than a guess. No silent fallbacks.
4. **Transparency.** The output is readable CSS; golden tests pin its shape.
5. **Compactness.** One binary, instant startup.

Non-goals: minifier, autoprefixer, CSS validator, full Sass replacement,
user-defined functions, and a language-plugin API.
The compiler validates its own language and CSS **structure** — balanced
blocks, safe interpolation, selector shape. It never validates CSS property
grammar or browser support: unknown properties, vendor prefixes and future
syntax pass through untouched. That boundary is deliberate and is recorded in
`docs/ADR.md`.

---

## 2. Language model

- The language is `.vcss` and stdin. A file with any other extension is **not
  parsed**: on `@use`/`@forward` it is inserted into the output as raw CSS once.
- The default output preserves nesting (native CSS Nesting). `--flatten`
  flattens selectors and resolves `&`. A `// @vcss ...` header directive
  overrides the default for its own file.
- Encoding is UTF-8. BOM is stripped; `\r\n`/`\r` are normalized to `\n`
  everywhere, including raw literals and comments.
- Identifiers are ASCII: letters, digits, `_` and `-`, with a letter, `_` or
  `-` first. Unicode is preserved in selectors, strings, comments and CSS text,
  but not in `$variable`, mixin or namespace names. `_` and `-` are distinct
  characters; vcss does not normalize them.
- The scope is the module. The file root is the module root scope.

---

## 3. Lexical structure

- Comments `/* ... */` are opaque to the scanner and are preserved in the
  output. `//` line comments are opaque, silent and never emitted. Inside a
  string, a raw literal or `url(...)`, `//` is literal text.
- Strings: `"..."` and `'...'`; `\#{` is an escaped interpolation.
- Raw CSS text: `` `...` ``; emitted verbatim, keeps CSS escapes, allows raw
  newlines, and uses `#{}` for interpolation. `` \` `` writes a literal
  backtick.
- A non-raw string value is logical text: CSS escapes are decoded once when
  the literal is parsed, and string builtins, comparisons and map keys use the
  decoded text. `string.length("a\62 c")` is `3`, not `6`. When the value is
  emitted, it is serialized for its context: quoted strings escape `\`,
  quotes and newlines; unquoted values escape `\` and control characters and
  are checked for structural characters. A direct `$name`/`ns.$name`
  substitution in a value position keeps a quoted string quoted; `#{...}`
  always inserts unquoted logical text. Raw text keeps its escapes and is
  emitted verbatim. `\#{` is an escaped interpolation, not a CSS escape.
- A string cannot contain a raw newline: CSS rejects an unescaped newline
  inside a string. Use the `\a` escape for a newline in the value, or a raw
  literal for verbatim multi-line text.
- String literals are never concatenated. `'a' 'b'`, `` `a``b` `` and
  `'a' \`b\`` are errors. Multi-line text is one raw literal with a newline
  inside.
- Substitution in CSS text: a plain `$name` or a module-qualified `ns.$name`
  in selectors, properties, values, and at-rule preludes; `#{expr}` in those
  places plus strings and `url()`. A `$` not followed by an identifier is plain
  text (`[href$=".pdf"]`). Interpolation is forbidden in `@use`/`@forward`
  paths.
- Numbers: integers/fractions, units (`px`, `%`, `rem`, ...).
- Lists: `[a, b, c]`, strictly comma-separated. Empty list: `[]`.
- Maps: `(key: value, ...)`; `()` is the empty map. Keys are numbers or text.
  A key may be a variable or an interpolation when it evaluates to a number or
  text. `{ ... }` is always a block.
- Ranges: `[1..3]` (inclusive ranges `[1..=3]` are not supported).

---

## 4. Grammar (abridged)

```ebnf
stylesheet   = ( item ) EOF ;
item         = var-decl | directive | at-rule | rule | declaration | comment ;

var-decl     = "$" ident ( ":=" | "=" ) value ";" ;
declaration  = prelude ":" value ";" ;
value        = atom | css-text ;
rule         = prelude block ;

directive    = use | forward | if-chain | each | mixin | include | content
             | error-dir | warn-dir ;
use          = "@use" string [ "as" ident ] [ "with" "(" config ")" ] ";" ;
forward      = "@forward" string [ "as" ident "-*" ]
               [ "show" names | "hide" names ] [ "with" "(" config ")" ] ";" ;
mixin        = "@mixin" ident [ "(" params ")" ] block ;
include      = "@include" [ ident "." ] ident [ "(" [ args ] ")" ]
               [ "using" "(" params ")" ] [ block ] ";" ;
content      = "@content" [ "(" [ args ] ")" ] ";" ;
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
| text | `dark`, `"Helvetica Neue"` | direct substitution keeps quotes; `#{}` inserts text |
| list | `[sm, md, lg]` | comma only |
| map | `(primary: #06c)` | number/text keys; `()` is empty |
| hash | `#06c` | scalar |

`$name` and `#{expr}` substitute only a scalar. A list or map is an error in
either form; to serialize a list, use `list.to-text($list, $sep)`. Both
spellings share one code path, so their type and structure rules are identical.

In CSS text a plain `$name` and a module-qualified `ns.$name` substitute a
scalar. Indexing is an expression form: write `#{$list[1]}` or
`#{ns.$list[1]}`. A value-position `$name[attr]` / `$name [attr]` is parsed as
an index and rejected with a hint to use `#{}`; use a string or raw literal
when the brackets must be literal CSS. A name is taken as the whole identifier,
so `$name-suffix` is one variable; write `#{$name}-suffix` for a boundary.

Arithmetic (`+ - * / %`) is allowed in expression positions, not in CSS text;
write `#{...}` to compute a value.
`+`/`-` require matching units; `*` requires at least one unitless operand;
division by zero is an error; `%` works on unitless integers. Computed numbers
are rounded to 10 decimal places before serialization; number literals are
emitted as written.

### CSS text as a value

A value position is either one literal atom or CSS text. The literal atom is a
number (including `-1px`), a string, a raw literal, a reference without an
index, a list, a map, or `#{}`. Everything else is CSS text, emitted verbatim:

```vcss
$x := 8px;                                  /* number */
$x := -1px;                                 /* negative number */
$x := 0 1px 2px rgb(0 0 0 / 20%);           /* CSS text */
$x := Inter, system-ui, sans-serif;         /* CSS text */
$x := 12px/1.5;                             /* CSS text, not arithmetic */
$x := red !important;                       /* CSS text */
```

Computed values in a value position are written with `#{}`:

```vcss
$gap := #{1px + 2px};        /* 3px */
$ratio := #{16px / 8px};     /* 2 */
$x := #{($a + $b) * 2};
$item := #{$list[2]};
$slice := #{$list[2..4]};
$v := #{map.get($m, a, none)};
$neg := #{-$a};
```

An indexed reference, a slice, a function call, unary minus on a reference and
arithmetic are computed values: unwrapped in a value position they are errors.
In expression positions (conditions, indexes, range bounds, map keys, inside
`#{}`) they stay bare. A bare parenthesized expression in a value position is
also an error; write `#{...}` instead. Parentheses still group inside an
expression.

`!important` is part of the value. Language flags such as `!default` and
`!global` no longer exist; a top-level `!ident` other than `!important` is an
error in a value position. In ordinary CSS declarations, `!ident` is passthrough
text:

```vcss
$shadow := 0 1px 2px rgb(0 0 0 / 20%) !important;   /* CSS text */
$x := red !default;                                  /* error: flag removed */
.a { x: red !default; }                              /* CSS passthrough */
```

Module configuration is expressed by `@use ... with` and `@forward ... with`,
not by flags on the initializer.

Value positions are: variable declarations, map values, list items, mixin
arguments and `@use ... with` configuration values. Expression positions are:
conditions, indexes, range bounds, map keys, builtin function arguments and the
inside of `#{}`. CSS text in an expression position is an error that suggests a
quoted string.

A text value never takes part in arithmetic (`$theme-derived[primary-bg-subtle]
+ 1px` is an error) and `list.to-text` serializes it as is.

Raw CSS text is written with backticks:

```vcss
$shadow := `0 1px 2px rgb(0 0 0 / 20%)`;
$icon := `url("data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg'></svg>")`;
$content := `"\2014"`;
```

A raw literal is a text value emitted verbatim: no surrounding quotes are
added, CSS escapes are not decoded, and a raw newline is allowed. `#{}`
interpolates; `$` stays literal. `` \` `` writes a literal backtick and `\#{`
escapes interpolation. A raw value bypasses the structure check when it is
substituted, because the author opted out of vcss's quoting and escaping rules.
The language keeps one text value with two literal spellings: a quoted string
for data and escaped text, a raw literal for verbatim CSS text.

## 6. Variables

```vcss
$brand := #06c;   /* declaration */
$gap := 8px;
$gap = 16px;      /* assignment to the nearest visible binding */
```

- Variables are module-local. External modules are not visible without `@use`.
- `:=` declares a new binding in the current lexical scope. Declaring the same
  name twice in one scope is an error; a nested block may shadow an outer name.
- `=` assigns the nearest visible binding. If the name is not defined, it is an
  error; use `:=` to declare it.
- Every block is a lexical scope: `@if`/`@else`, `@each`, rules, at-rules and
  mixins. A variable declared inside a block is not visible outside it.
- Private names start with `_`. They are not exported and cannot be configured.
  `-` is an ordinary identifier character, not a privacy marker.
- `$name: value` is not a variable declaration; `:` is reserved for maps,
  named arguments, parameter defaults and module configuration.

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

- Top-level only (not inside `@if`, `@each`, a rule, a mixin or a group
  at-rule), and before other rules except the CSS prelude
  (`@charset`/`@import`/`@namespace`) in the entry file.
- The path is exact: no automatic extension, `_partial`, `index`, or globs.
- `.vcss` is parsed as a module; extension matching is case-insensitive
  (`.VCSS` is also a module). Any other extension or no extension is raw CSS,
  inserted once.
- The default namespace is the file name without the extension, with dots and
  other non-identifier characters replaced by `-` (`foo.bar.vcss` → `foo-bar`).
  `as` sets an explicit namespace. `as *` is not supported.
- Members of a used module — variables, mixins, and (builtin) functions — are
  reachable only through the namespace: `t.$brand`, `@include t.button`,
  `list.length($items)`. Unqualified access is an error; nothing is imported
  into the caller's scope.
- `with` configures only top-level non-private `:=` variables; an unknown name,
  a private name, a nested declaration or a `=` assignment is an error. The
  configured value replaces the matching top-level initializer before the
  module is evaluated. Configuration values may be numbers, text,
  lists, or maps. Quoted and unquoted text are different configuration values:
  direct substitution preserves the quote, so `"x"` and `x` can emit
  different CSS and are not merged into one module load.
- Each optional clause (`as`, `with`) may appear at most once.
- A module is loaded once per compilation. Its CSS is emitted once, before the
  current module's CSS. Members re-exported by `@forward` are used through the
  namespace of the module that forwards them, not the original one.
- Cycles are an error. Private members are not exported.
- `--root <dir>` restricts file modules. Builtin `vcss:*` modules do not read
  the disk.
- `@import` is CSS passthrough; it does not read the disk.
- `@charset`, `@import`, and `@namespace` are allowed only in the entry file,
  before `@use`/`@forward` and before ordinary rules. In a module they are an
  error; the CSS prelude belongs to the entry file. The same file may be an
  entry in one compilation and a module in another.
- `@charset` must be the first CSS rule and may appear once. `@import` must
  precede style rules and `@namespace`; `@namespace` must precede style rules.
  These at-rules are rejected inside a rule, a group at-rule, or a conditional
  branch such as `@if`.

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
  Values in `@forward ... with` are defaults: they apply only when the
  forwarded module is not configured by the importing module. An explicit
  `@use ... with` wins. `@use ... with` does not accept default markers.
- Transitive `@forward` is supported.
- CSS from forwarded modules is emitted once, dependencies first.
- `show` and `hide` together are an error. Export collisions are an error.
  A name listed in `show` or `hide` that does not exist in the forwarded
  module is an error. Each optional clause may appear at most once.

### 7.3 `@mixin` / `@include` / `@content`

```vcss
@mixin button($bg: #333, $fg: #fff) {
	background: $bg;
	color: $fg;
	@content;
}

.btn { @include button; }
.btn-primary { @include button(#06c); }
.btn-named { @include button($fg: #fff, $bg: #333); }
```

- Positional and named arguments are supported. Positional arguments must come
  first; named arguments use `$name: value`, may appear in any order, and bind
  by parameter name. Duplicate, unknown or missing required arguments are
  errors. Builtin functions are positional-only.
- Arguments are evaluated in the call scope; defaults in the definition scope.
- The mixin body runs in the definition module root; `@content` runs in the
  caller's scope and file.
- `@content(args)` + `@include ... using ($a, $b) { ... }`:
  - `@content` arguments are evaluated in the mixin scope;
  - positional and named `@content($name: value)` arguments are supported;
  - `using` parameters are bound by position or name;
  - the `@content` body runs in the caller's scope;
  - arity must match; `using` without a block is an error.
- A `@content` block passed to a mixin without `@content` is an error.
- A content block may forward `@content` to another `@include`; the forwarded
  `@content` resolves lexically to the enclosing mixin's caller.
- Mixin/content nesting is limited to 32.
- Qualified call: `@include ns.button`.

### 7.4 `@if` / `@else if` / `@else`

```vcss
@if $gap > 4px { .a { gap: $gap; } }
@else if $gap == 4px { .b { gap: 4px; } }
@else { .c { gap: 0; } }
```

Operators: `== != < > <= >= and or not`. Mixing `and`/`or` without parentheses
is not allowed. `@if` and `@else` create a normal lexical scope.

### 7.5 `@each`

```vcss
@each $i in [1..12] { .col-$i { width: #{$i * 8.333}%; } }
@each $name, $value in $colors { .text-$name { color: $value; } }
@each $i, $s in $sizes { .m-#{$i}-#{$s} { margin: $s; } }
```

- List: `$i` is the 1-based index, `$s` is the value. One variable receives the
  value.
- Map: `$k` is the key, `$v` is the value. A map requires both variables;
  iterating a map with one variable is an error.
- Loop variables are fresh on each iteration and are not visible after the loop.
  Two loop variables with the same name are an error.

### 7.6 `@warn` / `@error`

```vcss
@warn "deprecated #{$name}";
@error "missing token";
```

Both directives take one quoted string (with `#{}` interpolation); a bare
expression is not accepted. `@warn` does not stop compilation; the message is
added to `CompileResult.warnings` (and `CheckResult.warnings`) and printed by
the CLI to stderr. `@error` stops compilation with a source position.

### 7.7 Built-in modules

```vcss
@use "vcss:list";
@use "vcss:map";
@use "vcss:string";
@use "vcss:math";
```

- `vcss:list`: `length($list)`, `get($list, $index, $default)`,
  `join($a, $b)`, `append($list, $value)`, `to-text($list, $sep)`,
  `index($list, $value)`, `contains($list, $value)`.
- `vcss:map`: `get($map, $key, $default)`, `set($map, $key, $value)`,
  `merge($base, $overrides)`, `keys($map)`, `values($map)`.
- `vcss:string`: `replace($text, $from, $to)`, `slice($text, $start, $end)`,
  `length($text)`, `encode-url($text)`, `to-upper($text)`, `to-lower($text)`,
  `split($text, $sep)`, `starts-with($text, $prefix)`, `ends-with($text, $suffix)`.
- `vcss:math`: `round($n)`, `floor($n)`, `ceil($n)`, `abs($n)`, `min($a, $b)`,
  `max($a, $b)`, `clamp($value, $min, $max)`, `pow($base, $exponent)`,
  `percentage($n)`.
- `get` requires a default; `to-text` requires a separator; an empty list or
  nested lists in `to-text` are an error.
- `map.set` returns a new map; an existing key keeps its position, a new key is
  appended. `map.merge` lets `overrides` win and keeps insertion order.
  `map.get`, `map.set`, `map.merge`, and `$map[$key]` use canonical map keys:
  numbers compare by value and exact unit, so `1` and `1.0` are one key and
  `0` and `-0` are one key, while `1px` and `1em` are different keys. A lookup
  with an incompatible key is not
  an equality error: it simply misses and `map.get` returns its default.
  Unitless zero does not match a zero with a unit: `0` and `0px` are different
  keys.
- `string.replace` replaces every occurrence and rejects an empty pattern.
  `string.slice` is 1-based and inclusive; `$end` may be omitted; negative
  indexes count from the end. `string.length` counts Unicode code points.
  All `vcss:string` functions operate on logical text for non-raw strings
  (CSS escapes already decoded) and on the raw text for backtick literals.
  `string.encode-url` percent-encodes every UTF-8 byte except the RFC 3986
  unreserved characters `A-Z a-z 0-9 - . _ ~`. `string.split` rejects an empty
  separator and returns a list. `starts-with` and `ends-with` return `1` or `0`
  so they can be used in comparisons.
- `list.index` returns a 1-based position or `0`; `list.contains` returns `1` or
  `0`. Elements are compared with the same equality as `==`.
- `math.min`/`max`/`clamp` require compatible units and preserve them;
  `math.pow` and `math.percentage` require unitless numbers. `percentage(0.5)`
  is `50%`. All math results must be finite; `inf` and `nan` are errors, not CSS.
- Built-in modules do not read the disk and emit no CSS.
- `vcss:color` is not supported.

---

## 8. Selectors, `&`, and output

- By default, nesting is preserved; `&` is allowed in nested rules and is an
  error at the root.
- `--flatten`:
  - joins selectors and resolves `&` (`&__title`, `&:hover`, `& + &`);
  - group at-rules (`@media`, `@supports`, `@container`, `@layer`, `@scope`,
    `@starting-style`) are bubbled out of the parent rule.
- Empty blocks are preserved in both modes: `.a {}` emits `.a {
}` and
  `@media (...) {}` emits its empty block. This also applies to a rule whose
  body produced no CSS (for example only variable declarations or a false
  `@if`): the rule is kept. An empty declaration keeps the space after the
  colon (`--x: ;`): `--x:;` has no value token and is not a valid CSS
  declaration.
- Format: always two spaces in the output; `.vcss` sources are formatted with
  tabs (`vcss fmt`). Continuation lines are re-indented by the emitter; a raw
  literal keeps its own newlines.
- Simple rules preserve the author's layout (one-line/multi-line).
- `--flatten` changes only selector expansion. A file without nesting is
  byte-identical with and without `--flatten`. A parent rule that becomes empty
  only because its nested rules were hoisted is not emitted; an explicitly
  empty rule and a rule emptied by evaluation are kept.

### Header directives

- A file may declare directives in `//` line comments, before the first
  non-comment content: `// @vcss name` or `// @vcss name = value`. Block
  comments are ordinary CSS comments and are never directives.
- Directives apply to the file they are written in, including when it is
  pulled in with `@use`, so one output can mix flat and nested files. A module
  without a directive inherits the mode of the file that includes it. A mixin
  body follows the mode of the file that includes it, not of its definition.
- `--flatten` / `--no-flatten` set the default for files without a directive;
  a directive overrides that default for its own file.
- Directives are never emitted to CSS. Unknown, malformed or misplaced
  directives produce a warning and are ignored. A block comment that looks
  like a directive is emitted as CSS and warns to use `//`.
- A duplicate directive warns; the last one wins.
- `flatten` / `no-flatten` (also `flatten = true` / `flatten = false`) are the
  only directives. Directive values use `name = word|number|"string"`;
  single-quoted strings are also accepted.
- If a module without a directive is used from both flat and nested contexts in
  one compilation, the first use fixes its effective mode; the module is loaded
  and emitted once.

---

## 9. CLI

```
vcss [options] <input>
vcss fmt [--verify | -w] <path>
vcss lsp          # only when built with -d langserver
```

`fmt` uses LF, strips a UTF-8 BOM, guarantees a final newline, collapses
consecutive blank lines to one and leaves an empty file empty. It normalizes
separators only in vcss statements; ordinary CSS spacing is preserved.
Multiline block comments are preserved verbatim; single-line comments are
re-indented like ordinary lines. `fmt --verify` exits 1 when those rules would
change the file.

| option | meaning |
|---|---|
| `-o, --out <path>` | output; `-` = stdout |
| `--root <dir>` | restrict file modules |
| `--flatten` | flat CSS + `&` |
| `--no-flatten` | keep nesting (default); header directives still apply |
| `--check` | check only |
| `--max-warnings <n>` | fail after more than `<n>` warnings |
| `--warnings-as-errors` | treat warnings as errors |
| `--diagnostics=json` | errors and warnings as JSON; check-only |
| `--deps`, `--deps=json` | dependency graph; works on broken sources |
| `--watch` | rebuild when a dependency changes (native inotify/FSEvents; polling fallback with stat fast path + content hash) |
| `--source-map` | `<out>.map` (requires `-o` when writing CSS) |
| `--filename <path>` | name for stdin only |
| `-h`, `-V` | help/version |

Exit codes: `0` success, `1` compile/I/O error or a failed warning gate,
`2` usage error. A `.css` input is exit code 2; raw CSS is included via `@use`.
`--deps`/`--deps=json` build the graph without compiling, so they also succeed
when the source has syntax errors or missing modules.

`--diagnostics=json` writes one JSON document with `version`, `error_count`,
`warning_count` and a `diagnostics` array; it implies check-only and writes no
CSS. `--max-warnings=N` and `--warnings-as-errors` gate the exit code.

---

## 10. Errors and limits

An error contains a path, line, column, category, and snippet. Categories:
`lexical`, `parse`, `structure`, `name`, `type_`, `io`, `limit`, `user`,
`unsupported`. Tooling uses `ErrCategory.diagnostic_code()`, which spells
`type_` as `type`; the LSP `code` field carries this value. `@warn` and pragma
warnings are non-fatal diagnostics; all other categories are errors.

| limit | value |
|---|---|
| input size | 16 MiB |
| total module size | 64 MiB |
| output size | 64 MiB |
| block depth | 32 |
| condition depth | 32 |
| expression/collection depth | 32 |
| module depth | 128 |
| CSS component depth | 256 |
| collection elements | 100,000 |
| range elements | 10,000 |
| total collection items | 1,000,000 |
| dependency files | 20,000 |
| formatter depth | 256 |
| formatter lines | 1,000,000 |
| formatter indent | 64 bytes |
| text/string result | 64 MiB |
| source map size | 64 MiB |
| parser/lexer errors | 1,000 |
| evaluation steps | 1,000,000 |
| mixin/content nesting | 32 |
| parent references / selector expansions | 32 / 10,000 |
| snippet | 200 runes |

`list.append` and `map.set` are immutable: each call produces a new collection.
The total collection limit counts every produced value, so a loop that appends
thousands of items can hit the limit before the final collection itself is
large. Use literals for large collections and incremental append for small
updates; `=` only changes where the result is stored, not the cost of the copy.

---

## 11. Unsupported features

Explicit errors, not silent passthrough:

- `@extend`, `@at-root`, `@debug`;
- user-defined `@function`, `@while`, `@for`;
- `@use ... as *`;
- `boolean`/`null` as separate types;
- variadic arguments;
- `%placeholder` selectors and nested property blocks;
- assigning to a module variable (`ns.$var = value`);
- mixin definitions outside the top level and duplicate mixin parameters;
- `@warn`/`@error` with a non-string expression;
- merging nested `@media` (left to lightningcss/cssnano);
- `vcss:color`;
- `_partial`, `index`, extension autocompletion, globs;
- inclusive ranges `[1..=3]`.

---

## 12. Architecture

The compiler is a pipeline of small modules with one job each:

1. **Source normalization** strips the BOM, normalizes line endings and
   validates UTF-8.
2. **Hybrid parsing** keeps ordinary files fast and large files bounded. Files
   up to 8 MiB are lexed and parsed once; the resulting top-level AST nodes are
   grouped into 64-node chunks for evaluation, emission and GC. Files above
   that threshold are split into top-level statements and parsed in batches of
   64 statements with one lexer/parser per batch. In both paths tokens are
   dropped after parsing; the AST is retained in `ParsedSource` groups so a
   parsed document can be checked or compiled without reparsing. Doc-comment
   data is collected across all parse chunks, so a comment and its declaration
   may cross a group boundary.
3. **Lexing and parsing** turn source into tokens and an AST. The tooling
   parser also builds a source index (declarations, scopes, `@use`/`@forward`)
   in the same pass.
4. **Evaluation** owns scopes, expressions, values and the module registry.
   `@use`/`@forward` load modules, apply configuration and cache results.
5. **Emission** streams CSS through one emitter that handles indentation,
   nesting, `--flatten`, `@content` and source-map positions. Source-map
   entries are recorded per token, so a property or value points at its own
   authored span (interpolations point at the `#{...}` span), not only at the
   declaration start.
6. **Tooling** layers build on the same core: the public API, the long-lived
   `Compiler` (shared module and index caches), the CLI and the LSP. The core
   never depends on the CLI or the LSP. The source index records declarations
   and references with exact name spans and lexical scopes; the LSP uses it for
   hover, definition, document symbols, document highlights,
   workspace-wide references, workspace symbols, completion, quick-fix code
   actions and workspace-wide rename. Rename
   resolves names with the same scope and `@forward` rules as evaluation, so a
   namespaced `ns.$var`, a `with` config key and a `show`/`hide` list all move
   together.

Memory: hybrid parsing (single pass for ordinary files, batched chunking above
8 MiB) and a streaming emitter. Tokens are not retained; the AST is retained in
64-node groups for the document. For single-pass files the whole token stream is
live during parse, so peak memory is higher than the old per-chunk token
lifetime; the chunked fallback bounds it for larger files. Modules are cached in
`ModuleCache` and emitted once. Recursive module loading is limited to depth
128. `Compiler` reuses `ModuleCache` across compilations in the LSP and watch.
`ModuleCache` reuses modules across compilations (`--watch`, API), invalidating
by source signature, configuration, and emitter options. The CLI pre-sizes the
Boehm heap for inputs above 128 KiB (`vcsscli/gc_tune.v`); without it, growing
token and AST arrays trigger repeated full collections. Inputs above the 8 MiB
single-pass limit also switch to incremental collection, because the chunked
path keeps a large AST alive and full collections rescan it repeatedly. The LSP
keeps the default policy because it is long-lived.

All source scanning goes through one set of primitives (`scan.v`): strings,
raw literals, comments, escapes and `#{...}` interpolation. The lexer, chunker,
selector scanner, pragma parser and structure checker use those primitives, so
quote/escape/interpolation rules cannot drift between passes. Entry files and
modules share `parse_document`; a module parse error carries the same
`included from` frames as an evaluation error.

The CSS layer (`css_ast.v`, `css_parse.v`, `css_serialize.v`,
`css_fragment.v`) is a syntax-preserving component-value tree built on the same
lexical rules. It is the single structural validator: substituted values and
selectors are parsed into the tree and rejected if they could break out of
their context (a top-level `;`, an unmatched closing delimiter, a brace block,
an unclosed comment, or an odd trailing backslash). The tree never interprets
property grammar.

Rule preludes, declaration names/values and at-rule preludes are stored in the
language AST as `CssFragment`: a `CssTree` plus bridge nodes for `$var` and
`#{...}`. Substituted text is reparsed into component values before emit, so
generated CSS is subject to the same structural rules as authored CSS.
Whitespace lives on nodes as `pre_ws`, so serialization stays byte-exact and the
emitter keeps the author's continuation layout. Expression values that are CSS
text use the same fragment representation. Selector splitting and `&` detection
also run on the fragment tree. The formatter remains line-based because it
deliberately preserves line contents.
