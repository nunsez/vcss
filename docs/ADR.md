# Architecture decision records

Short, durable records of decisions that shape the compiler. Each record states
the context, the decision and its consequences.

## ADR-001 — CSS component values are a structural layer, not a validator

**Status:** accepted; the storage decision is superseded by ADR-006.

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
- round-trip serialization (valid and broken input).

It never interprets property grammar, never checks browser support and never
rewrites unknown constructs. Comments and whitespace are preserved tokens.

The tree is built **on demand**, not stored in the language AST. Substitution
happens first; the resulting CSS text is parsed for structure. This avoids
bridge nodes for `$var`/`#{...}` and keeps two honest layers: the language AST
and the CSS tree.

**Consequences.**

- Unknown CSS passes through untouched; the golden corpus pins byte identity.
- Structural errors are reported before emit; CSS semantics stay out of core.
- The same lexical rules serve the lexer, selector scanner and component-value
  parser, so quote/escape/interpolation behavior cannot drift.
- A full CSS-semantic validator is explicitly out of scope.

**Alternatives rejected.**

- Character scanners per feature: duplicated quote/escape rules and drift.
- A validating CSS parser: rejects valid future CSS and needs a property
  database.
- Storing the tree in the AST with bridge nodes: rejected at the time; later
  adopted for preludes and values in ADR-006 after the tooling layer made the
  bridge payloads worth owning.

## ADR-002 — Lint and `vcss.config` were removed

**Status:** applied; nothing replaced the subsystem.

**Context.** Lint collected facts for every declaration and rule, disabled the
module cache whenever it was enabled, and required a separate config-discovery
layer in the CLI and LSP, while `naming` was opinionated and easy to replace
with an external linter. The maintenance and performance cost outweighed the value for the
core product.

**Decision.** Remove the lint subsystem, `LintPass`, lint facts, the
`DiagnosticLayer`/`pass` fields and `vcss.config`. `@warn` warnings remain ordinary
non-fatal diagnostics.

**Consequences.**

- The module cache is always usable; a cache hit no longer skips diagnostics.
- The LSP reloads `.vcss.json5` and lint baselines on watched-file changes; it still does not poll them.
- External linters can enforce naming and broader style policy.
- ADR-008 later adds an opt-in `vcss lint` CLI. It does not restore lint facts
  or a lint pass in the compiler; builds remain lint-free.

## ADR-003 — tooling reads the same source index as the compiler

**Status:** accepted.

**Context.** Hover, definition, rename and code actions all
need the same facts: declarations, exact identifier spans, lexical scopes,
references, `@use`/`@forward` edges and the directive spans. Re-parsing or
re-resolving names in the LSP would drift from the compiler, and a second
resolver would eventually disagree about shadowing or `@forward` chains.

**Decision.** The language server is a thin protocol adapter over
`SourceIndex` and the public `vcss` API. `SourceIndex` records CSS declaration
facts (`css_decls`) in the same parse as the language declarations. Code
actions never invent a value or a namespace. The LSP only converts UTF-16
positions at the boundary.

**Consequences.**

- Code actions cannot resolve a name differently from a build.
- Code actions are conservative quick fixes: add `@use` or add an explicit
  namespace. They do not rewrite CSS semantics and do not perform standalone
  value refactors.
- The index is larger, but it is built once per document change and shared by
  every feature.

## ADR-004 — source maps are token-level, not declaration-level

**Status:** accepted.

**Context.** A declaration-level map can jump to a property but not to the
value that a debugger or coverage tool is actually inspecting. Interpolated
values are the important case: the generated text comes from `#{$x}`, and a map
that points at the declaration start is misleading.

**Decision.** The emitter builds an output CST. Every marked write becomes a
node with the authored source span, and source-map entries are derived from
those nodes. Resolved substitutions keep the source of the token that produced
them (`$x` or `#{...}`), so the generated value maps back to the interpolation.
Module entries are rebased onto the parent output and merged with the
CST-derived entries. Tokens without a source span are skipped. Comments are not mapped because they carry no executable position
and would only add map noise. Raw CSS modules are inserted verbatim; their lines are mapped 1:1, and comments
keep their authored spans. Tooling can parse `.css` for selectors, at-rules and
custom properties without changing compiler semantics.

**Consequences.**

- Debuggers and coverage tools get a precise property/value mapping.
- The map is larger, but the existing size limit still fails before a large
  allocation.
- Output bytes are unchanged: mappings are metadata only, and the golden corpus
  stays byte-identical.

## ADR-005 — workspace tooling is bounded, read-only and honest

**Status:** accepted.

**Context.** References and workspace symbols need a workspace view. A stale cache can return a wrong reference, and an unbounded
scan can hang an editor on a monorepo. A partial reference list is worse than
an error because it looks authoritative.

**Decision.** Workspace tooling reuses `SourceIndex` and the compiler's
resolver. Scans are bounded by `max_files`; exceeding the bound is an error,
not a partial result. Open buffers are supplied through an `Overlay`, closed
files are read from disk. `document_highlights` is intentionally local and
never scans.

**Consequences.**

- An editor can trust that a returned reference belongs to the requested
  symbol, or receive an explicit failure.
- A large workspace may require raising `max_files`; this is visible, not
  silent.
- `WorkspaceCache` keys parsed indexes by source signature. An editor worker
  owns one cache; a changed file invalidates its entry without a global
  invalidation sweep.

## ADR-006 — language AST stores component-value fragments

**Status:** accepted.

**Context.** Phase 0 built the component-value tree as an on-demand validator.
Tooling then needed exact token spans, bridge-aware references and a stable
serialization for preludes and values. Keeping a second `[]Token` representation
next to the tree made every consumer choose one and risked drift.

**Decision.** `Rule.prelude`, `Declaration.prelude`, `Declaration.value` and
`AtRule.prelude` are `CssFragment`. A fragment owns a `CssTree`; language
references and interpolations are `lang_ref`/`lang_interp` nodes whose payload
lives in `CssTree.bridges`. `pre_ws` is stored on every node, so a fragment
serializes byte-exactly and the emitter can re-indent continuations without
re-tokenizing. The parser builds fragments from its token slice; the evaluator
resolves bridges into component values; the emitter walks the resolved tree and
records source maps per node. Substituted text is parsed back into component
values, so a `;`, an unclosed comment or an unbalanced delimiter cannot hide
inside a single generated token. Expression values that are CSS text also store
a `CssFragment`; the parser keeps its indexing and string-concatenation checks
before building it.

**Consequences.**

- Prelude/value output is produced from the same tree that validation sees.
- Bridge nodes make `$var`/`#{...}` first-class for tooling without a second
  scanner; generated text is reparsed into the same tree, not stored as an
  opaque string.
- Whitespace and close-delimiter spacing are part of the tree, so golden byte
  identity is preserved.
- Pure CSS trees stay payload-free: `bridges` is empty and the language-token
  fields are zero for nodes created by `parse_css`.
- `CvNode` stores `lang_kind` and a payload index, `Token` a payload pointer;
  both point at a `TokenPayload` in the `TokenPayloadArena` owned by
  `CssTree`, so pure CSS nodes carry no payload and only literals allocate one.
  `as_token(tree)` reconstructs a `Token` at the few boundaries that need one.
- Selector scanning runs on the same fragment tree (`scan_selector_fragment`).
- `fragment_from_tokens` has a flat fast path for token sequences without
  nesting or language bridges. The recursive builder remains the fallback, so
  the resulting tree shape, whitespace and bytes are unchanged.
- The formatter now walks the lossless CST; canonical layout replaced the old
  line-based heuristics.

## ADR-007 — hybrid parsing: one pass for ordinary files, chunked fallback

**Status:** accepted.

**Context.** The original pipeline split the source into top-level chunks and
then created a lexer and parser per chunk. That bounded temporary token memory
and made error recovery easy, but it scanned the source twice and paid parser
setup per statement. On large literal files the per-chunk overhead and frequent
GC dominated runtime.

**Decision.** Files up to `single_pass_parse_limit` (8 MiB) are lexed and parsed
once. The resulting top-level nodes are grouped into `parse_chunk_group` (64)
AST chunks for emission and GC; the parser still sees the whole file, so
statement boundaries, `@else` chains and comments are handled by the normal
parser. Files above the limit keep the chunked path, but parse adjacent chunks
in batches with one lexer/parser (`parse_chunk_batch`) and group their AST the
same way. Doc-comment data is collected across all parse chunks, not per chunk
independently, because a comment and its declaration may be in different
chunks.

**Consequences.**

- Ordinary files avoid the second source scan and per-statement parser setup.
- Chunking remains an emission/GC policy, not a re-lexing policy.
- The chunked fallback stays bounded and no longer slices the remaining source
  once per `}` (that made `next_keeps_block` quadratic).
- Grouping AST nodes reduces full-GC frequency; a file large enough to exceed
  the single-pass limit still uses batched chunk parsing.
- The golden corpus remains byte-identical; this changes the parse strategy,
  not the language or emitted bytes.

## ADR-008 — CSS intelligence is LSP-only

**Status:** accepted.

**Context.** Editors expect CSS property documentation, completion, unknown
property diagnostics and nested-selector hover. Putting CSS metadata or
property validation in the compiler would contradict ADR-001 and ADR-002: vcss
must accept unknown, vendor-prefixed and future CSS without maintaining a
browser-support database. Selector hover also needs the evaluator's view of
mixins and loops, which is not available from the parser alone.

**Decision.** Add a generated `cssdata` module and LSP-only checks. The data is
pinned to `mdn-data` 2.38.1 (CC0-1.0) and refreshed offline by
`scripts/gen_cssdata.vsh`; it covers properties, functions, at-rules,
selectors/pseudos, units, types and syntaxes. Unknown-property diagnostics are
LSP diagnostics whose severity is controlled by
`vcss.css.unknownProperties`; they are never compiler warnings. CSS
property/function/at-rule/pseudo/unit completion and hover consume the same
tables. Selector hover uses `build_selector_map`, a public core tooling pass
that runs the evaluator in silent mode and records `span -> resolved selectors`;
`compile`, the CLI and golden tests do not run it. When evaluation fails or the
document is incomplete, hover falls back to the lexical
`resolve_selector_context` chain. `vcss lint` is a separate opt-in consumer of
`cssdata` and the parser; builds never run it. At-rule contexts, the color
provider and CSS function-argument completion are LSP-only; colors are parsed
from declaration values, never validated by the compiler.

**Consequences.**

- The compiler, `--warnings-as-errors` and the golden corpus are unchanged.
- CSS data is a tooling dependency, not a compiler dependency; core does not
  import `cssdata`.
- `vcss lint` remains a separate opt-in consumer. It reads the `lint` section
  of `.vcss.json5` for rule selection and never changes compiler diagnostics.
- The LSP can publish lint findings when `vcss.lint.enabled` is true; rule
  selection is `vcss.lint.rules`, with `ignore` and per-rule `severity` from
  settings or the discovered `.vcss.json5`. `unknown-property` is suppressed
  from the old `vcss.css.unknownProperties` path when the lint rule owns it.
- The selector map is bounded per file and by a file-count limit. It is cached
  per document version and invalidated whenever a module changes, because a
  map for the root document depends on every module it uses.
- Custom-property references and rename reuse the bounded workspace scan; the
  fallback argument of `var()` is not treated as a property name. Workspace
  declaration/reference sets also feed lint and `var()` completion.
- Lint baselines match rule, normalized path and message, not line numbers, so
  ordinary edits do not invalidate them. Glob overrides are evaluated relative
  to the config directory.
- The color provider stays tooling-only: named and modern color functions are
  parsed for editor previews, never validated by the compiler.
- Lint suppression comments are applied by the lint module, so the CLI and LSP
  agree. Lint quick fixes are editor-only; the CLI still has no `--fix`.
- `scripts/check_cssdata.vsh` verifies the committed `cssdata/data.v` against
  `cssdata/data.sha256`; changing the mdn-data pin requires regenerating both.
