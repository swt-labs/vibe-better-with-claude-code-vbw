#!/usr/bin/env bash
# The workspace input of the wave rule (R315, docs/packs.md): the files every check of a
# workspace reads, from the stack packs' manifests ("workspace": {"files", "marker"}), the
# record's project.workspace_files and the project's tracked files. The jq side (ws_* in
# VBW_JQ_DEFS, lib/record.sh) reads it; vbw next builds it inside its one listing of the
# tracked files (lib/cmd-next.sh), every other caller through workspace_input.

# next_manifests: every pack's manifest in the plugin; nothing when it holds no pack folder.
# A manifest that exists and cannot be read stops the read with its reason (R318): a caller
# that went on without it would take the project for one with no workspace-wide files.
next_manifests() {
  local f
  for f in "$VBW_PLUGIN"/packs/*/pack.json; do
    [ ! -f "$f" ] || cat "$f" 2> /dev/null || {
      vbw_out 'vbw: cannot read the stack pack manifest %s\nNext: fix the file'"'"'s permissions so VBW can read it, or reinstall VBW (/vbw:update)\n' "$f" >&2
      return 1
    }
  done
}

# workspace_input: the record on stdin, the workspace input on stdout ({names, markers, spec,
# tracked}; nothing names a workspace-wide file when names and spec are empty). The tracked
# files are listed only when an open plan has a file that matches a name or is a directory
# entry or "*" (ws_need), and only the ones that matter are kept (ws_keep).
workspace_input() {
  local mf base need
  mf=$(next_manifests) || return $?
  base=$(jq -c --slurpfile mf <(printf '%s' "$mf") "$VBW_JQ_DEFS"'ws_base($mf; .project.workspace_files) as $b | {b: $b, need: ws_need($b)}') || return $?
  need=$(printf '%s' "$base" | jq -r '.need') || return $?
  base=$(printf '%s' "$base" | jq -c '.b') || return $?
  if [ "$need" != true ]; then
    printf '%s\n' "$base"
    return 0
  fi
  git -C "$VBW_ROOT" ls-files -z 2> /dev/null | jq -Rsc --argjson b "$base" "$VBW_JQ_DEFS"'$b + {tracked: [split("\u0000")[] | select(length > 0) | ws_keep($b)]}'
}
