#!/usr/bin/env bats
# R323 (T237): a real-user scenario in tools/l3-suite.sh (L3, the real Claude Code TUI) builds
# a milestone whose plans each add lines to one shared register, and judges in the record and
# in git, never on screen text, that the plans adding to it built in one wave and that each
# plan's commit carries only its own lines. As in tests/l3-skills.bats these tests do not run
# Claude Code (L1): they hold the scenario's structure, and a committed result if there is one.

load helper

SUITE="$REPO_ROOT/tools/l3-suite.sh"
RESULT="$REPO_ROOT/tools/l3-results/addonly.json"

body() { sed -n '/^scenario_addonly()/,/^}/p' "$SUITE"; }

@test "R323 scenario: the addonly scenario exists, is in the default list and is named in the suite's header" {
  grep -q '^scenario_addonly()' "$SUITE" || { echo "no scenario_addonly"; false; }
  grep -E '^ALL=' "$SUITE" | grep -qw addonly || { echo "addonly is not in ALL"; false; }
  sed -n '1,24p' "$SUITE" | grep -qw addonly || { echo "the header does not name addonly"; false; }
}

@test "R323 scenario: it judges in the record that plans added to the shared file and built in one wave, and in git that each plan's commit holds only its own lines, never the screen" {
  [ -n "$(body)" ] || { echo "no scenario body"; false; }
  body | grep -qF '.adds' || { echo "the record's add-only files are not read"; false; }
  body | grep -qF 'git show' || { echo "the plans' commits are not read"; false; }
  body | grep -qF 'one_wave=true' || { echo "one_wave is never set"; false; }
  body | grep -qF 'own_lines=true' || { echo "own_lines is never set"; false; }
  body | grep -qF 'expect ' || { echo "the scenario expects nothing"; false; }
  body | grep -q 'result_write addonly ' || { echo "no result is written"; false; }
  body | grep -qi 'fixture=' || { echo "no fixture is stated"; false; }
  ! body | grep -qE '(^|[^a-z_])screen([^a-z_]|$)' || { echo "the scenario reads the screen"; false; }
}

@test "R323 scenario: it states what it did not test" {
  body | grep -qF "'[\"" || { echo "no not-tested list"; false; }
}

@test "R323 scenario: a committed result of it is honest: L3, passed, one wave and each commit with its own lines; none is committed before it ran" {
  if [ ! -f "$RESULT" ]; then skip "addonly has not been run: its status is not run"; fi
  jq -e '.scenario == "addonly" and .evidence_level == "L3" and .passed == true
    and (.fixture | type == "string" and length > 0) and (.cost_usd | type == "number" and . > 0)
    and .facts.one_wave == true and .facts.own_lines == true' "$RESULT" > /dev/null || { cat "$RESULT"; false; }
}
