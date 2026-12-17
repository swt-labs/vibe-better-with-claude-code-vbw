#!/usr/bin/env bats
# R356 (T358): the guides that name the timed tests (docs/proof.md's timed speed checks
# section and CONTRIBUTING.md's Tests section) say that each timed test is judged against
# a reference of its own kind measured beside it, and name the two kinds: process starts,
# git calls and a file walk, and a jq call. L1: the files are read as text.

load helper

# flat: stdin on one line, lower case, spaces squeezed.
flat() { tr '\n' ' ' | tr -s ' ' | tr '[:upper:]' '[:lower:]'; }

# section FILE HEADING: the lines of FILE from HEADING (a whole line) to the next heading of its level.
section() {
  awk -v h="$2" 'BEGIN { split(h, p, " "); lvl = p[1] }
    $0 == h { on = 1; next }
    on && index($0, lvl " ") == 1 { exit }
    on { print }' "$REPO_ROOT/$1"
}

# kinds TEXT NAME: TEXT says a timed test is judged beside a reference of its own kind, naming both kinds.
kinds() {
  printf '%s' "$1" | grep -qF 'tests/timed-*.bats' || { echo "$2 does not name tests/timed-*.bats"; return 1; }
  printf '%s' "$1" | grep -qE 'beside|next to' || { echo "$2 does not say the reference is measured beside each case"; return 1; }
  printf '%s' "$1" | grep -qE 'own kind' || { echo "$2 does not say the reference is of the case's own kind"; return 1; }
  printf '%s' "$1" | grep -qE 'process' || { echo "$2 does not name the process kind"; return 1; }
  printf '%s' "$1" | grep -qE '\bgit\b' || { echo "$2 does not name the git calls of the process kind"; return 1; }
  printf '%s' "$1" | grep -qE '\bjq\b' || { echo "$2 does not name the jq kind"; return 1; }
}

@test "R356 docs: docs/proof.md's timed speed checks section says each timed test is judged beside a reference of its own kind, and names the process and jq kinds" {
  local t
  t=$(section docs/proof.md '### Timed speed checks are not part of the proof' | flat)
  [ -n "$t" ] || { echo "docs/proof.md has no timed speed checks section"; false; }
  kinds "$t" docs/proof.md
}

@test "R356 docs: CONTRIBUTING.md's Tests section says each timed test is judged beside a reference of its own kind, and names the process and jq kinds" {
  local t
  t=$(section CONTRIBUTING.md '## Tests' | flat)
  [ -n "$t" ] || { echo "CONTRIBUTING.md has no Tests section"; false; }
  kinds "$t" CONTRIBUTING.md
}
