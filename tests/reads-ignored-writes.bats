#!/usr/bin/env bats
# R328 and R330 (docs/proof.md, What a run reads): a result is never reused when its
# check should run again. Three ways it was, each found by a review of 2.1.38:
# - a project with more ignored files than one command line holds emptied every read
#   list (the walk of the copy could not start, and its error was swallowed): the walk
#   now stops at ignored folders only, and a walk that fails leaves the unit without a
#   read list, which runs it again;
# - a file a unit rewrites in place inside an ignored folder was not seen as written,
#   so a later unit that reads it did not get the writer's read list;
# - a ./script whose echo expands a variable into a glob lists its folder, yet counted
#   as listing nothing.
# L1: the tracking functions on one clean copy, and two real vbw prove cases.

load helper
load fixture-helper

# lists_project: src/a.txt and src/b.txt tracked; lib/ and var/ ignored, each with one file;
# data/ with every file ignored one by one; two scripts run by their path.
lists_project() {
  vbw_setup
  vbw_git_project
  mkdir -p src lib var data
  printf 'a\n' > src/a.txt
  printf 'b\n' > src/b.txt
  printf 'lib/\nvar/\nmany/\nbig/\ndata/*\n!data/.gitkeep\n' > .gitignore
  : > data/.gitkeep
  printf 'built\n' > lib/out.js
  printf 'built\n' > var/out.js
  printf '#!/bin/sh\necho $1\n' > glob.sh
  printf '#!/bin/sh\necho hello\n' > plain.sh
  printf '#!/bin/ls\necho hello\n' > lister.sh
  chmod +x glob.sh plain.sh lister.sh
  git add -A && git commit -q -m "chore(test): files"
  # Left uncommitted, so the copy holds only the files committed above.
  "$VBW" init > /dev/null
}

# proof_project: C1 rewrites the ignored lib/out.js from src/x.txt, C2 reads only lib/out.js.
proof_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf 'lib/\n' > .gitignore
  mkdir -p src tests lib
  printf 'one\n' > src/x.txt
  printf 'built\n' > lib/out.js
  printf 'echo C1 >> "$RANLOG"\ncat src/x.txt > lib/out.js\n' > tests/writer.sh
  printf 'echo C2 >> "$RANLOG"\ncat lib/out.js > /dev/null\n' > tests/reader.sh
  export RANLOG="$TEST_ROOT/ran.log"
  : > "$RANLOG"
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq '.checks = [{id:"C1", req:"R1", run:["sh","tests/writer.sh"], files:["tests/writer.sh"]},
      {id:"C2", req:"R1", run:["sh","tests/reader.sh"], files:["tests/reader.sh"]}]
    | .commands = {}
    | .phases = [{id:"P1", title:"Shop", reqs:["R1"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Shop", reqs:["R1"], files:["src/x.txt"], after:[], status:"done"}]
    | del(.requirements[]?.rules)
    | if has("protected") then .protected = ([.checks[]?.files // [] | .[]] | unique) | .schema = ([.schema, 4] | max) else . end' \
    .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  # One check at a time, so both run in the same copy, in the record's order.
  "$VBW" config set check_jobs 1 > /dev/null
  STORE="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  export STORE
}

setup_file() {
  fixture_build lists lists_project
  fixture_build proof proof_project
  # The find that fails on request is made once for the file (macOS checks a new
  # executable on its first run); failing_find links it into a case and sets what it does.
  FIND_STUB="$BATS_FILE_TMPDIR/find"
  export FIND_STUB
  {
    printf '#!/bin/sh\nset -f\nhas() { w=$1; shift; for a in "$@"; do [ "$a" != "$w" ] || return 0; done; return 1; }\n'
    printf 'for w in $FIND_STUB_WORDS; do has "$w" "$@" || exec %s "$@"; done\nexit $FIND_STUB_RC\n' "$(command -v find)"
  } > "$FIND_STUB"
  chmod +x "$FIND_STUB"
}
setup() { vbw_setup; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# lib SNIPPET: SNIPPET on a new clean copy $c with its tracking state $s. In it, unit CMD
# [PROGRAM] runs CMD in the copy as one unit and prints the files of its read list (unknown
# when it has none), and folders CMD [PROGRAM] the folders.
lib() {
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  vbw_kernel '. "$VBW_LIB/proofcopy.sh"; . "$VBW_LIB/reads.sh"; mkdir -p "$VBW_RUNTIME"
    proofcopy_create_slots 1; c=$PROOF_COPY; s=$(dirname "$c")/reads
    list() { reads_reset "$c" "$s" && (cd "$c" && sh -c "$1") > /dev/null && reads_collect "$c" "$s" "${2:-}"; }
    unit() { local l; l=$(list "$@") || { echo unknown; return 0; }; jq -c .files <<< "$l"; }
    folders() { local l; l=$(list "$@") || { echo unknown; return 0; }; jq -c "[.dirs[].path]" <<< "$l"; }
    '"$1"
}

# failing_find STATUS WORD...: a find that ends with STATUS, saying nothing, when its words
# hold every WORD.
failing_find() {
  local rc=$1
  shift
  mkdir -p "$TEST_ROOT/stub"
  ln -s "$FIND_STUB" "$TEST_ROOT/stub/find"
  FIND_STUB_RC=$rc FIND_STUB_WORDS="$*"
  export FIND_STUB_RC FIND_STUB_WORDS
}

@test "R328 safe: with more ignored files than one command line holds, the read list is whole" {
  fixture_copy lists
  # 10,000 names of 245 characters: over macOS's limit of 1 MB and Linux's usual 2 MB.
  run lib 'pad=$(printf "%0240d" 0)
    (cd "$c/data" && seq 10001 20000 | sed "s/\$/$pad/" | xargs touch) || exit 1
    unit "cat src/a.txt"
    unit "cat src/b.txt"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = $'["src/a.txt"]\n["src/b.txt"]' ] || { echo "$output"; false; }
}

@test "R328 safe: with too many ignored folders to name, the copy is walked whole: a write inside one still carries its list" {
  fixture_copy lists
  run lib 'pad=$(printf "%0240d" 0)
    (cd "$c" && mkdir many && seq 1001 1400 | sed "s/\$/$pad/; s/^/many\//" | xargs mkdir) || exit 1
    # Each is an ignored path of its own: many/ holds a tracked file.
    (cd "$c" && echo t > many/tracked.txt && git add -f many/tracked.txt && echo old > "many/1200$pad/out.js") || exit 1
    unit "cat src/a.txt > many/1200$pad/out.js"
    unit "cat many/1200$pad/out.js"
    [ "$(tr -dc "\000" < "$s/iprune" | wc -c | tr -d " ")" = 0 ] && echo "nothing pruned"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = $'["src/a.txt"]\n["src/a.txt"]\nnothing pruned' ] || { echo "$output"; false; }
}

@test "R328 safe: a walk that fails leaves the unit without a read list, and the units after it in that copy too" {
  fixture_copy lists
  # The walk for what was read: what the first unit wrote is then unknown, so the second,
  # which may read it, has no list either.
  failing_find 1 -prune -anewer
  run lib 'real=$PATH
    PATH="'"$TEST_ROOT"'/stub:$real"; hash -r; unit "cat src/a.txt > note.txt"
    PATH=$real; hash -r; unit "cat note.txt"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = $'unknown\nunknown' ] || { echo "$output"; false; }
}

@test "R328 safe: a search of the ignored folders that cannot start leaves the unit without a read list" {
  fixture_copy lists
  # 126: the words are too many for one command line.
  failing_find 126 -maxdepth -newer ./lib
  run lib 'PATH="'"$TEST_ROOT"'/stub:$PATH"; hash -r; unit "cat src/a.txt > lib/out.js"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = unknown ] || { echo "$output"; false; }
}

@test "R328 safe: a check whose read list could not be made runs again in the next proof" {
  fixture_copy proof
  failing_find 1 -prune -anewer
  # shellcheck disable=SC2030 # this run's alone
  PATH="$TEST_ROOT/stub:$PATH" vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.runs["check:C1"] | .status == "pass" and .reads == null' "$STORE" > /dev/null || { jq -c '.runs["check:C1"]' "$STORE"; false; }
  printf 'notes\n' > NOTES.md
  git add NOTES.md && git commit -q -m "docs: notes"
  : > "$RANLOG"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(sort "$RANLOG" | tr '\n' ' ')" = "C1 C2 " ] || { echo "ran: $(cat "$RANLOG")"; echo "$output"; false; }
}

@test "R328 safe: a check that reads a file another check rewrote in place in an ignored folder runs again when the writer's source changes" {
  fixture_copy proof
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.runs["check:C2"].reads | index("src/x.txt") != null' "$STORE" > /dev/null || { echo "C2 read what C1 wrote from src/x.txt and has no link to it:"; jq -c '.runs["check:C2"].reads' "$STORE"; false; }
  printf 'two\n' > src/x.txt
  git add src/x.txt && git commit -q -m "feat(shop): two"
  : > "$RANLOG"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(sort "$RANLOG" | tr '\n' ' ')" = "C1 C2 " ] || { echo "ran: $(cat "$RANLOG")"; echo "$output"; false; }
}

@test "R328 safe: a file one unit made in an ignored folder and another rewrote in place carries both lists" {
  fixture_copy lists
  # The folder's own time is set back between them, as if the first ran long before.
  run lib 'unit "cat src/a.txt > lib/made.js"
    touch -t 200001010000 "$c/lib"
    unit "cat src/b.txt > lib/made.js"
    unit "cat lib/made.js"
    unit "cat var/out.js"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = $'["src/a.txt"]\n["src/b.txt"]\n["src/a.txt","src/b.txt"]\n[]' ] || { echo "$output"; false; }
}

@test "R328 safe: a large ignored folder leaves the small ones beside it watched for in-place writes" {
  fixture_copy lists
  run lib '(cd "$c" && mkdir big && cd big && seq 1 "$((READS_WATCHED + 1))" | xargs touch) || exit 1
    unit "cat src/a.txt > lib/out.js; cat src/a.txt > var/out.js"
    unit "cat lib/out.js"
    unit "cat var/out.js"
    tr "\000" "\n" < "$s/ifiles"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = $'["src/a.txt"]\n["src/a.txt"]\n["src/a.txt"]\n./lib/out.js\n./var/out.js' ] || { echo "$output"; false; }
}

@test "R328 safe: a file rewritten in place in a large ignored folder and read later leaves that copy's checks to run again" {
  fixture_copy proof
  (cd lib && seq 1 2001 | xargs touch)
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '[.runs["check:C1", "check:C2"] | .status == "pass" and .reads == null] | all' "$STORE" > /dev/null || { jq -c '.runs | map_values({status, reads})' "$STORE"; false; }
  printf 'two\n' > src/x.txt
  git add src/x.txt && git commit -q -m "feat(shop): two"
  : > "$RANLOG"
  vbw_run prove
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(sort "$RANLOG" | tr '\n' ' ')" = "C1 C2 " ] || { echo "ran: $(cat "$RANLOG")"; echo "$output"; false; }
}

@test "R328 safe: in a large ignored folder only a file changed by no known unit and read since is a doubt" {
  fixture_copy lists
  run lib '(cd "$c" && mkdir big && cd big && seq 1 "$((READS_WATCHED + 1))" | xargs touch) || exit 1
    doubt() { if reads_doubt "$c" "$s"; then echo "$1: doubt"; else echo "$1: none"; fi; }
    unit "cat big/1 src/a.txt" > /dev/null; doubt "read, never changed"
    unit "cat src/a.txt > big/made" > /dev/null; unit "cat big/made" > /dev/null; doubt "made by a unit"
    touch -t 200001010000 "$c/big"
    unit "cat src/a.txt > big/2" > /dev/null; doubt "rewritten, never read"
    unit "cat big/2" > /dev/null; doubt "rewritten, then read"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = $'read, never changed: none\nmade by a unit: none\nrewritten, never read: none\nrewritten, then read: doubt' ] || { echo "$output"; false; }
}

@test "R330 own listing: a ./script whose echo expands a variable into a glob keeps its folder on the read list" {
  fixture_copy lists
  run lib 'folders "./glob.sh \"*\"" ./glob.sh'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = '["."]' ] || { echo "$output"; false; }
}

@test "R330 own listing: only a script that lists nothing counts as one" {
  fixture_copy lists
  # shellcheck disable=SC2016 # the scripts' own words
  printf '%s\n' 'echo $1' 'printf %s $X' 'echo "$@"' ': $1' 'echo +(a)' > lines
  run lib 'n=0
    while IFS= read -r l; do
      printf "#!/bin/sh\n%s\n" "$l" > one.sh
      ! reads_start_only one.sh || echo "counts as listing nothing: $l"
      n=$((n + 1))
    done < lines
    ! reads_start_only lister.sh || echo "counts as listing nothing: a script /bin/ls runs"
    reads_start_only plain.sh && echo "$n scripts, plain.sh still plain"'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = "5 scripts, plain.sh still plain" ] || { echo "$output"; false; }
}
