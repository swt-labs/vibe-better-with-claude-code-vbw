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
TIMED_PROCESS_CPU_NOMINAL_MS=83.7
TIMED_PROCESS_WALL_NOMINAL_MS=99.6
TIMED_JQ_WALL_NOMINAL_MS=26.5
# shell: a fixed workload of the shell's own work (loops, arithmetic, string and array
# work: builtins only, no process started), for a case whose cost is mostly the shell
# interpreting; CPU only. Apple M1 Max, measured 2026-12-17 under PATH="/bin:$PATH" (macOS
# bash 3.2), one reading per timed_beside call (the mean of TIMED_REFERENCE_RUNS calls):
# shell CPU: 63.8 to 65.2 ms, median 64.0 over 12 runs. The pin is the median.
TIMED_SHELL_CPU_NOMINAL_MS=64.0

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
  cat > "$dir/shell.sh" << 'EOF'
set -u
words=(alpha beta gamma delta epsilon zeta eta theta)
acc=0
text=
for ((i = 0; i < 4000; i++)); do
  w=${words[i % 8]}
  text="$w-$i"
  text=${text//a/A}
  text=${text#*-}
  case "$w" in
    a*) acc=$((acc + ${#text})) ;;
    *) acc=$((acc + i % 7)) ;;
  esac
  [[ "$w" == *ta ]] && acc=$((acc + 1))
  words[i % 8]=$w
done
[ "$acc" -gt 0 ]
EOF
  printf 'jq -n empty\n' > "$dir/startup.sh"
  mkdir -p "$dir/jq"
  VBW_BENCH_REFERENCE=program bash "$TIMED_HELPER_DIR/../tools/bench-hooks.sh" > "$dir/jq/reference.jq"
  VBW_BENCH_REFERENCE=document bash "$TIMED_HELPER_DIR/../tools/bench-hooks.sh" > "$dir/jq/reference.json"
  printf '{}' > "$dir/jq/end.json"
  cat > "$dir/jq.sh" << 'EOF'
d="$(dirname "$0")/jq"
exec jq -nc --rawfile glance /dev/null --arg root "$d" --arg dir "$d" --arg open 0 \
  -f "$d/reference.jq" - "$d/reference.json" "$d/end.json" < /dev/null
EOF
}

# timed_fail MESSAGE: say MESSAGE and fail.
timed_fail() {
  printf '%s\n' "$*"
  return 1
}

# timed_check_kind: TIMED_KIND and TIMED_UNIT are known; fails naming the one that is not.
timed_check_kind() {
  case "${TIMED_KIND:-}" in
    process | jq | shell | split) ;;
    *) timed_fail "TIMED_KIND is '${TIMED_KIND:-}', not process, jq, shell or split" ;;
  esac || return 1
  case "${TIMED_UNIT:-}" in
    cpu | wall) ;;
    *) timed_fail "TIMED_UNIT is '${TIMED_UNIT:-}', not cpu or wall" ;;
  esac || return 1
  case "$TIMED_KIND/$TIMED_UNIT" in
    shell/wall | split/wall) timed_fail "the $TIMED_KIND kind is judged in CPU time only" ;;
  esac
}

# timed_nominal: the nominal of TIMED_KIND in TIMED_UNIT; fails naming its constant.
timed_nominal() {
  local name value
  if [ "$TIMED_KIND" = jq ] && [ "$TIMED_UNIT" = cpu ]; then
    value=$(sed -n 's/^NOMINAL_MS=//p' "$TIMED_HELPER_DIR/../tools/bench-hooks.sh")
    [ -n "$value" ] || timed_fail "no NOMINAL_MS in tools/bench-hooks.sh" || return 1
  else
    case "$TIMED_KIND/$TIMED_UNIT" in
      process/cpu) name=TIMED_PROCESS_CPU_NOMINAL_MS ;;
      process/wall) name=TIMED_PROCESS_WALL_NOMINAL_MS ;;
      jq/wall) name=TIMED_JQ_WALL_NOMINAL_MS ;;
      shell/cpu) name=TIMED_SHELL_CPU_NOMINAL_MS ;;
    esac
    value="${!name:-}"
    [ -n "$value" ] || timed_fail "$name is missing or empty" || return 1
  fi
  printf '%s\n' "$value"
}

# timed_now: the wall clock in ms.
timed_now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time * 1000'; }

# timed_cpu_ms LOG: the children's CPU (user and system) between the two `times` lines
# LOG holds, in ms.
timed_cpu_ms() {
  awk '
    function sec(s) { sub(/s$/, "", s); split(s, p, "m"); return p[1] * 60 + p[2] }
    NR % 2 == 0 { t[++k] = sec($1) + sec($2) }
    END { printf "%.1f\n", (t[2] - t[1]) * 1000 }' "$1"
}

# timed_mean N CMD...: the mean ms per call, in TIMED_UNIT, of N calls of CMD (no input, no
# output). The CPU reading is read from bash's `times` once the calls are done.
timed_mean() {
  local n=$1 log="${BATS_TEST_TMPDIR:-$BATS_FILE_TMPDIR}/timed.times.$$" i start
  shift
  if [ "$TIMED_UNIT" = cpu ]; then
    : > "$log"
    times >> "$log"
    for ((i = 0; i < n; i++)); do "$@" > /dev/null 2>&1 < /dev/null; done
    times >> "$log"
    perl -e 'printf "%.1f\n", $ARGV[0] / $ARGV[1]' -- "$(timed_cpu_ms "$log")" "$n"
  else
    start=$(timed_now)
    for ((i = 0; i < n; i++)); do "$@" > /dev/null 2>&1 < /dev/null; done
    perl -e 'printf "%.1f\n", ($ARGV[1] - $ARGV[0]) / $ARGV[2]' -- "$start" "$(timed_now)" "$n"
  fi
}

# timed_beside: one reading of the reference of TIMED_KIND, in TIMED_UNIT, appended to
# $BATS_TEST_TMPDIR/timed.refs: its figure, or "busy STARTUP" when the startup is above
# TIMED_BUSY_MS. VBW_TIMED_PROCESS_MS (process) and VBW_BENCH_REFERENCE_MS (jq) stand in
# for the figure and VBW_TIMED_STARTUP_MS for the startup: with a stand-in figure and no
# stand-in startup no startup is measured.
#
# The shell kind (VBW_TIMED_SHELL_MS) reads the shell workload; the split kind reads both
# the shell workload and the process one and appends one line, "SHELL PROCESS", when
# both stand-ins are given or neither.
timed_beside() {
  local dir="$BATS_FILE_TMPDIR/timed-reference" stand startup="" ref total shell_ref
  timed_check_kind || return 1
  case "$TIMED_KIND" in
    process) stand="${VBW_TIMED_PROCESS_MS:-}" ;;
    jq) stand="${VBW_BENCH_REFERENCE_MS:-}" ;;
    shell) stand="${VBW_TIMED_SHELL_MS:-}" ;;
    split) [ -z "${VBW_TIMED_SHELL_MS:-}" ] || stand="${VBW_TIMED_PROCESS_MS:-}" ;;
  esac
  if [ -n "$stand" ]; then
    startup="${VBW_TIMED_STARTUP_MS:-}"
  else
    [ -f "$dir/process.sh" ] || timed_fail "no reference fixtures: call timed_setup in setup_file" || return 1
    startup=$(timed_mean "$TIMED_REFERENCE_RUNS" bash "$dir/startup.sh")
  fi
  if [ -n "$startup" ] && perl -e 'exit($ARGV[0] > $ARGV[1] ? 0 : 1)' -- "$startup" "$TIMED_BUSY_MS"; then
    printf 'busy %s\n' "$startup" >> "$BATS_TEST_TMPDIR/timed.refs"
    return 0
  fi
  if [ "$TIMED_KIND" = split ]; then
    if [ -n "$stand" ]; then
      shell_ref="$VBW_TIMED_SHELL_MS"
      ref="$stand"
    else
      shell_ref=$(timed_mean "$TIMED_REFERENCE_RUNS" bash "$dir/shell.sh")
      ref=$(timed_mean "$TIMED_REFERENCE_RUNS" bash "$dir/process.sh")
    fi
    printf '%s %s\n' "$shell_ref" "$ref" >> "$BATS_TEST_TMPDIR/timed.refs"
    return 0
  fi
  if [ -n "$stand" ]; then
    ref="$stand"
  elif [ "$TIMED_KIND" = process ]; then
    ref=$(timed_mean "$TIMED_REFERENCE_RUNS" bash "$dir/process.sh")
  elif [ "$TIMED_KIND" = shell ]; then
    ref=$(timed_mean "$TIMED_REFERENCE_RUNS" bash "$dir/shell.sh")
  else
    total=$(timed_mean "$TIMED_REFERENCE_RUNS" bash "$dir/jq.sh")
    ref=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$startup")
  fi
  printf '%s\n' "$ref" >> "$BATS_TEST_TMPDIR/timed.refs"
}

# timed_run CMD...: one run of CMD in TIMED_UNIT, then a reference beside it; prints the
# run's ms (one decimal). CMD's own output is dropped.
timed_run() {
  local log="${BATS_TEST_TMPDIR:-$BATS_FILE_TMPDIR}/timed.times.$$" start ms
  if [ "$TIMED_UNIT" = cpu ]; then
    : > "$log"
    times >> "$log"
    "$@" > /dev/null 2>&1 < /dev/null || true
    times >> "$log"
    ms=$(timed_cpu_ms "$log")
  else
    start=$(timed_now)
    "$@" > /dev/null 2>&1 < /dev/null || true
    ms=$(perl -e 'printf "%.1f", $ARGV[1] - $ARGV[0]' -- "$start" "$(timed_now)")
  fi
  timed_beside || return 1
  printf '%s\n' "$ms"
}

# timed_verdict LABEL MS BUDGET FIXED REF NOMINAL: the one verdict line. The ratio is REF
# over NOMINAL; only the budget beyond its fixed part is multiplied by it, and never by
# less than 1. Status 1 when over.
timed_verdict() {
  local label=$1 ms=$2 budget=$3 fixed=$4 ref=$5 nominal=$6 ratio scaled word=OVER
  ratio=$(perl -e 'printf "%.2f", $ARGV[0] / $ARGV[1]' -- "$ref" "$nominal")
  scaled=$(perl -e '$r = $ARGV[3] > 1 ? $ARGV[3] : 1; printf "%.1f", $ARGV[1] + ($ARGV[0] - $ARGV[1]) * $r' -- "$budget" "$fixed" "$ms" "$ratio")
  if perl -e 'exit($ARGV[0] <= $ARGV[1] ? 0 : 1)' -- "$ms" "$budget"; then
    word=pass
  elif perl -e 'exit($ARGV[0] > 1 && $ARGV[1] <= $ARGV[2] ? 0 : 1)' -- "$ratio" "$ms" "$scaled"; then
    word=slow
  fi
  printf '%s: %s ms %s; reference %s ms %s %s, nominal %s ms, ratio %s; budget %s ms, fixed %s ms, scaled %s ms%s\n' \
    "$label" "$ms" "$word" "$ref" "$TIMED_KIND" "$TIMED_UNIT" "$nominal" "$ratio" "$budget" "$fixed" "$scaled" "${TIMED_VERDICT_SUFFIX:-}"
  [ "$word" != OVER ]
}

# timed_median: the median of the numbers on standard input, one decimal; two are averaged.
timed_median() {
  sort -n | perl -e '@v = <STDIN>; chomp @v; $n = @v; printf "%.1f", $n % 2 ? $v[($n - 1) / 2] : ($v[$n / 2 - 1] + $v[$n / 2]) / 2'
}

# judge LABEL BUDGET FIXED MEASURE [ARGS...]: run MEASURE (it prints the case's ms last and
# calls timed_beside beside each run), take the median of the readings, and judge. A case
# whose reference read busy is skipped with its reason; an OVER is measured once more, the
# case and its reference anew, and fails only when the second is over too. TIMED_MS holds
# the figure last judged.
#
# The split kind (CPU only): MEASURE prints "SHELL CHILDREN" last (timed_times_sum), the
# shell's own CPU and its child processes'. The figure is their sum, judged against the
# reference of the larger share: the shell reference when the shell's share is larger, the
# process reference when the children's is. The verdict line ends with both shares.
judge() {
  local label=$1 budget=$2 fixed=$3 nominal="" ref attempt kind=$TIMED_KIND figure shell_ms children_ms col verdict_kind
  shift 3
  timed_check_kind || return 1
  if [ "$kind" != split ]; then
    nominal=$(timed_nominal) || {
      printf '%s\n' "$nominal"
      return 1
    }
  fi
  for attempt in 1 2; do
    : > "$BATS_TEST_TMPDIR/timed.refs"
    figure=$("$@" | tail -n 1)
    [ -n "$figure" ] || timed_fail "$label: the measure printed no figure" || return 1
    if grep -q '^busy ' "$BATS_TEST_TMPDIR/timed.refs"; then
      skip "$label: the machine was busy: the reference's startup took $(sed -n 's/^busy //p' "$BATS_TEST_TMPDIR/timed.refs" | head -n 1) ms, above $TIMED_BUSY_MS ms; nothing judged"
    fi
    [ -s "$BATS_TEST_TMPDIR/timed.refs" ] || timed_fail "$label: no reference was measured beside the case" || return 1
    TIMED_VERDICT_SUFFIX=
    if [ "$kind" = split ]; then
      shell_ms=${figure% *}
      children_ms=${figure#* }
      TIMED_MS=$(perl -e 'printf "%.1f", $ARGV[0] + $ARGV[1]' -- "$shell_ms" "$children_ms")
      TIMED_VERDICT_SUFFIX=$(perl -e 'printf "; shell %.1f ms (%.0f%%), children %.1f ms (%.0f%%)", $ARGV[0], 100 * $ARGV[0] / $ARGV[2], $ARGV[1], 100 * $ARGV[1] / $ARGV[2]' -- "$shell_ms" "$children_ms" "$TIMED_MS")
      if perl -e 'exit($ARGV[0] > $ARGV[1] ? 0 : 1)' -- "$shell_ms" "$children_ms"; then
        verdict_kind=shell col=1
      else
        verdict_kind=process col=2
      fi
      ref=$(awk -v c="$col" '{ print $c }' "$BATS_TEST_TMPDIR/timed.refs" | timed_median)
      TIMED_KIND=$verdict_kind
      nominal=$(timed_nominal) || {
        TIMED_KIND=$kind
        printf '%s\n' "$nominal"
        return 1
      }
    else
      TIMED_MS=$figure
      ref=$(timed_median < "$BATS_TEST_TMPDIR/timed.refs")
    fi
    if timed_verdict "$label" "$TIMED_MS" "$budget" "$fixed" "$ref" "$nominal"; then
      TIMED_KIND=$kind
      return 0
    fi
    TIMED_KIND=$kind
    [ "$attempt" -eq 2 ] || printf '%s: measured once more, the case and its reference anew\n' "$label"
  done
  return 1
}

# timed_times_sum FILE: the sum of the "SHELL CHILDREN" lines the kernel wrote to FILE
# (VBW_TIMES_FILE), one decimal each; the line the split kind's MEASURE prints last.
timed_times_sum() {
  awk '{ s += $1; c += $2 } END { printf "%.1f %.1f\n", s, c }' "$1"
}
