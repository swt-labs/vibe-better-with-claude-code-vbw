#!/usr/bin/env bash
# The build folders a kept clean copy keeps (docs/proof.md, R339). A build tool that decides
# by itself what to rebuild (Cargo) rebuilds only what changed when its folder is still there,
# so the copy keeps it between runs; every other build folder (PROOFCOPY_BUILD_DIRS,
# proofcopy.sh) is still removed.
#
# Cargo's build folder is the target/ beside each tracked Cargo.toml, and the build.target-dir
# of a tracked .cargo/config.toml (or .cargo/config) when it is a relative path inside the
# project, taken from the folder that holds .cargo. A project without a Cargo.toml has none, a
# target directory outside the project is never kept, and neither is a folder that holds a
# tracked file (the tracking around a run would not see the file read).

# buildkeep_dirs REPO: the build folders REPO's committed code (HEAD) keeps, as "DIR\0BASE\0"
# each: DIR the folder relative to REPO, BASE the folder holding the Cargo.toml (or the .cargo
# folder) that named it, "" for the top. Nothing for a project without a Cargo.toml.
buildkeep_dirs() {
  local repo=$1 p d b v t cargo='' cfgs=() cand=() seen='' i
  while IFS= read -r -d '' p; do
    case "$p" in
      Cargo.toml | */Cargo.toml)
        cargo=1
        d=${p%Cargo.toml}
        d=${d%/}
        cand+=("${d:+$d/}target" "$d")
        ;;
      .cargo/config.toml | */.cargo/config.toml | .cargo/config | */.cargo/config) cfgs+=("$p") ;;
    esac
  done < <(git -C "$repo" ls-tree -r -z --name-only HEAD 2> /dev/null)
  [ -n "$cargo" ] || return 0
  for p in ${cfgs[@]+"${cfgs[@]}"}; do
    b=${p%.cargo/*}
    b=${b%/}
    v=$(git -C "$repo" show "HEAD:$p" 2> /dev/null | awk '
      /^[ \t]*\[/ { s = $0; sub(/#.*/, "", s); gsub(/[ \t]/, "", s); sec = s; next }
      sec == "[build]" && /^[ \t]*target-dir[ \t]*=/ {
        s = $0; sub(/^[^=]*=[ \t]*/, "", s)
        if (match(s, /^"[^"]*"/) || match(s, /^'"'"'[^'"'"']*'"'"'/)) print substr(s, 2, RLENGTH - 2)
        exit
      }') || continue
    while :; do
      case "$v" in ./*) v=${v#./} ;; */) v=${v%/} ;; *) break ;; esac
    done
    case "$v" in '' | . | /* | .. | ../* | */.. | */../* | *$'\n'*) continue ;; esac
    cand+=("${b:+$b/}$v" "$b")
  done
  i=0
  while [ "$i" -lt "${#cand[@]}" ]; do
    d=${cand[i]}
    b=${cand[i + 1]}
    i=$((i + 2))
    case "$d" in .git | .git/* | .vbw | .vbw/*) continue ;; esac
    case "$seen" in *$'\n'"$d"$'\n'*) continue ;; esac
    # A folder with a tracked file is source, never a build folder.
    t=$(git -C "$repo" ls-tree -r -z --name-only HEAD -- "$d" 2> /dev/null | head -c 1)
    [ -z "$t" ] || continue
    seen="$seen"$'\n'"$d"$'\n'
    vbw_out '%s\0%s\0' "$d" "$b"
  done
}

# buildkeep_paths REPO: the kept build folders only, "DIR\0" each.
buildkeep_paths() {
  local d b
  while IFS= read -r -d '' d && IFS= read -r -d '' b; do
    vbw_out '%s\0' "$d"
  done < <(buildkeep_dirs "$1")
}

# A kept build folder is bounded (D883, R339): the slot's buildsize file holds "DIR<TAB>KB" per
# kept folder, its size when it was built up from empty, taken when the copy is handed back.

# buildkeep_kb PATH: PATH's size in KB (du -sk), 0 when unreadable.
buildkeep_kb() {
  du -sk "$1" 2> /dev/null | awk 'NR == 1 {printf "%d", $1}'
}

# buildkeep_remember SLOT: record the fresh size of each kept build folder the slot's copy
# holds that has none yet (it was built up from empty since the last emptying).
buildkeep_remember() {
  local d=$1 p kb f=$1/buildsize
  [ -d "$d/tree" ] || return 0
  while IFS= read -r -d '' p; do
    [ -d "$d/tree/$p" ] && [ ! -L "$d/tree/$p" ] || continue
    if [ -f "$f" ] && awk -F'\t' -v p="$p" '$1 == p {f = 1} END {exit !f}' "$f"; then continue; fi
    kb=$(buildkeep_kb "$d/tree/$p")
    vbw_out '%s\t%s\n' "$p" "${kb:-0}" >> "$f" 2> /dev/null || true
  done < <(buildkeep_paths "$d/tree")
  return 0
}

# buildkeep_limit SLOT: at the claim, empty each kept build folder over 3 times its fresh size
# or on a disk with under 5% free (VBW_PROOFCOPY_DISK_KB="TOTAL FREE" is a test-only reading),
# forget its fresh size, and say so in one line.
buildkeep_limit() {
  local d=$1 p kb fresh total free why f=$1/buildsize disk
  if [ -n "${VBW_PROOFCOPY_DISK_KB:-}" ]; then disk=$VBW_PROOFCOPY_DISK_KB
  else disk=$(df -k "$d/tree" 2> /dev/null | awk 'NR == 2 {print $2, $4}')
  fi
  total=${disk%% *}
  free=${disk##* }
  while IFS= read -r -d '' p; do
    [ -d "$d/tree/$p" ] && [ ! -L "$d/tree/$p" ] || continue
    kb=$(buildkeep_kb "$d/tree/$p")
    fresh=$(awk -F'\t' -v p="$p" '$1 == p {print $2; exit}' "$f" 2> /dev/null)
    case "$fresh" in '' | *[!0-9]*) fresh='' ;; esac
    why=''
    case "${total:-x}${free:-x}" in *[!0-9]*) ;; *)
      if [ "$total" -gt 0 ] && [ $((free * 100)) -lt $((total * 5)) ]; then
        why="the disk has $((free * 100 / total))% free"
      fi
      ;;
    esac
    if [ -z "$why" ] && [ -n "$fresh" ] && [ "$fresh" -gt 0 ] && [ "${kb:-0}" -gt $((fresh * 3)) ]; then
      why="$(proofcopy_fmt_kb "$kb"), over 3 times its fresh build of $(proofcopy_fmt_kb "$fresh")"
    fi
    [ -n "$why" ] || continue
    chmod -R u+rwx "$d/tree/$p" 2> /dev/null || true
    rm -rf "$d/tree/$p" 2> /dev/null || true
    if [ -f "$f" ]; then
      { awk -F'\t' -v p="$p" '$1 != p' "$f" > "$f.new" && mv "$f.new" "$f"; } 2> /dev/null || rm -f "$f.new"
    fi
    vbw_out 'vbw: emptied the kept build folder %s/ of clean copy %s (%s); its next run rebuilds once\n' "$p" "${d##*/}" "$why" >&2
  done < <(buildkeep_paths "$d/tree")
  return 0
}
