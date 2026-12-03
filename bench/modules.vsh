#!/usr/bin/env -S v run

import os
import time

const module_count = 120

fn main() {
	os.chdir(@VMODROOT) or { panic(err) }
	work := os.join_path(os.temp_dir(), 'vcss-bench-modules-${os.getpid()}')
	os.rmdir_all(work) or {}
	os.mkdir_all(work, os.MkdirParams{}) or { panic(err) }
	defer {
		os.rmdir_all(work) or {}
	}
	for i in 0 .. module_count {
		mut src := '$v${i} := ${i};\n.m${i} { v: #{$v${i}}; }\n'
		if i + 1 < module_count {
			src = '@use "m${i + 1}.vcss";\n' + src
		}
		os.write_file(os.join_path(work, 'm${i}.vcss'), src) or { panic(err) }
	}
	main_file := os.join_path(work, 'main.vcss')
	os.write_file(main_file, '@use "m0.vcss";\n.main { v: #{m0.$v0}; }\n') or {
		panic(err)
	}
	bin := os.join_path(os.temp_dir(), 'vcss-bench-modules')
	build := os.exec([@VEXE, 'build', '-prod', '-o', bin, './cmd/cli'])
	if build.exit_code != 0 {
		eprintln(build.output)
		exit(1)
	}
	out := os.join_path(work, 'out.css')
	run(bin, main_file, out) // warmup
	mut times := []int{}
	for _ in 0 .. 3 {
		times << run(bin, main_file, out)
	}
	times.sort()
	println('modules: ${module_count}, median: ${times[times.len / 2]} ms')
	rss := max_rss(bin, main_file, out)
	if rss != '' {
		println('max RSS: ${rss}')
	}
}

fn run(bin string, input string, out string) int {
	start := time.sys_mono_now()
	res := os.exec([bin, input, '-o', out])
	if res.exit_code != 0 {
		eprintln(res.output)
		exit(1)
	}
	return int((time.sys_mono_now() - start) / 1_000_000)
}

fn max_rss(bin string, input string, out string) string {
	mut cmd := ''
	$if macos {
		cmd = '/usr/bin/time -l "${bin}" "${input}" -o "${out}" 2>&1'
	} $else $if linux {
		cmd = '/usr/bin/time -v "${bin}" "${input}" -o "${out}" 2>&1'
	} $else {
		return ''
	}
	res := os.exec(['sh', '-c', cmd])
	if res.exit_code != 0 {
		return ''
	}
	for line in res.output.split_into_lines() {
		t := line.trim_space()
		if t.contains('maximum resident set size') || t.contains('Maximum resident set size') {
			return t
		}
	}
	return ''
}
