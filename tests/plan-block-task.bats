#!/usr/bin/env bats
# R324 (T227; docs/workflows.md): a Dev that cannot carry out a task of its plan blocks the
# plan naming that task: vbw plan block ID --task N REASON keeps the task's number with the
# block (plans[].blocked_task), refuses a task number the plan does not have, and a block with
# a reason and no task still works for causes that are not one task. vbw next's unblock
# action, vbw show plan and vbw status show the task's text and the reason; a blocked plan
# still stops only its dependents, and vbw plan reset clears the block and the named task.
# L1: the kernel on a fixture project.

load helper
load fixture-helper

block_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Pay", reqs: ["R1"], goal: "Pay", criteria: ["pay"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Payments", reqs: ["R1"], files: ["src/a.js"], after: [], tasks: ["write the payment form", "run the merge gates", "document the form"]},
            {id: "P1.2", phase: "P1", title: "Receipt", reqs: ["R1"], files: ["src/b.js"], after: ["P1.1"], tasks: ["receipt"]},
            {id: "P1.3", phase: "P1", title: "Refund", reqs: ["R1"], files: ["src/c.js"], after: [], tasks: ["refund"]}],
    checks: [{id: "C1", req: "R1", run: ["true"], files: []}],
    rules: [{req: "R1", text: "pays", check: "C1"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
}

setup_file() { fixture_build block block_project; }
setup() { fixture_copy block; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

@test "R324 block: vbw plan block ID --task N REASON keeps the task with the block; a task the plan does not have is refused with nothing changed; a block with no task still works; vbw plan reset clears the block and the named task" {
  run "$VBW" plan block P1.1 --task 2 "the merge gates need the main session's lane" < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.plans[] | select(.id == "P1.1") | .status == "blocked" and .note == "the merge gates need the main session'"'"'s lane" and .blocked_task == 2' .vbw/record.json \
    || { jq -c '.plans[] | select(.id == "P1.1")' .vbw/record.json; false; }
  local sum bad
  sum=$(cksum < .vbw/record.json)
  for bad in 4 0 -1 two; do
    run "$VBW" plan block P1.3 --task "$bad" "nothing" < /dev/null
    [ "$status" -ne 0 ] || { echo "accepted task $bad: $output"; false; }
    [[ "$output" == *"P1.3"* ]] || { echo "the refusal of task $bad does not name the plan: $output"; false; }
    [ "$(cksum < .vbw/record.json)" = "$sum" ] || { echo "the refused task $bad changed the record"; false; }
  done
  run "$VBW" plan block P1.3 --task 4 "nothing" < /dev/null
  [[ "$output" == *"no task 4"* ]] || { echo "the refusal does not say the plan has no task 4: $output"; false; }
  run "$VBW" plan block P1.3 --task < /dev/null
  [ "$status" -eq 2 ] || { echo "a --task with no number and no reason was not a usage error: $status $output"; false; }
  run "$VBW" plan block P1.3 "the API key is missing" < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.plans[] | select(.id == "P1.3") | .status == "blocked" and .note == "the API key is missing" and (has("blocked_task") | not)' .vbw/record.json
  run "$VBW" plan reset P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.plans[] | select(.id == "P1.1") | .status == "planned" and (has("note") | not) and (has("blocked_task") | not)' .vbw/record.json \
    || { jq -c '.plans[] | select(.id == "P1.1")' .vbw/record.json; false; }
}

@test "R324 block: the contract stays approved, with the same fingerprint, when a plan is blocked on a task: the block never asks for a new approval" {
  local before after
  before=$("$VBW" show contract < /dev/null | sed -n 1p)
  [[ "$before" == *"(approved)"* ]] || { echo "$before"; false; }
  "$VBW" plan block P1.1 --task 2 "the merge gates need the main session's lane" > /dev/null
  after=$("$VBW" show contract < /dev/null | sed -n 1p)
  [ "$after" = "$before" ] || { echo "before: $before"; echo "after:  $after"; false; }
  [[ "$after" == *"(approved)"* ]] || { echo "$after"; false; }
}

@test "R324 block shown: vbw next's unblock action, vbw show plan and vbw status show the named task's text and the reason" {
  "$VBW" plan block P1.1 --task 2 "the merge gates need the main session's lane" > /dev/null
  "$VBW" plan block P1.3 "the API key is missing" > /dev/null
  local next
  next=$("$VBW" next --json < /dev/null)
  [ "$(printf '%s' "$next" | jq -r .action)" = unblock ] || { echo "$next"; false; }
  printf '%s' "$next" | jq -e '.instruction | contains("run the merge gates") and contains("the merge gates need the main session'"'"'s lane") and contains("the API key is missing")' > /dev/null \
    || { printf '%s' "$next" | jq -r .instruction; false; }
  printf '%s' "$next" | jq -e '[.detail.blocked[] | select(.id == "P1.1")][0] | tostring | contains("run the merge gates")' > /dev/null \
    || { printf '%s' "$next" | jq -c .detail; false; }
  run "$VBW" show plan P1.1 < /dev/null
  [[ "$output" == *"task 2"* && "$output" == *"run the merge gates"* && "$output" == *"the merge gates need the main session's lane"* ]] || { echo "$output"; false; }
  run "$VBW" status < /dev/null
  [[ "$output" == *"P1.1"*"run the merge gates"* && "$output" == *"the merge gates need the main session's lane"* ]] || { echo "$output"; false; }
}

@test "R324 block shown: a plan blocked on a task stops only its dependents, and the build step names the task beside the plans it builds" {
  "$VBW" plan block P1.1 --task 2 "the merge gates need the main session's lane" > /dev/null
  local next
  next=$("$VBW" next --json < /dev/null)
  [ "$(printf '%s' "$next" | jq -c '[.action, .detail.plans]')" = '["build",["P1.3"]]' ] || { echo "$next"; false; }
  printf '%s' "$next" | jq -e '.instruction | contains("run the merge gates")' > /dev/null || { printf '%s' "$next" | jq -r .instruction; false; }
}

@test "R324 block: vbw apply, full or --patch, keeps the task a plan is blocked on, as it keeps the note" {
  "$VBW" plan block P1.1 --task 2 "the merge gates need the main session's lane" > /dev/null
  local doc
  doc=$(jq -nc '{phases: [{id: "P1", title: "Pay", reqs: ["R1"], goal: "Pay", criteria: ["pay"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Payments", reqs: ["R1"], files: ["src/a.js"], after: [], tasks: ["write the payment form", "run the merge gates", "document the form"]},
            {id: "P1.2", phase: "P1", title: "Receipt", reqs: ["R1"], files: ["src/b.js"], after: ["P1.1"], tasks: ["receipt"]},
            {id: "P1.3", phase: "P1", title: "Refund", reqs: ["R1"], files: ["src/c.js"], after: [], tasks: ["refund"]}],
    checks: [{id: "C1", req: "R1", run: ["true"], files: []}],
    rules: [{req: "R1", text: "pays", check: "C1"}]}')
  printf '%s' "$doc" | jq -c '{plans, checks, rules}' | "$VBW" apply --patch > /dev/null
  jq -e '.plans[] | select(.id == "P1.1") | .status == "blocked" and .blocked_task == 2' .vbw/record.json || { jq -c '.plans[0]' .vbw/record.json; false; }
  printf '%s' "$doc" | "$VBW" apply > /dev/null
  jq -e '.plans[] | select(.id == "P1.1") | .status == "blocked" and .blocked_task == 2' .vbw/record.json || { jq -c '.plans[0]' .vbw/record.json; false; }
  run "$VBW" show plan P1.1 < /dev/null
  [[ "$output" == *"run the merge gates"* ]] || { echo "$output"; false; }
}

@test "R324 block: vbw plan done on a plan blocked on a task completes it and clears the note and the task; vbw apply --patch with a shorter task list drops the task" {
  "$VBW" plan block P1.1 --task 2 "the merge gates need the main session's lane" > /dev/null
  local doc
  doc=$(jq -nc '{plans: [{id: "P1.1", phase: "P1", title: "Payments", reqs: ["R1"], files: ["src/a.js"], after: [], tasks: ["pay"]}]}')
  printf '%s' "$doc" | "$VBW" apply --patch > /dev/null
  jq -e '.plans[] | select(.id == "P1.1") | .status == "blocked" and (has("blocked_task") | not)' .vbw/record.json || { jq -c '.plans[0]' .vbw/record.json; false; }
  "$VBW" plan block P1.1 --task 1 "again" > /dev/null
  mkdir -p src; echo x > src/a.js
  "$VBW" commit P1.1 "feat(P1.1): pay" src/a.js > /dev/null
  run "$VBW" plan done P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.plans[] | select(.id == "P1.1") | .status == "done" and (has("blocked_task") | not) and (has("note") | not)' .vbw/record.json || { jq -c '.plans[0]' .vbw/record.json; false; }
}

@test "R324 block: vbw apply of a plan with no task list drops the task a plan is blocked on and is accepted" {
  "$VBW" plan block P1.1 --task 2 "the merge gates need the main session's lane" > /dev/null
  local doc
  doc=$(jq -nc '{phases: [{id: "P1", title: "Pay", reqs: ["R1"], goal: "Pay", criteria: ["pay"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Payments", reqs: ["R1"], files: ["src/a.js"], after: []},
            {id: "P1.2", phase: "P1", title: "Receipt", reqs: ["R1"], files: ["src/b.js"], after: ["P1.1"], tasks: ["receipt"]},
            {id: "P1.3", phase: "P1", title: "Refund", reqs: ["R1"], files: ["src/c.js"], after: [], tasks: ["refund"]}],
    checks: [{id: "C1", req: "R1", run: ["true"], files: []}],
    rules: [{req: "R1", text: "pays", check: "C1"}]}')
  run "$VBW" apply <<< "$doc"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.plans[] | select(.id == "P1.1") | .status == "blocked" and (has("blocked_task") | not)' .vbw/record.json || { jq -c '.plans[0]' .vbw/record.json; false; }
}

@test "R324 block: vbw plan done on a plan that waits for a main-session check clears the note and the task it was blocked on" {
  local doc
  doc=$(jq -nc '{phases: [{id: "P1", title: "Pay", reqs: ["R1"], goal: "Pay", criteria: ["pay"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Payments", reqs: ["R1"], files: ["src/a.js"], after: [], tasks: ["write the payment form", "run the merge gates"]}],
    checks: [{id: "C1", req: "R1", run: ["true"], files: []}, {id: "C2", req: "R1", run: ["true"], files: [], main: true}],
    rules: [{req: "R1", text: "pays", check: "C1"}, {req: "R1", text: "the gates pass", check: "C2", main: true}]}')
  run "$VBW" apply <<< "$doc"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  "$VBW" plan block P1.1 --task 2 "the merge gates need the main session's lane" > /dev/null
  jq -e '.plans[] | select(.id == "P1.1") | .blocked_task == 2' .vbw/record.json > /dev/null
  git add -A && git commit -q -m "chore(vbw): plan" && "$VBW" approve > /dev/null
  mkdir -p src; echo x > src/a.js
  "$VBW" commit P1.1 "feat(P1.1): pay" src/a.js > /dev/null
  run "$VBW" plan done P1.1 < /dev/null
  jq -e '.plans[] | select(.id == "P1.1") | .status == "waiting" and (has("blocked_task") | not) and (has("note") | not)' .vbw/record.json || { echo "$output"; jq -c '.plans[0]' .vbw/record.json; false; }
}
