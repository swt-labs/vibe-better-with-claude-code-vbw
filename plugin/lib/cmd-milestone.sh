#!/usr/bin/env bash
# vbw milestone start TITLE [TODO...] | rename TITLE.
# start opens the next milestone once the current one has shipped. Shipped
# requirements, plans and checks stay in the record: their checks keep running
# in every vbw prove, so later work cannot silently break shipped work. The new
# milestone starts with no requirements (vbw next: spec), except the [human]
# ones the user skipped at ship (later): they move in, open, with their history.
# rename names the current milestone (vbw init calls M1 "First milestone");
# a shipped or parked milestone keeps the name it left with. A parked milestone
# (the loop gave it up, with a reason) is left behind exactly like a shipped one.

cmd_milestone() {
  { [ $# -ge 2 ] && [ "$1" = start ] && [ -n "$2" ]; } || { [ $# -eq 2 ] && [ "$1" = rename ] && [ -n "$2" ]; } \
    || vbw_usage_error "usage: vbw milestone start TITLE [TODO...] | milestone rename TITLE"
  vbw_require_project
  if [ "$1" = rename ]; then
    record_read | jq -e '(.milestone.status == "active")' > /dev/null \
      || vbw_die "$(record_read | jq -r '"\(.milestone.id) has \(if .milestone.status == "parked" then "been parked" else "shipped" end): start the next one (vbw milestone start TITLE)"')"
    record_update '.milestone.title = $t' --arg t "$2"
    jq -r '"\(.milestone.id) is now \(.milestone.title)"' "$VBW_RECORD"
    return 0
  fi
  record_read | jq -e '(.milestone.status == "shipped" or .milestone.status == "parked")' > /dev/null \
    || vbw_die "$(record_read | jq -r '"\(.milestone.id) is not shipped yet: finish it first (vbw next)"')"
  # The backlog items the milestone is for (R370): each must exist, be open or in progress, and be named once.
  local title=$2 todos="[]" bad
  shift 2
  if [ $# -gt 0 ]; then
    todos=$(printf '%s\n' "$@" | jq -R . | jq -sc .)
    bad=$(record_read | jq -r --argjson ids "$todos" '. as $r | [range(0; $ids | length) as $i | $ids[$i] as $id
      | ([$r.todos[] | select(.id == $id)][0]) as $t
      | if ($ids[0:$i] | index($id)) != null then "\($id) is named twice"
        elif $t == null then "\($id) does not exist"
        elif ($t.status != "open" and $t.status != "in_progress") then "\($id) is \($t.status)"
        else empty end][0] // empty')
    [ -z "$bad" ] || vbw_die "$bad: a milestone is started for open backlog items only"$'\nNext: vbw todo list, then vbw milestone start "<title>" with the ids of open items, each once'
  fi
  # Every known session's current figures become the new milestone's baseline.
  local base="{}" sid figs
  # shellcheck source=costs.sh
  . "$VBW_LIB/costs.sh"
  while IFS= read -r sid; do
    [ -n "$sid" ] || continue
    figs=$(costs_figures "$sid")
    [ "$figs" = null ] || base=$(printf '%s' "$base" | jq -c --arg s "$sid" --arg at "$(vbw_now)" --argjson f "$figs" '.[$s] = $f + {at: $at}')
  done < <(costs_sessions)
  record_update '"M\((.milestone.id | ltrimstr("M") | tonumber) + 1)" as $n
    | .milestone = {id: $n, title: $t, status: "active", started: $now} + (if ($ids | length) > 0 then {todos: $ids} else {} end)
    | (.todos[] | select(. as $x | $ids | index($x.id) != null)).status = "in_progress"
    | .costs.runs = (.costs.runs // []) | .costs.milestones = ((.costs.milestones // {}) + {($n): {baseline: $base}})
    | (.requirements[] | select(.later == true)) |= (.milestone = $n | .status = "open" | del(.skipped, .later))' \
    --arg t "$title" --argjson base "$base" --arg now "$(vbw_now)" --argjson ids "$todos"
  record_commit "chore(vbw): start $(jq -r .milestone.id "$VBW_RECORD")"
  # The unit time the milestone starts with stays in this clone, never in the record: vbw ship compares.
  # shellcheck source=unittime.sh
  . "$VBW_LIB/unittime.sh"
  unittime_start "$(jq -r .milestone.id "$VBW_RECORD")"
  jq -r '"started \(.milestone.id) \(.milestone.title)\(if .milestone.todos then " for \(.milestone.todos | join(", ")) (in progress)" else "" end): add its requirements to .vbw/spec.md (vbw spec add)"' "$VBW_RECORD"
}
