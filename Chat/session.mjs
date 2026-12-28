import { randomUUID } from "node:crypto"
import { approvals, input, isID, send, version, visible } from "./protocol.mjs"
import { Transcript } from "./transcript.mjs"
import { controlRequest, loadEfforts, openQuestion, panel } from "./controls.mjs"
import { Activity } from "./status.mjs"

function samePrompt(message, request) {
  if (message?.role !== "user" || message.synthetic || message.display === false) return false
  const parts = message.content
  if (typeof parts === "string") return !request.photo && parts.trim() === request.text.trim()
  if (!Array.isArray(parts)) return false
  const text = parts.filter(part => part?.type === "text").map(part => part.text).join("\n")
  const images = parts.filter(part => part?.type === "image").length
  return text.trim() === request.text.trim() && images === (request.photo ? 1 : 0)
}

export class ChatSession {
  constructor(api, clients, workspace, directory) {
    this.api = api
    this.clients = clients
    this.workspace = workspace
    this.seen = new Map()
    this.questions = new Map()
    this.activity = new Activity(directory,workspace)
    loadEfforts().then(get=>{ this.efforts = get; if (this.current()) this.scheduleState() })
  }

  reset(ctx) {
    this.dispose()
    this.epoch = randomUUID()
    this.ctx = ctx
    this.original = ctx.sessionManager.getSessionId()
    this.running = !ctx.isIdle()
    this.run = this.running ? randomUUID() : undefined
    this.pending = undefined
    this.questions.clear()
    this.changing = false
    this.queries = 0
    this.reviewed = undefined
    this.seen.clear()
    this.activity.change(this.original,this.running?"running":"idle")
    this.transcript = new Transcript(ctx, item => this.broadcast({type:"item", item}))
    for (const socket of this.clients) this.ready(socket)
  }

  current() {
    return !!this.ctx && this.original === this.ctx.sessionManager.getSessionId()
  }

  syncActivity() {
    const previous = this.activity.last?.phase
    const phase = this.questions.size || this.ctx.getPendingPlanReview?.() || approvals(this.ctx).length
      ? "waiting" : this.running ? "running" : (previous==="running" || previous==="waiting") ? "idle" : previous
    if (phase) this.activity.change(this.original,phase)
  }

  state() {
    this.syncActivity()
    let extras
    try { extras = panel(this) } catch {}
    return {
      panel:extras,
      running:this.running || !this.ctx.isIdle(), run:this.run,
      model:visible(this.ctx.model?.id, 128),
      waiting:this.questions.size > 0 || !!this.ctx.getPendingPlanReview?.(),
      approvals:approvals(this.ctx),
    }
  }

  ready(socket) {
    if (!this.current()) return socket.destroy()
    send(socket, {
      type:"ready", version, workspace:this.workspace, epoch:this.epoch,
      ...this.transcript.page(), ...this.state(),
    })
  }

  broadcast(packet) {
    for (const socket of this.clients) send(socket, {...packet, epoch:this.epoch})
  }

  scheduleState() {
    if (this.timer) return
    this.timer = setTimeout(() => {
      this.timer = undefined
      if (!this.current()) return
      try {
        if (this.clients.size) this.broadcast({type:"state", ...this.state()})
        else this.syncActivity()
      } catch {}
    }, 45)
  }

  event(e) {
    if (!this.current()) return
    switch (e.type) {
      case "agent_start":
        this.running = true
        this.run = randomUUID()
        this.activity.change(this.original,"running")
        break
      case "agent_end":
        this.running = false
        this.run = undefined
        this.questions.clear()
        this.transcript.finish()
        this.activity.change(this.original,e.messages?.some(m=>m.stopReason==="aborted")?"stopped":
          e.messages?.some(m=>m.stopReason==="error")?"failed":"finished")
        break
      case "message_start":
      case "message_update":
      case "message_end":
        this.transcript.message(e)
        if (e.type === "message_start") this.pending?.admit(e.message)
        return
      case "tool_execution_start":
        if (e.toolName === "ask") openQuestion(this,e)
        this.transcript.tool(e, "start")
        break
      case "tool_execution_update":
        this.transcript.tool(e, "update")
        return
      case "tool_execution_end":
        this.questions.delete(e.toolCallId)
        this.transcript.tool(e, "end")
        break
    }
    this.scheduleState()
  }

  request(socket, req) {
    if (!this.current() || !isID(req.epoch) || this.epoch !== req.epoch.toLowerCase()) return send(socket, {type:"error", code:"changed"})
    if (req.op === "ping") return send(socket, {type:"state", epoch:this.epoch, ...this.state()})
    if (req.op === "older") {
      if (typeof req.before !== "string" || !req.before) return socket.destroy()
      return send(socket, {type:"page", epoch:this.epoch, ...this.transcript.page(req.before)})
    }

    if (!isID(req.ticket)) return socket.destroy()
    const epoch = this.epoch
    const ticket = req.ticket.toLowerCase()
    const answer = (code,payload) => {
      if (this.epoch === epoch) send(socket, {type:req.op==="control"?"result":"ack",ticket:req.ticket,code,epoch,payload})
    }
    if (!Number.isSafeInteger(req.issued) || Math.abs(Date.now() / 1000 - req.issued) > 90) return answer("expired")
    for (const [ticket,time] of this.seen) if (time < Date.now() - 240000) this.seen.delete(ticket)
    if (this.seen.has(ticket)) return answer("duplicate")
    if (this.seen.size >= 180) return answer("busy")
    const mark = () => this.seen.set(ticket, Date.now())
    if (req.op === "control") return controlRequest(this,socket,req,answer,mark)
    if (req.op === "approve") {
      const approval = approvals(this.ctx).find(item => item.id === req.approval)
      if (!approval?.answerable || !["once", "deny"].includes(req.choice)) return answer("stale")
      mark()
      const ok = this.ctx.resolveToolApproval(approval.id, req.choice)
      answer(ok ? "resolved" : "stale")
      this.scheduleState()
      return
    }
    if (req.op === "stop") {
      if (!this.running || this.ctx.isIdle() || !isID(req.run) || this.run !== req.run.toLowerCase())
        return answer("stale")
      mark()
      this.ctx.abort()
      return answer("stopping")
    }
    if (req.op !== "send") return answer("invalid")
    const content = input(req)
    if (!content) return answer("invalid")
    const state = this.state()
    if (state.approvals.length || state.waiting) return answer("waiting")
    if (this.changing || this.pending || (state.running && req.queue !== true)) return answer("busy")
    mark()
    // sendUserMessage can wait for the entire turn. A user event acknowledges admission sooner.
    const finish = code => {
      if (this.pending?.ticket !== req.ticket || this.epoch !== epoch) return
      this.pending = undefined
      answer(code)
      this.scheduleState()
    }
    this.pending = {ticket:req.ticket, admit:message => {
      if (samePrompt(message,req)) finish("accepted")
    }}
    try {
      const action = this.api.sendUserMessage(content, state.running ? {deliverAs:"followUp"} : undefined)
      Promise.resolve(action).then(() => finish(state.running ? "queued" : "accepted"), () => finish("rejected"))
    } catch { finish("rejected") }
  }

  dispose() {
    clearTimeout(this.timer)
    this.timer = undefined
    this.transcript?.dispose()
    this.pending = undefined
    this.ctx = undefined
    this.epoch = undefined
  }
}
