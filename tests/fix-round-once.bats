#!/usr/bin/env bats
# R182 (plugin/workflows/fixing.js, plugin/agents/dev.md, plugin/agents/lead.md):
# a fix round runs vbw fix done once, for every fix whose Dev reported done,
# after every Dev has returned. No Dev runs it: each commits its fix and checks
# it with vbw check on its own fixes' checks. A fix whose Dev was blocked or
# stopped is left out and named with its status; the result says which fixes
# closed and which stayed open; an agent that stops or a re-check that does not
# finish leaves the exact command to run by hand, and the round is not complete.
#
# R316 (T314, T302): the round's vbw fix done runs as a job the kernel owns. The
# workflow starts it with vbw fix done --start (an agent of its own, labelled
# "fix done", with or without a session) and, while the kernel says it is
# running, waits for it with vbw fix done --wait JOB, one agent per wait
# ("fix done wait N"), each command bounded by the kernel. Every agent returns
# the kernel's answer as printed (state); the workflow takes the round's end,
# and each fix's closed, open and approval, from that answer only. With a
# session the closing Lead then runs vbw run confirm, vbw run end and vbw run
# state. No prompt hands an agent the plain vbw fix done to run and wait on.
# L1, with stubbed agents (tests/helpers/run-workflow.js): no model runs.

load helper

RUN="$BATS_TEST_DIRNAME/helpers/run-workflow.js"
WF="$PLUGIN_ROOT/workflows/fixing.js"
DEV="$PLUGIN_ROOT/agents/dev.md"
LEAD="$PLUGIN_ROOT/agents/lead.md"
SKILL="$PLUGIN_ROOT/skills/vibe/SKILL.md"
DONE='{"status":"done","summary":"s","notes":[]}'
BLOCKED='{"status":"blocked","summary":"needs a decision","notes":[]}'

# The kernel's answers, as text (the agents return them in state).
# fin CLOSED OPEN [APPROVAL]: a finished job of J1; CLOSED a JSON array of ids, OPEN of {fix, reason}.
fin() {
  jq -nc --argjson c "$1" --argjson o "$2" --argjson a "${3:-[]}" '{job: "J1", fixes: (($c + [$o[].fix]) | sort), state: "finished",
    exit: (if ($o | length) > 0 then 1 else 0 end), closed: $c, open: $o, approval: $a,
    recorded: ([$c[] | {(.): true}] + [$o[] | {(.fix): false}] | add // {}), output: ".vbw/runtime/fixdone/J1/out", slice: 300} | tojson'
}
# running [DONE TOTAL]: J1 still running.
running() { jq -nc --argjson d "${1:-1}" --argjson t "${2:-3}" '{job: "J1", fixes: ["F1"], state: "running", pid: 4242, units: {done: $d, total: $t}, slice: 300, next: "vbw fix done --wait J1"} | tojson'; }
gone() { jq -nc --arg n "$1" '{job: "J1", fixes: ($n | ltrimstr("vbw fix done --start ") | split(" ")), state: "gone", slice: 300, next: $n} | tojson'; }
# answer STATE: a start or wait agent's answer carrying the kernel's STATE.
answer() { jq -nc --arg s "$1" '{state: $s, refused: []}'; }
# closing RECORDED: the closing Lead's answer whose vbw run state says the run ended and RECORDED.
closing() { jq -nc --argjson r "$1" '{ended: true, recorded: true, report: "all recorded; run ended", refused: [], state: ({open: false, recorded: $r} | tojson)}'; }
ALL_FOUR='{"F1":true,"F2":true,"F3":true,"F4":true}'

setup() { command -v node > /dev/null 2>&1 || skip "node is not installed"; }

# wf ARGS RESPONSES: the stubbed run of the fixing workflow, as JSON.
wf() { node "$RUN" "$WF" "$1" "$2"; }

# commands: every "vbw fix done --start F..." instruction in every prompt, as a JSON array of strings.
COMMANDS='[.calls[].prompt | scan("vbw fix done --start(?: F[0-9]+)+")]'

# three_groups RESPONSES [SESSION]: a round of three groups, every Dev answering as RESPONSES says.
three_groups() {
  local args='{"groups":[["F1","F3"],["F2"],["F4"]]}'
  [ -z "${2:-}" ] || args=$(jq -nc --arg s "$2" '{groups: [["F1","F3"],["F2"],["F4"]], session: $s}')
  wf "$args" "$1"
}

# all_done [START] [CLOSE]: every Dev done; the start agent answers START (default: all four closed).
all_done() {
  jq -nc --argjson d "$DONE" --argjson s "${1:-$(answer "$(fin '["F1","F2","F3","F4"]' '[]')")}" --argjson k "${2:-$(closing "$ALL_FOUR")}" \
    '{"F1+F3": $d, "F2": $d, "F4": $d, "fix done": $s, "close run": $k}'
}

@test "R182: three groups: the prompts hold exactly one instruction to start vbw fix done, naming every done fix" {
  run three_groups "$(all_done)" s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e "$COMMANDS"' | length == 1' > /dev/null || { printf '%s' "$output" | jq -c "$COMMANDS"; false; }
  printf '%s' "$output" | jq -e "$COMMANDS"'[0] | ltrimstr("vbw fix done --start ") | split(" ") | sort == ["F1","F2","F3","F4"]' > /dev/null \
    || { printf '%s' "$output" | jq -c "$COMMANDS"; false; }
}

@test "R182: the round's vbw fix done starts after every Dev has returned" {
  run three_groups "$(all_done)" s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '
    [.calls | to_entries[] | select(.value.opts.agentType == "vbw:dev") | .key] as $devs
    | [.calls | to_entries[] | select(.value.prompt | test("vbw fix done --start F[0-9]")) | .key] as $fd
    | ($devs | length) == 3 and ($fd | length) == 1 and $fd[0] > ($devs | max)' > /dev/null || { echo "$output"; false; }
}

@test "R182: with one group (N = 1) the round still starts vbw fix done exactly once" {
  run wf '{"groups":[["F1"]],"session":"s1"}' "$(jq -nc --argjson d "$DONE" --argjson s "$(answer "$(fin '["F1"]' '[]')")" --argjson k "$(closing '{"F1":true}')" '{"F1": $d, "fix done": $s, "close run": $k}')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e "$COMMANDS"' == ["vbw fix done --start F1"]' > /dev/null || { printf '%s' "$output" | jq -c "$COMMANDS"; false; }
}

@test "R182: with a session, the round's vbw fix done is started before the closing Lead, which runs vbw run confirm, then vbw run end" {
  run three_groups "$(all_done)" s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.calls[-1] as $c | $c.opts.label == "close run" and $c.opts.agentType == "vbw:lead"
    and ($c.prompt | contains("vbw fix done") | not)
    and (($c.prompt | index("vbw run confirm")) < ($c.prompt | index("vbw run end")))
    and ([.calls[] | .opts.label] | index("fix done")) < ([.calls[] | .opts.label] | index("close run"))' > /dev/null || { echo "$output"; false; }
}

@test "R182: without a session the round's vbw fix done still starts, by an agent of its own, before the workflow returns" {
  run three_groups "$(all_done)"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e "$COMMANDS"' | length == 1' > /dev/null || { printf '%s' "$output" | jq -c "$COMMANDS"; false; }
  printf '%s' "$output" | jq -e '.calls[-1].opts.label == "fix done" and .calls[-1].opts.agentType == "vbw:lead"
    and (.calls[-1].opts.schema | type == "object")
    and ([.calls[] | select(.opts.label == "close run")] | length == 0)
    and .result.complete == true and (.result.fixdone.closed | sort) == ["F1","F2","F3","F4"]' > /dev/null || { echo "$output"; false; }
}

@test "R182: no Dev is told to run vbw fix done: each commits its fix and checks it with vbw check on its own fixes' checks" {
  run three_groups "$(all_done)" s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '[.calls[] | select(.opts.agentType == "vbw:dev") | .prompt] as $p
    | ($p | length) == 3
    and all($p[]; (test("vbw fix done (--start |--wait )?F[0-9]") | not) and contains("Do not run vbw fix done")
      and test("commit"; "i") and contains("vbw check") and contains("only your fixes'"'"' checks")
      and contains("Do not run the project'"'"'s test command"))' > /dev/null || { echo "$output"; false; }
}

@test "R182: a blocked fix and a fix whose Dev stopped are left out of vbw fix done and named with their status" {
  run wf '{"groups":[["F1"],["F2"],["F3"]],"session":"s1"}' \
    "$(jq -nc --argjson d "$DONE" --argjson b "$BLOCKED" --argjson s "$(answer "$(fin '["F1"]' '[]')")" \
      '{"F1": $d, "F2": $b, "fix done": $s, "close run": {ended: true, recorded: false, report: "F2: not recorded (open); F3: not recorded (open)", refused: [], state: "{\"open\":false,\"recorded\":{\"F1\":true,\"F2\":false,\"F3\":false}}"}}')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e "$COMMANDS"' == ["vbw fix done --start F1"]' > /dev/null || { printf '%s' "$output" | jq -c "$COMMANDS"; false; }
  printf '%s' "$output" | jq -e '(.result.fixdone.left_out | sort_by(.fix)) == [{fix: "F2", status: "blocked"}, {fix: "F3", status: "interrupted"}]
    and (.calls[-1].prompt | contains("vbw run confirm F1 F2 F3"))
    and (.logs | any(contains("F2") and contains("blocked")) and any(contains("F3") and contains("interrupted")))
    and .result.complete == false' > /dev/null || { echo "$output"; false; }
}

@test "R182: when no Dev reported done, no vbw fix done starts" {
  run wf '{"groups":[["F1"],["F2"]],"session":"s1"}' \
    "$(jq -nc --argjson b "$BLOCKED" --arg s '{"open":false,"recorded":{"F1":false,"F2":false}}' '{"F1": $b, "F2": $b, "close run": {ended: true, recorded: false, report: "F1, F2 not recorded", refused: [], state: $s}}')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e "$COMMANDS"' == [] and ([.calls[] | select(.opts.label | startswith("fix done"))] | length == 0)' > /dev/null || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '(.result.fixdone.left_out | length) == 2 and .result.complete == false' > /dev/null || { echo "$output"; false; }
}

@test "R182: the result says which fixes closed and which stayed open, each open one with its reason, from the kernel's answer" {
  run three_groups "$(all_done "$(answer "$(fin '["F1","F3","F4"]' '[{"fix":"F2","reason":"F2 broke finished work: C3 fail"}]')")" "$(closing '{"F1":true,"F2":false,"F3":true,"F4":true}')")" s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '(.result.fixdone.closed | sort) == ["F1","F3","F4"]
    and .result.fixdone.open == [{fix: "F2", reason: "F2 broke finished work: C3 fail"}]
    and (.logs | any(contains("F2") and contains("broke finished work: C3 fail")))
    and .result.complete == false' > /dev/null || { echo "$output"; false; }
}

@test "R182: when the agent starting vbw fix done stops, the log gives the exact command to run by hand, and the round is not complete" {
  run three_groups "$(all_done 'null')" s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '[.logs[] | select(test("run by hand")) | scan("vbw fix done --start(?: F[0-9]+)+")] as $m
    | ($m | length) >= 1 and ($m[0] | ltrimstr("vbw fix done --start ") | split(" ") | sort) == ["F1","F2","F3","F4"]
    and .result.complete == false' > /dev/null || { echo "$output"; false; }
}

@test "R182: without a session, a stopped start agent or a job the kernel calls gone leaves the command to run by hand, and the round is not complete" {
  run three_groups "$(all_done 'null')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '([.logs[] | select(test("run by hand")) | scan("vbw fix done --start(?: F[0-9]+)+")] | length >= 1) and .result.complete == false' > /dev/null \
    || { echo "$output"; false; }
  run three_groups "$(all_done "$(answer "$(gone 'vbw fix done --start F1 F2 F3 F4')")")"
  printf '%s' "$output" | jq -e '([.logs[] | select(test("run by hand")) | scan("vbw fix done --start(?: F[0-9]+)+")] | length >= 1) and .result.complete == false' > /dev/null \
    || { echo "$output"; false; }
}

@test "R182: dev.md never tells the Dev to run vbw fix done: the workflow runs it once for the round" {
  local bad
  bad=$(grep -n 'vbw fix done' "$DEV" | grep -viE 'never|workflow|round' || true)
  [ -z "$bad" ] || { echo "lines telling the Dev to run vbw fix done: $bad"; false; }
}

@test "R182: dev.md names vbw check for a fixing Dev's own checks" {
  grep -qF 'vbw check' "$DEV"
}

@test "R182: the Lead's own Close a run instructions include the fix round's vbw fix done" {
  local section
  section=$(sed -n '/^## Close a run/,/^## /p' "$LEAD")
  printf '%s' "$section" | grep -q 'vbw fix done' || { echo "$section"; false; }
}

@test "R182: without a session, complete follows the plan: an open fix and a blocked Dev give the same value, true" {
  run wf '{"groups":[["F1"],["F2"]]}' "$(jq -nc --argjson d "$DONE" --argjson s "$(answer "$(fin '["F1"]' '[{"fix":"F2","reason":"uncommitted changes"}]')")" '{"F1": $d, "F2": $d, "fix done": $s}')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.result.fixdone.open == [{fix: "F2", reason: "uncommitted changes"}] and .result.complete == true' > /dev/null || { echo "$output"; false; }
  run wf '{"groups":[["F1"],["F2"]]}' "$(jq -nc --argjson d "$DONE" --argjson b "$BLOCKED" --argjson s "$(answer "$(fin '["F1"]' '[]')")" '{"F1": $d, "F2": $b, "fix done": $s}')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '(.result.fixdone.left_out | length) == 1 and .result.complete == true' > /dev/null || { echo "$output"; false; }
}

@test "R316 round: no prompt hands an agent the plain vbw fix done to run and wait on, and neither fixing.js nor lead.md speaks of the 10-minute limit or of a command moved to the background" {
  run three_groups "$(all_done)" s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '[.calls[].prompt | select(test("vbw fix done F[0-9]"))] | length == 0' > /dev/null \
    || { printf '%s' "$output" | jq -r '.calls[].prompt | select(test("vbw fix done F[0-9]"))'; false; }
  ! grep -nE '10.minute|background' "$WF" || false
  ! sed -n '/^## Close a run/,/^## /p' "$LEAD" | grep -nE '10.minute|background|time limit' || false
}

@test "R316 round: the workflow starts the re-check with vbw fix done --start, then waits with vbw fix done --wait JOB, one agent per wait, until the kernel says finished" {
  local r
  r=$(jq -nc --argjson d "$DONE" --argjson s "$(answer "$(running 0 3)")" --argjson w1 "$(answer "$(running 2 3)")" \
    --argjson w2 "$(answer "$(fin '["F1"]' '[]')")" --argjson k "$(closing '{"F1":true}')" \
    '{"F1": $d, "fix done": $s, "fix done wait 1": $w1, "fix done wait 2": $w2, "close run": $k}')
  run wf '{"groups":[["F1"]],"session":"s1"}' "$r"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '[.calls[] | .opts.label | select(startswith("fix done"))] == ["fix done", "fix done wait 1", "fix done wait 2"]
    and ([.calls[] | select(.opts.label | startswith("fix done wait")) | .prompt | contains("VBW_SESSION_ID=s1 vbw fix done --wait J1")] | all)
    and .result.complete == true and .result.fixdone.closed == ["F1"] and .result.fixdone.job == "J1"' > /dev/null || { printf '%s' "$output" | jq -c '{labels: [.calls[].opts.label], result, logs}'; false; }
}

@test "R316 round: every start and wait agent is a Lead on Haiku with the lead.close effort, asked for the kernel's answer as printed" {
  local r t='{"lead":{"close":"lead.close"},"dev":{"fix":"dev.fix"}}'
  r=$(jq -nc --argjson d "$DONE" --argjson s "$(answer "$(running)")" --argjson w1 "$(answer "$(fin '["F1"]' '[]')")" '{"F1": $d, "fix done": $s, "fix done wait 1": $w1}')
  for a in '{"groups":[["F1"]],"session":"s1"}' '{"groups":[["F1"]]}'; do
    run wf "$(jq -nc --argjson a "$a" --argjson t "$t" '$a + {effort: $t, models: {lead: "opus"}}')" "$r"
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    printf '%s' "$output" | jq -e '[.calls[] | select(.opts.label | startswith("fix done"))] | length == 2 and all(.[]; .opts.agentType == "vbw:lead"
      and .opts.model == "haiku" and .opts.effort == "lead.close" and (.opts.schema.required | index("state") != null)
      and (.prompt | test("exactly as printed")))' > /dev/null || { echo "$a: $output"; false; }
  done
}

@test "R316 round: the round's end comes from the kernel only: an agent claiming success while the kernel says running, or open, is not complete, and the log names the command that finishes the round" {
  local claim r
  claim=$(jq -nc --arg s "$(running)" '{state: $s, refused: [], fixdone: "ran", closed: ["F1"], open: [], report: "all closed"}')
  r=$(jq -nc --argjson d "$DONE" --argjson s "$claim" --argjson k "$(closing '{"F1":true}')" '{"F1": $d, "fix done": $s, "close run": $k}')
  run wf '{"groups":[["F1"]],"session":"s1"}' "$r"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.result.complete == false and ((.result.fixdone.closed | index("F1")) == null)
    and (.logs | any(contains("run by hand") and contains("VBW_SESSION_ID=s1 vbw fix done --wait J1")))' > /dev/null || { echo "$output"; false; }
  r=$(jq -nc --argjson d "$DONE" --argjson s "$(answer "$(fin '[]' '[{"fix":"F1","reason":"F1 broke finished work: C2 fail"}]')")" \
    --argjson k '{"ended":true,"recorded":true,"report":"all recorded; run ended","refused":[],"state":"{\"open\":false,\"recorded\":{\"F1\":false}}"}' \
    '{"F1": $d, "fix done": $s, "close run": $k}')
  run wf '{"groups":[["F1"]],"session":"s1"}' "$r"
  printf '%s' "$output" | jq -e '.result.complete == false and .result.fixdone.open[0].fix == "F1"' > /dev/null || { echo "$output"; false; }
}

@test "R316 round: lead.md's Close a run names the re-check's job: vbw fix done --start and vbw fix done --wait, each answer returned exactly as printed" {
  local section
  section=$(sed -n '/^## Close a run/,/^## /p' "$LEAD")
  printf '%s' "$section" | grep -qF 'vbw fix done --start' && printf '%s' "$section" | grep -qF 'vbw fix done --wait' \
    && printf '%s' "$section" | grep -q 'exactly as printed' || { echo "$section"; false; }
}

@test "R316 router: the vibe skill's fix and run steps follow the re-check's job: detail.fixdone and its next command, vbw fix done --wait until it finishes" {
  local fix runstep
  fix=$(sed -n '/^\*\*fix\*\*:/,/^\*\*prove\*\*:/p' "$SKILL")
  runstep=$(sed -n '/^\*\*run\*\*:/,/^$/p' "$SKILL")
  printf '%s' "$fix" | grep -qF 'vbw fix done --wait' || { echo "$fix"; false; }
  printf '%s' "$runstep" | grep -qF 'detail.fixdone' || { echo "$runstep"; false; }
}

@test "R316 round: an answer that is not finished but carries closed fixes closes none of them, and the round is not complete" {
  local s r
  s=$(jq -nc '{job: "J1", fixes: ["F1"], state: "gone", closed: ["F1"], open: [], approval: [], recorded: {F1: true}, slice: 300, next: "vbw fix done --start F1"} | tojson')
  r=$(jq -nc --argjson d "$DONE" --argjson s "$(answer "$s")" --argjson k "$(closing '{"F1":true}')" '{"F1": $d, "fix done": $s, "close run": $k}')
  run wf '{"groups":[["F1"]],"session":"s1"}' "$r"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.result.complete == false and .result.fixdone.closed == [] and .result.fixdone.open[0].fix == "F1"' > /dev/null || { echo "$output"; false; }
}

# R353 (T316): the workflow stops waiting on a re-check job the kernel answers stalled (its
# finished-unit count has not moved for longer than its slowest check's timeout, judged by the
# kernel from the time it recorded for the last move): its log names the job, the time the
# count last moved and the command to run by hand, and the round is not complete. A job that
# keeps making progress is waited on however long it takes: no cap on the number of waits.

# stalled: J1 answered stalled, its count last moved at 10:00 (UTC, Lisbon in winter).
stalled() { jq -nc '{job: "J1", fixes: ["F1"], state: "stalled", pid: 4242, units: {done: 1, total: 3}, stall: {limit: 300, moved_at: "2026-12-16T10:00:00Z"}, slice: 300, next: "vbw fix done --wait J1"} | tojson'; }

@test "R353 stalled: on a stalled answer the workflow stops waiting; its log names the job, the time its count last moved and the command to run by hand, and the round is not complete" {
  local r
  r=$(jq -nc --argjson d "$DONE" --argjson s "$(answer "$(running 1 3)")" --argjson w1 "$(answer "$(stalled)")" --argjson k "$(closing '{"F1":false}')" \
    '{"F1": $d, "fix done": $s, "fix done wait 1": $w1, "close run": $k}')
  TZ=Europe/Lisbon run wf '{"groups":[["F1"]],"session":"s1"}' "$r"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '[.calls[] | .opts.label | select(startswith("fix done"))] == ["fix done", "fix done wait 1"]' > /dev/null \
    || { echo "the workflow did not stop at the stalled answer:"; printf '%s' "$output" | jq -c '[.calls[] | .opts.label]'; false; }
  printf '%s' "$output" | jq -e '.logs | any(contains("J1") and contains("10:00") and contains("vbw fix done --wait J1"))' > /dev/null \
    || { echo "no log line names the job, the time of the last move and the command:"; printf '%s' "$output" | jq -c '.logs'; false; }
  printf '%s' "$output" | jq -e '.result.complete == false' > /dev/null || { printf '%s' "$output" | jq -c '.result'; false; }
}

@test "R353 progress: a job that keeps making progress is waited on however many waits it takes, and the round ends when the kernel says finished" {
  local r n=40
  r=$(jq -nc --argjson d "$DONE" --argjson n "$n" --argjson f "$(answer "$(fin '["F1"]' '[]')")" --argjson k "$(closing '{"F1":true}')" '
    def running($i): {state: ({job: "J1", fixes: ["F1"], state: "running", pid: 4242, units: {done: $i, total: ($n + 2)},
      stall: {limit: 300, moved_at: "2026-12-16T10:00:00Z"}, slice: 300, next: "vbw fix done --wait J1"} | tojson), refused: []};
    {"F1": $d, "fix done": running(0), "close run": $k}
    + ([range(1; $n) | {("fix done wait \(.)"): running(.)}] | add)
    + {("fix done wait \($n)"): $f}')
  run wf '{"groups":[["F1"]],"session":"s1"}' "$r"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e --argjson n "$n" '[.calls[] | .opts.label | select(startswith("fix done wait"))] | length == $n' > /dev/null \
    || { echo "the workflow stopped waiting on a job that made progress:"; printf '%s' "$output" | jq -c '[.calls[] | .opts.label]'; false; }
  printf '%s' "$output" | jq -e '.result.complete == true' > /dev/null || { printf '%s' "$output" | jq -c '.result, .logs'; false; }
}
