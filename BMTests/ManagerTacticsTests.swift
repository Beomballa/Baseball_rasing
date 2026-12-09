import XCTest
@testable import BM

@MainActor final class ManagerTacticsTests: XCTestCase {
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

    func testQuickSignProjectionRoundTripsAndClampsWithinTheSelectedPosition() throws {
        let size = CGSize(width: 364, height: 546)
        let ss = try XCTUnwrap(ManagerFielderTerritory.forPosition(.shortstop))
        let base = FieldPoint(x: -10, y: 35)
        let moved = FieldPoint(x: -16, y: 35)
        XCTAssertEqual(ManagerQuickSignProjection.closestPoint(to: InplayFieldProjection.point(moved, size: size),
            size: size, territory: ss, base: base), moved)
        XCTAssertEqual(ManagerQuickSignProjection.closestPoint(to: CGPoint(x: size.width, y: size.height),
            size: size, territory: ss, base: base), FieldPoint(x: -2, y: 35))

        let cf = try XCTUnwrap(ManagerFielderTerritory.forPosition(.center))
        let outfield = FieldPoint(x: 12, y: 83)
        XCTAssertEqual(ManagerQuickSignProjection.closestPoint(to: InplayFieldProjection.point(outfield, size: size),
            size: size, territory: cf, base: FieldPoint(x: 0, y: 69)), outfield)
    }

    private func game(tactics: Bool = true, managed: Bool = true, opening: ManagerTacticsPlan? = nil,
                      manageHome: Bool = false, seed: UInt64? = nil) throws -> ManagerMatchGame {
        let career = ManagerCareer(id: UUID(uuidString: "A3570000-0000-4000-8000-000000000004")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        let world = try ManagerWorldGeneration.make(for: career), fixture = try XCTUnwrap(world.fixtures.first)
        func team(_ id: String) -> ManagerMatchTeam {
            let roster = world.roster(id), lineup = ManagerLineupRules.suggest(roster: roster)
            return ManagerMatchTeam(teamID: id, players: roster, lineup: lineup, starterID: lineup.rotation[0])
        }
        return try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID), away: team(fixture.awayID),
            rules: ManagerMatchRules(version: opening != nil ? 5 : tactics ? 4 : 3, maximumInnings: 9,
                battingFatigueVersion: 1, pitchingVersion: 1, tacticsVersion: tactics ? 1 : nil, battingChangeVersion: opening != nil ? 1 : nil),
            seed: seed ?? ManagerSeasonPlay.seed(world: world, fixture: fixture),
            managedTeamID: managed ? (manageHome ? fixture.homeID : fixture.awayID) : nil, openingTactics: opening)
    }

    func testIndividualBatterOrderDoesNotTransferToAPinchHitter() throws {
        var sample = try game(opening: .balanced)
        let batter = try XCTUnwrap(sample.nextBatterID)
        let replacement = try XCTUnwrap(sample.availablePinchHitters(teamID: sample.away.teamID).first)
        let original = sample
        try ManagerMatchEngine.applyTacticsChange(&sample, commandID: UUID(), batting: .balanced, pitching: .balanced,
            attack: .aggressive, batterID: batter, battingChangesCount: 0)
        XCTAssertEqual(sample.queuedAttack, .aggressive)
        XCTAssertEqual(sample.rngState, original.rngState)
        var facing = sample
        try ManagerMatchEngine.advancePlateAppearance(&facing)
        XCTAssertEqual(facing.events.last?.tactics?.batterID, batter)
        XCTAssertEqual(facing.events.last?.tactics?.attack, .aggressive)
        XCTAssertNil(facing.queuedAttack)
        try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: replacement.id)
        XCTAssertNil(sample.queuedAttack)
        try sample.validate()
        XCTAssertThrowsError(try ManagerMatchEngine.applyTacticsChange(&sample, commandID: UUID(), batting: .balanced, pitching: .balanced,
            attack: .aggressive, batterID: batter, battingChangesCount: 1))
        try ManagerMatchEngine.advancePlateAppearance(&sample)
        XCTAssertEqual(sample.events.last?.batterID, replacement.id)
        XCTAssertNil(sample.events.last?.tactics?.attack)
        XCTAssertNil(sample.events.last?.tactics?.batterID)
        try sample.validate()
    }

    func testIndividualFielderOrderChangesOnlyThatPlayersPositionAndExpiresAfterActualPA() throws {
        var observed = false
        for seed in 1...18 {
            var normal = try game(opening: .balanced, manageHome: true, seed: UInt64(seed))
            var directed = normal
            let playerID = try XCTUnwrap(directed.defendingTeam.lineup.defense[FieldPosition.third.rawValue])
            let order = ManagerFielderPositionOrder(playerID: playerID, position: .third, alignment: .buntGuard)
            let index = try XCTUnwrap(order.index)
            let wrong = ManagerFielderPositionOrder(playerID: UUID(), position: .third, alignment: .buntGuard)
            XCTAssertFalse(directed.mayQueue(wrong))
            try ManagerMatchEngine.applyTacticsChange(&directed, commandID: UUID(), batting: .balanced, pitching: .balanced,
                fielderOrder: order, battingChangesCount: 0)
            XCTAssertEqual(directed.events, normal.events)
            XCTAssertEqual(directed.rngState, normal.rngState)
            try ManagerMatchEngine.advancePlateAppearance(&normal, capturePresentation: true)
            try ManagerMatchEngine.advancePlateAppearance(&directed, capturePresentation: true)
            let event = try XCTUnwrap(directed.events.last)
            XCTAssertEqual(event.tactics?.fielderOrder, order)
            XCTAssertNil(directed.queuedFielderOrder)
            let reopened = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(directed))
            XCTAssertEqual(reopened, directed); try reopened.validate()
            if let before = normal.events.last?.presentation?.play, let after = event.presentation?.play {
                var expected = before.fielders.map { $0.first?.point }
                expected[index] = ManagerDefensiveAlignment.buntGuard.positions[index]
                XCTAssertEqual(before.battedBall, after.battedBall)
                XCTAssertEqual(after.fielders.map { $0.first?.point }, expected)
                observed = true; break
            }
        }
        XCTAssertTrue(observed)
    }

    func testFieldTerritoriesClampCornersAndOutfieldAndKeepMiddleDepth() throws {
        XCTAssertNil(ManagerFielderTerritory.forPosition(.catcher))
        let middle = try XCTUnwrap(ManagerFielderTerritory.forPosition(.shortstop))
        XCTAssertEqual(middle.clamped(FieldPoint(x: 999, y: 999), from: FieldPoint(x: -10, y: 35)), FieldPoint(x: -2, y: 35))
        XCTAssertEqual(middle.clamped(FieldPoint(x: -999, y: 999), from: FieldPoint(x: -10, y: 27)), FieldPoint(x: -17, y: 27))
        XCTAssertFalse(middle.contains(FieldPoint(x: -5, y: 32)))
        let corner = try XCTUnwrap(ManagerFielderTerritory.forPosition(.first))
        XCTAssertEqual(corner.clamped(FieldPoint(x: 60, y: 12), from: FieldPoint(x: 20, y: 22)), FieldPoint(x: 14, y: 14))
        XCTAssertFalse(corner.contains(FieldPoint(x: 22, y: 20)))
        let center = try XCTUnwrap(ManagerFielderTerritory.forPosition(.center))
        XCTAssertEqual(center.clamped(FieldPoint(x: -99, y: 120), from: FieldPoint(x: 0, y: 73)), FieldPoint(x: -16, y: 90))
        XCTAssertFalse(center.contains(FieldPoint(x: -32, y: 62)))
        XCTAssertFalse(center.contains(FieldPoint(x: 2.4, y: 60)))
        XCTAssertNil(center.clamped(FieldPoint(x: .nan, y: 62), from: FieldPoint(x: 0, y: 73)))
        let duplicate = ManagerFielderPlacement(position: .center, point: FieldPoint(x: 1, y: 75))
        var plan = ManagerTacticsPlan.balanced
        plan.fieldingPlacements = [duplicate, duplicate]
        XCTAssertFalse(plan.hasValidFieldingPlacements)
    }

    func testCustomFieldingUsesTeamSnapshotThenOnePAOverrideAndReopens() throws {
        let teamPoint = FieldPoint(x: -13, y: 35), personal = FieldPoint(x: -6, y: 35), center = FieldPoint(x: 4, y: 83)
        var opening = ManagerTacticsPlan.balanced
        opening.setFieldingPoint(teamPoint, for: .shortstop); opening.setFieldingPoint(center, for: .center)
        var sawField = false
        for seed in 1...18 {
            var current = try game(opening: opening, manageHome: true, seed: UInt64(seed))
            let before = current
            let playerID = try XCTUnwrap(current.defendingTeam.lineup.defense[FieldPosition.shortstop.rawValue])
            let order = ManagerFielderPositionOrder(playerID: playerID, position: .shortstop, alignment: .standard, location: personal)
            XCTAssertFalse(order.clearsOrder)
            XCTAssertFalse(current.mayQueue(ManagerFielderPositionOrder(playerID: playerID, position: .shortstop,
                alignment: .standard, location: FieldPoint(x: -6, y: 27))))
            XCTAssertFalse(current.mayQueue(ManagerFielderPositionOrder(playerID: UUID(), position: .shortstop,
                alignment: .standard, location: personal)))
            let index = try XCTUnwrap(order.index)
            let cf = try XCTUnwrap(DetailedFieldRules.names.firstIndex(of: "CF"))
            XCTAssertEqual(current.activeTactics?.fieldingPositions[index], teamPoint)
            try ManagerMatchEngine.applyTacticsChange(&current, commandID: UUID(), batting: .balanced, pitching: .balanced,
                fielderOrder: order, battingChangesCount: 0)
            XCTAssertEqual(current.events, before.events); XCTAssertEqual(current.rngState, before.rngState)
            XCTAssertEqual(current.activeTactics?.fieldingPositions[index], personal)
            XCTAssertEqual(current.activeTactics?.fieldingPositions[cf], center)
            try ManagerMatchEngine.advancePlateAppearance(&current, capturePresentation: true)
            let event = try XCTUnwrap(current.events.last)
            XCTAssertEqual(event.tactics?.fielderOrder, order)
            XCTAssertEqual(event.tactics?.fieldingPlacements, opening.fieldingPlacements)
            XCTAssertNil(current.queuedFielderOrder)
            if current.defendingTeam.teamID == current.home.teamID {
                XCTAssertEqual(current.activeTactics?.fieldingPositions[index], teamPoint)
            }
            let reloaded = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(current))
            XCTAssertEqual(reloaded, current); try reloaded.validate()
            if let replay = event.presentation?.play {
                XCTAssertEqual(replay.fielders[index].first?.point, personal)
                XCTAssertEqual(replay.fielders[cf].first?.point, center)
                sawField = true; break
            }
        }
        XCTAssertTrue(sawField)
    }

    func testNewPolicyRequiresItsStateAndLegacyNilRemainsDecodable() throws {
        let legacy = try game(tactics: false)
        let decoded = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(legacy))
        XCTAssertEqual(decoded, legacy); XCTAssertNil(decoded.tactics); XCTAssertNil(decoded.rules.tacticsVersion)
        try decoded.validate()
        var new = try game(); new.tactics = nil
        XCTAssertThrowsError(try new.validate())
        var badLegacy = legacy; badLegacy.tactics = ManagerMatchTactics(managedTeamID: legacy.away.teamID)
        XCTAssertThrowsError(try badLegacy.validate())
        for rules in [ManagerMatchRules(version: 3, maximumInnings: 9, pitchingVersion: 1, tacticsVersion: 1),
                      ManagerMatchRules(version: 4, maximumInnings: 9, pitchingVersion: 1),
                      ManagerMatchRules(version: 4, maximumInnings: 9, pitchingVersion: 1, tacticsVersion: 2)] {
            XCTAssertThrowsError(try rules.validate())
        }
    }

    func testPitchingStandardChangesOnlyZoneChance() throws {
        let sample = try game()
        let batter = try XCTUnwrap(sample.away.player(sample.away.lineup.battingOrder[0]))
        var pitcher = try XCTUnwrap(sample.home.player(sample.home.starterID)); pitcher.abilities.control = 50
        let balanced = ManagerMatchEngine.project(batter: batter, pitcher: pitcher, pitches: 17, pressure: true)
        let attack = ManagerMatchEngine.project(batter: batter, pitcher: pitcher, pitches: 17, pressure: true, pitching: .attack)
        let lure = ManagerMatchEngine.project(batter: batter, pitcher: pitcher, pitches: 17, pressure: true, pitching: .lure)
        XCTAssertEqual(balanced.zoneChance, 0.56, accuracy: 0.000000001)
        XCTAssertEqual(attack.zoneChance, 0.585, accuracy: 0.000000001)
        XCTAssertEqual(lure.zoneChance, 0.535, accuracy: 0.000000001)
        for value in [attack, lure] {
            XCTAssertEqual(value.chaseChance, balanced.chaseChance); XCTAssertEqual(value.takeChance, balanced.takeChance)
            XCTAssertEqual(value.contactChance, balanced.contactChance); XCTAssertEqual(value.foulChance, balanced.foulChance)
            XCTAssertEqual(value.pitchQuality, balanced.pitchQuality); XCTAssertEqual(value.battedQuality, balanced.battedQuality)
            XCTAssertEqual(value.homeRunChance, balanced.homeRunChance)
        }
    }

    func testBattingExchangeUsesPostFatigueAbilitiesAndConservesAvailableTotalAtBounds() throws {
        let sample = try game()
        var player = try XCTUnwrap(sample.away.player(sample.away.lineup.battingOrder[0]))
        player.abilities.contact = 84; player.abilities.power = 62; player.fatigue = 75
        let raw = player
        let fatigued = ManagerMatchEngine.effectiveBatter(player, plateAppearances: 5, policyVersion: 1)
        let contact = ManagerTacticsRules.effectiveBatter(fatigued, using: .contact)
        XCTAssertEqual(contact.abilities.contact, fatigued.abilities.contact + 10, accuracy: 0.000000001)
        XCTAssertEqual(contact.abilities.power, fatigued.abilities.power - 10, accuracy: 0.000000001)
        XCTAssertEqual(contact.abilities.discipline, fatigued.abilities.discipline)
        XCTAssertEqual(contact.fatigue, fatigued.fatigue); XCTAssertEqual(player, raw)
        let cases: [(ManagerBattingTactic, Double, Double)] = [(.contact, 99, 3), (.contact, 80, 0.5),
            (.power, 3, 99), (.power, 0.5, 80), (.contact, 100, 0), (.power, 0, 100)]
        for (tactic, initialContact, initialPower) in cases {
            var bounded = player; bounded.abilities.contact = initialContact; bounded.abilities.power = initialPower
            let changed = ManagerTacticsRules.effectiveBatter(bounded, using: tactic)
            XCTAssertEqual(changed.abilities.contact + changed.abilities.power, initialContact + initialPower, accuracy: 0.000000001)
            XCTAssertTrue((0...100).contains(changed.abilities.contact)); XCTAssertTrue((0...100).contains(changed.abilities.power))
            XCTAssertLessThanOrEqual(abs(changed.abilities.contact - initialContact), 10)
            XCTAssertEqual(changed.abilities.discipline, bounded.abilities.discipline)
            XCTAssertEqual(changed.abilities.speed, bounded.abilities.speed); XCTAssertEqual(changed.fatigue, bounded.fatigue)
        }
        XCTAssertEqual(ManagerTacticsRules.effectiveBatter(player, using: .balanced), player)
    }

    func testBalancedKeepsLegacyPitchResultsOutcomesAndRandomOrderExactly() throws {
        var legacy = try game(tactics: false), current = try game()
        XCTAssertEqual(legacy.seed, current.seed)
        for _ in 0..<45 {
            if legacy.complete { break }
            try ManagerMatchEngine.advancePlateAppearance(&legacy)
            try ManagerMatchEngine.advancePlateAppearance(&current)
            var compact = current.events
            for index in compact.indices { compact[index].tactics = nil }
            XCTAssertEqual(compact, legacy.events); XCTAssertEqual(current.rngState, legacy.rngState)
            XCTAssertEqual(current.half, legacy.half); XCTAssertEqual(current.outs, legacy.outs)
            XCTAssertEqual(current.homeScore, legacy.homeScore); XCTAssertEqual(current.awayScore, legacy.awayScore)
            XCTAssertEqual(current.pitching, legacy.pitching)
        }
        XCTAssertTrue(current.events.allSatisfy { $0.tactics?.batting == .balanced && $0.tactics?.pitching == .balanced })
    }

    func testSameBoundaryEditsBindTheActualOffenseAndDefenseWithoutChangingOpponentPlan() throws {
        var sample = try game()
        let initial = sample
        try ManagerMatchEngine.applyTacticsChange(&sample, commandID: UUID(), batting: .power, pitching: .lure)
        try ManagerMatchEngine.applyTacticsChange(&sample, commandID: UUID(), batting: .contact, pitching: .attack)
        XCTAssertEqual(sample.tactics?.changes.map(\.eventCount), [0, 0])
        XCTAssertEqual(sample.events, initial.events); XCTAssertEqual(sample.rngState, initial.rngState)
        XCTAssertEqual(sample.currentTactics(for: sample.home.teamID), .balanced)
        XCTAssertEqual(sample.currentTactics(for: sample.away.teamID), ManagerTacticsPlan(batting: .contact, pitching: .attack))
        try ManagerMatchEngine.advancePlateAppearance(&sample)
        XCTAssertEqual(sample.events.last?.tactics?.batting, .contact)
        XCTAssertEqual(sample.events.last?.tactics?.pitching, .balanced)
        try ManagerMatchEngine.advanceHalfInning(&sample)
        try ManagerMatchEngine.advancePlateAppearance(&sample)
        XCTAssertEqual(sample.events.last?.half, 1)
        XCTAssertEqual(sample.events.last?.tactics?.batting, .balanced)
        XCTAssertEqual(sample.events.last?.tactics?.pitching, .attack)
        let roundTrip = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(sample))
        XCTAssertEqual(roundTrip, sample); try roundTrip.validate()
    }

    func testRecordedProfilesAndPastHistoryCannotBeRewritten() throws {
        var original = try game()
        let id = UUID()
        try ManagerMatchEngine.applyTacticsChange(&original, commandID: id, batting: .contact, pitching: .lure)
        try ManagerMatchEngine.advancePlateAppearance(&original)
        var missing = original; missing.events[0].tactics = nil
        XCTAssertThrowsError(try missing.validate())
        var changed = original
        changed.events[0].tactics = ManagerEventTactics(battingTeamID: original.away.teamID,
            pitchingTeamID: original.home.teamID, batting: .power, pitching: .balanced)
        XCTAssertThrowsError(try changed.validate())
        var history = original
        history.tactics?.changes[0] = ManagerTacticsChange(eventCount: 0, commandID: id, batting: .power, pitching: .lure)
        XCTAssertThrowsError(try history.validate())
        history = original; history.tactics?.changes = []
        XCTAssertThrowsError(try history.validate())
    }

    func testTailInstructionIsReadOnlyForSavedEventAndFutureOrDuplicateInstructionsAreRejected() throws {
        var sample = try game()
        try ManagerMatchEngine.advancePlateAppearance(&sample)
        let saved = sample.events, rng = sample.rngState, id = UUID()
        try ManagerMatchEngine.applyTacticsChange(&sample, commandID: id, batting: .power, pitching: .attack)
        XCTAssertEqual(sample.events, saved); XCTAssertEqual(sample.rngState, rng)
        XCTAssertEqual(sample.events[0].tactics?.batting, .balanced)
        try sample.validate()
        XCTAssertThrowsError(try ManagerMatchEngine.applyTacticsChange(&sample, commandID: id, batting: .contact, pitching: .lure))
        var future = sample
        future.tactics?.changes.append(ManagerTacticsChange(eventCount: sample.events.count + 1,
            commandID: UUID(), batting: .contact, pitching: .lure))
        XCTAssertThrowsError(try future.validate())
        var automatic = try game(managed: false)
        XCTAssertThrowsError(try ManagerMatchEngine.applyTacticsChange(&automatic, commandID: UUID(), batting: .power, pitching: .attack))
    }

    func testCapturedFairBallCompactsWithItsActualTacticsAndPreservesSceneValidation() throws {
        var sample = try game()
        try ManagerMatchEngine.applyTacticsChange(&sample, commandID: UUID(), batting: .contact, pitching: .attack)
        for _ in 0..<40 {
            if sample.complete { break }
            try ManagerMatchEngine.advancePlateAppearance(&sample, capturePresentation: true)
            if sample.events.last?.presentation?.play != nil { break }
        }
        let event = try XCTUnwrap(sample.events.last)
        XCTAssertNotNil(event.presentation?.play)
        XCTAssertNotNil(event.tactics)
        try sample.validate()
    }

    func testOpeningDeploymentChangesActualFieldersAndReplayAtTheSameContact() throws {
        var paired = 0
        for seed in 1...18 {
            var normal = try game(opening: .balanced, manageHome: true, seed: UInt64(seed))
            var shifted = try game(opening: ManagerTacticsPlan(batting: .balanced, pitching: .balanced, defense: .left),
                                   manageHome: true, seed: UInt64(seed))
            try ManagerMatchEngine.advancePlateAppearance(&normal, capturePresentation: true)
            try ManagerMatchEngine.advancePlateAppearance(&shifted, capturePresentation: true)
            let a = try XCTUnwrap(normal.events.first), b = try XCTUnwrap(shifted.events.first)
            XCTAssertEqual(a.pitches, b.pitches)
            XCTAssertEqual(a.rngAfter, b.rngAfter)
            XCTAssertEqual(b.tactics?.defense, .left)
            if let original = a.presentation?.play, let deployed = b.presentation?.play {
                paired += 1
                XCTAssertEqual(original.battedBall, deployed.battedBall)
                XCTAssertEqual(deployed.fielders.compactMap { $0.first?.point }, ManagerDefensiveAlignment.left.positions)
                XCTAssertNotEqual(original.fielders, deployed.fielders)
                try shifted.validate()
                var changed = shifted
                changed.tactics?.openingPlan?.defense = .right
                XCTAssertThrowsError(try changed.validate())
            }
        }
        XCTAssertGreaterThan(paired, 0)
        let base = DetailedFieldRules.positions
        XCTAssertEqual(ManagerDefensiveAlignment.left.positions[5].x, base[5].x - 7)
        XCTAssertEqual(ManagerDefensiveAlignment.right.positions[3].x, base[3].x + 7)
        XCTAssertEqual(ManagerDefensiveAlignment.deep.positions[7].y, base[7].y + 14)
        XCTAssertEqual(ManagerDefensiveAlignment.buntGuard.positions[4].y, base[4].y - 13)
        XCTAssertEqual(ManagerDefensiveAlignment.infieldIn.positions[3].y, base[3].y - 8)
    }

    func testDeeperFieldingCanCatchIdenticalFlyThatNormalFieldingCannot() {
        let hitter = FieldRunnerProfile(speed: 64, responsiblePitcher: "P")
        func fly(_ alignment: ManagerDefensiveAlignment) -> MatchDetailedPlay {
            DetailedFieldRules.resolveFly(half: 0, order: 0, landing: FieldPoint(x: 0, y: 86),
                flight: 1.6, runners: [nil, nil, nil], batter: hitter, outs: 0, stats: nil,
                defending: false, ownBatter: false, relayEnabled: true, positions: alignment.positions)
        }
        XCTAssertEqual(fly(.standard).fly?.caught, false)
        XCTAssertEqual(fly(.deep).fly?.caught, true)
    }

    func testQueuedStrongSwingChangesTheSeededPAAndIsConsumedExactlyOnce() throws {
        var changedResults = 0
        for seed in 1...16 {
            let plan = ManagerTacticsPlan(batting: .balanced, pitching: .balanced, preferredAttack: .aggressive)
            var normal = try game(opening: plan, seed: UInt64(seed))
            var ordered = normal
            XCTAssertNil(normal.queuedAttack)
            try ManagerMatchEngine.applyTacticsChange(&ordered, commandID: UUID(), batting: .balanced,
                pitching: .balanced, attack: .aggressive)
            XCTAssertEqual(ordered.rngState, normal.rngState)
            XCTAssertTrue(ordered.events.isEmpty)
            try ManagerMatchEngine.advancePlateAppearance(&ordered, capturePresentation: true)
            try ManagerMatchEngine.advancePlateAppearance(&normal, capturePresentation: true)
            let actual = try XCTUnwrap(ordered.events.first), control = try XCTUnwrap(normal.events.first)
            if actual.pitches != control.pitches || actual.outcome != control.outcome
                || actual.presentation?.play?.battedBall != control.presentation?.play?.battedBall { changedResults += 1 }
            XCTAssertEqual(actual.tactics?.attack, .aggressive)
            XCTAssertNil(ordered.queuedAttack)
            try ManagerMatchEngine.advancePlateAppearance(&ordered)
            XCTAssertNil(ordered.events.last?.tactics?.attack)
            XCTAssertEqual(ordered.events.first, actual)
            try ordered.validate()
        }
        XCTAssertGreaterThan(changedResults, 0)
    }

    func testBuntAndSacrificeFlyRequireLegalRunnersAndResolveThroughTheRealPitchLoop() throws {
        var buntBalls = 0, sacrificeHits = 0
        for seed in 1...35 {
            var sample = try game(opening: .balanced, seed: UInt64(seed))
            let command = UUID()
            XCTAssertThrowsError(try ManagerMatchEngine.applyTacticsChange(&sample, commandID: command,
                batting: .balanced, pitching: .balanced, attack: .bunt))
            XCTAssertThrowsError(try ManagerMatchEngine.applyTacticsChange(&sample, commandID: command,
                batting: .balanced, pitching: .balanced, attack: .sacrificeFly))
            while sample.half == 0 && !sample.mayQueue(.bunt) {
                try ManagerMatchEngine.advancePlateAppearance(&sample)
            }
            guard sample.mayQueue(.bunt) else { continue }
            let history = sample.events
            try ManagerMatchEngine.applyTacticsChange(&sample, commandID: command,
                batting: .balanced, pitching: .balanced, attack: .bunt)
            try ManagerMatchEngine.advancePlateAppearance(&sample, capturePresentation: true)
            let event = try XCTUnwrap(sample.events.last)
            XCTAssertEqual(Array(sample.events.dropLast()), history)
            XCTAssertEqual(event.tactics?.attack, .bunt)
            XCTAssertNotEqual(event.outcome, .homeRun)
            if let ball = event.presentation?.play?.battedBall {
                XCTAssertTrue(ball.kind == .bunt || ball.kind == .buntPop)
                buntBalls += 1
            }
            if event.outcome == .sacrificeBunt {
                let stats = sample.battingStats(for: event.batterID)
                XCTAssertEqual(stats.sacrificeBunts, 1)
                XCTAssertLessThan(stats.atBats, stats.plateAppearances)
                try stats.validate()
                sacrificeHits += 1
            }
            XCTAssertNil(sample.queuedAttack)
            try sample.validate()
        }
        XCTAssertGreaterThan(buntBalls, 0)
        XCTAssertGreaterThan(sacrificeHits, 0)
        // Seek an actual legal 3B situation independently; the bunt probe stops at any first baserunner.
        var lifted = 0
        for seed in 1...40 {
            var fly = try game(opening: .balanced, seed: UInt64(seed))
            while fly.half == 0 && fly.outs < 2 && !fly.mayQueue(.sacrificeFly) {
                try ManagerMatchEngine.advancePlateAppearance(&fly)
            }
            guard fly.mayQueue(.sacrificeFly) else { continue }
            var control = fly
            try ManagerMatchEngine.applyTacticsChange(&fly, commandID: UUID(), batting: .balanced,
                pitching: .balanced, attack: .sacrificeFly)
            try ManagerMatchEngine.advancePlateAppearance(&fly, capturePresentation: true)
            try ManagerMatchEngine.advancePlateAppearance(&control, capturePresentation: true)
            XCTAssertEqual(fly.events.last?.tactics?.attack, .sacrificeFly)
            XCTAssertEqual(fly.events.last?.pitches, control.events.last?.pitches)
            if let arced = fly.events.last?.presentation?.play?.battedBall,
               let unaltered = control.events.last?.presentation?.play?.battedBall,
               arced.angle > unaltered.angle { lifted += 1 }
            let restored = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(fly))
            XCTAssertEqual(restored, fly); try restored.validate()
        }
        XCTAssertGreaterThan(lifted, 0)
    }
}
