#!/usr/bin/env bats
# R320, R321 (T286, #756; docs/workflows.md): what each agent's prompt carries of the granted
# skills. The planning workflow gives the Lead each granted skill's name and description
# (args.skills.granted) and no other agent anything; the build workflow gives each plan's
# builder, Dev or Docs, the full text of the skills its plan names, under a heading naming
# the skill and its folder (args.skills.plans, args.skills.texts); the fix workflow gives a
# group's Dev the union of its fixes' skills, each once (args.skills.fixes); a plan or group
# naming none gets a prompt with no skill text, the one it gets without any skills; QA, the
# Lead, the Architect, the Scout and the Debugger never get skill text (D774). The router
# passes the answer's skills to every workflow and names skills on plans itself in the
# express plan step; lead.md, dev.md and docs.md say how skills are named and followed;
# the Skill tool stays refused for every agent (D771). The docs describe it. L1: the
# workflows with a stubbed runtime (tests/helpers/run-workflow.js), no fixture project, and
# the text of the agents, the router and the docs.

load helper

RUN="$BATS_TEST_DIRNAME/helpers/run-workflow.js"
WF="$PLUGIN_ROOT/workflows"
OK='{"ended":true,"recorded":true,"report":"all recorded; run ended"}'

# The planning workflow.
REQS='[{"id":"R1","proof":"auto","text":"x"}]'
SCOPE='{"phases":[{"id":"P1","title":"a","reqs":["R1"],"goal":"g","criteria":["c"]}],"notes":[]}'
LEAD='{"applied":true,"summary":"s","blockers":[]}'
NONE='{"decisions":[]}'
GRANTED='{"granted":[{"name":"tdd","description":"Write the failing test first."},{"name":"style","description":"Keep lines short and plain."}]}'
plan_run() {
  node "$RUN" "$WF/planning.js" "$(jq -nc --argjson r "$REQS" --argjson x "$1" '{requirements: $r, session: "s"} + $x')" \
    "$(jq -nc --argjson s "$SCOPE" --argjson l "$LEAD" --argjson n "$NONE" --argjson k "$OK" '{"architect (decide)": $n, "architect (scope)": $s, "lead": $l, "close run": $k}')"
}

# The build and fix workflows.
DONE='{"status":"done","summary":"s","notes":[],"refused":[]}'
TEXTS='{"tdd":{"folder":"/work/shop/.claude/skills/tdd","text":"TDD TEXT: write the failing test first."},"style":{"folder":"/home/u/.claude/skills/style","text":"STYLE TEXT: keep lines short."}}'
build_run() {
  node "$RUN" "$WF/building.js" "$(jq -nc --argjson x "$1" '{plans: ["P1.1", "P1.2", "P1.3"], docs: ["P1.2"], session: "s"} + $x')" \
    "$(jq -nc --argjson d "$DONE" --argjson k "$OK" '{"dev P1.1": $d, "docs P1.2": $d, "dev P1.3": $d, "close run": $k}')"
}
fix_run() {
  node "$RUN" "$WF/fixing.js" "$(jq -nc --argjson x "$1" '{groups: [["F1", "F2"], ["F3"]], session: "s"} + $x')" \
    "$(jq -nc --argjson d "$DONE" --argjson k "$OK" '{"F1+F2": $d, "F3": $d, "close run": $k}')"
}
prompt_of() { printf '%s' "$1" | jq -r --arg l "$2" '[.calls[] | select(.opts.label == $l)][0].prompt'; }
# count TEXT NEEDLE: how many times NEEDLE occurs in TEXT.
count() { printf '%s' "$1" | grep -oF -- "$2" | wc -l | tr -d ' '; }
# flat FILE: FILE on one line; a dot inside a name (SKILL.md, .claude) does not end a sentence.
flat() { tr '\n' ' ' < "$1" | tr -s ' ' | sed -e 's/\.md/_md/g' -e 's/\.claude/_claude/g'; }

@test "R320 lead: the planning workflow gives the Lead each granted skill's name and description, and no other agent gets them" {
  command -v node > /dev/null 2>&1 || skip "node is not installed"
  run plan_run "$(jq -nc --argjson g "$GRANTED" '{skills: $g}')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local p
  p=$(prompt_of "$output" lead)
  [[ "$p" == *"tdd"* && "$p" == *"Write the failing test first."* && "$p" == *"style"* && "$p" == *"Keep lines short and plain."* ]] || { echo "$p"; false; }
  printf '%s' "$output" | jq -e '[.calls[] | select(.opts.label != "lead") | .prompt | select(contains("Write the failing test first."))] | length == 0' > /dev/null \
    || { echo "another agent got the skills"; false; }
}

@test "R320 lead: with no skills granted the Lead's prompt carries no skills text" {
  command -v node > /dev/null 2>&1 || skip "node is not installed"
  local x
  for x in '{}' '{"skills":{"granted":[]}}'; do
    run plan_run "$x"
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    ! prompt_of "$output" lead | grep -qi 'skill' || { echo "args $x: $(prompt_of "$output" lead)"; false; }
  done
}

@test "R320 lead: the Lead's specification says a plan names a granted skill only when its work needs it, and that QA is never given skills" {
  local f="$PLUGIN_ROOT/agents/lead.md"
  flat "$f" | grep -Eiq 'skills?[^.]*only when[^.]*(needs|need)' || { echo "lead.md does not say when a plan names a skill"; false; }
  flat "$f" | grep -Eiq 'QA[^.]*never[^.]*skill|never[^.]*skills?[^.]*QA' || { echo "lead.md does not say QA is never given skills"; false; }
}

@test "R320 lead: the router passes the answer's skills into every workflow's args and names granted skills on plans in the express plan step" {
  local v="$PLUGIN_ROOT/skills/vibe/SKILL.md"
  grep -E 'top-level' "$v" | grep -qF '`skills`' || { echo "the router does not pass skills to the workflows"; false; }
  grep -qF 'skills.granted' "$v" || { echo "the express plan step does not use the granted skills"; false; }
}

@test "R320 docs: docs/workflows.md and docs/record.md describe a plan's skills field, the apply refusal and what the Lead sees" {
  local w="$REPO_ROOT/docs/workflows.md" r="$REPO_ROOT/docs/record.md"
  grep -E '^\| `plans\[\]` \|' "$r" | grep -qF '`skills`' || { echo "the plans row of $r has no skills field"; false; }
  flat "$w" | grep -Eiq 'skills?[^.]*not granted[^.]*refus|refus[^.]*skills?[^.]*not granted' || { echo "$w does not describe the apply refusal"; false; }
  flat "$w" | grep -Eiq 'Lead[^.]*names?[^.]*description' || { echo "$w does not say the Lead sees names and descriptions"; false; }
}

@test "R321 prompts: the build workflow gives each plan's builder, Dev or Docs, the full text of its plan's skills under a heading naming the skill and its folder, and no other skill's text" {
  command -v node > /dev/null 2>&1 || skip "node is not installed"
  run build_run "$(jq -nc --argjson t "$TEXTS" '{skills: {plans: {"P1.1": ["tdd"], "P1.2": ["style"]}, texts: $t}}')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local dev docs
  dev=$(prompt_of "$output" "dev P1.1")
  docs=$(prompt_of "$output" "docs P1.2")
  [[ "$dev" == *"TDD TEXT: write the failing test first."* && "$dev" == *"/work/shop/.claude/skills/tdd"* && "$dev" != *"STYLE TEXT"* ]] || { echo "$dev"; false; }
  [[ "$docs" == *"STYLE TEXT: keep lines short."* && "$docs" == *"/home/u/.claude/skills/style"* && "$docs" != *"TDD TEXT"* ]] || { echo "$docs"; false; }
  printf '%s\n' "$dev" | grep -F '/work/shop/.claude/skills/tdd' | grep -qw 'tdd' || { echo "no heading names tdd with its folder: $dev"; false; }
  printf '%s' "$dev" | grep -Eiq 'may read[^.]*(files|folder)' || { echo "the Dev is not told it may read the skill's files: $dev"; false; }
  # The Dev prompt still starts as before (tests/packs.bats pins the source line).
  [[ "$dev" == "Execute VBW plan P1.1. Start with: vbw show plan P1.1; then "* ]] || { echo "$dev"; false; }
}

@test "R321 prompts: a plan or fix group naming no skill gets no skill text: its prompt is the one it gets with no skills at all" {
  command -v node > /dev/null 2>&1 || skip "node is not installed"
  local with without
  run build_run "$(jq -nc --argjson t "$TEXTS" '{skills: {plans: {"P1.1": ["tdd"], "P1.2": ["style"]}, texts: $t}}')"
  with=$(prompt_of "$output" "dev P1.3")
  run build_run '{}'
  without=$(prompt_of "$output" "dev P1.3")
  [ -n "$with" ] && [ "$with" = "$without" ] || { echo "with: $with"; echo "without: $without"; false; }
  ! printf '%s' "$with" | grep -qi 'skill' || { echo "$with"; false; }
  run fix_run "$(jq -nc --argjson t "$TEXTS" '{skills: {fixes: {"F1": ["tdd"], "F2": ["tdd", "style"]}, texts: $t}}')"
  with=$(prompt_of "$output" "F3")
  run fix_run '{}'
  without=$(prompt_of "$output" "F3")
  [ -n "$with" ] && [ "$with" = "$without" ] || { echo "with: $with"; echo "without: $without"; false; }
}

@test "R321 prompts: the fix workflow gives a group's Dev the union of its fixes' skills, each once, with their folders" {
  command -v node > /dev/null 2>&1 || skip "node is not installed"
  run fix_run "$(jq -nc --argjson t "$TEXTS" '{skills: {fixes: {"F1": ["tdd"], "F2": ["tdd", "style"]}, texts: $t}}')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local p
  p=$(prompt_of "$output" "F1+F2")
  [ "$(count "$p" 'TDD TEXT: write the failing test first.')" -eq 1 ] || { echo "tdd's text is not there exactly once: $p"; false; }
  [ "$(count "$p" 'STYLE TEXT: keep lines short.')" -eq 1 ] || { echo "style's text is not there exactly once: $p"; false; }
  [[ "$p" == *"/work/shop/.claude/skills/tdd"* && "$p" == *"/home/u/.claude/skills/style"* ]] || { echo "$p"; false; }
}

@test "R321 prompts: QA, the Lead, the Architect, the Scout and the Debugger never get skill text" {
  command -v node > /dev/null 2>&1 || skip "node is not installed"
  local sk f
  sk=$(jq -nc --argjson t "$TEXTS" '{skills: {plans: {"P1.1": ["tdd"]}, fixes: {"F1": ["tdd"]}, granted: [{name: "tdd", description: "d"}], texts: $t}}')
  run node "$RUN" "$WF/verifying.js" "$(jq -nc --argjson x "$sk" '{phases: ["P1"], session: "s"} + $x')" \
    "$(jq -nc --argjson k "$OK" '{"qa P1": {verdict: "pass", checks: [], refused: []}, "close run": $k}')"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '[.calls[].prompt | select(contains("TDD TEXT"))] | length == 0' > /dev/null || { echo "QA got skill text"; false; }
  run plan_run "$sk"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '[.calls[].prompt | select(contains("TDD TEXT"))] | length == 0' > /dev/null || { echo "a planning agent got skill text"; false; }
  run build_run "$sk"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(prompt_of "$output" "close run" | grep -c 'TDD TEXT')" -eq 0 ] || { echo "the build's closing Lead got skill text"; false; }
  run fix_run "$sk"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(prompt_of "$output" "close run" | grep -c 'TDD TEXT')" -eq 0 ] || { echo "the fix's closing Lead got skill text"; false; }
  for f in verifying researching investigating mapping; do
    ! grep -q 'skills' "$WF/$f.js" || { echo "$f.js reads the skills"; false; }
  done
}

@test "R321 agents: the Dev's and the Docs agent's specifications say skill text in the prompt was granted by the user for this plan, is followed where it applies, and that the plan's rules and checks win over a skill's advice" {
  local role f
  for role in dev docs; do
    f="$PLUGIN_ROOT/agents/$role.md"
    flat "$f" | grep -Eiq 'skill[^.]*granted[^.]*(user|plan)' || { echo "$role.md does not say the skill text was granted for the plan"; false; }
    flat "$f" | grep -Eiq 'skill[^.]*(follow|apply|applies)' || { echo "$role.md does not say to follow it where it applies"; false; }
    flat "$f" | grep -Eiq 'rules and checks win|rules and checks[^.]*over[^.]*skill' || { echo "$role.md does not say the plan's rules and checks win"; false; }
  done
}

@test "R321 agents: the Skill tool stays refused for every VBW agent: the guard's own lists hold no Skill and every agent file disallows it" {
  local f n=0 own
  own=$(sed -n '/^def own_list:/,/^};/p' "$PLUGIN_ROOT/hooks/guard-tools.jq")
  [ -n "$own" ] || { echo "no own_list in guard-tools.jq"; false; }
  ! printf '%s' "$own" | grep -qw 'Skill' || { echo "a role's own list holds Skill: $own"; false; }
  for f in "$PLUGIN_ROOT"/agents/*.md; do
    n=$((n + 1))
    awk 'NR == 1 && /^---$/ { on = 1; next } on && /^---$/ { exit } on' "$f" | grep -E '^disallowedTools:' | grep -qE '(^|[ ,:])Skill(,|$)' \
      || { echo "$f does not disallow Skill"; false; }
  done
  [ "$n" -eq 7 ] || { echo "$n agent files, not 7"; false; }
}

@test "R321 docs: docs/workflows.md says what each role receives and that an unreadable skill stops the step" {
  local w="$REPO_ROOT/docs/workflows.md" sec
  sec=$(flat "$w" | sed -e 's/.*\*\*Skills by role\.\*\*//' -e 's/\*\*MCP tools by role.*//')
  [ -n "$sec" ] && [ "${#sec}" -lt 3000 ] || { echo "$w has no Skills by role section"; false; }
  printf '%s' "$sec" | grep -Eiq 'full (text|instructions)[^.]*skills?|skills?[^.]*full (text|instructions)' || { echo "$w does not say builders and fixers get the full text"; false; }
  printf '%s' "$sec" | grep -Eiq 'QA[^.]*(no|never|nothing)[^.]*skill|skill[^.]*never[^.]*QA' || { echo "$w does not say QA gets no skill"; false; }
  printf '%s' "$sec" | grep -Eiq 'SKILL_md[^.]*(cannot be read|unreadable|missing)[^.]*stop|stop[^.]*(cannot be read|unreadable)[^.]*skill' || { echo "$w does not describe the stop on an unreadable skill"; false; }
}
