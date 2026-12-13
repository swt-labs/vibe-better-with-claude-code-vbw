#!/usr/bin/env bats
# R311 (#760, docs/proof.md "Clean copy"): the proof's clean copy resolves the
# project's git refs as the working folder does. Every tag and every branch, local
# and remote-tracking, names the same object inside the copy (an annotated tag stays
# the tag object, so git describe answers as in the project), the copy's HEAD is on
# the project's branch (detached at the same commit where the project's is), a kept
# copy used again carries the refs as they are at that proof, a submodule's copy
# carries the submodule's refs, and nothing is written under the project's .git.
# L1: proofs on a small fixture; the sandbox stand-in makes the project's
# .git/worktrees, .git/hooks and .git/config unwritable, as in
# tests/clean-copy-repo.bats (R309).

load helper
load fixture-helper

# refs_project: an approved project whose history holds old.txt only in an old
# commit, tagged v1.0 (annotated) and light-1 (lightweight), with an ignored
# node_modules/ and one check (C1 of R1) that reads src/pay.txt and, when NEED_TAG
# names a tag, old.txt through that tag (#760: tests that read an archived tag).
refs_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf 'node_modules/\n' > .gitignore
  mkdir -p node_modules/pkg src tests
  printf 'v1\n' > node_modules/pkg/index.js
  printf 'archived\n' > old.txt
  git add .gitignore old.txt && git commit -q -m "feat(shop): the old file"
  git tag -a v1.0 -m "release 1.0"
  git tag light-1
  git rm -q old.txt && git commit -q -m "chore(shop): drop the old file"
  printf 'paid\n' > src/pay.txt
  cat > tests/pay.sh << 'SH'
grep -qx paid src/pay.txt || exit 1
[ -z "${NEED_TAG:-}" ] || { git cat-file -e "$NEED_TAG:old.txt" && [ "$(git show "$NEED_TAG:old.txt")" = archived ]; }
SH
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt"], after: [], role: "dev", tasks: ["pay"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]}],
    rules: [{req: "R1", text: "paying works", check: "C1"}]}' | "$VBW" apply > /dev/null
  jq '.plans[0].status = "done"' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
}

setup_file() {
  fixture_build refs refs_project
  # The logging git is made once for the file (macOS checks a new executable on its
  # first run); git_log_on links it into a case.
  GIT_LOG_STUB="$BATS_FILE_TMPDIR/git"
  export GIT_LOG_STUB
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$GIT_LOG"\nexec "%s" "$@"\n' "$(command -v git)" > "$GIT_LOG_STUB"
  chmod +x "$GIT_LOG_STUB"
}
setup() { fixture_copy refs; }
teardown() {
  chmod -R u+rwX "$TEST_ROOT" 2> /dev/null || true
  vbw_teardown
}
teardown_file() { fixture_teardown; }

copy_of() { printf '%s/.vbw/runtime/proof.keep.1/tree\n' "$PWD"; }
prove_ok() {
  vbw_run prove "$@"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  jq -e '.evidence.passed' .vbw/record.json > /dev/null || { jq .evidence .vbw/record.json; return 1; }
}
counts() { jq -c '.evidence.own.copy_slots | {claimed, refreshed, made}' .vbw/record.json; }
# code_head: the commit the last proof ran on (the proof commits the record after it).
code_head() { git log -1 --format=%H --invert-grep --grep='^chore(vbw): proof'; }
bump() {
  printf 'paid\n%s\n' "$1" > src/pay.txt
  git add src/pay.txt && git commit -q -m "feat(shop): $1"
}
# refs_in DIR: every tag and branch, local and remote-tracking, of the repository at DIR
# with the object it names, sorted.
refs_in() { git -C "$1" for-each-ref --format='%(refname) %(objectname)' refs/tags refs/heads refs/remotes | LC_ALL=C sort; }
# absent DIR REF: DIR's repository has no ref named REF.
absent() {
  if git -C "$1" rev-parse -q --verify "$2" > /dev/null; then
    echo "$2 is still in the copy"
    return 1
  fi
}
# gitsnap: every file of the project's .git with its checksum and size, and every other
# entry, sorted; .git/vbw left out.
gitsnap() { (cd .git && find . -path ./vbw -prune -o \( -type f -exec cksum {} + \) -o \( ! -type f -print \)) | LC_ALL=C sort; }
# git_log_on: git on PATH writes each call's arguments to $GIT_LOG.
git_log_on() {
  mkdir -p "$TEST_ROOT/logbin"
  ln -s "$GIT_LOG_STUB" "$TEST_ROOT/logbin/git"
  export GIT_LOG="$TEST_ROOT/git.log"
}

@test "R311 tags: a fresh copy lists the project's tags, each lightweight or annotated tag names the same object (an annotated tag stays the tag object), git describe and git describe --tags answer as in the project, and a file only an old tagged commit holds is read through the tag, in the copy and by a check in the proof" {
  NEED_TAG=v1.0 prove_ok
  local t
  t=$(copy_of)
  [ -n "$(git tag -l)" ]
  [ "$(git -C "$t" tag -l)" = "$(git tag -l)" ] || { git -C "$t" tag -l; false; }
  [ "$(git -C "$t" rev-parse v1.0)" = "$(git rev-parse v1.0)" ]
  [ "$(git -C "$t" cat-file -t v1.0)" = tag ]
  [ "$(git -C "$t" rev-parse light-1)" = "$(git rev-parse light-1)" ]
  [ "$(git -C "$t" describe)" = "$(git describe "$(code_head)")" ]
  [ "$(git -C "$t" describe --tags)" = "$(git describe --tags "$(code_head)")" ]
  git -C "$t" cat-file -e v1.0:old.txt
  [ "$(git -C "$t" show v1.0:old.txt)" = archived ]
  [ ! -e "$t/old.txt" ]
}

@test "R311 branches: every local and remote-tracking branch names the project's commit in the copy, so rev-parse, log and diff answer as in the project, and the copy's HEAD is on the project's branch; a project on a detached HEAD gives a copy detached at the same commit" {
  local base t b
  base=$(git rev-parse HEAD)
  b=$(git symbolic-ref --short HEAD)
  git branch old-work "$base"
  git update-ref refs/remotes/origin/main "$base"
  bump two
  prove_ok
  t=$(copy_of)
  [ "$(refs_in "$t")" = "$(refs_in . | sed "s|^refs/heads/$b .*|refs/heads/$b $(code_head)|")" ] || { diff <(refs_in .) <(refs_in "$t"); false; }
  [ "$(git -C "$t" rev-parse old-work)" = "$base" ]
  [ "$(git -C "$t" rev-parse origin/main)" = "$base" ]
  [ "$(git -C "$t" log --format=%H old-work)" = "$(git log --format=%H old-work)" ]
  [ "$(git -C "$t" diff --name-only old-work)" = "$(git diff --name-only old-work "$(code_head)")" ]
  [ "$(git -C "$t" branch --show-current)" = "$b" ] || { git -C "$t" status; false; }
  [ "$(git -C "$t" rev-parse --abbrev-ref HEAD)" = "$b" ]
  [ "$(git -C "$t" rev-parse HEAD)" = "$(code_head)" ]
  [ -z "$(git -C "$t" status --porcelain)" ] || { git -C "$t" status; false; }
  git checkout -q --detach
  bump three
  prove_ok
  if git -C "$t" symbolic-ref -q HEAD; then echo "the copy's HEAD is on a branch"; false; fi
  [ "$(git -C "$t" rev-parse HEAD)" = "$(code_head)" ]
  [ "$(git -C "$t" rev-parse "$b")" = "$(git rev-parse "$b")" ]
}

@test "R311 refresh: a kept copy claimed again carries the refs as they are at that proof: a tag added appears, a moved tag names its new commit, a deleted tag and branch are gone, and a tag and branch made inside the copy are gone" {
  local first t
  first=$(git rev-parse HEAD)
  git tag move-me
  git tag drop-me
  git branch drop-branch
  prove_ok
  t=$(copy_of)
  [ "$(git -C "$t" rev-parse drop-me)" = "$first" ]
  git -C "$t" tag made-in-copy
  git -C "$t" branch made-in-copy-branch
  bump two
  git tag added-later
  git tag -f move-me > /dev/null
  git tag -d drop-me > /dev/null
  git branch -q -D drop-branch
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":0,"made":0}' ] || { counts; false; }
  [ "$(git -C "$t" tag -l)" = "$(git tag -l)" ] || { diff <(git tag -l) <(git -C "$t" tag -l); false; }
  [ "$(git -C "$t" rev-parse added-later)" = "$(git rev-parse added-later)" ]
  [ "$(git -C "$t" rev-parse move-me)" = "$(git rev-parse move-me)" ]
  [ "$(git -C "$t" rev-parse move-me)" != "$first" ]
  absent "$t" refs/tags/drop-me
  absent "$t" refs/heads/drop-branch
  absent "$t" refs/tags/made-in-copy
  absent "$t" refs/heads/made-in-copy-branch
}

@test "R311 worktree: a project that is a git worktree gives its copy the repository's shared tags and branches and the worktree's own branch at HEAD" {
  local main t
  main=$(git symbolic-ref --short HEAD)
  git tag shared-tag
  git branch other-branch
  git worktree add -q -b feature "$TEST_ROOT/wt"
  cd "$TEST_ROOT/wt"
  bump in-the-worktree
  prove_ok
  t=$(copy_of)
  [ "$(git -C "$t" rev-parse shared-tag)" = "$(git rev-parse shared-tag)" ]
  [ "$(git -C "$t" rev-parse v1.0)" = "$(git rev-parse v1.0)" ]
  [ "$(git -C "$t" rev-parse other-branch)" = "$(git rev-parse other-branch)" ]
  [ "$(git -C "$t" rev-parse "$main")" = "$(git rev-parse "$main")" ]
  [ "$(git -C "$t" branch --show-current)" = feature ] || { git -C "$t" status; false; }
  [ "$(git -C "$t" rev-parse HEAD)" = "$(code_head)" ]
}

@test "R311 scale: a project with no tags proves; tags and branches kept only in packed-refs reach the copy; 2000 tags all reach the copy with no more git processes than a project with none" {
  local base t none many
  git tag -d v1.0 light-1 > /dev/null
  git_log_on
  # Both measured proofs follow a passing proof (the first proof makes the copy and has no
  # earlier result; a later one claims the kept copy and snapshots the tree), so the counts
  # differ only by the refs.
  prove_ok --full
  : > "$GIT_LOG"
  PATH="$TEST_ROOT/logbin:$PATH" prove_ok --full
  none=$(wc -l < "$GIT_LOG")
  t=$(copy_of)
  [ -z "$(git -C "$t" tag -l)" ]
  base=$(git rev-parse HEAD)
  for i in $(seq 1000 2999); do printf 'create refs/tags/t%s %s\n' "$i" "$base"; done | git update-ref --stdin
  git branch packed-branch "$base"
  git pack-refs --all
  [ -z "$(find .git/refs/tags -type f)" ]
  : > "$GIT_LOG"
  PATH="$TEST_ROOT/logbin:$PATH" prove_ok --full
  many=$(wc -l < "$GIT_LOG")
  [ "$(git -C "$t" tag -l | wc -l | tr -d ' ')" -eq 2000 ]
  [ "$(git -C "$t" rev-parse t2999)" = "$base" ]
  [ "$(git -C "$t" rev-parse packed-branch)" = "$base" ]
  [ "$many" -le $((none + 5)) ] || { echo "git ran $many times with 2000 tags, $none times with none"; false; }
}

@test "R311 no refs: a project with no tag, no branch and no remote-tracking ref, on a detached HEAD, proves on a fresh copy and on a kept copy brought up to date, each copy with no ref and detached at the project's commit" {
  local t
  git tag -d v1.0 light-1 > /dev/null
  git checkout -q --detach
  git for-each-ref --format='delete %(refname)' refs/heads refs/tags refs/remotes | git update-ref --stdin
  [ -z "$(git for-each-ref refs/heads refs/tags refs/remotes)" ]
  prove_ok --full
  t=$(copy_of)
  [ -z "$(git -C "$t" for-each-ref refs/heads refs/tags refs/remotes)" ] || { refs_in "$t"; false; }
  ! git -C "$t" symbolic-ref -q HEAD > /dev/null || { echo "the copy is on a branch"; false; }
  [ "$(git -C "$t" rev-parse HEAD)" = "$(code_head)" ]
  bump two
  prove_ok
  [ "$(counts)" = '{"claimed":1,"refreshed":0,"made":0}' ] || { counts; false; }
  [ -z "$(git -C "$t" for-each-ref refs/heads refs/tags refs/remotes)" ] || { refs_in "$t"; false; }
  [ "$(git -C "$t" rev-parse HEAD)" = "$(code_head)" ]
}

@test "R311 sub: a submodule's copy carries the submodule's own tags and branches" {
  local t
  git init -q "$TEST_ROOT/subsrc"
  printf 'paid\n' > "$TEST_ROOT/subsrc/pay.txt"
  git -C "$TEST_ROOT/subsrc" add pay.txt
  git -C "$TEST_ROOT/subsrc" commit -q -m "chore: seed"
  git -c protocol.file.allow=always submodule add -q "file://$TEST_ROOT/subsrc" sub
  git add -A && git commit -q -m "chore: sub"
  git -C sub tag -a sub-v1 -m "sub release"
  git -C sub branch sub-side
  prove_ok
  t=$(copy_of)/sub
  [ "$(git -C "$t" rev-parse sub-v1)" = "$(git -C sub rev-parse sub-v1)" ]
  [ "$(git -C "$t" rev-parse sub-side)" = "$(git -C sub rev-parse sub-side)" ]
  [ "$(refs_in "$t")" = "$(refs_in sub)" ] || { diff <(refs_in sub) <(refs_in "$t"); false; }
}

@test "R311 untouched: with tags, branches and remote-tracking refs, loose and packed, making, releasing, claiming and refreshing a copy that carries them leave the project's .git byte-identical but .git/vbw, and under the sandbox stand-in vbw prove passes with the tags in the copy" {
  local before g
  git branch side
  git update-ref refs/remotes/origin/main HEAD
  git pack-refs --all
  git tag loose-tag
  before=$(gitsnap)
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  run vbw_kernel '. "$VBW_LIB/proofcopy.sh"
    snap() { (cd "$VBW_ROOT/.git" && find . -path ./vbw -prune -o \( -type f -exec cksum {} + \) -o \( ! -type f -print \)) | LC_ALL=C sort; }
    step() { [ "$(snap)" = "$1" ] || { echo "the project'"'"'s .git changed after $2:"; diff <(printf "%s\n" "$1") <(snap); exit 1; }; }
    tags() { [ "$(git -C "$PROOF_COPY" tag -l)" = "$(git -C "$VBW_ROOT" tag -l)" ] || { echo "the copy lacks the tags after $1"; exit 1; }; }
    b=$(snap)
    proofcopy_create_slots 1; step "$b" "making a copy"; tags "making a copy"
    proofcopy_release; step "$b" "releasing it"
    proofcopy_create_slots 1; step "$b" "claiming and refreshing it"; tags "refreshing it"
    [ "$PROOFCOPY_CLAIMED" -eq 1 ] || { echo "the kept copy was not claimed"; exit 1; }
    proofcopy_release; step "$b" "releasing it again"
    echo done'
  [ "$status" -eq 0 ] && [ "${lines[${#lines[@]}-1]}" = "done" ] || { echo "$output"; false; }
  [ "$(gitsnap)" = "$before" ] || { diff <(printf '%s\n' "$before") <(gitsnap); false; }
  for g in .git/worktrees .git/hooks; do mkdir -p "$g" && : > "$g/.sandbox" && chmod 555 "$g"; done
  mkdir .git/config.lock
  NEED_TAG=v1.0 prove_ok
  chmod u+w .git/worktrees .git/hooks
  rmdir .git/config.lock
  [ "$(git -C "$(copy_of)" rev-parse loose-tag)" = "$(git rev-parse loose-tag)" ]
}
