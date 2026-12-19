#!/usr/bin/env bash
# vbw mutate (docs/proof.md): the mutation check of one rule or one task. A Dev
# breaks the plan's own code on purpose, then:
#   vbw mutate PLAN Rn.k WHAT FILE...                 rule k of requirement Rn
#   vbw mutate PLAN Rn.k --queue WHAT FILE...         the same, queued to run side by side (mutate-queue.sh)
#   vbw mutate PLAN --run                             every queued break of PLAN, side by side
#   vbw mutate PLAN taskK [--check ID]... WHAT FILE...   task K of the plan
#   vbw mutate PLAN taskK --none --by PLAN2 TARGET    nothing to break in task K: PLAN2's break of TARGET caught it (R338)
#   vbw mutate PLAN taskK --none --reads              nothing to break in task K: no check reads a file its commits changed (R338)
#   vbw mutate PLAN Rn.k --none REASON                the rule's check reads nothing the plans build (R203)
# The broken bytes are copied to a set-aside folder in .vbw/runtime and the
# working copy is never touched (R265): the Dev edits the break out. The target's
# checks run in a proof copy of HEAD, unbroken and then with the set-aside bytes.
# The result is recorded under the plan (.plans[].mutations) with one sha-256 per
# broken file (digests), which the contract does not hold; the same bytes twice at
# one commit are refused as a break not edited out. A break no check notices is a
# survivor: exit 1.

# Every library is loaded by the function that runs its code (R372): a command that never calls it never opens it.

# mutate_usage: the forms, as the message of a refusal that names the next step.
mutate_usage() {
  vbw_die "$1
usage: vbw mutate PLAN Rn.k [--queue] WHAT FILE... | PLAN --run | PLAN taskK [--check ID]... WHAT FILE... | PLAN taskK --none --by PLAN2 TARGET | PLAN taskK --none --reads | PLAN Rn.k --none REASON"
}

# MUTATE_TASK_NONE: the two ways a task's nothing-to-break claim is made (R338), as the message of a refusal.
MUTATE_TASK_NONE="a task's --none takes evidence VBW checks, never a reason alone: --by PLAN2 TARGET (a break of PLAN2's rule Rn.k or taskK that was recorded red) or --reads (no check of the plan's requirements reads a file the task's commits changed)"

# mutate_put ASIDE COPY FILE...: COPY (a proof copy of HEAD) gets the broken bytes of
# each FILE from the set-aside folder ASIDE, or loses it where the break deleted it.
mutate_put() {
  local aside="$1" copy="$2" f
  shift 2
  [ -n "$copy" ] || return 1
  for f in "$@"; do
    # shellcheck disable=SC2115 # $copy is checked non-empty above
    rm -rf "$copy/$f"
    if [ -e "$aside/files/$f" ] || [ -L "$aside/files/$f" ]; then
      mkdir -p "$copy/$(dirname "$f")"
      cp -pP "$aside/files/$f" "$copy/$f"
    fi
  done
  # Newer than every file in the copy, so a build that decides by file times remakes it.
  vbw_stamp_newer "$copy" "$@"
}

# mutate_digest FILE: the sha-256 of what FILE holds in the working copy ("absent" when
# it is not there; a symlink counts by its target text).
mutate_digest() {
  if [ -L "$1" ]; then
    readlink "$1" | vbw_sha256
  elif [ -e "$1" ]; then
    vbw_sha256 < "$1"
  else
    printf 'absent\n'
  fi
}

# mutate_digests FILE...: [{file, sha256}] sorted by file, as JSON (R286: a path never shares a
# record line with a digest).
mutate_digests() {
  local f
  for f in "$@"; do
    printf '%s\n%s\n' "$f" "$(mutate_digest "$f")"
  done | jq -R . | jq -sc '[range(0; length; 2) as $i | {file: .[$i], sha256: .[$i + 1]}] | sort_by(.file)'
}

# mutate_same_bytes PLAN TARGET HEAD TREE BYTESUM RECORD: refuse a break whose digests equal an
# earlier break's of the plan on the same committed code, recorded or queued: the Dev did not edit
# the earlier break out. The same code is the same tree (each submodule at its own HEAD) where the
# earlier break carries one, else the same commit, as a queued break is judged; a recorded break
# run under another contract (a check's definition changed since) is not the same run. One line,
# naming that break's target and time; nothing runs or is recorded.
mutate_same_bytes() {
  local plan="$1" target="$2" head="$3" tree="$4" bytesum="$5" record="$6" hit='' e m names c
  # shellcheck source=contract.sh
  . "$VBW_LIB/contract.sh"
  # shellcheck source=mutate-queue.sh
  . "$VBW_LIB/mutate-queue.sh"
  c=$(contract_hash "$record") || c=''
  hit=$(printf '%s' "$record" | jq -L "$VBW_LIB" -r --arg p "$plan" --arg h "$head" --arg t "$tree" --arg c "$c" --argjson d "$bytesum" 'include "record-schema";
    [.plans[] | select(.id == $p) | (.mutations // [])[]
     | select((if has("tree") then .tree == $t else .head == $h end) and ((.digests // null) | digests_list) == $d
         and (if has("contract") and $c != "" then .contract == $c else true end))
     | "\(if has("rule") then "\(.rule.req).\(.rule.k)" else "task\(.task)" end) \(.at)"] | last // empty')
  if [ -z "$hit" ]; then
    while IFS= read -r e; do
      [ -n "$e" ] || continue
      m=$(jq -L "$VBW_LIB" -r --arg h "$head" --arg t "$tree" --argjson d "$bytesum" 'include "record-schema"; select((if has("tree") then .tree == $t else .head == $h end) and ((.digests // null) | digests_list) == $d) | "\(.target) \(.at // "") (queued)"' "$e/meta.json")
      [ -z "$m" ] || hit=$m
    done < <(mutate_queue_entries "$plan")
  fi
  [ -z "$hit" ] || {
    names=$(printf '%s' "$bytesum" | jq -r 'map(.file) | join(", ")')
    vbw_die "$target holds the same bytes of $names as the break $hit: the break was not edited out of the file; edit it out, make a different break, then run vbw mutate again"
  }
}

# mutate_clean COPY FILE...: the files back to their last commit in COPY (removed when HEAD has none),
# each from its own repository (a submodule's file from the submodule, in its folder of COPY).
mutate_clean() {
  local copy="$1" f r rel i=0
  shift
  [ -n "$copy" ] || return 1
  vbw_repos "$@"
  for f in "$@"; do
    r=${VBW_REPO_OF[$i]}
    i=$((i + 1))
    vbw_rel "$r" "$f"
    rel=$VBW_REL
    # shellcheck disable=SC2115 # $copy is checked non-empty above
    rm -rf "$copy/$f"
    if git -C "$VBW_ROOT${r:+/$r}" cat-file -e "HEAD:$rel" 2> /dev/null; then
      git -C "$VBW_ROOT${r:+/$r}" archive HEAD -- "$rel" | tar -x -C "$copy${r:+/$r}" || vbw_die "cannot reset $f in the proof copy"
    fi
  done
  # Newer than the broken build, so the next unbroken run rebuilds the clean code.
  vbw_stamp_newer "$copy" "$@"
}

# mutate_ensure_run RECORD CHECK: CHECK's last recorded run in the clone's run store, used only
# while current (proofreuse_current, a failed run too). With no run, or a stale one, the check runs
# once in a clean copy of the committed code with read tracking on, said before it starts (R295),
# and that run is stored as vbw prove would store it. Sets PROOFREUSE_STORE (the store after it) and
# MUTATE_RAN (1 when it ran). Called directly, never in $(...).
mutate_ensure_run() {
  local record="$1" check="$2" tree fp noreads res
  MUTATE_RAN=0
  # shellcheck source=checks.sh
  . "$VBW_LIB/checks.sh"
  # shellcheck source=proofcopy.sh
  . "$VBW_LIB/proofcopy.sh"
  # shellcheck source=proofreuse.sh
  . "$VBW_LIB/proofreuse.sh"
  # shellcheck source=reads.sh
  . "$VBW_LIB/reads.sh"
  checks_begin "$record"
  PROOFREUSE_STORE=$(proofreuse_store_read)
  tree=$(vbw_head_tree) || vbw_die "cannot fingerprint the committed code"
  fp=$(proofreuse_check_fp "$record" "$check")
  if proofreuse_current "check:$check" "$fp" "$tree" "$record" > /dev/null; then
    :
  else
    # Said before the check starts (R295): the run can take long, and it is never silent.
    printf '%s\n' "running $check to record which files it reads, so later proofs know which changes can reach it"
    noreads=$(reads_probe "$VBW_RUNTIME" 2>&1) || true
    proofcopy_create_slots 1
    res=$(checks_run_all "$record" "$check")
    proofcopy_release
    res=$(printf '%s' "$res" | jq -c --argjson off "$([ -n "$noreads" ] && echo true || echo false)" "$PROVE_FLAT")
    proofreuse_save "$record" "$res" '{}' "$tree" "$(vbw_now)"
    MUTATE_RAN=1
    PROOFREUSE_STORE=$(proofreuse_store_read)
  fi
  checks_end
}

# mutate_docs_judge PLAN REQ K CHECK RECORD (R342): what a docs plan owes rule REQ.K, judged from the
# check's recorded read list (mutate_ensure_run ran first). Prints {lines, waits, selfs} as JSON, or
# {} when the plan is not a docs plan or the list cannot vouch (none, or read through git). Every
# file or folder read is a protected check file (a line), a file of a done plan of the requirement
# (a line), a file of a plan not done whose recorded red break covers the rule (a line), or a file of
# a plan not done whose breaks do not cover it (waits: that plan); one the docs plan owns is selfs.
mutate_docs_judge() {
  local plan="$1" req="$2" rk="$3" check="$4" record="$5"
  printf '%s' "$record" | jq -c --arg p "$plan" --arg q "$req" --argjson rk "$rk" --arg id "$check" --slurpfile st <(printf '%s' "$PROOFREUSE_STORE") '
    def fcov($f): . as $x | $x == $f or $x == "*" or (($x | endswith("/")) and ($f | startswith($x)));
    def dcov($d): . as $x | $x == $d or $x == "*" or $x == ($d + "/")
      or (($x | endswith("/")) and (($d + "/") | startswith($x)))
      or ((if ($x | test("/")) then ($x | sub("/[^/]*$"; "")) else "." end) == $d);
    $st[0].runs["check:" + $id] as $e
    | (.plans[] | select(.id == $p)) as $me
    | if $me.role != "docs" or $e == null or ($e.reads | type) != "array" or $e.git == true then {}
      else
        "\($q).\($rk)" as $k
        | ([.checks[] | (.files // [])[]] | unique) as $prot
        | [.plans[] | select((.reqs | index($q) != null) and .id != $p)] as $oth
        | (($e.reads | map({n: ., d: false})) + ([($e.dirs // [])[] | if type == "object" then .path else . end] | map({n: ., d: true}))) as $items
        | [$items[] | . as $i
            | ([$oth[] | select(any(.files[]; if $i.d then dcov($i.n) else fcov($i.n) end))]) as $own
            | if ($i.d | not) and ($prot | index($i.n)) != null then {line: "\($k): \($i.n) is a protected check file; \($p) needs no break of it"}
              elif ($own | length) > 0 then
                ([$own[] | select(.status != "done" and ((.mutations // []) | any(.rule == {req: $q, k: $rk} and .result == "red") | not)) | .id]) as $w
                | if ($w | length) > 0 then {wait: $w, n: $i.n}
                  else {line: ("\($k): \($i.n) (\($own | map(.id) | join(", "))): "
                    + ([$own[] | if .status == "done" then "\(.id), which is done" else "\(.id)'"'"'s recorded break covers it" end] | join("; "))
                    + "; \($p) needs no break of it")} end
              elif any($me.files[]; if $i.d then dcov($i.n) else fcov($i.n) end) then {self: $i.n}
              else empty end] as $r
        | {lines: [$r[] | .line // empty], waits: ([$r[] | .wait // empty] | add // [] | unique), wfiles: [$r[] | select(.wait) | .n], selfs: [$r[] | .self // empty]}
      end'
}

# mutate_docs_say PLAN REQ K VERDICT: the docs plan's refusal for a wait or a file it builds itself
# (R342); nothing otherwise.
mutate_docs_say() {
  local plan="$1" req="$2" rk="$3" v="$4"
  printf '%s' "$v" | jq -r --arg p "$plan" --arg k "$req.$rk" '
    if (.waits // []) | length > 0 then
      "\($k) waits for \(.waits | join(", ")): the check reads \(.wfiles | join(", ")), code \(.waits | join(", ")) builds and has not broken the rule; \($p) waits for that break\nNext: once \(.waits | join(", ")) recorded a red break of \($k), run vbw mutate \($p) \($k) --none \"<why the documentation needs no break of it>\""
    elif (.selfs // []) | length > 0 then
      "\($k): the check reads \(.selfs | join(", ")), a file \($p) builds: break the rule in it (vbw mutate \($p) \($k) WHAT FILE)"
    else empty end'
}

# mutate_rule_none PLAN REQ K RULEDOC CHECK RECORD REASON: vbw mutate PLAN Rn.k --none REASON
# (R203). The rule's check is judged by its last recorded run in the clone's run
# store, used only while current (proofreuse_current, a failed run too). With no
# run, or a stale one, the check runs once in a clean copy of the committed code
# with read tracking on and that run is stored as vbw prove would store it. The
# command never judges a list it did not record and never derives one from file names.
mutate_rule_none() {
  local plan="$1" req="$2" rk="$3" ruledoc="$4" check="$5" record="$6" reason="$7"
  local head verdict ranmsg=''
  head=$(git rev-parse HEAD 2> /dev/null) || vbw_die "the project has no commit yet"
  mutate_ensure_run "$record" "$check"
  [ "$MUTATE_RAN" = 0 ] || ranmsg="ran $check once to record its read list"
  # A docs plan is judged by what its check reads (R342); an answer with no line falls to the usual judgement.
  local dj dsay
  dj=$(mutate_docs_judge "$plan" "$req" "$rk" "$check" "$record")
  dsay=$(mutate_docs_say "$plan" "$req" "$rk" "$dj")
  [ -z "$dsay" ] || vbw_die "$dsay"
  if [ "$(printf '%s' "$dj" | jq '(.lines // []) | length')" -gt 0 ]; then
    [ -z "$ranmsg" ] || printf '%s\n' "$ranmsg"
    record_update '(.plans[] | select(.id == $p)).mutations += [{rule: {req: $q, k: $k}, none: $why, at: $at, head: $h}]' \
      --arg p "$plan" --arg q "$req" --argjson k "$rk" --arg why "$reason" --arg at "$(vbw_now)" --arg h "$head"
    printf '%s\n%s\n' "$(printf '%s' "$dj" | jq -r '.lines[]')" "$reason"
    return 0
  fi
  # The judgement: the run's read list against the files of every plan of the requirement, done or not.
  verdict=$(printf '%s' "$record" | jq -c --arg q "$req" --arg k "$req.$rk" --arg id "$check" --slurpfile st <(printf '%s' "$PROOFREUSE_STORE") '
    def fcov($f): . as $x | $x == $f or $x == "*" or (($x | endswith("/")) and ($f | startswith($x)));
    def dcov($d): . as $x | $x == $d or $x == "*" or $x == ($d + "/")
      or (($x | endswith("/")) and (($d + "/") | startswith($x)))
      or ((if ($x | test("/")) then ($x | sub("/[^/]*$"; "")) else "." end) == $d);
    def plural($n; $w): "\($n) \($w)" + (if $n == 1 then "" else "s" end);
    $st[0].runs["check:" + $id] as $e
    | [.plans[] | select(.reqs | index($q) != null)] as $pl
    | ($pl | map(select(.files | index("*") != null) | .id)) as $stars
    | if $e == null then {refuse: "\($k): \($id) has no recorded run: it did not run (vbw show contract lists check files waiting for approval)"}
      elif ($e.reads | type) != "array" then {refuse: "\($k): \($id) has no read list: the file system recorded none"}
      elif $e.git == true then {git: true, ok: "\($k) recorded: \($id) reads the project through git, so no read list can vouch for it; accepted on the reason, marked git and listed at the next gate"}
      else
        $e.reads as $rd
        | [($e.dirs // [])[] | if type == "object" then .path else . end] as $dr
        | [$rd[] as $f | {n: $f, p: [$pl[] | select(any(.files[]; fcov($f))) | .id]} | select(.p | length > 0)] as $fh
        | [$dr[] as $d | {n: $d, p: [$pl[] | select(any(.files[]; dcov($d))) | .id]} | select(.p | length > 0)] as $dh
        | def item: (.p - $stars) as $o | select($o | length > 0) | "\(.n) (\($o | join(", ")))";
          if ($fh | length) + ($dh | length) > 0 then
            ([$fh[] | item]) as $fi | ([$dh[] | item]) as $di
            | {refuse: ("\($k) is a rule its plans'"'"' code could break: \($id)"
                + (if ($fi | length) > 0 then " reads " + ($fi | join(", ")) elif ($di | length) == 0 then " reads files" else "" end)
                + (if ($di | length) > 0 then (if ($fi | length) > 0 then " and lists " else " lists " end) + ($di | join(", ")) else "" end)
                + (if ($stars | length) > 0 then "; " + ($stars | join(", ")) + (if ($stars | length) == 1 then " covers" else " cover" end) + " every file" else "" end)
                + ": break the rule in that code instead")}
          else {ok: "\($k) recorded: \($id) read \(plural($rd | length; "file")) and \(plural($dr | length; "folder")), none of them of \($q)'"'"'s plans (\($pl | map(.id) | join(", "))); a check that only tests whether a plan file exists is not detected"} end
      end')
  # A git-read excuse prints one line, so the notice of the one run joins it; every other answer prints it first.
  if [ -n "$ranmsg" ] && [ "$(printf '%s' "$verdict" | jq '.git == true')" != true ]; then
    printf '%s\n' "$ranmsg"
    ranmsg=''
  fi
  if [ "$(printf '%s' "$verdict" | jq 'has("refuse")')" = true ]; then
    vbw_die "$(printf '%s' "$verdict" | jq -r .refuse)"
  fi
  record_update '(.plans[] | select(.id == $p)).mutations += [{rule: {req: $q, k: $k}, none: $why, at: $at, head: $h} + (if $g then {git: true} else {} end)]' \
    --arg p "$plan" --arg q "$req" --argjson k "$rk" --arg why "$reason" --arg at "$(vbw_now)" --arg h "$head" \
    --argjson g "$(printf '%s' "$verdict" | jq '.git == true')"
  if [ "$(printf '%s' "$verdict" | jq '.git == true')" = true ]; then
    printf '%s%s (%s)\n' "${ranmsg:+$ranmsg; }" "$(printf '%s' "$verdict" | jq -r .ok)" "$reason"
  else
    printf '%s\n%s\n' "$(printf '%s' "$verdict" | jq -r .ok)" "$reason"
  fi
}

# mutate_task_by PLAN K PLAN2 TARGET RECORD: vbw mutate PLAN taskK --none --by PLAN2 TARGET (R338).
# Accepted only for a break of PLAN2's TARGET (a rule Rn.k or a taskN) that the record holds as
# red, judged by a check whose own code failed (its run, kept since R336), a check of a
# requirement PLAN serves, at the current contract. The entry names that break. Otherwise
# refused, naming what was looked for and what was found.
mutate_task_by() {
  local plan="$1" tk="$2" bplan="$3" btarget="$4" record="$5" c verdict
  local bkind=task bq='' bk
  printf '%s' "$record" | jq -e --arg p "$bplan" 'any(.plans[]; .id == $p)' > /dev/null || vbw_die "unknown plan $bplan: vbw show roadmap lists the plans"
  if [[ "$btarget" =~ ^R([0-9]+)\.([0-9]+)$ ]]; then
    bkind=rule bq="R${BASH_REMATCH[1]}" bk=$((10#${BASH_REMATCH[2]}))
  elif [[ "$btarget" =~ ^task([0-9]+)$ ]]; then
    bk=$((10#${BASH_REMATCH[1]}))
  else
    mutate_usage "$btarget is neither a rule (R1.2) nor a task (task1)"
  fi
  # shellcheck source=contract.sh
  . "$VBW_LIB/contract.sh"
  c=$(contract_hash "$record") || c=''
  verdict=$(printf '%s' "$record" | jq -c --arg p "$plan" --arg bp "$bplan" --arg bt "$btarget" --arg kind "$bkind" --arg q "$bq" --argjson k "$bk" --arg c "$c" '
    . as $r
    | ([.plans[] | select(.id == $p)][0].reqs) as $mine
    | ([.plans[] | select(.id == $bp)][0].mutations // []
       | map(select(if $kind == "rule" then (.rule.req == $q and .rule.k == $k) else (has("rule") | not) and .task == $k end))) as $all
    | ($all | map(select(has("none") | not))) as $real
    | ($real | map(select(.result == "red"))) as $red
    | ($red | map(. as $m | $m + {j: [($m.runs // {}) | to_entries[] | select(.value.status == "fail" and (($m.checks // {})[.key] == "red")) | .key]})) as $judged
    | ($judged | map(select(.j | length > 0))) as $failed
    | ($failed | map(select(any(.j[]; . as $i | any($r.checks[]; .id == $i and ((.req) as $x | $mine | index($x) != null)))))) as $served
    | ($served | map(select(.contract == $c))) as $cur
    | (if $kind == "rule" then "requirement \($q) (\($p) serves \($mine | join(", ")))" else "a requirement \($p) serves (\($mine | join(", ")))" end) as $want
    | if ($cur | length) > 0 then {ok: ($cur | last | .at)}
      else {refuse: ("looked for a break of \($bp) \($bt) recorded red by a check of \($want), at the current contract (\($c[0:12])); found "
        + (if ($all | length) == 0 then "no break of it"
           elif ($real | length) == 0 then "only a --none claim, which is no break"
           elif ($red | length) == 0 then "a survivor (no check noticed the break)"
           elif ($failed | length) == 0 then
             (if any($red[]; has("runs") | not) then "a break recorded before VBW kept each check'"'"'s run, so no check is shown to have judged it"
              else "a break whose checks did not fail by their own code (a timeout or a signal)" end)
           elif ($served | length) == 0 then "a break judged only by checks of \([$failed[].j[] | . as $i | $r.checks[] | select(.id == $i) | .req] | unique | join(", ")), which \($p) does not serve"
           else "a break recorded at an older contract" end))} end') \
    || vbw_die "cannot judge the break of $bplan $btarget"
  if [ "$(printf '%s' "$verdict" | jq 'has("refuse")')" = true ]; then
    vbw_die "task$tk of $plan: --by $bplan $btarget refused, because $(printf '%s' "$verdict" | jq -r .refuse)
Next: make that break (vbw mutate $bplan $btarget WHAT FILE...) and let it go red, or use --reads when no check reads what task $tk changed"
  fi
  local at
  at=$(printf '%s' "$verdict" | jq -r .ok)
  record_update '(.plans[] | select(.id == $p)).mutations += [{task: $k, none: $why, by: {plan: $bp, target: $bt, at: $bat}, at: $at}]' \
    --arg p "$plan" --argjson k "$tk" --arg why "caught by $bplan $btarget (recorded $at)" --arg bp "$bplan" --arg bt "$btarget" --arg bat "$at" --arg at "$(vbw_now)"
  printf 'task%s recorded: nothing to break: caught by %s %s (recorded %s)\n' "$tk" "$bplan" "$btarget" "$at"
}

# mutate_task_reads PLAN K RECORD: vbw mutate PLAN taskK --none --reads (R338). The files changed by
# the commits marked VBW-Plan: PLAN and VBW-Task: K (vbw commit --task K) are judged against the
# recorded read lists of every check of the requirements PLAN serves (the one run, with its notice,
# when a check has no current run). Accepted only when no check reads one of them; the entry keeps
# the files and the commit. A mark missing, or a list that cannot vouch (none, or the project read
# through git), refuses naming --by; so does a requirement only main-session checks test under a
# run lease (R324).
mutate_task_reads() {
  local plan="$1" tk="$2" record="$3" head ids id leased=0 HISTORY_ARGS=() commits=() h f files=() filesj verdict
  head=$(git rev-parse HEAD 2> /dev/null) || vbw_die "the project has no commit yet"
  # shellcheck source=mutate-queue.sh
  . "$VBW_LIB/mutate-queue.sh"
  mutate_leased "$record" && leased=1
  if [ "$leased" = 1 ]; then
    id=$(printf '%s' "$record" | jq -r --arg p "$plan" '. as $r | [.plans[] | select(.id == $p).reqs[] | select(. as $q
      | any($r.checks[]; .req == $q) and all($r.checks[] | select(.req == $q); .main == true))] | join(", ")')
    [ -z "$id" ] || vbw_die "$id of $plan is tested only by main-session checks, which an agent never runs, so their read lists cannot be judged here: use --by PLAN2 TARGET (a break of another plan), or leave it to the main session"
  fi
  ids=$(printf '%s' "$record" | jq -r --arg p "$plan" --argjson l "$leased" '(.plans[] | select(.id == $p).reqs) as $q
    | .checks[] | select(([.req] | inside($q)) and ($l == 0 or .main != true)) | .id')
  [ -n "$ids" ] || vbw_die "no check tests the requirements $plan serves, so no read list can vouch for task $tk: use --by PLAN2 TARGET"
  # shellcheck source=history.sh
  . "$VBW_LIB/history.sh"
  history_args
  while IFS= read -r h; do [ -z "$h" ] || commits+=("$h"); done < <(git log --format=%H --all-match --grep="^VBW-Plan: ${plan//./[.]}\$" --grep="^VBW-Task: $tk\$" "${HISTORY_ARGS[@]}" 2> /dev/null)
  [ ${#commits[@]} -gt 0 ] || vbw_die "no commit is marked for task $tk of $plan (vbw commit --task $tk $plan MESSAGE FILE... marks one), so no changed file can be judged: use --by PLAN2 TARGET, or commit the task's work with its mark"
  for h in "${commits[@]}"; do
    while IFS= read -r -d '' f; do files+=("$f"); done < <(git diff-tree -r --root --no-commit-id --name-only --no-renames -z "$h")
  done
  [ ${#files[@]} -gt 0 ] || vbw_die "the commits marked for task $tk of $plan changed no file: use --by PLAN2 TARGET"
  filesj=$(printf '%s\n' "${files[@]}" | jq -R . | jq -sc 'unique')
  for id in $ids; do mutate_ensure_run "$record" "$id"; done
  verdict=$(printf '%s' "$ids" | jq -R . | jq -sc --arg p "$plan" --arg k "$tk" --argjson files "$filesj" --slurpfile st <(printf '%s' "$PROOFREUSE_STORE") '
    def fcov($f): . as $x | $x == $f or $x == "*" or (($x | endswith("/")) and ($f | startswith($x)));
    def dir($f): if ($f | test("/")) then ($f | sub("/[^/]*$"; "")) else "." end;
    . as $ids
    | [$ids[] | . as $id | $st[0].runs["check:" + $id] as $e
       | if $e == null then {id: $id, cant: "has no recorded run"}
         elif ($e.reads | type) != "array" then {id: $id, cant: "has no read list: the file system recorded none"}
         elif $e.git == true then {id: $id, cant: "reads the project through git, so no read list can vouch for it"}
         else {id: $id, hit: ([$files[] | . as $f | select(any($e.reads[]; fcov($f)) or any(($e.dirs // [])[] | (if type == "object" then .path else . end); . == dir($f) or . == "*")) | $f])} end] as $j
    | if any($j[]; has("cant")) then
        {refuse: ("no read list can vouch for it: " + ([$j[] | select(has("cant")) | "\(.id) \(.cant)"] | join("; "))
          + "\nNext: use --by PLAN2 TARGET, a break of another plan that caught what task \($k) did")}
      elif any($j[]; (.hit | length) > 0) then
        {refuse: ("a check reads a file task \($k) changed: " + ([$j[] | select((.hit | length) > 0) | "\(.id) reads \(.hit | join(", "))"] | join("; "))
          + "\nNext: break the task'"'"'s code (vbw mutate \($p) task\($k) WHAT FILE...), or use --by PLAN2 TARGET")}
      else {ok: true} end') || vbw_die "cannot judge the read lists"
  if [ "$(printf '%s' "$verdict" | jq 'has("refuse")')" = true ]; then
    vbw_die "task$tk of $plan: --reads refused, because $(printf '%s' "$verdict" | jq -r .refuse)"
  fi
  record_update '(.plans[] | select(.id == $p)).mutations += [{task: $k, none: ("no check reads " + ($f | join(", "))), judged: {files: $f, head: $h}, at: $at}]' \
    --arg p "$plan" --argjson k "$tk" --argjson f "$filesj" --arg h "$head" --arg at "$(vbw_now)"
  printf 'task%s recorded: nothing to break: no check reads %s (judged at %s)\n' "$tk" "$(printf '%s' "$filesj" | jq -r 'join(", ")')" "${head:0:12}"
}

# mutate_waits_sum: the seconds on the clock during which at least one of the run's units has waited for a slot so far (the spans joined, R340).
mutate_waits_sum() {
  [ -f "${CHECK_OUT:-}/waits" ] || { printf '0\n'; return 0; }
  # shellcheck source=slots.sh
  . "$VBW_LIB/slots.sh"
  slots_joined < "$CHECK_OUT/waits"
}

# mutate_tstep STEP: count the time since the last mark into STEP, less the slot
# seconds the runs since then waited, which count into waits (MUTATE_WAITS: the
# sum already moved). Called directly, never in $(...).
mutate_tstep() {
  # shellcheck source=prooftime.sh
  . "$VBW_LIB/prooftime.sh" # every path of mutate_tstep reads PROOFTIME_FILE
  [ -n "$PROOFTIME_FILE" ] || return 0
  local w
  w=$(mutate_waits_sum)
  prooftime_step_waited "$1" "$((w - MUTATE_WAITS))"
  MUTATE_WAITS=$w
}

# mutate_time_begin: open the timer of a mutation run.
mutate_time_begin() {
  # shellcheck source=prooftime.sh
  . "$VBW_LIB/prooftime.sh"
  MUTATE_WAITS=0
  prooftime_begin
}

# mutate_time_say: the two lines of where the time went (R207), after the result
# lines, then the line of what the run did with its clean copies (#738); nothing
# without a timer. Every figure is measured: the steps tile the wall.
mutate_time_say() {
  # shellcheck source=prooftime.sh
  . "$VBW_LIB/prooftime.sh" # every path of mutate_time_say reads PROOFTIME_FILE
  [ -n "$PROOFTIME_FILE" ] || return 0
  # shellcheck source=proofcopy.sh
  . "$VBW_LIB/proofcopy.sh"
  prooftime_step saving
  prooftime_split | jq -r "$PROOFTIME_MIN_JQ"'
    def s: (. * 10 | round) as $t | "\($t / 10 | floor).\($t % 10)";
    def v($k): ([.steps[] | select(.k == $k) | .v] | add // 0);
    . as $d
    | ($d | v("copies") + v("saving") + v("tracking")) as $x
    | "VBW'"'"'s own work: \($x | min) of \($d.wall | min) min",
      "  steps of \($d.wall | s) s: copies \($d | v("copies") | s), unbroken \($d | v("unbroken") | s), "
        + ([$d.steps[] | select(.k | test("^breaks? ")) | "\(.k) \(.v | s)"] | join(", "))
        + ", waits \($d | v("waits") | s), saving \($d | v("saving") | s)"'
  # What the run did with its clean copies (#738), as vbw show evidence says it for a proof.
  printf '  copies: %s kept cop%s claimed (%s refreshed), %s made\n' "$PROOFCOPY_CLAIMED" \
    "$([ "$PROOFCOPY_CLAIMED" -eq 1 ] && echo y || echo ies)" "$PROOFCOPY_REFRESHED" "$PROOFCOPY_MADE"
  prooftime_end
}

cmd_mutate() {
  if [ "${2:-}" = --run ]; then
    [ $# -eq 2 ] || mutate_usage "vbw mutate PLAN --run takes nothing else"
    # shellcheck source=mutate-queue.sh
    . "$VBW_LIB/mutate-queue.sh"
    mutate_queue_run "$1"
    return
  fi
  [ $# -ge 3 ] || mutate_usage "vbw mutate needs a plan, a rule or task, and what to break"
  local mainq=0 plan="$1" target="$2" kind req="" rk="" tk="" none="" nonef=0 what="" f ids i owed owns=1 ways queue=0 byplan="" bytarget=""
  shift 2
  if [[ "$target" =~ ^R([0-9]+)\.([0-9]+)$ ]]; then
    kind=rule req="R${BASH_REMATCH[1]}" rk=$((10#${BASH_REMATCH[2]}))
  elif [[ "$target" =~ ^task([0-9]+)$ ]]; then
    kind=task tk=$((10#${BASH_REMATCH[1]}))
  else
    mutate_usage "$target is neither a rule (R1.2) nor a task (task1)"
  fi
  local want=() files=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --check) [ $# -ge 2 ] || mutate_usage "--check needs a check id"; want+=("$2"); shift 2 ;;
      --none)
        if [ "$kind" = task ]; then
          case "${2:-}" in
            --by) [ $# -ge 4 ] || mutate_usage "--by needs a plan and a target (a rule Rn.k or a taskK of that plan)"; nonef=1 byplan="$3" bytarget="$4"; shift 4 ;;
            --reads) nonef=1; shift 2 ;;
            *) mutate_usage "$MUTATE_TASK_NONE" ;;
          esac
        else
          [ $# -ge 2 ] || mutate_usage "--none needs a reason"; nonef=1 none="$2"; shift 2
        fi ;;
      --queue) queue=1; shift ;;
      *) break ;;
    esac
  done
  { [ "$queue" = 0 ] || { [ "$kind" = rule ] && [ "$nonef" = 0 ]; }; } \
    || vbw_die "--queue is for a rule break (vbw mutate $plan Rn.k --queue WHAT FILE...): a task break and --none run at once"
  if [ "$nonef" = 1 ]; then
    if [ "$kind" = task ]; then
      [ ${#want[@]} -eq 0 ] || vbw_die "--check is for a break; a task --none is judged from the record"
    else
      [ ${#want[@]} -eq 0 ] || vbw_die "--check is for a task; a rule runs its own check"
      [ -n "$none" ] || vbw_die "--none needs a reason: say why no code the plans build could change what the check of $target judges (a check that reads the project through git needs it most: no read list can vouch for it)"
    fi
    [ $# -eq 0 ] || mutate_usage "--none takes $([ "$kind" = task ] && echo "--by PLAN2 TARGET or --reads" || echo "a reason") and nothing else"
  else
    [ "$kind" = task ] || [ ${#want[@]} -eq 0 ] || vbw_die "--check is for a task; a rule runs its own check"
    [ $# -ge 2 ] && [ -n "$1" ] || mutate_usage "name what you broke, then the files that hold the break"
    what="$1"
    shift
    for f in "$@"; do
      f="${f#./}"
      case "$f" in "" | /* | ../* | */../* | */.. | ..) vbw_die "$f is not a path inside the project" ;; esac
      files+=("$f")
    done
  fi
  vbw_require_project
  # shellcheck source=proofscan.sh
  . "$VBW_LIB/proofscan.sh" # read before the cd below: PROOFSCAN_TYPED_PWD is the folder as the shell typed it
  cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
  local record
  record=$(record_read)
  printf '%s' "$record" | jq -e --arg p "$plan" 'any(.plans[]; .id == $p)' > /dev/null || vbw_die "unknown plan $plan: vbw show roadmap lists the plans"
  local ruledoc='' check=''
  if [ "$kind" = task ]; then
    printf '%s' "$record" | jq -e --arg p "$plan" --argjson k "$tk" '.plans[] | select(.id == $p) | (.tasks // []) | length >= $k and $k >= 1' > /dev/null \
      || vbw_die "$plan has no task $tk: vbw show plan $plan lists its tasks"
  else
    printf '%s' "$record" | jq -e --arg p "$plan" --arg q "$req" '.plans[] | select(.id == $p) | .reqs | index($q) != null' > /dev/null \
      || vbw_die "$plan does not serve $req: choose a rule of a requirement it serves (vbw show plan $plan)"
    ruledoc=$(printf '%s' "$record" | jq -c --arg q "$req" --argjson k "$rk" '.requirements[] | select(.id == $q) | (.rules // []) | if $k >= 1 then (.[$k - 1] // empty | {req: $q, k: $k, text, check} + (if has("retired") then {retired} else {} end)) else empty end')
    [ -n "$ruledoc" ] || vbw_die "$req has no rule $rk: vbw show plan $plan lists the rules, numbered"
    # A retired rule (T168) keeps its address but is owed nothing.
    if printf '%s' "$ruledoc" | jq -e 'has("retired")' > /dev/null; then
      vbw_die "$target is retired ($(printf '%s' "$ruledoc" | jq -r .retired)): it is owed no break"$'\n'"Next: break the plan's live rules (vbw show plan $plan lists them)"
    fi
    check=$(printf '%s' "$ruledoc" | jq -r '.check')
    # Under a run lease (an agent) a rule only a main-session check tests is never run: its break waits for the main session (R324).
    # shellcheck source=mutate-queue.sh
    . "$VBW_LIB/mutate-queue.sh"
    if mutate_leased "$record" && mutate_main_check "$record" "$check"; then
      [ "$nonef" = 0 ] || vbw_die "$target is tested only by the main-session check $check, which an agent cannot run to verify --none: queue a break of it instead (vbw mutate $plan $target --queue WHAT FILE...); the main session runs it with vbw check --main"
      mainq=1 queue=1
    fi
  fi
  if [ "$nonef" = 1 ] && [ "$kind" = rule ]; then
    mutate_rule_none "$plan" "$req" "$rk" "$ruledoc" "$check" "$record" "$none"
    return
  fi
  if [ "$nonef" = 1 ]; then
    if [ -n "$byplan" ]; then mutate_task_by "$plan" "$tk" "$byplan" "$bytarget" "$record"; else mutate_task_reads "$plan" "$tk" "$record"; fi
    return 0
  fi
  # shellcheck source=checks.sh
  . "$VBW_LIB/checks.sh"
  # shellcheck source=proofcopy.sh
  . "$VBW_LIB/proofcopy.sh"
  # shellcheck source=proofreuse.sh
  . "$VBW_LIB/proofreuse.sh"
  # shellcheck source=slots.sh
  . "$VBW_LIB/slots.sh"
  # shellcheck source=mutate-queue.sh
  . "$VBW_LIB/mutate-queue.sh"
  # The checks to run.
  if [ "$kind" = rule ]; then
    ids=$(jq -nc --arg c "$check" '[$c]')
  elif [ ${#want[@]} -gt 0 ]; then
    ids=$(printf '%s\n' "${want[@]}" | jq -R . | jq -sc 'unique')
    for i in "${want[@]}"; do
      printf '%s' "$record" | jq -e --arg p "$plan" --arg c "$i" '(.plans[] | select(.id == $p).reqs) as $q | any(.checks[]; .id == $c and ([.req] | inside($q)))' > /dev/null \
        || vbw_die "$i is not a check of the requirements $plan serves: vbw show plan $plan lists them"
    done
  else
    # The plan's own rules (own_rules, the kernel's one definition): their checks, each once. A plan
    # owning no rule keeps the checks of its requirements.
    owed=$(printf '%s' "$record" | jq -c --arg p "$plan" "$VBW_JQ_DEFS"'[own_rules($p)[].check] | unique')
    if [ "$owed" != '[]' ]; then
      ids=$owed
    else
      owns=0
      ids=$(printf '%s' "$record" | jq -c --arg p "$plan" '(.plans[] | select(.id == $p).reqs) as $q | [.checks[] | select([.req] | inside($q)) | .id]')
    fi
  fi
  # An agent never runs a main-session check: a task break runs the others (R324).
  if [ "$kind" = task ] && [ "$ids" != '[]' ] && mutate_leased "$record"; then
    local mids
    mids=$(printf '%s' "$record" | jq -c --argjson ids "$ids" '. as $r | [$ids[] | select(. as $i | any($r.checks[]; .id == $i and .main == true) | not)]')
    if [ "$mids" != "$ids" ]; then
      [ "$mids" != '[]' ] || vbw_die "the checks of $target are all main-session checks, which an agent never runs: the main session runs them; vbw mutate $plan $target --none --by PLAN2 TARGET records a break of another plan that caught it"
      ids=$mids
    fi
  fi
  [ "$ids" != '[]' ] || vbw_die "$plan has no check to run for $target: add one with the plan's Lead, or record vbw mutate $plan $target --none --reads when no check reads what the task changed"
  local idl=() cfiles=() broke=()
  while IFS= read -r i; do idl+=("$i"); done < <(printf '%s' "$ids" | jq -r '.[]')
  for f in "${files[@]}"; do
    if [ "$kind" = rule ] && ! printf '%s' "$record" | jq -e --arg p "$plan" --arg f "$f" "$VBW_JQ_DEFS"'.plans[] | select(.id == $p) | any(.files[]; . == "*" or covers($f))' > /dev/null; then
      # A docs plan's break outside its files gets the answer of its --none (R342).
      # A code plan's judgement stays as R203 states it: only a docs plan runs the check for this.
      if printf '%s' "$record" | jq -e --arg p "$plan" '.plans[] | select(.id == $p) | .role == "docs"' > /dev/null; then
        local dj dsay
        mutate_ensure_run "$record" "$check"
        dj=$(mutate_docs_judge "$plan" "$req" "$rk" "$check" "$record")
        dsay=$(mutate_docs_say "$plan" "$req" "$rk" "$dj")
        [ -z "$dsay" ] || vbw_die "$dsay"
        if [ "$(printf '%s' "$dj" | jq '(.lines // []) | length')" -gt 0 ]; then
          vbw_die "$f is not one of $plan's files, and $target needs no break of it: $(printf '%s' "$dj" | jq -r '.lines[0]')"$'\n'"Next: vbw mutate $plan $target --none \"<why the documentation needs no break of it>\""
        fi
      fi
    fi
    printf '%s' "$record" | jq -e --arg p "$plan" --arg f "$f" "$VBW_JQ_DEFS"'.plans[] | select(.id == $p) | any(.files[]; . == "*" or covers($f))' > /dev/null \
      || vbw_die "$f is not one of $plan's files: break only the code the plan builds"
    printf '%s' "$record" | jq -e --arg f "$f" 'any(.checks[]; (.files // []) | index($f) != null) | not' > /dev/null \
      || vbw_die "$f is a check file: a break goes in the code under test, never in its tests"
    [ -z "$(vbw_dirty_files "$f")" ] || broke+=("$f")
  done
  [ ${#broke[@]} -gt 0 ] || vbw_die "nothing to check: none of the named files differs from the last commit; make the break in the file, then run vbw mutate"
  while IFS= read -r -d '' f; do cfiles+=("$f"); done < <(printf '%s' "$record" | jq -j --argjson ids "$ids" '[.checks[] | select(.id as $c | $ids | index($c) != null) | .files // [] | .[]] | unique[] | . + "\u0000"')
  # Also in a build run: the checks run on a copy of HEAD, so an uncommitted
  # strengthening would be tested as the old file and record a false survivor.
  if [ ${#cfiles[@]} -gt 0 ] && [ -n "$(vbw_dirty_files "${cfiles[@]}")" ]; then
    vbw_die "check files differ from the last commit: $(vbw_dirty_files "${cfiles[@]}"): commit them first, so the break is run against the approved tests"
  fi
  # head: the project's commit (a survivor's strengthened files are diffed from it);
  # tree: the committed code with each submodule at its own HEAD (vbw_head_tree), the
  # key of "already ran unbroken", since a commit in a submodule leaves head as it was.
  local head tree
  head=$(git rev-parse HEAD) || vbw_die "the project has no commit yet"
  tree=$(vbw_head_tree) || vbw_die "cannot fingerprint the committed code"
  # The broken bytes, once as digests and once copied to the set-aside folder; the working copy is never touched (R265).
  local bytesum dir
  bytesum=$(mutate_digests "${broke[@]}")
  mutate_same_bytes "$plan" "$target" "$head" "$tree" "$bytesum" "$record"
  checks_begin "$record"
  dir=$(mktemp -d "$VBW_RUNTIME/mutate.XXXXXX") || vbw_die "cannot create a directory in $VBW_RUNTIME"
  vbw_guard_add dir "$dir"
  for f in "${broke[@]}"; do
    if [ -e "$f" ] || [ -L "$f" ]; then
      mkdir -p "$dir/files/$(dirname "$f")"
      cp -pP "$f" "$dir/files/$f" || vbw_die "cannot set $f aside"
    fi
  done
  # Queued (T174): the break waits, set aside, for vbw mutate PLAN --run.
  if [ "$queue" = 1 ]; then
    checks_end
    mutate_queue_add "$plan" "$dir" "$(jq -nc --arg t "$target" --arg q "$req" --argjson k "$rk" --arg c "$check" --arg w "$what" --arg h "$head" --arg tr "$tree" --arg at "$(vbw_now)" --argjson dg "$bytesum" \
      --argjson files "$(printf '%s\n' "${files[@]}" | jq -R . | jq -sc .)" --argjson broke "$(printf '%s\n' "${broke[@]}" | jq -R . | jq -sc .)" \
      '{target: $t, req: $q, rk: $k, check: $c, what: $w, files: $files, broke: $broke, head: $h, tree: $tr, at: $at, digests: $dg}')" "$([ "$mainq" = 0 ] || echo main)"
    return 0
  fi
  # One red check is the proof (T157): the checks run one at a time, fastest first by their last
  # recorded time (a check never run counts as slowest), until one goes red; a survivor runs them all.
  # A check runs unbroken first, unless a recorded break of this committed code already ran it (it passed then).
  local results='{}' order base c one copy bad rc=0
  mutate_time_begin
  proofcopy_create_slots 1
  copy=${PROOF_COPIES[0]}
  mutate_tstep copies
  base=$(mutate_unbroken_base "$record" "$plan" "$tree")
  order=$(proofreuse_store_read | jq -r --argjson ids "$ids" '.runs as $r
    | [$ids[] | {id: ., s: ($r["check:" + .].seconds // 1e9)}] | sort_by(.s, .id)[] | .id')
  for c in $order; do
    if ! printf '%s' "$base" | jq -e --arg c "$c" 'index($c) != null' > /dev/null; then
      bad=$(checks_run_all "$record" "$c" | jq -r '[to_entries[] | select(.value.status != "pass") | "\(.key) \(.value.status)"] | join(", ")')
      mutate_tstep unbroken
      if [ -n "$bad" ]; then
        proofcopy_remove
        checks_end
        if [ "$kind" = task ]; then
          ways="ways out: make it pass and commit, then break again; or narrow the run with --check ID; or, when a later plan completes the requirement, record vbw mutate $plan task$tk --none --by PLAN2 TARGET with that plan's break"
          [ "$owns" = 1 ] || ways="$plan owns no rule: the Lead names a plan on each rule, and until then every check of its requirements runs.
$ways"
          vbw_die "checks do not pass on the unbroken code, so a break proves nothing: $bad
$ways"
        fi
        vbw_die "checks do not pass on the unbroken code, so a break proves nothing: $bad; make them pass and commit, then break again"
      fi
    fi
    mutate_put "$dir" "$copy" "${broke[@]}"
    mutate_tstep copies
    one=$(checks_run_all "$record" "$c")
    mutate_tstep "break $target"
    results=$(printf '%s' "$results" | jq -c --argjson o "$one" '. + $o')
    mutate_clean "$copy" "${broke[@]}"
    mutate_tstep copies
    # Only a check that failed by its own code catches the break; one without a verdict (R336) leaves the rest to run.
    [ "$(mutate_verdict "[\"$c\"]" "$one" | jq -r '.result // ""')" != red ] || break
  done
  proofcopy_release
  mutate_tstep copies
  checks_end
  MUTATE_DIGESTS=$bytesum
  mutate_record "$plan" "$target" "$what" "$head" "$results" "$record" "${ruledoc:-}" "${tk:-}" \
    "$(printf '%s\n' "${files[@]}" | jq -R . | jq -sc .)" "$tree" || rc=$?
  mutate_time_say
  slots_say
  return "$rc"
}

# mutate_verdict IDS RESULTS [RECORD]: what a break's checks judged (R336), one JSON line
# {result, runs, none}. Each check of IDS (a JSON list) has a status: timeout, signal (a failure
# that carries the signal which ended it), no result (a run that was skipped or never made), else
# pass or fail by its own exit code. result is red when a check failed by its own code, survivor
# when every check passed, null otherwise (nothing was judged). runs is {ID: {status, seconds}}
# for every check; none holds one line per check without a verdict, a timeout naming the check's
# limit from RECORD (its seconds without one).
mutate_verdict() {
  printf '%s' "$2" | jq -c --argjson ids "$1" --slurpfile rec <(printf '%s' "${3:-null}") '
    . as $res
    | ($rec[0] // null) as $r
    | [$ids[] | . as $id | ($res[$id] // null) as $x
       | {id: $id,
          status: (if $x == null or $x.status == "skipped" then "no result"
                   elif $x.status == "timeout" then "timeout"
                   elif $x.status == "fail" and ($x.signal // "") != "" then "signal"
                   else $x.status end),
          seconds: ($x.seconds // 0),
          sig: ($x.signal // ""),
          limit: (([($r.checks // [])[] | select(.id == $id) | .timeout] | first) // null)}] as $v
    | {result: (if any($v[]; .status == "fail") then "red"
                elif ($v | length) > 0 and all($v[]; .status == "pass") then "survivor"
                else null end),
       runs: ($v | map({key: .id, value: {status, seconds}}) | from_entries),
       none: [$v[] | select(.status != "pass" and .status != "fail")
              | if .status == "timeout" then "\(.id) timed out after \(.limit // .seconds) s"
                elif .status == "signal" then "\(.id) was ended by signal \(.sig)"
                else "\(.id) gave no result" end]}'
}

# mutate_record PLAN TARGET WHAT HEAD RESULTS RECORD RULEDOC TASK FILES_JSON TREE:
# record one break's results (the checks it ran broken; HEAD the project's commit,
# TREE the committed code as vbw_head_tree counts it) under the plan and say
# what they show; exit 1 for a survivor. RULEDOC is the rule's {req, text, check}
# (empty for a task), TASK the task's number (empty for a rule); CHECK_WAITING is
# the files checks_begin found waiting for approval; MUTATE_DIGESTS is the break's {file: sha-256}
# (set by the caller: the queued path reads it from the entry). The pending and strengthened
# files come from strengthen_files, the one definition of the files a plan may
# strengthen (R210, R217), never from the files of the checks the break ran.
mutate_record() {
  local plan="$1" target="$2" what="$3" head="$4" results="$5" record="$6" ruledoc="$7" tk="$8" filesj="$9" tree="${10}"
  local sfiles f
  # shellcheck source=mutate-output.sh
  . "$VBW_LIB/mutate-output.sh"
  # The rule's place is the target's own Rn.k, whoever built the rule document (the queue's run too).
  [ -z "$ruledoc" ] || ruledoc=$(printf '%s' "$ruledoc" | jq -c --argjson k "$((10#${target##*.}))" '. + {k: $k}')
  sfiles=$(printf '%s' "$record" | jq -c --arg p "$plan" "$VBW_JQ_DEFS"'strengthen_files($p)')
  # What was recorded for this target before: a survivor, if the last one was.
  local prior='' strong='[]' marks result entry pending='[]' survived=0 verdict
  # Only a check that judged is marked; one without a verdict (R336) records nothing for the break.
  verdict=$(mutate_verdict "$(printf '%s' "$results" | jq -c 'keys')" "$results" "$record")
  result=$(printf '%s' "$verdict" | jq -r '.result // ""')
  if [ -z "$result" ]; then
    # shellcheck disable=SC2034 # read by mutate-queue.sh: a queued break without a verdict stays queued
    MUTATE_NOVERDICT=1
    printf '%s: no verdict, nothing recorded (%s)\n' "$target" "$what"
    printf '%s' "$verdict" | jq -r --arg t "$target" '.none[] | "\($t): \(.)"'
    if [ "${MUTATE_QUEUED:-0}" = 1 ]; then
      printf 'Next: vbw mutate %s --run runs it again (the break stays queued)\n' "$plan"
    else
      printf 'Next: run vbw mutate %s %s again, the break still in the file (nothing was recorded, so it runs again)\n' "$plan" "$target"
    fi
    return 1
  fi
  marks=$(printf '%s' "$verdict" | jq -c '.runs | with_entries(select(.value.status == "pass" or .value.status == "fail")) | map_values(if .status == "pass" then "green" else "red" end)')
  if [ "$result" = red ]; then
    prior=$(printf '%s' "$record" | jq -r --arg p "$plan" --argjson rule "${ruledoc:-null}" --argjson k "${tk:-0}" '.plans[] | select(.id == $p)
      | [(.mutations // [])[] | select(has("result") and (if $rule != null then .rule == {req: $rule.req, k: $rule.k} else .task == $k end))] | last
      | if . != null and .result == "survivor" then .head else empty end' 2> /dev/null) || prior=''
    if [ -n "$prior" ]; then
      strong=$(printf '%s' "$sfiles" | jq -r '.[]' | while IFS= read -r f; do git diff --quiet "$prior" HEAD -- "$f" 2> /dev/null || printf '%s\n' "$f"; done | jq -R . | jq -sc 'map(select(length > 0))')
    fi
  fi
  if [ "$result" = red ] && [ -n "${CHECK_WAITING:-}" ]; then
    # The check files that went red and wait for approval, and whether an earlier survivor of this
    # target ran that very check at another commit (so the approved version let the break through).
    pending=$(printf '%s' "$record" | jq -c --arg p "$plan" --argjson marks "$marks" --arg w "$CHECK_WAITING" "$VBW_JQ_DEFS"'strengthen_files($p) as $sf
      | [.checks[] | select($marks[.id] == "red") | .files // [] | .[]] | unique
      | map(select(. as $f | ($sf | index($f) != null) and (($w | split("\n")) | index($f) != null)))')
    if [ "$pending" != '[]' ]; then
      printf '%s' "$record" | jq -e --arg p "$plan" --arg h "$head" --argjson rule "${ruledoc:-null}" --argjson k "${tk:-0}" --argjson marks "$marks" '.plans[] | select(.id == $p)
        | any((.mutations // [])[]; has("result") and .result == "survivor" and .head != $h
            and (if $rule != null then .rule == {req: $rule.req, k: $rule.k} else .task == $k end)
            and ((($marks | keys) - (.checks | keys)) | length == 0))' > /dev/null && survived=1
    fi
  fi
  entry=$(jq -nc --argjson rule "${ruledoc:-null}" --argjson k "${tk:-0}" --arg what "$what" --argjson files "$filesj" \
    --argjson marks "$marks" --arg result "$result" --arg at "$(vbw_now)" --arg head "$head" --arg tree "$tree" --arg contract "$CHECK_HASH" --argjson dg "${MUTATE_DIGESTS:-null}" \
    --argjson strong "$strong" --argjson pending "$pending" --argjson runs "$(printf '%s' "$verdict" | jq -c .runs)" '
    (if $rule != null then {rule: {req: $rule.req, k: $rule.k}} else {task: $k} end)
    + {what: $what, files: $files, checks: $marks, result: $result, at: $at, head: $head, tree: $tree, contract: $contract}
    + (if $dg != null then {digests: $dg} else {} end)
    + {runs: $runs}
    + (if ($strong | length) > 0 then {strengthened: $strong} else {} end)
    + (if ($pending | length) > 0 then {pending: $pending} else {} end)')
  # A survivor of a plan of the open build run opens the files the plan may strengthen for the run (strengthen_files, R210).
  record_update "$VBW_JQ_DEFS"'(.plans[] | select(.id == $p)).mutations += [$e]
    | if $e.result == "survivor" and .lease.kind == "build" and (.plans[] | select(.id == $p).status) == "building"
      then .lease.editable = (((.lease.editable // []) + strengthen_files($p)) | unique) else . end' --arg p "$plan" --argjson e "$entry"
  mutate_tstep saving
  # The output of the red checks: kept for vbw show, printed under the result below (R337).
  local redout='{}'
  [ "$result" != red ] || redout=$(printf '%s' "$results" | jq -c --argjson m "$marks" 'with_entries(select($m[.key] == "red" and ((.value.tail // "") | length) > 0)) | map_values(.tail)')
  mutate_output_keep "$plan" "$target" "$redout"
  if [ "$result" = survivor ]; then
    [ -z "$ruledoc" ] || what=$(printf '%s' "$ruledoc" | jq -r .text)
    printf 'survivor: %s (%s): %s still pass\n' "$target" "$what" \
      "$(printf '%s' "$marks" | jq -r 'keys | join(", ")')"
    return 1
  fi
  if [ "$pending" != '[]' ]; then
    local pl
    pl=$(printf '%s' "$pending" | jq -r 'join(", ")')
    if [ "$survived" = 1 ]; then
      printf '%s survives the approved check; caught by the pending one: %s\n' "$target" "$pl"
    else
      printf '%s red: %s\ncaught by a check file waiting for approval: %s\n' "$target" "$what" "$pl"
    fi
    printf '%s' "$marks" | jq -r 'to_entries[] | "\(.key) \(.value)"'
    mutate_output_lines "$results"
    printf 'the pending file still needs the one approval before the proof\n'
    return 0
  fi
  printf '%s red: %s\n' "$target" "$what"
  printf '%s' "$marks" | jq -r 'to_entries[] | "\(.key) \(.value)"'
  mutate_output_lines "$results"
  [ "$strong" = '[]' ] || printf 'strengthened: %s\n' "$(printf '%s' "$strong" | jq -r 'join(", ")')"
}
