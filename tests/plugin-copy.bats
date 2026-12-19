#!/usr/bin/env bats
# R372, R373 (T378, D955): a test that needs its own copy of the plugin builds it with one
# shared helper, tests/plugin-copy.bash (load plugin-copy, after load helper):
#   vbw_plugin_copy DEST [FILE...]
# DEST gets every folder of the plugin ($PLUGIN_ROOT) as a real folder and every file as a
# link to the plugin's own file, except each FILE (a path inside the plugin, such as
# .claude-plugin/plugin.json or lib/record.sh), which is a real copy the test may change. A
# kernel started from DEST/bin/vbw finds DEST/lib and DEST/.claude-plugin and runs from DEST.
# Making the copy reads no file of the plugin but the named ones, and a command run from it
# reads only what it opens, so the proof sees only the plugin files the test runs or reads
# (a whole-plugin cp -R read all 247 of them, plugin/VERSION and plugin/CHANGELOG.md among
# them, in 57 units on 2026-12-19). A write through a link would reach the real file, so the
# helper makes it loud: vbw_plugin_copy_check, which vbw_teardown runs, fails the test
# naming each file of the plugin changed since the copy was made. The cases here copy a
# stand-in plugin (bin, lib, .claude-plugin, VERSION and CHANGELOG.md of the real one) so
# the repository's own plugin is never written. L1.

load helper
load plugin-copy
load fixture-helper

# stand_in DIR: a plugin to copy from, made of real files of the plugin under test.
stand_in() {
  mkdir -p "$1"
  cp -R "$PLUGIN_ROOT/bin" "$PLUGIN_ROOT/lib" "$PLUGIN_ROOT/.claude-plugin" "$1/"
  cp "$PLUGIN_ROOT/VERSION" "$PLUGIN_ROOT/CHANGELOG.md" "$1/"
  mkdir -p "$1/packs/rust"
  printf '{"name": "rust", "patterns": ["*.rs"]}\n' > "$1/packs/rust/pack.json"
}
# set_back DIR: every file under DIR read long ago (access time set back, as the proof does).
set_back() { find "$1" -type f -exec touch -a -t 200001010000 {} +; }
# read_since DIR: the files under DIR read since set_back, relative to DIR, sorted.
read_since() {
  touch -t 200001020000 "$TEST_ROOT/ref"
  (cd "$1" && find . -type f -anewer "$TEST_ROOT/ref" | sed 's|^\./||' | LC_ALL=C sort)
}

# kept_teardown: vbw_teardown with its rm a no-op, in the subshell run gives it.
kept_teardown() {
  rm() { :; }
  vbw_teardown
}

# linked_project: a fixture whose builder makes a linked copy with a named, changed plugin.json.
linked_project() {
  vbw_setup
  vbw_git_project
  vbw_plugin_copy "$TEST_ROOT/plug" .claude-plugin/plugin.json
  jq '.version = "9.9.7"' "$PLUGIN_ROOT/.claude-plugin/plugin.json" > "$TEST_ROOT/plug/.claude-plugin/plugin.json"
}

setup_file() { fixture_build linked linked_project; }
setup() { vbw_setup; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

@test "R372 copy: vbw_plugin_copy makes every folder real and every file a link to the plugin's own, each named file a real copy; the kernel from DEST runs on DEST's lib and plugin.json" {
  local src="$TEST_ROOT/source" dest="$TEST_ROOT/copy of plugin" f
  stand_in "$src"
  PLUGIN_ROOT=$src vbw_plugin_copy "$dest" .claude-plugin/plugin.json lib/record.sh
  [ -d "$dest/lib" ] && [ ! -L "$dest/lib" ] && [ -d "$dest/packs/rust" ] && [ ! -L "$dest/packs/rust" ] || { ls -la "$dest" "$dest/packs"; false; }
  for f in bin/vbw lib/core.sh lib/adds.sh VERSION CHANGELOG.md packs/rust/pack.json; do
    [ -L "$dest/$f" ] && [ "$(cd "$(dirname "$dest/$f")" && cd "$(dirname "$(readlink "$dest/$f")")" && pwd -P)/$(basename "$f")" = "$(cd "$(dirname "$src/$f")" && pwd -P)/$(basename "$f")" ] \
      || { echo "$f is not a link to the plugin's own file: $(ls -l "$dest/$f")"; false; }
  done
  for f in .claude-plugin/plugin.json lib/record.sh; do
    [ -f "$dest/$f" ] && [ ! -L "$dest/$f" ] && cmp -s "$dest/$f" "$src/$f" || { echo "$f is not a real copy: $(ls -l "$dest/$f")"; false; }
  done
  [ "$(cd "$src" && find . -type d | LC_ALL=C sort)" = "$(cd "$dest" && find . -type d | LC_ALL=C sort)" ] || { echo "the folders differ"; false; }
  [ "$(cd "$src" && find . -type f | LC_ALL=C sort)" = "$(cd "$dest" && find . \( -type f -o -type l \) | LC_ALL=C sort)" ] || { echo "the files differ"; false; }
  jq '.version = "9.9.9"' "$src/.claude-plugin/plugin.json" > "$dest/.claude-plugin/plugin.json"
  sed 's/^VBW_SCHEMA_MAX=.*/VBW_SCHEMA_MAX=2/' "$src/lib/record.sh" > "$dest/lib/record.sh"
  run "$dest/bin/vbw" version
  [ "$status" -eq 0 ] && [ "$output" = 9.9.9 ] || { echo "the copy's kernel did not read its own plugin.json: $output"; false; }
  vbw_git_project
  "$src/bin/vbw" init > /dev/null
  run "$dest/bin/vbw" status < /dev/null
  # Its own record.sh reads up to schema 2, so the record is newer; its own plugin.json names 9.9.9.
  [ "$status" -eq 4 ] && [[ "$output" == *"needs a newer VBW"* && "$output" == *"loaded VBW 9.9.9"* ]] || { echo "the copy's kernel did not load its own lib/record.sh: $output"; false; }
  [ "$(jq -r .version "$src/.claude-plugin/plugin.json")" = "$(jq -r .version "$PLUGIN_ROOT/.claude-plugin/plugin.json")" ] || { echo "the source changed"; false; }
}

@test "R372 copy: making the copy reads no file of the plugin but the named ones, and a command run from the copy reads only the files it opens" {
  local src="$TEST_ROOT/source" dest="$TEST_ROOT/copy"
  stand_in "$src"
  set_back "$src"
  PLUGIN_ROOT=$src vbw_plugin_copy "$dest" lib/record.sh
  [ "$(read_since "$src")" = lib/record.sh ] || { echo "making the copy read: $(read_since "$src" | tr '\n' ' ')"; false; }
  set_back "$src"
  run "$dest/bin/vbw" version
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  read_since "$src" | grep -qx bin/vbw && read_since "$src" | grep -qx .claude-plugin/plugin.json || { echo "vbw version did not read the kernel and plugin.json: $(read_since "$src" | tr '\n' ' ')"; false; }
  ! read_since "$src" | grep -qx lib/adds.sh || { echo "vbw version read lib/adds.sh"; false; }
  ! read_since "$src" | grep -qx packs/rust/pack.json || { echo "vbw version read the packs"; false; }
}

@test "R373 copy: a command run from a linked copy, and the copy itself, never read the plugin's VERSION or CHANGELOG.md" {
  local src="$TEST_ROOT/source" dest="$TEST_ROOT/copy"
  stand_in "$src"
  set_back "$src"
  PLUGIN_ROOT=$src vbw_plugin_copy "$dest" .claude-plugin/plugin.json
  vbw_git_project
  "$dest/bin/vbw" init > /dev/null
  "$dest/bin/vbw" status < /dev/null > /dev/null
  "$dest/bin/vbw" version > /dev/null
  ! read_since "$src" | grep -qxE 'VERSION|CHANGELOG\.md' || { echo "read: $(read_since "$src" | tr '\n' ' ')"; false; }
}

@test "R372 copy: a write through a link to a file the test did not name is reported by vbw_plugin_copy_check and by vbw_teardown, naming the file; a write to a named file is not" {
  local src="$TEST_ROOT/source" dest="$TEST_ROOT/copy"
  stand_in "$src"
  PLUGIN_ROOT=$src vbw_plugin_copy "$dest" lib/record.sh
  printf '# changed in the copy\n' >> "$dest/lib/record.sh"
  rm "$dest/lib/adds.sh"
  run vbw_plugin_copy_check
  [ "$status" -eq 0 ] || { echo "a write to a named file or a removed link was reported: $output"; false; }
  printf '# written through the link\n' >> "$dest/lib/core.sh"
  run vbw_plugin_copy_check
  [ "$status" -ne 0 ] && [[ "$output" == *lib/core.sh* ]] || { echo "the write through the link was not reported: $status: $output"; false; }
  [[ "$output" != *lib/record.sh* ]] || { echo "the named file was reported: $output"; false; }
  # vbw_teardown runs the check (its rm -rf is kept from removing this test's folder here).
  run kept_teardown
  [ "$status" -ne 0 ] && [[ "$output" == *lib/core.sh* ]] || { echo "vbw_teardown did not report the write: $status: $output"; false; }
  # A copy whose plugin is gone has nothing to check, so this test's own teardown passes.
  rm -rf "$src"
  run vbw_plugin_copy_check
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "R372 copy: vbw_plugin_copy refuses a named file that is not a file of the plugin, and a DEST that exists, naming it, and makes no copy" {
  local src="$TEST_ROOT/source"
  stand_in "$src"
  PLUGIN_ROOT=$src run vbw_plugin_copy "$TEST_ROOT/a" lib/nothing.sh
  [ "$status" -ne 0 ] && [[ "$output" == *lib/nothing.sh* ]] || { echo "$status: $output"; false; }
  [ ! -e "$TEST_ROOT/a" ] || { echo "a copy was made"; false; }
  PLUGIN_ROOT=$src run vbw_plugin_copy "$TEST_ROOT/b" lib
  [ "$status" -ne 0 ] && [[ "$output" == *lib* ]] && [ ! -e "$TEST_ROOT/b" ] || { echo "a folder was accepted as a file: $status: $output"; false; }
  mkdir "$TEST_ROOT/c"
  PLUGIN_ROOT=$src run vbw_plugin_copy "$TEST_ROOT/c" lib/record.sh
  [ "$status" -ne 0 ] && [[ "$output" == *"$TEST_ROOT/c"* ]] || { echo "an existing DEST was accepted: $status: $output"; false; }
  [ -z "$(ls -A "$TEST_ROOT/c")" ] || { echo "the existing DEST was written"; false; }
}

@test "R372 copy: a copy made by a fixture's builder works in each test's own copy of the fixture" {
  vbw_teardown
  fixture_copy linked
  [ -L "$TEST_ROOT/plug/lib/core.sh" ] && [ ! -L "$TEST_ROOT/plug/.claude-plugin/plugin.json" ] || { ls -l "$TEST_ROOT/plug/lib/core.sh" "$TEST_ROOT/plug/.claude-plugin/plugin.json"; false; }
  run "$TEST_ROOT/plug/bin/vbw" version
  [ "$status" -eq 0 ] && [ "$output" = 9.9.7 ] || { echo "$output"; false; }
  run vbw_plugin_copy_check
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}
