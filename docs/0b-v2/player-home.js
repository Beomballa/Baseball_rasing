function personal(){
 const p=roster[2]
 $('home').innerHTML=subbar('인천 하버스',0)+
 `<div class="salon">${bg('house')}${btn('you',`<span>${flag('DOM',20)}　1루수 · #24</span><strong>${p.name}</strong><span>시즌 3　/　인천 하버스</span>${face(2,93)}${player(2,0,203)}`,'heroPlayer')}</div>
 ${stats([['타율',p.avg],['홈런',p.hr],['타점',52],['컨디션',cond(87,1)]],'myStats')}
 ${dateLine('오늘의 경기','서울 홈구장　·　원정')}
 ${btn('prepP',`${club(3,55)}<span><small>${state.started?'경기 중':'18:30　/　상대 팀'}</small><strong>서울 스타즈</strong></span><span class="foe"><small>상대 선발</small><strong>남동혁</strong></span>${face(10,73)}`,'foeBar')}
 <div class="myActions">${strip('trainP','개인 훈련',state.completed==null?'훈련 선택':drills[state.completed]+' 훈련 완료')}${strip('you','내 선수','3번 타자 · 1루수')}</div>`+
 actionRow(btn('prepP',visit()+' '+arrow,'btn gold'),btn('trainP','훈련'))+bottom(false,'Home')
 mount($('home'))
}
