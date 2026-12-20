#!/usr/bin/env bash
[ -z "${VBW_LOADED_CORE:-}" ] || return 0 # load once per process (R299)
VBW_LOADED_CORE=1
# shellcheck disable=SC2034 # read by proofscan.sh, a file shellcheck does not follow from here
VBW_TYPED_PWD=$PWD # the folder as the shell typed it, read at the kernel entry before any cd (proofscan.sh reads it, R312)
# Shared helpers for the vbw kernel. Sourced by bin/vbw; never executed alone.
# Exit codes: 0 ok, 1 error, 2 usage, 3 corrupt record, 4 record written by a newer VBW.

# vbw_out FORMAT [ARG...]: printf, run in a child of its own. A shell with a
# live child (the producer of a loop fed by a process substitution) never writes
# with a builtin itself: macOS /bin/bash 3.2 catches SIGCHLD without SA_RESTART,
# so a write waiting for a slow reader (a full pipe) fails with EINTR when that
# child exits, and its text is lost. The subshell has no child and no trap of
# its own, so nothing interrupts its write. tools/check-loop-writes.sh keeps
# every such loop to it (tests/output-child-exit.bats).
vbw_out() {
  # shellcheck disable=SC2059 # the caller's format, as printf's own
  (printf "$@")
}

# vbw_die MESSAGE [CODE]: say why, clean up, exit CODE (default 1). It can run
# anywhere, a loop's body included, so it says it through vbw_out.
vbw_die() {
  vbw_out 'vbw: %s\n' "$1" >&2
  # A command that always ends in a refusal of its own wording (vbw plan done, R348) names its
  # tail in VBW_DIE_TAIL: said after a refusal that has no Next: line of its own. The refusal is
  # the outcome, so the exit note is not needed any more.
  VBW_EXIT_NOTE=
  case "$1" in *$'\nNext: '*) ;; *) [ -z "$VBW_DIE_TAIL" ] || vbw_out '%s\n' "$VBW_DIE_TAIL" >&2 ;; esac
  vbw_guard_run
  if [ -n "${VBW_DIE_HOOK:-}" ]; then local h=$VBW_DIE_HOOK; VBW_DIE_HOOK=; "$h" || true; fi
  exit "${2:-1}"
}

# Interrupt-safe cleanup. Temporary files and held lock directories are
# registered here; INT, TERM and HUP remove them and exit (so the caller's own
# EXIT trap still runs), and so does vbw_die. An EXIT trap is installed only
# when the process has none (the vbw entry point), so a caller's EXIT trap is
# never replaced or cleared, and no trap text is ever evaluated.
VBW_GUARD_FILES=()
VBW_GUARD_LOCKS=()
VBW_GUARD_DIRS=()
VBW_GUARD_EXIT=0
# VBW_TIMES_OUT: the file that gets this process's CPU line as it exits (vbw_times_init), or empty.
VBW_TIMES_OUT=

# vbw_times_init: with VBW_TIMES_FILE set, read it once, take it out of the environment (the
# child processes this one starts never see it, so only the outermost vbw writes) and make sure
# the exit guard runs as the process ends, so the line is written whatever command ran. A
# caller's EXIT trap is never replaced: with one in place the line is written when it calls
# vbw_guard_run.
vbw_times_init() {
  [ -n "${VBW_TIMES_FILE:-}" ] || return 0
  VBW_TIMES_OUT=$VBW_TIMES_FILE
  unset VBW_TIMES_FILE
  if [ "$VBW_GUARD_EXIT" -eq 0 ] && [ -z "$(trap -p EXIT)" ]; then
    trap vbw_guard_run EXIT
    VBW_GUARD_EXIT=1
  fi
}

# vbw_times_ms TIME: bash's times figure (1m2.345s) in whole ms, left in VBW_TIMES_MS (no
# process is started, so the figure is not made larger by reading it).
VBW_TIMES_MS=0
vbw_times_ms() {
  local t=${1%s} min sec
  min=${t%%m*}
  sec=${t#*m}
  VBW_TIMES_MS=$(( (10#$min * 60 + 10#${sec%.*}) * 1000 + 10#${sec#*.} ))
}

# vbw_times_write: append "SHELL CHILDREN" (this shell's own CPU and its child processes', in ms,
# from bash's times) to VBW_TIMES_OUT, once. Last in vbw_guard_run, so the cleanup counts.
vbw_times_write() {
  local out=$VBW_TIMES_OUT tmp sh_user sh_sys ch_user ch_sys
  [ -n "$out" ] || return 0
  VBW_TIMES_OUT=
  tmp="$out.$$"
  times > "$tmp" 2>/dev/null || return 0
  { read -r sh_user sh_sys && read -r ch_user ch_sys; } < "$tmp" || true
  rm -f "$tmp" 2>/dev/null || true
  [ -n "${ch_sys:-}" ] || return 0
  local shell_ms children_ms
  vbw_times_ms "$sh_user"; shell_ms=$VBW_TIMES_MS
  vbw_times_ms "$sh_sys"; shell_ms=$(( shell_ms + VBW_TIMES_MS ))
  vbw_times_ms "$ch_user"; children_ms=$VBW_TIMES_MS
  vbw_times_ms "$ch_sys"; children_ms=$(( children_ms + VBW_TIMES_MS ))
  printf '%s %s\n' "$shell_ms" "$children_ms" >> "$out" 2>/dev/null || true
}

# vbw_guard_add KIND PATH: remove PATH on interrupt, die or vbw_guard_drop.
# KIND is file, lock (a lock file, or the lock directory of an older VBW) or dir (a directory tree, rm -rf;
# rm never follows a symlink inside it).
vbw_guard_add() {
  local kind="$1" path="$2"
  case "$kind" in
    lock) VBW_GUARD_LOCKS+=("$path") ;;
    dir) VBW_GUARD_DIRS+=("$path") ;;
    *) VBW_GUARD_FILES+=("$path") ;;
  esac
  vbw_guard_traps
  if [ "$VBW_GUARD_EXIT" -eq 0 ] && [ -z "$(trap -p EXIT)" ]; then
    trap vbw_guard_run EXIT
    VBW_GUARD_EXIT=1
  fi
}

# VBW_DIE_TAIL: lines vbw_die adds after a message without a Next: line of its own.
# VBW_STOP_NOTE: what INT, TERM and HUP say before the guard's cleanup (the run was stopped, what
# it left as it was). VBW_EXIT_NOTE: what the guard says when the process ends while it is set
# (a step failed, or a signal reached a run that holds its own traps): every ending that has said
# its outcome (vbw_die, the stop note, a command's own end) empties it first. All three are the
# command's own words, set only by a command that never ends in silence (vbw plan done, R348).
VBW_DIE_TAIL=
VBW_STOP_NOTE=
VBW_EXIT_NOTE=

# vbw_stop_note: say VBW_STOP_NOTE once, a stop having been told.
vbw_stop_note() {
  VBW_EXIT_NOTE=
  [ -z "$VBW_STOP_NOTE" ] || vbw_out 'vbw: %s\n' "$VBW_STOP_NOTE" >&2
  VBW_STOP_NOTE=
}

# VBW_TRAPS_HELD: set while a run that can be told to stop (checks_capture, R325) answers
# INT, TERM and HUP itself, or ignores them: the guard and the slots leave the three alone.
VBW_TRAPS_HELD=

# vbw_guard_traps: INT, TERM and HUP remove what is registered and exit (130, 143, 129).
vbw_guard_traps() {
  [ -z "$VBW_TRAPS_HELD" ] || return 0
  trap 'vbw_stop_note; vbw_guard_run; exit 130' INT
  trap 'vbw_stop_note; vbw_guard_run; exit 143' TERM
  trap 'vbw_stop_note; vbw_guard_run; exit 129' HUP
}

# Forget everything registered (a subshell calls this: it owns none of it).
vbw_guard_reset() {
  VBW_GUARD_FILES=()
  VBW_GUARD_LOCKS=()
  VBW_GUARD_DIRS=()
  VBW_GUARD_EXIT=0
  VBW_TIMES_OUT=
}

# Remove everything registered (files and locks with rm, an old lock directory with rmdir).
vbw_guard_run() {
  local p
  if [ -n "$VBW_EXIT_NOTE" ]; then
    p=$VBW_EXIT_NOTE
    VBW_EXIT_NOTE=
    vbw_out 'vbw: %s\n' "$p" >&2
  fi
  for p in ${VBW_GUARD_FILES[@]+"${VBW_GUARD_FILES[@]}"}; do rm -f "$p" 2>/dev/null || true; done
  for p in ${VBW_GUARD_LOCKS[@]+"${VBW_GUARD_LOCKS[@]}"}; do rm -f "$p" 2>/dev/null || rmdir "$p" 2>/dev/null || true; done
  for p in ${VBW_GUARD_DIRS[@]+"${VBW_GUARD_DIRS[@]}"}; do chmod -R u+rwx "$p" 2>/dev/null || true; rm -rf "$p" 2>/dev/null || true; done
  VBW_GUARD_FILES=()
  VBW_GUARD_LOCKS=()
  VBW_GUARD_DIRS=()
  vbw_times_write
}

# vbw_guard_drop PATH: clean up one registered path now (file or lock dir);
# when nothing is left, the traps are removed again. A file or an empty lock
# folder costs one process (the gate's lock and place are given back between
# one unit and the next, T180); a registered tree is opened up, then removed.
vbw_guard_drop() {
  local p tree=''
  for p in ${VBW_GUARD_DIRS[@]+"${VBW_GUARD_DIRS[@]}"}; do [ "$p" != "$1" ] || tree=1; done
  if [ -n "$tree" ]; then
    { chmod -R u+rwx "$1"; rm -rf "$1"; } 2>/dev/null || true
  elif [ -d "$1" ] && [ ! -L "$1" ]; then
    rmdir "$1" 2>/dev/null || true
  elif [ -e "$1" ] || [ -L "$1" ]; then
    rm -f "$1" 2>/dev/null || true
  fi
  vbw_guard_forget "$1"
}

# vbw_guard_forget PATH: stop guarding PATH and leave it where it is (a kept
# proof copy handed back); when nothing is left, the traps are removed again.
vbw_guard_forget() {
  local p keep=()
  for p in ${VBW_GUARD_FILES[@]+"${VBW_GUARD_FILES[@]}"}; do [ "$p" = "$1" ] || keep+=("$p"); done
  VBW_GUARD_FILES=(${keep[@]+"${keep[@]}"})
  keep=()
  for p in ${VBW_GUARD_LOCKS[@]+"${VBW_GUARD_LOCKS[@]}"}; do [ "$p" = "$1" ] || keep+=("$p"); done
  VBW_GUARD_LOCKS=(${keep[@]+"${keep[@]}"})
  keep=()
  for p in ${VBW_GUARD_DIRS[@]+"${VBW_GUARD_DIRS[@]}"}; do [ "$p" = "$1" ] || keep+=("$p"); done
  VBW_GUARD_DIRS=(${keep[@]+"${keep[@]}"})
  [ $(( ${#VBW_GUARD_FILES[@]} + ${#VBW_GUARD_LOCKS[@]} + ${#VBW_GUARD_DIRS[@]} )) -eq 0 ] || return 0
  [ -n "$VBW_TRAPS_HELD" ] || trap - INT TERM HUP
  if [ "$VBW_GUARD_EXIT" -eq 1 ] && [ -z "$VBW_TIMES_OUT" ]; then trap - EXIT; VBW_GUARD_EXIT=0; fi
}

vbw_usage_error() {
  vbw_out 'vbw: %s\nusage: vbw <command> [args]   (vbw help for the list)\n' "$1" >&2
  exit 2
}

# The calling Claude Code session: VBW_SESSION_ID (skills pass ${CLAUDE_SESSION_ID}),
# else CLAUDE_CODE_SESSION_ID, else empty (unknown).
vbw_session() {
  printf '%s' "${VBW_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-}}"
}

# The kernel's one clock: VBW_NOW (a UTC time, YYYY-MM-DDTHH:MM:SSZ) when set,
# which tests use; else the computer's clock. The jq programs of the estimate
# path take the same moment from `def vbw_now` (lib/steps.sh, statusline.jq).
vbw_now() {
  if [ -n "${VBW_NOW:-}" ]; then printf '%s\n' "$VBW_NOW"; else date -u +%Y-%m-%dT%H:%M:%SZ; fi
}

# This clone's own settings: $(git-common-dir)/vbw/settings.json (shared by the
# clone's worktrees, never in the shared record). Today: check_jobs, how many
# checks run at the same time (1 to 64; 1 is sequential). Without a setting
# the machine decides: three quarters of its processor cores. And sound, the
# panel's "needs you" voice: "off" or a folder name under assets/audio/ (the
# panel reads {"sound": "<value>"} from this file; unset means any voice).
vbw_clone_settings_file() {
  local common
  common=$(vbw_git_common) || vbw_die "not a git repository"
  vbw_out '%s/vbw/settings.json\n' "$common"
}

# vbw_cores_ok N: N is a whole number of at least 1: digits only, no leading
# zero (it would read as octal), no sign, dot or trailing text.
vbw_cores_ok() {
  case "$1" in '' | *[!0-9]* | 0*) return 1 ;; esac
}

# vbw_cores: the processor core count, from the first of getconf, nproc and
# sysctl (found on PATH) that gives a whole number of at least 1; none gives
# "cannot be read" (status 1, no output).
vbw_cores() {
  local n
  n=$(getconf _NPROCESSORS_ONLN 2> /dev/null) || n=""
  vbw_cores_ok "$n" && { printf '%s\n' "$n"; return 0; }
  n=$(nproc 2> /dev/null) || n=""
  vbw_cores_ok "$n" && { printf '%s\n' "$n"; return 0; }
  n=$(sysctl -n hw.ncpu 2> /dev/null) || n=""
  vbw_cores_ok "$n" && { printf '%s\n' "$n"; return 0; }
  return 1
}

# vbw_claude_dir: the user's Claude config folder: CLAUDE_CONFIG_DIR when set,
# else ~/.config/claude-code when that folder exists, else ~/.claude.
vbw_claude_dir() {
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    printf '%s\n' "$CLAUDE_CONFIG_DIR"
  elif [ -d "$HOME/.config/claude-code" ]; then
    printf '%s\n' "$HOME/.config/claude-code"
  else
    printf '%s\n' "$HOME/.claude"
  fi
}

# vbw_machine_limit: three quarters of the cores, rounded down, 1 to 64; 1 when
# the count cannot be read. No setting, no environment override.
vbw_machine_limit() {
  local n cores
  cores=$(vbw_cores) || cores=""
  if [ -z "$cores" ]; then printf '1\n'; return 0; fi
  n=$((cores * 3 / 4))
  [ "$n" -ge 1 ] || n=1
  [ "$n" -le 64 ] || n=64
  printf '%s\n' "$n"
}

# vbw_check_jobs_set_value: the check_jobs value set in this clone's settings,
# or nothing when missing, damaged or out of range.
vbw_check_jobs_set_value() {
  local file n
  file=$(vbw_clone_settings_file) || return 1
  n=$(jq -r '.check_jobs // empty' "$file" 2> /dev/null) || n=""
  case "$n" in
    [1-9] | [1-5][0-9] | 6[0-4]) printf '%s\n' "$n" ;;
  esac
  return 0
}

# vbw_check_jobs: the one reader of check_jobs: a valid set value, else three
# quarters of the cores (rounded down, 1 to 64), 1 when the count cannot be read.
vbw_check_jobs() {
  local n
  n=$(vbw_check_jobs_set_value) || return 1
  if [ -n "$n" ]; then printf '%s\n' "$n"; return 0; fi
  # Inside another proof's unit (marked by the outer run): one unit at a time.
  if [ -n "${VBW_PROOF_UNIT:-}" ]; then printf '1\n'; return 0; fi
  vbw_machine_limit
}

# vbw_check_jobs_source: "set" or "machine default".
vbw_check_jobs_source() {
  local n
  n=$(vbw_check_jobs_set_value) || return 1
  if [ -n "$n" ]; then
    printf 'set\n'
  elif [ -n "${VBW_PROOF_UNIT:-}" ]; then
    printf "inside another proof's unit\n"
  else
    printf 'machine default\n'
  fi
}

# vbw_clone_setting_set KEY JSON|default: atomic, locked change of one key of
# this clone's settings file; "default" removes the key, JSON is the new value.
vbw_clone_setting_set() {
  local file tmp lock
  file=$(vbw_clone_settings_file)
  mkdir -p "${file%/*}"
  lock="${file%/*}/settings.lock"
  vbw_lock_take "$lock" "this clone's settings"
  [ -f "$file" ] || printf '{}\n' > "$file"
  tmp=$(mktemp "${file%/*}/settings.XXXXXX") || vbw_die "cannot write ${file%/*}"
  vbw_guard_add file "$tmp"
  if [ "$2" = default ]; then
    jq --arg k "$1" 'del(.[$k])' "$file" > "$tmp" 2> /dev/null
  else
    jq --arg k "$1" --argjson n "$2" '.[$k] = $n' "$file" > "$tmp" 2> /dev/null
  fi || vbw_die "this clone's settings file is damaged ($file); delete it and set again"
  mv "$tmp" "$file"
  vbw_guard_drop "$tmp"
  vbw_guard_drop "$lock"
}

# vbw_check_jobs_set N|default: atomic, locked change of check_jobs.
vbw_check_jobs_set() {
  vbw_clone_setting_set check_jobs "$1"
}

# What git is asked once per vbw process (R326). The git common folder, the top
# folder, HEAD's tree and the code tree are worked out once and kept in this
# process's variables, never on disk: the next vbw process asks git again. A
# command substitution runs in a subshell and loses what it works out, so a
# caller asks in its own shell (vbw_head_tree_into, vbw_code_tree_into) and the
# shared helpers (vbw_git_common, vbw_head_tree, vbw_code_tree) answer from what
# that shell kept. An answer is kept only for the project's own folder (VBW_ROOT
# as vbw_project or vbw_require_project set it); a proof copy, a submodule or any
# other folder asks git every time. What the command itself changes (a commit, the
# index) calls vbw_git_forget, and the next read asks again.
vbw_git_forget() {
  VBW_GC_HEAD_SET=
  VBW_GC_CODE_SET=
  # shellcheck disable=SC2034  # read by the git answers' readers, sourced alongside
  VBW_GC_BASE_SET=
  # shellcheck disable=SC2034
  VBW_GC_HARGS_SET=
  # shellcheck disable=SC2034  # read by qa-inputs.sh
  QA_MEMO_KEY=
  VBW_CHM_KEYS=()
  VBW_CHM_START=()
  VBW_CHM_COUNT=()
  VBW_CHM_ITEMS=()
}

# vbw_gc_here: VBW_ROOT is the project's folder this process kept answers for.
vbw_gc_here() {
  [ -n "${VBW_GC_PROJECT:-}" ] && [ "${VBW_ROOT:-}" = "$VBW_GC_PROJECT" ]
}

# vbw_git_common: the git common folder of the project (absolute), from this
# process's answer when it has one.
vbw_git_common() {
  if [ -n "${VBW_GC_COMMON:-}" ] && [ "${VBW_GC_COMMON_ROOT:-}" = "${VBW_ROOT:-.}" ]; then
    vbw_out '%s\n' "$VBW_GC_COMMON"
    return 0
  fi
  # Asked of the project, not of the folder the code runs in: inside a clean copy
  # (lib/proofcopy.sh) the current folder is a repository of its own.
  git -C "${VBW_ROOT:-.}" rev-parse --path-format=absolute --git-common-dir 2> /dev/null
}

# vbw_git_common_keep: ask once in the caller's shell, so the later vbw_git_common
# calls (in a command substitution too) answer from this process.
vbw_git_common_keep() {
  local c
  { [ "${VBW_GC_COMMON_ROOT:-}" = "${VBW_ROOT:-.}" ] && [ -n "${VBW_GC_COMMON:-}" ]; } && return 0
  c=$(vbw_git_common) || return 1
  VBW_GC_COMMON=$c
  VBW_GC_COMMON_ROOT=${VBW_ROOT:-.}
}

# Absolute path of the enclosing git repository, or die. One question gives the top
# folder and the common folder; the same folder asked again (vbw next runs
# vbw_require_project twice) answers from the first.
vbw_git_root() {
  local out
  if [ "${VBW_GC_PWD:-}" != "$PWD" ] || [ -z "${VBW_GC_TOP:-}" ]; then
    out=$(git rev-parse --path-format=absolute --show-toplevel --git-common-dir --git-path index 2> /dev/null) || out=
    VBW_GC_INDEX=
    case "$out" in
      *$'\n'*$'\n'*)
        VBW_GC_TOP=${out%%$'\n'*}
        VBW_GC_COMMON=${out#*$'\n'}
        VBW_GC_INDEX=${VBW_GC_COMMON#*$'\n'}
        VBW_GC_COMMON=${VBW_GC_COMMON%%$'\n'*}
        ;;
      *)
        VBW_GC_TOP=$(git rev-parse --show-toplevel 2> /dev/null) \
          || vbw_die "not a git repository (VBW needs git: it commits with provenance)"
        VBW_GC_COMMON=
        ;;
    esac
    VBW_GC_COMMON_ROOT=$VBW_GC_TOP
    VBW_GC_PWD=$PWD
    vbw_git_forget
  fi
  vbw_out '%s\n' "$VBW_GC_TOP"
}

# Sets VBW_ROOT, VBW_DIR, VBW_RECORD and VBW_RUNTIME for the current project.
vbw_project() {
  vbw_git_root > /dev/null
  VBW_ROOT=$VBW_GC_TOP
  VBW_GC_PROJECT=$VBW_ROOT
  VBW_DIR="$VBW_ROOT/.vbw"
  VBW_RECORD="$VBW_DIR/record.json"
  VBW_RUNTIME="$VBW_DIR/runtime"
}

# vbw_require_project: the project of this command, with the record library loaded (once): a
# command that reads or writes the record takes it here (R372); consent.sh, contract.sh and
# adds.sh are loaded where their functions run. A command with paths that never touch the
# record (vbw spec check) uses vbw_find_project and loads record.sh where it needs it.
vbw_require_project() {
  vbw_find_project
  # shellcheck source=record.sh
  . "$VBW_LIB/record.sh"
}

# vbw_find_project: set the project (VBW_ROOT, VBW_RECORD, VBW_RUNTIME) or die; no library loaded.
vbw_find_project() {
  local up l
  vbw_project
  # Inside a submodule (its .git is a file whose gitdir: line names a folder under
  # modules/) with no record of its own, the project is the nearest folder above
  # it holding .git and a record: the walk the guards and the status line make
  # (hooks/project.sh), so a session there is guarded as the project the commands
  # work on. A clone inside the project (its .git a folder) and a linked worktree
  # inside it (its gitdir worktrees/NAME) stay projects of their own. The command
  # then runs from that project's folder, so every path and bare git command
  # reads the project, as from its own folder.
  up=$VBW_ROOT
  while [ "$up" != / ] && [ -f "$up/.git" ] && [ ! -f "$up/.vbw/record.json" ]; do
    l=; read -r l < "$up/.git" || :
    case "$l" in */modules/*) ;; *) break ;; esac
    case "${l##*/worktrees/}" in "$l" | */*) ;; *) break ;; esac
    up=${up%/*}
    up=${up:-/}
    while [ "$up" != / ] && [ ! -e "$up/.git" ]; do up=${up%/*}; up=${up:-/}; done
  done
  if [ "$up" != "$VBW_ROOT" ] && [ -f "$up/.vbw/record.json" ] && [ -e "$up/.git" ]; then
    VBW_ROOT=$up
    VBW_GC_PROJECT=$up
    VBW_GC_INDEX=
    vbw_git_forget
    vbw_git_common_keep || true
    VBW_DIR="$VBW_ROOT/.vbw"
    VBW_RECORD="$VBW_DIR/record.json"
    VBW_RUNTIME="$VBW_DIR/runtime"
    cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
  fi
  [ -f "$VBW_RECORD" ] || vbw_die "not a VBW project (run /vbw:init)"
  mkdir -p "$VBW_RUNTIME"
}

# Repositories inside the project (docs/workflows.md, "Submodules"). A file is
# tracked by the repository whose top folder is the nearest folder at or above it
# that holds .git, the project's own repository when none below the project does
# (the rule the guards use, hooks/project.sh); a path whose folder does not exist
# yet is read the same way, folder by folder. A repository is named by its folder
# relative to the project, "" for the project itself. A folder holding .git that
# a symbolic link takes outside the project is no repository of the project: VBW
# acts on nothing outside it, and its files are the project's, whose git refuses
# a path beyond a symbolic link (the guards judge such a path by its name too).

# vbw_inside DIR: the project-relative DIR is a folder inside the project, symbolic
# links resolved. One subshell per folder asked, remembered for the process.
vbw_inside() {
  local p k="$VBW_ROOT/$1" root
  case "${VBW_INSIDE:-}" in *$'\037'"$k"$'\037'*) return 0 ;; esac
  root=$(cd -P "$VBW_ROOT" 2> /dev/null && pwd -P) || return 1
  p=$(cd -P "$k" 2> /dev/null && pwd -P) || return 1
  case "$p" in "$root"/?*) VBW_INSIDE="${VBW_INSIDE:-$'\037'}$k"$'\037' ;; *) return 1 ;; esac
}

# vbw_repos FILE...: sets VBW_REPOS, the repositories that track the
# project-relative FILEs (first seen first), VBW_REPO_OF, each FILE's
# repository, in FILE order, and VBW_PATHS, the FILEs (vbw_in_repo reads them).
# Builtins only, but for one vbw_inside per folder holding .git.
vbw_repos() {
  local f d x seen
  VBW_REPOS=()
  VBW_REPO_OF=()
  VBW_PATHS=(${@+"$@"})
  for f in "$@"; do
    d=${f%/}
    case "/$d/" in */../* | */./*) d= ;; esac
    while [ -n "$d" ]; do
      [ -d "$VBW_ROOT/$d" ] && [ -e "$VBW_ROOT/$d/.git" ] && vbw_inside "$d" && break
      case "$d" in */*) d=${d%/*} ;; *) d= ;; esac
    done
    VBW_REPO_OF+=("$d")
    seen=0
    for x in ${VBW_REPOS[@]+"${VBW_REPOS[@]}"}; do [ "$x" != "$d" ] || { seen=1; break; }; done
    [ "$seen" = 1 ] || VBW_REPOS+=("$d")
  done
}

# vbw_rel REPO FILE: sets VBW_REL, the project-relative FILE relative to the
# repository REPO that tracks it ("." for REPO's top folder). Builtins only: no
# subshell per file.
vbw_rel() {
  if [ -z "$1" ]; then VBW_REL=$2
  elif [ "${2%/}" = "$1" ]; then VBW_REL=.
  else VBW_REL=${2#"$1"/}; fi
}

# vbw_plan_paths ENTRY...: vbw_repos over the plan file ENTRYs and, for each
# folder entry (ending in /) or *, each checked-out submodule inside it, as
# "SUB/": the folder's own entry reaches only the files of the repository that
# holds the folder, and a submodule's files are its own repository's (covers()
# counts them as the folder's). No folder entry: no git command.
vbw_plan_paths() {
  local e s want=0 subs=() all=("$@")
  for e in "$@"; do case "$e" in */ | '*') want=1 ;; esac; done
  if [ "$want" = 1 ]; then
    while IFS= read -r -d '' s; do subs+=("$s"); done < <(vbw_subs)
    for s in ${subs[@]+"${subs[@]}"}; do
      for e in "$@"; do
        e=${e#./}
        case "$e" in
          '*') all+=("$s/"); break ;;
          */) if [ "$e" != "$s/" ] && [ "${s#"$e"}" != "$s" ]; then all+=("$s/"); break; fi ;;
        esac
      done
    done
  fi
  vbw_repos ${all[@]+"${all[@]}"}
}

# vbw_in_repo REPO: of the files vbw_repos was given (VBW_PATHS), those REPO
# tracks, relative to REPO (vbw_rel), NUL-ended.
vbw_in_repo() {
  local r="$1" f i=0
  for f in ${VBW_PATHS[@]+"${VBW_PATHS[@]}"}; do
    if [ "${VBW_REPO_OF[$i]}" = "$r" ]; then
      vbw_rel "$r" "$f"
      printf '%s\0' "$VBW_REL"
    fi
    i=$((i + 1))
  done
}

# vbw_changed REPO PATH...: of the pathspecs PATH (relative to REPO), the files
# that differ from REPO's HEAD (changed, staged or not, or deleted) as "c", then
# the new ones git does not ignore as "n", each "c|n NUL FILE NUL", FILE relative
# to REPO. A repository's folder inside REPO (a moved submodule pointer, or a
# nested clone that is no submodule, which git lists as "DIR/") is never listed:
# VBW commits inside a repository, never a pointer to it in the one above.
# What vbw_changed_prime asked in this process (or in the shell this one was
# started from) is answered from it, until a commit or the index changes it (R326).
vbw_changed() {
  local i
  if vbw_gc_here; then
    vbw_changed_find "$@"
    if [ "$VBW_CHM_AT" -ge 0 ]; then
      for ((i = VBW_CHM_START[VBW_CHM_AT]; i < VBW_CHM_START[VBW_CHM_AT] + VBW_CHM_COUNT[VBW_CHM_AT]; i += 2)); do
        vbw_out '%s\0%s\0' "${VBW_CHM_ITEMS[i]}" "${VBW_CHM_ITEMS[i + 1]}"
      done
      return 0
    fi
  fi
  vbw_changed_ask "$@"
}

# vbw_changed_find REPO PATH...: VBW_CHM_AT, the place of this question in the answers kept.
vbw_changed_find() {
  local k=$1 p i
  shift
  for p in "$@"; do k="$k"$'\x01'"$p"; done
  VBW_CHM_AT=-1
  for i in ${VBW_CHM_KEYS[@]+"${!VBW_CHM_KEYS[@]}"}; do
    if [ "${VBW_CHM_KEYS[i]}" = "$k" ]; then VBW_CHM_AT=$i; return 0; fi
  done
  VBW_CHM_KEY=$k
}

# vbw_changed_prime REPO PATH...: ask git once, in the caller's shell, and keep the
# answer for vbw_changed (a command substitution asks from what this shell kept).
vbw_changed_prime() {
  local t f
  vbw_gc_here || return 0
  vbw_changed_find "$@"
  [ "$VBW_CHM_AT" -lt 0 ] || return 0
  local key=$VBW_CHM_KEY items=() n
  while IFS= read -r -d '' t && IFS= read -r -d '' f; do items+=("$t" "$f"); done < <(vbw_changed_ask "$@")
  n=${#VBW_CHM_ITEMS[@]}
  VBW_CHM_KEYS+=("$key")
  VBW_CHM_START+=("$n")
  VBW_CHM_COUNT+=("${#items[@]}")
  VBW_CHM_ITEMS+=(${items[@]+"${items[@]}"})
}

vbw_changed_ask() {
  local d="$VBW_ROOT${1:+/$1}" f
  shift
  git -C "$d" diff --name-only -z HEAD -- "$@" | while IFS= read -r -d '' f; do
    [ -e "$d/$f/.git" ] || printf 'c\0%s\0' "$f"
  done
  git -C "$d" ls-files -z --others --exclude-standard -- "$@" | while IFS= read -r -d '' f; do
    [ -e "$d/${f%/}/.git" ] || printf 'n\0%s\0' "$f"
  done
}

# vbw_commit_paths MESSAGE TRAILERS FILE...: commit the project-relative plan
# FILEs that changed (vbw_changed; a folder entry covers the submodules inside it,
# vbw_plan_paths), one commit per repository that tracks one of them, each with
# MESSAGE and, when not empty, the trailer paragraph TRAILERS. Only those files
# are committed (--only): the rest of each repository's index and working tree
# stays as it was. Sets VBW_COMMITTED (the files committed, project-relative) and
# VBW_COMMITS (per commit "REPO<TAB>HASH<TAB>COUNT"). Returns 1, committing
# nothing, when no FILE changed. Dies, committing nothing, when a repository
# inside the project with changes is on no branch (its commit would be dropped by
# the next submodule update). When a repository's git add or commit fails, the
# repositories after it are not tried: returns 2 with VBW_COMMIT_ERR, one line
# naming the repository that failed and each commit already made (still in
# VBW_COMMITTED and VBW_COMMITS, for the caller to escalate); the caller says how
# to finish (its command again commits only what is still changed, since what was
# committed no longer differs). The caller holds the project lock.
vbw_commit_paths() {
  local msg="$1" trailers="$2" r t f rels changed untracked hash c cr n ok done_say=""
  shift 2
  VBW_COMMITTED=()
  VBW_COMMITS=()
  VBW_COMMIT_ERR=
  vbw_plan_paths "$@"
  local todo=()
  for r in ${VBW_REPOS[@]+"${VBW_REPOS[@]}"}; do
    rels=()
    while IFS= read -r -d '' f; do rels+=("$f"); done < <(vbw_in_repo "$r")
    vbw_changed_prime "$r" "${rels[@]}"
    [ -n "$(vbw_changed "$r" "${rels[@]}" | tr -d '\0')" ] || continue
    [ -z "$r" ] || git -C "$VBW_ROOT/$r" symbolic-ref -q HEAD > /dev/null \
      || vbw_die "$r is on no branch: a commit there would be lost at the next submodule update
Next: put it on a branch (git -C $r switch BRANCH), then commit again"
    todo+=("$r")
  done
  [ ${#todo[@]} -gt 0 ] || return 1
  for r in "${todo[@]}"; do
    rels=() changed=() untracked=()
    while IFS= read -r -d '' f; do rels+=("$f"); done < <(vbw_in_repo "$r")
    vbw_changed_prime "$r" "${rels[@]}"
    while IFS= read -r -d '' t && IFS= read -r -d '' f; do
      changed+=("$f")
      [ "$t" = c ] || untracked+=("$f")
    done < <(vbw_changed "$r" "${rels[@]}")
    # Reverted since the first read: nothing of it to commit (and git commit --only
    # with no path would commit the user's index).
    [ ${#changed[@]} -gt 0 ] || continue
    ok=1
    vbw_git_forget
    [ ${#untracked[@]} -eq 0 ] || git -C "$VBW_ROOT${r:+/$r}" add -- "${untracked[@]}" || ok=0
    if [ "$ok" = 1 ] && [ -n "$trailers" ]; then
      git -C "$VBW_ROOT${r:+/$r}" commit --quiet --only -m "$msg" -m "$trailers" -- "${changed[@]}" || ok=0
    elif [ "$ok" = 1 ]; then
      git -C "$VBW_ROOT${r:+/$r}" commit --quiet --only -m "$msg" -- "${changed[@]}" || ok=0
    fi
    vbw_git_forget
    if [ "$ok" = 1 ]; then
      hash=$(git -C "$VBW_ROOT${r:+/$r}" rev-parse --short HEAD)
      VBW_COMMITS+=("$r	$hash	${#changed[@]}")
      for f in "${changed[@]}"; do VBW_COMMITTED+=("${r:+$r/}$f"); done
      continue
    fi
    for c in ${VBW_COMMITS[@]+"${VBW_COMMITS[@]}"}; do
      cr=${c%%	*}
      t=${c#*	}
      n=${t#*	}
      done_say="$done_say${done_say:+, }${t%%	*} in ${cr:-the project} ($n file$([ "$n" -eq 1 ] || printf s))"
    done
    # shellcheck disable=SC2034 # read by the callers (cmd-commit.sh, record.sh)
    VBW_COMMIT_ERR="git commit failed in ${r:-the project}${done_say:+; already committed: $done_say}"
    return 2
  done
  [ ${#VBW_COMMITS[@]} -gt 0 ] || return 1
}

# vbw_subs [REPO]: the submodules of the HEAD of the project (or of its repository
# REPO, a folder relative to the project) that are checked out, one level deep,
# "PATH\0" each, relative to that repository: the paths .gitmodules names that
# HEAD holds as a submodule and whose folder holds .git. No .gitmodules: nothing,
# no git command; but a proof copy made where .gitmodules cannot be written holds
# it only in its index, and says so in its git directory (lib/proofcopy.sh).
# shellcheck disable=SC2120 # cmd-ship.sh passes REPO
vbw_subs() {
  local line g='' paths=() top="$VBW_ROOT${1:+/$1}" src=(-f .gitmodules)
  if [ ! -f "$top/.gitmodules" ]; then
    [ -f "$top/.git" ] || return 0
    IFS= read -r g < "$top/.git" || :
    g=${g#gitdir: }
    case "$g" in '') return 0 ;; /*) ;; *) g="$top/$g" ;; esac
    [ -f "$g/vbw-gitmodules-index" ] || return 0
    src=(--blob :.gitmodules)
  fi
  # -z: "key NEWLINE value NUL" per entry.
  while IFS= read -r -d '' line; do
    line=${line#*$'\n'}
    # Inside the project only: a checkout swapped for a symbolic link out is no submodule.
    if [ -e "$top/$line/.git" ] && vbw_inside "${1:+$1/}$line"; then paths+=("$line"); fi
  done < <(git -C "$top" config -z "${src[@]}" --get-regexp '^submodule\..*\.path$' 2> /dev/null)
  [ ${#paths[@]} -gt 0 ] || return 0
  git -C "$top" ls-tree -z HEAD -- "${paths[@]}" 2> /dev/null | while IFS= read -r -d '' line; do
    case "$line" in "160000 commit "*) printf '%s\0' "${line#*$'\t'}" ;; esac
  done
}

# vbw_commits_say ID: one line per commit vbw_commit_paths made for ID.
vbw_commits_say() {
  local c r rest hash n
  for c in ${VBW_COMMITS[@]+"${VBW_COMMITS[@]}"}; do
    r=${c%%	*}
    rest=${c#*	}
    hash=${rest%%	*}
    n=${rest#*	}
    printf 'committed %s%s for %s (%d file%s)\n' "$hash" "${r:+ in $r}" "$1" "$n" "$([ "$n" -eq 1 ] || printf s)"
  done
}

# SHA-256 hex digest of stdin (GNU coreutils or BSD/macOS shasum).
vbw_sha256() {
  local out
  if command -v sha256sum > /dev/null 2>&1; then
    out=$(sha256sum)
  else
    out=$(shasum -a 256)
  fi
  printf '%s\n' "${out%% *}"
}

# vbw_arg NAME VALUE: VALUE into the file "$VBW_ARGDIR/NAME" (the folder is made once per process,
# the first time, and removed when the process ends), for a jq option that reads a file
# (--slurpfile, --rawfile): a write by the shell itself, where <(printf '%s' "$VALUE") is a process
# for each value (R326). A NAME belongs to one call site.
vbw_arg() {
  if [ -z "${VBW_ARGDIR:-}" ] || [ ! -d "$VBW_ARGDIR" ]; then
    VBW_ARGDIR=$(mktemp -d "$VBW_RUNTIME/args.XXXXXX") || vbw_die "cannot create a temporary folder in $VBW_RUNTIME"
    vbw_guard_add dir "$VBW_ARGDIR"
  fi
  printf '%s' "$2" > "$VBW_ARGDIR/$1"
}

# vbw_sha256_into VAR: the same digest of stdin into VAR, one process where $(vbw_sha256) is
# three (a command substitution, the function's own, the digest tool); call it in the current shell.
vbw_sha256_into() {
  local _h
  if command -v sha256sum > /dev/null 2>&1; then
    read -r _h _ < <(sha256sum)
  else
    read -r _h _ < <(shasum -a 256)
  fi
  printf -v "$1" '%s' "$_h"
}

# The git tree id of the project's files as they are now (tracked and new,
# committed or not; ignored files, .vbw/ and a kept VBW 1 .vbw-planning/
# excluded): a content fingerprint that no commit changes. Built in a temporary
# index seeded from the real one, so only changed files are rehashed; the
# user's index and files are untouched.
# vbw_head_tree: the tree of the committed code (HEAD, without .vbw and
# .vbw-planning), which is what vbw prove runs on: the fingerprint of what a
# proof proved. Prints nothing when there is no commit yet.
# A checked-out submodule counts at its own HEAD (vbw_subs), not at the commit
# the project points it at: what the proof copy holds (lib/proofcopy.sh).
vbw_head_tree() {
  if vbw_gc_here && [ -n "${VBW_GC_HEAD_SET:-}" ]; then
    [ -z "$VBW_GC_HEAD" ] || vbw_out '%s\n' "$VBW_GC_HEAD"
    return 0
  fi
  vbw_head_tree_ask
}

# vbw_head_tree_into VAR: VAR is HEAD's tree (empty when there is no commit), worked out
# once in the caller's shell and kept for the next ask; fails as vbw_head_tree does.
vbw_head_tree_into() {
  if vbw_gc_here && [ -n "${VBW_GC_HEAD_SET:-}" ]; then
    printf -v "$1" '%s' "$VBW_GC_HEAD"
    return 0
  fi
  vbw_head_tree_set || return 1
  if vbw_gc_here; then
    VBW_GC_HEAD=$VBW_TREE_OUT
    VBW_GC_HEAD_SET=1
  fi
  printf -v "$1" '%s' "$VBW_TREE_OUT"
}

vbw_head_tree_ask() {
  vbw_head_tree_set || return 1
  [ -z "$VBW_TREE_OUT" ] || printf '%s\n' "$VBW_TREE_OUT"
}

# vbw_head_tree_set: VBW_TREE_OUT is the tree of the committed code, worked out now by git in this
# shell (no command substitution or subshell around the git calls: each is one process); empty
# when there is no commit yet.
vbw_head_tree_set() {
  local idx p sha subs=() status=0
  VBW_TREE_OUT=
  # A project with no submodule has nothing for vbw_subs to list.
  if [ -f "$VBW_ROOT/.gitmodules" ] || [ -f "$VBW_ROOT/.git" ]; then
    while IFS= read -r -d '' p; do
      sha=$(git -C "$VBW_ROOT/$p" rev-parse -q --verify HEAD 2> /dev/null) && subs+=("160000,$sha,$p")
    done < <(vbw_subs)
  fi
  idx=$(mktemp "$VBW_RUNTIME/index.XXXXXX") || return 1
  vbw_guard_add file "$idx"
  if ! GIT_INDEX_FILE=$idx git -C "$VBW_ROOT" read-tree HEAD 2> /dev/null; then
    # No commit yet is no tree; any other failure is one.
    git -C "$VBW_ROOT" rev-parse -q --verify HEAD > /dev/null 2>&1 && status=1
    vbw_guard_drop "$idx"
    return $status
  fi
  for p in ${subs[@]+"${subs[@]}"}; do
    GIT_INDEX_FILE=$idx git -C "$VBW_ROOT" update-index --cacheinfo "$p" || status=1
    [ "$status" = 0 ] || break
  done
  if [ "$status" = 0 ] && GIT_INDEX_FILE=$idx git -C "$VBW_ROOT" rm -r -q --cached --ignore-unmatch -- .vbw .vbw-planning > /dev/null 2>&1; then
    VBW_TREE_OUT=$(GIT_INDEX_FILE=$idx git -C "$VBW_ROOT" write-tree) || status=1
  else
    status=1
  fi
  vbw_guard_drop "$idx"
  return $status
}

vbw_code_tree() {
  if vbw_gc_here && [ -n "${VBW_GC_CODE_SET:-}" ]; then
    vbw_out '%s\n' "$VBW_GC_CODE"
    return 0
  fi
  vbw_code_tree_ask
}

# vbw_code_tree_into VAR: as vbw_head_tree_into, for the project's files as they are.
vbw_code_tree_into() {
  if vbw_gc_here && [ -n "${VBW_GC_CODE_SET:-}" ]; then
    printf -v "$1" '%s' "$VBW_GC_CODE"
    return 0
  fi
  vbw_code_tree_set || return 1
  if vbw_gc_here; then
    VBW_GC_CODE=$VBW_TREE_OUT
    VBW_GC_CODE_SET=1
  fi
  printf -v "$1" '%s' "$VBW_TREE_OUT"
}

vbw_code_tree_ask() {
  vbw_code_tree_set || return 1
  printf '%s\n' "$VBW_TREE_OUT"
}

# vbw_code_tree_set: VBW_TREE_OUT is the tree of the project's files as they are, worked out now
# by git in this shell, each call one process. The index's own path is the one the first question
# gave (VBW_GC_INDEX) when this is the project's folder.
vbw_code_tree_set() {
  local idx real ignored dir here status=0
  local -a skip=()
  VBW_TREE_OUT=
  idx=$(mktemp "$VBW_RUNTIME/index.XXXXXX") || return 1
  vbw_guard_add file "$idx"
  if vbw_gc_here && [ -n "${VBW_GC_INDEX:-}" ]; then real=$VBW_GC_INDEX
  else real=$(git -C "$VBW_ROOT" rev-parse --path-format=absolute --git-path index); fi
  if [ -f "$real" ]; then cp "$real" "$idx"; else rm -f "$idx"; fi
  # git add fails on an exclude naming an ignored path (#695); an ignored
  # folder needs none, since add -A skips it and git rm drops its tracked files.
  ignored=$(git -C "$VBW_ROOT" check-ignore --no-index -- .vbw .vbw-planning 2> /dev/null) || ignored=
  for dir in .vbw .vbw-planning; do
    case "
$ignored
" in *"
$dir
"*) ;; *) skip+=(":(exclude)$dir") ;; esac
  done
  # From the project's folder, as these git commands always ran: the shell enters and leaves it itself.
  here=$PWD
  cd "$VBW_ROOT" || { vbw_guard_drop "$idx"; return 1; }
  if GIT_INDEX_FILE=$idx git add -A -- . ${skip[@]+"${skip[@]}"} > /dev/null 2>&1 &&
    GIT_INDEX_FILE=$idx git rm -r -q --cached --ignore-unmatch -- .vbw .vbw-planning > /dev/null 2>&1; then
    VBW_TREE_OUT=$(GIT_INDEX_FILE=$idx git write-tree) || status=1
  else
    status=1
  fi
  cd "$here" || true
  vbw_guard_drop "$idx"
  return $status
}

# Modification time in epoch seconds. GNU stat first: on Linux, BSD's `stat -f`
# means "file system status" and succeeds with other output, while macOS rejects
# GNU's `-c`. Only a number is ever returned (0 when it cannot be read).
vbw_mtime() {
  local t
  t=$(stat -c %Y "$1" 2>/dev/null) || t=$(stat -f %m "$1" 2>/dev/null) || t=0
  case "$t" in "" | *[!0-9]*) t=0 ;; esac
  vbw_out '%s\n' "$t"
}

# vbw_mode FILE: the permission bits of FILE in octal (GNU stat first, as vbw_mtime does);
# nothing and a failure when they cannot be read.
vbw_mode() {
  stat -c %a "$1" 2> /dev/null || stat -f %Lp "$1" 2> /dev/null
}

# vbw_hhmm EPOCH: the local HH:MM of a moment (the current time when it cannot be read), the
# one way every wait and refusal of the kernel says a time (the date -r and date -d forms).
vbw_hhmm() {
  local t
  t=$(date -r "$1" +%H:%M 2> /dev/null) || t=$(date -d "@$1" +%H:%M 2> /dev/null) || t=$(date +%H:%M)
  vbw_out '%s\n' "$t"
}

# vbw_mtime_newest DIR: the newest modification time (epoch seconds) of the files
# under DIR, links not followed (0 when none can be read). One pass: find hands
# stat many paths per call, in the flavour vbw_mtime uses (GNU first), so a tree of
# 100,000 files (node_modules) takes seconds, not a process per file. An unreadable
# folder is skipped, as before.
vbw_mtime_newest() {
  local fmt=-c spec=%Y
  stat -c %Y "$1" > /dev/null 2>&1 || { fmt=-f; spec=%m; }
  { find "$1" ! -type d -exec stat "$fmt" "$spec" {} + 2> /dev/null || true; } \
    | awk '/^[0-9]+$/ && $1 + 0 > m { m = $1 + 0 } END { printf "%.0f\n", m }'
}

# vbw_stamp_newer DIR FILE...: gives each FILE (a path under DIR) a modification
# time one second later than the newest file under DIR, build output included. The
# time comes from the files' times, never from the clock, so it holds when a file is
# stamped ahead of now. A missing FILE is left missing. The stamp is written and read
# in UTC: a local one in the hour a clock change repeats names two moments.
vbw_stamp_newer() {
  local dir="$1" newest t f stamp
  shift
  newest=$(vbw_mtime_newest "$dir")
  case "$newest" in "" | *[!0-9]*) newest=0 ;; esac
  t=$((newest + 1))
  stamp=$(TZ=UTC0 date -d "@$t" +%Y%m%d%H%M.%S 2> /dev/null) || stamp=$(TZ=UTC0 date -r "$t" +%Y%m%d%H%M.%S 2> /dev/null) || return 0
  for f in "$@"; do
    if [ -e "$dir/$f" ] || [ -L "$dir/$f" ]; then TZ=UTC0 touch -h -t "$stamp" "$dir/$f" 2> /dev/null || TZ=UTC0 touch -t "$stamp" "$dir/$f" 2> /dev/null || true; fi
  done
}

# vbw_dirty_files FILE...: those of the project-relative FILEs that differ from
# HEAD or are new, comma-separated, each read in the repository that tracks it
# (vbw_plan_paths: a folder entry covers the submodules inside it; vbw_changed).
vbw_dirty_files() {
  vbw_dirty_compute "$@"
  printf '%s' "$VBW_DIRTY"
}

# vbw_dirty_files_into VAR FILE...: vbw_dirty_files in VAR, asked in the caller's shell so
# the answer is kept for the commit that follows (vbw_changed_prime).
vbw_dirty_files_into() {
  local v=$1
  shift
  vbw_dirty_compute "$@"
  printf -v "$v" '%s' "$VBW_DIRTY"
}

vbw_dirty_compute() {
  VBW_DIRTY=
  [ $# -gt 0 ] || return 0
  local f r t rels out=""
  vbw_plan_paths "$@"
  for r in ${VBW_REPOS[@]+"${VBW_REPOS[@]}"}; do
    rels=()
    while IFS= read -r -d '' f; do rels+=("$f"); done < <(vbw_in_repo "$r")
    vbw_changed_prime "$r" "${rels[@]}"
    while IFS= read -r -d '' t && IFS= read -r -d '' f; do out="$out${out:+, }${r:+$r/}$f"; done \
      < <(vbw_changed "$r" "${rels[@]}")
  done
  VBW_DIRTY=$out
}

VBW_MIN_JQ=1.7

# version_at_least HAVE NEED: dotted numeric comparison.
version_at_least() {
  # What sort -t. -k1,1n -k2,2n -k3,3n | head -n 1 answers, without a process (R326): the first
  # three dotted parts compared as numbers (a missing or non-numeric part counts 0), a tie going to
  # the line that sorts first as text.
  local -a h n
  local i a b
  IFS=. read -r -a h <<< "$1"
  IFS=. read -r -a n <<< "$2"
  for i in 0 1 2; do
    a=${h[$i]:-0}
    b=${n[$i]:-0}
    a=${a%%[!0-9]*}
    b=${b%%[!0-9]*}
    a=$((10#${a:-0}))
    b=$((10#${b:-0}))
    [ "$a" -eq "$b" ] || { [ "$b" -lt "$a" ]; return; }
  done
  [ "$2" = "$1" ] || [[ "$2" < "$1" ]]
}

# vbw_jq_floor: read `jq --version` once and set VBW_JQ_VERSION (empty when jq is
# missing), VBW_JQ_MSG and VBW_JQ_FIX. Returns 1 for a missing jq or one below
# VBW_MIN_JQ, 0 otherwise. A missing jq never ends a shell running under set -e.
vbw_jq_floor() {
  local raw=""
  raw=$(jq --version 2> /dev/null) || raw=""
  # What sed 's/^jq-//; s/-.*//' leaves of it (the first line only, as sed reads it per line).
  VBW_JQ_VERSION=${raw%%$'\n'*}
  VBW_JQ_VERSION=${VBW_JQ_VERSION#jq-}
  VBW_JQ_VERSION=${VBW_JQ_VERSION%%-*}
  VBW_JQ_MSG="" VBW_JQ_FIX=""
  if [ -z "$VBW_JQ_VERSION" ]; then
    VBW_JQ_MSG="jq is missing"
    VBW_JQ_FIX="install jq (brew install jq / apt install jq)"
    return 1
  fi
  if ! version_at_least "$VBW_JQ_VERSION" "$VBW_MIN_JQ"; then
    VBW_JQ_MSG="jq $VBW_JQ_VERSION is too old (VBW needs $VBW_MIN_JQ or later)"
    VBW_JQ_FIX="a current jq from github.com/jqlang/jq/releases; on Debian 12: apt install -t bookworm-backports jq"
    return 1
  fi
  return 0
}

# vbw_require_jq: vbw_jq_floor, and on failure the message and its fix on stderr.
vbw_require_jq() {
  vbw_jq_floor && return 0
  vbw_out 'vbw: %s\n    fix: %s\n' "$VBW_JQ_MSG" "$VBW_JQ_FIX" >&2
  return 1
}
