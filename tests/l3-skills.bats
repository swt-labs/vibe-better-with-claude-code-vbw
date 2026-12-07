#!/usr/bin/env bats
# R321 (T286, #756): a real-user scenario in tools/l3-suite.sh (L3, the real Claude Code
# TUI) grants a project skill to VBW's agents, plans with it and builds. The skill tells
# the builder to put a marker line in every file it writes; the scenario judges in the
# record that a plan named the skill and in the project's files that the builder followed
# it, never on screen text. As in tests/l3-tools.bats these tests do not run Claude Code
# (L1): they hold the scenario's structure, and a committed result if there is one.

load helper

SUITE="$REPO_ROOT/tools/l3-suite.sh"
RESULT="$REPO_ROOT/tools/l3-results/skills.json"

body() { sed -n '/^scenario_skills()/,/^}/p' "$SUITE"; }

@test "R321 scenario: the skills scenario exists, is in the default list and is named in the suite's header" {
  grep -q '^scenario_skills()' "$SUITE" || { echo "no scenario_skills"; false; }
  grep -E '^ALL=' "$SUITE" | grep -qw skills || { echo "skills is not in ALL"; false; }
  sed -n '1,24p' "$SUITE" | grep -qw skills || { echo "the header does not name skills"; false; }
}

@test "R321 scenario: it installs a project skill, grants it with vbw config set skills, and judges in the record and the project's files that a plan named it and the builder followed it, never the screen" {
  [ -n "$(body)" ] || { echo "no scenario body"; false; }
  body | grep -qF '.claude/skills/' || { echo "no project skill is installed"; false; }
  body | grep -qF 'SKILL.md' || { echo "no SKILL.md is written"; false; }
  body | grep -qF 'config set skills' || { echo "the skill is not granted"; false; }
  body | grep -qF 'skills_seed' || { echo "the scenario does not run its seed"; false; }
  sed -n '/^skills_seed()/,/^}/p' "$SUITE" | grep -qF '"$VBW" config set skills house-style' || { echo "the seed does not grant house-style with vbw config set skills"; false; }
  sed -n '/^skills_seed()/,/^}/p' "$SUITE" | grep -qF '# house-style: checked' || { echo "the skill holds no marker"; false; }
  body | grep -qE '\.skills' || { echo "the record's plan skills are not read"; false; }
  body | grep -qF 'sed -n 2p "$dir/greet.sh"' || { echo "the second line of greet.sh is not read"; false; }
  body | grep -qF '[ "$second" = "# house-style: checked" ] && followed=true' || { echo "builder_followed is not true exactly when line 2 is the marker"; false; }
  body | grep -qF 'jq -e '"'"'any(.plans[]?; (.skills // []) | index("house-style"))'"'"'' || { echo "plan_named_skill does not read the plans' skills"; false; }
  body | grep -qF '&& named=true' || { echo "plan_named_skill is not set by that read"; false; }
  body | grep -q 'result_write skills ' || { echo "no result is written"; false; }
  body | grep -qi 'fixture=' || { echo "no fixture is stated"; false; }
  ! body | grep -qE '(^|[^a-z_])screen([^a-z_]|$)' || { echo "the scenario reads the screen"; false; }
}

@test "R321 scenario: it states what it did not test" {
  body | grep -qF "'[\"" || { echo "no not-tested list"; false; }
}

@test "R321 scenario: a committed result of it is honest: L3, passed, a plan named the skill and the builder followed it; none is committed before it ran" {
  if [ ! -f "$RESULT" ]; then skip "skills has not been run: its status is not run"; fi
  jq -e '.scenario == "skills" and .evidence_level == "L3" and .passed == true
    and (.fixture | type == "string" and length > 0) and (.cost_usd | type == "number" and . > 0)
    and .facts.plan_named_skill == true and .facts.builder_followed == true' "$RESULT" > /dev/null || { cat "$RESULT"; false; }
}
