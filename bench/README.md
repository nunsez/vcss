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

```sh
v build -prod -o ./vcss ./cmd/cli
VCSS=./vcss SASS=sass v run bench/compare_sass.vsh
```

The script generates equivalent 10k/20k-rule workloads, warms both binaries
with three runs, then reports the median of seven measured runs. It compares
end-to-end process time, including startup and CSS generation.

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
