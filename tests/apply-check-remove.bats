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

# R360 (T362; docs/workflows.md, vbw apply): a patch row changes a check of any milestone
# field by field, as R266 does for the active milestone's: the fields a row names change,
# an explicit null removes an optional one and is refused on req or run, and no field it
# does not name is dropped. A row whose id names no check of the record is new.
# tools/check-suite-dups.sh --patch prints a patch vbw apply --patch takes as it is.

# check_is ID JSON: the record's check ID is exactly JSON.
check_is() {
  jq -e --arg i "$1" --argjson c "$2" '[.checks[] | select(.id == $i)] == [$c]' .vbw/record.json > /dev/null || {
    echo "$1 is $(jq -c --arg i "$1" '[.checks[] | select(.id == $i)]' .vbw/record.json), not $2"
    return 1
  }
}

# shipped_part: the shipped milestone's phases, plans, requirements and other checks than C1.
shipped_part() {
  jq -c '([.phases[] | select(.milestone == "M1")]) as $ph
    | {phases: $ph, plans: [.plans[] | select(.phase as $p | any($ph[]; .id == $p))],
       requirements: [.requirements[] | select(.milestone == "M1")], checks: [.checks[] | select(.id != "C1")]}' .vbw/record.json
}

# record_edit FILTER: the record changed by FILTER, as a test sets it up.
record_edit() {
  jq "$1" .vbw/record.json > "$TEST_ROOT/r.json" && cp "$TEST_ROOT/r.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
}

@test "R360 patch: a row with only its id and run changes only the run of a shipped milestone's check; its other fields and the shipped phases, plans and requirements stay" {
  local before
  record_edit '(.checks[] | select(.id == "C1")) += {timeout: 120, alone: true}'
  before=$(shipped_part)
  patch '{"checks": [{"id": "C1", "run": ["sh", "tests/u.sh"]}]}'
  [ "$STATUS" -eq 0 ] || { echo "$OUT"; false; }
  check_is C1 '{"id": "C1", "req": "R1", "run": ["sh", "tests/u.sh"], "files": ["tests/t.sh"], "timeout": 120, "alone": true}'
  [ "$(shipped_part)" = "$before" ] || { echo "the shipped milestone changed beyond C1's run"; false; }
  run "$VBW" status < /dev/null
  [ "$status" -eq 0 ] || { echo "the record no longer reads: $output"; false; }
}

@test "R360 patch: a row with only its id and timeout, or its id and files, changes only that field of a shipped check, and the active milestone's rows merge as before" {
  patch '{"checks": [{"id": "C4", "timeout": 60}]}'
  [ "$STATUS" -eq 0 ] || { echo "$OUT"; false; }
  check_is C4 '{"id": "C4", "req": "R2", "run": ["sh", "tests/u.sh"], "files": ["tests/u.sh"], "timeout": 60}'
  patch '{"checks": [{"id": "C4", "files": ["tests/t.sh"]}]}'
  [ "$STATUS" -eq 0 ] || { echo "$OUT"; false; }
  check_is C4 '{"id": "C4", "req": "R2", "run": ["sh", "tests/u.sh"], "files": ["tests/t.sh"], "timeout": 60}'
  patch '{"checks": [{"id": "C5", "timeout": 30}]}'
  [ "$STATUS" -eq 0 ] || { echo "$OUT"; false; }
  check_is C5 '{"id": "C5", "req": "R3", "run": ["sh", "tests/t.sh"], "files": ["tests/t.sh"], "timeout": 30}'
}

@test "R360 patch: an explicit null removes an optional field of a shipped check; null on its req or run is refused in R266's words, and a row naming no check is new and refused without req" {
  record_edit '(.checks[] | select(.id == "C1")) += {timeout: 120}'
  patch '{"checks": [{"id": "C1", "timeout": null}]}'
  [ "$STATUS" -eq 0 ] || { echo "$OUT"; false; }
  check_is C1 '{"id": "C1", "req": "R1", "run": ["sh", "tests/t.sh"], "files": ["tests/t.sh"]}'
  refused '{"checks": [{"id": "C1", "run": null}]}' 'C1 cannot lose its run'
  refused '{"checks": [{"id": "C1", "req": null}]}' 'C1 cannot lose its req'
  refused '{"checks": [{"id": "C9", "run": ["sh", "tests/t.sh"]}]}' 'C9 is a new check and lacks req'
}

@test "R360 patch: a removal row and a field row of shipped checks go in one patch, the removal keeping its rules" {
  patch '{"checks": [{"id": "C2", "remove": "a duplicate of C1", "into": "C1"}, {"id": "C1", "run": ["sh", "tests/u.sh"]}]}'
  [ "$STATUS" -eq 0 ] || { echo "$OUT"; false; }
  jq -e '[.checks[].id] == ["C1", "C3", "C4", "C5"]' .vbw/record.json || { jq -c '[.checks[].id]' .vbw/record.json; false; }
  check_is C1 '{"id": "C1", "req": "R1", "run": ["sh", "tests/u.sh"], "files": ["tests/t.sh"]}'
  jq -e '[.requirements[] | select(.id == "R1") | .rules[] | .check] == ["C1", "C1", "C3"]' .vbw/record.json \
    || { jq -c '.requirements[] | select(.id == "R1") | .rules' .vbw/record.json; false; }
}

@test "R360 suite-dups: tools/check-suite-dups.sh --patch on shipped checks that select one case twice prints a patch vbw apply --patch takes as it is, and a second run finds nothing" {
  printf '#!/usr/bin/env bats\n@test "R1: the first note shows" { true; }\n@test "R2: the second note shows" { true; }\n' > tests/notes.bats
  record_edit '(.checks[] | select(.id == "C1")) |= (.run = ["bats", "--filter", "R1", "tests/notes.bats"] | .files = ["tests/notes.bats"])
    | (.checks[] | select(.id == "C4")) |= (.run = ["bats", "tests/notes.bats"] | .files = ["tests/notes.bats"])
    | (.checks[] | select(.id == "C2")).run = ["sh", "tests/t.sh", "c2"]
    | (.checks[] | select(.id == "C3")).run = ["sh", "tests/u.sh", "c3"]
    | (.checks[] | select(.id == "C5")).run = ["sh", "tests/t.sh", "c5"]
    | .protected = ([.checks[] | (.files // [])[]] | unique)'
  run bash "$REPO_ROOT/tools/check-suite-dups.sh" "$PROJECT"
  [ "$status" -eq 1 ] || { echo "the overlap is not found: $output"; false; }
  bash "$REPO_ROOT/tools/check-suite-dups.sh" --patch "$PROJECT" > "$TEST_ROOT/dups.json" || { cat "$TEST_ROOT/dups.json"; false; }
  STATUS=0
  OUT=$("$VBW" apply --patch < "$TEST_ROOT/dups.json" 2>&1) || STATUS=$?
  [ "$STATUS" -eq 0 ] || { echo "the patch was not taken: $OUT"; cat "$TEST_ROOT/dups.json"; false; }
  run bash "$REPO_ROOT/tools/check-suite-dups.sh" "$PROJECT"
  [ "$status" -eq 0 ] || { echo "the second run still finds: $output"; false; }
  run bash "$REPO_ROOT/tools/check-suite-dups.sh" --patch "$PROJECT"
  printf '%s' "$output" | jq -e '(.checks // []) == []' > /dev/null || { echo "a second patch: $output"; false; }
}
