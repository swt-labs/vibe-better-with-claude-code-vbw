#!/usr/bin/env bats
# R323 (T237, D166, D785; docs/workflows.md): plans whose only shared file is one each of
# them only adds lines to (it is in the add-only list of both) build side by side in one
# wave; a plan that lists the file among the files it changes still clashes with every plan
# that adds to it, as today. vbw next, the approval's waves line, vbw show plan and vbw run
# start build share the one wave rule; the approval and vbw show plan name an add-only file
# as added to. A build of three such plans in one wave keeps every line once, each commit
# holding only its own plan's lines, and the proof passes. L1: the kernel on fixture projects.

load helper
load fixture-helper

waves_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] The register lists every item\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p docs
  printf '# Register\n\n## Open\n\n- open one\n\n## Done\n\n- done one\n' > docs/register.md
  git add -A && git commit -q -m "feat(shop): register"
}

# build_project: three planned plans that each add lines to the register and change a file of
# their own, approved; C1 passes once every plan's lines are in the register. No phase keeps
# a tier, so plan done asks for no breaks.
build_project() {
  waves_project
  mkdir -p src tests
  printf 'a\n' > src/a.txt
  printf 'b\n' > src/b.txt
  printf 'c\n' > src/c.txt
  printf 'for l in "- item a" "- item b" "- done c"; do [ "$(grep -cxF -- "$l" docs/register.md)" = 1 ] || exit 1; done\n' > tests/c1.sh
  git add -A && git commit -q -m "test(shop): register check"
  jq -nc '{phases: [{id: "P1", title: "Register", reqs: ["R1"], goal: "g", criteria: ["c"]}],
    plans: [{id: "P1.1", phase: "P1", title: "A", reqs: ["R1"], files: ["src/a.txt"], adds: ["docs/register.md"], after: [], tasks: ["a"]},
            {id: "P1.2", phase: "P1", title: "B", reqs: ["R1"], files: ["src/b.txt"], adds: ["docs/register.md"], after: [], tasks: ["b"]},
            {id: "P1.3", phase: "P1", title: "C", reqs: ["R1"], files: ["src/c.txt"], adds: ["docs/register.md"], after: [], tasks: ["c"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]}],
    rules: [{req: "R1", text: "the register lists every item", check: "C1"}]}' | "$VBW" apply > /dev/null
  jq 'del(.phases[].tier, .phases[].proposed, .phases[].reasons, .phases[].predicted)' .vbw/record.json > "$TEST_ROOT/e.json" && cat "$TEST_ROOT/e.json" > .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
}

setup_file() {
  fixture_build waves waves_project
  fixture_build build build_project
}
setup() { fixture_copy waves; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# plans JSON_ARRAY: the milestone's plans, as [{id, files, adds, after}].
plans() {
  jq --argjson p "$1" '.checks = [{id:"C1", req:"R1", run:["true"]}]
    | .phases = [{id:"P1", title:"Pay", reqs:["R1"], milestone:"M1"}]
    | .plans = [$p[] | {id, phase:"P1", title:.id, reqs:["R1"], files, after:(.after // []), status:"planned"} + (if .adds then {adds} else {} end)]' \
    .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
}
wave_view() { "$VBW" show contract < /dev/null | awk '/^build waves:/ {p=1; print; next} p && /^  [^ ]/ {print; next} {p=0}'; }

@test "R323 waves: plans that only add to one shared file are one wave in vbw next, the waves line and vbw run start build; a plan that changes the file still builds alone" {
  plans '[{"id":"P1.1","files":["src/a.txt"],"adds":["docs/register.md"]},{"id":"P1.2","files":["src/b.txt"],"adds":["docs/register.md"]},{"id":"P1.3","files":["src/c.txt"],"adds":["docs/register.md"]}]'
  [ "$(wave_view)" = "build waves: 1 (the widest runs 3 plans at once)" ] || { wave_view; false; }
  plans '[{"id":"P1.1","files":["src/a.txt"],"adds":["docs/register.md"]},{"id":"P1.2","files":["src/b.txt"],"adds":["docs/register.md"]},{"id":"P1.3","files":["docs/register.md"]}]'
  [ "$(wave_view | head -n 1)" = "build waves: 2 (the widest runs 2 plans at once)" ] || { wave_view; false; }
  wave_view | grep -qF 'P1.3 waits for P1.1' || { wave_view; false; }
  git add -A > /dev/null && git commit -q -m "chore(vbw): plan" && "$VBW" approve > /dev/null
  [ "$("$VBW" next --json < /dev/null | jq -c '.detail.plans')" = '["P1.1","P1.2"]' ] || { "$VBW" next --json < /dev/null; false; }
  local sum
  sum=$(cksum < .vbw/record.json)
  run "$VBW" run start build P1.1 P1.3 < /dev/null
  [ "$status" -ne 0 ] && [[ "$output" == *"docs/register.md"* ]] || { echo "a plan changing the add-only file started beside one adding to it: $output"; false; }
  [ "$(cksum < .vbw/record.json)" = "$sum" ] || { echo "the refused start changed the record"; false; }
  run "$VBW" run start build P1.1 P1.2 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "R323 waves: the approval and vbw show plan name an add-only file as added to, apart from the files the plan changes" {
  plans '[{"id":"P1.1","files":["src/a.txt"],"adds":["docs/register.md"]}]'
  "$VBW" show contract < /dev/null | grep -qF 'adds to docs/register.md' || { "$VBW" show contract; false; }
  run "$VBW" show plan P1.1 < /dev/null
  [[ "$output" == *"adds to docs/register.md"* ]] || { echo "$output"; false; }
  ! printf '%s\n' "$output" | grep -E '^files?:' | grep -qF 'docs/register.md' || { echo "the add-only file is listed among the files the plan changes: $output"; false; }
}

@test "R323 build: three plans adding to one register build as one wave in the shared tree: every line once, each commit holds only its plan's lines, every plan is done, and the proof passes" {
  fixture_copy build
  [ "$("$VBW" next --json < /dev/null | jq -c '[.action, .detail.plans]')" = '["build",["P1.1","P1.2","P1.3"]]' ] || { "$VBW" next --json < /dev/null; false; }
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 P1.2 P1.3 > /dev/null
  printf '%s\n' '- item a' | "$VBW" add P1.1 docs/register.md --under '## Open' > /dev/null
  printf '%s\n' '- done c' | "$VBW" add P1.3 docs/register.md > /dev/null
  printf '%s\n' '- item b' | "$VBW" add P1.2 docs/register.md --under '## Open' > /dev/null
  printf 'a2\n' > src/a.txt
  printf 'b2\n' > src/b.txt
  printf 'c2\n' > src/c.txt
  local id line c
  for id in P1.2 P1.3 P1.1; do
    "$VBW" commit "$id" "feat(register): $id" > /dev/null
    c=$(git rev-parse HEAD)
    case "$id" in P1.1) line='- item a' ;; P1.2) line='- item b' ;; P1.3) line='- done c' ;; esac
    [ "$(git show --format= "$c" -- docs/register.md | grep -E '^[-+]' | grep -vE '^(\+\+\+|---) ')" = "+$line" ] || { echo "$id's commit:"; git show "$c"; false; }
  done
  for line in '- item a' '- item b' '- done c'; do
    [ "$(grep -cxF -- "$line" docs/register.md)" = 1 ] || { cat docs/register.md; false; }
  done
  git diff --quiet HEAD -- docs/register.md || { git diff HEAD; false; }
  for id in P1.1 P1.2 P1.3; do
    run "$VBW" plan done "$id"
    [ "$status" -eq 0 ] || { echo "$id: $output"; false; }
  done
  VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
  run "$VBW" prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '(.requirements[] | select(.id == "R1") | .status == "proven") and ((.evidence.scope // []) | length == 0)' .vbw/record.json || { jq -c '{r: .requirements, scope: .evidence.scope}' .vbw/record.json; false; }
}
