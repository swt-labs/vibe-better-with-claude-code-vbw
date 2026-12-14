#!/usr/bin/env bats
# R325 (T305; docs/proof.md, D804): a proof told to stop stops. vbw prove that
# receives TERM, INT (Ctrl+C) or HUP (a closed terminal) ends the checks it
# started itself, each in a process group of its own, within seconds: TERM to
# each group, then KILL after a short grace for a check that ignores TERM. A
# program VBW did not start (a sibling of the proof) is never signalled. The
# checks that finished keep their results in runs.json, so the next proof reuses
# them and runs only the stopped check and those never started; a stopped check
# is never recorded as passed, the record gets no proof result, and the proof
# exits non-zero saying it was stopped. Its copy, slots and lock are released.
# Every wait here is on a condition with a deadline far below the held check's
# 60 s timeout, so a proof that waits for its checks fails the case; the
# 5-second figure itself is the release run's (tests/timed-proof-stop.bats).
# L1: the kernel on a three-check fixture whose checks can be held (HOLD), can
# ignore TERM (IGNORE) and record their own pids and their child's.

load helper
load fixture-helper

# stop_project: three requirements, C1 quick, C2 and C3 held while HOLD is set.
stop_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'paid\n' > src/pay.txt
  # C1 logs its run; with GATE set it registers a held "alone" check of another
  # process at the project's gate (the sibling's pid), so the next check waits there
  # with nothing running.
  cat > tests/quick.sh << 'SH'
echo C1 >> "$RANLOG"
grep -q . src/pay.txt
[ -z "${GATE:-}" ] || printf 'alone\n' > "$PROJECT/.vbw/runtime/gate/reg.$SIB.HOLDER"
SH
  cat > tests/hold.sh << 'SH'
echo "$1" >> "$RANLOG"
grep -q . src/pay.txt
[ -n "${HOLD:-}" ] || exit 0
[ -z "${IGNORE:-}" ] || trap '' TERM INT HUP
sleep 1000 &
echo "$$ $!" > "$MARK/pids.$1"
: > "$MARK/start.$1"
while [ ! -e "$MARK/release" ]; do sleep 0.1; done
SH
  export RANLOG="$TEST_ROOT/ran.log"
  : > "$RANLOG"
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer can refund\n- R3 [auto] A customer can cancel\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  edit_record '.checks = [{id:"C1", req:"R1", run:["sh","tests/quick.sh"], files:["tests/quick.sh"]},
      {id:"C2", req:"R2", run:["sh","tests/hold.sh","C2"], files:["tests/hold.sh"], timeout: 60},
      {id:"C3", req:"R3", run:["sh","tests/hold.sh","C3"], files:["tests/hold.sh"], timeout: 60}]
    | .commands = {}
    | .phases = [{id:"P1", title:"Shop", reqs:["R1","R2","R3"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Shop", reqs:["R1","R2","R3"], files:["src/pay.txt"], after:[], status:"done"}]'
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  "$VBW" prove > /dev/null || { echo "the first proof failed"; return 1; }
  : > "$RANLOG"
}

setup_file() { fixture_build stop stop_project; }
setup() {
  fixture_copy stop
  export MARK="$TEST_ROOT/mark"
  mkdir -p "$MARK"
  # A program the proof did not start, in the test's own process group as the proof is.
  sleep 1000 &
  SIB=$!
  export SIB
  STORE="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  EVIDENCE=$(jq -cS '.evidence' .vbw/record.json)
  BEFORE=$(jq -c '.runs' "$STORE")
  PROOF=
}
teardown() {
  local f p
  touch "$MARK/release" 2> /dev/null || true
  [ -z "${PROOF:-}" ] || kill -KILL "$PROOF" 2> /dev/null || true
  for f in "$MARK"/pids.*; do
    [ -f "$f" ] || continue
    for p in $(cat "$f"); do kill -KILL "$p" 2> /dev/null || true; done
  done
  kill -KILL "$SIB" 2> /dev/null || true
  wait 2> /dev/null || true
  vbw_teardown
}
teardown_file() { fixture_teardown; }

edit_record() {
  jq "$1 | del(.requirements[]?.rules) | if has(\"protected\") then .protected = ([.checks[]?.files // [] | .[]] | unique) | .schema = ([.schema, 4] | max) else . end" .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
}

# bump: a committed change every check reads, so the next proof runs them all.
bump() {
  printf 'paid %s\n' "$1" > src/pay.txt
  git add -A && git commit -q -m "feat(shop): $1"
}

# start_proof JOBS: vbw prove in the background with check_jobs JOBS, its checks held.
# INT is put back to its default first: a terminal's Ctrl+C reaches a foreground
# command that does not ignore it, while bats starts background jobs with INT ignored.
# HUP too: a run started with HUP ignored (vbw fix done's job) passes that on, and a
# shell cannot catch a signal ignored when it started.
start_proof() {
  "$VBW" config set check_jobs "$1" > /dev/null
  HOLD=1 perl -e '$SIG{INT} = $SIG{HUP} = "DEFAULT"; exec { $ARGV[0] } @ARGV' "$VBW" prove > "$TEST_ROOT/out" 2>&1 < /dev/null &
  PROOF=$!
}

# wait_for COND...: wait (at most 20 s) until the command COND succeeds.
wait_for() {
  for _ in $(seq 1 200); do "$@" && return 0; sleep 0.1; done
  echo "never true: $*"
  return 1
}
present() { [ -e "$1" ]; }
gone() { ! kill -0 "$1" 2> /dev/null; }
said() { grep -q "$1" "$TEST_ROOT/out"; }

# stop SIGNAL: send SIGNAL to the proof alone and wait for it to end (at most 10 s,
# far below the held checks' 60 s); STOPPED is its exit status.
stop() {
  kill "-$1" "$PROOF"
  for _ in $(seq 1 100); do
    kill -0 "$PROOF" 2> /dev/null || break
    sleep 0.1
  done
  if kill -0 "$PROOF" 2> /dev/null; then
    echo "vbw prove still runs 10 s after $1"
    cat "$TEST_ROOT/out"
    return 1
  fi
  STOPPED=0
  wait "$PROOF" || STOPPED=$?
  PROOF=
}

# stopped_clean: what every stop leaves. The proof failed saying it was stopped; no
# process a check started is alive; the sibling is; the record has no new proof
# result; runs.json is whole and holds no passed result of a held check; the copy,
# the gate, the slots and the locks the proof held are released.
stopped_clean() {
  local f p pid=$1
  [ "$STOPPED" -ne 0 ] || { echo "the stopped proof exited 0"; cat "$TEST_ROOT/out"; return 1; }
  grep -qi 'stopped' "$TEST_ROOT/out" || { echo "no message saying the proof was stopped:"; cat "$TEST_ROOT/out"; return 1; }
  for f in "$MARK"/pids.*; do
    [ -f "$f" ] || continue
    for p in $(cat "$f"); do wait_for gone "$p" || { echo "process $p a check started is still alive"; return 1; }; done
  done
  kill -0 "$SIB" 2> /dev/null || { echo "the sibling the proof did not start was signalled"; return 1; }
  [ "$(jq -cS '.evidence' .vbw/record.json)" = "$EVIDENCE" ] || { echo "the stopped proof recorded a proof result"; jq .evidence .vbw/record.json; return 1; }
  jq -e '.runs | type == "object"' "$STORE" > /dev/null || { echo "runs.json is not whole"; cat "$STORE"; return 1; }
  jq -e --argjson b "$BEFORE" '[.runs["check:C2", "check:C3"]] as $now | [$b["check:C2", "check:C3"]] as $was
    | all(range(0; 2); $now[.] == $was[.] or $now[.].status != "pass")' "$STORE" > /dev/null \
    || { echo "a stopped check is recorded as passed"; jq -c '.runs | map_values({status, tree})' "$STORE"; return 1; }
  for f in .vbw/runtime/proof.keep.*/pid; do
    [ -f "$f" ] || continue
    [ "$(cat "$f")" != "$pid" ] || { echo "the stopped proof still holds its copy $f"; return 1; }
  done
  ! ls .vbw/runtime/gate/reg."$pid".* > /dev/null 2>&1 || { echo "the stopped proof left a gate registration"; ls .vbw/runtime/gate; return 1; }
  [ ! -e "$CLAUDE_CONFIG_DIR/vbw/slots.json" ] || ! grep -qw "$pid" "$CLAUDE_CONFIG_DIR/vbw/slots.json" || { echo "the stopped proof left its slots"; cat "$CLAUDE_CONFIG_DIR/vbw/slots.json"; return 1; }
  [ ! -e .vbw/runtime/lock ] || { echo "the stopped proof left the record lock"; return 1; }
}

# kept_c1: C1 finished before the stop: runs.json holds its new passing run, on other
# code than the run the fixture recorded.
kept_c1() {
  jq -e --argjson b "$BEFORE" '.runs["check:C1"] | .status == "pass" and .tree != $b["check:C1"].tree' "$STORE" > /dev/null \
    || { echo "the finished check C1 kept no result:"; jq -c '.runs | map_values({status, tree})' "$STORE"; return 1; }
}

# next_proof_runs EXPECTED: the next proof (nothing held) passes and runs exactly EXPECTED.
next_proof_runs() {
  touch "$MARK/release"
  : > "$RANLOG"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(sort "$RANLOG" | tr '\n' ' ')" = "$1" ] || { echo "ran: $(sort "$RANLOG" | tr '\n' ' '), wanted: $1"; echo "$output"; return 1; }
}

@test "R325 stop: TERM, one check at a time: the running check and its child end, C1's result is kept, C3 never starts, the next proof runs C2 and C3 only" {
  bump term1
  start_proof 1
  wait_for present "$MARK/start.C2"
  local pid=$PROOF
  stop TERM
  stopped_clean "$pid"
  kept_c1
  [ ! -e "$MARK/start.C3" ] && ! grep -qx C3 "$RANLOG" || { echo "C3 started after the stop"; false; }
  next_proof_runs 'C2 C3 '
}

@test "R325 stop: TERM, checks side by side: both running checks end, C1's result is kept, the next proof runs C2 and C3 only" {
  bump term2
  start_proof 2
  # C3 starts in C1's place, so C1 has finished.
  wait_for present "$MARK/start.C2"
  wait_for present "$MARK/start.C3"
  local pid=$PROOF
  stop TERM
  stopped_clean "$pid"
  kept_c1
  next_proof_runs 'C2 C3 '
}

@test "R325 stop: INT (Ctrl+C), one check at a time" {
  bump int1
  start_proof 1
  wait_for present "$MARK/start.C2"
  local pid=$PROOF
  stop INT
  stopped_clean "$pid"
  kept_c1
}

@test "R325 stop: INT (Ctrl+C), checks side by side" {
  bump int2
  start_proof 2
  wait_for present "$MARK/start.C2"
  wait_for present "$MARK/start.C3"
  local pid=$PROOF
  stop INT
  stopped_clean "$pid"
  kept_c1
}

@test "R325 stop: HUP (a closed terminal), one check at a time" {
  bump hup1
  start_proof 1
  wait_for present "$MARK/start.C2"
  local pid=$PROOF
  stop HUP
  stopped_clean "$pid"
}

@test "R325 stop: HUP (a closed terminal), checks side by side" {
  bump hup2
  start_proof 2
  wait_for present "$MARK/start.C2"
  wait_for present "$MARK/start.C3"
  local pid=$PROOF
  stop HUP
  stopped_clean "$pid"
}

@test "R325 stop: a check that ignores TERM is ended with KILL after the grace, and the stop still finishes" {
  bump ignore
  export IGNORE=1
  start_proof 2
  wait_for present "$MARK/start.C2"
  wait_for present "$MARK/start.C3"
  local pid=$PROOF
  stop TERM
  stopped_clean "$pid"
}

@test "R325 stop: a stop while no check runs (the next one waits at the gate) ends the proof at once and starts no check" {
  bump between
  mkdir -p .vbw/runtime/gate
  export GATE=1
  start_proof 1
  wait_for said HOLDER
  local pid=$PROOF
  stop TERM
  stopped_clean "$pid"
  rm -f .vbw/runtime/gate/reg."$SIB".HOLDER
  ! grep -qx C2 "$RANLOG" && ! grep -qx C3 "$RANLOG" || { echo "a check started after the stop: $(cat "$RANLOG")"; false; }
  kept_c1
}

@test "R325 stop: a second signal during the stop leaves runs.json whole and the stop complete" {
  bump twice
  # The check ignores TERM, so the stop lasts through the grace and the second signal
  # (INT) lands in the middle of it: it changes nothing, the stop ends as TERM's (143).
  export IGNORE=1
  start_proof 1
  wait_for present "$MARK/start.C2"
  local pid=$PROOF
  kill -TERM "$PROOF"
  sleep 0.5
  stop INT
  stopped_clean "$pid"
  [ "$STOPPED" -eq 143 ] || { echo "the second signal changed how the stop ended: exit $STOPPED, not 143"; false; }
}
