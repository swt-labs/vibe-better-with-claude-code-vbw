#!/usr/bin/env bats
# R261 (docs/packs.md): the user docs say what a stack pack is, how a plan gets one
# (by its files; the Lead by the project's tracked files, since plans do not exist yet
# at planning), what its folder holds (a manifest and one text per role), that it never
# touches the contract, and how to contribute one (manifest, role texts, the
# real-codebase evidence a pack needs before it ships, a decision-style review).
# CONTRIBUTING.md and README.md link to the page; docs/ideas.md's Stack packs entry
# points to it and keeps only what is still open. L1: wording pins.

load helper

DOC="$REPO_ROOT/docs/packs.md"

@test "R261 docs: docs/packs.md says what a pack is, how a plan gets one, and that the Lead's pack comes from the tracked files" {
  [ -f "$DOC" ] || { echo "no docs/packs.md"; false; }
  grep -qi 'stack pack' "$DOC"
  grep -qiE 'plan.*files|files.*plan' "$DOC"
  grep -qE 'Cargo\.toml' "$DOC" && grep -qE '\*\.rs' "$DOC"
  grep -qiE 'tracked files|git ls-files' "$DOC"
  grep -qiE 'Lead' "$DOC" && grep -qiE 'Dev' "$DOC" && grep -qiE 'QA' "$DOC"
}

@test "R261 docs: docs/packs.md names the folder's contents and says a pack never touches the contract or the record" {
  grep -qF 'pack.json' "$DOC"
  grep -qF 'lead.md' "$DOC" && grep -qF 'dev.md' "$DOC" && grep -qF 'qa.md' "$DOC"
  grep -qiE 'patterns' "$DOC"
  grep -qiE 'contract' "$DOC" && grep -qiE 'never|not|no ' "$DOC"
  grep -qiE 'un-?approv' "$DOC"
  grep -qiE 'record' "$DOC"
}

@test "R261 docs: docs/packs.md says how to contribute a pack: manifest, role texts, real-codebase evidence before it ships, review" {
  grep -qiE 'contribut' "$DOC"
  grep -qiE 'real (codebase|project)' "$DOC"
  grep -qiE 'review' "$DOC"
  grep -qiE 'one more folder|a folder' "$DOC"
}

@test "R261 docs: CONTRIBUTING.md and README.md link to docs/packs.md" {
  grep -q 'docs/packs\.md' "$REPO_ROOT/CONTRIBUTING.md" || { echo "CONTRIBUTING.md does not link docs/packs.md"; false; }
  grep -q 'docs/packs\.md' "$REPO_ROOT/README.md" || { echo "README.md does not link docs/packs.md"; false; }
}

@test "R261 docs: docs/ideas.md's Stack packs entry points to the shipped page and keeps only what is still open" {
  local ideas="$REPO_ROOT/docs/ideas.md" entry
  entry=$(awk '/^### Stack packs/{p=1; print; next} /^### /{p=0} p' "$ideas")
  [ -n "$entry" ] || { echo "no Stack packs entry in docs/ideas.md"; false; }
  printf '%s\n' "$entry" | grep -q 'docs/packs\.md' || { echo "the entry does not point to docs/packs.md"; false; }
  printf '%s\n' "$entry" | grep -qi 'init' || { echo "the entry no longer keeps the open init question"; false; }
  printf '%s\n' "$entry" | grep -qi 'check form' || { echo "the entry no longer keeps the open check forms"; false; }
  printf '%s\n' "$entry" | grep -qi 'mutation' || { echo "the entry no longer keeps the open mutation step"; false; }
  ! printf '%s\n' "$entry" | grep -q 'test = false' || { echo "the shipped first contents are still listed as ideas"; false; }
  ! printf '%s\n' "$entry" | grep -qi 'First contents' || { echo "the shipped first contents are still listed as ideas"; false; }
}

# R263: docs/packs.md's Rust pack section lists the parallel-plan and real-command
# points word for word with the pack texts: the sentence of each rule is taken from
# the pack file by its key phrase and must appear, whitespace folded, in the docs.
rust_section() { awk '/^## The Rust pack/ {p=1; next} p && /^## / {exit} p' "$DOC" | tr '\n' ' ' | tr -s ' '; }
# sentence FILE PHRASE: the sentence of FILE (folded) that holds PHRASE, without its list dash.
sentence() { tr '\n' ' ' < "$1" | tr -s ' ' | grep -oE "[^.]*$2[^.]*\." | head -n 1 | sed -E 's/^ *(- )?//'; }
# docs_holds FILE PHRASE: the docs section holds that sentence word for word.
docs_holds() {
  local s
  s=$(sentence "$1" "$2")
  [ -n "$s" ] || { echo "${1##*/} has no sentence with: $2"; return 1; }
  rust_section | grep -qF -- "$s" || { echo "docs/packs.md's Rust pack section does not hold word for word: $s"; return 1; }
}

@test "R263 docs: the Rust pack section holds, word for word, the Lead's disjoint-files, one-manifest-change and skeleton-or-split sentences, the waiting-on-the-adding-plan sentence, QA's compile-or-test sentence and the path-dependency sentence" {
  local packs="$REPO_ROOT/plugin/packs/rust"
  docs_holds "$packs/lead.md" 'no file in common'
  docs_holds "$packs/lead.md" 'one plan at a time'
  docs_holds "$packs/lead.md" 'skeleton'
  docs_holds "$packs/lead.md" '`after`'
  docs_holds "$packs/qa.md" 'only when'
  docs_holds "$packs/lead.md" 'path dependency'
  rust_section | grep -Eiq 'added or moved' || { echo "the section does not name a moved dependency"; false; }
}

# R315 (T274, D753): VBW itself keeps a change to a workspace-wide file to one plan at a
# time. The Rust pack's Lead text says so in one line, which docs/packs.md's Rust section
# holds word for word; docs/packs.md names the manifest's workspace key and says it shapes
# the build waves without touching the contract. docs/next.md's Build waves shows the wait
# line; docs/proof.md describes the ## Workspace-wide files section (what it is for, its
# format, that adding it changes the contract fingerprint). No page outside the packs
# lists lockfiles of several stacks. L1: wording pins.

# kernel_line: the bullet of the Rust pack's lead.md that says VBW builds a plan changing
# Cargo.toml or Cargo.lock apart from the other plans of its workspace, without its dash.
kernel_line() {
  grep -E '^- ' "$REPO_ROOT/plugin/packs/rust/lead.md" | grep 'VBW' | grep -F 'Cargo.toml' | grep -F 'Cargo.lock' \
    | grep -i 'wave' | grep -i 'workspace' | head -n 1 | sed -E 's/^- //'
}

@test "R315 docs: the Rust pack's Lead text says VBW builds a plan changing Cargo.toml or Cargo.lock in a wave with no other plan of its workspace, and docs/packs.md holds that line, names the manifest's workspace key and says it shapes the waves, not the contract" {
  local line
  line=$(kernel_line)
  [ -n "$line" ] || { echo "packs/rust/lead.md has no line saying VBW keeps Cargo.toml and Cargo.lock changes to one plan per workspace wave"; false; }
  rust_section | grep -qF -- "$line" || { echo "docs/packs.md's Rust pack section does not hold word for word: $line"; false; }
  grep -qF '`workspace`' "$DOC" || { echo "docs/packs.md does not name the manifest's workspace key"; false; }
  grep -qiE 'marker|marks' "$DOC" || { echo "docs/packs.md does not say what marks a workspace's folder"; false; }
  awk '/^## A pack never touches the contract/ {p=1; next} p && /^## / {exit} p' "$DOC" | tr '\n' ' ' | grep -qiE 'wave' \
    || { echo "docs/packs.md does not say a pack's workspace files shape the build waves while the contract stays untouched"; false; }
}

@test "R315 docs: docs/next.md shows the workspace wait line; docs/proof.md describes the Workspace-wide files section, its format and that adding it changes the contract fingerprint; no page outside the packs lists lockfiles of several stacks" {
  local next="$REPO_ROOT/docs/next.md" proof="$REPO_ROOT/docs/proof.md" section f hits
  awk '/^## Build waves/ {p=1; next} p && /^## / {exit} p' "$next" | grep -qE 'waits for P[0-9.]+ \(P[0-9.]+ changes [^ ]+, which every check of [^ ]+/ reads\)' \
    || { echo "docs/next.md's Build waves shows no workspace wait line"; false; }
  section=$(awk '/^### .*Workspace-wide files/ {p=1; print; next} p && /^#{1,3} [^#]/ && !/^## Workspace-wide files/ {exit} p' "$proof")
  [ -n "$section" ] || { echo "docs/proof.md has no Workspace-wide files section"; false; }
  printf '%s\n' "$section" | grep -qx '## Workspace-wide files' || { echo "the section shows no example of the spec section"; false; }
  printf '%s\n' "$section" | grep -qiE 'one (file|path) per line' || { echo "the section does not give the format"; false; }
  printf '%s\n' "$section" | grep -qi 'project root' || { echo "the section does not say paths are written from the project root"; false; }
  printf '%s\n' "$section" | grep -qi 'wave' || { echo "the section does not say what the list is for"; false; }
  printf '%s\n' "$section" | tr '\n' ' ' | grep -qiE 'fingerprint|approv' || { echo "the section does not say adding it changes the contract fingerprint"; false; }
  # D753: lockfile names of several stacks on one line would be a generic list outside the packs.
  for f in "$REPO_ROOT/README.md" "$REPO_ROOT"/docs/*.md; do
    [ "$f" != "$DOC" ] || continue
    hits=$(grep -nE 'package-lock\.json|yarn\.lock|pnpm-lock\.yaml|poetry\.lock|uv\.lock|Gemfile\.lock|composer\.lock|go\.sum' "$f" \
      | awk '{ n = gsub(/package-lock\.json|yarn\.lock|pnpm-lock\.yaml|poetry\.lock|uv\.lock|Gemfile\.lock|composer\.lock|go\.sum/, "&"); if (n > 1) print }' || true)
    [ -z "$hits" ] || { echo "${f#"$REPO_ROOT"/} lists lockfiles of several stacks:"; echo "$hits"; false; }
  done
}
