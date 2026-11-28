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

```v
css := vcss.compile_with_options(src, 'app.vcss', vcss.CompileOptions{
  root: 'styles'
  no_io: false
  flatten: true
  indent: '  '
  source_map: true
})!
```

`CompileOptions`:

| field | meaning |
|---|---|
| `root` | restrict file modules to this directory |
| `no_io` | disable file modules; `vcss:*` still works |
| `flatten` | flatten nesting and resolve `&` |
| `indent` | CSS indentation unit; empty = two spaces |
| `source_map` | generate a minimal source map |
| `cache` | optional `ModuleCache` for incremental module reuse |

## Results and dependencies

```v
res := vcss.compile_result(src, 'app.vcss', vcss.CompileOptions{})!
println(res.css)
for dep in res.deps { println(dep) }
println(res.source_map)
```

`CompileResult` has `css`, `deps`, `source_map`, `warnings` and structured
`warning_items`. Source maps cover parsed rules, declarations and at-rules. Raw
CSS modules are intentionally unmapped. `@warn` messages are collected in both
fields; the CLI prints `warnings` to stderr.

For tooling that needs every syntax error instead of fail-fast compilation:

```v
check := vcss.check_source(src, 'app.vcss', vcss.CompileOptions{})
for e in check.errors { println(e.msg()) }
for w in check.warnings { println('${w.path}:${w.span.line}: ${w.message}') }
```

`check_source` parses all top-level chunks and returns all lexical/parse errors.
If parsing succeeds, it compiles the file to collect `@warn` diagnostics and the
first evaluation error. `Workspace.check` is the cached equivalent for long-lived
sessions.

File helpers:

```v
css := vcss.compile_file('app.vcss')!
res := vcss.compile_file_result('app.vcss', vcss.CompileOptions{})!
```

## Workspace (long-lived sessions)

```v
mut ws := vcss.new_workspace(vcss.CompileOptions{})
first := ws.compile_file('app.vcss')!
second := ws.compile_file('app.vcss')!
println(ws.cache_hits())
exports := ws.inspect_module('tokens.vcss')!
```

`Workspace` owns a `ModuleCache` and is the in-process building block for
LSP and watch-style tools. `compile`, `compile_file` and `inspect_module`
share the same cache.

## Incremental module cache

```v
cache := vcss.new_module_cache()
opts := vcss.CompileOptions{cache: cache}
first := vcss.compile_file_result('app.vcss', opts)!
second := vcss.compile_file_result('app.vcss', opts)!
println(cache.hits())
println(cache.misses())
```

`ModuleCache` reuses evaluated modules across compilations. Entries are
invalidated by `mtime + size` of the module and all of its dependencies, by
configuration (`with`), and by emitter options (`flatten`, `indent`,
`source_map`, `root`, `no_io`). Modules that use `!global` are not cached,
because their root is mutable.

## File signatures

`vcss.file_signature(path)` returns a cheap change detector used by the
module cache, `--watch` and the LSP. On macOS and Linux it uses nanosecond
mtime, size and inode, so same-size edits within one second are detected.
Other platforms fall back to second-resolution `stat`.

## Module exports (tooling)

```v
exports := vcss.inspect_module('tokens.vcss')!
println(exports.variables) // ['brand', 'gap']
println(exports.mixins)    // ['button']
println(exports.functions) // builtin functions, if any
```

`inspect_module` loads a `.vcss` module or a `vcss:*` builtin and returns only
public exports. It is intended for LSP/completion and build tooling.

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
  println('${f.path} prefix=${f.prefix} show=${f.show} hide=${f.hide}')
}
```

`source_index` parses the source once and returns both declarations and
`@forward` directives. `source_declarations` and `source_forwards` are thin
wrappers for callers that only need one side.

Declarations cover variables, mixins, mixin parameters, `@each` variables and
`@include ... using (...)` content parameters, with their immediate
`/* ... */` doc comments, declaration spans, name spans and lexical
`SourceScope`. `SourceScope` contains `start`, `end` and `depth`; depth 0 means
top level.

Scope-aware lookup helpers:

```v
at := vcss.Span{line: 12, col: 5}
decl := vcss.find_variable_at(decls, 'bg', at)!
export := vcss.find_export_declaration(decls, .variable, 'brand')!
```

`find_variable_at` expects 1-based line and column and returns the innermost
declaration visible at that point, honoring shadowing.

## Formatting

```v
formatted := vcss.format_source(src, 'app.vcss', '  ')!
```

## Errors

```v
if err is vcss.CompileErrors {
  for e in err.errors {
    eprintln('${e.path}:${e.span.line}:${e.span.col}: ${e.message}')
  }
}
```
