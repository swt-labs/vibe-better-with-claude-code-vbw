#!/usr/bin/env bats
# What a milestone remembers and what vbw ship reports (docs/next.md, docs/costs.md).
# R370 (T372, D957; shipping M67 to M71 left 39 delivered todos open): a milestone started for
# backlog items remembers them. vbw milestone start TITLE [TODO...] refuses, in one line with a
# Next: step and changing nothing, a todo that does not exist, is done or dropped, or is named
# twice; otherwise it records the ids on the milestone (milestone.todos) and puts each in
# progress. vbw status lists them with their status. vbw ship marks every listed todo still open
# or in progress done and lists them, leaves a listed todo dropped during the milestone dropped
# and names it, and closes nothing else: never a todo whose id only appears in requirement,
# milestone or decision text, never one the loop put in progress for its own item. A milestone
# with no listed todos ships with no todo changed, and the message says none were listed.
# R371 (T377, D955, D956): vbw milestone start records the milestone's start (milestone.started);
# every vbw prove records its wall time and its wait for other runs (costs.proofs); vbw ship
# prints where the milestone's time went: planning, building, fixing and QA (the wall time of the
# runs of each kind, less the proofs inside them), proofs (less their waits) and waits, each in
# minutes and as a share of VBW's own working time, the shares adding up to 100, and the time
# between steps (start to ship less that working time) on a line of its own, outside the shares.
# A part with no recorded figure (a milestone started before VBW recorded them) is unknown,
# never 0. The lines come before the unit-time line, which stays last.
# L1: the kernel on a shippable project (an approved check, proved, QA passed) built once for
# the file, its backlog T1 to T7 (T3 done, T4 dropped) and R1's text citing T7 as later work.

load helper

setup_file() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay (refunds are later work: T7)\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src
  printf 'paid\n' > src/pay.txt
  edit_record '.checks = [{id: "C1", req: "R1", run: ["grep", "-qx", "paid", "src/pay.txt"]}]
    | .phases = [{id: "P1", title: "Pay", reqs: ["R1"], milestone: "M1"}]
    | .plans = [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt"], after: [], status: "done"}]'
  "$VBW" approve > /dev/null
  git add src/pay.txt && git commit -q -m "feat: pay" -- src/pay.txt
  "$VBW" prove > /dev/null
  "$VBW" qa record P1 pass standard > /dev/null
  local t
  for t in one two three four five six seven; do "$VBW" todo add "idea $t" > /dev/null; done
  "$VBW" todo done T3 > /dev/null
  "$VBW" todo drop T4 > /dev/null
  cp -Rp "$PROJECT" "$BATS_FILE_TMPDIR/project"
  vbw_teardown
}

setup() {
  vbw_setup
  cd "$TEST_ROOT" && rm -rf "$PROJECT"
  cp -Rp "$BATS_FILE_TMPDIR/project" "$PROJECT" && cd "$PROJECT"
}

teardown() { vbw_teardown; }

edit_record() {
  jq "$1" .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
}

todo_status() { jq -r --arg t "$1" '.todos[] | select(.id == $t) | .status' .vbw/record.json; }
# line_with WORD...: the first line of $output holding every WORD.
line_with() {
  local l w ok
  while IFS= read -r l; do
    ok=1
    for w in "$@"; do [[ "$l" == *"$w"* ]] || { ok=0; break; }; done
    [ "$ok" = 0 ] || { printf '%s\n' "$l"; return 0; }
  done <<< "$output"
  return 1
}
ship_m1() {
  run "$VBW" ship < /dev/null
  [ "$status" -eq 0 ] || { echo "vbw ship: $output"; return 1; }
}

@test "R370 start: vbw milestone start TITLE TODO... refuses a todo that does not exist, is done or dropped, or is named twice, in one line with a Next: step and changing nothing; then it records the todos on the milestone, in progress, and names them" {
  ship_m1
  local before bad
  before=$(cksum < .vbw/record.json)
  for bad in T9 T3 T4 "T1 T1"; do
    # shellcheck disable=SC2086 # the ids are separate arguments
    run "$VBW" milestone start "Backlog" $bad < /dev/null
    [ "$status" -ne 0 ] || { echo "accepted $bad: $output"; false; }
    [[ "$output" == *"${bad%% *}"* ]] || { echo "the refusal does not name ${bad%% *}: $output"; false; }
    printf '%s\n' "$output" | grep -q '^Next: ' || { echo "no Next: step for $bad: $output"; false; }
    [ "$(printf '%s\n' "$output" | grep -vc '^Next: ')" -eq 1 ] || { echo "not one line for $bad: $output"; false; }
    [ "$(cksum < .vbw/record.json)" = "$before" ] || { echo "the record changed on $bad"; false; }
  done
  run "$VBW" milestone start "Backlog" T1 T2 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *T1* && "$output" == *T2* ]] || { echo "the start does not name its todos: $output"; false; }
  jq -e '.milestone.id == "M2" and .milestone.todos == ["T1", "T2"]' .vbw/record.json > /dev/null || { jq -c .milestone .vbw/record.json; false; }
  [ "$(todo_status T1) $(todo_status T2) $(todo_status T5)" = "in_progress in_progress open" ] || { jq -c .todos .vbw/record.json; false; }
}

@test "R370 status: vbw status lists the milestone's todos with each one's status" {
  ship_m1
  "$VBW" milestone start "Backlog" T1 T2 > /dev/null
  "$VBW" todo drop T2 > /dev/null
  run "$VBW" status < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  line_with T1 'in progress' > /dev/null || line_with T1 in_progress > /dev/null || { echo "T1 is not listed in progress: $output"; false; }
  line_with T2 dropped > /dev/null || { echo "T2 is not listed dropped: $output"; false; }
}

@test "R370 ship: vbw ship marks the listed todos still open or in progress done and lists them, names a listed todo dropped during the milestone, and closes no todo only mentioned in requirement, milestone or decision text" {
  edit_record '.milestone += {todos: ["T1", "T2", "T5"]} | .milestone.title = "Pay (see T6)"
    | (.todos[] | select(.id == "T2")).status = "in_progress" | (.todos[] | select(.id == "T5")).status = "dropped" | .schema = 25'
  "$VBW" decide "T7 waits for the refunds milestone" > /dev/null
  ship_m1
  [ "$(todo_status T1) $(todo_status T2)" = "done done" ] || { jq -c .todos .vbw/record.json; false; }
  [ "$(todo_status T5)" = dropped ] || { echo "T5 is $(todo_status T5)"; false; }
  [ "$(todo_status T6) $(todo_status T7)" = "open open" ] || { echo "a todo only mentioned in text was closed: $(jq -c .todos .vbw/record.json)"; false; }
  line_with T1 T2 done > /dev/null || { echo "the ship does not list T1 and T2 as done: $output"; false; }
  line_with T5 dropped > /dev/null || { echo "the ship does not name T5 as dropped: $output"; false; }
  ! line_with T6 done > /dev/null && ! line_with T7 done > /dev/null || { echo "the ship lists a mentioned todo as done: $output"; false; }
}

@test "R370 none: a milestone started with no todos ships with no todo changed, saying none were listed; a todo the loop put in progress for its own item stays in progress" {
  edit_record '(.todos[] | select(.id == "T6")).status = "in_progress"'
  local before
  before=$(jq -c '[.todos[] | {id, status}]' .vbw/record.json)
  ship_m1
  [ "$(jq -c '[.todos[] | {id, status}]' .vbw/record.json)" = "$before" ] || { echo "a todo changed: $(jq -c .todos .vbw/record.json)"; false; }
  printf '%s\n' "$output" | grep -qi 'no todos' || { echo "the ship does not say no todos were listed: $output"; false; }
}

@test "R370 none: a milestone whose listed todos were all closed by hand before the ship says none needed closing, never that no todos were listed" {
  edit_record '.milestone += {todos: ["T1", "T2"]} | (.todos[] | select(.id == "T1" or .id == "T2")).status = "done" | .schema = 25'
  ship_m1
  ! printf '%s\n' "$output" | grep -qi 'no todos were listed' || { echo "the ship says no todos were listed though two were: $output"; false; }
  line_with todos 'none needed closing' T1 T2 > /dev/null || { echo "the ship does not say none needed closing, naming T1 and T2: $output"; false; }
}

@test "R370 vibe: the /vbw:vibe milestone step passes the backlog items it starts a milestone for to vbw milestone start" {
  local skill="$PLUGIN_ROOT/skills/vibe/SKILL.md"
  grep -qE 'vbw milestone start "<title>"[^`]*(<todo|T[0-9])' "$skill" || { echo "the vibe skill's milestone step names no todo ids"; grep -n 'milestone start' "$skill"; false; }
}

@test "R370 guide: docs/next.md gives vbw milestone start TITLE [TODO...], that vbw ship marks those todos done and lists them, and that a mention never closes a todo" {
  local doc="$REPO_ROOT/docs/next.md"
  grep -qF 'vbw milestone start TITLE [TODO...]' "$doc" || { echo "docs/next.md does not give vbw milestone start TITLE [TODO...]"; false; }
  grep -qE 'vbw ship[^.]*(marks|closes)[^.]*todos?[^.]*done|vbw ship[^.]*todos?[^.]*(marks|closes)[^.]*done' "$doc" || { echo "docs/next.md does not say vbw ship marks the milestone's todos done"; false; }
  grep -qiE 'mention[^.]*never|never[^.]*mention' "$doc" || { echo "docs/next.md does not say a mention never closes a todo"; false; }
}

@test "R371 start: vbw milestone start records when the milestone started" {
  ship_m1
  VBW_NOW=2026-12-18T09:00:00Z "$VBW" milestone start "Refunds" > /dev/null
  jq -e '.milestone.id == "M2" and .milestone.started == "2026-12-18T09:00:00Z"' .vbw/record.json > /dev/null || { jq -c .milestone .vbw/record.json; false; }
}

@test "R371 proofs: every vbw prove records its wall time and its wait for other runs under the active milestone" {
  run "$VBW" prove < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '(.costs.proofs | length) >= 1 and (.costs.proofs[-1] | .milestone == "M1" and (.started | test("^[0-9-]+T[0-9:]+Z$"))
    and (.ended | test("^[0-9-]+T[0-9:]+Z$")) and .ended >= .started and (.wait | type == "number" and . >= 0))' .vbw/record.json > /dev/null \
    || { jq -c .costs .vbw/record.json; false; }
}

# The milestone's time (start 10:00, ship 11:20): plan 10:00-10:10; build 10:15-10:41 with a proof
# 10:35-10:41 inside it; a proof 10:45-10:49 that waited 2 min for other runs; fix 10:50-10:55; QA
# 11:00-11:05. VBW worked 50 min: planning 10, building 20, fixing 5, QA 5, proofs 8, waits 2.
TIMES='.milestone.started = "2026-12-18T10:00:00Z"
  | .costs = ((.costs // {}) + {runs: [
      {id: "plan-1", kind: "plan", session: null, milestone: "M1", started: "2026-12-18T10:00:00Z", ended: "2026-12-18T10:10:00Z", cost: null},
      {id: "build-1", kind: "build", session: null, milestone: "M1", started: "2026-12-18T10:15:00Z", ended: "2026-12-18T10:41:00Z", cost: null},
      {id: "fix-1", kind: "fix", session: null, milestone: "M1", started: "2026-12-18T10:50:00Z", ended: "2026-12-18T10:55:00Z", cost: null},
      {id: "qa-1", kind: "qa", session: null, milestone: "M1", started: "2026-12-18T11:00:00Z", ended: "2026-12-18T11:05:00Z", cost: null}],
    proofs: [
      {milestone: "M1", session: null, started: "2026-12-18T10:35:00Z", ended: "2026-12-18T10:41:00Z", wait: 0},
      {milestone: "M1", session: null, started: "2026-12-18T10:45:00Z", ended: "2026-12-18T10:49:00Z", wait: 120}]})
  | .schema = 25'

@test "R371 report: vbw ship says where the milestone's time went, each part in minutes and as a share of VBW's working time adding up to 100, and the time between steps on a line of its own, before the unit-time line" {
  edit_record "$TIMES"
  VBW_NOW=2026-12-18T11:20:00Z ship_m1
  local l
  l=$(line_with 'planning 10 min (20%)') || { echo "no planning share: $output"; false; }
  local w
  for w in 'building 20 min (40%)' 'fixing 5 min (10%)' 'QA 5 min (10%)' 'proofs 8 min (16%)' 'waits 2 min (4%)'; do
    [[ "$l" == *"$w"* ]] || { printf 'the time line lacks %s: %s\n' "$w" "$l"; false; }
  done
  local b
  b=$(printf '%s\n' "$output" | grep -i 'between steps') || { echo "no between-steps line: $output"; false; }
  [ "$(printf '%s\n' "$b" | wc -l | tr -d ' ')" -eq 1 ] && [[ "$b" == *"30 min"* && "$b" != *"%"* && "$b" != *planning* ]] \
    || { echo "the time between steps is not one line of its own outside the shares: $b"; false; }
  [[ "$(printf '%s\n' "$output" | tail -n 1)" == "unit time:"* ]] || { echo "the unit-time line is not last: $output"; false; }
}

@test "R371 unknown: a milestone with no recorded start or proof times ships with those parts shown as unknown, never as 0" {
  edit_record "$TIMES"' | del(.milestone.started) | .costs |= del(.proofs) | .schema = 4'
  VBW_NOW=2026-12-18T11:20:00Z ship_m1
  line_with 'proofs unknown' > /dev/null || { echo "proofs are not unknown: $output"; false; }
  line_with 'waits unknown' > /dev/null || { echo "waits are not unknown: $output"; false; }
  ! printf '%s\n' "$output" | grep -qE 'proofs 0 min|waits 0 min' || { echo "an unknown part shown as 0: $output"; false; }
  printf '%s\n' "$output" | grep -i 'between steps' | grep -q 'unknown' || { echo "the time between steps is not unknown: $output"; false; }
}

@test "R371 guide: docs/costs.md says where a milestone's time went at ship: the parts, their shares of VBW's working time, the time between steps outside them, and an unknown part" {
  local doc="$REPO_ROOT/docs/costs.md" section
  section=$(awk '/^## Where the time went/ { on = 1; print; next } /^## / { on = 0 } on' "$doc")
  [ -n "$section" ] || { echo "docs/costs.md has no Where the time went section"; false; }
  local w
  for w in planning building fixing QA proofs waits 'between steps' unknown 'vbw milestone start' 'vbw prove'; do
    printf '%s\n' "$section" | grep -qF "$w" || { echo "the section does not name $w"; false; }
  done
}

@test "R371 report: shares that do not divide evenly still add up to 100, the largest remainder taking the extra point" {
  edit_record "$TIMES"' | .costs.runs = [
      {id: "plan-1", kind: "plan", session: null, milestone: "M1", started: "2026-12-18T10:00:00Z", ended: "2026-12-18T10:10:00Z", cost: null},
      {id: "build-1", kind: "build", session: null, milestone: "M1", started: "2026-12-18T10:10:00Z", ended: "2026-12-18T10:20:00Z", cost: null},
      {id: "fix-1", kind: "fix", session: null, milestone: "M1", started: "2026-12-18T10:20:00Z", ended: "2026-12-18T10:30:00Z", cost: null}]
    | .costs |= del(.proofs)'
  VBW_NOW=2026-12-18T11:20:00Z ship_m1
  local l sum=0 p
  l=$(line_with 'planning 10 min') || { echo "no time line: $output"; false; }
  for p in $(printf '%s\n' "$l" | grep -oE '[0-9]+%' | tr -d '%'); do sum=$((sum + p)); done
  [ "$sum" -eq 100 ] || { echo "the shares add up to $sum, not 100: $l"; false; }
  [[ "$l" == *'planning 10 min (34%)'* && "$l" == *'building 10 min (33%)'* && "$l" == *'fixing 10 min (33%)'* ]] || { echo "the extra point went to the wrong part: $l"; false; }
}

@test "R371 unknown: a milestone with no recorded runs shows planning, building, fixing and QA as unknown, never as 0" {
  edit_record "$TIMES"' | .costs |= del(.runs)'
  VBW_NOW=2026-12-18T11:20:00Z ship_m1
  line_with 'planning unknown, building unknown, fixing unknown, QA unknown' > /dev/null || { echo "the runs' parts are not unknown: $output"; false; }
  ! printf '%s\n' "$output" | grep -qE '(planning|building|fixing|QA) 0 min' || { echo "an unknown part shown as 0: $output"; false; }
}
