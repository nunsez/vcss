# Bench

Generate a large input and time the compiler:

```sh
v run bench/gen.vsh
time ./vcss bench/large.vcss -o /tmp/large.css
```

## Scaling check

```sh
v run bench/check.vsh
```

## Compare with Dart Sass

Use the native Dart Sass executable, not the npm JS wrapper, so process startup
is comparable:

```sh
# macOS arm64 example; use the matching release asset for other platforms
curl -L https://github.com/sass/dart-sass/releases/download/1.108.2/dart-sass-1.108.2-macos-arm64.tar.gz |
  tar -xz -C /tmp
v build -prod -o ./vcss ./cmd/cli
VCSS=./vcss SASS=/tmp/dart-sass/sass v run bench/compare_sass.vsh
```

The script generates equivalent 2k and 10k workloads for five shapes: literal
flat rules, nested BEM rules (vcss runs with `--flatten`), mixin includes,
`@each`/`@for` loops, and declaration-heavy rules. It warms both binaries with
two runs and reports the median of five measured runs. It compares end-to-end
process time, including startup and CSS generation.

Reference run on Apple Silicon macOS, V 0.5.2, Dart Sass 1.108.2 (`sass/vcss`
above 1 means vcss is faster):

| workload | vcss ms | sass ms | sass/vcss |
|---|---:|---:|---:|
| flat 2000 | 33.6 | 75.6 | 2.25 |
| flat 10000 | 249.3 | 163.2 | 0.65 |
| nested 2000 | 69.5 | 98.7 | 1.42 |
| nested 10000 | 683.5 | 331.4 | 0.48 |
| mixins 2000 | 16.0 | 56.3 | 3.52 |
| mixins 10000 | 62.1 | 110.6 | 1.78 |
| loops 2000 | 51.2 | 130.1 | 2.54 |
| loops 10000 | 187.9 | 499.5 | 2.66 |
| decls 2000 | 108.4 | 106.9 | 0.99 |
| decls 10000 | 1270.6 | 394.0 | 0.31 |

vcss wins on evaluation-heavy workloads (mixins, loops) and on small inputs.
Large literal files are dominated by per-declaration fragment allocation and
GC; that is the next profile target if large plain-CSS inputs become a priority.

## Module workload

Generate a 120-module chain and measure both compile time and maximum RSS:

```sh
v run bench/modules.vsh
```

On macOS it uses `/usr/bin/time -l`, on Linux `/usr/bin/time -v`. Example
result on an M1 Pro (`-prod`): **~100 ms**, **~22 MB max RSS** for 120 modules.

## Module cache reuse

Measure a cold compile against a warm one that reuses the `ModuleCache`:

```sh
v run bench/cache.vsh
```

It builds a 60-module chain, then reports the median of seven cold compiles
(new cache each round) and seven warm compiles (cache hits), plus the hit/miss
counters. A hit returns the cached module by reference, so the warm column
should stay far below the cold one; if it tracked the cold column, hits would be
copying modules.

## Map literal scaling

```sh
v run bench/maps.vsh
```

It builds map literals with 2k/4k/8k/16k entries and prints the median of five
runs. Canonical map keys keep duplicate detection O(1), so doubling the entries
should roughly double the time; a quadratic regression shows up as a ~4x jump.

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

The default is 2048: it removes most of the collection overhead without the
memory jump seen at larger intervals. Re-measure on your target workload before
changing it.
