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
    @State private var pendingChange: ManagerChangePitcherCommand?
    @State private var selectedPitcherID: UUID?
    @State private var pitchingOpen = false
    @State private var changeFailure: String?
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
                            pitchingSummary(game)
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
        .sheet(isPresented: $pitchingOpen, onDismiss: {
            if pendingChange == nil { selectedPitcherID = nil }
        }) { pitchingEditor }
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

    private func controlledTeam(_ game: ManagerMatchGame) -> ManagerMatchTeam {
        game.home.teamID == career.teamID ? game.home : game.away
    }

    private func burden(_ player: ManagerWorldPlayer, in game: ManagerMatchGame) -> Double {
        ManagerPitchingRules.workload(for: player, in: game)
    }

    private func pitchingSummary(_ game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("투수·불펜").accessibilityIdentifier("managerPitchingHeading")
                .accessibilityValue(qaValue(pitchingMetadata(game)))
            ForEach([game.away, game.home], id: \.teamID) { team in
                if let pitcher = team.player(game.currentPitcherID(for: team)) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            if let club = ClubIdentity.resolve(teamID: team.teamID) {
                                Image(club.asset).resizable().interpolation(.none).scaledToFit()
                                    .frame(width: 28, height: 28).accessibilityHidden(true)
                            }
                            Text(clubName(team.teamID) + (team.teamID == career.teamID ? " · 우리 구단" : " · 상대 구단"))
                                .managementFont(.label).fixedSize(horizontal: false, vertical: true)
                        }
                        Text((pitcher.id == team.starterID ? "선발 · " : "구원 · ") + playerName(pitcher.id, game: game))
                            .managementFont(.sectionTitle).foregroundStyle(gold)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(pitchingDetail(pitcher, in: game)).managementFont(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }.accessibilityElement(children: .combine)
                        .accessibilityIdentifier(team.teamID == career.teamID ? "managerPitchingCurrent" : "managerPitchingOpponent")
                        .accessibilityValue(qaValue(pitcher.id.uuidString))
                }
            }
            Text(pitchingAvailability(game)).managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerPitchingAvailability")
            if game.pitching != nil, !game.complete {
                if let changeFailure {
                    Text(changeFailure).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("managerPitchingPendingError")
                }
                Button(pendingChange == nil ? "불펜·투수 교체" : "교체 저장 다시 시도") {
                    selectedPitcherID = pendingChange?.incomingPitcherID
                    pitchingOpen = true
                }.buttonStyle(ManagementButtonStyle(variant: .secondary))
                    .disabled(saving || pending != nil).accessibilityIdentifier("managerPitchingOpen")
            }
            let changes = game.pitching?.changes ?? []
            if !changes.isEmpty {
                ForEach(Array(changes.enumerated()), id: \.offset) { index, change in
                    Text(halfLabel(change.half) + " 수비 전 · " + (change.source == .ai ? "상대 AI" : "감독 지시")
                        + "\n" + playerName(change.outgoingID, game: game) + " → " + playerName(change.incomingID, game: game))
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("managerPitchingChange-\(index)")
                }
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func pitchingDetail(_ player: ManagerWorldPlayer, in game: ManagerMatchGame) -> String {
        let counts = game.pitchingStats(for: player.id)
        return "\(counts.innings)이닝 · \(counts.pitches)구 · 현재 부담 " + String(format: "%.1f", burden(player, in: game))
            + "\n경기 시작 피로 \(player.fatigue) · 기본 지구력 " + ManagerInfoDisplay.number(player.abilities.stamina)
    }

    private func pitchingAvailability(_ game: ManagerMatchGame) -> String {
        if game.pitching == nil { return "이 경기는 이전 경기 규칙을 유지합니다. 투수 교체는 새로 시작하는 경기부터 지원합니다." }
        if game.complete { return "저장된 투수 기용 기록입니다. 경기 종료 뒤에는 교체할 수 없습니다." }
        if game.canChangePitcher(teamID: career.teamID) { return "우리 수비 시작 전입니다. 미사용 불펜을 선택하고 확인하면 교체합니다." }
        if game.defendingTeam.teamID != career.teamID { return "우리 수비 반이닝 시작 전에 교체할 수 있습니다. 지금은 불펜을 조회할 수 있습니다." }
        if game.availableRelievers(teamID: career.teamID).isEmpty { return "미사용 불펜이 없습니다. 내려간 투수는 다시 등판할 수 없습니다." }
        if game.pitching?.changes.contains(where: { $0.half == game.half }) == true {
            return "이번 반이닝의 교체를 확정했습니다. 같은 반이닝에 다시 교체할 수 없습니다."
        }
        return "등판 투수는 최소 한 타석을 마쳐야 합니다. 다음 수비 반이닝 시작 전에 교체할 수 있습니다."
    }

    private var pitchingEditor: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    Text("불펜·투수 교체").managementFont(.screenTitle).foregroundStyle(ManagerInfoPalette.gold)
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("managerPitchingState")
                        .accessibilityValue(qaValue(game.map(pitchingMetadata) ?? ""))
                    Spacer(minLength: 0)
                }.padding(16).frame(width: viewport.size.width, alignment: .leading).background(ManagerInfoPalette.panel)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let game {
                            let team = controlledTeam(game)
                            Text(clubName(team.teamID)).managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                            if let current = team.player(game.currentPitcherID(for: team)) {
                                Text("현재 등판 · " + playerName(current.id, game: game) + "\n" + pitchingDetail(current, in: game))
                                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                            }
                            Text(pitchingAvailability(game)).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                            Text("확정 선발진 5명은 불펜에서 제외합니다. 내려간 투수는 재출전할 수 없으며, 투수 교체로 타순·DH·다음 선발 순번은 바뀌지 않습니다.")
                                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                            if let changeFailure {
                                Text(changeFailure).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
                                    .accessibilityIdentifier("managerPitchingError")
                                    .accessibilityValue(qaValue(pendingChange?.id.uuidString ?? ""))
                            }
                            ForEach(team.players.filter { $0.role == .pitcher && !team.lineup.rotation.contains($0.id) }) { player in
                                bullpenOption(player, team: team, game: game)
                            }
                        }
                    }.padding(16).frame(width: viewport.size.width, alignment: .leading)
                }.frame(width: viewport.size.width).accessibilityIdentifier("managerPitchingScroll")
                VStack(spacing: 8) {
                    Button(pendingChange == nil ? "선택한 투수로 교체 확정" : "같은 교체 저장 다시 시도", action: confirmPitcher)
                        .buttonStyle(ManagementButtonStyle()).disabled(!canConfirmPitcher)
                        .accessibilityIdentifier("managerPitchingConfirm")
                    Button(pendingChange == nil ? "교체하지 않고 돌아가기" : "경기 화면으로 돌아가기", action: cancelPitching)
                        .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(saving)
                        .accessibilityIdentifier("managerPitchingCancel")
                }.padding(12).frame(width: viewport.size.width).background(ManagerInfoPalette.panel)
            }.frame(width: viewport.size.width, height: viewport.size.height)
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea()).foregroundStyle(ManagerInfoPalette.ink)
            .tint(ManagerInfoPalette.gold).preferredColorScheme(.dark).interactiveDismissDisabled(saving)
    }

    private func bullpenOption(_ player: ManagerWorldPlayer, team: ManagerMatchTeam, game: ManagerMatchGame) -> some View {
        let available = game.availableRelievers(teamID: team.teamID).contains { $0.id == player.id }
        let current = game.currentPitcherID(for: team) == player.id
        let selected = selectedPitcherID == player.id
        return Button {
            selectedPitcherID = player.id
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ManagerInfoPlayerIdentity(player: player, gameDate: world.gameDate)
                Text(current ? "현재 등판 중" : available ? (selected ? "교체 후보로 선택됨" : "미사용 불펜") : "등판 완료 · 재출전 불가")
                    .managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
                Text(pitchingDetail(player, in: game)).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                Text("구위 " + ManagerInfoDisplay.number(player.abilities.stuff) + " · 제구 " + ManagerInfoDisplay.number(player.abilities.control))
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12)
                .background(ManagerInfoPalette.panel)
                .overlay(Rectangle().stroke(selected ? ManagerInfoPalette.gold : ManagerInfoPalette.rule, lineWidth: selected ? 2 : 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!available || saving || pendingChange != nil)
            .accessibilityIdentifier("managerPitchingOption-" + player.id.uuidString)
            .accessibilityValue(qaValue(player.id.uuidString))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var canConfirmPitcher: Bool {
        guard !saving, let game, let selectedPitcherID, game.canChangePitcher(teamID: career.teamID) else { return false }
        return game.availableRelievers(teamID: career.teamID).contains { $0.id == selectedPitcherID }
    }

    private func cancelPitching() {
        pitchingOpen = false
        if pendingChange == nil { selectedPitcherID = nil; changeFailure = nil }
    }

    private func confirmPitcher() {
        guard canConfirmPitcher, let game, let selectedPitcherID else { return }
        let team = controlledTeam(game)
        let command = pendingChange ?? ManagerChangePitcherCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixtureID, expectedEventCount: game.events.count,
            outgoingPitcherID: game.currentPitcherID(for: team), incomingPitcherID: selectedPitcherID)
        pendingChange = command; saving = true
        defer { saving = false }
        do {
            let saved = try ManagerWorldStore(profileURL: profileURL, write: write).changePitcher(command, for: career)
            world = saved; pendingChange = nil; self.selectedPitcherID = nil; changeFailure = nil
            pitchingOpen = false; onChange(saved)
        } catch { changeFailure = "투수 교체 저장 실패\n선택과 교체 요청을 유지했습니다. 같은 교체를 다시 시도하거나 경기 화면으로 돌아가 최신 저장을 불러와 주세요.\n" + error.localizedDescription }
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
            let pitcherIDs = Set(game.events.map(\.pitcherID)).union([team.starterID, game.currentPitcherID(for: team)])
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
                Button(pending == nil ? "다음 공격" : "같은 공격 다시 시도", action: advance)
                    .buttonStyle(ManagementButtonStyle()).disabled(saving || pendingChange != nil).accessibilityIdentifier("managerGameNextHalf")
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
        guard !saving, pendingChange == nil, let game, !game.complete else { return }
        if let pending, pending.expectedRevision != world.revision || pending.expectedGameDate != world.gameDate || pending.expectedEventCount != game.events.count {
            self.pending = nil
        }
        let command = pending ?? ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixtureID, expectedEventCount: game.events.count)
        pending = command; saving = true
        defer { saving = false }
        do {
            let saved = try ManagerWorldStore(profileURL: profileURL, write: write).advanceMatch(command, for: career)
            world = saved; pending = nil; failure = nil; changeFailure = nil; onChange(saved)
        } catch { failure = "공격 진행 저장 실패\n" + error.localizedDescription }
    }

    private func reload() {
        do {
            guard let saved = try ManagerWorldStore(profileURL: profileURL, write: write).load(for: career) else { throw ManagerWorldError.missingWorld }
            world = saved; pending = nil; pendingChange = nil; selectedPitcherID = nil
            pitchingOpen = false; failure = nil; changeFailure = nil; onChange(saved)
        } catch { failure = "경기 조회 실패\n" + error.localizedDescription }
    }

    private func metadata(_ game: ManagerMatchGame) -> String {
        let controlled = game.home.teamID == career.teamID ? game.home : game.away
        var values: [String: String] = ["worldID": world.id.uuidString, "fixtureID": game.fixture.id.uuidString, "gameDate": world.gameDate,
            "revision": String(world.revision), "half": String(game.half), "outs": String(game.outs),
            "homeScore": String(game.homeScore), "awayScore": String(game.awayScore), "events": String(game.events.count),
            "rngState": String(game.rngState), "complete": String(game.complete),
            "completedRevision": world.play?.match(fixtureID: fixtureID)?.completedRevision.map(String.init) ?? "",
            "resultCount": String(world.play?.completedFixtureIDs().count ?? 0), "matchCount": String(world.play?.matches.count ?? 0),
            "receiptCount": String(world.play?.receipts.count ?? 0), "lastCommandID": world.play?.receipts.last?.id.uuidString ?? "",
            "controlledStarterID": controlled.starterID.uuidString,
            "controlledPitcherID": game.currentPitcherID(for: controlled).uuidString,
            "controlledPitcherPitches": String(game.pitchingStats(for: game.currentPitcherID(for: controlled)).pitches),
            "homePitcherID": game.currentPitcherID(for: game.home).uuidString,
            "awayPitcherID": game.currentPitcherID(for: game.away).uuidString,
            "pitchingPolicy": game.rules.pitchingVersion.map(String.init) ?? "",
            "pitchingChangeCount": String(game.pitching?.changes.count ?? 0),
            "manualChangeCount": String(game.pitching?.changes.filter { $0.source == .manual }.count ?? 0),
            "aiChangeCount": String(game.pitching?.changes.filter { $0.source == .ai }.count ?? 0),
            "canChangePitcher": String(game.canChangePitcher(teamID: career.teamID)),
            "controlledRotation": controlled.lineup.rotation.map(\.uuidString).joined(separator: ",")]
        if let change = game.pitching?.changes.last(where: { $0.source == .ai }) {
            values["lastAIIncomingPitcherID"] = change.incomingID.uuidString
            values["lastAIOutgoingPitcherID"] = change.outgoingID.uuidString
            values["lastAIReason"] = change.reason.rawValue
            values["lastAIHalf"] = String(change.half)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func pitchingMetadata(_ game: ManagerMatchGame) -> String {
        let own = controlledTeam(game)
        let current = game.currentPitcherID(for: own)
        var values: [String: String] = [
            "worldID": world.id.uuidString, "fixtureID": fixtureID.uuidString, "teamID": career.teamID,
            "revision": String(world.revision), "gameDate": world.gameDate,
            "currentPitcherID": current.uuidString, "starterID": own.starterID.uuidString,
            "canChange": String(game.canChangePitcher(teamID: career.teamID)),
            "available": game.availableRelievers(teamID: career.teamID).map { $0.id.uuidString }.joined(separator: ","),
            "bullpen": own.players.filter { $0.role == .pitcher && !own.lineup.rotation.contains($0.id) }.map { $0.id.uuidString }.joined(separator: ","),
            "rotation": own.lineup.rotation.map { $0.uuidString }.joined(separator: ","),
            "changes": String(game.pitching?.changes.count ?? 0), "events": String(game.events.count),
            "rngState": String(game.rngState), "half": String(game.half),
            "homeScore": String(game.homeScore), "awayScore": String(game.awayScore),
            "receiptCount": String(world.play?.receipts.count ?? 0),
            "lastCommandID": world.play?.receipts.last?.id.uuidString ?? ""
        ]
        if let player = own.player(current) {
            values["pitches"] = String(game.pitchingStats(for: current).pitches)
            values["fatigue"] = String(player.fatigue)
            values["stamina"] = String(player.abilities.stamina)
            values["burden"] = String(burden(player, in: game))
        }
        if let pendingChange { values["pendingCommandID"] = pendingChange.id.uuidString }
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
