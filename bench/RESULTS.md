# Benchmark results

Measured 2026-12-01 on Apple M1 Pro, macOS 26.7, V 0.5.2.

- **old vcss** — commit `6972f57` (before the audit changes), built with
  `v build -prod`.
- **new vcss** — commit `33f6d9e`, built with `v build -prod`.
- **dart-sass** — 1.108.2, native macOS arm64 executable.

Command:

```sh
SASS=/tmp/dart-sass/sass VCSS=<binary> v run bench/compare_sass.vsh
```

`compare_sass.vsh` generates equivalent workloads for both compilers, warms
each binary with two runs, then reports the median of five measured runs.
Times are end-to-end process time (startup + parse + evaluate + emit).

## Compile time

| workload | old vcss ms | new vcss ms | Δ new/old | dart-sass ms | sass/new |
|---|---:|---:|---:|---:|---:|
| flat 2000 | 25.2 | 24.1 | -4.4% | 80.3 | 3.33x |
| flat 10000 | 59.8 | 57.9 | -3.2% | 174.3 | 3.01x |
| nested 2000 | 42.3 | 37.3 | -11.8% | 127.1 | 3.41x |
| nested 10000 | 147.9 | 136.3 | -7.8% | 353.8 | 2.60x |
| mixins 2000 | 22.0 | 22.4 | +1.8% | 74.7 | 3.33x |
| mixins 10000 | 60.7 | 57.5 | -5.3% | 148.1 | 2.58x |
| loops 2000 | 46.1 | 45.0 | -2.4% | 157.5 | 3.50x |
| loops 10000 | 169.6 | 157.7 | -7.0% | 501.7 | 3.18x |
| decls 2000 | 53.8 | 54.5 | +1.3% | 124.6 | 2.29x |
| decls 10000 | 260.6 | 236.6 | -9.2% | 418.8 | 1.77x |

New vcss is equal or faster on 8 of 10 shapes. The `mixins 2000` and
`decls 2000` differences are within run-to-run noise (±2%). The larger gains
are on the 10k shapes: nested -7.8%, loops -7.0%, declarations -9.2%.

vcss remains **1.8–3.5x faster than dart-sass** on every shape.

## `--check`

`--check` now validates without building CSS or a source map. Measured on the
20k loops workload, alternating old and new binaries:

| binary | min ms | median ms |
|---|---:|---:|
| old vcss `--check` | 1094.5 | 1108.9 |
| new vcss `--check` | 937.4 | 1103.9 |

The minimum is ~14% lower; the median is dominated by large run-to-run
variance on this machine. On a small file (2000 declarations, 20 interleaved
runs) the minimum was 46.7 ms old vs 43.8 ms new (~6%).

## Memory

Maximum RSS for a single compile of 20k generated rules, measured with
`/usr/bin/time -l` (median of three runs):

| workload | old vcss | new vcss | dart-sass |
|---|---:|---:|---:|
| loops 20k | 638 MB | 631 MB | 382 MB |
| declarations 20k | 772 MB | 771 MB | 270 MB |

Compile memory did not change materially: the audit work targeted CPU paths
and tooling, not the evaluator's retention. vcss still uses roughly **2–3x
more peak memory than dart-sass** on large inputs.

## Caveats

- Wall-clock results on a laptop are noisy; medians of five are used, but
  thermal throttling and memory pressure still move individual runs by 10–30%.
- `--check` is measured separately because dart-sass has no check-only mode.
- LSP diagnostics, module chains and cache reuse are not part of this table;
  use `bench/modules.vsh` and `bench/cache.vsh` for those.
