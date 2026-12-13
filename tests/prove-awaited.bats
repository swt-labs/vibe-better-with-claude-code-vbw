#!/usr/bin/env bats
# R335 (docs/proof.md): a proof with an awaited check writes its evidence. While a plan
# awaits a check (R250) and a plan serving that check's requirement is not done, the
# proof holds the check: the evidence records it as skipped with awaiting true (never
# "waiting", which the record refuses), so the evidence is written and the requirement
# stays unproven; the proof's opening line counts the checks it runs and leaves out only
# the held one. Found in a user project on 2.1.38: an 8.5 h proof refused at the end.
# L1: the kernel on the shop fixture of tests/amend.bats, P1.1 awaiting C3.

load helper
load fixture-helper

# awaiting: R1 (C1 reads src/pay.txt, C3 reads src/receipt.txt) is served by P1.1 and
# P2.1; P1.1 awaits C3 and is done, P2.1 is not built, so C3 is held. Committed, approved.
awaiting() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer gets a receipt\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests
  printf 'grep -qx paid src/pay.txt\n' > tests/pay.sh
  printf 'grep -qx sent src/receipt.txt\n' > tests/receipt.sh
  printf 'grep -qx sent src/receipt.txt\n' > tests/pay-receipt.sh
  jq -nc '{phases: [{id: "P1", title: "Pay", reqs: ["R1"], goal: "pay", criteria: ["pays"], tier: "express"},
                    {id: "P2", title: "Receipt", reqs: ["R2"], goal: "receipt", criteria: ["sends"], tier: "express"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt"], after: [], role: "dev", tasks: ["pay"], awaits: ["C3"]},
            {id: "P2.1", phase: "P2", title: "Receipt", reqs: ["R1", "R2"], files: ["src/receipt.txt"], after: ["P1.1"], role: "dev", tasks: ["send"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]},
             {id: "C2", req: "R2", run: ["sh", "tests/receipt.sh"], files: ["tests/receipt.sh"]},
             {id: "C3", req: "R1", run: ["sh", "tests/pay-receipt.sh"], files: ["tests/pay-receipt.sh"]}],
    rules: [{req: "R1", text: "paid is written", check: "C1"}, {req: "R1", text: "the receipt names the payment", check: "C3"},
            {req: "R2", text: "sent is written", check: "C2"}]}' | "$VBW" apply > /dev/null
  printf 'paid\n' > src/pay.txt
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
  jq '.plans[0].status = "done"' .vbw/record.json > "$TEST_ROOT/r.json" && cp "$TEST_ROOT/r.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
}

setup_file() { fixture_build awaiting awaiting; }
setup() { fixture_copy awaiting; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

@test "R335 evidence: a proof with an awaited check writes its evidence, the check skipped with awaiting true and its tail saying it awaits the plan that builds it; the requirement stays unproven" {
  vbw_run prove
  [[ "$output" != *"refused"* ]] || { echo "$output"; false; }
  jq -e '.evidence != null' .vbw/record.json > /dev/null || { echo "no evidence written: $output"; false; }
  jq -e '.evidence.checks.C3 | .status == "skipped" and .awaiting == true and .exit == null and .seconds == 0
    and .tail == "not run: it awaits the plan that builds it"' .vbw/record.json || { jq -c '.evidence.checks.C3' .vbw/record.json; false; }
  jq -e '.evidence.checks.C1.status == "pass" and .evidence.passed == false and .requirements[0].status != "proven"
    and (.fixes | length) == 0' .vbw/record.json || { jq -c '[.evidence.checks, .evidence.passed, .requirements[0].status, .fixes]' .vbw/record.json; false; }
}

@test "R335 opening: the opening line counts every check the proof runs and leaves out only the held one: three checks, C3 held, reads run again: 2 of 2 units" {
  vbw_run prove
  [[ "$output" == *"run again: 2 of 2 units"* ]] || { echo "$output"; false; }
}

@test "R335 closing: the ran again count leaves out every skipped check, the awaited one and the one left to the main session: C1 ran, C2 awaits, C3 is left, reads 1 of 1 units" {
  run env VBW_LIB="$REPO_ROOT/plugin/lib" bash -c '. "$VBW_LIB/core.sh"; . "$VBW_LIB/prooftime.sh"
    printf "%s" "{\"checks\":{\"C1\":{\"status\":\"pass\"},\"C2\":{\"status\":\"skipped\",\"awaiting\":true},\"C3\":{\"status\":\"skipped\",\"left\":true}}}" | prooftime_lines'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"ran again: 1 of 1 units"* ]] || { echo "$output"; false; }
}
