#!/usr/bin/env bats
# R311 (#760): the real-user scenario `tagread` in tools/l3-suite.sh (L3, the real
# Claude Code TUI under the sandbox): a project whose check reads a file kept only
# in an old tagged commit and asks git describe for the tag reaches a passed proof,
# the check answering inside the clean copy as in the project, and VBW's consent in
# the project's .git/vbw survives the session. Judged in the record, in a probe the
# seeded check writes from inside the copy and in the git folder, never on screen
# text. As in tests/l3-leaveout.bats these tests do not run Claude Code (L1): they
# hold the scenario's structure and its committed result to facts from the record
# and the project.

load helper

SUITE="$REPO_ROOT/tools/l3-suite.sh"
RESULTS="$REPO_ROOT/tools/l3-results"

body() { sed -n "/^scenario_$1()/,/^}/p" "$SUITE"; }
facts() { jq -e "$2" "$RESULTS/$1.json" > /dev/null; }

@test "R311: the tagread scenario exists, is in the default list and is named in the suite's header" {
  grep -q '^scenario_tagread()' "$SUITE"
  grep -E '^ALL=' "$SUITE" | grep -qw tagread
  sed -n '1,20p' "$SUITE" | grep -qw tagread
}

@test "R311: it seeds an annotated tag on an old commit, a check that reads the tag from inside the copy, and judges the record, the probe and .git/vbw" {
  local seed
  seed=$(sed -n '/^tagread_seed()/,/^}/p' "$SUITE")
  [ -n "$(body tagread)" ]
  body tagread | grep -q 'result_write tagread '
  body tagread | grep -qi 'fixture='
  printf '%s' "$seed" | grep -qF 'git tag -a v1.0'
  printf '%s' "$seed" | grep -qF 'git show v1.0:old.txt'
  printf '%s' "$seed" | grep -qF 'git describe --tags'
  body tagread | grep -qF '.evidence.passed'
  body tagread | grep -qF 'tagread-probe'
  body tagread | grep -qF 'vbw/consent.json'
  if body tagread | grep -qE 'screen \|.*grep.*(tag|describe|consent)'; then false; fi
}

@test "R311: the result states each fact the scenario judged" {
  local k
  for k in proof_passed check_passed copy_reads_tag consent_kept; do
    body tagread | grep -qF "$k"
  done
}

@test "R311: the committed result of the tagread scenario shows a passed proof, the tag read in the copy and the consent kept" {
  local f="$RESULTS/tagread.json"
  [ -f "$f" ] || { echo "the tagread scenario has not been run: no result is committed"; false; }
  jq -e '.scenario == "tagread" and .passed == true and .evidence_level == "L3"
    and (.at | type == "string" and . >= "2026-12-05")
    and (.fixture | type == "string" and length > 0) and (.cost_usd | type == "number" and . > 0)
    and (.facts | type == "object") and (.not_tested | type == "array" and length > 0)' "$f" || { cat "$f"; false; }
  facts tagread '.facts.proof_passed == true'
  facts tagread '.facts.check_passed == true'
  facts tagread '.facts.copy_reads_tag == true'
  facts tagread '.facts.consent_kept == true'
}
