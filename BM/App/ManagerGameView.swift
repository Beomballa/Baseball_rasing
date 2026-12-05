import SwiftUI

/// Every visible state comes from a saved match. A button advances one half-inning.
@MainActor struct ManagerGameView: View {
    let career: ManagerCareer
    let profileURL: URL
    let fixtureID: UUID
    let write: ManagerWorldStore.Write
    let onChange: (ManagerWorld) -> Void
    let onClose: () -> Void
    @State private var world: ManagerWorld
    @State private var pending: ManagerAdvanceMatchCommand?
    @State private var failure: String?
    @State private var saving = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private let panel = Color(hex: 0x17334e)
    private let ink = Color(hex: 0xfff4dc)
    private let gold = Color(hex: 0xffda89)
    private var game: ManagerMatchGame? { world.play?.match(fixtureID: fixtureID)?.game }

    init(career: ManagerCareer, profileURL: URL, initialWorld: ManagerWorld, fixtureID: UUID,
         write: @escaping ManagerWorldStore.Write = { try $0.write(to: $1, options: .atomic) },
         onChange: @escaping (ManagerWorld) -> Void, onClose: @escaping () -> Void) {
        self.career = career; self.profileURL = profileURL; self.fixtureID = fixtureID
        self.write = write; self.onChange = onChange; self.onClose = onClose
        _world = State(initialValue: initialWorld)
    }

    var body: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                header(width: viewport.size.width)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let game {
                            scoreboard(game)
                            if let failure { errorPanel(failure) }
                            innings(game)
                            runners(game)
                            recentEvents(game)
                            teamStats(game.away, in: game)
                            teamStats(game.home, in: game)
                        } else {
                            errorPanel(failure ?? "이 경기의 저장된 진행을 확인할 수 없습니다.")
                        }
                    }.padding(viewport.size.width < 350 ? 12 : 16)
                        .frame(width: viewport.size.width, alignment: .leading)
                }.frame(width: viewport.size.width).accessibilityIdentifier("managerGameScroll")
                footer(width: viewport.size.width)
            }.frame(width: viewport.size.width, height: viewport.size.height)
        }
        .foregroundStyle(ink).tint(gold).preferredColorScheme(.dark)
        .background {
            GeometryReader { viewport in
                Image("EntryLocker").resizable().interpolation(.none).scaledToFill()
                    .frame(width: viewport.size.width, height: viewport.size.height).clipped()
            }.ignoresSafeArea()
        }.background(Color(hex: 0x251b16))
    }

    private func header(width: CGFloat) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { EntryBrand(width: min(150, width * 0.45), proportion: 1); returnButton }
            } else {
                HStack(spacing: 12) { EntryBrand(width: min(150, width * 0.42), proportion: 1); Spacer(minLength: 0); returnButton }
            }
        }.padding(12).frame(width: width).background(Color(hex: 0x2d2018))
    }

    private var returnButton: some View {
        Button("감독실", action: onClose).buttonStyle(ManagementButtonStyle(variant: .secondary))
            .disabled(saving).accessibilityIdentifier("managerGameReturn")
    }

    private func scoreboard(_ game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(game.complete ? "경기 종료" : halfLabel(game.half)).managementFont(.screenTitle).foregroundStyle(gold)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerGameState")
            Text(game.fixture.date).managementFont(.label).accessibilityIdentifier("managerGameIdentity")
                .accessibilityValue(qaValue(metadata(game)))
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { club(game.away.teamID, role: "원정"); score(game); club(game.home.teamID, role: "홈") }
                VStack(alignment: .leading, spacing: 12) { club(game.away.teamID, role: "원정"); score(game); club(game.home.teamID, role: "홈") }
            }
            Text(game.complete ? "저장된 결과입니다. 조회하거나 감독실로 돌아가도 날짜는 바뀌지 않습니다." : "\(game.outs)아웃 · 다음 공격 버튼을 누를 때만 이번 반이닝 끝까지 진행합니다.")
                .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            Text("정규 \(game.rules.maximumInnings)이닝 · 동점은 무승부 · 자책점과 ERA는 미집계")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func score(_ game: ManagerMatchGame) -> some View {
        Text("\(game.awayScore) : \(game.homeScore)").managementFont(.metric).foregroundStyle(gold)
            .fixedSize(horizontal: false, vertical: true).accessibilityLabel("원정 \(game.awayScore), 홈 \(game.homeScore)")
            .accessibilityIdentifier("managerGameScore")
    }

    private func club(_ id: String, role: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let club = ClubIdentity.resolve(teamID: id) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit().frame(width: 44, height: 44).accessibilityHidden(true)
            }
            Text(role).managementFont(.helper).foregroundStyle(gold)
            Text(clubName(id)).managementFont(.sectionTitle).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func innings(_ game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("이닝별 득점")
            Text("초: 원정 · 말: 홈 · 진행하지 않은 공격은 미실시").managementFont(.helper)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(0..<game.rules.maximumInnings, id: \.self) { inning in
                Text("\(inning + 1)회 · 초 \(run(game, half: inning * 2)) / 말 \(run(game, half: inning * 2 + 1))")
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerGameInning-\(inning + 1)")
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func runners(_ game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(game.complete ? "종료 시 아웃과 주자" : "아웃과 주자")
            Text("아웃 \(game.outs)").managementFont(.body).accessibilityIdentifier("managerGameOuts")
            ForEach(0..<3, id: \.self) { base in
                Text("\(base + 1)루 · " + (game.bases[base].map { playerName($0, game: game) } ?? "주자 없음"))
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerGameBase-\(base + 1)")
                    .accessibilityValue(qaValue(game.bases[base]?.uuidString ?? ""))
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func recentEvents(_ game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("최근 타석")
            if game.events.isEmpty { Text("아직 완료한 타석이 없습니다.").managementFont(.body) }
            ForEach(Array(game.events.suffix(6).reversed()), id: \.number) { event in
                VStack(alignment: .leading, spacing: 6) {
                    Text(halfLabel(event.half) + " · " + playerName(event.batterID, game: game)).managementFont(.sectionTitle)
                    Text(event.outcome.label + " · \(event.pitchCount)구 · 투수 " + playerName(event.pitcherID, game: game)).managementFont(.body)
                    Text(event.scored.isEmpty ? "득점 없음" : "득점 · " + event.scored.map { playerName($0, game: game) }.joined(separator: ", "))
                        .managementFont(.label)
                }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("managerGameEvent-\(event.number)")
                    .accessibilityValue(qaValue(event.batterID.uuidString + "/" + event.pitcherID.uuidString))
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func teamStats(_ team: ManagerMatchTeam, in game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(clubName(team.teamID) + " 경기 기록")
            ForEach(team.lineup.battingOrder, id: \.self) { id in
                let counts = game.battingStats(for: id)
                VStack(alignment: .leading, spacing: 6) {
                    Text(playerName(id, game: game)).managementFont(.sectionTitle)
                    Text("타석 \(counts.plateAppearances) · 타수 \(counts.atBats) · 안타 \(counts.hits) · 홈런 \(counts.homeRuns)").managementFont(.body)
                    Text("타점 \(counts.rbi) · 득점 \(counts.runs) · 볼넷 \(counts.walks) · 삼진 \(counts.strikeouts)").managementFont(.label)
                    Text(counts.atBats > 0 ? "타율 " + String(format: "%.3f", Double(counts.hits) / Double(counts.atBats)) : "타율 미집계 · 타수 0")
                        .managementFont(.label)
                }.fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
                    .accessibilityIdentifier("managerGameBatter-" + id.uuidString)
            }
            let pitcherIDs = Set(game.events.map(\.pitcherID)).union([team.starterID])
            ForEach(team.players.filter { $0.role == .pitcher && pitcherIDs.contains($0.id) }) { pitcher in
                let counts = game.pitchingStats(for: pitcher.id)
                VStack(alignment: .leading, spacing: 6) {
                    Text("투수 · " + playerName(pitcher.id, game: game)).managementFont(.sectionTitle)
                    Text("\(counts.innings)이닝 · \(counts.pitches)구 · 상대 타자 \(counts.battersFaced)").managementFont(.body)
                    Text("피안타 \(counts.hits) · 볼넷 \(counts.walks) · 탈삼진 \(counts.strikeouts) · 실점 \(counts.runsAllowed)").managementFont(.label)
                    Text("자책점 미집계 · ERA 미집계").managementFont(.label)
                }.fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
                    .accessibilityIdentifier("managerGamePitcher-" + pitcher.id.uuidString)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func footer(width: CGFloat) -> some View {
        VStack(spacing: 8) {
            if let game, !game.complete {
                Button(failure == nil ? "다음 공격" : "같은 공격 다시 시도", action: advance)
                    .buttonStyle(ManagementButtonStyle()).disabled(saving).accessibilityIdentifier("managerGameNextHalf")
            }
            Button("최신 저장 불러오기", action: reload).buttonStyle(ManagementButtonStyle(variant: .secondary))
                .disabled(saving).accessibilityIdentifier("managerGameReload")
        }.padding(12).frame(width: width).background(Color(hex: 0x2d2018))
    }

    private func errorPanel(_ message: String) -> some View {
        Text(message).managementFont(.body).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(panel)
            .accessibilityIdentifier("managerGameError").accessibilityValue(qaValue(pending?.id.uuidString ?? ""))
    }

    private func advance() {
        guard !saving, let game, !game.complete else { return }
        if let pending, pending.expectedRevision != world.revision || pending.expectedGameDate != world.gameDate || pending.expectedEventCount != game.events.count {
            self.pending = nil
        }
        let command = pending ?? ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixtureID, expectedEventCount: game.events.count)
        pending = command; saving = true
        defer { saving = false }
        do {
            let saved = try ManagerWorldStore(profileURL: profileURL, write: write).advanceMatch(command, for: career)
            world = saved; pending = nil; failure = nil; onChange(saved)
        } catch { failure = "공격 진행 저장 실패\n" + error.localizedDescription }
    }

    private func reload() {
        do {
            guard let saved = try ManagerWorldStore(profileURL: profileURL, write: write).load(for: career) else { throw ManagerWorldError.missingWorld }
            world = saved; pending = nil; failure = nil; onChange(saved)
        } catch { failure = "경기 조회 실패\n" + error.localizedDescription }
    }

    private func metadata(_ game: ManagerMatchGame) -> String {
        let controlled = game.home.teamID == career.teamID ? game.home : game.away
        let values: [String: String] = ["worldID": world.id.uuidString, "fixtureID": game.fixture.id.uuidString, "gameDate": world.gameDate,
            "revision": String(world.revision), "half": String(game.half), "outs": String(game.outs),
            "homeScore": String(game.homeScore), "awayScore": String(game.awayScore), "events": String(game.events.count),
            "rngState": String(game.rngState), "complete": String(game.complete),
            "completedRevision": world.play?.match(fixtureID: fixtureID)?.completedRevision.map(String.init) ?? "",
            "resultCount": String(world.play?.completedFixtureIDs().count ?? 0), "matchCount": String(world.play?.matches.count ?? 0),
            "receiptCount": String(world.play?.receipts.count ?? 0), "lastCommandID": world.play?.receipts.last?.id.uuidString ?? "",
            "controlledStarterID": controlled.starterID.uuidString,
            "controlledRotation": controlled.lineup.rotation.map(\.uuidString).joined(separator: ",")]
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    private func run(_ game: ManagerMatchGame, half: Int) -> String { game.inningRuns[half].map(String.init) ?? "미실시" }
    private func heading(_ title: String) -> some View { Text(title).managementFont(.sectionTitle).foregroundStyle(gold).accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true) }
    private func halfLabel(_ half: Int) -> String { "\(half / 2 + 1)회 " + (half.isMultiple(of: 2) ? "초" : "말") }
    private func clubName(_ id: String) -> String { ClubIdentity.resolve(teamID: id)?.name ?? id }
    private func playerName(_ id: UUID, game: ManagerMatchGame) -> String {
        (game.home.player(id) ?? game.away.player(id)).map { "#\($0.number) \($0.name)" } ?? "선수 자료 미확인"
    }
    private func qaValue(_ value: String) -> String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", ProcessInfo.processInfo.arguments.contains("-app-entry-verification") { return value }
        #endif
        return ""
    }
}
