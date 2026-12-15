#!/usr/bin/env bats
# R343 (T323, a user project on 2.1.36; docs/workflows.md "Adding one phase"): a new phase can
# be added for a requirement that already has a phase whose work has not started. vbw apply
# --add places it beside that phase with its own goal and criteria; the existing phase, its
# plans and its rules stay exactly as they were (R116's "change the unstarted phase with a full
# apply instead" is gone). --add still refuses a phase id in use. A full vbw apply never
# refuses a plan the record holds as done for a file that became a protected check file after
# the plan finished, since a finished plan never builds again; the done status is the
# record's, never the document's. A plan not done (planned, building or blocked) or a new plan
# that lists a protected check file is still refused. L1: the kernel on the re-plan fixture.

load helper
load replan-helper
load fixture-helper

built_project() {
  vbw_setup
  replan_project
  printf 'true\n' > tests/c1.sh
  printf 'true\n' > tests/c2.sh
  printf 'true\n' > tests/c3.sh
  replan_accepted full "$(replan_doc '.checks = [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]},
      {id: "C2", req: "R2", run: ["sh", "tests/c2.sh"], files: ["tests/c2.sh"]}]
    | .rules = [{req: "R1", text: "paying works", check: "C1"}, {req: "R2", text: "a receipt is shown", check: "C2"}]')"
  git add -A
  git commit -q -m "chore(test): planned"
}

setup_file() { fixture_build built built_project; }
setup() { fixture_copy built; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# full_doc [JQ]: the milestone as the record holds it, as a full apply document, changed by JQ.
full_doc() {
  jq -c '.milestone.id as $m | {phases: [.phases[] | select(.milestone == $m) | {id, title, reqs, goal, criteria, tier}],
      plans: [.plans[] | {id, phase, title, reqs, files, after, tasks}], checks: .checks,
      rules: [.requirements[] | .id as $q | (.rules // [])[] | {req: $q, text, check}]}' .vbw/record.json | jq -c "${1:-.}"
}
REVIEW='{"phases": [{"id": "P3", "title": "Review fixes", "reqs": ["R1"], "goal": "The review findings on paying are fixed", "criteria": ["each finding has its fix"], "tier": "standard"}],
  "plans": [{"id": "P3.1", "phase": "P3", "title": "Review fixes", "reqs": ["R1"], "files": ["src/review.txt"], "after": []}],
  "checks": [{"id": "C3", "req": "R1", "run": ["sh", "tests/c3.sh"], "files": ["tests/c3.sh"]}],
  "rules": [{"req": "R1", "text": "each review finding is fixed", "check": "C3"}]}'
# protect FILE: FILE becomes a check file of R2 (C9), as a later amendment would make it.
protect() { replan_edit ".checks += [{id: \"C9\", req: \"R2\", run: [\"sh\", \"tests/c2.sh\"], files: [\"$1\"]}]"; }

@test "R343 add: vbw apply --add puts a new phase beside a phase of the same requirement whose work has not started, with its own goal and criteria; that phase, its plans and its rules are unchanged; the same phase id again is refused" {
  local phase plans rules
  jq -e '[.plans[] | select(.phase == "P1") | .status] == ["planned", "planned"]' .vbw/record.json
  phase=$(replan_part '.phases[] | select(.id == "P1")')
  plans=$(replan_part '[.plans[] | select(.phase == "P1")]')
  rules=$(replan_part '.requirements[] | select(.id == "R1") | .rules')
  replan_accepted add "$REVIEW"
  jq -e '(.phases[] | select(.id == "P3")) | .reqs == ["R1"] and .goal == "The review findings on paying are fixed" and .criteria == ["each finding has its fix"]' .vbw/record.json \
    || { jq -c '.phases' .vbw/record.json; false; }
  [ "$(replan_part '.phases[] | select(.id == "P1")')" = "$phase" ] || { echo "P1 changed"; false; }
  [ "$(replan_part '[.plans[] | select(.phase == "P1")]')" = "$plans" ] || { echo "P1's plans changed"; false; }
  [ "$(replan_part '.requirements[] | select(.id == "R1") | .rules[0]')" = "$(printf '%s' "$rules" | jq -cS '.[0]')" ] || { echo "R1's rule changed"; false; }
  replan_refused add "$REVIEW"
  [[ "$output" == *"P3 is already a phase"* ]] || { echo "$output"; false; }
}

@test "R343 protected: a full apply accepts a plan the record holds as done that lists a file which became a protected check file after it finished" {
  replan_start P2.1
  protect src/c.txt
  replan_accepted full "$(full_doc)"
  jq -e '(.plans[] | select(.id == "P2.1")) | .status == "done" and .files == ["src/c.txt"]' .vbw/record.json || { jq -c '.plans' .vbw/record.json; false; }
}

@test "R343 protected: a plan not done by the record (planned, building or blocked), a plan only the document marks done, and a new plan that list a protected check file are still refused with the protected-file words" {
  protect src/c.txt
  replan_refused full "$(full_doc)"
  [[ "$output" == *"src/c.txt is a protected check file"* ]] || { echo "planned: $output"; false; }
  replan_refused full "$(full_doc '(.plans[] | select(.id == "P2.1")).status = "done"')"
  [[ "$output" == *"src/c.txt is a protected check file"* ]] || { echo "done in the document only: $output"; false; }
  local s
  for s in building blocked; do
    replan_edit "(.plans[] | select(.id == \"P2.1\")).status = \"$s\""
    replan_refused full "$(full_doc)"
    [[ "$output" == *"src/c.txt is a protected check file"* ]] || { echo "$s: $output"; false; }
  done
  replan_edit '(.plans[] | select(.id == "P2.1")).status = "done"'
  replan_refused full "$(full_doc '.plans += [{id: "P2.2", phase: "P2", title: "Mail", reqs: ["R2"], files: ["src/c.txt"], after: [], tasks: ["mail"]}]')"
  [[ "$output" == *"src/c.txt is a protected check file"* ]] || { echo "a new plan: $output"; false; }
}

@test "R343 protected: --add and --patch judge the plans as sent, so an unstarted plan of the milestone that lists a protected check file never refuses them; a sent plan listing it is still refused" {
  protect src/c.txt
  replan_accepted patch '{"plans": [{"id": "P1.1", "title": "Pay again"}]}'
  replan_accepted add "$REVIEW"
  jq -e '[.phases[].id] | index("P3") != null' .vbw/record.json
  replan_refused patch '{"plans": [{"id": "P1.1", "files": ["src/c.txt"]}]}'
  [[ "$output" == *"src/c.txt is a protected check file"* ]] || { echo "patch: $output"; false; }
  replan_refused add "$(printf '%s' "$REVIEW" | jq -c '.phases[0].id = "P4" | .plans[0] += {id: "P4.1", phase: "P4", files: ["src/c.txt"]} | .checks[0].id = "C4" | .rules[0].check = "C4"')"
  [[ "$output" == *"src/c.txt is a protected check file"* ]] || { echo "add: $output"; false; }
}
