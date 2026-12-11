#!/usr/bin/env bats
# The hermetic helper itself: teardown must succeed in a test that needed no
# project (no vbw_setup), so such tests do not fail after their assertions.

load helper

@test "vbw_teardown succeeds when vbw_setup never ran" {
  unset TEST_ROOT
  run vbw_teardown
  [ "$status" -eq 0 ]
}

# The one macOS teardown failure seen in CI ("rm: Directory not empty" on .git/objects, 2026-10-11) was
# not reproduced and its cause is not proven; a detached gc or maintenance after a commit is the
# candidate, and this setting removes it. If the failure returns, capture ps in teardown.
@test "R172: the helper turns off background git work (gc and maintenance) in the test gitconfig" {
  vbw_setup
  [ "$(git config --global --get gc.auto)" = 0 ]
  [ "$(git config --global --get maintenance.auto)" = false ]
  vbw_teardown
}

@test "the shared helper's test repository is refused inside the project the helper belongs to, and nothing there changes" {
  vbw_setup
  local real="$TEST_ROOT/real project"
  mkdir -p "$real/tests"
  cp "$REPO_ROOT/tests/helper.bash" "$real/tests/helper.bash"
  cd "$real"
  git init -q
  printf 'the real readme\n' > README.md
  git add README.md && git commit -q -m "chore: start"
  # As a test that loads the helper and forgets vbw_setup: no test folder of its own.
  run env -u TEST_ROOT BATS_TEST_DIRNAME="$real/tests" bash -c '. "$1" && vbw_git_project' _ "$real/tests/helper.bash"
  [ "$status" -ne 0 ] || { echo "not refused"; false; }
  [[ "$output" == *"vbw_setup"* ]] || { echo "$output"; false; }
  [ "$(cat README.md)" = "the real readme" ] || { echo "README.md was overwritten"; false; }
  [ "$(git rev-list --count HEAD)" -eq 1 ] || { echo "a commit was made"; false; }
  vbw_teardown
}
