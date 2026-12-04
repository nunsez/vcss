# Bench

Synthetic benchmarks for the vcss compiler. Build the CLI in release mode once:

```sh
v build -prod -o ./vcss ./cmd/cli
```

## Scripts

| script | what it measures |
|---|---|
| `gen.vsh` | generates a large synthetic input |
| `check.vsh` | checks that per-rule cost stays linear when the input doubles |
| `source_map.vsh` | checks that source-map generation stays linear when the input doubles |
| `compare_sass.vsh` | vcss vs Dart Sass on five workload shapes |
| `modules.vsh` | 120-module chain compile time and max RSS |
| `cache.vsh` | cold vs warm module-cache reuse |
| `maps.vsh` | map-literal construction scaling |

## Large generated input

```sh
v run bench/gen.vsh
time ./vcss bench/large.vcss -o /tmp/large.css
```

`gen.vsh` accepts an output path and a block count (default `bench/large.vcss`
and `2000`):

```sh
v run bench/gen.vsh /tmp/large.vcss 10000
```

## Scaling check

```sh
v run bench/check.vsh
```

It compiles 2000 and 4000 generated rules and compares the per-rule cost. A
per-rule ratio above 1.3x is reported as a warning.

## Source map scaling

```sh
v run bench/source_map.vsh
```

It compiles 2000 and 4000 generated rules with `--source-map` and compares the
per-rule cost. Generation records the generated position while writing, so
doubling the rule count should roughly double the time. A per-rule ratio above
1.3x is reported as a warning.

Reference on Apple Silicon macOS, V 0.5.2, `-prod`: 2k **~95 ms**, 4k
**~167 ms**, per-rule **~0.88x**. The previous rescan-based implementation was
superlinear (1.88x per-rule, 5.8 s at 4k rules); the current one stays linear.

## Compare with Dart Sass

Use the native Dart Sass executable, not the npm JS wrapper, so process startup
is comparable:

```sh
# macOS arm64 example; use the matching release asset for other platforms
curl -L https://github.com/sass/dart-sass/releases/download/1.108.2/dart-sass-1.108.2-macos-arm64.tar.gz |
  tar -xz -C /tmp
VCSS=./vcss SASS=/tmp/dart-sass/sass v run bench/compare_sass.vsh
```

The script generates equivalent 2k and 10k workloads for five shapes: literal
flat rules, nested rules, mixin includes,
`@each`/`@for` loops, and declaration-heavy rules. It warms both binaries with
two runs and reports the median of five measured runs. It compares end-to-end
process time, including startup and CSS generation.

### Compile time

Measured 2026-12-03 on Apple Silicon macOS, V 0.5.2, Dart Sass 1.108.2,
`-prod` (`sass/vcss` above 1 means vcss is faster):

| workload | vcss ms | sass ms | sass/vcss |
|---|---:|---:|---:|
| flat 2000 | 25.0 | 86.0 | 3.44 |
| flat 10000 | 70.9 | 182.2 | 2.57 |
| nested 2000 | 43.2 | 128.6 | 2.98 |
| nested 10000 | 145.8 | 346.0 | 2.37 |
| mixins 2000 | 28.1 | 79.6 | 2.83 |
| mixins 10000 | 77.7 | 140.9 | 1.81 |
| loops 2000 | 61.2 | 155.9 | 2.55 |
| loops 10000 | 266.1 | 499.2 | 1.88 |
| decls 2000 | 67.3 | 140.0 | 2.08 |
| decls 10000 | 372.8 | 406.5 | 1.09 |

vcss is **1.1–3.4x faster** in every measured shape. This run was taken while
the machine was busy; vcss is more sensitive to load than Dart Sass, so
absolute times are higher than an idle run. Re-measure on an idle machine
before publishing numbers.

### Memory

Maximum RSS for a single compile of 20k generated rules on the same setup,
measured with `/usr/bin/time -l` (median of three runs):

| workload | vcss | dart-sass |
|---|---:|---:|
| loops 20k | 209 MB | 107 MB |
| declarations 20k | 556 MB | 277 MB |

vcss uses roughly **2x more peak memory than dart-sass** on large inputs.

### Caveats

- Medians of five damp laptop noise, but thermal throttling and memory pressure
  still move individual runs by 10–30%.
- Dart Sass has no check-only mode, so `--check` is not part of the comparison.
- LSP diagnostics, module chains and cache reuse are not part of these tables;
  use `bench/modules.vsh` and `bench/cache.vsh` for those.

## Module workload

Generate a 120-module chain and measure both compile time and maximum RSS:

```sh
v run bench/modules.vsh
```

On macOS it uses `/usr/bin/time -l`, on Linux `/usr/bin/time -v`. Example
result on an M1 Pro (`-prod`): **~115 ms**, **~47 MB max RSS** for 120 modules.

## Module cache reuse

Measure a cold compile against a warm one that reuses the `ModuleCache`:

```sh
v run bench/cache.vsh
```

It builds a 60-module chain, then reports the median of seven cold compiles
(new cache each round) and seven warm compiles (cache hits), plus the hit/miss
counters. A hit returns the cached module by reference, so the warm column must
stay far below the cold one.

## Map literal scaling

```sh
v run bench/maps.vsh
```

It builds map literals with 2k/4k/8k/16k entries and prints the median of five
runs. Canonical map keys keep duplicate detection O(1), so doubling the entries
should roughly double the time; a quadratic regression shows up as a ~4x jump.

## Large inputs

Inputs above 8 MiB use the chunked parse path. A declaration-heavy 15 MB file
(80k rules with 10 declarations each) is a useful worst case. Reference on
Apple Silicon macOS, V 0.5.2, `-prod`:

| variant | time | max RSS |
|---|---:|---:|
| chunked, full GC | 15.3 s | 2.4 GB |
| chunked, `parse_chunk_group=512` | 15.1 s | 2.4 GB |
| single-pass limit 16 MiB | 23.2 s | 3.5 GB |
| chunked, incremental GC | **5.2 s** | 2.6 GB |

The CLI enables incremental collection at runtime for inputs ≥8 MiB; keeping
the 8 MiB single-pass limit avoids the 3.5 GB peak of parsing the whole file at
once. Streaming parsed chunks through evaluation and emission is still future
work.

## GC interval

`gc_collect_every` controls how often the compiler runs a full collection while
emitting top-level chunks. Measured on a 60k-rule generated file (M1 Pro,
`-prod`, median of 5 runs):

| chunks between collections | median time | max RSS |
|---:|---:|---:|
| 384 | 1333 ms | 230 MB |
| 1024 | 1245 ms | 238 MB |
| 2048 | 742 ms | 251 MB |
| 4096 | 768 ms | 284 MB |
| 8192 | 669 ms | 271 MB |

The default is 2048: most of the collection overhead is gone without the memory
jump seen at larger intervals. Re-measure before changing it.

## Tooling RSS

```sh
./bench/rss.sh ./vcss
```

Generates flat files with 1k/5k/20k rules and reports peak RSS for `--check`
and `fmt`. The script uses `/usr/bin/time -l` on macOS and `-v` on Linux. It is
a regression guard for the formatter's memory profile, not a CI benchmark.

The formatter keeps the parsed AST and the lossless CST alive while building
the output. On a 1.9 MB flat file this peaks around 1.3 GB RSS; the check path
peaks around 550 MB. A chunked formatter is the long-term fix.
