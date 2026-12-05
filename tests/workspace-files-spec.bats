#!/usr/bin/env bats
# R315 (T274, D753; docs/proof.md): a project names its own workspace-wide files, the
# files every check of their folder reads (a lockfile, a shared manifest), in a
# `## Workspace-wide files` section of .vbw/spec.md, one file per line written from the
# project root ("- web/package-lock.json"), as the Clean copy section lists paths. vbw
# spec sync copies them into the record (project.workspace_files, schema 17) and
# removes the field when the section is gone; vbw spec check and vbw spec sync refuse a
# malformed entry, naming its line and what to write instead, and leave the record
# unchanged. The list is part of the contract only when present: a contract whose spec
# has no such section keeps its exact fingerprint (pinned below), and adding the
# section asks for approval again. The wave rule that reads the list is
# tests/contract-waves.bats; the schema row is tests/record-schema.bats. L1: the kernel
# on a fixture project.

load helper
load fixture-helper

# shop: an initialized project with one approved check and plan, committed.
shop() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  mkdir -p web/src tests
  printf '{"lockfileVersion": 3}\n' > web/package-lock.json
  printf 'paid\n' > web/src/pay.txt
  printf 'grep -qx paid web/src/pay.txt\n' > tests/pay.sh
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"]}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["web/src/pay.txt"], after: [], role: "dev", tasks: ["pay"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]}],
    rules: [{req: "R1", text: "paying works", check: "C1"}]}' | "$VBW" apply > /dev/null
  git add -A && git commit -q -m "feat(shop): start"
  "$VBW" approve > /dev/null
  [ -z "$(git status --porcelain)" ] || { git add -A && git commit -q -m "chore(vbw): approve"; }
}

setup_file() { fixture_build shop shop; }
setup() { fixture_copy shop; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# spec LINES: the spec with one requirement; LINES (when not empty) are the bullets of a
# Workspace-wide files section. The section starts on line 7, so its first bullet is line 9.
spec() {
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  [ -z "$1" ] || printf '\n## Workspace-wide files\n\n%s\n' "$1" >> .vbw/spec.md
}

record_sum() { cksum < .vbw/record.json; }
parsed() { jq -Rs -f "$PLUGIN_ROOT/lib/spec.jq" < .vbw/spec.md; }

# refused SUM: the last run failed and the record is byte-identical to SUM.
refused() {
  [ "$status" -ne 0 ] || { echo "not refused: $output"; return 1; }
  [ "$(record_sum)" = "$1" ] || { echo "the record changed: $output"; return 1; }
}

@test "R315 spec: the section is read as files with their lines; vbw spec sync stores them in project.workspace_files at schema 17 and names them; removing the section removes the field" {
  spec '- web/package-lock.json
- Cargo.lock'
  parsed | jq -e '.errors == [] and .workspace_files == [{path: "web/package-lock.json", line: 9}, {path: "Cargo.lock", line: 10}]' || { parsed; false; }
  run "$VBW" spec sync
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(jq -c '.project.workspace_files' .vbw/record.json)" = '["web/package-lock.json","Cargo.lock"]' ] || { jq .project .vbw/record.json; false; }
  jq -e '.schema == 17' .vbw/record.json || { echo "schema $(jq .schema .vbw/record.json)"; false; }
  printf '%s\n' "$output" | grep -q '^workspace-wide files: web/package-lock.json, Cargo.lock$' || { echo "$output"; false; }
  run "$VBW" spec check
  [ "$status" -eq 0 ] && [[ "$output" == *"2 workspace-wide files"* ]] || { echo "$output"; false; }
  spec ''
  parsed | jq -e '.workspace_files == null and .errors == []' || { parsed; false; }
  run "$VBW" spec sync
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '(.project | has("workspace_files") | not) and .schema < 17' .vbw/record.json || { jq '{schema, project}' .vbw/record.json; false; }
  printf '%s\n' "$output" | grep -q '^removed the workspace-wide files list$' || { echo "$output"; false; }
}

@test "R315 spec: a malformed entry is refused by vbw spec check and vbw spec sync, naming its line and what to write instead, and the record is unchanged" {
  local sum bad
  sum=$(record_sum)
  for bad in '/Cargo.lock' '../Cargo.lock' 'web/../Cargo.lock' './Cargo.lock' 'web/' '*.lock' 'web/*.json' '.vbw/spec.md' '.git/config' 'web//package-lock.json'; do
    spec "- $bad"
    run "$VBW" spec sync
    refused "$sum" || { echo "accepted: $bad"; false; }
    [[ "$output" == *"line 9"* && "$output" == *"$bad"* ]] || { echo "$bad: $output"; false; }
    [[ "$output" == *"- path/from/the/project/root"* ]] || { echo "$bad: the message does not say what to write: $output"; false; }
    run "$VBW" spec check
    refused "$sum" || { echo "spec check accepted: $bad"; false; }
    [[ "$output" == *"line 9"* ]] || { echo "$bad: $output"; false; }
  done
  spec '- web/package-lock.json
- web/package-lock.json'
  run "$VBW" spec sync
  refused "$sum"
  [[ "$output" == *"line 10"* && "$output" == *"twice"* ]] || { echo "$output"; false; }
}

@test "R315 spec: the list is part of the contract only when present: without it the approved fingerprint is the pinned one; adding it asks for approval again and vbw show contract names it; an unsynced edit cannot be approved" {
  local before after
  # The fixture's fingerprint under every VBW before this change: a spec without the
  # section keeps it exactly.
  [ "$(vbw_contract_hash)" = b07b87d7c25b79b53be30ec9868858538fab88ec08b30d72347d8679d37c3abf ] || { echo "fingerprint moved: $(vbw_contract_hash)"; false; }
  before=$("$VBW" show contract | head -n 1)
  [[ "$before" == *"(approved)"* ]] || { echo "$before"; false; }
  spec '- web/package-lock.json'
  "$VBW" spec sync > /dev/null
  after=$("$VBW" show contract | head -n 1)
  [ "$before" != "$after" ] && [[ "$after" != *"(approved)"* ]] || { echo "before: $before"; echo "after:  $after"; false; }
  # The fingerprint itself moves, with the list in it.
  [ "$(vbw_contract_hash)" != b07b87d7c25b79b53be30ec9868858538fab88ec08b30d72347d8679d37c3abf ] || { echo "the fingerprint ignores the list"; false; }
  "$VBW" show contract | grep -qx 'workspace-wide files: web/package-lock.json' || { "$VBW" show contract; false; }
  "$VBW" show contract --changes | grep -qF 'workspace-wide files: web/package-lock.json (was none)' || { "$VBW" show contract --changes; false; }
  # Edited and not synced: the record and the spec differ, so approval is refused.
  spec '- web/package-lock.json
- Cargo.lock'
  run "$VBW" approve
  [ "$status" -ne 0 ] && [[ "$output" == *"vbw spec sync"* ]] || { echo "$output"; false; }
  "$VBW" spec sync > /dev/null
  "$VBW" approve > /dev/null
  [[ "$("$VBW" show contract | head -n 1)" == *"(approved)"* ]] || { "$VBW" show contract | head -n 1; false; }
}
