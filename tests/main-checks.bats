#!/usr/bin/env bats
# R324 (T227, D784; docs/workflows.md, docs/proof.md): a check can be marked to run in the
# main session ("main": true, for a check that needs a lane, lock or resource only the main
# session holds, such as a project's merge gates). vbw plan done of a plan whose requirement
# has one runs every other check it runs today, skips the main-session ones and records the
# plan waiting for the main session; its dependents and the next wave wait. After the wave
# vbw next answers main, naming the checks and the waiting plans, and the main session runs
# them with vbw check --main, each check once for the whole wave: all pass, the plans are
# done; one fails, its output is kept, the plans stay waiting and vbw next names it until a
# rerun passes. Under a run lease the guard refuses an agent's vbw check --main and its vbw
# check of a main-session check. L1: the kernel and the hooks on a fixture project; the gate
# check counts its runs in $HOME/gate.log (HOME is the test's own).

load helper
load fixture-helper

# R1 has a quick check a builder runs (C1) and the merge gate only the main session runs (C2,
# whose rule is marked for main-session trials); R2's plan comes after both plans of R1.
main_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A receipt prints\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests
  printf 'unpaid\n' > src/pay.txt
  printf 'none\n' > src/tax.txt
  printf 'none\n' > src/receipt.txt
  printf 'grep -qx paid src/pay.txt\n' > tests/c1.sh
  printf 'printf "ran\\n" >> "$HOME/gate.log"\ngrep -qx paid src/pay.txt && grep -qx ok src/tax.txt\n' > tests/gate.sh
  printf 'grep -qx printed src/receipt.txt\n' > tests/c3.sh
  git add -A && git commit -q -m "feat(shop): start"
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1", "R2"], goal: "g", criteria: ["c"]}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt"], after: [], tasks: ["pay"]},
            {id: "P1.3", phase: "P1", title: "Tax", reqs: ["R1"], files: ["src/tax.txt"], after: [], tasks: ["tax"]},
            {id: "P1.2", phase: "P1", title: "Receipt", reqs: ["R2"], files: ["src/receipt.txt"], after: ["P1.1", "P1.3"], tasks: ["receipt"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]},
             {id: "C2", req: "R1", run: ["sh", "tests/gate.sh"], files: ["tests/gate.sh"], main: true},
             {id: "C3", req: "R2", run: ["sh", "tests/c3.sh"], files: ["tests/c3.sh"]}],
    rules: [{req: "R1", text: "paying records paid", check: "C1"},
            {req: "R1", text: "the merge gates pass", check: "C2", main: true},
            {req: "R2", text: "the receipt prints", check: "C3"}]}' | "$VBW" apply > /dev/null
  jq 'del(.phases[].tier, .phases[].proposed, .phases[].reasons, .phases[].predicted)' .vbw/record.json > "$TEST_ROOT/e.json" && cat "$TEST_ROOT/e.json" > .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
}

setup_file() { fixture_build main main_project; }
setup() { fixture_copy main; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

gate_runs() { [ -f "$HOME/gate.log" ] && wc -l < "$HOME/gate.log" | tr -d ' ' || echo 0; }
status_of() { jq -r --arg p "$1" '.plans[] | select(.id == $p) | .status' .vbw/record.json; }
# build_wave [TAX]: P1.1 and P1.3 built in one run (src/tax.txt set to TAX, default ok),
# committed and recorded with vbw plan done; the run ends.
build_wave() {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 P1.3 > /dev/null
  printf 'paid\n' > src/pay.txt
  printf '%s\n' "${1:-ok}" > src/tax.txt
  "$VBW" commit P1.1 "feat(pay): pay" > /dev/null
  "$VBW" commit P1.3 "feat(tax): tax" > /dev/null
  run "$VBW" plan done P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "plan done P1.1: $output"; return 1; }
  run "$VBW" plan done P1.3 < /dev/null
  [ "$status" -eq 0 ] || { echo "plan done P1.3: $output"; return 1; }
  VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
}

@test "R324 mark: vbw apply keeps a check's main mark, vbw spec sync keeps it, and changing it needs the approval again" {
  jq -e '(.checks[] | select(.id == "C2") | .main == true) and (.checks[] | select(.id == "C1") | has("main") | not)' .vbw/record.json || { jq -c .checks .vbw/record.json; false; }
  jq -e '.requirements[] | select(.id == "R1") | (.rules[] | select(.check == "C2") | .main == true) and (.rules[] | select(.check == "C1") | has("main") | not)' .vbw/record.json || { jq -c '.requirements[0].rules' .vbw/record.json; false; }
  "$VBW" apply --patch <<< '{"rules": [{"req": "R2", "text": "the receipt prints", "check": "C3", "main": true}]}' > /dev/null
  jq -e '.requirements[] | select(.id == "R2") | .rules[] | select(.check == "C3") | .main == true' .vbw/record.json || { echo "a patch dropped a rule's mark"; false; }
  "$VBW" apply --patch <<< '{"rules": [{"rule": "R2.1", "main": null}]}' > /dev/null
  jq -e '.requirements[] | select(.id == "R2") | .rules[0] | has("main") | not' .vbw/record.json || { echo "null did not remove a rule's mark"; false; }
  "$VBW" spec sync > /dev/null
  jq -e '.checks[] | select(.id == "C2") | .main == true' .vbw/record.json || { echo "vbw spec sync dropped the mark"; false; }
  "$VBW" apply --patch <<< '{"checks": [{"id": "C2", "main": null}]}' > /dev/null
  jq -e '.checks[] | select(.id == "C2") | has("main") | not' .vbw/record.json
  [ "$("$VBW" next --json < /dev/null | jq -r .action)" = approve ] || { echo "removing the mark kept the contract approved"; false; }
}

@test "R324 mark shown: the approval and vbw show plan mark each main-session check, and no other" {
  "$VBW" show contract < /dev/null | grep -E '^ +C2 ' | grep -qF 'main session' || { "$VBW" show contract; false; }
  ! "$VBW" show contract < /dev/null | grep -E '^ +C1 ' | grep -qF 'main session' || { echo "C1 is shown as a main-session check"; false; }
  "$VBW" show plan P1.1 < /dev/null | grep -E '^ +C2 ' | grep -qF 'main session' || { "$VBW" show plan P1.1; false; }
  ! "$VBW" show plan P1.1 < /dev/null | grep -E '^ +C1 ' | grep -qF 'main session' || { echo "vbw show plan marks C1"; false; }
}

@test "R324 main: plan done runs the other checks, skips the main-session one and records the plan waiting; the next wave does not start, and vbw next asks the main session for the check and names the waiting plans" {
  build_wave
  [ "$(status_of P1.1)" = waiting ] && [ "$(status_of P1.3)" = waiting ] || { jq -c '[.plans[] | {id, status}]' .vbw/record.json; false; }
  [ "$(gate_runs)" = 0 ] || { echo "a builder's plan done ran the main-session check"; false; }
  local next
  next=$("$VBW" next --json < /dev/null)
  [ "$(printf '%s' "$next" | jq -c '[.action, .detail.checks, .detail.plans]')" = '["main",["C2"],["P1.1","P1.3"]]' ] || { echo "$next"; false; }
  printf '%s' "$next" | jq -e '.instruction | contains("vbw check --main")' > /dev/null || { printf '%s' "$next" | jq -r .instruction; false; }
}

@test "R324 main: vbw check --main runs each main-session check once for the whole wave; when they pass each waiting plan is done and the next wave starts" {
  build_wave
  run "$VBW" check --main < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(gate_runs)" = 1 ] || { echo "the gate ran $(gate_runs) times for one wave"; false; }
  [ "$(status_of P1.1)" = done ] && [ "$(status_of P1.3)" = done ] || { jq -c '[.plans[] | {id, status}]' .vbw/record.json; false; }
  [ "$("$VBW" next --json < /dev/null | jq -c '[.action, .detail.plans]')" = '["build",["P1.2"]]' ] || { "$VBW" next --json < /dev/null; false; }
}

@test "R324 main: a failing main-session check keeps its output, leaves the plans waiting and opens a fix of its requirement naming the check and the plans; vbw next never moves on until a rerun passes after the fix" {
  build_wave wrong
  run "$VBW" check --main < /dev/null
  [ "$status" -ne 0 ] || { echo "a failing gate passed: $output"; false; }
  [ "$(status_of P1.1)" = waiting ] && [ "$(status_of P1.3)" = waiting ] || { jq -c '[.plans[] | {id, status}]' .vbw/record.json; false; }
  [ -s .vbw/runtime/output/C2.log ] || { echo "the failing output was not kept"; false; }
  local next fix
  fix=$(jq -r '[.fixes[] | select(.status == "open" and .req == "R1")][0].id // empty' .vbw/record.json)
  [ -n "$fix" ] || { echo "no fix of R1 was opened: $(jq -c .fixes .vbw/record.json)"; false; }
  next=$("$VBW" next --json < /dev/null)
  [ "$(printf '%s' "$next" | jq -c '[.action, .detail.fixes]')" = "[\"fix\",[\"$fix\"]]" ] || { echo "$next"; false; }
  printf '%s' "$next" | jq -e '(.instruction + (.detail | tostring)) | contains("C2") and contains("P1.1") and contains("P1.3")' > /dev/null || { echo "$next"; false; }
  printf 'ok\n' > src/tax.txt
  "$VBW" commit P1.3 "fix(tax): ok" > /dev/null
  run "$VBW" fix done "$fix" < /dev/null
  [ "$status" -eq 0 ] || { echo "fix done: $output"; false; }
  [ "$(status_of P1.1)" = waiting ] || { echo "the fix recorded P1.1 $(status_of P1.1) before the main session's rerun"; false; }
  [ "$("$VBW" next --json < /dev/null | jq -r .action)" = main ] || { "$VBW" next --json < /dev/null; false; }
  run "$VBW" check --main < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(status_of P1.1)" = done ] && [ "$(status_of P1.3)" = done ] || { jq -c '[.plans[] | {id, status}]' .vbw/record.json; false; }
  [ "$("$VBW" next --json < /dev/null | jq -r .action)" = build ]
}

@test "R324 main: a waiting plan stays waiting when its run ends, and vbw run start build refuses it" {
  build_wave
  [ "$(status_of P1.1)" = waiting ] || { jq -c '[.plans[] | {id, status}]' .vbw/record.json; false; }
  run "$VBW" run start build P1.1 < /dev/null
  [ "$status" -ne 0 ] && [[ "$output" == *"P1.1"*"waiting"* ]] || { echo "$output"; false; }
  [[ "$output" == *"vbw check --main"* ]] || { echo "the refusal does not name vbw check --main: $output"; false; }
}

# agent_bash AGENT COMMAND: a Bash call (AGENT "" is the main session) during the open build run.
agent_bash() {
  jq -nc --arg d "$PROJECT" --arg c "$2" --arg a "$1" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: "Bash", tool_input: {command: $c}}
    + (if $a == "" then {} else {agent_id: "a1", agent_type: $a} end)' | vbw_hook PreToolUse Bash
}
main_refused() {
  local why
  why=$(printf '%s' "$1" | jq -r 'select(.hookSpecificOutput.permissionDecision == "deny") | .hookSpecificOutput.permissionDecisionReason' 2> /dev/null)
  [[ "$why" == *"main session"* && "$why" == *"Next: "* ]] || { echo "$2 was not refused as the main session's: $1"; return 1; }
}

@test "R324 guard: under a run lease an agent's vbw check --main and its vbw check of a main-session check are refused saying the main session runs it; its other checks and the main session's own call pass" {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 P1.3 > /dev/null
  local who
  for who in vbw:dev vbw:qa vbw:lead; do
    main_refused "$(agent_bash "$who" 'vbw check --main')" "$who: vbw check --main"
    main_refused "$(agent_bash "$who" 'vbw check C2')" "$who: vbw check C2"
    main_refused "$(agent_bash "$who" 'vbw check --expect-red C1 C2')" "$who: vbw check --expect-red C1 C2"
    main_refused "$(agent_bash "$who" 'cd src && vbw check C2')" "$who: cd src && vbw check C2"
  done
  [ -z "$(agent_bash vbw:dev 'vbw check C1')" ] || { echo "a builder's own check was refused"; false; }
  [ -z "$(agent_bash vbw:dev 'vbw check --expect-red')" ] || { echo "a builder's red-first run was refused"; false; }
  [ -z "$(agent_bash "" 'vbw check --main')" ] || { echo "the main session's vbw check --main was refused"; false; }
}
