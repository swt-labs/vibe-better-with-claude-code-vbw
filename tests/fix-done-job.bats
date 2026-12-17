#!/usr/bin/env bats
# R316 (T314, T302; docs/proof.md, docs/workflows.md): a fix round's re-check runs to its end
# however long it takes. vbw fix done --start ID... starts the round's vbw fix done as a job the
# kernel owns, not tied to the shell or the process that started it, and answers its state as
# one JSON line after a bounded wait; vbw fix done --wait [JOB] waits once more, as long at most;
# vbw run state carries the same state. The job records its fixes itself. A second start for a
# fix of a running job, or the plain vbw fix done of it, is refused; a job whose process is gone
# before it recorded its end is reported gone with the command that runs it again; vbw run end
# waits for the job's end; vbw next names a running or gone job's command. The job keeps
# vbw fix done's own behaviour. L1: the kernel on a fixture project.
#
# The shop: three finished requirements, R1 (C1), R2 (C2), R3 (C3), two open fixes F1 (R2) and
# F2 (R3), a fix run open in session s1. C1 counts its runs in $RUNS, notes its own priority in
# $BAR/nice and, while $BAR/hold exists, marks $BAR/started and waits for $BAR/go: a re-check
# held as long as the test needs, so no wait in these tests is a guess of time.

load helper
load fixture-helper

shop() {
  vbw_setup
  vbw_git_project
  export RUNS="$TEST_ROOT/runs" BAR="$TEST_ROOT/bar"
  mkdir -p "$RUNS" "$BAR" tests src
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer gets a receipt\n- R3 [auto] A customer can be refunded\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  cat > tests/pay.sh << 'SH'
echo run >> "$RUNS/C1"
printf 'C1 %s\n' "$(ps -o nice= -p $$ | tr -d ' ')" >> "$BAR/nice"
if [ -f "$BAR/hold" ]; then
  : > "$BAR/started"
  i=0
  while [ ! -f "$BAR/go" ] && [ "$i" -lt 1200 ]; do sleep 0.1; i=$((i + 1)); done
fi
grep -qx paid src/pay.txt
SH
  printf 'echo run >> "$RUNS/C2"\ngrep -qx sent src/receipt.txt\n' > tests/receipt.sh
  printf 'echo run >> "$RUNS/C3"\ngrep -qx refunded src/refund.txt || { echo "the refund is missing"; exit 1; }\n' > tests/refund.sh
  jq -n '{phases: [{id: "P1", title: "Checkout", reqs: ["R1", "R2"], tier: "standard"},
                   {id: "P2", title: "After sales", reqs: ["R3"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt", "src/ledger.txt"]},
            {id: "P1.2", phase: "P1", title: "Receipt", reqs: ["R2"], files: ["src/receipt.txt", "src/pay.txt"]},
            {id: "P2.1", phase: "P2", title: "Refund", reqs: ["R3"], files: ["src/refund.txt", "src/ledger.txt"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]},
             {id: "C2", req: "R2", run: ["sh", "tests/receipt.sh"], files: ["tests/receipt.sh"]},
             {id: "C3", req: "R3", run: ["sh", "tests/refund.sh"], files: ["tests/refund.sh"]}]}' | "$VBW" apply > /dev/null
  printf 'paid\n' > src/pay.txt && printf 'sent\n' > src/receipt.txt && printf 'refunded\n' > src/refund.txt
  printf 'l\n' > src/ledger.txt
  git add -A && git commit -q -m "feat: built"
  jq '.plans[].status = "done"
    | .fixes = [{id: "F1", req: "R2", attempts: 0, status: "open", note: "a"},
                {id: "F2", req: "R3", attempts: 0, status: "open", note: "b"}]' .vbw/record.json > "$TEST_ROOT/edit.json"
  cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  "$VBW" approve > /dev/null
  VBW_SESSION_ID=s1 "$VBW" run start fix F1 F2 > /dev/null
}

setup_file() { fixture_build shop shop; }
setup() {
  fixture_copy shop
  export VBW_SESSION_ID=s1
  : > "$BAR/nice"
  BASE=$(sh -c 'ps -o nice= -p $$' | tr -d ' ')
}
teardown() {
  touch "$BAR/go" 2> /dev/null || true
  # A job still running is waited for (one bounded wait), so the folder is not removed under it.
  "$VBW" fix done --wait < /dev/null > /dev/null 2>&1 || true
  # A unit left by a job whose process was killed ends on its own once released and may still be
  # writing into the folder: removing it is retried until the unit has gone.
  local i
  for ((i = 0; i < 100; i++)); do rm -rf "$TEST_ROOT" 2> /dev/null && break; sleep 0.1; done
  vbw_teardown
}
teardown_file() { fixture_teardown; }

# wait_for FILE: wait (up to 60 s) until FILE exists.
wait_for() {
  local i
  for ((i = 0; i < 600; i++)); do [ -e "$1" ] && return 0; sleep 0.1; done
  echo "never appeared: $1"
  return 1
}
runs() { if [ -f "$RUNS/$1" ]; then wc -l < "$RUNS/$1" | tr -d ' '; else printf 0; fi; }
fix_status() { jq -r --arg f "$1" '.fixes[] | select(.id == $f) | .status' .vbw/record.json; }
# held_start [ARGS...]: vbw fix done --start F1 F2 with C1 held and a wait of 0 seconds; JOB is
# the job's id, once C1 has started.
held_start() {
  : > "$BAR/hold"
  ANSWER=$(VBW_FIX_WAIT_SECONDS=0 "$VBW" fix done --start F1 F2 < /dev/null) || { echo "the start failed: $ANSWER"; return 1; }
  JOB=$(printf '%s' "$ANSWER" | jq -er '.job') || { echo "no job in: $ANSWER"; return 1; }
  wait_for "$BAR/started"
}
# finish: release C1 and wait for the job's end; ANSWER is the finished state.
finish() {
  touch "$BAR/go"
  ANSWER=$("$VBW" fix done --wait "$JOB" < /dev/null) || { echo "the wait failed: $ANSWER"; return 1; }
  printf '%s' "$ANSWER" | jq -e '.state == "finished"' > /dev/null || { echo "not finished: $ANSWER"; return 1; }
}

@test "R316 job start: --start answers the job's state as one JSON line at the end of its wait while the re-check still runs, with its progress; the job then ends by itself and records the fixes" {
  # One check at a time: while C1 is held it keeps the only place, so nothing else runs and the
  # job's count cannot move under the test (below).
  "$VBW" config set check_jobs 1 > /dev/null
  held_start
  [ "$(printf '%s\n' "$ANSWER" | wc -l | tr -d ' ')" = 1 ] || { echo "$ANSWER"; false; }
  printf '%s' "$ANSWER" | jq -e --arg j "$JOB" '.state == "running" and .fixes == ["F1", "F2"] and .slice == 0
    and .next == "vbw fix done --wait \($j)" and (.pid | type == "number")' > /dev/null || { echo "$ANSWER"; false; }
  run env VBW_FIX_WAIT_SECONDS=0 "$VBW" fix done --wait "$JOB" < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.state == "running" and (.units.total | type == "number" and . >= 1) and (.units.done | type == "number")
    and .units.done < .units.total' > /dev/null || { echo "$output"; false; }
  # The progress is the job's own count of finished units (proofsteps' file for its pid): one more
  # finished unit shows as one more done. With C1 held in the only place no other unit runs, so the
  # count the test writes is the one the job holds. (2026-12-06: written while C2 or C3 still ran,
  # the job added to it and answered 3 done of 3 with C1 held; waiting for C2 and C3 instead never
  # ended inside a proof, whose machine-wide limit left the job one place, taken by C1.)
  local pid
  pid=$(printf '%s' "$ANSWER" | jq -r .pid)
  [ -f ".vbw/runtime/proofsteps.$pid.count" ] || { echo "no count file for the job's pid $pid"; ls .vbw/runtime; false; }
  printf '2\n' > ".vbw/runtime/proofsteps.$pid.count"
  output=$(VBW_FIX_WAIT_SECONDS=0 "$VBW" fix done --wait "$JOB" < /dev/null)
  printf '%s' "$output" | jq -e '.units.done == 2' > /dev/null || { echo "$output"; false; }
  finish
  printf '%s' "$ANSWER" | jq -e '(.closed | sort) == ["F1", "F2"] and .open == [] and .approval == [] and .exit == 0
    and .recorded == {"F1": true, "F2": true}' > /dev/null || { echo "$ANSWER"; false; }
  [ "$(fix_status F1)" = fixed ] && [ "$(fix_status F2)" = fixed ]
}

@test "R316 job outlives its starter: the starter's whole process group killed during its wait, the job runs to its end and records every fix" {
  : > "$BAR/hold"
  local starter
  set -m
  "$VBW" fix done --start F1 F2 < /dev/null > "$TEST_ROOT/start.out" 2>&1 &
  starter=$!
  set +m
  wait_for "$BAR/started"
  kill -KILL -- "-$starter"
  wait "$starter" 2> /dev/null || true
  touch "$BAR/go"
  run "$VBW" fix done --wait < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.state == "finished" and (.closed | sort) == ["F1", "F2"]' > /dev/null || { echo "$output"; false; }
  [ "$(fix_status F1)" = fixed ] && [ "$(fix_status F2)" = fixed ]
  [ "$(runs C1)" = 1 ] || { echo "C1 ran $(runs C1) times"; false; }
}

@test "R316 job slice: each wait is 300 seconds at most whatever VBW_FIX_WAIT_SECONDS asks, shorter when it asks less, and says how long it could wait" {
  run env VBW_FIX_WAIT_SECONDS=100000 "$VBW" fix done --start F1 F2 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.state == "finished" and .slice == 300' > /dev/null || { echo "$output"; false; }
  local job
  job=$(printf '%s' "$output" | jq -r .job)
  run "$VBW" fix done --wait "$job" < /dev/null
  printf '%s' "$output" | jq -e '.state == "finished" and .slice == 300' > /dev/null || { echo "$output"; false; }
  run env VBW_FIX_WAIT_SECONDS=7 "$VBW" fix done --wait "$job" < /dev/null
  printf '%s' "$output" | jq -e '.slice == 7' > /dev/null || { echo "$output"; false; }
  run env VBW_FIX_WAIT_SECONDS=301 "$VBW" fix done --wait "$job" < /dev/null
  printf '%s' "$output" | jq -e '.slice == 300' > /dev/null || { echo "$output"; false; }
  run env VBW_FIX_WAIT_SECONDS=1000 "$VBW" fix done --wait "$job" < /dev/null
  printf '%s' "$output" | jq -e '.slice == 300' > /dev/null || { echo "$output"; false; }
  run env VBW_FIX_WAIT_SECONDS=soon "$VBW" fix done --wait "$job" < /dev/null
  printf '%s' "$output" | jq -e '.slice == 300' > /dev/null || { echo "$output"; false; }
}

@test "R316 job finished: each fix closed, open with its reason or waiting for approval, as the plain vbw fix done judges it, and a non-zero exit when one could not close" {
  printf 'dirty\n' >> src/refund.txt
  run env VBW_FIX_WAIT_SECONDS=300 "$VBW" fix done --start F1 F2 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.state == "finished" and .closed == ["F1"] and .exit != 0
    and (.open | length == 1 and .[0].fix == "F2" and (.[0].reason | contains("uncommitted changes in: src/refund.txt")))
    and .recorded == {"F1": true, "F2": false}' > /dev/null || { echo "$output"; false; }
  [ "$(fix_status F1)" = fixed ] && [ "$(fix_status F2)" = open ]
}

@test "R316 job once: a second start for a fix of a running job, or a plain vbw fix done of it, is refused naming the job and its wait; no check runs twice" {
  held_start
  run "$VBW" fix done --start F2 < /dev/null
  [ "$status" -ne 0 ] || { echo "a second start ran: $output"; false; }
  [[ "$output" == *"$JOB"* && "$output" == *"Next: wait for it: vbw fix done --wait $JOB"* ]] || { echo "$output"; false; }
  run "$VBW" fix done F1 < /dev/null
  [ "$status" -ne 0 ] || { echo "a plain fix done ran: $output"; false; }
  [[ "$output" == *"$JOB"* && "$output" == *"vbw fix done --wait $JOB"* ]] || { echo "$output"; false; }
  finish
  [ "$(runs C1)" = 1 ] || { echo "C1 ran $(runs C1) times"; false; }
}

@test "R316 job gone: a job whose process is gone before it recorded its end is answered gone, by --wait and vbw run state, with the command that runs it again, which then runs" {
  held_start
  local pid
  pid=$(printf '%s' "$ANSWER" | jq -r .pid)
  kill -KILL "$pid"
  while kill -0 "$pid" 2> /dev/null; do :; done
  run "$VBW" fix done --wait "$JOB" < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.state == "gone" and .next == "vbw fix done --start F1 F2"' > /dev/null || { echo "$output"; false; }
  run "$VBW" run state F1 F2 < /dev/null
  printf '%s' "$output" | jq -e '.recorded == {"F1": false, "F2": false} and .fixdone.state == "gone" and .fixdone.next == "vbw fix done --start F1 F2"' > /dev/null || { echo "$output"; false; }
  [ "$(fix_status F1)" = open ] && [ "$(fix_status F2)" = open ]
  touch "$BAR/go"
  rm -f "$BAR/hold"
  run env VBW_FIX_WAIT_SECONDS=300 "$VBW" fix done --start F1 F2 < /dev/null
  printf '%s' "$output" | jq -e '.state == "finished" and (.closed | sort) == ["F1", "F2"]' > /dev/null || { echo "$output"; false; }
}

@test "R316 job run end: vbw run end refuses while the job runs, naming it and its wait; after the job's end it ends the run with every fix recorded" {
  held_start
  run "$VBW" run end < /dev/null
  [ "$status" -ne 0 ] || { echo "the run ended under a running job: $output"; false; }
  [[ "$output" == *"$JOB"* && "$output" == *"vbw fix done --wait $JOB"* ]] || { echo "$output"; false; }
  jq -e '.lease != null' .vbw/record.json > /dev/null || { echo "the lease is gone"; false; }
  finish
  run "$VBW" run end < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.lease == null and ([.fixes[] | select(.status == "fixed")] | length) == 2' .vbw/record.json > /dev/null || { jq -c '{lease, fixes}' .vbw/record.json; false; }
  run "$VBW" run state F1 F2 < /dev/null
  printf '%s' "$output" | jq -e '.open == false and .recorded == {"F1": true, "F2": true} and .fixdone.state == "finished"' > /dev/null || { echo "$output"; false; }
}

@test "R316 job kept: the job is vbw fix done's own path: low priority, its output under .vbw/runtime with the opening line, a line per check and both count lines, and the next proof reuses what it ran" {
  run env VBW_FIX_WAIT_SECONDS=300 "$VBW" fix done --start F1 F2 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local out
  out=$(printf '%s' "$output" | jq -r '.output')
  [[ "$out" == .vbw/runtime/* ]] || { echo "the output is not under .vbw/runtime: $out"; false; }
  [ -f "$out" ] || { echo "no output file $out"; false; }
  grep -qE '^checks: [0-9]+ ran, [0-9]+ reused$' "$out" && grep -qE '^test files: [0-9]+ ran, [0-9]+ reused$' "$out" || { cat "$out"; false; }
  grep -qE '^C1 pass ' "$out" && grep -qx 'F1 fixed: vbw prove decides' "$out" || { cat "$out"; false; }
  local v
  v=$(awk '$1 == "C1" { print $2 }' "$BAR/nice" | head -1)
  [ -n "$v" ] && [ "$v" -gt "$BASE" ] || { echo "C1 ran at nice ${v:-none}, the test's shell is at $BASE"; false; }
  "$VBW" run end > /dev/null
  run "$VBW" prove < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(runs C1)" = 1 ] && [ "$(runs C2)" = 1 ] && [ "$(runs C3)" = 1 ] || { echo "C1 $(runs C1) C2 $(runs C2) C3 $(runs C3)"; false; }
}

@test "R316 job kept: a check the job ran that fails keeps its whole output, as the plain vbw fix done keeps it" {
  printf 'broken\n' > src/refund.txt && git commit -q -am "fix: break refund"
  run env VBW_FIX_WAIT_SECONDS=300 "$VBW" fix done --start F1 F2 < /dev/null
  printf '%s' "$output" | jq -e '.state == "finished" and any(.open[]; .fix == "F2" and (.reason | contains("broke finished work")))' > /dev/null || { echo "$output"; false; }
  local kept
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  kept=$(vbw_kernel '. "$VBW_LIB/checks.sh"; checks_kept check C3')
  [ -s "$kept" ] || { echo "no kept output at $kept"; false; }
}

@test "R316 job probe: the L2 sandbox probe of a job that outlives its starter is recorded as a decision" {
  jq -e 'any(.decisions[]; .text | test("^R316 sandbox probe \\(L2, Claude Code [0-9]+\\.[0-9]+\\.[0-9]+"))' "$REPO_ROOT/.vbw/record.json" > /dev/null \
    || { echo "no decision starting: R316 sandbox probe (L2, Claude Code X.Y.Z, ...): ..."; false; }
  # The job starts the way the probe measured it: its own process group (job control), hangup
  # ignored, no input, output to a file.
  local start want
  start=$(sed -n '/^fixjob_start()/,/^}/p' "$REPO_ROOT/plugin/lib/fixjob.sh")
  for want in 'set -m' "trap '' HUP" '< /dev/null > "$out" 2>&1'; do
    case "$start" in *"$want"*) ;; *) echo "the job's start no longer has: $want"; false ;; esac
  done
}

@test "R316 next: while the job runs, vbw next names it and its wait, never another fix round or vbw run end" {
  held_start
  run "$VBW" next --json < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e --arg j "$JOB" '.action == "run" and .detail.fixdone.state == "running" and .detail.fixdone.job == $j
    and (.instruction | contains("vbw fix done --wait \($j)")) and (.instruction | contains("vbw run end") | not)' > /dev/null || { printf '%s' "$output" | jq -c '{action, instruction, detail}'; false; }
}

@test "R316 next: a job whose process is gone is never shown running or passed: vbw next says it did not finish and gives the one command that runs it again" {
  held_start
  local pid
  pid=$(printf '%s' "$ANSWER" | jq -r .pid)
  kill -KILL "$pid"
  while kill -0 "$pid" 2> /dev/null; do :; done
  run "$VBW" next --json < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.detail.fixdone.state == "gone" and .detail.fixdone.next == "vbw fix done --start F1 F2"
    and (.instruction | contains("vbw fix done --start F1 F2"))' > /dev/null || { printf '%s' "$output" | jq -c '{action, instruction, detail}'; false; }
}

@test "R316 next: with no job, vbw next answers as before, with no fixdone in its detail" {
  run "$VBW" next --json < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.action == "run" and (.detail | has("fixdone") | not)' > /dev/null || { printf '%s' "$output" | jq -c '{action, detail}'; false; }
}

# R352 (T312): while vbw fix done's re-check runs, vbw status's now line and vbw status --json
# show the re-check's own estimated finish, not the estimate of the fix step that opened the
# lease; once the re-check has ended the fix step's estimate is shown again. Here a fix step
# has taken 3 hours and a proof of these three checks 10 minutes.

# hhmm ISO: the local clock time (HH:MM) of the ISO time, as the now line words it.
hhmm() { jq -rn --arg t "$1" '$t | fromdate | localtime | strftime("%H:%M")'; }
epoch() { jq -rn --arg t "$1" '$t | fromdate'; }

@test "R352 status: while the re-check runs, the now line and --json show its own estimate, not the fix step's; after it ends, the fix step's again" {
  export TZ=Europe/Lisbon
  local steps fixend recheck st now
  steps="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/steps.json"
  mkdir -p "$(dirname "$steps")"
  jq -n '{steps: ([range(0; 5) | {kind: "fix", run: "fix-\(.)", started_at: "2026-12-01T00:00:00Z", ended_at: "2026-12-01T03:00:00Z", seconds: 10800, parts: 2}]
    + [range(0; 5) | {kind: "proof", run: "proof-\(.)", started_at: "2026-12-01T05:00:00Z", ended_at: "2026-12-01T05:10:00Z", seconds: 600, parts: 3,
        units: [{name: "check:C1", seconds: 200}, {name: "check:C2", seconds: 200}, {name: "check:C3", seconds: 200}]}])}' > "$steps"
  # The fix step opens again, so its estimate comes from this history.
  jq '.lease = null' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/step.json
  "$VBW" run start fix F1 F2 > /dev/null
  fixend=$("$VBW" status --json < /dev/null | jq -r '.step.end')
  [ "$fixend" != null ] || { echo "the fix step has no estimate"; false; }
  held_start
  st=$("$VBW" status --json < /dev/null)
  recheck=$(printf '%s' "$st" | jq -r '.step.end')
  [ "$recheck" != null ] && [ "$(epoch "$recheck")" -lt $(($(epoch "$fixend") - 3600)) ] \
    || { echo "--json shows the fix step's end ($fixend), not the re-check's: $(printf '%s' "$st" | jq -c .step)"; false; }
  now=$("$VBW" status < /dev/null | grep '^now: ')
  [[ "$now" == *"until around $(hhmm "$recheck")"* ]] || { echo "the now line does not show the re-check's end $(hhmm "$recheck"): $now"; false; }
  [[ "$now" != *"until around $(hhmm "$fixend")"* ]] || { echo "the now line shows the fix step's end: $now"; false; }
  finish
  st=$("$VBW" status --json < /dev/null)
  [ "$(epoch "$(printf '%s' "$st" | jq -r '.step.end')")" -gt $(($(epoch "$recheck") + 3600)) ] \
    || { echo "after the re-check the fix step's estimate is not shown again: $(printf '%s' "$st" | jq -c .step)"; false; }
}

# R353 (T316): vbw fix done --wait tells how long the job may go without progress: the longest
# timeout among the checks the job runs (300 s, the default, for a check without its own), and
# when its finished-unit count last moved, as the kernel recorded it. A job whose count has not
# moved for longer than that is answered stalled, with the command to run by hand; one still
# within it is answered running. The clock of the --wait is injected (VBW_NOW).

# check_timeout ID SECONDS: check ID gets its own timeout, approved.
check_timeout() {
  jq --arg c "$1" --argjson t "$2" '(.checks[] | select(.id == $c)).timeout = $t' .vbw/record.json > "$TEST_ROOT/edit.json"
  cp "$TEST_ROOT/edit.json" .vbw/record.json
  vbw_consent_contract
}
# side_by_side: three units at a time, so C2 and C3 finish while C1 is held, even inside another
# proof's unit (where the default is one at a time).
side_by_side() { "$VBW" config set check_jobs 3 > /dev/null; }
# settled: ANSWER is JOB's answer once every unit but the held C1 has finished (at most 60 s), so
# its count no longer moves.
settled() {
  local i
  for ((i = 0; i < 600; i++)); do
    ANSWER=$(VBW_FIX_WAIT_SECONDS=0 "$VBW" fix "done" --wait "$JOB" < /dev/null) || true
    printf '%s' "$ANSWER" | jq -e '.state == "running" and .units.total > 0 and .units.done == .units.total - 1' > /dev/null && return 0
    sleep 0.1
  done
  echo "the job never had all but the held unit done: $ANSWER"
  return 1
}
# wait_at ISO: one --wait of JOB, judged at the clock time ISO, with no wait of its own.
wait_at() { VBW_NOW=$1 VBW_FIX_WAIT_SECONDS=0 "$VBW" fix "done" --wait "$JOB" < /dev/null; }
# plus ISO SECONDS: ISO moved by SECONDS.
plus() { jq -rn --arg t "$1" --argjson s "$2" '$t | fromdate + $s | todate'; }

@test "R353 limit: a running job's answer gives the longest timeout among its checks as its stall limit and when its count last moved" {
  check_timeout C3 1200
  side_by_side
  held_start
  settled
  printf '%s' "$ANSWER" | jq -e '.stall.limit == 1200 and (.stall.moved_at | fromdate | type == "number")' > /dev/null \
    || { echo "no stall limit 1200 and time of the last move: $ANSWER"; false; }
}

@test "R353 stalled: a job whose count has not moved for longer than its limit (300, the default, for checks without their own) is answered stalled with the time it last moved and the command to run by hand; within the limit it is running" {
  side_by_side
  held_start
  settled
  local moved
  moved=$(printf '%s' "$ANSWER" | jq -r '.stall.moved_at')
  printf '%s' "$ANSWER" | jq -e '.stall.limit == 300' > /dev/null || { echo "the limit is not the default 300: $ANSWER"; false; }
  run wait_at "$(plus "$moved" 240)"
  [ "$status" -eq 0 ] && printf '%s' "$output" | jq -e '.state == "running"' > /dev/null || { echo "within the limit: $output"; false; }
  run wait_at "$(plus "$moved" 400)"
  printf '%s' "$output" | jq -e --arg m "$moved" --arg j "$JOB" '.state == "stalled" and .job == $j and .stall.moved_at == $m and .stall.limit == 300
    and (.next | type == "string" and length > 0)' > /dev/null || { echo "not answered stalled: $output"; false; }
}
