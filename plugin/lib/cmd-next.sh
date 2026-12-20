#!/usr/bin/env bash
# vbw next [--json]: the next lifecycle step (docs/next.md), from the record,
# the approval state of its contract, and whether the code changed since proof.

# Every library is loaded by the function that runs its code (R372): a command that never calls it never opens it.
# The one exception loads here: vbw next, vbw status and vbw ship judge the standing commit failure on every path (R287),
# and a test makes one of its functions fail (R350) after this file loads, which a load made later would undo.
# shellcheck source=commit-failure.sh
. "$VBW_LIB/commit-failure.sh" # every path of vbw next, vbw status and vbw ship reads commit_failure_json

# next_holder SESSION: the display name of the lease's session (the pass's own line), empty
# without a lease session.
next_holder() {
  [ -n "$1" ] || return 0
  # shellcheck source=sessions.sh
  . "$VBW_LIB/sessions.sh"
  holder_display "$1"
}

# qa_state RECORD [DIGESTS]: lib/qa.jq's answer (closure, recheck, standing, interleaved, problems).
# The one judgment of whether a pass stands; a pass of another fingerprint
# version is first fingerprinted again at its own commit (qa_settle).
qa_state() {
  # shellcheck source=qa-inputs.sh
  . "$VBW_LIB/qa-inputs.sh"
  local d="${2:-}"
  [ -n "$d" ] || d=$(qa_digests "$1") || return $?
  qa_settle "$1" "$d" || return $?
  printf '%s' "$1" | jq -c --slurpfile in <(printf '%s' "$d") --slurpfile ch <(qa_cache_read) --argjson fpv "$QA_FP_VERSION" "$VBW_JQ_DEFS"'$in[0] as $inputs | $ch[0] as $cache | '"$(cat "$VBW_LIB/qa.jq")"
}

# qa_deviations RECORD: lib/qa.jq's deviations alone ({Pn: [{file, plan, change, commit, by,
# decision}]}): the proof's evidence and the decisions decide them, so no digest is computed.
qa_deviations() {
  printf '%s' "$1" | jq -c --argjson inputs null --argjson cache null "$VBW_JQ_DEFS$(cat "$VBW_LIB/qa.jq")" | jq -c '.deviations'
}

# qa_combined RECORD [DIGESTS]: {Pn: the phase's current fingerprint}: what a
# standing pass holds in qa.tree (D91). A pass that stands across a fingerprint
# version is held by the qa.tree it has.
qa_combined() {
  # shellcheck source=qa-inputs.sh
  . "$VBW_LIB/qa-inputs.sh"
  local d="${2:-}"
  [ -n "$d" ] || d=$(qa_digests "$1") || return $?
  qa_state "$1" "$d" | jq -c --slurpfile dg <(printf '%s' "$d") --slurpfile rc <(printf '%s' "$1") '$dg[0] as $d | $rc[0] as $r | . as $s | $d | map_values(.combined)
    + ([$r.phases[] | select(.id as $i | $s.standing | index($i)) | select(.qa.tree != null) | {(.id): .qa.tree}] | add // {})'
}

# The one pass over the record (R249): everything vbw next and vbw status read from
# a record of any size, worked out in one jq run, so a large record is parsed once
# (besides the schema probe of record_read). Four lines of output, each one line:
#
# R367: the small facts are lines of their own, so no part of the answer starts jq again to
# take one out of a bigger value. The lines it writes, one value each, in this order:
#   1. {workspace_files}: the record's own workspace-wide files (R315);
#   2. and 3. QA's listing of the phases of the active milestone as a JSON array of lines
#      (lib/qa-inputs.sh qa_listing), without and, when the project has results folders, with them;
#   4. QA's closure of the phases (lib/qa.jq without digests);
#   5. the passed phases qa_settle reads (qa_settle_in);
#   6. the plans' skills and the fixes' files (skills_delivery_json);
#   7. the reasons the contract cannot be approved yet that the record and spec.md decide
#      (cmd-approve.sh approve_lines, the spec parsed in the same run), joined by \001 (a
#      newline inside a reason is \002: a value is one line) (R329);
#   8. the next free phase number (R106: one after the highest phase number the record knows:
#      phase and plan ids, plan phases and the P-numbers decisions name; P65.1 counts as 65;
#      letters before the P do not);
#   9. the check files, a JSON array;
#  10. and 11. the lease's run and session, empty without one;
#  12. and 13. the evidence's tree and head, empty without one;
#  14. the settings' profile;
#  15. the settings' efforts, a JSON object, null without one;
#  16. the record's slim form (record_slim): the checks and the small facts the shell
#      judges from (commands, settings, the lease's run and session, the evidence's tree
#      and head, the interview, the project's legacy and results), so no part of the
#      answer parses the record again for one of them;
#  17. the contract core (VBW_CONTRACT_DEFS), which the shell hashes;
#  18. the core of the contract without the checks a fix added, when it has any
#      (empty otherwise: the shape is then the core's own);
#  19. the working record: the record without the bodies of its finished history, a
#      record of a size that does not grow with the project's past. What is left out
#      is what no part of vbw next or vbw status reads: the goal and criteria of the
#      phases of a shipped milestone, the tasks of a done plan of such a phase, and the
#      text and reason of a decision, except the decisions made at or after the first
#      delivered file the last proof found changed outside any plan (lib/qa.jq names a
#      file in those). Anything that reads more reads the record itself.
# The lines of megabytes (16 to 19) come last and the shell takes each with its own sed: reading
# one with read costs more than a process. The small ones are read in one go.
# shellcheck disable=SC2016
VBW_NEXT_PASS='def next_phase_number: ([(.phases[].id), (.plans[] | .id, .phase), (.decisions[]?.text // empty), ((.parked // [])[].ids[]?)]
    | map(strings | [scan("(?<![A-Za-z0-9])P([0-9]+)") | .[0] | tonumber] | .[]) | max // 0 | . + 1);
def record_slim:
  ([.plans[] | select(.status == "done" and ((.awaits // []) | length) > 0) | {id, status, awaits}]) as $awaiting
  | (.evidence.checks // {}) as $ec
  | {checks, commands, settings, milestone,
     project: {name: .project.name, interview: .project.interview, legacy: .project.legacy, results: .project.results},
     lease: (if .lease == null then null else {run: .lease.run, session: .lease.session} end),
     evidence: {tree: .evidence.tree, head: .evidence.head, passed: .evidence.passed, record: .evidence.record,
                checks: ([$awaiting[].awaits[]] | unique | map({key: ., value: {status: ($ec[.].status // null)}}) | from_entries)},
     shipped: [(.shipped // [])[] | {id, title}], parked: [(.parked // [])[] | {id, reason}],
     requirements: [.requirements[] | {id, milestone, status} + (if .queued then {queued: true} else {} end)],
     phases: [.phases[] | {id, milestone}], fixes: [.fixes[] | {status}], todos: [.todos[] | {status}],
     plans: $awaiting, recommendation: (.recommendation // null),
     blocked: [.plans[] | select(.status == "blocked")
       | "\(.id) blocked" + (if .blocked_task then " on task \(.blocked_task)\(if ((.tasks // [])[.blocked_task - 1] // "") != "" then " (" + .tasks[.blocked_task - 1] + ")" else "" end)" else "" end)
         + (if .note then ": " + .note else "" end)]}
  + (if has("test_files") then {test_files} else {} end) + (if has("converted") then {converted: true} else {} end);
def record_work:
  ((.shipped // []) | map(.id)) as $old
  | ([.phases[] | select(.milestone as $m | $old | index($m)) | .id]) as $old_phases
  | ((.evidence.deviations // []) as $dv | if ($dv | length) == 0 then null
      elif any($dv[]; (.at | type) != "string") then "" else ([$dv[].at] | min) end) as $from
  | .phases |= map(if (.milestone as $m | $old | index($m)) then del(.goal, .criteria) else . end)
  | .plans |= map(if .status == "done" and (.phase as $p | $old_phases | index($p)) then del(.tasks) else . end)
  | .decisions |= map(if $from != null and ((.at // "") >= $from) then . else del(.text, .why) end);
. as $r
| ({workspace_files: ($r.project.workspace_files // [])} | tojson),
  ([$r | qa_listing(null)] | tojson),
  (if ($r.project.results // []) != [] then [$r | qa_listing($r.project.results)] | tojson else "" end),
  ($r | qa_prog(null; null) | .closure | tojson),
  ($r | qa_settle_in | tojson),
  ({plans: [$r.plans[] | select((.skills // []) | length > 0) | {id, skills, reqs, files}], fixes: [$r.fixes[] | {id, status, req, files}]} | tojson),
  ([$r | approve_lines($spec; $has_spec)] | map(gsub("\n"; "\u0002")) | join("\u0001")),
  ($r | next_phase_number | tostring),
  ($r | contract_files | tojson),
  ($r.lease.run // ""),
  ([$r.lease.session // empty][0] // ""),
  ($r.evidence.tree // ""),
  ($r.evidence.head // ""),
  ($r.settings.profile | tostring),
  (($r.settings.efforts // null) | tojson),
  ($r | record_slim | tojson),
  ($r | contract_core | canon | tojson),
  (if any($r.checks[]; has("fix")) then ($r | without_fix | contract_core | canon | tojson) else "" end),
  ($r | record_work | tojson)'

# next_prepare: read the record and make everything vbw next and vbw status judge
# from, in one pass (VBW_NEXT_PASS). Sets, in the caller's shell: NP_RECORD (the
# record), NP_WORK (its working record: what every part of the answer reads in its
# place), NP_SLIM, NP_NEXT_PHASE, NP_FILES (the check files, a JSON array), the other
# lines of the pass (NP_FACTS, NP_LISTING, NP_LISTING_RES, NP_CLOSURE, NP_SETTLE,
# NP_SKILLED, NP_PROBLEMS, NP_LEASE_RUN, NP_LEASE_SESSION, NP_TREE, NP_HEAD, NP_PROFILE,
# NP_EFFORTS, NP_CORE and NP_SHAPE: the contract's core and its shape's, which next_decide
# hashes only when an answer is judged) and NP_PASS (the pass's output file, removed when
# the command ends). Exits like record_read when the record cannot be read.
next_prepare() {
  vbw_require_project
  # shellcheck source=contract.sh
  . "$VBW_LIB/contract.sh"
  # shellcheck source=qa-inputs.sh
  . "$VBW_LIB/qa-inputs.sh"
  # shellcheck source=cmd-approve.sh
  . "$VBW_LIB/cmd-approve.sh"
  record_warm
  NP_RECORD=$(record_read) || return $?
  [ -d "$VBW_RUNTIME" ] || mkdir -p "$VBW_RUNTIME"
  NP_PASS=$(mktemp "$VBW_RUNTIME/pass.XXXXXX") || vbw_die "cannot create a temporary file in $VBW_RUNTIME"
  vbw_guard_add file "$NP_PASS"
  approve_spec_file
  printf '%s' "$NP_RECORD" | jq -r --argjson fpv "$QA_FP_VERSION" --rawfile spec "$AP_SPEC" --argjson has_spec "$AP_HAS" "$VBW_JQ_DEFS$VBW_QA_DEFS$(qa_prog_defs)$VBW_CONTRACT_DEFS$(approve_defs)$VBW_NEXT_PASS" > "$NP_PASS" || vbw_die "record is corrupt: the contract cannot be read ($VBW_RECORD)" 3
  # The small lines in one go (a group, so the reads share one open file); a reason's newline was \002 and the joint \001.
  {
    IFS= read -r NP_FACTS && IFS= read -r NP_LISTING && IFS= read -r NP_LISTING_RES && IFS= read -r NP_CLOSURE \
      && IFS= read -r NP_SETTLE && IFS= read -r NP_SKILLED && IFS= read -r NP_PROBLEMS && IFS= read -r NP_NEXT_PHASE \
      && IFS= read -r NP_FILES && IFS= read -r NP_LEASE_RUN && IFS= read -r NP_LEASE_SESSION && IFS= read -r NP_TREE \
      && IFS= read -r NP_HEAD && IFS= read -r NP_PROFILE && IFS= read -r NP_EFFORTS
  } < "$NP_PASS" || vbw_die "the pass over the record cannot be read ($NP_PASS)"
  NP_PROBLEMS=${NP_PROBLEMS//$'\001'/$'\n'}
  NP_PROBLEMS=${NP_PROBLEMS//$'\002'/$'\n'}
  NP_SLIM=$(sed -n 16p "$NP_PASS") || return $?
  NP_CORE=$(sed -n 17p "$NP_PASS") || return $?
  NP_SHAPE=$(sed -n 18p "$NP_PASS") || return $?
  NP_WORK=$(sed -n 19p "$NP_PASS") || return $?
}

# next_answer: vbw next's answer without the step and the road (lib/next.jq), on
# stdout; it writes nothing. The one place the answer is judged, so the command,
# vbw status and the road (lib/road.sh) read the same one.
next_answer() {
  local rc=0 out
  next_prepare || return $?
  # A subshell: a failure that stops the judgment ends it, not this call's caller.
  out=$(next_judge && printf '%s' "$ND_NEXT") || rc=$?
  [ "$rc" -ne 0 ] || vbw_out '%s\n' "$out" || rc=$?
  # The pass's file is this call's own: a caller may run it in a subshell, whose
  # guard list dies with it, so it is removed here, not left to the command's end.
  vbw_guard_drop "$NP_PASS"
  return $rc
}

# next_road_input: next_decide's answer for the road, {} when it cannot be judged
# (step_road_status, after next_prepare).
next_road_input() {
  local out
  out=$(next_decide 2> /dev/null) && out=$(printf '%s' "$out" | jq -c '.next' 2> /dev/null) || out='{}'
  vbw_out '%s\n' "$out"
}

# next_fixdone: the state of the round's re-check job (R316), answered without waiting: the
# running job, else the latest one when its process is gone; JSON null when there is none or
# it finished (a finished job's fixes are recorded, nothing is left to name).
next_fixdone() {
  # shellcheck source=fixjob.sh
  . "$VBW_LIB/fixjob.sh"
  local j
  j=$(fixjob_running) || return $?
  [ -n "$j" ] || j=$(fixjob_latest)
  if [ -n "$j" ] && [ "$(fixjob_state "$j")" != finished ]; then
    fixjob_answer "$j" 0
  else
    printf 'null'
  fi
}

# next_decide: the answer next_judge gives, on stdout (vbw status reads it in a command
# substitution).
next_decide() {
  next_judge || return $?
  vbw_out '%s\n' "$ND_OUT"
}

# next_judge: the answer next_prepare's record gives (see next_answer), left in the caller's
# shell: ND_OUT (the whole answer: {next, size, road, packs, hash}) and the parts a caller
# reads, so none of them is taken out of it by a jq of its own (R367): ND_NEXT (the answer
# proper), ND_ACTION (its action), ND_SIZE (the step's size, empty when it has none), ND_ROAD,
# ND_HASH (the contract's hash) and ND_REPLAN_SIZE (the size of a plan step with one more
# requirement, empty with no size: what a yes to a suggestion that adds one costs, R229).
# Everything it judges besides the answer itself comes from the pass: the slim record, QA's
# listing and closure and the passed phases; the answer and QA's judgment of the phases
# (lib/qa.jq, lib/next.jq) are worked out in one run over the working record.
next_judge() {
  local added="[]" effort record slim hash counts approved=false changed=false legacy=false waiting="" pfile problems="" holder prev=/dev/null adoc=/dev/null
  local QA_PRE_LISTING QA_PRE_CLOSURE QA_PRE_SETTLE fixdone out digests cachef wok=0 mf ws commit_failed session hok=0 shape="" cls die
  record=$NP_WORK slim=$NP_SLIM
  # shellcheck source=consent.sh
  . "$VBW_LIB/consent.sh"
  # shellcheck source=contract.sh
  . "$VBW_LIB/contract.sh"
  # shellcheck source=interview.sh
  . "$VBW_LIB/interview.sh"
  # shellcheck source=qa-inputs.sh
  . "$VBW_LIB/qa-inputs.sh"
  # shellcheck source=effort.sh
  . "$VBW_LIB/effort.sh"
  # shellcheck source=cmd-approve.sh
  . "$VBW_LIB/cmd-approve.sh"
  # shellcheck source=steps.sh
  . "$VBW_LIB/steps.sh"
  # shellcheck source=road.sh
  . "$VBW_LIB/road.sh"
  # shellcheck source=workspace.sh
  . "$VBW_LIB/workspace.sh"
  # shellcheck source=cmd-check.sh
  . "$VBW_LIB/cmd-check.sh" # every path of next_judge reads RED_FIRST_DEFS, the red-first jq definitions
  # The contract's hash, and its shape while the hash is not approved, from the pass's core lines.
  hash=$(contract_hash_from "$NP_CORE" "$NP_FILES") || return $?
  ND_HASH=$hash
  contract_approved "$hash" && hok=1
  if [ "$hok" = 0 ]; then
    shape=$(printf '%s\n' "${NP_SHAPE:-$NP_CORE}" | vbw_sha256) || return $?
  fi
  # Check files edited since the approval wait: the build goes on, the one approval comes before proof.
  # (contract_waiting_with, asking the consent file once for the hash and once for the shape, not again for what it holds.)
  if [ "$hok" = 1 ]; then
    waiting=
    wok=1
  elif consent_has shape "$shape"; then
    if cls=$(contract_classify "$slim"); then
      waiting=$(printf '%s\n' "$cls" | sed -n "s/^W"$'\t'"//p") || return $?
      wok=1
      # Check files that only had lines added are not waiting: the proof judges them with the approved content (R269).
      added=$(printf '%s\n' "$cls" | sed -n "s/^A"$'\t'"//p" | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") | {file: .[0], lines: (.[1] | tonumber)})') || return $?
    fi
  fi
  if [ "$wok" = 1 ] && commands_approved "$slim"; then approved=true; fi
  # An unapproved contract that approval would refuse is not offered for approval (R171).
  [ "$approved" = true ] || problems=$(approve_problems "$record" "$NP_PROBLEMS" "$NP_FILES") || return $?
  next_code_changed "$slim" "$NP_TREE" "$NP_HEAD" && changed=true
  # A VBW 1 plan not yet converted (docs/convert.md).
  [ -d "$VBW_ROOT/.vbw-planning" ] && ! printf '%s' "$slim" | jq -e 'has("converted") or .project.legacy.choice == "fresh"' > /dev/null && legacy=true
  # Tracked files, and of those the code: outside .vbw/ and not documentation (is_doc).
  # The same listing gives the wave rule's workspace input (R315, lib/workspace.sh): the tracked
  # files that matter, no process of its own.
  mf=$(next_manifests) || return $?
  counts=$(git -C "$VBW_ROOT" ls-files -z 2> /dev/null | jq -Rsc --slurpfile mf <(printf '%s' "$mf") --slurpfile facts <(printf '%s' "$NP_FACTS") "$VBW_JQ_DEFS"'[split("\u0000")[] | select(length > 0)] as $t
    | ws_base($mf; $facts[0].workspace_files) as $b
    | ($t | {tracked: length, code: ([.[] | select((startswith(".vbw/") or is_doc) | not)] | length)}),
      ($b + {tracked: [$t[] | ws_keep($b)]})') || return $?
  ws=${counts#*$'\n'}
  counts=${counts%%$'\n'*}
  # The profile's effort table; a wrong table stops here, before any answer.
  effort=$(effort_table "$NP_PROFILE" "$NP_EFFORTS") || exit 1
  pfile=$(interview_private_input) || return $?
  holder=$(next_holder "$NP_LEASE_SESSION") || return $?
  # What each pass covered: the digests of the phases (the saved results folders count only while the contract naming them is approved), the passes
  # a VBW update settles, and this clone's cache; lib/qa.jq judges them below.
  # shellcheck disable=SC2034  # read by qa_digests and qa_settle
  if [ "$wok" = 1 ] && [ -n "$NP_LISTING_RES" ]; then QA_PRE_LISTING=$(printf '%s' "$NP_LISTING_RES" | jq -r '.[]') || return $?; else QA_PRE_LISTING=$(printf '%s' "$NP_LISTING" | jq -r '.[]') || return $?; fi
  # shellcheck disable=SC2034  # read by qa_digests and qa_settle
  QA_PRE_CLOSURE=$NP_CLOSURE QA_PRE_SETTLE=$NP_SETTLE
  digests=$(qa_digests "$record") || return $?
  # No pass to settle (the pass says so): nothing for qa_settle to read or write, and this clone's cache is read once, below.
  [ "$NP_SETTLE" = '[]' ] || qa_settle "$record" "$digests" || return $?
  cachef=$(qa_cache_file) || return $?
  [ -f "$cachef" ] && [ -r "$cachef" ] || cachef=/dev/null
  # The last answer (a gate's since) and, while not approved, the last approved contract (a re-approval).
  [ -f "$VBW_RUNTIME/next.json" ] && prev="$VBW_RUNTIME/next.json"
  [ "$approved" = true ] || [ ! -f "$VBW_RUNTIME/approved-contract.json" ] || adoc="$VBW_RUNTIME/approved-contract.json"
  local note="${NP_NOTE:-}" hist runs
  [ -n "$note" ] || note=null
  hist=$(step_history_file) || return $?
  runs=""
  [ -z "$hist" ] || runs="${hist%/*}/run-times.json"
  # The history and the run times are read by the one run below (a file that is not there, or is not
  # readable, reads as none; one that is not the right JSON is none too, in the run).
  [ -f "$hist" ] && [ -r "$hist" ] || hist=/dev/null
  [ -f "$runs" ] && [ -r "$runs" ] || runs=/dev/null
  fixdone=$(next_fixdone) || return $?
  commit_failed=$(commit_failure_json) || vbw_die "commit_failure_json cannot be worked out: the standing commit failure is unreadable"
  session=$(vbw_session) || vbw_die "vbw_session cannot be worked out"
  out=$(printf '%s' "$record" | jq -cr --argjson fixjob "$fixdone" --argjson commit_failed "$commit_failed" --rawfile prev "$prev" --slurpfile approved_doc "$adoc" --argjson effort "$effort" --argjson tracked "$counts" --argjson ws "$ws" --argjson approved "$approved" --arg waiting "$waiting" --argjson added_to "$added" --arg problems "$problems" --arg contract "$hash" \
    --argjson code_changed "$changed" --argjson legacy "$legacy" --slurpfile in <(printf '%s' "$digests") --rawfile chraw "$cachef" --argjson fpv "$QA_FP_VERSION" --rawfile praw "$pfile" --arg session "$session" --arg holder "$holder" --argjson next_phase "$NP_NEXT_PHASE" --slurpfile tiers "$VBW_LIB/tiers.json" --slurpfile mf <(printf '%s' "$mf") \
    --argjson want_step "${NP_WANT_STEP:-0}" --argjson want_road "${NP_WANT_ROAD:-0}" --slurpfile note <(printf '%s' "$note") \
    --rawfile hraw "$hist" --rawfile rraw "$runs" \
    "$VBW_JQ_INCLUDE$INTERVIEW_DEFS"'(interview_view(interview_private($praw))) as $profile
    | ([$chraw | try fromjson catch null | if type == "object" then . else null end]) as $ch
    | ([$hraw | try fromjson catch null | select(type == "object" and (.steps | type) == "array")]) as $h
    | ([$rraw | try fromjson catch null | select(type == "object" and (.runs | type) == "object")]) as $runs
    | '"$VBW_JQ_BODY$VBW_QA_DEFS$(qa_prog_defs)$VBW_STEP_DEFS$VBW_STEP_SIZE_DEFS$(road_expect_defs)$NEXT_PACKS_DEFS$RED_FIRST_DEFS"'. as $work | [qa_prog($in[0]; $ch[0])] as $qa
    | def next_prog:
'"$(cat "$VBW_LIB/next.jq")"'
;
    (try next_prog catch {error: tostring}) as $n
    | (($n | has("error")) | not) as $ok
    | ($note[0] // {}) as $nn
    # The running build counts a plan done during the step as the run started it (R191.36, D438).
    | [$work | if $nn.kind == "build" then .plans |= map(if .status == "done" and (.id as $i | any($nn.ids[]?; . == $i)) then .status = "building" else . end) else . end] as $rec
    | [$n] as $next
    | def road_prog:
'"$(cat "$VBW_LIB/road.jq")"'
;
    {next: $n, qa: $qa[0], packs: (if $want_step == 1 then ($work | plan_packs) else [] end),
       size: (if $want_step == 1 and $ok then
                (($n.action) as $a
                 | (if $a == "build" then ["build", $n.detail.plans] elif $a == "fix" then ["fix", $n.detail.fixes]
                    elif $a == "qa" then ["qa", $n.detail.phases] elif $a == "plan" or $a == "approve" then ["plan", []] else null end) as $ks
                 | if $ks == null then null else ($work | try step_size_prog($ks[0]; $ks[1]) catch null) end)
              else null end),
       road: (if $want_road == 1 and $ok then (try (null | road_prog) catch null) else null end)} as $o
    # What the shell takes from the answer, one value to a line: the reason it cannot be judged (a JSON
    # string, "" when it can: a plan that names a plan or phase that is not there, then an error of the
    # judgment itself), the answer, its parts, and the size of a plan step with one more requirement.
    | ($qa[0].problems // []) as $qp
    | (if ($qp | any(.[]; contains("does not exist"))) then ($qp | join("; ")) elif ($n | has("error")) then $n.error else "" end | tojson),
      ($o | {next, size, road, packs, hash: $contract}),
      $n,
      (if $o.size == null then "" else ($o.size | tojson) end),
      ($o.road | tojson),
      ($n.action // ""),
      (if $n.action == "approve" and ($o.size | type) == "object" then ($o.size | .reqs += 1 | tojson) else "" end),
      "."') || return $?
  # The lines: what cannot be judged (stops here), the answer, the answer proper, the size, the road, the action, the replan size.
  die=${out%%$'\n'*}
  out=${out#*$'\n'}
  if [ "$die" != '""' ]; then vbw_die "$(printf '%s' "$die" | jq -r '.')"; fi
  ND_OUT=${out%%$'\n'*}
  out=${out#*$'\n'}
  ND_NEXT=${out%%$'\n'*}
  out=${out#*$'\n'}
  ND_SIZE=${out%%$'\n'*}
  out=${out#*$'\n'}
  ND_ROAD=${out%%$'\n'*}
  out=${out#*$'\n'}
  ND_ACTION=${out%%$'\n'*}
  out=${out#*$'\n'}
  ND_REPLAN_SIZE=${out%%$'\n'*}
}

# The jq definitions of the stack packs (docs/packs.md): a pattern without a slash matches a
# file's basename, one with a slash the whole path; * matches within one path segment. $mf is
# the manifests. Defined here because next_decide's one pass over the record computes the plans'
# packs (R249): next_with_root adds only what the plan action's tracked files select.
NEXT_PACKS_DEFS='def pack_rx: split("*") | map(gsub("(?<c>[^A-Za-z0-9_])"; "\\\(.c)")) | join("[^/]*") | "^" + . + "$";
  # The patterns of each pack as two expressions, built once: the basename ones and the whole-path ones (a pattern with a slash).
  def pack_sets: [$mf[] | {name, base: ([.patterns[] | select(contains("/") | not) | pack_rx] | join("|")), path: ([.patterns[] | select(contains("/")) | pack_rx] | join("|"))}];
  def packs_with($sets; $files): [$sets[] | . as $k | select(($k.base != "" and any($files[]; split("/") | last | test($k.base))) or ($k.path != "" and any($files[]; test($k.path)))) | .name];
  def packs_of($files): packs_with(pack_sets; $files);
  def plan_packs: pack_sets as $sets | [.plans[]? | {id, phase, p: packs_with($sets; .files // [])} | select(.p | length > 0)];
'

# next_tracked NEXT: the project's tracked files (git ls-files -z) at the plan action, where no
# plan exists yet for the Lead's pack; nothing otherwise. The answer's text is a cheap
# prefilter: the jq program checks the action itself.
next_tracked() {
  case $1 in *'"action":"plan"'*) git -C "$VBW_ROOT" ls-files -z 2> /dev/null || : ;; esac
}

# next_with_root NEXT DECIDED: the command's --json answer: NEXT with the project folder (vbw
# root) and, for a project with a match, the packs of its plans, phases and files. DECIDED is
# next_decide's answer, holding the plans' packs; no record reaches this call. A pack file is
# read only for its manifest. A project with no match gets neither packs nor packs_root.
next_with_root() {
  local mf sk=""
  # shellcheck source=workspace.sh
  . "$VBW_LIB/workspace.sh"
  mf=$(next_manifests) || return $?
  # The granted skills (R320), at the plan action only and only in this answer: the kept one holds none.
  case $1 in
    *'"action":"plan"'*)
      # shellcheck source=skills.sh
      . "$VBW_LIB/skills.sh"
      sk=$(skills_granted_json "$NP_SLIM") || exit $?
      ;;
  esac
  [ -n "$sk" ] || sk=null
  # The skills of the plans a build or fix step serves (R321), with their texts: only in this answer too.
  local dl=""
  case $1 in
    *'"action":"build"'* | *'"action":"fix"'*)
      # shellcheck source=skills.sh
      . "$VBW_LIB/skills.sh"
      dl=$(skills_delivery_json "$1" "$NP_SKILLED" "$(printf '%s' "$NP_SLIM" | jq -c '.settings.skills // []')") || exit $?
      ;;
  esac
  [ -n "$dl" ] || dl=null
  printf '%s\n' "$1" | jq -c --argjson sk "$sk" --slurpfile dl <(printf '%s' "$dl") --arg root "$VBW_ROOT" --arg pr "$VBW_PLUGIN" --slurpfile mf <(printf '%s' "$mf") --slurpfile o <(printf '%s' "$2") --rawfile tracked <(next_tracked "$1") \
    "$NEXT_PACKS_DEFS"'($o[0].packs // []) as $pl
    | . + {root: $root}
    | (if $sk == null or .action != "plan" then . else . + {skills: {granted: $sk}} end)
    | (if $dl[0] == null then . else . + {skills: $dl[0]} end)
    | (if .action == "plan" then packs_of($tracked | split("\u0000") | map(select(. != ""))) else [] end) as $tp
    | {plans: ($pl | map({(.id): .p}) | add // {}),
       phases: ($pl | group_by(.phase) | map({(.[0].phase): ([.[].p[]] | unique)}) | add // {}),
       project: (([$pl[].p[]] + $tp) | unique)} as $k
    | if ($k.project | length) == 0 then . else . + {packs: ($k | with_entries(select(.value | length > 0))), packs_root: ($pr + "/packs")} end'
}

cmd_next() {
  vbw_require_project
  local next record step road hint replan ap out main=0 session unfinished
  [ "${FUNCNAME[1]:-main}" != main ] || main=1
  # A record commit that failed (R287): one more try through the project's hooks before the answer.
  [ "$main" != 1 ] || commit_failure_retry
  next_prepare || exit $?
  # Only the command asks for the step and the road (below): their size and sums are worked
  # out in the same run that judges the answer, from the live step's note.
  if [ "$main" = 1 ]; then
    # shellcheck source=steps.sh
    . "$VBW_LIB/steps.sh"
    # shellcheck source=sessions.sh
    . "$VBW_LIB/sessions.sh"
    # shellcheck source=plan-run.sh
    . "$VBW_LIB/plan-run.sh"
    NP_NOTE=$(step_live_note "$NP_LEASE_RUN") || exit $?
    NP_WANT_STEP=1 NP_WANT_ROAD=1
  fi
  next_judge || exit $?
  out=$ND_OUT next=$ND_NEXT
  # The step to run, with its end time and the sentence to say (R190, D425), and the
  # road, the end of the milestone (R191, D438). Only the command asks for them: a
  # caller inside the kernel (the Stop hook's gate, ship, the loop) never pays for
  # the proof's reuse plan and keeps the road of the previous answer, so the
  # status line and Mission Control keep the last vbw next's road.
  if [ "$main" = 1 ]; then
    # The working record stands for the record in all of it; a proof's reuse plan reads the slim record.
    record=$NP_WORK
    # shellcheck disable=SC2034  # read by step_next
    NP_STEP_SIZE=$ND_SIZE
    # shellcheck disable=SC2034  # read by steps.sh
    NP_REPLAN_SIZE=$ND_REPLAN_SIZE
    # The proof's reuse plan works from the slim record and the contract's hash the answer already has (R329);
    # it reads the record itself only for what the slim form cannot give (steps.sh step_proof_units_plan).
    # shellcheck disable=SC2034  # read by steps.sh
    STEP_PLAN_HASH=
    # shellcheck disable=SC2034  # read by steps.sh
    [ "$ND_ACTION" != prove ] || STEP_PLAN_HASH=$ND_HASH
    step=$(step_next "$record" "$next" "$NP_SLIM" "$ND_ACTION") || exit $?
    # What a yes to a suggestion that adds a requirement costs at the approval (R229).
    replan='' ap=0
    if [ "$ND_ACTION" = approve ]; then replan=$(step_replan_say "$record") || exit $?; ap=1; fi
    # The /rename hint (D444): once per clone, only for the command.
    session=$(vbw_session) || vbw_die "vbw_session cannot be worked out"
    hint=$(sessions_rename_hint "$session" "$VBW_ROOT" "${VBW_ROOT##*/}") || exit $?
    # A plan done that did not finish (R348): its marker, left by a process that is gone, says so; the answer names it and how to run it again.
    unfinished=$(plan_done_reports unfinished) || exit $?
    # The step and the road, the replan sentence, the hint and the unfinished plans: one run (R367), in this order.
    next=$(printf '%s' "$next" | jq -c --argjson step "$step" --argjson road "${ND_ROAD:-null}" --arg approve "$ap" --arg r "$replan" --arg hint "$hint" --arg u "$unfinished" '
      . + {step: $step, road: $road}
      | (if $approve == "1" then .detail.replan = $r else . end)
      | . + {rename_hint: (if $hint == "" then null else $hint end)}
      | ($u | split("\n") | map(select(length > 0))) as $l
      | if ($l | length) == 0 then . else . + {unfinished: $l, instruction: (.instruction + " Unfinished: " + ($l | join("; ")) + ".")} end') || exit $?
  else
    road=$(jq -c '.road // empty' "$VBW_RUNTIME/next.json" 2> /dev/null) || road=
    [ -z "$road" ] || next=$(printf '%s' "$next" | jq -c --argjson road "$road" '. + {road: $road}')
    # A caller inside the kernel does not tell the router's amendments: the kept answer holds the ones already told (R250, D586).
    next=$(printf '%s' "$next" | jq -c --slurpfile p <(cat "$VBW_RUNTIME/next.json" 2> /dev/null || true) '.amendments = [] | .amendments_seen = (($p[0] // {}).amendments_seen // [])') || exit $?
  fi
  # The status line shows the last answer (docs/statusline.md).
  printf '%s\n' "$next" > "$VBW_RUNTIME/next.json.$$" && mv "$VBW_RUNTIME/next.json.$$" "$VBW_RUNTIME/next.json"
  if [ "${1:-}" = "--json" ]; then
    # The project folder (vbw root), for the workflows' args: agents of a session started in a
    # subfolder work there. Only in the command's answer: the kept one, and what a caller inside
    # the kernel builds from it (the loop's step note), hold no path, so a copy of the project
    # never points back at it.
    if [ "${FUNCNAME[1]:-main}" = main ]; then
      next_with_root "$next" "$out"
    else
      printf '%s\n' "$next"
    fi
  else
    printf '%s\n' "$next" | jq -r '"\(.action)\(if .gate then " (needs you)" else "" end): \(.instruction)",
      (.added_to[]? | "check file \(.file): \(.lines) \(if .lines == 1 then "line" else "lines" end) added since the approval; the proof judges it with the approved content until they are approved at the next gate")'
  fi
}

# True when the project's files differ from the ones the last proof saw: the
# working folder (vbw_code_tree: content, so committing VBW's record never
# makes evidence stale) or the committed code the checks ran on (head: an edit
# proved while uncommitted and committed later was never proved). No evidence
# counts as no change: the evidence is already stale for lack of a proof.
next_code_changed() {
  local proved head now
  # RECORD [TREE HEAD]: vbw next hands the evidence's tree and head from its pass (R367), no jq to take them out.
  if [ "$#" -ge 3 ]; then
    proved=$2 head=$3
  else
    proved=$(printf '%s' "$1" | jq -r '.evidence.tree // empty') || return 0
    head=$(printf '%s' "$1" | jq -r '.evidence.head // empty') || return 0
  fi
  [ -n "$proved" ] || return 1
  vbw_code_tree_into now || return 0
  [ "$now" = "$proved" ] || return 0
  [ -n "$head" ] || return 1
  vbw_head_tree_into now || return 0
  [ "$now" != "$head" ]
}
