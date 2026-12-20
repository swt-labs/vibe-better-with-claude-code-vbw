#!/usr/bin/env bats
# #738 (docs/proof.md, "Kept copies"): the slots of the kept clean copies,
# .vbw/runtime/proof.keep.N/. A slot is owned through its pid file; a dead
# owner's slot is free, a live owner's is left alone; the sweep removes a slot
# unused for 24 hours or numbered past check_jobs. A kept copy whose refresh
# fails, that has no manifest or that belongs to another folder is made fresh; no
# command makes more copies than it has units. Nothing done in a copy reaches the
# project: a branch a unit made there is dropped (R311), and an exported GIT_DIR
# never reaches the project's index. The evidence's own.copy_slots counts the
# copies claimed, refreshed and made; vbw show evidence and vbw doctor report
# them. What a kept copy holds and its refresh are in tests/proofcopy-keep.bats.
# L1: the kernel on a fixture project with ignored folders, whose check can list
# the copy it runs in (PROBE), write into it (WRITE) and be held (HOLD).

load helper
load fixture-helper
load proofcopy-helper

setup_file() { fixture_build keep keep_project; }
setup() {
  fixture_copy keep
  LIVE=()
  export MARK="$TEST_ROOT/mark" PROBE="$TEST_ROOT/probe"
  mkdir -p "$MARK"
}
teardown() {
  local p
  for p in ${LIVE[@]+"${LIVE[@]}"}; do kill "$p" 2> /dev/null || true; done
  touch "$MARK/release" 2> /dev/null || true
  wait 2> /dev/null || true
  chmod -R u+rwX "$TEST_ROOT" 2> /dev/null || true
  vbw_teardown
}
teardown_file() { fixture_teardown; }

@test "#738: a slot whose owner has ended, or whose pid file stayed empty for 5 s, is claimed; one whose owner runs, or whose empty pid file is new, is left alone and another is made" {
  prove_ok
  dead_pid > "$(slot 1)/pid"
  bump two
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":0,"made":0}' ] || { counts; false; }
  [ ! -e "$(slot 1)/pid" ]
  # An owner that died before it wrote its id, as the alone-check gate judges one.
  : > "$(slot 1)/pid"
  touch -t 202001010000 "$(slot 1)/pid"
  bump empty
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":0,"made":0}' ] || { counts; false; }
  [ ! -e "$(slot 1)/pid" ]
  : > "$(slot 1)/pid"
  bump fresh
  prove_ok
  [ "$(counts)" = '{"claimed":0,"refreshed":0,"made":1}' ] || { counts; false; }
  [ -e "$(slot 1)/pid" ] && [ -d "$(slot 2)/tree" ]
  rm -rf "$(slot 2)" "$(slot 1)/pid"
  live_pid
  printf '%s\n' "$PID_LIVE" > "$(slot 1)/pid"
  printf 'mine\n' > "$(slot 1)/tree/held.txt"
  bump three
  prove_ok
  [ "$(counts)" = '{"claimed":0,"refreshed":0,"made":1}' ] || { counts; false; }
  [ -d "$(slot 2)/tree" ] && [ ! -e "$(slot 2)/pid" ]
  [ "$(cat "$(slot 1)/tree/held.txt")" = mine ] && [ "$(cat "$(slot 1)/pid")" = "$PID_LIVE" ]
}

@test "#738: a kept copy whose refresh fails, or that has no manifest, is removed and made fresh" {
  prove_ok
  printf 'gitdir: /nowhere\n' > "$(slot 1)/tree/.git"
  bump two
  prove_ok
  [ "$(counts)" = '{"claimed":0,"refreshed":0,"made":1}' ] || { counts; false; }
  [ "$(git -C "$(slot 1)/tree" rev-parse HEAD)" = "$(code_head)" ]
  rm "$(slot 1)/manifest"
  bump three
  prove_ok
  [ "$(counts)" = '{"claimed":0,"refreshed":0,"made":1}' ] || { counts; false; }
  [ -f "$(slot 1)/manifest" ]
}

@test "#738: in a copy of the project folder, a kept copy that still belongs to the original is made fresh and the original's copy is not touched" {
  prove_ok
  local orig=$PWD head
  head=$(git -C "$(slot 1)/tree" rev-parse HEAD)
  # The commit is in both repositories, so git could bring the original's copy to it.
  bump two
  cp -Rp "$orig" "$TEST_ROOT/moved"
  cd "$TEST_ROOT/moved"
  prove_ok
  [ "$(counts)" = '{"claimed":0,"refreshed":0,"made":1}' ] || { counts; false; }
  in_slot 1 || { echo "the copy still belongs to the original"; false; }
  [ "$(git -C "$orig/$(slot 1)/tree" rev-parse HEAD)" = "$head" ] || { echo "the original's kept copy was moved"; false; }
  [ -z "$(git -C "$orig/$(slot 1)/tree" status --porcelain)" ] || { git -C "$orig/$(slot 1)/tree" status; false; }
}

@test "#738: no command makes more copies than it has units" {
  "$VBW" config set check_jobs 4 > /dev/null
  prove_ok --full
  [ "$(jq '.evidence.own.copy_slots | .claimed + .made' .vbw/record.json)" -eq 1 ] || { counts; false; }
  [ "$(find .vbw/runtime -maxdepth 1 -name 'proof.keep.*' | wc -l | tr -d ' ')" -eq 1 ] || { ls .vbw/runtime; false; }
  jq '.checks += [{id: "C2", req: "R1", run: ["sh", "tests/two.sh"], files: ["tests/two.sh"]}, {id: "C3", req: "R1", run: ["sh", "tests/three.sh"], files: ["tests/three.sh"]}]
    | .protected = ([.checks[].files[]] | unique)' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  git add -A && git commit -q -m "chore: two more checks"
  "$VBW" approve > /dev/null
  "$VBW" config set check_jobs 2 > /dev/null
  prove_ok --full
  [ "$(jq '.evidence.own.copy_slots | .claimed + .made' .vbw/record.json)" -eq 2 ] || { counts; false; }
  [ "$(find .vbw/runtime -maxdepth 1 -name 'proof.keep.*' | wc -l | tr -d ' ')" -eq 2 ] || { ls .vbw/runtime; false; }
  jq '.fixes = [{id: "F1", req: "R1", attempts: 0, status: "open", note: "a"}]' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): fix"
  "$VBW" approve > /dev/null
  "$VBW" config set check_jobs 4 > /dev/null
  vbw_run fix "done" F1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(find .vbw/runtime -maxdepth 1 -name 'proof.keep.*' | wc -l | tr -d ' ')" -le 3 ] || { ls .vbw/runtime; false; }
}

@test "#738: the sweep removes a slot unused for 24 hours and one numbered past check_jobs, never one whose owner runs" {
  "$VBW" config set check_jobs 2 > /dev/null
  prove_ok
  # Slot 2 is idle for 24 hours, slot 1 is not: the proof claims slot 1, and slot
  # 2 is gone. (An inode check cannot tell: ext4 hands a new folder the inode of
  # the one just removed.)
  cp -Rp "$(slot 1)" "$(slot 2)"
  touch -t 202001010000 "$(slot 2)"
  # Past the cap: one free, one whose owner runs.
  cp -Rp "$(slot 1)" "$(slot 3)"
  cp -Rp "$(slot 1)" "$(slot 4)"
  live_pid
  printf '%s\n' "$PID_LIVE" > "$(slot 4)/pid"
  bump two
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":0,"made":0}' ] || { counts; false; }
  [ ! -e "$(slot 2)" ] || { echo "the idle slot is still there"; false; }
  [ ! -e "$(slot 3)" ] || { echo "the slot past the cap is still there"; false; }
  [ -d "$(slot 4)/tree" ] || { echo "a slot whose owner runs was removed"; false; }
}

@test "#738 R311: a branch a unit made in a kept copy, of the project or of a submodule, is dropped when the copy is brought up to date and never reaches the project" {
  add_sub
  prove_ok --full
  # A copy is a repository of its own (R309) that holds the project's refs and no others (R311).
  git -C "$(slot 1)/tree" checkout -q -b feature
  git -C "$(slot 1)/tree/sub" checkout -q -b subfeature
  printf 'paid\nsub2\n' > sub/pay.txt
  git -C sub commit -q -am "feat: sub2"
  bump two
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":0,"made":0}' ] || { counts; false; }
  ! git -C "$(slot 1)/tree" rev-parse -q --verify refs/heads/feature > /dev/null && ! git -C "$(slot 1)/tree/sub" rev-parse -q --verify refs/heads/subfeature > /dev/null || { echo "a branch a unit made stayed in the copy"; false; }
  ! git rev-parse -q --verify refs/heads/feature > /dev/null && ! git -C sub rev-parse -q --verify refs/heads/subfeature > /dev/null || { echo "a branch reached the project"; false; }
  # Each copy stands where its repository does: on the same branch (or detached alike), at the same commit.
  [ "$(git -C "$(slot 1)/tree" symbolic-ref -q HEAD || true)" = "$(git symbolic-ref -q HEAD || true)" ] && [ "$(git -C "$(slot 1)/tree/sub" symbolic-ref -q HEAD || true)" = "$(git -C sub symbolic-ref -q HEAD || true)" ] || { echo "a copy's HEAD differs from its repository's"; false; }
  [ "$(git -C "$(slot 1)/tree" rev-parse HEAD)" = "$(code_head)" ] && [ "$(git -C "$(slot 1)/tree/sub" rev-parse HEAD)" = "$(git -C sub rev-parse HEAD)" ]
}

@test "#738: an exported GIT_DIR naming the project's repository never reaches its index through a kept copy" {
  prove_ok
  bump two
  printf 's\n' > src/staged.txt
  git add src/staged.txt
  GIT_DIR="$PWD/.git" prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":0,"made":0}' ] || { counts; false; }
  [ "$(git diff --cached --name-only)" = src/staged.txt ] || { git status; false; }
}

@test "#738: a sweep that cannot move a slot aside hands it back instead of keeping it" {
  prove_ok
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  vbw_kernel '. "$VBW_LIB/proofcopy.sh"; d=$VBW_RUNTIME/proof.keep.1
    mkdir "$VBW_RUNTIME/proof.$$.swept-proof.keep.1"
    proofcopy_take "$d" && vbw_guard_forget "$d" && proofcopy_sweep_rm "$d"'
  [ -d "$(slot 1)/tree" ] && [ ! -e "$(slot 1)/pid" ] || { ls -la "$(slot 1)"; false; }
}

@test "#738: proofcopy_tick returns only once a change made after it is newer than the file it waited on" {
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  run vbw_kernel '. "$VBW_LIB/proofcopy.sh"; mkdir -p "$VBW_RUNTIME"; f=$VBW_RUNTIME/t
    : > "$f"; touch -A 01 "$f" 2> /dev/null || touch -d "+1 second" "$f"
    proofcopy_tick "$f"; : > "$f.after"; [ -z "$(find "$f.after" -newercm "$f" -print)" ] || echo newer'
  [ "$output" = newer ] || { echo "status $status: $output"; false; }
}

@test "#738: vbw show evidence names the copies claimed, refreshed and made; vbw doctor names each kept copy with its size" {
  prove_ok
  bump two
  prove_ok
  vbw_run show evidence
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE 'copies: 1 kept copy claimed \(0 refreshed\), 0 made' || { echo "$output"; false; }
  vbw_run doctor
  printf '%s\n' "$output" | grep -qE 'kept clean cop(y|ies).*proof\.keep\.1 [0-9.]+ [KMG]?B' || { echo "$output"; false; }
  # du counts a clone's blocks in full: on APFS six 9.5 GB copies held 7 GB of disk in all.
  printf '%s\n' "$output" | grep -q 'shares with the working folder' || { echo "$output"; false; }
}

@test "#738: a proof's copy_slots makes the record schema 11; evidence whose own has no copy_slots still reads; a malformed copy_slots makes the record corrupt" {
  prove_ok
  jq -L "$PLUGIN_ROOT/lib" -e 'include "record-schema"; del(.costs, .evidence.checks[]?.scaled, .evidence.commands[]?.scaled, .evidence.test_files[]?.scaled) | schema_of == 11' .vbw/record.json || { echo "schema without costs and scaled figures not 11"; false; }
  jq -L "$PLUGIN_ROOT/lib" 'include "record-schema"; del(.evidence.own.copy_slots, .costs, .evidence.checks[]?.scaled, .evidence.commands[]?.scaled, .evidence.test_files[]?.scaled) | .schema = schema_of' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  jq -e '.schema < 10' .vbw/record.json
  vbw_run show evidence
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq '.evidence.own.copy_slots = {claimed: -1, refreshed: 0, made: 0, refresh: 0}' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  vbw_run show evidence
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [[ "$output" == *"evidence.own"* ]] || { echo "$output"; false; }
}
