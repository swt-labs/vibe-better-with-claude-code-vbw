#!/usr/bin/env bats
# R332 (T343; docs/proof.md, Checks that run alone): checks marked alone never stall
# a run in its middle. vbw prove, vbw check and vbw fix done start every shared unit
# (a check or a test file that may run beside others) first, as many at once as the
# slot limit allows, and the units marked alone after them, one at a time, whatever
# order the ids come in (an alone check listed first still runs last). In vbw prove
# the shared checks and the shared test files are one pool; prove's own commands and
# the alone checks start after the last of them. Results and evidence stay in the
# checks' own order. Edge cases: only alone units, only shared units, no units, slot
# limit 1, an alone unit that names its own slot copy. Another command's unit at the
# gate still makes an alone unit wait for it, and a stop while the alone units run
# keeps every finished result, the shared ones included.
# L1: each unit logs "start NAME KIND" and "end NAME KIND" to one log; a shared unit
# waits (on a condition, at most 10 s) until as many shared units run as the limit
# allows, so the log shows how wide the run was and in what order the units started.

load helper
load fixture-helper

# mark.sh NAME KIND: log the unit's start and end. A shared unit waits until
# min(PEERS, TOTAL less the shared units that ended) shared units run at once (at most
# 10 s); an alone unit named in HOLD waits for $MARK/release, its pid in $MARK.
MARK_SH='echo "start $1 $2" >> "$LOG"
if [ "$2" = shared ]; then
  n=0
  while [ "$n" -lt 200 ]; do
    s=$(grep -c "^start .* shared$" "$LOG")
    e=$(grep -c "^end .* shared$" "$LOG")
    need=${PEERS:-1}
    [ $((TOTAL - e)) -ge "$need" ] || need=$((TOTAL - e))
    [ $((s - e)) -lt "$need" ] || break
    sleep 0.05
    n=$((n + 1))
  done
elif [ "${HOLD:-}" = "$1" ]; then
  echo "$$" > "$MARK/pid.$1"
  : > "$MARK/start.$1"
  while [ ! -e "$MARK/release" ]; do sleep 0.1; done
fi
[ -z "${WHERE:-}" ] || pwd -P > "$WHERE/$1"
echo "end $1 $2" >> "$LOG"'

alone_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'paid\n' > src/pay.txt
  printf '%s\n' "$MARK_SH" > tests/mark.sh
  printf 'sh tests/mark.sh T1 shared\n' > tests/t_1.sh
  printf 'sh tests/mark.sh T2 shared\n' > tests/t_2.sh
  printf 'true\n' > tests/all.sh
  export LOG="$TEST_ROOT/log" MARK="$TEST_ROOT/mark"
  mkdir -p "$MARK"
  : > "$LOG"
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n\n## Commands\n\n- test: sh tests/all.sh\n- lint: sh tests/mark.sh L1 alone\n\n## Test files\n\n- run: sh {file}\n- files: tests/t_*.sh\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  # The record lists an alone check first and another in the middle.
  jq '.checks = [{id:"C1", req:"R1", run:["sh","tests/mark.sh","C1","alone"], alone: true},
      {id:"C2", req:"R1", run:["sh","tests/mark.sh","C2","shared"]},
      {id:"C3", req:"R1", run:["sh","tests/mark.sh","C3","shared"]},
      {id:"C4", req:"R1", run:["sh","tests/mark.sh","C4","alone"], alone: true},
      {id:"C5", req:"R1", run:["sh","tests/mark.sh","C5","shared"]},
      {id:"C6", req:"R1", run:["sh","tests/mark.sh","C6","shared"]}]
    | .checks[].files = ["tests/mark.sh"]
    | .phases = [{id:"P1", title:"Pay", reqs:["R1"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Pay", reqs:["R1"], files:["src/pay.txt"], after:[], status:"done"}]
    | del(.requirements[]?.rules) | .protected = ["tests/mark.sh"] | .schema = ([.schema, 4] | max)' .vbw/record.json > "$TEST_ROOT/e.json"
  cp "$TEST_ROOT/e.json" .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  "$VBW" config set check_jobs 2 > /dev/null
}

setup_file() { fixture_build alone alone_project; }
setup() {
  fixture_copy alone
  # A proof marks its own units (VBW_PROOF_UNIT, R257), which would make the kernel
  # under test run one unit at a time.
  unset VBW_PROOF_UNIT
  : > "$LOG"
  export PEERS=2
  PROOF=
}
teardown() {
  touch "$MARK/release" 2> /dev/null || true
  [ -z "${PROOF:-}" ] || kill -KILL "$PROOF" 2> /dev/null || true
  [ -z "${SIB:-}" ] || kill -KILL "$SIB" 2> /dev/null || true
  wait 2> /dev/null || true
  vbw_teardown
}
teardown_file() { fixture_teardown; }

# order_ok SHARED: the log shows every alone unit starting after all SHARED shared
# units ended, never two alone units at once and no shared unit while one runs;
# prints the most shared units that ran at once.
order_ok() {
  awk -v total="$1" '
    $1 == "start" && $3 == "shared" { s++; run++; if (run > peak) peak = run; if (al > 0) bad = bad "shared " $2 " started beside an alone unit\n" }
    $1 == "end" && $3 == "shared" { run--; e++ }
    $1 == "start" && $3 == "alone" { if (e < total) bad = bad "alone " $2 " started after " e+0 " of " total " shared units ended\n"
      if (al > 0) bad = bad "alone " $2 " started beside another alone unit\n"; al++ }
    $1 == "end" && $3 == "alone" { al-- }
    END { if (e != total) bad = bad e+0 " shared units ended, not " total "\n"
      if (bad != "") { printf "%s", bad; exit 1 } print peak }' "$LOG"
}

# peak_is N SHARED: the order holds and N shared units ran at once.
peak_is() {
  local p
  p=$(order_ok "$2") || { echo "$p"; cat "$LOG"; return 1; }
  [ "$p" -eq "$1" ] || { echo "at most $p shared units ran at once, not $1"; cat "$LOG"; return 1; }
}

# lib SNIPPET: SNIPPET with the runner and the clean copies loaded; unit NAME ALONE [SLOT] gives a unit.
lib() {
  vbw_kernel 'set -u; . "$VBW_LIB/checks.sh"; . "$VBW_LIB/proofcopy.sh"; mkdir -p "$VBW_RUNTIME"
    CHECK_OUT=$(mktemp -d "$VBW_RUNTIME/run.XXXXXX"); CHECK_HELD=
    unit() { local k=shared; [ "$2" = false ] || k=alone
      jq -nc --arg n "$1" --arg k "$k" --argjson al "$2" --arg s "${3:-}" "{name: \$n, out: (\$n + \".out\"), argv: [\"sh\", \"tests/mark.sh\", \$n, \$k], timeout: 30, exit: 0, output: \"\", alone: \$al}
        + (if \$s == \"\" then {} else {slot: (\$s | tonumber)} end)"; }
    '"$1"
}

@test "R332 run: the runner starts the shared units first, up to the slot limit, and the alone unit listed first after them" {
  "$VBW" config set check_jobs 3 > /dev/null
  export PEERS=3 TOTAL=5
  run lib 'units=$(jq -sc . <(unit A true; unit U1 false; unit U2 false; unit U3 false; unit U4 false; unit U5 false))
    checks_run_units "$units" | jq -r "keys_unsorted | join(\",\")"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  # The results stay in the units' own order.
  [ "$output" = "A,U1,U2,U3,U4,U5" ] || { echo "$output"; false; }
  peak_is 3 5
}

@test "R332 run: only alone units run one at a time, in order, all passing" {
  export TOTAL=0
  run lib 'units=$(jq -sc . <(unit A1 true; unit A2 true; unit A3 true))
    checks_run_units "$units" | jq -r "[to_entries[] | \"\(.key) \(.value.status)\"] | join(\",\")"'
  [ "$output" = "A1 pass,A2 pass,A3 pass" ] || { echo "$output"; false; }
  order_ok 0
}

@test "R332 run: only shared units run as wide as the limit" {
  "$VBW" config set check_jobs 3 > /dev/null
  export PEERS=3 TOTAL=4
  run lib 'units=$(jq -sc . <(unit U1 false; unit U2 false; unit U3 false; unit U4 false))
    checks_run_units "$units" | jq -r "[.[] | .status] | join(\",\")"'
  [ "$output" = "pass,pass,pass,pass" ] || { echo "$output"; false; }
  peak_is 3 4
}

@test "R332 run: no units give an empty result" {
  run lib 'checks_run_units "[]"'
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
}

@test "R332 run: with a slot limit of 1 the shared units still run before the alone one, the results in the units' order" {
  "$VBW" config set check_jobs 1 > /dev/null
  export PEERS=1 TOTAL=2
  run lib 'units=$(jq -sc . <(unit A true; unit U1 false; unit U2 false))
    checks_run_units "$units" | jq -r "[to_entries[] | \"\(.key) \(.value.status)\"] | join(\",\")"'
  [ "$output" = "A pass,U1 pass,U2 pass" ] || { echo "$output"; false; }
  peak_is 1 2
}

@test "R332 run: an alone unit that names its own slot copy runs in that copy, after the shared units" {
  export TOTAL=2 WHERE="$TEST_ROOT/where"
  mkdir -p "$WHERE"
  run lib 'proofcopy_create_slots 2
    units=$(jq -sc . <(unit A true 1; unit U1 false; unit U2 false))
    res=$(checks_run_units "$units"); echo "copy $(cd "${PROOF_COPIES[1]}" && pwd -P)"
    printf "%s" "$res" | jq -r "[to_entries[] | \"\(.key) \(.value.status)\"] | join(\",\")"; proofcopy_remove'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "${lines[1]}" = "A pass,U1 pass,U2 pass" ] || { echo "$output"; false; }
  [ "$(cat "$WHERE/A")" = "${lines[0]#copy }" ] || { echo "A ran in $(cat "$WHERE/A"), not ${lines[0]#copy }"; false; }
  peak_is 2 2
}

@test "R332 run: a unit of another command that holds the gate still makes an alone unit wait for it" {
  export TOTAL=0
  sleep 1000 &
  SIB=$!
  mkdir -p .vbw/runtime/gate
  printf 'shared\n' > ".vbw/runtime/gate/reg.$SIB.OTHER"
  lib 'units=$(jq -sc . <(unit A true)); checks_run_units "$units" > "$TEST_ROOT/res"' &
  PROOF=$!
  for _ in $(seq 1 100); do
    ls .vbw/runtime/gate/want.* > /dev/null 2>&1 && break
    sleep 0.1
  done
  ls .vbw/runtime/gate/want.* > /dev/null 2>&1 || { echo "the alone unit never waited at the gate"; ls .vbw/runtime/gate; false; }
  ! grep -q '^start A ' "$LOG" || { echo "the alone unit started while another command's unit held the gate"; false; }
  rm -f ".vbw/runtime/gate/reg.$SIB.OTHER"
  wait "$PROOF"
  PROOF=
  grep -q '^end A alone$' "$LOG"
  jq -e '.A.status == "pass"' "$TEST_ROOT/res"
}

@test "R332 run: vbw check runs every shared check before the alone ones, the record's alone check first included, and reports in the record's order" {
  export TOTAL=4
  vbw_run check
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  peak_is 2 4
  [ "$(printf '%s\n' "$output" | awk '/ pass /{print $1}' | tr '\n' ' ')" = "C1 C2 C3 C4 C5 C6 " ] || { echo "$output"; false; }
}

@test "R332 run: vbw check given an alone check first runs it last and reports in the given order" {
  export TOTAL=2
  vbw_run check C4 C5 C1 C2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  peak_is 2 2
  [ "$(printf '%s\n' "$output" | awk '/ pass /{print $1}' | tr '\n' ' ')" = "C4 C5 C1 C2 " ] || { echo "$output"; false; }
}

@test "R332 run: vbw prove runs its shared checks and test files as one pool, then its alone checks and its commands, the evidence in the checks' order" {
  export TOTAL=6
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  peak_is 2 6
  grep -q '^start L1 alone$' "$LOG" || { echo "the lint command did not run"; cat "$LOG"; false; }
  jq -e '(.evidence.checks | keys_unsorted) == ["C1", "C2", "C3", "C4", "C5", "C6"] and all(.evidence.checks[]; .status == "pass")
    and (.evidence.test_files | keys_unsorted) == ["tests/t_1.sh", "tests/t_2.sh"]' .vbw/record.json \
    || { jq -c '.evidence | {checks: (.checks | keys_unsorted), test_files: (.test_files | keys_unsorted)}' .vbw/record.json; false; }
}

@test "R332 run: vbw fix done runs every shared check before the alone ones" {
  export TOTAL=4
  jq '.fixes = [{id: "F1", req: "R1", attempts: 0, status: "open", note: "x"}]' .vbw/record.json > "$TEST_ROOT/r.json"
  cp "$TEST_ROOT/r.json" .vbw/record.json
  vbw_consent_contract
  vbw_run fix "done" F1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  peak_is 2 4
}

@test "R332 run: a stop while the alone checks run ends vbw prove within seconds and keeps the shared checks' results" {
  export TOTAL=6 HOLD=C1
  local store
  store="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  perl -e '$SIG{INT} = "DEFAULT"; exec { $ARGV[0] } @ARGV' "$VBW" prove > "$TEST_ROOT/out" 2>&1 < /dev/null &
  PROOF=$!
  for _ in $(seq 1 200); do
    [ -e "$MARK/start.C1" ] && break
    sleep 0.1
  done
  [ -e "$MARK/start.C1" ] || { echo "C1 never started"; cat "$TEST_ROOT/out" "$LOG"; false; }
  kill -TERM "$PROOF"
  for _ in $(seq 1 100); do
    kill -0 "$PROOF" 2> /dev/null || break
    sleep 0.1
  done
  ! kill -0 "$PROOF" 2> /dev/null || { echo "vbw prove still runs 10 s after TERM"; cat "$TEST_ROOT/out"; false; }
  local rc=0
  wait "$PROOF" || rc=$?
  PROOF=
  [ "$rc" -eq 143 ] || { echo "exit $rc"; cat "$TEST_ROOT/out"; false; }
  [ -f "$store" ] || { echo "no result was kept: the runs store is missing"; cat "$LOG"; false; }
  jq -e '[.runs["check:C2", "check:C3", "check:C5", "check:C6"] | .status] == ["pass", "pass", "pass", "pass"]
    and (.runs["check:C1"].status // "none") != "pass"' "$store" \
    || { jq -c '.runs | map_values(.status)' "$store"; false; }
}

@test "R332 docs: docs/proof.md says shared checks run first and alone checks one at a time after them" {
  local sec
  sec=$(awk '/^### Checks that run alone/{on=1; next} on && /^##/{exit} on' "$REPO_ROOT/docs/proof.md" | tr '\n' ' ')
  [ -n "$sec" ] || { echo "docs/proof.md has no section 'Checks that run alone'"; false; }
  printf '%s' "$sec" | grep -Eqi 'shared[^.]*first' || { echo "the section does not say the shared checks run first"; false; }
  printf '%s' "$sec" | grep -Eqi 'alone[^.]*(after|last)' || { echo "the section does not say the alone checks run after them"; false; }
  printf '%s' "$sec" | grep -qi 'one at a time' || { echo "the section does not say the alone checks run one at a time"; false; }
  printf '%s' "$sec" | grep -Eqi 'alone checks run after' || { echo "the section does not say 'alone checks run after' the shared ones"; false; }
  # Where the proof's order is told (Checks run in parallel), the same order.
  sec=$(awk '/^### Checks run in parallel/{on=1; next} on && /^### /{exit} on' "$REPO_ROOT/docs/proof.md" | tr '\n' ' ')
  printf '%s' "$sec" | grep -Eqi 'alone[^.]*(after|last)' || { echo "Checks run in parallel does not say the alone checks run after the shared ones"; false; }
}

@test "R332 run: no alone unit is launched, or waits at the gate, while a shared unit still runs" {
  "$VBW" config set check_jobs 4 > /dev/null
  export PEERS=1 TOTAL=3 SEEN="$TEST_ROOT/seen" GATE="$PWD/.vbw/runtime/gate"
  # S is a shared unit that runs a while, then notes whether an alone unit is waiting at the gate.
  printf 'echo "start S shared" >> "$LOG"\nsleep 2\nls "$GATE"/want.* > "$SEEN" 2>&1 || : > "$SEEN.none"\necho "end S shared" >> "$LOG"\n' > tests/seen.sh
  run lib 'units=$(jq -sc . <(unit A true; unit U1 false; unit U2 false; jq -nc "{name: \"S\", out: \"S.out\", argv: [\"sh\", \"tests/seen.sh\"], timeout: 30, exit: 0, output: \"\", alone: false}"))
    checks_run_units "$units" | jq -r "keys_unsorted | join(\",\")"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = "A,U1,U2,S" ] || { echo "$output"; false; }
  [ -e "$SEEN.none" ] || { echo "an alone unit was waiting at the gate while a shared unit ran:"; cat "$SEEN"; false; }
  order_ok 3 > /dev/null || { cat "$LOG"; false; }
}
