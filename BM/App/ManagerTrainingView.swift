import SwiftUI
import CryptoKit

/// Plans are drafts until saved; player changes belong to the explicit date command.
@MainActor struct ManagerTrainingView: View {
    let career: ManagerCareer
    let profileURL: URL
    let write: ManagerWorldStore.Write
    let onChange: (ManagerWorld) -> Void
    let onClose: () -> Void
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
         onChange: @escaping (ManagerWorld) -> Void, onClose: @escaping () -> Void) {
        self.career = career; self.profileURL = profileURL; self.write = write
        self.onChange = onChange; self.onClose = onClose
        let plan = initialWorld.training?.plan ?? ManagerTrainingPlan()
        _world = State(initialValue: initialWorld)
        _draft = State(initialValue: plan)
        _baseline = State(initialValue: plan)
    }

    private var roster: [ManagerWorldPlayer] { world.roster(career.teamID).sorted { $0.number < $1.number } }
    private var dirty: Bool { draft != baseline }
    private var locked: Bool { world.play?.activeMatch != nil }
    private var canSave: Bool { !locked && !saving && (world.training == nil || dirty || failure != nil) }

    var body: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                header(width: viewport.size.width)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            summary
                            planControls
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
        VStack(alignment: .leading, spacing: 10) {
            ManagerInfoClubSummary(teamID: career.teamID)
            Text("진행일 " + world.gameDate).managementFont(.label)
                .accessibilityIdentifier("managerTrainingHeading")
                .accessibilityValue(qa(identityValues))
            if let state = world.training {
                Text("운영 시작 " + state.adoptedAt).managementFont(.helper)
                    .foregroundStyle(ManagerInfoPalette.muted)
                    .accessibilityIdentifier("managerTrainingAdoptedAt")
            } else {
                Text("아직 훈련 운영을 시작하지 않았습니다.").managementFont(.sectionTitle)
                    .foregroundStyle(ManagerInfoPalette.gold).accessibilityIdentifier("managerTrainingNotAdopted")
                Text("계획을 처음 저장한 오늘부터 적용합니다. 이전 날짜와 경기에는 소급하지 않습니다.")
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            }
            Text("계획 저장은 훈련 실행이 아닙니다. 감독실에서 날짜를 넘길 때 지난 날짜를 하루씩 정산합니다.")
                .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            Text("보통 강도 · 하루 성장 총량 0.03\n훈련 부담 +4 · 수면 회복 4 · 미출전 휴식일 추가 회복 18")
                .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if locked {
                Text("진행 중 경기의 선수 상태와 계획은 잠겨 있습니다. 경기를 마친 뒤 변경해 주세요.")
                    .managementFont(.body).foregroundStyle(ManagerInfoPalette.gold)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerTrainingLocked")
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private var planControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(dirty ? "수정 중인 초안" : (world.training == nil ? "시작할 계획" : "저장된 계획"))
                .managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                .accessibilityIdentifier("managerTrainingPlanStatus").accessibilityValue(qa(identityValues))
            Button { editor = .team } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("팀 기본 · " + focusLabel(draft.focus)).managementFont(.label)
                    Text("선수별 집중·휴식은 아래 명단에서 선택합니다.").managementFont(.helper)
                        .foregroundStyle(ManagerInfoPalette.muted)
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain).background(ManagerInfoPalette.canvas)
                .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1)).disabled(locked || saving)
                .accessibilityIdentifier("managerTrainingTeamPlan").id("managerTrainingTeamPlan")
                .accessibilityFocused($focused, equals: "managerTrainingTeamPlan")
            if let failure {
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
        if intent != nil && failure != nil { return "같은 계획 다시 저장" }
        return world.training == nil ? "훈련 운영 시작·계획 저장" : "계획 저장"
    }

    private var settlementSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("정산과 예상").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
            if let day = world.training?.days.last {
                Text("최근 정산 · " + day.date).managementFont(.label).accessibilityIdentifier("managerTrainingLastDay")
                    .accessibilityValue(qa(["date": day.date, "players": String(day.players.count), "revision": String(day.resultRevision)]))
                Text("이미 반영된 결과입니다. 아래 선수의 최근 변화에서 확인할 수 있습니다.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            } else {
                Text("아직 반영된 일일 정산이 없습니다.").managementFont(.body)
                    .accessibilityIdentifier("managerTrainingNoDay")
            }
            if let previewFailure {
                Text("오늘 예상 확인 불가 · " + previewFailure).managementFont(.helper)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerTrainingPreviewError")
            } else if world.training != nil {
                Text("오늘 예상은 저장된 계획과 완료된 경기 기준입니다. 날짜를 넘기기 전까지 미반영 상태입니다.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerTrainingPreviewInfo")
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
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
        Button { editor = .player(player.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                ManagerInfoPlayerIdentity(player: player, gameDate: world.gameDate)
                Text("계획 · " + assignment(player, plan: draft)).managementFont(.label)
                    .foregroundStyle(ManagerInfoPalette.gold)
                Text("현재 피로 \(player.fatigue) · 컨디션 \(100 - player.fatigue)").managementFont(.label)
                if let result = world.training?.days.last?.players.first(where: { $0.playerID == player.id }) {
                    Text("최근 정산 · 피로 \(result.beforeFatigue) → \(result.afterFatigue)")
                        .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                }
            }.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12).contentShape(Rectangle())
        }.buttonStyle(.plain).background(ManagerInfoPalette.panel)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
            .accessibilityIdentifier("managerTrainingPlayer-" + player.id.uuidString)
            .accessibilityValue(qa(playerValues(player))).id("managerTrainingPlayer-" + player.id.uuidString)
            .accessibilityFocused($focused, equals: "managerTrainingPlayer-" + player.id.uuidString)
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
            ForEach(ManagerTrainingAbility.allowed(for: player.role), id: \.rawValue) { ability in
                HStack(alignment: .firstTextBaseline) {
                    Text(ability.label).managementFont(.label)
                    Spacer(minLength: 12)
                    Text(ManagerInfoDisplay.number(ability.value(in: player.abilities))).managementFont(.metric)
                }.accessibilityElement(children: .combine)
                    .accessibilityIdentifier("managerTrainingAbilityValue-" + ability.rawValue)
            }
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
                Text(world.gameDate + " · 미반영 예상").managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
                resultText(result)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
                .accessibilityIdentifier("managerTrainingPlayerPreview")
        }
    }

    private func resultText(_ result: ManagerTrainingPlayerResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("피로 \(result.beforeFatigue) → \(result.afterFatigue)").managementFont(.label)
            Text("경기 부담 +\(result.gameCost) · 훈련 +\(result.trainingCost) · 회복 −\(result.recovery)")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            if result.changes.isEmpty { Text("능력 성장 없음").managementFont(.helper) }
            ForEach(result.changes, id: \.ability.rawValue) { change in
                Text(change.ability.label + " " + decimal(change.before) + " → " + decimal(change.after))
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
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
        intent = command; lastCommandID = command.id; saving = true
        defer { saving = false }
        do {
            let saved = try ManagerWorldStore(profileURL: profileURL, write: write).saveTrainingPlan(command, for: career)
            world = saved; baseline = draft; failure = nil; intent = nil
            notice = "계획을 저장했습니다. 능력과 피로는 날짜를 넘길 때 정산합니다."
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
        return ["page": "training", "canvas": "102e42", "backdrop": "solid", "worldID": world.id.uuidString, "managerID": career.id.uuidString, "teamID": career.teamID,
         "gameDate": world.gameDate, "revision": String(world.revision), "adoptedAt": world.training?.adoptedAt ?? "",
         "dayCount": String(world.training?.days.count ?? 0), "latestDate": world.training?.days.last?.date ?? "",
         "activeFixtureID": world.play?.activeMatch?.game.fixture.id.uuidString ?? "",
         "lastCommandID": lastCommandID?.uuidString ?? "", "planReceiptCount": String(world.training?.receipts.count ?? 0),
         "dirty": String(dirty), "adopted": String(world.training != nil), "focus": draft.focus.rawValue,
         "storedFocus": world.training?.plan.focus.rawValue ?? "", "overrideCount": String(draft.overrides.count),
         "worldFingerprint": fingerprint(world), "recordsFingerprint": fingerprint(world.play?.matches.map(\.game) ?? []),
         "draftFingerprint": fingerprint(draft)]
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
        }
        return values
    }
}
