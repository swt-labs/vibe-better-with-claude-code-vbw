#!/usr/bin/env bats
# R323 (T237): the guidance and the documents for add-only files. The Lead's instructions say
# when to declare a file add-only (the plan only adds lines, as to a test catalog or an
# open-items register: the plan's adds field); the Dev's say to add lines to such a file only
# through vbw add, never with Edit, Write or a shell writer. docs/ describe add-only files and
# vbw add (docs/workflows.md, docs/record.md) and when plans that add to one file share a wave
# (docs/workflows.md). L1: the text of the files.

load helper

# flat FILE: the file's text on one line, so a sentence broken across lines still matches.
flat() { tr '\n' ' ' < "$1" | tr -s ' '; }

@test "R323 prompts: the Lead's instructions say when to declare a file add-only, in the plan's adds field, and the Dev's say to add its lines only through vbw add" {
  local lead dev
  lead=$(flat "$REPO_ROOT/plugin/agents/lead.md")
  dev=$(flat "$REPO_ROOT/plugin/agents/dev.md")
  [[ "$lead" == *'"adds"'* ]] || { echo "lead.md does not name the plan's adds field"; false; }
  [[ "$lead" == *"add-only"* && "$lead" == *"only adds lines"* ]] || { echo "lead.md does not say a file the plan only adds lines to is declared add-only"; false; }
  [[ "$lead" == *"register"* || "$lead" == *"catalog"* ]] || { echo "lead.md gives no example of an add-only file"; false; }
  [[ "$lead" == *"builds alone"* && "$lead" == *"Cargo.lock"* && "$lead" == *"never add-only"* ]] || { echo "lead.md does not say a changed file builds alone and that pack files, check files and new files are never add-only"; false; }
  [[ "$dev" == *"vbw add P"* && "$dev" == *"--under"* ]] || { echo "dev.md does not show vbw add with --under"; false; }
  [[ "$dev" == *"add-only"* ]] || { echo "dev.md does not name add-only files"; false; }
  [[ "$dev" == *"never"*"Edit"* || "$dev" == *"never"*"Write"* ]] || { echo "dev.md does not say an add-only file is never edited directly"; false; }
}

@test "R323 docs add: docs/workflows.md describes add-only files and vbw add (end or heading, refusals, commits of a plan's own lines, reset), and docs/record.md the adds field, lease.adds and schema 20" {
  local wf rec
  wf=$(flat "$REPO_ROOT/docs/workflows.md")
  rec=$(flat "$REPO_ROOT/docs/record.md")
  [[ "$wf" == *"vbw add P"* && "$wf" == *"--under"* ]] || { echo "docs/workflows.md does not show vbw add"; false; }
  [[ "$wf" == *"add-only"* ]] || { echo "docs/workflows.md does not name add-only files"; false; }
  [[ "$wf" == *"vbw plan reset"*"lines"* ]] || { echo "docs/workflows.md does not say what reset does to added lines"; false; }
  [[ "$rec" == *'`adds`'* ]] || { echo "docs/record.md does not describe the plans' adds field"; false; }
  [[ "$rec" == *"lease"*"adds"* ]] || { echo "docs/record.md does not describe lease.adds"; false; }
  grep -qE '^\| .*adds.* \| 20 \|$' "$REPO_ROOT/docs/record.md" || { echo "docs/record.md's Versioning table has no row 20 for adds"; false; }
}

@test "R323 docs waves: docs/workflows.md says plans that only add lines to one file share a wave, and a plan that changes it builds alone" {
  local wf
  wf=$(flat "$REPO_ROOT/docs/workflows.md")
  [[ "$wf" == *"add-only"*"same wave"* || "$wf" == *"add-only"*"one wave"* ]] || { echo "docs/workflows.md does not say add-only plans share a wave"; false; }
  [[ "$wf" == *"builds alone"* || "$wf" == *"build alone"* ]] || { echo "docs/workflows.md does not say a plan that changes the file builds alone"; false; }
  [[ "$wf" == *"in the same wave and never wait for each other"* ]] || { echo "docs/workflows.md does not say add-only plans build in the same wave and never wait for each other"; false; }
}

@test "R323 docs add: the Fix rounds bullet names vbw commit PLAN as the command that commits an add-only file whole" {
  local wf
  wf=$(flat "$REPO_ROOT/docs/workflows.md")
  [[ "$wf" == *"Fix rounds:"*'`vbw commit PLAN`'*"commits it whole"* ]] || { echo "the Fix rounds bullet does not name vbw commit PLAN"; false; }
}
