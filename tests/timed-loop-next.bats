#!/usr/bin/env bats
# R327 (docs/loop.md, Approval by delegation): the cost of one vbw loop next step on
# an approve step. The loop approves the contract on the user's behalf and answers
# the step after it; 2.1.37 worked the lifecycle decision out twice for that (once
# to see the approval was due, once after it), and R327 says the step costs at most
# 70% of that. The 2.1.37 figure is pinned here, measured with the installed 2.1.37
# kernel on the nominal Mac: vbw loop next --json on the planned loop of
# tests/loop-next-once.bats, the item already opened by an earlier call (a loop over two items, the first item's requirement
# planned and committed, the contract not approved), the median of five runs from
# a fresh copy of the fixture, 2853 ms by the wall clock. The budget is 70% of it,
# 1997 ms, scaled as tools/bench-hooks.sh scales its own: the bench's reference
# workload is measured here first (VBW_BENCH_REFERENCE_FILES, NOMINAL_MS read from
# the bench, VBW_BENCH_REFERENCE_MS standing in for the measure), a run over its
# budget but within budget x ratio passes marked slow, and a machine whose jq
# startup alone is above the hook limit is reported busy and judged not at all.
# Wall time (the kernel waits on git and jq), the median of three runs, each from
# a fresh copy of the fixture (the step changes the record).
# A timed file: the release run only (tools/test.sh --release), never vbw prove.

load helper
load loop-helper
load fixture-helper

# The 2.1.37 time of the step, and R327's share of it.
BASELINE_MS=2853
BUDGET_MS=1997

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
  reference
}
setup() { fixture_copy planned; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

now_ms() { perl -MTime::HiRes=time -e 'printf "%.0f\n", time * 1000'; }

# wall CMD...: the wall milliseconds of one run of CMD (stdout and stderr dropped).
wall() {
  local a b
  a=$(now_ms)
  "$@" > /dev/null 2>&1 < /dev/null
  b=$(now_ms)
  echo $((b - a))
}

# median A B C: the middle value of three integers.
median() { printf '%s\n%s\n%s\n' "$1" "$2" "$3" | sort -n | sed -n 2p; }

# reference: the bench's ratio for this machine, into $BATS_FILE_TMPDIR/ratio
# (RATIO and SLOW as the bench defines them) or the word busy. The reference
# workload is one jq call of the guard's shape over the bench's own program and
# document, as the bench measures it; here by the clock, which only ever reads
# slower than the bench's CPU figure, so a busy machine scales the budgets up.
reference() {
  local bench="$BATS_TEST_DIRNAME/../tools/bench-hooks.sh" dir="$BATS_FILE_TMPDIR/reference" nominal startup total n measured ratio
  nominal=$(sed -n 's/^NOMINAL_MS=//p' "$bench")
  [ -n "$nominal" ] || { echo "no NOMINAL_MS in tools/bench-hooks.sh"; return 1; }
  VBW_BENCH_REFERENCE_FILES="$dir" bash "$bench" > /dev/null
  [ -f "$dir/reference.jq" ] && [ -f "$dir/reference.json" ] || { echo "the bench wrote no reference files"; return 1; }
  startup=$(wall_n 20 jq -n empty)
  if perl -e 'exit($ARGV[0] > 20 ? 0 : 1)' -- "$startup"; then
    printf 'busy %s\n' "$startup" > "$BATS_FILE_TMPDIR/ratio"
    return 0
  fi
  total=$(wall_n 20 jq -nc --rawfile glance /dev/null --arg root "$dir" --arg dir "$dir" --arg open 0 \
    -f "$dir/reference.jq" - "$dir/reference.json" "$PLUGIN_ROOT/hooks/end.json")
  measured=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$startup")
  [ -z "${VBW_BENCH_REFERENCE_MS:-}" ] || measured="$VBW_BENCH_REFERENCE_MS"
  ratio=$(perl -e 'printf "%.2f", $ARGV[0] / $ARGV[1]' -- "$measured" "$nominal")
  printf 'ratio %s %s %s\n' "$ratio" "$measured" "$nominal" > "$BATS_FILE_TMPDIR/ratio"
}

# wall_n N CMD...: the mean wall milliseconds per call over N calls, one decimal.
wall_n() {
  local n=$1 a b
  shift
  a=$(now_ms)
  for _ in $(seq 1 "$n"); do "$@" > /dev/null 2>&1 < /dev/null; done
  b=$(now_ms)
  perl -e 'printf "%.1f\n", ($ARGV[0] - $ARGV[1]) / $ARGV[2]' -- "$b" "$a" "$n"
}

# judge LABEL MS BUDGET: pass within the budget; above it, pass marked slow when
# the ratio is above 1 and MS is within budget x ratio; else fail with OVER.
judge() {
  local kind ratio measured nominal scaled
  read -r kind ratio measured nominal < "$BATS_FILE_TMPDIR/ratio"
  [ "$kind" != busy ] || skip "the machine was busy: jq startup $ratio ms by the clock, above the 20 ms hook limit"
  echo "reference: $measured ms per call; nominal $nominal ms; ratio $ratio"
  if perl -e 'exit($ARGV[0] <= $ARGV[1] ? 0 : 1)' -- "$2" "$3"; then
    echo "$1: $2 ms (budget $3 ms)"
    return 0
  fi
  scaled=$(perl -e 'printf "%.1f", $ARGV[0] * $ARGV[1]' -- "$3" "$ratio")
  if perl -e 'exit($ARGV[0] > 1 && $ARGV[1] <= $ARGV[2] ? 0 : 1)' -- "$ratio" "$2" "$scaled"; then
    echo "$1: $2 ms: slow (ratio $ratio, scaled budget $scaled ms)"
    return 0
  fi
  echo "$1: $2 ms: OVER (budget $3 ms, scaled $scaled ms)"
  return 1
}

@test "R327: vbw loop next on an approve step costs at most 70% of its 2.1.37 time of 2853 ms" {
  local t=() k
  [ "$(next_action)" = approve ]
  for k in 1 2 3; do
    fixture_copy planned
    export VBW_SESSION_ID=s1
    t+=("$(wall "$VBW" loop next --json)")
  done
  judge "vbw loop next --json (an approve step)" "$(median "${t[0]}" "${t[1]}" "${t[2]}")" "$BUDGET_MS"
}
