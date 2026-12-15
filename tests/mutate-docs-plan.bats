#!/usr/bin/env bats
# R342 (T231, T240, T300, T318, T324; docs/workflows.md "The mutation check"): a plan that
# changes only documentation (role docs) finishes on its own. vbw mutate PLAN Rn.k --none on
# a docs plan is accepted, and records that the plan needs no break of the rule, when the
# rule's check reads
#   - code another plan of the requirement owns whose recorded red break covers the rule
#     (the line names that plan: "P1.1's recorded break covers it");
#   - only protected check files ("a protected check file", though the docs plan lists it);
#   - files a plan of the requirement owns that is done ("P1.0, which is done").
# It is refused while the check reads code a plan that is not done owns and no break of that
# plan covers the rule: the refusal says which plan the rule waits for and that the docs plan
# waits for that break, never "break the rule in that code instead". A file break on a file
# outside the docs plan's files gives the same answer. The Docs agent's and the Lead's specs
# use the kernel's words (the WORDS below). A docs plan goes from its task commits to vbw
# plan done with the Docs agent's commands alone. L1: the kernel on a fixture project.

load helper
load fixture-helper

# The words vbw mutate, plugin/agents/docs.md and plugin/agents/lead.md share.
COVERS="recorded break covers it"
NEEDS_NONE="needs no break of it"
PROTECTED="a protected check file"
IS_DONE="which is done"
WAITS="waits for"

# R1 has three plans: P1.0 (code, done) owns src/old.sh, P1.1 (code, building) owns
# src/pay.sh, P1.3 (docs, building) owns docs/guide.md and lists docs/ref.md, a file C2
# protects (it became a check file after P1.3 was planned, as in T318). C1 reads src/pay.sh,
# C2 reads docs/ref.md, C3 reads src/old.sh. R1.1 is P1.1's rule; R1.2 and R1.3 are P1.3's.
docs_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay, and the guide says how\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src docs tests
  printf 'echo paid\n' > src/pay.sh
  printf 'echo old\n' > src/old.sh
  printf '# Guide\n\nPay with src/pay.sh.\n' > docs/guide.md
  printf 'reference\n' > docs/ref.md
  printf '[ "$(sh src/pay.sh)" = paid ]\n' > tests/pay.sh
  printf 'grep -q reference docs/ref.md\n' > tests/ref.sh
  printf '[ "$(sh src/old.sh)" = old ]\n' > tests/old.sh
  jq -nc '{phases: [{id: "P1", title: "Pay", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.0", phase: "P1", title: "Old path", reqs: ["R1"], files: ["src/old.sh"], after: [], role: "dev", tasks: ["old"]},
            {id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.sh"], after: [], role: "dev", tasks: ["pay"]},
            {id: "P1.3", phase: "P1", title: "Guide", reqs: ["R1"], files: ["docs/guide.md"], after: [], role: "docs", tasks: ["guide"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]},
             {id: "C2", req: "R1", run: ["sh", "tests/ref.sh"], files: ["tests/ref.sh", "docs/ref.md"]},
             {id: "C3", req: "R1", run: ["sh", "tests/old.sh"], files: ["tests/old.sh"]}],
    rules: [{req: "R1", text: "paying prints paid", check: "C1", plan: "P1.1"},
            {req: "R1", text: "the reference ships", check: "C2", plan: "P1.3"},
            {req: "R1", text: "the old path still answers", check: "C3", plan: "P1.3"}]}' | "$VBW" apply > /dev/null
  jq '(.plans[] | select(.id == "P1.0")).status = "done" | (.plans[] | select(.id == "P1.3")).files += ["docs/ref.md"]' .vbw/record.json > "$TEST_ROOT/edit.json" \
    && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 P1.3 > /dev/null
}

setup_file() { fixture_build docs docs_project; }
setup() { fixture_copy docs; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

record_sum() { cksum < .vbw/record.json; }
breaks() { jq -c --arg p "$1" '[.plans[] | select(.id == $p) | .mutations // [] | .[]]' .vbw/record.json; }
status_of() { jq -r --arg p "$1" '.plans[] | select(.id == $p) | .status' .vbw/record.json; }
# says WORD...: the last run's output holds every WORD.
says() {
  local w
  for w in "$@"; do [[ "$output" == *"$w"* ]] || { echo "the output lacks '$w':"; echo "$output"; return 1; }; done
}
# none PLAN RULE REASON: vbw mutate PLAN RULE --none REASON, accepted.
none_ok() {
  run "$VBW" mutate "$1" "$2" --none "$3" < /dev/null
  [ "$status" -eq 0 ] || { echo "$2 --none refused: $output"; return 1; }
}
# p11_red: P1.1 commits its code and records a red break of R1.1, as its Dev would.
p11_red() {
  printf 'echo paid\n# checked\n' > src/pay.sh
  "$VBW" commit P1.1 "feat(P1.1): pay" src/pay.sh > /dev/null
  printf 'echo unpaid\n' > src/pay.sh
  "$VBW" mutate P1.1 R1.1 "prints unpaid" src/pay.sh < /dev/null > /dev/null
  git checkout -q -- src/pay.sh
  [ "$(breaks P1.1 | jq -r '[.[] | select(.result == "red")] | length')" = 1 ] || { breaks P1.1; return 1; }
}
# p13_task: the Docs agent's task commit of P1.3.
p13_task() {
  printf '# Guide\n\nPay with src/pay.sh; it prints paid.\n' > docs/guide.md
  "$VBW" commit --task 1 P1.3 "docs(P1.3): guide" docs/guide.md > /dev/null
}

@test "R342 mutate: a docs plan's --none on a rule whose check reads another plan's code is accepted once that plan's red break covers it, the line naming that plan; the entry is the rule --none entry" {
  p11_red
  none_ok P1.3 R1.1 "the guide states nothing C1 tests"
  says "P1.1's $COVERS" "P1.3 $NEEDS_NONE" "the guide states nothing C1 tests"
  breaks P1.3 | jq -e 'length == 1 and (.[0] | .rule == {req: "R1", k: 1} and .none == "the guide states nothing C1 tests" and (.head | test("^[0-9a-f]{40}$")))' \
    || { breaks P1.3; false; }
}

@test "R342 mutate: a docs plan's --none is accepted when the check reads only protected check files, or files of a plan that is done, the reason line naming the file" {
  none_ok P1.3 R1.2 "docs/ref.md is a check file"
  says docs/ref.md "$PROTECTED" "P1.3 $NEEDS_NONE"
  none_ok P1.3 R1.3 "the old path is P1.0's, finished"
  says src/old.sh "P1.0, $IS_DONE" "P1.3 $NEEDS_NONE"
  [ "$(breaks P1.3 | jq length)" = 2 ] || { breaks P1.3; false; }
}

@test "R342 mutate: a docs plan's --none is refused while the check reads code of a plan not done whose breaks do not cover the rule: the refusal names the plan it waits for, nothing is written" {
  local sum
  sum=$(record_sum)
  run "$VBW" mutate P1.3 R1.1 --none "the guide states nothing C1 tests" < /dev/null
  [ "$status" -ne 0 ] || { echo "accepted: $output"; false; }
  [ "$(record_sum)" = "$sum" ] || { echo "the record changed: $output"; false; }
  says "R1.1 $WAITS P1.1" "P1.3 $WAITS"
  printf '%s\n' "$output" | grep -E '^Next:' | grep -qF 'vbw mutate P1.3 R1.1 --none' || { echo "the Next: line does not give the --none to run once P1.1 broke R1.1:"; echo "$output"; false; }
  [[ "$output" != *"break the rule in that code instead"* ]] || { echo "the refusal points the docs plan at the code: $output"; false; }
}

@test "R342 mutate: a docs plan's break of a file outside its files gives the same answer as its --none: the --none command when the rule needs no break of it, the plan it waits for otherwise" {
  local sum
  sum=$(record_sum)
  printf 'echo older\n' > src/old.sh
  run "$VBW" mutate P1.3 R1.3 "prints older" src/old.sh < /dev/null
  git checkout -q -- src/old.sh
  [ "$status" -ne 0 ] || { echo "accepted: $output"; false; }
  says "vbw mutate P1.3 R1.3 --none"
  printf 'echo unpaid\n' > src/pay.sh
  run "$VBW" mutate P1.3 R1.1 "prints unpaid" src/pay.sh < /dev/null
  git checkout -q -- src/pay.sh
  [ "$status" -ne 0 ] || { echo "accepted: $output"; false; }
  says "R1.1 $WAITS P1.1"
  [ "$(record_sum)" = "$sum" ] || { echo "the record changed"; false; }
}

@test "R342 mutate: a code plan's break of a file outside its files is refused as before, and runs no check to record reads" {
  local sum
  sum=$(record_sum)
  printf 'echo older\n' > src/old.sh
  run "$VBW" mutate P1.1 R1.1 "prints older" src/old.sh < /dev/null
  git checkout -q -- src/old.sh
  [ "$status" -ne 0 ] || { echo "accepted: $output"; false; }
  says "break only the code the plan builds"
  [[ "$output" != *"running C"* ]] || { echo "a check ran for a code plan: $output"; false; }
  [ "$(record_sum)" = "$sum" ] || { echo "the record changed"; false; }
}

@test "R342 flow: a docs plan whose rules read a protected check file and a finished plan's file goes from its task commit to vbw plan done with the Docs agent's commands alone" {
  p13_task
  none_ok P1.3 R1.2 "docs/ref.md is a check file"
  none_ok P1.3 R1.3 "the old path is P1.0's, finished"
  run "$VBW" plan done P1.3 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(status_of P1.3)" = done ]
}

@test "R342 flow: a docs plan that completes its requirement after the code plan broke its rule goes from its task commit to vbw plan done with the Docs agent's commands alone" {
  p11_red
  run "$VBW" plan done P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "P1.1: $output"; false; }
  p13_task
  none_ok P1.3 R1.1 "the guide states nothing C1 tests"
  none_ok P1.3 R1.2 "docs/ref.md is a check file"
  none_ok P1.3 R1.3 "the old path is P1.0's, finished"
  run "$VBW" plan done P1.3 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(status_of P1.3)" = done ]
}

@test "R342 spec: plugin/agents/docs.md and plugin/agents/lead.md give vbw mutate's cases and next steps in its words, and lead.md gives vbw apply's docs plan refusal" {
  local f w
  for f in "$PLUGIN_ROOT/agents/docs.md" "$PLUGIN_ROOT/agents/lead.md"; do
    for w in "$COVERS" "$NEEDS_NONE" "$PROTECTED" "$IS_DONE" "$WAITS" "--none"; do
      grep -qF -- "$w" "$f" || { echo "${f##*/} lacks '$w'"; false; }
    done
  done
  grep -qF 'changes code' "$PLUGIN_ROOT/agents/lead.md" || { echo "lead.md does not say a docs plan needs a plan that changes code"; false; }
  grep -qF 'reads the documentation' "$PLUGIN_ROOT/agents/lead.md" || { echo "lead.md does not give the other way: a check that reads the documentation"; false; }
}
