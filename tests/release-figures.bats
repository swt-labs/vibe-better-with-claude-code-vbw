#!/usr/bin/env bats
# R371 (T377, D955): every release states its speed against the previous one. The maintainer's
# release run (bash tools/test.sh --release) ends with tools/release-figures.sh compare PREVIOUS
# CURRENT: for each figure (the proof's total test time, the guard's time per command, vbw next on
# the big-record twin) one line with the release's figure beside the previous release's, both read
# from files of the shape {version, yardstick_ms, figures: {proof_test_s, guard_ms, next_big_ms}}.
# The current figure is first scaled to the previous release's machine by the bench's yardstick
# (current x previous yardstick / current yardstick), so a slower machine is never reported as a
# slower release; a scaled figure more than 5% above the previous one is named slower. With no
# previous figures the comparison says so and still prints the current ones. It is a report: it
# exits 0 either way. The previous release's figures are kept in tools/release-figures.json,
# committed, and the release run writes its own figures there for the next release. L1: the
# script on fixed figure files.

load helper

setup() {
  vbw_setup
  SCRIPT="$REPO_ROOT/tools/release-figures.sh"
}
teardown() { vbw_teardown; }

# figures FILE VERSION YARDSTICK PROOF_S GUARD_MS NEXT_MS: a figure file.
figures() {
  jq -nc --arg v "$2" --argjson y "$3" --argjson p "$4" --argjson g "$5" --argjson n "$6" \
    '{version: $v, yardstick_ms: $y, figures: {proof_test_s: $p, guard_ms: $g, next_big_ms: $n}}' > "$1"
}
# line_of LABEL: the comparison's line for LABEL.
line_of() { printf '%s\n' "$output" | grep -F "$1"; }

@test "R371 release: each figure is printed beside the previous release's after scaling by the yardstick; a figure more than 5% slower is named slower, a faster one and one only slower on a slower machine are not" {
  [ -f "$SCRIPT" ] || { echo "no tools/release-figures.sh"; false; }
  # The current machine is twice as slow (yardstick 50 ms against 25): the guard's 36 ms is 18 ms
  # there (faster than 20), vbw next's 2600 ms is 1300 ms (30% slower than 1000), the proof's
  # 2000 s is 1000 s (faster than 3000).
  figures "$TEST_ROOT/prev.json" 2.1.44 25 3000 20 1000
  figures "$TEST_ROOT/cur.json" 2.1.45 50 2000 36 2600
  run bash "$SCRIPT" compare "$TEST_ROOT/prev.json" "$TEST_ROOT/cur.json"
  [ "$status" -eq 0 ] || { echo "exit $status: $output"; false; }
  local p g n
  p=$(line_of 'proof test time') || { echo "no proof test time line: $output"; false; }
  g=$(line_of 'guard per command') || { echo "no guard per command line: $output"; false; }
  n=$(line_of 'vbw next on the big record') || { echo "no vbw next line: $output"; false; }
  [[ "$p" == *2.1.44* && "$p" == *3000* ]] || { echo "the proof line does not give the previous release's figure: $p"; false; }
  [[ "$n" == *slower* ]] || { echo "vbw next, 30% slower after scaling, is not named slower: $n"; false; }
  [[ "$g" != *slower* ]] || { echo "the guard, slower only because the machine is, is named slower: $g"; false; }
  [[ "$p" != *slower* ]] || { echo "the faster proof is named slower: $p"; false; }
  # 4% slower after scaling is within the 5%.
  figures "$TEST_ROOT/cur.json" 2.1.45 25 3000 20.8 1000
  run bash "$SCRIPT" compare "$TEST_ROOT/prev.json" "$TEST_ROOT/cur.json"
  [ "$status" -eq 0 ] || { echo "exit $status: $output"; false; }
  [[ "$(line_of 'guard per command')" != *slower* ]] || { echo "4% is named slower: $output"; false; }
}

@test "R371 release: with no previous figures the comparison says so and still prints the current ones; the release run ends with it and tools/release-figures.json holds the previous release's figures" {
  [ -f "$SCRIPT" ] || { echo "no tools/release-figures.sh"; false; }
  figures "$TEST_ROOT/cur.json" 2.1.45 25 3000 20 1000
  run bash "$SCRIPT" compare "$TEST_ROOT/missing.json" "$TEST_ROOT/cur.json"
  [ "$status" -eq 0 ] || { echo "exit $status: $output"; false; }
  printf '%s\n' "$output" | grep -qiE 'no previous (release )?figures' || { echo "it does not say there are no previous figures: $output"; false; }
  [[ "$(line_of 'proof test time')" == *3000* && "$(line_of 'guard per command')" == *20* && "$(line_of 'vbw next on the big record')" == *1000* ]] \
    || { echo "the current figures are not printed: $output"; false; }
  grep -qF 'release-figures.sh' "$REPO_ROOT/tools/test.sh" || { echo "tools/test.sh --release does not run the comparison"; false; }
  grep -qF 'release-figures.json' "$REPO_ROOT/tools/test.sh" || { echo "tools/test.sh --release does not keep its figures in tools/release-figures.json"; false; }
  jq -e '(.version | test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) and (.yardstick_ms | type == "number" and . > 0)
    and all(.figures | (.proof_test_s, .guard_ms, .next_big_ms); type == "number" and . > 0)' "$REPO_ROOT/tools/release-figures.json" > /dev/null \
    || { echo "tools/release-figures.json does not hold a release's figures"; cat "$REPO_ROOT/tools/release-figures.json" 2> /dev/null; false; }
}

# R374 (T382, D955, D973): the proof-time figure is measured on a basis the machine's load
# cannot swing, and the comparison says which. A release's file may hold, beside its figures,
# proof_basis: {id, label, seconds, missing}: the basis, the words printed beside the figure,
# the proof time on that basis and the number of units with no figure on it. The comparison
# prints "proof test time (LABEL)" with that figure, compared like for like (scaled by the
# yardstick, more than 5% slower named slower) when the previous release has the same basis,
# and "new basis, no like-for-like previous figure" when it has another or none (2.1.45 was
# measured in wall seconds); the wall figure ("proof test time, wall clock (s)") is still
# compared with the previous one. A figure with units missing says it is incomplete.
# basis_figures FILE VERSION YARDSTICK PROOF_S BASIS_ID BASIS_S MISSING: a figure file on a basis.
basis_figures() {
  jq -nc --arg v "$2" --argjson y "$3" --argjson p "$4" --arg id "$5" --argjson b "$6" --argjson m "$7" \
    '{version: $v, yardstick_ms: $y, figures: {proof_test_s: $p, guard_ms: 20, next_big_ms: 1000},
      proof_basis: {id: $id, label: "the test basis, summed", seconds: $b, missing: $m}}' > "$1"
}

@test "R374 release: the proof-time figure is printed with its basis beside it and compared like for like with a previous release on the same basis, 5% slower after scaling named slower" {
  local b
  basis_figures "$TEST_ROOT/prev.json" 2.1.46 25 3000 cpu 1000 0
  basis_figures "$TEST_ROOT/cur.json" 2.1.47 25 3000 cpu 1100 0
  run bash "$SCRIPT" compare "$TEST_ROOT/prev.json" "$TEST_ROOT/cur.json"
  [ "$status" -eq 0 ] || { echo "exit $status: $output"; false; }
  b=$(line_of 'proof test time (the test basis, summed)') || { echo "no line with the basis beside the figure: $output"; false; }
  [[ "$b" == *1100* && "$b" == *1000* && "$b" == *2.1.46* && "$b" == *slower* ]] || { echo "10% slower on the same basis is not named slower: $b"; false; }
  line_of 'proof test time, wall clock' > /dev/null || { echo "no wall line: $output"; false; }
  # 4% slower is within the 5%; twice the figure on a machine twice as slow is the same.
  basis_figures "$TEST_ROOT/cur.json" 2.1.47 25 3000 cpu 1040 0
  run bash "$SCRIPT" compare "$TEST_ROOT/prev.json" "$TEST_ROOT/cur.json"
  [[ "$(line_of 'proof test time (the test basis')" != *slower* ]] || { echo "4% is named slower: $output"; false; }
  basis_figures "$TEST_ROOT/cur.json" 2.1.47 50 3000 cpu 2080 0
  run bash "$SCRIPT" compare "$TEST_ROOT/prev.json" "$TEST_ROOT/cur.json"
  [[ "$(line_of 'proof test time (the test basis')" != *slower* ]] || { echo "a slower machine is named a slower release: $output"; false; }
}

@test "R374 release: against a previous release on another basis or on none, the figure reads 'new basis, no like-for-like previous figure' and the wall figure is still compared" {
  local b w prev
  figures "$TEST_ROOT/none.json" 2.1.45 25 3000 20 1000
  basis_figures "$TEST_ROOT/other.json" 2.1.46 25 3000 wallyard 900 0
  basis_figures "$TEST_ROOT/cur.json" 2.1.47 25 3600 cpu 1200 0
  for prev in none other; do
    run bash "$SCRIPT" compare "$TEST_ROOT/$prev.json" "$TEST_ROOT/cur.json"
    [ "$status" -eq 0 ] || { echo "exit $status: $output"; false; }
    b=$(line_of 'proof test time (the test basis, summed)') || { echo "no line with the basis beside the figure ($prev): $output"; false; }
    [[ "$b" == *1200* && "$b" == *"new basis, no like-for-like previous figure"* ]] || { echo "$prev: $b"; false; }
    [[ "$b" != *slower* && "$b" != *%* ]] || { echo "$prev: a figure on another basis is compared: $b"; false; }
    w=$(line_of 'proof test time, wall clock') || { echo "no wall line ($prev): $output"; false; }
    [[ "$w" == *3600* && "$w" == *3000* && "$w" == *slower* ]] || { echo "$prev: the wall figure, 20% slower, is not compared: $w"; false; }
  done
}

@test "R374 release: a figure some units have no value for says it is incomplete, with the number of those units" {
  basis_figures "$TEST_ROOT/prev.json" 2.1.46 25 3000 cpu 1000 0
  basis_figures "$TEST_ROOT/cur.json" 2.1.47 25 3000 cpu 990 12
  run bash "$SCRIPT" compare "$TEST_ROOT/prev.json" "$TEST_ROOT/cur.json"
  [ "$status" -eq 0 ] || { echo "exit $status: $output"; false; }
  [[ "$(line_of 'proof test time (the test basis')" == *incomplete* && "$(line_of 'proof test time (the test basis')" == *12* ]] || { echo "$output"; false; }
  run bash "$SCRIPT" compare "$TEST_ROOT/missing.json" "$TEST_ROOT/cur.json"
  [ "$status" -eq 0 ] && [[ "$output" == *"the test basis, summed"* && "$output" == *incomplete* ]] || { echo "with no previous figures: $output"; false; }
}

@test "R374 release: the release run takes the figure from unittime_basis_total and writes its basis beside the figures in tools/release-figures.json" {
  # The code, not the header's words: a comment naming the function or the key is no use of it.
  local code
  code=$(grep -v '^[[:space:]]*#' "$REPO_ROOT/tools/test.sh")
  grep -qF 'unittime_basis_total' <<< "$code" || { echo "tools/test.sh --release does not take the figure from unittime_basis_total"; false; }
  grep -qF 'proof_basis:' <<< "$code" || { echo "tools/test.sh --release does not write proof_basis"; false; }
}

@test "R374 docs: docs/proof.md says how the proof-time figure is measured and why it is not wall time" {
  grep -qiE 'proof-time figure' "$REPO_ROOT/docs/proof.md" || { echo "docs/proof.md does not describe the proof-time figure"; false; }
  grep -qiE 'not wall time|not the wall' "$REPO_ROOT/docs/proof.md" || { echo "docs/proof.md does not say why the figure is not wall time"; false; }
}
