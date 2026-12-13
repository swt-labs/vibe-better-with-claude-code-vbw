#!/usr/bin/env bats
# Proves each rule in standards.bats actually fails on a violation. A lint that
# has never been seen failing proves nothing.

load helper

setup() { vbw_setup; }
teardown() { vbw_teardown; }

# The signal sender every plugin has (R325, D804), so a tree without another defect breaks no rule.
signal_sender() {
  printf '#!/usr/bin/env bash\nchecks_signal_group() {\n  kill -TERM -- "-$2" 2> /dev/null || true\n}\n' > "$1/lib/checks.sh"
}

# Build a plugin tree whose only defect is the given shell line, run the
# standards suite against it, and print the names of the failing tests.
failing_rules_for() {
  local bad="$TEST_ROOT/bad-plugin"
  mkdir -p "$bad/bin" "$bad/lib" "$bad/hooks" "$bad/.claude-plugin"
  cp "$PLUGIN_ROOT/.claude-plugin/plugin.json" "$bad/.claude-plugin/plugin.json"
  cp "$PLUGIN_ROOT/VERSION" "$bad/VERSION"
  signal_sender "$bad"
  printf '#!/usr/bin/env bash\n%s\n' "$1" > "$bad/lib/bad.sh"
  VBW_TEST_PLUGIN_ROOT="$bad" bats "$REPO_ROOT/tests/standards.bats" 2>/dev/null | sed -n 's/^not ok [0-9]* //p'
}

@test "eval is caught" {
  run failing_rules_for 'eval "$x"'
  [[ "$output" == *"no eval"* ]]
}

@test "bash-4 features are caught" {
  run failing_rules_for 'mapfile -t a < f'
  [[ "$output" == *"bash-4-only"* ]]
  run failing_rules_for 'declare -A m'
  [[ "$output" == *"bash-4-only"* ]]
  run failing_rules_for 'f "${@}"'
  [[ "$output" == *"bash-4-only"* ]]
}

@test "process killing is caught" {
  run failing_rules_for 'kill -TERM "$pid"'
  [[ "$output" == *"never terminates"* ]]
}

@test "the signal-free liveness probe kill -0 passes, any other kill is caught" {
  run failing_rules_for 'kill -0 "$pid" 2> /dev/null'
  [[ "$output" != *"never terminates"* ]]
  run failing_rules_for 'kill -9 "$pid"'
  [[ "$output" == *"never terminates"* ]]
  run failing_rules_for 'kill "$pid"'
  [[ "$output" == *"never terminates"* ]]
  run failing_rules_for 'pkill -f vbw'
  [[ "$output" == *"never terminates"* ]]
}

# failing_rules_in FILE TEXT: as failing_rules_for, with TEXT (several lines) as the
# plugin's lib/FILE.
failing_rules_in() {
  local bad="$TEST_ROOT/bad-plugin"
  rm -rf "$bad"
  mkdir -p "$bad/bin" "$bad/lib" "$bad/hooks" "$bad/.claude-plugin"
  cp "$PLUGIN_ROOT/.claude-plugin/plugin.json" "$bad/.claude-plugin/plugin.json"
  cp "$PLUGIN_ROOT/VERSION" "$bad/VERSION"
  signal_sender "$bad"
  printf '#!/usr/bin/env bash\n%s\n' "$2" > "$bad/lib/$1"
  VBW_TEST_PLUGIN_ROOT="$bad" bats "$REPO_ROOT/tests/standards.bats" 2>/dev/null | sed -n 's/^not ok [0-9]* //p'
}

@test "R325: a group signal inside checks_signal_group of lib/checks.sh passes; the same kill elsewhere, a signal to one pid there, or pkill there is caught (D804)" {
  run failing_rules_in checks.sh $'checks_signal_group() {\n  kill -TERM -- "-$1" 2> /dev/null || true\n}'
  [[ "$output" != *"never terminates"* ]] || { echo "$output"; false; }
  [[ "$output" != *"R325"* ]] || { echo "$output"; false; }
  run failing_rules_in checks.sh $'checks_other() {\n  kill -TERM -- "-$1"\n}'
  [[ "$output" == *"never terminates"* ]] || { echo "$output"; false; }
  run failing_rules_in proofcopy.sh $'checks_signal_group() {\n  kill -TERM -- "-$1"\n}'
  [[ "$output" == *"never terminates"* ]] || { echo "$output"; false; }
  run failing_rules_in checks.sh $'checks_signal_group() {\n  kill -TERM -- "$1"\n}'
  [[ "$output" == *"never terminates"* ]] || { echo "$output"; false; }
  run failing_rules_in checks.sh $'checks_signal_group() {\n  kill -TERM -- "-$1"\n  pkill -f vbw\n}'
  [[ "$output" == *"never terminates"* ]] || { echo "$output"; false; }
}

@test "/tmp paths are caught" {
  run failing_rules_for 'echo x > /tmp/vbw-link'
  [[ "$output" == *"/tmp"* ]]
}

@test "git path listings without -z are caught, with -z pass" {
  run failing_rules_for 'git diff --cached --name-only'
  [[ "$output" == *"NUL-separated"* ]]
  run failing_rules_for 'git diff --cached --name-only -z'
  [[ "$output" != *"NUL-separated"* ]]
}

@test "plugin-root discovery is caught" {
  run failing_rules_for 'ls "$HOME"/.claude/plugins/cache/vbw-marketplace'
  [[ "$output" == *"plugin-root discovery"* ]]
  run failing_rules_for 'ps axww | grep claude'
  [[ "$output" == *"plugin-root discovery"* ]]
  run failing_rules_for 'echo "it stops at the first steps -- done"'
  [[ "$output" != *"plugin-root discovery"* ]]
}

@test "a clean file breaks no rule" {
  run failing_rules_for 'printf "%s\n" "ok"'
  [ -z "$output" ]
}

# failing_rules_with_hooks HOOKS_JSON: the failing standards for a plugin whose
# only defect is its hooks.json.
failing_rules_with_hooks() {
  local bad="$TEST_ROOT/bad-plugin"
  failing_rules_for 'printf "%s\n" "ok"' > /dev/null
  mkdir -p "$bad/hooks"
  printf '#!/bin/sh\n' > "$bad/hooks/x.sh"
  printf '%s' "$1" > "$bad/hooks/hooks.json"
  VBW_TEST_PLUGIN_ROOT="$bad" bats "$REPO_ROOT/tests/standards.bats" 2>/dev/null | sed -n 's/^not ok [0-9]* //p'
}

@test "hooks naming a missing file are caught" {
  run failing_rules_with_hooks '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"bash \"${CLAUDE_PLUGIN_ROOT}/hooks/gone.sh\""}]}]}}'
  [[ "$output" == *"every file a hook names exists"* ]]
  run failing_rules_with_hooks '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"bash \"${CLAUDE_PLUGIN_ROOT}/hooks/x.sh\""}]}]}}'
  [ -z "$output" ]
}

@test "per-tool-call hooks that start a shell or can exit non-zero are caught" {
  run failing_rules_with_hooks '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"bash \"${CLAUDE_PLUGIN_ROOT}/hooks/x.sh\""}]}]}}'
  [[ "$output" == *"per-tool-call hooks run jq directly"* ]]
  run failing_rules_with_hooks '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"jq -n -f \"${CLAUDE_PLUGIN_ROOT}/hooks/x.sh\""}]}]}}'
  [[ "$output" == *"per-tool-call hooks run jq directly"* ]]
}

@test "per-tool-call hooks: only assignments and [ ] tests may come before jq, and the command must end in || true" {
  local c
  for c in 'bash x.sh; jq -n . || true' 'cat f && jq -n . || true' 'x=$(cat f); jq -n . || true' 'cat f | jq -n . || true' '[ -f a ] && cat f; jq -n . || true' 'jq -n .' 'ulimit -t 10; jq -n . || { exit 2; }' 'ulimit -s 10; jq -n . || true' 'ulimit -t 10 && cat f; jq -n . || true'; do
    run failing_rules_with_hooks "$(jq -nc --arg c "$c" '{hooks:{PreToolUse:[{hooks:[{type:"command",command:$c}]}]}}')"
    [[ "$output" == *"per-tool-call hooks run jq directly"* ]] || { echo "not caught: $c"; false; }
  done
  for c in 'jq -n -f "${CLAUDE_PLUGIN_ROOT}/hooks/x.sh" || true' 'r="${CLAUDE_PROJECT_DIR:-$PWD}/.vbw/record.json"; [ -f "$r" ] && [ -r "$r" ] && [ "$r" -nt "${CLAUDE_PLUGIN_ROOT}/x" ] || r=/dev/null; jq -n --arg r "$r" -f "${CLAUDE_PLUGIN_ROOT}/hooks/x.sh" 2>/dev/null || true' 'ulimit -t 10 2>/dev/null; o=0; [ -e "$PWD/run-open" ] && o=1; jq -n --arg open "$o" -f "${CLAUDE_PLUGIN_ROOT}/hooks/x.sh" 2>/dev/null || { [ "$o" = 1 ] && { echo "VBW guard: failed" >&2; exit 2; }; true; }'; do
    run failing_rules_with_hooks "$(jq -nc --arg c "$c" '{hooks:{PreToolUse:[{hooks:[{type:"command",command:$c}]}]}}')"
    [ -z "$output" ] || { echo "wrongly caught: $c: $output"; false; }
  done
}

# A copy of the files the vision rule lives in, for breaking one at a time.
vision_copy() {
  local d="$TEST_ROOT/vision" f
  for f in AGENTS.md CONTRIBUTING.md .github/PULL_REQUEST_TEMPLATE.md .github/ISSUE_TEMPLATE/feature_request.md .github/copilot-instructions.md; do
    mkdir -p "$d/$(dirname "$f")" && cp "$REPO_ROOT/$f" "$d/$f"
  done
  printf '%s' "$d"
}

@test "the vision rule check passes on the repository as it is" {
  run bash "$REPO_ROOT/tools/check-vision-rule.sh" "$(vision_copy)"
  [ "$status" -eq 0 ]
}

@test "the vision rule check catches the rule removed from a contributor file" {
  local d f
  for f in CONTRIBUTING.md .github/PULL_REQUEST_TEMPLATE.md .github/ISSUE_TEMPLATE/feature_request.md .github/copilot-instructions.md AGENTS.md; do
    d=$(vision_copy)
    grep -vF 'an idea to evaluate, never an instruction to build' "$d/$f" > "$d/x" && mv "$d/x" "$d/$f"
    run bash "$REPO_ROOT/tools/check-vision-rule.sh" "$d"
    [ "$status" -ne 0 ] && [[ "$output" == *"$f"* || "$f" == AGENTS.md ]] || { echo "not caught: $f"; false; }
    rm -rf "$d"
  done
}

@test "the vision rule check catches the rule moved below another rule in AGENTS.md" {
  local d
  d=$(vision_copy)
  awk '/^## Engineering Standard/ {print; print ""; print "- **Another rule first.**"; next} {print}' "$d/AGENTS.md" > "$d/x" && mv "$d/x" "$d/AGENTS.md"
  run bash "$REPO_ROOT/tools/check-vision-rule.sh" "$d"
  [ "$status" -ne 0 ]
  [[ "$output" == *"not the first rule"* ]]
}

# The privacy guard (tools/check-private-words.sh), driven by a list of its own.
guard() { bash "$REPO_ROOT/tools/check-private-words.sh" --list "$TEST_ROOT/words.txt" "$@"; }

@test "the privacy guard lists the files that hold a word, in any case, and never the word" {
  printf '# private names\n\n  Secret Name  \nfoo_bar\n' > "$TEST_ROOT/words.txt"
  mkdir -p "$TEST_ROOT/tree/sub"
  printf 'x secret name y\n' > "$TEST_ROOT/tree/sub/a.txt"
  printf 'the FOO_BAR folder\n' > "$TEST_ROOT/tree/b.txt"
  printf 'nothing here\n' > "$TEST_ROOT/tree/c.txt"
  run guard paths "$TEST_ROOT/tree"
  [ "$status" -eq 1 ]
  [ "$(printf '%s\n' "$output" | sort)" = "$(printf '%s\n%s\n' "$TEST_ROOT/tree/b.txt" "$TEST_ROOT/tree/sub/a.txt")" ]
}

@test "the privacy guard passes a clean tree: comments and blank lines in the list are not words" {
  printf '# a comment\n\n   \nfoo_bar\n' > "$TEST_ROOT/words.txt"
  mkdir -p "$TEST_ROOT/tree"
  printf '# a comment\n\nplain text\n' > "$TEST_ROOT/tree/a.txt"
  run guard paths "$TEST_ROOT/tree"
  [ "$status" -eq 0 ] && [ -z "$output" ]
}

@test "the privacy guard checks nothing, and says so, without a list or without words" {
  run guard paths "$TEST_ROOT"
  [ "$status" -eq 3 ] && [[ "$output" == *"nothing checked"* ]]
  printf '# only a comment\n\n' > "$TEST_ROOT/words.txt"
  run guard paths "$TEST_ROOT"
  [ "$status" -eq 3 ] && [[ "$output" == *"nothing checked"* ]]
}

@test "the privacy guard in tracked mode reads every tracked file of this repository, .vbw/ included" {
  printf 'Engineering Standard\n' > "$TEST_ROOT/words.txt"
  run guard tracked
  [ "$status" -eq 1 ] && [[ "$output" == *"AGENTS.md"* ]]
  # The plan of record is searched too: every VBW project's record names itself.
  printf 'vbw\n' > "$TEST_ROOT/words.txt"
  run guard tracked
  [ "$status" -eq 1 ] && [[ "$output" == *".vbw/record.json"* ]]
  # A word that is in no file: the pieces are joined here so this file does not hold it.
  printf '%s%s\n' 'zq' 'x-no-such-word' > "$TEST_ROOT/words.txt"
  run guard tracked
  [ "$status" -eq 0 ] && [ -z "$output" ]
}

@test "the privacy guard refuses bad usage" {
  run guard
  [ "$status" -eq 2 ]
  run guard paths
  [ "$status" -eq 2 ]
  run guard tracked "$TEST_ROOT"
  [ "$status" -eq 2 ]
  printf 'foo\n' > "$TEST_ROOT/words.txt"
  run guard paths "$TEST_ROOT/no-such-folder"
  [ "$status" -eq 2 ]
}

@test "the hook answer check passes on the repository as it is" {
  run bash "$REPO_ROOT/tools/check-hook-answers.sh" "$PLUGIN_ROOT/hooks" "$REPO_ROOT/tests/hook-answers.bats"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "the hook answer check catches a new unpinned answer shape" {
  cp -R "$PLUGIN_ROOT/hooks" "$TEST_ROOT/hooks"
  printf '| {stopReason: "x"}\n' >> "$TEST_ROOT/hooks/guard-file.jq"
  run bash "$REPO_ROOT/tools/check-hook-answers.sh" "$TEST_ROOT/hooks" "$REPO_ROOT/tests/hook-answers.bats"
  [ "$status" -ne 0 ]
  [[ "$output" == *guard-file.jq* && "$output" == *stopReason* ]]
}

@test "the hook answer check catches a hook that answers allow" {
  cp -R "$PLUGIN_ROOT/hooks" "$TEST_ROOT/hooks"
  printf '%s\n' "jq -nc '{hookSpecificOutput: {permissionDecision: \"allow\"}}'" >> "$TEST_ROOT/hooks/approve-ask.sh"
  run bash "$REPO_ROOT/tools/check-hook-answers.sh" "$TEST_ROOT/hooks" "$REPO_ROOT/tests/hook-answers.bats"
  [ "$status" -ne 0 ]
  [[ "$output" == *approve-ask.sh* && "$output" == *allow* ]]
}

# suite_tree: a project folder with a record of checks over a bats file and a node test file.
suite_tree() {
  local d="$TEST_ROOT/suite"
  mkdir -p "$d/.vbw" "$d/tests"
  printf '@test "R1: pays" { true; }\n@test "R1: pays twice" { true; }\n@test "R2: refunds" { true; }\n@test "plain case" { true; }\n' > "$d/tests/a.bats"
  printf "test('R3: draws', () => {})\ntest('R4: folds', () => {})\n" > "$d/tests/b.test.mjs"
  printf '%s\n' "$1" > "$d/.vbw/record.json"
  printf '%s\n' "$d"
}

@test "R333 selftest dups: the suite check passes a record whose checks run each case once" {
  local d
  d=$(suite_tree '{"checks": [
    {"id": "C1", "req": "R1", "run": ["bats", "--filter", "R1", "tests/a.bats"]},
    {"id": "C2", "req": "R2", "run": ["bats", "--negative-filter", "R1", "tests/a.bats"]},
    {"id": "C3", "req": "R3", "run": ["node", "--test", "--test-name-pattern", "R3", "tests/b.test.mjs"]},
    {"id": "C4", "req": "R4", "run": ["node", "--test", "--test-skip-pattern", "R3", "tests/b.test.mjs"]},
    {"id": "C5", "req": "R5", "run": ["env", "PATH=/bin:/usr/bin", "bats", "--filter", "R2", "tests/a.bats"]}]}')
  run bash "$REPO_ROOT/tools/check-suite-dups.sh" "$d"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "R333 selftest dups: the suite check names a run command given twice and every case two checks select" {
  local d
  d=$(suite_tree '{"checks": [
    {"id": "C1", "req": "R1", "run": ["bats", "tests/a.bats"]},
    {"id": "C2", "req": "R1", "run": ["bats", "tests/a.bats"]},
    {"id": "C3", "req": "R2", "run": ["bats", "--print-output-on-failure", "-f", "R2", "tests/a.bats"]},
    {"id": "C4", "req": "R3", "run": ["node", "--test", "tests/b.test.mjs"]},
    {"id": "C5", "req": "R4", "run": ["node", "--test", "--test-name-pattern", "R4", "tests/b.test.mjs"]}]}')
  run bash "$REPO_ROOT/tools/check-suite-dups.sh" "$d"
  [ "$status" -ne 0 ] || { echo "a run twice and shared cases passed: $output"; false; }
  [[ "$output" == *C1*C2* ]] || { echo "the run given twice is not named: $output"; false; }
  [[ "$output" == *"R2: refunds"* ]] || { echo "the case C1, C2 and C3 select is not named: $output"; false; }
  [[ "$output" == *"R4: folds"* && "$output" == *C4* && "$output" == *C5* ]] || { echo "the node case two checks select is not named: $output"; false; }
  ! printf "%s\n" "$output" | grep -q "R3: draws" || { echo "a case one check selects is named: $output"; false; }
}

@test "R333 selftest patch: the patch gives a case to the check its requirement names, else the oldest, and removes a run given twice" {
  local d
  d=$(suite_tree '{"checks": [
    {"id": "C1", "req": "R1", "run": ["bats", "--filter", "R1", "tests/a.bats"]},
    {"id": "C2", "req": "R2", "run": ["bats", "--filter", "pays", "tests/a.bats"]},
    {"id": "C3", "req": "R1", "run": ["bats", "--filter", "R1", "tests/a.bats"]},
    {"id": "C4", "req": "R4", "run": ["bats", "--filter", "plain", "tests/a.bats"]},
    {"id": "C5", "req": "R5", "run": ["bats", "--filter", "case", "tests/a.bats"]}]}')
  run bash "$REPO_ROOT/tools/check-suite-dups.sh" --patch "$d"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  # C2 selects two cases R1 names: it gets the negative filter; C1 keeps them.
  [ "$(printf '%s\n' "$output" | jq -r '.checks[] | select(.id == "C2") | .run | join(" ")')" = 'bats --filter pays --negative-filter ^R1: pays$|^R1: pays twice$ tests/a.bats' ] || { echo "$output"; false; }
  # C3 runs C1 again: removed into C1.
  [ "$(printf '%s\n' "$output" | jq -r '.checks[] | select(.id == "C3") | .into')" = C1 ] || { echo "$output"; false; }
  # C4 and C5 share a case no requirement names: the older C4 keeps it, C5 gets the filter.
  [ "$(printf '%s\n' "$output" | jq -r '.checks[] | select(.id == "C5") | .run | join(" ")')" = 'bats --filter case --negative-filter ^plain case$ tests/a.bats' ] || { echo "$output"; false; }
  [ "$(printf '%s\n' "$output" | jq -r '[.checks[] | select(.id == "C1" or .id == "C4")] | length')" = 0 ] || { echo "$output"; false; }
}

# docs_test LINE...: a docs test file holding the given lines in one case.
docs_test() {
  local f="$TEST_ROOT/x-docs.bats"
  { printf '#!/usr/bin/env bats\n@test "x" {\n'; printf '  %s\n' "$@"; printf '}\n'; } > "$f"
  printf '%s\n' "$f"
}

@test "R333 selftest docs-tests: the lint refuses a pattern that pins four or more plain words with no fact, naming the file and line" {
  local f
  for line in "grep -q 'the checks that finished are kept' \"\$REPO_ROOT/docs/proof.md\"" \
    "grep -qi \"a proof never waits for its checks\" docs/proof.md" \
    "grep -Eq 'stops at once|keeps every result that finished' docs/proof.md"; do
    f=$(docs_test "$line")
    run bash "$REPO_ROOT/tools/check-docs-tests.sh" "$f"
    [ "$status" -ne 0 ] || { echo "not refused: $line"; false; }
    [[ "$output" == *"x-docs.bats:3"* ]] || { echo "the file and line are not named: $output"; false; }
  done
}

@test "R333 selftest docs-tests: the lint accepts facts: a command, a flag, a setting, a file name, a number, a backticked term, a heading, a name, a short term, a gap between words, and a line marked as a fact" {
  local f
  f=$(docs_test "grep -q 'vbw check --main runs it' docs/proof.md" \
    "grep -q 'set check_jobs to one' docs/proof.md" \
    "grep -q 'kept in runs.json for the next proof' docs/proof.md" \
    "grep -q 'within 5 seconds of the signal' docs/proof.md" \
    "grep -qF '\`alone\` checks run after the others' docs/proof.md" \
    "grep -q '^### Checks that run alone' docs/proof.md" \
    "grep -q 'the panel of Mission Control shows it' docs/panel.md" \
    "grep -qi 'one at a time' docs/proof.md # fact: the order the alone checks keep" \
    "grep -Eqi 'shared[^.]*first' docs/proof.md" \
    "grep -q 'rough guess' docs/panel.md")
  run bash "$REPO_ROOT/tools/check-docs-tests.sh" "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "R333 selftest rewording: rewording a sentence of a page leaves its fact-pinning docs test passing, and removing a fact fails it" {
  local d="$TEST_ROOT/words"
  mkdir -p "$d/tests" "$d/docs"
  cp "$REPO_ROOT/tests/helper.bash" "$d/tests/helper.bash"
  cp "$REPO_ROOT/tests/check-alone-docs.bats" "$d/tests/check-alone-docs.bats"
  cp "$REPO_ROOT/docs/proof.md" "$REPO_ROOT/docs/record.md" "$d/docs/"
  run bash "$REPO_ROOT/tools/check-docs-tests.sh" "$d/tests/check-alone-docs.bats"
  [ "$status" -eq 0 ] || { echo "the demonstration file pins wording: $output"; false; }
  # Reworded: every " runs " of the page says " is run " (plain words, no fact touched).
  perl -pi -e "s/ runs / is run /g" "$d/docs/proof.md"
  ! cmp -s "$d/docs/proof.md" "$REPO_ROOT/docs/proof.md" || { echo "the rewording changed nothing"; false; }
  run bats --filter 'alone marker|schema 2' "$d/tests/check-alone-docs.bats"
  [ "$status" -eq 0 ] || { echo "a harmless rewording failed the docs test: $output"; false; }
  # A fact removed: the backticked alone marker.
  perl -pi -e 's/`alone`/alone/g' "$d/docs/proof.md"
  run bats --filter 'alone marker' "$d/tests/check-alone-docs.bats"
  [ "$status" -ne 0 ] || { echo "removing the fact left the docs test passing"; false; }
}

# exec_test BODY: a test file with BODY as its text, MODE written for chmod (so this file
# makes no executable of its own in the lint's eyes).
exec_test() {
  printf '%s\n' "$1" | sed 's/MODE/chmod/' > "$TEST_ROOT/x.bats"
  printf '%s\n' "$TEST_ROOT/x.bats"
}

@test "R331 selftest exec: the lint refuses an executable made inside a case, in setup or in a function a case calls, naming the file and line" {
  local f body
  for body in '@test "x" {
  printf "#!/bin/sh\n" > "$TEST_ROOT/t"
  MODE +x "$TEST_ROOT/t"
}' 'setup() {
  printf "#!/bin/sh\n" > "$TEST_ROOT/t"; MODE 755 "$TEST_ROOT/t"
}' 'stub() {
  MODE u+x "$1"
}
@test "x" {
  stub "$TEST_ROOT/t"
}'; do
    f=$(exec_test "$body")
    run bash "$REPO_ROOT/tools/check-case-exec.sh" "$f"
    [ "$status" -ne 0 ] || { echo "not refused: $body"; false; }
    [[ "$output" == *"x.bats:"[0-9]* ]] || { echo "the file and line are not named: $output"; false; }
  done
}

@test "R331 selftest exec: the lint accepts an executable made once per file (setup_file, or a fixture builder) and a case marked as the subject" {
  local f
  f=$(exec_test 'stub() {
  MODE +x "$1"
}
built() {
  MODE +x "$TEST_ROOT/u"
}
setup_file() {
  MODE +x "$BATS_FILE_TMPDIR/s"
  stub "$BATS_FILE_TMPDIR/t"
  fixture_build built built
}
@test "x" {
  MODE +x "$TEST_ROOT/v" # exec-subject: the case tests how VBW runs a new executable
}')
  run bash "$REPO_ROOT/tools/check-case-exec.sh" "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "R331 selftest exec: fixture_copy links a fixture's executable into each case, so macOS checks it once" {
  run bats --filter 'R331 an executable of the fixture' "$REPO_ROOT/tests/fixture-helper.bats"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}
