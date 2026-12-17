#!/usr/bin/env bats
# R328.6 (T219; docs/proof.md, What a run reads): with 50,000 git-ignored entries one
# unit's tracking (the access-time reset before it and the walks after it, in a copy
# whose tracking has started) costs at most 100 ms more than with none, on the nominal
# Mac. It is judged by the shared judge of tests/timed-helper.bash (R356): the process
# kind (the tracking is a file walk and git calls) in CPU time (a busy machine stretches
# the clock by more than the budget: by the clock the same code read from 3 to 180 ms),
# each of the six units measured (three with the entries aside, three with them) beside
# a reference; the extra cost is the difference of the two medians, and the whole budget
# scales with the reference's ratio to its nominal. A timed file: the release run only
# (tools/test.sh --release), never vbw prove.

load helper
load timed-helper

BUDGET_MS=100

setup_file() { timed_setup; }
setup() {
  TIMED_KIND=process
  TIMED_UNIT=cpu
  vbw_setup
}
teardown() { vbw_teardown; }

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

# three: the median of three units' milliseconds, a reference measured beside each.
three() {
  local a b c
  a=$(unit_ms) && timed_beside && b=$(unit_ms) && timed_beside && c=$(unit_ms) && timed_beside || return 1
  printf '%s\n%s\n%s\n' "$a" "$b" "$c" | timed_median
}

# extra: the cost of one unit's tracking with the ignored entries over its cost without
# them (the entries are moved aside for the first three units and back for the last three);
# prints the difference last.
extra() {
  local none many
  mv node_modules "$TEST_ROOT/aside" || return 1
  none=$(three) || { mv "$TEST_ROOT/aside" node_modules; echo "the unit failed"; return 1; }
  mv "$TEST_ROOT/aside" node_modules || return 1
  many=$(three) || { echo "the unit failed"; return 1; }
  echo "one unit's tracking: $none ms with no ignored entries, $many ms with 50,000" >&2
  perl -e 'printf "%.1f\n", $ARGV[0] - $ARGV[1]' -- "$many" "$none"
}

@test "R328: with 50,000 ignored entries one unit's tracking costs at most 100 ms more than with none" {
  local d
  vbw_git_project
  mkdir -p src
  printf 'a\n' > src/a.txt
  printf 'b\n' > src/b.txt
  printf 'node_modules/\n' > .gitignore
  git add .gitignore src
  git commit -q -m "chore(test): files"
  "$VBW" init > /dev/null
  # 500 packages of 100 files: 50,000 entries.
  for d in $(seq 1 500); do
    mkdir -p "node_modules/p$d"
    (cd "node_modules/p$d" && seq 1 100 | sed 's/^/f/' | xargs touch)
  done
  judge "the extra cost of one unit's tracking with 50,000 ignored entries" "$BUDGET_MS" 0 extra
}
