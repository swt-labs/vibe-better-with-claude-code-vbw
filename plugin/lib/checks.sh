#!/usr/bin/env bash
[ -z "${VBW_LOADED_CHECKS:-}" ] || return 0 # load once per process (R299)
VBW_LOADED_CHECKS=1
# Running approved checks and commands (docs/proof.md), shared by vbw check and
# vbw prove. Nothing runs unless the current contract is approved; every argv
# is executed directly, never through a shell, with stdin closed and a timeout.

# reads.sh, proofsteps.sh and prooftime.sh load in the functions that call them, so a command that
# only loads this file opens none of them (R372).
# slots.sh loads here: every path that runs a check or a project command opens the run's slot store
# first (checks_begin, checks_open, slots_open) and totals it last (checks_end), and the run's code
# below reads the store's variables (SLOTS_STATE, SLOTS_MARK, SLOTS_UNIT) as it goes. A command that
# loads this file only to name a kept file (vbw show fix, checks_kept) pays one small load for it.
# shellcheck source=slots.sh
. "$VBW_LIB/slots.sh"

# checks_begin RECORD [strict]: die unless the contract is approved
# (checks_approved), then open this invocation's run (checks_open). Called
# directly, never in $(...).
checks_begin() {
  checks_approved "$@"
  checks_open
}

# checks_approved RECORD [strict]: die unless the contract is approved. Check
# files edited since the approval wait for it (CHECK_WAITING): the checks still
# run and the files are named, but with "strict" (proof) it dies. A check a fix
# added waits too, and never runs before the approval (CHECK_HELD, its ids). A
# file that only has lines added to its approved content (R269) does not wait:
# CHECK_JUDGED names each check that reads one, {check: {file: {blob, sha, n}}},
# for the proof to judge it with the approved content (the blob's bytes, sha their
# SHA-256, n the added lines); {} when there is none.
# Sets CHECK_HASH. Called directly, never in $(...).
checks_approved() {
  local waiting cls=""
  # shellcheck source=consent.sh
  . "$VBW_LIB/consent.sh"
  # shellcheck source=contract.sh
  . "$VBW_LIB/contract.sh"
  # shellcheck disable=SC2034 # read by the commands that source this file
  CHECK_HASH=$(contract_hash "$1")
  CHECK_WAITING="" CHECK_JUDGED='{}'
  if ! contract_approved "$CHECK_HASH"; then
    consent_has shape "$(contract_shape "$1")" \
      || vbw_die "the contract is not approved, or changed since it was approved: review it (vbw show contract), then ask the user with the approval menu (AskUserQuestion)"
    cls=$(contract_classify "$1")
    CHECK_WAITING=$(printf '%s\n' "$cls" | sed -n 's/^W	//p')
    CHECK_JUDGED=$(checks_judged "$1" "$cls")
    # Only the proof (strict) judges an added-to file with its approved content. Every other
    # run (vbw check, vbw mutate) runs its working content, as it does a waiting file: a break
    # measures the strengthened check, and a Dev's check sees the lines it added (F413).
    if [ "${2:-}" != strict ] && [ "$CHECK_JUDGED" != '{}' ]; then
      CHECK_WAITING=$(printf '%s\n%s' "$CHECK_WAITING" "$(printf '%s\n' "$cls" | sed -n 's/^A	\([^	]*\).*/\1/p')" | sed '/^$/d')
      CHECK_JUDGED='{}'
    fi
  fi
  if [ -n "$CHECK_WAITING" ]; then
    waiting=$(printf '%s' "$CHECK_WAITING" | tr '\n' ' ')
    [ "${2:-}" != strict ] || vbw_die "check files changed since it was approved, or added by a fix, are waiting for approval, and nothing runs them before: ${waiting% }
Next: review them, then ask the user to approve them once (vbw next asks), and run vbw prove again"
  fi
  CHECK_HELD=$(contract_held "$1")
}

# checks_say_waiting RECORD ID...: for the checks about to run, one line per check file waiting
# for approval (CHECK_WAITING) that a running check has as its file, naming those checks
# (R288). Information, not a refusal: no vbw: prefix, and the checks run on the file's working
# content. Each file is said once per command (the run's "said" file, as checks run in
# subshells). On stderr, as checks_run_all's caller captures stdout.
checks_say_waiting() {
  local record="$1" f ids line
  shift
  [ -n "${CHECK_WAITING:-}" ] && [ $# -gt 0 ] && [ -d "${CHECK_OUT:-}" ] || return 0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if grep -qxF -- "$f" "$CHECK_OUT/said" 2> /dev/null; then continue; fi
    ids=$(printf '%s' "$record" | jq -r --arg f "$f" --rawfile given <(printf '%s\0' "$@") '($given | split("\u0000")[:-1]) as $g
      | [.checks[] | select(.id as $i | $g | index($i)) | select((.files // []) | index($f)) | .id] | join(", ")')
    [ -n "$ids" ] || continue
    printf '%s\n' "$f" >> "$CHECK_OUT/said" 2> /dev/null || true
    line="$f is waiting for approval: $ids run now on its working content; vbw next asks the approval before the proof"
    printf '%s\n' "$line" >&2
  done <<< "$CHECK_WAITING"
}

# checks_judged RECORD CLASSIFIED: CHECK_JUDGED's object for the added-to rows
# ("A<TAB>file<TAB>n") of contract_classify's CLASSIFIED: the approved blob of each
# file (from the approval snapshot) and the SHA-256 of its bytes.
checks_judged() {
  local row f n blob sha files='{}'
  while IFS=$'\t' read -r row f n; do
    [ "$row" = A ] || continue
    blob=$(jq -r --arg f "$f" '.blobs[$f] // empty' "$VBW_RUNTIME/approved-contract.json") && [ -n "$blob" ] \
      && sha=$(git -C "$VBW_ROOT" cat-file blob "$blob" | vbw_sha256) \
      || vbw_die "cannot read the approved content of $f"
    files=$(printf '%s' "$files" | jq -c --arg f "$f" --arg b "$blob" --arg s "$sha" --argjson n "$n" '. + {($f): {blob: $b, sha: $s, n: $n}}')
  done <<< "$2"
  printf '%s' "$1" | jq -c --argjson a "$files" '[.checks[] | {key: .id, value: ([.files // [] | .[] | select($a[.] != null) | {key: ., value: $a[.]}] | from_entries)}
    | select(.value != {})] | from_entries'
}

# checks_open: this invocation's run, which needs no approval: CHECK_OUT, a
# fresh output directory (parallel Devs each get their own; it also keeps the
# slot waits), and the computer-wide slot store (slots_open). vbw fix done
# opens it before its planning, which holds vbw:plan, and asks for the approval
# only when a check or test file will run. Called directly, never in $(...).
checks_open() {
  CHECK_OUT=$(mktemp -d "$VBW_RUNTIME/run.XXXXXX") || vbw_die "cannot create a directory in $VBW_RUNTIME"
  vbw_guard_add dir "$CHECK_OUT"
  slots_open
}

# Removes the output directory (also on error or interrupt, through the guard).
checks_end() {
  slots_total
  vbw_guard_drop "$CHECK_OUT"
}

# checks_kept check|command NAME: the file, relative to the project root, that
# keeps the complete output of the check's or project command's latest failure
# in vbw prove (R118). It lives under the git-ignored runtime folder.
checks_kept() {
  case "$1" in
    check) printf '%s/output/%s.log\n' "${VBW_RUNTIME#"$VBW_ROOT"/}" "$2" ;;
    file) printf '%s/output/file-%s.log\n' "${VBW_RUNTIME#"$VBW_ROOT"/}" "$2" ;;
    *) printf '%s/output/command-%s.log\n' "${VBW_RUNTIME#"$VBW_ROOT"/}" "$2" ;;
  esac
}

# checks_keep CHECKS COMMANDS [FILES [pass-leaves]]: the results ({name: result}) of the checks and
# project commands that just ran, their output still in CHECK_OUT. Each failure
# or timeout moves its complete output to its kept file, replacing the older
# one (renamed from a temporary file in the same folder, so a reader never sees
# half a file); a pass removes it, except with "pass-leaves" (vbw check: a
# passing check never removes the proof's or another Dev's failure). Reused results are not in CHECKS or COMMANDS,
# and a check or command that did not run (skipped) leaves its file as it is.
checks_keep() {
  local kind name status out kept dir tmp files=${3:-} leaves=${4:-}
  [ -n "$files" ] || files='{}'
  dir="$VBW_RUNTIME/output"
  while IFS=$'\x1f' read -r -d '' kind name status; do
    case "$kind" in
      check | file) out="$CHECK_OUT/$name.out" ;;
      *) out="$CHECK_OUT/cmd-$name.out" ;;
    esac
    kept="$VBW_ROOT/$(checks_kept "$kind" "$name")"
    case "$status" in
      fail | timeout)
        [ -f "$out" ] || continue
        mkdir -p "$dir" || vbw_die "cannot create $dir"
        tmp=$(mktemp "$dir/keep.XXXXXX") || vbw_die "cannot create a temporary file in $dir"
        mv -f "$out" "$tmp" && mv -f "$tmp" "$kept" || { rm -f "$tmp"; vbw_die "cannot keep the output of $name in $kept"; }
        ;;
      pass) [ "$leaves" = pass-leaves ] || rm -f "$kept" ;;
    esac
  done < <(jq -n -j --slurpfile cs <(printf '%s' "$1") --slurpfile ms <(printf '%s' "$2") --slurpfile fs <(printf '%s' "$files") \
    '$cs[0] as $c | $ms[0] as $m | ($c | to_entries[] | "check\u001f\(.key)\u001f\(.value.status)\u0000"), ($m | to_entries[] | "command\u001f\(.key)\u001f\(.value.status)\u0000"),
      ($fs[0] | to_entries[] | "file\u001f\(.value.id)\u001f\(.value.status)\u0000")')
}

# checks_timer: what stops a unit's command at its timeout (CHECKS_TIMER): timeout
# where timeout --foreground works, else perl. Found once per process, before the
# runners start (checks_run_units), never inside a unit's slot.
CHECKS_TIMER=
# CHECKS_NICE: "nice" (the system program that lowers a process's priority) when it
# is on PATH, else empty; every unit then runs under it. Looked up with the timer.
CHECKS_NICE=
# CHECKS_PERL: "perl" when it is on PATH, else empty: only perl can start a unit in a
# process group of its own, so without it a run is not stoppable (checks_capture).
CHECKS_PERL=
checks_timer() {
  [ -z "$CHECKS_TIMER" ] || return 0
  if command -v perl > /dev/null 2>&1; then CHECKS_PERL='perl'; else CHECKS_PERL=; fi
  if command -v nice > /dev/null 2>&1; then CHECKS_NICE='nice'; else CHECKS_NICE=; fi
  if command -v timeout > /dev/null 2>&1 && timeout --foreground 5 true > /dev/null 2>&1; then CHECKS_TIMER='timeout'; else CHECKS_TIMER='perl'; fi
}

# Stopping a run (R325, D804). A proof or a check run told to stop (TERM, INT, HUP)
# ends the checks it started and keeps what finished. Each unit of a stoppable run
# starts in a process group of its own (checks_exec), the group id kept in a file
# of the unit's folder; checks_signal_group is the kernel's one place that sends a
# signal, and only to such a group: TERM, then KILL after a short grace. The run
# itself goes on in the background (checks_capture) so the command's own shell
# waits on it with a wait a signal can interrupt, never in a foreground $(...).
CHECKS_STOPPABLE=
CHECKS_RUN_PID=
CHECKS_CAP_OUT=
# shellcheck disable=SC2034 # read by the command's hook
CHECKS_PARTIAL=
CHECKS_UNIT_NAME=
# CHECKS_STOP_HOOK: a function the command sets to save what finished (it reads
# CHECKS_PARTIAL, the results of the units that finished, and gets the signal's name).
# shellcheck disable=SC2034 # set by the command that stops
CHECKS_STOP_HOOK=
# shellcheck disable=SC2034 # set by the command that stops
CHECKS_STOP_WHAT="the run"
# The grace between TERM and KILL, in tenths of a second.
CHECKS_STOP_GRACE=20

# checks_signal_group SIGNAL GROUP: send SIGNAL (TERM or KILL) to the process group
# GROUP of a check VBW started itself; nothing else is ever signalled. A group id
# that is not a plain number above 1 is refused.
checks_signal_group() {
  case "$2" in '' | *[!0-9]* | 0 | 1) return 1 ;; esac
  case "$1" in
    TERM) kill -TERM -- "-$2" 2> /dev/null || true ;;
    KILL) kill -KILL -- "-$2" 2> /dev/null || true ;;
    *) return 1 ;;
  esac
}

# checks_group_alive GROUP: some process of the group is still there (a probe, no signal).
checks_group_alive() {
  case "$1" in '' | *[!0-9]* | 0 | 1) return 1 ;; esac
  kill -0 -- "-$1" 2> /dev/null
}

# checks_stopping: the run was told to stop (its flag is in the run's folder).
checks_stopping() {
  [ -n "${CHECK_OUT:-}" ] && [ -e "$CHECK_OUT/stop" ]
}

# checks_stop_point: in a runner or a unit, called where it waits and before it starts
# anything: a stopping run gives back what the unit holds and ends it at once.
checks_stop_point() {
  checks_stopping || return 0
  [ -z "$CHECKS_UNIT_NAME" ] || checks_gate_forget "$CHECKS_UNIT_NAME"
  exit 0
}

# A refused process start (the system's process table or limit is full, so a fork fails): a
# runner whose shell cannot fork ends at once (bash 3.2) or after its own retries (bash 5)
# with no result, so its unit would read as "ended without a result" while the run went on
# starting units or its waiters waited (R351). The shell names the fork on the runner's own
# error output (CU_DIR/I.err), which tells a refusal apart from a runner that was killed. A
# run that can be stopped then ends as a stop does, naming the cause (checks_fork_end).

# checks_fork_refused FILE: the error output FILE tells that a process could not be started.
# The shell alone reads it: a look that forked would be refused too.
checks_fork_refused() {
  local line
  [ -s "$1" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in *"fork: "*) return 0 ;; esac
  done < "$1"
  return 1
}

# checks_fork_note I: unit I's runner ended on a refused process start. In a run that can
# be stopped its name is kept in the run's folder and the run is told to stop (the units
# running finish, nothing new starts, no wait goes on); the command's own shell then ends
# it (checks_fork_end). Elsewhere the unit fails (checks_run_units).
checks_fork_note() {
  : > "$CU_DIR/$1.fork"
  [ -n "${CHECKS_STOPPABLE:-}" ] || return 0
  { printf '%s\n' "${CU_NAME[$1]}" >> "$CHECK_OUT/forkrefused"; } 2> /dev/null || true
  { : > "$CHECK_OUT/stop"; } 2> /dev/null || true
}

# checks_fork_failed: the result of a unit whose runner ended on a refused process start,
# written by the shell alone.
checks_fork_failed() {
  printf '%s\n' '{"status":"fail","exit":null,"seconds":0,"tail":"cannot start a process (the system refused a fork)"}'
}

# checks_fork_end RESULTS: after a run stopped by a refused process start, the command's
# own shell (checks_capture) ends as a stop does: what finished (RESULTS) goes to the
# command's hook, the units that failed are named with the cause, the places the command
# holds are given back, and it exits 1. Nothing is recorded as proved.
checks_fork_end() {
  local names='' line
  [ -s "$CHECK_OUT/forkrefused" ] || return 0
  trap '' INT TERM HUP
  while IFS= read -r line || [ -n "$line" ]; do names="$names$line "; done < "$CHECK_OUT/forkrefused"
  # shellcheck disable=SC2034 # read by the command's hook
  CHECKS_PARTIAL=$1
  [ -z "$CHECKS_STOP_HOOK" ] || "$CHECKS_STOP_HOOK" fork || true
  vbw_out 'vbw: cannot start a process (the system refused a fork): %sfailed; the checks that finished are kept, nothing is recorded as proved\n' "$names" >&2
  slots_gone "${SLOTS_UNIT:-}"
  vbw_guard_run
  exit 1
}

# checks_capture VAR COMMAND...: VAR is what COMMAND prints, like VAR=$(COMMAND ...),
# with the command's own shell free to answer a stop while it waits. COMMAND and every
# shell under it ignore INT, TERM and HUP (VBW_TRAPS_HELD keeps it so): a signal sent to
# the whole process group (Ctrl+C, a closed terminal) is the command's own shell's to
# answer, and the run ends by its flag, its results whole. On a machine without perl no
# unit can be stopped (CHECKS_PERL): a plain VAR=$(COMMAND ...), a signal waiting for its end.
# COMMAND runs without set -e, as it would inside $(...): a background subshell keeps the
# option, and under it bash 3.2 ends a ( ! FUNCTION ) subshell with 1 when FUNCTION
# returns 1, so every copy's read lists were doubted and dropped.
checks_capture() {
  local cap_var=$1 cap_pid cap_rc=0 cap_out
  shift
  checks_timer
  if [ -z "$CHECKS_PERL" ]; then
    cap_out=$("$@")
    printf -v "$cap_var" '%s' "$cap_out"
    return 0
  fi
  cap_out=$(mktemp "$CHECK_OUT/cap.XXXXXX") || vbw_die "cannot create a file in $CHECK_OUT"
  VBW_TRAPS_HELD=1
  trap 'checks_stop_run INT 130' INT
  trap 'checks_stop_run TERM 143' TERM
  trap 'checks_stop_run HUP 129' HUP
  CHECKS_STOPPABLE=1
  CHECKS_CAP_OUT=$cap_out
  (
    trap '' INT TERM HUP
    set +e
    "$@"
  ) > "$cap_out" &
  cap_pid=$!
  CHECKS_RUN_PID=$cap_pid
  wait "$cap_pid" || cap_rc=$?
  CHECKS_RUN_PID=
  CHECKS_STOPPABLE=
  printf -v "$cap_var" '%s' "$(cat "$cap_out")"
  checks_fork_end "${!cap_var}"
  rm -f "$cap_out"
  return "$cap_rc"
}

# checks_capture_end: what the command's runs found is saved: a stop has nothing more to
# keep, and the three signals are the slots' and the guard's again. Until then, between
# two runs and after the last one too, a stop saves it (checks_stop_run).
checks_capture_end() {
  [ -n "$VBW_TRAPS_HELD" ] || return 0
  VBW_TRAPS_HELD=
  if [ "${SLOTS_STATE:-}" = on ]; then slots_traps; else vbw_guard_traps; fi
}

# checks_stop_run SIGNAL CODE: the command's own shell got SIGNAL while a run was in the
# background, or before what its runs found was saved. Later signals are ignored until it is done. The flag tells the run to
# start nothing and its waits to end; every check's group gets TERM, and KILL once the
# grace has passed; the run's shell is waited for, its partial results (the units that
# finished, never a stopped one) go to the command's hook, which saves them; then the
# places this command holds are given back and it exits with CODE.
checks_stop_run() {
  trap '' INT TERM HUP
  local f g n=0 any pid=
  # No run in the background: no process to wait for.
  [ -z "$CHECKS_STOPPABLE" ] || pid=${CHECKS_RUN_PID:-$!}
  : > "$CHECK_OUT/stop"
  while :; do
    any=0
    for f in "$CHECK_OUT"/units.*/*.pg; do
      [ -f "$f" ] || continue
      g=
      { read -r g < "$f"; } 2> /dev/null || true
      case "$g" in '' | *[!0-9]*) any=1; continue ;; esac
      checks_group_alive "$g" || continue
      any=1
      [ -e "$f.stopped" ] || : > "$f.stopped"
      if [ "$n" -ge "$CHECKS_STOP_GRACE" ]; then
        checks_signal_group KILL "$g"
      elif [ ! -e "$f.termed" ]; then
        : > "$f.termed"
        checks_signal_group TERM "$g"
      fi
    done
    if [ "$any" -eq 0 ] && { [ -z "$pid" ] || ! kill -0 "$pid" 2> /dev/null; }; then break; fi
    [ "$n" -lt $((CHECKS_STOP_GRACE + 100)) ] || break
    sleep 0.1
    n=$((n + 1))
  done
  [ -z "$pid" ] || { wait "$pid"; } 2> /dev/null || true
  CHECKS_PARTIAL=
  # shellcheck disable=SC2034 # read by the command's hook
  [ ! -f "$CHECKS_CAP_OUT" ] || CHECKS_PARTIAL=$(cat "$CHECKS_CAP_OUT")
  [ -z "$CHECKS_STOP_HOOK" ] || "$CHECKS_STOP_HOOK" "$1" || true
  vbw_out 'vbw: %s was stopped (%s); the checks that finished are kept\n' "$CHECKS_STOP_WHAT" "$1" >&2
  slots_gone "${SLOTS_UNIT:-}"
  vbw_guard_run
  exit "$2"
}

# The launcher every unit's command runs under (R336). It starts the command, waits
# for it, and tells how it ended: a command killed by a signal gets the signal's name
# written to the file named first (an exit code of its own, 137 included, writes
# nothing); the launcher exits with the code a shell would read (128+N for a signal).
# TERM, INT and HUP reach the command as a member of the launcher's process group (a
# stop's group signal, the terminal's Ctrl-C), never from the launcher, which ignores
# them and stays to tell how the command ended: VBW signals only through
# checks_signal_group (R325). The command is forked before the launcher ignores them,
# so it keeps the defaults it was given.
CHECKS_LAUNCH_PERL='use Config; my $f = shift @ARGV; my $pid = fork; if (!defined $pid) { print STDERR "cannot run $ARGV[0]: $!\n"; exit 127 } if (!$pid) { exec { $ARGV[0] } @ARGV or do { print STDERR "cannot run $ARGV[0]: $!\n"; exit 127 } } $SIG{$_} = "IGNORE" for qw(TERM INT HUP); my $w; do { $w = waitpid($pid, 0) } while ($w < 0 && $!{EINTR}); my $s = $?; if ($s & 127) { my $n = $s & 127; my @names = split " ", $Config{sig_name}; if (open(my $o, ">", $f)) { print $o $names[$n]; close $o } exit 128 + $n } exit $s >> 8'

# The figure of a unit's time that the machine's load cannot swing (R374, D985): the
# unit's CPU time (user plus system, from the same time call as its seconds) over the
# CPU time of a fixed piece of work, sampled before and after the unit and averaged,
# times the CPU time a reference machine takes for that work (CHECKS_YARD_REF,
# milliseconds). Under load the unit's CPU time swells with the yardstick's, so the
# quotient stays. Only a proof asks for it (CHECKS_FIGURE).
CHECKS_YARD_REF=100
CHECKS_YARD=
CHECK_SCALED=

# checks_ms VALUE: a time as the shell's timer prints it ("S.mmm") in milliseconds, in
# CHECKS_MS; empty for anything else.
checks_ms() {
  CHECKS_MS=
  case "$1" in
    [0-9]*.[0-9][0-9][0-9]) CHECKS_MS=$((10#${1%.*} * 1000 + 10#${1#*.})) ;;
  esac
  return 0
}

# checks_yard: sets CHECKS_YARD to the milliseconds of CPU time (user plus system) that
# a fixed piece of work (a perl loop of four million steps) takes now; empty without
# perl or when the timer gave no reading.
checks_yard() {
  local TIMEFORMAT='%U %S' t u s
  CHECKS_YARD=
  [ -n "$CHECKS_PERL" ] || return 0
  t=$({ time perl -e '$i = 0; $i++ while $i < 4000000'; } 2>&1) || return 0
  t=${t##*$'\n'}
  u=${t% *} s=${t#* }
  checks_ms "$u"
  u=$CHECKS_MS
  checks_ms "$s"
  [ -n "$u" ] && [ -n "$CHECKS_MS" ] || return 0
  CHECKS_YARD=$((u + CHECKS_MS))
  return 0
}

# checks_exec TIMEOUT OUTFILE ARGV...: run ARGV from the project root, output to
# OUTFILE, stopped at TIMEOUT seconds. Sets CHECK_CODE and CHECK_SECONDS, the
# unit's time in tenths of a second as a decimal ("0.4", "12.0"). The shell's own
# timer reads it (the time keyword with TIMEFORMAT %R: milliseconds, bash 3.2, no
# process of its own); a failed read falls back to whole seconds. A proof
# (CHECKS_FIGURE) also sets CHECK_SCALED, the unit's figure on the yardstick basis
# in seconds ("0.412"), empty when no reading was possible.
checks_exec() {
  local t="$1" out="$2" TIMEFORMAT='%R %U %S' tf ms cenv=() unstore=() grp=() lau=() sigf="$2.sig" wall usr sys cpu yb='' ya y2 m
  shift 2
  CHECK_SIGNAL=
  rm -f "$sigf"
  # Without perl a signal's end reads as the exit code a shell gives it.
  if command -v perl > /dev/null 2>&1; then lau=(perl -e "$CHECKS_LAUNCH_PERL" "$sigf"); fi
  # A unit of a stoppable run (CHECKS_PG: the file that remembers its group) starts in a
  # process group of its own, the group id written to that file before the unit's command
  # runs: the stop signals the group (checks_signal_group), the unit's own children included.
  # A unit that never leaves its group could not be stopped, so the group is made first.
  # Then the signals the run ignores (checks_capture) get their defaults back, before the
  # file is there and the group can be signalled. The group is not the terminal's, so a
  # unit that uses the terminal would be suspended, its timeout never reaching it: with
  # TTIN and TTOU ignored its read fails at once instead.
  if [ -n "${CHECKS_PG:-}" ]; then
    checks_stop_point
    grp=(perl -e 'setpgrp(0, 0); $SIG{$_} = "DEFAULT" for qw(INT QUIT TERM HUP); $SIG{$_} = "IGNORE" for qw(TTIN TTOU); if (open(my $f, ">", shift @ARGV)) { print $f $$; close $f } exec { $ARGV[0] } @ARGV or do { print STDERR "cannot run $ARGV[0]: $!\n"; exit 127 }' "$CHECKS_PG")
  fi
  # The unit's share of the cores (CHECKS_UNIT_SHARE, set by checks_unit_run), told to
  # the build tools that read it, unless the user's environment already sets them.
  if [ -n "${CHECKS_UNIT_SHARE:-}" ]; then
    [ -n "${CARGO_BUILD_JOBS+x}" ] || cenv+=("CARGO_BUILD_JOBS=$CHECKS_UNIT_SHARE")
    [ -n "${GOMAXPROCS+x}" ] || cenv+=("GOMAXPROCS=$CHECKS_UNIT_SHARE")
    [ -n "${MAKEFLAGS+x}" ] || cenv+=("MAKEFLAGS=-j$CHECKS_UNIT_SHARE")
  fi
  # The file the unit's kernel logs its own reads in (R279, CHECKS_KERNEL_READS, set by
  # checks_unit_run when the proof tracks reads): one per unit.
  [ -z "${CHECKS_KERNEL_READS:-}" ] || cenv+=("VBW_KERNEL_READS=$CHECKS_KERNEL_READS")
  # A unit holds a slot in this run's store only: with the store off it carries no
  # store of an outer run either (VBW_PROOF_UNIT marks it in both cases).
  # A nested run (the store is the one it inherited, SLOTS_MARK empty) passes it on,
  # so a run started deeper is nested too.
  [ -n "$SLOTS_MARK" ] || [ "$SLOTS_STATE" = nested ] || unstore=(-u VBW_SLOT_STORE)
  checks_timer
  CHECK_SCALED=
  if [ -n "${CHECKS_FIGURE:-}" ]; then checks_yard; yb=$CHECKS_YARD; fi
  SECONDS=0
  CHECK_CODE=0
  tf="$out.time"
  # A signal ignored by the environment stays ignored in its children (some CI
  # runners start everything with SIGALRM/SIGTERM ignored). So timeout escalates
  # to SIGKILL, which cannot be ignored, and perl resets SIGALRM before the alarm.
  # A unit never sees the session that runs the proof (VBW_SESSION_ID): a project's
  # tests must give one result whoever proves them.
  # --foreground keeps the unit in the run's process group, so Ctrl-C reaches it as
  # it does under perl; without it GNU timeout starts a group of its own and an
  # interrupted run waited for its units to end (T148, Linux).
  if [ "$CHECKS_TIMER" = timeout ]; then
    { time ${grp[@]+"${grp[@]}"} ${lau[@]+"${lau[@]}"} env -u VBW_SESSION_ID ${unstore[@]+"${unstore[@]}"} VBW_PROOF_UNIT=1 ${SLOTS_MARK:+"$SLOTS_MARK"} ${cenv[@]+"${cenv[@]}"} ${CHECKS_NICE:+"$CHECKS_NICE"} timeout --foreground -k 5 "$t" "$@" > "$out" 2>&1 < /dev/null || CHECK_CODE=$?; } 2> "$tf"
  else
    { time ${grp[@]+"${grp[@]}"} ${lau[@]+"${lau[@]}"} env -u VBW_SESSION_ID ${unstore[@]+"${unstore[@]}"} VBW_PROOF_UNIT=1 ${SLOTS_MARK:+"$SLOTS_MARK"} ${cenv[@]+"${cenv[@]}"} ${CHECKS_NICE:+"$CHECKS_NICE"} perl -e '$SIG{ALRM} = "DEFAULT"; alarm shift @ARGV; exec { $ARGV[0] } @ARGV or do { print STDERR "cannot run $ARGV[0]: $!\n"; exit 127 }' \
      "$t" "$@" > "$out" 2>&1 < /dev/null || CHECK_CODE=$?; } 2> "$tf"
  fi
  CHECK_SECONDS=$SECONDS
  if [ -f "$sigf" ]; then
    CHECK_SIGNAL=$(head -n 1 "$sigf" 2> /dev/null)
    rm -f "$sigf"
  fi
  # The unit's command ended on its own: its group is no one's to stop (a stopped
  # unit keeps its file, so the stop can still look for what its command left).
  [ -z "${CHECKS_PG:-}" ] || checks_stopping || rm -f "$CHECKS_PG"
  # The reading is "S.mmm U.mmm S.mmm" (wall, user, system); anything else (an empty
  # file) keeps the whole seconds.
  ms=$(tail -n 1 "$tf" 2> /dev/null)
  rm -f "$tf"
  read -r wall usr sys _ <<< "$ms" || true
  checks_ms "$wall"
  if [ -n "$CHECKS_MS" ]; then ms=$(((CHECKS_MS + 50) / 100)); CHECK_SECONDS="$((ms / 10)).$((ms % 10))"; fi
  if [ -n "${CHECKS_FIGURE:-}" ]; then
    checks_ms "$usr"
    cpu=$CHECKS_MS
    checks_ms "$sys"
    if [ -n "$cpu" ] && [ -n "$CHECKS_MS" ]; then cpu=$((cpu + CHECKS_MS)); else cpu=''; fi
    checks_yard
    ya=$CHECKS_YARD
    if [ -n "$cpu" ] && [ -n "$yb" ] && [ -n "$ya" ] && [ $((yb + ya)) -gt 0 ]; then
      y2=$((yb + ya))
      m=$(((cpu * CHECKS_YARD_REF * 2 + y2 / 2) / y2))
      printf -v CHECK_SCALED '%d.%03d' $((m / 1000)) $((m % 1000))
    fi
  fi
}

# checks_result OUTFILE TIMEOUT EXPECT_EXIT [OUTPUT_REGEX]: the result object.
# A run that lasted its whole timeout and failed was stopped by it. A run that
# left no output file (its wrapper died) reads as empty output.
checks_result() {
  local out="$1"
  [ -f "$out" ] || out=/dev/null
  jq -n --rawfile out "$out" --argjson code "$CHECK_CODE" --argjson secs "$CHECK_SECONDS" \
    --argjson t "$2" --argjson want "$3" --arg re "${4:-}" --arg sig "${CHECK_SIGNAL:-}" --arg scaled "${CHECK_SCALED:-}" '
    ($out | split("\n") | map(select(length > 0)) | .[-20:] | join("\n") | .[-2000:]) as $tail
    | if $code != 0 and $secs >= $t then {status: "timeout", exit: null, seconds: $secs, tail: $tail}
      else {status: (if $code == $want and ($re == "" or ($out | test($re))) then "pass" else "fail" end),
            exit: $code, seconds: $secs, tail: $tail}
           | if .status == "fail" and $sig != "" then . + {signal: $sig} else . end end
    | if $scaled != "" then . + {scaled: ($scaled | tonumber)} else . end'
}

# The exclusion gate (R45), under .vbw/runtime/gate: every running check is a
# registration file "reg.PID.ID" holding "alone" or "shared". An alone check
# runs when nothing else is registered; a shared check runs when no alone check
# is registered and none is waiting. A short lock file (gate/mutex) makes the
# look and the registration one step. Registrations of a dead process are taken over
# (kill -0 is only a liveness probe), and every hold is released on exit,
# or interrupt through the guard. A shared check also waits while the live
# registrations already number the limit (the limit checks_run_all reads
# once per run and hands on in CHECKS_LIMIT), so separate processes never pass the limit together. The in-process
# runner starts at most the limit at once; the gate holds the same limit across
# processes. A waiting check never fails for having waited.

# checks_gate_live FILE: the process named in the file's name (NAME.PID...) is alive.
checks_gate_live() {
  local pid="${1##*/}"
  pid="${pid#*.}"
  pid="${pid%%.*}"
  [ -n "$pid" ] && kill -0 "$pid" 2> /dev/null
}

# checks_gate_blocker KIND: print "ID PID" of the check blocking KIND ("alone" or
# "shared") and return 0, or return 1 when nothing blocks. Dead registrations are
# dropped. A shared check is also blocked when the live registrations number the
# limit in $2 (empty: no limit): it prints one live registration of another
# process (R294), or "-" when all are this process's own.
checks_gate_blocker() {
  local kind="$1" limit="${2:-}" f id pid n=0 held other="" ownb=""
  for f in "$VBW_RUNTIME"/gate/reg.* "$VBW_RUNTIME"/gate/want.*; do
    [ -e "$f" ] || continue
    checks_gate_live "$f" || { rm -f "$f"; continue; }
    id="${f##*.}"
    pid="${f##*/}"
    pid="${pid#*.}"
    pid="${pid%%.*}"
    case "${f##*/}" in
      want.*) [ "$kind" = shared ] || continue ;;
      *)
        n=$((n + 1))
        [ -n "$other" ] || [ "$pid" = "$$" ] || other="$id $pid"
        if [ "$kind" = shared ]; then
          # Read by the shell itself, never a process per registration at every entry.
          held=
          { read -r held < "$f"; } 2> /dev/null || true
          [ "$held" = alone ] || continue
        fi
        ;;
    esac
    # Another command's blocker is the one to name; this process's own is the last resort.
    [ "$pid" != "$$" ] || { [ -n "$ownb" ] || ownb="$id $pid"; continue; }
    printf '%s %s\n' "$id" "$pid"
    return 0
  done
  if [ "$kind" = shared ] && [ -n "$limit" ] && [ "$n" -ge "$limit" ]; then
    printf '%s\n' "${other:-${ownb:--}}"
    return 0
  fi
  [ -z "$ownb" ] || { printf '%s\n' "$ownb"; return 0; }
  return 1
}

# checks_gate_foreign DIR: another process (another vbw command of this project) holds or wants the gate.
checks_gate_foreign() {
  local f
  for f in "$1"/reg.* "$1"/want.*; do
    [ -e "$f" ] || continue
    case "${f##*/}" in "reg.$$."* | "want.$$."*) ;; *) return 0 ;; esac
  done
  return 1
}

# checks_gate_enter ID ALONE: wait for the gate, then register this check.
checks_gate_enter() {
  local id="$1" kind=shared g="$VBW_RUNTIME/gate" idle=0 want='' owner file limit since='' took=0 lost='' blocker
  [ "$2" != true ] || kind=alone
  limit="${CHECKS_LIMIT:-}"
  [ -n "$limit" ] || limit=$(vbw_check_jobs) || limit=1
  [ -d "$g" ] || mkdir -p "$g" || vbw_die "cannot create $g"
  while :; do
    # The lock is the file mutex holding its owner's pid, made by the exclusive
    # create (no process of its own, and one removal gives it back: T180, its
    # take and release lie between a unit giving its slot back and the next
    # unit taking one). A folder of that name, left by an older VBW with its pid
    # in mutex/pid, excludes just the same, and one taken over is removed whole.
    if [ "$took" = 1 ] || vbw_lock_create "$g/mutex"; then
      took=0
      if [ -d "$g/mutex" ]; then vbw_guard_add dir "$g/mutex"; else vbw_guard_add lock "$g/mutex"; fi
      idle=0 lost=''

      if blocker=$(checks_gate_blocker "$kind" "$limit"); then
        # Only a wait for another VBW command counts; this run's own units queue at the gate silently (R94).
        # The line names the check and command that hold it (R294).
        if [ -z "$since" ] && checks_gate_foreign "$g"; then
          since=$(date +%s)
          case "$blocker" in
            - | *" $$") blocker= ;;
          esac
          if [ -n "$blocker" ]; then
            vbw_wait_say "another VBW command's check ${blocker% *} (pid ${blocker##* }) in this project" "$since"
          else
            vbw_wait_say "another VBW command's checks in this project" "$since"
          fi
        fi
        # An alone check that has to wait holds back new shared checks, so it is not starved;
        # the launcher, which waits for that before it starts the next unit, is woken.
        if [ "$kind" = alone ] && [ -z "$want" ]; then
          want="$g/want.$$.$id"
          : > "$want"
          vbw_guard_add file "$want"
          checks_wake
        fi
      else
        [ -z "$want" ] || vbw_guard_drop "$want"
        printf '%s\n' "$kind" > "$g/reg.$$.$id"
        vbw_guard_add file "$g/reg.$$.$id"
        [ "$kind" != alone ] || checks_wake
        vbw_guard_drop "$g/mutex"
        # A wait at the gate is told like a wait for a slot (T149); with the store off it is not told.
        [ "${SLOTS_STATE:-}" != on ] || slots_waited "$since"
        return 0
      fi
      vbw_guard_drop "$g/mutex"
    else
      # A mutex whose owner is gone (or never wrote its pid) is taken over by renaming
      # its owner file (vbw_lock_takeover): of two waiters that find the same dead
      # owner only one wins, and neither removes a lock a third took in between.
      idle=$((idle + 1))
      file=$g/mutex
      [ ! -d "$file" ] || file=$file/pid
      # The owner is read once: empty means a handover in progress, never a dead owner.
      owner=$(vbw_lock_holder "$file")
      if [ -n "$owner" ]; then
        lost=''
        checks_gate_live "x.$owner" || { vbw_lock_takeover "$file" "$owner" && took=1; }
      else
        # No owner for about 5 s: one that died before it wrote its id.
        [ -n "$lost" ] || lost=$(vbw_lock_seconds)
        if [ $(($(vbw_lock_seconds) - lost)) -ge 5 ] && vbw_lock_takeover "$file" ""; then took=1; fi
      fi
    fi
    [ "$took" = 1 ] || { checks_stop_point; slots_nap "$idle"; }
  done
}

# checks_gate_leave ID: release this check's registration.
checks_gate_leave() {
  vbw_guard_drop "$VBW_RUNTIME/gate/reg.$$.$1"
}

# The runner of units. A unit is one thing to run: a check, a project command
# or a test file. It is a JSON object {name, out, argv, timeout, exit, output,
# alone[, slot]}: name keys its result and its place in the gate, out is the
# file (in CHECK_OUT) that keeps its output, argv is the command, timeout the
# seconds it may take, exit and output (a regex, "" for none) what a pass is,
# alone whether nothing else may run beside it, slot the one copy it runs in.
#
# Without slot copies (PROOF_COPIES empty) a unit runs where the caller is.
# With them (proofcopy_create_slots) each unit takes a free slot copy for its
# run, with that copy's access times reset before it and its read list
# collected after it (reads.sh); the result then carries that list as "reads"
# ({files, dirs, git}, null when it could not be written down). A copy serves
# one unit at a time, so read lists of units running together stay apart.
#
# The runner keeps its places busy (T179): one jq pass reads every unit's
# launch data and one merges the results, never one per unit; a unit's copy
# and place are free as soon as its slot and its gate place are given back,
# and the launcher waits for that on a wake-up, never on a fixed pause.
# Each run of units keeps its files (results, read lists, markers, the wake
# FIFO) in a folder of its own under CHECK_OUT (CU_DIR): a later run in the
# same output folder never reads an earlier run's.

# checks_gate_forget NAME: drop the gate places this process holds for a unit
# whose runner is gone (killed, so it could not release them itself).
checks_gate_forget() {
  rm -f "$VBW_RUNTIME/gate/reg.$$.$1" "$VBW_RUNTIME/gate/want.$$.$1"
  slots_give "$1"
}

# checks_lost NAME: the result of a unit whose runner ended without leaving one.
checks_lost() {
  jq -n --arg id "$1" '{status: "skipped", exit: null, seconds: 0,
    tail: "not run: the runner of \($id) ended without a result (it was killed or crashed)"}'
}

# checks_unit RECORD ID: the unit of a check.
checks_unit() {
  printf '%s' "$1" | jq -c --arg id "$2" '.checks[] | select(.id == $id)
    | {name: .id, out: "\(.id).out", argv: .run, timeout: (.timeout // 300), exit: (.exit // 0),
       output: (.output // ""), alone: (.alone // false)}'
}

# checks_units_load UNITS: every unit's launch data, from one jq pass over the
# units (a JSON array): CU_COUNT units; for unit I, CU_NAME, CU_OUT, CU_TIMEOUT,
# CU_EXIT, CU_OUTPUT, CU_ALONE, CU_PIN (the copy it names, or empty), CU_IN
# (the folder of the copy it runs in, .dir: empty for the copy's root), CU_JUDGED (the
# {file: blob} it is judged with in a clean copy, proofcopy_judge, or empty) and its
# argv, CU_ARGC[I] words of CU_ARGV from CU_AT[I]. checks_run_units declares them.
checks_units_load() {
  local f=() a k=0 c
  while IFS= read -r -d '' a; do f+=("$a"); done < <(printf '%s' "$1" | jq -j '.[]
    | [.name, .out, (.timeout | tostring), (.exit | tostring), .output, (.alone | tostring), (.slot // "" | tostring),
       (.dir // ""), ((.judged // {}) | if length == 0 then "" else tojson end), (.argv | length | tostring)] + .argv | .[] + "\u0000"')
  CU_COUNT=0
  while [ "$k" -lt ${#f[@]} ]; do
    CU_NAME[CU_COUNT]=${f[k]}
    CU_OUT[CU_COUNT]=${f[k + 1]}
    CU_TIMEOUT[CU_COUNT]=${f[k + 2]}
    CU_EXIT[CU_COUNT]=${f[k + 3]}
    CU_OUTPUT[CU_COUNT]=${f[k + 4]}
    CU_ALONE[CU_COUNT]=${f[k + 5]}
    CU_PIN[CU_COUNT]=${f[k + 6]}
    CU_IN[CU_COUNT]=${f[k + 7]}
    CU_JUDGED[CU_COUNT]=${f[k + 8]}
    c=${f[k + 9]}
    CU_AT[CU_COUNT]=${#CU_ARGV[@]}
    CU_ARGC[CU_COUNT]=$c
    [ "$c" -eq 0 ] || CU_ARGV+=("${f[@]:k + 10:c}")
    k=$((k + 10 + c))
    CU_COUNT=$((CU_COUNT + 1))
  done
}

# checks_unit_run I [SLOT]: run unit I (checks_units_load), in slot copy number
# SLOT when given; print its result object. In a runner (CU_RUNNER) the unit's
# copy and place are free once its slot and its gate place are given back
# (checks_unit_free): the next unit starts while this one writes its result.
checks_unit_run() {
  # shellcheck source=proofsteps.sh
  . "$VBW_LIB/proofsteps.sh"
  local i=$1 name out t want re alone copy here=$PWD st="" reads=true res t0 collected=false list a c why base
  name=${CU_NAME[i]} out=$CHECK_OUT/${CU_OUT[i]} t=${CU_TIMEOUT[i]} want=${CU_EXIT[i]} re=${CU_OUTPUT[i]} alone=${CU_ALONE[i]}
  a=${CU_AT[i]} c=${CU_ARGC[i]} list=$CU_DIR/$i.reads
  CHECKS_UNIT_NAME=$name
  checks_stop_point
  # In a stoppable run the unit's command starts in a group of its own (checks_exec).
  local CHECKS_PG=
  [ -z "$CHECKS_STOPPABLE" ] || CHECKS_PG=$CU_DIR/$i.pg
  if [ -n "${2:-}" ]; then
    copy=${PROOF_COPIES[$2]}
    st="${copy%/*}/reads"
    # Which copy it ran in, for checks_doubt.
    printf '%s\n' "$2" > "$CU_DIR/$i.copy" || return 1
    cd "$copy" || return 1
  fi
  checks_gate_enter "$name" "$alone"
  # Its share of the cores (T172): every core alone, else the run's share.
  local CHECKS_UNIT_SHARE=${CHECKS_SHARE:-}
  [ "$alone" != true ] || CHECKS_UNIT_SHARE=${CHECKS_CORES:-}
  local CHECKS_KERNEL_READS=
  # The slot is taken after the gate and before the reset and the command, and kept
  # until the read list is collected: the tracking is the unit's own work, inside
  # its slot. The timeout counts from the command's start, never from the wait.
  slots_take "$name"
  if [ -n "$st" ]; then
    # The read tracking runs in a proof's copies only. PROOFTIME_FILE is set only by prooftime_begin,
    # which loads prooftime.sh, so a unit that finds it empty never calls the clock.
    # shellcheck source=reads.sh
    . "$VBW_LIB/reads.sh"
    # shellcheck source=proofcopy.sh
    . "$VBW_LIB/proofcopy.sh"
    t0=
    [ -z "${PROOFTIME_FILE:-}" ] || t0=$(prooftime_clock)
    reads_reset "$copy" "$st" || reads=false
    # The unit's kernel logs its own reads of the project here (R279), apart from the unit's.
    : > "$st/kernel-reads" 2> /dev/null && CHECKS_KERNEL_READS=$st/kernel-reads
    [ -z "$t0" ] || prooftime_span tracking "$t0"
    # An added-to check file is the approved content in this copy while the unit runs (R269).
    [ -z "${CU_JUDGED[i]:-}" ] || proofcopy_judge "$copy" "${CU_JUDGED[i]}"
  fi
  # A unit with a folder (a test file form's dir) runs in it. A folder the commit
  # does not have, or one a link leads out of the copy, fails the unit, naming
  # it, and runs nothing.
  why=
  if [ -n "${CU_IN[i]:-}" ]; then
    why="is not in the commit"
    base=$(pwd -P)
    if cd -P "./${CU_IN[i]}" 2> /dev/null; then
      case "$PWD/" in
        "$base"/?*) why= ;;
        *) why="leads outside the clean copy (a symbolic link)"; cd "$base" || return 1 ;;
      esac
    fi
  fi
  if [ -n "$why" ]; then
    vbw_out 'the folder %s/ (the dir of the test file form) %s: no test file of the form can run\n' "${CU_IN[i]}" "$why" > "$out"
    # A unit that never ran took no time on any basis: its figure is zero, not missing.
    CHECK_CODE=1 CHECK_SECONDS=0 CHECK_SCALED=
    [ -z "${CHECKS_FIGURE:-}" ] || CHECK_SCALED=0.000
  else
    checks_exec "$t" "$out" ${CU_ARGV[@]+"${CU_ARGV[@]:a:c}"}
    [ -z "${CU_IN[i]:-}" ] || cd "${copy:-$here}" || return 1
  fi
  if [ -n "$st" ]; then
    t0=
    [ -z "${PROOFTIME_FILE:-}" ] || t0=$(prooftime_clock)
    # Only the unit's own first word can leave its folder off (reads_program_dir, and only
    # for a script that lists nothing); a script started from inside a test never does (D810).
    if [ "$reads" = true ] && reads_collect "$copy" "$st" "${CU_ARGV[a]:-}" > "$list"; then collected=true; fi
    [ -z "$t0" ] || prooftime_span tracking "$t0"
    [ -z "${CU_JUDGED[i]:-}" ] || proofcopy_unjudge "$copy" "${CU_JUDGED[i]}"
    # Nothing after this looks into the copy, which the next unit may take at once.
    cd "$here" || return 1
  fi
  slots_give "$name"
  checks_gate_leave "$name"
  checks_unit_free "$i"
  res=$(checks_result "$out" "$t" "$want" "$re")
  # A proof counts the unit as it finishes (vbw check never does).
  proofsteps_unit_done
  if [ -z "$st" ]; then
    printf '%s\n' "$res"
  elif [ "$collected" = true ]; then
    printf '%s' "$res" | jq -c --slurpfile r "$list" '. + {reads: $r[0]}'
  else
    printf '%s' "$res" | jq -c '. + {reads: null}'
  fi
}

# checks_unit_free I: in a runner, unit I needs its copy and its place no more:
# its marker in CU_DIR, then the launcher is woken. Nothing outside a runner.
checks_unit_free() {
  [ -n "${CU_RUNNER:-}" ] || return 0
  { : > "$CU_DIR/$1.free"; } 2> /dev/null || true
  checks_wake
}

# checks_wake: wake the launcher of this run of units through its wake FIFO
# (CU_WAKE), opened for reading and writing, which never blocks: the launcher
# holds it open while it runs, and when it is gone what is written is dropped.
checks_wake() {
  [ -n "${CU_WAKE:-}" ] || return 0
  { printf '\n' 1<> "$CU_DIR/wake"; } 2> /dev/null || true
}

# checks_wake_wait: in the launcher, wait until a runner wakes it, at most a
# second (a runner killed outright wakes no one), or 0.05 s where no FIFO could
# be made. The FIFO is file descriptor 8 while checks_units_parallel runs.
checks_wake_wait() {
  if [ -n "$CU_WAKE" ]; then read -r -t 1 -u 8 _ || true; else sleep 0.05; fi
}

# checks_units_parallel CAP SLOTS: run the units, at most CAP at a time, each in
# a runner (a subshell owning no guard of the parent) that leaves its result in
# CU_DIR; with SLOTS copies each takes a free one (only its own when it names
# one). bash 3.2 cannot wait for any one job: a runner leaves a marker once its
# copy and place are free and wakes the launcher, which starts the next unit then.
checks_units_parallel() {
  local cap=$1 slots=$2 i k r pin slot pid pids=() active=() keep copy_run=() run_copy=() lim
  for i in "${CU_ORDER[@]}"; do
    checks_stopping && break
    pin=${CU_PIN[i]}
    # The shared units come first (CU_ORDER); an alone unit starts only when no unit
    # runs, so it never waits for a running unit while a free place stands empty.
    lim=$cap
    [ "${CU_ALONE[i]}" != true ] || lim=1
    while :; do
      checks_stopping && break 2
      # The runners whose copy and place are free. One that died before it gave its
      # slot and gate place back (killed outright) has them given back here.
      keep=()
      for r in ${active[@]+"${active[@]}"}; do
        if [ ! -e "$CU_DIR/$r.free" ]; then
          if kill -0 "${pids[r]}" 2> /dev/null; then
            keep+=("$r")
            continue
          fi
          if [ ! -s "$CU_DIR/$r.res" ]; then
            checks_gate_forget "${CU_NAME[r]}"
            # A runner that ended on a refused process start: nothing new starts (R351).
            ! checks_fork_refused "$CU_DIR/$r.err" || checks_fork_note "$r"
          fi
        fi
        [ -z "${run_copy[r]:-}" ] || copy_run[${run_copy[r]}]=
      done
      active=(${keep[@]+"${keep[@]}"})
      slot=""
      if [ ${#active[@]} -lt "$lim" ]; then
        [ "$slots" -gt 0 ] || break
        for ((k = 0; k < slots; k++)); do
          [ -z "$pin" ] || [ "$k" -eq "$pin" ] || continue
          if [ -z "${copy_run[k]:-}" ]; then
            slot=$k
            break
          fi
        done
        [ -z "$slot" ] || break
      fi
      checks_wake_wait
    done
    (
      # The runner holds no end of the wake FIFO (checks_wake opens it), so the unit's
      # command never inherits it. The unit's own diagnostics go to its log, never to
      # the proof's output: a runner that outlives its slot (killed, its children still
      # running) prints nowhere.
      [ -z "$CU_WAKE" ] || exec 8>&-
      exec 2> "$CU_DIR/$i.err"
      vbw_guard_reset
      # shellcheck disable=SC2034 # read by slots.sh
      SLOTS_SUB=1
      CU_RUNNER=1
      res=$(checks_unit_run "$i" "$slot") || res=
      if [ -z "$res" ]; then
        # The unit's run ended without a result (killed or crashed): its places are given back now.
        checks_gate_forget "${CU_NAME[i]}"
        checks_unit_free "$i"
        # A refused process start (R351) leaves no result: the run ends on it.
        if checks_fork_refused "$CU_DIR/$i.err"; then checks_fork_note "$i"; exit 0; fi
        # A run told to stop leaves no result for a unit it ended.
        ! checks_stopping || exit 0
        res=$(checks_lost "${CU_NAME[i]}")
      fi
      printf '%s\n' "$res" > "$CU_DIR/$i.tmp" && mv -f "$CU_DIR/$i.tmp" "$CU_DIR/$i.res"
    ) &
    pids[i]=$!
    active+=("$i")
    if [ -n "$slot" ]; then
      copy_run[slot]=$i
      run_copy[i]=$slot
    fi
    # An alone unit is at the gate before the next one starts, so a shared
    # unit launched after it never runs first (it wakes the launcher there).
    if [ "${CU_ALONE[i]}" = true ]; then
      while ! checks_stopping && kill -0 "${pids[i]}" 2> /dev/null && [ ! -e "$VBW_RUNTIME/gate/reg.$$.${CU_NAME[i]}" ] \
        && [ ! -e "$VBW_RUNTIME/gate/want.$$.${CU_NAME[i]}" ]; do
        checks_wake_wait
      done
    fi
  done
  # Job notices (Killed, not a child) are the shell's own: silenced here.
  for pid in "${pids[@]}"; do { wait "$pid" || true; } 2> /dev/null; done
  # A runner killed outright left no result: the unit is skipped, its places given back.
  for ((i = 0; i < CU_COUNT; i++)); do
    [ -s "$CU_DIR/$i.res" ] && continue
    checks_gate_forget "${CU_NAME[i]}"
    [ -e "$CU_DIR/$i.fork" ] || ! checks_fork_refused "$CU_DIR/$i.err" || checks_fork_note "$i"
    if [ -e "$CU_DIR/$i.fork" ]; then
      # In a run that cannot be stopped the unit fails with the cause; otherwise it has no result.
      [ -n "${CHECKS_STOPPABLE:-}" ] || checks_fork_failed > "$CU_DIR/$i.res"
    else
      checks_stopping || checks_lost "${CU_NAME[i]}" > "$CU_DIR/$i.res"
    fi
  done
}

# checks_doubt: once a run's units are done, before their results are merged: each copy they
# ran in is asked once whether a file there was changed unseen and read (reads_doubt); if so
# its units' read lists may lack what the writer read, so they have none and run again. The
# copies are asked side by side: each walks its large ignored folders, and a stop waits for it.
checks_doubt() {
  local i k copies=() in=() pids=() doubt=' ' t0=''
  # PROOFTIME_FILE is set only by prooftime_begin, which loads prooftime.sh: empty, no clock is called.
  [ -z "${PROOFTIME_FILE:-}" ] || t0=$(prooftime_clock)
  for ((i = 0; i < CU_COUNT; i++)); do
    in[i]=
    [ -s "$CU_DIR/$i.copy" ] && [ -s "$CU_DIR/$i.res" ] || continue
    IFS= read -r k < "$CU_DIR/$i.copy" || vbw_die "cannot read $CU_DIR/$i.copy"
    in[i]=$k
    copies[k]=$k
  done
  for k in ${copies[@]+"${copies[@]}"}; do
    # shellcheck source=reads.sh
    . "$VBW_LIB/reads.sh"
    (! reads_doubt "${PROOF_COPIES[k]}" "${PROOF_COPIES[k]%/*}/reads") &
    pids[k]=$!
  done
  # An answer that failed is a doubt too.
  for k in ${copies[@]+"${copies[@]}"}; do
    wait "${pids[k]}" || doubt="$doubt$k "
  done
  for ((i = 0; i < CU_COUNT; i++)); do
    case "$doubt" in
      *" ${in[i]:-none} "*)
        jq -c 'if has("reads") then .reads = null else . end' "$CU_DIR/$i.res" > "$CU_DIR/$i.tmp" && mv -f "$CU_DIR/$i.tmp" "$CU_DIR/$i.res" \
          || vbw_die "cannot write in $CU_DIR" ;;
    esac
  done
  [ -z "$t0" ] || prooftime_span tracking "$t0"
}

# checks_run_units UNITS: {name: result} for the units (a JSON array), at most
# check_jobs at a time and never more than there are slot copies; every shared
# unit starts first, and the alone units after the last of them, one at a time
# (a unit of another command at the gate still makes them wait). A unit that names its slot copy
# (.slot, an index into PROOF_COPIES) runs only in it, when that copy is free
# (vbw mutate --run: each break is in its own copy). Results are in the units' order.
checks_run_units() {
  local jobs slots cap i slot res CU_DIR CU_WAKE='' CU_RUNNER='' CU_COUNT=0
  local CU_NAME=() CU_OUT=() CU_TIMEOUT=() CU_EXIT=() CU_OUTPUT=() CU_ALONE=() CU_PIN=() CU_IN=() CU_JUDGED=() CU_AT=() CU_ARGC=() CU_ARGV=() CU_ORDER=()
  checks_units_load "$1"
  [ "$CU_COUNT" -gt 0 ] || { printf '{}\n'; return 0; }
  # The launch order: every shared unit first, then the alone ones, each in the given order.
  for ((i = 0; i < CU_COUNT; i++)); do [ "${CU_ALONE[i]}" = true ] || CU_ORDER+=("$i"); done
  for ((i = 0; i < CU_COUNT; i++)); do [ "${CU_ALONE[i]}" != true ] || CU_ORDER+=("$i"); done
  jobs=$(vbw_check_jobs) || jobs=1
  # A unit only ever waits for other runs: never more runners than the machine limit.
  [ "$SLOTS_STATE" != on ] || [ "$jobs" -le "$SLOTS_LIMIT" ] || jobs=$SLOTS_LIMIT
  [ "$SLOTS_STATE" != on ] || slots_traps
  CHECKS_LIMIT=$jobs
  checks_timer
  slots=0
  [ -z "${PROOF_COPIES+x}" ] || slots=${#PROOF_COPIES[@]}
  cap=$jobs
  [ "$slots" -eq 0 ] || [ "$slots" -ge "$cap" ] || cap=$slots
  # Each unit's share of the cores: the cores over the units side by side, at least 1
  # (T172); an unreadable core count tells the tools nothing.
  local CHECKS_CORES='' CHECKS_SHARE=''
  if CHECKS_CORES=$(vbw_cores); then
    CHECKS_SHARE=$((CHECKS_CORES / cap))
    [ "$CHECKS_SHARE" -ge 1 ] || CHECKS_SHARE=1
  else
    CHECKS_CORES=''
  fi
  CU_DIR=$(mktemp -d "$CHECK_OUT/units.XXXXXX") || vbw_die "cannot create a directory in $CHECK_OUT"
  if [ "$cap" -le 1 ] || [ "$CU_COUNT" -le 1 ]; then
    slot=""
    [ "$slots" -eq 0 ] || slot=0
    for i in "${CU_ORDER[@]}"; do
      checks_stopping && break
      # The unit's own diagnostics go to its log as in a runner; the wait lines still reach
      # the terminal (fd 7, SLOTS_WAIT_FD) and a refused process start is told from the log.
      # shellcheck disable=SC2034 # read by vbw_wait_say
      res=$({ SLOTS_WAIT_FD=7; checks_unit_run "$i" "${CU_PIN[i]:-$slot}"; } 7>&2 2> "$CU_DIR/$i.err") || res=
      if [ -z "$res" ] && checks_fork_refused "$CU_DIR/$i.err"; then
        checks_gate_forget "${CU_NAME[i]}"
        checks_fork_note "$i"
        if [ -n "${CHECKS_STOPPABLE:-}" ]; then break; fi
        checks_fork_failed > "$CU_DIR/$i.res"
        continue
      fi
      [ ! -s "$CU_DIR/$i.err" ] || cat "$CU_DIR/$i.err" >&2 || true
      if [ -z "$res" ]; then
        checks_gate_forget "${CU_NAME[i]}"
        # A run told to stop leaves no result for a unit it ended.
        checks_stopping && break
        res=$(checks_lost "${CU_NAME[i]}")
      fi
      printf '%s\n' "$res" > "$CU_DIR/$i.res"
    done
  elif mkfifo "$CU_DIR/wake" 2> /dev/null && { : 8<> "$CU_DIR/wake"; } 2> /dev/null; then
    # The wake FIFO is file descriptor 8 while the units run; the caller's own 8 comes back after.
    CU_WAKE=1
    checks_units_parallel "$cap" "$slots" 8<> "$CU_DIR/wake"
  else
    checks_units_parallel "$cap" "$slots"
  fi
  checks_doubt
  # One jq pass over every result, in the units' order. A run told to stop (R325) gives the
  # units that finished, never one it stopped (its group's file has a .stopped beside it)
  # and never one that did not start.
  local names=() files=()
  for ((i = 0; i < CU_COUNT; i++)); do
    [ -s "$CU_DIR/$i.res" ] || continue
    if checks_stopping && [ -e "$CU_DIR/$i.pg.stopped" ]; then continue; fi
    names+=("${CU_NAME[i]}")
    files+=("$CU_DIR/$i.res")
  done
  if [ ${#files[@]} -eq 0 ]; then
    printf '{}\n'
  else
    printf '%s\0' "${files[@]}" | xargs -0 cat \
      | jq -sc --rawfile n <(printf '%s\0' "${names[@]}") '($n | split("\u0000")) as $n | . as $r
        | reduce range(0; $r | length) as $k ({}; . + {($n[$k]): $r[$k]})'
  fi
  # A run told to stop leaves the folder to checks_stop_run, which reads the groups' files
  # there until what a check left running has ended; it goes with CHECK_OUT.
  checks_stopping || rm -rf "$CU_DIR"
}

# checks_plan RECORD [ID...]: the plan of the given checks (all when none are
# given) in CHECKS_PLAN: {unknown, ids, units, waiting}; dies on an unknown id
# before anything runs. The units of all of them come from one jq pass over the record.
checks_plan() {
  local record="$1" unknown all=false
  shift
  [ $# -gt 0 ] || all=true
  # A check a fix added waits for the user's approval: it is reported, never run.
  CHECKS_PLAN=$(printf '%s' "$record" | jq -c --argjson all "$all" --rawfile given <(printf '%s\0' "$@") --rawfile held <(printf '%s\n' "${CHECK_HELD:-}") --slurpfile jd <(printf '%s' "${CHECK_JUDGED:-}") '
    .checks as $c
    | (if $all then [$c[].id] else $given | split("\u0000")[:-1] end) as $ids
    | ($held | split("\n") | map(select(length > 0))) as $h
    | {unknown: ([$ids[] | select(. as $i | any($c[]; .id == $i) | not)] | first),
       ids: $ids,
       units: [$ids[] as $i | select(any($h[]; . == $i) | not) | $c[] | select(.id == $i)
         | {name: .id, out: "\(.id).out", argv: .run, timeout: (.timeout // 300), exit: (.exit // 0),
            output: (.output // ""), alone: (.alone // false), judged: (($jd[0][.id] // {}) | map_values(.blob))}],
       waiting: ([$ids[] | select(. as $i | any($h[]; . == $i))
         | {key: ., value: {status: "waiting", exit: null, seconds: 0, tail: "not run: a check a fix added waits for the user'"'"'s approval"}}]
         | from_entries)}')
  unknown=$(printf '%s' "$CHECKS_PLAN" | jq -r '.unknown // empty')
  [ -z "$unknown" ] || vbw_die "unknown check $unknown"
  # shellcheck disable=SC2046 # one word per running check
  checks_say_waiting "$record" $(printf '%s' "$CHECKS_PLAN" | jq -r '.units[].name')
}

# checks_plan_results RESULTS: the checks' results out of RESULTS ({name: result}, one
# pool's), in the checks' own order of CHECKS_PLAN, the waiting ones among them.
checks_plan_results() {
  printf '%s' "$1" | jq -c --slurpfile p <(printf '%s' "$CHECKS_PLAN") '. + $p[0].waiting | . as $m | reduce $p[0].ids[] as $i ({}; if $m[$i] == null then . else . + {($i): $m[$i]} end)'
}

# checks_run_all RECORD [ID...]: {C1: result, ...} for the given checks (all
# when none are given); dies on an unknown id before running anything.
checks_run_all() {
  local res CHECKS_PLAN=''
  checks_plan "$@"
  res=$(checks_run_units "$(printf '%s' "$CHECKS_PLAN" | jq -c '.units')")
  checks_plan_results "$res"
}

# checks_run_all_stoppable VAR RECORD [ID...]: checks_run_all's results into VAR, the run
# in the background (checks_capture), so the command's own shell answers TERM, INT and
# HUP while it waits (R334). The caller sets CHECKS_STOP_HOOK and CHECKS_STOP_WHAT.
checks_run_all_stoppable() {
  local ras_var=$1 ras_res CHECKS_PLAN=''
  shift
  checks_plan "$@"
  checks_capture ras_res checks_run_units "$(printf '%s' "$CHECKS_PLAN" | jq -c '.units')"
  printf -v "$ras_var" '%s' "$(checks_plan_results "$ras_res")"
}

# checks_must_pass RECORD WHAT CHECK...: run the checks now and die with
# "WHAT: <the failing checks>" unless every one passes. No checks: nothing runs.
checks_must_pass() {
  local record="$1" what="$2" results
  shift 2
  [ $# -gt 0 ] || return 0
  cd "$VBW_ROOT" || vbw_die "cannot enter $VBW_ROOT"
  checks_begin "$record"
  results=$(checks_run_all "$record" "$@")
  checks_end
  printf '%s' "$results" | jq -e 'all(.[]; .status == "pass")' > /dev/null \
    || vbw_die "$what: $(printf '%s' "$results" | jq -r '[to_entries[] | select(.value.status != "pass") | "\(.key) \(.value.status)"] | join(", ")')"
}
