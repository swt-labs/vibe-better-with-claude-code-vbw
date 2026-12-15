#!/usr/bin/env bats
# R342 (T231; docs/workflows.md "vbw apply and rules"): vbw apply refuses a docs plan (role
# docs) for a requirement no plan of which, in the document or already in the record, changes
# code (role dev), while a check of that requirement judges code: a check that names none of
# the files or folders the requirement's docs plans write, in its command or its check files.
# Documentation can never make such a check pass. The refusal names the requirement, the
# check and the next step (add a plan that changes the code, or a check that reads the
# documentation), takes a next-step arm of its own, and writes nothing. A docs plan beside a
# code plan of the same requirement, and a docs plan whose requirement's checks read only
# documentation (or that has no check), are accepted. L1: the kernel on a fixture project.

load helper
load fixture-helper

docs_apply_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] The guide says how to pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src docs tests
  printf 'echo paid\n' > src/pay.sh
  printf '# Guide\n' > docs/guide.md
  printf '[ "$(sh src/pay.sh)" = paid ]\n' > tests/pay.sh
  printf 'grep -q pay docs/guide.md\n' > tests/guide.sh
  printf 'for f in docs/*.md; do grep -q pay "$f"; done\n' > tests/folder.sh
  git add -A && git commit -q -m "feat(shop): start"
}

setup_file() { fixture_build docsapply docs_apply_project; }
setup() { fixture_copy docsapply; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

FALLBACK_NEXT='Next: fix what the message names in the document, then run vbw apply again (vbw doctor checks the record)'

# doc PLANS CHECKS RULES: a one-phase document for R1 and R2 with those plans, checks and rules (JSON arrays).
doc() {
  jq -nc --argjson p "$1" --argjson c "$2" --argjson r "$3" \
    '{phases: [{id: "P1", title: "Pay", reqs: ["R1", "R2"], goal: "g", criteria: ["c"], tier: "standard"}], plans: $p, checks: $c, rules: $r}'
}
DOCS_PLAN='{"id": "P1.2", "phase": "P1", "title": "Guide", "reqs": ["R1", "R2"], "files": ["docs/guide.md"], "after": [], "role": "docs", "tasks": ["guide"]}'
CODE_PLAN='{"id": "P1.1", "phase": "P1", "title": "Pay", "reqs": ["R1"], "files": ["src/pay.sh"], "after": [], "role": "dev", "tasks": ["pay"]}'
PAY_CHECK='{"id": "C1", "req": "R1", "run": ["sh", "tests/pay.sh"], "files": ["tests/pay.sh"]}'
PAY_RULE='{"req": "R1", "text": "paying prints paid", "check": "C1"}'
GUIDE_CHECK='{"id": "C2", "req": "R2", "run": ["sh", "tests/guide.sh"], "files": ["tests/guide.sh"]}'
GUIDE_RULE='{"req": "R2", "text": "the guide names paying", "check": "C2"}'
# A check naming the docs folder, not the file (literals: bash 3.2 unescapes \" inside "$( "..." )").
FOLDER_CHECK='{"id": "C2", "req": "R2", "run": ["sh", "tests/folder.sh"], "files": ["tests/folder.sh"]}'
FOLDER_RULE='{"req": "R2", "text": "every page names paying", "check": "C2"}'
# apply_doc DOC [FLAG]: vbw apply of DOC; status and output like bats' run.
apply_doc() {
  run bash -c 'printf "%s" "$2" | "$1" apply ${3:+"$3"}' _ "$VBW" "$1" "${2:-}"
}

@test "R342 apply: a docs plan for a requirement no plan of which changes code, whose check judges code, is refused naming the requirement, the check and the next step; nothing is written" {
  local sum
  sum=$(cksum < .vbw/record.json)
  apply_doc "$(doc "[$DOCS_PLAN]" "[$PAY_CHECK, $GUIDE_CHECK]" "[$PAY_RULE, $GUIDE_RULE]")"
  [ "$status" -ne 0 ] || { echo "accepted: $output"; false; }
  [ "$(cksum < .vbw/record.json)" = "$sum" ] || { echo "the record changed: $output"; false; }
  [[ "$output" == *P1.2* && "$output" == *R1* && "$output" == *C1* ]] || { echo "the refusal does not name the plan, the requirement and the check: $output"; false; }
  [[ "$output" != *C2* ]] || { echo "C2 reads the guide, yet it is named: $output"; false; }
  local next
  next=$(printf '%s\n' "$output" | sed '/^[[:space:]]*$/d' | tail -n 1)
  [[ "$next" == "Next: "* && "$next" != "$FALLBACK_NEXT" ]] || { echo "no next step of its own: $output"; false; }
  [[ "$next" == *"changes the code"* && "$next" == *"reads the documentation"* ]] || { echo "the next step does not give both ways: $next"; false; }
}

@test "R342 apply: a docs plan beside a code plan of the same requirement is accepted, in the document or with the code plan already in the record" {
  apply_doc "$(doc "[$CODE_PLAN, $DOCS_PLAN]" "[$PAY_CHECK, $GUIDE_CHECK]" "[$PAY_RULE, $GUIDE_RULE]")"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq '(.plans[] | select(.id == "P1.1")).status = "done"' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  apply_doc '{"phases": [{"id": "P2", "title": "Guide again", "reqs": ["R1"], "goal": "g", "criteria": ["c"], "tier": "standard"}],
    "plans": [{"id": "P2.1", "phase": "P2", "title": "Guide again", "reqs": ["R1"], "files": ["docs/guide.md"], "after": [], "role": "docs", "tasks": ["guide"]}],
    "checks": [{"id": "C3", "req": "R1", "run": ["sh", "tests/pay.sh"], "files": ["tests/pay.sh"]}],
    "rules": [{"req": "R1", "text": "paying still prints paid", "check": "C3"}]}' --add
  [ "$status" -eq 0 ] || { echo "--add: $output"; false; }
}

@test "R342 apply: a docs plan whose requirement's checks read only documentation, by file or by folder, or that has no check, is accepted" {
  local only_docs='{"id": "P1.2", "phase": "P1", "title": "Guide", "reqs": ["R2"], "files": ["docs/guide.md"], "after": [], "role": "docs", "tasks": ["guide"]}'
  apply_doc "$(doc "[$CODE_PLAN, $only_docs]" "[$PAY_CHECK]" "[$PAY_RULE]")"
  [ "$status" -eq 0 ] || { echo "no check: $output"; false; }
  apply_doc "$(doc "[$CODE_PLAN, $only_docs]" "[$PAY_CHECK, $GUIDE_CHECK]" "[$PAY_RULE, $GUIDE_RULE]")"
  [ "$status" -eq 0 ] || { echo "a check naming the file: $output"; false; }
  apply_doc "$(doc "[$CODE_PLAN, $only_docs]" "[$PAY_CHECK, $FOLDER_CHECK]" "[$PAY_RULE, $FOLDER_RULE]")"
  [ "$status" -eq 0 ] || { echo "a check naming the folder: $output"; false; }
}
