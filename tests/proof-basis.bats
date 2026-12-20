#!/usr/bin/env bats
# R374 (T382, D955, D973): the release's proof-time figure is measured so that the machine's
# load cannot make a release look slower (2.1.45: C261 took 262 s in the proof and 77 s
# alone). The proof records, for each unit it runs, the figure the chosen basis needs, beside
# the wall seconds it records now. plugin/lib/unittime.sh gives the figure:
#   unittime_basis_total   (an evidence object on stdin)
# prints {basis: {id, label}, seconds, units, missing}: the basis (an id other than "wall",
# and the words the release run prints beside the figure), the figure summed over the units
# that have one, the number of units, and the number whose evidence has no figure on the
# basis (run before it was measured), which are never counted as zero. A reused unit counts
# with the figure of the proof that ran it. The basis itself is chosen by measurement (P296),
# so these cases judge the figure through that function, whatever the basis. The timed file
# tests/timed-proof-load.bats (the release run's) proves the figure within 15% between a quiet
# and a loaded machine. L1: the kernel on a fixture.

load helper
load fixture-helper

# work: a proof whose two checks each spend a fixed amount of CPU (a shell loop), and one
# test file: three units.
work_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Work\n\n## Requirements\n\n- R1 [auto] It counts\n- R2 [auto] It counts again\n\n## Test files\n\n- run: sh {file}\n- files: tests/t_*.sh\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p tests
  printf 'i=0\nwhile [ "$i" -lt 30000 ]; do i=$((i + 1)); done\n' > tests/work.sh
  printf 'exit 0\n' > tests/t_one.sh
  git add -A && git commit -q -m "feat(work): counting"
  jq -nc '{phases: [{id: "P1", title: "Work", reqs: ["R1", "R2"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Work", reqs: ["R1", "R2"], files: ["src/work.txt"], after: [], role: "dev", tasks: ["t"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/work.sh"], files: ["tests/work.sh"]},
             {id: "C2", req: "R2", run: ["sh", "tests/work.sh", "again"], files: ["tests/work.sh"]}],
    rules: [{req: "R1", text: "it counts", check: "C1"}, {req: "R2", text: "it counts again", check: "C2"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  [ -z "$(git status --porcelain)" ] || { git add -A && git commit -q -m "chore(vbw): approve"; }
  "$VBW" prove --full > /dev/null
}

setup_file() { fixture_build work work_project; }
setup() { fixture_copy work; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# basis_total: unittime_basis_total of the record's evidence.
basis_total() {
  jq -c '.evidence' .vbw/record.json | bash -c '. "$1/lib/unittime.sh" && unittime_basis_total' _ "$PLUGIN_ROOT"
}

@test "R374 basis: after a proof every unit it ran has a figure on the basis: unittime_basis_total names a basis other than wall time, with its words, and counts every unit, none missing" {
  run basis_total
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | jq -e '(.basis.id | type == "string" and length > 0 and . != "wall")
    and (.basis.label | type == "string" and length > 0)
    and (.seconds | type == "number" and . > 0) and .units == 3 and .missing == 0' > /dev/null || { echo "$output"; false; }
}

@test "R374 basis: a unit reused by the next proof is counted with the figure of the proof that ran it" {
  local before figures
  before=$(basis_total) || { echo "$before"; false; }
  figures=$(jq -c '.evidence | [.checks, .test_files] | map(map_values(.scaled))' .vbw/record.json)
  # A change no unit can reach (README.md is read by none), so the next proof reuses all three.
  printf 'seed, again\n' > README.md
  git add README.md && git commit -q -m "docs(work): readme"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '[.evidence.checks[], .evidence.test_files[]] | length == 3 and all(.reused == true)' .vbw/record.json > /dev/null \
    || { jq -c '.evidence | {checks, test_files}' .vbw/record.json; false; }
  # Each reused unit keeps the figure of the proof that ran it.
  [ "$(jq -c '.evidence | [.checks, .test_files] | map(map_values(.scaled))' .vbw/record.json)" = "$figures" ] \
    || { echo "ran with: $figures"; echo "reused with: $(jq -c '.evidence | [.checks, .test_files] | map(map_values(.scaled))' .vbw/record.json)"; false; }
  run basis_total
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(printf '%s\n' "$output" | jq -c '{basis, seconds, units, missing}')" = "$(printf '%s\n' "$before" | jq -c '{basis, seconds, units, missing}')" ] \
    || { echo "before: $before"; echo "after the reusing proof: $output"; false; }
}

@test "R374 basis: a unit whose evidence has no figure on the basis (run before it was measured) is counted as missing, never as zero, and the others keep theirs" {
  local all one
  all=$(basis_total) || { echo "$all"; false; }
  # C2's result as the proofs before this change recorded it: no figure but the wall seconds.
  one=$(jq -c '.evidence | .checks.C2 |= {status, exit, seconds, tail, at, fp}' .vbw/record.json \
    | bash -c '. "$1/lib/unittime.sh" && unittime_basis_total' _ "$PLUGIN_ROOT") || { echo "$one"; false; }
  printf '%s\n' "$one" | jq -e --argjson all "$all" '.units == 3 and .missing == 1 and .basis == $all.basis
    and .seconds > 0 and .seconds < $all.seconds' > /dev/null || { echo "all: $all"; echo "with C2 from before: $one"; false; }
  # An evidence with no unit at all.
  run bash -c 'printf "{}" | { . "$1/lib/unittime.sh" && unittime_basis_total; }' _ "$PLUGIN_ROOT"
  [ "$status" -eq 0 ] && printf '%s\n' "$output" | jq -e '.units == 0 and .missing == 0 and .seconds == 0' > /dev/null || { echo "$output"; false; }
}

@test "R374 timed: tests/timed-proof-load.bats proves a fixed fixture proof quiet and under one busy process per core, judges the two figures within 15%, measures a pair over the bar once more, and prints both and the load" {
  local f="$REPO_ROOT/tests/timed-proof-load.bats"
  [ -f "$f" ] || { echo "no tests/timed-proof-load.bats"; false; }
  grep -qF 'unittime_basis_total' "$f" || { echo "the timed file does not judge the figure unittime_basis_total gives"; false; }
  grep -qE 'prove --full' "$f" || { echo "the timed file does not run full proofs"; false; }
  grep -qE 'TIMED_LOAD_LIMIT=0?\.15$' "$f" || { echo "the timed file does not judge within 15%"; false; }
  grep -qE 'one busy process per core' "$f" || { echo "the timed file does not name its load"; false; }
  grep -qE 'measured once more' "$f" || { echo "the timed file does not measure a pair over the bar once more (D985)"; false; }
}
