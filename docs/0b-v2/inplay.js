function baseMap(runnerPositions){
 const bag=(base,x,y)=>{
   const filled=runnerPositions.some(r=>r.base===base)
   return `<g transform="translate(${x} ${y})"><path d="M0-8 9 0 0 8-9 0Z" stroke="${filled?'#ffedb5':'#86a6b7'}" fill="${filled?'#ffca57':'#0c2433'}" stroke-width="1.35"/>${filled?'<path d="M-6 1 0 6 6 1" fill="none" stroke="#d99028" stroke-width="1.6"/>':''}</g>`
 }
 return `<svg class="bases" width="54" height="38" viewBox="0 0 54 38" role="img" aria-label="주자 ${runnerPositions.map(r=>r.base).sort().join('·')}루">
 <path d="M12 21 27 34 42 21" stroke="#65899c" fill="none" stroke-width="1.5"/>
 <path d="M24 31H30V34L27 36L24 34Z" fill="#adc4ce"/>
 ${bag(3,12,21)}${bag(2,27,9)}${bag(1,42,21)}</svg>`
}
function marker(i,place){
 const {x,y,base}=place,p=roster[i]
 const shown=`<span class="pin pinA" aria-hidden="true"><span class="cameo">${face(i,29)}</span><span class="digits">${p.no}</span><i></i></span>`
 return btn('detail'+i,shown,'hot',null,`style="left:${25+x}px;top:${y-56}px" aria-label="${base}루 주자 ${p.name}, 등번호 ${p.no}번 상세"`)
}
function drawStadium(){const own=state.close,runners=runnersNow()
 const g=$('field').getContext('2d');g.scale(3,3);g.imageSmoothingQuality='high'
 const rect=(x,y,w,h,C)=>{g.fillStyle=C;g.fillRect(x,y,w,h)}
 const text=(s,x,y,size,col='#fff8e4',align='left')=>{g.font=size+'px Neo';g.fillStyle=col;g.textAlign=align;g.textBaseline='middle';g.fillText(s,x,y)}
 const ballplayer=(key,k,x,y,h,wide=h,scale=1)=>{
   g.save();g.fillStyle='#01192170';g.beginPath();g.ellipse(x,y-1,wide*.34*scale,h*.057,0,0,Math.PI*2);g.fill()
   paintSprite(g,key,k,x,y,wide,h);g.restore()
 }
 g.drawImage(pics.dome,0,0,352,528)
 rect(96,76,158,39,'#0c273a')
 for(let n=0;n<2;n++){const top=78+n*18.1;g.drawImage(pics[n?'k3':'k0'],100,top,16,16);text(n?'서울 스타즈':'인천 하버스',121,top+9,13.5);text(n?'2':'3',246,top+9,15,'#ffda72','right')}
 if(!own){
   for(let [k,x,y,h] of [[6,94,227,16],[7,176,189,14],[8,258,227,16],[6,80,314,22],[8,117,290,21],[6,228,290,21],[8,301,312,22],[4,176,329,28],[5,176,438,26]])ballplayer('field',k,x,y,h)
   runners.forEach((i,j)=>{const {x,y}=runnerPositions[j];ballplayer('field',squad(i),x,y,27)})
   ballplayer('players',squad(state.batter),152,420,50,32)
 }else{
   g.save();g.beginPath();g.rect(0,160,352,368);g.clip();g.drawImage(pics.batview,-43,96,438,438);g.restore()
   rect(0,155,352,17,'#152849');rect(0,155,352,1,'#ffdc96')
   text('SEOUL  STARS',176,164,12,'#fff1ae','center')
   ballplayer('field',6,37,224,31);ballplayer('field',8,320,225,30);
   ballplayer('field',4,176,263,84,53)
   ballplayer('players',squad(state.batter),91,503,211,124)
 }
}
function diamond(){
 const batter=roster[state.batter],pitcher=roster[10],count=['B','S','O'].map((letter,j)=>`<span>${letter}${Array.from({length:3-(j>0)},(_,k)=>'<i class="'+(k?'':'lit')+'"></i>').join('')}</span>`).join('')
 const duel=(p,label,stat)=>btn('detail'+p.i,face(p.i,63)+`<span><small>${label} · #${p.no}</small><strong>${p.short}</strong><small>${stat}</small></span>`,'duelist')
 const bases=state.close||!state.markers?'':runnersNow().map((i,j)=>marker(i,runnerPositions[j])).join('')
 $('game').innerHTML=status+`<div class="score">
 <div>${club(0,42)}인천 <b>3</b></div><span>7회 <em>▲</em></span><div><b>2</b>서울${club(3,42)}</div></div>
 <div class="scoreline">${baseMap(runnerPositions)}<div class="count" aria-label="1볼 1스트라이크 1아웃">${count}</div>${btn('marks',state.markers?'주자 표시':'주자 숨김','markBtn',state.markers,state.close?'disabled':'')}</div>
 <div class="park"><canvas id="field" width="1056" height="1584" role="img" aria-label="서울 홈구장, 7회 초 1사 1·2루, ${batter.name} 대 남동혁"></canvas>${bases}</div>
 <div class="matchup">${duel(batter,(batter.i+1)+'번','타율 '+batter.avg)}
 <em>VS</em>${duel(pitcher,'선발','ERA '+pitcher.avg)}</div>`
 +navFoot(btn('goto1','상대 라인업'),btn('view',state.close?'구장 전체 보기':lens+'타석 확대','btn gold'))
 drawStadium();mount($('game'))
}
