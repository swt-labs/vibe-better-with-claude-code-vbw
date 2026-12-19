#!/usr/bin/env bash
# The release's speed beside the previous release's (R371, D955), for the maintainer's release run
# (bash tools/test.sh --release). Maintainer tooling, never shipped.
#
#   release-figures.sh compare PREVIOUS CURRENT
#     Each file is {version, yardstick_ms, figures: {proof_test_s, guard_ms, next_big_ms}}: the
#     proof's total test time, the guard's time per command and vbw next on the big record, plus
#     the bench's yardstick (its reference workload's ms on the machine that measured them). One
#     line per figure with the current one beside the previous release's and its version. The
#     current figure is first scaled to the previous release's machine (current x previous
#     yardstick / current yardstick); a scaled figure more than 5% above the previous one is named
#     slower. With no previous figures (missing or unreadable file) it says so and still prints the
#     current ones. A report: it exits 0 either way.
#     A file may also hold proof_basis {id, label, seconds, missing} (R374, D973): the proof's time
#     on a basis the machine's load cannot swing, its words, the figure on it and the number of
#     units with no figure on it. Then "proof test time (LABEL)" is that figure, compared like for
#     like (scaled by the yardstick, more than 5% slower named slower) with a previous release on
#     the same basis id, and reads "new basis, no like-for-like previous figure" against another
#     basis or none; "proof test time, wall clock (s)" is the proof_test_s figure, compared with
#     the previous one as before. A basis figure with units missing says it is incomplete and how
#     many. Files without proof_basis compare as before.
#   release-figures.sh guard BENCH_OUTPUT
#     "MEDIAN YARDSTICK" from the hook bench's output: the median own CPU per call of its guard
#     cases and the bench's reference line.
#   release-figures.sh next TAP_OUTPUT
#     The ms of vbw next on the plans-heavy twin's replan case, from a tap run of the timed file
#     that shows the output of passing tests.
# JSON only through jq.
set -euo pipefail

usage='usage: release-figures.sh compare PREVIOUS CURRENT | guard BENCH_OUTPUT | next TAP_OUTPUT'

# valid FILE: succeed when FILE holds a release's figures.
valid() {
  [ -f "$1" ] && jq -e '(.version | type == "string") and (.yardstick_ms | type == "number" and . > 0)
    and all(.figures | (.proof_test_s, .guard_ms, .next_big_ms); type == "number" and . > 0)
    and (.proof_basis == null or (.proof_basis | (.id | type == "string" and length > 0) and (.label | type == "string" and length > 0)
      and (.seconds | type == "number" and . > 0) and (.missing | type == "number" and . >= 0)))' "$1" > /dev/null 2>&1
}

# line LABEL PATH PREVIOUS CURRENT: one figure's line; PATH is the figure's jq path (a JSON array).
line() {
  local label="$1" path="$2" prev="$3" cur="$4"
  jq -nr --arg label "$label" --argjson path "$path" --slurpfile p "$prev" --slurpfile c "$cur" '
    def f: . * 10 | round / 10 | tostring;
    $p[0] as $p | $c[0] as $c
    | ($c | getpath($path)) as $now | ($p | getpath($path)) as $was
    | ($now * $p.yardstick_ms / $c.yardstick_ms) as $scaled
    | ($label + ": " + ($now | f) + " (" + $c.version + "), scaled to the previous machine "
       + ($scaled | f) + ", previous " + ($was | f) + " (" + $p.version + "): "
       + (if $scaled > $was * 1.05 then "slower"
          elif $now > $was * 1.05 then "ok, the difference is the machine (yardstick " + ($c.yardstick_ms | f) + " ms against " + ($p.yardstick_ms | f) + ")"
          else "ok" end))'
}

# incomplete_note FILE: "; incomplete: N units have no figure on this basis" when FILE's basis
# figure lacks units, else nothing.
incomplete_note() {
  jq -r '.proof_basis.missing | if . > 0 then "; incomplete: \(.) unit\(if . == 1 then " has" else "s have" end) no figure on this basis" else "" end' "$1"
}

# proof_lines PREVIOUS CURRENT: the proof-time lines. PREVIOUS is empty when there are no previous
# figures: then the current ones alone. A CURRENT with a basis gives its figure with the words
# beside it, then the wall figure.
proof_lines() {
  local prev="$1" cur="$2" label note
  if ! jq -e '.proof_basis != null' "$cur" > /dev/null; then
    if [ -z "$prev" ]; then
      jq -r '"proof test time: \(.figures.proof_test_s) s"' "$cur"
    else
      line 'proof test time (s)' '["figures","proof_test_s"]' "$prev" "$cur"
    fi
    return 0
  fi
  label="proof test time ($(jq -r .proof_basis.label "$cur"))"
  note=$(incomplete_note "$cur")
  if [ -z "$prev" ]; then
    printf '%s: %s s%s\n' "$label" "$(jq -r .proof_basis.seconds "$cur")" "$note"
    jq -r '"proof test time, wall clock (s): \(.figures.proof_test_s) s"' "$cur"
    return 0
  fi
  if [ "$(jq -r '.proof_basis.id // ""' "$prev")" = "$(jq -r .proof_basis.id "$cur")" ]; then
    printf '%s%s\n' "$(line "$label" '["proof_basis","seconds"]' "$prev" "$cur")" "$note"
  else
    printf '%s: %s (%s), new basis, no like-for-like previous figure%s\n' "$label" "$(jq -r .proof_basis.seconds "$cur")" "$(jq -r .version "$cur")" "$note"
  fi
  line 'proof test time, wall clock (s)' '["figures","proof_test_s"]' "$prev" "$cur"
}

compare() {
  local prev="$1" cur="$2"
  if ! valid "$cur"; then
    echo "release figures: no current figures to compare"
    return 0
  fi
  if ! valid "$prev"; then
    echo "release figures: no previous figures to compare with; the current ones ($(jq -r .version "$cur")):"
    printf '  %s\n' "$(proof_lines '' "$cur")"
    jq -r '"  guard per command: \(.figures.guard_ms) ms\n  vbw next on the big record: \(.figures.next_big_ms) ms"' "$cur"
    return 0
  fi
  echo "release figures: $(jq -r .version "$cur") beside $(jq -r .version "$prev"), scaled by the bench's yardstick:"
  proof_lines "$prev" "$cur" | sed 's/^/  /'
  printf '  %s\n' "$(line 'guard per command (ms)' '["figures","guard_ms"]' "$prev" "$cur")" \
    "$(line 'vbw next on the big record (ms)' '["figures","next_big_ms"]' "$prev" "$cur")"
}

# guard FILE: median of the guard cases' own CPU and the reference line's ms.
guard() {
  local file="$1" median yardstick
  median=$(sed -n -E 's/^guard \(.*\): ([0-9.]+) ms own CPU per call .*/\1/p' "$file" | sort -n | awk '
    { v[NR] = $1 } END { if (NR == 0) exit 1; print (NR % 2 ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2) }') || return 1
  yardstick=$(sed -n -E 's/^reference: ([0-9.]+) ms CPU per call.*/\1/p' "$file" | head -n 1)
  [ -n "$median" ] && [ -n "$yardstick" ] || return 1
  printf '%s %s\n' "$median" "$yardstick"
}

# next FILE: the replan case's figure: the verdict line after its "ok" line.
next() {
  awk '
    /^(ok|not ok) [0-9]+ .*plans-heavy twin answers the approve step with its replan note/ { on = 1; next }
    on && /^# vbw next --json: [0-9.]+ ms / { sub(/^# vbw next --json: /, ""); sub(/ ms .*/, ""); print; exit }
    /^(ok|not ok) / { on = 0 }
  ' "$1" | grep . || return 1
}

case "${1-}" in
  compare) [ "$#" -eq 3 ] || { echo "$usage" >&2; exit 2; }; compare "$2" "$3" ;;
  guard) [ "$#" -eq 2 ] || { echo "$usage" >&2; exit 2; }; guard "$2" ;;
  next) [ "$#" -eq 2 ] || { echo "$usage" >&2; exit 2; }; next "$2" ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
