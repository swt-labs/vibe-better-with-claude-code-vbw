#!/usr/bin/env bash
# vbw add PLAN FILE [--under HEADING] < LINES (R323, docs/workflows.md): add the lines on
# standard input to FILE, an add-only file of PLAN (plans[].adds), a building plan: at the end
# of the file, or at the end of the section under HEADING. No line already there changes. The
# placing and the kept list are in adds.sh. An empty HEADING (--under "") is refused (R346):
# it is never read as "at the end of the file". A refused add changes nothing.

cmd_add() {
  local usage="usage: vbw add PLAN FILE [--under HEADING] < LINES (HEADING is never empty)"
  [ $# -ge 2 ] || vbw_usage_error "$usage"
  local plan="$1" file="${2#./}" heading=""
  shift 2
  if [ "${1:-}" = --under ]; then
    [ $# -eq 2 ] || vbw_usage_error "$usage"
    heading="$2"
    [ -n "$heading" ] || vbw_die "the heading is empty
Next: name a heading line that is in the file, or add at the end without --under"
  else
    [ $# -eq 0 ] || vbw_usage_error "$usage"
  fi
  vbw_require_project
  # shellcheck source=adds.sh
  . "$VBW_LIB/adds.sh"
  local record status
  record=$(record_read)
  status=$(printf '%s' "$record" | jq -r --arg p "$plan" '[.plans[] | select(.id == $p) | .status][0] // "unknown"')
  [ "$status" != unknown ] || vbw_die "unknown plan $plan
Next: vbw show roadmap lists the plans"
  [ "$status" = building ] || vbw_die "$plan is not building ($status)
Next: add lines only while the plan builds"
  printf '%s' "$record" | jq -e --arg p "$plan" --arg f "$file" '.plans[] | select(.id == $p) | (.adds // []) | index($f) != null' > /dev/null \
    || vbw_die "$file is not one of $plan's add-only files
Next: a file the plan only adds lines to is listed in its adds; edit any other file of the plan as usual"

  cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
  mkdir -p "$(adds_dir)" || vbw_die "cannot create $(adds_dir)"
  local lines out dir
  lines=$(mktemp "$(adds_dir)/lines.XXXXXX") || vbw_die "cannot create a temporary file in $(adds_dir)"
  vbw_guard_add file "$lines"
  cat > "$lines"
  [ -s "$lines" ] || vbw_die "no lines to add
Next: send the lines on standard input: vbw add $plan $file < LINES"
  [ "$(LC_ALL=C tr -d '\0' < "$lines" | wc -c)" = "$(wc -c < "$lines")" ] \
    || vbw_die "the lines hold a NUL byte, which a text file never holds
Next: send text only"
  [ -z "$(tail -c 1 "$lines")" ] || printf '\n' >> "$lines"

  adds_lock
  [ -f "$file" ] || vbw_die "$file is not in the project
Next: an add-only file is a tracked text file"
  if [ -n "$heading" ]; then
    local n
    n=$(LC_ALL=C grep -cxF -- "$heading" "$file" || true)
    [ "$n" -gt 0 ] || vbw_die "$heading is not in $file
Next: name a heading line that is in the file, or add at the end without --under"
    [ "$n" -eq 1 ] || vbw_die "$heading appears $n times in $file
Next: name a heading that appears once, or add at the end without --under"
  fi
  dir=$(dirname "$file")
  out=$(mktemp "$dir/.vbw-add.XXXXXX") || vbw_die "cannot create a temporary file beside $file"
  vbw_guard_add file "$out"
  adds_place "$file" "$lines" "$heading" "$out" || vbw_die "cannot place the lines in $file"
  chmod "$(vbw_mode "$file")" "$out" 2> /dev/null || true
  mv "$out" "$file" || vbw_die "cannot write $file"
  vbw_guard_forget "$out"
  adds_record "$plan" "$file" "$heading" "$lines" "$(adds_next_seq)"
  adds_unlock
  vbw_out 'added %s lines to %s\n' "$(wc -l < "$lines" | tr -d ' ')" "$file"
}
