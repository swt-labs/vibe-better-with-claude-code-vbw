#!/usr/bin/env bash
# check-plugin-copies.sh [ROOT]: no test or test helper copies the whole plugin with cp (R372).
# A whole-plugin cp -R, -r or -a of $PLUGIN_ROOT, "$PLUGIN_ROOT/", "$PLUGIN_ROOT/." or the
# ${PLUGIN_ROOT} forms reads every file of the plugin, so the proof sees all of them as read
# by the test. A test makes its copy with vbw_plugin_copy (tests/plugin-copy.bash) instead.
# Looks in ROOT/tests/*.bats and ROOT/tests/*.bash, skips comment lines and the helper
# tests/plugin-copy.bash itself, names each copy as file:line, and exits 1 when there is one.
set -euo pipefail
root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
# cp, a flag word holding R, r or a, then any operands up to one that is the whole plugin.
whole='(^|[[:space:];&|(])cp[[:space:]]+-[A-Za-z]*[Rra][A-Za-z]*[[:space:]]+([^[:space:]]+[[:space:]]+)*"?\$\{?PLUGIN_ROOT\}?/?\.?"?([[:space:]]|$)'
status=0
for f in "$root"/tests/*.bats "$root"/tests/*.bash; do
  [ -f "$f" ] || continue
  [ "$(basename "$f")" = plugin-copy.bash ] && continue
  hits=$(grep -nE "$whole" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' || true)
  [ -n "$hits" ] || continue
  while IFS= read -r line; do
    printf 'tests/%s:%s: a copy of the whole plugin; use vbw_plugin_copy\n' "$(basename "$f")" "$line" >&2
  done <<EOF
$hits
EOF
  status=1
done
exit "$status"
