#!/usr/bin/env -S v run

//
// Measures map-literal construction. The index is canonical, so duplicate
// detection is O(1) and build time grows linearly with the number of entries;
// a quadratic implementation would roughly quadruple the time per doubling.

import strings
import time
import vcss

const sizes = [2000, 4000, 8000, 16000]
const rounds = 5

fn main() {
	println('entries\tmedian ms')
	for n in sizes {
		mut src := strings.new_builder(64 + n * 16)
		src.writeln('\$m := (')
		for i in 0 .. n {
			src.writeln('  k${i}: ${i},')
		}
		src.writeln(');')
		src.writeln('.a { v: 1; }')
		source_text := src.str()
		mut samples := []f64{cap: rounds}
		for _ in 0 .. rounds {
			start := time.ticks()
			vcss.compile(source_text, '<stdin>') or {
				eprintln(err.msg())
				exit(1)
			}
			samples << f64(time.ticks() - start)
		}
		samples.sort()
		println('${n}\t${samples[samples.len / 2]:.2f}')
	}
}
