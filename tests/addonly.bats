#!/usr/bin/env bats
# R323 (T237, D785; docs/workflows.md): a plan declares a shared file it only adds lines to
# (plans[].adds, its add-only files) and adds lines to it with vbw add PLAN FILE [--under
# HEADING], lines on standard input: at the end of the file or at the end of the section
# under a heading, never changing or removing a line already there. vbw add holds a lock and
# keeps which plan added which lines, so plans adding at once keep every line; same-spot lines
# sit in the order the adds finished. vbw commit PLAN commits HEAD plus only that plan's lines,
# vbw plan done accepts the file when the only other differences are other building plans'
# recorded lines, vbw plan reset takes the plan's lines out, the guard refuses a builder's
# direct write naming vbw add, the scope check counts a plan's own added lines as inside it,
# and a fix round changes the file whole as an ordinary file. L1: the kernel and the hooks on
# a fixture project.

load helper
load fixture-helper

REGISTER='# Register

## Open

- open one

## Done

- done one'

# The register and a file whose last line has no line ending are committed; P1.1 and P1.2 add
# to the register, P1.3 to the unterminated file. No phase keeps a tier, so plan done asks for
# no breaks; C1 always passes.
addonly_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] The register lists every item\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  mkdir -p src docs tests
  printf 'a\n' > src/a.txt
  printf 'b\n' > src/b.txt
  printf 'c\n' > src/c.txt
  printf '%s\n' "$REGISTER" > docs/register.md
  printf 'first\nlast' > docs/glue.md
  printf 'true\n' > tests/c1.sh
  git add -A && git commit -q -m "feat(shop): register"
  jq -nc '{phases: [{id: "P1", title: "Register", reqs: ["R1"], goal: "g", criteria: ["c"]}],
    plans: [{id: "P1.1", phase: "P1", title: "A", reqs: ["R1"], files: ["src/a.txt"], adds: ["docs/register.md"], after: [], tasks: ["a"]},
            {id: "P1.2", phase: "P1", title: "B", reqs: ["R1"], files: ["src/b.txt"], adds: ["docs/register.md"], after: [], tasks: ["b"]},
            {id: "P1.3", phase: "P1", title: "C", reqs: ["R1"], files: ["src/c.txt"], adds: ["docs/glue.md"], after: [], tasks: ["c"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]}],
    rules: [{req: "R1", text: "the register lists every item", check: "C1"}]}' | "$VBW" apply > /dev/null
  edit 'del(.phases[].tier, .phases[].proposed, .phases[].reasons, .phases[].predicted)'
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
}

setup_file() { fixture_build addonly addonly_project; }
setup() { fixture_copy addonly; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# edit FILTER: change the record by hand (a state the build would reach).
edit() { jq "$1" .vbw/record.json > "$TEST_ROOT/edit.json" && cat "$TEST_ROOT/edit.json" > .vbw/record.json; }
# building ID...: those plans are building, as a build run makes them.
building() { local ids; ids=$(printf '%s\n' "$@" | jq -R . | jq -sc .); edit "(.plans[] | select(.id as \$i | $ids | index(\$i))).status = \"building\""; }
# add PLAN FILE [--under HEADING] LINES...: vbw add with LINES on its input.
add() {
  local plan="$1" file="$2"
  shift 2
  local opts=()
  if [ "${1:-}" = --under ]; then opts=(--under "$2"); shift 2; fi
  printf '%s\n' "$@" | "$VBW" add "$plan" "$file" ${opts[@]+"${opts[@]}"}
}
head_of() { git show "HEAD:$1"; }
# commit_diff FILE: the lines the last commit added (+) and removed (-) in FILE.
commit_diff() { git show --format= HEAD -- "$1" | grep -E '^[-+]' | grep -vE '^(\+\+\+|---) ' || true; }

@test "R323 apply: vbw apply refuses an add-only entry that is also a changed file, not a tracked text file, a check file, under .vbw/ or a workspace-wide file, naming the plan, the file and why; the record is unchanged" {
  printf 'bin\0ary\n' > docs/logo.bin
  printf '[workspace]\n' > Cargo.toml
  printf '# lock\n' > Cargo.lock
  printf 'notes\n' > .vbw/notes.md
  git add -A && git commit -q -m "chore(shop): more files"
  local case plan file why sum
  sum=$(cksum < .vbw/record.json)
  for case in 'docs/register.md|["docs/register.md"]|also among the files it changes' \
              'docs/new.md|["src/z.txt"]|not a tracked text file' \
              'docs/logo.bin|["src/z.txt"]|not a tracked text file' \
              'tests/c1.sh|["src/z.txt"]|check file' \
              '.vbw/notes.md|["src/z.txt"]|under .vbw/' \
              'Cargo.lock|["src/z.txt"]|workspace-wide' \
              'Cargo.toml|["src/z.txt"]|workspace-wide'; do
    file=${case%%|*}; plan=${case#*|}; why=${plan#*|}; plan=${plan%%|*}
    run "$VBW" apply --patch <<< "$(jq -nc --arg f "$file" --argjson files "$plan" '{plans: [{id: "P1.3", phase: "P1", title: "C", reqs: ["R1"], files: $files, adds: [$f], after: [], tasks: ["c"]}]}')"
    [ "$status" -ne 0 ] || { echo "accepted an add-only $file: $output"; false; }
    [[ "$output" == *P1.3* && "$output" == *"$file"* && "$output" == *"$why"* ]] || { echo "the refusal of $file does not name P1.3, the file and '$why': $output"; false; }
    [ "$(cksum < .vbw/record.json)" = "$sum" ] || { echo "the refused $file changed the record"; false; }
  done
}

@test "R323 add: lines go at the end of the file or at the end of the section under a heading; same-spot lines sit in the order the adds finished; nothing already there changes" {
  building P1.1 P1.2
  add P1.1 docs/register.md '- a1'
  add P1.2 docs/register.md --under '## Open' '- b1'
  add P1.1 docs/register.md --under '## Open' '- a2' '- a3'
  [ "$(cat docs/register.md)" = '# Register

## Open

- open one
- b1
- a2
- a3

## Done

- done one
- a1' ] || { cat docs/register.md; false; }
}

@test "R323 add: an added line is never glued to a last line that has no line ending" {
  building P1.3
  add P1.3 docs/glue.md 'added'
  [ "$(cat docs/glue.md)" = 'first
last
added' ] || { od -c docs/glue.md; false; }
  [ "$(tail -c 1 docs/glue.md | od -An -c | tr -d ' ')" = '\n' ] || { echo "the added line has no line ending"; false; }
}

@test "R323 add: vbw add refuses a plan that is not building, a file not in its add-only list, a missing or doubled heading, empty input and a NUL byte; the file is unchanged" {
  building P1.1
  local sum
  sum=$(cksum < docs/register.md)
  run add P1.3 docs/glue.md 'x'
  [ "$status" -ne 0 ] && [[ "$output" == *"P1.3 is not building"* ]] || { echo "$output"; false; }
  run add P1.1 docs/glue.md 'x'
  [ "$status" -ne 0 ] && [[ "$output" == *"docs/glue.md is not one of P1.1's add-only files"* ]] || { echo "$output"; false; }
  run add P1.1 docs/register.md --under '## Nope' 'x'
  [ "$status" -ne 0 ] && [[ "$output" == *"## Nope"* && "$output" == *"not in docs/register.md"* ]] || { echo "$output"; false; }
  printf '\n## Open\n' >> docs/register.md
  git commit -q -am "docs(register): a second Open"
  sum=$(cksum < docs/register.md)
  run add P1.1 docs/register.md --under '## Open' 'x'
  [ "$status" -ne 0 ] && [[ "$output" == *"## Open"* && "$output" == *"2 times"* ]] || { echo "$output"; false; }
  run "$VBW" add P1.1 docs/register.md < /dev/null
  [ "$status" -ne 0 ] && [[ "$output" == *"no lines to add"* ]] || { echo "$output"; false; }
  run sh -c 'printf "a\0b\n" | "$0" add P1.1 docs/register.md' "$VBW"
  [ "$status" -ne 0 ] && [[ "$output" == *"NUL"* ]] || { echo "$output"; false; }
  [ "$(cksum < docs/register.md)" = "$sum" ] || { echo "a refused add changed the file"; false; }
}

@test "R323 add: adds from many processes at once keep every line exactly once, and each plan's commit holds exactly its own" {
  building P1.1 P1.2
  local i pids=() p
  for i in 1 2 3 4 5 6 7 8; do
    add P1.1 docs/register.md "- P1.1 item $i" > /dev/null &
    pids+=($!)
    add P1.2 docs/register.md --under '## Open' "- P1.2 item $i" > /dev/null &
    pids+=($!)
  done
  for p in "${pids[@]}"; do wait "$p" || { echo "an add failed"; false; }; done
  for i in 1 2 3 4 5 6 7 8; do
    [ "$(grep -cxF -- "- P1.1 item $i" docs/register.md)" = 1 ] || { echo "- P1.1 item $i is not there once"; cat docs/register.md; false; }
    [ "$(grep -cxF -- "- P1.2 item $i" docs/register.md)" = 1 ] || { echo "- P1.2 item $i is not there once"; cat docs/register.md; false; }
  done
  [ "$(wc -l < docs/register.md | tr -d ' ')" = 25 ] || { cat docs/register.md; false; }
  "$VBW" commit P1.1 "docs(register): P1.1 items" > /dev/null
  [ "$(head_of docs/register.md | grep -c 'P1.1 item')" = 8 ] && [ "$(head_of docs/register.md | grep -c 'P1.2 item')" = 0 ] || { head_of docs/register.md; false; }
  "$VBW" commit P1.2 "docs(register): P1.2 items" > /dev/null
  git diff --quiet HEAD -- docs/register.md || { git diff HEAD -- docs/register.md; false; }
}

@test "R323 commit: vbw commit PLAN commits HEAD plus only its own lines in their places, other plans' lines stay uncommitted and unchanged, and the user's staged files are untouched" {
  building P1.1 P1.2
  add P1.1 docs/register.md '- a1'
  add P1.2 docs/register.md --under '## Open' '- b1'
  add P1.1 docs/register.md --under '## Open' '- a2'
  printf 'a changed\n' > src/a.txt
  printf 'mine\n' > notes.txt
  git add notes.txt
  cp docs/register.md "$TEST_ROOT/worktree.md"
  run "$VBW" commit P1.1 "docs(register): add a1 and a2"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(head_of docs/register.md)" = '# Register

## Open

- open one
- a2

## Done

- done one
- a1' ] || { head_of docs/register.md; false; }
  [ "$(commit_diff docs/register.md)" = '+- a2
+- a1' ] || { commit_diff docs/register.md; false; }
  [ "$(head_of src/a.txt)" = 'a changed' ]
  cmp -s docs/register.md "$TEST_ROOT/worktree.md" || { echo "the commit changed the working file"; diff docs/register.md "$TEST_ROOT/worktree.md"; false; }
  [ "$(git diff --cached --name-only)" = notes.txt ] || { echo "the user's staged files changed: $(git diff --cached --name-only)"; false; }
  git show --format=%B -s HEAD | grep -qx 'VBW-Plan: P1.1' || { git show -s HEAD; false; }
  run "$VBW" commit P1.2 "docs(register): add b1"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(commit_diff docs/register.md)" = '+- b1' ] || { commit_diff docs/register.md; false; }
  git diff --quiet HEAD -- docs/register.md || { git diff HEAD -- docs/register.md; false; }
  [ "$(git diff --cached --name-only)" = notes.txt ] || { echo "the user's staged files changed"; false; }
}

@test "R323 commit: plans committing in the opposite order of their adds leave HEAD in the order the adds finished, the working file clean" {
  building P1.1 P1.2
  add P1.1 docs/register.md '- a1'
  add P1.2 docs/register.md '- b1'
  "$VBW" commit P1.2 "docs(register): add b1" > /dev/null
  [ "$(commit_diff docs/register.md)" = '+- b1' ] || { commit_diff docs/register.md; false; }
  "$VBW" commit P1.1 "docs(register): add a1" > /dev/null
  [ "$(commit_diff docs/register.md)" = '+- a1' ] || { commit_diff docs/register.md; false; }
  [ "$(head_of docs/register.md | tail -n 2)" = '- a1
- b1' ] || { head_of docs/register.md; false; }
  git diff --quiet HEAD -- docs/register.md || { git diff HEAD -- docs/register.md; false; }
}

@test "R323 commit: a user's staged change to the add-only file refuses the commit naming the file, and nothing is committed" {
  building P1.1
  add P1.1 docs/register.md '- a1'
  git add docs/register.md
  local head
  head=$(git rev-parse HEAD)
  run "$VBW" commit P1.1 "docs(register): add a1"
  [ "$status" -ne 0 ] && [[ "$output" == *"docs/register.md"* ]] || { echo "$output"; false; }
  [ "$(git rev-parse HEAD)" = "$head" ] || { echo "something was committed"; false; }
  [ "$(git diff --cached --name-only)" = docs/register.md ] || { echo "the user's staging changed"; false; }
}

@test "R323 commit: vbw plan done accepts the add-only file once its lines are in HEAD and the rest is other building plans' recorded lines, and refuses a changed, removed or unrecorded line naming the file and the line" {
  building P1.1 P1.2
  add P1.1 docs/register.md '- a1'
  add P1.2 docs/register.md --under '## Open' '- b1'
  run "$VBW" plan done P1.1
  [ "$status" -ne 0 ] && [[ "$output" == *"docs/register.md"* ]] || { echo "done before its lines were committed: $output"; false; }
  "$VBW" commit P1.1 "docs(register): add a1" > /dev/null
  run "$VBW" plan done P1.1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  # Another plan's file is judged the same way: an existing line changed, one removed, one nobody recorded.
  sed -i.bak 's/^- done one$/- done 1/' docs/register.md && rm -f docs/register.md.bak
  run "$VBW" plan done P1.2
  [ "$status" -ne 0 ] && [[ "$output" == *"docs/register.md"* && "$output" == *"done one"* ]] || { echo "a changed line was accepted: $output"; false; }
  sed -i.bak 's/^- done 1$/- done one/' docs/register.md && rm -f docs/register.md.bak
  "$VBW" commit P1.2 "docs(register): add b1" > /dev/null
  printf '%s\n' '- stray' >> docs/register.md
  run "$VBW" plan done P1.2
  [ "$status" -ne 0 ] && [[ "$output" == *"docs/register.md"* && "$output" == *"- stray"* ]] || { echo "an unrecorded line was accepted: $output"; false; }
  sed -i.bak '/^- stray$/d' docs/register.md && rm -f docs/register.md.bak
  sed -i.bak '/^- open one$/d' docs/register.md && rm -f docs/register.md.bak
  run "$VBW" plan done P1.2
  [ "$status" -ne 0 ] && [[ "$output" == *"docs/register.md"* && "$output" == *"open one"* ]] || { echo "a removed line was accepted: $output"; false; }
}

@test "R323 commit: vbw plan reset takes the plan's uncommitted lines out of the file and its kept list, other plans' lines stay; the kept list outlives the run's end" {
  building P1.1 P1.2
  add P1.1 docs/register.md '- a1'
  add P1.2 docs/register.md --under '## Open' '- b1'
  # An interrupted session: the run ends, the plans go back to planned, and build again later.
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null
  VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
  building P1.1 P1.2
  "$VBW" commit P1.1 "docs(register): add a1" > /dev/null
  [ "$(commit_diff docs/register.md)" = '+- a1' ] || { echo "P1.2's line was not kept apart after the run ended"; commit_diff docs/register.md; false; }
  add P1.1 docs/register.md '- a2'
  run "$VBW" plan reset P1.1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  ! grep -qxF -- '- a2' docs/register.md || { echo "the reset left P1.1's uncommitted line"; cat docs/register.md; false; }
  grep -qxF -- '- a1' docs/register.md && grep -qxF -- '- b1' docs/register.md || { cat docs/register.md; false; }
  building P1.1
  printf 'a changed\n' > src/a.txt
  "$VBW" commit P1.1 "feat(a): change a" > /dev/null
  [ -z "$(git show --format= --name-only HEAD -- docs/register.md)" ] || { echo "the reset plan still committed lines to the register"; false; }
  "$VBW" commit P1.2 "docs(register): add b1" > /dev/null
  git diff --quiet HEAD -- docs/register.md || { git diff HEAD -- docs/register.md; false; }
}

# A Dev's tool call during the build run, from the project folder.
hook_call() {
  jq -nc --arg d "$PROJECT" --arg t "$1" --arg i "$2" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: $t, agent_id: "a1", agent_type: "vbw:dev", tool_input: ($i | fromjson)}' \
    | vbw_hook PreToolUse "$1"
}
refused_for_add() {
  local why
  why=$(printf '%s' "$1" | jq -r 'select(.hookSpecificOutput.permissionDecision == "deny") | .hookSpecificOutput.permissionDecisionReason' 2> /dev/null)
  [[ "$why" == *"docs/register.md"* && "$why" == *"add-only"* && "$why" == *"vbw add"* ]] || { echo "$2 was not refused naming the add-only file and vbw add: $1"; return 1; }
}

@test "R323 guard: a build run's lease carries its plans' add-only files, and a builder's direct write to one (Write, Edit, any shell writer, an append) is refused naming vbw add" {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null
  jq -e '.lease.adds == ["docs/register.md"] and (.lease.files | index("docs/register.md") | not)' .vbw/record.json || { jq -c .lease .vbw/record.json; false; }
  refused_for_add "$(hook_call Write "$(jq -nc --arg p "$PROJECT/docs/register.md" '{file_path: $p, content: "x"}')")" "Write"
  refused_for_add "$(hook_call Edit "$(jq -nc --arg p "$PROJECT/docs/register.md" '{file_path: $p, old_string: "one", new_string: "two"}')")" "Edit"
  local c
  for c in "printf '%s\n' '- a1' >> docs/register.md" "printf x > docs/register.md" "sed -i.bak s/one/two/ docs/register.md" "printf x | tee -a docs/register.md" "cat >> docs/register.md <<EOF
- a1
EOF"; do
    refused_for_add "$(hook_call Bash "$(jq -nc --arg c "$c" '{command: $c}')")" "$c"
  done
  [ -z "$(hook_call Bash "$(jq -nc '{command: "printf %s\\\\n \"- a1\" | vbw add P1.1 docs/register.md"}')")" ] || { echo "vbw add itself was refused"; false; }
}

@test "R323 scope: the scope check counts a plan's own added lines in an add-only file as inside the plan, and a change of an existing line there as outside" {
  building P1.1
  add P1.1 docs/register.md '- a1'
  "$VBW" commit P1.1 "docs(register): add a1" > /dev/null
  "$VBW" prove > /dev/null 2>&1 || true
  jq -e '(.evidence.scope // []) | length == 0' .vbw/record.json || { jq -c .evidence.scope .vbw/record.json; false; }
  sed -i.bak 's/^- done one$/- done 1/' docs/register.md && rm -f docs/register.md.bak
  git commit -q -m "docs(register): rename" -m "VBW-Plan: P1.1" -- docs/register.md
  "$VBW" prove > /dev/null 2>&1 || true
  jq -e '(.evidence.scope // []) | tostring | contains("docs/register.md")' .vbw/record.json || { jq -c .evidence.scope .vbw/record.json; false; }
}

@test "R323 fix: a fix round changes an add-only file whole, as an ordinary file of the fix: its lease lists it among the files, a Dev may write it, and vbw commit commits the whole file" {
  edit '.fixes = [{id: "F1", req: "R1", attempts: 0, status: "open", note: "the register is wrong"}]'
  VBW_SESSION_ID=s1 "$VBW" run start fix F1 > /dev/null
  jq -e '(.lease.files | index("docs/register.md")) != null and (.lease | has("adds") | not)' .vbw/record.json || { jq -c .lease .vbw/record.json; false; }
  [ -z "$(hook_call Write "$(jq -nc --arg p "$PROJECT/docs/register.md" '{file_path: $p, content: "x"}')")" ] || { echo "the fix's Dev may not write the add-only file"; false; }
  sed -i.bak 's/^- open one$/- open 1/' docs/register.md && rm -f docs/register.md.bak
  run "$VBW" commit P1.1 "fix(register): correct an item"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  git diff --quiet HEAD -- docs/register.md || { echo "the fix did not commit the whole file"; git diff HEAD -- docs/register.md; false; }
  [ "$(commit_diff docs/register.md)" = '-- open one
+- open 1' ] || { commit_diff docs/register.md; false; }
}

@test "R323 fix: vbw fix done refuses an uncommitted edit of an add-only file, which cmd_fix_files lists among the fix's files" {
  edit '.fixes = [{id: "F1", req: "R1", attempts: 0, status: "open", note: "the register is wrong"}]'
  run vbw_kernel '. "$VBW_LIB/cmd-fix.sh"; cmd_fix_files "$(cat .vbw/record.json)" F1 | tr "\0" " "'
  [[ "$output" == *"docs/register.md"* ]] || { echo "files: $output"; false; }
  sed -i.bak 's/^- open one$/- open 1/' docs/register.md && rm -f docs/register.md.bak
  run "$VBW" fix done F1
  [ "$status" -ne 0 ]
  [[ "$output" == *docs/register.md* ]] || { echo "$output"; false; }
}

@test "R323 fix: two open fixes whose requirements' plans share only an add-only file form one group in vbw next, as the lease lists that file for both" {
  printf -- "- R2 [auto] The register lists every fix\n" >> .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq -nc '{plans: [{id: "P1.2", phase: "P1", title: "B", reqs: ["R2"], files: ["src/b.txt"], adds: ["docs/register.md"], after: [], tasks: ["b"]}], checks: [{id: "C2", req: "R2", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]}], rules: [{req: "R2", text: "the register lists every fix", check: "C2"}]}' | "$VBW" apply --patch > /dev/null
  "$VBW" approve > /dev/null
  edit '(.plans[].status) = "done"'
  "$VBW" prove > /dev/null 2>&1 || true
  edit '.fixes = [{id: "F1", req: "R1", attempts: 0, status: "open", note: "a"}, {id: "F2", req: "R2", attempts: 0, status: "open", note: "b"}]'
  run "$VBW" next --json < /dev/null
  echo "$output" | jq -e '.action == "fix" and .detail.groups == [["F1", "F2"]]' > /dev/null || { echo "$output" | cut -c1-600; false; }
}

# R345 (T326): the files a plan may touch, its files and its adds, have one definition in the
# kernel; vbw fix's files and checks and the fix lease give the same answer for a plan with no
# adds, with empty adds and with adds that overlap its files: each file once.
@test "R345 shapes: vbw fix's files and checks and the fix lease name each file of the requirement's plans and their adds once, for no adds, empty adds and adds overlapping the plan's files" {
  jq '(.plans[] | select(.id == "P1.1")).adds = ["docs/register.md", "src/a.txt"]
    | (.plans[] | select(.id == "P1.2")).adds = []
    | (.plans[] | select(.id == "P1.3")) |= del(.adds)
    | (.plans[]).status = "done"
    | .fixes = [{id: "F1", req: "R1", attempts: 0, status: "open", note: "a"}]' .vbw/record.json > "$TEST_ROOT/shapes.json"
  export SHAPES="$TEST_ROOT/shapes.json"
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  run vbw_kernel '. "$VBW_LIB/cmd-fix.sh"; cmd_fix_files "$(cat "$SHAPES")" F1 | tr "\0" " "; echo; cmd_fix_checks "$(cat "$SHAPES")" F1'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(printf '%s\n' "$output" | sed -n 1p)" = "docs/register.md src/a.txt src/b.txt src/c.txt " ] || { echo "files: $output"; false; }
  [ "$(printf '%s\n' "$output" | sed -n '2,$p')" = C1 ] || { echo "checks: $output"; false; }
  edit '.fixes = [{id: "F1", req: "R1", attempts: 0, status: "open", note: "a"}]'
  VBW_SESSION_ID=s1 "$VBW" run start fix F1 > /dev/null
  jq -e '.lease.files == ["docs/glue.md", "docs/register.md", "src/a.txt", "src/b.txt", "src/c.txt"]' .vbw/record.json || { jq -c .lease.files .vbw/record.json; false; }
  # The build lease keeps the add-only list alone (not the union of files and adds).
  VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
  edit '(.plans[] | select(.id == "P1.1")).status = "planned"'
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null
  jq -e '.lease.adds == ["docs/register.md"]' .vbw/record.json || { jq -c .lease .vbw/record.json; false; }
}

# R346 (T327): an empty heading is refused, never taken as "at the end of the file".
@test "R346 heading: vbw add --under \"\" is refused with 'the heading is empty' and a Next: line; the file is byte for byte unchanged and nothing is committed" {
  building P1.1
  local sum head
  sum=$(cksum < docs/register.md)
  head=$(git rev-parse HEAD)
  run add P1.1 docs/register.md --under '' 'x'
  [ "$status" -ne 0 ] || { echo "accepted: $output"; false; }
  [[ "$output" == *"the heading is empty"* ]] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -q '^Next: ' || { echo "no Next: line: $output"; false; }
  [ "$(cksum < docs/register.md)" = "$sum" ] || { echo "the file changed:"; cat docs/register.md; false; }
  [ "$(git rev-parse HEAD)" = "$head" ] || { echo "a commit was made"; false; }
  # the usage line names the rule
  run "$VBW" add P1.1
  [[ "$output" == *"HEADING is never empty"* ]] || { echo "usage does not name the rule: $output"; false; }
}

# R364 (T371): vbw apply --amend that adds an add-only file to its plan's files moves it there:
# off the plan's adds, off the lease's adds while the plan builds, out of its kept list, so its
# builder may change existing lines and vbw commit and vbw plan done judge it as a full file.
# While another building plan of the run adds to the file, the amend is refused, record unchanged.
AMEND_SESSION=0123456789abcdef-aaaa
# amend DOC: vbw apply --amend with DOC on stdin, as the main session; sets status and output.
amend() { run bash -c 'printf "%s" "$1" | VBW_SESSION_ID="$2" "$3" apply --amend' _ "$1" "$AMEND_SESSION" "$VBW"; }
approved() { "$VBW" show contract | head -n 1 | grep -qE '^contract [0-9a-f]{12} \(approved\)$'; }
allowed() { [ -z "$1" ] || { echo "$2 was refused after the amend: $1"; return 1; }; }
denied() { printf '%s' "$1" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' > /dev/null 2>&1 || { echo "$2 was not refused: $1"; return 1; }; }
# glue_writes CHECK: CHECK (denied or allowed) holds for P1.3's builder's Edit, Write and sed -i of docs/glue.md.
glue_writes() {
  "$1" "$(hook_call Edit "$(jq -nc --arg p "$PROJECT/docs/glue.md" '{file_path: $p, old_string: "first", new_string: "first changed"}')")" Edit || return 1
  "$1" "$(hook_call Write "$(jq -nc --arg p "$PROJECT/docs/glue.md" '{file_path: $p, content: "x\n"}')")" Write || return 1
  "$1" "$(hook_call Bash "$(jq -nc '{command: "sed -i.bak s/first/first-changed/ docs/glue.md"}')")" "sed -i"
}

@test "R364 amend: during a build run the amend moves P1.3's add-only file to its files: record, lease, kept list and guard follow, the run stays open and the contract approved; its pre-amend line reaches HEAD once with the edited line in its next commit, and plan done accepts the file whole" {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.3 > /dev/null
  add P1.3 docs/glue.md 'added' > /dev/null
  glue_writes denied
  local run_id
  run_id=$(jq -r .lease.run .vbw/record.json)
  amend '{"plans": [{"id": "P1.3", "files": ["src/c.txt", "docs/glue.md"]}]}'
  [ "$status" -eq 0 ] || { echo "$status: $output"; false; }
  [ "$output" = "amended P1.3: file docs/glue.md moved from adds to files" ] || { echo "$output"; false; }
  jq -e '(.plans[] | select(.id == "P1.3")) | .files == ["src/c.txt", "docs/glue.md"] and (has("adds") | not) and .status == "building"
    and (.amendments[-1] | .what == "file docs/glue.md moved from adds to files" and .session == "01234567" and (.at | test("^[0-9]{4}-")))' .vbw/record.json \
    || { jq -c '.plans[] | select(.id == "P1.3")' .vbw/record.json; false; }
  jq -e --arg r "$run_id" '.lease.run == $r and .lease.kind == "build" and (.lease | has("adds") | not) and (.lease.files | index("docs/glue.md")) != null' .vbw/record.json \
    || { jq -c .lease .vbw/record.json; false; }
  approved || { "$VBW" show contract | head -n 1; false; }
  [ ! -f .vbw/runtime/adds/P1.3.json ] || jq -e 'all(.adds[]; .file != "docs/glue.md")' .vbw/runtime/adds/P1.3.json > /dev/null \
    || { echo "the kept list still holds the moved file"; cat .vbw/runtime/adds/P1.3.json; false; }
  glue_writes allowed
  sed -i.bak 's/^first$/first changed/' docs/glue.md && rm -f docs/glue.md.bak
  run "$VBW" commit --task 1 P1.3 "docs(glue): change the first line" docs/glue.md
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  git diff --quiet HEAD -- docs/glue.md || { echo "the commit did not take the whole file"; git diff HEAD -- docs/glue.md; false; }
  [ "$(head_of docs/glue.md | grep -cx added)" = 1 ] && head_of docs/glue.md | grep -qx 'first changed' || { head_of docs/glue.md; false; }
  printf 'c changed\n' > src/c.txt
  "$VBW" commit P1.3 "feat(c): change c" > /dev/null
  run "$VBW" plan "done" P1.3
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "R364 amend: while another building plan of the run adds to the file, the amend is refused in one line naming that plan and the way out (a run of its own), no amended line, the record byte for byte unchanged" {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 P1.2 > /dev/null
  add P1.1 docs/register.md '- a1' > /dev/null
  cp .vbw/record.json "$TEST_ROOT/before.json"
  amend '{"plans": [{"id": "P1.1", "files": ["src/a.txt", "docs/register.md"]}]}'
  [ "$status" -ne 0 ] || { echo "accepted: $output"; false; }
  [[ "${lines[0]}" == *"P1.2"* && "${lines[0]}" == *"docs/register.md"* ]] || { echo "the first line does not name P1.2 and the file: $output"; false; }
  [[ "$output" == *"run of its own"* ]] || { echo "the way out is not named: $output"; false; }
  [[ "$output" != *"amended"* ]] || { echo "said amended: $output"; false; }
  cmp -s .vbw/record.json "$TEST_ROOT/before.json" || { echo "a refused amend changed the record"; diff <(jq -S . "$TEST_ROOT/before.json") <(jq -S . .vbw/record.json); false; }
  approved
}

@test "R364 amend: with the plan not building the amend is accepted though another plan adds to the file; vbw next and vbw run start build then keep the two apart, naming the file, and a later vbw apply --patch of another plan is not refused" {
  run "$VBW" next --json < /dev/null
  printf '%s' "$output" | jq -e '.action == "build" and (.detail.plans | index("P1.1")) and (.detail.plans | index("P1.2"))' > /dev/null || { echo "$output" | cut -c1-400; false; }
  amend '{"plans": [{"id": "P1.1", "files": ["src/a.txt", "docs/register.md"]}]}'
  [ "$status" -eq 0 ] && [ "$output" = "amended P1.1: file docs/register.md moved from adds to files" ] || { echo "$status: $output"; false; }
  jq -e '(.plans[] | select(.id == "P1.1")) | .files == ["src/a.txt", "docs/register.md"] and (has("adds") | not)' .vbw/record.json
  run "$VBW" next --json < /dev/null
  printf '%s' "$output" | jq -e '.action == "build" and ((.detail.plans | index("P1.1")) != null) != ((.detail.plans | index("P1.2")) != null)' > /dev/null || { echo "$output" | cut -c1-400; false; }
  run env VBW_SESSION_ID=s1 "$VBW" run start build P1.1 P1.2
  [ "$status" -ne 0 ] && [[ "$output" == *"docs/register.md"* ]] || { echo "$status: $output"; false; }
  run "$VBW" apply --patch <<< '{"plans": [{"id": "P1.3", "phase": "P1", "title": "C", "reqs": ["R1"], "files": ["src/c.txt"], "adds": ["docs/glue.md"], "after": [], "tasks": ["c", "c2"]}]}'
  [ "$status" -eq 0 ] || { echo "a later patch was refused: $output"; false; }
}

@test "R364 amend: with the plan not building while an open run builds another plan that adds to the file, the amend is accepted: the refusal is only for the plan building in that run" {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.2 > /dev/null
  add P1.2 docs/register.md '- b1' > /dev/null
  amend '{"plans": [{"id": "P1.1", "files": ["src/a.txt", "docs/register.md"]}]}'
  [ "$status" -eq 0 ] && [ "$output" = "amended P1.1: file docs/register.md moved from adds to files" ] || { echo "$status: $output"; false; }
  jq -e '(.plans[] | select(.id == "P1.1")) | .files == ["src/a.txt", "docs/register.md"] and (has("adds") | not)' .vbw/record.json
  jq -e '(.plans[] | select(.id == "P1.2")) | .adds == ["docs/register.md"]' .vbw/record.json
}

@test "R364 amend: naming the file again once it is among the plan's files answers nothing to amend and changes nothing; vbw next and vbw show contract --changes list the move" {
  amend '{"plans": [{"id": "P1.1", "files": ["src/a.txt", "docs/register.md"]}]}'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  cp .vbw/record.json "$TEST_ROOT/before.json"
  amend '{"plans": [{"id": "P1.1", "files": ["src/a.txt", "docs/register.md"]}]}'
  [ "$status" -eq 0 ] && [[ "$output" == "nothing to amend"* ]] || { echo "$status: $output"; false; }
  cmp -s .vbw/record.json "$TEST_ROOT/before.json" || { echo "nothing to amend changed the record"; false; }
  run "$VBW" show contract --changes
  [[ "$output" == *"amendments since the last approval:"* && "$output" == *"P1.1"*"file docs/register.md moved from adds to files"* ]] || { echo "$output"; false; }
  run "$VBW" next --json < /dev/null
  printf '%s' "$output" | jq -e 'any(.amendments[]?; .id == "P1.1" and .what == "file docs/register.md moved from adds to files")' > /dev/null || { echo "$output" | cut -c1-600; false; }
}

@test "R364 reset: after the amend vbw plan reset leaves the moved file as it leaves any other file of the plan: no line added before the amend is taken out or replayed" {
  building P1.3
  add P1.3 docs/glue.md 'added' > /dev/null
  amend '{"plans": [{"id": "P1.3", "files": ["src/c.txt", "docs/glue.md"]}]}'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  sed -i.bak 's/^first$/first changed/' docs/glue.md && rm -f docs/glue.md.bak
  cp docs/glue.md "$TEST_ROOT/glue.md"
  run "$VBW" plan reset P1.3
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  cmp -s docs/glue.md "$TEST_ROOT/glue.md" || { echo "the reset changed the moved file"; diff "$TEST_ROOT/glue.md" docs/glue.md; false; }
}

# R365 (T368): the guard's refusal of a direct write to an add-only file still names vbw add for
# appending, and its Next: line also gives the way out when an existing line must change: a
# DEVN-04 block naming the file, so the main session moves it to the plan's files with
# vbw apply --amend. The answer stays a deny.
@test "R365 guard: a builder's direct write to an add-only file (Write, Edit, MultiEdit, a shell writer, a >> append) is denied with a Next: line naming vbw add and, for a line that must change, a DEVN-04 block so the main session moves the file with vbw apply --amend" {
  VBW_SESSION_ID=s1 "$VBW" run start build P1.1 > /dev/null
  local out call next
  for call in "Write|$(jq -nc --arg p "$PROJECT/docs/register.md" '{file_path: $p, content: "x"}')" \
              "Edit|$(jq -nc --arg p "$PROJECT/docs/register.md" '{file_path: $p, old_string: "one", new_string: "two"}')" \
              "MultiEdit|$(jq -nc --arg p "$PROJECT/docs/register.md" '{file_path: $p, edits: [{old_string: "one", new_string: "two"}]}')" \
              "Bash|$(jq -nc '{command: "sed -i.bak s/one/two/ docs/register.md"}')" \
              "Bash|$(jq -nc '{command: "printf %s\\\\n x >> docs/register.md"}')"; do
    out=$(hook_call "${call%%|*}" "${call#*|}")
    printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' > /dev/null || { echo "not denied: $call -> $out"; false; }
    next=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason' | grep '^Next: ' || true)
    [[ "$next" == *"vbw add"* && "$next" == *"DEVN-04"* && "$next" == *"docs/register.md"* && "$next" == *"vbw apply --amend"* ]] \
      || { echo "the Next: line of $call does not give vbw add and the DEVN-04 way out through vbw apply --amend: $next"; false; }
  done
}
