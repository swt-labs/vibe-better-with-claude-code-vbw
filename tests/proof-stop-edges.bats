#!/usr/bin/env bats
# R325 (docs/proof.md "Stopping a proof", D804): the edges of a stopped proof that
# tests/proof-stop.bats leaves out. A check whose own shell dies on TERM while its
# child ignores it; a stop while test files run; a signal sent to the proof's whole
# process group (a closed terminal, a Ctrl+C); a stop after the last check, while the
# results wait to be saved or are being saved; and what a check may count on whoever
# runs it: the default signals, no perl on the machine, no terminal to wait for.
# Every wait is on a condition, its deadline far below what a failing proof would take.
# L1: the kernel on the three-check fixture of tests/proof-stop.bats.

load helper
load fixture-helper

# edges_project [files]: three requirements, C1 quick, C2 and C3 held while HOLD is set;
# with "files", two test files of a single-file form too, t_b.sh held while HOLD_FILE is set.
edges_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'paid\n' > src/pay.txt
  # C1. SELF: each signal it sends a shell of its own ends that shell. TTY: it reads the terminal.
  cat > tests/quick.sh << 'SH'
echo C1 >> "$RANLOG"
grep -q . src/pay.txt
if [ -n "${SELF:-}" ]; then
  for s in INT QUIT TERM HUP; do
    sh -c "kill -$s \$\$; exit 9"
    [ $? -ne 9 ] || { echo "$s is ignored in the check"; exit 1; }
  done
fi
if [ -n "${TTY:-}" ]; then
  echo "$$" > "$MARK/pids.C1"
  { read -r x < /dev/tty; } 2> /dev/null
  : > "$MARK/tty.read"
fi
exit 0
SH
  # C2 and C3. FILL: the last check leaves every slot of the computer held by the sibling,
  # a live program. ORPHAN: the check dies on TERM, its child ignores it. IGNORE: both ignore.
  # TIDY: the check answers the signal by ending as a pass does, with exit 0.
  cat > tests/hold.sh << 'SH'
echo "$1" >> "$RANLOG"
grep -q . src/pay.txt
if [ -n "${FILL:-}" ] && [ "$1" = C3 ]; then
  jq -c --argjson p "$SIB" '.held += [range(0; 200) | {run: $p, id: "x\(.)"}]' "$VBW_SLOT_STORE" > "$MARK/store" && mv "$MARK/store" "$VBW_SLOT_STORE"
fi
[ -n "${HOLD:-}" ] || exit 0
[ -z "${IGNORE:-}" ] || trap '' TERM INT HUP
[ -z "${TIDY:-}" ] || trap 'exit 0' TERM INT HUP
if [ -n "${ORPHAN:-}" ]; then
  sh -c 'trap "" TERM; : > "$MARK/armed.$1"; exec sleep 1000' sh "$1" &
  while [ ! -e "$MARK/armed.$1" ]; do sleep 0.1; done
else
  sleep 1000 &
fi
echo "$$ $!" > "$MARK/pids.$1"
: > "$MARK/start.$1"
while [ ! -e "$MARK/release" ]; do sleep 0.1; done
SH
  cat > tests/t_a.sh << 'SH'
grep -q . src/pay.txt
SH
  cat > tests/t_b.sh << 'SH'
grep -q . src/pay.txt
[ -n "${HOLD_FILE:-}" ] || exit 0
echo "$$" > "$MARK/pids.t_b"
: > "$MARK/start.t_b"
while [ ! -e "$MARK/release" ]; do sleep 0.1; done
SH
  export RANLOG="$TEST_ROOT/ran.log"
  : > "$RANLOG"
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer can refund\n- R3 [auto] A customer can cancel\n' > .vbw/spec.md
  [ "${1:-}" != files ] || printf '\n## Test files\n\n- run: sh {file}\n- files: tests/t_*.sh\n' >> .vbw/spec.md
  "$VBW" spec sync > /dev/null
  edit_record '.checks = [{id:"C1", req:"R1", run:["sh","tests/quick.sh"], files:["tests/quick.sh"]},
      {id:"C2", req:"R2", run:["sh","tests/hold.sh","C2"], files:["tests/hold.sh"], timeout: 60},
      {id:"C3", req:"R3", run:["sh","tests/hold.sh","C3"], files:["tests/hold.sh"], timeout: 60}]
    | .commands = {}
    | .phases = [{id:"P1", title:"Shop", reqs:["R1","R2","R3"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Shop", reqs:["R1","R2","R3"], files:["src/pay.txt"], after:[], status:"done"}]'
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  "$VBW" prove > "$TEST_ROOT/first" 2>&1 || { echo "the first proof failed"; cat "$TEST_ROOT/first"; return 1; }
  : > "$RANLOG"
}

setup_file() {
  fixture_build edges edges_project
  fixture_build files edges_project files
  # The two timeout programs of the cases are made once for the file (macOS checks a new
  # executable on its first run); a case links one in.
  TIMEOUT_PASS="$BATS_FILE_TMPDIR/timeout-pass"
  TIMEOUT_FAIL="$BATS_FILE_TMPDIR/timeout-fail"
  export TIMEOUT_PASS TIMEOUT_FAIL
  printf '#!/bin/sh\n[ "$1" != --foreground ] || shift\n[ "$1" != -k ] || shift 2\nshift\nexec "$@"\n' > "$TIMEOUT_PASS"
  printf '#!/bin/sh\nexit 1\n' > "$TIMEOUT_FAIL"
  chmod +x "$TIMEOUT_PASS" "$TIMEOUT_FAIL"
}
setup() { edges_start edges; }
# edges_start NAME: a copy of the fixture NAME, its sibling program and what the store holds before the test.
edges_start() {
  fixture_copy "$1"
  export MARK="$TEST_ROOT/mark"
  mkdir -p "$MARK"
  # A program the proof did not start.
  if [ -z "${SIB:-}" ]; then
    sleep 1000 &
    SIB=$!
  fi
  export SIB
  STORE="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  SLOTS="$CLAUDE_CONFIG_DIR/vbw/slots.json"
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

# bump: a committed change every check and test file reads, so the next proof runs them all.
bump() {
  printf 'paid %s\n' "$1" > src/pay.txt
  git add -A && git commit -q -m "feat(shop): $1"
}

# start_proof JOBS: vbw prove in the background with check_jobs JOBS, in a process group of
# its own (so a test can signal that whole group) and with INT at its default.
start_proof() {
  "$VBW" config set check_jobs "$1" > /dev/null
  perl -e 'setpgrp(0, 0); $SIG{INT} = "DEFAULT"; exec { $ARGV[0] } @ARGV' "$VBW" prove > "$TEST_ROOT/out" 2>&1 < /dev/null &
  PROOF=$!
}

# wait_for COND...: wait (at most 20 s) until the command COND succeeds.
wait_for() {
  for _ in $(seq 1 200); do "$@" && return 0; sleep 0.1; done
  echo "never true: $*"
  [ ! -f "$TEST_ROOT/out" ] || cat "$TEST_ROOT/out"
  return 1
}
present() { [ -e "$1" ]; }
gone() { ! kill -0 "$1" 2> /dev/null; }
said() { grep -q "$1" "$TEST_ROOT/out"; }
saving() { jq -e --argjson p "$PROOF" 'any(.held[]; .run == $p and .id == "vbw:save")' "$SLOTS" > /dev/null 2>&1; }

# stop SIGNAL [group]: send SIGNAL to the proof, or to its whole process group, and wait
# for the proof to end (at most 10 s); STOPPED is its exit status.
stop() {
  if [ "${2:-}" = group ]; then kill "-$1" -- "-$PROOF"; else kill "-$1" "$PROOF"; fi
  ended
}
ended() {
  for _ in $(seq 1 100); do
    kill -0 "$PROOF" 2> /dev/null || break
    sleep 0.1
  done
  if kill -0 "$PROOF" 2> /dev/null; then
    echo "vbw prove still runs 10 s after the signal"
    cat "$TEST_ROOT/out"
    return 1
  fi
  STOPPED=0
  wait "$PROOF" || STOPPED=$?
  PROOF=
}

# stopped CODE: the proof exited CODE saying it was stopped, recorded no proof result, and
# no process a check started is alive.
stopped() {
  local f p
  [ "$STOPPED" -eq "$1" ] || { echo "the stopped proof exited $STOPPED, not $1"; cat "$TEST_ROOT/out"; return 1; }
  said 'was stopped' || { echo "no message saying the proof was stopped:"; cat "$TEST_ROOT/out"; return 1; }
  [ "$(jq -cS '.evidence' .vbw/record.json)" = "$EVIDENCE" ] || { echo "the stopped proof recorded a proof result"; return 1; }
  for f in "$MARK"/pids.*; do
    [ -f "$f" ] || continue
    for p in $(cat "$f"); do wait_for gone "$p" || { echo "process $p a check started is still alive"; return 1; }; done
  done
}

# kept KEY...: each unit's new passing run, on other code than the fixture's, is in the store.
kept() {
  local k
  for k in "$@"; do
    jq -e --arg k "$k" --argjson b "$BEFORE" '.runs[$k] | .status == "pass" and .tree != $b[$k].tree' "$STORE" > /dev/null \
      || { echo "the finished $k kept no result:"; jq -c '.runs | map_values({status, tree})' "$STORE"; cat "$TEST_ROOT/out"; return 1; }
  done
}

# unchanged KEY...: the store holds for each unit exactly what it held before the test.
unchanged() {
  local k
  for k in "$@"; do
    jq -e --arg k "$k" --argjson b "$BEFORE" '.runs[$k] == $b[$k]' "$STORE" > /dev/null \
      || { echo "the stop changed the stored run of $k:"; jq -c --arg k "$k" '.runs[$k]' "$STORE"; return 1; }
  done
}

@test "R325 edges: a check that dies on TERM while its child ignores it: the child is ended too, one check at a time" {
  bump orphan1
  export HOLD=1 ORPHAN=1
  start_proof 1
  wait_for present "$MARK/start.C2"
  stop TERM
  stopped 143
  kept check:C1
  unchanged check:C2 check:C3
}

@test "R325 edges: a check that dies on TERM while its child ignores it: the child is ended too, checks side by side" {
  bump orphan2
  export HOLD=1 ORPHAN=1
  start_proof 2
  wait_for present "$MARK/start.C2"
  wait_for present "$MARK/start.C3"
  stop TERM
  stopped 143
  kept check:C1
  unchanged check:C2 check:C3
}

@test "R325 edges: a stop while test files run keeps the finished file's result and leaves the stopped file's stored run as it was" {
  edges_start files
  bump files
  export HOLD_FILE=1
  start_proof 1
  wait_for present "$MARK/start.t_b"
  stop TERM
  stopped 143
  kept check:C1 check:C2 check:C3 file:tests/t_a.sh
  unchanged file:tests/t_b.sh
  jq -e 'all(.runs[]; .status | type == "string")' "$STORE" > /dev/null || { echo "a run is stored without a status:"; jq -c '.runs | map_values(.status)' "$STORE"; false; }
}

@test "R325 edges: HUP to the proof's whole process group (a closed terminal), one check at a time: C1's result is kept and a check that ignores every signal is ended" {
  bump group1
  export HOLD=1 IGNORE=1
  start_proof 1
  wait_for present "$MARK/start.C2"
  stop HUP group
  stopped 129
  kept check:C1
  unchanged check:C2 check:C3
}

@test "R325 edges: TERM to the proof's whole process group, checks side by side: C1's result is kept and the checks that ignore every signal are ended" {
  bump group2
  export HOLD=1 IGNORE=1
  start_proof 2
  wait_for present "$MARK/start.C2"
  wait_for present "$MARK/start.C3"
  stop TERM group
  stopped 143
  kept check:C1
  unchanged check:C2 check:C3
}

@test "R325 edges: a check that exits 0 when it is told to stop is not recorded as a pass" {
  bump tidy
  export HOLD=1 TIDY=1
  start_proof 2
  wait_for present "$MARK/start.C2"
  wait_for present "$MARK/start.C3"
  stop TERM group
  stopped 143
  kept check:C1
  unchanged check:C2 check:C3
}

@test "R325 edges: a stop after the last check, while the proof waits to save: every check keeps its result" {
  bump waiting
  export FILL=1
  start_proof 1
  wait_for said 'waiting for a free slot'
  stop HUP group
  stopped 129
  kept check:C1 check:C2 check:C3
  # Nothing is left to run: the next proof reuses all three.
  rm -f "$SLOTS"
  unset FILL
  : > "$RANLOG"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ ! -s "$RANLOG" ] || { echo "the next proof ran: $(cat "$RANLOG")"; false; }
}

@test "R325 edges: a stop while the proof is saving: the save ends whole, then the proof" {
  bump saving
  start_proof 1
  # The store's lock is held by the sibling, a live program, so the save waits for it.
  printf '%s\n' "$SIB" > "${STORE%.json}.lock"
  wait_for saving
  kill -TERM -- "-$PROOF"
  rm -f "${STORE%.json}.lock"
  ended
  stopped 143
  kept check:C1 check:C2 check:C3
}

@test "R325 edges: a check starts with INT, QUIT, TERM and HUP at their defaults" {
  bump self
  export SELF=1
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; jq -r '.evidence.checks.C1.tail' .vbw/record.json; false; }
}

@test "R325 edges: with no perl on the machine (a timeout program there) the checks run as before" {
  bump noperl
  local d="$TEST_ROOT/noperl" p dirs=()
  mkdir -p "$d"
  ln -s "$TIMEOUT_PASS" "$d/timeout"
  IFS=: read -r -a dirs <<< "$PATH"
  for p in "${dirs[@]}"; do
    [ ! -d "$p" ] || ln -s "$p"/* "$d/" 2> /dev/null || true
  done
  rm -f "$d"/perl*
  PATH="$d" vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; jq -r '.evidence.checks[].tail' .vbw/record.json; false; }
  [ "$(sort "$RANLOG" | tr '\n' ' ')" = 'C1 C2 C3 ' ] || { echo "ran: $(cat "$RANLOG")"; false; }
}

# With perl's alarm as the timer (a suspended check never gets it, so it would hang for good)
# and a terminal of the proof's own, which script gives it.
@test "R325 edges: a check that reads the terminal never waits for it: the proof ends" {
  command -v script > /dev/null || skip "no script command to give the proof a terminal"
  bump tty
  export TTY=1
  mkdir -p "$TEST_ROOT/bin"
  ln -s "$TIMEOUT_FAIL" "$TEST_ROOT/bin/timeout"
  PATH="$TEST_ROOT/bin:$PATH"
  "$VBW" config set check_jobs 1 > /dev/null
  if [ "$(uname)" = Darwin ]; then
    script -q "$TEST_ROOT/out" "$VBW" prove > /dev/null 2>&1 < /dev/null &
  else
    script -qec "'$VBW' prove" "$TEST_ROOT/out" > /dev/null 2>&1 < /dev/null &
  fi
  PROOF=$!
  wait_for present "$MARK/tty.read"
  wait_for gone "$PROOF"
  wait "$PROOF" || true
  PROOF=
  [ "$(jq -cS '.evidence' .vbw/record.json)" != "$EVIDENCE" ] && jq -e '.evidence.passed' .vbw/record.json > /dev/null || { cat "$TEST_ROOT/out"; false; }
}
