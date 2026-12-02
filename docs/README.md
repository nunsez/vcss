# vcss documentation

vcss is a CSS preprocessor written in V: variables, conditionals, loops,
collections, mixins, arithmetic and optional flattening. Output keeps CSS
nesting by default; `--flatten` or a `// @vcss flatten` header emits flat
selectors and resolves `&`. The formatter (`vcss fmt`, LSP) uses tabs.

- [Language guide](LANGUAGE.md)
- [API reference](API.md)
- [CLI reference](CLI.md)
- [Machine-readable JSON](JSON.md)
- [Examples](../examples)

Build:

```sh
v build -prod -o vcss ./cmd/cli
```

Quick start:

```vcss
$brand := #06c;
$sizes := [4px, 8px, 16px];

.btn {
	color: #{$brand};
	&:hover { opacity: 0.8; }
}
```

```sh
vcss app.vcss -o app.css
vcss --flatten app.vcss -o app.css
```
