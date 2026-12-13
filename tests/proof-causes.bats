#!/usr/bin/env bats
# R168 (docs/proof.md): when VBW cannot know what a change affects, vbw prove
# runs every check and every test file and names the cause in plain words: the
# file system cannot record reads; this clone has no earlier recorded run. A
# changed approved command, single-file form or list of test files re-runs only
# what runs through it (each unit by its own definition), and a file every test
# file reads re-runs those files and nothing else. A content change to a file no
# recorded run read makes nothing run, and so does a file added or deleted that
# no recorded run read or listed the folder of: no run could see it, unless a
# plan of the check's requirement lists the file (a check may test whether a
# path exists without opening it): then that check runs again, and only it. A
# proof cut short saved nothing, so the next proof reuses as if it had not run. Every
# summary, full or not, prints "checks: N ran, M reused" and "test files: N ran,
# M reused"; one cause is one "ran everything:" line, several are listed one per
# line. Scripts log their runs to $RANLOG. L1.

load helper
load fixture-helper

setup_file() {
  fixture_build shop causes_project
  # A touch that never sets an access time is made once for the file (macOS checks a new
  # executable on its first run); no_reads links it into a case.
  NOREADS_STUB="$BATS_FILE_TMPDIR/touch"
  export NOREADS_STUB
  printf '#!/bin/sh\nfor a in "$@"; do case "$a" in -*a*) exit 0 ;; esac; done\nexec %s "$@"\n' "$(command -v touch)" > "$NOREADS_STUB"
  chmod +x "$NOREADS_STUB"
}
setup() { fixture_copy shop; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# causes_project: the project every test starts from, built once per file.
causes_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'a\n' > src/a.txt
  printf 'c\n' > src/c.txt
  printf 'unread\n' > src/unread.txt
  printf 'ready=1\n' > tests/helper.sh
  printf 'echo t_a >> "$RANLOG"\n. tests/helper.sh\ngrep -q . src/a.txt\n' > tests/t_a.sh
  printf 'echo t_b >> "$RANLOG"\n. tests/helper.sh\n' > tests/t_b.sh
  printf 'echo C1 >> "$RANLOG"\ngrep -q . src/c.txt\n' > tests/c1.sh
  printf 'echo "lint$1" >> "$RANLOG"\n' > tests/lint.sh
  printf 'echo all >> "$RANLOG"\n' > tests/all.sh
  export RANLOG="$TEST_ROOT/ran.log"
  : > "$RANLOG"
  spec 'sh tests/lint.sh' 'sh {file}' 'tests/t_*.sh' > /dev/null
  edit_record '.checks = [{id:"C1", req:"R1", run:["sh","tests/c1.sh"], files:["tests/c1.sh"]}]
    | .phases = [{id:"P1", title:"Shop", reqs:["R1"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Shop", reqs:["R1"], files:["src/a.txt"], after:[], status:"done"}]'
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  "$VBW" prove > /dev/null || { echo "the first proof failed"; return 1; }
  : > "$RANLOG"
}

# spec LINT RUN FILES: the spec with the lint command, the test command and the
# single-file form RUN over FILES; then sync it.
spec() {
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n\n## Commands\n\n- test: sh tests/all.sh\n- lint: %s\n\n## Test files\n\n- run: %s\n- files: %s\n' "$1" "$2" "$3" > .vbw/spec.md
  "$VBW" spec sync
}

# respec LINT RUN FILES: change the spec, commit it and approve it again.
respec() {
  spec "$@" > /dev/null
  git add -A && git commit -q -m "chore(vbw): commands"
  "$VBW" approve > /dev/null
}

edit_record() {
  jq "$1 | del(.requirements[]?.rules) | if has(\"protected\") then .protected = ([.checks[]?.files // [] | .[]] | unique) | .schema = ([.schema, 4] | max) else . end" .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
}

ran() { sort "$RANLOG" | tr '\n' ' '; }

change() {
  printf 'more\n' >> "$1"
  git add "$1" && git commit -q -m "feat: change $1"
}

# everything: every check and every test file ran.
everything() {
  [[ " $(ran)" == *" C1 "* && " $(ran)" == *" t_a "* && " $(ran)" == *" t_b "* ]] || { echo "ran: $(ran)"; echo "$output"; return 1; }
}

# cause TEXT: the summary gives TEXT as the one reason everything ran.
cause() {
  printf '%s\n' "$output" | grep -qE "^ +ran everything: .*$1" || { echo "no single cause matching: $1"; echo "$output"; return 1; }
}

no_reads() {
  mkdir -p "$TEST_ROOT/noreads"
  ln -s "$NOREADS_STUB" "$TEST_ROOT/noreads/touch"
}

# nothing_global: the summary has no "ran everything" line.
nothing_global() { ! printf '%s\n' "$output" | grep -q 'ran everything' || { echo "$output"; return 1; }; }

@test "R168: a changed approved command re-runs that command only, and its line says why" {
  respec 'sh tests/lint.sh x' 'sh {file}' 'tests/t_*.sh'
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ran)" = "lintx " ] || { echo "ran: $(ran)"; echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +lint pass .*ran: definition changed' || { echo "$output"; false; }
  nothing_global
}

@test "R168: a changed single-file form re-runs every test file and nothing else" {
  respec 'sh tests/lint.sh' 'sh -e {file}' 'tests/t_*.sh'
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ran)" = "t_a t_b " ] || { echo "ran: $(ran)"; echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +tests/t_a\.sh pass .*ran: definition changed' || { echo "$output"; false; }
  nothing_global
}

@test "R168: a changed list of test files runs the files it adds and nothing else" {
  printf 'echo u_c >> "$RANLOG"\n' > tests/u_c.sh
  git add tests/u_c.sh && git commit -q -m "feat: test u_c"
  respec 'sh tests/lint.sh' 'sh {file}' 'tests/t_*.sh tests/u_*.sh'
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ran)" = "u_c " ] || { echo "ran: $(ran)"; echo "$output"; false; }
  nothing_global
}

@test "R168: a change to a file every test file reads re-runs those files and nothing else, and each line names the file" {
  change tests/helper.sh
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ran)" = "t_a t_b " ] || { echo "ran: $(ran)"; echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +tests/t_a\.sh pass .*ran: tests/helper\.sh changed' || { echo "$output"; false; }
  nothing_global
}

@test "R168: an added file that no recorded run read or listed the folder of runs nothing: no run could see it" {
  printf 'new\n' > src/new.txt
  git add src/new.txt && git commit -q -m "feat: new"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ran)" = "" ] || { echo "ran: $(ran)"; echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +checks: 0 ran, 1 reused$' || { echo "$output"; false; }
  nothing_global
}

@test "R168: a deleted file that no recorded run read or listed the folder of runs nothing" {
  git rm -q src/unread.txt && git commit -q -m "feat: drop unread"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ran)" = "" ] || { echo "ran: $(ran)"; echo "$output"; false; }
  nothing_global
}

@test "R168: a deleted file of the check's requirement's plans runs that check again though no run read it: a check may test whether a path exists" {
  # P1.1 (R1) delivers src/unread.txt as well; C1 never read it, and no other run did.
  edit_record '.plans[0].files += ["src/unread.txt"]'
  git add -A && git commit -q -m "chore(vbw): plan files"
  "$VBW" approve > /dev/null
  git rm -q src/unread.txt && git commit -q -m "feat: drop unread"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ran)" = "C1 " ] || { echo "ran: $(ran)"; echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +C1 pass .*ran: src/unread\.txt deleted' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +tests/t_a\.sh pass .*reused' || { echo "$output"; false; }
  nothing_global
}

@test "R168: a content change to a file no recorded run read runs nothing" {
  change src/unread.txt
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ran)" = "" ] || { echo "ran: $(ran)"; echo "$output"; false; }
  ! printf '%s\n' "$output" | grep -q 'ran everything' || { echo "$output"; false; }
}

@test "R168: when the file system cannot record reads, everything runs and the summary says so" {
  no_reads
  change src/unread.txt
  PATH="$TEST_ROOT/noreads:$PATH" vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  everything
  cause 'does not record which files are read'
  printf '%s\n' "$output" | grep -qxF '  ran everything: this file system does not record which files are read' || { echo "$output"; false; }
  jq -e 'all(.runs[]; .reads == null)' "$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  jq -e '.evidence.full == true' .vbw/record.json
}

@test "R168: where a copy is not seen as a read, a unit that copies a file runs again when it changes, and the summary says why" {
  # tests/t_c.sh only copies src/copied.txt out of the project, as a test copies a fixture.
  # With cp copying like a copy-on-write clone, that copy moves no access time.
  vbw_clone_cp "$TEST_ROOT/clones"
  printf 'copied\n' > src/copied.txt
  printf 'echo t_c >> "$RANLOG"\ncp src/copied.txt "$TEST_ROOT/copy.out"\n' > tests/t_c.sh
  git add src/copied.txt tests/t_c.sh && git commit -q -m "feat: test t_c"
  PATH="$TEST_ROOT/clones:$PATH" vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  change src/copied.txt
  : > "$RANLOG"
  PATH="$TEST_ROOT/clones:$PATH" vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ " $(ran)" == *" t_c "* ]] || { echo "ran: $(ran)"; echo "$output"; false; }
  printf '%s\n' "$output" | grep -qF 'this file system does not record a copied file as read' || { echo "$output"; false; }
  jq -e 'all(.runs[]; .reads == null)' "$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
}

@test "R168: a clone with no earlier recorded run runs everything and says so" {
  git clone -q "$PROJECT" "$TEST_ROOT/clone"
  cd "$TEST_ROOT/clone"
  "$VBW" approve > /dev/null
  vbw_run status
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  everything
  cause 'no earlier recorded run'
}

@test "R168: several causes at once are each listed" {
  no_reads
  git clone -q "$PROJECT" "$TEST_ROOT/clone"
  cd "$TEST_ROOT/clone"
  "$VBW" approve > /dev/null
  PATH="$TEST_ROOT/noreads:$PATH" vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  everything
  printf '%s\n' "$output" | grep -qE '^ +ran everything, because:$' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +- .*no earlier recorded run' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +- .*does not record which files are read' || { echo "$output"; false; }
}

@test "R168: a proof cut short saved nothing: the next proof reuses as if it had not run, and names no cause" {
  # tests/c1.sh ends the proof while it runs, once (the session's proving mark names
  # the process), and goes on until it is stopped: no unit finished, so nothing is kept (R325).
  export FLAG="$TEST_ROOT/cut" MARK="$PROJECT/.vbw/runtime/proving.s1"
  : > "$FLAG"
  printf 'echo C1 >> "$RANLOG"\ngrep -q . src/c.txt\nif [ -e "$FLAG" ]; then rm -f "$FLAG"; kill -TERM "$(cat "$MARK")"; while :; do sleep 0.1; done; fi\n' > tests/c1.sh
  git add tests/c1.sh && git commit -q -m "fix: c1 ends the proof once"
  "$VBW" approve > /dev/null
  VBW_SESSION_ID=s1 vbw_run prove
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [ ! -e "$FLAG" ] || { echo "the check did not run"; echo "$output"; false; }
  : > "$RANLOG"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ran)" = "C1 " ] || { echo "ran: $(ran)"; echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +C1 pass .*ran: tests/c1\.sh changed' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +tests/t_a\.sh pass .*reused' || { echo "$output"; false; }
  nothing_global
}

@test "R168: every summary, full or not, counts the checks and the test files that ran and were reused, and each reused result names its proof" {
  local first
  first=$(jq -r '.evidence.at' .vbw/record.json)
  change src/a.txt
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +checks: 0 ran, 1 reused$' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +test files: 1 ran, 1 reused$' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -E '^ +C1 ' | grep -qF "reused (proof of $first)" || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -E '^ +tests/t_b\.sh ' | grep -qF "reused (proof of $first)" || { echo "$output"; false; }
  vbw_run prove --full
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +checks: 1 ran, 0 reused$' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE '^ +test files: 2 ran, 0 reused$' || { echo "$output"; false; }
}
