# Bench

Generate a large input and time the compiler:

```sh
sh bench/gen.sh
time ./vcss bench/large.vcss -o /tmp/large.css
```

## Compare with Dart Sass

```sh
v build -prod -o ./vcss ./cmd/cli
VCSS=./vcss SASS=sass python3 bench/compare_sass.py
```

The script generates equivalent 10k/20k-rule workloads, warms both binaries
with three runs, then reports the median of seven measured runs. It compares
end-to-end process time, including startup and writing CSS to `/dev/null`.
