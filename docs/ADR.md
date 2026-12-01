# Architecture decision records

Short, durable records of decisions that shape the compiler. Each record states
the context, the decision and its consequences.

## ADR-001 — CSS component values are a structural layer, not a validator

**Status:** accepted; the storage decision is superseded by ADR-007.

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
- Storing the tree in the AST with bridge nodes: rejected at the time; later
  adopted for preludes and values in ADR-007 after the tooling layer made the
  bridge payloads worth owning.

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
- The LSP discovers `vcss.config` from the open document to the workspace root
  and uses the same resolved pass set as the CLI; malformed configs are
  diagnostics, never silent fallbacks. It registers a
  `workspace/didChangeWatchedFiles` watcher for `**/vcss.config` and republishes
  diagnostics for open documents when the config changes, so an editor does not
  need a source edit to pick up the new pass set.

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
- The arena backs both on-demand parsing and the `CssFragment` stored in the
  language AST (ADR-007).
- `serialize()` walks the arena and reproduces the source exactly, including
  broken input, which is what makes the round-trip safety net possible.

## ADR-004 — tooling reads the same source index as the compiler

**Status:** accepted.

**Context.** Hover, definition, rename, semantic tokens and code actions all
need the same facts: declarations, exact identifier spans, lexical scopes,
references, `@use`/`@forward` edges and the directive spans. Re-parsing or
re-resolving names in the LSP would drift from the compiler, and a second
resolver would eventually disagree about shadowing or `@forward` chains.

**Decision.** The language server is a thin protocol adapter over
`SourceIndex` and the public `vcss` API. `SourceIndex` records CSS declaration
facts (`css_decls`) and literal tokens in the same parse as the language
declarations. Code actions that need evaluated tokens call `compile_result`
with an `Overlay`; they never invent a value or a namespace. The LSP only
converts UTF-16 positions at the boundary.

**Consequences.**

- Semantic tokens and code actions cannot resolve a name differently from a
  build.
- Code actions are conservative: add an explicit namespace, extract a value
  into a fresh name, use an already-visible token, or delete a proven-unused
  single-line variable, or add an explicit `@vcss: flatten` header. They do
  not rewrite CSS semantics.
- The index is larger, but it is built once per document change and shared by
  every feature.

## ADR-005 — source maps are token-level, not declaration-level

**Status:** accepted.

**Context.** A declaration-level map can jump to a property but not to the
value that a debugger or coverage tool is actually inspecting. Interpolated
values are the important case: the generated text comes from `#{$x}`, and a map
that points at the declaration start is misleading.

**Decision.** The emitter records a mapping before every token that carries an
authored source span. Resolved substitutions keep the source of the token that
produced them (`$x` or `#{...}`), so the generated value maps back to the
interpolation. Flat entries and rendered at-rules carry their nested entries and
are rebased by the existing flat-emitter logic. Tokens without a source span
are skipped. Comments are not mapped because they carry no executable position
and would only add map noise. Raw CSS modules are inserted verbatim and never
parsed, so mapping them would require a second parser and would claim structure
vcss does not own; they stay intentionally unmapped.

**Consequences.**

- Debuggers and coverage tools get a precise property/value mapping.
- The map is larger, but the existing size limit still fails before a large
  allocation.
- Output bytes are unchanged: mappings are metadata only, and the golden corpus
  stays byte-identical.

## ADR-006 — workspace tooling is bounded, read-only and honest

**Status:** accepted.

**Context.** References, workspace symbols and token-aware code actions need a
workspace view. A stale cache can return a wrong reference, and an unbounded
scan can hang an editor on a monorepo. A partial reference list is worse than
an error because it looks authoritative.

**Decision.** Workspace tooling reuses `SourceIndex` and the compiler's
resolver. Scans are bounded by `max_files`; exceeding the bound is an error,
not a partial result. Open buffers are supplied through an `Overlay`, closed
files are read from disk. `document_highlights` is intentionally local and
never scans. `workspace_tokens` compiles files independently and skips files
that do not compile on their own, because offering a token from a broken module
would be a guess. Cross-file lint `tokens` only suggests `ns.$token` for a
module that is actually imported.

**Consequences.**

- An editor can trust that a returned reference belongs to the requested
  symbol, or receive an explicit failure.
- A large workspace may require raising `max_files`; this is visible, not
  silent.
- Token-aware code actions can scan the workspace on demand. The scan is
  bounded and only runs when the cursor is on a literal.
- `WorkspaceCache` keys parsed indexes by source signature. An editor worker
  owns one cache; a changed file invalidates its entry without a global
  invalidation sweep.

## ADR-007 — language AST stores component-value fragments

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
- `CvNode` stores only the token payload it needs (`lang_kind`, `inner`,
  `inner_span`, `cache_key`) instead of an embedded `Token`; `as_token()`
  reconstructs a `Token` at the few boundaries that still need one. This keeps
  the arena compact without a side table.
- Selector scanning runs on the same fragment tree (`scan_selector_fragment`).
- `fragment_from_tokens` has a flat fast path for token sequences without
  nesting or language bridges. The recursive builder remains the fallback, so
  the resulting tree shape, whitespace and bytes are unchanged.
- The formatter remains line-based; moving it to the tree is a separate change
  because it intentionally preserves line contents and already shares the
  lexer.

## ADR-008 — hybrid parsing: one pass for ordinary files, chunked fallback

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
same way. Doc-comment indexing walks the whole top-level node stream, not each
chunk independently, because a comment and its declaration may be in different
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
