#!/usr/bin/env bash
# vbw tools [--json] | answer yes|no: whether the user allowed VBW to look for
# the best tools for this project (docs/tools.md). The answer and its time live
# in the project record (project.tools), so the question is asked once per
# project, whatever the session or worktree. Nothing here searches or installs.
# vbw tools also lists the skills granted to VBW's agents, and vbw tools installed
# lists the skills installed for this project and for all projects (R319).

# tools_granted_lines: one line per granted skill, or the line saying none is granted.
tools_granted_lines() {
  local names n found p1 p2 user
  names=$(record_read | jq -r '(.settings.skills // [])[]')
  if [ -z "$names" ]; then
    printf "skills granted to VBW's agents: none (grant one with vbw config set skills NAME or /vbw:skills)\n"
    return 0
  fi
  # shellcheck source=skills.sh
  . "$VBW_LIB/skills.sh"
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    if found=$(skills_find "$n"); then
      printf 'skill granted: %s (%s)\n' "$n" "$found"
      user="$(vbw_claude_dir)/skills/$n"
      if [ "$found" != "$user" ] && [ -f "$user/SKILL.md" ]; then
        printf "skill %s: the copy in %s is not used (the project's copy wins)\n" "$n" "$user"
      fi
    else
      p1=$(skills_paths "$n" | sed -n 1p)
      p2=$(skills_paths "$n" | sed -n 2p)
      printf 'skill granted: %s is missing (looked at %s and %s)\n' "$n" "$p1" "$p2"
    fi
  done <<EOL
$names
EOL
}

# tools_installed_lines: one line per installed skill of the skill-name form that is not
# VBW's own, the project's folder first; a name in both folders once, as this project's.
tools_installed_lines() {
  local granted seen="" any=0 scope dir d n f
  # shellcheck source=skills.sh
  . "$VBW_LIB/skills.sh"
  granted=" $(record_read | jq -r '(.settings.skills // []) | join(" ")') "
  for scope in project user; do
    if [ "$scope" = project ]; then dir="$VBW_ROOT/.claude/skills"; else dir="$(vbw_claude_dir)/skills"; fi
    [ -d "$dir" ] || continue
    for d in "$dir"/*/; do
      [ -d "$d" ] || continue
      n=$(basename "$d")
      skills_name_ok "$n" || continue
      ! skills_own "$n" || continue
      case "$seen" in *" $n "*) continue ;; esac
      [ -f "$d/SKILL.md" ] && [ -r "$d/SKILL.md" ] && [ -s "$d/SKILL.md" ] || continue
      seen="$seen $n "
      any=1
      if [ "$scope" = project ]; then f="$n (this project)"; else f="$n (all projects)"; fi
      case "$granted" in *" $n "*) f="$f, granted" ;; esac
      printf '%s: %s\n' "$f" "$(skills_description "$d/SKILL.md")"
    done
  done
  [ "$any" -eq 1 ] || printf 'installed skills: none\n'
}

cmd_tools() {
  local sub="${1:-}" t
  vbw_require_project
  case "$sub" in
    "" | --json)
      t=$(record_read | jq -c '(.project.tools // null) as $t | {asked: ($t != null), answer: ($t.answer // null), at: ($t.at // null)}')
      if [ "$sub" = "--json" ]; then
        printf '%s\n' "$t"
      else
        printf '%s' "$t" | jq -r 'if .asked then "tool search: asked, answer \(.answer) (\(.at))" else "tool search: not asked yet" end'
        tools_granted_lines
      fi
      ;;
    installed)
      [ $# -eq 1 ] || vbw_usage_error "usage: vbw tools installed"
      tools_installed_lines
      ;;
    answer)
      [ $# -eq 2 ] || vbw_usage_error "usage: vbw tools answer yes|no"
      case "$2" in yes | no) ;; *) vbw_usage_error "the answer is yes or no" ;; esac
      record_update '.project.tools = {answer: $a, at: $at}' --arg a "$2" --arg at "$(vbw_now)"
      printf 'tool search: %s\n' "$2"
      ;;
    *) vbw_usage_error "usage: vbw tools [--json] | installed | answer yes|no" ;;
  esac
}
