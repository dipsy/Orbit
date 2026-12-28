import { execFile } from "node:child_process"
import { constants } from "node:fs"
import { lstat, open, realpath, readdir } from "node:fs/promises"
import { homedir } from "node:os"
import { isAbsolute, join, relative, sep } from "node:path"
import { promisify } from "node:util"
import { visible } from "./protocol.mjs"

const execute = promisify(execFile)
const maxSize = 1024 * 1024
const flags = ["--no-pager","--no-optional-locks","--literal-pathspecs","-c","core.fsmonitor=false",
  "-c","core.hooksPath=/dev/null","-c","core.untrackedCache=false","-c","color.ui=false"]
const excluded = /(^|\/)(?:\.git|\.ssh|\.gnupg|\.aws|\.env(?:\..*)?|\.netrc|\.npmrc|\.pypirc|\.docker|\.kube|\.codex|\.omp|\.orbit-chat|\.orbit-watch|id_(?:rsa|ecdsa|ed25519)|credentials?(?:\.\w+)?|secrets?(?:\.\w+)?|[^/]+\.(?:pem|key|pfx|p12|mobileprovision))($|\/)/i
const heavy = new Set([".build","node_modules",".swiftpm","DerivedData","vendor","Pods",".venv","__pycache__",".cache"])

function safePath(path) {
  return typeof path === "string" && path && path.length < 1024 && !isAbsolute(path)
    && !path.split("/").some(p=>!p || p==="." || p==="..") && !excluded.test(path)
    && !/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069\ufffd]/u.test(path)
}

async function git(cwd, args) {
  try {
    const result = await execute("/usr/bin/git", [...flags,...args], {
      cwd, encoding:"utf8", timeout:5000, maxBuffer:6*maxSize,
      env:{HOME:homedir(), PATH:"/usr/bin:/bin", LC_ALL:"C", GIT_TERMINAL_PROMPT:"0",
           GIT_CONFIG_NOSYSTEM:"1", GIT_CONFIG_GLOBAL:"/dev/null", GIT_NO_LAZY_FETCH:"1", GIT_ALLOW_PROTOCOL:""},
    })
    return result.stdout
  } catch (error) {
    if (error.code === "ERR_CHILD_PROCESS_STDIO_MAXBUFFER") throw Error("large")
    throw Error("git")
  }
}

async function base(cwd) {
  const root = await realpath(cwd)
  if (!isAbsolute(root) || root === sep) throw Error("folder")
  return root
}

async function permitted(root,path) {
  if (!safePath(path)) return false
  const file = join(root,path)
  try { return (await realpath(file)) === file && (await lstat(file)).isFile() }
  catch { return false }
}

async function walk(root) {
  const out = [], dirs = [""]
  let truncated = false
  // Bound work even when the user starts OMP in a large, unversioned directory.
  for (let n=0; n<160 && dirs.length; n++) {
    const parent = dirs.shift()
    try {
      const directory = join(root,parent)
      if (await realpath(directory) !== directory) continue
      const entries = await readdir(directory,{withFileTypes:true})
      for (const entry of entries) {
        if (entry.name.startsWith(".") || heavy.has(entry.name)) continue
        const path = join(parent,entry.name)
        if (!safePath(path)) continue
        if (entry.isDirectory()) dirs.push(path)
        else if (entry.isFile()) out.push(path)
        if (out.length >= 5000) return {names:out, truncated:true}
      }
    } catch {}
  }
  truncated = dirs.length>0
  return {names:out,truncated}
}

export function page(items, req) {
  if (req.value != null && (typeof req.value!=="string" || req.value.length>200)) throw Error("invalid")
  const query = req.value?.trim().toLowerCase() ?? ""
  const filtered = query ? items.filter(e=>[e.title,e.detail,e.id].some(part=>part?.toLowerCase().includes(query))) : items
  const offset = req.offset ?? 0
  if (!Number.isSafeInteger(offset) || offset<0 || offset>1000000) throw Error("invalid")
  return {entries:filtered.slice(offset,offset+60), total:filtered.length, more:offset+60<filtered.length}
}

export async function files(cwd, request) {
  const root = await base(cwd)
  let data
  try {
    const names = (await git(root,["ls-files","-z","--cached","--others","--exclude-standard","--","."])).split("\0")
    data = {names:[...new Set(names.filter(safePath))]}
  } catch(error) {
    if (error.message === "large") throw error
    if (root === await realpath(homedir())) throw Error("folder")
    data = await walk(root)
  }
  const candidates = data.names.filter(p=>!p.split("/").some(name=>heavy.has(name))).sort()
  const result = page(candidates.map(name=>({id:name,title:name})),request)
  const valid = await Promise.all(result.entries.map(e=>permitted(root,e.id)))
  result.entries = result.entries.filter((_,i)=>valid[i])
  result.truncated = data.truncated
  return result
}

async function changes(root) {
  const output = await git(root,["status","--porcelain=v1","--no-renames","-z","--untracked-files=all","--ignore-submodules=all","--","."])
  const gitRoot = (await git(root,["rev-parse","--show-toplevel"])).trimEnd()
  const result = []
  for (const record of output.split("\0")) {
    if (record.length<4 || record[2]!==" ") continue
    const path = relative(root,join(gitRoot,record.slice(3)))
    if (!safePath(path)) continue
    const [index,work] = record
    if (index==="?" && work==="?") result.push({id:"u:"+path,title:path,side:"u",detail:"?"})
    else {
      if (work!==" ") result.push({id:"w:"+path,title:path,side:"w",detail:work})
      if (index!==" ") result.push({id:"i:"+path,title:path,side:"i",detail:index})
    }
  }
  return result
}

export async function projectDiff(cwd, req) {
  const root = await base(cwd)
  const list = await changes(root)
  if (req.command==="changes") return page(list,req)
  const selected = list.find(item=>item.id===req.target)
  if (!selected) throw Error("stale")
  const {side,title} = selected
  let raw
  if (side==="u") {
    if (!await permitted(root,title)) throw Error("file")
    const handle = await open(join(root,title),constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK)
    try {
      const stat = await handle.stat()
      if (!stat.isFile() || stat.size>maxSize) throw Error("large")
      const buffer = Buffer.alloc(stat.size)
      const {bytesRead} = await handle.read(buffer,0,buffer.length,0)
      if (buffer.includes(0)) throw Error("binary")
      let data
      try { data = new TextDecoder("utf-8",{fatal:true}).decode(buffer.subarray(0,bytesRead)) }
      catch { throw Error("binary") }
      raw = "--- /dev/null\n+++ "+title+"\n"+data.split("\n").map(line=>"+"+line).join("\n")
    } finally { await handle.close() }
  } else {
    raw = await git(root,["diff","--no-color","--no-textconv","--no-ext-diff","--no-renames","--ignore-submodules=all",
      ...(side==="i"?["--cached"]:[]),"--",title])
  }
  return {text:visible(raw,84000),truncated:raw.length>84000}
}
