# Language guide

## Variables

```vcss
$brand: #06c;
$gap: 8px;
$names: [sm, md, lg];
$colors: { primary: #06c, danger: #c00 };
```

Variables are file-scoped. `@with { ... }` creates an isolated scope.
`$x: value !default` assigns only when `$x` is not defined yet.

## Interpolation

```vcss
$name: primary;
.text-#{$name} { color: #{$colors[$name]}; }
```

`\#{` is an escape and is emitted literally.

## Conditions and loops

```vcss
@if $gap > 4px { .a { gap: #{$gap}; } }
@else if $gap == 4px { .b { gap: 4px; } }
@else { .c { gap: 0; } }

@each $i in [1..12] {
  @if $i % 2 == 0 { .col-#{$i} { width: #{$i * 8.333}%; } }
}

@each $name, $value in $colors {
  .text-#{$name} { color: #{$value}; }
}
```

## Arithmetic

Arithmetic is allowed only in expressions: variable declarations, `#{}`,
indexes, collections and conditions.

```vcss
$base: 4px;
$gap: $base * 2 + 1px;   // 9px
$ratio: 16px / 8px;      // 2
$mod: 7 % 3;             // 1
```

Rules:

- `+`/`-` require matching units; unitless `0` is compatible with any unit.
- `*` requires at least one unitless operand.
- `/` by zero is an error; same units produce a unitless ratio.
- `%` requires unitless integers.

CSS values do not accept arithmetic; use `calc()` there.

## Mixins

```vcss
@mixin button($bg: #333, $fg: #fff) {
  background: #{$bg};
  color: #{$fg};
  &:hover { opacity: 0.8; }
}

.btn { @include button; }
.btn-primary { @include button(#06c); }
```

Only positional arguments and defaults are supported. Arity is checked.
Mixin bodies get their own scope and do not see caller-local variables.
`@content`, return values, dynamic names and nested mixin definitions are rejected.
`@with` remains an isolation/configuration scope, not a second mixin mechanism.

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

`&` is rejected at the root. Group at-rules (`@media`, `@supports`,
`@container`, `@layer`, `@scope`) are bubbled out of their parent rule.

## Loading files

```vcss
@load "tokens.vcss"; // parsed as vcss
@load "reset.css";   // inserted verbatim
```

`--root <dir>` restricts loads to a directory. `--no-io` disables `@load`.
`@import` is CSS passthrough and never reads the disk.

## Formatting

```sh
vcss fmt styles.vcss
vcss fmt --verify styles.vcss
vcss fmt - < styles.vcss
```

The formatter only changes structural indentation; it preserves comments,
selectors and value spacing. `--indent 0|2|4|tab` is supported.
