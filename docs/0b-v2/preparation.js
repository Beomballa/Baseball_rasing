function spCard(i){
 const p=roster[i]
 return btn('detail'+i,face(i,77)+`<span><small>${i===9?'인천':'서울'} · 선발</small><strong>${p.short}</strong><small>ERA ${p.avg}</small></span>`,'spCard')
}
function prep(){
 const boss=state.mode==='boss',locked=state.locked,list=boss?starters:roster.slice(0,9).map((p,i)=>({...p,pos:p.sym,energy:[85,80,87,68,74,58,82,67,88][i],trend:[1,0,1,-1,1,-1,1,0,1][i]}))
 const pick=p=>boss?'local'+p.i:'detail'+p.i
 const f=(i,w)=>boss?portrait(i,w):face(i,w)
 const line=list.map(p=>btn(pick(p),`<span>${p.i+1}</span>${f(p.i,39)}<strong>${p.name}<em>#${p.no}</em></strong><small>${p.pos}</small>${cond(p.energy,p.trend)}<b>${p.avg}</b>`,'prepRow'+(!boss&&p.i===2?' me':''))).join('')
 const places={LF:[66,83],CF:[201,53],RF:[336,83],SS:[141,157],'2B':[261,157],'1B':[323,234],'3B':[79,234],C:[201,344],DH:[331,351],SP:[201,238]}
 const map=`<div class="defense"><svg viewBox="0 0 402 426" aria-hidden="true"><path fill="#2f705c" d="M201 391 3 119Q198-91 399 119Z"/><path fill="#90653f" d="M201 391 55 220Q201 57 347 220Z"/><path fill="#376e56" stroke="#f8db9b" stroke-width="3" d="m201 360-116-123 116-100 116 100Z"/><path d="M12 111 201 365 390 111" fill="none" stroke="#e6d5ad" stroke-width="2"/></svg>${list.concat({i:9,pos:'SP',name:boss?'남동혁':'실바'}).map(p=>btn(p.i===9?'detail'+(boss?10:9):pick(p),(p.i===9?face(boss?10:9,46):f(p.i,46))+'<span>'+p.pos+' '+(p.short||p.name)+' <em>#'+(p.no||roster[boss?10:9].no)+'</em></span>','placed',null,`style="left:${places[p.pos][0]}px;top:${places[p.pos][1]}px"`)).join('')}</div>`
 $('prep').innerHTML=back('경기 준비',boss?'goto4':'goto3',btn(boss?'trainB':'trainP','훈련으로','linkBtn'))+
 `<div class="versus">${spCard(9)}<b>VS</b>${spCard(10)}</div>
 <div class="readyTitle">${club(boss?3:0,29)}${boss?homeClub:'인천 하버스'}　${tag(state.started?'경기 중':locked||!boss?'편성 확정':'미확정',locked||!boss?'ok':'')}<small>${state.started?'서울　7회 초':'서울　18:30'}</small></div>`+
 segment(['타순','수비 위치'],state.formation?1:0,'layout')+
 (state.formation?map:'<div class="prepRow col"><span>순번</span><span></span><span>선수</span><span>수비</span><span>컨디션</span><span>타율</span></div>'+line)+
 navFoot(btn(boss?'goto1':'trainP',boss?'상대 라인업':'개인 훈련'),btn(state.started?'goto2':locked||!boss?'begin':'confirm',state.started?'경기 이어하기':locked||!boss?'경기 시작 '+arrow:'편성 확인','btn gold'))
 mount($('prep'))
}
