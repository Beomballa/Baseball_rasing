import XCTest
@testable import BM

/// One production-API season. Timing is diagnostic data, never a product performance pass threshold.
@MainActor final class ManagerClubAIFullSeasonTests: XCTestCase {
    override func setUpWithError() throws {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", args.contains("-app-entry-verification"),
              let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil, args.contains("empty") else {
            throw XCTSkip("새 UUID empty QA 호스트가 필요합니다.")
        }
        let attachment = XCTAttachment(string: "QA host: dev.bm.career.performanceqa\n-app-entry-verification\n-entry-session " + args[index + 1] + "\n-entry-scenario empty")
        attachment.name = "isolated-host-arguments"; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func id(_ value: String) -> UUID {
        ManagerWorldGeneration.identity("manager-club-ai-first-season-v1/" + value)
    }

    private func measured<T>(_ key: String, timings: inout [String: Double], _ action: () throws -> T) rethrows -> T {
        let start = ProcessInfo.processInfo.systemUptime
        defer { timings[key, default: 0] += ProcessInfo.processInfo.systemUptime - start }
        return try action()
    }

    private func advanceCommand(_ world: ManagerWorld) throws -> ManagerAdvanceMatchCommand {
        let game = try XCTUnwrap(world.play?.activeMatch?.game)
        return ManagerAdvanceMatchCommand(id: id("half/\(game.fixture.id)/\(game.events.count)"),
            expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: game.fixture.id, expectedEventCount: game.events.count)
    }

    private func attachment(_ value: [String: Any], name: String) {
        do {
            let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            let item = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            item.name = name; item.lifetime = .keepAlways; add(item)
        } catch { XCTFail("진단 자료를 인코딩할 수 없습니다: \(error)") }
    }

    /// Only this test's exact profile/world URLs are read; it never enumerates app or provider containers.
    private func checkpoint(_ world: ManagerWorld, career: ManagerCareer, base: URL,
                            store: inout ManagerWorldStore, write: @escaping ManagerWorldStore.Write,
                            timings: inout [String: Double]) throws -> (world: ManagerWorld, archiveBytes: Int) {
        let service = ManagerBackupStore(profileURL: base)
        let archive = try measured("midgame.export", timings: &timings) { try service.exportData() }
        let request = try advanceCommand(world)
        let changed = try measured("midgame.advance", timings: &timings) { try store.advanceMatch(request, for: career) }
        let candidate = try measured("midgame.preview", timings: &timings) { try service.prepareImport(archive) }
        let restored = try measured("midgame.restore", timings: &timings) { try service.commit(candidate) }
        store = ManagerWorldStore(profileURL: restored.activeProfileURL, write: write)
        let reopened = try measured("midgame.restoredLoad", timings: &timings) { try XCTUnwrap(store.load(for: career)) }
        XCTAssertTrue(reopened == world, "복원은 같은 진행 경기·난수·AI 결정·훈련 원장을 되돌려야 합니다.")
        let resumed = try measured("midgame.resumeSameHalf", timings: &timings) { try store.advanceMatch(request, for: career) }
        XCTAssertTrue(resumed == changed, "복원 뒤 같은 명령은 원래 다음 반이닝과 같은 결과를 내야 합니다.")
        let undoCandidate = try measured("midgame.undoPreview", timings: &timings) { try service.prepareUndo() }
        let undone = try measured("midgame.undo", timings: &timings) { try service.commit(undoCandidate) }
        store = ManagerWorldStore(profileURL: undone.activeProfileURL, write: write)
        let continued = try measured("midgame.undoLoad", timings: &timings) { try XCTUnwrap(store.load(for: career)) }
        XCTAssertTrue(continued == changed, "되돌리기 사본은 복원 직전 실제 진행 기록을 보존해야 합니다.")
        XCTAssertEqual(continued.training?.clubAI, world.training?.clubAI)
        XCTAssertEqual(continued.training?.days, world.training?.days)
        XCTAssertEqual(continued.play?.activeMatch?.game.home, world.play?.activeMatch?.game.home)
        XCTAssertEqual(continued.play?.activeMatch?.game.away, world.play?.activeMatch?.game.away)
        return (continued, archive.count)
    }

    private struct RawTeam {
        var games = 0, wins = 0, draws = 0, losses = 0, runsFor = 0, runsAgainst = 0
    }

    private struct RawWorkload {
        var plateAppearances = 0
        var pitches = 0
        var stamina: Double?

        func roundedCost() throws -> Int {
            guard plateAppearances >= 0, pitches >= 0,
                  pitches == 0 || stamina != nil,
                  stamina.map({ $0.isFinite && (0...100).contains($0) }) != false else {
                throw ManagerMatchError.invalidRecord
            }
            let value = Double(plateAppearances) + Double(pitches) * (0.3 + 0.002 * (100 - (stamina ?? 100)))
            guard value.isFinite && value >= 0 && value < Double(Int.max) else { throw ManagerMatchError.invalidRecord }
            return Int(value.rounded(.toNearestOrAwayFromZero))
        }
    }

    private struct RawSeason {
        var teams: [String: RawTeam] = [:]
        var batters: [UUID: MatchBattingCounts] = [:]
        var pitchers: [UUID: MatchPitchingCounts] = [:]
        var batterGames: [UUID: Set<UUID>] = [:]
        var pitcherGames: [UUID: Set<UUID>] = [:]
        var workloads: [String: [UUID: RawWorkload]] = [:]
        var events = 0, pitches = 0
    }

    /// Aggregates immutable event facts independently of ManagerSeasonRecords and battingStats/pitchingStats.
    private func rawSeason(_ world: ManagerWorld) throws -> RawSeason {
        var result = RawSeason()
        for match in world.play?.matches ?? [] {
            let game = match.game
            guard match.completedRevision != nil, game.complete else { throw ManagerMatchError.invalidRecord }
            for (teamID, own, other) in [(game.home.teamID, game.homeScore, game.awayScore),
                                        (game.away.teamID, game.awayScore, game.homeScore)] {
                var row = result.teams[teamID] ?? RawTeam()
                row.games += 1; row.runsFor += own; row.runsAgainst += other
                if own > other { row.wins += 1 } else if own < other { row.losses += 1 } else { row.draws += 1 }
                result.teams[teamID] = row
            }
            let players = Dictionary(uniqueKeysWithValues: (game.home.players + game.away.players).map { ($0.id, $0) })
            for event in game.events {
                guard let batter = players[event.batterID], batter.role == .batter,
                      let pitcher = players[event.pitcherID], pitcher.role == .pitcher else { throw ManagerMatchError.invalidRecord }
                result.events += 1; result.pitches += event.pitchCount
                result.batterGames[batter.id, default: []].insert(game.fixture.id)
                result.pitcherGames[pitcher.id, default: []].insert(game.fixture.id)
                var batting = result.batters[batter.id] ?? MatchBattingCounts()
                batting.plateAppearances += 1; batting.rbi += event.rbi
                switch event.outcome {
                case .walk: batting.walks += 1
                case .sacrificeFly: batting.sacrificeFlies += 1
                default:
                    batting.atBats += 1
                    switch event.outcome {
                    case .single: batting.singles += 1
                    case .double: batting.doubles += 1
                    case .triple: batting.triples += 1
                    case .homeRun: batting.homeRuns += 1
                    case .strikeout: batting.strikeouts += 1
                    case .fieldersChoice: batting.fieldersChoices += 1
                    default: break
                    }
                }
                result.batters[batter.id] = batting
                for runner in event.scored {
                    guard players[runner]?.role == .batter else { throw ManagerMatchError.invalidRecord }
                    result.batters[runner, default: MatchBattingCounts()].runs += 1
                }
                var pitching = result.pitchers[pitcher.id] ?? MatchPitchingCounts()
                pitching.pitches += event.pitchCount; pitching.battersFaced += 1
                pitching.outs += event.outsAdded; pitching.runsAllowed += event.scored.count
                if event.outcome.hitBases > 0 { pitching.hits += 1 }
                if event.outcome == .homeRun { pitching.homeRuns += 1 }
                if event.outcome == .walk { pitching.walks += 1 }
                if event.outcome == .strikeout { pitching.strikeouts += 1 }
                result.pitchers[pitcher.id] = pitching
                result.workloads[game.fixture.date, default: [:]][batter.id, default: RawWorkload()].plateAppearances += 1
                var workload = result.workloads[game.fixture.date]?[pitcher.id] ?? RawWorkload()
                if let stamina = workload.stamina, stamina != pitcher.abilities.stamina { throw ManagerMatchError.invalidRecord }
                workload.stamina = pitcher.abilities.stamina
                workload.pitches += event.pitchCount
                result.workloads[game.fixture.date, default: [:]][pitcher.id] = workload
            }
        }
        return result
    }

    private func auditSeason(_ world: ManagerWorld, initial: ManagerWorld) throws -> [String: Any] {
        let play = try XCTUnwrap(world.play), training = try XCTUnwrap(world.training)
        let settings = try XCTUnwrap(training.clubAI)
        let games = play.matches.map(\.game)
        XCTAssertEqual(world.gameDate, "2026-09-23"); XCTAssertEqual(world.players.count, 260)
        XCTAssertEqual(world.players.map(\.id), initial.players.map(\.id)); XCTAssertEqual(world.fixtures, initial.fixtures)
        XCTAssertEqual(play.matches.count, 150); XCTAssertTrue(play.matches.allSatisfy { $0.completedRevision != nil && $0.game.complete })
        XCTAssertNil(play.activeMatch)
        XCTAssertEqual(Set(games.map { $0.fixture.id }), Set(initial.fixtures.map(\.id)))
        XCTAssertEqual(games.filter { $0.fixture.includes(world.controlledClubID) }.count, 30)
        XCTAssertEqual(games.filter { !$0.fixture.includes(world.controlledClubID) }.count, 120)
        XCTAssertEqual(Set(play.receipts.map(\.id)).count, play.receipts.count)
        XCTAssertEqual(training.days.count, 175)
        XCTAssertEqual(training.days.reduce(0) { $0 + $1.players.count }, 45_500)
        XCTAssertEqual(Set(training.days.map(\.date)).count, 175)
        XCTAssertEqual(settings.adoptedAt, "2026-04-01")
        XCTAssertEqual(settings.rotations.count, 9)
        XCTAssertEqual(Set(settings.rotations.keys), Set(world.rules.teamIDs).subtracting([world.controlledClubID]))
        var oldFatigue = Dictionary(uniqueKeysWithValues: initial.players.map { ($0.id, $0.fatigue) })
        var oldAbilities = Dictionary(uniqueKeysWithValues: initial.players.map { ($0.id, $0.abilities) })
        let current = Dictionary(uniqueKeysWithValues: world.players.map { ($0.id, $0) })
        let teamsByPlayer = Dictionary(uniqueKeysWithValues: world.players.map { ($0.id, $0.teamID) })
        let raw = try rawSeason(world)
        XCTAssertEqual(try RawWorkload(plateAppearances: 0, pitches: 110, stamina: 75).roundedCost(), 39)
        var balanced = 0, recovery = 0, naturalStarterChanges = 0, decisions = 0
        var orderChanges = 0, selectedNineChanges = 0, defenseChanges = 0
        var previousOpponentLineups: [String: ManagerLineup] = [:]
        for (index, day) in training.days.enumerated() {
            XCTAssertEqual(day.date, try GameDate("2026-04-01").adding(days: index).description)
            XCTAssertEqual(day.players.map(\.playerID), initial.players.map(\.id))
            XCTAssertEqual(day.clubAIVersion, 1)
            XCTAssertTrue(training.receipts.contains { $0.id == day.planCommandID && $0.resultRevision < day.resultRevision })
            XCTAssertTrue(play.receipts.contains { $0.resultRevision == day.resultRevision && $0.closedDates.contains(day.date) })
            for record in day.players {
                XCTAssertEqual(record.beforeFatigue, oldFatigue[record.playerID])
                let expectedCost = try (raw.workloads[day.date]?[record.playerID] ?? RawWorkload()).roundedCost()
                XCTAssertEqual(record.gameCost, expectedCost)
                XCTAssertTrue((0...100).contains(record.afterFatigue))
                XCTAssertGreaterThanOrEqual(record.trainingCost, 0); XCTAssertGreaterThanOrEqual(record.recovery, 0)
                if teamsByPlayer[record.playerID] == world.controlledClubID { XCTAssertNil(record.aiReason) }
                else {
                    let reason = try XCTUnwrap(record.aiReason)
                    switch reason {
                    case .balanced:
                        balanced += 1; XCTAssertEqual(record.trainingCost, ManagerTrainingRules.normalTrainingCost)
                    case .recovery:
                        recovery += 1; XCTAssertEqual(record.trainingCost, 0); XCTAssertTrue(record.changes.isEmpty)
                    }
                }
                oldFatigue[record.playerID] = record.afterFatigue
                var abilities = try XCTUnwrap(oldAbilities[record.playerID])
                var total = 0.0
                for change in record.changes {
                    XCTAssertEqual(change.before, change.ability.value(in: abilities))
                    XCTAssertGreaterThanOrEqual(change.after, change.before); XCTAssertLessThanOrEqual(change.after, 100)
                    total += change.after - change.before
                    change.ability.setting(change.after, in: &abilities)
                }
                XCTAssertLessThanOrEqual(total, ManagerTrainingRules.dailyGrowth + 0.000_000_1)
                oldAbilities[record.playerID] = abilities
            }
        }
        for player in world.players {
            XCTAssertTrue(initial.players.first { $0.id == player.id }?.hasSameIdentity(as: player) == true)
            XCTAssertEqual(player.fatigue, oldFatigue[player.id]); XCTAssertEqual(player.abilities, oldAbilities[player.id])
            XCTAssertTrue(player.abilities.values.allSatisfy { $0.isFinite && (0...100).contains($0) })
        }
        for team in world.rules.teamIDs {
            let fixtures = world.fixtures.filter { $0.includes(team) }
            XCTAssertEqual(fixtures.count, 30); XCTAssertEqual(fixtures.filter { $0.homeID == team }.count, 15)
            XCTAssertEqual(fixtures.filter { $0.awayID == team }.count, 15)
            XCTAssertEqual(world.roster(team).filter { $0.role == .pitcher }.count, 12)
            XCTAssertEqual(world.roster(team).filter { $0.role == .batter }.count, 14)
        }
        let chronological = play.matches.sorted {
            if $0.game.fixture.date != $1.game.fixture.date { return $0.game.fixture.date < $1.game.fixture.date }
            return $0.game.fixture.id.uuidString < $1.game.fixture.id.uuidString
        }
        for match in chronological {
            let expectedTeams = Set([match.game.home.teamID, match.game.away.teamID]).subtracting([world.controlledClubID])
            let selected = try XCTUnwrap(match.clubAIDecisions)
            XCTAssertEqual(Set(selected.map(\.teamID)), expectedTeams)
            for decision in selected {
                decisions += 1
                XCTAssertEqual(decision.policyVersion, 1)
                let team = decision.teamID == match.game.home.teamID ? match.game.home : match.game.away
                XCTAssertEqual(decision.starterID, team.starterID)
                XCTAssertEqual(Set(decision.battingValues.keys), Set(team.lineup.battingOrder))
                if decision.scheduledStarterID != decision.starterID { naturalStarterChanges += 1 }
                if let previous = previousOpponentLineups[team.teamID] {
                    if previous.battingOrder != team.lineup.battingOrder { orderChanges += 1 }
                    if Set(previous.battingOrder) != Set(team.lineup.battingOrder) { selectedNineChanges += 1 }
                    if previous.defense != team.lineup.defense { defenseChanges += 1 }
                }
                previousOpponentLineups[team.teamID] = team.lineup
            }
            XCTAssertEqual(match.rotationAfter, try match.followingStarters())
        }
        XCTAssertEqual(decisions, 270)
        let snapshot = try ManagerSeasonRecords.snapshot(in: world)
        XCTAssertEqual(snapshot.completedMatchCount, 150); XCTAssertEqual(snapshot.missingPastFixtureCount, 0)
        XCTAssertEqual(snapshot.standings.reduce(0) { $0 + $1.games }, 300)
        XCTAssertEqual(snapshot.standings.reduce(0) { $0 + $1.wins }, snapshot.standings.reduce(0) { $0 + $1.losses })
        XCTAssertEqual(snapshot.standings.reduce(0) { $0 + $1.runsFor }, snapshot.standings.reduce(0) { $0 + $1.runsAgainst })
        XCTAssertEqual(snapshot.standings.reduce(0) { $0 + $1.draws }, games.filter { $0.homeScore == $0.awayScore }.count * 2)
        for row in snapshot.standings {
            let expected = try XCTUnwrap(raw.teams[row.teamID])
            XCTAssertEqual(row.games, expected.games); XCTAssertEqual(row.wins, expected.wins)
            XCTAssertEqual(row.draws, expected.draws); XCTAssertEqual(row.losses, expected.losses)
            XCTAssertEqual(row.runsFor, expected.runsFor); XCTAssertEqual(row.runsAgainst, expected.runsAgainst)
            let pct = expected.wins + expected.losses == 0 ? nil : Double(expected.wins) / Double(expected.wins + expected.losses)
            XCTAssertEqual(row.winningPercentage, pct)
        }
        for row in snapshot.batters {
            XCTAssertEqual(row.counts, raw.batters[row.player.id] ?? MatchBattingCounts())
            XCTAssertEqual(Set(row.contributingFixtureIDs), raw.batterGames[row.player.id] ?? [])
            XCTAssertEqual(row.games, raw.batterGames[row.player.id]?.count ?? 0)
        }
        for row in snapshot.pitchers {
            XCTAssertEqual(row.counts, raw.pitchers[row.player.id] ?? MatchPitchingCounts())
            XCTAssertEqual(Set(row.contributingFixtureIDs), raw.pitcherGames[row.player.id] ?? [])
            XCTAssertEqual(row.games, raw.pitcherGames[row.player.id]?.count ?? 0)
        }
        XCTAssertEqual(snapshot.batters.reduce(0) { $0 + $1.counts.plateAppearances }, raw.events)
        XCTAssertEqual(snapshot.pitchers.reduce(0) { $0 + $1.counts.battersFaced }, raw.events)
        XCTAssertEqual(snapshot.pitchers.reduce(0) { $0 + $1.counts.pitches }, raw.pitches)
        XCTAssertEqual(snapshot.batters.reduce(0) { $0 + $1.counts.runs }, games.reduce(0) { $0 + $1.homeScore + $1.awayScore })
        XCTAssertEqual(current.count, 260)
        return ["completedFixtures": games.count, "ownFixtures": 30, "otherFixtures": 120,
                "trainingDays": training.days.count, "playerDays": 45_500, "events": raw.events, "pitches": raw.pitches,
                "opponentBalancedPlayerDays": balanced, "opponentRecoveryPlayerDays": recovery,
                "opponentDecisions": decisions, "naturalStarterReplacements": naturalStarterChanges,
                "consecutiveOpponentBattingOrderChanges": orderChanges,
                "consecutiveOpponentSelectedNineChanges": selectedNineChanges,
                "consecutiveOpponentDefenseChanges": defenseChanges,
                "lineupChangesAreObservedConsecutiveSelectionsNotCausalImprovement": true,
                "starterReplacementCountIsMeasuredNotRequiredPositive": true]
    }

    func testFirstSeasonUsesProductionCommandsPreservesMidgameRestoreUndoAndCloses150Fixtures() throws {
        executionTimeAllowance = 1_800
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("manager-club-ai-season-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("profiles.json")
        var draft = ManagerDraft(id: id("career")); draft.name = "시즌검증"; draft.teamID = "pro-stars"
        let career = try ManagerCareerStore(url: base).create(draft)
        var writeCount = 0, writeSeconds = 0.0, largestWrite = 0
        let write: ManagerWorldStore.Write = { data, url in
            let started = ProcessInfo.processInfo.systemUptime
            try data.write(to: url, options: .atomic)
            writeCount += 1; writeSeconds += ProcessInfo.processInfo.systemUptime - started
            largestWrite = max(largestWrite, data.count)
        }
        var store = ManagerWorldStore(profileURL: base, write: write)
        var world = try store.open(for: career)
        let initial = world, started = ProcessInfo.processInfo.systemUptime
        var timings: [String: Double] = [:], rounds: [[String: Any]] = [], diagnostics: [String: Any] = [:]
        var midgameArchiveBytes = 0, checkpointComplete = false, stage = "adopt"
        defer {
            diagnostics["elapsedSeconds"] = ProcessInfo.processInfo.systemUptime - started
            diagnostics["timingsSeconds"] = timings; diagnostics["rounds"] = rounds
            diagnostics["worldWriteCount"] = writeCount; diagnostics["worldAtomicWriteSeconds"] = writeSeconds
            diagnostics["largestWorldWriteBytes"] = largestWrite; diagnostics["midgameArchiveBytes"] = midgameArchiveBytes
            diagnostics["checkpointComplete"] = checkpointComplete; diagnostics["lastStage"] = stage
            diagnostics["career"] = career.id.uuidString; diagnostics["world"] = world.id.uuidString
            diagnostics["lastDate"] = world.gameDate; diagnostics["lastRevision"] = world.revision
            diagnostics["performanceAcceptanceThresholdDefined"] = false
            diagnostics["dataScope"] = "this test's new exact profile/world/archive only"
            attachment(diagnostics, name: "manager-club-ai-first-season-metrics")
        }
        do {
            let adopt = ManagerSaveTrainingPlanCommand(id: id("adopt"), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, plan: ManagerTrainingPlan(focus: .balanced, overrides: []), clubAI: .v1)
            world = try measured("adopt", timings: &timings) { try store.saveTrainingPlan(adopt, for: career) }
            XCTAssertEqual(world.version, 4); XCTAssertEqual(world.training?.version, 2)
            let lineup = ManagerLineupRules.suggest(in: world)
            let defaultCommand = ManagerSaveLineupCommand(id: id("defaults"), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, lineup: lineup)
            world = try measured("saveDefaults", timings: &timings) { try store.saveDefaults(defaultCommand, for: career) }
            var savedGames: [UUID: ManagerMatchGame] = [:]
            for round in 1...30 {
                var roundTimes: [String: Double] = [:]
                let fixture = try XCTUnwrap(world.nextFixture)
                stage = "round\(round).confirm"
                XCTAssertEqual(fixture.round, round); XCTAssertEqual(fixture.date, world.gameDate)
                let starter = try XCTUnwrap(world.nextRotationStarter(in: lineup, teamID: career.teamID))
                let confirmation = ManagerConfirmLineupCommand(id: id("confirm/\(round)"), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: starter)
                world = try measured("confirm", timings: &roundTimes) { try store.confirmFixture(confirmation, for: career) }
                let start = ManagerStartMatchCommand(id: id("start/\(round)"), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id)
                stage = "round\(round).start"
                world = try measured("start", timings: &roundTimes) { try store.startMatch(start, for: career) }
                var halfCommands = 0
                while world.play?.activeMatch != nil {
                    stage = "round\(round).half\(halfCommands + 1)"
                    let advance = try advanceCommand(world)
                    world = try measured("advanceHalf", timings: &roundTimes) { try store.advanceMatch(advance, for: career) }
                    halfCommands += 1
                    guard halfCommands <= 20 else { throw ManagerMatchError.plateAppearanceLimit }
                    if round == 16 && !checkpointComplete {
                        stage = "round16.midgameCheckpoint"
                        XCTAssertNotNil(world.play?.activeMatch)
                        let checked = try checkpoint(world, career: career, base: base, store: &store, write: write, timings: &timings)
                        world = checked.world; midgameArchiveBytes = checked.archiveBytes; checkpointComplete = true
                        halfCommands += 1
                    }
                }
                XCTAssertEqual(world.play?.matches.count, round * 5)
                XCTAssertEqual(world.preparation?.defaults, defaultCommand)
                for match in world.play?.matches ?? [] {
                    if let saved = savedGames[match.game.fixture.id] {
                        XCTAssertTrue(match.game == saved, "이후 성장·AI 판단은 완료 경기 원문을 바꾸면 안 됩니다.")
                    } else { savedGames[match.game.fixture.id] = match.game }
                }
                stage = "round\(round).date"
                let kind: ManagerAdvanceDateKind = round == 30 ? .oneDay : .nextGameDate
                let advanceDate = ManagerAdvanceDateCommand(id: id("date/\(round)"), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, kind: kind)
                world = try measured("advanceDate", timings: &roundTimes) { try store.advanceDate(advanceDate, for: career) }
                stage = "round\(round).readOnly"
                let bytes = try Data(contentsOf: store.url(for: career.id)), beforeWrites = writeCount
                let loaded = try measured("load", timings: &roundTimes) { try XCTUnwrap(store.load(for: career)) }
                XCTAssertTrue(loaded == world)
                XCTAssertTrue(try store.load(for: career) == world)
                XCTAssertEqual(writeCount, beforeWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
                XCTAssertEqual(world.preparation?.defaults, defaultCommand)
                rounds.append(["round": round, "closedDate": fixture.date, "arrivedDate": world.gameDate,
                               "revision": world.revision, "completedFixtures": world.play?.matches.count ?? -1,
                               "halfCommands": halfCommands, "trainingDays": world.training?.days.count ?? -1,
                               "worldBytes": bytes.count, "timingsSeconds": roundTimes])
                for (key, value) in roundTimes { timings[key, default: 0] += value }
                print("CLUB_AI_SEASON_PROGRESS round=\(round) date=\(world.gameDate) completed=\(world.play?.matches.count ?? -1) days=\(world.training?.days.count ?? -1) worldBytes=\(bytes.count) elapsed=\(ProcessInfo.processInfo.systemUptime - started)")
            }
            stage = "finalAudit"
            let audit = try measured("finalAudit", timings: &timings) { try auditSeason(world, initial: initial) }
            for (key, value) in audit { diagnostics[key] = value }
            stage = "finalExport"
            let finalArchive = try measured("finalExport", timings: &timings) { try ManagerBackupStore(profileURL: base).exportData() }
            diagnostics["finalArchiveBytes"] = finalArchive.count
            XCTAssertTrue(checkpointComplete)
            let finalBytes = try Data(contentsOf: store.url(for: career.id)), beforeWrites = writeCount
            XCTAssertThrowsError(try store.advanceDate(ManagerAdvanceDateCommand(id: id("pastSeason"),
                expectedRevision: world.revision, expectedGameDate: world.gameDate, kind: .nextGameDate), for: career))
            XCTAssertEqual(writeCount, beforeWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), finalBytes)
            stage = "complete"
        } catch {
            diagnostics["error"] = String(reflecting: error)
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(world)
                let failure = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
                failure.name = "manager-club-ai-first-season-last-successful-world"
                failure.lifetime = .keepAlways; add(failure)
            } catch { diagnostics["failureWorldEncodingError"] = String(reflecting: error) }
            if let game = world.play?.activeMatch?.game {
                diagnostics["activeFixture"] = game.fixture.id.uuidString; diagnostics["activeSeed"] = String(game.seed)
                diagnostics["activeHalf"] = game.half; diagnostics["activeEvents"] = game.events.count
                if let data = try? JSONEncoder().encode(game) {
                    let failure = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
                    failure.name = "manager-club-ai-first-season-failure-game"; failure.lifetime = .keepAlways; add(failure)
                }
            }
            throw error
        }
    }
}
