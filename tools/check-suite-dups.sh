#!/usr/bin/env bash
# check-suite-dups.sh [ROOT]: VBW's own suite runs every test case once. Reads
# ROOT/.vbw/record.json (ROOT defaults to this repository) and the test files its checks
# name, and refuses (exit 1) when
#   - a run command is given twice (an env prefix is an environment of its own: the same
#     command under another environment is another run), or
#   - a test case is selected by two checks (in one environment): bats --filter / -f and
#     --negative-filter; node --test-name-pattern and --test-skip-pattern; any other
#     runner runs the whole file.
# It prints one line per offence and names only the cases two checks select.
#
# check-suite-dups.sh --patch [ROOT]: prints a vbw apply --patch document that ends every
# overlap, so the clean-up of VBW's own record is mechanical. A run given twice: the
# newer check is removed into the oldest of its requirement. A case two checks select
# belongs to the check of the requirement its name names first (R<number>), else to a
# check that would be left with no case, else to the oldest check; every other check
# selecting it gets a negative filter (--negative-filter, --test-skip-pattern). What the
# patch cannot decide goes to standard error. The patch merges checks of any milestone field
# by field (R360), so vbw apply --patch takes it as it is. Bash 3.2; one jq and one awk run.
set -euo pipefail
export LC_ALL=C

mode="report"
if [ "${1:-}" = "--patch" ]; then mode="patch"; shift; fi
[ $# -le 1 ] || { printf 'usage: check-suite-dups.sh [--patch] [ROOT]\n' >&2; exit 2; }
root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
rec="$root/.vbw/record.json"
[ -f "$rec" ] || { printf 'no record: %s\n' "$rec" >&2; exit 2; }

# One line per check: id, req, run (JSON), environment, runner, positive patterns,
# negative patterns, files; fields apart by \037, patterns of one kind joined by \036.
rows=$(jq -r '
  def valopts(k): if k == "bats" then ["-f","--filter","--negative-filter","-j","--jobs","-F","--formatter","--output","--report-formatter","--filter-tags","--filter-status","--gather-test-outputs-in","--code-quote-style","-c"]
    else ["--test-name-pattern","--test-skip-pattern","--test-reporter","--test-reporter-destination","--test-concurrency","--test-timeout","--test-shard","--import","--require","-r","--experimental-test-isolation"] end;
  .checks[] | . as $c
  | ($c.run | if .[0] == "env" then
        (.[1:] | to_entries | map(select(.value | test("^[A-Za-z_][A-Za-z_0-9]*=") | not)) | .[0].key // length) as $n
        | {env: (.[1:1+$n] | join(" ")), argv: .[1+$n:]}
      else {env: "", argv: .} end) as $r
  | ($r.argv[0] // "" | split("/") | last) as $k0
  | (if $k0 == "bats" or $k0 == "node" then $k0 else "other" end) as $k
  | ($r.argv[1:]) as $a
  | reduce range(0; $a | length) as $i ({skip: false, pos: [], neg: [], files: []};
      $a[$i] as $x
      | if .skip then .skip = false
        elif ($x | test("^--(filter|negative-filter|test-name-pattern|test-skip-pattern)=")) then
          ($x | sub("^--"; "") | split("=")[0]) as $o | ($x | sub("^[^=]*="; "")) as $v
          | if ($o == "filter" or $o == "test-name-pattern") then .pos += [$v] else .neg += [$v] end
        elif $x == "-f" or $x == "--filter" or $x == "--test-name-pattern" then .pos += [$a[$i+1] // ""] | .skip = true
        elif $x == "--negative-filter" or $x == "--test-skip-pattern" then .neg += [$a[$i+1] // ""] | .skip = true
        elif ($x | startswith("-")) then (if (valopts($k) | index($x)) then .skip = true else . end)
        else .files += [$x] end)
  | [$c.id, $c.req, ($c.run | tojson), $r.env, $k, (.pos | join("\u001e")), (.neg | join("\u001e")), (.files | join("\u001e"))]
  | join("\u001f")' "$rec")

# awk does the matching: it reads the test files itself and prints tagged lines:
#   RUN<US>ids              a run given twice
#   CASE<US>file<US>name<US>ids   a case two checks select
#   PATCH<US>id<US>kind<US>runjson<US>patterns   (--patch only; kind: remove|neg)
#   NOTE<US>text            what the patch cannot decide
out=$(printf '%s\n' "$rows" | awk -v root="$root" -v mode="$mode" '
function esc(s) { gsub(/[][\\.^$*+?(){}|\/]/, "\\\\&", s); return s }
function num(id) { return substr(id, 2) + 0 }
function load(f,    p, line, n, q, t, isb) {
  if (f in nc) return
  nc[f] = 0
  p = root "/" f
  isb = (f ~ /\.bats$/)
  while ((getline line < p) > 0) {
    t = ""
    if (isb) {
      if (match(line, /^@test[ \t]+"/)) { t = substr(line, RLENGTH + 1); sub(/"[ \t]*\{.*$/, "", t) }
      else if (match(line, /^@test[ \t]+\047/)) { t = substr(line, RLENGTH + 1); sub(/\047[ \t]*\{.*$/, "", t) }
      else continue
      gsub(/\\"/, "\"", t); gsub(/\\\$/, "$", t); gsub(/\\`/, "`", t)
    } else {
      if (match(line, /^[ \t]*(test|it)(\.[a-z]+)?\([ \t]*["\047`]/)) {
        q = substr(line, RLENGTH, 1); t = substr(line, RLENGTH + 1)
        n = index(t, q); if (n == 0) continue
        t = substr(t, 1, n - 1)
      } else continue
    }
    nc[f]++; cname[f, nc[f]] = t
  }
  close(p)
}
BEGIN { FS = "\037"; nchk = 0 }
{
  id = $1; req = $2; runj = $3; env = $4; kind = $5; pos = $6; neg = $7; files = $8
  # a run given twice (same environment): the newer one is a copy, left out of the cases
  rk = runj
  if (rk in firstid) {
    dups[firstid[rk]] = dups[firstid[rk]] " " id
    dupof[id] = firstid[rk]; dupreq[id] = req
    next
  }
  firstid[rk] = id
  nchk++; cid[nchk] = id; creq[id] = req; crun[id] = runj; ckind[id] = kind
  cenv[id] = env; cpos[id] = pos; cneg[id] = neg
  nf = split(files, fl, "\036")
  for (k = 1; k <= nf; k++) {
    f = fl[k]; load(f)
    for (j = 1; j <= nc[f]; j++) {
      t = cname[f, j]; sel = 1
      if (kind != "other") {
        if (pos != "") { sel = 0; np = split(pos, pl, "\036"); for (m = 1; m <= np; m++) if (t ~ pl[m]) sel = 1 }
        if (sel && neg != "") { nn = split(neg, nl, "\036"); for (m = 1; m <= nn; m++) if (t ~ nl[m]) sel = 0 }
      }
      if (!sel) continue
      key = env "\034" f "\034" t
      if (!(key in kfirst)) { kfirst[key] = 1; korder[++nk] = key }
      if (lastid[key] == id) continue
      lastid[key] = id
      kids[key] = kids[key] " " id; kn[key]++
      cases[id] = cases[id] "\036" key
    }
  }
}
END {
  bad = 0
  for (i = 1; i <= nchk; i++) { r = cid[i]; if (r in dups) { print "RUN\037" r dups[r]; bad = 1 } }
  for (i = 1; i <= nk; i++) { key = korder[i]; if (kn[key] >= 2) {
      split(key, kp, "\034"); sub(/^ /, "", kids[key]); print "CASE\037" kp[2] "\037" kp[3] "\037" kids[key]; bad = 1 } }
  if (mode != "patch") exit
  # --- the patch: ownership of every overlapped case
  for (i = 1; i <= nchk; i++) { id = cid[i]; own[id] = 0; ncs = split(cases[id], cl, "\036")
    for (k = 2; k <= ncs; k++) if (kn[cl[k]] == 1) own[id]++ }
  for (pass = 1; pass <= 2; pass++)
    for (i = 1; i <= nk; i++) { key = korder[i]; if (kn[key] < 2 || (key in owner)) continue
      split(key, kp, "\034"); t = kp[3]
      n = split(kids[key], il, " "); w = ""
      if (pass == 1) {
        if (match(t, /R[0-9]+/)) { rq = substr(t, RSTART, RLENGTH)
          for (k = 1; k <= n; k++) if (creq[il[k]] == rq && (w == "" || num(il[k]) < num(w))) w = il[k] }
      } else {
        for (k = 1; k <= n; k++) if (own[il[k]] == 0 && (w == "" || num(il[k]) < num(w))) w = il[k]
        if (w == "") for (k = 1; k <= n; k++) if (w == "" || num(il[k]) < num(w)) w = il[k]
      }
      if (w != "") { owner[key] = w; own[w]++ } }
  for (i = 1; i <= nchk; i++) { id = cid[i]; ncs = split(cases[id], cl, "\036"); ex = ""
    for (k = 2; k <= ncs; k++) if (kn[cl[k]] >= 2 && owner[cl[k]] != id) { split(cl[k], kp, "\034"); ex = ex (ex == "" ? "" : "\036") "^" esc(kp[3]) "$" }
    if (ex != "") print "PATCH\037" id "\037neg\037" crun[id] "\037" ex }
  for (id in dupof) {
    if (dupreq[id] == creq[dupof[id]]) print "PATCH\037" id "\037remove\037" dupof[id] "\037"
    else print "NOTE\037" id " runs the same command as " dupof[id] " for another requirement: give one of them a filter"
  }
  exit
}')

if [ "$mode" = "report" ]; then
  [ -n "$out" ] || exit 0
  printf '%s\n' "$out" | awk -F '\037' '
    $1 == "RUN" { print "a run command given twice: " $2 }
    $1 == "CASE" { print "a case two checks select: " $2 ": " $3 " (" $4 ")" }'
  printf 'no run command twice and no case in two checks: change a check'"'"'s --filter or --negative-filter (tools/check-suite-dups.sh --patch prints the patch)\n' >&2
  exit 1
fi

# --patch: the notes to standard error, the document to standard output.
printf '%s\n' "$out" | awk -F '\037' '$1 == "NOTE" { print "vbw: " $2 > "/dev/stderr" }'
printf '%s\n' "$out" | awk -F '\037' '$1 == "PATCH" { print $2 "\037" $3 "\037" $4 "\037" $5 }' |
  jq -R -s '
    def addneg($ex; $kind):
      # the run with one more negative pattern, before the first file argument
      . as $run
      | (if .[0] == "env" then (.[1:] | to_entries | map(select(.value | test("^[A-Za-z_][A-Za-z_0-9]*=") | not)) | .[0].key // 0) + 1 else 0 end) as $b
      | ($run[$b] | split("/") | last) as $k
      | ($ex | split("\u001e") | join("|")) as $alt
      | if $k == "bats" then
          (($run | index("--negative-filter")) as $ni
           | if $ni != null then $run | .[$ni + 1] = "(" + .[$ni + 1] + ")|" + $alt
             else ($run | to_entries | map(select(.key > $b and (.value | endswith(".bats") or endswith("/")))) | .[0].key // ($run | length)) as $fi
               | $run[:$fi] + ["--negative-filter", $alt] + $run[$fi:] end)
        else
          ($run | to_entries | map(select(.key > $b and (.value | test("\\.(mjs|js|cjs|ts)$")))) | .[0].key // ($run | length)) as $fi
          | $run[:$fi] + ["--test-skip-pattern", $alt] + $run[$fi:] end;
    [split("\n")[] | select(length > 0) | split("\u001f")]
    | {checks: map(
        if .[1] == "remove" then {id: .[0], remove: ("a duplicate of " + .[2] + ": the same command"), into: .[2]}
        else . as $f | {id: $f[0], run: ($f[2] | fromjson | addneg($f[3]; $f[1]))} end)}'
exit 0
