#!/usr/bin/env bats
# R356 (T358): a timed check is judged against a reference of its own kind measured
# beside it. The release run's timed files (tests/timed-*.bats) load one shared helper,
# tests/timed-helper.bash; this default-run file pins that helper's judge with injected
# figures (it reads no clock, R152) and the shape of the timed files that use it.
#
# The helper's contract, as these cases call it:
#   TIMED_KIND  process (process starts, git calls and a file walk) or jq (the bench's
#               guard-shaped jq call, net of its startup); TIMED_UNIT cpu or wall.
#   Nominals    TIMED_PROCESS_CPU_NOMINAL_MS, TIMED_PROCESS_WALL_NOMINAL_MS and
#               TIMED_JQ_WALL_NOMINAL_MS are pinned in the helper; the jq CPU nominal
#               is NOMINAL_MS of tools/bench-hooks.sh, read, never copied.
#   timed_setup builds the reference fixtures once per file under
#               $BATS_FILE_TMPDIR/timed-reference.
#   timed_beside runs one reference of TIMED_KIND in TIMED_UNIT and appends its figure
#               (or "busy STARTUP") to $BATS_TEST_TMPDIR/timed.refs. Stand-ins:
#               VBW_TIMED_PROCESS_MS (process), VBW_BENCH_REFERENCE_MS (jq),
#               VBW_TIMED_STARTUP_MS (the reference's startup; with a reference
#               stand-in and no startup stand-in no startup is measured). A startup
#               above 20 ms reads busy; at 20 ms it does not.
#   timed_run CMD...  one run of CMD in TIMED_UNIT, then timed_beside; prints the ms.
#   timed_verdict LABEL MS BUDGET FIXED REF NOMINAL  prints one line,
#               "LABEL: MS ms pass|slow|OVER; reference REF ms KIND UNIT, nominal
#               NOMINAL ms, ratio R; budget BUDGET ms, fixed FIXED ms, scaled S ms",
#               R = REF / NOMINAL (two decimals), S = FIXED + (BUDGET - FIXED) x max(R, 1)
#               (one decimal); pass within BUDGET, slow when R > 1 and MS <= S as
#               printed, else OVER and status 1.
#   judge LABEL BUDGET FIXED MEASURE [ARGS...]  empties the refs, runs MEASURE (it
#               prints the case's ms and calls timed_beside beside each run), takes the
#               refs' median (one decimal; two refs are averaged), skips the case when a
#               ref read busy, judges; an OVER is said "measured once more" and measured
#               and judged anew, refs included; TIMED_MS holds the figure last judged.
#               A missing or empty nominal, kind or unit fails naming it.

load helper

setup() { vbw_setup; }
teardown() { vbw_teardown; }

H="$REPO_ROOT/tests/timed-helper.bash"

# use_helper: the shared timed helper, loaded into this case only.
use_helper() {
  [ -f "$H" ] || {
    echo "no tests/timed-helper.bash"
    return 1
  }
  load timed-helper
}

# line LABEL MS VERDICT REF KIND UNIT NOMINAL RATIO BUDGET FIXED SCALED: the verdict line.
line() {
  printf '%s: %s ms %s; reference %s ms %s %s, nominal %s ms, ratio %s; budget %s ms, fixed %s ms, scaled %s ms\n' "$@"
}

# verdict_is STATUS EXPECTED MS BUDGET FIXED REF NOMINAL: timed_verdict prints EXPECTED and exits STATUS.
verdict_is() {
  local want=$1 expected=$2
  shift 2
  run timed_verdict "case" "$@"
  [ "$status" -eq "$want" ] && [ "$output" = "$expected" ] || {
    echo "timed_verdict case $*: status $status, want $want"
    echo "got:  $output"
    echo "want: $expected"
    return 1
  }
}

@test "R356 helper: a figure within the absolute budget passes whatever the ratio" {
  use_helper
  TIMED_KIND=process TIMED_UNIT=wall
  verdict_is 0 "$(line case 1500 pass 300 process wall 100 3.00 1500 0 4500.0)" 1500 1500 0 300 100
  verdict_is 0 "$(line case 1500 pass 50 process wall 100 0.50 1500 0 1500.0)" 1500 1500 0 50 100
}

@test "R356 helper: at ratio exactly 1 a figure over the budget is OVER and the scaled budget is the budget" {
  use_helper
  TIMED_KIND=process TIMED_UNIT=wall
  verdict_is 1 "$(line case 1501 OVER 100 process wall 100 1.00 1500 0 1500.0)" 1501 1500 0 100 100
}

@test "R356 helper: a ratio below 1 never lowers the budget, and the OVER line names the absolute budget as scaled" {
  use_helper
  TIMED_KIND=process TIMED_UNIT=wall
  verdict_is 0 "$(line case 1400 pass 89 process wall 100 0.89 1500 0 1500.0)" 1400 1500 0 89 100
  verdict_is 1 "$(line case 1501 OVER 89 process wall 100 0.89 1500 0 1500.0)" 1501 1500 0 89 100
}

@test "R356 helper: a figure exactly on the scaled budget passes marked slow, one above it is OVER" {
  use_helper
  TIMED_KIND=process TIMED_UNIT=wall
  verdict_is 0 "$(line case 2265 slow 151 process wall 100 1.51 1500 0 2265.0)" 2265 1500 0 151 100
  verdict_is 1 "$(line case 2266 OVER 151 process wall 100 1.51 1500 0 2265.0)" 2266 1500 0 151 100
}

@test "R356 helper: only the budget beyond its fixed part is scaled" {
  use_helper
  TIMED_KIND=process TIMED_UNIT=wall
  verdict_is 0 "$(line case 6710 slow 160 process wall 100 1.60 5000 2150 6710.0)" 6710 5000 2150 160 100
  verdict_is 1 "$(line case 6711 OVER 160 process wall 100 1.60 5000 2150 6710.0)" 6711 5000 2150 160 100
}

@test "R356 helper: a fixed part equal to the whole budget is never scaled" {
  use_helper
  TIMED_KIND=process TIMED_UNIT=wall
  verdict_is 0 "$(line case 5000 pass 200 process wall 100 2.00 5000 5000 5000.0)" 5000 5000 5000 200 100
  verdict_is 1 "$(line case 5001 OVER 200 process wall 100 2.00 5000 5000 5000.0)" 5001 5000 5000 200 100
}

# The figures GitHub's runners recorded on unchanged code (D913, D914, D915), each at the
# ratio its own kind of work showed there against the nominal Mac (a reference of the same
# kind slows as the case does): R329's replan 1906 ms against 1265 ms (1.51), R326's 2191
# against 1375 ms (1.59), R328's 281 ms extra against 18 ms (15.61), and for the stops the
# 1.6 that process-heavy work showed (D914), with the 2.0 s grace and the polls (2150 ms)
# as the fixed part. Each passes; the same case slowed beyond its headroom at that ratio fails.
@test "R356 helper: the recorded runner figures pass at their ratio and a slowdown above the headroom fails" {
  use_helper
  TIMED_KIND=process TIMED_UNIT=wall
  verdict_is 0 "$(line case 1514 slow 151 process wall 100 1.51 1500 0 2265.0)" 1514 1500 0 151 100
  verdict_is 0 "$(line case 1906 slow 151 process wall 100 1.51 1500 0 2265.0)" 1906 1500 0 151 100
  verdict_is 1 "$(line case 2288 OVER 151 process wall 100 1.51 1500 0 2265.0)" 2288 1500 0 151 100
  verdict_is 0 "$(line case 5023 slow 160 process wall 100 1.60 5000 2150 6710.0)" 5023 5000 2150 160 100
  verdict_is 0 "$(line case 5060 slow 160 process wall 100 1.60 5000 2150 6710.0)" 5060 5000 2150 160 100
  verdict_is 1 "$(line case 6823 OVER 160 process wall 100 1.60 5000 2150 6710.0)" 6823 5000 2150 160 100
  verdict_is 1 "$(line case 6860 OVER 160 process wall 100 1.60 5000 2150 6710.0)" 6860 5000 2150 160 100
  TIMED_UNIT=cpu
  verdict_is 0 "$(line case 2191 slow 159 process cpu 100 1.59 1776 0 2823.8)" 2191 1776 0 159 100
  verdict_is 1 "$(line case 2849 OVER 159 process cpu 100 1.59 1776 0 2823.8)" 2849 1776 0 159 100
  verdict_is 0 "$(line case 281 slow 1561 process cpu 100 15.61 100 0 1561.0)" 281 100 0 1561 100
  verdict_is 1 "$(line case 1574 OVER 1561 process cpu 100 15.61 100 0 1561.0)" 1574 100 0 1561 100
}

# again: a measure whose Nth call prints FIG[N] beside a reference of REF[N].
again() {
  local n
  n=$(($(cat "$BATS_TEST_TMPDIR/n") + 1))
  echo "$n" > "$BATS_TEST_TMPDIR/n"
  VBW_TIMED_PROCESS_MS=${REF[$n]} timed_beside
  echo "${FIG[$n]}"
}

@test "R356 helper: an OVER is measured once more, the case and its reference anew, and fails only when the second is over too" {
  use_helper
  TIMED_KIND=process TIMED_UNIT=wall TIMED_PROCESS_WALL_NOMINAL_MS=100
  FIG=(0 1600 1600)
  REF=(0 100 120)
  echo 0 > "$BATS_TEST_TMPDIR/n"
  judge "the case" 1500 0 again > "$BATS_TEST_TMPDIR/out"
  [ "$TIMED_MS" = 1600 ] || {
    echo "TIMED_MS is '$TIMED_MS', not the figure judged"
    false
  }
  grep -qxF "$(line 'the case' 1600 OVER 100.0 process wall 100 1.00 1500 0 1500.0)" "$BATS_TEST_TMPDIR/out" || {
    echo "no first OVER line:"
    cat "$BATS_TEST_TMPDIR/out"
    false
  }
  grep -q 'measured once more' "$BATS_TEST_TMPDIR/out" || {
    echo "the second measure is not said:"
    cat "$BATS_TEST_TMPDIR/out"
    false
  }
  grep -qxF "$(line 'the case' 1600 slow 120.0 process wall 100 1.20 1500 0 1800.0)" "$BATS_TEST_TMPDIR/out" || {
    echo "the second measure did not judge with its own reference:"
    cat "$BATS_TEST_TMPDIR/out"
    false
  }
  REF=(0 100 100)
  echo 0 > "$BATS_TEST_TMPDIR/n"
  run judge "the case" 1500 0 again
  [ "$status" -eq 1 ] || {
    echo "two OVER measures passed: $output"
    false
  }
  [ "$(printf '%s\n' "$output" | grep -c ' ms OVER; ')" -eq 2 ] || {
    echo "not two OVER lines: $output"
    false
  }
}

three() {
  local r
  for r in 100 300 120; do VBW_TIMED_PROCESS_MS=$r timed_beside; done
  echo 1400
}
two() {
  local r
  for r in 100 140; do VBW_TIMED_PROCESS_MS=$r timed_beside; done
  echo 1400
}

@test "R356 helper: the reference beside several runs is their median, and an event's two readings are averaged" {
  use_helper
  TIMED_KIND=process TIMED_UNIT=wall TIMED_PROCESS_WALL_NOMINAL_MS=100
  run judge "three runs" 1500 0 three
  [ "$status" -eq 0 ] && [ "$output" = "$(line 'three runs' 1400 pass 120.0 process wall 100 1.20 1500 0 1800.0)" ] || {
    echo "three runs: $output"
    false
  }
  run judge "an event" 1500 0 two
  [ "$status" -eq 0 ] && [ "$output" = "$(line 'an event' 1400 pass 120.0 process wall 100 1.20 1500 0 1800.0)" ] || {
    echo "an event: $output"
    false
  }
}

one() {
  timed_beside
  echo 1400
}

@test "R356 helper: a case is judged only against the reference of its kind, in its own unit" {
  local nominal jqref
  use_helper
  nominal=$(sed -n 's/^NOMINAL_MS=//p' "$REPO_ROOT/tools/bench-hooks.sh")
  jqref=$(perl -e 'printf "%.1f", 2 * $ARGV[0]' -- "$nominal")
  export VBW_TIMED_PROCESS_MS=200 VBW_BENCH_REFERENCE_MS="$jqref"
  TIMED_PROCESS_WALL_NOMINAL_MS=100 TIMED_PROCESS_CPU_NOMINAL_MS=50
  TIMED_KIND=process TIMED_UNIT=wall
  run judge "c" 1500 0 one
  [ "$output" = "$(line c 1400 pass 200.0 process wall 100 2.00 1500 0 3000.0)" ] || {
    echo "process wall: $output"
    false
  }
  TIMED_UNIT=cpu
  run judge "c" 1500 0 one
  [ "$output" = "$(line c 1400 pass 200.0 process cpu 50 4.00 1500 0 6000.0)" ] || {
    echo "process cpu: $output"
    false
  }
  TIMED_KIND=jq
  run judge "c" 1500 0 one
  [ "$output" = "$(line c 1400 pass "$jqref" jq cpu "$nominal" 2.00 1500 0 3000.0)" ] || {
    echo "jq cpu (the bench's NOMINAL_MS): $output"
    false
  }
}

# judge_refused NAME: the judge fails, naming NAME.
judge_refused() {
  run judge "c" 1500 0 one
  [ "$status" -ne 0 ] && [[ "$output" == *"$1"* ]] || {
    echo "not refused naming $1: status $status: $output"
    return 1
  }
}

@test "R356 helper: a missing or empty nominal, kind or unit fails the case naming it" {
  use_helper
  export VBW_TIMED_PROCESS_MS=100 VBW_BENCH_REFERENCE_MS=30
  TIMED_KIND=process TIMED_UNIT=wall
  TIMED_PROCESS_WALL_NOMINAL_MS=
  judge_refused TIMED_PROCESS_WALL_NOMINAL_MS
  unset TIMED_PROCESS_WALL_NOMINAL_MS
  judge_refused TIMED_PROCESS_WALL_NOMINAL_MS
  TIMED_UNIT=cpu
  TIMED_PROCESS_CPU_NOMINAL_MS=
  judge_refused TIMED_PROCESS_CPU_NOMINAL_MS
  TIMED_KIND=jq TIMED_UNIT=wall
  TIMED_JQ_WALL_NOMINAL_MS=
  judge_refused TIMED_JQ_WALL_NOMINAL_MS
  TIMED_KIND=disk
  judge_refused TIMED_KIND
  unset TIMED_KIND
  judge_refused TIMED_KIND
  TIMED_KIND=process TIMED_UNIT=clock
  judge_refused TIMED_UNIT
}

@test "R356 helper: a reference whose startup is above 20 ms skips the case as busy with its reason, never fails it; at 20 ms the case is judged" {
  local f="$BATS_TEST_TMPDIR/busy.bats"
  [ -f "$H" ] || {
    echo "no tests/timed-helper.bash"
    false
  }
  cat > "$f" << 'EOF'
load "$TIMED_HELPER"
one() { timed_beside; echo "$FIGURE"; }
@test "busy" {
  TIMED_KIND=process TIMED_UNIT=wall TIMED_PROCESS_WALL_NOMINAL_MS=100
  judge "c" 1500 0 one
}
EOF
  export TIMED_HELPER="${H%.bash}" VBW_TIMED_PROCESS_MS=100
  FIGURE=9999 VBW_TIMED_STARTUP_MS=25 run bats --tap "$f"
  [ "$status" -eq 0 ] && [[ "$output" == *"# skip"*busy*25* ]] || {
    echo "a busy reference did not skip with its startup: $output"
    false
  }
  FIGURE=1400 VBW_TIMED_STARTUP_MS=20 run bats --tap "$f"
  [ "$status" -eq 0 ] && [[ "$output" != *"# skip"* ]] && [[ "$output" == *"ok 1 busy"* ]] || {
    echo "a startup at 20 ms was not judged: $output"
    false
  }
}

@test "R356 helper: each nominal is a pinned constant with its machine, date, spread over ten or more runs and the never-pinned rule" {
  local n
  [ -f "$H" ] || {
    echo "no tests/timed-helper.bash"
    false
  }
  for n in TIMED_PROCESS_CPU_NOMINAL_MS TIMED_PROCESS_WALL_NOMINAL_MS TIMED_JQ_WALL_NOMINAL_MS; do
    grep -qE "^$n=[0-9]+(\.[0-9]+)?$" "$H" || {
      echo "no pinned $n"
      false
    }
  done
  grep -q 'M1 Max' "$H" || {
    echo "the nominal machine is not named"
    false
  }
  grep -qE '20[0-9][0-9]-[01][0-9]-[0-3][0-9]' "$H" || {
    echo "the measure is not dated"
    false
  }
  grep -qE '(^|[^0-9])[1-9][0-9]+ runs' "$H" || {
    echo "no spread over ten or more runs"
    false
  }
  grep -qi 'never pinned' "$H" || {
    echo "the rule that another machine's figure is recorded, never pinned, is not stated"
    false
  }
  ! grep -qE '^NOMINAL_MS=' "$H" || {
    echo "the bench's NOMINAL_MS is copied, not read"
    false
  }
}

@test "R356 helper: the reference fixtures are built once per file under BATS_FILE_TMPDIR, with a git repository holding ignored entries, and read nothing of HOME or the session" {
  local repo
  use_helper
  export BATS_FILE_TMPDIR="$TEST_ROOT/file tmp"
  mkdir -p "$BATS_FILE_TMPDIR"
  touch "$TEST_ROOT/before"
  timed_setup
  [ -d "$BATS_FILE_TMPDIR/timed-reference" ] || {
    echo "nothing built under BATS_FILE_TMPDIR/timed-reference"
    false
  }
  repo=$(find "$BATS_FILE_TMPDIR/timed-reference" -maxdepth 3 -name .git | head -n 1)
  [ -n "$repo" ] || {
    echo "no git repository in the reference fixtures"
    false
  }
  git -C "$(dirname "$repo")" status --ignored --porcelain | grep -q '^!! ' || {
    echo "the reference repository holds no ignored entry for the walk"
    false
  }
  [ -z "$(find "$HOME" "$PROJECT" -newercm "$TEST_ROOT/before")" ] || {
    echo "timed_setup wrote outside BATS_FILE_TMPDIR:"
    find "$HOME" "$PROJECT" -newercm "$TEST_ROOT/before"
    false
  }
  ! grep -vE '^[[:space:]]*#' "$H" | grep -qE '\$\{?HOME|CLAUDE_|curl |wget ' || {
    echo "the helper reads HOME, a Claude session variable or the network"
    false
  }
}

# R356 (P281): the timed files moved onto the helper keep no copy of the judging code.

# moved FILE KIND UNIT: FILE loads the helper, builds its fixtures, declares KIND and UNIT,
# pairs each run with a reference, and keeps no reference, judge or once-per-file ratio.
moved() {
  local f="$REPO_ROOT/tests/$1"
  grep -qx 'load timed-helper' "$f" || {
    echo "$1 does not load timed-helper"
    return 1
  }
  grep -q 'timed_setup' "$f" || {
    echo "$1 builds no reference fixtures"
    return 1
  }
  grep -qE "TIMED_KIND=$2" "$f" || {
    echo "$1 declares no $2 kind"
    return 1
  }
  grep -qE "TIMED_UNIT=$3" "$f" || {
    echo "$1 declares no $3 unit"
    return 1
  }
  grep -qE 'timed_(run|beside)' "$f" || {
    echo "$1 measures no reference beside its runs"
    return 1
  }
  grep -qE '^[[:space:]]*judge ' "$f" || {
    echo "$1 does not call the shared judge"
    return 1
  }
  ! grep -qE '^(reference|judge)\(\)|BATS_FILE_TMPDIR/ratio|NOMINAL_MS=' "$f" || {
    echo "$1 keeps its own reference or judge"
    return 1
  }
}

# code FILE PATTERN: PATTERN is on a line of FILE that is not a comment.
code() { grep -vE '^[[:space:]]*#' "$REPO_ROOT/tests/$1" | grep -qE "$2"; }

@test "R356 runs: tests/timed-big-record.bats judges R329's four cases by the process kind in wall time and R249's by the jq kind, budgets unchanged" {
  local f=timed-big-record.bats
  moved "$f" process wall
  code "$f" 'TIMED_KIND=jq' || {
    echo "R249's cases are not judged by the jq kind"
    false
  }
  sed -n '/^plans_timed() {/,/^}/p' "$REPO_ROOT/tests/$f" | grep -q 'TIMED_KIND=process' || {
    echo "plans_timed (R329) does not judge by the process kind"
    false
  }
  sed -n '/^plans_timed() {/,/^}/p' "$REPO_ROOT/tests/$f" | grep -q '1500' || {
    echo "R329's 1500 ms budget is gone from plans_timed"
    false
  }
  code "$f" '2500' || {
    echo "R249's 2500 ms budget is gone"
    false
  }
  [ "$(grep -c '^@test .*within 1\.5 s"' "$REPO_ROOT/tests/$f")" -eq 8 ] && [ "$(grep -c '^@test .*within 2\.5 s"' "$REPO_ROOT/tests/$f")" -eq 1 ] || {
    echo "the R249 and R329 cases or their budgets changed"
    false
  }
}

@test "R356 runs: tests/timed-reads-ignored.bats judges R328's extra cost by the process kind in CPU time against 100 ms" {
  local f=timed-reads-ignored.bats
  moved "$f" process cpu
  grep -qx 'BUDGET_MS=100' "$REPO_ROOT/tests/$f" || {
    echo "R328's 100 ms budget changed"
    false
  }
}

@test "R356 stops: tests/timed-proof-stop.bats judges every stop by the process kind in wall time, its reference read just before the signal and just after the exit, the grace and polls fixed, 5000 ms unchanged" {
  local f=timed-proof-stop.bats p="$REPO_ROOT/tests/timed-proof-stop.bats"
  moved "$f" process wall
  grep -qx 'BUDGET_MS=5000' "$p" || {
    echo "the 5000 ms budget changed"
    false
  }
  code "$f" 'CHECKS_STOP_GRACE' && code "$f" 'lib/checks\.sh' || {
    echo "the fixed part does not read CHECKS_STOP_GRACE from plugin/lib/checks.sh"
    false
  }
  code "$f" 'judge .*BUDGET_MS' || {
    echo "the stop is not judged against BUDGET_MS"
    false
  }
  awk '/^[[:space:]]*#/ { next }
    /timed_beside/ { b[++n] = NR }
    /kill "-\$sig"/ { k = NR }
    /kill -0 "\$PROOF" 2> \/dev\/null \|\| break/ { w = NR }
    END { for (i = 1; i <= n; i++) { if (b[i] < k) pre = 1; if (w && b[i] > w) post = 1 }
      exit !(k && pre && post) }' "$p" || {
    echo "the reference is not read just before the signal and just after the exit"
    false
  }
  [ "$(grep -c '^@test "R325: ' "$p")" -eq 7 ] && [ "$(grep -c '^@test "R334: ' "$p")" -eq 8 ] || {
    echo "the R325 and R334 cases changed"
    false
  }
}

@test "R356 jq kind: tests/timed-big-milestone.bats, timed-guard-script.bats and timed-loop-next.bats judge by the jq kind through the shared helper, budgets unchanged" {
  moved timed-big-milestone.bats jq cpu
  moved timed-guard-script.bats jq cpu
  moved timed-loop-next.bats jq cpu
  grep -qx 'BUDGET_MS=1922' "$REPO_ROOT/tests/timed-loop-next.bats" && grep -qx 'BASELINE_MS=2746' "$REPO_ROOT/tests/timed-loop-next.bats" || {
    echo "R327's budget or baseline changed"
    false
  }
  code timed-big-milestone.bats 'judge .* 5000 ' && code timed-guard-script.bats 'judge .* 5000 ' || {
    echo "the 5000 ms budgets of R268 and R273 changed"
    false
  }
}

# R361 (T365): a case whose kind is not known before it runs is timed by its split. The
# kernel, with VBW_TIMES_FILE set, writes as it exits one line "SHELL CHILDREN": its own
# shell's CPU and its child processes' CPU, in ms. TIMED_KIND=split (CPU only): MEASURE
# prints "SHELL CHILDREN" last and calls timed_beside, which reads the shell reference (a
# fixed workload of the shell's own work, starting no process; stand-in VBW_TIMED_SHELL_MS,
# nominal TIMED_SHELL_CPU_NOMINAL_MS) and the process one beside each run. The figure is
# SHELL + CHILDREN, judged against the reference of the larger share, and the verdict
# line ends "; shell S ms (P%), children C ms (Q%)".

@test "R361 kernel: with VBW_TIMES_FILE set, a vbw command writes as it exits its own shell's CPU and its children's CPU; unset, nothing is written" {
  vbw_git_project
  "$VBW" init > /dev/null
  VBW_TIMES_FILE="$TEST_ROOT/times.log" "$VBW" status > /dev/null
  [ -f "$TEST_ROOT/times.log" ] && [ "$(wc -l < "$TEST_ROOT/times.log" | tr -d ' ')" -eq 1 ] || {
    echo "not one line: $(cat "$TEST_ROOT/times.log" 2> /dev/null)"
    false
  }
  grep -qE '^[0-9]+(\.[0-9]+)? [0-9]+(\.[0-9]+)?$' "$TEST_ROOT/times.log" || {
    echo "not 'SHELL CHILDREN' in ms: $(cat "$TEST_ROOT/times.log")"
    false
  }
  "$VBW" status > /dev/null
  [ "$(wc -l < "$TEST_ROOT/times.log" | tr -d ' ')" -eq 1 ] || {
    echo "a vbw without VBW_TIMES_FILE wrote its times"
    false
  }
}

@test "R361 split: a split case's verdict line names the shell's own CPU and its children's, each with its share, and it is judged by the reference of the larger share" {
  use_helper
  export VBW_TIMED_PROCESS_MS=200 VBW_TIMED_SHELL_MS=30
  TIMED_PROCESS_CPU_NOMINAL_MS=100 TIMED_SHELL_CPU_NOMINAL_MS=20
  TIMED_KIND=split TIMED_UNIT=cpu
  shell_heavy() {
    timed_beside
    printf '900 500\n'
  }
  run judge "c" 1500 0 shell_heavy
  [ "$status" -eq 0 ] && [[ "$output" == "c: 1400"*" ms pass; reference 30"*" ms shell cpu, nominal 20 ms, ratio 1.50; "* ]] \
    && [[ "$output" == *"; shell 900"*" ms (64%), children 500"*" ms (36%)" ]] || {
    echo "shell share larger: status $status: $output"
    false
  }
  children_heavy() {
    timed_beside
    printf '500 900\n'
  }
  run judge "c" 1500 0 children_heavy
  [ "$status" -eq 0 ] && [[ "$output" == "c: 1400"*" ms pass; reference 200"*" ms process cpu, nominal 100 ms, ratio 2.00; "* ]] \
    && [[ "$output" == *"; shell 500"*" ms (36%), children 900"*" ms (64%)" ]] || {
    echo "children's share larger: status $status: $output"
    false
  }
}

@test "R361 shell kind: the shell reference is a fixed workload of the shell's own work that starts no process, its CPU nominal pinned from the nominal Mac with the date and a spread over ten or more runs" {
  grep -qE '^TIMED_SHELL_CPU_NOMINAL_MS=[0-9]+(\.[0-9]+)?$' "$H" || {
    echo "no pinned TIMED_SHELL_CPU_NOMINAL_MS"
    false
  }
  grep -qiE 'shell CPU: [0-9.]+ to [0-9.]+ ms, median [0-9.]+ over [1-9][0-9]+ runs' "$H" || {
    echo "the shell CPU nominal's spread, median and ten or more runs are not stated"
    false
  }
  use_helper
  timed_setup
  [ -f "$BATS_FILE_TMPDIR/timed-reference/shell.sh" ] || {
    echo "timed_setup builds no shell workload"
    false
  }
  run env PATH=/nonexistent /bin/bash "$BATS_FILE_TMPDIR/timed-reference/shell.sh"
  [ "$status" -eq 0 ] || {
    echo "the shell workload starts a program: $output"
    false
  }
}

@test "R361 runs: tests/timed-kernel-git.bats judges R326 by the split kind in CPU time from the kernel's own split, each of its 10 proofs beside the references, against 60% of 2960 ms" {
  local f=timed-kernel-git.bats
  moved "$f" split cpu
  grep -qx 'BASELINE_MS=2960' "$REPO_ROOT/tests/$f" && grep -qx 'RUNS=10' "$REPO_ROOT/tests/$f" || {
    echo "R326's baseline or run count changed"
    false
  }
  code "$f" '0\.6' || {
    echo "R326's 60% share is gone"
    false
  }
  code "$f" 'VBW_TIMES_FILE' || {
    echo "R326's proofs are not measured by the kernel's own split"
    false
  }
}
