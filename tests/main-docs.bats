#!/usr/bin/env bats
# R324 (T227, D784, D786): the documents for work a Dev cannot do. docs/workflows.md describes
# the task-named block (vbw plan block ID --task N REASON) and what the user does with it; the
# main-session checks (the "main" mark in vbw apply), the waiting state and the step between
# waves (vbw next's main action, vbw check --main); docs/proof.md describes main-session checks
# and how their rules get red-first runs and breaks. L1: the text of the documents.

load helper

flat() { tr '\n' ' ' < "$1" | tr -s ' '; }

@test "R324 docs block: docs/workflows.md describes a block naming a task and what the user does with it" {
  local wf
  wf=$(flat "$REPO_ROOT/docs/workflows.md")
  [[ "$wf" == *"vbw plan block P"*"--task"* ]] || { echo "docs/workflows.md does not show vbw plan block with --task"; false; }
  [[ "$wf" == *"task"*"vbw plan reset"* ]] || { echo "docs/workflows.md does not say how a task-named block is cleared"; false; }
  [[ "$wf" == *"main session"* ]] || { echo "docs/workflows.md does not name the main session as what a Dev may lack"; false; }
}

@test "R324 docs main: docs/workflows.md and docs/proof.md describe main-session checks, the waiting state and the step between waves" {
  local wf pr
  wf=$(flat "$REPO_ROOT/docs/workflows.md")
  pr=$(flat "$REPO_ROOT/docs/proof.md")
  [[ "$wf" == *'"main": true'* ]] || { echo "docs/workflows.md does not show the check's main mark in vbw apply"; false; }
  [[ "$wf" == *"waiting"* && "$wf" == *"vbw check --main"* ]] || { echo "docs/workflows.md does not describe the waiting state and vbw check --main"; false; }
  [[ "$wf" == *"between waves"* || "$wf" == *"after the wave"* || "$wf" == *"after each build wave"* ]] || { echo "docs/workflows.md does not place the step between waves"; false; }
  [[ "$pr" == *"main-session check"* && "$pr" == *"vbw check --main"* ]] || { echo "docs/proof.md does not describe main-session checks"; false; }
}

@test "R324 docs main next: docs/next.md has a decision row for the main action and the waiting plan, and docs/loop.md lists main among the actions handed back" {
  local nx lp row
  nx=$(flat "$REPO_ROOT/docs/next.md")
  lp=$(flat "$REPO_ROOT/docs/loop.md")
  row=$(grep -F '| `main`' "$REPO_ROOT/docs/next.md" | head -1 || true)
  [[ "$row" == *"waiting"* && "$row" == *"vbw check --main"* ]] || { echo "docs/next.md has no decision row naming the main action and the waiting plan"; false; }
  [[ "$nx" == *"not \`waiting\`"* ]] || { echo "docs/next.md row 5 still counts a waiting plan as ready"; false; }
  [[ "$lp" == *"\`main\`"*"vbw check --main"* ]] || { echo "docs/loop.md does not list main among the actions handed back"; false; }
}

@test "R324 docs trials: docs/proof.md says how a main-session check's rules get red-first runs and breaks, and what a proof inside an agent does with it" {
  local pr
  pr=$(flat "$REPO_ROOT/docs/proof.md")
  [[ "$pr" == *"red first"* || "$pr" == *"red-first"* ]] || { echo "docs/proof.md does not say how red first works for them"; false; }
  [[ "$pr" == *"break"* && "$pr" == *"main session"* ]] || { echo "docs/proof.md does not say who runs their breaks"; false; }
  [[ "$pr" == *"left to the main session"* ]] || { echo "docs/proof.md does not say a proof inside an agent leaves them to the main session"; false; }
}

@test "R324 docs trials: docs/proof.md says a proof inside an agent reports them left to the main session and never counts them as passing" {
  local pr
  pr=$(flat "$REPO_ROOT/docs/proof.md")
  [[ "$pr" == *"does not run main-session checks. It reports them as left to the main session and never counts them as passing"* ]] || { echo "docs/proof.md does not say a proof inside an agent leaves them to the main session and never counts them passing"; false; }
}
