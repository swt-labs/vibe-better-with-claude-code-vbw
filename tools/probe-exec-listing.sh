#!/usr/bin/env bash
# probe-exec-listing.sh: does starting a script by its path make the system note its folder as
# listed, and can that be told apart from a listing a test asks for itself? (R330, P261.1, T194)
# Evidence level L2: a script of ours measures access times in a scratch copy; no Claude Code.
# Method (the one vbw's read lists use, plugin/lib/reads.sh): set the access times of the folder
# under test (bin/) and its files back to 2001, run one case, then ask find -anewer a 2020
# reference whether bin/'s access time moved. Each case gets a fresh bin/ holding a new greet.sh
# (the claim is about the first start of a new file). Cases, each printed as "case moved":
#   control_none        nothing runs: bin/ must not move
#   direct_start        perl exec of ./bin/greet.sh, the way vbw starts a check (the script is the command)
#   runner_start        sh run/runner.sh, whose body runs ./bin/greet.sh (a start from inside a test)
#   runner_start_again  the same start a second time, on the file already started once
#   shell_start         sh bin/greet.sh (a shell reads the script; nothing is executed)
#   test_ls             sh run/ls.sh: ls bin
#   test_glob           sh run/glob.sh: a glob over bin/*
#   test_find           sh run/find.sh: find bin
#   test_ls_and_start   one test that starts ./bin/greet.sh and runs ls bin
# After the cases it prints the platform, whether the script file's own access time moved after a
# start and after an ls, and the verdict lines:
#   start_alone_lists   yes when direct_start or runner_start moved bin/
#   marks_differ        yes when a start alone (direct_start) and a test that starts the script and
#                       also lists bin/ (test_ls_and_start) leave a different mark (bin/ moved flag,
#                       the script moved flag); a read list sees only access times, so "no" means a
#                       listing by the test cannot be told from the start's
# It writes only under .vbw/runtime/scratch/probe-exec-listing of the folder it runs from.
# Usage: bash tools/probe-exec-listing.sh            (run from the project folder)
#        bash tools/probe-exec-listing.sh --docker   (the same inside a Linux container)
set -euo pipefail

if [ "${1:-}" = "--docker" ]; then
  command -v docker > /dev/null || { echo "probe-exec-listing: docker is not available" >&2; exit 2; }
  exec docker run --rm -v "$PWD/tools/probe-exec-listing.sh:/probe.sh:ro" -w /root debian:stable-slim bash /probe.sh
fi
[ $# -eq 0 ] || { echo "usage: probe-exec-listing.sh [--docker]" >&2; exit 2; }

mkdir -p .vbw/runtime/scratch/probe-exec-listing
cd .vbw/runtime/scratch/probe-exec-listing
touch -t 202001010000 .ref

fresh_tree() {
  rm -rf t
  mkdir -p t/bin t/run
  printf '#!/bin/sh\necho hello\n' > t/bin/greet.sh
  chmod +x t/bin/greet.sh
  printf './bin/greet.sh > /dev/null\n' > t/run/runner.sh
  printf 'ls bin > /dev/null\n' > t/run/ls.sh
  printf 'for f in bin/*; do : ; done\n' > t/run/glob.sh
  printf 'find bin > /dev/null\n' > t/run/find.sh
  printf './bin/greet.sh > /dev/null\nls bin > /dev/null\n' > t/run/both.sh
  reset
}
reset() {
  touch -a -t 200101010000 t/bin t/bin/greet.sh t/run t/run/*.sh
}
# moved PATH: yes when PATH was accessed after the 2020 reference
moved() {
  if [ -n "$(find "$1" -maxdepth 0 -anewer .ref -print)" ]; then echo yes; else echo no; fi
}
perl_exec() { perl -e 'exec { $ARGV[0] } @ARGV or exit 127' "$@"; }
in_t() { (cd t && "$@") > /dev/null 2>&1 || true; }

fresh_tree; echo "control_none $(moved t/bin)"
fresh_tree; in_t perl_exec ./bin/greet.sh; d_start=$(moved t/bin); f_start=$(moved t/bin/greet.sh)
echo "direct_start $d_start"
fresh_tree; in_t sh run/runner.sh; r_start=$(moved t/bin); echo "runner_start $r_start"
fresh_tree; in_t sh run/runner.sh; reset; in_t sh run/runner.sh; echo "runner_start_again $(moved t/bin)"
fresh_tree; in_t sh bin/greet.sh; echo "shell_start $(moved t/bin)"
fresh_tree; in_t sh run/ls.sh; m_ls=$(moved t/bin); f_ls=$(moved t/bin/greet.sh); echo "test_ls $m_ls"
fresh_tree; in_t sh run/glob.sh; echo "test_glob $(moved t/bin)"
fresh_tree; in_t sh run/find.sh; echo "test_find $(moved t/bin)"
fresh_tree; in_t sh run/both.sh; m_both=$(moved t/bin); f_both=$(moved t/bin/greet.sh); echo "test_ls_and_start $m_both"

echo "platform $(uname -s) $(uname -r)"
echo "file_moved_after_start $f_start"
echo "file_moved_after_ls $f_ls"
alone=no
if [ "$d_start" = yes ] || [ "$r_start" = yes ]; then alone=yes; fi
echo "start_alone_lists $alone"
differ=no
if [ "$d_start" != "$m_both" ] || [ "$f_start" != "$f_both" ]; then differ=yes; fi
echo "marks_differ $differ"
rm -rf t
