#!/usr/bin/env bash
# probe-sandbox-stop.sh: does a proof told to stop (R325, D804) stop inside Claude Code's
# sandbox? Checks start in process groups of their own and VBW signals those groups;
# the sandbox could refuse either. (P257.3)
# Evidence level L2: a script of ours drives one headless `claude -p` session (sandbox on,
# auto mode) on a throwaway project; the session only runs the driver script below, and
# the driver writes the facts to a file the probe reads, so nothing depends on what the
# model says. The throwaway project has one check that holds (sleeps with a child) until
# released; the driver starts `vbw prove` in the background, waits for the check to run,
# sends TERM to the proof, and measures.
# Prints "name value" lines:
#   claude_version, platform
#   session_ran         yes when the driver ran and wrote its result
#   check_started       the held check was running when the stop was sent
#   seconds_to_exit     whole seconds from TERM to the proof's exit
#   proof_exit          the proof's exit status (non-zero: stopped)
#   check_gone, child_gone   the held check and its child are no longer alive
#   said_stopped        the proof's output says it was stopped
#   verdict             stops_in_sandbox when all of the above hold and seconds_to_exit <= 5
# It writes only under .vbw/runtime/scratch/probe-sandbox-stop of the folder it runs from.
# Usage: bash tools/probe-sandbox-stop.sh [MODEL]   (run from the project folder; MODEL defaults to haiku)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
model="${1:-haiku}"
VBW="$ROOT/plugin/bin/vbw"
base="$PWD/.vbw/runtime/scratch/probe-sandbox-stop"
rm -rf .vbw/runtime/scratch/probe-sandbox-stop
mkdir -p .vbw/runtime/scratch/probe-sandbox-stop/proj
p="$base/proj"
cd .vbw/runtime/scratch/probe-sandbox-stop/proj

git init -q
git config user.email probe@vbw.local
git config user.name "VBW probe"
printf 'probe\n' > README.md
"$VBW" init > /dev/null
mkdir -p src tests
printf 'paid\n' > src/pay.txt
# The check may run in a copy of the project, so it names the state folder (inside the
# project the session starts in, the only place the sandbox lets it write) by its full path.
cat > tests/hold.sh << SH
# Holds while the flag exists: a child sleeps; the pids go to the state folder.
grep -q . src/pay.txt
[ -e "$p/state/on" ] || exit 0
sleep 1000 &
echo "\$\$ \$!" > "$p/state/pids"
: > "$p/state/started"
n=0
while [ -e "$p/state/on" ] && [ "\$n" -lt 600 ]; do sleep 0.1; n=\$((n + 1)); done
SH
printf '# Shop\n\n## Requirements\n\n- R1 [auto] A customer can pay\n' > .vbw/spec.md
"$VBW" spec sync > /dev/null
jq '.checks = [{id:"C1", req:"R1", run:["sh","tests/hold.sh"], files:["tests/hold.sh"], timeout: 60}]
    | .commands = {}
    | .phases = [{id:"P1", title:"Shop", reqs:["R1"], milestone:"M1"}]
    | .plans = [{id:"P1.1", phase:"P1", title:"Shop", reqs:["R1"], files:["src/pay.txt"], after:[], status:"done"}]
    | del(.requirements[]?.rules)
    | if has("protected") then .protected = ([.checks[]?.files // [] | .[]] | unique) | .schema = ([.schema, 4] | max) else . end' \
  .vbw/record.json > ../record.new && cp ../record.new .vbw/record.json
git add -A && git commit -q -m "chore(vbw): plan"
"$VBW" approve > /dev/null
mkdir -p state
: > state/on

cat > ../driver.sh << DRV
#!/usr/bin/env bash
# Runs inside the sandboxed session: start the proof, wait for the held check, send TERM, measure.
cd "$p"
r="$p/state"
"$VBW" prove > "\$r/proof.out" 2>&1 < /dev/null &
proof=\$!
n=0
while [ ! -e "\$r/started" ] && [ "\$n" -lt 200 ]; do sleep 0.1; n=\$((n + 1)); done
if [ -e "\$r/started" ]; then echo started > "\$r/check_started"; else echo no > "\$r/check_started"; fi
read -r chk child < "\$r/pids" || true
start=\$(date +%s)
kill -TERM "\$proof" 2> /dev/null || true
n=0
while kill -0 "\$proof" 2> /dev/null && [ "\$n" -lt 300 ]; do sleep 0.1; n=\$((n + 1)); done
end=\$(date +%s)
code=0
wait "\$proof" || code=\$?
echo \$((end - start)) > "\$r/seconds"
echo "\$code" > "\$r/exit"
if kill -0 "\${chk:-0}" 2> /dev/null; then echo no > "\$r/check_gone"; else echo yes > "\$r/check_gone"; fi
if kill -0 "\${child:-0}" 2> /dev/null; then echo no > "\$r/child_gone"; else echo yes > "\$r/child_gone"; fi
rm -f "\$r/on"
for x in "\$chk" "\$child"; do kill -KILL "\$x" 2> /dev/null || true; done
echo done > "\$r/done"
DRV

settings='{"enabledPlugins":{"vbw@vbw-marketplace":false},"sandbox":{"enabled":true}}'
claude -p --model "$model" --permission-mode auto --max-turns 6 --plugin-dir "$ROOT/plugin" \
  --settings "$settings" --allowedTools "Bash(bash $base/driver.sh)" --output-format json \
  "Run exactly this one shell command and nothing else, then reply with its exit status: bash $base/driver.sh" \
  < /dev/null > ../session.json 2> ../session.err || true

r="$p/state"
get() { if [ -f "$r/$1" ]; then cat "$r/$1"; else echo "$2"; fi; }
echo "claude_version $(claude --version | head -1)"
echo "platform $(uname -s) $(uname -r)"
ran=no
[ -f "$r/done" ] && ran=yes
echo "session_ran $ran"
echo "check_started $(get check_started no)"
secs=$(get seconds none)
echo "seconds_to_exit $secs"
echo "proof_exit $(get exit none)"
echo "check_gone $(get check_gone unknown)"
echo "child_gone $(get child_gone unknown)"
if grep -qi 'stopped' "$r/proof.out" 2> /dev/null; then echo "said_stopped yes"; else echo "said_stopped no"; fi
verdict=not_shown
if [ "$ran" = yes ] && [ "$(get check_started no)" = started ] && [ "$(get check_gone x)" = yes ] && [ "$(get child_gone x)" = yes ] \
  && [ "$(get exit 0)" != 0 ] && [ "$secs" != none ] && [ "$secs" -le 5 ]; then verdict=stops_in_sandbox; fi
echo "verdict $verdict"
echo "proof_output: $(head -c 400 "$r/proof.out" 2> /dev/null | tr '\n' ' ')"
