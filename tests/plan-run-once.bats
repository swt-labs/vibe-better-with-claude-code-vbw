#!/usr/bin/env bats
# R293 (field report 2026-11-11, docs/workflows.md): one kernel run per plan at a time.
# While a vbw plan done of a plan runs, a second vbw plan done of the same plan refuses at
# once, before any check runs: it names the running one's process id and the clock time it
# started (HH:MM, as the 'since HH:MM' wait line words it), tells to wait for that run and
# never start a second one (a Next: line), and leaves nothing at the check gate. A second
# vbw mutate PLAN --run of the same plan refuses the same way, its refusal naming the start
# time too. A plan done of another plan runs as before. A marker left by a process killed
# outright never refuses: the next run takes it over. The marker is given back however a run
# ends (passed, failed or interrupted). L1: the kernel on a two-plan fixture whose check C1
# can be held while it runs (R293_BAR/hold, released by R293_BAR/go).

load helper
load fixture-helper

shop() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer gets a receipt\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests
  printf 'echo unpaid\n' > src/pay.sh
  printf 'echo unsent\n' > src/receipt.sh
  # C1 logs each run in R293_BAR/runs; with R293_BAR/hold it marks R293_BAR/started and
  # waits (up to 30 s) for R293_BAR/go; with R293_BAR/red it fails.
  cat > tests/pay.sh << 'SH'
if [ -n "${R293_BAR:-}" ]; then
  echo run >> "$R293_BAR/runs"
  if [ -f "$R293_BAR/hold" ]; then
    : > "$R293_BAR/started"
    i=0
    while [ ! -f "$R293_BAR/go" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
  fi
  [ ! -f "$R293_BAR/red" ] || exit 1
fi
[ "$(sh src/pay.sh)" = paid ]
SH
  printf '[ "$(sh src/receipt.sh)" = sent ]\n' > tests/receipt.sh
  jq -nc '{phases: [{id: "P1", title: "Pay", reqs: ["R1"], goal: "pay", criteria: ["pays"], tier: "standard"},
                    {id: "P2", title: "Receipt", reqs: ["R2"], goal: "receipt", criteria: ["sends"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.sh"], after: [], role: "dev", tasks: ["pay"]},
            {id: "P2.1", phase: "P2", title: "Receipt", reqs: ["R2"], files: ["src/receipt.sh"], after: [], role: "dev", tasks: ["send"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]},
             {id: "C2", req: "R2", run: ["sh", "tests/receipt.sh"], files: ["tests/receipt.sh"]}],
    rules: [{req: "R1", text: "paid is printed", check: "C1"}, {req: "R2", text: "sent is printed", check: "C2"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
  "$VBW" config set check_jobs 2 > /dev/null
  printf 'echo paid\n' > src/pay.sh
  "$VBW" commit P1.1 "feat(pay): pay" > /dev/null
  printf 'echo sent\n' > src/receipt.sh
  "$VBW" commit P2.1 "feat(receipt): send" > /dev/null
}

setup_file() {
  fixture_build shop shop
  # The jq shim is made once for the file (macOS checks a new executable on its first run).
  local jq
  jq=$(command -v jq)
  mkdir -p "$BATS_FILE_TMPDIR/shim"
  # A jq that refuses plan done's red-first program, a step after the checks passed.
  printf '#!/bin/sh\nfor a; do case "$a" in *"red_ran_first("*"Red first"*) echo "jq: forced failure" >&2; exit 5 ;; esac; done\nexec "%s" "$@"\n' "$jq" > "$BATS_FILE_TMPDIR/shim/jq"
  chmod +x "$BATS_FILE_TMPDIR/shim/jq"
}
setup() {
  fixture_copy shop
  export TZ=Europe/Lisbon
  export R293_BAR="$TEST_ROOT/bar"
  mkdir -p "$R293_BAR"
  RUN1=
}
teardown() {
  touch "$R293_BAR/go" 2> /dev/null || true
  [ -z "${RUN1:-}" ] || wait "$RUN1" 2> /dev/null || true
  vbw_teardown
}
teardown_file() { fixture_teardown; }

# wait_for FILE: wait (up to 30 s) until FILE exists.
wait_for() {
  local i
  for ((i = 0; i < 300; i++)); do [ -e "$1" ] && return 0; sleep 0.1; done
  echo "never appeared: $1"
  return 1
}
runs() { [ -f "$R293_BAR/runs" ] && wc -l < "$R293_BAR/runs" | tr -d ' ' || echo 0; }
# held_start ARGS...: vbw ARGS in the background while C1 is held; RUN1 is its pid, T0 the
# clock time (HH:MM) just before it started.
held_start() {
  touch "$R293_BAR/hold"
  T0=$(date +%H:%M)
  "$VBW" "$@" > "$TEST_ROOT/run1.out" 2>&1 < /dev/null 3>&- &
  RUN1=$!
  wait_for "$R293_BAR/started" || { cat "$TEST_ROOT/run1.out"; return 1; }
}
# refused_naming_run1: the last run was refused at once naming RUN1's pid and the time it
# started (T0, or the minute after when the clock turned), with a Next: line to wait.
refused_naming_run1() {
  local t1 first
  t1=$(date +%H:%M)
  [ "$status" -ne 0 ] || { echo "not refused: $output"; return 1; }
  first=$(printf '%s\n' "$output" | head -n 1)
  [[ "$first" == "vbw: "*"$RUN1"* ]] || { echo "the refusal does not name pid $RUN1: $output"; return 1; }
  [[ "$first" =~ (^|[^0-9])($T0|$t1)([^0-9]|$) ]] || { echo "the refusal does not name the start time ($T0): $output"; return 1; }
  printf '%s\n' "$output" | grep -qE '^Next: wait' || { echo "no Next: line telling to wait: $output"; return 1; }
  printf '%s\n' "$output" | grep -qF 'never start a second' || { echo "the Next: line does not say never start a second one: $output"; return 1; }
}
# gate_only_run1: every registration at the check gate is RUN1's.
gate_only_run1() {
  local f
  for f in .vbw/runtime/gate/reg.* .vbw/runtime/gate/want.*; do
    [ -e "$f" ] || continue
    case "${f##*/}" in reg."$RUN1".* | want."$RUN1".*) ;; *) echo "another registration at the gate: $f"; return 1 ;; esac
  done
}
# no_marker_of PID: no file under .vbw/runtime still names PID as its holder.
no_marker_of() {
  ! grep -rlx -- "$1" .vbw/runtime 2> /dev/null || { echo "a marker still names $1: $(grep -rlx -- "$1" .vbw/runtime)"; return 1; }
}

@test "R293 plan done: a second plan done of the same plan, while one runs, refuses at once naming its pid and start time, runs no check and registers nothing at the gate" {
  held_start plan "done" P1.1
  run "$VBW" plan "done" P1.1 < /dev/null
  refused_naming_run1
  [ "$(runs)" -eq 1 ] || { echo "a check ran for the second plan done: $(runs) runs"; false; }
  gate_only_run1
  touch "$R293_BAR/go"
  wait "$RUN1" || { cat "$TEST_ROOT/run1.out"; false; }
  RUN1=
}

@test "R293 plan done: a plan done of another plan, while one runs, is not refused and runs normally" {
  held_start plan "done" P1.1
  run "$VBW" plan "done" P2.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"P2.1 done"* ]] || { echo "$output"; false; }
  touch "$R293_BAR/go"
  wait "$RUN1" || { cat "$TEST_ROOT/run1.out"; false; }
  RUN1=
}

@test "R293 plan done: the marker is given back when a run passes, fails or is interrupted, so the next run is not refused" {
  # Passed.
  held_start plan "done" P1.1
  local pid=$RUN1
  touch "$R293_BAR/go"
  wait "$RUN1" || { cat "$TEST_ROOT/run1.out"; false; }
  RUN1=
  no_marker_of "$pid"
  # Failed. Without the kept results C1 runs again: its passing result would be reused (R349).
  rm -f "$R293_BAR/go" "$R293_BAR/started" "$(git rev-parse --git-common-dir)/vbw/runs.json"
  touch "$R293_BAR/red"
  held_start plan "done" P1.1
  pid=$RUN1
  touch "$R293_BAR/go"
  ! wait "$RUN1" || { echo "plan done passed with C1 red"; cat "$TEST_ROOT/run1.out"; false; }
  RUN1=
  no_marker_of "$pid"
  # Interrupted.
  rm -f "$R293_BAR/go" "$R293_BAR/started" "$R293_BAR/red"
  held_start plan "done" P1.1
  pid=$RUN1
  kill -TERM "$RUN1"
  wait "$RUN1" || true
  RUN1=
  no_marker_of "$pid"
  touch "$R293_BAR/go"
  rm -f "$R293_BAR/hold"
  run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"P1.1 done"* ]] || { echo "$output"; false; }
}

@test "R293 plan done: a marker left by a process killed outright never refuses: the next plan done takes it over and runs" {
  held_start plan "done" P1.1
  kill -KILL "$RUN1"
  wait "$RUN1" 2> /dev/null || true
  RUN1=
  touch "$R293_BAR/go"
  rm -f "$R293_BAR/hold"
  run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"P1.1 done"* ]] || { echo "$output"; false; }
}

# The mutate side: P1.1 is built in an open build run, with one break queued.
queue_one() {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null
  printf 'echo unpaid\n' > src/pay.sh
  "$VBW" mutate P1.1 R1.1 --queue "prints unpaid" src/pay.sh > /dev/null < /dev/null
  git checkout -q -- src/pay.sh
}

@test "R293 mutate: a second --run of the same plan, while one runs, refuses naming its pid and the time it started, with the Next: line to wait" {
  queue_one
  held_start mutate P1.1 --run
  run "$VBW" mutate P1.1 --run < /dev/null
  refused_naming_run1
  [[ "$output" == *"vbw mutate P1.1 --run"* ]] || { echo "$output"; false; }
  [ "$(runs)" -eq 1 ] || { echo "a check ran for the second --run: $(runs) runs"; false; }
  touch "$R293_BAR/go"
  wait "$RUN1" || { cat "$TEST_ROOT/run1.out"; false; }
  RUN1=
}

@test "R293 mutate: a --run killed outright leaves a marker that never refuses: the next --run takes it over and runs the break" {
  queue_one
  held_start mutate P1.1 --run
  kill -KILL "$RUN1"
  wait "$RUN1" 2> /dev/null || true
  RUN1=
  touch "$R293_BAR/go"
  rm -f "$R293_BAR/hold"
  run "$VBW" mutate P1.1 --run < /dev/null
  [[ "$output" != *"still running"* ]] || { echo "$output"; false; }
  [[ "$output" == *"R1.1 red: prints unpaid"* ]] || { echo "$output"; false; }
}

# R348 (T339): vbw plan done never ends in silence. Every run prints one outcome: the plan
# done (or waiting), a refusal with its reason and a Next: line, or the check that stopped it.
# A run told to stop (TERM, INT, HUP) says it was stopped and that the plan is unchanged; a run
# killed outright leaves its marker, and while that marker's process is gone vbw status and vbw
# next name the plan, say its plan done did not finish and give the command to run it again.

# held_start_signals ARGS...: held_start with INT and HUP at their defaults (bats starts
# background jobs with INT ignored, and a signal ignored at entry cannot be trapped).
held_start_signals() {
  touch "$R293_BAR/hold"
  perl -e '$SIG{INT} = $SIG{HUP} = "DEFAULT"; exec { $ARGV[0] } @ARGV' "$VBW" "$@" > "$TEST_ROOT/run1.out" 2>&1 < /dev/null 3>&- &
  RUN1=$!
  wait_for "$R293_BAR/started" || { cat "$TEST_ROOT/run1.out"; return 1; }
}
plan_status() { jq -r --arg p "$1" '.plans[] | select(.id == $p) | .status' .vbw/record.json; }
# says_unfinished OUTPUT: OUTPUT names P1.1, says its plan done did not finish and gives the
# command to run it again.
says_unfinished() {
  [[ "$1" == *"P1.1"* && "$1" == *"did not finish"* && "$1" == *"vbw plan done P1.1"* ]]
}

@test "R348 refusal: a refusal of plan done names the plan, says why and ends with a Next: line, and leaves no unfinished report" {
  echo "# not committed" >> src/pay.sh
  run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [[ "$output" == "vbw: P1.1 "* ]] || { echo "no reason naming P1.1: $output"; false; }
  printf '%s\n' "$output" | grep -q '^Next: ' || { echo "no Next: line: $output"; false; }
  run "$VBW" plan "done" P9.9 < /dev/null
  [ "$status" -ne 0 ] && [[ "$output" == *"P9.9"* ]] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -q '^Next: ' || { echo "no Next: line: $output"; false; }
  run "$VBW" status < /dev/null
  ! says_unfinished "$output" || { echo "a refused plan done is reported as unfinished: $output"; false; }
}

@test "R348 failure: a plan done whose own step fails stops with a refusal naming the plan and a Next: line, never only the step's error, and the plan is unchanged" {
  # The shim jq (setup_file) refuses plan done's red-first program, a step after the checks passed.
  PATH="$BATS_FILE_TMPDIR/shim:$PATH" run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -q '^vbw: .*P1\.1' || { echo "no refusal naming P1.1: $output"; false; }
  printf '%s\n' "$output" | grep -q '^Next: ' || { echo "no Next: line: $output"; false; }
  [ "$(plan_status P1.1)" = planned ] || { echo "P1.1 is $(plan_status P1.1)"; false; }
}

@test "R348 stop: a plan done told to stop (TERM, INT, HUP) says it was stopped and the plan is unchanged, exits non-zero and leaves the plan's status as it was" {
  local sig rc
  for sig in TERM INT HUP; do
    rm -f "$R293_BAR/started"
    held_start_signals plan "done" P1.1
    kill -"$sig" "$RUN1"
    rc=0
    wait "$RUN1" || rc=$?
    RUN1=
    [ "$rc" -ne 0 ] || { echo "$sig: exit 0: $(cat "$TEST_ROOT/run1.out")"; false; }
    grep -q 'P1\.1.*stopped' "$TEST_ROOT/run1.out" || { echo "$sig: not said stopped: $(cat "$TEST_ROOT/run1.out")"; false; }
    grep -q 'unchanged' "$TEST_ROOT/run1.out" || { echo "$sig: not said unchanged: $(cat "$TEST_ROOT/run1.out")"; false; }
    [ "$(plan_status P1.1)" = planned ] || { echo "$sig: P1.1 is $(plan_status P1.1)"; false; }
  done
}

@test "R348 stop checks: a plan done told to stop while its checks run says so, leaves the plan planned, and keeps the check that finished (the next plan done reuses it and runs only the other)" {
  # R1 gets a second check, C3, that passes at once and marks it ran; C1 is held, so TERM
  # arrives with C3 finished and C1 still running.
  printf ': > "$R293_BAR/c3"\n' > tests/ok.sh
  git add tests/ok.sh && git commit -q -m "test(shop): c3"
  jq '.checks += [{id: "C3", req: "R1", run: ["sh", "tests/ok.sh"], files: ["tests/ok.sh"]}] | .protected = ((.protected + ["tests/ok.sh"]) | sort)' .vbw/record.json > .vbw/record.tmp && mv .vbw/record.tmp .vbw/record.json
  "$VBW" approve > /dev/null
  held_start_signals plan "done" P1.1
  wait_for "$R293_BAR/c3"
  local rc=0
  kill -TERM "$RUN1"
  wait "$RUN1" || rc=$?
  RUN1=
  [ "$rc" -ne 0 ] || { echo "exit 0: $(cat "$TEST_ROOT/run1.out")"; false; }
  grep -q 'P1\.1.*stopped' "$TEST_ROOT/run1.out" || { echo "not said stopped: $(cat "$TEST_ROOT/run1.out")"; false; }
  grep -q 'unchanged' "$TEST_ROOT/run1.out" || { echo "not said unchanged: $(cat "$TEST_ROOT/run1.out")"; false; }
  [ "$(plan_status P1.1)" = planned ] || { echo "P1.1 is $(plan_status P1.1)"; false; }
  rm -f "$R293_BAR/c3" "$R293_BAR/hold"
  touch "$R293_BAR/go"
  run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ ! -e "$R293_BAR/c3" ] || { echo "C3 ran again: $output"; false; }
  [[ "$output" == *"checks: 1 ran, 1 reused"* ]] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -q 'C3 .*reused' || { echo "$output"; false; }
}

@test "R348 killed: a plan done killed outright leaves the plan unchanged; vbw status and vbw next say it did not finish, and a later plan done that passes removes that" {
  held_start_signals plan "done" P1.1
  kill -KILL "$RUN1"
  wait "$RUN1" 2> /dev/null || true
  RUN1=
  touch "$R293_BAR/go"
  rm -f "$R293_BAR/hold"
  [ "$(plan_status P1.1)" = planned ] || { echo "P1.1 is $(plan_status P1.1)"; false; }
  run "$VBW" status < /dev/null
  [ "$status" -eq 0 ] && says_unfinished "$output" || { echo "vbw status: $output"; false; }
  run "$VBW" next --json < /dev/null
  [ "$status" -eq 0 ] && says_unfinished "$output" || { echo "vbw next: $output"; false; }
  run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  run "$VBW" status < /dev/null
  ! says_unfinished "$output" || { echo "still reported after a plan done that passed: $output"; false; }
  run "$VBW" next --json < /dev/null
  ! says_unfinished "$output" || { echo "still reported after a plan done that passed: $output"; false; }
}

@test "R348 running: a plan done still running is reported as running, not as unfinished, and a finished one leaves no report" {
  held_start_signals plan "done" P1.1
  run "$VBW" status < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -q 'P1\.1.*running' || { echo "not reported as running: $output"; false; }
  ! says_unfinished "$output" || { echo "a running plan done is reported as unfinished: $output"; false; }
  touch "$R293_BAR/go"
  wait "$RUN1" || { cat "$TEST_ROOT/run1.out"; false; }
  RUN1=
  run "$VBW" status < /dev/null
  ! printf '%s\n' "$output" | grep -q 'P1\.1.*running' || { echo "still reported as running: $output"; false; }
  ! says_unfinished "$output" || { echo "a finished plan done is reported as unfinished: $output"; false; }
}

# R349 (T339): vbw plan done reuses a check's fresh result as a proof does, through the
# proof's own reuse rules (lib/proofreuse.sh), says what it reused and ran, and keeps the
# results it ran where vbw prove and vbw fix done look for them. C1's runs are counted in
# R293_BAR/runs.

@test "R349 reuse: after a proof passed C1, plan done runs no check again, says it reused one (C1) and ran none" {
  "$VBW" prove < /dev/null > /dev/null
  [ "$(runs)" -eq 1 ]
  run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -eq 0 ] && [[ "$output" == *"P1.1 done"* ]] || { echo "$output"; false; }
  [ "$(runs)" -eq 1 ] || { echo "C1 ran again: $(runs) runs: $output"; false; }
  [[ "$output" == *"checks: 0 ran, 1 reused"* ]] || { echo "no counts: $output"; false; }
  printf '%s\n' "$output" | grep -q 'C1 .*reused' || { echo "the reused check is not named: $output"; false; }
}

@test "R349 rerun: a check that failed last time, or whose read file changed since it passed, runs again" {
  touch "$R293_BAR/red"
  "$VBW" prove < /dev/null > /dev/null || true
  rm -f "$R293_BAR/red"
  [ "$(runs)" -eq 1 ]
  run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(runs)" -eq 2 ] || { echo "C1 that failed last time did not run: $(runs) runs: $output"; false; }
  [[ "$output" == *"checks: 1 ran, 0 reused"* ]] || { echo "$output"; false; }
  # A read file of C1 changes: C1 runs again.
  printf 'echo paid\n# second\n' > src/pay.sh
  "$VBW" commit P1.1 "fix(pay): second" > /dev/null
  run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(runs)" -eq 3 ] || { echo "C1 whose read file changed did not run: $(runs) runs: $output"; false; }
}

@test "R349 kept: the results plan done ran are kept where vbw prove looks, so the next proof reuses them" {
  run "$VBW" plan "done" P1.1 < /dev/null
  [ "$status" -eq 0 ] && [ "$(runs)" -eq 1 ] || { echo "$(runs) runs: $output"; false; }
  run "$VBW" prove < /dev/null
  [ "$(runs)" -eq 1 ] || { echo "the proof ran C1 again: $(runs) runs: $output"; false; }
  printf '%s\n' "$output" | grep -q 'C1 pass .*reused' || { echo "$output"; false; }
}

@test "R349 shared: plan done judges and keeps reuse through lib/proofreuse.sh, with no fingerprint rule of its own" {
  local body
  body=$(sed -n '/^cmd_plan() {/,/^}/p' "$PLUGIN_ROOT/lib/cmd-plan.sh")
  for f in "$PLUGIN_ROOT"/lib/plan-*.sh; do [ -f "$f" ] && body="$body"$'\n'"$(cat "$f")"; done
  printf '%s\n' "$body" | grep -q 'proofreuse_judge' || { echo "plan done does not judge reuse through proofreuse_judge"; false; }
  printf '%s\n' "$body" | grep -q 'proofreuse_save' || { echo "plan done does not keep its results through proofreuse_save"; false; }
  ! printf '%s\n' "$body" | grep -qE 'proofreuse_(diffs|tree_diff|rule)([^A-Za-z_]|$)' || { echo "plan done applies reuse rules of its own"; false; }
}
