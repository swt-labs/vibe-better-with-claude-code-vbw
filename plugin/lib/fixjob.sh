#!/usr/bin/env bash
# The fix round's re-check as a job the kernel owns (R316, docs/proof.md). vbw fix done
# --start ID... starts the round's vbw fix done detached from whatever started it (its own
# process group, no terminal, no input), so the re-check runs to its end however long it
# takes and whatever stops the agent's shell; it answers the job's state after one bounded
# wait. vbw fix done --wait [JOB] waits again. The plain vbw fix done registers as a job of
# its own too, so one store, one hold and one answer serve both.
#
# The store: .vbw/runtime/fixdone/JOB/ holds the job's fixes (JSON array), its owner's
# process id (pid), when it started (started), the number of units it will run (total), its
# output (output, the detached job only) and its result (result, written once, atomically,
# when the job ends: closed, open with each reason, approval, exit). Beside it, one hold per
# fix (hold.FIX, the plan_run_hold precedent: a file holding the owner's process id, taken
# by the exclusive create) refuses a second start and a plain vbw fix done of a fix while a
# job holds it.
#
# A job is running while its result is missing and its owner process is alive, finished
# once its result exists, and gone when its owner is no process and no result was
# recorded: its fixes stay open, and the answer gives the command that runs them again.
# Liveness is kill -0 only (vbw_lock_alive: under the Claude Code sandbox a process of
# another session answers "Operation not permitted", which counts as alive). JSON only
# through jq.

[ -z "${VBW_LOADED_FIXJOB:-}" ] || return 0 # load once per process (R299)
VBW_LOADED_FIXJOB=1

FIXJOB_KEEP=10
FJ_ID=
FJ_DIR=
FJ_OPEN='[]'
FJ_APPROVAL='[]'
FJ_CLOSED='[]'
FJ_FIXES='[]'

# fixjob_root: the store's folder.
fixjob_root() {
  printf '%s/fixdone' "$VBW_RUNTIME"
}

# fixjob_rel PATH: PATH relative to the project folder (how the answers name files).
fixjob_rel() {
  printf '%s' "${1#"$VBW_ROOT"/}"
}

# fixjob_slice: how long one wait lasts: VBW_FIX_WAIT_SECONDS when it is a whole number
# below 300, else 300 (the most a wait ever lasts).
fixjob_slice() {
  local v="${VBW_FIX_WAIT_SECONDS:-}"
  case "$v" in
    '' | *[!0-9]*) printf '300' ;;
    *)
      if [ ${#v} -gt 4 ] || [ "$((10#$v))" -gt 300 ]; then printf '300'; else printf '%s' "$((10#$v))"; fi ;;
  esac
}

# fixjob_state JOB: running, finished or gone.
fixjob_state() {
  local d pid
  d="$(fixjob_root)/$1"
  if [ -f "$d/result" ]; then printf 'finished'; return 0; fi
  pid=$(vbw_lock_holder "$d/pid")
  if [ -n "$pid" ] && vbw_lock_alive "$pid"; then printf 'running'; else printf 'gone'; fi
}

# fixjob_jobs: the job ids, oldest first, one per line.
fixjob_jobs() {
  local d
  for d in "$(fixjob_root)"/*/; do
    [ -d "$d" ] || continue
    d=${d%/}
    printf '%s\n' "${d##*/}"
  done
}

# fixjob_latest [FIX]: the newest job (of FIX when named); empty when there is none.
# shellcheck disable=SC2120 # the fix argument is passed by cmd-run.sh
fixjob_latest() {
  local j last=''
  while IFS= read -r j; do
    [ -n "$j" ] || continue
    if [ -n "${1:-}" ]; then
      jq -e --arg f "$1" 'index($f)' "$(fixjob_root)/$j/fixes" > /dev/null 2>&1 || continue
    fi
    last=$j
  done < <(fixjob_jobs)
  printf '%s' "$last"
}

# fixjob_of_pid PID: the job whose owner is PID (empty when none).
fixjob_of_pid() {
  local j
  while IFS= read -r j; do
    [ -n "$j" ] || continue
    if [ "$(vbw_lock_holder "$(fixjob_root)/$j/pid")" = "$1" ]; then vbw_out '%s' "$j"; return 0; fi
  done < <(fixjob_jobs)
}

# fixjob_prune: keep the newest FIXJOB_KEEP jobs; an older one that is not running goes.
fixjob_prune() {
  local list=() j n i=0
  while IFS= read -r j; do [ -z "$j" ] || list+=("$j"); done < <(fixjob_jobs)
  n=${#list[@]}
  while [ "$i" -lt $((n - FIXJOB_KEEP)) ]; do
    j=${list[$i]}
    if [ "$(fixjob_state "$j")" != running ]; then
      vbw_guard_add dir "$(fixjob_root)/$j"
      vbw_guard_drop "$(fixjob_root)/$j"
    fi
    i=$((i + 1))
  done
}

# fixjob_new ID...: a job for these fixes, owned by this process; sets FJ_ID and FJ_DIR. The
# folder is removed again when the command dies before it is kept (fixjob_keep).
fixjob_new() {
  local base n=1 id
  mkdir -p "$(fixjob_root)" || vbw_die "cannot create $(fixjob_root)"
  fixjob_prune
  base="fixdone-$(vbw_now | tr -d ':-')"
  id=$base
  while ! mkdir "$(fixjob_root)/$id" 2> /dev/null; do
    n=$((n + 1))
    [ "$n" -lt 100 ] || vbw_die "cannot create a job folder under $(fixjob_root)"
    id=$(printf '%s-%02d' "$base" "$n")
  done
  FJ_ID=$id
  FJ_DIR="$(fixjob_root)/$id"
  vbw_guard_add dir "$FJ_DIR"
  FJ_FIXES=$(printf '%s\n' "$@" | jq -R . | jq -sc 'map(select(length > 0))')
  printf '%s\n' "$FJ_FIXES" > "$FJ_DIR/fixes"
  printf '%s\n' "$$" > "$FJ_DIR/pid"
  vbw_now > "$FJ_DIR/started"
}

# fixjob_keep: the job's folder stays (the command that made it succeeded).
fixjob_keep() {
  vbw_guard_forget "$FJ_DIR"
}

# fixjob_marker FIX: the hold's file; empty for a name that cannot be a file's name (it is no
# fix: it holds nothing, and the body says so).
fixjob_marker() {
  case "$1" in '' | *[!A-Za-z0-9._-]*) return 0 ;; esac
  printf '%s/hold.%s' "$(fixjob_root)" "$1"
}

# fixjob_hold FIX: take the hold of FIX for this process, or refuse naming the job that holds it.
fixjob_hold() {
  local marker owner job since i
  marker=$(fixjob_marker "$1")
  [ -n "$marker" ] || return 0
  for ((i = 0; i < 50; i++)); do
    if vbw_lock_create "$marker"; then
      vbw_guard_add lock "$marker"
      return 0
    fi
    owner=$(vbw_lock_holder "$marker")
    if [ -n "$owner" ] && vbw_lock_alive "$owner"; then
      job=$(fixjob_of_pid "$owner")
      since=$(vbw_hhmm "$(vbw_mtime "$marker")")
      vbw_die "$1 is held by ${job:-another vbw fix done} (pid $owner, since $since): its re-check is still running"$'\n'"Next: wait for it: vbw fix done --wait${job:+ $job}"
    fi
    if vbw_lock_takeover "$marker" "$owner"; then
      vbw_guard_add lock "$marker"
      return 0
    fi
  done
  vbw_die "$1 is held by another vbw fix done: its re-check is still running"$'\n'"Next: wait for it: vbw fix done --wait"
}

# fixjob_hold_all ID...: the holds of every fix, or none (a refusal gives back what it took).
fixjob_hold_all() {
  local f
  for f in "$@"; do fixjob_hold "$f"; done
}

# fixjob_hand_over PID ID...: the holds this process took now name PID (the detached job).
fixjob_hand_over() {
  local pid="$1" f marker tmp
  shift
  for f in "$@"; do
    marker=$(fixjob_marker "$f")
    [ -n "$marker" ] || continue
    [ "$(vbw_lock_holder "$marker")" = "$$" ] || continue
    tmp="$marker.$$"
    printf '%s\n' "$pid" > "$tmp" && mv -f "$tmp" "$marker"
    vbw_guard_forget "$marker"
  done
}

# fixjob_adopt ID...: the detached job owns the holds the starter handed over; they go with it.
fixjob_adopt() {
  local f
  for f in "$@"; do [ -z "$(fixjob_marker "$f")" ] || vbw_guard_add lock "$(fixjob_marker "$f")"; done
}

# fixjob_release ID...: give the holds back.
fixjob_release() {
  local f
  for f in "$@"; do [ -z "$(fixjob_marker "$f")" ] || vbw_guard_drop "$(fixjob_marker "$f")"; done
}

# fixjob_open FIX REASON: the fix stays open, for the reason the command printed.
fixjob_open() {
  FJ_OPEN=$(printf '%s' "$FJ_OPEN" | jq -c --arg f "$1" --arg r "$2" 'map(select(.fix != $f)) + [{fix: $f, reason: $r}]')
}

# fixjob_approval FILE...: check files that wait for the user's approval, so a check did not run.
fixjob_approval() {
  FJ_APPROVAL=$(printf '%s\n' "$@" | jq -R . | jq -sc --argjson a "$FJ_APPROVAL" '$a + map(select(length > 0)) | unique')
}

# fixjob_total N: the job will run N units (the progress an answer gives).
fixjob_total() {
  [ -z "$FJ_DIR" ] || printf '%s\n' "$1" > "$FJ_DIR/total" 2> /dev/null || true
}

# fixjob_limit SECONDS: the job's stall limit, the longest timeout among the units it runs (R353).
fixjob_limit() {
  [ -z "$FJ_DIR" ] || printf '%s\n' "$1" > "$FJ_DIR/limit" 2> /dev/null || true
}

# fixjob_finish EXIT: the job's result, written once and atomically.
fixjob_finish() {
  local tmp="$FJ_DIR/result.tmp"
  # A fix neither closed nor given a reason stays open without one: say so.
  jq -n -c --argjson fixes "$FJ_FIXES" --argjson closed "$FJ_CLOSED" --argjson open "$FJ_OPEN" --argjson ap "$FJ_APPROVAL" --argjson code "$1" '
    {closed: $closed,
     open: ($open + [$fixes[] as $f | select((($closed | index($f)) or any($open[]; .fix == $f)) | not)
        | {fix: $f, reason: "stopped before it finished: the job output says why"}]),
     approval: $ap, exit: $code}' > "$tmp" && mv -f "$tmp" "$FJ_DIR/result"
}

# fixjob_died: vbw_die ran inside a job: its end is recorded (exit 1) before the process goes.
fixjob_died() {
  [ -d "$FJ_DIR" ] || return 0
  fixjob_finish 1 2> /dev/null || true
}

# fixjob_answer JOB SLICE: the job's state as one JSON line (running, finished or gone).
fixjob_answer() {
  local d state pid fixes ndone=0 total=0 out=null n limit moved
  d="$(fixjob_root)/$1"
  state=$(fixjob_state "$1")
  fixes=$(cat "$d/fixes")
  case "$state" in
    running)
      pid=$(vbw_lock_holder "$d/pid")
      total=$(cat "$d/total" 2> /dev/null) || total=0
      case "$total" in '' | *[!0-9]*) total=0 ;; esac
      n=$(cat "$VBW_RUNTIME/proofsteps.$pid.count" 2> /dev/null) || n=0
      case "$n" in '' | *[!0-9]*) n=0 ;; esac
      ndone=$n
      # R353: the count's last move as the job recorded it, and the longest timeout among its units
      # (300 until it is known); stalled once the count has not moved for longer than that, judged
      # here on the kernel's clock. Stalled or not, the command to run by hand is the same wait.
      limit=$(cat "$d/limit" 2> /dev/null) || limit=300
      case "$limit" in '' | *[!0-9]*) limit=300 ;; esac
      moved=$(cat "$VBW_RUNTIME/proofsteps.$pid.moved" 2> /dev/null) || moved=
      [ -n "$moved" ] || moved=$(cat "$d/started" 2> /dev/null) || moved=$(vbw_now)
      jq -n -c --arg job "$1" --argjson fixes "$fixes" --argjson pid "$pid" --argjson ndone "$ndone" --argjson total "$total" --argjson slice "$2" \
        --argjson limit "$limit" --arg moved "$moved" --arg now "$(vbw_now)" '
        {job: $job, fixes: $fixes,
         state: (if (($now | fromdateiso8601) - ($moved | fromdateiso8601)) > $limit then "stalled" else "running" end),
         pid: $pid, units: {done: $ndone, total: $total}, stall: {limit: $limit, moved_at: $moved}, slice: $slice,
         next: "vbw fix done --wait \($job)"}' ;;
    finished)
      [ ! -f "$d/output" ] || out=$(jq -n -c --arg o "$(fixjob_rel "$d/output")" '$o')
      record_read | jq -c --arg job "$1" --argjson fixes "$fixes" --argjson out "$out" --argjson slice "$2" --slurpfile res "$d/result" '
        . as $r | $res[0] as $x
        | {job: $job, fixes: $fixes, state: "finished", exit: $x.exit, closed: $x.closed, open: $x.open, approval: $x.approval,
           recorded: ([$fixes[] as $f | {key: $f, value: any($r.fixes[]; .id == $f and .status != "open")}] | from_entries),
           output: $out, slice: $slice}' ;;
    *)
      jq -n -c --arg job "$1" --argjson fixes "$fixes" --argjson slice "$2" '
        {job: $job, fixes: $fixes, state: "gone", slice: $slice, next: "vbw fix done --start \($fixes | join(" "))"}' ;;
  esac
}

# fixjob_wait JOB SLICE: wait until the job is no longer running or SLICE seconds passed.
fixjob_wait() {
  local t0=$SECONDS
  while [ "$(fixjob_state "$1")" = running ] && [ $((SECONDS - t0)) -lt "$2" ]; do
    sleep 0.2
  done
}

# fixjob_start ID...: start the round's vbw fix done as a detached job, then one wait.
fixjob_start() {
  local out pid
  fixjob_new "$@"
  fixjob_hold_all "$@"
  out="$FJ_DIR/output"
  : > "$out"
  # Its own process group (bash job control), no hangup, no input: killing the starter's
  # group, or the shell it ran in, leaves the job running.
  set -m
  ( trap '' HUP; exec "$VBW_PLUGIN/bin/vbw" fix "done" --job "$FJ_ID" "$@" < /dev/null > "$out" 2>&1 ) &
  pid=$!
  set +m
  printf '%s\n' "$pid" > "$FJ_DIR/pid"
  fixjob_hand_over "$pid" "$@"
  fixjob_keep
  fixjob_wait "$FJ_ID" "$(fixjob_slice)"
  fixjob_answer "$FJ_ID" "$(fixjob_slice)"
}

# fixjob_wait_for [JOB]: one wait on JOB (the latest job when none is named), then its answer.
fixjob_wait_for() {
  local job="${1:-}"
  if [ -z "$job" ]; then
    job=$(fixjob_latest)
    [ -n "$job" ] || vbw_die "no fix done job exists"$'\n'"Next: start the round's re-check: vbw fix done --start ID..."
  else
    [ -d "$(fixjob_root)/$job" ] || vbw_die "unknown job $job"$'\n'"Next: vbw run state ID... names the latest job of a fix"
  fi
  fixjob_wait "$job" "$(fixjob_slice)"
  fixjob_answer "$job" "$(fixjob_slice)"
}

# fixjob_running: the running job's id, when one runs (empty otherwise).
fixjob_running() {
  local j found=''
  while IFS= read -r j; do
    [ -n "$j" ] || continue
    [ "$(fixjob_state "$j")" != running ] || found=$j
  done < <(fixjob_jobs)
  printf '%s' "$found"
}
