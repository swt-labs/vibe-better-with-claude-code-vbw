#!/usr/bin/env bash
# vbw commit [--task K] PLAN MESSAGE [FILE...]: commit the plan's declared files that
# changed (or only the named FILEs, each covered by the plan: one commit per
# task), with VBW-Plan/VBW-Req trailers (and VBW-Task: K with --task K, one of the plan's tasks). Nothing else in the working tree or the index is
# touched: the user's own staged work stays staged. A file inside a submodule is
# committed in the submodule (one commit per repository; the submodule's pointer in
# the project is never moved: docs/workflows.md, "Submodules"). vbw commit --fix FIX MESSAGE
# FILE...: an open project-command fix commits the named changed files (VBW-Fix);
# an open requirement fix, whatever opened it, commits the changed check files of
# its requirement (VBW-Fix, VBW-Req). Commits are serialized with
# the project lock, so parallel Devs never collide on git's index lock.

VBW_COMMIT_RE='^(feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert)\([^)]+\)!?: .+'

cmd_commit() {
  [ "${1:-}" != --fix ] || { shift; cmd_commit_fix "$@"; return; }
  local task=""
  if [ "${1:-}" = --task ]; then
    [ $# -ge 2 ] || vbw_usage_error "usage: vbw commit [--task K] PLAN MESSAGE [FILE...]"
    task="$2"
    shift 2
    [[ "$task" =~ ^[1-9][0-9]*$ ]] || vbw_usage_error "--task takes a task number of the plan (1, 2, ...), not '$task'"
  fi
  [ $# -ge 2 ] || vbw_usage_error "usage: vbw commit [--task K] PLAN MESSAGE [FILE...]"
  local plan="$1" msg="$2"
  shift 2
  printf '%s' "$msg" | grep -E "$VBW_COMMIT_RE" > /dev/null \
    || vbw_usage_error "commit message must be 'type(scope): description' (types: feat fix docs style refactor perf test build ci chore revert)"
  vbw_require_project
  local record reqs
  record=$(record_read)
  printf '%s' "$record" | jq -e --arg p "$plan" 'any(.plans[]; .id == $p)' > /dev/null \
    || vbw_die "unknown plan $plan"
  reqs=$(printf '%s' "$record" | jq -r --arg p "$plan" '.plans[] | select(.id == $p) | .reqs | join(", ")')
  if [ -n "$task" ]; then
    printf '%s' "$record" | jq -e --arg p "$plan" --argjson k "$task" '.plans[] | select(.id == $p) | (.tasks // []) | length >= $k' > /dev/null \
      || vbw_die "plan $plan has no task $task: --task takes one of its task numbers
Next: run vbw show plan $plan for the task numbers, then vbw commit --task K $plan MESSAGE"
  fi

  local files=() f
  while IFS= read -r -d '' f; do files+=("$f"); done \
    < <(printf '%s' "$record" | jq -j --arg p "$plan" '.plans[] | select(.id == $p) | .files[] | . + "\u0000"')
  # The plan's add-only files (R323): they travel in the same commit, with only the plan's own lines.
  local adds=() addsel=() af
  while IFS= read -r -d '' f; do adds+=("$f"); done \
    < <(printf '%s' "$record" | jq -j --arg p "$plan" '.plans[] | select(.id == $p) | (.adds // [])[] | . + "\u0000"')
  # A fix round changes an add-only file whole (R323): there it is an ordinary file of the plan.
  if [ ${#adds[@]} -gt 0 ] && printf '%s' "$record" | jq -e '.lease.kind == "fix"' > /dev/null; then
    files=(${files[@]+"${files[@]}"} "${adds[@]}")
    adds=()
  fi
  [ ${#files[@]} -gt 0 ] || [ ${#adds[@]} -gt 0 ] || vbw_die "plan $plan declares no files"

  local planned=$((${#files[@]} + ${#adds[@]}))
  if [ $# -eq 0 ]; then addsel=(${adds[@]+"${adds[@]}"}); fi
  if [ $# -gt 0 ]; then
    local named=() e covered
    for f in "$@"; do
      f="${f#./}"
      covered=0
      for af in ${adds[@]+"${adds[@]}"}; do
        if [ "$f" = "$af" ]; then covered=1; addsel+=("$f"); break; fi
      done
      [ "$covered" = 0 ] || continue
      for e in "${files[@]}"; do
        e="${e%/}"
        if [ "$f" = "$e" ] || { [ "${f#"$e"/}" != "$f" ] && [[ "/$f/" != *"/../"* ]]; }; then covered=1; break; fi
      done
      if [ "$covered" -eq 0 ]; then
        # A check file the plan may strengthen after a survivor (strengthen_files, R210).
        printf '%s' "$record" | jq -e --arg p "$plan" --arg f "$f" "$VBW_JQ_DEFS"'strengthen_files($p) | index($f) != null' > /dev/null \
          || vbw_die "$f is not covered by plan $plan: name only files the plan declares, or, after a survivor of vbw mutate $plan, a check file of a check of the plan's own rules (a file only other requirements' or other plans' checks name is never the plan's to commit)
Next: commit only the plan's files, or run vbw mutate $plan on a rule and strengthen a check file that one of its own rules' checks names"
      fi
      named+=("$f")
    done
    files=(${named[@]+"${named[@]}"})
  fi

  cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
  # An add-only file with uncommitted lines of the plan: HEAD plus exactly those lines is what goes
  # in (the adds lock keeps vbw add out of the file meanwhile); a change of the user's staged in it
  # refuses the commit.
  ADDS_FILES=()
  ADDS_BLOBS=()
  local held=0
  if [ ${#addsel[@]} -gt 0 ]; then
    # shellcheck source=adds.sh
    . "$VBW_LIB/adds.sh"
    adds_lock
    held=1
    for af in "${addsel[@]}"; do
      adds_pending "$plan" "$af" || continue
      git diff --cached --quiet -- "$af" || vbw_die "$af has a change staged by you: vbw commit $plan would commit it with the plan's lines
Next: unstage it (git restore --staged $af) or commit it yourself, then run vbw commit $plan again"
      adds_blob "$plan" "$af"
      ADDS_FILES+=("$af")
      ADDS_BLOBS+=("$ADDS_BLOB")
    done
    [ ${#ADDS_FILES[@]} -gt 0 ] || { adds_unlock; held=0; }
  fi
  [ ${#files[@]} -gt 0 ] || [ ${#ADDS_FILES[@]} -gt 0 ] || vbw_die "nothing to commit for $plan"
  record_lock

  # Changed = differs from HEAD (tracked, staged or not, incl. deletions) or new
  # and not ignored, each in the repository that tracks it (a submodule's files
  # in the submodule): one commit per repository, no submodule pointer moved.
  # A commit that fails after another repository committed: what was committed
  # is escalated and named, and the same command again commits the rest.
  local rc=0 trailers="VBW-Plan: $plan
VBW-Req: $reqs${task:+
VBW-Task: $task}" first=() firstn=()
  if [ ${#ADDS_FILES[@]} -gt 0 ]; then
    adds_commit "$msg" "$trailers" ${files[@]+"${files[@]}"} || rc=$?
    first=(${VBW_COMMITTED[@]+"${VBW_COMMITTED[@]}"})
    firstn=(${VBW_COMMITS[@]+"${VBW_COMMITS[@]}"})
    if [ "$rc" = 0 ]; then
      for af in "${ADDS_FILES[@]}"; do adds_mark "$plan" "$af"; done
      # Files in other repositories (submodules) are committed there, one commit each.
      if [ ${#files[@]} -gt 0 ]; then
        vbw_commit_paths "$msg" "$trailers" "${files[@]}" || rc=$?
        [ "$rc" != 1 ] || rc=0
      else
        VBW_COMMITTED=()
        VBW_COMMITS=()
      fi
    fi
    VBW_COMMITTED=(${first[@]+"${first[@]}"} ${VBW_COMMITTED[@]+"${VBW_COMMITTED[@]}"})
    VBW_COMMITS=(${firstn[@]+"${firstn[@]}"} ${VBW_COMMITS[@]+"${VBW_COMMITS[@]}"})
  else
    vbw_commit_paths "$msg" "$trailers" "${files[@]}" || rc=$?
    [ "$rc" != 1 ] || vbw_die "nothing to commit for $plan"
  fi

  record_unlock
  [ "$held" = 0 ] || adds_unlock
  [ ${#VBW_COMMITTED[@]} -eq 0 ] || commit_escalate "$plan" "$planned" "${VBW_COMMITTED[@]}"
  [ "$rc" = 0 ] || vbw_die "$VBW_COMMIT_ERR
Next: fix what stopped the commit (git's message above), then run vbw commit $plan again: it commits only the files still changed"
  vbw_commits_say "$plan"
}

# commit_escalate PLAN PLANNED_FILES CHANGED...: a changed file on a risk path
# raises the plan's phase to deep; a commit of more than twice the planned
# files (and at least 4) raises it one step. Runs with the lock released.
commit_escalate() {
  local plan="$1" planned="$2" changed n hit phase
  shift 2
  n=$#
  changed=$(printf '%s\0' "$@" | jq -Rsc 'split("\u0000")[:-1]')
  hit=$(printf '%s' "$changed" | jq -r "$VBW_JQ_DEFS"'[.[] | . as $f | ($f | risk_name) as $c | select($c != null) | "\($c) (\($f))"] | .[0] // empty')
  phase=$(jq -r --arg p "$plan" '.plans[] | select(.id == $p) | .phase' "$VBW_RECORD")
  if [ -n "$hit" ]; then
    # shellcheck source=rigor.sh
    . "$VBW_LIB/rigor.sh"
    rigor_escalate "$phase" "touches a risk path: $hit" deep
  fi
  if [ "$n" -ge 4 ] && [ "$n" -gt $((planned * 2)) ]; then
    # shellcheck source=rigor.sh
    . "$VBW_LIB/rigor.sh"
    rigor_escalate "$phase" "grew beyond its plan: $n files for $planned planned"
  fi
}

# cmd_commit_fix FIX MESSAGE FILE...: an open fix for a project command (any
# changed file), or an open requirement fix of any source (QA or a failing
# proof): then only changed check files of its requirement, with VBW-Fix and
# VBW-Req. FILEs must have changed and may not be under .vbw/.
cmd_commit_fix() {
  [ $# -ge 3 ] || vbw_usage_error "usage: vbw commit --fix FIX MESSAGE FILE..."
  local fix="$1" msg="$2" f req=""
  shift 2
  printf '%s' "$msg" | grep -E "$VBW_COMMIT_RE" > /dev/null || vbw_usage_error "commit message must be 'type(scope): description'"
  vbw_require_project
  local record
  record=$(record_read)
  printf '%s' "$record" | jq -e --arg f "$fix" 'any(.fixes[]?; .id == $f)' > /dev/null || vbw_die "unknown fix $fix"
  printf '%s' "$record" | jq -e --arg f "$fix" 'any(.fixes[]?; .id == $f and .status == "open")' > /dev/null \
    || vbw_die "$fix is not open: only an open fix commits"
  req=$(printf '%s' "$record" | jq -r --arg f "$fix" '[.fixes[] | select(.id == $f)][0] | if (.command // "") != "" then "" else (.req // "") end')
  [ -n "$req" ] || printf '%s' "$record" | jq -e --arg f "$fix" 'any(.fixes[]; .id == $f and (.command // "") != "")' > /dev/null \
    || vbw_die "$fix is not an open project-command or requirement fix"
  for f in "$@"; do
    f="${f#./}"
    case "/$f/" in /.vbw/* | */../*) vbw_die "$f: .vbw/ and paths outside the project cannot be committed by a fix" ;; esac
    [ -z "$req" ] && continue
    # A file the fix records (R317) is its own to commit, a check file or not.
    printf '%s' "$record" | jq -e --arg x "$fix" --arg p "$f" 'any(.fixes[]; .id == $x and any((.files // [])[]; . == $p))' > /dev/null && continue
    printf '%s' "$record" | jq -e --arg q "$req" --arg p "$f" 'any(.checks[]; .req == $q and any(.files[]?; . == $p))' > /dev/null && continue
    local other
    other=$(printf '%s' "$record" | jq -r --arg q "$req" --arg p "$f" '[.checks[] | select(.req != $q and any(.files[]?; . == $p)) | .req] | unique | join(", ")')
    if [ -n "$other" ]; then
      vbw_die "$f is a check file of $other, not of $req, the requirement $fix is about: it is not this fix's to commit"
    fi
    vbw_die "$f is not a check file of $req, the requirement $fix is about (a requirement with no check file has none to commit): commit code through its plan (vbw commit PLAN MESSAGE), new test files through vbw fix check first"
  done
  cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
  record_lock
  local rc=0
  vbw_commit_paths "$msg" "VBW-Fix: $fix${req:+
VBW-Req: $req}" "$@" || rc=$?
  [ "$rc" != 1 ] || vbw_die "nothing to commit for $fix: none of the named files changed"
  record_unlock
  [ "$rc" = 0 ] || vbw_die "$VBW_COMMIT_ERR
Next: fix what stopped the commit (git's message above), then run vbw commit --fix $fix again with the same files: it commits only the files still changed"
  vbw_commits_say "$fix"
}
