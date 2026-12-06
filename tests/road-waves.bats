#!/usr/bin/env bats
# R315 (F491, D758; docs/next.md): the road counts the build waves with the same wave
# rule as vbw next, the workspace input included, on every path: the road vbw next
# answers with and the road lib/road.sh works out for a step's note and a loop item's
# budget (road_compute) are the same road. Field case T274: a plan changing the root
# Cargo.lock and a plan changing only crates/b/src/lib.rs are two waves, so neither
# road may count them as one. L1: the kernel on a fixture project.

load helper
load step-helper
load road-helper

setup() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p crates/a/src crates/b/src
  printf '[workspace]\nmembers = ["crates/a", "crates/b"]\n' > Cargo.toml
  printf '# root lock\n' > Cargo.lock
  printf '[package]\nname = "a"\n' > crates/a/Cargo.toml
  printf '[package]\nname = "b"\n' > crates/b/Cargo.toml
  printf 'pub fn b() {}\n' > crates/b/src/lib.rs
  git add -A && git commit -q -m "feat(shop): rust workspace"
}

teardown() { vbw_teardown; }

# plans JSON_ARRAY: the milestone's plans, as [{id, files}], approved.
plans() {
  jq --argjson p "$1" '.checks = [{id:"C1", req:"R1", run:["true"]}]
    | .phases = [{id:"P1", title:"Pay", reqs:["R1"], milestone:"M1", tier:"standard"}]
    | .plans = [$p[] | {id, phase:"P1", title:.id, reqs:["R1"], files, after:[], status:"planned"}]' \
    .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
  git add -A > /dev/null && git commit -q -m "chore(vbw): plan" && "$VBW" approve > /dev/null
  # A timed history, so the road has figures (tests/road-helper.bash).
  STEPS="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/steps.json"
  export STEPS
  ROAD_HIST_RUNS=5 road_hist
}

# roads: vbw next's road and road_compute's road for the same answer, one per line,
# without the clock time they end at (the two are worked out a moment apart).
roads() {
  "$VBW" next --json < /dev/null > "$TEST_ROOT/next.json"
  jq -c '.road | del(.end, .end_low, .end_high, .end_typical, .say)' "$TEST_ROOT/next.json"
  # As bin/vbw sets it: the plugin folder, where the packs' manifests are read.
  vbw_kernel 'VBW_PLUGIN=$(dirname "$VBW_LIB"); . "$VBW_LIB/steps.sh"; road_compute "$(record_read)" "$(cat "$TEST_ROOT/next.json")" ""' | jq -c 'del(.end, .end_low, .end_high, .end_typical, .say)'
}

@test "R315 road: field case T274: road_compute counts the same waves as vbw next's road, the workspace rule included" {
  plans '[{"id":"P1.1","files":["Cargo.lock"]},{"id":"P1.2","files":["crates/b/src/lib.rs"]}]'
  run roads
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local next comp
  next=$(printf '%s\n' "$output" | sed -n 1p)
  comp=$(printf '%s\n' "$output" | sed -n 2p)
  printf '%s' "$next" | jq -e '.seconds | type == "number"' > /dev/null || { echo "vbw next gave no road: $output"; false; }
  [ "$comp" = "$next" ] || { echo "vbw next: $next"; echo "road_compute: $comp"; false; }
}

@test "R315 road: plans that touch no workspace-wide file give the same road both ways, as before" {
  plans '[{"id":"P1.1","files":["crates/a/src/lib.rs"]},{"id":"P1.2","files":["crates/b/src/lib.rs"]}]'
  run roads
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(printf '%s\n' "$output" | sed -n 1p)" = "$(printf '%s\n' "$output" | sed -n 2p)" ] || { echo "$output"; false; }
}
