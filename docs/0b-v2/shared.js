'use strict'
const $=x=>document.getElementById(x), pics={}, state={mono:false,old:false,skill:false,batter:2,markers:true,pose:0,close:false,tab:0,focus:false};
const country={KOR:'한국',DOM:'도미니카공화국',USA:'미국',BRA:'브라질',JPN:'일본'};
const roster=[
 ['강도윤','강도윤',7,'KOR','유격수','SS',1,'.312',6,88,64,'크루컷'],
 ['라이언 콜','라이언 콜',51,'USA','우익수','RF',9,'.304',13,84,85,'긴 웨이브'],
 ['마테오 레예스','레예스',24,'DOM','1루수','1B',8,'.338',18,90,93,'짧은 곱슬'],
 ['한지호','한지호',32,'KOR','지명타자','DH',5,'.293',16,74,91,'뻗은 머리'],
 ['모리 렌','모리 렌',12,'JPN','중견수','CF',10,'.285',9,82,73,'긴 가르마'],
 ['서민재','서민재',19,'KOR','3루수','3B',2,'.268',8,77,72,'내린 머리'],
 ['양승현','양승현',35,'KOR','좌익수','LF',7,'.252',5,72,67,'곱슬머리'],
 ['윤태성','윤태성',22,'KOR','포수','C',0,'.241',4,69,63,'스포츠컷'],
 ['고우진','고우진',6,'KOR','2루수','2B',6,'.259',3,78,58,'웨이브'],
 ['안드레 실바','실바',53,'BRA','선발 투수','SP',11,'2.91',105,91,86,'버즈컷'],
 ['남동혁','남동혁',18,'KOR','선발 투수','SP',12,'3.16',91,84,92,'웨이브']
].map(([name,short,no,nat,pos,sym,face,avg,hr,hit,pow,hair],i)=>({name,short,no,nat,pos,sym,face,avg,hr,hit,pow,hair,i}))
const trio=[0,2,1],squad=i=>trio.indexOf(i)
const icon=(d,size=18)=>`<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true">${d}</svg>`
const arrow=icon('<path d="M4 12H20M13 5L20 12L13 19"/>'), lens=icon('<circle cx="10" cy="10" r="7"/><path d="M15 15L22 22M6 10H14M10 6V14"/>')
const status=`<div class="status" aria-hidden="true">9:41<i class="island"></i><span><svg width="74" height="15" viewBox="0 0 74 15" fill="#fff"><path d="M0 13v-4h3v4M5 13V7h3V13M10 13V4h3V13M15 13V1h3V13"/><path d="M24 5Q32 -2 40 5L38 7Q32 2 26 7M27 8Q32 4 37 8L35 10Q32 8 29 10M30 11Q32 9 34 11L32 14Z"/><rect x="46" y="2" width="24" height="11" rx="3" fill="none" stroke="white" opacity=".65"/><rect x="47.7" y="3.7" width="20" height="7.6" rx="1.7"/><path d="M72 5q4 2 0 5"/></svg></span></div>`,end='<i class="handle"></i>';

const flags={
 KOR:'<g transform="rotate(28 12 8)"><circle cx="12" cy="8" r="4.8" fill="#164393"/><path fill="#d93446" d="M7.2 8a4.8 4.8 0 0 1 9.6 0a2.4 2.4 0 0 0-4.8 0a2.4 2.4 0 0 1-4.8 0"/></g><path stroke="#102632" stroke-width="2.6" d="M3 5l2-3M3 11l2 3M21 5l-2-3M21 11l-2 3"/>',
 USA:'<path stroke="#c84049" stroke-width="1.3" d="M0 1H24M0 3.3H24M0 5.6H24M0 8H24M0 10.3H24M0 12.6H24M0 15H24"/><path fill="#233676" d="M0 0H11V9H0Z"/><path stroke="#fff" stroke-dasharray="1.1 1.3" d="M1 2H11M2 4.5H11M1 7H11"/>',
 DOM:'<path fill="#193b79" d="M0 0H10V6.7H0ZM14 9.3H24V16H14Z"/><path fill="#dc3643" d="M14 0H24V6.7H14ZM0 9.3H10V16H0Z"/><circle cx="12" cy="8" r="1.5" fill="#27684e"/>',
 BRA:'<path fill="#139353" d="M0 0H24V16H0Z"/><path fill="#fbda4b" d="M1.5 8L12 1.3L22.5 8L12 14.7Z"/><circle cx="12" cy="8" r="4" fill="#253b8a"/><path d="M8 7q5-1 8 3" stroke="white" fill="none"/>',
 JPN:'<circle cx="12" cy="8" r="4.7" fill="#d62541"/>'};
const flag=(nat,w=15)=>`<svg class="flag" width="${w}" height="${w*2/3}" viewBox="0 0 24 16" role="img" aria-label="${country[nat]}"><path fill="#fff" d="M0 0H24V16H0Z"/>${flags[nat]}</svg>`
const btn=(what,label,cl='btn',on=null,extra='')=>`<button class="${cl}" data-do="${what}" ${on==null?'':'aria-pressed="'+on+'"'} ${extra}>${label}</button>`;
const cell=(k,i,w,h,cl='',alt='')=>`<canvas class="${cl}" data-src="${k}" data-i="${i}" width="${w*3}" height="${h*3}" style="width:${w}px;height:${h}px" ${alt?'role="img" aria-label="'+alt+'"':'aria-hidden="true"'}></canvas>`
const face=(i,w,old=false,cl='')=>cell(old?'old':'face',roster[i].face,w,w,cl,old?'기존 공용 초상':roster[i].name+' 초상')
const player=(i,action,h,cl='',mono=false)=>cell(mono?'control':'players',squad(i)+3*action,Math.round(h*[.56,.67,.77][action]),h,cl)
function region(key,i){
 if(key==='nine'||key==='coaches'){
   if(key==='nine'){
    const [x,x1]=[[20,417],[422,820],[826,1227]][i%3]
    const [y,y1]=[[6,408],[412,812],[819,1225]][Math.floor(i/3)]
    return [key,x,y,x1-x,y1-y]
   }
   const n=2,w=pics[key].width/n,h=pics[key].height/n
   return [key,i%n*w,Math.floor(i/n)*h,w,h]
 }
 if(key==='old')return ['old',0,0,1254,1254]
 if(key==='face'){
   if(i===12)return ['seoul',59,36,560,560];
   if(i<8)return ['locals',i%4*256,Math.floor(i/4)*256,256,256]
   i-=8;return ['overseas',Math.round(i%2*594+43),Math.floor(i/2)*623+9,570,570]
 }
 const j=i%3,r=Math.floor(i/3);
 if(key==='field'){
 const box=[[77,44,275,357],[474,44,282,357],[866,44,277,357],[132,420,195,418],[534,420,186,418],[883,480,276,355],[58,858,317,390],[452,858,302,390],[850,858,336,390]]
 return [key,...box[i]]
 }
 const x=[220,616,1008][j],w=[221,262,304][r],y=[14,441,866][r],h=[403,397,384][r]
 return [key,Math.round(x-w/2),y,w,h]
}
function paintSprite(c,key,i,x,y,w,h,anchor=1){
 const [k,sx,sy,sw,sh]=region(key,i),f=Math.min(w/sw,h/sh),dw=sw*f,dh=sh*f;
 c.drawImage(pics[k],sx,sy,sw,sh,x-dw/2,y-dh*anchor,dw,dh)
}
function mount(el) {
 el.querySelectorAll('canvas[data-src]').forEach(v=>{
 let c=v.getContext('2d');c.imageSmoothingQuality='high';paintSprite(c,v.dataset.src,+v.dataset.i,v.width/2,v.height,v.width,v.height)
 })
}
const runnerPositions=[{base:2,x:159,y:278},{base:1,x:269,y:316}]
const runnersNow=()=>[0,1,2].filter(i=>i!==state.batter)
const club=(n=0,w=32)=>`<img class="club" width="${w}" height="${w}" src="${raw['k'+n]}" alt="">`
const header=(title,right)=>status+`<div class="bar"><span class="heading">${club()}${title}</span>${right}</div>`
const navFoot=(a,b)=>`<div class="foot">${a}${b}</div>${end}`
function gameRole(i){
 if(i===state.batter)return '타석'
 if(i===10)return '투구 중'
 if(i===9)return '선발 투수'
 const index=runnersNow().indexOf(i)
 if(index!==-1)return runnerPositions[index].base+'루 주자'
 return '대기'
}
function showSheet(id,content){
 closeAll()
 const target=$(id),sheet=document.createElement('div')
 sheet.className='sheet'
 sheet.innerHTML=`<div class="paper" role="dialog" aria-modal="true" aria-labelledby="current-title">${content}</div>`
 sheet.restore=target.lastTrigger||document.activeElement
 sheet.addEventListener('click',e=>{if(e.target===sheet)closeAll()})
 target.append(sheet)
 mount(sheet)
 sheet.querySelector('button').focus({preventScroll:true})
}
function closeAll(){
 for(const layer of document.querySelectorAll('.sheet')){
  layer.remove()
  layer.restore?.focus({preventScroll:true})
 }
}
const modalHeader=t=>`<div class="modalHead"><span id="current-title">${t}</span>${btn('close','×','x',null,'aria-label="닫기"')}</div>`
const initial={mode:'boss',plan:1,work:0,recorded:null,completed:null,formation:false,locked:false,started:false,tactic:0}
Object.assign(state,initial)
const gameDate='6월 24일', homeClub='서울 스타즈'
const starters=[
 ['윤태오',9,'CF',92,2,'.321'],['신준혁',6,'SS',86,2,'.314'],['테오 로페스',42,'LF',78,0,'.320'],
 ['루카 밀러',55,'1B',85,1,'.304'],['유상우',36,'DH',68,-1,'.291'],['이정한',2,'C',57,-1,'.257'],
 ['주민석',13,'3B',75,0,'.273'],['박현욱',33,'RF',87,1,'.265'],['김동하',5,'2B',83,1,'.242']
].map(([name,no,pos,energy,trend,avg],i)=>({name,no,pos,energy,trend,avg,i}))
const bg=(key,cl='')=>`<img class="bg ${cl}" alt="" src="${raw[key]}">`
const portrait=(i,w)=>cell('nine',i,w,w,'',starters[i].name+' 초상')
const stats=(a,cl='')=>`<div class="recordLine ${cl}">${a.map(([k,v])=>`<div>${k}<strong>${v}</strong></div>`).join('')}</div>`
const cond=(n,t)=>`<span class="condition ${n>=80?'great':n>=60?'good':'rest'}" aria-label="컨디션 ${n}, ${t===0?'유지':t>0?'상승':'하락'}"><b>${t===0?'→':t>0?'↗':'↘'}</b> ${n}</span>`
const subbar=(name,iconNo,action='',tag=gameDate+'　경기일')=>status+`<div class="bar"><span class="heading">${club(iconNo,36)}${name}</span>${action||'<small>'+tag+'</small>'}</div>`
const bottom=(boss,active='')=>{
 const items=boss?[['Player','선수단','squad'],['Training','훈련','trainB'],['Game','일정','schedule'],['Career','시즌 기록','stats']]:[['Home','홈','goto3'],['Player','선수','you'],['Training','훈련','trainP'],['Game','경기','prepP'],['Career','커리어','stats']]
 return '<div class="dock">'+items.map(([k,label,a])=>btn(a,`<img src="${raw[k]}" alt="">${label}`,'',active===k)).join('')+'</div>'+end
}
const actionRow=(a,b='')=>`<div class="actionRow">${b}${a}</div>`
const visit=()=>state.started?'경기 이어하기':'경기 준비'
const tag=(s,cl='')=>`<span class="tag ${cl}">${s}</span>`
const dateLine=(name,info)=>`<div class="line"><strong>${name}</strong><small>${info}</small></div>`
const strip=(action,a,b)=>btn(action,`<span>${a}</span><span>${b} <i>›</i></span>`,'strip')
const segment=(txt,curr,cmd)=>`<div class="seg">${txt.map((v,i)=>btn(cmd+i,v,'',curr===i)).join('')}</div>`
const backIcon=icon('<path d="m15 5-7 7 7 7"/>')
const back=(name,home,side)=>status+`<div class="bar inner"><span class="heading">${btn(home,backIcon,'back',null,'aria-label="홈으로"')}${name}</span>${side}</div>`
function localPlayer(id,i){
 const p=starters[i]
 showSheet(id,modalHeader(club(3)+homeClub)+`<div class="cardTop home">${club(3,210)}<span class="cardNo">${p.no}</span>${portrait(i,225)}<span class="who">${i+1}번 · ${p.pos}</span></div><div class="cardName"><strong>${p.name}</strong>${cond(p.energy,p.trend)}</div>${stats([['등번호','#'+p.no],['시즌 타율',p.avg],['수비',p.pos]])}<div class="act">${btn('close','돌아가기','btn gold')}</div>`)
}
const pair=(label,value)=>`<div class="infoLine">${label}<b>${value}</b></div>`
