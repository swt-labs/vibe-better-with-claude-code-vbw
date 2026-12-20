#!/usr/bin/env bash
# vbw check [--expect-red] [CHECK...]: run approved checks (all when none are
# given) and report; it writes to the record only an --expect-red run, kept in the
# evidence of the plans it concerns (R292). A Dev uses it red-first
# (--expect-red: every check must fail, or it proves nothing) and to see its
# own checks go green before it commits.

# Every library is loaded by the function that runs its code (R372): a command that never calls it never opens it.

# RED_FIRST_DEFS (R292), on the record: red_own($p) is a plan's own checks (the checks of its
# live rules that name it or name no plan, every rule of a requirement it completes, else the
# checks of its requirements); red_ran_first($c) is true when a run of check $c came out red
# before the code commit of a plan that owns it (a plan's red_runs row with first true).
# vbw plan done reads these too.
RED_FIRST_DEFS='def red_own($p): . as $r | ([.plans[] | select(.id == $p)][0]) as $pl
  | if $pl == null then [] else
      [$pl.reqs[] as $q
        | select(any($r.checks[]; .req == $q))
        | (all($r.plans[]; .id == $p or .status == "done" or (any(.reqs[]; . == $q) | not))) as $completes
        | ([($r.requirements[] | select(.id == $q and .proof == "auto") | (.rules // [])[] | select(has("retired") | not))]) as $live
        | (if ($live | length) == 0 then [$r.checks[] | select(.req == $q) | .id]
           else [$live[] | select($completes or ((.plan // $p) == $p)) | .check] end)[]
        | select(. != null)] | unique end;
def red_ran_first($c): . as $r
  | [$r.plans[] | . as $pl | select(($r | red_own($pl.id)) | index($c)) | (.red_runs // [])[] | select(.first == true and .checks[$c] == "red")] | length > 0;
'

# red_keep RECORD RESULTS: keeps an --expect-red run in the evidence of each plan it concerns:
# the unfinished plans of the open build or fix run, or with no run open every unfinished
# plan, whose own checks it ran (red_runs: {at, head, checks, first}).
red_keep() {
  local record="$1" results="$2" ids id f files rows="{}" first head
  head=$(git -C "$VBW_ROOT" rev-parse HEAD 2> /dev/null) || return 0
  ids=$(printf '%s' "$record" | jq -r "$RED_FIRST_DEFS"'. as $r | ($r.lease.kind // "") as $k
    | [$r.plans[] | select(if $k == "build" or $k == "fix" then .status == "building" else (.status != "done" and .status != "blocked") end)
      | select(. as $pl | [($r | red_own($pl.id))[] | select(. as $c | $ARGS.named.ran | index($c))] | length > 0) | .id][]' \
    --argjson ran "$(printf '%s' "$results" | jq -c 'keys')")
  [ -n "$ids" ] || return 0
  # shellcheck source=history.sh
  . "$VBW_LIB/history.sh"
  for id in $ids; do
    files=()
    while IFS= read -r -d '' f; do files+=("$f"); done \
      < <(printf '%s' "$record" | jq -j --arg p "$id" '.plans[] | select(.id == $p) | .files[] | . + "\u0000"')
    if plan_has_commit "$id" ${files[@]+"${files[@]}"}; then first=false; else first=true; fi
    rows=$(printf '%s' "$rows" | jq -c --arg p "$id" --argjson f "$first" '. + {($p): $f}')
  done
  record_update "$RED_FIRST_DEFS"'. as $r | .plans |= map(. as $pl | if $firsts[.id] == null then . else
      .red_runs = ((.red_runs // []) + [{at: $at, head: $head, first: $firsts[.id],
        checks: ([($r | red_own($pl.id))[] | select(. as $c | $res[$c] != null) | {key: ., value: (if $res[.].status == "pass" then "green" else "red" end)}] | from_entries)}]) end)' \
    --argjson firsts "$rows" --argjson res "$(printf '%s' "$results" | jq -c 'map_values({status})')" --arg at "$(vbw_now)" --arg head "$head"
}

# check_report RESULTS RED: one line per result, as vbw check says them, and for a failure the
# place its full output was kept (a red-first run keeps none).
check_report() {
  # shellcheck source=unittime.sh
  . "$VBW_LIB/unittime.sh" # every path of check_report prints the units through UNITTIME_DEFS
  # shellcheck source=checks.sh
  . "$VBW_LIB/checks.sh"
  local results="$1" red="$2" key line status
  while IFS=$'\x1f' read -r key status line; do
    vbw_out '%s\n' "$line"
    if [ "$red" -eq 0 ] && { [ "$status" = fail ] || [ "$status" = timeout ]; } && [ -f "$VBW_ROOT/$(checks_kept check "$key")" ]; then
      vbw_out '  full output: %s\n' "$(checks_kept check "$key")"
    fi
  done < <(printf '%s' "$results" | jq -r --argjson red "$red" "$UNITTIME_DEFS"'to_entries[]
    | "\(.key)\u001f\(.value.status)\u001f" + (if $red == 1 then
        (if .value.status == "pass" then "\(.key) passed before building: it proves nothing"
         else "\(.key) red (\(.value.status)), as expected" end)
      else
        "\(.key) \(.value.status) \(.value.seconds | sec)s" + (if .value.status == "pass" then ""
          else ": " + (.value.tail | split("\n") | last // "") end)
      end)')
}

# check_main_keep RESULTS NOREADS: what vbw check --main keeps of the checks that ran: a
# failure's full output and each pass in the proof's reuse store, on the committed code (R324).
# Reads CHECK_OUT, so it runs before checks_end; $record is cmd_check_main's.
check_main_keep() {
  # shellcheck source=checks.sh
  . "$VBW_LIB/checks.sh"
  # shellcheck source=proofreuse.sh
  . "$VBW_LIB/proofreuse.sh"
  local res="$1" nr="$2" head
  checks_keep "$res" '{}' '{}'
  head=$(vbw_head_tree) || vbw_die "cannot fingerprint the committed code"
  proofreuse_save "$record" "$(printf '%s' "$res" | jq -c --argjson off "$([ -n "$nr" ] && echo true || echo false)" \
    "$PROVE_FLAT"' | with_entries(select(.value.status == "pass"))')" '{}' "$head" "$(vbw_now)"
}

# check_main_stopped SIGNAL: vbw check --main was told to stop (checks_stop_run) while its
# checks ran: the checks that finished are kept as a finished run keeps them. A check that
# was stopped has no result here, so it is neither passed nor failed. It runs inside
# cmd_check_main, so its variables are that command's own.
check_main_stopped() {
  local part
  part=$(printf '%s' "$CHECKS_PARTIAL" | jq -c 'select(type == "object")' 2> /dev/null) || part=
  [ -n "$part" ] || return 0
  check_main_keep "$part" "${noreads:-}"
}

# check_red_first_stopped SIGNAL: a red-first run was told to stop: it leaves no row, so the
# plan stays waiting and the run is made again.
check_red_first_stopped() { return 0; }

# check_stopped SIGNAL: vbw check was told to stop while its checks ran: the output of a
# check that failed before the stop is kept, and with --expect-red the finished checks stay
# in the evidence of the plans they concern. The stopped check has no result and no row.
# It runs inside cmd_check, so its variables are that command's own.
check_stopped() {
  local part
  part=$(printf '%s' "$CHECKS_PARTIAL" | jq -c 'select(type == "object")' 2> /dev/null) || part=
  [ -n "$part" ] && [ "$part" != '{}' ] || return 0
  check_save "$part"
}

# check_save RESULTS: vbw check's keeping of a run's results (cmd_check's red and record).
check_save() {
  # A failure's complete output is kept (a pass removes nothing); --expect-red keeps no output.
  [ "$red" -eq 1 ] || checks_keep "$1" '{}' '{}' pass-leaves
  # --expect-red keeps the run in the evidence of the plans it concerns (R292).
  [ "$red" -eq 0 ] || [ "$1" = "{}" ] || red_keep "$record" "$1"
}

# cmd_check_main: vbw check --main (R324), the main session's own step between two build waves.
# It runs every main-session check of the waiting plans' requirements once, on the committed code,
# for the whole wave. All pass: each waiting plan is recorded done. One fails: its full output is
# kept, the plans stay waiting, and a fix of its requirement is opened (as a failing proof opens
# one) whose note names the check, the waiting plans and the kept output; exit 1.
cmd_check_main() {
  vbw_require_project
  # shellcheck source=checks.sh
  . "$VBW_LIB/checks.sh"
  # shellcheck source=proofcopy.sh
  . "$VBW_LIB/proofcopy.sh"
  # shellcheck source=proofscan.sh
  . "$VBW_LIB/proofscan.sh" # read before the cd below: PROOFSCAN_TYPED_PWD is the folder as the shell typed it
  # shellcheck source=reads.sh
  . "$VBW_LIB/reads.sh"
  # shellcheck source=slots.sh
  . "$VBW_LIB/slots.sh"
  cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
  local record held plan_ids ids results
  record=$(record_read)
  held=$(printf '%s' "$record" | jq -r '.lease | select(. != null) | .run')
  [ -z "$held" ] || vbw_die "the run $held is open: the main session runs vbw check --main between the waves, with no run open
Next: let the run finish, or end it with vbw run end, then run vbw check --main"
  plan_ids=$(printf '%s' "$record" | jq -r '[.plans[] | select(.status == "waiting") | .id] | join(" ")')
  [ -n "$plan_ids" ] || vbw_die "no plan is waiting for main-session checks
Next: vbw next says what comes now"
  ids=$(printf '%s' "$record" | jq -r '[.plans[] | select(.status == "waiting") | .reqs[]] as $q
    | [.checks[] | select(.main == true and (.req as $r | $q | index($r) != null)) | .id] | join(" ")')
  [ -n "$ids" ] || vbw_die "the waiting plans ($plan_ids) have no main-session check left: the record is out of step
Next: vbw plan reset each of them, then build them again"
  checks_begin "$record"
  # The run records which files each check reads, so the proof's reuse can vouch for a pass
  # on the same code (R324): a passing result is kept where vbw prove reads it.
  local noreads
  noreads=$(reads_probe "$VBW_RUNTIME" 2>&1) || true
  proofcopy_create_slots 1
  # Told to stop (R334) it keeps what finished where it keeps it today (check_main_keep).
  # shellcheck disable=SC2034 # read by checks_stop_run
  CHECKS_STOP_HOOK=check_main_stopped CHECKS_STOP_WHAT="vbw check --main"
  # shellcheck disable=SC2086 # one word per check id
  checks_run_all_stoppable results "$record" $ids
  proofcopy_release
  local saved
  # shellcheck disable=SC2034 # the save prints nothing
  checks_capture saved check_main_keep "$results" "$noreads" || vbw_die "cannot keep the results"
  checks_capture_end
  checks_end
  # A failure that printed nothing still keeps a line saying so: the fix's note points at the file.
  local failed_id kept
  while IFS= read -r failed_id; do
    kept="$VBW_ROOT/$(checks_kept check "$failed_id")"
    [ -f "$kept" ] && [ ! -s "$kept" ] || continue
    printf '%s %s and printed nothing (exit %s)\n' "$failed_id" "$(printf '%s' "$results" | jq -r --arg c "$failed_id" '.[$c].status')" \
      "$(printf '%s' "$results" | jq -r --arg c "$failed_id" '.[$c].exit // "?"')" > "$kept"
  done < <(printf '%s' "$results" | jq -r 'to_entries[] | select(.value.status == "fail" or .value.status == "timeout") | .key')
  check_report "$results" 0
  if printf '%s' "$results" | jq -e 'all(.[]; .status == "pass")' > /dev/null; then
    # The checks pass: the trials of the rules only they test come next (R324), a plan at a time. A plan
    # with an uncaught rule stays waiting and is named; the others are done.
    local pl bad='' good=''
    for pl in $plan_ids; do
      if check_main_trials "$pl"; then good="$good $pl"; else bad="$bad $pl"; fi
    done
    if [ -n "$good" ]; then
      record_update '(.plans[] | select(.status == "waiting" and (.id as $i | $ok | index($i) != null))) |= (.status = "done" | del(.note))' \
        --argjson ok "$(printf '%s\n' $good | jq -R . | jq -sc .)"
      good=${good# }
      printf '%s done\n' "${good// /, }"
    fi
    slots_say
    if [ -n "$bad" ]; then
      bad=${bad# }
      vbw_out 'the plans stay waiting: %s\n' "${bad// /, }"
      return 1
    fi
    return 0
  fi
  # A failing check opens a fix of its requirement, or counts a failed attempt of the fix a round
  # worked for it, exactly as a failing proof does.
  # shellcheck source=cmd-prove.sh
  . "$VBW_LIB/cmd-prove.sh" # every path here reads VBW_FIX_CAP
  local at
  at=$(vbw_now)
  record_update "$VBW_JQ_DEFS"'. as $r
    | [$res | to_entries[] | select(.value.status != "pass") | .key] as $failed
    | ([$failed[] as $c | ($r.checks[] | select(.id == $c) | .req)] | unique) as $reqs
    | [$r.plans[] | select(.status == "waiting") | .id] as $plans
    | reduce $reqs[] as $q (.;
        ([$failed[] | select(. as $c | any($r.checks[]; .id == $c and .req == $q))]) as $cs
        | ("main-session check \($cs | join(", ")) failed for \($plans | join(", ")) (built, waiting for it); full output kept in \($cs | map(".vbw/runtime/output/\(.).log") | join(", ")). After the fix the main session reruns vbw check --main") as $note
        | ([.fixes | to_entries[] | select(.value.req == $q and (.value.source // "") != "qa" and (.value | has("restore") | not)
            and (.value.status | IN("open","fixed","escalated"))) | .key][0]) as $i
        | if $i == null then
            .fixes += [{id: next_fix_id, req: $q, attempts: 0, status: "open", note: $note}]
          elif .fixes[$i].status == "fixed" then
            .fixes[$i].attempts += 1 | .fixes[$i].note = $note
            | .fixes[$i].status = (if .fixes[$i].attempts >= $cap then "escalated" else "open" end)
            | .fixes[$i] as $fx
            | escalate_phases([.phases[] | select($fx.req != null and (.reqs | index($fx.req))) | .id]; null; "fix \($fx.id) needs a second round"; $at)
          else .fixes[$i].note = $note end)' \
    --argjson res "$(printf '%s' "$results" | jq -c 'map_values({status})')" --argjson cap "$VBW_FIX_CAP" --arg at "$at"
  vbw_out 'the plans stay waiting: %s\n' "${plan_ids// /, }"
  slots_say
  return 1
}

# check_main_red_first PLAN: the red-first run of each main-session check of a rule PLAN owns, run by
# the main session because no agent may (R324): the check on the code before the plan (the plan's own
# files as the parent of its first commit had them, in a clean copy of HEAD), recorded in the plan's
# red_runs with first true, as vbw check --expect-red records a builder's. A check with such a row
# already, a plan without a commit of its own and a plan that changed none of its files are left as
# they are, and said.
check_main_red_first() {
  local plan="$1" record checks c first parent f paths=() changed=() copy res mark head HISTORY_ARGS=()
  record=$(record_read)
  checks=$(printf '%s' "$record" | jq -r --arg p "$plan" "$VBW_JQ_DEFS"'. as $r | [own_rules($p)[] | .check as $c
    | select(any($r.checks[]; .id == $c and .main == true) and (any(([$r.plans[] | select(.id == $p)][0].red_runs // [])[]; .first == true and .checks[$c] != null) | not)) | .check] | unique[]')
  [ -n "$checks" ] || return 0
  # shellcheck source=history.sh
  . "$VBW_LIB/history.sh"
  history_args
  first=$(git -C "$VBW_ROOT" log --reverse --format=%H --grep="^VBW-Plan: ${plan//./[.]}\$" "${HISTORY_ARGS[@]}" 2> /dev/null | head -n 1)
  parent=''
  [ -z "$first" ] || parent=$(git -C "$VBW_ROOT" rev-parse -q --verify "$first^" 2> /dev/null) || parent=''
  if [ -z "$parent" ]; then
    vbw_out '%s has no commit of its own with code before it: no red-first run of %s\n' "$plan" "$(printf '%s' "$checks" | paste -sd ' ' - | sed 's/ /, /g')"
    return 0
  fi
  while IFS= read -r -d '' f; do
    case "$f" in "*") f=. ;; esac
    paths+=("$f")
  done < <(printf '%s' "$record" | jq -j --arg p "$plan" '.plans[] | select(.id == $p) | .files[] | . + "\u0000"')
  while IFS= read -r -d '' f; do changed+=("$f"); done < <(git -C "$VBW_ROOT" diff -z --name-only "$parent" HEAD -- "${paths[@]}")
  if [ ${#changed[@]} -eq 0 ]; then
    vbw_out '%s changed none of its files since %s: no red-first run\n' "$plan" "${parent:0:8}"
    return 0
  fi
  head=$parent
  # shellcheck source=checks.sh
  . "$VBW_LIB/checks.sh"
  # shellcheck source=proofcopy.sh
  . "$VBW_LIB/proofcopy.sh"
  # shellcheck source=cmd-mutate.sh
  . "$VBW_LIB/cmd-mutate.sh"
  checks_begin "$record"
  proofcopy_create_slots 1
  copy=${PROOF_COPIES[0]}
  for f in "${changed[@]}"; do
    # shellcheck disable=SC2115 # $copy is a made proof copy
    rm -rf "$copy/$f"
    if git -C "$VBW_ROOT" cat-file -e "$parent:$f" 2> /dev/null; then
      mkdir -p "$copy/$(dirname "$f")"
      git -C "$VBW_ROOT" archive "$parent" -- "$f" | tar -x -C "$copy" || vbw_die "cannot put $f as it was before $plan in the proof copy"
    fi
  done
  vbw_stamp_newer "$copy" "${changed[@]}"
  # A red-first run stopped records no row for the stopped check (R334).
  # shellcheck disable=SC2034 # read by checks_stop_run
  CHECKS_STOP_HOOK=check_red_first_stopped CHECKS_STOP_WHAT="vbw check --main"
  for c in $checks; do
    checks_run_all_stoppable res "$record" "$c"
    mark=red
    printf '%s' "$res" | jq -e --arg c "$c" '.[$c].status == "pass"' > /dev/null && mark=green
    record_update '(.plans[] | select(.id == $p)).red_runs = (((.plans[] | select(.id == $p)).red_runs // []) + [{at: $at, head: $h, first: true, checks: {($c): $m}}])' \
      --arg p "$plan" --arg at "$(vbw_now)" --arg h "$head" --arg c "$c" --arg m "$mark"
    if [ "$mark" = red ]; then
      vbw_out '%s red before %s'"'"'s code (%s), as expected\n' "$c" "$plan" "${parent:0:8}"
    else
      vbw_out '%s passed before %s'"'"'s code (%s): it proves nothing\n' "$c" "$plan" "${parent:0:8}"
    fi
  done
  checks_capture_end
  mutate_clean "$copy" "${changed[@]}"
  proofcopy_release
  checks_end
}

# check_main_requeue PLAN: a queued break of a main-session check's rule stays valid when other
# plans of the wave committed code after it was queued: the build runs plans in parallel in one
# tree, and the builder has finished by the time the main session runs the break. The break
# replaces only the files it names, so while those files are the same committed bytes at HEAD as
# at the commit it was queued at, its entry is moved to the current commit and tree, and the
# break runs on the current code with those files broken. A break whose files changed stays as
# it was, and the queue run drops it as stale.
check_main_requeue() {
  # shellcheck source=mutate-queue.sh
  . "$VBW_LIB/mutate-queue.sh"
  local plan="$1" e head tree rec f same tmp
  head=$(git -C "$VBW_ROOT" rev-parse HEAD 2> /dev/null) || return 0
  tree=$(vbw_head_tree) || return 0
  rec=$(record_read)
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    mutate_main_check "$rec" "$(jq -r .check "$e/meta.json")" || continue
    jq -e --arg t "$tree" --arg h "$head" 'has("head") and (if has("tree") then .tree != $t else .head != $h end)' "$e/meta.json" > /dev/null || continue
    same=1
    local old files=()
    old=$(jq -r .head "$e/meta.json")
    git -C "$VBW_ROOT" cat-file -e "$old^{commit}" 2> /dev/null || continue
    while IFS= read -r -d '' f; do files+=("$f"); done < <(jq -j '.broke[] + "\u0000"' "$e/meta.json")
    [ ${#files[@]} -gt 0 ] || continue
    git -C "$VBW_ROOT" diff --quiet "$old" "$head" -- "${files[@]}" 2> /dev/null || same=0
    [ "$same" = 1 ] || continue
    tmp="$e/meta.json.new"
    jq -c --arg t "$tree" --arg h "$head" '.head = $h | .tree = $t' "$e/meta.json" > "$tmp" && mv "$tmp" "$e/meta.json"
  done < <(mutate_queue_entries "$plan")
}

# check_main_trials PLAN: the trials of the rules only a main-session check tests, for a waiting plan
# whose main-session checks passed: the red-first run (check_main_red_first), then every queued break
# of the plan, run and recorded as vbw mutate PLAN --run records a builder's. Returns 1 naming each
# rule no recorded break has made a check fail, as plan done names one.
check_main_trials() {
  local plan="$1" unc
  # shellcheck source=mutate-queue.sh
  . "$VBW_LIB/mutate-queue.sh"
  check_main_red_first "$plan"
  if [ -n "$(mutate_queue_entries "$plan")" ]; then
    check_main_requeue "$plan"
    # shellcheck source=cmd-mutate.sh
    . "$VBW_LIB/cmd-mutate.sh"
    mutate_queue_run "$plan" || true
  fi
  unc=$(record_read | jq -r --arg p "$plan" "$VBW_JQ_DEFS"'. as $r | [owed_rules($p)[] | . as $o
    | select(any($r.checks[]; .id == $o.check and .main == true))
    | select([$r.plans[].mutations[]? | select((.result == "red" or has("none")) and .rule.req == $o.req and .rule.k == $o.n)] | length == 0)
    | "  \(.req).\(.n) \(.text)"][]')
  [ -z "$unc" ] && return 0
  vbw_out '%s has rules no recorded break has made a check fail:\n%s\nNext: vbw plan reset %s, then build it again with a break of each rule queued (vbw mutate %s Rn.k --queue WHAT FILE...) that its check catches\n' "$plan" "$unc" "$plan" "$plan"
  return 1
}

cmd_check() {
  local red=0
  if [ "${1:-}" = "--main" ]; then
    [ $# -eq 1 ] || vbw_usage_error "usage: vbw check [--expect-red | --main] [CHECK...]"
    cmd_check_main
    return $?
  fi
  if [ "${1:-}" = "--expect-red" ]; then
    red=1
    shift
  fi
  vbw_require_project
  cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
  local record results skipped='' sk ids=()
  # shellcheck source=checks.sh
  . "$VBW_LIB/checks.sh"
  # shellcheck source=slots.sh
  . "$VBW_LIB/slots.sh"
  record=$(record_read)
  # Under a run lease (a builder's) a main-session check never runs: it is left to the main
  # session, and an --expect-red run never records it red (R324).
  if printf '%s' "$record" | jq -e '.lease != null' > /dev/null; then
    skipped=$(printf '%s' "$record" | jq -r --argjson n "$#" --rawfile given <(printf '%s\0' "$@") '(if $n == 0 then [] else $given | split("\u0000")[:-1] end) as $g
      | .checks[] | select(.main == true and (($g | length) == 0 or (.id as $i | $g | index($i) != null))) | .id')
    for sk in $skipped; do vbw_out '%s is left to the main session (it runs vbw check --main between the waves)\n' "$sk"; done
    if [ -n "$skipped" ]; then
      if [ $# -eq 0 ]; then
        while IFS= read -r sk; do [ -n "$sk" ] && ids+=("$sk"); done < <(printf '%s' "$record" | jq -r '.checks[] | select(.main != true) | .id')
      else
        # Given ids the record does not know still reach checks_run_all, which names them.
        for sk in "$@"; do
          case " $(printf '%s' "$skipped" | tr '\n' ' ') " in *" $sk "*) ;; *) ids+=("$sk") ;; esac
        done
      fi
      [ ${#ids[@]} -gt 0 ] || { slots_say; return 0; }
      set -- "${ids[@]}"
    fi
  fi
  checks_begin "$record"
  # Told to stop (R334) it keeps what finished: the checks run in the background, so this
  # shell answers TERM, INT and HUP while it waits.
  # shellcheck disable=SC2034 # read by checks_stop_run
  CHECKS_STOP_HOOK=check_stopped CHECKS_STOP_WHAT="vbw check"
  checks_run_all_stoppable results "$record" "$@"
  # shellcheck disable=SC2034 # the save prints nothing
  local saved
  checks_capture saved check_save "$results" || vbw_die "cannot keep the results"
  checks_capture_end
  checks_end
  [ "$results" != "{}" ] || vbw_die "no checks to run"
  check_report "$results" "$red"
  slots_say
  if [ $red -eq 1 ]; then
    printf '%s' "$results" | jq -e 'all(.[]; .status != "pass")' > /dev/null
  else
    printf '%s' "$results" | jq -e 'all(.[]; .status == "pass")' > /dev/null
  fi
}
