#!/usr/bin/env bats
# R186: scripted runs (L2) of the closing step on Haiku. tools/close-haiku-run.sh
# builds a practice project in .vbw/runtime/scratch/, opens a run, starts the
# real workflow in a headless Claude Code session with this tree's plugin and a
# Lead model that is not Haiku, and writes what happened to
# tools/baseline/results/close-haiku/<scenario>.json: the closing agent's model,
# the effort the workflow sent it, its answer, the commands it ran in order,
# whether a run was still open afterwards. Scenario: building. A fix round's
# closing step runs no vbw fix done since R316 (the round starts it as a kernel
# job), so the fixing and long-fix scenarios are gone; the fixwait real-user
# scenario (tools/l3-suite.sh, tests/l3-fixwait.bats) covers a fix round now.
# These tests do not run Claude Code (L1): they hold the tool's shape and the
# committed results, written by the runs, not by a person.

load helper

TOOL="$REPO_ROOT/tools/close-haiku-run.sh"
RESULTS="$REPO_ROOT/tools/baseline/results/close-haiku"
EFFORTS="$PLUGIN_ROOT/lib/efforts.json"

# The checks every committed result passes, whatever its scenario.
COMMON='def at($p): (.commands | map(test($p)) | index(true));
  .evidence_level == "L2" and (.fixture | type == "string" and length > 0) and (.at | type == "string" and length > 0)
  and (.claude_version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+")) and (.cost_usd | type == "number" and . > 0)
  and (.profile | IN("quality", "balanced", "budget"))
  and (.lead_model | type == "string" and length > 0 and (ascii_downcase | contains("haiku") | not))
  and .close.label == "close run" and (.close.model | type == "string" and (ascii_downcase | contains("haiku")))
  and .close.effort_sent == $e[0][.profile].lead.close and .close.answer.ended == true
  and .run_open_after == false
  and (.commands | type == "array" and all(.[]; type == "string"))
  and at("vbw run confirm") != null and at("vbw run end") != null and at("vbw run confirm") < at("vbw run end")
  and (.not_tested | type == "array" and length > 0)'

# result SCENARIO: the committed result file, or a failure naming the run to do.
result() {
  [ -f "$RESULTS/$1.json" ] || {
    echo "the $1 run has not been done: no tools/baseline/results/close-haiku/$1.json is committed (run: bash tools/close-haiku-run.sh $1)"
    return 1
  }
}

@test "R186: the tool names its one scenario, building, builds its project in .vbw/runtime/scratch and never in /tmp; the fix round scenarios R316 replaced are gone with their results" {
  [ -f "$TOOL" ]
  sed -n '1,30p' "$TOOL" | grep -qw building
  ! grep -qwE 'long-fix|scenario_fixing|fixing\)' "$TOOL" || { grep -nwE 'long-fix|scenario_fixing|fixing\)' "$TOOL"; false; }
  [ ! -e "$RESULTS/fixing.json" ] && [ ! -e "$RESULTS/long-fix.json" ] || { ls "$RESULTS"; false; }
  grep -q '\.vbw/runtime/scratch' "$TOOL"
  grep -q 'tools/baseline/results/close-haiku' "$TOOL"
  ! grep -qE '(^|[^A-Za-z_])/tmp' "$TOOL"
}

@test "R186: the tool refuses a missing or unknown scenario with its usage, before anything runs" {
  vbw_setup
  run bash "$TOOL" < /dev/null
  [ "$status" -eq 2 ] && [[ "$output" == *usage* ]] || { echo "$output"; vbw_teardown; false; }
  run bash "$TOOL" sideways < /dev/null
  [ "$status" -eq 2 ] && [[ "$output" == *usage* ]] || { echo "$output"; vbw_teardown; false; }
  vbw_teardown
}

@test "R186: a scripted building run: the closing step ran on Haiku with the profile's effort, confirmed, ended the run" {
  result building
  jq -e --slurpfile e "$EFFORTS" "$COMMON"' and .scenario == "building"
    and (.commands | any(test("vbw fix done")) | not)' "$RESULTS/building.json" || { cat "$RESULTS/building.json"; false; }
}

@test "R186: the tool header's dollar range holds every committed result's cost_usd" {
  local range lo hi f
  range=$(sed -n '1,30p' "$TOOL" | grep -oE 'roughly [0-9.]+ to [0-9.]+ USD' | head -n 1)
  [ -n "$range" ] || { echo "no 'roughly N to M USD' in the tool header"; false; }
  lo=$(printf '%s' "$range" | awk '{print $2}')
  hi=$(printf '%s' "$range" | awk '{print $4}')
  for f in "$RESULTS"/*.json; do
    jq -e --argjson lo "$lo" --argjson hi "$hi" '.cost_usd >= $lo and .cost_usd <= $hi' "$f" > /dev/null \
      || { echo "$f: cost_usd $(jq .cost_usd "$f") outside $lo to $hi USD"; false; }
  done
}
