#!/usr/bin/env bash
# vbw check [--expect-red] [CHECK...]: run approved checks (all when none are
# given) and report; it writes to the record only an --expect-red run, kept in the
# evidence of the plans it concerns (R292). A Dev uses it red-first
# (--expect-red: every check must fail, or it proves nothing) and to see its
# own checks go green before it commits.

# shellcheck source=checks.sh
. "$VBW_LIB/checks.sh"
# shellcheck source=unittime.sh
. "$VBW_LIB/unittime.sh"
# shellcheck source=history.sh
. "$VBW_LIB/history.sh"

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

# cmd_check_main: vbw check --main (R324), the main session's own step between two build waves.
# It runs every main-session check of the waiting plans' requirements once, on the committed code,
# for the whole wave. All pass: each waiting plan is recorded done. One fails: its full output is
# kept, the plans stay waiting, and a fix of its requirement is opened (as a failing proof opens
# one) whose note names the check, the waiting plans and the kept output; exit 1.
cmd_check_main() {
  vbw_require_project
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
  # shellcheck disable=SC2086 # one word per check id
  results=$(checks_run_all "$record" $ids)
  checks_keep "$results" '{}' '{}'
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
    record_update '(.plans[] | select(.status == "waiting")) |= (.status = "done" | del(.note))'
    printf '%s done\n' "${plan_ids// /, }"
    slots_say
    return 0
  fi
  # A failing check opens a fix of its requirement, or counts a failed attempt of the fix a round
  # worked for it, exactly as a failing proof does.
  # shellcheck source=cmd-prove.sh
  . "$VBW_LIB/cmd-prove.sh"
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
  results=$(checks_run_all "$record" "$@")
  # A failure's complete output is kept (a pass removes nothing); --expect-red keeps no output.
  [ $red -eq 1 ] || checks_keep "$results" '{}' '{}' pass-leaves
  checks_end
  # --expect-red keeps the run in the evidence of the plans it concerns (R292).
  [ $red -eq 0 ] || [ "$results" = "{}" ] || red_keep "$record" "$results"
  [ "$results" != "{}" ] || vbw_die "no checks to run"
  check_report "$results" "$red"
  slots_say
  if [ $red -eq 1 ]; then
    printf '%s' "$results" | jq -e 'all(.[]; .status != "pass")' > /dev/null
  else
    printf '%s' "$results" | jq -e 'all(.[]; .status == "pass")' > /dev/null
  fi
}
