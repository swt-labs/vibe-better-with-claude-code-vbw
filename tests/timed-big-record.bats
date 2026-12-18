#!/usr/bin/env bats
# R249 (T229): kernel latency on the R149 large twin (a record over 2 MB,
# tests/big-record-helper.bash): vbw next --json, vbw status, vbw show roadmap and
# vbw triage --json each finish within 1.5 s, vbw todo add within 2.5 s. Budgets
# are the documented meaning on a nominal machine, judged by the shared judge of
# tests/timed-helper.bash (R356): each case against a reference measured beside its
# runs, scaled by the ratio of that reference to its nominal. R249's cases are the jq
# kind (the kernel's work there is mostly jq); R329's, below, the process kind (mostly
# process starts and git calls). Wall time, the median of three runs after one warm-up
# run that leaves the record's validation digest.
# A timed file: the release run only (tools/test.sh --release), never vbw prove.

load helper
load timed-helper
load big-record-helper
load big-record-plans
load fixture-helper

setup_file() {
  fixture_build twins twin_fixture
  fixture_build plans plans_twin_fixture
  timed_setup
}
setup() {
  TIMED_KIND=jq
  TIMED_UNIT=wall
  twin_copy twins
}
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# measure CMD...: warm up once in the large twin, then three runs, each beside a reference;
# prints the median of the three runs' ms last.
measure() {
  local a b c
  cd "$BIG" || return 1
  "$VBW" "$@" > /dev/null 2>&1 < /dev/null || true
  a=$(timed_run "$VBW" "$@") && b=$(timed_run "$VBW" "$@") && c=$(timed_run "$VBW" "$@") || return 1
  printf '%s\n%s\n%s\n' "$a" "$b" "$c" | timed_median
}

# timed BUDGET CMD...: the case in the large twin, judged by the shared judge; the whole
# budget scales with the reference (no part of it is fixed).
timed() {
  local budget=$1
  shift
  judge "vbw $*" "$budget" 0 measure "$@"
}

@test "R249: vbw next --json on the large twin finishes within 1.5 s" {
  timed 1500 next --json
}

@test "R249: vbw status on the large twin finishes within 1.5 s" {
  timed 1500 status
}

@test "R249: vbw show roadmap on the large twin finishes within 1.5 s" {
  timed 1500 show roadmap
}

@test "R249: vbw triage --json on the large twin finishes within 1.5 s" {
  timed 1500 triage --json
}

@test "R249: vbw todo add on the large twin finishes within 2.5 s" {
  timed 2500 todo add "one more idea"
}

# R329 (T242): the same budget for vbw next --json on the plans-heavy twin
# (tests/big-record-plans.bash: at least 300 requirements, 750 checks and 750 plans,
# the shape of VBW's own record) in the contract, approve and prove steps.

# plans_timed STEP: the plans-heavy twin in the state of vbw next's STEP, which must
# answer that step (the case times the step it names; the replan state is the approve
# step with its note), then vbw next --json timed within 1.5 s as the R149 cases are.
plans_timed() {
  twin_copy plans
  plans_at "$1"
  cd "$PLANS" || return 1
  "$VBW" next --json < /dev/null | jq -e --arg a "$1" '.action == ($a | if . == "replan" then "approve" else . end)' > /dev/null \
    || { echo "vbw next --json did not answer the $1 step"; return 1; }
  TIMED_KIND=process
  BIG="$PLANS" timed 1500 next --json
  split_line "$1"
}

# split_line STEP: the kernel's own time split of one vbw next --json on the plans-heavy twin
# (R361, VBW_TIMES_FILE: the shell's own CPU and its child processes', the mean of three runs),
# written to the log beside the case's verdict line, so the pull request's CI log carries the
# runner's split (R367, T376).
split_line() {
  local times="$BATS_TEST_TMPDIR/vbw.split" i shell=0 children=0 cycle
  for i in 1 2 3; do
    : > "$times"
    (cd "$PLANS" && VBW_TIMES_FILE="$times" "$VBW" next --json > /dev/null 2>&1 < /dev/null) || true
    cycle=$(timed_times_sum "$times")
    shell=$(perl -e 'printf "%.1f", $ARGV[0] + $ARGV[1]' -- "$shell" "${cycle% *}")
    children=$(perl -e 'printf "%.1f", $ARGV[0] + $ARGV[1]' -- "$children" "${cycle#* }")
  done
  perl -e 'printf "kernel split of vbw next --json (%s step): shell %.1f ms, children %.1f ms (CPU, mean of 3)\n", $ARGV[0], $ARGV[1] / 3, $ARGV[2] / 3' -- "$1" "$shell" "$children" >&3
}

@test "R329: vbw next --json on the plans-heavy twin answers the contract step within 1.5 s" {
  plans_timed contract
}

@test "R329: vbw next --json on the plans-heavy twin answers the approve step within 1.5 s" {
  plans_timed approve
}

@test "R329: vbw next --json on the plans-heavy twin answers the approve step with its replan note within 1.5 s" {
  plans_timed replan
}

@test "R329: vbw next --json on the plans-heavy twin answers the prove step within 1.5 s" {
  plans_timed prove
}
