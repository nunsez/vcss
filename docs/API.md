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

## Results and dependencies

```v
res := vcss.compile_result(src, 'app.vcss', vcss.CompileOptions{})!
println(res.css)
for dep in res.deps { println(dep) }
println(res.source_map)
```

`CompileResult` has `css`, `deps`, `source_map` and `warnings`.

Source maps cover parsed rules, declarations and at-rules. Raw CSS modules are
intentionally unmapped. `@warn` messages are collected in `warnings`; the CLI
prints them to stderr.

File helpers:

```v
css := vcss.compile_file('app.vcss')!
res := vcss.compile_file_result('app.vcss', vcss.CompileOptions{})!
```

## Module exports (tooling)

```v
exports := vcss.inspect_module('tokens.vcss')!
println(exports.variables) // ['brand', 'gap']
println(exports.mixins)    // ['button']
println(exports.functions) // builtin functions, if any
```

`inspect_module` loads a `.vcss` module or a `vcss:*` builtin and returns only
public exports. It is intended for LSP/completion and build tooling.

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
