#!/usr/bin/env bats
# R351 (T311; docs/proof.md): a proof or fix done that cannot start a process (the system
# refuses a fork, as when the process table is full) fails the unit it was starting and ends the
# run with that cause named, 'cannot start a process (the system refused a fork)', instead of
# waiting. Units that finished keep their results (runs.json), every slot the run held is given
# back, nothing is recorded as a proof result or as proven, and the next proof on a healthy system
# runs normally. No wait loop of the slot store or the proof workers retries forever.
#
# The refusal is real: the kernel runs as vbw runs it (its libraries, set -euo pipefail), with one
# kernel function wrapped so that, in the runner of the named unit only, the per-user process
# limit drops to 1 (ulimit -u 1) just before that function runs; the next fork there is refused by
# the system. bash 3.2 then ends the runner at once, bash 5 after its own retries (about 15 s).
# Each command is stopped after 120 s (within), so a run that waits forever fails the case.
# Root is not held to the process limit, so these skip there. L1: the kernel on a fixture project.

load helper
load fixture-helper
load machine-helper # within

# fork_project: R1 (C1, run first) and R2 (C2), both built by the done plan P1.1, F1 an open fix
# of R2, the contract approved, checks one at a time.
fork_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'paid\n' > src/pay.txt
  printf 'grep -q paid src/pay.txt\n' > tests/c1.sh
  printf 'grep -q paid src/pay.txt\n' > tests/c2.sh
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer can refund\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  git add -A && git commit -q -m "feat(shop): start"
  jq '.checks = [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]},
                 {id: "C2", req: "R2", run: ["sh", "tests/c2.sh"], files: ["tests/c2.sh"]}]
    | .commands = {}
    | .phases = [{id: "P1", title: "Shop", reqs: ["R1", "R2"], milestone: "M1"}]
    | .plans = [{id: "P1.1", phase: "P1", title: "Shop", reqs: ["R1", "R2"], files: ["src/pay.txt"], after: [], status: "done"}]
    | .fixes = [{id: "F1", req: "R2", attempts: 0, status: "open", note: "x"}]
    | .protected = ["tests/c1.sh", "tests/c2.sh"]' .vbw/record.json > "$TEST_ROOT/edit.json"
  cp "$TEST_ROOT/edit.json" .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  "$VBW" config set check_jobs 1 > /dev/null
}

# fork_par_project: the same, plus C3 (R2) that runs alone, and two jobs at a time: the runners of C1 and
# C2 side by side, C3 only once nothing else runs.
fork_par_project() {
  fork_project
  printf 'grep -q paid src/pay.txt\n' > tests/c3.sh
  jq '.checks +=[{id: "C3", req: "R2", run: ["sh", "tests/c3.sh"], files: ["tests/c3.sh"], alone: true}]
    | .protected += ["tests/c3.sh"]' .vbw/record.json > "$TEST_ROOT/edit.json"
  cp "$TEST_ROOT/edit.json" .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): third check"
  "$VBW" approve > /dev/null
  "$VBW" config set check_jobs 2 > /dev/null
}

setup_file() {
  fixture_build fork fork_project
  fixture_build forkpar fork_par_project
  # A computer of one core, made once for the file (macOS checks a new executable on its first run).
  local t
  mkdir -p "$BATS_FILE_TMPDIR/onecore"
  for t in getconf nproc sysctl; do printf '#!/bin/sh\necho 1\n' > "$BATS_FILE_TMPDIR/onecore/$t" && chmod +x "$BATS_FILE_TMPDIR/onecore/$t"; done
  # A computer of eight cores, for the file's parallel case.
  mkdir -p "$BATS_FILE_TMPDIR/manycores"
  for t in getconf nproc sysctl; do printf '#!/bin/sh\necho 8\n' > "$BATS_FILE_TMPDIR/manycores/$t" && chmod +x "$BATS_FILE_TMPDIR/manycores/$t"; done
}
setup() {
  [ "$(id -u)" != 0 ] || skip "root is not held to the per-user process limit"
  fixture_copy fork
  STORE="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  SLOTS="$CLAUDE_CONFIG_DIR/vbw/slots.json"
  BEFORE=$(cksum < .vbw/record.json)
}
teardown() {
  [ -z "${HOLDER:-}" ] || kill "$HOLDER" 2> /dev/null || true
  vbw_teardown
}
teardown_file() { fixture_teardown; }

# refused FUNC UNIT CMD ARGS...: the kernel's vbw CMD ARGS, where the runner of UNIT refuses every
# process start from its call of the kernel function FUNC on. Stopped after 120 s.
refused() {
  within 120 bash -c 'set -euo pipefail
    VBW_LIB="$1/lib"; VBW_PLUGIN="$1"; export VBW_LIB VBW_PLUGIN
    for l in core record consent contract checks slots; do . "$VBW_LIB/$l.sh"; done
    . "$VBW_LIB/cmd-$4.sh"
    eval "fork_refused_$(declare -f "$2")"
    eval "$2() { if [ \"\${CHECKS_UNIT_NAME:-}\" = \"$3\" ]; then ulimit -u 1; fi; fork_refused_$2 \"\$@\"; }"
    c=$4
    shift 4
    "cmd_$c" "$@"' _ "$PLUGIN_ROOT" "$@"
}

# ended_on_fork UNIT: the last run ended by itself (not stopped by within), non-zero, naming the
# cause and UNIT as failed.
ended_on_fork() {
  [ "$status" -ne 0 ] || { echo "exit 0: $output"; return 1; }
  [ "$status" -ne 142 ] || { echo "the run was still waiting after 120 s: $output"; return 1; }
  [[ "$output" == *"cannot start a process (the system refused a fork)"* ]] || { echo "the cause is not named: $output"; return 1; }
  printf '%s\n' "$output" | grep -qE "(^|[[:space:]])$1 fail" || { echo "$1 is not marked failed: $output"; return 1; }
}
# slots_free: the slot store holds no slot and no wait (gone, or empty).
slots_free() {
  [ ! -s "$SLOTS" ] || jq -e '((.held // []) | length) == 0 and ((.waiting // []) | length) == 0' "$SLOTS" > /dev/null \
    || { echo "the slot store still holds entries: $(cat "$SLOTS")"; return 1; }
}
# kept_c1: C1, which finished before the refusal, keeps its passing run in runs.json.
kept_c1() {
  jq -e '.runs["check:C1"].status == "pass"' "$STORE" > /dev/null || { echo "C1's run is not kept: $(jq -c '.runs | map_values(.status)' "$STORE" 2> /dev/null)"; return 1; }
}

@test "R351 worker: a refused process start in a proof worker fails its unit and ends vbw prove with the cause; the finished unit is kept, no slot is held, nothing is recorded, and the next proof runs normally" {
  run refused checks_exec C2 prove --full
  ended_on_fork C2
  kept_c1
  slots_free
  [ "$(cksum < .vbw/record.json)" = "$BEFORE" ] || { echo "the record changed: $(jq -c '.evidence | {checks}' .vbw/record.json)"; false; }
  run within 120 "$VBW" prove --full < /dev/null
  [ "$status" -eq 0 ] && [[ "$output" == *proved* ]] || { echo "the next proof did not run normally: $output"; false; }
}

@test "R351 slot: a refused process start in a slot-store step fails its unit and ends vbw prove with the cause, holding no slot" {
  run refused slots_take C2 prove --full
  ended_on_fork C2
  kept_c1
  slots_free
  [ "$(cksum < .vbw/record.json)" = "$BEFORE" ] || { echo "the record changed"; false; }
}

# refused_wait: vbw prove --full, where another run (HOLDER) takes the computer's only slot just
# as C1 asks for its own (after the proof's own planning step has held and given back that slot),
# so C1 waits, and the runner of C1 refuses every process start from its first look at the store
# on. Stopped after 120 s.
refused_wait() {
  within 120 bash -c 'set -euo pipefail
    VBW_LIB="$1/lib"; VBW_PLUGIN="$1"; export VBW_LIB VBW_PLUGIN
    for l in core record consent contract checks slots; do . "$VBW_LIB/$l.sh"; done
    . "$VBW_LIB/cmd-prove.sh"
    holder=$2 store=$3
    eval "fork_refused_$(declare -f slots_take)"
    eval "fork_refused_$(declare -f slots_look)"
    slots_take() {
      if [ "${CHECKS_UNIT_NAME:-}" = C1 ]; then
        jq -nc --argjson x "$holder" "{held: [{run: \$x, id: \"X1\"}], waiting: [], next: 1}" > "$store"
      fi
      fork_refused_slots_take "$@"
    }
    slots_look() { if [ "${CHECKS_UNIT_NAME:-}" = C1 ]; then ulimit -u 1; fi; fork_refused_slots_look "$@"; }
    cmd_prove --full' _ "$PLUGIN_ROOT" "$HOLDER" "$SLOTS"
}

@test "R351 wait: a unit waiting for a slot whose look at the store is refused ends the run instead of waiting, and gives back what its run held" {
  # One slot on this computer (one core), taken by another run's unit as C1 asks: C1 waits for it.
  mkdir -p "$(dirname "$SLOTS")"
  export PATH="$BATS_FILE_TMPDIR/onecore:$PATH"
  sleep 300 &
  HOLDER=$!
  run refused_wait
  [ "$status" -ne 0 ] && [ "$status" -ne 142 ] || { echo "status $status: $output"; false; }
  [[ "$output" == *"cannot start a process (the system refused a fork)"* ]] || { echo "the cause is not named: $output"; false; }
  # The unit's wait for the slot was told on the terminal, though its own error output is kept in a log.
  [[ "$output" == *"waiting for a free slot"* ]] || { echo "the wait was not told: $output"; false; }
  jq -e --argjson x "$HOLDER" '[.held[], .waiting[]] | all(.run == $x)' "$SLOTS" > /dev/null || { echo "the run left entries in the slot store: $(cat "$SLOTS")"; false; }
}

@test "R351 fix done: the same refusal under vbw fix done ends the re-check with the cause; the fix stays open and nothing is recorded as proven" {
  run refused checks_exec C2 fix "done" F1
  ended_on_fork C2
  jq -e '.fixes[] | select(.id == "F1") | .status == "open"' .vbw/record.json > /dev/null || { echo "F1 closed: $(jq -c .fixes .vbw/record.json)"; false; }
  [ "$(cksum < .vbw/record.json)" = "$BEFORE" ] || { echo "the record changed"; false; }
  slots_free
}

@test "R351 slot: a unit run one at a time that cannot start a process ends the run at once; the units after it never start" {
  run refused checks_exec C1 prove --full
  ended_on_fork C1
  slots_free
  [ ! -f "$STORE" ] || jq -e '(.runs["check:C2"] // null) == null' "$STORE" > /dev/null || { echo "C2 ran after the refusal: $(jq -c '.runs | map_values(.status)' "$STORE")"; false; }
  [ "$(cksum < .vbw/record.json)" = "$BEFORE" ] || { echo "the record changed"; false; }
}

@test "R351 worker: a refused process start in one of several runners side by side ends the run at once; the alone unit after them never starts" {
  fixture_copy forkpar
  STORE="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  SLOTS="$CLAUDE_CONFIG_DIR/vbw/slots.json"
  BEFORE=$(cksum < .vbw/record.json)
  export PATH="$BATS_FILE_TMPDIR/manycores:$PATH"
  run refused checks_exec C1 prove --full
  ended_on_fork C1
  slots_free
  [ ! -f "$STORE" ] || jq -e '(.runs["check:C3"] // null) == null' "$STORE" > /dev/null || { echo "C3 started after the refusal: $(jq -c '.runs | map_values(.status)' "$STORE")"; false; }
  [ "$(cksum < .vbw/record.json)" = "$BEFORE" ] || { echo "the record changed"; false; }
}
