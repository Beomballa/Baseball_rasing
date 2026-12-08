import XCTest
@testable import BM

@MainActor final class ManagerSeasonRecordsTests: XCTestCase {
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

    private func world(id: UUID = UUID(uuidString: "A3420000-2026-4000-8000-000000000001")!) throws -> ManagerWorld {
        let career = ManagerCareer(id: id, name: "한지훈", teamID: "pro-stars", leagueID: "domestic-first",
            startDate: "2026-04-01", gameDate: "2026-04-01")
        return try ManagerWorldGeneration.make(for: career)
    }
    private func team(_ id: String, in world: ManagerWorld) throws -> ManagerMatchTeam {
        let lineup = ManagerLineupRules.suggest(roster: world.roster(id))
        return ManagerMatchTeam(teamID: id, players: world.roster(id), lineup: lineup, starterID: try XCTUnwrap(lineup.rotation.first))
    }
    private func game(_ fixture: ManagerWorldFixture, in world: ManagerWorld) throws -> ManagerMatchGame {
        try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID, in: world), away: team(fixture.awayID, in: world),
            rules: ManagerMatchRules(maximumInnings: 9), seed: ManagerSeasonPlay.seed(world: world, fixture: fixture))
    }
    private func script(_ outcome: ManagerMatchOutcome, in game: inout ManagerMatchGame) throws {
        let batter = game.battingTeam.lineup.battingOrder[game.nextOrder]
        let pitches: [ManagerMatchPitch] = outcome == .homeRun ? [.inPlay] : outcome == .walk ? [.ball, .ball, .ball, .ball]
            : [.calledStrike, .calledStrike, .swingingStrike]
        let walk = ManagerMatchGame.walk(game.bases, batter: batter)
        let scored = outcome == .homeRun ? game.bases.reversed().compactMap { $0 } + [batter] : outcome == .walk ? walk.scored : []
        let after: [UUID?] = outcome == .walk ? walk.bases : outcome == .homeRun || game.outs == 2 ? [nil, nil, nil] : game.bases
        var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter, pitcherID: game.defendingTeam.starterID,
            pitches: pitches, outcome: outcome, outsBefore: game.outs, outsAdded: outcome == .strikeout ? 1 : 0,
            basesBefore: game.bases, basesAfter: after, scored: scored,
            retired: outcome == .strikeout ? [batter] : [], rbi: scored.count, fielderID: nil,
            rngBefore: game.rngState, rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: outcome))
        if outcome == .strikeout && game.outs == 2 { event.thirdOut = .strikeout }
        try game.record(event)
    }
    private func finish(_ fixture: ManagerWorldFixture, in world: ManagerWorld, home: Int, away: Int) throws -> ManagerMatchGame {
        var game = try game(fixture, in: world)
        for _ in 0..<away { try script(.homeRun, in: &game) }
        while game.half == 0 { try script(.strikeout, in: &game) }
        for _ in 0..<home { try script(.homeRun, in: &game) }
        while !game.complete { try script(.strikeout, in: &game) }
        try game.validate(); return game
    }
    private func record(_ game: ManagerMatchGame, complete: Bool = true) throws -> ManagerPlayedMatch {
        var record = ManagerPlayedMatch(game: game, startCommand: nil, confirmation: nil, startedRevision: 1,
            completedRevision: complete ? 2 : nil,
            rotationBefore: [game.home.teamID: game.home.starterID, game.away.teamID: game.away.starterID], rotationAfter: [:])
        if complete { record.rotationAfter = try record.followingStarters() }
        return record
    }
    private func input(_ world: ManagerWorld, matches: [ManagerPlayedMatch], date: String = "2026-09-23") -> ManagerWorld {
        var value = world; value.gameDate = date; value.revision = 50
        // Pure projection tests need valid game ledgers, not unrelated command receipt fixtures.
        value.play = ManagerSeasonPlay(adoptedAt: world.startDate, matches: matches)
        return value
    }
    private func result(_ a: String, _ b: String, winner: String?, margin: Int = 1,
                        in world: ManagerWorld, used: inout Set<UUID>) throws -> ManagerPlayedMatch {
        let fixture = try XCTUnwrap(world.fixtures.first { $0.includes(a) && $0.includes(b) && !used.contains($0.id) })
        used.insert(fixture.id)
        return try record(finish(fixture, in: world,
            home: winner == fixture.homeID ? margin : 0, away: winner == fixture.awayID ? margin : 0))
    }
    private func row(_ id: String, in snapshot: ManagerSeasonSnapshot) throws -> ManagerSeasonStanding {
        try XCTUnwrap(snapshot.standings.first { $0.teamID == id })
    }

    func testNoCollectedGamesReturnAllActualPlayersAndUnknownRanksWithoutInventedZerosAsCoverage() throws {
        let world = try world(), snapshot = try ManagerSeasonRecords.snapshot(in: world)
        XCTAssertEqual(snapshot.players.count, 260); XCTAssertEqual(snapshot.batters.count, 140); XCTAssertEqual(snapshot.pitchers.count, 120)
        XCTAssertEqual(Set(snapshot.players.map(\.id)), Set(world.players.map(\.id)))
        XCTAssertEqual(snapshot.completedMatchCount, 0); XCTAssertEqual(snapshot.totalFixtureCount, 150)
        XCTAssertEqual(snapshot.missingPastFixtureCount, 0); XCTAssertFalse(snapshot.hasIncompleteCoverage)
        XCTAssertTrue(snapshot.standings.allSatisfy { $0.rank == nil && $0.winningPercentage == nil && $0.games == 0 })
        for team in world.rules.teamIDs {
            XCTAssertEqual(snapshot.batters.filter { $0.player.teamID == team }.map { $0.player.number }, Array(13...26))
            XCTAssertEqual(snapshot.pitchers.filter { $0.player.teamID == team }.map { $0.player.number }, Array(1...12))
        }
    }

    func testScorelessDrawTeamsStayUnrankedEvenWhenOtherTeamsHaveDecisions() throws {
        let world = try world(), t = world.rules.teamIDs; var used = Set<UUID>()
        let draw = try result(t[0], t[1], winner: nil, in: world, used: &used)
        let decision = try result(t[2], t[3], winner: t[2], in: world, used: &used)
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: [draw, decision]))
        for id in [t[0], t[1]] {
            let row = try row(id, in: snapshot)
            XCTAssertEqual(row.games, 1); XCTAssertEqual(row.draws, 1); XCTAssertEqual(row.wins + row.losses, 0)
            XCTAssertNil(row.rank); XCTAssertNil(row.winningPercentage)
        }
        XCTAssertEqual(try row(t[2], in: snapshot).rank, 1); XCTAssertEqual(try row(t[3], in: snapshot).rank, 2)
        XCTAssertTrue(snapshot.standings.prefix(2).allSatisfy { $0.winningPercentage != nil })
        XCTAssertEqual(draw.game.homeScore, 0); XCTAssertEqual(draw.game.awayScore, 0)
    }

    func testCompetitionRankUsesRunDifferenceAndKeepsTeamIDOnlyAsStableDisplayOrder() throws {
        let world = try world(), t = world.rules.teamIDs; var used = Set<UUID>()
        let matches = try [result(t[0], t[3], winner: t[0], margin: 3, in: world, used: &used),
                           result(t[1], t[4], winner: t[1], margin: 3, in: world, used: &used),
                           result(t[2], t[5], winner: t[2], in: world, used: &used)]
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: matches))
        XCTAssertEqual(try row(t[0], in: snapshot).rank, 1); XCTAssertEqual(try row(t[1], in: snapshot).rank, 1)
        XCTAssertEqual(try row(t[2], in: snapshot).rank, 3)
        XCTAssertEqual(snapshot.standings.prefix(2).map(\.teamID), [t[0], t[1]].sorted())
    }

    func testEquivalentUnroundedFractionsRankTogetherDespiteDifferentGameCounts() throws {
        let world = try world(), t = world.rules.teamIDs; var used = Set<UUID>()
        let matches = try [result(t[0], t[1], winner: t[0], in: world, used: &used),
            result(t[0], t[2], winner: t[2], in: world, used: &used),
            result(t[3], t[4], winner: t[3], in: world, used: &used),
            result(t[3], t[5], winner: t[3], in: world, used: &used),
            result(t[3], t[6], winner: t[6], in: world, used: &used),
            result(t[3], t[7], winner: t[7], in: world, used: &used)]
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: matches))
        let a = try row(t[0], in: snapshot), b = try row(t[3], in: snapshot)
        XCTAssertEqual(a.games, 2); XCTAssertEqual(b.games, 4)
        XCTAssertEqual(a.winningPercentage, 0.5); XCTAssertEqual(b.winningPercentage, 0.5)
        XCTAssertEqual(a.rank, b.rank); XCTAssertEqual(a.runDifference, b.runDifference)
    }

    func testTwoTeamHeadToHeadPrecedesOverallRunDifference() throws {
        let world = try world(), t = world.rules.teamIDs; var used = Set<UUID>()
        let matches = try [result(t[0], t[1], winner: t[0], in: world, used: &used),
            result(t[0], t[2], winner: t[2], margin: 10, in: world, used: &used),
            result(t[1], t[3], winner: t[1], margin: 10, in: world, used: &used)]
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: matches))
        let a = try row(t[0], in: snapshot), b = try row(t[1], in: snapshot)
        XCTAssertEqual(a.winningPercentage, b.winningPercentage); XCTAssertLessThan(a.runDifference, b.runDifference)
        XCTAssertLessThan(try XCTUnwrap(a.rank), try XCTUnwrap(b.rank))
    }

    func testThreeTeamHeadToHeadIsAppliedOnceWithoutRecursingIntoRemainingTie() throws {
        let world = try world(), t = world.rules.teamIDs; var used = Set<UUID>()
        let matches = try [result(t[0], t[1], winner: t[0], in: world, used: &used),
            result(t[0], t[2], winner: t[0], in: world, used: &used),
            result(t[0], t[2], winner: t[2], in: world, used: &used),
            result(t[1], t[2], winner: t[1], margin: 5, in: world, used: &used),
            result(t[1], t[2], winner: t[1], margin: 5, in: world, used: &used),
            result(t[0], t[3], winner: t[3], in: world, used: &used),
            result(t[1], t[4], winner: t[4], in: world, used: &used),
            result(t[2], t[5], winner: t[2], in: world, used: &used),
            result(t[2], t[6], winner: t[2], in: world, used: &used)]
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: matches))
        let a = try row(t[0], in: snapshot), b = try row(t[1], in: snapshot), c = try row(t[2], in: snapshot)
        XCTAssertEqual(a.winningPercentage, 0.5); XCTAssertEqual(b.winningPercentage, 0.5); XCTAssertEqual(c.winningPercentage, 0.5)
        XCTAssertGreaterThan(b.runDifference, a.runDifference)
        XCTAssertLessThan(try XCTUnwrap(b.rank), try XCTUnwrap(a.rank))
        XCTAssertLessThan(try XCTUnwrap(a.rank), try XCTUnwrap(c.rank))
    }

    func testOneMemberWithoutHeadToHeadDecisionSkipsThatRuleForWholeOriginalGroup() throws {
        let world = try world(), t = world.rules.teamIDs; var used = Set<UUID>()
        let matches = try [result(t[0], t[1], winner: t[0], in: world, used: &used),
            result(t[0], t[3], winner: t[3], in: world, used: &used),
            result(t[1], t[4], winner: t[1], margin: 10, in: world, used: &used),
            result(t[2], t[5], winner: t[2], margin: 2, in: world, used: &used),
            result(t[2], t[6], winner: t[6], margin: 2, in: world, used: &used)]
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: matches))
        XCTAssertLessThan(try XCTUnwrap(row(t[1], in: snapshot).rank), try XCTUnwrap(row(t[0], in: snapshot).rank))
        XCTAssertEqual(try row(t[0], in: snapshot).rank, try row(t[2], in: snapshot).rank)
    }

    func testBatterTotalsUseRawNumeratorsAndDenominatorsRatherThanAverageOfAverages() throws {
        let world = try world(), team = world.rules.teamIDs[0]
        let fixtures = Array(world.fixtures.filter { $0.homeID == team }.prefix(2))
        let first = try finish(fixtures[0], in: world, home: 1, away: 0)
        let second = try finish(fixtures[1], in: world, home: 17, away: 0)
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: [record(first), record(second)]))
        let id = first.home.lineup.battingOrder[0], a = first.battingStats(for: id), b = second.battingStats(for: id)
        let aggregate = try XCTUnwrap(snapshot.batters.first { $0.player.id == id })
        XCTAssertEqual(aggregate.games, 2); XCTAssertEqual(aggregate.counts.hits, a.hits + b.hits)
        XCTAssertEqual(aggregate.counts.atBats, a.atBats + b.atBats)
        XCTAssertEqual(aggregate.counts.average, Double(a.hits + b.hits) / Double(a.atBats + b.atBats))
        XCTAssertNotEqual(try XCTUnwrap(aggregate.counts.average), (try XCTUnwrap(a.average) + XCTUnwrap(b.average)) / 2, accuracy: 0.000_001)
        XCTAssertEqual(Set(aggregate.contributingFixtureIDs), Set(fixtures.map(\.id)))
        let bench = try XCTUnwrap(snapshot.batters.first { $0.player.teamID == team && !first.home.lineup.battingOrder.contains($0.player.id) })
        XCTAssertEqual(bench.games, 0); XCTAssertEqual(bench.contributingFixtureIDs, [])
    }

    func testPitcherInningsAddIntegerOutsAndOnlyActualStarterGetsAppearance() throws {
        let world = try world(), team = world.rules.teamIDs[0]
        let fixtures = Array(world.fixtures.filter { $0.awayID == team }.prefix(2))
        var games: [ManagerMatchGame] = []
        for (index, fixture) in fixtures.enumerated() {
            var value = try game(fixture, in: world)
            while value.half < 17 { try script(.strikeout, in: &value) }
            for _ in 0...index { try script(.strikeout, in: &value) }
            try script(.homeRun, in: &value); try value.validate(); games.append(value)
        }
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: try games.map { try record($0) }))
        let starter = games[0].away.starterID
        let totals = try XCTUnwrap(snapshot.pitchers.first { $0.player.id == starter })
        XCTAssertEqual(games[0].pitchingStats(for: starter).outs, 25); XCTAssertEqual(games[1].pitchingStats(for: starter).outs, 26)
        XCTAssertEqual(totals.counts.outs, 51); XCTAssertEqual(totals.counts.innings, "17.0"); XCTAssertEqual(totals.games, 2)
        XCTAssertEqual(totals.counts.pitches, games.reduce(0) { $0 + $1.pitchingStats(for: starter).pitches })
        XCTAssertNil(totals.counts.earnedRuns); XCTAssertNil(totals.counts.era)
        XCTAssertTrue(snapshot.pitchers.filter { $0.player.teamID == team && $0.player.id != starter }.allSatisfy { $0.games == 0 })
    }

    func testRunScoredAndRBIStayIndependentForFieldersChoiceAndWalksRemainOutsideAtBats() throws {
        let world = try world(), fixture = try XCTUnwrap(world.fixtures.first)
        var game = try game(fixture, in: world)
        for _ in 0..<3 { try script(.walk, in: &game) }
        let first = try XCTUnwrap(game.bases[0]), second = try XCTUnwrap(game.bases[1]), third = try XCTUnwrap(game.bases[2])
        let batter = game.away.lineup.battingOrder[game.awayOrder], pitches: [ManagerMatchPitch] = [.inPlay]
        let event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter,
            pitcherID: game.home.starterID, pitches: pitches, outcome: .fieldersChoice, outsBefore: 0, outsAdded: 1,
            basesBefore: game.bases, basesAfter: [batter, nil, second], scored: [third], retired: [first], rbi: 0,
            fielderID: game.home.starterID, rngBefore: game.rngState,
            rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: .fieldersChoice))
        try game.record(event)
        while !game.complete { try script(.strikeout, in: &game) }
        try game.validate()
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: [record(game)]))
        let away = snapshot.batters.filter { $0.player.teamID == game.away.teamID }
        XCTAssertEqual(game.awayScore, 1); XCTAssertEqual(away.reduce(0) { $0 + $1.counts.runs }, 1)
        XCTAssertEqual(away.reduce(0) { $0 + $1.counts.rbi }, 0)
        XCTAssertEqual(away.reduce(0) { $0 + $1.counts.walks }, 3)
        XCTAssertEqual(away.reduce(0) { $0 + $1.counts.plateAppearances }, away.reduce(0) { $0 + $1.counts.atBats + $1.counts.walks + $1.counts.sacrificeFlies })
    }

    func testActiveGameContributesNothingAndTodayUnstartedGamesAreNotMissingPast() throws {
        let world = try world(), fixtures = world.fixtures.filter { $0.date == world.startDate }
        var active = try game(fixtures[0], in: world); try script(.strikeout, in: &active)
        let completed = try finish(fixtures[1], in: world, home: 1, away: 0)
        let value = input(world, matches: [try record(active, complete: false), try record(completed)], date: world.startDate)
        let snapshot = try ManagerSeasonRecords.snapshot(in: value)
        XCTAssertEqual(snapshot.completedMatchCount, 1); XCTAssertEqual(snapshot.standings.reduce(0) { $0 + $1.games }, 2)
        XCTAssertEqual(snapshot.missingPastFixtureCount, 0); XCTAssertFalse(snapshot.hasIncompleteCoverage)
        let pitcher = try XCTUnwrap(snapshot.pitchers.first { $0.player.id == active.home.starterID })
        XCTAssertEqual(pitcher.games, 0); XCTAssertEqual(pitcher.counts.pitches, 0)
    }

    func testLegacyPastAbsenceIsCountedSeparatelyFromTodayAndFutureFixtures() throws {
        var world = try world(); world.gameDate = "2026-04-07"
        let empty = try ManagerSeasonRecords.snapshot(in: world)
        XCTAssertEqual(empty.missingPastFixtureCount, 5); XCTAssertEqual(empty.completedMatchCount, 0)
        XCTAssertTrue(empty.hasIncompleteCoverage); XCTAssertTrue(empty.standings.allSatisfy { $0.rank == nil })
        let fixture = try XCTUnwrap(world.fixtures.first)
        let collected = try record(finish(fixture, in: world, home: 1, away: 0))
        let partial = try ManagerSeasonRecords.snapshot(in: input(world, matches: [collected], date: world.gameDate))
        XCTAssertEqual(partial.missingPastFixtureCount, 4); XCTAssertEqual(partial.completedMatchCount, 1)
        XCTAssertEqual(partial.totalFixtureCount, 150); XCTAssertTrue(partial.hasIncompleteCoverage)
    }

    func testDuplicateFutureAndForeignWorldRosterSourcesAreRejected() throws {
        let world = try world(), fixture = try XCTUnwrap(world.fixtures.first)
        var overlap = world
        let secondFixture = world.fixtures[1]
        overlap.fixtures[1] = ManagerWorldFixture(id: secondFixture.id, round: secondFixture.round,
            date: fixture.date, homeID: fixture.homeID, awayID: secondFixture.awayID)
        XCTAssertThrowsError(try ManagerSeasonRecords.snapshot(in: overlap))
        let completed = try record(finish(fixture, in: world, home: 1, away: 0))
        XCTAssertThrowsError(try ManagerSeasonRecords.snapshot(in: input(world, matches: [completed, completed])))
        let later = try XCTUnwrap(world.fixtures.first { $0.date > world.startDate })
        let future = try record(finish(later, in: world, home: 1, away: 0))
        XCTAssertThrowsError(try ManagerSeasonRecords.snapshot(in: input(world, matches: [future], date: world.startDate)))
        let foreign = try self.world(id: UUID())
        var wrong = try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID, in: foreign), away: team(fixture.awayID, in: foreign),
            rules: ManagerMatchRules(maximumInnings: 9), seed: ManagerSeasonPlay.seed(world: world, fixture: fixture))
        while !wrong.complete { try script(.strikeout, in: &wrong) }
        try wrong.validate()
        XCTAssertThrowsError(try ManagerSeasonRecords.snapshot(in: input(world, matches: [record(wrong)])))
    }

    func testCompletionFlagsAndInvalidCompletionRevisionsCannotEnterAggregation() throws {
        let world = try world(), fixture = try XCTUnwrap(world.fixtures.first)
        let complete = try finish(fixture, in: world, home: 0, away: 0)
        XCTAssertThrowsError(try ManagerSeasonRecords.snapshot(in: input(world, matches: [record(complete, complete: false)])))
        let active = try game(fixture, in: world)
        XCTAssertThrowsError(try ManagerSeasonRecords.snapshot(in: input(world, matches: [record(active)])))
        var revision = try record(complete); revision.completedRevision = 51
        XCTAssertThrowsError(try ManagerSeasonRecords.snapshot(in: input(world, matches: [revision])))
    }

    func testSameNamesRemainSeparateUUIDsAndOtherManagerCannotLeakIntoPlayerLists() throws {
        var world = try world(), t = world.rules.teamIDs[0]
        let batterIndices = world.players.indices.filter { world.players[$0].teamID == t && world.players[$0].role == .batter }
        let first = world.players[batterIndices[0]], second = world.players[batterIndices[1]]
        world.players[batterIndices[0]] = renamed(first, "동명이인")
        world.players[batterIndices[1]] = renamed(second, "동명이인")
        let fixture = try XCTUnwrap(world.fixtures.first { $0.includes(t) })
        let game = try finish(fixture, in: world, home: 1, away: 0)
        let snapshot = try ManagerSeasonRecords.snapshot(in: input(world, matches: [record(game)]))
        let names = snapshot.batters.filter { $0.player.name == "동명이인" }
        XCTAssertEqual(Set(names.map { $0.player.id }), Set([first.id, second.id])); XCTAssertEqual(names.count, 2)
        for name in names { XCTAssertEqual(name.counts, game.battingStats(for: name.player.id)) }
        let other = try self.world(id: UUID()), otherSnapshot = try ManagerSeasonRecords.snapshot(in: other)
        XCTAssertNotEqual(otherSnapshot.worldID, snapshot.worldID)
        XCTAssertTrue(Set(otherSnapshot.players.map(\.id)).isDisjoint(with: Set(snapshot.players.map(\.id))))
    }

    private func renamed(_ player: ManagerWorldPlayer, _ name: String) -> ManagerWorldPlayer {
        ManagerWorldPlayer(id: player.id, name: name, birthDate: player.birthDate, number: player.number, teamID: player.teamID,
            role: player.role, position: player.position, abilities: player.abilities, fatigue: player.fatigue)
    }

    func testRepeatedReadPreservesWorldRevisionDateRNGAndEncodedBytes() throws {
        let world = try world(), fixture = try XCTUnwrap(world.fixtures.first)
        let value = input(world, matches: [try record(finish(fixture, in: world, home: 2, away: 1))])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(value), initialRNG = value.play?.matches.first?.game.rngState
        let first = try ManagerSeasonRecords.snapshot(in: value), second = try ManagerSeasonRecords.snapshot(in: value)
        XCTAssertEqual(first, second); XCTAssertEqual(try encoder.encode(value), bytes)
        XCTAssertEqual(value.gameDate, "2026-09-23"); XCTAssertEqual(value.revision, 50)
        XCTAssertEqual(value.play?.matches.first?.game.rngState, initialRNG)
    }
    private func leaderRecord(_ player: ManagerWorldPlayer, pa: Int, hits: Int, rbi: Int = 0) -> ManagerSeasonBatterRecord {
        var counts = MatchBattingCounts()
        counts.plateAppearances = pa; counts.atBats = pa; counts.singles = hits; counts.rbi = rbi
        return ManagerSeasonBatterRecord(player: player, games: 4, counts: counts)
    }

    private func leaderSnapshot(_ world: ManagerWorld, records: [ManagerSeasonBatterRecord], games: Int = 4,
                                missing: Int = 0, completed: Int? = nil, unplayedTeam: String? = nil) -> ManagerSeasonSnapshot {
        let standings = world.rules.teamIDs.map { id in
            ManagerSeasonStanding(teamID: id, games: id == unplayedTeam ? 0 : games)
        }
        return ManagerSeasonSnapshot(worldID: world.id, seasonYear: world.seasonYear, gameDate: world.gameDate,
            standings: standings, players: world.players, batters: records, pitchers: [],
            completedMatchCount: completed ?? games * 5, totalFixtureCount: 150, missingPastFixtureCount: missing)
    }

    func testManagerLeadersWaitForEveryTeamAndCompletePastCoverage() throws {
        let world = try world(), player = try XCTUnwrap(world.players.first { $0.role == .batter })
        let record = leaderRecord(player, pa: 20, hits: 10, rbi: 4)
        let missing = leaderSnapshot(world, records: [record], missing: 1)
        XCTAssertTrue(missing.leaders.isEmpty)
        XCTAssertNotNil(ManagerSeasonLeaderRules.pendingReason(in: missing))
        let unplayed = leaderSnapshot(world, records: [record], unplayedTeam: world.rules.teamIDs.last)
        XCTAssertTrue(unplayed.leaders.isEmpty)
        XCTAssertNotNil(ManagerSeasonLeaderRules.pendingReason(in: unplayed))
        let collected = leaderSnapshot(world, records: [record])
        XCTAssertEqual(Set(collected.leaders.map(\.kind)), Set([.average, .rbi]))
        XCTAssertNil(ManagerSeasonLeaderRules.pendingReason(in: collected))
    }

    func testManagerBattingLeaderUsesExistingMinimumAndProportionalQualification() throws {
        let world = try world(), players = world.players.filter { $0.role == .batter }
        XCTAssertEqual(ManagerSeasonLeaderRules.requiredPlateAppearances(teamGames: 1), 15)
        XCTAssertEqual(ManagerSeasonLeaderRules.requiredPlateAppearances(teamGames: 5), 16)
        XCTAssertEqual(ManagerSeasonLeaderRules.requiredPlateAppearances(teamGames: 30), 93)
        let minimum = leaderSnapshot(world, records: [leaderRecord(players[0], pa: 14, hits: 14),
                                                      leaderRecord(players[1], pa: 15, hits: 7)])
        XCTAssertEqual(minimum.leaders.filter { $0.kind == .average }.map(\.record.player.id), [players[1].id])
        let fullSeason = leaderSnapshot(world, records: [leaderRecord(players[0], pa: 92, hits: 80),
                                                         leaderRecord(players[1], pa: 93, hits: 31)], games: 30)
        XCTAssertEqual(fullSeason.leaders.filter { $0.kind == .average }.map(\.record.player.id), [players[1].id])
        XCTAssertTrue(leaderSnapshot(world, records: [leaderRecord(players[0], pa: 0, hits: 0),
                                                       leaderRecord(players[1], pa: 15, hits: 0)]).leaders.isEmpty)
    }

    func testManagerRBILeaderHasNoPlateAppearanceMinimumAndKeepsAllTies() throws {
        let world = try world(), players = world.players.filter { $0.role == .batter }
        let records = [leaderRecord(players[0], pa: 1, hits: 1, rbi: 4),
                       leaderRecord(players[1], pa: 50, hits: 20, rbi: 4),
                       leaderRecord(players[2], pa: 100, hits: 40, rbi: 3)]
        let snapshot = leaderSnapshot(world, records: records)
        let leaders = snapshot.leaders.filter { $0.kind == .rbi }
        XCTAssertEqual(Set(leaders.map(\.record.player.id)), Set([players[0].id, players[1].id]))
        XCTAssertTrue(leaders.allSatisfy { $0.tied && !$0.isFinal && $0.value == 4 })
        XCTAssertEqual(leaders.map(\.record.player.id.uuidString), leaders.map(\.record.player.id.uuidString).sorted())
        XCTAssertFalse(snapshot.leaders.contains { $0.kind == .average && $0.record.player.id == players[0].id })
        XCTAssertTrue(leaderSnapshot(world, records: [leaderRecord(players[0], pa: 1, hits: 1)]).leaders.isEmpty)
    }

    func testManagerBattingLeaderComparesUnroundedRatesAndKeepsEquivalentFractionsTogether() throws {
        let world = try world(), players = world.players.filter { $0.role == .batter }
        let rates = leaderSnapshot(world, records: [leaderRecord(players[0], pa: 1000, hits: 333),
                                                    leaderRecord(players[1], pa: 300, hits: 100)])
        let best = try XCTUnwrap(rates.leaders.first { $0.kind == .average })
        XCTAssertEqual(best.record.player.id, players[1].id); XCTAssertFalse(best.tied)
        XCTAssertEqual(String(format: "%.3f", Double(333) / 1000), best.number)
        let same = leaderSnapshot(world, records: [leaderRecord(players[0], pa: 15, hits: 5),
                                                   leaderRecord(players[1], pa: 30, hits: 10)])
        XCTAssertEqual(same.leaders.filter { $0.kind == .average }.count, 2)
        XCTAssertTrue(same.leaders.filter { $0.kind == .average }.allSatisfy(\.tied))
    }

    func testManagerLeaderTitlesBecomeFinalOnlyAfterAll150GamesAndEveryTeam30() throws {
        let world = try world(), player = try XCTUnwrap(world.players.first { $0.role == .batter })
        let records = [leaderRecord(player, pa: 100, hits: 40, rbi: 20)]
        let inProgress = leaderSnapshot(world, records: records, games: 29, completed: 145)
        XCTAssertTrue(inProgress.leaders.allSatisfy { !$0.isFinal })
        let notEveryTeam = leaderSnapshot(world, records: records, games: 29, completed: 150)
        XCTAssertTrue(notEveryTeam.leaders.allSatisfy { !$0.isFinal })
        let final = leaderSnapshot(world, records: records, games: 30, completed: 150)
        XCTAssertEqual(final.leaders.count, 2); XCTAssertTrue(final.leaders.allSatisfy(\.isFinal))
        XCTAssertEqual(ManagerSeasonLeaderKind.average.title(final: true), "타격왕")
        XCTAssertEqual(ManagerSeasonLeaderKind.rbi.title(final: false), "타점 선두")
    }

    func testRosterSummaryKeepsSeasonLeadersAndJointFinalTitlesOnTheActualPlayers() throws {
        let world = try world(), players = world.players.filter { $0.role == .batter }
        let entries = [leaderRecord(players[0], pa: 100, hits: 40, rbi: 20),
                       leaderRecord(players[1], pa: 100, hits: 30, rbi: 20),
                       leaderRecord(players[2], pa: 100, hits: 20, rbi: 4)]
        let ongoing = leaderSnapshot(world, records: entries)
        let ongoingHonors = ManagerRosterSeasonSummary.honorsByPlayer(in: ongoing)
        XCTAssertEqual(ongoingHonors[players[0].id]?.map(ManagerRosterSeasonSummary.honorTitle), ["타율 선두", "공동 타점 선두"])
        let final = leaderSnapshot(world, records: entries, games: 30)
        let finalHonors = ManagerRosterSeasonSummary.honorsByPlayer(in: final)
        XCTAssertEqual(finalHonors[players[0].id]?.map(ManagerRosterSeasonSummary.honorTitle), ["타격왕", "공동 타점왕"])
        XCTAssertEqual(finalHonors[players[1].id]?.map(ManagerRosterSeasonSummary.honorTitle), ["공동 타점왕"])
        XCTAssertNil(finalHonors[players[2].id])
        let overview = ManagerRosterSeasonSummary(player: players[0], snapshot: final, honors: finalHonors[players[0].id] ?? [])
        XCTAssertEqual(overview.stats.map(\.label), ["타율", "홈런", "타점"])
        XCTAssertEqual(overview.stats.map(\.value), ["0.400", "0", "20"])
        XCTAssertEqual(overview.honors.map(\.record.player.id), [players[0].id, players[0].id])
    }

    func testRosterSummarySeparatesPartialMissingAndUnplayedRecordsWithoutInventedCounts() throws {
        let world = try world(), player = try XCTUnwrap(world.players.first { $0.role == .batter })
        let partial = leaderSnapshot(world, records: [leaderRecord(player, pa: 15, hits: 7, rbi: 4)], missing: 1)
        XCTAssertTrue(ManagerRosterSeasonSummary.honorsByPlayer(in: partial).isEmpty)
        XCTAssertEqual(ManagerRosterSeasonSummary(player: player, snapshot: partial).note, "수집된 경기 기준")
        let missing = leaderSnapshot(world, records: [], missing: 1)
        let absent = ManagerRosterSeasonSummary(player: player, snapshot: missing)
        XCTAssertTrue(absent.stats.isEmpty)
        XCTAssertEqual(absent.note, "과거 기록 미수집")
        let unplayed = try ManagerSeasonRecords.snapshot(in: world)
        let open = ManagerRosterSeasonSummary(player: player, snapshot: unplayed)
        XCTAssertTrue(open.stats.isEmpty)
        XCTAssertEqual(open.note, "이번 시즌 출전 없음")
        let failed = ManagerRosterSeasonSummary(player: player, snapshot: nil, loadFailed: true)
        XCTAssertTrue(failed.stats.isEmpty)
        XCTAssertEqual(failed.note, "시즌 기록 조회 실패")
    }

    func testRosterMarketEstimateUsesOnlySavedAbilitiesAndAgeForBothRoles() throws {
        let world = try world()
        let ratings = ManagerWorldAbilities(contact: 65, power: 65, discipline: 65, speed: 65, defense: 65, arm: 65,
            mental: 40, velocity: 65, control: 65, stuff: 65, breaking: 40, stamina: 65)
        func player(_ role: PlayerRole, birth: String, abilities: ManagerWorldAbilities? = nil, fatigue: Int = 0) -> ManagerWorldPlayer {
            ManagerWorldPlayer(id: UUID(), name: "평가표본", birthDate: birth, number: 23, teamID: world.controlledClubID,
                role: role, position: role == .batter ? "CF" : "SP", abilities: abilities ?? ratings, fatigue: fatigue)
        }
        for role in PlayerRole.allCases {
            let date = "2026-04-01"
            let unplayed = player(role, birth: "2002-04-01")
            let range = try XCTUnwrap(ManagerRosterMarketEstimate.make(player: unplayed, on: date))
            XCTAssertEqual(range.lower, 8_300)
            XCTAssertEqual(range.upper, 10_200)
            XCTAssertEqual(range, ManagerRosterMarketEstimate.make(player: player(role, birth: "2002-04-01", fatigue: 99), on: date))
            let older = try XCTUnwrap(ManagerRosterMarketEstimate.make(player: player(role, birth: "1996-04-01"), on: date))
            XCTAssertLessThan(older.lower, range.lower)
            var improved = ratings
            improved.contact = 81; improved.control = 81
            let stronger = try XCTUnwrap(ManagerRosterMarketEstimate.make(player: player(role, birth: "2002-04-01", abilities: improved), on: date))
            XCTAssertGreaterThan(stronger.lower, range.lower)
            XCTAssertNil(ManagerRosterMarketEstimate.make(player: unplayed, on: "날짜 없음"))
        }
    }

    func testManagerLeadersUseActualCollectedUUIDsAndDoNotMutateWorldOrSnapshot() throws {
        let world = try world(), fixtures = world.fixtures.filter { $0.date == world.startDate }
        let games = try fixtures.map { try record(finish($0, in: world, home: 1, away: 0)) }
        let saved = input(world, matches: games, date: world.startDate)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(saved), snapshot = try ManagerSeasonRecords.snapshot(in: saved), original = snapshot
        let leaders = snapshot.leaders
        XCTAssertEqual(leaders.filter { $0.kind == .rbi }.count, 5)
        XCTAssertTrue(leaders.filter { $0.kind == .average }.isEmpty)
        for leader in leaders {
            XCTAssertTrue(saved.players.contains { $0.id == leader.record.player.id && $0.name == leader.record.player.name })
            XCTAssertEqual(leader.value, Double(leader.record.counts.rbi))
        }
        XCTAssertEqual(snapshot.leaders, leaders); XCTAssertEqual(snapshot, original)
        XCTAssertEqual(try encoder.encode(saved), before)
    }

}
