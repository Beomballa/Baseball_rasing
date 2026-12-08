import SwiftUI

/// V287 A separates browsing, match commands and explicit date commands.
struct ManagerHomeView: View {
    let career: ManagerCareer
    let profileURL: URL
    var write: ManagerWorldStore.Write = { try $0.write(to: $1, options: .atomic) }
    let onReturn: () -> Void
    @State private var world: ManagerWorld?
    @State private var commandStore: ManagerWorldStore
    @State private var failure: String?
    @State private var page: String?
    @State private var opener: String?
    @State private var showingPreparation = false
    @State private var gameRoute: GameRoute?
    @State private var showingSeason = false
    @State private var showingTraining = false
    @State private var seasonNavigation = ManagerSeasonNavigation()
    @State private var pendingSeasonFixtureID: UUID?
    @State private var gameFromSeason = false
    @State private var startIntent: ManagerStartMatchCommand?
    @State private var dateIntent: ManagerAdvanceDateCommand?
    @State private var startFailure: String?
    @State private var dateFailure: String?
    @State private var requestedDateKind: ManagerAdvanceDateKind?
    @State private var confirmingDate = false
    @State private var saving = false
    @AccessibilityFocusState private var focused: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private let ink = Color(hex: 0xfff4dc)
    private let gold = Color(hex: 0xffda89)
    private let panel = Color(hex: 0x17334e)
    private struct GameRoute: Identifiable { let id: UUID }

    init(career: ManagerCareer, profileURL: URL,
         write: @escaping ManagerWorldStore.Write = { try $0.write(to: $1, options: .atomic) },
         onReturn: @escaping () -> Void) {
        self.career = career; self.profileURL = profileURL; self.write = write; self.onReturn = onReturn
        _commandStore = State(initialValue: ManagerWorldStore(profileURL: profileURL, write: write))
    }

    var body: some View {
        GeometryReader { viewport in
          VStack(spacing: 0) {
            header(width: viewport.size.width)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        identity
                        if let failure {
                            VStack(spacing: 16) {
                                Text(failure).managementFont(.body).accessibilityIdentifier("managerWorldError")
                                Button("다시 불러오기", action: load)
                                    .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier("managerWorldRetry")
                            }.padding(20)
                        } else if let world {
                            if let page { destination(page, world: world) }
                            else { dashboard(world) }
                        } else {
                            ProgressView("운영 자료 불러오는 중").padding(24)
                        }
                    }.frame(width: viewport.size.width)
                }.accessibilityIdentifier("managerWorldScroll")
                    .frame(width: viewport.size.width)
                    .onChange(of: page) { old, new in
                        if new == nil, let opener { proxy.scrollTo(opener, anchor: .center) }
                        else { proxy.scrollTo("worldTitle", anchor: .top) }
                        focused = new == nil ? opener : "destination"
                    }
            }
            if let world, failure == nil, page == nil { dateFooter(world, width: viewport.size.width) }
          }.frame(width: viewport.size.width, height: viewport.size.height)
        }
        .foregroundStyle(ink).tint(gold)
        .background {
            if page == nil {
                GeometryReader { viewport in
                    Image("EntryLocker").resizable().interpolation(.none).scaledToFill()
                        .frame(width: viewport.size.width, height: viewport.size.height).clipped()
                }.ignoresSafeArea()
            } else {
                ManagerInfoPalette.canvas.ignoresSafeArea()
            }
        }
        .background(page == nil ? Color(hex: 0x251b16) : ManagerInfoPalette.canvas).preferredColorScheme(.dark)
        .task { load() }
        .fullScreenCover(isPresented: $showingPreparation, onDismiss: reloadWorld) {
            if let world {
                ManagerPreparationView(career: career, profileURL: profileURL, initialWorld: world, write: write,
                    onChange: { self.world = $0 }, onClose: { showingPreparation = false })
            }
        }
        .fullScreenCover(item: $gameRoute, onDismiss: gameDidClose) { route in
            if let world {
                ManagerGameView(career: career, profileURL: profileURL, initialWorld: world, fixtureID: route.id, write: write, commandStore: commandStore,
                    onChange: { accept($0) }, onClose: { gameRoute = nil })
            }
        }
        .fullScreenCover(isPresented: $showingSeason, onDismiss: seasonDidClose) {
            if let world {
                ManagerSeasonView(career: career, initialWorld: world, navigation: $seasonNavigation,
                    onReload: {
                        guard let latest = try commandStore.load(for: career) else {
                            throw ManagerWorldError.missingWorld
                        }
                        self.world = latest
                        return latest
                    }, onOpenFixture: { id in pendingSeasonFixtureID = id; showingSeason = false },
                    onClose: { showingSeason = false })
            }
        }
        .fullScreenCover(isPresented: $showingTraining, onDismiss: {
            reloadWorld(); focused = "training"
        }) {
            if let world {
                ManagerTrainingView(career: career, profileURL: profileURL, initialWorld: world, write: write,
                    onChange: { accept($0) }, onClose: { showingTraining = false })
            }
        }
        .managementAlert("날짜를 진행할까요?", isPresented: $confirmingDate, kind: .confirmation,
                         identifier: "managerDateAdvanceDialog") {
            Button("날짜 진행 확정", action: advanceDate).accessibilityIdentifier("managerConfirmDateAdvance")
            Button("취소", role: .cancel) { }.accessibilityIdentifier("managerDateAdvanceCancel")
        } message: {
            if let world, let kind = requestedDateKind, let target = try? world.advanceDateTarget(kind: kind) {
                Text("\(world.gameDate) → \(target)\n" + (world.training == nil
                    ? "훈련 운영은 아직 도입하지 않았습니다. 날짜만 진행합니다."
                    : "출발일부터 도착 전날까지 훈련·경기 부담·휴식을 날짜별로 정산합니다.")
                    + "\n다음 경기는 자동으로 시작하지 않습니다.")
            }
        }
    }

    private func header(width: CGFloat) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    EntryBrand(width: min(180, width * 0.48), proportion: 1)
                    navigationButton
                }
            } else {
                HStack(spacing: 12) {
                    EntryBrand(width: min(180, width * 0.46), proportion: 1)
                    Spacer(minLength: 0)
                    navigationButton
                }
            }
        }.padding(12).frame(width: width).background(page == nil ? Color(hex: 0x2d2018) : ManagerInfoPalette.canvas)
    }

    @ViewBuilder private var navigationButton: some View {
        if page != nil {
            Button("감독실") { page = nil }
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerWorldReturn")
        } else {
            Button("감독 선택", action: onReturn)
                .buttonStyle(ManagementButtonStyle(variant: .secondary))
                .accessibilityIdentifier("managerReturnToRoster").accessibilityValue(qaValue(career.id.uuidString))
        }
    }

    private var identity: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { clubIdentity; Spacer(minLength: 0); dateLabel }
            VStack(alignment: .leading, spacing: 8) { clubIdentity; dateLabel }
        }.padding(16).background(page == nil ? panel : ManagerInfoPalette.panel)
            .id("worldTitle")
    }

    private var clubIdentity: some View {
        HStack(spacing: 10) {
            if let club = ClubIdentity.resolve(teamID: career.teamID) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit().frame(width: 48, height: 48).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(clubName(career.teamID)).managementFont(.sectionTitle).accessibilityIdentifier("managerOpenedClub")
                HStack(spacing: 6) {
                    Text(career.name + " 감독").accessibilityIdentifier("managerOpenedName")
                    Text("국내 1군")
                }.managementFont(.label)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dateLabel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("진행일").managementFont(.helper)
            Text(world?.gameDate ?? (failure == nil ? "확인 중" : "조회 실패")).managementFont(.label)
                .foregroundStyle(gold).accessibilityIdentifier("managerOpenedDate")
                .accessibilityLabel("진행일 " + (world?.gameDate ?? (failure == nil ? "확인 중" : "조회 실패")))
        }.fixedSize()
    }

    private func dashboard(_ world: ManagerWorld) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                if let startFailure {
                    Text(startFailure).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("managerMatchStartError").accessibilityValue(qaValue(startIntent?.id.uuidString ?? ""))
                }
                if let dateFailure {
                    Text(dateFailure).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("managerDateError").accessibilityValue(qaValue(dateIntent?.id.uuidString ?? ""))
                    Button("날짜 진행 다시 시도") {
                        requestedDateKind = dateIntent?.kind
                        advanceDate()
                    }.buttonStyle(ManagementButtonStyle())
                        .disabled(dateIntent == nil || saving).accessibilityIdentifier("managerDateRetry")
                }
                if startFailure != nil || dateFailure != nil {
                    Button("최신 운영 자료 불러오기", action: reloadWorld)
                        .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(saving)
                        .accessibilityIdentifier("managerPlayReload")
                }
                Text(displayFixture(world)?.date == world.gameDate ? "오늘의 경기" : "다음 경기")
                    .managementFont(.sectionTitle).foregroundStyle(gold).accessibilityIdentifier("managerFixtureHeading")
                if let fixture = displayFixture(world) {
                    GeometryReader { area in
                      ZStack {
                        Image("ManagerStadiumA").resizable().interpolation(.none).scaledToFill()
                            .frame(width: area.size.width, height: area.size.height).clipped()
                        HStack(spacing: 8) {
                            team(fixture.homeID, role: "홈")
                            Text("VS").managementFont(.metric).foregroundStyle(gold)
                            team(fixture.awayID, role: "원정")
                        }.padding(12).background(Color.black.opacity(0.68))
                      }.frame(width: area.size.width, height: area.size.height)
                    }.frame(height: typeSize.isAccessibilitySize ? 320 : 205)
                    Text("\(fixture.date) · \(fixture.round)번째 경기")
                        .managementFont(.label).accessibilityIdentifier("managerNextFixture")
                        .accessibilityValue(qaValue(fixture.id.uuidString))
                    HStack {
                        Text("우리 팀 선발")
                        Spacer()
                        let confirmation = world.preparation?.confirmations.first { $0.fixtureID == fixture.id }
                        let game = world.play?.match(fixtureID: fixture.id)?.game
                        let actualStarter = game.map { $0.home.teamID == career.teamID ? $0.home.starterID : $0.away.starterID }
                        let starter = (actualStarter ?? confirmation?.starterID).flatMap { id in world.players.first { $0.id == id } }
                        Text(starter?.name ?? "미확정").accessibilityIdentifier("managerConfirmedStarter")
                            .accessibilityValue(qaValue(starter?.id.uuidString ?? ""))
                    }.managementFont(.label)
                    Button("경기 준비") { show("prepare") }
                        .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier("managerWorldPrepare")
                        .disabled(world.play?.match(fixtureID: fixture.id) != nil || saving)
                        .accessibilityFocused($focused, equals: "prepare").id("prepare")
                    if let record = world.play?.match(fixtureID: fixture.id) {
                        if !record.game.complete {
                            Text("진행 중인 경기를 완료한 뒤 다음 경기를 준비할 수 있습니다.")
                                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                        } else if world.nextFixture != nil {
                            Text("오늘 경기 결과가 저장됐습니다. 날짜를 명시적으로 진행한 뒤 다음 경기를 준비해 주세요.")
                                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    matchAction(fixture, world: world)
                    if let next = nextStarter(in: world) {
                        Text("다음 순번 후보 · #\(next.number) \(next.name)").managementFont(.label).foregroundStyle(gold)
                            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerNextStarter")
                            .accessibilityValue(qaValue(next.id.uuidString))
                        if world.nextFixture != nil {
                            Text("다음 경기의 확정 선발과 구분합니다. 경기 준비에서 직접 사용하고 확정해 주세요.")
                                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text("다음 순번 후보 · 선발진 편성 후 확인").managementFont(.label).accessibilityIdentifier("managerNextStarter")
                    }
                } else {
                    Text("예정된 다음 경기가 없습니다. 저장된 결과는 시즌에서 확인할 수 있습니다.").managementFont(.body)
                }
            }.padding(16).background(panel)
            VStack(alignment: .leading, spacing: 8) {
                Text("훈련·휴식").managementFont(.sectionTitle)
                if let training = world.training {
                    Text("팀 기본 · \(training.plan.focus.label)").managementFont(.body)
                    Text(training.days.last.map { "최근 정산 · \($0.date)" } ?? "아직 날짜 정산 전입니다.")
                        .managementFont(.helper)
                } else {
                    Text("훈련에서 계획을 명시적으로 저장한 날부터 운영을 시작합니다.").managementFont(.helper)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(panel)
                .accessibilityIdentifier("managerTrainingHomeSummary")
            VStack(spacing: 10) {
                if typeSize.isAccessibilitySize {
                    ForEach(["roster", "training", "market", "season"], id: \.self) { menu($0) }
                } else {
                    HStack(spacing: 10) { menu("roster"); menu("training") }
                    HStack(spacing: 10) { menu("market"); menu("season") }
                }
            }.padding(16)
            Text("선수단 \(world.roster(career.teamID).count)명 · 시즌 \(world.rules.gamesPerTeam)경기")
                .managementFont(.label).padding(12).background(Color(hex: 0x36271c))
                .accessibilityIdentifier("managerWorldSummary")
                .accessibilityValue(qaValue(world.id.uuidString + "/" + String(world.revision)))
        }
    }

    private func team(_ id: String, role: String) -> some View {
        VStack(spacing: 6) {
            if let club = ClubIdentity.resolve(teamID: id) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit().frame(height: 65).accessibilityHidden(true)
            }
            Text(role).managementFont(.helper).foregroundStyle(gold)
            Text(clubName(id)).managementFont(.label).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity)
    }

    private func menu(_ key: String) -> some View {
        Button { show(key) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(title(key)).managementFont(.sectionTitle)
                Text(["roster": "등록 명단", "training": "훈련 계획", "market": "영입 후보", "season": "일정과 순위"][key]!)
                    .managementFont(.label).foregroundStyle(Color(hex: 0xe3caaa))
            }.frame(maxWidth: .infinity, minHeight: 56, alignment: .leading).padding(12).contentShape(Rectangle())
        }.buttonStyle(.plain).background(Color(hex: 0x36271c))
            .overlay(Rectangle().strokeBorder(Color(hex: 0xbd9362), lineWidth: 1))
            .accessibilityIdentifier("managerWorld-" + key).accessibilityFocused($focused, equals: key).id(key)
    }

    private func destination(_ key: String, world: ManagerWorld) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title(key)).managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("managerWorldPageTitle").accessibilityFocused($focused, equals: "destination")
                    .accessibilityValue(qaValue("{\"page\":\"\(key)\",\"canvas\":\"102e42\",\"backdrop\":\"solid\"}"))
                Spacer(minLength: 0)
            }
            if key == "roster" {
                Text("\(world.roster(career.teamID).count)명 · 투수 12명 · 야수 14명")
                    .managementFont(.label).accessibilityIdentifier("managerRosterCount")
                ManagerInfoRosterView(world: world, teamID: career.teamID)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("영입·계약 명령 미연결")
                        .managementFont(.sectionTitle).foregroundStyle(gold)
                    Text("영입 후보·계약·예산은 아직 연결되지 않았습니다.")
                        .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                    Text("이 화면을 열거나 닫아도 선수 능력·피로·진행일은 바뀌지 않습니다.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(ManagerInfoPalette.panel)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(ManagerInfoPalette.canvas)
    }

    @ViewBuilder private func matchAction(_ fixture: ManagerWorldFixture, world: ManagerWorld) -> some View {
        if let record = world.play?.match(fixtureID: fixture.id) {
            Button(record.game.complete ? "경기 결과 보기" : "진행 중 경기 이어하기") { gameRoute = GameRoute(id: fixture.id) }
                .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier(record.game.complete ? "managerMatchResult" : "managerMatchResume")
                .accessibilityValue(qaValue(fixture.id.uuidString))
        } else if fixture.date == world.gameDate {
            let confirmed = world.preparation?.confirmations.first { $0.fixtureID == fixture.id }
            Button(startFailure == nil ? "경기 시작" : "같은 경기 시작 다시 시도") { start(fixture, world: world) }
                .buttonStyle(ManagementButtonStyle()).disabled(confirmed == nil || saving || world.play?.activeMatch != nil)
                .accessibilityIdentifier("managerMatchStart").accessibilityValue(qaValue(fixture.id.uuidString))
            if confirmed == nil { Text("오늘의 경기 편성을 확정하면 시작할 수 있습니다.").managementFont(.helper) }
        } else { Text("미래 경기입니다. 경기일로 날짜를 진행한 뒤 시작할 수 있습니다.").managementFont(.helper) }
    }

    private func dateFooter(_ world: ManagerWorld, width: CGFloat) -> some View {
        let day = try? world.advanceDateTarget(kind: .oneDay)
        let next = try? world.advanceDateTarget(kind: .nextGameDate)
        return VStack(alignment: .leading, spacing: 8) {
            if typeSize.isAccessibilitySize || width < 360 {
                VStack(spacing: 8) { dateButton(.oneDay, target: day); dateButton(.nextGameDate, target: next) }
            } else { HStack(alignment: .top, spacing: 8) { dateButton(.oneDay, target: day); dateButton(.nextGameDate, target: next) } }
            Text(day == nil && next == nil ? dateLockReason(world) : "경기는 자동으로 시작하지 않습니다.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(width: width).background(page == nil ? Color(hex: 0x2d2018) : ManagerInfoPalette.canvas)
    }

    private func dateButton(_ kind: ManagerAdvanceDateKind, target: String?) -> some View {
        let title = kind == .oneDay ? "하루 진행" : "다음 경기일"
        return Button(target.map { title + "\n" + $0 } ?? title) {
            requestedDateKind = kind; confirmingDate = true
        }.buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(target == nil || saving)
            .accessibilityIdentifier(kind == .oneDay ? "managerAdvanceOneDay" : "managerAdvanceNextGameDate")
            .accessibilityValue(target ?? "")
    }

    private func dateLockReason(_ world: ManagerWorld) -> String {
        do { _ = try world.advanceDateTarget(kind: .oneDay); return "" }
        catch { return error.localizedDescription }
    }

    private func displayFixture(_ world: ManagerWorld) -> ManagerWorldFixture? {
        world.play?.activeMatch?.game.fixture ?? world.controlledFixtures.first { $0.date == world.gameDate } ?? world.nextFixture
    }

    private func nextStarter(in world: ManagerWorld) -> ManagerWorldPlayer? {
        if let savedID = world.play?.nextStarters[career.teamID] {
            return world.roster(career.teamID).first { $0.id == savedID }
        }
        let upcoming = world.nextFixture.flatMap { next in world.preparation?.confirmations.first { $0.fixtureID == next.id }?.lineup }
        let recentGame = displayFixture(world).flatMap { world.play?.match(fixtureID: $0.id)?.game }
        let recentLineup = recentGame.map { $0.home.teamID == career.teamID ? $0.home.lineup : $0.away.lineup }
        guard let lineup = upcoming ?? world.preparation?.defaults?.lineup ?? recentLineup,
              let id = world.nextRotationStarter(in: lineup, teamID: career.teamID) else { return nil }
        return world.roster(career.teamID).first { $0.id == id }
    }

    private func start(_ fixture: ManagerWorldFixture, world current: ManagerWorld) {
        guard !saving, let confirmation = current.preparation?.confirmations.first(where: { $0.fixtureID == fixture.id }) else { return }
        if let startIntent, startIntent.expectedRevision != current.revision || startIntent.expectedGameDate != current.gameDate || startIntent.fixtureID != fixture.id || startIntent.confirmationID != confirmation.id {
            self.startIntent = nil
        }
        let command = startIntent ?? ManagerStartMatchCommand(id: UUID(), expectedRevision: current.revision,
            expectedGameDate: current.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id)
        startIntent = command; saving = true
        defer { saving = false }
        do {
            let saved = try commandStore.startMatch(command, for: career)
            accept(saved); gameRoute = GameRoute(id: fixture.id)
        } catch { startFailure = "경기 시작 저장 실패\n" + error.localizedDescription }
    }

    private func advanceDate() {
        guard !saving, let current = world, let kind = requestedDateKind ?? dateIntent?.kind else { return }
        if let dateIntent, dateIntent.expectedRevision != current.revision || dateIntent.expectedGameDate != current.gameDate || dateIntent.kind != kind {
            self.dateIntent = nil
        }
        let command = dateIntent ?? ManagerAdvanceDateCommand(id: UUID(), expectedRevision: current.revision, expectedGameDate: current.gameDate, kind: kind)
        dateIntent = command; saving = true
        defer { saving = false }
        do {
            accept(try commandStore.advanceDate(command, for: career))
            requestedDateKind = nil
        } catch { dateFailure = "날짜 진행 실패\n" + error.localizedDescription }
    }

    private func accept(_ saved: ManagerWorld) {
        world = saved; failure = nil; startFailure = nil; dateFailure = nil; startIntent = nil; dateIntent = nil
    }

    private func show(_ key: String) {
        opener = key
        if key == "prepare" { showingPreparation = true }
        else if key == "training" { showingTraining = true }
        else if key == "season" { showingSeason = true }
        else { page = key }
    }
    private func seasonDidClose() {
        if let fixture = pendingSeasonFixtureID {
            pendingSeasonFixtureID = nil; gameFromSeason = true; gameRoute = GameRoute(id: fixture)
        } else { focused = "season" }
    }
    private func gameDidClose() {
        reloadWorld()
        if gameFromSeason { gameFromSeason = false; showingSeason = world != nil }
    }
    private func title(_ key: String) -> String {
        ["prepare": "경기 준비", "roster": "선수단", "training": "훈련", "market": "영입 시장", "season": "시즌"] [key] ?? "감독실"
    }
    private func clubName(_ id: String) -> String { ClubIdentity.resolve(teamID: id)?.name ?? id }
    private func qaValue(_ value: String) -> String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-app-entry-verification") { return value }
        #endif
        return ""
    }
    private func load() {
        do {
            accept(try commandStore.open(for: career))
        } catch { failure = error.localizedDescription; world = nil }
    }
    private func reloadWorld() {
        do {
            guard let stored = try commandStore.load(for: career) else {
                throw ManagerWorldError.missingWorld
            }
            accept(stored); focused = "prepare"
        } catch { failure = error.localizedDescription; world = nil }
    }
}
