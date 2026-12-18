#!/usr/bin/env bash
# probe-cargo-trace.sh: does a Cargo build or test move the access time of a package's
# build-script output (R366, D944, T366; P289.1)? Maintainers only, never shipped.
# Evidence level L2: a script of ours drives real cargo; no Claude Code session.
# It builds D944's three-crate workspace in a scratch folder: stampy has a build.rs printing
# cargo:rerun-if-changed for .git/HEAD and .git/index, other depends on stampy, loner depends
# on neither. It builds and tests everything once, then for each of build and test -p loner,
# -p other, -p stampy and test --workspace it sets the access time of
# target/debug/build/stampy-*/output back (touch -a -t), runs the command (fresh, nothing
# to rebuild) and reports whether the command moved it. It prints one JSON object:
# {os, fs, mount, cargo, machine, date, evidence, trace, moved}; trace names the file measured
# (cargo up to 1.94: build/stampy-HASH/output; newer cargo: build/stampy/HASH/run/stdout).
# Run it from the project folder: bash tools/probe-cargo-trace.sh
# The workspace is made in .vbw/runtime/scratch/probe-cargo-trace (emptied first). To measure
# another file system, mount a volume there (docker run -v VOLUME:/repo/.vbw/runtime/scratch/probe-cargo-trace).
set -euo pipefail

[ $# -eq 0 ] || { echo "usage: bash tools/probe-cargo-trace.sh" >&2; exit 2; }
[ -f tools/probe-cargo-trace.sh ] || { echo "vbw: run it from the project folder: bash tools/probe-cargo-trace.sh" >&2; exit 1; }
command -v cargo > /dev/null || { echo "vbw: cargo is not installed" >&2; exit 1; }
command -v git > /dev/null || { echo "vbw: git is not installed" >&2; exit 1; }
command -v jq > /dev/null || { echo "vbw: jq is not installed" >&2; exit 1; }

if [ -e .vbw/runtime/scratch/probe-cargo-trace ]; then
  [ -f .vbw/runtime/scratch/probe-cargo-trace/.probe-cargo-trace ] || [ -z "$(ls -A .vbw/runtime/scratch/probe-cargo-trace)" ] || { echo "vbw: .vbw/runtime/scratch/probe-cargo-trace exists and is not this probe's folder; remove it" >&2; exit 1; }
fi
mkdir -p .vbw/runtime/scratch/probe-cargo-trace
cd .vbw/runtime/scratch/probe-cargo-trace
dir="$PWD"
find . -mindepth 1 -maxdepth 1 -exec rm -rf {} +
touch .probe-cargo-trace

os="$(uname -s | tr 'A-Z' 'a-z')"
# atime FILE: the access time of FILE in seconds.
if [ "$os" = darwin ]; then atime() { stat -f %a "$1"; }; else atime() { stat -c %X "$1"; }; fi

# fs and mount options of the file system holding the scratch folder.
fs=unknown mount_opts=unknown
if [ -r /proc/mounts ]; then
  best=""
  while read -r _ mp type opts _; do
    mp="${mp//\\040/ }"
    case "$dir/" in
      "${mp%/}"/*) if [ "${#mp}" -ge "${#best}" ]; then best="$mp"; fs="$type"; mount_opts="$opts"; fi ;;
    esac
  done < /proc/mounts
else
  # macOS: the mount point df names, then its line of mount ("DEVICE on POINT (apfs, local, ...)").
  mp=$(df -P . | awk 'NR == 2 { sub(/^[^ ]+ +[^ ]+ +[^ ]+ +[^ ]+ +[^ ]+ +/, ""); print }')
  line=$(mount | grep -F " on $mp (" | head -n 1 || true)
  opts="${line##* (}"
  opts="${opts%)}"
  fs="${opts%%,*}"
  mount_opts="${opts#*, }"
  [ "$mount_opts" = "$opts" ] && mount_opts=""
fi

unset CARGO_TARGET_DIR CARGO_BUILD_TARGET_DIR
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$dir/.gitconfig" LC_ALL=C
git config --global user.email "probe@example.com"
git config --global user.name "Probe"
mkdir -p stampy/src other/src loner/src
printf '[workspace]\nresolver = "2"\nmembers = ["stampy", "other", "loner"]\n' > Cargo.toml
printf '[package]\nname = "stampy"\nversion = "0.1.0"\nedition = "2021"\nbuild = "build.rs"\n' > stampy/Cargo.toml
printf 'fn main() {\n    println!("cargo:rerun-if-changed=../.git/HEAD");\n    println!("cargo:rerun-if-changed=../.git/index");\n}\n' > stampy/build.rs
printf 'pub fn stamp() -> u32 { 1 }\n#[test]\nfn t() { assert_eq!(stamp(), 1); }\n' > stampy/src/lib.rs
printf '[package]\nname = "other"\nversion = "0.1.0"\nedition = "2021"\n\n[dependencies]\nstampy = { path = "../stampy" }\n' > other/Cargo.toml
printf 'pub fn o() -> u32 { stampy::stamp() }\n#[test]\nfn t() { assert_eq!(o(), 1); }\n' > other/src/lib.rs
printf '[package]\nname = "loner"\nversion = "0.1.0"\nedition = "2021"\n' > loner/Cargo.toml
printf 'pub fn l() -> u32 { 2 }\n#[test]\nfn t() { assert_eq!(l(), 2); }\n' > loner/src/lib.rs
printf 'target/\n.gitconfig\n.probe-cargo-trace\n' > .gitignore
git init -q
git add -A && git commit -q -m "chore: the workspace"
cargo generate-lockfile --offline > /dev/null 2>&1

# Everything built and tested once, so each command below finds a fresh build.
cargo build --workspace --offline > /dev/null 2>&1
cargo test --workspace --offline > /dev/null 2>&1
# The trace file: cargo up to 1.94 keeps the build script's output in
# build/stampy-HASH/output; newer cargo (build-dir layout v2) in build/stampy/HASH/run/stdout.
if ls target/debug/build/stampy-*/output > /dev/null 2>&1; then
  layout="build/stampy-HASH/output"
elif ls target/debug/build/stampy/*/run/stdout > /dev/null 2>&1; then
  layout="build/stampy/HASH/run/stdout"
else
  echo "vbw: no build-script output under target/debug/build" >&2
  exit 1
fi

moved='{}'
for cmd in "build -p loner" "test -p loner" "build -p other" "test -p other" "build -p stampy" "test -p stampy" "test --workspace"; do
  if [ "$layout" = "build/stampy-HASH/output" ]; then
    touch -a -t 200001010000 target/debug/build/stampy-*/output
    before=$(atime target/debug/build/stampy-*/output)
  else
    touch -a -t 200001010000 target/debug/build/stampy/*/run/stdout
    before=$(atime target/debug/build/stampy/*/run/stdout)
  fi
  # shellcheck disable=SC2086
  cargo $cmd --offline > /dev/null 2>&1 || { echo "vbw: cargo $cmd failed" >&2; exit 1; }
  if [ "$layout" = "build/stampy-HASH/output" ]; then
    after=$(atime target/debug/build/stampy-*/output)
  else
    after=$(atime target/debug/build/stampy/*/run/stdout)
  fi
  m=false
  [ "$after" -gt "$before" ] && m=true
  moved=$(printf '%s\n' "$moved" | jq -c --arg k "$cmd" --argjson v "$m" '. + {($k): $v}')
done

cargo_v=$(cargo --version)
cores=$(sysctl -n hw.ncpu 2> /dev/null || nproc)
machine="$(uname -s) $(uname -r) $(uname -m), $cores cores"
jq -n --arg os "$os" --arg fs "$fs" --arg mount "$mount_opts" --arg cargo "$cargo_v" --arg machine "$machine" \
  --arg date "$(date -u +%Y-%m-%d)" --argjson moved "$moved" --arg layout "target/debug/$layout" \
  --arg evidence "L2: a script of ours (tools/probe-cargo-trace.sh) drove real cargo on D944's three-crate path workspace; no Claude Code session" \
  '{os: $os, fs: $fs, mount: $mount, cargo: $cargo, machine: $machine, date: $date, evidence: $evidence, trace: $layout, moved: $moved}'
