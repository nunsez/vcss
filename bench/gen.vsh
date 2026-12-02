#!/usr/bin/env -S v run

import os
import strings

fn main() {
	args := os.args[1..]
	out := if args.len > 0 { args[0] } else { 'bench/large.vcss' }
	count := if args.len > 1 { args[1].int() } else { 2000 }
	if count < 0 {
		eprintln('block count must be non-negative')
		exit(1)
	}
	mut b := strings.new_builder(1024 + count * 96)
	b.writeln('$names := [a, b, c, d, e];')
	b.writeln('$sizes := [4px, 8px, 12px, 16px, 20px];')
	for i in 0 .. count {
		b.writeln('@each $j, $n in $names { .c-${i}-#{$n} { margin: #{$sizes[$j]}; } }')
	}
	os.write_file(out, b.str()) or {
		eprintln('cannot write ${out}: ${err.msg()}')
		exit(1)
	}
	println('wrote ${out}')
}
