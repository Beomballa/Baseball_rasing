import XCTest
@testable import BM

@MainActor final class ManagerBattingChangeStoreTests: XCTestCase {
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

    private func fixture() throws -> (URL, URL, ManagerCareer) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manager-batter-change-store-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let profile = folder.appendingPathComponent("profiles.json")
        var draft = ManagerDraft(id: UUID(uuidString: "A3580000-0000-4000-8000-000000000005")!)
        draft.name = "교체감독"; draft.teamID = "pro-stars"
        return (folder, profile, try ManagerCareerStore(url: profile).create(draft))
    }

    private func ready(_ store: ManagerWorldStore, _ career: ManagerCareer) throws -> ManagerStartMatchCommand {
        let world = try store.open(for: career), fixture = try XCTUnwrap(world.nextFixture)
        let lineup = ManagerLineupRules.suggest(in: world)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[0])
        let saved = try store.confirmFixture(confirmation, for: career)
        return ManagerStartMatchCommand(id: UUID(), expectedRevision: saved.revision, expectedGameDate: saved.gameDate,
            fixtureID: fixture.id, confirmationID: confirmation.id)
    }

    private func pa(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let match = try XCTUnwrap(world.play?.activeMatch)
        return try store.advancePlateAppearance(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: match.game.fixture.id,
            expectedEventCount: match.game.events.count), for: career)
    }

    /// Reach an actual legal next-batter boundary through production commands, without editing its outcome or lineup.
    private func eligible(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        var current = world
        for _ in 0..<180 {
            let game = try XCTUnwrap(current.play?.activeMatch?.game)
            if game.canChangeBatter(teamID: career.teamID) { return current }
            current = try pa(current, store: store, career: career)
        }
        throw ManagerMatchError.plateAppearanceLimit
    }

    private func finish(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        var current = world
        for _ in 0..<20 {
            guard let match = current.play?.activeMatch else { return current }
            current = try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: current.revision,
                expectedGameDate: current.gameDate, fixtureID: match.game.fixture.id,
                expectedEventCount: match.game.events.count), for: career)
        }
        throw ManagerMatchError.plateAppearanceLimit
    }

    private func request(_ world: ManagerWorld, career: ManagerCareer, id: UUID = UUID()) throws -> ManagerChangeBatterCommand {
        let game = try XCTUnwrap(world.play?.activeMatch?.game)
        let outgoing = try XCTUnwrap(game.nextBatterID)
        let incoming = try XCTUnwrap(game.availablePinchHitters(teamID: career.teamID).first)
        return ManagerChangeBatterCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: game.fixture.id, expectedEventCount: game.events.count, expectedOrderIndex: game.nextOrder,
            outgoingBatterID: outgoing, incomingBatterID: incoming.id)
    }

    /// Model the actual pre-feature DTO; no shipping command removes a saved batting-change policy.
    private func legacyActive(_ store: ManagerWorldStore, _ career: ManagerCareer) throws -> ManagerWorld {
        let opened = try store.open(for: career)
        _ = try store.saveTrainingPlan(ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: opened.revision,
            expectedGameDate: opened.gameDate, plan: ManagerTrainingPlan(focus: .rest, overrides: [])), for: career)
        let started = try store.startMatch(ready(store, career), for: career)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(started)) as? [String: Any])
        var play = try XCTUnwrap(object["play"] as? [String: Any])
        var matches = try XCTUnwrap(play["matches"] as? [[String: Any]])
        var game = try XCTUnwrap(matches[0]["game"] as? [String: Any])
        var rules = try XCTUnwrap(game["rules"] as? [String: Any])
        rules["version"] = 4; rules.removeValue(forKey: "battingChangeVersion")
        game["rules"] = rules; game.removeValue(forKey: "battingChanges")
        var oldTactics = try XCTUnwrap(game["tactics"] as? [String: Any])
        oldTactics.removeValue(forKey: "openingPlan")
        oldTactics.removeValue(forKey: "openingSetupID")
        game["tactics"] = oldTactics
        matches[0]["game"] = game; play["matches"] = matches; object["play"] = play
        let raw = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let legacy = try JSONDecoder().decode(ManagerWorld.self, from: raw)
        try legacy.validate(for: career)
        try raw.write(to: store.url(for: career.id), options: .atomic)
        return legacy
    }

    func testLegalNextBatterChangePreservesSnapshotsProfilesAndOtherManagerThenUsesIncomingForActualPA() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = ManagerCareerStore(url: profile)
        var second = ManagerDraft(id: UUID(uuidString: "A3580000-0000-4000-8000-000000000006")!)
        second.name = "보존감독"; second.teamID = try XCTUnwrap(ManagerCareerStore.teamIDs.first { $0 != career.teamID })
        let other = try profiles.create(second), store = ManagerWorldStore(profileURL: profile)
        let otherWorld = try store.open(for: other)
        let profileBytes = try Data(contentsOf: profile), otherBytes = try Data(contentsOf: store.url(for: other.id))
        let begun = try store.startMatch(ready(store, career), for: career)
        let before = try eligible(begun, store: store, career: career), original = try XCTUnwrap(before.play?.activeMatch?.game)
        let command = try request(before, career: career), position = try XCTUnwrap(original.pinchHitPosition(teamID: career.teamID))
        let incoming = try XCTUnwrap(original.battingTeam.player(command.incomingBatterID))
        let saved = try store.changeBatter(command, for: career), game = try XCTUnwrap(saved.play?.activeMatch?.game)
        XCTAssertEqual(saved.revision, before.revision + 1)
        XCTAssertEqual(saved.players, before.players); XCTAssertEqual(saved.battingSides, before.battingSides)
        XCTAssertEqual(saved.training, before.training); XCTAssertEqual(saved.preparation, before.preparation)
        XCTAssertEqual(game.home, original.home); XCTAssertEqual(game.away, original.away)
        XCTAssertEqual(game.events, original.events); XCTAssertEqual(game.rngState, original.rngState)
        XCTAssertEqual(game.pitching, original.pitching); XCTAssertEqual(game.tactics, original.tactics)
        XCTAssertEqual(game.nextOrder, original.nextOrder); XCTAssertEqual(game.nextBatterID, incoming.id)
        XCTAssertEqual(game.battingTeam.lineup.battingOrder[command.expectedOrderIndex], incoming.id)
        XCTAssertEqual(game.battingTeam.lineup.rotation, original.battingTeam.lineup.rotation)
        if position == "DH" {
            XCTAssertEqual(game.battingTeam.lineup.defense, original.battingTeam.lineup.defense)
        } else {
            XCTAssertEqual(incoming.position, position); XCTAssertEqual(game.battingTeam.lineup.defense[position], incoming.id)
        }
        XCTAssertFalse(game.availablePinchHitters(teamID: career.teamID).contains { $0.id == command.outgoingBatterID })
        XCTAssertEqual(saved.play?.receipts.filter { $0.id == command.id }.count, 1)
        XCTAssertEqual(game.battingChanges?.changes.filter { $0.commandID == command.id }.count, 1)
        let after = try pa(saved, store: store, career: career), played = try XCTUnwrap(after.play?.activeMatch?.game)
        XCTAssertEqual(played.events.last?.batterID, incoming.id)
        XCTAssertEqual(Array(played.events.dropLast()), original.events)
        XCTAssertEqual(played.home, original.home); XCTAssertEqual(played.away, original.away)
        XCTAssertEqual(try store.load(for: other), otherWorld)
        XCTAssertEqual(try Data(contentsOf: profile), profileBytes)
        XCTAssertEqual(try Data(contentsOf: store.url(for: other.id)), otherBytes)
        XCTAssertEqual(try profiles.load(), [career, other])
    }

    func testFailedWriteExactIntentRetryRejectsStaleCASAndChangedPayloadWithoutAnotherMutation() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        var fail = false, writes = 0
        let store = ManagerWorldStore(profileURL: profile, write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic); writes += 1
        })
        let begun = try store.startMatch(ready(store, career), for: career)
        let before = try eligible(begun, store: store, career: career), command = try request(before, career: career)
        let bytes = try Data(contentsOf: store.url(for: career.id)), initialWrites = writes
        fail = true; XCTAssertThrowsError(try store.changeBatter(command, for: career))
        XCTAssertEqual(writes, initialWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        XCTAssertEqual(try store.load(for: career), before)
        let saved = try store.changeBatter(command, for: career), count = writes
        let savedBytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(try store.changeBatter(command, for: career), saved)
        let stale = ManagerChangeBatterCommand(id: UUID(), expectedRevision: before.revision,
            expectedGameDate: command.expectedGameDate, fixtureID: command.fixtureID,
            expectedEventCount: command.expectedEventCount, expectedOrderIndex: command.expectedOrderIndex,
            outgoingBatterID: command.outgoingBatterID, incomingBatterID: command.incomingBatterID)
        XCTAssertThrowsError(try store.changeBatter(stale, for: career))
        let changed = ManagerChangeBatterCommand(id: command.id, expectedRevision: command.expectedRevision,
            expectedGameDate: command.expectedGameDate, fixtureID: command.fixtureID,
            expectedEventCount: command.expectedEventCount, expectedOrderIndex: command.expectedOrderIndex,
            outgoingBatterID: command.outgoingBatterID, incomingBatterID: command.outgoingBatterID)
        XCTAssertThrowsError(try store.changeBatter(changed, for: career))
        XCTAssertEqual(writes, count); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), savedBytes)
        XCTAssertEqual(saved.play?.receipts.filter { $0.id == command.id }.count, 1)
        XCTAssertEqual(saved.play?.activeMatch?.game.battingChanges?.changes.filter { $0.commandID == command.id }.count, 1)
    }

    func testCommittedThenThrownChangeRetriesFromReceiptWithoutRepeatingTheSubstitution() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        var throwAfterWrite = false, writes = 0
        let store = ManagerWorldStore(profileURL: profile, write: { data, url in
            try data.write(to: url, options: .atomic); writes += 1
            if throwAfterWrite { throwAfterWrite = false; throw CocoaError(.fileWriteUnknown) }
        })
        let begun = try store.startMatch(ready(store, career), for: career)
        let before = try eligible(begun, store: store, career: career), command = try request(before, career: career)
        let original = try XCTUnwrap(before.play?.activeMatch?.game)
        throwAfterWrite = true; XCTAssertThrowsError(try store.changeBatter(command, for: career))
        let actual = try XCTUnwrap(store.load(for: career)), game = try XCTUnwrap(actual.play?.activeMatch?.game)
        XCTAssertEqual(actual.revision, before.revision + 1)
        XCTAssertEqual(game.events, original.events); XCTAssertEqual(game.rngState, original.rngState)
        XCTAssertEqual(game.nextBatterID, command.incomingBatterID)
        XCTAssertEqual(game.battingChanges?.changes.filter { $0.commandID == command.id }.count, 1)
        XCTAssertEqual(actual.play?.receipts.filter { $0.id == command.id }.count, 1)
        let raw = try Data(contentsOf: store.url(for: career.id)), count = writes
        XCTAssertEqual(try store.changeBatter(command, for: career), actual)
        XCTAssertEqual(writes, count); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), raw)
    }

    func testLegacyRulesFourActiveAndItsCompletedBatchRemainUnchangedUntilNextNewGame() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile), old = try legacyActive(store, career)
        let original = try XCTUnwrap(old.play?.activeMatch?.game), raw = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(old.version, 4); XCTAssertNotNil(old.training); XCTAssertNotNil(old.battingSides)
        XCTAssertEqual(original.rules.version, 4); XCTAssertNotNil(original.tactics); XCTAssertNil(original.battingChanges)
        XCTAssertEqual(try store.load(for: career), old); XCTAssertEqual(try store.open(for: career), old)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), raw)
        let done = try finish(old, store: store, career: career), matches = try XCTUnwrap(done.play?.matches)
        XCTAssertEqual(matches.count, 5)
        XCTAssertTrue(matches.allSatisfy { $0.game.rules.version == 4 && $0.game.rules.battingChangeVersion == nil && $0.game.battingChanges == nil })
        XCTAssertEqual(matches.first?.game.home, original.home); XCTAssertEqual(matches.first?.game.away, original.away)
        let moved = try store.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: done.revision,
            expectedGameDate: done.gameDate, kind: .nextGameDate), for: career)
        let next = try store.startMatch(ready(store, career), for: career), game = try XCTUnwrap(next.play?.activeMatch?.game)
        XCTAssertEqual(next.version, 4); XCTAssertEqual(next.battingSides, old.battingSides)
        XCTAssertEqual(next.gameDate, moved.gameDate); XCTAssertNotNil(next.training)
        XCTAssertEqual(game.rules.version, 6); XCTAssertEqual(game.rules.battingChangeVersion, 1)
        XCTAssertNotNil(game.battingChanges); XCTAssertNotNil(game.tactics)
        XCTAssertEqual(Array(try XCTUnwrap(next.play?.matches).prefix(5)), matches)
        XCTAssertEqual(next.training?.receipts, old.training?.receipts)
        XCTAssertEqual(try ManagerSeasonRecords.snapshot(in: next).completedMatchCount, 5)
    }

    func testBackupImportUndoAndContinuedPAKeepBattingHistoryAndCompletedPrefix() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile)
        let first = try store.startMatch(ready(store, career), for: career)
        let done = try finish(first, store: store, career: career), completed = try XCTUnwrap(done.play?.matches)
        _ = try store.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: done.revision,
            expectedGameDate: done.gameDate, kind: .nextGameDate), for: career)
        let begun = try store.startMatch(ready(store, career), for: career)
        let before = try eligible(begun, store: store, career: career), command = try request(before, career: career)
        let saved = try store.changeBatter(command, for: career), savedGame = try XCTUnwrap(saved.play?.activeMatch?.game)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        var forged = saved; forged.revision += 1
        let index = try XCTUnwrap(forged.play?.matches.firstIndex { $0.game.fixture.id == command.fixtureID })
        forged.play?.matches[index].game.battingChanges?.changes.removeAll()
        XCTAssertThrowsError(try store.commit(forged, for: career, expectedRevision: saved.revision))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let service = ManagerBackupStore(profileURL: profile), archive = try service.exportData()
        let advanced = try pa(saved, store: store, career: career), advancedGame = try XCTUnwrap(advanced.play?.activeMatch?.game)
        XCTAssertEqual(advancedGame.events.last?.batterID, command.incomingBatterID)
        let restored = try service.commit(service.prepareImport(archive))
        let restoredStore = ManagerWorldStore(profileURL: restored.activeProfileURL)
        XCTAssertEqual(try restoredStore.load(for: career), saved)
        let resumed = try pa(saved, store: restoredStore, career: career), resumedGame = try XCTUnwrap(resumed.play?.activeMatch?.game)
        XCTAssertEqual(resumedGame, advancedGame)
        XCTAssertEqual(resumedGame.battingChanges, savedGame.battingChanges)
        XCTAssertEqual(Array(try XCTUnwrap(resumed.play?.matches).prefix(5)), completed)
        let undone = try service.commit(service.prepareUndo())
        let undoneWorld = try XCTUnwrap(ManagerWorldStore(profileURL: undone.activeProfileURL).load(for: career))
        XCTAssertEqual(undoneWorld, advanced)
        XCTAssertEqual(Array(try XCTUnwrap(undoneWorld.play?.matches).prefix(5)), completed)
        XCTAssertEqual(undoneWorld.battingSides, saved.battingSides)
    }

    func testFieldSubstitutionAtomicFailureOneReceiptAndColdReopen() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        var failWrite = false
        let store = ManagerWorldStore(profileURL: profile, write: { data, url in
            if failWrite { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        var world = try store.startMatch(ready(store, career), for: career)
        var picked: ManagerFieldSubstitutionTarget?
        for _ in 0..<35 {
            let game = try XCTUnwrap(world.play?.activeMatch?.game)
            picked = FieldPosition.allCases.map { ManagerFieldSubstitutionTarget.defense($0) }.first {
                !game.availableFieldSubstitutes($0, teamID: career.teamID).isEmpty
            }
            if picked != nil { break }
            world = try pa(world, store: store, career: career)
        }
        let target = try XCTUnwrap(picked), before = try XCTUnwrap(world.play?.activeMatch?.game)
        let slot = try XCTUnwrap(before.fieldSubstitutionSlot(target, teamID: career.teamID))
        let player = try XCTUnwrap(before.availableFieldSubstitutes(target, teamID: career.teamID).first)
        let command = ManagerChangeBatterCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: before.fixture.id, expectedEventCount: before.events.count, expectedOrderIndex: slot.orderIndex,
            outgoingBatterID: slot.player.id, incomingBatterID: player.id, target: target)
        let location = store.url(for: career.id), raw = try Data(contentsOf: location)
        failWrite = true; XCTAssertThrowsError(try store.changeBatter(command, for: career))
        XCTAssertEqual(try Data(contentsOf: location), raw)
        failWrite = false; let saved = try store.changeBatter(command, for: career)
        let reopened = try XCTUnwrap(ManagerWorldStore(profileURL: profile).load(for: career))
        XCTAssertEqual(reopened, saved); XCTAssertEqual(saved.revision, world.revision + 1)
        XCTAssertEqual(saved.play?.activeMatch?.game.events, before.events)
        XCTAssertEqual(saved.play?.activeMatch?.game.rngState, before.rngState)
        XCTAssertEqual(saved.play?.receipts.filter { $0.id == command.id }.count, 1)
        XCTAssertEqual(try store.changeBatter(command, for: career), saved)
        var conflict = command; conflict.target = .runner(base: 1)
        XCTAssertThrowsError(try store.changeBatter(conflict, for: career))
    }

}
