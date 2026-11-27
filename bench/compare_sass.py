#!/usr/bin/env python3
"""Compare warmed vcss and Dart Sass on equivalent generated workloads.

Usage:
    VCSS=./vcss SASS=sass python3 bench/compare_sass.py
"""

import os
import statistics
import subprocess
import sys
import tempfile
import time

VCSS = os.environ.get("VCSS", "./vcss")
SASS = os.environ.get("SASS", "sass")


def vcss_source(n):
    return f"""$names: [a, b, c, d, e];
$sizes: [4px, 8px, 12px, 16px, 20px];
@each $i in [1..{n}] {{
  @each $j, $name in $names {{
    .c-#{{$i}}-#{{$name}} {{ margin: #{{$sizes[$j]}}; }}
  }}
}}
"""


def sass_source(n):
    return f"""$names: a, b, c, d, e;
$sizes: 4px, 8px, 12px, 16px, 20px;
@for $i from 1 through {n} {{
  @each $name in $names {{
    .c-#{{$i}}-#{{$name}} {{ margin: nth($sizes, index($names, $name)); }}
  }}
}}
"""


def run(cmd):
    start = time.perf_counter()
    res = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if res.returncode != 0:
        raise SystemExit(f"command failed: {' '.join(cmd)}")
    return time.perf_counter() - start


def main():
    tmp = tempfile.mkdtemp(prefix="vcss-bench-")
    cases = {}
    for n in (2000, 4000):
        v = os.path.join(tmp, f"v{n}.vcss")
        s = os.path.join(tmp, f"s{n}.scss")
        with open(v, "w") as f:
            f.write(vcss_source(n))
        with open(s, "w") as f:
            f.write(sass_source(n))
        cases[f"vcss {n // 2000}x"] = [VCSS, v]
        cases[f"sass {n // 2000}x"] = [SASS, "--no-source-map", s]

    # Warm up both binaries and the page cache.
    for cmd in cases.values():
        for _ in range(3):
            run(cmd)

    results = {}
    for name, cmd in cases.items():
        samples = [run(cmd) for _ in range(7)]
        results[name] = samples
        print(
            f"{name:8s} median={statistics.median(samples) * 1000:7.1f} ms "
            f"min={min(samples) * 1000:7.1f} ms"
        )
    for lang in ("vcss", "sass"):
        ratio = statistics.median(results[f"{lang} 2x"]) / statistics.median(results[f"{lang} 1x"])
        print(f"{lang} 2x/1x ratio = {ratio:.2f}")


if __name__ == "__main__":
    main()
