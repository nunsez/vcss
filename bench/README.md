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
