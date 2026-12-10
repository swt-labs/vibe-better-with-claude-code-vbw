#!/usr/bin/env bats
# R326 (docs/proof.md, Speed): on a one-check project a vbw prove that reuses every
# result takes at most 60% of the time it took in 2.1.37. Measured in the release run
# (tests/timed-*.bats), never in vbw prove. BASELINE_MS is the mean CPU time of that
# proof with the installed 2.1.37 kernel on the nominal Mac (an M1 Max), measured
# 2026-12-09 on this same project (three runs, each divided by the bench ratio of its own
# moment: 3036, 2957 and 2965 ms; one cycle is a vbw decide, which makes the record differ so
# that the proof reuses, then the vbw prove); the budget is 60% of it (D818). It is scaled as
# tools/bench-hooks.sh scales its own: the bench's reference workload is measured first
# (its two files written by the bench, VBW_BENCH_REFERENCE_FILES), NOMINAL_MS is read
# from the bench so it is defined once, VBW_BENCH_REFERENCE_MS stands in for the measure,
# a figure over the budget but within budget x ratio passes marked slow, and a machine
# whose jq startup alone is above the hook limit is reported busy and judged not at all.
# The time is CPU (user and system, children included), which a busy machine does not stretch.

load helper

BASELINE_MS=2960
RUNS=10

setup_file() { reference; }
setup() { vbw_setup; }
teardown() { vbw_teardown; }

# cpu_n N CMD...: the mean CPU milliseconds (user and system, the command and everything it
# starts) per call over N calls, one decimal: bash's times, which a busy machine does not
# stretch the way a clock does.
cpu_n() {
  local n=$1 log="$BATS_FILE_TMPDIR/times.$$.log"
  shift
  : > "$log"
  times >> "$log"
  for _ in $(seq 1 "$n"); do "$@" > /dev/null 2>&1 < /dev/null; done
  times >> "$log"
  awk -v runs="$n" '
    function sec(s) { sub(/s$/, "", s); split(s, p, "m"); return p[1] * 60 + p[2] }
    NR % 2 == 0 { t[++k] = sec($1) + sec($2) }
    END { printf "%.1f\n", (t[2] - t[1]) * 1000 / runs }' "$log"
}

# reference: the bench's ratio for this machine, into $BATS_FILE_TMPDIR/ratio or the word busy.
reference() {
  local bench="$BATS_TEST_DIRNAME/../tools/bench-hooks.sh" dir="$BATS_FILE_TMPDIR/reference" nominal startup total measured ratio
  nominal=$(sed -n 's/^NOMINAL_MS=//p' "$bench")
  [ -n "$nominal" ] || { echo "no NOMINAL_MS in tools/bench-hooks.sh"; return 1; }
  VBW_BENCH_REFERENCE_FILES="$dir" bash "$bench" > /dev/null
  [ -f "$dir/reference.jq" ] && [ -f "$dir/reference.json" ] || { echo "the bench wrote no reference files"; return 1; }
  startup=$(cpu_n 20 jq -n empty)
  if perl -e 'exit($ARGV[0] > 20 ? 0 : 1)' -- "$startup"; then
    printf 'busy %s\n' "$startup" > "$BATS_FILE_TMPDIR/ratio"
    return 0
  fi
  total=$(cpu_n 20 jq -nc --rawfile glance /dev/null --arg root "$dir" --arg dir "$dir" --arg open 0 \
    -f "$dir/reference.jq" - "$dir/reference.json" "$PLUGIN_ROOT/hooks/end.json")
  measured=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$startup")
  [ -z "${VBW_BENCH_REFERENCE_MS:-}" ] || measured="$VBW_BENCH_REFERENCE_MS"
  ratio=$(perl -e 'printf "%.2f", $ARGV[0] / $ARGV[1]' -- "$measured" "$nominal")
  printf 'ratio %s %s %s\n' "$ratio" "$measured" "$nominal" > "$BATS_FILE_TMPDIR/ratio"
}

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

@test "R326: on a one-check project a vbw prove that reuses every result takes at most 60% of its 2.1.37 time" {
  local kind ratio measured nominal took budget scaled out
  read -r kind ratio measured nominal < "$BATS_FILE_TMPDIR/ratio"
  [ "$kind" != busy ] || skip "the machine was busy: jq startup $ratio ms of CPU, above the 20 ms hook limit"
  one_check_project
  "$VBW" decide "first decision" "measured" > /dev/null
  out=$("$VBW" prove < /dev/null 2>&1) || { echo "$out"; false; }
  [[ "$out" == *"reused"* ]] || { echo "the proof reused nothing: $out"; false; }
  took=$(cpu_n "$RUNS" reuse_proof)
  budget=$(perl -e 'printf "%.1f", $ARGV[0] * 0.6' -- "$BASELINE_MS")
  echo "reference: $measured ms per call; nominal $nominal ms; ratio $ratio"
  echo "a proof that reuses every result: $took ms (2.1.37: $BASELINE_MS ms; budget $budget ms)"
  if perl -e 'exit($ARGV[0] <= $ARGV[1] ? 0 : 1)' -- "$took" "$budget"; then return 0; fi
  scaled=$(perl -e 'printf "%.1f", $ARGV[0] * $ARGV[1]' -- "$budget" "$ratio")
  if perl -e 'exit($ARGV[0] > 1 && $ARGV[1] <= $ARGV[2] ? 0 : 1)' -- "$ratio" "$took" "$scaled"; then
    echo "slow (ratio $ratio, scaled budget $scaled ms)"
    return 0
  fi
  echo "OVER (budget $budget ms, scaled $scaled ms)"
  false
}
