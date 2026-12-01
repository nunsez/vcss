# Architecture decision records

Short, durable records of decisions that shape the compiler. Each record states
the context, the decision and its consequences.

## ADR-001 — CSS component values are a structural layer, not a validator

**Status:** accepted.

**Context.** A preprocessor sees CSS it does not own: vendor prefixes, future
properties, custom syntax, values produced by other tools. Validating property
grammar or browser support would reject valid future CSS and would tie the
compiler to a CSS database it cannot keep current. At the same time, a
preprocessor must reason about *structure*: a substituted value must not inject
a `;` or an unbalanced `}`, a selector must not contain a stray `{`, and a
round-trip must preserve every byte.

**Decision.** vcss has a syntax-preserving component-value tree
(`css_ast.v`, `css_parse.v`, `css_serialize.v`) built on CSS Syntax Level 3
tokenization. It classifies tokens, nests blocks and functions, and records
byte positions. It is used for:

- structural validation of substituted values and selectors;
- round-trip serialization (valid and broken input);
- tooling views such as `--ast`.

It never interprets property grammar, never checks browser support and never
rewrites unknown constructs. Comments and whitespace are preserved tokens.

The tree is built **on demand**, not stored in the language AST. Substitution
happens first; the resulting CSS text is parsed for structure. This avoids
bridge nodes for `$var`/`#{...}` and keeps two honest layers: the language AST
and the CSS tree.

**Consequences.**

- Unknown CSS passes through untouched; the golden corpus pins byte identity.
- Structural errors are reported before emit; lint is a separate layer.
- The same lexical rules serve the lexer, selector scanner, pragma parser and
  component-value parser, so quote/escape/interpolation behavior cannot drift.
- A full CSS-semantic validator is explicitly out of scope.

**Alternatives rejected.**

- Character scanners per feature: duplicated quote/escape rules and drift.
- A validating CSS parser: rejects valid future CSS and needs a property
  database.
- Storing the tree in the AST with bridge nodes: duplicate representation and a
  large, risky rewrite for no tooling benefit.

## ADR-002 — Lint is an opt-in advisory layer with a strict config

**Status:** accepted.

**Context.** Naming conventions, `!important` policy and unused members are
opinionated. Making them errors would break builds for teams that disagree;
silently ignoring typos in their configuration would make the feature
untrustworthy.

**Decision.** Diagnostics have a layer. `core` diagnostics are always on and
errors block emit. `lint` diagnostics are warnings only, never block emit and
never change CSS. Lint is off by default (`--lint` enables it) and is selected
by a small, strict `vcss.config` file:

```ini
[lint]
passes = important, naming
disable = naming
```

Discovery walks upward from the input file to `--root` (or the filesystem
root). `--config` and `--no-config` override discovery. Unknown sections, keys,
duplicate keys and pass names are errors. Facts are collected during
evaluation, so a warning points at authored source, including mixin and module
definitions.

**Consequences.**

- Lint can be added to CI without changing the generated CSS.
- The module cache is bypassed when lint is on, because a cache hit would skip
  fact collection. Correctness wins over reuse.
- The LSP enables the default passes and publishes lint warnings with code
  `lint`, distinct from core warnings.
- Per-workspace LSP configuration discovery is a follow-up, not a contract yet.

## ADR-003 — the CSS tree is a flat arena, built per fragment

**Status:** accepted.

**Context.** The component-value tree is parsed for every substituted value
and selector, and for `--ast`. It is short-lived and often small. A pointer
graph would allocate one object per node and make traversal cache-hostile; a
process-wide arena would leak across compilations and complicate the API.

**Decision.** One `CssTree` owns two flat arrays: `nodes []CvNode` and
`children []i32`. `NodeId` is an `i32`, `-1` is the empty id, and a node stores
its first child plus a child count into the shared child array. Positions are
byte offsets (`CssPos{start, end}`); line and column are computed only when a
diagnostic needs them. Parsing a fragment allocates one tree and drops it when
validation finishes. Accessors are `@[direct_array_access; inline]`.

**Consequences.**

- Traversal is sequential memory access; no per-node allocations or cycles.
- The tree is not shared across threads and needs no lock or global table.
- Storing the tree in the language AST was rejected (ADR-001); the arena only
  backs on-demand parsing.
- `serialize()` walks the arena and reproduces the source exactly, including
  broken input, which is what makes the round-trip safety net possible.
