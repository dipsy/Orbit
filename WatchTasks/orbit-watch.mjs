// OMP extension. Only the top-level process of an Orbit workspace may receive tasks.
import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { chmodSync, lstatSync, mkdirSync } from 'node:fs'
import { createServer } from 'node:net'
import { homedir } from 'node:os'
import { basename, join } from 'node:path'

function workspace() {
  const pane = process.env.TMUX_PANE
  if (!process.env.TMUX?.split(',')[0].endsWith('/orbit-omp') || !/^%[0-9]+$/.test(pane ?? '')) return
  try {
    const result = execFileSync('/opt/homebrew/bin/tmux', [
      '-L', 'orbit-omp', 'display-message', '-p', '-t', pane, '#{session_name} #{pane_pid}',
    ], { encoding: 'utf8', timeout: 1000, stdio: ['ignore', 'pipe', 'ignore'] })
    const [name, pid] = result.trim().split(' ')
    if (Number(pid) === process.pid && /^orbit-[0-9a-f-]{36}$/.test(name)) return name.slice(6)
  } catch {}
}

export function listenForTasks(api, ctx, id, directory) {
  mkdirSync(directory, { recursive: true, mode: 0o700 })
  const dir = lstatSync(directory)
  if (!dir.isDirectory() || dir.uid !== process.getuid() || (dir.mode & 0o077)) throw Error('Unsafe directory')
  const session = randomUUID()
  const path = join(directory, session + '.sock')
  const folder = basename(ctx.cwd).slice(0, 64)
  const original = ctx.sessionManager.getSessionId()
  const seen = new Map()
  let closed = false
  const server = createServer(socket => {
    let buffer = ''
    socket.setEncoding('utf8')
    socket.setTimeout(2500, () => socket.destroy())
    socket.on('error', () => {})
    socket.on('data', function consume(chunk) {
      buffer += chunk
      if (buffer.length > 8192) return socket.destroy()
      if (!buffer.includes('\n')) return
      socket.removeListener('data', consume)
      const reply = (status, fields = {}) => socket.end(JSON.stringify({status, ...fields}) + '\n')
      try {
        const request = JSON.parse(buffer)
        if (closed || ctx.sessionManager.getSessionId() !== original) return reply('gone')
        if (request.op === 'list') return reply('ok', {session, workspace: id, folder})
        if (request.op !== 'send' || request.session !== session || request.workspace !== id) return reply('gone')
        const {text, ticket, issued} = request
        if (typeof text !== 'string' || !text.trim() || Buffer.byteLength(text) > 3000 ||
            /[\x00-\x1f\x7f-\x9f]/.test(text) || /^[!/$@]/.test(text.trim()) ||
            typeof ticket !== 'string' || !/^[a-f0-9-]{36}$/i.test(ticket) ||
            !Number.isSafeInteger(issued) || Math.abs(Date.now() / 1000 - issued) > 30) return reply('invalid')
        for (const [key, time] of seen) if (time < Date.now() - 90000) seen.delete(key)
        if (seen.has(ticket)) return reply('duplicate')
        if (seen.size > 30 || !ctx.isIdle() || ctx.hasPendingMessages()) return reply('busy')
        seen.set(ticket, Date.now())
        // The OMP API takes a user message. No keystrokes or shell interpretation.
        api.sendUserMessage(text.trim())
        reply('accepted')
      } catch { reply('error') }
    })
  })
  const close = () => {
    closed = true
    if (server.listening) server.close()
  }
  server.on('error', close)
  server.listen(path, () => {
    if (closed) return server.close()
    try { chmodSync(path, 0o600) } catch { close() }
  })
  server.unref()
  return close
}

export default function orbitWatch(api) {
  const id = workspace()
  if (!id) return
  let stop
  function open(_event, ctx) {
    stop?.()
    if (ctx.mode !== 'tui' || ctx.agent?.kind === 'sub') return
    try { stop = listenForTasks(api, ctx, id, join(homedir(), '.orbit-watch')) }
    catch { ctx.ui.notify('Orbit Watch unavailable', 'warning') }
  }
  api.on('session_start', open)
  api.on('session_switch', open)
  api.on('session_shutdown', () => stop?.())
}
