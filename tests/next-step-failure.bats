#!/usr/bin/env bats
# R310 (T297): vbw next never answers on a step it could not finish. When QA's
# fingerprints cannot be made (qa_digests, plugin/lib/qa-inputs.sh) or the answer
# itself cannot be worked out, vbw next exits non-zero with the reason on stderr,
# prints no answer and leaves .vbw/runtime/next.json as it was; vbw status and vbw qa
# stop with the same reason, and qa_state and qa_combined pass the failure on. Only
# the road's inputs turn a failed judgment into '{}', as designed. A hashing step is
# made to fail by a sha256sum (and shasum) on PATH that refuses inside QA's
# temporary folder; the answer step by a jq on PATH that refuses next.jq's program.
# L1: the kernel on a project with two built and proven phases.

load helper
load qa-recheck-helper
load fixture-helper

setup_file() {
  fixture_build p2 qa_project 2
  # The shims are made once for the file (macOS checks a new executable on its first
  # run); a case links in the ones it needs.
  SHIMS="$BATS_FILE_TMPDIR/shims"
  export SHIMS
  mkdir -p "$SHIMS"
  local p real jq
  jq=$(command -v jq)
  # sha256sum and shasum that refuse inside QA's temporary folders (.vbw/runtime/qa.*)
  # and hash as usual everywhere else.
  for p in sha256sum shasum; do
    real=$(command -v "$p") || real=''
    {
      printf '#!/bin/sh\ncase "$PWD" in */.vbw/runtime/qa.*) echo "%s: forced failure" >&2; exit 1 ;; esac\n' "$p"
      if [ -n "$real" ]; then
        printf 'exec "%s" "$@"\n' "$real"
      else
        printf 'exec "%s" -a 256 "$@"\n' "$(command -v shasum)"
      fi
    } > "$SHIMS/$p"
  done
  # A jq that refuses the one program that holds next.jq.
  printf '#!/bin/sh\nfor a; do case "$a" in *"def next_prog:"*) echo "jq: forced failure of the answer" >&2; exit 5 ;; esac; done\nexec "%s" "$@"\n' "$jq" > "$SHIMS/jq-answer"
  # A jq that makes next.jq's program raise its own error, which the program catches.
  printf '#!/bin/bash\nargs=()\nfor a; do args+=("${a/def next_prog:/def next_prog: error(\\"forced judgment error\\") |}"); done\nexec "%s" "${args[@]}"\n' "$jq" > "$SHIMS/jq-judgment"
  # Two jqs that refuse any call whose arguments hold a pattern (fail_jq_on).
  printf '#!/bin/sh\nfor a; do case "$a" in *"%s"*) echo "%s" >&2; exit 5 ;; esac; done\nexec "%s" "$@"\n' "tracked: length" "jq: forced failure of the counts" "$jq" > "$SHIMS/jq-counts"
  printf '#!/bin/sh\nfor a; do case "$a" in *"%s"*) echo "%s" >&2; exit 5 ;; esac; done\nexec "%s" "$@"\n' ".lease.session // empty" "jq: forced failure of the holder" "$jq" > "$SHIMS/jq-holder"
  # A jq that refuses QA's current fingerprints (qa_combined's last step).
  printf '#!/bin/sh\nfor a; do case "$a" in *"%s"*) echo "%s" >&2; exit 5 ;; esac; done\nexec "%s" "$@"\n' "map_values(.combined)" "jq: forced failure of the fingerprints" "$jq" > "$SHIMS/jq-combined"
  # A jq that refuses the extraction of QA's listing.
  printf '#!/bin/sh\nif [ "$1" = -r ] && [ "$2" = ".[]" ]; then echo "jq: forced failure of the listing" >&2; exit 5; fi\nexec "%s" "$@"\n' "$jq" > "$SHIMS/jq-listing"
  chmod +x "$SHIMS"/*
}
setup() {
  fixture_copy p2
  SHIM="$TEST_ROOT/shim"
  mkdir -p "$SHIM"
}
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# hash_fails: sha256sum and shasum on $SHIM refuse inside QA's temporary folders
# (.vbw/runtime/qa.*) and hash as usual everywhere else.
hash_fails() {
  ln -s "$SHIMS/sha256sum" "$SHIM/sha256sum"
  ln -s "$SHIMS/shasum" "$SHIM/shasum"
}

# answer_fails: jq on $SHIM refuses the one program that holds next.jq.
answer_fails() {
  ln -s "$SHIMS/jq-answer" "$SHIM/jq"
}

# next_fails: vbw next --json with $SHIM first on PATH stops: non-zero, nothing on
# stdout, stderr holding $1, next.json unchanged.
next_fails() {
  local before rc=0
  "$VBW" next --json < /dev/null > /dev/null
  [ -f .vbw/runtime/next.json ] || { echo "vbw next wrote no next.json"; return 1; }
  before=$(cksum < .vbw/runtime/next.json)
  PATH="$SHIM:$PATH" "$VBW" next --json < /dev/null > "$TEST_ROOT/out" 2> "$TEST_ROOT/err" || rc=$?
  cat "$TEST_ROOT/err"
  [ "$rc" -ne 0 ] || { echo "vbw next exited 0 with: $(cat "$TEST_ROOT/out")"; return 1; }
  [ ! -s "$TEST_ROOT/out" ] || { echo "vbw next printed an answer: $(cat "$TEST_ROOT/out")"; return 1; }
  grep -qF -- "$1" "$TEST_ROOT/err" || { echo "the reason '$1' is not on stderr"; return 1; }
  [ "$(cksum < .vbw/runtime/next.json)" = "$before" ] || { echo "next.json changed"; return 1; }
}

@test "R310 guard: qa_digests expands no array unguarded, as bash 3.2 under set -u stops on an empty one" {
  local body bad
  body=$(sed -n '/^qa_digests() {/,/^}/p' "$PLUGIN_ROOT/lib/qa-inputs.sh")
  [ -n "$body" ]
  bad=$(printf '%s\n' "$body" | grep -nE '(^|[^+])"\$\{[A-Za-z_][A-Za-z0-9_]*\[@\]\}"' || true)
  [ -z "$bad" ] || { echo "unguarded expansions in qa_digests:"; echo "$bad"; false; }
}

@test "R310 hashing: when QA's inputs cannot be hashed, vbw next exits non-zero with the reason, prints no answer and leaves next.json as it was" {
  hash_fails
  next_fails "vbw: cannot hash QA's inputs"
}

@test "R310 answer: when the answer cannot be worked out, vbw next exits non-zero with the reason, prints no answer and leaves next.json as it was" {
  answer_fails
  next_fails "jq: forced failure of the answer"
}

@test "R310 answer error: an answer the judgment itself refuses (next.jq raises an error) stops vbw next with that reason and no answer" {
  # A jq on $SHIM that makes next.jq's program raise its own error, which the program catches.
  ln -s "$SHIMS/jq-judgment" "$SHIM/jq"
  next_fails "forced judgment error"
}

@test "R310 status: when QA's inputs cannot be hashed, vbw status exits non-zero with the reason instead of a status built on empty fingerprints" {
  hash_fails
  local rc=0
  PATH="$SHIM:$PATH" "$VBW" status < /dev/null > "$TEST_ROOT/out" 2> "$TEST_ROOT/err" || rc=$?
  cat "$TEST_ROOT/out" "$TEST_ROOT/err"
  [ "$rc" -ne 0 ]
  grep -qF "vbw: cannot hash QA's inputs" "$TEST_ROOT/err"
}

@test "R310 qa: when QA's inputs cannot be hashed, vbw qa record stops with that reason, never 'is not a phase of the active milestone', and records nothing" {
  hash_fails
  local rc=0 before
  before=$(cksum < .vbw/record.json)
  PATH="$SHIM:$PATH" "$VBW" qa record P1 pass standard < /dev/null > "$TEST_ROOT/out" 2> "$TEST_ROOT/err" || rc=$?
  cat "$TEST_ROOT/out" "$TEST_ROOT/err"
  [ "$rc" -ne 0 ]
  grep -qF "vbw: cannot hash QA's inputs" "$TEST_ROOT/err"
  [ "$(grep -cF 'is not a phase of the active milestone' "$TEST_ROOT/err")" = 0 ]
  [ "$(cksum < .vbw/record.json)" = "$before" ]
}

@test "R310 callers: qa_state and qa_combined pass a hashing failure on to their callers" {
  hash_fails
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  PATH="$SHIM:$PATH" run vbw_kernel '. "$VBW_LIB/cmd-next.sh"; r=$(cat "$VBW_RECORD")
    if qa_state "$r" > /dev/null 2>&1; then echo "qa_state answered"; fi
    if qa_combined "$r" > /dev/null 2>&1; then echo "qa_combined answered"; fi
    echo end'
  [ "$output" = end ] || { echo "$output"; false; }
}

@test "R310 road: the road's input still turns a failed judgment into {}, and no other caller of the judgment turns a failure into an answer" {
  hash_fails
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  PATH="$SHIM:$PATH" run vbw_kernel '. "$VBW_LIB/cmd-next.sh"; next_prepare; next_road_input'
  [ "$status" -eq 0 ] && [ "$output" = '{}' ] || { echo "status $status: $output"; false; }
  # Every call of next_decide or next_answer either stops on a failure (exit, return or
  # a kept status) or is one of the road's two inputs.
  run sh -c 'cd "$1" && awk '\''
    /^[A-Za-z_][A-Za-z0-9_]*\(\) *\{/ { f = $1; sub(/\(\).*/, "", f) }
    /^[[:space:]]*#/ { next }
    /(next_decide|next_answer)([^A-Za-z0-9_(]|$)/ && /\|\|/ && !/\|\| *(exit|return|rc=)/ { print f }
  '\'' *.sh | LC_ALL=C sort -u' _ "$PLUGIN_ROOT/lib"
  [ "$output" = "$(printf 'next_road_input\nstep_road_input')" ] || { echo "$output"; false; }
}

# fail_jq_on VARIANT: the jq of setup_file named VARIANT (counts or holder) on $SHIM, in
# place of the one there; it refuses any call whose arguments hold that variant's pattern.
fail_jq_on() {
  rm -f "$SHIM/jq"
  ln -s "$SHIMS/jq-$1" "$SHIM/jq"
}

@test "R310 steps: a failed tracked-file count or holder lookup stops vbw next with that step's reason" {
  fail_jq_on counts
  next_fails "jq: forced failure of the counts"
  fail_jq_on holder
  next_fails "jq: forced failure of the holder"
}

@test "R310 steps: a failed extraction of QA's listing stops vbw next with that reason, not fingerprints of an empty listing" {
  ln -s "$SHIMS/jq-listing" "$SHIM/jq"
  next_fails "jq: forced failure of the listing"
}

# R350 (T297, T299, T304): a failed internal step never yields an answer built from empty
# values. vbw prove, vbw req accept, vbw show phase and vbw qa record stop with the reason
# when QA's fingerprints (qa_digests, qa_combined) cannot be made, and vbw next when a value
# its answer is built from cannot be worked out; every value-capturing assignment in the
# files these commands run carries its own failure check (assign_scan). Cases are named by
# the plan whose files they judge: 'R350 answer' (vbw next, vbw status, vbw qa record, QA's
# fingerprint step) and 'R350 result' (vbw prove, vbw req accept, vbw show).

# assign_scan FILE...: every statement of FILE that captures a command's output into a name
# (NAME=$(...), local NAME=$(...)) and carries no failure check of its own, as FILE:LINE: TEXT.
# A statement runs from its first line to the line that closes its quotes and continuations; its
# own check is an 'if', 'elif', 'while' or 'until' condition, or an '|| return', '|| exit',
# '|| vbw_die', '|| continue', '|| break' or '|| NAME=' (a stated fallback) inside it. A later
# line's check never covers it. 'local NAME=$(...)' always counts (local hides the status), and so
# does a fingerprint or commit-failure value read through "$(...)" inside another command's
# arguments, where its failure is lost.
assign_scan() {
  awk '
    function flush(   ok) {
      if (stmt == "") return
      ok = 0
      if (stmt ~ /^[[:space:]]*(if|elif|while|until)[[:space:]]+(![[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=\$\(/) ok = 1
      if (stmt ~ /\|\|[[:space:]]*(return|exit|vbw_die|continue|break)([^A-Za-z0-9_]|$)/) ok = 1
      if (stmt ~ /\|\|[[:space:]]*[A-Za-z_][A-Za-z0-9_]*=/) ok = 1
      if (stmt ~ /(^|[[:space:];&|(])local[[:space:]]+[^#]*[A-Za-z_][A-Za-z0-9_]*=\$\([^(]/) ok = 0
      if (stmt ~ /"\$\((qa_combined|qa_digests|commit_failure_json)([^A-Za-z0-9_]|$)/) ok = 0
      if (!ok) print FILENAME ":" start ": " substr(first, 1, 120)
      stmt = ""
    }
    FNR == 1 { flush() }
    stmt == "" && /^[[:space:]]*#/ { next }
    {
      if (stmt == "") {
        if ($0 !~ /(^|[[:space:];&|(])[A-Za-z_][A-Za-z0-9_]*=\$\([^(]/ && $0 !~ /"\$\((qa_combined|qa_digests|commit_failure_json)([^A-Za-z0-9_]|$)/) next
        stmt = $0; start = FNR; first = $0
      } else stmt = stmt "\n" $0
      q = stmt
      if ($0 ~ /\\$/ || gsub(/\047/, "", q) % 2 == 1) next
      flush()
    }
    END { flush() }
  ' "$@"
}

@test "R350 answer scanner: an assignment without its own failure check is named even when a later line checks a status, and one with its own check is not" {
  cat > "$TEST_ROOT/sample.sh" <<'SAMPLE'
f() {
  a=$(false)
  b=$(true) || return $?
  c=$(jq -n '
    1') || return $?
  if d=$(true); then :; fi
  local e=$(true) || return $?
  g=$(true) || g=fallback
  h=$((1 + 2))
  vbw_scratch_json cf "$(qa_combined "$r")" || return $?
  printf '%s' "$a" || return $?
}
SAMPLE
  run assign_scan "$TEST_ROOT/sample.sh"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = "$(printf '%s\n' "$TEST_ROOT/sample.sh:2:   a=\$(false)" "$TEST_ROOT/sample.sh:7:   local e=\$(true) || return \$?" "$TEST_ROOT/sample.sh:10:   vbw_scratch_json cf \"\$(qa_combined \"\$r\")\" || return \$?")" ] || { echo "$output"; false; }
}

@test "R350 answer structure: every value-capturing assignment in the files of vbw next, vbw status, vbw qa and QA's fingerprints carries its own failure check" {
  run assign_scan "$PLUGIN_ROOT/lib/cmd-next.sh" "$PLUGIN_ROOT/lib/cmd-status.sh" "$PLUGIN_ROOT/lib/cmd-qa.sh" "$PLUGIN_ROOT/lib/qa-inputs.sh" "$PLUGIN_ROOT/lib/commit-failure.sh"
  [ "$status" -eq 0 ] && [ -z "$output" ] || { echo "assignments without their own failure check:"; echo "$output"; false; }
}

@test "R350 result structure: every value-capturing assignment in the files of vbw prove, vbw req and vbw show carries its own failure check" {
  run assign_scan "$PLUGIN_ROOT/lib/cmd-prove.sh" "$PLUGIN_ROOT/lib/cmd-req.sh" "$PLUGIN_ROOT/lib/cmd-show.sh"
  [ "$status" -eq 0 ] && [ -z "$output" ] || { echo "assignments without their own failure check:"; echo "$output"; false; }
}

# stops_with CMD...: CMD, with $SHIM first on PATH, exits non-zero with $REASON on stderr,
# prints nothing on stdout and leaves the record as it was.
stops_with() {
  local before rc=0
  before=$(cksum < .vbw/record.json)
  PATH="$SHIM:$PATH" "$@" < /dev/null > "$TEST_ROOT/out" 2> "$TEST_ROOT/err" || rc=$?
  cat "$TEST_ROOT/err"
  [ "$rc" -ne 0 ] || { echo "$* exited 0 with: $(cat "$TEST_ROOT/out")"; return 1; }
  [ ! -s "$TEST_ROOT/out" ] || { echo "$* printed an answer: $(cat "$TEST_ROOT/out")"; return 1; }
  grep -qF -- "$REASON" "$TEST_ROOT/err" || { echo "the reason '$REASON' is not on stderr"; return 1; }
  [ "$(cksum < .vbw/record.json)" = "$before" ] || { echo "the record changed"; return 1; }
}

@test "R350 result prove: when QA's current fingerprints (qa_combined) cannot be worked out, vbw prove stops with the reason, prints no proof result and records no evidence" {
  ln -s "$SHIMS/jq-combined" "$SHIM/jq"
  local before rc=0
  before=$(cksum < .vbw/record.json)
  PATH="$SHIM:$PATH" "$VBW" prove --full < /dev/null > "$TEST_ROOT/out" 2> "$TEST_ROOT/err" || rc=$?
  cat "$TEST_ROOT/out" "$TEST_ROOT/err"
  [ "$rc" -ne 0 ] || { echo "vbw prove exited 0"; false; }
  grep -qF "jq: forced failure of the fingerprints" "$TEST_ROOT/err" || { echo "the reason is not on stderr"; false; }
  # The units' own lines may come before the stop; the proof's result never does.
  ! grep -qE '^(proved|not proved)$|^R[0-9]+ (proven|failing)' "$TEST_ROOT/out" || { echo "vbw prove printed a result"; false; }
  [ "$(cksum < .vbw/record.json)" = "$before" ] || { echo "the record changed"; false; }
}

@test "R350 result accept: when QA's current fingerprints (qa_combined) cannot be worked out, vbw req accept stops with the reason and accepts nothing" {
  # R1 becomes a requirement a person judges, with no check of its own.
  edit_record '(.requirements[] | select(.id == "R1")) |= (.proof = "human" | .status = "open") | .checks |= map(select(.req != "R1")) | .protected = ([.checks[].files[]] | unique)'
  ln -s "$SHIMS/jq-combined" "$SHIM/jq"
  REASON="jq: forced failure of the fingerprints"
  stops_with "$VBW" req accept R1
}

@test "R350 result show: when QA's current fingerprints (qa_combined) cannot be worked out, vbw show phase stops with the reason and shows nothing" {
  ln -s "$SHIMS/jq-combined" "$SHIM/jq"
  REASON="jq: forced failure of the fingerprints"
  stops_with "$VBW" show phase P1
}

@test "R350 answer qa: when QA's current fingerprints (qa_combined) cannot be worked out, vbw qa record stops with the reason and records nothing" {
  ln -s "$SHIMS/jq-combined" "$SHIM/jq"
  REASON="jq: forced failure of the fingerprints"
  stops_with "$VBW" qa record P1 pass standard
}

# next_value_fails NAME: vbw next --json, with the kernel function NAME made to fail, stops:
# non-zero, nothing on stdout, NAME on stderr and no jq complaint about its argument.
next_value_fails() {
  local rc=0
  # shellcheck disable=SC2016 # expanded by vbw_kernel
  vbw_kernel '. "$VBW_LIB/cmd-next.sh"; '"$1"'() { echo "forced failure" >&2; return 7; }; cmd_next --json' \
    < /dev/null > "$TEST_ROOT/out" 2> "$TEST_ROOT/err" || rc=$?
  cat "$TEST_ROOT/err"
  [ "$rc" -ne 0 ] || { echo "vbw next exited 0 with: $(cat "$TEST_ROOT/out")"; return 1; }
  [ ! -s "$TEST_ROOT/out" ] || { echo "vbw next printed an answer: $(cat "$TEST_ROOT/out")"; return 1; }
  grep -qF -- "$1" "$TEST_ROOT/err" || { echo "the value's name $1 is not on stderr"; return 1; }
  ! grep -qiE 'invalid JSON|parse error' "$TEST_ROOT/err" || { echo "jq judged the empty value instead"; return 1; }
}

@test "R350 answer next: a value vbw next builds its answer from (commit_failure_json, vbw_session) that cannot be worked out stops vbw next with that value's name" {
  next_value_fails commit_failure_json
  next_value_fails vbw_session
}

# R318 (T313): every step that reads the stack packs' manifests stops with its reason when a
# read fails. A plugin tree of links to this one ($TEST_ROOT/plugin) holds one more pack,
# packs/aaa, read before packs/rust; its manifest is made unreadable (chmod 000), so only a
# manifest before the last fails, which a status taken from the last read never shows.
# The road alone may degrade, to no road at all. Root reads any file, so these skip there.

# pack_plugin: $TEST_ROOT/plugin, this plugin's entries as links but for packs/, which holds
# the real packs as links and packs/aaa/pack.json, readable until unreadable_pack.
pack_plugin() {
  local e
  mkdir -p "$TEST_ROOT/plugin/packs/aaa"
  for e in "$PLUGIN_ROOT"/* "$PLUGIN_ROOT"/.claude-plugin; do
    [ -e "$e" ] || continue
    [ "${e##*/}" != packs ] || continue
    ln -s "$e" "$TEST_ROOT/plugin/${e##*/}"
  done
  for e in "$PLUGIN_ROOT"/packs/*; do ln -s "$e" "$TEST_ROOT/plugin/packs/${e##*/}"; done
  printf '{"name": "aaa", "patterns": ["*.aaa"], "workspace": {"files": ["aaa.lock"], "marker": "aaa.lock"}}\n' > "$TEST_ROOT/plugin/packs/aaa/pack.json"
  PVBW="$TEST_ROOT/plugin/bin/vbw"
  AAA="$TEST_ROOT/plugin/packs/aaa/pack.json"
}
unreadable_pack() {
  [ "$(id -u)" != 0 ] || skip "root reads any file"
  pack_plugin
  chmod 000 "$AAA"
}
# ws_kernel SNIPPET [ARG]: SNIPPET (ARG as "$3") with the kernel libraries and workspace.sh
# of $TEST_ROOT/plugin loaded.
ws_kernel() {
  bash -c 'VBW_LIB="$1/lib"; VBW_PLUGIN="$1"; export VBW_LIB VBW_PLUGIN
    for l in core record consent contract workspace; do . "$VBW_LIB/$l.sh"; done
    vbw_project; eval "$2"' _ "$TEST_ROOT/plugin" "$@"
}
# stops_on_manifest: the last command ($status, $output) stopped non-zero, naming the
# unreadable manifest and what to do, in the pinned words.
stops_on_manifest() {
  [ "$status" -ne 0 ] || { echo "exit 0: $output"; return 1; }
  [[ "$output" == *"vbw: cannot read the stack pack manifest $AAA"* ]] || { echo "the manifest is not named: $output"; return 1; }
  [[ "$output" == *"Next: fix the file's permissions so VBW can read it, or reinstall VBW (/vbw:update)"* ]] || { echo "no Next line: $output"; return 1; }
}

@test "R318 manifests: next_manifests fails when a manifest before the last cannot be read, and workspace_input then fails naming it, printing no input" {
  unreadable_pack
  run ws_kernel 'next_manifests > /dev/null'
  stops_on_manifest
  run ws_kernel 'workspace_input < "$VBW_RECORD" 2> "$TEST_ROOT/err"'
  [ "$status" -ne 0 ] && [ -z "$output" ] || { echo "status $status, printed: $output"; false; }
  output=$(cat "$TEST_ROOT/err")
  status=1
  stops_on_manifest
  # Readable again, both read every pack.
  chmod 644 "$AAA"
  run ws_kernel 'next_manifests | jq -s -c "map(.name)"'
  [ "$status" -eq 0 ] && [ "$output" = '["aaa","rust"]' ] || { echo "status $status: $output"; false; }
}

@test "R318 run start: vbw run start build stops before the run opens when the manifests cannot be read, and leaves no lease" {
  edit_record '(.plans[] | select(.id == "P2.1")).status = "planned"'
  rm -f .vbw/runtime/glance.json
  unreadable_pack
  run "$PVBW" run start build P2.1 < /dev/null
  stops_on_manifest
  jq -e '.lease == null and ([.plans[] | select(.id == "P2.1")][0].status == "planned")' .vbw/record.json || { jq -c '.lease' .vbw/record.json; false; }
}

@test "R318 show: vbw show contract and vbw show plan stop with the reason instead of waves without workspace-wide files" {
  unreadable_pack
  run "$PVBW" show contract < /dev/null
  stops_on_manifest
  run "$PVBW" show plan P1.1 < /dev/null
  stops_on_manifest
}

@test "R318 apply: vbw apply stops with the reason instead of judging the wave rule without the manifests, and the record is unchanged" {
  unreadable_pack
  local before
  before=$(cksum < .vbw/record.json)
  qa_doc 2 > "$TEST_ROOT/doc.json"
  run "$PVBW" apply < "$TEST_ROOT/doc.json"
  stops_on_manifest
  [ "$(cksum < .vbw/record.json)" = "$before" ] || { echo "the record changed"; false; }
}

@test "R318 next: vbw next stops with the reason, in its one listing and in its packs, gives no answer and leaves next.json as it was" {
  unreadable_pack
  local before rc=0
  chmod 644 "$AAA"
  "$PVBW" next --json < /dev/null > /dev/null
  before=$(cksum < .vbw/runtime/next.json)
  chmod 000 "$AAA"
  "$PVBW" next --json < /dev/null > "$TEST_ROOT/out" 2> "$TEST_ROOT/err" || rc=$?
  [ "$rc" -ne 0 ] || { echo "vbw next exited 0 with: $(cat "$TEST_ROOT/out")"; false; }
  [ ! -s "$TEST_ROOT/out" ] || { echo "vbw next printed an answer: $(cat "$TEST_ROOT/out")"; false; }
  [ "$(cksum < .vbw/runtime/next.json)" = "$before" ] || { echo "next.json changed"; false; }
  output=$(cat "$TEST_ROOT/err")
  status=$rc
  stops_on_manifest
}

@test "R318 road: the road alone degrades, to no road at all, when the manifests cannot be read" {
  pack_plugin
  local next
  next=$("$PVBW" next --json < /dev/null)
  run ws_kernel '. "$VBW_LIB/steps.sh"; . "$VBW_LIB/road.sh"; road_compute "$(cat "$VBW_RECORD")" "$3" ""' "$next"
  [ "$status" -eq 0 ] && [ "$output" != null ] || { echo "no road with readable manifests: status $status: $output"; false; }
  [ "$(id -u)" != 0 ] || skip "root reads any file"
  chmod 000 "$AAA"
  run ws_kernel '. "$VBW_LIB/steps.sh"; . "$VBW_LIB/road.sh"; road_compute "$(cat "$VBW_RECORD")" "$3" ""' "$next"
  [ "$status" -eq 0 ] && [ "$output" = null ] || { echo "a road on an unreadable manifest: status $status: $output"; false; }
}

@test "R318 structure: every caller of next_manifests and workspace_input in plugin/lib and plugin/bin checks the call's status; none reads them through a substitution whose status is lost; only road_compute degrades" {
  run sh -c 'cd "$1" && awk '\''
    /^[A-Za-z_][A-Za-z0-9_]*\(\) *\{/ { f = $1; sub(/\(\).*/, "", f) }
    /^[[:space:]]*#/ { next }
    /^(next_manifests|workspace_input)\(\)/ { next }
    /(next_manifests|workspace_input)([^A-Za-z0-9_(]|$)/ {
      n = FILENAME; sub(/^.*\//, "", n)
      if ($0 ~ /<\((next_manifests|workspace_input)/ || $0 ~ /"\$\([^)]*(next_manifests|workspace_input)/) { print n " " f " substitution"; next }
      if ($0 !~ /\|\| *(return|exit|vbw_die)/ && $0 !~ /(^|[[:space:]])if !? *[A-Za-z_]+=\$\(/) print n " " f " unchecked"
    }
  '\'' *.sh ../bin/vbw | LC_ALL=C sort -u' _ "$PLUGIN_ROOT/lib"
  [ "$status" -eq 0 ] && [ "$output" = "road.sh road_compute unchecked" ] || { echo "$output"; false; }
}
