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
