#!/usr/bin/env bats
# R330 (T194, D805; docs/proof.md, What a run reads): reuse stays safe and wide
# around scripts run by their path. A check whose command is ./script and whose
# script also lists its own folder keeps that listing on its read list, so a file
# added to the folder runs it again (the hole R226 left); a check whose ./script
# does not list its folder keeps R226's behaviour (tests/reads-listing.bats, C510).
# A test that starts a script by its path from inside (the script is not the
# check's first word) and lists that folder itself keeps the listing, so a file
# added there runs the check again: a wrongly reused result never happens. Whether
# such a start alone may leave its folder off the read list follows the Mac
# measurement recorded first (P261); its case is added with that decision. These
# cases need no system's start-up listing, so they hold on Linux as on macOS.
# L1: real vbw prove runs on a small project; each check logs its runs to $RANLOG.

load helper
load fixture-helper

# own_project: C1 runs ./own.sh, which lists its own folder (the project root);
# C2 runs sh tests/run.sh, which starts ./tests/hello.sh by its path and lists tests/.
own_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p tests
  printf '#!/bin/sh\necho C1 >> "$RANLOG"\nls . > /dev/null\n' > own.sh
  printf '#!/bin/sh\necho hello\n' > tests/hello.sh
  chmod +x own.sh tests/hello.sh
  printf 'echo C2 >> "$RANLOG"\n./tests/hello.sh > /dev/null\nls tests > /dev/null\n' > tests/run.sh
  export RANLOG="$TEST_ROOT/ran.log"
  : > "$RANLOG"
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer is greeted\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  edit_record '.checks = [{id:"C1", req:"R1", run:["./own.sh"], files:["own.sh"]},
      {id:"C2", req:"R1", run:["sh","tests/run.sh"], files:["tests/run.sh", "tests/hello.sh"]}]
    | .commands = {}
    | .phases = [{id:"P1", title:"Shop", reqs:["R1"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Shop", reqs:["R1"], files:["src/"], after:[], status:"done"}]'
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  STORE="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  export STORE
  "$VBW" prove > /dev/null || { echo "the first proof failed"; return 1; }
  : > "$RANLOG"
}

setup_file() { fixture_build own own_project; }
setup() { fixture_copy own; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

edit_record() {
  jq "$1 | del(.requirements[]?.rules) | if has(\"protected\") then .protected = ([.checks[]?.files // [] | .[]] | unique) | .schema = ([.schema, 4] | max) else . end" .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
}

ran() { sort "$RANLOG" | tr '\n' ' '; }
commit() { git add -A && git commit -q -m "$1"; }

@test "R330 own listing: a check run as ./own.sh that lists its own folder keeps that listing, and a file added there runs it again" {
  jq -e '.runs["check:C1"].dirs | map(.path) | index(".") != null' "$STORE" > /dev/null || {
    echo "C1 lists its own folder and has no listing of it:"
    jq -c '.runs["check:C1"] | {reads, dirs}' "$STORE"
    false
  }
  printf 'notes\n' > NOTES.md
  commit "docs: notes"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx C1 "$RANLOG" || { echo "C1 lists the folder a file was added to and was reused: $(ran)"; echo "$output"; false; }
}

@test "R330 own listing: a test that starts a script by its path and lists that folder itself runs again when a file is added there" {
  jq -e '.runs["check:C2"].dirs | map(.path) | index("tests") != null' "$STORE" > /dev/null || {
    echo "C2 lists tests/ and has no listing of it:"
    jq -c '.runs["check:C2"] | {reads, dirs}' "$STORE"
    false
  }
  printf 'echo more\n' > tests/more.sh
  commit "test: more"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx C2 "$RANLOG" || { echo "C2 lists the folder a file was added to and was reused: $(ran)"; echo "$output"; false; }
}

@test "R330 docs: proof.md says a script run by its path keeps the folder listing it also lists itself" {
  run grep -c 'executes by its path (`./greet.sh`) keeps the listing of its' "$BATS_TEST_DIRNAME/../docs/proof.md"
  [ "$output" = "1" ]
}

@test "R330 docs: proof.md says a test starting a script by its path keeps the listing and a file added there runs it again" {
  run grep -c 'file added there runs the unit again' "$BATS_TEST_DIRNAME/../docs/proof.md"
  [ "$output" = "1" ]
}
