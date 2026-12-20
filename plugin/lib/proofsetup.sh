#!/usr/bin/env bash
[ -z "${VBW_LOADED_PROOFSETUP:-}" ] || return 0 # load once per process (R299)
VBW_LOADED_PROOFSETUP=1
# The setup line (R312, #760): the project's own command, "- setup:" under
# ## Commands, that brings a proof copy's git-ignored environment (a Python virtual
# environment, installed packages) in line with the copy itself. It runs in each
# proof copy's own folder after the copy's ignored files are copied and before any
# check, project command or test file, the copies in parallel, under the project
# commands' time limit; its output stays in the slot (setup.out). It is no
# project-command unit of a proof (proofreuse_names leaves it out): nothing
# reuses, fingerprints or reports it as one. Only the approved words ever run.

# proofsetup_load RECORD: sets PROOFSETUP_ARGV to the record's setup words (empty when it has none).
proofsetup_load() {
  local a
  PROOFSETUP_ARGV=()
  while IFS= read -r -d '' a; do PROOFSETUP_ARGV+=("$a"); done \
    < <(printf '%s' "$1" | jq -j '(.commands.setup // [])[] + "\u0000"')
}

# proofsetup_words: PROOFSETUP_ARGV as one line of words.
proofsetup_words() {
  local IFS=' '
  printf '%s' "${PROOFSETUP_ARGV[*]}"
}

# proofsetup_fp RECORD: the fingerprint of the approved setup words; nothing when
# the record has no setup line or its words are not approved.
proofsetup_fp() {
  proofsetup_load "$1"
  [ ${#PROOFSETUP_ARGV[@]} -gt 0 ] || return 0
  local h
  # shellcheck source=consent.sh
  . "$VBW_LIB/consent.sh"
  h=$(vbw_sha256_argv "${PROOFSETUP_ARGV[@]}")
  if consent_has command "$h"; then vbw_out '%s\n' "$h"; fi
  return 0
}

# proofsetup_run: runs the approved setup line in every copy of PROOF_COPIES, in
# parallel, then prints "setup: WORDS (N copies, S s)". A line that is not
# approved never runs: one line says so. A setup that fails or runs out of time
# stops the command (vbw_die, which discards the held slots) before any check.
# The time it took is kept out of VBW's own copy time: the copies step closes
# before it and the clock is marked after it.
proofsetup_run() {
  local record limit words copy d p t0 ms code secs tail why pids=() n=0
  record=$(record_read)
  proofsetup_load "$record"
  [ ${#PROOFSETUP_ARGV[@]} -gt 0 ] || return 0
  words=$(proofsetup_words)
  # shellcheck source=consent.sh
  . "$VBW_LIB/consent.sh"
  if ! consent_has command "$(vbw_sha256_argv "${PROOFSETUP_ARGV[@]}")"; then
    vbw_out 'setup: %s is not approved, so it does not run; the approval menu approves it\n' "$words"
    return 0
  fi
  # shellcheck source=proofreuse.sh
  . "$VBW_LIB/proofreuse.sh"
  limit=$(printf '%s' "$record" | jq -r --argjson d "$VBW_COMMAND_TIMEOUT" '.settings.command_timeout // $d')
  # shellcheck source=checks.sh
  . "$VBW_LIB/checks.sh"
  # shellcheck source=prooftime.sh
  . "$VBW_LIB/prooftime.sh"
  prooftime_step copies
  t0=$(prooftime_clock)
  checks_timer
  for copy in "${PROOF_COPIES[@]}"; do
    d=${copy%/*}
    rm -f "$d/setup.res"
    (
      cd "$copy" || exit 1
      checks_exec "$limit" "$d/setup.out" "${PROOFSETUP_ARGV[@]}"
      vbw_out '%s %s\n' "$CHECK_CODE" "$CHECK_SECONDS" > "$d/setup.res"
    ) &
    pids+=($!)
  done
  for p in "${pids[@]}"; do wait "$p" || true; done
  ms=$(($(prooftime_ms "$(prooftime_clock)") - $(prooftime_ms "$t0")))
  [ "$ms" -ge 0 ] || ms=0
  prooftime_mark
  for copy in "${PROOF_COPIES[@]}"; do
    d=${copy%/*}
    code=1 secs=0
    read -r code secs < "$d/setup.res" 2> /dev/null || true
    n=$((n + 1))
    [ "$code" != 0 ] || continue
    tail=$(tail -n 20 "$d/setup.out" 2> /dev/null) || tail=
    why="failed with exit status $code"
    [ "${secs%.*}" -lt "$limit" ] 2> /dev/null || why="ran out of time after $secs s (the limit is $limit s) and was stopped, exit status $code"
    vbw_die "the proof did not run: the setup line '$words' $why in its copy, so no check ran and nothing was recorded. The last lines of its output:"$'\n'"$tail"
  done
  vbw_out 'setup: %s (%d copies, %d.%d s)\n' "$words" "$n" "$((ms / 1000))" "$((ms % 1000 / 100))"
}
