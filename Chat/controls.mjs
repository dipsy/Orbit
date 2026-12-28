import { randomUUID } from "node:crypto"
import { basename } from "node:path"
import { visible, isID } from "./protocol.mjs"
import { files, page, projectDiff } from "./project.mjs"
import { answerText, parseAsk, planSnapshot, reviewDetails } from "./reviews.mjs"
import { attachedSessions } from "./status.mjs"

const reads = new Set(["models","sessions","files","changes","diff","question","review","context"])
const knownErrors = new Set(["stale","busy","unavailable","invalid","rejected","git","large","folder","file","binary","disabled","conflict","planMissing"])
const selector = model => model?.provider+"/"+model?.id
const control = s => typeof s==="string" && s.length<=512 && !/[\x00-\x1f\x7f]/.test(s)
const nonnegative = n => Number.isFinite(n) && n>=0 ? Math.round(n) : undefined

export async function loadEfforts() {
  try { return (await import("@oh-my-pi/pi-catalog/model-thinking")).getSupportedEfforts }
  catch { return undefined }
}

function models(ctx) {
  const all = new Map()
  for (const model of ctx.models?.list?.()??[]) {
    if (!model?.id || !model?.provider || !control(selector(model))) continue
    if (model.kindConfig?.kind && model.kindConfig.kind!=="chat") continue
    all.set(selector(model),model)
  }
  return all
}

function modelPage(ctx, req) {
  const active = selector(ctx.model)
  const rows = Array.from(models(ctx),([id,model])=>({
    id,title:visible(model.name||model.id,160),detail:visible(id,512),selected:id===active,
    count:nonnegative(model.contextWindow),
  }))
  rows.sort((a,b)=>Number(b.selected)-Number(a.selected)||a.detail.localeCompare(b.detail))
  return page(rows,req)
}

async function history(owner,req) {
  const ctx = owner.ctx
  const manager = ctx.sessionManager
  if (!manager.getSessionDir?.()) return {entries:[],total:0}
  let list
  try {
    const api = await import("@oh-my-pi/pi-coding-agent")
    list = await api.SessionManager.list(ctx.cwd,manager.getSessionDir())
  } catch {
    if (!manager.constructor?.list) throw Error("unavailable")
    list = await manager.constructor.list(ctx.cwd,manager.getSessionDir())
  }
  const attached = await attachedSessions(owner.activity.directory)
  const distinct = new Map()
  for (const s of list) {
    if (!isID(s.id) || s.cwd!==ctx.cwd || (!s.messageCount && !s.title)) continue
    const excerpt = visible(s.firstMessage,180).replace(/\s+/g," ").trim()
    const title = visible(s.title,130).trim()
    distinct.set(s.id,{
      id:s.id, title:title||excerpt||"Oh My Pi", detail:title?excerpt:visible(s.model,80),
      time:nonnegative(+s.modified/1000), count:nonnegative(s.messageCount),
      selected:s.id===owner.original, workspace:attached.get(s.id),
    })
  }
  const items = Array.from(distinct.values()).sort((a,b)=>Number(b.selected)-Number(a.selected)||(b.time??0)-(a.time??0))
  return page(items,req)
}

async function context(ctx) {
  const breakdown = await ctx.getContextBreakdown?.()
  if (!breakdown) throw Error("unavailable")
  const keys = ["messages","skills","instructionFiles","systemTools","systemContext","systemPrompt"]
  const entries = keys.map(id=>({id,title:id,count:nonnegative(breakdown[id+"Tokens"])}))
    .filter(entry=>entry.count!=null)
  if (!entries.length && Array.isArray(breakdown.categories)) {
    for (const item of breakdown.categories) if (keys.includes(item.id))
      entries.push({id:item.id,title:item.id,count:nonnegative(item.tokens)})
  }
  return {entries}
}

export function openQuestion(owner,event) {
  const q = {id:randomUUID(),call:event.toolCallId}
  owner.questions.set(q.call,q)
  parseAsk(event.args).then(form=>{
    if (!form || owner.questions.get(q.call)!==q || !owner.current()) return
    q.form = form
    owner.scheduleState()
  }).catch(()=>{})
}

export function panel(owner) {
  const {ctx,api} = owner
  const usage = ctx.getContextUsage?.()
  const plan = planSnapshot(ctx)
  const q = Array.from(owner.questions.values())[0]
  const levels = (ctx.model && owner.efforts?.(ctx.model) || []).filter(x=>control(x)&&x.length<=30)
  return {
    version:2,
    session:isID(owner.original)?owner.original:undefined,
    folder:visible(ctx.cwd,4096), project:visible(ctx.cwd?basename(ctx.cwd):"",180),
    title:visible(api.getSessionName?.() ?? ctx.sessionManager.getSessionName?.(),120),
    provider:visible(ctx.model?.provider,100), selector:ctx.model?visible(selector(ctx.model),512):undefined,
    effort:visible(api.getThinkingLevel?.(),30),levels,
    tokens:nonnegative(usage?.tokens),window:nonnegative(usage?.contextWindow??ctx.model?.contextWindow),
    planning:ctx.sessionModes?.getState?.()?.plan?.status==="active",
    plan:plan?{id:plan.reviewId,title:visible(plan.title,140)}:undefined,
    question:owner.questions.size===1 && q?.form && !q.answered?{id:q.id,title:q.form.fields[0].title}:undefined,
    activity:owner.activity.last,
  }
}

function ready(owner,ctx) {
  if (!owner.current() || owner.ctx!==ctx) throw Error("stale")
  if (owner.running || !ctx.isIdle() || ctx.hasPendingMessages?.() || owner.pending || owner.questions.size ||
      ctx.getPendingPlanReview?.() || ctx.getPendingToolApprovals?.()?.length) throw Error("busy")
}

async function apply(owner,req) {
  const {ctx,api} = owner
  const q = Array.from(owner.questions.values())[0]
  switch(req.command) {
    case "files": return files(ctx.cwd,req)
    case "diff":
    case "changes": return projectDiff(ctx.cwd,req)
    case "sessions": return history(owner,req)
    case "models": return modelPage(ctx,req)
    case "context": return context(ctx)
    case "review":
    case "decidePlan": return reviewDetails(owner,req)
    case "question":
    case "answer": {
      if (owner.questions.size!==1 || !q?.form || q.id!==req.target || q.answered || ctx.isIdle() ||
          ctx.getPendingToolApprovals?.()?.length || ctx.getPendingPlanReview?.()) throw Error("stale")
      if (req.command==="question") return {form:q.form}
      const reply = answerText(q.form,req.answers)
      // The interactive TUI handles a user's steering message by closing the ask overlay.
      q.answered = true
      try { await api.sendUserMessage(reply,{deliverAs:"steer"}) }
      catch { q.answered = false; throw Error("rejected") }
      return {}
    }
  }
  ready(owner,ctx)
  switch(req.command) {
    case "rename": {
      if (!control(req.value) || !req.value.trim() || req.value.length>80 ||
          visible(req.value,80)!==req.value) throw Error("invalid")
      await api.setSessionName(req.value.trim())
      break
    }
    case "model": {
      const model = models(ctx).get(req.target)
      if (!model) throw Error("stale")
      if (!await api.setModel(model)) throw Error("rejected")
      break
    }
    case "effort": {
      if (!ctx.model || selector(ctx.model)!==req.target || !owner.efforts?.(ctx.model)?.includes(req.value)) throw Error("stale")
      await api.setThinkingLevel(req.value)
      break
    }
    case "plan": {
      if (!["enter","exit"].includes(req.choice) || !ctx.sessionModes?.set) throw Error("unavailable")
      const result = await ctx.sessionModes.set({mode:"plan",action:req.choice})
      if (!result.ok) throw Error(result.code)
      break
    }
    case "openPlan":
      if (!await ctx.openPlanReview?.()) throw Error("planMissing")
      break
    case "compact":
      if (req.choice!=="confirm" || !ctx.compact) throw Error("invalid")
      await ctx.compact()
      break
    default: throw Error("invalid")
  }
  return {}
}

export function controlRequest(owner, socket, req, sendResult, mark) {
  const epoch = owner.epoch
  const change = !reads.has(req.command)
  if (change && owner.changing) return sendResult("busy")
  if (owner.queries>=6) return sendResult("busy")
  if (change) { mark(); owner.changing = true }
  owner.queries++
  const success = payload => {
    if (owner.epoch!==epoch || !owner.current() || socket.destroyed) return
    if (Buffer.byteLength(JSON.stringify(payload))>750000) return sendResult("large")
    sendResult("ok",payload)
  }
  apply(owner,req).then(success).catch(error=>{
    if (owner.epoch===epoch) sendResult(knownErrors.has(error?.message)?error.message:"unavailable")
  }).finally(()=>{
    if (owner.epoch!==epoch) return
    owner.queries--
    if (change) { owner.changing = false; owner.scheduleState() }
  })
}
