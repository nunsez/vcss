#!/usr/bin/env -S v run

// bench_tooling measures the tooling passes on a generated document. It is a
// smoke benchmark, not a micro-benchmark: the goal is to catch accidental
// super-linear behaviour in the parser, selector map or lint.
//
// Usage:
//   v run scripts/bench_tooling.vsh [rules]

import lint
import os
import strings
import time
import vcss

fn main() {
	rules := if os.args.len > 1 { os.args[1].split(',') } else { lint.all_lint_rules }
	count := 2000
	mut src := strings.Builder{}
	src.write_string('\$base := 4px;\n')
	for i in 0 .. count {
		src.write_string('.rule${i} {\n\twidth: ${i}px;\n\tcolor: red;\n\t&:hover { color: blue; }\n}\n')
	}
	text := src.str()
	println('source: ${text.len} bytes, ${count} rules, rules=${rules.join(',')}')

	t0 := time.now()
	parsed := vcss.parse_source(text, 'bench.vcss')
	t1 := time.now()
	assert parsed.errors.len == 0
	println('parse:        ${t1.unix_milli() - t0.unix_milli()} ms')

	entries := vcss.build_selector_map(parsed, vcss.CompileOptions{}) or {
		panic('selector map failed: ${err.msg()}')
	}
	t2 := time.now()
	println('selector map: ${t2.unix_milli() - t1.unix_milli()} ms (${entries.len} entries)')

	diags := lint.lint_parsed(parsed, rules: rules)
	t3 := time.now()
	println('lint:         ${t3.unix_milli() - t2.unix_milli()} ms (${diags.len} findings)')
}
