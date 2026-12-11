import SwiftUI
import SwiftData

struct ClubhouseTodayAction {
    struct MatchupRow {
        let team: String
        let isOwn: Bool
        let isHome: Bool
    }

    let heading: String?
    var detail: String? = nil
    let buttonTitle: String
    var matchup: [MatchupRow] = []
    var trainingAttempts: Int? = nil
}

enum CareerCompletionStep: Equatable {
    case checkSchedule, resumeTraining, prepareMatch, resumeMatch, checkMatch, nextDate, checkToday

    static func resolve(scheduleAvailable: Bool, trainingPending: Bool, hasFixture: Bool,
                        actionUsed: Bool, saved: CalendarSavedMatch) -> Self {
        guard scheduleAvailable else { return .checkSchedule }
        if trainingPending { return .resumeTraining }
        switch saved {
        case .playing: return .resumeMatch
        case .invalid: return .checkMatch
        case .completed: return .nextDate
        case .none: return hasFixture ? (actionUsed ? .prepareMatch : .checkToday) : .nextDate
        }
    }
}

// View-owned read results. Career commands continue validating their authoritative stores.
@MainActor struct HomeDisplaySnapshot {
    let calendarStatus: CalendarScheduleStatus
    let saved: CalendarSavedMatch
    let seasonComplete: Bool
    let currentAffiliation: String
    let affiliation: String
    let appearance: PlayerAppearance
    let teamIDs: [String: String]

    static func neutralAppearance(player: CareerPlayer) -> PlayerAppearance {
        var appearance = player.appearance.wearing(teamID: nil)
        appearance.schoolKitID = nil
        return appearance
    }

    static func load(player: CareerPlayer, calendar: CareerCalendarState?, records: [CareerMatchRecord]) -> Self {
        let status = calendar.map { CalendarScheduleStatus(player: player, state: $0) }
            ?? .failed(CalendarError.staleState.localizedDescription)
        let todayRecord = status.schedule?.today.flatMap { fixture in
            records.first { $0.playerID == player.id && $0.fixtureID == fixture.id }
        }
        let finished = calendar.flatMap { calendar in
            (try? GameDate(player.gameDate).year).flatMap { year in
                try? AnnualLeagueStore.snapshot(player: player, state: calendar, year: year, records: records).isComplete
            }
        } ?? false
        let current: String
        let appearance: PlayerAppearance
        if let calendar {
            do {
                let member = try calendar.registration(for: player)
                let age = (try? calendar.age(of: player)) ?? player.startAge
                current = member?.name ?? (age <= 18 ? player.displaySchoolName : "무소속")
                if let member {
                    appearance = player.appearance.wearing(teamID: member.teamID)
                } else if let actualAge = try? calendar.age(of: player) {
                    appearance = actualAge <= 18
                        ? player.appearance.wearing(teamID: player.schoolID)
                        : neutralAppearance(player: player)
                } else {
                    appearance = neutralAppearance(player: player)
                }
            } catch {
                current = "소속 조회 오류"
                appearance = neutralAppearance(player: player)
            }
        } else {
            current = player.startAge <= 18 ? player.displaySchoolName : "무소속"
            appearance = player.appearance.wearing(teamID: player.schoolID)
        }
        var teamIDs: [String: String] = [:]
        if let calendar, let schedule = status.schedule {
            var fixtures = Array(schedule.upcoming.prefix(3))
            if let today = schedule.today { fixtures.append(today) }
            for year in Set(fixtures.map { $0.date.year }) {
                let team = (try? calendar.competition(for: player, year: year).teamID) ?? player.schoolID
                for fixture in fixtures where fixture.date.year == year { teamIDs[fixture.date.description] = team }
            }
        }
        return Self(calendarStatus: status, saved: CalendarSavedMatch.read(todayRecord), seasonComplete: finished,
            currentAffiliation: current,
            affiliation: current == player.displaySchoolName ? current : current + " · 출신 " + player.displaySchoolName,
            appearance: appearance, teamIDs: teamIDs)
    }

    func day(role: PlayerRole, starter: Bool?, selectionFailed: Bool,
             actionUsed: Bool, trainingPending: Bool) -> CalendarDayPresentation {
        CalendarDayPresentation(role: role, fixture: calendarStatus.schedule?.today, saved: saved,
            starter: starter, selectionFailed: selectionFailed, actionUsed: actionUsed, trainingPending: trainingPending)
    }

    func action(role: PlayerRole, starter: Bool?, selectionFailed: Bool,
                actionUsed: Bool, trainingPending: Bool) -> GameLobbyAction {
        let day = day(role: role, starter: starter, selectionFailed: selectionFailed,
            actionUsed: actionUsed, trainingPending: trainingPending)
        return GameLobbyAction.resolve(scheduleAvailable: calendarStatus.schedule != nil, trainingPending: trainingPending,
            seasonComplete: seasonComplete, fixture: calendarStatus.schedule?.today, saved: saved, entry: day.entry)
    }
}

struct PlayerHomeView: View {
    let player: CareerPlayer
    let players: [CareerPlayer]
    let calendar: CareerCalendarState?
    let schools: [School]
    let transition: CareerTransition
    let select: @MainActor @Sendable (UUID) -> Void
    let create: () -> Void
    let play: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query(sort: \CareerMatchRecord.gameDate, order: .reverse) private var gameRecords: [CareerMatchRecord]
    @Query private var abilityProfiles: [PlayerAbilities]
    @Query(sort: \CareerTrainingRecord.gameDate, order: .reverse) private var trainingRecords: [CareerTrainingRecord]
    @Query private var rosterCalendars: [CareerCalendarState]
    private struct RosterIdentityKey: Equatable {
        let id: UUID
        let date: String
        let revision: Int?
        let actionDate: String?
        let lifecycle: Data?
        let appearance: PlayerAppearance
        let matchVisible: Bool
        let transitionIdle: Bool
    }
    @State private var rosterIdentities: [UUID: ManagementPlayerAffiliation] = [:]
    private var rosterIdentityKey: [RosterIdentityKey] {
        players.filter { !$0.isRetired }.map { candidate in
            let state = candidate.id == player.id ? calendar : rosterCalendars.first { $0.playerID == candidate.id }
            return RosterIdentityKey(id: candidate.id, date: candidate.gameDate, revision: state?.revision,
                actionDate: state?.actionDate, lifecycle: candidate.lifecycleData, appearance: candidate.appearance,
                matchVisible: presentedMatchLobby != nil, transitionIdle: transition.display == nil)
        }
    }
    private func refreshRosterIdentities() {
        rosterIdentities = Dictionary(uniqueKeysWithValues: players.filter { !$0.isRetired }.map { candidate in
            let state = candidate.id == player.id ? calendar : rosterCalendars.first { $0.playerID == candidate.id }
            return (candidate.id, ManagementPlayerAffiliation.read(player: candidate, calendar: state))
        })
    }
    @State private var showOriginals = false
    @State private var resumeRosterRecord:CareerMatchRecord?
    @State private var recentSnapshots: [String: MatchDisplaySnapshot] = [:]
    private var recentRecords: [CareerMatchRecord] { Array(gameRecords.filter { $0.playerID == player.id && $0.completed }.prefix(5)) }
    private var abilities: PlayerAbilities? { abilityProfiles.first { $0.playerID == player.id } }
    private var todayTraining: CareerTrainingRecord? { trainingRecords.first { $0.playerID == player.id && $0.gameDate == player.gameDate } }
    private var savedTrainingProgress: (title: String, attempts: Int)? {
        guard let record = todayTraining, let session = try? record.snapshot() else { return nil }
        let title: String
        if session.selectedKind == .pitch, session.pitchStudy == nil, let code = session.pitchCode,
           let name = player.pitches.first(where: { $0.code == code })?.name ?? PitchType(rawValue: code)?.label {
            title = name + " 숙련 훈련"
        } else {
            title = session.title
        }
        return (title, session.scores.count)
    }
    private var age: Int { (try? calendar?.age(of: player)) ?? player.startAge }
    private struct HomeRefreshKey: Equatable {
        let playerID: UUID
        let date: String
        let revision: Int?
        let actionDate: String?
        let match: MatchDisplaySnapshot.Token?
        let trainingKey: String?
        let trainingRevision: Int?
        let trainingCompleted: Bool?
        let schoolID: String
        let schoolName: String
        let startAge: Int
        let skin: Int
        let hair: Int
        let kit: Int
        let hairStyle: Int
        let expression: Int
        let lifecycle: Data?
        let matchVisible: Bool
        let transitionIdle: Bool
    }
    @State private var homeDisplaySnapshot: HomeDisplaySnapshot?
    @State private var homeDisplaySnapshotKey: HomeRefreshKey?
    private var homeRefreshKey: HomeRefreshKey {
        let today = gameRecords.first { $0.playerID == player.id && $0.gameDate == player.gameDate }
        return HomeRefreshKey(playerID: player.id, date: player.gameDate, revision: calendar?.revision,
            actionDate: calendar?.actionDate, match: today.map(MatchDisplaySnapshot.Token.init),
            trainingKey: todayTraining?.key, trainingRevision: todayTraining?.revision, trainingCompleted: todayTraining?.completed,
            schoolID: player.schoolID, schoolName: player.schoolName, startAge: player.startAge,
            skin: player.skin, hair: player.hair, kit: player.kit, hairStyle: player.hairStyle, expression: player.expression,
            lifecycle: player.lifecycleData, matchVisible: presentedMatchLobby != nil, transitionIdle: transition.display == nil)
    }
    private var activeHomeSnapshot: HomeDisplaySnapshot? {
        homeDisplaySnapshotKey == homeRefreshKey ? homeDisplaySnapshot : nil
    }
    private func refreshHomeDisplaySnapshot() {
        guard presentedMatchLobby == nil, transition.display == nil else { return }
        let key = homeRefreshKey
        homeDisplaySnapshot = HomeDisplaySnapshot.load(player: player, calendar: calendar, records: gameRecords)
        homeDisplaySnapshotKey = key
    }

    @ViewBuilder private func rolePicker(compact: Bool = false) -> some View {
                if !players.isEmpty {
                    if !compact {
                        Text("나의 선수").font(ManagementPixelFont.readable(.sectionTitle)).foregroundStyle(GameTheme.gold)
                    }
                    let roleLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
                    roleLayout {
                        ForEach(players.filter {!$0.isRetired}) { candidate in
                            let identity = rosterIdentities[candidate.id]
                            Button { select(candidate.id) } label: {
                                HStack(alignment: .center, spacing: 8) {
                                    if !compact {
                                        ManagementPortrait(appearance: identity?.appearance ?? HomeDisplaySnapshot.neutralAppearance(player: candidate), role: candidate.role, number: candidate.jerseyNumber)
                                            .frame(width: 44, height: 52).accessibilityHidden(true)
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(candidate.name).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
                                        Text(compact ? candidate.role.label : candidate.roleDetail).font(.caption).fixedSize(horizontal: false, vertical: true)
                                        if !compact {
                                            Text(identity?.name ?? "소속 확인 중").font(.caption2).foregroundStyle(GameTheme.boardMuted).fixedSize(horizontal: false, vertical: true)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.padding(compact ? 8 : 10).frame(maxWidth: .infinity, minHeight: compact ? 44 : 72, alignment: .leading)
                                    .foregroundStyle(candidate.id == player.id ? GameTheme.gold : GameTheme.boardInk)
                                    .background(GameTheme.boardPanel)
                                    .overlay(Rectangle().strokeBorder(candidate.id == player.id ? GameTheme.gold : GameTheme.boardLine, lineWidth: 2))
                            }.buttonStyle(.plain).accessibilityIdentifier("homeRole-" + candidate.roleRaw)
                                .accessibilityAddTraits(candidate.id == player.id ? .isSelected : [])
                        }
                    }
                    if players.contains(where:{$0.isRetired}) {
                        Menu("은퇴 선수 기록실") {
                            ForEach(players.filter { $0.isRetired }) {archived in Button(archived.name+" · "+archived.role.label) {select(archived.id)}}
                        }.frame(minHeight:44).accessibilityIdentifier("openRetiredCareers")
                    }
                }
    }

    private var affiliationLabel:String {
        if let presentedMatchLobby {return presentedMatchLobby.affiliation}
        if let snapshot = activeHomeSnapshot { return snapshot.affiliation }
        let current = currentAffiliationLabel
        return current == player.displaySchoolName ? current : current + " · 출신 " + player.displaySchoolName
    }
    private var currentAffiliationLabel:String {
        if let presentedMatchLobby {return presentedMatchLobby.currentAffiliation}
        if let snapshot = activeHomeSnapshot { return snapshot.currentAffiliation }
        return calendar == nil ? (player.startAge <= 18 ? player.displaySchoolName : "무소속") : "소속 확인 중"
    }
    @State private var clubSelection: ClubSelectionReview?
    @State private var clubSelectionFailure: String?
    #if DEBUG
    @State private var injectedSelectionFailure = false
    #endif
    @State private var selectedTab = ManagementTab.home
    @State private var showSettings = false
    @State private var showCalendar = false
    @State private var showRest = false
    @State private var resumeTrainingAfterRest = false
    @State private var roomDetail: ManagementRoomDetail?
    @State private var rootAction: ManagementRootAction?
    @State private var careerSection = ManagementCareerSection.observation
    @Query private var contractEvaluations: [CareerContractEvaluation]
    @Query(sort: \CareerScoutingReport.period, order: .reverse) private var roomReports: [CareerScoutingReport]
    @State private var roomObservationLines = ["보고서 없음", "상세에서 확인"]
    @State private var roomProjectLines = ["과제 미설정"]
    @State private var roomCalendarLines = ["자료", "없음"]
    @State private var roomGrowthLines = ["기록 없음"]
    @State private var roomContractLines = ["자료 확인"]
    private struct PresentedMatchLobby {
        let day: CalendarDayPresentation?
        let action: GameLobbyAction
        let schedule:(title:String,date:String,teams:[String],number:Int?)
        let affiliation:String
        let currentAffiliation:String
        let appearance:PlayerAppearance
        let calendarStatus:CalendarScheduleStatus
        let teamIDs:[String:String]
    }
    @State private var presentedMatchLobby: PresentedMatchLobby?
    private func gameScheduleStatus(_ calendar:CareerCalendarState)->CalendarScheduleStatus {
        presentedMatchLobby?.calendarStatus ?? activeHomeSnapshot?.calendarStatus ?? .failed("일정을 확인하는 중입니다.")
    }
    private func gameTeamID(_ calendar:CareerCalendarState,on date:GameDate)->String {
        presentedMatchLobby?.teamIDs[date.description]
            ?? activeHomeSnapshot?.teamIDs[date.description] ?? player.schoolID
    }
    #if DEBUG
    @State private var autoQAStarted=false
    #endif
    private var gameLobbyDay: CalendarDayPresentation? {
        if let presentedMatchLobby { return presentedMatchLobby.day }
        guard let calendar, let snapshot = activeHomeSnapshot else { return nil }
        return snapshot.day(role: player.role,
            starter: clubSelection?.isStarter, selectionFailed: clubSelectionFailure != nil,
            actionUsed: calendar.hasAction(on: player.gameDate), trainingPending: todayTraining?.completed == false)
    }
    private var gameLobbyAction: GameLobbyAction {
        if let presentedMatchLobby { return presentedMatchLobby.action }
        guard let calendar, let snapshot = activeHomeSnapshot else { return .unavailable }
        return snapshot.action(role: player.role, starter: clubSelection?.isStarter,
            selectionFailed: clubSelectionFailure != nil, actionUsed: calendar.hasAction(on: player.gameDate),
            trainingPending: todayTraining?.completed == false)
    }
    private func openGameLobbyAction() {
        refreshHomeDisplaySnapshot()
        switch gameLobbyAction {
        case .unavailable, .schedule: showCalendar = true
        case .training: chooseFacility("facility-training")
        case .season: chooseFacility("facility-standings")
        case .game: showMatchLobby()
        }
    }
    private func showMatchLobby() {
        gameSection = .schedule
        roomDetail = .game(gameSection)
    }
    private var stadiumSchedule: (title: String, date: String, teams: [String], number: Int?) {
        if let presentedMatchLobby {return presentedMatchLobby.schedule}
        guard calendar != nil else { return ("일정 확인", "", ["선수 일정 확인 필요"], nil) }
        guard let snapshot = activeHomeSnapshot else { return ("일정 확인", "", ["일정을 확인하는 중"], nil) }
        let status = snapshot.calendarStatus
        guard let schedule = status.schedule else { return ("일정 확인", "", ["조회 오류 · 다시 확인"], nil) }
        guard let fixture = schedule.today ?? schedule.upcoming.first(where: { $0.date.description > player.gameDate }) else {
            return ("시즌 일정", "", ["전체 일정 확인"], nil)
        }
        return (schedule.today == nil ? "다음 경기" : "오늘 경기", ManagementDisplay.date(fixture.date.description),
                [CareerTeamDirectory.name(fixture.awayID, schools: schools), CareerTeamDirectory.name(fixture.homeID, schools: schools)], fixture.number)
    }
    private var stadiumEntryTitle: String {
        switch gameLobbyAction {
        case .schedule: "다음 일정"
        case .unavailable: "일정 확인"
        case .training: "훈련 이어하기"
        case .season: "시즌 결산"
        case .game: "경기 준비"
        }
    }
    private var roomRefreshKey: String {
        "\(player.id)-\(player.gameDate)-\(calendar?.revision ?? -1)-\(roomReports.first(where: { $0.playerID == player.id })?.payload.hashValue ?? 0)-\(presentedMatchLobby != nil)-\(transition.display == nil)"
    }
    private var headerAppearance:PlayerAppearance {
        if let presentedMatchLobby {return presentedMatchLobby.appearance}
        if calendar == nil, player.startAge > 18 { return HomeDisplaySnapshot.neutralAppearance(player: player) }
        if let snapshot = activeHomeSnapshot { return snapshot.appearance }
        guard calendar != nil else {return player.appearance.wearing(teamID:player.schoolID)}
        return HomeDisplaySnapshot.neutralAppearance(player: player)
    }
    private var currentMenuVenue: StadiumIdentity? {
        (headerAppearance.uniformTeamID ?? headerAppearance.schoolKitID).map { StadiumIdentity(homeTeamID: $0) }
    }
    private var clubhouseVenue: StadiumIdentity? {
        headerAppearance.uniformTeamID.map { StadiumIdentity(homeTeamID: $0) }
    }
    private var clubhouseTodayAction: ClubhouseTodayAction {
        if todayTraining?.completed == false {
            let training = savedTrainingProgress
            let title = training?.title ?? "훈련"
            let buttonName = title.hasSuffix(" 훈련") ? String(title.dropLast(" 훈련".count)) : title
            return ClubhouseTodayAction(heading: "진행 중인 훈련", detail: training?.title,
                                        buttonTitle: buttonName + " 이어하기", trainingAttempts: training?.attempts)
        }
        switch gameLobbyAction {
        case .unavailable:
            if activeHomeSnapshot?.calendarStatus.errorMessage != nil {
                return ClubhouseTodayAction(heading: "일정을 불러오지 못했어요", buttonTitle: "일정 확인")
            }
            return ClubhouseTodayAction(heading: "일정 확인 중", buttonTitle: "일정 확인")
        case .schedule:
            let snapshot = activeHomeSnapshot
            let next = snapshot?.calendarStatus.schedule?.upcoming.first { $0.date.description > player.gameDate }
            let detail = next.map { fixture in
                let date = ManagementDisplay.date(fixture.date.description)
                return "다음 경기 · \(date)\n\(clubhouseTeamName(fixture.awayID)) 대 \(clubhouseTeamName(fixture.homeID))"
            }
            let heading = snapshot?.calendarStatus.schedule?.today == nil ? "오늘 경기 없음" : "오늘 경기 완료"
            return ClubhouseTodayAction(heading: heading, detail: detail ?? "전체 일정을 확인하세요.", buttonTitle: "다음 일정")
        case .training:
            return ClubhouseTodayAction(heading: "진행 중인 훈련", buttonTitle: "훈련 이어하기")
        case .season:
            return ClubhouseTodayAction(heading: "시즌 일정 종료", detail: "이번 시즌 성적과 순위를 확인하세요.", buttonTitle: "시즌 결산")
        case .game(let entry):
            let snapshot = activeHomeSnapshot
            let heading: String?
            switch snapshot?.saved {
            case .playing?: heading = "진행 중인 경기"
            case .invalid?: heading = "경기 기록 확인 필요"
            default: heading = nil
            }
            let button = entry == "오늘 경기 준비" ? "경기 준비" : entry
            guard let snapshot, let fixture = snapshot.calendarStatus.schedule?.today,
                  let ownTeam = snapshot.teamIDs[fixture.date.description], fixture.includes(ownTeam) else {
                return ClubhouseTodayAction(heading: heading, detail: "대진 정보를 확인하세요.", buttonTitle: button)
            }
            let atHome = fixture.homeID == ownTeam
            return ClubhouseTodayAction(heading: heading, buttonTitle: button, matchup: [
                .init(team: clubhouseTeamName(ownTeam), isOwn: true, isHome: atHome),
                .init(team: clubhouseTeamName(fixture.opponent(of: ownTeam)), isOwn: false, isHome: !atHome)
            ])
        }
    }
    private func clubhouseTeamName(_ teamID: String) -> String {
        CareerTeamDirectory.name(teamID, schools: schools)
    }
    @ViewBuilder private var navigationHeader: some View {
        ManagementSpatialHeader(player: player, affiliation: affiliationLabel,
                                currentAffiliation:currentAffiliationLabel,
                                originSchoolName:age > 18 ? player.displaySchoolName:nil,
                                appearanceOverride:headerAppearance, age: age,
                                used: calendar?.hasAction(on: player.gameDate) == true,
                                pending: todayTraining?.completed == false,
                                compact: selectedTab == .home,
                                settings: selectedTab == .home ? { showSettings = true } : nil) { roomDetail = .profile }
        if let clubSelectionFailure {
            VStack(alignment: .leading, spacing: 8) {
                Text("기용 조회 실패 · " + clubSelectionFailure).font(.subheadline).accessibilityIdentifier("homeSelectionError")
                Button("기용 다시 확인") { refreshSelection(); refreshHomeDisplaySnapshot() }
                    .frame(minHeight: 44).accessibilityIdentifier("retryHomeSelection")
            }.foregroundStyle(GameTheme.boardInk).padding(12).background(GameTheme.boardPanel)
        }
    }
    private var screenMusic:GameMusicTrack {
        if let roomDetail {
            switch roomDetail {
            case .training, .trainingEntry, .pitchLibrary:return .trainingReady
            case .game, .gameEntry:return .matchReady
            default:return .menu
            }
        }
        switch selectedTab {case .home:return .home;case .training:return .trainingReady;case .game:return .matchReady;default:return .menu}
    }
    var body: some View {
        Group {
            if presentedMatchLobby != nil {
                // 경기 sheet 뒤의 구장·헤더가 매 공의 원장 변경으로 다시 배치되지 않게 한다.
                GameTheme.board.ignoresSafeArea().accessibilityHidden(true)
            } else if selectedTab == .game {
                let schedule = stadiumSchedule
                ManagementStadiumRoom(selection: $selectedTab, scheduleTitle: schedule.title, date: schedule.date,
                                      teams: schedule.teams, fixtureNumber: schedule.number, schools: schools, entryTitle: stadiumEntryTitle, entryStatus: gameLobbyAction.title,
                                      stadium: currentMenuVenue,
                                      choose: chooseFacility) { navigationHeader }
            } else {
                ManagementSpatialRoom(asset: roomAsset, title: roomTitle, facilities: roomFacilities,
                                      selection: $selectedTab, choose: chooseFacility, home: { selectedTab = .home }) { navigationHeader }
                    .spatialAbilities(HomeAbilitySummary(player: player, abilities: abilities).originals)
                    .spatialHomeVenue(selectedTab == .home ? clubhouseVenue : nil)
                    .spatialTodayAction(clubhouseTodayAction)
            }
        }
        .gameMusic(screenMusic)
        .task(id: homeRefreshKey) {
            if presentedMatchLobby == nil, transition.display == nil { refreshHomeDisplaySnapshot() }
        }
        .task(id: rosterIdentityKey) {
            if presentedMatchLobby == nil, transition.display == nil { refreshRosterIdentities() }
        }
        .task(id: homeRefreshKey) {
            if presentedMatchLobby == nil, transition.display == nil { refreshSelection() }
        }
        .task(id: roomRefreshKey) {
            if presentedMatchLobby == nil, transition.display == nil { refreshRoomProjection() }
        }
        #if DEBUG
        .task {
            let args=ProcessInfo.processInfo.arguments
            if !autoQAStarted,args.contains("-live-career-performance"),args.contains("-qa-full-career-root"),args.contains("-qa-auto-enter-game"),player.name=="ProfileQA" {
                autoQAStarted=true;selectedTab = .game;roomDetail = .gameEntry
            }
        }
        #endif
        .id(player.id)
        .preferredColorScheme(.dark)
        .sheet(item: $roomDetail, onDismiss: performRootAction) { detail in
            ManagementLiveDetail(detail: $roomDetail, trainingKind: $trainingKind, fallback: detail) { detail, trainingKind in
            NavigationStack {
                Group {
                    if detail == .pitchLibrary, let calendar {
                        PitchRepertoireView(player: player, calendar: calendar)
                    } else if detail == .observationGrowth, let calendar {
                        ObservationReviewView(player: player, calendar: calendar, initialSection: .growth)
                    } else if detail == .trainingEntry, let calendar {
                        CareerTrainingDestination(player: player, calendar: calendar)
                    } else if detail == .gameEntry, let calendar {
                        CareerGameEntryView(player: player, calendar: calendar, schools: schools).equatable()
                    } else if case .game(let section) = detail {
                        gameDocument(section)
                    } else if let section = notebookSection(detail) {
                        playerNotebook(section)
                    } else if case .training(let section) = detail {
                        trainingNotebook(section, selectedKind: trainingKind)
                    } else if detail == .career(.contracts) {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 24) {
                                careerContent(.contracts)
                            }.padding(16)
                        }.accessibilityIdentifier("roomDetailScroll").background(GameTheme.board)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 24) {
                                switch detail {
                                case .career(let section): careerContent(section)
                                case .observationCalendar: observationCalendar
                                case .training, .player, .profile, .game, .gameEntry, .pitchLibrary, .trainingEntry, .observationGrowth: Text("일정 자료를 확인할 수 없습니다.")
                                }
                            }.padding(16)
                        }.accessibilityIdentifier("roomDetailScroll").background(GameTheme.board)
                    }
                }
                .navigationTitle(detail.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ManagementToolbarAction(title: "닫기", identifier: "closeRoomDetail") { roomDetail = nil }
                }
                .toolbarBackground(GameTheme.board, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
            }.environment(\.careerCompletionNavigation, completionNavigation())
                .presentationDragIndicator(.visible).presentationDetents([.large]).preferredColorScheme(.dark)
            }
        }
        .sheet(isPresented: $showSettings) { SaveProtectionView() }
        .sheet(isPresented: $showCalendar, onDismiss: performRootAction) {
            if let calendar {
                NavigationStack {
                    ScrollView {
                        CareerCalendarPanel(player: player, state: calendar, schools: schools, transition: transition,
                            onOpenMatch: { leaveCalendar(for: calendarMatchDestination) },
                            onOpenRecords: { leaveCalendar(for: .gameRecords) })
                            .padding(16)
                    }.accessibilityIdentifier("calendarDetailScroll")
                        .background(GameTheme.board).navigationTitle("일정 · 날짜 관리").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ManagementToolbarAction(title: "닫기", identifier: "closeCalendar") { showCalendar = false } }
                }.environment(\.careerCompletionNavigation, completionNavigation(fromCalendar: true))
                    .preferredColorScheme(.dark)
            }
        }
        .sheet(isPresented: $showRest, onDismiss: {
            if resumeTrainingAfterRest {
                resumeTrainingAfterRest = false
                roomDetail = .trainingEntry
            } else { performRootAction() }
        }) {
            if let calendar {
                CareerRestConfirmation(player: player, state: calendar, revision: calendar.revision,
                    onCompleted: { refreshHomeDisplaySnapshot() },
                    onContinue: { rootAction = completionDestination.action }, continueTitle: completionDestination.title,
                    pendingTrainingTitle: savedTrainingProgress?.title,
                    onResumeTraining: { resumeTrainingAfterRest = true })
            }
        }
            .onChange(of: player.id) { _, _ in roomDetail = nil; showOriginals = false; playerSection = .abilities; trainingSection = .abilities; gameSection = .schedule; careerSection = .observation; trainingKind = player.role == .pitcher ? .pitch : .contact }
            .onChange(of: recentRecords.map(MatchDisplaySnapshot.Token.init), initial: true) { _, _ in
                var next: [String: MatchDisplaySnapshot] = [:]
                for record in recentRecords {
                    var cached = recentSnapshots[record.key] ?? MatchDisplaySnapshot()
                    _ = try? cached.refresh(record)
                    next[record.key] = cached
                }
                recentSnapshots = next
            }
            .environment(\.careerMatchVisibility, { visible in
                if visible {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-qa-home-live-projection") {return}
                    #endif
                    guard presentedMatchLobby == nil,let calendar else { return }
                    refreshHomeDisplaySnapshot()
                    let status = gameScheduleStatus(calendar)
                    presentedMatchLobby = PresentedMatchLobby(day:gameLobbyDay,action:gameLobbyAction,
                        schedule:stadiumSchedule,affiliation:affiliationLabel,currentAffiliation:currentAffiliationLabel,
                        appearance:headerAppearance,
                        calendarStatus:status,teamIDs:activeHomeSnapshot?.teamIDs ?? [:])
                } else {
                    presentedMatchLobby = nil
                    refreshHomeDisplaySnapshot()
                }
            })
    }


    /// Read-only projection: never ensures a report, acknowledges an offer, or saves a result.
    private func refreshRoomProjection() {
        guard presentedMatchLobby == nil, transition.display == nil else { return }
        roomObservationLines = ["보고서 없음", "상세에서 확인"]
        roomCalendarLines = ["자료", "없음"]
        roomGrowthLines = ["기록 없음"]
        do {
            if let row = roomReports.first(where: { $0.playerID == player.id }) {
                let report = try row.snapshot()
                if let interests = report.interests {
                    if let interest = interests.entries.first {
                        roomObservationLines = [interest.name, interest.roleLabel]
                    } else { roomObservationLines = ["관심 구단 없음", "관찰 자료 확인"] }
                } else { roomObservationLines = ["이전 보고서", "관심 기록 없음"] }
                if report.nextDate > player.gameDate {
                    let date = report.nextDate.split(separator: "-")
                    if date.count == 3, let month = Int(date[1]), let day = Int(date[2]) { roomCalendarLines = ["\(month)월", "\(day)일"] }
                } else { roomCalendarLines = ["관찰", "확인"] }
                let changed = report.abilities.originals.filter { $0.growth != nil }.max { abs($0.growth ?? 0) < abs($1.growth ?? 0) }
                if let changed, let growth = changed.growth {
                    if growth == 0 { roomGrowthLines = ["변화 없음"] }
                    else if abs(growth) < 0.05 { roomGrowthLines = ["미세 변화"] }
                    else { roomGrowthLines = [(changed.id == "homeVelocity" ? "구속" : changed.label) + (growth > 0 ? "+" : "") + growth.formatted(.number.precision(.fractionLength(1)))] }
                }
            }
        } catch {
            roomObservationLines = ["보고서 조회 오류", "상세에서 재확인"]
            roomCalendarLines = ["자료", "확인"]
        }
        roomProjectLines = ["과제 미설정"]
        roomContractLines = ["자료 확인"]
        guard let calendar else { return }
        do {
            let owner = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
            if let project = owner.activeProject(on: player.gameDate) {
                let progress = try CareerProjectStore.progress(project, player: player, on: player.gameDate, in: context)
                let goal = progress.task?.trainingGoal ?? 3
                roomProjectLines = ["훈련 \(progress.trainingKeys.count)/\(goal)", "\(player.role == .batter ? "타석" : "아웃") \(progress.sample)/\(progress.requiredSample)"]
            }
            let domestic = try ContractMarketStore.domestic(player: player, calendar: calendar, in: context)
            let foreign = (owner.overseasCareer ?? OverseasCareerJournal()).marketEntries(on: player.gameDate)
            let count = domestic.filter { $0.status == "검토 가능" }.count + foreign.filter { $0.status == "검토 가능" }.count
            roomContractLines = ["제의 \(count)건"]
        } catch {
            roomProjectLines = ["과제 조회 오류"]
            roomContractLines = ["제의 조회 오류"]
        }
    }

    private func refreshSelection() {
        guard presentedMatchLobby == nil, transition.display == nil else { return }
        do {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-v48-selection-query-failure"), !injectedSelectionFailure {
                injectedSelectionFailure = true
                throw MatchError.invalidRecord
            }
            #endif
            if let calendar {
                clubSelection = try ClubSelectionStore.projection(player: player, calendar: calendar, in: context)
            } else {
                clubSelection = nil
            }
            clubSelectionFailure = nil
        } catch {
            clubSelection = nil
            clubSelectionFailure = error.localizedDescription
        }
    }

    private enum ManagementRootAction {
        case create, practice, tab(ManagementTab), matchLobby, gameEntry, calendar, trainingEntry, gameRecords
    }
    private var calendarMatchDestination: ManagementRootAction {
        switch completionDestination.action {
        case .calendar: return .matchLobby
        case let action: return action
        }
    }
    private var completionDestination: (title: String, action: ManagementRootAction) {
        guard let calendar else { return ("일정 확인", .calendar) }
        // Consult the current revision, not the lobby snapshot retained while a match is on screen.
        let schedule = CalendarScheduleStatus(player: player, state: calendar).schedule
        let saved = CalendarSavedMatch.read(schedule?.today.flatMap { fixture in
            gameRecords.first { $0.playerID == player.id && $0.fixtureID == fixture.id }
        })
        let step = CareerCompletionStep.resolve(scheduleAvailable: schedule != nil,
            trainingPending: todayTraining?.completed == false, hasFixture: schedule?.today != nil,
            actionUsed: calendar.hasAction(on: player.gameDate), saved: saved)
        switch step {
        case .checkSchedule: return ("일정 확인", .calendar)
        case .resumeTraining: return ("훈련 이어하기", .trainingEntry)
        case .prepareMatch: return ("경기 준비", .gameEntry)
        case .resumeMatch: return ("경기 이어하기", .gameEntry)
        case .checkMatch: return ("경기 기록 확인", .gameEntry)
        case .nextDate: return ("다음 일정", .calendar)
        case .checkToday: return ("오늘 일정 확인", .calendar)
        }
    }
    private func completionNavigation(fromCalendar: Bool = false) -> CareerCompletionNavigation {
        CareerCompletionNavigation(title: completionDestination.title, openNext: {
            let action = completionDestination.action
            if fromCalendar { leaveCalendar(for: action) } else { leaveRoom(for: action) }
        }, openPlayer: {
            if fromCalendar { leaveCalendar(for: .tab(.player)) } else { leaveRoom(for: .tab(.player)) }
        })
    }
    private func leaveRoom(for action: ManagementRootAction) {
        rootAction = action
        roomDetail = nil
    }
    private func leaveCalendar(for action: ManagementRootAction) {
        rootAction = action
        showCalendar = false
    }
    private func performRootAction() {
        guard let action = rootAction else { return }
        rootAction = nil
        switch action {
        case .create: create()
        case .practice: play()
        case .tab(let tab): selectedTab = tab
        case .matchLobby:
            refreshHomeDisplaySnapshot()
            showMatchLobby()
        case .gameEntry: roomDetail = .gameEntry
        case .calendar: showCalendar = true
        case .trainingEntry: roomDetail = .trainingEntry
        case .gameRecords: chooseFacility("facility-gameRecords")
        }
    }
    private var roomAsset: String {
        switch selectedTab {
        case .home: "ClubhouseRoomV59"
        case .player: "LockerRoomV59"
        case .training: player.role == .batter ? "BattingRoomV62" : "BullpenRoomV62"
        case .game: "StadiumInteriorV83"
        case .career: "ScoutRoomV59"
        }
    }
    private var roomTitle: String {
        switch selectedTab {
        case .home: "클럽하우스"
        case .player: "선수 라커룸"
        case .training: player.role == .batter ? "타격 훈련장" : "불펜 훈련장"
        case .game: "경기장"
        case .career: "스카우트실"
        }
    }
    private var roomFacilities: [ManagementFacility] {
        let action = calendar?.hasAction(on: player.gameDate) == true ? "오늘 행동 완료" : "오늘 행동 전"
        switch selectedTab {
        case .home:
            return [
                .spatial("clubhouse-game", "경기장", "일정 · 상대 분석"),
                .spatial("clubhouse-training", "훈련장", action, recommended: true),
                .spatial("clubhouse-career", "스카우트실", "관찰 · 계약"),
                .spatial("clubhouse-rest", "휴식", "피로 회복 최대 −\(DailyRecovery.rest)"),
                .spatial("clubhouse-player", "선수 라커룸", "능력 · 특성 · 기록"),
                .spatial("facility-calendar", "오늘 일정", ManagementDisplay.date(player.gameDate), preview: [Int(player.gameDate.suffix(2)).map(String.init) ?? "확인"]),
                .spatial("facility-observation", "관찰 보고서", "최근 확정 자료"),
                .spatial("facility-review", "성장 비교", "관찰일 사이 변화")]
        case .player:
            let summary = HomeAbilitySummary(player: player, abilities: abilities)
            return [
                .spatial("facility-abilities", "능력치 보드", summary.originals.map { $0.label + " " + $0.current.formatted(.number.precision(.fractionLength(1))) }.joined(separator: ", "), recommended: true),
                .spatial("facility-profile", "라커룸", player.name + " · #" + String(player.jerseyNumber)),
                .spatial("facility-traits", "특성 관리", "보유 · 최대 3개 활성"),
                .spatial("facility-records", "선수 수첩", "성장 · 최근 5경기 · 시즌", preview: [player.name, "#" + String(player.jerseyNumber)]),
                .spatial("facility-positions", player.role == .batter ? "포지션 수첩" : "구종 수첩", player.role == .batter ? player.roleDetail : "보유 \(player.pitches.count)개 · 숙련도")]
        case .training:
            let pitching = player.role == .pitcher
            let saved = savedTrainingProgress
            let progress = todayTraining?.completed == false
                ? saved.map { "\($0.title) 이어하기 · \($0.attempts)/5회 완료" } ?? "진행 중 · 이어하기"
                : action
            return [
                .object("facility-training", pitching ? "불펜 투구" : "타격 케이지", progress,
                        x: 0.50, y: pitching ? 0.211 : 0.216, width: pitching ? 0.26 : 0.35, recommended: true),
                .object("facility-physical", "피지컬", "주루·수비·멘탈 · 능력별 전용 훈련", x: pitching ? 0.087 : 0.135, y: pitching ? 0.407 : 0.386, width: pitching ? 0.12 : 0.15, height: 0.09, kind: .roomChalk),
                .object("facility-traitTraining", "특성", "특성 훈련 · 조건 · 습득 진척", x: pitching ? 0.949 : 0.943, y: pitching ? 0.54 : 0.635, width: 0.10, height: 0.075),
                .object("facility-positionTraining", pitching ? "구종" : "포지션", pitching ? "보유 \(player.pitches.count)개 · 숙련도" : "포지션 XP · 숙련",
                        x: pitching ? 0.940 : 0.931, y: pitching ? 0.630 : 0.714, width: pitching ? 0.115 : 0.13, kind: .roomNote),
                .object("roomPrimary", todayTraining?.completed == false ? "훈련\n이어하기" : "훈련\n수첩", todayTraining?.completed == true ? "오늘 완료 · 결과 열기" : todayTraining == nil ? "능력·특성·포지션 훈련 선택" : progress, x: 0.49, y: 0.59, width: 0.21, height: 0.075, kind: .trainingBook),
                .object("facility-practice", "자유 연습", "행동 · 피로 소모 없음 · 실제 성장 없음", x: pitching ? 0.168 : 0.18, y: pitching ? 0.735 : 0.73, width: 0.23)]
        case .game: return [] // The stadium uses its own physical scoreboard and structures.
        case .career:
            return [
                .spatial("facility-observation", "관찰 보고서", roomObservationLines.joined(separator: " · "), preview: roomObservationLines, recommended: true),
                .spatial("facility-goals", "목표 과제", roomProjectLines.joined(separator: " · "), preview: roomProjectLines),
                .spatial("facility-observation-calendar", "관찰", roomCalendarLines.joined(separator: " "), preview: roomCalendarLines),
                .spatial("facility-review", "성장 비교", "관찰 확정 당시 시작 대비 · " + roomGrowthLines.joined(separator: " · "), preview: roomGrowthLines),
                .spatial("facility-contracts", "계약", roomContractLines.joined(separator: " · "), preview: roomContractLines)]
        }
    }
    private func chooseFacility(_ id: String) {
        switch id {
        case "homeTodayAction":
            if todayTraining?.completed == false { roomDetail = .trainingEntry }
            else { openGameLobbyAction() }
        case "clubhouse-settings": showSettings=true
        case "clubhouse-game": selectedTab = .game
        case "clubhouse-training":
            if todayTraining?.completed == false { roomDetail = .trainingEntry }
            else { selectedTab = .training }
        case "clubhouse-career": selectedTab = .career
        case "clubhouse-player": selectedTab = .player
        case "clubhouse-rest": showRest = true
        case "facility-profile": roomDetail = .profile
        case "facility-abilities": playerSection = .abilities; roomDetail = .player(playerSection)
        case "facility-traits": playerSection = .traits; roomDetail = .player(playerSection)
        case "facility-records": playerSection = .records; roomDetail = .player(playerSection)
        case "facility-positions":
            playerSection = .positions
            roomDetail = player.role == .pitcher ? .pitchLibrary : .player(.positions)
        case "facility-training":
            trainingKind = facilityTrainingKind
            trainingSection = .abilities
            roomDetail = .training(.abilities)
        case "facility-physical": trainingKind = .speed; trainingSection = .abilities; roomDetail = .training(trainingSection)
        case "facility-traitTraining": trainingSection = .traits; roomDetail = .training(trainingSection)
        case "facility-positionTraining":
            trainingSection = .positions
            roomDetail = player.role == .pitcher ? .pitchLibrary : .training(.positions)
        case "facility-practice": trainingSection = .practice; roomDetail = .training(trainingSection)
        case "facility-calendar": showCalendar = true
        case "facility-analysis": gameSection = .analysis; roomDetail = .game(gameSection)
        case "facility-game": openGameLobbyAction()
        case "roomPrimary":
            if selectedTab == .game { openGameLobbyAction() }
            else {
                trainingKind = facilityTrainingKind
                trainingSection = .abilities
                roomDetail = todayTraining != nil ? .trainingEntry : .training(.abilities)
            }
        case "facility-gameRecords": gameSection = .records; roomDetail = .game(gameSection)
        case "facility-standings": gameSection = .standings; roomDetail = .game(gameSection)
        case "facility-observation-calendar": roomDetail = .observationCalendar
        case "facility-review": roomDetail = .observationGrowth
        case "facility-observation": careerSection = .observation; roomDetail = .career(careerSection)
        case "facility-goals": careerSection = .goals; roomDetail = .career(careerSection)
        case "facility-contracts": careerSection = .contracts; roomDetail = .career(careerSection)
        default: break
        }
    }
    private var observationCalendar: some View {
        ManagementPanel("관찰 일정", surface: .paper) {
            ManagementMetricRow(title: "현재 일자", value: ManagementDisplay.date(player.gameDate))
            if let row = roomReports.first(where: { $0.playerID == player.id }) {
                switch Result(catching: { try row.snapshot() }) {
                case .success(let report):
                    ManagementMetricRow(title: "최근 확정 관찰", value: ManagementDisplay.date(report.observedDate, includeYear: true))
                    ManagementMetricRow(title: "다음 관찰 주기", value: ManagementDisplay.date(report.nextDate, includeYear: true))
                    ManagementMetricRow(title: "집계 기간", value: ManagementDisplay.date(report.sampleStart) + " ~ " + ManagementDisplay.date(report.observedDate))
                case .failure(let error):
                    Text("관찰 자료 조회 실패 · " + error.localizedDescription).managementFont(.body)
                }
            } else {
                Text("저장된 관찰 보고서가 없습니다. 관찰 보고서에서 첫 주기를 확인할 수 있습니다.").managementFont(.body)
            }
            Button("관찰 보고서 열기") {
                careerSection = .observation
                roomDetail = .career(.observation)
            }.buttonStyle(ManagementButtonStyle(variant: .secondary))
        }.accessibilityElement(children: .contain).accessibilityIdentifier("homeObservationCalendar")
    }
    @State private var playerSection = ManagementPlayerSection.abilities
    @State private var trainingSection = ManagementTrainingSection.abilities
    @State private var gameSection = ManagementGameSection.schedule
    @State private var trainingKind = TrainingKind.contact
    private var facilityTrainingKind: TrainingKind { player.role == .pitcher ? .pitch : .contact }
    private func allowedTrainingKind(_ kind: TrainingKind) -> TrainingKind { kind.allows(player.roleRaw) ? kind : facilityTrainingKind }

    private func notebookSection(_ detail: ManagementRoomDetail) -> ManagementPlayerSection? {
        switch detail {
        case .profile: .summary
        case .player(let section): section
        default: nil
        }
    }

    private func playerNotebook(_ section: ManagementPlayerSection) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                rolePicker(compact: section != .summary)
                playerContent(section)
            }.padding(16)
        }
        .accessibilityIdentifier("roomDetailScroll")
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if section != .summary {
                    PlayerNotebookCompactIdentity(player: player, affiliation: currentAffiliationLabel,
                        appearance: headerAppearance)
                }
                ManagementSectionTabs(options: ManagementPlayerSection.allCases,
                    selection: Binding(get: { section }, set: { next in
                        playerSection = next
                        roomDetail = next == .summary ? .profile : .player(next)
                    }), title: { $0 == .positions && player.role == .pitcher ? "구종" : $0.title },
                    identifier: "playerSection", horizontal: true, compactAccessibility: true)
            }.padding(.horizontal, 16).padding(.vertical, 8).background(GameTheme.board)
        }
        .background(GameTheme.board)
    }

    @ViewBuilder private func playerContent(_ section: ManagementPlayerSection) -> some View {
        let summary = HomeAbilitySummary(player: player, abilities: abilities)
        switch section {
        case .summary:
            PlayerNotebookIdentity(player: player, affiliation: affiliationLabel, age: age,
                appearanceOverride: headerAppearance, actionAvailable: calendar.map { !$0.hasAction(on: player.gameDate) })
        case .abilities:
            PlayerNotebookHighlights(values: summary.originals)
            ManagementPanel("기량 분포 · 현재와 시작", surface: .paper) {
                Text("원 능력 0~100점 · 숙련도/포지션 XP와 별도").managementFont(.helper).foregroundStyle(GameTheme.navy)
                if let abilities { Text(abilities.label).managementFont(.helper).foregroundStyle(Color(hex: 0x237459)).accessibilityIdentifier("homeArchetype") }
                let chart = summary.originals
                if chart.count == (player.role == .batter ? 7 : 8) { HomeRadarChart(values: chart, onPaper: true) }
                else { Text("능력 자료를 확인할 수 없습니다.").managementFont(.helper) }
            }
            DisclosureGroup("능력별 성장 기록", isExpanded: $showOriginals) {
                ForEach(summary.originals) { NotebookAbilityStrip(value: $0) }
            }.font(.subheadline.bold()).tint(GameTheme.gold).foregroundStyle(GameTheme.boardInk)
                .padding(14).background(GameTheme.boardPanel).overlay(Rectangle().strokeBorder(GameTheme.boardLine))
                .accessibilityIdentifier("homeAbilityDetails")
            if let weakest = summary.originals.min(by: { $0.current < $1.current }),
               let kind = TrainingKind.allCases.first(where: { "home" + $0.rawValue.lowercased() == weakest.id.lowercased() && $0.allows(player.roleRaw) }) {
                Button(kind.label + " 훈련 고르기") {
                    trainingKind = kind; trainingSection = .abilities; roomDetail = .training(.abilities)
                }.buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("abilityTrainWeakest")
            }
            if let calendar { DevelopmentHomePanel(player: player, calendar: calendar) }
            if player.role == .pitcher {
                ManagementPanel("보유 구종 · 숙련도") {
                    ForEach(summary.pitches) { value in
                        HStack(spacing: 12) {
                            MatchGrip(code: value.id, hand: player.throwingHandRaw).frame(width: 34, height: 42).accessibilityHidden(true)
                            NotebookAbilityStrip(value: value)
                        }
                    }
                    Text("구속은 능력 점수 · 변화구 종합과 개별 구종 숙련은 구분합니다.").managementFont(.helper).foregroundStyle(GameTheme.boardMuted)
                    if let calendar { pitchLibrary(calendar) }
                }
            }
        case .traits: TraitManagementPanel(player: player, calendar: calendar, onBoard: true, compact: true).id(player.id)
        case .positions:
            if player.role == .pitcher { if let calendar { pitchLibrary(calendar) } }
            else { PositionHomePanel(player: player, calendar: calendar) }
        case .records:
            if let calendar {
                GamePanel(title: "커리어 일지", onBoard: true) {
                    Text("경기 · 훈련 · 스카우트 · 계약 · 시상")
                        .managementFont(.helper).foregroundStyle(GameTheme.boardMuted)
                    NavigationLink {
                        CareerJournalView(player: player, calendar: calendar, schools: schools).id(player.id)
                    } label: {
                        Text("커리어 일지 보기")
                    }
                    .buttonStyle(ManagementButtonStyle())
                    .accessibilityIdentifier("playerOpenCareerJournal")
                }
                .overlay {
                    Rectangle().strokeBorder(GameTheme.gold, lineWidth: ManagementTheme.Control.border)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            MatchAbilityGrowthHomePanel(player: player, records: gameRecords)
                if let latest = trainingRecords.first(where: { $0.playerID == player.id && $0.completed }), let result = try? latest.snapshot() {
                    GamePanel(title: "최근 훈련 성장", onBoard: true) {
                        let name = result.position?.label ?? result.trait?.label ?? result.pitchCode.flatMap { code in player.pitches.first { $0.code == code }?.name ?? PitchType(rawValue: code)?.label } ?? result.selectedKind.label
                        Text("\(latest.gameDate) · \(name)  \(result.before, specifier: "%.1f") → \(result.after, specifier: "%.1f")")
                            .font(.subheadline.bold()).accessibilityIdentifier("homeTrainingGrowth")
                        if result.position != nil {
                            Text("XP +\(result.positionGainXP, specifier: "%.1f") · 잔여 \(result.positionAfter.xp, specifier: "%.1f") / 100 · 다음 새 경기 반영")
                                .font(.caption).foregroundStyle(GameTheme.growth).accessibilityIdentifier("homePositionTrainingGrowth")
                        } else if let study = result.pitchStudy {
                            Text("습득 진척 +\(result.gain, specifier: "%.1f") / 100 · \(result.after == 100 ? "등록 숙련 \((study.restoredMastery ?? 20).formatted(.number.precision(.fractionLength(1))))" : "다음 훈련일에 이어서 학습")")
                                .font(.caption).foregroundStyle(GameTheme.growth).accessibilityIdentifier("homePitchStudyGrowth")
                        } else {
                            Text("\(result.trait == nil ? "성장" : "진척") +\(result.gain, specifier: "%.1f") · 평균 \(result.average, specifier: "%.1f")점 · \(result.trait == nil ? "다음 새 경기 반영" : "습득 후 직접 활성화")")
                                .font(.caption).foregroundStyle(GameTheme.growth)
                        }
                    }
                }
                if let recent = gameRecords.first(where: { $0.playerID == player.id && $0.completed }),
                   let experience = recentSnapshots[recent.key]?.match?.positionExperience {
                    GamePanel(title: "최근 경기 · 실전 포지션 XP", onBoard: true) {
                        Text("\(experience.position.label) · 수비 \(experience.events.count)회 / 아웃 \(experience.successes)회")
                            .font(.subheadline)
                        Text("XP +\(experience.gainedXP, specifier: "%.1f") · 숙련 \(experience.before.mastery, specifier: "%.1f") → \(experience.after.mastery, specifier: "%.1f")")
                            .font(.headline).foregroundStyle(GameTheme.growth).accessibilityIdentifier("homeGamePositionGrowth")
                    }
                }

            recentGames
            if let calendar {
                NavigationLink { CareerSeasonScreen(player: player, state: calendar, schools: schools, transition: transition) } label: { Text("내 시즌 성적 · 결산") }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("playerOpenSeason")
            }
        }
        if players.filter({ !$0.isRetired }).count < PlayerRole.allCases.count {
            Button("다른 역할 선수 만들기") { leaveRoom(for: .create) }.buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("createOtherRole")
        }
    }

    private func trainingNotebook(_ section: ManagementTrainingSection, selectedKind: TrainingKind) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                trainingContent(section, selectedKind: selectedKind)
            }.padding(16)
        }
        .accessibilityIdentifier("roomDetailScroll")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if section == .abilities, let calendar {
                Group {
                    if todayTraining != nil {
                        trainingLink(calendar)
                    } else {
                        abilityPreparation(calendar, kind: allowedTrainingKind(selectedKind), saved: false)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 8)
                    .background(GameTheme.board)
                    .overlay(alignment: .top) {
                        Rectangle().fill(GameTheme.boardLine).frame(height: 1).allowsHitTesting(false)
                    }
            }
        }
        .background(GameTheme.board)
    }

    @ViewBuilder private func trainingContent(_ section: ManagementTrainingSection, selectedKind: TrainingKind) -> some View {
        if let calendar {
            TrainingEquipmentSections(selection: section, pitcher: player.role == .pitcher) { next in
                trainingSection = next; roomDetail = .training(next)
            }
            if section != .abilities, todayTraining != nil { trainingLink(calendar) }
            switch section {
            case .abilities:
                trainingFacilities(selectedKind)
                trainingAbilities(calendar, selectedKind: selectedKind)
            case .traits:
                ManagementPanel("특성 습득 훈련") {
                    ForEach(PlayerTrait.allCases) { trait in
                        HStack(spacing: 12) {
                            TraitPixelIcon(trait: trait).frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(trait.label).managementFont(.label)
                                Text(trait.condition).managementFont(.helper).foregroundStyle(GameTheme.boardMuted)
                            }
                        }
                        NavigationLink { TraitTrainingLiveView(player: player, calendar: calendar, initialTrait: trait) } label: { Text(trait.label + " 훈련 준비") }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(calendar.hasAction(on: player.gameDate) || todayTraining != nil)
                            .accessibilityIdentifier("hubTraitTraining-" + trait.rawValue)
                    }
                }
            case .positions:
                if player.role == .pitcher { pitchLibrary(calendar) }
                else { PositionHomePanel(player: player, calendar: calendar) }
            case .practice:
                NavigationLink { TrainingPracticeView(sourcePlayers: players.filter {!$0.isRetired}, initialRole: player.role) } label: { Text("자유 연습 · 성장/날짜/피로 변화 없음") }
                    .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier("openTrainingPractice")
                Button("투구 연습장 입장") { leaveRoom(for: .practice) }.buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("openMatch")
            }
            if calendar.hasAction(on: player.gameDate) && todayTraining == nil {
                Text("오늘 행동을 사용했습니다. 자유 연습은 이용할 수 있습니다.").managementFont(.helper).foregroundStyle(GameTheme.gold)
            }
        }
        #if DEBUG
        DisclosureGroup("개발용 화면 확인") {
            NavigationLink("인플레이 · 상황별 검증") { FieldReplayVerification() }.accessibilityIdentifier("openFieldVerification")
            NavigationLink("스카우트·계약 · 화면 시안") { ScoutingContractPreview() }.accessibilityIdentifier("openScoutingPreview")
            NavigationLink("포지션 훈련 · 화면 미리보기") { PositionTrainingPreview() }.accessibilityIdentifier("openPositionPreview")
        }.tint(GameTheme.gold)
        #endif
    }

    private func trainingFacilities(_ selectedKind: TrainingKind) -> some View {
        let active = allowedTrainingKind(selectedKind)
        let physical = active.isField || active == .mental
        let pitching = player.role == .pitcher
        return VStack(alignment: .leading, spacing: 8) {
            Image(pitching ? "BullpenRoomV62" : "BattingRoomV62").resizable().interpolation(.none)
                .scaledToFill().frame(height: typeSize.isAccessibilitySize ? 72 : 96)
                .frame(maxWidth: .infinity).clipped().accessibilityHidden(true)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            layout {
                trainingFacilityButton("피지컬", detail: "스피드·수비·멘탈", identifier: "trainingFacilityPhysical",
                    selected: physical, kind: .speed)
                trainingFacilityButton(pitching ? "불펜 투구" : "타격 케이지",
                    detail: pitching ? "구종·구속·제구" : "컨택·파워·선구안", identifier: "trainingFacilityRole",
                    selected: !physical, kind: facilityTrainingKind)
            }
        }
    }

    private func trainingFacilityButton(_ title: String, detail: String, identifier: String,
                                        selected: Bool, kind: TrainingKind) -> some View {
        Button { trainingKind = kind } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.bold())
                Text(detail).font(.caption)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
        }.buttonStyle(ManagementButtonStyle(variant: .secondary, selected: selected, compact: true))
            .accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier(identifier)
    }

    private func abilityPreparation(_ calendar: CareerCalendarState, kind: TrainingKind, saved: Bool) -> some View {
        NavigationLink { CareerTrainingDestination(player: player, calendar: calendar, initialKind: kind) } label: {
            Text(kind.label + " 훈련 준비")
        }
        .buttonStyle(ManagementButtonStyle()).disabled(saved || calendar.hasAction(on: player.gameDate))
        .accessibilityIdentifier(saved ? "openNewAbilityTraining" : "openTraining")
    }

    private func trainingAbilities(_ calendar: CareerCalendarState, selectedKind: TrainingKind) -> some View {
        let activeTrainingKind = allowedTrainingKind(selectedKind)
        let previewCode = (try? todayTraining?.snapshot())?.pitchCode ?? (try? PitchSelectionStore.resolve(player: player)) ?? ""
        return VStack(alignment: .leading, spacing: 16) {
            if player.role == .pitcher { PitchStudyContinuationCard(player: player, calendar: calendar) }
            ManagementPanel(activeTrainingKind.label + " · 오늘의 연습", surface: .paper) {
                TrainingCostStrip(fatigue: player.fatigue)
                if todayTraining != nil { abilityPreparation(calendar, kind: activeTrainingKind, saved: true) }
                Text("준비 화면에서 확인 · 아직 행동을 사용하지 않아요").managementFont(.helper)
            }.accessibilityElement(children: .contain).accessibilityIdentifier("trainingQuickPreparation")
            DisclosureGroup("다른 훈련 고르기 · 현재 " + activeTrainingKind.label) {
                TrainingEquipmentShelf(player: player, values: HomeAbilitySummary(player: player, abilities: abilities).originals, selection: activeTrainingKind) { trainingKind = $0 }
            }.tint(GameTheme.gold).accessibilityElement(children: .contain).accessibilityIdentifier("trainingEquipmentChoices")
            TrainingScenePreview(player: player, kind: activeTrainingKind, pitchCode: previewCode,
                appearanceOverride:headerAppearance)
            DisclosureGroup("연습 방법 · 성장과 보유 구종") {
            TrainingInstructionCard(kind: activeTrainingKind, drillVersion: trainingCardVersion(activeTrainingKind)) {
                Text(trainingMethod(activeTrainingKind)).managementFont(.body).accessibilityIdentifier("trainingHubMethod")
                if let current = HomeAbilitySummary(player: player, abilities: abilities).originals.first(where: { $0.id.lowercased() == "home" + activeTrainingKind.rawValue.lowercased() }) {
                    NotebookAbilityStrip(value: current, onPaper: true)
                }
                if activeTrainingKind == .pitch { pitchLibrary(calendar) }
                DisclosureGroup("현재 능력·성장 예상·보유 구종") {
                    if activeTrainingKind == .pitch {
                        Text("보유 구종 · 준비 화면에서 선택").managementFont(.label)
                        ForEach(player.pitches.sorted { $0.order < $1.order }) { pitch in
                            TrainingPitchTile(code: pitch.code, hand: player.throwingHandRaw, mastery: pitch.mastery)
                        }
                        Text("준비 화면에서 훈련할 보유 구종을 선택합니다.").managementFont(.helper)
                    } else {
                        let value = HomeAbilitySummary(player: player, abilities: abilities).originals.first { $0.id == "home" + activeTrainingKind.rawValue.prefix(1).uppercased() + activeTrainingKind.rawValue.dropFirst() }
                        if let value {
                            ManagementMetricRow(title: "현재 능력", value: String(format: "%.1f", value.current))
                            let policy=(try? player.lifecycle)?.development?.policy(kind:activeTrainingKind,on:player.gameDate)
                            let round=CareerTraining(playerID:player.id,date:player.gameDate,role:player.roleRaw,pitchCode:nil,before:value.current,fatigue:player.fatigue,age:age,calendarRevision:calendar.revision,kind:activeTrainingKind)
                            let low=estimatedGrowth(round,policy:policy,score:0)-value.current
                            let high=estimatedGrowth(round,policy:policy,score:100)-value.current
                            let target = min(100, floor(value.current) + 1)
                            ManagementMetricRow(title: "다음 능력 목표", value: String(format: "%.1f → %.1f", value.current, target))
                            ProgressView(value: value.current >= 100 ? 1 : value.current - floor(value.current)).tint(Color(hex: 0x237459))
                            Text("5회 완료 후 예상 " + String(format: "%.1f ~ %.1f", value.current + low, value.current + high)).managementFont(.helper)
                            Text("미세 성장도 누적 저장됩니다.").managementFont(.helper)
                        }
                    }
                    ManagementMetricRow(title: "완료 후 피로", value: "\(player.fatigue) → \(min(100, player.fatigue + TrainingRules.fatigueCost))")
                    Text("5회 결과·나이·피로에 따라 성장 · 준비 화면 이동은 오늘 행동을 사용하지 않습니다.").managementFont(.helper)
                }.tint(GameTheme.navy).accessibilityIdentifier("trainingPreparationDetails")
            }
            }.tint(GameTheme.gold).accessibilityElement(children: .contain).accessibilityIdentifier("trainingMethodDetails")
        }
    }
    private func trainingCardVersion(_ kind: TrainingKind) -> Int? {
        if let session = try? todayTraining?.snapshot(), session.selectedKind == kind { return session.drillVersion }
        return 1
    }
    private func trainingMethod(_ activeTrainingKind: TrainingKind) -> String {
        if let saved = todayTraining, let session = try? saved.snapshot(), session.selectedKind == activeTrainingKind {
            return activeTrainingKind.drillDescription(version: session.drillVersion)
        }
        return activeTrainingKind.drillDescription
    }
    private func estimatedGrowth(_ round:CareerTraining,policy:TrainingGrowthPolicy?,score:Int) -> Double {
        var training=round;training.scores=Array(repeating:score,count:5);training.growthPolicy=policy
        return training.after
    }
    private func pitchLibrary(_ calendar: CareerCalendarState) -> some View {
        NavigationLink { PitchRepertoireView(player: player, calendar: calendar) } label: {
            Text("구종 보관함 · 습득 / 교체")
        }.buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("openPitchLibrary")
    }

    private func trainingLink(_ calendar: CareerCalendarState) -> some View {
        let status = gameScheduleStatus(calendar)
        let saved = savedTrainingProgress
        let completed = todayTraining?.completed == true
        let title = saved.map { $0.title + (completed ? " 결과" : " 이어하기") }
            ?? (completed ? "오늘 훈련 기록" : "진행 중인 훈련 이어하기")
        let detail = saved.map { "\($0.attempts)/5회 완료" }
            ?? (completed ? "결과 수첩 열기" : "저장된 시도부터 이어하기")
        return NavigationLink { CareerTrainingDestination(player: player, calendar: calendar) } label: {
            HStack(spacing: 10) {
                ManagementMenuIcon(tab: .career, size: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(ManagementPixelFont.readable(.label)).fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.caption).foregroundStyle(GameTheme.boardMuted)
                }
                Spacer(minLength: 8)
                Text("›").font(.title3)
            }.padding(12).frame(minHeight: 44).background(GameTheme.boardPanel)
                .overlay(ManagementStepFrame().strokeBorder(GameTheme.gold, lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(GameTheme.boardInk).accessibilityIdentifier("openTraining")
            .disabled(status.schedule == nil || calendar.hasAction(on: player.gameDate) && todayTraining == nil)
    }
    private func gameDocument(_ section: ManagementGameSection) -> some View {
        VStack(spacing: 0) {
            ManagementSectionTabs(options: ManagementGameSection.allCases,
                selection: Binding(get: { section }, set: { gameSection = $0; roomDetail = .game($0) }),
                title: { $0.title }, identifier: "gameSection", horizontal: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(GameTheme.board)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    gameContent(section)
                }.padding(16)
            }.id(section).accessibilityIdentifier("roomDetailScroll")
        }.background(GameTheme.board)
            .sheet(item:$resumeRosterRecord,onDismiss:{refreshHomeDisplaySnapshot()}) { record in
                if let calendar {MatchResumeRosterSheet(player:player,calendar:calendar,record:record,schools:schools)}
            }
    }

    @ViewBuilder private func gameContent(_ section: ManagementGameSection) -> some View {
        ManagementFileHeader(eyebrow: section == .analysis ? "DUGOUT / PLAN" : section == .records ? "SCOREBOOK" : section == .standings ? "LEAGUE TABLE" : "GAME DAY",
                             title: section == .analysis ? "오늘 상대와 준비" : section == .records ? "내 경기 기록" : section == .standings ? "팀의 시즌 경쟁" : "오늘 경기 · 다음 일정",
                             note: section == .records ? "완료된 내 경기와 시즌 합계" : section == .standings ? "팀 순위 · 개인 성적과 구분" : "입장 전 준비 · 진행 경기는 저장된 상태로 이어갑니다")
        if let calendar {
            let status = gameScheduleStatus(calendar)
            switch section {
            case .schedule:
                let pending=gameRecords.filter {$0.playerID == player.id && !$0.completed && $0.rulesVersion == "native-continuation-v1"}.sorted {$0.gameDate < $1.gameDate}
                if !pending.isEmpty {
                    ManagementPanel("미완료 경기 · 재개 명단") {
                        ForEach(pending) {record in
                            Button(record.gameDate+" · "+CareerTeamDirectory.name(record.opponentID,schools:schools)+" · 명단 확인") {resumeRosterRecord=record}
                                .buttonStyle(ManagementButtonStyle(variant:.secondary)).accessibilityIdentifier("openPendingResumeRoster-"+record.key)
                            if let continuation=try? record.snapshot().continuation,
                               (continuation.phase == .active && continuation.activeDate == player.gameDate) || (continuation.phase == .scheduled && continuation.resumeDate == player.gameDate) {
                                NavigationLink {CareerGameEntryView(player:player,calendar:calendar,schools:schools).equatable()} label: {Text("저장된 경기 이어가기")}
                                    .buttonStyle(ManagementButtonStyle(variant:.primary)).accessibilityIdentifier("continuePendingMatch-"+record.key)
                            }
                        }
                    }
                }
                if presentedMatchLobby == nil {ClubSelectionHomePanel(player:player,calendar:calendar)}
                ManagementPanel("오늘 경기 · 출전") {
                    if let message = status.errorMessage { Text(message).managementFont(.body).accessibilityIdentifier("gameHubScheduleError") }
                    else if let fixture = status.schedule?.today {
                        Text("\(fixture.number)/30차전 · \(CareerTeamDirectory.name(fixture.opponent(of: gameTeamID(calendar,on:fixture.date)), schools: schools))").managementFont(.label)
                        playActions(calendar, training: false)
                    } else { Text("오늘은 비경기일입니다.").managementFont(.body) }
                    NavigationLink {
                        ScrollView {
                            CareerCalendarPanel(player: player, state: calendar, schools: schools, transition: transition,
                                onOpenMatch: { leaveRoom(for: calendarMatchDestination) },
                                onOpenRecords: { leaveRoom(for: .gameRecords) })
                                .padding(16)
                        }.background(GameTheme.board).navigationTitle("일정 · 날짜 관리").navigationBarTitleDisplayMode(.inline)
                    } label: { Text("연간 일정 · 날짜 진행") }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("hubCalendar")
                    ForEach(Array((status.schedule?.upcoming ?? []).prefix(3)), id: \.id) { fixture in
                        Text("\(fixture.date.description) · \(CareerTeamDirectory.name(fixture.opponent(of: gameTeamID(calendar,on:fixture.date)), schools: schools)) · \(fixture.isAppearance(for: player.role) ? "기본 출전 차례 · 기용 별도" : "순번 휴식 · 팀 경기")").managementFont(.helper)
                    }
                }
            case .analysis:
                if status.schedule?.today != nil {
                    NavigationLink { CareerGameEntryView(player: player, calendar: calendar, schools: schools).equatable() } label: { Text("상대 투수 · 타선 · 경기 준비") }
                        .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier("hubOpponentAnalysis")
                    Text("완료 원장의 시즌 성적과 구종·능력을 확인합니다. 저장된 경기는 해당 경기 자료를 유지합니다.").managementFont(.helper)
                } else { Text("상대 분석은 경기일에 열립니다. 홈에서 다음 일정까지 진행하세요.").managementFont(.body) }
            case .records:
                recentGames
                NavigationLink { CareerSeasonScreen(player: player, state: calendar, schools: schools, transition: transition) } label: { Text("내 시즌 누적 · 결산") }.buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("gameOpenSeason")
            case .standings: AnnualLeagueHomePanel(player: player, state: calendar, schools: schools, transition: transition)
            }
        }
    }
    @ViewBuilder private func careerContent(_ section: ManagementCareerSection) -> some View {
        CareerDeskHeader(section: section)
        ManagementSectionTabs(options: ManagementCareerSection.allCases, selection: Binding(get: { section }, set: { careerSection = $0; roomDetail = .career($0) }), title: { $0.title }, identifier: "careerSection", horizontal: true)
        if let calendar {
            switch section {
            case .observation:
                ScoutingObservationHomePanel(player: player, calendar: calendar)
                NavigationLink { ObservationReviewView(player: player, calendar: calendar) } label: { Text("28일 관찰 결산 · 다음 행동") }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("openObservationReview")
            case .goals:
                let targetState = Result { try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context).developmentTarget }
                NavigationLink { CareerObjectivesView(player: player, calendar: calendar) } label: { CareerObjectivesHomeLabel(player: player, calendar: calendar) }
                    .buttonStyle(CareerDeskRouteStyle()).accessibilityIdentifier("openCareerObjectives")
                switch targetState {
                case .success(nil):
                    Text("먼저 목표 구단과 모집 역할을 정하세요. 필요한 훈련과 관찰 과제가 이어집니다.")
                        .managementFont(.body).accessibilityIdentifier("careerFirstStep")
                    DisclosureGroup("소속 구단 목표 · 특별 활동 · 역할 확인") {
                        careerGoalRoutes(calendar)
                    }.tint(GameTheme.gold).accessibilityElement(children: .contain).accessibilityIdentifier("careerOtherRoutes")
                case .success:
                    careerGoalRoutes(calendar)
                case .failure(let error):
                    Text("목표 자료 조회 실패 · " + error.localizedDescription).managementFont(.body)
                        .accessibilityIdentifier("careerTargetReadError")
                    careerGoalRoutes(calendar)
                }
            case .contracts:
                NavigationLink { ContractMarketView(player: player, calendar: calendar) } label: { CareerDeskRoute(icon: "NavCareerV1", title: "계약 시장 · 잔류 / 외부 비교", detail: "유효 제의 · 역할 · 발효일을 비교") }
                    .buttonStyle(CareerDeskRouteStyle()).accessibilityIdentifier("openContractMarket")
                ContractEvaluationHomePanel(player: player, calendar: calendar).id(player.id)
                CareerContractStatusPanel(player: player, calendar: calendar).id(player.id)
                CareerPathHomePanel(player: player, calendar: calendar).id(player.id)
                CareerLifecyclePanel(player:player,calendar:calendar)
            }
        }
    }

    @ViewBuilder private func careerGoalRoutes(_ calendar: CareerCalendarState) -> some View {
                NavigationLink { GoalSpecialActivitiesView(player: player, calendar: calendar) } label: { CareerDeskRoute(icon: "NavTrainingV1", title: "목표 구단 · 특별 훈련 / 평가전", detail: "부족 조건에 맞는 훈련과 실전 점검") }
                    .buttonStyle(CareerDeskRouteStyle()).accessibilityIdentifier("openGoalSpecial")
                NavigationLink { ClubSeasonGoalsScreen(player: player, calendar: calendar) } label: { HStack(spacing: 14) {
                        Image("NavGameV1").resizable().interpolation(.none).frame(width: 40, height: 40).accessibilityHidden(true)
                        ClubSeasonHomeLabel(player: player, calendar: calendar)
                        Text("›").font(.title2).accessibilityHidden(true)
                    } }.buttonStyle(CareerDeskRouteStyle()).accessibilityIdentifier("openClubSeasonGoals")
                NavigationLink { ClubRoleScreen(player: player, calendar: calendar) } label: { CareerDeskRoute(icon: "NavGameV1", title: "구단 역할 · 출전 / 승격 준비", detail: "현재 역할과 다음 기용 조건 확인") }
                    .buttonStyle(CareerDeskRouteStyle()).accessibilityIdentifier("openClubRole")
    }

    @ViewBuilder private func playActions(_ calendar: CareerCalendarState, training: Bool = true) -> some View {
        let status = gameScheduleStatus(calendar)
        let saved = status.schedule?.today.flatMap { fixture in gameRecords.first { $0.playerID == player.id && $0.fixtureID == fixture.id } }
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout {
            if training {
            NavigationLink { CareerTrainingDestination(player: player, calendar: calendar) } label: {
                Text(todayTraining.map { $0.completed ? "오늘 훈련 결과" : "훈련 이어하기 · \((try? $0.snapshot().scores.count) ?? 0)/5" }
                     ?? (player.role == .batter ? "타자 훈련" : "투수 훈련"))
            }.buttonStyle(GameButtonStyle(secondary: true, onBoard: true)).accessibilityIdentifier("openTraining")
                .disabled(status.schedule == nil || calendar.hasAction(on: player.gameDate) && todayTraining == nil)
            }
            if status.schedule?.today != nil {
                NavigationLink { CareerGameEntryView(player: player, calendar: calendar, schools: schools).equatable() } label: {
                    Text(saved?.completed == true ? "오늘 경기 결과" : (saved == nil ? "오늘 경기 시작" : "오늘 경기 이어하기"))
                }.buttonStyle(GameButtonStyle(onBoard: true)).accessibilityIdentifier("openCareerGame")
                    .disabled(!calendar.hasAction(on: player.gameDate) && saved == nil)
            }
        }
        if status.schedule?.today != nil && !calendar.hasAction(on: player.gameDate) && saved == nil {
            Text("훈련 또는 휴식 후 오늘 기용에 따라 개인 경기나 팀 경기를 진행합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
        }
    }

    private var recentGames: some View {
        ManagementPanel("최근 5경기 · 스코어북") {
            let recent = recentRecords
            Text("내 팀 경기 원장 · 비출전 팀 경기 포함\n개인 시즌 성적은 완료한 내 출전만 합산합니다.")
                .font(.subheadline).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("recentRecordsScope")
            if recent.isEmpty {
                Text("완료한 경기가 없습니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            } else {
                Text(player.role == .batter ? "경기별 안타 · 오래된 경기부터" : "경기별 탈삼진 · 오래된 경기부터")
                    .font(.subheadline.bold()).foregroundStyle(GameTheme.boardMuted)
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(Array(recent.reversed())) { record in
                        let match = recentSnapshots[record.key]?.match
                        let count = match.map { player.role == .batter ? $0.line.hits : $0.line.pitchingStrikeouts }
                        VStack(spacing: 6) {
                            Text(!record.appearance ? "비출전" : count.map(String.init) ?? "—").font(.caption.monospacedDigit().bold())
                            Rectangle().fill(record.appearance && count != nil ? GameTheme.gold : GameTheme.boardLine)
                                .frame(height: record.appearance && count != nil ? CGFloat(min(64, 6 + (count ?? 0) * 6)) : 4)
                                .frame(maxHeight: 64, alignment: .bottom)
                            Text(String(record.gameDate.suffix(5)).replacingOccurrences(of: "-", with: "/"))
                                .font(.caption2.monospacedDigit())
                        }.frame(maxWidth: .infinity)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(ManagementDisplay.date(record.gameDate) + ", " + (!record.appearance ? "비출전" : count.map { "\($0)" } ?? "미기록"))
                    }
                }.padding(.vertical, 8).accessibilityIdentifier("recentGameTrend")
            }
            ForEach(Array(recent)) { record in
                if let match = recentSnapshots[record.key]?.match {
                    recentTicket(record, match: match)
                } else if recentSnapshots[record.key] == nil { Text("기록 확인 중").font(.subheadline) }
                else { Text("\(record.gameDate) 기록을 읽을 수 없습니다. 기존 저장은 유지합니다.").font(.subheadline).foregroundStyle(GameTheme.gold) }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("homeGameResults")
    }
    private func recentTicket(_ record: CareerMatchRecord, match: CareerMatch) -> some View {
        let result = match.teamScore == match.opponentScore ? "무" : match.teamScore > match.opponentScore ? "승" : "패"
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            Text(result).font(.title2.bold()).frame(width: 44, height: 44)
                .foregroundStyle(GameTheme.navy).background(result == "승" ? GameTheme.growth : GameTheme.gold)
            VStack(alignment: .leading, spacing: 6) {
                Text(ManagementDisplay.date(record.gameDate)).font(.caption.monospacedDigit()).foregroundStyle(GameTheme.boardMuted)
                Text(CareerTeamDirectory.name(record.opponentID, schools: schools)).font(.headline)
                Text(record.appearance ? (player.role == .batter
                    ? "\(match.line.atBats)타수 \(match.line.hits)안타 · \(match.line.homeRuns)홈런"
                    : "\(match.line.pitchingOuts / 3).\(match.line.pitchingOuts % 3)이닝 · \(match.line.pitchingStrikeouts)K") : "비출전 · 팀 경기")
                    .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Text("\(match.teamScore) : \(match.opponentScore)").font(.title2.monospacedDigit().bold()).foregroundStyle(GameTheme.gold)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(GameTheme.navy, in: ManagementStepFrame())
            .overlay(ManagementStepFrame().strokeBorder(GameTheme.boardLine, lineWidth: 2))
            .accessibilityElement(children: .combine).accessibilityIdentifier("recentGame-" + record.key)
    }
}

private struct SeasonRecordTile: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.subheadline.bold()).foregroundStyle(GameTheme.boardMuted)
            Text(value).font(.title2.monospacedDigit().bold()).foregroundStyle(GameTheme.gold)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(14).frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
            .background(GameTheme.navy, in: ManagementStepFrame())
            .overlay(ManagementStepFrame().strokeBorder(GameTheme.boardLine, lineWidth: 1))
    }
}

struct SeasonPersonalRecord: View {
    let totals: PersonalSeasonTotals
    let role: PlayerRole
    var compact = false
    var coverage:PersonalSeasonCoverage? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    private var values: [(String, String)] {
        let l = totals.line
        return role == .batter ? [("출전", "\(totals.games)경기"), ("타율", totals.average), ("홈런", "\(l.homeRuns)"), ("타점", "\(l.rbi)")]
            : [("등판", "\(totals.games)경기"), ("이닝", totals.innings), ("실점", "\(l.runsAllowed)"), ("탈삼진", "\(l.pitchingStrikeouts)")]
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                ForEach(values.indices, id: \.self) { index in
                    SeasonRecordTile(label: values[index].0, value: values[index].1)
                }
            }.accessibilityElement(children: .ignore)
                .accessibilityLabel(values.map { "\($0.0) \($0.1)" }.joined(separator: " · "))
                .accessibilityIdentifier(compact ? "homeSeasonTotals" : "seasonTotals")
            Text("선택 연도의 완료한 내 공식 출전만 · 소속/리그 합산\n미완료·비출전·다른 팀 자동 경기·평가전 제외")
                .font(.subheadline).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("personalSeasonScope")
            if !compact {
                let codes=role == .batter ? ["OBP","SLG","OPS"]:["W","L","ER","ERA","WHIP"]
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:typeSize.isAccessibilitySize ? 1:2),spacing:8) {
                    ForEach(codes,id:\.self) {code in
                        SeasonRecordTile(label:code,value:code == "WHIP" ? totals.whip:coverage?.value(code) ?? "미집계")
                            .accessibilityElement(children:.combine).accessibilityIdentifier("seasonMetric-"+code)
                    }
                }
                if role == .pitcher, let coverage { Text("승패 채점 \(coverage.decisionGames)/\(coverage.games)경기 · 과거 미채점은 소급하지 않음").font(.subheadline).accessibilityIdentifier("personalDecisionCoverage") }
                Text(coverage?.label ?? "상세 기록 수집 범위를 확인할 수 없습니다.")
                    .font(.subheadline.monospacedDigit()).accessibilityIdentifier("seasonCoverage")
                if let coverage,coverage.missingGames>0,coverage.collectedGames>0 {
                    DisclosureGroup("상세 수집 \(coverage.collectedGames)경기만 별도 보기") {
                        Text(codes.map {"\($0) \(coverage.value($0,partial:true))"}.joined(separator:" · "))
                            .font(.subheadline.monospacedDigit()).fixedSize(horizontal:false,vertical:true)
                        Text("위의 전체 시즌 지표와 표본이 다릅니다. 미수집 경기를 0으로 채우지 않습니다.").font(.subheadline)
                    }.tint(GameTheme.gold)
                }
                DisclosureGroup("WAR · 미집계") {
                    Text("타격·주루·수비 기여, 포지션·리그 환경 보정, 대체선수 수준과 승리당 득점 기준을 확정한 뒤 제공할 지표입니다. 현재 능력치를 WAR로 환산하지 않습니다.").font(.subheadline)
                }.tint(GameTheme.gold)
                let l = totals.line
                DisclosureGroup("전체 원기록 · 집계 범위") {
                    Text(role == .batter
                        ? "\(l.plateAppearances)타석 · \(l.atBats)타수 \(l.hits)안타\n\(l.walks)볼넷 · \(l.strikeouts)삼진"
                        : "\(l.pitches)구 · 피안타 \(l.hitsAllowed) · 볼넷 \(l.pitchingWalks)\nWHIP \(totals.whip)")
                        .font(.subheadline.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("seasonRecordDetails")
                    if role == .pitcher {
                        Text("실점(R)과 자책점(ER)은 다릅니다. ER/ERA는 상세 수집·ER 채점이 모두 있는 시즌만 표시합니다. \(coverage?.earnedRunGames ?? 0)경기 ER 채점 · \(coverage?.unscoredPitchingGames ?? 0)경기 ER 미채점. 투수 승패는 별도입니다.")
                            .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                    }
                    Text(totals.games == 0 ? "완료한 개인 출전 기록이 없습니다." : "종료한 개인 출전만 합산 · 미완료/비등판·자동 팀 경기 제외")
                        .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                }.tint(GameTheme.gold).font(.subheadline.bold())
            }
        }
    }
}

struct CareerSeasonScreen: View {
    let player: CareerPlayer
    let state: CareerCalendarState
    let schools: [School]
    let transition: CareerTransition
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selectedYear: Int?
    @State private var displaySnapshot: CareerSeasonStore.DisplaySnapshot?
    @State private var awardResult: Result<CareerSeasonAwardBoard, Error>?
    @State private var error: String?
    private var summary: CareerSeasonSummary? { displaySnapshot?.summary }
    private func name(_ id: String) -> String { CareerTeamDirectory.name(id,schools:schools) }
    private func reload() {
        do {
            let year = try selectedYear ?? CareerSeasonStore.offseason(player: player, state: state, in: context)?.seasonYear ?? GameDate(player.gameDate).year
            displaySnapshot = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: year, in: context)
            awardResult = Result { try CareerSeasonAwardStore.board(player: player, state: state, year: year, in: context) }
            if selectedYear == nil { selectedYear = year }
            error = nil
        } catch { displaySnapshot = nil; awardResult = nil; self.error = error.localizedDescription }
    }
    private var ownTeamID: String { displaySnapshot?.teamID ?? player.schoolID }
    @ViewBuilder private var seasonAwards: some View {
        if let awardResult {
            switch awardResult {
            case .success(let board):
                SeasonAwardPanel(board: board, player: player, schools: schools, identifier: "seasonAwards")
                SeasonBestNinePanel(board: board, player: player, schools: schools, identifier: "seasonBestNine")
                    .id(board.year)
                SeasonGoldGlovePanel(board: board, player: player, schools: schools, identifier: "seasonGoldGlove")
                    .id(board.year)
            case .failure:
                ManagementPanel("개인 타이틀") {
                    Text("개인 타이틀을 불러오지 못했습니다.").managementFont(.helper)
                        .accessibilityIdentifier("seasonAwardsLoadError")
                    Button("다시 확인", action: reload).buttonStyle(ManagementButtonStyle(variant: .secondary))
                }
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let summary {
                    let league = summary.league
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                    layout {
                        Button("◀ 이전 연도") { selectedYear = league.year - 1 }
                            .disabled(league.year <= (try? GameDate(state.originDate).year) ?? league.year).accessibilityIdentifier("seasonPreviousYear")
                        Text("\(String(league.year)) SEASON").font(.headline.monospaced()).foregroundStyle(GameTheme.gold).frame(maxWidth: .infinity)
                        Button("다음 연도 ▶") { selectedYear = league.year + 1 }
                            .disabled(league.year >= (try? GameDate(player.gameDate).year) ?? league.year).accessibilityIdentifier("seasonNextYear")
                    }.buttonStyle(MatchPixelButtonStyle())
                    NavigationLink {ClubSeasonGoalsScreen(player:player,calendar:state,selectedYear:league.year)} label: {Text("이 시즌의 구단 목표 · 결산")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("seasonClubGoals")
                    GamePanel(title: summary.finalized ? "FINAL · 시즌 결산" : "LIVE · 시즌 진행 중", onBoard: true) {
                        if summary.finalized {
                            SeasonPixelTrophy().frame(width: 72, height: 72).frame(maxWidth: .infinity)
                            Text(summary.champions.count > 1 ? "팀 공동 우승" : "팀 우승")
                                .font(.caption.monospaced().bold()).foregroundStyle(GameTheme.gold)
                                .accessibilityIdentifier("seasonTeamChampionStatus")
                            Text(summary.champions.map { name($0.id) }.joined(separator: " · "))
                                .font(.title2.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("seasonChampion")
                            if league.hasGeographicDivisions {
                                ForEach([ClubIdentity.Division.east, .west], id: \.self) { division in
                                    let leaders = league.geographicStandings(division).filter { $0.rank == 1 }.map { name($0.id) }
                                    Text((division == .east ? "동부 1위 · " : "서부 1위 · ") + leaders.joined(separator: " · "))
                                        .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                                }
                            }
                        }
                        Text("SEASON SCOREBOOK").font(.caption.monospaced().bold()).foregroundStyle(GameTheme.gold)
                        Text(summary.finalized ? "모든 팀 30경기 종료 · 전체 \(league.fixtures.count)경기 확정" : "완료 \(league.results.count) / 대상 \(league.fixtures.count)경기")
                            .font(.title3.monospacedDigit().bold()).accessibilityIdentifier("seasonProgress")
                        ManagementProgress(title: "시즌 진행", value: ManagementProgressValue(current: Double(league.results.count), target: Double(league.fixtures.count)))
                        if !summary.finalized {
                            Text(league.hasFullSchedule ? "전체 일정이 끝나면 최종 순위와 우승팀을 확정합니다. 마지막 날 다른 팀 경기는 다음 날 처리됩니다." : "경력 시작 전/출전 연령 밖 일정을 제외한 부분 시즌입니다. 30경기 결산으로 확정하지 않습니다.")
                                .font(.caption).foregroundStyle(GameTheme.boardMuted)
                        }
                        Text("\(player.name) · \(name(ownTeamID)) · \(player.role.label)").font(.caption).accessibilityIdentifier("seasonPlayer")
                    }
                    GamePanel(title: "MY RECORD · 내 시즌 성적", onBoard: true) {
                        SeasonPersonalRecord(totals: summary.totals, role: player.role,coverage:summary.coverage)
                    }
                    if summary.finalized {
                        SeasonOffseasonPanel(player: player, state: state, seasonYear: league.year, transition: transition)
                    }
                    seasonAwards
                    GamePanel(title: summary.finalized ? "FINAL TABLE · 최종 순위" : "TABLE · 현재 순위", onBoard: true) {
                        ForEach(summary.finalStandings) { row in
                            VStack(alignment: .leading, spacing: 5) {
                                Text("\(row.rank.map { "\($0)위" } ?? "—") · \(name(row.id))\(row.id == ownTeamID ? " · 내 팀" : "")").font(.headline)
                                Text("\(row.games)경기 · \(row.wins)승 \(row.losses)패 \(row.draws)무 · 승률 \(row.percentage)").font(.caption.monospaced())
                            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(row.id == ownTeamID ? Color(hex: 0x244e48) : GameTheme.board)
                                .overlay(Rectangle().strokeBorder(row.id == ownTeamID ? GameTheme.gold : GameTheme.boardLine, lineWidth: 2))
                                .accessibilityElement(children: .combine).accessibilityIdentifier("seasonStanding-\(row.id)")
                        }
                        Text("승률 동률은 공동 순위·공동 우승\n전 경기 무승부일 때는 모든 팀 공동 우승·승률 —")
                            .font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }
                    Text("완료 원장과 저장된 날짜로 복원 · 조회는 날짜·나이·피로·보상을 변경하지 않습니다. 오프시즌은 하루 단위로 저장하며 다음 해 4월 1일에 새 연간 일정이 시작됩니다.")
                        .font(.caption).foregroundStyle(GameTheme.boardMuted)
                } else if let error {
                    GamePanel(title: "시즌 기록 확인 필요", onBoard: true) {
                        Text(error).accessibilityIdentifier("seasonLoadError")
                        Button("다시 확인", action: reload).buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("retrySeasonSummary")
                    }
                } else { ProgressView("시즌 불러오는 중").tint(GameTheme.gold) }
            }.padding(12)
        }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk)
            .navigationTitle("시즌 성적 · 결산").navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbarBackground(GameTheme.board, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar).toolbarColorScheme(.dark, for: .navigationBar)
            .task(id: "\(player.id):\(selectedYear ?? 0):\(player.gameDate):\(state.revision):\(transition.display == nil)") {
                if transition.display == nil { reload() }
            }
    }
}

struct SeasonPixelTrophy: View {
    var body: some View {
        Canvas { c, s in
            let u = min(s.width, s.height) / 16
            for r in [CGRect(x: 4, y: 1, width: 8, height: 7), CGRect(x: 5, y: 8, width: 6, height: 2),
                      CGRect(x: 7, y: 10, width: 2, height: 3), CGRect(x: 4, y: 13, width: 8, height: 2),
                      CGRect(x: 1, y: 2, width: 2, height: 5), CGRect(x: 3, y: 6, width: 2, height: 2),
                      CGRect(x: 13, y: 2, width: 2, height: 5), CGRect(x: 11, y: 6, width: 2, height: 2)] {
                c.fill(Path(CGRect(x: r.minX * u, y: r.minY * u, width: r.width * u, height: r.height * u)), with: .color(GameTheme.gold))
            }
            c.fill(Path(CGRect(x: 5 * u, y: 2 * u, width: 2 * u, height: 4 * u)), with: .color(GameTheme.boardInk))
        }.accessibilityHidden(true)
    }
}

struct SeasonOffseasonPanel: View {
    let player: CareerPlayer
    let state: CareerCalendarState
    let seasonYear: Int
    let transition: CareerTransition
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dismiss) private var dismiss
    @State private var plan: OffseasonPlan?
    @State private var loadError: String?
    @State private var receipt:CalendarAdvanceSummary?
    @State private var receiptFailure:String?
    @State private var failure: String?
    @State private var confirmBirthday = false
    private func reload() {
        do {
            let latest = try CareerSeasonStore.offseason(player: player, state: state, in: context)
            plan = latest?.seasonYear == seasonYear ? latest : nil; loadError = nil
        } catch { plan = nil; loadError = error.localizedDescription }
    }
    private func proceed(confirmed: Bool = false) {
        guard let plan else { return }
        do {
            if try CalendarProgression.isAnniversaryTomorrow(player: player, state: state), !confirmed {
                confirmBirthday = true; return
            }
            let revision = state.revision, date = player.gameDate
            transition.perform(date: date, label: "오프시즌 진행", reduced: reduced, cancellable: true) {
                receiptFailure=nil
                do {
                    receipt = try await CalendarProgression.advanceOffseason(player: player, state: state, seasonYear: plan.seasonYear,
                        revision: revision, expectedDate: date, confirmAnniversary: confirmed, in: context, onDaySaved: { saved in
                            transition.arrive(on: saved, reduced: reduced)
                            try? await Task.sleep(for: .milliseconds(reduced ? 0 : 35))
                        })
                } catch let error as CalendarAdvanceFailure {
                    receipt = error.summary; receiptFailure = error.reason
                    transition.arrive(on: error.summary.lastSavedDate, reduced: reduced)
                } catch { failure = error.localizedDescription }
                reload()
            }
        } catch { failure = error.localizedDescription }
    }
    var body: some View {
        GamePanel(title: "OFFSEASON · 다음 연도 준비", onBoard: true) {
            if let loadError {
                Text(loadError).font(.caption).accessibilityIdentifier("offseasonLoadError")
                Button("다시 확인", action: reload).buttonStyle(MatchPixelButtonStyle())
            } else if let plan {
                Text("\(plan.date.description) → \(plan.target.description)").font(.subheadline.monospaced().bold()).foregroundStyle(GameTheme.gold)
                    .accessibilityIdentifier("offseasonDates")
                Text("남은 \(plan.remainingDays)일 · \(plan.age)세 → \(plan.targetAge)세 · \(plan.targetAge<=19 ? SeasonSchedule.academicStatus(age:plan.targetAge):"성인 시즌 · 소속/계약 별도 확인")")
                    .font(.caption).accessibilityIdentifier("offseasonAge")
                Text("하루씩 저장 · 미사용 행동은 휴식 −\(DailyRecovery.rest) · 수면 −\(DailyRecovery.sleep)\n최대 30일 진행 후 계속 · 나이 변경 전 확인")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted)
                if let notice=plan.transitionNotice {
                    Text(notice)
                        .font(.caption).foregroundStyle(GameTheme.gold)
                }
                Button("다음 연도까지 · 최대 \(min(30, plan.remainingDays))일 진행") { proceed() }
                    .buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("advanceOffseason")
            } else {
                Text("이 결산의 다음 연도로 이미 진행했거나 현재 진행할 오프시즌이 아닙니다. 과거 기록은 보존됩니다.")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("offseasonUnavailable")
                Button("선수 홈으로") { dismiss() }.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("offseasonReturnHome")
            }
            if let receipt {
                CalendarProgressReceipt(summary:receipt,failure:receiptFailure,
                    retryEnabled:plan != nil && transition.display == nil && receipt.lastSavedDate == player.gameDate,retry:{proceed()})
                    .accessibilityIdentifier("offseasonSummary")
                if [.kboFA, .overseasFA].contains(receipt.stop), receipt.lastSavedDate == player.gameDate, transition.display == nil {
                    CalendarFANotice(player: player, calendar: state, date: receipt.lastSavedDate,
                                     overseas: receipt.stop == .overseasFA, canContinue: plan != nil) { proceed() }
                }
            }
        }
        .task(id: "\(seasonYear):\(player.gameDate):\(state.revision):\(transition.display == nil)") {
            if transition.display == nil { reload() }
        }
        .onDisappear { transition.requestCancel() }
        .managementConfirmationDialog("나이·학적 변경일로 진행할까요?", isPresented: $confirmBirthday, titleVisibility: .visible) {
            Button("확인하고 계속 진행") { proceed(confirmed: true) }
        } message: { Text("시작일 기념일에만 나이가 바뀝니다. 능력치·구종·이전 기록을 유지하며 자동 입단이나 성장 보상을 지급하지 않습니다.") }
        .managementAlert("오프시즌 진행을 완료하지 못했습니다", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }), kind: .failure) {
            Button("확인") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}


struct CareerPathHomePanel: View {
    let player: CareerPlayer
    let calendar: CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var history: CareerPathHistory?
    @State private var failure: String?
    @State private var expanded = false
    @State private var guide:ContractPreparationGuide?
    var body: some View {
        GamePanel(title: "진로 · 소속 이력", onBoard: true) {
            if let failure {
                Text(failure).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("careerPathError")
                Button("다시 확인", action:load).buttonStyle(MatchPixelButtonStyle())
            } else if let history {
                Text((try? calendar.registration(for:player))?.label ?? history.current.stage.label).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("careerPathStage")
                Text((try? calendar.registration(for:player)).map {"현재 소속 · "+$0.name+" / 출신 · "+player.displaySchoolName} ?? (history.current.stage == .school ? "현재 소속 · \(SchoolCatalog.displayName(id: history.current.schoolID, fallback: history.current.schoolName ?? player.displaySchoolName))" : "현재 소속 · 무소속 / 출신 · \(player.displaySchoolName)"))
                    .font(.caption).accessibilityIdentifier("careerPathAffiliation")
                Text("관심·선발·제의와 실제 등록을 구분합니다. 수락한 소속과 제의 결정은 별도 이력으로 보관합니다.")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted)
                if let guide {ContractNextStep(title:guide.title,timing:guide.timing,action:guide.action,identifier:"careerEntryGuide")}
                Text("게임 진로 기준 · 실제 드래프트/입학 자격 인증이 아닙니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                HomeDetailButton(title:"신청 경로 · 소속 이력",expanded:$expanded,identifier:"careerPathDetails")
                if expanded {
                    let age = (try? calendar.age(of:player)) ?? player.startAge
                    ForEach(CareerRoute.routes(age:age)) { route in
                        VStack(alignment:.leading,spacing:6) {
                            Text(route.title).font(.subheadline.bold())
                            Text(route.status).font(.caption.bold()).foregroundStyle(GameTheme.gold)
                            Text(route.detail).font(.caption).foregroundStyle(GameTheme.boardMuted)
                        }.padding(.vertical,4).accessibilityElement(children:.combine).accessibilityIdentifier("careerRoute-"+route.id)
                    }
                    Text("표시된 경로는 기본 나이 조건입니다. 등록 중인 소속/보유 권리와 실제 제의 상태를 함께 확인하세요.")
                        .font(.caption).foregroundStyle(GameTheme.boardMuted)
                    ForEach(Array(history.entries.enumerated()),id:\.offset) { _, entry in
                        Text("\(entry.since) · \(entry.stage.label)\(entry.schoolName.map { " · " + SchoolCatalog.displayName(id: entry.schoolID, fallback: $0) } ?? "")")
                            .font(.caption.monospaced()).accessibilityIdentifier("careerAffiliationHistory")
                    }
                    if let journal=try? ContractRegistrationStore.journal(player:player,calendar:calendar,in:context) {
                        ForEach(journal.retryReleases.filter { $0.date <= player.gameDate },id:\.membershipOfferID) {release in
                            Text(release.date+" · 방출 확정 / 보유권리 해제 · 무소속").font(.caption).accessibilityIdentifier("careerReleaseHistory")
                        }
                        ForEach(journal.collegeTransitions ?? [],id:\.offerID) {item in
                            Text(item.acceptedDate+" · 대학 재학생 프로 계약 수락 / "+item.source.effectiveDate+" 소속 전환 · 대학 학적 원본 보존").font(.caption).accessibilityIdentifier("collegeProHistory")
                        }
                        ForEach(journal.overseasCareer?.transitions ?? [],id:\.offerID) {item in
                            Text(item.acceptedDate+" · 해외 계약 수락 / "+item.destination.since+" · "+item.destination.name+" · "+item.destination.label).font(.caption).accessibilityIdentifier("overseasAffiliationHistory")
                        }
                        ForEach(journal.overseasCareer?.promotions ?? []) {item in
                            Text(item.date+" · "+(item.toLevel == "domestic-first-team" ? "국내1군":"미국 조직 메이저")+" 승격 확정 / "+item.effective+" 발효").font(.caption).accessibilityIdentifier("careerPromotionHistory")
                        }
                        ForEach(journal.memberships,id:\.offerID) {member in
                            Text(member.since+" · "+member.label+" · "+member.name).font(.caption).accessibilityIdentifier("careerRegisteredHistory")
                            Text(member.route == .rookie ? "경제 기간 종료 "+member.economicEnd+" · 보유 권리 자동 해제 없음":"학적 종료 "+(member.enrollmentEnd ?? "—"))
                                .font(.caption).foregroundStyle(GameTheme.boardMuted)
                        }
                    }
                    if history.source == "legacy-v1" {
                        Text("기존 저장은 최초 등록 시점부터 이력을 보관합니다. 이전 졸업·프로 경력은 추정하지 않습니다.")
                            .font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }
                }
            }
        }.task(id:calendar.revision) { load() }
    }
    private func load() {
        do {
            let owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
            guard let row = try CareerPathStore.record(player:player,calendar:calendar,in:context) else { throw CareerPathError.invalid }
            history = try row.snapshot(player:player,calendar:calendar)
            let today=try GameDate(player.gameDate),origin=try GameDate(calendar.originDate)
            guide=ContractPreparationGuide.entry(age:try calendar.age(of:player),
                adultDate:origin.anniversary(in:origin.year+max(0,20-player.startAge)),member:try owner.current(on:today),
                hasProfessionalHistory:owner.membershipHistory().contains {$0.route == .rookie},
                pending:owner.membershipHistory().contains {$0.since > player.gameDate} || owner.overseasCareer?.hasPending(on:player.gameDate) == true)
            failure = nil
        } catch { history = nil; guide=nil; failure = error.localizedDescription }
    }
}


struct ContractEvaluationHomePanel: View {
    let player: CareerPlayer
    let calendar: CareerCalendarState
    @Environment(\.modelContext) private var context
    @Query private var evaluations: [CareerContractEvaluation]
    @State private var details = false
    @State private var selectedKey: String?
    @State private var failure: String?
    private var own: [CareerContractEvaluation] { evaluations.filter {$0.playerID == player.id}.sorted {$0.key > $1.key} }
    var body: some View {
        GamePanel(title:"계약 평가 · 연간 창",onBoard:true) {
            ContractWindowCalendar().accessibilityIdentifier("contractWindows")
            if let failure {
                Text(failure).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("contractEvaluationError")
                Button("다시 확인") {self.failure = nil}.buttonStyle(MatchPixelButtonStyle())
            }
            if let row = own.first(where: {!$0.acknowledged}) ?? own.first(where: {$0.key == selectedKey}) ?? own.first {
                if let value = try? row.snapshot(player:player,calendar:calendar) {
                    Text(value.window.label).font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                    ContractNextStep(title:row.acknowledged ? "평가 확인 완료 · 같은 창 재평가 없음":"날짜 진행 정지 · 고정 평가 확인 필요",
                        timing:value.evaluatedDate+" 자료 고정",action:row.acknowledged ? "원본 자료와 제의 조건을 보관합니다. 이후 훈련은 다음 유효 평가에 반영됩니다.":"아래 결과를 읽고 ‘평가 자료 확인 · 계속’을 누르세요. 확인은 재심사나 제의 수락이 아닙니다.",identifier:"contractEvaluationNextStep")
                    Text("\(value.evaluatedDate) 평가 자료 고정 · \(row.acknowledged ? "확인 완료":"확인 필요")")
                        .font(.caption).accessibilityIdentifier("contractEvaluationStatus")
                    Text(value.routes.joined(separator:" / ")).font(.caption).accessibilityIdentifier("contractEvaluationRoutes")
                    if !row.acknowledged {
                        Text("같은 창에서는 성장하거나 재실행해도 다시 평가하지 않습니다. 자료를 확인하면 날짜 진행을 계속할 수 있습니다.")
                            .font(.caption).foregroundStyle(GameTheme.boardMuted)
                        Button("평가 자료 확인 · 계속") {
                            do {try ContractEvaluationStore.acknowledge(player:player,calendar:calendar,key:row.key,date:player.gameDate,revision:calendar.revision,in:context);failure = nil}
                            catch {failure = error.localizedDescription}
                        }.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("acknowledgeContractEvaluation")
                    }

                    if let renewal=value.renewal {
                        DomesticRenewalSummary(player:player,calendar:calendar,value:renewal,evaluatedDate:value.evaluatedDate)
                    } else if let college=value.college {
                        Text("대학 재학생 · 프로 진출 심사").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("collegeProReview")
                        Text("전환 예정일 · "+college.effectiveDate+" / 성인 성적 보정 P=0").font(.caption)
                        ForEach(college.results.filter {$0.selected || !$0.reasons.isEmpty}.prefix(4)) {row in
                            VStack(alignment:.leading,spacing:8) {
                                Text(row.name+" · "+DomesticContractOffer.roleName(row.role)+" · "+(row.selected ? "프로 진출 제의 대상":row.status)).font(.subheadline.bold())
                                if !row.selected {ContractReasonGroups(reasons:row.reasons,identifier:"collegeSelectionReasons-"+row.id)}
                            }
                        }
                    } else if let retry=value.retry {
                        Text("무소속 국내 육성팀 재입단 · 성인 경쟁 심사").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("retryReviewStatus")
                        if let certificate=retry.certificate {
                            Text("인증 평가전 · \(certificate.date) · \(String(format:"%.1f",certificate.score))점 · \(certificate.passed ? "기준 충족":"기준 미달")")
                                .font(.caption).accessibilityIdentifier("retryCertificate")
                        }
                        ForEach(retry.results.filter {$0.selected || !$0.reasons.isEmpty}.prefix(4)) {row in
                            VStack(alignment:.leading,spacing:8) {
                                Text(row.name+" · "+DomesticContractOffer.roleName(row.role)+" · "+(row.selected ? "재입단 제의 대상":row.status)).font(.subheadline.bold())
                                if !row.selected {ContractReasonGroups(reasons:row.reasons,identifier:"retrySelectionReasons-"+row.id)}
                            }
                        }
                    } else if let selection=value.selection {
                        DomesticSelectionHomeSummary(value:selection)
                    } else {
                        Text("이 원장에는 선발 자료가 기록되지 않았습니다. 기존 자료를 유지하고 다음 허용 창에서 심사합니다.")
                            .font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("contractSelectionLegacy")
                    }
                    if value.renewal == nil {DomesticOfferHomePanel(player:player,calendar:calendar,evaluation:row)}
                    HomeDetailButton(title:"고정 자료 · 평가 이력",expanded:$details,identifier:"contractEvaluationDetails")
                    if details {
                        ForEach(value.observation.grades) { grade in
                            Text("\(grade.label) H \(grade.score.map {String(format:"%.1f",$0)} ?? "—")")
                                .font(.caption.monospaced()).accessibilityIdentifier("contractEvaluationGrade-"+grade.id)
                        }
                        Text(value.renewal != nil ? "재계약 심사와 제의는 이 평가일에 고정됩니다. 상세에서 수락하면 저장된 경제 기간을 적용합니다.":value.selection == nil && value.college == nil && value.retry == nil ? "선발 심사 자료 미기록 · 과거 원장은 다시 평가하지 않습니다.":"성적·모집 자리·예산·후보 순서는 평가일에 고정됩니다. 실제 입단 제의는 보관함에서 확인합니다.")
                            .font(.caption).foregroundStyle(GameTheme.boardMuted)
                        Text("당시 평가에 기록된 후속 항목 · 현재 제의는 보관함 확인").font(.caption).foregroundStyle(GameTheme.boardMuted)
                        ForEach(value.pending,id:\.self) {Text($0).font(.caption).foregroundStyle(GameTheme.boardMuted)}
                        ForEach(own) { record in
                            Button((record.key.components(separatedBy:":").last ?? "") + " · 고정 자료 보기") {selectedKey = record.key}.font(.caption.monospaced()).buttonStyle(MatchPixelButtonStyle())
                        }
                    }
                } else {Text(ContractEvaluationError.invalid.localizedDescription).font(.caption).foregroundStyle(GameTheme.gold)}
            } else {
                Text(((try? calendar.age(of:player)) ?? 16) < 20 ? "20세 전에는 정식 평가 자료를 만들지 않습니다.":"해당 경로의 평가 창에서 자료를 한 번 고정합니다.")
                    .font(.caption).accessibilityIdentifier("contractEvaluationWaiting")
            }
            if let date = try? GameDate(player.gameDate), ContractEvaluationWindow.containing(date)?.month == 11,
               (try? calendar.registration(for:player)) == nil {
                Text("11월은 프로 외부/갱신 창입니다. 현재 고교·진로 준비·무소속 선수는 대상이 아닙니다. 국내 육성팀 재계약과 자격을 충족한 대학 재학생 프로 진출을 평가합니다.")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("contractNovemberIneligible")
            }
        }
    }
}

struct DomesticSelectionHomeSummary: View {
    let value: DomesticSelection
    @State private var details=false
    private func best(_ route:DomesticSelectionRoute) -> DomesticSelectionResult? {
        value.results.filter {$0.route == route}.sorted {
            if $0.selected != $1.selected {return $0.selected}
            if $0.reasons.count != $1.reasons.count {return $0.reasons.count < $1.reasons.count}
            return ($0.f ?? -1000) == ($1.f ?? -1000) ? $0.id < $1.id:($0.f ?? -1000) > ($1.f ?? -1000)
        }.first
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("선발 심사 결과").font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
            Text(value.sample.map {"\($0.kind) · \($0.endDate) 종료 · P \(String(format:"%+.1f",$0.comparison.correction))"} ?? "유효 성적 표본 없음 · 심사 보류")
                .font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("contractSelectionSample")
            ForEach(DomesticSelectionRoute.allCases,id:\.rawValue) {route in
                if let row=best(route) {
                    VStack(alignment:.leading,spacing:8) {
                        Text("\(route.label) · \(row.status)").font(.subheadline.bold())
                            .foregroundStyle(row.selected ? GameTheme.gold:GameTheme.boardInk).accessibilityIdentifier("contractSelection-"+route.rawValue)
                        Text(row.name+" · "+(valueRole(row.role))).font(.caption)
                        Text("H \(row.h.map {String(format:"%.1f",$0)} ?? "—") / C \(Int(row.c)) / P \(String(format:"%+.1f",row.p)) / F \(row.f.map {String(format:"%+.1f",$0)} ?? "—")")
                            .font(.caption.monospaced()).accessibilityIdentifier("contractSelectionFit-"+route.rawValue)
                        Text("자리 \(row.availableSeats) · 예산 \(row.availableBudget)/필요\(row.cost)지수 · 경쟁 \(row.competition)명")
                            .font(.caption).foregroundStyle(GameTheme.boardMuted)
                        if row.selected {
                            Text("\(route == .rookie ? "해당 창의 지명 협상 대상":"대학 입단 선택 대상") · 실제 제의 조건은 보관함에서 확인하세요.").font(.caption).foregroundStyle(GameTheme.gold)
                        } else {
                            ContractReasonGroups(reasons:row.reasons,identifier:"selectionReasons-"+route.rawValue)
                        }
                    }.padding(10).overlay(Rectangle().stroke(GameTheme.boardMuted.opacity(0.35),lineWidth:1))
                }
            }
            HomeDetailButton(title:"모집·예산·경쟁 심사표",expanded:$details,identifier:"contractSelectionDetails")
            if details {
                Text(value.rule == "domestic-selection-v1" ? "가상6구단 역순3라운드 · 가상6대학 역할별1자리 / 실제 구단 수요·입시 재현 아님" : "가상10구단 역순3라운드 · 가상6대학 역할별1자리 / 실제 구단 수요·입시 재현 아님")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted)
                Text(value.priorMarket).font(.caption)
                ForEach(value.results) {row in
                    VStack(alignment:.leading,spacing:6) {
                        Text(row.name+" · "+valueRole(row.role)+" · "+row.status).font(.caption.bold())
                        Text("F \(row.f.map {String(format:"%+.1f",$0)} ?? "—") · 자리\(row.availableSeats) · 예산\(row.availableBudget)/필요\(row.cost) · 경쟁\(row.competition)").font(.caption.monospaced())
                        Text(row.reasons.isEmpty ? "모든 입단 조건 충족 · 고정 후보 순서로 선발":row.reasons.joined(separator:" / ")).font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }.padding(.vertical,6)
                }
            }
        }
    }
    private func valueRole(_ id:String) -> String {
        switch id {case "slugger":"장타";case "onBase":"출루";case "field":"수비";default:"선발"}
    }
}

struct CareerContractStatusPanel: View {
    let player: CareerPlayer
    let calendar: CareerCalendarState
    var body: some View {
        let _=calendar.revision
        GamePanel(title:"계약 · 소속 · 보유권리",onBoard:true) {
            if let context=calendar.modelContext {
                switch Result(catching:{try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)}) {
                case .success(let owner):if let date=try? GameDate(player.gameDate) {ContractPendingRegistration(owner:owner,date:date)}
                case .failure(let error):Text(error.localizedDescription).font(.subheadline).accessibilityIdentifier("contractTimelineError")
                }
            }
            switch status {
            case .success(let value):
                if let value {
                    ContractStateLane(number:"01",title:"소속") {
                        Text("현재 소속 · "+value.membership.name).font(.title3.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("contractCurrentTeam")
                    }
                    ContractStateLane(number:"02",title:"경제 계약") {
                        Text(value.economicExpired && pendingOverseasRenewal != nil ? "기존 경제 기간 종료 · 갱신 발효 대기":value.economicLabel).font(.subheadline.bold()).accessibilityIdentifier("contractEconomicStatus")
                        Text((value.membership.economicStart ?? value.membership.since)+" ~ "+value.membership.economicEnd+" · \(value.membership.economicIndex)\(value.membership.route == .rookie ? " 연봉지수":" 지원지수")")
                            .font(.footnote.monospaced()).accessibilityIdentifier("contractEconomicPeriod")
                        if let pending=pendingRenewal {
                            Text("갱신 예정 · "+pending.terms.effectiveDate+" ~ "+pending.terms.economicEnd+" · 연봉지수 \(pending.terms.economicIndex)")
                                .font(.footnote).foregroundStyle(GameTheme.growth).accessibilityIdentifier("contractPendingRenewal")
                        }
                    }
                    ContractStateLane(number:"03",title:"보유권리") {
                        Text(value.rightsLabel).font(.subheadline.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("contractRightsStatus")
                    }
                    if value.membership.level == "domestic-development" {
                        Text("갱신 평가 창 · "+(value.nextReview ?? "—")+"부터 14일까지")
                            .font(.caption).accessibilityIdentifier("contractNextRenewal")
                        Text("11월 창 안에서는 최초 적격일의 평가·제의를 한 번 고정합니다. 경제 기간 종료나 제의 만료로 소속/권리가 자동 해제되지 않습니다.")
                            .font(.caption).foregroundStyle(GameTheme.boardMuted)
                    } else if value.membership.route == .rookie {
                        Text(value.membership.label+" · 조직 보유권리 유지 / 승격·이적은 별도 심사").font(.caption).foregroundStyle(GameTheme.boardMuted)
                    } else {
                        Text("학적 종료 · "+(value.membership.enrollmentEnd ?? "—")+" · 프로 지원:22~23세/재학2년 이상 · 11월")
                            .font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }
                } else {
                    Text("등록 경제 계약 없음 · 프로 구단 보유권리 없음").font(.caption).accessibilityIdentifier("contractNoRegistration")
                    Text("현재 학적/진로 소속은 소속 이력에서 확인하세요.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                }
            case .failure(let error):
                Text(error.localizedDescription).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("contractStatusError")
            }
        }
        CollegeProStatusPanel(player:player,calendar:calendar)
        OverseasEligibilityPanel(player:player,calendar:calendar)
        OverseasRenewalPanel(player:player,calendar:calendar)
        ProCareerProgressPanel(player:player,calendar:calendar)
        FAManagementPanel(player:player,calendar:calendar)
        OverseasReleasePanel(player:player,calendar:calendar)
        DomesticReleasePanel(player:player,calendar:calendar)
    }
    private var pendingOverseasRenewal:OverseasOffer? {
        guard let context=calendar.modelContext,let owner=try? ContractRegistrationStore.journal(player:player,calendar:calendar,in:context),
              let member=try? owner.current(on:GameDate(player.gameDate)),let state=owner.overseasCareer else {return nil}
        return (state.renewalReviews ?? []).last {review in
            guard review.source.offerID == member.offerID,let offer=review.offer,offer.effective > player.gameDate else {return false}
            return (state.renewalDecisions ?? []).contains {$0.offerID == offer.id && $0.kind == .accepted}
        }?.offer
    }
    private var pendingRenewal:DomesticRenewalAcceptance? {
        guard let context=calendar.modelContext,
              let journal=try? ContractRegistrationStore.journal(player:player,calendar:calendar,in:context) else {return nil}
        return journal.renewals?.last {$0.terms.effectiveDate > player.gameDate}
    }
    private var status: Result<CareerContractStatus?,Error> {
        Result {try calendar.registration(for:player).map {try CareerContractStatus($0,on:GameDate(player.gameDate))}}
    }
}

struct DomesticRenewalSummary: View {
    let player: CareerPlayer
    let calendar: CareerCalendarState
    let value: DomesticRenewalReview
    let evaluatedDate: String
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(value.membership.name+" · 재계약 평가").font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
            Text(value.offer == nil ? "재계약 제의 없음":"실제 재계약 제의 1건 발행")
                .font(.headline).accessibilityIdentifier("renewalReviewStatus")
            Text(DomesticContractOffer.roleName(value.roleID)+" · H \(value.h.map {String(format:"%.1f",$0)} ?? "—") / C \(String(format:"%.1f",value.c)) / P +0.0 / F \(value.f.map {String(format:"%+.1f",$0)} ?? "—")")
                .font(.caption.monospaced()).accessibilityIdentifier("renewalReviewFit")
            Text("육성 표본 \(value.sampleCount)\(player.role == .batter ? "타석":"타자 상대") · 모집 자리 1 · 경쟁 기준 \(Int(value.competitorH)) · 가용 예산 \(value.budget)지수")
                .font(.caption).foregroundStyle(GameTheme.boardMuted)
            ForEach(value.reasons,id:\.self) {Text($0).font(.caption).foregroundStyle(GameTheme.gold)}
            NavigationLink {DomesticRenewalDetail(player:player,calendar:calendar,value:value,evaluatedDate:evaluatedDate)} label: {
                Text(value.offer == nil ? "재계약 심사 근거 보기":"재계약 제의 상세 보기")
            }.buttonStyle(MatchPixelButtonStyle(primary:value.offer != nil)).accessibilityIdentifier("openRenewalOffer")
        }
    }
}
struct DomesticRenewalDetail: View {
    @Environment(\.modelContext) private var context
    @State private var error:String?
    @State private var command:(date:String,revision:Int,accept:Bool)?
    let player: CareerPlayer
    let calendar: CareerCalendarState
    let value: DomesticRenewalReview
    let evaluatedDate: String
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                GamePanel(title:"재계약 제의 · 고정 자료",onBoard:true) {
                    Text(value.membership.name).font(.title2.bold()).foregroundStyle(GameTheme.gold)
                    Text(player.name+" · "+DomesticContractOffer.roleName(value.roleID)+" · 국내 육성/출전 경쟁")
                        .font(.subheadline)
                    Text(evaluatedDate+" 평가 · 같은 창 재평가 없음").font(.caption).accessibilityIdentifier("renewalFrozenDate")
                    ClubParticipationFeedbackPanel(player:player,calendar:calendar,feedback:ClubParticipationFeedback.domestic(value,role:player.role),prefix:"domesticParticipation")
                    if let offer=value.offer {
                        ContractTermsTimeline(issued:offer.issuedDate,expires:offer.expiresDate,effective:offer.effectiveDate)
                        Text((try? GameDate(player.gameDate) > GameDate(offer.expiresDate)) == true ? "제의 만료 · 원본 이력 보관":"검토 가능한 재계약 제의")
                            .font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("renewalOfferValidity")
                        Text("예정 경제 기간 · "+offer.effectiveDate+" ~ "+offer.economicEnd).font(.caption.monospaced()).accessibilityIdentifier("renewalOfferPeriod")
                        Text("1개 달력연도 · 연봉지수 \(offer.economicIndex)").font(.title2.monospacedDigit().bold()).padding(14).frame(maxWidth:.infinity,alignment:.leading)
                            .background(GameTheme.navy,in:ManagementStepFrame()).overlay {ManagementStepFrame().strokeBorder(GameTheme.gold,lineWidth:2)}.accessibilityIdentifier("renewalOfferEconomics")
                        switch acceptance {
                        case .success(let accepted):
                            if let accepted {
                                Text(accepted.terms.effectiveDate > player.gameDate ? "수락 완료 · 갱신 예정":"수락 완료 · 경제 기간 적용")
                                    .font(.headline).foregroundStyle(GameTheme.growth).accessibilityIdentifier("renewalAccepted")
                                Text("수락일 · "+accepted.date+" / 소속과 보유권리 유지").font(.caption)
                            } else if rejected {
                                Text("재계약 거절 완료 · 소속/보유권리 유지").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("renewalRejected")
                            } else if player.gameDate <= offer.expiresDate {
                                Button("재계약 수락") {command=(player.gameDate,calendar.revision,true)}
                                    .buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("acceptRenewalOffer")
                                Button("재계약 거절") {command=(player.gameDate,calendar.revision,false)}
                                    .buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("rejectRenewalOffer")
                                Text("수락 후 시작일에 새 경제 조건이 적용됩니다. 날짜·피로·소속·보유권리는 유지됩니다.").font(.caption)
                            }
                        case .failure(let failure):Text(failure.localizedDescription).font(.caption).foregroundStyle(GameTheme.gold)
                        }
                        if let error {Text(error).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("renewalDecisionError")}
                    } else {
                        Text("제의 없음 · 소속과 보유권리는 유지됩니다.").font(.headline).foregroundStyle(GameTheme.gold)
                        ForEach(value.reasons,id:\.self) {Text($0).font(.caption)}
                    }
                }
                GamePanel(title:"심사 근거 · 역할/표본/예산",onBoard:true) {
                    Text("H \(value.h.map {String(format:"%.1f",$0)} ?? "—") · C \(String(format:"%.1f",value.c)) · F \(value.f.map {String(format:"%+.1f",$0)} ?? "—")")
                        .font(.subheadline.monospaced())
                    ManagementProgress(title:"기량 H",value:ManagementProgressValue(current:value.h,target:100),color:GameTheme.growth)
                    ManagementProgress(title:"구단 기준 C",value:ManagementProgressValue(current:value.c,target:100))
                    Text("현재 구단 갱신 자리 1 / 고정 NPC 경쟁 기량 \(Int(value.competitorH)) / 가용 예산 \(value.budget)지수")
                        .font(.caption)
                    if let totals=value.totals {
                        Text(player.role == .batter ? "\(totals.games)경기 · \(totals.line.plateAppearances)타석 · \(totals.line.hits)안타 · \(totals.line.homeRuns)홈런":"\(totals.games)경기 · \(totals.innings)이닝 · \(totals.line.pitchingStrikeouts)탈삼진 · \(totals.line.runsAllowed)실점")
                            .font(.caption).accessibilityIdentifier("renewalActualStats")
                    }
                    Text("성적 출처 · "+sampleLabel).font(.caption).accessibilityIdentifier("renewalSampleSource")
                    Text("성인 리그 비교 기준은 미검증이므로 P=0 중립입니다. 고교 성적/자동 팀 결과를 섞지 않으며 실제 육성 출전 표본이 부족하면 보류합니다.")
                        .font(.caption).foregroundStyle(GameTheme.boardMuted)
                    Text("제의 없음/만료만으로 방출 또는 FA를 확정하지 않습니다. 수락해도 소속·보유권리는 유지되며 방출은 별도 결정입니다.")
                        .font(.caption).foregroundStyle(GameTheme.gold)
                }
            }.padding(14).frame(maxWidth:540,alignment:.leading).frame(maxWidth:.infinity)
        }.background(GameTheme.navy).foregroundStyle(GameTheme.boardInk)
            .managementConfirmationDialog("재계약 결정을 확정할까요?",isPresented:Binding(get:{command != nil},set:{if !$0 {command=nil}}),titleVisibility:.visible, showsCancel: false) {
                Button(command?.accept == true ? "수락 확정":"거절 확정") {
                    guard let selected=command,let offer=value.offer else {return}
                    command=nil
                    do {
                        if selected.accept {try ContractRegistrationStore.acceptRenewal(player:player,calendar:calendar,offerID:offer.id,date:selected.date,revision:selected.revision,in:context)}
                        else {try ContractRegistrationStore.rejectRenewal(player:player,calendar:calendar,offerID:offer.id,date:selected.date,revision:selected.revision,in:context)}
                        error=nil
                    }
                    catch {self.error=error.localizedDescription}
                }.accessibilityIdentifier("confirmRenewalAcceptance")
                Button("취소", role: .cancel) {command=nil}
            }
            .navigationTitle("재계약 제의 상세").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(GameTheme.navy,for:.navigationBar).toolbarBackground(.visible,for:.navigationBar)
            .toolbarColorScheme(.dark,for:.navigationBar).tint(GameTheme.gold)
    }
    private var rejected:Bool {
        (try? ContractRegistrationStore.journal(player:player,calendar:calendar,in:context).renewalRejections?.contains {$0.offerID == value.offer?.id}) == true
    }
    private var acceptance:Result<DomesticRenewalAcceptance?,Error> {
        let _=calendar.revision
        return Result {try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context).renewals?.first {$0.terms.id == value.offer?.id}}
    }
    private var sampleLabel: String {
        guard let id=value.sampleID else {return "유효 육성 표본 없음"}
        let position=id.split(separator:"/").dropLast().last.map(String.init)
        let label=player.role == .pitcher ? "투수":position.flatMap {FieldPosition(rawValue:$0)?.label} ?? player.roleDetail
        let mode=ScoutingInputMode.allCases.first {id.hasSuffix("/"+$0.suffix)}?.label ?? "조작 분류 미기록"
        return "국내 육성 공식 경기 · "+label+" · "+mode
    }
}

struct DomesticReleasePanel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var command:(key:String,date:String,revision:Int)?
    @State private var error:String?
    var body:some View {
        let _=calendar.revision
        Group {
            switch Result(catching:{
                let journal=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
                return (journal,try ContractRegistrationStore.releaseCandidate(player:player,calendar:calendar,in:context),try journal.current(on:GameDate(player.gameDate)) == nil)
            }) {
            case .failure(let failure):Text(failure.localizedDescription).font(.caption).foregroundStyle(GameTheme.gold)
            case .success(let state):
                if let candidate=state.1 {
                    GamePanel(title:"보유권리 · 방출 통지",onBoard:true) {
                        ContractNextStep(title:candidate.eligible ? "방출 통지 확정 가능":"소속·보유권리 유지 · 방출 조건 대기",
                            timing:"경제 종료 · "+candidate.review.membership.economicEnd+" / 통지 기간 11월15일~다음3월31일",
                            action:"재계약 거절·계약 만료만으로 무소속이나 FA가 되지 않습니다. 아래 별도 확인으로 확정합니다.",identifier:"domesticReleaseNextStep")
                        Text("경제 기간 종료 + 11월 재계약 미체결 + 갱신 수락 없음").font(.subheadline)
                        Text("11월 15일~다음 해 3월 31일에 별도 방출 확정이 필요합니다. 거절·만료만으로 자동 FA가 되지 않습니다.").font(.caption)
                        if candidate.eligible {
                            Button("방출 통지 확인 · 권리 해제") {command=(candidate.key,player.gameDate,calendar.revision)}
                                .buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("confirmClubRelease")
                        } else {Text("아직 방출 확정 조건을 충족하지 않았습니다.").font(.caption).accessibilityIdentifier("releaseNotEligible")}
                    }
                } else if state.2,let released=state.0.activeRetryRelease(on: player.gameDate) {
                    GamePanel(title:"무소속 · 국내 육성팀 재도전",onBoard:true) {
                        Text("방출 확정 · "+released.date+" / 보유권리 해제").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("releasedUnsignedStatus")
                        ContractNextStep(title:"무소속 재입단 준비 · 신인 지명과 별도",
                            timing:"다음 확인 창 · "+((try? GameDate(player.gameDate)).flatMap {ContractEvaluationWindow.nextStart(after:$0,months:[4,7])}?.description ?? "날짜 확인 필요"),
                            action:"육성 표본이 부족하면 인증 평가전으로 표본 자격을 보완하세요. 통과가 제의를 보장하지 않습니다.",identifier:"reentryNextStep")
                        Text("육성 성적40타석/15이닝 또는 인증 평가전으로 심사합니다. 현재 능력·구단 자리/예산·고정 후보 경쟁을 함께 평가합니다.").font(.caption)
                        NavigationLink {CertificationView(player:player,calendar:calendar)} label: {Text("인증 평가전 · 시작/이어하기")}
                            .buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("openCertification")
                    }
                }
            }
            if let error {Text(error).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("releaseDecisionError")}
        }.managementConfirmationDialog("구단 방출 통지를 확정할까요?",isPresented:Binding(get:{command != nil},set:{if !$0 {command=nil}}),titleVisibility:.visible, showsCancel: false) {
            Button("방출 확정 · 무소속 전환",role:.destructive) {
                guard let selected=command else {return};command=nil
                do {try ContractRegistrationStore.release(player:player,calendar:calendar,evaluationKey:selected.key,date:selected.date,revision:selected.revision,in:context);error=nil}
                catch {self.error=error.localizedDescription}
            }.accessibilityIdentifier("commitClubRelease")
            Button("취소", role: .cancel) {command=nil}
        }
    }
}

struct CertificationView:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var row:CareerCertificationRecord?
    @State private var snapshot:CareerCertification?
    @State private var failure:String?
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                GamePanel(title:"무소속 인증 평가전",onBoard:true) {
                    CareerEvidenceTag(kind:.certification)
                    Text(player.name+" · 동일 환경 자동 평가").font(.title3.bold()).foregroundStyle(GameTheme.gold)
                    Text("시작 시 능력·구종 고정 / 표준 컨디션 / 특성 제외 / 야수 숙련60").font(.caption)
                    Text("타자4경기 · 12타석/출루율25% 이상 / 투수2경기 · 12타자/평가지수45 이상").font(.caption)
                    Text("공식 시즌·XP와 분리 · 완료 시 하루 행동/피로+8 한 번 · 다음4·7월 창당1회").font(.caption)
                    if let value=snapshot {
                        Text("제출 대상 · "+value.window.id+" 평가 창").font(.headline).accessibilityIdentifier("certificationWindow")
                        Text("\(value.games.count) / \(value.role == .batter ? 4:2)경기 완료").font(.subheadline.monospaced()).accessibilityIdentifier("certificationProgress")
                        ManagementProgress(title:"저장된 평가 경기",value:ManagementProgressValue(current:Double(value.games.count),target:value.role == .batter ? 4:2))
                        ForEach(Array(value.games.enumerated()),id:\.offset) {index,game in
                            Text(value.role == .batter ? "\(index+1)경기 · \(game.line.plateAppearances)타석 \(game.line.hits)안타 \(game.line.walks)볼넷":"\(index+1)경기 · \(game.line.pitchingOuts)아웃 \(game.line.pitchingStrikeouts)탈삼진 \(game.line.pitchingWalks)볼넷").font(.caption.monospaced())
                        }
                        if let assessment=value.assessment {
                            Text("평가 완료 · \(assessment.score,specifier:"%.1f")점 · \(assessment.passed ? "기준 충족":"기준 미달")").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("certificationResult")
                            Text("결과는 대상 창에서 자동 제출합니다. 이미 고정된 현재 창은 바꾸지 않습니다.").font(.caption)
                        } else {
                            Button("다음 평가 경기 자동 진행") {advance()}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("advanceCertification")
                        }
                    } else {
                        Button("참가 신청 · 저장된 평가전 확인") {start()}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("startCertification")
                    }
                    if let failure {Text(failure).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("certificationError")}
                }
                GamePanel(title:"심사 기준",onBoard:true) {
                    Text("타자 점수 = 출루(안타+볼넷)/타석 ×100").font(.caption)
                    Text("투수 지수 = 50+100×(탈삼진−볼넷−2×피홈런)/상대 타자, 0~100 제한").font(.caption)
                    Text("통과는 표본 자격을 보완합니다. 제의는 현재 역할 기량·구단 자리/예산·후보 경쟁 심사를 별도로 통과해야 합니다.").font(.caption)
                }
            }.padding(14)
        }.background(GameTheme.navy).foregroundStyle(GameTheme.boardInk).navigationTitle("인증 평가전").navigationBarTitleDisplayMode(.inline)
            .task {loadSaved()}
    }
    private func loadSaved() {
        do {
            let saved=try CertificationStore.resumable(player:player,calendar:calendar,in:context)
            row=saved;snapshot=try saved?.snapshot();failure=nil
        } catch {failure=error.localizedDescription}
    }
    private func start() {
        do {let row=try CertificationStore.start(player:player,calendar:calendar,in:context);self.row=row;snapshot=try row.snapshot();failure=nil}
        catch {failure=error.localizedDescription}
    }
    private func advance() {
        guard let row else {return}
        do {try CertificationStore.advance(player:player,calendar:calendar,row:row,revision:row.revision,in:context);snapshot=try row.snapshot();failure=nil}
        catch {failure=error.localizedDescription}
    }
}


struct CollegeProStatusPanel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    var body:some View {
        if let context=calendar.modelContext {
            let _=calendar.revision
            switch Result(catching:{try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)}) {
            case .success(let journal):
                if let item=journal.collegeTransitions?.last,
                   let destination=journal.memberships.first(where:{$0.offerID == item.offerID}) {
                    GamePanel(title:"대학 → 프로 진출",onBoard:true,contentSpacing:12) {
                        Text(item.source.effectiveDate > player.gameDate ? "프로 계약 수락 · 소속 전환 예정":"프로 소속 전환 완료").font(.headline).foregroundStyle(GameTheme.growth).accessibilityIdentifier("collegeProTransitionStatus")
                        Text(destination.name+" · "+item.source.effectiveDate+"부터").font(.subheadline)
                        Text("수락일 "+item.acceptedDate+" · 대학 입단/학적 원본을 보존합니다. 전환일부터 대학 출전은 종료되며 프로 소속/보유권리가 적용됩니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }
                } else if let member=try? journal.current(on:GameDate(player.gameDate)),member.route == .college {
                    GamePanel(title:"대학 재학생 · 프로 지원",onBoard:true,contentSpacing:12) {
                        let eligible=(try? CollegeProReview.eligible(member:member,age:calendar.age(of:player),on:GameDate(player.gameDate))) == true
                        Text(eligible ? "지원 자격 충족 · 11월 고정 심사":"지원 준비 · 22~23세 / 재학 2년 이상").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("collegeProEligibility")
                        ContractNextStep(title:eligible ? "나이·재학 기준 충족 · 선발은 별도":"아직 프로 지원 준비 단계",
                            timing:"재학 기준일 · "+((try? GameDate(member.since)).map {$0.anniversary(in:$0.year+2).description} ?? "확인 필요")+" / 11월1~14일 심사",
                            action:"22~23세·재학2년과 동일 환경 대학40타석/15이닝을 확인합니다. 제의 수락 전 대학 소속을 유지하며 자동 졸업 처리하지 않습니다.",identifier:"collegeProNextStep")
                        Text("게임의 진로 기준입니다. 실제 대학 학사·병역·드래프트 자격을 인증하지 않습니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                        Text("동일 환경 대학 공식 성적40타석/15이닝 · 역할 기량·수비 조건·구단 자리/예산/고정 경쟁을 함께 심사합니다.").font(.caption)
                        Text("11월1~14일 최초 적격일 평가 · 제의 수락 시 다음 해4월1일 전환. 거절/미선발은 대학 소속을 유지합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }
                }
            case .failure(let error):Text(error.localizedDescription).font(.caption).foregroundStyle(GameTheme.gold)
            }
        }
    }
}

struct OverseasEligibilityPanel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var failure:String?
    @State private var refreshed=0
    @State private var eligibility: Result<OverseasEligibilitySnapshot, Error>?
    @State private var details=false
    @State private var selectedRoute: OverseasRoute?
    @Environment(\.dynamicTypeSize) private var typeSize
    var body:some View {
        GamePanel(title:"해외 진출 · 자격과 경력",onBoard:true,contentSpacing:12) {
            switch eligibility {
            case nil:
                ProgressView("해외 진출 자격 확인 중")
            case .some(.success(let value)):
                Text("현재 자격 · "+value.evidence.date+" / 관찰과 정식 제의는 별도").font(.caption).foregroundStyle(GameTheme.boardMuted)
                Text(value.evidence.release == nil ? "최초/현재 소속 진출 자격 · 재취업 자격과 구분":"방출 근거 있음 · 재취업 자격·역할/표본을 별도 심사").font(.subheadline.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasEntryContext")
                let summaryLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) : AnyLayout(HStackLayout(spacing:12))
                summaryLayout {
                    if let member=value.evidence.current {
                        ClubBadge(name:member.name,size:40)
                        Text(member.name+" · "+member.label).font(.subheadline.bold()).fixedSize(horizontal:false,vertical:true)
                    } else {
                        Text("현재 프로 소속 없음").font(.subheadline.bold())
                    }
                    Text("게임 나이 \(value.evidence.age)세").font(.subheadline.monospacedDigit())
                    Text(value.evidence.gameProYears.map { "게임 인정 1군 \($0.count)년" } ?? "게임 인정 1군 경력 미확인")
                        .font(.subheadline).fixedSize(horizontal:false,vertical:true)
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
                    .background(GameTheme.navy,in:ManagementStepFrame())
                HStack {
                    Text("리그별 진출 경로").font(.headline).foregroundStyle(GameTheme.gold)
                    Spacer(minLength:8)
                    Text("구단 문장 예시").font(.caption).foregroundStyle(GameTheme.boardMuted)
                }
                let approvalReason = "현재 창의 게임 구단 해외 이적 승인 필요 · 권리는 유지"
                let approvalShared = !value.routes.isEmpty && value.routes.allSatisfy { $0.reasons.contains(approvalReason) }
                if approvalShared {
                    Text("공통 · 현재 창의 구단 해외 이적 승인이 필요합니다. 보유권리는 유지됩니다.")
                        .font(.subheadline.bold()).foregroundStyle(GameTheme.gold).fixedSize(horizontal:false,vertical:true)
                }
                VStack(alignment:.leading,spacing:0) {
                    ForEach(value.routes) {row in
                        let expanded = selectedRoute == row.route
                        let example = ClubIdentity.resolve(id:row.route == .npbFirstTeam ? "npb-0":"mlb-0")
                        Button {
                            selectedRoute = expanded ? nil : row.route
                        } label: {
                            HStack(alignment:.center,spacing:10) {
                                if let example { ClubBadge(name:example.name,size:36) }
                                VStack(alignment:.leading,spacing:4) {
                                    Text(row.route.label+" · "+row.status.label).font(.subheadline.bold()).accessibilityIdentifier("overseasEligibility-"+row.id)
                                    Text(row.reasons.first(where:{ !approvalShared || $0 != approvalReason }) ?? "상세 조건 확인")
                                        .font(.caption).fixedSize(horizontal:false,vertical:true)
                                }.frame(maxWidth:.infinity,alignment:.leading)
                                Image(systemName:expanded ? "chevron.up":"chevron.down").font(.caption.bold()).accessibilityHidden(true)
                            }.padding(12).frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityValue(expanded ? "펼침":"접힘")
                            .accessibilityIdentifier("overseasRouteToggle-"+row.id)
                        if expanded { routeDetail(row, value:value) }
                        if row.id != value.routes.last?.id {
                            Rectangle().fill(Color(hex:0x5C6A63).opacity(0.35)).frame(height:1).padding(.horizontal,12).accessibilityHidden(true)
                        }
                    }
                }.foregroundStyle(Color(hex:0x142E40)).background(ManagementTheme.Palette.paper,in:ManagementStepFrame())
                Text("경로별 상태는 정식 제의가 아닙니다. 모집·기량·표본과 등록 심사는 별도입니다.")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted).fixedSize(horizontal:false,vertical:true)
                Text("지금 준비할 일").font(.headline).foregroundStyle(GameTheme.gold)
                Text("01  이번 주기 해외 보고서 확인").font(.subheadline.bold()).fixedSize(horizontal:false,vertical:true)
                Text("경로별 관찰 근거와 실제 부족 조건을 확인하세요.").font(.caption).foregroundStyle(GameTheme.boardMuted).fixedSize(horizontal:false,vertical:true)
                if let member=value.evidence.current,["domestic-first-team","npb-first-team"].contains(member.level) {
                    Text("02  구단 이적 승인 요건 확인").font(.subheadline.bold()).fixedSize(horizontal:false,vertical:true)
                    Text("구단 이적 승인은 11월 1~14일 요청 · 같은 환경 1군 \(player.role == .batter ? "100타석":"25이닝")과 역할 기량 75를 심사합니다. 승인만으로 소속이나 권리가 해제되지 않습니다.")
                        .font(.caption).foregroundStyle(GameTheme.boardMuted).fixedSize(horizontal:false,vertical:true)
                    Text("아래 ‘1군 경력 · 해외 이적 승인’에서 현재 조건과 요청 결과를 확인하세요.")
                        .font(.caption).fixedSize(horizontal:false,vertical:true)
                }
                NavigationLink {OverseasScoutingReportView(player:player,calendar:calendar)} label: {Text("해외 성적 비교 · 성장 전망")}
                    .buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("openOverseasReport")
                if let report=try? OverseasReportStore.current(player:player,calendar:calendar,in:context),let market=report.market {
                    let interests=market.clubs.filter {$0.interest != nil}
                    Text(interests.isEmpty ? "최근 해외 보고서 · 관심 없음":"최근 해외 보고서 · 관심 역할 \(interests.count)건 / 정식 제의 별도")
                        .font(.caption).foregroundStyle(GameTheme.growth).accessibilityIdentifier("homeOverseasInterest")
                }
                if (try? OverseasContractStore.needsEvaluation(player:player,calendar:calendar,in:context)) == true {
                    Text("해외 평가 창 도착 · 해외 제의 화면에서 이번 창 심사를 확인한 뒤 날짜를 진행하세요.").font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasEvaluationDue")
                }
                NavigationLink {OverseasContractsView(player:player,calendar:calendar)} label: {Text("해외 실제 제의 · 상세/비교")}
                    .buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("openOverseasContracts")
                HomeDetailButton(title:"경력 근거 · 부족 조건",expanded:$details,identifier:"overseasEligibilityDetails")
                if details {
                    careerEvidence(value.evidence)
                    Text("리그별 부족 조건은 위의 해당 진출 경로를 펼쳐 확인할 수 있습니다.")
                        .font(.caption).foregroundStyle(GameTheme.boardMuted).fixedSize(horizontal:false,vertical:true)
                    Button("현재 자격 자료 기록") {
                        do {try OverseasEligibilityStore.capture(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context);failure=nil;refreshed += 1}
                        catch {failure=error.localizedDescription}
                    }.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("captureOverseasEligibility")
                    if let journal=try? ContractRegistrationStore.journal(player:player,calendar:calendar,in:context),let last=journal.overseasEligibility?.last {
                        Text("최근 고정 자료 · "+last.evidence.date+" / \(journal.overseasEligibility?.count ?? 0)건 보존").font(.caption).foregroundStyle(GameTheme.growth).accessibilityIdentifier("overseasEligibilitySaved")
                    }
                }
            case .some(.failure(let error)):Text(error.localizedDescription).font(.caption).foregroundStyle(GameTheme.gold)
            }
            if let failure {Text(failure).font(.caption).foregroundStyle(GameTheme.gold)}
        }
        .task(id: "\(player.id)/\(player.gameDate)/\(calendar.revision)/\(refreshed)") {
            eligibility = Result { try OverseasEligibilityStore.current(player: player, calendar: calendar, in: context) }
        }
    }
    private func careerEvidence(_ evidence:OverseasCareerEvidence) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text("확인된 기록").font(.headline)
            evidenceRow("게임 나이","\(evidence.age)세")
            evidenceRow("공식 개인 경기 근거","\(evidence.matches.count)건")
            evidenceRow("게임 인정 1군 완료 연도",evidence.gameProYears.map { "\($0.count)년" } ?? "자료 미확인")
            if let years=evidence.gameProYears,!years.isEmpty {
                Text(years.map { String($0) }.joined(separator:" · "))
                    .font(.caption.monospacedDigit()).fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            Text("MLB 인정 해외 경력 · 자료 미확인")
                .font(.subheadline.bold()).fixedSize(horizontal:false,vertical:true)
                .accessibilityIdentifier("overseasServiceEvidence")
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .foregroundStyle(ScoutDossierInk.ink)
            .background(ScoutDossierInk.paper,in:ManagementStepFrame())
    }

    private func evidenceRow(_ title:String,_ value:String) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) :
            AnyLayout(HStackLayout(alignment:.firstTextBaseline,spacing:8))
        return layout {
            Text(title).fixedSize(horizontal:false,vertical:true)
            if !typeSize.isAccessibilitySize { Spacer(minLength:8) }
            Text(value).monospacedDigit().bold().fixedSize(horizontal:false,vertical:true)
        }.font(.subheadline).accessibilityElement(children:.combine)
    }

    @ViewBuilder private func routeDetail(_ row:OverseasRouteEligibility,value:OverseasEligibilitySnapshot) -> some View {
        VStack(alignment:.leading,spacing:8) {
            ForEach(Array(row.reasons.enumerated()),id:\.offset) { _, reason in
                Text(reason).font(.subheadline).fixedSize(horizontal:false,vertical:true)
            }
            if row.route == .mlbFirstTeam,
               let member=value.evidence.current,["domestic-first-team","npb-first-team"].contains(member.level) {
                Text("게임 나이 \(value.evidence.age)세 / 기준 25세").font(.subheadline.monospacedDigit())
                if let years=value.evidence.gameProYears {
                    Text("게임 인정 1군 완료 연도 \(years.count)년 / 기준 6년").font(.subheadline.monospacedDigit())
                    HStack(spacing:5) {
                        ForEach(0..<6,id:\.self) { index in
                            Rectangle().fill(index < years.count ? GameTheme.growth:Color(hex:0x87958C).opacity(0.5))
                                .frame(width:20,height:8)
                        }
                    }.accessibilityLabel("인정 완료 연도 \(years.count)년, 기준 6년")
                } else {
                    Text("게임 인정 1군 완료 연도 · 미확인 / 기준 6년").font(.subheadline)
                }
            }
        }.padding(.horizontal,12).padding(.bottom,12).frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct OverseasScoutingReportView:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var report:OverseasScoutingReport?
    @State private var failure:String?
    @State private var working=false
    @State private var section: OverseasScoutSection = .summary
    @State private var clubSeasons = ScoutClubSeasonContext()
    var body:some View {
        VStack(spacing: 0) {
            if report != nil {
                ManagementSectionTabs(options: OverseasScoutSection.allCases, selection: $section, title: { $0.title },
                                      identifier: "overseasScoutSection", compactAccessibility: true)
                    .padding(16).background(GameTheme.board)
                    .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    if let report, section != .summary {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(player.name + " · " + player.role.label).managementFont(.label).bold()
                            Text(report.observation.observedDate + " 기준 · 28일 주기 \(report.period) 자료 고정")
                                .managementFont(.helper).accessibilityIdentifier("overseasReportDate")
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .background(GameTheme.boardPanel, in: ManagementStepFrame())
                    } else {
                        GamePanel(title:"해외 스카우트 · 고정 자료",onBoard:true,contentSpacing:12) {
                            Text(player.name+" · "+player.role.label).font(.title3.bold()).foregroundStyle(GameTheme.gold)
                            if let report {
                                Text(report.observation.observedDate+" 기준 · 28일 주기 \(report.period) 자료 고정").font(.caption).accessibilityIdentifier("overseasReportDate")
                                Text("현재 능력과 평가일의 자료는 다를 수 있습니다. 같은 주기에서는 재평가하지 않습니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                            } else {Text("현재 주기의 고정 보고서가 없습니다.").font(.caption)}
                            Button(working ? "자료 준비 중":"이번 주기 보고서 기록/확인") {capture()}
                                .buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(working).accessibilityIdentifier("captureOverseasReport")
                            if let failure {Text(failure).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasReportError")}
                        }
                    }
                    if let report {
                        if section == .summary {
                        NavigationLink {ObservationReviewView(player:player,calendar:calendar)} label: {Text("이전 보고서 비교 · 다음 행동")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("reportObservationReview")
                        NavigationLink { ScoutingFundsView(player: player, calendar: calendar) } label: { Text("내 자금 관리") }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("openOverseasScoutingFunds")
                        CareerProjectReportEvidence(playerID:player.id,period:report.period)
                        }
                        if section == .clubs { OverseasMarketPanel(report: report, seasons: clubSeasons) }
                        if section == .records {
                        GamePanel(title:"동일 환경 · 성적 비교",onBoard:true,contentSpacing:12) {
                            ForEach(report.comparisons) {row in
                                VStack(alignment:.leading,spacing:7) {
                                    Text(row.id.hasPrefix("college/") ? "대학 공식 표본":"국내 육성 공식 표본").font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                                    Text("\(row.totals.games)경기 · \(report.observation.role == .batter ? String(row.totals.line.plateAppearances)+"타석":row.totals.innings+"이닝") · "+(row.performance?.inputs?.mode.label ?? "환경 미확인")).font(.caption)
                                    Text("P "+String(format:"%+.2f",row.correction)+" · "+row.reason).font(.caption).accessibilityIdentifier("overseasComparison")
                                }
                            }
                            if report.comparisons.isEmpty {Text("현재 수준의 성적 표본 없음 · 과거 다른 수준 성적을 합치지 않습니다.").font(.caption)}
                            Text("NPC 기준은 게임 엔진의 표준 비교 자료이며 실제 선수 평균/실사용자 분포가 아닙니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                        }
                        }
                        if section == .growth { OverseasGrowthPanel(projections:report.projections,policy:report.growthPolicy,date:report.observation.observedDate) }
                    }
                }.padding(12).fixedSize(horizontal: false, vertical: true)
            }.id(section).accessibilityIdentifier("overseasScoutScroll")
                .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
        }
            .lineLimit(nil).lineSpacing(4).background(GameTheme.board).foregroundStyle(GameTheme.boardInk)
            .navigationTitle("해외 스카우트 보고서").navigationBarTitleDisplayMode(.inline)
            .task {load()}
            .task(id: "\(player.gameDate)/\(calendar.revision)/\(section)") {
                if section == .clubs { clubSeasons = ScoutClubSeasonContext.load(player: player, calendar: calendar, in: context) }
            }
    }
    private func number(_ value:Double?) -> String {value.map {String(format:"%.1f",$0)} ?? "자료 부족"}
    private func load() {do {report=try OverseasReportStore.current(player:player,calendar:calendar,in:context);failure=nil}catch{failure=error.localizedDescription}}
    private func capture() {
        working=true
        do {try OverseasReportStore.capture(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context);load()}
        catch {failure=error.localizedDescription}
        working=false
    }
}

struct OverseasMarketPanel:View {
    let report:OverseasScoutingReport
    var seasons = ScoutClubSeasonContext()
    @State private var expanded=false
    private var best:[OverseasClubEvaluation] {
        var picked=[String:OverseasClubEvaluation]()
        for row in report.market?.clubs ?? [] where row.interest != nil {
            let key=row.route.id+"/"+row.name
            if picked[key] == nil || (row.f ?? -1000) > (picked[key]?.f ?? -1000) {picked[key]=row}
        }
        return picked.values.sorted {a,b in a.f == b.f ? a.id<b.id:(a.f ?? -1000)>(b.f ?? -1000)}
    }
    var body:some View {
        let clubs = best
        GamePanel(title:"해외 모집 · 관심 구단",onBoard:true,contentSpacing:12) {
            if report.market == nil {Text("이전 보고서에는 해외 모집 자료가 없습니다. 다음 주기부터 기록합니다.").font(.caption)}
            else if clubs.isEmpty {
                Text("현재 해외 관심 구단 없음").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasInterestEmpty")
                Text("관찰 표본·기량·모집 조건을 보완하세요. 관심이나 제의를 채우려고 구단을 재추첨하지 않습니다.").font(.caption)
            } else {
                ForEach(expanded ? clubs : Array(clubs.prefix(2))) { row in
                    OverseasScoutInterestCard(row: row, report: report, seasons: seasons)
                }
                if clubs.count > 2 {
                    Button(expanded ? "관심 구단 접기" : "관심 구단 더보기 · 나머지 \(clubs.count - 2)곳") { expanded.toggle() }
                        .buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("overseasInterestDetails")
                }
            }
            Text("가상 구단의 고정 모집 자료입니다. 관심은 정식 계약 제의나 출전 보장이 아닙니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
        }
    }
}

struct OverseasContractsView:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    var selectedOfferID:String? = nil
    @Environment(\.modelContext) private var context
    @State private var failure:String?
    @State private var refreshed=0
    @State private var command:(offerID:String,offer:OverseasOffer,accept:Bool,date:String,revision:Int)?
    var body:some View {
        let _=calendar.revision;let _=refreshed
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                if selectedOfferID == nil {
                    GamePanel(title:"해외 계약 · 실제 제의",onBoard:true,contentSpacing:12) {
                        Text("가상 선수의 게임 내 국제계약 지원·심사입니다. 실제 리그 등록/법적 자격 인증이 아닙니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                        offerContent
                    }
                } else {
                    offerContent
                }
            }.padding(12)
        }.accessibilityIdentifier("overseasContractScroll")
            .background(GameTheme.board).foregroundStyle(GameTheme.boardInk)
            .navigationTitle(selectedOfferID == nil ? "해외 제의 · 상세/비교" : "해외 이적 계약서")
            .navigationBarTitleDisplayMode(.inline)
            .managementConfirmationDialog("계약 결정을 확정할까요?",isPresented:Binding(get:{command != nil},set:{if !$0 {command=nil}}),titleVisibility:.visible, showsCancel: false) {
                if let selected=command {Button(selected.accept ? "수락 확정":"거절 확정",role:selected.accept ? nil:.destructive) {
                    run {try OverseasContractStore.decide(player:player,calendar:calendar,offerID:selected.offerID,accept:selected.accept,date:selected.date,revision:selected.revision,in:context)};command=nil
                }.accessibilityIdentifier("confirmOverseasDecision")}
                Button("취소", role: .cancel) {command=nil}
            } message: {
                if let selected=command {
                    Text(decisionMessage(selected.offer, accept: selected.accept, date: selected.date))
                        .accessibilityIdentifier("overseasDecisionTarget")
                }
            }
    }

    @ViewBuilder private var offerContent: some View {
        if let failure {
            Text(failure).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasContractError")
        }
        switch Result(catching:{try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)}) {
        case .failure(let error):
            Text(error.localizedDescription).font(.caption)
        case .success(let owner):
            let value=owner.overseasCareer ?? OverseasCareerJournal()
            let reports = owner.overseasReports ?? []
            if let selectedOfferID {
                if let evaluation=value.evaluations.first(where:{$0.offers.contains(where:{$0.id == selectedOfferID})}),
                   let offer=evaluation.offers.first(where:{$0.id == selectedOfferID}) {
                    let marketVersion = reports.first { $0.id == evaluation.reportID }?.market?.version
                    selectedContract(offer, evaluation: evaluation, value: value,
                                     salaryStanding: offer.displayedSalaryStanding(archivedMarketVersion: marketVersion))
                } else {
                    Text("선택한 제의를 찾을 수 없습니다. 계약 시장으로 돌아가 현재 제의를 다시 확인하세요.")
                        .font(.subheadline).accessibilityIdentifier("overseasOfferMissing")
                }
            } else {
                offerList(value, reports: reports)
            }
            if let transition=value.transitions.last(where:{selectedOfferID == nil || $0.offerID == selectedOfferID}) {
                let destination=transition.destination
                Text("\(destination.since) · \(destination.name) / \(destination.label)")
                    .font(.subheadline).accessibilityIdentifier("overseasAffiliationTransition")
                Text(destination.since > player.gameDate
                     ? "발효일부터 새 구단 일정이 열립니다."
                     : "경기 탭에서 새 구단의 경기와 내 출전 차례를 확인하세요.").font(.caption)
            }
        }
    }

    @ViewBuilder private func offerList(_ value: OverseasCareerJournal, reports: [OverseasScoutingReport]) -> some View {
        if let registration=value.registrationDate {
            Text("지원자 등록 · "+registration).font(.caption).accessibilityIdentifier("overseasRegistered")
        } else {
            Button("게임 국제계약 지원자 등록") {run {try OverseasContractStore.register(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}
                .buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("registerOverseasApplicant")
        }
        if let window=try? ContractEvaluationWindow.containing(GameDate(player.gameDate)) {
            Text(window.label+" · 같은 창 심사1회").font(.subheadline).foregroundStyle(GameTheme.gold)
            if !value.evaluations.contains(where:{$0.window == window}) {
                Text("먼저 이번28일 보고서를 기록하세요. 등록/표본이 없으면 부족 사유도 이번 창의 결과로 고정합니다.").font(.caption)
                NavigationLink {OverseasScoutingReportView(player:player,calendar:calendar)} label: {Text("평가 자료 · 보고서 기록")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("openOfferScoutingReport")
                Button("이번 창 실제 선발 심사") {run {try OverseasContractStore.evaluate(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}
                    .buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("evaluateOverseasOffers")
            }
        } else {
            Text("다음4·7·11월1~14일에 실제 심사를 신청할 수 있습니다.").font(.caption)
        }
        ForEach(value.evaluations.reversed()) {evaluation in
            let marketVersion = reports.first { $0.id == evaluation.reportID }?.market?.version
            evaluationHeader(evaluation)
            if evaluation.offers.isEmpty {
                Text("제의 없음 · "+evaluation.reasons.joined(separator:" / ")).font(.caption).accessibilityIdentifier("overseasOffersEmpty")
                ContractNextStep(title:evaluation.mobility?.label ?? "해외 신규 선발 · 제의 없음",
                    timing:"다음 확인 창 · "+((try? GameDate(player.gameDate)).flatMap {ContractEvaluationWindow.nextStart(after:$0,months:[4,7,11])}?.description ?? "날짜 확인 필요"),
                    action:"현재 창의 평가를 보존합니다. 28일 보고서의 부족 조건·권리/경력을 준비하고 다음 창에서 자격을 확인하세요.",identifier:"overseasNoOfferNextStep")
            }
            ForEach(evaluation.offers) {offer in
                let startingDate = offerStartingDate(offer, value: value)
                GamePanel(title:offer.name,onBoard:true,contentSpacing:12) {
                    Text(offer.route.label+" · "+DomesticContractOffer.roleName(offer.roleID)).font(.headline).foregroundStyle(GameTheme.gold)
                    ContractTermsMetric(title:"연봉지수",value:String(offer.economicIndex),
                                        note:"\(offer.years)\(offer.startsOnAcceptance == true ? "시즌" : "년") · 출전·승격 보장 없음")
                    if let rank = offer.displayedSalaryStanding(archivedMarketVersion: marketVersion) {
                        ContractSalaryRankSummary(standing: rank, identifier: "overseasOffer", offerID: offer.id)
                    }
                    SigningBonusOfferAmount(amount: offer.signingBonusWon)
                    ContractTermsTimeline(issued:offer.issued,expires:offer.expires,effective:startingDate)
                    Text("경제 기간 종료 · "+ManagementDisplay.date(offer.economicEnd)).font(.footnote.monospacedDigit())
                    DisclosureGroup("고정 심사 수치 · 기량과 구단 기준") { offerEvidence(offer) }.tint(GameTheme.gold)
                    decisionControls(offer, value: value)
                }.accessibilityElement(children:.contain).accessibilityIdentifier("overseasOfferDetail-"+offer.id)
            }
        }
    }

    private func selectedContract(_ offer: OverseasOffer, evaluation: OverseasOfferEvaluation, value: OverseasCareerJournal,
                                  salaryStanding: LeagueSalaryStanding?) -> some View {
        let startingDate = offerStartingDate(offer, value: value)
        let status = value.marketEntries(on:player.gameDate).first(where:{$0.id == offer.id})?.status ?? "상태 확인 필요"
        let termUnit = offer.startsOnAcceptance == true ? "시즌" : "년"
        let statusText = offer.startsOnAcceptance == true && status == "검토 가능" ? "검토 가능 · 수락 즉시 발효" : status
        return VStack(alignment:.leading,spacing:16) {
            TransferContractDocument(terms:.init(clubID:offer.teamID,clubName:offer.name,league:offer.route.label,
                role:DomesticContractOffer.roleName(offer.roleID),period:"\(offer.years)\(termUnit) · \(startingDate) ~ \(offer.economicEnd)",
                economicLabel:"연봉지수",economicIndex:offer.economicIndex,signingBonusWon:offer.signingBonusWon,
                origin:(evaluation.source ?? evaluation.mobility?.source)?.name,
                dates:[.init(label:"발행",date:offer.issued),.init(label:"마감",date:offer.expires),.init(label:"소속 발효",date:startingDate)],
                status:statusText,salaryRank:salaryStanding.map(TransferContractDocument.SalaryRank.init)),identifier:"transferOffer")
            decisionControls(offer, value: value)
            DisclosureGroup("고정 심사 수치 · 기량과 구단 기준") {
                VStack(alignment:.leading,spacing:8) {
                    evaluationHeader(evaluation)
                    offerEvidence(offer)
                }
            }.tint(GameTheme.gold)
        }.accessibilityElement(children:.contain).accessibilityIdentifier("overseasOfferDetail-"+offer.id)
    }

    private func offerStartingDate(_ offer: OverseasOffer, value: OverseasCareerJournal) -> String {
        if offer.startsOnAcceptance == true {
            return value.transitions.first { $0.offerID == offer.id }?.destination.since ?? "수락한 날"
        }
        return offer.effective
    }

    @ViewBuilder private func evaluationHeader(_ evaluation: OverseasOfferEvaluation) -> some View {
        Text(evaluation.date+" 고정 · "+evaluation.window.label).font(.headline).foregroundStyle(GameTheme.gold)
        if let mobility=evaluation.mobility {
            Text("\(mobility.label) · \(mobility.source.name) / \(mobility.source.label)")
                .font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasMobilityBasis")
        }
    }

    private func offerEvidence(_ offer: OverseasOffer) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text(String(format:"H %.1f / C %.1f / P %+.1f / 전망 여유 %+.1f",offer.h,offer.c,offer.p,offer.margin)).font(.footnote.monospaced())
            ManagementProgress(title:"기량 H",value:ManagementProgressValue(current:offer.h,target:100),color:GameTheme.growth)
            ManagementProgress(title:"구단 기준 C",value:ManagementProgressValue(current:offer.c,target:100))
        }.padding(.top,12)
    }

    @ViewBuilder private func decisionControls(_ offer: OverseasOffer, value: OverseasCareerJournal) -> some View {
        if let decision=value.decisions.first(where:{$0.offerID == offer.id}) {
            let effective = offer.effective(onAcceptance: decision.date)
            Text(decision.kind == .accepted ? (effective > player.gameDate ? "수락 완료 · 해외 소속 전환 예약":"수락 완료 · 해외 소속 발효"):decision.kind == .rejected ? "거절 완료":"다른 제의 수락으로 종료")
                .font(.subheadline.bold()).foregroundStyle(GameTheme.growth).accessibilityIdentifier("overseasOfferDecision")
        } else if offer.expires >= player.gameDate {
            Button(offer.startsOnAcceptance == true ? "수락 · 새 구단 합류" : "수락 · 해외 전환 예약") {
                command=(offer.id,offer,true,player.gameDate,calendar.revision)
            }
                .buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("acceptOverseasOffer")
            Button("제의 거절") {command=(offer.id,offer,false,player.gameDate,calendar.revision)}
                .buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("rejectOverseasOffer")
        } else {
            Text("만료 · 같은 창 재발행 없음").font(.caption)
        }
    }

    private func decisionMessage(_ offer: OverseasOffer, accept: Bool, date: String) -> String {
        let role = DomesticContractOffer.roleName(offer.roleID)
        let effective = ManagementDisplay.date(offer.effective(onAcceptance: date), includeYear: true)
        let term = "\(offer.years)\(offer.startsOnAcceptance == true ? "시즌" : "년")"
        let bonus = offer.signingBonusWon.map { "\n확정 계약금 \(SigningBonusDisplay.won($0))" } ?? ""
        let action = accept
            ? (offer.startsOnAcceptance == true
                ? "수락 즉시 새 구단에 합류하고 다른 열린 제의를 닫습니다."
                : "수락하면 소속 전환을 예약하고 다른 열린 제의를 닫습니다.")
            : "이 제의를 거절합니다."
        return "\(offer.name) · \(role)\n발효 \(effective) · \(term)\(bonus)\n\n\(action)"
    }

    private func run(_ action:() throws -> Void) {do {try action();failure=nil;refreshed += 1}catch{failure=error.localizedDescription}}
}

struct ProCareerProgressPanel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var failure:String?
    @State private var refreshed=0
    var body:some View {
        let _=calendar.revision;let _=refreshed
        GamePanel(title:"1군 경력 · 해외 이적 승인",onBoard:true,contentSpacing:12) {
            if let owner=try? ContractRegistrationStore.journal(player:player,calendar:calendar,in:context),let member=try? owner.current(on:GameDate(player.gameDate)) {
                let state=owner.overseasCareer ?? OverseasCareerJournal()
                Text(member.name+" · "+member.label).font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                if member.level == "domestic-development" {
                    Text("11월 · 역할H65/동일 환경 육성40타석·15이닝 / 다음4월1일 승격 심사").font(.caption)
                    if let promotion=state.promotions?.last(where:{$0.sourceOfferID == member.offerID}) {
                        Text("1군 승격 확정 · "+promotion.effective).font(.subheadline).foregroundStyle(GameTheme.growth).accessibilityIdentifier("domesticPromotionPending")
                    } else {
                        Button("국내1군 승격 심사") {run {try OverseasContractStore.promoteDomestic(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("requestDomesticPromotion")
                    }
                }
                if member.level == "mlb-development" {
                    Text("11월 · 조직 내 메이저 역할 기량/같은 환경100타석·25이닝을 심사하며 새 국제계약을 만들지 않습니다.").font(.caption)
                    if let promotion=state.promotions?.last(where:{$0.sourceOfferID == member.offerID}) {
                        Text("메이저 배치 예정 · "+promotion.effective).font(.subheadline).foregroundStyle(GameTheme.growth).accessibilityIdentifier("americanPromotionPending")
                    } else {
                        Button("미국 조직 메이저 승격 심사") {run {try OverseasContractStore.promoteAmerican(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("requestAmericanPromotion")
                    }
                    Text("승격 발효부터1년 표준 연봉지수100 · 같은 조직/보유권리/원래 입단 이력 유지").font(.caption).foregroundStyle(GameTheme.boardMuted)
                }
                Text("현재 주기의 해외 보고서를 먼저 기록하세요. 승격·이적 승인은 실제 출전/계약 발효와 구분합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                Button("완료 연도의 경력 근거 확인") {run {try OverseasContractStore.collectService(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("collectProfessionalService")
                Text(state.service.map { "게임 인정 1군 경력 · \(Set($0.map(\.year)).count)년 · 공식 개인 경기 근거 확인" } ?? "게임 인정 1군 경력 · 미확인")
                    .font(.subheadline.bold()).accessibilityIdentifier("professionalServiceYears")
                Text("한 해1월1일~12월31일 같은1군등록과 실제100타석/25이닝이 모두 있는 연도만 기록합니다. 단축시즌 번호·육성/대학·나이만으로 추가하지 않으며 실제MLB의 경력 인증이 아닙니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                if let service=state.service, !service.isEmpty {
                    VStack(alignment:.leading,spacing:8) {
                        Text("인정된 시즌 · 게임 기준").font(.headline).foregroundStyle(GameTheme.gold)
                        ForEach(Array(service.sorted {$0.year > $1.year}.enumerated()),id:\.offset) { _, item in
                            HStack {
                                Text(String(item.year)+"년").monospacedDigit().bold()
                                Spacer()
                                Text(item.level == "domestic-first-team" ? "국내 1군" : "일본 1군")
                                Text("개인 경기 \(item.matchKeys.count)건").foregroundStyle(GameTheme.boardMuted)
                            }.font(.caption)
                        }
                        Text("연도별 타석·이닝은 여기에서 추정하지 않습니다. 시즌 성적 · 결산에서 공식 기록을 확인하세요.")
                            .font(.caption).foregroundStyle(GameTheme.boardMuted).fixedSize(horizontal:false,vertical:true)
                    }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(GameTheme.navy,in:ManagementStepFrame())
                } else if state.service != nil {
                    Text("확인된 인정 완료 연도가 없습니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                }
                if ["domestic-first-team","npb-first-team"].contains(member.level) {
                    Button("11월 구단 해외 이적 승인 요청") {run {try OverseasContractStore.requestConsent(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("requestInternationalConsent")
                    if let consent=state.consents?.last {
                        Text(consent.approved ? "게임 구단 이적 승인 · "+consent.expires+"까지":"이적 승인 보류 · "+consent.reasons.joined(separator:" / ")).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("internationalConsentStatus")
                    }
                    Text("요청 기간 · 11월 1~14일 / 게임 정책: 같은 환경 1군100타석/25이닝·역할H75를 검토합니다. 승인만으로 소속/권리가 해제되지 않으며 실제포스팅/FA의 법적 절차를 재현하지 않습니다.").font(.caption)
                }
            } else {Text("소속 등록 후 경력/승격 경로를 확인할 수 있습니다.").font(.caption)}
            if let failure {Text(failure).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("proCareerError")}
        }
    }
    private func run(_ action:() throws -> Void) {do {try action();failure=nil;refreshed += 1}catch{failure=error.localizedDescription}}
}


struct OverseasRenewalPanel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    var body:some View {
        if let owner=try? ContractRegistrationStore.journal(player:player,calendar:calendar,in:context),
           let member=try? owner.current(on:GameDate(player.gameDate)),OverseasRenewalReview.route(member) != nil {
            let pending=(owner.overseasCareer?.renewalReviews ?? []).last {review in
                guard review.source.offerID == member.offerID,let offer=review.offer,offer.effective > player.gameDate else {return false}
                return (owner.overseasCareer?.renewalDecisions ?? []).contains {$0.offerID == offer.id && $0.kind == .accepted}
            }?.offer
            GamePanel(title:"해외 잔류 · 재계약",onBoard:true,contentSpacing:12) {
                Text(member.name+" · "+member.label).font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                Text("등록 소속 · 입단 "+member.since+" / 구단 보유권리 유지").font(.caption)
                Text("경제 계약 · "+(member.economicStart ?? member.since)+" ~ "+member.economicEnd).font(.caption.monospaced())
                Text(member.economicEnd < player.gameDate ? "경제 기간 종료 · 소속/권리는 유지됩니다":"현재 연봉지수 \(member.economicIndex)").font(.subheadline).accessibilityIdentifier("overseasEconomicState")
                if let offer=pending {
                    Text("갱신 예정 · "+offer.effective+" ~ "+offer.economicEnd+" / 지수 \(offer.economicIndex)").font(.caption).foregroundStyle(GameTheme.growth).accessibilityIdentifier("overseasPendingRenewal")
                }
                Text("다음 심사 · "+((try? OverseasRenewalReview.nextReview(member,on:GameDate(player.gameDate),economicEnd:pending?.economicEnd)) ?? "확인 필요")+" ~ 14일 / 계약 마지막 해").font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("overseasNextRenewal")
                NavigationLink {OverseasRenewalView(player:player,calendar:calendar)} label: {Text("재계약 보고서 · 조건 확인")}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("openOverseasRenewal")
            }
        }
    }
}
struct OverseasRenewalView:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    var selectedOfferID:String? = nil
    @Environment(\.modelContext) private var context
    @State private var failure:String?
    @State private var refreshed=0
    @State private var command:(id:String,offer:OverseasOffer,accept:Bool,date:String,revision:Int)?
    var body:some View {
        let _=calendar.revision;let _=refreshed
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                if selectedOfferID == nil {
                    GamePanel(title:"구단 사무실 · 해외 재계약",onBoard:true,contentSpacing:12) {
                        Text("같은 구단 잔류 심사").font(.title3.bold()).foregroundStyle(GameTheme.gold)
                        Text("현재 역할·동일 환경 성적·구단 자리/경쟁·총액 예산을 고정합니다. 거절·만료로 자동 방출되거나 FA가 되지 않습니다. 미국 육성팀은 같은 창의 메이저 승격과 재계약을 중복 예약할 수 없습니다.").font(.subheadline).lineSpacing(5)
                        NavigationLink {OverseasScoutingReportView(player:player,calendar:calendar)} label: {Text("28일 평가 자료 · 보고서 기록")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("renewalOpenScoutingReport")
                    }
                }
                if let failure {Text(failure).font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasRenewalError")}
                switch Result(catching:{try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)}) {
                case .failure(let error):Text(error.localizedDescription)
                case .success(let owner):
                    let state=owner.overseasCareer ?? OverseasCareerJournal()
                    if selectedOfferID == nil {
                        if let member=try? owner.current(on:GameDate(player.gameDate)),OverseasRenewalReview.route(member) != nil {
                            if let window=try? ContractEvaluationWindow.containing(GameDate(player.gameDate)),window.month == 11,
                               (try? OverseasRenewalReview.eligible(member,on:GameDate(player.gameDate))) == true,
                               !(state.renewalReviews ?? []).contains(where:{$0.window == window}) {
                                Button("11월 재계약 심사 · 자료 고정") {run {try OverseasContractStore.evaluateRenewal(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("evaluateOverseasRenewal")
                            } else {Text("계약 마지막 해 11월에 심사합니다. 같은 창은 재평가하지 않습니다.").font(.caption)}
                        }
                    }
                    if let selectedOfferID,!(state.renewalReviews ?? []).contains(where:{$0.offer?.id == selectedOfferID}) {
                        Text("선택한 재계약 제의를 찾을 수 없습니다. 계약 시장으로 돌아가 현재 제의를 다시 확인하세요.")
                            .font(.subheadline).accessibilityIdentifier("overseasRenewalMissing")
                    }
                    ForEach((state.renewalReviews ?? []).reversed().filter {selectedOfferID == nil || $0.offer?.id == selectedOfferID}) {review in
                        GamePanel(title:review.source.name+" · "+review.date,onBoard:true,contentSpacing:12) {
                            if selectedOfferID == nil {renewalEvidence(review)}
                            if let offer=review.offer {
                                if selectedOfferID != nil {
                                    ClubFileHeader(name:offer.name,subtitle:offer.route.label+" · "+DomesticContractOffer.roleName(offer.roleID))
                                    if let status=state.marketEntries(on:player.gameDate).first(where:{$0.id == offer.id})?.status {
                                        Text(status).font(.subheadline.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasSelectedRenewalStatus")
                                    }
                                }
                                ContractTermsMetric(title:"잔류 제의 · 연봉지수",value:String(offer.economicIndex),note:"계약 기간 \(offer.years)년")
                                let marketVersion = owner.overseasReports?.first { $0.id == review.reportID }?.market?.version
                                if let rank = offer.displayedSalaryStanding(archivedMarketVersion: marketVersion) {
                                    ContractSalaryRankSummary(standing: rank, identifier: "overseasRenewal", offerID: offer.id)
                                }
                                ContractTermsTimeline(issued:offer.issued,expires:offer.expires,effective:offer.effective)
                                Text("경제 기간 종료 · "+ManagementDisplay.date(offer.economicEnd)).font(.footnote.monospacedDigit())
                                if selectedOfferID != nil {
                                    DisclosureGroup("고정 심사 · 출전 근거") {renewalEvidence(review)}.tint(GameTheme.gold)
                                }
                                if let decision=(state.renewalDecisions ?? []).first(where:{$0.offerID == offer.id}) {
                                    Text(decision.kind == .accepted ? "수락 완료 · "+(offer.effective > player.gameDate ? "갱신 발효 대기":"갱신 발효"):"거절 완료 · 소속/보유권리 유지").font(.subheadline.bold()).foregroundStyle(GameTheme.growth).accessibilityIdentifier("overseasRenewalDecision")
                                } else if state.renewalClosedByTransfer(offer,on:player.gameDate) {
                                    Text("다른 제의 수락 · 종료").font(.subheadline).accessibilityIdentifier("overseasRenewalClosed")
                                } else if offer.expires >= player.gameDate {
                                    Button("재계약 수락") {command=(offer.id,offer,true,player.gameDate,calendar.revision)}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("acceptOverseasRenewal")
                                    Button("재계약 거절") {command=(offer.id,offer,false,player.gameDate,calendar.revision)}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("rejectOverseasRenewal")
                                } else {Text("제의 만료 · 소속/보유권리 유지").font(.caption)}
                            } else {Text("제의 없음 · "+review.reasons.joined(separator:" / ")).font(.subheadline).lineSpacing(5).accessibilityIdentifier("overseasRenewalEmpty")}
                        }.accessibilityElement(children:.contain).accessibilityIdentifier(review.offer.map {"overseasRenewalDetail-"+$0.id} ?? "overseasRenewalReview-"+review.id)
                    }
                }
            }.padding(12)
        }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("해외 재계약").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(GameTheme.board,for:.navigationBar).toolbarBackground(.visible,for:.navigationBar)
            .toolbarColorScheme(.dark,for:.navigationBar).tint(GameTheme.gold)
            .managementConfirmationDialog("재계약 결정을 확정할까요?",isPresented:Binding(get:{command != nil},set:{if !$0 {command=nil}}),titleVisibility:.visible, showsCancel: false) {
                if let item=command {
                    Button(item.accept ? "수락 확정":"거절 확정",role:item.accept ? nil:.destructive) {run {try OverseasContractStore.decideRenewal(player:player,calendar:calendar,offerID:item.id,accept:item.accept,date:item.date,revision:item.revision,in:context)};command=nil}.accessibilityIdentifier("confirmOverseasRenewal")
                }
                Button("취소", role: .cancel) {command=nil}
            } message: {
                if let item=command {
                    Text(item.offer.name+" · "+DomesticContractOffer.roleName(item.offer.roleID)+"\n발효 "+ManagementDisplay.date(item.offer.effective)+" · \(item.offer.years)년\n\n수락하면 발효일부터 경제 조건만 갱신합니다. 입단 이력·소속·보유권리·기록은 유지하고 다른 열린 해외 제의를 닫습니다.")
                        .accessibilityIdentifier("overseasRenewalDecisionTarget")
                }
            }
    }
    @ViewBuilder private func renewalEvidence(_ review:OverseasRenewalReview) -> some View {
        Text(DomesticContractOffer.roleName(review.roleID)+" · 표본 \(review.sampleCount)"+(player.role == .batter ? "타석":"아웃")).font(.headline).foregroundStyle(GameTheme.gold)
        Text("H "+(review.h.map {String(format:"%.1f",$0)} ?? "—")+" / C "+(review.criterion.map {String(format:"%.1f",$0)} ?? "—")+String(format:" / P %+.1f",review.p)+" · 예산 "+(review.budget.map(String.init) ?? "미확인")).font(.caption.monospaced())
        ClubParticipationFeedbackPanel(player:player,calendar:calendar,feedback:ClubParticipationFeedback.overseas(review,role:player.role),prefix:"overseasParticipation")
    }
    private func run(_ action:() throws -> Void) {do {try action();failure=nil;refreshed += 1}catch{failure=error.localizedDescription}}
}

struct OverseasReleasePanel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var command:(id:String,date:String,revision:Int)?
    @State private var failure:String?
    var body:some View {
        let _=calendar.revision
        Group {
            switch Result(catching:{
                let owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
                let member=try owner.current(on:GameDate(player.gameDate))
                let review=try owner.overseasCareer?.releaseReview(owner:owner,on:GameDate(player.gameDate))
                return (owner,member,review)
            }) {
            case .failure(let error):Text(error.localizedDescription).font(.caption).foregroundStyle(GameTheme.gold)
            case .success(let state):
                if let member=state.1,OverseasRenewalReview.route(member) != nil {
                    GamePanel(title:"해외 구단 · 방출 통지",onBoard:true,contentSpacing:12) {
                        Text(member.name+" · 보유권리 유지").font(.headline).foregroundStyle(GameTheme.gold)
                        Text("계약 만료·재계약 거절만으로는 방출되지 않습니다.").font(.subheadline)
                        Text("11월 재계약 미체결 + 경제 기간 종료 + 갱신/이적/승격 예약 없음. 11월15일~다음4월1일 별도 통지를 확정합니다.").font(.caption).lineSpacing(5)
                        if state.2 != nil {
                            Button("구단 방출 통지 확인 · 권리 해제") {command=(member.offerID,player.gameDate,calendar.revision)}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("confirmOverseasRelease")
                        } else {ContractNextStep(title:"보유권리 유지 · 방출 확정 대기",timing:"경제 종료 · "+member.economicEnd+" / 통지 기간 11월15일~다음4월1일",action:"11월 재계약 결과와 수락된 갱신/이적/승격 예약을 확인하세요. 만료·거절은 권리 해제가 아닙니다.",identifier:"overseasReleasePending")}
                    }
                } else if state.1 == nil,let released=state.0.overseasCareer?.releases?.last,state.0.activeRetryRelease(on: player.gameDate)?.membershipOfferID == released.source.offerID {
                    GamePanel(title:"해외 방출 · 무소속 재도전",onBoard:true,contentSpacing:12) {
                        Text(released.source.name+" · "+released.date+" 권리 해제").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasReleasedUnsigned")
                        Text("원 입단·경제 계약·경기 이력 보존 / 정식 FA 자격 취득과 구분").font(.caption)
                        Text("국내 육성팀 재입단은 4·7월 심사입니다. 국내 표본이 부족하면 인증 평가전을 먼저 진행하세요. 해외 성적을 국내 육성 성적으로 바꾸지 않습니다.").font(.caption).lineSpacing(5)
                        Text("미국 조직 육성 재지원·해외 전력 재취업은 계약 시장의 자격별 심사 경로를 사용합니다. 정식 FA 자격·선언은 아래 별도 창구에서 확인하며, 방출에 따른 권리 해제와 구분합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }
                }
            }
            if let failure {Text(failure).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("overseasReleaseError")}
        }.managementConfirmationDialog("해외 구단 방출을 확정할까요?",isPresented:Binding(get:{command != nil},set:{if !$0 {command=nil}}),titleVisibility:.visible, showsCancel: false) {
            Button("방출 확정 · 보유권리 해제",role:.destructive) {
                guard let item=command else {return};command=nil
                do {try OverseasContractStore.release(player:player,calendar:calendar,membershipID:item.id,date:item.date,revision:item.revision,in:context);failure=nil} catch {failure=error.localizedDescription}
            }.accessibilityIdentifier("commitOverseasRelease")
            Button("취소", role: .cancel) {command=nil}
        } message: {Text("통지 확정일부터 현재 소속과 구단 보유권리를 해제합니다. 원 계약·과거 경기 기록은 보존하며 날짜·피로·능력은 변경하지 않습니다.")}
    }
}


struct FAManagementPanel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    var focused = false
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var failure:String?
    @State private var command:(date:String,revision:Int)?
    var body:some View {
        let _=calendar.revision
        if let owner=try? ContractRegistrationStore.journal(player:player,calendar:calendar,in:context),
           owner.membershipHistory().contains(where:{OverseasRenewalReview.route($0) != nil}) {
            let state=owner.overseasCareer ?? OverseasCareerJournal()
            let date = try? GameDate(player.gameDate)
            let member = date.flatMap { try? owner.current(on: $0) }
            VStack(alignment: .leading, spacing: ManagementTheme.Space.inline) {
                if focused, let member, let date, FADeclaration.eligibleLevels.contains(member.level) {
                    declarationPaper(member: member, state: state, date: date)
                } else {
                    officePanel(owner: owner, state: state, date: date, member: member)
                }
            }
            .managementConfirmationDialog(focused ? "내 FA 선언을 확정할까요?" : "정식 FA를 선언할까요?",
                isPresented: Binding(get: { command != nil }, set: { if !$0 { command = nil } }),
                titleVisibility: .visible, showsCancel: false,
                identifier: focused ? "overseasFADecisionDialog" : "managementDialog") {
                    Button("FA 선언 확정") {
                        guard let item = command else { return }
                        command = nil
                        run { try OverseasContractStore.declareFA(player: player, calendar: calendar,
                            date: item.date, revision: item.revision, in: context) }
                    }
                    .accessibilityIdentifier("confirmFADeclaration")
                    Button("취소", role: .cancel) { command = nil }
                } message: {
                    if focused, let member, let date, let effective = try? CollegeProReview.effective(after: date) {
                        Text("권리 해제일은 \(calendarDate(effective))이에요. 그 전까지 \(member.name) 소속을 유지해요.")
                    } else {
                        Text("자격과 계약 종료를 확인해 다음4월1일 권리 해제를 예약합니다. 방출 원장과 구분하며 원 계약·기록을 보존합니다.")
                    }
                }
        }
    }

    private func officePanel(owner: CareerContractJournal, state: OverseasCareerJournal,
                             date: GameDate?, member: CareerMembership?) -> some View {
        GamePanel(title:"FA 사무국 · 해외1군 경력",onBoard:true,contentSpacing:12) {
                Text("게임 FA · 단축 시즌 보정 MLB6 / NPB 해외9").font(.headline).foregroundStyle(GameTheme.gold)
                if let service=state.faService {
                    Text("MLB \(Set(service.filter {$0.level == "mlb-first-team"}.map(\.year)).count) / 6시즌 · NPB \(Set(service.filter {$0.level == "npb-first-team"}.map(\.year)).count) / 9시즌").font(.subheadline.monospaced()).accessibilityIdentifier("faServiceProgress")
                    ManagementProgress(title:"MLB 인정 시즌",value:ManagementProgressValue(current:Double(Set(service.filter {$0.level == "mlb-first-team"}.map(\.year)).count),target:6))
                    ManagementProgress(title:"NPB 해외 FA 인정 시즌",value:ManagementProgressValue(current:Double(Set(service.filter {$0.level == "npb-first-team"}.map(\.year)).count),target:9))
                    seasonEvidence(service)
                } else {Text("FA 경력 미확인 · 실제 저장 경기로 확인하세요.").font(.caption)}
                if let date, let member, FADeclaration.eligibleLevels.contains(member.level),!(state.faDeclarations ?? []).contains(where:{$0.source.offerID == member.offerID}) {
                    let guide=FAQualificationPresentation(member:member,service:state.faService,on:date)
                    ContractNextStep(title:guide.title,timing:guide.timing,action:guide.action,identifier:"faQualificationGuide")
                    Button("정식 FA 선언 · 조건 확인") {command=(player.gameDate,calendar.revision)}.buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(!guide.canDeclare).accessibilityIdentifier("declareFA")
                }
                collectServiceButton
                ForEach(state.faDeclarations ?? []) {fa in
                    Text(fa.source.name+" · FA 선언 "+fa.date+" / "+fa.effective+(fa.effective > player.gameDate ? " 권리 해제 예정":" 권리 해제 발효")).font(.subheadline).foregroundStyle(GameTheme.growth).accessibilityIdentifier("faDeclarationStatus")
                }
                if let mobility=try? state.mobility(owner:owner,on:GameDate(player.gameDate)) {
                    Text(mobility.label+" 전력 재취업 심사 · 기존 해외 제의 화면에서 신청").font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("faMobilityStatus")
                }
                Text("방출은 별도 권리 해제 사유이며 FA 경력을 채우지 않습니다. 전력 제의는 최근 동일 환경 표본·기량/역할·자리·예산 심사를 통과해야 합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                if let failure {Text(failure).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("faManagementError")}
        }
    }
    private func declarationPaper(member: CareerMembership, state: OverseasCareerJournal, date: GameDate) -> some View {
        let league = member.level == "mlb-first-team" ? "MLB" : "NPB"
        let declaration = state.faDeclarations?.first { $0.source.offerID == member.offerID }
        let service = state.faService?.filter { $0.level == member.level && $0.year <= date.year }
        let count = service.map { Set($0.map(\.year)).count }
        let required = FADeclaration.minimum(member.level)
        let progress = count.map { "\(league) \($0) / \(required)시즌" } ?? "경기 근거 확인 필요"
        let guide = FAQualificationPresentation(member: member, service: service, on: date)
        let deadline = ContractEvaluationWindow(year: date.year, month: 11).end
        let effective = declaration.flatMap { try? GameDate($0.effective) } ?? (try? CollegeProReview.effective(after: date))
        let promotionRole = state.promotions?.last { $0.sourceOfferID == member.offerID && $0.effective <= date.description }?.roleID
        let offerRole = state.evaluations.lazy.flatMap(\.offers).first { $0.id == member.offerID }?.roleID
        let role = (promotionRole ?? offerRole).map(DomesticContractOffer.roleName)
            ?? (player.role == .pitcher ? player.role.label : player.roleDetail)
        let header = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: ManagementTheme.Space.inline))
            : AnyLayout(HStackLayout(alignment: .center, spacing: ManagementTheme.Space.compact))
        let facts = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: ManagementTheme.Space.inline))
            : AnyLayout(HStackLayout(alignment: .top, spacing: ManagementTheme.Space.compact))

        return VStack(alignment: .leading, spacing: ManagementTheme.Space.compact) {
            header {
                ClubBadge(name: member.name, size: 52).background(GameTheme.navy, in: ManagementStepFrame())
                VStack(alignment: .leading, spacing: ManagementTheme.Space.micro) {
                    Text("내 \(league) FA 선언서").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    Text("\(player.name) · \(role)").font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("overseasFAPlayerIdentity")
                    Text(member.name).font(.footnote).foregroundStyle(ScoutDossierInk.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(ScoutDossierInk.rule).frame(height: 1).accessibilityHidden(true)
            facts {
                declarationFact("인정 시즌", value: progress, identifier: "faServiceProgress")
                declarationFact(declaration == nil ? "선언 시 권리 해제" : "권리 해제일",
                                value: effective.map(calendarDate) ?? "확인 필요", identifier: "overseasFAReleaseDate")
            }
            if let declaration {
                VStack(alignment: .leading, spacing: ManagementTheme.Space.micro) {
                    Text(declaration.effective > date.description ? "FA 선언 완료 · 권리 해제 예정" : "FA 권리 해제 완료")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(ScoutDossierInk.green)
                        .accessibilityIdentifier("faDeclarationStatus")
                    Text("선언일 " + ManagementDisplay.date(declaration.date, includeYear: true))
                        .font(.footnote.monospacedDigit()).foregroundStyle(ScoutDossierInk.muted)
                        .accessibilityValue(declaration.date)
                        .accessibilityIdentifier("overseasFASignedDate")
                }
            } else {
                VStack(alignment: .leading, spacing: ManagementTheme.Space.micro) {
                    Text("선언 마감 " + ManagementDisplay.date(deadline.description))
                        .font(.caption.monospacedDigit()).foregroundStyle(ScoutDossierInk.muted)
                    Text(guide.canDeclare ? "권리 해제일까지 현재 구단 소속을 유지해요." : "인정 시즌과 계약 종료일을 확인해 주세요.")
                        .font(.footnote)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("faQualificationGuide")
                Button("내 FA 선언하기") { command = (player.gameDate, calendar.revision) }
                    .buttonStyle(ManagementButtonStyle(compact: true))
                    .disabled(!guide.canDeclare)
                    .accessibilityIdentifier("declareFA")
            }
            if let service {
                seasonEvidence(service)
                    .disclosureGroupStyle(DeclarationEvidenceDisclosureStyle())
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("overseasFASeasonEvidence")
            } else {
                collectServiceButton
            }
            if let failure {
                Text(failure).font(.caption).accessibilityIdentifier("faManagementError")
            }
        }
        .padding(ManagementTheme.Space.screen)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(ScoutDossierInk.ink)
        .background(ScoutDossierInk.paper, in: ManagementStepFrame())
        .overlay {
            ManagementStepFrame().strokeBorder(ScoutDossierInk.rule, lineWidth: ManagementTheme.Control.border)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("overseasFADeclarationPaper")
    }

    private func declarationFact(_ label: String, value: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: ManagementTheme.Space.micro) {
            Text(label).font(.caption).foregroundStyle(ScoutDossierInk.muted)
            Text(value).font(.subheadline.monospacedDigit().weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var collectServiceButton: some View {
        Button("FA 경력 근거 확인") {
            run { try OverseasContractStore.collectFAService(player: player, calendar: calendar,
                date: player.gameDate, revision: calendar.revision, in: context) }
        }
        .buttonStyle(MatchPixelButtonStyle())
        .accessibilityIdentifier("collectFAService")
    }

    private func seasonEvidence(_ service: [FASeasonEvidence]) -> some View {
        DisclosureGroup("인정 시즌 근거") {
            VStack(alignment: .leading, spacing: ManagementTheme.Space.micro) {
                Text("1군 개막부터 마지막 경기까지 등록하고 공식 경기에서 100타석 또는 25이닝을 채운 시즌을 인정합니다.")
                ForEach(Array(service.enumerated()), id: \.offset) { _, row in
                    Text("\(row.year)년 · \(row.level == "mlb-first-team" ? "MLB" : "NPB") · 근거 \(row.matchKeys.count)경기")
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, ManagementTheme.Space.micro)
        }
        .font(.footnote)
    }

    private struct DeclarationEvidenceDisclosureStyle: DisclosureGroupStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    configuration.isExpanded.toggle()
                } label: {
                    HStack(spacing: ManagementTheme.Space.inline) {
                        configuration.label
                        Spacer(minLength: 0)
                        Image(systemName: configuration.isExpanded ? "chevron.up" : "chevron.down")
                            .font(.footnote.bold())
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(ScoutDossierInk.ink)
                    .frame(minHeight: ManagementTheme.Control.hit)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(configuration.isExpanded ? "펼침" : "접힘")
                .accessibilityIdentifier("overseasFASeasonEvidenceToggle")

                if configuration.isExpanded {
                    configuration.content
                }
            }
        }
    }

    private func calendarDate(_ date: GameDate) -> String {
        ManagementDisplay.date(date.description, includeYear: true)
    }

    private func run(_ action:() throws -> Void) {do {try action();failure=nil}catch{failure=error.localizedDescription}}
}


struct CareerObjectivesView:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var owner:CareerContractJournal?
    @State private var live:ScoutingObservation?
    @State private var eligibility:OverseasEligibilitySnapshot?
    @State private var failure:String?
    @State private var clubID=""
    @State private var season:AnnualLeague?
    @State private var seasonError:String?
    @State private var choosing=false
    private var latest:OverseasScoutingReport? {owner?.overseasReports?.max {$0.period < $1.period}}
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                if let owner,let target=owner.developmentTarget,let report=owner.overseasReports?.first(where:{$0.id == target.reportID}),let club=CareerTargetClub.catalog(report).first(where:{$0.id == target.clubID}),let live {
                    readiness(owner:owner,report:report,club:club,live:live)
                    CareerProjectPanel(player:player,calendar:calendar,owner:owner,refresh:{load()})
                } else {
                    GamePanel(title:"나의 다음 무대",onBoard:true,contentSpacing:12) {
                        Text("구단과 모집 역할을 정하면 준비할 훈련·공식 출전 과제를 확인할 수 있습니다.").font(.body)
                        Text(latest == nil ? "먼저 이번 28일 관찰 보고서를 기록하세요.":"목표 구단을 선택해 시작하세요.").font(.headline).foregroundStyle(GameTheme.gold)
                    }
                }
                GamePanel(title:"구단 탐색 · 관찰 자료",onBoard:true,contentSpacing:12) {
                    if latest != nil {
                        Button(choosing ? "목표 변경 닫기":"목표 구단 · 모집 역할 변경") {
                            if !choosing {clubID=owner?.developmentTarget?.clubID ?? ""}
                            choosing.toggle()
                        }.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("changeCareerTarget")
                    }
                    NavigationLink {ClubDirectoryView()} label: {Text("\(ClubIdentity.all.count)개 가상 구단 · 도감")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("openClubDirectory")
                    NavigationLink {OverseasScoutingReportView(player:player,calendar:calendar)} label: {Text("28일 관찰 보고서 기록/확인")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("objectivesReport")
                    NavigationLink {ContractMarketView(player:player,calendar:calendar)} label: {Text("실제 제의 · 계약 시장")}.buttonStyle(MatchPixelButtonStyle())
                    if let failure {Text(failure).font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("objectivesError")}
                }
            }.padding(12)
        }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("커리어 목표").navigationBarTitleDisplayMode(.inline).toolbarColorScheme(.dark,for:.navigationBar)
            .sheet(isPresented:$choosing) {
                if let latest {
                    NavigationStack {
                        ScrollView {
                            CareerTargetClubPicker(clubs:CareerTargetClub.catalog(latest),reportDate:latest.observation.observedDate,season:season,seasonError:seasonError,selectedID:$clubID).padding(16)
                        }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk)
                            .safeAreaInset(edge:.bottom) {
                                let selected=CareerTargetClub.catalog(latest).first {$0.id == clubID}
                                VStack(alignment:.leading,spacing:8) {
                                    Text(selected.map {$0.name+" · "+DomesticContractOffer.roleName($0.roleID)} ?? "구단과 모집 역할을 선택하세요")
                                        .font(.subheadline.bold()).accessibilityIdentifier("targetDraftSummary")
                                    if let failure {Text(failure).font(.subheadline).foregroundStyle(GameTheme.gold)}
                                    Button {
                                        run {try OverseasContractStore.selectTarget(player:player,calendar:calendar,reportID:latest.id,clubID:clubID,date:player.gameDate,revision:calendar.revision,in:context);choosing=false}
                                    } label: {
                                        Text("목표 확정 · 저장").fixedSize(horizontal:false,vertical:true).multilineTextAlignment(.center).padding(.vertical,4)
                                    }.buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(selected == nil).accessibilityIdentifier("saveCareerTarget")
                                }.padding(12).foregroundStyle(GameTheme.boardInk).background(GameTheme.navy)
                            }
                            .navigationTitle("목표 구단 선택").navigationBarTitleDisplayMode(.inline)
                            .toolbarColorScheme(.dark,for:.navigationBar)
                            .toolbar {ToolbarItem(placement:.cancellationAction) {
                                Button {choosing=false;failure=nil} label: {Image(systemName:"xmark").frame(minWidth:44,minHeight:44)}
                                    .accessibilityLabel("목표 변경 취소").accessibilityIdentifier("cancelCareerTargetSelection")
                            }}
                    }
                }
            }
            .task(id:calendar.revision) {load()}
    }
    @ViewBuilder private func readiness(owner:CareerContractJournal,report:OverseasScoutingReport,club:CareerTargetClub,live:ScoutingObservation) -> some View {
        let member=try? owner.current(on:GameDate(player.gameDate))
        let level=member?.level ?? (live.age <= 18 ? "highschool":"unsigned")
        let progress=CareerTargetReadiness.make(club:club,live:live,level:level)
        GamePanel(title:"목표 구단 · 나와의 거리",onBoard:true,contentSpacing:12) {
            ClubFileHeader(name:club.name,subtitle:DomesticContractOffer.roleName(club.roleID)+" · "+club.path)
            Text(club.demand).font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("careerTargetSummary")
            ClubRecruitmentSummary(clubs:[club])
            Text(seasonError ?? ClubSeasonDisplay.summary(name:club.name,league:season)).font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            ClubAbilityComparison(mine:progress.currentH,criterion:club.criterion,mineLabel:"현재 내 역할 기량")
            Text("기량 차이 · "+(progress.missingH.map {$0 > 0 ? String(format:"%.1f 보완",$0):"관찰 기준 충족"} ?? "기준 자료 부족"))
                .font(.subheadline.bold()).foregroundStyle(GameTheme.growth).accessibilityIdentifier("targetAbilityGap")
            ProgressView(value:Double(min(progress.sample,progress.requiredSample)),total:Double(progress.requiredSample)).tint(GameTheme.growth).accessibilityHidden(true)
            Text("공식 표본 \(progress.sample) / \(progress.requiredSample)"+(player.role == .batter ? "타석":"아웃")).font(.subheadline).accessibilityIdentifier("targetSample")
            Text("내 기량: 오늘 · 구단 기준: "+ManagementDisplay.date(report.observation.observedDate)).font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            DisclosureGroup("관찰 조건 · 자격과 평가 일정") {
                VStack(alignment:.leading,spacing:12) {
                    Text("역할 기량은 모집 역할에 맞춘 종합값입니다. 개별 능력치의 합격선이나 계약 확률이 아닙니다.")
                    Text("고정 보고서 적합도 F "+number(club.fit)+" · 표본은 같은 수준의 단일 환경 최대값이며 서로 다른 환경을 합산하지 않습니다.")
                    ForEach(club.blockers,id:\.self) {Text("관찰일 부족 조건 · "+$0)}
                    if let route=club.route,let gate=eligibility?.routes.first(where:{$0.route == route}) {
                        Text("현재 경로 자격 · "+gate.status.label).bold()
                        ForEach(gate.reasons,id:\.self) {Text($0)}
                    } else {Text("국내 진로 자격·모집 자리·예산·경쟁은 평가 창에서 별도 심사합니다.")}
                    if let today=try? GameDate(player.gameDate) {
                        if let current=ContractEvaluationWindow.containing(today) {Text("현재 평가 창 · "+current.label+" / 마감 "+current.end.description)}
                        let next=(owner.overseasCareer ?? OverseasCareerJournal()).nextMarketWindow(after:today,hasMembership:member != nil)
                        Text("다음 경로 심사 창 · "+next.start.description+" / D-\(today.days(to:next.start))").foregroundStyle(GameTheme.gold)
                    }
                }.font(.subheadline).padding(.top,10)
            }.tint(GameTheme.gold)
            NavigationLink {GoalSpecialActivitiesView(player:player,calendar:calendar)} label: {Text("부족 조건 보완 · 특별 훈련 / 평가전")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("targetSpecialActivities")
        }
    }
    private func number(_ value:Double?) -> String {value.map {String(format:"%.1f",$0)} ?? "자료 부족"}
    private func load() {
        do { season=try CareerSeasonStore.load(player:player,state:calendar,year:GameDate(player.gameDate).year,in:context).league;seasonError=nil }
        catch {season=nil;seasonError="리그 기록 확인 실패 · 목표 화면을 다시 열어 주세요"}
        do {owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context);live=try ScoutingObservationStore.currentObservation(player:player,calendar:calendar,in:context);eligibility=try OverseasEligibilityStore.current(player:player,calendar:calendar,in:context);failure=nil}catch{failure=error.localizedDescription}}
    private func run(_ action:() throws -> Void) {do {try action();load()}catch{failure=error.localizedDescription}}
}


struct CareerProjectPanel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    let owner:CareerContractJournal
    let refresh:() -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var failure:String?
    @State private var showTasks=false
    var body:some View {
        GamePanel(title:"PLAYER PROJECT · 28일 관찰 과제",onBoard:true,contentSpacing:16) {
            Text("선수가 선택한 성장 프로젝트").font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
            if let project=owner.developmentProjects?.last {
                projectDetails(project)
            } else {
                VStack(alignment:.leading,spacing:8) {
                    Text("목표 구단에 맞춰 준비하기").font(.title3.bold())
                    Text("모집 역할과 부족 조건에 맞는 훈련·공식 출전 과제를 확인하세요.").font(.subheadline)
                }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                    .background(GameTheme.board,in:ManagementStepFrame())
            }
            if owner.activeProject(on:player.gameDate) == nil {
                Button("목표 역할 · 28일 프로젝트 시작") {
                    do {try OverseasContractStore.startProject(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context);failure=nil;refresh()}catch{failure=error.localizedDescription}
                }.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("startCareerProject")
                Text("시작은 행동 소모 없음 · 현재 주기 보고서 필요 · 주기당 1개").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            }
            if let failure {Text(failure).font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("projectError")}
            Text("완료해도 계약 확정·적합도 가산·추가 성장 보상은 없습니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            DisclosureGroup("프로젝트 집계 기준") {
                VStack(alignment:.leading,spacing:8) {
                    Text("목표 구단의 모집 역할·부족 조건을 바탕으로 선수가 선택한 과제입니다. 구단이 보낸 요청이 아닙니다.")
                    Text("실제 훈련/경기는 기존 행동·피로 규칙을 따릅니다. 시작 당일 이미 완료한 기록은 제외합니다.")
                    Text("실제 능력과 공식 성적은 기존 선발 심사에 반영됩니다.")
                }.font(.subheadline).foregroundStyle(GameTheme.boardMuted).padding(.top,8)
            }.tint(GameTheme.gold)
        }.fixedSize(horizontal:false,vertical:true).id(owner.developmentProjects?.last?.id ?? "no-project")
    }
    @ViewBuilder private func projectDetails(_ project:CareerDevelopmentProject) -> some View {
        let report=owner.overseasReports?.first {$0.id == project.target.reportID}
        let club=report.flatMap {CareerTargetClub.catalog($0).first {$0.id == project.target.clubID}}
        VStack(alignment:.leading,spacing:10) {
            ClubFileHeader(name:club?.name ?? "목표 구단 원본 미확인",subtitle:club.map {DomesticContractOffer.roleName($0.roleID)+" · "+$0.path} ?? "저장된 과제")
            Text(project.training.label+" 집중 · "+project.role.label).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("projectSummary")
            let dates=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)):AnyLayout(HStackLayout(alignment:.top,spacing:16))
            dates {
                datePlate("시작",date:project.start)
                datePlate("마감",date:project.end)
            }
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(GameTheme.board,in:ManagementStepFrame())
            .overlay(ManagementStepFrame().strokeBorder(GameTheme.gold,lineWidth:2))
        switch Result(catching:{try CareerProjectStore.progress(project,player:player,on:player.gameDate,in:context)}) {
        case .failure(let error):Text(error.localizedDescription).font(.subheadline)
        case .success(let progress):
            let review=owner.developmentReviews?.last(where:{$0.projectID == project.id})
            Text(review?.progress.complete == true ? "보고서 확인 · 프로젝트 완료":player.gameDate > project.end ? "기간 종료 · 달성 기록 보존":progress.complete ? "목표 달성 · 다음 보고서 관찰 대기":"진행 중")
                .font(.headline).foregroundStyle(progress.complete ? GameTheme.growth:GameTheme.gold)
                .padding(.vertical,8).accessibilityIdentifier("projectStatus")
            let next=CareerProjectNextAction.make(project:project,progress:progress,on:player.gameDate,actionUsed:calendar.hasAction(on:player.gameDate))
            CareerManagementNote(title:"오늘 먼저 · "+next.title,detail:next.detail,identifier:"projectTodayRecommendation")
            projectNextAction(next,project:project)
            DisclosureGroup("이 과제가 필요한 이유") {
        if let assignment=project.assignment {
            VStack(alignment:.leading,spacing:8) {
                Text(assignment.focus).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("projectAssignmentFocus")
                Text(assignment.reason).font(.subheadline).accessibilityIdentifier("projectAssignmentReason")
                Text("시작 시 모집 · "+assignment.demand+" / 원 보고서 기준 고정").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                if !assignment.blockers.isEmpty {
                    DisclosureGroup("별도 심사 조건 \(assignment.blockers.count)개") {
                        ForEach(Array(assignment.blockers.enumerated()),id:\.offset) {_,reason in Text(reason).font(.subheadline).padding(.top,6)}
                    }.tint(GameTheme.gold)
                }
            }.fixedSize(horizontal:false,vertical:true)
        } else {Text("기존 저장 과제 · 훈련3회/우수2회 조건 유지").font(.subheadline).foregroundStyle(GameTheme.boardMuted)}
            }.tint(GameTheme.gold)
            HomeDetailButton(title:"전체 과제 · 조건과 훈련 경로",expanded:$showTasks,identifier:"projectAllTasks")
            if showTasks {
            taskRow("관련 능력 훈련",value:progress.trainingKeys.count,total:progress.task?.trainingGoal ?? 3,unit:"회")
            taskRow("평균75점 이상 훈련",value:progress.qualitySessions,total:progress.task?.qualityGoal ?? 2,unit:"회")
            if let task=progress.task,task.goal>0 {taskRow(task.metric.label,value:task.value,total:task.goal,unit:task.metric.unit)}
            if project.requiredSample > 0 {
                taskRow("시작 소속 수준 공식 출전",value:progress.sample,total:project.requiredSample,unit:project.role == .batter ? "타석":"아웃")
            } else {Text("비출전 일정 · 이번 프로젝트는 훈련 집중 관찰입니다. 공식 출전 과제는 부여하지 않습니다.").font(.subheadline).foregroundStyle(GameTheme.gold)}
            Text("실제 해당 훈련 성장 합계 +"+String(format:"%.1f",progress.growth)+" · 기존 성장 기록").font(.subheadline).foregroundStyle(GameTheme.growth)
            NavigationLink {CareerTrainingView(player:player,calendar:calendar,initialKind:project.training)} label: {Text(project.training.label+" 훈련 선택 / 이어하기")}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("projectTrainingAction")
            if project.assignment?.metric == .position {
                NavigationLink {PositionTrainingView(player:player,calendar:calendar,initialPosition:project.assignment?.position.flatMap(FieldPosition.init(rawValue:)))} label: {Text("시작 포지션 "+(project.assignment?.position ?? "")+" 숙련 훈련")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("projectPositionAction")
            }
            Text("훈련 종류: "+project.training.label+" / 경기 수준: "+project.level+". 연습 모드·인증 평가전·미완료 경기·다른 수준 경기는 제외합니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            }
            ForEach((owner.developmentReviews ?? []).filter {$0.projectID == project.id}) {review in
                Text("관찰 확정 "+review.date+" · 훈련 \(review.progress.trainingKeys.count)/\(review.progress.task?.trainingGoal ?? 3) · 우수 \(review.progress.qualitySessions)/\(review.progress.task?.qualityGoal ?? 2) · 표본 \(review.progress.sample)/\(project.requiredSample)").font(.subheadline).accessibilityIdentifier("projectFrozenReview")
            }
        }
    }
    @ViewBuilder private func projectNextAction(_ action:CareerProjectNextAction,project:CareerDevelopmentProject) -> some View {
        switch action {
        case .training:
            NavigationLink {CareerTrainingView(player:player,calendar:calendar,initialKind:project.training)} label: {Text(project.training.label+" · 준비/이어하기")}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("projectTodayAction")
        case .position:
            NavigationLink {PositionTrainingView(player:player,calendar:calendar,initialPosition:project.assignment?.position.flatMap(FieldPosition.init(rawValue:)))} label: {Text("포지션 훈련 준비")}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("projectTodayAction")
        case .officialGame,.nextDay:
            NavigationLink {ObservationScheduleView(player:player,calendar:calendar)} label: {Text("공식 경기 · 저장 진행 확인")}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("projectTodayAction")
        case .report:
            NavigationLink {OverseasScoutingReportView(player:player,calendar:calendar)} label: {Text("고정 관찰 보고서 확인")}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("projectTodayAction")
        }
    }
    private func datePlate(_ title:String,date:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            Text(ManagementDisplay.date(date)).font(.subheadline.monospacedDigit().bold())
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func taskRow(_ label:String,value:Int,total:Int,unit:String) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(label+" \(value) / \(total)"+unit).font(.headline).accessibilityIdentifier("projectTask")
            HStack(spacing:3) {
                ForEach(0..<12,id:\.self) {index in
                    Rectangle().fill(Double(index+1)<=12*min(1,Double(value)/Double(total)) ? (value>=total ? GameTheme.growth:GameTheme.gold):GameTheme.boardLine.opacity(0.35))
                }
            }.frame(height:10).accessibilityHidden(true)
            Text(value>=total ? "목표 충족":"남은 목표 \(total-value)"+unit).font(.subheadline.bold()).foregroundStyle(value>=total ? GameTheme.growth:GameTheme.boardMuted)
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(GameTheme.board,in:ManagementStepFrame())
            .overlay(ManagementStepFrame().strokeBorder(value>=total ? GameTheme.growth:GameTheme.boardLine,lineWidth:1))
    }
}


struct CareerObjectivesHomeLabel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var lastActivity:String?
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            CareerDeskRoute(icon: "NavPlayerV1", title: "커리어 목표 · 준비 현황", detail: "구단 → 모집 역할 → 내 다음 행동")
            switch Result(catching:{try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)}) {
            case .failure:Text("목표 자료 확인 필요").font(.caption)
            case .success(let owner):
                if let target=owner.developmentTarget,let report=owner.overseasReports?.first(where:{$0.id == target.reportID}),let club=CareerTargetClub.catalog(report).first(where:{$0.id == target.clubID}) {
                    HStack(spacing: 12) {
                        ClubBadge(name: club.name, size: 48)
                        Text(club.name+" · "+DomesticContractOffer.roleName(club.roleID)).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("homeCareerTarget")
                    }
                    Text(owner.activeProject(on:player.gameDate) == nil ? "관찰 과제 · 결과/새 프로젝트 확인":"28일 프로젝트 진행 중").font(.caption)
                } else {Text("목표 구단·역할을 선택하세요").font(.caption)}
            }
            if let lastActivity {Text(lastActivity).font(.caption).accessibilityIdentifier("homeProjectLastActivity")}
        }.frame(maxWidth:.infinity,alignment:.leading).task(id:calendar.revision) {loadLastActivity()}
    }
    private func loadLastActivity() {
        do {
            let owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
            guard let project=owner.activeProject(on:player.gameDate) else {lastActivity=nil;return}
            let id=player.id
            var values:[(String,Int,String)]=[]
            for row in try context.fetch(FetchDescriptor<CareerTrainingRecord>(predicate:#Predicate {$0.playerID == id && $0.completed})) {
                if let receipt=try row.snapshot().projectFeedback,receipt.project?.id == project.id {values.append((row.gameDate,0,"최근 훈련 · 관련 +\(receipt.trainingContribution)회 / 우수 +\(receipt.qualityContribution)회"))}
            }
            for row in try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate {$0.playerID == id && $0.completed})) {
                if let receipt=try row.snapshot().projectFeedback,receipt.project?.id == project.id {values.append((row.gameDate,1,"최근 경기 · 공식 표본 +\(receipt.sampleContribution) / 과제 +\(receipt.taskContribution)"))}
            }
            lastActivity=values.sorted {($0.0,$0.1)<($1.0,$1.1)}.last?.2
        } catch {lastActivity="최근 과제 기여 조회 실패 · 상세에서 다시 확인"}
    }
}

struct CareerProjectReportEvidence:View {
    let playerID:UUID
    let period:Int
    var showEmptyState=false
    var showsCurrentActions = true
    @Environment(\.modelContext) private var context
    @State private var reviews:[CareerProjectReview]=[]
    @State private var assignments:[String:CareerProjectAssignment]=[:]
    @State private var plans:[MatchPlanObservation]=[]
    @State private var special:[GoalSpecialReport]=[]
    @State private var failure:String?
    @State private var loaded=false
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            ClubSeasonReportEvidence(playerID:playerID,period:period,showsCurrentActions:showsCurrentActions)
            if !reviews.isEmpty {
                GamePanel(title:"선수 프로젝트 · 확정 관찰 근거",onBoard:true,contentSpacing:12) {
                    ForEach(reviews) {review in
                        Text(review.date+" 고정 · "+(review.progress.complete ? "과제 완료":"진척 관찰")).font(.headline).foregroundStyle(GameTheme.gold)
                        if let assignment=assignments[review.projectID] {Text(assignment.focus+" · "+assignment.reason).font(.subheadline).accessibilityIdentifier("reportAssignmentFocus")}
                        Text("관련 훈련 \(review.progress.trainingKeys.count)/\(review.progress.task?.trainingGoal ?? 3) · 우수 \(review.progress.qualitySessions)/\(review.progress.task?.qualityGoal ?? 2) · 공식 표본 \(review.progress.sample)/\(review.progress.requiredSample)").font(.caption).accessibilityIdentifier("reportProjectEvidence")
                        if let task=review.progress.task,task.goal>0 {Text(task.metric.label+" \(task.value)/\(task.goal)"+task.metric.unit).font(.caption).accessibilityIdentifier("reportAssignmentProgress")}
                    }
                    Text("같은 주기 최초 보고서의 관찰 결과입니다. 계약 보너스 없이 실제 훈련/공식 출전 근거만 보존합니다.").font(.caption)
                }
            }
            ForEach(plans) {observation in
                GamePanel(title:"경기 전 계획 · 확정 수행 기록",onBoard:true,contentSpacing:12) {
                    ForEach(observation.results) {item in
                        Text(item.date+" · "+item.preparation.choice.label+" / "+item.outcome.label).font(.subheadline.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("reportGamePlanEvidence")
                        Text("조작 환경 · "+(item.mode?.label ?? "미확인")).font(.caption)
                        ForEach(Array(item.outcome.checks.enumerated()),id:\.offset) {_,check in Text(check.detail).font(.caption)}
                    }
                    Text("완료한 개인 경기의 수행 기록입니다. 기존 H/P/F나 계약 심사에 별도 가산하지 않으며,같은 경기 근거는 한 번만 보고합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                }
            }
            ForEach(special) {report in
                GamePanel(title:"목표 구단 프로그램 · 확정 근거",onBoard:true,contentSpacing:12) {
                    ForEach(report.evidence) {evidence in
                        Text(evidence.date+" · "+evidence.summary).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("reportGoalSpecialEvidence")
                        Text(String(format:"점수 %.1f · 실제 훈련 성장 +%.1f",evidence.score,evidence.growth)).font(.caption)
                        CareerEvidenceTag(kind:evidence.kind == .training ? .training:.diagnostic)
                    }
                    Text("특별 훈련은 기존 훈련 기록,평가전은 별도 진단 자료입니다. 공식 표본/인증 자격·H/P/F 보너스를 추가하지 않습니다.").font(.caption)
                }
            }
            if showEmptyState, loaded, failure == nil, reviews.isEmpty, plans.isEmpty, special.isEmpty {
                GamePanel(title:"선수 프로젝트 · 관찰 근거",onBoard:true) {
                    Text("이번 관찰 기간에 연결된 프로젝트 근거가 없습니다.")
                        .font(.subheadline).fixedSize(horizontal:false,vertical:true)
                        .accessibilityIdentifier("reportProjectEvidenceEmpty")
                }
            }
            if let failure {Text(failure).font(.caption).foregroundStyle(GameTheme.gold)}
        }.task(id:"\(playerID)-\(period)") {
            loaded=false
            do {
                let id=playerID
                guard let player=try context.fetch(FetchDescriptor<CareerPlayer>(predicate:#Predicate {$0.id == id})).first,
                      let calendar=try context.fetch(FetchDescriptor<CareerCalendarState>(predicate:#Predicate {$0.playerID == id})).first else {throw ContractRegistrationError.invalid}
                let owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
                reviews=owner.developmentReviews?.filter {$0.period == period} ?? []
                assignments=Dictionary(uniqueKeysWithValues:(owner.developmentProjects ?? []).compactMap {project in project.assignment.map {(project.id,$0)}})
                plans=owner.gamePlanReports?.filter {$0.period == period} ?? []
                special=owner.specialReports?.filter {$0.period == period} ?? [];failure=nil
            } catch {failure=error.localizedDescription}
            loaded=true
        }
    }
}


struct GoalSpecialActivitiesView:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var owner:CareerContractJournal?
    @State private var live:ScoutingObservation?
    @State private var failure:String?
    @State private var showTraining=false
    @State private var showAssessment=false
    private var todayTraining:GoalSpecialTraining? {owner?.specialTrainings?.first {$0.date == player.gameDate}}
    private var assessment:GoalSpecialAssessment? {owner?.specialAssessments?.last}
    private var pending:Bool {assessment?.completed == false}
    private var period:Int? {try? ScoutingPeriod(origin:GameDate(calendar.originDate),today:GameDate(player.gameDate)).index}
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                if let owner,let target=owner.developmentTarget,let club=owner.specialClub(target),let live {
                    GamePanel(title:"DEVELOPMENT LAB · 목표 구단 보완",onBoard:true,contentSpacing:12) {
                        HStack(spacing:12) {
                            PixelPlayer(appearance:player.appearance).frame(width:40,height:54)
                            VStack(alignment:.leading,spacing:6) {
                                Text(club.name+" · "+DomesticContractOffer.roleName(club.roleID)).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("specialTarget")
                                Text("기준일 "+target.date+" / "+player.gameDate).font(.caption.monospaced())
                            }
                        }
                        Text("현재 피로 \(player.fatigue) · "+(calendar.hasAction(on:player.gameDate) ? "오늘 행동 완료":"오늘 행동 가능")).font(.subheadline).accessibilityIdentifier("specialDailyState")
                        Text("모집·예산·보유권리 조건은 훈련/평가전으로 해제하지 않습니다. 정식 평가 자료는 같은 주기 내에 다시 계산하지 않습니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }
                    trainingPanel(club:club,live:live)
                    assessmentPanel(owner:owner,club:club)
                    NavigationLink {OverseasScoutingReportView(player:player,calendar:calendar)} label: {Text("관찰 보고서 · 다음 주기 결과 확인")}.buttonStyle(MatchPixelButtonStyle())
                } else if failure == nil {
                    GamePanel(title:"먼저 커리어 목표를 선택하세요",onBoard:true) {
                        Text("관찰 보고서에서 목표 구단과 모집 역할을 정하면 관련 능력 훈련과 해당 수준 평가전을 준비합니다.").font(.subheadline)
                        NavigationLink {CareerObjectivesView(player:player,calendar:calendar)} label: {Text("목표 구단 선택")}.buttonStyle(MatchPixelButtonStyle())
                    }
                }
                if let failure {Text(failure).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("goalSpecialError")}
            }.padding(12)
        }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("특별 훈련 · 평가전").navigationBarTitleDisplayMode(.inline).toolbarColorScheme(.dark,for:.navigationBar)
            .task(id:calendar.revision) {load()}
            .navigationDestination(isPresented:$showTraining) {CareerTrainingView(player:player,calendar:calendar)}
            .navigationDestination(isPresented:$showAssessment) {if let assessment {CareerGameView(player:player,calendar:calendar,schools:[],assessmentID:assessment.id)}}
    }
    @ViewBuilder private func trainingPanel(club:CareerTargetClub,live:ScoutingObservation) -> some View {
        GamePanel(title:"SPECIAL DRILL · 부족 능력 보완",onBoard:true,contentSpacing:12) {
            CareerEvidenceTag(kind:.training)
            if let recommendation=GoalSpecialRecommendation.make(club:club,abilities:live.abilities) {
                Text(recommendation.reason).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("specialTrainingRecommendation")
                Text(String(format:"현재 %.1f · 기존 5회 미니게임 / 완료 피로 +6",recommendation.current)).font(.caption)
                Text("역할 관련 능력 중 낮은 값을 우선합니다. 원본 능력 각각에 구단의 역할 H 기준을 직접 적용하는 합격선은 아닙니다.").font(.caption)
                Button(todayTraining == nil ? recommendation.kind.label+" 특별 훈련 시작":"특별 훈련 이어하기 / 결과") {
                    run {_ = try GoalSpecialStore.startTraining(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context);showTraining=true}
                }.buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(pending || (calendar.hasAction(on:player.gameDate) && todayTraining == nil)).accessibilityIdentifier("startGoalSpecialTraining")
            } else if todayTraining != nil {
                Button("특별 훈련 결과 확인") {showTraining=true}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("startGoalSpecialTraining")
            } else {Text("관련 능력이 모두 상한입니다. 현재 기량은 평가전에서 확인할 수 있습니다.").font(.subheadline)}
            Text("추가 성장 배율 없음 · 기존 하루 행동/성장 감쇠·피로·5회 이어하기/보상1회 유지").font(.caption).foregroundStyle(GameTheme.boardMuted)
        }
    }
    @ViewBuilder private func assessmentPanel(owner:CareerContractJournal,club:CareerTargetClub) -> some View {
        GamePanel(title:"SCOUT TEST · 목표 수준 평가전",onBoard:true,contentSpacing:12) {
            CareerEvidenceTag(kind:.diagnostic)
            Text("실제 능력·보유 구종·시작 피로를 고정한 2경기 진단입니다. 자동 또는 직접 조작을 선택하고 시작 후에는 방식을 재추첨하지 않습니다.").font(.subheadline)
            Text("완료 시 오늘 행동 소비 · 피로 +8 · 능력/XP·공식 성적·무소속 인증 자격 지급 없음").font(.caption).foregroundStyle(GameTheme.gold)
            if let assessment {
                Text((owner.specialClub(assessment.target)?.name ?? club.name)+" · "+assessment.date).font(.subheadline.bold())
                Text("\(assessment.games.count) / 2경기 · 시작 피로 \(assessment.fatigue)").font(.headline).accessibilityIdentifier("goalAssessmentProgress")
                Text(assessment.playVersion == 1 ? "선택형 · "+assessment.inputSummary:"자동 평가전").font(.caption).accessibilityIdentifier("goalAssessmentInputMode")
                ForEach(Array(assessment.roleDiagnosis.enumerated()),id:\.offset) {_,diagnosis in Text(diagnosis).font(.subheadline).accessibilityIdentifier("goalAssessmentRoleDiagnosis")}
                if !assessment.games.isEmpty {
                    VStack(alignment:.leading,spacing:8) {
                        let totals=assessment.totals,line=totals.line
                        Text(assessment.role == .batter
                             ? "평가 \(totals.games)경기 · \(line.plateAppearances)타석 · 타율 \(totals.average)\n\(line.hits)안타 · \(line.homeRuns)홈런 · \(line.walks)볼넷 · \(line.strikeouts)삼진"
                             : "평가 \(totals.games)경기 · \(totals.innings)이닝 · \(line.runsAllowed)실점\n\(line.pitchingStrikeouts)탈삼진 · \(line.pitchingWalks)볼넷 · 피홈런 \(assessment.games.reduce(0){$0+($1.scoutingPerformance?.homersAllowed ?? 0)})")
                            .font(.subheadline.monospaced()).fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("goalAssessmentRecord")
                    }.frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
                    Text(String(format:"%@ %@ %.1f점",assessment.completed ? "최종":"중간",club.roleID == "field" ? "공격 참고 진단":"진단",assessment.score)).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("goalAssessmentScore")
                }
                if !assessment.completed {
                    if assessment.playVersion == 1 {
                        Button(assessment.currentGame?.completed == false ? "평가 경기 이어하기":"다음 평가 경기 시작") {run {
                            try GoalSpecialStore.preparePlay(player:player,calendar:calendar,id:assessment.id,revision:calendar.revision,in:context);showAssessment=true
                        }}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("playGoalAssessment")
                    } else {
                        Button("다음 평가 경기 자동 진행") {run {try GoalSpecialStore.advanceAssessment(player:player,calendar:calendar,id:assessment.id,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("advanceGoalAssessment")
                    }
                    Text("진행 중에는 날짜·휴식·다른 훈련/경기 준비를 잠급니다. 재열면 저장한 경기부터 이어집니다.").font(.caption)
                } else {Text("완료 저장 · 다음 관찰 보고서에1회 기록").font(.subheadline).foregroundStyle(GameTheme.growth)}
            }
            if assessment?.period != period {
                Button("이번 주기 평가전 준비") {run {try GoalSpecialStore.startAssessment(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle()).disabled(calendar.hasAction(on:player.gameDate) || pending).accessibilityIdentifier("startGoalAssessment")
                Button("직접 조작 평가전 준비") {run {try GoalSpecialStore.startAssessment(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context,interactive:true)}}.buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(calendar.hasAction(on:player.gameDate) || pending).accessibilityIdentifier("startGoalInteractiveAssessment")
            }
            Text("표준 비교 조건 · 무특성/포지션 숙련60. 역할별 실적과 실제 조작 환경을 구분합니다. 수비 기회가 없으면 진단을 보류하고 타격 점수로 수비 자격을 통과시키지 않습니다. 주기당1회입니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
        }.fixedSize(horizontal:false,vertical:true).id(assessment.map {"\($0.id)/\($0.games.count)"} ?? "new-assessment")
    }
    private func load() {do {owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context);live=try ScoutingObservationStore.currentObservation(player:player,calendar:calendar,in:context);failure=nil}catch{failure=error.localizedDescription}}
    private func run(_ action:() throws -> Void) {do {try action();load()}catch{failure=error.localizedDescription}}
}

struct ObservationReviewView:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var review:ObservationPeriodReview?
    @State private var failure:String?
    @State private var section: ObservationReviewSection

    init(player: CareerPlayer, calendar: CareerCalendarState, initialSection: ObservationReviewSection = .summary) {
        self.player = player
        self.calendar = calendar
        _section = State(initialValue: initialSection)
    }

    var body:some View {
        VStack(spacing: 0) {
            if review != nil {
                ManagementSectionTabs(options: ObservationReviewSection.allCases, selection: $section, title: { $0.title },
                                      identifier: "observationReviewSection", compactAccessibility: true)
                    .padding(16).background(GameTheme.board)
                    .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    if let review {
                        reviewIdentity(review)
                        if section == .growth {
                        if review.previous != nil {
                            GamePanel(title:"GROWTH · 관찰일 사이의 변화",onBoard:true,contentSpacing:12) {
                                let changes = review.abilities + review.pitches
                                let changed = changes.filter { $0.difference != 0 }
                                let unchanged = changes.filter { $0.difference == 0 }
                                if changed.isEmpty { Text("관찰한 능력·구종 변화 없음").managementFont(.label) }
                                ForEach(changed) { row in
                                    ManagementObservationChange(title: row.label, before: row.before, after: row.after, identifier: "reviewAbility-" + row.id)
                                }
                                if !unchanged.isEmpty {
                                    DisclosureGroup("변화 없는 능력·구종 \(unchanged.count)개") {
                                        ForEach(unchanged) { row in
                                            ManagementObservationChange(title: row.label, before: row.before, after: row.after, identifier: "reviewAbility-" + row.id)
                                        }
                                    }.tint(GameTheme.gold)
                                }
                                Text("양쪽 보고서에 있는 같은 능력·구종만 비교합니다. 훈련·경기·그 외 변화를 포함하며 특정 활동의 효과로 단정하지 않습니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                            }
                        } else { Text("첫 관찰 자료여서 능력 변화 비교는 다음 보고서부터 확인합니다.").font(.body).accessibilityIdentifier("reviewGrowthWaiting") }
                        }
                        if section == .records {
                        if review.previous != nil {
                            GamePanel(title:"PERFORMANCE · 동일 환경 기록",onBoard:true,contentSpacing:12) {
                                if review.samples.isEmpty {Text("비교 자료 부족 · 리그·조작 환경·평가 방식·포지션이 같고 양쪽에 표본이 있어야 비교합니다.").font(.subheadline).accessibilityIdentifier("reviewNoSampleComparison")}
                                ForEach(review.samples) {row in
                                    VStack(alignment:.leading,spacing:8) {
                                        Text(row.label).font(.caption.monospaced()).foregroundStyle(GameTheme.gold)
                                        Text(String(format:"표본 %.0f → %.0f  (%+.0f)",row.before,row.after,row.difference)+(review.current.role == .batter ? "타석":"아웃")).font(.subheadline).accessibilityIdentifier("reviewSample-"+row.id)
                                        if let rate=review.performance.first(where:{$0.id == row.id}) {Text(rate.label+String(format:" %.3f → %.3f",rate.before,rate.after)).font(.subheadline)}
                                    }.fixedSize(horizontal:false,vertical:true)
                                }
                                Text("각 관찰일의 최근365일 기록입니다. 차이는 이번28일 신규 경기 수가 아니며,관찰 기간에서 빠진 과거 경기도 영향을 줍니다. 다른 리그/직접·자동·혼합 성적은 합산하지 않습니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                            }
                        }
                        else { Text("첫 관찰 자료여서 성적 변화 비교는 다음 보고서부터 확인합니다.").font(.body).accessibilityIdentifier("reviewRecordsWaiting") }
                        }
                        if section == .summary {
                        GamePanel(title:"TARGET FILE · 목표 구단 부족 조건",onBoard:true,contentSpacing:12) {
                            if let club=review.club {
                                Text(club.name+" · "+DomesticContractOffer.roleName(club.roleID)).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("reviewTarget")
                                Text("관심 · "+review.interestBefore+" → "+review.interestNow).font(.subheadline).accessibilityIdentifier("reviewInterest")
                                Text("역할 기량 "+number(review.readiness?.currentH)+" / 이번 관찰 기준 "+number(club.criterion)).font(.subheadline)
                                if let change=review.roleChange {Text(String(format:"역할 기량 변화 %.1f → %.1f (%+.1f)",change.before,change.after,change.difference)).font(.subheadline).accessibilityIdentifier("reviewRoleChange")}
                                Text("관찰 적합도 "+number(club.fit)+" · 모집 상태 "+club.demand).font(.subheadline)
                                if let old=review.previousClub {Text("이전 관찰 기준 "+number(old.criterion)+" · 모집 "+old.demand).font(.caption)}
                                Text("관심·적합도는 성장뿐 아니라 당시 모집·예산·경쟁·자격의 영향을 받습니다. 관심 없음과 미확인 자료를 구분하며 계약을 보장하지 않습니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                            }
                            ForEach(Array(review.missing.enumerated()),id:\.offset) {_,text in Text(text).font(.subheadline).accessibilityIdentifier("reviewMissing")}
                            if review.missing.isEmpty {Text("표시 가능한 부족 조건 없음 · 정식 심사의 자리·예산·경쟁·권리는 별도 확인합니다.").font(.subheadline)}
                        }.fixedSize(horizontal:false,vertical:true)
                        GamePanel(title:"NEXT STEP · 다음 행동",onBoard:true,contentSpacing:12) {
                            Text("관찰일의 부족 조건에 따른 추천 순서입니다. 날짜·피로·진행 중 활동과 실제 지원 자격은 이동한 화면에서 확인합니다.").font(.caption)
                            ForEach(review.actions) {action in
                                VStack(alignment:.leading,spacing:8) {Text(action.reason).font(.caption);actionLink(action)}.fixedSize(horizontal:false,vertical:true)
                            }
                        }
                        }
                        if section == .projects { CareerProjectReportEvidence(playerID:player.id,period:review.current.period,showEmptyState:true) }
                    } else if failure == nil {
                        GamePanel(title:"아직 관찰 결산이 없습니다",onBoard:true) {
                            Text("보고서를 먼저 기록하면 고정된 자료를 비교할 수 있습니다.")
                            actionLink(.report)
                        }
                    }
                    if let failure {Text(failure).foregroundStyle(GameTheme.gold).accessibilityIdentifier("reviewError")}
                }.padding(12).fixedSize(horizontal: false, vertical: true)
            }.id(section).accessibilityIdentifier("observationReviewScroll")
                .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
        }
            .lineLimit(nil).lineSpacing(4).background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("관찰 결산 · 다음 행동").navigationBarTitleDisplayMode(.inline).toolbarColorScheme(.dark,for:.navigationBar)
            .task(id:calendar.revision) {do {review=try ObservationReviewStore.load(player:player,calendar:calendar,in:context);failure=nil}catch{failure=error.localizedDescription}}
    }

    private func reviewIdentity(_ review: ObservationPeriodReview) -> some View {
        let observed = ManagementDisplay.date(review.current.observedDate, includeYear: true)
        return VStack(alignment: .leading, spacing: 8) {
            Text(player.name + " · " + player.role.label).managementFont(.label).bold()
                .accessibilityIdentifier("observationReviewPlayer")
            Text(observed + " 확정 · \(review.current.period + 1)차 관찰")
                .managementFont(.label).foregroundStyle(GameTheme.gold).accessibilityIdentifier("reviewCurrentDate")
            if let previous = review.previous {
                Text(ManagementDisplay.date(previous.observedDate, includeYear: true) + " → " + observed)
                    .managementFont(.helper).accessibilityIdentifier("reviewPreviousDate")
                if section == .summary {
                    Text("두 관찰일 사이의 변화입니다. 실제 관찰 간격은 28일과 다를 수 있습니다.")
                        .managementFont(.helper)
                    if review.current.period - previous.period > 1 {
                        Text("중간 보고서가 없어 최근 저장 자료와 비교합니다.").managementFont(.helper)
                    }
                }
            } else {
                Text("첫 관찰 자료 · 이전 보고서가 없어 변화량을 계산하지 않습니다.")
                    .managementFont(.helper).accessibilityIdentifier("reviewNoPrevious")
            }
            if review.stale {
                Text("지난 주기 자료입니다. 이번 주기 보고서를 먼저 확인하세요.")
                    .managementFont(.helper).foregroundStyle(GameTheme.gold).accessibilityIdentifier("reviewStale")
            }
            if section == .summary {
                Text("현재 능력과 제의 상태는 각 화면에서 다시 확인할 수 있습니다.")
                    .managementFont(.helper).foregroundStyle(GameTheme.boardMuted)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(GameTheme.boardPanel, in: ManagementStepFrame())
    }

    private func number(_ value:Double?) -> String {value.map {String(format:"%.1f",$0)} ?? "자료 부족"}
    private func actionLink(_ action:ObservationReviewAction) -> some View {
        NavigationLink {destination(action)} label: {Text(action.label)}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("reviewAction-"+action.rawValue)
    }
    @ViewBuilder private func destination(_ action:ObservationReviewAction) -> some View {
        switch action {
        case .report:OverseasScoutingReportView(player:player,calendar:calendar)
        case .target:CareerObjectivesView(player:player,calendar:calendar)
        case .special:GoalSpecialActivitiesView(player:player,calendar:calendar)
        case .training:CareerTrainingView(player:player,calendar:calendar)
        case .schedule:ObservationScheduleView(player:player,calendar:calendar)
        case .position:PositionTrainingView(player:player,calendar:calendar)
        case .market:ContractMarketView(player:player,calendar:calendar)
        }
    }
}
struct ObservationScheduleView:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @State private var schools:[School]=[]
    @State private var fixtures:[SeasonFixture]=[]
    @State private var failure:String?
    var body:some View {
        ScrollView {
            GamePanel(title:"SCHEDULE · 다음 공식 경기",onBoard:true,contentSpacing:12) {
                if let failure {Text(failure)} else {
                    Text("오늘 "+player.gameDate+" · "+player.role.label).font(.headline)
                    ForEach(Array(fixtures.filter {$0.isAppearance(for:player.role)}.prefix(3))) {fixture in
                        Text(fixture.date.description+" · "+CareerTeamDirectory.name(fixture.homeID,schools:schools)+" / "+CareerTeamDirectory.name(fixture.awayID,schools:schools)).font(.subheadline)
                    }
                    if fixtures.contains(where:{$0.date.description == player.gameDate}) {
                        NavigationLink {CareerGameEntryView(player:player,calendar:calendar,schools:schools).equatable()} label: {Text("오늘 경기 · 이어하기 / 결과")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("reviewTodayGame")
                    } else {Text("오늘 공식 경기가 없습니다. 투수는 예정 선발일에 개인 표본이 쌓입니다. 홈에서 하루 행동과 다음 일정을 진행하세요.").font(.subheadline)}
                }
            }.padding(12)
        }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("공식 경기 일정").toolbarColorScheme(.dark,for:.navigationBar)
            .task(id:calendar.revision) {do {schools=try SchoolCatalog.load();fixtures=try calendar.upcoming(for:player);failure=nil}catch{failure=error.localizedDescription}}
    }
}

struct ClubRoleScreen:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var role:CareerClubRole?
    @State private var upcoming:[SeasonFixture]=[]
    @State private var owner:CareerContractJournal?
    @State private var failure:String?
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                ClubSelectionHomePanel(player:player,calendar:calendar)
                GamePanel(title:"CLUB FILE · 내 역할",onBoard:true,contentSpacing:12) {
                    if let role {
                        Text(CareerTeamDirectory.name(role.teamID)).font(.title3.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubRoleTeam")
                        Text(role.label).font(.headline).accessibilityIdentifier("clubAcceptedRole")
                        Text("현재 등록 수준 · "+role.levelLabel).font(.caption)
                        Text("수락 제의 또는 발효된 승격 자료 기준 · 선발/주전 보장과 구분합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                        if let next=upcoming.first {
                            Text("다음 기본 출전 차례 · "+next.date.description).font(.subheadline.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubNextAppearance")
                            Text(CareerTeamDirectory.name(next.opponent(of:role.teamID))+" · 시즌 경기 \(next.number)").font(.caption)
                        } else {Text("올해 남은 개인 출전 일정 없음").font(.subheadline)}
                        Text(player.role == .batter ? "타자: 주전 심사 후 개인 타석 진행 · 벤치 경기는 팀 결과만 저장":"투수: 5경기 간격 차례와 선발 심사를 모두 충족해야 등판 · 비등판일 훈련/휴식").font(.caption)
                    } else if failure == nil {
                        Text("입단 후 구단 역할과 출전 일정을 확인할 수 있습니다.").font(.subheadline).accessibilityIdentifier("clubRoleNoMembership")
                    }
                }
                if let role,let owner {
                    GamePanel(title:"NEXT LEVEL · 승격 준비",onBoard:true,contentSpacing:12) {
                        let promotion=owner.overseasCareer?.promotions?.last {$0.sourceOfferID == role.membershipID && $0.effective > player.gameDate}
                        if let promotion {
                            Text("승격 확정 · "+promotion.effective+" 발효").font(.headline).foregroundStyle(GameTheme.growth)
                            Text("발효 전까지 현재 수준의 경기와 목표를 유지합니다.").font(.caption)
                        } else if ["domestic-development","mlb-development"].contains(role.level) {
                            Text(role.level == "domestic-development" ? "11월 심사 · 역할 H65 / 동일 환경 40타석 또는 15이닝":"11월 심사 · 메이저 역할 기량 / 동일 환경 100타석 또는 25이닝").font(.subheadline)
                            if let report=owner.overseasReports?.last(where:{$0.eligibility.evidence.current?.offerID == role.membershipID && $0.eligibility.evidence.current?.level == role.level}) {
                                Text("고정 보고서 · "+report.observation.observedDate).font(.caption)
                                if let sample=report.selected {Text(player.role == .batter ? "동일 환경 \(sample.totals.line.plateAppearances)타석":"동일 환경 \(sample.totals.line.pitchingOuts / 3).\(sample.totals.line.pitchingOuts % 3)이닝").font(.subheadline)}
                                else {Text("동일 환경 표본 미확인 · 다음 관찰 보고서 확인").font(.caption)}
                            } else {Text("현재 소속 수준의 관찰 보고서 필요").font(.caption)}
                            Text("아래 기존 심사에서 자격·진행 잠금·발효일을 함께 확인합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
                        } else {Text("현재 수준에서 시즌 성과를 쌓습니다. 대학 프로 지원·이적·FA는 별도 심사를 따릅니다.").font(.subheadline)}
                    }
                    NavigationLink {
                        ScrollView {ProCareerProgressPanel(player:player,calendar:calendar).padding(12)}.background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("승격 · 경력 심사")
                    } label: {Text("승격 심사 · 경력 근거 확인")}.buttonStyle(MatchPixelButtonStyle(primary:true))
                }
                if let failure {Text(failure).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubRoleError");Button("다시 확인") {load()}.buttonStyle(MatchPixelButtonStyle())}
            }.padding(12)
        }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("구단 역할 · 출전").toolbarBackground(GameTheme.board,for:.navigationBar).toolbarBackground(.visible,for:.navigationBar).toolbarColorScheme(.dark,for:.navigationBar).navigationBarTitleDisplayMode(.inline).task(id:calendar.revision) {load()}
    }
    private func load() {
        do {
            role=try ClubSeasonStore.role(player:player,calendar:calendar,in:context)
            owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
            let id=player.id,completed=try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate {$0.playerID == id})).filter(\.completed).map(\.fixtureID)
            upcoming=try calendar.fixtures(for:player,year:GameDate(player.gameDate).year).filter {$0.date.description >= player.gameDate && $0.isAppearance(for:player.role) && !completed.contains($0.id)}
            failure=nil
        } catch {role=nil;owner=nil;upcoming=[];failure=error.localizedDescription}
    }
}

struct ClubSeasonGoalsScreen:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    var selectedYear:Int? = nil
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var goals:[ClubSeasonGoal]=[]
    @State private var opportunities:ClubOpportunitySummary?
    @State private var progress:[String:ClubSeasonProgress]=[:]
    @State private var preview:[ClubSeasonTarget]=[]
    @State private var role:CareerClubRole?
    @State private var canStart=false
    @State private var readyToSettle:Set<String>=[]
    @State private var failure:String?
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                NavigationLink {ClubSeasonObservationScreen(playerID:player.id)} label: {Text("시즌 목표 · 28일 관찰 기록")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("openClubSeasonObservations")
                NavigationLink {ClubSeasonReviewScreen(player:player,calendar:calendar,selectedYear:selectedYear)} label: {Text("구단 시즌 평가 · 다음 시즌 역할")}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("openClubSeasonReviews")
                GamePanel(title:"CLUB OBJECTIVE · 시즌 임무",onBoard:true,contentSpacing:14) {
                    if let role {
                        Text(CareerTeamDirectory.name(role.teamID)).font(.title2.bold()).foregroundStyle(GameTheme.gold)
                        Text(role.label+" · "+role.levelLabel).font(.headline)
                        if canStart {
                            Text("목표 확정 전").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubGoalPreviewStatus")
                            Text("남은 예정 개인 출전 기준 · 확정 전 미리보기").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:10),count:typeSize.isAccessibilitySize ? 1:2),spacing:10) {
                                ForEach(preview) {target in
                                    VStack(alignment:.leading,spacing:8) {
                                        Text(target.label).font(.headline)
                                        Text("목표 \(target.target)").font(.title2.monospacedDigit().bold()).foregroundStyle(GameTheme.gold)
                                    }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                                        .background(GameTheme.board,in:ManagementStepFrame())
                                        .overlay(ManagementStepFrame().strokeBorder(GameTheme.boardLine,lineWidth:1))
                                }
                            }
                            Button("이번 시즌 목표 확정") {run {try ClubSeasonStore.start(player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("startClubSeasonGoal")
                        } else if goals.isEmpty {Text("남은 개인 경기 또는 확인된 모집 역할이 필요합니다.").font(.subheadline)}
                    } else {Text("입단·승격 발효 후 목표를 확정할 수 있습니다.").font(.subheadline)}
                    Text("게임 안의 시즌 목표 · 계약이나 실제 구단의 약속은 아닙니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                }
                if let opportunities,!opportunities.keys.isEmpty {
                    GamePanel(title:"실제 기용 · 최근365일",onBoard:true,contentSpacing:12) {
                        Text("주전 \(opportunities.starts) · 벤치 \(opportunities.bench) · 순번 휴식 \(opportunities.rotationRest)").font(.headline.monospacedDigit()).accessibilityIdentifier("clubGoalOpportunities")
                        Text("확정한 목표는 보존합니다. 벤치·순번 휴식은 개인 표본이나 실패 실적으로 채우지 않으며 실제 완료한 출전만 진척에 포함합니다.").font(.subheadline)
                    }
                }
                ForEach(goals.reversed()) {goal in
                    GamePanel(title:"\(goal.year) · "+CareerTeamDirectory.name(goal.role.teamID),onBoard:true,contentSpacing:14) {
                        Text(goal.role.label+" · "+(goal.result != nil ? "결산 보존":readyToSettle.contains(goal.id) ? "시즌 종료 · 결산 대기":"수행 중"))
                            .font(.title3.bold()).foregroundStyle(goal.result != nil ? GameTheme.growth:GameTheme.gold).accessibilityIdentifier("clubSeasonGoalStatus")
                        Text(ManagementDisplay.date(goal.started)+" 확정 · 예정 개인 \(goal.appearances)경기").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                        if let result=progress[goal.id] {
                            let met=zip(goal.targets,result.values).filter {$0.1 >= $0.0.target}.count
                            CareerManagementNote(title:"목표 진척 · \(met)/\(goal.targets.count) 조건 충족",
                                detail:"완료 개인 경기 \(result.matchKeys.count)개 · "+(goal.result == nil ? "현재까지 진척":"결산 당시 고정 진척")+". 출전 기회 부족과 성과 미달은 구단 시즌 평가의 당시 근거로 따로 확인합니다.",identifier:"seasonGoalProgressSummary")
                            ForEach(Array(goal.targets.enumerated()),id:\.offset) {index,target in
                                targetCard(target,value:result.values[index])
                            }
                            Text("목표 확정 후 완료 개인 경기 \(result.matchKeys.count)개 · 기존 완료 경기/평가전 제외").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                        }
                        if readyToSettle.contains(goal.id),goal.result == nil {
                            Button("시즌 목표 결산 저장") {run {try ClubSeasonStore.settle(goal.id,player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("settleClubSeasonGoal")
                        }
                        if let date=goal.settledOn {Text(ManagementDisplay.date(date)+" 결산 고정 · 다음 시즌에도 보존").font(.subheadline).foregroundStyle(GameTheme.growth)}
                        Text("달성은 추가 XP·연봉·승격 보너스를 지급하지 않습니다. 계약과 승격은 기존 심사를 따릅니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                    }.fixedSize(horizontal:false,vertical:true)
                }
                if let failure {Text(failure).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubSeasonGoalError");Button("다시 확인") {load()}.buttonStyle(MatchPixelButtonStyle())}
            }.padding(12)
        }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("구단별 시즌 목표").toolbarBackground(GameTheme.board,for:.navigationBar).toolbarBackground(.visible,for:.navigationBar).toolbarColorScheme(.dark,for:.navigationBar).navigationBarTitleDisplayMode(.inline).task(id:calendar.revision) {load()}
    }
    private func targetCard(_ target:ClubSeasonTarget,value:Int) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(target.label+"  \(value) / \(target.target)").font(.headline.monospacedDigit()).accessibilityIdentifier("clubGoal-"+target.metric)
            HStack(spacing:3) {
                ForEach(0..<20,id:\.self) {index in
                    Rectangle().fill(Double(index) < 20*min(1,Double(value)/Double(target.target)) ? (value >= target.target ? GameTheme.growth:GameTheme.gold):GameTheme.boardLine.opacity(0.3))
                }
            }.frame(height:12).accessibilityHidden(true)
            Text(value>=target.target ? "목표 충족":"남은 목표 \(target.target-value)").font(.subheadline.bold()).foregroundStyle(value>=target.target ? GameTheme.growth:GameTheme.boardMuted)
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
            .background(GameTheme.board,in:ManagementStepFrame())
            .overlay(ManagementStepFrame().strokeBorder(value>=target.target ? GameTheme.growth:GameTheme.gold,lineWidth:2))
    }
    private func run(_ action:() throws -> Void) {do {try action();load()}catch{failure=error.localizedDescription}}
    private func load() {
        do {
            opportunities=try ClubSelectionStore.opportunities(player:player,through:player.gameDate,in:context)
            let owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context),year=try GameDate(player.gameDate).year
            role=try ClubSeasonStore.role(player:player,calendar:calendar,in:context)
            goals=(owner.seasonGoals ?? []).filter {selectedYear == nil || $0.year == selectedYear}
            progress=[:];readyToSettle=[]
            for goal in goals {
                progress[goal.id]=try ClubSeasonStore.progress(goal,player:player,in:context)
                if goal.result == nil,try CareerSeasonStore.load(player:player,state:calendar,year:goal.year,in:context).finalized {readyToSettle.insert(goal.id)}
            }
            canStart=false;preview=[]
            if let role,role.roleID != nil,(selectedYear == nil || selectedYear == year),!(owner.seasonGoals ?? []).contains(where:{$0.id == ClubSeasonGoal.key(role,year:year)}) {
                let id=player.id,rows=try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate {$0.playerID == id}))
                let n=try calendar.fixtures(for:player,year:year).filter {fixture in fixture.date.description >= player.gameDate && fixture.isAppearance(for:player.role) && !rows.contains(where:{$0.fixtureID == fixture.id})}.count
                canStart=n>0;preview=ClubSeasonGoal.targets(role:role,playerRole:player.roleRaw,appearances:n)
            }
            failure=nil
        } catch {goals=[];progress=[:];canStart=false;role=nil;failure=error.localizedDescription}
    }
}

struct ClubSeasonHomeLabel:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    @Environment(\.modelContext) private var context
    @State private var summary="입단 후 목표를 확인하세요"
    @State private var feedback:String?
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text("구단별 시즌 목표 · 진척 확인").font(.headline)
            Text(summary).font(.caption).multilineTextAlignment(.leading).accessibilityIdentifier("clubSeasonHomeSummary")
            if let feedback {Text(feedback).font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubSeasonHomeFeedback")}
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true).task(id:"\(player.id)-\(calendar.revision)") {
            do {
                let owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
                guard let role=try ClubSeasonStore.role(player:player,calendar:calendar,in:context) else {summary="입단 후 목표를 확인하세요";feedback=nil;return}
                let year=try GameDate(player.gameDate).year
                feedback=owner.latestSeasonReview(membershipID:role.membershipID,through:year).map {"\($0.goal.year+1)년 역할 피드백 · "+$0.review.advice.label}
                if let goal=owner.seasonGoals?.first(where:{$0.id == ClubSeasonGoal.key(role,year:year)}) {
                    let progress=try ClubSeasonStore.progress(goal,player:player,in:context)
                    summary=role.label+" · "+zip(goal.targets,progress.values).map {$0.label+" \($1)/\($0.target)"}.joined(separator:" · ")
                } else {summary=role.label+" · 이번 시즌 목표 미확정"}
            } catch {summary="목표 조회 오류 · 상세 화면에서 다시 확인";feedback=nil}
        }
    }
}

struct ClubSeasonObservationScreen:View {
    let playerID:UUID
    var body:some View {
        ScrollView {ClubSeasonReportEvidence(playerID:playerID,period:nil).padding(12)}
            .background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("시즌 목표 · 관찰 파일").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(GameTheme.board,for:.navigationBar).toolbarBackground(.visible,for:.navigationBar).toolbarColorScheme(.dark,for:.navigationBar)
    }
}
struct ClubSeasonReportEvidence:View {
    let playerID:UUID
    let period:Int?
    var showsCurrentActions = true
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var rows:[ClubSeasonObservation]=[]
    @State private var goals:[String:ClubSeasonGoal]=[:]
    @State private var player:CareerPlayer?
    @State private var calendar:CareerCalendarState?
    @State private var hasGoals=false
    @State private var failure:String?
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            ForEach(rows.reversed()) {row in
                GamePanel(title:"CLUB OBJECTIVE · 고정 관찰",onBoard:true,contentSpacing:16) {
                    VStack(alignment:.leading,spacing:8) {
                        Text("\(row.period+1)차 · "+ManagementDisplay.date(row.date)+" 저장").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubObservationDate")
                        Text(ManagementDisplay.date(row.through)+"까지 완료한 공식 개인 경기 기준").font(.subheadline)
                        Text("확정 당시 기록 · 현재 능력치와 구분").font(.subheadline.bold()).foregroundStyle(GameTheme.boardMuted)
                    }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                        .background(GameTheme.board,in:ManagementStepFrame())
                        .overlay(ManagementStepFrame().strokeBorder(GameTheme.gold,lineWidth:2))
                    if row.items.isEmpty {Text("이 주기에는 확정할 이전 주기의 목표가 없습니다.").font(.subheadline)}
                    ForEach(row.items) {item in
                        if let goal=goals[item.goalID] {
                            Text(CareerTeamDirectory.name(goal.role.teamID)+" · "+goal.role.label).font(.title3.bold()).foregroundStyle(GameTheme.gold)
                            ForEach(Array(goal.targets.enumerated()),id:\.offset) {index,target in
                                VStack(alignment:.leading,spacing:10) {
                                    Text(target.label+" \(item.progress.values[index])/\(target.target)").font(.headline.monospacedDigit()).accessibilityIdentifier("clubObservationMetric-"+target.metric)
                                    HStack(spacing:3) {ForEach(0..<20,id:\.self) {n in Rectangle().fill(Double(n+1)<=20*min(1,Double(item.progress.values[index])/Double(target.target)) ? GameTheme.gold:GameTheme.boardLine.opacity(0.3))}}.frame(height:10).accessibilityHidden(true)
                                    Text(item.change.map {"이전 관찰 대비 +\($0[index])"} ?? "첫 관찰 · 목표 확정 후 누적").font(.subheadline.bold()).foregroundStyle(GameTheme.growth).accessibilityIdentifier("clubObservationChange")
                                    if let change=item.change {
                                        Text("이전 \(item.progress.values[index]-change[index]) → 이번 고정 \(item.progress.values[index])").font(.subheadline.monospacedDigit()).foregroundStyle(GameTheme.boardMuted)
                                    }
                                }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                                    .background(GameTheme.board,in:ManagementStepFrame())
                                    .overlay(ManagementStepFrame().strokeBorder(GameTheme.boardLine,lineWidth:1))
                            }
                            let layout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)):AnyLayout(HStackLayout(spacing:10))
                            layout {
                                observationCount("신규 포함",value:item.newMatchKeys.count)
                                observationCount("누적 경기",value:item.progress.matchKeys.count)
                            }.accessibilityHidden(true)
                            Text("이번 관찰에 새로 포함 \(item.newMatchKeys.count)경기 · 누적 \(item.progress.matchKeys.count)경기"+(item.final ? " · 시즌 결산 고정":"")).font(.subheadline).accessibilityIdentifier("clubObservationGames")
                            Text("관찰 당시 추천 · "+item.action.label).font(.headline).foregroundStyle(GameTheme.gold)
                            if showsCurrentActions, let player, let calendar {
                                NavigationLink {destination(item.action,player:player,calendar:calendar)} label: {Text(item.action == .play ? "현재 출전 일정 확인":item.action == .review ? "현재 목표·결산 확인":"훈련 화면에서 추천 항목 선택")}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("clubObservationAction-"+item.action.rawValue)
                            }
                        }
                    }
                    Text("보고서 생성 시 고정한 기록입니다. 현재 성장값으로 다시 계산하지 않으며 계약·승격 점수를 추가하지 않습니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                }.fixedSize(horizontal:false,vertical:true)
            }
            if showsCurrentActions, rows.isEmpty, failure == nil, (period == nil || hasGoals) {
                GamePanel(title:"시즌 목표 · 관찰 대기",onBoard:true,contentSpacing:14) {
                    Text("다음 관찰을 기다리는 중").font(.title3.bold()).foregroundStyle(GameTheme.gold)
                    Text("기록된 시즌 목표 관찰이 없습니다. 목표 확정 후 다음 새28일 보고서부터 연결됩니다. 기존 보고서는 소급 변경하지 않습니다.").font(.subheadline).accessibilityIdentifier("clubObservationWaiting")
                }
            }
            if let failure {Text(failure).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubObservationError")}
        }.task(id:"\(playerID)-\(period.map(String.init) ?? "all")") {
            do {
                let id=playerID
                guard let p=try context.fetch(FetchDescriptor<CareerPlayer>(predicate:#Predicate {$0.id == id})).first,
                      let c=try context.fetch(FetchDescriptor<CareerCalendarState>(predicate:#Predicate {$0.playerID == id})).first else {throw ContractRegistrationError.invalid}
                let owner=try ContractRegistrationStore.journal(player:p,calendar:c,in:context)
                rows=(owner.seasonGoalReports ?? []).filter {period == nil || $0.period == period}
                goals=Dictionary(uniqueKeysWithValues:(owner.seasonGoals ?? []).map {($0.id,$0)});hasGoals = !goals.isEmpty;player=p;calendar=c;failure=nil
            } catch {rows=[];failure=error.localizedDescription}
        }
    }
    private func observationCount(_ title:String,value:Int) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            Text("\(value)경기").font(.title2.monospacedDigit().bold()).foregroundStyle(GameTheme.gold)
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(GameTheme.board,in:ManagementStepFrame())
    }
    @ViewBuilder private func destination(_ action:ClubGoalAction,player:CareerPlayer,calendar:CareerCalendarState) -> some View {
        switch action {
        case .play:ObservationScheduleView(player:player,calendar:calendar)
        case .review:ClubSeasonGoalsScreen(player:player,calendar:calendar)
        case .defense:PositionTrainingView(player:player,calendar:calendar)
        default:CareerTrainingView(player:player,calendar:calendar)
        }
    }
}

struct ClubSeasonReviewScreen:View {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    var selectedYear:Int? = nil
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var goals:[String:ClubSeasonGoal]=[:]
    @State private var reviews:[ClubSeasonReview]=[]
    @State private var waiting:[ClubSeasonGoal]=[]
    @State private var failure:String?
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                ForEach(reviews.reversed()) {review in
                    if let goal=goals[review.goalID] {
                        GamePanel(title:"\(goal.year) · CLUB REVIEW",onBoard:true,contentSpacing:16) {
                            Text(CareerTeamDirectory.name(goal.role.teamID)+" · "+goal.role.label).font(.headline).foregroundStyle(GameTheme.gold)
                            VStack(alignment:.leading,spacing:10) {
                                Text("\(goal.year+1)년 · "+goal.role.label).font(.subheadline.bold()).foregroundStyle(GameTheme.boardMuted)
                                Text(review.participation == nil ? review.advice.label:ClubParticipationFeedback.season(review,goal:goal).finding.label).font(.title2.bold()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubNextRoleAdvice")
                                Text(review.participation == nil ? review.advice.detail:ClubParticipationFeedback.season(review,goal:goal).finding.detail).font(.subheadline)
                            }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
                                .background(GameTheme.board,in:ManagementStepFrame())
                                .overlay(ManagementStepFrame().strokeBorder(GameTheme.gold,lineWidth:2))
                            Text(ManagementDisplay.date(review.date)+" 평가 고정 · 공식 개인 \(review.result.matchKeys.count)경기").font(.subheadline).accessibilityIdentifier("clubReviewDate")
                            if let basis=review.basis {
                                Text("근거 보고서 · "+ManagementDisplay.date(basis.date)).font(.subheadline.bold()).foregroundStyle(GameTheme.growth).accessibilityIdentifier("clubReviewReportBasis")
                            }
                            CareerManagementNote(title:"진척 · 표본 · 다음 역할은 별도 판단",detail:"목표 달성은 아래 결산 진척, 기회/표본은 당시 기용 근거, 기량·경쟁은 저장된 평가를 읽습니다. 다음 역할 의견은 실제 기용·계약 확정이 아닙니다.",identifier:"seasonReviewInterpretation")
                            ClubParticipationFeedbackPanel(player:player,calendar:calendar,feedback:ClubParticipationFeedback.season(review,goal:goal),prefix:"seasonParticipation",showFinding:false,sampleScope:"시즌 표본은 해당 목표의 공식 개인 경기 합계입니다. 계약의 단일 환경 표본과 구분합니다.")
                            if ClubParticipationFeedback.season(review,goal:goal).finding != .opportunityLimited {
                                NavigationLink {nextStep(review.advice)} label: {Text(nextLabel(review.advice))}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("clubReviewNextAction")
                            }
                            Text("이번 시즌의 실제 수행").font(.headline).foregroundStyle(GameTheme.gold)
                            ForEach(Array(goal.targets.enumerated()),id:\.offset) {i,target in
                                reviewMetric(target,value:review.result.values[i])
                            }
                            if let basis=review.basis {
                                VStack(alignment:.leading,spacing:8) {
                                    Text(basis.h.map {String(format:"역할 기량 H %.1f",$0)} ?? "역할 기량 자료 미확인").font(.headline)
                                    Text(basis.sample.map {goal.playerRole == "batter" ? "검증된 동일 환경 \($0)타석":"검증된 동일 환경 \($0/3).\($0%3)이닝"} ?? "검증된 동일 환경 성적 미확인").font(.subheadline)
                                }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                                    .background(GameTheme.board,in:ManagementStepFrame())
                            } else {Text("평가 당시 해당 소속·수준의 고정 보고서 근거가 없었습니다.").font(.subheadline)}
                            Text(goal.playerRole == "batter" ? "역할 협의 참고 표본 · 검증된 동일 환경40타석":"역할 협의 참고 표본 · 검증된 동일 환경15이닝").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                            Text("면담 참고 의견 · 실제 출전·주전 배정·승격·재계약은 기존 심사를 따릅니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                            NavigationLink {ContractMarketView(player:player,calendar:calendar)} label: {Text("현재 계약 시장 · 잔류/외부 제의")}.buttonStyle(MatchPixelButtonStyle())
                            DisclosureGroup("역할 피드백의 해석") {
                                Text("구단 시즌 면담의 참고 의견입니다. 실제 출전·주전 배정·승격·재계약은 기존 심사의 기량·성적·자리·예산·권리 조건을 확인합니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted).padding(.top,8)
                            }.tint(GameTheme.gold)
                        }.fixedSize(horizontal:false,vertical:true)
                    }
                }
                ForEach(waiting) {goal in
                    GamePanel(title:"\(goal.year) · 보존된 결산",onBoard:true,contentSpacing:14) {
                        Text(CareerTeamDirectory.name(goal.role.teamID)+" · "+goal.role.label).font(.title3.bold()).foregroundStyle(GameTheme.gold)
                        Text("평가 기록 대기").font(.headline)
                        Text("기존 시즌 결산은 보존하고, 현재 확인 가능한 당시 보고서 근거로 평가를 한 번 기록합니다.").font(.subheadline)
                        Button("구단 시즌 평가 기록") {run {try ClubSeasonStore.review(goal.id,player:player,calendar:calendar,date:player.gameDate,revision:calendar.revision,in:context)}}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("recordClubSeasonReview")
                    }
                }
                if reviews.isEmpty,waiting.isEmpty,failure == nil {
                    GamePanel(title:"CLUB REVIEW · 평가 대기",onBoard:true,contentSpacing:14) {
                        Text("시즌 결산 뒤 면담이 열립니다").font(.title3.bold()).foregroundStyle(GameTheme.gold)
                        Text("시즌 목표 결산을 저장하면 구단 평가와 다음 시즌 역할 피드백을 함께 보존합니다.").font(.subheadline).accessibilityIdentifier("clubReviewWaiting")
                    }
                }
                if let failure {Text(failure).foregroundStyle(GameTheme.gold).accessibilityIdentifier("clubReviewError");Button("다시 확인") {load()}.buttonStyle(MatchPixelButtonStyle())}
            }.padding(12)
        }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk).navigationTitle("구단 평가 · 다음 시즌").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(GameTheme.board,for:.navigationBar).toolbarBackground(.visible,for:.navigationBar).toolbarColorScheme(.dark,for:.navigationBar).task(id:calendar.revision) {load()}
    }
    private func reviewMetric(_ target:ClubSeasonTarget,value:Int) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(target.label+" \(value)/\(target.target) · "+(value>=target.target ? "충족":"보완")).font(.headline.monospacedDigit())
            HStack(spacing:3) {
                ForEach(0..<12,id:\.self) {index in
                    Rectangle().fill(Double(index+1)<=12*min(1,Double(value)/Double(target.target)) ? (value>=target.target ? GameTheme.growth:GameTheme.gold):GameTheme.boardLine.opacity(0.3))
                }
            }.frame(height:10).accessibilityHidden(true)
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(GameTheme.board,in:ManagementStepFrame())
    }
    private func nextLabel(_ advice:ClubNextRoleAdvice) -> String {switch advice {case .sampleNeeded:"현재 개인 출전 일정 확인";case .rolePractice:"현재 훈련 항목 선택";case .evidenceNeeded:"현재 관찰 보고서 확인";case .roleDiscussion:"현재 구단 역할 · 승격 심사 확인"}}
    @ViewBuilder private func nextStep(_ advice:ClubNextRoleAdvice) -> some View {
        switch advice {case .sampleNeeded:ObservationScheduleView(player:player,calendar:calendar);case .rolePractice:CareerTrainingView(player:player,calendar:calendar);case .evidenceNeeded:OverseasScoutingReportView(player:player,calendar:calendar);case .roleDiscussion:ClubRoleScreen(player:player,calendar:calendar)}
    }
    private func run(_ action:() throws -> Void) {do {try action();load()}catch{failure=error.localizedDescription}}
    private func load() {
        do {
            let owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
            goals=Dictionary(uniqueKeysWithValues:(owner.seasonGoals ?? []).map {($0.id,$0)})
            reviews=(owner.seasonReviews ?? []).filter {selectedYear == nil || goals[$0.goalID]?.year == selectedYear}.sorted {a,b in (goals[a.goalID]?.year ?? 0) < (goals[b.goalID]?.year ?? 0)};waiting=(owner.seasonGoals ?? []).filter {goal in (selectedYear == nil || goal.year == selectedYear) && goal.result != nil && !reviews.contains(where:{$0.goalID == goal.id})};failure=nil
        } catch {reviews=[];waiting=[];failure=error.localizedDescription}
    }
}
