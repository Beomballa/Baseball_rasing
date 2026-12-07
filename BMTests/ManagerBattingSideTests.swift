import XCTest
@testable import BM

@MainActor final class ManagerBattingSideTests: XCTestCase {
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

    private func career() -> ManagerCareer {
        ManagerCareer(id: UUID(uuidString: "A3570000-0000-4000-8000-000000000003")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
    }

    private func initial() throws -> ManagerWorld { try ManagerWorldGeneration.make(for: career()) }

    private func player(_ id: UUID, basedOn base: ManagerWorldPlayer) -> ManagerWorldPlayer {
        ManagerWorldPlayer(id: id, name: base.name, birthDate: base.birthDate, number: base.number,
            teamID: base.teamID, role: base.role, position: base.position, abilities: base.abilities, fatigue: base.fatigue)
    }

    private func started(sides: Bool = true) throws -> ManagerWorld {
        var world = try initial()
        let fixture = try XCTUnwrap(world.nextFixture), lineup = ManagerLineupRules.suggest(in: world)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: 0,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[0])
        let command = ManagerStartMatchCommand(id: UUID(), expectedRevision: 1,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id)
        world.revision = 2; world.preparation = ManagerPreparationState(confirmations: [confirmation])
        if sides {
            world.version = 4
            world.battingSides = .make(seed: world.seed, players: world.players, adoptedRevision: 2, startCommandID: command.id)
        }
        func team(_ id: String) -> ManagerMatchTeam {
            let roster = world.roster(id), proposed = id == world.controlledClubID ? lineup : ManagerLineupRules.suggest(roster: roster)
            return ManagerMatchTeam(teamID: id, players: roster, lineup: proposed, starterID: proposed.rotation[0],
                battingSides: world.battingSides?.subset(for: roster))
        }
        let home = team(fixture.homeID), away = team(fixture.awayID)
        let game = try ManagerMatchEngine.make(fixture: fixture, home: home, away: away,
            rules: ManagerMatchRules(version: 3, maximumInnings: 9, pitchingVersion: 1),
            seed: ManagerSeasonPlay.seed(world: world, fixture: fixture), managedTeamID: world.controlledClubID)
        world.play = ManagerSeasonPlay(adoptedAt: world.gameDate, matches: [ManagerPlayedMatch(game: game,
            startCommand: command, confirmation: confirmation, startedRevision: 2, completedRevision: nil,
            rotationBefore: [home.teamID: home.starterID, away.teamID: away.starterID], rotationAfter: [:])],
            receipts: [ManagerPlayReceipt(command: .start(command), resultRevision: 2,
                resultingGameDate: world.gameDate, resultEventCount: nil, closedDates: [], closedFixtureIDs: [])])
        return world
    }

    func testFixedSidesDependOnSeedAndIdentityWithoutDependingOnOrderAbilitiesOrFatigue() throws {
        let world = try initial(), id = UUID()
        let first = ManagerBattingSides.make(seed: world.seed, players: world.players, adoptedRevision: 2, startCommandID: id)
        var changed = Array(world.players.reversed())
        for index in changed.indices { changed[index].fatigue = 77; changed[index].abilities.contact = 99 }
        let repeated = ManagerBattingSides.make(seed: world.seed, players: changed, adoptedRevision: 99, startCommandID: UUID())
        XCTAssertEqual(first.values, repeated.values)
        XCTAssertEqual(first.values.count, 260)
        XCTAssertEqual(Set(first.values.values), Set([ManagerBattingSide.left, .right]))
        XCTAssertNotEqual(first.values, ManagerBattingSides.make(seed: world.seed &+ 1, players: world.players,
            adoptedRevision: 2, startCommandID: id).values)
        let leftID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
        let rightID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
        let policyVector = ManagerBattingSides.make(seed: 0,
            players: [player(leftID, basedOn: world.players[0]), player(rightID, basedOn: world.players[1])],
            adoptedRevision: 2, startCommandID: id)
        XCTAssertEqual(policyVector.values[leftID.uuidString], .left)
        XCTAssertEqual(policyVector.values[rightID.uuidString], .right)
        XCTAssertEqual(world, try initial(), "가상 방향 생성으로 기존 세계·선수·난수 입력을 변경하지 않습니다.")
    }

    func testTeamSnapshotRequiresExactlyItsOwnTwentySixPlayers() throws {
        let world = try started(), game = try XCTUnwrap(world.play?.activeMatch?.game), team = game.home
        try team.validate()
        XCTAssertEqual(team.battingSides?.count, 26)
        XCTAssertEqual(team.battingSide(for: team.players[0].id), world.battingSides?.values[team.players[0].id.uuidString])
        var partial = try XCTUnwrap(team.battingSides); partial.removeValue(forKey: team.players[0].id.uuidString)
        XCTAssertThrowsError(try ManagerMatchTeam(teamID: team.teamID, players: team.players, lineup: team.lineup,
            starterID: team.starterID, battingSides: partial).validate())
        partial[game.away.players[0].id.uuidString] = .left
        XCTAssertThrowsError(try ManagerMatchTeam(teamID: team.teamID, players: team.players, lineup: team.lineup,
            starterID: team.starterID, battingSides: partial).validate())
    }

    func testLegacyNilDecodesAndRemainsUnadoptedWhileVersionFourRequiresProof() throws {
        let world = try initial(), data = try JSONEncoder().encode(world)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["battingSides"])
        let decoded = try JSONDecoder().decode(ManagerWorld.self, from: data)
        XCTAssertEqual(decoded, world); XCTAssertNil(decoded.battingSides)
        try decoded.validate(for: career())
        var unsupported = decoded; unsupported.version = 4
        XCTAssertThrowsError(try unsupported.validate(for: career()))
    }

    func testAdoptionRoundTripPreservesOriginalPlayersAndSeasonRead() throws {
        let world = try started()
        try world.validate(for: career())
        XCTAssertEqual(world.players, try initial().players)
        XCTAssertEqual(world.battingSides?.adoptedRevision, 2)
        let decoded = try JSONDecoder().decode(ManagerWorld.self, from: JSONEncoder().encode(world))
        XCTAssertEqual(decoded, world); try decoded.validate(for: career())
        let snapshot = try ManagerSeasonRecords.snapshot(in: world)
        XCTAssertEqual(snapshot.worldID, world.id)
        XCTAssertEqual(snapshot.completedMatchCount, 0)
    }

    func testDamagedPolicyMissingForeignOrReassignedSideIsRejected() throws {
        let world = try started(), sides = try XCTUnwrap(world.battingSides)
        var badVersion = sides; badVersion.version = 2
        XCTAssertThrowsError(try badVersion.validate(in: world))
        let id = world.players[0].id.uuidString
        var values = sides.values; values.removeValue(forKey: id)
        XCTAssertThrowsError(try ManagerBattingSides(adoptedRevision: sides.adoptedRevision,
            startCommandID: sides.startCommandID, values: values).validate(in: world))
        values[UUID().uuidString] = .right
        XCTAssertThrowsError(try ManagerBattingSides(adoptedRevision: sides.adoptedRevision,
            startCommandID: sides.startCommandID, values: values).validate(in: world))
        values = sides.values; values[id] = values[id] == .left ? .right : .left
        XCTAssertThrowsError(try ManagerBattingSides(adoptedRevision: sides.adoptedRevision,
            startCommandID: sides.startCommandID, values: values).validate(in: world))
    }

    func testAdoptionMustUseItsActualFirstStartReceiptAndCannotPrecedeAnActiveGame() throws {
        var world = try started(), sides = try XCTUnwrap(world.battingSides)
        XCTAssertThrowsError(try ManagerBattingSides(adoptedRevision: 1,
            startCommandID: sides.startCommandID, values: sides.values).validate(in: world))
        XCTAssertThrowsError(try ManagerBattingSides(adoptedRevision: 2,
            startCommandID: UUID(), values: sides.values).validate(in: world))
        let match = try XCTUnwrap(world.play?.activeMatch)
        world.play?.matches.append(ManagerPlayedMatch(game: match.game, startCommand: nil, confirmation: nil,
            startedRevision: 1, completedRevision: nil, rotationBefore: match.rotationBefore, rotationAfter: [:]))
        XCTAssertThrowsError(try sides.validate(in: world))
    }

    func testNewSnapshotCannotLoseSidesAndLegacyGameKeepsNil() throws {
        let old = try started(sides: false)
        try old.validate(for: career())
        XCTAssertNil(old.play?.activeMatch?.game.home.battingSides)
        var world = try started(), game = try XCTUnwrap(world.play?.activeMatch?.game)
        let home = ManagerMatchTeam(teamID: game.home.teamID, players: game.home.players,
            lineup: game.home.lineup, starterID: game.home.starterID)
        game = try ManagerMatchEngine.make(fixture: game.fixture, home: home, away: game.away,
            rules: game.rules, seed: game.seed, managedTeamID: world.controlledClubID)
        world.play?.matches[0].game = game
        XCTAssertThrowsError(try world.validate(for: career()))
    }

    func testBattingSideAddsNoOutcomeModifierOrMatchRandomConsumption() throws {
        let old = try started(sides: false), adopted = try started()
        var legacy = try XCTUnwrap(old.play?.activeMatch?.game), current = try XCTUnwrap(adopted.play?.activeMatch?.game)
        XCTAssertEqual(legacy.seed, current.seed)
        for _ in 0..<20 {
            guard !legacy.complete else { break }
            try ManagerMatchEngine.advancePlateAppearance(&legacy)
            try ManagerMatchEngine.advancePlateAppearance(&current)
            XCTAssertEqual(current.events, legacy.events)
            XCTAssertEqual(current.rngState, legacy.rngState)
            XCTAssertEqual(current.half, legacy.half)
            XCTAssertEqual(current.outs, legacy.outs)
            XCTAssertEqual(current.homeScore, legacy.homeScore)
            XCTAssertEqual(current.awayScore, legacy.awayScore)
        }
    }
}
