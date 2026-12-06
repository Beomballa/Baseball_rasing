import XCTest
@testable import BM

@MainActor final class ManagerTrainingTests: XCTestCase {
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

    private func career() -> ManagerCareer {
        ManagerCareer(id: UUID(uuidString: "A3560000-0000-4000-8000-000000000001")!, name: "한지훈", teamID: "pro-stars",
                      leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
    }
    private func world(date: String = "2026-04-02") throws -> ManagerWorld {
        var world = try ManagerWorldGeneration.make(for: career())
        world.gameDate = date
        return world
    }
    private func save(_ plan: ManagerTrainingPlan, in world: ManagerWorld) throws -> ManagerWorld {
        try ManagerTrainingRules.plannedWorld(ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, plan: plan), in: world)
    }
    /// Builds a date receipt for training-domain replay; store integration tests exercise real date commands.
    private func close(_ dates: [String], in world: ManagerWorld) throws -> ManagerWorld {
        var next = world
        let target = try GameDate(XCTUnwrap(dates.last)).adding(days: 1).description
        let command = ManagerAdvanceDateCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, kind: dates.count == 1 ? .oneDay : .nextGameDate)
        var play = world.play ?? ManagerSeasonPlay(adoptedAt: world.gameDate)
        play.receipts.append(ManagerPlayReceipt(command: .date(command), resultRevision: world.revision + 1,
            resultingGameDate: target, resultEventCount: nil, closedDates: dates,
            closedFixtureIDs: world.fixtures.filter { dates.contains($0.date) }.map(\.id)))
        next.play = play; next.gameDate = target; next.revision += 1
        let revision = next.revision
        try ManagerTrainingRules.applyClosedDates(dates, to: &next, resultRevision: revision)
        return next
    }
    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private func result(_ id: UUID, in results: [ManagerTrainingPlayerResult]) throws -> ManagerTrainingPlayerResult {
        try XCTUnwrap(results.first { $0.playerID == id })
    }
    private func team(_ id: String, in world: ManagerWorld) throws -> ManagerMatchTeam {
        let roster = world.roster(id), lineup = ManagerLineupRules.suggest(roster: roster)
        return ManagerMatchTeam(teamID: id, players: roster, lineup: lineup, starterID: try XCTUnwrap(lineup.rotation.first))
    }
    /// A valid nine-inning tie with exactly 100 actual pitches per starter: 81 strikeout pitches plus 19 fouls.
    private func completedGame(in world: ManagerWorld) throws -> ManagerMatchGame {
        let fixture = try XCTUnwrap(world.controlledFixtures.first)
        var game = try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID, in: world),
            away: team(fixture.awayID, in: world), rules: ManagerMatchRules(maximumInnings: 9), seed: 53)
        while !game.complete {
            let batter = game.battingTeam.lineup.battingOrder[game.nextOrder]
            let first = game.events.filter { $0.pitcherID == game.defendingTeam.starterID }.isEmpty
            let pitches: [ManagerMatchPitch] = [.calledStrike, .calledStrike]
                + Array(repeating: .foul, count: first ? 19 : 0) + [.swingingStrike]
            var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter,
                pitcherID: game.defendingTeam.starterID, pitches: pitches, outcome: .strikeout,
                outsBefore: game.outs, outsAdded: 1, basesBefore: game.bases, basesAfter: [nil, nil, nil],
                scored: [], retired: [batter], rbi: 0, fielderID: nil, rngBefore: game.rngState,
                rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: .strikeout))
            if game.outs == 2 { event.thirdOut = .strikeout }
            try game.record(event)
        }
        try game.validate()
        XCTAssertEqual(game.pitchingStats(for: game.home.starterID).pitches, 100)
        XCTAssertEqual(game.pitchingStats(for: game.away.starterID).pitches, 100)
        return game
    }
    private func workloadWorld(stamina: Double = 74) throws -> ManagerWorld {
        var world = try world(date: "2026-04-01")
        for index in world.players.indices where world.players[index].role == .pitcher {
            world.players[index].abilities.stamina = stamina
        }
        let game = try completedGame(in: world)
        world.play = ManagerSeasonPlay(adoptedAt: world.gameDate)
        world.play?.matches = [ManagerPlayedMatch(game: game, startCommand: nil, confirmation: nil,
            startedRevision: 1, completedRevision: 2,
            rotationBefore: [game.home.teamID: game.home.starterID, game.away.teamID: game.away.starterID],
            rotationAfter: try ManagerPlayedMatch(game: game, startCommand: nil, confirmation: nil,
                startedRevision: 1, completedRevision: 2, rotationBefore: [:], rotationAfter: [:]).followingStarters())]
        return world
    }

    func testPlanRejectsDuplicateForeignAndWrongRoleOverrides() throws {
        let world = try world(), roster = world.roster(world.controlledClubID)
        let batter = try XCTUnwrap(roster.first { $0.role == .batter }), pitcher = try XCTUnwrap(roster.first { $0.role == .pitcher })
        try ManagerTrainingPlan(focus: .balanced, overrides: [.init(playerID: batter.id, ability: .contact),
            .init(playerID: pitcher.id, ability: nil)]).validate(roster: roster)
        for plan in [ManagerTrainingPlan(overrides: [.init(playerID: UUID(), ability: nil)]),
                     ManagerTrainingPlan(overrides: [.init(playerID: batter.id, ability: .velocity)]),
                     ManagerTrainingPlan(overrides: [.init(playerID: pitcher.id, ability: .power)]),
                     ManagerTrainingPlan(overrides: [.init(playerID: batter.id, ability: .contact), .init(playerID: batter.id, ability: nil)])] {
            XCTAssertThrowsError(try plan.validate(roster: roster))
        }
    }

    func testFocusedOneHundredDaysAccumulatesThreeWithoutRoundingTheSavedAbility() throws {
        let world = try world(), own = try XCTUnwrap(world.roster(world.controlledClubID).first { $0.role == .batter })
        var players = world.players
        let index = try XCTUnwrap(players.firstIndex { $0.id == own.id })
        players[index].abilities.contact = 84
        let plan = ManagerTrainingPlan(overrides: [.init(playerID: own.id, ability: .contact)])
        for day in 0..<100 {
            players = try ManagerTrainingRules.day(date: GameDate("2026-04-02").adding(days: day).description,
                players: players, world: world, plan: plan).players
        }
        XCTAssertEqual(players[index].abilities.contact, 87, accuracy: 0.000000001)
        XCTAssertEqual(players[index].fatigue, 0)
        XCTAssertEqual(players[index].abilities.power, own.abilities.power)
    }

    func testBalancedGrowthDividesOneBudgetAcrossSixOrFourRatherThanMultiplyingIt() throws {
        let world = try world(), before = world.roster(world.controlledClubID)
        let computed = try ManagerTrainingRules.day(date: world.gameDate, players: world.players,
                                                    world: world, plan: ManagerTrainingPlan(focus: .balanced))
        for player in before {
            let row = try result(player.id, in: computed.results)
            XCTAssertEqual(row.changes.count, player.role == .batter ? 6 : 4)
            XCTAssertEqual(row.changes.reduce(0) { $0 + $1.after - $1.before }, 0.03, accuracy: 0.000000001)
            XCTAssertEqual(row.trainingCost, 4); XCTAssertEqual(row.recovery, 4); XCTAssertEqual(row.afterFatigue, 0)
        }
    }

    func testCapsGrowthAtOneHundredWithoutRedistributingClippedGrowth() throws {
        var world = try world()
        let index = try XCTUnwrap(world.players.firstIndex { $0.teamID == world.controlledClubID && $0.role == .batter })
        world.players[index].abilities.contact = 99.999
        world.players[index].abilities.power = 100
        let plan = ManagerTrainingPlan(focus: .skills)
        let row = try result(world.players[index].id, in: ManagerTrainingRules.day(date: world.gameDate,
            players: world.players, world: world, plan: plan).results)
        XCTAssertEqual(row.changes.first { $0.ability == .contact }?.after, 100)
        XCTAssertNil(row.changes.first { $0.ability == .power })
        let discipline = try XCTUnwrap(row.changes.first { $0.ability == .discipline })
        XCTAssertEqual(discipline.after - discipline.before, 0.01, accuracy: 0.000000001)
    }

    func testActualOneHundredPitchSnapshotProducesThirtyOneThenNineAndPreservesTheGame() throws {
        let world = try workloadWorld(), match = try XCTUnwrap(world.play?.matches.first)
        let starter = match.game.home.teamID == world.controlledClubID ? match.game.home.starterID : match.game.away.starterID
        let original = try encoded(match.game)
        let first = try ManagerTrainingRules.day(date: world.gameDate, players: world.players, world: world, plan: ManagerTrainingPlan())
        let firstRow = try result(starter, in: first.results)
        XCTAssertEqual(firstRow.gameCost, 35); XCTAssertEqual(firstRow.trainingCost, 0)
        XCTAssertEqual(firstRow.recovery, 4); XCTAssertEqual(firstRow.afterFatigue, 31)
        let next = try ManagerTrainingRules.day(date: "2026-04-02", players: first.players, world: world, plan: ManagerTrainingPlan())
        let nextRow = try result(starter, in: next.results)
        XCTAssertEqual(nextRow.gameCost, 0); XCTAssertEqual(nextRow.recovery, 22); XCTAssertEqual(nextRow.afterFatigue, 9)
        XCTAssertEqual(try encoded(match.game), original)
        let evidence = XCTAttachment(string: "starter=\(starter)\npitches=100\nstamina=74\ncost=\(firstRow.gameCost)\nfatigueAfterGameDay=\(firstRow.afterFatigue)\nfatigueAfterRestDay=\(nextRow.afterFatigue)\nfixture=\(match.game.fixture.id)\nevents=\(match.game.events.count)\nrng=\(match.game.rngState)")
        evidence.name = "training-actual-pitch-workload"; evidence.lifetime = .keepAlways; add(evidence)
    }

    func testPitchCostRoundsOnceAfterTotalActualPitchCountAtHalfBoundary() throws {
        let world = try workloadWorld(stamina: 52.5), match = try XCTUnwrap(world.play?.matches.first)
        let starter = match.game.home.starterID
        let row = try result(starter, in: ManagerTrainingRules.day(date: world.gameDate, players: world.players,
                                                                  world: world, plan: ManagerTrainingPlan()).results)
        XCTAssertEqual(match.game.pitchingStats(for: starter).pitches, 100)
        XCTAssertEqual(row.gameCost, 40); XCTAssertEqual(row.afterFatigue, 36)
    }

    func testActualPlateAppearancesChargeBattersWhileUnusedBenchAndBullpenRest() throws {
        var world = try workloadWorld(), match = try XCTUnwrap(world.play?.matches.first)
        for index in world.players.indices { world.players[index].fatigue = 30 }
        let team = match.game.home.teamID == world.controlledClubID ? match.game.home : match.game.away
        let batterID = team.lineup.battingOrder[0]
        let bench = try XCTUnwrap(team.players.first { $0.role == .batter && !team.lineup.battingOrder.contains($0.id) })
        let bullpen = try XCTUnwrap(team.players.first { $0.role == .pitcher && !team.lineup.rotation.contains($0.id) })
        let computed = try ManagerTrainingRules.day(date: world.gameDate, players: world.players, world: world, plan: ManagerTrainingPlan())
        let batter = try result(batterID, in: computed.results)
        XCTAssertEqual(batter.gameCost, match.game.battingStats(for: batterID).plateAppearances)
        XCTAssertEqual(batter.recovery, 4); XCTAssertEqual(batter.afterFatigue, 29)
        for id in [bench.id, bullpen.id] {
            let row = try result(id, in: computed.results)
            XCTAssertEqual(row.gameCost, 0); XCTAssertEqual(row.recovery, 22); XCTAssertEqual(row.afterFatigue, 8)
        }
    }

    func testGrowthUsesStartFatigueAndActualWorkloadOnceWithoutChangingBaseDownward() throws {
        var world = try world()
        let index = try XCTUnwrap(world.players.firstIndex { $0.teamID == world.controlledClubID && $0.role == .batter })
        world.players[index].fatigue = 60
        let player = world.players[index], plan = ManagerTrainingPlan(overrides: [.init(playerID: player.id, ability: .contact)])
        let computed = try ManagerTrainingRules.day(date: world.gameDate, players: world.players, world: world, plan: plan)
        let row = try result(player.id, in: computed.results), change = try XCTUnwrap(row.changes.first)
        XCTAssertEqual(ManagerTrainingRules.fatigueFactor(60), 0.9, accuracy: 0.000000001)
        XCTAssertEqual(change.after - change.before, 0.027, accuracy: 0.000000001)
        XCTAssertEqual(row.afterFatigue, 60)
        XCTAssertEqual(world.players[index], player)
    }

    func testOtherClubsUseSameWorkloadAndRecoveryButDoNotInventTrainingAI() throws {
        var world = try world()
        for index in world.players.indices { world.players[index].fatigue = 30 }
        let own = world.controlledClubID
        let result = try ManagerTrainingRules.day(date: world.gameDate, players: world.players, world: world,
                                                   plan: ManagerTrainingPlan(focus: .balanced))
        for row in result.results {
            let player = try XCTUnwrap(world.players.first { $0.id == row.playerID })
            if player.teamID == own {
                XCTAssertFalse(row.changes.isEmpty); XCTAssertEqual(row.afterFatigue, 30)
            } else {
                XCTAssertTrue(row.changes.isEmpty); XCTAssertEqual(row.trainingCost, 0)
                XCTAssertEqual(row.recovery, 22); XCTAssertEqual(row.afterFatigue, 8)
            }
        }
        XCTAssertEqual(result.players.count, 260); XCTAssertEqual(Set(result.results.map(\.id)).count, 260)
    }

    func testExplicitAdoptionPreservesOldPlayersAndPastGameDataWithoutBackfilling() throws {
        let original = try world(date: "2026-04-13")
        let adopted = try save(ManagerTrainingPlan(focus: .balanced), in: original)
        XCTAssertNil(original.training); XCTAssertEqual(original.version, 1)
        XCTAssertEqual(adopted.version, 2); XCTAssertEqual(adopted.training?.adoptedAt, "2026-04-13")
        XCTAssertEqual(adopted.training?.adoptedRevision, original.revision + 1)
        XCTAssertEqual(adopted.players, original.players); XCTAssertEqual(adopted.play, original.play)
        XCTAssertEqual(adopted.preparation, original.preparation); XCTAssertEqual(adopted.fixtures, original.fixtures)
        XCTAssertEqual(adopted.seed, original.seed); XCTAssertEqual(adopted.gameDate, original.gameDate)
        XCTAssertEqual(adopted.training?.days.count, 0)
        try adopted.training?.validate(in: adopted)
    }

    func testFiveDayJumpMatchesIndividualDatesAndLeavesArrivalDateUnprocessed() throws {
        let original = try save(ManagerTrainingPlan(focus: .balanced), in: world())
        let dates = (0..<5).map { try! GameDate("2026-04-02").adding(days: $0).description }
        let bulk = try close(dates, in: original)
        var individual = original
        for date in dates { individual = try close([date], in: individual) }
        XCTAssertEqual(bulk.gameDate, "2026-04-07"); XCTAssertEqual(bulk.players, individual.players)
        XCTAssertEqual(bulk.training?.days.map(\.date), dates)
        XCTAssertEqual(bulk.training?.days.map(\.players), individual.training?.days.map(\.players))
        XCTAssertFalse(bulk.training?.days.contains { $0.date == bulk.gameDate } == true)
        try bulk.validate(for: career()); try individual.validate(for: career())
    }

    func testPlanChangeAffectsOnlyFutureUnclosedDatesAndPreviewDoesNotWriteOrGrow() throws {
        let original = try save(ManagerTrainingPlan(focus: .balanced), in: world())
        let first = try close(["2026-04-02"], in: original), firstDay = try XCTUnwrap(first.training?.days.first)
        let changed = try save(ManagerTrainingPlan(), in: first)
        let bytes = try encoded(changed)
        let preview = try ManagerTrainingRules.preview(in: changed)
        XCTAssertEqual(preview.count, 260); XCTAssertTrue(preview.allSatisfy { $0.changes.isEmpty })
        XCTAssertEqual(try encoded(changed), bytes)
        let next = try close(["2026-04-03"], in: changed)
        XCTAssertEqual(next.training?.days.first, firstDay)
        XCTAssertTrue(next.training?.days.last?.players.allSatisfy { $0.changes.isEmpty } == true)
        try next.validate(for: career())
    }

    func testLedgerRejectsMissingDuplicateDayWrongPlanAndTamperedCurrentPlayer() throws {
        let valid = try close(["2026-04-02"], in: save(ManagerTrainingPlan(focus: .balanced), in: world()))
        try valid.validate(for: career())
        var missing = valid; missing.training?.days.removeAll()
        XCTAssertThrowsError(try missing.training?.validate(in: missing))
        var duplicate = valid; duplicate.training?.days.append(try XCTUnwrap(valid.training?.days.first))
        XCTAssertThrowsError(try duplicate.training?.validate(in: duplicate))
        var current = valid; current.players[0].abilities.contact += 1
        XCTAssertThrowsError(try current.training?.validate(in: current))
        var changed = valid; changed.training?.plan.focus = .rest
        XCTAssertThrowsError(try changed.training?.validate(in: changed))
        var wrongVersion = valid; wrongVersion.training?.version = 99
        XCTAssertThrowsError(try wrongVersion.training?.validate(in: wrongVersion))
        let day = try XCTUnwrap(valid.training?.days.first)
        var wrongCommand = valid
        wrongCommand.training?.days[0] = ManagerTrainingDay(date: day.date, resultRevision: day.resultRevision,
            planCommandID: UUID(), players: day.players)
        XCTAssertThrowsError(try wrongCommand.training?.validate(in: wrongCommand))
    }

    func testLedgerRejectsTamperedFatigueGrowthAndForeignParticipant() throws {
        let valid = try close(["2026-04-02"], in: save(ManagerTrainingPlan(focus: .balanced), in: world()))
        let day = try XCTUnwrap(valid.training?.days.first)
        let index = try XCTUnwrap(day.players.firstIndex { !$0.changes.isEmpty })
        let row = day.players[index]
        for replacement in [
            ManagerTrainingPlayerResult(playerID: row.playerID, beforeFatigue: 90, gameCost: row.gameCost,
                trainingCost: row.trainingCost, recovery: row.recovery, afterFatigue: row.afterFatigue, changes: row.changes),
            ManagerTrainingPlayerResult(playerID: UUID(), beforeFatigue: row.beforeFatigue, gameCost: row.gameCost,
                trainingCost: row.trainingCost, recovery: row.recovery, afterFatigue: row.afterFatigue, changes: row.changes),
            ManagerTrainingPlayerResult(playerID: row.playerID, beforeFatigue: row.beforeFatigue, gameCost: row.gameCost,
                trainingCost: row.trainingCost, recovery: row.recovery, afterFatigue: row.afterFatigue, changes: [])] {
            var rows = day.players; rows[index] = replacement
            var corrupt = valid
            corrupt.training?.days[0] = ManagerTrainingDay(date: day.date, resultRevision: day.resultRevision,
                planCommandID: day.planCommandID, players: rows)
            XCTAssertThrowsError(try corrupt.training?.validate(in: corrupt))
        }
    }

    func testUnknownOrNonFiniteStateAndInvalidDateRangesAreRejected() throws {
        var original = try world()
        original.players[0].fatigue = 101
        XCTAssertThrowsError(try ManagerTrainingRules.day(date: original.gameDate, players: original.players,
            world: original, plan: ManagerTrainingPlan()))
        original = try world(); original.players[0].abilities.contact = .nan
        XCTAssertThrowsError(try ManagerTrainingRules.day(date: original.gameDate, players: original.players,
            world: original, plan: ManagerTrainingPlan()))
        let valid = try save(ManagerTrainingPlan(), in: world())
        var wrongTarget = valid; wrongTarget.gameDate = "2026-04-04"; wrongTarget.revision += 1
        let wrongRevision = wrongTarget.revision
        XCTAssertThrowsError(try ManagerTrainingRules.applyClosedDates(["2026-04-02"], to: &wrongTarget, resultRevision: wrongRevision))
        var backwards = valid; backwards.gameDate = "2026-04-01"; backwards.revision += 1
        let backwardsRevision = backwards.revision
        XCTAssertThrowsError(try ManagerTrainingRules.applyClosedDates(["2026-04-02"], to: &backwards, resultRevision: backwardsRevision))
    }
}
