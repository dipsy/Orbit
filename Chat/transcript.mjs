import { visible } from "./protocol.mjs"

// Project only visible user text, assistant text and tool records. Never serialize an OMP entry.
function textOf(content, limit) {
  if (typeof content === "string") return visible(content, limit)
  let result = ""
  if (!Array.isArray(content)) return result
  for (const part of content) {
    if (part?.type !== "text" || typeof part.text !== "string") continue
    result += (result ? "\n\n" : "") + part.text
    if (result.length > limit) break
  }
  return visible(result, limit)
}

function toolInput(args) {
  if (!args || typeof args !== "object") return ""
  const candidate = args.command ?? args.cmd ?? args.path ?? args.filePath ?? args.query ??
    args.pattern ?? args.url ?? args.question ?? args.description ?? args.title
  return visible(Array.isArray(candidate) ? candidate.join(" ") : candidate, 4096)
}

function difference(details) {
  if (!details) return ""
  if (typeof details.diff === "string") return visible(details.diff, 12000)
  if (!Array.isArray(details.files)) return ""
  return visible(details.files.slice(0, 8).map(f => visible(f?.diff, 6000)).filter(Boolean).join("\n"), 12000)
}

function messageRow(message, id, live) {
  const kind = message?.role
  if (kind !== "user" && kind !== "assistant") return
  if (message.synthetic || message.display === false) return
  const body = textOf(message.content, 64000)
  const images = Array.isArray(message.content) ? message.content.filter(p => p?.type === "image").length : 0
  const error = message.stopReason === "error" ? visible(message.errorMessage, 2000) || "Error"
    : message.stopReason === "aborted" ? "Stopped" : undefined
  if (!body.trim() && !images && !error) return
  return {id, kind, body, images, error, live, time:Number(message.timestamp) || undefined}
}

function toolRow(call, id, phase) {
  return {id, kind:"tool", name:visible(call.name, 96) || "Tool", input:toolInput(call.arguments),
    detail:visible(call.intent, 320), body:"", phase}
}

function result(row, value, phase) {
  const body = textOf(value?.content, 14000)
  if (row.name==="ask" && body.trim()==="Ask interrupted by message")
    return {...row, phase:"interrupted", body:"Форма закрыта сообщением пользователя.", diff:""}
  return {...row, phase, body, diff:difference(value?.details)}
}

function record(rows, tools, message, id) {
  if (message.synthetic || message.display === false) return
  const text = messageRow(message, id, false)
  if (text) rows.push(text)
  if (message.role === "assistant" && Array.isArray(message.content)) {
    for (const part of message.content) {
      if (part.type !== "toolCall" || !part.id) continue
      const tool = toolRow(part, id + "." + rows.length, "history")
      tools.set(part.id, tool)
      rows.push(tool)
    }
  } else if (message.role === "toolResult") {
    const tool = tools.get(message.toolCallId) ?? toolRow({name:message.toolName}, id, "history")
    if (!tools.has(message.toolCallId)) rows.push(tool)
    Object.assign(tool, result(tool, message, message.isError ? "failed" : "done"))
    tools.set(message.toolCallId, tool)
  }
}

export class Transcript {
  constructor(ctx, update) {
    this.update = update
    this.rows = []
    this.tools = new Map()
    this.nextID = 0
    this.liveID = null
    this.queue = new Map()
    this.older = ctx.sessionManager.getBranch()
    this.top = this.older.length
    this.prepend()
  }

  prepend() {
    const rows = []
    const end = this.top
    this.top = Math.max(0, end - 100)
    // Keep tool calls and their results in the same group whenever possible.
    for (let i = this.top; i > 0 && i > end - 160; i--) {
      if (this.older[i]?.message?.role === "user") break
      this.top = i - 1
    }
    const tools = new Map()
    for (let i = this.top; i < end; i++) {
      const entry = this.older[i]
      if (entry.type === "message" && entry.message) record(rows, tools, entry.message, "h" + i)
    }
    for (const [key, row] of tools) if (!this.tools.has(key)) this.tools.set(key, row)
    this.rows.unshift(...rows)
    if (!this.top) this.older = []
  }

  page(before) {
    let end = before ? this.rows.findIndex(item => item.id === before) : this.rows.length
    if (end < 0) return {items:[], more:false}
    while (this.top && end < 40) {
      const count = this.rows.length
      this.prepend()
      end += this.rows.length - count
    }
    const items = []
    let bytes = 0
    for (let i = end - 1; i >= 0 && items.length < 40; i--) {
      bytes += Buffer.byteLength(JSON.stringify(this.rows[i]))
      if (items.length && bytes > 300000) break
      items.unshift(this.rows[i])
    }
    return {items, more:this.top > 0 || end > items.length}
  }

  change(row, throttle = false) {
    if (!row) return
    const old = this.rows.findLastIndex(item => item.id === row.id)
    if (old >= 0) this.rows[old] = row
    else this.rows.push(row)
    if (!throttle) {
      this.queue.delete(row.id)
      this.update(row)
      return
    }
    this.queue.set(row.id, row)
    this.timer ??= setTimeout(() => this.flush(), 85)
  }

  flush() {
    clearTimeout(this.timer)
    this.timer = undefined
    for (const row of this.queue.values()) this.update(row)
    this.queue.clear()
  }

  message(event) {
    const msg = event.message
    if (msg?.synthetic || msg?.display === false) return
    if (msg?.role === "toolResult" && event.type === "message_end") {
      this.tool({toolCallId:msg.toolCallId, toolName:msg.toolName, result:msg, isError:msg.isError}, "end")
      return
    }
    if (msg?.role !== "user" && msg?.role !== "assistant") return
    const done = event.type === "message_end"
    const key = msg.role === "user" ? "userID" : "liveID"
    if (event.type === "message_start" || !this[key]) this[key] = "m" + ++this.nextID
    const row = messageRow(msg, this[key], !done && key === "liveID")
    if (row) this.change(row, event.type === "message_update")
    if (done) {
      this[key] = null
      if (msg.role === "assistant" && Array.isArray(msg.content)) {
        for (const part of msg.content) if (part.type === "toolCall" && part.id && !this.tools.has(part.id)) {
          const tool = toolRow(part, "t" + ++this.nextID, "running")
          this.tools.set(part.id, tool)
          this.change(tool)
        }
      }
    }
  }

  tool(event, action) {
    if (!event.toolCallId) return
    let row = this.tools.get(event.toolCallId)
    if (!row) row = toolRow({name:event.toolName, arguments:event.args, intent:event.intent}, "t" + ++this.nextID, "running")
    if (action === "start") {
      row = {...row, phase:"running", input:toolInput(event.args) || row.input, detail:visible(event.intent, 320) || row.detail}
    } else if (action === "update") {
      row = result(row, event.partialResult, "running")
    } else {
      row = result(row, event.result, event.isError ? "failed" : "done")
    }
    this.tools.set(event.toolCallId, row)
    this.change(row, action === "update")
  }

  finish() {
    this.flush()
    if (this.liveID) {
      const last = this.rows.findLast(x => x.id === this.liveID)
      if (last) this.change({...last, live:false})
    }
    this.liveID = null
    this.userID = null
    for (const [key, item] of this.tools) {
      if (item.phase !== "running") continue
      const row = {...item,phase:"stopped"}
      this.tools.set(key,row)
      this.change(row)
    }
  }

  dispose() {
    clearTimeout(this.timer)
    this.queue.clear()
  }
}
