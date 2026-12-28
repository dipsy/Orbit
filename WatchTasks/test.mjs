import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtempSync, rmSync} from 'node:fs'
import {randomUUID} from 'node:crypto'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {setTimeout as delay} from 'node:timers/promises'
import {dispatch} from './receive.mjs'
import {listenForTasks} from './orbit-watch.mjs'

test('OMP messages are session-specific, text only, current and at most once', async t => {
  const root=mkdtempSync(join(process.platform === 'darwin' ? '/private/tmp' : tmpdir(),'ow-test-'))
  const workspace=randomUUID()
  let idle=true, active='a'
  const received=[]
  const stop=listenForTasks({sendUserMessage(text){received.push(text)}},
    {cwd:'/private/tmp/project',sessionManager:{getSessionId:()=>active},isIdle:()=>idle,hasPendingMessages:()=>false},
    workspace,root)
  t.after(()=>{stop();rmSync(root,{recursive:true,force:true})})
  await delay(30)
  const ask=(req)=>dispatch(req,root)
  const {sessions}=await ask({op:'list'})
  assert.equal(sessions.length,1)
  assert.equal(sessions[0].workspace,workspace)
  const send={op:'send',workspace,session:sessions[0].session,issued:Math.floor(Date.now()/1000),
    ticket:randomUUID(),text:'Проверь таблицу «Пример» и резюме; $(date)'}
  assert.equal((await ask({...send,session:'../elsewhere'})).status,'invalid')
  assert.equal((await ask({...send,workspace:randomUUID()})).status,'gone')
  assert.equal((await ask({...send,session:randomUUID()})).status,'gone')
  for(const text of ['!echo',' /reload','$cmd','@file',' ','bad\nline','\u001b[31m','a'.repeat(3001)])
    assert.equal((await ask({...send,text})).status,'invalid')
  assert.equal((await ask({...send,issued:0})).status,'invalid')
  idle=false
  assert.equal((await ask(send)).status,'busy')
  idle=true
  assert.equal((await ask(send)).status,'accepted')
  assert.equal((await ask(send)).status,'duplicate')
  active='b'
  assert.equal((await ask({...send,ticket:randomUUID()})).status,'gone')
  assert.deepEqual(received,[send.text])
})
