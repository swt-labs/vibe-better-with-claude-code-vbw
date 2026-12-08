#!/usr/bin/env bats
# R324 (T227, D784): a real-user scenario in tools/l3-suite.sh (L3, the real Claude Code TUI)
# builds a plan whose requirement has a check marked for the main session, and judges in the
# record, never on screen text, that the plan waited after its build and turned done only
# after the main session's passing run of that check. As in tests/l3-skills.bats these tests
# do not run Claude Code (L1): they hold the scenario's structure, and a committed result if
# there is one.

load helper

SUITE="$REPO_ROOT/tools/l3-suite.sh"
RESULT="$REPO_ROOT/tools/l3-results/mainchecks.json"

body() { sed -n '/^scenario_mainchecks()/,/^}/p' "$SUITE"; }

@test "R324 scenario: the mainchecks scenario exists, is in the default list and is named in the suite's header" {
  grep -q '^scenario_mainchecks()' "$SUITE" || { echo "no scenario_mainchecks"; false; }
  grep -E '^ALL=' "$SUITE" | grep -qw mainchecks || { echo "mainchecks is not in ALL"; false; }
  sed -n '1,24p' "$SUITE" | grep -qw mainchecks || { echo "the header does not name mainchecks"; false; }
}

@test "R324 scenario: it marks a check for the main session and judges in the record that the plan waited and turned done only after the main session's passing run, never the screen" {
  [ -n "$(body)" ] || { echo "no scenario body"; false; }
  body | grep -qF '.main' || { echo "the record's main-session mark is not read"; false; }
  body | grep -qF 'waiting' || { echo "the waiting state is not read"; false; }
  body | grep -qF 'waited=true' || { echo "waited is never set"; false; }
  body | grep -qF 'done_after_main=true' || { echo "done_after_main is never set"; false; }
  body | grep -qF 'expect ' || { echo "the scenario expects nothing"; false; }
  body | grep -q 'result_write mainchecks ' || { echo "no result is written"; false; }
  body | grep -qi 'fixture=' || { echo "no fixture is stated"; false; }
  ! body | grep -qE '(^|[^a-z_])screen([^a-z_]|$)' || { echo "the scenario reads the screen"; false; }
}

@test "R324 scenario: it states what it did not test" {
  body | grep -qF "'[\"" || { echo "no not-tested list"; false; }
}

@test "R324 scenario: a committed result of it is honest: L3, passed, the plan waited and was done only after the main session's run; none is committed before it ran" {
  if [ ! -f "$RESULT" ]; then skip "mainchecks has not been run: its status is not run"; fi
  jq -e '.scenario == "mainchecks" and .evidence_level == "L3" and .passed == true
    and (.fixture | type == "string" and length > 0) and (.cost_usd | type == "number" and . > 0)
    and .facts.waited == true and .facts.done_after_main == true' "$RESULT" > /dev/null || { cat "$RESULT"; false; }
}
