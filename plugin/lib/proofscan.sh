#!/usr/bin/env bash
[ -z "${VBW_LOADED_PROOFSCAN:-}" ] || return 0 # load once per process (R299): a later load, after the cd, must not reset PROOFSCAN_TYPED_PWD
VBW_LOADED_PROOFSCAN=1
# The scan of a proof copy (R312, #760): a git-ignored file copied into the clean
# copy can still lead back to the working folder (a Python virtual environment
# whose editable install names the working folder's src is the field case), and
# then a check in the copy reads uncommitted files. After the setup line (or right
# after the copy, with none), the copied ignored paths of each copy are read for
# the working folder's path, in every text file's contents and every link's
# target; a hit stops the command before any check runs.
#
# The working folder is named by its physical path and by the path the calling
# shell typed (its PWD). A match followed by /.vbw (the copy itself, an old proof
# copy) or by more of a longer folder name is no hit; a file holding a NUL byte is
# binary and not judged. A kept copy is read only for the entries changed after
# the slot's last passing scan (the mark scanned, written when a scan passes): the
# entries copied or brought up to date at this claim and the files the setup wrote.
# The test-only VBW_PROOFSCAN_LOG names a file that receives each path read.

# The path the calling shell typed: core.sh read it at the kernel entry (VBW_TYPED_PWD),
# before any cd into the project's physical folder (a command's own or the project search's).
PROOFSCAN_TYPED_PWD=${VBW_TYPED_PWD:-$PWD}

# proofscan_known: the one table of known tools, "LOCKFILE<TAB>SETUP WORDS<TAB>LEFT OUT":
# a committed lock file names the tool, the setup line that rebuilds its
# environment in a copy, and the folder the copy then leaves out. Read by the stop
# message and by vbw init.
proofscan_known() {
  printf 'uv.lock\tuv sync --locked\t.venv\n'
}

# proofscan_tool ROOT: sets PROOFSCAN_SETUP and PROOFSCAN_LEAVE for the first known
# tool whose lock file ROOT commits; returns 1 when none.
proofscan_tool() {
  local lock words leave
  PROOFSCAN_SETUP='' PROOFSCAN_LEAVE=''
  while IFS=$'\t' read -r lock words leave; do
    proofcopy_git -C "$1" ls-files -z --error-unmatch -- "$lock" > /dev/null 2>&1 || continue
    PROOFSCAN_SETUP=$words PROOFSCAN_LEAVE=$leave
    return 0
  done < <(proofscan_known)
  return 1
}

# proofscan_roots: the working folder as named by its physical path, the path
# the calling shell typed and VBW_ROOT, one per line without repeats.
proofscan_roots() {
  local real here rel typed=''
  real=$(cd -P "$VBW_ROOT" 2> /dev/null && pwd -P) || real=$VBW_ROOT
  here=$(cd -P "$PROOFSCAN_TYPED_PWD" 2> /dev/null && pwd -P) || here=''
  case "$here" in
    "$real") typed=$PROOFSCAN_TYPED_PWD ;;
    "$real"/*)
      rel=${here#"$real"}
      case "$PROOFSCAN_TYPED_PWD" in *"$rel") typed=${PROOFSCAN_TYPED_PWD%"$rel"} ;; esac ;;
  esac
  if [ -n "$typed" ] && [ "$(cd -P "$typed" 2> /dev/null && pwd -P)" != "$real" ]; then typed=''; fi
  printf '%s\n%s\n%s\n' "$real" "$typed" "$VBW_ROOT" | awk 'NF && $0 != "/" && !s[$0]++'
}

# proofscan_copy COPY: the copied ignored files of one copy that lead back to the
# working folder, one relative path per line (sorted, no repeats).
proofscan_copy() {
  local copy=$1 d=${1%/*} p pat r args=() newer=() roots
  roots=$(proofscan_roots)
  pat=''
  while IFS= read -r r; do
    pat="$pat${pat:+|}$(printf '%s' "$r" | sed 's/[][\\.*^$(){}?+|]/\\&/g')"
  done <<< "$roots"
  while IFS= read -r -d '' p; do
    case "$p" in -*) p=./$p ;; esac
    args+=("$p")
  done < <(jq -j '(.paths // {}) | keys[] + "\u0000"' "$d/manifest" 2> /dev/null)
  [ ${#args[@]} -gt 0 ] || return 0
  [ ! -f "$d/scanned" ] || newer=(-newercm "$d/scanned")
  (
    cd "$copy" || exit 1
    LC_ALL=C
    export LC_ALL
    if [ -n "${VBW_PROOFSCAN_LOG:-}" ]; then
      find "${args[@]}" \( -type f -o -type l \) ${newer[@]+"${newer[@]}"} -print 2> /dev/null | sed 's|^\./||' >> "$VBW_PROOFSCAN_LOG"
    fi
    {
      # One grep over the file list: a text file (no NUL byte) is read, a match with up to 6 bytes after it.
      find "${args[@]}" -type f ${newer[@]+"${newer[@]}"} -exec grep -IHoE "($pat).{0,6}" {} + 2> /dev/null || true
      # A link's target, as "path:target".
      find "${args[@]}" -type l ${newer[@]+"${newer[@]}"} -exec ls -ldn {} + 2> /dev/null \
        | awk '{ for (i = 0; i < 8; i++) { match($0, /^[^ ]+ +/); $0 = substr($0, RLENGTH + 1) }
                 k = index($0, " -> "); if (k) print substr($0, 1, k - 1) ":" substr($0, k + 4) }' || true
    } | PS_ROOTS=$roots awk '
      BEGIN { n = split(ENVIRON["PS_ROOTS"], R, "\n") }
      {
        best = 0; len = 0
        for (i = 1; i <= n; i++) {
          k = index($0, ":" R[i])
          if (k > 0 && (best == 0 || k < best || (k == best && length(R[i]) > len))) { best = k; len = length(R[i]) }
        }
        if (best == 0) next
        suf = substr($0, best + 1 + len)
        if (suf ~ /^\/\.vbw($|[^A-Za-z0-9_.-])/) next
        if (suf ~ /^[A-Za-z0-9_.+@%~-]/) next
        print substr($0, 1, best - 1)
      }' | sort -u
  )
}

# proofscan_run: scans every copy of PROOF_COPIES. Silent when nothing leads back
# and each copy's mark is written; a hit stops the command (vbw_die, which
# discards the held slots) before any check, with nothing recorded.
proofscan_run() {
  local copy d hits='' h total n shown='' k=0 how
  [ ${#PROOF_COPIES[@]} -gt 0 ] || return 0
  for copy in "${PROOF_COPIES[@]}"; do
    d=${copy%/*}
    # Made before the scan, so a change after it is strictly newer than the mark.
    touch "$d/scan.next" 2> /dev/null && proofcopy_tick "$d/scan.next"
    h=$(proofscan_copy "$copy") || h=''
    [ -z "$h" ] || hits="$hits${hits:+$'\n'}$h"
  done
  if [ -n "$hits" ]; then
    hits=$(printf '%s\n' "$hits" | LC_ALL=C sort -u)
    total=$(printf '%s\n' "$hits" | wc -l | tr -d ' ')
    while IFS= read -r h; do
      [ "$k" -lt 5 ] || break
      shown="$shown"$'\n'"  $h"
      k=$((k + 1))
    done <<< "$hits"
    n=$((total - k))
    [ "$n" -le 0 ] || shown="$shown"$'\n'"  and $n more"
    how="a setup line under ## Commands in .vbw/spec.md that rebuilds the environment in the copy, or the path left out under ## Clean copy (then vbw spec sync)"
    if proofscan_tool "$VBW_ROOT"; then
      how="add '- setup: $PROOFSCAN_SETUP' under ## Commands and list $PROOFSCAN_LEAVE under ## Clean copy in .vbw/spec.md (then vbw spec sync): the setup line rebuilds the environment inside the copy"
    fi
    vbw_die "the proof did not run: $total copied git-ignored file(s) point back to the working folder:$shown"$'\n'"A program that reads such a file in the copy would use your uncommitted files, not the committed code, so the result would not be about what is committed. Two ways out: $how. Nothing was recorded."
  fi
  for copy in "${PROOF_COPIES[@]}"; do
    d=${copy%/*}
    [ ! -f "$d/scan.next" ] || mv "$d/scan.next" "$d/scanned"
  done
}
