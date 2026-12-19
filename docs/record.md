# The plan of record: `.vbw/record.json`

The single machine-readable answer to "what are we building, what is proven,
what is next". Only the kernel (`vbw`) writes it. Humans edit `.vbw/spec.md`;
agents act through `vbw` subcommands. Git holds the history: every VBW commit
carries `VBW-Plan:`/`VBW-Req:` trailers, so the record stays small. Only the
commits made since the record was first committed count as its own
([docs/proof.md](proof.md#whose-commits-vbw-judges)): ids start again in a new
record, so an older roadmap's trailers name nothing of it.

VBW commits its record and its check files to the branch checked out when it runs. `vbw init` says so once, naming the branch (or the commit, on a detached HEAD), and `vbw doctor` shows it any time. No setting changes it, and nothing refuses or asks.

## VBW's own files stay visible to git

VBW keeps `.vbw/.gitignore` with `runtime/` and the un-hide lines `!record.json`, `!spec.md`, `!map.md` and `!.gitignore` (the last so a project-wide `*` rule cannot hide the file itself).
They keep a rule such as `*.json` or `*.md` from hiding the plan files, whether it sits in the project's `.gitignore`, in `.git/info/exclude` or in a global excludes file.

`vbw init` writes these lines to `.vbw/.gitignore` and says so in one line.
An existing project gets the un-hide lines at its next VBW commit, committed along with the record.
VBW never edits the project's .gitignore.

**The whole-folder case.** A rule that hides the whole `.vbw/` folder (`.vbw/` or `*`) cannot be undone by any line inside it. VBW then names the hidden file and the rule's source as `git check-ignore -v` gives it (file, line, pattern):

- `vbw init` says so.
- `vbw doctor` fails with it and exits 1.
- `vbw approve` refuses with it and commits nothing.
- Other VBW commits print a `vbw: warning:` naming the hidden file; they never skip it silently.

The fix: remove that line, or change it to .vbw/runtime/

## Guarantees

- **One writer, atomic:** every mutation takes the project lock, writes a
  temporary file in `.vbw/runtime/`, validates it, and renames it into place.
  A reader never sees a partial or invalid record.
- **Validated on every read and write:** `plugin/lib/record.jq` is the
  definition. A record that fails validation is reported as corrupt with the
  first violation; the kernel never "repairs" it silently.
- **A record of any size is supported:** VBW never puts the record, or
  anything built from all of it, on a command line. The operating system caps
  command-line size (macOS 1 MB for all arguments together, Linux 128 KB for
  one), and a long-lived project's record can pass that. VBW hands record data
  to `jq` through files and pipes, so every `vbw` command keeps working however
  large the record grows.
- **Key order:** the writer puts `schema`, `lease`, `protected` and `checks`
  first, in that order, then the rest. Every record VBW writes has all four; its
  schema is the answer of the Versioning table. A record with another key order,
  written by an older VBW, still works.
- **The check fingerprint:** `.vbw/runtime/validated.json` holds the fingerprint
  of the record bytes last found correct and of VBW's own validator text, so the
  next read skips the check. Any change to either (a hand edit, another VBW
  version) checks the record again in full. Deleting it is harmless.
  It also says whether those bytes hold a break that names its rule by text, so a read
  converts such a break to its place only when one is there.
- **The glance:** `.vbw/runtime/glance.json` holds the record's `schema`,
  `lease` and `protected` for the guards (docs/guards.md), besides what the
  status line shows. Every record write rewrites it in the same locked write and
  sets the record's file time one second back, so the glance stays newer. Any
  `vbw` command rewrites a missing or out-of-date glance.
  While a run is open it also holds `holder`, `{run, session, session_name, head}`
  (`null` otherwise): the name of the chat that holds the run, on this computer
  only, and `head`, the project's commit when `vbw run start` ran (`null` when it
  had none), which the Bash guard compares a script file with (docs/guards.md).
  The record and `costs.runs` never carry `session_name` or `head`.
  It is never the source of truth, and it is safe to delete.
- **Stable ids:** ids are assigned once and never reused or renumbered.
- **Versioned:** `schema` is an integer. A newer kernel reads an older record
  and raises its schema on the next write; an older kernel refuses a newer
  record (see Versioning).

## Shape (schema 4)

```json
{
  "schema": 4,
  "lease": null,
  "protected": ["tests/pay.test.ts"],
  "checks": [
    { "id": "C1", "req": "R1", "run": ["npm", "test", "--", "tests/pay.test.ts"],
      "files": ["tests/pay.test.ts"] }
  ],
  "project": { "name": "Shop" },
  "milestone": { "id": "M1", "title": "Checkout", "status": "active" },
  "shipped": [],
  "requirements": [
    { "id": "R1", "text": "A customer can pay by card", "proof": "auto", "status": "failing", "milestone": "M1" }
  ],
  "phases": [
    { "id": "P1", "title": "Payments", "reqs": ["R1"], "milestone": "M1" }
  ],
  "plans": [
    { "id": "P1.1", "phase": "P1", "title": "Card form", "reqs": ["R1"],
      "files": ["src/pay.ts"], "after": [], "status": "done" }
  ],
  "fixes": [
    { "id": "F1", "req": "R1", "attempts": 1, "status": "open", "note": "C1 exit 1" }
  ],
  "todos": [ { "id": "T1", "text": "Dark mode", "status": "open" } ],
  "decisions": [ { "id": "D1", "text": "Stripe, not PayPal", "at": "2026-10-01T09:00:00Z" } ],
  "commands": { "test": ["npm", "test"] },
  "settings": { "profile": "balanced", "autonomy_cap": 25 },
  "evidence": null
}
```

| Field | Rules |
|---|---|
| `schema` | the number the Versioning table gives the record's content; corrupt when above it, or when `protected` is missing on schema 4 or above or present below it; any other value is corrupt (older VBWs wrote 1 to 3, see Versioning) |
| `project.name` | non-empty string |
| `project.interview` | optional: the interview's answers kept in the project, `{ "level", "depth", "involvement", "at" }`: all three answers from the allowed values (`plugin/lib/interview.json`) and an ISO-8601 UTC time `at`; no other keys. Absent when the answers are kept private or not given yet. `vbw interview keep project` writes it (docs/interview.md). Added within schema 1: a record without it stays valid, so the schema stays 1 |
| `project.declined` | optional: the suggestions the user declined, `[{ "text", "at" }]`, each a non-empty `text` and an ISO-8601 UTC time `at`; no other keys. `vbw suggest decline TEXT` appends one (a text equal to an existing one, ignoring case and spacing, is not added again); `vbw suggest list` prints them and `vbw next --json` returns the texts as `declined`. They are never offered again in the project (docs/interview.md). Absent until something is declined. Added within schema 1: a record without it stays valid, so the schema stays 1 |
| `project.results` | optional: the folders of saved test results named in the spec's `## Test results` section, a non-empty array of unique relative folder paths, each ending in `/`, with no `.` or `..` parts and outside `.vbw/`. `vbw spec sync` writes it and removes it when the spec names none; it is part of the contract, so a change needs approval (docs/proof.md). A passed phase is not checked by QA again for changes only inside these folders. Absent when the spec names none. Added within schema 1: a record without it stays valid, so the schema stays 1 |
| `project.leave_out` | optional: the git-ignored paths a clean copy leaves out, the spec's `## Clean copy` list: a non-empty array of unique relative paths as written in the spec, with no `.` or `..` parts, not absolute, outside `.vbw/` and `.git/`. `vbw spec sync` writes it and removes it when the spec lists none; it is part of the contract, so a change needs approval (docs/proof.md). Absent when the spec lists none. Added within schema 4: a record without it stays valid, so the schema stays 4 |
| `project.workspace_files` | optional: the files every check of a folder reads, the spec's `## Workspace-wide files` list: a non-empty array of unique file paths from the project root, with no `.`, `..` or empty part, not absolute, no glob, outside `.vbw/` and `.git/`. `vbw spec sync` writes it and removes it when the spec lists none; it is part of the contract, so a change needs approval (docs/proof.md). A record holding it is schema 17. Absent when the spec lists none |
| `milestone` | the current milestone: `id` `M<n>`, non-empty `title`, `status` `active`, `shipped` or `parked` (the loop gave the milestone up, docs/loop.md), optional `todos` (a non-empty list of distinct existing backlog ids `T<n>`: the todos the milestone is for; `vbw ship` marks exactly those done; schema 25) and optional `started` (an ISO-8601 UTC time, when the milestone started; schema 25), no other keys. `vbw milestone start TITLE` opens the next one after shipping or parking; `vbw milestone rename TITLE` names the current one until it ships |
| `shipped` | the shipped milestones, in order: `{ "id", "title", "at" }`. The current milestone is in this list exactly when its status is `shipped`. Shipped requirements, plans and checks stay in the record, and their checks keep running in every proof as regression guards |
| `parked` | optional: the milestones the loop gave up, in order: `{ "id", "title", "at", "reason", "ids"? }`, with `at` an ISO-8601 UTC time, a non-empty `reason` and `ids` the phase, requirement and fix ids (`P<n>`, `R<n>`, `F<n>`) the park freed, no other keys. The next phase, requirement and fix number count past `ids`, since the parked commits keep them in their trailers. The current milestone is in this list exactly when its status is `parked`. A parked milestone's work is reverted by `git revert` commits and removed from `requirements`, `phases`, `plans`, `checks` and `fixes`; its cost is frozen as a ship freezes it. Written only by `vbw loop park` |
| `requirements[]` | `id` `R<n>` unique; non-empty `text`; `milestone` the milestone it belongs to (the current or a shipped one); `proof` `auto` or `human`; `status` `open`, `failing`, `proven`, `accepted` or `rejected`. A `human` requirement is never `proven`/`failing`; an `auto` requirement is never `accepted`/`rejected`. Requirements mirror `.vbw/spec.md` (`vbw spec sync`). Optional `rules[]` on an `auto` requirement: the conditions, edge and error cases its text states, each `{ "text", "check", "plan"?, "retired"?, "main"? }` with non-empty `text`, optional `main` (only `true`: a rule whose only check is a main-session check, marked for main-session trials; schema 22), `check` the id of one of that requirement's own checks and an optional `plan`, a plan of that requirement that builds the rule's code (its mutation break is asked of that plan, docs/proof.md); the plan is named on every rule of the requirement or on none, and `vbw apply` refuses it otherwise; no other keys, and a `human` requirement cannot carry rules. A rule's address is `Rn.k`, its place in the array (`R1.2` is the second rule of `R1`). `retired`, a non-empty reason, marks a rule `vbw apply --patch` retired (docs/workflows.md): it keeps its place, so no address moves, is owed no mutation break, and its `check` and `plan` may name items that no longer exist. `rules: []`, or rules that are all retired, means pending: listed rules are required but not yet given. `vbw apply` writes them; `vbw spec sync` keeps them when an `auto` requirement's text changes (and marks it `reworded`), drops them with the requirement's checks when its proof changes to `human`, and gives `[]` when it changes to `auto` (docs/proof.md, Rules). Optional `reworded`, exactly `true` (anything else is corrupt): the text changed while the rules were kept, for the Lead to review at the next plan step; a full `vbw apply` clears it. Optional `queued`, exactly `true`: the requirement is queued (anything else is corrupt) |
| `checks[]` | `id` `C<n>` unique; `req` an existing `auto` requirement; `run` argv; optional `files[]` (relative, no `..`), `exit` (0–255), `output` (a regular expression), `timeout` (1–3600 s), `alone` (boolean: the check never runs beside another VBW check, docs/proof.md), `main` (boolean, only `true`: the check runs in the main session through `vbw check --main`, docs/proof.md; it makes the record schema 22). A requirement's checks are the checks whose `req` names it. Full semantics in docs/proof.md. Optional `amendments[]`: the corrections made to the check since its approval without changing what it asserts (`vbw apply --amend`), each `{ "what", "at", "session" }` with a non-empty `what`, `at` an ISO-8601 UTC time and `session` a string (the session's short id) or `null`; no other keys |
| `phases[]` | `id` `P<n>` unique; non-empty `title`; `milestone` as for requirements; `reqs[]` non-empty, existing requirements. Optional `goal` and `criteria[]` (the Architect's outcome and goal-backward success criteria) and `qa` (`{result, tier, tree, at, note?, rounds?}`: QA's verdict, `vbw qa record`; `tree` is a digest of the phase's own inputs (its files, its tests, its goal and plan) combined with the tests of the phases it builds on (their checks and check files), as committed, not a git tree id; the schema is unchanged. The per-input digests that name the reason for a re-check live in the clone cache `<git-common-dir>/vbw/qa.json`, which is not part of the record. Each phase's entry there also holds the version of how its fingerprint was computed and the commit it was taken at; the record itself is unchanged). Optional rigor fields (docs/rigor.md): `tier` (`express`, `standard` or `deep`), `proposed` (the Architect's tier), `reasons[]` (why the tier), `predicted` (the tier the phase began at), `escalations[]` (`{at, from, to, reason}`, one per raise) and `outcome` (`{tier, predicted, held, fix_rounds, qa_findings, escalations}`, written once when the phase finishes). A phase has no stored status: it is derived from its plans (`planned`, `building`, `built` when every plan is done) |
| `plans[]` | `id` `P<n>.<m>` unique, prefix equals `phase`; `phase` an existing phase; optional `tasks[]` (the Lead's, one commit each) and `role` (`dev`, or `docs` for a documentation plan); non-empty `title`; `reqs[]` non-empty, existing requirements; `files[]` non-empty, relative project paths (no `..`, no duplicates; a path ending in `/` is a directory and covers every file under it, for the guards, the proof's scope check and wave scheduling); `after[]` existing plan ids, no cycles; `status` `planned`, `building`, `waiting` (built, its main-session checks still to run; schema 22), `done` or `blocked`; optional `adds`, a non-empty list of distinct relative project paths: the tracked text files the plan only adds lines to (add-only files, docs/workflows.md), apart from `files` (`vbw apply --amend` moves a file named among the plan's files out of `adds`, and the key is left out when none remain); it makes the record schema 20; optional `blocked_task` (the number of the task the plan is blocked on: a task number of the plan's own `tasks[]`, allowed only on a blocked plan; `vbw plan block ID --task N REASON` sets it, `vbw plan reset` clears it with the `note`; it makes the record schema 21); optional `note` (why it is blocked; it survives every `vbw apply`, as mutations do, and goes with `vbw plan done` or reset); optional `skills`, the skills the plan's work needs: a non-empty array of distinct names, each one in `settings.skills` (no empty list is stored; `vbw apply` refuses a name not granted or named twice, `--patch` removes the field with `null`, `vbw show plan` prints it as `skills: NAME, NAME`). A plan's commits are not stored: they are the commits whose `VBW-Plan:` trailer names it (`git log`); optional `mutations` (an array, written by `vbw mutate`; `k` is the rule's place in its requirement, retired rules counted, so rewording a rule keeps its breaks; the older `{req, text}` is still read and converted at the first write; a full `vbw apply` that inserts or removes live rules in the middle of a requirement moves the places under the breaks that follow): a break `{ rule: {req, k} | task, what, files, checks, result (red or survivor), at, head }` with optional `tree` (the committed code it ran on, each submodule at its own `HEAD`) and `contract` (the contract hash it ran under): together the key of "already ran on the unbroken code", `digests` (a list of `{file, sha256}`, one per broken file, `absent` for a deleted one, each file named by the break: `vbw mutate` leaves the working copy as given and refuses the same bytes twice at one commit as a break not edited out. The record is pretty-printed, so each digest sits on its own line under a neutral field name, never on the line of its path: a secret scanner's keyword rule (a path such as `api.rs` or `auth_token.py` beside a 64-hex value) then never meets both on one line and never refuses a record commit. Schema 13 held an object `{file: sha-256}`; it is converted to the list on the first write, every value kept; schema 15), `runs` (every check the break ran, each as {status, seconds}, `status` one of `pass`, `fail`, `timeout`, `signal` or `no result`; only a check that judged, `pass` or `fail`, is marked red or green in `checks`; a break with no judging check is not recorded; schema 23), `strengthened` and `pending`, files the plan may strengthen (the files of its own rules' checks); a task with nothing to break, claimed with evidence VBW checked: `{ task, none, by: {plan, target, at}, at }` (a break of `target`, a rule `Rn.k` or a `taskK` of `plan`, recorded red for the same requirement at the current contract) or `{ task, none, judged: {files, head}, at }` (no check of the plan's requirements reads any of `files`, the files the task's commits changed, judged at the commit `head`); either makes the record schema 24. The older `{ task, none, at }` stays valid as it was and is listed once at the next gate (docs/proof.md); a rule with no code to break `{ rule: {req, k}, none, at, head }` (plus `git: true` when its check reads the project through git, so no read list could vouch for it: accepted on the reason alone and listed at the next gate; schema 14), `head` being the 40-hex commit of the committed code the judged run was current for. Mutations never enter the contract fingerprint. Optional `amendments[]`, the same `{ "what", "at", "session" }` entries as on a check: what was added to the plan without a new approval. Optional `awaits[]`: ids of checks of the plan's own requirements that the plan depends on without waiting for them; the plan may reach `done` with its own checks green while an awaited check is unrun, and its requirement stays unproven until that check passes |
| `fixes[]` | `id` `F<n>` unique; exactly one of `req` (an existing requirement) or `command` (a name in `commands`); optional `source` `qa` (a QA finding: only QA closes it) and, for a finding, `phase` (an existing phase: the one whose QA found it; a verdict changes only its own phase's findings, D332); optional `restore`, a file path, on a requirement's fix that is not a finding (`vbw fix restore`: a proof closes it once the file no longer deviates, docs/proof.md); optional `files`, a non-empty list of distinct project-relative paths outside `.vbw/` that the fix needs beyond its plans' files: a QA finding's `--file` paths (`vbw qa finding ... --file PATH`), or, on the test command's fix, the failing test files the proof named, renewed by each later failing proof; `attempts` integer ≥ 0; `status` `open`, `fixed`, `closed` or `escalated` (lifecycle in docs/proof.md); `note` string |
| `recommendation` | optional: the what's-next recommendation, `{ "at", "top", "runners" }` or `{ "at", "empty": true }`, no other keys. `at` is an ISO-8601 UTC time; `top` is `{ "text", "reason", "size", "source"? }` with non-empty text and reason and a size of `small`, `medium` or `large`; `runners` holds zero to two `{ "text", "size", "source"? }`. A `source` is a todo id or a requirement id. `vbw recommend` (JSON on stdin) writes it, replacing any earlier one, and refuses a malformed one, a source that is not open, a declined pick, `empty` while work is open, and any open run; `vbw status` shows it (`--json`: `recommendation`, null when none). A stored recommendation makes the record schema 3 |
| `todos[]` | `id` `T<n>` unique; non-empty `text`; `status` `open`, `in_progress`, `done` or `dropped`. Optional `sort` (`next` or `later`) and `size` (`small`, `medium` or `large`), both or neither (`vbw todo add --sort next --size small TEXT`; `vbw todo sort ID next small` sets or replaces both on an open item; `vbw triage` and `vbw todo list` show next first, then later, then unsorted) |
| `decisions[]` | `id` `D<n>` unique; non-empty `text`; optional `why` (non-empty: the reason the user gave); `at` an ISO-8601 UTC timestamp; optional `plans` (an approval's decision: the ids of the plans that approval changed, which `vbw show decisions --since-approval PLAN` reads; see Versioning). `vbw decide TEXT [WHY]` records one |
| `commands` | object of name → argv (a non-empty array of non-empty strings): the project's own test, lint and build commands, kept in line with the `## Commands` section of `.vbw/spec.md` by `vbw spec sync` (`vbw init` writes the detected ones there; docs/proof.md). Recording a command never runs it; `vbw prove` runs only commands whose argv hash has consent (see Consent) |
| `test_files` | absent, or the `## Test files` section of `.vbw/spec.md`, kept in line with it by `vbw spec sync` (docs/proof.md, Test files). One unnamed form without a dir is `{run, files}`: `run` an argv naming `{file}` exactly once, `files` the git pathspecs; optional `"filter"` (an array of the options checks use to filter), `"rest"` (an argv naming `{file}` and `{filters}` once each, only with a `filter`) and `"join"` (a string, `|` when absent) run the tests that the checks' filters leave out (docs/proof.md). Any other section is an array of named forms `{name, dir, run, files}` (each with the optional `filter`, `rest` and `join` too), in the spec's order, `name` and `dir` `null` when absent (an unnamed form with a top-level dir is the one-element array). An array holding only an unnamed form without a dir is refused, so each section has one stored shape. A form with a dir runs in that folder, and its pathspecs lie under it. The forms are part of the contract and are approved like the commands. The array raises the record's schema (see Versioning). |
| `settings` | `profile` `quality`, `balanced` (default: Opus for the Architect and the Lead, Sonnet for every other role) or `budget`: the models VBW 1's team runs on (QA never runs below Sonnet) (`vbw config`, `lib/profiles.json`); optional `rigor` `auto` (the default when unset), `express`, `standard` or `deep`: computes each phase's tier or forces it (`vbw config rigor`, docs/rigor.md); optional `autonomy` `guided`, `balanced` (the default when unset) or `hands-off`: how much `/vbw:vibe` does on its own (`/vbw:profile`); `autonomy_cap` steps per autonomous run (1–500, default 25); optional `motion` `full`, `calm` or `off`: how much the VBW panel animates (`vbw config set motion`; unset, the panel picks `full` for users new to code and `calm` otherwise; test mode is always `off`); optional `command_timeout` a whole number of seconds from 1 to 86400 (3600 when unset): how long `vbw prove` lets a project command run, shared with the project (`vbw config set command_timeout`, docs/proof.md); optional `check_budget` a whole number of seconds from 1 to 86400 (120 when unset): how long a unit of a proof may take before the reports name it over budget, never a limit (`vbw config set check_budget`, docs/proof.md); optional `models` overrides per agent (`architect`, `lead`, `dev`, `qa`, `scout`, `debugger`, `docs`; the earlier names `planner`, `critic`, `builder` are renamed to `lead`, `qa`, `dev` on first use); optional `efforts`, a helper's chosen effort for every step of that role over the profile's table (`architect`, `lead`, `dev`, `qa`, `scout`, `debugger`, `docs`, each `low`, `medium`, `high`, `xhigh` or `max`; `vbw config set effort.dev high`, `default` removes it, and without any the key goes; see Versioning); optional `mcp`, the MCP servers the agents may use, a non-empty array of `{ "server", "read_only" }` (server names of letters, digits, `_`, `.` and `-`, each once; `read_only` `true` for a pure read-only server open to every agent, `false` for a server open to the writing agents only, or a non-empty array of tool names open to every agent for a mixed server) (`vbw config set mcp SERVER[:read-only[=TOOL,TOOL]]`, `default` removes it; see Versioning); optional `skills`, the skills VBW's agents may use, a non-empty array of distinct skill names (lowercase letters, digits and hyphens, 1 to 64 characters; found in the project's `.claude/skills` or the user's skills folder, never VBW's own) (`vbw config set skills NAME...`, `default` removes it, docs/tools.md; see Versioning) |
| `evidence` | `null` or the last `vbw prove` result: `at`, `contract` (the hash proved), `tree` (the git tree id of the working folder's project files), `head` (the tree of the committed code the checks ran on; both decide freshness, docs/proof.md), `record` (the SHA-256 of the record without its evidence or its schema, which the evidence can raise, as that proof left it: with `tree` and `head` unchanged it tells a deliberate re-run from a record-only change, docs/proof.md), `full` (true when nothing was reused, no command was skipped and the quick command did not stand in; evidence without it counts as full, docs/proof.md), `passed`, `checks` and `commands` (name → `{status, exit, seconds, tail, fp, at}`), `test_files` (path → the same, when the spec declares a single-file form, with `form`, the name of the file's form, when the forms are named; `commands.test` is then one summary result marked `of_files: true`) `scope[]` violations and `undone`, an array of `{commit, plan, by}` (the 40-hex id of a commit the scope check left unjudged, the plan its trailer names, the 40-hex id of the commit that undid it; `[]` when none; a malformed entry makes the record corrupt) (docs/proof.md). A record written before this field still reads, and `vbw show evidence` prints nothing for it. `deviations` is an array of `{file, plan, commit, at, change, by}`: a file a plan of the current milestone delivered that `HEAD` no longer holds as VBW's last commit of it (`commit`, a commit id, made at `at`) left it; `change` is `deleted` or `changed`, `by` the ids of the commits outside any plan that changed it after (`[]` when only a merge did); `plan` is the plan that owns the file. It is `[]` when there are none, a malformed entry makes the record corrupt, and evidence without it lists none (docs/proof.md, Delivered files). A result that ran carries `why` (the reason it ran); a reused result, the test command's included, carries `reused: true` and keeps the `at` of the proof that really ran it. Reuse follows each unit's read list (the files it opened and the folders it listed), kept in the clone at `.git/vbw/runs.json`, never in the record (docs/proof.md). `own` is where the proof's time went, in seconds: `planning`, `copies`, `tracking`, `saving`, `record` (VBW's own steps, measured by the clock) and `wall` (the whole command, up to the end of its record step; `tracking` is summed over units that run side by side, so the steps can add up to more than `wall`), and `copy_slots`: what the proof did with its clean copies, `{claimed, refreshed, made, refresh}` (kept copies claimed, of those the ones that needed an ignored path copied again or removed, copies made, all whole numbers, and `refresh`, the seconds the claimed ones took to bring up to date, part of `copies`; docs/proof.md, Kept copies; evidence written before it has none; see Versioning); a malformed `own` makes the record corrupt. `causes` lists the whole-proof causes that made units run (`[]` when the reuse rule decided alone); it stays small however many files a commit adds: more than three unseen files are one cause with their count and the first three paths (docs/proof.md). `vbw show evidence` prints the steps and each unit's reason, and says `not recorded` for both on a record written before these fields (docs/proof.md). A proof that reused anything has `full` false; QA and shipping accept it all the same A unit's `seconds` is a number to a tenth of a second (whole seconds in an older record). A unit a proof ran also carries `scaled`, a number of at least 0 (schema 26): its time on a basis the machine's load cannot swing, in seconds on a reference machine. It is the unit's CPU time (user plus system, from the same timer reading as `seconds`) over the CPU time of a fixed piece of work (a perl loop of four million steps) sampled before and after the unit and averaged, times 0.1 s, the CPU time the reference machine takes for that work. A unit that never started (its folder is missing) has `scaled` 0; a machine without perl gives no `scaled`; a unit reused by a later proof keeps the `scaled` of the proof that ran it, and one run before it was measured has none, which `unittime_basis_total` counts as missing, never as zero (docs/proof.md). |
| `converted` | optional: `{ "from": ".vbw-planning", "at" }`, set by `vbw legacy done` once a VBW 1 plan was brought in (docs/convert.md) |
| `protected` | always present, right after `lease`: the sorted list of every file an approved check protects (the union of all checks' `files`), each path once; an empty list when there are no checks. The writer keeps it equal to the checks on every write. The guards read it instead of the checks (docs/guards.md). Corrupt when it is missing on schema 4 or above, when it differs from the checks, or when it is on a record below schema 4 |
| `lease` | `null` or `{ "run", "kind", "started_at", "files" }`: the active run (`kind` `plan`, `build`, `fix`, `qa` or `map`; `files` the paths its agents may write: `null` for any, `[]` for none) that the guards hold subagents to (docs/workflows.md); optionally `adds` (`lease.adds`: the add-only files of the run's plans, apart from `files`; the guards refuse a direct write to them and name `vbw add`; `vbw apply --amend` takes a file it moves to the plan's files out of `lease.adds` and out of the plan's `adds`; schema 20), optionally `session` (the session that opened it; the holder's name is never stored in the lease), for a build run `editable` (the check files a survivor of `vbw mutate` opened: those that a check of the plan's own rules names, shared with other requirements' checks or not, added as the survivor is recorded; the Dev may edit them to strengthen the test) and, for a fix run with a requirement fix of any source (a proof's fix too), `editable` (the check files of the fixes' requirements that other requirements do not use, which the Dev may edit; a project-command fix opens none) and, only when a fix of the run comes from QA, `new_tests: true` (the Dev may create new test files); optionally `cost` (`lease.cost`): the opening session's figures `{ "usd" }` when `vbw run start` saw them, or null |
| `costs` | optional: what runs and milestones cost, `{ "runs", "milestones", "proofs"? }`, no other keys. `proofs[]` (schema 25) holds each proof's time, exactly `{ "milestone", "session", "started", "ended", "wait" }`: an existing milestone id, the session (a string, or null), ISO-8601 UTC times, and `"wait"`, the seconds the proof waited for other runs, a non-negative number. `runs[]` holds `{ "id", "kind", "session", "milestone", "started", "ended", "cost" }`: the run's id and kind, the session that ran it (or null), an existing milestone id, ISO-8601 UTC times, and `cost` either `{ "usd" }` or null when the figures were not seen (never 0, never a guess). `milestones` maps an existing milestone id to `{ "baseline", "total"? }`: `baseline` has, per session, `{ "usd", "at" }` as that session stood when the milestone started; `total` is `{ "usd", "sessions" }`, frozen when the milestone ships. Keys are exact, dollars are non-negative numbers, `sessions` a non-negative integer. Only dollars are measured (docs/costs.md); a record written while tokens were still stored also carries `in` and `out` beside every `usd`, both or neither: it stays valid, and they are never read or shown. Only `vbw run start`, `vbw run end`, `vbw ship`, `vbw milestone start` and `vbw prove` write it; the status line, the hooks and the panel never do (docs/costs.md). Added within schema 4: a record without it stays valid, so the schema stays 4 |
| `loop` | optional: the loop (docs/loop.md), no other keys. `items[]` holds, in the order started, `{ "id", "text", "proof", "status", "milestone"?, "req"?, "head"?, "baseline"?, "retried"?, "reverts"?, "left"?, "cost"?, "reason"?, "at"?, "opened_at"?, "stepped_at"?, "away"?, "budget"? }`: the backlog id `T<n>`, a snapshot of its text, `proof` `auto` or `human`, `status` `waiting`, `in_progress`, `shipped` or `parked`, the milestone opened for it, its requirement's id (`req`, kept from its open so the report still names it after a later milestone carries a skipped `[human]` requirement over), the commit (`head`, 40 hex digits) and per-session `baseline` taken at its start, `retried` (`{ fixes, plans }`), `reverts`, `left` (the commits a park left in place, each with why, as one sentence), `cost` (`{ usd }` or null), the `reason` it was parked and the time `at`; `opened_at`, the time the loop opened it, `stepped_at`, the time of the loop's last step on it, `away`, the whole seconds the loop was stopped while it was in progress (left out of its time), and `budget` (`{ seconds, basis }`, and `planned: true` once the plan set it), its time budget (docs/loop.md). A new loop that names the item an ended loop left in progress carries that item over, every field kept. A park fills `reverts` (the revert commits), `left` when it left a commit, `reason` and `cost` (frozen), and sets `status` to `parked`; `retried` holds the fix and plan ids already retried once. `ceiling` is null (`--no-ceiling`) or `{ usd, finish_item }` with `usd` above 0. `session` is the starting session or null; `started_at` an ISO-8601 UTC time; `baseline` the figures of each session when the loop started, as a milestone's baseline (`costs`). `stopping` is `{ at, session }`, set by `vbw loop stop`; `asked` is `{ item, instruction }`, the not-ready contract the loop handed back to the session (D334), removed by the next step that answers it; `ended` is `{ at, reason }` and `report` the relative path of the loop's report. Only `vbw loop start`, `vbw loop stop`, `vbw loop next` and `vbw loop park` write it. Added within schema 4: a record without it stays valid, so the schema stays 4 |

Unknown keys are rejected, at the top level and inside every item: an unknown
key is a typo, a stale field or a newer schema, and all three must be loud.

## Versioning

The schema says which features a record holds, so an older VBW that cannot read
one asks to be updated instead of calling the record corrupt. One table gives it:

| Feature | Schema |
|---|---|
| `settings.efforts` | 5 |
| a decision that names its plans (`decisions[].plans`) | 6 |
| `settings.mcp` | 7 |
| a recorded break that carries `tree` or `contract` (`plans[].mutations[]`) | 8 |
| an amendment (`plans[].amendments`, `checks[].amendments`), an awaited check (`plans[].awaits`) or a queued requirement (`requirements[].queued`) | 9 |
| a list of test file forms (`test_files` as an array: named forms, or a form with a dir) | 10 |
| a proof that kept its clean copies (`evidence.own.copy_slots`) | 11 |
| a break that names its rule by place (`plans[].mutations[].rule` as `{req, k}`) or a requirement reworded with its rules kept (`requirements[].reworded`) | 12 |
| a recorded break that carries `digests` (`plans[].mutations[].digests`) | 13 |
| a rule's `--none` entry marked `git` (`plans[].mutations[].git`, only `true`: its check reads the project through git) | 14 |
| a break whose digests are a list (`plans[].mutations[].digests` as `[{file, sha256}]`), or a plan's red-first runs (`plans[].red_runs`) | 15 |
| a test file form with a filter, rest or join line (`test_files` forms with `filter`, `rest` or `join`) | 16 |
| a list of workspace-wide files (`project.workspace_files`) | 17 |
| a fix that names its files (`fixes[].files`) | 18 |
| `settings.skills` or a plan's `skills` | 19 |
| a plan's or a lease's `adds` (add-only files) | 20 |
| a plan's `blocked_task` (the task a blocked plan names) | 21 |
| a main-session check (`checks[].main`), a plan with status `waiting` (recorded built, its main-session checks still to run) or a rule marked for main-session trials (`requirements[].rules[].main`, only `true`) | 22 |
| a recorded break's `runs` (`plans[].mutations[].runs`: each check's status and seconds) | 23 |
| a task claim's evidence (`by` or `judged` on a `{task, none}` entry of `plans[].mutations[]`) | 24 |
| a milestone's todos (`milestone.todos`) or start time (`milestone.started`), or a proof's time (`costs.proofs`) | 25 |
| a unit result's figure on the load-proof time basis (`evidence.checks[].scaled`, and the same on `commands` and `test_files`) | 26 |

A new key or allowed value of the record needs a schema bump (a key list or enum in `record.jq`, an interview value): a new table row, with `VBW_SCHEMA_MAX` and this page moved with it. `tools/check-record-shape.sh` enforces it against the digest pinned in `tests/standards.bats`. "Added within schema N: a record without it stays valid, so the schema stays N" is not used for new keys from this change on; the rows above that describe past additions keep their history.

The rule:

- The highest feature present wins, and 4 is the floor: every record this VBW
  writes is at least 4.
- A record below its content loads and is raised to the table's answer on its
  next write (D582), as a record of schema 1 to 3 already is.
- A record above its content is corrupt; the message names the feature that
  schema is only for.
- A VBW reads every schema up to its own (`VBW_SCHEMA_MAX`, currently 26), which is
  the table's top. A newer record makes it ask to be updated: an older kernel
  refuses a schema-9 record as newer (M51).
- An older VBW that meets a schema-18 record refuses it with the "needs a newer VBW" line, never calling it corrupt, and leaves it unchanged: update it (`/vbw:update`) and restart Claude Code.
- A schema 13 or 14 record's object digests become the list on its first write.
- There is no migration command.
- A break that still names its rule by text (`{req, text}`, written before schema 12) stays readable; the first write converts each to `{req, k}`, k being the place of the rule with that text (retired rules counted), and raises the schema to 12. A break whose text matches no rule is kept as it is.

Records of schemas 1 to 3, which an older VBW wrote, have no `protected` list.
They are still read, and they become schema 4 on their next write.

History of what older VBWs wrote:
a record whose checks use `alone` was schema 2, so an older VBW asks to update
instead of calling the record corrupt. A sorted todo (`sort` and `size`) or a stored
`recommendation` made it schema 3.

The last pass of each check is not in the record. The read lists that decide reuse are
a cache in the clone (`runs.json` in the git directory, see docs/proof.md), so a record never
carries it.

For example, an older VBW that reads up to schema 1 says this on a schema 2 record:

```text
this project needs a newer VBW: its record was written with schema 2, this VBW reads up to schema 1; update VBW with /vbw:update
```

The refusal comes before any validation, so the record is never called
corrupt, and it covers reads and writes: the file is never modified.
`vbw doctor` reports the same condition with the same advice, and gives the same
two answers as before: a newer schema means update VBW; a corrupt record means
restore it from git. A record below its content reaches neither, since it loads.

Exit codes of a command that opens the record:

| Code | Meaning |
|---|---|
| 3 | the record is damaged: invalid JSON, a non-numeric `schema`, or a validation failure |
| 4 | the record was written by a newer VBW: update VBW |

Every earlier schema keeps loading. The fixtures in `tests/fixtures/records`
(`v1.json`, and `future.json` for the refusal) are protected by check C29
(`tests/record-newer.bats`), so a change that stops an old record from loading
fails the proof.

## Consent

Commands and contract checks from the repository run only with the user's
consent, recorded by content hash in the clone's git directory:
`$(git rev-parse --git-common-dir)/vbw/consent.json`. A repository cannot ship
that file (clones never carry `.git` contents), it is writable under the Claude
Code sandbox, and linked worktrees share it. Granting consent is a user action
(`/vbw:approve`), never something an agent can do on its own.

Approval of the contract is therefore not a field of the record: the record
travels with the repository, so a field saying "approved" could be shipped by
anyone. The contract is approved when its current hash has consent
(docs/proof.md).
