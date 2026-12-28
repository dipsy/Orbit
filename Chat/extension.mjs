import { execFileSync } from "node:child_process"
import { chmodSync, lstatSync, mkdirSync, unlinkSync } from "node:fs"
import { createServer, createConnection } from "node:net"
import { homedir } from "node:os"
import { join, basename } from "node:path"
import { ChatSession } from "./session.mjs"
import { isID, lines } from "./protocol.mjs"

function activeWorkspace() {
  const pane = process.env.TMUX_PANE
  if (!process.env.TMUX?.split(",")[0].endsWith("/orbit-omp") || !/^%[0-9]+$/.test(pane ?? "")) return
  const options = {encoding:"utf8", timeout:1000, stdio:["ignore", "pipe", "ignore"]}
  try {
    const info = execFileSync("/opt/homebrew/bin/tmux", [
      "-L", "orbit-omp", "display-message", "-p", "-t", pane, "#{session_name} #{pane_pid}",
    ], options)
    const [name, pid] = info.trim().split(" ")
    if (!name.startsWith("orbit-") || !isID(name.slice(6))) return
    if (Number(pid) !== process.pid) {
      if (Number(pid) !== process.ppid) return
      const parent = execFileSync("/bin/ps", ["-p", pid, "-o", "comm="], options)
      if (basename(parent.trim()) !== "tern") return
    }
    return name.slice(6).toLowerCase()
  } catch {}
}

export function hostChat(api, id, directory) {
  if (!isID(id)) throw Error("Invalid Orbit workspace")
  mkdirSync(directory, {recursive:true, mode:0o700})
  const dir = lstatSync(directory)
  if (!dir.isDirectory() || dir.uid !== process.getuid() || (dir.mode & 0o077)) throw Error("Unsafe directory")
  const path = join(directory, id + ".sock")
  if (Buffer.byteLength(path) >= 104) throw Error("Socket path too long")
  const clients = new Set()
  const session = new ChatSession(api, clients, id, directory)
  let closed = false
  const server = createServer(socket => {
    socket.on("error", () => socket.destroy())
    if (closed || clients.size >= 6 || !session.current()) return socket.destroy()
    clients.add(socket)
    socket.once("close", () => clients.delete(socket))
    socket.setTimeout(95000, () => socket.destroy())
    lines(socket, request => session.request(socket, request))
    try { session.ready(socket) } catch { socket.destroy() }
  })

  function close() {
    closed = true
    for (const client of clients) client.destroy()
    clients.clear()
    session.dispose()
    if (server.listening) server.close()
  }

  function listen() {
    if (closed) return
    server.listen(path, () => {
      if (closed) return server.close()
      try { chmodSync(path, 0o600) } catch { close() }
    })
    server.unref()
  }

  // Only replace a dead socket owned by this account.
  server.on("error", close)
  const existing = lstatSync(path, {throwIfNoEntry:false})
  if (existing) {
    if (!existing.isSocket() || existing.uid !== process.getuid()) throw Error("Unexpected socket")
    const probe = createConnection(path)
    probe.once("connect", () => probe.destroy())
    probe.once("error", error => {
      if (closed || !["ECONNREFUSED","ENOENT"].includes(error.code)) return
      try {
        const file = lstatSync(path, {throwIfNoEntry:false})
        if (file && file.ino !== existing.ino) return
        if (file) unlinkSync(path)
        listen()
      } catch { close() }
    })
  } else listen()
  return {session, close}
}

export default function orbitChat(api) {
  const id = activeWorkspace()
  if (!id) return
  let host
  function reset(_event, ctx) {
    if (ctx.mode !== "tui" || ctx.agent?.kind === "sub") return
    try {
      host ??= hostChat(api, id, join(homedir(), ".orbit-chat"))
      host.session.reset(ctx)
    } catch {
      host?.close()
      host = undefined
      ctx.ui.notify("Orbit Chat unavailable", "warning")
    }
  }
  for (const name of ["session_start", "session_switch", "session_branch", "session_tree", "session_clear"])
    api.on(name, reset)
  for (const name of ["agent_start","agent_end","message_start","message_update","message_end",
    "tool_execution_start","tool_execution_update","tool_execution_end","tool_approval_requested",
    "tool_approval_resolved","plan_review_requested","plan_review_resolved","model_select","mode_changed","session_compact"]) {
    api.on(name, (event, ctx) => {
      if (!host || ctx.agent?.kind === "sub") return
      try { host.session.event(event) } catch { host.close(); host = undefined }
    })
  }
  api.on("session_shutdown", (_e, ctx) => {
    if (ctx.agent?.kind === "sub") return
    host?.close()
    host = undefined
  })
}
