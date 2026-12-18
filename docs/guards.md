# Guards

VBW's hooks (`plugin/hooks/hooks.json`) stop the few tool calls that would do
lasting harm, and say why. They are guard rails for an autonomous model, not a
sandbox: a determined program can always write a script and run it. The Claude
Code sandbox and permission rules remain the security boundary.

## What is denied

Every block ends with `Next: ` and says what to do instead, for
example `Next: leave src/x.js as it is; report that the plan needs it, so the
plan can be replanned with vbw apply`. The list of refusal kinds and their next
steps is in docs/workflows.md ("Every refusal and its next step").

Every block reaches you as well as Claude. The whole reason goes to Claude;
beside it you see one line, the reason's first line (what was refused and
why), for example `VBW guard blocked this call: .vbw/record.json is written
only by vbw (vbw help lists the commands)`. The `Next:` step is addressed to
Claude and stays in the reason. You see the line even when Claude finds
another way a moment later, so a refusal never passes unseen.

**Everywhere** (any project, VBW or not):

| Call | Why |
|---|---|
| `vbw approve`, however it is spelled (`"$X/bin/vbw" approve`, `bash bin/vbw approve`, inside `$(...)` or `sh -c`) | Approving the contract is the user's decision: `/vbw:approve` |
| `vbw loop start`, spelled any of those ways | Arming the loop is the user's own act, like approving: `/vbw:loop ITEM... --ceiling USD`. Next: ask the user to run it with the items and the ceiling they choose |
| `vbw loop next`, `vbw loop park` | The kernel's loop steps, run by the Stop hook of `/vbw:loop`, never a tool call. Next: end your turn; the Stop hook gives the next step |
| Writing the consent file (`<git-dir>/vbw/consent.json`) by redirect, by a non-reading program, or with a file tool | The same |
| Writing the store of recorded runs (`<git-dir>/vbw/runs.json`, the read lists that decide which check results are reused) the same ways | A forged read list could make a check pass without running; only the kernel writes it |

Naming the approval command in text (a commit message, `echo`, `grep`, a doc)
is not approving: only a command the shell would actually run is refused.

**Approving by answer.** The approval question (docs/proof.md) is answered in
Claude Code's own interface. A `PostToolUse` hook on `AskUserQuestion`
(`hooks/approve-answer.jq` and `hooks/approve-answer.sh`) runs after the user
answers. It acts only on a question named `Approve contract <12 hex>?`, and
only when the answer is exactly `Approve`; it then runs
`vbw approve --hash <fingerprint>` for that contract. Any other answer
(`Not yet`, or the user's own words) approves nothing and goes back to Claude
as what to change. Before the question is shown, a `PreToolUse` hook on
`AskUserQuestion` (`hooks/approve-ask.jq` and `hooks/approve-ask.sh`) adds
`Approve contract <12 hex>?` in front of an Approve / Not yet menu Claude asked
without it, while a contract waits for approval; other questions, a subagent's
questions and a question that already names a fingerprint are left as they are. The rewritten
question is shown to you as usual and you answer it: the hook never answers it
for you.

The model cannot approve through it. The hook sees only what the user
answered: Claude Code reports an answer to `PostToolUse` only after the user
gives it, so nothing the model writes can stand in for it. A question asked by
a subagent never counts. The guard above still refuses the model's own
`vbw approve`, so the answer hook is the only route besides the user typing
`/vbw:approve`.

**Cost does not grow with history.** A guard needs only three things from the
record: `schema`, `lease` and `protected` (the protected check files, one short
list in schema 4; it never reads the `checks`). While
`.vbw/runtime/glance.json` is current, that is newer than the record, the guard
reads those three from it with a normal parse, so it costs the same on a record
of 10 KB or 10 MB. The kernel keeps the glance newer with every record write
(docs/record.md). The guard reads `.vbw/record.json` instead when the glance is
missing, unreadable, lacks one of the three fields or is not newer (after
`git checkout`, `git reset`, a hand edit or a failed glance write). The answers
are the same; only the cost differs. The glance is never the source of truth.

## While a loop is on

While `/vbw:loop` is on (docs/loop.md), the Bash guard also denies the commands
that send work out of the project. The loop never leaves the project: every
ship stays local for you to review.

| Denied command | Then do it yourself |
|---|---|
| `git push` | push |
| `gh release` (except `list`, `view`, `download`) | release |
| `gh pr create` | open the pull request |
| `npm publish`, `cargo publish` | publish |
| `twine upload` | upload |
| `gem push`, `docker push` | push |
| `vercel` with options only, `vercel deploy`, `netlify deploy`, `fly deploy`, `flyctl deploy`, `wrangler deploy`, `wrangler publish` | deploy |
| `heroku container:push`, `heroku container:release`, `heroku pipelines:promote` | deploy |

`npx` and `bunx` in front of a command do not hide it. The answer is the same
for each, with the command and the last word filled in:

```
the loop never leaves the project: git push is not run while a loop is on
Next: wait for the loop to end, or stop it with /vbw:loop stop, then push yourself
```

It holds for every caller, including the main session and you through Claude:
the guard sees the command, not who sent it. Outside a loop (no loop on, or
after it ended or `/vbw:loop stop`), a plain `git push` stays allowed, as
before. The other guards are unchanged while a loop is on.

## When a guard fails

A guard can fail: it crashes, cannot start (`jq` or the guard's file is missing
or unreadable), or runs past its time limit. What happens depends on where the
call happens:

| Where | What happens |
|---|---|
| During a run (`.vbw/runtime/run-open` exists; the kernel keeps it with the glance) | The call is **blocked**. Claude sees `VBW guard: the guard failed while a run is open, so this call is blocked. Next: run vbw doctor to see why, then retry` (exit status 2). The same holds when the guard must read `.vbw/record.json` and cannot parse it |
| During a run, in another project that a write lands in, when the second pass cannot read that project's record while its run is open | The same: the call is blocked with the same text |
| In a VBW project with no open run | The call goes through, silently, as before |
| Outside a VBW project | Nothing changes and nothing is printed |

A guard that did not run to its end is told by its missing last line: the Bash
and file guards print `vbw-guard-done` last, and the reader (`hooks/read.sh`)
fails when it does not arrive (the guard crashed, was not found, or ran past its
time limit), which the hook command treats as a failed guard.

During a run the guard fails closed: a broken guard never lets a call through.
Nothing ever answers allow.

**Time limit.** A guard may use 5 seconds of CPU time, set with the shell's own
`ulimit -t 5` at the start of the hook command. Past that the shell stops the
guard. During a run the call is blocked with an answer that names the script or
the command the guard was judging and gives the next step, for example `VBW
guard: the guard ran past its CPU time limit while judging the script
<file>, so this call is blocked` followed by `Next: split the script into
smaller parts or simplify it, then retry`; outside a run the call goes through,
as for any failed guard. A guard that crashes is told apart: it keeps the
generic answer above. A healthy guard takes a few milliseconds, and the read of
a script costs in step with its size (a 311 KB script takes about 1.5 seconds
of CPU time, one just under the 512 KB limit about 3.5), so waiting on a busy
machine does not count: only CPU time does.

**If you are blocked.** Claude's own Bash calls may be blocked too, so run the
check yourself in a terminal, in the project folder:

```
vbw doctor
```

It reports what is wrong (for example `jq` missing) with the fix for each item
(docs/diagnostics.md). Fix it, then ask Claude to retry. If you cannot fix it
and want the run gone, `vbw run end` closes it (docs/workflows.md).

**In VBW projects** (the session's project holds `.vbw/record.json`; a corrupt
record still counts). Every part of VBW finds the project the way the kernel
does: the top folder of the git repository, which is the nearest folder at or
above the session's folder (`$CLAUDE_PROJECT_DIR`) that holds `.git`, never a
folder above it. A session started in a subfolder of a VBW project is guarded
exactly as one started at its top folder; a git repository inside the project
is a project of its own, with one exception: a submodule (its `.git` is a file
whose `gitdir:` line points into a `modules/` folder) with no
`.vbw/record.json` of its own belongs to the nearest folder above it that holds
`.git` and a record, so a session started there is guarded as the VBW project
that `vbw` commands there work on (docs/workflows.md, "Submodules"). A clone
nested in the project (its `.git` is a folder) and a linked worktree nested in
it (its `.git` file points into a `worktrees/` folder) stay projects of their
own. A path in a tool call
that is not absolute is read from the session's working folder, as the tool
reads it, and "outside the project" means outside that top folder:

| Call | Why |
|---|---|
| `rm -r` of `/`, `~`, `$HOME`, `.`, `..`, `*`, `.git` or `.vbw` | Destroys work |
| `git push` with `--force`, `--force-with-lease`, `--mirror`, `--delete`, `+ref` or `:ref` | Rewrites or deletes remote history |
| `git reset --hard`, `git clean -f`, `git checkout`/`git restore` of the whole tree (`.`, `*`, `:/`; `restore --staged` alone is fine), `git branch -D`, `git stash drop`/`clear`, `filter-branch`, `filter-repo`, `update-ref -d`, `reflog expire`/`delete` | Discards work git cannot give back |
| Reading or writing secret files: `.env` and `.env.*` (except `.example`, `.sample`, `.template`, `.dist`, `.defaults`), `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.kdbx`, `*.keystore`, `*.jks`, `id_rsa`/`id_dsa`/`id_ecdsa`/`id_ed25519`, `.netrc`, `.pgpass`, `.npmrc`, `.pypirc`, `credentials` | VBW never handles secrets. `ls`, `stat` and `test` on them are fine |
| Writing this project's `.vbw/record.json`, judged by its resolved path (a relative path is read from the folder the call runs in, a file tool's from the session's folder; a `cd` moves that folder only in a plain `&&` chain whose every `cd` names a folder the guard can read, and otherwise, in a subshell, a pipe, after `;`, `||` or a new line, or with a `cd` it cannot read (`cd -`, `cd ~-`, a bare `cd`, `cd ~` or a `cd` to a variable such as `$OLDPWD`), the folder the command started in is judged too): file tools, a redirect, or a writer naming it (`cp`, `mv`, `install`, `rsync`, `ln`, `tee`, `sed -i`, `perl -i`, `ed`, `rm`, `truncate`, `shred`, `dd of=`, `sort -o`, `awk` in place, `git checkout`/`restore`/`rm`/`mv`/`apply`, `find -delete`/`-exec`, `sponge`). A command that only reads it (`cat`, `jq`, `grep`, `ls`, `wc`, `find -path`) passes, and so does any other program that merely names it. An inline `-c` or `-e` program naming the record is refused, since the guard cannot tell a read from a write. Another folder's `.vbw/record.json` (a throwaway repository in a scratchpad, even a VBW project of its own) is not this project's record and is judged like any other file there; a shell path the guard cannot resolve (one starting with `~` or holding an expansion such as `$HOME`) that ends in `.vbw/record.json` still counts as the record | Only `vbw` writes the record, validated |

**During a run** (`record.lease`, docs/workflows.md), any **subagent** (the hook
input names an `agent_type`) is also held to the lease. The main session never is.

| Call | Why |
|---|---|
| Writing a project file outside `lease.files` (file tools; in a shell command, redirects, `tee`, `cp`/`rsync`/`install`/`ln` onto it, `mv` from or onto it, `sed -i`, `rm`; paths resolved, `..` included) | Builders write only their plan's files. A shell write gets the same refusal as a redirect to the same path. A copy reads its sources and writes only its destination: the last operand, `-t DIR` (GNU `cp`, `mv`, `install`, `ln`, in any spelling; rsync's `-t` is `--times`), or, for a destination ending in `/`, each source's name in that folder. A flag's value (`install -m 644`, `rsync --exclude X`) is not a file. After a bare `sed -i`, a word starting with `.` is BSD's backup suffix or GNU's file, so it is judged as a file. A folder named without a trailing `/` (`rm -r tests`, `cp a.js src`) is judged as the folder itself, since the guard reads text and cannot tell a folder from a file |
| Writing any path outside the project folder (file tools, shell redirects, programs that write files; `/tmp` included; in a shell command, a path through a shell or loop variable (`$OUT`, `${dir}/x`, `"$f"` in a `for` loop, `touch src/$name.txt`) is refused even inside the project: the refusal names the variable as written, says the guard cannot work out where the write lands, and asks for the plain path (from the project root or absolute); a path starting with `~` or holding another expansion counts as outside, since the guard reads the text and never expands it; a temporary file outside the project (a `/tmp` path, or `mktemp` with no `TMPDIR` set) is refused with a `Next:` line naming `TMPDIR` set to a folder in `.vbw/runtime/scratch/`, and `TMPDIR=.vbw/runtime/scratch/ mktemp` passes (a file tool's path is taken as written, so a plan file named `app/routes/$id.tsx` is written through the file tool); `/dev/null`, `/dev/stdout`, `/dev/stderr` and `/dev/tty` excepted) | A run writes only inside the project, and there only where the lease allows: nothing for a read-only run, the project's test files and `.vbw/` while planning, the plan's files while building. The refusal says so and ends with `Next: write inside the project folder instead, or put scratch work in .vbw/runtime/scratch/`; for a read-only run it ends with `Next: leave it; report what you needed in your result, this run's agents write nothing` |
| During `plan`, writing a project file that is neither under `.vbw/` nor a test file (`tests/`, `test/`, `spec/` or `__tests__/` folders; `.t` files under `t/`; `*.test.*`, `*_test.*`, `*.spec.*`, `*_spec.*`, `test_*.py`) | Planning writes the spec, plans and tests, never product code. The refusal says planning writes the project's test files and `.vbw/` and that product code is the build's, and ends with `Next: leave <file> as it is; put the check in a test file, or name <file> in a plan's files so the build writes it` |
| Writing an add-only file of the build run directly (Write, Edit, MultiEdit, any shell writer, a `>>` append) | Denied: the plan only adds lines to it. The refusal's `Next:` line names `vbw add` for appending lines. When an existing line must change, the Dev reports a DEVN-04 block naming the file, and the main session moves the file to the plan's files with `vbw apply --amend` (docs/workflows.md, Add-only files) |
| Writing `.vbw/runtime/glance.json` | Under any run, an agent's write is refused: only `vbw` writes the glance, like the record |
| An interpreter or shell running a script file whose text writes a protected check file, a file outside the plan's files or outside the project, or a file the guard cannot name (`python3 .vbw/runtime/scratch/x.py`, `bash fix.sh`, `python3 < x.py`) | The script is read like an inline program. The refusal names it: `<file> (run by <interpreter>): <call as written> writes <target>: ` and then the same reason and `Next:` line that write gets inline. A script the guard cannot obtain is refused with `<file> (run by <interpreter>): a script the guard cannot read: its path holds a shell expansion, or no readable file is at it and this command does not write it` and `Next: write the program with the Edit tool and run it, or give the program inline (-c, or a heredoc on standard input)` |
| Writing under `.vbw/runtime/scratch/` during a run | Allowed under `plan`, `build` and `fix`: the agents' one scratch folder for debugging scripts and logs, ignored by git and never read by a proof (agents create it). A read-only run (QA, mapping) still writes nothing, and under `build` or `fix` the rest of `.vbw/runtime/` stays refused as outside the run's files: a Dev's write under `.vbw/runtime/` outside its scratch folder (`.vbw/runtime/scratch_mut.out`, for example) is refused with `<path> is vbw's own folder, outside this run's files: agents write only their plan's files, and scratch output belongs in .vbw/runtime/scratch/` and `Next: leave <path> as it is; write scratch files (debugging scripts, logs, mutation output) under .vbw/runtime/scratch/`, never a replan |
| Running `vbw apply` in any mode (plain, `--patch`, `--add`, `--amend`), by any path to `vbw`, after a `cd`, inside a substitution or through a pipe, under any run (one exception: the Lead, `vbw:lead`, may run plain, `--patch` and `--add` under a `plan` run, because applying the plan is its job; `--amend` stays refused to it) | Refused to every run agent in two lines: `vbw apply changes the plan of record: only the main session runs it, in every mode (--amend, --patch, --add included)` and `Next: report it so the main session amends or patches the plan`. The main session (no agent) is never refused, and `vbw status`, `vbw show contract`, `vbw plan done` and the other kernel commands stay allowed |
| Writing a protected check file (any check's `files`) during `build` or `fix`, or, by a shell command, a folder that holds one or a glob that may match one (`sed -i … tests/*.test.js`, `rm -r t*`; `*` may cross `/`, as zsh's `**` does; brace expansion is not read, and a check file changed that way stops the proof until the user approves it) | A protected check file is never edited during a build (`Next: leave <file> as it is; the main session changes the check with vbw apply --patch, then the user approves it`); the one exception in a `build` run: after `vbw mutate` records a survivor, the check files that a check of the plan's own rules names, shared with other requirements' checks or not, open for the run's agents; a check file no check of the plan's own rules names stays protected. The opened files wait for one approval before the proof (docs/proof.md). The Lead runs the project's formatter and linter on check files before approval, and Devs format only their own files, so a formatter never changes an approved file. `vbw apply` refuses a plan that lists a protected check file among its files when the plan is sent (a full apply, `--add` and `--patch`, as `--amend` does), in these same words, so such a plan never reaches a build; a `--patch` carrying the check's own row with the file's new content stays accepted |
| Writing a protected check file during a `fix` run | Allowed for every requirement fix, a proof's fix included, for the check files of the fix's own requirement that no other requirement lists; they wait for one approval before the proof (docs/proof.md). A fix for a QA finding may also create a new test file. A project-command fix opens no check file. Any other check file stays protected; the refusal names the file and the files the fix may edit, and for a QA fix ends with `Next: put the regression test in a new test file and register it with vbw fix check` |
| Under `build` or `fix`, an agent's file write on a record of schema 1 to 3, which has no `protected` list | The guard cannot tell which files are protected, so it refuses until the record is saved by this VBW as schema 4. Run any `vbw` command that writes the record (such as `/vbw:vibe`) from the main session, then retry |
| An MCP tool (`mcp__SERVER__TOOL`) the project has not opened to the agent's role (no setting, a server not named, or, for Architect, Lead, Scout and QA, a tool not marked read-only) | Agents use only the MCP tools the project named for their role (section "MCP tools by role"). The refusal names the role and ends with `Next: the user adds or marks it with vbw config set mcp` |
| `git commit`, `commit-tree`, `push`, `rebase`, `merge`, `pull`, `cherry-pick`, `revert`, `am` | Commits go through `vbw commit`, with provenance |
| The same git commands (`commit`, `commit-tree`, `push`, ...) from VBW's chat (a hook input with no `agent_type`) while its autonomous run is armed (`.vbw/runtime/auto.<session>.json`) or the record holds a loop that has not ended | Follow the proof's Next line, or commit with `vbw commit`. With no armed run and no loop the chat is not checked: the user's own commands are never checked, in the chat or the terminal. The rule holds on a ship refusal too: the chat follows the refusal's Next line, a `vbw commit` of the milestone's own files. The user's own files are never committed by VBW's chat: it asks the user what to do with them |
| `git stash` (except `list`, `show`), `switch`, `reset`, `checkout` of a branch; `git checkout -- PATH` or `git restore PATH` outside `lease.files` | Agents share one working tree: nothing may move HEAD or other agents' changes |

The guard on check files does not change. What differs is the proof afterwards: a protected check file changed only by added lines is added-to, and the proof runs it with its approved content (docs/proof.md, Lines added to a check file). A file with a removed, changed or reordered line, or a new file, is waiting and stops the proof until approved. Only additions are safe to run against: all the approved content is still there, in order, so a build cannot make a check pass by weakening it.

**Programs that write files.** During a run, a subagent's `python`, `node`,
`deno`, `bun`, `perl`, `ruby`, `php` or `lua` command is judged like a shell
write: a file it writes outside `lease.files` gets the same refusal, naming the
path. The guard reads the paths the program text names as string literals
(`open('src/a.py', 'w')`, `Path('a').write_text`, `fs.writeFileSync('a', ...)`,
`File.write`, `os.remove`, `shutil.copy` and similar), in `-c`/`-e` code and in
a script given by heredoc (`python3 - <<'EOF'`), and the files given to
`perl -i`/`ruby -i`. Still allowed: reading, running tests (`python3 -m pytest`,
`node --test`), and writing inside the plan's files. A write whose target
the guard cannot read (a variable, an expression, another call) is refused; the
refusal names the call and the fix (a literal path, or the Edit tool). A program
that writes nothing passes, and a script file run by name (`python3 tools/x.py`)
is read like an inline one (next paragraph). Outside a run, programs are not
judged.

**Script files run by name.** A program an agent wrote during the run is read
too, however it is started. When `python`, `pypy`, `node`, `nodejs`, `perl`,
`ruby`, `php`, `lua`, `deno` or `bun` (or `sh`, `bash` or `zsh`) runs a file
(`python3 .vbw/runtime/scratch/x.py`, `bash fix.sh`, `python3 < x.py`), the
guard reads that file's text and judges it exactly as it judges the same text
given inline: the same files are refused for the same reasons. A shell script
is read as a shell command (its redirects, its `cp` and `rm`, the programs it
starts), a Python, Node, Perl or Ruby file as a program. Which text is read:

- When the same command writes the file (a heredoc into it, `tee`, or an `echo`
  or `printf` of a literal into it), the text comes from the command, and no
  file or git lookup is made. A file the command changes in any other way (`cp`,
  `sed -i`, a redirect from a variable or another command, a heredoc whose
  body holds `$` or a backtick) cannot be known before it runs, so it is refused
  as unreadable.
- Otherwise the file on disk is read, unless it is the project's own: committed
  and unchanged since the run started. The project's committed scripts
  (`python3 tools/x.py`, `bash tools/build.sh`) run as before, unread, after
  one git lookup. A script committed during the run is still read, because the
  comparison is with the commit the run started on (`vbw run start` records it
  in `.vbw/runtime/holder.json`; a run started by an older VBW has none, and
  `HEAD` stands in). A file under `.vbw/runtime/` is the agents' own scratch
  work, so it is read without the lookup.
- A script above 512 KB is refused by its size before any read, unless it is
  the project's own (committed and unchanged since the run started). The
  refusal is one line, `<file> (<N> KB) is too large to read before it runs`,
  and ends with `Next: run it in smaller parts, each under 512 KB`.
- A script the guard cannot obtain (a path starting with `~` or holding a shell
  expansion, or a file that does not exist and that the command does not
  write) is refused as unreadable, never allowed by default.

The refusal names the script file, the interpreter and the call inside it:
`<file> (run by <interpreter>): <call as written> writes <target>: ` followed by
the text the same write gets inline. Two limits: a script that starts another
script file by name is not followed, and a path a script writes outside the project is
refused as outside it, without asking the project it lands in. A `-c`, `-e` or
`-m` program and a heredoc on standard input stay inline programs, read as above.

**Another session's run** (D11): while a run with an owning session is open
(under 24 hours), a call from a different session (`session_id` differs from
`lease.session`), main conversation or agent, is denied when it writes a file in
`lease.files` (any project file when `files` is null, none when `[]`): file
tools, shell redirects, `tee`, `cp`/`rsync`/`install`/`ln` onto it, `mv` from
or onto it, `sed -i`, `rm`, read as during a run (copying from it is reading). The message
names the owning session; the user lifts it with `vbw run end --owner-closed`.
Other files stay editable, and the owning session is unaffected. A planning run
holds back only `.vbw/`, so it never blocks another session's source or docs
folders.

A lease older than 24 hours holds no one. During a run the Bash fast path is off
for subagents: every command they run is read.

## What each answer means

A hook gives Claude Code one of these answers. `tests/hook-answers.bats` pins
each one to the exact JSON.

| Answer | Sent by | What Claude Code does |
|---|---|---|
| `deny`, reason starting `VBW guard:`, with a message for you (`systemMessage`) beside it | the Bash and file guards | Blocks the tool call and shows Claude the reason, so it can choose another way; shows you the reason's first line, starting `VBW guard blocked this call:` |
| `ask`, with a rewritten question (`updatedInput`) | the approval-menu hook on `AskUserQuestion` | Shows the rewritten question to you; you answer it |
| Added context (`additionalContext`) | SessionStart; the approval-answer hook | Adds the text for Claude to read |
| A message for the user (`systemMessage`) | SessionStart (project made by a newer VBW, or VBW 2 just removed old VBW 1 command copies and you must reload); the approval-answer hook; the Bash and file guards, beside every `deny` | Shows you the message |
| No answer (no output, exit 0) | every hook, when it has nothing to say | Goes on as it normally would: your permission settings and prompts decide |

### No hook ever answers allow

Claude Code reads `allow` as "the hook decided, do not ask the user". On a
question that would mean the hook answered it in your place, so the approval
hook answers `ask` instead. Only your exact answer `Approve` approves a
contract. A standards test (`tools/check-hook-answers.sh`) fails if any hook
could answer `allow`.

### A failing hook gives no answer, except during a run

Outside a run, the four guard and approval hook commands exit 0 with no
output when they fail (bad input, missing `jq`). During a run the two guards
(Bash and file tools) block instead, as described in "When a guard fails". The
session-start hook has no `|| true`: if it fails (for example, no `jq`), it
prints an error and exits non-zero, but it never prints a decision. When a
hook gives no answer, Claude Code goes on as it normally would. A failure never
becomes an `allow`; it becomes a `deny` only for a guard during a run. A corrupt
`.vbw/record.json` is not a hook failure: the folder still counts as a VBW
project, the guards stay on, and a guarded call such as `vbw approve` is still
denied with a `VBW guard:` reason.

## How a command is read

The Bash guard judges what the shell would execute, not the text:

- Each simple command is found by splitting on `;`, `&&`, `||`, `|`, `&`,
  newlines, parentheses, braces and backticks. Its program is the first word
  after variable assignments and wrappers (`sudo`, `env`, `command`, `exec`,
  `nohup`, `time`, `nice`, `timeout`, `xargs`, `rtk` (RTK's rewrites), `if`/`then`/`do`/...).
- Quoted strings and heredoc bodies are data: `git commit -m "never rm -rf /"`
  is allowed (ledger D281).
- A comment is read as bash reads it, in a command and in a script file the
  guard reads (R308): outside quotes, a `#` at the start of a word (the start of
  a line, or after a blank or one of `;` `&` `|` `(` `)`) starts a comment that
  runs to the end of the line. A quote mark inside a comment pairs with nothing,
  so a write after a comment is judged and quoted text is never read as code. A
  `#` inside a word, a quoted string, `${#x}` or `$#` starts no comment.
- What the shell runs from inside strings is judged too: `$(...)` and `` `...` ``
  inside double quotes, and the script given to `sh -c`/`bash -c` or `eval`
  (three levels deep).
- Only a real substitution counts. In `echo "run vbw approve"`, a commit message
  that mentions `` `vbw approve` ``, or `echo "typed: \$(vbw approve)"` (escaped),
  nothing runs, so nothing is refused. `echo "$(vbw approve)"` runs it and is
  refused.
- Redirect targets (`> file`, `2>> file`, `< file`) are paths like arguments.

Reading the plan of record is not writing it: `cat`, `jq`, `sort`, `awk`
(without in-place editing), and `cp`, `rsync`, `install` or `ln` with the record
as the source are allowed. A copier whose destination is the record, or any
other program that names it, is refused.

A command that contains none of the words any rule needs (`rm`, `git`, `vbw`,
`consent`, `record.json`, a secret file name) is allowed without being read.
Three more things lift that: an agent's call (a subagent, whatever the words),
a command that names an absolute path or a `..` segment, and a command that
runs `cd`, because each can write into another project.

**A write is judged by the project it lands in, wherever the command runs
from.** Every write target (a redirect, a copier's destination, a program's
literal file, a `git checkout` or `git restore` path, a file tool's path) is
made absolute after any change of folder earlier in the command. `cd`,
`pushd`, `popd` and `git -C` are followed: a `cd DIR` joined by `&&` or `;`
moves the working folder for the commands after it, `pushd` and `popd` move it
there and back in order, and `git -C DIR` moves it for that one git command
only (several `-C` combine, as git does). A change of folder inside a subshell
`( ... )` ends at its closing bracket. A relative record.json written after
such a change counts as VBW's record, for every caller. A plan file named from
inside a nested folder (a crate in a workspace) is judged from the folder the
session is in.

Some changes of folder the guard cannot work out: a `cd`, `pushd` or `git -C`
to a variable, `~`, `-`, a command substitution or another expansion, a bare
`pushd`, `pushd +N` or `-N`, and a `popd` with no `pushd`. Under a run, a write
after one of them is refused. The refusal says the folder could not be worked
out and asks for the plain path (from the project root, or absolute). A command
with no write after it passes, and so does one that names an absolute path.

A write that stays inside the hook's
project is judged there by its record and run, as above. One that leaves it
is judged by the project it lands in: the nearest folder above the target
holding `.vbw/record.json` beside `.git`, a linked worktree included. Two VBW
projects in one clone stay separate, each judged by its own record. The
refusal is the very one the same write gets from inside that project, and an
agent of that run's session is held to its files while another session is held
off, as inside. A target in no project is judged as before: refused under the
hook's own run (an agent writes only inside the project), allowed otherwise.

How it runs (the second pass). The first pass is the guard's one `jq` call, the
only program that starts before it. It prints nothing, one decision, or a
request: the hook input without its `tool_input` (with the command when a script
line follows), one line for each target that leaves the project (its absolute
path and the refusal it gets when no project holds it), and one line for each
script file the command runs by name (the run's starting commit, the
interpreter, the path as written and in full, the working folder, and whether
the command writes the file itself). It always ends with the line `vbw-guard-done`. The reader,
`hooks/read.sh`, is sourced by the hook command (POSIX `sh`, so no process starts
for it) and reads that answer: a decision is printed as it is; for a request it
walks each target up to its project and runs one more `jq` call per other
project (`hooks/guard-read.jq`) over that project's record, or its glance when
newer. That record is read only when a target lands in another project (a nested
clone or worktree under the hook's own folder included); a target whose nearest
project is the hook's own is skipped after a few file tests, so a call that stays
inside costs what it did. For a script line it makes the git
lookup (the project's own committed script, unchanged since the run started,
ends there) and runs one more `jq` call over the script's text, in the hook's
own project; a call that runs no script file pays for neither.

## MCP tools by role

A project opens MCP servers to VBW's agents with one setting. It lives in
`record.settings.mcp`, so every clone of the project shares it through the record.

```
vbw config set mcp "github docs:read-only search:read-only=query,fetch"
vbw config set mcp default
```

- `SERVER` opens every tool of the server to the writing roles only.
- `SERVER:read-only` marks a pure server (all its tools only read) as read-only
  in one word: every tool is open to every role.
- `SERVER:read-only=TOOL,TOOL` marks a mixed server's read-only tools, by the
  names `/mcp` shows. Its other tools stay with the writing roles.
- `default` removes the setting. `vbw config` shows it as you set it, or
  `mcp: none`. With no setting every agent keeps only its role's built-in
  tools, and every MCP call is refused.

**Who gets what.** Dev, Debugger and Docs get every named tool. Architect, Lead,
Scout and QA get a tool only when you marked it read-only, never by a guess from
its name: `read_file`, `get_issue` or `search_docs` with no mark is refused for
them. The main session and agents that are not VBW's are never judged.

**The refusal** is a `VBW guard:` reason that names the agent's role and the
tool (or the server, when the setting does not name it) and ends with
`Next: add or mark it with vbw config set mcp`. For a reading role it says the
tool is not marked read-only.

**Every tool, not only MCP tools.** VBW's agents inherit the session's tools (no
`tools:` list); each role's `disallowedTools` hides the built-ins it must not have.
Every role keeps `ToolSearch`: it loads only tools the role already has, and
without it Claude Code would load every MCP tool's description into each agent
up front instead of on demand.
The tools guard is one PreToolUse entry with no matcher, so it sees
every tool a VBW agent calls. It lets through the role's own built-ins, the MCP
tools the setting opens to the role, and the tools Claude Code gives every agent
(`advisor` among them when you set an advisor model).
Any other tool is refused: another role's built-in, or one VBW does not know, such as
one a Claude Code update adds. The refusal names the tool, the role and a next step. The main
session is never judged and pays one small jq per tool call.

**What the guard cannot see.** It judges the call, not what the
server does inside. The guards see Write, Edit and Bash calls, so a
file an MCP tool writes is judged after the fact, by the run's scope check
(`<commit> (<plan>) changed <file>, which is not in the plan`),
never before the call. Mark a server read-only only when its tools really only read.

## Engineering

- **Per-tool-call hooks are jq itself** (build plan K20): no shell script, no
  interpreter startup of our own. On a Mac, Homebrew bash takes 9 ms just to
  start; jq is required by VBW anyway.
- **The tools guard** (`guard-tools.jq`, one PreToolUse jq entry with the matcher
  omitted, so it sees every tool an agent calls) is one more hook the bench
  measures, as the `guard (tools)` cases, the main session's call among them.
- **The guard command's own shell tests pick the input; jq does the rest.** The
  tests are built into the shell (no other program): they pick the glance, or
  nothing when it is not current. jq then reads the hook input, the record only
  when needed, and a sentinel file. jq skips a missing file, so the sentinel
  says whether this is a VBW project.
- **A guard blocks by accident never, by failure only during a run.** The
  approval-menu command ends in `|| true`. The two guards exit 2 only when
  their run-open flag is set; otherwise a guard that errors prints nothing and
  Claude Code decides as it normally would. `tests/guard-fail-closed.bats`
  pins both.
- **Budget:** VBW's own cost (the hook's CPU time minus that of the platform's
  `sh -c jq` startup) is at most 25 ms per call, judged for each guard alone,
  measured by `tools/bench-hooks.sh` in the release run (CI runs it on every
  pull request), including on a 20 KB heredoc command. CPU time, so waiting for
  a busy machine never counts, and a case over its budget is measured once more
  before it is judged (the bench says so): a slow hook is slow twice. The 25 ms is the
  meaning on a nominal machine (an M1 Max Mac, GitHub's macOS runner). The bench
  measures a reference workload (a guard-shaped jq call over a fixed
  document and program, both written by the bench) beside each case, and a case
  is judged against the reference of its own moment. The header prints the first
  measure once: `reference: <X> ms CPU per call; nominal <N> ms (...); ratio <R>`.
  After each case's verdict the bench prints
  `LABEL: reference beside it <X> ms CPU per call; ratio <R>; scaled budget <B> ms`.
  A case measured again is measured with a new reference beside it, and the
  second pair judges it. At a ratio
  of 1 or less every case is judged against 25 ms. Above 1, a case over 25 ms
  but within 25 ms times the ratio is reported slow (the line names the cost,
  the budget, the ratio and the scaled budget) and the bench still passes; a
  case above the scaled budget fails. `VBW_BENCH_REFERENCE_MS` stands in for the
  measured reference. CI sets no reference of its own. Measured in October 2026 (an M1 Max Mac and
  GitHub's macOS runners): the file guard about 4 to 5 ms, the answer hook about 1 ms.
  The Bash guard, measured in December 2026 on an M1 Max Mac under `PATH=/bin:$PATH`
  (every case is in `tools/probes/guard-headroom.json`): 20 to 23 ms in a call it judges
  alone, 44 to 48 ms when a second pass reads a script file. Most of that is jq
  compiling the guard's program, so the guard is written to keep that small: a
  message is built by `J` from an array, never by string interpolation (jq compiles
  each interpolation to many times what an array costs), the commands a loop
  keeps in are a text table, and a test several branches share is made once. The
  aim of 15% headroom (21 ms, 42 ms with a script file) is not met yet. A real slowdown
  (an added subprocess costs several ms) still shows. When the machine is too
  busy to measure (starting the shell and jq alone takes longer than 25 ms),
  the benchmark reports that the machine is busy, judges nothing and does not
  fail. The timed test case `tests/timed-bench-hooks.bats` (time a hook spends
  waiting) applies the same rule: a busy machine is reported, not failed, and a
  difference over its margin is measured once more. CI runs it with the same
  limit as a local run.

  An agent of a build or fix run runs the bench itself (R357), so a Dev who
  changes a guard's speed measures it without the main session. The bench
  writes only under `.vbw/runtime/scratch/bench-hooks/` of the folder it runs
  in, every write a plain path (the Bash guard of a run refuses a write whose
  path it cannot place: one through a variable, a `mktemp`, a `cd` to a
  variable), and removes that folder when it ends, fails or is stopped (INT,
  TERM, HUP). One bench runs per project: the folder is taken with `mkdir` and
  holds `pid`, the bench's process id; a second bench waits for a live holder,
  says which process it waits for and writes nothing, and takes over a folder
  whose bench is gone. The reference program and document are printed, never
  written to a folder the caller names: `VBW_BENCH_REFERENCE=program` and
  `VBW_BENCH_REFERENCE=document` print them to standard output and write
  nothing; `VBW_BENCH_REFERENCE_FILES=DIR` is refused (exit 2).

  Why the reference is measured net of startup (R233, measured 2026-10-31 with
  `VBW_BENCH_STEPS=1 bash tools/bench-hooks.sh`, on the Mac and in
  `tools/test-linux.sh`'s containers; CPU ms per call of the git input, 100 runs;
  the reference row is the bench's call as the step table runs it, startup included):

  | step | macOS (M1 Max, jq 1.7.1) | ubuntu-latest (24.04, jq 1.7.1) | Ubuntu 26.04 (jq 1.8.1) |
  |---|---|---|---|
  | sh startup | 4.2 | 0.4 | 0.4 |
  | jq startup | 6.9 | 1.9 | 1.9 |
  | program compile (Bash guard, startup included) | 19.2 | 15.1 | 15.1 |
  | program run (whole guard call, startup included) | 21.0 | 17.5 | 16.3 |
  | reference (startup included) | 15.7 | 12.4 | 11.7 |

  The cause of PR #740's gap: the guard's cases subtract the shell and jq startup, which is
  6.9 ms on a Mac and 1.9 ms on Linux, but the reference kept it. The reference now
  subtracts the startup too (the shell prelude row is the shell's own part of it).

  The Linux-only step, found at its row (R243, T212): **program compile**, the time jq
  takes to bind and generate code for the guard's own definitions, which it never runs.
  `.github/workflows/bench-steps.yml` ran every step on GitHub's three runners; the table
  gives the mean net ms of each step (CPU, per call), and its quotient to the reference run in
  parentheses (the reference run is 1.00 by definition; the gross startup rows are
  left out, they carry no quotient). Before is run 41312931896; after is run 41319529368 (both recorded in
  `tools/probes/guard-steps.json`).

| runner and run | shell prelude | program compile | program run | reference compile | reference run |
|---|---|---|---|---|---|
| macos-latest, before | 0.2 (0.02) | 16.7 (1.48) | 19.1 (1.69) | 8.2 (0.73) | 11.4 (1.00) |
| ubuntu-latest, before | 0.1 (0.01) | 13.9 (2.08) | 15.0 (2.24) | 4.8 (0.72) | 6.7 (1.00) |
| ubuntu-26.04, before | 0.1 (0.01) | 14.1 (2.13) | 15.0 (2.27) | 4.7 (0.71) | 6.6 (1.00) |
| macos-latest, after | 0.2 (0.01) | 11.7 (0.68) | 13.7 (0.79) | 12.9 (0.75) | 17.3 (1.00) |
| ubuntu-latest, after | 0.0 (0.00) | 17.9 (0.73) | 19.0 (0.78) | 21.0 (0.86) | 24.5 (1.00) |
| ubuntu-26.04, after | 0.0 (0.00) | 17.9 (0.73) | 19.0 (0.77) | 20.9 (0.85) | 24.5 (1.00) |

  The net rows subtract the shell and jq startup; the quotient is the step's net ms over
  the reference run's net ms. The cause: the reference compiled one trivial set of
  definitions while the guard compiles all of its own, and that compile costs about 1.35
  times more on Linux than on macOS (run 41317320402; not the regex library, not
  includes, not parsing). The fix is in the reference, not the guard: it now calls four in
  five of its definitions, so it carries the same compile work. The target, measured after
  the fix: each Ubuntu runner's program run quotient is within 1.25 times macOS's. The
  figures are 0.78 and 0.77 against 0.79, about 0.99 times macOS's. The nominal figure is
  one, 28.9 ms, with no per-system allowance.

  The compile split (`VBW_BENCH_STEPS=compile`, R302) times how jq compiles the Bash guard
  as a hook call compiles it: `guard-bash.jq` with every file its include lines name, read
  from those lines. Each row's label names the files it compiles, and a program that fails
  to compile stops the bench with jq's error instead of being timed:
  (a) `guard-bash.jq` with every file it includes, as the hook compiles it;
  (b) the same files joined into one file, with no include lookup;
  (c) the same files with every definition body emptied, so only parsing is timed;
  (d) the same files with each body under `if false`, so binding and code generation are
  timed but nothing runs;
  (e) the include files alone, in (d)'s form;
  (f) only the jq builtins the guard calls, each named under `if false`;
  (g) the reference program.
  The step table's program compile row compiles `guard-bash.jq` and its includes.

## SessionStart

In a VBW project, one line of context: the project state and what comes next.
The hook runs `vbw next` once, never `vbw status`, and reads the project line
from the glance that command refreshes.
Started in a subfolder of a VBW project, the line also names the project
folder, which VBW's paths (`.vbw/`, plan files) are relative to. It never
injects resume directives (ledger D289). At
every start, by an installed copy or one loaded with `claude --plugin-dir`, it
writes the loaded copy's PATH line in the file Claude Code provides for it
(`CLAUDE_ENV_FILE`: one VBW line, the earlier VBW lines removed, every other
line kept; when that is not a file it may write, it is left as it is and a
session that loaded a working tree is told the kernel's path), and the session
record below; and, in the project, when the session that runs a loop is resumed, the
loop's away mark (`.vbw/runtime/loop-away.SESSION`, docs/loop.md), so the time
its session was gone is not counted against the item's time budget.

VBW reads two things outside the project. The first is Claude Code's list of chats in `<claude-config-dir>/sessions/`, read for the name of the chat that holds a run and never written (docs/workflows.md). The second is the skills granted to VBW's agents in the user's own skills folder, `<claude-config-dir>/skills/<name>/SKILL.md`, read when a skill is granted (`vbw config set skills`), listed (`vbw tools`) or handed to the agents that plan, build or fix (`vbw next`), and never written (docs/tools.md). VBW itself writes nothing outside the project except four things: the slot store (`<claude-config-dir>/vbw/slots.json`, the computer-wide limit in docs/proof.md); the session record (`<claude-config-dir>/vbw/sessions/<session id>`, one line naming the plugin folder Claude Code loaded for the session, an installed copy or a `--plugin-dir` working tree, read by the status line and `vbw doctor`; written at every session start, and records older than 7 days are removed; D364, R285); Claude Code's per-session env file (`CLAUDE_ENV_FILE`), where the session start keeps one PATH line for the loaded copy (R285); and the user's `settings.json`.
