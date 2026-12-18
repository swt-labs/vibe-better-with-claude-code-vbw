export const meta = {
  name: 'fixing',
  description: 'VBW: work the open fix items, a Dev per group of fixes that share files, groups in parallel',
  whenToUse: 'Started by /vbw:vibe when vbw next says fix, inside a vbw run start fix lease',
  phases: [{ title: 'Fix', detail: 'a Dev per group of fixes; groups have disjoint files' }],
}

// Kernel refusals reach the user as written (docs/workflows.md, "Refusals reach the user"):
// every agent schema requires refused, and the result carries them all, each named by
// the agent that saw it, so the router shows them word for word.
const REFUSED = {
  type: 'array',
  description: 'Each refusal VBW gave you: a vbw command that refused (it exited non-zero with a message starting "vbw:") or a tool call a guard blocked (a reason starting "VBW guard:"), each copied verbatim and whole, through its Next: line; [] when none',
  items: { type: 'string' },
}
// The project folder (args.root: vbw next --json or vbw root). A session started in a subfolder
// starts its agents there, so each agent is told where the project's paths are.
const projectRoot = (args && typeof args === 'object' && typeof args.root === 'string' && args.root) || ''
const where = projectRoot ? `\n\nThe project folder is ${projectRoot}. Every path VBW names (plan and check files, .vbw/...) is relative to it, whatever folder you start in: give file tools and shell redirects absolute paths under it, and run other shell commands from it (cd "${projectRoot}" && ...).` : ''
const refused = []
const ask = async (prompt, o) => {
  const r = await agent(prompt + where, o)
  for (const text of r && Array.isArray(r.refused) ? r.refused : []) {
    if (typeof text !== 'string' || !text.trim()) continue
    refused.push({ by: o.label, text })
    log(`${o.label} was refused: ${text}`)
  }
  return r
}
const reply = o => Object.assign(o, { refused })

// args: {groups: [["F1", "F3"], ["F2"]], models?: {dev?}, rigor?: {P1: {tier, models}}} (docs/workflows.md).
// Fixes in one group share files, so one Dev works them together.
const groups = ((args && args.groups) || []).filter(g => Array.isArray(g) && g.length > 0)
const models = (args && args.models) || {}
// R186, D369: the closing step is a few fixed commands and the record stays the source of truth.
const CLOSE_MODEL = 'haiku'
// The user's level, explanation depth and involvement (args.profile, from vbw next --json):
// every agent writes what reaches the user at that level.
const profile = (args && typeof args === 'object' && args.profile) || {}
const voice = `\n\nThe user's level: ${profile.level || 'small scripts or no-code'}. Explanation depth: ${profile.depth || 'plain with technical terms explained'}. Involvement: ${profile.involvement || 'options with a recommendation'}. Write whatever the user will read at that level and depth.`
// The Dev model of the highest-tier phase (a fix has no phase of its own).
const RANK = { express: 0, standard: 1, deep: 2 }
const top = Object.values((args && args.rigor) || {}).filter(c => c && c.models && c.models.dev)
  .reduce((a, c) => (!a || (RANK[c.tier] || 0) > (RANK[a.tier] || 0) ? c : a), null)
const devModel = top ? top.models.dev : models.dev
// The effort the profile gives a role and step (args.effort, from vbw next --json): the option
// for an agent call, or nothing when there is no table or no value (agents then run as before).
const table = (args && typeof args === 'object' && args.effort && typeof args.effort === 'object' && !Array.isArray(args.effort)) ? args.effort : {}
const effortOf = (role, step) => {
  const e = table[role] && typeof table[role] === 'object' ? table[role][step] : null
  return e ? { effort: e } : {}
}
if (groups.length === 0) return reply({ results: [], error: 'no fix groups given: pass args.groups from vbw next --json (detail.groups)' })

const STATE_PROP = {
  type: 'string',
  description: 'What the command printed, exactly as printed (one JSON line)',
}
// R316: a start or wait agent returns the kernel's answer to vbw fix done --start or --wait, as printed.
const JOB_RESULT = {
  type: 'object',
  required: ['state', 'refused'],
  properties: { state: STATE_PROP, refused: REFUSED },
}
// The closing Lead runs vbw run confirm, vbw run end and vbw run state.
const CLOSE_RESULT = {
  type: 'object',
  required: ['ended', 'recorded', 'report', 'state', 'refused'],
  properties: { refused: REFUSED, state: STATE_PROP, ended: { type: 'boolean' }, recorded: { type: 'boolean' }, report: { type: 'string' } },
}

const FIX_RESULT = {
  type: 'object',
  required: ['status', 'summary', 'notes', 'refused'],
  properties: {
    refused: REFUSED,
    status: { type: 'string', enum: ['done', 'blocked'] },
    summary: { type: 'string' },
    notes: { type: 'array', items: { type: 'string' } },
  },
}

// The round's one vbw fix done (R182), run after every Dev has returned, for the fixes whose Dev
// reported done. R316: it runs as a job the kernel owns: vbw fix done --start answers after one
// bounded wait, vbw fix done --wait JOB waits again, each in an agent of its own, until the kernel
// says the job finished. Only the kernel's answers say what closed.
const session = (args && args.session) || ''
const sh = c => (session ? `VBW_SESSION_ID=${session} ${c}` : c)
// The kernel's own answer, as an agent returned it (state). Null when it is missing or is not a JSON
// object with a state.
const jobAnswer = r => {
  try {
    let s = JSON.parse(r && r.state)
    if (typeof s === 'string') s = JSON.parse(s) // a model may hand the line back quoted once
    return s && typeof s === 'object' && !Array.isArray(s) && typeof s.state === 'string' ? s : null
  } catch (e) { return null }
}
// R306 (T275, T288): the kernel's own answer, vbw run state as the closing agent returned it, never
// the agent's word. Null when it is missing or is not the JSON {open, recorded}.
const kernelState = done => {
  try {
    let s = JSON.parse(done && done.state)
    if (typeof s === 'string') s = JSON.parse(s)
    return s && typeof s.open === 'boolean' && s.recorded && typeof s.recorded === 'object' && !Array.isArray(s.recorded) ? s : null
  } catch (e) { return null }
}
const jobAgent = (cmd, label) => ask(`Run ${cmd} (your own instructions, Close a run, allow it) and return what it printed exactly as printed in state. Change nothing else.${voice}`,
  Object.assign({ agentType: 'vbw:lead', label, schema: JOB_RESULT }, { model: CLOSE_MODEL }, effortOf('lead', 'close')))
// Starts the round's re-check and waits for the kernel's finished answer. Returns {answer, by}: the
// last readable kernel answer (null when none) and the command that finishes the round when it did not finish.
const runFixDone = async ids => {
  const startCmd = sh(`vbw fix done --start ${ids.join(' ')}`)
  let r = await jobAgent(startCmd, 'fix done')
  let answer = jobAnswer(r)
  if (!answer) { log(`the fix done agent gave no readable answer: run by hand: ${startCmd}`); return { answer: null, by: startCmd } }
  let n = 0
  while (answer.state === 'running') { // no cap on the waits: the kernel says stalled when progress stops (R353)
    n += 1
    const waitCmd = sh(`vbw fix done --wait ${answer.job}`)
    r = await jobAgent(waitCmd, `fix done wait ${n}`)
    const next = jobAnswer(r)
    if (!next) { log(`the fix done wait agent gave no readable answer: run by hand: ${waitCmd}`); return { answer, by: waitCmd } }
    answer = next
  }
  // R353 (T316): the kernel answers stalled once the job's finished-unit count has not moved for
  // longer than its slowest check's timeout. A job that keeps moving is waited on with no cap.
  if (answer.state === 'stalled') {
    const by = typeof answer.next === 'string' && answer.next ? sh(answer.next) : startCmd
    const since = answer.stall && typeof answer.stall.moved_at === 'string' ? answer.stall.moved_at : 'an unknown time'
    const at = /^\d{4}-\d\d-\d\dT/.test(since) && !isNaN(Date.parse(since)) ? new Date(since).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' }) : since
    log(`the re-check job ${answer.job} stopped making progress: its count last moved at ${at} (${since}), more than ${answer.stall && answer.stall.limit} s ago; the workflow stops waiting: run by hand: ${by}`)
    return { answer, by }
  }
  if (answer.state === 'finished') return { answer, by: '' }
  const by = typeof answer.next === 'string' && answer.next ? sh(answer.next) : startCmd
  log(`the re-check did not finish (the kernel says ${answer.state}): run by hand: ${by}`)
  return { answer, by }
}
// The run's own last step (R78, R81): confirm what the agents recorded, say plainly what was not,
// and end the run. Only when the router passed args.session.
const closeRun = async ids => {
  const confirm = sh(`vbw run confirm ${ids.join(' ')}`)
  const end = sh('vbw run end')
  const state = sh(`vbw run state ${ids.join(' ')}`)
  const done = await ask(`Close this VBW run (your own instructions, Close a run, allow it). Run ${confirm} (it exits 1 when some fixes were not recorded), then, whatever it said, run ${end}, then run ${state} and return its output exactly as printed in state. Answer ended (run end succeeded), recorded (confirm exited 0), state and report (the lines for what was not recorded, else "all recorded; run ended"). Change nothing else.${voice}`,
    Object.assign({ agentType: 'vbw:lead', label: 'close run', schema: CLOSE_RESULT }, { model: CLOSE_MODEL }, effortOf('lead', 'close')))
  if (!done) { log(`the closing agent stopped: run by hand: ${confirm} ; then ${end}`); return done }
  // The kernel decides: ended and recorded come from vbw run state, whatever the agent said.
  const k = kernelState(done)
  done.ended = Boolean(k) && k.open === false
  done.recorded = Boolean(k) && ids.every(id => k.recorded[id] === true)
  if (!k && done.report) log(done.report)
  if (!k) log(`the closing agent gave no readable vbw run state, so nothing is taken as done: run by hand: ${confirm} ; then ${end} ; then vbw run state ${ids.join(' ')}`)
  else {
    if (!done.recorded || !done.ended) log(done.report)
    if (!done.recorded) log(`not everything was recorded: check by hand with ${confirm}`)
    if (!done.ended) log(`the run is still open: run by hand: ${end}`)
  }
  return done
}

phase('Fix')
const NO_SUITE = ' Read the full output and the failing test names with vbw show fix instead of rerunning the suite. vbw show fix also names the files opened for this fix ("opened for this fix"): edit them as needed and commit them with vbw commit --fix FIX MSG FILE... Do not run the project\'s test command or its quick command: run only your fixes\' checks (vbw check). Commit your fix (a requirement fix commits its own requirement\'s check files with vbw commit --fix FIX MSG FILE..., and they wait for one approval by the user; code goes through its plan with vbw commit PLAN), check it with vbw check, then return. Do not run vbw fix done: the workflow runs it once for the round, after every Dev returns. If vbw show fix lists "broke finished work", those checks of finished work your fix broke must pass with vbw check before you return. The whole test command runs once, in the proof after this round. If your fix is for a failure of the test command itself, run only the failing tests you need to fix.'
// T123: a decision recorded after the approval may correct the plan the fix serves; the brief names them.
// #705: the fix ids, so an approval that left their plans as they were hides no decision from them.
const SINCE = ids => `vbw show decisions --since-approval ${ids.join(' ')} (decisions recorded since the contract was last approved with a change to the plans these fixes serve: where one differs from the plan, the decision wins).`
// A fix a QA finding opened is a gap in the tests too: the Dev adds the regression test (R160).
const QA_TEST = ' If a fix came from a QA finding (its source says qa), first write a test that fails while the problem exists: a case in the existing check file of the finding\'s requirement, or, only when it has none, a new test file registered with vbw fix check FIX (a check document on stdin); commit it with the fix. Edits to an approved check file of the finding\'s requirement wait for one approval by the user before the proof: say so in notes, never approve.'
// R321 (T286, #756): the union of the skills of a group's fixes (args.skills.fixes, args.skills.texts),
// each once, with its folder; the empty string for a group with none. The workflow reads no file.
const skillTexts = (args && typeof args === 'object' && args.skills && typeof args.skills.texts === 'object' && args.skills.texts) || {}
const skillNote = ids => {
  const per = (args && args.skills && args.skills.fixes) || {}
  const names = ids.flatMap(id => Array.isArray(per[id]) ? per[id] : []).filter(n => typeof n === 'string' && n && skillTexts[n])
  return [...new Set(names)].map(n => `\n\n## Skill ${n} (folder ${skillTexts[n].folder})\nThe user granted this skill for the plan these fixes serve. You may read the files it points to in that folder.\n\n${skillTexts[n].text}`).join('')
}
const results = await pipeline(groups, ids =>
  ask(ids.length === 1
    ? `Fix VBW fix item ${ids[0]}. Start with: vbw show fix ${ids[0]}; then ${SINCE(ids)}${NO_SUITE}${QA_TEST}${skillNote(ids)}${voice}`
    : `Fix VBW fix items ${ids.join(', ')} together: they touch the same files and may share one cause. Start with: ${ids.map(id => `vbw show fix ${id}`).join('; ')}; then ${SINCE(ids)}${NO_SUITE}${QA_TEST}${skillNote(ids)}${voice}`,
    Object.assign({ agentType: 'vbw:dev', label: ids.join('+'), phase: 'Fix', schema: FIX_RESULT },
      devModel ? { model: devModel } : {}, effortOf('dev', 'fix'))))

const out = groups.map((ids, i) => results[i]
  ? Object.assign({ fixes: ids }, results[i])
  : { fixes: ids, status: 'interrupted', summary: 'the Dev stopped before reporting', notes: [] })
const interrupted = out.filter(r => r.status === 'interrupted').length
if (interrupted > 0) log(`${interrupted} fixer(s) stopped before reporting; their fixes stay open`)
const doneIds = out.filter(r => r.status === 'done').flatMap(r => r.fixes)
const leftOut = out.filter(r => r.status !== 'done').flatMap(r => r.fixes.map(fix => ({ fix, status: r.status })))
leftOut.forEach(l => log(`${l.fix} is left open: its Dev ${l.status}`))
const fixCmd = doneIds.length ? sh(`vbw fix done --start ${doneIds.join(' ')}`) : ''
let job = null
if (doneIds.length) job = await runFixDone(doneIds)
const answer = job ? job.answer : null
const finished = Boolean(answer) && answer.state === 'finished'
const failed = Boolean(job) && !finished
let confirmation = null
// While the kernel says the job runs, vbw run end would refuse: the run stays open for the command logged above.
if (session && !(answer && answer.state === 'running')) confirmation = await closeRun(groups.flat())
// R316: a fix is closed only when the kernel says so: the finished job's answer, and, with a session,
// vbw run state. Nothing an agent says about a job the kernel has not finished counts.
const kernel = confirmation ? kernelState(confirmation) : null
const open = finished && Array.isArray(answer.open) ? answer.open.filter(o => o && typeof o.fix === 'string').map(o => ({ fix: o.fix, reason: String(o.reason) })) : []
const closedByJob = finished && Array.isArray(answer.closed) ? answer.closed : []
const closed = doneIds.filter(id => closedByJob.includes(id) && !open.some(o => o.fix === id) && (!session || (Boolean(kernel) && kernel.recorded[id] === true)))
const unrecorded = job ? doneIds.filter(id => !closed.includes(id) && !open.some(o => o.fix === id)) : []
unrecorded.forEach(id => {
  open.push({ fix: id, reason: finished ? 'the kernel has not recorded it as done' : 'the kernel has not finished the re-check' })
  log(`${id} is not done: the kernel has not recorded it; run by hand: ${(job && job.by) || fixCmd}`)
})
open.forEach(o => log(`${o.fix} stays open: ${o.reason}`))
// T174: check files waiting for the user's approval stop the round's re-check at once; the
// approval is the next step (vbw next asks), and the proof after it runs every check.
const approval = finished && Array.isArray(answer.approval) ? answer.approval.filter(f => typeof f === 'string') : []
if (approval.length) log(`the user's approval comes next: check files wait for it (${approval.join(', ')}), so vbw fix done ran no check; vbw next asks, then vbw prove runs every check`)
const fixdone = { command: fixCmd || null, job: answer && answer.job ? answer.job : null, closed, open, left_out: leftOut, approval }
const complete = interrupted === 0 && !failed && unrecorded.length === 0 && (!session || Boolean(confirmation && confirmation.recorded && confirmation.ended))
return reply(confirmation ? { results: out, complete, fixdone, confirmation } : { results: out, complete, fixdone })
