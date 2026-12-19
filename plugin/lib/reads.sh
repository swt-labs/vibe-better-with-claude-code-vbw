#!/usr/bin/env bash
[ -z "${VBW_LOADED_READS:-}" ] || return 0 # load once per process (R299)
VBW_LOADED_READS=1
# What a run reads in its own clean copy (docs/proof.md, R166). Before a run
# the access time (atime, the time the system notes when a file is read) of
# every tracked file and folder of the copy, and of the copy's .git file, is
# set back with touch -a to an old date. After it, what moved forward was read:
# a file was opened, a folder was listed, git was used. The copy is a repository
# of its own, and its .git file (the line naming its git folder, in the same
# slot) is what every git command run inside the copy reads first; its HEAD and
# index sit in that git folder, outside the copy's tree, which git run by VBW
# beside the copy (refreshing it, a submodule's copy) also reads, so they would
# tell nothing about the run. Build output a run writes (a file under a folder named
# in PROOFCOPY_BUILD_DIRS, proofcopy.sh) is gone before the next run, which
# starts without it as the first run of a fresh copy does. Any other file a run
# writes remembers that run's read list; a later run in the same copy that
# reads it adds that list to its own.
#
# A read list is whole or there is none: a result must never be reused when its check should
# run again. A walk of the copy that fails (it is made twice), or a search that cannot start,
# fails the unit's reset or collection: its read list is null, and proofreuse.sh runs its
# check again. What that unit wrote is then unknown too, so no later unit in that copy gets a
# read list in this proof (open and lost, below).
#
# Git-ignored folders (node_modules, caches, build trees) are never walked by the tracking
# around a unit, so its cost does not grow with the entries a project ignores (R328). A file
# ignored on its own, beside tracked ones, is walked with them. An ignored folder is no read
# of the unit's; only what a unit writes in it matters, and that is found without a walk. When
# the copy's tracking starts (once per proof) the ignored folders are walked to list every
# folder in them (istat) and the files of the small ones (ifiles: READS_WATCHED files at most,
# the smallest ignored folders first). A unit's collection asks each of these by name, and each
# file units wrote there before (iwritten), whether its modification time moved since the run's
# mark: a file that moved was rewritten in place; a folder that moved had an entry made or
# removed, so it alone is listed, and a folder in it that was not known is walked in full and
# known from then on. When the ignored folders' names take more than READS_PRUNE_BYTES, none is
# left out: the walks go through them all, which costs more and sees every write.
# A file rewritten in place in a larger ignored folder (ibig) is not seen then. Once the units
# of a run are done, one walk of those folders (reads_doubt) looks for a file changed since the
# tracking began that no unit is known to have written and that was read after its change: one
# such file, and no unit that ran in that copy keeps its read list (checks_doubt).
# Limit, where a write is not seen and a later unit that reads the file does not inherit its
# writer's read list: a file that keeps a modification time older than the run (cp -p, tar, a
# file an earlier unit made and this one moved), outside the larger ignored folders. The kept
# copy's refresh (proofcopy.sh) still finds it, and brings the copy back before the next proof.
#
# Per slot a state folder (outside the copy) holds: tracked (the tracked paths,
# a submodule's under its folder, reads_tracked), files and dirs (the
# tracked paths, "./"-prefixed, NUL-separated), kids.json ({kids: folder -> names
# directly in it, files: the tracked file paths}), built (the files under build
# folders the copy was made with, NUL-separated), unbuilt (the build output the
# last reset removed), ready (empty, written last: the first reset completed),
# ref (modification and access time set to the old date plus a day: the
# yardstick "read since" compares with), mark (just before the run started:
# "written since"), moved (every path whose access time moved in the last
# collected run, NUL-separated), wlist (written files, for a full set-back),
# iroots (the ignored folders of the copy and of each submodule's copy, "./"-prefixed; empty
# when their names are too many), iprune (the same as find patterns), istat (every folder in
# them), ibig (the ones too large for ifiles), ifiles (the files in the others, watched by
# name) and iwritten (the files units wrote in them), all NUL-separated, open (a unit began and its collection has not ended well), lost
# (one never did: no read list from then on), written.json ({lists: run id -> read list, files: path -> [run id]}) and
# runid (the last run id given).

# The kept build folders (buildkeep.sh, R339) are left out of every walk and of the write
# tracking around a unit: STATE/kept ("DIR\0BASE\0" each, made at the copy's first reset) names
# them, and the dep-info files Cargo writes in them take the tracking's place (reads_depinfo).

# The old date, for touch -t (local time): a set-back time is a day before the
# yardstick file (READS_OLD_DAY) that "read since" is compared with.
READS_OLD=200001010000
READS_OLD_DAY=200001020000

# The most files in ignored folders that each unit's collection asks by name whether they were
# rewritten: about 20 ms per 1,000 on a Mac at load 25 (2026-12-11), so 40 ms a unit at most.
READS_WATCHED=2000
# The most bytes the ignored folders' names may take in the walks' command line, where macOS
# allows 1 MB for all the words and the environment.
READS_PRUNE_BYTES=65536

# reads_probe DIR: the start-of-proof test of the file system DIR is on. A
# file's access time is set back and must stay behind the yardstick; reading
# the file and listing a folder must then move it past it. The same comparison
# (find -anewer) the collector uses, so the probe proves what the proof relies on.
# A copy of a file must move it too, made with cp and with cat into a file: where
# the file system copies by a copy-on-write clone (btrfs, XFS with reflink), the
# data is shared and never read, so the source's access time stays, and a run that
# copies a tracked file (a test copying a fixture) would not have it on its list.
# Nothing is reused there either; the message says which test failed.
reads_probe() {
  local p ok=0
  p=$(mktemp -d "$1/probe.XXXXXX" 2> /dev/null) || ok=1
  if [ "$ok" -eq 0 ]; then
    mkdir "$p/d" 2> /dev/null && printf 'x\n' > "$p/d/f" 2> /dev/null || ok=1
    : > "$p/ref" && touch -t "$READS_OLD_DAY" "$p/ref" 2> /dev/null || ok=1
    touch -a -t "$READS_OLD" "$p/d/f" "$p/d" 2> /dev/null || ok=1
    # Each set-back must have taken: the yardstick and both access times are years old. Asked by age,
    # never by comparing with a file made a moment before, whose time can be equal on a fast machine
    # (2.0.37 CI, Linux).
    [ "$ok" -ne 0 ] || [ -n "$(find "$p/ref" -maxdepth 0 -mtime +1000 2> /dev/null)" ] || ok=1
    [ "$ok" -ne 0 ] || [ "$(find "$p/d/f" "$p/d" -maxdepth 0 -atime +1000 2> /dev/null | wc -l | tr -d ' ')" = 2 ] || ok=1
    if [ "$ok" -eq 0 ]; then
      cat "$p/d/f" > /dev/null 2>&1
      [ -n "$(find "$p/d/f" -maxdepth 0 -anewer "$p/ref" 2> /dev/null)" ] || ok=1
      ls "$p/d" > /dev/null 2>&1
      [ -n "$(find "$p/d" -maxdepth 0 -anewer "$p/ref" 2> /dev/null)" ] || ok=1
    fi
    # 64 KiB, so that the copy takes the way an ordinary file's would, not a tiny file's.
    [ "$ok" -ne 0 ] || head -c 65536 /dev/zero > "$p/d/g" 2> /dev/null || ok=1
    if [ "$ok" -eq 0 ]; then
      touch -a -t "$READS_OLD" "$p/d/g" 2> /dev/null && cp "$p/d/g" "$p/c1" 2> /dev/null \
        && [ -n "$(find "$p/d/g" -maxdepth 0 -anewer "$p/ref" 2> /dev/null)" ] || ok=2
    fi
    if [ "$ok" -eq 0 ]; then
      touch -a -t "$READS_OLD" "$p/d/g" 2> /dev/null && cat "$p/d/g" > "$p/c2" 2> /dev/null \
        && [ -n "$(find "$p/d/g" -maxdepth 0 -anewer "$p/ref" 2> /dev/null)" ] || ok=2
    fi
  fi
  [ -z "${p:-}" ] || { chmod -R u+rwx "$p" 2> /dev/null; rm -rf "$p"; }
  case "$ok" in
    0) return 0 ;;
    2) printf 'this file system does not record a copied file as read\n' >&2 ;;
    *) printf 'this file system does not record which files are read\n' >&2 ;;
  esac
  return 1
}

# reads_probe_once DIR: reads_probe's answer for DIR, asked once per vbw process: READS_PROBE_RC is
# its status and READS_PROBE_MSG what it said. Call it in the current shell, never in $(...), so
# the answer stays for the step after it (R326: vbw prove asks once, proofcauses_find reads it).
reads_probe_once() {
  if [ "${READS_PROBED:-}" != "$1" ]; then
    # shellcheck disable=SC2034  # read by proofcauses.sh
    READS_PROBE_RC=0
    # shellcheck disable=SC2034  # read by proofcauses.sh
    READS_PROBE_MSG=$(reads_probe "$1" 2>&1) || READS_PROBE_RC=$?
    READS_PROBED=$1
  fi
  return 0
}

# reads_mark FILE SECONDS [NOW]: set FILE's modification time to SECONDS before NOW (now
# by default, in epoch seconds). The stamp is written and read in UTC: a local stamp in the
# hour a clock change repeats names two moments, and touch may take the wrong one, an hour
# early or late, so every read of a run would look older or newer than its mark.
reads_mark() {
  local e=$(( ${3:-$(date +%s)} - $2 )) stamp
  stamp=$(TZ=UTC0 date -r "$e" +%Y%m%d%H%M.%S 2> /dev/null || TZ=UTC0 date -d "@$e" +%Y%m%d%H%M.%S) || return 1
  TZ=UTC0 touch -t "$stamp" "$1"
}

# reads_touch LIST COPY: set back the access time of each path in LIST (NUL-
# separated, relative to COPY). Links themselves, never what they point to;
# a path that is gone is skipped.
reads_touch() {
  (cd "$2" && xargs -0 -r touch -h -a -t "$READS_OLD" -- < "$1") 2> /dev/null || true
}

# reads_subsecond DIR: whether the file system DIR is on tells the order of files made
# a moment apart (times finer than a second): three files made one after the other must
# come out in that order. A file system whose times are whole seconds cannot (it would
# take two second changes within a few milliseconds).
reads_subsecond() {
  local d=$1
  for _ in 1 2 3 4 5; do
    : > "$d/subsec.a" && : > "$d/subsec.b" && : > "$d/subsec.c" || break
    if [ -n "$(find "$d/subsec.b" -maxdepth 0 -newer "$d/subsec.a" 2> /dev/null)" ] \
      && [ -n "$(find "$d/subsec.c" -maxdepth 0 -newer "$d/subsec.b" 2> /dev/null)" ]; then
      rm -f "$d/subsec.a" "$d/subsec.b" "$d/subsec.c"
      return 0
    fi
  done
  rm -f "$d/subsec.a" "$d/subsec.b" "$d/subsec.c"
  return 1
}

# reads_built COPY [KEPT]: the files under a build folder (PROOFCOPY_BUILD_DIRS) in COPY,
# "./"-prefixed and NUL-separated, .git left out: called when the copy was just made,
# it names the build output the copy came with (tracked, or inside an ignored folder
# brought in whole, such as a virtual environment), which no run made.
reads_built() {
  local n a=() k=(-path ./.git) p
  for n in $PROOFCOPY_BUILD_DIRS; do
    [ ${#a[@]} -eq 0 ] || a+=(-o)
    a+=(-path "*/$n/*")
  done
  [ ${#a[@]} -gt 0 ] || return 0
  # A kept build folder is left between units, so it is none of the build output a reset removes.
  # With KEPT (buildkeep_dirs COPY, already written) git is not asked a second time (R326).
  if [ -n "${2:-}" ]; then
    while IFS= read -r -d '' p && IFS= read -r -d '' n; do k+=(-o -path "./$(reads_glob "$p")"); done < "$2"
  else
    # shellcheck source=buildkeep.sh
    . "$VBW_LIB/buildkeep.sh"
    while IFS= read -r -d '' p; do k+=(-o -path "./$(reads_glob "$p")"); done < <(buildkeep_paths "$1")
  fi
  (cd "$1" && find . \( "${k[@]}" \) -prune -o -type f \( ${a[@]+"${a[@]}"} \) -print0)
}

# reads_glob TEXT: TEXT with the characters of a find -path pattern escaped.
reads_glob() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\*/\\*}
  s=${s//\?/\\?}
  s=${s//\[/\\[}
  printf '%s' "$s"
}

# reads_kept STATE: the kept build folders of STATE/kept, "DIR\0" each (none without the file).
reads_kept() {
  [ -f "$1/kept" ] || return 0
  jq -Rsj '(split("\u0000")[:-1]) as $a | range(0; $a | length; 2) | $a[.] + "\u0000"' < "$1/kept"
}

# reads_unbuild COPY STATE: remove from COPY the build output earlier runs wrote: each
# file of written.json under a build folder that the copy was not made with (built),
# then the folders that held only such files, deepest first. written.json forgets
# them, and every read list no remaining file carries. A run reading build output
# reads what it made itself, so no read list passes from run to run through it. A kept build
# folder (STATE/kept) is never walked (reads_prune), so written.json holds no file of it and
# it stays between units.
reads_unbuild() {
  local copy=$1 st=$2
  jq -j --rawfile b "$st/built" --arg names "$PROOFCOPY_BUILD_DIRS" '
    ($names | split(" ") | map(select(length > 0) | {key: ., value: true}) | from_entries) as $bn
    | [.files | keys[] | select(split("/")[:-1] | any(.[]; $bn[.]))] as $c
    | if ($c | length) == 0 then empty
      else ($b | split("\u0000") | map(select(length > 0) | sub("^\\./"; "") | {key: ., value: true}) | from_entries) as $made
        | $c[] | select($made[.] | not) | "./" + . + "\u0000" end' "$st/written.json" > "$st/unbuilt" || return 1
  [ -s "$st/unbuilt" ] || return 0
  (cd "$copy" && xargs -0 rm -f -- < "$st/unbuilt") || return 1
  # rmdir leaves every folder that still holds something.
  jq -Rs -j --arg names "$PROOFCOPY_BUILD_DIRS" '
    ($names | split(" ") | map(select(length > 0) | {key: ., value: true}) | from_entries) as $bn
    | [split("\u0000")[] | select(length > 0) | sub("^\\./"; "") | split("/") | . as $p
       | range(1; length) | $p[:.] | select(any(.[]; $bn[.])) | join("/")]
    | unique | sort_by(-(split("/") | length))[] | "./" + . + "\u0000"' "$st/unbuilt" \
    | (cd "$copy" && xargs -0 rmdir -- 2> /dev/null) || true
  jq -c --rawfile u "$st/unbuilt" '
    ($u | split("\u0000") | map(select(length > 0) | sub("^\\./"; "") | {key: ., value: true}) | from_entries) as $gone
    | .files |= with_entries(select($gone[.key] | not))
    | ([.files[][]] | map({key: ., value: true}) | from_entries) as $ids
    | .lists |= with_entries(select($ids[.key]))' "$st/written.json" > "$st/written.tmp" && mv "$st/written.tmp" "$st/written.json"
}

# reads_traces COPY DIR [TEST...]: the build-script outputs under the kept build folder DIR of COPY,
# NUL-separated, relative to COPY, that pass the find TESTs. A package's output is its trace (R366):
# Cargo opens it on every build or test whose crate graph includes the package, fresh or not, and on
# no other (D944, D959). Up to cargo 1.94 it is build/PKG-HASH/output; from 1.100 (the new build-dir
# layout) build/PKG/HASH/run/stdout.
reads_traces() {
  local copy=$1 d=$2
  shift 2
  (cd "$copy" && find "$d" -type f \( -path '*/build/*/output' -o -path '*/build/*/*/run/stdout' \) "$@" -print0)
}

# reads_trace_reset COPY STATE: set back the access time of every trace of every kept build folder
# (STATE/kept), listed once per copy beside the other set-backs, and check that it took: fails when a
# trace still looks read (the unit then has no read list, as for any set-back that fails).
reads_trace_reset() {
  local copy=$1 st=$2 d b
  [ -f "$st/kept" ] || return 0
  : > "$st/traces" || return 1
  while IFS= read -r -d '' d && IFS= read -r -d '' b; do
    [ -d "$copy/$d" ] || continue
    reads_traces "$copy" "$d" >> "$st/traces" || return 1
  done < "$st/kept"
  [ -s "$st/traces" ] || return 0
  (cd "$copy" && xargs -0 -r touch -h -a -t "$READS_OLD" -- < "$st/traces") 2> /dev/null || return 1
  [ -z "$(reads_names "$copy" "$st/traces" 1 "-maxdepth 0" -anewer "$st/ref" | tr '\0' '\n')" ] || return 1
}

# reads_reset COPY STATE: before a run (STATE absolute). The first call also
# records the copy's tracked files and folders (they never change: the copy is
# a detached checkout) and the build output it was made with. Each call first
# removes the build output earlier runs wrote (reads_unbuild). "Written by
# the run" means newer than the mark: 2 seconds back (whole-second file
# systems), but never before the copy's first reset. A file the previous run
# wrote just before may be taken for this run's, and then carries both lists.
reads_reset() {
  local copy=$1 st=$2 slack=2 sec exact=true early
  mkdir -p "$st" || return 1
  # A unit before this one was never collected: what it wrote in the copy is unknown.
  [ ! -e "$st/open" ] || : > "$st/lost" || return 1
  : > "$st/open" || return 1
  if [ ! -f "$st/ready" ]; then
    # The copy was just made. On a file system with whole-second times, wait for the next whole
    # second, so that no file of it can look written by the first run; with finer times the
    # marks below are exact and nothing waits.
    if ! reads_subsecond "$st"; then
      sec=$(date +%s)
      while [ "$(date +%s)" = "$sec" ]; do sleep 0.05; done
      exact=false
    fi
    slack=0
    : > "$st/mark0" || return 1
    [ "$exact" = true ] || reads_mark "$st/mark0" 0 || return 1
    # A copy's .git is a file naming its git folder (gitrepository-layout): the collection's sign of git use.
    [ -f "$copy/.git" ] || return 1
    reads_tracked "$copy" > "$st/tracked" || return 1
    jq -Rs -j '
      (split("\u0000") | map(select(length > 0))) as $f
      | ($f[] | "./" + . + "\u0000")' "$st/tracked" > "$st/files" || return 1
    jq -Rs -j '
      (split("\u0000") | map(select(length > 0))) as $f
      | ([$f[] | split("/") | . as $p | range(1; length) | $p[:.] | join("/")] | unique | map("./" + .)) as $d
      | ("." , $d[]) + "\u0000"' "$st/tracked" > "$st/dirs" || return 1
    reads_kids "$st/files" > "$st/kids.json" || return 1
    # shellcheck source=buildkeep.sh
    . "$VBW_LIB/buildkeep.sh"
    buildkeep_dirs "$copy" > "$st/kept" || return 1
    reads_built "$copy" "$st/kept" > "$st/built" || return 1
    reads_ignored "$copy" "$st" > "$st/iroots" || return 1
    reads_watch "$copy" "$st" || return 1
    : > "$st/ready" || return 1
  fi
  [ -f "$st/written.json" ] || printf '{"lists":{},"files":{}}\n' > "$st/written.json"
  reads_unbuild "$copy" "$st" || return 1
  : > "$st/ref" && touch -t "$READS_OLD_DAY" "$st/ref" || return 1
  : > "$st/mark" || return 1
  [ "$slack" -eq 0 ] && [ "$exact" = true ] || reads_mark "$st/mark" "$slack" || return 1
  # Never earlier than the first mark: nothing made with the copy is a write.
  # Asked of find: bash 3.2's -nt compares whole seconds.
  early=$(find "$st/mark0" -maxdepth 0 -newer "$st/mark") || return 1
  [ -z "$early" ] || touch -r "$st/mark0" "$st/mark" || return 1
  # A run moves the access time of only what it read, and its collection left those paths
  # (moved: files read, folders listed, written files opened): the next reset sets back just
  # them. Without that list (the copy's first run, or a run that was never collected) every
  # tracked file and every written file is set back. The folders always are: the collection
  # itself lists them (find) after it took the list of those that moved.
  if [ -f "$st/moved" ]; then
    reads_touch "$st/moved" "$copy"
    rm -f "$st/moved"
  else
    jq -j '.files | keys[] | "./" + . + "\u0000"' "$st/written.json" > "$st/wlist" || return 1
    reads_touch "$st/files" "$copy"
    reads_touch "$st/wlist" "$copy"
  fi
  reads_touch "$st/dirs" "$copy"
  touch -a -t "$READS_OLD" "$copy/.git" 2> /dev/null || return 1
  reads_subgits "$copy" | xargs -0 -r touch -a -t "$READS_OLD" 2> /dev/null || return 1
  reads_trace_reset "$copy" "$st" || return 1
}

# reads_ignored COPY: the wholly git-ignored folders of the copy, each "./"-prefixed and NUL-
# terminated, less .git and .vbw: git names each as one path ending in "/", without going
# into it. A checked-out submodule's (vbw_subs) are listed by its own repository.
reads_ignored() {
  local p
  # The kept build folders (STATE/kept) are none of them: their dep-info replaces the tracking.
  git -C "$1" ls-files -z --others --ignored --exclude-standard --directory | jq -Rj --rawfile kp "$2/kept" '
    ($kp | split("\u0000")[:-1]) as $ka | [range(0; $ka | length; 2) | $ka[.]] as $kd
    | split("\u0000")[] | select(endswith("/")) | rtrimstr("/")
    | select(. != ".git" and . != ".vbw" and (startswith(".git/") or startswith(".vbw/") | not))
    | select(. as $f | $kd | index($f) | not)
    | "./" + . + "\u0000"' || return 1
  while IFS= read -r -d '' p; do
    [ -e "$1/$p/.git" ] || continue
    git -C "$1/$p" ls-files -z --others --ignored --exclude-standard --directory | jq -Rj --arg p "$p" '
      split("\u0000")[] | select(endswith("/")) | rtrimstr("/") | select(. != ".git" and (startswith(".git/") | not))
      | "./" + $p + "/" + . + "\u0000"' || return 1
  done < <(vbw_subs)
}

# reads_watch COPY STATE: once per copy, from STATE/iroots: iprune, istat, ifiles, ibig and an
# empty iwritten (see the header). Fails when a walk does: no unit has run yet, so each must be whole.
reads_watch() {
  local copy=$1 st=$2 n
  # Each is a pattern of find -path, so the glob characters of a name are escaped.
  jq -Rj --argjson max "$READS_PRUNE_BYTES" '[split("\u0000")[] | select(length > 0) | gsub("(?<c>[\\\\*?\\[])"; "\\\(.c)") + "\u0000"]
    | if (map(utf8bytelength) | add // 0) > $max then empty else .[] end' "$st/iroots" > "$st/iprune" || return 1
  [ -s "$st/iprune" ] || : > "$st/iroots" || return 1
  : > "$st/iwritten" && : > "$st/ibig" || return 1
  reads_names "$copy" "$st/iroots" 1 "-type d" > "$st/istat" || return 1
  reads_names "$copy" "$st/iroots" 1 "-type f" > "$st/ifiles" || return 1
  n=$(LC_ALL=C tr -dc '\000' < "$st/ifiles" | wc -c) || return 1
  [ "$n" -gt "$READS_WATCHED" ] || return 0
  # Too many: the files of the smallest folders only. The walk named the files folder by
  # folder, in the folders' own order, so one pass counts each folder's.
  jq -Rj --rawfile r "$st/iroots" --argjson max "$READS_WATCHED" '
    ($r | split("\u0000")[:-1]) as $roots | ($roots | map(. + "/")) as $in | ($roots | length) as $len
    | (reduce split("\u0000")[:-1][] as $p ({i: 0, n: ($roots | map(0))};
        until(.i == $len or (.i as $i | $p | startswith($in[$i])); .i += 1)
        | if .i < $len then .n[.i] += 1 else . end) | .n) as $n
    | foreach ([range($len)] | sort_by($n[.]))[] as $k (0; . + $n[$k]; select(. <= $max) | $roots[$k] + "\u0000")' \
    "$st/ifiles" > "$st/ismall" || return 1
  jq -Rj --rawfile s "$st/ismall" '($s | split("\u0000") | map({key: ., value: true}) | from_entries) as $small
    | split("\u0000")[] | select(length > 0 and ($small[.] | not)) | . + "\u0000"' "$st/iroots" > "$st/ibig" || return 1
  reads_names "$copy" "$st/ismall" 1 "-type f" > "$st/ifiles"
}

# reads_doubt COPY STATE: once the units that ran in COPY are done: success when a file of the
# larger ignored folders (STATE/ibig) was changed since the tracking began, no unit is known to
# have written it, and it was read after its change, or when that cannot be told. Changed by its
# change time, which no tool sets back.
reads_doubt() {
  local copy=$1 st=$2
  [ -s "$st/ibig" ] || return 1
  reads_names "$copy" "$st/ibig" 1 "-type f" -newercm "$st/mark0" > "$st/ilate" || return 0
  [ -s "$st/ilate" ] || return 1
  jq -Rj --rawfile k "$st/iwritten" '($k | split("\u0000") | map({key: ., value: true}) | from_entries) as $known
    | split("\u0000")[] | select(length > 0 and ($known[.] | not)) | . + "\u0000"' "$st/ilate" > "$st/iunseen" || return 0
  [ -s "$st/iunseen" ] || return 1
  # Each is asked by itself, so more than a unit's watched files are a doubt unasked.
  [ "$(LC_ALL=C tr -dc '\000' < "$st/iunseen" | wc -c)" -le "$READS_WATCHED" ] || return 0
  # Read after its change: its access time is newer than its own modification time.
  # shellcheck disable=SC2016 # the inner shell's own words
  (cd "$copy" && xargs -0 -r sh -c 'for f; do find "$f" -neweram "$f" || exit 1; done' sh < "$st/iunseen") > "$st/iread" 2> /dev/null || return 0
  [ -s "$st/iread" ]
}

# reads_names COPY LIST LIMIT TESTS [TEST FILE]: find on the paths of LIST (NUL-separated,
# relative to COPY) with TESTS (find's words, none holding a space) and then TEST FILE; prints
# what it finds, NUL-separated. Fails when a find ends with LIMIT or more: 1 for a search that
# must be whole, 126 (it could not start, or was killed) where a path of LIST may be gone.
reads_names() {
  # shellcheck disable=SC2016 # the inner shell's own words
  (cd "$1" && xargs -0 -r -s 120000 sh -c 'k=$1 e=$2 t=$3 f=$4; shift 4
    find "$@" $e ${t:+"$t" "$f"} -print0; [ "$?" -lt "$k" ]' sh "$3" "$4" "${5:-}" "${6:-}" < "$2") 2> /dev/null
}

# reads_prune STATE: sets READS_PRUNE, the find test that stops at .git and at every ignored
# folder (STATE/iprune).
reads_prune() {
  local r a=()
  while IFS= read -r -d '' r; do a+=(-o -path "$r"); done < "$1/iprune" || return 1
  # The kept build folders are never walked, whatever the ignored folders' names take.
  while IFS= read -r -d '' r; do a+=(-o -path "./$(reads_glob "$r")"); done < <(reads_kept "$1")
  READS_PRUNE=(-path ./.git)
  # Only a folder is compared with them: most of what is walked is files.
  [ ${#a[@]} -eq 0 ] || READS_PRUNE+=(-o -type d '(' "${a[@]:1}" ')')
}

# reads_walk COPY OUT TEST...: what passes TEST in the copy, less READS_PRUNE, NUL-separated,
# into OUT. A walk that fails (a file gone while it ran) is made once more, then it fails; the
# second finds the folders the first listed as listed: more is read by it, never less.
reads_walk() {
  local copy=$1 out=$2
  shift 2
  for _ in 1 2; do
    if (cd "$copy" && find . \( ${READS_PRUNE[@]+"${READS_PRUNE[@]}"} \) -prune -o "$@" -print0) > "$out" 2> /dev/null; then return 0; fi
  done
  return 1
}

# reads_ignored_new COPY STATE: after a run, the files it wrote inside the ignored folders,
# "./"-prefixed and NUL-separated, into STATE/inew, found by name (see the header); added to
# STATE/iwritten, and the folders the run made to STATE/istat.
reads_ignored_new() {
  local copy=$1 st=$2 m=$2/mark
  : > "$st/inew" || return 1
  [ -s "$st/istat" ] || return 0
  cat "$st/istat" "$st/ifiles" "$st/iwritten" > "$st/inames" || return 1
  reads_names "$copy" "$st/inames" 126 "-maxdepth 0" -newer "$m" > "$st/ichanged" || return 1
  [ -s "$st/ichanged" ] || return 0
  # The files rewritten, and the files made in a changed folder.
  reads_names "$copy" "$st/ichanged" 126 "-maxdepth 0 -type f" >> "$st/inew" || return 1
  reads_names "$copy" "$st/ichanged" 126 "-maxdepth 0 -type d" > "$st/ichd" || return 1
  if [ -s "$st/ichd" ]; then
    reads_names "$copy" "$st/ichd" 1 "-mindepth 1 -maxdepth 1 -type f" -newer "$m" >> "$st/inew" || return 1
    reads_names "$copy" "$st/ichd" 1 "-mindepth 1 -maxdepth 1 -type d" -newer "$m" > "$st/icand" || return 1
    # A folder it did not know is walked in full, and known from then on.
    jq -Rj --rawfile k "$st/istat" '
      ($k | split("\u0000") | map({key: ., value: true}) | from_entries) as $known
      | split("\u0000")[] | select(length > 0 and ($known[.] | not)) | . + "\u0000"' "$st/icand" > "$st/ifresh" || return 1
    if [ -s "$st/ifresh" ]; then
      reads_names "$copy" "$st/ifresh" 1 "-type f" -newer "$m" >> "$st/inew" || return 1
      reads_names "$copy" "$st/ifresh" 1 "-type d" >> "$st/istat" || return 1
      LC_ALL=C sort -zu "$st/istat" > "$st/istat.tmp" && mv "$st/istat.tmp" "$st/istat" || return 1
    fi
  fi
  if [ -s "$st/inew" ]; then
    LC_ALL=C sort -zu "$st/inew" > "$st/inew.tmp" && mv "$st/inew.tmp" "$st/inew" || return 1
    cat "$st/inew" >> "$st/iwritten" && LC_ALL=C sort -zu "$st/iwritten" > "$st/iwritten.tmp" && mv "$st/iwritten.tmp" "$st/iwritten" || return 1
  fi
}

# reads_tracked COPY: the copy's tracked paths, NUL-separated, each checked-out
# submodule's (vbw_subs, a repository of its own in the copy, lib/proofcopy.sh)
# under its folder.
reads_tracked() {
  local p
  git -C "$1" ls-files -z || return 1
  while IFS= read -r -d '' p; do
    [ -e "$1/$p/.git" ] || continue
    git -C "$1/$p" ls-files -z | jq -Rj --arg p "$p" 'split("\u0000")[] | select(length > 0) | $p + "/" + . + "\u0000"' || return 1
  done < <(vbw_subs)
}

# reads_subgits COPY: the .git file of each submodule's copy in the copy,
# NUL-separated: git used there is git use as much as in the copy itself.
reads_subgits() {
  local p
  while IFS= read -r -d '' p; do
    [ ! -f "$1/$p/.git" ] || vbw_out '%s\0' "$1/$p/.git"
  done < <(vbw_subs)
}

# reads_kids FILES: what a collection needs to know of the tracked paths in FILES (NUL-
# separated), as one JSON object {kids, files}: kids maps each folder (the empty text for
# the top) to the names directly in it, files holds every tracked file path.
reads_kids() {
  jq -Rs -c '
    def strip: if . == "." then "" else sub("^\\./"; "") end;
    (split("\u0000") | map(select(length > 0) | strip)) as $f
    | {kids: ([$f[] | split("/") as $p | range(0; $p | length) | {k: ($p[:.] | join("/")), v: $p[.]}]
        | group_by(.k) | map({key: .[0].k, value: (map(.v) | unique)}) | from_entries),
       files: ([$f[] | {key: ., value: true}] | from_entries)}' "$1"
}

# reads_program_dir COPY PROGRAM: the folder, relative to COPY ("." for the top), that
# holds PROGRAM when PROGRAM is a file inside COPY: resolved from the name by path
# (a name with a slash, from the copy, where a unit runs) or by PATH lookup. Nothing
# printed (and 1) for a program outside the copy or none. R226: the system notes the
# folder of a file as listed on the first exec of a new file by its path (measured on
# macOS, 2026-10-30; Linux notes nothing), which is no read of the test's.
reads_program_dir() {
  local copy=$1 prog=${2:-} f d root rel
  [ -n "$prog" ] || return 1
  case "$prog" in
    */*) f=$prog ;;
    *) f=$(cd "$copy" && command -v -- "$prog" 2> /dev/null) || return 1 ;;
  esac
  case "$f" in /*) ;; *) f=$copy/$f ;; esac
  [ -f "$f" ] || return 1
  d=$(cd "${f%/*}" 2> /dev/null && pwd -P 2> /dev/null) || return 1
  root=$(cd "$copy" 2> /dev/null && pwd -P 2> /dev/null) || return 1
  case "$d" in
    "$root") rel=. ;;
    "$root"/*) rel=${d#"$root"/} ;;
    *) return 1 ;;
  esac
  reads_start_only "$f" || return 1
  printf '%s\n' "$rel"
}

# reads_start_only FILE: success when FILE is a short text script that provably lists
# nothing: every line is blank, a comment, or a plain echo, printf, true, false, exit,
# set or : with no $ (an unquoted variable can hold a glob), glob, pipe, list or
# substitution, run by /bin/sh or /bin/bash (a script with no #! line is run by a shell
# too; another program may list whatever the lines say). On macOS the start of a script marks its folder as listed, and that mark cannot be told from a listing
# the script asks for itself (R330, D810), so the folder is left off the read list
# only for a script that cannot list; any other script keeps its folder.
reads_start_only() {
  local f=$1 line first n=0
  [ -f "$f" ] && [ -r "$f" ] || return 1
  [ "$(wc -c < "$f" 2> /dev/null | tr -d ' ')" -le 4096 ] 2> /dev/null || return 1
  [ -z "$(tr -d '\n\t -~' < "$f" 2> /dev/null | head -c 1)" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line#"${line%%[![:space:]]*}"}
    case "$line" in
      '#!/bin/sh' | '#!/bin/bash') continue ;;
      '#!'*) return 1 ;;
      "" | "#"*) continue ;;
    esac
    n=$((n + 1))
    case "$line" in
      *'$'* | *'`'* | *'('* | *'*'* | *'?'* | *'['* | *'|'* | *';'* | *'&'* | *'<'* | *'>'* | *'~'* | *'{'* | *'\'*) return 1 ;;
    esac
    first=${line%%[[:space:]]*}
    case "$first" in
      echo | printf | true | false | exit | set | :) ;;
      *) return 1 ;;
    esac
  done < "$f"
  [ "$n" -gt 0 ]
}

# reads_depinfo COPY STATE: what the kept build folders (STATE/kept) vouch for, as one JSON
# object {files, git}: the tracked files of COPY that the build read, and whether it read the
# project through git. Cargo decides what to rebuild by file dates and opens an unchanged source
# never, so a run's own reads miss it; rustc's dep-info does name it. Every path a dep-info file
# (*.d, makefile form: "TARGET: SOURCE...", a space in a name escaped with a backslash) or a
# build script's output (cargo:rerun-if-changed=) names is judged the same way: a relative one is
# made absolute first (a .d source from the folder of the Cargo.toml that named the build
# folder, a rerun-if-changed path from each package folder of its script), '.' and '..' folded;
# then, in this order:
#   - under the copy's git folder (either spelling), or inside the copy with a .git part: a git
#     read ({git: true}). It comes first because a result that depends on the commit (HEAD,
#     index, refs) must never be reused after the commit moved: a dropped git path would let it;
#   - inside the copy: a read of that tracked file, or of every tracked file under that folder
#     (the copy's root included); nothing when it names no tracked file;
#   - anywhere else: left out (a path outside the project is no read of it).
# Also named: every tracked file of the package (the folder of the nearest tracked Cargo.toml)
# of a source named by a build script's dep-info (build/*/build_script_build-*.d): the script may
# read any file of it.
# Counted per package (R366): a package with a build script is the package whose script's dep-info
# names its files; its trace is the script's output (reads_traces), set back before each unit, so
# only a unit whose own run moved it gets that package's dep-info sources, package files and
# rerun-if-changed reads (a git read included). A package with no build script is counted by every
# unit. A package whose script left no output is counted by every unit too, with the reason
# {why: "no build-script output", pkg}; a git read that came from a package's build is named in
# git_by. Fails, so that no read list is vouched for, when a dep-info file or a build script's
# output cannot be read or parsed, or the copy's .git is missing, unreadable or empty.
reads_depinfo() {
  local copy=$1 st=$2 d b root all='{"files":[],"git":false}' gl gp line=
  root=$(cd "$copy" 2> /dev/null && pwd -P 2> /dev/null) || return 1
  [ -f "$st/kept" ] || { printf '{"files":[],"git":false}\n'; return 0; }
  # The copy's git folder, in both spellings (through the copy's own path, and its real path:
  # what git rev-parse --git-dir prints). Read once per collection; fails when .git cannot be read.
  if [ -d "$copy/.git" ]; then gl=$copy/.git; gp=$root/.git
  else
    { read -r line < "$copy/.git"; } 2> /dev/null || [ -n "$line" ] || return 1
    line=${line#gitdir: }
    [ -n "$line" ] || return 1
    case $line in /*) gl=$line ;; *) gl=$copy/$line ;; esac
    gl=$(cd "$gl" 2> /dev/null && pwd) || return 1
    gp=$(cd "$gl" 2> /dev/null && pwd -P 2> /dev/null) || return 1
  fi
  while IFS= read -r -d '' d && IFS= read -r -d '' b; do
    [ -d "$copy/$d" ] || continue
    # The traces this unit's run moved, before anything below reads them (R366).
    reads_traces "$copy" "$d" -anewer "$st/ref" > "$st/dep.m" || return 1
    (cd "$copy" && find "$d" -type f -name '*.d' -print0) > "$st/dep.l" || return 1
    # shellcheck disable=SC2016 # the inner shell's own words
    (cd "$copy" && xargs -0 -r sh -c 'for f; do printf "@@D %s\n" "$f"; cat "$f" || exit 1; printf "\n"; done' sh) < "$st/dep.l" > "$st/dep.d" 2> /dev/null || return 1
    reads_traces "$copy" "$d" > "$st/dep.l" || return 1
    # shellcheck disable=SC2016 # the inner shell's own words
    (cd "$copy" && xargs -0 -r sh -c 'for f; do printf "@@O %s\n" "$f"; cat "$f" || exit 1; printf "\n"; done' sh) < "$st/dep.l" > "$st/dep.o" 2> /dev/null || return 1
    all=$(printf '%s\n' "$all" | jq -c --rawfile dd "$st/dep.d" --rawfile oo "$st/dep.o" --rawfile mm "$st/dep.m" --slurpfile k "$st/kids.json" --arg base "$b" --arg c1 "$copy" --arg c2 "$root" --arg gl "$gl" --arg gp "$gp" '
      def anorm: split("/") | reduce .[] as $s ([]; if $s == "" or $s == "." then . elif $s == ".." then .[:-1] else . + [$s] end) | "/" + join("/");
      def under($p): . == $p or startswith($p + "/");
      def tail($p): if . == $p then "" else .[($p | length) + 1:] end;
      ($c1 | anorm) as $a1 | ($c2 | anorm) as $a2 | ($gl | anorm) as $g1 | ($gp | anorm) as $g2
      | def judge($from): (if startswith("/") then . else $a1 + "/" + $from + "/" + . end) | anorm
          | if under($g1) or under($g2) then {git: true}
            elif under($a1) then {rel: tail($a1)} elif under($a2) then {rel: tail($a2)}
            else empty end
          | if has("rel") and (.rel | split("/") | index(".git") != null) then {git: true} else . end;
      def toks: gsub("\\\\ "; "\u0001") | gsub("\\$\\$"; "$") | gsub("\\\\#"; "#")
        | [splits("[ \t]+")] | map(select(length > 0) | gsub("\u0001"; " "));
      $k[0].files as $tracked | ($tracked | keys) as $all
      | ($all | map(select(. == "Cargo.toml" or endswith("/Cargo.toml")) | sub("/?Cargo\\.toml$"; "") | {key: ., value: true}) | from_entries) as $cg
      | def pkg: (split("/")[:-1]) as $p | ([range($p | length; -1; -1) | $p[:.] | join("/") | select($cg[.])] | first // "");
      def within($r): . as $f | $r == "" or $f == $r or ($f | startswith($r + "/"));
      ($dd | split("@@D ")[1:] | map(
          (index("\n")) as $nl | {f: .[:$nl], t: .[$nl + 1:]}
          | .js = [.t | gsub("\\\\\n"; " ") | split("\n")[] | gsub("^[ \t]+|[ \t]+$"; "") | select(length > 0 and (startswith("#") | not))
              | if test("^.*?:([ \t]|$)") then sub("^.*?:(?=[ \t]|$)"; "") | toks | .[] else error("unparsable dep-info") end
              | judge($base)]
          | .rel = [.js[] | .rel // empty | select(length > 0)])) as $ch
      | def nm($f): ($f | split("/")) as $q | ([range(0; $q | length) | select($q[.] == "build")] | last) as $i
          | if ($q | length) == $i + 3 then $q[$i + 1] | sub("-[^-]*$"; "") else $q[$i + 1] end;
      ([$ch[] | select(.f | test("/build/[^/]+(/[^/]+)?/build_script_build-[^/]*\\.d$"))
          | {n: nm(.f), p: ([.rel[] | select($tracked[.]) | pkg] | unique)}]) as $bs
      | ($bs | group_by(.n) | map({key: .[0].n, value: (map(.p[]) | unique)}) | from_entries) as $pk
      | ([$bs[].p[]] | unique) as $pkgs
      | ($mm | split("\u0000") | map(select(length > 0) | {key: ., value: true}) | from_entries) as $mv
      | ([$oo | split("@@O ")[1:][] | (index("\n")) as $nl | {f: .[:$nl], t: .[$nl + 1:]} | .n = nm(.f) | .moved = ($mv[.f] // false)]) as $os
      | ($os | map(.n) | unique) as $without
      | ($os | map(select(.moved) | .n) | unique) as $moved
      | [$pk | keys[] | select(. as $n | $without | index($n) | not)] as $none
      | ([$pk | to_entries[] | select(.key as $n | ($none | index($n)) or ($moved | index($n))) | .value[]] | unique) as $used
      | def use($p): ($pkgs | index($p) | not) or ($used | index($p));
      ([$os[] | select(.moved) | .n as $n | ($pk[$n]) as $pds | select($pds != null)
          | .t | split("\n")[] | capture("^cargo::?rerun-if-changed=(?<x>.+)$") | .x as $x
          | $pds[] as $pd | ($x | judge($pd)) as $j | {n: $n, j: $j}]) as $rr
      | ([$ch[] | .own = ([.rel[] | select($tracked[.]) | pkg] | unique)
          | select((.own | length) == 0 or any(.own[]; use(.)))]) as $cu
      | ([$pkgs[] | select(use(.))]) as $usedp
      | {files: (.files + [$ch[] | .rel[] | select($tracked[.]) | select(pkg | use(.))]
          + [$all[] | select(. as $f | $usedp | any(. as $p | $f | within($p)))]
          + [$rr[] | .j.rel // empty | . as $r | if $tracked[$r] then $r else ($all[] | select(within($r))) end]
          | unique),
         git: (.git or any($cu[].js[]; .git == true) or any($rr[].j; .git == true)),
         reasons: ((.reasons // []) + [$none[] | {why: "no build-script output", pkg: .}] | unique),
         git_by: ((.git_by // []) + [$rr[] | select(.j.git == true) | .n]
           + [$cu[] | select(any(.js[]; .git == true)) | .own[] as $o | $pk | to_entries[] | select(.value | index($o)) | .key] | unique)}' 2> /dev/null) || return 1
  done < "$st/kept"
  vbw_out '%s\n' "$all"
}

# reads_collect COPY STATE [PROGRAM]: after a run; prints its read list, or fails and
# prints none when it cannot be known whole, as one JSON object {files, dirs: [{path, fp}], git}. The folder holding PROGRAM (the unit's
# first word, when it is a file inside COPY) is left out of the run's own listings
# when that script provably lists nothing itself (reads_start_only): the system lists
# the folder on the first exec of that file, never the test. Any other script keeps
# its folder, so a listing the script asks for stays a read (R330). fp fingerprints the names of the
# tracked files and folders directly in the listed folder: the SHA-256 of the
# compact JSON text [path, names]. A fixed number of processes whatever the
# number of tracked or listed paths: one find walks the copy once for every path
# whose access time moved, one jq sorts them into files read, folders listed and
# written files opened (by the tracked paths kept at the first reset), and builds
# every listing text from the parent-to-names map; bash writes one scratch file per
# text, one sha256 call hashes them all, one jq assembles the list. Reads the
# written files this run opened (set back by the reset) for their lists, and records
# the files it wrote with a single copy of this list (written.json: lists by run id,
# files by path).
reads_collect() {
  local copy=$1 st=$2 git=false line n=0 id skip='' depok=0
  local -a names
  skip=$(reads_program_dir "$copy" "${3:-}") || skip=
  line=$(find "$copy/.git" -maxdepth 0 -anewer "$st/ref" -print 2> /dev/null) || return 1
  [ -n "$line" ] || line=$(reads_subgits "$copy" | xargs -0 -r -I{} find {} -maxdepth 0 -anewer "$st/ref" -print 2> /dev/null) || return 1
  [ -z "$line" ] || git=true
  reads_prune "$st" || return 1
  # What the kept build folders vouch for; when they cannot, this unit has no list, though the
  # state below stays whole for the units after it. Its files join the run's files; its git (a build
  # script watched the copy's git folder) joins the access-time mark above: the run reads the project
  # through git, so its result is never reused on a file list alone.
  reads_depinfo "$copy" "$st" > "$st/dep.json" || { depok=1; printf '{"files":[],"git":false}\n' > "$st/dep.json"; }
  reads_walk "$copy" "$st/moved" -anewer "$st/ref" || return 1
  # The files written inside ignored folders, by this run or before it: those the run opened moved too.
  reads_ignored_new "$copy" "$st" || return 1
  [ ! -s "$st/iwritten" ] || reads_names "$copy" "$st/iwritten" 126 "-maxdepth 0" -anewer "$st/ref" >> "$st/moved" || return 1
  # The tracked paths never change (the copy is a detached checkout): sorted out once at the
  # first reset, here only when a state lacks it.
  [ -s "$st/kids.json" ] || reads_kids "$st/files" > "$st/kids.json" || return 1
  jq -nc --rawfile moved "$st/moved" --slurpfile k "$st/kids.json" --arg skip "$skip" '
    def strip: if . == "." then "" else sub("^\\./"; "") end;
    $k[0].kids as $kids
    | ($moved | split("\u0000") | map(select(length > 0) | strip))[]
    | . as $d
    | select($skip == "" or $d != ($skip | strip))
    | select($kids | has($d))
    | [(if $d == "" then "." else $d end), ($kids[$d] | unique)]' > "$st/listings" || return 1
  rm -rf "$st/fp"; mkdir -p "$st/fp"
  while IFS= read -r line; do
    printf '%s' "$line" > "$st/fp/$n"
    names[n]=$n
    n=$((n + 1))
  done < "$st/listings"
  : > "$st/hashes"
  if [ "$n" -gt 0 ]; then
    # One call; each line is "<hash>  <file>" with either sha256sum or shasum.
    (cd "$st/fp" && { if command -v sha256sum > /dev/null 2>&1; then sha256sum "${names[@]}"; else shasum -a 256 "${names[@]}"; fi; }) > "$st/hashes" || return 1
  fi
  jq -nc --rawfile moved "$st/moved" --slurpfile k "$st/kids.json" --rawfile l "$st/listings" --rawfile h "$st/hashes" --slurpfile w "$st/written.json" --slurpfile dp "$st/dep.json" --argjson g "$git" '
    def strip: sub("^\\./"; "");
    ($moved | split("\u0000") | map(select(length > 0) | strip)) as $m
    | ($h | split("\n") | map(select(length > 0) | split("  ")[0])) as $fps
    | ($l | split("\n") | map(select(length > 0) | fromjson)) as $ls
    | {files: ([$m[] | select($k[0].files[.])] + $dp[0].files), dirs: [range(0; $ls | length) as $i | {path: $ls[$i][0], fp: $fps[$i]}], git: ($g or $dp[0].git), reasons: ($dp[0].reasons // []), git_by: ($dp[0].git_by // [])} as $own
    | ([$m[] as $p | ($w[0].files[$p] // [])[]] | unique) as $ids
    | reduce $ids[] as $id ($own; ($w[0].lists[$id]) as $l
        | {files: (.files + $l.files), dirs: (.dirs + $l.dirs), git: (.git or $l.git), reasons: (.reasons + ($l.reasons // [])), git_by: (.git_by + ($l.git_by // []))})
    | {files: (.files | unique), dirs: (.dirs | unique_by(.path)), git, reasons: (.reasons | unique), git_by: (.git_by | unique)}
    | if (.reasons | length) == 0 then del(.reasons) else . end
    | if (.git_by | length) == 0 then del(.git_by) else . end' > "$st/last.json" || return 1
  # What the run wrote (not in .git) now carries its read list, stored once.
  reads_walk "$copy" "$st/new" -type f -newer "$st/mark" || return 1
  cat "$st/inew" >> "$st/new" || return 1
  if [ -s "$st/new" ]; then
    id=$(( $(cat "$st/runid" 2> /dev/null || echo 0) + 1 ))
    printf '%s\n' "$id" > "$st/runid"
    jq -c --rawfile n "$st/new" --slurpfile r "$st/last.json" --arg id "$id" '
      def strip: sub("^\\./"; "");
      .lists[$id] = $r[0]
      | reduce ($n | split("\u0000") | map(select(length > 0) | strip))[] as $p (.; .files[$p] += [$id])' \
      "$st/written.json" > "$st/written.tmp" && mv "$st/written.tmp" "$st/written.json" || return 1
  fi
  rm -f "$st/open" || return 1
  # A unit before this one was never collected, and this one may have read what it wrote.
  [ ! -e "$st/lost" ] || return 1
  [ "$depok" -eq 0 ] || return 1
  # The files the unit's kernel read for its own bookkeeping (R279, VBW_KERNEL_READS,
  # logged by absolute path), relative to the copy, beside the unit's own reads.
  jq -c --rawfile k "$st/kernel-reads" --arg c1 "$copy" --arg c2 "$(cd "$copy" && pwd -P)" '
    . + {kernel_reads: ([$k | split("\n")[] | select(length > 0)
      | if startswith($c1 + "/") then .[($c1 | length) + 1:]
        elif startswith($c2 + "/") then .[($c2 | length) + 1:] else empty end] | unique)}' "$st/last.json" 2> /dev/null \
    || cat "$st/last.json"
}
