import XCTest
@testable import BM

@MainActor final class ManagerPitchingTests: XCTestCase {
    override func setUpWithError() throws {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", args.contains("-app-entry-verification"),
              let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil, args.contains("empty") else {
            throw XCTSkip("새 UUID empty QA 호스트가 필요합니다.")
        }
        let evidence = XCTAttachment(string: "QA host: dev.bm.career.performanceqa\n-app-entry-verification\n-entry-session "
            + args[index + 1] + "\n-entry-scenario empty")
        evidence.name = "isolated-host-arguments"; evidence.lifetime = .keepAlways; add(evidence)
    }

    private func game(managedHome: Bool? = true, pitching: Bool = true, homeFatigue: Int = 0,
                      awayFatigue: Int = 0, bullpenFatigue: Int = 0) throws -> ManagerMatchGame {
        let career = ManagerCareer(id: UUID(uuidString: "A3590000-0000-4000-8000-000000000001")!, name: "교체 검사",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        let world = try ManagerWorldGeneration.make(for: career), fixture = try XCTUnwrap(world.controlledFixtures.first)
        func team(_ id: String, fatigue: Int) throws -> ManagerMatchTeam {
            var roster = world.roster(id)
            let lineup = ManagerLineupRules.suggest(roster: roster), starter = try XCTUnwrap(lineup.rotation.first)
            for index in roster.indices where roster[index].role == .pitcher {
                roster[index].abilities.stamina = 100
                roster[index].fatigue = roster[index].id == starter ? fatigue : bullpenFatigue
            }
            return ManagerMatchTeam(teamID: id, players: roster, lineup: lineup, starterID: starter)
        }
        let home = try team(fixture.homeID, fatigue: homeFatigue), away = try team(fixture.awayID, fatigue: awayFatigue)
        let managed = managedHome.map { $0 ? home.teamID : away.teamID }
        return try ManagerMatchEngine.make(fixture: fixture, home: home, away: away,
            rules: ManagerMatchRules(version: pitching ? 3 : 1, maximumInnings: 9, pitchingVersion: pitching ? 1 : nil),
            seed: 17, managedTeamID: managed)
    }

    /// Same checked ledger transitions as generated PAs; ten pitches makes the first workload exactly +3.
    private func plate(_ outcome: ManagerMatchOutcome, in game: inout ManagerMatchGame, fourPitchK: Bool = false) throws {
        if let candidate = ManagerPitchingRules.automaticCandidate(in: game) {
            try ManagerMatchEngine.applyPitcherChange(&game, to: candidate.id, source: .ai)
        }
        let batter = game.battingTeam.lineup.battingOrder[game.nextOrder]
        let walk = ManagerMatchGame.walk(game.bases, batter: batter)
        let pitches: [ManagerMatchPitch]
        switch outcome {
        case .walk: pitches = [.ball, .ball, .ball, .ball]
        case .homeRun: pitches = [.inPlay]
        default: pitches = (fourPitchK ? [.ball] : []) + [.calledStrike, .calledStrike, .swingingStrike]
        }
        let out = outcome == .strikeout
        let scored = outcome == .walk ? walk.scored : outcome == .homeRun ? game.bases.reversed().compactMap { $0 } + [batter] : []
        let after: [UUID?] = outcome == .homeRun || (out && game.outs == 2) ? [nil, nil, nil]
            : outcome == .walk ? walk.bases : game.bases
        var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter,
            pitcherID: game.currentPitcherID(for: game.defendingTeam), pitches: pitches, outcome: outcome,
            outsBefore: game.outs, outsAdded: out ? 1 : 0, basesBefore: game.bases, basesAfter: after,
            scored: scored, retired: out ? [batter] : [], rbi: scored.count, fielderID: nil,
            rngBefore: game.rngState, rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: outcome))
        if out && game.outs == 2 { event.thirdOut = .strikeout }
        try game.record(event)
    }

    private func retireHalf(_ game: inout ManagerMatchGame, tenPitches: Bool = false) throws {
        let half = game.half
        try plate(.strikeout, in: &game, fourPitchK: tenPitches)
        while game.half == half && !game.complete { try plate(.strikeout, in: &game) }
    }

    private func reach(_ half: Int, in game: inout ManagerMatchGame) throws {
        while game.half < half && !game.complete { try retireHalf(&game) }
    }

    private func mutateJSON(_ game: ManagerMatchGame, _ update: (inout [String: Any]) throws -> Void) throws -> ManagerMatchGame {
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(game)) as? [String: Any])
        try update(&value)
        return try JSONDecoder().decode(ManagerMatchGame.self, from: JSONSerialization.data(withJSONObject: value))
    }

    func testRuleVersionsRequireOptionalPitchingAndKeepLegacyAbsent() throws {
        try ManagerMatchRules(maximumInnings: 9).validate()
        try ManagerMatchRules(version: 2, maximumInnings: 9, battingFatigueVersion: 1).validate()
        try ManagerMatchRules(version: 3, maximumInnings: 9, pitchingVersion: 1).validate()
        try ManagerMatchRules(version: 3, maximumInnings: 9, battingFatigueVersion: 1, pitchingVersion: 1).validate()
        for rule in [ManagerMatchRules(version: 1, maximumInnings: 9, pitchingVersion: 1),
                     ManagerMatchRules(version: 2, maximumInnings: 9, battingFatigueVersion: 1, pitchingVersion: 1),
                     ManagerMatchRules(version: 3, maximumInnings: 9),
                     ManagerMatchRules(version: 3, maximumInnings: 9, battingFatigueVersion: 2, pitchingVersion: 1),
                     ManagerMatchRules(version: 3, maximumInnings: 9, pitchingVersion: 2)] {
            XCTAssertThrowsError(try rule.validate())
        }
    }

    func testLegacyAbsentRoundTripAndStarterOnlyExecutionStayUnchanged() throws {
        var legacy = try game(pitching: false, homeFatigue: 100, awayFatigue: 100)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        XCTAssertNil(json["pitching"])
        let rules = try XCTUnwrap(json["rules"] as? [String: Any]); XCTAssertNil(rules["pitchingVersion"])
        let original = legacy
        try ManagerMatchEngine.finish(&legacy)
        XCTAssertNil(legacy.pitching)
        XCTAssertTrue(legacy.events.allSatisfy { event in
            event.pitcherID == (event.half.isMultiple(of: 2) ? legacy.home.starterID : legacy.away.starterID)
        })
        var same = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(original))
        try ManagerMatchEngine.finish(&same); XCTAssertEqual(same, legacy)
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&same, to: legacy.home.players[0].id, source: .manual))
    }

    func testManualChangeOnlyAtOwnDefendingBoundaryAfterFirstAppearance() throws {
        var game = try game()
        let incoming = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        XCTAssertFalse(game.canChangePitcher(teamID: game.home.teamID))
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .manual))
        try plate(.strikeout, in: &game)
        XCTAssertFalse(game.canChangePitcher(teamID: game.home.teamID))
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .manual))
        try reach(1, in: &game)
        XCTAssertFalse(game.canChangePitcher(teamID: game.home.teamID))
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .manual))
        try reach(2, in: &game)
        XCTAssertTrue(game.canChangePitcher(teamID: game.home.teamID))
        try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .manual)
        XCTAssertEqual(game.currentPitcherID(for: game.home), incoming)
    }

    func testChangeHasNoRNGScorePAOrBattingOrderEffectAndKeepsStarterRotation() throws {
        var game = try game(); try reach(2, in: &game)
        let before = game, incoming = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .manual)
        XCTAssertEqual(game.rngState, before.rngState); XCTAssertEqual(game.events, before.events)
        XCTAssertEqual(game.half, before.half); XCTAssertEqual(game.outs, before.outs); XCTAssertEqual(game.bases, before.bases)
        XCTAssertEqual(game.homeScore, before.homeScore); XCTAssertEqual(game.awayScore, before.awayScore)
        XCTAssertEqual(game.homeOrder, before.homeOrder); XCTAssertEqual(game.awayOrder, before.awayOrder)
        XCTAssertEqual(game.home, before.home); XCTAssertEqual(game.away, before.away)
        XCTAssertEqual(game.pitching?.changes.count, 1)
        try game.validate()
    }

    func testSevenBullpenExcludeRotationFourWaitingStartersForeignBatterAndCurrent() throws {
        var game = try game(); try reach(2, in: &game)
        let relievers = game.availableRelievers(teamID: game.home.teamID)
        XCTAssertEqual(relievers.count, 7)
        XCTAssertTrue(Set(relievers.map(\.id)).isDisjoint(with: Set(game.home.lineup.rotation)))
        let prohibited = game.home.lineup.rotation + [game.home.lineup.battingOrder[0], game.away.starterID, UUID()]
        for id in prohibited {
            let before = game
            XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: id, source: .manual))
            XCTAssertEqual(game, before)
        }
    }

    func testSameHalfSecondChangeAndExitedPitcherReentryAreRejected() throws {
        var game = try game(); try reach(2, in: &game)
        let first = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        try ManagerMatchEngine.applyPitcherChange(&game, to: first, source: .manual)
        let second = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        let changed = game
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: second, source: .manual))
        XCTAssertEqual(game, changed)
        try reach(4, in: &game)
        try ManagerMatchEngine.applyPitcherChange(&game, to: second, source: .manual)
        try reach(6, in: &game)
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: first, source: .manual))
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: game.home.starterID, source: .manual))
        XCTAssertEqual(game.availableRelievers(teamID: game.home.teamID).count, 5)
    }

    func testAllSevenCanBeUsedOnceAndExhaustionLeavesCurrentPitcher() throws {
        var game = try game()
        for half in stride(from: 2, through: 14, by: 2) {
            try reach(half, in: &game)
            let next = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first)
            try ManagerMatchEngine.applyPitcherChange(&game, to: next.id, source: .manual)
        }
        try reach(16, in: &game)
        let current = game.currentPitcherID(for: game.home)
        XCTAssertEqual(game.pitching?.changes.filter { $0.teamID == game.home.teamID }.count, 7)
        XCTAssertTrue(game.availableRelievers(teamID: game.home.teamID).isEmpty)
        XCTAssertFalse(game.canChangePitcher(teamID: game.home.teamID))
        try ManagerMatchEngine.advanceHalfInning(&game)
        XCTAssertEqual(game.currentPitcherID(for: game.home), current)
        try game.validate()
    }

    func testCurrentRelieverReplacesOnlyPitcherDefenderAndNeverDH() throws {
        var game = try game(); try reach(2, in: &game)
        let before = try game.home.fielders(), incoming = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .manual)
        let after = try game.home.fielders(pitcherID: game.currentPitcherID(for: game.home))
        XCTAssertEqual(after[0].id, incoming.uuidString); XCTAssertEqual(after[0].position, "P")
        XCTAssertEqual(after.dropFirst(), before.dropFirst())
        XCTAssertFalse(game.home.lineup.battingOrder.contains(incoming))
        XCTAssertThrowsError(try game.home.fielders(pitcherID: game.home.lineup.battingOrder[0]))
    }

    func testWorkloadThresholdThirtyNineFortyFortyOneUsesUnroundedActualPitches() throws {
        for (fatigue, expected) in [(36, false), (37, true), (38, true)] {
            var game = try game(managedHome: false, homeFatigue: fatigue)
            try retireHalf(&game, tenPitches: true); try retireHalf(&game)
            let pitcher = try XCTUnwrap(game.home.player(game.home.starterID))
            XCTAssertEqual(game.pitchingStats(for: pitcher.id).pitches, 10)
            XCTAssertEqual(ManagerPitchingRules.workload(for: pitcher, in: game), Double(fatigue + 3), accuracy: 0.0000001)
            XCTAssertEqual(ManagerPitchingRules.automaticCandidate(in: game) != nil, expected)
        }
    }

    func testAIRequiresStrictlyLowerBurdenAndDoesNotChangeAtEqualOrHigherFatigue() throws {
        var game = try game(managedHome: false, homeFatigue: 37, bullpenFatigue: 40)
        try retireHalf(&game, tenPitches: true); try retireHalf(&game)
        XCTAssertNil(ManagerPitchingRules.automaticCandidate(in: game))
        let previous = game.currentPitcherID(for: game.home)
        try ManagerMatchEngine.advancePlateAppearance(&game)
        XCTAssertEqual(game.currentPitcherID(for: game.home), previous)
        XCTAssertTrue(game.pitching?.changes.isEmpty == true)
    }

    func testAICandidateOrderUsesFatigueThenStuffThenControlThenStableUUID() throws {
        let source = try game(managedHome: false, homeFatigue: 80)
        var players = source.home.players
        let ids = source.availableRelievers(teamID: source.home.teamID).map(\.id)
        for index in players.indices where ids.contains(players[index].id) {
            players[index].fatigue = 20; players[index].abilities.stuff = 60; players[index].abilities.control = 60
        }
        func ready(_ players: [ManagerWorldPlayer]) throws -> ManagerMatchGame {
            let home = ManagerMatchTeam(teamID: source.home.teamID, players: players, lineup: source.home.lineup, starterID: source.home.starterID)
            var game = try ManagerMatchEngine.make(fixture: source.fixture, home: home, away: source.away,
                rules: source.rules, seed: source.seed, managedTeamID: source.away.teamID)
            try retireHalf(&game); try retireHalf(&game); return game
        }
        XCTAssertEqual(ManagerPitchingRules.automaticCandidate(in: try ready(players))?.id,
                       ids.sorted { $0.uuidString < $1.uuidString }.first)
        let a = try XCTUnwrap(players.firstIndex { $0.id == ids[0] }), b = try XCTUnwrap(players.firstIndex { $0.id == ids[1] })
        players[a].abilities.control = 90
        XCTAssertEqual(ManagerPitchingRules.automaticCandidate(in: try ready(players))?.id, ids[0])
        players[b].abilities.stuff = 61
        XCTAssertEqual(ManagerPitchingRules.automaticCandidate(in: try ready(players))?.id, ids[1])
        players[a].fatigue = 19
        XCTAssertEqual(ManagerPitchingRules.automaticCandidate(in: try ready(players))?.id, ids[0])
    }

    func testAIExecutesBeforeNextHalfFirstPAAndManagedTeamIsNeverAutomatic() throws {
        var opponent = try game(managedHome: false, homeFatigue: 80)
        try reach(2, in: &opponent)
        let expected = try XCTUnwrap(ManagerPitchingRules.automaticCandidate(in: opponent)), before = opponent
        try ManagerMatchEngine.advancePlateAppearance(&opponent)
        XCTAssertEqual(opponent.events.last?.pitcherID, expected.id)
        XCTAssertEqual(opponent.pitching?.changes.last?.eventCount, before.events.count)
        XCTAssertEqual(opponent.pitching?.changes.last?.source, .ai)
        XCTAssertEqual(opponent.pitching?.changes.last?.reason, .workload)
        var managed = try game(homeFatigue: 80)
        try reach(2, in: &managed)
        XCTAssertNil(ManagerPitchingRules.automaticCandidate(in: managed))
        try ManagerMatchEngine.advancePlateAppearance(&managed)
        XCTAssertEqual(managed.events.last?.pitcherID, managed.home.starterID)
    }

    func testManualCannotControlOpponentAndAIRequestCannotControlManagedTeam() throws {
        var game = try game(homeFatigue: 80, awayFatigue: 80)
        try reach(2, in: &game)
        let incoming = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .ai))
        try reach(3, in: &game)
        let opponent = try XCTUnwrap(game.availableRelievers(teamID: game.away.teamID).first).id
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: opponent, source: .manual))
    }

    func testBothUnmanagedTeamsShareAIPolicyInFinishAndStepExecution() throws {
        let original = try game(managedHome: nil, homeFatigue: 80, awayFatigue: 80)
        var finished = original, stepped = original
        try ManagerMatchEngine.finish(&finished)
        while !stepped.complete { try ManagerMatchEngine.advancePlateAppearance(&stepped) }
        XCTAssertEqual(finished, stepped)
        let changedTeams = Set(finished.pitching?.changes.map(\.teamID) ?? [])
        XCTAssertEqual(changedTeams, Set([finished.home.teamID, finished.away.teamID]))
        XCTAssertTrue(finished.pitching?.changes.allSatisfy { $0.source == .ai } == true)
        try finished.validate()
    }

    func testHalfCommandMatchesIndividualStepsAndFailedBoundedCommandIsAtomic() throws {
        let original = try game(managedHome: false, homeFatigue: 80)
        var bounded = original
        XCTAssertThrowsError(try ManagerMatchEngine.advanceHalfInning(&bounded, maxPA: 1))
        XCTAssertEqual(bounded, original)
        var halves = original, steps = original
        try ManagerMatchEngine.advanceHalfInning(&halves)
        while steps.half == original.half && !steps.complete { try ManagerMatchEngine.advancePlateAppearance(&steps) }
        XCTAssertEqual(halves, steps)
        try reach(2, in: &bounded)
        let before = bounded
        XCTAssertThrowsError(try ManagerMatchEngine.advancePlateAppearance(&bounded, maximumPitches: 0))
        XCTAssertEqual(bounded, before, "A failed PA must not leave even the AI decision behind.")
    }

    func testSplitPitchingStatsUseActualRelieverPitchesAndRunsOnlyInItsOwnHalf() throws {
        var game = try game()
        try plate(.homeRun, in: &game); try reach(2, in: &game)
        let starter = game.home.starterID, before = game.pitchingStats(for: starter)
        let incoming = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .manual)
        try plate(.walk, in: &game); try plate(.homeRun, in: &game); try retireHalf(&game)
        XCTAssertEqual(game.pitchingStats(for: starter), before)
        let relief = game.pitchingStats(for: incoming)
        XCTAssertEqual(relief.battersFaced, 5); XCTAssertEqual(relief.pitches, 14); XCTAssertEqual(relief.outs, 3)
        XCTAssertEqual(relief.runsAllowed, 2); XCTAssertEqual(relief.homeRuns, 1); XCTAssertEqual(relief.walks, 1)
        XCTAssertEqual(before.runsAllowed + relief.runsAllowed, game.awayScore)
        let pitcher = try XCTUnwrap(game.home.player(incoming))
        XCTAssertEqual(ManagerPitchingRules.workload(for: pitcher, in: game), 4.2, accuracy: 0.0000001)
        try game.validate()
    }

    func testMidHalfWithRunnerCannotChangeAndLeavesOriginalPitcherResponsibility() throws {
        var game = try game(); try reach(2, in: &game)
        try plate(.walk, in: &game)
        let before = game, next = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: next, source: .manual))
        XCTAssertEqual(game, before)
        try plate(.homeRun, in: &game)
        XCTAssertEqual(game.pitchingStats(for: game.home.starterID).runsAllowed, 2)
        XCTAssertEqual(game.pitchingStats(for: next).runsAllowed, 0)
    }

    func testChangedGameRoundTripReplayAndPrefixAreStable() throws {
        var game = try game(); try reach(2, in: &game)
        let empty = try XCTUnwrap(game.pitching), incoming = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .manual)
        let first = try XCTUnwrap(game.pitching)
        try ManagerMatchEngine.advanceHalfInning(&game)
        let decoded = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
        try decoded.validate(); XCTAssertEqual(decoded, game)
        XCTAssertTrue(first.preservesPrefix(of: empty))
        XCTAssertTrue(try XCTUnwrap(decoded.pitching).preservesPrefix(of: first))
        XCTAssertFalse(empty.preservesPrefix(of: first))
    }

    func testReplayRejectsChangedTimingOutgoingIncomingReasonAndDuplicateLog() throws {
        var game = try game(); try reach(2, in: &game)
        try ManagerMatchEngine.applyPitcherChange(&game, to: try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id,
                                                source: .manual)
        let updates: [(inout [String: Any]) -> Void] = [
            { $0["eventCount"] = 0 }, { $0["half"] = 1 }, { $0["teamID"] = game.away.teamID },
            { $0["outgoingID"] = game.away.starterID.uuidString }, { $0["incomingID"] = game.home.starterID.uuidString },
            { $0["source"] = "ai" }, { $0["reason"] = "workload" }
        ]
        for update in updates {
            let invalid = try mutateJSON(game) { json in
                var state = try XCTUnwrap(json["pitching"] as? [String: Any])
                var changes = try XCTUnwrap(state["changes"] as? [[String: Any]])
                update(&changes[0]); state["changes"] = changes; json["pitching"] = state
            }
            XCTAssertThrowsError(try invalid.validate())
        }
        let duplicated = try mutateJSON(game) { json in
            var state = try XCTUnwrap(json["pitching"] as? [String: Any])
            var changes = try XCTUnwrap(state["changes"] as? [[String: Any]])
            changes.append(changes[0]); state["changes"] = changes; json["pitching"] = state
        }
        XCTAssertThrowsError(try duplicated.validate())
    }

    func testReplayRejectsOmittedRequiredAIAndRuleStateMismatches() throws {
        var game = try game(managedHome: false, homeFatigue: 80)
        try reach(2, in: &game); try ManagerMatchEngine.advancePlateAppearance(&game)
        let missing = try mutateJSON(game) { json in
            var state = try XCTUnwrap(json["pitching"] as? [String: Any]); state["changes"] = []; json["pitching"] = state
        }
        XCTAssertThrowsError(try missing.validate())
        let noState = try mutateJSON(game) { $0.removeValue(forKey: "pitching") }
        XCTAssertThrowsError(try noState.validate())
        let wrongVersion = try mutateJSON(game) { json in
            var state = try XCTUnwrap(json["pitching"] as? [String: Any]); state["version"] = 2; json["pitching"] = state
        }
        XCTAssertThrowsError(try wrongVersion.validate())
        let wrongManaged = try mutateJSON(game) { json in
            var state = try XCTUnwrap(json["pitching"] as? [String: Any]); state["managedTeamID"] = "unknown"; json["pitching"] = state
        }
        XCTAssertThrowsError(try wrongManaged.validate())
    }

    func testCompletedGameRejectsManualChangeWithoutMutation() throws {
        var game = try game(); try ManagerMatchEngine.finish(&game)
        let before = game, incoming = try XCTUnwrap(game.availableRelievers(teamID: game.home.teamID).first).id
        XCTAssertThrowsError(try ManagerMatchEngine.applyPitcherChange(&game, to: incoming, source: .manual))
        XCTAssertEqual(game, before)
    }
}
