#!/usr/bin/env bash
[ -z "${VBW_LOADED_RECORD:-}" ] || return 0 # load once per process (R299)
VBW_LOADED_RECORD=1
# The single writer of .vbw/record.json. Every mutation goes through
# record_update: lock, apply one jq program, validate, rename into place.

VBW_LOCK_STALE_SECONDS=30
# A lock whose holder still runs is broken only past this age, for a holder id
# the system has since given to another process.
VBW_LOCK_HELD_SECONDS=600

# Print the first violation of FILE (empty output = valid). Status 1 if invalid.
# A file that is not JSON is "unparseable JSON"; JSON the validator cannot even
# walk (a field of the wrong type: .milestone a number) is named as such, with
# jq's own words, never mistaken for a broken file.
record_violation() {
  local out why
  if ! out=$(jq -c --slurpfile interview "$VBW_LIB/interview.json" -f "$VBW_LIB/record.jq" "$1" 2>/dev/null); then
    if jq empty "$1" > /dev/null 2>&1; then
      why=$(jq -c --slurpfile interview "$VBW_LIB/interview.json" -f "$VBW_LIB/record.jq" "$1" 2>&1 > /dev/null | head -n 1)
      why=${why#jq: error*: }
      printf 'a field has the wrong type (%s)\n' "${why:-the validator stopped}"
    else
      printf 'unparseable JSON\n'
    fi
    return 1
  fi
  [ "$out" = "[]" ] && return 0
  printf '%s\n' "$out" | jq -r '.[0]'
  return 1
}

# Schemas 1 to VBW_SCHEMA_MAX are read. Every record this VBW writes is format 4 (D232):
# the protected field (the sorted list of every file a check protects) near its top, so
# the guards never read the checks (R150); its schema is computed by record-schema.jq,
# the one definition (R247), so an older VBW says the project needs a newer VBW instead
# of calling the record corrupt. Records of schemas 1 to 3 written by an older VBW
# are read and become format 4 on their next write.
VBW_SCHEMA_MAX=25

# The schema of the record at FILE when it is a number above the highest this
# VBW reads (written by a newer VBW); empty and status 1 otherwise. A
# non-numeric or damaged schema is not "newer": it stays corrupt.
record_newer_schema() {
  local n
  n=$(jq -r --argjson max "$VBW_SCHEMA_MAX" 'if (.schema | type) == "number" and .schema > $max then .schema else empty end' "$1" 2> /dev/null) || return 1
  [ -n "$n" ] && printf '%s\n' "$n"
}

# Die (exit 4) when the record was written by a newer VBW. The line names the VBW that
# wrote the record (the writer file, R272) and the one loaded; a record without a writer
# file, or one whose writer file names the loaded version (a development checkout that
# raised the schema without a new version number), names the schema numbers instead.
record_refuse_newer() {
  local n w loaded fix
  n=$(record_newer_schema "$VBW_RECORD") || return 0
  loaded=$(jq -r '.version // "unknown"' "$VBW_PLUGIN/.claude-plugin/plugin.json" 2> /dev/null || echo unknown)
  fix="Update VBW (/vbw:update), then restart Claude Code; for a development checkout start Claude Code with --plugin-dir <checkout>/plugin (--plugin-dir: Claude Code loads VBW from that folder instead of the installed copy)"
  w=$(jq -r '.version // empty | strings' "$VBW_RUNTIME/writer.json" 2> /dev/null || true)
  if [ -n "$w" ] && [ "$w" != "$loaded" ]; then
    vbw_die "this project needs a newer VBW: its record was written by VBW $w, and this session loaded VBW $loaded. $fix" 4
  fi
  vbw_die "this project needs a newer VBW: its record was written with schema $n, and this session loaded VBW $loaded, which reads up to schema $VBW_SCHEMA_MAX. $fix" 4
}

# record_version_read: the loaded VBW's version, for the writer file (R279). When the proof
# names a file in VBW_KERNEL_READS (one per unit it runs), this read is the kernel's own
# bookkeeping, not the caller's: the file's absolute path is logged there and plugin.json's
# access time is left as it was (a stamp taken before the read, set back after), so the
# proof can tell it from a unit that reads the version itself. Every other read of the
# version (vbw version, the newer-schema message) is the caller's and untouched.
# Kernels of one unit record at the same moment (they share VBW_KERNEL_READS): a kernel that
# took its stamp after another's read would put that read's time back, so the lock beside the
# log is held from the stamp to the restore (R373).
record_version_read() {
  local f=$VBW_PLUGIN/.claude-plugin/plugin.json stamp="" v lock=""
  if [ -n "${VBW_KERNEL_READS:-}" ] && [ -f "$f" ]; then
    lock=$VBW_KERNEL_READS.lock
    vbw_lock_take "$lock" "the kernel's reads of the version"
    stamp=$(mktemp "$VBW_RUNTIME/atime.XXXXXX" 2> /dev/null) || stamp=
    if [ -n "$stamp" ] && touch -a -r "$f" "$stamp" 2> /dev/null; then
      printf '%s\n' "$f" >> "$VBW_KERNEL_READS" 2> /dev/null || true
    else
      [ -z "$stamp" ] || rm -f "$stamp" 2> /dev/null || true
      stamp=
      vbw_guard_drop "$lock"
      lock=
    fi
  fi
  v=$(jq -r '.version // "unknown"' "$f" 2> /dev/null || echo unknown)
  if [ -n "$stamp" ]; then
    touch -a -r "$stamp" "$f" 2> /dev/null || true
    rm -f "$stamp" 2> /dev/null || true
  fi
  [ -z "$lock" ] || vbw_guard_drop "$lock"
  vbw_out '%s\n' "$v"
}

# The writer file (R272): .vbw/runtime/writer.json, {version, schema}: the VBW that last
# wrote the record and the record's schema, so an older VBW can name both versions. Written
# beside every record write, atomically; a failed write never fails the record write.
record_writer_write() {
  local t v
  # The loaded VBW's version does not change under a running command: read once per process (R326).
  [ -n "${RECORD_WRITER_VERSION:-}" ] || RECORD_WRITER_VERSION=$(record_version_read)
  v=$RECORD_WRITER_VERSION
  t=$(mktemp "$VBW_RUNTIME/writer.XXXXXX" 2> /dev/null) || return 0
  if jq -c --arg v "$v" '{version: $v, schema}' "$VBW_RECORD" > "$t" 2> /dev/null; then
    mv "$t" "$VBW_RUNTIME/writer.json" 2> /dev/null || rm -f "$t" 2> /dev/null || true
  else
    rm -f "$t" 2> /dev/null || true
  fi
  return 0
}

# The glance: the record cut down to what the status line and the guards read
# (R149, R150): schema, lease and protected exactly as the record has them
# (protected left out only when the record has none, as an older VBW wrote it),
# besides the loop (session, started_at, ended; null without one), which the Bash
# guard reads, and the status line's fields. Both read it instead of the record, so
# neither parses a record of megabytes. It is never a source of truth (D238):
# the guards trust it only while it is strictly newer than the record, and
# otherwise read the record. Call with the record lock held. It is built in a
# temporary file and renamed into place, so it is never half-written.
record_glance_write() {
  local tmp holder=/dev/null
  tmp=$(mktemp "$VBW_RUNTIME/glance.XXXXXX" 2> /dev/null) || return 0
  vbw_guard_add file "$tmp"
  [ -r "$VBW_RUNTIME/holder.json" ] && [ -f "$VBW_RUNTIME/holder.json" ] && holder=$VBW_RUNTIME/holder.json
  if jq -c --rawfile h "$holder" '.milestone.id as $m | {schema, lease}
      + (if has("protected") then {protected} else {} end)
      + {loop: (.loop | if type == "object" then {session, started_at, ended} else null end),
      project, milestone, settings, main_checks: [.checks[]? | select(.main == true) | .id], shipped: [(.shipped // [])[] | select(.id == $m)],
      requirements: [.requirements[]? | select(.milestone == $m)],
      plans: [.plans[]? | select(.status == "building")],
      holder: (($h | try fromjson catch null) as $f
        | if ($f | type) == "object" and .lease != null and $f.run == .lease.run
          then {run: $f.run, session: ($f.session // null), session_name: ($f.session_name // null), head: ($f.head // null)} else null end)}' \
    "$VBW_RECORD" > "$tmp" 2> /dev/null; then
    record_open_marker "$tmp"
    mv "$tmp" "$VBW_RUNTIME/glance.json" 2> /dev/null || true
  fi
  vbw_guard_drop "$tmp"
  rm -f "$tmp" 2> /dev/null || true
}

# record_open_marker GLANCE: keep .vbw/runtime/run-open, an empty file that
# exists exactly while the record shows an open run lease, so a guard that
# cannot run jq (broken, missing, timed out) can still tell with a plain
# file test that a run is open (R165). Written only from a glance that was just
# built from a readable record: an unreadable record never reaches here, so the
# marker then stays as it was. Created by rename, so it is never half-written.
record_open_marker() {
  local m="$VBW_RUNTIME/run-open" t
  if [ "$(jq -r '.lease != null' "$1" 2> /dev/null)" = true ]; then
    [ -f "$m" ] && return 0
    t=$(mktemp "$VBW_RUNTIME/run-open.XXXXXX" 2> /dev/null) || return 0
    mv "$t" "$m" 2> /dev/null || rm -f "$t" 2> /dev/null || true
  else
    rm -f "$m" 2> /dev/null || true
  fi
}

# record_back FILE: set FILE's time one second back (touch -A on macOS and BSD,
# -r with -d on GNU; when neither works the time stays and the guards simply
# read the record). Done to a new record before it is renamed into place, so the
# glance written after it is strictly newer even when compared in whole seconds.
record_back() {
  touch -A -01 "$1" 2> /dev/null || touch -r "$1" -d '-1 second' "$1" 2> /dev/null || true
}

# record_glance_forward: a glance a read just rewrote is always set one second after
# the record (touch -r with -A on macOS and BSD, -d on GNU), so it is strictly
# newer even in whole seconds. The record and its time stay as they are; when
# neither touch works the guards read the record, as before.
record_glance_forward() {
  [ -f "$VBW_RUNTIME/glance.json" ] || return 0
  touch -r "$VBW_RECORD" -A 01 "$VBW_RUNTIME/glance.json" 2> /dev/null \
    || touch -r "$VBW_RECORD" -d '+1 second' "$VBW_RUNTIME/glance.json" 2> /dev/null || true
}

# True when the glance is a regular file strictly newer than the record.
record_glance_current() {
  [ -f "$VBW_RUNTIME/glance.json" ] && [ "$VBW_RUNTIME/glance.json" -nt "$VBW_RECORD" ]
}

# The digest of the record last found correct (R249): .vbw/runtime/validated.json
# holds {record, validator}, the sha256 of the record's bytes and of the validator's
# own text (record.jq, record-schema.jq, interview.json, in that order) and the top
# schema it reads, because the refusal of a newer schema depends on that too. A record
# whose bytes and validator match it is not validated again; any other bytes are. It also
# holds text_breaks: true when those bytes hold a break that names its rule by text (R258).
# A runtime folder that cannot be read or written is never an error: the digest is
# simply not kept.
record_validator_digest() {
  { printf '%s\n' "$VBW_SCHEMA_MAX"; cat "$VBW_LIB/record.jq" "$VBW_LIB/record-schema.jq" "$VBW_LIB/interview.json" 2> /dev/null; } | vbw_sha256
}

# record_digest_matches FILE: true when the digest file names FILE's bytes and the validator;
# RECORD_TEXT_BREAKS then says what it holds of them.
record_digest_matches() {
  local want got
  [ -f "$VBW_RUNTIME/validated.json" ] || return 1
  vbw_sha256_into got < "$1" 2> /dev/null || return 1
  # Bytes this process found validated, or wrote itself as validated, are known so (RECORD_KNOWN_SHA):
  # the digest file is not read again for them (R326).
  if [ -n "$got" ] && [ "$got" = "${RECORD_KNOWN_SHA:-}" ]; then
    RECORD_TEXT_BREAKS=$RECORD_KNOWN_TB
    return 0
  fi
  want=$(jq -r '"\(.record) \(.validator) \(.text_breaks // false)"' "$VBW_RUNTIME/validated.json" 2> /dev/null) || return 1
  record_validator_digest_set
  [ "${want% *}" = "$got $RECORD_VALIDATOR" ] || return 1
  RECORD_TEXT_BREAKS=${want##* }
  RECORD_KNOWN_SHA=$got
  RECORD_KNOWN_TB=$RECORD_TEXT_BREAKS
}

# record_validator_digest_set: RECORD_VALIDATOR holds record_validator_digest, worked out once per
# vbw process (the validator's files do not change under a running command); call it in the
# current shell, never in $(...), so the answer stays (R326).
record_validator_digest_set() {
  [ -n "${RECORD_VALIDATOR:-}" ] || read -r RECORD_VALIDATOR < <(record_validator_digest)
}

# record_digest_write FILE [true]: keep the digest of FILE's bytes (a temporary name, then a
# rename); true when they hold a break that names its rule by text.
record_digest_write() {
  local rec t extra=
  [ "${2:-}" != true ] || extra=',"text_breaks":true'
  vbw_sha256_into rec < "$1" 2> /dev/null || return 0
  [ -n "$rec" ] || return 0
  record_validator_digest_set
  t=$(mktemp "$VBW_RUNTIME/validated.XXXXXX" 2> /dev/null) || return 0
  if printf '{"record":"%s","validator":"%s"%s}\n' "$rec" "$RECORD_VALIDATOR" "$extra" > "$t" 2> /dev/null; then
    mv "$t" "$VBW_RUNTIME/validated.json" 2> /dev/null || rm -f "$t" 2> /dev/null || true
    RECORD_KNOWN_SHA=$rec
    RECORD_KNOWN_TB=false
    [ -z "$extra" ] || RECORD_KNOWN_TB=true
  else
    rm -f "$t" 2> /dev/null || true
  fi
  return 0
}

# record_warm: ask the digest file about the record in this shell, so what it says (the validator's
# digest, the record's bytes found validated) stays for every record_read after it, each of which
# runs in a command substitution and keeps nothing of its own (R326). Answers nothing.
record_warm() {
  record_digest_matches "$VBW_RECORD" || true
}

# The validated record on stdout; exit 3 if it is corrupt, 4 if it is newer.
# A glance that is missing, not a regular file or not strictly newer than the
# record (after a checkout, a reset, a hand edit, or a record an older VBW wrote)
# is rewritten here under the lock, so the first vbw command brings it up to
# date. The record and its file time are never changed.
record_read() {
  local v
  # Bytes the digest names were validated by this validator, which refuses a newer schema: the
  # schema probe (a parse of the whole record) is only for any other bytes (R249).
  if ! record_digest_matches "$VBW_RECORD"; then
    record_refuse_newer
    v=$(record_violation "$VBW_RECORD") || vbw_die "record is corrupt: $v ($VBW_RECORD)" 3
    RECORD_TEXT_BREAKS=$(jq '[.plans[]?.mutations[]?.rule? | objects | has("text")] | any' "$VBW_RECORD")
    record_digest_write "$VBW_RECORD" "$RECORD_TEXT_BREAKS"
  fi
  if ! record_glance_current; then
    (
      vbw_guard_reset
      mkdir -p "$VBW_RUNTIME" 2> /dev/null || exit 0
      record_lock
      record_glance_current || { record_glance_write; record_glance_forward; }
      record_unlock
    ) || true
  fi
  # R258: a break that still names its rule by text counts for the rule of that text on
  # every read, not only after the first write. The digest says whether this pass is needed,
  # so a record with none pays nothing.
  if [ "$RECORD_TEXT_BREAKS" = true ]; then
    jq -L "$VBW_LIB" 'include "record-schema"; breaks_by_place' "$VBW_RECORD"
  else
    cat "$VBW_RECORD"
  fi
}

record_unlock() {
  vbw_guard_drop "$VBW_RUNTIME/lock"
}

# vbw_lock_seconds: the clock the 5 s counts of the note lock, the slot store's lock
# and the alone-check gate read: VBW_LOCK_CLOCK when set (a test injects whole
# seconds, one per look), else bash's SECONDS. Real SECONDS once ticked during a case
# on Ubuntu 26.04 and a 5 s count read 4 tries (T206, PR #740). A count that never
# goes down between two reads.
vbw_lock_seconds() {
  printf '%s\n' "${VBW_LOCK_CLOCK:-$SECONDS}"
}

# vbw_lock_alive PID: true while process PID runs (kill -0 is only a liveness
# probe; a process of another user answers "not permitted" and counts as running).
vbw_lock_alive() {
  local e
  e=$(kill -0 "$1" 2>&1) && return 0
  case "$e" in *ermitted*) return 0 ;; esac
  return 1
}

# vbw_lock_holder LOCK: the holder's process id, only when the whole line is
# there. A lock read while its holder is still writing the id shows part of it
# ("69" of "6980"): that once named a process that does not run and broke a
# live writer's lock. Without the line's newline the id is unknown (empty).
vbw_lock_holder() {
  local pid=""
  { IFS= read -r pid < "$1"; } 2> /dev/null || pid=""
  case "$pid" in "" | *[!0-9]*) pid="" ;; esac
  printf '%s' "$pid"
}

# True when the lock is abandoned. A lock names its holder's process id: it is
# abandoned once that process has ended, and while it runs only past
# VBW_LOCK_HELD_SECONDS. Age alone once broke the lock of a writer still at work
# on a busy machine (a write over 30 s), and two writes overlapped: updates were
# lost with no error (2026-10-19). A lock without a readable id (just created,
# or a directory an older VBW left) goes by age. An age that cannot be read (the
# lock vanished between the two looks, as happens under contention) is never
# "stale": treating it as age 0 once let a waiter delete a lock another writer
# had just taken (lost updates, CI 2.0.2).
vbw_is_stale() {
  local m pid
  [ -e "$1" ] || return 1
  pid=$(vbw_lock_holder "$1")
  m=$(vbw_mtime "$1")
  if [ -n "$pid" ]; then
    if ! vbw_lock_alive "$pid"; then
      # The holder may have ended normally after its id was read, and a new
      # writer taken the lock: only a lock that still names the ended holder is
      # abandoned (an ended process can no longer release it).
      [ "$(vbw_lock_holder "$1")" = "$pid" ]
      return
    fi
    [ "$m" -gt 0 ] && [ $(( $(date +%s) - m )) -gt "$VBW_LOCK_HELD_SECONDS" ]
    return
  fi
  [ "$m" -gt 0 ] && [ $(( $(date +%s) - m )) -gt "$VBW_LOCK_STALE_SECONDS" ]
}

# Take the project lock. An abandoned lock (vbw_is_stale) is broken, but only
# while holding the "break" mutex and after re-checking that it is still
# abandoned, so two processes can never both break it and one delete the
# other's fresh lock. No signals: kill -0 only asks whether the holder runs.
record_lock() {
  [ -d "$VBW_RUNTIME" ] || mkdir -p "$VBW_RUNTIME"
  vbw_lock_take "$VBW_RUNTIME/lock" "record"
}

# vbw_lock_create LOCK: create the lock file LOCK holding this process's id,
# failing when it exists. It
# uses bash's own noclobber open (O_CREAT|O_EXCL), never an outside tool: the
# Rust mkdir of Ubuntu 25.10 and 26.04 succeeds on an existing directory, so a
# mkdir lock let two writers in (lost writes, CI 2026-10-09). A lock directory
# left by an older VBW exists too, so it still excludes.
vbw_lock_create() {
  local r o="$-"
  set -C
  { printf '%s\n' "$$" > "$1"; } 2> /dev/null
  r=$?
  case "$o" in *C*) ;; *) set +C ;; esac
  return "$r"
}

# vbw_lock_dir DIR: take the lock folder DIR, whose owner file DIR/pid holds
# this process's id; fails when another process holds it. The folder is made
# with mkdir as before (an older VBW's lock of the same name still excludes),
# but only the owner file's exclusive create (vbw_lock_create) takes the lock:
# when several racing mkdir calls for one new folder all succeed (uutils mkdir,
# Ubuntu 26.04), only one of them creates DIR/pid.
vbw_lock_dir() {
  mkdir "$1" 2> /dev/null && vbw_lock_create "$1/pid"
}

# vbw_lock_takeover OWNERFILE OWNER: take over a lock whose owner file OWNERFILE
# (the lock file itself, or DIR/pid of a lock folder) names OWNER, a process
# that is gone (empty: an owner that never wrote its id). Two runs that find the
# same dead owner must not both win, and neither may remove a lock a third run
# took over in between, so the file is never deleted where it stands: it is
# renamed (atomic: one of the runs gets it), the renamed file is checked to name
# OWNER still, and only then deleted and the lock claimed by the exclusive
# create. A file that names someone else was a fresh lock taken in between: it
# is linked back at once and the lock stays with its new owner. Returns 0 holding
# the lock, 1 when it does not.
vbw_lock_takeover() {
  local old="$1.old.$$"
  if [ ! -e "$1" ]; then
    # A lock folder whose owner never wrote its id: the exclusive create decides.
    [ -z "$2" ] && [ -d "${1%/*}" ] && vbw_lock_create "$1"
    return
  fi
  mv "$1" "$old" 2> /dev/null || return 1
  if [ "$(vbw_lock_holder "$old")" = "$2" ]; then
    rm -f "$old"
    vbw_lock_create "$1"
  else
    ln "$old" "$1" 2> /dev/null || true
    rm -f "$old"
    return 1
  fi
}

# vbw_lock_remove LOCK: remove a lock file, or a lock directory an older VBW left.
vbw_lock_remove() {
  rm -f "$1" 2> /dev/null || rmdir "$1" 2> /dev/null || true
}

# vbw_lock_take LOCK WHAT: take the lock LOCK, as described above; it is
# released by vbw_guard_drop (and by the interrupt cleanup).
vbw_lock_take() {
  local lock="$1" brk="$1.break" deadline seen="" m
  # The wait counts from the last time the lock changed hands (its time moved):
  # a long queue of writers on a busy machine is progress, never a reason to
  # give up. One holder that keeps the lock twice the stale window (a deadlock,
  # or a write far slower than any seen) makes the waiter stop with an error;
  # it is never broken while it runs (vbw_is_stale), so no write is lost.
  # Counted from the first wait: a lock taken at once reads no clock (R326).
  deadline=
  until vbw_lock_create "$lock"; do
    [ -n "$deadline" ] || deadline=$(( $(date +%s) + 2 * VBW_LOCK_STALE_SECONDS ))
    m=$(vbw_mtime "$lock")
    if [ "$m" != "$seen" ]; then
      seen=$m
      deadline=$(( $(date +%s) + 2 * VBW_LOCK_STALE_SECONDS ))
    fi
    if vbw_is_stale "$lock"; then
      vbw_is_stale "$brk" && vbw_lock_remove "$brk"
      if vbw_lock_create "$brk"; then
        vbw_is_stale "$lock" && vbw_lock_remove "$lock"
        vbw_lock_remove "$brk"
        continue
      fi
    fi
    [ "$(date +%s)" -le "$deadline" ] || vbw_die "$2 is locked by another vbw process ($lock)"
    sleep 0.05
  done
  vbw_guard_add lock "$lock"
}

# record_update FILTER [jq options...]: apply FILTER to the record atomically.
# The new record must validate, or nothing changes and the violation is shown.
record_update() {
  local filter="$1" tmp v
  shift
  record_digest_matches "$VBW_RECORD" || record_refuse_newer
  record_lock
  # Bytes the digest names were validated by this validator (R249): only the record this
  # write makes is validated, not again the one it starts from.
  if ! record_digest_matches "$VBW_RECORD"; then
    record_refuse_newer
    v=$(record_violation "$VBW_RECORD") || vbw_die "record is corrupt: $v ($VBW_RECORD)" 3
  fi
  tmp=$(mktemp "$VBW_RUNTIME/record.XXXXXX") || vbw_die "cannot create a temporary file in $VBW_RUNTIME"
  vbw_guard_add file "$tmp"
  # Every write produces format 4 (D232, R150): the schema the table in record-schema.jq
  # gives (R247) and protected, the sorted list of every string in the checks' files,
  # each once ([] without checks or files). Key order: schema, lease, protected,
  # checks, then the rest, so the guards read the beginning of the file alone (R149,
  # R150). An older record (schema 1 to 3) becomes format 4 here.
  jq "$@" -L "$VBW_LIB" "include \"record-schema\"; $filter
    | breaks_by_place | breaks_with_digests | breaks_digests_list | {schema: schema_of, lease: (.lease // null),
       protected: ([(.checks // [])[]? | objects | .files? | arrays | .[] | strings] | unique)}
      + (if has(\"checks\") then {checks} else {checks: []} end) + del(.schema, .lease, .protected, .checks)" "$VBW_RECORD" > "$tmp" 2>/dev/null || vbw_die "internal error: record update failed"
  v=$(record_violation "$tmp") || vbw_die "refused: $v"$'\n'"Next: nothing was written; give the command a valid value (the line above names what would break), or run vbw doctor if the record itself is damaged"
  # The new record's time goes one second back, the old glance goes, and the
  # new glance is written after the record: it is strictly newer than the record
  # (even in whole seconds), a failed glance write leaves no glance that looks
  # current, and the record write never fails because of the glance.
  record_back "$tmp"
  rm -f "$VBW_RUNTIME/glance.json" 2> /dev/null || true
  mv "$tmp" "$VBW_RECORD"
  vbw_guard_drop "$tmp"
  if [ -n "${RECORD_DEFER:-}" ]; then
    # The caller's next write rewrites the digest, the writer file and the glance (R326): what
    # this process validated is known to it, and a reader that finds no glance newer than the
    # record reads the record, as it does after a checkout.
    vbw_sha256_into RECORD_KNOWN_SHA < "$VBW_RECORD"
    RECORD_KNOWN_TB=false
  else
    record_digest_write "$VBW_RECORD"
    record_writer_write
    record_glance_write
  fi
  record_unlock
}

# record_gitignore: VBW's one writer of .vbw/.gitignore: runtime/ plus the lines that
# un-hide its own plan files from a project-wide ignore rule (*.json, *.md). A missing
# file is written whole; an existing one gets only the lines it lacks (exact line
# match), every existing line kept, a complete file left byte-identical.
# Returns 0 when it wrote something, 1 when it changed nothing.
record_gitignore() {
  local f="${VBW_DIR:-$VBW_ROOT/.vbw}/.gitignore" line wrote=1 l have=$'\n'
  [ -d "${f%/*}" ] || mkdir -p "${f%/*}"
  # The file's lines are read once, in bash: no process per line asked (R326).
  if [ -f "$f" ]; then
    while IFS= read -r l || [ -n "$l" ]; do have+=$l$'\n'; done < "$f"
  fi
  for line in 'runtime/' '!record.json' '!spec.md' '!map.md' '!.gitignore'; do
    if [ ! -f "$f" ] || { case "$have" in *$'\n'"$line"$'\n'*) false ;; *) true ;; esac; }; then
      # A last line without its newline gets one before the appended line.
      if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then printf '\n' >> "$f"; fi
      printf '%s\n' "$line" >> "$f"
      have+=$line$'\n'
      wrote=0
    fi
  done
  return "$wrote"
}

# record_hidden: one line per own file (record, spec, map, .gitignore) that exists, is
# untracked and that git still ignores: "FILE is hidden from git by SOURCE:LINE:PATTERN:
# remove that line, or change it to .vbw/runtime/", the source as git check-ignore -v
# gives it. Prints nothing and returns 1 when no own file is hidden. Run from the root.
record_hidden() {
  local f src ln pat _path found=1 tracked=$'\n' own=()
  for f in .vbw/record.json .vbw/spec.md .vbw/map.md .vbw/.gitignore; do
    [ -f "$f" ] && own+=("$f")
  done
  [ ${#own[@]} -gt 0 ] || return 1
  # One listing says which of them git tracks (R326), not one question each.
  while IFS= read -r -d '' _path; do tracked+=$_path$'\n'; done < <(git ls-files -z -- "${own[@]}" 2> /dev/null)
  for f in "${own[@]}"; do
    case "$tracked" in *$'\n'"$f"$'\n'*) continue ;; esac
    # -z: source, line, pattern, path, each ended by NUL. A negated pattern (!...) is
    # git's report of an un-hide, not of an ignore.
    { IFS= read -r -d '' src && IFS= read -r -d '' ln && IFS= read -r -d '' pat && IFS= read -r -d '' _path; } \
      < <(printf '%s\0' "$f" | git check-ignore -v -z --stdin 2> /dev/null) || continue
    case "$pat" in '!'*) continue ;; esac
    printf '%s is hidden from git by %s:%s:%s: remove that line, or change it to .vbw/runtime/\n' "$f" "$src" "$ln" "$pat"
    found=0
  done
  return "$found"
}

# record_commit [--strict] MESSAGE [FILE...]: commit VBW's own files that changed (.vbw/spec.md,
# .vbw/record.json, .vbw/map.md, .vbw/.gitignore and the protected check
# files) with `git commit --only`, so the user's staged work stays staged.
# Called when a run ends, at approval and at ship. With FILE... (paths from the
# project root) only those of VBW's files are considered, so a command that
# writes the record alone never takes the user's edit of the spec with it
# (vbw todo). Nothing changed: no commit.
# A failing commit (no git identity, a hook) warns with git's own reason, keeps it
# as a step of its own (lib/commit-failure.sh) and never undoes the step; with --strict as first argument it prints the reason
# alone and returns 1, for a caller that must stop (vbw approve).
record_commit() {
  local strict=0
  [ "${1:-}" != "--strict" ] || { strict=1; shift; }
  # The kept failure (R287) lives in its own file, loaded when a commit is made.
  [ "$(type -t commit_failure_keep)" = function ] || {
    # shellcheck source=commit-failure.sh
    . "$VBW_LIB/commit-failure.sh"
  }
  local msg="$1" own=() f why hidden dirty rc=0
  shift
  local only=("$@")
  (
    # A subshell starts without the parent's traps: it guards only its own lock.
    vbw_guard_reset
    cd "$VBW_ROOT" || exit 1
    # An existing project gets the un-hide lines at its next VBW commit.
    record_gitignore || true
    if [ ${#only[@]} -gt 0 ]; then
      for f in "${only[@]}"; do [ -f "$f" ] && own+=("$f"); done
      case " ${own[*]+"${own[*]}"} " in *" .vbw/.gitignore "*) ;; *) [ -f .vbw/.gitignore ] && own+=(.vbw/.gitignore) ;; esac
    else
      for f in .vbw/spec.md .vbw/record.json .vbw/map.md .vbw/.gitignore; do [ -f "$f" ] && own+=("$f"); done
      while IFS= read -r -d '' f; do [ -f "$f" ] && own+=("$f"); done \
        < <(jq -j '[.checks[].files // [] | .[]] | unique[] | . + "\u0000"' "$VBW_RECORD")
    fi
    [ ${#own[@]} -gt 0 ] || exit 0
    # A rule that hides a file the lines cannot un-hide (the whole folder) is said, never
    # skipped silently: strict, it is the failure; otherwise a warning and the rest goes on.
    if hidden=$(record_hidden); then
      if [ "$strict" = 1 ]; then
        printf '%s\n' "$hidden" >&2
        commit_failure_keep "$msg" "$hidden" "${own[@]}"
        exit 1
      fi
      printf '%s\n' "$hidden" | sed 's/^/vbw: warning: /' >&2
    fi
    # Each file in the repository that tracks it: a check file in a submodule is
    # committed in the submodule (vbw_commit_paths).
    vbw_dirty_files_into dirty "${own[@]}" 2> /dev/null || dirty=
    [ -n "$dirty" ] || exit 0
    record_lock
    if why=$(vbw_commit_paths "$msg" "" "${own[@]}" 2>&1 || { printf '%s' "${VBW_COMMIT_ERR:-}"; exit 1; }); then
      record_unlock
      # A commit that works ends a kept failure (R298).
      commit_failure_clear
      exit 10
    fi
    record_unlock
    # Every failure is kept as a step of its own (R287): the hook's reason, never a skipped hook.
    commit_failure_keep "$msg" "$why" "${own[@]}"
    if [ "$strict" = 1 ]; then
      printf '%s\n' "$why" >&2
    else
      printf 'vbw: warning: could not commit VBW files (%s): %s; commit them yourself\n' "$msg" "$why" >&2
    fi
    exit 1
  ) || rc=$?
  # Status 10: committed. The commit ran in the subshell, so what this process kept of git is no longer true.
  [ "$rc" = 0 ] || vbw_git_forget
  [ "$rc" != 10 ] || rc=0
  [ "$rc" = 0 ] || [ "$strict" = 0 ]
}

# The rigor definitions (rigor-defs.jq) come into every program that starts with VBW_JQ_DEFS through
# jq's own include, so jq reads that file where such a program runs and this file reads it never (R372):
# the folder in the include is VBW_LIB, a jq string (a backslash or a quote in it is escaped). An include
# must come before every definition, so a program that has other definitions before VBW_JQ_DEFS starts
# with VBW_JQ_INCLUDE and carries VBW_JQ_BODY (VBW_JQ_DEFS without the include) where it carried VBW_JQ_DEFS.
VBW_JQ_SEARCH=$VBW_LIB
case $VBW_LIB in *[\\\"]*) VBW_JQ_SEARCH=$(printf '%s' "$VBW_LIB" | sed 's/[\\"]/\\&/g') ;; esac
# shellcheck disable=SC2034 # used by cmd-next.sh
VBW_JQ_INCLUDE='include "rigor-defs" {search: "'"$VBW_JQ_SEARCH"'"};
'

# jq helper, prepended to update filters: the next free id with prefix P;
# next_fix_id: the next fix id, past those a parked milestone freed (T163).
# shellcheck disable=SC2016,SC2034 # jq text, not shell; used by the cmd-*.sh files
# covers($p): a plan file entry covers PATH: the same path, or a directory
# entry (ending in /) with PATH under it; two file lists overlap when either
# covers the other ("*" is any file). wave($done; $ws): of these plans, the next
# build wave: those whose after-plans are all in $done, no two clashing (see clash).
# vbw next and the approval's waves line both use it (D166).
VBW_JQ_BODY='def next_id($p): (([.[]?.id | ltrimstr($p) | tonumber?] | max) // 0) + 1 | "\($p)\(.)";
def next_fix_id: (.fixes + [(.parked // [])[].ids[]? | select(startswith("F")) | {id: .}]) | next_id("F");
def covers($p): . as $e | $e == $p or (($e | endswith("/")) and ($p | startswith($e)));
# tf_forms: the test file forms of a record or a parsed spec, always an array of
# {name, dir, run, files}: the one-form {run, files} reads as an unnamed form at the root.
def tf_forms: (.test_files // null) | if . == null then [] elif type == "object" then [{name: null, dir: null, run, files}] else . end;
# A pathspec without its exclude prefix (:!, :^ or :(exclude)); the same def is in spec.jq and in the validator.
def pathspec_path: sub("^(:!|:\\^|:\\(exclude\\))"; "");
# One test file form for a message: "[NAME: ]RUN (files PATHSPECS[, in DIR/])".
def tf_say: (if .name == null then "" else .name + ": " end) + (.run | join(" "))
  + " (files \(.files | join(" "))" + (if .dir == null then "" else ", in \(.dir)/" end) + ")";
# A text names $f (a path or a commit) as a word of its own: a closing dot of a sentence, or a
# leading ./, does not hide it; NOTES.md names neither NOTES.md.bak nor docs/NOTES.md.
def names($f): split($f) as $s | any(range(0; ($s | length) - 1);
  ($s[.] | test("(^|[^A-Za-z0-9_./-])(\\./)?$")) and ($s[. + 1] | test("^\\.*([^A-Za-z0-9_./-]|$)")));
def overlaps($a; $b): any($a[], $b[]; . == "*") or any($a[]; . as $x | any($b[]; . as $y | ($x | covers($y)) or ($y | covers($x))));
def proof_complete: (.evidence.commands // {}) as $m | .evidence.full != false
  or ((($m | has("quick")) and $m.quick.status != "skipped" and ($m | has("test") | not)) | not)
     and all($m | to_entries[] | select(.key != "quick"); .value.status != "skipped");
# The workspace input of the wave rule (R315, lib/workspace.sh): the names a pack or the spec gives
# to the files every check of a workspace reads, and the tracked files that matter. ws_entries($files; $ws):
# the workspace-wide files a plan changes, each with its workspace: the nearest folder at or above
# it holding a tracked marker (a pack'"'"'s file; the project root ./ when none), or its own folder (a
# spec file). A directory entry or "*" changes every tracked workspace-wide file it covers.
def ws_none: {names: [], markers: [], spec: [], tracked: []};
def ws_base($mf; $spec): {names: ([$mf[] | (.workspace.files // [])[]] | unique), markers: ([$mf[] | .workspace.marker | strings] | unique), spec: ($spec // []), tracked: []};
def ws_name($f; $ws): ($ws.spec | index($f)) != null or ($ws.names | index($f | split("/") | last)) != null;
def ws_marker($f; $ws): ($ws.markers | index($f | split("/") | last)) != null;
def ws_keep($ws): select(ws_name(.; $ws) or ws_marker(.; $ws));
def ws_need($ws): (($ws.names | length) + ($ws.spec | length)) > 0
  and any(.plans[]? | select(.status != "done" and .status != "blocked") | .files[]?; . == "*" or endswith("/") or ws_name(.; $ws));
def ws_dir: split("/") | if length == 1 then "./" else (.[:-1] | join("/")) + "/" end;
def ws_of($f; $ws): if ($ws.spec | index($f)) != null then ($f | ws_dir)
  else ([$ws.tracked[] | select(ws_marker(.; $ws)) | ws_dir | . as $d | select($d == "./" or ($f | startswith($d)))] | sort_by(length) | last // ($f | ws_dir)) end;
def ws_entries($files; $ws):
  ([$files[] | select(. != "*" and (endswith("/") | not) and ws_name(.; $ws))]
   + (if any($files[]; . == "*" or endswith("/")) then
        [$ws.tracked[] | select(ws_name(.; $ws)) | . as $t | select(any($files[]; . as $f | $f == "*" or (($f | endswith("/")) and ($t | startswith($f)))))]
      else [] end))
  | unique | map({file: ., ws: ws_of(.; $ws)});
# Two plans clash (never build in one wave) when they share a file (today'"'"'s rule), or one changes a
# workspace-wide file and the other has a file in that workspace'"'"'s folder or below, or covers it.
# ws_plan($ws): a plan as {id, files, wsf}; clash_ws: the workspace-wide file that makes two such plans
# clash, {file, ws, plan} (plan: the one that changes it), null when none; shared_file($a; $b): the
# file two plans would both change, the more specific entry where a directory covers a file, "*"
# when either may change any file. vbw next, the approval'"'"'s waves line, vbw show plan, the road,
# vbw apply and vbw run start build all use these (D166, R315).
# A plan'"'"'s adds (the files it only adds lines to, R323) count beside its files: two plans clash on
# a file when either changes it; a file in the adds of both is no clash. shared_file takes two
# plans as {files, adds}.
# plan_files: on a plan, the files it may touch, its files and the files it adds lines to (R345, R323):
# the one definition; vbw next'"'"'s fix files, the fix lease and vbw fix read it, none spells it again.
def plan_files: (.files // []) + (.adds // []);
def ws_plan($ws): {id, files, adds: (.adds // []), wsf: ws_entries(.files; $ws)};
def ws_hit($qf; $e): any($qf[]; . as $f | $f == "*" or $e.ws == "./" or ($f | startswith($e.ws)) or (($f | endswith("/")) and ($e.ws | startswith($f))));
def clash_ws($a; $b): first(($a.wsf[] | select(ws_hit($b | plan_files; .)) | . + {plan: $a.id}), ($b.wsf[] | select(ws_hit($a | plan_files; .)) | . + {plan: $b.id}), null);
def shared_file($a; $b): first((($a.files // [])[], ($b.files // [])[] | select(. == "*")),
  (($a.files // [])[] as $x | ($b | plan_files)[] as $y | if ($x | covers($y)) then $y elif ($y | covers($x)) then $x else empty end),
  (($a.adds // [])[] as $x | ($b.files // [])[] as $y | if ($x | covers($y)) then $y elif ($y | covers($x)) then $x else empty end));
def clash($a; $b): ([shared_file($a; $b)][0]) != null or clash_ws($a; $b) != null;
def wave($done; $ws): [.[] | select(all(((.after // []) + (.waits // []))[]; . as $a | any($done[]; . == $a)))]
  | map(ws_plan($ws))
  | reduce .[] as $p ({ids: [], acc: []}; if any(.acc[]; clash(.; $p)) then . else .ids += [$p.id] | .acc += [$p] end) | .ids;
# own_rules($p): on the record, the one definition of a plan'"'"'s own rules (R209), as
# [{req, n, text, check, plan}] (n: the rule'"'"'s number in its requirement, retired rules
# counted; plan: the plan the rule names, null when it names none). The live rules of
# the [auto] requirements with a check that $p serves, each either naming $p or belonging
# to a requirement $p completes (every other plan serving it is done). [] for an unknown
# plan or a plan of [human] requirements only. Independent of the phase'"'"'s tier.
def own_rules($p): . as $r | ([.plans[] | select(.id == $p)][0]) as $pl
  | if $pl == null then [] else
      [$pl.reqs[] as $q
        | (all($r.plans[]; .id == $p or .status == "done" or (any(.reqs[]; . == $q) | not))) as $completes
        | select(any($r.checks[]; .req == $q))
        | ($r.requirements[] | select(.id == $q and .proof == "auto")) as $rq
        | ($rq.rules // []) | to_entries[] | select((.value | has("retired") | not) and ($completes or .value.plan == $p))
        | {req: $q, n: (.key + 1), text: .value.text, check: .value.check, plan: (.value.plan // null)}] end;
# strengthen_files($p): the check files plan $p may strengthen (R210): [] while the plan has
# no survivor among its recorded mutations, else the files of the checks of its own rules
# (own_rules), unique, a file shared with another requirement'"'"'s check included. vbw commit,
# the lease a survivor opens, vbw mutate and the proof'"'"'s scope check all read this one.
def strengthen_files($p): . as $r
  | if any(([$r.plans[] | select(.id == $p)][0].mutations // [])[]; .result == "survivor") then
      ([$r | own_rules($p)[].check] | unique) as $ids
      | [$r.checks[] | select(.id as $c | $ids | index($c) != null) | (.files // [])[]] | unique
    else [] end;
# owed_rules($p): the rules plan $p owes the mutation check, one break each (R188, T152,
# T174): own_rules($p) at a standard or deep phase, [] at express or in a phase without
# a tier. vbw plan done (plan_missing_breaks) and the expected time of a build (steps.sh,
# road.jq) count these, by req, n and text.
def owed_rules($p): . as $r | ([.plans[] | select(.id == $p)][0]) as $pl
  | ([$r.phases[] | select(.id == $pl.phase)][0].tier // "") as $tier
  | if $pl == null or ($tier | IN("standard", "deep") | not) then [] else own_rules($p) end;
# docs_waits (R369, T374), on the record: the one definition of what a docs plan (role docs) implies it
# waits for, as {docs plan id: [code plan ids]}: the code plans (any other role) of its phase that are
# not done and that serve the requirement of a check its own rules (own_rules) name, or whose own rules
# name a check sharing a check file with one of those checks. Docs plans that are done or blocked, or
# that have no such code plan, are left out. with_waits($r) puts each as "waits" on the plans of a list
# (an in-memory field, never written), which wave reads as it reads after; vbw next, the approval'"'"'s
# waves line and the road (waves) all go through it, so they agree.
def docs_waits: . as $r
  | [$r.plans[] | select(.role == "docs" and .status != "done" and .status != "blocked") | . as $d
      | ([$r | own_rules($d.id)[].check] | unique) as $dc
      | select(($dc | length) > 0)
      | [$r.checks[] | select(.id as $i | $dc | index($i) != null)] as $dk
      | {key: $d.id, value: [$r.plans[] | select(.role != "docs" and .status != "done" and .phase == $d.phase) | . as $p
          | select(any($dk[]; .req as $q | $p.reqs | index($q) != null)
              or (([$r | own_rules($p.id)[].check] | unique) as $pc
                  | any($r.checks[] | select(.id as $i | $pc | index($i) != null) | (.files // [])[]; . as $f | any($dk[] | (.files // [])[]; . == $f)))) | .id]}
      | select(.value | length > 0)] | from_entries;
def with_waits($r): ($r | docs_waits) as $dw | map(if $dw[.id] != null then . + {waits: $dw[.id]} else . end);
# waves($m; $ws): on the record, the milestone'"'"'s build waves as vbw next schedules them
# (blocked plans are skipped): the ids of the plans each wave runs, in wave order.
# The approval'"'"'s waves line (vbw show contract) and the road (lib/road.jq) both use it.
def waves($m; $ws): . as $r
  | {done: [.plans[] | select(.status == "done" or .status == "waiting") | .id],
     left: ([.plans[] | select(.status != "done" and .status != "blocked" and .status != "waiting" and (.phase as $p | any($r.phases[]; .id == $p and .milestone == $m)))] | with_waits($r)), w: []}
  | until(.left | length == 0; .done as $d
      | (.left | wave($d; $ws)) as $ids
      | if ($ids | length) == 0 then .left = [] else .w += [$ids] | .done += $ids | .left |= map(select(.id as $i | any($ids[]; . == $i) | not)) end)
  | .w;
'
# shellcheck disable=SC2034 # used by the cmd-*.sh files
VBW_JQ_DEFS=$VBW_JQ_INCLUDE$VBW_JQ_BODY
