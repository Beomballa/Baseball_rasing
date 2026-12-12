function metric(p,power){
 const rating=power?p.pow:p.hit
 return `<span class="stat ${power?'g':''}">${state.skill?rating:(power?p.hr:p.avg)}${state.skill?`<i><i style="width:${rating}%"></i></i>`:''}</span>`
}
function flagRole(i){
 const role=gameRole(i)
 if(i===state.batter)return '<b class="liveBat">타석</b>'
 if(i<3)return `<b class="onBase"><i></i>${role.slice(0,2)}</b>`
 return ''
}
function team(){
 const p=roster[9],s=state.skill
 const hero=btn('detail9',`<span class="backNum">53</span>${face(9,125,state.old)}
   <span class="pitcherInfo"><span>인천 하버스　·　선발 투수</span>
   <strong>${p.name} ${flag(p.nat,18)}</strong>
   <span class="pitchStats">${s?'제구 <b>'+p.hit+'</b> 구위 <b>'+p.pow+'</b>':'ERA <b>'+p.avg+'</b> 탈삼진 <b>'+p.hr+'</b>'}</span></span>
   <span class="chev">›</span>`,'starter')
 const tabs=`<div class="teamTabs">${btn('season','시즌 기록','',!s)}${btn('ability','선수 능력','',s)}</div>`
 const cols=`<div class="row columns"><span>타순</span><span></span><span>선수</span><span>수비</span><span>${s?'컨택':'타율'}</span><span>${s?'파워':'홈런'}</span><span></span></div>`
 const rows=roster.slice(0,9).map((n,i)=>btn('detail'+i,`<span class="ord">${i+1}</span>
 <span class="miniFace">${face(i,51,state.old)}</span>
 <span class="pname">${n.name}<small>${flag(n.nat,15)} <span>#${n.no}</span> ${flagRole(i)}</small></span>
 <span class="pos">${n.sym}</span>${metric(n,false)}${metric(n,true)}<span class="chev">›</span>`,'row roster'+(state.batter===i?' chosen':''))).join('')
 $('team').innerHTML=header('상대 라인업',btn('old',state.old?'개별 초상':'이전 초상','topBtn',state.old))+hero+tabs+cols+rows
   +navFoot(btn('goto0','외형 비교'),btn('goto2','경기 관전 '+arrow,'btn gold'))
 mount($('team'))
}
function detail(id,i){
 const p=roster[i],pit=i>=9,old=state.old&&id==='team',c=i===10?3:0
 const primary=id==='prep'&&!pit?'':i<3?btn('atbat'+i,'타석에서 보기 '+arrow,'btn gold'):pit?btn('pitch'+i,'투구 자세 '+arrow,'btn gold'):''
 const vals=pit?[['평균자책점',p.avg],['탈삼진',p.hr]]:[['타율',p.avg],['홈런',p.hr]]
 const traits=[[pit?'제구':'컨택',p.hit],[pit?'구위':'파워',p.pow]]
 const role=gameRole(i)
 const timing=id==='prep'?state.started?'경기 중':'경기 준비':'7회 초'
 const job=id==='prep'?(pit?'선발 투수':(i+1)+'번 타자　·　'+p.pos):pit?'선발 투수 · '+(i===10?'마운드':'공격 중'):(i+1)+'번 타자　·　'+(role==='타석'?'타격 준비':role)
 showSheet(id,modalHeader(`${club(c)} ${c?'서울 스타즈':'인천 하버스'}`)+
  `<div class="cardTop ${c?'home':''}">${club(c,210)}<span class="cardNo">${p.no}</span>
   ${face(i,222,old)}<span class="who">${p.pos}<small>${flag(p.nat,18)} ${country[p.nat]}</small></span></div>
   <div class="cardName"><strong>${p.name}</strong><span>${old?'공용 초상':p.hair}</span></div>
   <div class="context"><small>${timing}</small>${job}</div>
   <div class="recordLine">${vals.map(([key,value])=>`<div>${key}<strong>${value}</strong></div>`).join('')}</div>
   <div class="traits">${traits.map(([key,value])=>`<div>${key}<span><i style="width:${value}%"></i></span><strong>${value}</strong></div>`).join('')}</div>
   <div class="act">${btn('close','돌아가기')}${primary}</div>`)
}
function pitch(id,i){
 const p=roster[i],k=i===9?3:4
 showSheet(id,modalHeader('투구 준비')+`<div class="pitchPose">${face(i,174)}${cell('field',k,119,240)}</div>
 <div class="cardName"><strong>${p.name}</strong><span>#${p.no} · ${p.pos}</span></div>
 <div class="pitchScale">${cell('field',k,18,28)}<span>마운드에서 보이는 크기　28 pt</span></div>
 <div class="act">${btn('detail'+i,'상세 기록')+btn('close','돌아가기','btn gold')}</div>`)
}
