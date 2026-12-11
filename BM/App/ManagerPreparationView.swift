import SwiftUI

/// Editing a draft never changes the world. Only the two explicit commands below write it.
@MainActor struct ManagerPreparationView: View {
    let career: ManagerCareer
    let profileURL: URL
    let write: ManagerWorldStore.Write
    let onChange: (ManagerWorld) -> Void
    let onClose: () -> Void
    let onStart: (ManagerWorldFixture) -> String?
    @State private var startFailure: String?
    @State private var world: ManagerWorld
    @State private var draft: Draft
    @State private var baseline: Draft
    @State private var picker: CandidateRequest?
    @State private var showingTactics = false
    @State private var saveIntent: ManagerSaveLineupCommand?
    @State private var confirmIntent: ManagerConfirmLineupCommand?
    @State private var lastCommandID: UUID?
    @State private var failure: String?
    @State private var notice: String?
    @State private var replacing = false
    @State private var discarding = false
    @State private var reloading = false
    @State private var loadingDefaults = false
    @AccessibilityFocusState private var focused: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private let ink = ManagerInfoPalette.ink
    private let gold = ManagerInfoPalette.gold
    private let panel = ManagerInfoPalette.panel

    init(career: ManagerCareer, profileURL: URL, initialWorld: ManagerWorld,
         write: @escaping ManagerWorldStore.Write = { try $0.write(to: $1, options: .atomic) },
         onChange: @escaping (ManagerWorld) -> Void, onClose: @escaping () -> Void,
         onStart: @escaping (ManagerWorldFixture) -> String?) {
        self.career = career; self.profileURL = profileURL; self.write = write
        self.onChange = onChange; self.onClose = onClose; self.onStart = onStart
        let initial = Draft(world: initialWorld)
        _world = State(initialValue: initialWorld)
        _draft = State(initialValue: initial)
        _baseline = State(initialValue: initial)
    }

    private struct Draft: Equatable {
        var batting: [UUID?] = Array(repeating: nil, count: 9)
        var defense: [String: UUID] = [:]
        var rotation: [UUID?] = Array(repeating: nil, count: 5)
        var starter: UUID?

        init() { }
        init(world: ManagerWorld) {
            let confirmed = world.preparation?.confirmations.first { $0.fixtureID == world.nextFixture?.id }
            if let lineup = confirmed?.lineup ?? world.preparation?.defaults?.lineup { apply(lineup) }
            starter = confirmed?.starterID
        }
        mutating func apply(_ lineup: ManagerLineup) {
            batting = (0..<9).map { lineup.battingOrder.indices.contains($0) ? lineup.battingOrder[$0] : nil }
            defense = lineup.defense
            rotation = (0..<5).map { lineup.rotation.indices.contains($0) ? lineup.rotation[$0] : nil }
        }
        var lineup: ManagerLineup {
            ManagerLineup(battingOrder: batting.compactMap { $0 }, defense: defense,
                          rotation: rotation.compactMap { $0 })
        }
        var hasAssignments: Bool { batting.contains { $0 != nil } || !defense.isEmpty || rotation.contains { $0 != nil } }
    }

    private enum CandidateRequest: Identifiable {
        case batting(Int), defense(FieldPosition), rotation(Int), starter
        var id: String {
            switch self {
            case .batting(let index): "managerBatting-\(index)"
            case .defense(let position): "managerDefense-" + position.rawValue
            case .rotation(let index): "managerRotation-\(index)"
            case .starter: "managerLineupStarter"
            }
        }
        var title: String {
            switch self {
            case .batting(let index): "\(index + 1)번 타자 선택"
            case .defense(let position): position.label + " 선택"
            case .rotation(let index): "선발진 \(index + 1)순번 선택"
            case .starter: "이번 경기 선발 선택"
            }
        }
    }

    private var roster: [ManagerWorldPlayer] { world.roster(world.controlledClubID) }
    private var issues: [String] { ManagerLineupRules.issues(draft.lineup, in: world) }
    private var legalStarter: Bool { draft.starter.map { draft.rotation.contains($0) } ?? false }
    private var dirty: Bool { draft != baseline }
    private var preparationLocked: Bool {
        world.nextFixture.map { world.play?.match(fixtureID: $0.id) != nil } ?? false
    }
    private var nextStarter: ManagerWorldPlayer? {
        if let savedID = world.play?.nextStarters[world.controlledClubID] {
            return roster.first { $0.id == savedID }
        }
        guard draft.rotation.compactMap({ $0 }).count == 5, Set(draft.rotation.compactMap { $0 }).count == 5 else { return nil }
        guard let id = world.nextRotationStarter(in: draft.lineup, teamID: world.controlledClubID) else { return nil }
        return roster.first { $0.id == id }
    }
    private var defaultsMatch: Bool { world.preparation?.defaults?.lineup == draft.lineup }
    private var confirmationMatches: Bool {
        world.preparation?.confirmations.contains {
            $0.fixtureID == world.nextFixture?.id && $0.lineup == draft.lineup && $0.starterID == draft.starter
        } ?? false
    }
    private var sourceLabel: String {
        if confirmationMatches { return "현재 경기 확정본" }
        if defaultsMatch && draft.starter == nil { return "저장 기본 편성" }
        return draft.hasAssignments || draft.starter != nil ? "수정 초안" : "빈 초안"
    }
    private var designatedHitter: UUID? {
        let order = draft.batting.compactMap { $0 }, battingIDs = Set(order)
        let fielders = Set(draft.defense.values)
        guard order.count == 9, battingIDs.count == 9,
              battingIDs.isSubset(of: Set(roster.filter { $0.role == .batter }.map(\.id))),
              draft.defense.count == 8, fielders.count == 8,
              Set(draft.defense.keys) == Set(FieldPosition.allCases.map(\.rawValue)),
              fielders.isSubset(of: battingIDs),
              FieldPosition.allCases.allSatisfy({ position in
                  guard let id = draft.defense[position.rawValue], let candidate = player(id) else { return false }
                  return candidate.role == .batter && candidate.position == position.rawValue
              }) else { return nil }
        return order.first { !fielders.contains($0) }
    }

    var body: some View {
        let lastStartFatigue = ManagerLineupCondition.previousFatigueByPlayer(in: world)
        return GeometryReader { viewport in
            VStack(spacing: 0) {
                header(width: viewport.size.width)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        fixtureSummary
                        if let fixture = world.nextFixture {
                            fixtureTacticsCard(fixture).disabled(preparationLocked || world.play?.activeMatch != nil)
                        }
                        proposal.disabled(preparationLocked)
                        battingSection(lastStartFatigue).disabled(preparationLocked)
                        defenseSection(lastStartFatigue).disabled(preparationLocked)
                        rotationSection(lastStartFatigue).disabled(preparationLocked)
                        starterSection(lastStartFatigue).disabled(preparationLocked)
                        reserves
                        validation
                    }
                    .padding(viewport.size.width < 350 ? 12 : 16)
                    .frame(width: viewport.size.width, alignment: .leading)
                }
                .frame(width: viewport.size.width)
                .accessibilityIdentifier("managerPreparationScroll")
                footer(width: viewport.size.width)
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
        }
        .foregroundStyle(ink).tint(gold).preferredColorScheme(.dark)
        .background(ManagerInfoPalette.canvas.ignoresSafeArea())
        .onChange(of: draft) { _, _ in invalidateChangedIntents(); failure = nil; notice = nil; startFailure = nil }
        .fullScreenCover(isPresented: $showingTactics) {
            if let fixture = world.nextFixture {
                ManagerTacticsSetupView(career: career, store: ManagerWorldStore(profileURL: profileURL, write: write),
                    world: world, fixture: fixture, onChange: { saved in
                        world = saved; onChange(saved); invalidateChangedIntents()
                    }, onClose: { showingTactics = false })
            }
        }
        .sheet(item: $picker) { request in candidateSheet(request, lastStartFatigue: lastStartFatigue) }
        .managementAlert("현재 초안을 제안으로 바꿀까요?", isPresented: $replacing, kind: .confirmation,
                         identifier: "managerLineupReplaceDialog") {
            Button("제안으로 바꾸기", action: applySuggestion).accessibilityIdentifier("managerLineupReplace")
            Button("계속 편집", role: .cancel) { }.accessibilityIdentifier("managerLineupKeepEditing")
        } message: { Text("지금 편집한 초안만 바뀝니다. 저장된 기본 편성과 경기 확정은 바뀌지 않습니다.") }
        .managementAlert("저장하지 않은 초안을 닫을까요?", isPresented: $discarding, kind: .confirmation,
                         identifier: "managerLineupDiscardDialog") {
            Button("초안 버리기", role: .destructive, action: onClose).accessibilityIdentifier("managerLineupDiscard")
            Button("계속 편집", role: .cancel) { }.accessibilityIdentifier("managerLineupKeepEditing")
        } message: { Text("마지막으로 저장하거나 확정한 편성은 그대로 남습니다.") }
        .managementAlert("최신 저장 편성을 불러올까요?", isPresented: $reloading, kind: .confirmation,
                         identifier: "managerLineupReloadDialog") {
            Button("최신 자료 불러오기", action: reload).accessibilityIdentifier("managerLineupConfirmReload")
            Button("계속 편집", role: .cancel) { }.accessibilityIdentifier("managerLineupKeepEditing")
        } message: { Text("현재 초안 대신 이 경기의 확정 편성 또는 저장된 기본 편성을 불러옵니다.") }
        .managementAlert("현재 초안을 기본 편성으로 바꿀까요?", isPresented: $loadingDefaults, kind: .confirmation,
                         identifier: "managerLineupLoadDefaultsDialog") {
            Button("기본 편성 불러오기", action: loadDefaults).accessibilityIdentifier("managerLineupConfirmLoadDefaults")
            Button("계속 편집", role: .cancel) { }.accessibilityIdentifier("managerLineupKeepEditing")
        } message: { Text("초안만 저장된 기본 편성으로 바꿉니다. 이번 경기 확정본은 새로 확정하기 전까지 그대로 남습니다.") }
    }

    private func header(width: CGFloat) -> some View {
        HStack {
            Button { if dirty { discarding = true } else { onClose() } } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left").foregroundStyle(gold).accessibilityHidden(true)
                    EntryBrand(width: min(155, width * 0.45), proportion: 1).accessibilityHidden(true)
                }.frame(minHeight: 44).padding(.trailing, 8).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("베이스볼 로드").accessibilityHint("라커룸으로 이동")
                .accessibilityIdentifier("managerWorldReturn")
            Spacer()
        }.padding(.horizontal, 12).padding(.vertical, 4)
            .frame(width: width).background(ManagerInfoPalette.canvas)
    }

    private func fixtureTacticsCard(_ fixture: ManagerWorldFixture) -> some View {
        let state = world.preparation
        let selected = state?.fixtureTactics(fixture.id)?.plan
        let plan = selected ?? state?.teamTacticsPlan ?? .balanced
        let scope = state?.defaultPreset().map { "전술 · 팀 기본 \($0.label)" } ?? "전술 · 팀 기본 사용"
        return VStack(alignment: .leading, spacing: 8) {
            Text("경기 시작 시 적용").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            Text(selected == nil ? scope : "전술 · 이번 경기만")
                .managementFont(.label).foregroundStyle(gold).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerPreparationTacticsScope")
            Text(ManagerTacticsDisplay.summary(plan)).managementFont(.helper)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup {
                ManagerAlignmentDiagram(alignment: plan.alignment, placements: plan.fieldingPlacements).padding(.top, 6)
            } label: {
                Text("시작 수비 위치 보기").managementFont(.label).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("managerPreparationFieldPreview")
            }
            Button("이번 경기 전술") { showingTactics = true }
                .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                .accessibilityIdentifier("managerPreparationTactics")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private var fixtureSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("경기 준비").managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("managerPreparationHeading")
                .accessibilityValue(qaValue("{\"page\":\"prepare\",\"canvas\":\"102e42\",\"backdrop\":\"solid\"}"))
            Text("진행일 \(world.gameDate)").managementFont(.label)
                .accessibilityIdentifier("managerPreparationIdentity")
                .accessibilityValue(qaValue(world.id.uuidString + "/" + String(world.revision)))
            Text("초안 기준 · " + sourceLabel).managementFont(.label).foregroundStyle(gold)
                .accessibilityIdentifier("managerLineupSource")
            if let fixture = world.nextFixture {
                Text(fixture.date + " · " + clubName(fixture.homeID) + "(홈) / " + clubName(fixture.awayID) + "(원정)")
                    .managementFont(.sectionTitle).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerPreparedFixture").accessibilityValue(qaValue(fixture.id.uuidString))
                if let confirmed = world.preparation?.confirmations.first(where: { $0.fixtureID == fixture.id }) {
                    Text("확정 선발 · " + playerName(confirmed.starterID)).managementFont(.label).foregroundStyle(gold)
                        .accessibilityIdentifier("managerLineupConfirmed").accessibilityValue(qaValue(confirmed.starterID.uuidString))
                } else { Text("이번 경기 편성 미확정").managementFont(.label).accessibilityIdentifier("managerLineupUnconfirmed") }
            } else { Text("확정할 다음 경기가 없습니다.").managementFont(.body) }
            Text("DH 필수 · 수비 8명과 DH 1명 · 선발진 5명\n편성을 저장해도 날짜나 경기는 진행되지 않습니다.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            if preparationLocked {
                Text("이미 시작한 경기입니다. 저장된 출전 편성은 변경할 수 없습니다.")
                    .managementFont(.body).accessibilityIdentifier("managerLineupLocked")
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private var proposal: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("편성 제안") { if dirty && draft.hasAssignments { replacing = true } else { applySuggestion() } }
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerLineupSuggest")
            Text("요청할 때만 주 포지션과 수비 능력으로 수비를, 정확도로 타순을, 지구력으로 선발진을 제안합니다. 최적 편성은 아니며 선발 선택과 저장은 직접 해 주세요.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            if world.preparation?.defaults != nil {
                Button("기본 편성 불러오기") { if dirty { loadingDefaults = true } else { loadDefaults() } }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary))
                    .disabled(defaultsMatch && draft.starter == nil).accessibilityIdentifier("managerLineupLoadDefaults")
                Text("불러오기는 초안만 바꿉니다. 이미 확정한 경기 편성은 유지합니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(12).background(panel)
    }

    private func battingSection(_ lastStartFatigue: [UUID: Int]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("타순 · 야수 9명")
            DisclosureGroup {
                Text("컨디션은 100에서 현재 피로를 뺀 값입니다. 화살표는 지난 공식 경기 시작 시점보다 회복·유지·하락했는지 표시합니다. 비교 기록이 없으면 현재 상태만 표시합니다.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 5)
            } label: {
                Text("컨디션 기준").managementFont(.label).frame(minHeight: 44, alignment: .leading)
            }.accessibilityIdentifier("managerLineupConditionLegend")
            ForEach(0..<9, id: \.self) { index in
                VStack(spacing: 8) {
                    assignment(.batting(index), selected: draft.batting[index], subtitle: "야수만 선택",
                               lastStartFatigue: lastStartFatigue)
                    HStack(spacing: 8) {
                        Button("위로") { moveBatter(at: index, by: -1) }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true)).disabled(index == 0)
                            .accessibilityLabel("\(index + 1)번 타자 한 칸 위로").accessibilityIdentifier("managerBattingUp-\(index)")
                        Button("아래로") { moveBatter(at: index, by: 1) }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true)).disabled(index == 8)
                            .accessibilityLabel("\(index + 1)번 타자 한 칸 아래로").accessibilityIdentifier("managerBattingDown-\(index)")
                    }
                }
            }
            Text("DH · " + (designatedHitter.map(playerName) ?? "미정 · 타순과 수비 편성 후 확인"))
                .managementFont(.label).foregroundStyle(gold).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerLineupDH").accessibilityValue(qaValue(designatedHitter?.uuidString ?? ""))
        }.padding(12).background(panel)
    }

    private func defenseSection(_ lastStartFatigue: [UUID: Int]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("수비 · 주 포지션 8자리")
            Text("각 선수의 주 포지션만 사용할 수 있습니다. 수비 선수는 타순에도 포함해 주세요.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            ForEach(FieldPosition.allCases) { position in
                assignment(.defense(position), selected: draft.defense[position.rawValue], subtitle: "주 포지션 " + position.label,
                           lastStartFatigue: lastStartFatigue)
            }
        }.padding(12).background(panel)
    }

    private func rotationSection(_ lastStartFatigue: [UUID: Int]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("선발진 · 순서가 있는 5명")
            Text("다른 순번 4명은 불펜으로 넣지 않습니다. 경기 완료 결과가 저장되면 실제 등판한 선발의 다음 선수가 다음 순번 후보가 됩니다.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            ForEach(0..<5, id: \.self) { index in
                assignment(.rotation(index), selected: draft.rotation[index], subtitle: "투수만 선택",
                           lastStartFatigue: lastStartFatigue)
            }
        }.padding(12).background(panel)
    }

    private func starterSection(_ lastStartFatigue: [UUID: Int]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("이번 경기 선발")
            assignment(.starter, selected: draft.starter, subtitle: "선발진 5명 중 직접 선택", lastStartFatigue: lastStartFatigue)
                .disabled(draft.rotation.compactMap { $0 }.isEmpty)
            if let nextStarter {
                Text("다음 순번 후보 · " + playerName(nextStarter.id)).managementFont(.label).foregroundStyle(gold)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerLineupNextStarter")
                    .accessibilityValue(qaValue(nextStarter.id.uuidString))
                Button("다음 순번 선발 사용") {
                    if canUseNextStarter(nextStarter.id) { draft.starter = nextStarter.id }
                }.buttonStyle(ManagementButtonStyle(variant: .secondary))
                    .disabled(!canUseNextStarter(nextStarter.id)).accessibilityIdentifier("managerLineupUseNextStarter")
                if !draft.rotation.contains(nextStarter.id) {
                    Text("저장된 다음 순번 선수가 현재 선발진에 없습니다. 선발진에 추가하거나 이번 경기 선발을 직접 선택해 주세요.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                } else if !canUseNextStarter(nextStarter.id) {
                    Text("선발진 5명을 먼저 편성해 주세요. 이번 경기 선발을 직접 선택할 수도 있습니다.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("초안의 선발만 선택합니다. 이번 경기 확정은 별도로 눌러 주세요.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                }
            }
            if draft.starter != nil && !legalStarter {
                Text("선발진이 바뀌었습니다. 이번 경기 선발을 다시 선택해 주세요.")
                    .managementFont(.label).foregroundStyle(gold).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(12).background(panel)
    }

    private var reserves: some View {
        let batting = Set(draft.batting.compactMap { $0 }), rotation = Set(draft.rotation.compactMap { $0 })
        let bench = roster.filter { $0.role == .batter && !batting.contains($0.id) }
        let bullpen = roster.filter { $0.role == .pitcher && !rotation.contains($0.id) }
        return VStack(alignment: .leading, spacing: 10) {
            heading("벤치와 불펜")
            Text("벤치 \(bench.count)명 · 불펜 \(bullpen.count)명").managementFont(.label)
                .accessibilityIdentifier("managerLineupReserves")
            Text("벤치 · " + bench.map { playerName($0.id) }.joined(separator: ", ")).managementFont(.body)
                .accessibilityIdentifier("managerLineupBench")
            Text("불펜 · " + bullpen.map { playerName($0.id) }.joined(separator: ", ")).managementFont(.body)
                .accessibilityIdentifier("managerLineupBullpen")
        }.fixedSize(horizontal: false, vertical: true).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private var validation: some View {
        VStack(alignment: .leading, spacing: 8) {
            if issues.isEmpty {
                Text("편성 조건 충족").managementFont(.label).foregroundStyle(gold)
            } else {
                heading("편성 확인")
                ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in Text(issue).managementFont(.body) }
            }
            Button("최신 저장 자료 불러오기") { if dirty { reloading = true } else { reload() } }
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerLineupReload")
        }.fixedSize(horizontal: false, vertical: true).padding(12).background(panel)
    }

    private func footer(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure {
                Text(failure).managementFont(.label).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerLineupError").accessibilityValue(qaValue(lastCommandID?.uuidString ?? ""))
            } else if let notice {
                Text(notice).managementFont(.label).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerLineupStatus").accessibilityValue(qaValue(lastCommandID?.uuidString ?? ""))
            }
            if typeSize.isAccessibilitySize || width < 360 {
                VStack(spacing: 8) { saveButton; confirmButton }
            } else { HStack(alignment: .top, spacing: 8) { saveButton; confirmButton } }
            if confirmationMatches, !preparationLocked, failure == nil, confirmIntent == nil, saveIntent == nil,
               let fixture = world.nextFixture, fixture.date == world.gameDate,
               world.playableConfirmation(for: fixture.id) != nil {
                if let startFailure {
                    Text(startFailure).managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("managerLineupStartError")
                }
                Button(startFailure == nil ? "경기 시작" : "경기 시작 다시 시도") {
                    startFailure = onStart(fixture)
                }.buttonStyle(ManagementButtonStyle()).accessibilityIdentifier("managerLineupStartMatch")
            }
        }.padding(12).frame(width: width).background(ManagerInfoPalette.canvas)
    }

    private var saveButton: some View {
        Button(defaultsMatch ? "기본 편성 저장됨" : "기본 편성 저장", action: saveDefaults)
            .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!issues.isEmpty || defaultsMatch || preparationLocked)
            .accessibilityIdentifier("managerLineupSaveDefaults")
    }
    private var confirmButton: some View {
        Button(confirmationMatches ? "이번 경기 확정됨" : "이번 경기 확정", action: confirmFixture)
            .buttonStyle(ManagementButtonStyle()).disabled(!issues.isEmpty || !legalStarter || world.nextFixture == nil || confirmationMatches || preparationLocked)
            .accessibilityIdentifier("managerLineupConfirm")
    }

    private func heading(_ title: String) -> some View {
        Text(title).managementFont(.sectionTitle).foregroundStyle(gold).accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func assignment(_ request: CandidateRequest, selected: UUID?, subtitle: String,
                            lastStartFatigue: [UUID: Int]) -> some View {
        Button { picker = request } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(request.title.replacingOccurrences(of: " 선택", with: "")).managementFont(.label).foregroundStyle(gold)
                if let selected, let selectedPlayer = player(selected) {
                    let condition = ManagerLineupCondition(fatigue: selectedPlayer.fatigue,
                                                           previousFatigue: lastStartFatigue[selectedPlayer.id])
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            ManagerInfoPlayerIdentity(player: selectedPlayer, gameDate: world.gameDate)
                            conditionChip(condition)
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                ManagerInfoPlayerIdentity(player: selectedPlayer, gameDate: world.gameDate)
                                conditionChip(condition).fixedSize()
                            }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 8) {
                                ManagerInfoPlayerIdentity(player: selectedPlayer, gameDate: world.gameDate)
                                conditionChip(condition)
                            }
                        }
                    }
                } else {
                    Text("미지정 · 선택하기").managementFont(.sectionTitle)
                    Text(subtitle).managementFont(.helper)
                }
            }.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12).contentShape(Rectangle())
        }.buttonStyle(.plain).background(panel)
            .overlay(Rectangle().strokeBorder(Color(hex: 0xbd9362), lineWidth: 1))
            .accessibilityIdentifier(request.id).accessibilityValue(qaValue(selected?.uuidString ?? ""))
            .accessibilityFocused($focused, equals: request.id)
    }

    private func conditionChip(_ condition: ManagerLineupCondition) -> some View {
        let tone: Color = switch condition.status {
        case .fresh: Color(hex: 0x97d8bb)
        case .normal: Color(hex: 0xc2dbe8)
        case .caution: ManagerInfoPalette.gold
        case .rest, .strongRest: Color(hex: 0xf4a39c)
        }
        let change = condition.change
        let trend: String = if let change { change > 0 ? "지난 경기보다 \(change)점 회복"
            : change < 0 ? "지난 경기보다 \(-change)점 하락" : "지난 경기와 동일" }
        else { "지난 경기 비교 기록 없음" }
        return HStack(spacing: 4) {
            if let change {
                Image(systemName: change > 0 ? "arrow.up" : change < 0 ? "arrow.down" : "arrow.right")
                    .foregroundStyle(ManagerInfoPalette.ink).accessibilityHidden(true)
            }
            Text("\(condition.value)").monospacedDigit()
            Text(condition.status.rawValue).fixedSize(horizontal: false, vertical: true)
        }.managementFont(.helper).foregroundStyle(tone)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(tone.opacity(0.10)).overlay(Rectangle().strokeBorder(tone.opacity(0.60)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("컨디션 \(condition.value), \(condition.status.rawValue), " + trend)
    }

    private func candidateSheet(_ request: CandidateRequest, lastStartFatigue: [UUID: Int]) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(request.title).managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
                    Text(request.id.hasPrefix("managerDefense-") ? "현재 구단에서 이 주 포지션을 가진 야수입니다. 타순 포함 여부는 편성 확인에서 안내합니다." : "현재 구단의 실제 명단입니다. 다른 자리는 자동으로 바꾸지 않습니다.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                    ForEach(candidates(request)) { candidate in
                        Button { assign(candidate.id, to: request); picker = nil; focused = request.id } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ManagerInfoPlayerIdentity(player: candidate, gameDate: world.gameDate)
                                conditionChip(.init(fatigue: candidate.fatigue, previousFatigue: lastStartFatigue[candidate.id]))
                                Text(rawAbilities(candidate)).managementFont(.helper)
                                Text(currentAssignment(candidate)).managementFont(.helper)
                            }.fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12).contentShape(Rectangle())
                        }.buttonStyle(.plain).background(panel)
                            .accessibilityIdentifier("managerLineupCandidate-" + candidate.id.uuidString)
                    }
                    if candidates(request).isEmpty { Text("선택할 수 있는 선수가 없습니다.").managementFont(.body) }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }.accessibilityIdentifier("managerLineupCandidateScroll").background(ManagerInfoPalette.canvas)
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { picker = nil; focused = request.id }.accessibilityIdentifier("managerLineupCloseCandidates")
                } }
                .toolbarBackground(ManagerInfoPalette.canvas, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }.foregroundStyle(ink).tint(gold).preferredColorScheme(.dark)
            .background(ManagerInfoPalette.canvas.ignoresSafeArea())
    }

    private func candidates(_ request: CandidateRequest) -> [ManagerWorldPlayer] {
        switch request {
        case .batting: roster.filter { $0.role == .batter }
        case .defense(let position): roster.filter { $0.role == .batter && $0.position == position.rawValue }
        case .rotation: roster.filter { $0.role == .pitcher }
        case .starter:
            draft.rotation.compactMap { $0 }.reduce(into: [ManagerWorldPlayer]()) { result, id in
                if !result.contains(where: { $0.id == id }), let candidate = player(id) { result.append(candidate) }
            }
        }
    }

    private func assign(_ id: UUID, to request: CandidateRequest) {
        switch request {
        case .batting(let index): draft.batting[index] = id
        case .defense(let position): draft.defense[position.rawValue] = id
        case .rotation(let index): draft.rotation[index] = id
        case .starter: draft.starter = id
        }
    }

    private func applySuggestion() {
        draft.apply(ManagerLineupRules.suggest(in: world))
        // A proposal never picks today's starter, including when replacing an edited draft.
        draft.starter = nil
    }

    private func moveBatter(at index: Int, by offset: Int) {
        let destination = index + offset
        guard draft.batting.indices.contains(index), draft.batting.indices.contains(destination) else { return }
        draft.batting.swapAt(index, destination)
        focused = "managerBatting-\(destination)"
    }

    private func canUseNextStarter(_ id: UUID) -> Bool {
        let rotation = draft.rotation.compactMap { $0 }
        return rotation.count == 5 && Set(rotation).count == 5 && rotation.contains(id)
    }

    private func loadDefaults() {
        guard let saved = world.preparation?.defaults else { return }
        var replacement = Draft()
        replacement.apply(saved.lineup)
        draft = replacement
    }

    private func invalidateChangedIntents() {
        if let saveIntent, saveIntent.lineup != draft.lineup || saveIntent.expectedRevision != world.revision || saveIntent.expectedGameDate != world.gameDate {
            self.saveIntent = nil
        }
        if let confirmIntent, confirmIntent.lineup != draft.lineup || confirmIntent.starterID != draft.starter || confirmIntent.fixtureID != world.nextFixture?.id || confirmIntent.expectedRevision != world.revision || confirmIntent.expectedGameDate != world.gameDate {
            self.confirmIntent = nil
        }
    }

    private func saveDefaults() {
        guard issues.isEmpty, !defaultsMatch, !preparationLocked else { return }
        invalidateChangedIntents()
        let command = saveIntent ?? ManagerSaveLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, lineup: draft.lineup)
        saveIntent = command; lastCommandID = command.id
        do {
            let saved = try ManagerWorldStore(profileURL: profileURL, write: write).saveDefaults(command, for: career)
            accept(saved, savingDefaults: true, notice: "기본 편성을 저장했습니다. 이번 경기 선발과 확정은 별도로 선택해 주세요.")
        } catch { failure = "기본 편성 저장 실패\n" + error.localizedDescription; notice = nil }
    }

    private func confirmFixture() {
        guard issues.isEmpty, legalStarter, !confirmationMatches, !preparationLocked, let starter = draft.starter, let fixture = world.nextFixture else { return }
        invalidateChangedIntents()
        let command = confirmIntent ?? ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: draft.lineup, starterID: starter)
        confirmIntent = command; lastCommandID = command.id
        do {
            let saved = try ManagerWorldStore(profileURL: profileURL, write: write).confirmFixture(command, for: career)
            accept(saved, savingDefaults: false, notice: "이번 경기 편성을 확정했습니다. 경기는 진행하지 않았습니다.")
        } catch { failure = "경기 편성 확정 실패\n" + error.localizedDescription; notice = nil }
    }

    private func accept(_ saved: ManagerWorld, savingDefaults: Bool, notice: String) {
        world = saved; baseline = draft; failure = nil; self.notice = notice
        if savingDefaults {
            // Saving defaults does not persist a locally chosen fixture starter.
            baseline.starter = saved.preparation?.confirmations.first { $0.fixtureID == saved.nextFixture?.id }?.starterID
        }
        invalidateChangedIntents(); onChange(saved)
    }

    private func reload() {
        do {
            guard let saved = try ManagerWorldStore(profileURL: profileURL, write: write).load(for: career) else { throw ManagerWorldError.missingWorld }
            world = saved; draft = Draft(world: saved); baseline = draft
            saveIntent = nil; confirmIntent = nil; lastCommandID = nil; failure = nil; notice = nil; startFailure = nil
            onChange(saved)
        } catch { failure = error.localizedDescription; notice = nil }
    }

    private func player(_ id: UUID) -> ManagerWorldPlayer? { roster.first { $0.id == id } }
    private func playerName(_ id: UUID) -> String { player(id).map { "#\($0.number) \($0.name)" } ?? "명단에서 확인할 수 없는 선수" }
    private func rawAbilities(_ player: ManagerWorldPlayer) -> String {
        if player.role == .pitcher {
            return "지구력 \(number(player.abilities.stamina)) · 제구 \(number(player.abilities.control)) · 구위 \(number(player.abilities.stuff))"
        }
        return "수비 \(number(player.abilities.defense)) · 컨택 \(number(player.abilities.contact)) · 파워 \(number(player.abilities.power))"
    }
    private func currentAssignment(_ player: ManagerWorldPlayer) -> String {
        let slots = player.role == .batter ? draft.batting : draft.rotation
        let positions = slots.indices.filter { slots[$0] == player.id }.map { "\($0 + 1)" + (player.role == .batter ? "번" : "순번") }
        return (player.role == .batter ? "현재 타순 · " : "현재 선발진 · ") + (positions.isEmpty ? "미지정" : positions.joined(separator: ", "))
    }
    private func number(_ value: Double) -> String { String(format: "%.1f", value) }
    private func clubName(_ id: String) -> String { ClubIdentity.resolve(teamID: id)?.name ?? id }
    private func qaValue(_ value: String) -> String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-app-entry-verification") { return value }
        #endif
        return ""
    }
}

/// Shared selectors keep the locker-room editor and the on-field instruction consistent.
struct ManagerTacticsChoices<Value: Hashable>: View {
    let values: [Value]
    let selection: Value?
    let label: (Value) -> String
    let enabled: (Value) -> Bool
    let identifier: (Value) -> String
    let select: (Value) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(Array(stride(from: 0, to: values.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(Array(values[start..<min(start + columns, values.count)]), id: \.self) { value in
                        choice(value)
                    }
                }
            }
        }
    }

    private func choice(_ value: Value) -> some View {
        Button { select(value) } label: {
            Text(label(value)).managementFont(.label).multilineTextAlignment(.center)
                .foregroundStyle(selection == value ? ManagerInfoPalette.canvas : ManagerInfoPalette.ink)
                .padding(8).frame(maxWidth: .infinity, minHeight: 44)
                .background(selection == value ? ManagerInfoPalette.gold : ManagerInfoPalette.panel)
                .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .disabled(!enabled(value))
            .opacity(enabled(value) ? 1 : 0.5)
            .accessibilityAddTraits(selection == value ? .isSelected : [])
            .accessibilityIdentifier(identifier(value))
    }

    private var columns: Int { typeSize.isAccessibilitySize ? 1 : 2 }

}

struct ManagerAlignmentDiagram: View {
    let alignment: ManagerDefensiveAlignment
    var individual: ManagerFielderPositionOrder? = nil
    var placements: [ManagerFielderPlacement]? = nil
    var selection: FieldPosition? = nil
    var onMove: ((FieldPoint) -> Void)? = nil
    @State private var dragStart: FieldPoint?

    private var locations: [FieldPoint] {
        ManagerTacticsPlan.resolveFielding(alignment: alignment, placements: placements, individual: individual)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                let size = geometry.size
                let scale = max(0.01, min((size.width - 25) / 116, (size.height - 30) / 102))
                let index = selection.flatMap { DetailedFieldRules.names.firstIndex(of: $0.rawValue) }
                let selectedPoint = index.map { locations[$0] }
                let territory = selection.flatMap(ManagerFielderTerritory.forPosition)
                let project: (FieldPoint) -> CGPoint = { point in
                    CGPoint(x: size.width / 2 + point.x * scale, y: size.height - 18 - point.y * scale)
                }
                ZStack(alignment: .topLeading) {
                    field(project: project, selectedIndex: index,
                          outline: selectedPoint.flatMap { point in territory?.outline(from: point) } ?? [])
                        .accessibilityLabel(alignment.label + " · 투수 포함 9명 배치"
                            + (individual.map { " · \($0.position.label) \($0.label)" } ?? ""))
                        .accessibilityIdentifier("managerAlignmentDiagram")
                    if let selectedPoint, let territory, let onMove {
                        Color.clear.frame(width: 44, height: 44).contentShape(Circle())
                            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("managerFieldEditor"))
                                .onChanged { drag in
                                    let start = dragStart ?? selectedPoint
                                    if dragStart == nil { dragStart = start }
                                    let target = FieldPoint(x: start.x + drag.translation.width / scale,
                                                            y: start.y - drag.translation.height / scale)
                                    if let point = territory.clamped(target, from: start) { onMove(point) }
                                }.onEnded { _ in dragStart = nil })
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel((selection?.label ?? "수비수") + " 위치 마커")
                            .accessibilityValue("좌우 \(Int(selectedPoint.x)), 깊이 \(Int(selectedPoint.y))")
                            .accessibilityIdentifier("managerFieldDragMarker")
                            .position(project(selectedPoint))
                    }
                }.coordinateSpace(name: "managerFieldEditor")
                    .onChange(of: selection) { _, _ in dragStart = nil }
            }.frame(height: selection == nil ? 162 : 220).background(ManagerInfoPalette.panel)
            Text("포수 시점 · 왼쪽 3루 / 오른쪽 1루").managementFont(.helper)
            if let individual {
                Text("\(individual.position.label) · \(individual.label) 적용 / 나머지 선수 · \(placements == nil ? alignment.label : "팀 저장 배치")")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            } else if let placements {
                Text("팀 시작 위치 · 직접 조정 \(placements.count)자리").managementFont(.helper)
            } else {
                Text(alignment.guidance).managementFont(.helper)
            }
        }
    }

    private func field(project: @escaping (FieldPoint) -> CGPoint, selectedIndex: Int?, outline: [FieldPoint]) -> some View {
        Canvas { context, _ in
            let home = project(DetailedFieldRules.bases[0])
            var park = Path()
            park.move(to: home)
            park.addLine(to: project(FieldPoint(x: -52, y: 70)))
            park.addQuadCurve(to: project(FieldPoint(x: 52, y: 70)), control: project(FieldPoint(x: 0, y: 122)))
            park.closeSubpath()
            context.fill(park, with: .color(Color(hex: 0x234740)))
            context.stroke(park, with: .color(ManagerInfoPalette.rule), lineWidth: 1)
            var bases = Path(); bases.addLines(DetailedFieldRules.bases.map(project))
            context.stroke(bases, with: .color(Color(hex: 0xbca883)), lineWidth: 3)
            if !outline.isEmpty {
                var zone = Path(); zone.addLines(outline.map(project)); zone.closeSubpath()
                context.fill(zone, with: .color(ManagerInfoPalette.gold.opacity(0.18)))
                context.stroke(zone, with: .color(ManagerInfoPalette.gold), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
            let points = locations
            let ordered = points.indices.filter { $0 != selectedIndex } + (selectedIndex.map { [$0] } ?? [])
            for index in ordered {
                let current = project(points[index]), original = project(DetailedFieldRules.positions[index])
                let moved = current != original, selected = index == selectedIndex
                let radius: CGFloat = selected ? 12 : 9
                let rect = CGRect(x: current.x - radius, y: current.y - radius, width: 2 * radius, height: 2 * radius)
                if moved {
                    var route = Path(); route.move(to: original); route.addLine(to: current)
                    context.stroke(route, with: .color(ManagerInfoPalette.gold), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
                let shape = Path(ellipseIn: rect)
                context.fill(shape, with: .color(selected || moved ? ManagerInfoPalette.gold : ManagerInfoPalette.panel))
                context.stroke(shape, with: .color(selected ? ManagerInfoPalette.ink : ManagerInfoPalette.muted), lineWidth: selected ? 2 : 1)
                context.draw(Text(DetailedFieldRules.names[index]).font(.system(size: selected ? 10 : 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(selected || moved ? ManagerInfoPalette.canvas : ManagerInfoPalette.ink), at: current)
            }
        }
    }
}

struct ManagerFieldPositionNudges: View {
    let position: FieldPosition
    let point: FieldPoint
    let enabled: Bool
    let onMove: (FieldPoint) -> Void

    var body: some View {
        if let territory = ManagerFielderTerritory.forPosition(position) {
            VStack(alignment: .leading, spacing: 6) {
                Text(territory.lateralOnly ? "마커를 좌우로 끌거나 버튼으로 조정하세요." : "마커를 허용 구역 안에서 끌거나 버튼으로 조정하세요.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                HStack(spacing: 8) {
                    button("왼쪽", id: "left", x: -1, y: 0, territory: territory)
                    button("오른쪽", id: "right", x: 1, y: 0, territory: territory)
                }
                if !territory.lateralOnly {
                    HStack(spacing: 8) {
                        button("앞으로", id: "in", x: 0, y: -1, territory: territory)
                        button("뒤로", id: "out", x: 0, y: 1, territory: territory)
                    }
                }
            }
        }
    }

    private func button(_ label: String, id: String, x: Double, y: Double, territory: ManagerFielderTerritory) -> some View {
        let next = territory.clamped(FieldPoint(x: point.x + x, y: point.y + y), from: point)
        return Button(label) { if let next { onMove(next) } }
            .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
            .disabled(!enabled || next == nil || next == point).accessibilityIdentifier("managerFieldNudge-" + id)
    }
}

enum ManagerTacticsDisplay {
    static func defaultName(_ slot: ManagerTacticsPresetSlot?) -> String { slot?.label ?? "직접 설정" }

    static func values(_ plan: ManagerTacticsPlan) -> [String] {
        var result = ["타격 " + plan.batting.label, "투구 " + plan.pitching.label,
                      "수비 " + plan.alignment.label, "작전 " + plan.recommendation.label]
        if let placements = plan.fieldingPlacements { result.append("직접 배치 \(placements.count)자리") }
        return result
    }

    static func summary(_ plan: ManagerTacticsPlan) -> String { values(plan).joined(separator: " · ") }
}

/// Explicit saves use the same world store and revision as lineup and match commands.
@MainActor struct ManagerTacticsSetupView: View {
    let career: ManagerCareer
    let store: ManagerWorldStore
    let onChange: (ManagerWorld) -> Void
    let onClose: () -> Void
    let fixture: ManagerWorldFixture?
    @State private var world: ManagerWorld
    @State private var draft: ManagerTacticsPlan
    @State private var override: Bool
    @State private var intent: ManagerSaveTacticsSetup?
    @State private var manualPosition: FieldPosition?
    @State private var editingPreset: ManagerTacticsPresetSlot?
    @State private var switchTarget: EditorChoice?
    @State private var message: String?
    @State private var failed = false
    @State private var discarding = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum EditorChoice: Hashable {
        case custom, preset(ManagerTacticsPresetSlot)
        var slot: ManagerTacticsPresetSlot? { if case .preset(let slot) = self { return slot }; return nil }
        var label: String { slot?.label ?? "직접 설정" }
    }

    init(career: ManagerCareer, store: ManagerWorldStore, world: ManagerWorld, fixture: ManagerWorldFixture?,
         onChange: @escaping (ManagerWorld) -> Void, onClose: @escaping () -> Void) {
        self.career = career; self.store = store; self.fixture = fixture; self.onChange = onChange; self.onClose = onClose
        let saved = fixture.flatMap { world.preparation?.fixtureTactics($0.id)?.plan }
        _world = State(initialValue: world)
        _draft = State(initialValue: saved ?? world.preparation?.teamTacticsPlan ?? .balanced)
        _override = State(initialValue: saved != nil)
        _editingPreset = State(initialValue: fixture == nil ? world.preparation?.defaultPreset() : nil)
    }

    private var teamPlan: ManagerTacticsPlan { world.preparation?.teamTacticsPlan ?? .balanced }
    private var editor: EditorChoice { editingPreset.map(EditorChoice.preset) ?? .custom }
    private var defaultSlot: ManagerTacticsPresetSlot? { world.preparation?.defaultPreset() }
    private var customPlan: ManagerTacticsPlan { world.preparation?.customTactics()?.plan ?? .balanced }
    private var editing: Bool { fixture == nil || override }
    private var commandPlan: ManagerTacticsPlan? { editing ? draft : nil }
    private var savedPlan: ManagerTacticsPlan? {
        if let fixture { return world.preparation?.fixtureTactics(fixture.id)?.plan }
        if let editingPreset { return world.preparation?.preset(editingPreset)?.plan }
        return customPlan
    }
    private var dirty: Bool {
        if fixture == nil && editingPreset != nil { return draft != (savedPlan ?? teamPlan) }
        return savedPlan != commandPlan
    }
    private var saveTitle: String {
        if intent != nil { return "저장 재시도" }
        if let editingPreset { return editingPreset.label + " 저장" }
        if fixture == nil { return defaultSlot == nil ? "팀 기본 전술 저장" : "직접 설정 저장" }
        return override ? "이번 경기만 적용" : "팀 기본 사용 적용"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(fixture == nil ? "팀 기본 전술" : "이번 경기 전술")
                    .managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerTacticsSetupHeading")
                Spacer(minLength: 0)
                Button("닫기") { if dirty { switchTarget = nil; discarding = true } else { onClose() } }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                    .fixedSize().accessibilityIdentifier("managerTacticsSetupClose")
            }.padding(12)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    savedScopePanel
                    if fixture == nil {
                        teamPresetEditor
                    } else {
                        ManagerTacticsChoices(values: [false, true], selection: override,
                            label: { $0 ? "이번 경기만" : "팀 기본 사용" }, enabled: { _ in intent == nil },
                            identifier: { $0 ? "managerSetupOverride" : "managerSetupUseTeam" }) {
                            override = $0
                        }
                    }
                    editingScopePanel
                    if fixture != nil && override { fixturePresetPicker }
                    if editing { selectors }
                    else { ManagerAlignmentDiagram(alignment: teamPlan.alignment, placements: teamPlan.fieldingPlacements) }
                    if let message {
                        Text(message).managementFont(.helper)
                            .foregroundStyle(failed ? Color(hex: 0xf0a099) : ManagerInfoPalette.gold)
                            .accessibilityIdentifier("managerSetupNotice")
                        if failed {
                            Button("최신 저장 불러오기", action: reload)
                                .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        }
                    }
                }.padding(16).frame(maxWidth: 570)
            }.accessibilityIdentifier("managerSetupScroll")
            VStack(spacing: 6) {
                Button(saveTitle, action: { save() })
                    .buttonStyle(ManagementButtonStyle(compact: typeSize.isAccessibilitySize))
                    .disabled(!dirty && intent == nil && !(editingPreset != nil && savedPlan == nil))
                    .accessibilityIdentifier("managerTacticsSetupSave")
                if fixture == nil, editingPreset != defaultSlot, savedPlan != nil {
                    Button(typeSize.isAccessibilitySize ? "팀 기본 지정" : editor.label + "을 팀 기본으로 지정") {
                        save(action: editingPreset.map(ManagerTacticsSetupAction.defaultPreset) ?? .useCustom)
                    }.buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .disabled(intent != nil || dirty).accessibilityIdentifier("managerTacticsPresetSetDefault")
                        .accessibilityLabel(editor.label + "을 팀 기본으로 지정")
                }
            }.padding(12).background(ManagerInfoPalette.panel)
        }.foregroundStyle(ManagerInfoPalette.ink).preferredColorScheme(.dark)
            .background(ManagerInfoPalette.canvas.ignoresSafeArea())
            .managementAlert("저장하지 않은 전술을 닫을까요?", isPresented: $discarding, kind: .confirmation,
                             identifier: "managerTacticsSetupDiscard") {
                Button("초안 버리기", role: .destructive) {
                    if let switchTarget { switchEditor(to: switchTarget); self.switchTarget = nil } else { onClose() }
                }
                Button("계속 편집", role: .cancel) { switchTarget = nil }
            } message: { Text("저장된 기본값과 경기 전술은 그대로 유지됩니다.") }
    }

    private var teamPresetEditor: some View {
        Group {
            section("내 전술 프리셋")
            ManagerTacticsChoices(values: [.custom] + ManagerTacticsPresetSlot.allCases.map(EditorChoice.preset),
                selection: editor, label: { choice in
                    guard let slot = choice.slot else { return choice.label + (defaultSlot == nil ? " · 기본" : "") }
                    return choice.label + (defaultSlot == slot ? " · 기본" : world.preparation?.preset(slot) == nil ? " · 빈 슬롯" : " · 저장됨")
                }, enabled: { _ in intent == nil }, identifier: { "managerTacticsPreset-" + ($0.slot.map { String($0.rawValue) } ?? "custom") }) { choice in
                    if choice == editor { return }
                    if dirty { switchTarget = choice; discarding = true } else { switchEditor(to: choice) }
                }
        }
    }

    private var savedScopePanel: some View {
        let team = ManagerTacticsDisplay.defaultName(defaultSlot)
        return VStack(alignment: .leading, spacing: 4) {
            if let fixture {
                Text(fixture.date + " · " + String(fixture.round) + "차전").managementFont(.helper)
                Text("저장된 적용 전술 · " + (savedPlan == nil ? "팀 기본 사용" : "이번 경기만"))
                    .managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
                    .accessibilityIdentifier("managerSetupSavedFixtureScope")
                Text(ManagerTacticsDisplay.summary(savedPlan ?? teamPlan)).managementFont(.helper)
                Text("팀 기본 · " + team).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .accessibilityIdentifier("managerSetupTeamSummary")
            } else {
                Text("팀 기본 · " + team).managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
                    .accessibilityIdentifier("managerSetupTeamSummary")
                Text(ManagerTacticsDisplay.summary(teamPlan)).managementFont(.helper)
            }
        }.fixedSize(horizontal: false, vertical: true)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private var editingScopePanel: some View {
        let name = fixture == nil ? editor.label : (override ? "이번 경기만" : "팀 기본 사용")
        return VStack(alignment: .leading, spacing: 4) {
            Text("편집 중 · " + name).managementFont(.label)
                .accessibilityIdentifier("managerSetupEditingScope")
            Text(editStatus).managementFont(.helper)
                .foregroundStyle(dirty ? ManagerInfoPalette.gold : ManagerInfoPalette.muted)
                .accessibilityIdentifier("managerSetupDraftStatus")
        }.fixedSize(horizontal: false, vertical: true)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule))
    }

    private var editStatus: String {
        if fixture != nil {
            if dirty { return override ? "미저장 · 이 경기만 바뀝니다" : "미저장 · 팀 기본으로 되돌리기" }
            return override ? "저장됨 · 팀 기본은 그대로" : "팀 기본값을 사용합니다"
        }
        if editingPreset == defaultSlot {
            return dirty ? "미저장 · 저장 후 새 경기부터 적용" : "팀 기본과 일치 · 진행 중 경기는 유지"
        }
        if dirty { return "미저장 · 먼저 이 전술을 저장하세요" }
        return savedPlan == nil ? "빈 슬롯 · 시작값은 팀 기본" : "저장됨 · 기본으로 지정하기 전에는 적용되지 않음"
    }

    @ViewBuilder private var fixturePresetPicker: some View {
        let available = ManagerTacticsPresetSlot.allCases.filter { world.preparation?.preset($0)?.plan != nil }
        if !available.isEmpty {
            section("이 경기에 프리셋 불러오기")
            ManagerTacticsChoices(values: available, selection: available.first { world.preparation?.preset($0)?.plan == draft },
                label: { $0.label }, enabled: { _ in intent == nil }, identifier: { "managerFixturePreset-\($0.rawValue)" }) { slot in
                    if let plan = world.preparation?.preset(slot)?.plan { draft = plan }
                }
        }
    }

    private func switchEditor(to choice: EditorChoice) {
        editingPreset = choice.slot
        draft = choice.slot.map { world.preparation?.preset($0)?.plan ?? teamPlan } ?? customPlan
        message = nil
    }

    private var selectors: some View {
        Group {
            section("타격 성향")
            ManagerTacticsChoices(values: ManagerBattingTactic.allCases, selection: draft.batting,
                label: { $0.label }, enabled: { _ in intent == nil }, identifier: { "managerSetupBatting-" + $0.rawValue }) { draft.batting = $0 }
            section("투구 성향")
            ManagerTacticsChoices(values: ManagerPitchingTactic.allCases, selection: draft.pitching,
                label: { $0.label }, enabled: { _ in intent == nil }, identifier: { "managerSetupPitching-" + $0.rawValue }) { draft.pitching = $0 }
            section("공격 작전 추천")
            Text("이번 경기 중 조건이 맞으면 전술 창에서 골라 지시합니다. 자동으로 실행하지 않습니다.").managementFont(.helper)
            ManagerTacticsChoices(values: ManagerAttackOrder.allCases, selection: draft.recommendation,
                label: { $0.label }, enabled: { _ in intent == nil }, identifier: { "managerSetupAttack-" + $0.rawValue }) {
                draft.preferredAttack = $0 == .player ? nil : $0
            }
            Text(draft.recommendation.guidance).managementFont(.helper)
            section("시작 수비 배치")
            ManagerTacticsChoices(values: ManagerDefensiveAlignment.allCases, selection: draft.alignment,
                label: { $0 == .deep ? "외야 후퇴 · 장타 대비" : $0.label }, enabled: { _ in intent == nil },
                identifier: { "managerSetupDefense-" + $0.rawValue }) { draft.defense = $0 == .standard ? nil : $0 }
            fieldPositionEditor
        }
    }

    private var fieldPositionEditor: some View {
        let positions = FieldPosition.allCases.filter { ManagerFielderTerritory.forPosition($0) != nil }
        return VStack(alignment: .leading, spacing: 8) {
            Menu {
                ForEach(positions) { position in
                    Button(position.label) { manualPosition = position }
                        .accessibilityIdentifier("managerSetupFieldPosition-" + position.rawValue)
                }
            } label: {
                HStack(spacing: 8) {
                    Text(manualPosition.map { "직접 배치 · " + $0.label } ?? "수비 위치 직접 조정")
                        .managementFont(.label).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").accessibilityHidden(true)
                }.padding(10).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(ManagerInfoPalette.panel)
            }.disabled(intent != nil).accessibilityIdentifier("managerSetupFieldPositionPicker")
            if let position = manualPosition, let point = draft.fieldingPoint(position) {
                let move: (FieldPoint) -> Void = { target in
                    guard intent == nil else { return }
                    let base = ManagerTacticsPlan(batting: draft.batting, pitching: draft.pitching, defense: draft.defense)
                    draft.setFieldingPoint(target == base.fieldingPoint(position) ? nil : target, for: position)
                }
                ManagerAlignmentDiagram(alignment: draft.alignment, placements: draft.fieldingPlacements,
                    selection: position, onMove: intent == nil ? move : nil)
                ManagerFieldPositionNudges(position: position, point: point, enabled: intent == nil, onMove: move)
                if draft.fieldingPlacements?.contains(where: { $0.position == position }) == true {
                    Button("이 자리 기본 배치로") { draft.setFieldingPoint(nil, for: position) }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .disabled(intent != nil).accessibilityIdentifier("managerSetupFieldPositionReset")
                }
            } else {
                ManagerAlignmentDiagram(alignment: draft.alignment, placements: draft.fieldingPlacements)
            }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).managementFont(.label).foregroundStyle(ManagerInfoPalette.gold).accessibilityAddTraits(.isHeader)
    }

    private func save(action: ManagerTacticsSetupAction? = nil) {
        let operation = action ?? editingPreset.map(ManagerTacticsSetupAction.savePreset)
        let command = intent ?? ManagerSaveTacticsSetup(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture?.id, plan: action == nil ? commandPlan : nil, action: operation)
        intent = command
        do {
            world = try store.saveTacticsSetup(command, for: career)
            onChange(world); intent = nil; failed = false
            switch command.action {
            case .savePreset(let slot): message = slot.label + (slot == defaultSlot
                ? " 저장 완료 · 새 경기부터 적용" : " 저장 완료 · 팀 기본은 그대로")
            case .defaultPreset(let slot): message = slot.label + "을 팀 기본으로 지정했습니다."
            case .useCustom: message = "직접 설정을 팀 기본으로 지정했습니다."
            case nil: message = fixture == nil
                ? (defaultSlot == nil ? "팀 기본 전술을 저장했습니다." : "직접 설정을 저장했습니다.")
                : (command.plan == nil ? "이 경기의 팀 기본 사용을 저장했습니다." : "이 경기에만 적용했습니다.")
            }
            if fixture != nil { onClose() }
        } catch {
            failed = true; message = "저장하지 못했습니다. 선택을 유지했습니다. " + error.localizedDescription
        }
    }

    private func reload() {
        do {
            guard let latest = try store.load(for: career) else { throw ManagerWorldError.missingWorld }
            world = latest; onChange(latest); intent = nil; failed = false; message = "최신 저장을 불러왔습니다. 선택을 확인해 주세요."
        } catch { message = error.localizedDescription }
    }
}
