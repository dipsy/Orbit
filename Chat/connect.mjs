import { lstatSync } from "node:fs"
import { createConnection } from "node:net"
import { homedir } from "node:os"
import { join } from "node:path"
import { isID } from "./protocol.mjs"

const id = process.argv[2]
if (!isID(id)) process.exit(64)
const directory = join(homedir(), ".orbit-chat")
const file = join(directory, id.toLowerCase() + ".sock")
const deadline = Date.now() + 7500
let permissionChecks = 0
let connected = false
let done = false
let socket

function quit(code) {
  if (done) return
  done = true
  socket?.destroy()
  process.stdin.unpipe()
  process.stdin.pause()
  process.exitCode = code
}

function retry() {
  if (done) return
  if (Date.now() >= deadline) return quit(78)
  setTimeout(connect, 250)
}

function connect() {
  if (done) return
  try {
    const dir = lstatSync(directory)
    const endpoint = lstatSync(file)
    if (!dir.isDirectory() || dir.uid !== process.getuid() || dir.mode & 0o077 ||
        !endpoint.isSocket() || endpoint.uid !== process.getuid()) return quit(77)
    // bind() exposes the socket briefly before the listen callback applies mode 0600.
    if (endpoint.mode & 0o077) return ++permissionChecks <= 4 ? retry() : quit(77)
  } catch { return retry() }
  socket = createConnection(file)
  socket.once("connect", () => {
    connected = true
    process.stdin.pipe(socket)
    socket.pipe(process.stdout, {end:false})
  })
  socket.once("error", () => { if (connected) quit(1) })
  socket.once("close", () => connected ? quit(0) : retry())
}

process.stdin.once("end", () => quit(0))
process.stdout.on("error", () => quit(1))
process.stdin.on("error", () => quit(1))
connect()
