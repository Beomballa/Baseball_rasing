import SwiftUI

enum ManagerScheduleNextAction: Equatable {
    case prepare, resume(UUID), date(ManagerAdvanceDateKind, String)

    var title: String {
        switch self {
        case .prepare: "경기 준비"
        case .resume: "경기 이어하기"
        case .date(.nextGameDate, _): "다음 경기일로 이동"
        case .date(.oneDay, _): "다음 날로"
        }
    }

    @MainActor static func resolve(_ world: ManagerWorld) -> Self? {
        if let active = world.play?.activeMatch { return .resume(active.game.fixture.id) }
        if world.nextFixture?.date == world.gameDate { return .prepare }
        if let target = try? world.advanceDateTarget(kind: .nextGameDate) { return .date(.nextGameDate, target) }
        if let target = try? world.advanceDateTarget(kind: .oneDay) { return .date(.oneDay, target) }
        return nil
    }
}

@MainActor struct ManagerScheduleNextButton: View {
    let action: ManagerScheduleNextAction
    let world: ManagerWorld
    let identifier: String
    let onContinue: (ManagerScheduleNextAction, ManagerWorld) -> String?
    @State private var confirming = false
    @State private var confirmingOneDay = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure {
                Text(failure).managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(identifier + "Error")
            }
            if case .date(let kind, let target) = action {
                dateButton(action.title, kind: kind, target: target, presented: $confirming, id: identifier, primary: true)
                if kind == .nextGameDate, let oneDay = try? world.advanceDateTarget(kind: .oneDay), oneDay != target {
                    dateButton("하루 넘기기", kind: .oneDay, target: oneDay, presented: $confirmingOneDay,
                               id: identifier + "OneDay", primary: false)
                }
            } else {
                Button(action.title) { failure = onContinue(action, world) }
                    .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier(identifier)
            }
        }
    }

    private func dateButton(_ title: String, kind: ManagerAdvanceDateKind, target: String,
                            presented: Binding<Bool>, id: String, primary: Bool) -> some View {
        Button(title) { presented.wrappedValue = true }
            .buttonStyle(ManagementButtonStyle(variant: primary ? .primary : .secondary))
            .accessibilityIdentifier(id).accessibilityValue(target)
            .managementAlert("날짜를 진행할까요?", isPresented: presented, kind: .confirmation, identifier: id + "Dialog") {
            Button("날짜 진행 확정") {
                failure = onContinue(.date(kind, target), world)
            }.accessibilityIdentifier(id + "Confirm")
            Button("취소", role: .cancel) {}.accessibilityIdentifier(id + "Cancel")
        } message: {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(world.gameDate) → \(target)").accessibilityIdentifier(id + "DateRange")
                Text(world.dateAdvanceEffects)
            }
        }
    }
}

private extension ManagerWorld {
    func dateAdvanceMessage(to target: String) -> String {
        "\(gameDate) → \(target)\n" + dateAdvanceEffects
    }
    var dateAdvanceEffects: String {
        (training == nil
            ? "훈련 계획이 없어 훈련은 정산하지 않습니다."
            : "출발일부터 도착 전날까지 훈련·경기 부담·휴식을 날짜별로 정산합니다.")
            + "\n월말을 지나면 선수 급여를 정산합니다. 다음 경기는 자동으로 시작하지 않습니다."
    }
}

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
    @State private var showingTactics = false
    @State private var gameRoute: GameRoute?
    @State private var showingSeason = false
    @State private var showingTraining = false
    @State private var afterTraining: ManagerScheduleNextAction?
    @State private var preparedGame: GameRoute?
    @State private var seasonNavigation = ManagerSeasonNavigation()
    @State private var pendingSeasonFixtureID: UUID?
    @State private var gameFromSeason = false
    @State private var startIntent: ManagerStartMatchCommand?
    @State private var dateIntent: ManagerAdvanceDateCommand?
    @State private var startFailure: String?
    @State private var dateFailure: String?
    @State private var requestedDateKind: ManagerAdvanceDateKind?
    @State private var confirmingDate = false
    @State private var confirmingSeason = false
    @State private var seasonIntent: ManagerSeasonOpeningCommand?
    @State private var seasonOpenFailure: String?
    @State private var showingYearEndPayroll = false
    @State private var yearEndIntent: ManagerYearEndPayrollCommand?
    @State private var yearEndFailure: String?
    @State private var saving = false
    @AccessibilityFocusState private var focused: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var activeTeamID: String { world?.controlledClubID ?? career.teamID }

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
            if world != nil, failure == nil, page == nil { lockerDock }
          }.frame(width: viewport.size.width, height: viewport.size.height)
        }
        .foregroundStyle(ink).tint(gold)
        .background {
            if page == nil {
                GeometryReader { viewport in
                    Image("ManagerLockerroom").resizable().interpolation(.none).scaledToFill()
                        .frame(width: viewport.size.width, height: viewport.size.height).clipped()
                }.ignoresSafeArea()
            } else {
                ManagerInfoPalette.canvas.ignoresSafeArea()
            }
        }
        .background(page == nil ? Color(hex: 0x251b16) : ManagerInfoPalette.canvas).preferredColorScheme(.dark)
        .task { load() }
        .fullScreenCover(isPresented: $showingPreparation, onDismiss: preparationDidClose) {
            if let world {
                ManagerPreparationView(career: career, profileURL: profileURL, initialWorld: world, write: write,
                    onChange: { self.world = $0 }, onClose: { showingPreparation = false },
                    onStart: { fixture in
                        start(fixture, fromPreparation: true)
                    })
            }
        }
        .fullScreenCover(isPresented: $showingTactics, onDismiss: { focused = "tactics" }) {
            if let world {
                ManagerTacticsSetupView(career: career, store: commandStore, world: world, fixture: nil,
                    onChange: { accept($0) }, onClose: { showingTactics = false })
            }
        }
        .fullScreenCover(item: $gameRoute, onDismiss: gameDidClose) { route in
            if let world {
                ManagerGameView(career: career, profileURL: profileURL, initialWorld: world, fixtureID: route.id, write: write, commandStore: commandStore,
                    onChange: { accept($0) }, onClose: { gameRoute = nil },
                    onNext: gameFromSeason ? nil : { action, shown in
                        if let message = continueSchedule(action, shown: shown) { return message }
                        gameRoute = nil
                        return nil
                    })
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
        .fullScreenCover(isPresented: $showingTraining, onDismiss: trainingDidClose) {
            if let world {
                ManagerTrainingView(career: career, profileURL: profileURL, initialWorld: world, write: write,
                    onChange: { accept($0) }, onClose: { showingTraining = false },
                    onNext: { action, shown in
                        if let message = continueSchedule(action, shown: shown) { return message }
                        afterTraining = action; showingTraining = false
                        return nil
                    })
            }
        }
        .sheet(isPresented: $showingYearEndPayroll, onDismiss: { focused = "yearEndPayroll" }) {
            if let world, let summary = try? ManagerYearEndPayrollSummary(world: world, team: activeTeamID) {
                ManagerYearEndPayrollView(summary: summary, club: clubName(activeTeamID), gameDate: world.gameDate,
                    saving: saving, failure: yearEndFailure,
                    onSettle: { settleYearEndPayroll() }, onDismiss: { showingYearEndPayroll = false })
            }
        }
        .managementAlert(String((world?.seasonYear ?? 2026) + 1) + "년 개막", isPresented: $confirmingSeason, kind: .confirmation,
                         identifier: "managerSeasonOpeningDialog") {
            Button(String((world?.seasonYear ?? 2026) + 1) + "년 개막 확정", action: openNextSeason).accessibilityIdentifier("managerSeasonOpeningConfirm")
            Button("취소", role: .cancel) {}.accessibilityIdentifier("managerSeasonOpeningCancel")
        } message: {
            let accounting = world?.seasonYear == 2027
                ? "2027년 기록을 보관하고 남은 급여와 1~3월 계약 급여를 한 번 정산합니다."
                : "2026년 기록을 보관하고 남은 급여를 정산한 뒤 개막합니다."
            if let agreement = world?.jobs?.agreement {
                Text(accounting + "\n저장이 완료되면 " + clubName(agreement.offer.clubID) + "에 부임합니다.")
            } else {
                Text(accounting)
            }
        }
        .managementAlert("날짜를 진행할까요?", isPresented: $confirmingDate, kind: .confirmation,
                         identifier: "managerDateAdvanceDialog") {
            Button("날짜 진행 확정", action: advanceDate).accessibilityIdentifier("managerConfirmDateAdvance")
            Button("취소", role: .cancel) { }.accessibilityIdentifier("managerDateAdvanceCancel")
        } message: {
            if let world, let kind = requestedDateKind, let target = try? world.advanceDateTarget(kind: kind) {
                Text(world.dateAdvanceMessage(to: target))
            }
        }
    }

    private func header(width: CGFloat) -> some View {
        HStack(spacing: 8) {
            Button {
                if page != nil { page = nil } else { onReturn() }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left").foregroundStyle(gold).accessibilityHidden(true)
                    EntryBrand(width: min(160, width * 0.46), proportion: 1)
                        .accessibilityHidden(true)
                }.frame(minHeight: 44).padding(.trailing, 8).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("베이스볼 로드")
                .accessibilityHint(page == nil ? "감독 선택으로 이동" : "라커룸으로 이동")
                .accessibilityIdentifier(page == nil ? "managerReturnToRoster" : "managerWorldReturn")
                .accessibilityValue(page == nil ? qaValue(career.id.uuidString) : "")
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).padding(.vertical, 4)
            .frame(width: width).background(ManagerInfoPalette.canvas)
    }

    private var identity: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { clubIdentity; Spacer(minLength: 0); dateLabel }
            VStack(alignment: .leading, spacing: 8) { clubIdentity; dateLabel }
        }.padding(16).background(page == nil ? ManagerInfoPalette.canvas.opacity(0.86) : ManagerInfoPalette.panel)
            .id("worldTitle")
    }

    private var clubIdentity: some View {
        HStack(spacing: 10) {
            if let club = ClubIdentity.resolve(teamID: activeTeamID) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit().frame(width: 48, height: 48).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(clubName(activeTeamID)).managementFont(.sectionTitle).accessibilityIdentifier("managerOpenedClub")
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
        VStack(spacing: 12) {
            tacticsBoard(world)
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
                        let confirmation = world.playableConfirmation(for: fixture.id)
                        let game = world.play?.match(fixtureID: fixture.id)?.game
                        let actualStarter = game.map { $0.home.teamID == activeTeamID ? $0.home.starterID : $0.away.starterID }
                        let starter = (actualStarter ?? confirmation?.starterID).flatMap { id in world.players.first { $0.id == id } }
                        Text(starter?.name ?? "미확정").accessibilityIdentifier("managerConfirmedStarter")
                            .accessibilityValue(qaValue(starter?.id.uuidString ?? ""))
                    }.managementFont(.label)
                    if fixture.date > world.gameDate {
                        dateButton(.nextGameDate, target: try? world.advanceDateTarget(kind: .nextGameDate))
                    }
                    Button("경기 준비") { show("prepare") }
                        .buttonStyle(ManagementButtonStyle(variant: fixture.date == world.gameDate ? .primary : .secondary))
                        .accessibilityIdentifier("managerWorldPrepare")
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
                if (displayFixture(world)?.date ?? world.gameDate) <= world.gameDate,
                   let target = try? world.advanceDateTarget(kind: .nextGameDate) {
                    dateButton(.nextGameDate, target: target)
                }
                if let day = try? world.advanceDateTarget(kind: .oneDay) {
                    dateButton(.oneDay, target: day)
                } else if world.canOpenNextSeason {
                    Text(verbatim: "\(world.seasonYear)년 시즌 완료 · 150경기").managementFont(.sectionTitle).foregroundStyle(gold)
                    Button("\(world.seasonYear + 1)년 개막 " + (seasonOpenFailure == nil ? "준비" : "다시 시도")) {
                        confirmingSeason = true
                    }.buttonStyle(ManagementButtonStyle()).disabled(saving)
                        .accessibilityIdentifier("managerSeasonOpening")
                    if let agreement = world.jobs?.agreement {
                        Text(clubName(agreement.offer.clubID) + " · 개막 시 부임 예정")
                            .managementFont(.helper).accessibilityIdentifier("managerOpeningAppointment")
                    }
                    if let seasonOpenFailure {
                        Text(seasonOpenFailure).managementFont(.helper)
                            .accessibilityIdentifier("managerSeasonOpeningError")
                    }
                } else if world.canReview2028Payroll {
                    yearEndPayrollCard(world)
                } else if world.play?.activeMatch == nil, world.nextFixture == nil {
                    Text(dateLockReason(world)).managementFont(.helper)
                }
            }.padding(16).background(ManagerInfoPalette.canvas.opacity(0.94))
                .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule))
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
            if world.leagueID == "domestic-first" { financeCard(world) }
            Text("선수단 \(world.roster(activeTeamID).count)명 · 시즌 \(world.rules.gamesPerTeam)경기")
                .managementFont(.label).padding(12).background(Color(hex: 0x36271c))
                .accessibilityIdentifier("managerWorldSummary")
                .accessibilityValue(qaValue(world.id.uuidString + "/" + String(world.revision)))
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func financeCard(_ world: ManagerWorld) -> some View {
        let finance = world.finances
        let account = finance?.account(for: activeTeamID)
        let budget: Int? = if world.market != nil || world.seasonRollover?.preseasonPaidThrough != nil {
            try? ManagerTransferRules.balance(in: world, team: activeTeamID).available
        } else if let finance, let account, let committed = try? finance.committed(for: account) {
            account.openingCash - committed - ManagerCoachUpgradeRules.spent(in: world)
        } else { nil }
        return VStack(alignment: .leading, spacing: 8) {
            Text("구단 재정").managementFont(.sectionTitle).foregroundStyle(gold).accessibilityAddTraits(.isHeader)
            if let budget {
                Text("지금 쓸 수 있는 금액").managementFont(.helper)
                Text(ManagerClubFinanceView.shortWon(budget)).managementFont(.metric).monospacedDigit()
                    .accessibilityLabel("가용 예산 " + ManagerClubFinanceView.exactWon(budget))
            } else {
                Text("다음 날짜 진행부터 예산을 확정합니다.").managementFont(.helper)
                    .foregroundStyle(ManagerInfoPalette.muted)
            }
            if let opening = world.seasonRollover?.budgets.first(where: { $0.account.teamID == activeTeamID }) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(world.seasonYear)년 개막 예산 확정").managementFont(.label).foregroundStyle(gold)
                        .accessibilityIdentifier("managerOpeningBudget")
                    Text("전년 급여 마감 " + ManagerClubFinanceView.exactWon(opening.closingPayroll)).managementFont(.helper)
                    Text("이월 현금 " + ManagerClubFinanceView.exactWon(opening.carriedCash)).managementFont(.helper)
                    Text("개막 보전금 " + ManagerClubFinanceView.exactWon(opening.assistance)).managementFont(.helper)
                    if let payroll = opening.preseasonPayroll {
                        Text("1~3월 계약 급여 지급 " + ManagerClubFinanceView.exactWon(payroll))
                            .managementFont(.helper).accessibilityIdentifier("managerOpeningPreseasonPayroll")
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            Button("구단 재정 보기") { show("finance") }
                .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                .accessibilityIdentifier("managerFinanceOpen")
                .accessibilityFocused($focused, equals: "finance")
            marketButton
            Button("감독직 센터") { show("jobs") }
                .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                .accessibilityIdentifier("managerWorld-jobs")
                .accessibilityFocused($focused, equals: "jobs").id("jobs")
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(ManagerInfoPalette.panel)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule)).id("finance")
    }

    private var marketButton: some View {
        Button("이적시장 열기") { show("market") }
            .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
            .accessibilityIdentifier("managerWorld-market")
    }

    private func tacticsBoard(_ world: ManagerWorld) -> some View {
        let state = world.preparation
        let plan = state?.teamTacticsPlan ?? .balanced
        let base = ManagerTacticsDisplay.defaultName(state?.defaultPreset())
        let values = ManagerTacticsDisplay.values(plan)
        return VStack(alignment: .leading, spacing: 8) {
            Text("내 팀 전술").managementFont(.sectionTitle).foregroundStyle(gold)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 4) {
                Text("팀 기본 · " + base).managementFont(.label).foregroundStyle(gold)
                Text(values.joined(separator: " · ")).managementFont(.helper)
                    .fixedSize(horizontal: false, vertical: true)
            }.accessibilityElement(children: .ignore)
                .accessibilityLabel("팀 기본 · " + base)
                .accessibilityValue(values.joined(separator: ", "))
                .accessibilityIdentifier("managerTeamTacticsSummary")
            if let active = world.play?.activeMatch {
                let sourceID = active.game.tactics?.openingSetupID
                let singleGame = state?.fixtureTactics(active.game.fixture.id, asOf: active.startedRevision)?.id == sourceID
                    && sourceID != nil
                Text(singleGame ? "진행 중 · 이번 경기만 변경" : "진행 중 · 시작 전술 유지")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerLockerFixtureTacticsScope")
            } else if let fixture = world.nextFixture {
                let changed = state?.fixtureTactics(fixture.id)?.plan != nil
                Text((fixture.date == world.gameDate ? "오늘 경기" : "다음 경기") + (changed ? " · 이번 경기만 변경" : " · 팀 기본 사용"))
                    .managementFont(.helper).foregroundStyle(changed ? gold : ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerLockerFixtureTacticsScope")
            }
            Button("전술 관리") { showingTactics = true }
                .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                .accessibilityIdentifier("managerTeamTacticsOpen")
                .accessibilityFocused($focused, equals: "tactics")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(ManagerInfoPalette.canvas.opacity(0.94))
            .overlay(Rectangle().strokeBorder(Color(hex: 0xbd9362)))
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

    private var lockerDock: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 0) {
            menu("roster", icon: "person.2.fill")
            menu("training", icon: "figure.strengthtraining.traditional")
            menu("schedule", icon: "calendar")
            menu("season", icon: "chart.bar.fill")
        }.background(ManagerInfoPalette.canvas)
            .overlay(alignment: .top) { Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1) }
            .accessibilityIdentifier("managerLockerDock")
    }

    private func menu(_ key: String, icon: String) -> some View {
        Button { show(key) } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).foregroundStyle(gold).accessibilityHidden(true)
                Text(title(key)).managementFont(.label).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(5).frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.plain)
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
                let roster = world.roster(activeTeamID)
                let pitchers = roster.filter { $0.role == .pitcher }.count
                Text("\(roster.count)명 · 투수 \(pitchers)명 · 야수 \(roster.count - pitchers)명")
                    .managementFont(.label).accessibilityIdentifier("managerRosterCount")
                if world.leagueID == "domestic-first" { marketButton }
                ManagerInfoRosterView(world: world, teamID: activeTeamID)
            } else if key == "finance" {
                ManagerClubFinanceView(world: world, teamID: activeTeamID)
            } else if key == "jobs" {
                ManagerAppointmentsView(world: world) { command in
                    accept(try commandStore.manageJob(command, for: career))
                }
            } else if key == "market" {
                ManagerTransferMarketView(world: world) { command in
                    accept(try commandStore.transfer(command, for: career))
                }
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
            let confirmed = world.playableConfirmation(for: fixture.id)
            Button(startFailure == nil ? "경기 시작" : "같은 경기 시작 다시 시도") { _ = start(fixture) }
                .buttonStyle(ManagementButtonStyle()).disabled(confirmed == nil || saving || world.play?.activeMatch != nil)
                .accessibilityIdentifier("managerMatchStart").accessibilityValue(qaValue(fixture.id.uuidString))
            if confirmed == nil { Text("오늘의 경기 편성을 확정하면 시작할 수 있습니다.").managementFont(.helper) }
        }
    }

    private func dateButton(_ kind: ManagerAdvanceDateKind, target: String?) -> some View {
        let title = kind == .oneDay ? "하루 넘기기" : "다음 경기일로 이동"
        return Button(title) {
            requestedDateKind = kind; confirmingDate = true
        }.buttonStyle(ManagementButtonStyle(variant: kind == .oneDay ? .secondary : .primary, compact: true)).disabled(target == nil || saving)
            .accessibilityIdentifier(kind == .oneDay ? "managerAdvanceOneDay" : "managerAdvanceNextGameDate")
            .accessibilityValue(target ?? "")
    }

    private func dateLockReason(_ world: ManagerWorld) -> String {
        do { _ = try world.advanceDateTarget(kind: .oneDay); return "" }
        catch { return error.localizedDescription }
    }

    @ViewBuilder private func yearEndPayrollCard(_ world: ManagerWorld) -> some View {
        if let summary = try? ManagerYearEndPayrollSummary(world: world, team: activeTeamID) {
            Text("2028년 시즌 완료 · 150경기").managementFont(.sectionTitle).foregroundStyle(gold)
            Text(summary.completed ? "12월 31일 연말 마감 완료" : "12월 31일 마감 전")
                .managementFont(.label).accessibilityIdentifier("managerYearEndStatus")
            Text((summary.completed ? "9~12월 지급 완료 " : "9~12월 지급 예정 ")
                 + ManagerClubFinanceView.exactWon(summary.total))
                .managementFont(.body).accessibilityIdentifier("managerYearEndAmount")
            Text(summary.contractsText).managementFont(.helper)
                .accessibilityIdentifier("managerYearEndContracts")
            Button(summary.completed ? "연말 명세 보기" : "연말 정산 검토") { showingYearEndPayroll = true }
                .buttonStyle(ManagementButtonStyle()).disabled(saving)
                .accessibilityIdentifier("managerYearEndOpen").accessibilityFocused($focused, equals: "yearEndPayroll")
        } else {
            Text("연말 급여 명세를 확인할 수 없습니다. 저장을 다시 불러온 뒤 확인해 주세요.")
                .managementFont(.helper)
        }
    }

    private func settleYearEndPayroll() {
        guard let world, world.canReview2028Payroll, world.finances?.yearEnd == nil, !saving else { return }
        let command = yearEndIntent.flatMap {
            $0.expectedRevision == world.revision && $0.expectedGameDate == world.gameDate ? $0 : nil
        } ?? ManagerYearEndPayrollCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate)
        yearEndIntent = command
        saving = true
        defer { saving = false }
        do {
            accept(try commandStore.settle2028Payroll(command, for: career))
            yearEndFailure = nil
        } catch {
            yearEndFailure = "정산하지 못했습니다. 다시 시도해 주세요.\n" + error.localizedDescription
        }
    }

    private func displayFixture(_ world: ManagerWorld) -> ManagerWorldFixture? {
        world.play?.activeMatch?.game.fixture ?? world.controlledFixtures.first { $0.date == world.gameDate } ?? world.nextFixture
    }

    private func nextStarter(in world: ManagerWorld) -> ManagerWorldPlayer? {
        if let savedID = world.play?.nextStarters[activeTeamID] {
            return world.roster(activeTeamID).first { $0.id == savedID }
        }
        let upcoming = world.nextFixture.flatMap { next in world.preparation?.confirmations.first { $0.fixtureID == next.id }?.lineup }
        let recentGame = displayFixture(world).flatMap { world.play?.match(fixtureID: $0.id)?.game }
        let recentLineup = recentGame.map { $0.home.teamID == activeTeamID ? $0.home.lineup : $0.away.lineup }
        guard let lineup = upcoming ?? world.preparation?.defaults?.lineup ?? recentLineup,
              let id = world.nextRotationStarter(in: lineup, teamID: activeTeamID) else { return nil }
        return world.roster(activeTeamID).first { $0.id == id }
    }

    private func start(_ fixture: ManagerWorldFixture, fromPreparation: Bool = false) -> String? {
        guard !saving, let current = world,
              current.gameDate == fixture.date, current.play?.activeMatch == nil,
              let confirmation = current.playableConfirmation(for: fixture.id) else {
            return "오늘의 저장된 경기 편성을 다시 확인해 주세요."
        }
        if let startIntent, startIntent.expectedRevision != current.revision || startIntent.expectedGameDate != current.gameDate || startIntent.fixtureID != fixture.id || startIntent.confirmationID != confirmation.id {
            self.startIntent = nil
        }
        let command = startIntent ?? ManagerStartMatchCommand(id: UUID(), expectedRevision: current.revision,
            expectedGameDate: current.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id)
        startIntent = command; saving = true
        defer { saving = false }
        do {
            let saved = try commandStore.startMatch(command, for: career)
            accept(saved)
            let route = GameRoute(id: fixture.id)
            if fromPreparation { preparedGame = route; showingPreparation = false }
            else { gameRoute = route }
            return nil
        } catch {
            let message = "경기 시작 저장 실패\n" + error.localizedDescription
            startFailure = message
            return message
        }
    }

    private func advanceDate() {
        guard let kind = requestedDateKind ?? dateIntent?.kind else { return }
        _ = commitDateAdvance(kind: kind)
    }

    private func commitDateAdvance(kind: ManagerAdvanceDateKind) -> Bool {
        guard !saving, let current = world else { return false }
        if let dateIntent, dateIntent.expectedRevision != current.revision || dateIntent.expectedGameDate != current.gameDate || dateIntent.kind != kind {
            self.dateIntent = nil
        }
        let command = dateIntent ?? ManagerAdvanceDateCommand(id: UUID(), expectedRevision: current.revision, expectedGameDate: current.gameDate, kind: kind)
        dateIntent = command; saving = true
        defer { saving = false }
        do {
            accept(try commandStore.advanceDate(command, for: career))
            requestedDateKind = nil
            return true
        } catch {
            dateFailure = "날짜 진행 실패\n" + error.localizedDescription
            return false
        }
    }

    private func continueSchedule(_ action: ManagerScheduleNextAction, shown: ManagerWorld) -> String? {
        let stale = "일정이 달라졌습니다. 최신 저장 자료를 확인해 주세요."
        guard let world, !saving, world.revision == shown.revision, world.gameDate == shown.gameDate else { return stale }
        if case .date(let kind, let target) = action {
            guard (try? world.advanceDateTarget(kind: kind)) == target else { return stale }
            return commitDateAdvance(kind: kind) ? nil : (dateFailure ?? stale)
        }
        return ManagerScheduleNextAction.resolve(world) == action ? nil : stale
    }

    private func openNextSeason() {
        guard !saving, let current = world else { return }
        let command = seasonIntent ?? ManagerSeasonOpeningCommand(id: UUID(), expectedRevision: current.revision,
                                                                  expectedGameDate: current.gameDate)
        seasonIntent = command
        saving = true
        defer { saving = false }
        do {
            accept(try commandStore.openNextSeason(command, for: career))
            seasonIntent = nil
            seasonOpenFailure = nil
        } catch {
            seasonOpenFailure = "개막 상태를 확인하지 못했습니다. 다시 시도해 주세요."
        }
    }

    private func accept(_ saved: ManagerWorld) {
        world = saved; failure = nil; startFailure = nil; dateFailure = nil; startIntent = nil; dateIntent = nil
    }

    private func show(_ key: String) {
        opener = key
        if key == "prepare" { showingPreparation = true }
        else if key == "training" { showingTraining = true }
        else if key == "season" || key == "schedule" {
            if key == "schedule" || seasonNavigation.tab == .schedule {
                seasonNavigation = ManagerSeasonNavigation(tab: key == "schedule" ? .schedule : .standings)
            }
            showingSeason = true
        }
        else { page = key }
    }
    private func seasonDidClose() {
        if let fixture = pendingSeasonFixtureID {
            pendingSeasonFixtureID = nil; gameFromSeason = true; gameRoute = GameRoute(id: fixture)
        } else { focused = opener ?? "season" }
    }
    private func gameDidClose() {
        reloadWorld()
        if gameFromSeason { gameFromSeason = false; showingSeason = world != nil }
    }
    private func preparationDidClose() {
        if let preparedGame {
            self.preparedGame = nil; gameRoute = preparedGame
        } else { reloadWorld() }
    }
    private func trainingDidClose() {
        let action = afterTraining
        afterTraining = nil
        reloadWorld()
        guard let world else { return }
        switch action {
        case .prepare? where world.nextFixture?.date == world.gameDate && world.play?.activeMatch == nil:
            show("prepare")
        case .resume(let id)? where world.play?.activeMatch?.game.fixture.id == id:
            gameRoute = GameRoute(id: id)
        default: focused = "training"
        }
    }
    private func title(_ key: String) -> String {
        ["prepare": "경기 준비", "roster": "선수단", "training": "훈련", "market": "영입 시장", "schedule": "일정", "season": "시즌 기록", "finance": "구단 재정", "jobs": "감독직 센터"] [key] ?? "감독실"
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


@MainActor private struct ManagerYearEndPayrollSummary {
    let completed: Bool
    let months: [ManagerMonthlyPayroll]
    let balanceBefore: Int
    let balanceAfter: Int
    let contracts: [ManagerWorldPlayer]

    var total: Int { months.reduce(0) { $0 + $1.total } }
    var contractsText: String {
        guard !contracts.isEmpty else { return "만료 계약 없음" }
        return (completed ? "만료 계약 " : "만료 예정 ") + "\(contracts.count)건"
    }

    init(world: ManagerWorld, team: String) throws {
        guard world.canReview2028Payroll else { throw ManagerWorldError.conflict }
        let receipt = world.finances?.yearEnd
        let ledger = try ManagerTransferRules.monthlyPayroll(in: world, team: team)
        let targets = receipt?.monthEnds ?? ledger.filter { !$0.paid }.map(\.date)
        let rows = ledger.filter { targets.contains($0.date) }
        guard !rows.isEmpty else { throw ManagerWorldError.invalidFile }
        completed = receipt != nil
        months = rows
        let before = try ManagerTransferRules.balance(in: world, team: team, through: receipt?.command.expectedRevision ?? world.revision)
        balanceBefore = before.cash
        balanceAfter = before.cash - rows.reduce(0) { $0 + $1.total }
        let carried = world.seasonRollover?.carriedContracts?.filter { $0.terms.buyerID == team }.map(\.terms.playerID) ?? []
        let acquired = world.market?.deals.compactMap { entry in
            entry.deal.flatMap { $0.buyerID == team ? $0.playerID : nil }
        } ?? []
        let covered = Set(carried + acquired)
        contracts = world.ownedRoster(team).filter { covered.contains($0.id) }
    }
}

private struct ManagerYearEndPayrollView: View {
    let summary: ManagerYearEndPayrollSummary
    let club: String
    let gameDate: String
    let saving: Bool
    let failure: String?
    let onSettle: () -> Void
    let onDismiss: () -> Void
    @State private var confirming = false
    @State private var showingContracts = false
    @AccessibilityFocusState private var focusedResult: Bool
    @AccessibilityFocusState private var focusedReview: Bool
    @AccessibilityFocusState private var focusedConfirmation: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private let paper = Color(hex: 0xf7f1df)
    private let paperInk = Color(hex: 0x18343f)
    private let paperMuted = Color(hex: 0x4b5a5b)
    private let paperRule = Color(hex: 0xc9c0ab)
    private let paperBand = Color(hex: 0xede6d4)
    private let paidInk = Color(hex: 0x245844)
    private let pendingInk = Color(hex: 0x754809)
    private var stackedRows: Bool { typeSize >= .xxLarge }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    payrollDocument
                    if let failure {
                        Text(failure).managementFont(.helper).accessibilityIdentifier("managerYearEndError")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }.accessibilityIdentifier("managerYearEndScroll")
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !summary.completed {
                        Button("연말 정산 확정") { confirming = true }
                            .buttonStyle(ManagementButtonStyle()).disabled(saving)
                            .accessibilityIdentifier("managerYearEndReviewConfirm")
                            .accessibilityFocused($focusedReview)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .frame(maxWidth: .infinity).background(ManagerInfoPalette.canvas)
                    }
                }
                .background(ManagerInfoPalette.canvas).foregroundStyle(ManagerInfoPalette.ink)
                .navigationTitle("연말 급여 명세").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("닫기", action: onDismiss).accessibilityIdentifier("managerYearEndClose")
                    }
                }
        }.allowsHitTesting(!confirming).accessibilityHidden(confirming)
            .overlay { if confirming { confirmation } }
            .interactiveDismissDisabled(confirming)
            .onChange(of: summary.completed) { _, complete in
                if complete { focusedResult = true }
            }
    }

    private var payrollDocument: some View {
        VStack(alignment: .leading, spacing: 14) {
            documentHeader
            settlementTotals
            documentRule
            monthlyTable
            documentRule
            contractStatement
            Text("회계 마감만 기록합니다. 경기 날짜는 유지되며 2029년은 시작하지 않습니다.")
                .managementFont(.helper).foregroundStyle(paperMuted)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(14).frame(maxWidth: 560, alignment: .leading)
            .foregroundStyle(paperInk).background(paper)
            .overlay(alignment: .top) {
                Rectangle().fill(ManagerInfoPalette.gold).frame(height: 3).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
    }

    private var documentHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(club + " · 구단 재정").managementFont(.helper).foregroundStyle(paperMuted)
                .accessibilityIdentifier("managerYearEndDocumentClub")
            Text("연말 급여 지급 명세서").managementFont(.sectionTitle)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("managerYearEndDocumentTitle")
            Text(summary.completed ? "12월 31일 연말 마감 완료" : "12월 31일 마감 전")
                .managementFont(.helper).foregroundStyle(summary.completed ? paidInk : pendingInk)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(summary.completed ? Color(hex: 0xe0eadc) : Color(hex: 0xf2e4c7))
                .accessibilityFocused($focusedResult).accessibilityIdentifier("managerYearEndStatementStatus")
            VStack(alignment: .leading, spacing: 5) {
                documentField("급여 귀속 기간", "2028년 9~12월")
                documentField("회계 기준일", "2028년 12월 31일")
                documentField("경기 기준일", gameDate)
            }.padding(.top, 3)
        }
    }

    private var documentRule: some View {
        Rectangle().fill(paperRule).frame(height: 1).accessibilityHidden(true)
    }

    private var monthlyTable: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("월별 지급 내역").managementFont(.label)
                .accessibilityAddTraits(.isHeader).padding(.bottom, 3)
            Text("단위 · 원").managementFont(.helper).foregroundStyle(paperMuted)
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.bottom, 7)
            if !stackedRows {
                HStack(spacing: 8) {
                    Text("귀속 월말").frame(width: 79, alignment: .leading)
                    Text("지급 상태").frame(width: 65, alignment: .leading)
                    Spacer(minLength: 2)
                    Text("지급액")
                }.managementFont(.helper).foregroundStyle(paperMuted)
                    .padding(.horizontal, 7).padding(.vertical, 7).background(paperBand)
                    .accessibilityHidden(true)
            }
            ForEach(summary.months) { month in
                monthRow(month)
                documentRule
            }
            paperAmount("합계", summary.total)
                .padding(7).background(paperBand)
        }
    }

    private func monthRow(_ month: ManagerMonthlyPayroll) -> some View {
        let parts = month.date.split(separator: "-")
        let due: String = if parts.count == 3, let number = Int(parts[1]), let day = Int(parts[2]) {
            "\(number)월 \(day)일"
        } else { month.date }
        let status = month.paid ? "지급 완료" : "지급 예정"
        let number = statementNumber(month.total)
        let ink = month.paid ? paidInk : pendingInk
        let stacked = VStack(alignment: .leading, spacing: 4) {
            Text(due)
            Text(status).foregroundStyle(ink)
            Text(number).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
        return Group {
            if stackedRows { stacked }
            else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(due).frame(width: 79, alignment: .leading)
                        Text(status).foregroundStyle(ink)
                            .frame(width: 65, alignment: .leading)
                        Spacer(minLength: 2)
                        Text(number).monospacedDigit().fixedSize()
                    }
                    stacked
                }
            }
        }.managementFont(.helper).padding(.horizontal, 7).padding(.vertical, 10)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(month.date + " · " + status + " " + number + "원")
            .accessibilityIdentifier("managerYearEndMonth-" + month.date)
    }

    private var settlementTotals: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("정산 내역 · 원").managementFont(.helper)
                .foregroundStyle(paperMuted).accessibilityAddTraits(.isHeader)
            paperAmount(summary.completed ? "총 지급액" : "총 지급 예정액", summary.total, primary: true)
                .accessibilityIdentifier("managerYearEndDocumentTotal")
            documentRule
            paperAmount("정산 전 잔액", summary.balanceBefore)
                .accessibilityIdentifier("managerYearEndDocumentBefore")
            paperAmount(summary.completed ? "정산 후 잔액" : "정산 후 예상 잔액", summary.balanceAfter)
                .accessibilityIdentifier("managerYearEndDocumentAfter")
        }.padding(10).background(paperBand)
    }

    private var contractStatement: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("계약 종료 내역").managementFont(.label).accessibilityAddTraits(.isHeader)
            if summary.contracts.isEmpty {
                Text(summary.contractsText).managementFont(.helper).foregroundStyle(paperMuted)
            } else {
                Button {
                    showingContracts.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Text(summary.contractsText).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: showingContracts ? "chevron.down" : "chevron.right")
                            .imageScale(.small).accessibilityHidden(true)
                    }.managementFont(.helper).foregroundStyle(paperInk)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityValue(showingContracts ? "펼침" : "접힘")
                    .accessibilityIdentifier("managerYearEndContractsDisclosure")
                if showingContracts {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(summary.contracts) { player in
                            documentField(player.name, summary.completed ? "12월 31일 만료" : "12월 31일 종료 예정")
                        }
                    }.padding(.bottom, 8)
                }
            }
        }
    }

    private func documentField(_ label: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(label).foregroundStyle(paperMuted).fixedSize()
                Spacer(minLength: 0)
                Text(value).fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(label).foregroundStyle(paperMuted)
                Text(value)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.managementFont(.helper)
    }

    private func statementNumber(_ amount: Int) -> String {
        amount.formatted(.number.locale(Locale(identifier: "ko_KR")))
    }

    private func paperAmount(_ label: String, _ amount: Int, primary: Bool = false) -> some View {
        let number = statementNumber(amount)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label).fixedSize()
                Spacer(minLength: 0)
                Text(number).monospacedDigit().managementFont(primary ? .sectionTitle : .helper).fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                Text(number).monospacedDigit().managementFont(primary ? .label : .helper)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.managementFont(.helper)
            .accessibilityElement(children: .ignore).accessibilityLabel(label + " " + number + "원")
    }

    private var confirmation: some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        let buttons = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return ZStack {
            Color.black.opacity(0.58).ignoresSafeArea().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                Text("2028년을 마감할까요?").managementFont(.sectionTitle)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($focusedConfirmation)
                ViewThatFits(in: .vertical) {
                    confirmationDetails.fixedSize(horizontal: false, vertical: true)
                    ScrollView { confirmationDetails }
                        .accessibilityIdentifier("managerYearEndConfirmDetails")
                }
                buttons {
                    Button("돌아가기", action: dismissConfirmation)
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .accessibilityIdentifier("managerYearEndCancel")
                    Button("연말 정산 확정") {
                        confirming = false
                        onSettle()
                    }.buttonStyle(ManagementButtonStyle(compact: true))
                        .disabled(saving).accessibilityIdentifier("managerYearEndConfirm")
                }.fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            }.padding(16).frame(maxWidth: 380, alignment: .leading)
                .background(ManagerInfoPalette.panel, in: shape)
                .overlay { shape.strokeBorder(ManagerInfoPalette.gold, lineWidth: 1).allowsHitTesting(false) }
                .foregroundStyle(ManagerInfoPalette.ink)
                .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                .accessibilityIdentifier("managerYearEndDialog")
                .accessibilityAction(.escape) { dismissConfirmation() }
                .task { focusedConfirmation = true }
                .padding(.horizontal, 16).padding(.vertical, 24)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var confirmationDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("9~12월 지급", summary.total)
            row("정산 후 잔액", summary.balanceAfter)
            Text(summary.contractsText + " · 12월 31일 기준")
            Text("2029년은 시작하지 않습니다.")
        }.managementFont(.label).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dismissConfirmation() {
        confirming = false
        focusedReview = true
    }

    private func row(_ label: String, _ amount: Int) -> some View {
        let money = ManagerClubFinanceView.exactWon(amount)
        return ViewThatFits(in: .horizontal) {
            HStack { Text(label).fixedSize(); Spacer(minLength: 10); Text(money).monospacedDigit().fixedSize() }
            VStack(alignment: .leading, spacing: 3) { Text(label); Text(money).monospacedDigit() }
        }.managementFont(.label).accessibilityElement(children: .ignore).accessibilityLabel(label + " " + money)
    }
}

private struct ManagerClubFinanceView: View {
    let world: ManagerWorld
    let teamID: String

    static func exactWon(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "ko_KR"))) + "원"
    }

    static func shortWon(_ value: Int) -> String {
        guard value >= 10_000_000 else { return exactWon(value) }
        let tenths = value / 10_000_000
        return "\(tenths / 10).\(tenths % 10)억 원"
    }

    var body: some View {
        let usesContractLedger = world.market != nil || world.seasonRollover?.preseasonPaidThrough != nil
        if let finances = world.finances, let account = finances.account(for: teamID),
           let months = try? (usesContractLedger ? ManagerTransferRules.monthlyPayroll(in: world, team: teamID) : finances.monthlyPayroll(for: account)) {
            let marketBalance = usesContractLedger ? try? ManagerTransferRules.balance(in: world, team: teamID) : nil
            let paid = marketBalance?.paid ?? months.filter(\.paid).reduce(0) { $0 + $1.total }
            let remaining = months.filter { !$0.paid }.reduce(0) { $0 + $1.total }
            let upgrades = teamID == world.controlledClubID ? ManagerCoachUpgradeRules.spent(in: world) : 0
            let cash = marketBalance?.cash ?? (account.openingCash - paid - upgrades)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("지금 쓸 수 있는 금액").managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
                    Text(Self.shortWon(marketBalance?.available ?? (cash - remaining))).managementFont(.metric).monospacedDigit()
                        .accessibilityLabel(Self.exactWon(marketBalance?.available ?? (cash - remaining)))
                        .accessibilityIdentifier("managerFinanceAvailable")
                    Text("선수에게 지급하기로 한 금액을 뺀 잔액입니다.").managementFont(.helper)
                        .foregroundStyle(ManagerInfoPalette.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(ManagerInfoPalette.panel)
                VStack(spacing: 7) {
                    amount("현재 잔액", cash)
                    amount("남은 지급 약정", remaining)
                    amount("누적 급여 지급", paid)
                    amount("누적 코치 강화 지출", upgrades)
                        .accessibilityIdentifier("managerFinanceCoachExpenses")
                    if let marketBalance {
                        amount("받은 이적료", marketBalance.feesIn)
                        amount("지급 이적료", marketBalance.feesOut)
                        amount("제안 임시 예약", marketBalance.held)
                    }
                }.padding(12).background(ManagerInfoPalette.panel).accessibilityIdentifier("managerFinanceBalances")
                VStack(alignment: .leading, spacing: 10) {
                    Text("월급 일정").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                    if let next = months.first(where: { !$0.paid }) { payroll(next) }
                    if let last = months.last(where: \.paid) { payroll(last) }
                    DisclosureGroup("전체 월별 원장") {
                        VStack(alignment: .leading, spacing: 8) { ForEach(months) { payroll($0, primary: false) } }
                            .padding(.top, 6)
                    }.tint(ManagerInfoPalette.gold).accessibilityIdentifier("managerFinanceLedger")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(ManagerInfoPalette.panel)
                DisclosureGroup("선수별 월급 보기") {
                    let displayMonth = months.first(where: { !$0.paid }) ?? months.last
                    let players = Dictionary(uniqueKeysWithValues: world.players.map { ($0.id, $0.name) })
                    if let displayMonth,
                       let due = try? (usesContractLedger ? ManagerTransferRules.playerPayroll(in: world, team: teamID, month: displayMonth.date) : finances.playerPayroll(for: account, month: displayMonth.date)) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(displayMonth.date + (displayMonth.paid ? " 지급 완료" : " 지급 예정"))
                                .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                            ForEach(due.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                                if let wage = due[id] {
                                    VStack(alignment: .leading, spacing: 3) {
                                        amount(players[id] ?? "선수", wage)
                                        if !usesContractLedger, let salary = account.salaries.first(where: { $0.playerID == id }) {
                                            Text("계약 연봉 " + Self.shortWon(salary.annualWon))
                                                .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                                        }
                                    }
                                }
                            }
                        }.padding(.top, 8)
                    }
                }.managementFont(.label).padding(12).background(ManagerInfoPalette.panel)
                    .accessibilityIdentifier("managerFinanceSalaries")
                Text(world.seasonYear == 2028
                    ? (world.finances?.yearEnd == nil
                       ? "경기 기간에는 월말에 급여를 지급합니다. 시즌 종료 뒤 남은 급여는 라커룸에서 연말 정산을 확정하면 지급합니다."
                       : "시즌 종료 후 남은 급여는 12월 31일 회계 마감으로 지급했습니다. 경기 기준일은 바뀌지 않습니다.")
                    : "게임 속 월말을 지날 때 급여를 자동 지급합니다. 현재 시즌 일정이 끝난 뒤의 월급은 지급 약정으로 남습니다. 금액은 게임 속 계약 기준이며 예상 몸값과 다릅니다.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            }.fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("아직 시작하지 않은 회계 원장").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                Text("다음 날짜를 확정하면 구단별 예산과 선수 연봉이 정해집니다. 이전 날짜의 급여는 차감하지 않습니다.")
                    .managementFont(.body).foregroundStyle(ManagerInfoPalette.ink)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
                .accessibilityIdentifier("managerFinancePending")
        }
    }

    private func amount(_ label: String, _ value: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(label).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                Text(Self.exactWon(value)).fixedSize().monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                Text(Self.exactWon(value)).monospacedDigit()
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.managementFont(.label).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    private func payroll(_ period: ManagerMonthlyPayroll, primary: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            amount(period.date, period.total)
            Text(period.paid ? "지급 완료" : "지급 예정").managementFont(.helper)
                .foregroundStyle(period.paid ? Color(hex: 0x97d8bb) : ManagerInfoPalette.gold)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(8).background(ManagerInfoPalette.canvas)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(primary ? (period.paid ? "managerFinanceLastPay" : "managerFinanceNextPay")
                                     : "managerFinancePay-" + period.date)
    }
}
