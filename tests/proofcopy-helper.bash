# shellcheck shell=bash
# Shared fixture and helpers of the kept-copy tests (#738, docs/proof.md "Kept
# copies"): tests/proofcopy-keep.bats and tests/proofcopy-slots.bats. Load after
# helper and fixture-helper:
#   load helper
#   load fixture-helper
#   load proofcopy-helper
# keep_project: a fixture project with ignored folders (node_modules/ with 200
# entries no test changes, cache/, .env, dist/), one requirement R1 proven by C1
# (sh tests/pay.sh), approved. Its check can list the copy it runs in (PROBE),
# write into it (WRITE) and be held (HOLD, until $MARK/release).

keep_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf 'node_modules/\ncache/\n.env\ndist/\n' > .gitignore
  mkdir -p node_modules/pkg node_modules/other cache src tests
  printf 'k\n' > node_modules/other/keep.js
  # 200 entries no test changes: few changed entries are copied one by one.
  mkdir -p node_modules/big
  for i in $(seq 1 200); do printf '%s\n' "$i" > "node_modules/big/f$i.js"; done
  printf 'v1\n' > node_modules/pkg/index.js
  printf 'a\n' > node_modules/pkg/a.js
  printf 'gone\n' > node_modules/pkg/gone.js
  printf 'c\n' > cache/c.txt
  printf 'SECRET=1\n' > .env
  printf 'paid\n' > src/pay.txt
  cat > tests/pay.sh << 'SH'
[ -z "${MARK:-}" ] || touch "$MARK/start.$$"
while [ -n "${HOLD:-}" ] && [ ! -e "$MARK/release" ]; do sleep 0.1; done
[ -z "${PROBE:-}" ] || find . -name .git -prune -o -print | LC_ALL=C sort > "$PROBE"
grep -qx paid src/pay.txt
cat node_modules/pkg/index.js > /dev/null
if [ -n "${WRITE:-}" ]; then
  mkdir -p dist node_modules/.cache
  echo out > dist/out
  echo stray > stray
  echo cache > node_modules/.cache/x
  echo edited >> node_modules/pkg/a.js
  rm -f node_modules/pkg/gone.js
  [ "$WRITE" != most ] || for f in node_modules/big/*; do echo w >> "$f"; done
  echo edited >> src/pay.txt
fi
SH
  printf 'grep -qx paid src/pay.txt\n' > tests/two.sh
  printf 'grep -qx paid src/pay.txt\n' > tests/three.sh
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

slot() { printf '.vbw/runtime/proof.keep.%s\n' "$1"; }
# mark: make a reference file now and wait, without sleeping, until the clock has moved past its
# change time. After the next proof, an entry copied again is strictly newer than the reference
# (find -newercm, the test the refresh itself uses) and an untouched one is not; a new file cannot
# inherit an older change time on any file system. Never mark the copy's own entries: a link, an
# attribute or a write changes their change time.
mark() {
  local i=0
  : > "$TEST_ROOT/ref"
  : > "$TEST_ROOT/ref.tick"
  while [ -z "$(find "$TEST_ROOT/ref.tick" -newercm "$TEST_ROOT/ref" -print)" ] && [ "$i" -lt 5000 ]; do
    : > "$TEST_ROOT/ref.tick"
    i=$((i + 1))
  done
  rm -f "$TEST_ROOT/ref.tick"
}
# copied_again PATH: succeeds when PATH was written after the reference of mark.
copied_again() { [ -n "$(find "$1" -newercm "$TEST_ROOT/ref" -print -quit)" ]; }
# counts: what the last proof did with its copies.
counts() { jq -c '.evidence.own.copy_slots | {claimed, refreshed, made}' .vbw/record.json; }
# bump TEXT: commit a change to the file C1 reads, so the next proof runs it.
bump() {
  printf 'paid\n%s\n' "$1" > src/pay.txt
  git add src/pay.txt && git commit -q -m "feat(shop): $1"
}
prove_ok() {
  vbw_run prove "$@"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  jq -e '.evidence.passed' .vbw/record.json > /dev/null || { jq .evidence .vbw/record.json; return 1; }
}
# snap DIR: every file with its checksum, every link with its target and every
# folder of DIR, sorted; the copy's own .git file and .vbw (the record, which each proof commits) left out.
snap() {
  (cd "$1" && find . \( -name .git -o -path ./.vbw \) -prune -o \( -type f -exec cksum {} + \) -o \( -type l -exec sh -c 'for l; do printf "%s -> %s\n" "$l" "$(readlink "$l")"; done' sh {} + \) -o -type d -print) | LC_ALL=C sort
}
# in_slot N: slot N's copy is a repository of its own (R309): its git folder lies in the
# slot, outside the copy's tree, and git lists no worktree for it.
in_slot() {
  local s g
  s=$(cd -P "$(slot "$1")" && pwd -P) || return 1
  g=$(git -C "$(slot "$1")/tree" rev-parse --absolute-git-dir) && g=$(cd -P "$g" && pwd -P) || return 1
  case "$g" in
    "$s"/tree | "$s"/tree/*) echo "slot $1's git folder $g is in its tree"; return 1 ;;
    "$s"/*) ;;
    *) echo "slot $1's git folder $g is not in the slot"; return 1 ;;
  esac
  ! git worktree list --porcelain | grep -qF "/proof.keep.$1/tree" || { git worktree list; return 1; }
}
dead_pid() {
  local p
  sh -c 'exit 0' &
  p=$!
  wait "$p" || true
  printf '%s\n' "$p"
}
live_pid() {
  sleep 300 &
  PID_LIVE=$!
  LIVE+=("$PID_LIVE")
}
count() { find "$MARK" -name "$1.*" | wc -l | tr -d ' '; }
# code_head: the commit the last proof ran on (the proof commits the record after it).
code_head() { git log -1 --format=%H --invert-grep --grep='^chore(vbw): proof'; }
# add_sub: a submodule sub with an ignored deps/ folder, committed.
add_sub() {
  git init -q "$TEST_ROOT/subsrc"
  printf 'paid\n' > "$TEST_ROOT/subsrc/pay.txt"
  printf 'deps/\n' > "$TEST_ROOT/subsrc/.gitignore"
  git -C "$TEST_ROOT/subsrc" add pay.txt .gitignore
  git -C "$TEST_ROOT/subsrc" commit -q -m "chore: seed"
  git -c protocol.file.allow=always submodule add -q "file://$TEST_ROOT/subsrc" sub
  mkdir -p sub/deps && printf 'd1\n' > sub/deps/d.txt
  git add -A && git commit -q -m "chore: sub"
}
