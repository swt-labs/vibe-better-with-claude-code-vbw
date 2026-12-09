# shellcheck shell=bash
# The plans-heavy twin (R329, T242): a record at VBW's own size and shape, the one
# whose kernel latency tests/timed-big-record.bats times for the contract, approve
# and prove steps of vbw next. Load after helper and fixture-helper:
#   load helper
#   load big-record-plans
#   setup_file() { fixture_build plans plans_twin_fixture; }
#
# Unlike the R149 twins (tests/big-record-helper.bash), whose bulk is long texts, the
# bulk here is what a working record keeps: many small entries. A shipped milestone
# M1 holds 300 requirements (two rules each), 750 checks, 250 phases with three done
# plans each (750 plans, each naming 40 files and three tasks) and 120 decisions; the
# active milestone M2 holds R301 to R303 from the spec. plans_doc is the vbw apply
# document for M2, with ids that cannot meet the history's.

# plans_project DIR: the plans-heavy project at DIR/project with space.
plans_project() {
  local dir="$1/project with space"
  mkdir -p "$dir"
  (
    cd "$dir" || exit 1
    vbw_git_project
    "$VBW" init > /dev/null || exit 1
    mkdir -p src tests
    printf 'echo ok\n' > tests/old.sh
    printf 'grep -qx a src/a.txt\n' > tests/a.sh
    printf 'grep -qx b src/b.txt\n' > tests/b.sh
    jq '
      "2026-01-01T00:00:00Z" as $at
      | [range(1; 301)] as $n
      | .milestone = {id: "M2", title: "New work", status: "active"}
      | .shipped = [{id: "M1", title: "Old work", at: $at}]
      | .requirements = [$n[] | {id: "R\(.)", text: "Old part \(.) works", proof: "auto", status: "proven", milestone: "M1",
                                  rules: [{text: "Old rule \(.).1", check: "C\(.)"}, {text: "Old rule \(.).2", check: "C\(300 + .)"}]}]
                        + [{id: "R301", text: "Part a works", proof: "auto", status: "open", milestone: "M2"},
                           {id: "R302", text: "Part b works", proof: "auto", status: "open", milestone: "M2"},
                           {id: "R303", text: "The pages feel calm", proof: "human", status: "open", milestone: "M2"}]
      | .checks = [range(1; 751) | {id: "C\(.)", req: "R\(((. - 1) % 300) + 1)", run: ["sh", "tests/old.sh"], files: ["tests/old.sh"]}]
      | .phases = [range(1; 251) | {id: "P\(.)", title: "Old phase \(.)", reqs: ["R\(((. - 1) % 300) + 1)"], milestone: "M1",
                                     goal: "Old goal \(.)", criteria: ["Old criterion \(.)"], tier: "standard",
                                     qa: {result: "pass", tier: "standard", tree: "0000000000000000000000000000000000000000", at: $at}}]
      | .plans = [range(1; 251) as $k | range(1; 4) as $j | {id: "P\($k).\($j)", phase: "P\($k)", title: "Old plan \($k).\($j)", reqs: ["R\(((($k - 1) % 300)) + 1)"],
                                          files: [range(0; 40) | "src/old/\($k)-\($j)/file-\(.)-with-a-realistic-length-name.txt"], after: [], status: "done", role: "dev",
                                          tasks: ["Old task \($k).\($j).1", "Old task \($k).\($j).2", "Old task \($k).\($j).3"]}]
      | .decisions = [range(1; 121) | {id: "D\(.)", text: "Old decision \(.)", at: $at}]
      | if has("protected") then .protected = ([.checks[]?.files // [] | .[]] | unique) | .schema = ([.schema, 4] | max) else . end' \
      .vbw/record.json > .vbw/runtime/fixture.json || exit 1
    # Written as a project restored from git would hold it, with no glance beside it.
    cat .vbw/runtime/fixture.json > .vbw/record.json
    rm -f .vbw/runtime/fixture.json .vbw/runtime/glance.json
    {
      printf '# Plans twin\n\n## Requirements\n\n'
      jq -r '.requirements[] | "- \(.id) [\(.proof)] \(.text)"' .vbw/record.json
    } > .vbw/spec.md
    git add -A && git commit -q -m "chore(test): plans twin fixture" || exit 1
  )
}

# plans_doc: the vbw apply document for the active milestone M2 of the plans-heavy twin.
plans_doc() {
  jq -nc '{
    phases: [{id: "P901", title: "Part a", reqs: ["R301"], goal: "Part a works", criteria: ["src/a.txt says a"], tier: "express"},
             {id: "P902", title: "Part b", reqs: ["R302", "R303"], goal: "Part b works", criteria: ["src/b.txt says b"], tier: "express"}],
    plans: [{id: "P901.1", phase: "P901", title: "Write a", reqs: ["R301"], files: ["src/a.txt"], after: [], role: "dev", tasks: ["write a", "check a", "note a"]},
            {id: "P902.1", phase: "P902", title: "Write b", reqs: ["R302", "R303"], files: ["src/b.txt"], after: [], role: "dev", tasks: ["write b", "check b", "note b"]}],
    checks: [{id: "C1001", req: "R301", run: ["sh", "tests/a.sh"], files: ["tests/a.sh"]},
             {id: "C1002", req: "R302", run: ["sh", "tests/b.sh"], files: ["tests/b.sh"]}],
    rules: [{req: "R301", text: "src/a.txt holds a", check: "C1001"},
            {req: "R302", text: "src/b.txt holds b", check: "C1002"}]}'
}

# plans_twin_fixture: a test root holding the plans-heavy project, for fixture_build in
# setup_file; sets PLANS to its folder. The record is checked to be the size R329 names.
plans_twin_fixture() {
  vbw_setup
  plans_project "$TEST_ROOT/plans twin"
  PLANS="$TEST_ROOT/plans twin/project with space"
  export PLANS
  jq -e '(.requirements | length) >= 300 and (.checks | length) >= 750 and (.plans | length) >= 750' "$PLANS/.vbw/record.json" > /dev/null \
    || { echo "the plans twin is smaller than R329 names"; return 1; }
}

# plans_at STEP: put the plans-heavy twin (PLANS) in the state of vbw next's STEP:
# contract (an unapproved contract whose check file is missing), approve (planned, not
# approved), replan (changed since its approval) or prove (approved and built).
plans_at() {
  local doc="$TEST_ROOT/plans-doc.json"
  case "$1" in
    contract) plans_doc | jq -c '.checks[1].files = ["tests/missing.sh"] | .checks[1].run = ["sh", "tests/missing.sh"]' > "$doc" ;;
    *) plans_doc > "$doc" ;;
  esac
  (cd "$PLANS" && "$VBW" apply < "$doc" > /dev/null) || { echo "the plans twin could not be planned"; return 1; }
  case "$1" in
    replan | prove) (cd "$PLANS" && "$VBW" approve > /dev/null) || { echo "the plans twin could not be approved"; return 1; } ;;
  esac
  if [ "$1" = replan ]; then
    jq -nc '{plans: [{id: "P902.2", phase: "P902", title: "Note b", reqs: ["R303"], files: ["src/b2.txt"], after: [], role: "dev", tasks: ["write b2", "check b2", "note b2"]}]}' > "$TEST_ROOT/plans-patch.json"
    (cd "$PLANS" && "$VBW" apply --patch < "$TEST_ROOT/plans-patch.json" > /dev/null) || { echo "the plans twin could not be changed"; return 1; }
  fi
  if [ "$1" = prove ]; then
    (
      cd "$PLANS" || exit 1
      printf 'a\n' > src/a.txt
      printf 'b\n' > src/b.txt
      VBW_SESSION_ID=s1 "$VBW" run start build P901.1 P902.1 > /dev/null
      "$VBW" commit P901.1 "feat(a): a" src/a.txt > /dev/null
      "$VBW" commit P902.1 "feat(b): b" src/b.txt > /dev/null
      "$VBW" plan "done" P901.1 > /dev/null
      "$VBW" plan "done" P902.1 > /dev/null
      VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
    ) || { echo "the plans twin's plans could not be built"; return 1; }
  fi
}
