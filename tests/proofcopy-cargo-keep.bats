#!/usr/bin/env bats
# R339 (T345, a user project on Rust: per-crate cargo test checks took 0.3-2.7 s warm and 93-130 s
# in a fresh or refreshed copy, because each refresh removed target/): a kept clean copy keeps
# its own Cargo build folder between runs, so a check rebuilds only the crates that changed.
#   - Cargo's build folder is the target/ beside a Cargo.toml of the project, or the target
#     directory set inside the project by .cargo/config.toml (build.target-dir). It is kept when
#     the next command claims the copy (the refresh) and between units of one command.
#   - A folder named target in a project without Cargo.toml (Maven, sbt), and every other build
#     folder (dist, build, __pycache__ and the rest), is still removed at each refresh and
#     between units. A build folder never comes from the working folder or another copy (R73);
#     a new copy, and every copy under vbw prove --full, starts without one.
#   - A changed source is rebuilt; a check whose build fails still fails.
#   - Reuse stays safe: Cargo checks an unchanged source by its date without opening it, so a
#     run's read list also names every source the kept folder's dep-info files name (rustc's
#     NAME.d), and every file of a package whose build script the folder holds; when VBW cannot
#     read them the list is null and the check runs again.
#   - Size limit (D883): a kept folder grown past 3 times its fresh build, or on a disk with
#     little free space (VBW_PROOFCOPY_DISK_KB="TOTAL FREE", a test-only reading of the disk),
#     is emptied before the run, which rebuilds once; the command says so and why. vbw doctor
#     shows each kept copy's size with its build folder's.
#   - Measured with real cargo (tools/probe-cargo-warm.sh, its figures in
#     tools/probes/cargo-warm.json): the warm run takes at most a third of the cold one.
# R363 (a user project on 2.1.42: a build-identity crate watching Cargo.lock, git's HEAD, logs/HEAD
# and index and every tracked source lost every run's read list): a build script's
# rerun-if-changed path outside its own package never drops the list. Resolved first (a relative
# one from its package's folder), it is a git read when it lies under the copy's git folder (in
# any spelling: the path git rev-parse --git-dir prints, the same folder through the copy's own
# path, DEST/.git/...), before every other rule; a read of the tracked file, or of every tracked
# file of the folder, it names inside the project; left out when it lies outside both. A
# dep-info source under the git folder is a git read too. A git read marks the run git: it is
# never reused and vbw mutate --none on its check is accepted on its reason, marked git.
# R366 (T366, a user project on 2.1.43: a commit-stamping crate made every check of its copy run
# again at every proof): a package's build-script output is its trace. Cargo opens it on every
# build or test whose crate graph includes the package, fresh or not, and on no other (D944), so
# VBW sets its access time back before each unit, and the package's dep-info, build outputs and
# rerun-if-changed reads (a git read included) join a unit's read list only when that unit moved
# the trace. A package with no build script has no trace and is read by every unit, as before.
# Where VBW cannot tell (the file system records no reads, the package has no build-script
# output, or two units of the copy ran at the same time) every check of the copy counts the
# build as read, or keeps no list, and the reason is said; a doubt costs a run, never a reuse.
# L1: the kernel on fixture projects whose checks run tools/cargo.sh, a stand-in for cargo test:
# it reads Cargo.toml, decides by file dates alone what to rebuild (find -newer opens no file),
# writes rustc's dep-info beside each build, runs b's build script when any file of package b is
# newer than its output (its output names each line of b/rerun.txt, when there is one, as a
# rerun-if-changed path, @GITDIR@ the copy's git folder as git rev-parse --git-dir prints it, read
# from .git only when named and only when the script runs), reads that output when the script
# does not run (as Cargo does, D944), and writes dist/, build/ and __pycache__/ outputs; or
# tools/stamp.sh, the stamp workspace's stand-in for cargo test -p (stamp_project). CARGO_LOG
# gets one line per run: the check's name, each crate compiled or fresh, each other build folder
# kept or absent. The tests pass only where the stand-in passes; real cargo is the probe's
# (tools/probe-cargo-trace.sh, tools/probes/cargo-trace.json).

load helper
load fixture-helper

# cargo_project KIND: cargo (Cargo.toml), maven (pom.xml, no Cargo.toml), config (Cargo.toml and
# .cargo/config.toml naming cargo-out as the target directory) or rerun (Cargo.toml, a and b each a
# package of its own, a Cargo.lock, a tracked folder c/ outside every package, and b's build script
# watching Cargo.lock, git's HEAD, logs/HEAD and index, and a/src). Two checks of R1 run the stand-in;
# check_jobs 1, so one kept copy holds every unit. The working folder holds build output of its
# own (target/, cargo-out/), which no copy may take.
cargo_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  printf 'target/\ncargo-out/\ndist/\nbuild/\n__pycache__/\n' > .gitignore
  mkdir -p a/src b/src b/proto tools
  printf 'paid\n' > a/src/lib.txt
  printf 'one\n' > b/src/lib.txt
  printf 'build script\n' > b/build.txt
  printf 'proto\n' > b/proto/x.txt
  case "$1" in
    maven) printf '<project/>\n' > pom.xml ;;
    config)
      printf '[workspace]\nmembers = ["a", "b"]\n' > Cargo.toml
      mkdir -p .cargo cargo-out
      printf '[build]\ntarget-dir = "cargo-out"\n' > .cargo/config.toml
      printf 'stale\n' > cargo-out/from-work ;;
    rerun)
      printf '[workspace]\nmembers = ["a", "b"]\n' > Cargo.toml
      printf '[package]\nname = "a"\n' > a/Cargo.toml
      printf '[package]\nname = "b"\n' > b/Cargo.toml
      printf '# the lockfile\n' > Cargo.lock
      mkdir -p c/d
      printf 'x\n' > c/x.txt
      printf 'y\n' > c/d/y.txt
      printf '%s\n' ../Cargo.lock @GITDIR@/HEAD @GITDIR@/logs/HEAD @GITDIR@/index ../a/src > b/rerun.txt ;;
    *) printf '[workspace]\nmembers = ["a", "b"]\n' > Cargo.toml ;;
  esac
  mkdir -p target/debug/deps
  printf 'paid\n' > target/debug/deps/liba.rlib
  printf 'stale\n' > target/from-work
  cat > tools/cargo.sh << 'SH'
cat Cargo.toml pom.xml > /dev/null 2>&1
t=target
if [ -f .cargo/config.toml ]; then t=$(sed -n 's/^target-dir = "\(.*\)"$/\1/p' .cargo/config.toml); fi
d=$t/debug
line=${2:-run}
for o in dist build __pycache__; do
  if [ -e "$o/out" ]; then line="$line $o=kept"; else line="$line $o=absent"; fi
  mkdir -p "$o" && echo out > "$o/out"
done
mkdir -p "$d/deps" "$d/build/b-1" "$d/build/b-2"
# stale OUT SOURCE...: OUT is missing or older than a source, judged by dates alone.
stale() {
  o=$1
  shift
  [ -f "$o" ] || return 0
  for f in "$@"; do [ -z "$(find "$f" -newer "$o")" ] || return 0; done
  return 1
}
# build NAME OUT SOURCE...: rebuild OUT when stale, writing rustc's dep-info beside it; a source
# holding "syntax error" fails the build as cargo does (exit 101).
build() {
  n=$1 o=$2
  shift 2
  if stale "$o" "$@"; then
    if grep -q 'syntax error' "$@"; then echo "error: could not compile $n"; exit 101; fi
    cat "$@" > "$o"
    { printf '%s: %s\n\n' "$PWD/$o" "$*"; for f in "$@"; do printf '%s:\n' "$f"; done; } > "${o%.*}.d"
    line="$line $n=compiled"
  else
    line="$line $n=fresh"
  fi
}
build a "$d/deps/liba.rlib" a/src/lib.txt
build b "$d/deps/libb.rlib" b/src/lib.txt
build bscript "$d/build/b-1/build_script_build-1" b/build.txt
# b's build script names no rerun-if-changed: it runs again when any file of package b changed.
if stale "$d/build/b-2/output" b/build.txt b/src/lib.txt b/proto/x.txt; then
  cat b/proto/x.txt > /dev/null
  : > "$d/build/b-2/output"
  if [ -f b/rerun.txt ]; then
    g=
    if grep -q @GITDIR@ b/rerun.txt; then g=$(cd "$(sed -n 's/^gitdir: //p' .git)" && pwd -P); fi
    sed "s|@GITDIR@|$g|; s|^|cargo:rerun-if-changed=|" b/rerun.txt > "$d/build/b-2/output"
  fi
  line="$line brun=ran"
else
  # Fresh, Cargo still reads the build script's output (the package's trace, D944).
  cat "$d/build/b-2/output" > /dev/null
  line="$line brun=fresh"
fi
[ -z "${CARGO_LOG:-}" ] || printf '%s\n' "$line" >> "$CARGO_LOG"
grep -qx paid "$d/deps/liba.rlib" || { echo "test pays ... FAILED: a built $(cat "$d/deps/liba.rlib")"; exit 101; }
echo "test result: ok"
SH
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["a/src/lib.txt", "b/src/lib.txt", "b/build.txt", "b/proto/x.txt"], after: [], role: "dev", tasks: ["pay"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tools/cargo.sh", "test", "C1"], files: ["tools/cargo.sh"]},
             {id: "C2", req: "R1", run: ["sh", "tools/cargo.sh", "test", "C2"], files: ["tools/cargo.sh"]}],
    rules: [{req: "R1", text: "paying prints paid", check: "C1"},
            {req: "R1", text: "paying prints paid, as the second check sees it", check: "C2"}]}' | "$VBW" apply > /dev/null
  jq '.plans[0].status = "done"' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
  "$VBW" config set check_jobs 1 > /dev/null
}

# stamp_project: D944's workspace. stampy's build script stamps the commit (its output watches git's
# HEAD and index), other depends on stampy, loner on neither; notes.txt is outside every package.
# C1, C2 and C3 run tools/stamp.sh, a stand-in for cargo test -p stampy, -p other and -p loner: it
# compiles each crate of the graph when its source is newer than its build, writing rustc's
# dep-info; runs stampy's build script (it reads .git, writes the script's dep-info and the output)
# when the output is missing or older than stampy/build.txt, and otherwise reads the output, as
# Cargo does for every run whose graph includes stampy (D944); a run of loner never opens it. With
# stampy/no-output in the commit the script leaves no output behind. check_jobs 1: one kept copy.
stamp_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Stamp\n\n## Requirements\n\n- R1 [auto] Each crate passes its tests\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  printf 'target/\n' > .gitignore
  printf '[workspace]\nmembers = ["stampy", "other", "loner"]\n' > Cargo.toml
  local p
  for p in stampy other loner; do
    mkdir -p "$p/src"
    printf '[package]\nname = "%s"\n' "$p" > "$p/Cargo.toml"
    printf '%s\n' "$p" > "$p/src/lib.txt"
  done
  printf 'stamp the commit\n' > stampy/build.txt
  printf 'notes\n' > notes.txt
  mkdir -p tools
  cat > tools/stamp.sh << 'SH'
d=target/debug
case $2 in stampy) g=stampy ;; other) g="stampy other" ;; *) g=$2 ;; esac
line=$1
mkdir -p "$d/deps" "$d/build/stampy-1" "$d/build/stampy-2"
for c in $g; do
  o=$d/deps/lib$c.rlib
  if [ ! -f "$o" ] || [ -n "$(find "$c/src/lib.txt" -newer "$o")" ]; then
    cat "$c/src/lib.txt" > "$o"
    printf '%s: %s\n' "$PWD/$o" "$c/src/lib.txt" > "$d/deps/lib$c.d"
    line="$line $c=compiled"
  else
    line="$line $c=fresh"
  fi
done
case " $g " in
  *" stampy "*)
    out=$d/build/stampy-2/output
    if [ ! -f "$out" ] || [ -n "$(find stampy/build.txt -newer "$out")" ]; then
      gd=$(cd "$(sed -n 's/^gitdir: //p' .git)" && pwd -P)
      printf '%s: %s\n' "$PWD/$d/build/stampy-1/build_script_build-1" stampy/build.txt > "$d/build/stampy-1/build_script_build-1.d"
      : > "$d/build/stampy-1/build_script_build-1"
      printf 'cargo:rerun-if-changed=%s/HEAD\ncargo:rerun-if-changed=%s/index\n' "$gd" "$gd" > "$out"
      line="$line stamp=ran"
    else
      cat "$out" > /dev/null
      line="$line stamp=fresh"
    fi
    [ ! -f stampy/no-output ] || rm -f "$out"
    ;;
esac
[ -z "${CARGO_LOG:-}" ] || printf '%s\n' "$line" >> "$CARGO_LOG"
echo "test result: ok"
SH
  jq -nc '{phases: [{id: "P1", title: "Stamp", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Crates", reqs: ["R1"], files: ["stampy/", "other/", "loner/"], after: [], role: "dev", tasks: ["crates"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tools/stamp.sh", "C1", "stampy"], files: ["tools/stamp.sh"]},
             {id: "C2", req: "R1", run: ["sh", "tools/stamp.sh", "C2", "other"], files: ["tools/stamp.sh"]},
             {id: "C3", req: "R1", run: ["sh", "tools/stamp.sh", "C3", "loner"], files: ["tools/stamp.sh"]}],
    rules: [{req: "R1", text: "stampy passes", check: "C1"},
            {req: "R1", text: "other passes", check: "C2"},
            {req: "R1", text: "loner passes", check: "C3"}]}' | "$VBW" apply > /dev/null
  jq '.plans[0].status = "done"' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  git add -A && git commit -q -m "feat(stamp): start"
  "$VBW" approve > /dev/null
  "$VBW" config set check_jobs 1 > /dev/null
}

setup_file() {
  fixture_build cargo cargo_project cargo
  fixture_build maven cargo_project maven
  fixture_build config cargo_project config
  fixture_build rerun cargo_project rerun
  fixture_build stamp stamp_project
  # A touch that sets no access time (-a): a file system that records no reads (R366); made once
  # for the file, as macOS checks a new executable on its first run.
  mkdir -p "$BATS_FILE_TMPDIR/noreads"
  printf '#!/bin/sh\nfor a in "$@"; do case "$a" in -*a*) exit 0 ;; esac; done\nexec %s "$@"\n' "$(command -v touch)" > "$BATS_FILE_TMPDIR/noreads/touch"
  chmod +x "$BATS_FILE_TMPDIR/noreads/touch"
}
setup() {
  fixture_copy cargo
  CARGO_LOG="$TEST_ROOT/cargo.log"
  : > "$CARGO_LOG"
  export CARGO_LOG
}
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# variant NAME: the test's project is fixture NAME instead.
variant() {
  fixture_copy "$1"
  CARGO_LOG="$TEST_ROOT/cargo.log"
  : > "$CARGO_LOG"
  export CARGO_LOG
}
slot() { printf '.vbw/runtime/proof.keep.%s/tree\n' "$1"; }
prove_ok() {
  run "$VBW" prove "$@" < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; cat "$CARGO_LOG"; return 1; }
  jq -e '.evidence.passed' .vbw/record.json > /dev/null || { jq .evidence .vbw/record.json; return 1; }
}
# touch_file FILE TEXT: append TEXT to FILE and commit it, so the checks that read FILE run again.
touch_file() {
  printf '%s\n' "$2" >> "$1"
  git add "$1" && git commit -q -m "chore(shop): $2"
}
# runs: how many runs of the stand-in CARGO_LOG holds.
runs() { wc -l < "$CARGO_LOG" | tr -d ' '; }
# run_line N: the stand-in's Nth run (from 1).
run_line() { sed -n "${1}p" "$CARGO_LOG"; }
# has LINE WORD...: LINE holds every WORD.
has() {
  local l=$1 w
  shift
  for w in "$@"; do
    case " $l " in *" $w "*) ;; *) echo "run '$l' lacks $w"; cat "$CARGO_LOG"; return 1 ;; esac
  done
}
# rerun_rounds ROUND...: in a kept copy of the project, reached through a link to its slot (so the
# copy's path as given is not its real path), after a cold build: one collection per ROUND, b's
# build-script output holding ROUND's entries, separated by "|". An entry is a rerun-if-changed
# path, a raw output line after %, a dep-info source after d: (its spaces escaped as rustc does),
# or an act after !: chmod-git or
# rm-git (the copy's .git file unreadable or gone) or chmod-output (the output unreadable), undone
# after the collection. @C@ is the copy's path as given, @P@ its real path, @G@ its git folder as
# git rev-parse --git-dir prints it, @L@ the same folder through the link. Each round reads the
# output, as a unit whose Cargo run includes package b does (R366). Prints one line per
# ROUND: the read list's {files, git}, or null when the collection fails.
rerun_rounds() {
  printf '%s\n' "$@" > "$TEST_ROOT/rounds"
  export R363_ROUNDS="$TEST_ROOT/rounds" R363_LINK="$TEST_ROOT/home/slot"
  run vbw_kernel '. "$VBW_LIB/proofcopy.sh"; . "$VBW_LIB/reads.sh"; mkdir -p "$VBW_RUNTIME"
    proofcopy_create_slots 1; s=$(dirname "$PROOF_COPY")/reads
    ln -s "$(dirname "$PROOF_COPY")" "$R363_LINK"; c=$R363_LINK/tree; l=$R363_LINK/git
    p=$(cd "$c" && pwd -P); g=$(cd "$c" && git rev-parse --git-dir)
    o=$c/target/debug/build/b-2/output; dd=$c/target/debug/deps/r363.d
    reads_reset "$c" "$s"; (cd "$c" && sh tools/cargo.sh test cold > /dev/null); reads_collect "$c" "$s" > /dev/null
    while IFS= read -r rest; do
      reads_reset "$c" "$s"; : > "$o"; rm -f "$dd"; act=
      while [ -n "$rest" ]; do
        e=${rest%%|*}
        if [ "$e" = "$rest" ]; then rest=; else rest=${rest#*|}; fi
        e=${e//@C@/$c}; e=${e//@P@/$p}; e=${e//@G@/$g}; e=${e//@L@/$l}
        case $e in
          %*) printf "%s\n" "${e#%}" >> "$o" ;;
          d:*) e=${e#d:}; printf "r363: %s\n" "${e// /\\ }" >> "$dd" ;;
          !*) act=${e#!} ;;
          *) printf "cargo:rerun-if-changed=%s\n" "$e" >> "$o" ;;
        esac
      done
      # The round is a unit whose Cargo run used package b: it read b'"'"'s build-script output (R366).
      cat "$o" > /dev/null
      case $act in
        chmod-git) chmod 000 "$c/.git" ;;
        rm-git) mv "$c/.git" "$R363_LINK/dotgit" ;;
        chmod-output) chmod 000 "$o" ;;
      esac
      if list=$(reads_collect "$c" "$s"); then printf "%s\n" "$list" | jq -c "{files, git}"; else echo null; fi
      case $act in
        chmod-git) chmod 644 "$c/.git" ;;
        rm-git) mv "$R363_LINK/dotgit" "$c/.git" ;;
        chmod-output) chmod 644 "$o" ;;
      esac
    done < "$R363_ROUNDS"'
}

@test "R339 keep: a Cargo project's target/ stays in its kept copy between the units of one command and at the next command's refresh; dist, build and __pycache__ are still removed" {
  prove_ok
  [ "$(runs)" -eq 2 ] || { cat "$CARGO_LOG"; false; }
  has "$(run_line 1)" a=compiled b=compiled
  has "$(run_line 2)" a=fresh b=fresh bscript=fresh brun=fresh dist=absent build=absent __pycache__=absent
  touch_file Cargo.toml '# a comment'
  prove_ok
  [ "$(runs)" -eq 4 ] || { cat "$CARGO_LOG"; false; }
  has "$(run_line 3)" a=fresh b=fresh bscript=fresh brun=fresh dist=absent build=absent __pycache__=absent
  has "$(run_line 4)" a=fresh b=fresh dist=absent build=absent __pycache__=absent
}

@test "R339 keep: a target/ in a project without Cargo.toml (Maven-style) is still removed at each refresh and between units" {
  variant maven
  prove_ok
  touch_file pom.xml '<!-- a comment -->'
  prove_ok
  [ "$(runs)" -eq 4 ] || { cat "$CARGO_LOG"; false; }
  local n
  for n in 1 2 3 4; do has "$(run_line "$n")" a=compiled b=compiled; done
}

@test "R339 keep: a target directory set inside the project by .cargo/config.toml is kept like target/, and is never copied in from the working folder" {
  variant config
  prove_ok
  [ ! -e "$(slot 1)/cargo-out/from-work" ] || { echo "the working folder's cargo-out/ was copied in"; false; }
  has "$(run_line 1)" a=compiled
  has "$(run_line 2)" a=fresh b=fresh
  touch_file Cargo.toml '# a comment'
  prove_ok
  has "$(run_line 3)" a=fresh b=fresh brun=fresh
  [ ! -e "$(slot 1)/cargo-out/from-work" ] || { echo "the working folder's cargo-out/ was copied in at the refresh"; false; }
}

@test "R339 keep: a new copy and every copy under vbw prove --full start without a build folder; the working folder's target/ is never copied in" {
  prove_ok
  [ ! -e "$(slot 1)/target/from-work" ] || { echo "the working folder's target/ was copied in"; false; }
  has "$(run_line 1)" a=compiled b=compiled
  prove_ok --full
  has "$(run_line 3)" a=compiled b=compiled bscript=compiled brun=ran
  [ ! -e "$(slot 1)/target/from-work" ] || { echo "the working folder's target/ was copied in under --full"; false; }
}

@test "R339 build: in a kept copy a break is red, a break the build fails on stays red though earlier output is there, and once the break is gone the check is green again, rebuilding only the changed crate" {
  prove_ok
  printf 'unpaid\n' > a/src/lib.txt
  run "$VBW" mutate P1.1 R1.1 "pays nothing" a/src/lib.txt < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.plans[0].mutations[-1] | .result == "red" and .checks.C1 == "red"' .vbw/record.json || { jq '.plans[0].mutations' .vbw/record.json; false; }
  git checkout -q -- a/src/lib.txt
  printf 'syntax error\n' > a/src/lib.txt
  run "$VBW" mutate P1.1 R1.1 "does not compile" a/src/lib.txt < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.plans[0].mutations[-1] | .result == "red" and .checks.C1 == "red"' .vbw/record.json || { jq '.plans[0].mutations' .vbw/record.json; false; }
  git checkout -q -- a/src/lib.txt
  touch_file Cargo.toml '# a comment'
  local before
  before=$(runs)
  prove_ok
  [ "$(runs)" -gt "$before" ] || { echo "the proof ran no check"; cat "$CARGO_LOG"; false; }
  has "$(run_line "$((before + 1))")" a=compiled b=fresh bscript=fresh brun=fresh
}

@test "R339 reads: a warm run's read list names every source the kept folder's dep-info names and every file of a package whose build script it holds, though Cargo only checked their dates; unreadable dep-info leaves no list" {
  run vbw_kernel '. "$VBW_LIB/proofcopy.sh"; . "$VBW_LIB/reads.sh"; mkdir -p "$VBW_RUNTIME"
    proofcopy_create_slots 1; c=$PROOF_COPY; s=$(dirname "$c")/reads
    reads_reset "$c" "$s"; (cd "$c" && sh tools/cargo.sh test cold > /dev/null); reads_collect "$c" "$s" > /dev/null
    reads_reset "$c" "$s"; (cd "$c" && sh tools/cargo.sh test warm > /dev/null); reads_collect "$c" "$s" | jq -c .files
    reads_reset "$c" "$s"; (cd "$c" && sh tools/cargo.sh test warm2 > /dev/null); chmod 000 "$c/target/debug/deps/liba.d"
    if l=$(reads_collect "$c" "$s"); then printf "%s\n" "$l" | jq -c .; else echo null; fi
    chmod 644 "$c/target/debug/deps/liba.d"
    reads_reset "$c" "$s"; (cd "$c" && sh tools/cargo.sh test warm3 > /dev/null); rm -f "$c"/target/debug/build/b-1/*.d
    reads_collect "$c" "$s" | jq -c .files'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  has "$(run_line 2)" a=fresh b=fresh bscript=fresh brun=fresh
  printf '%s\n' "${lines[0]}" | jq -e 'index("a/src/lib.txt") and index("b/src/lib.txt") and index("b/build.txt") and index("b/proto/x.txt")' \
    || { echo "warm run's read list: ${lines[0]}"; false; }
  [ "${lines[1]}" = null ] || { echo "a list was vouched for over unreadable dep-info: ${lines[1]}"; false; }
  # With the build script's dep-info gone no package is named, yet the sources of the crates'
  # own dep-info (liba.d, libb.d) still are.
  printf '%s\n' "${lines[2]}" | jq -e 'index("a/src/lib.txt") and index("b/src/lib.txt")' \
    || { echo "the sources of the crates' dep-info are not named: ${lines[2]}"; false; }
}

@test "R339 reads: a source Cargo only checked by its date, once changed, makes the check run again at the next proof, never reused" {
  prove_ok
  printf 'paid\nmore\n' > a/src/lib.txt
  git add a/src/lib.txt && git commit -q -m "feat(shop): a grows"
  prove_ok
  [ "$(runs)" -eq 4 ] || { cat "$CARGO_LOG"; false; }
  has "$(run_line 3)" a=compiled b=fresh brun=fresh
  # The warm run's stored read list vouches for b's source, which it never opened. A file system
  # that does not record a copied file as read (the probe says so: a Docker Desktop overlay) keeps
  # no read list by design and reuses nothing; there the list is null and the checks below still hold.
  local store
  store="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  if printf '%s\n' "$output" | grep -qF 'this file system does not record'; then
    jq -e '.runs["check:C1"].reads == null' "$store" > /dev/null || { jq -c '.runs["check:C1"]' "$store"; false; }
  else
    jq -e '.runs["check:C1"].reads | type == "array" and index("b/src/lib.txt") != null' "$store" > /dev/null \
      || { jq -c '.runs["check:C1"]' "$store"; false; }
  fi
  touch_file b/src/lib.txt 'two'
  prove_ok
  [ "$(runs)" -eq 6 ] || { echo "a check was reused after b/src/lib.txt changed"; cat "$CARGO_LOG"; false; }
}

@test "R339 size: a kept build folder grown past 3 times its fresh build is emptied before the next run, which rebuilds once, and the command says so; so is one on a disk with little free space" {
  prove_ok
  head -c 2000000 /dev/zero > "$(slot 1)/target/debug/junk"
  touch_file Cargo.toml '# one'
  prove_ok
  printf '%s\n' "$output" | grep -qE 'emptied the kept build folder target/ .*fresh build' || { echo "$output"; false; }
  has "$(run_line 3)" a=compiled b=compiled
  [ ! -e "$(slot 1)/target/debug/junk" ] || { echo "the folder was not emptied"; false; }
  touch_file Cargo.toml '# two'
  prove_ok
  ! printf '%s\n' "$output" | grep -q 'emptied the kept build folder' || { echo "emptied again: $output"; false; }
  has "$(run_line 5)" a=fresh b=fresh
  touch_file Cargo.toml '# three'
  VBW_PROOFCOPY_DISK_KB="100000000 1000000" prove_ok
  printf '%s\n' "$output" | grep -qE 'emptied the kept build folder target/ .*disk' || { echo "$output"; false; }
  has "$(run_line 7)" a=compiled b=compiled
}

@test "R339 doctor: vbw doctor shows each kept copy's size and, beside it, its kept build folder's" {
  prove_ok
  run "$VBW" doctor < /dev/null
  printf '%s\n' "$output" | grep -qE 'proof\.keep\.1 [0-9]+\.[0-9] [MG]B \(build folder target/ [0-9]+\.[0-9] [MG]B\)' || { echo "$output"; false; }
}

@test "R339 docs: docs/proof.md's Kept copies section says which build folders are kept, why, how large they may grow and how to free them" {
  local section
  section=$(awk '/^#### Kept copies/ { on = 1; print; next } on && /^###/ { on = 0 } on' "$REPO_ROOT/docs/proof.md")
  [ -n "$section" ] || { echo "no Kept copies section"; false; }
  printf '%s\n' "$section" | grep -qF 'target/' || { echo "target/ is not named"; false; }
  printf '%s\n' "$section" | grep -qF 'Cargo.toml' || { echo "Cargo.toml is not named"; false; }
  printf '%s\n' "$section" | grep -qF 'build.target-dir' || { echo "build.target-dir is not named"; false; }
  printf '%s\n' "$section" | grep -qE 'Cargo[^.]*(rebuild|fingerprint|decides)' || { echo "why (Cargo decides what to rebuild) is not said"; false; }
  printf '%s\n' "$section" | grep -qE '`dist`|`dist/`' || { echo "the other build folders are not named"; false; }
  printf '%s\n' "$section" | grep -qE '(3|three) times' || { echo "the size limit is not given"; false; }
  printf '%s\n' "$section" | grep -qF 'vbw doctor' || { echo "where to see the sizes is not said"; false; }
  printf '%s\n' "$section" | grep -qE 'vbw prove --full|proof\.keep' || { echo "how to free them is not said"; false; }
}

@test "R339 measured: tools/probes/cargo-warm.json records a real cargo workspace check run cold, then warm in a kept copy: the warm run takes at most a third of the cold one, with the machine, cargo's version and the evidence level" {
  local f="$REPO_ROOT/tools/probes/cargo-warm.json"
  [ -f "$REPO_ROOT/tools/probe-cargo-warm.sh" ] || { echo "no tools/probe-cargo-warm.sh"; false; }
  [ -f "$f" ] || { echo "no $f"; false; }
  jq -e '(.cold_s | type == "number" and . > 0) and (.warm_s | type == "number" and . > 0) and .warm_s * 3 <= .cold_s
    and (.cargo | test("^cargo [0-9]")) and (.machine | type == "string" and length > 0) and (.evidence | test("^L[0-9]"))
    and (.crates | type == "number" and . >= 2)' "$f" || { cat "$f"; false; }
}

@test "R363 reads: a rerun-if-changed path inside the project but outside its package reads that file, relative or absolute; a folder reads its tracked files; a path naming nothing tracked adds nothing; the list stays git false" {
  variant rerun
  rerun_rounds "" "../Cargo.lock|@P@/a/Cargo.toml|%cargo::rerun-if-changed=@C@/c/x.txt|../c/d|../nothing-here|../target|@C@/b/proto"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "${#lines[@]}" -eq 2 ] || { echo "$output"; false; }
  printf '%s\n' "${lines[0]}" | jq -e '(.files | type == "array") and .git == false' > /dev/null \
    || { echo "a copy whose build script names no outside path: ${lines[0]}"; false; }
  printf '%s\n' "${lines[1]}" | jq -e '.git == false and (.files | index("Cargo.lock") and index("a/Cargo.toml") and index("c/x.txt") and index("c/d/y.txt"))
    and all(.files[]; (startswith("target/") or startswith("nothing-here")) | not)' > /dev/null \
    || { echo "paths inside the project: ${lines[1]}"; false; }
}

@test "R363 reads: a path under the copy's git folder, in every spelling and to any file there, marks the list git and keeps it; so does a dep-info source there" {
  variant rerun
  rerun_rounds "@G@/HEAD" "@L@/refs/heads/main" "@C@/.git/index" "@P@/.git/logs/HEAD" "../.git/packed-refs" "../../git/logs/HEAD" \
    "%cargo::rerun-if-changed=@G@/index" "d:@G@/HEAD" "d:@L@/packed-refs"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "${#lines[@]}" -eq 9 ] || { echo "$output"; false; }
  local i
  for i in 0 1 2 3 4 5 6 7 8; do
    printf '%s\n' "${lines[$i]}" | jq -e '.git == true and (.files | type == "array")' > /dev/null \
      || { echo "round $((i + 1)) was not a git read with a list: ${lines[$i]}"; false; }
  done
}

@test "R363 reads: a path outside both the project and its git folder is left out and the list kept, git false, as an absolute dep-info path outside the project is" {
  variant rerun
  rerun_rounds "../Cargo.lock|$HOME/.cargo/registry/src/x/lib.rs|/usr/lib/libz.dylib|../../elsewhere/x.rs|@G@-x/HEAD|../../../../../../../../../../../../../../../../x.rs|d:/usr/lib/libz.dylib"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "${lines[0]}" | jq -e '.git == false and (.files | index("Cargo.lock"))
    and all(.files[]; (startswith("/") or test("(^|/)\\.\\.(/|$)") or test("x\\.rs$|libz|HEAD")) | not)' > /dev/null \
    || { echo "paths outside the project: ${lines[0]}"; false; }
}

@test "R363 reads: with the copy's .git file unreadable or gone the collection fails, a git path never taken for one outside the project; an unreadable build-script output still leaves no list" {
  variant rerun
  # The copy with no .git file goes last: that collection fails before the run is closed, so every later one would too.
  rerun_rounds "@C@/b/build.txt|!chmod-git" "@C@/b/build.txt|!chmod-output" "@C@/b/build.txt" "@C@/b/build.txt|!rm-git"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "${lines[0]}" = null ] || { echo "a list over an unreadable .git file: ${lines[0]}"; false; }
  [ "${lines[1]}" = null ] || { echo "a list over an unreadable build-script output: ${lines[1]}"; false; }
  printf '%s\n' "${lines[2]}" | jq -e '.files | type == "array"' > /dev/null || { echo "no list once all is readable again: ${lines[2]}"; false; }
  [ "${lines[3]}" = null ] || { echo "a list with no .git file: ${lines[3]}"; false; }
}

@test "R363 proof: the field report: a crate watching Cargo.lock, git's HEAD, logs/HEAD and index and a source folder keeps a read list marked git; its checks run at every proof; vbw mutate --none on one is accepted and marked git" {
  variant rerun
  prove_ok
  if printf '%s\n' "$output" | grep -qF 'this file system does not record'; then skip "this file system records no reads"; fi
  local store
  store="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  # C2 ran warm: the build script did not run and nothing opened .git, so only its output marks it.
  has "$(run_line 2)" brun=fresh
  jq -e '.runs["check:C2"] | .git == true and (.reads | type == "array")' "$store" > /dev/null || { jq -c '.runs["check:C2"]' "$store"; false; }
  touch_file c/x.txt two
  prove_ok
  [ "$(runs)" -eq 4 ] || { echo "a check marked git was reused"; cat "$CARGO_LOG"; false; }
  has "$(run_line 3)" brun=fresh
  printf '%s\n' "$output" | grep -qE 'C1 pass .*ran: reads the project through git' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE 'C2 pass .*ran: reads the project through git' || { echo "$output"; false; }
  jq -e '.runs["check:C1"] | .git == true and (.reads | type == "array")' "$store" > /dev/null || { jq -c '.runs["check:C1"]' "$store"; false; }
  run "$VBW" mutate P1.1 R1.1 --none "the build stamps the commit it was built from" < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qF 'reads the project through git' || { echo "$output"; false; }
  jq -e '.plans[0].mutations[-1] | .rule == {req: "R1", k: 1} and .git == true and (.none | length > 0)' .vbw/record.json > /dev/null \
    || { jq -c '.plans[0].mutations' .vbw/record.json; false; }
}

@test "R363 proof: a tracked file outside its package that a build script watches, once changed, makes the check run again; while it is unchanged the check is reused" {
  variant rerun
  printf '../Cargo.lock\n' > b/rerun.txt
  git add b/rerun.txt && git commit -q -m "chore(shop): b watches the lockfile only"
  prove_ok
  touch_file c/x.txt two
  prove_ok
  [ "$(runs)" -eq 2 ] || { echo "a check was not reused though nothing it read changed"; printf '%s\n' "$output"; cat "$CARGO_LOG"; false; }
  touch_file Cargo.lock '# two'
  prove_ok
  [ "$(runs)" -eq 4 ] || { echo "a check was reused after Cargo.lock changed"; printf '%s\n' "$output"; cat "$CARGO_LOG"; false; }
}

@test "R363 docs: docs/proof.md's Reuse of results paragraph for Rust copies says what each kind of rerun-if-changed path does, and that a copy where a crate watching git files was built reads through git and runs its checks at every proof" {
  local para
  para=$(grep '^Reuse of results: a check in a Rust copy' "$REPO_ROOT/docs/proof.md")
  [ -n "$para" ] || { echo "no Reuse of results paragraph for Rust copies"; false; }
  printf '%s\n' "$para" | grep -qF 'rerun-if-changed' || { echo "rerun-if-changed is not named: $para"; false; }
  printf '%s\n' "$para" | grep -qE 'tracked file' || { echo "a path inside the project (its tracked files) is not said: $para"; false; }
  printf '%s\n' "$para" | grep -qE 'git folder' || { echo "a path into the copy's git folder is not said: $para"; false; }
  printf '%s\n' "$para" | grep -qE 'outside the project[^.]*left out|left out[^.]*outside the project' || { echo "a path outside the project being left out is not said: $para"; false; }
  printf '%s\n' "$para" | grep -qE "git folder[^.]*read through git" || { echo "a path in the git folder being a read through git is not said: $para"; false; }
  printf '%s\n' "$para" | grep -qF 'through git' || { echo "reading through git is not said: $para"; false; }
  printf '%s\n' "$para" | grep -qE 'every (check|proof)[^.]*every proof|runs? again at every proof' || { echo "running at every proof is not said: $para"; false; }
}

# --- R366: a kept build counts as read only by the checks whose Cargo run used it ------------

# trace_rounds VARIANT STEP...: in the one kept copy of fixture VARIANT, after a cold build when the
# fixture has a stand-in, one unit per STEP: reads_reset, the STEP (a shell line run in the copy, or
# "-" for nothing), then reads_collect. Prints one line per STEP: the read list as compact JSON, or
# null when the collection fails. The access times are set by the steps themselves: no real cargo.
trace_rounds() {
  variant "$1"
  shift
  printf '%s\n' "$@" > "$TEST_ROOT/steps"
  export R366_STEPS="$TEST_ROOT/steps"
  run vbw_kernel '. "$VBW_LIB/proofcopy.sh"; . "$VBW_LIB/reads.sh"; mkdir -p "$VBW_RUNTIME"
    proofcopy_create_slots 1; c=$PROOF_COPY; s=$(dirname "$c")/reads
    if [ -f "$c/tools/cargo.sh" ]; then
      reads_reset "$c" "$s"; (cd "$c" && sh tools/cargo.sh test cold > /dev/null); reads_collect "$c" "$s" > /dev/null
    fi
    while IFS= read -r step; do
      if [ "$step" = again ]; then reads_reset "$c" "$s"; continue; fi
      reads_reset "$c" "$s"
      [ "$step" = - ] || (cd "$c" && eval "$step") > /dev/null 2>&1
      if list=$(reads_collect "$c" "$s"); then printf "%s\n" "$list" | jq -c .; else echo null; fi
    done < "$R366_STEPS"'
}

@test "R366 reads: a unit that read package b's build-script output (its trace) gets b's dep-info sources, package files and git read; the next unit, which did not, gets none of them, while package a, which has no build script, is read by both" {
  trace_rounds rerun 'cat target/debug/build/b-2/output' 'cat a/src/lib.txt' 'sh tools/cargo.sh test warm' -
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "${#lines[@]}" -eq 4 ] || { echo "$output"; false; }
  # A unit that reads nothing of a's own still counts a's dep-info: a has no build script, so no trace to tell by.
  printf '%s\n' "${lines[3]}" | jq -e '.git == false and .files == ["a/src/lib.txt"]' > /dev/null \
    || { echo "a package without a build script is not counted by a unit that read nothing: ${lines[3]}"; false; }
  printf '%s\n' "${lines[0]}" | jq -e '.git == true and (.files | index("b/build.txt") and index("b/proto/x.txt") and index("b/src/lib.txt") and index("Cargo.lock") and index("a/src/lib.txt"))' > /dev/null \
    || { echo "a unit that read b's trace: ${lines[0]}"; false; }
  printf '%s\n' "${lines[1]}" | jq -e '.git == false and (.files | index("a/src/lib.txt")) and all(.files[]; (startswith("b/") or . == "Cargo.lock") | not)' > /dev/null \
    || { echo "a unit that did not read b's trace was given b's build: ${lines[1]}"; false; }
  printf '%s\n' "${lines[2]}" | jq -e '.git == true and (.files | index("b/build.txt") and index("a/src/lib.txt"))' > /dev/null \
    || { echo "a warm stand-in run (Cargo reads b's output, fresh): ${lines[2]}"; false; }
}

@test "R366 reads: a package whose build script left no output has no trace, so every unit of the copy counts its build as read and the list names the reason; two units of the copy at the same time never split a trace; a project without Cargo reads as before" {
  trace_rounds rerun 'rm -f target/debug/build/b-2/output; cat a/src/lib.txt'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "${lines[0]}" | jq -e '(.files | index("b/build.txt") and index("b/proto/x.txt") and index("b/src/lib.txt")) and (tostring | test("no build-script output"))' > /dev/null \
    || { echo "a package with no build-script output was left out, or no reason was given: ${lines[0]}"; false; }
  # A second unit began in the copy before the first was collected: the trace cannot be split.
  trace_rounds rerun again 'cat a/src/lib.txt'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "${lines[0]}" = null ] || { echo "units at the same time: the check keeps no read list, expected null: ${lines[0]}"; false; }
  trace_rounds maven 'cat a/src/lib.txt'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "${lines[0]}" | jq -e '.files == ["a/src/lib.txt"] and .git == false and (tostring | test("build-script|same time") | not)' > /dev/null \
    || { echo "a project without Cargo.toml: ${lines[0]}"; false; }
}

@test "R366 proof: in D944's workspace (stampy's build script watches git, other depends on stampy, loner on neither) a new commit re-runs the checks of stampy and other, each naming stampy's build as the cause, and reuses loner's check" {
  variant stamp
  prove_ok
  if printf '%s\n' "$output" | grep -qF 'this file system does not record'; then skip "this file system records no reads"; fi
  [ "$(runs)" -eq 3 ] || { cat "$CARGO_LOG"; false; }
  local store
  store="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  jq -e '.runs["check:C3"] | .git == false and (.reads | type == "array")' "$store" > /dev/null || { jq -c '.runs["check:C3"]' "$store"; false; }
  touch_file notes.txt two
  prove_ok
  [ "$(runs)" -eq 5 ] || { echo "loner's check ran again, or a check of stampy or other was reused"; printf '%s\n' "$output"; cat "$CARGO_LOG"; false; }
  printf '%s\n' "$output" | grep -qE 'C1 pass .*ran: .*through git.*stampy' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE 'C2 pass .*ran: .*through git.*stampy' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE 'C3 pass .* reused' || { echo "$output"; false; }
}

@test "R366 proof: a package whose build script leaves no output makes every check of the copy count its build as read, and the proof says so in one line naming the reason; where the file system records no reads, every check runs and the proof says that instead" {
  variant stamp
  : > stampy/no-output
  git add stampy/no-output && git commit -q -m "chore(stamp): stampy leaves no output"
  prove_ok
  if printf '%s\n' "$output" | grep -qF 'this file system does not record'; then skip "this file system records no reads"; fi
  [ "$(printf '%s\n' "$output" | grep -c 'no build-script output')" -eq 1 ] || { echo "not one line naming the missing build-script output:"; printf '%s\n' "$output"; false; }
  local before
  before=$(runs)
  touch_file notes.txt two
  PATH="$BATS_FILE_TMPDIR/noreads:$PATH" prove_ok
  [ "$(runs)" -eq $((before + 3)) ] || { echo "a check was reused where the file system records no reads"; printf '%s\n' "$output"; cat "$CARGO_LOG"; false; }
  printf '%s\n' "$output" | grep -qF 'does not record which files are read' || { echo "$output"; false; }
}

@test "R366 measured: tools/probes/cargo-trace.json records D944's probe repeated on Linux (ext4, relatime, current stable cargo): a build's output keeps its set-back access time under build and test of loner, and loses it under build and test of other and stampy and test --workspace" {
  local f="$REPO_ROOT/tools/probes/cargo-trace.json"
  [ -f "$REPO_ROOT/tools/probe-cargo-trace.sh" ] || { echo "no tools/probe-cargo-trace.sh"; false; }
  [ -f "$f" ] || { echo "no $f"; false; }
  jq -e '[.runs[] | select(.os == "linux")] | length >= 1 and all(.[];
      .fs == "ext4" and (.mount | test("(^|,)relatime(,|$)")) and (.mount | test("noatime") | not)
      and (.cargo | test("^cargo [0-9]")) and (.machine | type == "string" and length > 0) and (.evidence | test("^L[0-9]"))
      and (.date | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}"))
      and .moved == {"build -p loner": false, "test -p loner": false, "build -p other": true, "test -p other": true,
                     "build -p stampy": true, "test -p stampy": true, "test --workspace": true})' "$f" || { cat "$f"; false; }
}

@test "R366 docs: docs/proof.md's Reuse of results paragraph for Rust copies says a build counts as read only by the checks whose Cargo run used it, by the access time of its build-script output, and when every check of the copy still counts it as read and how the proof says so" {
  local para
  para=$(grep '^Reuse of results: a check in a Rust copy' "$REPO_ROOT/docs/proof.md")
  [ -n "$para" ] || { echo "no Reuse of results paragraph for Rust copies"; false; }
  ! printf '%s\n' "$para" | grep -qF 'until VBW can tell which checks use that build' || { echo "the paragraph still says VBW cannot tell: $para"; false; }
  printf '%s\n' "$para" | grep -qF 'build-script output' || { echo "the trace (the build-script output) is not named: $para"; false; }
  printf '%s\n' "$para" | grep -qF 'access time' || { echo "the access time is not named: $para"; false; }
  printf '%s\n' "$para" | grep -qE 'only (by )?the checks whose' || { echo "only the checks whose Cargo run used the package is not said: $para"; false; }
  printf '%s\n' "$para" | grep -qF 'every check of the copy' || { echo "the fallback (every check of the copy) is not said: $para"; false; }
  printf '%s\n' "$para" | grep -qF 'does not record which files are read' || { echo "a file system that records no reads is not named: $para"; false; }
  printf '%s\n' "$para" | grep -qF 'no build-script output' || { echo "a package with no build-script output is not named: $para"; false; }
  printf '%s\n' "$para" | grep -qF 'ran at the same time' || { echo "units that ran at the same time are not named: $para"; false; }
  printf '%s\n' "$para" | grep -qE 'says so in one line' || { echo "the line the proof prints is not said: $para"; false; }
  printf '%s\n' "$para" | grep -qF 'keeps no read list' || { echo "the concurrent case (no read list, runs again) is not said: $para"; false; }
  ! printf '%s\n' "$para" | grep -qE 'In three cases' || { echo "the paragraph still promises a line for three cases: $para"; false; }
}
