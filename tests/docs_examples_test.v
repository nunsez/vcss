module tests

import os
import vcss

const doc_files = [
	'README.md'
	'SPECIFICATION.md'
	'docs/API.md'
	'docs/CLI.md'
	'docs/CONFIG.md'
	'docs/INTEGRATION.md'
	'docs/JSON.md'
	'docs/LANGUAGE.md'
	'docs/README.md'
]

// Blocks that intentionally show a rejected construct. They must still parse
// as a whole; only the error they demonstrate is expected.
const allowed_parse_errors = {
	'SPECIFICATION.md': [3]
	'docs/LANGUAGE.md': [8]
}

fn repo_root() string {
	return os.dir(os.dir(@FILE))
}

fn vcss_blocks(text string) []string {
	mut out := []string{}
	mut current := []string{}
	mut in_block := false
	for line in text.split_into_lines() {
		trimmed := line.trim_space()
		if !in_block && trimmed == '```vcss' {
			in_block = true
			current = []string{}
			continue
		}
		if in_block && trimmed == '```' {
			in_block = false
			out << current.join('\n')
			continue
		}
		if in_block {
			current << line
		}
	}
	return out
}

fn test_docs_snippets_parse() {
	root := repo_root()
	for rel in doc_files {
		text := os.read_file(os.join_path(root, rel)) or {
			panic('cannot read ${rel}: ${err.msg()}')
		}
		allowed := allowed_parse_errors[rel] or { []int{} }
		for i, block in vcss_blocks(text) {
			number := i + 1
			parsed := vcss.parse_source(block, '${rel}#${number}')
			if parsed.errors.len == 0 || number in allowed {
				continue
			}
			mut messages := []string{cap: parsed.errors.len}
			for e in parsed.errors {
				messages << e.msg()
			}
			assert false, '${rel} block ${number} does not parse: ${messages.join('; ')}'
		}
	}
}

fn test_examples_compile() {
	root := os.join_path(repo_root(), 'examples')
	for name in ['bem.vcss', 'index.vcss', 'theme.vcss', 'tokens.vcss', 'utilities.vcss'] {
		path := os.join_path(root, name)
		css := vcss.compile_file(path) or { panic('${name}: ${err.msg()}') }
		if name != 'tokens.vcss' {
			assert css.len > 0, '${name} produced no CSS'
		}
	}
}
