#!/usr/bin/env bats
# R317 (T315, T301; docs/proof.md): a fix reaches every file its finding needs. QA names the
# files a finding's fix needs (vbw qa finding ... --file PATH); a fix the proof opens for the
# project's test command records the failing test files the proof named. vbw run start fix
# opens a fix's recorded files to the fixing Dev (a protected check file under today's
# approval rules), vbw show fix names them, the Dev commits them through the fix's own
# commit (vbw commit --fix), vbw fix done counts them in its uncommitted-changes test and in
# the checks the fix serves, and vbw next groups fixes by them. A fix with no recorded files
# behaves as before. L1: the kernel and the hooks on fixture projects.
#
# Fixtures (built once per file):
#   shared   tests/fix-helper.bash's shared shape (R1: C1 tests/c1.sh, R2: C2 tests/c2.sh, both
#            also tests/shared.sh; P1.1 writes src/pay.txt and src/refund.txt; F1 a proof's fix
#            of R1, F2 the test command's fix), plus lib/road.sh, committed, in no plan.
#   shop     the shop shape (R3 [human] with its own plan P1.2 writing src/ui.txt; F_PROVE).
#   testcmd  a project whose test command ran as test files and failed in tests/t_a.sh,
#            a file no check names: FIX is the test command's open fix.

load helper
load fix-helper
load fixture-helper

RUN="$BATS_TEST_DIRNAME/helpers/run-workflow.js"

shared_road() {
  fix_project shared
  mkdir -p lib
  printf 'echo road\n' > lib/road.sh
  git add lib/road.sh
  git commit -q -m "chore: the road script"
  # A proof after the road commit, so the evidence is of this commit and vbw next answers
  # fix, not prove; F1 and F2 stay open exactly as fix_project made them.
  jq -c .fixes .vbw/record.json > "$TEST_ROOT/fixes.json"
  "$VBW" prove > /dev/null 2>&1 || true
  jq --slurpfile f "$TEST_ROOT/fixes.json" '.fixes = $f[0]' .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
}

shop_project() { fix_project shop; }

testcmd_project() {
  vbw_setup
  vbw_git_project
  export FAILDIR="$TEST_ROOT/fail"
  mkdir -p "$FAILDIR"
  "$VBW" init > /dev/null
  mkdir -p src tests
  printf 'a\n' > src/a.txt
  printf 'ok\n' > src/b.txt
  printf '[ ! -e "$FAILDIR/a" ] || { echo "t_a broken"; exit 1; }\n' > tests/t_a.sh
  printf '! grep -qx broken src/b.txt || { echo "t_b broken"; exit 1; }\n' > tests/t_b.sh
  printf 'grep -q . src/a.txt\n' > tests/c1.sh
  printf 'true\n' > tests/all.sh
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n\n## Commands\n\n- test: sh tests/all.sh\n\n## Test files\n\n- run: sh {file}\n- files: tests/t_*.sh\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Shop", reqs: ["R1"], files: ["src/a.txt"], after: [], tasks: ["shop"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]}],
    rules: [{req: "R1", text: "a customer can pay", check: "C1"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  printf 'paid\n' > src/a.txt
  "$VBW" commit P1.1 "feat(shop): pay" > /dev/null
  # shellcheck disable=SC1010 # "done" is a vbw subcommand
  "$VBW" plan done P1.1 > /dev/null
  "$VBW" prove > /dev/null || { echo "the first proof failed"; return 1; }
  : > "$FAILDIR/a"
  "$VBW" prove > /dev/null 2>&1 && { echo "the second proof did not fail"; return 1; }
  FIX=$(jq -r '[.fixes[] | select(.command == "test" and .status == "open")][0].id // empty' .vbw/record.json)
  [ -n "$FIX" ] || { echo "no fix for the test command"; jq .fixes .vbw/record.json; return 1; }
  export FIX
}

setup_file() {
  fixture_build shared shared_road
  fixture_build shop shop_project
  fixture_build testcmd testcmd_project
}
setup() { fixture_copy shared; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

start() { VBW_SESSION_ID=s1 "$VBW" run start fix "$@" > /dev/null; }
# finding ARGS...: vbw qa finding ARGS, printing the new fix's id.
finding() {
  "$VBW" qa finding "$@" > /dev/null || return 1
  jq -r '.fixes[-1].id' .vbw/record.json
}
fix_files() { jq -c --arg f "$1" '[.fixes[] | select(.id == $f)][0].files // null' .vbw/record.json; }
# file_call TOOL PATH, bash_call COMMAND: a fixing Dev's tool call in session s1; the hook's answer.
file_call() {
  jq -nc --arg t "$1" --arg p "$2" --arg d "$PROJECT" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: $t,
    agent_id: "a1", agent_type: "vbw:dev", tool_input: {file_path: $p, content: "x", old_string: "a", new_string: "b"}}' | vbw_hook PreToolUse "$1"
}
bash_call() {
  jq -nc --arg c "$1" --arg d "$PROJECT" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: "Bash",
    agent_id: "a1", agent_type: "vbw:dev", tool_input: {command: $c}}' | vbw_hook PreToolUse Bash
}
denied() { printf '%s' "$1" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' > /dev/null 2>&1; }
reason() { printf '%s' "$1" | jq -r '.hookSpecificOutput.permissionDecisionReason'; }
# fix_kernel SNIPPET RECORD: SNIPPET with plugin/lib/cmd-fix.sh loaded and RECORD (JSON) in $R.
fix_kernel() {
  printf '%s' "$2" > "$TEST_ROOT/rec.json"
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  vbw_kernel '. "$VBW_LIB/cmd-fix.sh"; R=$(cat "$TEST_ROOT/rec.json"); '"$1"
}

# A record of two finished requirements served by plans with separate files: R1 (P1.1: a.txt,
# C1 reads t1.sh) and R2 (P2.1: b.txt, C2 reads t2.sh); F1 a fix of R1 with FILES ("" none).
two_reqs() {
  jq -nc --argjson files "${1:-null}" '{requirements: [{id: "R1", proof: "auto"}, {id: "R2", proof: "auto"}],
    plans: [{id: "P1.1", reqs: ["R1"], files: ["a.txt"], status: "done"}, {id: "P2.1", reqs: ["R2"], files: ["b.txt"], status: "done"}],
    checks: [{id: "C1", req: "R1", run: ["sh", "t1.sh"], files: ["t1.sh"]}, {id: "C2", req: "R2", run: ["sh", "t2.sh"], files: ["t2.sh"]}],
    fixes: [{id: "F1", req: "R1", attempts: 0, status: "open", note: "n"} + (if $files == null then {} else {files: $files} end)]}'
}

@test "R317 finding: vbw qa finding takes the files the fix needs with --file, records them on the fix, inside the project and relative to it; without --file the fix names none" {
  local f
  f=$(finding R1 "the road script must check the lease" --file lib/road.sh --file tests/c2.sh)
  [ "$(fix_files "$f")" = '["lib/road.sh","tests/c2.sh"]' ] || { echo "$f: $(fix_files "$f")"; false; }
  f=$(finding P1 R2 "the refund needs the road" --file "$PROJECT/lib/road.sh")
  [ "$(fix_files "$f")" = '["lib/road.sh"]' ] || { echo "$f: $(fix_files "$f")"; false; }
  f=$(finding R1 "nothing else is needed")
  [ "$(fix_files "$f")" = null ] || { echo "$f: $(fix_files "$f")"; false; }
}

@test "R317 finding: a --file outside the project or into .vbw/ is refused, naming the path and the rule, and the record is unchanged" {
  local before p
  before=$(cksum < .vbw/record.json)
  for p in ../outside.sh /etc/hosts lib/../../outside.sh; do
    vbw_run qa finding R1 "a finding" --file "$p"
    [ "$status" -ne 0 ] || { echo "$p was accepted: $output"; false; }
    [[ "$output" == *"$p is outside the project"* ]] || { echo "$p: $output"; false; }
  done
  vbw_run qa finding R1 "a finding" --file .vbw/spec.md
  [ "$status" -ne 0 ] && [[ "$output" == *".vbw/spec.md is inside .vbw/, which only VBW writes"* ]] || { echo "$output"; false; }
  vbw_run qa finding R1 "a finding" --file
  [ "$status" -eq 2 ] && [[ "$output" == *"usage: vbw qa finding [PHASE] REQ TEXT [--file PATH]..."* ]] || { echo "$output"; false; }
  [ "$(cksum < .vbw/record.json)" = "$before" ] || { echo "the record changed"; false; }
}

@test "R317 finding: a fix the proof opens for the test command records the failing test files it named, also one no check names, and the next failing proof renews them" {
  fixture_copy testcmd
  [ "$(fix_files "$FIX")" = '["tests/t_a.sh"]' ] || { echo "$FIX: $(fix_files "$FIX")"; jq -c .fixes .vbw/record.json; false; }
  printf 'broken\n' > src/b.txt && git commit -q -m "chore: b breaks" -- src/b.txt
  "$VBW" prove > /dev/null 2>&1 || true
  [ "$(fix_files "$FIX")" = '["tests/t_a.sh","tests/t_b.sh"]' ] || { echo "$FIX: $(fix_files "$FIX")"; false; }
}

@test "R317 lease: vbw run start fix opens a fix's recorded files: the guard lets the fixing Dev edit lib/road.sh, which no plan lists" {
  local f out
  f=$(finding R1 "the road script must check the lease" --file lib/road.sh)
  start "$f"
  jq -e '.lease.files | index("lib/road.sh") != null and index("src/pay.txt") != null' .vbw/record.json || { jq -c .lease .vbw/record.json; false; }
  out=$(file_call Edit lib/road.sh)
  ! denied "$out" || { echo "$out"; false; }
  out=$(bash_call 'printf "echo lease\n" >> lib/road.sh')
  ! denied "$out" || { echo "$out"; false; }
}

@test "R317 lease: a recorded protected check file is editable under the approval rules; an unrecorded one is still refused, naming the files the fix may edit; the edit waits for the user's approval" {
  local f out
  f=$(finding R1 "the refund check misses a case" --file tests/c2.sh)
  start "$f"
  jq -e '(.lease.editable | sort) == ["tests/c1.sh", "tests/c2.sh"]' .vbw/record.json || { jq -c .lease .vbw/record.json; false; }
  out=$(file_call Edit tests/c2.sh)
  ! denied "$out" || { echo "$out"; false; }
  out=$(file_call Edit tests/shared.sh)
  denied "$out" || { echo "tests/shared.sh was allowed: $out"; false; }
  reason "$out" | grep -q 'tests/c2.sh' || { reason "$out"; false; }
  printf 'sh tests/shared.sh && test -s src/refund.txt\n' > tests/c2.sh
  vbw_run commit --fix "$f" "test(refund): a refund file is not empty" tests/c2.sh
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  vbw_run show contract --changes
  [[ "$output" == *"tests/c2.sh"* ]] || { echo "$output"; false; }
}

@test "R317 lease: a test command fix's recorded protected check file is editable; other check files stay refused" {
  fix_edit_record '(.fixes[] | select(.id == "F2")).files = ["tests/c1.sh"]'
  start F2
  jq -e '.lease.files == null and .lease.editable == ["tests/c1.sh"]' .vbw/record.json || { jq -c .lease .vbw/record.json; false; }
  local out
  out=$(file_call Edit tests/c1.sh)
  ! denied "$out" || { echo "$out"; false; }
  out=$(file_call Edit tests/c2.sh)
  denied "$out" || { echo "tests/c2.sh was allowed: $out"; false; }
  reason "$out" | grep -q 'tests/c1.sh' || { reason "$out"; false; }
}

@test "R317 lease: the Dev commits a recorded file another plan delivered through vbw commit --fix, and the proof reports no change outside any plan for it" {
  fixture_copy shop
  local f
  f=$(finding R1 "paying must say so in the calm words" --file src/ui.txt)
  start "$f"
  printf 'calm and paid\n' > src/ui.txt
  vbw_run commit --fix "$f" "fix(ui): say the payment went through" src/ui.txt
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  git log -1 --format=%B | grep -qx "VBW-Fix: $f" || { git log -1 --format=%B; false; }
  VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
  "$VBW" prove > /dev/null 2>&1 || true
  jq -e '([(.evidence.deviations // [])[] | .file] | index("src/ui.txt")) == null and ((.evidence.scope // []) | length) == 0' .vbw/record.json \
    || { jq -c '.evidence | {deviations, scope}' .vbw/record.json; false; }
}

@test "R317 fix: vbw fix done stops a fix whose recorded file has an uncommitted change, naming the file" {
  local f
  f=$(finding R1 "the road script must check the lease" --file lib/road.sh)
  start "$f"
  printf 'echo half done\n' >> lib/road.sh
  VBW_SESSION_ID=s1 run "$VBW" fix done "$f" < /dev/null
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [[ "$output" == *"$f has uncommitted changes in: lib/road.sh"* ]] || { echo "$output"; false; }
  [ "$(jq -r --arg f "$f" '.fixes[] | select(.id == $f) | .status' .vbw/record.json)" = open ]
}

@test "R317 fix: cmd_fix_files and cmd_fix_checks count the recorded files: a check that reads one, or a finished requirement whose plan lists one, is the fix's" {
  run fix_kernel 'cmd_fix_files "$R" F1 | tr "\0" " "' "$(two_reqs '["t2.sh", "lib/road.sh"]')"
  [ "$output" = "a.txt lib/road.sh t2.sh " ] || { echo "files: $output"; false; }
  run fix_kernel 'cmd_fix_checks "$R" F1 | sort | tr "\n" " "' "$(two_reqs '["t2.sh"]')"
  [ "$output" = "C1 C2 " ] || { echo "a check reading a recorded file: $output"; false; }
  run fix_kernel 'cmd_fix_checks "$R" F1 | sort | tr "\n" " "' "$(two_reqs '["b.txt"]')"
  [ "$output" = "C1 C2 " ] || { echo "a plan listing a recorded file: $output"; false; }
  run fix_kernel 'cmd_fix_checks "$R" F1 | sort | tr "\n" " "' "$(two_reqs)"
  [ "$output" = "C1 " ] || { echo "no recorded files: $output"; false; }
}

@test "R317 fix: vbw next groups two fixes that both name lib/road.sh into one group, the groups disjoint; a test command fix still groups as any file" {
  fixture_copy shop
  local a b
  a=$(finding R1 "the road script must check the lease" --file lib/road.sh)
  b=$(finding R3 "the calm words come from the road script" --file lib/road.sh)
  run "$VBW" next --json < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e --arg a "$a" --arg b "$b" '.action == "fix"
    and any(.detail.groups[]; index($a) != null and index($b) != null)
    and ([.detail.groups[][]] | length) == ([.detail.groups[][]] | unique | length)' > /dev/null || { printf '%s' "$output" | jq -c '{action, detail}'; false; }
  fixture_copy shared
  run "$VBW" next --json < /dev/null
  printf '%s' "$output" | jq -e '.action == "fix" and .detail.groups == [["F1", "F2"]]' > /dev/null || { printf '%s' "$output" | jq -c '{action, detail}'; false; }
}

@test "R317 fix: vbw show fix names the recorded files beside the plan files and the check files the fix may edit, each edit waiting for the user's approval" {
  local f
  f=$(finding R1 "the road script must check the lease" --file lib/road.sh --file tests/c2.sh)
  vbw_run show fix "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qx 'opened for this fix: lib/road.sh, tests/c2.sh' || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qx "check files this fix may edit, each edit waiting for the user's approval: tests/c1.sh, tests/c2.sh" || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -q '^files (plans serving the requirement):' || { echo "$output"; false; }
  vbw_run show fix "$f" --json
  printf '%s' "$output" | jq -e '.opened == ["lib/road.sh", "tests/c2.sh"] and .editable == ["tests/c1.sh", "tests/c2.sh"]' > /dev/null || { echo "$output"; false; }
}

@test "R317 fix: a fix with no recorded files is shown, leased and grouped as before: nothing opened, its own check files editable" {
  vbw_run show fix F1 --json
  printf '%s' "$output" | jq -e '.opened == [] and .editable == ["tests/c1.sh"] and (.fix | has("files") | not)' > /dev/null || { echo "$output"; false; }
  vbw_run show fix F1
  ! printf '%s\n' "$output" | grep -q '^opened for this fix:' || { echo "$output"; false; }
  start F1
  jq -e '.lease.files == ["src/pay.txt", "src/refund.txt"] and .lease.editable == ["tests/c1.sh"]' .vbw/record.json || { jq -c .lease .vbw/record.json; false; }
}

@test "R317 brief: QA's specification names the --file form of vbw qa finding, and the fixing Dev's brief points to the files vbw show fix opens and their commit" {
  local qa="$PLUGIN_ROOT/agents/qa.md"
  grep -qF 'vbw qa finding <phase> <requirement> "<what is wrong, with evidence>" --file <path>' "$qa" || { grep -n 'qa finding' "$qa"; false; }
  grep -qF 'files opened for this fix: commit one with `vbw commit --fix F1 "<msg>" FILE...`' "$PLUGIN_ROOT/agents/dev.md" || { grep -n 'Fix:' "$PLUGIN_ROOT/agents/dev.md"; false; }
  command -v node > /dev/null 2>&1 || skip "node is not installed"
  run node "$RUN" "$PLUGIN_ROOT/workflows/fixing.js" '{"groups":[["F1"]],"session":"s1"}' '{}'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s' "$output" | jq -e '[.calls[] | select(.opts.agentType == "vbw:dev")][0].prompt
    | contains("opened for this fix") and contains("vbw commit --fix FIX MSG FILE")' > /dev/null || { printf '%s' "$output" | jq -r '.calls[0].prompt'; false; }
}

@test "R317 docs: the docs say QA names a fix's files with --file, that a test command fix records its failing test files, and that the fix round opens them" {
  local text
  text=$(cat "$REPO_ROOT/docs/proof.md" "$REPO_ROOT/docs/workflows.md" | tr '\n' ' ' | tr -s ' ')
  [[ "$text" == *'vbw qa finding'*'--file'* ]] || { echo "no vbw qa finding --file in the docs"; false; }
  [[ "$text" == *'opened for this fix'* ]] || { echo "the docs do not name the files opened for a fix"; false; }
  [[ "$text" == *'failing test files'*'recorded on the fix'* ]] || { echo "the docs do not say a test command fix records its failing test files"; false; }
  [[ "$text" == *'failing test files that proof named are recorded on the fix'* ]] || { echo "the docs do not say the failing test files that proof named are recorded on the fix"; false; }
}
