# Project config

`vcss.jsonc` is a small tooling config, not a build system. It is read by the
CLI and is the same file the LSP is intended to consume. JSONC comments and a
trailing comma before `}` or `]` are accepted.

```jsonc
{
	// Relative to this file.
	"root": "src",
	"aliases": {
		"tokens": "src/tokens",
	},
	"targetBrowsers": ["last 2 versions"],
	"output": {
		"dir": "dist",
		"sourceMap": true,
	},
	"lint": {
		"rules": ["important"],
		"ignore": ["empty-rule"],
		"maxWarnings": 0,
	},
	"warnings": {
		"asErrors": true,
	},
}
```

The CLI and LSP discover `vcss.jsonc` from the input file/workspace root and its
parents. `--config <path>` selects one explicitly for the CLI. Relative `root`, `output.dir` and
alias targets are resolved against the config file's directory.

- `root` restricts `@use`/`@forward`; an explicit `--root` wins.
- `warnings.asErrors` is the config default for `--warnings-as-errors`.
- `lint.rules`, `lint.ignore` and `lint.maxWarnings` are defaults for
  `vcss lint`; CLI flags win.
- `aliases` are explicit names used as `@use "tokens:colors.vcss"`. There is no
  extension guessing and glob aliases are rejected.
- `targetBrowsers` and `output` are tooling metadata; they do not change CSS
  semantics.

The lint-specific `vcss-lint.json` remains available for rule severities,
globs and per-rule overrides.
