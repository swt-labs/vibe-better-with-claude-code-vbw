#!/usr/bin/env bash
# The record's own history (docs/proof.md, "Whose commits VBW judges"): the
# commits made since this record was born. VBW's trailers (VBW-Plan, VBW-Fix,
# VBW-Req) carry bare ids, and ids restart when a project starts a new record:
# a retired roadmap (VBW 1, or a record removed and made again) left commits
# whose trailers name ids the new record uses again. A commit older than the
# record cannot be one of its plans' commits: the record is born with its first
# commit, and `vbw approve` commits the record before any build can commit.
# So every reader of trailers walks only the commits after the newest commit
# that added .vbw/record.json; a project whose record was never committed walks
# its whole history, as before.

# history_base: the newest commit that added .vbw/record.json, or nothing.
history_base() {
  history_base_load
  [ -z "$HISTORY_BASE" ] || printf '%s\n' "$HISTORY_BASE"
}

# history_base_load: sets HISTORY_BASE (history_base), asked of git once per command
# for the project's own folder (R326; vbw_git_forget starts the question over).
history_base_load() {
  local line
  if vbw_gc_here && [ -n "${VBW_GC_BASE_SET:-}" ]; then
    HISTORY_BASE=$VBW_GC_BASE
    HISTORY_BASE_PARENTS=$VBW_GC_BASE_PARENTS
    return 0
  fi
  # The commit and its parents (history_args reads them) in one question.
  line=$(git -C "$VBW_ROOT" log --diff-filter=A --format='%H %P' -1 -- .vbw/record.json 2> /dev/null) || line=
  HISTORY_BASE=${line%% *}
  HISTORY_BASE_PARENTS=
  [ "$line" = "$HISTORY_BASE" ] || HISTORY_BASE_PARENTS=${line#* }
  if vbw_gc_here; then
    VBW_GC_BASE=$HISTORY_BASE
    VBW_GC_BASE_PARENTS=$HISTORY_BASE_PARENTS
    VBW_GC_BASE_SET=1
  fi
}

# history_args: sets HISTORY_ARGS, the revisions a `git log` of the record's own
# history takes: HEAD, then ^PARENT for each parent of the record's birth commit
# (the birth commit itself adds no plan work, so including it changes nothing).
# Use: git log [options] "${HISTORY_ARGS[@]}" (before any "--").
history_args() {
  local p
  if vbw_gc_here && [ -n "${VBW_GC_HARGS_SET:-}" ]; then
    HISTORY_ARGS=("${VBW_GC_HARGS[@]}")
    return 0
  fi
  HISTORY_ARGS=(HEAD)
  history_base_load
  # The parents of the birth commit, as history_base_load read them with it.
  for p in $HISTORY_BASE_PARENTS; do HISTORY_ARGS+=("^$p"); done
  if vbw_gc_here; then
    VBW_GC_HARGS=("${HISTORY_ARGS[@]}")
    VBW_GC_HARGS_SET=1
  fi
}

# history_args_in REPO: HISTORY_ARGS for the repository REPO inside the project
# (a submodule, named as vbw_repos names it; "" is the project: history_args).
# A submodule has no record of its own, so its bound is the commit the record's
# birth commit pointed it at: HEAD without that commit and its ancestors. When
# the birth commit had no submodule there, or REPO lacks that commit, its whole
# history.
history_args_in() {
  local base s
  [ -n "$1" ] || { history_args; return 0; }
  HISTORY_ARGS=(HEAD)
  history_base_load
  base=$HISTORY_BASE
  [ -n "$base" ] || return 0
  s=$(git -C "$VBW_ROOT" rev-parse -q --verify "$base:$1" 2> /dev/null) || return 0
  ! git -C "$VBW_ROOT/$1" cat-file -e "$s^{commit}" 2> /dev/null || HISTORY_ARGS+=("^$s")
}

# history_repos: sets HISTORY_REPOS, the repositories whose history holds VBW's
# commits: the project ("") and each checked-out submodule (vbw_subs), named as
# vbw_repos names them. Each is read with history_args_in and git -C
# "$VBW_ROOT${r:+/$r}"; a path git prints there is relative to it, so a reader
# names a file by its project path, "${r:+$r/}PATH".
history_repos() {
  local p
  HISTORY_REPOS=("")
  while IFS= read -r -d '' p; do HISTORY_REPOS+=("$p"); done < <(vbw_subs)
}

# plan_has_commit ID [FILE...]: true when some commit of the record's own
# history (history_args_in) carries "VBW-Plan: ID" (an exact token): an older
# commit naming the same id is an old roadmap's, not this plan's. Read in the
# project's repository and in each submodule that tracks one of the plan's FILEs
# (vbw_plan_paths, history_args_in), where vbw commit commits them.
plan_has_commit() {
  local id="$1" line r repos=("") HISTORY_ARGS=()
  shift
  vbw_plan_paths ${@+"$@"}
  for r in ${VBW_REPOS[@]+"${VBW_REPOS[@]}"}; do [ -z "$r" ] || repos+=("$r"); done
  for r in "${repos[@]}"; do
    history_args_in "$r"
    while IFS= read -r line; do
      [ "$line" = "$id" ] && return 0
    done < <(git -C "$VBW_ROOT${r:+/$r}" log --format='%(trailers:key=VBW-Plan,valueonly)' "${HISTORY_ARGS[@]}" 2> /dev/null)
  done
  return 1
}
