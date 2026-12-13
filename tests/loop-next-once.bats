#!/usr/bin/env bats
# R327 (docs/loop.md, Approval by delegation): vbw loop next works out the next
# step once per call. On an approve step the loop approves the contract on the
# user's behalf and answers the step after that approval, having run the
# lifecycle decision (lib/next.jq) once, not once before and once after the
# approval; the step it answers is the one a fresh vbw next gives at that moment.
# The cost itself is the release run's (tests/timed-loop-next.bats). L1: the
# kernel on a loop whose milestone holds its first item's requirement, planned and
# committed (tests/loop-helper.bash), with a jq first on PATH that logs each run of
# lib/next.jq.

load helper
load loop-helper
load fixture-helper

# planned_loop: a loop over T1 and T2 whose milestone holds T1's requirement, planned with a check and committed.
planned_loop() {
  loop_project
  VBW_SESSION_ID=s1 "$VBW" loop start T1 T2 --no-ceiling > /dev/null
  "$VBW" spec add auto "Visitors can read a greeting" > /dev/null
  loop_plan "$(item_req "Visitors can read a greeting")" P2
  git add -A && git commit -q -m "chore(test): planned"
}

# The logging jq is written once per file (macOS checks a new executable on its first run).
setup_file() {
  local bin="$BATS_FILE_TMPDIR/bin"
  mkdir -p "$bin"
  printf '#!/bin/sh\ncase "$*" in *"lifecycle decision table"*) echo next >> "${JQLOG:-/dev/null}" ;; esac\nexec "%s" "$@"\n' \
    "$(command -v jq)" > "$bin/jq"
  # The jq that ends the approval's own pass over the record (as on a starved machine) is
  # made here too; one case links it in.
  printf '#!/bin/sh\ncase "$*" in *"--argjson has "*) exit 137 ;; esac\nexec "%s" "$@"\n' "$(command -v jq)" > "$BATS_FILE_TMPDIR/jq-starved"
  chmod +x "$bin/jq" "$BATS_FILE_TMPDIR/jq-starved"
  fixture_build planned planned_loop
}
setup() {
  fixture_copy planned
  LOGBIN="$BATS_FILE_TMPDIR/bin"
}
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

@test "R327 once: vbw loop next on an approve step approves and works out the next step once" {
  [ "$(next_action)" = approve ]
  export JQLOG="$TEST_ROOT/jq.log"
  : > "$JQLOG"
  run env PATH="$LOGBIN:$PATH" VBW_SESSION_ID=s1 "$VBW" loop next --json < /dev/null
  unset JQLOG
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.action == "build"' > /dev/null || { echo "$output"; false; }
  [ "$(grep -c next "$TEST_ROOT/jq.log")" -eq 1 ] || { echo "one vbw loop next ran the lifecycle decision $(grep -c next "$TEST_ROOT/jq.log") times"; false; }
}

@test "R327 once: the step the loop answers after its approval is the step a fresh vbw next gives then" {
  local loop fresh
  [ "$(next_action)" = approve ]
  loop=$(loop_next s1)
  fresh=$(VBW_SESSION_ID=s1 "$VBW" next --json < /dev/null)
  [ "$(printf '%s' "$loop" | jq -c '[.action, .instruction]')" = "$(printf '%s' "$fresh" | jq -c '[.action, .instruction]')" ] \
    || { echo "loop: $(printf '%s' "$loop" | jq -c '[.action, .instruction]')"; echo "next: $(printf '%s' "$fresh" | jq -c '[.action, .instruction]')"; false; }
}

# no_approval: the loop approved nothing: no decision of its own, and the contract still waits.
no_approval() {
  jq -e '[.decisions[]? | select(.text | test("approved by the loop"))] == []' .vbw/record.json > /dev/null \
    || { echo "the loop approved the contract:"; jq -r '.decisions[-1].text' .vbw/record.json; false; }
}

@test "R327 ahead: a spec the kernel cannot read leaves the contract unapproved, and vbw next names the spec, never a corrupt record" {
  [ "$(id -u)" -ne 0 ] || skip "root reads every file"
  chmod 000 .vbw/spec.md
  run "$VBW" next --json < /dev/null
  [[ "$output" == *"spec.md is invalid"* && "$output" != *"record is corrupt"* ]] || { echo "$output"; false; }
  run env VBW_SESSION_ID=s1 "$VBW" loop next --json < /dev/null
  chmod 644 .vbw/spec.md
  no_approval
}

@test "R327 ahead: an approval check that fails leaves the contract unapproved" {
  local bin="$TEST_ROOT/failing"
  mkdir -p "$bin"
  # The approval's own pass over the record is ended, as on a starved machine; every other jq runs.
  ln -s "$BATS_FILE_TMPDIR/jq-starved" "$bin/jq"
  run env PATH="$bin:$PATH" VBW_SESSION_ID=s1 "$VBW" loop next --json < /dev/null
  no_approval
}
