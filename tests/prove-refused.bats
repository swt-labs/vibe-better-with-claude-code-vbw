#!/usr/bin/env bats
# R335 (docs/proof.md): when the record refuses a proof's evidence, the proof's work is
# not lost in silence. The refusal names the part that failed as a dotted path
# (evidence.at; for a result, evidence.checks.C1 and its status), the evidence object is
# kept in .vbw/runtime/evidence.refused.json and the message says where; nothing is
# written to the record. The next proof whose evidence is accepted removes the kept file.
# The stand-in for a refusal at the final write: the clock VBW_NOW gives a value that is
# no UTC time, so the evidence's at is refused (the same path a kernel slip, such as the
# "waiting" status of 2.1.38, takes). L1: the kernel on a one-check fixture.

load helper
load fixture-helper

# one: R1 with C1, which passes while src/note.txt holds note. Committed and approved.
one() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# One\n\n## Requirements\n\n- R1 [auto] The note exists\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests
  printf 'grep -qx note src/note.txt\n' > tests/note.sh
  jq -nc '{phases: [{id: "P1", title: "Note", reqs: ["R1"], goal: "note", criteria: ["a note"], tier: "express"}],
    plans: [{id: "P1.1", phase: "P1", title: "Note", reqs: ["R1"], files: ["src/note.txt"], after: [], role: "dev", tasks: ["note"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/note.sh"], files: ["tests/note.sh"]}],
    rules: [{req: "R1", text: "the note is written", check: "C1"}]}' | "$VBW" apply > /dev/null
  printf 'note\n' > src/note.txt
  git add -A && git commit -q -m "feat(note): start"
  "$VBW" approve > /dev/null
}

setup_file() { fixture_build one one; }
setup() { fixture_copy one; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

@test "R335 refused: a proof whose evidence is refused names the part that failed, keeps the evidence in .vbw/runtime/evidence.refused.json, says where, and writes nothing to the record; the next accepted proof removes the file" {
  VBW_NOW="not a time" vbw_run prove
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [[ "$output" == *"refused"*"evidence.at"* ]] || { echo "the failing part is not named: $output"; false; }
  [[ "$output" == *".vbw/runtime/evidence.refused.json"* ]] || { echo "the kept file is not named: $output"; false; }
  [ -f .vbw/runtime/evidence.refused.json ] || { echo "no kept evidence"; false; }
  jq -e '.at == "not a time" and .checks.C1.status == "pass" and (.contract | type == "string")' .vbw/runtime/evidence.refused.json \
    || { cat .vbw/runtime/evidence.refused.json; false; }
  jq -e '.evidence == null' .vbw/record.json > /dev/null || { echo "evidence written to the record"; false; }
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.evidence.passed == true' .vbw/record.json > /dev/null || { jq -c '.evidence' .vbw/record.json; false; }
  [ ! -e .vbw/runtime/evidence.refused.json ] || { echo "the kept evidence was not removed"; false; }
}

@test "R335 refused result: a record whose evidence holds a result the validator refuses is refused naming the unit and its status, never only the list of evidence fields" {
  jq '.evidence = {at: "2026-12-13T10:00:00Z", contract: ("a" * 64), tree: ("b" * 40), passed: false, scope: [], commands: {},
      checks: {C1: {status: "waiting", exit: null, seconds: 0, tail: "not run"}}}' .vbw/record.json > "$TEST_ROOT/r.json"
  cp "$TEST_ROOT/r.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  vbw_run todo add "a note for later"
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [[ "$output" == *"evidence.checks.C1"*"waiting"* ]] || { echo "the unit and its status are not named: $output"; false; }
}
