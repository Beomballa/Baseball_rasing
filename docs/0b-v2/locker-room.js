const tactics=[['균형','표준','균형'],['장타형','장타 대비','승부'],['정교형','좌측 시프트','유인']]
const tacticNames=['기본 운영','장타 집중','정교한 승부']
function bossHome(){
 const r=state.recorded,t=tactics[state.tactic]
 $('manager').innerHTML=subbar(homeClub,3)+
 `<div class="boardRoom">${bg('room')}
 <div class="blackboard"><small>오늘의 경기</small><div>${club(0,50)} <i>VS</i> ${club(3,50)}</div><span>인천　·　서울</span></div></div>
 ${btn('prepB',`${face(10,83)}<span><small>오늘 선발 · ${state.locked?'확정':'미확정'}</small><strong>남동혁 <i>#18</i></strong></span><span class="last"><small>${state.started?'경기 중':'18:30　홈'}</small><b>ERA　3.16</b></span>`,'todaySP')}
 <div class="chalk">${dateLine('오늘의 전술',tacticNames[state.tactic])}
 ${btn('tactics',t.map((s,i)=>`<span><small>${['타격','수비','투구'][i]}</small>${s}</span>`).join('')+'<b>전술 관리 ›</b>','tactics')}</div>
 <div class="myActions">${strip('trainB','팀 훈련',r===null?'계획 설정':actions[r]+' · 계획 저장됨')}${strip('finance','구단 운영','가용 예산　12억 4,000만 원')}</div>`+
 actionRow(btn('prepB',visit()+' '+arrow,'btn gold'))+bottom(true)
 mount($('manager'))
}
