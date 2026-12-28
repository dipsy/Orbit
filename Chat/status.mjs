import { randomUUID } from "node:crypto"
import { chmodSync, lstatSync, renameSync, unlinkSync, writeFileSync } from "node:fs"
import { lstat, readFile, readdir } from "node:fs/promises"
import { join } from "node:path"
import { isID } from "./protocol.mjs"

// This is the only on-disk state the chat extension creates besides its private socket.
// Never store message content, hostnames, paths, notifications or model details here.
export class Activity {
  constructor(directory,workspace) {
    this.directory = directory
    this.workspace = workspace
  }
  change(session,phase) {
    if (!isID(session)) session = undefined
    if (this.last?.phase===phase && this.last?.session===session) return this.last
    this.last = {job:this.workspace, id:randomUUID(), phase, time:Date.now()/1000, session}
    if (!this.directory) return this.last
    const file = join(this.directory,this.workspace+".status")
    const temporary = file+"."+this.last.id
    try {
      const parent = lstatSync(this.directory)
      if (!parent.isDirectory() || parent.uid!==process.getuid() || parent.mode & 0o077) return this.last
      writeFileSync(temporary,JSON.stringify(this.last)+"\n",{flag:"wx",mode:0o600})
      chmodSync(temporary,0o600)
      renameSync(temporary,file)
    } catch { try { unlinkSync(temporary) } catch {} }
    return this.last
  }
}

export async function attachedSessions(directory) {
  const attached = new Map()
  if (!directory) return attached
  for (const name of await readdir(directory)) {
    if (!name.endsWith(".sock") || !isID(name.slice(0,-5))) continue
    const id = name.slice(0,-5)
    const status = join(directory,id+".status")
    try {
      const socket = await lstat(join(directory,name))
      const info = await lstat(status)
      if (!socket.isSocket() || !info.isFile() || info.size>512 ||
          [socket,info].some(s=>s.uid!==process.getuid() || s.mode & 0o077)) continue
      const record = JSON.parse(await readFile(status,"utf8"))
      if (record.job===id && isID(record.session)) attached.set(record.session,id)
    } catch {}
  }
  return attached
}
