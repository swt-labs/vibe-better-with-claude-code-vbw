#!/usr/bin/env bash
# Where a milestone's time went (docs/costs.md, "Where the time went"), for vbw ship.
# From the record's costs.runs, costs.proofs and milestone.started: the wall time of
# each part, planning (plan and map runs), building, fixing and QA, each less the
# proofs inside it, proofs (less their waits) and waits, in minutes and as shares of
# VBW's own working time adding up to 100 (largest remainder); the time between
# steps (start to ship less that working time) on a line of its own, outside the
# shares. A part with no recorded figure, and the time between steps when the
# milestone has no recorded start, are unknown, never 0. JSON only through jq.

# shiptime_lines MILESTONE NOW: two lines, the time of each part and the time
# between steps, from the record on stdin.
shiptime_lines() {
  jq -r --arg m "$1" --arg now "$2" '
    def ts: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
    def mins: . / 60 | round;
    [(.costs.runs // [])[] | select(.milestone == $m and .started != null and .ended != null)
      | {kind, a: (.started | ts), b: (.ended | ts)}] as $runs
    | [(.costs.proofs // [])[] | select(.milestone == $m and .started != null and .ended != null)
      | {a: (.started | ts), b: (.ended | ts), wait: (.wait // 0)}] as $proofs
    | def inside($r): [$proofs[] | ([.b, $r.b] | min) - ([.a, $r.a] | max) | select(. > 0)] | add // 0;
      def runs($kinds): [$runs[] | select(.kind | IN($kinds[])) | (.b - .a) - inside(.)] | add // 0;
      ($runs | length) as $nr | ($proofs | length) as $np
      | [{n: "planning", s: (if $nr == 0 then null else runs(["plan", "map"]) end)},
         {n: "building", s: (if $nr == 0 then null else runs(["build"]) end)},
         {n: "fixing", s: (if $nr == 0 then null else runs(["fix"]) end)},
         {n: "QA", s: (if $nr == 0 then null else runs(["qa"]) end)},
         {n: "proofs", s: (if $np == 0 then null else ([$proofs[] | (.b - .a) - .wait | if . < 0 then 0 else . end] | add) end)},
         {n: "waits", s: (if $np == 0 then null else ([$proofs[] | .wait] | add) end)}] as $parts
      | ([$parts[] | .s | select(. != null)] | add // 0) as $total
      | ([$parts[] | select(.s != null) | .s * 100 / $total | floor] | add // 0) as $given
      | (if $total == 0 then [] else
           [$parts | to_entries[] | select(.value.s != null) | {i: .key, f: ((.value.s * 100 / $total) - (.value.s * 100 / $total | floor))}]
           | sort_by(-.f, .i) | .[:(100 - $given)] | map(.i) end) as $extra
      | ($parts | to_entries | map(
          .key as $i | .value
          | if .s == null then "\(.n) unknown"
            else "\(.n) \(.s | mins) min (\(if $total == 0 then 0 else (.s * 100 / $total | floor) + (if $extra | index($i) then 1 else 0 end) end)%)" end)
        | "time: " + join(", ")),
        ("time between steps: "
          + (if (.milestone.started // null) == null then "unknown"
             else "\(((($now | ts) - (.milestone.started | ts)) - $total) | if . < 0 then 0 else . end | mins) min" end))
  '
}
