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
