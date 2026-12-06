import XCTest
@testable import BM

@MainActor final class ManagerMatchEngineTests: XCTestCase {
    override func setUpWithError() throws {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", args.contains("-app-entry-verification"),
              let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil, args.contains("empty") else {
            throw XCTSkip("새 UUID empty QA 호스트가 필요합니다.")
        }
        let evidence = XCTAttachment(string: "QA host: dev.bm.career.performanceqa\n-app-entry-verification\n-entry-session " + args[index + 1] + "\n-entry-scenario empty")
        evidence.name = "isolated-host-arguments"; evidence.lifetime = .keepAlways; add(evidence)
    }

    private func world() throws -> ManagerWorld {
        let career = ManagerCareer(id: UUID(uuidString: "A3408000-0000-4000-8000-000000000001")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        return try ManagerWorldGeneration.make(for: career)
    }

    private func team(_ teamID: String, in world: ManagerWorld) throws -> ManagerMatchTeam {
        let roster = world.roster(teamID), pitchers = roster.filter { $0.role == .pitcher }
        var defense: [String: UUID] = [:]
        for position in FieldPosition.allCases {
            defense[position.rawValue] = try XCTUnwrap(roster.first { $0.role == .batter && $0.position == position.rawValue }).id
        }
        let fieldIDs = FieldPosition.allCases.compactMap { defense[$0.rawValue] }
        let dh = try XCTUnwrap(roster.first { $0.role == .batter && !fieldIDs.contains($0.id) })
        let lineup = ManagerLineup(battingOrder: fieldIDs + [dh.id], defense: defense, rotation: Array(pitchers.prefix(5).map(\.id)))
        return ManagerMatchTeam(teamID: teamID, players: roster, lineup: lineup, starterID: try XCTUnwrap(pitchers.first).id)
    }

    private func game(seed: UInt64 = 0, maximum: Int = 9) throws -> ManagerMatchGame {
        let world = try world(), fixture = try XCTUnwrap(world.controlledFixtures.first)
        return try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID, in: world),
            away: team(fixture.awayID, in: world), rules: ManagerMatchRules(maximumInnings: maximum), seed: seed)
    }

    /// Controlled ledgers exercise the same checked half/score transition used by generated PAs.
    private func script(_ outcome: ManagerMatchOutcome, in game: inout ManagerMatchGame,
                        pitches supplied: [ManagerMatchPitch]? = nil) throws {
        let batter = game.battingTeam.lineup.battingOrder[game.nextOrder]
        let walk = ManagerMatchGame.walk(game.bases, batter: batter)
        let pitches: [ManagerMatchPitch] = supplied ?? (outcome == .walk ? [.ball, .ball, .ball, .ball]
            : outcome == .strikeout ? [.calledStrike, .calledStrike, .swingingStrike] : [.inPlay])
        let scored = outcome == .walk ? walk.scored : outcome == .homeRun ? game.bases.reversed().compactMap { $0 } + [batter] : []
        let isOut = outcome == .strikeout || outcome == .groundOut
        let after: [UUID?] = outcome == .homeRun || (isOut && game.outs == 2) ? [nil, nil, nil]
            : outcome == .walk ? walk.bases : game.bases
        var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter,
            pitcherID: game.defendingTeam.starterID, pitches: pitches, outcome: outcome, outsBefore: game.outs,
            outsAdded: isOut ? 1 : 0, basesBefore: game.bases, basesAfter: after, scored: scored,
            retired: isOut ? [batter] : [], rbi: scored.count,
            fielderID: outcome == .groundOut ? game.defendingTeam.starterID : nil,
            rngBefore: game.rngState, rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: outcome))
        if game.outs + event.outsAdded == 3 { event.thirdOut = outcome == .strikeout ? .strikeout : .batterBeforeFirst }
        try game.record(event)
    }

    private func retireUntil(_ half: Int, in game: inout ManagerMatchGame) throws {
        while game.half < half && !game.complete { try script(.strikeout, in: &game) }
    }

    func testActualSnapshotKeepsPitcherDHAndOrderedNineDefendersSeparate() throws {
        var world = try world(), snapshot = try game()
        let fielders = try snapshot.home.fielders()
        XCTAssertEqual(fielders.map(\.position), ["P", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF"])
        XCTAssertEqual(fielders[0].id, snapshot.home.starterID.uuidString)
        let dh = try XCTUnwrap(snapshot.home.lineup.battingOrder.first { !snapshot.home.lineup.defense.values.contains($0) })
        XCTAssertFalse(fielders.contains { $0.id == dh.uuidString })
        XCTAssertFalse(snapshot.home.lineup.battingOrder.contains(snapshot.home.starterID))
        let original = snapshot
        world.players[0].abilities.contact = 0; world.players[0].fatigue = 100
        try ManagerMatchEngine.advancePlateAppearance(&snapshot)
        XCTAssertEqual(snapshot.home, original.home); XCTAssertEqual(snapshot.away, original.away)
        for fielder in fielders {
            let player = try XCTUnwrap(snapshot.home.players.first { $0.id.uuidString == fielder.id })
            XCTAssertEqual(fielder.speed, player.abilities.speed)
            XCTAssertEqual(fielder.defense, player.abilities.defense); XCTAssertEqual(fielder.arm, player.abilities.arm)
        }
    }

    func testInvalidRulesDuplicateIDsForeignPlayersPositionsRolesAndAbilitiesAreRejected() throws {
        let game = try game()
        for maximum in [0, 8, 11, 13] {
            XCTAssertThrowsError(try ManagerMatchEngine.make(fixture: game.fixture, home: game.home, away: game.away,
                rules: ManagerMatchRules(maximumInnings: maximum), seed: 0))
        }
        var rules = game.rules; rules.version = 99
        XCTAssertThrowsError(try ManagerMatchEngine.make(fixture: game.fixture, home: game.home, away: game.away, rules: rules, seed: 0))
        var lineup = game.home.lineup; lineup.battingOrder[0] = game.home.starterID
        XCTAssertThrowsError(try ManagerMatchTeam(teamID: game.home.teamID, players: game.home.players,
            lineup: lineup, starterID: game.home.starterID).validate())
        lineup = game.home.lineup; lineup.defense["SS"] = lineup.defense["CF"]
        XCTAssertThrowsError(try ManagerMatchTeam(teamID: game.home.teamID, players: game.home.players,
            lineup: lineup, starterID: game.home.starterID).validate())
        var players = game.home.players; players[1] = players[0]
        XCTAssertThrowsError(try ManagerMatchTeam(teamID: game.home.teamID, players: players,
            lineup: game.home.lineup, starterID: game.home.starterID).validate())
        players = game.home.players; players[0].teamID = game.away.teamID
        XCTAssertThrowsError(try ManagerMatchTeam(teamID: game.home.teamID, players: players,
            lineup: game.home.lineup, starterID: game.home.starterID).validate())
        var shared = game.home.players[0]; shared.teamID = game.away.teamID
        var awayPlayers = game.away.players; awayPlayers[0] = shared
        var awayLineup = game.away.lineup; awayLineup.rotation[0] = shared.id
        let overlapping = ManagerMatchTeam(teamID: game.away.teamID, players: awayPlayers, lineup: awayLineup, starterID: shared.id)
        try overlapping.validate()
        XCTAssertThrowsError(try ManagerMatchEngine.make(fixture: game.fixture, home: game.home, away: overlapping, rules: game.rules, seed: 0))
        for value in [Double.nan, Double.infinity, -1, 101] {
            players = game.home.players; players[0].abilities.control = value
            XCTAssertThrowsError(try ManagerMatchTeam(teamID: game.home.teamID, players: players,
                lineup: game.home.lineup, starterID: game.home.starterID).validate())
        }
    }

    func testDeterministicFirstAndFinalRoundFixturesKeepValidLedgers() throws {
        for sample in 1...16 {
            let career = ManagerCareer(id: UUID(uuidString: String(format: "A3419000-2026-4000-8000-%012d", sample))!,
                name: "고정 경기", teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
            let world = try ManagerWorldGeneration.make(for: career)
            let dates = [try XCTUnwrap(world.fixtures.first).date, try XCTUnwrap(world.fixtures.last).date]
            for fixture in world.fixtures where dates.contains(fixture.date) {
                func proposed(_ id: String) throws -> ManagerMatchTeam {
                    let roster = world.roster(id), lineup = ManagerLineupRules.suggest(roster: roster)
                    return ManagerMatchTeam(teamID: id, players: roster, lineup: lineup,
                        starterID: try XCTUnwrap(lineup.rotation.first))
                }
                var game = try ManagerMatchEngine.make(fixture: fixture, home: proposed(fixture.homeID), away: proposed(fixture.awayID),
                    rules: ManagerMatchRules(maximumInnings: 9), seed: ManagerSeasonPlay.seed(world: world, fixture: fixture))
                for _ in 0..<2_000 where !game.complete {
                    do { try ManagerMatchEngine.advancePlateAppearance(&game) }
                    catch {
                        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                        let state = XCTAttachment(data: try encoder.encode(game), uniformTypeIdentifier: "public.json")
                        state.name = "deterministic-game-before-failure"; state.lifetime = .keepAlways; add(state)
                        let context = XCTAttachment(string: "sample=\(sample) fixture=\(fixture.id) seed=\(game.seed) half=\(game.half) events=\(game.events.count) error=\(error)")
                        context.name = "deterministic-game-failure-context"; context.lifetime = .keepAlways; add(context)
                        throw error
                    }
                }
                XCTAssertTrue(game.complete); try game.validate()
            }
        }
    }

    func testZeroSeedAndCodableResumeProduceExactlyEqualRemainingGame() throws {
        var uninterrupted = try game(seed: 0, maximum: 10)
        for _ in 0..<7 { try ManagerMatchEngine.advancePlateAppearance(&uninterrupted) }
        var resumed = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(uninterrupted))
        try resumed.validate()
        try ManagerMatchEngine.finish(&uninterrupted)
        try ManagerMatchEngine.finish(&resumed)
        XCTAssertEqual(resumed, uninterrupted); XCTAssertTrue(resumed.complete)
        try resumed.validate()
    }

    func testDifferentSeedsAdvanceIndependentStatesWithoutChangingWorld() throws {
        let baseline = try world()
        var first = try game(seed: 1), second = try game(seed: 2)
        try ManagerMatchEngine.advancePlateAppearance(&first); try ManagerMatchEngine.advancePlateAppearance(&second)
        XCTAssertNotEqual(first.rngState, second.rngState)
        XCTAssertEqual(first.home, second.home); XCTAssertEqual(first.away, second.away)
        XCTAssertEqual(try world(), baseline)
    }

    func testCompletedGameRecordsReconcileActualUUIDsRunsOutsAndPitchCounts() throws {
        var game = try game(seed: 42, maximum: 12)
        try ManagerMatchEngine.finish(&game)
        try game.validate()
        XCTAssertEqual(game.events.reduce(0) { $0 + $1.outsAdded }, game.half * 3 + game.outs)
        XCTAssertEqual(game.events.reduce(0) { $0 + $1.scored.count }, game.homeScore + game.awayScore)
        XCTAssertEqual(game.inningRuns.enumerated().filter { $0.offset.isMultiple(of: 2) }.compactMap { $0.element }.reduce(0, +), game.awayScore)
        XCTAssertEqual(game.inningRuns.enumerated().filter { !$0.offset.isMultiple(of: 2) }.compactMap { $0.element }.reduce(0, +), game.homeScore)
        for team in [game.home, game.away] {
            let opponent = team.teamID == game.home.teamID ? game.away : game.home
            let events = game.events.filter { $0.pitcherID == opponent.starterID }
            let totalRuns = team.lineup.battingOrder.reduce(0) { $0 + game.battingStats(for: $1).runs }
            XCTAssertEqual(totalRuns, team.teamID == game.home.teamID ? game.homeScore : game.awayScore)
            let pitching = game.pitchingStats(for: opponent.starterID)
            XCTAssertEqual(pitching.battersFaced, events.count)
            XCTAssertEqual(pitching.pitches, events.reduce(0) { $0 + $1.pitches.count })
            XCTAssertNil(pitching.earnedRuns)
            try pitching.validate()
            for id in team.lineup.battingOrder { try game.battingStats(for: id).validate() }
            for event in events {
                XCTAssertTrue(team.lineup.battingOrder.contains(event.batterID))
                XCTAssertTrue(event.scored.allSatisfy { team.lineup.battingOrder.contains($0) })
                if let fielder = event.fielderID { XCTAssertTrue(try opponent.fielders().contains { $0.id == fielder.uuidString }) }
                try event.validatePitches()
            }
        }
    }

    func testPitchLedgerCountsActualBallsStrikesAndRepeatedTwoStrikeFouls() throws {
        var game = try game()
        let pitcher = game.home.starterID
        try script(.walk, in: &game)
        let fouls = [ManagerMatchPitch.calledStrike, .calledStrike] + Array(repeating: .foul, count: 10) + [.swingingStrike]
        try script(.strikeout, in: &game, pitches: fouls)
        XCTAssertEqual(game.pitchingStats(for: pitcher).pitches, 17)
        XCTAssertEqual(game.events[0].pitchCount, 4); XCTAssertEqual(game.events[1].pitchCount, 13)
        XCTAssertEqual(game.pitchingStats(for: pitcher).walks, 1); XCTAssertEqual(game.pitchingStats(for: pitcher).strikeouts, 1)
        try game.validate()
    }

    func testExplicitNineTenTwelveInningCapsAllowScorelessDrawWithoutAutomaticRunners() throws {
        for maximum in [9, 10, 12] {
            var game = try game(maximum: maximum)
            try retireUntil(18, in: &game)
            XCTAssertEqual(game.complete, maximum == 9)
            XCTAssertTrue(game.bases.allSatisfy { $0 == nil })
            try retireUntil(maximum * 2, in: &game)
            XCTAssertTrue(game.complete); XCTAssertEqual(game.half, maximum * 2)
            XCTAssertEqual(game.homeScore, 0); XCTAssertEqual(game.awayScore, 0)
            XCTAssertEqual(game.events.count, maximum * 6)
            XCTAssertTrue(game.events.allSatisfy { $0.basesBefore.allSatisfy { $0 == nil } && $0.scored.isEmpty })
            try game.validate()
        }
    }

    func testHomeLeadSkipsNinthBottomAndLeavesItsInningCellUnplayed() throws {
        var game = try game(maximum: 12)
        try retireUntil(1, in: &game)
        try script(.homeRun, in: &game)
        try retireUntil(17, in: &game)
        XCTAssertTrue(game.complete); XCTAssertEqual(game.half, 17)
        XCTAssertEqual(game.homeScore, 1); XCTAssertEqual(game.awayScore, 0)
        XCTAssertNil(game.inningRuns[17]); XCTAssertFalse(game.events.contains { $0.half == 17 })
        try game.validate()
    }

    func testBasesLoadedWalkOffCountsWinningRunnerAndCompleteAdvanceIsReadOnly() throws {
        var game = try game(maximum: 12)
        try retireUntil(17, in: &game)
        for _ in 0..<3 { try script(.walk, in: &game) }
        let winner = try XCTUnwrap(game.bases[2])
        try script(.walk, in: &game)
        XCTAssertTrue(game.complete); XCTAssertEqual(game.half, 17)
        XCTAssertEqual(game.homeScore, 1); XCTAssertEqual(game.events.last?.scored, [winner])
        XCTAssertTrue(game.bases.allSatisfy { $0 == nil })
        let complete = game
        try ManagerMatchEngine.advancePlateAppearance(&game); try ManagerMatchEngine.finish(&game)
        XCTAssertEqual(game, complete); try game.validate()
    }

    func testWalkOffHomeRunCountsEveryActualRunnerAndBatter() throws {
        var game = try game(maximum: 10)
        try retireUntil(17, in: &game)
        for _ in 0..<3 { try script(.walk, in: &game) }
        let expected = game.bases.reversed().compactMap { $0 } + [game.home.lineup.battingOrder[game.homeOrder]]
        try script(.homeRun, in: &game)
        XCTAssertTrue(game.complete); XCTAssertEqual(game.homeScore, 4)
        XCTAssertEqual(game.events.last?.scored, expected); XCTAssertEqual(game.events.last?.rbi, 4)
        try game.validate()
    }

    func testThirdOutClearsStrandedRunnerAndDoesNotAwardGroundOutRun() throws {
        var game = try game()
        try script(.walk, in: &game)
        try script(.strikeout, in: &game); try script(.strikeout, in: &game)
        try script(.groundOut, in: &game)
        XCTAssertEqual(game.half, 1); XCTAssertEqual(game.outs, 0)
        XCTAssertTrue(game.bases.allSatisfy { $0 == nil }); XCTAssertEqual(game.awayScore, 0)
        XCTAssertEqual(game.pitchingStats(for: game.home.starterID).outs, 3)
        try game.validate()
    }

    func testTamperedScoreBaseRNGAndEventIdentityCannotResume() throws {
        let initial = try game()
        var invalid = initial; invalid.homeScore = 1
        XCTAssertThrowsError(try invalid.validate())
        invalid = initial; invalid.bases[0] = UUID()
        XCTAssertThrowsError(try invalid.validate())
        invalid = initial; invalid.rngState = 99
        XCTAssertThrowsError(try invalid.validate())
        var resolved = initial; try ManagerMatchEngine.advancePlateAppearance(&resolved)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(resolved)) as? [String: Any])
        var events = try XCTUnwrap(json["events"] as? [[String: Any]])
        events[0]["batterID"] = UUID().uuidString; json["events"] = events
        let bad = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertThrowsError(try bad.validate())
        var copy = bad
        XCTAssertThrowsError(try ManagerMatchEngine.advancePlateAppearance(&copy))
        XCTAssertEqual(copy, bad)
    }

    func testSafetyCapsThrowWithoutManufacturedOutsOrPartialProgress() throws {
        var game = try game(), original = game
        XCTAssertThrowsError(try ManagerMatchEngine.advancePlateAppearance(&game, maximumPitches: 0))
        XCTAssertEqual(game, original)
        XCTAssertThrowsError(try ManagerMatchEngine.finish(&game, maxPA: 1))
        XCTAssertEqual(game, original)
        original = game
        XCTAssertThrowsError(try ManagerMatchEngine.finish(&game, maxPA: 0))
        XCTAssertEqual(game, original)
    }

    func testRawAxisProjectionUsesContactPowerDisciplineMentalAndPitchingAbilities() throws {
        let game = try game()
        let batter = try XCTUnwrap(game.away.player(game.away.lineup.battingOrder[0]))
        let pitcher = try XCTUnwrap(game.home.player(game.home.starterID))
        let base = ManagerMatchEngine.project(batter: batter, pitcher: pitcher, pitches: 300, pressure: true)
        var bat = batter; bat.abilities.contact = 100
        XCTAssertGreaterThanOrEqual(ManagerMatchEngine.project(batter: bat, pitcher: pitcher, pitches: 300, pressure: true).contactChance, base.contactChance)
        bat = batter; bat.abilities.power = 100
        XCTAssertGreaterThan(ManagerMatchEngine.project(batter: bat, pitcher: pitcher, pitches: 300, pressure: true).homeRunChance, base.homeRunChance)
        bat = batter; bat.abilities.discipline = 100
        XCTAssertLessThan(ManagerMatchEngine.project(batter: bat, pitcher: pitcher, pitches: 300, pressure: true).chaseChance, base.chaseChance)
        bat = batter; bat.abilities.mental = 100
        XCTAssertGreaterThanOrEqual(ManagerMatchEngine.project(batter: bat, pitcher: pitcher, pitches: 300, pressure: true).contactChance, base.contactChance)
        for key in [\ManagerWorldAbilities.velocity, \.stuff, \.breaking, \.mental, \.stamina] {
            var arm = pitcher; arm.abilities[keyPath: key] = 100
            XCTAssertGreaterThanOrEqual(ManagerMatchEngine.project(batter: batter, pitcher: arm, pitches: 300, pressure: true).pitchQuality, base.pitchQuality)
        }
        var arm = pitcher; arm.abilities.control = 100
        XCTAssertGreaterThan(ManagerMatchEngine.project(batter: batter, pitcher: arm, pitches: 300, pressure: true).zoneChance, base.zoneChance)
    }

    func testCompactLedgerDoesNotPersistMotionNodesOrInventedPitchTypes() throws {
        var game = try game(seed: 9)
        try ManagerMatchEngine.finish(&game)
        let bytes = try JSONEncoder().encode(game), text = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        XCTAssertFalse(text.contains("\"nodes\"")); XCTAssertFalse(text.contains("\"pitchCode\""))
        XCTAssertFalse(text.contains("npc-v1/")); XCTAssertLessThan(bytes.count, 1_000_000)
    }

    private func fairEvent(in game: ManagerMatchGame, outcome: ManagerMatchOutcome, after: [UUID?],
                           scored: [UUID] = [], retired: [UUID] = [], safeBase: Int,
                           thirdOut: ManagerThirdOut = .none) throws -> ManagerMatchEvent {
        let batter = game.battingTeam.lineup.battingOrder[game.nextOrder]
        let pitches: [ManagerMatchPitch] = [.inPlay]
        var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter,
            pitcherID: game.defendingTeam.starterID, pitches: pitches, outcome: outcome, outsBefore: game.outs,
            outsAdded: retired.count, basesBefore: game.bases, basesAfter: after, scored: scored, retired: retired,
            rbi: scored.count, fielderID: game.defendingTeam.lineup.defense["SS"],
            rngBefore: game.rngState,
            rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: outcome))
        event.batterSafeBase = safeBase; event.thirdOut = thirdOut
        return event
    }

    func testThirdOutNonForceTagKeepsEarlierRunWhileForceCancelsIt() throws {
        var game = try game()
        let first = game.battingTeam.lineup.battingOrder[game.nextOrder]
        try game.record(fairEvent(in: game, outcome: .double, after: [nil, first, nil], safeBase: 2))
        let second = game.battingTeam.lineup.battingOrder[game.nextOrder]
        try game.record(fairEvent(in: game, outcome: .double, after: [nil, second, first], safeBase: 2))
        try script(.strikeout, in: &game); try script(.strikeout, in: &game)
        let event = try fairEvent(in: game, outcome: .fieldersChoice, after: [nil, nil, nil],
                                 scored: [first], retired: [second], safeBase: 1, thirdOut: .tag)
        var forced = event; forced.thirdOut = .force
        var invalid = game
        XCTAssertThrowsError(try invalid.record(forced)); XCTAssertEqual(invalid, game)
        try game.record(event)
        XCTAssertEqual(game.awayScore, 1); XCTAssertEqual(game.half, 1)
        try game.validate()
    }

    func testWalkOffFairHitCreditsOnlyWinningRunnerNecessaryBases() throws {
        let original = try game()
        var attackers = original.home.players, defenders = original.away.players
        for index in attackers.indices { attackers[index].abilities.speed = 100 }
        for index in defenders.indices {
            defenders[index].abilities.speed = 0; defenders[index].abilities.defense = 0; defenders[index].abilities.arm = 0
        }
        let home = ManagerMatchTeam(teamID: original.home.teamID, players: attackers,
                                   lineup: original.home.lineup, starterID: original.home.starterID)
        let away = ManagerMatchTeam(teamID: original.away.teamID, players: defenders,
                                   lineup: original.away.lineup, starterID: original.away.starterID)
        var game = try ManagerMatchEngine.make(fixture: original.fixture, home: home, away: away,
                                              rules: original.rules, seed: 0)
        try retireUntil(17, in: &game)
        for _ in 0..<3 { try script(.walk, in: &game) }
        let batterID = game.battingTeam.lineup.battingOrder[game.nextOrder]
        func runner(_ id: UUID) throws -> FieldRunnerProfile {
            let player = try XCTUnwrap(game.battingTeam.player(id))
            return FieldRunnerProfile(speed: player.abilities.speed, responsiblePitcher: game.defendingTeam.starterID.uuidString,
                                      id: id.uuidString)
        }
        let before = try game.bases.map { try $0.map { try runner($0) } }
        let hitter = try runner(batterID), fielders = try away.fielders()
        var source: MatchDetailedPlay?
        search: for y in [65.0, 80.0, 95.0] {
            for x in [-28.0, 0.0, 28.0] {
                for flight in [2.0, 4.0, 6.0] {
                    let play = DetailedFieldRules.resolve(half: game.half, order: game.nextOrder,
                        landing: FieldPoint(x: x, y: y), flight: flight, runners: before, batter: hitter, outs: game.outs,
                        stats: nil, defending: false, ownBatter: false, doublePlayEnabled: true, groundBall: true,
                        relayEnabled: true, npc: fielders, continuationEnabled: true)
                    if play.hitBases >= 2 && play.runs > 0 {
                        source = play; break search
                    }
                }
            }
        }
        let play = try XCTUnwrap(source)
        let pitches: [ManagerMatchPitch] = [.inPlay]
        let event = try ManagerMatchEngine.compact(play, in: game, batter: batterID, pitcher: away.starterID,
            pitches: pitches, fielder: UUID(uuidString: fielders[play.fielder].id),
            rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: .single))
        XCTAssertGreaterThanOrEqual(play.hitBases, 2)
        XCTAssertEqual(event.outcome, .single); XCTAssertEqual(event.scored.count, 1)
        var stoppedAtFirst = game
        try stoppedAtFirst.record(fairEvent(in: stoppedAtFirst, outcome: .single,
            after: [nil, nil, nil], scored: event.scored, safeBase: max(2, event.batterSafeBase)))
        XCTAssertTrue(stoppedAtFirst.complete); try stoppedAtFirst.validate()
        try game.record(event)
        XCTAssertTrue(game.complete); XCTAssertEqual(game.battingStats(for: batterID).hits, 1)
        XCTAssertEqual(game.battingStats(for: batterID).doubles, 0); XCTAssertEqual(game.battingStats(for: batterID).triples, 0)
        try game.validate()
    }

    func testWalkOffRunnersBetweenTheSameBagsDoNotCreateDuplicateOccupancy() throws {
        let original = try game()
        var attackers = original.home.players, defenders = original.away.players
        let slowSecond = original.home.lineup.battingOrder[7]
        for index in attackers.indices { attackers[index].abilities.speed = attackers[index].id == slowSecond ? 0 : 100 }
        for index in defenders.indices {
            defenders[index].abilities.speed = 0; defenders[index].abilities.defense = 0; defenders[index].abilities.arm = 0
        }
        let home = ManagerMatchTeam(teamID: original.home.teamID, players: attackers, lineup: original.home.lineup, starterID: original.home.starterID)
        let away = ManagerMatchTeam(teamID: original.away.teamID, players: defenders, lineup: original.away.lineup, starterID: original.away.starterID)
        var game = try ManagerMatchEngine.make(fixture: original.fixture, home: home, away: away, rules: original.rules, seed: 0)
        try script(.homeRun, in: &game); try retireUntil(17, in: &game)
        for _ in 0..<3 { try script(.walk, in: &game) }
        XCTAssertEqual(game.bases[1], slowSecond); XCTAssertEqual(game.homeScore, 0); XCTAssertEqual(game.awayScore, 1)
        let batter = game.battingTeam.lineup.battingOrder[game.nextOrder], pitcher = away.starterID
        func runner(_ id: UUID) throws -> FieldRunnerProfile {
            let player = try XCTUnwrap(game.battingTeam.player(id))
            return FieldRunnerProfile(speed: player.abilities.speed, responsiblePitcher: pitcher.uuidString, id: id.uuidString)
        }
        let before = try game.bases.map { try $0.map { try runner($0) } }, fielders = try away.fielders()
        let play = DetailedFieldRules.resolve(half: game.half, order: game.nextOrder, landing: FieldPoint(x: 0, y: 95),
            flight: 6, runners: before, batter: try runner(batter), outs: game.outs, stats: nil, defending: false,
            ownBatter: false, doublePlayEnabled: true, groundBall: true, relayEnabled: true, npc: fielders, continuationEnabled: true)
        let scoring = play.runners.filter { !$0.out && $0.destination == 4 }.sorted { $0.arrival < $1.arrival }
        XCTAssertGreaterThanOrEqual(scoring.count, 2)
        let winningAt = scoring[1].arrival
        let inFlight = play.runners.filter { $0.from <= 1 && !$0.out && $0.arrival(at: 3).map { $0 <= winningAt } == true }
        XCTAssertEqual(inFlight.count, 2, "Two runners legitimately pass third before the winning run; they do not share a live bag.")
        let pitches: [ManagerMatchPitch] = [.inPlay]
        let event = try ManagerMatchEngine.compact(play, in: game, batter: batter, pitcher: pitcher, pitches: pitches,
            fielder: UUID(uuidString: fielders[play.fielder].id),
            rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: .double))
        try game.record(event)
        XCTAssertTrue(game.complete); XCTAssertEqual(game.homeScore, 2); XCTAssertEqual(game.awayScore, 1)
        XCTAssertTrue(game.bases.allSatisfy { $0 == nil }); XCTAssertTrue(event.basesAfter.allSatisfy { $0 == nil })
        XCTAssertEqual(event.scored, Array(scoring.prefix(2)).compactMap { $0.profile.id.flatMap(UUID.init(uuidString:)) })
        XCTAssertEqual(game.battingStats(for: batter).doubles, 1); try game.validate()
    }

    func testHitKindAndCombinedRNGTamperingAreRejected() throws {
        var game = try game()
        let batter = game.battingTeam.lineup.battingOrder[game.nextOrder]
        try game.record(fairEvent(in: game, outcome: .single, after: [batter, nil, nil], safeBase: 1))
        try game.validate()
        let data = try JSONEncoder().encode(game)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var events = try XCTUnwrap(json["events"] as? [[String: Any]])
        events[0]["outcome"] = "triple"; json["events"] = events
        var invalid = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertThrowsError(try invalid.validate())
        json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        events = try XCTUnwrap(json["events"] as? [[String: Any]])
        events[0]["rngAfter"] = game.rngState &+ 1; json["events"] = events; json["rngState"] = game.rngState &+ 1
        invalid = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertThrowsError(try invalid.validate())
    }

    func testTrainingBattingFatiguePreservesLegacyAndOnlyChangesThreeBattingAbilities() throws {
        let world = try world()
        var batter = try XCTUnwrap(world.players.first { $0.role == .batter })
        batter.fatigue = 60
        XCTAssertEqual(ManagerMatchEngine.effectiveBatter(batter, plateAppearances: 5, policyVersion: nil), batter)
        let effective = ManagerMatchEngine.effectiveBatter(batter, plateAppearances: 5, policyVersion: 1)
        let factor = 0.875
        XCTAssertEqual(effective.abilities.contact, batter.abilities.contact * factor, accuracy: 0.0000001)
        XCTAssertEqual(effective.abilities.power, batter.abilities.power * factor, accuracy: 0.0000001)
        XCTAssertEqual(effective.abilities.discipline, batter.abilities.discipline * factor, accuracy: 0.0000001)
        var expected = batter
        expected.abilities.contact *= factor; expected.abilities.power *= factor; expected.abilities.discipline *= factor
        XCTAssertEqual(effective, expected)
        XCTAssertEqual(batter.fatigue, 60)
        XCTAssertEqual(ManagerMatchEngine.effectiveBatter(batter, plateAppearances: 200, policyVersion: 1).abilities.contact,
                       batter.abilities.contact * 0.7, accuracy: 0.0000001)
    }

    func testVersionedBattingPolicyAndLegacyContinueWithIdenticalSavedRNGAfterReopen() throws {
        let world = try world(), fixture = try XCTUnwrap(world.controlledFixtures.first)
        func tiredTeam(_ id: String) throws -> ManagerMatchTeam {
            let original = try team(id, in: world)
            var players = original.players
            for i in players.indices where players[i].role == .batter { players[i].fatigue = 70 }
            return ManagerMatchTeam(teamID: id, players: players, lineup: original.lineup, starterID: original.starterID)
        }
        for rules in [ManagerMatchRules(maximumInnings: 9),
                      ManagerMatchRules(version: 2, maximumInnings: 9, battingFatigueVersion: 1)] {
            var current = try ManagerMatchEngine.make(fixture: fixture, home: tiredTeam(fixture.homeID),
                away: tiredTeam(fixture.awayID), rules: rules, seed: 7)
            try ManagerMatchEngine.advancePlateAppearance(&current)
            let data = try JSONEncoder().encode(current)
            var reopened = try JSONDecoder().decode(ManagerMatchGame.self, from: data)
            try reopened.validate()
            for _ in 0..<4 {
                try ManagerMatchEngine.advancePlateAppearance(&current)
                try ManagerMatchEngine.advancePlateAppearance(&reopened)
            }
            XCTAssertEqual(reopened, current)
            XCTAssertEqual(current.home.players, try tiredTeam(fixture.homeID).players)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let encodedRules = try XCTUnwrap(object["rules"] as? [String: Any])
            if rules.version == 1 { XCTAssertNil(encodedRules["battingFatigueVersion"]) }
            else { XCTAssertEqual(encodedRules["battingFatigueVersion"] as? Int, 1) }
        }
        XCTAssertThrowsError(try ManagerMatchRules(version: 1, maximumInnings: 9, battingFatigueVersion: 1).validate())
        XCTAssertThrowsError(try ManagerMatchRules(version: 2, maximumInnings: 9).validate())
        XCTAssertThrowsError(try ManagerMatchRules(version: 2, maximumInnings: 9, battingFatigueVersion: 2).validate())
    }

}
