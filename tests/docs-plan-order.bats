#!/usr/bin/env bats
# R369 (T374; docs/workflows.md "The build step"): a documentation plan (role docs) whose rules
# are checked by a check that a code plan of the same phase makes pass is built after that code
# plan, never in the same wave, so it closes in one build without a reset (P286.2 in M71 and
# P287.2 in M72 were built beside their code plans and had to be reset). The kernel decides it
# from the record, with no after written between the plans: a docs plan waits for every code
# plan of its phase that is not done and that serves the requirement of a check its rules name,
# or whose rules name a check sharing a check file with one of those checks. A docs plan with
# neither link builds in the first wave beside the code plans. A code plan that awaits a check
# a docs plan makes pass while that docs plan waits for it would deadlock (D949): vbw apply
# refuses that plan set in one message naming both plans and the check, with a Next: step.
# L1: the kernel on a fixture project.

load helper
load fixture-helper

# One phase P1. R1: P1.1 (code, src/pay.sh, rule checked by C1) and P1.2 (docs, docs/guide.md,
# rule checked by C2, a check of R1). R2: P1.3 (docs, docs/other.md, its check C3 reads only that
# file): no link. R3: P1.4 (docs, docs/faq.md), whose check C4 shares tests/pay.sh with C1. No
# plan names another in after.
order_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay, and the guide says how\n- R2 [auto] The other page says hello\n- R3 [auto] The FAQ answers how to pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src docs tests
  printf 'echo paid\n' > src/pay.sh
  printf '# Guide\n\nPay with src/pay.sh.\n' > docs/guide.md
  printf 'hello\n' > docs/other.md
  printf '# FAQ\n\npay\n' > docs/faq.md
  printf '[ "$(sh src/pay.sh)" = paid ]\n' > tests/pay.sh
  printf 'sh tests/pay.sh && grep -q pay docs/guide.md\n' > tests/guide.sh
  printf 'grep -q hello docs/other.md\n' > tests/other.sh
  printf 'sh tests/pay.sh && grep -q pay "$1"\n' > tests/faq.sh
  git add -A && git commit -q -m "feat(shop): start"
  order_doc | "$VBW" apply > /dev/null
  "$VBW" approve > /dev/null
}

# order_doc: the fixture's plan set as vbw apply takes it.
order_doc() {
  jq -nc '{phases: [{id: "P1", title: "Pay", reqs: ["R1", "R2", "R3"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.sh"], after: [], role: "dev", tasks: ["pay"]},
            {id: "P1.2", phase: "P1", title: "Guide", reqs: ["R1"], files: ["docs/guide.md"], after: [], role: "docs", tasks: ["guide"]},
            {id: "P1.3", phase: "P1", title: "Other", reqs: ["R2"], files: ["docs/other.md"], after: [], role: "docs", tasks: ["other"]},
            {id: "P1.4", phase: "P1", title: "FAQ", reqs: ["R3"], files: ["docs/faq.md"], after: [], role: "docs", tasks: ["faq"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]},
             {id: "C2", req: "R1", run: ["sh", "tests/guide.sh", "docs/guide.md"], files: ["tests/guide.sh"]},
             {id: "C3", req: "R2", run: ["sh", "tests/other.sh", "docs/other.md"], files: ["tests/other.sh"]},
             {id: "C4", req: "R3", run: ["sh", "tests/faq.sh", "docs/faq.md"], files: ["tests/faq.sh", "tests/pay.sh"]}],
    rules: [{req: "R1", text: "paying prints paid", check: "C1", plan: "P1.1"},
            {req: "R1", text: "the guide says how to pay", check: "C2", plan: "P1.2"},
            {req: "R2", text: "the other page says hello", check: "C3"},
            {req: "R3", text: "the FAQ answers how to pay", check: "C4"}]}'
}

setup_file() { fixture_build order order_project; }
setup() { fixture_copy order; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# build_plans: vbw next --json's build step, its plans sorted and joined by spaces.
build_plans() {
  local out
  out=$("$VBW" next --json < /dev/null) || { echo "vbw next failed: $out"; return 1; }
  printf '%s' "$out" | jq -e '.action == "build"' > /dev/null || { echo "not the build step: $(printf '%s' "$out" | jq -c '{action, instruction}')"; return 1; }
  printf '%s' "$out" | jq -r '.detail.plans | sort | join(" ")'
}
status_of() { jq -r --arg p "$1" '.plans[] | select(.id == $p) | .status' .vbw/record.json; }

# p11_built: P1.1 built as its Dev would: its code committed, a red break of R1.1 recorded, done.
p11_built() {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null || return 1
  printf 'echo paid\n# checked\n' > src/pay.sh
  "$VBW" commit P1.1 "feat(P1.1): pay" src/pay.sh > /dev/null || return 1
  printf 'echo unpaid\n' > src/pay.sh
  "$VBW" mutate P1.1 R1.1 "prints unpaid" src/pay.sh < /dev/null > /dev/null || return 1
  git checkout -q -- src/pay.sh
  "$VBW" plan done P1.1 > /dev/null || return 1
  VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
}

@test "R369 order: with no after between them, the build step lists the code plan and the unlinked docs plan, not the docs plans that wait for the code plan (same requirement, or a check file shared with its check); once the code plan is done, it lists them" {
  local first
  first=$(build_plans) || { echo "$first"; false; }
  [ "$first" = "P1.1 P1.3" ] || { echo "first build step: $first (want P1.1 P1.3)"; false; }
  p11_built || { echo "P1.1 could not be built"; false; }
  local second
  second=$(build_plans) || { echo "$second"; false; }
  case " $second " in *" P1.2 "*) ;; *) echo "after P1.1 is done, the build step lacks P1.2: $second"; false ;; esac
  case " $second " in *" P1.4 "*) ;; *) echo "after P1.1 is done, the build step lacks P1.4: $second"; false ;; esac
  case " $second " in *" P1.1 "*) echo "P1.1 is listed again: $second"; false ;; esac
}

@test "R369 flow: the docs plan built after its code plan closes in its first build: its task commit, the break of its own rule red at once, vbw plan done, no reset" {
  p11_built || { echo "P1.1 could not be built"; false; }
  case " $(build_plans) " in *" P1.2 "*) ;; *) echo "the build step does not list P1.2 once P1.1 is done"; false ;; esac
  VBW_SESSION_ID=s1 "$VBW" run start build P1.2 > /dev/null
  printf '# Guide\n\nPay with src/pay.sh; it prints paid.\n' > docs/guide.md
  "$VBW" commit --task 1 P1.2 "docs(P1.2): guide" docs/guide.md > /dev/null
  printf '# Guide\n' > docs/guide.md
  run "$VBW" mutate P1.2 R1.2 "the guide no longer says how to pay" docs/guide.md < /dev/null
  git checkout -q -- docs/guide.md
  [ "$status" -eq 0 ] || { echo "the break of R1.2: $output"; false; }
  jq -e '[.plans[] | select(.id == "P1.2") | .mutations[] | select(.rule == {req: "R1", k: 2} and .result == "red")] | length == 1' .vbw/record.json > /dev/null \
    || { jq -c '.plans[] | select(.id == "P1.2") | .mutations' .vbw/record.json; false; }
  run "$VBW" plan done P1.2 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(status_of P1.2)" = done ] || { echo "P1.2 is $(status_of P1.2)"; false; }
  jq -e '.plans[] | select(.id == "P1.2") | (has("note") or has("blocked_task")) | not' .vbw/record.json > /dev/null \
    || { jq -c '.plans[] | select(.id == "P1.2")' .vbw/record.json; false; }
  [ "$(git log --format=%s -- .vbw/record.json | grep -c 'P1.2.*\(reset\|planned\)')" -eq 0 ] || { git log --format=%s | head -20; false; }
}

@test "R369 apply: a code plan that awaits a check a docs plan of its phase makes pass, while that docs plan waits for it, is refused in one message naming both plans and the check, with a Next: step; nothing is written" {
  local before
  before=$(cksum < .vbw/record.json)
  order_doc | jq -c '(.plans[] | select(.id == "P1.1")).awaits = ["C2"]' > "$TEST_ROOT/doc.json"
  run "$VBW" apply < "$TEST_ROOT/doc.json"
  [ "$status" -ne 0 ] || { echo "accepted: $output"; false; }
  printf '%s\n' "$output" | grep -E 'P1\.1' | grep -E 'P1\.2' | grep -E 'C2' | grep -qF 'wait for each other' \
    || { echo "no one line naming P1.1, P1.2 and C2 and saying they would wait for each other: $output"; false; }
  printf '%s\n' "$output" | grep -q '^Next: ' || { echo "no Next: step: $output"; false; }
  [ "$(cksum < .vbw/record.json)" = "$before" ] || { echo "the record changed"; false; }
}

@test "R369 apply: a code plan that lists in after the docs plan that waits for it, directly or through a chain, is refused in one message naming both plans, with a Next: step; nothing is written" {
  local before after_ids
  before=$(cksum < .vbw/record.json)
  for after_ids in '["P1.2"]' '["P1.3"]'; do
    order_doc | jq -c --argjson a "$after_ids" '(.plans[] | select(.id == "P1.1")).after = $a | (.plans[] | select(.id == "P1.3")).after = ["P1.2"]' > "$TEST_ROOT/doc.json"
    run "$VBW" apply < "$TEST_ROOT/doc.json"
    [ "$status" -ne 0 ] || { echo "accepted after $after_ids: $output"; false; }
    printf '%s\n' "$output" | grep -E 'P1\.1' | grep -E 'P1\.2' | grep -qF 'wait for each other' \
      || { echo "no one line naming P1.1 and P1.2 and saying they would wait for each other: $output"; false; }
    printf '%s\n' "$output" | grep -q '^Next: ' || { echo "no Next: step: $output"; false; }
    [ "$(cksum < .vbw/record.json)" = "$before" ] || { echo "the record changed"; false; }
  done
}

@test "R369 docs: plugin/agents/lead.md and docs/workflows.md say VBW builds a docs plan after the code plans its checks need, with no after written, and that vbw apply refuses plans that would wait for each other" {
  local lead="$PLUGIN_ROOT/agents/lead.md" wf="$REPO_ROOT/docs/workflows.md"
  [ "$PLUGIN_ROOT" = "$REPO_ROOT/plugin" ] || skip "not the shipped plugin"
  ! grep -qF 'While the check reads code of a plan not done, `vbw mutate` refuses and the docs plan waits for that plan' "$lead" \
    || { echo "lead.md still tells the Lead to wait through vbw mutate refusals"; false; }
  grep -qE 'docs plan[^.]*after the code plan' "$lead" || { echo "lead.md does not say a docs plan is built after the code plan"; false; }
  grep -qE 'docs plan[^.]*after the code plan' "$wf" || { echo "docs/workflows.md does not say a docs plan is built after the code plan"; false; }
  grep -qF 'saying they would wait for each other' "$wf" || { echo "docs/workflows.md does not give vbw apply's refusal of plans that would wait for each other"; false; }
}
