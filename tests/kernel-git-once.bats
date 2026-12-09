#!/usr/bin/env bats
# R326 (docs/proof.md, Speed): every kernel command asks git each question once.
# The git common folder, the top folder, HEAD's tree and the code tree are worked
# out once per vbw process and reused; a fact the command itself changes (it
# commits, writes the index) is read again once after the change; an answer for
# one folder is never used for another; nothing is kept between vbw processes.
# vbw prove draws its road note from the next step it already worked out: the
# lifecycle decision (lib/next.jq) runs once per vbw prove (it does in 2.1.37 too;
# the case keeps it so while the git answers are shared).
#
# How a repeated question is found: a git first on PATH logs each call (its folder,
# its GIT_DIR, GIT_WORK_TREE and GIT_INDEX_FILE, its arguments) and runs the real
# one. Calls are grouped into epochs: a call that writes what git answers (commit,
# add, rm, reset, read-tree, update-index, update-ref, checkout, switch, merge,
# revert, stash, tag, branch, worktree, submodule, config, mv, apply, init) outside
# a temporary index starts a new epoch. Within one epoch, the same call from the same
# folder twice is a repeated question. Calls on a temporary index (GIT_INDEX_FILE)
# are one question per index: the list of its calls (how HEAD's tree or the code
# tree is built), and the same list twice in one epoch is the same tree worked out
# twice.
# L1: the kernel on a one-check project, proved once in setup_file.

load helper
load fixture-helper

# once_project: one requirement, one check, proved once: the next proof reuses it.
once_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'paid\n' > src/pay.txt
  printf 'grep -qx paid src/pay.txt\n' > tests/c1.sh
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt"], after: [], role: "dev", tasks: ["pay"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]}],
    rules: [{req: "R1", text: "paying works", check: "C1"}]}' | "$VBW" apply > /dev/null
  jq '.plans[0].status = "done"' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
  "$VBW" prove > /dev/null || { echo "the first proof failed"; return 1; }
}

# The logging git and jq are written once per file (a new executable is checked by
# macOS on its first run) and put first on PATH by each case.
setup_file() {
  local bin="$BATS_FILE_TMPDIR/bin"
  mkdir -p "$bin"
  printf '#!/bin/sh\n{ printf "%%s\\t%%s\\t%%s\\t%%s\\t%%s\\t" "$PWD" "${GIT_DIR:-}" "${GIT_WORK_TREE:-}" "${GIT_INDEX_FILE:-}" "$$"; printf "%%s\\037" "$@"; printf "\\n"; } >> "${GITLOG:-/dev/null}"\nexec "%s" "$@"\n' \
    "$(command -v git)" > "$bin/git"
  # jq logs a run of the lifecycle decision (the program text of lib/next.jq).
  printf '#!/bin/sh\ncase "$*" in *"lifecycle decision table"*) echo next >> "${JQLOG:-/dev/null}" ;; esac\nexec "%s" "$@"\n' \
    "$(command -v jq)" > "$bin/jq"
  chmod +x "$bin/git" "$bin/jq"
  fixture_build once once_project
}
setup() {
  fixture_copy once
  LOGBIN="$BATS_FILE_TMPDIR/bin"
}
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# counted CMD...: run vbw CMD with the logging git and jq first on PATH; OUT, CODE.
counted() {
  export GITLOG="$TEST_ROOT/git.log" JQLOG="$TEST_ROOT/jq.log"
  : > "$GITLOG"
  : > "$JQLOG"
  CODE=0
  OUT=$(PATH="$LOGBIN:$PATH" "$VBW" "$@" 2>&1 < /dev/null) || CODE=$?
  unset GITLOG JQLOG
}

# repeated: the repeated git questions of the last counted command, one per line
# (nothing when every question was asked once).
repeated() {
  awk -F '\t' '
    function sub_of(args,   n, a, i) {
      n = split(args, a, "\037")
      for (i = 1; i <= n; i++) {
        if (a[i] == "-C" || a[i] == "-c") { i++; continue }
        if (a[i] ~ /^-/) continue
        return a[i]
      }
      return ""
    }
    BEGIN { epoch = 0; split("commit add rm reset read-tree update-index update-ref checkout switch merge revert stash tag branch worktree submodule config mv apply init", w, " "); for (k in w) writes[w[k]] = 1 }
    {
      where = $1 "|" $2 "|" $3
      args = $6
      gsub("\037", " ", args)
      if ($4 != "") {
        if (!($4 in first)) { first[$4] = epoch; order[++ni] = $4 }
        seq[$4] = seq[$4] where ": " args "; "
        next
      }
      key = epoch "|" where "|" args
      if (seen[key]++ == 1) print "asked twice: " where ": " args
      if (sub_of($6) in writes) epoch++
    }
    END {
      for (i = 1; i <= ni; i++) {
        k = first[order[i]] "|" seq[order[i]]
        if (tree[k]++ == 1) print "tree worked out twice: " seq[order[i]]
      }
    }' "$TEST_ROOT/git.log" | sed "s|$TEST_ROOT|<root>|g"
}

no_repeats() {
  local r
  r=$(repeated)
  [ -z "$r" ] || { echo "vbw $1 asked git the same question more than once:"; printf '%s\n' "$r"; false; }
}

@test "R326 git: vbw prove that reuses every result asks git each question once" {
  "$VBW" decide "Use blue buttons" "the owner prefers them" > /dev/null
  counted prove
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  [[ "$OUT" == *"reused"* ]] || { echo "the proof reused nothing: $OUT"; false; }
  no_repeats prove
}

@test "R326 git: vbw prove that runs its check asks git each question once" {
  printf 'paid\n\n' > src/pay.txt
  git add -A && git commit -q -m "feat(shop): pay"
  counted prove
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  no_repeats prove
}

@test "R326 git: vbw next --json asks git each question once" {
  counted next --json
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  no_repeats "next --json"
}

@test "R326 git: vbw status asks git each question once" {
  counted status
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  no_repeats status
}

@test "R326 git: after the kernel commits inside one command, HEAD's tree is read again and is the new one" {
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  run vbw_kernel 'vbw_head_tree_into before
    printf "more\n" >> src/pay.txt
    vbw_commit_paths "feat(shop): more" "" src/pay.txt || exit 1
    vbw_head_tree_into after
    want=$(git rm -r -q --cached --ignore-unmatch -- .vbw > /dev/null 2>&1; git write-tree)
    git reset -q
    printf "%s %s %s\n" "$before" "$after" "$want"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  set -- $output
  [ "$1" != "$2" ] && [ "$2" = "$3" ] || { echo "before $1, after $2, the new HEAD's code $3"; false; }
}

@test "R326 git: from a subfolder vbw next --json gives the answer it gives from the top folder" {
  local top
  top=$("$VBW" next --json < /dev/null | jq -cS 'del(.step, .road)')
  run bash -c 'cd src && "$1" next --json < /dev/null' _ "$VBW"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(printf '%s' "$output" | jq -cS 'del(.step, .road)')" = "$top" ] || { echo "top: $top"; echo "src: $output"; false; }
}

@test "R326 git: in a git worktree of the project the shared answers name the clone's common folder and the worktree's own top folder" {
  git worktree add -q "$TEST_ROOT/wt" HEAD
  # The worktree's approval and runs are the clone's: the proof there reuses the main checkout's run.
  run bash -c 'cd "$1" && "$2" prove < /dev/null' _ "$TEST_ROOT/wt" "$VBW"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"reused"* ]] || { echo "the worktree's proof did not reuse the clone's run: $output"; false; }
  [ -e "$TEST_ROOT/wt/.vbw/record.json" ] && [ ! -e "$TEST_ROOT/wt/.git/vbw" ] || { echo "the worktree's answers went to the wrong folder"; ls -la "$TEST_ROOT/wt/.git"; false; }
  jq -e '.evidence.passed == true' "$TEST_ROOT/wt/.vbw/record.json" > /dev/null
}

@test "R326 git: in a project with a submodule HEAD's tree counts the submodule at its own HEAD, once per command" {
  vbw_submodule lib
  git commit -q -m "chore: lib"
  git -C lib commit -q --allow-empty -m "chore: lib moves on"
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  run vbw_kernel 'vbw_head_tree; git -C lib rev-parse HEAD'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  set -- $output
  [ "$(git ls-tree "$1" lib | awk '{print $3}')" = "$2" ] || { echo "HEAD's tree $1 does not hold lib at its own HEAD $2"; git ls-tree "$1"; false; }
  counted status
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  no_repeats status
}

@test "R326 git: nothing is kept between commands: a commit made between two commands is seen by the second" {
  "$VBW" next --json < /dev/null | jq -e '.action != "prove"' > /dev/null
  printf 'paid\n\n' > src/pay.txt
  git add -A && git commit -q -m "feat(shop): pay"
  "$VBW" next --json < /dev/null | jq -e '.action == "prove"' > /dev/null || { "$VBW" next --json < /dev/null; false; }
}

@test "R326 git: vbw prove works out the next step once (lib/next.jq runs once per proof)" {
  printf 'paid\n\n' > src/pay.txt
  git add -A && git commit -q -m "feat(shop): pay"
  counted prove
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  [ "$(grep -c next "$TEST_ROOT/jq.log")" -eq 1 ] || { echo "the lifecycle decision ran $(grep -c next "$TEST_ROOT/jq.log") times in one vbw prove"; false; }
}
