#!/usr/bin/env bats
# R324 (T227, D786; docs/proof.md): a main-session check never makes a rule pass or fail by
# accident inside an agent. vbw apply refuses a rule whose only check is a main-session one
# unless the rule is marked for main-session trials ("main": true). A builder's vbw check
# --expect-red and vbw mutate (immediate, --queue and --run) skip main-session checks and never
# read their absence as red or as a caught break; for a rule only a main-session check tests,
# the main session runs its red-first run and its breaks with vbw check --main between the
# waves, recorded as a builder's are. vbw prove inside an agent (QA's vbw prove --full
# included) leaves main-session checks to the main session, never counting them as passing;
# the main session's vbw prove runs them with the others and reuses them like any other check.
# L1: the kernel on a fixture project at tier standard; the gate counts its runs in
# $HOME/gate.log and the quick check in $HOME/c1.log (HOME is the test's own).

load helper
load fixture-helper

trials_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A receipt prints\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests
  printf 'unpaid\n' > src/pay.txt
  printf 'none\n' > src/receipt.txt
  printf 'printf "ran\\n" >> "$HOME/c1.log"\ngrep -qx paid src/pay.txt\n' > tests/c1.sh
  printf 'printf "ran\\n" >> "$HOME/gate.log"\ngrep -qx paid src/pay.txt\n' > tests/gate.sh
  printf 'grep -qx printed src/receipt.txt\n' > tests/c3.sh
  git add -A && git commit -q -m "feat(shop): start"
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1", "R2"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt"], after: [], tasks: ["pay"]},
            {id: "P1.2", phase: "P1", title: "Receipt", reqs: ["R2"], files: ["src/receipt.txt"], after: ["P1.1"], tasks: ["receipt"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]},
             {id: "C2", req: "R1", run: ["sh", "tests/gate.sh"], files: ["tests/gate.sh"], main: true},
             {id: "C3", req: "R2", run: ["sh", "tests/c3.sh"], files: ["tests/c3.sh"]}],
    rules: [{req: "R1", text: "paying records paid", check: "C1"},
            {req: "R1", text: "the merge gates pass", check: "C2", main: true},
            {req: "R2", text: "the receipt prints", check: "C3"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
}

setup_file() { fixture_build trials trials_project; }
setup() { fixture_copy trials; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

runs_of() { [ -f "$HOME/$1.log" ] && wc -l < "$HOME/$1.log" | tr -d ' ' || echo 0; }
status_of() { jq -r --arg p "$1" '.plans[] | select(.id == $p) | .status' .vbw/record.json; }
# r12_breaks: the recorded breaks of the main-only rule R1.2 that carry a result.
r12_breaks() { jq -c '[.plans[] | select(.id == "P1.1") | (.mutations // [])[] | select(.rule.req == "R1" and .rule.k == 2 and has("result"))]' .vbw/record.json; }

# builder_wave: the builder's side of P1.1 in a build run: red first, the code, a break of
# each rule (R1.2's queued and run), plan done; the run ends. Asserts what the builder's
# commands leave of the main-session check: nothing run, nothing judged.
builder_wave() {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null
  run "$VBW" check --expect-red < /dev/null
  [ "$status" -eq 0 ] || { echo "red first: $output"; return 1; }
  [[ "$output" == *"C2"*"main session"* ]] || { echo "the red-first run does not say C2 is left to the main session: $output"; return 1; }
  [ "$(runs_of gate)" = 0 ] || { echo "the builder's red-first run ran the main-session check"; return 1; }
  jq -e '.plans[] | select(.id == "P1.1") | .red_runs[-1].checks | has("C1") and (has("C2") | not)' .vbw/record.json > /dev/null \
    || { echo "the red-first run recorded C2: $(jq -c '.plans[] | select(.id == "P1.1") | .red_runs' .vbw/record.json)"; return 1; }
  printf 'paid\n' > src/pay.txt
  "$VBW" commit P1.1 "feat(pay): pay" > /dev/null
  printf 'unpaid\n' > src/pay.txt
  run "$VBW" mutate P1.1 R1.1 "records unpaid" src/pay.txt < /dev/null
  [ "$status" -eq 0 ] || { echo "the break of R1.1: $output"; return 1; }
  if [ -z "${1:-}" ]; then
    printf 'nothing\n' > src/pay.txt
    run "$VBW" mutate P1.1 R1.2 "records nothing" src/pay.txt < /dev/null
    [ "$(runs_of gate)" = 0 ] && [ "$(r12_breaks)" = '[]' ] || { echo "an immediate break of R1.2 ran or judged the gate: $output $(r12_breaks)"; return 1; }
  fi
  # the queued break: the gate sees "free" unless the caller passes a break the gate cannot see
  printf '%s\n' "${1:-free}" > src/pay.txt
  run "$VBW" mutate P1.1 R1.2 --queue "the gate sees free" src/pay.txt < /dev/null
  [ "$status" -eq 0 ] || { echo "queueing the break of R1.2: $output"; return 1; }
  printf 'paid\n' > src/pay.txt
  run "$VBW" mutate P1.1 --run < /dev/null
  [ "$(runs_of gate)" = 0 ] || { echo "vbw mutate --run ran the main-session check"; return 1; }
  [ "$(r12_breaks)" = '[]' ] || { echo "a builder's break of R1.2 was judged: $(r12_breaks)"; return 1; }
  run "$VBW" plan done P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "plan done: $output"; return 1; }
  [ "$(status_of P1.1)" = waiting ] || { echo "P1.1 is $(status_of P1.1), not waiting"; return 1; }
  VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
}

@test "R324 trials apply: vbw apply refuses a rule whose only check is a main-session check unless the rule is marked for main-session trials, naming the rule" {
  "$VBW" spec add auto "A refund can be given" > /dev/null
  local doc
  doc='{"phases": [{"id": "P2", "title": "Refunds", "reqs": ["R3"], "goal": "g", "criteria": ["c"]}],
    "plans": [{"id": "P2.1", "phase": "P2", "title": "Refund", "reqs": ["R3"], "files": ["src/refund.txt"], "after": [], "tasks": ["refund"]}],
    "checks": [{"id": "C4", "req": "R3", "run": ["sh", "tests/gate.sh"], "files": ["tests/gate.sh"], "main": true},
               {"id": "C5", "req": "R3", "run": ["true"], "files": []}],
    "rules": [{"req": "R3", "text": "the refund gate passes", "check": "C4"},
              {"req": "R3", "text": "a refund is recorded", "check": "C5"}]}'
  local sum
  sum=$(cksum < .vbw/record.json)
  run "$VBW" apply --add <<< "$doc"
  [ "$status" -ne 0 ] || { echo "accepted an unmarked rule on a main-session check: $output"; false; }
  [[ "$output" == *"the refund gate passes"* || "$output" == *"R3.1"* ]] || { echo "the refusal does not name the rule: $output"; false; }
  [[ "$output" != *"a refund is recorded"* ]] || { echo "the refusal names the rule a builder's check covers: $output"; false; }
  [ "$(cksum < .vbw/record.json)" = "$sum" ] || { echo "the refusal changed the record"; false; }
  run "$VBW" apply --add <<< "$(printf '%s' "$doc" | jq -c '.rules[0].main = true')"
  [ "$status" -eq 0 ] || { echo "a marked rule was refused: $output"; false; }
}

@test "R324 trials apply: a full apply and a patch judge the same way" {
  local sum
  sum=$(cksum < .vbw/record.json)
  run "$VBW" apply --patch <<< '{"rules": [{"req": "R1", "text": "the gate passes again", "check": "C2"}]}'
  [ "$status" -ne 0 ] || { echo "--patch accepted an unmarked rule on a main-session check: $output"; false; }
  [[ "$output" == *"the gate passes again"* && "$output" == *"main"* ]] || { echo "the --patch refusal does not name the rule: $output"; false; }
  [[ "$output" != *"the receipt prints"* ]] || { echo "the --patch refusal names a rule a builder's check covers: $output"; false; }
  [ "$(cksum < .vbw/record.json)" = "$sum" ] || { echo "the --patch refusal changed the record"; false; }
  run "$VBW" apply --patch <<< '{"rules": [{"req": "R1", "text": "the gate passes again", "check": "C2", "main": true}]}'
  [ "$status" -eq 0 ] || { echo "a marked rule was refused by --patch: $output"; false; }
  local doc
  doc='{"phases": [{"id": "P1", "title": "Shop", "reqs": ["R1", "R2"], "goal": "g", "criteria": ["c"], "tier": "standard"}],
    "plans": [{"id": "P1.1", "phase": "P1", "title": "Pay", "reqs": ["R1"], "files": ["src/pay.txt"], "after": [], "tasks": ["pay"]},
              {"id": "P1.2", "phase": "P1", "title": "Receipt", "reqs": ["R2"], "files": ["src/receipt.txt"], "after": ["P1.1"], "tasks": ["receipt"]}],
    "checks": [{"id": "C1", "req": "R1", "run": ["sh", "tests/c1.sh"], "files": ["tests/c1.sh"]},
               {"id": "C2", "req": "R1", "run": ["sh", "tests/gate.sh"], "files": ["tests/gate.sh"], "main": true},
               {"id": "C3", "req": "R2", "run": ["sh", "tests/c3.sh"], "files": ["tests/c3.sh"]}],
    "rules": [{"req": "R1", "text": "paying records paid", "check": "C1"},
              {"req": "R1", "text": "the merge gates pass", "check": "C2"},
              {"req": "R2", "text": "the receipt prints", "check": "C3"}]}'
  run "$VBW" apply <<< "$doc"
  [ "$status" -ne 0 ] || { echo "a full apply accepted an unmarked rule on a main-session check: $output"; false; }
  [[ "$output" == *"the merge gates pass"* ]] || { echo "the full-apply refusal does not name the rule: $output"; false; }
  run "$VBW" apply <<< "$(printf '%s' "$doc" | jq -c '.rules[1].main = true')"
  [ "$status" -eq 0 ] || { echo "a marked rule was refused by a full apply: $output"; false; }
}

@test "R324 trials builder: a builder's red-first run, immediate, queued and queued-run breaks skip the main-session check and never judge it; plan done leaves the main-only rule's trials to the main session" {
  builder_wave
}

@test "R324 trials main: between the waves vbw next asks for the main-only rule's trials, and vbw check --main runs its red-first run on the code before the plan and its queued breaks, recorded as a builder's, before the plan is done" {
  builder_wave
  local next
  next=$("$VBW" next --json < /dev/null)
  [ "$(printf '%s' "$next" | jq -c '[.action, .detail.checks, .detail.plans]')" = '["main",["C2"],["P1.1"]]' ] || { echo "$next"; false; }
  printf '%s' "$next" | jq -e '.detail | tostring | contains("R1.2")' > /dev/null || { echo "the main step does not name R1.2's trials: $next"; false; }
  run "$VBW" check --main < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.plans[] | select(.id == "P1.1") | any(.red_runs[]; .first == true and .checks.C2 == "red")' .vbw/record.json > /dev/null \
    || { echo "no red-first run of C2 before the plan: $(jq -c '.plans[] | select(.id == "P1.1") | .red_runs' .vbw/record.json)"; false; }
  [ "$(r12_breaks | jq -c 'map(.result)')" != '[]' ] && r12_breaks | jq -e 'all(.[]; .result == "red")' > /dev/null || { echo "R1.2's queued break was not recorded caught: $(r12_breaks)"; false; }
  [ "$(status_of P1.1)" = done ] || { echo "P1.1 is $(status_of P1.1)"; false; }
  [ "$(runs_of gate)" -ge 3 ] || { echo "the gate ran $(runs_of gate) times: red first, the break and the current code need three"; false; }
}

@test "R324 trials main: a queued break of the main-only rule still runs and is recorded when another plan of the wave committed code after it was queued" {
  builder_wave
  printf 'other\n' > src/other.txt
  git add src/other.txt && git commit -q -m "feat(P1.2): another plan's code"
  run "$VBW" check --main < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" != *"queued at another commit"* ]] || { echo "the break was dropped as stale: $output"; false; }
  [ "$(r12_breaks | jq -c 'map(.result)')" != '[]' ] && r12_breaks | jq -e 'all(.[]; .result == "red")' > /dev/null || { echo "R1.2's queued break was not recorded caught: $(r12_breaks)"; false; }
  [ "$(status_of P1.1)" = done ] || { echo "P1.1 is $(status_of P1.1)"; false; }
}

@test "R324 trials prove: a proof inside an agent leaves the main-session check to the main session and never counts it as passing; the main session's proof runs it with the others and reuses it like any other check" {
  builder_wave
  "$VBW" check --main > /dev/null
  # The between-wave run's pass is kept where the reuse reads it: a proof on the same code runs
  # no main-session check again.
  local kept
  kept=$(runs_of gate)
  "$VBW" prove > /dev/null 2>&1 || true
  [ "$(runs_of gate)" = "$kept" ] || { echo "the proof ran C2 again though vbw check --main passed it on this code"; false; }
  # The code changes after the between-wave run, so no earlier pass of C2 vouches for it.
  printf 'paid\nchecked\n' > src/pay.txt
  "$VBW" commit P1.1 "fix(pay): note" > /dev/null
  local gate
  gate=$(runs_of gate)
  VBW_SESSION_ID=s1 "$VBW" run start qa > /dev/null
  run "$VBW" prove --full < /dev/null
  [ "$(runs_of gate)" = "$gate" ] || { echo "a proof inside an agent ran the main-session check"; false; }
  [[ "$output" == *"C2"*"main session"* ]] || { echo "the proof does not say C2 is left to the main session: $output"; false; }
  jq -e '(.requirements[] | select(.id == "R1") | .status != "proven") and ((.evidence.checks.C2.status // "") != "pass")' .vbw/record.json > /dev/null \
    || { jq -c '{r: [.requirements[] | {id, status}], c2: .evidence.checks.C2}' .vbw/record.json; false; }
  VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
  "$VBW" prove > /dev/null 2>&1 || true
  [ "$(runs_of gate)" -gt "$gate" ] || { echo "the main session's proof did not run C2"; false; }
  jq -e '(.requirements[] | select(.id == "R1") | .status == "proven") and .evidence.checks.C2.status == "pass"' .vbw/record.json > /dev/null \
    || { jq -c '{r: [.requirements[] | {id, status}], c2: .evidence.checks.C2}' .vbw/record.json; false; }
  local c1 g
  c1=$(runs_of c1)
  g=$(runs_of gate)
  "$VBW" prove > /dev/null 2>&1 || true
  [ $(( $(runs_of gate) - g )) = $(( $(runs_of c1) - c1 )) ] || { echo "the second proof treated C2 and C1 differently: gate +$(( $(runs_of gate) - g )), C1 +$(( $(runs_of c1) - c1 ))"; false; }
}

@test "R324 trials main uncaught: vbw check --main keeps the plan waiting and names the rule when no queued break of the main-only rule makes the gate fail" {
  # the queued break leaves a line the gate still accepts ("paid" stays on its own line)
  builder_wave 'paid
extra'
  run "$VBW" check --main < /dev/null
  [ "$status" -ne 0 ] || { echo "vbw check --main succeeded with an uncaught break of R1.2: $output"; false; }
  [[ "$output" == *"R1.2"* ]] || { echo "the rule is not named: $output"; false; }
  [[ "$output" == *"the plans stay waiting: P1.1"* ]] || { echo "$output"; false; }
  [ "$(status_of P1.1)" = waiting ] || { echo "P1.1 is $(status_of P1.1)"; false; }
}
