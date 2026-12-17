#!/usr/bin/env bats
# R359 (T363; docs/proof.md, vbw fix done): a fix whose last re-check left checks of
# finished work failing ("F2 broke finished work: ...") carries them into the next round.
# vbw show fix names each such check, with its requirement, its command and the end of
# its kept output; the check ids are kept where the next round reads them, not only in a
# fix done job's result, and the output stays outside .vbw/record.json (the kept output
# of a failing check, D880). Each re-check replaces the list: a check that passes drops
# out, one still failing shows its latest output, and a fix the re-check broke nothing
# for, or that a later round closed, lists none. With the kept output missing or damaged
# the checks are still named and the output is said to be not available. The fixing
# workflow's Dev is told to make them pass. L1: the kernel on a built shop of three
# finished requirements, and the fixing workflow with stubbed agents
# (tests/helpers/run-workflow.js).

load helper
load fixture-helper

RUN="$BATS_TEST_DIRNAME/helpers/run-workflow.js"
WF="$PLUGIN_ROOT/workflows/fixing.js"

# shop_project: R1 (C1 reads src/pay.txt), R2 (C2 reads src/receipt.txt) and R3 (C3
# reads src/stock.txt), built, approved and proved finished; the receipt plan also wrote
# src/pay.txt and src/stock.txt, so a fix of R2 serves the checks that read them. Two
# open fixes of R2. Built once per file.
shop_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer gets a receipt\n- R3 [auto] The stock is counted\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p tests src
  printf 'grep -qx paid src/pay.txt || { echo "pay broken: $(cat src/pay.txt)"; exit 1; }\n' > tests/pay.sh
  printf 'grep -qx sent src/receipt.txt || { echo "receipt broken"; exit 1; }\n' > tests/receipt.sh
  printf 'grep -qx counted src/stock.txt || { echo "stock broken: $(cat src/stock.txt)"; exit 1; }\n' > tests/stock.sh
  jq -nc '{phases: [{id: "P1", title: "Checkout", reqs: ["R1", "R2", "R3"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt"]},
            {id: "P1.2", phase: "P1", title: "Receipt", reqs: ["R2"], files: ["src/receipt.txt", "src/pay.txt", "src/stock.txt"]},
            {id: "P1.3", phase: "P1", title: "Stock", reqs: ["R3"], files: ["src/stock.txt"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]},
             {id: "C2", req: "R2", run: ["sh", "tests/receipt.sh"], files: ["tests/receipt.sh"]},
             {id: "C3", req: "R3", run: ["sh", "tests/stock.sh"], files: ["tests/stock.sh"]}]}' | "$VBW" apply > /dev/null
  printf 'paid\n' > src/pay.txt && printf 'sent\n' > src/receipt.txt && printf 'counted\n' > src/stock.txt
  git add -A && git commit -q -m "feat: built"
  edit_record '.plans[].status = "done"
    | .requirements |= map(.status = "proven")
    | .fixes = [{id: "F1", req: "R2", attempts: 0, status: "open", note: "a"},
                {id: "F2", req: "R2", attempts: 0, status: "open", note: "b"}]'
  "$VBW" approve > /dev/null
}

setup_file() { fixture_build shop shop_project; }
setup() { fixture_copy shop; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

edit_record() {
  jq "$1" .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
}

# set FILE TEXT: commit FILE holding TEXT, as a fix round's Dev would.
set_file() {
  printf '%s\n' "$2" > "$1"
  git commit -q -am "fix: $1 holds $2"
}

# round FIX: one vbw fix done of FIX that leaves it open (status 1, the fix open).
open_round() {
  vbw_run fix done "$1"
  [ "$status" -eq 1 ] && [[ "$output" == *"$1 broke finished work"* ]] || {
    echo "the round did not leave $1 open for broken finished work: status $status: $output"
    return 1
  }
  jq -e --arg f "$1" '(.fixes[] | select(.id == $f)).status == "open"' .vbw/record.json > /dev/null
}

# show_json FIX: vbw show fix FIX --json, in SHOW.
show_json() {
  SHOW=$("$VBW" show fix "$1" --json) || {
    echo "vbw show fix $1 --json failed: $SHOW"
    return 1
  }
}

@test "R359 show: a fix whose re-check broke finished work stays open, and vbw show fix names each broken check with its requirement, its command and the end of its kept output, kept outside the record" {
  set_file src/pay.txt first
  open_round F2
  show_json F2
  printf '%s' "$SHOW" | jq -e '(.broke | map(.id)) == ["C1"] and .broke[0].req == "R1" and .broke[0].run == ["sh", "tests/pay.sh"]
      and (.broke[0].tail | type == "string" and contains("pay broken: first"))' > /dev/null || {
    echo "vbw show fix F2 --json: $SHOW"
    false
  }
  vbw_run show fix F2
  [ "$status" -eq 0 ] && [[ "$output" == *"broke finished work"* ]] && [[ "$output" == *"C1"*"sh tests/pay.sh"* ]] && [[ "$output" == *"pay broken: first"* ]] || {
    echo "vbw show fix F2: $output"
    false
  }
  ! grep -q 'pay broken' .vbw/record.json || {
    echo "the record holds the check's output"
    false
  }
}

@test "R359 show: a fix whose last re-check broke nothing lists no broken check, and once a later round closes it the list is gone" {
  vbw_run fix done F1
  [ "$status" -eq 0 ] || {
    echo "$output"
    false
  }
  show_json F1
  printf '%s' "$SHOW" | jq -e '(.broke // []) == []' > /dev/null || {
    echo "F1 lists broken checks: $SHOW"
    false
  }
  vbw_run show fix F1
  [[ "$output" != *"broke finished work"* ]] || {
    echo "$output"
    false
  }
  set_file src/pay.txt first
  open_round F2
  set_file src/pay.txt paid
  vbw_run fix done F2
  [ "$status" -eq 0 ] || {
    echo "the second round did not close F2: $output"
    false
  }
  show_json F2
  printf '%s' "$SHOW" | jq -e '(.broke // []) == []' > /dev/null || {
    echo "a closed fix still lists broken checks: $SHOW"
    false
  }
  # The kept list is removed with the round that closes the fix, not only hidden by its status.
  [ ! -e .vbw/runtime/broke/F2.json ] || {
    echo "the closed fix's list is still kept: $(cat .vbw/runtime/broke/F2.json)"
    false
  }
  vbw_run show fix F2
  [[ "$output" != *"broke finished work"* ]] || {
    echo "$output"
    false
  }
}

@test "R359 show: each re-check replaces the list: a check that passes again drops out, and one still failing shows its latest output" {
  set_file src/pay.txt first
  set_file src/stock.txt first
  open_round F2
  show_json F2
  printf '%s' "$SHOW" | jq -e '(.broke | map(.id) | sort) == ["C1", "C3"]' > /dev/null || {
    echo "the first round: $SHOW"
    false
  }
  set_file src/stock.txt counted
  set_file src/pay.txt second
  open_round F2
  show_json F2
  printf '%s' "$SHOW" | jq -e '(.broke | map(.id)) == ["C1"] and (.broke[0].tail | contains("pay broken: second") and (contains("first") | not))' > /dev/null || {
    echo "the second round: $SHOW"
    false
  }
}

@test "R359 show: with the kept output missing or damaged, vbw show fix still names the broken checks and says their output is not available" {
  set_file src/pay.txt first
  open_round F2
  rm -rf .vbw/runtime/output
  show_json F2
  printf '%s' "$SHOW" | jq -e '(.broke | map(.id)) == ["C1"] and .broke[0].tail == null' > /dev/null || {
    echo "with the output gone: $SHOW"
    false
  }
  vbw_run show fix F2
  [ "$status" -eq 0 ] && [[ "$output" == *"C1"* ]] && [[ "$output" == *"not available"* ]] || {
    echo "with the output gone: status $status: $output"
    false
  }
  # Damaged: the kept output is a folder, not a file.
  mkdir -p .vbw/runtime/output/C1.log
  show_json F2
  printf '%s' "$SHOW" | jq -e '(.broke | map(.id)) == ["C1"] and .broke[0].tail == null' > /dev/null || {
    echo "with the output damaged: $SHOW"
    false
  }
}

@test "R359 workflow: every Dev of a fix round is told that the checks of finished work its fix broke, as vbw show fix names them, must pass" {
  command -v node > /dev/null 2>&1 || skip "node is not installed"
  local prompts
  prompts=$(node "$RUN" "$WF" '{"groups": [["F1", "F3"], ["F2"]]}' '{}' | jq -c '[.calls[] | select(.opts.agentType == "vbw:dev") | .prompt]')
  printf '%s' "$prompts" | jq -e 'length == 2 and all(.[]; contains("vbw show fix") and contains("finished work"))' > /dev/null || {
    echo "$prompts"
    false
  }
}
