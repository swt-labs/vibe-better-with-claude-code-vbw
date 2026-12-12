#!/usr/bin/env bash
# check-case-exec.sh FILE...: no test case makes a new executable of its own (R331).
# macOS checks a newly written executable on its first run (175 to 530 ms, once 21 s),
# so an executable a test needs is made once per test file (setup_file, or a builder
# given to fixture_build) and linked into each case. This refuses a chmod that adds
# the execute bit (+x, u+x, 755, 700, ...) inside a case, inside setup() or teardown(),
# or inside a function of the same file that a case or setup() calls (directly or
# through other functions), printing FILE:LINE:text and exiting 1. A line marked
# '# exec-subject: why' is the named exception: the case tests how VBW runs a new
# executable. Comment lines are skipped. Functions defined in a loaded helper file
# are not followed.
set -euo pipefail
[ $# -ge 1 ] || { printf 'usage: check-case-exec.sh FILE...\n' >&2; exit 2; }
status=0
for f in "$@"; do
  [ -f "$f" ] || { printf 'no file: %s\n' "$f" >&2; exit 2; }
  out=$(awk -v F="$f" '
    function isexec(line,   m, t, i, c) {
      if (!match(line, /(^|[^A-Za-z0-9_.\/-])chmod[ \t]+/)) return 0
      t = substr(line, RSTART + RLENGTH)
      # skip option words (-R, -f ...)
      while (t ~ /^-[A-Za-z]+[ \t]+/) sub(/^-[A-Za-z]+[ \t]+/, "", t)
      m = t; sub(/[ \t;|&).].*$/, "", m); gsub(/["\047]/, "", m)
      if (m ~ /^[0-7]+$/) {
        # a writable executable: the owner digit is 7 (500 and 555 only lock a folder)
        return (m ~ /^[0-7]?7[0-7][0-7]$/)
      }
      # symbolic: some clause adds x (the part after + or = holds x)
      n = split(m, cl, ",")
      for (i = 1; i <= n; i++) if (cl[i] ~ /^[ugoa]*[+=][rwXst]*x/) return 1
      return 0
    }
    function words(s) { gsub(/[^A-Za-z0-9_]/, " ", s); return " " s " " }
    FNR == 1 { nb = 0; cur = 0 }
    {
      line = $0
      if (line ~ /^@test / || line ~ /^bats_test_function .*;test_[^ ]*\(\)[ \t]*\{[ \t]*$/ || line ~ /^[A-Za-z_][A-Za-z_0-9]*\(\)[ \t]*\{[ \t]*$/) {
        nb++; cur = nb; body[cur] = " "; ex[cur] = ""
        if (line !~ /^[A-Za-z_][A-Za-z_0-9]*\(\)/ || line ~ /^bats_test_function /) { name[cur] = ""; root[cur] = 1 }
        else { n = line; sub(/\(.*$/, "", n); name[cur] = n; root[cur] = (n == "setup" || n == "teardown") }
        next
      }
      if (cur && line ~ /^\}/) { cur = 0; next }
      if (!cur || line ~ /^[ \t]*#/) next
      body[cur] = body[cur] words(line)
      if (line !~ /# exec-subject:/ && isexec(line)) ex[cur] = ex[cur] FNR "\t" line "\n"
    }
    END {
      do {
        ch = 0
        for (a = 1; a <= nb; a++) if (root[a]) for (b = 1; b <= nb; b++)
          if (!root[b] && name[b] != "" && index(body[a], " " name[b] " ")) { root[b] = 1; ch = 1 }
      } while (ch)
      for (a = 1; a <= nb; a++) if (root[a] && ex[a] != "") {
        m = split(ex[a], L, "\n")
        for (i = 1; i < m; i++) { split(L[i], P, "\t"); t = L[i]; sub(/^[0-9]+\t/, "", t); print F ":" P[1] ":" t }
      }
    }' "$f")
  if [ -n "$out" ]; then
    printf '%s\n' "$out"
    status=1
  fi
done
if [ "$status" -ne 0 ]; then
  printf 'an executable made inside a case is checked by macOS on every first run: make it once in setup_file (or a fixture builder) and link it into each case, or mark the line '"'"'# exec-subject: why'"'"'\n' >&2
fi
exit "$status"
