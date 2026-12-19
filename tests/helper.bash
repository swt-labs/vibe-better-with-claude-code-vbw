#!/usr/bin/env bash
# Shared, hermetic helper for VBW bats tests.
#
# Every test gets its own HOME, Claude config dir, plugin data dir and git
# identity, and never sees the host Claude Code session (the suite is often run
# from inside one). Lessons from v1 (ledger T1–T6): host session ids leak into
# fallbacks, checkout paths contain spaces, stdin may stay open, and SIGTERM
# may be ignored by the runner.

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
PLUGIN_ROOT="${VBW_TEST_PLUGIN_ROOT:-$REPO_ROOT/plugin}"
VBW="$PLUGIN_ROOT/bin/vbw"
export REPO_ROOT PLUGIN_ROOT VBW
# The project this helper belongs to: its own folder's parent, whatever folder the test is in.
HELPER_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

# Host Claude Code session identity must never reach a test.
unset CLAUDE_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_PLUGIN_ROOT CLAUDE_PLUGIN_DATA \
  CLAUDE_PROJECT_DIR CLAUDE_ENV_FILE CLAUDECODE CLAUDE_CODE_ENTRYPOINT 2>/dev/null || true

vbw_setup() {
  TEST_ROOT="$(mktemp -d)"
  export TEST_ROOT
  # Leave the repository first: a git command run from inside it, even one that
  # reads nothing of the project, still finds and opens the repository, and a
  # proof then counts the test as reading the project through git.
  cd "$TEST_ROOT" || return 1
  export HOME="$TEST_ROOT/home"
  export CLAUDE_CONFIG_DIR="$HOME/.claude"
  export CLAUDE_PLUGIN_DATA="$TEST_ROOT/plugin-data"
  export GIT_CONFIG_NOSYSTEM=1
  export GIT_CONFIG_GLOBAL="$TEST_ROOT/gitconfig"
  export LC_ALL=C
  mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$CLAUDE_PLUGIN_DATA"
  # The test identity and settings, in one write of the global config git reads
  # (GIT_CONFIG_GLOBAL): no git process per setting. No background git work (gc.auto,
  # maintenance.auto): one macOS CI teardown failed with "Directory not empty" on
  # .git/objects; its cause is not proven, and a detached gc or maintenance after a
  # commit is the candidate this removes.
  printf '[user]\n\temail = test@example.com\n\tname = VBW Test\n[init]\n\tdefaultBranch = main\n[gc]\n\tauto = 0\n[maintenance]\n\tauto = false\n' > "$GIT_CONFIG_GLOBAL"
  PROJECT="$TEST_ROOT/project with space"
  export PROJECT
  mkdir -p "$PROJECT"
  cd "$PROJECT" || return 1
}

vbw_teardown() {
  local rc=0
  cd / || true
  # A test that made a linked copy of the plugin (tests/plugin-copy.bash, R372) fails here,
  # naming the file, when a file of the real plugin changed under it (a write through a link).
  if declare -F vbw_plugin_copy_check > /dev/null; then vbw_plugin_copy_check || rc=1; fi
  [ -z "${TEST_ROOT:-}" ] || rm -rf "$TEST_ROOT"
  return "$rc"
}

# A git repository with one commit, as most kernel tests need. Refused inside the project this
# helper belongs to: a test that forgot vbw_setup would overwrite that project's README.md and
# commit it (it did once, from a scratch test).
vbw_git_project() {
  local here
  here=$(pwd -P)
  case "$here/" in
    "$HELPER_ROOT"/*)
      echo "vbw_git_project: refused in $here, the project itself: call vbw_setup first" >&2
      return 1 ;;
  esac
  git init -q
  printf 'seed\n' > README.md
  git add README.md
  git commit -q -m "chore(test): seed"
}

# vbw_submodule PATH: a submodule at PATH of the repository in the current folder
# (its own repository, on branch main, holding a.js "a"), added to that index, not
# committed. Its .git is a file, as git makes it.
vbw_submodule() {
  local src="$TEST_ROOT/subsrc-${1//\//-}"
  git init -q "$src"
  printf 'a\n' > "$src/a.js"
  git -C "$src" add a.js
  git -C "$src" commit -q -m "chore: seed"
  git -c protocol.file.allow=always submodule add -q "file://$src" "$1"
}

# Run the kernel with stdin closed, so nothing can block on input.
vbw_run() {
  run "$VBW" "$@" < /dev/null
}

# vbw_kernel SNIPPET: run SNIPPET with the kernel libraries loaded for this project.
vbw_kernel() {
  bash -c 'VBW_LIB="$1/lib"; for l in core record consent contract; do . "$VBW_LIB/$l.sh"; done
    vbw_project; eval "$2"' _ "$PLUGIN_ROOT" "$1"
}

# Consent to the project's current contract directly, as /vbw:approve would but
# without its completeness checks: for tests that need an arbitrary approved record.
vbw_consent_contract() {
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  vbw_kernel 'consent_grant contract "$(contract_hash "$(cat "$VBW_RECORD")")" "{}"'
}

vbw_contract_hash() {
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  vbw_kernel 'contract_hash "$(cat "$VBW_RECORD")"'
}

# vbw_hook EVENT [TOOL]: run the hooks.json command for EVENT (the entry whose
# matcher matches TOOL) the way Claude Code does: through sh -c, hook input on
# stdin, with CLAUDE_PLUGIN_ROOT and CLAUDE_PROJECT_DIR (HOOK_PROJECT_DIR, default
# $PROJECT) set. Tests exercise hooks.json itself.
vbw_hook() {
  local cmd
  cmd=$(jq -r --arg e "$1" --arg t "${2:-}" '[.hooks[$e][] | select($t == "" or ((.matcher // "") as $m | $t | test("^(" + $m + ")$")))][0].hooks[0].command' "$PLUGIN_ROOT/hooks/hooks.json")
  CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" CLAUDE_PROJECT_DIR="${HOOK_PROJECT_DIR:-$PROJECT}" sh -c "$cmd"
}

vbw_code_tree() {
  vbw_kernel 'vbw_code_tree'
}

# vbw_clone_cp DIR: put in DIR a cp that copies the way a copy-on-write clone does
# (btrfs, XFS with reflink): the data is copied, but no source's access time moves, so
# the copy is no read. Each source file's access time is kept in a reference file
# (touch -r only reads the file's times) and put back after the real cp.
vbw_clone_cp() {
  local real
  real=$(command -v cp)
  mkdir -p "$1"
  printf '#!/bin/sh\nn=$#; i=0\nfor a in "$@"; do i=$((i + 1)); [ "$i" -lt "$n" ] || break; case "$a" in -*) continue ;; esac; [ ! -f "$a" ] || touch -a -r "$a" "%s/.at.$$.$i"; done\n%s "$@"; rc=$?\ni=0\nfor a in "$@"; do i=$((i + 1)); [ ! -f "%s/.at.$$.$i" ] || { touch -a -r "%s/.at.$$.$i" "$a"; rm -f "%s/.at.$$.$i"; }; done\nexit "$rc"\n' "$1" "$real" "$1" "$1" "$1" > "$1/cp"
  chmod +x "$1/cp"
}
