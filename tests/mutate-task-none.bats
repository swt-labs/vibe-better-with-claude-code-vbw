#!/usr/bin/env bats
# R338 (T336, a user project on 2.1.37: ten --none records claimed breaks at other plans that
# never happened): vbw mutate PLAN taskK --none takes evidence VBW checks, never a reason alone.
#   vbw mutate PLAN taskK --none --by PLAN2 TARGET
#     TARGET is a rule Rn.k or a taskK of PLAN2. Accepted only when the record holds a break of
#     PLAN2 TARGET recorded red by a check that judged it (its run failed, R336), the check of a
#     requirement PLAN serves, at the current contract; the entry names that break. Otherwise
#     refused, naming the plan, target, requirement and contract it looked for and what it found
#     (no break, a survivor, another --none, an older contract, a break recorded before VBW kept
#     each check's run).
#   vbw mutate PLAN taskK --none --reads
#     VBW takes the files changed by the commits marked for the task (vbw commit --task K writes
#     a VBW-Task: K trailer), reads the last recorded read lists of every check of the plan's
#     requirements (running a check once in a clean copy, with the usual notice, when it has no
#     current run) and accepts only when no check reads any of those files; the entry keeps the
#     files and the commit. Refused naming the checks and files when one reads a changed file;
#     refused naming --by when no commit is marked for the task or a read list cannot vouch (none,
#     or the check reads the project through git); under a run lease, a requirement tested only
#     by a main-session check refuses it, naming --by and the main session (R324).
# A reason alone, or nothing, is refused naming both ways; --queue is refused with every form.
# Claims made before (a reason alone, {task, none, at}) stay as they are and are listed once at
# the next gate (vbw show contract, the block vbw ship shares; D884): one line each in work not
# yet shipped, one line per shipped milestone with a count and the command that lists them
# (vbw show unverified MILESTONE); after the next approval they are not listed again.
# L1: the kernel on a fixture project. R1 is served by P1.1 (src/pay.sh, src/log.sh) and P1.2
# (src/charge.sh); its checks C1 (P1.1's rule) and C3 (P1.2's) read pay.sh and charge.sh, never
# log.sh. R2 is P2.1's, checked by C2.

load helper
load fixture-helper

shop_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n- R2 [auto] A customer gets a receipt\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests
  printf 'echo paid\n' > src/pay.sh
  printf 'echo charged\n' > src/charge.sh
  printf 'echo logged\n' > src/log.sh
  printf 'echo receipt\n' > src/receipt.sh
  printf '[ "$(sh src/pay.sh)" = paid ]\n' > tests/pay.sh
  printf '[ "$(sh src/charge.sh)" = charged ]\n' > tests/charge.sh
  printf '[ "$(sh src/receipt.sh)" = receipt ]\n' > tests/receipt.sh
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "deep"},
                {id: "P2", title: "Receipt", reqs: ["R2"], goal: "g", criteria: ["c"], tier: "deep"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.sh", "src/log.sh"], after: [], role: "dev", tasks: ["pay", "log"]},
            {id: "P1.2", phase: "P1", title: "Charge", reqs: ["R1"], files: ["src/charge.sh"], after: [], role: "dev", tasks: ["charge"]},
            {id: "P2.1", phase: "P2", title: "Receipt", reqs: ["R2"], files: ["src/receipt.sh"], after: [], role: "dev", tasks: ["receipt"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]},
             {id: "C2", req: "R2", run: ["sh", "tests/receipt.sh"], files: ["tests/receipt.sh"]},
             {id: "C3", req: "R1", run: ["sh", "tests/charge.sh"], files: ["tests/charge.sh"]}],
    rules: [{req: "R1", text: "paying prints paid", check: "C1", plan: "P1.1"},
            {req: "R1", text: "charging prints charged", check: "C3", plan: "P1.2"},
            {req: "R2", text: "a receipt is printed", check: "C2"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "feat(shop): start"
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
breaks() { jq -c --arg p "$1" '[.plans[] | select(.id == $p) | .mutations // [] | .[]]' .vbw/record.json; }
record_sum() { cksum < .vbw/record.json; }
# refused SUM: the last run failed and the record is byte-identical to SUM.
refused() {
  [ "$status" -ne 0 ] || { echo "not refused: $output"; return 1; }
  [ "$(record_sum)" = "$1" ] || { echo "the record changed: $output"; return 1; }
}
build_run() { VBW_SESSION_ID=s1 "$VBW" run start build "$@" > /dev/null; }
# red_break PLAN TARGET FILE BODY: record a break of PLAN TARGET red, then put FILE back.
red_break() {
  printf '%s\n' "$4" > "$3"
  "$VBW" mutate "$1" "$2" "breaks it" "$3" < /dev/null > /dev/null || { git checkout -q -- "$3"; return 1; }
  git checkout -q -- "$3"
}
# task_commit PLAN K FILE BODY: commit a change of FILE for task K of PLAN, marked with its task.
task_commit() {
  printf '%s\n' "$4" > "$3"
  "$VBW" commit --task "$2" "$1" "feat($1): task $2" "$3" > /dev/null
}

@test "R338: a task --none with a reason alone, or with nothing, is refused naming both ways, --by and --reads; nothing is recorded" {
  local sum
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none "only writes a log line" < /dev/null
  refused "$sum"
  [[ "$output" == *"--by"* && "$output" == *"--reads"* ]] || { echo "$output"; false; }
  run "$VBW" mutate P1.1 task2 --none < /dev/null
  refused "$sum"
  [[ "$output" == *"--by"* && "$output" == *"--reads"* ]] || { echo "$output"; false; }
}

@test "R338 by: --by names a break of another plan recorded red by a check that judged it, for a requirement the plan serves, at the current contract: accepted, and the entry and vbw show plan name that break" {
  red_break P1.2 R1.2 src/charge.sh 'echo free'
  local at
  at=$(breaks P1.2 | jq -r '.[-1].at')
  run "$VBW" mutate P1.1 task2 --none --by P1.2 R1.2 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  breaks P1.1 | jq -e --arg at "$at" 'length == 1 and (.[0] | .task == 2 and .by == {plan: "P1.2", target: "R1.2", at: $at} and (.none | length > 0))' \
    || { breaks P1.1; false; }
  run "$VBW" show plan P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE 'task2.*P1\.2 R1\.2' || { echo "$output"; false; }
}

@test "R338 by: --by is refused, naming what it looked for and what it found: no break, a survivor, another --none, a break recorded before each check's run was kept, an older contract, a requirement the plan does not serve" {
  local sum
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none --by P1.2 R1.2 < /dev/null
  refused "$sum"
  [[ "$output" == *"P1.2"* && "$output" == *"R1.2"* && "$output" == *"R1"* && "$output" == *"no break"* ]] || { echo "$output"; false; }
  # A survivor: C3 does not notice a comment.
  printf 'echo charged # tidied\n' > src/charge.sh
  "$VBW" mutate P1.2 R1.2 "adds a comment" src/charge.sh < /dev/null > /dev/null || true
  git checkout -q -- src/charge.sh
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none --by P1.2 R1.2 < /dev/null
  refused "$sum"
  [[ "$output" == *"survivor"* ]] || { echo "$output"; false; }
  # Another --none: a claim is no break.
  edit_record '(.plans[] | select(.id == "P1.2")).mutations += [{task: 1, none: "only renames a variable", at: "2026-12-01T10:00:00Z"}]'
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none --by P1.2 task1 < /dev/null
  refused "$sum"
  [[ "$output" == *"--none"* ]] || { echo "$output"; false; }
  # A red break recorded before VBW kept each check's run (schema 13 to 22, so it
  # carries its digests): nothing shows a check judged it.
  local h c d
  h=$(git rev-parse HEAD)
  c=$(vbw_contract_hash)
  d=$(printf 'echo old\n' | shasum -a 256 | cut -d' ' -f1)
  edit_record "(.plans[] | select(.id == \"P1.2\")).mutations += [{rule: {req: \"R1\", k: 2}, what: \"old\", files: [\"src/charge.sh\"], checks: {C3: \"red\"}, result: \"red\", at: \"2026-12-01T10:01:00Z\", head: \"$h\", contract: \"$c\", digests: [{file: \"src/charge.sh\", sha256: \"$d\"}]}]"
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none --by P1.2 R1.2 < /dev/null
  refused "$sum"
  [[ "$output" == *"recorded before"* ]] || { echo "$output"; false; }
  # A judged red break, then the contract changes: the break is of an older contract.
  red_break P1.2 R1.2 src/charge.sh 'echo free'
  edit_record '(.checks[] | select(.id == "C3")).timeout = 60'
  "$VBW" approve > /dev/null
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none --by P1.2 R1.2 < /dev/null
  refused "$sum"
  [[ "$output" == *"contract"* ]] || { echo "$output"; false; }
  # A judged red break of R2, which P1.1 does not serve.
  red_break P2.1 R2.1 src/receipt.sh 'echo nothing'
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none --by P2.1 R2.1 < /dev/null
  refused "$sum"
  [[ "$output" == *"R2"* ]] || { echo "$output"; false; }
}

@test "R338 reads: the read-list way accepts a task whose marked commits changed only files no check of the plan's requirements reads, running a check once when it has no current run; the entry and vbw show plan keep the files and the commit" {
  build_run P1.1
  task_commit P1.1 2 src/log.sh 'echo logged twice'
  run "$VBW" mutate P1.1 task2 --none --reads < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"running C1"* ]] || { echo "no notice of the one run: $output"; false; }
  breaks P1.1 | jq -e --arg h "$(git rev-parse HEAD)" 'length == 1 and (.[0] | .task == 2 and .judged == {files: ["src/log.sh"], head: $h} and (.none | length > 0))' \
    || { breaks P1.1; false; }
  run "$VBW" show plan P1.1 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE 'task2.*src/log\.sh' || { echo "$output"; false; }
}

@test "R338 reads: the read-list way is refused, naming the checks and the files they read, when a check reads a file the task's commits changed" {
  build_run P1.1
  task_commit P1.1 1 src/pay.sh 'echo paid # tidied'
  local sum
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task1 --none --reads < /dev/null
  refused "$sum"
  [[ "$output" == *"C1"* && "$output" == *"src/pay.sh"* ]] || { echo "$output"; false; }
}

@test "R338 reads: the read-list way is refused naming --by when no commit is marked for the task, or when a check's read list cannot vouch (it reads the project through git)" {
  local sum
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none --reads < /dev/null
  refused "$sum"
  [[ "$output" == *"--by"* ]] || { echo "$output"; false; }
  # C4 of R1 reads the project through git: no read list can vouch for it.
  printf 'git log -1 --format=%%H > /dev/null\n' > tests/git.sh
  edit_record '.checks += [{id: "C4", req: "R1", run: ["sh", "tests/git.sh"], files: ["tests/git.sh"]}] | .protected = ((.protected + ["tests/git.sh"]) | unique)'
  git add tests/git.sh .vbw && git commit -q -m "test(shop): a check that reads git"
  "$VBW" approve > /dev/null
  build_run P1.1
  task_commit P1.1 2 src/log.sh 'echo logged twice'
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none --reads < /dev/null
  refused "$sum"
  [[ "$output" == *"--by"* && "$output" == *"git"* ]] || { echo "$output"; false; }
}

@test "R338 lease: under a run lease, a requirement tested only by a main-session check refuses the read-list way, naming --by and the main session" {
  edit_record '(.checks[] | select(.req == "R1")).main = true'
  "$VBW" approve > /dev/null
  build_run P1.1
  task_commit P1.1 2 src/log.sh 'echo logged twice'
  local sum
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --none --reads < /dev/null
  refused "$sum"
  [[ "$output" == *"--by"* && "$output" == *"main session"* ]] || { echo "$output"; false; }
}

@test "R338 queue: --queue is refused with every task --none form" {
  red_break P1.2 R1.2 src/charge.sh 'echo free'
  local sum
  sum=$(record_sum)
  run "$VBW" mutate P1.1 task2 --queue --none --by P1.2 R1.2 < /dev/null
  refused "$sum"
  [[ "$output" == *"--queue"* ]] || { echo "$output"; false; }
  run "$VBW" mutate P1.1 task2 --queue --none --reads < /dev/null
  refused "$sum"
  [[ "$output" == *"--queue"* ]] || { echo "$output"; false; }
}

@test "R338 commit: vbw commit --task K writes a VBW-Task: K trailer beside VBW-Plan and VBW-Req; a task the plan does not have is refused and nothing is committed" {
  build_run P1.1
  printf 'echo logged twice\n' > src/log.sh
  run "$VBW" commit --task 2 P1.1 "feat(P1.1): log twice" src/log.sh < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  git log -1 --format=%B | grep -qx 'VBW-Task: 2' || { git log -1 --format=%B; false; }
  git log -1 --format=%B | grep -qx 'VBW-Plan: P1.1' || { git log -1 --format=%B; false; }
  local head
  head=$(git rev-parse HEAD)
  printf 'echo logged thrice\n' > src/log.sh
  run "$VBW" commit --task 9 P1.1 "feat(P1.1): log thrice" src/log.sh < /dev/null
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [ "$(git rev-parse HEAD)" = "$head" ] || { echo "a commit was made for task 9"; false; }
  run "$VBW" commit --task 2 < /dev/null
  [ "$status" -ne 0 ]
  [[ "$output" == *"vbw commit [--task K] PLAN MESSAGE"* ]] || { echo "the usage line does not name --task: $output"; false; }
  run "$VBW" commit < /dev/null
  [[ "$output" == *"vbw commit [--task K] PLAN MESSAGE"* ]] || { echo "the usage line does not name --task: $output"; false; }
}

@test "R338 spec: the Dev's and the Docs agent's specs and the build workflow mark every task commit with its task, and the Dev's spec gives both --none ways and no reason form" {
  local dev="$PLUGIN_ROOT/agents/dev.md" docs="$PLUGIN_ROOT/agents/docs.md" wf="$PLUGIN_ROOT/workflows/building.js"
  grep -qF 'vbw commit --task' "$dev" || { echo "dev.md does not commit with --task"; false; }
  grep -qF 'vbw commit --task' "$docs" || { echo "docs.md does not commit with --task"; false; }
  grep -qF -- '--task' "$wf" || { echo "building.js does not pass the task number"; false; }
  grep -qF -- '--none --by' "$dev" || { echo "dev.md does not give --none --by"; false; }
  grep -qF -- '--none --reads' "$dev" || { echo "dev.md does not give --none --reads"; false; }
  ! grep -qE 'taskK --none "' "$dev" || { echo "dev.md still gives a task --none with a reason"; false; }
}

@test "R338 spec: vbw help, vbw help mutate and the usage of commit and mutate name --task and both task --none ways, and never give a task --none with a reason" {
  local cmd
  for cmd in "help" "help commit" "help mutate" "commit --help" "mutate --help"; do
    # shellcheck disable=SC2086
    run "$VBW" $cmd < /dev/null
    [ "$status" -eq 0 ] || { echo "vbw $cmd: $output"; false; }
    case "$cmd" in
      help|"commit --help") [[ "$output" == *"commit [--task K] PLAN"* ]] || { echo "vbw $cmd does not name --task: $output"; false; } ;;
    esac
    case "$cmd" in
      help|"help mutate"|"mutate --help")
        [[ "$output" == *"--none --by PLAN2 TARGET"* ]] || { echo "vbw $cmd does not give --none --by PLAN2 TARGET"; false; }
        [[ "$output" == *"--none --reads"* ]] || { echo "vbw $cmd does not give --none --reads"; false; } ;;
    esac
    [[ "$output" != *"taskK --none REASON"* ]] || { echo "vbw $cmd still gives taskK --none REASON"; false; }
  done
}

@test "R338 gate: older task claims are listed once at the next gate: one line each in work not shipped, one line per shipped milestone with a count and vbw show unverified; after the next approval none is listed" {
  local m
  m=$(jq -r '.milestone.id' .vbw/record.json)
  [ -n "$m" ] && [ "$m" != null ] || { echo "the fixture has no milestone"; false; }
  # Work not yet shipped: one older claim. A shipped milestone M90: three.
  edit_record '(.plans[] | select(.id == "P1.1")).mutations += [{task: 2, none: "only writes a log line", at: "2026-12-01T10:00:00Z"}]
    | .shipped = ((.shipped // []) + [{id: "M90", title: "Old shop", at: "2026-11-01T10:00:00Z"}])
    | .phases += [{id: "P90", title: "Old", reqs: ["R2"], goal: "g", criteria: ["c"], milestone: "M90"}]
    | .plans += [{id: "P90.1", phase: "P90", title: "Old receipt", reqs: ["R2"], files: ["src/receipt.sh"], after: [], status: "done", role: "dev", tasks: ["a", "b", "c"],
        mutations: [{task: 1, none: "old one", at: "2026-11-01T09:00:00Z"}, {task: 2, none: "old two", at: "2026-11-01T09:01:00Z"}, {task: 3, none: "old three", at: "2026-11-01T09:02:00Z"}]}]'
  run "$VBW" show contract < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qi 'unverified' || { echo "no unverified block: $output"; false; }
  printf '%s\n' "$output" | grep -qE 'P1\.1.*task2.*only writes a log line' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE 'M90.*3.*vbw show unverified M90' || { echo "$output"; false; }
  ! printf '%s\n' "$output" | grep -qE 'old (one|two|three)' || { echo "a shipped milestone's claims were listed one by one: $output"; false; }
  run "$VBW" show unverified M90 < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qE 'P90\.1.*task1.*old one' && printf '%s\n' "$output" | grep -qE 'P90\.1.*task3.*old three' || { echo "$output"; false; }
  ! printf '%s\n' "$output" | grep -q 'only writes a log line' || { echo "another milestone's claim was listed: $output"; false; }
  run "$VBW" show unverified < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -q 'only writes a log line' && printf '%s\n' "$output" | grep -q 'old one' || { echo "$output"; false; }
  "$VBW" approve > /dev/null
  run "$VBW" show contract < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  ! printf '%s\n' "$output" | grep -qi 'unverified' || { echo "listed again after the approval: $output"; false; }
}
