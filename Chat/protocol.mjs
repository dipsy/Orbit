import { stripVTControlCharacters } from "node:util"

export const version = 1
export const isID = value => typeof value === "string" && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(value)
export const maxRequest = 4 * 1024 * 1024
export const maxImage = 2500000
export const maxText = 32000
const forbidden = /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\ud800-\udfff]/u
const displayControls = /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]/g

export function visible(value, limit = 16000) {
  if (typeof value !== "string") return ""
  const plain = stripVTControlCharacters(value.slice(0, limit + 1)).replace(displayControls, "�")
  const rendered = value.length > limit ? plain.slice(0, limit) + "\n…" : plain
  return rendered.replace(/[\ud800-\udfff]/gu, "�")
}

export function input(request) {
  const text = request.text
  if (typeof text !== "string" || forbidden.test(text) || Buffer.byteLength(text) > maxText) return
  if (request.photo == null) return text.trim() ? text : undefined
  const data = request.photo
  if (typeof data !== "string" || data.length > 4 * Math.ceil(maxImage / 3) ||
      data.length % 4 || !/^[a-zA-Z0-9+/]+={0,2}$/.test(data)) return
  const bytes = Buffer.from(data, "base64")
  if (bytes.length > maxImage || bytes.length < 10 || !bytes.subarray(0, 3).equals(Buffer.from([255,216,255])) ||
      bytes.at(-2) !== 255 || bytes.at(-1) !== 217 || bytes.toString("base64") !== data) return
  const parts = text.trim() ? [{type:"text", text}] : []
  return [...parts, {type:"image", data, mimeType:"image/jpeg"}]
}

export function approvals(ctx) {
  return (ctx.getPendingToolApprovals?.() ?? [])
    .filter(item => item.sessionId === ctx.sessionManager.getSessionId() && !item.signal?.aborted)
    .slice(0, 4).map(item => {
      const full = item.prompt?.full
      const text = visible(full, 14000)
      const command = visible(item.prompt?.shellCommand, 14000)
      const safe = typeof full === "string" && text.trim() &&
        text === full.replace(/\x1b\[[\d;]*m/g, "") && !text.includes("\r") &&
        (!item.prompt?.shellCommand || (item.prompt.shellCommand === command && !command.includes("\r")))
      return {
        id:item.approvalId, name:visible(item.toolName, 100), text, command,
        answerable:Boolean(safe && item.answerable === true && !item.safetyChecks),
      }
    })
}

// One JSON document per line. A command may cross many SSH packets.
export function lines(socket, consume) {
  let buffer = ""
  socket.setEncoding("utf8")
  socket.on("data", chunk => {
    buffer += chunk
    let end
    while ((end = buffer.indexOf("\n")) >= 0) {
      if (end > maxRequest) return socket.destroy()
      const raw = buffer.slice(0, end)
      if (Buffer.byteLength(raw) > maxRequest) return socket.destroy()
      buffer = buffer.slice(end + 1)
      try {
        const request = JSON.parse(raw)
        if (!request || typeof request !== "object" || Array.isArray(request)) return socket.destroy()
        consume(request)
      } catch { return socket.destroy() }
    }
    if (buffer.length > maxRequest) socket.destroy()
  })
}

export function send(socket, packet) {
  if (socket.destroyed || !socket.writable) return
  const line = JSON.stringify(packet) + "\n"
  if (Buffer.byteLength(line) > 1024 * 1024 || socket.writableLength > 2 * 1024 * 1024) {
    socket.destroy()
    return
  }
  socket.write(line)
}
