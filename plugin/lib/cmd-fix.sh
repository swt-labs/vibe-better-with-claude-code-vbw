#!/usr/bin/env bash
# vbw fix check FIX < CHECK: an open fix QA opened registers its regression test
# as a check of the finding's requirement (run, files and the optional exit,
# output, timeout, alone, as vbw apply takes them; the next free C id, marked
# fix: FIX). Any other fix is refused with what to do instead.
# vbw fix done ID [ID...] | retry ID (docs/proof.md). "done" is verified, not claimed:
# for a requirement's fix, none of the files it may touch has uncommitted
# changes, and the checks of every finished requirement pass now (the one reuse
# rule of vbw prove picks which run, in clean copies), so a fix cannot quietly break other work. Then, for a requirement
# proved by checks, or a project command, it awaits proof: the next vbw prove
# closes it or counts a failed attempt. For a [human] requirement no check can
# decide, so the fix closes and the requirement returns to the user for
# acceptance. `retry` reopens an escalated fix for one more attempt (the user's
# decision at the cap; a further failure escalates again). Several fixes close in
# one command: the candidate checks run once, a failing check
# fails the fixes whose files serve it (every named fix when it serves none), and a fix that cannot close is named while the
# others still close; the exit code is non-zero when any could not.

# Every library is loaded by the function that runs its code (R372): a command that never calls it never opens it.

# cmd_fix_files RECORD ID: the files the fix may touch, NUL-separated: those of the plans
# serving its requirement and the files its finding or its proof recorded on it (R317).
cmd_fix_files() {
  printf '%s' "$1" | jq -j --arg f "$2" "$VBW_JQ_DEFS"'
    [.fixes[] | select(.id == $f)][0] as $x
    | select($x != null) | ($x.req) as $q
    | select($q != null or ($x.files // []) != [])
    | ((if $q == null then [] else [.plans[] | select(any(.reqs[]; . == $q)) | plan_files[]] end) + ($x.files // [])) | unique[] | . + "\u0000"'
}

# cmd_fix_checks RECORD ID: the checks the fix's files serve: those of the finished requirements
# a plan of which lists one, and those that list one themselves (R317).
cmd_fix_checks() {
  local files=() f
  while IFS= read -r -d '' f; do files+=("$f"); done < <(cmd_fix_files "$1" "$2")
  printf '%s' "$1" | jq -r --slurpfile files \
    <(printf '%s\n' ${files[@]+"${files[@]}"} | jq -R . | jq -sc 'map(select(length > 0))') "$VBW_JQ_DEFS"'
    $files[0] as $files | . as $r
    | [.requirements[] | .id as $q | [$r.plans[] | select(any(.reqs[]; . == $q))] as $ps
       | select(($ps | length) > 0 and all($ps[]; .status == "done")
                and any($ps[] | plan_files[]; . as $x | any($files[]; . == $x))) | $q] as $reqs
    | .checks[] | select((.req as $q | any($reqs[]; . == $q)) or any((.files // [])[]; . as $x | any($files[]; . == $x))) | .id'
}

# cmd_fix_finished_checks RECORD: the checks of every finished requirement (it
# has plans and all are done).
cmd_fix_finished_checks() {
  printf '%s' "$1" | jq -r '. as $r
    | [.requirements[] | .id as $q | [$r.plans[] | select(any(.reqs[]; . == $q))] as $ps
       | select(($ps | length) > 0 and all($ps[]; .status == "done")) | $q] as $reqs
    | .checks[] | select(.req as $q | any($reqs[]; . == $q)) | .id'
}

# cmd_fix_check FIX: the check document on stdin becomes a check of the finding's requirement.
cmd_fix_check() {
  [ $# -eq 1 ] || vbw_usage_error "usage: vbw fix check FIX < CHECK  (a JSON object: run, files and optionally exit, output, timeout, alone)"
  vbw_require_project
  local id="$1" doc record why
  doc=$(cat)
  printf '%s' "$doc" | jq -e 'type == "object" and (keys - ["run", "files", "exit", "output", "timeout", "alone"]) == []
      and (.run | type == "array") and (.files | type == "array" and length > 0)' > /dev/null 2>&1 \
    || vbw_usage_error "the check is a JSON object on stdin: run (argv array), files (the test files it runs, non-empty) and optionally exit, output, timeout, alone"
  record=$(record_read)
  why=$(printf '%s' "$record" | jq -r --arg f "$id" '[.fixes[] | select(.id == $f)][0] as $x
    | if $x == null then "unknown fix \($f)"
      elif $x.status != "open" then "\($f) is \($x.status), not open: its checks can no longer change; QA opens a new fix if the problem remains"
      elif $x.source != "qa" then "\($f) was not opened by QA: only the fix of a QA finding adds a regression test; a proof failure is fixed in the code its check already tests, and a new check goes through the plan (vbw next)"
      else empty end')
  [ -z "$why" ] || vbw_die "$why"
  local f
  while IFS= read -r f; do
    [ -f "$VBW_ROOT/$f" ] || vbw_die "$f does not exist: create the test file before registering it"
  done < <(printf '%s' "$doc" | jq -r '.files[] | strings')
  record_update "$VBW_JQ_DEFS"'[.fixes[] | select(.id == $f)][0].req as $q
    | .checks += [{id: (.checks | next_id("C")), req: $q} + $d + {fix: $f}]' --arg f "$id" --argjson d "$doc"
  jq -r --arg f "$id" '.checks[-1] | "\(.id) added to \(.req) by \($f)"' "$VBW_RECORD"
}

# fix_unit_lines RESULTS ORDER WHY REUSED: one line per unit, in ORDER (a JSON
  # array of names): a reused one says since when it passed, one that ran gives
  # the proof summary's line (status, exit, seconds, why it ran, the last line of
  # a failing one's output). WHY and REUSED map a name to text.
fix_unit_lines() {
  # shellcheck source=unittime.sh
  . "$VBW_LIB/unittime.sh" # every path of fix_unit_lines prints the units through UNITTIME_DEFS
  printf '%s' "$1" | jq -r --argjson order "$2" --argjson w "$3" --argjson re "$4" "$UNITTIME_DEFS"'. as $r | $order[] | . as $k
    | if $re[$k] then "\($k) unchanged since its pass (\($re[$k]))"
      elif $r[$k] then $r[$k] | "\($k) \(.status)\(if .status == "fail" or .status == "timeout" then " (exit \(.exit // "none"))" else "" end) \(.seconds | sec)s\(if $w[$k] then " ran: \($w[$k])" else "" end)\(if .status == "pass" then "" else ": " + ((.tail // "") | split("\n") | last // "") end)"
      else empty end'
}

# vbw fix restore FILE...: the user chose to bring each FILE, delivered by a plan and
# changed outside any plan (the last proof's deviations, no decision covering it),
# back to what its plan made. Each gets one fix naming it (restore), on the plan's
# first requirement; the proof closes it once the file no longer deviates. All or
# nothing: an unknown or already restoring file refuses the whole command.
cmd_fix_restore() {
  [ $# -ge 1 ] || vbw_usage_error "usage: vbw fix restore FILE [FILE...]"
  vbw_require_project
  local record dv dvf files why
  record=$(record_read)
  # shellcheck source=cmd-next.sh
  . "$VBW_LIB/cmd-next.sh"
  # shellcheck source=qa-inputs.sh
  . "$VBW_LIB/qa-inputs.sh"
  dv=$(qa_deviations "$record")
  # The record update reads the deviations from a file of its own (a pipe would be gone by then).
  vbw_scratch_json dvf "$dv"
  files=$(printf '%s\n' "$@" | jq -R . | jq -sc 'unique')
  why=$(printf '%s' "$record" | jq -r --slurpfile dv <(printf '%s' "$dv") --argjson fs "$files" '. as $r
    | [$dv[0][]?[] | select(.decision == null)] as $d
    | $fs[] as $f
    | ([$r.fixes[] | select(.restore == $f and (.status | IN("open", "fixed"))) | .id][0]) as $by
    | if any($d[]; .file == $f) | not then "\($f) is not a file its plan delivered that changed outside any plan (vbw show evidence lists them)"
      elif $by != null then "\($f) is already being restored by \($by)"
      else empty end')
  [ -z "$why" ] || vbw_die "$(printf '%s' "$why" | head -1)"
  record_update "$VBW_JQ_DEFS"'. as $r | [$dv[0][]?[] | select(.decision == null)] as $d
    | reduce $fs[] as $f (.;
        first($d[] | select(.file == $f)) as $x
        | .fixes += [{id: next_fix_id, req: first($r.plans[] | select(.id == $x.plan) | .reqs[0]), restore: $f, attempts: 0, status: "open",
            note: "Restore \($f): \($x.plan) delivered it (commit \($x.commit[0:12])) and it was \($x.change) outside any plan; the user chose to bring it back to what \($x.plan) made"}])' \
    --slurpfile dv "$dvf" --argjson fs "$files"
  vbw_guard_drop "$dvf"
  jq -r --argjson fs "$files" '.fixes[] | select(.status == "open" and (.restore | IN($fs[]))) | "\(.id) opened for \(.req): restore \(.restore)"' "$VBW_RECORD"
}

# cmd_fix_done_run [--job JOB] ID...: vbw fix done as a job (R316, fixjob.sh). The plain command
# registers a job of its own, takes the hold of each fix (a fix a running job holds refuses it,
# naming the job) and runs here; the detached job (--job, started by --start) finds its job and
# its holds made. Either way the body below runs, and the job's end is recorded once.
cmd_fix_done_run() {
  local rc=0 job='' id ids=() seen=" "
  # shellcheck source=fixjob.sh
  . "$VBW_LIB/fixjob.sh"
  if [ "${1:-}" = "--job" ]; then job="$2"; shift 2; fi
  for id in "$@"; do
    case "$seen" in *" $id "*) continue ;; esac
    seen="$seen$id "
    ids+=("$id")
  done
  if [ -n "$job" ]; then
    [ -d "$(fixjob_root)/$job" ] || vbw_die "unknown job $job"
    # shellcheck disable=SC2034 # the job's state, read by fixjob.sh
    FJ_ID=$job
    FJ_DIR="$(fixjob_root)/$job"
    # shellcheck disable=SC2034 # read by fixjob_finish
    FJ_FIXES=$(cat "$FJ_DIR/fixes")
    fixjob_adopt ${ids[@]+"${ids[@]}"}
  else
    fixjob_new ${ids[@]+"${ids[@]}"}
    fixjob_hold_all ${ids[@]+"${ids[@]}"}
    fixjob_keep
  fi
  VBW_DIE_HOOK=fixjob_died
  cmd_fix_done_body ${ids[@]+"${ids[@]}"} || rc=$?
  # shellcheck disable=SC2034 # read by vbw_die
  VBW_DIE_HOOK=
  fixjob_finish "$rc"
  fixjob_release ${ids[@]+"${ids[@]}"}
  return "$rc"
}

cmd_fix() {
  local mode="${1:-}"
  [ "$mode" != check ] || { shift; cmd_fix_check "$@"; return; }
  [ "$mode" != restore ] || { shift; cmd_fix_restore "$@"; return; }
  if [ "$mode" = "done" ] && [ "${2:-}" = "--start" ] && [ $# -ge 3 ]; then
    vbw_require_project
    # shellcheck source=fixjob.sh
    . "$VBW_LIB/fixjob.sh"
    shift 2
    fixjob_start "$@"
    return
  fi
  if [ "$mode" = "done" ] && [ "${2:-}" = "--wait" ] && [ $# -le 3 ]; then
    vbw_require_project
    # shellcheck source=fixjob.sh
    . "$VBW_LIB/fixjob.sh"
    fixjob_wait_for "${3:-}"
    return
  fi
  if [ "$mode" = "done" ] && [ "${2:-}" = "--job" ] && [ $# -ge 4 ]; then
    vbw_require_project
    shift
    cmd_fix_done_run "$@"
    return
  fi
  { [ "$mode" = "done" ] && [ $# -ge 2 ] && [ "${2#--}" = "$2" ]; } || { [ "$mode" = retry ] && [ $# -eq 2 ]; } \
    || vbw_usage_error "usage: vbw fix done ID [ID...] | fix done --start ID... | fix done --wait [JOB] | fix retry ID | fix check FIX < CHECK | fix restore FILE [FILE...]"
  shift
  vbw_require_project
  local record id
  if [ "$mode" = retry ]; then
    record=$(record_read)
    id="$1"
    printf '%s' "$record" | jq -e --arg f "$id" 'any(.fixes[]; .id == $f)' > /dev/null || vbw_die "unknown fix $id"
    # The user decides to try again after the cap: one more attempt.
    printf '%s' "$record" | jq -e --arg f "$id" 'any(.fixes[]; .id == $f and .status == "escalated")' > /dev/null \
      || vbw_die "$id is not escalated"
    record_update '(.fixes[] | select(.id == $f)).status = "open"' --arg f "$id"
    printf '%s reopened for one more attempt\n' "$id"
    return 0
  fi
  cmd_fix_done_run "$@"
}

# fix_stopped SIGNAL: vbw fix done was told to stop (checks_stop_run) after its checks
# started and before its runs were saved: the units that finished are saved to the proof's
# reuse store (the next round reuses them), the failed ones' output is kept, and no finding
# is judged or closed. A unit that was stopped has no result here; a round that cannot start a
# process (R351, checks_fork_end; SIGNAL is 'fork') ends the same way, the fix stays open. It runs inside
# cmd_fix_done_body, so its variables are that command's own.
fix_stopped() {
  local part res='{}' tf='{}' off=false
  part=$(printf '%s' "$CHECKS_PARTIAL" | jq -c 'select(type == "object")' 2> /dev/null) || part=
  # Between the run and its save the results are all there.
  [ -n "$part" ] || part=${fixres:-}
  [ -n "$part" ] || return 0
  [ ${#todo[@]} -eq 0 ] || res=$(checks_plan_results "$part")
  [ ${#TF_TODO[@]} -eq 0 ] || tf=$(testfiles_results "$part")
  checks_keep "$res" '{}' "$tf"
  [ -z "$noreads" ] || off=true
  res=$(printf '%s' "$res" | jq -c --argjson off "$off" "$PROVE_FLAT")
  tf=$(printf '%s' "$tf" | jq -c --argjson off "$off" "$PROVE_FLAT")
  proofreuse_save "$record" "$res" '{}' "$head" "$at"
  [ "$tf" = '{}' ] || testfiles_save "$record" "$tf" "$head" "$at"
}

# fix_broke_keep FIX IDS: the checks of finished work FIX's last re-check broke (a JSON array of
# check ids), kept in .vbw/runtime/broke/FIX.json for the next round's vbw show fix (R359); an empty
# list removes the file. Written atomically, and never into the record: the output stays in
# .vbw/runtime/output/.
fix_broke_keep() {
  local dir="$VBW_RUNTIME/broke" tmp
  if [ "$2" = '[]' ]; then
    rm -f "$dir/$1.json"
    return 0
  fi
  mkdir -p "$dir" || vbw_die "cannot create $dir"
  tmp=$(mktemp "$dir/keep.XXXXXX") || vbw_die "cannot create a temporary file in $dir"
  printf '%s\n' "$2" > "$tmp" && mv -f "$tmp" "$dir/$1.json" || { rm -f "$tmp"; vbw_die "cannot keep the broken checks of $1 in $dir"; }
}

# cmd_fix_done_body ID...: the round's re-check and the judging of each fix (the body of
# vbw fix done, unchanged by its being a job); notes what stays open and why for fixjob.sh.
cmd_fix_done_body() {
  local record id
  # The checks of every finished requirement are the candidates; the one reuse
  # rule of vbw prove picks which run, on clean copies, and their read lists are kept.
  # shellcheck source=prooftime.sh
  . "$VBW_LIB/prooftime.sh"
  # shellcheck source=slots.sh
  . "$VBW_LIB/slots.sh"
  # VBW's own steps tile the command up to its record step (R202): the reading
  # and the judging of the named fixes are planning; a wait for a slot is not.
  prooftime_begin
  record=$(record_read)

  # Each named fix is judged alone: unknown, not open and dirty fixes are named
  # and left out; the rest are candidates.
  local ids=() bad=0 dirty f seen=" "
  local fl=()
  for id in "$@"; do
    case "$seen" in *" $id "*) continue ;; esac
    seen="$seen$id "
    if ! printf '%s' "$record" | jq -e --arg f "$id" 'any(.fixes[]; .id == $f)' > /dev/null; then
      fixjob_open "$id" "unknown fix $id"
      printf 'vbw: unknown fix %s\n' "$id" >&2
      bad=1
      continue
    fi
    if ! printf '%s' "$record" | jq -e --arg f "$id" 'any(.fixes[]; .id == $f and .status == "open")' > /dev/null; then
      fixjob_open "$id" "$id is not open"
      printf 'vbw: %s is not open\n' "$id" >&2
      bad=1
      continue
    fi
    fl=()
    while IFS= read -r -d '' f; do fl+=("$f"); done < <(cmd_fix_files "$record" "$id")
    dirty=$(vbw_dirty_files ${fl[@]+"${fl[@]}"})
    if [ -n "$dirty" ]; then
      fixjob_open "$id" "$id has uncommitted changes in: $dirty (commit them with vbw commit PLAN \"fix(scope): ...\")"
      printf 'vbw: %s has uncommitted changes in: %s (commit them with vbw commit PLAN "fix(scope): ...")\n' "$id" "$dirty" >&2
      bad=1
      continue
    fi
    ids+=("$id")
  done

  # Nothing runs for a round with no fix to judge: the proof's libraries load only when there is one.
  if [ ${#ids[@]} -gt 0 ]; then
    # shellcheck source=checks.sh
    . "$VBW_LIB/checks.sh"
    # shellcheck source=proofcopy.sh
    . "$VBW_LIB/proofcopy.sh"
    # shellcheck source=proofscan.sh
    . "$VBW_LIB/proofscan.sh" # read before the cd below: PROOFSCAN_TYPED_PWD is the folder as the shell typed it
    # shellcheck source=proofreuse.sh
    . "$VBW_LIB/proofreuse.sh"
    # shellcheck source=proofcauses.sh
    . "$VBW_LIB/proofcauses.sh"
    # shellcheck source=testfiles.sh
    . "$VBW_LIB/testfiles.sh"
    # shellcheck source=proofsteps.sh
    . "$VBW_LIB/proofsteps.sh"
    # shellcheck source=reads.sh
    . "$VBW_LIB/reads.sh"
  fi
  local own_json cands_json tf_json obuf='' ebuf='' wait_files='' wf mine todo=() cands=() c at results='{}' held head noreads causes='' keys served='[]' tfres='{}' tfbad='' off wmap='{}' rmap='{}' tfwant=0 began=0
  # The run and its slot store open before the planning, which holds vbw:plan
  # (R202); the contract must be approved only when something will run.
  [ ${#ids[@]} -eq 0 ] || { mkdir -p "$VBW_RUNTIME" || vbw_die "cannot create $VBW_RUNTIME"; checks_open; began=1; }
  prooftime_step planning
  slots_hold vbw:plan || true
  prooftime_mark
  if [ ${#ids[@]} -gt 0 ]; then
    for id in "${ids[@]}"; do
      served=$(printf '%s' "$served" | jq -c --slurpfile s <(cmd_fix_checks "$record" "$id" | jq -R . | jq -sc 'map(select(length > 0))') '. + $s[0] | unique')
    done
    # shellcheck source=contract.sh
    . "$VBW_LIB/contract.sh"
    held=$(contract_held "$record")
    # Check files new or changed since the approval wait for it, whatever opened the fix.
    wait_files=$(contract_waiting "$record") || wait_files=
    # T174: nothing is proven before the user approves them, and no agent can ask for that,
    # so no check runs now (a long re-check would only wait for the approval): the fixes
    # await the proof that follows it, which runs every check.
    if [ -n "$wait_files" ]; then
      # A file is named only where a check these fixes serve reads it.
      mine=$(printf '%s' "$wait_files" | jq -R . | jq -rs --argjson served "$served" --slurpfile rec <(printf '%s' "$record") \
        'map(select(length > 0)) | map(select(. as $f | any($rec[0].checks[]; (.id as $i | $served | index($i)) and ((.files // []) | index($f))))) | join("\n")')
      while IFS= read -r wf; do [ -z "$wf" ] || fixjob_approval "$wf"; done <<< "$mine"
      mine=$(printf '%s' "$mine" | jq -Rrs 'split("\n") | map(select(length > 0)) | join(", ")')
      printf 'check files are waiting for approval, so no check runs before it%s\n' "${mine:+: $mine}"
      printf 'the user approves them first (vbw next asks); then vbw prove runs every check\n'
    fi
    cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
    mkdir -p "$VBW_RUNTIME" || vbw_die "cannot create $VBW_RUNTIME"
    proofsteps_clean
    noreads=$(reads_probe "$VBW_RUNTIME" 2>&1) || true
    head=$(vbw_head_tree 2> /dev/null) || head=
    # Any cause (R168) runs every candidate check, as it does in vbw prove, except
    # "nothing committed since the last passing proof": that proof is what fix done wants.
    causes=
    [ -n "$wait_files" ] || causes=$(proofcauses_find "$record" 0 "$head" fix)
    while IFS= read -r c; do
      [ -z "$c" ] || vbw_out 'every candidate check runs: %s\n' "$c"
    done < <(printf '%s\n' "$causes")
    # shellcheck disable=SC2034 # read by proofreuse_judge
    PROOFREUSE_STORE=$(proofreuse_store_read)
    while IFS= read -r c; do
      [ -n "$c" ] || continue
      if printf '%s\n' "$held" | grep -x -- "$c" > /dev/null; then
        # A check a fix added waits for the user's approval: the fix closes with the approved checks.
        vbw_out '%s waits for the user'"'"'s approval (a check %s added: %s); vbw next asks, then vbw prove runs it\n' "$c" \
          "$(printf '%s' "$record" | jq -r --arg c "$c" '.checks[] | select(.id == $c) | .fix')" \
          "$(printf '%s' "$record" | jq -r --arg c "$c" '.checks[] | select(.id == $c) | .files | join(", ")')"
        while IFS= read -r wf; do [ -z "$wf" ] || fixjob_approval "$wf"; done < <(printf '%s' "$record" | jq -r --arg c "$c" '.checks[] | select(.id == $c) | .files[]')
        continue
      fi
      mine=''
      while IFS= read -r wf; do
        [ -n "$wf" ] || continue
        printf '%s' "$record" | jq -e --arg c "$c" --arg f "$wf" 'any(.checks[]; .id == $c and ((.files // []) | index($f)))' > /dev/null && mine="$mine${mine:+, }$wf" && fixjob_approval "$wf"
      done <<< "$wait_files"
      if [ -n "$mine" ]; then
        vbw_out '%s reads %s, waiting for approval; vbw next asks, then vbw prove runs it\n' "$c" "$mine"
        continue
      fi
      cands+=("$c")
    done < <([ -n "$wait_files" ] || cmd_fix_finished_checks "$record")
    # The candidates' reuse, decided together: one pass for the fingerprints, one for the rule.
    if [ ${#cands[@]} -gt 0 ] && [ -n "$causes" ]; then
      todo=("${cands[@]}")
    elif [ ${#cands[@]} -gt 0 ]; then
      keys=$(printf '%s\0' "${cands[@]}" | jq -Rsc 'split("\u0000")[:-1] | map("check:" + .)')
      proofreuse_fps_need "$record" "$keys"
      proofreuse_unpack "$(proofreuse_judge "$keys" "$head" "")" "check:"
      wmap=$PU_WHY
      todo=(${PU_TODO[@]+"${PU_TODO[@]}"})
      rmap=$(printf '%s' "$PU_REUSE" | jq -c 'map_values(.at)')
    fi
  fi
  # A test command that failed as test files is re-run on its own, file by file,
  # through the approved single-file form, never as the whole test command. The
  # files are planned as a proof plans them (a file that did not pass runs, the
  # one reuse rule decides the rest), except for the proof's "nothing committed" cause.
  # shellcheck disable=SC2034 # TF_INDEX is read by testfiles_run and testfiles_command
  TF_PATHS=() TF_TODO=() TF_REUSE='{}' TF_WHY='{}' TF_INDEX='{"owned": [], "dups": [], "match": [], "map": {}}'
  # shellcheck disable=SC2034 # read by testfiles_plan
  PROVE_NAMES='[]' TODO_COMMANDS='[]' REUSE_COMMANDS='{}' WHY_COMMANDS='{}'
  if [ ${#ids[@]} -gt 0 ] && [ -z "$wait_files" ] && testfiles_on "$record"; then
    for id in "${ids[@]}"; do
      printf '%s' "$record" | jq -e --arg f "$id" 'any(.fixes[]; .id == $f and .command == "test")' > /dev/null && tfwant=1
    done
    if [ "$tfwant" = 1 ]; then
      if [ -n "$causes" ]; then testfiles_plan "$record" 1 fix; else testfiles_plan "$record" 0 fix; fi
    fi
  fi
  slots_release vbw:plan
  # What is about to run and why, before the first unit starts: vbw prove's opening
  # line, from the same function, over this round's plan (R305).
  if [ ${#ids[@]} -gt 0 ] && [ -z "$wait_files" ]; then
    # shellcheck disable=SC2034 # read by prove_plan_object
    TODO_CHECKS=(${todo[@]+"${todo[@]}"}) REUSE_CHECKS=$rmap WHY_CHECKS=$wmap REUSE_COMMANDS='{}' WHY_COMMANDS='{}' CHECK_HELD=''
    prove_plan_line "$record" "$causes"
  fi
  if [ ${#todo[@]} -gt 0 ] || [ ${#TF_TODO[@]} -gt 0 ]; then
    checks_approved "$record"
    at=$(vbw_now)
    off=false
    [ -z "$noreads" ] || off=true
    c=${#todo[@]}
    [ "$c" -ge ${#TF_TODO[@]} ] || c=${#TF_TODO[@]}
    prooftime_step planning
    slots_hold vbw:copies || true
    prooftime_mark
    proofcopy_create_slots "$(proofcopy_slots "$c")"
    prooftime_step copies
    slots_release vbw:copies
    fixjob_total "$((${#todo[@]} + ${#TF_TODO[@]}))"
    proofsteps_begin "$((${#todo[@]} + ${#TF_TODO[@]}))" "$({
      for c in ${todo[@]+"${todo[@]}"}; do printf 'check:%s\n' "$c"; done
      for c in ${TF_TODO[@]+"${TF_TODO[@]}"}; do printf 'file:%s\n' "$c"; done
    } | proofsteps_names)"
    prooftime_step copies
    # Each unit counts its own read tracking; the units' commands are no step.
    # The candidate checks and the test files are one pool: every shared unit first, the
    # alone ones after the last of them (R332).
    local CHECKS_PLAN='' fixunits='[]' fixres
    # shellcheck disable=SC2034 # TF_IDS is read by testfiles_results, in this scope
    local TF_UNITS TF_IDS
    if [ ${#todo[@]} -gt 0 ]; then
      checks_plan "$record" "${todo[@]}"
      fixunits=$(printf '%s' "$CHECKS_PLAN" | jq -c '.units')
    fi
    testfiles_units "$record"
    fixunits=$(jq -sc 'add' <(printf '%s' "$fixunits") <(printf '%s' "$TF_UNITS"))
    fixjob_limit "$(printf '%s' "$fixunits" | jq -r '[.[].timeout // 300] | max // 300')"
    # Told to stop (R334) it saves the runs that finished and judges nothing: the run goes on
    # in the background (checks_capture), so this shell answers TERM, INT and HUP while it waits.
    # shellcheck disable=SC2034 # read by checks_stop_run
    CHECKS_STOP_HOOK=fix_stopped CHECKS_STOP_WHAT="vbw fix done"
    checks_capture fixres checks_run_units "$fixunits"
    [ ${#todo[@]} -eq 0 ] || results=$(checks_plan_results "$fixres")
    [ ${#TF_TODO[@]} -eq 0 ] || tfres=$(testfiles_results "$fixres")
    prooftime_mark
    # A failure's complete output stays readable under vbw prove's names (R195).
    checks_keep "$results" '{}' "$tfres"
    prooftime_step saving
    proofcopy_release
    prooftime_step copies
    checks_end
    began=0
    proofsteps_units "$results" '{}' "$tfres"
    proofsteps_end
    results=$(printf '%s' "$results" | jq -c --argjson off "$off" "$PROVE_FLAT")
    tfres=$(printf '%s' "$tfres" | jq -c --argjson off "$off" "$PROVE_FLAT")
    prooftime_step saving
    slots_hold vbw:save || true
    prooftime_mark
    proofreuse_save "$record" "$results" '{}' "$head" "$at"
    [ "$tfres" = '{}' ] || testfiles_save "$record" "$tfres" "$head" "$at"
    checks_capture_end
    prooftime_step saving
    slots_release vbw:save
    tfbad=$(printf '%s' "$tfres" | jq -r '[to_entries[] | select(.value.status != "pass") | "\(.key) \(.value.status)"] | join(", ")')
  else
    prooftime_step planning
  fi
  [ "$began" -eq 0 ] || checks_end

  # The fixes are judged and the record written before anything prints, so the
  # report lines can carry the record's time; what the judging says is printed after them.
  # Each fix ends as it would alone. A failing check fails the named fixes whose
  # files serve it, or every named fix when it serves none of them.
  local closed=() failed human fixed='[]' humans='[]'
  for id in ${ids[@]+"${ids[@]}"}; do
    if [ -n "$tfbad" ] && printf '%s' "$record" | jq -e --arg f "$id" 'any(.fixes[]; .id == $f and .command == "test")' > /dev/null; then
      ebuf="$ebuf$(printf 'vbw: %s: these test files still do not pass: %s\n' "$id" "$tfbad")"$'\n'
      fixjob_open "$id" "$id: these test files still do not pass: $tfbad"
      # The kept list follows this round's re-check here too: a check that passes drops out.
      fix_broke_keep "$id" "$(printf '%s' "$results" | jq -c --slurpfile mine <(cmd_fix_checks "$record" "$id" | jq -R . | jq -sc 'map(select(length > 0))') --argjson all "$served" \
        '$mine[0] as $mine | [to_entries[] | select(.value.status != "pass" and (.key as $k | ($mine | index($k)) or (($all | index($k)) | not))) | .key]')"
      bad=1
      continue
    fi
    failed=$(printf '%s' "$results" | jq -r --slurpfile mine <(cmd_fix_checks "$record" "$id" | jq -R . | jq -sc 'map(select(length > 0))') --argjson all "$served" \
      '$mine[0] as $mine | [to_entries[] | select(.value.status != "pass" and (.key as $k | ($mine | index($k)) or (($all | index($k)) | not))) | "\(.key) \(.value.status)"] | join(", ")')
    if [ -n "$failed" ]; then
      fix_broke_keep "$id" "$(printf '%s' "$results" | jq -c --slurpfile mine <(cmd_fix_checks "$record" "$id" | jq -R . | jq -sc 'map(select(length > 0))') --argjson all "$served" \
        '$mine[0] as $mine | [to_entries[] | select(.value.status != "pass" and (.key as $k | ($mine | index($k)) or (($all | index($k)) | not))) | .key]')"
      ebuf="$ebuf$(printf 'vbw: %s broke finished work: these checks of finished requirements do not pass: %s\n' "$id" "$failed")"$'\n'
      fixjob_open "$id" "$id broke finished work: these checks of finished requirements do not pass: $failed"
      bad=1
      continue
    fi
    fix_broke_keep "$id" '[]'
    human=$(printf '%s' "$record" | jq -r --arg f "$id" '. as $r | [.fixes[] | select(.id == $f)][0] as $x
      | any($r.requirements[]; .id == $x.req and .proof == "human")')
    if [ "$human" = true ]; then
      humans=$(printf '%s' "$humans" | jq -c --arg f "$id" '. + [$f]')
    else
      fixed=$(printf '%s' "$fixed" | jq -c --arg f "$id" '. + [$f]')
    fi
    closed+=("$id")
  done
  # shellcheck disable=SC2034 # read by fixjob_finish
  FJ_CLOSED=$(printf '%s\n' ${closed[@]+"${closed[@]}"} | jq -R . | jq -sc 'map(select(length > 0))')
  [ ${#closed[@]} -eq 0 ] || record_update '. as $r | (.fixes[] | select(.id as $i | $fixed | index($i))).status = "fixed"
      | (.fixes[] | select(.id as $i | $humans | index($i))).status = "closed"
      | (.requirements[] | select(.id as $q | any($r.fixes[]; (.id as $i | $humans | index($i)) and .req == $q))).status = "open"' \
      --argjson fixed "$fixed" --argjson humans "$humans"
  # Judging the fixes and writing the record are the record step; the split is read
  # after it, so the wall covers every step but the units' own tracking (R202).
  prooftime_step record
  own_json=$(prooftime_total)
  if [ ${#closed[@]} -gt 0 ]; then
    proofsteps_fix_done "${#closed[@]}"
    for id in "${closed[@]}"; do
      if printf '%s' "$humans" | jq -e --arg f "$id" 'index($f)' > /dev/null; then
        obuf="$obuf$(printf '%s closed: its requirement goes back to the user for acceptance\n' "$id")"$'\n'
      else
        obuf="$obuf$(printf '%s fixed: vbw prove decides\n' "$id")"$'\n'
      fi
    done
  fi
  # What ran and what was reused, checks first and then test files, each in its
  # record's order, in the proof summary's wording; then both counts, after
  # every per-unit line as the proof summary prints them, every time (D304).
  local order
  order=$(printf '%s\n' ${cands[@]+"${cands[@]}"} | jq -R . | jq -sc 'map(select(length > 0))')
  cands_json=$order
  fix_unit_lines "$results" "$order" "$wmap" "$rmap"
  if [ ${#TF_PATHS[@]} -gt 0 ]; then order=$(printf '%s\n' "${TF_PATHS[@]}" | jq -R . | jq -sc 'map(select(length > 0))'); else order='[]'; fi
  tf_json=$order
  fix_unit_lines "$tfres" "$order" "$TF_WHY" "$(printf '%s' "$TF_REUSE" | jq -c 'map_values(.at)')"
  printf 'checks: %s ran, %s reused\n' "${#todo[@]}" "$(printf '%s' "$rmap" | jq 'length')"
  printf 'test files: %s ran, %s reused\n' "${#TF_TODO[@]}" "$(printf '%s' "$TF_REUSE" | jq 'length')"
  # The two report lines, from this round's results, reuse map and causes, then the
  # slowest units that ran (unittime.sh). All but the split grow with the project
  # (the reused results carry their read lists): by file.
  local units_json
  units_json=$(jq -n -c --argjson own "$own_json" --rawfile causes <(printf '%s' "$causes") --slurpfile o <(printf '%s' "$cands_json") --slurpfile t <(printf '%s' "$tf_json") \
    --slurpfile w <(printf '%s' "$wmap") --slurpfile r <(printf '%s' "$rmap") --slurpfile tw <(printf '%s' "$TF_WHY") --slurpfile tr <(printf '%s' "$TF_REUSE" | jq -c 'map_values(true)') \
    --slurpfile st <(printf '%s' "$results" | jq -c 'map_values({status, seconds})') --slurpfile tfst <(printf '%s' "$tfres" | jq -c 'map_values({status, seconds})') \
    '$o[0] as $order | $t[0] as $tfo | $w[0] as $why | $r[0] as $re | $tw[0] as $tfwhy | $tr[0] as $tfre
    | {own: $own, causes: ($causes | split("\n") | map(select(length > 0))),
      checks: ($order | map({key: ., value: (if $re[.] then {status: "pass", reused: true} else {status: ($st[0][.].status // "pass"), seconds: ($st[0][.].seconds // 0)} + (if $why[.] then {why: $why[.]} else {} end) end)}) | from_entries),
      test_files: ($tfo | map({key: ., value: (if $tfre[.] then {status: "pass", reused: true} else {status: ($tfst[0][.].status // "pass"), seconds: ($tfst[0][.].seconds // 0)} + (if $tfwhy[.] then {why: $tfwhy[.]} else {} end) end)}) | from_entries)}')
  # shellcheck source=unittime.sh
  . "$VBW_LIB/unittime.sh"
  printf '%s' "$units_json" | prooftime_lines
  printf '%s' "$units_json" | unittime_ran_line "$(printf '%s' "$record" | unittime_budget)"
  printf '%s' "$ebuf" >&2
  printf '%s' "$obuf"

  prooftime_end
  slots_say
  return "$bad"
}
