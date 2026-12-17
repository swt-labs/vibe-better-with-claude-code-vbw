#!/usr/bin/env bats
# R357 (T364; docs/guards.md, Budget): an agent in a build or fix run can run
# tools/bench-hooks.sh, so a Dev who changes the guard's speed measures it itself.
# Under a lease the Bash guard reads a script run by name that changed since the run
# started (R255) and refuses a write it cannot place: a path through a variable, or one
# outside the project. The bench therefore writes only plain paths under
# .vbw/runtime/scratch/bench-hooks/ of the folder it runs in (the project's root; the
# one place a build or fix agent writes besides its plan files), never in TMPDIR, and
# removes that folder when it ends, fails or is stopped. A second bench in the same
# project waits for the one running (its process id in the folder's pid file), so two
# never share the folder, and a folder whose bench is gone is taken over. The reference
# program and document are printed (VBW_BENCH_REFERENCE=program or document), never
# written to a folder the caller names: VBW_BENCH_REFERENCE_FILES is refused, naming the
# scratch folder. L1: the shipped hooks.json command run as Claude Code runs it, for a
# workflow-subagent under a build lease, and the bench run from that project, whose path
# holds a space, with injected measures where a case needs a verdict.

load helper
load fixture-helper

# leased_project: a git project under a build run (files src/pay.py, no protected check
# file), as the bench's own record is, holding an untracked copy of the bench: a script
# changed since the run started, which the guard reads in full.
leased_project() {
  vbw_setup
  vbw_git_project
  mkdir -p .vbw tools src
  jq -nc --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{schema: 4, lease: {run: "build-1", kind: "build", session: "s1", started_at: $t, files: ["src/pay.py"]}, protected: [], checks: []}' > .vbw/record.json
  cp "$REPO_ROOT/tools/bench-hooks.sh" tools/bench-hooks.sh
}

setup_file() {
  fixture_build leased leased_project
  # The logging git is made once for the file (macOS checks a new executable on its
  # first run); setup links it into each case.
  GIT_LOG_STUB="$BATS_FILE_TMPDIR/git"
  export GIT_LOG_STUB
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$GIT_LOG"\nexec "%s" "$@"\n' "$(command -v git)" > "$GIT_LOG_STUB"
  chmod +x "$GIT_LOG_STUB"
}
setup() {
  fixture_copy leased
  mkdir -p "$TEST_ROOT/tmp" "$TEST_ROOT/shim"
  ln -s "$GIT_LOG_STUB" "$TEST_ROOT/shim/git"
  export GIT_LOG="$TEST_ROOT/git.log"
  : > "$GIT_LOG"
}
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# call COMMAND: the Bash guard's answer for a workflow-subagent's COMMAND under the
# build lease, in ANSWER, and its reason in REASON.
call() {
  ANSWER=$(jq -nc --arg c "$1" --arg d "$PROJECT" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: "Bash",
      agent_id: "a1", agent_type: "workflow-subagent", tool_input: {command: $c}}' | vbw_hook PreToolUse Bash 2> "$TEST_ROOT/err")
  REASON=$(printf '%s' "$ANSWER" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty')
}

# bench VAR=VALUE...: the project's bench, run from the project with the shipped plugin,
# its limits out of reach and TMPDIR an empty folder of the case; STATUS and OUT.
bench_run() {
  STATUS=0
  OUT=$(env TMPDIR="$TEST_ROOT/tmp" VBW_BENCH_PLUGIN_ROOT="$PLUGIN_ROOT" VBW_BENCH_RUNS=1 \
    VBW_HOOK_BUDGET_MS=100000 VBW_STATUSLINE_BUDGET_MS=100000 "$@" bash tools/bench-hooks.sh 2>&1) || STATUS=$?
}

# nothing_left: no file of the bench is left under .vbw/runtime/scratch/ or in TMPDIR.
nothing_left() {
  [ -z "$(find .vbw/runtime/scratch -mindepth 1 -print 2> /dev/null | head -n 1)" ] || {
    echo "left under .vbw/runtime/scratch:"
    find .vbw/runtime/scratch -mindepth 1
    return 1
  }
  [ -z "$(find "$TEST_ROOT/tmp" -mindepth 1 -print | head -n 1)" ] || {
    echo "written to TMPDIR:"
    find "$TEST_ROOT/tmp" -mindepth 1
    return 1
  }
}

# wait_for TEST: TEST (a function) succeeds within 30 s, polled every 0.05 s; else fail.
wait_for() {
  local i
  for ((i = 0; i < 600; i++)); do
    "$1" && return 0
    sleep 0.05
  done
  echo "waited 30 s for $1"
  return 1
}
holder_folder() { [ -f .vbw/runtime/scratch/bench-hooks/pid ]; }
second_waits() { grep -q "$HOLDER" "$TEST_ROOT/second.out" 2> /dev/null; }

@test "R357 guard: under a build lease the Bash guard reads tools/bench-hooks.sh, changed since the run started, and refuses none of its writes for a workflow-subagent" {
  # The guard reads the file: the same bench with one write through a variable is refused.
  {
    cat tools/bench-hooks.sh
    printf 'printf x > "$work/extra.txt"\n'
  } > tools/bench-probe.sh
  call 'bash tools/bench-probe.sh'
  [[ "$ANSWER" == *'"deny"'* ]] || {
    echo "the guard did not read the script: $ANSWER"
    false
  }
  call 'bash tools/bench-hooks.sh'
  [ -z "$ANSWER" ] || {
    echo "refused: $REASON"
    false
  }
  call "VBW_BENCH_ONLY='guard (git):' VBW_BENCH_RUNS=1 bash tools/bench-hooks.sh"
  [ -z "$ANSWER" ] || {
    echo "refused: $REASON"
    false
  }
  [ ! -s "$TEST_ROOT/err" ] || {
    echo "the hook wrote to stderr:"
    cat "$TEST_ROOT/err"
    false
  }
}

@test "R357 run: from a project under a build lease whose path holds a space, the bench measures its reference and a guard case in .vbw/runtime/scratch/bench-hooks, calls no mktemp, writes nothing to TMPDIR and leaves nothing behind" {
  ! grep -vE '^[[:space:]]*#' tools/bench-hooks.sh | grep -q 'mktemp' || {
    echo "the bench still calls mktemp:"
    grep -n 'mktemp' tools/bench-hooks.sh
    false
  }
  PATH="$TEST_ROOT/shim:$PATH" bench_run VBW_BENCH_ONLY='guard (git):'
  [ "$STATUS" -eq 0 ] || {
    echo "$OUT"
    false
  }
  printf '%s\n' "$OUT" | grep -q '^reference: ' || {
    echo "no reference line: $OUT"
    false
  }
  printf '%s\n' "$OUT" | grep -qE '^guard \(git\): -?[0-9.]+ ms own CPU per call' || {
    echo "no guard (git) line: $OUT"
    false
  }
  # The bench's own project (git init) is made in its folder under the scratch folder.
  grep -E '(^| )init( |$)' "$GIT_LOG" | grep -q '\.vbw/runtime/scratch/bench-hooks' || {
    echo "the bench made its project elsewhere:"
    cat "$GIT_LOG"
    false
  }
  nothing_left
}

@test "R357 stop: a bench that fails or is stopped removes its folder under .vbw/runtime/scratch" {
  # It fails: an injected measure of the git case over its budget, twice.
  printf 'startup\t3.0\t3.0\nreference\t3.0\t31.9\nguard (git)\t3.0\t100.0\nreference beside guard (git)\t3.0\t31.9\n' > "$TEST_ROOT/times.tsv"
  STATUS=0
  OUT=$(env TMPDIR="$TEST_ROOT/tmp" VBW_BENCH_PLUGIN_ROOT="$PLUGIN_ROOT" VBW_BENCH_RUNS=1 VBW_BENCH_TIMES="$TEST_ROOT/times.tsv" \
    VBW_BENCH_ONLY='guard (git):' bash tools/bench-hooks.sh 2>&1) || STATUS=$?
  [ "$STATUS" -eq 1 ] && [[ "$OUT" == *'guard (git): '*'OVER'* ]] || {
    echo "status $STATUS: $OUT"
    false
  }
  nothing_left
  # It is stopped (TERM) while it measures.
  TMPDIR="$TEST_ROOT/tmp" VBW_BENCH_PLUGIN_ROOT="$PLUGIN_ROOT" VBW_BENCH_RUNS=100000 VBW_HOOK_BUDGET_MS=100000 \
    VBW_BENCH_ONLY='guard (git):' bash tools/bench-hooks.sh > "$TEST_ROOT/stopped.out" 2>&1 < /dev/null 3>&- &
  local pid=$!
  wait_for holder_folder || {
    kill -TERM "$pid" 2> /dev/null || true
    wait "$pid" || true
    false
  }
  kill -TERM "$pid"
  wait "$pid" || true
  [ ! -e .vbw/runtime/scratch/bench-hooks ] || {
    echo "the stopped bench left its folder:"
    find .vbw/runtime/scratch/bench-hooks
    cat "$TEST_ROOT/stopped.out"
    false
  }
  nothing_left
}

@test "R357 lock: a second bench in the same project waits for the one running and never writes in its folder; a folder whose bench is gone is taken over" {
  mkdir -p .vbw/runtime/scratch/bench-hooks
  # A running bench stands in: a process of this case, its id in the folder's pid file.
  sleep 600 > /dev/null 2>&1 3>&- &
  HOLDER=$!
  printf '%s\n' "$HOLDER" > .vbw/runtime/scratch/bench-hooks/pid
  TMPDIR="$TEST_ROOT/tmp" VBW_BENCH_PLUGIN_ROOT="$PLUGIN_ROOT" VBW_BENCH_RUNS=1 VBW_HOOK_BUDGET_MS=100000 \
    VBW_STATUSLINE_BUDGET_MS=100000 VBW_BENCH_ONLY='guard (git):' bash tools/bench-hooks.sh > "$TEST_ROOT/second.out" 2>&1 < /dev/null 3>&- &
  local second=$! code=0
  wait_for second_waits || {
    kill "$HOLDER" "$second" 2> /dev/null || true
    false
  }
  grep -qi 'wait' "$TEST_ROOT/second.out" || {
    echo "the second bench does not say it waits: $(cat "$TEST_ROOT/second.out")"
    false
  }
  [ "$(ls -A .vbw/runtime/scratch/bench-hooks)" = pid ] && [ "$(cat .vbw/runtime/scratch/bench-hooks/pid)" = "$HOLDER" ] || {
    echo "the second bench wrote in the running bench's folder:"
    ls -A .vbw/runtime/scratch/bench-hooks
    kill "$HOLDER" "$second" 2> /dev/null || true
    false
  }
  # The holder goes without removing its folder: the waiting bench takes it over and runs.
  kill "$HOLDER"
  wait "$HOLDER" 2> /dev/null || true
  wait "$second" || code=$?
  [ "$code" -eq 0 ] || {
    echo "status $code: $(cat "$TEST_ROOT/second.out")"
    false
  }
  grep -qE '^guard \(git\): ' "$TEST_ROOT/second.out" || {
    echo "the second bench measured nothing: $(cat "$TEST_ROOT/second.out")"
    false
  }
  nothing_left
}

@test "R357 reference: VBW_BENCH_REFERENCE=program and document print the reference program and document and write nothing; VBW_BENCH_REFERENCE_FILES is refused, naming the scratch folder" {
  bench_run VBW_BENCH_REFERENCE_FILES="$TEST_ROOT/ref"
  [ "$STATUS" -ne 0 ] && [[ "$OUT" == *'.vbw/runtime/scratch/'* ]] || {
    echo "not refused naming .vbw/runtime/scratch/: status $STATUS: $OUT"
    false
  }
  [ ! -e "$TEST_ROOT/ref" ] || {
    echo "the bench wrote the folder it was given"
    false
  }
  bench_run VBW_BENCH_REFERENCE=program
  [ "$STATUS" -eq 0 ] && [[ "$OUT" == '# helper 1: '* ]] || {
    echo "status $STATUS: ${OUT:0:300}"
    false
  }
  [ "$(printf '%s\n' "$OUT" | grep -c '^def ')" -eq 185 ] || {
    echo "the program does not hold 185 definitions"
    false
  }
  bench_run VBW_BENCH_REFERENCE=document
  [ "$STATUS" -eq 0 ] && printf '%s' "$OUT" | jq -e 'type == "object" and (.checks | length) == 330' > /dev/null || {
    echo "status $STATUS: ${OUT:0:300}"
    false
  }
  nothing_left
}
