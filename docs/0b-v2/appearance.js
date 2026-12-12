const poseNames=['타격','주루','수비']
const picture=(i,n,mono)=>mono?cell('face',[1,7,6][squad(i)],n,n):face(i,n)
const keyName=(i,mono)=>mono?'선수 '+'ABC'[squad(i)]:roster[i].short
const poseIcons=[
 '<path d="M4 20l4-4m-5 2 3 3M8 16l1-4 8-9q3-2 4 1t-1 3L12 15Z"/><circle cx="18" cy="17" r="2.5"/>',
 '<circle cx="15" cy="4" r="2"/><path d="m3 10 4-4 6 2 4 4h4m-8-4-4 6 5 2 1 5m-6-7-2 4H2"/>',
 '<path d="M6 19 2 10q0-3 2-1l3 2V5q1-3 3 0v4-6q2-2 3 0v6-5q2-2 3 1v6-4q2-2 3 1l1 6-4 6Z"/><path d="M8 15q4-5 8 0"/>'
]
function look(){
 const {batter:i,pose,mono}=state,p=roster[i]
 const stage=btn(mono?'zoom':'detail'+i,
    `<span class="mirror">${picture(i,151,mono)}</span><span class="stand">${player(i,pose,181,'',mono)}</span>`,
    'locker',null,`aria-label="${mono?'윤곽 확대':p.name+' 상세'}"`)
 const label=mono?'머리색·피부색 통일':flag(p.nat,17)+' '+country[p.nat]
 const summary=`<div class="identity"><div class="jersey">${mono?'ABC'[squad(i)]:p.no}</div>
 <div><strong>${mono?keyName(i,true):p.name}</strong><small>${label}　·　${mono?'등번호 숨김':p.pos}</small></div>
 ${btn(mono?'zoom':'detail'+i,mono?'확대':'상세 '+arrow,'linkBtn')}</div>`
 const poses=`<div class="poseTabs">${poseNames.map((n,j)=>btn('pose'+j,icon(poseIcons[j],19)+n,'',pose===j)).join('')}</div>`
 const choices=trio.map(j=>btn('pick'+j,`<span class="portrait">${picture(j,87,mono)}
 ${mono?'':'<em>'+roster[j].no+'</em>'}</span><span>${keyName(j,mono)}</span>`,'pick',i===j)).join('')
 const sizes=trio.map(j=>btn('zoom',`<span class="scaleArt">${[50,27,21].map((h,k)=>player(j,k,h,'',mono)).join('')}</span>`,'sizeCell',null,'aria-label="'+keyName(j,mono)+' 세 자세 확대"')).join('')
 $('look').innerHTML=header('선수 외형',btn('mono',mono?'선수별 외형':'윤곽 비교','topBtn',mono))
  +stage+summary+poses+`<div class="looks">${choices}</div><div class="line"><strong>구장 전체 시점</strong><small>타자 50　주자 27　수비 21 pt</small></div><div class="allSizes">${sizes}</div>`
  +navFoot(btn('zoom',lens+'도트 확대'),btn('goto1','상대 라인업 '+arrow,'btn gold'))
 mount($('look'))
}
function zoom(id){
 const mono=state.mono&&id==='look'
 showSheet(id,modalHeader('구장 도트 확대')+poseNames.map((name,k)=>`<div class="line"><strong>${name}</strong><small>${[50,27,21][k]} pt → ${[140,108,105][k]} pt</small></div><div class="zoomrow">${trio.map(i=>`<span class="kit">${player(i,k,[140,108,105][k],'',mono)}${keyName(i,mono)}</span>`).join('')}</div>`).join('')+`<div class="act">${btn('close','돌아가기','btn gold')}</div>`)
}
