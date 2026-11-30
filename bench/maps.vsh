#!/usr/bin/env -S v run

//
// Measures map-literal construction. The index is canonical, so duplicate
// detection is O(1) and build time grows linearly with the number of entries;
// a quadratic implementation would roughly quadruple the time per doubling.

import time
import vcss

const sizes = [2000, 4000, 8000, 16000]

fn main() {
	println('entries\tmedian ms')
	for n in sizes {
		mut src := '\$m: {\n'
		for i in 0 .. n {
			src += '  k${i}: ${i},\n'
		}
		src += '};\n.a { v: 1; }\n'
		mut samples := []f64{cap: 5}
		for _ in 0 .. 5 {
			start := time.ticks()
			vcss.compile(src, '<stdin>') or {
				eprintln(err.msg())
				exit(1)
			}
			samples << f64(time.ticks() - start)
		}
		samples.sort()
		println('${n}\t${samples[samples.len / 2]:.2f}')
	}
}
