#!/usr/bin/env bats
# R233 (T204, L1): the per-step measure of one Bash guard call. VBW_BENCH_STEPS=1 makes
# tools/bench-hooks.sh print, instead of judging cases, one table of CPU ms per call
# (cpu_pair's method, over VBW_BENCH_RUNS runs) for the steps a guard call is made of:
# sh startup, jq startup (jq -n empty), program compile alone (the guard program over
# empty inputs), program run (the whole hooks.json command), and the reference call;
# one column per input (git, npm, big, interp). The same table is produced on this Mac,
# in both Linux images (tools/test-linux.sh -- env VBW_BENCH_STEPS=1 ...) and on GitHub's
# three runners by the workflow_dispatch job .github/workflows/bench-steps.yml, so the
# step that costs more on Linux than the reference is named with figures.

load helper

setup() {
  vbw_setup
  BENCH="$REPO_ROOT/tools/bench-hooks.sh"
}
teardown() { vbw_teardown; }

# row LABEL: the table row starting with LABEL, from $output.
row() { printf '%s\n' "$output" | grep -E "^$1( |\t)"; }

@test "R233: VBW_BENCH_STEPS=1 prints one table with the five steps as rows and the four inputs as columns, each cell CPU ms per call, and judges no case" {
  run env VBW_BENCH_STEPS=1 VBW_BENCH_RUNS=2 VBW_HOOK_BUDGET_MS=100000 VBW_STATUSLINE_BUDGET_MS=100000 bash "$BENCH"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^step\b.*\bgit\b.*\bnpm\b.*\bbig\b.*\binterp\b' || { echo "no header row naming the four inputs:"; echo "$output"; false; }
  local label
  for label in 'sh startup' 'jq startup' 'program compile' 'program run' 'reference'; do
    [ -n "$(row "$label")" ] || { echo "no row for $label:"; echo "$output"; false; }
    [ "$(row "$label" | grep -oE '(^|[[:space:]])[0-9]+\.[0-9]([[:space:]]|$)' | wc -l | tr -d ' ')" -ge 4 ] \
      || { echo "the $label row has fewer than four ms figures: $(row "$label")"; false; }
  done
  [[ "$output" != *"guard (git):"* ]] || { echo "a case was judged in step mode"; false; }
  [[ "$output" != *": OVER"* ]]
}

@test "R233: the step table names its method: CPU ms per call over the bench's runs, the runs stated" {
  run env VBW_BENCH_STEPS=1 VBW_BENCH_RUNS=2 VBW_HOOK_BUDGET_MS=100000 VBW_STATUSLINE_BUDGET_MS=100000 bash "$BENCH"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"CPU ms per call"* ]] || { echo "$output"; false; }
  [[ "$output" =~ (^|[^0-9])2\ runs ]] || { echo "the runs are not stated:"; echo "$output"; false; }
}

@test "R233: a workflow_dispatch job runs the step table on macos-latest, ubuntu-latest and ubuntu-26.04, and never on a pull request" {
  local wf="$REPO_ROOT/.github/workflows/bench-steps.yml"
  [ -f "$wf" ] || { echo "no $wf"; false; }
  grep -q 'workflow_dispatch' "$wf"
  ! grep -qE '^\s*(pull_request|push):' "$wf" || { echo "the job runs on push or pull_request"; false; }
  grep -q 'macos-latest' "$wf" && grep -q 'ubuntu-latest' "$wf" && grep -q 'ubuntu-26.04' "$wf" || { echo "the three runners are not all named"; false; }
  grep -q 'VBW_BENCH_STEPS=1' "$wf" || { echo "the job does not set VBW_BENCH_STEPS=1"; false; }
  grep -q 'tools/bench-hooks.sh' "$wf"
  grep -q 'jq --version' "$wf" || { echo "the job does not print jq's version, so the table cannot be read against it"; false; }
}

# R243 (T212): the step table splits one guard call finely enough to single out the step
# whose cost is Linux-only. Beside the gross startup rows, each net row (startup subtracted)
# carries its quotient to the reference run in parentheses: the hook command's shell prelude
# alone (the part before jq), the guard program compiled with no input, the guard over each
# input with the record read, the reference compiled alone and the reference run.

# cells ROW: the row's cells after its label, as 'N.N (Q.QQ)' pairs or bare figures.
cells() { row "$1" | head -1 | sed -E "s/^$1[[:space:]]+//"; }

@test "R243: the table has the net rows shell prelude, program compile, program run, reference compile and reference run, each with four figures and four quotients" {
  run env VBW_BENCH_STEPS=1 VBW_BENCH_RUNS=2 VBW_HOOK_BUDGET_MS=100000 VBW_STATUSLINE_BUDGET_MS=100000 bash "$BENCH"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local label
  for label in 'shell prelude' 'program compile' 'program run' 'reference compile' 'reference run'; do
    [ -n "$(row "$label")" ] || { echo "no row for $label:"; echo "$output"; false; }
    [ "$(cells "$label" | grep -oE '(^|[[:space:]])-?[0-9]+\.[0-9]+ \([0-9]+\.[0-9]{2}\)' | wc -l | tr -d ' ')" -ge 4 ] \
      || { echo "the $label row has fewer than four 'ms (quotient)' cells: $(row "$label")"; false; }
  done
  for label in 'sh startup' 'jq startup'; do
    [ -z "$(cells "$label" | grep -oE '\([0-9]+\.[0-9]{2}\)')" ] || { echo "the gross $label row carries a quotient: $(row "$label")"; false; }
  done
}

@test "R243: the reference run's quotient is 1.00 by definition, and the method line says the net rows subtract the startup and name their quotient to the reference run" {
  run env VBW_BENCH_STEPS=1 VBW_BENCH_RUNS=2 VBW_HOOK_BUDGET_MS=100000 VBW_STATUSLINE_BUDGET_MS=100000 bash "$BENCH"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(cells 'reference run' | grep -oE '\([0-9]+\.[0-9]{2}\)' | sort -u)" = "(1.00)" ] || { echo "the reference run row is not its own unit: $(row 'reference run')"; false; }
  [[ "$output" == *"net of"*"startup"* ]] || { echo "the method line does not say the net rows subtract the startup:"; echo "$output"; false; }
  [[ "$output" == *"quotient"* ]] || { echo "the method line does not name the quotient:"; echo "$output"; false; }
}

# R243 (compile split, bench-steps.yml run 41317320402): jq drops a definition nothing calls
# before it generates code, and the guard calls every one of its own. A reference that called
# one definition in four compiled for a third of the guard's time, so the quotient it
# normalised was not the guard's: the reference calls at least four of every five.
@test "R243: the reference program calls at least four in five of its definitions, as the guard calls its own, so it compiles as much as the guard does" {
  local dir="$TEST_ROOT/ref" defs called name
  mkdir -p "$dir"
  VBW_BENCH_REFERENCE=program bash "$BENCH" > "$dir/reference.jq" || { echo "the bench did not print its reference program (VBW_BENCH_REFERENCE=program, R357)"; false; }
  defs=$(grep -c '^def ' "$dir/reference.jq")
  called=0
  for name in $(sed -n -E 's/^def ([a-z0-9_]+)\(.*/\1/p' "$dir/reference.jq"); do
    if grep -v '^def ' "$dir/reference.jq" | grep -qE "(^|[^a-z0-9_])$name\("; then called=$((called + 1)); fi
  done
  [ "$defs" -gt 0 ] || { echo "no definitions"; false; }
  [ "$((called * 5))" -ge "$((defs * 4))" ] || { echo "the reference calls $called of its $defs definitions"; false; }
}

# R302 (T283): the compile split times the Bash guard as a hook call compiles it: guard-bash.jq
# with every file it includes, read from its include lines, and every program it times compiles.
# Each row's label names the files it compiles; a program that does not compile is never timed.

# includes FILE: the module files FILE includes, one per line, as NAME.jq.
includes() { sed -n -E 's/^include "([a-z0-9_-]+)".*/\1.jq/p' "$1"; }

# plugin_copy DIR: the bench's inputs (hooks and lib) of the shipped plugin, copied into DIR.
plugin_copy() {
  mkdir -p "$1"
  cp -R "$PLUGIN_ROOT/hooks" "$PLUGIN_ROOT/lib" "$1/"
}

# compile_split [PLUGIN]: the compile split table, one run per row, of the shipped plugin or PLUGIN.
compile_split() {
  run env VBW_BENCH_STEPS=compile VBW_BENCH_RUNS=1 VBW_BENCH_PLUGIN_ROOT="${1:-$PLUGIN_ROOT}" VBW_HOOK_BUDGET_MS=100000 VBW_STATUSLINE_BUDGET_MS=100000 bash "$BENCH"
}

# guard_rows_name GUARD: every guard row of $output, (a) to (d), names guard-bash.jq and each
# include of GUARD; row (e), the modules alone, names each include.
guard_rows_name() {
  local label f line
  for label in '(a)' '(b)' '(c)' '(d)' '(e)'; do
    line=$(printf '%s\n' "$output" | grep -F -- "$label " | head -1)
    [ -n "$line" ] || { echo "no row $label:"; echo "$output"; return 1; }
    if [ "$label" != '(e)' ]; then
      [[ "$line" == *guard-bash.jq* ]] || { echo "row $label does not name guard-bash.jq: $line"; return 1; }
    fi
    for f in $(includes "$1"); do
      [[ "$line" == *"$f"* ]] || { echo "row $label does not name $f: $line"; return 1; }
    done
  done
}

@test "R302: every guard row of the compile split names guard-bash.jq and each file it includes, programs.jq among them, and the run exits 0" {
  compile_split
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  includes "$PLUGIN_ROOT/hooks/guard-bash.jq" | grep -qx 'programs.jq' || { echo "the guard no longer includes programs.jq"; false; }
  guard_rows_name "$PLUGIN_ROOT/hooks/guard-bash.jq"
}

@test "R302: the step table's program compile row names the same files: guard-bash.jq and each file it includes" {
  run env VBW_BENCH_STEPS=1 VBW_BENCH_RUNS=1 VBW_HOOK_BUDGET_MS=100000 VBW_STATUSLINE_BUDGET_MS=100000 bash "$BENCH"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local line f
  line=$(row 'program compile')
  [[ "$line" == *guard-bash.jq* ]] || { echo "the program compile row does not name guard-bash.jq: $line"; false; }
  for f in $(includes "$PLUGIN_ROOT/hooks/guard-bash.jq"); do
    [[ "$line" == *"$f"* ]] || { echo "the program compile row does not name $f: $line"; false; }
  done
}

@test "R302: the guard's files are read from its include lines: a guard with one more include, whose definition it calls, compiles in every guard row and each row names it" {
  local p="$TEST_ROOT/plugin"
  plugin_copy "$p"
  printf 'def bench_extra_probe: empty;\n' > "$p/hooks/extra.jq"
  perl -0pi -e 's/(include "programs" \{search: "\.\/"\};\n)/$1include "extra" {search: ".\/"};\n/; s/\nrun, "vbw-guard-done"\s*\z/\nrun, "vbw-guard-done", bench_extra_probe\n/' "$p/hooks/guard-bash.jq"
  grep -q 'include "extra"' "$p/hooks/guard-bash.jq" && grep -q 'bench_extra_probe$' "$p/hooks/guard-bash.jq" || { echo "the fixture guard was not changed"; false; }
  # jq exits 3 on a compile error only; the guard over empty inputs may stop otherwise.
  local code=0
  jq -nc --rawfile glance /dev/null --arg root x --arg dir x --arg open 0 -f "$p/hooks/guard-bash.jq" /dev/null /dev/null > /dev/null 2>&1 || code=$?
  [ "$code" -ne 3 ] || { echo "the fixture guard does not compile"; false; }
  compile_split "$p"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  guard_rows_name "$p/hooks/guard-bash.jq"
}

@test "R302: a timed program that does not compile is never timed: the bench exits non-zero naming the row and jq's error, in the compile split and in the step table" {
  local p="$TEST_ROOT/plugin"
  plugin_copy "$p"
  printf '\ndef bench_broken: (;\n' >> "$p/hooks/programs.jq"
  compile_split "$p"
  [ "$status" -ne 0 ] || { echo "the compile split passed with a program that does not compile:"; echo "$output"; false; }
  [[ "$output" == *"(a)"* ]] || { echo "the failing row is not named:"; echo "$output"; false; }
  [[ "$output" == *"syntax error"* ]] || { echo "jq's error is not shown:"; echo "$output"; false; }
  ! printf '%s\n' "$output" | grep -E '^\(a\) ' | grep -qE '[[:space:]][0-9]+\.[0-9]$' || { echo "row (a) was timed:"; echo "$output"; false; }
  run env VBW_BENCH_STEPS=1 VBW_BENCH_RUNS=1 VBW_HOOK_BUDGET_MS=100000 VBW_STATUSLINE_BUDGET_MS=100000 VBW_BENCH_PLUGIN_ROOT="$p" bash "$BENCH"
  [ "$status" -ne 0 ] || { echo "the step table passed with a program that does not compile:"; echo "$output"; false; }
  [[ "$output" == *"program compile"* ]] && [[ "$output" == *"syntax error"* ]] || { echo "the step table does not name the row and jq's error:"; echo "$output"; false; }
}
