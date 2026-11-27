#!/bin/sh
# Generate a large .vcss file for manual benchmarking.
# usage: bench/gen.sh [out] [blocks]
set -eu
out="${1:-bench/large.vcss}"
count="${2:-2000}"
{
  echo '$names: [a, b, c, d, e];'
  echo '$sizes: [4px, 8px, 12px, 16px, 20px];'
  i=0
  while [ "$i" -lt "$count" ]; do
    echo "@each \$j, \$n in \$names { .c-${i}-#{\$n} { margin: #{\$sizes[\$j]}; } }"
    i=$((i + 1))
  done
} > "$out"
echo "wrote $out"
