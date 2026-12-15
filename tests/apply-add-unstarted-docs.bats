#!/usr/bin/env bats
# R343 (docs/workflows.md): the vbw apply --add section says a new phase may sit beside a
# phase of the same requirement whose work has not started, and no longer sends the user to
# a full apply for that; the refusal table no longer does either. L1: the docs file alone.

load helper

@test "R343 docs: docs/workflows.md's --add section and refusal table put a new phase beside an unstarted one (R343) and no longer send the user to a full apply for it" {
  local doc="$REPO_ROOT/docs/workflows.md" s
  s=$(awk '/^### Adding one phase: `vbw apply --add`/ { on = 1; print; next } on && /^##/ { on = 0 } on' "$doc")
  [ -n "$s" ] || { echo "no Adding one phase section"; false; }
  printf '%s\n' "$s" | grep -q 'R343' || { echo "the --add section does not give R343's case"; false; }
  ! printf '%s\n' "$s" | grep -q 'change P1 with a full apply' || { echo "the --add section still sends the user to a full apply"; false; }
  ! grep -q '`--add`, when the covering phase' "$doc" || { echo "the refusal table still sends the user to a full apply"; false; }
}
