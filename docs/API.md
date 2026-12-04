# API reference

Import `vcss` from V:

```v
import vcss
```

## Compile

```v
css := vcss.compile(src, 'app.vcss')!
```

`compile` returns CSS or an `IError` (usually `vcss.CompileErrors`).

`CompileOptions` is a `@[params]` struct, so the argument is optional and its
fields are passed as named arguments.

```v
css := vcss.compile(src, 'app.vcss',
	source_map: true
	source_map_file: 'app.css'
)!
```

A `CompileOptions` value is still a normal struct, so it can be built once and
reused:

```v
opts := vcss.CompileOptions{ source_map: true }
css := vcss.compile(src, 'app.vcss', opts)!
```

`CompileOptions`:

| field | meaning |
|---|---|
| `root` | restrict file modules to this directory |
| `source_map` | generate a minimal source map |
| `source_map_file` | value of the `file` field in the source map |
| `source_map_base` | optional directory used to relativize `sources` (the CLI passes the output directory) |
| `cache` | optional `ModuleCache` for incremental module reuse |
| `fs` | optional `SourceProvider`; defaults to a disk provider |
| `timeout_ms` | abort evaluation/emission after this many milliseconds; `0` disables it |
| `max_eval_steps` | evaluator step limit for this compilation |
| `max_output_bytes` | generated CSS/source-map size limit |
| `max_loaded_bytes` | total loaded-module size limit |
| `max_dependency_files` | dependency-scan file limit |
| `max_module_depth` | nested `@use`/`@forward` depth limit |

Limits are resolved with the built-in defaults when the field is zero, so
`CompileOptions{}` keeps the normal hard limits. `timeout_ms` starts after
parsing; parsing itself is bounded by the input-size limit.

## Long-lived compiler and source providers

`Compiler` owns a `SourceProvider` plus the module and source-index caches:

```v
provider := vcss.new_disk_provider()
mut compiler := vcss.new_compiler(vcss.CompileOptions{ root: 'styles', fs: vcss.SourceProvider(provider) })
result := compiler.compile_file('styles/app.vcss')!
```

`new_compiler` always wraps the selected provider in `CachedProvider`. A reused
`ModuleCache` validates dependency signatures on every hit, so the signature
cache turns that into cheap map lookups instead of repeated file hashing.

For an editor, wrap the disk provider in an overlay of unsaved buffers:

```v
mut overlay := vcss.new_overlay(vcss.new_disk_provider())
overlay.set('/abs/tokens.vcss', '$brand := blue;\n')
mut compiler := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(overlay) })
```

`new_compiler` takes the same `CompileOptions` as the one-shot API. When `fs` is
omitted it uses a disk provider; a provider that is not already a
`CachedProvider` is wrapped in a fresh signature cache.

`Compiler` creates its own `ModuleCache` unless `cache` is passed explicitly.
For multi-tenant servers, create one compiler (or one pool of compilers) per
tenant and do not share `ModuleCache` between tenants; this keeps module state,
indexes and selector maps isolated without any extra core API.

`Overlay` canonicalizes keys the same way the compiler does (real path for
disk-backed providers, a `/`-separated logical path for virtual providers), so
an unsaved buffer opened through a symlink still wins.

`SourceProvider` has non-mut methods: `load(path) ?Source`, `sig(path) SourceSig`,
`size(path) ?i64`, `invalidate(path)`, `clear()`, `is_virtual() bool` and
`revision() int`. `size` lets the compiler enforce the 16 MiB input limit before
reading a file. The compiler reads `@use`/`@forward` modules, source-map
`sourcesContent` and dependency scans through it, so an overlay is visible to
diagnostics, hover, definition, completion and rename.

`CachedProvider` and `Overlay` keep mutable state behind pointers and synchronize
it with a mutex; they are safe to share between readers. `Overlay` increments
`revision()` on every buffer change, and `CachedProvider` drops its signature
cache when the underlying revision changes. This is what makes a cache above an
overlay safe. `Compiler` itself is still single-writer: use one compiler per
worker. After an external disk change, call `compiler.invalidate(path)` or
`compiler.reset()`; the disk provider cannot detect a file edit by itself.
Both calls invalidate caches only: they keep unsaved `Overlay` buffers. Use
`Overlay.remove(path)` to close one document and `Overlay.remove_all()` to close
the workspace.

## Signatures and virtual trees

`SourceSig` is the change detector compared by the module cache and tooling. `hash` is the only field used for change detection; `mtime` and
`size` are carried for tools that want cheap metadata:

```v
pub struct SourceSig {
pub:
	origin SigOrigin // .missing, .disk or .overlay
	hash   string
	mtime  i64
	size   i64
}
```

`SourceSig.same_content(other)` returns `false` if either signature is
`.missing`; otherwise it compares `hash` only and ignores `origin`, `mtime` and
`size`. Caches reuse entries when it is true, so a `touch` or a checkout that
rewrites the same bytes does not force re-evaluation.

`SourceSig.str()` is a stable public format — `missing`, `disk:<hash>:<mtime>:<size>`
or `overlay:<hash>` — usable as a cache key or for cross-process comparison.
`origin` lets tooling and CI tell an unsaved buffer from a file on disk. A virtual
provider that serves in-memory content reports `.overlay`; there is no separate
`.virtual` origin. `file_signature(path)` returns a `.disk` signature with a
content hash and `mtime`/`size` from `os.stat`; the hash is authoritative, so
same-size edits stay predictable on filesystems with coarse timestamps. Callers
that only need existence should use `os.stat` directly. `missing_sig` is the
signature of a path a provider does not serve.

A provider whose `is_virtual()` returns true makes the compiler filesystem-free:

```v
css := vcss.compile(src, '/virtual/app.vcss', fs: my_provider, root: '/virtual')!
```

In that mode `root` is validated as a string prefix instead of `os.is_dir`, paths
are normalised without `realpath`/`stat`, and a relative `@use` from stdin is not
anchored to the process working directory. Virtual paths are logical names, not
OS paths: they are always normalised to `/` as the separator and passed to the
provider in that form, so one in-memory tree behaves the same on Windows and
POSIX. A root that does not exist on disk is
accepted; a module path outside the prefix is still rejected. `EmptyProvider` is
virtual; `DiskProvider`, `CachedProvider` and `Overlay` report the virtualness of
the layer they serve.

## Results and dependencies

```v
res := vcss.compile_result(src, 'app.vcss')!
println(res.css)
for dep in res.deps { println(dep) }
println(res.source_map)
for w in res.warnings { eprintln(w.msg()) }
```

`CompileResult` has `css`, `deps`, `source_map` and structured `warnings`.
`deps` starts with the root file (unless the root is stdin) followed by every
module read through `@use`/`@forward`. Paths are normalized to absolute real
paths; `collect_dependencies` and the CLI `--deps` preserve the input path form
instead.
Source maps cover rule starts and every selector, at-rule prelude, declaration
property and value token that has an authored span. Interpolated values point
at the `#{...}` span, and mixin/module output points at the definition. Maps
include `sourcesContent` and use UTF-16 columns as required by the source-map
spec.
The in-memory document is included even when it is not on disk; raw CSS modules
are mapped line by line. Generation enforces the 64 MiB source-map limit
while building the JSON, so an oversized map fails before a large allocation.
When `source_map_base` is set, `sources` are relative to that directory;
otherwise they are left as given.
`CompileWarning.msg()` renders `path:line:col: warning: message` followed by
any `included from` frames; the CLI prints every warning to stderr.
`CompileWarning.error_msg()` renders the same location with `error:` severity
for `--warnings-as-errors`. Warnings carry `includes` and
`includes_truncated` when they cross a module or mixin boundary.

For tooling that needs every syntax error instead of fail-fast compilation:

```v
check := vcss.check_source(src, 'app.vcss')
for e in check.errors { println(e.msg()) }
for w in check.warnings { println(w.msg()) }
```

`check_source` parses all top-level chunks and returns all lexical/parse errors.
If parsing succeeds, it compiles the file to collect `@warn` diagnostics and the
first evaluation error. Use `Compiler.compile_parsed_result` when a long-lived
session already has a parsed document.

For tools that parse once and then run several operations, keep a
`ParsedSource`:

```v
parsed := vcss.parse_source(src, 'app.vcss')
if parsed.errors.len > 0 { /* syntax diagnostics */ }
res := vcss.compile_parsed_result(parsed)!
css := res.css
check := vcss.check_parsed(parsed)
```

`ParsedSource` stores the `filename`, the tooling `index`, all syntax `errors`,
normalized `lines` and the parsed top-level chunks. `compile_parsed_result`
and `check_parsed` reuse them without reparsing and use `parsed.filename` for
diagnostics and relative `@use` paths.

File helpers:

```v
css := vcss.compile_file('app.vcss')!
res := vcss.compile_file_result('app.vcss')!
mapped := vcss.compile_file('app.vcss', source_map: true)!
```

## Dependency discovery

`compile_result` returns exact dependencies after a successful compilation.
Incremental rebuilders also need the graph when compilation fails, for example
while a `@use` target does not exist yet:

```v
deps := vcss.collect_dependencies(src, 'app.vcss')
```

`collect_dependency_graph` returns `DependencyGraph { paths, truncated }`.
`truncated` is true when `max_dependency_files` or `max_loaded_bytes` was hit;
the paths are then a partial graph, not a complete rebuild set.
`collect_dependencies` is the convenience form that returns only the paths.

`collect_dependency_graph` walks `@use` and `@forward` with the real parser, so
comments, `with (...)` and multi-line directives are handled correctly.
`@import` is CSS passthrough and is not a dependency edge, because it never
reads the disk. Built-in `vcss:*` modules are skipped, raw CSS modules
are listed but not parsed, missing files are kept so tooling can wait for
them, and parse errors do not abort the walk. `CompileOptions.root` is enforced; paths outside the root are skipped. The
result is deduplicated and starts with `filename` unless it is stdin. It never
evaluates the document, so it is cheap and safe to call on every change.

`resolve_module_path(base_file, path)` exposes the same relative-path resolution
used by `@use` and `@forward`. It does not check existence or `--root`. Pass
`virtual: true` to skip the process working directory when `base_file` is stdin;
in that mode the result uses `/` as the separator on every platform.

## Long-lived sessions

```v
overlay.set('tokens.vcss', '$brand := blue;\n')
first := compiler.compile_file('app.vcss')!
second := compiler.compile_file('app.vcss')!
println(compiler.cache_hits())
exports := compiler.inspect_module('tokens.vcss')!
```

With the overlay-backed compiler from above, `Compiler` owns a `ModuleCache`, an
internal index cache and the `SourceProvider`. It is **not thread-safe**: use
one compiler per worker. The module, index and signature caches are bounded and
evict entries FIFO. Long-lived servers still call `invalidate(path)` for files
they know changed and `reset()` when the compiler grows or changes shape.

- `compile`, `compile_file`, `compile_parsed_result` and
  `Compiler.inspect_module` share the same `ModuleCache` object; inspect-only
  entries use separate keys so they cannot poison CSS output.
- `check_parsed` checks an already parsed document.
- `invalidate(path)` drops cached state for one file; `reset()` drops every
  cached module and parsed index and clears the provider caches. Both keep
  unsaved `Overlay` buffers. Both need a mutable compiler; every other method
  accepts an immutable one.
- `cache_hits()` and `cache_misses()` expose cache state.

There is one long-lived configuration type: `CompileOptions`. `new_compiler`
takes it directly, so the one-shot and session APIs cannot drift.

## Incremental module cache

```v
cache := vcss.new_module_cache()
first := vcss.compile_file_result('app.vcss', cache: cache)!
second := vcss.compile_file_result('app.vcss', cache: cache)!
println(cache.hits())
println(cache.misses())
cache.invalidate('app.vcss')
cache.clear()
```

`ModuleCache` reuses evaluated modules across compilations. Entries are
invalidated by the `SourceSig` of the module and all of its dependencies, by
configuration (`with`), and by emitter options (`source_map`, `root`). Modules
that contain `=` assignments, and modules that produced warnings, are not
cached, because their state or diagnostic include site is caller-dependent.
`clear()` drops all entries and resets the counters; `invalidate(path)` drops
every entry for one file, including inspect-only variants. A cache hit also validates the
transitive dependency closure: if a dependency was cached with a different
`with (...)` configuration, or was invalidated, the dependent module is
reloaded instead of being mixed with the current registry. A hit returns the
cached `Module` by reference: there is no copy and no clone. `Module` is
immutable after it is cached, so the compiler enforces the invariant that a
caller cannot mutate cached state. `bench/cache.vsh` measures the difference
between a cold and a warm compile.

## Low-level CSS tree

The component-value layer is public for tools that need exact CSS structure
without evaluating the language:

```v
parsed := vcss.parse_css(src)
if parsed.errors.len > 0 {
	panic(parsed.errors[0].msg)
}
tree := parsed.tree
text := tree.serialize() // byte-identical round-trip
node := tree.node(tree.root_start)
for id in tree.children_of(node) {
	child := tree.node(id)
	println(child.is_unclosed())
}
```

`parse_css(src)` tokenizes and parses physical CSS component values without
interpreting property grammar. The logical mode is internal to the compiler.
`CssTree.serialize()` writes the tree back exactly, including comments and
whitespace. `CssTree.node(id)` and `CssTree.children_of(node)` expose the flat
arena; ids are `i32` and `css_empty_node` is `-1`. `CvNode.is_unclosed()`
reports a block or function whose closing delimiter is missing. `is_css_ident_start(r)` and
`is_css_ident_char(r)` are the shared CSS identifier predicates.

## Lossless CST

`parse_cst(src, filename)` returns the lossless concrete syntax tree. It is the
tooling-facing view: language nodes, CSS component values, comments and trivia
share one flat `CssTree` arena and one byte-span coordinate system.

```v
cst := vcss.parse_cst(src, 'app.vcss')
assert cst.serialize() == src // exact source round-trip
root := cst.node(cst.children[int(cst.root_start)])
for id in cst.children_of(root) {
	node := cst.node(id)
	println('${node.cst_kind} ${node.span.line}:${node.span.col}')
}
```

`Cst` is an alias of `CssTree`. Language nodes use `cst_kind` and keep the exact
source slice in `text`; CSS nodes keep their component-value kind. Children are
`i32` ids in the same arena, so a tool can walk both layers without a second
parse. `CstPayload` stores names, name spans and structured expressions for
language nodes. `parse_cst` is on demand: the compile hot path does not build it
until a tool asks for it. `Cst.top_level_span_at(offset)` and
`Cst.reparse_end(offset)` return the incremental reparse boundary for a cursor
or edit position.

## Provider constructors

`new_disk_provider()`, `new_cached_provider(inner)`, `cached_provider(inner)`,
`new_overlay(inner)` and `new_sig_cache()` create the provider/cache layers
described above; `SigCache.put(path, sig)` seeds a signature cache explicitly.
`SourceSig.is_missing()` distinguishes a path the provider does not serve from
an empty file.

`Compiler.inspect_module(path)` is the provider-aware form. `default_module_namespace(path)`
returns the namespace the compiler derives when `@use` has no `as` clause.

## Module exports (tooling)

```v
mut compiler := vcss.new_compiler(vcss.CompileOptions{})
exports := compiler.inspect_module('tokens.vcss')!
println(exports.variables) // ['brand', 'gap']
println(exports.mixins)    // ['button']
println(exports.functions) // builtin functions, if any
```

`Compiler.inspect_module` loads a `.vcss` module or a `vcss:*` builtin and
returns only public exports. It still evaluates top-level control flow and mixins, but does
not build CSS or source maps; inspect results are cached separately from real
compilation entries. `ModuleExports.deps` lists the module files read while
loading it. It is intended for LSP/completion and build tooling.

## Source declarations (tooling)

```v
index := vcss.source_index(src, 'app.vcss')
for d in index.declarations {
	println('${d.kind} ${d.name} at ${d.span.line}:${d.span.col}')
	println('${d.scope.depth} ${d.scope.start.line}..${d.scope.end.line}')
	println(d.doc)
	println(d.signature)
}
for f in index.forwards {
	println(f.path)
}
for u in index.uses {
	println('${u.namespace} -> ${u.path}')
}
```

`source_index` parses the source once and returns declarations, `@forward` and
`@use` directives. The index is built from the lossless CST: scope and child
traversal use CST nodes, while language payloads provide names and expressions.
`source_declarations` is a thin wrapper for callers that only need
declarations. `SourceForward` contains only the directive span and path.

Declarations cover variables, mixins, mixin parameters and `@each` variables,
with their immediate `//` doc
comments, declaration spans, name spans and lexical `SourceScope`. `/* ... */`
is a plain CSS comment: it is emitted to the output and is never documentation.
`SourceScope` contains `start`, `end` and `depth`; depth 0 means top level.

Scope-aware lookup helpers:

```v
at := vcss.Span{line: 12, col: 5}
decl := vcss.find_variable_at(decls, 'bg', at) or { panic(err.msg()) }
export := vcss.find_export_declaration(decls, .variable, 'brand') or {
	panic(err.msg())
}
```

`find_variable_at` expects 1-based line and column and returns the innermost
declaration visible at that point, honoring shadowing.

## Symbol references and rename (tooling)

The index also records every reference with its exact identifier span and
lexical scope:

```v
for r in index.references {
	println('${r.kind} ${r.namespace}.${r.name} at ${r.name_span.line}')
}
```

`ReferenceKind` is `variable`, `mixin`, `parameter` or `config_key`.
Variable, mixin and parameter references carry an optional namespace and the
namespace token span; parameter references also carry the mixin owner. Config
keys (`@use ... with`) carry the directive's module path, so they resolve
through `@forward` chains.

```v
res := vcss.resolve_module_member('lib.vcss', 'p-brand', .variable, mut comp) or {
	panic(err.msg())
}
println('${res.path}: ${res.decl.name}')
```

`resolve_module_member` follows `@forward` chains and returns the original
declaration.

Rename is a pure workspace operation:

```v
res := vcss.rename_symbol('src/app.vcss', src, line, col, 'primary',
	roots: ['src'],
	overlay: {'src/app.vcss': src})!
for edit in res.edits {
	println('${edit.path}:${edit.span.line}:${edit.span.col} -> ${edit.text}')
}
```

`prepare_rename` returns only `placeholder` and `span` (or `none` when the
cursor is not on a symbol). `span` is the identifier occurrence under the
cursor in the requested file, which is what an LSP `prepareRename` range must
cover; `placeholder` is the resolved symbol name, so a namespaced `t.$brand`
returns `brand`. `rename_symbol` returns every edit needed to keep
the program meaning the same: the declaration, local references, namespaced
references, config keys and namespace aliases. It
rejects invalid identifiers, same-scope duplicates, any rename that would
change how a local reference resolves (simulated against the declaration
list), and workspaces larger than `max_files` (default 20000) instead of
returning a partial result. A shadowing declaration in a scope that is never
referenced does not block a safe rename.

All spans are 1-based rune positions; the LSP converts UTF-16 positions at the
boundary.

## References, highlights and workspace symbols

The same resolver powers read-only tooling:

```v
refs := vcss.find_references('src/app.vcss', src, line, col,
	roots: ['src'], include_declaration: true)!
for ref in refs {
	println('${ref.path}:${ref.span.line}:${ref.span.col}')
}

spans := vcss.document_highlights('src/app.vcss', src, line, col)!
symbols := vcss.workspace_symbols('brand', roots: ['src'])!

mut cache := vcss.new_workspace_cache()
refs = vcss.find_references('src/app.vcss', src, line, col,
	roots: ['src'], cache: cache)!
```

`find_references` follows the compiler's own scope and `@forward` rules, so a
namespaced reference and a config key resolve to the same declaration as a
build. A workspace larger than `max_files` is an error,
not a partial list. `document_highlights` never scans the workspace; if you
already have a `ParsedSource`, `document_highlights_from_index` reuses its
index.
`workspace_symbols` returns top-level variables and mixins only.
`WorkspaceCache` reuses parsed indexes between requests and invalidates
an entry when the source signature changes; it is not thread-safe, so use one
cache per editor worker.

Workspace tooling walks directories through `vcss.collect_files`:

```v
found := vcss.collect_files(
	roots: ['.']
	extensions: ['.vcss']
	max_files: 20000
)
if found.truncated {
	// report the limit instead of treating found.paths as complete
}
```

The walker skips hidden entries and symlinks by default, deduplicates
directories by real path, and bounds depth and file count. Workspace tooling
targets `.vcss` files; raw `.css` modules are read as `@use` data for custom
property and completion facts, never as standalone documents.

## CSS declaration facts (tooling)

The same index also records every CSS declaration with its value span, value
text, indentation and scope:

```v
for d in index.css_decls {
	println('${d.path}:${d.span.line} ${d.value_text}')
}
```

`SourceCssDeclaration` records the authored property text and value span for
tooling. `SourceUse` carries the `@use` directive span in addition to the path,
namespace and layer spans, so a tool can add an explicit `as <ns>` or
`layer(<name>)`.

Named mixin arguments (`@include m($x: 1)`) participate in rename and
find-references.

## Statement ranges (tooling)

`ParsedSource.index.statements` exposes the parser's own statement ranges, so
tooling can classify a cursor without re-scanning the source:

```v
if st := parsed.index.statement_at(offset) {
	println('${st.kind} at ${st.start}..${st.end}')
	println('header ${st.header_start}..${st.header_end}')
	println('body   ${st.body_start}..${st.body_end}')
}
```

`SourceStatement` records `rule`, `at_rule`, `declaration`, `variable`,
`mixin`, `include`, `each`, `if_branch`, `content`, `warn` and `error` nodes.
Each range has a header (a rule prelude, a declaration property, an `@include`
name), a body (a block or a declaration value), the name span and the argument
ranges. Offsets are byte offsets and `end` is exclusive. The parser records
ranges while parsing, so incomplete statements such as `@include ` or
`.a { color: ` are represented exactly; `closed` tells whether the terminator
was seen. `parent` points at the enclosing statement, and `statement_at` picks
the innermost range that contains an offset.

`source_region_at(src, offset)` returns `code`, `comment`, `string`, `raw` or
`interpolation`. Interpolation inside a quoted or raw literal is reported as
`interpolation`, matching `build_code_mask`, so tooling can offer expressions
inside `#{}` without treating the rest of the literal as code.

## Selector tooling (tooling)

`build_selector_map` evaluates a parsed document in silent mode and records the
resolved selectors of every rule. It is the accurate source for nested-selector
hover: mixins, `@include`, `@content`, `@each`, `@if` and interpolation are
expanded by the normal evaluator, but no CSS is emitted.

```v
entries := vcss.build_selector_map(parsed, vcss.CompileOptions{})!
for entry in entries {
	println('${entry.span.line}:${entry.span.col} ${entry.selectors}')
}
```

`SelectorMapEntry` carries the rule `span`, the `source` file,
`fragment_index` (which comma-separated fragment of the prelude it belongs to)
and the resolved `selectors`. A mixin or loop that expands more than once
produces multiple entries for the same span; merge them for hover. The pass is
tooling-only: `compile`, `vcss build`, the CLI and golden tests never call it.

For incomplete code, or when evaluation fails, use the lexical resolver:

```v
if st := parsed.index.statement_at(offset) {
	if resolved := vcss.resolve_selector_context(src, &parsed.index, st) {
		println(resolved.fragments)
		println(resolved.selectors)
	}
}
```

`resolve_selector_context` walks `SourceStatement.parent` links and combines
authored fragments with `combine_selector_text`. `selector_specificity` returns
a `Specificity{ids, classes, elements}` triple and implements `:where`,
`:is`, `:not`, `:has` and the `of S` form of `:nth-child`/`:nth-last-child`.

## CSS custom property tooling

`SourceIndex.css_decls` contains every CSS declaration, including `--name`
custom properties. `SourceIndex.css_custom_refs` contains the first argument of
each `var(--name, ...)` call; fallbacks, strings and comments are not indexed.
`SourceIndex.css_custom_registrations` contains `@property --name` entries.

```v
index := vcss.source_index(src, 'app.vcss')
for ref in index.css_custom_refs {
	println('${ref.name} at ${ref.name_span.line}:${ref.name_span.col}')
}

name := vcss.css_custom_property_name_at('app.vcss', src, line, col)?
refs := vcss.find_css_custom_property_references('app.vcss', src, line, col,
	roots: ['.'])
renamed := vcss.rename_css_custom_property('app.vcss', src, line, col, '--accent',
	roots: ['.'])
spans := vcss.document_css_custom_property_highlights(index, line, col)
```

`prepare_css_custom_property_rename` validates a target without scanning the
workspace. Rename edits cover declarations, `@property` registrations and
`var()` references; the LSP uses the same functions for workspace references,
rename and document highlights.

`collect_css_custom_property_workspace` scans bounded workspace roots and
returns sorted, deduplicated `declarations` (including `@property`) and
`references`:

```v
workspace := vcss.collect_css_custom_property_workspace(
	roots: ['.']
	max_files: 20000
)
```

The CLI directory mode and the LSP use it for workspace-aware
`undefined-custom-property`/`unused-custom-property` and `var()` completion.

## CSS data (tooling)

The `cssdata` module carries the CSS metadata used by the language server and
`vcss lint`: properties, functions, at-rules, selectors (including
pseudo-classes and pseudo-elements), units, value types and grammar syntaxes.

```v
import cssdata

if p := cssdata.property('color') {
	println('${p.syntax}; inherited: ${p.inherited}')
}
if f := cssdata.css_function('calc') {
	println(f.syntax)
}
if r := cssdata.at_rule('media') {
	println(r.syntax)
}
if s := cssdata.selector(':hover') {
	println(s.syntax)
}
if u := cssdata.unit('px') {
	println(u.groups)
}
if t := cssdata.css_type('length') {
	println(t.mdn_url)
}
```

`pseudo_classes()` and `pseudo_elements()` return the selector subsets the LSP
offers after `:` and `::`. `units()`, `css_types()` and `css_syntaxes()` return
the full tables in name order.

The tables are generated from pinned `mdn-data` (CC0-1.0) by
`scripts/gen_cssdata.vsh`; run it against an `mdn-data/css` checkout to refresh
them. It also writes `cssdata/data.sha256`; `scripts/check_cssdata.vsh` verifies
that checksum in CI. The data is tooling-only: the compiler never validates CSS properties,
functions, at-rules, selectors or units, so unknown and future CSS still passes
through untouched.

## Lint (tooling)

The `lint` module is an opt-in consumer of the same data. It is not part of
`compile` or `--check`; the LSP exposes it only when `vcss.lint.enabled` is
true:

```v
import lint

diagnostics := lint.lint_source(src, 'app.vcss',
	rules: ['unknown-property', 'duplicate-property', 'empty-rule', 'important',
		'unused-variable', 'unknown-at-rule', 'undefined-custom-property',
		'unused-custom-property'])
for d in diagnostics {
	println('${d.path}:${d.span.line}:${d.span.col}: ${d.message} [${d.rule}]')
}
```

`LintOptions.rules` is empty by default, which selects
`default_lint_rules`; `all_lint_rules` lists every rule and `is_known_rule()`
lets a CLI validate user input. `LintOptions.ignore` drops named rules.
`LintOptions.severity` maps rule names to `LintSeverity` (`off`, `hint`,
`warning`, `error`); `off` drops the finding. `parse_severity()` decodes the
config spelling. `LintDiagnostic` carries `rule`, `severity`, `path`, `span`
and `message`. Lint comments `// vcss-lint-disable-next-line` and
`// vcss-lint-disable-line` are applied by `lint_parsed` before severity
overrides. `known_custom_properties` and `used_custom_properties` extend the
custom-property rules with workspace data.

`LintConfig` is the JSON shape used by `vcss lint`:

```v
cfg := lint.parse_config('{ "rules": ["important"] }')!
diagnostics := lint.lint_parsed(parsed, rules: cfg.rules)
```

`LintConfig` also has `ignore`, `severity` and `overrides`. `config_for_path`
applies matching `files` globs (`*`, `?`, `**`) to produce an effective config;
`match_glob` exposes the matcher. The CLI and LSP build `LintConfig` from the
`lint` section of `.vcss.json5`; `vcss.lint.config` can point the LSP at an
explicit project config.

`LintBaseline` is the baseline document (`version`, `findings`).
`parse_baseline`/`load_baseline` decode it, and `apply_baseline` removes
matching findings by rule, normalized path and message. Relative baseline
paths are resolved against `BaselineOptions.base_dir` (the baseline file's
directory). `--write-baseline` writes the same shape from the CLI.

`parse_config` decodes a lint-config object from a string. The module does not
read files or discover project config itself; the CLI and LSP own `.vcss.json5`
discovery so library callers keep explicit control.

## Formatting

```v
formatted := vcss.format_source(src, 'app.vcss', '\t')!
```

`format_source` formats from the lossless CST: block layout and declarations are
canonicalized, code whitespace is collapsed, and `: ` follows a property name.
Strings, raw literals, URLs and comment contents are preserved verbatim. Blank
lines between statements are kept (collapsed to at most one) and trailing line
comments are preserved. The CLI and the LSP both use tabs.

## Version

```v
println(vcss.version()) // kept in sync with v.mod
```

## Built-in module metadata

```v
for path in vcss.builtin_modules() {
	println('${path}: ${vcss.builtin_functions(path)}')
}
println(vcss.builtin_signature('vcss:list', 'get'))
```

## Errors

```v
if err is vcss.CompileErrors {
	for e in err.errors {
		eprintln('${e.path}:${e.span.line}:${e.span.col}: ${e.message}')
		println(e.snippet)
		for inc in e.includes {
			println('included from ${inc.path}:${inc.line}:${inc.col}')
		}
	}
	for w in err.warnings {
		eprintln(w.msg())
	}
}
```

`CompileError` also exposes `category` (`ErrCategory`), `snippet`,
`includes` and `includes_truncated`; `CompileWarning` exposes the same include
fields. `ErrCategory` values are `lexical`,
`parse`, `structure`, `name`, `type_`, `io`, `limit`, `user` and
`unsupported`. `category.str()` returns the internal name; tooling should use
`category.diagnostic_code()`, which spells `type_` as `type` and matches the
LSP `code` field. `CompileError.msg()` and `CompileWarning.msg()` sanitize control
characters in paths and messages before printing. `CompileErrors.msg()` renders
every error followed by every warning.
