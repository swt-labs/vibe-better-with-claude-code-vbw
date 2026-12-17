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

# R362 (T360, D939): no test file of VBW's own suite takes more than a third of its check's timeout alone on
# the nominal Mac, nor more than two thirds of it inside a proof (last case). tests/fix-reuse.bats (C42, 300 s; 159 s in a proof's
# evidence, 190 s once, 131 s alone) is made cheaper, never given a longer timeout and never
# split away from C42: it keeps its 14 cases, and it runs alone within 100 s under macOS
# /bin/bash 3.2 in the proof's unit form (a proof ran it about 1.45 times slower than alone,
# so 100 s alone keeps it well within 200 s inside one), recorded in
# tools/probes/test-file-times.json by tools/measure-test-files.sh. The proof's own figure is
# read from its evidence after the proof.

@test "R362 fix-reuse: tests/fix-reuse.bats keeps its 14 cases and C42 its run and 300 s timeout, and the file ran alone within 100 s under macOS /bin/bash 3.2" {
  local f="$REPO_ROOT/tests/fix-reuse.bats" p="$REPO_ROOT/tools/probes/test-file-times.json"
  [ "$(grep -c '^@test ' "$f")" -eq 14 ] || {
    echo "tests/fix-reuse.bats holds $(grep -c '^@test ' "$f") cases, not 14"
    false
  }
  jq -e '[.checks[] | select(.id == "C42")] == [{id: "C42", req: "R43", run: ["bats", "tests/fix-reuse.bats"], files: ["tests/fix-reuse.bats"], timeout: 300}]' "$REPO_ROOT/.vbw/record.json" > /dev/null || {
    echo "C42 changed: $(jq -c '[.checks[] | select(.id == "C42")]' "$REPO_ROOT/.vbw/record.json")"
    false
  }
  jq -e '(.bash | startswith("3.2")) and (.system | test("Darwin")) and .form == "bats --print-output-on-failure FILE"' "$p" > /dev/null || {
    echo "not measured under macOS /bin/bash 3.2 in the proof's unit form: $(jq -c '{system, bash, form}' "$p")"
    false
  }
  jq -e '.files["tests/fix-reuse.bats"] | (.before | type == "number") and (.after | type == "number") and .after <= 100 and .status == "pass"' "$p" > /dev/null || {
    echo "tests/fix-reuse.bats: $(jq -c '.files["tests/fix-reuse.bats"]' "$p")"
    false
  }
}

@test "R362 prove-kept-output: tests/prove-kept-output.bats keeps its 11 cases and C184 its 300 s timeout, and every recorded test file ran alone within a third of its whole-file check's timeout, this one within 100 s" {
  local f="$REPO_ROOT/tests/prove-kept-output.bats" p="$REPO_ROOT/tools/probes/test-file-times.json" r="$REPO_ROOT/.vbw/record.json"
  [ "$(grep -c '^@test ' "$f")" -eq 11 ] || {
    echo "tests/prove-kept-output.bats holds $(grep -c '^@test ' "$f") cases, not 11"
    false
  }
  jq -e '[.checks[] | select(.id == "C184")] | length == 1 and (.[0].run == ["bats", "tests/prove-kept-output.bats"]) and ((.[0].timeout // 300) == 300)' "$r" > /dev/null || {
    echo "C184 changed: $(jq -c '[.checks[] | select(.id == "C184")]' "$r")"
    false
  }
  jq -e '.files["tests/prove-kept-output.bats"] | (.before | type == "number") and (.after | type == "number") and .after <= 100 and .status == "pass"' "$p" > /dev/null || {
    echo "tests/prove-kept-output.bats: $(jq -c '.files["tests/prove-kept-output.bats"]' "$p")"
    false
  }
  # Any recorded file that a check runs whole (bats FILE) stays within a third of that check's timeout.
  local over
  over=$(jq -r --slurpfile t "$p" '[.checks[] | select((.run | length) == 2 and .run[0] == "bats") | {file: .run[1], third: ((.timeout // 300) / 3)}
    | . as $c | ($t[0].files[$c.file] // null) as $x | select($x != null and ($x.after | type == "number") and $x.after > $c.third) | "\($c.file) \($x.after) s > \($c.third) s"] | join("\n")' "$r")
  [ -z "$over" ] || { echo "recorded alone time above a third of the check's timeout: $over"; false; }
}

@test "R362 in a proof: every check that runs a bats file whole took at most two thirds of its timeout in the last proof's evidence" {
  local r="$REPO_ROOT/.vbw/record.json" over
  over=$(jq -r '. as $d | [.checks[] | select((.run | length) == 2 and .run[0] == "bats") | {id, limit: ((.timeout // 300) * 2 / 3)}
    | . as $c | ($d.evidence.checks[$c.id].seconds // null) as $s | select($s != null and $s > $c.limit) | "\($c.id) \($s) s > \($c.limit) s"] | join("\n")' "$r")
  [ -z "$over" ] || { echo "evidence above two thirds of the check's timeout: $over"; false; }
}
