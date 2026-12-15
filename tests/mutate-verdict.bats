#!/usr/bin/env bats
# R336 (T347, a user project on 2.1.37): a break is caught only by a check that judged it.
# When a check of a break timed out, was ended by a signal it did not choose as its own exit
# code, or ended without a result (its runner was lost, or it never ran), vbw mutate records
# neither caught nor survivor for the break, names the check and why ('timed out after N s'
# with the limit, the signal, or 'no result'), exits non-zero and asks for the break again
# (a Next: line). A check that fails by its own exit code, 137 included, still catches it.
# With several checks: any check that judged and failed catches the break even if another gave
# no verdict; none failed and one gave no verdict: nothing is recorded; only when every check
# passed is it a survivor. A timeout no longer ends the break's checks as if it were caught. The
# queued path (vbw mutate PLAN --run) records the breaks with a verdict, names one without and
# keeps it queued for the next --run. Nothing recorded means nothing to refuse as the same
# broken bytes. The record keeps, for every check of a recorded break, its status (pass, fail,
# timeout, signal, no result) and seconds beside its mark (runs; tests/record-schema.bats pins
# the shape).
#
# R337 (T348): when a break is recorded red, vbw mutate (direct and --run) prints the last lines
# of each red check's output under the result. They are kept in a file of their own in the
# clone's run store (the git common directory's vbw/ folder), never in .vbw/record.json, only
# for breaks the record still holds; a break recorded again replaces its lines. vbw show prints
# them beside each red break and says plainly when they are not kept on this clone. The Dev's
# spec says a break changes behaviour while the code still builds, and a red that is only a
# build or compile error proves nothing.
#
# L1: the kernel on a fixture project. C1 (tests/judge.sh, a 2 s limit) hangs, is killed or
# exits 137 when src/pay.sh holds the word hang, die or code137, and otherwise passes only when
# pay.sh prints paid; C2 (tests/plain.sh) passes only when it prints paid. Both say what they saw.

load helper
load fixture-helper

verdict_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests
  printf 'echo paid\n' > src/pay.sh
  cat > tests/judge.sh << 'SH'
if grep -q hang src/pay.sh; then exec sleep 30; fi
if grep -q die src/pay.sh; then kill -KILL $$; fi
if grep -q code137 src/pay.sh; then exit 137; fi
out=$(sh src/pay.sh)
echo "judge saw $out"
[ "$out" = paid ]
SH
  cat > tests/plain.sh << 'SH'
out=$(sh src/pay.sh)
echo "plain saw $out"
[ "$out" = paid ]
SH
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.sh"], after: [], role: "dev", tasks: ["pay"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/judge.sh"], files: ["tests/judge.sh"], timeout: 2},
             {id: "C2", req: "R1", run: ["sh", "tests/plain.sh"], files: ["tests/plain.sh"]}],
    rules: [{req: "R1", text: "paying prints paid, as the judge sees it", check: "C1"},
            {req: "R1", text: "paying prints paid, as a plain run sees it", check: "C2"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
}

setup_file() { fixture_build verdict verdict_project; }
setup() { fixture_copy verdict; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

breaks() { jq -c '[.plans[0].mutations // [] | .[]]' .vbw/record.json; }
edit_record() {
  jq "$1" .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
}
# brk BODY TARGET [ARG...]: put BODY in src/pay.sh and break TARGET with it (run sets status, output).
brk() {
  local body=$1 target=$2
  shift 2
  printf '%s\n' "$body" > src/pay.sh
  run "$VBW" mutate P1.1 "$target" "$@" src/pay.sh < /dev/null
}
# no_verdict: the last vbw mutate recorded nothing, exited non-zero and asked for the break again.
no_verdict() {
  [ "$status" -ne 0 ] || { echo "exit 0 without a verdict: $output"; return 1; }
  [ "$(breaks)" = '[]' ] || { echo "recorded without a verdict: $(breaks)"; return 1; }
  printf '%s\n' "$output" | grep -q '^Next: ' || { echo "no Next: line: $output"; return 1; }
}
# store: the clone's run store folder.
store() { printf '%s/vbw\n' "$(git rev-parse --path-format=absolute --git-common-dir)"; }
# kept TEXT: some file of the run store holds TEXT.
kept() { grep -rqF -- "$1" "$(store)"; }

@test "R336 timeout: a check of a break that times out records neither caught nor survivor, names the check and 'timed out after 2 s', exits non-zero with a Next: line; the same break again is not refused as the same bytes" {
  brk 'echo paid # hang' R1.1 "hangs instead of paying"
  no_verdict
  [[ "$output" == *"C1 timed out after 2 s"* ]] || { echo "$output"; false; }
  brk 'echo paid # hang' R1.1 "hangs instead of paying"
  no_verdict
  [[ "$output" != *"same bytes"* ]] || { echo "the break given again was refused as the same bytes: $output"; false; }
  [[ "$output" == *"C1 timed out after 2 s"* ]] || { echo "the break did not run again: $output"; false; }
}

@test "R336 signal: a check ended by a signal it did not choose as its own exit code gives no verdict, naming the signal" {
  brk 'echo paid # die' R1.1 "kills the judge"
  no_verdict
  printf '%s\n' "$output" | grep -qE 'C1 was ended by signal (SIG)?KILL' || { echo "$output"; false; }
}

@test "R336 own exit: a check that exits 137 by its own code catches the break: red, its status fail and its seconds kept beside the mark" {
  brk 'echo paid # code137' R1.1 "makes the judge exit 137"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  breaks | jq -e 'length == 1 and (.[0] | .result == "red" and .checks == {C1: "red"} and .runs.C1.status == "fail"
    and (.runs.C1.seconds | type == "number" and . >= 0))' || { breaks; false; }
}

@test "R336 several: a check that judged and failed catches the break beside one that timed out, which no longer ends the run early; none failed and one timed out records nothing; every check passing is a survivor" {
  brk 'echo unpaid # hang' task1 --check C1 --check C2 "hangs and prints unpaid"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  breaks | jq -e 'length == 1 and (.[0] | .result == "red" and .checks == {C2: "red"}
    and .runs.C1.status == "timeout" and .runs.C2.status == "fail")' || { breaks; false; }
  edit_record '.plans[0].mutations = []'
  brk 'echo paid # hang' task1 --check C1 --check C2 "hangs but prints paid"
  no_verdict
  [[ "$output" == *"C1 timed out after 2 s"* ]] || { echo "$output"; false; }
  brk 'echo paid # fine' task1 --check C1 --check C2 "adds a comment"
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  breaks | jq -e 'length == 1 and (.[0] | .result == "survivor" and .checks == {C1: "green", C2: "green"}
    and .runs.C1.status == "pass" and .runs.C2.status == "pass")' || { breaks; false; }
}

@test "R336 verdict: each check's result is judged pass, fail, timeout, signal or no result; a lost or missing run is no result, and a break is caught only by a judged failure" {
  run env VBW_LIB="$PLUGIN_ROOT/lib" bash -c '
    . "$VBW_LIB/core.sh"; . "$VBW_LIB/cmd-mutate.sh"
    lost="{\"status\": \"skipped\", \"exit\": null, \"seconds\": 0, \"tail\": \"not run: the runner of C1 ended without a result (it was killed or crashed)\"}"
    mutate_verdict "[\"C1\"]" "{\"C1\": $lost}"
    mutate_verdict "[\"C1\", \"C2\"]" "{\"C1\": {\"status\": \"fail\", \"exit\": 1, \"seconds\": 0.3, \"tail\": \"\"}}"
    mutate_verdict "[\"C1\"]" "{\"C1\": {\"status\": \"fail\", \"exit\": 137, \"seconds\": 0.1, \"tail\": \"\", \"signal\": \"KILL\"}}"
    mutate_verdict "[\"C1\"]" "{\"C1\": {\"status\": \"timeout\", \"exit\": null, \"seconds\": 2, \"tail\": \"\"}}"' 2> /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "${#lines[@]}" -eq 4 ] || { echo "$output"; false; }
  printf '%s\n' "${lines[0]}" | jq -e '.result == null and .runs.C1.status == "no result" and (.none | join("\n") | test("C1 gave no result"))' || { echo "${lines[0]}"; false; }
  printf '%s\n' "${lines[1]}" | jq -e '.result == "red" and .runs.C1.status == "fail" and .runs.C2.status == "no result"' || { echo "${lines[1]}"; false; }
  printf '%s\n' "${lines[2]}" | jq -e '.result == null and .runs.C1.status == "signal" and (.none | join("\n") | test("C1 was ended by signal (SIG)?KILL"))' || { echo "${lines[2]}"; false; }
  printf '%s\n' "${lines[3]}" | jq -e '.result == null and .runs.C1.status == "timeout" and (.none | join("\n") | test("C1 timed out after 2 s"))' || { echo "${lines[3]}"; false; }
}

@test "R336 runner: the runner tells a check ended by a signal from one that exits 128+N by its own code: the result names the signal, or none" {
  run env VBW_LIB="$PLUGIN_ROOT/lib" VBW_RUNTIME="$PROJECT/.vbw/runtime" bash -c '
    . "$VBW_LIB/core.sh"; . "$VBW_LIB/checks.sh"; mkdir -p "$VBW_RUNTIME"
    o="$VBW_RUNTIME/unit.out"
    checks_exec 10 "$o" sh -c "kill -KILL \$\$"; checks_result "$o" 10 0 | jq -c .
    checks_exec 10 "$o" sh -c "exit 137"; checks_result "$o" 10 0 | jq -c .
    checks_exec 10 "$o" sh -c "exit 1"; checks_result "$o" 10 0 | jq -c .' 2> /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "${#lines[@]}" -eq 3 ] || { echo "$output"; false; }
  printf '%s\n' "${lines[0]}" | jq -e '.status == "fail" and .signal == "KILL"' || { echo "${lines[0]}"; false; }
  printf '%s\n' "${lines[1]}" | jq -e '.status == "fail" and .exit == 137 and (has("signal") | not)' || { echo "${lines[1]}"; false; }
  printf '%s\n' "${lines[2]}" | jq -e '.status == "fail" and .exit == 1 and (has("signal") | not)' || { echo "${lines[2]}"; false; }
}

@test "R336 queue: vbw mutate --run records the break with a verdict, names the one without, keeps it queued for the next --run, and exits non-zero" {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null
  printf 'echo paid # die\n' > src/pay.sh
  "$VBW" mutate P1.1 R1.1 --queue "kills the judge" src/pay.sh < /dev/null > /dev/null
  printf 'echo unpaid\n' > src/pay.sh
  "$VBW" mutate P1.1 R1.2 --queue "prints unpaid" src/pay.sh < /dev/null > /dev/null
  git checkout -q -- src/pay.sh
  run "$VBW" mutate P1.1 --run < /dev/null
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  breaks | jq -e 'length == 1 and (.[0] | .rule == {req: "R1", k: 2} and .result == "red" and .runs.C2.status == "fail")' || { breaks; false; }
  printf '%s\n' "$output" | grep -qE 'R1\.1.*C1 was ended by signal (SIG)?KILL|C1 was ended by signal (SIG)?KILL.*R1\.1' || { echo "$output"; false; }
  run "$VBW" mutate P1.1 --run < /dev/null
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE 'C1 was ended by signal (SIG)?KILL' || { echo "the break without a verdict was not run again: $output"; false; }
  [ "$(breaks | jq length)" -eq 1 ] || { breaks; false; }
}

@test "R337 output: a break recorded red prints the last lines of its red check's output under the result" {
  brk 'echo unpaid' R1.1 "prints unpaid"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local red seen
  red=$(printf '%s\n' "$output" | grep -n 'R1\.1 red' | head -n 1 | cut -d: -f1)
  seen=$(printf '%s\n' "$output" | grep -n 'judge saw unpaid' | head -n 1 | cut -d: -f1)
  [ -n "$red" ] && [ -n "$seen" ] && [ "$seen" -gt "$red" ] || { echo "$output"; false; }
}

@test "R337 queue: vbw mutate --run prints the last lines of each red check's output under the break's result" {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null
  printf 'echo unpaid\n' > src/pay.sh
  "$VBW" mutate P1.1 R1.2 --queue "prints unpaid" src/pay.sh < /dev/null > /dev/null
  git checkout -q -- src/pay.sh
  run "$VBW" mutate P1.1 --run < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local red seen
  red=$(printf '%s\n' "$output" | grep -n 'R1\.2' | head -n 1 | cut -d: -f1)
  seen=$(printf '%s\n' "$output" | grep -n 'plain saw unpaid' | head -n 1 | cut -d: -f1)
  [ -n "$red" ] && [ -n "$seen" ] && [ "$seen" -gt "$red" ] || { echo "$output"; false; }
}

@test "R337 kept: the lines are kept in the clone's run store, never in the record, only for breaks the record still holds; a break recorded again replaces its lines" {
  brk 'echo unpaid' R1.1 "prints unpaid"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  kept 'judge saw unpaid' || { echo "not kept in $(store)"; ls -la "$(store)"; false; }
  ! grep -qF 'judge saw unpaid' .vbw/record.json || { echo "the lines are in the record"; false; }
  brk 'echo nothing' R1.1 "prints nothing"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  kept 'judge saw nothing' || { echo "the new lines are not kept"; false; }
  ! kept 'judge saw unpaid' || { echo "the lines of the break recorded again were not replaced"; false; }
  # Breaks the record no longer holds keep no lines once another break is recorded.
  edit_record '.plans[0].mutations = []'
  brk 'echo free' R1.2 "prints free"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  kept 'plain saw free' || { echo "the new break's lines are not kept"; false; }
  ! kept 'judge saw nothing' || { echo "lines of a break the record no longer holds are still kept"; false; }
}

@test "R337 show: vbw show plan prints the kept lines beside each red break, and says plainly when they are not kept on this clone, without failing" {
  brk 'echo unpaid' R1.1 "prints unpaid"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  git checkout -q -- src/pay.sh
  run "$VBW" show plan P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"judge saw unpaid"* ]] || { echo "$output"; false; }
  # Another clone, or a break recorded before this change: the lines are not here.
  local f
  grep -rlF 'judge saw unpaid' "$(store)" | while IFS= read -r f; do rm -f "$f"; done
  run "$VBW" show plan P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"not kept"* ]] || { echo "$output"; false; }
  [[ "$output" != *"judge saw unpaid"* ]] || { echo "$output"; false; }
}

@test "R337 spec: the Dev's spec says a break changes behaviour while the code still builds, and a red that is only a build or compile error proves nothing and is broken again in behaviour" {
  local dev="$PLUGIN_ROOT/agents/dev.md"
  grep -qiE 'still (builds|compiles)' "$dev" || { echo "dev.md does not say the break leaves the code building"; false; }
  grep -qiE '(build|compile|compiler)[^.]*error[^.]*proves nothing|proves nothing[^.]*(build|compile|compiler)[^.]*error' "$dev" || { echo "dev.md does not say a build or compile error proves nothing"; false; }
  grep -qiE '(break|broken)[^.]*again[^.]*behaviou?r|behaviou?r[^.]*(break|broken)[^.]*again' "$dev" || { echo "dev.md does not say to break again in behaviour"; false; }
}
