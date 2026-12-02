# Language guide

## Variables

```vcss
$brand := #06c;
$gap := 8px;
$names := [sm, md, lg];
$colors := (primary: #06c, danger: #c00);
```

Variables are module-scoped. `$x := value` declares a new variable in the
current lexical scope; declaring the same name twice in one scope is an error.
`$x = value` assigns the nearest visible binding and is an error when the name
is not defined. Every block (`@if`, `@each`, a rule, an at-rule, a mixin) is a
scope. Private names start with `_` and are not exported from a module.

## Comments

`/* ... */` is a preserved CSS comment: it is emitted to the output and is
never documentation. `//` is a silent line comment: it runs to the end of the
line and never reaches the output. A `//` inside a string, a raw literal or
`url(...)` is literal text, not a comment. Header directives use `//` too, so
they never leak into the CSS.

A contiguous block of `//` lines directly above a variable or mixin declaration
is its documentation: tooling shows it on hover. A blank line, code or a
`/* ... */` comment between the block and the declaration breaks the
association. `// @vcss` pragmas are not documentation.

```vcss
// not emitted
/* emitted */
.a { color: red; } // also not emitted
```

## Interpolation

A plain variable is substituted with `$name` — no wrapper. It works in values,
selectors, property names and at-rule preludes:

```vcss
$name := primary;
$gap := 8px;
.text-$name { color: $gap; }
:root { --bs-$name: $gap; }
@media (min-width: $gap) { .a { x: y; } }
```

`#{expr}` substitutes an expression. It is required when the value is computed,
indexed, or when the name needs an explicit boundary:

```vcss
.col-#{$i * 2} { width: #{$i * 8.333}%; }
.a { color: #{$colors[$name]}; }
.b { color: #{$list[1]}; }
:root { --bs-#{$name}-suffix: 1px; }
```

A module-qualified variable works in CSS text without `#{}`:

```vcss
@use "tokens.vcss" as t;
.a { color: t.$brand; }
```

Both spellings share the same type rules: only a scalar (number or text) is
substituted, a list or map is an error in either form. `$` takes the whole
identifier, so `$name-suffix` is one variable — write `#{$name}-suffix` for a
boundary. Identifiers are ASCII; Unicode is preserved in selectors, strings,
comments and CSS text, but not in `$variable`, mixin or namespace names. `_`
and `-` are distinct characters and are not normalized. A `$` that is not followed by an identifier is plain text, so
`[href$=".pdf"]` passes through. In a string `$` stays literal; use `#{}`
there. In `url()` a bare `$name` is an error; write `url(#{$name})` or put the
literal `$` in a quoted string, `url("$name")`. `\#{` is an escape and is
emitted literally.

## CSS text as a value

A value position is either **one literal atom** or **CSS text**. The literal
atom can be a number (including `-1px`), a string, a raw literal, a reference
without an index, a list, a map, or `#{}`. Everything else is CSS text, emitted
verbatim:

```vcss
$shadow := 0 1px 2px rgb(0 0 0 / 20%);
$font := Inter, system-ui, sans-serif;
$size := 12px/1.5;
$important := red !important;
$gap := 8px;                 /* a literal atom: a number */
$name := Inter;              /* a literal atom: text */
$neg := -1px;                /* a literal atom: a negative number */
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
arithmetic are all computed values: unwrapped in a value position they are
errors. In expression positions (conditions, indexes, range bounds, map keys,
inside `#{}`) they stay bare. A bare parenthesized expression in a value
position is also an error; write `#{...}` instead. Parentheses still group
inside an expression.

CSS text may contain `$name`, `ns.$name` and `#{}`:

```vcss
$theme-derived := (
	primary-bg-subtle: color-mix(in srgb, white 80%, var(--bs-primary)),
	primary-border-subtle: color-mix(in srgb, white 60%, var(--bs-primary))
);

:root {
	@each $name, $value in $theme-derived {
		--bs-$name: $value;
	}
}

.a {
	color: #{$colors[$name]};
	margin: #{$space-values[$i]} 0;
}
```

Indexing is an expression form: in CSS text write `#{$list[$i]}`. A value
position `$name[attr]` / `$name [attr]` is parsed as an index and rejected with
a hint to use `#{}`; put literal brackets in a string or raw literal. A list or
map cannot be substituted as a scalar; select a member or use `#{...}`.

`!important` is part of the value. Language flags such as `!default` and
`!global` no longer exist. In a variable value, a top-level `!ident` other than
`!important` is an error; in an ordinary CSS declaration it is passthrough
text:

```vcss
$shadow := 0 1px 2px rgb(0 0 0 / 20%) !important;   /* CSS text */
$x := red !default;                                  /* error: flag removed */
.a { x: red !default; }                              /* CSS passthrough */
```

Strings are never concatenated. `'a' 'b'`, `` `a``b` `` and `'a' \`b\`` are
errors. Multi-line text is one raw literal with a newline inside:

```vcss
$font := `system-ui,
  "Segoe UI", sans-serif`;
```

Use `'...'` for text that contains `"` and `"..."` for text that contains `'`.
A quoted string is logical text: CSS escapes such as `\62` are decoded once, so
`string.length("a\62 c")` is `3`. String builtins, comparisons and map keys use
the decoded text; output is serialized and escaped for its context. A direct
`$name` substitution in a value position keeps the quotes (`font-family: $s`
emits `font-family: "..."`); `#{...}` always inserts unquoted logical text. A
quoted string cannot hold a raw newline (CSS forbids it in a string); use `\a`
for a newline in the value. A raw literal is emitted verbatim: no quotes are added,
CSS escapes are not decoded, and a raw newline is allowed. `#{}` interpolates;
`$` stays literal. `` \` `` writes a literal backtick and `\#{` escapes
interpolation.

## Conditions and loops

```vcss
@if $gap > 4px { .a { gap: $gap; } }
@else if $gap == 4px { .b { gap: 4px; } }
@else { .c { gap: 0; } }

@each $i in [1..12] {
	@if $i % 2 == 0 { .col-$i { width: #{$i * 8.333}%; } }
}

@each $name, $value in $colors {
	.text-$name { color: $value; }
}
```

A map needs two loop variables (`$key, $value`); iterating a map with one
variable is an error. A list accepts one variable (the value) or two (1-based
index and value). Two loop variables with the same name are an error.

## Arithmetic

Arithmetic is allowed only in expression positions: conditions, indexes,
range bounds, map keys, builtin function arguments and inside `#{}`. Computed
numbers are rounded to 10 decimal places before serialization; number literals
are emitted as written.

```vcss
$base := 4px;
$gap := #{1px + 2px};      /* 3px */
$ratio := #{16px / 8px};   /* 2 */
$mod := #{7 % 3};          /* 1 */
@if $base * 2 == 8px { .a { x: y; } }
```

Rules:

- `+`/`-` require matching units; unitless `0` is compatible with any unit.
- `*` requires at least one unitless operand.
- `/` by zero is an error; same units produce a unitless ratio.
- `%` requires unitless integers.

In a CSS declaration, `12px/1.5` is CSS text, not arithmetic. Use `#{}` or
`calc()` when you want a computed value.

## Mixins

```vcss
@mixin button($bg: #333, $fg: #fff) {
	background: $bg;
	color: $fg;
	&:hover { opacity: 0.8; }
}

.btn { @include button; }
.btn-primary { @include button(#06c); }
```

Positional and named arguments are supported. Positional arguments come first;
named arguments use `$name: value`, may appear in any order, and bind by
parameter name. Duplicate, unknown or missing required arguments are errors.
Builtin functions are positional-only. Mixin bodies get their own scope and do
not see caller-local variables. Named arguments of `@content(...)` are compiled
and evaluated normally, but the language server does not yet rename or find
references for those argument names: `using (...)` parameters belong to the
caller, not to the mixin definition.
`@content` and `@content(args)` with `using (...)` are supported. A content
block may forward `@content` through another `@include`; it resolves lexically
to the enclosing mixin's caller. Return values, dynamic names and nested mixin
definitions are rejected.

```vcss
@mixin respond {
	@each $name, $bp in $breakpoints {
		@media (min-width: $bp) {
			@content($name);
		}
	}
}

@include respond using ($name) {
	.col-$name { width: 100%; }
}
```

## Flattening

By default output keeps nesting. Use `--flatten` to emit flat CSS and resolve `&`:

```vcss
.card {
	color: red;
	&__title { font-weight: bold; }
	&--wide { width: 100%; }
	&:hover { color: blue; }
	& + & { margin: 0; }
	@media (min-width: 40rem) { color: green; }
}
```

`&` is rejected at the root in both default and `--flatten` modes. Group
at-rules (`@media`, `@supports`, `@container`, `@layer`, `@scope`,
`@starting-style`) are bubbled out of their parent rule.

Empty blocks are preserved in both modes. A rule that produces no CSS (for
example only variable declarations or a false `@if`) is kept as an empty block.

## Header directives

A file may start with directive comments that override the build defaults for
that file only:

```vcss
// @vcss flatten
.card {
	&__title { font-weight: bold; }
}
```

`--flatten` / `--no-flatten` set the default for files without a directive; a
directive overrides it for its own file, including files pulled in with `@use`,
and the first use fixes a module's mode for that compilation, so one build can
mix flat and nested files. A module without a directive
inherits the mode of the file that includes it, so a component keeps one output
mode together with its helpers. A mixin body follows the mode of the file that
includes it, not of the file that defines it. Directives are read only from the
file header
and never reach the output. Available directives: `flatten`, `no-flatten` (also
`flatten = true` / `flatten = false`). A block comment that looks like a
directive is emitted as CSS and warns to use `//`; a duplicate directive warns
and the last one wins; single-quoted string values are accepted.

## Modules

```vcss
@use "tokens.vcss";          /* namespace: tokens */
@use "foo.bar.vcss";        /* namespace: foo-bar */
@use "reset.css";            /* raw CSS, emitted once */
@use "tokens.vcss" as t;     /* explicit namespace */
@use "tokens.vcss" with ($brand: #06c);
```

Paths are exact: no extension guessing, partials or index files; extension
matching is case-insensitive (`.VCSS` is a module too). `@use` and
`@forward` must be at the top level before other rules, except the CSS prelude
(`@charset`/`@import`/`@namespace`) in the entry file. Private members start
with `_` or `-` and are not exported.

A module's variables, mixins, and (builtin) functions are reachable only
through its namespace — `t.$brand`, `@include t.button`, `list.length($items)`.
Unqualified access is an error: `@use` imports no names into the caller's scope,
and there is no `as *`. Members re-exported with `@forward` are used through
the forwarding module's namespace.

`with (...)` accepts numbers, text, lists, and maps. Quoted and unquoted text
are different configuration values: direct substitution preserves the quote,
so `"x"` and `x` can emit different CSS. Each `as`/`with`/`show`/`hide` clause
may appear at most once. A `show`/`hide` name that does not exist is an error.

```vcss
/* index.vcss */
@forward "tokens.vcss" show $brand, button;
@forward "tokens.vcss" as t-*;
```

`@forward` supports `show`, `hide`, `as prefix-*`, `with (...)`, transitive
forwards and load-once CSS. A value in `@forward ... with` is a default: an
explicit `@use ... with` from the importing module wins. `@use ... with` is an
explicit configuration and is not allowed to use a default marker.
`--root <dir>` restricts file modules. Builtin `vcss:*` modules do not read the
disk.

Builtin modules: `vcss:list`, `vcss:map`, `vcss:string`, `vcss:math`.

- `vcss:list`: `length`, `get`, `join`, `append`, `to-text`, `index`, `contains`.
  `index` returns a 1-based position or `0`; `contains` returns `1` or `0`.
- `vcss:map`: `get`, `set`, `merge`, `keys`, `values`. Map literals use
  parentheses: `(a: 1, b: 2)`, and `()` is the empty map. Map keys are canonical
  values: `1` and `1.0` are one key, while `1px` and `1em` are different keys.
  `0` and `0px` are different keys. An incompatible lookup key misses and
  `map.get` returns its default.
- `vcss:string`: `replace`, `slice`, `length`, `encode-url`, `to-upper`,
  `to-lower`, `split`, `starts-with`, `ends-with`. `starts-with` and `ends-with`
  return `1` or `0`, so use them in comparisons (`@if string.starts-with(...) == 1`).
- `vcss:math`: `round`, `floor`, `ceil`, `abs`, `min`, `max`, `clamp`, `pow`,
  `percentage`. `min`/`max`/`clamp` keep compatible units; `pow` and
  `percentage` take unitless numbers.

`@import` is CSS passthrough and never reads the disk. `@charset`, `@import`,
and `@namespace` are allowed only in the entry file, before `@use`/`@forward`
and ordinary rules. `@charset` must be first and appear once; `@import` must
precede style rules and `@namespace`; `@namespace` must precede style rules.
They are rejected inside rules, group at-rules and conditional branches such as
`@if`. `@use`/`@forward` are also top-level only.

A bundle is one entry file plus `@use` / `@forward`: every reachable module
contributes its CSS once, in dependency order. See
[Bundling](CLI.md#bundling).

## Warnings and errors

```vcss
@warn "deprecated #{$name}";
@error "missing token";
```

`@warn` does not stop compilation: the message is collected in
`CompileResult.warnings` (and `CheckResult.warnings`) and the CLI prints it
to stderr. `@error` stops compilation with a normal diagnostic. Both accept
interpolation.

## Formatting

```sh
vcss fmt styles.vcss        # print to stdout
vcss fmt -w styles.vcss     # rewrite in place
vcss fmt --verify styles.vcss
vcss fmt - < styles.vcss
```

The formatter re-indents structural blocks, collapses consecutive blank lines
to one and normalizes separators in vcss statements (`$name`, `@use`,
`@forward`, `@mixin`, `@include`, `@content`, `@if`, `@else`, `@each`, `@warn`,
`@error`). In those statements it removes whitespace before `;`, `,`, `)` and
`]`, after `(` and `[`, and before the colon of a parameter or config key. It
keeps the spaces around `:=` and `=`. Ordinary CSS keeps its internal spacing.
Multiline block comments, strings and
raw literals are preserved verbatim; single-line comments are re-indented like
ordinary lines. Braces, brackets and parentheses
open a continuation level, so multi-line maps, lists and wrapped arguments stay
aligned. A raw literal keeps its own newlines; the formatter never joins
literals. The formatter always uses tabs.


## Output formatting

The compiler keeps the author's choice for simple rules:

```vcss
.a { color: red; }
```

becomes one line, while a rule written across lines stays multi-line. Rules
generated by `@each`, `@if` or `@mixin` inherit the layout of their template
and are emitted one per line. Nested rules, comments and at-rules remain
multi-line.
