import XCTest
@testable import BM

@MainActor final class ManagerBattingChangeTests: XCTestCase {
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

    private func game(policy: Bool = true, position: String = "DH", managed: Bool = true, fieldPolicy: Bool = false) throws -> ManagerMatchGame {
        let career = ManagerCareer(id: UUID(uuidString: "A3570000-0000-4000-8000-000000000005")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        let world = try ManagerWorldGeneration.make(for: career), fixture = try XCTUnwrap(world.fixtures.first)
        func team(_ id: String) throws -> ManagerMatchTeam {
            let roster = world.roster(id)
            var lineup = ManagerLineupRules.suggest(roster: roster)
            if id == fixture.awayID {
                let defenders = Set(lineup.defense.values)
                var dh = try XCTUnwrap(lineup.battingOrder.first { !defenders.contains($0) })
                if position == "C" {
                    let benchC = try XCTUnwrap(roster.first { $0.position == "C" && $0.id != lineup.defense["C"] })
                    if benchC.id == dh {
                        let alternate = try XCTUnwrap(roster.first { $0.role == .batter && !defenders.contains($0.id) && $0.id != benchC.id })
                        lineup.battingOrder[lineup.battingOrder.firstIndex(of: dh)!] = alternate.id
                        dh = alternate.id
                    }
                }
                let outgoing: UUID
                if position == "DH" { outgoing = dh }
                else { outgoing = try XCTUnwrap(lineup.defense[position]) }
                lineup.battingOrder.removeAll { $0 == outgoing }; lineup.battingOrder.insert(outgoing, at: 0)
                if fieldPolicy && position == "C" {
                    lineup.battingOrder.removeAll { $0 == dh }; lineup.battingOrder.insert(dh, at: 1)
                }
            }
            return ManagerMatchTeam(teamID: id, players: roster, lineup: lineup, starterID: lineup.rotation[0])
        }
        return try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID), away: team(fixture.awayID),
            rules: ManagerMatchRules(version: fieldPolicy ? 6 : policy ? 5 : 4, maximumInnings: 9, battingFatigueVersion: 1,
                pitchingVersion: 1, tacticsVersion: 1, battingChangeVersion: policy ? 1 : nil),
            seed: ManagerSeasonPlay.seed(world: world, fixture: fixture), managedTeamID: managed ? fixture.awayID : nil)
    }

    private func candidate(_ game: ManagerMatchGame) throws -> ManagerWorldPlayer {
        try XCTUnwrap(game.availablePinchHitters(teamID: game.away.teamID).first)
    }

    func testManualPinchHitterRecommendationPromotesOnlyOneByContactFatiguePowerAndID() throws {
        let sample = try game()
        var bench = sample.availablePinchHitters(teamID: sample.away.teamID).sorted { $0.id.uuidString > $1.id.uuidString }
        guard bench.count >= 3 else { return XCTFail("지명타자 교체 후보가 3명 이상 필요합니다.") }
        for index in bench.indices {
            bench[index].abilities.contact = 50
            bench[index].fatigue = 20
            bench[index].abilities.power = 50
        }
        let original = bench.map(\.id)
        let tied = ManagerPinchHitterRecommendation.promotingBest(in: bench)
        XCTAssertEqual(tied.map(\.id), [try XCTUnwrap(original.last)] + Array(original.dropLast()))
        bench[1].abilities.power = 80
        XCTAssertEqual(ManagerPinchHitterRecommendation.promotingBest(in: bench).first?.id, original[1])
        bench[0].fatigue = 10
        XCTAssertEqual(ManagerPinchHitterRecommendation.promotingBest(in: bench), bench)
        bench[2].abilities.contact = 51
        let ranked = ManagerPinchHitterRecommendation.promotingBest(in: bench)
        XCTAssertEqual(ranked.first?.id, original[2])
        XCTAssertEqual(ranked.dropFirst().map(\.id), original.filter { $0 != original[2] })
        XCTAssertEqual(bench.map(\.id), original)
        XCTAssertTrue(ManagerPinchHitterRecommendation.promotingBest(in: []).isEmpty)
    }

    func testManualRecommendationRequiresCurrentLegalPlateWithoutMutatingTheGame() throws {
        let sample = try game(position: "C", fieldPolicy: true)
        let original = sample
        let teamID = sample.away.teamID
        let options = ManagerPinchHitterRecommendation.candidates
        XCTAssertTrue(options(sample, teamID, false).isEmpty)
        XCTAssertTrue(options(sample, sample.home.teamID, true).isEmpty)
        XCTAssertTrue(options(try game(policy: false), teamID, true).isEmpty)
        let candidates = options(sample, teamID, true)
        XCTAssertFalse(candidates.isEmpty)
        XCTAssertTrue(candidates.allSatisfy { $0.position == "C" })
        XCTAssertEqual(Set(candidates.map(\.id)), Set(sample.availablePinchHitters(teamID: teamID).map(\.id)))
        XCTAssertEqual(sample, original)
    }

    func testNewPolicyRequiresStateAndLegacyFourRemainsNil() throws {
        let legacy = try game(policy: false)
        XCTAssertNil(legacy.battingChanges); XCTAssertNil(legacy.appearedBatterIDs(teamID: legacy.away.teamID))
        let decoded = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(legacy))
        XCTAssertEqual(decoded, legacy); try decoded.validate()
        var missing = try game(); missing.battingChanges = nil
        XCTAssertThrowsError(try missing.validate())
        var changedLegacy = legacy; changedLegacy.battingChanges = ManagerMatchBattingChanges(managedTeamID: legacy.away.teamID)
        XCTAssertThrowsError(try changedLegacy.validate())
        for rules in [ManagerMatchRules(version: 4, maximumInnings: 9, pitchingVersion: 1, tacticsVersion: 1, battingChangeVersion: 1),
                      ManagerMatchRules(version: 5, maximumInnings: 9, pitchingVersion: 1, tacticsVersion: 1),
                      ManagerMatchRules(version: 5, maximumInnings: 9, pitchingVersion: 1, tacticsVersion: 1, battingChangeVersion: 2)] {
            XCTAssertThrowsError(try rules.validate())
        }
    }

    func testDHPinchHitterKeepsSameSlotInitialTeamsDefenseRotationAndRandomState() throws {
        var sample = try game()
        let original = sample, incoming = try candidate(sample), outgoing = try XCTUnwrap(sample.nextBatterID)
        try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: incoming.id)
        XCTAssertEqual(sample.nextOrder, 0); XCTAssertEqual(sample.nextBatterID, incoming.id)
        XCTAssertEqual(sample.battingChanges?.changes.last?.outgoingID, outgoing)
        XCTAssertEqual(sample.battingChanges?.changes.last?.position, "DH")
        XCTAssertEqual(sample.battingTeam.lineup.defense, original.away.lineup.defense)
        XCTAssertEqual(sample.battingTeam.lineup.rotation, original.away.lineup.rotation)
        XCTAssertEqual(Array(sample.battingTeam.lineup.battingOrder.dropFirst()), Array(original.away.lineup.battingOrder.dropFirst()))
        XCTAssertEqual(sample.home, original.home); XCTAssertEqual(sample.away, original.away)
        XCTAssertEqual(sample.events, original.events); XCTAssertEqual(sample.rngState, original.rngState)
        try sample.validate()
    }

    func testFielderReplacementAllowsOnlySamePrimaryPositionAndCarriesThatDefenseForward() throws {
        var sample = try game(position: "C")
        let original = sample, incoming = try candidate(sample), outgoing = try XCTUnwrap(sample.nextBatterID)
        XCTAssertEqual(incoming.position, "C")
        XCTAssertTrue(sample.availablePinchHitters(teamID: sample.away.teamID).allSatisfy { $0.position == "C" })
        let wrong = try XCTUnwrap(sample.away.players.first { $0.role == .batter && $0.position != "C" && !sample.away.lineup.battingOrder.contains($0.id) })
        XCTAssertThrowsError(try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: wrong.id))
        try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: incoming.id)
        XCTAssertEqual(sample.battingTeam.lineup.defense["C"], incoming.id)
        for (position, id) in original.away.lineup.defense where position != "C" { XCTAssertEqual(sample.battingTeam.lineup.defense[position], id) }
        XCTAssertEqual(sample.away.lineup.defense["C"], outgoing)
        try ManagerMatchEngine.advanceHalfInning(&sample)
        XCTAssertEqual(sample.half, 1)
        XCTAssertEqual(sample.defendingTeam.lineup.defense["C"], incoming.id)
        let defenders = try sample.defendingTeam.fielders(pitcherID: sample.currentPitcherID(for: sample.defendingTeam))
        XCTAssertEqual(defenders.first { $0.position == "C" }?.id, incoming.id.uuidString)
        try ManagerMatchEngine.advancePlateAppearance(&sample, capturePresentation: true)
        XCTAssertEqual(sample.events.last?.half, 1)
        try sample.validate()
    }

    func testRepeatedSameBoundaryChangesExcludeEveryRemovedPlayerEvenWithoutAnAppearance() throws {
        var sample = try game()
        let outgoing = try XCTUnwrap(sample.nextBatterID), first = try candidate(sample)
        try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: first.id)
        let second = try candidate(sample)
        try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: second.id)
        XCTAssertEqual(sample.battingChanges?.changes.map(\.eventCount), [0, 0])
        XCTAssertEqual(sample.removedBatterIDs(teamID: sample.away.teamID), Set([outgoing, first.id]))
        XCTAssertThrowsError(try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: outgoing))
        XCTAssertThrowsError(try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: first.id))
        XCTAssertEqual(sample.appearedBatterIDs(teamID: sample.away.teamID), Set<UUID>())
        try ManagerMatchEngine.advancePlateAppearance(&sample)
        XCTAssertEqual(sample.events.last?.batterID, second.id)
        XCTAssertEqual(sample.appearedBatterIDs(teamID: sample.away.teamID), Set([second.id]))
        XCTAssertFalse(try XCTUnwrap(sample.appearedBatterIDs(teamID: sample.away.teamID)).contains(first.id))
    }

    func testInvalidSlotPitcherExistingStarterAndOpponentBoundariesAreRejected() throws {
        var sample = try game()
        let incoming = try candidate(sample), outgoing = try XCTUnwrap(sample.nextBatterID)
        XCTAssertFalse(sample.canChangeBatter(teamID: sample.home.teamID))
        XCTAssertThrowsError(try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: sample.away.starterID))
        XCTAssertThrowsError(try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: sample.away.lineup.battingOrder[1]))
        XCTAssertThrowsError(try sample.recordBattingChange(ManagerBattingChange(eventCount: 0, commandID: UUID(),
            teamID: sample.away.teamID, orderIndex: 1, outgoingID: outgoing, incomingID: incoming.id, position: "DH")))
        try ManagerMatchEngine.advanceHalfInning(&sample)
        XCTAssertFalse(sample.canChangeBatter(teamID: sample.away.teamID))
        XCTAssertThrowsError(try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: incoming.id))
        var automated = try game(managed: false)
        XCTAssertFalse(automated.canChangeBatter(teamID: automated.away.teamID))
        XCTAssertThrowsError(try ManagerMatchEngine.applyBatterChange(&automated, commandID: UUID(), incomingID: incoming.id))
    }

    func testAppearanceUsesRealBatterAndEachDefensivePAButNotUnusedDHOrDroppedSubstitute() throws {
        var sample = try game(position: "C")
        let outgoing = try XCTUnwrap(sample.nextBatterID), incoming = try candidate(sample)
        try ManagerMatchEngine.applyBatterChange(&sample, commandID: UUID(), incomingID: incoming.id)
        try ManagerMatchEngine.advancePlateAppearance(&sample)
        XCTAssertEqual(sample.appearedBatterIDs(teamID: sample.away.teamID), Set([incoming.id]))
        XCTAssertEqual(sample.appearedBatterIDs(teamID: sample.home.teamID), Set(sample.home.lineup.defense.values))
        try ManagerMatchEngine.advanceHalfInning(&sample)
        try ManagerMatchEngine.advancePlateAppearance(&sample)
        let appeared = try XCTUnwrap(sample.appearedBatterIDs(teamID: sample.away.teamID))
        XCTAssertTrue(appeared.isSuperset(of: Set(sample.defendingTeam.lineup.defense.values)))
        XCTAssertTrue(appeared.contains(incoming.id)); XCTAssertFalse(appeared.contains(outgoing))
    }

    func testHistoryCannotBeRemovedReassignedOrAppliedToAFutureUnplayedBoundary() throws {
        var sample = try game()
        let id = UUID(), incoming = try candidate(sample)
        try ManagerMatchEngine.applyBatterChange(&sample, commandID: id, incomingID: incoming.id)
        try ManagerMatchEngine.advancePlateAppearance(&sample, capturePresentation: true)
        XCTAssertEqual(sample.events[0].batterID, incoming.id)
        try sample.validate()
        var missing = sample; missing.battingChanges?.changes = []
        XCTAssertThrowsError(try missing.validate())
        var changed = sample
        let recorded = try XCTUnwrap(changed.battingChanges?.changes[0])
        changed.battingChanges?.changes[0] = ManagerBattingChange(eventCount: recorded.eventCount, commandID: id,
            teamID: recorded.teamID, orderIndex: recorded.orderIndex, outgoingID: recorded.outgoingID,
            incomingID: incoming.id, position: "C")
        XCTAssertThrowsError(try changed.validate())
        var future = sample
        future.battingChanges?.changes.append(ManagerBattingChange(eventCount: sample.events.count + 1,
            commandID: UUID(), teamID: recorded.teamID, orderIndex: sample.nextOrder,
            outgoingID: recorded.incomingID, incomingID: recorded.outgoingID, position: "DH"))
        XCTAssertThrowsError(try future.validate())
        let restored = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(sample))
        XCTAssertEqual(restored, sample); try restored.validate()
    }

    func testNoSubstitutionKeepsPreviousTacticsGameOutcomesAndRandomOrder() throws {
        var legacy = try game(policy: false), current = try game()
        for _ in 0..<45 {
            if legacy.complete { break }
            try ManagerMatchEngine.advancePlateAppearance(&legacy)
            try ManagerMatchEngine.advancePlateAppearance(&current)
            XCTAssertEqual(current.events, legacy.events); XCTAssertEqual(current.rngState, legacy.rngState)
            XCTAssertEqual(current.homeScore, legacy.homeScore); XCTAssertEqual(current.awayScore, legacy.awayScore)
            XCTAssertEqual(current.pitching, legacy.pitching); XCTAssertEqual(current.tactics, legacy.tactics)
        }
        XCTAssertEqual(current.home, legacy.home); XCTAssertEqual(current.away, legacy.away)
    }

    private func fieldCommand(_ game: ManagerMatchGame, _ target: ManagerFieldSubstitutionTarget,
                              incoming: UUID) throws -> ManagerChangeBatterCommand {
        let slot = try XCTUnwrap(game.fieldSubstitutionSlot(target, teamID: game.away.teamID))
        return .init(id: UUID(), expectedRevision: 0, expectedGameDate: game.fixture.date, fixtureID: game.fixture.id,
                     expectedEventCount: game.events.count, expectedOrderIndex: slot.orderIndex,
                     outgoingBatterID: slot.player.id, incomingBatterID: incoming, target: target)
    }

    private func recordCheckedWalk(_ game: inout ManagerMatchGame) throws {
        let batter = try XCTUnwrap(game.nextBatterID), pitcher = game.currentPitcherID(for: game.defendingTeam)
        let bases = ManagerMatchGame.walk(game.bases, batter: batter), pitches = Array(repeating: ManagerMatchPitch.ball, count: 4)
        var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter, pitcherID: pitcher,
            pitches: pitches, outcome: .walk, outsBefore: game.outs, outsAdded: 0, basesBefore: game.bases,
            basesAfter: bases.bases, scored: bases.scored, retired: [], rbi: bases.scored.count, fielderID: nil,
            rngBefore: game.rngState, rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: .walk))
        event.tactics = game.activeTactics
        try game.record(event)
    }

    func testPinchRunnerRetainsReachAndPitcherAndUsesNewRunnerInActualPlay() throws {
        // This checked four-walk vector isolates run responsibility from simulation randomness.
        var sample = try game(fieldPolicy: true)
        for _ in 0..<3 { try recordCheckedWalk(&sample) }
        let target = ManagerFieldSubstitutionTarget.runner(base: 3), base = 3
        let incoming = try XCTUnwrap(sample.availableFieldSubstitutes(target, teamID: sample.away.teamID).first)
        var actualNextPA = sample
        try ManagerMatchEngine.applyFieldSubstitution(&actualNextPA, command: fieldCommand(sample, target, incoming: incoming.id),
                                                       teamID: sample.away.teamID, target: target)
        let visit = try XCTUnwrap(RecordedExchange.manager(actualNextPA, at: actualNextPA.events.count,
                                                           half: actualNextPA.half, pitcher: false))
        XCTAssertEqual(visit.role, .pinchRun)
        XCTAssertEqual(visit.location, "3루")
        XCTAssertEqual(visit.incoming.id, incoming.id.uuidString)
        try ManagerMatchEngine.advancePlateAppearance(&actualNextPA, capturePresentation: true)
        XCTAssertEqual(actualNextPA.events.last?.basesBefore[base - 1], incoming.id)
        let before = sample, slot = try XCTUnwrap(sample.fieldSubstitutionSlot(target, teamID: sample.away.teamID))
        let command = try fieldCommand(sample, target, incoming: incoming.id)
        let origin = try XCTUnwrap(sample.events.last { $0.half == sample.half && $0.batterID == slot.player.id && $0.basesAfter.contains(slot.player.id) })
        try ManagerMatchEngine.applyFieldSubstitution(&sample, command: command, teamID: sample.away.teamID, target: target)
        let marks = InplayBaseRunner.manager(sample)
        XCTAssertEqual(marks.map(\.base), [1, 2, 3])
        XCTAssertEqual(marks.last?.athlete.id, incoming.id.uuidString)
        XCTAssertEqual(marks.last?.athlete.number, incoming.number)
        let replay = ManagerSpectatorPlayback.displayedGame(sample, eventNumber: before.events.last?.number, finished: true)
        XCTAssertEqual(InplayBaseRunner.manager(replay).last?.athlete.id, slot.player.id.uuidString)
        XCTAssertEqual(sample.bases[base - 1], incoming.id); XCTAssertEqual(sample.nextBatterID, before.nextBatterID)
        XCTAssertEqual(sample.events, before.events); XCTAssertEqual(sample.rngState, before.rngState)
        XCTAssertEqual(sample.battingChanges?.changes.last?.responsiblePitcherID, origin.pitcherID)
        XCTAssertEqual(sample.runnerOriginPitcher(incoming.id), origin.pitcherID)
        XCTAssertEqual(sample.battingTeam.lineup.battingOrder[slot.orderIndex], incoming.id)
        XCTAssertFalse(sample.availableFieldSubstitutes(target, teamID: sample.away.teamID).contains { $0.id == slot.player.id })
        XCTAssertEqual(ManagerSpectatorPlayback.displayedGame(sample, eventNumber: before.events.last?.number, finished: true).bases, before.bases)
        try recordCheckedWalk(&sample)
        XCTAssertEqual(sample.events.last?.basesBefore[base - 1], incoming.id)
        XCTAssertTrue(try XCTUnwrap(sample.events.last).scored.contains(incoming.id))
        XCTAssertTrue(try XCTUnwrap(sample.appearedBatterIDs(teamID: sample.away.teamID)).contains(incoming.id))
        XCTAssertEqual(Array(sample.events.dropLast()), before.events)
        let reopened = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(sample))
        XCTAssertEqual(reopened, sample); try reopened.validate()
    }

    func testDefenseAndV5RejectWrongPositionReentryAndMidHalf() throws {
        var sample = try game(position: "C", fieldPolicy: true)
        let target = ManagerFieldSubstitutionTarget.defense(.catcher)
        XCTAssertFalse(sample.isFieldSubstitutionWindow(target, teamID: sample.away.teamID))
        try ManagerMatchEngine.advanceHalfInning(&sample)
        let before = sample, team = sample.away.teamID
        let slot = try XCTUnwrap(sample.fieldSubstitutionSlot(target, teamID: team))
        let candidates = sample.availableFieldSubstitutes(target, teamID: team)
        let incoming = try XCTUnwrap(candidates.first)
        let wrong = try XCTUnwrap(sample.away.players.first { $0.role == .batter && $0.position != "C" && !sample.defendingTeam.lineup.battingOrder.contains($0.id) })
        XCTAssertThrowsError(try ManagerMatchEngine.applyFieldSubstitution(&sample, command: fieldCommand(sample, target, incoming: wrong.id), teamID: team, target: target))
        XCTAssertEqual(sample, before)
        try ManagerMatchEngine.applyFieldSubstitution(&sample, command: fieldCommand(sample, target, incoming: incoming.id), teamID: team, target: target)
        let visit = try XCTUnwrap(RecordedExchange.manager(sample, at: sample.events.count, half: sample.half, pitcher: false))
        XCTAssertEqual(visit.role, .defense)
        XCTAssertEqual(visit.location, target.label)
        XCTAssertEqual(visit.incoming.id, incoming.id.uuidString)
        XCTAssertEqual(visit.outgoing.id, slot.player.id.uuidString)
        XCTAssertEqual(sample.defendingTeam.lineup.defense["C"], incoming.id)
        XCTAssertEqual(sample.defendingTeam.lineup.battingOrder[slot.orderIndex], incoming.id)
        XCTAssertEqual(sample.events, before.events); XCTAssertEqual(sample.rngState, before.rngState)
        XCTAssertEqual(sample.currentPitcherID(for: sample.defendingTeam), before.currentPitcherID(for: before.defendingTeam))
        XCTAssertFalse(sample.availableFieldSubstitutes(target, teamID: team).contains { $0.id == slot.player.id })
        try ManagerMatchEngine.advancePlateAppearance(&sample, capturePresentation: true)
        XCTAssertFalse(sample.isFieldSubstitutionWindow(target, teamID: team))
        XCTAssertEqual(sample.effectiveTeam(teamID: team, atEventCount: try XCTUnwrap(sample.events.last).number)?.lineup.defense["C"], incoming.id)
        try sample.validate()
        var legacy = try game(position: "C")
        try ManagerMatchEngine.advanceHalfInning(&legacy)
        XCTAssertFalse(legacy.isFieldSubstitutionWindow(target, teamID: legacy.away.teamID))
        XCTAssertTrue(legacy.availableFieldSubstitutes(target, teamID: legacy.away.teamID).isEmpty)
        try legacy.validate()
    }


    func testCurrentProjectionKeepsPendingRunnerAfterAnotherSameBoundaryChange() throws {
        var original = try game(position: "C", fieldPolicy: true)
        try recordCheckedWalk(&original)
        let team = original.away.teamID, base = 1
        let target = ManagerFieldSubstitutionTarget.runner(base: base)
        let substitute = try XCTUnwrap(original.availableFieldSubstitutes(target, teamID: team).first)
        var current = original
        try ManagerMatchEngine.applyFieldSubstitution(&current, command: fieldCommand(original, target, incoming: substitute.id),
                                                      teamID: team, target: target)
        let nextBatter = try XCTUnwrap(current.availablePinchHitters(teamID: team).first)
        try ManagerMatchEngine.applyBatterChange(&current, commandID: UUID(), incomingID: nextBatter.id)
        XCTAssertNil(current.battingChanges?.changes.last?.target)
        XCTAssertFalse(ManagerSpectatorPlayback.showsChangedLineup(current, atLatestBoundary: false))
        XCTAssertTrue(ManagerSpectatorPlayback.showsChangedLineup(current, atLatestBoundary: true))
        let cast = InplayCast.manager(game: current, event: nil, batting: current.battingTeam, defending: current.defendingTeam)
        XCTAssertEqual(cast.runners[substitute.id.uuidString]?.number, substitute.number)
        XCTAssertNil(cast.runners[original.bases[0]!.uuidString])
        XCTAssertNil(ManagerSpectatorPlayback.currentFieldProjection(current, atLatestBoundary: false))
        XCTAssertEqual(ManagerSpectatorPlayback.currentFieldProjection(current, atLatestBoundary: true), current)
        XCTAssertEqual(current.bases[base - 1], substitute.id)
        let past = ManagerSpectatorPlayback.displayedGame(current, eventNumber: original.events.last?.number, finished: true)
        XCTAssertEqual(past.bases, original.bases)
        XCTAssertEqual(past.battingChanges?.changes.count, 0)
        try current.validate()
    }

}
