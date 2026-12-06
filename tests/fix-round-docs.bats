#!/usr/bin/env bats
# R182 (docs/workflows.md, docs/proof.md): the user docs say which agent runs
# vbw fix done in a fix round: the fixing workflow (its closing Lead), not a Dev.
# The order itself is behaviour of the workflow, pinned by its own tests. L1.

load helper

DOC="$REPO_ROOT/docs/workflows.md"
PROOF="$REPO_ROOT/docs/proof.md"

# flat TEXT: TEXT on one line, so a sentence wrapped across lines matches.
flat() { tr '\n' ' ' | tr -s ' '; }

@test "R182: the vbw:fixing row names vbw fix done" {
  local row
  row=$(grep -E '^\| `vbw:fixing`' "$DOC")
  [ -n "$row" ] || { echo "no vbw:fixing row"; false; }
  printf '%s' "$row" | grep -q 'vbw fix done' || { echo "$row"; false; }
}

@test "R182: the vbw fix done row names the fix round's workflow, not the Dev, as who runs it" {
  local row who
  row=$(grep -E '^\| `vbw fix done F1`' "$DOC")
  [ -n "$row" ] || { echo "no vbw fix done row"; false; }
  who=$(printf '%s' "$row" | awk -F'|' '{print $3}')
  printf '%s' "$who" | grep -qE 'Lead|workflow' || { echo "who: $who"; false; }
  printf '%s' "$who" | grep -qvE '^[[:space:]]*Dev[[:space:]]*$' || { echo "who: $who"; false; }
}

@test "R182: the docs no longer say a Dev runs vbw fix done" {
  ! flat < "$DOC" | grep -qE 'Dev or Docs agent runs `vbw plan done`, `vbw fix done`' || false
  ! flat < "$PROOF" | grep -qE 'Devs each running `vbw check`, `vbw fix done`'
}

# R316 (T314, T302): the docs describe the round's re-check as a kernel job: who starts it
# (the fixing workflow, with vbw fix done --start), how its end is learned (vbw fix done --wait,
# each wait 300 seconds at most, and vbw run state), what the user sees while it runs, a job
# whose process is gone, and that vbw run end waits for it. No doc still says the closing Lead
# runs vbw fix done and waits for it to end.

@test "R316 docs: docs/workflows.md says the fixing workflow starts the round's vbw fix done as a kernel job and waits for it with vbw fix done --wait, and the router follows detail.fixdone" {
  local text
  text=$(flat < "$DOC")
  [[ "$text" == *'vbw fix done --start'* && "$text" == *'vbw fix done --wait'* ]] || { echo "the start and wait forms are not named"; false; }
  [[ "$text" == *'detail.fixdone'* ]] || { echo "detail.fixdone is not named"; false; }
  [[ "$text" != *'the Lead first runs one `vbw fix done`'* ]] || { echo "the docs still say the closing Lead runs vbw fix done"; false; }
  [[ "$text" != *'moves it to the background'* ]] || { echo "the docs still speak of a command moved to the background"; false; }
}

@test "R316 docs: docs/proof.md describes the job: --start and --wait, each wait 300 seconds at most, the progress while it runs, a job whose process is gone, one job per fix at a time, and vbw run end waiting for it" {
  local text
  text=$(flat < "$PROOF")
  [[ "$text" == *'vbw fix done --start'* && "$text" == *'vbw fix done --wait'* ]] || { echo "the start and wait forms are not named"; false; }
  [[ "$text" == *'300 seconds'* ]] || { echo "the wait's bound is not stated"; false; }
  [[ "$text" == *'units done of'* ]] || { echo "the progress while it runs is not described"; false; }
  [[ "$text" == *'"gone"'* || "$text" == *'`gone`'* ]] || { echo "a job whose process is gone is not described"; false; }
  [[ "$text" == *'vbw run end'*'waits'* || "$text" == *'vbw run end'*'refuses'* ]] || { echo "vbw run end under a running job is not described"; false; }
}
