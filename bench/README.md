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
`@each`/`@for` loops, and declaration-heavy rules. Recent old/new/Sass numbers
are recorded in [RESULTS.md](RESULTS.md). It warms both binaries with
two runs and reports the median of five measured runs. It compares end-to-end
process time, including startup and CSS generation.

Reference run on Apple Silicon macOS, V 0.5.2, Dart Sass 1.108.2, `-prod`
(`sass/vcss` above 1 means vcss is faster):

| workload | vcss ms | sass ms | sass/vcss |
|---|---:|---:|---:|
| flat 2000 | 24.0 | 80.4 | 3.35 |
| flat 10000 | 55.3 | 168.1 | 3.04 |
| nested 2000 | 40.7 | 122.1 | 3.00 |
| nested 10000 | 138.5 | 345.3 | 2.49 |
| mixins 2000 | 20.8 | 73.2 | 3.51 |
| mixins 10000 | 58.4 | 138.7 | 2.38 |
| loops 2000 | 55.0 | 151.7 | 2.76 |
| loops 10000 | 167.1 | 489.2 | 2.93 |
| decls 2000 | 49.4 | 133.2 | 2.69 |
| decls 10000 | 207.1 | 398.8 | 1.93 |

vcss is faster in every measured shape. The largest gain came from pre-sizing
the Boehm heap for large CLI inputs: parsing declaration-heavy files was
dominated by repeated full collections while token and AST arrays grew. A fast
path for extracting simple property names removed another allocation-heavy
step. See `vcsscli/gc_tune.v` and `fragment_text_strip_first`.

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

The CLI enables incremental collection at runtime for inputs ≥8 MiB. Keeping
the 8 MiB single-pass limit avoids the 3.5 GB peak of parsing the whole file at
once. A full fix would stream parsed chunks through evaluation and emission
instead of retaining the whole AST; that is still future work.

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
