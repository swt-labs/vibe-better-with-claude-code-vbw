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
# L1: the kernel on fixture projects whose checks run tools/cargo.sh, a stand-in for cargo test:
# it reads Cargo.toml, decides by file dates alone what to rebuild (find -newer opens no file),
# writes rustc's dep-info beside each build, runs b's build script when any file of package b is
# newer than its output, and writes dist/, build/ and __pycache__/ outputs. CARGO_LOG gets one
# line per run: the check's name, each crate compiled or fresh, each other build folder kept or
# absent. The tests pass only where the stand-in passes; real cargo is the probe's.

load helper
load fixture-helper

# cargo_project KIND: cargo (Cargo.toml), maven (pom.xml, no Cargo.toml) or config (Cargo.toml and
# .cargo/config.toml naming cargo-out as the target directory). Two checks of R1 run the stand-in;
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
  line="$line brun=ran"
else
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

setup_file() {
  fixture_build cargo cargo_project cargo
  fixture_build maven cargo_project maven
  fixture_build config cargo_project config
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
