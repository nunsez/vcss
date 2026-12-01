#!/usr/bin/env -S v run

import os
import strings
import time

struct Case {
	name string
	cmd  []string
}

fn vcss_source(kind string, n int) string {
	mut b := strings.Builder{}
	match kind {
		'flat' {
			for i in 0 .. n {
				b.writeln('.r-${i} { color: #06c; margin: ${i % 10}px; }')
			}
		}
		'nested' {
			for i in 0 .. n {
				b.writeln('.c-${i} {')
				b.writeln('  color: red;')
				b.writeln('  &__title { font-weight: bold; }')
				b.writeln('  &:hover { color: blue; }')
				b.writeln('}')
			}
		}
		'mixins' {
			b.writeln('@mixin card($pad) { padding: $pad; margin: $pad; }')
			b.writeln('@each $i in [1..${n}] { .m-#{$i} { @include card(4px); } }')
		}
		'loops' {
			b.writeln('$names: [a, b, c, d, e];')
			b.writeln('$sizes: [4px, 8px, 12px, 16px, 20px];')
			b.writeln('@each $i in [1..${n}] {')
			b.writeln('  @each $j, $name in $names {')
			b.writeln('    .c-#{$i}-#{$name} { margin: #{$sizes[$j]}; }')
			b.writeln('  }')
			b.writeln('}')
		}
		'decls' {
			for i in 0 .. n {
				b.writeln('.d-${i} {')
				b.writeln('  display: block;')
				b.writeln('  color: #06c;')
				b.writeln('  margin: 4px;')
				b.writeln('  padding: 4px;')
				b.writeln('  border: 1px solid #ccc;')
				b.writeln('  font-size: 14px;')
				b.writeln('  line-height: 1.5;')
				b.writeln('  width: 100%;')
				b.writeln('  height: auto;')
				b.writeln('  opacity: 1;')
				b.writeln('}')
			}
		}
		else { panic('unknown workload ${kind}') }
	}
	return b.str()
}

fn sass_source(kind string, n int) string {
	mut b := strings.Builder{}
	match kind {
		'flat' {
			for i in 0 .. n {
				b.writeln('.r-${i} { color: #06c; margin: ${i % 10}px; }')
			}
		}
		'nested' {
			for i in 0 .. n {
				b.writeln('.c-${i} {')
				b.writeln('  color: red;')
				b.writeln('  &__title { font-weight: bold; }')
				b.writeln('  &:hover { color: blue; }')
				b.writeln('}')
			}
		}
		'mixins' {
			b.writeln('@mixin card($pad) { padding: $pad; margin: $pad; }')
			b.writeln('@for $i from 1 through ${n} { .m-#{$i} { @include card(4px); } }')
		}
		'loops' {
			b.writeln('$names: a, b, c, d, e;')
			b.writeln('$sizes: 4px, 8px, 12px, 16px, 20px;')
			b.writeln('@for $i from 1 through ${n} {')
			b.writeln('  @each $name in $names {')
			b.writeln('    .c-#{$i}-#{$name} { margin: nth($sizes, index($names, $name)); }')
			b.writeln('  }')
			b.writeln('}')
		}
		'decls' {
			for i in 0 .. n {
				b.writeln('.d-${i} {')
				b.writeln('  display: block;')
				b.writeln('  color: #06c;')
				b.writeln('  margin: 4px;')
				b.writeln('  padding: 4px;')
				b.writeln('  border: 1px solid #ccc;')
				b.writeln('  font-size: 14px;')
				b.writeln('  line-height: 1.5;')
				b.writeln('  width: 100%;')
				b.writeln('  height: auto;')
				b.writeln('  opacity: 1;')
				b.writeln('}')
			}
		}
		else { panic('unknown workload ${kind}') }
	}
	return b.str()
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
	for kind in ['flat', 'nested', 'mixins', 'loops', 'decls'] {
		for n in [2000, 10000] {
			v := os.join_path(tmp, 'v-${kind}-${n}.vcss')
			s := os.join_path(tmp, 's-${kind}-${n}.scss')
			os.write_file(v, vcss_source(kind, n)) or { panic(err) }
			os.write_file(s, sass_source(kind, n)) or { panic(err) }
			mut vcmd := [vcss]
			if kind == 'nested' {
				vcmd << '--flatten'
			}
			vcmd << v
			cases << Case{
				name: '${kind} ${n} vcss'
				cmd:  vcmd
			}
			cases << Case{
				name: '${kind} ${n} sass'
				cmd:  [sass, '--no-source-map', s]
			}
		}
	}

	// Warm up both binaries and the page cache.
	for c in cases {
		for _ in 0 .. 2 {
			run(c.cmd)
		}
	}

	mut results := map[string][]f64{}
	for c in cases {
		mut samples := []f64{}
		for _ in 0 .. 5 {
			samples << run(c.cmd)
		}
		results[c.name] = samples.clone()
		println('${c.name}: median=${median(mut samples):7.1f} ms min=${min_value(samples):7.1f} ms')
	}

	println('')
	println('workload                 vcss ms   sass ms   sass/vcss')
	for kind in ['flat', 'nested', 'mixins', 'loops', 'decls'] {
		for n in [2000, 10000] {
			mut v := results['${kind} ${n} vcss'] or { []f64{} }
			mut s := results['${kind} ${n} sass'] or { []f64{} }
			if v.len == 0 || s.len == 0 {
				continue
			}
			vm := median(mut v)
			sm := median(mut s)
			label := '${kind} ${n}'
			pad := if label.len < 22 { ' '.repeat(22 - label.len) } else { ' ' }
			ratio := sm / vm
			println('${label}${pad}${vm:8.1f} ${sm:9.1f} ${ratio:10.2f}')
		}
	}
}
