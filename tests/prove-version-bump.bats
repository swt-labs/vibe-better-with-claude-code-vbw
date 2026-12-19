#!/usr/bin/env bats
# R279 (measured at 2.1.28: 450 of 743 units ran again after a bump, D686): a version bump
# reruns only the proof units whose outcome can depend on the version. The kernel reads
# its own version for the writer file (R272) on every record write; when the proof names a
# file for it (VBW_KERNEL_READS, set for each unit), the kernel logs that read there and
# leaves plugin.json's access time as it was, so the proof keeps it apart from the unit's
# own reads (kernel_reads beside reads). vbw prove after a change of only the version
# reuses a unit whose only contact with plugin.json is that read, reruns a unit that
# prints or compares the version, and says why for each unit that ran again; any other
# change to plugin.json reruns both, as before.
# R373 (T382, D955; 2.1.45: 83 units ran again at every release): a version bump alone (the
# five version files and plugin/CHANGELOG.md, as tools/bump-version.sh writes them) reruns
# only the units whose results depend on the version. A version-only change of any of the
# five files reruns the units that read it, with 'reads the version: FILE'; a unit that
# reads the changelog's content runs again with 'plugin/CHANGELOG.md changed'; a unit whose
# kernel came from a linked copy of the plugin (tests/plugin-copy.bash) never read the
# changelog or VERSION and is reused. Any other change to a version file reruns its readers
# with '<file> changed'. Kernels that record the writer version at the same moment leave
# plugin.json's access time where it was.
# L1: a project holding a copy of the plugin under test, whose test files run that copy's kernel.

load helper
load fixture-helper

PJ='plugin/.claude-plugin/plugin.json'

# versioned: the project. It commits its own copy of the plugin, so the copy holds real files
# (its proof reads them in its own clean copies, which a link out of the project would leave
# unseen): only bin and lib of the plugin under test, which its test files run, with
# plugin.json, the four other version files and the changelog written here at version 1.2.3,
# so nothing of the repository's own version files is read.
versioned() {
  vbw_setup
  vbw_git_project
  mkdir -p plugin/.claude-plugin .claude-plugin tools tests
  cp -R "$PLUGIN_ROOT/bin" "$PLUGIN_ROOT/lib" plugin/
  cp "$REPO_ROOT/tools/bump-version.sh" tools/
  printf '{"name": "vbw", "version": "1.2.3", "description": "the plugin under test"}\n' > "$PJ"
  printf '1.2.3\n' > VERSION
  printf '1.2.3\n' > plugin/VERSION
  printf '{"name": "vbw-marketplace", "plugins": [{"name": "vbw", "source": "./plugin", "version": "1.2.3"}], "version": "1.0.0"}\n' > .claude-plugin/marketplace.json
  cp .claude-plugin/marketplace.json marketplace.json
  printf '# Changelog\n\n## 1.2.3\n\n- the first release\n' > plugin/CHANGELOG.md
  # Prints and compares the version: its outcome depends on it.
  printf '[ "$(plugin/bin/vbw version)" = "$(jq -r .version %s)" ]\n' "$PJ" > tests/t_compare.sh
  # Writes a record with the copy's kernel in a project of its own: the kernel reads the version, the test does not.
  printf 'd=$(mktemp -d "$TEST_ROOT/unit.XXXXXX") || exit 1\nk="$PWD/plugin/bin/vbw"\ncd "$d" && git init -q && "$k" init > /dev/null && [ -f .vbw/record.json ]\n' > tests/t_record.sh
  # Reads the version itself in plugin/VERSION and in marketplace.json.
  printf 'grep -qxE "[0-9]+[.][0-9]+[.][0-9]+" plugin/VERSION\n' > tests/t_version.sh
  printf 'jq -e ".plugins[0].version | test(\\"^[0-9]\\")" marketplace.json > /dev/null\n' > tests/t_market.sh
  # Reads the changelog's content.
  printf 'grep -q "^## " plugin/CHANGELOG.md\n' > tests/t_changelog.sh
  git add -A && git commit -q -m "chore(test): versioned project"
  "$VBW" init > /dev/null
  printf '# Plugin\n\n## Requirements\n\n- R1 [auto] The plugin works\n\n## Test files\n\n- run: sh {file}\n- files: tests/t_*.sh\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  printf 'exit 0\n' > tests/c1.sh
  jq -nc '{phases: [{id: "P1", title: "Plugin", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Plugin", reqs: ["R1"], files: ["plugin/"], after: [], role: "dev", tasks: ["t"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]}],
    rules: [{req: "R1", text: "it works", check: "C1"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  [ -z "$(git status --porcelain)" ] || { git add -A && git commit -q -m "chore(vbw): approve"; }
  "$VBW" prove > /dev/null
}
setup_file() { fixture_build versioned versioned; }
setup() { fixture_copy versioned; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# change FILTER: plugin.json changed by FILTER (plugin/VERSION follows the version), committed.
change() {
  jq "$1" "$PJ" > "$TEST_ROOT/p.json" && cp "$TEST_ROOT/p.json" "$PJ"
  jq -r .version "$PJ" > plugin/VERSION
  git commit -q -am "chore(test): change plugin.json"
}
tf() { jq -c --arg f "$1" '.evidence.test_files[$f] | {status, reused: (.reused // false), why: (.why // null)}' .vbw/record.json; }
# ran_for UNIT WHY: the unit ran again with that reason, in the record and in the proof's lines.
ran_for() {
  tf "$1" | jq -e --arg w "$2" '.status == "pass" and .reused == false and .why == $w' > /dev/null || { echo "$1: $(tf "$1"), not ran for '$2'"; return 1; }
  printf '%s\n' "$output" | grep -F "$1" | grep -qF "$2" || { echo "the proof does not say $1 ran for '$2':"; echo "$output"; return 1; }
}
# reused UNIT: the unit's result was reused.
reused() { tf "$1" | jq -e '.status == "pass" and .reused == true' > /dev/null || { echo "$1 was not reused: $(tf "$1")"; return 1; }; }

@test "R279 kernel: with VBW_KERNEL_READS set, a record write logs the kernel's read of plugin.json there and leaves its access time; vbw version is the caller's own read and logs nothing" {
  local d log at0 at1
  d=$(mktemp -d "$TEST_ROOT/k.XXXXXX")
  log="$TEST_ROOT/kernel-reads"
  touch -a -t 200001010000 "$PJ"
  at0=$(ls -lu "$PJ" | awk '{print $6, $7, $8}')
  (cd "$d" && git init -q && VBW_KERNEL_READS="$log" "$PROJECT/plugin/bin/vbw" init > /dev/null)
  at1=$(ls -lu "$PJ" | awk '{print $6, $7, $8}')
  [ "$at0" = "$at1" ] || { echo "the record write moved plugin.json's access time: $at0 -> $at1"; false; }
  grep -qxF "$PROJECT/$PJ" "$log" || { echo "the kernel's read is not logged: $(cat "$log" 2> /dev/null)"; false; }
  : > "$log"
  VBW_KERNEL_READS="$log" plugin/bin/vbw version > /dev/null
  [ ! -s "$log" ] || { echo "vbw version logged a kernel read: $(cat "$log")"; false; }
  [ "$(ls -lu "$PJ" | awk '{print $6, $7, $8}')" != "$at0" ] || { echo "vbw version did not read plugin.json"; false; }
}

@test "R279 prove: after a change of only the version, the unit that compares the version runs again and says why; the unit that only writes a record is reused" {
  change '.version = "9.9.9"'
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  tf tests/t_compare.sh | jq -e --arg w "reads the version: $PJ" '.reused == false and .why == $w' || { tf tests/t_compare.sh; false; }
  tf tests/t_record.sh | jq -e '.reused == true' || { tf tests/t_record.sh; false; }
  printf '%s\n' "$output" | grep -F 'tests/t_compare.sh' | grep -qF "reads the version: $PJ" || { echo "the run does not say why t_compare.sh ran again:"; echo "$output"; false; }
  ! printf '%s\n' "$output" | grep -F 'tests/t_record.sh' | grep -qiE 'ran again|reads the version|changed' || { echo "$output"; false; }
}

@test "R279 prove: any other change to plugin.json reruns both units, the reason as before" {
  change '.description = "another description"'
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  tf tests/t_compare.sh | jq -e '.reused == false' || { tf tests/t_compare.sh; false; }
  tf tests/t_record.sh | jq -e --arg w "$PJ changed" '.reused == false and .why == $w' || { tf tests/t_record.sh; false; }
}

@test "R279 docs: docs/proof.md says a change of only the version reruns only the units that read the version themselves, and names the kernel's own reads" {
  grep -qiE 'reads the version' "$REPO_ROOT/docs/proof.md" || { echo "docs/proof.md does not give the reason 'reads the version'"; false; }
  grep -qF 'VBW_KERNEL_READS' "$REPO_ROOT/docs/proof.md" || { echo "docs/proof.md does not name the kernel's own reads"; false; }
}

@test "R373 bump: after tools/bump-version.sh and a changelog entry, the proof reruns exactly the units that read the version or the changelog, each saying which file, and reuses every other one, one running the kernel of a linked copy among them" {
  # Runs a command from a linked copy of this project's plugin (tests/plugin-copy.bash).
  printf '%s\n' 'd=$(mktemp -d "$TEST_ROOT/unit.XXXXXX") || exit 1' \
    '. "$REPO_ROOT/tests/plugin-copy.bash" || exit 1' \
    'PLUGIN_ROOT="$PWD/plugin" vbw_plugin_copy "$d/plug" || exit 1' \
    'cd "$d" && git init -q && "$d/plug/bin/vbw" init > /dev/null && "$d/plug/bin/vbw" status < /dev/null > /dev/null' > tests/t_linked.sh
  git add tests/t_linked.sh && git commit -q -m "chore(test): a unit on a linked copy"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "the proof before the bump failed: $output"; false; }
  (bash tools/bump-version.sh --set 1.2.4 > /dev/null)
  printf '# Changelog\n\n## 1.2.4\n\n- the next release\n\n## 1.2.3\n\n- the first release\n' > plugin/CHANGELOG.md
  [ "$(git status --porcelain | sed 's/^...//' | LC_ALL=C sort | tr '\n' ' ')" = ".claude-plugin/marketplace.json VERSION marketplace.json plugin/.claude-plugin/plugin.json plugin/CHANGELOG.md plugin/VERSION " ] \
    || { git status --porcelain; false; }
  git commit -q -am "chore(release): 1.2.4"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  ran_for tests/t_compare.sh "reads the version: $PJ"
  ran_for tests/t_version.sh "reads the version: plugin/VERSION"
  ran_for tests/t_market.sh "reads the version: marketplace.json"
  ran_for tests/t_changelog.sh "plugin/CHANGELOG.md changed"
  reused tests/t_record.sh
  reused tests/t_linked.sh
  jq -e '.evidence.checks.C1.reused == true' .vbw/record.json > /dev/null || { jq -c '.evidence.checks.C1' .vbw/record.json; false; }
}

@test "R373 other: any other change to a version file reruns every unit that read it, naming the file: a renamed field of marketplace.json, and plugin/VERSION holding more than a version" {
  jq '.plugins[0].origin = .plugins[0].source | del(.plugins[0].source)' marketplace.json > "$TEST_ROOT/m.json" && cp "$TEST_ROOT/m.json" marketplace.json
  printf '1.2.3\nbeta\n' > plugin/VERSION
  git commit -q -am "chore(test): not a version change"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  tf tests/t_market.sh | jq -e '.reused == false and .why == "marketplace.json changed"' > /dev/null || { tf tests/t_market.sh; false; }
  tf tests/t_version.sh | jq -e '.reused == false and .why == "plugin/VERSION changed"' > /dev/null || { tf tests/t_version.sh; false; }
  reused tests/t_record.sh
}

@test "R373 race: kernels that record the writer version at the same moment leave plugin.json's access time where it was, and log each read" {
  local log="$TEST_ROOT/kernel-reads" at0 s
  mkdir -p "$TEST_ROOT/rt"
  : > "$log"
  touch -a -t 200001010000 "$PJ"
  at0=$(ls -lu "$PJ" | awk '{print $6, $7, $8}')
  # Eight kernels at once, each recording the writer version twenty times (as many record
  # writes of one proof's units do); a single kernel alone keeps the access time.
  for s in 1 2 3 4 5 6 7 8; do
    VBW_KERNEL_READS="$log" bash -c 'VBW_LIB="$1/lib" VBW_PLUGIN="$1"
      . "$VBW_LIB/core.sh"; . "$VBW_LIB/record.sh"
      VBW_RUNTIME=$2
      for j in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do record_version_read > /dev/null || exit 1; done' _ "$PROJECT/plugin" "$TEST_ROOT/rt" &
  done
  wait
  [ "$(ls -lu "$PJ" | awk '{print $6, $7, $8}')" = "$at0" ] || { echo "plugin.json's access time moved: $at0 -> $(ls -lu "$PJ" | awk '{print $6, $7, $8}')"; false; }
  [ "$(grep -cxF "$PROJECT/$PJ" "$log")" -eq 160 ] || { echo "logged $(grep -cxF "$PROJECT/$PJ" "$log") of 160 reads"; false; }
}

@test "R373 docs: docs/proof.md's section on a version bump names the five version files and plugin/CHANGELOG.md and says what a bump alone reruns" {
  local section
  section=$(awk '/^#### A version bump/ { on = 1; next } on && /^##/ { exit } on' "$REPO_ROOT/docs/proof.md")
  [ -n "$section" ] || { echo "docs/proof.md has no section 'A version bump'"; false; }
  local f
  for f in '`VERSION`' '`plugin/VERSION`' '`plugin/.claude-plugin/plugin.json`' '`.claude-plugin/marketplace.json`' '`marketplace.json`' '`plugin/CHANGELOG.md`'; do
    printf '%s\n' "$section" | grep -qF -- "$f" || { echo "the section does not name $f"; false; }
  done
  printf '%s\n' "$section" | grep -qiE 'bump alone' || { echo "the section does not say what a bump alone reruns"; false; }
}
