#!/usr/bin/env bash
# The end of the output that caught a break (R337). vbw mutate prints the last lines of each red
# check's output under a red break's result and keeps them in a file of their own in the clone's
# run store, $(git-common-dir)/vbw/break-output.json, never in the record (which would grow):
# {"PLAN/TARGET": {"CHECK": "last lines"}}. A break recorded again replaces its lines, and every
# write drops the breaks the record no longer holds. vbw show plan reads the file back; a red
# break without lines (another clone, a break recorded before) is said so plainly. Sourced by
# cmd-mutate.sh and cmd-show.sh.

# mutate_output_file: the file, in the clone's run store.
mutate_output_file() {
  local common
  common=$(vbw_git_common) || return 1
  vbw_out '%s/vbw/break-output.json\n' "$common"
}

# mutate_output_read: the kept lines as one JSON object, {} when none are kept or the file is unreadable.
mutate_output_read() {
  local file
  file=$(mutate_output_file) || { printf '{}\n'; return 0; }
  jq -c 'if type == "object" then . else {} end' "$file" 2> /dev/null || printf '{}\n'
}

# mutate_output_lines RESULTS: the printable lines of each red check of RESULTS (a JSON object of
# check results): the check's id, then its output tail, each line indented '    | '.
mutate_output_lines() {
  printf '%s' "$1" | jq -r '[to_entries[] | select(.value.status == "fail" and ((.value.tail // "") | length) > 0)]
    | .[] | "  \(.key) output:", (.value.tail | split("\n")[] | "    | " + .)'
}

# mutate_output_keep PLAN TARGET TAILS: keep TAILS ({CHECK: lines}, {} for a break without red
# lines) as the lines of PLAN's break TARGET, replacing the earlier ones, and drop every break the
# record no longer holds. A failed write never fails the break: the lines are a convenience.
mutate_output_keep() {
  local file dir tmp lock cur
  file=$(mutate_output_file) || return 0
  dir=$(dirname "$file")
  mkdir -p "$dir" 2> /dev/null || return 0
  lock="$dir/break-output.lock"
  vbw_lock_take "$lock" "break-output"
  cur=$(mutate_output_read)
  tmp=$(mktemp "$dir/break-output.XXXXXX") || { vbw_guard_drop "$lock"; return 0; }
  vbw_guard_add file "$tmp"
  if printf '%s' "$cur" | jq -c --arg k "$1/$2" --argjson t "$3" --slurpfile rec "$VBW_RECORD" '
    (if ($t | length) > 0 then .[$k] = $t else del(.[$k]) end) as $o
    | ([$rec[0].plans[] | .id as $p | (.mutations // [])[]
        | "\($p)/" + (if .rule then "\(.rule.req).\(.rule.k)" elif .task then "task\(.task)" else empty end)] | unique) as $held
    | $o | with_entries(select(.key as $x | $held | index($x) != null))' > "$tmp" 2> /dev/null; then
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
  fi
  vbw_guard_drop "$tmp"
  vbw_guard_drop "$lock"
  return 0
}
