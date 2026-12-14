#!/usr/bin/env bats
# The record's own history (docs/proof.md "Whose commits VBW judges", docs/record.md):
# the docs say which commits the trailer readers read, why, the readers, the
# never-committed case and the merge limit. L1: the text of the documents.

load helper

folded() { tr '\n' ' ' < "$1" | tr -s ' '; }

@test "history: docs/proof.md says whose commits VBW judges, which readers, and the limits" {
  local f="$REPO_ROOT/docs/proof.md"
  grep -qx '### Whose commits VBW judges' "$f"
  folded "$f" | grep -qF 'the commits after the newest commit that added `.vbw/record.json`'
  folded "$f" | grep -qE 'ids start again[^.]*new record'
  for w in 'the scope check' 'delivered files' '`vbw plan done`' '`vbw show`' "the loop's report"; do
    folded "$f" | grep -qF "$w" || { echo "docs/proof.md does not name $w"; false; }
  done
  folded "$f" | grep -qE 'never committed[^.]*whole history'
  folded "$f" | grep -qE 'older branch merged[^.]*record was born'
  folded "$f" | grep -qE 'every commit[^.]*record'"'"'s own history[^.]*`VBW-Plan:`'
}

@test "history: docs/record.md says only the record's own commits count" {
  folded "$REPO_ROOT/docs/record.md" | grep -qE 'commits made since[^.]*first committed[^.]*docs/proof.md'
}
