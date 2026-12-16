#!/usr/bin/env bats
# R342 (docs/workflows.md): the mutation check section says how a docs plan records a rule
# it cannot break (vbw mutate PLAN Rn.k --none, when a code plan's break covers the rule, the
# check reads a protected check file, or the file belongs to a plan that is done) and when it
# waits for a code plan's break; the vbw apply section says a docs plan is refused for a
# requirement no plan of which changes code. L1: the docs file alone.

load helper

# section START: docs/workflows.md from the heading START to the next heading of level two.
section() { awk -v s="$1" 'index($0, s) == 1 { on = 1; print; next } on && /^## / { on = 0 } on' "$REPO_ROOT/docs/workflows.md"; }

@test "R342 docs: docs/workflows.md's mutation check says how a docs plan records a rule with --none (a code plan's break, a protected check file, a plan that is done) and when it waits; its vbw apply section gives the docs plan refusal" {
  local s
  s=$(section '## The mutation check')
  [ -n "$s" ] || { echo "no mutation check section"; false; }
  printf '%s\n' "$s" | grep -q 'docs plan' || { echo "the mutation check does not name the docs plan"; false; }
  printf '%s\n' "$s" | grep -q -- '--none' || { echo "no --none"; false; }
  printf '%s\n' "$s" | grep -q 'protected check file' || { echo "the protected check file case is missing"; false; }
  printf '%s\n' "$s" | grep -qi 'is done' || { echo "the finished plan case is missing"; false; }
  printf '%s\n' "$s" | grep -q 'waits for' || { echo "the waiting case is missing"; false; }
  ! printf '%s\n' "$s" | grep -qi 'no reason' || { echo "the text says --none needs no reason; the kernel refuses --none without one"; false; }
  s=$(section '## `vbw apply` and rules')
  [ -n "$s" ] || { echo "no vbw apply and rules section"; false; }
  printf '%s\n' "$s" | grep -q 'docs plan' || { echo "the apply section does not give the docs plan refusal"; false; }
  printf '%s\n' "$s" | grep -q 'changes code' || { echo "the apply section does not say a plan must change code"; false; }
}
