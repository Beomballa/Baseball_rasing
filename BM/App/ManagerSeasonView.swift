import SwiftUI
import CryptoKit

enum ManagerSeasonTab: String, CaseIterable, Identifiable {
    case standings, batters, pitchers, schedule
    var id: String { rawValue }
    var title: String {
        switch self { case .standings: "순위"; case .batters: "타자"; case .pitchers: "투수"; case .schedule: "일정·결과" }
    }
}

struct ManagerSeasonNavigation {
    var tab: ManagerSeasonTab = .standings
    var teamID: String?
    var playerID: UUID?
    var scrollAnchor: String?
}

/// A read-only projection. Match commands remain in the separate existing game screen.
@MainActor struct ManagerSeasonView: View {
    let career: ManagerCareer
    let onReload: () throws -> ManagerWorld
    let onOpenFixture: (UUID) -> Void
    let onClose: () -> Void
    @Binding var navigation: ManagerSeasonNavigation
    @State private var world: ManagerWorld
    @State private var snapshot: ManagerSeasonSnapshot?
    @State private var failure: String?
    @State private var choosingTeam = false
    @State private var selectedClub: ClubRoute?
    @State private var worldFingerprint = ""
    @State private var rngFingerprint = ""
    @AccessibilityFocusState private var focused: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var tableRowHeight: CGFloat = 112
    @ScaledMetric(relativeTo: .footnote) private var tableHeaderHeight: CGFloat = 54
    @ScaledMetric(relativeTo: .body) private var tableNumberWidth: CGFloat = 76
    private let panel = Color(hex: 0x17364a)
    private let gold = Color(hex: 0xecc86e)
    private let ink = Color(hex: 0xf4edda)
    private let canvas = Color(hex: 0x102e42)
    private let rule = Color(hex: 0x466476)
    private var teamID: String { navigation.teamID ?? career.teamID }
    private struct ClubRoute: Identifiable { let id: String }

    init(career: ManagerCareer, initialWorld: ManagerWorld, navigation: Binding<ManagerSeasonNavigation>,
         onReload: @escaping () throws -> ManagerWorld, onOpenFixture: @escaping (UUID) -> Void,
         onClose: @escaping () -> Void) {
        self.career = career; self.onReload = onReload; self.onOpenFixture = onOpenFixture; self.onClose = onClose
        _navigation = navigation; _world = State(initialValue: initialWorld)
    }

    var body: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                header(width: viewport.size.width)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if let failure { Text(failure).managementFont(.body).padding(12).background(panel).accessibilityIdentifier("managerSeasonError") }
                            if let snapshot {
                                coverage(snapshot)
                                tabs
                                if navigation.tab != .standings { teamFilter }
                                switch navigation.tab {
                                case .standings: standings(snapshot, width: viewport.size.width)
                                case .batters: batters(snapshot, width: viewport.size.width)
                                case .pitchers: pitchers(snapshot, width: viewport.size.width)
                                case .schedule: schedule(width: viewport.size.width)
                                }
                            } else if failure == nil { ProgressView("시즌 기록 확인 중").padding(16) }
                        }.padding(viewport.size.width < 350 ? 12 : 16)
                            .frame(width: viewport.size.width, alignment: .leading)
                    }.frame(width: viewport.size.width).accessibilityIdentifier("managerSeasonScroll")
                        .task {
                            rebuild()
                            await Task.yield()
                            if let anchor = navigation.scrollAnchor { proxy.scrollTo(anchor, anchor: .top) }
                        }
                        .onChange(of: navigation.playerID) { _, selected in
                            if let selected {
                                let anchor = "season-detail-" + selected.uuidString
                                navigation.scrollAnchor = anchor
                                Task { @MainActor in await Task.yield(); proxy.scrollTo(anchor, anchor: .top); focused = "player-detail" }
                            }
                        }
                        .onChange(of: navigation.tab) { _, _ in proxy.scrollTo("season-tabs", anchor: .top) }
                }
            }.frame(width: viewport.size.width, height: viewport.size.height)
        }
        .foregroundStyle(ink).tint(gold).preferredColorScheme(.dark)
        .background(canvas.ignoresSafeArea())
        .sheet(isPresented: $choosingTeam) { teamPicker }
        .sheet(item: $selectedClub) { route in clubDetail(route.id) }
    }

    private func header(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(String(world.seasonYear)) 시즌 기록").managementFont(.screenTitle).foregroundStyle(gold)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerSeasonHeading")
            HStack(alignment: .top, spacing: 8) {
                Button("감독실", action: onClose).buttonStyle(ManagementButtonStyle(variant: .secondary))
                    .accessibilityIdentifier("managerSeasonReturn")
                Button("새로고침", action: refresh).buttonStyle(ManagementButtonStyle(variant: .secondary))
                    .accessibilityIdentifier("managerSeasonRefresh")
            }
        }.padding(12).frame(width: width).background(canvas)
            .overlay(alignment: .bottom) { Rectangle().fill(rule).frame(height: 1) }
    }

    private func coverage(_ snapshot: ManagerSeasonSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("진행일 \(snapshot.gameDate)").managementFont(.label).accessibilityIdentifier("managerSeasonIdentity")
                .accessibilityValue(qaValue(identity(snapshot)))
            Text("수집 \(snapshot.completedMatchCount)경기 · 과거 미수집 \(snapshot.missingPastFixtureCount)경기")
                .managementFont(.sectionTitle).foregroundStyle(gold).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerSeasonCoverage")
            Text(coverageText(snapshot)).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerSeasonCoverageState")
            Text("관리 구단 예정 \(world.controlledFixtures.count)경기 · 리그 예정 \(snapshot.totalFixtureCount)경기")
                .managementFont(.helper).accessibilityIdentifier("managerSeasonCount")
            Text("완료 결과만 집계합니다. 진행 중 경기의 중간 성적과 미래 성적은 포함하지 않습니다.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private var tabs: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(ManagerSeasonTab.allCases) { tab in
                Button(tab.title) {
                    navigation.tab = tab; navigation.playerID = nil; navigation.scrollAnchor = nil
                }.buttonStyle(ManagementButtonStyle(variant: .secondary, selected: navigation.tab == tab))
                    .accessibilityAddTraits(navigation.tab == tab ? [.isSelected] : [])
                    .accessibilityIdentifier("managerSeasonTab-" + tab.rawValue)
            }
        }.id("season-tabs")
    }

    private var teamFilter: some View {
        VStack(alignment: .leading, spacing: 8) {
            ClubFileHeader(name: clubName(teamID), subtitle: teamID == career.teamID ? "내 구단 · 선택한 구단" : "선택한 구단")
                .accessibilityElement(children: .combine).accessibilityIdentifier("managerSeasonSelectedClub")
                .accessibilityValue(qaValue(json(clubValues(teamID))))
            Button { choosingTeam = true } label: {
                HStack(spacing: 10) {
                    clubBadge(teamID, size: 32)
                    Text("구단 · " + clubName(teamID)).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "checkmark.square.fill").accessibilityHidden(true)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerSeasonTeamFilter")
                .accessibilityValue(qaValue(teamID))
                .accessibilityAddTraits(.isSelected)
            if navigation.tab == .batters || navigation.tab == .pitchers {
                Text("등번호와 등록 순서로 표시합니다. 순위 경쟁이나 자격 기준을 적용하지 않습니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(12).background(panel)
    }

    private var teamPicker: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(world.rules.teamIDs, id: \.self) { id in
                        Button {
                            navigation.teamID = id; navigation.playerID = nil; navigation.scrollAnchor = nil; choosingTeam = false
                        } label: {
                            HStack(spacing: 10) {
                                clubBadge(id, size: 32)
                                Text(clubName(id)).frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: teamID == id ? "checkmark.square.fill" : "square").accessibilityHidden(true)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(ManagementButtonStyle(variant: .secondary, selected: teamID == id))
                            .accessibilityIdentifier("managerSeasonTeam-" + id)
                            .accessibilityValue(qaValue(json(clubValues(id))))
                            .accessibilityAddTraits(teamID == id ? [.isSelected] : [])
                    }
                }.padding(16)
            }.background(panel).accessibilityIdentifier("managerSeasonTeamScroll")
                .navigationTitle("구단 선택")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { choosingTeam = false }.accessibilityIdentifier("managerSeasonTeamFilterClose") } }
        }.tint(gold).preferredColorScheme(.dark)
    }

    private func standings(_ snapshot: ManagerSeasonSnapshot, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader(snapshot.hasIncompleteCoverage ? "수집분 잠정 순위" : "구단 순위") {
                Text("승률 → 최초 동률 집단 맞대결 승률 1회 → 득실차. 끝까지 같으면 공동 순위입니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                Text("구단 이름은 고정하고 수치 영역을 좌우로 넘겨 확인합니다. 구단을 누르면 설명과 기록 기준을 확인할 수 있습니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    tableIdentityHeading("순위 · 구단")
                    ForEach(snapshot.standings, id: \.teamID) { row in standingIdentity(row, snapshot: snapshot) }
                }.frame(width: tableIdentityWidth(width))
                ScrollView(.horizontal) {
                    VStack(spacing: 0) {
                        numberStrip(["경기", "승", "무", "패", "승률", "득점", "실점", "득실차"], header: true)
                        ForEach(snapshot.standings, id: \.teamID) { row in
                            numberStrip(standingNumbers(row, snapshot: snapshot))
                                .background(row.teamID == career.teamID ? Color(hex: 0x21493e) : canvas)
                        }
                    }
                }.frame(height: tableHeaderHeight + CGFloat(snapshot.standings.count) * tableRowHeight)
                    .accessibilityIdentifier("managerSeasonStandingNumbers")
            }
            if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage {
                Text("확인된 경기 결과 없음 · 과거 미수집 · 승무패와 득실 확인 없음")
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func standingIdentity(_ row: ManagerSeasonStanding, snapshot: ManagerSeasonSnapshot) -> some View {
        Button { selectedClub = ClubRoute(id: row.teamID) } label: {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(rankText(row, snapshot: snapshot)).managementFont(.label).foregroundStyle(gold)
                        standingClub(row.teamID)
                    }
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        Text(rankText(row, snapshot: snapshot)).managementFont(.label).foregroundStyle(gold)
                            .frame(width: 48, alignment: .leading)
                        standingClub(row.teamID)
                    }
                }
            }.padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: tableRowHeight).contentShape(Rectangle())
                .background(row.teamID == career.teamID ? Color(hex: 0x21493e) : canvas)
                .overlay(alignment: .bottom) { Rectangle().fill(rule).frame(height: 1) }
                .overlay(alignment: .leading) {
                    if row.teamID == career.teamID { Rectangle().fill(gold).frame(width: 3) }
                }
        }.buttonStyle(.plain)

            .accessibilityLabel(standingDescription(row, snapshot: snapshot))
            .accessibilityIdentifier("managerSeasonStanding-" + row.teamID)
            .accessibilityValue(qaValue(json(standingValues(row))))
    }

    private func standingClub(_ id: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            clubBadge(id, size: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(clubName(id)).managementFont(.label).fixedSize(horizontal: false, vertical: true)
                if id == career.teamID { Text("내 구단").managementFont(.helper).foregroundStyle(gold) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rankText(_ row: ManagerSeasonStanding, snapshot: ManagerSeasonSnapshot) -> String {
        guard let rank = row.rank else { return "미정" }
        return (snapshot.standings.filter { $0.rank == rank }.count > 1 ? "공동 " : "") + "\(rank)위"
    }

    private func standingNumbers(_ row: ManagerSeasonStanding, snapshot: ManagerSeasonSnapshot) -> [String] {
        if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage { return Array(repeating: "—", count: 8) }
        return [String(row.games), String(row.wins), String(row.draws), String(row.losses),
                row.winningPercentage.map { String(format: "%.3f", $0) } ?? "미정",
                String(row.runsFor), String(row.runsAgainst), String(row.runDifference)]
    }

    private func standingDescription(_ row: ManagerSeasonStanding, snapshot: ManagerSeasonSnapshot) -> String {
        let identity = rankText(row, snapshot: snapshot) + " · " + clubName(row.teamID)
        if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage { return identity + " · 확인된 경기 결과 없음 · 과거 미수집" }
        return identity + " · 경기 \(row.games) · 승 \(row.wins) · 무 \(row.draws) · 패 \(row.losses) · "
            + winningPercentage(row, snapshot: snapshot) + " · 득점 \(row.runsFor) · 실점 \(row.runsAgainst) · 득실차 \(row.runDifference) · 구단 설명 보기"
    }

    private func statGrid(_ values: [(String, String)]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .trailing), count: typeSize.isAccessibilitySize ? 2 : 3), spacing: 12) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                VStack(alignment: .trailing, spacing: 6) {
                    Text(value.0).managementFont(.helper)
                    Text(value.1).managementFont(.body).monospacedDigit()
                }.frame(maxWidth: .infinity, alignment: .trailing).padding(10)
                    .overlay(Rectangle().strokeBorder(rule, lineWidth: 1)).accessibilityElement(children: .combine)
            }
        }
    }

    private func clubDetail(_ id: String) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(clubName(id)).managementFont(.screenTitle).foregroundStyle(gold)
                        .accessibilityIdentifier("managerSeasonClubDetail").accessibilityAddTraits(.isHeader)
                        .accessibilityValue(qaValue(json(clubValues(id))))
                    ManagerInfoClubSummary(teamID: id)
                    if let snapshot, let row = snapshot.standings.first(where: { $0.teamID == id }) {
                        heading("\(String(world.seasonYear)) 시즌 기록")
                        if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage {
                            Text("확인된 경기 결과가 없어 승무패와 득실을 확인할 수 없습니다.").managementFont(.body)
                        } else {
                            statGrid([("순위", rankText(row, snapshot: snapshot)), ("경기", String(row.games)),
                                      ("승", String(row.wins)), ("무", String(row.draws)), ("패", String(row.losses)),
                                      ("승률", row.winningPercentage.map { String(format: "%.3f", $0) } ?? "미정"),
                                      ("득점", String(row.runsFor)), ("실점", String(row.runsAgainst)), ("득실차", String(row.runDifference))])
                        }
                        Text(coverageText(snapshot)).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                    }
                    heading("순위 산정 기준")
                    Text("승률은 승 ÷ (승+패)입니다. 최초 동률 집단의 맞대결 승률을 한 번 비교하고, 한 팀이라도 맞대결 승패가 없으면 그 집단은 득실차를 비교합니다. 끝까지 같으면 공동 순위입니다.")
                        .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                    Text("구단 이름·마크·모티프는 기존 구단 정보이며, 성적은 저장된 완료 경기의 집계입니다. 전력 전망·예산·우승후보 평가는 아직 표시하지 않습니다.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                }.padding(16)
            }.background(canvas).accessibilityIdentifier("managerSeasonClubScroll")
                .navigationTitle("구단 정보")
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { selectedClub = nil }.accessibilityIdentifier("managerSeasonClubClose")
                } }
        }.tint(gold).foregroundStyle(ink).preferredColorScheme(.dark)
    }

    private var tableInstruction: some View {
        Text("이름은 고정하고 수치 영역을 좌우로 넘겨 확인합니다. 선수를 누르면 능력·기록·근거 경기를 확인할 수 있습니다.")
            .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
    }

    private func tableIdentityWidth(_ viewportWidth: CGFloat) -> CGFloat {
        let contentWidth = viewportWidth - (viewportWidth < 350 ? 24 : 32)
        return min(typeSize.isAccessibilitySize ? 248 : 224, max(176, contentWidth * 0.62))
    }

    private func tableIdentityHeading(_ text: String) -> some View {
        Text(text).managementFont(.helper).foregroundStyle(Color(hex: 0xb8cbd5))
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10)
            .frame(height: tableHeaderHeight)
            .overlay(alignment: .bottom) { Rectangle().fill(rule).frame(height: 2) }
    }

    private func numberStrip(_ values: [String], header: Bool = false) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Text(value).managementFont(header ? .helper : .body).monospacedDigit()
                    .foregroundStyle(header ? Color(hex: 0xb8cbd5) : ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: tableNumberWidth, alignment: .trailing).padding(.horizontal, 8)
            }
        }.frame(height: header ? tableHeaderHeight : tableRowHeight)
            .overlay(alignment: .bottom) { Rectangle().fill(rule).frame(height: header ? 2 : 1) }
            .accessibilityHidden(true)
    }

    private func batters(_ snapshot: ManagerSeasonSnapshot, width: CGFloat) -> some View {
        let records = snapshot.batters.filter { $0.player.teamID == teamID }
        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader(clubName(teamID) + " 타자 기록") {
                Text("G 출전 · PA 타석 · AB 타수 · H 안타 · HR 홈런 · RBI 타점 · R 득점 · BB 볼넷 · K 삼진 · AVG 타율")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                tableInstruction
            }
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    tableIdentityHeading("선수 · 주포지션")
                    ForEach(records, id: \.player.id) { record in
                        playerIdentityButton(record.player, games: record.games, snapshot: snapshot, values: batterValues(record), brief: average(record.counts))
                    }
                }.frame(width: tableIdentityWidth(width))
                ScrollView(.horizontal) {
                    VStack(spacing: 0) {
                        numberStrip(["G", "PA", "AB", "H", "HR", "RBI", "R", "BB", "K", "AVG"], header: true)
                        ForEach(records, id: \.player.id) { record in
                            numberStrip(batterNumbers(record, snapshot: snapshot))
                                .background(navigation.playerID == record.player.id ? panel : canvas)
                        }
                    }
                }.frame(height: tableHeaderHeight + CGFloat(records.count) * tableRowHeight)
                    .accessibilityIdentifier("managerSeasonBatterNumbers")
            }
            ForEach(records, id: \.player.id) { record in
                if navigation.playerID == record.player.id {
                    playerDetail(record.player, games: record.games, fixtures: record.contributingFixtureIDs,
                                 values: batterValues(record), snapshot: snapshot, width: width) {
                        batterCounts(record.counts, games: record.games)
                    }
                }
            }
        }
    }

    private func batterNumbers(_ record: ManagerSeasonBatterRecord, snapshot: ManagerSeasonSnapshot) -> [String] {
        if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage { return Array(repeating: "—", count: 10) }
        let c = record.counts
        return [String(record.games), String(c.plateAppearances), String(c.atBats), String(c.hits), String(c.homeRuns),
                String(c.rbi), String(c.runs), String(c.walks), String(c.strikeouts), c.average.map { String(format: "%.3f", $0) } ?? "미집계"]
    }

    private func pitchers(_ snapshot: ManagerSeasonSnapshot, width: CGFloat) -> some View {
        let records = snapshot.pitchers.filter { $0.player.teamID == teamID }
        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader(clubName(teamID) + " 투수 기록") {
                Text("G 등판 · IP 이닝 · PIT 투구 수 · BF 상대 타자 · H 피안타 · BB 볼넷 · K 탈삼진 · R 실점")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                Text("자책점(ER)·평균자책점(ERA)·승(W)·패(L)·세이브(SV)는 미집계입니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                tableInstruction
            }
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    tableIdentityHeading("선수 · 주포지션")
                    ForEach(records, id: \.player.id) { record in
                        playerIdentityButton(record.player, games: record.games, snapshot: snapshot, values: pitcherValues(record), brief: "IP " + record.counts.innings)
                    }
                }.frame(width: tableIdentityWidth(width))
                ScrollView(.horizontal) {
                    VStack(spacing: 0) {
                        numberStrip(["G", "IP", "PIT", "BF", "H", "BB", "K", "R"], header: true)
                        ForEach(records, id: \.player.id) { record in
                            numberStrip(pitcherNumbers(record, snapshot: snapshot))
                                .background(navigation.playerID == record.player.id ? panel : canvas)
                        }
                    }
                }.frame(height: tableHeaderHeight + CGFloat(records.count) * tableRowHeight)
                    .accessibilityIdentifier("managerSeasonPitcherNumbers")
            }
            ForEach(records, id: \.player.id) { record in
                if navigation.playerID == record.player.id {
                    playerDetail(record.player, games: record.games, fixtures: record.contributingFixtureIDs,
                                 values: pitcherValues(record), snapshot: snapshot, width: width) {
                        pitcherCounts(record.counts, games: record.games)
                    }
                }
            }
        }
    }

    private func pitcherNumbers(_ record: ManagerSeasonPitcherRecord, snapshot: ManagerSeasonSnapshot) -> [String] {
        if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage { return Array(repeating: "—", count: 8) }
        let c = record.counts
        return [String(record.games), c.innings, String(c.pitches), String(c.battersFaced), String(c.hits), String(c.walks), String(c.strikeouts), String(c.runsAllowed)]
    }

    private func playerIdentityButton(_ player: ManagerWorldPlayer, games: Int, snapshot: ManagerSeasonSnapshot,
                                      values: [String: String], brief: String) -> some View {
        Button { select(player.id) } label: {
            ManagerInfoPlayerIdentity(player: player, gameDate: world.gameDate)
                .padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: tableRowHeight).contentShape(Rectangle())
                .background(navigation.playerID == player.id ? panel : canvas)
                .overlay(alignment: .bottom) { Rectangle().fill(rule).frame(height: 1) }
        }.buttonStyle(.plain)

            .accessibilityLabel(playerName(player) + " · " + appearance(games, snapshot: snapshot)
                + (snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage ? " · 수치 확인 없음" : " · " + brief))
            .accessibilityIdentifier("managerSeasonPlayer-" + player.id.uuidString)
            .accessibilityValue(qaValue(json(values))).id("season-player-" + player.id.uuidString)
            .accessibilityAddTraits(navigation.playerID == player.id ? [.isSelected] : [])
            .accessibilityFocused($focused, equals: "player-" + player.id.uuidString)
    }

    private func playerDetail<Counts: View>(_ player: ManagerWorldPlayer, games: Int, fixtures: [UUID], values: [String: String],
                                           snapshot: ManagerSeasonSnapshot, width: CGFloat, @ViewBuilder counts: () -> Counts) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ManagerInfoPlayerIdentity(player: player, gameDate: world.gameDate)
            Text(playerName(player) + (snapshot.hasIncompleteCoverage ? " · 수집분 누적" : " · 시즌 누적")).managementFont(.sectionTitle).foregroundStyle(gold).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("managerSeasonPlayerDetail").accessibilityValue(qaValue(json(values)))
                .accessibilityFocused($focused, equals: "player-detail")
            Text(clubName(player.teamID) + " · " + appearance(games, snapshot: snapshot)).managementFont(.label)
            if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage {
                Text("확인된 완료 경기 결과가 없어 시즌 누적 수치를 확인할 수 없습니다.")
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            } else { counts() }
            ManagerInfoAbilityPanel(player: player)
            heading("근거 경기")
            if fixtures.isEmpty {
                Text(snapshot.hasIncompleteCoverage ? "수집된 경기에서 출전을 확인하지 못했습니다. 과거 미수집 경기의 출전 여부는 알 수 없습니다." : "완료 경기 출전이 없습니다.")
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(fixtures, id: \.self) { id in
                if let fixture = world.fixtures.first(where: { $0.id == id }) { fixtureRow(fixture, evidence: true, width: width) }
            }
            Button("선수 기록 접기") { navigation.playerID = nil; focused = "player-" + player.id.uuidString }
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerSeasonClosePlayer")
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(panel)
            .id("season-detail-" + player.id.uuidString)
    }

    private func batterCounts(_ counts: MatchBattingCounts, games: Int) -> some View {
        statGrid([("G", String(games)), ("PA", String(counts.plateAppearances)), ("AB", String(counts.atBats)),
                  ("H", String(counts.hits)), ("HR", String(counts.homeRuns)), ("RBI", String(counts.rbi)),
                  ("R", String(counts.runs)), ("BB", String(counts.walks)), ("K", String(counts.strikeouts)),
                  ("AVG", counts.average.map { String(format: "%.3f", $0) } ?? "미집계")])
    }

    private func pitcherCounts(_ counts: MatchPitchingCounts, games: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            statGrid([("G", String(games)), ("IP", counts.innings), ("PIT", String(counts.pitches)),
                      ("BF", String(counts.battersFaced)), ("H", String(counts.hits)), ("BB", String(counts.walks)),
                      ("K", String(counts.strikeouts)), ("R", String(counts.runsAllowed))])
            Text("ER·ERA·W·L·SV 미집계").managementFont(.body).fixedSize(horizontal: false, vertical: true)
            Text("IP는 총아웃을 이닝과 남은 아웃으로 표시합니다. 0.1이닝은 1아웃입니다.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func schedule(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(clubName(teamID) + " 일정·결과") {
                Text("완료 경기는 결과를 조회합니다. 진행 중 경기는 별도 경기 화면에서 명시적으로 이어갑니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(world.fixtures.filter { $0.includes(teamID) }) { fixture in fixtureRow(fixture, evidence: false, width: width) }
        }
    }

    private func fixtureRow(_ fixture: ManagerWorldFixture, evidence: Bool, width: CGFloat) -> some View {
        let anchor = (evidence ? "season-evidence-" : "season-fixture-") + fixture.id.uuidString
        let game = world.play?.match(fixtureID: fixture.id)?.game
        return VStack(alignment: .leading, spacing: 8) {
            Text(fixture.date)
                .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerSeasonMatchup-" + fixture.id.uuidString)
                .accessibilityValue(qaValue(json(matchupValues(fixture, game: game))))
            fixtureMatchup(fixture, game: game, width: width)
            if let game {
                if game.complete {
                    Button("결과 보기 · 원정 \(game.awayScore) : 홈 \(game.homeScore)") { openFixture(fixture.id, anchor: anchor) }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerSeasonFixture-" + fixture.id.uuidString)
                        .accessibilityValue(qaValue("complete"))
                } else {
                    Text("진행 중 · 시즌 누적에서 제외").managementFont(.label)
                    Button("경기 화면에서 이어하기") { openFixture(fixture.id, anchor: anchor) }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerSeasonFixture-" + fixture.id.uuidString)
                        .accessibilityValue(qaValue("active"))
                }
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel).id(anchor)
    }

    @ViewBuilder private func fixtureMatchup(_ fixture: ManagerWorldFixture, game: ManagerMatchGame?, width: CGFloat) -> some View {
        let completed = game.flatMap { $0.complete ? $0 : nil }
        if typeSize.isAccessibilitySize || width < 360 {
            VStack(spacing: 12) {
                fixtureTeamLine(fixture.awayID, role: "원정", value: completed.map { String($0.awayScore) } ?? fixtureStatus(fixture, game: game))
                fixtureTeamLine(fixture.homeID, role: "홈", value: completed.map { String($0.homeScore) })
            }
        } else {
            HStack(alignment: .center, spacing: 10) {
                fixtureTeam(fixture.awayID, role: "원정")
                VStack(spacing: 6) {
                    Text(fixtureStatus(fixture, game: game)).managementFont(.helper).foregroundStyle(gold)
                    if let game, game.complete {
                        Text("\(game.awayScore) : \(game.homeScore)").managementFont(.sectionTitle).monospacedDigit().foregroundStyle(gold)
                    }
                }.fixedSize(horizontal: false, vertical: true)
                fixtureTeam(fixture.homeID, role: "홈")
            }
        }
    }

    private func fixtureTeam(_ id: String, role: String) -> some View {
        VStack(spacing: 6) {
            clubBadge(id, size: 32)
            Text(role).managementFont(.helper).foregroundStyle(gold)
            Text(clubName(id)).managementFont(.label).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity)
    }

    private func fixtureTeamLine(_ id: String, role: String, value: String?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            clubBadge(id, size: 32)
            VStack(alignment: .leading, spacing: 6) {
                Text(role).managementFont(.helper).foregroundStyle(gold)
                Text(clubName(id)).managementFont(.label).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let value { Text(value).managementFont(.sectionTitle).monospacedDigit().foregroundStyle(gold).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func fixtureStatus(_ fixture: ManagerWorldFixture, game: ManagerMatchGame?) -> String {
        if let game { return game.complete ? "완료" : "진행 중" }
        return fixture.date < world.gameDate ? "과거 미수집" : fixture.date == world.gameDate ? "미진행" : "예정"
    }

    @ViewBuilder private func clubBadge(_ id: String, size: CGFloat) -> some View {
        if let club = ClubIdentity.resolve(teamID: id) { ClubBadge(name: club.name, size: size) }
    }

    private func select(_ id: UUID) { navigation.playerID = navigation.playerID == id ? nil : id }
    private func openFixture(_ id: UUID, anchor: String) { navigation.scrollAnchor = anchor; onOpenFixture(id) }
    private func rebuild() {
        do { snapshot = try ManagerSeasonRecords.snapshot(in: world); cacheIdentity(); failure = nil }
        catch { failure = "시즌 기록 조회 실패\n" + error.localizedDescription }
    }
    private func refresh() {
        do {
            let loaded = try onReload(), records = try ManagerSeasonRecords.snapshot(in: loaded)
            world = loaded; snapshot = records; cacheIdentity(); failure = nil
        } catch { failure = "시즌 기록 새로고침 실패\n" + error.localizedDescription }
    }

    private func coverageText(_ snapshot: ManagerSeasonSnapshot) -> String {
        if snapshot.hasIncompleteCoverage {
            return snapshot.completedMatchCount == 0 ? "과거 기록 확인 없음. 미수집 경기의 성적을 0으로 추정하지 않습니다." : "수집분 잠정 기록입니다. 과거 미수집 경기의 성적은 포함하지 않습니다."
        }
        return snapshot.completedMatchCount == 0 ? "아직 완료 경기가 없습니다. 정상 0출전과 미집계 비율을 구분합니다." : "확인된 완료 경기의 누적 기록입니다."
    }
    private func appearance(_ games: Int, snapshot: ManagerSeasonSnapshot) -> String {
        if snapshot.hasIncompleteCoverage { return games == 0 ? "수집분 출전 확인 없음 · 과거 미수집" : "수집분 출전 \(games)경기 · 잠정" }
        return games == 0 ? "출전 0경기 · 아직 출전 없음" : "출전 \(games)경기"
    }
    private func winningPercentage(_ row: ManagerSeasonStanding, snapshot: ManagerSeasonSnapshot) -> String {
        if let percentage = row.winningPercentage { return "승률 " + String(format: "%.3f", percentage) }
        if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage { return "승률 미정 · 과거 결과 확인 필요" }
        if row.games == 0 { return snapshot.hasIncompleteCoverage ? "승률 미정 · 수집분 승패 기록 없음" : "승률 미정 · 승패 기록 없음" }
        return snapshot.hasIncompleteCoverage ? "승률 미정 · 수집분은 무승부만 기록됨" : "승률 미정 · 무승부만 기록됨"
    }
    private func average(_ counts: MatchBattingCounts) -> String { counts.average.map { "AVG " + String(format: "%.3f", $0) } ?? "AVG 미집계 · AB 0" }
    private func batterValues(_ row: ManagerSeasonBatterRecord) -> [String: String] {
        ["playerID": row.player.id.uuidString, "teamID": row.player.teamID, "role": "batter", "number": String(row.player.number), "G": String(row.games),
         "PA": String(row.counts.plateAppearances), "AB": String(row.counts.atBats), "H": String(row.counts.hits), "HR": String(row.counts.homeRuns),
         "RBI": String(row.counts.rbi), "R": String(row.counts.runs), "BB": String(row.counts.walks), "K": String(row.counts.strikeouts),
         "AVG": row.counts.average.map(String.init(describing:)) ?? "", "fixtureIDs": row.contributingFixtureIDs.map(\.uuidString).joined(separator: ",")]
    }
    private func pitcherValues(_ row: ManagerSeasonPitcherRecord) -> [String: String] {
        ["playerID": row.player.id.uuidString, "teamID": row.player.teamID, "role": "pitcher", "number": String(row.player.number), "G": String(row.games),
         "IP": row.counts.innings, "outs": String(row.counts.outs), "pitches": String(row.counts.pitches), "BF": String(row.counts.battersFaced),
         "H": String(row.counts.hits), "BB": String(row.counts.walks), "K": String(row.counts.strikeouts), "R": String(row.counts.runsAllowed),
         "ER": "", "ERA": "", "W": "", "L": "", "SV": "", "fixtureIDs": row.contributingFixtureIDs.map(\.uuidString).joined(separator: ",")]
    }
    private func clubValues(_ id: String) -> [String: String] {
        let club = ClubIdentity.resolve(teamID: id)
        return ["teamID": id, "name": club?.name ?? id, "asset": club?.asset ?? "", "league": club?.league.rawValue ?? "", "own": String(id == career.teamID)]
    }
    private func standingValues(_ row: ManagerSeasonStanding) -> [String: String] {
        var values = clubValues(row.teamID)
        values["rank"] = row.rank.map { String($0) } ?? ""
        values["G"] = String(row.games)
        values["W"] = String(row.wins)
        values["D"] = String(row.draws)
        values["L"] = String(row.losses)
        values["RF"] = String(row.runsFor)
        values["RA"] = String(row.runsAgainst)
        values["PCT"] = row.winningPercentage.map { String($0) } ?? ""
        values["fixtureIDs"] = row.contributingFixtureIDs.map(\.uuidString).joined(separator: ",")
        return values
    }
    private func matchupValues(_ fixture: ManagerWorldFixture, game: ManagerMatchGame?) -> [String: String] {
        let completed = game.flatMap { $0.complete ? $0 : nil }
        return ["fixtureID": fixture.id.uuidString, "date": fixture.date, "awayID": fixture.awayID, "homeID": fixture.homeID,
            "awayAsset": ClubIdentity.resolve(teamID: fixture.awayID)?.asset ?? "", "homeAsset": ClubIdentity.resolve(teamID: fixture.homeID)?.asset ?? "",
            "awayScore": completed.map { String($0.awayScore) } ?? "", "homeScore": completed.map { String($0.homeScore) } ?? "",
            "state": game.map { $0.complete ? "complete" : "active" } ?? (fixture.date < world.gameDate ? "pastMissing" : fixture.date == world.gameDate ? "todayPending" : "scheduled")]
    }
    private func identity(_ snapshot: ManagerSeasonSnapshot) -> String {
        var values = ["worldID": snapshot.worldID.uuidString, "revision": String(world.revision), "gameDate": snapshot.gameDate,
            "completed": String(snapshot.completedMatchCount), "missing": String(snapshot.missingPastFixtureCount), "total": String(snapshot.totalFixtureCount),
            "partial": String(snapshot.hasIncompleteCoverage), "tab": navigation.tab.rawValue, "teamID": teamID,
            "playerID": navigation.playerID?.uuidString ?? "", "worldFingerprint": worldFingerprint, "rngFingerprint": rngFingerprint,
            "selectedTeamAsset": ClubIdentity.resolve(teamID: teamID)?.asset ?? ""]
        if let id = navigation.playerID {
            if let batter = snapshot.batters.first(where: { $0.player.id == id }) { values.merge(batterValues(batter)) { _, new in new } }
            if let pitcher = snapshot.pitchers.first(where: { $0.player.id == id }) { values.merge(pitcherValues(pitcher)) { _, new in new } }
        }
        return json(values)
    }
    private func cacheIdentity() {
        #if DEBUG
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", ProcessInfo.processInfo.arguments.contains("-app-entry-verification") else { return }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        worldFingerprint = (try? encoder.encode(world)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? ""
        rngFingerprint = world.play?.matches.map { $0.game.fixture.id.uuidString + ":" + String($0.game.rngState) + ":" + String($0.game.events.count) }.joined(separator: ",") ?? ""
        #endif
    }
    private func json(_ values: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    private func sectionHeader<Description: View>(_ title: String, @ViewBuilder description: () -> Description) -> some View {
        VStack(alignment: .leading, spacing: 8) { heading(title); description() }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }
    private func heading(_ text: String) -> some View { Text(text).managementFont(.sectionTitle).foregroundStyle(gold).accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true) }
    private func playerName(_ player: ManagerWorldPlayer) -> String { "#\(player.number) \(player.name) · " + (player.role == .pitcher ? "투수" : FieldPosition(rawValue: player.position)?.label ?? player.position) }
    private func clubName(_ id: String) -> String { ClubIdentity.resolve(teamID: id)?.name ?? id }
    private func qaValue(_ value: String) -> String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", ProcessInfo.processInfo.arguments.contains("-app-entry-verification") { return value }
        #endif
        return ""
    }
}
