#!/usr/bin/env -S v run

import os
import time

struct Case {
	name string
	cmd  []string
}

fn vcss_source(n int) string {
	return '$names: [a, b, c, d, e];\n$sizes: [4px, 8px, 12px, 16px, 20px];\n@each $i in [1..${n}] {\n  @each $j, $name in $names {\n    .c-#{$i}-#{$name} { margin: #{$sizes[$j]}; }\n  }\n}\n'
}

fn sass_source(n int) string {
	return '$names: a, b, c, d, e;\n$sizes: 4px, 8px, 12px, 16px, 20px;\n@for $i from 1 through ${n} {\n  @each $name in $names {\n    .c-#{$i}-#{$name} { margin: nth($sizes, index($names, $name)); }\n  }\n}\n'
}

fn run(cmd []string) f64 {
	start := time.sys_mono_now()
	res := os.exec(cmd)
	if res.exit_code != 0 {
		eprintln('command failed: ${cmd.join(' ')}')
		eprintln(res.output)
		exit(1)
	}
	return f64(time.sys_mono_now() - start) / 1_000_000.0
}

fn median(mut values []f64) f64 {
	values.sort(a < b)
	mid := values.len / 2
	if values.len % 2 == 0 {
		return (values[mid - 1] + values[mid]) / 2.0
	}
	return values[mid]
}

fn min_value(values []f64) f64 {
	mut m := values[0]
	for v in values {
		if v < m {
			m = v
		}
	}
	return m
}

fn main() {
	mut vcss := os.getenv('VCSS')
	if vcss == '' {
		vcss = './vcss'
	}
	mut sass := os.getenv('SASS')
	if sass == '' {
		sass = 'sass'
	}
	tmp := os.join_path(os.temp_dir(), 'vcss-bench-sass-${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp, os.MkdirParams{}) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	mut cases := []Case{}
	for n in [2000, 4000] {
		v := os.join_path(tmp, 'v${n}.vcss')
		s := os.join_path(tmp, 's${n}.scss')
		os.write_file(v, vcss_source(n)) or { panic(err) }
		os.write_file(s, sass_source(n)) or { panic(err) }
		cases << Case{
			name: 'vcss ${n / 2000}x'
			cmd:  [vcss, v]
		}
		cases << Case{
			name: 'sass ${n / 2000}x'
			cmd:  [sass, '--no-source-map', s]
		}
	}

	// Warm up both binaries and the page cache.
	for c in cases {
		for _ in 0 .. 3 {
			run(c.cmd)
		}
	}

	mut results := map[string][]f64{}
	for c in cases {
		mut samples := []f64{}
		for _ in 0 .. 7 {
			samples << run(c.cmd)
		}
		results[c.name] = samples.clone()
		println('${c.name}: median=${median(mut samples):7.1f} ms min=${min_value(samples):7.1f} ms')
	}
	for lang in ['vcss', 'sass'] {
		mut one := results['${lang} 1x'] or { []f64{} }
		mut two := results['${lang} 2x'] or { []f64{} }
		if one.len > 0 && two.len > 0 {
			ratio := median(mut two) / median(mut one)
			println('${lang} 2x/1x ratio = ${ratio:.2f}')
		}
	}
}
