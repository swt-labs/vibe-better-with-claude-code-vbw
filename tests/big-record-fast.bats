#!/usr/bin/env bats
# R249 (T229; docs/record.md): the kernel stays fast on a large record because it
# does less, not because it waits less: the validator runs once per record content
# (.vbw/runtime/validated.json keeps the digest of the last validated bytes beside
# the digest of the validator's own text, record.jq, record-schema.jq and
# interview.json; a record whose bytes match is not validated again, any other
# content is), the chat list is read and matched in one jq pass whatever its
# size, and vbw next --json and vbw status compute their fields in one jq pass
# over the record instead of one parse per field. The budgets themselves are the
# release run's (tests/timed-big-record.bats); here the shape of the work is
# pinned: how many times jq is started on the record. L1: the kernel on the R149
# twins (tests/big-record-helper.bash) with a jq on PATH that counts its calls.

load helper
load plugin-copy
load big-record-helper
load fixture-helper

setup_file() {
  fixture_build twins twin_fixture
  # The logging jq of shim is made once for the file (macOS checks a new executable on its
  # first run); it logs into the folder above the link it ran through (the test's TEST_ROOT).
  local real
  real=$(command -v jq)
  JQ_SHIM="$BATS_FILE_TMPDIR/jq"
  export JQ_SHIM
  cat > "$JQ_SHIM" << SH
#!/bin/bash
real='$real'; log=\${0%/*}/..; big=0; noinput=0; prog=0; files=0; stdin=0; args=()
ORIG=("\$@")
while [ \$# -gt 0 ]; do
  a=\$1; shift
  case "\$a" in
    --args | --jsonargs) break ;;
    --arg | --argjson | --slurpfile | --rawfile) shift 2 ;;
    --from-file) prog=1; shift ;;
    -L | --indent) shift ;;
    --null-input) noinput=1 ;;
    --*) ;;
    -) files=1; stdin=1 ;;
    -*) case "\$a" in *n*) noinput=1 ;; esac; case "\$a" in *f*) prog=1; shift ;; esac ;;
    *) if [ "\$prog" = 0 ]; then prog=1; else files=1; fi ;;
  esac
done
reads=0
if [ "\$noinput" = 0 ] && { [ "\$files" = 0 ] || [ "\$stdin" = 1 ]; }; then reads=1; fi
for a in "\${ORIG[@]}"; do
  if [ -p "\$a" ]; then f=\$(mktemp "\$log/shim-in/fd.XXXXXX"); cat "\$a" > "\$f"; a=\$f; fi
  if [ -f "\$a" ] && [ "\$(wc -c < "\$a")" -ge \${SHIM_BIG:-1048576} ]; then big=1; fi
  args+=("\$a")
done
line=\$(printf '%s' "\${ORIG[*]}" | tr '\n' ' ' | cut -c1-160)
printf '%s\n' "\$line" >> "\$log/calls.log"
case " \${ORIG[*]} " in *record.jq*) printf '%s\n' "\$line" >> "\$log/validator.log" ;; esac
if [ "\$reads" = 1 ] && [ ! -t 0 ]; then
  f=\$(mktemp "\$log/shim-in/in.XXXXXX"); cat > "\$f"
  [ "\$(wc -c < "\$f")" -lt \${SHIM_BIG:-1048576} ] || big=1
  [ "\$big" = 0 ] || printf '%s\n' "\$line" >> "\$log/big.log"
  exec "\$real" "\${args[@]}" < "\$f"
fi
[ "\$big" = 0 ] || printf '%s\n' "\$line" >> "\$log/big.log"
exec "\$real" "\${args[@]}"
SH
  chmod +x "$JQ_SHIM"
}
setup() {
  twin_copy twins
  DIGEST="$BIG/.vbw/runtime/validated.json"
}
teardown() {
  chmod -R u+w "$TEST_ROOT" 2> /dev/null || true
  vbw_teardown
}
teardown_file() { fixture_teardown; }

# A jq on PATH that logs each call before running the real one. Every call goes
# to calls.log. A call that reads a record-sized input (1 MB or more: the large
# twin's record is over 2 MB; nothing else in the project comes near) goes to
# big.log, a call that runs the validator (an argument naming record.jq) to
# validator.log. An input is sized without being read twice: a file argument by
# its size; a file argument that is a pipe (a process substitution) is drained
# into a file of the test, which the real jq then reads in its place; stdin is
# drained the same way only when jq would read it (no -n and no input file named,
# or - named), since a jq given a file never touches the stdin it inherits.
shim() {
  mkdir -p "$TEST_ROOT/shim" "$TEST_ROOT/shim-in"
  ln -sf "$JQ_SHIM" "$TEST_ROOT/shim/jq"
}

# counted CMD...: run vbw CMD in the large twin through the counting jq, with
# fresh logs. Sets OUT and CODE.
counted() {
  rm -f "$TEST_ROOT/calls.log" "$TEST_ROOT/big.log" "$TEST_ROOT/validator.log"
  CODE=0
  OUT=$(cd "$BIG" && PATH="$TEST_ROOT/shim:$PATH" "$VBW" "$@" < /dev/null 2>&1) || CODE=$?
}
calls() { [ -f "$TEST_ROOT/$1.log" ] && wc -l < "$TEST_ROOT/$1.log" | tr -d ' ' || echo 0; }

@test "R249 digest: a record read leaves .vbw/runtime/validated.json with the record's and the validator's digests; the unchanged record is not validated again; a record whose bytes changed is, and its output is the same" {
  shim
  [ ! -e "$DIGEST" ]
  counted show roadmap
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  [ "$(calls validator)" -ge 1 ] || { echo "the first read did not run the validator"; false; }
  jq -e '(.record | type == "string" and test("^[0-9a-f]{64}$")) and (.validator | type == "string" and test("^[0-9a-f]{64}$"))' "$DIGEST" \
    || { echo "no digest file: $(cat "$DIGEST" 2>&1)"; false; }
  local first="$OUT"
  counted show roadmap
  [ "$CODE" -eq 0 ] && [ "$OUT" = "$first" ] || { echo "$OUT"; false; }
  [ "$(calls validator)" -eq 0 ] || { echo "the unchanged record was validated again: $(cat "$TEST_ROOT/validator.log")"; false; }
  # The same content in other bytes (an older VBW's compact write) is another record.
  jq -c . "$BIG/.vbw/record.json" > "$TEST_ROOT/compact.json" && cp "$TEST_ROOT/compact.json" "$BIG/.vbw/record.json"
  counted show roadmap
  [ "$CODE" -eq 0 ] && [ "$OUT" = "$first" ] || { echo "$OUT"; false; }
  [ "$(calls validator)" -ge 1 ] || { echo "the rewritten record was not validated"; false; }
}

@test "R249 digest: a write validates only the record it writes: the record it starts from, named by the digest, is not validated again, and one the digest does not name still is" {
  shim
  counted show roadmap
  counted todo add "first"
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  [ "$(calls validator)" -eq 1 ] || { echo "the write validated $(calls validator) times:"; cat "$TEST_ROOT/validator.log"; false; }
  # A hand edit is any other bytes: the write refuses it as corrupt and leaves it as it is.
  jq '.milestone = "not an object"' "$BIG/.vbw/record.json" > "$TEST_ROOT/edited.json"
  cp "$TEST_ROOT/edited.json" "$BIG/.vbw/record.json"
  counted todo add "second"
  [ "$CODE" -eq 3 ] && [[ "$OUT" == *"record is corrupt"* ]] || { echo "exit $CODE: $OUT"; false; }
  cmp -s "$TEST_ROOT/edited.json" "$BIG/.vbw/record.json" || { echo "the corrupt record was written over"; false; }
}

@test "R249 digest: a hand edit after a warm digest is still refused as corrupt, and a newer schema still asks for a newer VBW" {
  (cd "$BIG" && "$VBW" show roadmap > /dev/null)
  [ -f "$DIGEST" ]
  jq '.plans[0].status = "nope"' "$BIG/.vbw/record.json" > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" "$BIG/.vbw/record.json"
  run bash -c 'cd "$1" && "$2" status' _ "$BIG" "$VBW"
  [ "$status" -eq 3 ] && [[ "$output" == *"corrupt"* ]] || { echo "$status: $output"; false; }
  cp "$TEST_ROOT/edit.json" "$TEST_ROOT/base.json"
  jq '.plans[0].status = "done" | .schema = 99' "$TEST_ROOT/base.json" > "$TEST_ROOT/edit.json" && cp "$TEST_ROOT/edit.json" "$BIG/.vbw/record.json"
  run bash -c 'cd "$1" && "$2" status' _ "$BIG" "$VBW"
  [ "$status" -eq 4 ] && [[ "$output" == *"needs a newer VBW"* && "$output" != *"corrupt"* ]] || { echo "$status: $output"; false; }
}

@test "R249 digest: the validator's own text is part of the digest: a changed record.jq, record-schema.jq or interview.json validates the unchanged record again" {
  shim
  vbw_plugin_copy "$TEST_ROOT/plugin" lib/record.jq lib/record-schema.jq lib/interview.json
  local copy="$TEST_ROOT/plugin/bin/vbw" f
  (cd "$BIG" && "$copy" show roadmap > /dev/null)
  for f in record.jq record-schema.jq interview.json; do
    rm -f "$TEST_ROOT/validator.log"
    (cd "$BIG" && PATH="$TEST_ROOT/shim:$PATH" "$copy" show roadmap < /dev/null > /dev/null)
    [ "$(calls validator)" -eq 0 ] || { echo "validated with nothing changed (before $f)"; false; }
    case "$f" in
      *.jq) printf '\n# changed\n' >> "$TEST_ROOT/plugin/lib/$f" ;;
      *) jq . "$TEST_ROOT/plugin/lib/$f" > "$TEST_ROOT/iv.json" && printf '\n' >> "$TEST_ROOT/iv.json" && cp "$TEST_ROOT/iv.json" "$TEST_ROOT/plugin/lib/$f" ;;
    esac
    rm -f "$TEST_ROOT/validator.log"
    run bash -c 'cd "$1" && PATH="$3:$PATH" "$2" show roadmap' _ "$BIG" "$copy" "$TEST_ROOT/shim"
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [ "$(calls validator)" -ge 1 ] || { echo "a changed $f did not validate the record again"; false; }
  done
}

@test "R249 digest: a runtime folder that cannot be written is never an error: the same output, exit 0, nothing on stderr, and the record is simply validated again" {
  [ "$(id -u)" -ne 0 ] || skip "root writes everywhere"
  shim
  local want
  want=$(cd "$BIG" && "$VBW" show roadmap 2>&1)
  rm -f "$DIGEST"
  chmod a-w "$BIG/.vbw/runtime"
  run bash -c 'cd "$1" && PATH="$3:$PATH" "$2" show roadmap 2> "$4"' _ "$BIG" "$VBW" "$TEST_ROOT/shim" "$TEST_ROOT/err"
  chmod u+w "$BIG/.vbw/runtime"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = "$want" ] || { echo "the output differs with a read-only runtime folder: $output"; false; }
  [ ! -s "$TEST_ROOT/err" ] || { echo "stderr: $(cat "$TEST_ROOT/err")"; false; }
  [ ! -e "$DIGEST" ]
  [ "$(calls validator)" -ge 1 ]
}

# registry N: Claude Code's list of chats with N entries whose cwd is the project
# at hand, every one still named by Claude Code (nameSource auto), plus three in
# other folders, as the sessions-helper writes them.
registry() {
  local dir="$CLAUDE_CONFIG_DIR/sessions" i
  rm -rf "$dir"
  mkdir -p "$dir"
  for i in $(seq 1 "$1"); do
    printf '{"sessionId": "sess-%s", "cwd": "%s/sub %s", "name": "Chat %s", "nameSource": "auto", "updatedAt": %s, "status": "idle"}\n' \
      "$i" "$PWD" "$i" "$i" "$((1792300000000 + i))" > "$dir/$((1000 + i)).json"
  done
  for i in 1 2 3; do
    printf '{"sessionId": "other-%s", "cwd": "%s/elsewhere %s", "name": "Other %s", "nameSource": "auto", "updatedAt": 1792300000000, "status": "idle"}\n' \
      "$i" "$TEST_ROOT" "$i" "$i" > "$dir/$((2000 + i)).json"
  done
}

# nexts N: a fresh project whose first vbw next, as the chat sess-1, reads a list
# of N entries on the project (the /rename hint, D444, looks at them all); prints
# the number of jq calls that vbw next made.
nexts() {
  mkdir -p "$TEST_ROOT/chats $1"
  (
    cd "$TEST_ROOT/chats $1" || exit 1
    vbw_git_project
    "$VBW" init > /dev/null
    registry "$1"
    rm -f "$TEST_ROOT/calls.log"
    PATH="$TEST_ROOT/shim:$PATH" VBW_SESSION_ID=sess-1 "$VBW" next --json > "$TEST_ROOT/next.out" 2>&1 < /dev/null || { cat "$TEST_ROOT/next.out"; exit 1; }
    jq -e '.rename_hint | type == "string" and test("/rename")' "$TEST_ROOT/next.out" > /dev/null || { echo "no /rename hint with $1 chats on the project:"; cat "$TEST_ROOT/next.out"; exit 1; }
  ) || return 1
  calls calls
}

@test "R249 chat list: the chat list is read and matched in one jq pass: vbw next on a list of 500 chats of the project starts jq as many times as on a list of 5" {
  shim
  local few many
  few=$(nexts 5) || { echo "$few"; false; }
  many=$(nexts 500) || { echo "$many"; false; }
  [ "$few" -gt 0 ]
  [ "$many" -eq "$few" ] || { echo "jq ran $many times for 500 chats and $few times for 5: the lookup runs jq per entry"; false; }
}

@test "R249 one pass: after a warm digest, vbw next --json and vbw status each read the record through at most two record-sized jq calls" {
  shim
  (cd "$BIG" && "$VBW" status > /dev/null)
  counted next --json
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  printf '%s' "$OUT" | jq -e '.action | type == "string"' > /dev/null || { echo "$OUT"; false; }
  [ "$(calls big)" -le 2 ] || { echo "vbw next --json parsed the record $(calls big) times:"; cat "$TEST_ROOT/big.log"; false; }
  counted status
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  [ "$(calls big)" -le 2 ] || { echo "vbw status parsed the record $(calls big) times:"; cat "$TEST_ROOT/big.log"; false; }
}

@test "R249 one pass: what the pass answers is what the record says: with the contract planned and approved, both twins give the same status and next answer, the build step of the two plans and the next free phase number" {
  twin_doc > "$TEST_ROOT/doc.json"
  TWIN_IN="$TEST_ROOT/doc.json" twin_step apply
  twin_step approve
  twin_step next --json
  twin_step status
  twin_step status --json
  local out
  out=$(cd "$BIG" && "$VBW" next --json < /dev/null)
  printf '%s' "$out" | jq -e '.action == "build" and .detail.plans == ["P51.1", "P52.1"] and .next_phase == 53 and .step.kind == "build"' > /dev/null \
    || { echo "the large twin does not answer build for P51.1 and P52.1 with phase 53 next: $out"; false; }
}

@test "R249 chat list: two chats of the project give the rename hint, one chat gives none" {
  shim
  local out
  mkdir -p "$TEST_ROOT/two chats"
  (
    cd "$TEST_ROOT/two chats" || exit 1
    vbw_git_project
    "$VBW" init > /dev/null
    registry 2
    VBW_SESSION_ID=sess-1 "$VBW" next --json < /dev/null | jq -e '.rename_hint | type == "string"' > /dev/null
  ) || { echo "no hint with two chats on the project"; false; }
  mkdir -p "$TEST_ROOT/one chat"
  out=$(
    cd "$TEST_ROOT/one chat" || exit 1
    vbw_git_project
    "$VBW" init > /dev/null
    registry 1
    VBW_SESSION_ID=sess-1 "$VBW" next --json < /dev/null
  )
  printf '%s' "$out" | jq -e '.rename_hint == null' > /dev/null || { echo "hint with one chat: $out"; false; }
}

# kept_bulk: put the large twin's bulk where the working record keeps it (the files of its
# plans, the evidence's output), not in finished history, which the working record drops.
kept_bulk() {
  jq -c --arg pad "$(printf '%60s' '' | tr ' ' x)" '.plans |= map(.files += [range(0; 250) | "src/bulk/\(.)-\($pad)"])' \
    "$BIG/.vbw/record.json" > "$TEST_ROOT/bulk.json"
  cp "$TEST_ROOT/bulk.json" "$BIG/.vbw/record.json"
  rm -f "$BIG/.vbw/runtime/glance.json" "$BIG/.vbw/runtime/validated.json"
}

@test "R249 one pass: with the bulk in what the working record keeps, not in finished history, vbw next --json and vbw status each still read a working-record-sized input (100 KB or more) in at most two jq calls" {
  shim
  kept_bulk
  # The contract planned and approved, as a build is: the state vbw next answers most often.
  twin_doc > "$TEST_ROOT/doc.json"
  (cd "$BIG" && "$VBW" apply < "$TEST_ROOT/doc.json" > /dev/null && "$VBW" approve > /dev/null && "$VBW" status > /dev/null) || { echo "the large twin could not be planned and approved"; false; }
  export SHIM_BIG=100000
  [ "$(wc -c < "$BIG/.vbw/record.json")" -gt 1000000 ]
  counted next --json
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  printf '%s' "$OUT" | jq -e '.action | type == "string"' > /dev/null || { echo "$OUT"; false; }
  [ "$(calls big)" -le 2 ] || { echo "vbw next --json parsed a record-sized input $(calls big) times:"; cat "$TEST_ROOT/big.log"; false; }
  counted status
  [ "$CODE" -eq 0 ] || { echo "$OUT"; false; }
  [ "$(calls big)" -le 2 ] || { echo "vbw status parsed a record-sized input $(calls big) times:"; cat "$TEST_ROOT/big.log"; false; }
}

# R329 (T242): on the large twin, vbw next answers the contract, approve and prove
# steps from one read of the record, as it answers the build step (R249): the replan
# note (step_replan_say), the approval problems (approve_problems) and the proof plan
# (step_proof_plan) work from that one read. The bulk sits where the working record
# keeps it (kept_bulk: the plans-heavy shape of VBW's own record), and an input of
# 100 KB or more counts as record-sized. After a warm digest, each answer reads the
# record through at most two record-sized jq calls (the pass and the decision, as
# R249's one-pass case counts them). The answers themselves are the R149 twin
# comparisons' (big-record.bats); the budgets are the release run's
# (tests/timed-big-record.bats, the plans-heavy twin).

# one_read ACTION: after a warm digest, vbw next --json on the large twin answers ACTION
# through at most two record-sized jq calls.
one_read() {
  (cd "$BIG" && "$VBW" status > /dev/null 2>&1 < /dev/null) || true
  counted next --json
  [ "$CODE" -eq 0 ] || { echo "$OUT"; return 1; }
  printf '%s' "$OUT" | jq -e --arg a "$1" '.action == $a' > /dev/null || { echo "not the $1 step: $(printf '%s' "$OUT" | jq -c '{action, instruction}')"; return 1; }
  [ "$(calls big)" -le 2 ] || { echo "vbw next --json parsed the record $(calls big) times for the $1 step:"; cat "$TEST_ROOT/big.log"; return 1; }
}

@test "R329 one read: an unapproved contract whose check file is missing (the contract step) is answered from one read of the large record" {
  shim
  kept_bulk
  export SHIM_BIG=100000
  twin_doc | jq -c '.checks[1].files = ["tests/missing.sh"] | .checks[1].run = ["sh", "tests/missing.sh"]' > "$TEST_ROOT/doc.json"
  (cd "$BIG" && "$VBW" apply < "$TEST_ROOT/doc.json" > /dev/null) || { echo "the large twin could not be planned"; false; }
  one_read contract
}

@test "R329 one read: a contract planned and not approved (the approve step) is answered from one read of the large record" {
  shim
  kept_bulk
  export SHIM_BIG=100000
  twin_doc > "$TEST_ROOT/doc.json"
  (cd "$BIG" && "$VBW" apply < "$TEST_ROOT/doc.json" > /dev/null) || { echo "the large twin could not be planned"; false; }
  one_read approve
}

@test "R329 one read: a contract changed since its approval (the approve step with the replan note) is answered from one read of the large record" {
  shim
  kept_bulk
  export SHIM_BIG=100000
  twin_doc > "$TEST_ROOT/doc.json"
  (cd "$BIG" && "$VBW" apply < "$TEST_ROOT/doc.json" > /dev/null && "$VBW" approve > /dev/null) || { echo "the large twin could not be planned and approved"; false; }
  jq -nc '{plans: [{id: "P52.2", phase: "P52", title: "Note b", reqs: ["R53"], files: ["src/b2.txt"], after: [], role: "dev", tasks: ["write b2", "check b2", "note b2"]}]}' > "$TEST_ROOT/patch.json"
  (cd "$BIG" && "$VBW" apply --patch < "$TEST_ROOT/patch.json" > /dev/null) || { echo "the large twin could not be changed"; false; }
  one_read approve
}

@test "R329 one read: an approved contract whose plans are built (the prove step) is answered from one read of the large record" {
  shim
  kept_bulk
  export SHIM_BIG=100000
  twin_doc > "$TEST_ROOT/doc.json"
  (cd "$BIG" && "$VBW" apply < "$TEST_ROOT/doc.json" > /dev/null && "$VBW" approve > /dev/null) || { echo "the large twin could not be planned and approved"; false; }
  (
    cd "$BIG" || exit 1
    printf 'a\n' > src/a.txt
    printf 'b\n' > src/b.txt
    VBW_SESSION_ID=s1 "$VBW" run start build P51.1 P52.1 > /dev/null
    "$VBW" commit P51.1 "feat(a): a" src/a.txt > /dev/null
    "$VBW" commit P52.1 "feat(b): b" src/b.txt > /dev/null
    "$VBW" plan "done" P51.1 > /dev/null
    "$VBW" plan "done" P52.1 > /dev/null
    VBW_SESSION_ID=s1 "$VBW" run end > /dev/null
  ) || { echo "the large twin's plans could not be built"; false; }
  one_read prove
}

# R329 (the plans-heavy twin's budget, tests/timed-big-record.bats): the stack packs of the plans
# (next_decide's plan_packs) are matched with expressions built once per answer, never once per plan:
# the time on 750 plans of 40 files is the release run's, the shape that keeps it is pinned here by
# how many times the pattern expressions are built (counted through jq's debug).
@test "R329 packs: the pack expressions are built once per answer: as many times for 300 plans as for 3, and each plan gets the packs its files match" {
  local defs mf n3 n300 rep
  defs=$(sed -n "/^NEXT_PACKS_DEFS='/,/^'\$/p" "$PLUGIN_ROOT/lib/cmd-next.sh" | sed "1s/^NEXT_PACKS_DEFS='//" | sed '$d')
  [ -n "$defs" ] || { echo "no NEXT_PACKS_DEFS in lib/cmd-next.sh"; false; }
  rep='def pack_rx: debug("rx") | '
  defs=${defs/def pack_rx: /"$rep"}
  mf='[{"name": "a", "patterns": ["*.sh", "tests/*.bats"]}, {"name": "b", "patterns": ["Cargo.toml"]}]'
  built() {
    jq -nc --argjson mf "$mf" --argjson n "$1" "$defs"'{plans: ([range(0; $n) | {id: "P\(.)", phase: "P", files: ["x/\(.).sh", "tests/\(.).bats"]}] + [{id: "PB", phase: "P", files: ["crates/Cargo.toml"]}, {id: "PN", phase: "P", files: ["README.md"]}])} | plan_packs' 2> "$TEST_ROOT/rx.log" > "$TEST_ROOT/packs.out"
    grep -c rx "$TEST_ROOT/rx.log"
  }
  n3=$(built 3)
  cp "$TEST_ROOT/packs.out" "$TEST_ROOT/packs3.out"
  n300=$(built 300)
  [ "$n3" -gt 0 ] || { echo "no pattern expression was built"; false; }
  [ "$n300" -eq "$n3" ] || { echo "the pattern expressions were built $n300 times for 300 plans and $n3 times for 3"; false; }
  jq -e '(.[0].p == ["a"]) and (map(select(.id == "PB")) | .[0].p == ["b"]) and (map(.id) | index("PN") | not) and length == 4' "$TEST_ROOT/packs3.out" > /dev/null \
    || { echo "the plans' packs are not the ones their files match:"; cat "$TEST_ROOT/packs3.out"; false; }
}

# R367 (T376): vbw next --json on the plans-heavy twin answered the approve step with its replan
# note in about 1.19 s on the nominal Mac and in 1714 and 1706 ms on GitHub's macOS runners, over
# its 1.5 s (tests/timed-big-record.bats). The kernel's own time split (R361) put 94% of it in
# child processes: the two record-sized jq passes (about 0.54 s) and about 47 small jq starts
# (about 0.45 s), and a runner starts processes slowest (D915). The cut is fewer processes: after
# a warm digest, vbw next --json starts jq at most 20 times for the approve step, with and without
# the replan note (46 and 49 before), and still reads the record through at most two record-sized
# calls (R329).

# starts ACTION: after a warm digest, vbw next --json answers ACTION in at most 20 jq starts, at most
# two of them record-sized.
starts() {
  (cd "$BIG" && "$VBW" status > /dev/null 2>&1 < /dev/null) || true
  counted next --json
  [ "$CODE" -eq 0 ] || { echo "$OUT"; return 1; }
  printf '%s' "$OUT" | jq -e --arg a "$1" '.action == $a' > /dev/null || { echo "not the $1 step: $(printf '%s' "$OUT" | jq -c '{action, instruction}')"; return 1; }
  [ "$(calls calls)" -le 20 ] || { echo "vbw next --json started jq $(calls calls) times for the $1 step:"; cat "$TEST_ROOT/calls.log"; return 1; }
  [ "$(calls big)" -le 2 ] || { echo "vbw next --json parsed the record $(calls big) times for the $1 step:"; cat "$TEST_ROOT/big.log"; return 1; }
}

@test "R367 starts: the approve step, with and without the replan note, is answered on the large twin with at most 20 jq starts, two of them record-sized at most" {
  shim
  kept_bulk
  export SHIM_BIG=100000
  twin_doc > "$TEST_ROOT/doc.json"
  (cd "$BIG" && "$VBW" apply < "$TEST_ROOT/doc.json" > /dev/null) || { echo "the large twin could not be planned"; false; }
  starts approve
  (cd "$BIG" && "$VBW" approve > /dev/null) || { echo "the large twin could not be approved"; false; }
  jq -nc '{plans: [{id: "P52.2", phase: "P52", title: "Note b", reqs: ["R53"], files: ["src/b2.txt"], after: [], role: "dev", tasks: ["write b2", "check b2", "note b2"]}]}' > "$TEST_ROOT/patch.json"
  (cd "$BIG" && "$VBW" apply --patch < "$TEST_ROOT/patch.json" > /dev/null) || { echo "the large twin could not be changed"; false; }
  starts approve
  printf '%s' "$OUT" | jq -e '.detail.changed == true' > /dev/null || { echo "not the approve step of a changed contract: $(printf '%s' "$OUT" | jq -c .detail)"; false; }
}
