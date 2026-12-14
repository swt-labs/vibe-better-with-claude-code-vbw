#!/usr/bin/env bats
# R333 (T344; docs/workflows.md, vbw apply): a check is removed through the kernel.
# vbw apply --patch takes {"checks": [{"id": "Cn", "remove": "why"}]}: the check of any
# milestone, a shipped one's included, leaves the record, a decision names it, its
# requirement and the reason, and the contract waits for the user's approval again.
# With "into": "Cm" (a check of the same requirement that stays) the live rules that
# named the removed check name Cm instead; a retired rule keeps its words and its place.
# Refused, the record unchanged and the refusal naming what to do: an unknown check, an
# empty reason, a live rule that still names the check with no "into", an "into" that is
# the check itself, a check of another requirement or a check removed in the same patch,
# and a removal that leaves a requirement no check at all.
# L1: the kernel on a fixture with a shipped milestone M1 (R1 with C1, its duplicate C2,
# C3 that tests only the retired rule R1.3; R2 with its one check C4) and an active M2
# whose R3 is planned (P2.1, its check C5) and approved, so vbw next waits only on approval.

load helper
load fixture-helper

remove_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p tests
  printf 'true\n' > tests/t.sh
  printf 'true\n' > tests/u.sh
  printf '# Notes\n\n## Requirements\n\n- R1 [auto] Visitors read the first note\n- R2 [auto] Visitors read the second note\n- R3 [auto] Visitors read the third note\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Notes", reqs: ["R1", "R2"], goal: "Notes", criteria: ["notes"], tier: "standard"},
                    {id: "P2", title: "Third note", reqs: ["R3"], goal: "Third note", criteria: ["third note"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Notes", reqs: ["R1", "R2"], files: ["src/n1.txt"], after: [], tasks: ["notes"]},
            {id: "P2.1", phase: "P2", title: "Third note", reqs: ["R3"], files: ["src/n3.txt"], after: [], tasks: ["third note"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/t.sh"], files: ["tests/t.sh"]},
             {id: "C2", req: "R1", run: ["sh", "tests/t.sh"], files: ["tests/t.sh"]},
             {id: "C3", req: "R1", run: ["sh", "tests/u.sh"], files: ["tests/u.sh"]},
             {id: "C4", req: "R2", run: ["sh", "tests/u.sh"], files: ["tests/u.sh"]},
             {id: "C5", req: "R3", run: ["sh", "tests/t.sh"], files: ["tests/t.sh"]}],
    rules: [{req: "R1", text: "the first note shows", check: "C1"},
            {req: "R1", text: "the first note shows again", check: "C2"},
            {req: "R1", text: "the old note shows", check: "C3"},
            {req: "R2", text: "the second note shows", check: "C4"},
            {req: "R3", text: "the third note shows", check: "C5"}]}' | "$VBW" apply > /dev/null
  printf '{"rules": [{"rule": "R1.3", "retire": "the old note is gone"}]}' | "$VBW" apply --patch > /dev/null
  jq '.shipped = [{id: "M1", title: "First", at: "2026-10-01T09:00:00Z"}]
    | .milestone = {id: "M2", title: "Second", status: "active"}
    | .requirements |= map(.milestone = (if .id == "R3" then "M2" else "M1" end) | if .milestone == "M1" then .status = "proven" else . end)
    | .phases |= map(.milestone = (if .id == "P2" then "M2" else "M1" end))
    | (.plans[] | select(.id == "P1.1")).status = "done"' .vbw/record.json > "$TEST_ROOT/r.json"
  cp "$TEST_ROOT/r.json" .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): plan"
  vbw_consent_contract
}

setup_file() { fixture_build remove remove_project; }
setup() { fixture_copy remove; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# patch DOC: vbw apply --patch of DOC; STATUS and OUT.
patch() {
  STATUS=0
  OUT=$(printf '%s' "$1" | "$VBW" apply --patch 2>&1) || STATUS=$?
}

# refused DOC WORDS: the patch is refused naming WORDS, and the record's bytes stay.
refused() {
  local before
  before=$(cksum < .vbw/record.json)
  patch "$1"
  [ "$STATUS" -ne 0 ] || { echo "accepted: $OUT"; return 1; }
  [[ "$OUT" == *"$2"* ]] || { echo "the refusal does not name '$2': $OUT"; return 1; }
  [ "$(cksum < .vbw/record.json)" = "$before" ] || { echo "the refused patch changed the record"; return 1; }
}

@test "R333 remove: a patch removes a shipped check that tests only a retired rule, records a decision with its reason, and the contract waits for approval" {
  local hash
  hash=$(vbw_contract_hash)
  run "$VBW" next --json < /dev/null
  printf '%s' "$output" | jq -e '.action != "approve"' > /dev/null || { echo "approval asked before the removal: $output"; false; }
  patch '{"checks": [{"id": "C3", "remove": "it tests only the retired rule R1.3"}]}'
  [ "$STATUS" -eq 0 ] || { echo "$OUT"; false; }
  jq -e '[.checks[].id] == ["C1", "C2", "C4", "C5"]' .vbw/record.json || { jq -c '[.checks[].id]' .vbw/record.json; false; }
  jq -e '.decisions[-1].text | test("C3") and test("R1") and test("it tests only the retired rule R1.3")' .vbw/record.json \
    || { jq -c '.decisions[-1]' .vbw/record.json; false; }
  jq -e '.requirements[] | select(.id == "R1") | .rules[2] | .retired == "the old note is gone" and .text == "the old note shows"' .vbw/record.json
  [ "$(vbw_contract_hash)" != "$hash" ]
  run "$VBW" next --json < /dev/null
  printf '%s' "$output" | jq -e '.action == "approve"' > /dev/null || { echo "$output"; false; }
}

@test "R333 remove: into re-points the live rules that named the removed duplicate to the check that stays" {
  patch '{"checks": [{"id": "C2", "remove": "a duplicate of C1", "into": "C1"}]}'
  [ "$STATUS" -eq 0 ] || { echo "$OUT"; false; }
  jq -e '[.checks[].id] == ["C1", "C3", "C4", "C5"]' .vbw/record.json
  jq -e '[.requirements[] | select(.id == "R1") | .rules[] | .check] == ["C1", "C1", "C3"]' .vbw/record.json \
    || { jq -c '.requirements[] | select(.id == "R1") | .rules' .vbw/record.json; false; }
  jq -e '.decisions[-1].text | test("C2") and test("C1")' .vbw/record.json
}

@test "R333 remove: refused while a live rule still names the check and no into is given, naming the rule" {
  refused '{"checks": [{"id": "C2", "remove": "a duplicate of C1"}]}' 'R1.2'
}

@test "R333 remove: an unknown check and an empty reason are refused" {
  refused '{"checks": [{"id": "C9", "remove": "gone"}]}' 'C9'
  refused '{"checks": [{"id": "C3", "remove": ""}]}' 'C3'
}

@test "R333 remove: into must name another check of the same requirement that stays" {
  refused '{"checks": [{"id": "C2", "remove": "a duplicate", "into": "C2"}]}' 'into names the check itself'
  refused '{"checks": [{"id": "C2", "remove": "a duplicate", "into": "C4"}]}' 'R2'
  refused '{"checks": [{"id": "C2", "remove": "a duplicate", "into": "C1"}, {"id": "C1", "remove": "a duplicate", "into": "C2"}]}' 'C1'
}

@test "R333 remove: a removal that leaves a requirement no check is refused, naming the requirement" {
  refused '{"rules": [{"rule": "R2.1", "retire": "gone"}], "checks": [{"id": "C4", "remove": "its rule is retired"}]}' 'R2'
}

@test "R333 remove: docs/workflows.md gives the remove form of vbw apply --patch with into" {
  grep -F '"remove"' "$REPO_ROOT/docs/workflows.md" | grep -qF '"into"' || { echo "docs/workflows.md does not give {\"id\", \"remove\", \"into\"}"; false; }
  grep -F '"remove"' "$REPO_ROOT/plugin/agents/lead.md" > /dev/null || { echo "the Lead's prompt does not name the remove form"; false; }
}
