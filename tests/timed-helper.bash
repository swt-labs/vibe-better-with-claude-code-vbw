# The shared helper of the timed test files (R356, T358): a case is judged against a
# reference of its own kind, measured beside it in the case's own unit. Contract: the top
# of tests/reference-judge.bats, which pins this judge with injected figures.
#
# Two kinds of reference. process: a fixed workload of process starts (bash and jq with no
# work), git calls on a small repository and a walk of a fixed tree with git's ignore
# matching, for a case whose cost is mostly starting processes, git calls and file walks.
# jq: the bench's guard-shaped jq call (tools/bench-hooks.sh), net of the jq startup beside
# it, for a case whose cost is jq's own. Two units: cpu (user and system time of the
# children, which a busy machine does not stretch) and wall (a clock).
#
# Nominals: the cost of each reference on the nominal Mac, in ms, per kind and unit. The
# jq CPU nominal is NOMINAL_MS of tools/bench-hooks.sh, read at judging time, never copied.
# Apple M1 Max, measured 2026-12-17 under PATH="/bin:$PATH" (macOS bash 3.2), one reading
# per timed_beside call:
# process CPU: 78.0 to 93.2 ms, median 83.7 over 20 runs; process wall: 95.5 to 110.3 ms,
# median 99.6 over 20 runs; jq wall: 25.7 to 28.9 ms, median 26.5 over 20 runs, all at a load
# of 4 to 6. The pin is the median. One run is one timed_beside call: the mean of
# TIMED_REFERENCE_RUNS (5) calls of the workload.
# A figure from another machine (GitHub's macOS runner, Linux) is recorded in the decision
# log and here, never pinned: a pin above the nominal Mac's own measure judges every slower
# machine more strictly than the nominal one.
# Measure these again whenever a workload below or the nominal machine changes.
TIMED_PROCESS_CPU_NOMINAL_MS=0
TIMED_PROCESS_WALL_NOMINAL_MS=0
TIMED_JQ_WALL_NOMINAL_MS=0

# A reference whose startup (one jq start, in the case's unit) is above this reads busy.
TIMED_BUSY_MS=20
# Runs averaged for one reading of a reference and of the startup.
TIMED_REFERENCE_RUNS=5

TIMED_HELPER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# timed_setup: build the reference fixtures once per file under $BATS_FILE_TMPDIR/timed-reference:
# a small git repository with a fixed tree that holds git-ignored entries, the process
# workload, and the bench's jq reference files. Reads nothing of the user's home, the
# network or the session; git reads no configuration file.
timed_setup() {
  local dir="$BATS_FILE_TMPDIR/timed-reference" repo i j
  repo="$dir/repo"
  mkdir -p "$repo"
  (
    cd "$repo" || exit 1
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    git init -q .
    printf 'node_modules/\nbuild/\n*.log\n' > .gitignore
    for i in 1 2 3 4 5 6 7 8; do
      mkdir -p "src/d$i"
      for j in 1 2 3 4 5 6 7 8; do printf 'file %s %s\n' "$i" "$j" > "src/d$i/f$j.txt"; done
    done
    for i in 1 2 3 4 5 6 7 8; do
      mkdir -p "node_modules/m$i" "build/b$i"
      for j in 1 2 3 4 5 6 7 8 9 10; do
        printf 'x\n' > "node_modules/m$i/f$j.js"
        printf 'x\n' > "build/b$i/f$j.o"
      done
    done
    printf 'x\n' > run.log
    git add .gitignore src
    git -c user.name=timed -c user.email=timed@example.invalid commit -q -m reference
  )
  cat > "$dir/process.sh" << 'EOF'
set -u
cd "$(dirname "$0")/repo" || exit 1
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
for _ in 1 2 3; do
  bash -c :
  jq -n empty
done
git rev-parse --show-toplevel > /dev/null
git log --oneline > /dev/null
git ls-files > /dev/null
git status --porcelain --ignored > /dev/null
git ls-files -o -i --exclude-standard > /dev/null
find . -path ./.git -prune -o -type f -print | git check-ignore --stdin > /dev/null || true
EOF
  printf 'jq -n empty\n' > "$dir/startup.sh"
  VBW_BENCH_REFERENCE_FILES="$dir/jq" bash "$TIMED_HELPER_DIR/../tools/bench-hooks.sh" > /dev/null
  printf '{}' > "$dir/jq/end.json"
  cat > "$dir/jq.sh" << 'EOF'
d="$(dirname "$0")/jq"
exec jq -nc --rawfile glance /dev/null --arg root "$d" --arg dir "$d" --arg open 0 \
  -f "$d/reference.jq" - "$d/reference.json" "$d/end.json" < /dev/null
EOF
}
