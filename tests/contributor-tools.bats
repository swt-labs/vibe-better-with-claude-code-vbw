#!/usr/bin/env bats
# F6 (R21): the contributor files name only vbw commands that exist: every
# backticked `vbw NAME ...` must be a command `plugin/bin/vbw help` lists.

load helper

CHECK="$BATS_TEST_DIRNAME/../tools/check-contributor-files.sh"

# The kernel stub is made once for the file (macOS checks a new executable on its first run).
setup_file() {
  KERNEL_STUB="$BATS_FILE_TMPDIR/vbw"
  export KERNEL_STUB
  # A kernel whose help lists two commands.
  printf '#!/usr/bin/env bash\nprintf "usage: vbw <command> [args]\\n\\n  next [--json]     the next step\\n  show VIEW [ID]    a view\\n"\n' > "$KERNEL_STUB"
  chmod +x "$KERNEL_STUB"
}

setup() {
  vbw_setup
  cd "$PROJECT"
  mkdir -p plugin/bin plugin/skills/vibe
  : > plugin/skills/vibe/SKILL.md
  ln -s "$KERNEL_STUB" plugin/bin/vbw
}

teardown() { vbw_teardown; }

@test "vbw commands the help lists pass" {
  printf 'Run `vbw next --json`, then `vbw show roadmap`.\n' > CONTRIBUTING.md
  run bash "$CHECK" "$PROJECT"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "a vbw command the help does not list fails and is named" {
  printf 'Run `vbw nonesuch --now`.\n' > AGENTS.md
  run bash "$CHECK" "$PROJECT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"vbw nonesuch"* ]]
}

@test "a vbw command after a variable assignment is checked too" {
  printf 'Run `VBW_SESSION_ID=x vbw gone`.\n' > AGENTS.md
  run bash "$CHECK" "$PROJECT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"vbw gone"* ]]
}

@test "contributor reference docs under .github/references are checked too" {
  mkdir -p .github/references
  printf 'Follow `tools/gone.sh`.\n' > .github/references/notes.md
  run bash "$CHECK" "$PROJECT"
  [ "$status" -ne 0 ]
  [[ "$output" == *".github/references/notes.md"* && "$output" == *"tools/gone.sh"* ]]
}
