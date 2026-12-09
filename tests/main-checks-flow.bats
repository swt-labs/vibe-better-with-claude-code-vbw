#!/usr/bin/env bats
# R324 (T227, D784): the step between waves is the main session's. The /vbw:vibe router has a
# main step that runs vbw check --main itself, before any next build; the loop hands the main
# action to the session like the steps that need it, never ending on it; the build workflow
# never runs a main-session check. L1: the text of the router, the loop step and the workflow.

load helper

@test "R324 flow: the router carries out the main action in the main session with vbw check --main, then reads vbw next again" {
  local skill step
  skill="$PLUGIN_ROOT/skills/vibe/SKILL.md"
  step=$(awk '/^\*\*main\*\*/ {p=1} p && /^$/ {exit} p' "$skill")
  [ -n "$step" ] || { echo "the router has no **main** step"; false; }
  [[ "$step" == *"vbw check --main"* ]] || { echo "the main step does not run vbw check --main: $step"; false; }
  [[ "$step" == *"vbw next"* ]] || { echo "the main step does not go on with vbw next: $step"; false; }
  [[ "$step" != *"Workflow"* ]] || { echo "the main step starts a workflow: $step"; false; }
}

@test "R324 flow: the loop hands the main action to the session, as it does build and prove, and the build workflow never runs a main-session check" {
  local line
  line=$(grep -E '^ *[a-z |-]*\bbuild\b[a-z |-]*\)$' "$PLUGIN_ROOT/lib/loop-step.sh")
  [ -n "$line" ] || { echo "no case line of the loop step names build"; false; }
  [[ " $line " == *" main "* || "$line" == *"| main"* || "$line" == *"main |"* ]] || { echo "the loop's hand-back case does not name main: $line"; false; }
  ! grep -qE 'check --main' "$PLUGIN_ROOT/workflows/building.js" || { echo "building.js runs vbw check --main"; false; }
}
