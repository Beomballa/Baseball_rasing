function panel(id,cmd){
 const boss=id==='manager'||(id==='train'&&state.mode==='boss')
 let title='',body='',cta=btn('close','확인','btn gold')
 if(cmd==='stats'){
  title=boss?'시즌 기록':'마테오 레예스 · 커리어'
  body=boss?stats([['순위','3위'],['승률','.571'],['경기','14']])+pair('승 · 무 · 패','8승 0무 6패')+pair('팀 타율','.284')+pair('평균자책점','3.67'):stats([['타율','.338'],['홈런',18],['타점',52]])+pair('소속','인천 하버스')+pair('시즌','3년 차')+pair('수비','1루수')
 }else if(cmd==='finance'){
  title='구단 운영'
  body=pair('운영 자금','19억 2,000만 원')+pair('남은 급여 약정','6억 8,000만 원')+pair('가용 예산','12억 4,000만 원')
 }else if(cmd==='tactics'){
  title='오늘의 전술'
  body='<p>서울의 이번 경기에서 쓸 프리셋을 선택하세요.</p>'+tactics.map((list,i)=>btn('tac'+i,`${tacticNames[i]}<b>${list.join(' · ')}</b>`,'infoLine',state.tactic===i)).join('')
  cta=btn('close','돌아가기')
 }else if(cmd==='schedule'){
  title='경기 일정'
  body=pair('6월 18일　부산 원정','5 : 3 승')+pair('6월 24일　인천 홈 경기',state.started?'7회 초':'오늘 18:30')+pair('6월 30일　광주 원정','18:30')
  cta=btn('prepB',visit(),'btn gold')
 }else if(cmd==='squad'){
  title='서울 스타즈 · 선발 명단'
  body=starters.map(p=>btn('local'+p.i,portrait(p.i,46)+p.name+'　#'+p.no+'<b>'+p.pos+'</b>','infoLine')).join('')
  cta=btn('prepB',visit(),'btn gold')
 }else if(cmd==='confirm'){
  title='오늘 편성 확인'
  body=pair('선발 투수','남동혁 #18')+pair('타선','선발 9명 · 지명타자 포함')+pair('이번 경기 전술',tacticNames[state.tactic])+'<p>오늘 선발과 타순을 확정합니다. 준비 화면에서 경기 시작을 눌러 관전 예시로 이동하세요.</p>'
  cta=btn('close','취소')+btn('lock','편성 확정','btn gold')
 }else if(cmd==='you'){
  title='마테오 레예스 · #24'
  body=`<div class="cardTop">${club(0,210)}${face(2,220)}<span class="who">인천 하버스<small>3번 · 1루수</small></span></div>`+pair('타격　컨택 · 파워','90 · 93')+pair('주력 · 수비','76 · 82')
  cta=btn('close','돌아가기')+btn('lookYou','외형 비교','btn gold')
 }else return
 showSheet(id,modalHeader(title)+`<div class="infoBody">${body}</div><div class="act">${cta}</div>`)
}
const names=['look','team','game','home','manager','train','prep']
const initialState={...state},many=(s)=>[...document.querySelectorAll(s)]
function render(){look();team();diamond();personal();bossHome();train();prep()}
function layout(){
 const viewport=document.documentElement.clientWidth
 const single=state.focus||viewport<990,n=single?1:state.tab<3?3:viewport<1360?2:4
 const max=$('size').value,mobile=viewport<=720
 const w=Math.min(mobile?viewport:max==='auto'?430:+max,Math.floor((viewport-(mobile?0:36)-20*(n-1))/n))
 const root=document.documentElement.style,h=w*874/402
 root.setProperty('--scale',w/402);root.setProperty('--width',w+'px');root.setProperty('--height',h+'px');root.setProperty('--total',n*w+(n-1)*20+'px')
 root.setProperty('--hit',Math.max(48,44*402/w)+'px')
 document.body.classList.toggle('focused',single)
 document.body.classList.toggle('narrow',w<370)
 $('switch').textContent=single?'나란히 보기':'한 화면씩'
 $('switch').hidden=viewport<990
 many('article').forEach((a,i)=>a.hidden=single?i!==state.tab:n===2?i<3||Math.floor((i-3)/2)!==Math.floor((state.tab-3)/2):(i<3)!==(state.tab<3))
 many('#steps button').forEach((b,i)=>b.setAttribute('aria-pressed',i===state.tab))
 $('ruler').textContent='402 × 874 pt　·　현재 표시 폭 '+w+' px'
}
function go(i){
 closeAll();state.tab=i;layout()
 try{history.replaceState(null,'','#'+names[i])}catch{}
 $('announcer').textContent=$(names[i]).getAttribute('aria-label')
 const at=many('article')[i]
 many('article').forEach(a=>a.classList.toggle('current',a===at))
 window.scrollTo(0,0)
}
function refresh(id,cmd){
 const focus=document.activeElement?.dataset?.do
 render()
 const section=$(id),target=section.querySelector('[data-do="'+focus+'"]')||section.querySelector('.actionRow .gold')||section.querySelector('.foot .gold')
 if(!target?.disabled)target?.focus({preventScroll:true})
}
function handle(id,cmd){
 const n=Number(cmd.slice(-1))
 if(cmd==='close')return closeAll()
 if(cmd.startsWith('goto'))return go(n)
 if(cmd.startsWith('detail'))return detail(id,+cmd.slice(6))
 if(cmd.startsWith('local'))return localPlayer(id,n)
 if(cmd.startsWith('pitch'))return pitch(id,+cmd.slice(5))
 if(cmd==='zoom')return zoom(id)
 if(cmd==='lookYou'||cmd.startsWith('atbat')){
   state.batter=cmd==='lookYou'?2:n;state.close=true;state.pose=0;state.mono=false
   render();return go(cmd==='lookYou'?0:2)
 }
 if(cmd==='trainB'||cmd==='trainP'||cmd==='prepB'||cmd==='prepP'){
   const prepRoute=cmd.startsWith('prep')
   state.mode=cmd.endsWith('B')?'boss':'player'
   state.formation=false
   if(state.started&&prepRoute)state.close=false
   render();return go(prepRoute?state.started?2:6:5)
 }
 if(cmd==='begin'){
  if(state.mode==='boss'&&!state.locked)return
  state.started=true;state.close=false;state.markers=true;state.batter=2
  render();return go(2)
 }
 if(cmd==='save'){
   $('announcer').textContent=state.mode==='boss'?'계획 저장 완료':'오늘 훈련 완료'
   if(state.mode==='boss')state.recorded=state.plan
   else state.completed=state.work
 }else if(cmd==='lock')state.locked=true
 else if(cmd.startsWith('tac')&&cmd!=='tactics')state.tactic=n
 else if(cmd.startsWith('mode'))state.mode=n?'boss':'player'
 else if(cmd.startsWith('layout'))state.formation=!!n
 else if(cmd.startsWith('exercise'))state[state.mode==='boss'?'plan':'work']=n
 else if(cmd==='ability'||cmd==='season')state.skill=cmd==='ability'
 else if(cmd==='old'||cmd==='mono')state[cmd]=!state[cmd]
 else if(cmd==='marks')state.markers=!state.markers
 else if(cmd==='view')state.close=!state.close
 else if(cmd.startsWith('pick'))state.batter=n
 else if(cmd.startsWith('pose'))state.pose=n
 else return panel(id,cmd)
 refresh(id,cmd)
}
async function start(){
 layout()
 await Promise.all(Object.entries(raw).map(async([k,url])=>{let p=new Image();p.src=url;await p.decode();pics[k]=p}))
 document.documentElement.style.setProperty('--locker','url('+raw.locker+')')
 await document.fonts.load('16px Neo')
 render()
 $('frames').addEventListener('click',e=>{
  const trigger=e.target.closest('[data-do]');if(trigger){
   const owner=trigger.closest('.phone')
   if(!trigger.closest('.sheet')){closeAll();owner.lastTrigger=trigger}
   handle(owner.id,trigger.dataset.do)
  }
 })
 document.addEventListener('keydown',e=>{
  const dialog=document.querySelector('.paper')
  if(!dialog)return
  if(e.key==='Escape'){e.preventDefault();closeAll()}
  if(e.key==='Tab'){
   const items=many('.paper button:not(:disabled)'),first=items[0],last=items.at(-1)
   if(e.shiftKey&&document.activeElement===first){e.preventDefault();last.focus()}
   else if(!e.shiftKey&&document.activeElement===last){e.preventDefault();first.focus()}
  }
 })
 $('size').onchange=layout
 $('switch').onclick=()=>{state.focus=!state.focus;go(state.tab)}
 $('resetMobile').onclick=$('reset').onclick=()=>{Object.assign(state,initialState,{focus:state.focus,tab:state.tab});render();go(state.tab)}
 many('#steps button').forEach((b,i)=>b.onclick=()=>go(i))
 window.addEventListener('resize',layout)
 const tab=names.indexOf(location.hash.slice(1))
 go(tab<0?0:tab)
 document.body.dataset.ready='yes'
}
start().catch(e=>{console.error(e);$('frames').textContent='시안을 여는 중 문제가 생겼습니다.'})
