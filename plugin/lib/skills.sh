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

# skills_root: the project's folder as the session spells it: the working folder less its
# path inside the project, when that names the project (VBW_ROOT is the symlink-free path
# git reports, which differs where the project's path crosses a link, as /var does on macOS);
# VBW_ROOT otherwise. The folder a skill is named by, so the agent reads where the user sees it.
skills_root() {
  local pre l
  pre=$(git rev-parse --show-prefix 2> /dev/null) || pre=
  l=${PWD%/}
  if [ -n "$pre" ]; then
    case "$l" in *"/${pre%/}") l=${l%"/${pre%/}"} ;; *) l= ;; esac
  fi
  if [ -n "$l" ] && [ "$(cd "$l" 2> /dev/null && pwd -P)" = "$VBW_ROOT" ]; then printf '%s\n' "$l"; else printf '%s\n' "$VBW_ROOT"; fi
}

# skills_paths NAME: the two SKILL.md paths looked at, the project's first.
skills_paths() {
  printf '%s\n' "$(skills_root)/.claude/skills/$1/SKILL.md" "$(vbw_claude_dir)/skills/$1/SKILL.md"
}

# skills_find NAME: print the folder of the first path that is a non-empty readable
# file (the project's copy wins); fails when neither is.
skills_find() {
  local p
  for p in "$(skills_root)/.claude/skills/$1/SKILL.md" "$(vbw_claude_dir)/skills/$1/SKILL.md"; do
    if [ -f "$p" ] && [ -r "$p" ] && [ -s "$p" ]; then
      printf '%s\n' "${p%/SKILL.md}"
      return 0
    fi
  done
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

# skills_body FILE: FILE's text after its frontmatter, byte for byte (the whole file when it
# has none: its first line is not a --- line, or the block never closes).
skills_body() {
  local n
  n=$(awk 'NR == 1 { if ($0 !~ /^---[ \t\r]*$/) exit; next } /^---[ \t\r]*$/ { print NR; exit }' "$1") || return $?
  if [ -n "$n" ]; then tail -n +"$((n + 1))" "$1"; else cat "$1"; fi
}

# skills_unreadable NAME: stops the step naming the skill and the path VBW read: the first
# SKILL.md that exists (empty or unreadable), else the project's.
skills_unreadable() {
  local p path
  path=$(skills_paths "$1" | sed -n 1p)
  while IFS= read -r p; do
    if [ -e "$p" ]; then path=$p; break; fi
  done < <(skills_paths "$1")
  vbw_die "skill $1 cannot be read: $path"$'\n'"Next: restore the file, or take the skill off the plan with vbw apply --patch"
}

# skills_delivery_json NEXT WORK GRANTED: the skills a build or fix step's agents get (R321),
# JSON {plans: {plan: [names]}, texts: {name: {folder, text}}} at the build action and
# {fixes: {fix: [names]}, texts} at the fix action; nothing printed when no plan of the step
# names a skill or at any other action (the prove action checks the open fixes' skills the same
# way and prints nothing, so an unreadable skill stops the step before the fix step it leads
# to). WORK is the pass's small digest of the plans naming a skill and of the fixes
# (never the record: it is large), GRANTED
# the granted names as a JSON array. A plan naming a skill no longer granted, and a named
# skill whose SKILL.md cannot be read, stop the command. The text reaches jq through
# --rawfile and is never run or expanded.
skills_delivery_json() {
  local sel names n dir acc="{}" bad
  case $1 in *'"action":"build"'* | *'"action":"fix"'* | *'"action":"prove"'*) ;; *) return 0 ;; esac
  # shellcheck disable=SC2016
  sel=$(printf '%s' "$2" | jq -c --argjson g "$3" --slurpfile nx <(printf '%s' "$1") '$nx[0] as $n | . as $all
    | (if $n.action == "build" then "plans" else "fixes" end) as $key
    | (if $n.action == "build" then
        [.plans[] | select(.id as $i | $n.detail.plans | index($i)) | select((.skills // []) | length > 0) | {k: .id, plans: [.], names: .skills}]
      else
        [.plans as $ps | .fixes[] | select(.id as $i | ($n.detail.fixes // [$all.fixes[] | select(.status == "open") | .id]) | index($i)) | . as $f
          | [$ps[] | select((.skills // []) | length > 0)
              | select(if $f.req != null then ((.reqs // []) | index($f.req)) != null
                       else (.files // []) as $pf | ($f.files // []) | any(. as $x | $pf | index($x) != null) end)] as $s
          | select($s | length > 0)
          | {k: $f.id, plans: $s, names: ([$s[].skills[]] | reduce .[] as $x ([]; if index($x) then . else . + [$x] end))}]
      end) as $e
    | {key: $key, map: ($e | map({(.k): .names}) | add // {}),
       bad: ([$e[].plans[] | . as $p | $p.skills[] | select(. as $s | $g | index($s) | not) | "\($p.id) \(.)"] | first // "")}') || return $?
  [ "$(printf '%s' "$sel" | jq '.map | length')" -gt 0 ] || return 0
  bad=$(printf '%s' "$sel" | jq -r '.bad')
  if [ -n "$bad" ]; then
    vbw_die "${bad%% *} names the skill ${bad#* }, which is no longer granted: grant it again with vbw config set skills, or take it off the plan with vbw apply --patch"
  fi
  names=$(printf '%s' "$sel" | jq -r '[.map[][]] | unique[]')
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    dir=$(skills_find "$n") || skills_unreadable "$n"
    acc=$(printf '%s' "$acc" | jq -c --arg n "$n" --arg f "$dir" --rawfile t <(skills_body "$dir/SKILL.md") '. + {($n): {folder: $f, text: $t}}') || return $?
  done <<EOL
$names
EOL
  # the proof that comes before a fix step only checks: its answer carries no skill
  case $1 in *'"action":"prove"'*) return 0 ;; esac
  printf '%s' "$sel" | jq -c --slurpfile texts <(printf '%s' "$acc") '{(.key): .map, texts: $texts[0]}'
}
