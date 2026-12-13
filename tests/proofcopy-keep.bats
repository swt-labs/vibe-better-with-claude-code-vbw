#!/usr/bin/env bats
# #738 (docs/proof.md, "Kept copies"): the clean copies are kept between
# commands in .vbw/runtime/proof.keep.N/ and brought up to date when the next
# command claims them, instead of being made again. A kept copy, when a command
# starts using it, holds exactly what a fresh copy made then would hold: the
# committed code of HEAD (a submodule's too) and nothing uncommitted or
# untracked; the git-ignored paths as the working folder has them now, less
# build folders and the ## Clean copy list; nothing a previous unit built or
# wrote. A command that is interrupted removes the slots it holds. vbw prove
# --full makes fresh copies. The evidence's own.copy_slots counts the copies
# claimed, refreshed and made. Slot ownership, the sweep, copies made fresh,
# what never reaches the project and the reports are in
# tests/proofcopy-slots.bats.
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

@test "#738: a proof leaves its copy in proof.keep.1 with no owner; the next proof claims it and makes none; --full makes a fresh one" {
  prove_ok
  [ -d "$(slot 1)/tree" ] && [ -f "$(slot 1)/tree/src/pay.txt" ]
  [ ! -e "$(slot 1)/pid" ] || { echo "the slot is still owned by $(cat "$(slot 1)/pid")"; false; }
  [ "$(find .vbw/runtime -maxdepth 1 -name 'proof.*' | wc -l | tr -d ' ')" -eq 1 ] || { ls .vbw/runtime; false; }
  [ "$(counts)" = '{"claimed":0,"refreshed":0,"made":1}' ] || { counts; false; }
  in_slot 1
  bump two
  prove_ok
  # The claimed copy was not made again: made is 0. A folder's change time is no judge here, as a
  # claim may rewrite entries in it on some file systems.
  [ "$(counts)" = '{"claimed":1,"refreshed":0,"made":0}' ] || { counts; false; }
  [ ! -e "$(slot 2)" ] || { ls .vbw/runtime; false; }
  prove_ok --full
  [ "$(counts)" = '{"claimed":0,"refreshed":0,"made":1}' ] || { counts; false; }
  [ ! -e "$(slot 2)" ] || { ls .vbw/runtime; false; }
  [ ! -e "$(slot 1)/pid" ]
}

@test "#738: an uncommitted edit, an untracked file and a staged file reach no kept copy; the claimed copy runs on the new commit" {
  prove_ok
  bump two
  printf 'paid\nUNCOMMITTED\n' > src/pay.txt
  printf 'u\n' > src/untracked.txt
  printf 's\n' > src/staged.txt
  git add src/staged.txt
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":0,"made":0}' ] || { counts; false; }
  [ "$(cat "$(slot 1)/tree/src/pay.txt")" = "$(printf 'paid\ntwo')" ] || { cat "$(slot 1)/tree/src/pay.txt"; false; }
  [ ! -e "$(slot 1)/tree/src/untracked.txt" ] && [ ! -e "$(slot 1)/tree/src/staged.txt" ] || { ls "$(slot 1)/tree/src"; false; }
  [ "$(git -C "$(slot 1)/tree" rev-parse HEAD)" = "$(code_head)" ]
  if grep -qE 'untracked|staged' "$PROBE"; then cat "$PROBE"; false; fi
}

@test "#738: ignored paths added, edited, renamed and deleted are brought up to date, and only they are copied again; a newly listed or no longer ignored path leaves the copy; the copy equals a fresh one" {
  prove_ok
  mark
  printf 'new\n' > node_modules/pkg/new.js
  # An edit that keeps an old modification time is still seen.
  printf 'v2\n' > node_modules/pkg/index.js
  touch -t 202001010000 node_modules/pkg/index.js
  mv node_modules/pkg/a.js node_modules/pkg/b.js
  rm node_modules/pkg/gone.js
  # .env is no longer ignored; cache/ is left out of every clean copy.
  printf 'node_modules/\ncache/\ndist/\n' > .gitignore
  printf '\n## Clean copy\n\n- cache/\n' >> .vbw/spec.md
  "$VBW" spec sync > /dev/null
  rm -f .vbw/runtime/glance.json
  git add .gitignore .vbw && git commit -q -m "chore: leave cache out"
  "$VBW" approve > /dev/null
  bump two
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":1,"made":0}' ] || { counts; false; }
  local t
  t=$(slot 1)/tree
  [ "$(cat "$t/node_modules/pkg/new.js")" = new ] && [ "$(cat "$t/node_modules/pkg/index.js")" = v2 ] || { ls -la "$t/node_modules/pkg"; false; }
  [ -f "$t/node_modules/pkg/b.js" ] && [ ! -e "$t/node_modules/pkg/a.js" ] && [ ! -e "$t/node_modules/pkg/gone.js" ] || { ls -la "$t/node_modules/pkg"; false; }
  [ ! -e "$t/cache" ] || { echo "the listed cache/ is still in the copy"; false; }
  [ ! -e "$t/.env" ] || { echo ".env, no longer ignored, is still in the copy"; false; }
  ! copied_again "$t/node_modules/other/keep.js" || { echo "an unchanged file of node_modules was copied again"; false; }
  local kept
  kept=$(snap "$t")
  prove_ok --full
  [ "$(counts)" = '{"claimed":0,"refreshed":0,"made":1}' ] || { counts; false; }
  diff <(printf '%s\n' "$kept") <(snap "$(slot 1)/tree")
}

@test "#738 (R253): a worktree added after the copy was kept, nested in a kept ignored folder, leaves the copy when it is brought up to date; the copy equals a fresh one" {
  prove_ok
  git worktree add -q node_modules/wt -b wt > /dev/null 2>&1
  printf 'w\n' > node_modules/wt/note.txt
  bump two
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":1,"made":0}' ] || { counts; false; }
  local t=$(slot 1)/tree kept
  [ ! -e "$t/node_modules/wt" ] || { echo "the worktree is in the kept copy"; ls -la "$t/node_modules"; false; }
  [ -f "$t/node_modules/other/keep.js" ] && [ -f "$t/node_modules/pkg/index.js" ] || { ls -la "$t/node_modules"; false; }
  kept=$(snap "$t")
  prove_ok --full
  diff <(printf '%s\n' "$kept") <(snap "$(slot 1)/tree")
}

@test "#738: what a unit wrote (a build folder, a stray file, a file in a kept ignored folder, an edited or deleted one there, an edited tracked file) is undone when the next command claims the copy, and nothing else is copied again" {
  WRITE=1 prove_ok
  [ -f "$(slot 1)/tree/dist/out" ] && [ -f "$(slot 1)/tree/node_modules/.cache/x" ] && [ ! -e "$(slot 1)/tree/node_modules/pkg/gone.js" ] || { echo "the unit wrote nothing"; false; }
  mark
  bump two
  prove_ok
  local t
  t=$(slot 1)/tree
  [ ! -e "$t/dist" ] && [ ! -e "$t/stray" ] && [ ! -e "$t/node_modules/.cache" ] || { ls -la "$t" "$t/node_modules"; false; }
  if grep -qE '^\./(dist|stray|node_modules/\.cache)' "$PROBE"; then cat "$PROBE"; false; fi
  [ "$(cat "$t/src/pay.txt")" = "$(printf 'paid\ntwo')" ] || { cat "$t/src/pay.txt"; false; }
  [ "$(cat "$t/node_modules/pkg/index.js")" = v1 ] && [ "$(cat "$t/node_modules/pkg/a.js")" = a ] && [ "$(cat "$t/node_modules/pkg/gone.js")" = gone ] \
    || { ls -la "$t/node_modules/pkg"; false; }
  ! copied_again "$t/node_modules/other/keep.js" || { echo "an unchanged file of node_modules was copied again"; false; }
  [ "$(counts)" = '{"claimed":1,"refreshed":1,"made":0}' ] || { counts; false; }
}

@test "#738: when a unit wrote into most of a kept ignored path, the path is copied again whole, as cloning it costs less than entry by entry" {
  WRITE=most prove_ok
  mark
  bump two
  prove_ok
  copied_again "$(slot 1)/tree/node_modules/other/keep.js" || { echo "node_modules was brought up to date entry by entry"; false; }
  [ "$(cat "$(slot 1)/tree/node_modules/big/f7.js")" = 7 ] && [ "$(cat "$(slot 1)/tree/node_modules/pkg/a.js")" = a ] || { echo "the unit's writes are still there"; false; }
}

@test "#738: an interrupted proof removes the copy it holds; the next proof makes it again at the same place" {
  prove_ok
  bump two
  rm -f "$MARK"/start.*
  HOLD=1 "$VBW" prove > "$TEST_ROOT/out" 2>&1 < /dev/null &
  local pid=$! i
  for i in $(seq 1 100); do [ "$(count start)" -ge 1 ] && break; sleep 0.1; done
  [ "$(count start)" -ge 1 ]
  [ -f "$(slot 1)/pid" ] && [ "$(cat "$(slot 1)/pid")" = "$pid" ] || { ls -la "$(slot 1)"; false; }
  # The stop ends the held check itself (R325): the proof is waited for as a condition,
  # at most 15 s, never through the check's 300 s timeout.
  kill -TERM "$pid"
  for i in $(seq 1 150); do kill -0 "$pid" 2> /dev/null || break; sleep 0.1; done
  if kill -0 "$pid" 2> /dev/null; then
    touch "$MARK/release"
    wait "$pid" || true
    echo "the interrupted proof still ran 15 s after TERM"
    false
  fi
  wait "$pid" || true
  touch "$MARK/release"
  [ ! -e "$(slot 1)" ] || { echo "the interrupted proof left its copy"; ls -la "$(slot 1)"; false; }
  prove_ok
  [ "$(counts)" = '{"claimed":0,"refreshed":0,"made":1}' ] || { counts; false; }
  [ -f "$(slot 1)/tree/src/pay.txt" ]
  in_slot 1
}

@test "#738: a submodule's committed code and ignored paths are brought up to date in a kept copy" {
  add_sub
  prove_ok --full
  [ "$(cat "$(slot 1)/tree/sub/deps/d.txt")" = d1 ] || { ls -la "$(slot 1)/tree/sub"; false; }
  printf 'paid\nsub2\n' > sub/pay.txt
  git -C sub commit -q -am "feat: sub2"
  printf 'd2\n' > sub/deps/d.txt
  printf 'junk\n' > "$(slot 1)/tree/sub/junk.txt"
  bump two
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":1,"made":0}' ] || { counts; false; }
  [ "$(git -C "$(slot 1)/tree/sub" rev-parse HEAD)" = "$(git -C sub rev-parse HEAD)" ]
  [ "$(cat "$(slot 1)/tree/sub/deps/d.txt")" = d2 ] && [ ! -e "$(slot 1)/tree/sub/junk.txt" ] || { ls -la "$(slot 1)/tree/sub"; false; }
}

@test "#738: an ignored path gone from the working folder leaves the copy, and the copy counts as refreshed" {
  prove_ok
  rm -rf cache
  bump two
  prove_ok
  [ ! -e "$(slot 1)/tree/cache" ] || { ls -la "$(slot 1)/tree"; false; }
  [ "$(counts)" = '{"claimed":1,"refreshed":1,"made":0}' ] || { counts; false; }
}
