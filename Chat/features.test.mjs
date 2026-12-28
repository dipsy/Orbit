import {test} from "node:test"
import assert from "node:assert/strict"
import {execFileSync} from "node:child_process"
import {randomUUID} from "node:crypto"
import {join} from "node:path"
import {tmpdir} from "node:os"
import {mkdirSync,mkdtempSync,writeFileSync,readFileSync,rmSync,symlinkSync,statSync} from "node:fs"
import {setTimeout as delay} from "node:timers/promises"
import {files,page,projectDiff} from "./project.mjs"
import {answerText,reviewDetails} from "./reviews.mjs"
import {ChatSession} from "./session.mjs"
import {Activity} from "./status.mjs"

function folder(t) {
  const root = mkdtempSync(join(tmpdir(),"orbit-check-"))
  t.after(()=>rmSync(root,{recursive:true,force:true}))
  return root
}

function git(root, ...args) {
  return execFileSync("/usr/bin/git",["-c","user.name=Orbit","-c","user.email=orbit@localhost",
    "-c","core.hooksPath=/dev/null",...args],{cwd:root,encoding:"utf8",env:{
      HOME:root,PATH:"/usr/bin:/bin",GIT_CONFIG_GLOBAL:"/dev/null",GIT_CONFIG_NOSYSTEM:"1",
    }})
}

test("project browsing filters links, ignored files, sensitive names, and never opens a sibling", async t=>{
  const root = folder(t)
  const app = join(root,"p")
  mkdirSync(app)
  git(root,"init","-q")
  writeFileSync(join(root,"outside"),"outside")
  writeFileSync(join(app,".gitignore"),"*.ignored\n")
  for (const name of ["Пример.swift","user data.txt","seed.key",".env",".env.dev","id_ed25519","draft.ignored"])
    writeFileSync(join(app,name),"content")
  symlinkSync("../outside",join(app,"ref"))
  const result = await files(app,{value:""})
  assert.deepEqual(result.entries.map(e=>e.id),[".gitignore","user data.txt","Пример.swift"])
  assert.equal((await files(app,{value:"пример"})).entries.length,1)
  const changes = await projectDiff(app,{command:"changes"})
  assert.ok(!changes.entries.some(e=>e.title==="outside" || e.title.startsWith(".env")))
  await assert.rejects(projectDiff(app,{command:"diff",target:"u:../outside"}),/stale/)
  await assert.rejects(projectDiff(app,{command:"diff",target:"u:ref"}),/file/)
  await assert.rejects(projectDiff(app,{command:"diff",target:"u:.env"}),/stale/)
})

test("Git diff separates index, worktree and new files without executing names or modifying Git",async t=>{
  const root=folder(t)
  git(root,"init","-q")
  const testName="data $(touch bad) '✓.swift"
  const file=join(root,testName)
  writeFileSync(file,"old\n")
  git(root,"add","--",testName)
  git(root,"commit","-qm","test")
  writeFileSync(file,"staged\n")
  git(root,"add","--",testName)
  writeFileSync(file,"current\n")
  writeFileSync(join(root,"new.txt"),"value\n")
  writeFileSync(join(root,"binary.dat"),Buffer.from([1,2,0]))
  const before=git(root,"status","--porcelain")
  const rows=await projectDiff(root,{command:"changes"})
  assert.equal(rows.entries.filter(x=>x.title===testName).length,2)
  assert.match((await projectDiff(root,{target:"i:"+testName})).text,/-old\n\+staged/)
  assert.match((await projectDiff(root,{target:"w:"+testName})).text,/-staged\n\+current/)
  assert.match((await projectDiff(root,{target:"u:new.txt"})).text,/\+value/)
  await assert.rejects(projectDiff(root,{target:"u:binary.dat"}),/binary/)
  assert.equal(git(root,"status","--porcelain"),before)
})

test("paging is bounded and stable",()=>{
  const items=Array.from({length:140},(_,i)=>({id:String(i),title:"Issue "+i}))
  assert.equal(page(items,{}).entries.length,60)
  assert.equal(page(items,{offset:60}).entries[0].id,"60")
  assert.equal(page(items,{offset:120}).more,false)
  assert.equal(page(items,{value:"issue 130"}).total,1)
  assert.throws(()=>page(items,{offset:-1}),/invalid/)
})

test("only the current plan can be accepted and a disk edit requires host review",async t=>{
  const dir=folder(t)
  mkdirSync(join(dir,"local"))
  const planPath=join(dir,"local","new-plan.md")
  const text="# Plan\nReview a sample."
  writeFileSync(planPath,text)
  const received=[]
  const plan={planFilePath:"local://new-plan.md",sessionId:"d",reviewId:"p",title:"Review",
    planContent:text,options:[{id:"execute",label:"Run"},{id:"keep",disabled:true,label:"Not now"}]}
  const ctx={sessionManager:{getSessionId:()=>"d",getArtifactsDir:()=>dir},
    getPendingPlanReview:()=>plan,resolvePlanReview:(...args)=>{received.push(args);return true}}
  const owner={ctx,current:()=>true}
  const query={command:"review",target:"p"}
  const snapshot=await reviewDetails(owner,query)
  const confirm={command:"decidePlan",target:"p",choice:"execute",token:snapshot.token}
  await assert.rejects(reviewDetails(owner,{...confirm,token:"ignored"}),/stale/)
  await assert.rejects(reviewDetails(owner,{...confirm,choice:"keep"}),/stale/)
  await assert.rejects(reviewDetails(owner,{...confirm,role:"invalid"}),/invalid/)
  writeFileSync(planPath,"Different")
  await assert.rejects(reviewDetails(owner,confirm),/stale/)
  assert.equal(received.length,0)
  writeFileSync(planPath,text)
  await reviewDetails(owner,confirm)
  assert.equal(received.length,1)
  await assert.rejects(reviewDetails(owner,confirm),/stale/)
})

test("multiple choice and typed answers validate against the displayed question",()=>{
  const form={fields:[{id:"0",kind:"many",title:"Colors",required:true,other:true,
    options:[{id:"0",title:"Blue"},{id:"1",title:"Pink"},{id:"2",title:"Hidden",disabled:true}]}]}
  const good=[{id:"0",text:"Green",options:["0","1"]}]
  assert.match(answerText(form,good),/Blue\n• Pink\n• Green/)
  for (const answer of [{options:[]},{options:["2"]},{options:["0","0"]},{text:"\x00bad"}]) {
    assert.throws(()=>answerText(form,[{id:"0",text:"",options:[],...answer}]),/invalid/)
  }
  form.fields[0].kind="single"
  assert.throws(()=>answerText(form,good),/invalid/)
})

test("activity is private, stable for duplicate updates and has no prompts",t=>{
  const dir=folder(t)
  const id=randomUUID()
  const session=randomUUID()
  const activity=new Activity(dir,id)
  const started=activity.change(session,"running")
  assert.deepEqual(activity.change(session,"running"),started)
  assert.notEqual(activity.change(session,"waiting").id,started.id)
  const end=activity.change(session,"finished")
  const path=join(dir,id+".status")
  assert.equal(statSync(path).mode & 0o077,0)
  assert.deepEqual(JSON.parse(readFileSync(path,"utf8")),end)
  assert.deepEqual(Object.keys(end).sort(),["id","job","phase","session","time"])
  activity.change("unexpected user data","idle")
  assert.ok(!readFileSync(path,"utf8").includes("unexpected user data"))
})

test("control commands reject stale requests, busy mutations, unknown models and repeated actions",async t=>{
  const model={id:"fixture",provider:"local",name:"Test",headers:{Authorization:"never-forward"}}
  const names=[]
  let idle=true
  const frames=[]
  const socket={writable:true,writableLength:0,write:line=>frames.push(JSON.parse(line))}
  const session=new ChatSession({setSessionName:name=>names.push(name)},new Set([socket]),randomUUID())
  session.reset({isIdle:()=>idle,sessionManager:{getSessionId:()=>"x",getBranch:()=>[]},
    models:{list:()=>[model]}, model})
  t.after(()=>session.dispose())
  async function request(command, options={}) {
    const req={op:"control",issued:Math.floor(Date.now()/1000),ticket:randomUUID(),epoch:session.epoch,command,...options}
    const count=frames.length
    session.request(socket,req)
    await delay(3)
    return frames.slice(count).find(f=>f.ticket===req.ticket)
  }
  assert.equal((await request("models")).payload.entries.length,1)
  assert.ok(!JSON.stringify(frames).includes("never-forward"))
  assert.equal((await request("model",{target:"other"})).code,"stale")
  assert.equal((await request("exec",{value:"sh"})).code,"invalid")
  idle=false
  assert.equal((await request("rename",{value:"Testing"})).code,"busy")
  idle=true
  const ticket=randomUUID()
  assert.equal((await request("rename",{value:"Testing",ticket})).code,"ok")
  assert.equal((await request("rename",{value:"Retry",ticket})).code,"duplicate")
  assert.deepEqual(names,["Testing"])
})
