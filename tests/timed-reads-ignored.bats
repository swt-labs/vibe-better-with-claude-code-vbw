#!/usr/bin/env bats
# R328.6 (T219; docs/proof.md, What a run reads): with 50,000 git-ignored entries one
# unit's tracking (the access-time reset before it and the walks after it, in a copy
# whose tracking has started) costs at most 100 ms more than with none, on the nominal
# Mac. The budget is scaled as tools/bench-hooks.sh scales its own: the bench's
# reference workload is measured first (its two files written by the bench,
# VBW_BENCH_REFERENCE_FILES), NOMINAL_MS is read from the bench so it is defined once,
# VBW_BENCH_REFERENCE_MS stands in for the measure, a case over its budget but within
# budget x ratio passes marked slow, and a machine whose jq startup alone is above the
# hook limit is reported busy and judged not at all. Each figure is the median of three
# copies' second unit, in CPU time (a busy machine stretches the clock by more than the
# budget: by the clock the same code read from 3 to 180 ms). A timed file: the release run only (tools/test.sh
# --release), never vbw prove.

load helper

BUDGET_MS=100

setup_file() { reference; }
setup() { vbw_setup; }
teardown() { vbw_teardown; }

# median A B C: the middle value of three numbers.
median() { printf '%s\n%s\n%s\n' "$1" "$2" "$3" | sort -n | sed -n 2p; }

# cpu_n N CMD...: the mean CPU milliseconds (user and system, the command and everything it
# starts) per call over N calls, one decimal: bash's times, which a busy machine does not
# stretch the way a clock does.
cpu_n() {
  local n=$1 log="$BATS_FILE_TMPDIR/times.$$.log"
  shift
  : > "$log"
  times >> "$log"
  for _ in $(seq 1 "$n"); do "$@" > /dev/null 2>&1 < /dev/null; done
  times >> "$log"
  awk -v runs="$n" '
    function sec(s) { sub(/s$/, "", s); split(s, p, "m"); return p[1] * 60 + p[2] }
    NR % 2 == 0 { t[++k] = sec($1) + sec($2) }
    END { printf "%.1f\n", (t[2] - t[1]) * 1000 / runs }' "$log"
}

# reference: the bench's ratio for this machine, into $BATS_FILE_TMPDIR/ratio or the word busy.
reference() {
  local bench="$BATS_TEST_DIRNAME/../tools/bench-hooks.sh" dir="$BATS_FILE_TMPDIR/reference" nominal startup total measured ratio
  nominal=$(sed -n 's/^NOMINAL_MS=//p' "$bench")
  [ -n "$nominal" ] || { echo "no NOMINAL_MS in tools/bench-hooks.sh"; return 1; }
  VBW_BENCH_REFERENCE_FILES="$dir" bash "$bench" > /dev/null
  [ -f "$dir/reference.jq" ] && [ -f "$dir/reference.json" ] || { echo "the bench wrote no reference files"; return 1; }
  startup=$(cpu_n 20 jq -n empty)
  if perl -e 'exit($ARGV[0] > 20 ? 0 : 1)' -- "$startup"; then
    printf 'busy %s\n' "$startup" > "$BATS_FILE_TMPDIR/ratio"
    return 0
  fi
  total=$(cpu_n 20 jq -nc --rawfile glance /dev/null --arg root "$dir" --arg dir "$dir" --arg open 0 \
    -f "$dir/reference.jq" - "$dir/reference.json" "$PLUGIN_ROOT/hooks/end.json")
  measured=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$startup")
  [ -z "${VBW_BENCH_REFERENCE_MS:-}" ] || measured="$VBW_BENCH_REFERENCE_MS"
  ratio=$(perl -e 'printf "%.2f", $ARGV[0] / $ARGV[1]' -- "$measured" "$nominal")
  printf 'ratio %s %s %s\n' "$ratio" "$measured" "$nominal" > "$BATS_FILE_TMPDIR/ratio"
}

# unit_ms: the CPU milliseconds (this shell's and everything it starts) of the second unit's
# reset and collection in a new copy of the project (the first unit starts the copy's tracking
# and is not counted).
unit_ms() {
  vbw_kernel '. "$VBW_LIB/proofcopy.sh"; . "$VBW_LIB/reads.sh"; mkdir -p "$VBW_RUNTIME"
    proofcopy_create_slots 1; c=$PROOF_COPY; s=$(dirname "$c")/reads
    reads_reset "$c" "$s" || exit 1; (cd "$c" && cat src/a.txt > /dev/null); reads_collect "$c" "$s" > /dev/null || exit 1
    times > "$TEST_ROOT/times"
    reads_reset "$c" "$s" || exit 1; (cd "$c" && cat src/b.txt > /dev/null); reads_collect "$c" "$s" > /dev/null || exit 1
    times >> "$TEST_ROOT/times"
    awk "function sec(s) { sub(/s\$/, \"\", s); split(s, p, \"m\"); return p[1] * 60 + p[2] }
      { t[NR > 2] += sec(\$1) + sec(\$2) } END { printf \"%.0f\\n\", (t[1] - t[0]) * 1000 }" "$TEST_ROOT/times"'
}

# three: the median of three units' milliseconds.
three() {
  local a b c
  a=$(unit_ms) && b=$(unit_ms) && c=$(unit_ms) || return 1
  median "$a" "$b" "$c"
}

@test "R328: with 50,000 ignored entries one unit's tracking costs at most 100 ms more than with none" {
  local kind ratio measured nominal scaled none many extra d
  read -r kind ratio measured nominal < "$BATS_FILE_TMPDIR/ratio"
  [ "$kind" != busy ] || skip "the machine was busy: jq startup $ratio ms of CPU, above the 20 ms hook limit"
  vbw_git_project
  mkdir -p src
  printf 'a\n' > src/a.txt
  printf 'b\n' > src/b.txt
  printf 'node_modules/\n' > .gitignore
  git add .gitignore src
  git commit -q -m "chore(test): files"
  "$VBW" init > /dev/null
  none=$(three) || { echo "the unit failed"; false; }
  # 500 packages of 100 files: 50,000 entries.
  for d in $(seq 1 500); do
    mkdir -p "node_modules/p$d"
    (cd "node_modules/p$d" && seq 1 100 | sed 's/^/f/' | xargs touch)
  done
  many=$(three) || { echo "the unit failed"; false; }
  extra=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$many" "$none")
  echo "reference: $measured ms per call; nominal $nominal ms; ratio $ratio"
  echo "one unit's tracking: $none ms with no ignored entries, $many ms with 50,000: $extra ms more (budget $BUDGET_MS ms)"
  if perl -e 'exit($ARGV[0] <= $ARGV[1] ? 0 : 1)' -- "$extra" "$BUDGET_MS"; then return 0; fi
  scaled=$(perl -e 'printf "%.1f", $ARGV[0] * $ARGV[1]' -- "$BUDGET_MS" "$ratio")
  if perl -e 'exit($ARGV[0] > 1 && $ARGV[1] <= $ARGV[2] ? 0 : 1)' -- "$ratio" "$extra" "$scaled"; then
    echo "slow (ratio $ratio, scaled budget $scaled ms)"
    return 0
  fi
  echo "OVER (budget $BUDGET_MS ms, scaled $scaled ms)"
  false
}
