#!/usr/bin/env bash
# Measure peak RSS for check and fmt on generated flat files.
# Usage: bench/rss.sh [path-to-vcss]
set -euo pipefail

bin="${1:-./vcss}"
if [[ ! -x "$bin" ]]; then
	echo "rss: $bin is not executable" >&2
	exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

for rules in 1000 5000 20000; do
	file="$tmp/flat-$rules.vcss"
	: >"$file"
	for ((i = 0; i < rules; i++)); do
		printf '.r%s { color: red; width: %spx; }\n' "$i" "$i" >>"$file"
	done
	echo "file: $rules rules, $(wc -c <"$file" | tr -d ' ') bytes"
	for mode in check fmt; do
		if [[ "$mode" == check ]]; then
			args=(--check "$file")
		else
			args=(fmt "$file")
		fi
		if [[ "$(uname -s)" == Darwin ]]; then
			/usr/bin/time -l "$bin" "${args[@]}" >/dev/null 2>"$tmp/time"
			rss="$(awk '/maximum resident set size/ {printf "%.1f", $1 / 1048576; exit}' "$tmp/time")"
		else
			/usr/bin/time -v "$bin" "${args[@]}" >/dev/null 2>"$tmp/time"
			rss="$(awk '/Maximum resident set size/ {printf "%.1f", $6 / 1024; exit}' "$tmp/time")"
		fi
		echo "  $mode: ${rss} MB"
	done
done
