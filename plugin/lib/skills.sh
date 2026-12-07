#!/usr/bin/env bash
# Skills a project grants to VBW's agents (R319): the name form, VBW's own skills
# (never granted) and where a skill's SKILL.md is looked for. Sourced by cmd-config.sh;
# needs VBW_ROOT, VBW_PLUGIN and vbw_claude_dir.

# skills_name_ok NAME: lowercase letters, digits and hyphens, 1 to 64 characters.
skills_name_ok() {
  [ "${#1}" -ge 1 ] && [ "${#1}" -le 64 ] || return 1
  case "$1" in *[!a-z0-9-]*) return 1 ;; esac
  return 0
}

# skills_own NAME: succeeds when NAME is a folder under the plugin's skills folder
# (one of VBW's own skills, such as vibe, help or skills).
skills_own() {
  [ -d "$VBW_PLUGIN/skills/$1" ]
}

# skills_paths NAME: the two SKILL.md paths looked at, the project's first.
skills_paths() {
  printf '%s\n' "$VBW_ROOT/.claude/skills/$1/SKILL.md" "$(vbw_claude_dir)/skills/$1/SKILL.md"
}

# skills_find NAME: print the folder of the first path that is a non-empty readable
# file (the project's copy wins); fails when neither is.
skills_find() {
  local p
  while IFS= read -r p; do
    if [ -f "$p" ] && [ -r "$p" ] && [ -s "$p" ]; then
      printf '%s\n' "${p%/SKILL.md}"
      return 0
    fi
  done < <(skills_paths "$1")
  return 1
}

# skills_description FILE: the description of a SKILL.md's frontmatter as one line (a
# folded or multi-line value is joined with single spaces, surrounding quotes removed), or
# 'no description' when there is none. Plain awk, no YAML library.
skills_description() {
  local d
  d=$(awk '
    NR == 1 { if ($0 !~ /^---[ \t\r]*$/) exit; next }
    /^---[ \t\r]*$/ { exit }
    { sub(/\r$/, "") }
    on && /^[ \t]+[^ \t]/ { v = v " " $0; next }
    on { exit }
    /^description[ \t]*:/ { on = 1; sub(/^description[ \t]*:[ \t]*/, ""); v = $0 }
    END { print v }
  ' "$1" 2>/dev/null)
  # join runs of white space, drop a folded-style marker, then surrounding quotes
  d=$(printf '%s' "$d" | tr -s ' \t' '  ' | sed -e 's/^ //' -e 's/ $//' -e 's/^[>|][+-]\{0,1\} *//')
  case "$d" in
    \"*\") d=${d#\"}; d=${d%\"} ;;
    \'*\') d=${d#\'}; d=${d%\'} ;;
  esac
  if [ -z "$d" ]; then printf 'no description\n'; else printf '%s\n' "$d"; fi
}
