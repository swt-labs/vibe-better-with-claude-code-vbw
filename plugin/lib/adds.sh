#!/usr/bin/env bash
[ -z "${VBW_LOADED_ADDS:-}" ] || return 0 # load once per process (R299)
VBW_LOADED_ADDS=1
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

# adds_forget_file PLAN FILE: the plan's amendment moved FILE to its files; only FILE's entries leave
# its kept list, in one atomic write. The other files' entries stay. Call with the lock held.
adds_forget_file() {
  local kept tmp
  kept=$(adds_kept "$1")
  [ -f "$kept" ] || return 0
  tmp=$(mktemp "$(adds_dir)/tmp.XXXXXX") || vbw_die "cannot create a temporary file in $(adds_dir)"
  vbw_guard_add file "$tmp"
  jq -c --arg f "$2" '.adds |= map(select(.file != $f))' "$kept" > "$tmp" || vbw_die "cannot write the kept list of $1"
  mv "$tmp" "$kept" || vbw_die "cannot write $kept"
  vbw_guard_forget "$tmp"
}

# The rest serves vbw commit, vbw plan done and vbw plan reset. An add-only file in the working
# tree is HEAD plus the uncommitted recorded lines of the building plans. adds_inspect lines each
# added line of the working file up with the kept list entry that put it there (the entry's lines
# are one run of added lines; an entry for the end of the file looks from the end of the file
# backwards, one under a heading from the top, so equal lines of two plans keep their places).
# Call all of them with the adds lock held and the project folder as the working folder.

# adds_entries FILE OUT: the uncommitted entries of every kept list for FILE in finish order, one
# "H<plan><TAB>e|h" line (e: end of the file, h: under a heading) and an "L<line>" per line.
adds_entries() {
  local lists=() f
  for f in "$(adds_dir)"/*.json; do [ -f "$f" ] && lists+=("$f"); done
  : > "$2"
  [ ${#lists[@]} -gt 0 ] || return 0
  jq -rs --arg f "$1" '[.[] | .plan as $p | .adds[] | select(.file == $f and (.committed | not)) | . + {p: $p}] | sort_by(.seq)[]
    | "H\(.p)\t\(if .place == "" then "e" else "h" end)", (.lines[] | "L" + .)' "${lists[@]}" > "$2"
}

# adds_inspect FILE: sets ADDS_DIR (a folder of this call's files, adds_release gives it back) holding
# h and w (HEAD's and the working file, each ending in a line ending), own (per added line of w
# "NUMBER<TAB>PLAN", or "-" when no entry holds it) and bad (the first line of HEAD's FILE that the
# working file changed or removed, empty when none).
adds_inspect() {
  ADDS_DIR=$(mktemp -d "$(adds_dir)/inspect.XXXXXX") || vbw_die "cannot create a temporary folder in $(adds_dir)"
  vbw_guard_add dir "$ADDS_DIR"
  local d="$ADDS_DIR"
  git show "HEAD:$1" 2> /dev/null | LC_ALL=C awk '{ print }' > "$d/h" || vbw_die "$1 is not in HEAD"
  LC_ALL=C awk '{ print }' "$1" > "$d/w"
  adds_entries "$1" "$d/e"
  { diff "$d/h" "$d/w" || true; } | LC_ALL=C awk '
    /^[0-9,]+a[0-9,]+$/ { s = $0; sub(/^[0-9,]+a/, "", s); n = split(s, r, ","); print "R " r[1] " " (n > 1 ? r[2] : r[1]); next }
    /^[0-9,]+[cd][0-9,]+$/ { want = 1; next }
    want && /^< / { print "B " substr($0, 3); want = 0 }' > "$d/diff"
  { grep '^B ' "$d/diff" || true; } | head -n 1 | sed 's/^B //' > "$d/bad"
  ADDS_BAD=$(cat "$d/bad")
  { grep '^R ' "$d/diff" || true; } | sed 's/^R //' > "$d/ranges"
  LC_ALL=C ADDS_E="$d/e" ADDS_R="$d/ranges" awk '
    BEGIN {
      while ((getline l < ENVIRON["ADDS_E"]) > 0) {
        if (substr(l, 1, 1) == "H") { ne++; t = index(l, "\t"); ep[ne] = substr(l, 2, t - 2); ek[ne] = substr(l, t + 1); en[ne] = 0 }
        else { en[ne]++; el[ne, en[ne]] = substr(l, 2) }
      }
      while ((getline l < ENVIRON["ADDS_R"]) > 0) { split(l, r, " "); for (i = r[1]; i <= r[2]; i++) added[i] = 1 }
    }
    { w[++n] = $0 }
    function fits(e, s,   k, p) {
      for (k = 0; k < en[e]; k++) { p = s + k; if (p > n || !added[p] || (p in owner) || w[p] != el[e, k + 1]) return 0 }
      return 1
    }
    END {
      for (e = 1; e <= ne; e++) {
        if (ek[e] == "e") { for (s = n - en[e] + 1; s >= 1; s--) if (fits(e, s)) break; if (s < 1) continue }
        else { for (s = 1; s + en[e] - 1 <= n; s++) if (fits(e, s)) break; if (s + en[e] - 1 > n) continue }
        for (k = 0; k < en[e]; k++) owner[s + k] = ep[e]
      }
      for (p = 1; p <= n; p++) if (added[p]) print p "\t" ((p in owner) ? owner[p] : "-")
    }' "$d/w" > "$d/own"
}

# adds_release: give the folder of adds_inspect back.
adds_release() { vbw_guard_drop "$ADDS_DIR"; }

# adds_line N: line N of the working file adds_inspect read.
adds_line() { sed -n "${1}p" "$ADDS_DIR/w"; }

# adds_judge FILE: after adds_inspect, die naming FILE and the line when the working file changed or
# removed a line of HEAD or holds an added line no kept list entry holds.
adds_judge() {
  local n
  [ -z "$ADDS_BAD" ] || vbw_die "$1: a line that is in HEAD was changed or removed: $ADDS_BAD
Next: an add-only file only gains lines: put the line back"
  n=$(awk -F '\t' '$2 == "-" { print $1; exit }' "$ADDS_DIR/own")
  [ -z "$n" ] || vbw_die "$1: the line $(adds_line "$n") was added by no plan (no vbw add recorded it)
Next: take the line out, or add it with vbw add PLAN $1"
}

# adds_pending PLAN FILE: succeeds when the plan's kept list holds lines of FILE not committed yet.
adds_pending() {
  local kept
  kept=$(adds_kept "$1")
  [ -f "$kept" ] && jq -e --arg f "$2" 'any(.adds[]; .file == $f and (.committed | not))' "$kept" > /dev/null
}

# adds_without PLAN MODE: the working file of adds_inspect on standard output without the lines of
# the plan (MODE own, a reset) or of every other plan (MODE others, a commit).
adds_without() {
  awk -F '\t' -v p="$1" -v m="$2" -v own="$ADDS_DIR/own" '
    BEGIN { while ((getline l < own) > 0) { split(l, a, "\t"); o[a[1]] = a[2] } }
    { if (!(NR in o)) print; else if (m == "own" ? o[NR] != p : o[NR] == p) print }' "$ADDS_DIR/w"
}

# adds_blob PLAN FILE: the content to commit for the add-only file FILE (HEAD plus exactly the
# plan's lines) as a git blob; sets ADDS_BLOB. Dies naming the file when the working file is not
# HEAD plus recorded lines, or does not hold every line the plan recorded.
adds_blob() {
  local mine want tmp
  adds_inspect "$2"
  adds_judge "$2"
  mine=$(awk -F '\t' -v p="$1" '$2 == p' "$ADDS_DIR/own" | wc -l | tr -d ' ')
  want=$(awk -v p="$1" '/^H/ { on = (substr($0, 2, index($0, "\t") - 2) == p); next } on' "$ADDS_DIR/e" | wc -l | tr -d ' ')
  [ "$mine" = "$want" ] || vbw_die "$2: $1's lines are not all in the file ($mine of $want found): the file is not HEAD plus exactly the plan's lines
Next: vbw plan reset $1 takes the plan's lines out, then build it again"
  tmp="$ADDS_DIR/commit"
  adds_without "$1" others > "$tmp"
  # shellcheck disable=SC2034 # read by vbw commit
  ADDS_BLOB=$(git hash-object -w "$tmp") || vbw_die "cannot store the content of $2"
  adds_release
}

# adds_mark PLAN FILE: the plan's lines of FILE are committed (kept list, atomically).
adds_mark() {
  local kept tmp
  kept=$(adds_kept "$1")
  tmp=$(mktemp "$(adds_dir)/tmp.XXXXXX") || vbw_die "cannot create a temporary file in $(adds_dir)"
  vbw_guard_add file "$tmp"
  jq -c --arg f "$2" '.adds |= map(if .file == $f then .committed = true else . end)' "$kept" > "$tmp" \
    || vbw_die "cannot write the kept list of $1"
  mv "$tmp" "$kept" || vbw_die "cannot write $kept"
  vbw_guard_forget "$tmp"
}

# adds_commit MESSAGE TRAILERS FILE...: ADDS_FILES (add-only files) and ADDS_BLOBS (their content to
# commit) go into one commit of the project's own repository with the project's changed FILEs, built
# in a temporary index so the user's index and the working files stay as they are; the index then
# takes HEAD for those paths, as git commit --only does. Sets VBW_COMMITTED and VBW_COMMITS as
# vbw_commit_paths does; returns 2 with VBW_COMMIT_ERR when git refuses.
adds_commit() {
  local msg="$1" trailers="$2" idx f i mode rels=() changed=() paths=()
  shift 2
  VBW_COMMITTED=()
  VBW_COMMITS=()
  VBW_COMMIT_ERR=
  idx="$(adds_dir)/index.$$"
  vbw_guard_add file "$idx"
  vbw_plan_paths "$@"
  while IFS= read -r -d '' f; do rels+=("$f"); done < <(vbw_in_repo "")
  if [ ${#rels[@]} -gt 0 ]; then
    while IFS= read -r -d '' _ && IFS= read -r -d '' f; do changed+=("$f"); done < <(vbw_changed "" "${rels[@]}")
  fi
  if ! { GIT_INDEX_FILE="$idx" git read-tree HEAD \
    && { [ ${#changed[@]} -eq 0 ] || GIT_INDEX_FILE="$idx" git add --all -- "${changed[@]}"; }; }; then
    VBW_COMMIT_ERR="git could not prepare the commit in the project"
    return 2
  fi
  i=0
  for f in "${ADDS_FILES[@]}"; do
    mode=$(git ls-tree HEAD -- "$f" | cut -c1-6)
    GIT_INDEX_FILE="$idx" git update-index --cacheinfo "$mode,${ADDS_BLOBS[$i]},$f" || { VBW_COMMIT_ERR="git could not prepare $f"; return 2; }
    paths+=("$f")
    i=$((i + 1))
  done
  GIT_INDEX_FILE="$idx" git commit --quiet -m "$msg" ${trailers:+-m "$trailers"} || {
    # shellcheck disable=SC2034 # read by vbw commit
    VBW_COMMIT_ERR="git commit failed in the project"
    return 2
  }
  vbw_guard_drop "$idx"
  git reset -q -- ${changed[@]+"${changed[@]}"} "${paths[@]}"
  VBW_COMMITS+=("	$(git rev-parse --short HEAD)	$((${#changed[@]} + ${#paths[@]}))")
  for f in ${changed[@]+"${changed[@]}"} "${paths[@]}"; do VBW_COMMITTED+=("$f"); done
}

# adds_reset PLAN FILE: take the plan's uncommitted lines out of FILE (other plans' lines stay).
adds_reset() {
  local out dir
  [ -f "$2" ] || return 0
  adds_inspect "$2"
  dir=$(dirname "$2")
  out=$(mktemp "$dir/.vbw-add.XXXXXX") || vbw_die "cannot create a temporary file beside $2"
  vbw_guard_add file "$out"
  adds_without "$1" own > "$out"
  chmod "$(vbw_mode "$2")" "$out" 2> /dev/null || true
  mv "$out" "$2" || vbw_die "cannot write $2"
  vbw_guard_forget "$out"
  adds_release
}
