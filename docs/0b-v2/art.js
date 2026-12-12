const catalog = '../../BM/Resources/Assets.xcassets/'
const matchArt = '../../BM/Resources/MatchArt/'
const raw = {
  locals: catalog + 'ManagementPortraitPartsV202.imageset/image.png',
  overseas: 'international.png',
  seoul: 'seoul.png',
  locker: catalog + 'CreationLockerV98.imageset/image.png',
  players: 'players.png',
  control: 'control.png',
  dome: matchArt + 'PortraitStadiums/venues/kbo-3.jpg',
  k0: catalog + 'Club-kbo-0.imageset/Club-kbo-0.png',
  k3: catalog + 'Club-kbo-3.imageset/Club-kbo-3.png',
  old: matchArt + 'opponent-avatar-v1.png',
  batview: matchArt + 'batter-field-v52.png',
  field: 'field.png',
  room: catalog + 'ManagerLockerroom.imageset/manager-lockerroom.png',
  house: catalog + 'ClubhouseRoomV59.imageset/room.png',
  batting: catalog + 'BattingRoomV62.imageset/room.png',
  coaches: catalog + 'ManagerCoachPortraits.imageset/coach-portraits.png',
}
for (const tab of ['Home', 'Player', 'Training', 'Game', 'Career']) {
  raw[tab] = catalog + `Nav${tab}V1.imageset/icon-nav-${tab.toLowerCase()}-v1-3x.png`
}
raw.nine = 'seoul-nine.png'

if (typeof module !== 'undefined') module.exports = raw
