#!/usr/bin/env bats
# R325 (T305; docs/proof.md, D804): a proof told to stop ends within 5 seconds of the
# signal, on the nominal Mac. TERM, INT (Ctrl+C) and HUP (a closed terminal), one check
# at a time and side by side, and a check that ignores TERM (ended with KILL after the
# grace) each end the proof, the held checks and their children, inside the bound. The
# bound is judged by the shared helper (tests/timed-helper.bash, R356): the process kind
# in wall time, a reference read just before the signal and another just after the exit,
# averaged by the judge; the fixed part of the budget (the TERM-to-KILL grace, read from
# CHECKS_STOP_GRACE in plugin/lib/checks.sh, and the polls) is never scaled, and an OVER
# is measured once more on a fresh project with its reference anew. The checks hold until
# released, far longer than the bound, so a
# proof that waited for them would be over it. A timed file: the release run only
# (tools/test.sh --release), never vbw prove. The behaviour itself is judged by
# tests/proof-stop.bats.

load helper
load timed-helper

BUDGET_MS=5000
STOP_CMD=(prove)
TIMED_KIND=process
TIMED_UNIT=wall
# The polls inside the stop: the kernel's loop sleeps 100 ms, the case's wait loop 50 ms.
POLL_MS=150

setup_file() { timed_setup; }
setup() { vbw_setup; }
teardown() {
  touch "$MARK/release" 2> /dev/null || true
  [ -z "${PROOF:-}" ] || kill -KILL "$PROOF" 2> /dev/null || true
  wait 2> /dev/null || true
  vbw_teardown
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

# stop_measure SIGNAL JOBS IGNORE: one stop on a fresh project; prints the milliseconds from
# SIGNAL to the end of STOP_CMD (a proof, vbw prove, unless a case sets it) whose checks are
# held (and ignore TERM, INT and HUP when IGNORE is set), a reference read just before the
# signal and one just after the exit. Its diagnostics go to standard error.
stop_measure() {
  local sig=$1 jobs=$2 ignore=${3:-} a b i
  rm -rf "$MARK" "$TEST_ROOT/attempt"
  mkdir -p "$MARK" "$TEST_ROOT/attempt" && cd "$TEST_ROOT/attempt" || return 1
  project >&2
  if [ "${STOP_CMD[0]}" = fix ]; then open_fix >&2; fi
  export RANLOG="$TEST_ROOT/ran.log" HOLD=1
  [ -z "$ignore" ] || export IGNORE=1
  "$VBW" config set check_jobs "$jobs" > /dev/null
  perl -e '$SIG{INT} = "DEFAULT"; exec { $ARGV[0] } @ARGV' "$VBW" "${STOP_CMD[@]}" > "$TEST_ROOT/out" 2>&1 < /dev/null &
  PROOF=$!
  for i in $(seq 1 300); do
    [ -e "$MARK/start.C2" ] && { [ "$jobs" -eq 1 ] || [ -e "$MARK/start.C3" ]; } && break
    sleep 0.1
  done
  [ -e "$MARK/start.C2" ] || { echo "the held check never started" >&2; cat "$TEST_ROOT/out" >&2; return 1; }
  timed_beside || return 1
  a=$(timed_now)
  kill "-$sig" "$PROOF"
  for i in $(seq 1 600); do kill -0 "$PROOF" 2> /dev/null || break; sleep 0.05; done
  b=$(timed_now)
  timed_beside || return 1
  if kill -0 "$PROOF" 2> /dev/null; then
    echo "the proof still runs 30 s after $sig" >&2
    kill -KILL "$PROOF" 2> /dev/null || true
    return 1
  fi
  wait "$PROOF" || true
  perl -e 'printf "%.1f\n", $ARGV[1] - $ARGV[0]' -- "$a" "$b"
}

# timed_stop SIGNAL JOBS [ignore]: the stop judged against BUDGET_MS. The fixed part is the
# polls, plus the TERM-to-KILL grace (CHECKS_STOP_GRACE tenths of a second, read from
# plugin/lib/checks.sh) when the checks ignore TERM.
timed_stop() {
  local sig=$1 jobs=$2 ignore=${3:-} grace fixed="$POLL_MS"
  grace=$(sed -n 's/^CHECKS_STOP_GRACE=//p' "$PLUGIN_ROOT/lib/checks.sh")
  [ -n "$grace" ] || { echo "no CHECKS_STOP_GRACE in plugin/lib/checks.sh"; return 1; }
  [ -z "$ignore" ] || fixed=$((grace * 100 + POLL_MS))
  export MARK="$TEST_ROOT/mark"
  judge "$sig, $jobs at a time${ignore:+, TERM ignored}: the stop" "$BUDGET_MS" "$fixed" stop_measure "$sig" "$jobs" "$ignore"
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
