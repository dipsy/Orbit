import { test } from "node:test"
import assert from "node:assert/strict"
import { randomUUID } from "node:crypto"
import { EventEmitter, once } from "node:events"
import { createConnection, createServer } from "node:net"
import { spawn } from "node:child_process"
import { fileURLToPath } from "node:url"
import { chmodSync, lstatSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { tmpdir } from "node:os"
import { setTimeout as delay } from "node:timers/promises"
import { approvals, input, isID, lines, maxImage, maxRequest, send, visible } from "./protocol.mjs"
import { ChatSession } from "./session.mjs"
import { Transcript } from "./transcript.mjs"
import { hostChat } from "./extension.mjs"

const message = (role,content,extra) => ({type:"message", message:{role,content,...extra}})
const text = value => ({type:"text",text:value})
const context = (history=[]) => ({
  sessionManager: {getBranch:()=>history, getSessionId:()=>"dialog"},
  isIdle:()=>true, model:{id:"test-model"},
})

class Sink extends EventEmitter {
  frames = []
  writable = true
  writableLength = 0
  setEncoding(encoding) { assert.equal(encoding, "utf8") }
  write(line) { this.frames.push(JSON.parse(line)) }
  destroy() { this.destroyed = true }
}
function fixture(changes = {}, api={}) {
  const ctx = {...context(),...changes}
  const socket = new Sink()
  const session = new ChatSession(api, new Set([socket]), randomUUID())
  session.reset(ctx)
  function request(op, extras={}) {
    const packet = {epoch:session.epoch.toUpperCase(), op, ticket:randomUUID().toUpperCase(),
      issued:Math.floor(Date.now()/1000), ...extras}
    session.request(socket,packet)
    return packet
  }
  return {session, socket, request, ctx, last:()=>socket.frames.at(-1)}
}

test("only valid, bounded user input reaches the OMP API", () => {
  const id = randomUUID().toUpperCase()
  assert.ok(isID(id))
  for (const value of ["", "../"+id, id+"\n",id+"'", [id], {}, 1]) assert.ok(!isID(value))
  for (const bad of [1, [], "", "   ", "\0", "\u001b[3m", "\ud800", "я".repeat(16001)]) {
    assert.equal(input({text:bad}), undefined)
  }
  const question = "/test\n'$(foo)' \u{1F970}"
  assert.equal(input({text:question}),question)
  assert.equal(input({text:"я".repeat(16000)}).length,16000)
  const photo = Buffer.from([255,216,255,0,1,2,3,4,5,255,217]).toString("base64")
  assert.deepEqual(input({text:"",photo}),[{type:"image",mimeType:"image/jpeg",data:photo}])
  for (const data of ["", "A".repeat(128), photo+"=", photo+"\n", Buffer.alloc(maxImage+2).toString("base64")])
    assert.equal(input({text:question, photo:data}), undefined)
  assert.equal(visible("a😀",2), "a�\n…")
})

test("framing handles fragmentation, rejects non-records and limits slow readers", () => {
  const socket = new Sink()
  const seen = []
  lines(socket, req=>seen.push(req))
  socket.emit("data", '{"op":"pi')
  socket.emit("data", 'ng"}\n{"op":"send","text":"ok\\n"}\n')
  assert.deepEqual(seen, [{op:"ping"},{op:"send",text:"ok\n"}])
  for (const line of ["[]\n", "false\n", "{bad\n", " ".repeat(maxRequest+1), "я".repeat(maxRequest/2+1)+"\n"]) {
    const peer = new Sink()
    lines(peer, ()=>assert.fail("invalid frame"))
    peer.emit("data",line)
    assert.ok(peer.destroyed)
  }
  socket.writableLength = 2097153
  send(socket,{ok:true})
  assert.ok(socket.destroyed)
  assert.equal(socket.frames.length,0)
})

test("history excludes synthetic prompts, thinking, image bytes and non-display records", () => {
  const secret = "PRIVATE-MARKER"
  const history = [
    message("system",secret), message("user",secret,{synthetic:true}),
    message("assistant",[{type:"toolCall",id:"no",name:secret}],{display:false}),
    message("user",[text("🛰️"),{type:"image",data:secret}]),
    message("assistant",[{type:"thinking",thinking:secret},text("Ответ"),
      {type:"toolCall",id:"one",name:"edit",arguments:{path:"a.swift", extra:secret}}]),
    message("toolResult",[text("\x1b[32mDone\x1b[0m")],{toolCallId:"one",details:{diff:"+new", secret}}),
  ]
  const {items, more} = new Transcript(context(history),()=>{}).page()
  assert.equal(more,false)
  assert.equal(items.length,3)
  assert.equal(items[0].images,1)
  assert.equal(items[2].body,"Done")
  assert.equal(items[2].phase,"done")
  assert.equal(items[2].diff,"+new")
  assert.equal(items[2].input,"a.swift")
  assert.ok(!JSON.stringify(items).includes(secret))
})

test("paging reads long histories in order without gaps, including invisible entries", () => {
  const history = Array.from({length:920},(_,i)=>message(i%2?"assistant":"user",String(i)))
  history.splice(700,0,...Array(120).fill(message("system","omit")))
  const transcript = new Transcript(context(history),()=>{})
  let {items,more} = transcript.page()
  while (more) {
    const previous = transcript.page(items[0].id)
    assert.ok(previous.items.length && previous.items.length<=40)
    items.unshift(...previous.items)
    more = previous.more
  }
  assert.equal(new Set(items.map(row=>row.id)).size,920)
  assert.deepEqual(items.map(x=>+x.body),Array.from({length:920},(_,i)=>i))
  assert.deepEqual(transcript.page("unknown"),{items:[],more:false})
})

test("streaming updates and tool results replace a single row, pending updates cannot overwrite final text", async () => {
  const output = []
  const t = new Transcript(context(), row=>output.push(row))
  t.message({type:"message_start",message:{role:"assistant",content:[]}})
  t.message({type:"message_update",message:{role:"assistant",content:"Par"}})
  t.flush()
  t.message({type:"message_update",message:{role:"assistant",content:"Part"}})
  t.message({type:"message_end",message:{role:"assistant",content:[text("Partial"),{type:"toolCall",id:"abc",name:"read"}]}})
  t.tool({toolName:"read",toolCallId:"abc",args:{path:"test"}},"start")
  t.tool({toolName:"read",toolCallId:"abc",partialResult:{content:"stale"}},"update")
  t.tool({toolName:"read",toolCallId:"abc",result:{content:"complete"}},"end")
  t.message({type:"message_end",message:{role:"toolResult",toolCallId:"abc",content:"complete"}})
  await delay(100)
  assert.equal(output[0].id,output[1].id)
  assert.equal(output[1].live,false)
  assert.equal(output.at(-1).body,"complete")
  assert.deepEqual(t.page().items.map(row=>row.body),["Partial","complete"])
  t.dispose()
})

test("tickets bind a send to one session, one instance and one time window", async t => {
  const delivered = []
  const {session, request, ctx, last} = fixture({}, {sendUserMessage:(...args)=>delivered.push(args)})
  t.after(()=>session.dispose())
  const first = request("send",{text:"Hello!"})
  await delay(1)
  assert.equal(last().code,"accepted")
  request("send",{...first,ticket:first.ticket.toLowerCase()})
  assert.equal(last().code,"duplicate")
  request("send",{text:"expired",issued:1})
  assert.equal(last().code,"expired")
  request("send",{text:"wrong instance",epoch:randomUUID()})
  assert.equal(last().code,"changed")
  ctx.sessionManager.getSessionId = () => "another"
  request("send",{text:"wrong session"})
  assert.equal(last().code,"changed")
  session.reset(ctx)
  request("send",first)
  assert.equal(last().code,"changed")
  assert.deepEqual(delivered,[["Hello!",undefined]])
})

test("pending sends prevent overlaps and cannot acknowledge a new epoch", async t => {
  let resolve
  const {session, ctx, socket, request, last} = fixture({}, {sendUserMessage:()=>new Promise(r=>{resolve=r})})
  t.after(()=>session.dispose())
  const item = request("send",{text:"Testing"})
  request("send",{text:"Conflicting"})
  assert.equal(last().code,"busy")
  session.event({type:"message_start", message:{role:"user",content:"From another input"}})
  assert.ok(!socket.frames.some(p=>p.ticket===item.ticket))
  session.reset(ctx)
  resolve()
  await delay(1)
  assert.ok(!socket.frames.some(p=>p.ticket===item.ticket))
})

test("only explicit follow-ups queue; questions, plans and stale cancellation are guarded", async t => {
  const queued = []
  let stopped = 0
  const {session, request, ctx, last} = fixture({isIdle:()=>false,abort:()=>stopped++},
    {sendUserMessage:(...args)=>queued.push(args)})
  t.after(()=>session.dispose())
  request("send",{text:"Now"})
  assert.equal(last().code,"busy")
  request("send",{text:"Next",queue:true})
  await delay(1)
  assert.equal(last().code,"queued")
  assert.deepEqual(queued,[["Next",{deliverAs:"followUp"}]])
  session.event({type:"tool_execution_start",toolName:"ask",toolCallId:"prompt"})
  request("send",{text:"Answer",queue:true})
  assert.equal(last().code,"waiting")
  session.event({type:"tool_execution_end",toolName:"ask",toolCallId:"prompt"})
  ctx.getPendingPlanReview = ()=>({})
  request("send",{text:"Approve?",queue:true})
  assert.equal(last().code,"waiting")
  const saved = session.state().run
  session.event({type:"agent_end"})
  session.event({type:"agent_start"})
  request("stop",{run:saved})
  assert.equal(last().code,"stale")
  request("stop",{run:session.state().run.toUpperCase()})
  assert.equal(last().code,"stopping")
  assert.equal(stopped,1)
})

test("approval choices are one-shot, active, complete and restricted to the hosting dialog", t => {
  const decisions = []
  const approval = {approvalId:"1",sessionId:"dialog",answerable:true,toolName:"write",prompt:{full:"Write file?"}}
  const pending = [
    approval,
    {...approval,approvalId:"2",sessionId:"other"},
    {...approval,approvalId:"3",answerable:false},
    {...approval,approvalId:"4",safetyChecks:true},
    {...approval,approvalId:"5",signal:{aborted:true}},
    {...approval,approvalId:"6",prompt:{full:"x".repeat(14001)}},
  ]
  const {session, request, ctx, last} = fixture({
    getPendingToolApprovals:()=>pending,
    resolveToolApproval:(id, choice)=>{decisions.push([id,choice]); pending.shift(); return true},
  })
  t.after(()=>session.dispose())
  assert.deepEqual(approvals(ctx).map(x=>[x.id,x.answerable]),[["1",true],["3",false],["4",false],["6",false]])
  for (const id of ["2","3","4","5","6","7"]) {
    request("approve",{approval:id,choice:"once"})
    assert.equal(last().code,"stale")
  }
  request("approve",{approval:"1",choice:"session"})
  assert.equal(last().code,"stale")
  request("approve",{approval:"1",choice:"deny"})
  assert.equal(last().code,"resolved")
  request("approve",{approval:"1",choice:"once"})
  assert.equal(last().code,"stale")
  assert.deepEqual(decisions,[["1","deny"]])
  for (const full of ["x\u202etest", "\x1b[2Krun", "x\rtest", " ", "x\u0000test"]) {
    ctx.getPendingToolApprovals=()=>[{...approval,prompt:{full}}]
    assert.equal(approvals(ctx)[0].answerable,false)
  }
})

test("the socket is private, rejects unsafe paths and speaks real NDJSON", {timeout:4000}, async t => {
  const root = mkdtempSync(join(process.platform === "darwin" ? "/private/tmp" : tmpdir(),"ochat-"))
  t.after(()=>rmSync(root,{recursive:true,force:true}))
  const id = randomUUID()
  const path = join(root,id+".sock")
  chmodSync(root,0o755)
  assert.throws(()=>hostChat({},id,root), /Unsafe/)
  chmodSync(root,0o700)
  assert.throws(()=>hostChat({},"not-a-workspace",root), /Invalid/)
  const other = randomUUID()
  writeFileSync(join(root,other+".sock"),"occupied")
  assert.throws(()=>hostChat({},other,root), /Unexpected/)
  const server = hostChat({},id,root)
  server.session.reset(context())
  try {
    await delay(10)
    const socket = createConnection(path)
    try {
      const [initial] = await once(socket,"data")
      assert.equal(lstatSync(path).mode & 0o777,0o600)
      const hello = JSON.parse(initial)
      assert.equal(hello.workspace,id)
      socket.write('{"op":"ping",')
      socket.write('"epoch":"'+hello.epoch.toUpperCase()+'"}\n')
      const [reply] = await once(socket,"data")
      assert.equal(JSON.parse(reply).type,"state")
      socket.write("bad\n")
      await once(socket,"close")
    } finally { socket.destroy() }
  } finally { server.close() }
})

test("relay waits for a private socket and never connects to a permissive one", {timeout:8000}, async t=>{
  const home = mkdtempSync(join(process.platform==="darwin"?"/private/tmp":tmpdir(),"oc-"))
  t.after(()=>rmSync(home,{recursive:true,force:true}))
  const directory = join(home,".orbit-chat")
  mkdirSync(directory,{mode:0o700})
  const id = randomUUID()
  const path = join(directory,id+".sock")
  let count = 0
  const server = createServer(socket=>{ count++; socket.end("ok") })
  server.listen(path)
  await once(server,"listening")
  t.after(()=>server.close())
  const relay = () => {
    const child = spawn(process.execPath,[fileURLToPath(new URL("./connect.mjs",import.meta.url)),id],
      {env:{HOME:home},stdio:["pipe","pipe","pipe"]})
    t.after(()=>{ if (child.exitCode===null) child.kill() })
    return child
  }
  chmodSync(path,0o644)
  const [refused] = await once(relay(),"close")
  assert.equal(refused,77)
  assert.equal(count,0)
  const waiting = relay()
  const closed = once(waiting,"close")
  await delay(390)
  assert.equal(count,0)
  assert.equal(waiting.exitCode,null)
  chmodSync(path,0o600)
  const [exit] = await closed
  assert.equal(exit,0)
  assert.equal(count,1)
})
