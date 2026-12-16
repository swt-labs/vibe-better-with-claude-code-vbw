#!/usr/bin/env bash
# check-schema-pins.sh ROOT: no test or tool spells the record's current schema number as a
# literal pin (R344). The number is VBW_SCHEMA_MAX in ROOT/plugin/lib/record.sh; tests and
# tools read it from the kernel. A pin is a line of ROOT/tests or ROOT/tools that holds the
# number beside schema_top, max_read, VBW_SCHEMA_MAX, 'currently', 'reads up to schema' or
# R248_SCHEMA. R248_SCHEMA in tests/standards.bats, the shape pin, is the one exception.
# Exit 0 when none, 1 naming each file:line, 2 on a wrong argument or a missing number.
set -euo pipefail
[ $# -eq 1 ] || { printf 'usage: check-schema-pins.sh ROOT\n' >&2; exit 2; }
root=$1
rec="$root/plugin/lib/record.sh"
[ -f "$rec" ] || { printf 'check-schema-pins.sh: no %s\n' "$rec" >&2; exit 2; }
max=$(sed -n 's/^VBW_SCHEMA_MAX=\([0-9][0-9]*\).*/\1/p' "$rec" | head -n 1)
[ -n "$max" ] || { printf 'check-schema-pins.sh: no VBW_SCHEMA_MAX in %s\n' "$rec" >&2; exit 2; }

words='schema_top|max_read|VBW_SCHEMA_MAX|currently|reads up to schema|R248_SCHEMA'
num="(^|[^0-9.])$max([^0-9]|\$)"
found=0
for d in tests tools; do
  [ -d "$root/$d" ] || continue
  hits=$(grep -rnIE -e "$num" "$root/$d" 2> /dev/null | grep -E -e "$words" || true)
  [ -n "$hits" ] || continue
  while IFS= read -r line; do
    rel=${line#"$root"/}
    file=${rel%%:*}
    rest=${rel#*:}
    ln=${rest%%:*}
    text=${rest#*:}
    [ "$file" = "tools/check-schema-pins.sh" ] && continue
    if [ "$file" = "tests/standards.bats" ] && [[ "$text" =~ ^R248_SCHEMA= ]]; then continue; fi
    printf 'check-schema-pins.sh: %s:%s pins schema %s; read it from VBW_SCHEMA_MAX in plugin/lib/record.sh\n' "$file" "$ln" "$max"
    found=1
  done <<< "$hits"
done
[ "$found" -eq 0 ] || exit 1
