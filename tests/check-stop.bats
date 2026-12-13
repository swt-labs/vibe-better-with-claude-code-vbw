#!/usr/bin/env bats
# R334 (T351, F543; docs/proof.md, Stopping a proof): vbw check and vbw fix done stop
# when told to, as vbw prove does (R325, D804). TERM, INT (Ctrl+C) or HUP (a closed
# terminal) ends the checks the command started itself, each in a process group of its
# own: TERM to each group, then KILL after a short grace for a check that ignores TERM.
# The command exits within seconds with 143, 130 or 129. A program VBW did not start (a
# sibling of the command) is never signalled. What finished is kept where it is kept
# today: vbw check's kept output of a failed check, vbw fix done's runs in runs.json,
# vbw check --main's red-first rows; the stopped check is recorded as not run. vbw fix
# done never closes a finding it was stopped in, and the record is valid and committed
# or untouched. The command gives back its slots, its gate places, its proof copies and
# the record lock, so the next vbw check starts normally.
# Every wait here is on a condition with a deadline (10 s) far below the held check's
# 60 s timeout, so a command that waits for its check fails the case; the 5-second
# figure itself is the release run's (tests/timed-proof-stop.bats).
# L1: the kernel on a three-check fixture whose checks can be held (HOLD names one),
# can ignore TERM (IGNORE) and record their own pids and their child's.

load helper
load fixture-helper

# stop_project: R1 to R3, C1 quick (it fails while FAIL1 is set), C2 and C3 held while
# HOLD names them; C4 (R4) is a main-session check of the waiting plan P1.2, held while
# HOLD is C4 and src/receipt.txt is not yet printed (its red-first run, on the code
# before P1.2).
stop_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'paid\n' > src/pay.txt
  printf 'none\n' > src/receipt.txt
  cat > tests/quick.sh << 'SH'
echo C1 >> "$RANLOG"
[ -z "${FAIL1:-}" ] || { echo "C1 fails on purpose"; exit 1; }
grep -q . src/pay.txt
SH
  cat > tests/hold.sh << 'SH'
echo "$1" >> "$RANLOG"
grep -q . src/pay.txt
[ "${HOLD:-}" = "$1" ] || exit 0
[ "$1" != C4 ] || ! grep -qx printed src/receipt.txt || exit 0
[ -z "${IGNORE:-}" ] || trap '' TERM INT HUP
sleep 1000 &
echo "$$ $!" > "$MARK/pids.$1"
: > "$MARK/start.$1"
while [ ! -e "$MARK/release" ]; do sleep 0.1; done
SH
  export RANLOG="$TEST_ROOT/ran.log"
  : > "$RANLOG"
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer can refund\n- R3 [auto] A customer can cancel\n- R4 [auto] A receipt prints\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  git add -A && git commit -q -m "feat(shop): start"
  printf 'printed\n' > src/receipt.txt
  git add -A && git commit -q -m "feat(receipt): print" -m "VBW-Plan: P1.2"
  jq '.checks = [{id:"C1", req:"R1", run:["sh","tests/quick.sh"], files:["tests/quick.sh"]},
      {id:"C2", req:"R2", run:["sh","tests/hold.sh","C2"], files:["tests/hold.sh"], timeout: 60},
      {id:"C3", req:"R3", run:["sh","tests/hold.sh","C3"], files:["tests/hold.sh"], timeout: 60},
      {id:"C4", req:"R4", run:["sh","tests/hold.sh","C4"], files:["tests/hold.sh"], timeout: 60, main: true}]
    | .commands = {}
    | .phases = [{id:"P1", title:"Shop", reqs:["R1","R2","R3","R4"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Shop", reqs:["R1","R2","R3"], files:["src/pay.txt"], after:[], status:"done"},
                {id:"P1.2", phase:"P1", title:"Receipt", reqs:["R4"], files:["src/receipt.txt"], after:[], status:"waiting"}]
    | .requirements |= map(if .id == "R4" then .rules = [{text: "the receipt prints", check: "C4", main: true}] else del(.rules) end)
    | .protected = ["tests/hold.sh", "tests/quick.sh"] | .schema = ([.schema, 22] | max)' .vbw/record.json > "$TEST_ROOT/edit.json"
  cp "$TEST_ROOT/edit.json" .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  "$VBW" config set check_jobs 1 > /dev/null
}

setup_file() { fixture_build stop stop_project; }
setup() {
  fixture_copy stop
  export MARK="$TEST_ROOT/mark"
  mkdir -p "$MARK"
  : > "$RANLOG"
  # A program the command did not start, in the test's own process group as the command is.
  sleep 1000 &
  SIB=$!
  export SIB
  STORE="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  RECORD_BEFORE=$(cat .vbw/record.json)
  CMD=
}
teardown() {
  local f p
  touch "$MARK/release" 2> /dev/null || true
  [ -z "${CMD:-}" ] || kill -KILL "$CMD" 2> /dev/null || true
  for f in "$MARK"/pids.*; do
    [ -f "$f" ] || continue
    for p in $(cat "$f"); do kill -KILL "$p" 2> /dev/null || true; done
  done
  kill -KILL "$SIB" 2> /dev/null || true
  wait 2> /dev/null || true
  vbw_teardown
}
teardown_file() { fixture_teardown; }

# start_cmd HOLD ARGS...: vbw ARGS in the background with the check HOLD held. INT is put
# back to its default first: a terminal's Ctrl+C reaches a foreground command that does
# not ignore it, while bats starts background jobs with INT ignored. HUP too: a run
# started with HUP ignored (vbw fix done's job) passes that on, and a shell cannot
# catch a signal ignored when it started.
start_cmd() {
  local hold=$1
  shift
  HOLD=$hold perl -e '$SIG{INT} = $SIG{HUP} = "DEFAULT"; exec { $ARGV[0] } @ARGV' "$VBW" "$@" > "$TEST_ROOT/out" 2>&1 < /dev/null &
  CMD=$!
  wait_for present "$MARK/start.$hold"
}

# wait_for COND...: wait (at most 20 s) until the command COND succeeds.
wait_for() {
  for _ in $(seq 1 200); do "$@" && return 0; sleep 0.1; done
  echo "never true: $*"
  cat "$TEST_ROOT/out"
  return 1
}
present() { [ -e "$1" ]; }
gone() { ! kill -0 "$1" 2> /dev/null; }

# stop SIGNAL CODE: send SIGNAL to the command alone; it ends within 10 s (far below the
# held check's 60 s) with CODE.
stop() {
  local pid=$CMD rc=0
  kill "-$1" "$CMD"
  for _ in $(seq 1 100); do
    kill -0 "$CMD" 2> /dev/null || break
    sleep 0.1
  done
  if kill -0 "$CMD" 2> /dev/null; then
    echo "the command still runs 10 s after $1"
    cat "$TEST_ROOT/out"
    return 1
  fi
  wait "$CMD" || rc=$?
  CMD=
  [ "$rc" -eq "$2" ] || { echo "exit $rc after $1, not $2"; cat "$TEST_ROOT/out"; return 1; }
  stopped_clean "$pid"
}

# stopped_clean PID: what every stop leaves. The command said it was stopped; no process a
# check started is alive; the sibling is; the record is valid and committed or untouched;
# the gate, the slots, the proof copies and the lock the command held are given back, and
# the next vbw check starts at once and passes.
stopped_clean() {
  local f p pid=$1
  grep -qi 'stopped' "$TEST_ROOT/out" || { echo "no message saying the command was stopped:"; cat "$TEST_ROOT/out"; return 1; }
  for f in "$MARK"/pids.*; do
    [ -f "$f" ] || continue
    for p in $(cat "$f"); do wait_for gone "$p" || { echo "process $p a check started is still alive"; return 1; }; done
  done
  kill -0 "$SIB" 2> /dev/null || { echo "the sibling the command did not start was signalled"; return 1; }
  jq -e . .vbw/record.json > /dev/null || { echo "the record is not whole"; return 1; }
  [ "$(cat .vbw/record.json)" = "$RECORD_BEFORE" ] || git diff --quiet -- .vbw/record.json \
    || { echo "the record was left changed and not committed"; git diff -- .vbw/record.json | head -40; return 1; }
  for f in .vbw/runtime/proof.keep.*/pid; do
    [ -f "$f" ] || continue
    [ "$(cat "$f")" != "$pid" ] || { echo "the stopped command still holds its copy $f"; return 1; }
  done
  ! ls .vbw/runtime/gate/reg."$pid".* .vbw/runtime/gate/want."$pid".* > /dev/null 2>&1 || { echo "the stopped command left a gate place"; ls .vbw/runtime/gate; return 1; }
  [ ! -e "$CLAUDE_CONFIG_DIR/vbw/slots.json" ] || ! grep -qw "$pid" "$CLAUDE_CONFIG_DIR/vbw/slots.json" || { echo "the stopped command left its slots"; cat "$CLAUDE_CONFIG_DIR/vbw/slots.json"; return 1; }
  [ ! -e .vbw/runtime/lock ] || { echo "the stopped command left the record lock"; return 1; }
  touch "$MARK/release"
  run "$VBW" check C1 < /dev/null
  [ "$status" -eq 0 ] && [[ "$output" == *"C1 pass"* ]] && [[ "$output" != *"wait"* ]] || { echo "the next vbw check: $output"; return 1; }
}

# check_kept: vbw check C1 C2 stopped while C2 runs: the finished C1 failed and its full
# output is kept; C2 is reported neither passed nor failed; C3 never started.
check_kept() {
  [ -s .vbw/runtime/output/C1.log ] || { echo "the finished, failed C1 kept no output"; ls .vbw/runtime/output 2> /dev/null; return 1; }
  ! grep -Eq '^C2 (pass|fail)' "$TEST_ROOT/out" || { echo "the stopped C2 was reported as run:"; cat "$TEST_ROOT/out"; return 1; }
  ! grep -qx C3 "$RANLOG" || { echo "C3 started after the stop"; return 1; }
}

# fix_kept: vbw fix done F1 stopped while C2 runs: C1's run is kept in runs.json, C2 has
# no passing run, F1 is still open.
fix_kept() {
  jq -e '.runs["check:C1"].status == "pass" and ((.runs["check:C2"].status // "none") != "pass")' "$STORE" > /dev/null \
    || { echo "runs.json does not hold C1's run alone:"; jq -c '.runs | map_values(.status)' "$STORE" 2> /dev/null; return 1; }
  jq -e '.fixes[] | select(.id == "F1") | .status == "open"' .vbw/record.json > /dev/null \
    || { echo "the stopped fix done closed F1"; jq -c '.fixes' .vbw/record.json; return 1; }
}

# open_fix: F1, an open fix of R2, over the finished plan P1.1.
open_fix() {
  jq '.fixes = [{id: "F1", req: "R2", attempts: 0, status: "open", note: "x"}]' .vbw/record.json > "$TEST_ROOT/r.json"
  cp "$TEST_ROOT/r.json" .vbw/record.json
  vbw_consent_contract
  git add .vbw/record.json && git commit -q -m "chore(vbw): fix"
  RECORD_BEFORE=$(cat .vbw/record.json)
}

@test "R334 stop: vbw check ends within seconds of TERM with 143, its held check and the check's child gone, the finished check's output kept" {
  FAIL1=1 start_cmd C2 check C1 C2 C3
  stop TERM 143
  check_kept
}

@test "R334 stop: vbw check ends within seconds of INT (Ctrl+C) with 130" {
  FAIL1=1 start_cmd C2 check C1 C2 C3
  stop INT 130
  check_kept
}

@test "R334 stop: vbw check ends within seconds of HUP (a closed terminal) with 129" {
  FAIL1=1 start_cmd C2 check C1 C2 C3
  stop HUP 129
  check_kept
}

@test "R334 stop: vbw check ends a check that ignores TERM with KILL after the grace, and still exits within seconds" {
  IGNORE=1 FAIL1=1 start_cmd C2 check C1 C2 C3
  stop TERM 143
  check_kept
}

@test "R334 stop: vbw fix done ends within seconds of TERM with 143, keeps the finished check's run and leaves the fix open" {
  open_fix
  start_cmd C2 fix "done" F1
  stop TERM 143
  fix_kept
}

@test "R334 stop: vbw fix done ends within seconds of INT (Ctrl+C) with 130" {
  open_fix
  start_cmd C2 fix "done" F1
  stop INT 130
  fix_kept
}

@test "R334 stop: vbw fix done ends within seconds of HUP (a closed terminal) with 129" {
  open_fix
  start_cmd C2 fix "done" F1
  stop HUP 129
  fix_kept
}

@test "R334 stop: vbw fix done ends a check that ignores TERM with KILL after the grace, and still exits within seconds" {
  open_fix
  IGNORE=1 start_cmd C2 fix "done" F1
  stop TERM 143
  fix_kept
}

@test "R334 stop: vbw check --main stopped in a red-first run ends within seconds, records no red-first row for the stopped check and keeps the plan waiting" {
  start_cmd C4 check --main
  stop TERM 143
  jq -e '.plans[] | select(.id == "P1.2") | .status == "waiting" and ((.red_runs // []) | all(.checks | has("C4") | not))' .vbw/record.json > /dev/null \
    || { echo "the stopped red-first run was recorded:"; jq -c '.plans[] | select(.id == "P1.2")' .vbw/record.json; false; }
}

@test "R334 stop: vbw check --main stopped in its main run ends within seconds with 143, keeps the finished checks' proof-reuse entry and failed output, and keeps the held check as neither pass nor fail" {
  jq '.checks += [{id:"C5", req:"R4", run:["sh","tests/hold.sh","C5"], files:["tests/hold.sh"], timeout: 60, main: true},
      {id:"C6", req:"R4", run:["sh","tests/quick.sh"], files:["tests/quick.sh"], main: true},
      {id:"C7", req:"R4", run:["sh","tests/hold.sh","C7"], files:["tests/hold.sh"], timeout: 60, main: true}]' .vbw/record.json > "$TEST_ROOT/r.json"
  cp "$TEST_ROOT/r.json" .vbw/record.json
  vbw_consent_contract
  git add .vbw/record.json && git commit -q -m "chore(vbw): main checks"
  RECORD_BEFORE=$(cat .vbw/record.json)
  FAIL1=1 start_cmd C7 check --main
  stop TERM 143
  jq -e '.runs["check:C5"].status == "pass" and ((.runs["check:C7"].status // "none") != "pass") and ((.runs["check:C7"].status // "none") != "fail")' "$STORE" > /dev/null \
    || { echo "the proof-reuse store does not hold C5's pass alone:"; jq -c '.runs | map_values(.status)' "$STORE" 2> /dev/null; false; }
  [ -s .vbw/runtime/output/C6.log ] || { echo "the finished, failed C6 kept no output"; ls .vbw/runtime/output 2> /dev/null; false; }
  ! grep -Eq '^C7 (pass|fail)' "$TEST_ROOT/out" || { echo "the stopped C7 was reported as run:"; cat "$TEST_ROOT/out"; false; }
}

@test "R334 docs: docs/proof.md's stop section names vbw check and vbw fix done beside vbw prove, and its evidence names tests/check-stop.bats" {
  local sec
  sec=$(awk '/^### Stopping/{on=1; print; next} on && /^##/{exit} on' "$REPO_ROOT/docs/proof.md")
  [ -n "$sec" ] || { echo "docs/proof.md has no section starting '### Stopping'"; false; }
  printf '%s\n' "$sec" | grep -qF '`vbw check`' || { echo "the stop section does not name vbw check"; false; }
  printf '%s\n' "$sec" | grep -qF '`vbw fix done`' || { echo "the stop section does not name vbw fix done"; false; }
  printf '%s\n' "$sec" | grep -qF '`vbw prove`' || { echo "the stop section does not name vbw prove"; false; }
  printf '%s\n' "$sec" | grep -qF 'tests/check-stop.bats' || { echo "the stop section's evidence does not name tests/check-stop.bats"; false; }
}
