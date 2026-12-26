# 베이스볼 로드 · iOS

직접 뛰는 **선수 커리어**와 한 구단을 맡는 **감독 모드**를 담은 세로 화면 도트 야구 게임입니다.

[게임 소개](#overview) · [현재 기능](#features) · [실행 방법](#getting-started) · [검증 상태](#verification) · [작업 문서](#documents)

<img src="BM/Resources/MatchArt/inplay-stadium-arcade-v1.png" alt="베이스볼 로드의 도트 야구장 배경" width="280" />

<a id="overview"></a>
## 어떤 게임인가요?

선수 모드에서는 고교에서 타자나 투수로 시작해 훈련·경기·계약을 거칩니다. 감독 모드에서는 편성과 훈련 계획을 정하고, 실제 저장된 타석을 관전하면서 전술과 교체를 선택합니다. 플레이와 진행은 기기에 저장합니다.

<a id="features"></a>
## 지금 플레이할 수 있는 기능

| 모드 | 주요 기능 | 자세한 내용 |
|---|---|---|
| 선수 | 선수 생성, 훈련·휴식, 직접 타격·투구, 경기 재개, 시즌 기록·시상, 국내외 진로·계약 | [구현 이력](docs/implementation-history.md) · 로컬 `docs/player-mode/current-state.md` |
| 감독 운영 | 선수단·구단 정보, 타순·선발 편성, 훈련·휴식·피로 정산, 타 구단 기용 AI, 일정과 시즌 성적 | [정산·훈련 적용](docs/implementation-history.md#manager-training-2026-12-06) · [시즌 기록](docs/implementation-history.md#manager-season-records-2026-12-05) |
| 감독 경기 | 저장된 초구부터 관전, 투수·대타 교체, 타격·투구 성향, 홈런 연출, 전광판 확대, 최종 장면 재열기 | [초구 관전](docs/implementation-history.md#manager-pitch-sequence-2026-12-07) · [전술](docs/implementation-history.md#manager-tactics-2026-12-07) · [대타](docs/implementation-history.md#manager-pinch-hitter-2026-12-07) |
| 경기 중계 | 선수·감독 실황, 결정적 순간 0.5배 자동 슬로, 경기 후 활약 선수와 장면별 다시보기 | [중계와 하이라이트](docs/implementation-history.md#inplay-highlights-2026-12-20) · [장면 준비와 시즌 후반 저장](docs/implementation-history.md#inplay-transitions-2026-12-20) · [선수별 투구폼과 타격폼](docs/implementation-history.md#inplay-forms-2026-12-20) · [투구·타격 마무리](docs/implementation-history.md#inplay-follow-through-2026-12-21) · [타격 후 첫발과 번트](docs/implementation-history.md#inplay-contact-exit-2026-12-21) · [상대 타자의 디딤과 회전](docs/implementation-history.md#inplay-side-turn-2026-12-21) · [야수 준비와 첫발](docs/implementation-history.md#inplay-fielder-ready-2026-12-21) · [야수 추격과 포구 전 디딤](docs/implementation-history.md#inplay-pursuit-2026-12-22) · [포구 후 디딤과 송구](docs/implementation-history.md#inplay-transfer-2026-12-22) · [투수와 포수의 수비 전환](docs/implementation-history.md#inplay-battery-2026-12-22) · [주자의 디딤과 발 회수](docs/implementation-history.md#inplay-stride-2026-12-22) · [슬라이딩과 베이스 승부](docs/implementation-history.md#inplay-slide-2026-12-22) · [견제·도루·협살과 수비 연계](docs/implementation-history.md#inplay-duels-2026-12-23) · [감독 관전의 타석과 주심 위치](docs/implementation-history.md#inplay-plate-spacing-2026-12-23) · [베이스 승부의 송구와 태그](docs/implementation-history.md#inplay-base-contact-2026-12-23) · [수비 포구·재송구와 주루 선회](docs/implementation-history.md#inplay-flow-2026-12-23) · [타자의 지켜보기·포수 포구와 볼넷](docs/implementation-history.md#inplay-take-2026-12-24) · [볼넷 출루와 밀어내기](docs/implementation-history.md#inplay-walk-2026-12-24) · [포수의 공 반환과 다음 투구 준비](docs/implementation-history.md#inplay-return-2026-12-24) · [삼진 반응과 다음 타자 교대](docs/implementation-history.md#inplay-change-2026-12-25) · [투수 시점 상대 타자와 삼진 교대](docs/implementation-history.md#inplay-rival-2026-12-25) · [포수 보호구와 삼진 선언](docs/implementation-history.md#inplay-catcher-2026-12-26) · [타석 종료와 파울 후 재정비](docs/implementation-history.md#inplay-flow-2026-12-26) · [세 번째 아웃과 공수 교대](docs/implementation-history.md#inplay-turn-2026-12-26) · [투포수 사인과 선수 교체 인계](docs/implementation-history.md#inplay-battery-2026-12-26) · [득점 세리머니와 특수 투구 수비](docs/implementation-history.md#inplay-finale-2026-12-26) · [투구 준비와 구장 응원 연출](docs/implementation-history.md#inplay-stands-2026-12-26) · [연속 재생](docs/implementation-history.md#inplay-continuous-2026-12-21) · [종료 후 재생 검증](docs/implementation-history.md#inplay-continuity-2026-12-21) |
| 저장과 복구 | 선수와 감독의 저장을 분리하고, 감독 저장의 백업·복원·되돌리기와 손상 시 복구 안내를 제공합니다. | [감독 저장·복구](docs/implementation-history.md#manager-recovery-2026-12-06) |

메뉴에 나타나는 기록은 저장된 경기 당시의 근거를 사용합니다. 진행 중이거나 이미 완료된 경기에는 새 규칙을 소급 적용하지 않습니다.

<a id="getting-started"></a>
## 실행하기

### 1. 프로젝트 열기

```sh
git clone https://github.com/Beomballa/Baseball_rasing.git
cd Baseball_rasing
open BM.xcodeproj
```

Xcode에서 공유 **BM** 스킴과 iPhone Simulator를 선택해 실행합니다. Swift 6 언어 모드, 최소 배포 타깃 iOS 17.0을 사용합니다. 최소 배포 타깃은 해당 OS에서의 검증 완료를 뜻하지 않습니다.

### 2. 실기기에서 실행하기

`Signing & Capabilities`에서 자신의 Team과 고유 Bundle Identifier를 설정합니다. 서명·프로비저닝·개인 Xcode 설정은 공유 소스에 포함하지 않습니다.

기존 선수가 있는 기기에서는 별도 QA 앱·저장 공간을 사용합니다. QA를 위해 기존 앱을 삭제하거나 사용자 저장을 초기화하지 않습니다.

### 일반 앱과 QA 앱 구분

| 실행 스킴 | 아이콘 | 앱 이름 | 용도 |
|---|---|---|---|
| BM · Debug/Release | 낮 구장의 타자 스윙 | 베이스볼 로드 | 일반 플레이 |
| BM-QA · QA | 노을 구장의 투수·금색 QA | BM 성능 QA | 별도 저장에서 검증 |

두 앱은 기존 Bundle ID로 함께 설치할 수 있습니다. QA에는 **BM-QA** 스킴을 사용합니다. Bundle ID만 바꾸면 QA 아이콘 구성이 적용되지 않습니다. 임시 저장·자동 진행 인수는 기존 QA 정책을 따릅니다.

### 3. 기본 플레이 흐름

1. 선수를 생성하고 능력치·구종·일정을 확인합니다.
2. 오늘의 훈련 또는 휴식을 선택합니다.
3. 경기일에는 오늘 경기를 시작하거나 이어서 진행합니다.
4. 경기 종료·결과 저장 후 홈에서 다음 날로 넘어갑니다.

미완료 경기는 날짜 진행을 잠급니다. 자유 연습은 실제 성장·기록·날짜·피로에 반영하지 않습니다.

## 기술과 코드 구조

| 기술 | 역할 |
|---|---|
| SwiftUI | 선수 생성·홈·훈련·계약·기록 화면, 경기 조작부 |
| SpriteKit | 투구·타격·수비·주루와 도트 선수·공·경기장 렌더링 |
| SwiftData | 선수·일정·경기·훈련·관찰·계약 저장과 마이그레이션 |
| XCTest / XCUITest | 규칙·저장·중복 반영 방지·화면 흐름 검증 |

```text
BM/
├── App/           앱 시작 · 저장소 연결 · 화면 진입
├── Domain/        선수 · 경기 · 훈련 · 일정 · 계약 규칙
├── Persistence/   SwiftData 모델 · 저장 명령 · 마이그레이션
├── Features/
│   ├── Creation/  선수 생성
│   ├── Home/      선수 홈 · 커리어 정보
│   ├── Match/     경기 조작 · 인플레이 · 결과 연출
│   └── Training/  능력 · 구종 · 특성 · 포지션 훈련
├── UI/            공통 도트 UI · 패널 · 버튼
└── Resources/     학교 데이터 · 검수한 게임 아트
BMTests/           단위 · 저장 회귀 테스트
BMUITests/         화면 흐름 테스트
scripts/           Git 개인정보 검사 · 검증 보조 도구
```

<a id="save-contract"></a>
### 저장할 때 지키는 원칙

- **SwiftData V15** — 기존 선수 ID·구종·원장을 이전하고 은퇴 선수를 보존합니다. 활성 선수는 역할별 1명으로 제한하며, 파일 이전 전에 DB 구성 파일을 별도 백업합니다.
- **명시 저장·실패 복구** — 자동 저장을 끄고 사건 단위로 저장합니다. 실패 시 오류·재시도를 제공하며 저장소를 자동 삭제하거나 임시 저장으로 전환하지 않습니다.
- **이어하기·1회 반영** — 경기·훈련의 진행 원장과 보상을 보존합니다. 다시 보기와 렌더링에서 새 판정·보상을 만들지 않습니다.
- **고정 근거** — 날짜·나이·피로·하루 행동, 28일 보고서·평가 창을 각 원장 규칙으로 관리합니다. 과거 미수집 기록을 추정해 채우지 않습니다.

<a id="verification"></a>
## 검증 상태

| 범위 | 확인한 것 | 남은 것 |
|---|---|---|
| 감독 관전과 교체 | 합의한 1~5단계의 시뮬레이터 검증과 게시 | 최신 규칙을 함께 적용한 150경기 통합 QA와 실기기 QA |
| 종료 장면 재열기와 타석 처리 | 후속 시뮬레이터 범위 검증. 재열기 장면 준비와 실제 두 타석 저장 시간이 단축됐습니다. | 자연 종료 준비, 시즌 후반의 처리 비용, 간헐적 화면 갱신 지연 |
| 선수 모드 | 버전별 검사와 기존 기기 설치·검증 기록을 보존합니다. | 최신 동일 후보의 양 역할 통합, 실기기 접근성과 장시간 품질 인수 |

대주자·별도 수비 교체·번트·상대 구단 전술 확장은 위 검증과 다른 기능 백로그입니다. 무서명 Release 통과는 실기기 설치나 출시 승인을 뜻하지 않습니다. 계측 수치·재검사와 최초 실패는 [구현 이력](docs/implementation-history.md#manager-terminal-readiness-2026-12-08)과 버전별 QA 원문에서 확인합니다.

<a id="documents"></a>
## 문서와 작업 규칙

| 목적 | 문서 |
|---|---|
| 작업 전 확인할 공통 규칙과 역할 | [AGENTS.md](AGENTS.md) |
| 날짜별 변경·검증·미실시 범위 | [네이티브 구현 이력](docs/implementation-history.md) |
| 로컬 정책·기획·실행 근거 찾기 | 로컬 `docs/README.md` |

관련 없는 작업과 기존 저장은 보존합니다. 공개 Git에는 허용된 소스와 문서만 올립니다. 사용자 저장, 서명·인증 파일, QA 전용 캡처와 로그는 로컬 증거로 관리합니다. 문서 목차의 로컬 링크는 전체 작업 폴더에서 열 수 있으며 공개 클론에 모두 포함되지는 않습니다.
