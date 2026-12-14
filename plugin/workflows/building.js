export const meta = {
  name: 'building',
  description: 'VBW: build one wave of ready plans in parallel, a Dev per plan (Docs for documentation plans), each to its own green checks',
  whenToUse: 'Started by /vbw:vibe when vbw next says build, inside a vbw run start build lease',
  phases: [{ title: 'Build', detail: 'a Dev (or Docs) per plan; disjoint files' }],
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

// args: {plans: ["P1.1", ...], docs?: ["P2.1"], effort?: {dev?: {build}, docs?: {build}, lead?: {close}}, models?: {dev?, docs?; models.lead is not used for closing}, rigor?: {P1: {models, tier}}} (docs/workflows.md).
// docs: the plans the Lead marked as documentation, built by the Docs agent.
const plans = (args && args.plans) || []
const docs = (args && args.docs) || []
const models = (args && args.models) || {}
// R186, D369: the closing step is a few fixed commands and the record stays the source of truth.
const CLOSE_MODEL = 'haiku'
const rigor = (args && args.rigor) || {}
// The user's level, explanation depth and involvement (args.profile, from vbw next --json):
// every agent writes what reaches the user at that level.
const profile = (args && typeof args === 'object' && args.profile) || {}
const voice = `\n\nThe user's level: ${profile.level || 'small scripts or no-code'}. Explanation depth: ${profile.depth || 'plain with technical terms explained'}. Involvement: ${profile.involvement || 'options with a recommendation'}. Write whatever the user will read at that level and depth.`
// The effort the profile gives a role and step (args.effort, from vbw next --json): the option
// for an agent call, or nothing when there is no table or no value (agents then run as before).
const table = (args && typeof args === 'object' && args.effort && typeof args.effort === 'object' && !Array.isArray(args.effort)) ? args.effort : {}
const effortOf = (role, step) => {
  const e = table[role] && typeof table[role] === 'object' ? table[role][step] : null
  return e ? { effort: e } : {}
}
if (plans.length === 0) return reply({ results: [], error: 'no plans given: pass args.plans from vbw next --json' })

const CLOSE_RESULT = {
  type: 'object',
  required: ['ended', 'recorded', 'report', 'state', 'refused'],
  properties: {
    refused: REFUSED,
    state: { type: 'string', description: 'What vbw run state printed, exactly as printed (one JSON line)' },
    ended: { type: 'boolean' },
    recorded: { type: 'boolean' },
    report: { type: 'string' },
  },
}

const BUILD_RESULT = {
  type: 'object',
  required: ['status', 'summary', 'notes', 'refused', 'tasks'],
  properties: {
    refused: REFUSED,
    status: { type: 'string', enum: ['done', 'blocked'] },
    summary: { type: 'string' },
    notes: { type: 'array', items: { type: 'string' } },
    // R324 (T227): one item per task of the plan, so a task the builder did not carry out is never counted done.
    tasks: {
      type: 'array',
      description: 'One item per task of the plan, in order: its number, whether you carried it out, and the reason when you did not',
      items: {
        type: 'object',
        required: ['task', 'done', 'reason'],
        properties: { task: { type: 'integer' }, done: { type: 'boolean' }, reason: { type: 'string' } },
      },
    },
  },
}

const BLOCK_RESULT = {
  type: 'object',
  required: ['status', 'summary', 'notes', 'refused'],
  properties: { refused: REFUSED, status: { type: 'string', enum: ['done', 'blocked'] }, summary: { type: 'string' }, notes: { type: 'array', items: { type: 'string' } } },
}

// The run's own last step (R78, R81): confirm what the agents recorded, say plainly
// what was not, and end the run. Only when the router passed args.session.
const session = (args && args.session) || ''
// R306 (T275, T288): the kernel's own answer, vbw run state as the closing agent returned it, never
// the agent's word. Null when it is missing or is not the JSON {open, recorded}.
const kernelState = done => {
  try {
    let s = JSON.parse(done && done.state)
    if (typeof s === 'string') s = JSON.parse(s) // a model may hand the line back quoted once
    return s && typeof s.open === 'boolean' && s.recorded && typeof s.recorded === 'object' && !Array.isArray(s.recorded) ? s : null
  } catch (e) { return null }
}
const closeRun = async ids => {
  if (!session) return null
  const sh = c => `VBW_SESSION_ID=${session} ${c}`
  const confirm = sh(`vbw run confirm ${ids.join(' ')}`)
  const end = sh('vbw run end')
  const state = sh(`vbw run state ${ids.join(' ')}`)
  const done = await ask(`Close this VBW run (your own instructions, Close a run, allow it). Run ${confirm} (it exits 1 when some plans were not recorded), then, whatever it said, run ${end}, then run ${state} and return its output exactly as printed in state. Answer ended (run end succeeded), recorded (confirm exited 0), state and report (the lines for what was not recorded, else "all recorded; run ended"). Change nothing else.${voice}`,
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

// T123: a decision recorded after the approval may correct the plan mid-milestone; the brief names them.
// #705: the plan's id, so an approval that left the plan as it was hides no decision from it.
const SINCE = id => `vbw show decisions --since-approval ${id} (decisions recorded since the contract was last approved with a change to this plan: where one differs from the plan, the decision wins).`

// R261: the stack packs (args.packs, args.packs_root from vbw next --json). A plan with a pack gets a
// note naming the pack's dev text by path (the workflow reads no file); a plan without one gets the empty string.
const packsRoot = (args && typeof args === 'object' && typeof args.packs_root === 'string' && args.packs_root) || ''
const packNote = id => {
  const names = (args && args.packs && args.packs.plans && Array.isArray(args.packs.plans[id])) ? args.packs.plans[id].filter(n => typeof n === 'string' && n) : []
  return packsRoot && names.length ? `\n\nThis plan's stack pack text: read ${names.map(n => `${packsRoot}/${n}/dev.md`).join(' and ')} first.` : ''
}

// R321 (T286, #756): the full text of the skills a plan names (args.skills.plans, args.skills.texts from
// vbw next --json; the workflow reads no file). Each skill gets a heading naming it and its folder;
// a plan naming none gets the empty string, so its prompt is the one it gets without skills.
const skillTexts = (args && typeof args === 'object' && args.skills && typeof args.skills.texts === 'object' && args.skills.texts) || {}
const skillNote = id => {
  const names = (args && args.skills && args.skills.plans && Array.isArray(args.skills.plans[id])) ? args.skills.plans[id].filter(n => typeof n === 'string' && n && skillTexts[n]) : []
  return [...new Set(names)].map(n => `\n\n## Skill ${n} (folder ${skillTexts[n].folder})\nThe user granted this skill for this plan. You may read the files it points to in that folder.\n\n${skillTexts[n].text}`).join('')
}

phase('Build')
const results = await pipeline(plans, id => {
  const role = docs.includes(id) ? 'docs' : 'dev'
  const cell = rigor[id.split('.')[0]]
  const m = (cell && cell.models && cell.models[role]) || models[role]
  const tier = cell && cell.tier
  const mutate = tier === 'standard' || tier === 'deep' ? ` This plan's rigor tier: ${tier}. Do the mutation step of your instructions before vbw plan done.` : ''
  return ask(`Execute VBW plan ${id}. Start with: vbw show plan ${id}; then ${SINCE(id)}${mutate} Mark every task commit with its task number: vbw commit --task K ${id} MESSAGE FILE... (K is the number vbw show plan gives the task).${role === 'dev' ? packNote(id) : ''}${skillNote(id)}${voice}`,
    Object.assign({ agentType: `vbw:${role}`, label: `${role} ${id}`, phase: 'Build', schema: BUILD_RESULT },
      m ? { model: m } : {}, effortOf(role, 'build')))
})

// An agent that was stopped or died returns null: its plan stays "building"
// until vbw run end returns it to the next wave. Say so instead of hiding it.
const out = plans.map((id, i) => results[i]
  ? Object.assign({ plan: id }, results[i])
  : { plan: id, status: 'interrupted', summary: 'the agent stopped before reporting', notes: [] })
// R324 (T227): a plan whose answer has a task not done is blocked through vbw naming that task (the first
// one not done, the others' reasons joined into its reason); a plan the Dev recorded done is reset first.
// The workflow never asks for vbw plan done.
const blockCell = async r => {
  const bad = Array.isArray(r.tasks) ? r.tasks.filter(t => t && t.done === false) : []
  if (bad.length === 0) return
  const first = bad[0]
  const reasons = bad.map((t, i) => (i === 0 ? '' : `task ${t.task}: `) + (t.reason || 'not done')).join('; ')
  const got = await ask(`A builder did not carry out every task of VBW plan ${r.plan}, so the plan must not count as done. Run vbw show plan ${r.plan}; when it says the plan is done, run vbw plan reset ${r.plan} first. Then run vbw plan block ${r.plan} --task ${first.task} ${JSON.stringify(reasons)} (that exact reason). Never run vbw plan done. Answer status blocked, a summary and notes. Change nothing else.${voice}`,
    Object.assign({ agentType: 'vbw:lead', label: `block ${r.plan}`, schema: BLOCK_RESULT }, { model: CLOSE_MODEL }, effortOf('lead', 'close')))
  r.status = 'blocked'
  r.summary = `task ${first.task} was not done: ${reasons}${got ? '' : `; the block was not confirmed: run by hand: vbw plan block ${r.plan} --task ${first.task} "<reason>"`}`
}
await Promise.all(out.map(blockCell))
const interrupted = out.filter(r => r.status === 'interrupted').length
if (interrupted > 0) log(`${interrupted} agents stopped before reporting; their plans return to the next wave`)
const confirmation = await closeRun(plans)
const complete = interrupted === 0 && (!session || Boolean(confirmation && confirmation.recorded && confirmation.ended))
return reply(confirmation ? { results: out, complete, confirmation } : { results: out, complete })
