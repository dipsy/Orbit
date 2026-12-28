// Fixed SSH command. No shell, tmux, environment-selected targets or TCP listener.
import { lstatSync, readdirSync } from 'node:fs'
import { createConnection } from 'node:net'
import { homedir } from 'node:os'
import { join } from 'node:path'

const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/
function contact(directory, session, request) {
  return new Promise(resolve => {
    const path = join(directory, session + '.sock')
    try {
      const file = lstatSync(path)
      if (!file.isSocket() || file.uid !== process.getuid() || (file.mode & 0o077)) return resolve()
    } catch { return resolve() }
    const client = createConnection(path)
    const finish = result => { client.destroy(); resolve(result) }
    const timer = setTimeout(() => finish({status:'unknown'}), 1600)
    client.once('close', () => clearTimeout(timer))
    client.once('error', () => finish({status:'unknown'}))
    client.on('connect', () => client.write(JSON.stringify(request) + '\n'))
    let response = ''
    client.setEncoding('utf8')
    client.on('data', s => {
      response += s
      if (response.length > 4096) return finish()
      if (response.includes('\n')) {
        try { finish(JSON.parse(response)) } catch { finish() }
      }
    })
    client.on('end', () => finish())
  })
}

export async function dispatch(request, directory = join(homedir(), '.orbit-watch')) {
  let root
  try { root = lstatSync(directory) } catch { return {status:'empty'} }
  if (!root.isDirectory() || root.uid !== process.getuid() || (root.mode & 0o077)) return {status:'error'}
  if (request.op === 'list') {
    const ids = readdirSync(directory).filter(s => s.endsWith('.sock')).map(s => s.slice(0,-5)).filter(s => uuid.test(s))
    const sessions = []
    for (let n = 0; n < ids.length && sessions.length < 40; n += 16) {
      const replies = await Promise.all(ids.slice(n,n+16).map(id => contact(directory, id, {op:'list'})))
      for (const v of replies) {
        if (v?.status === 'ok' && uuid.test(v.workspace) && uuid.test(v.session) && typeof v.folder === 'string')
          sessions.push({session:v.session, workspace:v.workspace, folder:v.folder.slice(0,64)})
      }
    }
    return {status:'ok', sessions}
  }
  if (request.op !== 'send' || typeof request.session !== 'string' || !uuid.test(request.session) ||
      typeof request.workspace !== 'string' || !uuid.test(request.workspace)) return {status:'invalid'}
  const response = await contact(directory, request.session, request)
  return {status:response?.status ?? 'gone'}
}

async function main() {
  const fail = () => process.exit(1)
  const deadline = setTimeout(fail, 4500)
  let line = ''
  process.stdin.setEncoding('utf8')
  for await (const chunk of process.stdin) {
    line += chunk
    if (line.length > 8192) fail()
    if (line.includes('\n')) break
  }
  const result = await dispatch(JSON.parse(line))
  process.stdout.write(JSON.stringify(result) + '\n', () => {clearTimeout(deadline);process.exit(0)})
}
if (import.meta.main) {
  if (process.env.SSH_ORIGINAL_COMMAND !== 'orbit-watch-v1') process.exit(1)
  main().catch(() => process.exit(1))
}
