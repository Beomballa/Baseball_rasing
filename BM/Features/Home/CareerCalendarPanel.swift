import SwiftUI
import SwiftData

struct CareerCalendarPanel: View {
    @Environment(\.modelContext) private var context
    let player: CareerPlayer
    let state: CareerCalendarState
    let schools: [School]
    let transition: CareerTransition
    var compact = false
    var progressionOnly = false
    var onTraining: (() -> Void)? = nil
    var onOpenMatch: (() -> Void)? = nil
    var onOpenRecords: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showSchedule = false
    @State private var showRest = false
    @State private var showHelp = false
    @State private var confirmBirthday = false
    @State private var chooseAdvanceGoal = false
    @State private var errorMessage: String?
    @State private var summary = ""
    @State private var advancing = false
    @State private var receipt: CalendarAdvanceSummary?
    @State private var receiptFailure: String?
    @State private var scoutNotices: [CalendarScoutNotice] = []
    @State private var scoutNoticeError: String?
    #if DEBUG
    @State private var verificationSaveCount=0
    @State private var verificationFailureUsed=false
    #endif

    @State private var scheduleRetry = 0
    private var hasAction: Bool { state.hasAction(on: player.gameDate) }
    private func teamName(_ id: String) -> String { CareerTeamDirectory.name(id,schools:schools) }
    @Query private var trainingRecords: [CareerTrainingRecord]
    private var trainingPending: Bool { trainingRecords.contains { $0.playerID == player.id && !$0.completed } }
    private var trainedToday: Bool { trainingRecords.contains { $0.playerID == player.id && $0.gameDate == player.gameDate && $0.completed } }
    @Query private var gameRecords: [CareerMatchRecord]
    @Query private var evaluations: [CareerContractEvaluation]
    private var evaluationUnread: Bool {evaluations.contains {$0.playerID == player.id && !$0.acknowledged}}
    private func detail(_ fixture: SeasonFixture) -> String {
        let id=(try? state.teamID(for:player,on:fixture.date)) ?? player.schoolID
        return "\(ManagementDisplay.date(fixture.date.description)) · \(teamName(fixture.opponent(of:id))) · \(fixture.homeID == id ? "홈" : "원정")"
    }
    private func run(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
    /// Notice tracking is optional: an unreadable report must not block normal date progression.
    private func scoutBaseline() -> Set<String>? {
        do {
            let rows = try ScoutingObservationStore.reports(player: player, calendar: state, in: context)
            scoutNoticeError = nil
            return Set(rows.map(\.key))
        } catch {
            scoutNoticeError = "관찰 알림을 확인하지 못했습니다. 관찰 보고서에서 직접 확인해 주세요."
            return nil
        }
    }
    private func updateScoutNotices(before: Set<String>?, startDate: String, lastSavedDate: String) {
        guard let before, lastSavedDate > startDate else { return }
        do {
            let rows = try ScoutingObservationStore.reports(player: player, calendar: state, in: context)
            let after = try rows.map { CalendarScoutNotice(key: $0.key, observation: try $0.snapshot()) }
            let added = CalendarProgression.newScoutNotices(beforeKeys: before, after: after,
                                                            startDate: startDate, lastSavedDate: lastSavedDate).map { notice in
                var enriched = notice
                if let previous = after.first(where: {
                    $0.observation.playerID == notice.observation.playerID &&
                    $0.observation.period == notice.observation.period - 1
                }), let interests = previous.observation.interests {
                    enriched.previousClubIDs = Set(interests.entries.map(\.id))
                }
                return enriched
            }
            let known = Set(scoutNotices.map(\.key))
            scoutNotices.append(contentsOf: added.filter { !known.contains($0.key) })
        } catch {
            scoutNoticeError = "관찰 알림을 확인하지 못했습니다. 관찰 보고서에서 직접 확인해 주세요."
        }
    }
    private func nextDay(confirmed: Bool = false) {
        run {
            if try CalendarProgression.isAnniversaryTomorrow(player: player, state: state), !confirmed {
                confirmBirthday = true
            } else {
                let revision = state.revision
                let startDate = player.gameDate
                let fatigueBefore = player.fatigue
                let before = scoutBaseline()
                transition.perform(date: player.gameDate, label: "하루를 마무리하는 중", reduced: reduced) {
                    run {
                        try CalendarProgression.advanceDay(player: player, state: state, revision: revision,
                                                           confirmAnniversary: confirmed, in: context)
                        updateScoutNotices(before: before, startDate: startDate, lastSavedDate: player.gameDate)
                        transition.arrive(on: player.gameDate, reduced: reduced)
                        receipt=nil;receiptFailure=nil
                        summary = "하루 진행 완료 · 피로 \(fatigueBefore) → \(player.fatigue) · \(player.gameDate) 저장"
                    }
                }
            }
        }
    }

    private func scheduleError(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("일정을 불러오지 못했습니다").font(.headline).accessibilityIdentifier("scheduleLookupError")
            Text(message).font(.caption)
            Text("일정 확인 전까지 행동·날짜 진행이 잠깁니다. 기존 저장 데이터는 유지합니다.")
                .font(.caption).foregroundStyle(GameTheme.boardMuted)
            Button("다시 확인") { scheduleRetry += 1 }.buttonStyle(GameButtonStyle(secondary: true, onBoard: true))
                .accessibilityIdentifier("retrySchedule")
        }.id(scheduleRetry)
    }

    private func saveDay(_ context:ModelContext) throws {
        #if DEBUG
        let args=ProcessInfo.processInfo.arguments
        if args.contains("-management-career-verification"),args.contains("-v53-calendar-save-failure"),!verificationFailureUsed {
            verificationSaveCount += 1
            if verificationSaveCount == 2 {verificationFailureUsed=true;throw CocoaError(.fileWriteOutOfSpace)}
        }
        #endif
        try context.save()
    }
    private func advanceToNextObservation() {
        run { advanceBatch(goal: try CalendarProgression.nextObservationGoal(player: player, state: state)) }
    }

    private func advanceBatch(goal: CalendarAdvanceGoal) {
        guard !advancing,transition.display == nil else {return}
        let startDate = player.gameDate
        let before = scoutBaseline()
        let label = goal.observationDate == nil ? "다음 팀 경기까지" : "다음 관찰일까지"
        transition.perform(date:player.gameDate,label:label,reduced:reduced,cancellable:true) {
            advancing=true;summary="";receiptFailure=nil
            defer {advancing=false}
            do {
                receipt=try await CalendarProgression.advanceOffDays(player:player,state:state,goal:goal,in:context,save:saveDay,onDaySaved:{date in
                    transition.arrive(on:date,reduced:reduced)
                    #if DEBUG
                    // Keep this committed boundary open long enough for XCTest to terminate the app.
                    let arguments = ProcessInfo.processInfo.arguments
                    if date == "2026-04-28", arguments.contains("-management-career-verification"), arguments.contains("-v185-career-flow") {
                        try? await Task.sleep(for: .seconds(30))
                    }
                    #endif
                    await Task.yield()
                })
                if let receipt { updateScoutNotices(before: before, startDate: startDate, lastSavedDate: receipt.lastSavedDate) }
            } catch let failure as CalendarAdvanceFailure {
                receipt=failure.summary;receiptFailure=failure.reason
                updateScoutNotices(before: before, startDate: startDate, lastSavedDate: failure.summary.lastSavedDate)
                transition.arrive(on:failure.summary.lastSavedDate,reduced:reduced)
            } catch {errorMessage=error.localizedDescription}
        }
    }

    private func savedObservation(on date: String) throws -> ScoutingObservation? {
        let period = try ScoutingPeriod(origin: GameDate(state.originDate), today: GameDate(date))
        let key = CareerScoutingReport.key(player.id, period.index)
        return try ScoutingObservationStore.reports(player: player, calendar: state, in: context)
            .first { $0.key == key }?.snapshot()
    }

    @ViewBuilder
    private func observationAction(on date: String) -> some View {
        switch Result(catching: { try savedObservation(on: date) }) {
        case .success(let snapshot):
            if let snapshot {
                NavigationLink {
                    SavedScoutingObservationView(value: snapshot, schoolID: player.schoolID, legacySchoolName: player.schoolName)
                } label: { Text("확정 관찰 보고서 보기") }
                    .buttonStyle(MatchPixelButtonStyle(primary: true))
                    .accessibilityIdentifier("calendarProgressOpenObservation")
            } else {
                Text("관찰일에 도착했습니다. 이 주기의 확정 보고서는 아직 없습니다.")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted)
            }
        case .failure:
            Text("저장된 관찰 보고서를 확인할 수 없습니다.")
                .font(.caption).foregroundStyle(GameTheme.boardMuted)
        }
    }

    private var overseasRenewalPending: Bool {
        guard let date = try? GameDate(player.gameDate),
              let window = ContractEvaluationWindow.containing(date), window.month == 11,
              let owner = try? ContractRegistrationStore.journal(player: player, calendar: state, in: context),
              let member = try? owner.current(on: date),
              (try? OverseasRenewalReview.eligible(member, on: date)) == true else { return false }
        let overseas = owner.overseasCareer
        return overseas?.hasPendingFA(on: player.gameDate) != true &&
            overseas?.hasPending(on: player.gameDate) != true &&
            !(overseas?.renewalReviews ?? []).contains { $0.window == window }
    }

    @ViewBuilder
    private func overseasEvaluationAction() -> some View {
        if overseasRenewalPending {
            NavigationLink {
                OverseasRenewalView(player: player, calendar: state)
            } label: { Text("해외 재계약 심사 열기") }
                .buttonStyle(MatchPixelButtonStyle(primary: true))
                .accessibilityIdentifier("calendarProgressOpenOverseasEvaluation")
        } else {
            NavigationLink {
                OverseasContractsView(player: player, calendar: state)
            } label: { Text("해외 계약 평가 열기") }
                .buttonStyle(MatchPixelButtonStyle(primary: true))
                .accessibilityIdentifier("calendarProgressOpenOverseasEvaluation")
        }
    }

    @ViewBuilder
    private func receiptActions(_ receipt: CalendarAdvanceSummary, today: SeasonFixture?, todayState: CalendarDayPresentation,
                                overseasEvaluation: Bool, canRetry: Bool) -> some View {
        switch receipt.stop {
        case .fixture:
            if today != nil, let onOpenMatch {
                Button(todayState.entry, action: onOpenMatch)
                    .buttonStyle(MatchPixelButtonStyle(primary: true))
                    .accessibilityIdentifier("calendarProgressOpenMatch")
            } else if today != nil {
                Text("경기 메뉴에서 오늘 경기의 준비·이어하기·결과를 확인할 수 있습니다.")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted)
            }
        case .evaluation:
            if evaluationUnread {
                NavigationLink {
                    ContractEvaluationReviewScreen(player: player, calendar: state)
                } label: { Text("고정 계약 평가 열기") }
                    .buttonStyle(MatchPixelButtonStyle(primary: true))
                    .accessibilityIdentifier("calendarProgressOpenEvaluation")
            }
            if overseasEvaluation {
                overseasEvaluationAction()
            }
            if !evaluationUnread, !overseasEvaluation {
                if let target = receipt.goal.observationDate, target.description > player.gameDate, canRetry {
                    Button("관찰일까지 계속 진행") { advanceBatch(goal: receipt.goal) }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary))
                        .accessibilityIdentifier("calendarProgressContinueObservation")
                } else if today != nil, let onOpenMatch {
                    Button(todayState.entry, action: onOpenMatch)
                        .buttonStyle(MatchPixelButtonStyle(primary: true))
                        .accessibilityIdentifier("calendarProgressOpenMatch")
                }
            }
        case .retirement:
            if let onOpenRecords {
                Button("선수 기록 보기", action: onOpenRecords)
                    .buttonStyle(MatchPixelButtonStyle(primary: true))
                    .accessibilityIdentifier("calendarProgressOpenRecords")
            }
        case .kboFA, .overseasFA:
            let targetPending = receipt.goal.observationDate
                .map { $0.description > player.gameDate } ?? true
            CalendarFANotice(player: player, calendar: state, date: receipt.lastSavedDate,
                             overseas: receipt.stop == .overseasFA, canContinue: canRetry && targetPending) {
                advanceBatch(goal: receipt.goal)
            }
        case .anniversary:
            Text("훈련 또는 휴식을 마친 뒤 ‘다음 날’에서 나이·학적 변경을 확인하세요.")
                .font(.caption).foregroundStyle(GameTheme.boardMuted)
        case .traitChange:
            Text("훈련 또는 휴식을 마친 뒤 ‘다음 날’에서 특성 변화를 확인하세요.")
                .font(.caption).foregroundStyle(GameTheme.boardMuted)
        case .observation, .limit, .seasonOpening, .failed, .cancelled:
            EmptyView()
        }
        if let date = receipt.observationDate {
            observationAction(on: date)
        }
    }

    var body: some View {
        let concise = compact || progressionOnly
        let _=state.revision
        let status = CalendarScheduleStatus(player: player, state: state)
        let schedule = status.schedule
        let today = schedule?.today
        let nextTeam = schedule?.upcoming.first { $0.date.description > player.gameDate }
        let nextAppearance = schedule?.upcoming.first { $0.date.description > player.gameDate && $0.isAppearance(for: player.role) }
        let savedGame = today.flatMap { fixture in gameRecords.first { $0.playerID == player.id && $0.fixtureID == fixture.id } }
        let gameDeferred = (try? savedGame?.snapshot().continuation).map { $0.phase == .held || ($0.resumeDate ?? "") > player.gameDate } ?? false
        let gameCompleted = savedGame.map { (try? CareerMatchStore.daySettled($0, on: player.gameDate)) == true } ?? false
        let overseasEvaluation = (try? OverseasContractStore.needsEvaluation(player: player, calendar: state, in: context)) == true
        let selection: (starter:Bool?,failed:Bool) = {
            do {return (try ClubSelectionStore.projection(player:player,calendar:state,in:context)?.isStarter,false)}
            catch {return (nil,true)}
        }()
        let todayState=CalendarDayPresentation(role:player.role,fixture:today,saved:CalendarSavedMatch.read(savedGame),
            starter:selection.starter,selectionFailed:selection.failed,actionUsed:hasAction,trainingPending:trainingPending)
        let actions = GamePanel(title: progressionOnly ? "다음 행동 · 일정" : "오늘 일정", onBoard: true) {
            if let life=try? player.lifecycle,!life.traitRisk.isEmpty {
                Text("! 특성 유지 주의 · 커리어의 변화 기록을 확인하세요").font(.subheadline.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("calendarTraitWarning")
            }
            if !concise, status.errorMessage == nil, showHelp {
                let guidance = EarlyPlayGuidance.make(trainingPending: trainingPending,
                    gamePending: gameRecords.contains { $0.playerID == player.id && !$0.completed },
                    actionUsed: hasAction, gameDue: today != nil, gameCompleted: gameCompleted)
                VStack(alignment: .leading, spacing: 8) {
                    Text(guidance.title).font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("earlyPlayGuidance")
                    Text(guidance.detail).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("earlyPlayDetail")
                }
            }
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            if !concise {
            layout {
                Text(ManagementDisplay.date(player.gameDate)).monospacedDigit().bold().accessibilityIdentifier("calendarDate")
                if !typeSize.isAccessibilitySize { Spacer() }
                Text(trainingPending ? "훈련 진행 중 · 이어하기" : hasAction ? (trainedToday ? "오늘 행동 완료 · 훈련" : "오늘 행동 완료 · 휴식") : "오늘 행동 미사용")
                    .font(.caption).accessibilityIdentifier("calendarAction")
            }
            HStack {
                Text("피로 \(player.fatigue) / 100").font(.subheadline.monospaced().bold()).accessibilityIdentifier("homeFatigue")
                Spacer()
                Text(ManagementDisplay.fatigueLabel(player.fatigue)).font(.caption).foregroundStyle(ManagementDisplay.fatigueColor(player.fatigue))
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(GameTheme.board)
                    Rectangle().fill(GameTheme.gold).frame(width: max(0, geometry.size.width) * Double(min(100, max(0, player.fatigue))) / 100)
                }.overlay(Rectangle().strokeBorder(GameTheme.boardLine))
            }.frame(height: 7).accessibilityHidden(true)
            }
            if let message = status.errorMessage {
                scheduleError(message)
            } else {
                if !concise {
                if let today {
                    Text("\(today.number) / 30차전 · \(todayState.participation)")
                        .font(.headline).accessibilityIdentifier("todaySchedule")
                    Text(todayState.summary).font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                        .fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("calendarTodayStatus")
                    Text(gameCompleted ? "경기 결과 저장 완료 · 다음 날 진행 가능" : "경기일 · 경기 완료 후 다음 날 진행 가능")
                        .font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("fixtureGate")
                } else {
                    Text("팀 경기 없음 · 훈련 / 휴식일").font(.headline).accessibilityIdentifier("todaySchedule")
                }
                DisclosureGroup("다음 팀 경기 · 내 출전 차례") {
                if let next = nextTeam, next.id != nextAppearance?.id {
                    Text("다음 팀 경기  \(detail(next))").font(.caption)
                }
                if let next = nextAppearance {
                    Text("\(player.role == .pitcher ? "다음 선발 차례(기용 별도)" : "다음 기본 출전 차례(기용 별도)")  \(detail(next))").font(.caption)
                        .accessibilityIdentifier("nextAppearance")
                } else {
                    Text("올해 남은 기본 출전 차례가 없습니다.")
                        .font(.caption).foregroundStyle(GameTheme.boardMuted)
                }
                }.tint(GameTheme.gold)
            }                }

            if progressionOnly {
                Text(status.errorMessage != nil ? "일정을 다시 확인한 뒤 진행하세요" : evaluationUnread ? "새 계약 평가를 확인한 뒤 진행하세요" : trainingPending ? "진행 중인 훈련을 먼저 마쳐 주세요" : !hasAction ? "훈련 또는 휴식을 선택한 뒤 하루를 마무리하세요" : gameDeferred ? "경기 보류 저장 완료 · 다음 날로 진행할 수 있어요" : gameCompleted ? "오늘 경기 저장 완료 · 다음 날로 진행할 수 있어요" : today != nil ? "오늘 경기를 먼저 마쳐 주세요" : "오늘 행동 완료 · 다음 날로 진행할 수 있어요")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("lobbyProgressStatus")
            }
            if !progressionOnly {
                NavigationLink {
                    CareerTrainingDestination(player: player, calendar: state)
                } label: {
                    CalendarActionLabel(icon: "NavTrainingV1",
                        title: trainingPending ? "훈련 이어하기" : trainedToday ? "오늘 훈련 결과" : "훈련 선택",
                        detail: trainingPending ? "저장된 시도부터 계속" : trainedToday ? "저장된 결과 확인" : hasAction ? "오늘 행동 사용 완료 · 다음 날 선택 가능" : "실제 오늘 기준 · 시작할 때 행동 1회")
                }.buttonStyle(GameButtonStyle(secondary: true, onBoard: true))
                    .disabled(advancing || schedule == nil || (hasAction && !trainingPending && !trainedToday))
                    .accessibilityIdentifier("calendarGoTraining")
            }
            layout {
                if progressionOnly, !hasAction, !trainingPending, let onTraining {
                    Button("훈련장 가기", action: onTraining).buttonStyle(ManagementButtonStyle(variant: .secondary))
                        .disabled(advancing || schedule == nil)
                        .accessibilityIdentifier("lobbyGoTraining")
                }
                if !progressionOnly || (!hasAction && !trainingPending) {
                Button { showRest = true } label: {
                    CalendarActionLabel(icon: "NavHomeV1", title: hasAction ? (trainedToday ? "오늘 행동 완료" : "휴식 완료") : "오늘 휴식",
                                        detail: hasAction ? "사용 완료" : "최대 −\(DailyRecovery.rest) · 오늘 행동 1회")
                }.buttonStyle(GameButtonStyle(secondary: true, onBoard: true)).disabled(hasAction || trainingPending || advancing || schedule == nil)
                    .accessibilityIdentifier("restToday")
                }
                Button { nextDay() } label: {
                    CalendarActionLabel(icon: "NavGameV1", title: "다음 날", detail: "하루 마무리 · 수면 최대 −\(DailyRecovery.sleep)")
                }.buttonStyle(GameButtonStyle(onBoard: true))
                    .disabled(evaluationUnread || overseasEvaluation || trainingPending || !hasAction || (today != nil && !gameCompleted) || advancing || schedule == nil).accessibilityIdentifier("advanceDay")
            }
            if advancing {
                Button("묶음 진행 중지") { transition.requestCancel() }.buttonStyle(GameButtonStyle(secondary: true, onBoard: true))
            } else {
                Button { chooseAdvanceGoal = true } label: {
                    CalendarActionLabel(icon: "NavCareerV1", title: "다음 일정까지", detail: "회복 우선 · 매일 저장 · 최대 30일")
                }
                    .buttonStyle(GameButtonStyle(secondary:true,onBoard:true)).disabled(trainingPending || today != nil || schedule == nil)
                    .accessibilityIdentifier("advanceOffDays")
            }
            if let receipt {
                let active = !advancing && transition.display == nil && receipt.lastSavedDate == player.gameDate
                let canRetry = active && !evaluationUnread && !overseasEvaluation && !trainingPending && today == nil && schedule != nil
                CalendarProgressReceipt(summary:receipt,failure:receiptFailure,
                    retryEnabled:canRetry, retry:{ advanceBatch(goal: receipt.goal) })
                if active {
                    receiptActions(receipt, today: today, todayState: todayState, overseasEvaluation: overseasEvaluation,
                                   canRetry: canRetry)
                }
            }
            if !advancing {
                ForEach(scoutNotices.filter { $0.observation.playerID == player.id }) { notice in
                    let interests = notice.observation.interests?.entries ?? []
                    let newIDs = notice.newClubIDs
                    let featured = interests.first(where: { newIDs?.contains($0.id) == true }) ?? interests.first
                    VStack(alignment: .leading, spacing: 8) {
                        Text("관찰 보고 도착 · 관심 구단 \(interests.count)곳")
                            .font(.headline).foregroundStyle(Color(hex: 0x24513e))
                            .accessibilityIdentifier("calendarScoutNotice")
                        Text("관찰일 \(ManagementDisplay.date(notice.observation.observedDate)) · 관심은 정식 제의가 아닙니다.")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                        if let newIDs, !newIDs.isEmpty {
                            Text("이전 관찰 대비 신규 관심 \(newIDs.count)곳")
                                .font(.caption.bold()).accessibilityIdentifier("calendarNewScoutCount")
                        }
                        if let interest = featured {
                            HStack(alignment: .center, spacing: 10) {
                                ClubBadge(name: interest.name, size: 46)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(interest.name).font(.headline)
                                    Text("\(interest.roleLabel) · \(interest.level.label)")
                                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if let reason = interest.reasons.first {
                                Text(reason).font(.caption).fixedSize(horizontal: false, vertical: true)
                            }
                            if let club = ScoutingClubPresentation.matching(interest, in: notice.observation.contractFit)?.club,
                               let mine = club.h, let criterion = club.c, mine.isFinite, criterion.isFinite {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("관찰일 기준 · 역할 기량 / 구단 기준").font(.caption)
                                    Text(String(format: "%.1f / %.1f", mine, criterion))
                                        .font(.subheadline.monospacedDigit().bold())
                                    ScoutRoleComparisonBar(mine: mine, criterion: criterion)
                                }.accessibilityElement(children: .combine)
                                    .accessibilityIdentifier("calendarScoutComparison")
                            }
                        }
                        NavigationLink {
                            SavedScoutingObservationView(value: notice.observation, schoolID: player.schoolID,
                                                         legacySchoolName: player.schoolName, initialSection: .clubs)
                        } label: { Text("이 확정 보고서 보기") }
                            .buttonStyle(MatchPixelButtonStyle(primary: true))
                            .accessibilityIdentifier("calendarOpenScoutNotice")
                        Button("알림 닫기") { scoutNotices.removeAll { $0.key == notice.key } }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary))
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(ScoutDossierInk.ink)
                        .background(ScoutDossierInk.paper, in: ManagementStepFrame())
                        .overlay(ManagementStepFrame().strokeBorder(GameTheme.boardLine, lineWidth: 1))
                        .accessibilityElement(children: .contain)
                }
                if let scoutNoticeError {
                    Text(scoutNoticeError).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            if evaluationUnread {
                Text("새 계약 평가 미확인 · 날짜 진행이 잠겨 있습니다.").font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("contractEvaluationDateGate")
                NavigationLink {ContractEvaluationReviewScreen(player:player,calendar:state)} label: {Text("고정 평가 확인 · 날짜 진행 잠금 해제")}
                    .buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("calendarOpenContractEvaluation")
            }
            layout {
                Button("연간 30경기 일정 보기") { showSchedule = true }
                    .font(.caption.bold()).frame(minHeight: 44).accessibilityIdentifier("showSeasonSchedule")
                if !typeSize.isAccessibilitySize { Spacer() }
                if !progressionOnly { Button(showHelp ? "안내 닫기" : "진행 안내") { showHelp.toggle() }.font(.caption).frame(minHeight: 44) }
            }.foregroundStyle(GameTheme.gold)
            if showHelp {
                Text("게임 달력 1년당 팀 30경기 · 시즌 종료만으로 나이가 오르지 않습니다.\n하루에 훈련 또는 휴식 1회 · 수면 회복 −\(DailyRecovery.sleep)\n묶음 진행은 최대 30일 · 매일 저장 · 경기일/나이 변경 전에 정지합니다.")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted)
                if state.legacySave {
                    Text("기존 저장 유지 · 저장 날짜를 나이 진행 기준일로 사용합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                }
            }
            if !summary.isEmpty {
                Text(summary).font(.caption).accessibilityIdentifier("calendarSummary")
            }
        }
        return VStack(alignment: .leading, spacing: 12) {
            let showResultsFirst = receipt != nil || scoutNotices.contains { $0.observation.playerID == player.id }
            if showResultsFirst { actions }
            if !concise, let schedule {
                CareerMonthBoard(player: player, state: state, schools: schools,
                                 fixtures: schedule.annual, records: gameRecords)
            }
            if !showResultsFirst { actions }
        }
        .onDisappear { transition.requestCancel() }
        .managementConfirmationDialog("어디까지 진행할까요?", isPresented: $chooseAdvanceGoal,
                                      identifier: "calendarAdvanceGoal") {
            Button("다음 팀 경기") { advanceBatch(goal: .nextFixture) }
                .accessibilityIdentifier("calendarAdvanceGoalFixture")
            Button("다음 관찰일까지", action: advanceToNextObservation)
                .accessibilityIdentifier("calendarAdvanceGoalObservation")
        } message: {
            Text("하루씩 저장하며 최대 30일 진행합니다. 팀 경기나 계약 평가가 먼저 오면 그날 멈춥니다.")
            if let goal = try? CalendarProgression.nextObservationGoal(player: player, state: state),
               let date = goal.observationDate {
                Text("다음 관찰일 · " + ManagementDisplay.date(date.description))
                    .accessibilityIdentifier("calendarNextObservationDate")
            }
        }
        .managementConfirmationDialog("나이·학적 변경일로 진행할까요?", isPresented: $confirmBirthday, titleVisibility: .visible) {
            Button("확인하고 다음 날") { nextDay(confirmed: true) }
        } message: { Text("게임 달력의 기념일에만 나이가 바뀝니다. 31~40세에는 능력별 노화가 적용되고, 41세에는 기록을 보존하며 은퇴합니다. 성인 도달이 프로 입단을 뜻하지 않습니다.") }
        .managementAlert("날짜 진행을 완료하지 못했습니다", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }), kind: .failure) {
            Button("확인") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .sheet(isPresented: $showRest) {
            CareerRestConfirmation(player: player, state: state, revision: state.revision) {
                summary = "오늘 휴식 저장 · 다음 날 수면 회복 −\(DailyRecovery.sleep)"
            }
        }
        .sheet(isPresented: $showSchedule) {
            NavigationStack {
                ScrollView {
                    if let message=status.errorMessage {scheduleError(message).padding(16)}
                    else if let schedule {
                        CalendarAnnualScheduleView(player:player,state:state,schools:schools,schedule:schedule,records:gameRecords,todayState:todayState)
                    }
                }.background(GameTheme.board).navigationTitle("연간 일정").navigationBarTitleDisplayMode(.inline)
                    .toolbar {ToolbarItem(placement:.confirmationAction) {Button("닫기") {showSchedule=false}.frame(minWidth:44,minHeight:44)}}
            }.tint(GameTheme.gold).foregroundStyle(GameTheme.boardInk).environment(\.colorScheme, .dark)
        }
    }
}

struct CalendarProgressReceipt:View {
    let summary:CalendarAdvanceSummary
    let failure:String?
    let retryEnabled:Bool
    let retry:() -> Void
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(failure == nil ? "진행 기록" : summary.days == 0 ? "진행 전 중단 · 저장 유지":"일부 진행 저장 완료")
                .font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("calendarReceiptTitle")
            Text("마지막 저장 · "+ManagementDisplay.date(summary.lastSavedDate)).font(.headline.monospacedDigit())
                .accessibilityIdentifier("calendarReceiptDate")
            if let target = summary.goal.observationDate {
                Text("목표 관찰일 · " + ManagementDisplay.date(target.description))
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendarReceiptGoal")
            }
            Text("완료 \(summary.days)일 · 자동 휴식 \(summary.restDays)회 · 피로 \(summary.fatigueBefore) → \(summary.fatigueAfter)")
                .font(.subheadline.monospacedDigit()).fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("calendarReceiptTotals")
            Text(summary.stop.rawValue).font(.subheadline).accessibilityIdentifier("calendarReceiptStop")
            if let failure {
                Text("중단 원인 · "+failure).font(.subheadline).fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("calendarReceiptFailure")
                Text("완료한 날짜는 취소되지 않았습니다. 마지막 저장일부터 계속하며 이미 적용한 회복은 반복하지 않습니다.")
                    .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            }
            if failure != nil || summary.stop == .cancelled {
                Button("마지막 저장일부터 다시 진행",action:retry).buttonStyle(ManagementButtonStyle(variant:.secondary))
                    .disabled(!retryEnabled).accessibilityIdentifier("retryCalendarProgress")
            }
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(GameTheme.navy,in:ManagementStepFrame())
            .overlay(ManagementStepFrame().strokeBorder(failure == nil ? GameTheme.boardLine:GameTheme.gold,lineWidth:2))
            .accessibilityElement(children:.contain).accessibilityIdentifier("calendarProgressReceipt")
    }
}

struct CalendarFANotice: View {
    let player: CareerPlayer
    let calendar: CareerCalendarState
    let date: String
    var overseas = false
    let canContinue: Bool
    let proceed: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if overseas {
            overseasNotice
        } else {
            kboNotice
        }
    }

    private var overseasNotice: some View {
        let route = try? OverseasContractStore.deliveredFANotice(player: player, calendar: calendar, in: context)
        let league = route?.leagueName ?? "해외"
        let deadline = route.map { ManagementDisplay.date($0.deadline.description) } ?? "11월 14일"
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: ManagementTheme.Space.micro))
            : AnyLayout(HStackLayout(alignment: .center, spacing: ManagementTheme.Space.compact))
        return layout {
            NavigationLink {
                ContractMarketView(player: player, calendar: calendar, focusOverseasFA: true)
            } label: {
                HStack(spacing: ManagementTheme.Space.inline) {
                    VStack(alignment: .leading, spacing: ManagementTheme.Space.micro) {
                        Text("내 \(league) FA 확인").font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                        Text("마감 " + deadline).font(.caption.monospacedDigit()).foregroundStyle(GameTheme.boardMuted)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(GameTheme.gold).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: ManagementTheme.Control.hit, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("calendarOpenOverseasFANotice")
            if canContinue {
                Button(action: proceed) {
                    Text("이어서 진행").font(.footnote.weight(.semibold)).foregroundStyle(GameTheme.boardInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: ManagementTheme.Control.hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("calendarProgressContinueOverseasFA")
            }
        }
        .padding(.horizontal, ManagementTheme.Space.compact)
        .padding(.vertical, ManagementTheme.Space.micro)
        .background(GameTheme.navy, in: ManagementStepFrame())
        .overlay {
            ManagementStepFrame().strokeBorder(GameTheme.boardLine, lineWidth: ManagementTheme.Control.border)
                .allowsHitTesting(false)
        }
    }

    private var kboNotice: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                ContractMarketView(player: player, calendar: calendar, focusKBOFA: true)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("KBO 1군 FA 선언 가능").font(.headline)
                    Text("\(ManagementDisplay.date(date))부터 · 11월 14일까지").font(.caption.monospacedDigit())
                    Text("계약 시장 열기").font(.subheadline.bold())
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(MatchPixelButtonStyle(primary: true))
            .accessibilityIdentifier("calendarOpenKBOFAMarket")
            if canContinue {
                Button("이어서 진행", action: proceed)
                    .buttonStyle(ManagementButtonStyle(variant: .secondary))
                    .accessibilityIdentifier("calendarProgressContinueKBOFA")
            }
        }
    }
}

struct CalendarAnnualScheduleView:View {
    let player:CareerPlayer
    let state:CareerCalendarState
    let schools:[School]
    let schedule:CalendarScheduleStatus.Schedule
    let records:[CareerMatchRecord]
    let todayState:CalendarDayPresentation
    @Environment(\.dynamicTypeSize) private var typeSize
    var body:some View {
        let plan = try? state.competition(for: player, year: GameDate(player.gameDate).year)
        let team = plan?.teamID ?? player.schoolID
        LazyVStack(alignment:.leading,spacing:12) {
            GamePanel(title:"SEASON CALENDAR · "+String(player.gameDate.prefix(4)),onBoard:true) {
                Text("게임 1년 · 팀당 30경기").font(.title3.bold()).foregroundStyle(GameTheme.gold)
                Text(plan?.teamIDs.count == 15 ? "동부·서부 15구단 · 홈 15경기 / 원정 15경기" : plan?.teamIDs.count == 10 ? "10구단 단일리그 · 상대별 3~4회 / 홈 15경기·원정 15경기" : "6팀 조별리그 · 상대별 6회 / 홈·원정 각 3회").font(.subheadline)
                if schedule.annual.count < 30 {
                    Text("내 등록 대상 \(schedule.annual.count)경기 · 부분 시즌").font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                }
                Text("투수 기본 선발 차례 1·6·11·16·21·26차전 · 실제 기용은 경기 준비에서 확인합니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                Text("나이는 시작일 기념일에만 증가 · 시즌 결산이나 다음 연도 버튼만으로 한 살을 더하지 않습니다.")
                    .font(.subheadline).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("calendarYearRule")
                if schedule.annual.isEmpty {Text("현재 진로에서 올해 출전 대상인 일정이 없습니다.").font(.headline)}
            }
            ForEach(schedule.annual) {fixture in
                let saved=records.first {$0.playerID == player.id && $0.fixtureID == fixture.id}
                let mark=CalendarSavedMatch.read(saved)
                let text=fixture.date.description == player.gameDate ? todayState.participation:rowStatus(fixture,mark:mark)
                let layout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)):AnyLayout(HStackLayout(alignment:.center,spacing:12))
                layout {
                    Text("\(fixture.number)차전").font(.headline.monospacedDigit()).foregroundStyle(GameTheme.gold).frame(minWidth:52)
                    VStack(alignment:.leading,spacing:6) {
                        Text(ManagementDisplay.date(fixture.date.description)).font(.subheadline.monospacedDigit())
                        Text(CareerTeamDirectory.name(fixture.opponent(of:team),schools:schools)+" · "+(fixture.homeID == team ? "홈":"원정")).font(.headline)
                        Text(text).font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                    }
                }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                    .background(GameTheme.boardPanel,in:ManagementStepFrame())
                    .overlay(ManagementStepFrame().strokeBorder(fixture.date.description == player.gameDate ? GameTheme.gold:GameTheme.boardLine,lineWidth:2))
                    .accessibilityElement(children:.combine).accessibilityIdentifier("calendarFixture-\(fixture.number)")
            }
        }.padding(16)
    }
    private func rowStatus(_ fixture:SeasonFixture,mark:CalendarSavedMatch) -> String {
        switch mark {
        case .completed(let appeared):return appeared ? "경기 완료 · 내 출전 기록":"팀 경기 완료 · 내 출전 없음"
        case .playing(let appeared):return appeared ? "내 경기 진행 중":"팀 경기 진행 중 · 내 출전 없음"
        case .invalid:return "경기 기록 확인 필요"
        case .none:
            if fixture.date.description < player.gameDate {return "개인 경기 원장 없음 · 출전 성적 미생성"}
            return fixture.isAppearance(for:player.role) ? "기본 출전 차례 · 기용 평가 전":"비등판 차례 · 팀 경기"
        }
    }
}

// Calendar selection is presentation-only; advancement remains owned by CalendarProgression.
struct CareerMonthBoard: View {
    let player: CareerPlayer
    let state: CareerCalendarState
    let schools: [School]
    let fixtures: [SeasonFixture]
    let records: [CareerMatchRecord]
    @State private var month: String?
    @State private var selected: String?
    @State private var prefersList = false
    @State private var showAllDays = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private let daySpacing: CGFloat = 2
    private let minimumDayWidth: CGFloat = 44
    private var key: String { month ?? String(player.gameDate.prefix(7)) }
    private var first: GameDate? { try? GameDate(key + "-01") }
    private var days: [GameDate] {
        guard let first else { return [] }
        return (0..<31).map { first.adding(days: $0) }.filter { $0.description.hasPrefix(key) }
    }
    private var offset: Int { first.map { $0.monday.days(to: $0) } ?? 0 }
    private var selectedDate: String { selected ?? player.gameDate }
    private func fixture(_ date: String) -> SeasonFixture? { fixtures.first { $0.date.description == date } }
    private func marker(_ date: String) -> String {
        guard let fixture = fixture(date) else { return "" }
        if let record = records.first(where: { $0.playerID == player.id && $0.fixtureID == fixture.id }) {
            switch CalendarSavedMatch.read(record) {
            case .completed: return "완료"
            case .playing: return "진행"
            case .invalid: return "확인"
            case .none: break
            }
        }
        return fixture.isAppearance(for: player.role) ? (player.role == .pitcher ? "등판" : "출전") : "팀"
    }
    private func move(_ step: Int) {
        guard let first else { return }
        let date = step < 0 ? first.adding(days: -1) : first.adding(days: days.count)
        guard date.year == first.year else { return }
        let nextMonth = String(date.description.prefix(7))
        month = nextMonth
        selected = nextMonth + "-01"
    }
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button { move(-1) } label: { Text("‹").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel("이전 달").disabled(key.hasSuffix("-01"))
                Spacer(minLength: 0)
                Text(key.replacingOccurrences(of: "-", with: " / ")).font(ManagementPixelFont.readable(.label))
                    .accessibilityIdentifier("calendarMonth")
                Spacer(minLength: 0)
                Button { move(1) } label: { Text("›").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel("다음 달").disabled(key.hasSuffix("-12"))
            }.foregroundStyle(ScoutDossierInk.paper).background(GameTheme.boardPanel)
            Button("오늘") { month = nil; selected = nil }
                .buttonStyle(ManagementButtonStyle(variant: .paper))
                .accessibilityIdentifier("calendarToday")
            VStack(alignment: .leading, spacing: 8) {
                Text(ManagementDisplay.date(selectedDate)).font(.headline).accessibilityIdentifier("calendarSelectedDate")
                if let match = fixture(selectedDate) {
                    let team = (try? state.teamID(for: player, on: match.date)) ?? player.schoolID
                    Text(CareerTeamDirectory.name(match.opponent(of: team), schools: schools) + " · " + (match.homeID == team ? "홈" : "원정"))
                        .font(.subheadline.bold())
                    Text("\(match.number)차전 · " + marker(selectedDate)).font(.subheadline)
                } else { Text("팀 경기 없음 · 훈련 / 휴식 일정").font(.subheadline) }
                if selectedDate != player.gameDate { Text("조회 중 · 실제 오늘은 " + ManagementDisplay.date(player.gameDate)).font(.caption) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(ScoutDossierInk.rule.opacity(0.18))
            if typeSize.isAccessibilitySize {
                dateList
            } else {
                ViewThatFits(in: .horizontal) {
                    VStack(spacing: 8) {
                        Button(prefersList ? "달력 보기" : "목록 보기") { prefersList.toggle() }
                            .buttonStyle(ManagementButtonStyle(variant: .paper))
                            .accessibilityIdentifier("calendarListToggle")
                        if prefersList { dateList } else { monthGrid }
                    }.frame(minWidth: 7 * minimumDayWidth + 6 * daySpacing)
                    dateList
                }
            }
            Text(player.role == .pitcher ? "등판: 기본 선발 차례 · 팀: 비등판 차례" : "출전: 기본 출전 차례 · 완료: 저장된 경기")
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            Text("실제 기용은 경기 준비에서 확인").font(.caption.bold())
        }.padding(10).foregroundStyle(ScoutDossierInk.ink).background(ScoutDossierInk.paper)
            .overlay(ManagementStepFrame().strokeBorder(ScoutDossierInk.rule, lineWidth: 2))
            .accessibilityElement(children: .contain).accessibilityIdentifier("careerMonthBoard")
            .onChange(of: player.gameDate) { _, date in month = nil; selected = date }
    }
    private var monthGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: minimumDayWidth), spacing: daySpacing), count: 7), spacing: 4) {
            ForEach(["월", "화", "수", "목", "금", "토", "일"], id: \.self) {
                Text($0).font(.caption.bold()).frame(maxWidth: .infinity).accessibilityHidden(true)
            }
            ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 1).accessibilityHidden(true) }
            ForEach(days, id: \.self) { dayButton($0) }
        }
    }

    private var dateList: some View {
        VStack(spacing: 6) {
            ForEach(days.filter { showAllDays || !marker($0.description).isEmpty || $0.description == player.gameDate || $0.description == selectedDate }, id: \.self) {
                dayButton($0, list: true)
            }
            Button(showAllDays ? "경기일·오늘만 보기" : "비경기일 포함 모든 날짜 보기") { showAllDays.toggle() }
                .buttonStyle(ManagementButtonStyle(variant: .paper))
                .accessibilityIdentifier("calendarAllDays")
        }
    }

    private func dayButton(_ day: GameDate, list: Bool = false) -> some View {
        let date = day.description, mark = marker(date), today = date == player.gameDate
        return Button { selected = date } label: {
            Group {
                if list {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ManagementDisplay.date(date)).font(.subheadline.bold())
                        Text((today ? "오늘 · " : "") + (mark.isEmpty ? "팀 경기 없음" : mark)).font(.caption)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 6)
                } else {
                    VStack(spacing: 3) {
                        Text(String(Int(date.suffix(2)) ?? 0)).font(.system(.subheadline, design: .monospaced).bold())
                        Text(today ? "오늘" : mark.isEmpty ? "·" : mark).font(.caption2.bold())
                        if today && !mark.isEmpty { Text(mark).font(.caption2.bold()) }
                    }.frame(maxWidth: .infinity)
                }
            }.frame(minWidth: minimumDayWidth, minHeight: 52)
                .foregroundStyle(date == selectedDate ? ScoutDossierInk.paper : ScoutDossierInk.ink)
                .background(date == selectedDate ? GameTheme.boardPanel : mark.isEmpty ? Color.clear : ScoutDossierInk.rule.opacity(0.22))
                .overlay(Rectangle().strokeBorder(today ? ScoutDossierInk.green : ScoutDossierInk.rule.opacity(0.4), lineWidth: today ? 2 : 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(ManagementDisplay.date(date) + (today ? " 오늘 " : " ") + (mark.isEmpty ? "팀 경기 없음" : mark + " · 실제 기용 별도"))
            .accessibilityAddTraits(date == selectedDate ? .isSelected : [])
            .accessibilityIdentifier("calendarDay-" + date)
    }
}

private struct CalendarActionLabel: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 8) {
            Image(icon).resizable().interpolation(.none).scaledToFit().frame(width: 28, height: 28).accessibilityHidden(true)
            Text(title).font(ManagementPixelFont.readable(.label))
            Text(detail).font(.caption).fixedSize(horizontal: false, vertical: true)
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 6)
    }
}
