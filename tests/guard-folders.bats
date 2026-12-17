#!/usr/bin/env bats
# R322 (T238, T243, D783; docs/guards.md): the Bash guard judges a write in the folder it
# really lands in. It follows pushd, popd and git -C as it follows cd (a subshell's change
# of folder ends at its closing bracket), so after one of them a file of the plan is
# allowed and a file outside the plan is refused. A write it cannot place for certain
# (after a cd, pushd or git -C to a variable, ~, - or an expansion, a pushd with no folder
# or with +N/-N, a popd with no matching pushd) is refused under a run, saying the folder
# could not be worked out and asking for the plain path; the record's protection uses the
# same folder rule for every caller. A plan file named from inside a nested folder (a crate
# in a workspace) stays allowed however the path is spelled. L1: the hooks run through
# hooks.json the way Claude Code runs them (vbw_hook).

load helper
load fixture-helper

# The plan writes src/pay.txt and the nested crate's test helper ws/crates/foo/tests/helper.rs.
folders_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src tests ws/src ws/crates/foo/tests ws/crates/bar/tests
  printf 'grep -qx paid src/pay.txt\n' > tests/c1.sh
  printf 'fn helper() {}\n' > ws/crates/foo/tests/helper.rs
  jq -nc '{phases: [{id: "P1", title: "Pay", reqs: ["R1"], goal: "Customers pay", criteria: ["paid"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.txt", "ws/crates/foo/tests/helper.rs"], after: [], tasks: ["pay"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]}],
    rules: [{req: "R1", text: "a customer can pay", check: "C1"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "chore(test): planned"
  "$VBW" approve > /dev/null
}

setup_file() { fixture_build folders folders_project; }
setup() { fixture_copy folders; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

open_run() { VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null; }

# bash_as AGENT COMMAND: a Bash call (AGENT "" is the main session) from HOOK_DIR (default the project).
bash_as() {
  jq -nc --arg d "${HOOK_DIR:-$PROJECT}" --arg c "$2" --arg a "$1" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: "Bash", tool_input: {command: $c}}
    + (if $a == "" then {} else {agent_id: "a1", agent_type: $a} end)' | vbw_hook PreToolUse Bash
}
dev() { bash_as vbw:dev "$1"; }
# file_as TOOL PATH: a Write or Edit by a Dev from HOOK_DIR.
file_as() {
  jq -nc --arg d "${HOOK_DIR:-$PROJECT}" --arg t "$1" --arg p "$2" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: $t, agent_id: "a1", agent_type: "vbw:dev",
    tool_input: (if $t == "Write" then {file_path: $p, content: "x"} else {file_path: $p, old_string: "fn", new_string: "pub fn"} end)}' | vbw_hook PreToolUse "$1"
}

# allowed OUTPUT WHAT: the hook let the call through (no answer).
allowed() { [ -z "$1" ] || { echo "$2 was not allowed: $1"; return 1; }; }
# reason OUTPUT: the deny reason, empty when the call was not denied.
reason() { printf '%s' "$1" | jq -r 'select(.hookSpecificOutput.permissionDecision == "deny") | .hookSpecificOutput.permissionDecisionReason' 2> /dev/null; }
# outside OUTPUT PATH WHAT: refused as a file outside the run's files, naming PATH (project-relative).
outside() {
  local why
  why=$(reason "$1")
  [ -n "$why" ] || { echo "$3 was not refused: $1"; return 1; }
  [[ "$why" == *"$2 is outside this run's files"* ]] || { echo "$3: the refusal does not name $2 as outside the run's files: $why"; return 1; }
}
# unplaced OUTPUT WHAT: refused because the guard cannot work out the folder, asking for the plain path.
unplaced() {
  local why
  why=$(reason "$1")
  [ -n "$why" ] || { echo "$2 was not refused: $1"; return 1; }
  [[ "$why" == *"folder the guard cannot work out"* ]] || { echo "$2: the refusal does not say the folder could not be worked out: $why"; return 1; }
  [[ "$why" == *"Next: "*"plain path (from the project root or absolute)"* ]] || { echo "$2: the refusal does not ask for the plain path: $why"; return 1; }
}
# record_refused OUTPUT WHAT: refused as a write of VBW's record.
record_refused() {
  [[ "$(reason "$1")" == *".vbw/record.json is written only by vbw"* ]] || { echo "$2 was not refused as a write of the record: $1"; return 1; }
}

@test "R322 follow: after pushd DIR a relative write by every writer the guard reads (touch included) is judged at DIR/path: the nested crate's plan file is allowed, ws/src/pay.txt outside the plan is refused" {
  open_run
  local w
  # T243's pinned case: only src/pay.txt is the plan's, so ws/src/pay.txt is not.
  outside "$(dev 'pushd ws && printf x > src/pay.txt')" ws/src/pay.txt "pushd ws && printf x > src/pay.txt"
  allowed "$(dev 'pushd ws/crates/foo && printf x > tests/helper.rs')" "pushd ws/crates/foo && printf x > tests/helper.rs"
  for w in 'printf x > %s' 'printf x >> %s' 'cat > %s <<EOF
x
EOF' 'printf x | tee %s' 'touch %s' 'cp ../../../src/pay.txt %s' 'sed -i.bak s/a/b/ %s' "python3 -c \"open('%s', 'w').write('x')\""; do
    # shellcheck disable=SC2059 # the writer is the format
    allowed "$(dev "pushd ws/crates/foo > /dev/null && $(printf "$w" tests/helper.rs)")" "pushd ws/crates/foo, then: $w"
    # shellcheck disable=SC2059
    outside "$(dev "pushd ws > /dev/null && $(printf "$w" src/pay.txt)")" ws/src/pay.txt "pushd ws, then: $w"
  done
}

@test "R322 follow: popd returns to the folder before its pushd, nested pairs are followed in order" {
  open_run
  allowed "$(dev 'pushd ws/crates && pushd foo && printf x > tests/helper.rs && popd && printf x > foo/tests/helper.rs && popd && printf x > src/pay.txt')" "two nested pushd/popd pairs"
  outside "$(dev 'pushd ws/crates && pushd foo && popd && printf x > tests/helper.rs')" ws/crates/tests/helper.rs "popd back to ws/crates"
  allowed "$(dev 'pushd ws && popd && printf x > src/pay.txt')" "pushd ws && popd, then the root's src/pay.txt"
  outside "$(dev 'pushd ws; popd; pushd ws; printf x > src/pay.txt')" ws/src/pay.txt "pushd again after a popd"
}

@test "R322 follow: git -C DIR judges checkout and restore paths at DIR/PATH, several -C combine as git does" {
  open_run
  outside "$(dev 'git -C ws checkout -- src/pay.txt')" ws/src/pay.txt "git -C ws checkout -- src/pay.txt"
  allowed "$(dev 'git -C ws -C crates/foo checkout -- tests/helper.rs')" "git -C ws -C crates/foo checkout -- tests/helper.rs"
  allowed "$(dev 'git -C ws/crates/foo restore tests/helper.rs')" "git -C ws/crates/foo restore tests/helper.rs"
  outside "$(dev 'git -C ws/crates -C bar restore tests/helper.rs')" ws/crates/bar/tests/helper.rs "git -C ws/crates -C bar restore"
  # -C names the folder of that one git command only: the next command is back where it was.
  allowed "$(dev 'git -C ws status && printf x > src/pay.txt')" "a write after git -C ws status"
}

@test "R322 follow: a change of folder inside a subshell ends at its closing bracket" {
  open_run
  allowed "$(dev '(cd ws/crates/foo && printf x > tests/helper.rs) && printf x > src/pay.txt')" "a write after the subshell, at the root"
  allowed "$(dev '(pushd ws/crates/foo && printf x > tests/helper.rs); printf x > src/pay.txt')" "a write after a pushd subshell"
  outside "$(dev '(cd ws/crates/foo; printf x > src/pay.txt)')" ws/crates/foo/src/pay.txt "a write inside the subshell, after its cd"
  outside "$(dev '(cd ws/crates/foo) && printf x > tests/helper.rs')" tests/helper.rs "a write after the subshell is judged at the root"
}

@test "R322 follow: the nested crate of T238: from the session folder ws/crates/foo, Write and Edit by every spelling of the plan file are allowed and the same spellings outside it are refused" {
  open_run
  local t p
  HOOK_DIR="$PROJECT/ws/crates/foo"
  for t in Write Edit; do
    for p in tests/helper.rs ./tests/helper.rs ../foo/tests/helper.rs ../../../ws/crates/foo/tests/helper.rs "$PROJECT/ws/crates/foo/tests/helper.rs"; do
      allowed "$(file_as "$t" "$p")" "$t $p from ws/crates/foo"
    done
    outside "$(file_as "$t" tests/other.rs)" ws/crates/foo/tests/other.rs "$t tests/other.rs from ws/crates/foo"
    outside "$(file_as "$t" ../bar/tests/helper.rs)" ws/crates/bar/tests/helper.rs "$t ../bar/tests/helper.rs from ws/crates/foo"
    outside "$(file_as "$t" "$PROJECT/tests/helper.rs")" tests/helper.rs "$t of the root's tests/helper.rs by absolute path"
  done
  HOOK_DIR="$PROJECT"
  allowed "$(file_as Write ws/crates/foo/tests/helper.rs)" "Write ws/crates/foo/tests/helper.rs from the project root"
}

@test "R322 follow: the nested crate of T238 in Bash: cd into the crate, a subshell form and a bare redirect from the crate folder are allowed; outside the plan is refused" {
  open_run
  allowed "$(dev 'cd ws/crates/foo && printf x > tests/helper.rs')" "cd ws/crates/foo && printf x > tests/helper.rs"
  allowed "$(dev '(cd ws/crates/foo && printf x > tests/helper.rs)')" "the subshell form"
  HOOK_DIR="$PROJECT/ws/crates/foo"
  allowed "$(dev 'printf x > tests/helper.rs')" "a bare redirect from the crate folder"
  outside "$(dev 'printf x > tests/other.rs')" ws/crates/foo/tests/other.rs "a bare redirect to a file outside the plan"
}

@test "R322 follow: tools/bench-hooks.sh measures a build agent's command that uses pushd, popd and git -C" {
  local bench="$REPO_ROOT/tools/bench-hooks.sh"
  grep -qE '^GUARD_INPUTS=.*[" ]folders[" ]' "$bench" || { echo "tools/bench-hooks.sh has no folders input in GUARD_INPUTS"; false; }
  local line
  line=$(grep -F '/folders.json"' "$bench" || true)
  [ -n "$line" ] || { echo "no folders.json case is written"; false; }
  [[ "$line" == *pushd* && "$line" == *popd* && "$line" == *"git -C"* && "$line" == *agent_type* ]] || { echo "the folders case is not a build agent's command with pushd, popd and git -C: $line"; false; }
}

@test "R322 place: under a run a write after a change of folder the guard cannot place is refused, saying so and asking for the plain path" {
  open_run
  local c
  # The pinned case, then every form of a folder the guard cannot work out.
  for c in 'cd "$W"' 'cd $W' 'cd ${W}' 'cd ~/x' 'cd -' 'cd "$(git rev-parse --show-toplevel)"' 'cd `pwd`' \
           'pushd "$W"' 'pushd ~' 'pushd' 'pushd +1' 'pushd -1' 'popd'; do
    unplaced "$(dev "$c && printf x > src/pay.txt")" "$c && printf x > src/pay.txt"
  done
  unplaced "$(dev 'git -C "$W" checkout -- src/pay.txt')" 'git -C "$W" checkout -- src/pay.txt'
  unplaced "$(dev 'git -C ~/x restore src/pay.txt')" 'git -C ~/x restore src/pay.txt'
  unplaced "$(dev 'pushd ws && popd && popd && printf x > src/pay.txt')" "a popd with no pushd left"
  unplaced "$(dev 'cd "$W"; cp a.txt src/pay.txt')" 'cd "$W"; cp a.txt src/pay.txt'
}

@test "R322 place: an uncertain change of folder followed by no write passes, a write before it is judged as today, an absolute path after it is judged as written, and the main session is not held to it" {
  open_run
  allowed "$(dev 'cd "$W" && ls')" 'cd "$W" && ls'
  allowed "$(dev 'pushd "$X" && cargo test')" 'pushd "$X" && cargo test'
  allowed "$(dev 'printf x > src/pay.txt && cd "$W" && ls')" "a plan file written before the uncertain cd"
  outside "$(dev 'printf x > notes.txt && cd "$W" && ls')" notes.txt "a file outside the plan written before the uncertain cd"
  allowed "$(dev "cd \"\$W\" && printf x > '$PROJECT/src/pay.txt'")" "an absolute plan path after the uncertain cd"
  outside "$(dev "cd \"\$W\" && printf x > '$PROJECT/notes.txt'")" notes.txt "an absolute path outside the plan after the uncertain cd"
  allowed "$(bash_as "" 'cd "$W" && printf x > src/pay.txt')" "the main session's write after an uncertain cd"
}

@test "R322 record: the record's protection follows pushd, popd and git -C and refuses a relative record.json after a change it cannot place, for every caller" {
  local who
  for who in "" vbw:dev; do
    record_refused "$(bash_as "$who" 'pushd .vbw && printf x > record.json')" "pushd .vbw && printf x > record.json (${who:-main session})"
    record_refused "$(bash_as "$who" 'git -C .vbw checkout -- record.json')" "git -C .vbw checkout -- record.json (${who:-main session})"
    record_refused "$(bash_as "$who" 'cd .vbw && printf x > record.json')" "cd .vbw && printf x > record.json (${who:-main session})"
    record_refused "$(bash_as "$who" 'cd "$W" && printf x > record.json')" "cd \"\$W\" && printf x > record.json (${who:-main session})"
    allowed "$(bash_as "$who" 'pushd .vbw && popd && printf x > record.json')" "a record.json at the root after popd (${who:-main session})"
    allowed "$(bash_as "$who" 'git -C .vbw log -1 -- record.json')" "git -C .vbw log of the record (${who:-main session})"
  done
}

@test "R322 docs: docs/guards.md says pushd, popd and git -C are followed and lists the changes of folder refused as not placeable" {
  local doc="$REPO_ROOT/docs/guards.md" text
  text=$(tr '\n' ' ' < "$doc")
  [[ "$text" != *"a \`pushd\` and a \`git -C\` are not resolved"* ]] || { echo "docs/guards.md still says pushd and git -C are not resolved"; false; }
  local w
  for w in '`pushd`' '`popd`' '`git -C`' 'subshell' 'cannot work out' 'variable' '`~`' '`-`' '+N' 'plain path'; do
    [[ "$text" == *"$w"* ]] || { echo "docs/guards.md does not name $w"; false; }
  done
}

# R355 (T341, T349): a refusal of a write the guard cannot place says exactly why. A path
# through a shell or loop variable names the variable as written, says the guard cannot work
# out where it lands and asks for the plain path, even inside the project, never 'outside the
# project'; a temporary file outside the project (a /tmp path, mktemp with no TMPDIR set) is
# refused with a Next: line naming a TMPDIR inside the project (.vbw/runtime/scratch/), and
# the command run that way passes.

# unplaceable OUTPUT VAR WHAT: refused naming VAR as written, saying the guard cannot work out
# where the write lands, asking for the plain path, and never saying 'outside the project'.
unplaceable() {
  local why
  why=$(reason "$1")
  [ -n "$why" ] || { echo "$3 was not refused: $1"; return 1; }
  [[ "$why" == *"$2"* ]] || { echo "$3: the refusal does not name $2: $why"; return 1; }
  [[ "$why" == *"cannot work out where"* ]] || { echo "$3: the refusal does not say the guard cannot work out where it lands: $why"; return 1; }
  [[ "$why" == *"Next: "*"plain path (from the project root or absolute)"* ]] || { echo "$3: the refusal does not ask for the plain path: $why"; return 1; }
  [[ "$why" != *"outside the project"* ]] || { echo "$3: the refusal says outside the project: $why"; return 1; }
}

@test "R355 variable: a write through a shell or loop variable is refused naming the variable, saying where it lands cannot be worked out and asking for the plain path, never 'outside the project'" {
  open_run
  unplaceable "$(dev 'echo x > $OUT')" '$OUT' 'a redirect to $OUT'
  unplaceable "$(dev 'echo x > ${dir}/x')" '${dir}' 'a redirect to ${dir}/x'
  unplaceable "$(dev 'for f in a b; do echo x > "$f"; done')" '$f' 'a loop variable'
  unplaceable "$(dev 'echo x > .vbw/runtime/scratch/$d/out.txt')" '$d' 'a variable inside a project path'
  unplaceable "$(dev 'touch src/$name.txt')" '$name' 'touch through a variable'
}

@test "R355 temporary: a temporary file outside the project is refused with a Next: line naming TMPDIR inside the project, and the command run that way passes" {
  open_run
  local why next
  why=$(reason "$(dev 'echo x > /tmp/vbw-r355.txt')")
  [ -n "$why" ] || { echo "a write to /tmp was not refused"; false; }
  next=$(printf '%s\n' "$why" | grep '^Next: ' || true)
  [[ "$next" == *"TMPDIR"* && "$next" == *".vbw/runtime/scratch/"* ]] || { echo "the Next: line does not name TMPDIR inside the project: $why"; false; }
  # The guard runs with no TMPDIR set, as the command does.
  why=$(unset TMPDIR && reason "$(dev 'f=$(mktemp) && sh tests/c1.sh "$f"')")
  [ -n "$why" ] || { echo "mktemp with no TMPDIR set was not refused"; false; }
  next=$(printf '%s\n' "$why" | grep '^Next: ' || true)
  [[ "$next" == *"TMPDIR"* && "$next" == *".vbw/runtime/scratch/"* ]] || { echo "the Next: line does not name TMPDIR inside the project: $why"; false; }
  allowed "$(dev 'TMPDIR=.vbw/runtime/scratch/ mktemp')" 'mktemp with TMPDIR inside the project'
}

@test "R355 kept: a write outside the project is still refused as outside it, and the R322 words for a change of folder the guard cannot place are unchanged" {
  open_run
  local why
  why=$(reason "$(dev 'echo x > /etc/vbw-r355.txt')")
  [[ "$why" == *"/etc/vbw-r355.txt is outside the project"* ]] || { echo "not refused as outside the project: $why"; false; }
  unplaced "$(dev 'cd "$WORK" && echo x > out.txt')" 'a write after cd to a variable'
}

@test "R355 docs: docs/guards.md says a path through a variable is refused because the guard cannot work out where it lands, and names TMPDIR in .vbw/runtime/scratch/ for temporary files" {
  local doc="$REPO_ROOT/docs/guards.md"
  grep -q 'cannot work out where' "$doc" || { echo "docs/guards.md does not say the guard cannot work out where a variable's write lands"; false; }
  grep 'TMPDIR' "$doc" | grep -qF '.vbw/runtime/scratch/' || { echo "docs/guards.md does not name TMPDIR inside .vbw/runtime/scratch/"; false; }
}
