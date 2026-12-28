// Runs a real OMP terminal with a disposable HOME and loopback-only model fixture.
import assert from "node:assert/strict"
import { execFileSync, spawn } from "node:child_process"
import { randomUUID } from "node:crypto"
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync, rmSync } from "node:fs"
import { createServer } from "node:http"
import { fileURLToPath } from "node:url"
import { join } from "node:path"
import { createInterface } from "node:readline"
import { setTimeout as delay } from "node:timers/promises"

const root = mkdtempSync("/private/tmp/oc-")
const workspace = randomUUID()
const env = {HOME:root, PATH:process.env.PATH, TMUX_TMPDIR:root, TERM:"xterm-256color",
  LANG:"en_US.UTF-8", OMP_SKIP_SETUP:"1", OMP_TEST_KEY:"local-only", OMP_DAEMON_IDLE_GRACE_MS:"220"}
const project = join(root,"project")
mkdirSync(project)
const opts = {cwd:project, env, encoding:"utf8", stdio:["ignore","pipe","pipe"], timeout:8000}
const tmux = (...args) => execFileSync("/opt/homebrew/bin/tmux", ["-u","-L","orbit-omp","-f","/dev/null", ...args], opts)
const sockets = new Set()
const name = "orbit-" + workspace
let called = 0
let receivedPhoto = false
const controls = process.argv.includes("--controls")
const documents = process.argv.includes("--documents")
const batch = randomUUID()
const file = {bytes:0,name:"Отчёт за май.csv",path:"~/.orbit-chat/attachments/"+batch+"/1-Отчёт_за_май.csv"}
const marker = randomUUID()
let sawFile = false
let readFile = false
let answered = false
const server = createServer(async (req,res) => {
  if (!req.url.endsWith("/chat/completions")) { res.writeHead(404); res.end(); return }
  let data = ""
  for await (const chunk of req) data += chunk
  const request = JSON.parse(data)
  assert.ok(["fixture","alternate"].includes(request.model))
  called++
  receivedPhoto ||= request.messages.some(m=>m.role==="user" && Array.isArray(m.content) &&
    m.content.some(p=>p.type==="image_url" && p.image_url.url.startsWith("data:image/")))
  res.writeHead(200,{"Content-Type":"text/event-stream","Cache-Control":"no-store"})
  const chunk = (delta,finish_reason=null) => res.write("data: " + JSON.stringify({
    id:"local",object:"chat.completion.chunk",created:1,model:"fixture",
    choices:[{index:0,delta,finish_reason}],
  }) + "\n\n")
  if (documents && called===1) {
    const user = JSON.stringify(request.messages.filter(m=>m.role==="user"))
    sawFile = user.includes(file.path) && !user.includes(marker)
    chunk({role:"assistant",tool_calls:[{index:0,id:"read_file",type:"function",
      function:{name:"read",arguments:JSON.stringify({path:file.path})}}]})
    chunk({},"tool_calls")
    res.end("data: [DONE]\n\n")
    return
  }
  if (documents && called>1) readFile ||= request.messages.some(m=>m.role==="tool" && JSON.stringify(m).includes(marker))
  if (controls && called===1) {
    const html = '<form><p>Выбери тему</p><label><input name="theme" type="radio" checked value="light">Светлая</label>' +
      '<label><input name="theme" type="radio" value="dark">Тёмная</label><label>Комментарий<textarea name="note"></textarea></label></form>'
    chunk({role:"assistant",tool_calls:[{index:0,id:"ask-theme",type:"function",function:{name:"ask",arguments:JSON.stringify({html})}}]})
    chunk({},"tool_calls")
    res.end("data: [DONE]\n\n")
    return
  }
  if (controls && called>=2) {
    answered ||= request.messages.some(m=>m.role==="user" && JSON.stringify(m).includes("Тёмная") && JSON.stringify(m).includes("Оставь тени"))
  }
  if (!controls && !documents && (called === 2 || called === 4)) {
    const path = called === 2 ? "result.txt" : "denied.txt"
    chunk({role:"assistant",tool_calls:[{index:0,id:"write_sample"+called,type:"function",
      function:{name:"write",arguments:JSON.stringify({path,content:"local test"})}}]})
    chunk({},"tool_calls")
    res.end("data: [DONE]\n\n")
    return
  }
  chunk({role:"assistant",content:"Проверяю"})
  await delay(called === 7 || called === 8 ? 1250 : 300)
  chunk({content:" сессию."})
  chunk({},"stop")
  res.end("data: [DONE]\n\n")
})

function client() {
  const relay = spawn(process.execPath,[join(root,".local/lib/orbit-chat/connect.mjs"),workspace],
    {cwd:root,env,stdio:"pipe"})
  sockets.add(relay)
  const frames = []
  let error = ""
  relay.stderr.on("data", b => {error += b})
  createInterface({input:relay.stdout}).on("line", line => {
    const event = JSON.parse(line)
    frames.push(event)
    if (process.env.ORBIT_VERBOSE) console.log(line.slice(0, 680))
  })
  async function wait(condition) {
    for (let n=0; n<300; n++) {
      const item = frames.find(condition)
      if (item) return item
      if (relay.exitCode !== null) break
      await delay(60)
    }
    throw Error("Missing " + condition + " (relay exit " + relay.exitCode + "): " + error.slice(-500))
  }
  return {wait,frames,write:data=>relay.stdin.write(JSON.stringify(data)+"\n"),end:()=>relay.stdin.end()}
}

try {
  const install = () => execFileSync("/bin/sh",[fileURLToPath(new URL("./install.sh",import.meta.url))],opts)
  const upgrade = process.argv.includes("--upgrade")
  if (upgrade) mkdirSync(join(root,".omp/agent/extensions"),{recursive:true})
  else install()
  await new Promise(resolve => server.listen(0,"127.0.0.1",resolve))
  const provider = {baseUrl:"http://127.0.0.1:" + server.address().port + "/v1",
    api:"openai-completions",apiKey:"OMP_TEST_KEY",models:[{id:"fixture",name:"Local",reasoning:false,
      input:["text","image"],contextWindow:32000,maxTokens:4096}]}
  if (controls) {
    provider.models.push({...provider.models[0],id:"alternate",name:"Alternate",reasoning:true})
    execFileSync("/usr/bin/git",["init","-q"],opts)
  }
  writeFileSync(join(root,".omp/agent/config.yml"),"composer:\n  predictions: false\n")

  writeFileSync(join(root,".omp/agent/models.yml"),JSON.stringify({providers:{"orbit-local":provider}}))
  function launch(...flags) {
    tmux("new-session","-d","-c",project,"-s",name,"-x","112","-y","42","omp","--cwd",project,...flags,"--no-title",
         "--no-skills","--no-lsp","--no-context-files","--no-rules","--approval-mode","always-ask","--model","orbit-local/fixture")
  }
  launch(...(controls?[]:["--no-session"]))
  if (upgrade) {
    await delay(2500)
    assert.ok(!existsSync(join(root,".orbit-chat",workspace+".sock")))
    install()
    tmux("send-keys","-t",name,"-l","/reload")
    tmux("send-keys","-t",name,"Enter")
  }
  const active = client()
  const hello = await active.wait(e=>e.type==="ready")
  assert.equal(hello.workspace,workspace)
  if (documents) {
    const data = Buffer.from("Проверка,Номер\nOrbit,"+marker+"\n")
    file.bytes = data.length
    mkdirSync(join(root,".orbit-chat/attachments",batch),{recursive:true,mode:0o700})
    writeFileSync(join(root,file.path.slice(2)),data,{flag:"wx",mode:0o600})
    const text = "Прочти таблицу\n\nВложения Orbit на Mac (пути для чтения в поле path)\n"+JSON.stringify([file])
    active.write({op:"send",epoch:hello.epoch,ticket:randomUUID(),issued:Math.floor(Date.now()/1000),text})
    await active.wait(e=>e.code==="accepted")
    const first = await active.wait(e=>e.approvals?.length || e.item?.kind==="assistant" && !e.item.live)
    if (first.approvals?.length) {
      const approval = first.approvals[0]
      assert.ok(approval.answerable)
      active.write({op:"approve",epoch:hello.epoch,ticket:randomUUID(),issued:Math.floor(Date.now()/1000),
        approval:approval.id,choice:"once"})
    }
    await active.wait(e=>e.item?.body==="Проверяю сессию." && !e.item.live)
    assert.ok(sawFile,"Expected paths only before OMP reads the file")
    assert.ok(readFile,"The local fixture did not receive the contents through OMP's read tool")
    active.end()
    const resumed = client()
    const history = await resumed.wait(e=>e.type==="ready")
    assert.ok(history.items.some(item=>item.kind==="user" && item.body===text))
    console.log("Document paths reached OMP, the read tool retrieved the CSV and history retained the attachment.")
  } else if (controls) {
    const {exercise} = await import("./live-controls.mjs")
    await exercise({active,hello,project,root,answered:()=>answered})
    active.end()
    const previous = hello.panel.session
    const fresh = randomUUID()
    tmux("kill-session","-t","="+name)
    await delay(450)
    launch("--session-id",fresh)
    const blank = client()
    const begin = await blank.wait(e=>e.type==="ready")
    assert.equal(begin.panel.session,fresh)
    assert.equal(begin.items.length,0)
    blank.write({epoch:begin.epoch,ticket:randomUUID(),issued:Math.floor(Date.now()/1000),op:"control",command:"sessions"})
    const history = await blank.wait(e=>e.type==="result")
    assert.ok(history.payload.entries.some(x=>x.id===previous && !x.selected && !x.workspace))
    blank.end()
    tmux("kill-session","-t","="+name)
    await delay(450)
    launch("--resume",previous)
    const continued = client()
    const reopened = await continued.wait(e=>e.type==="ready")
    assert.equal(reopened.panel.session,previous)
    assert.ok(reopened.items.some(x=>x.body?.includes("Тёмная")))
    console.log("Fresh session, project history lookup and resume by exact id verified.")
  } else {
    const message = {epoch:hello.epoch.toUpperCase(),op:"send",ticket:randomUUID().toUpperCase(),text:"Привет, Orbit!",
      issued:Math.floor(Date.now()/1000)}
    active.write(message)
    const reply = await active.wait(e=>e.type==="ack")
    assert.equal(reply.code,"accepted")
    await active.wait(e=>e.item?.body==="Проверяю сессию." && !e.item.live)
    assert.ok(active.frames.some(e=>e.item?.live && e.item.body==="Проверяю"))
    active.write({...message,ticket:message.ticket.toLowerCase()})
    await active.wait(e=>e.code==="duplicate")
    active.end()
    const resumed = client()
    const history = await resumed.wait(e=>e.type==="ready")
    assert.equal(history.epoch,hello.epoch)
    assert.deepEqual(history.items.map(x=>x.body),["Привет, Orbit!","Проверяю сессию."])
    assert.equal(called,1)
    resumed.write({...message,ticket:randomUUID(),text:"Запиши result.txt"})
    const approval = (await resumed.wait(e=>e.approvals?.length)).approvals[0]
    assert.equal(approval.answerable, true)
    resumed.write({op:"approve",epoch:history.epoch,ticket:randomUUID(),issued:Math.floor(Date.now()/1000),approval:approval.id,choice:"once"})
    await resumed.wait(e=>e.code==="resolved")
    await resumed.wait(e=>e.item?.kind==="tool" && e.item.phase==="done")
    await resumed.wait(e=>e.type==="state" && !e.running)
    assert.equal(readFileSync(join(project,"result.txt"),"utf8").trim(),"local test")
    const next = (op,fields) => resumed.write({op,epoch:history.epoch.toUpperCase(),ticket:randomUUID().toUpperCase(),
      issued:Math.floor(Date.now()/1000),...fields})
    resumed.frames.length = 0
    next("approve",{approval:approval.id,choice:"once"})
    await resumed.wait(e=>e.code==="stale")
    next("send",{text:"Запиши denied.txt"})
    const denied = (await resumed.wait(e=>e.approvals?.length)).approvals[0]
    assert.notEqual(denied.id,approval.id)
    next("approve",{approval:denied.id,choice:"deny"})
    await resumed.wait(e=>e.code==="resolved")
    await resumed.wait(e=>e.type==="state" && !e.running)
    assert.ok(!existsSync(join(project,"denied.txt")))
    resumed.frames.length = 0
    const photo = readFileSync(new URL("../Orbit/Assets.xcassets/Iris.imageset/Cover.jpg",import.meta.url)).toString("base64")
    next("send",{text:"Что на фото?", photo})
    await resumed.wait(e=>e.code==="accepted")
    await resumed.wait(e=>e.item?.kind==="user" && e.item.images===1)
    await resumed.wait(e=>e.type==="state" && !e.running)
    assert.equal(receivedPhoto,true)
    assert.ok(!JSON.stringify(resumed.frames).includes(photo.slice(0,60)))
    resumed.frames.length = 0
    next("send",{text:"Начни следующий ответ"})
    const busy = await resumed.wait(e=>e.type==="state" && e.running && e.run)
    next("stop",{run:randomUUID()})
    await resumed.wait(e=>e.code==="stale")
    next("stop",{run:busy.run.toUpperCase()})
    await resumed.wait(e=>e.code==="stopping")
    await resumed.wait(e=>e.type==="state" && !e.running)
    resumed.frames.length = 0
    next("send",{text:"Проверяю очередь"})
    await resumed.wait(e=>e.item?.kind==="assistant" && e.item.live)
    next("send",{text:"Сообщение из очереди",queue:true})
    await resumed.wait(e=>e.code==="queued")
    await resumed.wait(e=>e.item?.kind==="user" && e.item.body==="Сообщение из очереди")
    await resumed.wait(e=>e.item?.kind==="assistant" && !e.item.live && e.item.body==="Проверяю сессию." &&
      resumed.frames.filter(x=>x.item?.kind==="assistant" && !x.item.live).length >= 2)
    await delay(180)
    resumed.end()
    // Only the isolated test server under TMUX_TMPDIR can receive these keystrokes.
    tmux("send-keys","-t",name,"-l","/reload")
    tmux("send-keys","-t",name,"Enter")
    await delay(1800)
    const reloaded = client()
    const latest = await reloaded.wait(e=>e.type==="ready")
    assert.notEqual(latest.epoch,history.epoch)
    assert.ok(latest.items.some(row=>row.body==="Сообщение из очереди"))
    console.log("Real OMP: streamed, reconnected, rejected duplicate, approved once, denied a write, sent a photo, stopped, queued and reloaded with history.")
  }
} catch(error) {
  if (process.env.ORBIT_VERBOSE) {
    try { console.error(tmux("capture-pane","-p","-t",name).trim().slice(-1500)) } catch {}
  }
  throw error
} finally {
  for (const relay of sockets) relay.kill()
  try { tmux("kill-session","-t","="+name) } catch {}
  server.closeAllConnections()
  server.close()
  // Give the disposable TUI and its session-lease daemon time to flush state.
  await delay(950)
  rmSync(root,{recursive:true,force:true,maxRetries:6,retryDelay:180})
}
