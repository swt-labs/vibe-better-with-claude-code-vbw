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

# skills_granted_json RECORD: the granted skills as a JSON array [{name, description}] in the
# order granted (R320), for the plan step's answer. RECORD is the record or its slim copy. A
# project with no granted skill gets nothing printed, reads no file and runs no jq. A
# granted skill whose SKILL.md cannot be read stops the command naming the skill and both
# paths looked at. The record reaches jq through a pipe; each line "name<TAB>description"
# reaches the last jq through a pipe too (a description holds no tab: skills_description
# joins white space).
skills_granted_json() {
  # cheap prefilter: the text names no skills, so none is granted
  case $1 in *'"skills":['*) ;; *) return 0 ;; esac
  local names n dir lines="" p1 p2
  names=$(printf '%s' "$1" | jq -r '(.settings.skills // [])[]') || return $?
  [ -n "$names" ] || return 0
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    if ! dir=$(skills_find "$n"); then
      p1=$(skills_paths "$n" | sed -n 1p)
      p2=$(skills_paths "$n" | sed -n 2p)
      vbw_die "skill $n cannot be read: SKILL.md is missing or empty at $p1 and at $p2"$'\n'"Next: see vbw tools for what is granted, then restore the file or drop the skill with vbw config set skills (without $n)"
    fi
    lines="$lines$n"$'\t'"$(skills_description "$dir/SKILL.md")"$'\n'
  done <<EOL
$names
EOL
  printf '%s' "$lines" | jq -Rsc '[split("\n")[] | select(length > 0) | split("\t") | {name: .[0], description: (.[1:] | join("\t"))}]'
}
