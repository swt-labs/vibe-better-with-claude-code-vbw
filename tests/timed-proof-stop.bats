#!/usr/bin/env bats
# R325 (T305; docs/proof.md, D804): a proof told to stop ends within 5 seconds of the
# signal, on the nominal Mac. TERM, INT (Ctrl+C) and HUP (a closed terminal), one check
# at a time and side by side, and a check that ignores TERM (ended with KILL after the
# grace) each end the proof, the held checks and their children, inside the bound. The
# bound is scaled as tools/bench-hooks.sh scales its own: the bench's reference workload
# is measured first (its two files written by the bench, VBW_BENCH_REFERENCE_FILES),
# NOMINAL_MS is read from the bench so it is defined once, VBW_BENCH_REFERENCE_MS stands
# in for the measure, a case over its budget but within budget x ratio passes marked
# slow, and a machine whose jq startup alone is above the hook limit is reported busy
# and judged not at all. The checks hold until released, far longer than the bound, so a
# proof that waited for them would be over it. A timed file: the release run only
# (tools/test.sh --release), never vbw prove. The behaviour itself is judged by
# tests/proof-stop.bats.

load helper

BUDGET_MS=5000
STOP_CMD=(prove)

setup_file() { reference; }
setup() { vbw_setup; }
teardown() {
  touch "$MARK/release" 2> /dev/null || true
  [ -z "${PROOF:-}" ] || kill -KILL "$PROOF" 2> /dev/null || true
  wait 2> /dev/null || true
  vbw_teardown
}

now_ms() { perl -MTime::HiRes=time -e 'printf "%.0f\n", time * 1000'; }

# wall_n N CMD...: the mean wall milliseconds per call over N calls, one decimal.
wall_n() {
  local n=$1 a b
  shift
  a=$(now_ms)
  for _ in $(seq 1 "$n"); do "$@" > /dev/null 2>&1 < /dev/null; done
  b=$(now_ms)
  perl -e 'printf "%.1f\n", ($ARGV[0] - $ARGV[1]) / $ARGV[2]' -- "$b" "$a" "$n"
}

# reference: the bench's ratio for this machine, into $BATS_FILE_TMPDIR/ratio or the word busy.
reference() {
  local bench="$BATS_TEST_DIRNAME/../tools/bench-hooks.sh" dir="$BATS_FILE_TMPDIR/reference" nominal startup total measured ratio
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

# project: C1 quick, C2 and C3 held until MARK/release while HOLD is set.
project() {
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'paid\n' > src/pay.txt
  printf 'echo C1 >> "$RANLOG"\ngrep -q . src/pay.txt\n' > tests/quick.sh
  cat > tests/hold.sh << 'SH'
grep -q . src/pay.txt
[ -n "${HOLD:-}" ] || exit 0
[ -z "${IGNORE:-}" ] || trap '' TERM INT HUP
sleep 1000 &
: > "$MARK/start.$1"
while [ ! -e "$MARK/release" ]; do sleep 0.1; done
SH
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer can refund\n- R3 [auto] A customer can cancel\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq '.checks = [{id:"C1", req:"R1", run:["sh","tests/quick.sh"], files:["tests/quick.sh"]},
      {id:"C2", req:"R2", run:["sh","tests/hold.sh","C2"], files:["tests/hold.sh"], timeout: 60},
      {id:"C3", req:"R3", run:["sh","tests/hold.sh","C3"], files:["tests/hold.sh"], timeout: 60}]
    | .commands = {}
    | .phases = [{id:"P1", title:"Shop", reqs:["R1","R2","R3"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Shop", reqs:["R1","R2","R3"], files:["src/pay.txt"], after:[], status:"done"}]
    | del(.requirements[]?.rules)
    | if has("protected") then .protected = ([.checks[]?.files // [] | .[]] | unique) | .schema = ([.schema, 4] | max) else . end' .vbw/record.json > "$TEST_ROOT/edit.json" \
    && cp "$TEST_ROOT/edit.json" .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  "$VBW" prove > /dev/null || { echo "the first proof failed"; return 1; }
  printf 'paid again\n' > src/pay.txt
  git add -A && git commit -q -m "feat(shop): again"
}

# timed_stop SIGNAL JOBS [ignore]: the milliseconds from SIGNAL to the end of STOP_CMD (a proof, vbw prove, unless a case sets it) whose
# checks are held (and ignore TERM, INT and HUP with "ignore"), judged against the bound.
timed_stop() {
  local sig=$1 jobs=$2 ignore=${3:-} kind ratio measured nominal a b took scaled i
  read -r kind ratio measured nominal < "$BATS_FILE_TMPDIR/ratio"
  [ "$kind" != busy ] || skip "the machine was busy: jq startup $ratio ms by the clock, above the 20 ms hook limit"
  project
  if [ "${STOP_CMD[0]}" = fix ]; then open_fix; fi
  export MARK="$TEST_ROOT/mark" RANLOG="$TEST_ROOT/ran.log" HOLD=1
  [ -z "$ignore" ] || export IGNORE=1
  mkdir -p "$MARK"
  "$VBW" config set check_jobs "$jobs" > /dev/null
  perl -e '$SIG{INT} = "DEFAULT"; exec { $ARGV[0] } @ARGV' "$VBW" "${STOP_CMD[@]}" > "$TEST_ROOT/out" 2>&1 < /dev/null &
  PROOF=$!
  for i in $(seq 1 300); do
    [ -e "$MARK/start.C2" ] && { [ "$jobs" -eq 1 ] || [ -e "$MARK/start.C3" ]; } && break
    sleep 0.1
  done
  [ -e "$MARK/start.C2" ] || { echo "the held check never started"; cat "$TEST_ROOT/out"; false; }
  a=$(now_ms)
  kill "-$sig" "$PROOF"
  for i in $(seq 1 600); do kill -0 "$PROOF" 2> /dev/null || break; sleep 0.05; done
  b=$(now_ms)
  took=$((b - a))
  kill -0 "$PROOF" 2> /dev/null && { echo "the proof still runs 30 s after $sig"; false; }
  wait "$PROOF" || true
  PROOF=
  echo "reference: $measured ms per call; nominal $nominal ms; ratio $ratio"
  echo "$sig, $jobs at a time${ignore:+, TERM ignored}: the proof ended $took ms after the signal (budget $BUDGET_MS ms)"
  if [ "$took" -le "$BUDGET_MS" ]; then return 0; fi
  scaled=$(perl -e 'printf "%.1f", $ARGV[0] * $ARGV[1]' -- "$BUDGET_MS" "$ratio")
  if perl -e 'exit($ARGV[0] > 1 && $ARGV[1] <= $ARGV[2] ? 0 : 1)' -- "$ratio" "$took" "$scaled"; then
    echo "slow (ratio $ratio, scaled budget $scaled ms)"
    return 0
  fi
  echo "OVER (budget $BUDGET_MS ms, scaled $scaled ms)"
  false
}

@test "R325: TERM ends a proof within 5 s, one check at a time" { timed_stop TERM 1; }
@test "R325: TERM ends a proof within 5 s, checks side by side" { timed_stop TERM 2; }
@test "R325: INT ends a proof within 5 s, one check at a time" { timed_stop INT 1; }
@test "R325: INT ends a proof within 5 s, checks side by side" { timed_stop INT 2; }
@test "R325: HUP ends a proof within 5 s, one check at a time" { timed_stop HUP 1; }
@test "R325: HUP ends a proof within 5 s, checks side by side" { timed_stop HUP 2; }
@test "R325: a check that ignores TERM is ended with KILL, and the proof still ends within 5 s" { timed_stop TERM 2 ignore; }

# open_fix: a fix F1 of R2 is open (vbw fix done re-runs the checks of the finished requirements).
open_fix() {
  jq '.fixes = [{id: "F1", req: "R2", attempts: 0, status: "open", note: "x"}]' .vbw/record.json > "$TEST_ROOT/r.json"
  cp "$TEST_ROOT/r.json" .vbw/record.json
  vbw_consent_contract
  git add .vbw/record.json && git commit -q -m "chore(vbw): fix"
}

# R334 (T351, F543): vbw check and vbw fix done end as fast as vbw prove does.
@test "R334: TERM ends vbw check within 5 s" { STOP_CMD=(check); timed_stop TERM 1; }
@test "R334: INT ends vbw check within 5 s" { STOP_CMD=(check); timed_stop INT 1; }
@test "R334: HUP ends vbw check within 5 s" { STOP_CMD=(check); timed_stop HUP 1; }
@test "R334: a check that ignores TERM is ended with KILL, and vbw check still ends within 5 s" { STOP_CMD=(check); timed_stop TERM 2 ignore; }
@test "R334: TERM ends vbw fix done within 5 s" { STOP_CMD=(fix done F1); timed_stop TERM 1; }
@test "R334: INT ends vbw fix done within 5 s" { STOP_CMD=(fix done F1); timed_stop INT 1; }
@test "R334: HUP ends vbw fix done within 5 s" { STOP_CMD=(fix done F1); timed_stop HUP 1; }
@test "R334: a check that ignores TERM is ended with KILL, and vbw fix done still ends within 5 s" { STOP_CMD=(fix done F1); timed_stop TERM 2 ignore; }
