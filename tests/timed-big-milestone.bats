#!/usr/bin/env bats
# R268 (T-big-milestone): vbw next --json on the big-milestone fixture (the field
# report's shape: 79 phases, 258 plans, 568 after-links, 47 interleaved phases,
# P1 to P40 built; tests/big-milestone-helper.bash) answers within 5 s (5000 ms)
# of CPU on a nominal machine. The figure is user plus system CPU of the command,
# the median of three runs after one warm-up run, each run measured beside a
# reference. R356 (T358): the reference, its busy rule and the judge are the
# shared helper's (tests/timed-helper.bash): the jq kind in CPU time, the budget
# scaled by the ratio of the reference beside the runs to its nominal, the whole
# 5000 ms scaled (a fixed part of 0), a machine whose jq startup is above the
# hook limit reported busy and judged not at all. The verdict line prints the
# figure, the reference and the ratio.
# A timed file: the release run only (tools/test.sh --release), never vbw prove.

load helper
load big-milestone-helper
load fixture-helper
load timed-helper

TIMED_KIND=jq
TIMED_UNIT=cpu

setup_file() {
  fixture_build big big_milestone_fixture
  timed_setup
}
setup() { fixture_copy big; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# measure: warm up once, then the median CPU ms of three runs of vbw next --json, a
# reference beside each.
measure() {
  local a b c
  cd "$PROJECT" || return 1
  "$VBW" next --json > /dev/null 2>&1 < /dev/null || true
  a=$(timed_run "$VBW" next --json)
  b=$(timed_run "$VBW" next --json)
  c=$(timed_run "$VBW" next --json)
  printf '%s\n%s\n%s\n' "$a" "$b" "$c" | timed_median
}

@test "R268: vbw next --json on the big milestone takes at most 5 s of CPU" {
  judge "vbw next --json" 5000 0 measure
}
