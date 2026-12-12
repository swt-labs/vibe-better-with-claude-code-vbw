#!/usr/bin/env bash
# check-docs-tests.sh FILE...: a docs test pins the facts a page must state, never a
# sentence's wording, so a harmless rewording of the page passes. It reads the grep
# patterns of the given *-docs.bats files and refuses a pattern that holds a run of four
# or more plain words and no fact, printing FILE:LINE: the pattern, and exiting 1.
#
# What is read: each grep (egrep) on a line of a test file, its first operand (or the
# -e operand), single- or double-quoted; an alternation (a | between alternatives, not a
# \| ) is judged one alternative at a time. Comment lines and @test lines are skipped.
#
# A plain word is lowercase letters (an apostrophe or hyphen inside, punctuation after),
# or the capitalised first word of the pattern. A run of plain words ends at anything
# else: a fact, or a gap such as [^.]* or .*. Words with a gap between them are short
# terms; so is any pattern of three plain words or fewer.
#
# A fact, which makes the alternative pass, is any of:
#   - a backticked term                 - a digit, so an id (R333, D800) or a number
#   - a path or file name (docs/x.md, runs.json)
#   - a command (vbw, git, bash, jq, bats, node, claude ...) or a flag (--main, -q)
#   - a setting or code name: an underscore, a colon between letters (vbw:vibe), a
#     camelCase word, a (), an = or a $
#   - an all-capitals word (NOT, JSON)  - a capitalised name after the first word
#   - a heading or table mark: a #, or an escaped \| of a table row
# A line marked '# fact: why' is exempt: the why says which fact the plain words pin.
set -euo pipefail
export LC_ALL=C

[ $# -ge 1 ] || { printf 'usage: check-docs-tests.sh FILE...\n' >&2; exit 2; }
for f in "$@"; do
  [ -f "$f" ] || { printf 'no file: %s\n' "$f" >&2; exit 2; }
done

out=$(awk '
function isfact(alt, tok, n, i, t, first) {
  if (alt ~ /`/ || alt ~ /#/ || alt ~ /\\\|/) return 1
  n = split(alt, tok, /[ \t]+/); first = 1
  for (i = 1; i <= n; i++) {
    t = tok[i]; if (t == "") continue
    if (t ~ /[0-9_$=]/ || t ~ /\(\)/ || t ~ /[A-Za-z]:[A-Za-z]/ || t ~ /::/) return 1
    if (t ~ /[A-Za-z0-9_]\.[A-Za-z]/ || t ~ /\//) return 1
    if (t ~ /^--?[A-Za-z]/) return 1
    if (t ~ /^(vbw|git|bash|jq|bats|node|claude|shellcheck|grep|sed|awk|chmod|npm|cargo|curl|gh)[,.;:]*$/) return 1
    if (t ~ /[a-z][A-Z]/) return 1
    if (t ~ /^\^?[A-Z][A-Z]+[,.;:)]*$/) return 1
    if (!first && t ~ /^\^?[A-Z][a-z]/) return 1
    first = 0
  }
  return 0
}
function longestrun(alt, tok, n, i, t, run, best, first) {
  n = split(alt, tok, /[ \t]+/); run = 0; best = 0; first = 1
  for (i = 1; i <= n; i++) {
    t = tok[i]; if (t == "") continue
    if (t ~ /^[a-z]+([\047-][a-z]+)*[,.;:!?]*$/ || (first && t ~ /^\^?[A-Z][a-z]+([\047-][a-z]+)*[,.;:!?]*$/)) { run++; if (run > best) best = run }
    else run = 0
    first = 0
  }
  return best
}
function judge(pat, file, ln,    s, alt, k, na, a, c, best, worst) {
  s = pat
  gsub(/\\\|/, "\001", s)            # an escaped pipe is a table mark, kept apart
  gsub(/\\([.,;:!?\047"-])/, "\\1", s)
  gsub(/[()]/, "", s)
  gsub(/^\^|\$$/, "", s)
  na = split(s, a, "|")
  for (k = 1; k <= na; k++) {
    alt = a[k]; gsub(/\001/, "\\|", alt)
    gsub(/^\^|\$$/, "", alt)
    if (isfact(alt)) continue
    if (longestrun(alt) >= 4) { printf "%s:%d: pins plain words, not a fact: %s\n", file, ln, pat; return }
  }
}
function parse(line, file, ln,    s, rest, c, q, e, tok, pat, o) {
  s = line
  while (match(s, /(^|[ \t|;(&`])e?grep[ \t]+/)) {
    rest = substr(s, RSTART + RLENGTH); s = rest
    pat = ""
    while (rest ~ /^-/) {
      match(rest, /^[^ \t]+/); o = substr(rest, 1, RLENGTH); rest = substr(rest, RLENGTH + 1); sub(/^[ \t]+/, "", rest)
      if (o == "-e" || o == "--regexp" || o == "-m" || o == "-A" || o == "-B" || o == "-C" || o == "-f") {
        if (o == "-e" || o == "--regexp") break
        match(rest, /^[^ \t]+/); rest = substr(rest, RLENGTH + 1); sub(/^[ \t]+/, "", rest)
      }
    }
    c = substr(rest, 1, 1)
    if (c == "\047") { rest = substr(rest, 2); e = index(rest, "\047"); if (e == 0) continue; pat = substr(rest, 1, e - 1) }
    else if (c == "\"") {
      rest = substr(rest, 2); pat = ""; e = 0
      while (length(rest) > 0) {
        q = substr(rest, 1, 1)
        if (q == "\\") { pat = pat substr(rest, 1, 2); rest = substr(rest, 3); continue }
        if (q == "\"") break
        pat = pat q; rest = substr(rest, 2)
      }
    }
    else continue
    if (pat != "") judge(pat, file, ln)
  }
}
FNR == 1 { fname = FILENAME }
/^[ \t]*#/ || /^@test / { next }
/#[ \t]*fact:/ { next }
{ parse($0, fname, FNR) }
' "$@")

if [ -n "$out" ]; then
  printf '%s\n' "$out"
  printf 'a docs test pins the facts a page states (a command, a setting, a file name, a number, a `backticked` term, a heading), never a sentence'"'"'s wording; mark a line that must pin plain words with "# fact: why"\n' >&2
  exit 1
fi
exit 0
