#!/usr/bin/env bats
# R319 (T286, #756; docs/tools.md): a project grants installed skills to VBW's agents by
# name. vbw config set skills NAME [NAME...] keeps them in the record as settings.skills
# (each once, in the order given; default removes the key); a name must have Claude Code's
# skill-name form, must not be one of VBW's own skills, and must have a SKILL.md in the
# project's .claude/skills/NAME or in the user's skills folder ($(vbw_claude_dir)/skills/NAME),
# the project's copy first; any refusal writes nothing. A grant an unfinished plan still
# names cannot be dropped. vbw tools lists each granted skill with the folder it was found
# in (or says it is missing), and vbw tools installed lists the skills installed for this
# project and for all projects, VBW's own never among them. /vbw:skills lists the installed
# skills before the search and grants only what the user picks; the docs describe it.
# L1: the kernel on a fixture project with skills in both folders, and the text of the
# skill and the docs.

load helper
load fixture-helper

# skill DIR DESCRIPTION: a skill folder DIR holding a SKILL.md with that one-line description.
skill() {
  mkdir -p "$1"
  printf -- '---\nname: %s\ndescription: %s\n---\n\nThe instructions of %s.\n' "$(basename "$1")" "$2" "$(basename "$1")" > "$1/SKILL.md"
}

# grant_project: a project with R1, an installed project skill (tdd), a user skill (style),
# one name in both folders (both), and installed skills named like VBW's own (vibe in the
# project, help in the user folder).
grant_project() {
  vbw_setup
  vbw_git_project
  "$VBW" init > /dev/null
  printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
  "$VBW" spec sync > /dev/null
  skill "$PROJECT/.claude/skills/tdd" 'Write the failing test first.'
  skill "$CLAUDE_CONFIG_DIR/skills/style" 'Keep lines short and plain.'
  skill "$PROJECT/.claude/skills/both" 'The project copy.'
  skill "$CLAUDE_CONFIG_DIR/skills/both" 'The user copy.'
  skill "$PROJECT/.claude/skills/vibe" 'A skill named like the router.'
  skill "$CLAUDE_CONFIG_DIR/skills/help" 'A skill named like the help page.'
  git add -A && git commit -q -m "chore: skills"
}

setup_file() { fixture_build grant grant_project; }
setup() { fixture_copy grant; }
teardown() { vbw_teardown; }
teardown_file() { fixture_teardown; }

# kept: a copy of the record, for "nothing is written".
kept() { cp .vbw/record.json "$TEST_ROOT/kept.json"; }
unchanged() { cmp -s .vbw/record.json "$TEST_ROOT/kept.json" || { echo "the record changed: $(jq -c .settings .vbw/record.json)"; return 1; }; }
lines() { printf '%s\n' "$output"; }

@test "R319 config: vbw config set skills stores the names as settings.skills, each once, in the order given, prints the stored list, and vbw config shows them" {
  vbw_run config set skills tdd style both
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$output" = "skills = tdd style both" ] || { echo "$output"; false; }
  jq -e '.settings.skills == ["tdd", "style", "both"]' .vbw/record.json || { jq .settings .vbw/record.json; false; }
  vbw_run config
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  lines | grep -qx 'skills: tdd, style, both' || { echo "$output"; false; }
  lines | grep -q '^mcp: ' || { echo "the mcp line is gone: $output"; false; }
}

@test "R319 config: default removes settings.skills (never an empty list) and vbw config shows 'skills: none'" {
  vbw_run config
  lines | grep -qx 'skills: none' || { echo "$output"; false; }
  "$VBW" config set skills tdd > /dev/null
  vbw_run config set skills default
  [ "$status" -eq 0 ] && [ "$output" = "skills = default" ] || { echo "$output"; false; }
  jq -e '.settings | has("skills") | not' .vbw/record.json || { jq .settings .vbw/record.json; false; }
  vbw_run config
  lines | grep -qx 'skills: none' || { echo "$output"; false; }
  vbw_run config set skills default
  [ "$status" -eq 0 ] || { echo "default with nothing granted: $output"; false; }
}

@test "R319 config: a name outside the skill-name form, or no name at all, is refused naming the allowed form, and nothing is written" {
  local bad long
  long=$(printf 'a%.0s' $(seq 1 65))
  kept
  for bad in 'a/b' '..' '../tdd' 'tdd/' 'a b' 'Tdd' '' "$long"; do
    vbw_run config set skills tdd "$bad"
    [ "$status" -ne 0 ] || { echo "accepted: '$bad' -> $output"; false; }
    [[ "$output" == *"lowercase letters, digits and hyphens"* && "$output" == *"64"* ]] || { echo "the refusal of '$bad' does not name the form: $output"; false; }
    unchanged
  done
  vbw_run config set skills
  [ "$status" -ne 0 ] || { echo "a command with no name was accepted: $output"; false; }
  unchanged
  # 64 characters is the longest name: it is judged by the folder lookup, not the form.
  vbw_run config set skills "$(printf 'a%.0s' $(seq 1 64))"
  [[ "$output" != *"lowercase letters, digits and hyphens"* ]] || { echo "a 64-character name was refused by its form: $output"; false; }
}

@test "R319 config: a name given twice in one command is refused naming it, and nothing is written" {
  kept
  vbw_run config set skills tdd style tdd
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [[ "$output" == *"tdd"* && "$output" == *"twice"* ]] || { echo "$output"; false; }
  unchanged
}

@test "R319 config: a name with no SKILL.md in either folder is refused naming both exact paths, and no name of the command is stored" {
  kept
  vbw_run config set skills tdd nosuch
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  [[ "$output" == *"$PROJECT/.claude/skills/nosuch/SKILL.md"* ]] || { echo "the project path is not named: $output"; false; }
  [[ "$output" == *"$CLAUDE_CONFIG_DIR/skills/nosuch/SKILL.md"* ]] || { echo "the user path is not named: $output"; false; }
  unchanged
  # A folder without a SKILL.md is not a skill.
  mkdir -p .claude/skills/empty
  vbw_run config set skills empty
  [ "$status" -ne 0 ] && [[ "$output" == *"$PROJECT/.claude/skills/empty/SKILL.md"* ]] || { echo "$output"; false; }
  unchanged
}

@test "R319 config: without CLAUDE_CONFIG_DIR the user's skills folder is ~/.config/claude-code/skills when that folder exists, else ~/.claude/skills" {
  skill "$HOME/.config/claude-code/skills/cfg" 'In the XDG folder.'
  run env -u CLAUDE_CONFIG_DIR "$VBW" config set skills cfg < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  # Without the XDG folder, ~/.claude is the user's folder (style is installed there).
  rm -rf "$HOME/.config/claude-code"
  run env -u CLAUDE_CONFIG_DIR "$VBW" config set skills style < /dev/null
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  jq -e '.settings.skills == ["style"]' .vbw/record.json
}

@test "R319 config: VBW's own skills are refused as VBW's own, even when a SKILL.md of that name is installed in either folder" {
  local own
  kept
  for own in vibe help skills; do
    vbw_run config set skills tdd "$own"
    [ "$status" -ne 0 ] || { echo "$own was granted: $output"; false; }
    [[ "$output" == *"$own"* && "$output" == *"VBW's own"* ]] || { echo "$own: $output"; false; }
    unchanged
  done
}

@test "R319 config: dropping a skill an unfinished plan still names is refused naming the plans and the skill, default included; a done plan does not block it" {
  "$VBW" config set skills tdd style > /dev/null
  jq -nc '{phases: [{id: "P1", title: "Shop", reqs: ["R1"], goal: "g", criteria: ["c"], tier: "standard"}],
    plans: [{id: "P1.1", phase: "P1", title: "Pay", reqs: ["R1"], files: ["src/pay.sh"], after: [], role: "dev", tasks: ["pay"]}],
    checks: [{id: "C1", req: "R1", run: ["sh", "tests/pay.sh"], files: ["tests/pay.sh"]}],
    rules: [{req: "R1", text: "paying prints paid", check: "C1"}]}' | "$VBW" apply > /dev/null
  jq '.plans[0].skills = ["tdd"]' .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  kept
  local value
  for value in style default; do
    vbw_run config set skills "$value"
    [ "$status" -ne 0 ] || { echo "dropping tdd with '$value' was accepted: $output"; false; }
    [[ "$output" == *"P1.1"* && "$output" == *"tdd"* ]] || { echo "$output"; false; }
    unchanged
  done
  vbw_run config set skills tdd
  [ "$status" -eq 0 ] || { echo "keeping tdd was refused: $output"; false; }
  jq '.plans[0].status = "done"' .vbw/record.json > "$TEST_ROOT/e.json" && cp "$TEST_ROOT/e.json" .vbw/record.json
  rm -f .vbw/runtime/glance.json
  vbw_run config set skills style
  [ "$status" -eq 0 ] || { echo "a done plan blocked the change: $output"; false; }
  jq -e '.settings.skills == ["style"]' .vbw/record.json
}

@test "R319 config: the unknown-setting refusal of vbw config set lists skills" {
  vbw_run config set nosuch x
  [ "$status" -ne 0 ] && [[ "$output" == *"unknown setting nosuch"* && "$output" == *"skills"* ]] || { echo "$output"; false; }
}

@test "R319 tools: vbw tools lists each granted skill with the full folder it was found in; a name in both folders uses the project's copy and says the user-folder copy is not used" {
  "$VBW" config set skills tdd style both > /dev/null
  vbw_run tools
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  lines | grep -q '^tool search: ' || { echo "the tool search line is gone: $output"; false; }
  lines | grep -F 'tdd' | grep -qF "$PROJECT/.claude/skills/tdd" || { echo "tdd's folder: $output"; false; }
  lines | grep -F 'style' | grep -qF "$CLAUDE_CONFIG_DIR/skills/style" || { echo "style's folder: $output"; false; }
  lines | grep -qF "$PROJECT/.claude/skills/both" || { echo "both's project folder: $output"; false; }
  lines | grep -F "$CLAUDE_CONFIG_DIR/skills/both" | grep -q 'not used' || { echo "the unused user copy of both is not named: $output"; false; }
}

@test "R319 tools: a granted skill whose SKILL.md is gone is shown as missing with the two paths looked at; with none granted it says so and how to grant one" {
  vbw_run tools
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"none"* && "$output" == *"vbw config set skills"* && "$output" == *"/vbw:skills"* ]] || { echo "$output"; false; }
  "$VBW" config set skills tdd > /dev/null
  rm -rf .claude/skills/tdd
  vbw_run tools
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  lines | grep -F 'tdd' | grep -q 'missing' || { echo "$output"; false; }
  [[ "$output" == *"$PROJECT/.claude/skills/tdd/SKILL.md"* && "$output" == *"$CLAUDE_CONFIG_DIR/skills/tdd/SKILL.md"* ]] || { echo "$output"; false; }
}

@test "R319 tools: vbw tools installed lists each installed skill with its scope and one-line description, marks the granted ones, never lists VBW's own, and says none in one line when there are none" {
  "$VBW" config set skills tdd > /dev/null
  vbw_run tools installed
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local tdd style both
  tdd=$(lines | grep -E '^tdd[^a-z-]')
  style=$(lines | grep -E '^style[^a-z-]')
  both=$(lines | grep -E '^both[^a-z-]')
  [[ "$tdd" == *"this project"* && "$tdd" == *"Write the failing test first."* && "$tdd" == *"granted"* ]] || { echo "tdd: $output"; false; }
  [[ "$style" == *"all projects"* && "$style" == *"Keep lines short and plain."* && "$style" != *"granted"* ]] || { echo "style: $output"; false; }
  [[ "$both" == *"this project"* && "$both" == *"The project copy."* ]] || { echo "both: $output"; false; }
  ! lines | grep -qE '^(vibe|help)([^a-z-]|$)' || { echo "VBW's own skills are listed: $output"; false; }
  [[ "$output" != *"named like the"* ]] || { echo "VBW's own skills are listed: $output"; false; }
  rm -rf .claude/skills "$CLAUDE_CONFIG_DIR/skills"
  vbw_run tools installed
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(lines | wc -l | tr -d ' ')" -eq 1 ] && [[ "$output" == *"none"* ]] || { echo "$output"; false; }
}

# The /vbw:skills flow (D772, D773): facts in the skill's text, as in tests/tools-skill.bats.
SKILLS_MD="$PLUGIN_ROOT/skills/skills/SKILL.md"
# Folded to one line; a dot inside a name (SKILL.md, .claude, e.g.) does not end a sentence.
flat_text() { tr '\n' ' ' < "$1" | tr -s ' ' | sed -e 's/\.md/_md/g' -e 's/\.claude/_claude/g' -e 's/e\.g\./eg/g'; }
flat_skill() { flat_text "$SKILLS_MD"; }
says() { flat_skill | grep -Eiq -- "$1" || { echo "skills/SKILL.md does not say /$1/"; return 1; }; }

@test "R319 skill: /vbw:skills loads the installed skills first and asks which ones the agents may use before the search starts" {
  grep -qxF '"${CLAUDE_PLUGIN_ROOT}/bin/vbw" tools installed 2>&1 || true' "$SKILLS_MD" || { echo "the skill does not load vbw tools installed"; false; }
  local asked search
  asked=$(grep -n -iE 'which (ones|of them|skills)[^.]*(agents|VBW)' "$SKILLS_MD" | head -n 1 | cut -d: -f1)
  search=$(grep -n 'vbw:tooling' "$SKILLS_MD" | grep -v '^[0-9]*:allowed-tools' | head -n 1 | cut -d: -f1)
  [ -n "$asked" ] && [ -n "$search" ] && [ "$asked" -lt "$search" ] || { echo "the question about installed skills (line ${asked:-none}) does not come before the search (line ${search:-none})"; false; }
}

@test "R319 skill: it grants only the picked skills with vbw config set skills, keeps the skills already granted, and grants nothing without a yes" {
  grep -qF 'vbw config set skills' "$SKILLS_MD" || { echo "no vbw config set skills"; false; }
  says 'already granted'
  says 'not yet[^.]*grants? nothing|grants? nothing[^.]*not yet'
}

@test "R319 skill: with no installed skills it says so in one plain line and goes on to the search" {
  says 'no (installed )?skills[^.]*one plain line|one plain line[^.]*no (installed )?skills'
}

@test "R319 skill: a skill approved from the search is installed with this project offered first as the recommended place, then granted under the folder name the install created, or not at all when no SKILL.md is found" {
  says 'this project[^.]*(first|recommended)[^.]*(first|recommended)'
  says 'npx skills add'
  says 'folder name'
  says 'no SKILL_md[^.]*grants? nothing|grants? nothing[^.]*no SKILL_md'
}

@test "R319 skill: a skill installed but not approved for the agents is never granted" {
  says 'not approve[^.]*never granted|never grant[^.]*not approve'
}

@test "R319 skill: the config skill knows the skills key and how to set it" {
  local line
  line=$(grep -F '`skills`' "$PLUGIN_ROOT/skills/config/SKILL.md" | head -n 1)
  [ -n "$line" ] || { echo "the config skill has no skills key"; false; }
  [[ "$line" == *"vbw config set skills"* || "$line" == *"NAME"* ]] || { echo "the skills line does not give the form: $line"; false; }
  [[ "$line" == *"default"* ]] || { echo "the skills line does not say what default does: $line"; false; }
}

# The documentation (docs/tools.md, docs/record.md, docs/guards.md, README.md).
flat_doc() { flat_text "$1"; }
doc_says() { flat_doc "$1" | grep -Eiq -- "$2" || { echo "$1 does not say /$2/"; return 1; }; }

@test "R319 docs: docs/tools.md describes granting: the command, the /vbw:skills flow, the two folders, the project-first rule and what is refused" {
  local d="$REPO_ROOT/docs/tools.md"
  grep -qF 'vbw config set skills' "$d" || { echo "no vbw config set skills in $d"; false; }
  grep -qF 'vbw tools installed' "$d" || { echo "no vbw tools installed in $d"; false; }
  grep -qF '.claude/skills' "$d" && grep -qF '<claude-config-dir>/skills' "$d" || { echo "the two folders are not named in $d"; false; }
  doc_says "$d" 'both[^.]*project[^.]*(used|wins)'
  doc_says "$d" "VBW.s own[^.]*(refus|never)|(refus|never)[^.]*VBW.s own"
  doc_says "$d" 'no SKILL_md[^.]*refus|refus[^.]*no SKILL_md'
  doc_says "$d" 'unfinished plan'
}

@test "R319 docs: docs/record.md documents settings.skills and its schema-19 row, and the README's settings table has a skills row" {
  local r="$REPO_ROOT/docs/record.md"
  grep -E '^\| `settings` \|' "$r" | grep -qF '`skills`' || { echo "the settings row of $r has no skills"; false; }
  grep -qE '^\| .*`settings\.skills`.* \| 19 \|$' "$r" || { echo "the Versioning table of $r has no settings.skills row at 19"; false; }
  grep -qE '^\| `skills` \|' "$REPO_ROOT/README.md" || { echo "the README's settings table has no skills row"; false; }
}

@test "R319 docs: docs/guards.md documents reading <claude-config-dir>/skills/<name>/SKILL.md as a read outside the project that writes nothing there" {
  local g="$REPO_ROOT/docs/guards.md"
  grep -qF '<claude-config-dir>/skills/' "$g" || { echo "$g does not name the user's skills folder"; false; }
  doc_says "$g" 'read[^.]*<claude-config-dir>/skills/[^ ]*SKILL_md|<claude-config-dir>/skills/[^ ]*SKILL_md[^.]*read'
  doc_says "$g" '<claude-config-dir>/skills/[^.]*never writ|nothing[^.]*writ[^.]*<claude-config-dir>/skills/'
}
