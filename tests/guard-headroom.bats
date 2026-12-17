#!/usr/bin/env bats
# R358 (T329; docs/guards.md, Budget): the Bash guard keeps at least 15% headroom on the
# nominal Mac (an Apple M1 Max): its own CPU per call, as tools/bench-hooks.sh measures it
# under PATH="/bin:$PATH", is at most 23 ms in every git, npm, big, interp, folders, loop
# and cross-project case at every record size, and at most 48 ms in the script and
# strings cases, which pay two passes. The bench's budgets stay 25 and 50 ms: only the
# measured cost drops. The figures are the Dev's measure under the build lease, recorded
# in tools/probes/guard-headroom.json (machine, PATH, date, load, the reference's ratio,
# every case) and in a decision; the release run's bench still judges every runner by
# its reference, as before. No refusal is weakened to win the time: the guard's answer on
# each of the bench's own inputs is pinned below, through the shipped hooks.json command
# (L1), and every guard test file keeps its cases.

load helper
load fixture-helper

P="$REPO_ROOT/tools/probes/guard-headroom.json"

# headroom_cases: each case R358 names, tab, its limit in ms.
headroom_cases() {
  local input label
  for input in git npm big interp folders script strings; do
    for label in "" ", large record" ", 51 checks" ", 500 checks" ", 2000 checks"; do
      case "$input" in
        script | strings) printf 'guard (%s%s)\t48\n' "$input" "$label" ;;
        *) printf 'guard (%s%s)\t23\n' "$input" "$label" ;;
      esac
    done
  done
  printf 'guard (loop)\t23\nguard (loop, large record)\t23\nguard (cross-project)\t23\n'
}

@test "R358 measured: on the nominal Mac every guard case R358 names is within its headroom (23 ms, 48 ms for script and strings), recorded with the machine, PATH, date, load and reference ratio, and the bench's budgets stay 25 and 50 ms" {
  [ -f "$P" ] || {
    echo "no recorded measure: tools/probes/guard-headroom.json"
    false
  }
  jq -e '(.machine | test("M1 Max")) and .path == "/bin:$PATH" and (.when | test("^20[0-9]{2}-[01][0-9]-[0-3][0-9]"))
      and (.load | type == "number") and (.ratio | type == "number")' "$P" > /dev/null || {
    echo "not measured on the nominal Mac under PATH=/bin:\$PATH, or no date, load or ratio:"
    jq -c '{machine, path, when, load, ratio}' "$P"
    false
  }
  local label limit
  while IFS=$'\t' read -r label limit; do
    jq -e --arg l "$label" --argjson m "$limit" '.cases[$l] | type == "number" and . <= $m' "$P" > /dev/null || {
      echo "$label: $(jq -c --arg l "$label" '.cases[$l]' "$P") ms, limit $limit ms"
      false
    }
  done < <(headroom_cases)
  grep -qxF 'BUDGET_MS="${VBW_HOOK_BUDGET_MS:-25}"' "$REPO_ROOT/tools/bench-hooks.sh" || {
    echo "the bench's guard budget is no longer 25 ms"
    false
  }
  grep -qE 'script\|strings\) budget=.*\* 2' "$REPO_ROOT/tools/bench-hooks.sh" || {
    echo "the script and strings cases no longer get twice the budget"
    false
  }
}

# The bench's own inputs, in projects shaped as the bench's: a build run of src/pay.py
# (no protected check file), a loop with no run, and a second project whose build run
# protects tests/c1.sh.
bench_projects() {
  vbw_setup
  local t
  t=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  git init -q .
  mkdir -p .vbw/runtime/scratch src
  jq -nc --arg t "$t" '{schema: 4, lease: {run: "build-1", kind: "build", session: "bench", started_at: $t, files: ["src/pay.py"]}, protected: [], checks: []}' > .vbw/record.json
  printf 'import json\nwith open("src/pay.py", "w") as f:\n    json.dump({"paid": True}, f)\nprint(open("src/pay.py").read())\n' > .vbw/runtime/scratch/x.py
  awk 'BEGIN { for (i = 0; i < 40; i++) {
    printf "note_%d = \"a position open and no bill for it, as agreed (D%d)\"  # open questions %d and 3 stay open\n", i, i, i
    printf "text_%d = \"\"\"\nopen questions 2 and 3 are marked decided, and Amendment 9 makes the rest final\nso the ledger stays open (D%d)\n\"\"\"\n", i, i
  } print "print(open(\"src/pay.py\").read())" }' > .vbw/runtime/scratch/y.py
  mkdir -p "$TEST_ROOT/loop/.vbw" "$TEST_ROOT/other/.vbw/runtime" "$TEST_ROOT/other/tests"
  git -C "$TEST_ROOT/loop" init -q
  jq -nc --arg t "$t" '{schema: 4, loop: {items: [{id: "T1", text: "Bench", proof: "auto", status: "waiting"}], ceiling: null, session: "bench", started_at: $t, baseline: {}}, protected: [], checks: []}' > "$TEST_ROOT/loop/.vbw/record.json"
  git -C "$TEST_ROOT/other" init -q
  jq -nc --arg t "$t" '{schema: 4, lease: {run: "build-2", kind: "build", session: "bench", started_at: $t, files: ["src/pay.py"]}, protected: ["tests/c1.sh"], checks: []}' > "$TEST_ROOT/other/.vbw/record.json"
  : > "$TEST_ROOT/other/.vbw/runtime/run-open"
}

setup_file() { fixture_build benchprojects bench_projects; }
setup() { fixture_copy benchprojects; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# answer DIR AGENT COMMAND: the Bash guard's answer, as the bench's case calls it, from the
# project at DIR (AGENT: the agent type, or empty for the main session): "allow", or
# "deny: " and the reason's first line.
answer() {
  local out
  out=$(jq -nc --arg d "$1" --arg a "$2" --arg c "$3" '{hook_event_name: "PreToolUse", tool_name: "Bash", cwd: $d, session_id: "bench", tool_input: {command: $c}}
      + (if $a == "" then {} else {agent_id: "x1", agent_type: $a} end)' | HOOK_PROJECT_DIR="$1" vbw_hook PreToolUse Bash 2> /dev/null)
  if [ -z "$out" ]; then printf 'allow\n'; else printf '%s' "$out" | jq -r '"deny: " + (.hookSpecificOutput.permissionDecisionReason | split("\n")[0])'; fi
}

# expect NAME WANT DIR AGENT COMMAND: the answer for the bench's input NAME is WANT.
expect() {
  local got
  got=$(answer "$3" "$4" "$5")
  [ "$got" = "$2" ] || {
    printf '%s: the guard answers\n  %s\nwhere it answered\n  %s\n' "$1" "$got" "$2"
    return 1
  }
}

@test "R358 answers: the Bash guard answers each of the bench's own inputs as it did before the speed work" {
  local big
  big=$(awk 'BEGIN { for (i = 0; i < 400; i++) printf "line %d with \"quotes\" and $(cmd) and git words\n", i }')
  expect git allow "$PROJECT" "" "git status && npm test -- --watch=false 2>&1 | tail -20; cat <<EOF > notes.md
hello \"world\" \$(date)
EOF"
  expect npm allow "$PROJECT" "" "npm test -- --watch=false 2>&1 | tail -20"
  expect big allow "$PROJECT" "" "git add notes.md && cat > notes.md <<'EOF'
${big}EOF"
  expect interp "deny: VBW guard: open(p, \"w\") writes a file the guard cannot name: the program gives its target through a variable, an expression or another call, so the guard cannot read where it writes" \
    "$PROJECT" workflow-subagent "python3 - <<'EOF'
import json
with open(\"src/pay.py\", \"w\") as f:
    json.dump({\"paid\": True}, f)
p = \"src/pay.py\"
with open(p, \"w\") as g:
    g.write(\"x\")
print(open(\"src/pay.py\").read())
EOF"
  expect script allow "$PROJECT" workflow-subagent "python3 .vbw/runtime/scratch/x.py"
  expect strings allow "$PROJECT" workflow-subagent "python3 .vbw/runtime/scratch/y.py"
  expect folders allow "$PROJECT" workflow-subagent "pushd src > /dev/null && printf x > pay.py; popd > /dev/null && git -C src checkout -- pay.py"
  expect loop "deny: VBW guard: the loop never leaves the project: git push is not run while a loop is on" \
    "$TEST_ROOT/loop" "" "git push origin main"
  expect cross-project "deny: VBW guard: tests/c1.sh is a protected check file: a protected check file is never edited during a build" \
    "$PROJECT" workflow-subagent "printf x > $TEST_ROOT/other/tests/c1.sh"
}
