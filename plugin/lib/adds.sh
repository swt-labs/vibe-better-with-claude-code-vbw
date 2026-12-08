#!/usr/bin/env bash
# Add-only files (R323, docs/workflows.md): the helpers vbw add, vbw commit, vbw plan done and
# vbw plan reset share. Plans that only add lines to one shared file (plans[].adds) put their
# lines there with vbw add; one lock for the project's adds is held around reading the file,
# placing the lines, writing the file (temporary file and rename) and the plan's kept list
# .vbw/runtime/adds/PLAN.json: {"plan": PLAN, "adds": [{"seq", "file", "place", "lines"}]}.
# place is the heading the lines went under, or "" for the end of the file. seq counts the
# project's adds in finish order, so lines added to one spot sit in that order. The list is
# kept until the plan is done or reset (adds_forget). Lines travel as bytes through files,
# never on a command line.

# adds_dir: the folder of the kept lists.
adds_dir() { printf '%s\n' "$VBW_RUNTIME/adds"; }

# adds_kept PLAN: the path of the plan's kept list.
adds_kept() { printf '%s/%s.json\n' "$(adds_dir)" "$1"; }

# adds_lock, adds_unlock: the one lock for the project's adds (broken when stale as the record
# lock is).
adds_lock() {
  mkdir -p "$(adds_dir)" || vbw_die "cannot create $(adds_dir)"
  vbw_lock_take "$VBW_RUNTIME/adds.lock" "the add-only files"
}
adds_unlock() { vbw_guard_drop "$VBW_RUNTIME/adds.lock"; }

# adds_next_seq: the sequence number of the next add (one past the highest kept). Call with the
# lock held.
adds_next_seq() {
  local lists=() f
  for f in "$(adds_dir)"/*.json; do [ -f "$f" ] && lists+=("$f"); done
  if [ ${#lists[@]} -eq 0 ]; then printf '1\n'; return; fi
  jq -s '([.[].adds[].seq] | max // 0) + 1' "${lists[@]}"
}

# adds_place FILE LINES HEADING OUT: OUT is FILE with the lines of the file LINES (each ending
# in a line ending) placed at the end of FILE, or, with a HEADING, at the end of the section
# under that whole line: the section runs to the next markdown heading of the same or a higher
# level (a heading inside a code fence is no heading), else to the end of the file, and the
# lines go after its last non-blank line (after the heading itself when it holds none). A last
# line of FILE with no line ending gets one first, so nothing is glued.
adds_place() {
  LC_ALL=C ADDS_HEADING="$3" ADDS_LINES="$2" awk '
    function level(s,   n) { n = 0; while (substr(s, n + 1, 1) == "#") n++; return (n >= 1 && n <= 6 && (length(s) == n || substr(s, n + 1, 1) == " ")) ? n : 0 }
    BEGIN { while ((getline l < ENVIRON["ADDS_LINES"]) > 0) add[++na] = l; head = ENVIRON["ADDS_HEADING"] }
    { line[++n] = $0 }
    END {
      at = n
      if (head != "") {
        for (i = 1; i <= n; i++) if (line[i] == head) { h = i; break }
        hl = level(head); if (hl == 0) hl = 7
        fence = 0; last = h
        for (i = h + 1; i <= n; i++) {
          if (line[i] ~ /^(```|~~~)/) fence = !fence
          if (!fence) { l = level(line[i]); if (l > 0 && l <= hl) break }
          if (line[i] !~ /^[ \t\r]*$/) last = i
        }
        at = last
      }
      for (i = 1; i <= at; i++) print line[i]
      for (i = 1; i <= na; i++) print add[i]
      for (i = at + 1; i <= n; i++) print line[i]
    }' "$1" > "$4"
}

# adds_record PLAN FILE HEADING LINES SEQ: add the add to the plan's kept list, atomically.
adds_record() {
  local kept tmp
  kept=$(adds_kept "$1")
  tmp=$(mktemp "$(adds_dir)/tmp.XXXXXX") || vbw_die "cannot create a temporary file in $(adds_dir)"
  vbw_guard_add file "$tmp"
  { if [ -f "$kept" ]; then cat "$kept"; else printf '{"plan": "%s", "adds": []}' "$1"; fi; } \
    | jq -c --arg f "$2" --arg h "$3" --rawfile l "$4" --argjson s "$5" \
      '.adds += [{seq: $s, file: $f, place: $h, lines: ($l | split("\n")[:-1])}]' > "$tmp" \
    || vbw_die "cannot write the kept list of $1"
  mv "$tmp" "$kept" || vbw_die "cannot write $kept"
  vbw_guard_forget "$tmp"
}

# adds_forget PLAN: the plan is done or reset; its kept list goes. Call with the lock held.
adds_forget() { rm -f "$(adds_kept "$1")"; }
