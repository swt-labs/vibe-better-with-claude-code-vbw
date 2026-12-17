#!/usr/bin/env bash
# One kernel run per plan at a time (R293, docs/workflows.md). vbw plan done PLAN and
# vbw mutate PLAN --run each hold a marker file of their own for the whole run: the file
# holds the run's process id (taken by the exclusive create, vbw_lock_create). A second
# run of the same command on the same plan finds a live holder and is refused at once,
# naming the holder's pid, the time it started (the marker's own time, as HH:MM, worded
# as the 'since HH:MM' wait line) and its command, then a Next: line to wait for it and
# never start a second one. A marker whose holder has ended, or that holds no readable
# id, is taken over (vbw_lock_takeover). The marker is registered with the guard, so it
# is given back however the run ends.

# plan_run_hold MARKER WHAT COMMAND NEXT: take MARKER, or refuse while a live run holds it.
# WHAT says what runs ("another run of P's queued breaks"), COMMAND is the holder's command
# line, NEXT the text of the Next: line (after "Next: ").
plan_run_hold() {
  local marker="$1" what="$2" cmd="$3" next="$4" i owner since
  mkdir -p "${marker%/*}" || vbw_die "cannot create ${marker%/*}"
  for ((i = 0; i < 50; i++)); do
    if vbw_lock_create "$marker"; then
      vbw_guard_add lock "$marker"
      return 0
    fi
    owner=$(vbw_lock_holder "$marker")
    if [ -n "$owner" ] && vbw_lock_alive "$owner"; then
      since=$(vbw_hhmm "$(vbw_mtime "$marker")")
      vbw_die "$what is still running (pid $owner, since $since, $cmd)"$'\n'"Next: $next"
    fi
    if vbw_lock_takeover "$marker" "$owner"; then
      vbw_guard_add lock "$marker"
      return 0
    fi
  done
  vbw_die "$what is still running ($cmd)"$'\n'"Next: $next"
}

# plan_done_reports unfinished|all: one line per marker of a vbw plan done (R348), for vbw status
# and vbw next. A marker whose holder has ended is a plan done that did not finish (it was killed
# outright: any other ending removes its marker): the line names the plan, says so and gives the
# command to run it again. With "all", a holder still running is told as running. A marker that
# holds no readable id is left out (its holder is still writing it, or it says nothing).
plan_done_reports() {
  local m id pid
  for m in "$VBW_RUNTIME"/plan-done.*.pid; do
    [ -e "$m" ] || continue
    id=${m##*/plan-done.}
    id=${id%.pid}
    pid=$(vbw_lock_holder "$m")
    [ -n "$pid" ] || continue
    if vbw_lock_alive "$pid"; then
      [ "$1" != all ] || vbw_out '%s: vbw plan done is running (pid %s)\n' "$id" "$pid"
    else
      vbw_out '%s: its vbw plan done did not finish (the plan is unchanged); run vbw plan done %s to run it again\n' "$id" "$id"
    fi
  done
}
