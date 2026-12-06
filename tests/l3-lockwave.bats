#!/usr/bin/env bats
# R315, R314: the real-user scenario `lockwave` in tools/l3-suite.sh (L3, the real
# Claude Code TUI under the sandbox): a Cargo workspace whose two plans have no order
# between them, one changing the root Cargo.lock and one changing only another crate's
# source, is built to the end in two waves, vbw show contract saying which plan waits
# and why, and the status line's Context row reads "to auto-compact" on Claude Code
# 2.1.336 and later. Judged in vbw show contract, in git and in the record; only the
# status line is read from the screen. As in tests/l3-leaveout.bats these tests do not
# run Claude Code (L1): they hold the scenario's structure and its committed result.

load helper

SUITE="$REPO_ROOT/tools/l3-suite.sh"
RESULTS="$REPO_ROOT/tools/l3-results"

body() { sed -n "/^scenario_$1()/,/^}/p" "$SUITE"; }
facts() { jq -e "$2" "$RESULTS/$1.json" > /dev/null; }

@test "R315: the lockwave scenario exists, is in the default list and is named in the suite's header" {
  grep -q '^scenario_lockwave()' "$SUITE"
  grep -E '^ALL=' "$SUITE" | grep -qw lockwave
  sed -n '1,20p' "$SUITE" | grep -qw lockwave
}

@test "R315: it seeds a tracked root Cargo.lock and two unordered plans, one on the lockfile and one on another crate, and judges the contract, git and the record" {
  local seed
  seed=$(sed -n '/^lockwave_seed()/,/^}/p' "$SUITE")
  [ -n "$(body lockwave)" ]
  body lockwave | grep -q 'result_write lockwave '
  printf '%s' "$seed" | grep -qF 'git add Cargo.toml Cargo.lock crates'
  printf '%s' "$seed" | grep -qF '"files": ["Cargo.lock"], "after": []'
  printf '%s' "$seed" | grep -qF '"files": ["crates/b/src/lib.rs"], "after": []'
  body lockwave | grep -qF 'show contract'
  body lockwave | grep -qF 'record after build-'
  body lockwave | grep -qF '.evidence.passed'
}

@test "R315: the result states each fact the scenario judged" {
  local k
  for k in two_waves wait_line_names_lockfile built_apart proof_passed context_to_auto_compact; do
    body lockwave | grep -qF "$k"
  done
}

@test "R315: the committed result of the lockwave scenario shows two waves, the wait line, a build apart, a passed proof and the new Context row" {
  local f="$RESULTS/lockwave.json"
  [ -f "$f" ] || { echo "the lockwave scenario has not been run: no result is committed"; false; }
  jq -e '.scenario == "lockwave" and .passed == true and .evidence_level == "L3"
    and (.at | type == "string" and . >= "2026-12-06")
    and (.fixture | type == "string" and length > 0) and (.cost_usd | type == "number" and . > 0)
    and (.not_tested | type == "array" and length > 0)' "$f" || { cat "$f"; false; }
  facts lockwave '.facts.two_waves == true'
  facts lockwave '.facts.wait_line_names_lockfile == true'
  facts lockwave '.facts.built_apart == true'
  facts lockwave '.facts.proof_passed == true'
  facts lockwave '.facts.context_to_auto_compact == true'
}
