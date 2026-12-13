#!/usr/bin/env bats
# R331 (T342): VBW's own test suite pays no fixed cost twice. tests/helper.bash's
# vbw_setup writes the test git config in one write (no git config call), and git reads
# the same values as before; vbw_git_project still refuses to run in the project itself
# (D819). The repeated case openings of tests/loop-retry-park.bats,
# tests/loop-budget-stop.bats and tests/proof-reuse.bats are fixture stages built once
# per file in setup_file, and tests/proof-reuse.bats adds its submodule through a
# relative URL. Each of the ten slowest test files of the 2026-12-11 proof ran alone
# within 120 s under macOS /bin/bash 3.2, its seconds before and after recorded in
# tools/probes/test-file-times.json (written by tools/measure-test-files.sh).
# L1: reads the helper, the three test files and the recorded measure; the git config is
# read back with git itself.

load helper

setup() { vbw_setup; }
teardown() { vbw_teardown; }

# body_of FILE FUNCTION: the lines of FUNCTION's body in FILE.
body_of() {
  awk -v f="$2" '$0 ~ "^" f "\\(\\) *\\{" {on=1; next} on && /^}/ {exit} on' "$1"
}

# cases_calling FILE WORD: the @test names of FILE whose body calls WORD.
cases_calling() {
  awk -v w="$2" '/^@test / {name=$0; on=1; next} on && /^}/ {on=0} on && $0 ~ "(^|[;&| ])" w "( |$)" {print name}' "$1" | sort -u
}

@test "R331 setup: vbw_setup writes the test git config in one write, with no git config call, and git reads the same five values" {
  local body
  body=$(body_of "$REPO_ROOT/tests/helper.bash" vbw_setup)
  [ -n "$body" ] || { echo "no vbw_setup in tests/helper.bash"; false; }
  ! printf '%s\n' "$body" | grep -Eq '(^|[^#]*[;&| ])git config|^[[:space:]]*git config' \
    || { echo "vbw_setup still calls git config:"; printf '%s\n' "$body" | grep 'git config'; false; }
  [ "$(git config --global user.email)" = "test@example.com" ]
  [ "$(git config --global user.name)" = "VBW Test" ]
  [ "$(git config --global init.defaultBranch)" = "main" ]
  [ "$(git config --global gc.auto)" = "0" ]
  [ "$(git config --global maintenance.auto)" = "false" ]
}

@test "R331 setup: vbw_git_project still refuses to run in the project its helper belongs to" {
  cd "$REPO_ROOT"
  run vbw_git_project
  [ "$status" -ne 0 ]
  [[ "$output" == *"call vbw_setup first"* ]] || { echo "$output"; false; }
}

@test "R331 stages park: the opening of tests/loop-retry-park.bats (a started loop, built and broken) is a stage built in setup_file, never in a case" {
  local f="$REPO_ROOT/tests/loop-retry-park.bats"
  [ -z "$(cases_calling "$f" built_and_broken)" ] || { echo "cases still build their opening:"; cases_calling "$f" built_and_broken; false; }
  [ "$(body_of "$f" setup_file | grep -c fixture_build)" -ge 2 ] || { echo "setup_file builds no stage beside the project"; false; }
}

@test "R331 stages budget: the opening of tests/loop-budget-stop.bats (a started loop with its item planned) is a stage built in setup_file, never in a case" {
  local f="$REPO_ROOT/tests/loop-budget-stop.bats"
  [ -z "$(cases_calling "$f" loop_plan)" ] || { echo "cases still plan their item:"; cases_calling "$f" loop_plan; false; }
  [ "$(body_of "$f" setup_file | grep -c fixture_build)" -ge 2 ] || { echo "setup_file builds no stage beside the project"; false; }
}

@test "R331 stages reuse: the submodule openings of tests/proof-reuse.bats are stages built in setup_file, never in a case" {
  local f="$REPO_ROOT/tests/proof-reuse.bats" w
  for w in sub_two_files sub_with_gitmodules; do
    [ -z "$(cases_calling "$f" "$w")" ] || { echo "cases still call $w:"; cases_calling "$f" "$w"; false; }
  done
  [ "$(body_of "$f" setup_file | grep -c fixture_build)" -ge 2 ] || { echo "setup_file builds no stage beside the project"; false; }
}

@test "R331 stages url: tests/proof-reuse.bats adds its submodules through a relative URL, never file://\$TEST_ROOT" {
  local f="$REPO_ROOT/tests/proof-reuse.bats"
  ! grep -n 'file://\$TEST_ROOT' "$f" || { echo "an absolute submodule URL is left"; false; }
  grep 'submodule add' "$f" | grep -q '\.\./' || { echo "no submodule is added through a relative URL"; false; }
}

@test "R331 times: each of the ten slowest test files ran alone within 120 s under macOS /bin/bash 3.2, before and after recorded" {
  local p="$REPO_ROOT/tools/probes/test-file-times.json"
  [ -f "$p" ] || { echo "no recorded measure: tools/probes/test-file-times.json"; false; }
  jq -e '(.bash | startswith("3.2")) and (.system | test("Darwin"))' "$p" > /dev/null || { echo "not measured under macOS /bin/bash 3.2:"; jq -c '{bash, system}' "$p"; false; }
  # D854: timed in the proof's own unit form (the spec's test-file run, cases one after another), never with --jobs.
  jq -e '.form == "bats --print-output-on-failure FILE"' "$p" > /dev/null || { echo "not measured in the proof's unit form:"; jq -c '{form, jobs}' "$p"; false; }
  local n
  for n in proofcopy-keep proofcopy-slots qa-delivered loop-budget-stop testfiles-forms submodule-history kernel-prove kernel-work testfiles-spec unit-time qa-recheck-converge; do
    jq -e --arg f "tests/$n.bats" '.files[$f] | (.before | type == "number") and (.after | type == "number") and .after <= 120 and .status == "pass"' "$p" > /dev/null \
      || { echo "tests/$n.bats: $(jq -c --arg f "tests/$n.bats" '.files[$f]' "$p")"; false; }
  done
}
