import SwiftUI
import CryptoKit

/// Plans are drafts until saved; player changes belong to the explicit date command.
@MainActor struct ManagerTrainingView: View {
    let career: ManagerCareer
    let profileURL: URL
    let write: ManagerWorldStore.Write
    let onChange: (ManagerWorld) -> Void
    let onClose: () -> Void
    let onNext: (ManagerScheduleNextAction, ManagerWorld) -> String?
    @State private var world: ManagerWorld
    @State private var draft: ManagerTrainingPlan
    @State private var baseline: ManagerTrainingPlan
    @State private var editor: Editor?
    @State private var selectedRole: PlayerRole = .batter
    @State private var intent: ManagerSaveTrainingPlanCommand?
    @State private var lastCommandID: UUID?
    @State private var failure: String?
    @State private var notice: String?
    @State private var preview: [ManagerTrainingPlayerResult] = []
    @State private var previewFailure: String?
    @State private var discarding = false
    @State private var reloading = false
    @State private var saving = false
    @State private var showingRules = false
    @State private var showingClubAIDetails = false
    @State private var showingSettlementDetails = false
    @State private var showingCoaches = false
    @AccessibilityFocusState private var focused: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Editor: Identifiable {
        case team, player(UUID)
        var id: String {
            switch self { case .team: "team"; case .player(let id): id.uuidString }
        }
    }

    init(career: ManagerCareer, profileURL: URL, initialWorld: ManagerWorld,
         write: @escaping ManagerWorldStore.Write = { try $0.write(to: $1, options: .atomic) },
         onChange: @escaping (ManagerWorld) -> Void, onClose: @escaping () -> Void,
         onNext: @escaping (ManagerScheduleNextAction, ManagerWorld) -> String?) {
        self.career = career; self.profileURL = profileURL; self.write = write
        self.onChange = onChange; self.onClose = onClose; self.onNext = onNext
        let plan = initialWorld.training?.plan ?? ManagerTrainingPlan()
        _world = State(initialValue: initialWorld)
        _draft = State(initialValue: plan)
        _baseline = State(initialValue: plan)
    }

    private var roster: [ManagerWorldPlayer] { world.roster(world.controlledClubID).sorted { $0.number < $1.number } }
    private var dirty: Bool { draft != baseline }
    private var locked: Bool { world.play?.activeMatch != nil }
    private var canSave: Bool {
        !locked && !saving && intent?.clubAI == nil && (world.training == nil || dirty || failure != nil)
    }
    private var canEnableClubAI: Bool {
        world.training?.clubAI == nil && !dirty && !locked && !saving
            && (intent == nil || intent?.clubAI != nil)
    }

    var body: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                header(width: viewport.size.width)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            summary
                            coachesLink
                            clubAISection
                            planControls
                            if !dirty, !saving, intent == nil, failure == nil,
                               world.training != nil || world.play?.activeMatch != nil,
                               let action = ManagerScheduleNextAction.resolve(world) {
                                ManagerScheduleNextButton(action: action, world: world,
                                    identifier: "managerTrainingNextAction", onContinue: onNext)
                            }
                            settlementSummary
                            rosterSection
                        }.padding(viewport.size.width < 350 ? 12 : 16)
                            .frame(width: viewport.size.width, alignment: .leading)
                    }.frame(width: viewport.size.width)
                        .accessibilityIdentifier("managerTrainingScroll")
                        .onChange(of: editor?.id) { old, new in
                            if new == nil, let old {
                                let identifier = old == "team" ? "managerTrainingTeamPlan" : "managerTrainingPlayer-" + old
                                proxy.scrollTo(identifier, anchor: .center); focused = identifier
                            }
                        }
                }
            }.frame(width: viewport.size.width, height: viewport.size.height)
        }
        .foregroundStyle(ManagerInfoPalette.ink).tint(ManagerInfoPalette.gold).preferredColorScheme(.dark)
        .background(ManagerInfoPalette.canvas.ignoresSafeArea())
        .task { refreshPreview() }
        .sheet(item: $editor) { request in editorView(request) }
        .fullScreenCover(isPresented: $showingCoaches, onDismiss: { focused = "managerCoachOpen" }) {
            ManagerCoachManagementView(world: world, career: career, store: ManagerWorldStore(profileURL: profileURL, write: write),
                                       trainingDraftPending: dirty || intent != nil || saving,
                                       onSave: { saved in world = saved; onChange(saved); refreshPreview() })
        }
        .managementAlert("저장하지 않은 계획을 닫을까요?", isPresented: $discarding, kind: .confirmation,
                         identifier: "managerTrainingDiscardDialog") {
            Button("초안 버리기", role: .destructive, action: onClose).accessibilityIdentifier("managerTrainingDiscard")
            Button("계속 편집", role: .cancel) { }.accessibilityIdentifier("managerTrainingKeepEditing")
        } message: { Text("저장된 계획과 선수 상태는 그대로 남습니다. 날짜와 훈련을 진행하지 않습니다.") }
        .managementAlert("최신 저장 계획을 불러올까요?", isPresented: $reloading, kind: .confirmation,
                         identifier: "managerTrainingReloadDialog") {
            Button("최신 자료 불러오기", action: reload).accessibilityIdentifier("managerTrainingConfirmReload")
            Button("계속 편집", role: .cancel) { }.accessibilityIdentifier("managerTrainingKeepEditing")
        } message: { Text("현재 초안 대신 마지막으로 저장된 계획과 선수 상태를 불러옵니다.") }
    }

    private var coachesLink: some View {
        let staff = world.coachStaff
        let cards = staff?.activeCards(before: world.revision) ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text("우리 팀 코치 효과").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                .accessibilityAddTraits(.isHeader)
            if cards.isEmpty {
                Text("배치된 코치가 없습니다. 코치를 배치할 때까지 기존 훈련·회복을 사용합니다.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            } else {
                Text(staff?.presetState.active.map { "적용 중 · " + $0.label } ?? "적용 중 · 기존 배치")
                    .managementFont(.label).foregroundStyle(ManagerInfoPalette.ink)
                    .accessibilityIdentifier("managerTrainingActiveCoaches")
                Text(world.training == nil ? "훈련 계획을 저장한 뒤부터 코치 효과가 정산됩니다."
                     : "다음 날짜 정산부터 담당 선수의 성장과 회복을 지원합니다.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                ForEach(cards) { card in
                    HStack(alignment: .center, spacing: 10) {
                        ManagerCoachPortrait(position: card.specialty, size: 42)
                        VStack(alignment: .leading, spacing: 4) {
                            let level = staff?.presetState.upgradeProgress(card.id).level ?? 1
                            let effect = ManagerCoachUpgradeRules.effect(for: card, level: level)
                            Text("\(card.specialty.coachName) · \(card.grade.rawValue) · Lv.\(level)").managementFont(.label)
                            Text(card.specialty.target + " · 훈련 성장 +\(effect.growthPercent)%")
                                .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                        }.fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Button("코치 관리") { showingCoaches = true }
                .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                .accessibilityIdentifier("managerCoachOpen").accessibilityFocused($focused, equals: "managerCoachOpen")
        }.fixedSize(horizontal: false, vertical: true).padding(12)
            .frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private func header(width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("훈련·휴식").managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { if dirty { discarding = true } else { onClose() } } label: {
                Text("감독실").managementFont(.label).fixedSize()
                    .padding(.horizontal, 16).padding(.vertical, 12).frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).background(ManagerInfoPalette.panel)
                .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
                .accessibilityIdentifier("managerTrainingClose")
        }.padding(16).frame(width: width).background(ManagerInfoPalette.canvas)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            ManagerInfoClubSummary(teamID: world.controlledClubID)
            Text("진행일 " + world.gameDate).managementFont(.label)
                .accessibilityIdentifier("managerTrainingHeading")
                .accessibilityValue(qa(identityValues))
            if let state = world.training {
                Text("운영 시작 " + state.adoptedAt).managementFont(.helper)
                    .foregroundStyle(ManagerInfoPalette.muted)
                    .accessibilityIdentifier("managerTrainingAdoptedAt")
            } else {
                Text("계획을 저장하면 오늘부터 시작합니다").managementFont(.label)
                    .foregroundStyle(ManagerInfoPalette.gold).accessibilityIdentifier("managerTrainingNotAdopted")
            }
            LazyVGrid(columns: summaryColumns, spacing: 8) {
                metric("훈련", value: String(roster.count - restingPlayerCount), unit: "명")
                metric("휴식", value: String(restingPlayerCount), unit: "명")
                metric("개인 예외", value: String(draft.overrides.count), unit: "명")
                metric("현재 평균 피로", value: String(format: "%.1f", averageFatigue), unit: "/ 100")
            }.accessibilityIdentifier("managerTrainingPlanOverview")
            Text(dirty ? "초안 인원 · 저장 전 미반영" : "저장 계획 기준 인원")
                .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            Text("계획 저장 → 날짜 진행 때 정산").managementFont(.helper)
                .foregroundStyle(ManagerInfoPalette.muted)
            DisclosureGroup(isExpanded: $showingRules) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("계획을 저장하면 다음 행동을 선택할 수 있습니다. 훈련은 날짜를 넘길 때 지난 날짜별로 정산합니다.")
                        .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                    LazyVGrid(columns: summaryColumns, spacing: 8) {
                        metric("하루 성장 총량", value: "+0.03", unit: "보통 강도")
                        metric("훈련 부담", value: "+4", unit: "피로")
                        metric("수면 회복", value: "−4", unit: "매일")
                        metric("미출전 휴식", value: "−18", unit: "추가 회복")
                    }
                    Text("첫 계획을 저장한 오늘부터 적용합니다. 이전 날짜와 경기는 바꾸지 않으며, 출전일에는 미출전 휴식 회복을 더하지 않습니다.")
                        .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 10)
            } label: {
                detailLabel("훈련·회복 기준")
                    .accessibilityIdentifier("managerTrainingRulesToggle")
            }
            if locked {
                Text("진행 중 경기 · 계획 변경 잠금").managementFont(.label)
                    .foregroundStyle(ManagerInfoPalette.gold).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerTrainingLocked")
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private var summaryColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), alignment: .leading), count: typeSize.isAccessibilitySize ? 1 : 2)
    }
    private var restingPlayerCount: Int { roster.filter(isResting).count }
    private var averageFatigue: Double {
        guard !roster.isEmpty else { return 0 }
        return Double(roster.reduce(0) { $0 + $1.fatigue }) / Double(roster.count)
    }
    private func isResting(_ player: ManagerWorldPlayer) -> Bool {
        if let override = draft.overrides.first(where: { $0.playerID == player.id }) { return override.ability == nil }
        return draft.focus == .rest
    }
    private func metric(_ title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            Text(value).managementFont(.metric).monospacedDigit().foregroundStyle(ManagerInfoPalette.gold)
            Text(unit).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(ManagerInfoPalette.canvas)
            .accessibilityElement(children: .combine)
    }
    private func detailLabel(_ title: String) -> some View {
        Text(title).managementFont(.label).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
    private func fatigueMeter(_ fatigue: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("피로").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                Spacer(minLength: 8)
                Text("\(fatigue) / 100").managementFont(.label).monospacedDigit()
            }
            ProgressView(value: Double(fatigue), total: 100).tint(ManagerInfoPalette.gold)
                .accessibilityHidden(true)
        }.accessibilityElement(children: .combine)
    }
    private func focusSymbol(_ focus: ManagerTrainingTeamFocus) -> String {
        switch focus {
        case .rest: "bed.double.fill"
        case .balanced: "circle.grid.2x2.fill"
        case .skills: "scope"
        case .fielding: "shield.fill"
        case .conditioning: "figure.run"
        }
    }

    private var planControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(dirty ? "수정 중인 초안" : (world.training == nil ? "시작할 계획" : "저장된 계획"))
                .managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                .accessibilityIdentifier("managerTrainingPlanStatus").accessibilityValue(qa(identityValues))
            Button { editor = .team } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Image(systemName: focusSymbol(draft.focus)).font(.title2)
                            .foregroundStyle(ManagerInfoPalette.gold).frame(width: 32).accessibilityHidden(true)
                        Text("팀 기본 · " + focusLabel(draft.focus)).managementFont(.label)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }
                    Text("눌러 변경 · 개인 예외는 아래 선수에서 선택").managementFont(.helper)
                        .foregroundStyle(ManagerInfoPalette.muted)
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain).background(ManagerInfoPalette.canvas)
                .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1)).disabled(locked || saving)
                .accessibilityIdentifier("managerTrainingTeamPlan").id("managerTrainingTeamPlan")
                .accessibilityFocused($focused, equals: "managerTrainingTeamPlan")
            if let failure, intent?.clubAI == nil {
                Text("훈련 계획 저장 실패\n" + failure).managementFont(.body)
                    .foregroundStyle(ManagerInfoPalette.gold).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerTrainingError")
            }
            if let notice {
                Text(notice).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerTrainingNotice")
            }
            Button(saveTitle, action: save).buttonStyle(ManagementButtonStyle()).disabled(!canSave)
                .accessibilityIdentifier("managerTrainingSave").accessibilityValue(qa(identityValues))
            Button("최신 저장 자료 불러오기") { if dirty { reloading = true } else { reload() } }
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(saving)
                .accessibilityIdentifier("managerTrainingReload")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private var saveTitle: String {
        if intent != nil && intent?.clubAI == nil && failure != nil { return "같은 계획 다시 저장" }
        return world.training == nil ? "훈련 운영 시작·계획 저장" : "계획 저장"
    }

    private var settlementSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("정산과 예상").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
            if let day = world.training?.days.last {
                HStack(alignment: .firstTextBaseline) {
                    Text("최근 정산 · " + day.date).managementFont(.label)
                        .accessibilityIdentifier("managerTrainingLastDay")
                        .accessibilityValue(qa(["date": day.date, "players": String(day.players.count), "revision": String(day.resultRevision)]))
                    Spacer(minLength: 8)
                    Text("반영 완료").managementFont(.helper).foregroundStyle(ManagerInfoPalette.gold)
                }
            } else {
                Text("아직 반영된 정산 없음").managementFont(.label)
                    .accessibilityIdentifier("managerTrainingNoDay")
            }
            if let previewFailure {
                Text("오늘 예상 확인 불가 · " + previewFailure).managementFont(.helper)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerTrainingPreviewError")
            } else if world.training != nil {
                Text("오늘 예상 · 저장 계획 기준 / 아직 미반영")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerTrainingPreviewInfo")
            }
            DisclosureGroup(isExpanded: $showingSettlementDetails) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("최근 정산은 이미 반영된 결과입니다. 선수의 변화 토글에서 실제 변화와 저장 계획 기준의 오늘 예상을 비교할 수 있습니다.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                    if let receipts = world.training?.receipts {
                        ForEach(Array(receipts.reversed())) { receipt in
                            HStack(alignment: .top, spacing: 12) {
                                Text(receipt.command.expectedGameDate).managementFont(.helper).monospacedDigit()
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("팀 기본 · " + focusLabel(receipt.command.plan.focus)).managementFont(.label)
                                    Text("개인 예외 \(receipt.command.plan.overrides.count)명").managementFont(.helper)
                                        .foregroundStyle(ManagerInfoPalette.muted)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding(.top, 8)
            } label: {
                detailLabel("정산 설명·저장 계획 이력")
                    .accessibilityIdentifier("managerTrainingSettlementToggle")
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private var clubAISection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "person.3.fill").foregroundStyle(ManagerInfoPalette.gold).accessibilityHidden(true)
                Text("타 구단 운영").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                    .accessibilityIdentifier("managerClubAIHeading").accessibilityValue(qa(clubAIValues))
            }
            if let adoption = world.training?.clubAI {
                Text("적용 중 · " + adoption.adoptedAt).managementFont(.label)
                    .accessibilityIdentifier("managerClubAIStatus")
                clubAILastDay
                clubAILatestLineup
            } else {
                Text("아직 적용하지 않았습니다.").managementFont(.label)
                    .accessibilityIdentifier("managerClubAIStatus")
                Text("다른 9개 구단의 훈련·휴식·기용을 자동 운영합니다.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if world.training == nil {
                    Text("현재 팀 계획의 훈련 운영도 함께 시작합니다.")
                        .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if dirty {
                    Text("먼저 우리 팀 계획을 저장하거나 초안을 버린 뒤 적용해 주세요.")
                        .managementFont(.helper).foregroundStyle(ManagerInfoPalette.gold)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerClubAIDirtyNotice")
                }
                if let failure, intent?.clubAI != nil {
                    Text("타 구단 AI 적용 실패\n" + failure).managementFont(.body)
                        .foregroundStyle(ManagerInfoPalette.gold).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("managerClubAIError")
                }
                Button(intent?.clubAI != nil && failure != nil ? "같은 요청으로 다시 적용" : "타 구단 AI 적용", action: enableClubAI)
                    .buttonStyle(ManagementButtonStyle()).disabled(!canEnableClubAI)
                    .accessibilityIdentifier("managerClubAIEnable").accessibilityValue(qa(clubAIValues))
            }
            DisclosureGroup(isExpanded: $showingClubAIDetails) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("적용한 날부터 다른 9개 구단에 사용합니다. 이전 기록과 우리 팀의 확정 편성은 바꾸지 않습니다. 이 버튼만으로 선수 수치나 날짜를 진행하지 않습니다.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                    clubAIPolicy
                    Text("출전일의 휴식에는 미출전 추가 회복을 적용하지 않습니다. 기용은 경기 시작 때 저장하며 재열기로 다시 판단하지 않습니다.")
                        .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 8)
            } label: {
                detailLabel("운영 기준 자세히")
                    .accessibilityIdentifier("managerClubAIDetailsToggle")
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private var clubAIPolicy: some View {
        Text("훈련·휴식 · 당일 경기 부담을 더한 피로가 40 이상이면 휴식, 미만이면 역할별 균형 훈련\n야수 기용 · 수비 능력 우선, DH·타순은 피로를 반영한 타격값\n선발 · 예정 선발 피로가 40을 넘으면 순환 중 첫 40 이하 투수, 없으면 예정 유지")
            .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerClubAIPolicy")
    }

    @ViewBuilder private var clubAILastDay: some View {
        if let day = world.training?.days.last(where: { $0.clubAIVersion != nil }) {
            let rows = day.players.filter { $0.aiReason != nil }
            let trained = rows.filter { $0.aiReason == .balanced }.count
            let resting = rows.filter { $0.aiReason == .recovery }.count
            VStack(alignment: .leading, spacing: 8) {
                Text("최근 정산 · " + day.date).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                LazyVGrid(columns: summaryColumns, spacing: 8) {
                    metric("균형 훈련", value: String(trained), unit: "명")
                    metric("피로 회복", value: String(resting), unit: "명")
                }
            }.accessibilityElement(children: .combine).accessibilityIdentifier("managerClubAILastDay")
                .accessibilityValue(qa(["date": day.date, "players": String(rows.count), "trained": String(trained),
                                        "resting": String(resting), "revision": String(day.resultRevision)]))
        } else {
            Text("타 구단 정산 대기").managementFont(.helper)
                .foregroundStyle(ManagerInfoPalette.muted).accessibilityIdentifier("managerClubAINoDay")
        }
    }

    @ViewBuilder private var clubAILatestLineup: some View {
        if let match = world.play?.matches.last(where: {
            $0.game.fixture.includes(world.controlledClubID) && $0.clubAIDecisions?.isEmpty == false
        }), let decision = match.clubAIDecisions?.first {
            let team = match.game.home.teamID == decision.teamID ? match.game.home : match.game.away
            let starter = team.players.first { $0.id == decision.starterID }
            VStack(alignment: .leading, spacing: 6) {
                Text("최근 기용 · " + match.game.fixture.date).managementFont(.label)
                HStack(spacing: 10) {
                    if let club = ClubIdentity.resolve(teamID: decision.teamID) {
                        Image(club.asset).resizable().interpolation(.none).scaledToFit()
                            .frame(width: 32, height: 32).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ClubIdentity.resolve(teamID: decision.teamID)?.name ?? decision.teamID).managementFont(.label)
                        if let starter { Text("선발 #\(starter.number) " + starter.name).managementFont(.helper) }
                    }
                }
                Text(decision.starterReason.label).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            }.accessibilityIdentifier("managerClubAILatestLineup")
                .accessibilityValue(qa(["fixtureID": match.game.fixture.id.uuidString, "teamID": decision.teamID,
                                        "scheduledStarterID": decision.scheduledStarterID.uuidString,
                                        "starterID": decision.starterID.uuidString, "batters": String(decision.battingValues.count),
                                        "starterReason": decision.starterReason.rawValue,
                                        "decisionFingerprint": fingerprint(decision)]))
        } else {
            Text("AI 기용 기록 대기").managementFont(.helper)
                .foregroundStyle(ManagerInfoPalette.muted).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerClubAINoLineup")
        }
    }

    private var rosterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("선수별 계획과 상태").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
            HStack(spacing: 8) {
                roleButton(.batter, label: "야수 14명")
                roleButton(.pitcher, label: "투수 12명")
            }
            ForEach(roster.filter { $0.role == selectedRole }) { player in playerRow(player) }
        }
    }

    private func roleButton(_ role: PlayerRole, label: String) -> some View {
        Button(label) { selectedRole = role }
            .buttonStyle(ManagementButtonStyle(variant: .secondary, selected: selectedRole == role))
            .accessibilityIdentifier("managerTrainingRole-" + role.rawValue)
            .accessibilityAddTraits(selectedRole == role ? [.isSelected] : [])
    }

    private func playerRow(_ player: ManagerWorldPlayer) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { editor = .player(player.id) } label: {
                VStack(alignment: .leading, spacing: 10) {
                    ManagerInfoPlayerIdentity(player: player, gameDate: world.gameDate)
                    HStack(spacing: 8) {
                        Image(systemName: isResting(player) ? "bed.double.fill" : "scope")
                            .accessibilityHidden(true)
                        Text(assignment(player, plan: draft)).managementFont(.label)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }.foregroundStyle(ManagerInfoPalette.gold)
                    fatigueMeter(player.fatigue)
                }.fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityIdentifier("managerTrainingPlayer-" + player.id.uuidString)
                .accessibilityValue(qa(playerValues(player))).id("managerTrainingPlayer-" + player.id.uuidString)
                .accessibilityFocused($focused, equals: "managerTrainingPlayer-" + player.id.uuidString)
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 12) {
                    Text("컨디션 \(100 - player.fatigue) · 현재 피로 기준").managementFont(.helper)
                        .foregroundStyle(ManagerInfoPalette.muted)
                    abilitySummary(player)
                    playerSettlement(player)
                }.padding(.top, 8)
            } label: {
                detailLabel("능력·최근 변화·오늘 예상")
                    .accessibilityIdentifier("managerTrainingPlayerDetails-" + player.id.uuidString)
            }.padding(.horizontal, 12).padding(.bottom, 4)
        }.background(ManagerInfoPalette.panel)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
    }

    private func abilitySummary(_ player: ManagerWorldPlayer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ManagerTrainingAbility.allowed(for: player.role), id: \.rawValue) { ability in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(ability.label).managementFont(.helper)
                        Spacer(minLength: 8)
                        Text(ManagerInfoDisplay.number(ability.value(in: player.abilities)))
                            .managementFont(.label).monospacedDigit().foregroundStyle(ManagerInfoPalette.gold)
                    }
                    ProgressView(value: ability.value(in: player.abilities), total: 100)
                        .tint(ManagerInfoPalette.gold).accessibilityHidden(true)
                }.accessibilityElement(children: .combine)
                    .accessibilityIdentifier("managerTrainingAbilityValue-" + ability.rawValue)
            }
        }
    }

    private func editorView(_ request: Editor) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch request {
                    case .team: teamEditor
                    case .player(let id):
                        if let player = roster.first(where: { $0.id == id }) { playerEditor(player) }
                        else { Text("선수를 현재 명단에서 확인할 수 없습니다.").managementFont(.body) }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }.accessibilityIdentifier("managerTrainingEditorScroll")
                .background(ManagerInfoPalette.canvas)
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { editor = nil }.accessibilityIdentifier("managerTrainingCloseEditor")
                } }
                .toolbarBackground(ManagerInfoPalette.canvas, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }.foregroundStyle(ManagerInfoPalette.ink).tint(ManagerInfoPalette.gold).preferredColorScheme(.dark)
            .background(ManagerInfoPalette.canvas.ignoresSafeArea())
    }

    private var teamEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("팀 기본 계획").managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
            Text("개인 예외가 없는 선수에게 적용합니다. 선택은 초안에만 반영되며 ‘계획 저장’ 전에는 기존 계획이 유지됩니다.")
                .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            ForEach(ManagerTrainingTeamFocus.allCases, id: \.rawValue) { focus in
                option(title: focusLabel(focus), explanation: focusExplanation(focus), selected: draft.focus == focus,
                       identifier: "managerTrainingTeamFocus-" + focus.rawValue) {
                    changeDraft { $0.focus = focus }; editor = nil
                }
            }
        }
    }

    private func playerEditor(_ player: ManagerWorldPlayer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ManagerInfoPlayerIdentity(player: player, gameDate: world.gameDate)
            Text("현재 피로 \(player.fatigue) · 컨디션 \(100 - player.fatigue)").managementFont(.label)
                .accessibilityIdentifier("managerTrainingPlayerDetail").accessibilityValue(qa(playerValues(player)))
            playerPlanOptions(player)
            Text("현재 원능력").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
            abilitySummary(player)
            playerSettlement(player)
        }
    }

    private func playerPlanOptions(_ player: ManagerWorldPlayer) -> some View {
        let current = draft.overrides.first { $0.playerID == player.id }
        return VStack(alignment: .leading, spacing: 12) {
            Text("개인 계획 초안").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
            Text("선택은 초안에만 반영됩니다. 휴식은 훈련·성장 없이 회복하며 실제 출전일에는 추가 휴식 회복이 없습니다.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            option(title: "팀 기본 따르기", explanation: focusLabel(draft.focus), selected: current == nil,
                   identifier: "managerTrainingInherit") { setOverride(player, ability: nil, inherit: true); editor = nil }
            option(title: "휴식", explanation: "훈련 부담·성장 없음", selected: current != nil && current?.ability == nil,
                   identifier: "managerTrainingRest") { setOverride(player, ability: nil); editor = nil }
            ForEach(ManagerTrainingAbility.allowed(for: player.role), id: \.rawValue) { ability in
                option(title: ability.label + " 집중", explanation: "현재 " + decimal(ability.value(in: player.abilities)) + " · 하루 성장 총량을 이 능력에 누적",
                       selected: current?.ability == ability, identifier: "managerTrainingFocus-" + ability.rawValue) {
                    setOverride(player, ability: ability); editor = nil
                }
            }
        }
    }

    @ViewBuilder private func playerSettlement(_ player: ManagerWorldPlayer) -> some View {
        if let day = world.training?.days.last, let result = day.players.first(where: { $0.playerID == player.id }) {
            VStack(alignment: .leading, spacing: 6) {
                Text(day.date + " · 반영된 결과").managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
                resultText(result)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
                .accessibilityIdentifier("managerTrainingPlayerLastResult")
        }
        if let result = preview.first(where: { $0.playerID == player.id }) {
            VStack(alignment: .leading, spacing: 6) {
                Text(world.gameDate + " · 저장 계획 기준 미반영 예상").managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
                resultText(result)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
                .accessibilityIdentifier("managerTrainingPlayerPreview")
        }
    }

    private func resultText(_ result: ManagerTrainingPlayerResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("피로").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                Text("\(result.beforeFatigue) → \(result.afterFatigue)").managementFont(.metric).monospacedDigit()
                    .foregroundStyle(ManagerInfoPalette.gold)
            }
            if let growth = result.coachGrowthPercent {
                Text("코치 성장 보정 +\(growth)%").managementFont(.helper).foregroundStyle(ManagerInfoPalette.gold)
                    .accessibilityIdentifier("managerTrainingCoachGrowthResult")
            }
            if let recovery = result.coachRecovery {
                Text("코치 지원 · 선수 추가 회복 \(recovery)점").managementFont(.helper).foregroundStyle(ManagerInfoPalette.gold)
                    .accessibilityIdentifier("managerTrainingCoachRecoveryResult")
            }
            if result.changes.isEmpty {
                Text("능력 성장 없음").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            } else {
                ForEach(result.changes, id: \.ability.rawValue) { change in
                    HStack(alignment: .firstTextBaseline) {
                        Text(change.ability.label).managementFont(.label)
                        Spacer(minLength: 8)
                        Text("+" + decimal(change.after - change.before)).managementFont(.label).monospacedDigit()
                            .foregroundStyle(ManagerInfoPalette.gold)
                    }
                }
            }
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Text("경기 부담 +\(result.gameCost) · 훈련 +\(result.trainingCost) · 회복 −\(result.recovery)")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                    ForEach(result.changes, id: \.ability.rawValue) { change in
                        Text(change.ability.label + " " + decimal(change.before) + " → " + decimal(change.after))
                            .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.top, 6)
            } label: { detailLabel("변화 근거") }
        }
    }

    private func option(title: String, explanation: String, selected: Bool, identifier: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title + (selected ? " · 선택" : "")).managementFont(.label)
                Text(explanation).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            }.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12).contentShape(Rectangle())
        }.buttonStyle(.plain).background(ManagerInfoPalette.panel)
            .overlay(Rectangle().strokeBorder(selected ? ManagerInfoPalette.gold : ManagerInfoPalette.rule, lineWidth: selected ? 2 : 1))
            .disabled(locked || saving).accessibilityIdentifier(identifier).accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func changeDraft(_ change: (inout ManagerTrainingPlan) -> Void) {
        change(&draft); intent = nil; failure = nil; notice = nil
    }

    private func setOverride(_ player: ManagerWorldPlayer, ability: ManagerTrainingAbility?, inherit: Bool = false) {
        changeDraft { plan in
            plan.overrides.removeAll { $0.playerID == player.id }
            if !inherit { plan.overrides.append(ManagerTrainingOverride(playerID: player.id, ability: ability)) }
            let order = Dictionary(uniqueKeysWithValues: roster.enumerated().map { ($0.element.id, $0.offset) })
            plan.overrides.sort { (order[$0.playerID] ?? Int.max) < (order[$1.playerID] ?? Int.max) }
        }
    }

    private func save() {
        guard canSave else { return }
        let command = intent ?? ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, plan: draft)
        persist(command)
    }

    private func enableClubAI() {
        guard canEnableClubAI else { return }
        let command = intent ?? ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, plan: baseline, clubAI: .v1)
        persist(command)
    }

    private func persist(_ command: ManagerSaveTrainingPlanCommand) {
        intent = command; lastCommandID = command.id; saving = true
        defer { saving = false }
        do {
            let saved = try ManagerWorldStore(profileURL: profileURL, write: write).saveTrainingPlan(command, for: career)
            world = saved; draft = saved.training?.plan ?? draft; baseline = draft; failure = nil; intent = nil
            notice = command.clubAI == nil ? "계획을 저장했습니다. 능력과 피로는 날짜를 넘길 때 정산합니다."
                : "타 구단 AI를 적용했습니다. 기존 선수 상태와 경기·날짜는 그대로입니다."
            refreshPreview(); onChange(saved)
        } catch { failure = error.localizedDescription; notice = nil }
    }

    private func reload() {
        do {
            guard let saved = try ManagerWorldStore(profileURL: profileURL, write: write).load(for: career) else { throw ManagerWorldError.missingWorld }
            world = saved; draft = saved.training?.plan ?? ManagerTrainingPlan(); baseline = draft
            intent = nil; lastCommandID = nil; failure = nil; notice = nil
            refreshPreview(); onChange(saved)
        } catch { failure = error.localizedDescription; notice = nil }
    }

    private func refreshPreview() {
        do { preview = try ManagerTrainingRules.preview(in: world); previewFailure = nil }
        catch { preview = []; previewFailure = error.localizedDescription }
    }

    private func assignment(_ player: ManagerWorldPlayer, plan: ManagerTrainingPlan) -> String {
        guard let override = plan.overrides.first(where: { $0.playerID == player.id }) else { return "팀 기본 · " + focusLabel(plan.focus) }
        return override.ability.map { $0.label + " 집중" } ?? "휴식"
    }

    private func focusLabel(_ focus: ManagerTrainingTeamFocus) -> String {
        switch focus { case .balanced: "균형"; case .skills: "기술"; case .fielding: "수비"; case .conditioning: "체력"; case .rest: "휴식" }
    }

    private func focusExplanation(_ focus: ManagerTrainingTeamFocus) -> String {
        switch focus {
        case .balanced: "야수 6개·투수 4개 능력에 성장 총량을 나눕니다."
        case .skills: "야수는 컨택·파워·선구안, 투수는 구속 평가·제구·구위에 나눕니다."
        case .fielding: "주력·수비·송구에 성장 총량을 나눕니다."
        case .conditioning: "야수는 주력, 투수는 지구력에 집중합니다."
        case .rest: "훈련·성장은 없고 경기 부담과 회복만 정산합니다."
        }
    }

    private func decimal(_ value: Double) -> String { String(format: "%.3f", value) }
    private func qa(_ values: [String: String]) -> String { ManagerInfoDisplay.qaValue(values) }
    private func fingerprint<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private var isQA: Bool {
        #if DEBUG
        return Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa" && ProcessInfo.processInfo.arguments.contains("-app-entry-verification")
        #else
        return false
        #endif
    }

    private var identityValues: [String: String] {
        guard isQA else { return [:] }
        return ["page": "training", "canvas": "102e42", "backdrop": "solid", "worldID": world.id.uuidString, "managerID": career.id.uuidString, "teamID": world.controlledClubID,
         "gameDate": world.gameDate, "revision": String(world.revision), "adoptedAt": world.training?.adoptedAt ?? "",
         "dayCount": String(world.training?.days.count ?? 0), "latestDate": world.training?.days.last?.date ?? "",
         "activeFixtureID": world.play?.activeMatch?.game.fixture.id.uuidString ?? "",
         "lastCommandID": lastCommandID?.uuidString ?? "", "planReceiptCount": String(world.training?.receipts.count ?? 0),
         "dirty": String(dirty), "adopted": String(world.training != nil), "focus": draft.focus.rawValue,
         "storedFocus": world.training?.plan.focus.rawValue ?? "", "overrideCount": String(draft.overrides.count),
         "worldFingerprint": fingerprint(world), "recordsFingerprint": fingerprint(world.play?.matches.map(\.game) ?? []),
         "draftFingerprint": fingerprint(draft)]
    }

    private var clubAIValues: [String: String] {
        guard isQA else { return [:] }
        var values = identityValues
        values["clubAIAdopted"] = String(world.training?.clubAI != nil)
        values["clubAIAdoptedAt"] = world.training?.clubAI?.adoptedAt ?? ""
        values["clubAICommandID"] = world.training?.clubAI?.commandID.uuidString ?? ""
        values["clubAIRotationTeams"] = String(world.training?.clubAI?.rotations.count ?? 0)
        values["playersFingerprint"] = fingerprint(world.players)
        values["preparationFingerprint"] = fingerprint(world.preparation)
        values["planFingerprint"] = fingerprint(world.training?.plan ?? ManagerTrainingPlan())
        values["clubAIFingerprint"] = fingerprint(world.training?.clubAI)
        values["clubAIDecisionsFingerprint"] = fingerprint(world.play?.matches.map(\.clubAIDecisions) ?? [])
        values["clubAIDecisionCount"] = String(world.play?.matches.reduce(0) { $0 + ($1.clubAIDecisions?.count ?? 0) } ?? 0)
        return values
    }

    private func playerValues(_ player: ManagerWorldPlayer) -> [String: String] {
        guard isQA else { return [:] }
        var values = ManagerInfoDisplay.identity(player, gameDate: world.gameDate)
        values["worldID"] = world.id.uuidString; values["revision"] = String(world.revision)
        values["condition"] = String(100 - player.fatigue); values["draftPlan"] = assignment(player, plan: draft)
        values["storedPlan"] = assignment(player, plan: world.training?.plan ?? ManagerTrainingPlan())
        let completedToday = world.play?.matches.filter { $0.completedRevision != nil && $0.game.fixture.date == world.gameDate } ?? []
        let events = completedToday.flatMap { $0.game.events }
        values["todayPA"] = String(events.filter { $0.batterID == player.id }.count)
        values["todayPitches"] = String(events.filter { $0.pitcherID == player.id }.reduce(0) { $0 + $1.pitches.count })
        for ability in ManagerTrainingAbility.allowed(for: player.role) {
            values["ability-" + ability.rawValue] = String(ability.value(in: player.abilities))
        }
        if let pending = preview.first(where: { $0.playerID == player.id }) {
            values["pendingGameCost"] = String(pending.gameCost); values["pendingAfterFatigue"] = String(pending.afterFatigue)
        }
        if let latest = world.training?.days.last?.players.first(where: { $0.playerID == player.id }) {
            values["lastBeforeFatigue"] = String(latest.beforeFatigue); values["lastAfterFatigue"] = String(latest.afterFatigue)
            values["lastCoachGrowthPercent"] = latest.coachGrowthPercent.map(String.init)
            values["lastCoachRecovery"] = latest.coachRecovery.map(String.init)
        }
        return values
    }
}
