#!/usr/bin/env bash
# vbw prove: run exactly what the user approved and record the evidence
# (docs/proof.md). Nothing unapproved ever executes.

# Every library is loaded by the function that runs its code (R372): a command that never calls it never opens it.

VBW_FIX_CAP=3

cmd_prove() {
  local full=0
  case $# in
    0) ;;
    1) [ "$1" = --full ] || vbw_usage_error "usage: vbw prove [--full]"; full=1 ;;
    *) vbw_usage_error "usage: vbw prove [--full]" ;;
  esac
  vbw_require_project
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
  # shellcheck source=prooftime.sh
  . "$VBW_LIB/prooftime.sh"
  # shellcheck source=slots.sh
  . "$VBW_LIB/slots.sh"
  # shellcheck source=reads.sh
  . "$VBW_LIB/reads.sh"
  # shellcheck source=history.sh
  . "$VBW_LIB/history.sh"
  # shellcheck source=qa-inputs.sh
  . "$VBW_LIB/qa-inputs.sh"
  # shellcheck source=cmd-next.sh
  . "$VBW_LIB/cmd-next.sh"
  # shellcheck source=delivered.sh
  . "$VBW_LIB/delivered.sh"
  # shellcheck disable=SC2034 # PROOFCOPY_FRESH is read by proofcopy_create_slots (proofcopy.sh sets it empty when it loads)
  [ "$full" = 0 ] || PROOFCOPY_FRESH=1
  cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
  local cur causes record checks commands scope undone deviations tree head ev at evf curf noreads mark="" n files='{}' tfs='{}' tfsum alln=0 fp own proof awaited left build_notes=''
  # This session's Stop hook waits while the mark names a live process (R98).
  if [ -n "$(vbw_session)" ]; then
    mark="$VBW_RUNTIME/proving.$(vbw_session)"
    printf '%s\n' "$$" > "$mark" && vbw_guard_add file "$mark"
  fi
  VBW_DIE_HOOK=proofcopy_warn_stale
  prooftime_begin
  record_warm
  record=$(record_read) || return $?
  # QA's listing of the commit is read once, here in this shell, before the fingerprints below ask for it from a command substitution (R326).
  qa_tree_prime_record "$record"
  # QA's current fingerprints first: when they cannot be worked out nothing below runs or is recorded (R350).
  cur=$(qa_combined "$record") || return $?
  checks_begin "$record" strict
  checks_timer
  # A check another plan builds waits, unrun, until that plan is built (R250).
  awaited=$(prove_awaited "$record") || return $?
  [ -z "$awaited" ] || CHECK_HELD="${CHECK_HELD:+$CHECK_HELD$'\n'}$awaited"
  # The file-system test first: where reads cannot be recorded nothing is reused.
  [ -d "$VBW_RUNTIME" ] || mkdir -p "$VBW_RUNTIME" || vbw_die "cannot create $VBW_RUNTIME"
  # The folder the values handed to jq as files go in, made here once for the whole command (vbw_arg).
  vbw_arg init ''
  proofsteps_clean
  reads_probe_once "$VBW_RUNTIME"
  noreads=$READS_PROBE_MSG
  # VBW's own steps tile the command up to its record step (R202): the reading,
  # the contract and the probe so far are planning; a wait for a slot is not.
  prooftime_step planning
  slots_hold vbw:plan || true
  prooftime_mark
  # The committed code, the project's files and QA's listing of the commit and the record's own history are read once, here in this shell:
  # every step below that asks again (each in a command substitution) answers from them (R326).
  vbw_head_tree_into head 2> /dev/null || head=
  vbw_code_tree_into tree 2> /dev/null || tree=
  history_args
  proofreuse_plan "$record" "$full"
  # Any cause (R168) runs every check, test file and command, and the summary names it.
  vbw_head_tree_into head 2> /dev/null || head=
  causes=$(proofcauses_find "$record" "$full" "$head") || return $?
  if [ -n "$causes" ]; then alln=1; fi
  # With an approved single-file form the test files run in place of the test command.
  testfiles_plan "$record" "$alln"
  if [ -n "$causes" ]; then prove_plan_all "$record"; fi
  # A clone with no recorded run has nothing to compare with: no line gives a reason of its own.
  if printf '%s' "$PROOFREUSE_STORE" | jq -e '(.runs | length) == 0' > /dev/null; then WHY_CHECKS='{}' WHY_COMMANDS='{}'; fi
  # Inside an agent's run (a run lease) a main-session check never runs (R324): it is held,
  # reported as left to the main session and recorded not run. An earlier result on the
  # current code that the reuse vouches for still stands.
  left=$(prove_left "$record") || return $?
  [ -z "$left" ] || CHECK_HELD="${CHECK_HELD:+$CHECK_HELD$'\n'}$left"
  slots_release vbw:plan
  at=$(vbw_now) || return $?
  vbw_head_tree_into head || vbw_die "cannot fingerprint the committed code"
  prooftime_step planning
  # What is about to run and why, before the first unit starts (R202).
  prove_plan_line "$record" "$causes"
  checks='{}' commands='{}'
  if [ ${#TODO_CHECKS[@]} -gt 0 ] || [ "$TODO_COMMANDS" != '[]' ] || [ ${#TF_TODO[@]} -gt 0 ]; then
    n=${#TODO_CHECKS[@]}
    [ "$n" -ge ${#TF_TODO[@]} ] || n=${#TF_TODO[@]}
    [ "$n" -gt 0 ] || n=1
    slots_hold vbw:copies || true
    prooftime_mark
    proofcopy_create_slots "$(proofcopy_slots "$n")"
    prooftime_step copies
    slots_release vbw:copies
    proofsteps_begin "$(prove_units "$record")" "$(prove_unit_names "$record")"
    proofcopy_verify "$CHECK_HASH" "$record"
    prooftime_step copies
    # Checks and commands run in clean copies; evidence and the record stay here.
    # Each unit counts its own read tracking; the units' commands are no step.
    # A proof told to stop (R325) saves what finished: the runs go on in the background
    # (checks_capture), so this shell can answer TERM, INT and HUP while it waits.
    # shellcheck disable=SC2034 # read by checks_stop_run
    CHECKS_STOP_HOOK=prove_stopped CHECKS_STOP_WHAT="the proof"
    # The checks, the test files and the commands are one pool: every shared unit first, as
    # wide as the slot limit allows, the alone ones after the last of them (R332).
    local pool
    checks_capture pool prove_pool "$record"
    prove_split "$pool"
    prooftime_mark
    proofsteps_units "$checks" "$commands" "$files"
    checks_keep "$checks" "$commands" "$files"
    prooftime_step saving
    proofcopy_release
    prooftime_step copies
  fi
  prooftime_step saving
  slots_hold vbw:save || true
  prooftime_mark
  # After a run that can be stopped (R325) the save is one too: a stop waits for its end.
  # shellcheck disable=SC2034 # the save prints nothing
  local saved
  if [ -n "$VBW_TRAPS_HELD" ]; then checks_capture saved prove_save; else prove_save; fi
  prooftime_step saving
  slots_release vbw:save
  checks_capture_end
  checks_end
  checks=$(prove_stamp "$record" check "$checks" "$at" "$WHY_CHECKS") || return $?
  # Nothing awaited and nothing left to the main session: no check to mark, no pass over the results (R326).
  if [ -n "$awaited" ]; then
    vbw_arg awaited "$awaited"$'\n'
    checks=$(printf '%s' "$checks" | jq -c --rawfile a "$VBW_ARGDIR/awaited" '($a | split("\n")) as $ids
    | with_entries(if .value.status == "waiting" and (.key | IN($ids[])) then .value += {status: "skipped", awaiting: true, tail: "not run: it awaits the plan that builds it"} else . end)') || return $?
  fi
  if [ -n "$left" ]; then
    vbw_arg left "$left"$'\n'
    checks=$(printf '%s' "$checks" | jq -c --rawfile l "$VBW_ARGDIR/left" '($l | split("\n")) as $ids
    | with_entries(if .value.status == "waiting" and (.key | IN($ids[])) then .value += {status: "skipped", left: true, tail: "left to the main session: it runs vbw check --main between the waves, and vbw prove outside a run"} else . end)') || return $?
  fi
  commands=$(prove_stamp "$record" command "$commands" "$at" "$WHY_COMMANDS") || return $?
  # Where VBW could not tell which units used a kept build, a read list says so: one line (R366).
  prove_build_notes "$checks" "$commands" "$files"
  # A reused pass ended as the check expects: its exit status is the expected one.
  vbw_arg record "$record"
  checks=$(proofreuse_join "$(printf '%s' "$record" | jq -c '[.checks[].id]')" "$REUSE_CHECKS" "$checks" \
    | jq -c --slurpfile r "$VBW_ARGDIR/record" 'to_entries | map(.key as $id | .value |= (del(.reads, .kernel_reads, .dirs, .git)
        | if .reused and .status == "pass" then .exit = ($r[0].checks[] | select(.id == $id) | .exit // 0) else . end)) | from_entries') || return $?
  # A check judged with the approved content of an added-to file (R269), run now or reused,
  # says which content it judged and how many added lines wait for approval.
  if [ -n "${CHECK_JUDGED:-}" ]; then
    vbw_arg judged "$CHECK_JUDGED"
    checks=$(printf '%s' "$checks" | jq -c --slurpfile j "$VBW_ARGDIR/judged" '
    with_entries(if $j[0][.key] != null and (.value.status | IN("waiting", "skipped") | not)
      then .value += {judged: ($j[0][.key] | map_values(.sha)), added_lines: ([$j[0][.key][].n] | add)} else . end)') || return $?
  fi
  commands=$(proofreuse_join "$PROVE_NAMES" "$REUSE_COMMANDS" "$commands" \
    | jq -c 'map_values(del(.reads, .kernel_reads, .dirs, .git) | if .reused and .status == "pass" then .exit = 0 else . end)') || return $?
  if testfiles_on "$record"; then
    tfs=$(testfiles_finish "$record" "$files" "$at") || return $?
    tfsum=$(testfiles_command "$record" "$tfs") || return $?
    commands=$(printf '%s' "$commands" | jq -c --argjson t "$tfsum" '. + {test: $t}') || return $?
  fi
  prooftime_step record
  scope=$(prove_scope "$record") || return $?
  if [ "$scope" = '{"scope":[],"undone":[]}' ]; then
    undone='[]'
    scope='[]'
  else
    undone=$(printf '%s' "$scope" | jq -c '.undone') || return $?
    scope=$(printf '%s' "$scope" | jq -c '.scope') || return $?
  fi
  # The files the plans delivered that HEAD no longer holds as VBW left them: QA's to judge.
  deviations=$(delivered_deviations "$record") || return $?
  vbw_code_tree_into tree || vbw_die "cannot fingerprint the project files"
  # The scope check, the delivered files and the working folder's tree are planning, as the committed code's is.
  prooftime_step planning
  # tree: the working folder (QA freshness, R12); head: the committed code the
  # checks ran on, so committing unproved edits later makes the proof stale.
  # full: nothing reused, no quick stand-in, every full command ran (R111).
  # The causes grow with a commit (one per unseen file): through a file, never as an argument.
  vbw_arg ev_checks "$checks"
  vbw_arg ev_commands "$commands"
  vbw_arg ev_scope "$scope"
  vbw_arg ev_undone "$undone"
  vbw_arg ev_tfs "$tfs"
  vbw_arg ev_deviations "$deviations"
  vbw_arg ev_causes "$causes"
  ev=$(jq -n --arg at "$at" --arg h "$CHECK_HASH" --argjson standin "$QUICK_STANDIN" --arg tree "$tree" --arg head "$head" \
    --slurpfile cf "$VBW_ARGDIR/ev_checks" --slurpfile mf "$VBW_ARGDIR/ev_commands" --slurpfile sf "$VBW_ARGDIR/ev_scope" --slurpfile uf "$VBW_ARGDIR/ev_undone" --slurpfile tf "$VBW_ARGDIR/ev_tfs" \
    --slurpfile df "$VBW_ARGDIR/ev_deviations" --rawfile causes "$VBW_ARGDIR/ev_causes" \
    '$cf[0] as $c | $mf[0] as $m | $sf[0] as $s | $uf[0] as $u | $tf[0] as $t | {at: $at, contract: $h, tree: $tree, head: $head, checks: $c, commands: $m, test_files: $t, scope: $s, undone: $u, deviations: $df[0],
      causes: ($causes | split("\n") | map(select(length > 0))),
      full: (($standin | not) and all($c[]; (.reused // false) | not) and all($m[]; (.reused // false) | not) and all($t[]; (.reused // false) | not)
             and all($m | to_entries[] | select(.key != "quick"); .value.status != "skipped")),
      passed: (all($c[]; .status == "pass") and all($m[]; .status == "pass" or .status == "skipped") and all($t[]; .status == "pass") and ($s | length) == 0)}') || return $?
  vbw_scratch_json evf "$ev"
  vbw_scratch_json curf "$cur"
  # The evidence alone is judged before the record write (R335): a refusal names the failing part,
  # keeps the evidence for diagnosis (a long run is not lost in silence) and writes nothing.
  local bad
  bad=$(jq -c --slurpfile interview "$VBW_LIB/interview.json" -f "$VBW_LIB/record.jq" --argjson evidence_only true "$evf" 2> /dev/null | jq -r '.[0] // empty' 2> /dev/null) || bad=
  if [ -n "$bad" ]; then
    cp "$evf" "$VBW_RUNTIME/evidence.refused.json" 2> /dev/null || true
    vbw_die "refused: $bad"$'\n'"The proof's evidence is kept in .vbw/runtime/evidence.refused.json and nothing was written to the record"$'\n'"Next: report it with that file; the next proof whose evidence is accepted removes it"
  fi
  rm -f "$VBW_RUNTIME/evidence.refused.json"
  RECORD_DEFER=1 record_update "$VBW_JQ_DEFS$(cat "$VBW_LIB/prove.jq")" --slurpfile ev "$evf" --argjson cap "$VBW_FIX_CAP" --slurpfile cur "$curf" --arg at "$at"
  # The record as this proof leaves it, without the evidence or the schema (D296): the
  # next prove's "nothing committed" cause fires only while this fingerprint still holds
  # (R175, R103). It is taken with this proof's costs line in, as the write below leaves
  # the record, so that write never breaks it. The write of own can raise the schema (copy_slots).
  prooftime_step record
  # The split, its wall time read after the record step: the wall covers every step but
  # the units' own tracking; the write of the split, the commit and the summary follow it.
  own=$(prooftime_total) || return $?
  # The proof's wall time and its wait join costs.proofs in this same write (R371).
  proof=$(prooftime_proof) || return $?
  local sid costs
  sid=$(vbw_session) || return $?
  costs='if (.milestone | type) == "object" and (.milestone.id // null) != null
      then .costs.proofs = ((.costs.proofs // []) + [{milestone: .milestone.id, session: ($sid | if . == "" then null else . end)} + $proof | {milestone, session, started, ended, wait}])
      else . end'
  fp=$(jq -c --arg sid "$sid" --argjson proof "$proof" "$costs" "$VBW_RECORD" | proofreuse_record_fp) || return $?
  record_update ".evidence.record = \$fp | .evidence.own = \$own | $costs" --arg fp "$fp" --argjson own "$own" --argjson proof "$proof" --arg sid "$sid"
  vbw_guard_drop "$evf"
  vbw_guard_drop "$curf"
  # The evidence is part of the plan of record: commit it, so a proof never
  # leaves VBW's own file modified in the user's working tree.
  record_commit "chore(vbw): proof $(jq -r 'if .evidence.passed then "passed" else "not passed" end' "$VBW_RECORD")"
  proofsteps_end
  prooftime_end
  # shellcheck disable=SC2034
  VBW_DIE_HOOK=; proofcopy_warn_stale
  [ -z "$mark" ] || vbw_guard_drop "$mark"
  local rc=0
  [ -z "$build_notes" ] || vbw_out '%s' "$build_notes"
  prove_summary "$causes" || rc=$?
  slots_say
  [ -n "$CHECKS_NICE" ] || printf 'nice was not found: units ran at normal priority\n' >&2
  return "$rc"
}

# prove_build_notes RESULTS...: sets build_notes (cmd_prove's own) to one line for each reason a
# read list of this proof names for a kept build it could not attribute to the units that used it
# (reads_depinfo): the reason, the packages, and that every unit of the copy counts the build as
# read. A doubt costs a run, never a reuse.
prove_build_notes() {
  build_notes=$(printf '%s\n' "$@" | jq -rs '[.[] | objects | .[]? | objects | .reads | objects | .reasons // [] | .[]]
      | group_by(.why)[] | "  \(.[0].why) (\(map(.pkg) | unique | join(", "))): every check of the copy counts that build as read"' 2> /dev/null) || build_notes=''
  [ -z "$build_notes" ] || build_notes+=$'\n'
}

# prove_save: the results of the units this proof ran (checks, commands, files) go to the
# store of runs, which keeps a read list as files, folders and git use; where the file
# system records no reads no list is saved at all. The runs of units that no longer exist
# (a deleted test file, a removed check) are dropped. Saving the same results twice leaves
# the store as saving them once does. It runs inside cmd_prove, so its variables are cmd_prove's own.
prove_save() {
  local off=false c=$checks m=$commands f=$files
  [ -z "$noreads" ] || off=true
  # A set of results with no result in it stays as it is: no pass over it (R326).
  [ "$c" = '{}' ] || c=$(printf '%s' "$c" | jq -c --argjson off "$off" "$PROVE_FLAT")
  [ "$m" = '{}' ] || m=$(printf '%s' "$m" | jq -c --argjson off "$off" "$PROVE_FLAT")
  [ "$f" = '{}' ] || f=$(printf '%s' "$f" | jq -c --argjson off "$off" "$PROVE_FLAT")
  proofreuse_save "$record" "$c" "$m" "$head" "$at" "$(proofreuse_stale "$record" "$(testfiles_keys)")"
  [ "$f" = '{}' ] || testfiles_save "$record" "$f" "$head" "$at"
}

# prove_split POOL: the results of the pool (prove_pool's {checks, commands, files}) into
# the proof's three sets of results: checks, commands, files (cmd_prove's own variables).
prove_split() {
  local k
  checks='{}' commands='{}' files='{}'
  printf '%s' "$1" | jq -e 'type == "object"' > /dev/null 2>&1 || return 0
  for k in checks commands files; do
    printf -v "$k" '%s' "$(printf '%s' "$1" | jq -c --arg k "$k" '.[$k] // {}')"
  done
}

# prove_stopped SIGNAL: the proof was told to stop (checks_stop_run) after its first unit
# started and before its results were saved. The results of the units that finished
# (CHECKS_PARTIAL, the pool's, every kind of unit in it) are saved,
# so the next proof reuses them and runs the stopped check and those never started. Nothing
# is recorded as a proof result, and a unit that was stopped has no result here at all. The
# proof's copies go with the rest of what the guard holds (an interrupted proof keeps none,
# #738). A proof that cannot start a process (R351, checks_fork_end) ends the same way: SIGNAL
# is 'fork', and the unit it was starting has no result here. It runs inside cmd_prove, so its
# variables are cmd_prove's own.
prove_stopped() {
  local part
  part=$(printf '%s' "$CHECKS_PARTIAL" | jq -c 'select(type == "object")' 2> /dev/null) || part=
  # Without a run in the background (between the run and its save) the results are all there.
  [ -z "$part" ] || prove_split "$part"
  checks_keep "$checks" "$commands" "$files"
  prove_save
  proofsteps_end 2> /dev/null || true
}

# prove_command_units RECORD NAMES: the approved project commands, each a unit of its own
# (alone: one at a time, in a slot copy), in PCU_UNITS (a JSON array); the commands not
# approved in PCU_SKIPPED ({name: result}). NAMES: JSON array of the command names to run.
prove_command_units() {
  local name argv a limit
  # shellcheck source=consent.sh
  . "$VBW_LIB/consent.sh"
  PCU_UNITS='[]' PCU_SKIPPED='{}'
  limit=$(printf '%s' "$1" | jq -r --argjson d "$VBW_COMMAND_TIMEOUT" '.settings.command_timeout // $d') || return $?
  while IFS= read -r -d '' name; do
    argv=()
    while IFS= read -r -d '' a; do argv+=("$a"); done \
      < <(printf '%s' "$1" | jq -j --arg n "$name" '.commands[$n][] + "\u0000"')
    if consent_has command "$(vbw_sha256_argv "${argv[@]}")"; then
      PCU_UNITS=$(printf '%s' "$PCU_UNITS" | jq -c --arg n "cmd-$name" --argjson t "$limit" \
        --slurpfile a <(printf '%s\0' "${argv[@]}" | jq -Rsc 'split("\u0000")[:-1]') \
        '. + [{name: $n, out: "\($n).out", argv: $a[0], timeout: $t, exit: 0, output: "", alone: true}]') || return $?
    else
      PCU_SKIPPED=$(printf '%s' "$PCU_SKIPPED" | jq -c --arg n "$name" '. + {($n): {status: "skipped", exit: null, seconds: 0, tail: "not approved"}}') || return $?
    fi
  done < <(printf '%s' "$1" | jq -j --argjson t "$2" '.commands | keys[] | select(. as $k | $t | index($k)) | . + "\u0000"')
}

# prove_pool RECORD: one run of every unit of the proof: the checks, the test files and
# the approved commands in one runner call, so the shared units run first, as wide as the
# slot limit allows, and the alone ones (the alone checks and the commands) one at a time
# after them. Prints {checks, commands, files}, each {name: result} in its own order.
prove_pool() {
  local CHECKS_PLAN='' cu='[]' units res
  # Every unit of a proof is timed on the basis the release's figure reads (R374, checks_exec).
  # shellcheck disable=SC2034 # read by checks_exec
  local CHECKS_FIGURE=1
  # shellcheck disable=SC2034 # TF_IDS is read by testfiles_results, in this scope
  local PCU_UNITS PCU_SKIPPED TF_UNITS TF_IDS
  if [ ${#TODO_CHECKS[@]} -gt 0 ]; then
    checks_plan "$1" "${TODO_CHECKS[@]}"
    cu=$(printf '%s' "$CHECKS_PLAN" | jq -c '.units') || return $?
  fi
  testfiles_units "$1"
  prove_command_units "$1" "$TODO_COMMANDS"
  units=$(jq -sc 'add' <(printf '%s' "$cu") <(printf '%s' "$TF_UNITS") <(printf '%s' "$PCU_UNITS")) || return $?
  res=$(checks_run_units "$units") || return $?
  jq -nc --slurpfile s <(printf '%s' "$PCU_SKIPPED") --slurpfile r <(printf '%s' "$res") \
    --slurpfile c <(if [ ${#TODO_CHECKS[@]} -gt 0 ]; then checks_plan_results "$res"; else printf '{}'; fi) \
    --slurpfile f <(testfiles_results "$res") \
    '{checks: $c[0], files: $f[0], commands: ($r[0] | with_entries(select(.key | startswith("cmd-"))) | with_entries(.key |= ltrimstr("cmd-")) + $s[0])}'
}

# prove_unit_names RECORD: the names of the units this proof runs (check:ID,
# file:PATH, command:NAME), as a JSON array: what prove_units counts.
prove_unit_names() {
  local c
  # shellcheck source=proofsteps.sh
  . "$VBW_LIB/proofsteps.sh"
  {
    for c in ${TODO_CHECKS[@]+"${TODO_CHECKS[@]}"}; do
      printf '%s\n' "${CHECK_HELD:-}" | grep -x -- "$c" > /dev/null || printf 'check:%s\n' "$c"
    done
    for c in ${TF_TODO[@]+"${TF_TODO[@]}"}; do printf 'file:%s\n' "$c"; done
    proofsteps_command_names "$1" "$TODO_COMMANDS" | sed 's/^/command:/'
  } | proofsteps_names
}

# prove_awaited RECORD: the checks, one per line, that a plan awaits (R250) while
# another plan serving the check's requirement is not done: the plan that builds it is not built yet.
prove_awaited() {
  printf '%s' "$1" | jq -r '. as $r | [$r.plans[] | . as $p | (.awaits // [])[] | . as $c
    | select(any($r.checks[]; .id == $c and (.req as $q | any($r.plans[]; .id != $p.id and ((.reqs // []) | index($q) != null) and .status != "done")))) | $c] | unique | .[]'
}

# prove_left RECORD: the main-session checks (R324) this proof must leave to the main session,
# one per line: only under a run lease, and only those the proof would run (a reused one is not run).
prove_left() {
  printf '%s' "$1" | jq -e '.lease != null' > /dev/null || return 0
  printf '%s' "$1" | jq -r --rawfile t <(printf '%s\n' ${TODO_CHECKS[@]+"${TODO_CHECKS[@]}"}) \
    '($t | split("\n")) as $todo | .checks[] | select(.main == true and (.id | IN($todo[]))) | .id'
}

# prove_units RECORD: how many units this proof runs: the checks that are not held,
# the approved project commands and the test files.
prove_units() {
  local c n=0
  # shellcheck source=proofsteps.sh
  . "$VBW_LIB/proofsteps.sh"
  for c in ${TODO_CHECKS[@]+"${TODO_CHECKS[@]}"}; do
    printf '%s\n' "${CHECK_HELD:-}" | grep -x -- "$c" > /dev/null || n=$((n + 1))
  done
  printf '%s\n' "$((n + $(proofsteps_commands "$1" "$TODO_COMMANDS") + ${#TF_TODO[@]}))"
}

# prove_plan_all RECORD: nothing is reused (vbw prove --full, or a file system
# that records no reads): every check and command runs.
prove_plan_all() {
  REUSE_CHECKS='{}' REUSE_COMMANDS='{}' WHY_CHECKS='{}' WHY_COMMANDS='{}' TODO_CHECKS=() TODO_COMMANDS=$PROVE_NAMES
  local id
  while IFS= read -r id; do [ -z "$id" ] || TODO_CHECKS+=("$id"); done < <(printf '%s' "$1" | jq -r '.checks[].id')
}

# prove_stamp RECORD KIND RESULTS AT WHY: each result that really ran carries
# the fingerprint of its approved definition, the time it ran and the reason it
# had to run (WHY: JSON object name -> reason).
prove_stamp() { proofreuse_annotate "$@"; }
# Scope: every commit whose VBW-Plan trailer names a plan of the current
# milestone changes only that plan's files. A shipped milestone's commits were
# judged by its own proofs; today's record can no longer judge them (T162).
# A commit exactly undone by a later standing commit is not judged (R204).
#
# git lists the history once, jq does the rest: the shell runs the same
# commands whatever its length (R204). PROVE_SCOPE_PARSE_JQ reads git's stream
# (git log -z --topo-order --raw: per commit a header "hash, unit separator,
# commit time, unit separator, trailer values", then per changed path
# ":old-mode new-mode old-blob new-blob status" and the path; a merge lists
# nothing) of the repository $r (a submodule's folder, "" for the project) into
# commits newest first, [{h, t (commit time), p (first VBW-Plan value or ""), r,
# f (project paths: $pre, the folder and a slash, before git's), fwd, bwd}]: fwd
# is the change as "path old-pair new-pair" entries in git's path order, bwd the
# same with the pairs swapped, so B undoes A exactly when B's bwd is A's fwd.
# Records are built without growing a string or an array inside the state, so a
# commit of 20,000 files costs no more per path than a small one.
# shellcheck disable=SC2016 # a jq program
PROVE_SCOPE_PARSE_JQ='split("\u0000") as $t
  | [foreach range(0; $t | length) as $k ({e: null, n: -1, o: null};
      if .e != null then .o = {k: .n, f: ($pre + $t[$k]), e: .e} | .e = null
      else ($t[$k] | sub("^\n+"; "")) as $x
        | if $x == "" then .o = null
          elif ($x | startswith(":")) then .e = ($x[1:] | split(" ")) | .o = null
          else .n += 1 | ($x | split("\u001f")) as $s
            | .o = {k: .n, h: $s[0], t: ($s[1] | tonumber), p: (($s[2] // "") | split("\n")[0] // "")}
          end
      end;
      .o // empty)] as $l
  | (reduce ($l | map(select(has("f"))) | group_by(.k))[] as $g ({};
      .[$g[0].k | tostring] = {f: ($g | map(.f)),
        fwd: ($g | map("\(.f)\u001f\(.e[0])\u001f\(.e[2])\u001f\(.e[1])\u001f\(.e[3])\u001e") | add),
        bwd: ($g | map("\(.f)\u001f\(.e[1])\u001f\(.e[3])\u001f\(.e[0])\u001f\(.e[2])\u001e") | add)})) as $by
  | [$l[] | select(has("h")) | {h, t, p, r: $r} + ($by[.k | tostring] // {f: [], fwd: "", bwd: ""})]'

# PROVE_SCOPE_JQ, over the commits ($c, each repository's newest first, one
# after the other: a mirror image names the same project paths, so it is always
# in the same repository), the pairs known not to descend ($no, "older newer" ->
# true) and the park's reverts ($park, commit -> revert):
# newest first, a commit is taken by the nearest later commit that is still
# standing, has taken nothing yet and is its mirror image; a taken commit takes
# nothing, so an undo that is itself undone clears nothing. A pair is taken as
# descending unless $no says otherwise: the caller checks each pair in .pairs
# ([older, newer, repository]) with git once, in its repository, and runs this
# again while a check fails. The undoing commit is
# not judged when its original carries a trailer. Cleared pairs are listed as
# found, the undoing commit's entry before its original's, then the commits a
# park's revert cleared. Only plans of the current milestone are judged and listed.
# shellcheck disable=SC2016 # a jq program
PROVE_SCOPE_JQ='$c[0] as $c | $no[0] as $no | $park[0] as $park | $rec[0] as $r
  | reduce range(0; $c | length) as $i ({pool: {}, taken: {}, took: {}, pairs: [], cleared: []};
      $c[$i] as $x
      | if $x.fwd == "" then . else
          .took as $took
          | (first((.pool[$x.fwd] // []) | reverse[] | select(($took[tostring] // 0) == 0 and ($no["\($x.h) \($c[.].h)"] | not))) // null) as $j
          | if $j == null then .pool[$x.bwd] += [$i]
            else
              .taken[$i | tostring] = true
              | .took[$j | tostring] = (if $x.p != "" then 2 else 1 end)
              | .pairs += [[$x.h, $c[$j].h, $x.r]]
              | .cleared += (if $c[$j].p != "" and $x.p != "" then [{commit: $c[$j].h, plan: $c[$j].p, by: $x.h}] else [] end)
                  + (if $x.p != "" then [{commit: $x.h, plan: $x.p, by: $c[$j].h}] else [] end)
            end
        end)
  | .taken as $taken | .took as $took
  | [$c[range(0; $c | length) | select($c[.].p != "" and ($taken[tostring] | not) and ($took[tostring] // 0) != 2)]] as $judge
  | ([$r.phases[] | select(.milestone == $r.milestone.id) | .id]) as $now
  | ($r.plans | map(select(.phase as $p | $now | index($p) != null)) | map({key: .id, value: .files}) | from_entries) as $files
  | ($r.plans | map(.id as $i | {key: $i, value: ($r | strengthen_files($i))}) | from_entries) as $own
  | ($r.plans | map({key: .id, value: (.adds // [])}) | from_entries) as $adds
  | {pairs,
     cand: [$judge[] | select($park[.h] == null and $files[.p] != null) | .h as $h | .t as $t | .p as $p | .f[]
       | select(. as $f | (any($files[$p][]; covers($f)) or ($own[$p] | index($f) != null)) | not)
       | {h: $h, t: $t, p: $p, f: ., a: (. as $f | ($adds[$p] | index($f)) != null)}],
     undone: ([.cleared[], ($judge[] | select($park[.h] != null) | {commit: .h, plan: .p, by: $park[.h]})] | map(select($files[.plan] != null)))}'

# prove_scope RECORD: {scope: the violations, undone: the cleared commits [{commit, plan, by}]}.
# It walks only the record's own history (history.sh), in each repository VBW commits in
# (history_repos: the project and each submodule): plan ids restart with a new record, so a
# commit older than the record is never judged as today's plan of the same id. The walk stops at
# the oldest commit with a VBW-Plan trailer: nothing older can be judged or clear one that is, so
# a long history from before VBW costs one plain listing.
prove_scope() {
  local dir r sha n hi hj g i=0 more known=' ' any=0 ns=() HISTORY_ARGS HISTORY_REPOS
  # shellcheck source=history.sh
  . "$VBW_LIB/history.sh"
  [ -d "$VBW_RUNTIME" ] || mkdir -p "$VBW_RUNTIME" || vbw_die "cannot create $VBW_RUNTIME"
  # Per repository: how far back the first commit with a trailer lies, in the same order as the walk below.
  history_repos
  for r in "${HISTORY_REPOS[@]}"; do
    g="$VBW_ROOT${r:+/$r}"
    history_args_in "$r"
    n=$(git -C "$g" log -z --topo-order --format='%x1f%(trailers:key=VBW-Plan,valueonly)' "${HISTORY_ARGS[@]}" 2> /dev/null \
      | jq -R -s 'split("\u0000") | map(ltrimstr("\n") | ltrimstr("\u001f") != "") | (rindex(true) // -1) + 1') || n=0
    [ "${n:-0}" -le 0 ] || any=1
    ns+=("${n:-0}")
  done
  # No commit with a trailer in any repository: nothing to judge and nothing cleared (R326: the
  # passes over the commits, the park and the record's versions have nothing to read).
  if [ "$any" = 0 ]; then
    vbw_out '{"scope":[],"undone":[]}\n'
    return 0
  fi
  dir=$(mktemp -d "$VBW_RUNTIME/scope.XXXXXX") || vbw_die "cannot create a temporary folder in $VBW_RUNTIME"
  vbw_guard_add dir "$dir"
  # The commits a park undid: their changes are gone and the park recorded why, so a later plan that
  # took their plan id is not blamed for them (T163). The first revert naming a commit is its by.
  : > "$dir/park"
  while IFS= read -r r; do
    while IFS= read -r sha; do
      [ -z "$sha" ] || printf '%s %s\n' "$sha" "$r" >> "$dir/park"
    done < <(git log -1 --format=%B "$r" 2> /dev/null | sed -n 's/^This reverts commit \([0-9a-f]\{40\}\)\..*/\1/p')
  done < <(printf '%s' "$1" | jq -r '(.loop.items // [])[].reverts[]?')
  jq -R -s -c 'reduce (split("\n")[] | select(length > 0) | split(" ")) as $p ({}; if has($p[0]) then . else .[$p[0]] = $p[1] end)' "$dir/park" > "$dir/park.json"
  for r in "${HISTORY_REPOS[@]}"; do
    n=${ns[$i]}
    i=$((i + 1))
    g="$VBW_ROOT${r:+/$r}"
    history_args_in "$r"
    if [ "$n" -gt 0 ]; then
      git -C "$g" log -z --topo-order --no-renames --raw --no-abbrev --max-count="$n" --format='%H%x1f%ct%x1f%(trailers:key=VBW-Plan,valueonly)' "${HISTORY_ARGS[@]}" > "$dir/log" 2> /dev/null || : > "$dir/log"
    else
      : > "$dir/log"
    fi
    jq -R -s -c --arg r "$r" --arg pre "${r:+$r/}" "$PROVE_SCOPE_PARSE_JQ" "$dir/log" > "$dir/commits.$i" \
      || { vbw_guard_drop "$dir"; vbw_die "internal error: the scope check could not read the history${r:+ of $r}"; }
  done
  jq -s -c 'add' "$dir"/commits.* > "$dir/commits" || { vbw_guard_drop "$dir"; vbw_die "internal error: the scope check could not read the history"; }
  printf '{}' > "$dir/no"
  : > "$dir/nolist"
  while :; do
    jq -n -c --slurpfile c "$dir/commits" --slurpfile no "$dir/no" --slurpfile park "$dir/park.json" --slurpfile rec <(printf '%s' "$1") \
      "$VBW_JQ_DEFS$PROVE_SCOPE_JQ" > "$dir/out" || { vbw_guard_drop "$dir"; vbw_die "internal error: the scope check failed"; }
    # Each pair is checked once, in its repository: does the undoing commit descend from its original?
    more=0
    while IFS=' ' read -r hi hj r; do
      case "$known" in *" $hi:$hj "*) continue ;; esac
      known="$known$hi:$hj "
      git -C "$VBW_ROOT${r:+/$r}" merge-base --is-ancestor "$hi" "$hj" 2> /dev/null && continue
      printf '%s %s\n' "$hi" "$hj" >> "$dir/nolist"
      more=1
    done < <(jq -r '.pairs[] | "\(.[0]) \(.[1]) \(.[2])"' "$dir/out")
    [ "$more" = 1 ] || break
    jq -R -s -c 'split("\n") | map(select(length > 0) | {key: ., value: true}) | from_entries' "$dir/nolist" > "$dir/no"
  done
  # The record's versions are the project's: its own history again.
  history_args
  prove_scope_then "$1" "$dir"
  vbw_guard_drop "$dir"
}

# PROVE_SCOPE_THEN_JQ, over the candidates ($o: the scope check's answer, cand
# [{h, p, f}]), their commit times ($t: {hash: seconds}, used only for decisions), the
# record commit each candidate descends from ($b: {hash: record commit}, found by git
# ancestry, never by clock time), the record versions git holds from the oldest of those
# onward ($v: [{h, rec}], oldest first) and today's record ($rec). A candidate stays a
# violation unless its plan allowed the file in its base version or one after it (its
# files, or the check files a survivor let it strengthen; no base found: any version),
# or a decision recorded after the commit names both the commit (the 12 characters the
# violation shows) and the file.
# shellcheck disable=SC2016 # a jq program
PROVE_SCOPE_THEN_JQ='$o[0] as $o | $t[0] as $t | $b[0] as $b | $v[0] as $v | $rec[0] as $r
  | {scope: [$o.cand[] | . as $c | ($t[$c.h] // 0) as $at
      | ($b[$c.h] // "") as $base
      | ([range(0; $v | length) | select($v[.].h == $base)] | first // 0) as $from
      | select(any($v[$from:][] | .rec;. as $x | any(($x.plans // [])[]; .id == $c.p and any((.files // [])[]; covers($c.f))) or (($x | strengthen_files($c.p)) | index($c.f) != null)) | not)
      | select(any(($r.decisions // [])[]; (.at | fromdate) >= $at and ([.text, (.why // empty)] | join("\n") | names($c.h[0:12]) and names($c.f))) | not)
      | "\($c.h[0:12]) (\($c.p)) changed \($c.f), which is not in the plan"],
     undone: $o.undone}'

# prove_scope_adds DIR: a candidate whose file is in its own plan's adds (add-only) and whose
# commit only added lines to it (git's numstat, -z: no line removed, not binary) is inside the
# plan: it leaves DIR/out. Any other change of the file stays a candidate, as does a commit
# git cannot read.
prove_scope_adds() {
  local dir="$1" h f ns ok
  jq -e '[.cand[] | select(.a)] | length > 0' "$dir/out" > /dev/null || return 0
  : > "$dir/keep"
  while IFS= read -r -d '' h && IFS= read -r -d '' f; do
    ns=$(git -C "$VBW_ROOT" diff-tree --root --no-commit-id --no-renames --numstat -z -r "$h" -- "$f" 2> /dev/null | tr '\0' '\n') || ns=""
    ok=$(printf '%s\n' "$ns" | awk -F'\t' 'NF >= 3 { if ($1 ~ /^[0-9]+$/ && $2 == "0") g = 1; else b = 1 } END { print (g && !b) ? "ok" : "no" }') || return $?
    [ "$ok" = ok ] && printf '%s %s\n' "$h" "$f" >> "$dir/keep"
  done < <(jq -j '.cand[] | select(.a) | .h, "\u0000", .f, "\u0000"' "$dir/out")
  jq -R -s -c 'split("\n") | map(select(length > 0)) | map({key: ., value: true}) | from_entries' "$dir/keep" > "$dir/keep.json"
  jq -c --slurpfile k "$dir/keep.json" '.cand |= map(select(($k[0]["\(.h) \(.f)"] // false) | not))' "$dir/out" > "$dir/out2" \
    && mv "$dir/out2" "$dir/out" || vbw_die "internal error: the scope check failed"
}

# prove_scope_then RECORD DIR: the scope answer ({scope, undone}) from DIR/out. With no
# candidate it is the check's own; else each candidate is judged again by the record
# version it descends from (git ancestry, not clock time) and the user's decisions. A
# commit's time is its own, read in its repository with the history (.cand[].t); a
# submodule's commit has no record in its ancestry, so it is judged by every version.
# Cost: the fixed git processes (one log of the record's versions, one cat-file of those
# since the oldest base) plus one git log per distinct flagged commit, which stops at
# the first record commit it meets.
prove_scope_then() {
  local dir="$2" hs=() h base
  prove_scope_adds "$dir"
  if ! jq -e '.cand | length > 0' "$dir/out" > /dev/null; then
    jq -c '{scope: [], undone}' "$dir/out"
    return 0
  fi
  while IFS= read -r h; do hs+=("$h"); done < <(jq -r '[.cand[].h] | unique[]' "$dir/out")
  jq -c '[.cand[] | {key: .h, value: .t}] | from_entries' "$dir/out" > "$dir/times"
  # The record commit each flagged commit descends from: the last one in its ancestry.
  : > "$dir/bases"
  for h in "${hs[@]}"; do
    base=$(git log -1 --format=%H --diff-filter=AM "$h" -- .vbw/record.json 2> /dev/null) || base=""
    [ -z "$base" ] || printf '%s %s\n' "$h" "$base" >> "$dir/bases"
  done
  jq -R -s -c 'split("\n") | map(select(length > 0) | split(" ") | {key: .[0], value: .[1]}) | from_entries' "$dir/bases" > "$dir/b"
  # The record's versions in its own history, newest first, cut by hash at the oldest
  # base (all of them when a flagged commit has no base).
  git log --format='%H %ct' --diff-filter=AM "${HISTORY_ARGS[@]}" -- .vbw/record.json 2> /dev/null \
    | awk -v n="${#hs[@]}" -v bf="$dir/bases" 'FILENAME == bf { b[$2] = 1; nb++; next } { l[++c] = $0; if ($1 in b) last = c } END { if (nb < n) last = c; for (i = 1; i <= last; i++) print l[i] }' "$dir/bases" - > "$dir/versions"
  awk '{ print $1 ":.vbw/record.json" }' "$dir/versions" | git cat-file --batch='%(objectsize)' > "$dir/blobs" 2> /dev/null || : > "$dir/blobs"
  jq -n -c --rawfile vs "$dir/versions" '[inputs | objects] as $recs
    | [$vs | split("\n")[] | select(length > 0) | split(" ")[0]] as $hs
    | [range(0; [($recs | length), ($hs | length)] | min) | {h: $hs[.], rec: $recs[.]}] | reverse' "$dir/blobs" > "$dir/v" 2> /dev/null || printf '[]' > "$dir/v"
  jq -n -c --slurpfile o "$dir/out" --slurpfile t "$dir/times" --slurpfile b "$dir/b" --slurpfile v "$dir/v" --slurpfile rec <(printf '%s' "$1") \
    "$VBW_JQ_DEFS$PROVE_SCOPE_THEN_JQ" || vbw_die "internal error: the scope check failed"
}

# One screen: what ran, what it means, what is next. $1: the causes that ran everything, one per line.
# The slowest units that ran come just before the two lines of VBW's own work (unittime.sh).
prove_summary() {
  # shellcheck source=prooftime.sh
  . "$VBW_LIB/prooftime.sh"
  # shellcheck source=delivered.sh
  . "$VBW_LIB/delivered.sh"
  # shellcheck source=proofreuse.sh
  . "$VBW_LIB/proofreuse.sh" # every path of prove_summary reads VBW_COMMAND_TIMEOUT
  # shellcheck source=unittime.sh
  . "$VBW_LIB/unittime.sh" # every path of prove_summary reads UNITTIME_DEFS and VBW_CHECK_BUDGET
  jq -r --rawfile causes <(printf '%s' "$1") --arg own "$(jq -c '.evidence' "$VBW_RECORD" | prooftime_lines)" --argjson d "$VBW_COMMAND_TIMEOUT" --argjson cb "$VBW_CHECK_BUDGET" \
    "$UNITTIME_DEFS$DELIVERED_DEFS"'(.settings.command_timeout // $d) as $limit | (.settings.check_budget // $cb) as $budget | .evidence as $e
    | ($e.checks | to_entries[] | "  \(.key) \(.value.status)\(if .value.status == "fail" then " (exit \(.value.exit))" else "" end) \(.value.seconds | sec)s\(if .value.reused then " reused (proof of \(.value.at))" elif .value.why then " ran: \(.value.why)" else "" end)"
        + (if .value.status == "pass" then "" else ": " + (.value.tail | split("\n") | last // "") end)
        + (if .value.judged then " judged with the approved content (\(.value.added_lines) added line\(if .value.added_lines == 1 then "" else "s" end) pending approval)" else "" end)),
      ($e.commands | to_entries[] | select(.value.of_files | not) | "  \(.key) \(.value.status)\(if .value.status == "skipped" then ": not approved" else " \(.value.seconds | sec)s\(if .value.reused then " reused (proof of \(.value.at))" elif .value.why then " ran: \(.value.why)" else "" end)" end)"),
      (($e.test_files // {}) | to_entries[] | "  \(.key) \(.value.status)\(if .value.status == "fail" then " (exit \(.value.exit))" else "" end) \(.value.seconds | sec)s\(if .value.reused then " reused (proof of \(.value.at))" elif .value.why then " ran: \(.value.why)" else "" end)"
        + (if .value.status == "pass" then "" else ": " + (.value.tail | split("\n") | last // "") end)),
      ([$causes | split("\n")[] | select(length > 0)] as $c
        | if ($c | length) == 1 then "  ran everything: \($c[0])"
          elif ($c | length) > 1 then "  ran everything, because:", ($c[] | "  - \(.)") else empty end),
      "  checks: \([$e.checks[] | select(.reused | not)] | length) ran, \([$e.checks[] | select(.reused)] | length) reused",
      "  test files: \([($e.test_files // {})[] | select(.reused | not)] | length) ran, \([($e.test_files // {})[] | select(.reused)] | length) reused"
        + ([($e.test_files // {})[] | select(.form != null)] | group_by(.form)
           | if length == 0 then "" else " (" + (map("\(.[0].form) \([.[] | select(.reused | not)] | length) ran, \([.[] | select(.reused)] | length) reused") | join("; ")) + ")" end),
      (if ($e.commands.test // null) != null and ($e.commands.test.of_files | not) and ($e.commands.test.reused | not) and ($e.commands.test.status != "skipped")
         then "  test command ran whole: no single-file form is declared" else empty end),
      (if ($e.commands.test // null) != null and $e.commands.test.of_files and (($e.test_files // {}) | length) == 0
         then "  test command: \($e.commands.test.tail)" else empty end),
      (($e.commands + ($e.test_files // {})) | to_entries[] | select(.value.status == "timeout" and (.value.of_files | not))
        | "  \(.key) stopped by its time limit (\($limit) s); raise it with vbw config set command_timeout SECONDS"),
      (if $e.full != false then "  proof: full" else
        "  proof: partial [" + ([ (if any(($e.checks[], $e.commands[], ($e.test_files // {})[]); .reused) then "results reused" else empty end),
          (if ($e.commands | has("quick") and (.quick.status != "skipped") and (has("test") | not)) then "quick stood in for the test command" else empty end),
          ($e.commands | to_entries[] | select(.key != "quick" and .value.status == "skipped") | "\(.key) not approved") ] | join(", ")) + "]" end),
      (if ($e.scope | length) == 0 then "  scope ok" else ($e.scope[] | "  scope: " + .) end),
      (($e.undone // [])[] | "  scope: \(.commit[0:12]) (\(.plan)) undone by \(.by[0:12]), not judged"),
      (($e.deviations // [])[] | "  delivered: \(deviation_line): QA judges it"),
      (.requirements[] | select(.proof == "auto") | "\(.id) \(.status)"),
      (.fixes[] | select(.status == "open" or .status == "escalated") | "\(.id) \(.status) (\(.req // .command), attempts \(.attempts)): \(.note)"),
      ($e | ran_line($budget)),
      $own,
      (if $e.passed then "proved" else "not proved" end)' "$VBW_RECORD"
  jq -e '.evidence.passed' "$VBW_RECORD" > /dev/null
}
