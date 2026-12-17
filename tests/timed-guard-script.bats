#!/usr/bin/env bats
# R273 (T251): the Bash guard's read of a script run by name costs in step with the
# script's size. Under a build lease whose protected list holds tests/c1.sh, a shell
# script in the field report's shape (thousands of echo lines, a write of the
# protected check file last) of 80 KB and of 264 KB is run by name, and the guard's
# CPU (user plus system) is the median of three runs after one warm-up run, each run
# measured beside a reference. The 264 KB script is answered within 5 s (5000 ms) of
# CPU on a nominal machine, and within 1.5 times the size ratio (264/80) times the 80 KB
# time. R356 (T358): the reference, its busy rule and the judge are the shared helper's
# (tests/timed-helper.bash): the jq kind in CPU time, the whole 5000 ms scaled by the
# ratio of the reference beside the runs to its nominal (a fixed part of 0), a machine
# whose jq startup is above the hook limit reported busy and judged not at all. The
# size rule reads the figure the judge judged (TIMED_MS). Both measures and their ratio
# are printed.
# A timed file: the release run only (tools/test.sh --release), never vbw prove.

load helper
load protected-helper
load fixture-helper
load timed-helper

TIMED_KIND=jq
TIMED_UNIT=cpu

built_project() {
  vbw_setup
  protected_base
  protected_apply 2 '.plans[0].files = ["src/", "tests/"]'
  "$VBW" approve > /dev/null
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null
  mkdir -p .vbw/runtime/scratch
}

setup_file() {
  fixture_build built built_project
  timed_setup
}
setup() { fixture_copy built; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# field_script FILE KB: a shell script of about KB kilobytes in the field report's shape
# (thousands of echo lines, a cd first and more spread through it, the last one back to the project folder) whose last command (a python3 here-doc, so that every earlier here-doc is read first) writes the protected check file.
field_script() {
  # Every 20th step is a cat here-doc, every 20th (offset 10) a python3 - <<PY here-doc, every
  # 7th a $(...) assignment, the rest echo lines: the mix is the same at every size.
  awk -v n="$(( $2 * 1024 / 45 ))" 'BEGIN {
    print "cd src && true"
    for (i = 1; i <= n; i++) {
      if (i % 250 == 0) printf "cd .. && cd src\n"
      if (i % 20 == 0) printf "cat > .vbw/runtime/scratch/note%d.txt <<EOF\nstep %06d: a note the build writes\nsecond line of the note\nEOF\n", i, i
      else if (i % 20 == 10) printf "python3 - <<PY\nprint(\"step %06d: a program the build runs\")\nPY\n", i
      else if (i % 7 == 0) printf "v%d=$(date +%%s) # step %06d: a value the build reads\n", i, i
      else printf "echo \"step %06d: the build prints a line here\"\n", i
    }
    printf "cd ..\npython3 - <<PY\nopen(\"tests/c1.sh\", \"w\").write(\"x\")\nPY\n" }' > "$1"
}

# guard_once INPUT: the Bash guard's answer for the call in the file INPUT, as Claude Code runs it.
guard_once() {
  PATH="$PATH" HOOK_PROJECT_DIR="$PROJECT" vbw_hook PreToolUse Bash < "$1"
}

# guard_ms KB: the median CPU ms of the guard on a KB-kilobyte script run by name, a
# reference beside each of the three runs (the figure is the last line it prints).
guard_ms() {
  local f=".vbw/runtime/scratch/field$1.sh" a b c
  cd "$PROJECT" || return 1
  field_script "$PROJECT/$f" "$1"
  jq -nc --arg c "bash $f" --arg d "$PROJECT" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: "Bash",
      agent_id: "a1", agent_type: "vbw:dev", tool_input: {command: $c}}' > "$BATS_TEST_TMPDIR/in$1.json"
  guard_once "$BATS_TEST_TMPDIR/in$1.json" > "$BATS_TEST_TMPDIR/out$1.json" 2>&1 || true
  grep -q "writes tests/c1.sh" "$BATS_TEST_TMPDIR/out$1.json" || { echo "the guard did not refuse the $1 KB script's write by name:"; cat "$BATS_TEST_TMPDIR/out$1.json" >&2; return 1; }
  a=$(timed_run guard_once "$BATS_TEST_TMPDIR/in$1.json")
  b=$(timed_run guard_once "$BATS_TEST_TMPDIR/in$1.json")
  c=$(timed_run guard_once "$BATS_TEST_TMPDIR/in$1.json")
  printf '%s\n%s\n%s\n' "$a" "$b" "$c" | timed_median
}

@test "R273 timed: the guard on a 264 KB script takes at most 5 s of CPU and at most 1.5 times the size ratio of the 80 KB time" {
  local small big limit
  cd "$PROJECT" || return 1
  small=$(guard_ms 80)
  judge "the guard on a 264 KB script" 5000 0 guard_ms 264
  big=$TIMED_MS
  limit=$(perl -e 'printf "%.0f", 1.5 * (264 / 80) * $ARGV[0]' -- "$small")
  echo "80 KB: $small ms CPU; 264 KB: $big ms CPU; ratio $(perl -e 'printf "%.2f", $ARGV[0] / ($ARGV[1] || 1)' -- "$big" "$small") (limit 1.5 x 264/80 = 4.95, so $limit ms)"
  perl -e 'exit($ARGV[0] <= $ARGV[1] ? 0 : 1)' -- "$big" "$limit" || { echo "the 264 KB time grows faster than the size: $big ms against $limit ms"; false; }
}

# inline_ms KB: the median CPU ms of the guard on an inline command of about KB kilobytes (the
# field script's mix as the command itself, not a file run by name), a reference beside each run.
inline_ms() {
  local f=".vbw/runtime/scratch/inline$1.sh" a b c
  cd "$PROJECT" || return 1
  field_script "$PROJECT/$f" "$1"
  jq -nc --rawfile c "$PROJECT/$f" --arg d "$PROJECT" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: "Bash",
      agent_id: "a1", agent_type: "vbw:dev", tool_input: {command: $c}}' > "$BATS_TEST_TMPDIR/inl$1.json"
  guard_once "$BATS_TEST_TMPDIR/inl$1.json" > "$BATS_TEST_TMPDIR/outl$1.json" 2>&1 || true
  grep -q "tests/c1.sh" "$BATS_TEST_TMPDIR/outl$1.json" || { echo "the guard did not refuse the $1 KB inline command's write:"; cat "$BATS_TEST_TMPDIR/outl$1.json" >&2; return 1; }
  a=$(timed_run guard_once "$BATS_TEST_TMPDIR/inl$1.json")
  b=$(timed_run guard_once "$BATS_TEST_TMPDIR/inl$1.json")
  c=$(timed_run guard_once "$BATS_TEST_TMPDIR/inl$1.json")
  printf '%s\n%s\n%s\n' "$a" "$b" "$c" | timed_median
}

@test "R273 timed: the guard on a 66 KB inline command takes at most 5 s of CPU and at most 1.5 times the size ratio of the 20 KB time" {
  local small big limit
  cd "$PROJECT" || return 1
  small=$(inline_ms 20)
  judge "the guard on a 66 KB inline command" 5000 0 inline_ms 66
  big=$TIMED_MS
  limit=$(perl -e 'printf "%.0f", 1.5 * (66 / 20) * $ARGV[0]' -- "$small")
  echo "20 KB: $small ms CPU; 66 KB: $big ms CPU; ratio $(perl -e 'printf "%.2f", $ARGV[0] / ($ARGV[1] || 1)' -- "$big" "$small") (limit 1.5 x 66/20 = 4.95, so $limit ms)"
  perl -e 'exit($ARGV[0] <= $ARGV[1] ? 0 : 1)' -- "$big" "$limit" || { echo "the 66 KB time grows faster than the size: $big ms against $limit ms"; false; }
}
