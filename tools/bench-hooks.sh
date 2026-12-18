#!/usr/bin/env bash
# Hook cost budget (build plan M3, K20): the PreToolUse guard runs before
# every tool call. Runs the hooks.json command the way Claude Code does (sh -c,
# JSON on stdin, CLAUDE_PLUGIN_ROOT and CLAUDE_PROJECT_DIR set) and measures the
# CPU time (user + system) of the whole process tree per call, averaged over
# RUNS calls. VBW's own cost is the hook's CPU time minus that of the same
# `sh -c jq` with an empty program: shell and jq startup are the platform's
# (about 8 ms of CPU on an idle Mac), paid by any hook, and not ours to remove.
# The budget (R151): VBW's own CPU per call is at most VBW_HOOK_BUDGET_MS (default 25),
# judged for each guard alone, however it compares with the startup.
# - CPU time, not wall-clock time: waiting for a busy machine is not the hook's
#   work.
# - A machine too busy to measure: when that startup alone (measured first) is above
#   the hook limit, the bench prints one line saying so, judges nothing and exits 0.
# - A case over its budget is measured once more before it is judged, and a line
#   says so with the first measure (D517): a machine busy for one measure is not a
#   slow hook, and a slow hook is slow twice.
# A real regression still shows: an added subprocess costs several ms, and the 20 KB
# heredoc case catches work that grows faster than the input.
# Every input is measured on the small record, on a record of more than 2 MB
# (R149: a long-lived project's record) and on the records of N checks below,
# all with the same build lease.
# The status line is measured on both records too: its CPU per call is at most
# VBW_STATUSLINE_BUDGET_MS (default 60), startup included.
# Three more projects (R150) hold records of 51, 500 and 2,000 checks (the last over
# 2 MB), each written once by the kernel, so each is schema 4 with the protected
# field. The small record is format 4 too. Every guard input takes the path a real
# project takes, and the lines 'guard (NAME, N checks)' share one budget: a guard's
# cost does not climb with the number of checks.
# The hand-back (R184) is measured on a line of its own, 'status line (VBW off)':
# the statusLine setting `vbw statusline on` writes, run as Claude Code runs it
# (sh -c, in a project whose .claude/settings.json turns the plugin off, the status
# line JSON on stdin), with the bench's plugin in a Claude config folder of the
# bench's own and a small earlier status line saved first. VBW's own cost is the
# whole call minus the same earlier status line run on its own by the same shells
# (what the user would pay without VBW), judged against VBW_HANDBACK_BUDGET_MS
# (default 10); the bench fails if the earlier status line's marker did not show.
# Outside a VBW project (R224) the same hand-back is measured as 'status line (no project)':
# a git folder with no .vbw at or above it (its own folder, apart from the bench's
# project), the same setting and earlier status line, the same cost rule and budget,
# and the bench fails when the earlier status line did not show.
# A session that loaded the plugin (R185) is measured on 'status line (loaded copy)':
# the bench's plugin's SessionStart hook starts a session the way claude --plugin-dir
# does (the plugin data folder of a vbw@inline copy), a stand-in installed release
# sits in the same config folder, and the setting runs as above. It is judged against
# the same limit, and the bench fails if the loaded copy did not render.
# Reference workload (R222, #716): before any record is built or case judged, the bench
# measures one fixed workload (a jq call of the guard's shape over a program and a document written by the bench, run through sh -c as the
# hooks are, RUNS calls) on this machine in this run, and prints once
# 'reference: <X> ms CPU per call; nominal <N> ms (...); ratio <R>', R = measured / nominal.
# The reference is measured beside each case (R275): every case is measured together with the
# reference, the two interleaved call by call, and is judged against the ratio of its own
# moment, so a runner busy for a while never fails the case that ran then, and a case slow
# while its own reference is nominal still fails. After its verdict line a case prints
# 'LABEL: reference beside it <X> ms CPU per call; ratio <R>; scaled budget <B> ms'. A case
# over its budget is measured again, the case and the reference beside it both anew, and the
# second pair judges it. The header line above is the machine's state at the start, printed once.
# VBW_BENCH_TIMES=FILE (tests) injects measures: lines 'LABEL<TAB>BASELINE_MS<TAB>TOTAL_MS'
# consumed in order for each label (startup, reference, a case's label, 'reference beside
# LABEL'), the last one repeating.
# NOMINAL_MS is the workload's cost on the nominal Mac (an M1 Max), so it sits at a ratio of
# about 1; GitHub's macOS runner is read from the shard 1 log and recorded beside it. It is
# a debt: measure it again whenever the workload or the nominal machines change.
# At a ratio of 1 or less every case is judged against its absolute budget, as above (the
# budgets are the documented meaning on a nominal machine). Above 1, a case over its
# budget but within budget x ratio prints its line on stdout marked ': slow (ratio R,
# scaled budget S ms)' and the status is unchanged; over budget x ratio it is ': OVER' on
# stderr and status 1, so a uniformly slow runner reports slow and a real regression of
# one case still fails. The measure-again rule judges the second measure the same way.
# VBW_BENCH_REFERENCE_MS stands in for the measured reference (tests), as
# VBW_HOOK_BUDGET_MS does for a limit. CI sets neither: tools/test.sh --shard runs the
# bench in shard 1 of each matrix entry, so the reference line shows there.
# The reference's program and document (R231) are written by the bench itself at the start
# of the run, from its own fixed text: VBW_BENCH_REFERENCE=program prints the program and
# VBW_BENCH_REFERENCE=document the document, each to standard output, and the bench writes
# nothing and exits 0 (R357); VBW_BENCH_REFERENCE_FILES=DIR is refused (exit 2).
# Where the bench writes (R357): only under .vbw/runtime/scratch/bench-hooks/ of the folder it
# runs in, every write a plain path (an agent of a build or fix run runs the bench, and the Bash
# guard refuses a write whose path it cannot place: one through a variable, a mktemp, a cd to a
# variable). One bench runs per project: the folder is taken with mkdir and holds pid, the
# bench's process id; a second bench waits for a live holder and takes over a folder whose bench
# is gone. The folder is removed when the bench ends, fails or is stopped (INT, TERM, HUP).
# VBW_BENCH_RUNS and VBW_BENCH_PLUGIN_ROOT override the runs and the plugin (tests).
# VBW_BENCH_ONLY (tests) runs only the cases asked for, and builds only the records
# they need, so a test that asserts on one line does not pay for the whole bench.
# A selector is the start of a printed label, matched against the label and its
# colon: 'guard (git' names every git case, 'status line:' only the plain status
# line. Several selectors are joined with '|' (the labels hold commas). Unset or
# empty, every case runs: the release run is the full bench. A selector that names
# no case exits 2 and lists the cases, so a typo never passes as an empty run. Each
# case that runs is judged exactly as in the full bench.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUDGET_MS="${VBW_HOOK_BUDGET_MS:-25}"
STATUS_MS="${VBW_STATUSLINE_BUDGET_MS:-60}"
HANDBACK_MS="${VBW_HANDBACK_BUDGET_MS:-10}"
RUNS="${VBW_BENCH_RUNS:-100}"
PLUGIN="${VBW_BENCH_PLUGIN_ROOT:-$ROOT/plugin}"
GUARD_INPUTS="git npm big interp script strings folders read answer tools script300 script500"
# script300 and script500 (R368): a shell script of about 300 KB and about 500 KB run by name, each just under the 512 KB size limit and
# shaped like tools/l3-suite.sh (a double-quoted string with a command substitution that holds quotes and ends a line with a backslash,
# which the guard once read in cubic time, M72). Each costs seconds of CPU, so each runs once, in the base project, over a few runs, and
# has a budget of its own in step with its size: BUDGET_MS times 0.36 for each KB (9 ms a KB at 25 ms).
SIZES="51 500 2000"
# The reference workload's nominal cost (R222): CPU ms per call of the workload in the
# reference block below, on the two nominal machines, measured NOMINAL_WHEN. This is a
# debt: measure it again whenever the workload or the nominal machines change.
# December 2026. The workload is one jq call of the guard's shape (--rawfile glance, --arg root,
# --arg dir, --arg open, -f PROGRAM - DOCUMENT END) over a program of 57508 bytes (185
# definitions, each after a one-line comment, as the guard is commented) and a document of 86107 bytes, both written by this script; its cost is the
# call's CPU minus the sh -c jq startup beside it, as a guard case's own cost is (R233). The
# program calls four of every five of its definitions, as the guard calls all of its own (R243:
# jq drops an uncalled definition before code generation). M1 Max Mac: 28.9 to 29.9 ms over
# five runs of this script on 2026-12-09 at a load of 6 to 8, and 29.3 to 30.6 ms over five more
# that day; 28.5 to 28.8 ms over five runs of this program on 2026-12-16 at a load of 4 to 5 (the comment
# lines add bytes, not cost: 28.9 ms stays the pin). GitHub's macOS runner: 61.6 ms at the start of the bench shard 1 log of pull request
# #765 (2026-12-09), a busy start, and 38.1 to 60.6 ms beside the cases, too noisy to pin; each
# guard case there kept the proportion to the reference it had in 2.1.36 (git 0.78). ubuntu-latest
# 33.7 ms, the largest of three runs (jq 1.7.1, ubuntu:24.04 in the container of tools/test-linux.sh
# on the Mac, 2026-12-09). Ubuntu 26.04 33.1 ms, the largest of three runs (jq 1.8.1, the same
# container with ubuntu:26.04, 2026-12-09). The pin is the nominal Mac's figure, 28.9 ms, the low end of
# its range and the figure 2.1.36 shipped with: a pin
# above the nominal Mac's own measure judges every slower machine more strictly than the nominal
# one (pinned at the Linux 33.7 ms, pull request #765 failed GitHub's macOS runner on 26 guard
# cases), so a figure from another machine is recorded here and never pinned.
NOMINAL_MS=28.9
NOMINAL_WHEN="December 2026"

# reference_program, reference_document (R231, R357): the reference program and document, printed
# from the bench's own text. The program (about 57 KB, the size of the shipped Bash guard and the programs.jq it includes, built
# of fixed helper definitions and a body that reads $glance, $root, $dir, $open and its
# inputs the way a guard does) and the document (a fixed object of about 60 KB). The
# content is deterministic and read from no shipped file and no project file. Four of every
# five definitions are called: the guard calls every one of its own, and jq drops a
# definition nothing calls before it generates code, so a reference that called one in four
# compiled for a third of the guard's time (5.9 against 13 ms on the Mac; 5.2 against 15.9
# to 20.4 on GitHub's Linux runners, bench-steps.yml run 41317320402, the compile split).
# The guard's compile, spread over the definitions it needs (no one construct, include or
# builtin carries it), is what the quotient normalises, so the reference compiles as much (R243).
reference_program() {
  awk 'BEGIN {
    for (i = 1; i <= 185; i++)
      printf "# helper %d: reads what it is given\ndef h%d($v; $w): if ($v | type) == \"object\" then ($v | keys | map(select(startswith(\"k%d\") or test(\"^c[0-9]+$\"))) | length) + $w elif ($v | type) == \"array\" then ($v | map(tostring | length) | add // 0) + %d else ($v | tostring | ascii_downcase | length) end;\n", i, i, i % 7, i
    print "($glance | fromjson) as $g"
    print "| ([inputs] | .[-2:]) as $in"
    print "| $in[0] as $doc"
    print "| ($in[1] // {}) as $end"
    print "| ($doc.checks // []) as $checks"
    print "| [$checks[] | select((.run | join(\" \") | test(\"^sh \")) and (.files | length) > 0)] as $kept"
    print "| (($root | length) + ($dir | length) + ($open | tonumber)) as $n"
    printf "| [$doc"
    for (i = 1; i <= 185; i++) if (i % 5 != 0) printf ", h%d($doc; $n)", i
    print "] as $parts"
    print "| {schema: ($g.schema // 0), kept: ($kept | length), end: ($end | length), parts: ($parts | map(numbers) | add)}"
  }'
}
reference_document() {
  jq -n -c '{schema: 4, protected: ["tests/old.sh"],
    checks: [range(0; 330) | {id: "C\(.)", req: "R\(. % 40)", run: ["sh", "tests/old.sh"], files: ["tests/old.sh", "src/old/\(.).txt"], note: ("check text " * 8)}],
    decisions: [range(0; 60) | {id: "D\(.)", text: ("Old decision \(.) " + ("~" * 300)), at: "2026-01-01T00:00:00Z"}]}'
}
# The printed forms write nothing (R357); a folder for the files is refused, since an agent's
# guard cannot place a path given in a variable.
if [ -n "${VBW_BENCH_REFERENCE_FILES:-}" ]; then
  printf 'bench-hooks: VBW_BENCH_REFERENCE_FILES is refused: the bench writes only under .vbw/runtime/scratch/; print the reference with VBW_BENCH_REFERENCE=program or VBW_BENCH_REFERENCE=document and redirect it to a plain path\n' >&2
  exit 2
fi
case "${VBW_BENCH_REFERENCE:-}" in
  '') ;;
  program) reference_program; exit 0 ;;
  document) reference_document; exit 0 ;;
  *)
    printf 'bench-hooks: VBW_BENCH_REFERENCE is program or document, not: %s\n' "$VBW_BENCH_REFERENCE" >&2
    exit 2 ;;
esac

# bigscript INPUT: whether INPUT is one of the two big-script inputs, measured in the base project only.
bigscript() { case "$1" in script300 | script500) return 0 ;; esac; return 1; }

# case_labels: the label of every case, in the order the bench runs them.
case_labels() {
  local input n
  for input in $GUARD_INPUTS; do printf 'guard (%s)\n' "$input"; done
  for input in $GUARD_INPUTS; do bigscript "$input" || printf 'guard (%s, large record)\n' "$input"; done
  printf '%s\n' 'guard (tools, main session)'
  printf '%s\n' 'guard (cross-project)'
  printf '%s\n' 'guard (loop)' 'guard (loop, large record)'
  for n in $SIZES; do
    for input in $GUARD_INPUTS; do bigscript "$input" || printf 'guard (%s, %s checks)\n' "$input" "$n"; done
  done
  printf '%s\n' 'status line' 'status line (large record)' 'status line (step running)' 'status line (VBW off)' 'status line (no project)' 'status line (loaded copy)'
}

# ONLY is the selector; SELECTED is "|" and every asked-for label followed by "|".
ONLY="${VBW_BENCH_ONLY:-}"
SELECTED="|"
if [ -n "$ONLY" ]; then
  refused=0 chosen=0 rest="$ONLY|"
  while [ -n "$rest" ]; do
    sel="${rest%%|*}"
    rest="${rest#*|}"
    hit=0
    if [ -n "$sel" ]; then
      while IFS= read -r label; do
        if [[ "$label:" == "$sel"* ]]; then
          hit=1
          case "$SELECTED" in
            *"|$label|"*) ;;
            *)
              SELECTED="$SELECTED$label|"
              chosen=$((chosen + 1)) ;;
          esac
        fi
      done < <(case_labels)
    fi
    if [ "$hit" -eq 0 ]; then
      printf "bench-hooks: VBW_BENCH_ONLY names no case: '%s'\n" "$sel" >&2
      refused=1
    fi
  done
  if [ "$refused" -eq 1 ]; then
    printf "the cases (a selector is the start of one of these labels; end it with ':' to name only that case; join several with '|'):\n" >&2
    case_labels | sed -e 's/^/  /' -e 's/$/:/' >&2
    exit 2
  fi
  printf 'bench-hooks: VBW_BENCH_ONLY runs %s of %s cases\n' "$chosen" "$(case_labels | wc -l | tr -d ' ')"
fi

# selected LABEL: whether the case was asked for (every case, without a selector).
selected() {
  if [ -z "$ONLY" ]; then return 0; fi
  case "$SELECTED" in *"|$1|"*) return 0 ;; esac
  return 1
}

# wanted TEXT: whether an asked-for label holds TEXT (every case, without a
# selector); the records a case needs are built only when one is asked for.
wanted() {
  if [ -z "$ONLY" ]; then return 0; fi
  case "$SELECTED" in *"$1"*) return 0 ;; esac
  return 1
}

# The work folder (R357): .vbw/runtime/scratch/bench-hooks/ of the folder the bench runs in.
# Every write below names it as a plain path, relative to that folder, because the Bash guard
# of a build or fix run refuses a write whose path it cannot place; $work (absolute) is for
# reads and arguments only. One bench runs per project: the folder is taken with mkdir and
# holds pid, the bench's process id. A live holder is waited for and named; a folder whose
# bench is gone is taken over. A bench that ends, fails or is stopped (INT, TERM, HUP) removes
# the folder through the EXIT trap.
work="$PWD/.vbw/runtime/scratch/bench-hooks"
mkdir -p .vbw/runtime/scratch
held=0
gone=0
until mkdir .vbw/runtime/scratch/bench-hooks 2> /dev/null; do
  holder=
  read -r holder 2> /dev/null < .vbw/runtime/scratch/bench-hooks/pid || true
  if [ -n "$holder" ] && kill -0 "$holder" 2> /dev/null; then
    gone=0
    if [ "$held" -eq 0 ]; then
      printf 'bench-hooks: waiting for the bench of process %s in this project (%s)\n' "$holder" "$work" >&2
      held=1
    fi
    sleep 1
  else
    # No live holder: a folder just made has no pid yet (a few polls), one whose bench is gone has a dead pid.
    gone=$((gone + 1))
    if [ -n "$holder" ] || [ "$gone" -gt 5 ]; then
      rm -rf .vbw/runtime/scratch/bench-hooks
      gone=0
    else
      sleep 0.2
    fi
  fi
done
printf '%s\n' "$$" > .vbw/runtime/scratch/bench-hooks/pid
# cleanup (the EXIT trap): the measuring loops run in subshells that a signal sent to the bench
# does not reach, so the bench raises a stop flag in its folder, which each loop reads (cpu_means),
# and removes the folder again until it is gone.
cleanup() {
  local i
  : 2> /dev/null > .vbw/runtime/scratch/bench-hooks/stop || true
  for ((i = 0; i < 100; i++)); do
    if rm -rf .vbw/runtime/scratch/bench-hooks 2> /dev/null; then return 0; fi
    sleep 0.1
  done
  return 0
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
# A step that fails under set -e says where, instead of ending the bench silently.
trap 'echo "bench-hooks: stopped at line $LINENO (status $?)" >&2' ERR
hooks_json="$PLUGIN/hooks/hooks.json"
export CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$work"

mkdir .vbw/runtime/scratch/bench-hooks/reference
reference_program > .vbw/runtime/scratch/bench-hooks/reference/reference.jq
reference_document > .vbw/runtime/scratch/bench-hooks/reference/reference.json
printf '{"schema": 4}' > ".vbw/runtime/scratch/bench-hooks/glance.json"
printf '{}' > ".vbw/runtime/scratch/bench-hooks/end.json"

# cpu_means N: the mean CPU time in ms of RUNS runs of each of N `sh -c` commands, read from
# the arguments after N as INPUT COMMAND pairs, alternating call by call so all see the same
# machine. The children's user and system time comes from bash's `times` (millisecond
# resolution), written to a file to stay in this shell. Prints the N means on one line.
cpu_means() {
  local n="$1" i c k log="$work/times.log"
  shift
  : > .vbw/runtime/scratch/bench-hooks/times.log
  for ((i = 0; i < RUNS; i++)); do
    # The bench was stopped (cleanup): this loop runs in a subshell the signal did not reach.
    [ ! -e .vbw/runtime/scratch/bench-hooks/stop ] || exit 0
    k=1
    while [ "$k" -le "$#" ]; do
      c="${*:$((k + 1)):1}"
      times >> .vbw/runtime/scratch/bench-hooks/times.log
      sh -c "$c" < "${*:$k:1}" > /dev/null 2>&1 || true
      times >> .vbw/runtime/scratch/bench-hooks/times.log
      k=$((k + 2))
    done
  done
  # Each `times` prints the shell's line, then the children's cumulative line.
  awk -v runs="$RUNS" -v n="$n" '
    function sec(s) { sub(/s$/, "", s); split(s, p, "m"); return p[1] * 60 + p[2] }
    NR % 2 == 0 { t[++m] = sec($1) + sec($2) }
    END { for (k = 1; k + 1 <= m; k += 2) sum[int((k - 1) / 2) % n] += t[k + 1] - t[k]
          line = ""
          for (k = 0; k < n; k++) line = line (k ? " " : "") sprintf("%.1f", sum[k] * 1000 / runs)
          print line }' "$log"
}

# injected LABEL: the injected measure for LABEL (tests, VBW_BENCH_TIMES): the file's lines
# 'LABEL<TAB>BASELINE_MS<TAB>TOTAL_MS' for the label are consumed in order, the last one
# repeating. Prints 'BASELINE TOTAL'; fails when nothing is injected for the label.
injected() {
  local used n
  [ -n "${VBW_BENCH_TIMES:-}" ] || return 1
  n=$(awk -F'\t' -v l="$1" '$1 == l { c++ } END { print c + 0 }' "$VBW_BENCH_TIMES")
  [ "$n" -gt 0 ] || return 1
  printf '%s\n' "$1" >> .vbw/runtime/scratch/bench-hooks/times.used
  used=$(grep -cxF -- "$1" "$work/times.used")
  [ "$used" -le "$n" ] || used="$n"
  awk -F'\t' -v l="$1" -v u="$used" '$1 == l && ++c == u { print $2, $3 }' "$VBW_BENCH_TIMES"
}

# cpu_pair INPUT BASELINE HOOK [LABEL]: the mean CPU time in ms of RUNS runs of each
# `sh -c` command, "BASELINE HOOK", alternating call by call. With a LABEL the measure
# can be injected (VBW_BENCH_TIMES).
cpu_pair() {
  if [ -n "${4:-}" ] && injected "$4"; then return 0; fi
  cpu_means 2 "$1" "$2" "$1" "$3"
}

# beside LABEL INPUT BASELINE HOOK (R275): measure a case together with the reference workload
# beside it, the four commands interleaved call by call: the case's baseline and hook, then
# the reference's startup and the reference. Sets shell and total (the case's, as cpu_pair's
# two numbers), REFMS (the reference's CPU net of its startup), RATIO (REFMS over NOMINAL_MS)
# and SLOW (1 when the ratio is above 1): the case is judged against the machine of its own
# moment. VBW_BENCH_REFERENCE_MS stands in for REFMS (tests).
beside() {
  local rshell rtotal
  if injected "$1" > .vbw/runtime/scratch/bench-hooks/beside.case; then
    read -r shell total < "$work/beside.case"
    read -r rshell rtotal < <(injected "reference beside $1")
  else
    read -r shell total rshell rtotal < <(cpu_means 4 "$2" "$3" "$2" "$4" /dev/null "jq -n empty" /dev/null "$REF_CMD")
  fi
  REFMS=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$rtotal" "$rshell")
  [ -z "${VBW_BENCH_REFERENCE_MS:-}" ] || REFMS="$VBW_BENCH_REFERENCE_MS"
  RATIO=$(perl -e 'printf "%.2f", $ARGV[0] / $ARGV[1]' -- "$REFMS" "$NOMINAL_MS")
  SLOW=0
  if perl -e 'exit($ARGV[0] > 1 ? 0 : 1)' -- "$RATIO"; then SLOW=1; fi
}

# refline LABEL BUDGET: the line after a case's verdict, naming the reference beside it.
refline() {
  printf '%s: reference beside it %s ms CPU per call; ratio %s; scaled budget %s ms\n' "$1" "$REFMS" "$RATIO" "$(scaled "$2")"
}

# within COST BUDGET: whether a cost in ms is at or below a budget in ms.
within() { perl -e 'exit($ARGV[0] <= $ARGV[1] ? 0 : 1)' -- "$1" "$2"; }

# scaled BUDGET: the budget a case is judged against: the absolute budget at a ratio
# of 1 or less, budget x ratio (one decimal) above it.
scaled() {
  if [ "$SLOW" -eq 1 ]; then perl -e 'printf "%.1f", $ARGV[0] * $ARGV[1]' -- "$1" "$RATIO"; else printf '%s' "$1"; fi
}

# again LABEL FIRST BUDGET: the line printed before a case over its budget is
# measured once more (D517); FIRST is the first measure as the case's line words it.
# The budget it names is the one the case is judged against (scaled above a ratio of 1).
again() { printf '%s: measured again: the first measure gave %s, above the budget of %s ms\n' "$1" "$2" "$(scaled "$3")"; }

# over COST BUDGET: whether a cost is above the budget it is judged against.
over() { ! within "$1" "$(scaled "$2")"; }

# verdict LINE COST BUDGET: print the case's line. Within the absolute budget: the line.
# Above it, at a ratio above 1 and within budget x ratio: the line marked slow, on stdout,
# status unchanged. Otherwise the line with ': OVER' on stderr and status 1.
verdict() {
  if within "$2" "$3"; then
    printf '%s\n' "$1"
  elif [ "$SLOW" -eq 1 ] && within "$2" "$(scaled "$3")"; then
    printf '%s: slow (ratio %s, scaled budget %s ms)\n' "$1" "$RATIO" "$(scaled "$3")"
  else
    printf '%s: OVER\n' "$1" >&2
    status=1
  fi
}

# Measure the platform's sh and jq startup first, before the test records are
# built: above the hook limit, the machine is too busy to judge anything.
read -r startup _ < <(cpu_pair /dev/null "jq -n empty" "jq -n empty" startup)
if perl -e 'exit($ARGV[0] > $ARGV[1] ? 0 : 1)' -- "$startup" "$BUDGET_MS"; then
  printf 'machine too busy to measure: sh and jq startup takes %s ms CPU per call, above the %s ms hook limit; nothing judged\n' "$startup" "$BUDGET_MS"
  exit 0
fi

# The reference (R222): one fixed jq workload, run through sh -c as the hooks are, on
# this machine in this run, before any record is built or case judged: one jq call of the
# guard's shape (R231) over the bench's own program and document. Its cost is the call's
# CPU minus that of the sh -c jq startup beside it, as a guard case's own cost is (R233:
# the startup is a few ms on a Mac and under one on Linux, so a reference that kept it
# gave the guard 1.3 to 1.6 times the reference on Linux against 1.0 on macOS).
REF_CMD="jq -nc --rawfile glance \"$work/glance.json\" --arg root \"$work\" --arg dir \"$work\" --arg open 0 -f \"$work/reference/reference.jq\" - \"$work/reference/reference.json\" \"$work/end.json\""
read -r shell total < <(cpu_pair /dev/null "jq -n empty" "$REF_CMD" reference)
measured=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$shell")
[ -z "${VBW_BENCH_REFERENCE_MS:-}" ] || measured="$VBW_BENCH_REFERENCE_MS"
RATIO=$(perl -e 'printf "%.2f", $ARGV[0] / $ARGV[1]' -- "$measured" "$NOMINAL_MS")
SLOW=0
if perl -e 'exit($ARGV[0] > 1 ? 0 : 1)' -- "$RATIO"; then SLOW=1; fi
printf "reference: %s ms CPU per call; nominal %s ms (an M1 Max Mac and GitHub's macOS runner, %s); ratio %s\n" "$measured" "$NOMINAL_MS" "$NOMINAL_WHEN" "$RATIO"

git init -q .vbw/runtime/scratch/bench-hooks
mkdir .vbw/runtime/scratch/bench-hooks/.vbw
# A build lease on the record: the interp case is a build agent's command, which
# the guard reads in full. Calls without an agent_type are never held to it.
jq -nc --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{schema: 4, lease: {run: "build-1", kind: "build", session: "bench", started_at: $t, files: ["src/pay.py"]}, protected: [], checks: []}' > .vbw/runtime/scratch/bench-hooks/.vbw/record.json

# Representative calls (the heredoc marker is written \u003c\u003c, a jq escape, so the Bash guard reading this script does not take it for a heredoc of the script, R357): a compound command the guard must read in full (git, a
# heredoc, quotes, a substitution), one it can skip unread, and a file read, and a build agent's program command.
jq -nc --arg d "$work" '{tool_name: "Bash", cwd: $d, tool_input: {command:
  "git status && npm test -- --watch=false 2>&1 | tail -20; cat \u003c\u003cEOF > notes.md\nhello \"world\" $(date)\nEOF"}}' > ".vbw/runtime/scratch/bench-hooks/git.json"
jq -nc --arg d "$work" '{tool_name: "Bash", cwd: $d, tool_input: {command: "npm test -- --watch=false 2>&1 | tail -20"}}' > ".vbw/runtime/scratch/bench-hooks/npm.json"
big=$(awk 'BEGIN { for (i = 0; i < 400; i++) printf "line %d with \"quotes\" and $(cmd) and git words\n", i }')
jq -nc --arg d "$work" --arg b "$big" '{tool_name: "Bash", cwd: $d, tool_input: {command: ("git add notes.md && cat > notes.md \u003c\u003c'\''EOF'\''\n" + $b + "EOF")}}' > ".vbw/runtime/scratch/bench-hooks/big.json"
# A build agent running Python from a heredoc on a build lease: the program is read for the files it writes.
jq -nc --arg d "$work" '{tool_name: "Bash", cwd: $d, session_id: "bench", agent_id: "x1", agent_type: "workflow-subagent", tool_input: {command:
  "python3 - \u003c\u003c'\''EOF'\''\nimport json\nwith open(\"src/pay.py\", \"w\") as f:\n    json.dump({\"paid\": True}, f)\np = \"src/pay.py\"\nwith open(p, \"w\") as g:\n    g.write(\"x\")\nprint(open(\"src/pay.py\").read())\nEOF"}}' > ".vbw/runtime/scratch/bench-hooks/interp.json"
# A build agent running a Python script file by name (R255): .vbw/runtime/scratch/x.py is untracked and present
# in every project folder measured (guards writes it), so the call takes the whole path: the guard's request,
# read.sh's git lookup, and the second pass reading the file.
jq -nc --arg d "$work" '{tool_name: "Bash", cwd: $d, session_id: "bench", agent_id: "x1", agent_type: "workflow-subagent", tool_input: {command:
  "python3 .vbw/runtime/scratch/x.py"}}' > ".vbw/runtime/scratch/bench-hooks/script.json"
# The same by name for a long script that holds many strings and comments (R354): the guard hides their
# inside before it looks for file-writing calls, so this measures that pass over a script of some size.
jq -nc --arg d "$work" '{tool_name: "Bash", cwd: $d, session_id: "bench", agent_id: "x1", agent_type: "workflow-subagent", tool_input: {command: "python3 .vbw/runtime/scratch/y.py"}}' > ".vbw/runtime/scratch/bench-hooks/strings.json"
# The same for a shell script of about 300 KB and one of about 500 KB (R368): bash FILE reads the whole file.
jq -nc --arg d "$work" '{tool_name: "Bash", cwd: $d, session_id: "bench", agent_id: "x1", agent_type: "workflow-subagent", tool_input: {command: "bash .vbw/runtime/scratch/s300.sh"}}' > ".vbw/runtime/scratch/bench-hooks/script300.json"
jq -nc --arg d "$work" '{tool_name: "Bash", cwd: $d, session_id: "bench", agent_id: "x1", agent_type: "workflow-subagent", tool_input: {command: "bash .vbw/runtime/scratch/s500.sh"}}' > ".vbw/runtime/scratch/bench-hooks/script500.json"
# A build agent changing folder: pushd DIR, a write, popd, then git -C DIR checkout -- PATH (R322): the guard follows
# the folder as a stack and reads the git command's paths from its -C folder.
jq -nc --arg d "$work" '{tool_name: "Bash", cwd: $d, session_id: "bench", agent_id: "x1", agent_type: "workflow-subagent", tool_input: {command: "pushd src > /dev/null && printf x > pay.py; popd > /dev/null && git -C src checkout -- pay.py"}}' > ".vbw/runtime/scratch/bench-hooks/folders.json"
jq -nc --arg d "$work" '{tool_name: "Read", cwd: $d, tool_input: {file_path: ($d + "/src/app.js")}}' > ".vbw/runtime/scratch/bench-hooks/read.json"
# A VBW QA agent calling an MCP tool the project's setting does not name: the tools guard's refusal path (R242).
jq -nc --arg d "$work" '{hook_event_name: "PreToolUse", session_id: "bench", tool_name: "mcp__github__get_issue", cwd: $d, tool_input: {}, agent_id: "x2", agent_type: "vbw:qa"}' > ".vbw/runtime/scratch/bench-hooks/tools.json"
# An answered question unrelated to approval: the PostToolUse hook runs after
# every AskUserQuestion and must stay cheap when the answer is not an approval.
jq -nc --arg d "$work" '{hook_event_name: "PostToolUse", tool_name: "AskUserQuestion", cwd: $d,
  tool_input: {questions: [{question: "Which database should the app use?", options: [{label: "SQLite"}, {label: "Postgres"}]}]},
  tool_response: {answers: {"Which database should the app use?": "SQLite"}}}' > ".vbw/runtime/scratch/bench-hooks/answer.json"

# The Bash guard's own files (R302): guard-bash.jq and every file its include lines name, read from
# those lines (a file a later include adds is picked up), so no row leaves one out. guard_rels holds
# each include's path relative to hooks/ ("../lib/holder.jq"), guard_files the absolute paths,
# guard_label the file names a row's label carries.
guard_rels=()
guard_files=()
guard_label="guard-bash.jq"
while IFS= read -r rel; do
  guard_rels+=("$rel")
  guard_files+=("$PLUGIN/hooks/$rel")
  guard_label="$guard_label ${rel##*/}"
done < <(sed -n -E 's/^include "([^"]+)" *\{search: *"([^"]+)"\};.*/\2\/\1.jq/p' "$PLUGIN/hooks/guard-bash.jq")
if [ "$(grep -c '^include ' "$PLUGIN/hooks/guard-bash.jq")" -ne "${#guard_rels[@]}" ]; then
  echo "bench: an include line of guard-bash.jq is not of the form: include \"NAME\" {search: \"DIR\"};" >&2
  exit 1
fi

# compile_check ROW PROGRAM: compiles PROGRAM once with the hook's own flags before anything is
# timed (R302). jq exits 3 on a compile error: the bench then names ROW and jq's error.
compile_failed=0
compile_check() {
  local row="$1" prog="$2" err code=0
  err=$(jq -nc --rawfile glance /dev/null --arg root "$work" --arg dir "$work" --arg open 0 -f "$prog" - /dev/null /dev/null 2>&1 < /dev/null >/dev/null) || code=$?
  if [ "$code" -eq 3 ]; then
    printf 'bench: %s does not compile (%s), so it is not timed:\n%s\n' "$row" "$prog" "$err" >&2
    compile_failed=1
  fi
}

# VBW_BENCH_STEPS=1 (R233): instead of judging cases, print one table of the CPU ms per call
# (cpu_pair's method, RUNS runs) of the steps one Bash guard call is made of, for the git,
# npm, big and interp inputs: sh startup, jq startup, the program compiled alone (the
# hooks.json call's flags over empty inputs), the whole hooks.json call, and the
# reference call. It judges no case and prints no guard line.
if [ "${VBW_BENCH_STEPS:-}" = 1 ]; then
  steps_hook=$(jq -r '[.hooks.PreToolUse[] | select(.matcher as $m | "Bash" | test("^(" + $m + ")$"))][0].hooks[0].command' "$hooks_json")
  steps_prelude="${steps_hook%%jq -nc*}"
  steps_compile="jq -nc --rawfile glance /dev/null --arg root \"$work\" --arg dir \"$work\" --arg open 0 -f \"$PLUGIN/hooks/guard-bash.jq\" - /dev/null \"$PLUGIN/hooks/end.json\""
  steps_ref="jq -nc --rawfile glance \"$work/glance.json\" --arg root \"$work\" --arg dir \"$work\" --arg open 0 -f \"$work/reference/reference.jq\" - \"$work/reference/reference.json\" \"$work/end.json\""
  steps_refcompile="jq -nc --rawfile glance /dev/null --arg root \"$work\" --arg dir \"$work\" --arg open 0 -f \"$work/reference/reference.jq\" - /dev/null /dev/null"
  compile_check "program compile ($guard_label)" "$PLUGIN/hooks/guard-bash.jq"
  compile_check "reference compile" "$work/reference/reference.jq"
  [ "$compile_failed" -eq 0 ] || exit 1
  printf 'steps: CPU ms per call over %s runs, net of the sh and jq startup; the quotient in parentheses is to the reference run\n' "$RUNS"
  # The gross rows are the startups. Each net row is a pair's difference to its own startup
  # (the shell prelude to sh alone, the others to sh and jq together), printed as 'N.N (Q.QQ)'
  # with Q the quotient to the reference run of the same column (1.00 for the reference run).
  # A difference below zero is measurement noise and prints as 0.0.
  net() { perl -e 'my $d = $ARGV[1] - $ARGV[0]; printf "%.1f", $d > 0 ? $d : 0' -- "$1" "$2"; }
  steps_rows=("sh startup" "jq startup" "shell prelude" "program compile ($guard_label)" "program run" "reference compile" "reference run")
  steps_cells=("" "" "" "" "" "" "")
  for input in git npm big interp; do
    read -r c0 c1 < <(cpu_pair /dev/null ":" "jq -n empty")
    read -r a b < <(cpu_pair "$work/$input.json" ":" "$steps_prelude")
    n2=$(net "$a" "$b")
    read -r a b < <(cpu_pair /dev/null "jq -n empty" "$steps_compile")
    n3=$(net "$a" "$b")
    read -r a b < <(cpu_pair "$work/$input.json" "jq -n empty" "$steps_hook")
    n4=$(net "$a" "$b")
    read -r a b < <(cpu_pair /dev/null "jq -n empty" "$steps_refcompile")
    n5=$(net "$a" "$b")
    read -r a b < <(cpu_pair /dev/null "jq -n empty" "$steps_ref")
    n6=$(net "$a" "$b")
    steps_cells[0]="${steps_cells[0]}	$c0"
    steps_cells[1]="${steps_cells[1]}	$c1"
    q=2
    for v in "$n2" "$n3" "$n4" "$n5"; do
      steps_cells[$q]="${steps_cells[$q]}	$(perl -e 'printf "%s (%.2f)", $ARGV[0], $ARGV[1] > 0 ? $ARGV[0] / $ARGV[1] : 0' -- "$v" "$n6")"
      q=$((q + 1))
    done
    steps_cells[6]="${steps_cells[6]}	$n6 (1.00)"
  done
  {
    printf 'step\tgit\tnpm\tbig\tinterp\n'
    for i in 0 1 2 3 4 5 6; do printf '%s%s\n' "${steps_rows[$i]}" "${steps_cells[$i]}"; done
  } | awk -F"\t" '{ printf "%-60s %-14s %-14s %-14s %s\n", $1, $2, $3, $4, $5 }'
  exit 0
fi

# VBW_BENCH_STEPS=compile (R243): the compile of the guard, split. A second table: CPU ms
# per call net of `jq -n empty` (cpu_pair's method, RUNS runs), one row per program over
# empty inputs, with its bytes and its count of top-level definitions:
#   (a) guard-bash.jq as shipped; (b) the same with holder.jq and common.jq inlined into one
#   file (no include resolution); (c) the guard and its includes with every top-level body
#   replaced by empty (parse only: the definitions go unreferenced); (d) the same with each
#   body kept under 'if false then BODY else empty end' (binding and code generation, nothing
#   run); (e) common.jq and holder.jq alone, in (d)'s form; (f) a program naming under
#   'if false' only the jq builtins the guard calls (their own definitions bound); (g) the
#   reference (the reference compile row). The row that does not fall on Linux as (g) does
#   names the construct that costs there.
if [ "${VBW_BENCH_STEPS:-}" = compile ]; then
  cdir="$work/compile"
  mkdir -p "$cdir/c/hooks" "$cdir/c/lib" "$cdir/d/hooks" "$cdir/d/lib" "$cdir/b"
  # reshape MODE SRC: SRC with each top-level definition body (and the main program, if
  # any) replaced by 'empty' (MODE empty) or put under 'if false' (MODE false). Comment-only
  # lines are dropped; a definition runs from its column-0 'def' to the next column-0 line.
  reshape() {
    perl -e '
      my ($mode, $src) = @ARGV;
      my $wrap = sub { $mode eq "empty" ? "empty" : "if false then $_[0] else empty end" };
      open my $in, "<", $src or die; my @l = <$in>; close $in;
      my $i = 0;
      while ($i < @l) {
        my $s = $l[$i];
        if ($s =~ /^def /) {
          my $chunk = $s; $i++;
          while ($i < @l && $l[$i] !~ /^(def |#|\S)/) { $chunk .= $l[$i]; $i++; }
          $chunk = join "", grep { !/^\s*#/ } split /^/, $chunk;
          $chunk =~ s/\s+\z//;
          $chunk =~ s/;[ \t]*#[^\n]*\z/;/;
          $chunk =~ /\A(def\s+\w+(?:\([^)]*\))?\s*:)(.*);\z/s or die "no def in: $chunk";
          print "$1 " . $wrap->($2) . ";\n";
        } elsif ($s =~ /^(#|include |import |\s*$)/) {
          print $s if $s =~ /^(include |import )/; $i++;
        } else {
          my $main = join "", grep { !/^\s*#/ } @l[$i .. $#l];
          $main =~ s/\s+\z//;
          print $wrap->($main) . "\n"; last;
        }
      }
      ' -- "$1" "$2"
  }
  # reshaped_put KIND MODE REL: the guard's file REL (guard-bash.jq or an include's path, relative to
  # hooks/) reshaped, in folder KIND (c or d) of the compile folder. Each destination is a plain path
  # (R357), so the folder holds two files, whatever the includes: guard-bash.jq, whose include lines
  # become one include of the module file, and m.jq, the reshaped includes one after the other.
  reshaped_put() {
    case "$1:$3" in
      c:guard-bash.jq) { printf 'include "m" {search: "./"};\n'; reshape "$2" "$PLUGIN/hooks/$3" | grep -vE '^include '; } > .vbw/runtime/scratch/bench-hooks/compile/c/hooks/guard-bash.jq ;;
      d:guard-bash.jq) { printf 'include "m" {search: "./"};\n'; reshape "$2" "$PLUGIN/hooks/$3" | grep -vE '^include '; } > .vbw/runtime/scratch/bench-hooks/compile/d/hooks/guard-bash.jq ;;
      c:*) reshape "$2" "$PLUGIN/hooks/$3" >> .vbw/runtime/scratch/bench-hooks/compile/c/hooks/m.jq ;;
      d:*) reshape "$2" "$PLUGIN/hooks/$3" >> .vbw/runtime/scratch/bench-hooks/compile/d/hooks/m.jq ;;
    esac
  }
  : > .vbw/runtime/scratch/bench-hooks/compile/c/hooks/m.jq
  : > .vbw/runtime/scratch/bench-hooks/compile/d/hooks/m.jq
  for m in c:empty d:false; do
    reshaped_put "${m%%:*}" "${m#*:}" guard-bash.jq
    for rel in ${guard_rels[@]+"${guard_rels[@]}"}; do
      reshaped_put "${m%%:*}" "${m#*:}" "$rel"
    done
  done
  { cat ${guard_files[@]+"${guard_files[@]}"}; grep -vE '^include ' "$PLUGIN/hooks/guard-bash.jq"; } > .vbw/runtime/scratch/bench-hooks/compile/b/guard-inline.jq
  printf 'include "m" {search: "./"};\nempty\n' > .vbw/runtime/scratch/bench-hooks/compile/d/hooks/modules.jq
  d_files=("$cdir/d/hooks/m.jq")
  c_files=("$cdir/c/hooks/m.jq")
  mod_label="${guard_label#guard-bash.jq }"
  # (f): the builtins (by name and arity, from jq itself) the guard's files mention outside
  # string literals and do not define themselves, each named once under 'if false'.
  jq -nr '[builtins[] | select(startswith("_") | not)] | .[]' > .vbw/runtime/scratch/bench-hooks/compile/builtins.txt
  cat "$PLUGIN/hooks/guard-bash.jq" ${guard_files[@]+"${guard_files[@]}"} \
    | perl -e '
        open my $b, "<", $ARGV[0] or die; my %arity;
        while (<$b>) { chomp; my ($n, $a) = split m{/}; push @{$arity{$n}}, $a; }
        local $/; my $t = <STDIN>;
        $t =~ s/^\s*#.*$//mg; $t =~ s/"(?:[^"\\]|\\.)*"//g;
        my %own = map { $_ => 1 } $t =~ /\bdef\s+(\w+)/g;
        my %seen; my @calls;
        for my $w ($t =~ /(?<![\w\$.])([a-z_]\w*)\b/g) {
          next if $seen{$w}++ || $own{$w} || !$arity{$w};
          push @calls, map { $_ ? "$w(" . join(";", (".") x $_) . ")" : $w } @{$arity{$w}};
        }
        print "if false then (", join(", ", @calls), ") else empty end\n";' -- "$cdir/builtins.txt" > .vbw/runtime/scratch/bench-hooks/compile/builtins.jq
  compile_check "(a) guard as shipped [$guard_label]" "$PLUGIN/hooks/guard-bash.jq"
  compile_check "(b) includes inlined [$guard_label]" "$cdir/b/guard-inline.jq"
  compile_check "(c) parse only [$guard_label]" "$cdir/c/hooks/guard-bash.jq"
  compile_check "(d) bodies under if false [$guard_label]" "$cdir/d/hooks/guard-bash.jq"
  compile_check "(e) modules, as (d) [$mod_label]" "$cdir/d/hooks/modules.jq"
  compile_check "(f) builtins bound" "$cdir/builtins.jq"
  compile_check "(g) reference" "$work/reference/reference.jq"
  [ "$compile_failed" -eq 0 ] || exit 1
  cflags="--rawfile glance /dev/null --arg root \"$work\" --arg dir \"$work\" --arg open 0"
  printf 'compile: CPU ms per call over %s runs, net of jq -n empty; each program over empty inputs\n' "$RUNS"
  # crow LABEL PROGRAM FILE...: one row; bytes and definitions are counted over the FILEs.
  crow() {
    local label="$1" prog="$2" a b defs bytes
    shift 2
    bytes=$(cat "$@" | wc -c | tr -d ' ')
    defs=$(cat "$@" | grep -c '^def ' || true)
    read -r a b < <(cpu_pair /dev/null "jq -n empty" "jq -nc $cflags -f \"$prog\" - /dev/null /dev/null")
    printf '%s\t%s\t%s\t%s\n' "$label" "$bytes" "$defs" "$(perl -e 'my $d = $ARGV[1] - $ARGV[0]; printf "%.1f", $d > 0 ? $d : 0' -- "$a" "$b")"
  }
  {
    printf 'program\tbytes\tdefinitions\tms\n'
    crow "(a) guard as shipped [$guard_label]" "$PLUGIN/hooks/guard-bash.jq" "$PLUGIN/hooks/guard-bash.jq" ${guard_files[@]+"${guard_files[@]}"}
    crow "(b) includes inlined [$guard_label]" "$cdir/b/guard-inline.jq" "$cdir/b/guard-inline.jq"
    crow "(c) parse only [$guard_label]" "$cdir/c/hooks/guard-bash.jq" "$cdir/c/hooks/guard-bash.jq" ${c_files[@]+"${c_files[@]}"}
    crow "(d) bodies under if false [$guard_label]" "$cdir/d/hooks/guard-bash.jq" "$cdir/d/hooks/guard-bash.jq" ${d_files[@]+"${d_files[@]}"}
    crow "(e) modules, as (d) [$mod_label]" "$cdir/d/hooks/modules.jq" ${d_files[@]+"${d_files[@]}"}
    crow "(f) builtins bound" "$cdir/builtins.jq" "$cdir/builtins.jq"
    crow "(g) reference" "$work/reference/reference.jq" "$work/reference/reference.jq"
  } | awk -F"\t" '{ printf "%-90s %-8s %-12s %s\n", $1, $2, $3, $4 }'
  exit 0
fi

# The large project: a record of more than 2 MB in its own folder, the same build
# lease plus a long history (requirements with rules, checks, phases, plans and
# decisions of a shipped milestone, every text padded), keys in the writer's
# order (schema, lease, protected, checks, then the rest). The kernel then rewrites it once
# (vbw decide, a record write), so the file holds the format the kernel writes:
# schema 4 with the protected field, which the guards read without walking the checks.
large="$work/large"
build_large() {
  mkdir -p .vbw/runtime/scratch/bench-hooks/large
  git init -q .vbw/runtime/scratch/bench-hooks/large
  (cd .vbw/runtime/scratch/bench-hooks/large && "$PLUGIN/bin/vbw" init > /dev/null)
  jq --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
  ("~" * 5000) as $f
  | "2026-01-01T00:00:00Z" as $at
  | [range(1; 51)] as $n
  | .lease = {run: "build-1", kind: "build", session: "bench", started_at: $t, files: ["src/pay.py"]}
  | .milestone = {id: "M2", title: "New work", status: "active"}
  | .shipped = [{id: "M1", title: "Old work", at: $at}]
  | .requirements = [$n[] | {id: "R\(.)", text: ("Old part \(.) works" + $f), proof: "auto", status: "proven", milestone: "M1",
                              rules: [{text: ("Old rule \(.)" + $f), check: "C\(2 * . - 1)"}, {text: "Old second rule \(.)", check: "C\(2 * .)"}]}]
  | .checks = [$n[] | {id: "C\(2 * . - 1)", req: "R\(.)", run: ["sh", "tests/old.sh"], files: ["tests/old.sh"]},
                      {id: "C\(2 * .)", req: "R\(.)", run: ["sh", "tests/old.sh"], files: ["tests/old.sh"]}]
  | .phases = [$n[] | {id: "P\(.)", title: "Old phase \(.)", reqs: ["R\(.)"], milestone: "M1",
                        goal: ("Old goal \(.)" + $f), criteria: [("Old criterion \(.)" + $f)], tier: "standard",
                        qa: {result: "pass", tier: "standard", tree: "0000000000000000000000000000000000000000", at: $at}}]
  | .plans = [$n[] as $k | (1, 2) | {id: "P\($k).\(.)", phase: "P\($k)", title: "Old plan \($k).\(.)", reqs: ["R\($k)"],
                                      files: ["src/old/\($k)-\(.).txt"], after: [], status: "done", role: "dev",
                                      tasks: [("Old task \($k).\(.)" + $f)]}]
  | .decisions = [range(1; 121) | {id: "D\(.)", text: ("Old decision \(.)" + $f), at: $at}]
                 + [{id: "D121", text: ("Old long decision" + ("~" * 140000)), at: $at}]
  | .protected = ["tests/old.sh"]
  | {schema, lease, protected, checks} + .' \
    "$large/.vbw/record.json" > .vbw/runtime/scratch/bench-hooks/large/.vbw/edited.json
  cat .vbw/runtime/scratch/bench-hooks/large/.vbw/edited.json > .vbw/runtime/scratch/bench-hooks/large/.vbw/record.json
  rm -f .vbw/runtime/scratch/bench-hooks/large/.vbw/edited.json
  (cd .vbw/runtime/scratch/bench-hooks/large && "$PLUGIN/bin/vbw" decide "Benchmark record written by the kernel" > /dev/null)
  printf 'large record: %s bytes\n' "$(wc -c < "$large/.vbw/record.json" | tr -d ' ')"
}
# The large record serves the guards and the status line on it, and the loop case on it.
if wanted ', large record)|' || wanted '|status line (large record)|'; then build_large; fi

# sized N: a project of N checks (one per requirement) in $work/sized (one folder, rebuilt for each N), its
# history padded in proportion, written once by the kernel (vbw decide).
sized() {
  local n="$1" d="$work/sized"
  rm -rf .vbw/runtime/scratch/bench-hooks/sized
  mkdir -p .vbw/runtime/scratch/bench-hooks/sized
  git init -q .vbw/runtime/scratch/bench-hooks/sized
  (cd .vbw/runtime/scratch/bench-hooks/sized && "$PLUGIN/bin/vbw" init > /dev/null)
  jq --argjson n "$n" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    "2026-01-01T00:00:00Z" as $at
    | [range(1; $n + 1)] as $k
    | .lease = {run: "build-1", kind: "build", session: "bench", started_at: $t, files: ["src/pay.py"]}
    | .milestone = {id: "M2", title: "New work", status: "active"}
    | .shipped = [{id: "M1", title: "Old work", at: $at}]
    | .requirements = [$k[] | {id: "R\(.)", text: "Old part \(.) works", proof: "auto", status: "proven", milestone: "M1",
                                rules: [{text: "Old rule \(.)", check: "C\(.)"}]}]
    | .checks = [$k[] | {id: "C\(.)", req: "R\(.)", run: ["sh", "tests/old.sh"], files: ["tests/old.sh"]}]
    | .decisions = [{id: "D1", text: ("Old long decision" + ("~" * ($n * 1100))), at: $at}]
    | .protected = ["tests/old.sh"]
    | {schema, lease, protected, checks} + .' "$d/.vbw/record.json" > .vbw/runtime/scratch/bench-hooks/sized/.vbw/edited.json
  cat .vbw/runtime/scratch/bench-hooks/sized/.vbw/edited.json > .vbw/runtime/scratch/bench-hooks/sized/.vbw/record.json
  rm -f .vbw/runtime/scratch/bench-hooks/sized/.vbw/edited.json
  (cd .vbw/runtime/scratch/bench-hooks/sized && "$PLUGIN/bin/vbw" decide "Benchmark record written by the kernel" > /dev/null)
  printf 'record (%s checks): %s bytes, schema %s\n' "$n" "$(wc -c < "$d/.vbw/record.json" | tr -d ' ')" "$(jq -r .schema "$d/.vbw/record.json")"
}

# tools_hook: the command of the PreToolUse entry that runs guard-tools.jq (its matcher is omitted: it sees every tool).
tools_hook() { jq -r '[.hooks.PreToolUse[] | select(.hooks[0].command | contains("hooks/guard-tools.jq"))][0].hooks[0].command' "$hooks_json"; }

# xpy, ypy: the text of the two Python files a build agent runs by name (R255, R354).
xpy() { printf 'import json\nwith open("src/pay.py", "w") as f:\n    json.dump({"paid": True}, f)\nprint(open("src/pay.py").read())\n'; }
# 200 lines of prose (strings over one and several lines, # comments, a call between): the text the guard reads.
ypy() {
  awk 'BEGIN { for (i = 0; i < 40; i++) {
    printf "note_%d = \"a position open and no bill for it, as agreed (D%d)\"  # open questions %d and 3 stay open\n", i, i, i
    printf "text_%d = \"\"\"\nopen questions 2 and 3 are marked decided, and Amendment 9 makes the rest final\nso the ledger stays open (D%d)\n\"\"\"\n", i, i
  } print "print(open(\"src/pay.py\").read())" }'
}
# l3script KB: a shell script of about KB thousand bytes in the shape of tools/l3-suite.sh: functions whose calls hold a double-quoted
# command substitution with quotes inside it, the line ending in a backslash, then a single-quoted word, echo lines and an assignment.
# Nothing in it writes a file, so the guard reads all of it and allows it.
l3script() {
  awk -v kb="$1" 'BEGIN {
    total = kb * 1000; n = 0
    while (total > 0) {
      n++
      b = sprintf("step_%d() {\n  local a=\"$1\" q=0\n  result_write balanced \"$a\" \"${cost_usd:-0}\" \"$passed\" \\\n    \"$(jq -n --arg a \"$autonomy\" --argjson q \"$qa_bg\" --arg s \"$stopped\" \\\n      '"'"'{autonomy: $a, qa_background: $q, stopped_at: $s}'"'"')\" \\\n    '"'"'[\"acceptance itself (the run stops at accept)\",\"hands-off and guided\"]'"'"'\n  echo \"step %d: a line the build prints here\"\n  v%d=$(date +%%s) # a value the build reads\n}\n", n, n, n)
      printf "%s", b
      total -= length(b)
    }
  }'
}
# put_big INPUT: the script of script300 or script500 in the base project, as a plain path (R357).
put_big() {
  mkdir -p .vbw/runtime/scratch/bench-hooks/.vbw/runtime/scratch
  case "$1" in
    script300) l3script 300 > .vbw/runtime/scratch/bench-hooks/.vbw/runtime/scratch/s300.sh ;;
    script500) l3script 500 > .vbw/runtime/scratch/bench-hooks/.vbw/runtime/scratch/s500.sh ;;
  esac
}
# put_script DIR script|strings: .vbw/runtime/scratch/x.py (script) or y.py (strings) in the project at
# DIR, one of the folders the cases measure. Each write names its folder as a plain path (R357).
put_script() {
  case "$1" in
    "$work")
      mkdir -p .vbw/runtime/scratch/bench-hooks/.vbw/runtime/scratch
      if [ "$2" = script ]; then xpy > .vbw/runtime/scratch/bench-hooks/.vbw/runtime/scratch/x.py; else ypy > .vbw/runtime/scratch/bench-hooks/.vbw/runtime/scratch/y.py; fi ;;
    "$work/large")
      mkdir -p .vbw/runtime/scratch/bench-hooks/large/.vbw/runtime/scratch
      if [ "$2" = script ]; then xpy > .vbw/runtime/scratch/bench-hooks/large/.vbw/runtime/scratch/x.py; else ypy > .vbw/runtime/scratch/bench-hooks/large/.vbw/runtime/scratch/y.py; fi ;;
    "$work/loop-small")
      mkdir -p .vbw/runtime/scratch/bench-hooks/loop-small/.vbw/runtime/scratch
      if [ "$2" = script ]; then xpy > .vbw/runtime/scratch/bench-hooks/loop-small/.vbw/runtime/scratch/x.py; else ypy > .vbw/runtime/scratch/bench-hooks/loop-small/.vbw/runtime/scratch/y.py; fi ;;
    "$work/loop-large")
      mkdir -p .vbw/runtime/scratch/bench-hooks/loop-large/.vbw/runtime/scratch
      if [ "$2" = script ]; then xpy > .vbw/runtime/scratch/bench-hooks/loop-large/.vbw/runtime/scratch/x.py; else ypy > .vbw/runtime/scratch/bench-hooks/loop-large/.vbw/runtime/scratch/y.py; fi ;;
    "$work/sized")
      mkdir -p .vbw/runtime/scratch/bench-hooks/sized/.vbw/runtime/scratch
      if [ "$2" = script ]; then xpy > .vbw/runtime/scratch/bench-hooks/sized/.vbw/runtime/scratch/x.py; else ypy > .vbw/runtime/scratch/bench-hooks/sized/.vbw/runtime/scratch/y.py; fi ;;
    *)
      printf 'bench-hooks: no plain path for the scripts of %s\n' "$1" >&2
      return 1 ;;
  esac
}

# guards DIR LABEL [INPUTS]: measure every input (default: all but loop) against
# the project at DIR; LABEL is the empty string, or ", large record".
status=0
guards() {
  local dir="$1" label="$2" inputs="${3:-$GUARD_INPUTS}" input tool event hook shell total own line baseline file budget runs=$RUNS
  export CLAUDE_PROJECT_DIR="$dir"
  baseline="jq -nc 'input | empty' - \"$dir/.vbw/record.json\" \"$CLAUDE_PLUGIN_ROOT/hooks/end.json\" 2>/dev/null || true"
  for input in $inputs; do
    if bigscript "$input"; then [ "$dir" = "$work" ] || continue; fi
    selected "guard ($input$label)" || continue
    tool=$(jq -r .tool_name "$work/$input.json")
    event=PreToolUse
    [ "$input" != answer ] || event=PostToolUse
    hook=$(jq -r --arg t "$tool" --arg e "$event" '[.hooks[$e][] | select(.matcher as $m | $m != null and ($t | test("^(" + $m + ")$")))][0].hooks[0].command' "$hooks_json")
    [ "$input" != tools ] || hook=$(tools_hook)
    # A script file read by name (R255) pays the second pass, as the cross-project case does, and
    # its git lookup is skipped for scratch files: two passes are two budgets.
    budget=$BUDGET_MS
    RUNS=$runs
    case "$input" in
      script|strings) budget=$(perl -e 'print $ARGV[0] * 2' -- "$BUDGET_MS") ;;
      script300) budget=$(perl -e 'printf "%.0f", $ARGV[0] * 300 * 0.36' -- "$BUDGET_MS") ;;
      script500) budget=$(perl -e 'printf "%.0f", $ARGV[0] * 500 * 0.36' -- "$BUDGET_MS") ;;
    esac
    case "$input" in script300 | script500) [ "$RUNS" -le 5 ] || RUNS=5 ;; esac
    file="$work/$input.json"
    if [ "$input" = script ] || [ "$input" = strings ]; then put_script "$dir" "$input"; fi
    if bigscript "$input"; then put_big "$input"; fi
    if [ "$dir" != "$work" ]; then
      # The input of the base project with its folder swapped for DIR, in one fixed file measured in turn.
      jq -c --arg o "$work" --arg d "$dir" 'walk(if type == "string" and startswith($o) then $d + .[($o | length):] else . end)' \
        "$work/$input.json" > .vbw/runtime/scratch/bench-hooks/large-input.json
      file="$work/large-input.json"
    fi
    beside "guard ($input$label)" "$file" "$baseline" "$hook"
    own=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$shell")
    if over "$own" "$budget"; then
      again "guard ($input$label)" "$own ms own CPU per call (sh and jq startup $shell ms)" "$budget"
      beside "guard ($input$label)" "$file" "$baseline" "$hook"
      own=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$shell")
    fi
    line=$(printf 'guard (%s%s): %s ms own CPU per call (sh and jq startup %s ms); budget %s ms' \
      "$input" "$label" "$own" "$shell" "$budget")
    verdict "$line" "$own" "$budget"
    refline "guard ($input$label)" "$budget"
    RUNS=$runs
  done
}

# step_json: a running build's note (R190), its end 12 minutes away.
step_json() {
  jq -nc 'def s($n): (now | floor) + $n | todateiso8601;
    {kind: "build", run: "build-1", session: "bench", pid: null, started_at: s(-300), ids: ["P1.1", "P1.2"], doing: "building P1.1, P1.2",
     parts: {done: 1, total: 2}, proof: null, first_end: s(720), end: s(720), late: false}'
}

# sl_files DIR reset|open|step|close: the files of .vbw/runtime in the project at DIR (the base
# folder or the large one) that the status line cases write and remove: the cost side file
# (reset, close), the lease's run-open flag (open, close) and the step note (step, close).
# Each names its folder as a plain path (R357).
sl_files() {
  case "$1" in
    "$work")
      case "$2" in
        reset) rm -f .vbw/runtime/scratch/bench-hooks/.vbw/runtime/cost.bench.json ;;
        open)
          mkdir -p .vbw/runtime/scratch/bench-hooks/.vbw/runtime
          : > ".vbw/runtime/scratch/bench-hooks/.vbw/runtime/run-open" ;;
        step) step_json > .vbw/runtime/scratch/bench-hooks/.vbw/runtime/step.json ;;
        close) rm -f .vbw/runtime/scratch/bench-hooks/.vbw/runtime/cost.bench.json .vbw/runtime/scratch/bench-hooks/.vbw/runtime/step.json .vbw/runtime/scratch/bench-hooks/.vbw/runtime/run-open ;;
      esac ;;
    "$work/large")
      case "$2" in
        reset) rm -f .vbw/runtime/scratch/bench-hooks/large/.vbw/runtime/cost.bench.json ;;
        open)
          mkdir -p .vbw/runtime/scratch/bench-hooks/large/.vbw/runtime
          : > ".vbw/runtime/scratch/bench-hooks/large/.vbw/runtime/run-open" ;;
        step) step_json > .vbw/runtime/scratch/bench-hooks/large/.vbw/runtime/step.json ;;
        close) rm -f .vbw/runtime/scratch/bench-hooks/large/.vbw/runtime/cost.bench.json .vbw/runtime/scratch/bench-hooks/large/.vbw/runtime/step.json .vbw/runtime/scratch/bench-hooks/large/.vbw/runtime/run-open ;;
      esac ;;
    *)
      printf 'bench-hooks: no plain path for the status line files of %s\n' "$1" >&2
      return 1 ;;
  esac
}

# statusline DIR LABEL [step]: the status line's CPU per call (the whole process
# tree, startup included) for a session in the project at DIR. With "step" a
# running build's note (R190, .vbw/runtime/step.json) is on disk, and the bench
# fails when the step's end time did not show in the first line.
statusline() {
  local dir="$1" label="$2" cmd total line first errline
  selected "status line$label" || return 0
  # With the cost fields Claude Code sends, so the side file write (R173) is inside the measure.
  jq -nc --arg d "$dir" '{session_id: "bench", workspace: {project_dir: $d}, cwd: $d, model: {display_name: "Opus"},
    cost: {total_cost_usd: 1.25}, context_window: {total_input_tokens: 12000, total_output_tokens: 3400, context_window_size: 200000}}' > ".vbw/runtime/scratch/bench-hooks/statusline.json"
  sl_files "$dir" reset
  # A lease is open (R192, .vbw/runtime/run-open) and Claude Code's list of chats
  # is on disk (<config>/sessions/*.json, one of them the lease's session), so the
  # status line's one jq pass over the list is inside the measure.
  local cfg="$work/chats-config"
  mkdir -p .vbw/runtime/scratch/bench-hooks/chats-config/sessions
  sl_files "$dir" open
  jq -nc '{pid: 101, sessionId: "bench", name: "Payments work", updatedAt: 1760000000000}' > .vbw/runtime/scratch/bench-hooks/chats-config/sessions/101.json
  jq -nc '{pid: 102, sessionId: "bench-two", name: "Other chat", updatedAt: 1760000001000}' > .vbw/runtime/scratch/bench-hooks/chats-config/sessions/102.json
  jq -nc '{pid: 103, sessionId: "bench-three", name: "Docs", updatedAt: 1760000002000}' > .vbw/runtime/scratch/bench-hooks/chats-config/sessions/103.json
  if [ "${3:-}" = step ]; then
    sl_files "$dir" step
    first=$(CLAUDE_CONFIG_DIR="$cfg" NO_COLOR=1 bash "$PLUGIN/scripts/vbw-statusline.sh" < "$work/statusline.json" 2> /dev/null | head -n 1) || first=""
    # The end is 12 minutes away, so after 23:48 the line says "until around tomorrow HH:MM".
    case "$first" in
      *"1 of 2 · "*" min, until around "[0-9][0-9]:[0-9][0-9]* | *"1 of 2 · "*" min, until around tomorrow "[0-9][0-9]:[0-9][0-9]*) ;;
      *)
        printf 'status line%s: the step was not shown, so the measure left it out\n' "$label" >&2
        printf 'status line%s: first line: %s\n' "$label" "$first" >&2
        if [ -s "$dir/.vbw/runtime/statusline.err" ]; then
          while IFS= read -r errline || [ -n "$errline" ]; do
            printf 'status line%s: statusline.err: %s\n' "$label" "$errline" >&2
          done < "$dir/.vbw/runtime/statusline.err"
        fi
        status=1 ;;
    esac
  fi
  cmd="CLAUDE_CONFIG_DIR='$cfg' NO_COLOR=1 bash '$PLUGIN/scripts/vbw-statusline.sh'"
  beside "status line$label" "$work/statusline.json" true "$cmd"
  if over "$total" "$STATUS_MS"; then
    again "status line$label" "$total ms CPU per call" "$STATUS_MS"
    beside "status line$label" "$work/statusline.json" true "$cmd"
  fi
  if ! jq -e '.session == "bench" and .usd == 1.25' "$dir/.vbw/runtime/cost.bench.json" > /dev/null 2>&1; then
    printf 'status line%s: the cost side file was not written, so the measure left the write out\n' "$label" >&2
    status=1
  fi
  sl_files "$dir" close
  rm -rf .vbw/runtime/scratch/bench-hooks/chats-config
  line=$(printf 'status line%s: %s ms CPU per call; budget %s ms' "$label" "$total" "$STATUS_MS")
  verdict "$line" "$total" "$STATUS_MS"
  refline "status line$label" "$STATUS_MS"
}

# handback: the setting of `vbw statusline on` in a project that turns VBW off.
handback() {
  local proj="$work/off-project" cfg="$work/off-config" cmd base shell total own line out
  selected 'status line (VBW off)' || return 0
  mkdir -p "$proj/.claude" "$cfg/plugins/cache/vbw-marketplace/vbw"
  git init -q .vbw/runtime/scratch/bench-hooks/off-project
  printf '{"enabledPlugins": {"vbw@vbw-marketplace": false}}\n' > .vbw/runtime/scratch/bench-hooks/off-project/.claude/settings.json
  ln -s "$PLUGIN" .vbw/runtime/scratch/bench-hooks/off-config/plugins/cache/vbw-marketplace/vbw/0.0.0
  printf '#!/bin/sh\necho "earlier status line (bench)"\n' > .vbw/runtime/scratch/bench-hooks/earlier.sh
  jq -nc --arg c "sh '$work/earlier.sh'" '{statusLine: {type: "command", command: $c}}' > .vbw/runtime/scratch/bench-hooks/off-config/settings.json
  CLAUDE_CONFIG_DIR="$cfg" "$PLUGIN/bin/vbw" statusline on > /dev/null
  jq -r '.statusLine.command' "$cfg/settings.json" > .vbw/runtime/scratch/bench-hooks/setting.sh
  jq -nc --arg d "$proj" '{session_id: "bench", workspace: {project_dir: $d}, cwd: $d, model: {display_name: "Opus"},
    cost: {total_cost_usd: 1.25}, context_window: {total_input_tokens: 12000, total_output_tokens: 3400, context_window_size: 200000}}' > ".vbw/runtime/scratch/bench-hooks/handback.json"
  cmd="cd '$proj' && CLAUDE_CONFIG_DIR='$cfg' NO_COLOR=1 sh '$work/setting.sh'"
  out=$(sh -c "$cmd" < "$work/handback.json" 2> /dev/null || true)
  if [ "$out" != "earlier status line (bench)" ]; then
    printf 'status line (VBW off): the earlier status line did not show, so the measure left the hand-back out\n' >&2
    status=1
    return 0
  fi
  # The platform's part of the hand-back, which VBW cannot remove: one bash for
  # the setting, one jq to read the settings and the input, one sh to run the
  # earlier command text (D356), and the earlier status line itself. VBW's own
  # cost is the call minus that.
  printf "sh '%s'\n" "$work/earlier.sh" > .vbw/runtime/scratch/bench-hooks/earlier-setting.sh
  base="cd '$proj' && bash -c : && jq -n empty && sh -c : && sh '$work/earlier-setting.sh'"
  beside 'status line (VBW off)' "$work/handback.json" "$base" "$cmd"
  own=$(perl -e 'printf "%.1f", $ARGV[1] - $ARGV[0]' -- "$shell" "$total")
  if over "$own" "$HANDBACK_MS"; then
    again "status line (VBW off)" "$own ms own CPU per call (a bash, a jq and a sh startup and the earlier status line: $shell ms)" "$HANDBACK_MS"
    beside 'status line (VBW off)' "$work/handback.json" "$base" "$cmd"
    own=$(perl -e 'printf "%.1f", $ARGV[1] - $ARGV[0]' -- "$shell" "$total")
  fi
  line=$(printf 'status line (VBW off): %s ms own CPU per call (a bash, a jq and a sh startup and the earlier status line: %s ms); budget %s ms' "$own" "$shell" "$HANDBACK_MS")
  verdict "$line" "$own" "$HANDBACK_MS"
  refline 'status line (VBW off)' "$HANDBACK_MS"
}

# noproject: the same setting for a session whose folder has no .vbw at or above it (R224). The setting runs in a
# git folder of its own (noproject, in the work folder), but the status line decides from the folder the input
# reports and walks up from it for a .vbw: every folder of the work folder has one above it (the project's own,
# R357), so the input reports a folder that does not exist, deep as a user's folder is, with none above it.
noproject() {
  local cfg="$work/noproject-config" proj="$work/noproject" cmd base shell total own line out
  selected 'status line (no project)' || return 0
  mkdir -p "$proj" "$cfg/plugins/cache/vbw-marketplace/vbw"
  git init -q .vbw/runtime/scratch/bench-hooks/noproject
  ln -s "$PLUGIN" .vbw/runtime/scratch/bench-hooks/noproject-config/plugins/cache/vbw-marketplace/vbw/0.0.0
  printf '#!/bin/sh\necho "earlier status line (bench)"\n' > .vbw/runtime/scratch/bench-hooks/np-earlier.sh
  jq -nc --arg c "sh '$work/np-earlier.sh'" '{statusLine: {type: "command", command: $c}}' > .vbw/runtime/scratch/bench-hooks/noproject-config/settings.json
  CLAUDE_CONFIG_DIR="$cfg" "$PLUGIN/bin/vbw" statusline on > /dev/null
  jq -r '.statusLine.command' "$cfg/settings.json" > .vbw/runtime/scratch/bench-hooks/np-setting.sh
  jq -nc --arg d "/vbw-bench-no-project/folder" '{session_id: "bench", workspace: {project_dir: $d}, cwd: $d, model: {display_name: "Opus"},
    cost: {total_cost_usd: 1.25}, context_window: {total_input_tokens: 12000, total_output_tokens: 3400, context_window_size: 200000}}' > ".vbw/runtime/scratch/bench-hooks/noproject.json"
  cmd="cd '$proj' && CLAUDE_CONFIG_DIR='$cfg' NO_COLOR=1 sh '$work/np-setting.sh'"
  out=$(sh -c "$cmd" < "$work/noproject.json" 2> /dev/null || true)
  if [ "$out" != "earlier status line (bench)" ]; then
    printf 'status line (no project): the earlier status line did not show, so the measure left the hand-back out\n' >&2
    status=1
    rm -rf .vbw/runtime/scratch/bench-hooks/noproject
    return 0
  fi
  printf "sh '%s'\n" "$work/np-earlier.sh" > .vbw/runtime/scratch/bench-hooks/np-earlier-setting.sh
  base="cd '$proj' && bash -c : && jq -n empty && sh -c : && sh '$work/np-earlier-setting.sh'"
  beside 'status line (no project)' "$work/noproject.json" "$base" "$cmd"
  own=$(perl -e 'printf "%.1f", $ARGV[1] - $ARGV[0]' -- "$shell" "$total")
  if over "$own" "$HANDBACK_MS"; then
    again "status line (no project)" "$own ms own CPU per call (a bash, a jq and a sh startup and the earlier status line: $shell ms)" "$HANDBACK_MS"
    beside 'status line (no project)' "$work/noproject.json" "$base" "$cmd"
    own=$(perl -e 'printf "%.1f", $ARGV[1] - $ARGV[0]' -- "$shell" "$total")
  fi
  rm -rf .vbw/runtime/scratch/bench-hooks/noproject
  line=$(printf 'status line (no project): %s ms own CPU per call (a bash, a jq and a sh startup and the earlier status line: %s ms); budget %s ms' "$own" "$shell" "$HANDBACK_MS")
  verdict "$line" "$own" "$HANDBACK_MS"
  refline 'status line (no project)' "$HANDBACK_MS"
}

# loaded: the setting in a session that loaded the bench's plugin, next to a stand-in release.
loaded() {
  local cfg="$work/loaded-config" cmd total line out ver inst
  selected 'status line (loaded copy)' || return 0
  inst="$cfg/plugins/cache/vbw-marketplace/vbw/0.0.0/scripts"
  mkdir -p "$inst" "$work/loaded-env"
  printf '#!/bin/sh\necho "installed stand-in (bench)"\n' > .vbw/runtime/scratch/bench-hooks/loaded-config/plugins/cache/vbw-marketplace/vbw/0.0.0/scripts/vbw-statusline.sh
  jq -nc --arg d "$work" '{hook_event_name: "SessionStart", source: "startup", session_id: "loaded-bench", cwd: $d}' > .vbw/runtime/scratch/bench-hooks/loaded-start.json
  CLAUDE_CONFIG_DIR="$cfg" CLAUDE_PLUGIN_DATA="$work/loaded-data/vbw-inline" CLAUDE_ENV_FILE="$work/loaded-env/env.sh" \
    sh -c "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$hooks_json")" < "$work/loaded-start.json" > /dev/null 2>&1 || true
  CLAUDE_CONFIG_DIR="$cfg" "$PLUGIN/bin/vbw" statusline on > /dev/null
  jq -r '.statusLine.command' "$cfg/settings.json" > .vbw/runtime/scratch/bench-hooks/loaded-setting.sh
  jq -nc --arg d "$work" '{session_id: "loaded-bench", workspace: {project_dir: $d}, cwd: $d, model: {display_name: "Opus"},
    cost: {total_cost_usd: 1.25}, context_window: {total_input_tokens: 12000, total_output_tokens: 3400, context_window_size: 200000}}' > ".vbw/runtime/scratch/bench-hooks/loaded.json"
  cmd="cd '$work' && CLAUDE_CONFIG_DIR='$cfg' NO_COLOR=1 sh '$work/loaded-setting.sh'"
  ver=$(jq -r .version "$PLUGIN/.claude-plugin/plugin.json")
  out=$(sh -c "$cmd" < "$work/loaded.json" 2> /dev/null || true)
  if [[ "$out" != *"VBW $ver"* ]]; then
    printf 'status line (loaded copy): the loaded copy did not show (VBW %s expected), so the measure left it out\n' "$ver" >&2
    status=1
    return 0
  fi
  beside 'status line (loaded copy)' "$work/loaded.json" true "$cmd"
  if over "$total" "$STATUS_MS"; then
    again "status line (loaded copy)" "$total ms CPU per call" "$STATUS_MS"
    beside 'status line (loaded copy)' "$work/loaded.json" true "$cmd"
  fi
  rm -f .vbw/runtime/scratch/bench-hooks/.vbw/runtime/cost.loaded-bench.json
  line=$(printf 'status line (loaded copy): %s ms CPU per call; budget %s ms' "$total" "$STATUS_MS")
  verdict "$line" "$total" "$STATUS_MS"
  refline 'status line (loaded copy)' "$STATUS_MS"
}

guards "$work" ""
guards "$large" ", large record"
# The main session's call of any tool, the path every chat tool call pays: the tools hook passes nothing on and reads no project file.
if selected 'guard (tools, main session)'; then
  export CLAUDE_PROJECT_DIR="$work"
  base="jq -nc 'input | empty' - \"$work/.vbw/record.json\" \"$CLAUDE_PLUGIN_ROOT/hooks/end.json\" 2>/dev/null || true"
  beside 'guard (tools, main session)' "$work/read.json" "$base" "$(tools_hook)"
  own=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$shell")
  if over "$own" "$BUDGET_MS"; then
    again "guard (tools, main session)" "$own ms own CPU per call (sh and jq startup $shell ms)" "$BUDGET_MS"
    beside 'guard (tools, main session)' "$work/read.json" "$base" "$(tools_hook)"
    own=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$shell")
  fi
  verdict "$(printf 'guard (tools, main session): %s ms own CPU per call (sh and jq startup %s ms); budget %s ms' "$own" "$shell" "$BUDGET_MS")" "$own" "$BUDGET_MS"
  refline 'guard (tools, main session)' "$BUDGET_MS"
fi
# A write that lands in another project (R254): a build agent's shell write into the folder of a
# second project that has its own build run open. The Bash guard asks read.sh, which runs the
# second pass over that project's record, so this case pays both jq calls. Their platform part
# is two jq startups (the baseline), as the others' is one; the budget is the others'.
if selected 'guard (cross-project)'; then
  other="$work/other-project"
  mkdir -p "$other/.vbw/runtime" "$other/tests"
  git init -q .vbw/runtime/scratch/bench-hooks/other-project
  jq -nc --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{schema: 4, lease: {run: "build-2", kind: "build", session: "bench", started_at: $t, files: ["src/pay.py"]}, protected: ["tests/c1.sh"], checks: []}' > .vbw/runtime/scratch/bench-hooks/other-project/.vbw/record.json
  : > .vbw/runtime/scratch/bench-hooks/other-project/.vbw/runtime/run-open
  jq -nc --arg d "$work" --arg o "$other" '{tool_name: "Bash", cwd: $d, session_id: "bench", agent_id: "x3", agent_type: "workflow-subagent", tool_input: {command: ("printf x > " + $o + "/tests/c1.sh")}}' > ".vbw/runtime/scratch/bench-hooks/cross.json"
  export CLAUDE_PROJECT_DIR="$work"
  hook=$(jq -r '[.hooks.PreToolUse[] | select(.matcher as $m | $m != null and ("Bash" | test("^(" + $m + ")$")))][0].hooks[0].command' "$hooks_json")
  one="jq -nc 'input | empty' - \"$work/.vbw/record.json\" \"$CLAUDE_PLUGIN_ROOT/hooks/end.json\" 2>/dev/null"
  base="$one; $one || true"
  out=$(sh -c "$hook" < "$work/cross.json" 2> /dev/null || true)
  if [[ "$out" != *'"permissionDecision":"deny"'* ]]; then
    printf 'guard (cross-project): the other project'"'"'s run did not refuse the write, so the measure left the second pass out\n' >&2
    status=1
  fi
  beside 'guard (cross-project)' "$work/cross.json" "$base" "$hook"
  own=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$shell")
  if over "$own" "$BUDGET_MS"; then
    again "guard (cross-project)" "$own ms own CPU per call (sh and two jq startups $shell ms)" "$BUDGET_MS"
    beside 'guard (cross-project)' "$work/cross.json" "$base" "$hook"
    own=$(perl -e 'printf "%.1f", $ARGV[0] - $ARGV[1]' -- "$total" "$shell")
  fi
  verdict "$(printf 'guard (cross-project): %s ms own CPU per call (sh and two jq startups %s ms); budget %s ms' "$own" "$shell" "$BUDGET_MS")" "$own" "$BUDGET_MS"
  refline 'guard (cross-project)' "$BUDGET_MS"
fi
# A loop on and no lease: the main session's push, judged like the others.
jq -nc --arg d "$work" '{tool_name: "Bash", cwd: $d, session_id: "bench", tool_input: {command: "git push origin main"}}' > ".vbw/runtime/scratch/bench-hooks/loop.json"
# loopproj small|large: the folder loop-small (the base record) or loop-large (the large record), the
# record with its lease taken out and a loop on. The large record is rewritten by the kernel (its
# glance); the small one stands as written, like the other small cases.
loopproj() {
  local prog='del(.lease) | .loop = {items: [{id: "T1", text: "Bench", proof: "auto", status: "waiting"}], ceiling: null, session: "bench", started_at: $t, baseline: {}}'
  case "$1" in
    small)
      mkdir -p .vbw/runtime/scratch/bench-hooks/loop-small/.vbw
      git init -q .vbw/runtime/scratch/bench-hooks/loop-small
      jq -c --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$prog" .vbw/runtime/scratch/bench-hooks/.vbw/record.json > .vbw/runtime/scratch/bench-hooks/loop-small/.vbw/record.json ;;
    large)
      mkdir -p .vbw/runtime/scratch/bench-hooks/loop-large/.vbw
      git init -q .vbw/runtime/scratch/bench-hooks/loop-large
      jq -c --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$prog" .vbw/runtime/scratch/bench-hooks/large/.vbw/record.json > .vbw/runtime/scratch/bench-hooks/loop-large/.vbw/record.json
      (cd .vbw/runtime/scratch/bench-hooks/loop-large && "$PLUGIN/bin/vbw" decide "Benchmark record written by the kernel" > /dev/null) ;;
  esac
}
if selected 'guard (loop)'; then loopproj small; fi
if selected 'guard (loop, large record)'; then loopproj large; fi
guards "$work/loop-small" "" loop
guards "$work/loop-large" ", large record" loop
for n in $SIZES; do
  if wanted ", $n checks)|"; then sized "$n"; fi
  guards "$work/sized" ", $n checks"
done
statusline "$work" ""
statusline "$large" " (large record)"
statusline "$work" " (step running)" step
handback
noproject
loaded
exit $status
