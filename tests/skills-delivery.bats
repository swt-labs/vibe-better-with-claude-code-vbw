#!/usr/bin/env bats
# R321 (T286, #756; docs/workflows.md): the agent that builds a plan, and the Dev that fixes
# a finding of that plan, gets in its prompt the full instructions of exactly the skills the
# plan names, with each skill's folder; no other skill's text, and none for a plan that names
# none. vbw next --json carries them at the build and fix actions (skills.plans or
# skills.fixes: the names; skills.texts: each skill's folder and its SKILL.md text without
# the frontmatter), only in the command's answer; a named skill it cannot read, or one no
# longer granted, stops the step and changes nothing. The text is delivered as written, never
# run. The prompts that carry it are tests/skills-prompts.bats. L1: the kernel on fixture
# projects.

load helper
load fixture-helper

# build_project: R1 to R3, a project command test and lint; tdd a project skill whose text
# holds a shell block and $ARGUMENTS, style a user skill, both granted; P1.1 (R1) names tdd,
# P1.2 (R2, a docs plan) names style, P1.3 (R3) names none. Approved: vbw next answers build.
build_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer gets a refund\n- R3 [auto] A customer gets a receipt\n\n## Commands\n\n- test: sh tests/all.sh\n- lint: sh tests/all.sh\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests .claude/skills/tdd "$CLAUDE_CONFIG_DIR/skills/style"
  printf 'grep -q . src/pay.txt\n' > tests/c1.sh
  printf 'grep -q . src/refund.txt\n' > tests/c2.sh
  printf 'grep -q . src/note.txt\n' > tests/c3.sh
  printf 'true\n' > tests/all.sh
  # The texts as the agents must get them: everything after the frontmatter, as written.
  printf 'Write the failing test first, then the code.\nRun it with $ARGUMENTS.\n\n```!\ntouch pwned\n```\n' > "$TEST_ROOT/tdd-text.md"
  printf 'Keep every line short and plain.\n' > "$TEST_ROOT/style-text.md"
  { printf -- '---\nname: tdd\ndescription: Write the failing test first.\n---\n'; cat "$TEST_ROOT/tdd-text.md"; } > .claude/skills/tdd/SKILL.md
  { printf -- '---\nname: style\ndescription: Keep lines short.\n---\n'; cat "$TEST_ROOT/style-text.md"; } > "$CLAUDE_CONFIG_DIR/skills/style/SKILL.md"
  git add -A && git commit -q -m "chore: start"
  "$VBW" config set skills tdd style > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1", "R2", "R3"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt"], after: [], role: "dev", tasks: ["pay"], skills: ["tdd"]},
            {id: "P1.2", phase: "P1", title: "Refund", reqs: ["R2"], files: ["src/refund.txt"], after: [], role: "docs", tasks: ["refund"], skills: ["style"]},
            {id: "P1.3", phase: "P1", title: "Note", reqs: ["R3"], files: ["src/note.txt"], after: [], role: "dev", tasks: ["note"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]},
             {id: "C2", req: "R2", run: ["sh", "tests/c2.sh"], files: ["tests/c2.sh"]},
             {id: "C3", req: "R3", run: ["sh", "tests/c3.sh"], files: ["tests/c3.sh"]}],
    rules: [{req: "R1", text: "paying writes pay.txt", check: "C1"}, {req: "R2", text: "a refund writes refund.txt", check: "C2"},
            {req: "R3", text: "a receipt writes note.txt", check: "C3"}]}' | "$VBW" apply > /dev/null || { echo "the plan was not applied"; return 1; }
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
}

# fixing_project: build_project built and proved, then three open fixes: F1 for R1 (served
# by P1.1), F2 for the test command naming src/refund.txt (P1.2's file), F3 for lint naming
# no file. vbw next answers fix.
fixing_project() {
  build_project || return 1
  local p
  for p in 1:pay 2:refund 3:note; do
    printf 'x\n' > "src/${p#*:}.txt"
    "$VBW" commit "P1.${p%%:*}" "feat(shop): ${p#*:}" > /dev/null
    # shellcheck disable=SC1010 # "done" is a vbw subcommand
    "$VBW" plan done "P1.${p%%:*}" > /dev/null
  done
  "$VBW" prove > /dev/null 2>&1 || { echo "the proof failed"; return 1; }
  jq '.fixes = [{id: "F1", req: "R1", attempts: 0, status: "open", note: "pay is broken"},
      {id: "F2", command: "test", attempts: 0, status: "open", note: "the refund test fails", files: ["src/refund.txt"]},
      {id: "F3", command: "lint", attempts: 0, status: "open", note: "lint fails"}]' .vbw/record.json > "$TEST_ROOT/e.json" \
    && cp "$TEST_ROOT/e.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
}

setup_file() {
  fixture_build build build_project
  fixture_build fixing fixing_project
}
setup() { fixture_copy build; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

kept() { cp .vbw/record.json "$TEST_ROOT/kept.json"; }
unchanged() { cmp -s .vbw/record.json "$TEST_ROOT/kept.json" || { echo "the record changed"; return 1; }; }
next_json() { run "$VBW" next --json < /dev/null; }

@test "R321 next: at the build action vbw next --json names each plan's skills and gives each skill's folder and its SKILL.md text without the frontmatter; a plan naming none has no entry; the kept answer carries none" {
  next_json
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.action == "build" and (.detail.plans | sort) == ["P1.1", "P1.2", "P1.3"]' > /dev/null || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.skills.plans == {"P1.1": ["tdd"], "P1.2": ["style"]}' > /dev/null || { echo "skills: $(printf '%s' "$output" | jq -c '.skills.plans')"; false; }
  printf '%s' "$output" | jq -e --arg p "$PROJECT/.claude/skills/tdd" --arg u "$CLAUDE_CONFIG_DIR/skills/style" \
      --rawfile t "$TEST_ROOT/tdd-text.md" --rawfile s "$TEST_ROOT/style-text.md" \
      '.skills.texts == {tdd: {folder: $p, text: $t}, style: {folder: $u, text: $s}}' > /dev/null \
    || { echo "texts: $(printf '%s' "$output" | jq -c '.skills.texts')"; false; }
  jq -e 'has("skills") | not' .vbw/runtime/next.json > /dev/null || { echo "the kept answer carries the skills"; false; }
}

@test "R321 next: the skill text is delivered as written, never run: its shell block and \$ARGUMENTS stay text and nothing runs" {
  next_json
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.skills.texts.tdd.text | contains("```!\ntouch pwned\n```") and contains("$ARGUMENTS")' > /dev/null || { echo "$output"; false; }
  [ -z "$(find "$TEST_ROOT" -name pwned)" ] || { echo "the skill's shell block ran"; false; }
}

@test "R321 next: at the fix action each fix carries the skills of the plans it serves: its requirement's plans, or for a fix with no requirement the plans listing one of its recorded files, and none otherwise" {
  fixture_copy fixing
  next_json
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.action == "fix"' > /dev/null || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '.skills.fixes == {"F1": ["tdd"], "F2": ["style"]}' > /dev/null || { echo "skills: $(printf '%s' "$output" | jq -c '.skills')"; false; }
  printf '%s' "$output" | jq -e --rawfile t "$TEST_ROOT/tdd-text.md" --rawfile s "$TEST_ROOT/style-text.md" \
    '(.skills.texts | keys) == ["style", "tdd"] and .skills.texts.tdd.text == $t and .skills.texts.style.text == $s' > /dev/null || { echo "$output"; false; }
}

@test "R321 next: a named skill whose SKILL.md is deleted or empty stops the step, naming the skill and the exact path VBW read; the record is unchanged" {
  rm .claude/skills/tdd/SKILL.md
  kept
  next_json
  [ "$status" -ne 0 ] || { echo "the step went on: $output"; false; }
  [[ "$output" == *"tdd"* && "$output" == *"$PROJECT/.claude/skills/tdd/SKILL.md"* ]] || { echo "$output"; false; }
  unchanged
  fixture_copy build
  : > "$CLAUDE_CONFIG_DIR/skills/style/SKILL.md"
  kept
  next_json
  [ "$status" -ne 0 ] || { echo "the step went on: $output"; false; }
  [[ "$output" == *"style"* && "$output" == *"$CLAUDE_CONFIG_DIR/skills/style/SKILL.md"* ]] || { echo "$output"; false; }
  unchanged
  fixture_copy fixing
  : > "$CLAUDE_CONFIG_DIR/skills/style/SKILL.md"
  kept
  next_json
  [ "$status" -ne 0 ] && [[ "$output" == *"$CLAUDE_CONFIG_DIR/skills/style/SKILL.md"* ]] || { echo "the fix step went on: $output"; false; }
  unchanged
}

@test "R321 next: a plan naming a skill that is no longer granted is refused at the step, naming the plan, the skill and how to grant it again or change the plan" {
  jq '.settings.skills = ["style"]' .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  kept
  next_json
  [ "$status" -ne 0 ] || { echo "the step went on: $output"; false; }
  [[ "$output" == *"P1.1"* && "$output" == *"tdd"* && "$output" == *"vbw config set skills"* ]] || { echo "$output"; false; }
  [[ "$output" == *"vbw apply --patch"* ]] || { echo "the refusal does not say how to change the plan: $output"; false; }
  unchanged
}

@test "R321 next: at the prove action (open fixes, code changed since the proof) an unreadable skill does not stop the step: a proof hands no skill text to anyone" {
  fixture_copy fixing
  printf 'y\n' > src/pay.txt
  git add src/pay.txt && git commit -q -m "feat(shop): pay again"
  rm .claude/skills/tdd/SKILL.md
  kept
  next_json
  [ "$status" -eq 0 ] || { echo "the proof step stopped: $output"; false; }
  printf '%s' "$output" | jq -e '.action == "prove" and (.skills == null)' > /dev/null || { echo "$output"; false; }
  unchanged
}
