#!/usr/bin/env bats
# R365 (T368), with R364 (T371): a real-user scenario in tools/l3-suite.sh (L3, the real Claude
# Code TUI) seeds an approved plan whose register is add-only while the project's own rule
# requires the register's header date to change on every change, drives /vbw:vibe through the
# build, and judges in the record and git, never on screen text: the builder's edit refused, the
# amendment moving the register from the plan's adds to its files, the header line changed in a
# commit of the plan, and the plan done in the same session. As in tests/l3-addonly.bats these
# tests do not run Claude Code (L1): they hold the scenario's structure; the last one holds its
# committed result, which the main session writes by running the scenario (vbw check --main).

load helper

SUITE="$REPO_ROOT/tools/l3-suite.sh"
RESULT="$REPO_ROOT/tools/l3-results/addonlylift.json"

# body: the scenario and its seed (addonlylift_seed, when the scenario keeps one apart).
body() { sed -n -e '/^addonlylift_seed()/,/^}/p' -e '/^scenario_addonlylift()/,/^}/p' "$SUITE"; }

@test "R365 scenario: the addonlylift scenario exists, is in the default list and is named in the suite's header" {
  grep -q '^scenario_addonlylift()' "$SUITE" || { echo "no scenario_addonlylift"; false; }
  grep -E '^ALL=' "$SUITE" | grep -qw addonlylift || { echo "addonlylift is not in ALL"; false; }
  sed -n '1,24p' "$SUITE" | grep -qw addonlylift || { echo "the header does not name addonlylift"; false; }
}

@test "R365 scenario: it seeds an add-only register under a header-date rule and judges in the record and git the refused edit, the move to the plan's files, the header line in the plan's commit and the plan done, never the screen" {
  [ -n "$(body)" ] || { echo "no scenario body"; false; }
  body | grep -qF '"adds"' || { echo "the seeded plan has no add-only file"; false; }
  body | grep -qF 'moved from adds to files' || { echo "the amendment moving the file is not judged"; false; }
  body | grep -qF 'refused=true' || { echo "the builder's refused edit is never judged"; false; }
  body | grep -qF 'moved=true' || { echo "the move is never judged"; false; }
  body | grep -qF 'header=true' || { echo "the header line in the plan's commit is never judged"; false; }
  body | grep -qF 'done_p=true' || { echo "the plan's done is never judged"; false; }
  body | grep -qE 'git -C [^ ]+ (show|log)' || { echo "the plan's commits are not read"; false; }
  body | grep -qF 'expect ' || { echo "the scenario expects nothing"; false; }
  body | grep -q 'result_write addonlylift ' || { echo "no result is written"; false; }
  body | grep -qi 'fixture=' || { echo "no fixture is stated"; false; }
  ! body | grep -qE '(^|[^a-z_])screen([^a-z_]|$)' || { echo "the scenario reads the screen"; false; }
}

@test "R365 scenario: it states what it did not test" {
  body | grep -qF "'[\"" || { echo "no not-tested list"; false; }
}

@test "R365 run: tools/l3-results/addonlylift.json records a passing run at L3: the builder's edit refused, the register moved from adds to files, the header line changed in the plan's commit and the plan done" {
  [ -f "$RESULT" ] || { echo "addonlylift has not been run: the main session runs bash tools/l3-suite.sh addonlylift and commits its result"; false; }
  jq -e '.scenario == "addonlylift" and .evidence_level == "L3" and .passed == true
    and (.fixture | type == "string" and length > 0) and (.cost_usd | type == "number" and . > 0)
    and (.not_tested | type == "array" and length > 0)
    and .facts.refused_edit == true and .facts.moved == true and .facts.header_in_commit == true and .facts.plan_done == true' "$RESULT" > /dev/null \
    || { cat "$RESULT"; false; }
}
