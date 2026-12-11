#!/usr/bin/env bats
# R328 (T219; docs/proof.md, What a run reads): the record of what each proof unit
# read costs per unit about the same however many git-ignored entries the project
# has. The per-unit tracking (the access-time reset before a unit and the walks
# after it) never lists an ignored folder the unit did not list itself, while
# reuse stays as it is in 2.1.37: an ignored file is not on a read list (a change to
# one runs nothing again; a proof with nothing committed runs everything), so a
# check is reused when an ignored file changes and nothing it read did; a
# file a unit writes inside an ignored folder carries its read list to a later
# reader (written.json); build output is removed before the next unit, inside
# ignored folders too; the kept copy's refresh still finds what units wrote in
# ignored paths (C1 fails when the next proof's copy still holds what C5 wrote).
# The cost itself is the release run's (tests/timed-reads-ignored.bats,
# 50,000 ignored entries). L1: real vbw prove runs, one check at a time in one copy,
# on a project with an ignored node_modules; each check logs its runs to $RANLOG.
#
# How a listing is seen: listing a folder moves its access time. C1 sets the access
# time of the ignored folder node_modules/deep/a/b back to 2000 and lists nothing;
# C2, run next in the same copy, passes only while that time is still old, so it
# fails when the tracking after C1 or before C2 walked into the folder.

load helper
load fixture-helper

ignored_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf 'node_modules/\n' > .gitignore
  mkdir -p src tests node_modules/pkg node_modules/other node_modules/deep/a/b
  printf 'v1\n' > node_modules/pkg/index.js
  printf 'o1\n' > node_modules/other/x.js
  printf 'd\n' > node_modules/deep/a/b/f.js
  printf 'paid\n' > src/pay.txt
  cat > tests/setback.sh << 'SH'
echo C1 >> "$RANLOG"
grep -q . src/pay.txt
[ ! -e node_modules/.cache/made.txt ] || { echo "the refresh left node_modules/.cache/made.txt, which C5 wrote"; exit 1; }
touch -a -t 200001010000 node_modules/deep/a/b
SH
  cat > tests/untouched.sh << 'SH'
echo C2 >> "$RANLOG"
grep -q . src/pay.txt
[ -n "$(find node_modules/deep/a/b -maxdepth 0 -atime +1000)" ] || { echo "node_modules/deep/a/b was listed after C1 set it back"; exit 1; }
SH
  # C3 reads an ignored file; C4 reads only a tracked one.
  printf 'echo C3 >> "$RANLOG"\ncat node_modules/pkg/index.js > /dev/null\n' > tests/reader.sh
  printf 'echo C4 >> "$RANLOG"\ngrep -q . src/pay.txt\n' > tests/plain.sh
  # C5 writes a file inside an ignored folder after reading src/pay.txt; C6 reads that file.
  # C7 writes build output inside an ignored folder; C8 fails when it is still there.
  printf 'echo C5 >> "$RANLOG"\nmkdir -p node_modules/.cache\ncat src/pay.txt > node_modules/.cache/made.txt\n' > tests/writer.sh
  printf 'echo C6 >> "$RANLOG"\n[ ! -f node_modules/.cache/made.txt ] || cat node_modules/.cache/made.txt > /dev/null\n' > tests/later.sh
  printf 'echo C7 >> "$RANLOG"\nmkdir -p node_modules/pkg/dist\necho out > node_modules/pkg/dist/out.js\n' > tests/build.sh
  printf 'echo C8 >> "$RANLOG"\n[ ! -e node_modules/pkg/dist/out.js ]\n' > tests/clean.sh
  export RANLOG="$TEST_ROOT/ran.log"
  : > "$RANLOG"
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  edit_record '.checks = [{id:"C1", req:"R1", run:["sh","tests/setback.sh"], files:["tests/setback.sh"]},
      {id:"C2", req:"R1", run:["sh","tests/untouched.sh"], files:["tests/untouched.sh"]},
      {id:"C3", req:"R1", run:["sh","tests/reader.sh"], files:["tests/reader.sh"]},
      {id:"C4", req:"R1", run:["sh","tests/plain.sh"], files:["tests/plain.sh"]},
      {id:"C5", req:"R1", run:["sh","tests/writer.sh"], files:["tests/writer.sh"]},
      {id:"C6", req:"R1", run:["sh","tests/later.sh"], files:["tests/later.sh"]},
      {id:"C7", req:"R1", run:["sh","tests/build.sh"], files:["tests/build.sh"]},
      {id:"C8", req:"R1", run:["sh","tests/clean.sh"], files:["tests/clean.sh"]}]
    | .commands = {}
    | .phases = [{id:"P1", title:"Shop", reqs:["R1"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Shop", reqs:["R1"], files:["src/pay.txt"], after:[], status:"done"}]'
  git add -A && git commit -q -m "chore(vbw): plan"
  "$VBW" approve > /dev/null
  # One check at a time, so every check runs in the same copy, in the record's order.
  "$VBW" config set check_jobs 1 > /dev/null
  STORE="$(git rev-parse --path-format=absolute --git-common-dir)/vbw/runs.json"
  export STORE
  "$VBW" prove > /dev/null 2>&1 || true
  : > "$RANLOG"
}

setup_file() { fixture_build ignored ignored_project; }
setup() { fixture_copy ignored; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

edit_record() {
  jq "$1 | del(.requirements[]?.rules) | if has(\"protected\") then .protected = ([.checks[]?.files // [] | .[]] | unique) | .schema = ([.schema, 4] | max) else . end" .vbw/record.json > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" .vbw/record.json
}

ran() { sort "$RANLOG" | tr '\n' ' '; }
line() { printf '%s\n' "$output" | grep -E "^ +$1 " || true; }
commit() { git add -A && git commit -q -m "$1"; }

@test "R328 cost: the tracking around a unit lists no ignored folder the unit did not list" {
  printf 'paid again\n' > src/pay.txt
  commit "feat(shop): pay again"
  vbw_run prove
  jq -e '.runs["check:C1"].status == "pass"' "$STORE" > /dev/null || { echo "the refresh did not remove what C5 wrote in node_modules"; jq -c '.runs["check:C1"] | {status, tail}' "$STORE"; false; }
  jq -e '.runs["check:C2"].status == "pass"' "$STORE" > /dev/null || { echo "$output"; jq -c '.runs["check:C2"] | {status, tail}' "$STORE"; false; }
}

@test "R328 safe: a check is reused when an ignored file it did not read changes" {
  printf 'o2\n' > node_modules/other/x.js
  printf 'notes\n' > NOTES.md
  commit "docs: notes"
  : > "$RANLOG"
  vbw_run prove
  ! grep -qx C3 "$RANLOG" || { echo "C3 ran again for an ignored file it never read: $(ran)"; echo "$output"; false; }
}

@test "R328 safe: a file a unit writes inside an ignored folder carries its read list to the unit that reads it" {
  jq -e '.runs["check:C6"].reads | index("src/pay.txt") != null' "$STORE" > /dev/null \
    || { echo "C6 read the file C5 wrote from src/pay.txt and did not inherit C5's read list:"; jq -c '.runs["check:C6"] | {reads}' "$STORE"; false; }
}

@test "R328 safe: build output a unit writes inside an ignored folder is gone before the next unit" {
  jq -e '.runs["check:C8"].status == "pass"' "$STORE" > /dev/null || { jq -c '.runs["check:C8"] | {status, tail}' "$STORE"; false; }
}

@test "R328 safe: the kept copy's refresh removes what a unit wrote in an ignored folder before the next proof's first unit" {
  # The fixture holds no kept copy, so two proofs in a row: the first leaves its copy with what C5
  # wrote, the second claims it and C1, its first unit, fails while node_modules/.cache/made.txt is there.
  printf 'paid again\n' > src/pay.txt
  commit "feat(shop): pay again"
  vbw_run prove
  jq -e '.runs["check:C5"].status == "pass"' "$STORE" > /dev/null || { echo "$output"; false; }
  printf 'paid once more\n' > src/pay.txt
  commit "feat(shop): pay once more"
  vbw_run prove
  jq -e '.evidence.own.copy_slots | .claimed == 1 and .made == 0' .vbw/record.json > /dev/null || { jq -c .evidence.own .vbw/record.json; echo "the second proof did not claim the kept copy"; false; }
  jq -e '.runs["check:C1"].status == "pass"' "$STORE" > /dev/null || { echo "the refresh left what C5 wrote in node_modules"; jq -c '.runs["check:C1"] | {status, tail}' "$STORE"; false; }
}
