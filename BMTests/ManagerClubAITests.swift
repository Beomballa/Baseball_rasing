import XCTest
@testable import BM

@MainActor final class ManagerClubAITests: XCTestCase {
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

    private func world() throws -> ManagerWorld {
        let career = ManagerCareer(id: UUID(uuidString: "A3570000-0000-4000-8000-000000000001")!, name: "한지훈", teamID: "pro-stars",
            leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        return try ManagerWorldGeneration.make(for: career)
    }
    private func fixture() throws -> (world: ManagerWorld, teamID: String, roster: [ManagerWorldPlayer], rotation: [UUID]) {
        let world = try world(), teamID = try XCTUnwrap(world.rules.teamIDs.first { $0 != world.controlledClubID })
        let roster = world.roster(teamID), rotation = ManagerLineupRules.suggest(roster: roster).rotation
        return (world, teamID, roster, rotation)
    }
    private func selected(_ roster: [ManagerWorldPlayer], teamID: String, rotation: [UUID], scheduled: UUID? = nil)
        throws -> (lineup: ManagerLineup, starterID: UUID, decision: ManagerClubAILineupDecision) {
        try ManagerClubAIRules.select(roster: roster, teamID: teamID, rotation: rotation,
            scheduledStarterID: scheduled, settings: .v1)
    }
    private func index(_ id: UUID, in roster: [ManagerWorldPlayer]) throws -> Int {
        try XCTUnwrap(roster.firstIndex { $0.id == id })
    }
    private func changed(_ player: ManagerWorldPlayer, role: PlayerRole? = nil, position: String? = nil) -> ManagerWorldPlayer {
        ManagerWorldPlayer(id: player.id, name: player.name, birthDate: player.birthDate, number: player.number,
            teamID: player.teamID, role: role ?? player.role, position: position ?? player.position,
            abilities: player.abilities, fatigue: player.fatigue)
    }

    func testOnlyApprovedPolicyVersionAndThresholdCanBeValidated() throws {
        try ManagerClubAISettings.v1.validate()
        XCTAssertEqual(ManagerClubAISettings.v1.version, 1)
        XCTAssertEqual(ManagerClubAISettings.v1.recoveryThreshold, 40)
        for settings in [ManagerClubAISettings(version: 0, recoveryThreshold: 40),
                         ManagerClubAISettings(version: 2, recoveryThreshold: 40),
                         ManagerClubAISettings(version: 1, recoveryThreshold: 39),
                         ManagerClubAISettings(version: 1, recoveryThreshold: 41)] {
            XCTAssertThrowsError(try settings.validate())
            let sample = try fixture()
            XCTAssertThrowsError(try ManagerClubAIRules.select(roster: sample.roster, teamID: sample.teamID,
                rotation: sample.rotation, scheduledStarterID: nil, settings: settings))
        }
    }

    func testTrainingThresholdUsesAfterGameFatigueThirtyNineFortyAndFortyOne() {
        XCTAssertEqual(ManagerClubAIRules.trainingReason(afterGameFatigue: 39, settings: .v1), .balanced)
        XCTAssertEqual(ManagerClubAIRules.trainingReason(afterGameFatigue: 40, settings: .v1), .recovery)
        XCTAssertEqual(ManagerClubAIRules.trainingReason(afterGameFatigue: 41, settings: .v1), .recovery)
        XCTAssertEqual(ManagerClubAIRules.trainingReason(afterGameFatigue: 0, settings: .v1), .balanced)
        XCTAssertEqual(ManagerClubAIRules.trainingReason(afterGameFatigue: 100, settings: .v1), .recovery)
    }

    func testDefenseUsesRawDefenseBeforeFatigueThenStableIdentity() throws {
        let sample = try fixture()
        var roster = sample.roster
        let catchers = roster.indices.filter { roster[$0].position == "C" }
        XCTAssertEqual(catchers.count, 2)
        let a = catchers[0], b = catchers[1]
        roster[a].abilities.defense = 90; roster[a].fatigue = 100
        roster[b].abilities.defense = 89; roster[b].fatigue = 0
        XCTAssertEqual(try selected(roster, teamID: sample.teamID, rotation: sample.rotation).lineup.defense["C"], roster[a].id)
        roster[b].abilities.defense = 90
        XCTAssertEqual(try selected(roster, teamID: sample.teamID, rotation: sample.rotation).lineup.defense["C"], roster[b].id)
        roster[a].fatigue = 0
        let expected = [roster[a].id, roster[b].id].sorted { $0.uuidString < $1.uuidString }[0]
        XCTAssertEqual(try selected(roster, teamID: sample.teamID, rotation: sample.rotation).lineup.defense["C"], expected)
    }

    func testDHIsSelectedAfterEightPositionsAndNeverConsumesTheOnlyShortstopOrCenterFielder() throws {
        let sample = try fixture()
        var roster = sample.roster
        for i in roster.indices where roster[i].role == .batter {
            roster[i].abilities.contact = 10; roster[i].abilities.defense = 50; roster[i].fatigue = 0
        }
        let baseline = try selected(roster, teamID: sample.teamID, rotation: sample.rotation)
        let bench = try XCTUnwrap(roster.indices.first { roster[$0].role == .batter && !baseline.lineup.defense.values.contains(roster[$0].id) })
        let shortstop = try XCTUnwrap(roster.indices.first { roster[$0].position == "SS" })
        let center = try XCTUnwrap(roster.indices.first { roster[$0].position == "CF" })
        roster[shortstop].abilities.contact = 100; roster[center].abilities.contact = 100
        roster[bench].abilities.contact = 95; roster[bench].abilities.defense = 0
        let result = try selected(roster, teamID: sample.teamID, rotation: sample.rotation)
        XCTAssertEqual(result.lineup.defense["SS"], roster[shortstop].id)
        XCTAssertEqual(result.lineup.defense["CF"], roster[center].id)
        let dh = result.lineup.battingOrder.filter { !result.lineup.defense.values.contains($0) }
        XCTAssertEqual(dh, [roster[bench].id])
        XCTAssertEqual(Set(result.lineup.battingOrder).count, 9)
        XCTAssertEqual(Set(result.lineup.defense.values).count, 8)
        XCTAssertTrue(ManagerLineupRules.issues(result.lineup, roster: roster).isEmpty)
    }

    func testBattingOrderUsesEffectiveContactWithoutChangingRawAbility() throws {
        let sample = try fixture()
        var roster = sample.roster
        for i in roster.indices where roster[i].role == .batter { roster[i].abilities.contact = 10 }
        let tired = try XCTUnwrap(roster.indices.first { roster[$0].position == "SS" })
        let recovered = try XCTUnwrap(roster.indices.first { roster[$0].position == "CF" })
        roster[tired].abilities.contact = 100; roster[tired].fatigue = 100
        roster[recovered].abilities.contact = 80; roster[recovered].fatigue = 0
        let original = roster
        let result = try selected(roster, teamID: sample.teamID, rotation: sample.rotation)
        XCTAssertEqual(result.lineup.battingOrder[0], roster[recovered].id)
        XCTAssertEqual(result.lineup.battingOrder[1], roster[tired].id)
        XCTAssertEqual(try XCTUnwrap(result.decision.battingValues[roster[tired].id]), 70, accuracy: 0.000000001)
        XCTAssertEqual(try XCTUnwrap(result.decision.battingValues[roster[recovered].id]), 80, accuracy: 0.000000001)
        XCTAssertEqual(roster, original)
    }

    func testEqualEffectiveBattingValueUsesLowerFatigueAndThenIdentity() throws {
        let sample = try fixture()
        var roster = sample.roster
        for i in roster.indices where roster[i].role == .batter { roster[i].abilities.contact = 1 }
        let a = try XCTUnwrap(roster.indices.first { roster[$0].position == "SS" })
        let b = try XCTUnwrap(roster.indices.first { roster[$0].position == "CF" })
        roster[a].abilities.contact = 100; roster[a].fatigue = 80
        roster[b].abilities.contact = 100 * ManagerTrainingRules.fatigueFactor(80); roster[b].fatigue = 0
        let first = try selected(roster, teamID: sample.teamID, rotation: sample.rotation)
        XCTAssertEqual(first.decision.battingValues[roster[a].id], first.decision.battingValues[roster[b].id])
        XCTAssertEqual(first.lineup.battingOrder.first, roster[b].id)
        roster[a].abilities.contact = 80; roster[a].fatigue = 0
        let expected = [roster[a].id, roster[b].id].sorted { $0.uuidString < $1.uuidString }
        XCTAssertEqual(Array(try selected(roster, teamID: sample.teamID, rotation: sample.rotation).lineup.battingOrder.prefix(2)), expected)
    }

    func testFrozenRotationDoesNotRebuildAfterAnotherPitcherGainsStamina() throws {
        let sample = try fixture()
        var roster = sample.roster
        let outsider = try XCTUnwrap(roster.indices.first { roster[$0].role == .pitcher && !sample.rotation.contains(roster[$0].id) })
        for i in roster.indices where roster[i].role == .pitcher { roster[i].abilities.stamina = 10 }
        roster[outsider].abilities.stamina = 100
        XCTAssertTrue(ManagerLineupRules.suggest(roster: roster).rotation.contains(roster[outsider].id))
        let result = try selected(roster, teamID: sample.teamID, rotation: sample.rotation)
        XCTAssertEqual(result.lineup.rotation, sample.rotation)
        XCTAssertFalse(result.lineup.rotation.contains(roster[outsider].id))
    }

    func testScheduledStarterAtFortyIsKeptAlthoughTrainingWouldChooseRecovery() throws {
        let sample = try fixture()
        var roster = sample.roster
        let scheduled = sample.rotation[2], i = try index(scheduled, in: roster)
        roster[i].fatigue = 40
        let result = try selected(roster, teamID: sample.teamID, rotation: sample.rotation, scheduled: scheduled)
        XCTAssertEqual(result.starterID, scheduled)
        XCTAssertEqual(result.decision.scheduledStarterID, scheduled)
        XCTAssertEqual(result.decision.starterReason, .scheduled)
        XCTAssertEqual(ManagerClubAIRules.trainingReason(afterGameFatigue: roster[i].fatigue, settings: .v1), .recovery)
    }

    func testHighFatigueStarterChoosesFirstRecoveredInCircularOrderRatherThanLowestFatigue() throws {
        let sample = try fixture()
        var roster = sample.roster
        roster[try index(sample.rotation[4], in: roster)].fatigue = 41
        roster[try index(sample.rotation[0], in: roster)].fatigue = 80
        roster[try index(sample.rotation[1], in: roster)].fatigue = 40
        roster[try index(sample.rotation[2], in: roster)].fatigue = 0
        let result = try selected(roster, teamID: sample.teamID, rotation: sample.rotation, scheduled: sample.rotation[4])
        XCTAssertEqual(result.decision.scheduledStarterID, sample.rotation[4])
        XCTAssertEqual(result.starterID, sample.rotation[1])
        XCTAssertEqual(result.decision.starterReason, .recovered)
        XCTAssertEqual(result.lineup.rotation, sample.rotation)
    }

    func testNoRecoveredRotationMemberKeepsScheduledAndDoesNotUseFreshBullpen() throws {
        let sample = try fixture()
        var roster = sample.roster
        for id in sample.rotation { roster[try index(id, in: roster)].fatigue = 41 }
        XCTAssertTrue(roster.contains { $0.role == .pitcher && !sample.rotation.contains($0.id) && $0.fatigue == 0 })
        let scheduled = sample.rotation[3]
        let result = try selected(roster, teamID: sample.teamID, rotation: sample.rotation, scheduled: scheduled)
        XCTAssertEqual(result.starterID, scheduled)
        XCTAssertEqual(result.decision.starterReason, .noRecovered)
    }

    func testMissingOrForeignScheduledStarterUsesFirstFrozenSlot() throws {
        let sample = try fixture()
        for scheduled in [nil, UUID()] as [UUID?] {
            let result = try selected(sample.roster, teamID: sample.teamID, rotation: sample.rotation, scheduled: scheduled)
            XCTAssertEqual(result.starterID, sample.rotation[0])
            XCTAssertEqual(result.decision.scheduledStarterID, sample.rotation[0])
            XCTAssertEqual(result.decision.starterReason, .scheduled)
        }
    }

    func testInvalidRotationCountsDuplicateBatterAndForeignIDsAreRejected() throws {
        let sample = try fixture(), batter = try XCTUnwrap(sample.roster.first { $0.role == .batter })
        for rotation in [Array(sample.rotation.prefix(4)), Array(repeating: sample.rotation[0], count: 5),
                         [batter.id] + Array(sample.rotation.dropFirst()), [UUID()] + Array(sample.rotation.dropFirst())] {
            XCTAssertThrowsError(try selected(sample.roster, teamID: sample.teamID, rotation: rotation))
        }
    }

    func testInvalidRosterIdentityTeamRolePositionsFatigueAndNonFiniteAbilitiesAreRejected() throws {
        let sample = try fixture()
        var variants: [[ManagerWorldPlayer]] = []
        var roster = sample.roster; roster.removeLast(); variants.append(roster)
        roster = sample.roster; roster[1] = roster[0]; variants.append(roster)
        roster = sample.roster; roster[0].teamID = "pro-foreign"; variants.append(roster)
        roster = sample.roster; roster[0].fatigue = -1; variants.append(roster)
        roster = sample.roster; roster[0].fatigue = 101; variants.append(roster)
        roster = sample.roster; roster[0].abilities.contact = .nan; variants.append(roster)
        roster = sample.roster; roster[0].abilities.defense = .infinity; variants.append(roster)
        roster = sample.roster; roster[0].abilities.stamina = 100.01; variants.append(roster)
        roster = sample.roster; roster[0] = changed(roster[0], role: .batter, position: "C"); variants.append(roster)
        let ss = try XCTUnwrap(sample.roster.firstIndex { $0.position == "SS" })
        roster = sample.roster; roster[ss] = changed(roster[ss], position: "1B"); variants.append(roster)
        for invalid in variants { XCTAssertThrowsError(try selected(invalid, teamID: sample.teamID, rotation: sample.rotation)) }
        XCTAssertThrowsError(try selected(sample.roster, teamID: "", rotation: sample.rotation))
        roster = sample.roster
        for i in roster.indices { roster[i].teamID = "pro-foreign" }
        XCTAssertThrowsError(try selected(roster, teamID: "pro-foreign", rotation: sample.rotation))
    }

    func testInitialRotationsUseAllNineOpponentsExistingStaminaRankingAndStableTies() throws {
        var world = try world()
        for i in world.players.indices where world.players[i].role == .pitcher { world.players[i].abilities.stamina = 70 }
        let original = world, rotations = try ManagerClubAIRules.initialRotations(in: world)
        XCTAssertEqual(rotations.count, 9); XCTAssertNil(rotations[world.controlledClubID])
        for team in world.rules.teamIDs where team != world.controlledClubID {
            let pitchers = world.roster(team).filter { $0.role == .pitcher }.sorted { $0.id.uuidString < $1.id.uuidString }
            XCTAssertEqual(rotations[team], Array(pitchers.prefix(5).map(\.id)))
        }
        world.players.reverse()
        XCTAssertEqual(try ManagerClubAIRules.initialRotations(in: world), rotations)
        world.players.reverse(); XCTAssertEqual(world, original)
    }

    func testDecisionAndAdoptionCodableRoundTripAndRosterPermutationReproduceExactly() throws {
        let sample = try fixture(), result = try selected(sample.roster, teamID: sample.teamID, rotation: sample.rotation)
        let shuffled = try selected(Array(sample.roster.reversed()), teamID: sample.teamID, rotation: sample.rotation)
        XCTAssertEqual(shuffled.lineup, result.lineup); XCTAssertEqual(shuffled.decision, result.decision)
        XCTAssertEqual(result.decision.policyVersion, 1); XCTAssertEqual(result.decision.teamID, sample.teamID)
        XCTAssertEqual(Set(result.decision.battingValues.keys), Set(result.lineup.battingOrder))
        XCTAssertEqual(result.decision.battingValues.count, 9)
        let decisionBytes = try JSONEncoder().encode(result.decision)
        XCTAssertEqual(try JSONDecoder().decode(ManagerClubAILineupDecision.self, from: decisionBytes), result.decision)
        let adoption = ManagerClubAIAdoption(settings: .v1, adoptedAt: sample.world.gameDate,
            adoptedRevision: 1, commandID: UUID(), rotations: try ManagerClubAIRules.initialRotations(in: sample.world))
        let bytes = try JSONEncoder().encode(adoption)
        XCTAssertEqual(try JSONDecoder().decode(ManagerClubAIAdoption.self, from: bytes), adoption)
        let rotationDescription = sample.rotation.map { $0.uuidString }.joined(separator: ",")
        let evidence = XCTAttachment(string: "team=\(sample.teamID)\npolicy=1\nrotation=\(rotationDescription)\nscheduled=\(result.decision.scheduledStarterID)\nactual=\(result.starterID)\nreason=\(result.decision.starterReason.rawValue)\nbattingCount=\(result.decision.battingValues.count)")
        evidence.name = "club-ai-decision-identities"; evidence.lifetime = .keepAlways; add(evidence)
    }

    func testDecisionReadsDoNotChangeWorldSeedDatePlayersOrExistingPreparation() throws {
        let sample = try fixture(), original = sample.world
        for _ in 0..<3 {
            _ = try selected(sample.roster, teamID: sample.teamID, rotation: sample.rotation)
            _ = try ManagerClubAIRules.initialRotations(in: sample.world)
        }
        XCTAssertEqual(sample.world, original)
        XCTAssertEqual(sample.world.seed, original.seed); XCTAssertEqual(sample.world.gameDate, original.gameDate)
        XCTAssertEqual(sample.world.players, original.players); XCTAssertEqual(sample.world.preparation, original.preparation)
        XCTAssertEqual(sample.world.play, original.play)
    }
}
