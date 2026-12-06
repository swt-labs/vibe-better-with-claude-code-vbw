#!/usr/bin/env bats
# R316: the real-user scenario `fixwait` in tools/l3-suite.sh (L3, the real Claude Code TUI
# under the sandbox): a fix round whose re-check outlasts the kernel's wait (the project's
# check is held past a wait shortened with VBW_FIX_WAIT_SECONDS, so the round needs more than
# one vbw fix done --wait) ends with its fixes recorded and the run ended, and no vbw fix done
# of the round runs twice. Judged in the record and git, never on screen. As in
# tests/l3-lockwave.bats these tests do not run Claude Code (L1): they hold the scenario's
# structure.

load helper

SUITE="$REPO_ROOT/tools/l3-suite.sh"

body() { sed -n "/^scenario_$1()/,/^}/p" "$SUITE"; }

@test "R316: the fixwait scenario exists, is in the default list and is named in the suite's header" {
  grep -q '^scenario_fixwait()' "$SUITE"
  grep -E '^ALL=' "$SUITE" | grep -qw fixwait
  sed -n '1,20p' "$SUITE" | grep -qw fixwait
}

@test "R316: it seeds an open fix whose re-check is held past a shortened wait, and judges the fixes recorded, the run ended and one run of the re-check" {
  local seed
  seed=$(sed -n '/^fixwait_seed()/,/^}/p' "$SUITE")
  [ -n "$seed" ] && [ -n "$(body fixwait)" ]
  body fixwait | grep -q 'VBW_FIX_WAIT_SECONDS=' || { echo "the wait is not shortened"; false; }
  printf '%s' "$seed" | grep -q 'runs' || { echo "the held check does not count its runs"; false; }
  body fixwait | grep -qF '.lease == null' || { echo "the run's end is not judged"; false; }
  body fixwait | grep -qF '"fixed"' || { echo "the fixes' record is not judged"; false; }
  body fixwait | grep -q 'result_write fixwait ' || { echo "no result is written"; false; }
}

@test "R316: the scripted closing-step tool no longer offers the fix round scenarios fixwait replaces, and their results are gone" {
  local tool="$REPO_ROOT/tools/close-haiku-run.sh" res="$REPO_ROOT/tools/baseline/results/close-haiku"
  ! grep -qwE 'fixing|long-fix' "$tool" || { grep -nwE 'fixing|long-fix' "$tool"; false; }
  [ ! -e "$res/fixing.json" ] && [ ! -e "$res/long-fix.json" ]
}
