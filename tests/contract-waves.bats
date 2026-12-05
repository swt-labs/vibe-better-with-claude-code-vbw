#!/usr/bin/env bats
# R102 (L1): the approval view (vbw show contract) shows the number of build
# waves and how many plans the widest wave runs at once, counted as vbw next
# schedules them: a plan waits for its "after" plans, and plans that share a
# file never run in the same wave. A phase that cannot be split shows one plan
# per wave honestly. Format: "build waves: N (the widest runs M plan(s) at once)",
# then one line per plan that waits: the plans of the wave before it it waits for, and why.

load helper
load fixture-helper

waves_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
}

setup_file() {
  fixture_build waves waves_project
  fixture_build rust rust_project
}
setup() { fixture_copy waves; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# plans JSON_ARRAY: the milestone's plans, as [{id, files, after}].
plans() {
  jq --argjson p "$1" '.checks = [{id:"C1", req:"R1", run:["true"]}]
    | .phases = [{id:"P1", title:"Pay", reqs:["R1"], milestone:"M1"}]
    | .plans = [$p[] | {id, phase:"P1", title:.id, reqs:["R1"], files, after:(.after // []), status:(.status // "planned")}]' \
    .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
}

waves_line() { "$VBW" show contract < /dev/null | grep '^build waves:'; }

@test "R102: independent plans on separate files are one wave that runs them all at once" {
  plans '[{"id":"P1.1","files":["a.js"]},{"id":"P1.2","files":["b.js"]},{"id":"P1.3","files":["c.js"]},{"id":"P1.4","files":["d.js"]}]'
  [ "$(waves_line)" = "build waves: 1 (the widest runs 4 plans at once)" ]
}

@test "R102: plans that wait for others and plans that share a file fall into later waves" {
  plans '[{"id":"P1.1","files":["a.js"]},{"id":"P1.2","files":["b.js"]},{"id":"P1.3","files":["c.js"],"after":["P1.1","P1.2"]},{"id":"P1.4","files":["a.js"]}]'
  [ "$(waves_line)" = "build waves: 2 (the widest runs 2 plans at once)" ]
}

@test "R102: a phase that cannot be split shows one plan per wave, not an inflated figure" {
  plans '[{"id":"P1.1","files":["a.js"]},{"id":"P1.2","files":["b.js"],"after":["P1.1"]},{"id":"P1.3","files":["c.js"],"after":["P1.2"]}]'
  [ "$(waves_line)" = "build waves: 3 (the widest runs 1 plan at once)" ]
  plans '[{"id":"P1.1","files":["a.js"]},{"id":"P1.2","files":["a.js"]}]'
  [ "$(waves_line)" = "build waves: 2 (the widest runs 1 plan at once)" ]
}

@test "R102: a plan on a directory shares a file with plans under it" {
  plans '[{"id":"P1.1","files":["src/"]},{"id":"P1.2","files":["src/x.js"]}]'
  [ "$(waves_line)" = "build waves: 2 (the widest runs 1 plan at once)" ]
}

@test "R102: the line comes with the plans, before the approval question" {
  plans '[{"id":"P1.1","files":["a.js"]}]'
  run "$VBW" show contract < /dev/null
  [[ "$output" == *"plans:"*"build waves:"*"approval question:"* ]] || { echo "$output"; false; }
}

@test "R102: a blocked plan is skipped, as vbw next skips it" {
  plans '[{"id":"P1.1","files":["a.js"]},{"id":"P1.2","files":["b.js"],"status":"blocked"},{"id":"P1.3","files":["c.js"]}]'
  [ "$(waves_line)" = "build waves: 1 (the widest runs 2 plans at once)" ]
}

@test "R102: the waves line and vbw next share one wave rule (D166): no copy of it in cmd-show.sh or next.jq" {
  ! grep -qE 'def (overlaps|wave)\(' "$PLUGIN_ROOT/lib/cmd-show.sh" "$PLUGIN_ROOT/lib/next.jq" || false
  grep -qE 'def wave\(' "$PLUGIN_ROOT/lib/record.sh"
  plans '[{"id":"P1.1","files":["a.js"]},{"id":"P1.2","files":["a.js"]},{"id":"P1.3","files":["b.js"]}]'
  git add -A > /dev/null && git commit -q -m "chore(vbw): plan" && "$VBW" approve > /dev/null
  [ "$("$VBW" next --json < /dev/null | jq -r '.detail.plans | length')" = 2 ]
  [ "$(waves_line)" = "build waves: 2 (the widest runs 2 plans at once)" ]
}

@test "R102: each plan that waits names the plan of the wave before it and why: planned after it, or a file they share" {
  plans '[{"id":"P1.1","files":["a.js"]},{"id":"P1.2","files":["src/"]},{"id":"P1.3","files":["c.js"],"after":["P1.1"]},{"id":"P1.4","files":["src/x.js"]},{"id":"P1.5","files":["c.js"],"after":["P1.3"]}]'
  run "$VBW" show contract < /dev/null
  [ "$(printf '%s\n' "$output" | grep -A3 '^build waves:')" = "build waves: 3 (the widest runs 2 plans at once)
  P1.3 waits for P1.1 (planned after it)
  P1.4 waits for P1.2 (both change src/x.js)
  P1.5 waits for P1.3 (planned after it, both change c.js)" ] || { echo "$output"; false; }
  plans '[{"id":"P1.1","files":["a.js"]},{"id":"P1.2","files":["b.js"]}]'
  run "$VBW" show contract < /dev/null
  ! printf '%s\n' "$output" | grep -q ' waits for ' || { echo "$output"; false; }
}

# R315 (T274, D753; docs/next.md Build waves): a file every check of a workspace reads (the
# Rust pack names Cargo.lock and Cargo.toml; a project names its own under ## Workspace-wide
# files) is changed by one plan at a time: a plan that changes such a file builds in a wave
# with no other plan of the same workspace. The workspace of a pack's file is the nearest
# folder at or above it holding a tracked Cargo.lock, else the project root (./); a file the
# spec names has its own folder. A plan belongs to a workspace when one of its files lies in
# that folder or below, or covers it; a directory entry changes every workspace-wide file it
# covers. vbw next, the approval's waves line, vbw show plan and vbw run start build share the
# one wave rule, and the wait line says why: '<id> waits for <q> (<p> changes <file>, which
# every check of <workspace>/ reads)'. L1: the kernel on fixture projects.

# rust_project: the waves project with a committed Rust workspace: a root Cargo.toml and
# Cargo.lock with member crates a and b (no lock of their own), a nested workspace
# crates/pay/ with its own Cargo.toml and Cargo.lock, and a root binary src/main.rs.
rust_project() {
  waves_project
  mkdir -p crates/a/src crates/b/src crates/pay/src src
  printf '[workspace]\nmembers = ["crates/a", "crates/b"]\n' > Cargo.toml
  printf '# root lock\n' > Cargo.lock
  printf '[package]\nname = "a"\n' > crates/a/Cargo.toml
  printf '[package]\nname = "b"\n' > crates/b/Cargo.toml
  printf '[package]\nname = "pay"\n' > crates/pay/Cargo.toml
  printf '# pay lock\n' > crates/pay/Cargo.lock
  printf 'pub fn a() {}\n' > crates/a/src/lib.rs
  printf 'pub fn b() {}\n' > crates/b/src/lib.rs
  printf 'pub fn pay() {}\n' > crates/pay/src/lib.rs
  printf 'fn main() {}\n' > src/main.rs
  git add -A && git commit -q -m "feat(shop): rust workspace"
}

# wave_view: the approval's waves line and the wait lines under it.
wave_view() { "$VBW" show contract < /dev/null | awk '/^build waves:/ {p=1; print; next} p && /^  [^ ]/ {print; next} {p=0}'; }

@test "R315 waves: field case T274: a plan changing the root Cargo.lock and a plan changing only crates/b/src/lib.rs never share a wave; vbw next, the waves line, vbw show plan and vbw run start build give the same waves and say why" {
  fixture_copy rust
  plans '[{"id":"P1.1","files":["Cargo.lock"]},{"id":"P1.2","files":["crates/b/src/lib.rs"]}]'
  [ "$(wave_view)" = "build waves: 2 (the widest runs 1 plan at once)
  P1.2 waits for P1.1 (P1.1 changes Cargo.lock, which every check of ./ reads)" ] || { wave_view; false; }
  "$VBW" show plan P1.2 < /dev/null | grep -qF 'P1.2 waits for P1.1 (P1.1 changes Cargo.lock, which every check of ./ reads)' || { "$VBW" show plan P1.2; false; }
  git add -A > /dev/null && git commit -q -m "chore(vbw): plan" && "$VBW" approve > /dev/null
  [ "$("$VBW" next --json < /dev/null | jq -c '.detail.plans')" = '["P1.1"]' ] || { "$VBW" next --json < /dev/null; false; }
  local sum
  sum=$(cksum < .vbw/record.json)
  run "$VBW" run start build P1.1 P1.2 < /dev/null
  [ "$status" -ne 0 ] || { echo "the run started: $output"; false; }
  [[ "$output" == *"Cargo.lock"* && "$output" == *"which every check of ./ reads"* ]] || { echo "$output"; false; }
  [[ "$output" == *"Next: start one of them now and the other after it ends"* ]] || { echo "$output"; false; }
  [ "$(cksum < .vbw/record.json)" = "$sum" ] || { echo "the refused start changed the record"; false; }
  # One rule, one source (D166): vbw run start keeps no second copy of the overlap test, and
  # no caller defines its own wave rule.
  ! grep -q 'covers(' "$PLUGIN_ROOT/lib/cmd-run.sh" || { echo "cmd-run.sh still tests file overlap itself"; false; }
  ! grep -qE 'def (overlaps|wave|waves)\(' "$PLUGIN_ROOT/lib/road.jq" "$PLUGIN_ROOT/lib/cmd-apply.sh" "$PLUGIN_ROOT/lib/cmd-run.sh" || false
  # Plans that touch no workspace-wide file keep today's waves.
  plans '[{"id":"P1.1","files":["crates/a/src/lib.rs"]},{"id":"P1.2","files":["crates/b/src/lib.rs"]}]'
  [ "$(wave_view)" = "build waves: 1 (the widest runs 2 plans at once)" ] || { wave_view; false; }
}

@test "R315 waves: a member crate's manifest counts against the whole workspace, and two plans changing different workspace-wide files of one workspace build apart, whichever of them waits" {
  fixture_copy rust
  plans '[{"id":"P1.1","files":["crates/a/Cargo.toml","crates/a/src/lib.rs"]},{"id":"P1.2","files":["crates/b/src/lib.rs"]}]'
  [ "$(wave_view)" = "build waves: 2 (the widest runs 1 plan at once)
  P1.2 waits for P1.1 (P1.1 changes crates/a/Cargo.toml, which every check of ./ reads)" ] || { wave_view; false; }
  plans '[{"id":"P1.1","files":["Cargo.toml"]},{"id":"P1.2","files":["Cargo.lock"]}]'
  [ "$(wave_view | head -n 1)" = "build waves: 2 (the widest runs 1 plan at once)" ] || { wave_view; false; }
  plans '[{"id":"P1.1","files":["crates/b/src/lib.rs"]},{"id":"P1.2","files":["Cargo.lock"]}]'
  [ "$(wave_view)" = "build waves: 2 (the widest runs 1 plan at once)
  P1.2 waits for P1.1 (P1.2 changes Cargo.lock, which every check of ./ reads)" ] || { wave_view; false; }
}

@test "R315 waves: separate workspaces stay parallel: a plan changing the nested crates/pay/Cargo.lock builds beside a plan outside crates/pay/, and apart from a plan inside it" {
  fixture_copy rust
  plans '[{"id":"P1.1","files":["crates/pay/Cargo.lock"]},{"id":"P1.2","files":["crates/b/src/lib.rs"]},{"id":"P1.3","files":["crates/pay/src/lib.rs"]}]'
  [ "$(wave_view)" = "build waves: 2 (the widest runs 2 plans at once)
  P1.3 waits for P1.1 (P1.1 changes crates/pay/Cargo.lock, which every check of crates/pay/ reads)" ] || { wave_view; false; }
}

@test "R315 waves: a directory entry changes every workspace-wide file it covers: crates/a/ holds back the root workspace, crates/pay/ only its own" {
  fixture_copy rust
  plans '[{"id":"P1.1","files":["crates/a/"]},{"id":"P1.2","files":["src/main.rs"]}]'
  [ "$(wave_view)" = "build waves: 2 (the widest runs 1 plan at once)
  P1.2 waits for P1.1 (P1.1 changes crates/a/Cargo.toml, which every check of ./ reads)" ] || { wave_view; false; }
  plans '[{"id":"P1.1","files":["crates/pay/"]},{"id":"P1.2","files":["crates/b/src/lib.rs"]}]'
  [ "$(wave_view)" = "build waves: 1 (the widest runs 2 plans at once)" ] || { wave_view; false; }
}

@test "R315 waves: a file the spec names is workspace-wide for its own folder, on a project with no Rust; a Cargo.toml being created, with no Cargo.lock above it, holds back the whole project" {
  printf '\n## Workspace-wide files\n\n- web/package-lock.json\n' >> .vbw/spec.md
  "$VBW" spec sync > /dev/null
  plans '[{"id":"P1.1","files":["web/package-lock.json"]},{"id":"P1.2","files":["web/src/app.js"]},{"id":"P1.3","files":["api/main.go"]}]'
  [ "$(wave_view)" = "build waves: 2 (the widest runs 2 plans at once)
  P1.2 waits for P1.1 (P1.1 changes web/package-lock.json, which every check of web/ reads)" ] || { wave_view; false; }
  plans '[{"id":"P1.1","files":["Cargo.toml"]},{"id":"P1.2","files":["a.js"]}]'
  [ "$(wave_view)" = "build waves: 2 (the widest runs 1 plan at once)
  P1.2 waits for P1.1 (P1.1 changes Cargo.toml, which every check of ./ reads)" ] || { wave_view; false; }
}
