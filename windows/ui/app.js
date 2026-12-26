'use strict'
const $ = id => document.getElementById(id)
const preview = $('preview')
const picker = $('picker')
const wait = $('wait')
const notice = text => { $('notice').textContent = text }
const time = t => Math.floor(t/60).toString().padStart(2,'0') + ':' + (t%60).toFixed(2).padStart(5,'0')
const media = (id,type) => 'media/'+id+'/'+type
let state, project, selected=0, index=0, position=0, duration=0, busy=false, timer
const clips = () => project.clips || []
const shots = () => project.variations?.[selected-1]
const clip = id => clips().find(m => m.id===id)

async function request(data) {
 const response=await fetch('api',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data)})
 if (!response.ok) throw Error('ReelSync is busy or disconnected.')
 return response.json()
}
async function action(op,extra={}) {
 if(busy) return
 busy=true
 clearTimeout(timer)
 const silent=op==='position'
 if(!silent){
  preview.pause()
  $('progress').textContent='Working…'
  wait.showModal()
 }
 const poll = silent ? null : setInterval(async()=>{
  try {
   const {status}=await request({op:'status'})
   if(status) $('progress').textContent=status
  } catch { clearInterval(poll) }
 },500)
 let result
 try {
  result=await request({op,selected,position,...extra})
  if(!silent && !result.cancelled && !result.error && op!=='suggest'){
   state=result
   project=state.project
   selected=project.selected
   position=project.position
   render()
   if(op==='save'||op==='portable') notice('Project saved.')
   if(op==='export'||op==='exportAll') notice('Export complete.')
   if(op==='replace') picker.close()
  }
 } catch(error){result={error:error.message}}
 finally{
  clearInterval(poll)
  if(!silent) wait.close()
  busy=false
 }
 if(result.error){
  if(result.error.startsWith('Repeat: ')){
   if(confirm(result.error.slice(8))) return action(op,{...extra,override:true})
  }else if(silent) notice(result.error)
  else alert(result.error)
 }
 return result
}
function options(){
 const result={}
 for(const key of Object.keys(project.options)){
  const field=$(key)
  result[key]=field.type==='checkbox'?field.checked:key==='aspect'?field.value:Number(field.value)
 }
 return result
}
function remember(){
 clearTimeout(timer)
 timer=setTimeout(()=>{if(!busy && project.reference.id)action('position')},700)
}
function card(m,i){
 const el=document.createElement('div')
 el.className='card'
 const image=document.createElement('img')
 image.loading='lazy'
 image.src=media(m.id,'thumb')
 image.alt=''
 const info=document.createElement('div')
 const name=document.createElement('b')
 name.textContent=m.name
 name.title=m.name
 const length=document.createElement('small')
 length.textContent=time(m.duration)
 info.append(name,length)
 el.append(image,info)
 if(i!==undefined){
  const remove=document.createElement('button')
  remove.textContent='×'
  remove.title='Remove clip'
  remove.disabled=project.variations?.some(v=>v.some(s=>s.source===m.id))
  remove.onclick=()=>action('remove',{index:i})
  el.append(remove)
 }
 return el
}
function render(){
 const ref=project.reference
 const ready=!!ref.id
 duration=ready?project.cuts.at(-1)/project.fps:0
 $('reference').replaceChildren()
 if(ready) $('reference').append(card(ref))
 $('count').textContent=clips().length
 $('clips').replaceChildren(...clips().map(card))
 for(const [key,value] of Object.entries(project.options)){
  if($(key).type==='checkbox') $(key).checked=value
  else $(key).value=value
 }
 for(const button of document.querySelectorAll('[data-op]')){
  const op=button.dataset.op
  button.disabled=op==='undo'||op==='redo'?!state[op]:op.startsWith('export')?!selected:
   op==='generate'?!clips().length:!ready&&!['open','portableOpen','reference'].includes(op)
 }
 $('generate').textContent=state.outputs?.length?'Regenerate':'Generate'
 $('info').textContent=ready?time(duration)+' · '+(project.cuts.length-1)+' shots · '+project.fps.toFixed(2)+' fps':''
 $('details').textContent=ready?(state.bpm?Math.round(state.bpm)+' BPM · '+state.beats.length+' beats':''):''
 $('welcome').hidden=ready
 preview.hidden=!ready
 $('tabs').replaceChildren()
 if(!ready){
  for(const id of ['cut','uncut','lock','replace']) $(id).disabled=true
  notice('Choose a reference or open a saved project.')
  return
 }
 for(let i=0;i<= (state.outputs?.length||0);i++){
  const b=document.createElement('button')
  b.textContent=i?'Variation '+i:'Reference'
  b.classList.toggle('active',i===selected)
  b.onclick=()=>{
   selected=i
   render()
   remember()
  }
  $('tabs').append(b)
 }
 const url=media(selected?state.outputs[selected-1]:ref.id,'video')
 if(preview.getAttribute('src')!==url){
  preview.src=url
  preview.onloadedmetadata=()=>{preview.currentTime=position}
 }else if(preview.readyState) preview.currentTime=position
 $('shots').replaceChildren()
 for(let i=0;i<project.cuts.length-1;i++){
  const s=shots()?.[i]
  const b=document.createElement('button')
  b.style.flex=(project.cuts[i+1]-project.cuts[i])+' 1 0'
  const title=document.createElement('span')
  title.textContent=(i+1)+(s?.locked?' · Locked':'')
  b.append(title)
  if(s){
   b.style.backgroundImage='url('+media(s.source,'thumb')+')'
   b.title=clip(s.source).name+' · '+time(s.start)
  }
  b.onclick=()=>seek(project.cuts[i]/project.fps)
  b.ondblclick=()=>{if(s) replace()}
  $('shots').append(b)
 }
 draw()
 update()
 notice(selected?'Select a shot to replace or lock its clip.':clips().length?'Adjust the cuts or generate your edits.':'Add source clips to start editing.')
}
function draw(){
 if(!duration)return
 const canvas=$('wave')
 const width=canvas.width=canvas.clientWidth
 const ctx=canvas.getContext('2d')
 ctx.fillStyle='#69bcaa'
 const wave=state.wave||[]
 for(let x=0;x<width;x++){
  const a=Math.floor(x*wave.length/width)
  const b=Math.ceil((x+1)*wave.length/width)
  const level=Math.max(.03,...wave.slice(a,b))*22
  ctx.fillRect(x,27-level,1,2*level)
 }
 ctx.fillStyle='#eeb165'
 for(const beat of state.beats||[]) ctx.fillRect(beat/duration*width,0,1,54)
 ctx.fillStyle='#d8e7ed99'
 for(const cut of project.cuts) ctx.fillRect(cut/project.fps/duration*width,0,1,54)
}
function update(){
 if(!duration)return
 const frame=Math.round(position*project.fps)
 index=Math.max(0,project.cuts.findLastIndex(x=>x<=frame))
 index=Math.min(index,project.cuts.length-2)
 $('clock').textContent=time(position)
 $('cursor').style.left=100*position/duration+'%'
 const s=shots()?.[index]
 $('lock').disabled=$('replace').disabled=!s
 $('lock').textContent=s?.locked?'Unlock':'Lock'
 $('cut').disabled=project.cuts.includes(frame)||frame>=project.cuts.at(-1)
 $('uncut').disabled=index===0
 for(const [i,el] of [...$('shots').children].entries())el.classList.toggle('current',i===index)
 $('details').textContent=(state.bpm?Math.round(state.bpm)+' BPM · '+state.beats.length+' beats\n':'')+
  'Shot '+(index+1)+' · '+time((project.cuts[index+1]-project.cuts[index])/project.fps)+
  (s?'\n'+clip(s.source).name+'\nStart '+time(s.start)+' · '+s.speed.toFixed(2)+'×':'')
}
function seek(t){
 position=t
 if(preview.readyState) preview.currentTime=t
 update()
 remember()
}
preview.ontimeupdate=()=>{
 if(!busy&&preview.readyState&&duration){
  position=Math.min(duration,preview.currentTime)
  update()
  remember()
 }
}
preview.onerror=()=>notice('Preview unavailable. Check the video and FFmpeg installation.')
$('wave').onclick=e=>seek(e.offsetX/$('wave').clientWidth*duration)
window.onresize=draw
function changeCut(add){
 if(state.outputs?.length&&!confirm('Changing the cuts clears the generated edits. You can undo this change. Continue?'))return
 const cuts=project.cuts.slice()
 if(add)cuts.push(Math.round(position*project.fps))
 else cuts.splice(index,1)
 action('cuts',{cuts:cuts.sort((a,b)=>a-b)})
}
$('cut').onclick=()=>changeCut(true)
$('uncut').onclick=()=>changeCut(false)
$('lock').onclick=()=>action('lock',{index})
async function replace(){
 preview.pause()
 $('shotTitle').textContent='Replace shot '+(index+1)
 $('source').replaceChildren(...clips().map(m=>new Option(m.name+' · '+time(m.duration),m.id)))
 $('source').value=shots()[index].source
 $('all').checked=false
 picker.showModal()
 await suggest()
}
async function suggest(){
 const source=$('source').value
 $('apply').disabled=true
 const result=await action('suggest',{source,index,all:$('all').checked})
 if(!result?.shot)return
 const shot=result.shot
 const sample=$('sample')
 sample.src=media(source,'video')
 sample.playbackRate=Math.max(.0625,shot.speed)
 $('start').max=Math.max(0,clip(source).duration-shot.duration*shot.speed)
 $('start').value=shot.start
 $('speed').textContent=shot.speed<1?'This clip is shorter than the shot. Use '+shot.speed.toFixed(2)+'× slow motion.':'Automatic start selected. Drag to adjust.'
 sample.onloadedmetadata=adjust
 adjust()
 $('apply').disabled=false
}
function adjust(){
 const start=Number($('start').value)
 $('startTime').textContent=time(start)
 if($('sample').readyState)$('sample').currentTime=start
}
$('start').oninput=adjust
$('source').onchange=$('all').onchange=suggest
$('replace').onclick=replace
$('close').onclick=()=>picker.close()
picker.onclose=()=>{$('sample').pause();$('sample').removeAttribute('src');$('sample').load()}
$('apply').onclick=()=>action('replace',{index,source:$('source').value,start:Number($('start').value),all:$('all').checked})
$('cancel').onclick=()=>request({op:'cancel'})
wait.oncancel=e=>{e.preventDefault();$('cancel').click()}
for(const b of document.querySelectorAll('[data-op]')){
 b.onclick=()=>{
  const op=b.dataset.op
  if(project.reference.id&&['open','portableOpen','reference'].includes(op)&&!confirm('Replace the current project? Save anything you want to keep first.'))return
  if(op==='generate'){
   const settings=options()
   if(settings.variations<(project.variations?.length||0)&&!confirm('Remove the extra variations and their locks?'))return
   action(op,{options:settings})
  }else action(op)
 }
}
document.onkeydown=e=>{
 if(!e.ctrlKey||busy||picker.open)return
 const op=({s:'save',z:e.shiftKey?'redo':'undo',y:'redo'})[e.key.toLowerCase()]
 if(op){e.preventDefault();document.querySelector('[data-op="'+op+'"]').click()}
}
action('init').then(result=>{
 if(result?.recovery)action(confirm('Restore unsaved edits from your last session?')?'restore':'discard')
})
