#!/usr/bin/env bats
# R374 timed (T382, D955, D973): the release's proof-time figure is one the machine's load
# cannot swing. A fixed fixture proof (six checks, each a fixed shell loop) is run in full
# on the machine as it is, then again under one busy process per core; the figure
# unittime_basis_total gives (plugin/lib/unittime.sh, the release run's proof-time figure)
# must be within TIMED_LOAD_LIMIT of each other. Both figures, the wall seconds beside them
# and the load are printed. A machine already busy before the quiet run is no quiet machine:
# the case says so and skips. Run by the release run (bash tools/test.sh --release), never by
# vbw prove. L2: the kernel on a fixture, timed.

load helper

TIMED_LOAD_LIMIT=0.15

# cores: the processor cores of this machine.
cores() { getconf _NPROCESSORS_ONLN 2> /dev/null || sysctl -n hw.ncpu 2> /dev/null || echo 1; }
# load1: the one-minute load average.
load1() {
  if [ -r /proc/loadavg ]; then cut -d' ' -f1 /proc/loadavg; else sysctl -n vm.loadavg | tr -d '{}' | awk '{print $1}'; fi
}

setup() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Work\n\n## Requirements\n\n- R1 [auto] It counts\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p tests
  printf 'i=0\nwhile [ "$i" -lt 400000 ]; do i=$((i + 1)); done\n' > tests/work.sh
  git add -A && git commit -q -m "feat(work): counting"
  jq -nc '{phases: [{id: "P1", title: "Work", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Work", reqs: ["R1"], files: ["src/work.txt"], after: [], role: "dev", tasks: ["t"]}],
    checks: [range(1; 7) | {id: "C\(.)", req: "R1", run: ["sh", "tests/work.sh", "\(.)"], files: ["tests/work.sh"]}],
    rules: [{req: "R1", text: "it counts", check: "C1"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  [ -z "$(git status --porcelain)" ] || { git add -A && git commit -q -m "chore(vbw): approve"; }
  LOAD_PIDS=()
}
teardown() {
  local p
  for p in ${LOAD_PIDS[@]+"${LOAD_PIDS[@]}"}; do kill "$p" 2> /dev/null || true; done
  vbw_teardown
}

# figure: the proof-time figure and the wall seconds of the last proof, as "BASIS_S WALL_S LABEL".
figure() {
  local b w
  b=$(jq -c '.evidence' .vbw/record.json | bash -c '. "$1/lib/unittime.sh" && unittime_basis_total' _ "$PLUGIN_ROOT") || return 1
  w=$(jq -c '.evidence' .vbw/record.json | bash -c '. "$1/lib/unittime.sh" && unittime_total' _ "$PLUGIN_ROOT" | jq -r .seconds) || return 1
  printf '%s %s %s\n' "$(printf '%s' "$b" | jq -r .seconds)" "$w" "$(printf '%s' "$b" | jq -r .basis.label)"
}

@test "R374 timed: the proof-time figure of a fixed fixture proof, quiet and under one busy process per core, is within 15%" {
  local n l quiet loaded qb qw lb lw label i
  n=$(cores)
  l=$(load1)
  awk -v l="$l" -v n="$n" 'BEGIN { exit !(l > n / 2) }' && skip "a busy machine (load $l on $n cores) is no quiet machine"
  vbw_run prove --full
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  quiet=$(figure) || { echo "$quiet"; false; }
  # The fixed extra load: one busy process per core, for the length of the second proof.
  for i in $(seq 1 "$n"); do
    perl -e '1 while 1' &
    LOAD_PIDS+=("$!")
  done
  vbw_run prove --full
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  loaded=$(figure) || { echo "$loaded"; false; }
  for i in "${LOAD_PIDS[@]}"; do kill "$i" 2> /dev/null || true; done
  LOAD_PIDS=()
  read -r qb qw label <<< "$quiet"
  read -r lb lw _ <<< "$loaded"
  echo "# proof-time figure ($label): quiet $qb s, loaded $lb s; wall: quiet $qw s, loaded $lw s; load: one busy process per core ($n), load $l before" >&3
  awk -v a="$qb" -v b="$lb" -v lim="$TIMED_LOAD_LIMIT" 'BEGIN { d = (b > a ? b - a : a - b) / a; exit !(a > 0 && d <= lim) }' \
    || { echo "the figure moved by more than 15%: quiet $qb s, loaded $lb s ($label)"; false; }
}
