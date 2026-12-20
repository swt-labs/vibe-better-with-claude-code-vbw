#!/usr/bin/env bats
# R312 (#760, D739, docs/proof.md "Clean copy" and "Project commands"): a proof
# tests the committed code only, even through a git-ignored environment copied
# into the clean copy. Each proof copy runs the project's approved setup line
# (- setup: under ## Commands) after its ignored files are copied and before any
# check; then VBW scans the copied ignored files for the working folder's path, and
# a file or link that still leads back stops the proof before any check runs,
# naming the file and what to do.
#
# The field case is a Python virtual environment whose editable install's .pth file
# names the working folder's src. The fixture stands in for it with no network and
# no Python: .venv/site/pkg.pth (git-ignored) names a folder, and the check reads
# the package through it, as Python's import would; tools/setup.sh, the stand-in
# for the project's reinstall (uv sync), repoints it at the copy's own src.
# Cases named "R312 setup" are the setup line's, "R312 scan" the scan's. L1.

load helper
load fixture-helper

# setup_project: an approved project with checks C1 and C2 (R1) that read the
# package through .venv/site/pkg.pth when there is one (refusing one that names any
# folder but their own src) and src/pkg.txt otherwise; .venv/ is git-ignored and
# holds a plain file; the setup script is committed but no ## Commands line names it.
setup_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '.venv/\n' > .gitignore
  mkdir -p src tests tools .venv/site
  printf 'committed\n' > src/pkg.txt
  printf 'plain\n' > .venv/site/a.txt
  # Enough entries that a few changed ones are brought up to date one by one (proofcopy_sync).
  mkdir -p .venv/lib
  for i in $(seq 100 249); do printf '%s\n' "$i" > ".venv/lib/m$i.txt"; done
  cat > tests/import.sh << 'SH'
[ -z "${MARK:-}" ] || touch "$MARK/check.$$"
# The package is read as Python imports it: through the editable install's .pth file.
[ -f .venv/site/pkg.pth ] || { grep -qx committed src/pkg.txt; exit; }
d=$(head -n 1 .venv/site/pkg.pth)
[ "$(cd -P "$d" 2> /dev/null && pwd -P)" = "$(pwd -P)/src" ] || { echo "the install names $d, not this folder's src"; exit 3; }
grep -qx committed "$d/pkg.txt"
SH
  cat > tools/setup.sh << 'SH'
# The project's own reinstall, run in the proof copy: the editable install names this folder's src.
[ -z "${MARK:-}" ] || pwd -P >> "$MARK/setup.log"
if [ -n "${SETUP_FAIL:-}" ]; then
  echo "resolving packages"
  echo "resolver failed: no network"
  exit 3
fi
mkdir -p .venv/site
printf '%s/src\n' "$PWD" > .venv/site/pkg.pth
SH
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can import the package\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Package", reqs: ["R1"], files: ["src/pkg.txt"], after: [], role: "dev", tasks: ["package"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/import.sh"], files: ["tests/import.sh"]},
             {id: "C2", req: "R1", run: ["sh", "tests/import.sh", "again"], files: ["tests/import.sh"]}],
    rules: [{req: "R1", text: "the package imports", check: "C1"}, {req: "R1", text: "it imports again", check: "C2"}]}' | "$VBW" apply > /dev/null
  jq '.plans[0].status = "done"' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
}

setup_file() { fixture_build setup setup_project; }
setup() {
  fixture_copy setup
  export MARK="$TEST_ROOT/mark"
  mkdir -p "$MARK"
  # The field case: the editable install names the working folder's own src (a path the fixture cannot hold).
  printf '%s/src\n' "$PROJECT" > .venv/site/pkg.pth
}
teardown() {
  chmod -R u+rwX "$TEST_ROOT" 2> /dev/null || true
  vbw_teardown
}
teardown_file() { fixture_teardown; }

phys() { (cd -P "$1" 2> /dev/null && pwd -P); }
prove_ok() {
  vbw_run prove "$@"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  jq -e '.evidence.passed' .vbw/record.json > /dev/null || { jq .evidence .vbw/record.json; return 1; }
}
# with_setup: the spec's ## Commands names the setup line (sh tools/setup.sh), synced, committed and
# approved.
with_setup() {
  printf '\n## Commands\n\n- setup: sh tools/setup.sh\n' >> .vbw/spec.md
  "$VBW" spec sync > /dev/null
  git add -A && git commit -q -m "chore(shop): the setup line"
  "$VBW" approve > /dev/null
}
checks_ran() { find "$MARK" -name 'check.*' | wc -l | tr -d ' '; }
setups() { if [ -f "$MARK/setup.log" ]; then wc -l < "$MARK/setup.log" | tr -d ' '; else echo 0; fi; }
# stopped FILE: the proof stopped before any check ran, naming FILE, with nothing recorded.
stopped() {
  [ "$status" -ne 0 ] || { echo "the proof was not stopped: $output"; return 1; }
  [[ "$output" == *"$1"* ]] || { echo "the stop does not name $1: $output"; return 1; }
  [ "$(checks_ran)" -eq 0 ] || { echo "a check ran: $output"; return 1; }
  [ "$(jq -c .evidence .vbw/record.json)" = "$EV" ] || { echo "evidence was recorded"; return 1; }
}
# tick_past FILE: return once a file changed now is strictly newer than FILE (find -newercm).
tick_past() {
  touch "$1.probe"
  until [ -n "$(find "$1.probe" -newercm "$1" -print)" ]; do touch "$1.probe"; done
  rm -f "$1.probe"
}

@test "R312 setup: an approved setup line runs in each proof copy's own folder after the ignored files are copied and before any check, at every proof (a kept copy too), and the proof's output shows the setup's time" {
  with_setup
  "$VBW" config set check_jobs 2 > /dev/null
  prove_ok
  [ "$(setups)" -eq 2 ] || { cat "$MARK/setup.log"; false; }
  [ "$(LC_ALL=C sort -u "$MARK/setup.log")" = "$(printf '%s\n%s\n' "$(phys .vbw/runtime/proof.keep.1/tree)" "$(phys .vbw/runtime/proof.keep.2/tree)")" ] || { cat "$MARK/setup.log"; false; }
  [ "$(checks_ran)" -eq 2 ]
  printf '%s\n' "$output" | grep -E '^setup: sh tools/setup\.sh.*[0-9]+(\.[0-9]+)? s' > /dev/null || { echo "$output"; false; }
  # The next proof claims the kept copies (nothing was committed, so every unit runs), and each runs the setup line again.
  prove_ok
  jq -e '.evidence.own.copy_slots.claimed == 2' .vbw/record.json > /dev/null || { jq .evidence.own .vbw/record.json; false; }
  [ "$(setups)" -eq 4 ] || { cat "$MARK/setup.log"; false; }
}

@test "R312 setup: a setup line that fails stops the proof before any check runs, naming the command, its exit status and the end of its output; vbw prove exits non-zero, says the proof did not run and records no evidence" {
  with_setup
  EV=$(jq -c .evidence .vbw/record.json)
  SETUP_FAIL=1 vbw_run prove
  stopped "sh tools/setup.sh"
  [[ "$output" == *"resolver failed: no network"* ]] || { echo "$output"; false; }
  [[ "$output" =~ (exit|status)[^0-9]*3 ]] || { echo "$output"; false; }
  [[ "$output" == *"not run"* && "$output" != *"proved"* ]] || { echo "$output"; false; }
}

@test "R312 setup: an unapproved setup line never runs and is no project command of the proof: the proof says it is not approved" {
  rm -rf .venv
  printf '\n## Commands\n\n- setup: sh tools/setup.sh\n' >> .vbw/spec.md
  "$VBW" spec sync > /dev/null
  git add -A && git commit -q -m "chore(shop): the setup line"
  vbw_run prove
  [ "$(setups)" -eq 0 ] || { cat "$MARK/setup.log"; false; }
  [[ "$output" == *"setup"*"not approved"* ]] || { echo "$output"; false; }
  jq -e '.evidence.commands | has("setup") | not' .vbw/record.json > /dev/null || { jq .evidence.commands .vbw/record.json; false; }
}

@test "R312 setup: field case: with a setup line that repoints the editable install into the copy, the proof passes reading the copy's src, an uncommitted edit to the working folder's src changes no result, and the working folder's files are unchanged by the setup and the scan" {
  with_setup
  touch "$TEST_ROOT/ref"
  tick_past "$TEST_ROOT/ref"
  prove_ok
  printf 'uncommitted\n' > src/pkg.txt
  touch "$TEST_ROOT/ref2"
  tick_past "$TEST_ROOT/ref2"
  prove_ok --full
  [ "$(cat .venv/site/pkg.pth)" = "$PROJECT/src" ]
  [ -z "$(find . -newercm "$TEST_ROOT/ref" ! -path . ! -path './.vbw' ! -path './.vbw/*' ! -path './.git' ! -path './.git/*' ! -path ./src/pkg.txt -print)" ] \
    || { find . -newercm "$TEST_ROOT/ref" ! -path './.vbw/*' ! -path './.git/*' -print; false; }
  [ -z "$(find . -newercm "$TEST_ROOT/ref2" ! -path . ! -path './.vbw' ! -path './.vbw/*' ! -path './.git' ! -path './.git/*' -print)" ] \
    || { find . -newercm "$TEST_ROOT/ref2" ! -path './.vbw/*' ! -path './.git/*' -print; false; }
}

@test "R312 setup: vbw mutate --run runs the setup line in its copy before the checks, so a break of the copy's src is caught" {
  with_setup
  prove_ok
  : > "$MARK/setup.log"
  printf 'broken\n' > src/pkg.txt
  "$VBW" mutate P1.1 R1.1 --queue "the package is broken" src/pkg.txt > /dev/null
  git checkout -q -- src/pkg.txt
  vbw_run mutate P1.1 --run
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(setups)" -ge 1 ] || { echo "the mutation run's copy ran no setup"; false; }
}

@test "R312 setup: a proof that reuses every result runs no setup, and a changed setup line runs every unit again, naming the cause" {
  with_setup
  prove_ok
  printf 'more\n' >> README.md
  git add README.md && git commit -q -m "docs: more"
  : > "$MARK/setup.log"
  prove_ok
  jq -e '.evidence.checks.C1.reused and .evidence.checks.C2.reused' .vbw/record.json > /dev/null || { jq .evidence.checks .vbw/record.json; false; }
  [ "$(setups)" -eq 0 ] || { echo "setup ran for a proof that ran nothing"; false; }
  sed -i.bak 's/^- setup: sh tools\/setup.sh$/- setup: sh tools\/setup.sh --again/' .vbw/spec.md && rm -f .vbw/spec.md.bak
  "$VBW" spec sync > /dev/null
  git add -A && git commit -q -m "chore(shop): a new setup line"
  "$VBW" approve > /dev/null
  prove_ok
  [[ "$output" == *"setup line changed"* ]] || { echo "$output"; false; }
  jq -e '(.evidence.checks.C1.reused | not) and (.evidence.checks.C2.reused | not)' .vbw/record.json > /dev/null || { jq .evidence.checks .vbw/record.json; false; }
}

@test "R312 scan: with no setup line, a copied ignored file naming the working folder stops the proof before any check runs, naming the file and the two ways out (a setup line, or leaving the path out under ## Clean copy), and records nothing" {
  EV=$(jq -c .evidence .vbw/record.json)
  vbw_run prove
  stopped ".venv/site/pkg.pth"
  [[ "$output" == *"setup"* && "$output" == *"Clean copy"* ]] || { echo "$output"; false; }
  [[ "$output" == *"not run"* && "$output" != *"proved"* ]] || { echo "$output"; false; }
}

@test "R312 scan: the working folder is found by its physical path and by the path the shell typed, in a file's contents and in a link's target" {
  EV=$(jq -c .evidence .vbw/record.json)
  printf '%s/src\n' "$(phys "$PROJECT")" > .venv/site/pkg.pth
  vbw_run prove
  stopped ".venv/site/pkg.pth"
  ln -s "$PROJECT" "$TEST_ROOT/linked"
  cd "$TEST_ROOT/linked"
  printf '%s/src\n' "$TEST_ROOT/linked" > .venv/site/pkg.pth
  vbw_run prove
  stopped ".venv/site/pkg.pth"
  printf 'src\n' > .venv/site/pkg.pth
  ln -s "$(phys "$PROJECT")/src" .venv/site/srclink
  vbw_run prove
  stopped ".venv/site/srclink"
}

@test "R312 scan: vbw plan done of a plan with an add-only file, started from a symbolic link to the project, finds the typed path in a copied ignored file and stops as vbw prove does" {
  printf '# Register\n\n## Open\n' > register.md
  git add register.md && git commit -q -m "docs(shop): register"
  jq '.plans[0].adds = ["register.md"] | .plans[0].status = "building"' .vbw/record.json > "$TEST_ROOT/edit.json" && cat "$TEST_ROOT/edit.json" > .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): add-only register" && "$VBW" approve > /dev/null
  ln -s "$PROJECT" "$TEST_ROOT/linked"
  cd "$TEST_ROOT/linked"
  printf '%s/src\n' "$TEST_ROOT/linked" > .venv/site/pkg.pth
  printf -- '- one\n' | "$VBW" add P1.1 register.md --under "## Open" > /dev/null
  "$VBW" commit P1.1 "docs(shop): add" register.md > /dev/null
  EV=$(jq -c .evidence .vbw/record.json)
  vbw_run plan done P1.1
  stopped ".venv/site/pkg.pth"
}

@test "R312 scan: a path into the copy or into the project's .vbw folder, a sibling folder whose name begins with the working folder's name, a path outside the project and a binary file naming the working folder do not stop the proof" {
  with_setup
  printf '%s-old/src\n' "$PROJECT" > .venv/site/sibling.pth
  printf '%s/.vbw/runtime/proof.keep.1/tree/src\n' "$PROJECT" > .venv/site/copy.txt
  printf '%s/elsewhere\n' "$TEST_ROOT" > .venv/site/outside.txt
  printf 'ELF\000\001%s/src\000' "$PROJECT" > .venv/site/native.so
  ln -s "$PROJECT/.vbw/runtime/proof.OLD/tree" .venv/site/stale
  prove_ok
  [ "$(checks_ran)" -eq 2 ]
}

@test "R312 scan: a kept copy is scanned only for the entries copied or changed since the last proof and the files the setup wrote" {
  with_setup
  VBW_PROOFSCAN_LOG="$TEST_ROOT/scan.log" prove_ok
  grep -qx '.venv/site/a.txt' "$TEST_ROOT/scan.log" || { cat "$TEST_ROOT/scan.log"; false; }
  : > "$TEST_ROOT/scan.log"
  printf 'new\n' > .venv/site/new.txt
  VBW_PROOFSCAN_LOG="$TEST_ROOT/scan.log" prove_ok
  jq -e '.evidence.own.copy_slots.claimed >= 1' .vbw/record.json > /dev/null || { jq .evidence.own .vbw/record.json; false; }
  grep -qx '.venv/site/new.txt' "$TEST_ROOT/scan.log" || { cat "$TEST_ROOT/scan.log"; false; }
  grep -qx '.venv/site/pkg.pth' "$TEST_ROOT/scan.log" || { cat "$TEST_ROOT/scan.log"; false; }
  if grep -qx '.venv/site/a.txt' "$TEST_ROOT/scan.log"; then echo "an unchanged entry was scanned again"; false; fi
}

@test "R312 scan: the stop names the first five files and how many more; with a committed uv.lock it suggests '- setup: uv sync --locked' with .venv left out of the copy, and with no lock file VBW knows it suggests no tool's command" {
  EV=$(jq -c .evidence .vbw/record.json)
  local i
  for i in 1 2 3 4 5 6; do printf '%s/src\n' "$PROJECT" > ".venv/site/extra$i.pth"; done
  vbw_run prove
  stopped ".venv/site/"
  [[ "$output" == *"2 more"* ]] || { echo "$output"; false; }
  [[ "$output" != *"uv sync"* ]] || { echo "$output"; false; }
  printf 'version = 1\n' > uv.lock
  git add uv.lock && git commit -q -m "chore(shop): lock"
  vbw_run prove
  stopped ".venv/site/"
  [[ "$output" == *"- setup: uv sync --locked"* ]] || { echo "$output"; false; }
  [[ "$output" == *".venv"*"Clean copy"* ]] || { echo "$output"; false; }
}

@test "R312 scan: vbw init in a project with a committed uv.lock suggests '- setup: uv sync --locked' under ## Commands, not approved, with .venv under ## Clean copy, and the router's spec step names the setup line" {
  mkdir -p "$TEST_ROOT/uvproject"
  cd "$TEST_ROOT/uvproject"
  git init -q
  printf 'version = 1\n' > uv.lock
  printf '.venv/\n' > .gitignore
  git add uv.lock .gitignore && git commit -q -m "chore: lock"
  vbw_run init
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  awk '/^## Commands$/ { s = 1; next } /^## / { s = 0 } s' .vbw/spec.md | grep -qx -- '- setup: uv sync --locked' || { cat .vbw/spec.md; false; }
  awk '/^## Clean copy$/ { s = 1; next } /^## / { s = 0 } s' .vbw/spec.md | grep -qx -- '- \.venv/\{0,1\}' || { cat .vbw/spec.md; false; }
  jq -e '.commands.setup == ["uv", "sync", "--locked"]' .vbw/record.json > /dev/null
  grep -E 'setup:.*## Commands|## Commands.*setup:' "$PLUGIN_ROOT/skills/vibe/SKILL.md" > /dev/null || { grep -n 'setup' "$PLUGIN_ROOT/skills/vibe/SKILL.md"; false; }
}

@test "R312 scan: a project with no ignored file that points back and no setup line proves as before, with no setup or scan step in its output" {
  rm -rf .venv
  prove_ok
  [ "$(checks_ran)" -eq 2 ]
  [[ "$output" != *"setup"* && "$output" != *"scan"* ]] || { echo "$output"; false; }
}
