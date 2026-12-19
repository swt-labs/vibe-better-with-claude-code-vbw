#!/usr/bin/env bats
# R372 (T378, D955): a vbw command reads only the kernel library files its own work uses, so
# an edit to one library file re-runs only the proof's units that run a command using it.
# (M72: one edit to plugin/lib/adds.sh re-ran 239 units, because every vbw commit, plan done,
# plan reset and apply sourced it whether or not the plan had add-only files.)
#
# The table: one walk through a project's life (init to ship, and the read-only commands),
# run once per file in setup_file with a copy of the kernel (bin, lib, .claude-plugin; real
# files, so each read moves the copy's access time). For each call it keeps:
#   - the library files the call opened: every file of the copy's lib/ whose access time
#     moved past a set-back date (the proof's own read tracking, docs/proof.md);
#   - the library files whose code the call ran: a DEBUG trap (BASH_ENV, inherited by every
#     bash the kernel starts) notes each file a function line of which ran, apart from a
#     library calling its own functions while it loads;
#   - every load: the file and line of each ". FILE" the call ran, and the file it named.
# A library the call loaded but whose code it never ran is a load its work does not use,
# unless the line that loads it (or the line above) says why every command or path needs it.
# The cases judge the table, each for the loads one plan owns: the base libraries and
# adds.sh wherever they are loaded (the entry), the loads of the command files
# (plugin/lib/cmd-*.sh), the loads of the other library files. L1: the kernel on a fixture.

load helper

# The walk's project: R1 is proved by C1 (always passes), R2 is judged by a person. P1.1 and
# P1.3 change a file each; P1.2 and P1.4 also add lines to an add-only file each.
SPEC='# Shop

## Requirements

- R1 [auto] The register lists every item
- R2 [human] The register reads well
'
PLAN='{"phases": [{"id": "P1", "title": "Register", "reqs": ["R1", "R2"], "goal": "g", "criteria": ["c"]}],
  "plans": [{"id": "P1.1", "phase": "P1", "title": "A", "reqs": ["R1"], "files": ["src/a.txt"], "after": [], "tasks": ["a"]},
            {"id": "P1.2", "phase": "P1", "title": "B", "reqs": ["R1"], "files": ["src/b.txt"], "adds": ["docs/register.md"], "after": [], "tasks": ["b"]},
            {"id": "P1.3", "phase": "P1", "title": "C", "reqs": ["R1"], "files": ["src/c.txt"], "after": [], "tasks": ["c"]},
            {"id": "P1.4", "phase": "P1", "title": "D", "reqs": ["R1", "R2"], "files": ["src/d.txt"], "adds": ["docs/glue.md"], "after": [], "tasks": ["d"]}],
  "checks": [{"id": "C1", "req": "R1", "run": ["sh", "tests/c1.sh"], "files": ["tests/c1.sh"]}],
  "rules": [{"req": "R1", "text": "the register lists every item", "check": "C1"}]}'

# The libraries every plan of R372 leaves to the entry's owner: the base libraries and adds.sh.
BASE_LIBS=' core.sh record.sh consent.sh contract.sh adds.sh '

setup_file() {
  vbw_setup
  KC="$BATS_FILE_TMPDIR/kernel"
  TABLE="$BATS_FILE_TMPDIR/table"
  mkdir -p "$KC" "$TABLE"
  cp -R "$PLUGIN_ROOT/bin" "$PLUGIN_ROOT/lib" "$PLUGIN_ROOT/.claude-plugin" "$KC/"
  # The yardstick "opened since" compares with (as reads.sh does): a day after the set-back date.
  touch -t 200001020000 "$TABLE/ref"
  # The tracer every bash of a call loads first (BASH_ENV): u FILE when a function of FILE
  # runs (not while FILE itself loads), l FILE LINE COMMAND for each ". FILE" or "source FILE".
  # shellcheck disable=SC2016 # the trap is expanded when it runs
  printf '%s\n' 'set -T' \
    'trap '\''[ -z "${VBW_LIBTRACE-}" ] || { case $BASH_COMMAND in ". "*|"source "*) printf "l\t%s\t%s\t%s\n" "${BASH_SOURCE[0]-}" "$LINENO" "$BASH_COMMAND" >> "$VBW_LIBTRACE" ;; esac; case ${FUNCNAME[0]-} in ""|source|main) ;; *) [ "${FUNCNAME[1]-}|${BASH_SOURCE[1]-}" = "source|${BASH_SOURCE[0]-}" ] || [ "${BASH_SOURCE[0]-}" = "${VBW_LIBTRACE_LAST-}" ] || { VBW_LIBTRACE_LAST=${BASH_SOURCE[0]-}; printf "u\t%s\n" "$VBW_LIBTRACE_LAST" >> "$VBW_LIBTRACE"; } ;; esac; }'\'' DEBUG' \
    > "$TABLE/tracer.sh"
  export KC TABLE
  walk > "$TABLE/walk.log" 2>&1 || { cat "$TABLE/walk.log"; return 1; }
}
teardown_file() { vbw_teardown; }
setup() { :; }
teardown() { :; }

# call NAME [ARG...]: run the copy's kernel once as a traced call of the table, stdin from
# $CALL_IN (default /dev/null). Keeps NAME.status, NAME.out, NAME.opened (the lib files the
# call opened, one name a line) and NAME.trace.
call() {
  local name=$1 rc=0
  shift
  find "$KC/lib" -type f -exec touch -a -t 200001010000 {} +
  : > "$TABLE/$name.trace"
  VBW_SESSION_ID=s1 VBW_LIBTRACE="$TABLE/$name.trace" BASH_ENV="$TABLE/tracer.sh" \
    "$KC/bin/vbw" "$@" < "${CALL_IN:-/dev/null}" > "$TABLE/$name.out" 2>&1 || rc=$?
  printf '%s\n' "$rc" > "$TABLE/$name.status"
  find "$KC/lib" -type f -anewer "$TABLE/ref" | sed 's|.*/||' | LC_ALL=C sort > "$TABLE/$name.opened"
  printf '%s\n' "$name" >> "$TABLE/calls"
}

# edit FILTER: the walk's own change to the record (a state a build reaches by other steps).
edit() { jq "$1" .vbw/record.json > "$TEST_ROOT/edit.json" && cat "$TEST_ROOT/edit.json" > .vbw/record.json; }

# walk: the table's calls, in the order a project meets them.
walk() {
  call version version
  call help help
  call help-flag --help
  call commit-help commit --help
  call unknown frobnicate
  vbw_git_project
  mkdir -p src docs tests
  printf 'a\n' > src/a.txt
  printf 'b\n' > src/b.txt
  printf 'c\n' > src/c.txt
  printf 'd\n' > src/d.txt
  printf '# Register\n\n## Open\n\n- open one\n' > docs/register.md
  printf 'first\nlast\n' > docs/glue.md
  printf 'true\n' > tests/c1.sh
  git add -A && git commit -q -m "feat(shop): register"
  call init init
  printf '%s' "$SPEC" > .vbw/spec.md
  call spec-check spec check
  call spec-sync spec sync
  call config config
  call config-set config set check_jobs 2
  call interview interview --json
  call todo-add todo add "a backlog item"
  call todo-list todo list
  call triage triage --json
  call decide decide "keep the register in markdown" "people read it"
  printf '%s\n' "$PLAN" > "$TEST_ROOT/plan.json"
  CALL_IN="$TEST_ROOT/plan.json" call apply apply
  printf '%s\n' '{"plans": [{"id": "P1.3", "phase": "P1", "title": "C again", "reqs": ["R1"], "files": ["src/c.txt"], "after": [], "tasks": ["c"]}]}' > "$TEST_ROOT/patch.json"
  CALL_IN="$TEST_ROOT/patch.json" call apply-patch apply --patch
  # No phase keeps a tier, so plan done asks for no breaks.
  edit 'del(.phases[].tier, .phases[].proposed, .phases[].reasons, .phases[].predicted)'
  git add -A && git commit -q -m "chore(vbw): plan"
  call tier tier raise P1 deep "the register is shared"
  edit 'del(.phases[].tier, .phases[].proposed, .phases[].reasons, .phases[].predicted)'
  call show-roadmap show roadmap
  call show-contract show contract
  call show-req show req R1
  call show-plan show plan P1.2
  call show-decisions show decisions
  call status status
  call next next --json
  call approve approve
  call run-start run start build P1.1 P1.2 P1.3 P1.4
  printf '%s\n' '- b1' > "$TEST_ROOT/lines"
  CALL_IN="$TEST_ROOT/lines" call add add P1.2 docs/register.md
  printf '%s\n' '- d1' > "$TEST_ROOT/lines"
  CALL_IN="$TEST_ROOT/lines" call add-reset add P1.4 docs/glue.md
  printf 'a changed\n' > src/a.txt
  call commit-plain commit P1.1 "feat(a): change a"
  printf 'b changed\n' > src/b.txt
  call commit-adds commit P1.2 "feat(b): change b"
  call done-plain plan done P1.1
  call done-adds plan done P1.2
  printf 'c changed\n' > src/c.txt
  call reset-plain plan reset P1.3
  call reset-adds plan reset P1.4
  printf '%s\n' '{"plans": [{"id": "P1.4", "files": ["src/d.txt", "docs/glue.md"]}]}' > "$TEST_ROOT/amend.json"
  CALL_IN="$TEST_ROOT/amend.json" call amend-move apply --amend
  call done-missing plan done P9.9
  call check check C1
  call mutate mutate P1.1 --run
  call run-end run end
  call prove prove
  call show-evidence show evidence
  call qa qa record P1 pass standard
  call req req skip R2
  call fix fix retry F1
  printf '%s\n' '{"top": {"text": "add a search box", "size": "small", "reason": "people ask for it"}, "runners": []}' > "$TEST_ROOT/recommend.json"
  CALL_IN="$TEST_ROOT/recommend.json" call recommend recommend
  call suggest suggest list
  call tools tools --json
  call loop loop status --json
  call auto auto status s1
  call statusline statusline status
  call workflows workflows status
  call rtk rtk status
  call report report
  call legacy legacy facts
  call doctor doctor
  call root root
  call milestone milestone rename "The register"
  call ship ship
}

# status NAME: the call's exit status.
status_of() { cat "$TABLE/$1.status"; }
# opened NAME LIB: succeed when the call opened plugin/lib/LIB.
opened() { grep -qxF "$2" "$TABLE/$1.opened"; }

# unused CLASS: one line per load a call made of a library whose code it never ran,
# "CALL: LIB loaded at FILE:LINE (never used)", for the loads CLASS judges: base (a base
# library or adds.sh, from any line), commands (any other library, from a line of a command
# file) or libraries (any other library, from a line of another library file). A load whose
# line, or the line above it, says why every command or path needs the library is no finding.
unused() {
  local class=$1 name lib file line used lf ln text
  while IFS= read -r name; do
    used=$(awk -F '\t' '$1 == "u" { n = split($2, p, "/"); print p[n] }' "$TABLE/$name.trace" | LC_ALL=C sort -u)
    while IFS=$'\t' read -r lf ln text; do
      lib=$(printf '%s\n' "$text" | sed -n -E 's/.*\$VBW_LIB\/([a-z0-9-]+\.sh).*/\1/p')
      [ -n "$lib" ] || continue
      file=${lf##*/}
      case " $BASE_LIBS " in
        *" $lib "*) [ "$class" = base ] || continue ;;
        *)
          [ "$class" != base ] || continue
          case $file in
            cmd-*.sh) [ "$class" = commands ] || continue ;;
            vbw) continue ;;
            *) [ "$class" = libraries ] || continue ;;
          esac ;;
      esac
      printf '%s\n' "$used" | grep -qxF "$lib" && continue
      line=$(sed -n "$((ln > 1 ? ln - 1 : 1)),${ln}p" "$lf")
      printf '%s\n' "$line" | grep -qiE 'every (command|path)' && continue
      printf '%s: %s loaded at %s:%s (never used)\n' "$name" "$lib" "${lf#"$KC"/}" "$ln"
    done < <(awk -F '\t' '$1 == "l" { print $2 "\t" $3 "\t" $4 }' "$TABLE/$name.trace" | LC_ALL=C sort -u)
  done < "$TABLE/calls" | LC_ALL=C sort -u
}

# load_reads FILE...: each line of FILE outside its functions that reads a file of the
# kernel's library (other than loading a .sh with ". FILE"), "FILE:LINE: TEXT", unless the
# line says why every command or path needs it.
load_reads() {
  local f
  for f in "$@"; do
    awk -v F="${f#"$PLUGIN_ROOT"/}" '
      /^[A-Za-z_][A-Za-z0-9_]*\(\)[[:space:]]*\{[[:space:]]*$/ { infn = 1; next }
      infn && /^\}/ { infn = 0; next }
      infn { next }
      /^[[:space:]]*#/ { next }
      /\$VBW_LIB\// && !/^[[:space:]]*\. "\$VBW_LIB\/[a-z0-9-]+\.sh"/ && !/every (command|path)/ { print F ":" NR ": " $0 }' "$f"
  done
}

@test "R372 entry: vbw version, vbw help, --help, a command's --help and an unknown command open no kernel library file but core.sh" {
  local name
  for name in version help help-flag commit-help unknown; do
    [ "$(cat "$TABLE/$name.opened")" = core.sh ] || { echo "$name opened: $(tr '\n' ' ' < "$TABLE/$name.opened")"; false; }
  done
  [ "$(cat "$TABLE/version.out")" = "$(jq -r .version "$PLUGIN_ROOT/.claude-plugin/plugin.json")" ] || { cat "$TABLE/version.out"; false; }
  grep -q 'usage: vbw' "$TABLE/help.out" && grep -q 'usage: vbw commit' "$TABLE/commit-help.out" || { cat "$TABLE/help.out" "$TABLE/commit-help.out"; false; }
  [ "$(status_of unknown)" -ne 0 ] && grep -q 'unknown command: frobnicate' "$TABLE/unknown.out" || { cat "$TABLE/unknown.out"; false; }
}

@test "R372 entry: plugin/bin/vbw loads, for every command, only library files every command uses, the reason beside each" {
  local lines bad
  lines=$(sed -n -E '/^case "\$cmd" in/q; /^[[:space:]]*\. "\$VBW_LIB\//=' "$PLUGIN_ROOT/bin/vbw")
  [ -n "$lines" ] || { echo "plugin/bin/vbw loads no library file before its dispatch"; false; }
  bad=
  for l in $lines; do
    sed -n "$((l - 1)),${l}p" "$PLUGIN_ROOT/bin/vbw" | grep -qiE 'every command' || bad="$bad $(sed -n "${l}p" "$PLUGIN_ROOT/bin/vbw")"
  done
  [ -z "$bad" ] || { echo "loaded for every command with no reason beside it:$bad"; false; }
}

@test "R372 entry: no call of the table loads a base library (core.sh, record.sh, consent.sh, contract.sh) or adds.sh whose code it does not run" {
  run unused base
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -z "$output" ] || { echo "$output"; false; }
}

@test "R372 entry: core.sh, record.sh, consent.sh, contract.sh and adds.sh read no library file when they load" {
  run load_reads "$PLUGIN_ROOT/lib/core.sh" "$PLUGIN_ROOT/lib/record.sh" "$PLUGIN_ROOT/lib/consent.sh" "$PLUGIN_ROOT/lib/contract.sh" "$PLUGIN_ROOT/lib/adds.sh"
  [ -z "$output" ] || { echo "$output"; false; }
}

@test "R372 adds: a plain commit, plan done and plan reset of a plan without add-only files, apply and apply --patch never open adds.sh; each succeeds" {
  local name
  for name in apply apply-patch commit-plain done-plain reset-plain; do
    [ "$(status_of "$name")" -eq 0 ] || { echo "$name failed:"; cat "$TABLE/$name.out"; false; }
    ! opened "$name" adds.sh || { echo "$name opened adds.sh"; false; }
  done
}

@test "R372 adds: vbw add, and a commit, plan done and plan reset of a plan with add-only files, and the amend that moves an add-only file to the files, open adds.sh and succeed as before" {
  local name
  for name in add add-reset commit-adds done-adds reset-adds amend-move; do
    [ "$(status_of "$name")" -eq 0 ] || { echo "$name failed:"; cat "$TABLE/$name.out"; false; }
    opened "$name" adds.sh || { echo "$name did not open adds.sh"; false; }
  done
  [ "$(cat "$TABLE/amend-move.out")" = "amended P1.4: file docs/glue.md moved from adds to files" ] || { cat "$TABLE/amend-move.out"; false; }
  git -C "$PROJECT" show HEAD~1:docs/register.md | grep -qxF -- '- b1' || { git -C "$PROJECT" log --stat -3; false; }
  ! grep -qxF -- '- d1' "$PROJECT/docs/glue.md" || { echo "the reset left P1.4's added line"; cat "$PROJECT/docs/glue.md"; false; }
}

@test "R372 commands: no call of the table loads, from a line of a command file (plugin/lib/cmd-*.sh), a library whose code it does not run" {
  run unused commands
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -z "$output" ] || { echo "$output"; false; }
}

@test "R372 commands: no command file (plugin/lib/cmd-*.sh) reads a library file when it loads" {
  run load_reads "$PLUGIN_ROOT"/lib/cmd-*.sh
  [ -z "$output" ] || { echo "$output"; false; }
}

@test "R372 libraries: no call of the table loads, from a line of a library file that is not a command file, a library whose code it does not run" {
  run unused libraries
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -z "$output" ] || { echo "$output"; false; }
}

@test "R372 libraries: no library file other than the base ones and the command files reads a library file when it loads" {
  local f files=()
  for f in "$PLUGIN_ROOT"/lib/*.sh; do
    case " $BASE_LIBS " in *" ${f##*/} "*) continue ;; esac
    case ${f##*/} in cmd-*.sh) continue ;; esac
    files+=("$f")
  done
  run load_reads "${files[@]}"
  [ -z "$output" ] || { echo "$output"; false; }
}

@test "R372 libraries: every library loaded from inside a function leaves the variables its load sets global, and a second load there keeps their values (R299)" {
  local f lib out bad=''
  for f in "$PLUGIN_ROOT"/lib/*.sh; do
    lib=${f##*/}
    lib=${lib%.sh}
    out=$(bash -c '
      lib=$1 VBW_LIB="$2/lib"
      for l in core record consent contract; do . "$VBW_LIB/$l.sh"; done
      vbw_project
      top=$(bash -c "VBW_LIB=\"\$1\"; for l in core record consent contract; do . \"\$VBW_LIB/\$l.sh\"; done; vbw_project; b=\$(compgen -v | LC_ALL=C sort); . \"\$VBW_LIB/\$2.sh\" > /dev/null 2>&1; compgen -v | LC_ALL=C sort | LC_ALL=C comm -13 <(printf \"%s\n\" \"\$b\") - | grep -E \"^[A-Z][A-Z0-9_]*\$\"" _ "$VBW_LIB" "$lib" || true)
      late() { . "$VBW_LIB/$lib.sh" > /dev/null 2>&1; }
      late
      lost=
      for v in $top; do declare -p "$v" > /dev/null 2>&1 || lost="$lost $v"; done
      before=$(for v in $top; do declare -p "$v" 2> /dev/null; done)
      late
      after=$(for v in $top; do declare -p "$v" 2> /dev/null; done)
      [ "$before" = "$after" ] || lost="$lost (changed by a second load)"
      echo "$lib${lost:- -}"
    ' _ "$lib" "$PLUGIN_ROOT")
    [ "$out" = "$lib -" ] || bad="$bad"$'\n'"$out"
  done
  [ -z "$bad" ] || { echo "libraries loaded inside a function that leave a variable local or change it on a second load (library, then the variables):$bad"; false; }
}

@test "R372 reuse: after an edit to plugin/lib/adds.sh a proof reuses the test file that runs only a plain vbw apply, and runs the one that reads adds.sh again naming the file" {
  local p="$BATS_TEST_TMPDIR/reuse"
  mkdir -p "$p"
  cd "$p" || false
  git init -q
  mkdir -p plugin tests
  cp -R "$PLUGIN_ROOT/bin" "$PLUGIN_ROOT/lib" "$PLUGIN_ROOT/.claude-plugin" plugin/
  # Runs a plain vbw apply of the copy's kernel in a project of its own: no add-only file anywhere.
  printf '%s\n' 'd=$(mktemp -d "$TEST_ROOT/unit.XXXXXX") || exit 1' 'k="$PWD/plugin/bin/vbw"' \
    'cd "$d" && git init -q && "$k" init > /dev/null || exit 1' \
    "printf '# S\\n\\n## Requirements\\n\\n- R1 [auto] It works\\n' > .vbw/spec.md && \"\$k\" spec sync > /dev/null || exit 1" \
    "printf '%s\\n' '{\"phases\": [{\"id\": \"P1\", \"title\": \"S\", \"reqs\": [\"R1\"], \"goal\": \"g\", \"criteria\": [\"c\"]}], \"plans\": [{\"id\": \"P1.1\", \"phase\": \"P1\", \"title\": \"S\", \"reqs\": [\"R1\"], \"files\": [\"a.txt\"], \"after\": [], \"tasks\": [\"t\"]}], \"checks\": [{\"id\": \"C1\", \"req\": \"R1\", \"run\": [\"true\"]}], \"rules\": [{\"req\": \"R1\", \"text\": \"it works\", \"check\": \"C1\"}]}' | \"\$k\" apply > /dev/null" \
    > tests/t_apply.sh
  printf '%s\n' 'grep -q adds_lock plugin/lib/adds.sh' > tests/t_adds.sh
  git add -A && git commit -q -m "chore(test): a project with its own kernel"
  "$VBW" init > /dev/null
  printf '# Plugin\n\n## Requirements\n\n- R1 [auto] The plugin works\n\n## Test files\n\n- run: sh {file}\n- files: tests/t_*.sh\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  printf 'exit 0\n' > tests/c1.sh
  jq -nc '{phases: [{id: "P1", title: "Plugin", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Plugin", reqs: ["R1"], files: ["plugin/"], after: [], role: "dev", tasks: ["t"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/c1.sh"], files: ["tests/c1.sh"]}],
    rules: [{req: "R1", text: "it works", check: "C1"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  [ -z "$(git status --porcelain)" ] || { git add -A && git commit -q -m "chore(vbw): approve"; }
  run "$VBW" prove < /dev/null
  [ "$status" -eq 0 ] || { echo "the first proof failed: $output"; false; }
  printf '# an edit\n' >> plugin/lib/adds.sh
  git commit -q -am "chore(test): edit adds.sh"
  run "$VBW" prove < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.evidence.test_files["tests/t_apply.sh"] | .status == "pass" and .reused == true' .vbw/record.json > /dev/null \
    || { jq -c '.evidence.test_files' .vbw/record.json; false; }
  jq -e '.evidence.test_files["tests/t_adds.sh"] | .status == "pass" and (.reused // false) == false and .why == "plugin/lib/adds.sh changed"' .vbw/record.json > /dev/null \
    || { jq -c '.evidence.test_files' .vbw/record.json; false; }
}

@test "R372 docs: docs/proof.md says a kernel command opens only the library files its path uses, so an edit to one library file re-runs only the units that use it" {
  grep -qiE 'opens only the library files' "$REPO_ROOT/docs/proof.md" || { echo "docs/proof.md does not say a kernel command opens only the library files its path uses"; false; }
}
