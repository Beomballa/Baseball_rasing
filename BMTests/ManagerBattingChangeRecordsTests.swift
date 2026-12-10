import XCTest
@testable import BM

@MainActor final class ManagerBattingChangeRecordsTests: XCTestCase {
    override func setUpWithError() throws {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", args.contains("-app-entry-verification"),
              let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil, args.contains("empty") else {
            throw XCTSkip("새 UUID empty QA 호스트가 필요합니다.")
        }
        let proof = XCTAttachment(string: "QA host: dev.bm.career.performanceqa\n-app-entry-verification\n-entry-session "
            + args[index + 1] + "\n-entry-scenario empty")
        proof.name = "isolated-host-arguments"; proof.lifetime = .keepAlways; add(proof)
    }

    private struct Round {
        let world: ManagerWorld
        let career: ManagerCareer
        let fixtureID: UUID
        let outgoingID: UUID
        let intermediateID: UUID?
        let incomingID: UUID?
    }

    /// Same checked three-strikeout DTO fixture as the training tests, with a full
    /// five-game batch and actual command receipts. This is not an engine balance sample.
    private func completedRound(policy: Bool, position: String = "C", intermediate: Bool = false) throws -> Round {
        let id = UUID(uuidString: "A3570000-0000-4000-8000-000000000006")!
        var career = ManagerCareer(id: id, name: "한지훈", teamID: "pro-stars", leagueID: "domestic-first",
            startDate: "2026-04-01", gameDate: "2026-04-01")
        let generated = try ManagerWorldGeneration.make(for: career)
        let fixture = try XCTUnwrap(generated.fixtures.first)
        career = ManagerCareer(id: id, name: career.name, teamID: fixture.homeID, leagueID: career.leagueID,
            startDate: career.startDate, gameDate: career.gameDate)
        var world = try ManagerWorldGeneration.make(for: career)
        // This pre-coach recovery fixture isolates sleep/rest from optional coach effects.
        world.coachStaff = nil
        // Make recovery observable; pitcher fatigue stays zero so an 81-pitch
        // strikeout fixture never requires an omitted automatic bullpen decision.
        for index in world.players.indices where world.players[index].role == .batter { world.players[index].fatigue = 30 }
        world = try ManagerTrainingRules.plannedWorld(ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: 0,
            expectedGameDate: world.gameDate, plan: ManagerTrainingPlan(focus: .rest)), in: world)

        let ownRoster = world.roster(career.teamID)
        var ownLineup = ManagerLineupRules.suggest(roster: ownRoster)
        let defenders = Set(ownLineup.defense.values)
        var dh = try XCTUnwrap(ownLineup.battingOrder.first { !defenders.contains($0) })
        if position == "C" {
            let benchC = try XCTUnwrap(ownRoster.first { $0.position == "C" && $0.id != ownLineup.defense["C"] })
            if benchC.id == dh {
                let alternate = try XCTUnwrap(ownRoster.first { $0.role == .batter && !defenders.contains($0.id) && $0.id != benchC.id })
                ownLineup.battingOrder[try XCTUnwrap(ownLineup.battingOrder.firstIndex(of: dh))] = alternate.id
                dh = alternate.id
            }
        }
        let outgoing: UUID
        if position == "DH" { outgoing = dh }
        else { outgoing = try XCTUnwrap(ownLineup.defense[position]) }
        ownLineup.battingOrder.removeAll { $0 == outgoing }; ownLineup.battingOrder.insert(outgoing, at: 0)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: ownLineup, starterID: ownLineup.rotation[0])
        world.preparation = ManagerPreparationState(confirmations: [confirmation]); world.revision += 1
        let start = ManagerStartMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id)
        world.battingSides = .make(seed: world.seed, players: world.players,
            adoptedRevision: world.revision + 1, startCommandID: start.id)
        world.version = 4; world.revision += 1
        let rules = ManagerMatchRules(version: policy ? 5 : 4, maximumInnings: 9, battingFatigueVersion: 1,
            pitchingVersion: 1, tacticsVersion: 1, battingChangeVersion: policy ? 1 : nil)
        func team(_ teamID: String) -> ManagerMatchTeam {
            let roster = world.roster(teamID)
            let lineup = teamID == career.teamID ? ownLineup : ManagerLineupRules.suggest(roster: roster)
            return ManagerMatchTeam(teamID: teamID, players: roster, lineup: lineup, starterID: lineup.rotation[0],
                battingSides: world.battingSides?.subset(for: roster))
        }
        var game = try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID), away: team(fixture.awayID),
            rules: rules, seed: ManagerSeasonPlay.seed(world: world, fixture: fixture), managedTeamID: career.teamID)
        var play = ManagerSeasonPlay(adoptedAt: world.gameDate)
        play.receipts.append(ManagerPlayReceipt(command: .start(start), resultRevision: world.revision,
            resultingGameDate: world.gameDate, resultEventCount: nil, closedDates: [], closedFixtureIDs: []))
        let startedRevision = world.revision
        var revision = world.revision

        func strikeout(_ value: inout ManagerMatchGame) throws {
            let batter = try XCTUnwrap(value.nextBatterID)
            let pitches: [ManagerMatchPitch] = [.calledStrike, .calledStrike, .swingingStrike]
            var event = ManagerMatchEvent(number: value.events.count, half: value.half, batterID: batter,
                pitcherID: value.currentPitcherID(for: value.defendingTeam), pitches: pitches, outcome: .strikeout,
                outsBefore: value.outs, outsAdded: 1, basesBefore: value.bases, basesAfter: [nil, nil, nil],
                scored: [], retired: [batter], rbi: 0, fielderID: nil, rngBefore: value.rngState,
                rngAfter: ManagerMatchEvent.expectedRNGAfter(before: value.rngState, pitches: pitches, outcome: .strikeout))
            event.tactics = value.activeTactics
            if value.outs == 2 { event.thirdOut = .strikeout }
            try value.record(event)
        }
        func recordedHalf(_ value: inout ManagerMatchGame) throws {
            let command = ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: revision,
                expectedGameDate: world.gameDate, fixtureID: fixture.id, expectedEventCount: value.events.count)
            let half = value.half
            while !value.complete && value.half == half { try strikeout(&value) }
            revision += 1
            play.receipts.append(ManagerPlayReceipt(command: .advance(command), resultRevision: revision,
                resultingGameDate: world.gameDate, resultEventCount: value.events.count, closedDates: [], closedFixtureIDs: []))
        }
        try recordedHalf(&game)
        XCTAssertEqual(game.half, 1); XCTAssertEqual(game.battingStats(for: outgoing).plateAppearances, 0)
        var intermediateID: UUID?, incomingID: UUID?
        if policy {
            func substitute(_ value: inout ManagerMatchGame) throws -> UUID {
                let incoming = try XCTUnwrap(value.availablePinchHitters(teamID: career.teamID).first)
                let command = ManagerChangeBatterCommand(id: UUID(), expectedRevision: revision,
                    expectedGameDate: world.gameDate, fixtureID: fixture.id, expectedEventCount: value.events.count,
                    expectedOrderIndex: value.nextOrder, outgoingBatterID: try XCTUnwrap(value.nextBatterID), incomingBatterID: incoming.id)
                try ManagerMatchEngine.applyBatterChange(&value, commandID: command.id, incomingID: incoming.id)
                revision += 1
                play.receipts.append(ManagerPlayReceipt(command: .changeBatter(command), resultRevision: revision,
                    resultingGameDate: world.gameDate, resultEventCount: value.events.count, closedDates: [], closedFixtureIDs: []))
                return incoming.id
            }
            incomingID = try substitute(&game)
            if intermediate { intermediateID = incomingID; incomingID = try substitute(&game) }
        }
        while !game.complete { try recordedHalf(&game) }
        try game.validate()
        var own = ManagerPlayedMatch(game: game, startCommand: start, confirmation: confirmation,
            startedRevision: startedRevision, completedRevision: revision,
            rotationBefore: [game.home.teamID: game.home.starterID, game.away.teamID: game.away.starterID], rotationAfter: [:])
        own.rotationAfter = try own.followingStarters(); play.matches.append(own)
        for other in world.fixtures where other.date == world.gameDate && other.id != fixture.id {
            var automatic = try ManagerMatchEngine.make(fixture: other, home: team(other.homeID), away: team(other.awayID),
                rules: rules, seed: ManagerSeasonPlay.seed(world: world, fixture: other))
            while !automatic.complete { try strikeout(&automatic) }
            try automatic.validate()
            var played = ManagerPlayedMatch(game: automatic, startCommand: nil, confirmation: nil,
                startedRevision: revision, completedRevision: revision,
                rotationBefore: [automatic.home.teamID: automatic.home.starterID, automatic.away.teamID: automatic.away.starterID], rotationAfter: [:])
            played.rotationAfter = try played.followingStarters(); play.matches.append(played)
        }
        for played in play.matches {
            for (team, next) in played.rotationAfter { play.nextStarters[team] = next }
        }
        world.play = play; world.revision = revision
        try world.validate(for: career)
        let closing = try play.datePlan(in: world, kind: .oneDay, from: world.gameDate, revision: revision)
        let date = ManagerAdvanceDateCommand(id: UUID(), expectedRevision: revision, expectedGameDate: world.gameDate, kind: .oneDay)
        revision += 1
        play.receipts.append(ManagerPlayReceipt(command: .date(date), resultRevision: revision,
            resultingGameDate: closing.target, resultEventCount: nil, closedDates: closing.dates, closedFixtureIDs: closing.fixtures))
        world.play = play; world.gameDate = closing.target; world.revision = revision
        try ManagerTrainingRules.applyClosedDates(closing.dates, to: &world, resultRevision: revision)
        try world.validate(for: career)
        return Round(world: world, career: career, fixtureID: fixture.id,
            outgoingID: outgoing, intermediateID: intermediateID, incomingID: incomingID)
    }

    private func result(_ id: UUID, in world: ManagerWorld) throws -> ManagerTrainingPlayerResult {
        try XCTUnwrap(world.training?.days.first?.players.first { $0.playerID == id })
    }

    private func record(_ id: UUID, in world: ManagerWorld) throws -> ManagerSeasonBatterRecord {
        try XCTUnwrap(ManagerSeasonRecords.snapshot(in: world).batters.first { $0.player.id == id })
    }

    func testFieldingBeforeFirstPATakesOneGameAndOnlySleepRecoveryDespiteZeroBattingCost() throws {
        let round = try completedRound(policy: true)
        let game = try XCTUnwrap(round.world.play?.match(fixtureID: round.fixtureID)?.game)
        XCTAssertEqual(game.battingStats(for: round.outgoingID).plateAppearances, 0)
        XCTAssertTrue(try XCTUnwrap(game.appearedBatterIDs(teamID: round.career.teamID)).contains(round.outgoingID))
        let season = try record(round.outgoingID, in: round.world)
        XCTAssertEqual(season.games, 1); XCTAssertEqual(season.counts.plateAppearances, 0)
        XCTAssertEqual(season.contributingFixtureIDs, [round.fixtureID])
        let day = try result(round.outgoingID, in: round.world)
        XCTAssertEqual(day.beforeFatigue, 30); XCTAssertEqual(day.gameCost, 0); XCTAssertEqual(day.trainingCost, 0)
        XCTAssertEqual(day.recovery, 4); XCTAssertEqual(day.afterFatigue, 26)
        try round.world.validate(for: round.career)
    }

    func testIntermediateDHPinchHitterWithoutBattingOrFieldingHasNoGameAndReceivesFullRest() throws {
        let round = try completedRound(policy: true, position: "DH", intermediate: true)
        let id = try XCTUnwrap(round.intermediateID)
        let game = try XCTUnwrap(round.world.play?.match(fixtureID: round.fixtureID)?.game)
        XCTAssertEqual(game.battingStats(for: id).plateAppearances, 0)
        XCTAssertFalse(try XCTUnwrap(game.appearedBatterIDs(teamID: round.career.teamID)).contains(id))
        let season = try record(id, in: round.world)
        XCTAssertEqual(season.games, 0); XCTAssertEqual(season.counts.plateAppearances, 0)
        XCTAssertTrue(season.contributingFixtureIDs.isEmpty)
        let day = try result(id, in: round.world)
        XCTAssertEqual(day.beforeFatigue, 30); XCTAssertEqual(day.gameCost, 0); XCTAssertEqual(day.trainingCost, 0)
        XCTAssertEqual(day.recovery, 22); XCTAssertEqual(day.afterFatigue, 8)
        let actual = try record(XCTUnwrap(round.incomingID), in: round.world)
        XCTAssertEqual(actual.games, 1); XCTAssertEqual(actual.counts.plateAppearances, 3)
        try round.world.validate(for: round.career)
    }

    func testLegacyFourRetainsPABasedGamesAndItsSavedTrainingDayRecomputesUnchanged() throws {
        let round = try completedRound(policy: false)
        let game = try XCTUnwrap(round.world.play?.match(fixtureID: round.fixtureID)?.game)
        XCTAssertNil(game.battingChanges); XCTAssertNil(game.appearedBatterIDs(teamID: round.career.teamID))
        let team = game.home
        let bench = try XCTUnwrap(team.players.first { $0.role == .batter && !team.lineup.battingOrder.contains($0.id) })
        let played = try record(round.outgoingID, in: round.world), unused = try record(bench.id, in: round.world)
        XCTAssertEqual(played.games, 1); XCTAssertEqual(played.counts.plateAppearances, 3)
        XCTAssertEqual(unused.games, 0); XCTAssertEqual(unused.counts.plateAppearances, 0)
        let playedDay = try result(round.outgoingID, in: round.world), benchDay = try result(bench.id, in: round.world)
        XCTAssertEqual(playedDay.gameCost, 3); XCTAssertEqual(playedDay.recovery, 4); XCTAssertEqual(playedDay.afterFatigue, 29)
        XCTAssertEqual(benchDay.gameCost, 0); XCTAssertEqual(benchDay.recovery, 22); XCTAssertEqual(benchDay.afterFatigue, 8)
        let decoded = try JSONDecoder().decode(ManagerWorld.self, from: JSONEncoder().encode(round.world))
        XCTAssertEqual(decoded.training?.days, round.world.training?.days)
        try decoded.validate(for: round.career)
        XCTAssertEqual(try ManagerSeasonRecords.snapshot(in: decoded), try ManagerSeasonRecords.snapshot(in: round.world))
    }
}
