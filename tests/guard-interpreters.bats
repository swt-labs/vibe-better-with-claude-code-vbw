#!/usr/bin/env bats
# R76 (docs/guards.md): a Dev's command that writes a file outside its plan
# through a program (Python, Node, Perl, Ruby or similar) is refused exactly
# like a shell write outside its plan; the same program writing a file inside
# its plan is allowed, and programs that only read stay allowed. R219 (F323):
# a program whose file-writing call names its target through a variable, an
# expression or another call is refused under a run lease, since the guard
# cannot read where it writes; a program that writes nothing still passes, and
# the words of the user docs and the Dev brief state the rule. L1: the real
# guard hook on a run lease.

load helper

setup() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p src
  jq '.lease = {run: "build-1", kind: "build", session: "sessA", started_at: (now | todate), files: ["src/pay.js", "src/pay.py"]}' \
    .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
}

teardown() { vbw_teardown; }

# dev_shell COMMAND: a Bash call from a build agent of the owning session.
dev_shell() {
  jq -nc --arg c "$1" --arg d "$PROJECT" \
    '{hook_event_name: "PreToolUse", tool_name: "Bash", cwd: $d, session_id: "sessA", agent_id: "x1", agent_type: "workflow-subagent", tool_input: {command: $c}}' \
    | vbw_hook PreToolUse Bash
}

denied() { [ "$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision // "allow"')" = deny ]; }

# The reason a plain shell write to src/other.txt gets.
shell_reason() {
  run dev_shell "echo x > src/other.txt"
  denied
  printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason'
}

@test "R76: Python writing a file outside the plan is refused" {
  run dev_shell "python3 -c \"open('src/other.py', 'w').write('x')\""
  denied
  [[ "$output" == *"src/other.py"* ]]
  [[ "$output" == *"outside this run's files"* ]]
  run dev_shell "python -c \"from pathlib import Path; Path('src/other.py').write_text('x')\""
  denied
  run dev_shell "python3 -c \"import os; os.remove('src/other.py')\""
  denied
}

@test "R76: a Python script read from standard input is judged too" {
  run dev_shell $'python3 - <<\'EOF\'\nwith open("src/other.py", "w") as f:\n    f.write("x")\nEOF'
  denied
  [[ "$output" == *"src/other.py"* ]]
}

@test "R76: Node, Perl and Ruby writing a file outside the plan are refused" {
  run dev_shell "node -e \"require('fs').writeFileSync('src/other.js', 'x')\""
  denied
  run dev_shell "node -e \"require('fs').appendFileSync('src/other.js', 'x')\""
  denied
  run dev_shell "perl -e 'open(F, \">src/other.pl\"); print F \"x\"; close F'"
  denied
  run dev_shell "perl -pi -e 's/a/b/' src/other.js"
  denied
  run dev_shell "ruby -e \"File.write('src/other.rb', 'x')\""
  denied
}

@test "R76: the refusal is the one a shell write outside the plan gets, for the same path" {
  local want got
  want=$(shell_reason)
  run dev_shell "python3 -c \"open('src/other.txt', 'w').write('x')\""
  denied
  got=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason')
  [ "$got" = "$want" ]
}

@test "R76: the same programs writing a file inside the plan are allowed" {
  run dev_shell "python3 -c \"open('src/pay.py', 'w').write('x')\""
  [ -z "$output" ] || { echo "$output"; false; }
  run dev_shell "node -e \"require('fs').writeFileSync('src/pay.js', 'x')\""
  [ -z "$output" ] || { echo "$output"; false; }
  run dev_shell "perl -pi -e 's/a/b/' src/pay.js"
  [ -z "$output" ] || { echo "$output"; false; }
  run dev_shell "ruby -e \"File.write('src/pay.js', 'x')\""
  [ -z "$output" ] || { echo "$output"; false; }
  run dev_shell $'python3 - <<\'EOF\'\nopen("src/pay.py", "w").write("x")\nEOF'
  [ -z "$output" ] || { echo "$output"; false; }
}

@test "R76: programs that only read, or that run tests, are allowed" {
  local c
  for c in "python3 -c \"print(open('src/other.py').read())\"" \
           "node -e \"console.log(require('fs').readFileSync('src/other.js', 'utf8'))\"" \
           "python3 -m pytest tests" "node --test" "perl -e 'print 1'" "ruby -e 'puts 1'" \
           "python3 -c \"print(1)\" | tee /dev/null"; do
    run dev_shell "$c"
    [ -z "$output" ] || { echo "refused: $c -> $output"; false; }
  done
}

@test "R76: outside a run, programs are not judged at all" {
  jq '.lease = null' .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
  run dev_shell "python3 -c \"open('src/other.py', 'w').write('x')\""
  [ -z "$output" ]
}

# R219 (F323): a write whose target the guard cannot read (a variable, an
# expression, another call) is refused under a run lease, naming the call as
# written and the fix; the R76 judgment of literal paths stays as it is.

# reason: the guard's whole reason for the last call.
reason() { printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason'; }
# unreadable CMD: the last call (CMD) got the unreadable-target refusal.
unreadable() {
  denied || { echo "not refused: $1 -> $output"; return 1; }
  [[ "$(reason)" == *"writes a file the guard cannot name"* ]] || { echo "not the unreadable-target refusal: $1 -> $output"; return 1; }
}
# allowed CMD: a build agent's CMD passes the guard.
allowed() {
  run dev_shell "$1"
  [ -z "$output" ] || { echo "refused: $1 -> $output"; return 1; }
}
# lease KIND FILES_JSON: the record's lease is a KIND run of sessA writing FILES_JSON (null: any project file).
lease() {
  jq --arg k "$1" --argjson f "$2" '.lease = {run: ($k + "-1"), kind: $k, session: "sessA", started_at: (now | todate), files: $f}' \
    .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
}

@test "R219: a program naming its write target through a variable, an expression or another call is refused on a build lease whose files do not hold the file" {
  local c
  # The F323 shape: a Python heredoc computes the path and opens it for writing.
  c=$'python3 - <<\'EOF\'\nimport os\np = os.path.join("tests", "x.bats")\nwith open(p, "w") as f:\n    f.write("x")\nEOF'
  run dev_shell "$c"
  unreadable "$c"
  for c in "python3 -c \"open(path, 'w').write('x')\"" \
           "python3 -c \"p = 'src/other.py'; open(p, 'w').write('x')\"" \
           "python3 -c \"open(f\\\"{d}/x\\\", 'w').write('x')\"" \
           "python3 -c \"open('src/pay.py', m).write('x')\"" \
           "python3 -c \"from pathlib import Path; Path(d, 'x').write_text('x')\"" \
           "python3 -c \"(root / 'x').write_text('x')\"" \
           "python3 -c \"import shutil; shutil.copy('a', dst)\"" \
           "python3 -c \"import os; os.makedirs(d)\"" \
           "node -e \"fs.writeFileSync(path.join(d, 'x'), 'y')\"" \
           "node -e \"fs.writeFileSync(\\\`\\\${d}/x\\\`, 'y')\"" \
           "ruby -e 'File.write(p, \"x\")'" \
           "perl -e 'open(F, \">\", \$p); print F \"x\"'" \
           "php -r 'file_put_contents(\$p, \"x\");'" \
           "python3 -c \"import pathlib; pathlib.Path(p).write_text(1)\"" \
           "python3 -c \"import pathlib; pathlib.Path(d, 'x').unlink()\"" \
           "node -e \"require('fs').writeFileSync(p, 'x')\"" \
           "node -e \"const {writeFileSync} = require('fs'); writeFileSync(p, 'x')\"" \
           "node -e \"w.writeFile(p, 'x')\"" \
           "ruby -e 'File.write p, \"x\"'" \
           "ruby -e 'File.delete p'" \
           "ruby -e 'FileUtils.rm_rf d'" \
           "perl -e 'open FH, \">\", \$p'"; do
    run dev_shell "$c"
    unreadable "$c"
  done
}

@test "R219: the reason names the call as written and ends with its own Next line; the user sees the call text first" {
  local c first next
  c=$'python3 - <<\'EOF\'\np = "tests/x.bats"\nwith open(p, "w") as f:\n    f.write("x")\nEOF'
  run dev_shell "$c"
  denied
  first='open(p, "w") writes a file the guard cannot name: the program gives its target through a variable, an expression or another call, so the guard cannot read where it writes'
  next='Next: name the file as a literal path in the program, or write it with the Edit tool (Write for a new file)'
  [ "$(reason)" = "VBW guard: $first"$'\n'"$next" ] || { echo "the reason is not the pinned words:"; reason; false; }
  [ "$(printf '%s' "$output" | jq -r '.systemMessage')" = "VBW guard blocked this call: $first" ] || { echo "$output"; false; }
}

@test "R219: both inline forms of every interpreter the guard reads are judged, under build, fix, qa, map and plan leases; outside a run programs are not judged" {
  local c kind
  for c in "python3 -c \"open(p, 'w')\"" "python -c \"open(p, 'w')\"" "node -e \"fs.writeFileSync(p, 'x')\"" \
           "perl -e 'unlink(\$p)'" "ruby -e 'File.write(p, \"x\")'" "php -r 'file_put_contents(\$p, \"x\");'" \
           "lua -e 'os.remove(p)'" "deno eval \"import fs from 'node:fs'; fs.writeFileSync(p, 'x')\"" "bun -e \"fs.writeFileSync(p, 'x')\"" \
           $'python3 - <<\'EOF\'\nopen(p, "w").write("x")\nEOF' \
           $'node <<\'EOF\'\nconst fs = require("fs");\nfs.writeFileSync(p, "x");\nEOF'; do
    run dev_shell "$c"
    unreadable "$c"
  done
  c=$'python3 - <<\'EOF\'\nopen(p, "w").write("x")\nEOF'
  for kind in fix qa map plan; do
    case $kind in fix) lease fix '["src/pay.py"]' ;; plan) lease plan null ;; *) lease "$kind" '[]' ;; esac
    run dev_shell "$c"
    unreadable "$kind lease: $c"
  done
  jq '.lease = null' .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
  allowed "$c"
}

@test "R219: the R76 order is kept: a literal path outside the plan gets the R76 refusal naming the path, and an unreadable target is refused even when the lease allows any project file" {
  local c
  c="python3 -c \"open('src/other.py', 'w').write('x'); open(p, 'w').write('x')\""
  run dev_shell "$c"
  denied
  [[ "$(reason)" == *"src/other.py"*"outside this run's files"* ]] || { echo "not the R76 refusal of the literal path: $(reason)"; false; }
  [[ "$(reason)" != *"cannot name"* ]] || { echo "the unreadable target was judged before the literal path: $(reason)"; false; }
  lease build null
  allowed "python3 -c \"open('docs/notes.md', 'w').write('x')\""
  c="python3 -c \"open(p, 'w').write('x')\""
  run dev_shell "$c"
  unreadable "lease.files null: $c"
}

@test "R219: a program that writes nothing, a heredoc fed to a non-interpreter, a script file run by name and a string method on a bare variable pass" {
  local c
  mkdir -p tools
  printf 'print(1)\n' > tools/x.py
  for c in "python3 -c \"print(p)\"" \
           "python3 -c \"import json; d = json.load(open(p))\"" \
           "python3 -c \"open(p)\"" "python3 -c \"open(p, 'r')\"" "python3 -c \"open(p, 'rb')\"" \
           "node -e \"console.log(fs.readFileSync(p, 'utf8'))\"" \
           "python3 -c \"from pathlib import Path; print(Path(p).read_text())\"" \
           $'cat <<\'EOF\'\nopen(p, "w").write("x")\nfs.writeFileSync(p, "x")\nEOF' \
           $'tee <<\'EOF\'\nopen(p, "w").write("x")\nEOF' \
           "python3 tools/x.py tests/x.bats" \
           "python3 -c \"s = 'a'; t = s.replace('a', 'b'); u = s.rename(x, y)\""; do
    allowed "$c"
  done
}

@test "R219: the guard's header states the unreadable-target rule beside the heredoc-as-data rule, and the hook benchmark's program command holds a literal path and a path held in a variable" {
  local head prog
  head=$(sed -n '1,/^include/p' "$PLUGIN_ROOT/hooks/guard-bash.jq" | grep '^#')
  printf '%s\n' "$head" | grep -q 'D281' || { echo "the header no longer names the heredoc-as-data rule (D281)"; false; }
  printf '%s\n' "$head" | grep -qi 'variable' || { echo "the header does not state the rule on a write target held in a variable"; false; }
  printf '%s\n' "$head" | grep -qi 'literal' || { echo "the header does not say a literal path is what the guard reads"; false; }
  prog=$(awk '/A build agent running Python/ { p = 1 } p { print } /interp\.json/ { exit }' "$REPO_ROOT/tools/bench-hooks.sh")
  printf '%s\n' "$prog" | grep -Fq 'open(\"src/pay.py\", \"w\")' || { echo "the benchmark's program no longer writes a literal path"; false; }
  printf '%s\n' "$prog" | grep -Eq 'open\([A-Za-z_][A-Za-z0-9_]*, ' || { echo "the benchmark's program has no write through a variable"; false; }
}

# paragraph FILE TEXT: the paragraph of docs/FILE (lines up to a blank one) holding TEXT, as one line.
paragraph() {
  awk -v t="$2" 'BEGIN { RS = "" } index($0, t) { gsub(/\n/, " "); print; exit }' "$REPO_ROOT/docs/$1"
}

@test "R219 words: docs/guards.md states the rule, docs/workflows.md's refusal table carries the Guards row with the guard's Next text, and the Dev brief says a program names its file as a literal path" {
  local p row line
  p=$(paragraph guards.md 'Programs that write files')
  [ -n "$p" ] || { echo "docs/guards.md: no paragraph 'Programs that write files'"; false; }
  [[ "$p" != *"stays a guard rail"* ]] || { echo "docs/guards.md still leaves a path held in a variable to the guard rail"; false; }
  printf '%s\n' "$p" | grep -q 'cannot read' || { echo "docs/guards.md does not say the guard cannot read such a target"; false; }
  printf '%s\n' "$p" | grep -Eq 'refuse[sd]' || { echo "docs/guards.md does not say the write is refused"; false; }
  printf '%s\n' "$p" | grep -q 'writes nothing' || { echo "docs/guards.md does not say a program that writes nothing passes"; false; }
  printf '%s\n' "$p" | grep -q 'by name' || { echo "docs/guards.md does not say a script file run by name is not read"; false; }
  row=$(awk '/^### Every refusal and its next step/ { p = 1; next } p && /^### / { exit } p && /^\| Guards/ { print }' "$REPO_ROOT/docs/workflows.md" \
    | grep -F 'cannot name' | sed -e 's/^| .* | //' -e 's/ |$//')
  [ -n "$row" ] || { echo "docs/workflows.md: no Guards row for a program writing a file the guard cannot name"; false; }
  [ "$row" = 'name the file as a literal path in the program, or write it with the Edit tool (Write for a new file)' ] || { echo "the row's Next text is not the guard's: $row"; false; }
  line=$(grep -F 'Write only inside the project' "$PLUGIN_ROOT/agents/dev.md")
  [ -n "$line" ] || { echo "plugin/agents/dev.md: no 'Write only inside the project' line"; false; }
  printf '%s\n' "$line" | grep -q 'Edit' || { echo "the Dev brief's writing rule does not name the Edit tool"; false; }
  printf '%s\n' "$line" | grep -q 'literal path' || { echo "the Dev brief's writing rule does not say a program names its file as a literal path"; false; }
  printf '%s\n' "$line" | grep -Eq 'cannot (read|name)' || { echo "the Dev brief's writing rule does not give the reason (the guard cannot read the target)"; false; }
}

# R354 (T341, T349): the guard never takes prose for a file write. Words inside a script's
# strings or comments (a Python string over several lines, a # comment, a JavaScript string,
# template, // or /* */ comment), such as 'open questions 2 and 3 ... (D239)' or 'a position
# open and no bill for it', are not an open() call, so a script that only holds such text runs;
# a real write the guard cannot name, in the code beside such text, is still refused (R219).

# scratch_script NAME TEXT: the script .vbw/runtime/scratch/r354/NAME holding TEXT.
scratch_script() {
  mkdir -p .vbw/runtime/scratch/r354
  printf '%s\n' "$2" > ".vbw/runtime/scratch/r354/$1"
}

@test "R354 prose: a Python script whose string or # comment holds 'open questions 2 and 3 ... (D239)' runs during a plan run" {
  lease plan null
  scratch_script story.py $'text = """\nopen questions 2 and 3 are marked decided, and Amendment 9 makes the rest final (D239)\n"""\nprint(text)'
  allowed "python3 .vbw/runtime/scratch/r354/story.py"
  scratch_script note.py $'x = 1  # open questions 2 and 3 are marked decided, and Amendment 9 makes the rest final (D239)\nprint(x)'
  allowed "python3 .vbw/runtime/scratch/r354/note.py"
  allowed "python3 -c \"print('open questions 2 and 3 are marked decided, and Amendment 9 makes the rest final (D239)')\""
}

@test "R354 prose: 'a position open and no bill for it' in a Python string and in a JavaScript string, template, // comment and /* */ comment runs" {
  lease plan null
  scratch_script ledger.py $'note = """the fund keeps a position open and no bill for it,\nso the ledger stays open, as agreed"""\nprint(note)'
  allowed "python3 .vbw/runtime/scratch/r354/ledger.py"
  scratch_script string.js $'const s = "a position open and no bill for it, so it stays";\nconsole.log(s);'
  allowed "node .vbw/runtime/scratch/r354/string.js"
  scratch_script template.js $'const s = `a position open and no bill for it,\nso it stays open, as agreed`;\nconsole.log(s);'
  allowed "node .vbw/runtime/scratch/r354/template.js"
  scratch_script line.js $'// a position open and no bill for it, so it stays\nconsole.log(1);'
  allowed "node .vbw/runtime/scratch/r354/line.js"
  scratch_script block.js $'/* a position open and no bill for it,\n   so it stays open, as agreed */\nconsole.log(1);'
  allowed "node .vbw/runtime/scratch/r354/block.js"
}

@test "R354 code: a write the guard cannot name in the code beside such prose is still refused, naming the call as written" {
  lease plan null
  scratch_script both.py $'text = """\nopen questions 2 and 3 are marked decided, and Amendment 9 (D239)\n"""\n# a position open and no bill for it, so it stays\nwith open(out, "w") as f:\n    f.write(text)'
  run dev_shell "python3 .vbw/runtime/scratch/r354/both.py"
  unreadable "both.py"
  [[ "$(reason)" == *'open(out, "w") writes a file the guard cannot name'* ]] || { echo "the refusal does not name the real call: $(reason)"; false; }
  scratch_script both.js $'/* open questions 2 and 3, and Amendment 9 (D239) */\nconst s = "a position open and no bill for it, so it stays";\nfs.writeFileSync(name, s);'
  run dev_shell "node .vbw/runtime/scratch/r354/both.js"
  unreadable "both.js"
  [[ "$(reason)" == *"fs.writeFileSync(name, s) writes a file the guard cannot name"* ]] || { echo "the refusal does not name the real call: $(reason)"; false; }
}

@test "R354 code: a real write on the same line as Python 'a // b', JS 'this.#x' or Perl dollar-hash or s/#//  is still refused, naming the real call" {
  lease plan '["src/a.txt"]'
  run dev_shell "python3 -c 'n = a // b; open(out, \"w\")'"
  unreadable "python //"
  [[ "$(reason)" == *'open(out, "w")'* ]] || { echo "the refusal does not name the real call: $(reason)"; false; }
  run dev_shell "python3 -c 'n = a // b; open(\"src/other.py\", \"w\")'"
  denied || { echo "not refused: $output"; false; }
  [[ "$(reason)" == *"src/other.py"* ]] || { echo "the refusal does not name the file: $(reason)"; false; }
  run dev_shell "node -e 'class A { #x = 1; m() { this.#x++; fs.writeFileSync(name, s) } }'"
  unreadable "js #x"
  [[ "$(reason)" == *"fs.writeFileSync(name, s)"* ]] || { echo "the refusal does not name the real call: $(reason)"; false; }
  run dev_shell "perl -e 'my \$n = \$#a; open(F, \">\$f\")'"
  denied || { echo "not refused: $output"; false; }
  run dev_shell "perl -e '\$s =~ s/#//; open(F, \">\$f\")'"
  denied || { echo "not refused: $output"; false; }
}

@test "R354 code: a paren-less Perl or Ruby write after a stray comment mark is still refused, naming the real call" {
  local c
  lease plan '["src/a.txt"]'
  for c in "perl -e 'my \$n = \$#a; open F, \">src/other.txt\"'" \
           "perl -e 'my \$n = \$#a; open F, \">\$f\"'" \
           "perl -e 'my \$n = \$#a; open my \$fh, \">\", \$p'" \
           "perl -e '\$s =~ s/#//; open F, \">src/other.txt\"'" \
           "perl -e '\$s =~ s/#//; open my \$fh, \">\", \$p'" \
           "perl -e '\$s =~ s/#//; unlink \$f'" \
           "ruby -e 'x = 1 # c; File.write name, s'"; do
    run dev_shell "$c"
    denied || { echo "not refused: $c -> $output"; false; }
  done
  run dev_shell "ruby -e 'x = 1 # c; File.write name, s'"
  unreadable "ruby File.write"
  [[ "$(reason)" == *"File.write name, s"* ]] || { echo "the refusal does not name the real call: $(reason)"; false; }
}

@test "R354 code: every shape of a Perl or Ruby open whose path is not a literal is still refused, beside prose (F583's cheaper matching keeps them)" {
  local c
  lease plan '["src/a.txt"]'
  for c in "perl -e 'open my \$fh, \">\", \$p'" \
           "perl -e 'open(my \$fh, \">\", \$p)'" \
           "perl -e 'open \$self->{fh}, \">\", \$p'" \
           "perl -e 'open local FH , \">\", \$p'" \
           "ruby -e 'open File.join(d, \"x\"), \"w\"'" \
           "ruby -e 'open dir + \"/x\", \"w\"'" \
           "python3 -c 'open(f(x, y), \"w\")'" \
           "python3 -c 'a = \"open questions 2 and 3\"; open (f(x), \"w\")'"; do
    run dev_shell "$c"
    unreadable "$c"
  done
}

@test "R354 bench: tools/bench-hooks.sh measures the guard on a long script run by name that holds many strings and comments" {
  local bench="$REPO_ROOT/tools/bench-hooks.sh" line
  grep -qE '^GUARD_INPUTS=.*[" ]strings[" ]' "$bench" || { echo "tools/bench-hooks.sh has no strings input in GUARD_INPUTS"; false; }
  line=$(grep -F '/strings.json"' "$bench" || true)
  [ -n "$line" ] || { echo "no strings.json case is written"; false; }
  [[ "$line" == *agent_type* ]] || { echo "the strings case is not an agent's command: $line"; false; }
}
