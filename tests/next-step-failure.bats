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

@test "R310 structure: every command substitution assignment in next_decide stops the step on a failure" {
  local body bad
  body=$(sed -n '/^next_decide() {/,/^}/p' "$PLUGIN_ROOT/lib/cmd-next.sh")
  [ -n "$body" ]
  # An assignment of $(...) (an 'if x=$(...)' condition excepted) is closed by a
  # '|| return' or '|| exit' before the next assignment begins.
  bad=$(printf '%s\n' "$body" | awk '
    /^[[:space:]]*#/ { next }
    /(^|[[:space:];]|\|\| )[A-Za-z_]+=\$\(/ && !/(^|[[:space:]])if [A-Za-z_]+=\$\(/ {
      if (pending != "") print pending
      pending = $0
    }
    /\|\| *(return|exit)/ { pending = "" }
    END { if (pending != "") print pending }
  ' | cut -c1-120)
  [ -z "$bad" ] || { echo "assignments without '|| return': $bad"; false; }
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
