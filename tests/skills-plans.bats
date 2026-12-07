#!/usr/bin/env bats
# R320 (T286, #756; docs/workflows.md, docs/record.md): the Lead names, for each plan, the
# granted skills its work needs. vbw next --json gives the plan step each granted skill's
# name and description (from its SKILL.md frontmatter, one line, "no description" when it
# has none) and stops on a skill it cannot read; a plan's optional skills field is kept by
# every vbw apply mode, refused when it names a skill not granted or one skill twice, and
# shown by vbw show plan. The prompts (planning workflow, router, lead.md) are
# tests/skills-prompts.bats. L1: the kernel on a fixture project.

load helper
load fixture-helper

# plans_project: a project with R1 to R3 and three granted skills: tdd in the project (a
# quoted one-line description), style in the user's folder (a folded description on two
# lines) and nodesc in the project (no description). No phases yet: vbw next answers plan.
plans_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer gets a refund\n- R3 [auto] A customer gets a receipt\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p .claude/skills/tdd .claude/skills/nodesc "$CLAUDE_CONFIG_DIR/skills/style"
  printf -- '---\nname: tdd\ndescription: "Write the failing test first."\n---\n\nWrite the test first.\n' > .claude/skills/tdd/SKILL.md
  printf -- '---\nname: style\ndescription: >\n  Keep lines short\n  and plain.\n---\n\nShort lines.\n' > "$CLAUDE_CONFIG_DIR/skills/style/SKILL.md"
  printf -- '---\nname: nodesc\n---\n\nNo description above.\n' > .claude/skills/nodesc/SKILL.md
  git add -A && git commit -q -m "chore: skills"
  "$VBW" config set skills tdd style nodesc > /dev/null
}

setup_file() { fixture_build plans plans_project; }
setup() { fixture_copy plans; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# The milestone's plan document: P1.1 names tdd and style, P1.2 names none.
DOC='{phases: [{id: "P1", title: "Shop", reqs: ["R1", "R2"], goal: "g", criteria: ["c"], tier: "standard"}],
  plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.sh"], after: [], role: "dev", tasks: ["pay"], skills: ["tdd", "style"]},
          {id: "P1.2", phase: "P1", title: "Refund", reqs: ["R2"], files: ["src/refund.sh"], after: [], role: "dev", tasks: ["refund"]}],
  checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]},
           {id: "C2", req: "R2", run: ["sh", "tests/refund.sh"], files: ["tests/refund.sh"]}],
  rules: [{req: "R1", text: "paying prints paid", check: "C1"}, {req: "R2", text: "a refund prints refunded", check: "C2"}]}'

# apply_doc [FILTER]: vbw apply of DOC changed by FILTER.
apply_doc() { jq -nc "$DOC | ${1:-.}" | "$VBW" apply; }
plan_of() { jq -c --arg p "$1" '.plans[] | select(.id == $p)' .vbw/record.json; }
kept() { cp .vbw/record.json "$TEST_ROOT/kept.json"; }
unchanged() { cmp -s .vbw/record.json "$TEST_ROOT/kept.json" || { echo "the record changed"; return 1; }; }

@test "R320 apply: a plan's skills are stored as given, in order; a plan without them, or with an empty list, is stored without the field" {
  run apply_doc '.plans[1].skills = []'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  plan_of P1.1 | jq -e '.skills == ["tdd", "style"]' || { plan_of P1.1; false; }
  plan_of P1.2 | jq -e 'has("skills") | not' || { plan_of P1.2; false; }
}

@test "R320 apply: a plan naming a skill that is not granted is refused, naming the plan, the skill and how to grant it; nothing is written" {
  kept
  run apply_doc '.plans[0].skills = ["tdd", "lint"]'
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [[ "$output" == *"P1.1"* && "$output" == *"lint"* ]] || { echo "$output"; false; }
  [[ "$output" == *"vbw config set skills"* || "$output" == *"/vbw:skills"* ]] || { echo "the refusal does not say how to grant it: $output"; false; }
  unchanged
}

@test "R320 apply: a plan naming the same skill twice is refused, naming the plan and the skill; nothing is written" {
  kept
  run apply_doc '.plans[0].skills = ["tdd", "tdd"]'
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [[ "$output" == *"P1.1"* && "$output" == *"tdd"* && "$output" == *"twice"* ]] || { echo "$output"; false; }
  unchanged
}

@test "R320 apply: --patch merges a plan's skills, keeps them when the patch leaves them out, removes them with null and refuses an ungranted one" {
  apply_doc > /dev/null
  run sh -c 'printf "%s" "$1" | "$2" apply --patch' _ '{"plans": [{"id": "P1.2", "skills": ["nodesc"]}]}' "$VBW"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  plan_of P1.2 | jq -e '.skills == ["nodesc"] and .tasks == ["refund"]' || { plan_of P1.2; false; }
  plan_of P1.1 | jq -e '.skills == ["tdd", "style"]' || { plan_of P1.1; false; }
  run sh -c 'printf "%s" "$1" | "$2" apply --patch' _ '{"plans": [{"id": "P1.1", "title": "Pay now"}]}' "$VBW"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  plan_of P1.1 | jq -e '.title == "Pay now" and .skills == ["tdd", "style"]' || { plan_of P1.1; false; }
  run sh -c 'printf "%s" "$1" | "$2" apply --patch' _ '{"plans": [{"id": "P1.1", "skills": null}]}' "$VBW"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  plan_of P1.1 | jq -e 'has("skills") | not' || { plan_of P1.1; false; }
  kept
  run sh -c 'printf "%s" "$1" | "$2" apply --patch' _ '{"plans": [{"id": "P1.2", "skills": ["lint"]}]}' "$VBW"
  [ "$status" -ne 0 ] && [[ "$output" == *"P1.2"* && "$output" == *"lint"* ]] || { echo "$output"; false; }
  unchanged
}

@test "R320 apply: --add keeps the skills of the milestone's plans and stores a new plan's skills" {
  apply_doc > /dev/null
  run sh -c 'printf "%s" "$1" | "$2" apply --add' _ '{"phases": [{"id": "P2", "title": "Receipt", "reqs": ["R3"], "goal": "g", "criteria": ["c"], "tier": "standard"}],
    "plans": [{"id": "P2.1", "phase": "P2", "title": "Receipt", "reqs": ["R3"], "files": ["src/receipt.sh"], "after": [], "role": "dev", "tasks": ["receipt"], "skills": ["style"]}],
    "checks": [{"id": "C3", "req": "R3", "run": ["sh", "tests/receipt.sh"], "files": ["tests/receipt.sh"]}],
    "rules": [{"req": "R3", "text": "a receipt prints sent", "check": "C3"}]}' "$VBW"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  plan_of P1.1 | jq -e '.skills == ["tdd", "style"]' || { plan_of P1.1; false; }
  plan_of P2.1 | jq -e '.skills == ["style"]' || { plan_of P2.1; false; }
}

@test "R320 show: vbw show plan prints a skills line for a plan that names skills and none for one that names none; --json carries the list" {
  apply_doc > /dev/null
  vbw_run show plan P1.1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qx 'skills: tdd, style' || { echo "$output"; false; }
  vbw_run show plan P1.2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  ! printf '%s\n' "$output" | grep -q '^skills:' || { echo "$output"; false; }
  vbw_run show plan P1.1 --json
  printf '%s' "$output" | jq -e '.plan.skills == ["tdd", "style"]' > /dev/null || { echo "$output"; false; }
  vbw_run show plan P1.2 --json
  printf '%s' "$output" | jq -e '.plan | has("skills") | not' > /dev/null || { echo "$output"; false; }
}

@test "R320 next: at the plan action vbw next --json carries each granted skill's name and one-line description in the order granted, 'no description' for one without, and the kept answer carries none" {
  run "$VBW" next --json < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.action == "plan"' > /dev/null || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.skills.granted == [{name: "tdd", description: "Write the failing test first."},
      {name: "style", description: "Keep lines short and plain."}, {name: "nodesc", description: "no description"}]' > /dev/null \
    || { echo "skills: $(printf '%s' "$output" | jq -c .skills)"; false; }
  jq -e 'has("skills") | not' .vbw/runtime/next.json > /dev/null || { echo "the kept answer carries the skills"; false; }
}

@test "R320 next: with no skills granted the answer carries no skills" {
  "$VBW" config set skills default > /dev/null
  run "$VBW" next --json < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.action == "plan" and (has("skills") | not)' > /dev/null || { echo "$output"; false; }
}

@test "R320 next: a granted skill whose SKILL.md cannot be read stops the plan step, naming the skill and the path VBW read; the record is unchanged" {
  rm .claude/skills/tdd/SKILL.md
  kept
  run "$VBW" next --json < /dev/null
  [ "$status" -ne 0 ] || { echo "the step went on: $output"; false; }
  [[ "$output" == *"tdd"* && "$output" == *"$PROJECT/.claude/skills/tdd/SKILL.md"* ]] || { echo "$output"; false; }
  unchanged
}
