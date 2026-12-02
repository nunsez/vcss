#!/usr/bin/env -S v run

//
// Measures module-cache reuse: a cold compile builds the cache, a warm compile
// reuses it. The numbers back the "a cache hit does not copy the module" claim:
// if hits deep-cloned modules, the warm column would track the cold one.

import os
import time
import vcss

const module_count = 60
const rounds = 7

fn main() {
	work := os.join_path(os.temp_dir(), 'vcss-bench-cache-${os.getpid()}')
	os.rmdir_all(work) or {}
	os.mkdir_all(work, os.MkdirParams{}) or {
		eprintln('cannot create ${work}: ${err}')
		exit(1)
	}
	defer {
		os.rmdir_all(work) or {}
	}
	write_tree(work)

	mut cold := []f64{cap: rounds}
	for _ in 0 .. rounds {
		comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(vcss.cached_provider(vcss.new_disk_provider())) })
		start := time.ticks()
		comp.compile_file(os.join_path(work, 'app.vcss')) or {
			eprintln(err.msg())
			exit(1)
		}
		cold << f64(time.ticks() - start)
	}

	comp := vcss.new_compiler(vcss.CompileOptions{ fs: vcss.SourceProvider(vcss.cached_provider(vcss.new_disk_provider())) })
	// Warm up: the first compile populates the module cache.
	comp.compile_file(os.join_path(work, 'app.vcss')) or {
		eprintln(err.msg())
		exit(1)
	}
	hits_before := comp.cache_hits()
	misses_before := comp.cache_misses()
	mut warm := []f64{cap: rounds}
	for _ in 0 .. rounds {
		start := time.ticks()
		comp.compile_file(os.join_path(work, 'app.vcss')) or {
			eprintln(err.msg())
			exit(1)
		}
		warm << f64(time.ticks() - start)
	}

	cold.sort()
	warm.sort()
	println('modules: ${module_count}')
	println('cold (new cache each round): ${cold[cold.len / 2]:.2f} ms')
	println('warm (cache hits):           ${warm[warm.len / 2]:.2f} ms')
	println('cache: ${comp.cache_hits() - hits_before} hits, ${comp.cache_misses() - misses_before} misses over ${rounds} warm rounds')
}

fn write_tree(work string) {
	for i in 0 .. module_count {
		body := if i + 1 < module_count {
			"@use 'm${i + 1}.vcss';\n.m${i} { order: ${i}; }\n"
		} else {
			'.m${module_count - 1} { order: ${i}; }\n'
		}
		os.write_file(os.join_path(work, 'm${i}.vcss'), body) or {
			eprintln('cannot write module ${i}: ${err}')
			exit(1)
		}
	}
	os.write_file(os.join_path(work, 'app.vcss'), "@use 'm0.vcss';\n.app { color: red; }\n") or {
		eprintln('cannot write app: ${err}')
		exit(1)
	}
}
