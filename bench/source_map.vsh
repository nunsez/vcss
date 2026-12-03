#!/usr/bin/env -S v run

import os
import time

fn run(bin string, input string, out string) int {
	start := time.sys_mono_now()
	res := os.exec([bin, input, '-o', out, '--source-map'])
	if res.exit_code != 0 {
		eprintln(res.output)
		exit(1)
	}
	return int((time.sys_mono_now() - start) / 1_000_000)
}

fn median(values []int) int {
	mut v := values.clone()
	v.sort()
	return v[v.len / 2]
}

fn main() {
	os.chdir(@VMODROOT) or { panic(err) }
	work := os.join_path(os.temp_dir(), 'vcss-bench-source-map-${os.getpid()}')
	os.rmdir_all(work) or {}
	os.mkdir_all(work, os.MkdirParams{}) or { panic(err) }
	defer {
		os.rmdir_all(work) or {}
	}
	bin := os.join_path(work, 'vcss-bench')
	build := os.exec([@VEXE, 'build', '-prod', '-o', bin, './cmd/cli'])
	if build.exit_code != 0 {
		eprintln(build.output)
		exit(1)
	}
	one := os.join_path(work, 'one.vcss')
	two := os.join_path(work, 'two.vcss')
	out := os.join_path(work, 'out.css')
	gen_one := os.exec([@VEXE, 'run', 'bench/gen.vsh', one, '2000'])
	if gen_one.exit_code != 0 {
		eprintln(gen_one.output)
		exit(1)
	}
	gen_two := os.exec([@VEXE, 'run', 'bench/gen.vsh', two, '4000'])
	if gen_two.exit_code != 0 {
		eprintln(gen_two.output)
		exit(1)
	}
	mut t1 := []int{}
	mut t2 := []int{}
	for _ in 0 .. 3 {
		t1 << run(bin, one, out)
		t2 << run(bin, two, out)
	}
	m1 := median(t1)
	m2 := median(t2)
	// Source-map generation records the generated position while writing, so
	// doubling the rule count should roughly double the time.
	per_rule := if m1 > 0 { (f64(m2) / 2.0) / f64(m1) } else { 0.0 }
	println('source map: 1x: ${m1} ms, 2x: ${m2} ms, per-rule: ${per_rule:.2f}x')
	if m1 <= 0 || per_rule > 1.3 {
		eprintln('warning: per-rule source-map cost grows by more than 1.3x when input doubles')
	}
}
