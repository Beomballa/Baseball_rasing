const coachNames=['강태현','최민호','정우람','김상우']
const actions=['균형','기술','수비','체력','휴식'], drills=['타격','수비','주루','체력','휴식']
const focusRows=[['기본기','타격과 수비를 고르게 연습합니다.'],['타격','타자는 컨택, 투수는 제구에 집중합니다.'],['수비','수비 위치와 포구 동작을 반복합니다.'],['체력','체력 훈련으로 경기 후반을 준비합니다.'],['회복','훈련 강도를 낮춰 피로를 회복합니다.']]
const barMeter=(label,val,color,rest)=>`<div class="meter"><span>${label}</span><b>${val}</b><i><i style="width:${val}%;background:${color}"></i></i><em>${rest}</em></div>`
function train(){
 const boss=state.mode==='boss',selection=boss?state.plan:state.work,labels=boss?actions:drills,rest=selection===4
 const done=boss?state.recorded===selection:state.completed!==null
 const athlete=boss?face(10,115):face(2,115),name=boss?'남동혁':'마테오 레예스'
 const focus=boss?focusRows[selection][0]:['컨택','수비','주력','체력','회복'][selection]
 const energy=rest?'회복':'+'+[4,6,4,8][selection], coach=rest?3:boss?[0,1,2,3][selection]:[1,2,3,3][selection]
 const confirm=state.started?'경기 이어하기':done?'경기 준비':boss?'계획 저장':'훈련 완료'
 const secondary=done||state.started?'':btn(boss?'prepB':'prepP','바로 경기 준비')
 $('train').innerHTML=back('훈련',boss?'goto4':'goto3',btn(boss?'goto4':'goto3',club(boss?3:0,29)+(boss?'서울':'인천'),'topBtn mode'))+
 segment(['개인 훈련','팀 훈련'],boss?1:0,'mode')+
 `<div class="trainArt">${bg(rest?'house':'batting')}<div class="trCopy"><span>${boss?'서울 스타즈':'인천 하버스'}</span><strong>${labels[selection]}${rest?'':' 훈련'}</strong><span>${boss?'담당 코치　'+coachNames[coach]:name+'　#24'}</span></div>${boss?cell('coaches',coach,137,137):athlete}</div>
 <div class="options">${labels.map((label,i)=>btn('exercise'+i,label,'',selection===i,!boss&&done||state.started?'disabled':'')).join('')}</div>
 <div class="trainingCard">
 <div class="coach">${boss?athlete:cell('coaches',coach,77,77)}<span><small>${boss?'선수별 미리보기':'담당 코치'}</small><strong>${boss?name:coachNames[coach]}</strong></span>${tag(boss?'선발 투수':focus+' 지도')}</div>
 ${barMeter(boss&&selection===1?'제구':focus,boss?[82,84,69,78,76][selection]:[90,82,76,84,87][selection],'#63dab1',rest?'유지':done&&!boss?'완료':'집중')}
 ${barMeter('피로',!boss&&done?(rest?12:23+parseInt(energy)):boss?31:23,'#f6b553',!boss&&done?'반영':energy)}
 </div>
 <div class="hint"><strong>${state.started?'경기 진행 중':done?boss?'계획 저장 완료':'오늘 훈련 완료':boss?'훈련 계획':'오늘의 집중 훈련'}</strong><span>${state.started?'경기를 마친 뒤 다음 훈련을 진행할 수 있어요.':boss?focusRows[selection][1]+(done?' 날짜 진행 시 적용됩니다.':'<br>바로 경기 준비를 누르면 이 계획은 저장되지 않아요.'):done?'훈련을 마쳤습니다. 오늘 경기를 준비하세요.':rest?'훈련을 쉬고 피로를 회복합니다.':'훈련을 완료하면 피로가 '+energy.slice(1)+' 늘어납니다.'}</span></div>`+
 actionRow(btn(done||state.started?(boss?'prepB':'prepP'):'save',confirm+(done||state.started?' '+arrow:''),'btn gold'),secondary)+bottom(boss,'Training')
 mount($('train'))
}
