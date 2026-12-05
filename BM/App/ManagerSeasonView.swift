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
    @State private var worldFingerprint = ""
    @State private var rngFingerprint = ""
    @AccessibilityFocusState private var focused: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    private let panel = Color(hex: 0x17334e)
    private let gold = Color(hex: 0xffda89)
    private let ink = Color(hex: 0xfff4dc)
    private var teamID: String { navigation.teamID ?? career.teamID }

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
                                case .standings: standings(snapshot)
                                case .batters: batters(snapshot)
                                case .pitchers: pitchers(snapshot)
                                case .schedule: schedule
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
        .background {
            GeometryReader { viewport in
                Image("EntryLocker").resizable().interpolation(.none).scaledToFill()
                    .frame(width: viewport.size.width, height: viewport.size.height).clipped()
            }.ignoresSafeArea()
        }.background(Color(hex: 0x251b16))
        .sheet(isPresented: $choosingTeam) { teamPicker }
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
        }.padding(12).frame(width: width).background(Color(hex: 0x2d2018))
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
            Button("구단 · " + clubName(teamID)) { choosingTeam = true }
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerSeasonTeamFilter")
                .accessibilityValue(qaValue(teamID))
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
                        Button(clubName(id)) {
                            navigation.teamID = id; navigation.playerID = nil; navigation.scrollAnchor = nil; choosingTeam = false
                        }.buttonStyle(ManagementButtonStyle(variant: .secondary, selected: teamID == id))
                            .accessibilityIdentifier("managerSeasonTeam-" + id)
                            .accessibilityAddTraits(teamID == id ? [.isSelected] : [])
                    }
                }.padding(16)
            }.background(panel).accessibilityIdentifier("managerSeasonTeamScroll")
                .navigationTitle("구단 선택")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { choosingTeam = false }.accessibilityIdentifier("managerSeasonTeamFilterClose") } }
        }.tint(gold).preferredColorScheme(.dark)
    }

    private func standings(_ snapshot: ManagerSeasonSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(snapshot.hasIncompleteCoverage ? "수집분 잠정 순위" : "구단 순위") {
                Text("승률 → 최초 동률 집단 맞대결 승률 1회 → 득실차. 끝까지 같으면 공동 순위입니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(snapshot.standings, id: \.teamID) { row in
                let joint = row.rank.map { rank in snapshot.standings.filter { $0.rank == rank }.count > 1 } ?? false
                VStack(alignment: .leading, spacing: 8) {
                    Text((row.rank.map { (joint ? "공동 " : "") + "\($0)위" } ?? "순위 미정") + " · " + clubName(row.teamID))
                        .managementFont(.sectionTitle).foregroundStyle(gold)
                    if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage {
                        Text("확인된 경기 결과 없음").managementFont(.body)
                        Text("과거 미수집 · 승무패와 득실 확인 없음").managementFont(.label)
                    } else {
                        Text("G \(row.games) · W \(row.wins) · D \(row.draws) · L \(row.losses)").managementFont(.body)
                        Text("득점 \(row.runsFor) · 실점 \(row.runsAgainst) · 득실차 \(row.runDifference)").managementFont(.body)
                    }
                    Text(winningPercentage(row, snapshot: snapshot)).managementFont(.label)
                }.fixedSize(horizontal: false, vertical: true).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("managerSeasonStanding-" + row.teamID)
                    .accessibilityValue(qaValue(json(["teamID": row.teamID, "rank": row.rank.map(String.init) ?? "", "G": String(row.games),
                        "W": String(row.wins), "D": String(row.draws), "L": String(row.losses), "RF": String(row.runsFor),
                        "RA": String(row.runsAgainst), "PCT": row.winningPercentage.map(String.init(describing:)) ?? "",
                        "fixtureIDs": row.contributingFixtureIDs.map(\.uuidString).joined(separator: ",")])))
            }
        }
    }

    private func batters(_ snapshot: ManagerSeasonSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(clubName(teamID) + " 타자 기록") {
                Text("선수를 선택하면 누적 전체 기록과 근거 경기를 확인할 수 있습니다.").managementFont(.helper)
                Text("G 출전 · PA 타석 · AB 타수 · H 안타 · HR 홈런 · RBI 타점 · R 득점 · BB 볼넷 · K 삼진 · AVG 타율")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(snapshot.batters.filter { $0.player.teamID == teamID }, id: \.player.id) { record in
                Button { select(record.player.id) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(playerName(record.player)).managementFont(.sectionTitle)
                        Text(appearance(record.games, snapshot: snapshot)).managementFont(.label)
                        if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage {
                            Text("타격 수치 확인 없음 · AVG 미집계").managementFont(.body)
                        } else {
                            Text("PA \(record.counts.plateAppearances) · AB \(record.counts.atBats) · H \(record.counts.hits)").managementFont(.body)
                            Text(average(record.counts)).managementFont(.label)
                        }
                    }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(12).contentShape(Rectangle())
                }.buttonStyle(.plain).background(panel).overlay(Rectangle().strokeBorder(navigation.playerID == record.player.id ? gold : Color(hex: 0xbd9362), lineWidth: 1))
                    .accessibilityIdentifier("managerSeasonPlayer-" + record.player.id.uuidString)
                    .accessibilityValue(qaValue(json(batterValues(record)))).id("season-player-" + record.player.id.uuidString)
                    .accessibilityAddTraits(navigation.playerID == record.player.id ? [.isSelected] : [])
                    .accessibilityFocused($focused, equals: "player-" + record.player.id.uuidString)
                if navigation.playerID == record.player.id {
                    playerDetail(record.player, games: record.games, fixtures: record.contributingFixtureIDs,
                                 values: batterValues(record), snapshot: snapshot) {
                        batterCounts(record.counts, games: record.games)
                    }
                }
            }
        }
    }

    private func pitchers(_ snapshot: ManagerSeasonSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(clubName(teamID) + " 투수 기록") {
                Text("G 등판 · IP 이닝 · BF 상대 타자 · H 피안타 · BB 볼넷 · K 탈삼진 · R 실점")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                Text("자책점(ER)·평균자책점(ERA)·승(W)·패(L)·세이브(SV)는 미집계입니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(snapshot.pitchers.filter { $0.player.teamID == teamID }, id: \.player.id) { record in
                Button { select(record.player.id) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(playerName(record.player)).managementFont(.sectionTitle)
                        Text(appearance(record.games, snapshot: snapshot)).managementFont(.label)
                        if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage {
                            Text("투구 수치 확인 없음").managementFont(.body)
                        } else {
                            Text("IP \(record.counts.innings) · 투구 \(record.counts.pitches) · BF \(record.counts.battersFaced)").managementFont(.body)
                        }
                    }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(12).contentShape(Rectangle())
                }.buttonStyle(.plain).background(panel).overlay(Rectangle().strokeBorder(navigation.playerID == record.player.id ? gold : Color(hex: 0xbd9362), lineWidth: 1))
                    .accessibilityIdentifier("managerSeasonPlayer-" + record.player.id.uuidString)
                    .accessibilityValue(qaValue(json(pitcherValues(record)))).id("season-player-" + record.player.id.uuidString)
                    .accessibilityAddTraits(navigation.playerID == record.player.id ? [.isSelected] : [])
                    .accessibilityFocused($focused, equals: "player-" + record.player.id.uuidString)
                if navigation.playerID == record.player.id {
                    playerDetail(record.player, games: record.games, fixtures: record.contributingFixtureIDs,
                                 values: pitcherValues(record), snapshot: snapshot) {
                        pitcherCounts(record.counts, games: record.games)
                    }
                }
            }
        }
    }

    private func playerDetail<Counts: View>(_ player: ManagerWorldPlayer, games: Int, fixtures: [UUID], values: [String: String],
                                           snapshot: ManagerSeasonSnapshot, @ViewBuilder counts: () -> Counts) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(playerName(player) + (snapshot.hasIncompleteCoverage ? " · 수집분 누적" : " · 시즌 누적")).managementFont(.sectionTitle).foregroundStyle(gold).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("managerSeasonPlayerDetail").accessibilityValue(qaValue(json(values)))
                .accessibilityFocused($focused, equals: "player-detail")
            Text(clubName(player.teamID) + " · " + appearance(games, snapshot: snapshot)).managementFont(.label)
            if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage {
                Text("확인된 완료 경기 결과가 없어 시즌 누적 수치를 확인할 수 없습니다.")
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            } else { counts() }
            heading("근거 경기")
            if fixtures.isEmpty {
                Text(snapshot.hasIncompleteCoverage ? "수집된 경기에서 출전을 확인하지 못했습니다. 과거 미수집 경기의 출전 여부는 알 수 없습니다." : "완료 경기 출전이 없습니다.")
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(fixtures, id: \.self) { id in
                if let fixture = world.fixtures.first(where: { $0.id == id }) { fixtureRow(fixture, evidence: true) }
            }
            Button("선수 기록 접기") { navigation.playerID = nil; focused = "player-" + player.id.uuidString }
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerSeasonClosePlayer")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color(hex: 0x10394b))
            .id("season-detail-" + player.id.uuidString)
    }

    private func batterCounts(_ counts: MatchBattingCounts, games: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("G \(games) · PA \(counts.plateAppearances) · AB \(counts.atBats) · H \(counts.hits)")
            Text("HR \(counts.homeRuns) · RBI \(counts.rbi) · R \(counts.runs) · BB \(counts.walks) · K \(counts.strikeouts)")
            Text(average(counts))
        }.managementFont(.body).fixedSize(horizontal: false, vertical: true)
    }

    private func pitcherCounts(_ counts: MatchPitchingCounts, games: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("G \(games) · IP \(counts.innings) · 투구 \(counts.pitches) · BF \(counts.battersFaced)")
            Text("H \(counts.hits) · BB \(counts.walks) · K \(counts.strikeouts) · R \(counts.runsAllowed)")
            Text("ER·ERA·W·L·SV 미집계")
        }.managementFont(.body).fixedSize(horizontal: false, vertical: true)
    }

    private var schedule: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(clubName(teamID) + " 일정·결과") {
                Text("완료 경기는 결과를 조회합니다. 진행 중 경기는 별도 경기 화면에서 명시적으로 이어갑니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(world.fixtures.filter { $0.includes(teamID) }) { fixture in fixtureRow(fixture, evidence: false) }
        }
    }

    private func fixtureRow(_ fixture: ManagerWorldFixture, evidence: Bool) -> some View {
        let anchor = (evidence ? "season-evidence-" : "season-fixture-") + fixture.id.uuidString
        return VStack(alignment: .leading, spacing: 8) {
            Text(fixture.date + " · " + clubName(fixture.awayID) + "(원정) / " + clubName(fixture.homeID) + "(홈)")
                .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            if let game = world.play?.match(fixtureID: fixture.id)?.game {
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
            } else {
                Text(fixture.date < world.gameDate ? "과거 미수집" : fixture.date == world.gameDate ? "미진행" : "예정")
                    .managementFont(.label)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel).id(anchor)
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
    private func identity(_ snapshot: ManagerSeasonSnapshot) -> String {
        var values = ["worldID": snapshot.worldID.uuidString, "revision": String(world.revision), "gameDate": snapshot.gameDate,
            "completed": String(snapshot.completedMatchCount), "missing": String(snapshot.missingPastFixtureCount), "total": String(snapshot.totalFixtureCount),
            "partial": String(snapshot.hasIncompleteCoverage), "tab": navigation.tab.rawValue, "teamID": teamID,
            "playerID": navigation.playerID?.uuidString ?? "", "worldFingerprint": worldFingerprint, "rngFingerprint": rngFingerprint]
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
