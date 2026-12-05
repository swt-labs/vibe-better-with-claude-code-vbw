#!/usr/bin/env bats
# R313 (#760, docs/proof.md "The contract and approval", "Project commands"): a
# change to the project's commands alone (a line of ## Commands, with the
# requirements, plans, checks and test file form unchanged) is approved from the
# approval menu like any other change. vbw show contract prints the approval
# question with a fingerprint that covers the waiting commands, the approval hook
# puts it in the menu's question, Approve records the consent, and vbw show
# contract, vbw next and vbw doctor judge "approved" by one rule. L1: the hooks
# run as Claude Code runs them (hooks.json, tests/helper.bash vbw_hook).

load helper
load approve-choice-helper

setup() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests
  printf 'grep -qx paid src/pay.txt\n' > tests/pay.sh
  printf 'true\n' > tests/run.sh
  printf '{"phases": [{"id": "P1", "title": "Checkout", "reqs": ["R1"]}],
   "plans": [{"id": "P1.1", "phase": "P1", "title": "Pay", "reqs": ["R1"], "files": ["src/pay.txt"]}],
   "checks": [{"id": "C1", "req": "R1", "run": ["sh", "tests/pay.sh"], "files": ["tests/pay.sh"]}],
   "rules": [{"req": "R1", "text": "paid is written", "check": "C1"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "chore(test): a contract"
  "$VBW" approve > /dev/null
}

teardown() { vbw_teardown; }

# commands LINE...: the spec's ## Commands section holds exactly these lines, synced and committed.
commands() {
  local l
  awk '/^## Commands$/ { exit } { print }' .vbw/spec.md > "$TEST_ROOT/spec.md"
  printf '## Commands\n\n' >> "$TEST_ROOT/spec.md"
  for l in "$@"; do printf -- '- %s\n' "$l" >> "$TEST_ROOT/spec.md"; done
  cp "$TEST_ROOT/spec.md" .vbw/spec.md
  "$VBW" spec sync > /dev/null
  git add -A && git commit -q -m "chore(test): commands"
}
# shown_fp: the fingerprint vbw show contract's first line names.
shown_fp() { "$VBW" show contract < /dev/null | sed -n '1s/^contract \([0-9a-f]\{12\}\) (.*)$/\1/p'; }
# ask_hook QUESTION: the PreToolUse hook of hooks.json for the approval menu.
ask_hook() {
  jq -nc --arg q "$1" --arg d "$PROJECT" \
    '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: "AskUserQuestion",
      tool_input: {questions: [{question: $q, header: "Approval", multiSelect: false,
        options: [{label: "Approve", description: "x"}, {label: "Not yet", description: "x"}]}]}}' | vbw_hook PreToolUse AskUserQuestion
}
asked() { printf '%s' "$output" | jq -r '.hookSpecificOutput.updatedInput.questions[0].question // empty'; }
# menu ANSWER: the menu asked through the hook, then answered with ANSWER; the answer hook's output in $output.
menu() {
  local q
  run ask_hook "Shall we go ahead?"
  q=$(asked)
  [ -n "$q" ] || { echo "the hook put no fingerprint in the question: $output"; return 1; }
  run answer_hook "$q" "$1"
}
consent() { cat "$(git rev-parse --path-format=absolute --git-common-dir)/vbw/consent.json"; }
command_consented() { consent | jq -e --arg n "$1" --argjson a "$2" 'any(.granted[]; .kind == "command" and .detail.name == $n and .detail.argv == $a)' > /dev/null; }
command_decisions() { jq '[.decisions[] | select(.text | startswith("Project commands approved"))] | length' .vbw/record.json; }
next_action() { "$VBW" next --json < /dev/null | jq -r .action; }

@test "R313 show: after a change to one ## Commands line alone, vbw show contract's first line is 'contract <12hex> (NOT APPROVED)', the screen names the command with its new text, and it prints the approval question and the options Approve, Not yet" {
  commands 'test: sh tests/run.sh'
  "$VBW" approve > /dev/null
  commands 'test: sh tests/run.sh --all'
  run "$VBW" show contract < /dev/null
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" =~ ^contract\ [0-9a-f]{12}\ \(NOT\ APPROVED\)$ ]] || { echo "$output"; false; }
  [[ "$output" == *"test: sh tests/run.sh --all"* ]] || { echo "$output"; false; }
  [[ "$output" == *"commands waiting for approval:"$'\n'"  test (sh tests/run.sh --all)"$'\n'* ]] || { echo "$output"; false; }
  [[ "$output" == *"approval question: Approve contract $(shown_fp)?"* ]] || { echo "$output"; false; }
  [[ "$output" == *"approval options: Approve, Not yet"* ]] || { echo "$output"; false; }
}

@test "R313 menu: the approval hook puts that fingerprint in the menu's question, and Approve records consent for the new command and a 'Project commands approved' decision with its commit, says the commands were approved, and vbw next no longer answers approve" {
  commands 'test: sh tests/run.sh'
  [ "$(next_action)" = approve ]
  local fp d
  fp=$(shown_fp)
  d=$(jq '.decisions | length' .vbw/record.json)
  run ask_hook "Shall we go ahead?"
  [ "$(asked)" = "Approve contract $fp? Shall we go ahead?" ] || { echo "$output"; false; }
  run answer_hook "$(asked)" "Approve"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.systemMessage | (contains("already approved") | not) and test("approved"; "i")' > /dev/null || { echo "$output"; false; }
  command_consented test '["sh","tests/run.sh"]' || { consent; false; }
  [ "$(jq '.decisions | length' .vbw/record.json)" -eq $((d + 1)) ]
  jq -e '.decisions[-1].text | startswith("Project commands approved") and contains("test (sh tests/run.sh)")' .vbw/record.json > /dev/null || { jq '.decisions[-1]' .vbw/record.json; false; }
  [ "$(git log -1 --format=%s)" = "chore(vbw): approve commands" ]
  [ "$(next_action)" != approve ]
  [ "$(contract_state)" = approved ]
}

@test "R313 not yet: answering Not yet records nothing, and vbw next keeps answering approve" {
  commands 'test: sh tests/run.sh'
  local d
  d=$(jq '.decisions | length' .vbw/record.json)
  menu "Not yet"
  [ "$status" -eq 0 ]
  ! command_consented test '["sh","tests/run.sh"]' || { consent; false; }
  [ "$(jq '.decisions | length' .vbw/record.json)" -eq "$d" ]
  [ "$(next_action)" = approve ]
  [ "$(contract_state)" = "NOT APPROVED" ]
}

@test "R313 together: a command added is approved like a command changed, and a contract change and a command change made together are both approved by one Approve" {
  commands 'test: sh tests/run.sh'
  menu "Approve"
  command_consented test '["sh","tests/run.sh"]' || { consent; false; }
  # A second command added, with a check file edited in the same commit.
  printf 'grep -qx paid src/pay.txt && true\n' > tests/pay.sh
  commands 'test: sh tests/run.sh' 'lint: sh tests/run.sh --lint'
  [ "$(contract_state)" = "NOT APPROVED" ]
  [ "$(next_action)" = approve ]
  menu "Approve"
  command_consented lint '["sh","tests/run.sh","--lint"]' || { consent; false; }
  [ "$(contract_state)" = approved ]
  [ "$(next_action)" != approve ]
}

@test "R313 changed: when a command or the contract changes again between the question and the answer, Approve is refused with 'changed since you were asked' and nothing is recorded" {
  commands 'test: sh tests/run.sh'
  local q d
  d=$(jq '.decisions | length' .vbw/record.json)
  run ask_hook "Shall we go ahead?"
  q=$(asked)
  [ -n "$q" ]
  commands 'test: sh tests/run.sh --other'
  run answer_hook "$q" "Approve"
  [[ "$output" == *"changed since you were asked"* ]] || { echo "$output"; false; }
  ! command_consented test '["sh","tests/run.sh"]' || { consent; false; }
  ! command_consented test '["sh","tests/run.sh","--other"]' || { consent; false; }
  [ "$(jq '.decisions | length' .vbw/record.json)" -eq "$d" ]
  # The contract changes between the question and the answer.
  run ask_hook "Shall we go ahead?"
  q=$(asked)
  [ -n "$q" ]
  printf 'grep -qx paid src/pay.txt || exit 1\n' > tests/pay.sh
  git add tests/pay.sh && git commit -q -m "chore(test): the check changes"
  run answer_hook "$q" "Approve"
  [[ "$output" == *"changed since you were asked"* ]] || { echo "$output"; false; }
  ! command_consented test '["sh","tests/run.sh","--other"]' || { consent; false; }
  [ "$(jq '.decisions | length' .vbw/record.json)" -eq "$d" ]
}

@test "R313 one rule: vbw show contract, vbw next and vbw doctor agree: with a command waiting none calls the contract approved and vbw doctor names the waiting command; once approved all three agree again, and with no command waiting the fingerprint is the contract's hash as before" {
  local h
  h=$(vbw_contract_hash)
  [ "$(shown_fp)" = "${h:0:12}" ]
  commands 'test: sh tests/run.sh'
  [ "$(contract_state)" = "NOT APPROVED" ]
  [ "$(next_action)" = approve ]
  run "$VBW" doctor < /dev/null
  [[ "$output" != *"the contract is approved"* ]] || { echo "$output"; false; }
  [[ "$output" == *"test (sh tests/run.sh)"* ]] || { echo "$output"; false; }
  "$VBW" approve > /dev/null
  [ "$(contract_state)" = approved ]
  [ "$(next_action)" != approve ]
  run "$VBW" doctor < /dev/null
  [[ "$output" == *"the contract is approved"* ]] || { echo "$output"; false; }
  [[ "$output" != *"test (sh tests/run.sh)"* ]] || { echo "$output"; false; }
  h=$(vbw_contract_hash)
  [ "$(shown_fp)" = "${h:0:12}" ]
}
