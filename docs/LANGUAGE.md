# Language guide

This is an **examples-first guide**. Normative rules, grammar, limits and the
complete builtin list live in [`SPECIFICATION.md`](../SPECIFICATION.md); if the
two disagree, the specification wins. This guide intentionally does not
duplicate normative lists.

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
association.

```vcss
// not emitted
/* emitted */
.a { color: red; } // also not emitted
```

## Interpolation

A bare `$name` is a value atom only: `color: $name;` is valid. Everywhere else
— selectors, property names, at-rule preludes and CSS text — use `#{}`:

```vcss
$name := primary;
$gap := 8px;
.text-#{$name} { color: $gap; }
:root { --bs-#{$name}: $gap; }
@media (min-width: #{$gap}) { .a { x: y; } }
.card { padding: 0 #{$gap}; width: calc(100% - #{$gap}); }
```

`#{expr}` also substitutes a computed or indexed value:

```vcss
.col-#{$i * 2} { width: #{$i * 8.333}%; }
.a { color: #{$colors[$name]}; }
.b { color: #{$list[1]}; }
:root { --bs-#{$name}-suffix: 1px; }
```

A module-qualified variable follows the same rule: `color: t.$brand;` is a
value atom, while selectors and CSS text need `#{t.$brand}`.

Both spellings substitute only a scalar; a list or map is an error in either
form. `$` takes the whole identifier, so `$name-suffix` is one variable — write
`#{$name}-suffix` for a boundary. A `$` not followed by an identifier is plain
text, so `[href$=".pdf"]` passes through. In a string `$` stays literal; use
`#{}` there. In `url()` a bare `$name` is an error: write `url(#{$name})` or
`url("$name")`. `\#{` is an escape and is emitted literally. Identifiers are
ASCII and `_` differs from `-` (SPEC §2).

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
arithmetic are computed values: unwrapped in a value position they are errors,
while in expression positions they stay bare. A bare parenthesized expression
in a value position is also an error (SPEC §5).

CSS text may contain `#{}` only; a bare `$name` is rejected:

```vcss
$theme-derived := (
	primary-bg-subtle: color-mix(in srgb, white 80%, var(--bs-primary)),
	primary-border-subtle: color-mix(in srgb, white 60%, var(--bs-primary))
);

:root {
	@each $name, $value in $theme-derived {
		--bs-#{$name}: #{$value};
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
A quoted string is logical text: escapes such as `\62` are decoded once, so
`string.length("a\62 c")` is `3`, and builtins, comparisons and map keys see the
decoded text. The raw source spelling is kept too: a direct `$name`
substitution keeps the quotes and the original escapes (`$s := "a\62 c";
a: $s` emits `a: "a\62 c"`), while `#{...}` inserts unquoted decoded text.
Hover and rename use source spans, not decoded text. A quoted string cannot
hold a raw newline; use `\a`. A raw literal is emitted verbatim, keeps its
escapes and allows raw newlines. Escaping is normative in SPEC §3.

## Conditions and loops

```vcss
@if $gap > 4px { .a { gap: $gap; } }
@else if $gap == 4px { .b { gap: 4px; } }
@else { .c { gap: 0; } }

@each $i in [1..12] {
	@if $i % 2 == 0 { .col-#{$i} { width: #{$i * 8.333}%; } }
}

@each $name, $value in $colors {
	.text-#{$name} { color: $value; }
}
```

A map needs two loop variables (`$key, $value`); iterating a map with one
variable is an error. A list accepts one variable (the value) or two (1-based
index and value). Two loop variables with the same name are an error.

`@for` is intentionally absent. Use `@each $i in [1..n]` for numeric loops;
the range is materialized and capped by the collection limits.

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
not see caller-local variables. `@content` does not take arguments. A content
block may forward `@content` through another `@include`; it resolves lexically
to the enclosing mixin's caller. Return values, dynamic names and nested mixin
definitions are rejected.

```vcss
@mixin respond {
	@each $bp in $breakpoints {
		@media (min-width: #{$bp}) {
			@content;
		}
	}
}

@include respond {
	.col { width: 100%; }
}
```

## Nesting

Output preserves native CSS Nesting. `&` is allowed inside a rule and rejected
at the root:

```vcss
.card {
	color: red;
	&:hover { color: blue; }
	& + & { margin: 0; }
	@media (min-width: 40rem) { color: green; }
}
```

`&` must be followed by a combinator, pseudo-class, attribute selector or
`.`/`#`. Concatenation such as `&__title` or `&--wide` is not supported: write
the flat selector instead, or use `@scope` for a scoped subtree. Group
at-rules stay inside their parent rule in the output.

Empty blocks are preserved. A rule that produces no CSS (for example only
variable declarations or a false `@if`) is kept as an empty block.

## Modules

```vcss
@use "tokens.vcss";          /* namespace: tokens */
@use "foo.bar.vcss";        /* namespace: foo-bar */
@use "reset.css";            /* raw CSS, emitted once */
@use "tokens.vcss" as t;     /* explicit namespace */
@use "tokens.vcss" with ($brand: #06c);
@use "components.vcss" layer(components);
@use "reset.css" layer(base);
```

Paths are exact: no extension guessing, partials or index files; extension
matching is case-insensitive (`.VCSS` is a module too). `@use` and
`@forward` must be at the top level before other rules, except the CSS prelude
(`@charset`/`@import`/`@namespace`) in the entry file. Private members start
with `_` and are not exported.

A module's variables, mixins, and (builtin) functions are reachable only
through its namespace — `t.$brand`, `@include t.button`, and
`list.length($items)` in an expression or `#{list.length($items)}` in a value
position.
Unqualified access is an error: `@use` imports no names into the caller's scope,
and there is no `as *`. Members re-exported with `@forward` are used through
the forwarding module's namespace.

`with (...)` accepts numbers, text, lists, and maps. Quoted and unquoted text
are different configuration values: direct substitution preserves the quote,
so `"x"` and `x` can emit different CSS. Each `as`/`with` clause may appear at
most once.

`@use ... with` is compile-time configuration: it is applied before evaluation
and can change branches, loops, generated selectors and emitted CSS. Runtime
theming belongs to CSS custom properties. Define tokens with `@property`, read
them with `var()`, and derive variants with `color-mix()` or `light-dark()`:

```css
@property --brand { syntax: "<color>"; inherits: true; initial-value: #06c; }
:root { --brand: light-dark(#06c, #9cf); }
.button { background: var(--brand); }
```

CSS custom properties cannot configure vcss control flow, and `@use ... with`
cannot change per page or per theme at runtime.

```vcss
/* index.vcss */
@forward "tokens.vcss";
```

`@use ... layer(name)` wraps only the used module's own CSS in
`@layer name { ... }`; dependencies keep the layers they request themselves.
A dotted name such as `vendor.tokens` is a literal layer name. A module must
always use the same layer, `@forward` never takes a layer, and builtin modules
cannot be layered. `@layer base, components;` statements may appear before
`@use`/`@forward` and are emitted in source order.

`@forward` re-exports all public members and supports transitive forwards and
load-once CSS. There are no `show`, `hide`, `as prefix-*` or `with` clauses:
one module is one public API, and `_name` is private. To export a subset, split
the module or create a dedicated re-export module.
`--root <dir>` restricts file modules. Builtin `vcss:*` modules do not read the
disk.

Builtin modules are `vcss:list`, `vcss:map` and `vcss:string`. See
[SPECIFICATION §7.8](../SPECIFICATION.md#78-built-in-modules) for the complete
function list and signatures. Numeric CSS math is plain CSS: use `calc()`,
`min()`, `max()`, `clamp()`, `round()`, `mod()`, `rem()`, `abs()`, `sign()`,
`pow()`, `sqrt()`, `hypot()` and trigonometry.

`@import` is CSS passthrough and never reads the disk. `@charset`, `@import` and
`@namespace` belong to the entry file, before `@use`/`@forward` and ordinary
rules; the exact ordering rules are in SPEC §7.1. `@use`/`@forward` are
top-level only.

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

The formatter walks the lossless CST. It canonicalizes block layout and
declarations: one statement per line, `property: value;`, and one space before
an opening `{`. Code whitespace is collapsed, while strings, raw literals, URLs
and comment contents are preserved verbatim. Line comments stay on their own
indented line. Blank lines between statements are kept and collapsed to at
most one; blank lines at the start or end of a file or block are removed.
Trailing line comments are preserved. The CLI formatter always uses tabs; LSP
formatting maps the client's `insertSpaces`/`tabSize` to the indent unit.


## Output formatting

The compiler emits canonical CSS, not the author's line layout. Every rule,
at-rule and declaration is written as a multi-line block with two-space
indentation:

```vcss
.a { color: red; }
```

becomes:

```css
.a {
  color: red;
}
```

Comments are emitted on their own lines. Empty blocks stay empty. Raw `.css`
modules are inserted verbatim, so their internal layout is not rewritten.

