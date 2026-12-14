#!/usr/bin/env bash
# probe-cargo-warm.sh: how much faster is a workspace check in a kept copy with real cargo
# (R339, T345; P268.3)? Maintainers only, never shipped.
# Evidence level L2: a script of ours drives plugin/bin/vbw and real cargo; no Claude Code session.
# It generates a Rust workspace of five path crates (no crates.io dependencies) in a scratch
# folder of this repository, a VBW project on it with one approved check (cargo test
# --workspace) and a Claude config folder of its own. It runs vbw prove cold (a new copy), changes
# one crate's source and commits, runs vbw prove again (the kept copy), reads each run's check
# seconds from the evidence, and writes tools/probes/cargo-warm.json with paths masked
# (<checkout>, ~).
# Run it from the project folder: bash tools/probe-cargo-warm.sh [--fns N] [--no-write]
#   --fns N     functions per crate (default 2000, which makes a cold build of 10 s or more)
#   --no-write  print the figures, leave tools/probes/cargo-warm.json alone
set -euo pipefail

fns=2000 write=1
while [ $# -gt 0 ]; do
  case "$1" in
    --fns) [ $# -ge 2 ] || { echo "--fns takes a whole number" >&2; exit 2; }; fns="$2"; shift 2 ;;
    --no-write) write=0; shift ;;
    *) echo "usage: bash tools/probe-cargo-warm.sh [--fns N] [--no-write]" >&2; exit 2 ;;
  esac
done
case "$fns" in '' | *[!0-9]* | 0*) echo "--fns takes a whole number of 1 or more" >&2; exit 2 ;; esac
crates=5

here="$(cd "$(dirname "$0")/.." && pwd)"
vbw="$here/plugin/bin/vbw"
command -v cargo > /dev/null || { echo "vbw: cargo is not installed" >&2; exit 1; }
[ "$PWD" = "$here" ] || { echo "vbw: run it from the project folder: bash tools/probe-cargo-warm.sh" >&2; exit 1; }

# The real toolchain folders, kept before HOME moves.
export CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"
export RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
realhome="$HOME"

if [ -e .vbw/runtime/scratch/probe-cargo-warm ]; then
  [ -f .vbw/runtime/scratch/probe-cargo-warm/.probe-cargo-warm ] || { echo "vbw: .vbw/runtime/scratch/probe-cargo-warm exists and is not this probe's folder; remove it" >&2; exit 1; }
  rm -rf .vbw/runtime/scratch/probe-cargo-warm
fi
mkdir -p .vbw/runtime/scratch/probe-cargo-warm/project
touch .vbw/runtime/scratch/probe-cargo-warm/.probe-cargo-warm
dir="$here/.vbw/runtime/scratch/probe-cargo-warm"

unset CLAUDE_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_PLUGIN_ROOT CLAUDE_PROJECT_DIR CLAUDE_ENV_FILE CLAUDECODE CLAUDE_CODE_ENTRYPOINT
export HOME="$dir/home" CLAUDE_CONFIG_DIR="$dir/home/.claude" CLAUDE_PLUGIN_DATA="$dir/plugin-data"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$dir/gitconfig" LC_ALL=C
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$CLAUDE_PLUGIN_DATA"
git config --global user.email "probe@example.com"
git config --global user.name "Probe"
git config --global init.defaultBranch main
git config --global gc.auto 0

# manifest N: Cargo.toml of crate cN; every crate but c1 depends on c1 only, so changing the last
# crate rebuilds that crate and its tests and nothing else.
manifest() {
  printf '[package]\nname = "c%s"\nversion = "0.1.0"\nedition = "2021"\n' "$1"
  if [ "$1" -gt 1 ]; then printf '\n[dependencies]\nc1 = { path = "../c1" }\n'; fi
}
# source N: src/lib.rs of crate cN, FNS small functions and a test for every fiftieth.
source_of() {
  local k=0
  if [ "$1" -gt 1 ]; then printf 'pub fn base() -> u64 { c1::f0(1) }\n'; fi
  while [ "$k" -lt "$fns" ]; do
    printf 'pub fn f%s(x: u64) -> u64 {\n    let mut v = vec![x, x + %s, x * 3];\n    v.sort();\n    v.iter().map(|a| a.wrapping_mul(%s) ^ %s).sum::<u64>() + (x %% 7)\n}\n' "$k" "$k" $((k % 13 + 1)) "$k"
    k=$((k + 1))
  done
  printf '\n#[cfg(test)]\nmod tests {\n    use super::*;\n'
  k=0
  while [ "$k" -lt $((fns / 50)) ]; do
    printf '    #[test]\n    fn t%s() { assert_eq!(f%s(2), f%s(2)); }\n' "$k" "$k" "$k"
    k=$((k + 1))
  done
  printf '}\n'
}

cd .vbw/runtime/scratch/probe-cargo-warm/project
git init -q
printf 'target/\n' > .gitignore
printf 'probe\n' > README.md
mkdir -p c1/src c2/src c3/src c4/src c5/src
manifest 1 > c1/Cargo.toml
manifest 2 > c2/Cargo.toml
manifest 3 > c3/Cargo.toml
manifest 4 > c4/Cargo.toml
manifest 5 > c5/Cargo.toml
source_of 1 > c1/src/lib.rs
source_of 2 > c2/src/lib.rs
source_of 3 > c3/src/lib.rs
source_of 4 > c4/src/lib.rs
source_of 5 > c5/src/lib.rs
printf '[workspace]\nresolver = "2"\nmembers = ["c1", "c2", "c3", "c4", "c5"]\n' > Cargo.toml
cargo generate-lockfile --offline > /dev/null 2>&1
git add -A && git commit -q -m "chore: the workspace"

"$vbw" init > /dev/null
printf '# Workspace\n\n## Requirements\n\n- R1 [auto] The workspace tests pass\n' > .vbw/spec.md
"$vbw" spec sync > /dev/null
printf '{"phases":[{"id":"P1","title":"Workspace","reqs":["R1"],"tier":"standard"}],"plans":[{"id":"P1.1","phase":"P1","title":"Workspace","reqs":["R1"],"files":["c1/src/lib.rs"]}],"checks":[{"id":"C1","req":"R1","run":["cargo","test","--workspace","--offline"],"files":["Cargo.toml"],"timeout":900}]}' | "$vbw" apply > /dev/null
jq '.plans[].status = "done"' .vbw/record.json > .vbw/runtime/edit.json && cp .vbw/runtime/edit.json .vbw/record.json
"$vbw" approve > /dev/null
git add -A && { git diff --cached --quiet || git commit -q -m "chore: the contract"; }

# check_seconds: the C1 seconds of the last proof's evidence.
check_seconds() { jq -r '.evidence.checks.C1.seconds' .vbw/record.json; }
# prove NAME: one vbw prove, whose output stays in ../NAME.out only when it fails.
prove() {
  "$vbw" prove < /dev/null > ../prove.out 2>&1 || { cat ../prove.out >&2; echo "vbw: the $1 proof did not pass" >&2; exit 1; }
}

prove cold
cold=$(check_seconds)
printf '\npub fn changed() -> u64 { 42 }\n' >> c5/src/lib.rs
git add -A && git commit -q -m "feat: change the last crate"
prove warm
warm=$(check_seconds)

cargo_v=$(cargo --version)
machine="$(uname -s) $(uname -r) $(uname -m), $(sysctl -n hw.ncpu 2> /dev/null || nproc) cores"
printf 'cold %s s, warm %s s (%s crates, %s)\n' "$cold" "$warm" "$crates" "$cargo_v"
[ "$write" -eq 1 ] || exit 0
cd ../../../../..
jq -n --argjson cold "$cold" --argjson warm "$warm" --argjson crates "$crates" --arg cargo "$cargo_v" --arg machine "$machine" \
  --arg evidence "L2: a script of ours (tools/probe-cargo-warm.sh) drove plugin/bin/vbw prove and real cargo on a generated $crates-crate path workspace; no Claude Code session" \
  --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{probe: "cargo-warm", cold_s: $cold, warm_s: $warm, crates: $crates, cargo: $cargo, machine: $machine, evidence: $evidence, at: $at}' \
  | jq --arg root "$here" --arg home "$realhome" -f tools/mask-paths.jq > tools/probes/cargo-warm.json
cat tools/probes/cargo-warm.json
