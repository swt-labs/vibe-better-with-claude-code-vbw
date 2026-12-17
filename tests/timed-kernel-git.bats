#!/usr/bin/env bats
# R326 (docs/proof.md, Speed): on a one-check project a vbw prove that reuses every
# result takes at most 60% of the time it took in 2.1.37. Measured in the release run
# (tests/timed-*.bats), never in vbw prove. BASELINE_MS is the mean CPU time of that
# proof with the installed 2.1.37 kernel on the nominal Mac (an M1 Max), measured
# 2026-12-09 on this same project (three runs, each divided by the bench ratio of its own
# moment: 3036, 2957 and 2965 ms; one cycle is a vbw decide, which makes the record differ so
# that the proof reuses, then the vbw prove); the budget is 60% of it (D818). It is judged
# by the shared judge of tests/timed-helper.bash (R356, R361): the split kind (a proof is
# the shell's own work and its child processes, which the kernel reports itself in VBW_TIMES_FILE) in CPU time,
# which a busy machine does not stretch; each of the RUNS cycles is measured beside a
# reference, the figure is the mean of the cycles and the whole budget scales with the
# reference's ratio to its nominal.

load helper
load timed-helper

BASELINE_MS=2960
RUNS=10

setup_file() { timed_setup; }
setup() {
  TIMED_KIND=split
  TIMED_UNIT=cpu
  vbw_setup
}
teardown() { vbw_teardown; }

# one_check_project: one requirement, one check, proved once: the next proofs reuse it.
one_check_project() {
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'paid\n' > src/pay.txt
  printf 'grep -qx paid src/pay.txt\n' > tests/c1.sh
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt"], after: [], role: "dev", tasks: ["pay"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]}],
    rules: [{req: "R1", text: "paying works", check: "C1"}]}' | "$VBW" apply > /dev/null
  jq '.plans[0].status = "done"' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
  "$VBW" prove > /dev/null || { echo "the first proof failed"; return 1; }
}

# reuse_proof: a decision changes the record (a proof of the same record and code runs again on purpose), so the next proof reuses every result.
reuse_proof() {
  "$VBW" decide "decision $RANDOM" "measured" &&
    "$VBW" prove
}

# reuse_cycles: RUNS cycles of reuse_proof, each beside both references; prints the mean of
# the cycles' "SHELL CHILDREN" last: the CPU ms the kernel's own vbw processes took in their
# own shell and in their child processes (VBW_TIMES_FILE, written as each vbw exits).
reuse_cycles() {
  local i cycle shell=0 children=0 times="$BATS_TEST_TMPDIR/vbw.times"
  for ((i = 0; i < RUNS; i++)); do
    : > "$times"
    VBW_TIMES_FILE="$times" reuse_proof > /dev/null 2>&1 < /dev/null || { echo "a cycle failed"; return 1; }
    timed_beside || return 1
    cycle=$(timed_times_sum "$times")
    shell=$(perl -e 'printf "%.1f", $ARGV[0] + $ARGV[1]' -- "$shell" "${cycle% *}")
    children=$(perl -e 'printf "%.1f", $ARGV[0] + $ARGV[1]' -- "$children" "${cycle#* }")
  done
  perl -e 'printf "%.1f %.1f\n", $ARGV[0] / $ARGV[2], $ARGV[1] / $ARGV[2]' -- "$shell" "$children" "$RUNS"
}

@test "R326: on a one-check project a vbw prove that reuses every result takes at most 60% of its 2.1.37 time" {
  local budget out
  one_check_project
  "$VBW" decide "first decision" "measured" > /dev/null
  out=$("$VBW" prove < /dev/null 2>&1) || { echo "$out"; false; }
  [[ "$out" == *"reused"* ]] || { echo "the proof reuses nothing: $out"; false; }
  budget=$(perl -e 'printf "%.1f", $ARGV[0] * 0.6' -- "$BASELINE_MS")
  judge "a proof that reuses every result (2.1.37: $BASELINE_MS ms)" "$budget" 0 reuse_cycles
}
