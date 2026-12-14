#!/usr/bin/env bats
# Proves the suite lints of R331 and R333 fail on a violation and pass the allowed
# forms: tools/check-suite-dups.sh (no case run by two checks), tools/check-docs-tests.sh
# (a docs test pins facts, never wording) and tools/check-case-exec.sh (no executable
# made per case). Their fixtures are small bats files this file writes for the lints to
# read; it never starts the real bats (R172). L1.

load helper

setup() { vbw_setup; }
teardown() { vbw_teardown; }

# suite_tree: a project folder with a record of checks over a bats file and a node test file.
suite_tree() {
  local d="$TEST_ROOT/suite"
  mkdir -p "$d/.vbw" "$d/tests"
  printf '@test "R1: pays" { true; }\n@test "R1: pays twice" { true; }\n@test "R2: refunds" { true; }\n@test "plain case" { true; }\n' > "$d/tests/a.bats"
  printf "test('R3: draws', () => {})\ntest('R4: folds', () => {})\n" > "$d/tests/b.test.mjs"
  printf '%s\n' "$1" > "$d/.vbw/record.json"
  printf '%s\n' "$d"
}

@test "R333 selftest dups: the suite check passes a record whose checks run each case once" {
  local d
  d=$(suite_tree '{"checks": [
    {"id": "C1", "req": "R1", "run": ["bats", "--filter", "R1", "tests/a.bats"]},
    {"id": "C2", "req": "R2", "run": ["bats", "--negative-filter", "R1", "tests/a.bats"]},
    {"id": "C3", "req": "R3", "run": ["node", "--test", "--test-name-pattern", "R3", "tests/b.test.mjs"]},
    {"id": "C4", "req": "R4", "run": ["node", "--test", "--test-skip-pattern", "R3", "tests/b.test.mjs"]},
    {"id": "C5", "req": "R5", "run": ["env", "PATH=/bin:/usr/bin", "bats", "--filter", "R2", "tests/a.bats"]}]}')
  run bash "$REPO_ROOT/tools/check-suite-dups.sh" "$d"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "R333 selftest dups: the suite check names a run command given twice and every case two checks select" {
  local d
  d=$(suite_tree '{"checks": [
    {"id": "C1", "req": "R1", "run": ["bats", "tests/a.bats"]},
    {"id": "C2", "req": "R1", "run": ["bats", "tests/a.bats"]},
    {"id": "C3", "req": "R2", "run": ["bats", "--print-output-on-failure", "-f", "R2", "tests/a.bats"]},
    {"id": "C4", "req": "R3", "run": ["node", "--test", "tests/b.test.mjs"]},
    {"id": "C5", "req": "R4", "run": ["node", "--test", "--test-name-pattern", "R4", "tests/b.test.mjs"]}]}')
  run bash "$REPO_ROOT/tools/check-suite-dups.sh" "$d"
  [ "$status" -ne 0 ] || { echo "a run twice and shared cases passed: $output"; false; }
  [[ "$output" == *C1*C2* ]] || { echo "the run given twice is not named: $output"; false; }
  [[ "$output" == *"R2: refunds"* ]] || { echo "the case C1, C2 and C3 select is not named: $output"; false; }
  [[ "$output" == *"R4: folds"* && "$output" == *C4* && "$output" == *C5* ]] || { echo "the node case two checks select is not named: $output"; false; }
  ! printf "%s\n" "$output" | grep -q "R3: draws" || { echo "a case one check selects is named: $output"; false; }
}

@test "R333 selftest patch: the patch gives a case to the check its requirement names, else the oldest, and removes a run given twice" {
  local d
  d=$(suite_tree '{"checks": [
    {"id": "C1", "req": "R1", "run": ["bats", "--filter", "R1", "tests/a.bats"]},
    {"id": "C2", "req": "R2", "run": ["bats", "--filter", "pays", "tests/a.bats"]},
    {"id": "C3", "req": "R1", "run": ["bats", "--filter", "R1", "tests/a.bats"]},
    {"id": "C4", "req": "R4", "run": ["bats", "--filter", "plain", "tests/a.bats"]},
    {"id": "C5", "req": "R5", "run": ["bats", "--filter", "case", "tests/a.bats"]}]}')
  run bash "$REPO_ROOT/tools/check-suite-dups.sh" --patch "$d"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  # C2 selects two cases R1 names: it gets the negative filter; C1 keeps them.
  [ "$(printf '%s\n' "$output" | jq -r '.checks[] | select(.id == "C2") | .run | join(" ")')" = 'bats --filter pays --negative-filter ^R1: pays$|^R1: pays twice$ tests/a.bats' ] || { echo "$output"; false; }
  # C3 runs C1 again: removed into C1.
  [ "$(printf '%s\n' "$output" | jq -r '.checks[] | select(.id == "C3") | .into')" = C1 ] || { echo "$output"; false; }
  # C4 and C5 share a case no requirement names: the older C4 keeps it, C5 gets the filter.
  [ "$(printf '%s\n' "$output" | jq -r '.checks[] | select(.id == "C5") | .run | join(" ")')" = 'bats --filter case --negative-filter ^plain case$ tests/a.bats' ] || { echo "$output"; false; }
  [ "$(printf '%s\n' "$output" | jq -r '[.checks[] | select(.id == "C1" or .id == "C4")] | length')" = 0 ] || { echo "$output"; false; }
}

# docs_test LINE...: a docs test file holding the given lines in one case.
docs_test() {
  local f="$TEST_ROOT/x-docs.bats"
  { printf '#!/usr/bin/env bats\n@test "x" {\n'; printf '  %s\n' "$@"; printf '}\n'; } > "$f"
  printf '%s\n' "$f"
}

@test "R333 selftest docs-tests: the lint refuses a pattern that pins four or more plain words with no fact, naming the file and line" {
  local f
  for line in "grep -q 'the checks that finished are kept' \"\$REPO_ROOT/docs/proof.md\"" \
    "grep -qi \"a proof never waits for its checks\" docs/proof.md" \
    "grep -Eq 'stops at once|keeps every result that finished' docs/proof.md"; do
    f=$(docs_test "$line")
    run bash "$REPO_ROOT/tools/check-docs-tests.sh" "$f"
    [ "$status" -ne 0 ] || { echo "not refused: $line"; false; }
    [[ "$output" == *"x-docs.bats:3"* ]] || { echo "the file and line are not named: $output"; false; }
  done
}

@test "R333 selftest docs-tests: the lint accepts facts: a command, a flag, a setting, a file name, a number, a backticked term, a heading, a name, a short term, a gap between words, and a line marked as a fact" {
  local f
  f=$(docs_test "grep -q 'vbw check --main runs it' docs/proof.md" \
    "grep -q 'set check_jobs to one' docs/proof.md" \
    "grep -q 'kept in runs.json for the next proof' docs/proof.md" \
    "grep -q 'within 5 seconds of the signal' docs/proof.md" \
    "grep -qF '\`alone\` checks run after the others' docs/proof.md" \
    "grep -q '^### Checks that run alone' docs/proof.md" \
    "grep -q 'the panel of Mission Control shows it' docs/panel.md" \
    "grep -qi 'one at a time' docs/proof.md # fact: the order the alone checks keep" \
    "grep -Eqi 'shared[^.]*first' docs/proof.md" \
    "grep -q 'rough guess' docs/panel.md")
  run bash "$REPO_ROOT/tools/check-docs-tests.sh" "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

# exec_test BODY: a test file with BODY as its text, MODE written for chmod (so this file
# makes no executable of its own in the lint's eyes).
exec_test() {
  printf '%s\n' "$1" | sed 's/MODE/chmod/' > "$TEST_ROOT/x.bats"
  printf '%s\n' "$TEST_ROOT/x.bats"
}

@test "R331 selftest exec: the lint refuses an executable made inside a case, in setup or in a function a case calls, naming the file and line" {
  local f body
  for body in '@test "x" {
  printf "#!/bin/sh\n" > "$TEST_ROOT/t"
  MODE +x "$TEST_ROOT/t"
}' 'setup() {
  printf "#!/bin/sh\n" > "$TEST_ROOT/t"; MODE 755 "$TEST_ROOT/t"
}' 'stub() {
  MODE u+x "$1"
}
@test "x" {
  stub "$TEST_ROOT/t"
}'; do
    f=$(exec_test "$body")
    run bash "$REPO_ROOT/tools/check-case-exec.sh" "$f"
    [ "$status" -ne 0 ] || { echo "not refused: $body"; false; }
    [[ "$output" == *"x.bats:"[0-9]* ]] || { echo "the file and line are not named: $output"; false; }
  done
}

@test "R331 selftest exec: the lint accepts an executable made once per file (setup_file, or a fixture builder) and a case marked as the subject" {
  local f
  f=$(exec_test 'stub() {
  MODE +x "$1"
}
built() {
  MODE +x "$TEST_ROOT/u"
}
setup_file() {
  MODE +x "$BATS_FILE_TMPDIR/s"
  stub "$BATS_FILE_TMPDIR/t"
  fixture_build built built
}
@test "x" {
  MODE +x "$TEST_ROOT/v" # exec-subject: the case tests how VBW runs a new executable
}')
  run bash "$REPO_ROOT/tools/check-case-exec.sh" "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}
