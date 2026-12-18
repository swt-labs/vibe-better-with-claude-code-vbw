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

# R364 (T371): docs/workflows.md (the --amend row, the Add-only files section) and docs/record.md
# (lease.adds) describe the move of an add-only file to the plan's files by vbw apply --amend, its
# refusal while another plan of the run adds lines to the file, and the way out.
@test "R364 docs: the --amend row and the Add-only files section of docs/workflows.md say the amend moves an add-only file from adds to files, is refused while another plan of the run adds to it, and the plan then builds in a run of its own; docs/record.md's lease row says the amend takes it out of lease.adds" {
  local row section lease
  row=$(grep -F '| `vbw apply --amend' "$REPO_ROOT/docs/workflows.md")
  section=$(sed -n '/^## Add-only files$/,/^## /p' "$REPO_ROOT/docs/workflows.md" | tr '\n' ' ' | tr -s ' ')
  lease=$(grep -F '| `lease` |' "$REPO_ROOT/docs/record.md")
  [[ "$row" == *"moved from adds to files"* && "$row" == *"run of its own"* ]] || { echo "the --amend row does not describe the move and the way out: $row"; false; }
  [[ "$section" == *"vbw apply --amend"* && "$section" == *"moved from adds to files"* && "$section" == *"run of its own"* ]] || { echo "the Add-only files section does not describe the move, its refusal and the way out"; false; }
  [[ "$lease" == *"adds"*"vbw apply --amend"* ]] || { echo "docs/record.md's lease row does not say the amend takes a file out of lease.adds"; false; }
}

# R365 (T368): the Lead declares a file add-only only when appending lines is all its plan does to
# it; the Dev, the router, docs/guards.md and docs/workflows.md give the way out of the guard's
# refusal: a DEVN-04 block, answered by the main session's vbw apply --amend.
@test "R365 prompts: the Lead's add-only rule says appending lines must be all the plan does to the file, and a file whose project rules require editing existing lines on every change is a full plan file; the Dev and the router give the DEVN-04 way out through vbw apply --amend" {
  local lead dev router
  lead=$(flat "$REPO_ROOT/plugin/agents/lead.md")
  dev=$(flat "$REPO_ROOT/plugin/agents/dev.md")
  router=$(flat "$REPO_ROOT/plugin/skills/vibe/SKILL.md")
  [[ "$lead" == *"appending lines is all the plan does"* ]] || { echo "lead.md does not say appending lines must be all the plan does to an add-only file"; false; }
  [[ "$lead" == *"version or date in its header"* && "$lead" == *"change-log row"* && "$lead" == *"counter or index"* ]] || { echo "lead.md does not name the project rules that force edits"; false; }
  [[ "$lead" == *"CLAUDE.md"* && "$lead" == *"full plan file"* ]] || { echo "lead.md does not say such a file, shown by checks or CLAUDE.md, is a full plan file"; false; }
  [[ "$dev" == *"add-only"*"DEVN-04"*"vbw apply --amend"* ]] || { echo "dev.md does not say a line to change in an add-only file is a DEVN-04 block the main session answers with vbw apply --amend"; false; }
  [[ "$router" == *"add-only"* && "$router" == *"DEVN-04"* && "$router" == *"vbw apply --amend"* && "$router" == *"run of its own"* ]] \
    || { echo "the router does not answer a DEVN-04 add-only block with vbw apply --amend and the refusal's way out"; false; }
}

@test "R365 docs: docs/guards.md has a row for a direct write to an add-only file naming vbw add and the way out (a DEVN-04 block, vbw apply --amend), and docs/workflows.md's Add-only files section gives the same way out" {
  local row section
  row=$(grep -E '^\| .*add-only' "$REPO_ROOT/docs/guards.md" || true)
  section=$(sed -n '/^## Add-only files$/,/^## /p' "$REPO_ROOT/docs/workflows.md" | tr '\n' ' ' | tr -s ' ')
  [[ "$row" == *"vbw add"* && "$row" == *"DEVN-04"* && "$row" == *"vbw apply --amend"* ]] || { echo "docs/guards.md has no add-only refusal row with vbw add and the way out: $row"; false; }
  [[ "$section" == *"DEVN-04"* ]] || { echo "docs/workflows.md's Add-only files section does not give the DEVN-04 way out"; false; }
}
