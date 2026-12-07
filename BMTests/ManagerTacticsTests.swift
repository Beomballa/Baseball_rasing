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

    private func game(tactics: Bool = true, managed: Bool = true) throws -> ManagerMatchGame {
        let career = ManagerCareer(id: UUID(uuidString: "A3570000-0000-4000-8000-000000000004")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        let world = try ManagerWorldGeneration.make(for: career), fixture = try XCTUnwrap(world.fixtures.first)
        func team(_ id: String) -> ManagerMatchTeam {
            let roster = world.roster(id), lineup = ManagerLineupRules.suggest(roster: roster)
            return ManagerMatchTeam(teamID: id, players: roster, lineup: lineup, starterID: lineup.rotation[0])
        }
        return try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID), away: team(fixture.awayID),
            rules: ManagerMatchRules(version: tactics ? 4 : 3, maximumInnings: 9,
                battingFatigueVersion: 1, pitchingVersion: 1, tacticsVersion: tactics ? 1 : nil),
            seed: ManagerSeasonPlay.seed(world: world, fixture: fixture), managedTeamID: managed ? fixture.awayID : nil)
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
}
