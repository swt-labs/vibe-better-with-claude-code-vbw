#!/usr/bin/env bats
# R327 (docs/loop.md, Approval by delegation): the cost of one vbw loop next step on
# an approve step. The loop approves the contract on the user's behalf and answers
# the step after it; 2.1.37 worked the lifecycle decision out twice for that (once
# to see the approval was due, once after it), and R327 says the step costs at most
# 70% of that. The 2.1.37 figure is pinned here, measured with the installed 2.1.37
# kernel on the nominal Mac (an M1 Max) on 2026-12-10: vbw loop next --json on the
# planned loop of tests/loop-next-once.bats, the item already opened by an earlier
# call (a loop over two items, the first item's requirement planned and committed,
# the contract not approved), from a fresh copy of the fixture: the median of five
# runs, each divided by the bench ratio of its own moment (2790, 2805, 2702, 2618 and
# 2746 ms). The budget is 70% of it, 1922 ms. R356 (T358): the reference, its busy rule
# and the judge are the shared helper's (tests/timed-helper.bash): the jq kind in CPU
# time, each run measured beside a reference, the whole budget scaled by the ratio of
# the reference to its nominal (a fixed part of 0), a machine whose jq startup is above
# the hook limit reported busy and judged not at all. The time is CPU (user and system,
# children included): by the clock the same step read from under 1997 to 2138 ms on a
# busy Mac, pass or fail by chance. The median of three runs, each from a fresh copy of
# the fixture (the step changes the record).
# A timed file: the release run only (tools/test.sh --release), never vbw prove.

load helper
load loop-helper
load fixture-helper
load timed-helper

TIMED_KIND=jq
TIMED_UNIT=cpu

# The 2.1.37 time of the step, and R327's share of it.
BASELINE_MS=2746
BUDGET_MS=1922

# planned_loop: a loop over T1 and T2 whose milestone holds T1's requirement, planned with a check and committed.
planned_loop() {
  loop_project
  VBW_SESSION_ID=s1 "$VBW" loop start T1 T2 --no-ceiling > /dev/null
  VBW_SESSION_ID=s1 "$VBW" loop next --json > /dev/null < /dev/null
  loop_plan "$(item_req "Visitors can read a greeting")" P2
  git add -A && git commit -q -m "chore(test): planned"
}

setup_file() {
  fixture_build planned planned_loop
  timed_setup
}
setup() { fixture_copy planned; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# measure: the median CPU ms of three runs of the step, each from a fresh copy of the
# fixture, a reference beside each.
measure() {
  local t=() k
  for k in 1 2 3; do
    fixture_copy planned
    export VBW_SESSION_ID=s1
    t+=("$(timed_run "$VBW" loop next --json)")
  done
  printf '%s\n%s\n%s\n' "${t[0]}" "${t[1]}" "${t[2]}" | timed_median
}

@test "R327: vbw loop next on an approve step costs at most 70% of its 2.1.37 time of 2746 ms" {
  [ "$(next_action)" = approve ]
  judge "vbw loop next --json (an approve step)" "$BUDGET_MS" 0 measure
}
