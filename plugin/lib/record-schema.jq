# The record's schema, defined once (R247, docs/record.md Versioning). record_update in
# record.sh computes the schema of every write with schema_of, and record.jq refuses a
# schema above it. Definitions only: an included module may hold no main expression.
# Each row is a feature that raised the schema (optional "lead": how the refusal introduces it); the highest one present in the record wins.
# Evaluated on the record (null input works). The feature words are used by the refusal
# message and the docs.

# Every record field that holds a file fingerprint (a SHA-256 digest), R286: a secret scanner's
# keyword rule (api, key, token, auth, secret ...) refuses a line holding such a word and a 64-hex
# value, so no line pairs a path with a digest.
#   plans[].mutations[].digests  a list of {file, sha256}, path and digest on lines of their own
#                                (VBW 2.1.28 and older: an object {file: digest}, read by digests_list)
#   evidence.test_files          the path is a key on its own line; its fp is on another line
#   evidence.checks/commands fp, evidence.record, evidence.contract, a break's contract and
#   phases[].qa.tree             carry no path
# Free text the project writes (a test's output tail) is kept as written.

def schema_floor: 4;

# A break's digests as the list of {file, sha256} sorted by file; the older object {file: digest}
# is read through it (R286). Anything else stays as it is.
def digests_list:
  if type == "object" then to_entries | map({file: .key, sha256: .value}) | sort_by(.file)
  elif type == "array" then sort_by(if type == "object" then (.file // "") else "" end)
  else . end;

def schema_features: [
  {schema: 5, feature: "settings.efforts",
   present: ((.settings | type) == "object" and (.settings.efforts // null) != null)},
  {schema: 6, feature: "a decision that names its plans",
   present: ((.decisions | type) == "array" and any(.decisions[]; type == "object" and has("plans")))},
  {schema: 7, feature: "settings.mcp",
   present: ((.settings | type) == "object" and (.settings.mcp // null) != null)},
  {schema: 8, feature: "a recorded break that carries tree or contract",
   present: ((.plans | type) == "array" and any(.plans[]; type == "object" and (.mutations | type) == "array"
     and any(.mutations[]; type == "object" and (has("tree") or has("contract")))))},
  {schema: 9, feature: "an amendment, an awaited check or a queued requirement", lead: "",
   present: (((.plans | type) == "array" and any(.plans[]; type == "object" and (has("amendments") or has("awaits"))))
     or ((.checks | type) == "array" and any(.checks[]; type == "object" and has("amendments")))
     or ((.requirements | type) == "array" and any(.requirements[]; type == "object" and .queued == true)))},
  # Named forms or a dir: test_files is stored as an array; one plain form stays {run, files}.
  {schema: 10, feature: "a list of test file forms",
   present: ((.test_files | type) == "array")},
  {schema: 11, feature: "a proof that kept its clean copies",
   present: ((.evidence | type) == "object" and (.evidence.own | type) == "object" and (.evidence.own | has("copy_slots")))},
  {schema: 12, feature: "a break that names its rule by place or a requirement reworded with its rules kept",
   present: (((.plans | type) == "array" and any(.plans[]; type == "object" and (.mutations | type) == "array"
     and any(.mutations[]; type == "object" and (.rule | type) == "object" and (.rule | has("k")))))
     or ((.requirements | type) == "array" and any(.requirements[]; type == "object" and .reworded == true)))},
  {schema: 13, feature: "a recorded break that carries digests",
   present: ((.plans | type) == "array" and any(.plans[]; type == "object" and (.mutations | type) == "array"
     and any(.mutations[]; type == "object" and has("digests"))))},
  {schema: 14, feature: "a rule's --none entry marked git (its check reads the project through git)",
   present: ((.plans | type) == "array" and any(.plans[]; type == "object" and (.mutations | type) == "array"
     and any(.mutations[]; type == "object" and has("git"))))},
  {schema: 15, feature: "a break whose digests are a list, or a plan's red-first runs",
   present: ((.plans | type) == "array" and any(.plans[]; type == "object"
     and (has("red_runs")
          or ((.mutations | type) == "array"
              and any(.mutations[]; type == "object" and (.digests | type) == "array")))))},
  {schema: 16, feature: "a test file form with a filter, rest or join line",
   present: ((.test_files | type) == "array" and any(.test_files[]; type == "object" and (has("filter") or has("rest") or has("join"))))},
  {schema: 17, feature: "project.workspace_files",
   present: ((.project | type) == "object" and (.project.workspace_files // null) != null)},
  {schema: 18, feature: "a fix that names its files",
   present: ((.fixes | type) == "array" and any(.fixes[]; type == "object" and has("files")))},
  {schema: 19, feature: "settings.skills or a plan that names skills",
   present: (((.settings | type) == "object" and (.settings | has("skills")))
     or ((.plans | type) == "array" and any(.plans[]; type == "object" and has("skills"))))},
  {schema: 20, feature: "a plan that adds lines to shared files",
   present: (((.plans | type) == "array" and any(.plans[]; type == "object" and has("adds")))
     or ((.lease | type) == "object" and (.lease | has("adds"))))},
  {schema: 21, feature: "a plan blocked on one of its tasks",
   present: ((.plans | type) == "array" and any(.plans[]; type == "object" and has("blocked_task")))},
  {schema: 22, feature: "a check the main session runs, a plan waiting for it or a rule whose trials it runs",
   present: (((.checks | type) == "array" and any(.checks[]; type == "object" and has("main")))
     or ((.plans | type) == "array" and any(.plans[]; type == "object" and .status == "waiting"))
     or ((.requirements | type) == "array" and any(.requirements[]; type == "object" and (.rules | type) == "array"
       and any(.rules[]; type == "object" and has("main")))))},
  # with_breaks: the schema may stay declared while a plan holds a list of breaks, though none of them
  # carries the feature (a break recorded before it stays valid; the next write lowers the schema).
  {schema: 23, feature: "a break that keeps each check's status and seconds", with_breaks: true,
   present: ((.plans | type) == "array" and any(.plans[]; type == "object" and (.mutations | type) == "array"
     and any(.mutations[]; type == "object" and has("runs"))))},
  # R338: a task's nothing-to-break claim carries the evidence VBW checked (a break that caught it, or read lists that vouch).
  {schema: 24, feature: "a task's nothing-to-break claim with its evidence",
   present: ((.plans | type) == "array" and any(.plans[]; type == "object" and (.mutations | type) == "array"
     and any(.mutations[]; type == "object" and has("none") and has("task") and (has("by") or has("judged")))))},
  {schema: 25, feature: "a milestone's todos or start time, or a proof's time",
   present: (((.milestone | type) == "object" and (.milestone | has("todos") or has("started"))) or ((.costs | type) == "object" and (.costs | has("proofs"))))},
  # R374: a unit's figure on the basis the machine's load cannot swing (evidence.checks, commands and test_files results' scaled).
  # with_evidence: the schema may stay declared while the record holds evidence, though no unit of it carries the figure (evidence a
  # fix or a hand edit replaced; the next write lowers the schema).
  {schema: 26, feature: "a unit result's figure on the load-proof time basis (scaled)", with_evidence: true,
   present: ((.evidence | type) == "object"
     and any(.evidence | (.checks, .commands, .test_files) | select(type == "object") | .[]; type == "object" and has("scaled")))}
];

def schema_of: . as $r | [schema_features[] | select(.present) | .schema] | max // schema_floor;

def schema_top: [schema_features[].schema] | max;

# R258: a break that names its rule by text ({req, text}) is converted to the rule's place,
# {req, k}: k is the 1-based place in the requirement's rules, retired ones counted. A
# break whose text matches no rule of its requirement is kept as it is. Run on every write,
# so the first write of an older record converts it; a converted record is unchanged.
def breaks_by_place:
  . as $r
  | if (.plans | type) != "array" then .
    else .plans |= map(
      if type == "object" and (.mutations | type) == "array" then
        .mutations |= map(
          if type == "object" and (.rule | type) == "object" and (.rule | has("text")) then
            ((.rule.req) as $q | (.rule.text) as $t
             | ([($r.requirements // [])[] | select(type == "object" and .id == $q) | (.rules // []) | to_entries[]
                 | select(.value.text == $t) | .key + 1] | first) as $k
             | if $k == null then . else .rule = {req: $q, k: $k} end)
          else . end)
      else . end) end;

# R265: once the record holds a break with digests, an older break of it (written before schema 13)
# gets digests: [] (none recorded), so every break carries the key and the validator can require it.
def breaks_with_digests:
  if (.plans | type) != "array"
     or (any(.plans[]; type == "object" and (.mutations | type) == "array"
         and any(.mutations[]; type == "object" and ((.digests // []) | length) > 0)) | not) then .
  else .plans |= map(
      if type == "object" and (.mutations | type) == "array" then
        .mutations |= map(if type == "object" and (has("none") | not) and (has("digests") | not) then . + {digests: []} else . end)
      else . end) end;

# R286: every write turns a break's older digests object into the list; files and values unchanged.
def breaks_digests_list:
  if (.plans | type) != "array" then .
  else .plans |= map(
      if type == "object" and (.mutations | type) == "array" then
        .mutations |= map(if type == "object" and has("digests") then .digests |= digests_list else . end)
      else . end) end;
