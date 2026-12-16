#!/usr/bin/env bats
# R341 (T359, D894; docs/proof.md "Kept copies"): when a command claims a kept clean
# copy, the refresh rewrites only the tracked files whose content differs from the
# project's HEAD, on every system. VBW's own read tracking sets access times back
# (touch -a), which moves a file's change time; on Linux git 2.43 a reset --hard then
# rewrote every such file, so Cargo saw new dates and rebuilt the whole workspace at
# every command. The refresh compares by content first (the copy's index is
# refreshed), so:
#   - a tracked file whose change time or modification date moved but whose content
#     did not keeps its modification date;
#   - a file that differs between the copy's commit and the new HEAD is rewritten;
#   - a file a unit changed is restored, though the unit put back its size and date;
#   - the index refresh finding such a file does not stop the refresh, and git clean
#     still removes what a unit left;
#   - no git setting of the copy changes (never core.trustctime=false);
#   - each submodule of the copy is refreshed the same way.
# L1: the kernel on the kept-copy fixture (tests/proofcopy-helper.bash). On macOS a
# touch -a leaves the change time alone, so the moved modification date is the case
# that shows the rewrite there; on Linux both are (tools/test-linux.sh).

load helper
load fixture-helper
load proofcopy-helper

setup_file() { fixture_build keep keep_project; }
setup() {
  fixture_copy keep
  touch -m -t 202001010000.30 "$TEST_ROOT/ref2020"
}
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# mtime FILE: FILE's modification time as the system prints it, to the nanosecond where kept.
mtime() { stat -c '%y' "$1" 2> /dev/null || stat -f '%Fm' "$1"; }
# kept_old FILE: FILE's modification date is still the one of 2020 the case gave it.
kept_old() {
  [ -z "$(find "$1" -newer "$TEST_ROOT/ref2020" -print)" ] || { echo "$1 was rewritten: $(mtime "$1")"; return 1; }
}
# kept_copy: the last proof claimed the kept copy and made none: the refresh did not fail.
kept_copy() {
  jq -e '.evidence.own.copy_slots | .claimed == 1 and .made == 0' .vbw/record.json > /dev/null || { counts; return 1; }
}
# config DIR: every git setting of the repository in DIR, its own config file's.
config() { git -C "$1" config --list --local --show-origin; }

@test "R341 dates: a tracked file whose change time or modification date moved but whose content did not keeps its date at the next refresh; a file HEAD changed is rewritten; the copy's git config is unchanged" {
  local t m2 m3 cfg
  prove_ok
  t="$(slot 1)/tree"
  # What read tracking does: the access time set back, so only the change time moves.
  touch -a -t 202001010000 "$t/tests/two.sh"
  # The modification date moved, the content stayed.
  touch -m -t 202001010000 "$t/tests/three.sh"
  m2=$(mtime "$t/tests/two.sh")
  m3=$(mtime "$t/.gitignore")
  cfg=$(config "$t")
  bump two
  prove_ok
  kept_copy
  [ "$(cat "$t/src/pay.txt")" = "$(printf 'paid\ntwo')" ] || { cat "$t/src/pay.txt"; false; }
  [ "$(mtime "$t/tests/two.sh")" = "$m2" ] || { echo "tests/two.sh was rewritten: $m2 -> $(mtime "$t/tests/two.sh")"; false; }
  kept_old "$t/tests/three.sh"
  [ "$(mtime "$t/.gitignore")" = "$m3" ] || { echo ".gitignore was rewritten"; false; }
  [ "$(config "$t")" = "$cfg" ] || { echo "the copy's git config changed:"; config "$t"; false; }
  ! git -C "$t" config --get core.trustctime > /dev/null || { echo "core.trustctime is set"; false; }
}

@test "R341 content: a tracked file a unit changed is restored at the next refresh though it kept its size and date; the index refresh finding it does not stop the refresh and git clean still runs" {
  local t
  prove_ok
  t="$(slot 1)/tree"
  cp -p "$t/tests/two.sh" "$TEST_ROOT/two.orig"
  # Same size, other bytes, the old modification date put back.
  printf 'grep -qx PAID src/pay.txt\n' > "$t/tests/two.sh"
  touch -m -r "$TEST_ROOT/two.orig" "$t/tests/two.sh"
  echo stray > "$t/stray"
  bump two
  prove_ok
  kept_copy
  cmp -s "$t/tests/two.sh" "$TEST_ROOT/two.orig" || { echo "tests/two.sh was not restored:"; cat "$t/tests/two.sh"; false; }
  [ ! -e "$t/stray" ] || { echo "git clean did not run"; false; }
}

@test "R341 sub: in a submodule of a kept copy a file whose date moved but whose content did not keeps it, a file a unit changed is restored, and the submodule's git config is unchanged" {
  local t cfg
  add_sub
  prove_ok --full
  t="$(slot 1)/tree"
  touch -m -t 202001010000 "$t/sub/.gitignore"
  cp -p "$t/sub/pay.txt" "$TEST_ROOT/pay.orig"
  printf 'PAID\n' > "$t/sub/pay.txt"
  touch -m -r "$TEST_ROOT/pay.orig" "$t/sub/pay.txt"
  cfg=$(config "$t/sub")
  bump two
  prove_ok
  kept_copy
  kept_old "$t/sub/.gitignore"
  [ "$(cat "$t/sub/pay.txt")" = paid ] || { cat "$t/sub/pay.txt"; false; }
  [ "$(config "$t/sub")" = "$cfg" ] || { echo "the submodule copy's git config changed:"; config "$t/sub"; false; }
}
