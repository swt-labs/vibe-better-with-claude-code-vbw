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
