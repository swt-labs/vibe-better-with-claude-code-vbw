#!/usr/bin/env bats
# R347 (T328; Claude Code 2.1.339 announced a change for hooks that edit a tool's input once
# auto mode's built-in safety check ends): the approval menu keeps recording the user's
# answer on current Claude Code. The hooks reference (code.claude.com/docs/en/hooks,
# "PreToolUse decision control", "updatedInput in auto mode", "PreToolUse ask decisions in
# auto mode") says updatedInput with "ask" shows the changed input to the user, that an "ask"
# in auto mode goes to the permission prompt and the classifier does not decide it, and that
# only updatedInput with no permissionDecision can be denied as changed after review. So the
# approval hook answers ask with updatedInput, never allow and never updatedInput alone, and
# its header cites that passage and the Claude Code version it was read at. The real-user
# approval scenario (tools/l3-suite.sh approval) records the Claude Code version and the
# permission mode it ran under. L1 for the hook and its header; the result file holds an L3
# run's outcome.

load helper
load approve-choice-helper

setup() {
  vbw_setup
  approve_choice_project
  FP=$(fingerprint)
}
teardown() { vbw_teardown; }

# version_at_least VERSION MIN: VERSION (x.y.z) is MIN or later.
version_at_least() {
  jq -en --arg v "$1" --arg m "$2" '($v | split(".") | map(tonumber)) >= ($m | split(".") | map(tonumber))' > /dev/null 2>&1
}

@test "R347 answer: in auto mode the approval hook answers ask with updatedInput holding the question named by its contract, never allow and never updatedInput without a decision" {
  run bash -c 'jq -nc --arg q "Approve the plan?" --arg d "$1" \
    "{hook_event_name: \"PreToolUse\", session_id: \"s1\", cwd: \$d, permission_mode: \"auto\", tool_name: \"AskUserQuestion\",
      tool_input: {questions: [{question: \$q, header: \"Approval\", multiSelect: false,
        options: [{label: \"Approve\", description: \"x\"}, {label: \"Not yet\", description: \"x\"}]}]}}"' _ "$PROJECT"
  [ "$status" -eq 0 ]
  run vbw_hook PreToolUse AskUserQuestion <<< "$output"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e --arg fp "$FP" '.hookSpecificOutput
    | .permissionDecision == "ask" and (.updatedInput.questions[0].question | startswith("Approve contract \($fp)? "))
      and (.updatedInput | has("answers") | not)' || { echo "$output"; false; }
}

@test "R347 cited: plugin/hooks/approve-ask.sh's header cites the hooks reference passage on ask decisions in auto mode and the Claude Code version it was read at, 2.1.347 or later" {
  local head v
  head=$(awk 'NR > 1 && !/^#/ { exit } NR > 1' "$PLUGIN_ROOT/hooks/approve-ask.sh")
  printf '%s\n' "$head" | grep -q 'code.claude.com/docs/en/hooks' || { echo "the header does not cite the hooks reference"; false; }
  printf '%s\n' "$head" | grep -qi 'auto mode' || { echo "the header does not say what auto mode does with ask"; false; }
  v=$(printf '%s\n' "$head" | grep -oE 'Claude Code (v)?2\.[0-9]+\.[0-9]+' | grep -oE '2\.[0-9]+\.[0-9]+' | tail -n 1)
  [ -n "$v" ] && version_at_least "$v" 2.1.347 || { echo "no Claude Code version of 2.1.347 or later in the header: '$v'"; false; }
}

@test "R347 run: tools/l3-results/approval.json records a passing approval run on Claude Code 2.1.347 or later in auto mode, at L3, the menu's Approve recorded" {
  local r="$REPO_ROOT/tools/l3-results/approval.json"
  [ -f "$r" ] || { echo "no approval result"; false; }
  jq -e '.scenario == "approval" and .passed == true and .evidence_level == "L3" and .permission_mode == "auto"
    and (.claude_version | type == "string") and .facts.approved_by_enter == true' "$r" > /dev/null \
    || { jq -c '{passed, evidence_level, permission_mode, claude_version, facts}' "$r"; false; }
  version_at_least "$(jq -r .claude_version "$r")" 2.1.347 || { echo "run on Claude Code $(jq -r .claude_version "$r")"; false; }
}
