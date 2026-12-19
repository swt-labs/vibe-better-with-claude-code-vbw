#!/usr/bin/env bash
# vbw plan done|block|reset ID: a plan's outcome (docs/workflows.md). "done" is
# verified, not claimed: the plan has a commit carrying its VBW-Plan trailer (or
# all its files are committed in HEAD and a check of its requirements passes),
# none of its files has uncommitted changes, and the checks of every requirement
# it completes (no other open plan serves it) pass, except the checks it awaits
# (R250): another plan builds those, and its requirement stays unproven until they
# pass. "block" refuses a done plan.

# Every library is loaded by the function that runs its code (R372): a command that never calls it never opens it.

cmd_plan() {
  local sub="${1:-}" id="${2:-}" task="" why=""
  case "$sub" in
    done|reset) [ $# -eq 2 ] || vbw_usage_error "usage: vbw plan $sub ID" ;;
    block)
      if [ $# -eq 5 ] && [ "$3" = "--task" ]; then task="$4"; why="$5"
      elif [ $# -eq 3 ] && [ "$3" != "--task" ]; then why="$3"
      else vbw_usage_error "usage: vbw plan block ID [--task N] REASON"; fi
      [ -n "$why" ] || vbw_usage_error "usage: vbw plan block ID [--task N] REASON" ;;
    *) vbw_usage_error "usage: vbw plan done ID | block ID [--task N] REASON | reset ID" ;;
  esac
  vbw_require_project
  local record
  record=$(record_read)
  printf '%s' "$record" | jq -e --arg p "$id" 'any(.plans[]; .id == $p)' > /dev/null \
    || vbw_die "unknown plan $id"$'\n'"Next: name a plan the project has (vbw status lists them), then run vbw plan $sub again"
  case "$sub" in
    done)
      local files=() completes=() f dirty trailer=0
      # Never in silence (R348): every ending says its outcome. A refusal without a Next: line of
      # its own gets this tail, a step that fails or a run told to stop says so, and the plan is
      # unchanged until its status is written (below).
      VBW_DIE_TAIL="vbw: plan done of $id refused; $id is unchanged"$'\n'"Next: fix what is named above, then run vbw plan done $id again"
      VBW_STOP_NOTE="vbw plan done $id was stopped; $id is unchanged"$'\n'"Next: run vbw plan done $id again when it is still needed"
      VBW_EXIT_NOTE="vbw plan done $id ended before it finished (the step's own error is above); $id is unchanged"$'\n'"Next: fix what the step names, then run vbw plan done $id again"
      # One plan done of a plan at a time (R293): the first step, before any check or gate registration.
      # shellcheck source=plan-run.sh
      . "$VBW_LIB/plan-run.sh"
      plan_run_hold "$VBW_RUNTIME/plan-done.$id.pid" "another vbw plan done of $id" "vbw plan done $id" \
        "wait for it to finish, then run vbw plan done $id again only if it is still needed; never start a second one of the same plan"
      while IFS= read -r -d '' f; do files+=("$f"); done \
        < <(printf '%s' "$record" | jq -j --arg p "$id" '.plans[] | select(.id == $p) | .files[] | . + "\u0000"')
      dirty=$(vbw_dirty_files "${files[@]}")
      [ -z "$dirty" ] || vbw_die "$id has uncommitted changes in: $dirty"$'\n'"Next: commit them with vbw commit $id \"type(scope): ...\", then run vbw plan done $id again"
      # An add-only file (R323): every line the plan added is in HEAD, and what else differs from HEAD
      # is lines recorded for other building plans (anything else is named, file and line).
      local addfiles=() af
      while IFS= read -r -d '' af; do addfiles+=("$af"); done \
        < <(printf '%s' "$record" | jq -j --arg p "$id" '.plans[] | select(.id == $p) | (.adds // [])[] | . + "\u0000"')
      if [ ${#addfiles[@]} -gt 0 ]; then
        cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
        # shellcheck source=adds.sh
        . "$VBW_LIB/adds.sh"
        adds_lock
        for af in "${addfiles[@]}"; do
          adds_inspect "$af"
          adds_judge "$af"
          local mine
          mine=$(awk -F '\t' -v p="$id" '$2 == p { print $1; exit }' "$ADDS_DIR/own")
          [ -z "$mine" ] || vbw_die "$af: the line $(adds_line "$mine") of $id is not in HEAD yet
Next: commit it with vbw commit $id \"type(scope): ...\""
          adds_release
        done
        adds_unlock
      fi
      # shellcheck source=history.sh
      . "$VBW_LIB/history.sh"
      if plan_has_commit "$id" ${files[@]+"${files[@]}"}; then trailer=1; else
        # Work committed some other way (the approval commit, a plain commit):
        # every file must be tracked in HEAD of the repository that tracks it,
        # and a check must prove it below.
        [ ${#files[@]} -gt 0 ] || vbw_die "$id has no commit yet: commit its work with vbw commit $id \"type(scope): ...\""
        vbw_repos "${files[@]}"
        local i=0 r
        for f in "${files[@]}"; do
          r=${VBW_REPO_OF[$i]}
          i=$((i + 1))
          vbw_rel "$r" "$f"
          [ -n "$(git -C "$VBW_ROOT${r:+/$r}" ls-tree -r --name-only -z HEAD -- "$VBW_REL" 2> /dev/null | tr -d '\0')" ] \
            || vbw_die "$id has no commit yet: $f is not committed (commit it with vbw commit $id \"type(scope): ...\")"
        done
      fi
      # The checks of every requirement this plan completes (no other open
      # plan serves it) must pass now.
      while IFS= read -r f; do [ -n "$f" ] && completes+=("$f"); done < <(printf '%s' "$record" | jq -r --arg p "$id" '
        . as $r | (.plans[] | select(.id == $p)) as $pl
        | $pl.reqs[] as $q
        | select(all($r.plans[]; .id == $p or .status == "done" or .status == "waiting" or (any(.reqs[]; . == $q) | not)))
        | $r.checks[] | select(.req == $q and .main != true) | select(. as $c | ($pl.awaits // []) | index($c.id) | not) | .id')
      local own=()
      if [ "$trailer" -eq 0 ]; then
        # Without a trailer, the plan's own requirements need a passing check.
        while IFS= read -r f; do [ -n "$f" ] && own+=("$f"); done < <(printf '%s' "$record" | jq -r --arg p "$id" '
          . as $r | (.plans[] | select(.id == $p)) as $pl | $r.checks[] | select(.main != true and (.req as $q | $pl.reqs | any(. == $q))) | select(. as $c | ($pl.awaits // []) | index($c.id) | not) | .id')
        [ ${#own[@]} -gt 0 ] || vbw_die "$id has no commit with its trailer and no check of its requirements to prove its committed files"
      fi
      # The checks run as a proof runs them (R349): one whose command and read files are unchanged
      # since it last passed is reused, through the proof's one reuse rule (lib/proofreuse.sh), and
      # the results that ran are kept where vbw prove and vbw fix done look for them.
      local pd_pass pd_what pd_ids pd_seen=" " pd_ran=0 pd_reused=0 pd_say='' pd_keys pd_head pd_fail pd_c
      vbw_head_tree_into pd_head || pd_head=
      for pd_pass in own completes; do
        pd_ids=()
        if [ "$pd_pass" = own ]; then
          pd_what="$id is committed but its checks do not pass"
          for pd_c in ${own[@]+"${own[@]}"}; do pd_ids+=("$pd_c"); done
        else
          pd_what="$id completes requirements whose checks do not pass"
          for pd_c in ${completes[@]+"${completes[@]}"}; do
            case "$pd_seen" in *" $pd_c "*) ;; *) pd_ids+=("$pd_c") ;; esac
          done
        fi
        [ ${#pd_ids[@]} -gt 0 ] || continue
        # shellcheck source=checks.sh
        . "$VBW_LIB/checks.sh"
        # shellcheck source=proofcopy.sh
        . "$VBW_LIB/proofcopy.sh"
        # shellcheck source=proofscan.sh
        . "$VBW_LIB/proofscan.sh" # read before the cd below: PROOFSCAN_TYPED_PWD is the folder as the shell typed it
        # shellcheck source=proofreuse.sh
        . "$VBW_LIB/proofreuse.sh"
        # A stop during the checks says the plan is unchanged (checks_stop_run words it) and is its own outcome.
        # (Set after checks.sh loads: its load sets both empty.)
        # shellcheck disable=SC2034 # read by checks_stop_run
        CHECKS_STOP_HOOK=plan_done_stopped
        # shellcheck disable=SC2034
        CHECKS_STOP_WHAT="vbw plan done $id ($id is unchanged)"
        for pd_c in "${pd_ids[@]}"; do pd_seen="$pd_seen$pd_c "; done
        cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
        # shellcheck disable=SC2034 # read by proofreuse_judge
        PROOFREUSE_STORE=$(proofreuse_store_read)
        pd_keys=$(printf '%s\0' "${pd_ids[@]}" | jq -Rsc 'split("\u0000")[:-1] | map("check:" + .)')
        proofreuse_fps_need "$record" "$pd_keys"
        proofreuse_unpack "$(proofreuse_judge "$pd_keys" "$pd_head" "")" "check:"
        pd_reused=$((pd_reused + $(printf '%s' "$PU_REUSE" | jq 'length')))
        pd_say="$pd_say$(printf '%s' "$PU_REUSE" | jq -r 'to_entries[] | "  \(.key) reused (passed \(.value.at // "earlier"), its read files unchanged)"')"$'\n'
        if [ ${#PU_TODO[@]} -gt 0 ]; then
          pd_ran=$((pd_ran + ${#PU_TODO[@]}))
          plan_done_run "$record" "${PU_TODO[@]}"
          proofreuse_save "$record" "$PD_RESULTS" '{}' "$pd_head" "$(vbw_now)"
          checks_capture_end
          pd_fail=$(printf '%s' "$PD_RESULTS" | jq -r '[to_entries[] | select(.value.status != "pass") | "\(.key) \(.value.status)"] | join(", ")')
          [ -z "$pd_fail" ] || vbw_die "$pd_what: $pd_fail"
        fi
      done
      if [ $((pd_ran + pd_reused)) -gt 0 ]; then
        printf 'checks: %s ran, %s reused\n' "$pd_ran" "$pd_reused"
        printf '%s' "$pd_say" | sed '/^$/d'
      fi
      # A plan built in an open build run, at standard or deep, also waits for the
      # mutation check (R188): every rule it completes shown to be caught.
      local missing queued e
      # shellcheck source=mutate-queue.sh
      . "$VBW_LIB/mutate-queue.sh"
      queued=$(mutate_queue_entries "$id" | while IFS= read -r e; do jq -r .target "$e/meta.json"; done | paste -sd ' ' -)
      missing=$(printf '%s' "$record" | plan_missing_breaks "$id" "$queued")
      [ -z "$missing" ] || [ -z "$queued" ] || missing="$missing
Queued, not run yet: $queued: run them with vbw mutate $id --run"
      [ -z "$missing" ] || vbw_die "$id has behaviour no recorded break has shown to be caught:
$missing"
      # Breaks still queued are not needed any more, except those of a rule only a main-session check
      # tests: they wait for the main session's vbw check --main (R324).
      while IFS= read -r e; do
        [ -n "$e" ] || continue
        mutate_main_check "$record" "$(jq -r .check "$e/meta.json")" || rm -rf "$e"
      done < <(mutate_queue_entries "$id")
      rmdir "$(mutate_queue_dir "$id")" 2> /dev/null || true
      # Red first (R292): said, never refused; QA judges a check that never ran red first.
      local red_line
      # shellcheck source=cmd-check.sh
      . "$VBW_LIB/cmd-check.sh" # every path of plan done reads RED_FIRST_DEFS
      red_line=$(printf '%s' "$record" | jq -r "$RED_FIRST_DEFS"'def names: if length < 2 then join("") else (.[:-1] | join(", ")) + " and " + .[-1] end;
        . as $r | red_own($p) as $own
        | if ($own | length) == 0 then empty else
            [$own[] | select(. as $c | ($r | red_ran_first($c)) | not)] as $never
            | if ($never | length) > 0 then "Red first: \($never | names) never ran red before this plan'"'"'s first code commit; QA judges this"
              else "Red first: every check of this plan ran red before its first code commit (\($own | join(", ")))" end
          end' --arg p "$id")
      # A requirement with a check only the main session runs (R324): the plan is built, not done. It
      # waits, recorded "waiting", until the main session's vbw check --main passes those checks.
      local mainchecks
      mainchecks=$(printf '%s' "$record" | jq -r --arg p "$id" '. as $r | (.plans[] | select(.id == $p)) as $pl
        | [$r.checks[] | select(.main == true and (.req as $q | $pl.reqs | any(. == $q))) | .id] | join(", ")')
      if [ -n "$mainchecks" ]; then
        record_update '(.plans[] | select(.id == $p)) |= (.status = "waiting" | del(.note, .blocked_task))' --arg p "$id"
        plan_done_recorded "$id"
      else
        record_update '(.plans[] | select(.id == $p)) |= (.status = "done" | del(.note, .blocked_task))' --arg p "$id"
        plan_done_recorded "$id"
        # shellcheck source=steps.sh
        . "$VBW_LIB/steps.sh"
        step_plan_done
      fi
      # The plan's kept list of added lines goes (R323).
      if [ ${#addfiles[@]} -gt 0 ]; then adds_lock; adds_forget "$id"; adds_unlock; fi
      [ -z "$red_line" ] || printf '%s\n' "$red_line"
      vbw_guard_drop "$VBW_RUNTIME/plan-done.$id.pid"
      VBW_DIE_TAIL=""; VBW_STOP_NOTE=""; VBW_EXIT_NOTE=""
      if [ -n "$mainchecks" ]; then
        printf '%s built, waiting for the main-session checks %s (not done until they pass)\nNext: the main session runs vbw check --main\n' "$id" "$mainchecks"
      else
        printf '%s done\n' "$id"
      fi
      # shellcheck source=slots.sh
      . "$VBW_LIB/slots.sh"
      slots_say
      ;;
    block)
      printf '%s' "$record" | jq -e --arg p "$id" 'any(.plans[]; .id == $p and .status == "done") | not' > /dev/null \
        || vbw_die "$id is already done: a finished plan cannot be blocked (vbw plan reset $id first if it must be built again)"
      # --task N names a task of the plan's own list (1-based); no task records none.
      if [ -n "$task" ]; then
        local count
        count=$(printf '%s' "$record" | jq -r --arg p "$id" '.plans[] | select(.id == $p) | (.tasks // []) | length')
        case "$task" in
          ""|*[!0-9]*|0|0[0-9]*) vbw_die "$id has no task $task (it has $count tasks)" ;;
        esac
        [ "$task" -le "$count" ] || vbw_die "$id has no task $task (it has $count tasks)"
      else
        task=0
      fi
      # A blocked Dev raises the plan's phase one step, in the same update.
      record_update "$VBW_JQ_DEFS"'(.plans[] | select(.id == $p)) as $pl
        | (.plans[] | select(.id == $p)) |= (.status = "blocked" | .note = $why | del(.blocked_task) | if $task > 0 then .blocked_task = $task else . end)
        | escalate_phases([$pl.phase]; null; "Dev blocked \($p): \($why)"; $at)' \
        --arg p "$id" --arg why "$why" --argjson task "$task" --arg at "$(vbw_now)"
      printf '%s blocked: %s\n' "$id" "$why"
      ;;
    reset)
      # The plan's uncommitted added lines come out of its add-only files, other plans' stay, and its
      # kept list goes (R323).
      local rfiles=() rf
      while IFS= read -r -d '' rf; do rfiles+=("$rf"); done \
        < <(printf '%s' "$record" | jq -j --arg p "$id" '.plans[] | select(.id == $p) | (.adds // [])[] | . + "\u0000"')
      if [ ${#rfiles[@]} -gt 0 ]; then
        cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
        # shellcheck source=adds.sh
        . "$VBW_LIB/adds.sh"
        adds_lock
        for rf in "${rfiles[@]}"; do adds_reset "$id" "$rf"; done
        adds_forget "$id"
        adds_unlock
      fi
      record_update '(.plans[] | select(.id == $p)) |= (.status = "planned" | del(.note, .blocked_task))' --arg p "$id"
      printf '%s planned\n' "$id"
      ;;
  esac
}

# plan_done_run RECORD CHECK...: runs the checks the way vbw fix done runs them (clean copies,
# read lists collected, their failures' output kept) and sets PD_RESULTS: {check: result} in
# the form proofreuse_save takes. The stop is the caller's (CHECKS_STOP_HOOK); the caller
# saves, then ends the capture (checks_capture_end). Called directly, never in $(...).
plan_done_run() {
  local record="$1" noreads res
  shift
  # shellcheck source=checks.sh
  . "$VBW_LIB/checks.sh"
  # shellcheck source=reads.sh
  . "$VBW_LIB/reads.sh"
  # shellcheck source=proofcopy.sh
  . "$VBW_LIB/proofcopy.sh"
  # shellcheck source=proofreuse.sh
  . "$VBW_LIB/proofreuse.sh"
  checks_begin "$record"
  noreads=$(reads_probe "$VBW_RUNTIME" 2>&1) || true
  proofcopy_create_slots "$(proofcopy_slots $#)"
  checks_run_all_stoppable res "$record" "$@"
  proofcopy_release
  checks_keep "$res" '{}' '{}'
  checks_end
  PD_RESULTS=$(printf '%s' "$res" | jq -c --argjson off "$([ -n "$noreads" ] && echo true || echo false)" "$PROVE_FLAT")
}

# plan_done_stopped SIGNAL: a run of plan done told to stop during its checks has said so
# (checks_stop_run) and keeps what finished: the units that finished (CHECKS_PARTIAL) are saved
# to the proof's reuse store, as fix_stopped and prove_stopped do, so the next plan done or proof
# reuses them (R349). The plan stays as it was. It runs inside cmd_plan and plan_done_run, so
# their variables (record, noreads, pd_head) are its own; a stop before the checks ran saves nothing.
plan_done_stopped() {
  VBW_EXIT_NOTE=
  local part res off=false
  part=$(printf '%s' "$CHECKS_PARTIAL" | jq -c 'select(type == "object")' 2> /dev/null) || part=
  [ -n "$part" ] || return 0
  res=$(checks_plan_results "$part")
  checks_keep "$res" '{}' '{}'
  [ -z "${noreads:-}" ] || off=true
  res=$(printf '%s' "$res" | jq -c --argjson off "$off" "$PROVE_FLAT")
  proofreuse_save "$record" "$res" '{}' "${pd_head:-}" "$(vbw_now)"
}

# plan_done_recorded ID: the plan's status is written, so what a later failure says changes (R348).
# shellcheck disable=SC2034 # the three are read by vbw_die, the signal traps and the guard (core.sh)
plan_done_recorded() {
  VBW_DIE_TAIL="vbw: plan done of $1 stopped after its status was recorded; $1 is no longer unchanged"$'\n'"Next: see vbw status, and run vbw plan done $1 again if it still shows the plan unfinished"
  VBW_STOP_NOTE="vbw plan done $1 was stopped after its status was recorded"$'\n'"Next: see vbw status"
  VBW_EXIT_NOTE="vbw plan done $1 ended after its status was recorded (the step's own error is above)"$'\n'"Next: see vbw status, and run vbw plan done $1 again if it still shows the plan unfinished"
}

# plan_missing_breaks ID (record on stdin): the refusal lines for what the
# mutation check still lacks, empty when nothing is asked (a plan not building in
# a build run, an express or untiered phase, requirements without checks). It asks
# one red break per rule the plan owes (owed_rules, VBW_JQ_DEFS), at standard and
# deep alike (T174): a rule counts once any plan of its requirement has a red break
# of it or a --none entry for it. A task break is the Dev's own call, for a task
# whose behaviour no rule's check covers; plan done asks none. A rule only a main-session check
# tests (R324) is owed no builder's break: it is asked one queued break (ARG 2: the targets
# queued, space-separated) or a --none entry, which the main session's vbw check --main runs.
plan_missing_breaks() {
  jq -r --arg p "$1" --arg queued "${2:-}" "$VBW_JQ_DEFS"'
    . as $r | (.plans[] | select(.id == $p)) as $pl
    | ($queued | split(" ")) as $q
    | if ($r.lease.kind // "") != "build" or $pl.status != "building" then empty else
        [owed_rules($p)[] | . as $o
          | any($r.checks[]; .id == $o.check and .main == true) as $main
          | select([$r.plans[].mutations[]? | select((.result == "red" or has("none")) and .rule.req == $o.req and .rule.k == $o.n)] | length == 0)
          | select(($main | not) or (($q | index("\($o.req).\($o.n)")) == null))
          | "  \(.req).\(.n) \(.text)" + (if $main then " (only a main-session check tests it: queue one break of it with vbw mutate \($p) \(.req).\(.n) --queue WHAT FILE...; the main session runs it)" else "" end)] as $rules
        | if ($rules | length) == 0 then empty else
            (["Rules no recorded break has made a check fail:"] + $rules
              + ["Next: break what each rule promises in this plan'"'"'s code and run vbw mutate \($p) Rn.k \"what you broke\" FILE..., or vbw mutate \($p) Rn.k --none REASON when its check reads nothing the plans build"])
            | join("\n") end
      end'
}
