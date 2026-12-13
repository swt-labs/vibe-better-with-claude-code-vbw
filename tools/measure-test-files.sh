#!/usr/bin/env bash
# Runs each named bats file alone under macOS /bin/bash 3.2 and records its seconds and result.
# Usage: tools/measure-test-files.sh [--phase before|after] FILE...
# Writes tools/probes/test-file-times.json: {system, bash, files: {FILE: {before, after, status}}}.
# Each file runs the way the suite runs it (tools/test.sh): bats --jobs half the cores with GNU parallel, one job without; the jobs are recorded.
# Nothing else should run on the machine while it measures.
set -euo pipefail

phase=after
if [ "${1:-}" = "--phase" ]; then
  phase=${2:-}
  shift 2 || true
fi
case "$phase" in before | after) ;; *) echo "measure-test-files: --phase is before or after" >&2; exit 2 ;; esac
[ "$#" -gt 0 ] || { echo "usage: measure-test-files.sh [--phase before|after] FILE..." >&2; exit 2; }
[ -x /bin/bash ] || { echo "measure-test-files: no /bin/bash" >&2; exit 2; }

system=$(uname -sr)
bashv=$(/bin/bash -c 'echo "$BASH_VERSION"')
case "$system" in Darwin*) ;; *) echo "measure-test-files: not macOS: $system" >&2; exit 2 ;; esac
case "$bashv" in 3.2*) ;; *) echo "measure-test-files: /bin/bash is $bashv, not 3.2" >&2; exit 2 ;; esac

[ -f tools/measure-test-files.sh ] || { echo "measure-test-files: run it from the project root" >&2; exit 2; }
mkdir -p tools/probes .vbw/runtime/scratch
[ -f tools/probes/test-file-times.json ] || printf '{"system":"","bash":"","files":{}}\n' > tools/probes/test-file-times.json

jobs=1
if command -v parallel > /dev/null 2>&1; then
  jobs=$(($(getconf _NPROCESSORS_ONLN 2> /dev/null || echo 4) / 2))
  [ "$jobs" -ge 1 ] || jobs=1
fi

for f in "$@"; do
  [ -f "$f" ] || { echo "measure-test-files: no file $f" >&2; exit 2; }
  start=$(date +%s)
  if PATH="/bin:$PATH" bats --jobs "$jobs" "$f" > /dev/null 2>&1; then status=pass; else status=fail; fi
  secs=$(($(date +%s) - start))
  echo "$f: $secs s $status"
  jq --arg f "$f" --arg ph "$phase" --argjson s "$secs" --arg st "$status" --arg sys "$system" --arg b "$bashv" --argjson j "$jobs" \
    '.system = $sys | .bash = $b | .jobs = $j | .files[$f] = ((.files[$f] // {}) | .[$ph] = $s | .status = $st | (if $ph == "before" then .after = (.after // null) else . end))' \
    tools/probes/test-file-times.json > .vbw/runtime/scratch/times.tmp
  cat .vbw/runtime/scratch/times.tmp > tools/probes/test-file-times.json
done
