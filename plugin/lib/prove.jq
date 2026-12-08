# vbw prove: fold one run into the record (docs/proof.md). Input: the record.
# Args: $ev and $cur (slurped, so [evidence object] and [qa_combined]: handed over files, not the command line), $cap (fix attempt cap), $at (the time). VBW_JQ_DEFS prepended.

def ok: .status == "pass";

$ev[0] as $ev
| $cur[0] as $cur
| . as $r
| ($ev.checks) as $checks
| ([ .requirements[] | select(.proof == "auto") | .id as $id
    | [$r.checks[] | select(.req == $id) | .id] as $ids
    | select($ids | length > 0)
    # An awaited check not run yet (R250): the requirement stays as it is and no fix opens.
    | (any($ids[]; $checks[.].awaiting // false) and all($ids[]; ($checks[.].awaiting // false) or ($checks[.] | ok))) as $aw
    # A main-session check left to the main session (R324): not run, never a pass, and no fix opens.
    | (any($ids[]; $checks[.].left // false) and all($ids[]; ($checks[.].left // false) or ($checks[.] | ok))) as $lf
    | { key: "req", target: $id, awaiting: $aw, left: $lf,
        pass: all($ids[]; $checks[.] | ok),
        built: (($aw | not) and ($lf | not) and all($r.plans[]; .status == "done" or (any(.reqs[]; . == $id) | not))),
        note: ([$ids[] | select($checks[.] | ok | not) | "\(.) \($checks[.].status)\(if $checks[.].exit != null then " (exit \($checks[.].exit))" else "" end)"] | join(", ")) } ]
  # A documentation-only requirement has no check: it is proven once its plans are done.
  + [ .requirements[] | select(.proof == "auto" and doc_only($r)) | .id as $id
      | select(all($r.plans[]; .status == "done" or (any(.reqs[]; . == $id) | not)))
      | {key: "req", target: $id, pass: true, built: true, note: ""} ])
  as $req_results
| [ $ev.commands | to_entries[] | select(.value.status != "skipped")
    | {key: "command", target: .key, pass: (.value | ok), built: all($r.plans[]; .status == "done"), note: "\(.key) \(.value.status)"} ]
  as $cmd_results

# A requirement that was proven and now fails raises its phases one step.
| [ .requirements[] | select(.status == "proven") | .id ] as $was_proven
| reduce ($req_results[] | select(.pass | not) | select(.target as $t | $was_proven | index($t))) as $t (.;
    escalate_phases([.phases[] | select(.reqs | index($t.target)) | .id]; null; "proven requirement \($t.target) failed"; $at))

# Requirements: proven when all their checks pass.
| .requirements |= map(. as $q
    | ([$req_results[] | select(.target == $q.id)][0]) as $res
    | if $res != null and ($res.left // false) then (if .status == "proven" then .status = "open" else . end)
      elif $res == null or ($res.awaiting // false) then . else .status = (if $res.pass then "proven" else "failing" end) end)

# Fixes: close on pass; open on a failure once the work is built (every plan
# serving the requirement, or every plan for a project command, is done: before
# that a failure is work in progress, not a defect); count a failed attempt
# after work.
#
# The test command's fix names the test files this proof saw fail (R317), so the fix round
# may edit one no check names; each later failing proof renews them, and a proof that
# named none leaves the fix's files as they were (never an empty list).
| ([($ev.test_files // {}) | to_entries[] | select(.value | ok | not) | .key] | sort) as $failing
| def with_files($i; $t):
    if $t.key == "command" and $t.target == "test" and ($failing | length) > 0 then .fixes[$i].files = $failing else . end;
  reduce ($req_results + $cmd_results)[] as $t (.;
    # QA's findings (source "qa") are QA's to close, and a restore its file's: passing
    # checks do not settle a deviation from the plan.
    ([.fixes | to_entries[] | select(.value[$t.key] == $t.target and (.value.source // "") != "qa" and (.value | has("restore") | not)
        and (.value.status | IN("open","fixed","escalated"))) | .key][0]) as $i
    | if $t.pass then
        (if $i != null then .fixes[$i].status = "closed" else . end)
      elif $i == null and ($t.built | not) then .
      elif $i == null then
        .fixes += [{id: next_fix_id, ($t.key): $t.target, attempts: 0, status: "open", note: $t.note}
          + (if $t.key == "command" and $t.target == "test" and ($failing | length) > 0 then {files: $failing} else {} end)]
      elif .fixes[$i].status == "fixed" then
        .fixes[$i].attempts += 1
        | .fixes[$i].note = $t.note
        | with_files($i; $t)
        | .fixes[$i].status = (if .fixes[$i].attempts >= $cap then "escalated" else "open" end)
        | .fixes[$i] as $fx
        | escalate_phases([.phases[] | select($fx.req != null and (.reqs | index($fx.req))) | .id]; null; "fix \($fx.id) needs a second round"; $at)
      else .fixes[$i].note = $t.note | with_files($i; $t) end)

# A restore (vbw fix restore) closes once its file is as its plan left it; one a fix
# round worked whose file still deviates counts a failed attempt and opens again.
| ([($ev.deviations // [])[].file]) as $still
| .fixes |= map(if has("restore") and (.status | IN("open","fixed")) then
    (if (.restore | IN($still[]) | not) then .status = "closed"
     elif .status == "fixed" then .attempts += 1 | .status = (if .attempts >= $cap then "escalated" else "open" end)
     else . end)
  else . end)

# A passing full test command settles a fix opened for a failing quick command.
| if $ev.full == true and (($ev.commands.test // {}) | ok) then
    .fixes |= map(if .command == "quick" and (.status | IN("open","fixed","escalated")) then .status = "closed" else . end)
  else . end

| .evidence = $ev
| finish_phases($cur)
