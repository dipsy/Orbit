import { randomUUID } from "node:crypto"
import { lstat, readFile } from "node:fs/promises"
import { basename, isAbsolute, join } from "node:path"
import { visible } from "./protocol.mjs"

const supported = ["text","date","number","email","textarea","url","search","tel"]
const inputText = s => typeof s==="string" && s.length<=4000 && visible(s,4000)===s && !s.includes("\r")

// Use OMP's own parser. No HTML, scripts, remote images or active controls go to the phone.
export async function parseAsk(args) {
  const html = typeof args==="string" ? args : args?.html
  if (typeof html!=="string" || Buffer.byteLength(html)>90000) return
  const {parseHtmlForm,spansText} = await import("@oh-my-pi/pi-coding-agent/tools/html-form/parse")
  const {fieldQuestions,formContext} = await import("@oh-my-pi/pi-coding-agent/tools/html-form/data")
  const form = parseHtmlForm(html)
  if (form.cards.length || !form.fields.length || form.fields.length>16 ||
      form.sections.some(s=>s.blocks.some(b=>["image","svg","mermaid"].includes(b.kind)))) return
  const questions = fieldQuestions(form)
  const parts = formContext(form)
  const fields = []
  const names = new Set()
  for (const field of form.fields) {
    if (!field.name || names.has(field.name)) return
    names.add(field.name)
    const title = questions.get(field) || field.name
    if (!inputText(title) || title.length>600) return
    const projected = {id:String(fields.length),title,required:field.required===true}
    if (field.kind==="choice") {
      if (!field.options.length || field.options.length>60) return
      const options = []
      for (const [i,option] of field.options.entries()) {
        const label = spansText(option.label) || option.value
        if (!inputText(label) || !label.trim() || label.length>1100) return
        options.push({id:String(i),title:label,selected:option.checked===true,disabled:option.disabled===true})
      }
      fields.push({...projected,kind:field.multi?"many":"single",options,other:field.other===true})
    } else if (field.kind==="text" && supported.includes(field.type)) {
      fields.push({...projected,kind:"text",initial:visible(field.value,2000),placeholder:visible(field.placeholder,250)})
    } else return
  }
  const result = {fields, text:visible(parts.join("\n\n"),16000)}
  if (Buffer.byteLength(JSON.stringify(result))<=64000) return result
}

export function answerText(form, answers) {
  if (!Array.isArray(answers) || answers.length!==form.fields.length) throw Error("invalid")
  const lines = []
  for (const field of form.fields) {
    const answer = answers.find(a=>a?.id===field.id)
    if (!answer || !inputText(answer.text) || !Array.isArray(answer.options)) throw Error("invalid")
    const options = answer.options
    if (options.length>60 || new Set(options).size!==options.length) throw Error("invalid")
    const values = options.map(id=>{
      const option = field.options?.find(item=>item.id===id && !item.disabled)
      if (!option) throw Error("invalid")
      return option.title
    })
    const typed = answer.text.trim()
    if (typed) {
      if (field.kind!=="text" && !field.other) throw Error("invalid")
      values.push(typed)
    }
    if ((field.required && !values.length) || (field.kind!=="many" && values.length>1)) throw Error("invalid")
    if (values.length) lines.push(field.title+"\n"+values.map(v=>"• "+v).join("\n"))
  }
  const result = "Мои ответы на вопросы OMP\n\n"+lines.join("\n\n")
  if (!lines.length || Buffer.byteLength(result)>32000) throw Error("invalid")
  return result
}

export function planSnapshot(ctx) {
  const plan = ctx.getPendingPlanReview?.()
  if (!plan || plan.sessionId!==ctx.sessionManager.getSessionId() || !plan.reviewId) return
  return plan
}

async function saveOption(ctx,plan,option) {
  // OMP's remote Save uses a preset filename without asking about overwrites.
  try {
    const {planSaveFileName} = await import("@oh-my-pi/pi-coding-agent/plan-mode/plan-autosave")
    const name = planSaveFileName(plan.title)
    const cwd = ctx.sessionManager.getCwd()
    if (!isAbsolute(cwd) || basename(name)!==name || !name.endsWith(".md")) throw Error("file")
    try { await lstat(join(cwd,name)) }
    catch (error) {
      if (error.code !== "ENOENT") throw error
      return {...option,title:visible(name,200)}
    }
    return {...option,title:visible(name,200)+" уже существует",disabled:true}
  } catch { return {...option,title:"Проверьте путь в терминале",disabled:true} }
}

export async function reviewDetails(owner, req) {
  const ctx = owner.ctx
  const plan = planSnapshot(ctx)
  if (!plan || plan.reviewId!==req.target) throw Error("stale")
  const full = plan.planContent ?? ""
  let path = plan.planFilePath
  // Only compare a session-local plan with its own file. Never follow model-provided links.
  let changed = true
  const artifacts = ctx.sessionManager.getArtifactsDir?.()
  if (artifacts && isAbsolute(artifacts) && typeof path==="string" && path.startsWith("local://")) {
    const file = path.slice(8)
    if (file===basename(file) && file.endsWith("plan.md")) {
      path = join(artifacts,"local",file)
      try {
        const stat = await lstat(path)
        changed = !stat.isFile() || stat.size>384000 || (await readFile(path,"utf8")).trim()!==full.trim()
      } catch {}
    }
  }
  const text = visible(full,90000)
  const truncated = text!==full || !text.trim()
  const options = (plan.options??[]).filter(o=>["execute","compact","keep","save","refine"].includes(o.id))
    .map(o=>({id:o.id,title:visible(o.label,400),disabled:o.disabled===true}))
  const save = options.findIndex(o=>o.id==="save")
  if (save>=0 && (req.command==="review" || req.choice==="save")) options[save] = await saveOption(ctx,plan,options[save])
  const tiers = (plan.tiers??[]).slice(0,12).map(t=>({id:t.role,title:visible(t.model,128),detail:visible(t.role,64)}))
  if (req.command==="review") {
    if (ctx!==owner.ctx || !owner.current() || JSON.stringify(planSnapshot(ctx))!==JSON.stringify(plan)) throw Error("stale")
    owner.reviewed = {id:randomUUID(),snapshot:JSON.stringify(plan)}
    return {title:visible(plan.title,200),text,entries:options,tiers,truncated,changed,token:owner.reviewed.id}
  }
  if (owner.ctx!==ctx || !owner.current() || !owner.reviewed || req.token!==owner.reviewed.id ||
      JSON.stringify(planSnapshot(ctx))!==owner.reviewed?.snapshot || JSON.stringify(plan)!==owner.reviewed.snapshot)
    throw Error("stale")
  const choice = options.find(o=>o.id===req.choice && !o.disabled)
  if (!choice || (changed || truncated) && req.choice!=="refine") throw Error("stale")
  const input = {}
  if (choice.id==="refine") {
    if (!inputText(req.value) || !req.value.trim()) throw Error("invalid")
    input.feedback = req.value.trim()
  } else if (req.role) {
    if (!tiers.some(t=>t.id===req.role) || choice.id==="save") throw Error("invalid")
    input.role = req.role
  }
  if (!ctx.resolvePlanReview(plan.reviewId,choice.id,input)) throw Error("stale")
  if (choice.id!=="save") owner.reviewed = undefined
  return {}
}
