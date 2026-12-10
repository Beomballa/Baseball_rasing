import XCTest
@testable import BM

@MainActor final class ManagerTacticsStoreTests: XCTestCase {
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

    private func fixture() throws -> (URL, URL, ManagerCareer) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manager-tactics-store-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let profile = folder.appendingPathComponent("profiles.json")
        var draft = ManagerDraft(); draft.name = "방향감독"; draft.teamID = "pro-stars"
        return (folder, profile, try ManagerCareerStore(url: profile).create(draft))
    }
    private func ready(_ store: ManagerWorldStore, _ career: ManagerCareer) throws -> (ManagerWorld, ManagerStartMatchCommand) {
        let world = try store.open(for: career), fixture = try XCTUnwrap(world.nextFixture)
        let lineup = ManagerLineupRules.suggest(in: world)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[0])
        let prepared = try store.confirmFixture(confirmation, for: career)
        return (prepared, ManagerStartMatchCommand(id: UUID(), expectedRevision: prepared.revision,
            expectedGameDate: prepared.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id))
    }
    private func advance(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let match = try XCTUnwrap(world.play?.activeMatch)
        return try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: match.game.fixture.id,
            expectedEventCount: match.game.events.count), for: career)
    }
    private func finish(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        var value = world
        for _ in 0..<20 {
            guard value.play?.activeMatch != nil else { return value }
            value = try advance(value, store: store, career: career)
        }
        throw ManagerMatchError.plateAppearanceLimit
    }
    /// Emulate the actual pre-feature DTO. No command in the shipping app removes a saved direction.
    private func legacyActive(_ store: ManagerWorldStore, _ career: ManagerCareer) throws -> ManagerWorld {
        let (_, request) = try ready(store, career), started = try store.startMatch(request, for: career)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(started)) as? [String: Any])
        object["version"] = 1; object.removeValue(forKey: "battingSides")
        var play = try XCTUnwrap(object["play"] as? [String: Any])
        var matches = try XCTUnwrap(play["matches"] as? [[String: Any]])
        var game = try XCTUnwrap(matches[0]["game"] as? [String: Any])
        var rules = try XCTUnwrap(game["rules"] as? [String: Any])
        rules["version"] = 3; rules.removeValue(forKey: "battingChangeVersion"); game.removeValue(forKey: "battingChanges"); rules.removeValue(forKey: "tacticsVersion"); game["rules"] = rules
        game.removeValue(forKey: "tactics")
        for key in ["home", "away"] {
            var team = try XCTUnwrap(game[key] as? [String: Any]); team.removeValue(forKey: "battingSides"); game[key] = team
        }
        matches[0]["game"] = game; play["matches"] = matches; object["play"] = play
        let raw = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let legacy = try JSONDecoder().decode(ManagerWorld.self, from: raw)
        try legacy.validate(for: career)
        try raw.write(to: store.url(for: career.id), options: .atomic)
        return legacy
    }

    private func request(_ world: ManagerWorld, batting: ManagerBattingTactic = .contact,
                         pitching: ManagerPitchingTactic = .attack, id: UUID = UUID()) throws -> ManagerSetTacticsCommand {
        let match = try XCTUnwrap(world.play?.activeMatch)
        return ManagerSetTacticsCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: match.game.fixture.id, expectedEventCount: match.game.events.count, batting: batting, pitching: pitching)
    }
    private func pa(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let match = try XCTUnwrap(world.play?.activeMatch)
        return try store.advancePlateAppearance(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: match.game.fixture.id, expectedEventCount: match.game.events.count), for: career)
    }

    func testCustomFieldingPresetRejectsInvalidCoordinatesAndColdReopens() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile), original = try store.open(for: career)
        var invalid = ManagerTacticsPlan.balanced
        invalid.fieldingPlacements = [.init(position: .shortstop, point: FieldPoint(x: 12, y: 35))]
        XCTAssertThrowsError(try store.saveTacticsSetup(ManagerSaveTacticsSetup(id: UUID(), expectedRevision: original.revision,
            expectedGameDate: original.gameDate, fixtureID: nil, plan: invalid, action: .savePreset(.one)), for: career))
        XCTAssertEqual(try store.load(for: career), original)

        var plan = ManagerTacticsPlan.balanced
        plan.setFieldingPoint(FieldPoint(x: -12, y: 35), for: .shortstop)
        plan.setFieldingPoint(FieldPoint(x: 3, y: 80), for: .center)
        let saved = try store.saveTacticsSetup(ManagerSaveTacticsSetup(id: UUID(), expectedRevision: original.revision,
            expectedGameDate: original.gameDate, fixtureID: nil, plan: plan, action: .savePreset(.one)), for: career)
        let designated = try store.saveTacticsSetup(ManagerSaveTacticsSetup(id: UUID(), expectedRevision: saved.revision,
            expectedGameDate: saved.gameDate, fixtureID: nil, plan: nil, action: .defaultPreset(.one)), for: career)
        let cold = ManagerWorldStore(profileURL: profile)
        XCTAssertEqual(try cold.load(for: career), designated)
        XCTAssertEqual(designated.preparation?.teamTacticsPlan, plan)
        let (_, start) = try ready(cold, career), started = try cold.startMatch(start, for: career)
        let match = try XCTUnwrap(started.play?.activeMatch)
        XCTAssertEqual(match.game.tactics?.openingPlan, plan)
        let advanced = try pa(started, store: cold, career: career)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profile).load(for: career), advanced)
        let recorded = try XCTUnwrap(advanced.play?.activeMatch?.game.events.first)
        XCTAssertEqual(recorded.tactics?.fieldingPlacements, plan.fieldingPlacements)
    }

    func testOnlyNextPASavedProfilesChangeAndSameBoundaryEditsDoNotConsumeRNGOrRewriteEvents() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile), (_, start) = try ready(store, career)
        let begun = try store.startMatch(start, for: career), before = try pa(begun, store: store, career: career)
        let original = try XCTUnwrap(before.play?.activeMatch?.game)
        XCTAssertEqual(original.events.last?.tactics?.batting, .balanced)
        let one = try store.setTactics(request(before), for: career)
        let two = try store.setTactics(request(one, batting: .power, pitching: .lure), for: career)
        let game = try XCTUnwrap(two.play?.activeMatch?.game)
        XCTAssertEqual(game.events, original.events); XCTAssertEqual(game.rngState, original.rngState)
        XCTAssertEqual(game.home, original.home); XCTAssertEqual(game.away, original.away)
        XCTAssertEqual(two.players, before.players); XCTAssertEqual(two.battingSides, before.battingSides)
        XCTAssertEqual(game.tactics?.changes.map(\.eventCount), [original.events.count, original.events.count])
        let profiles = game.activeTactics
        let after = try pa(two, store: store, career: career), played = try XCTUnwrap(after.play?.activeMatch?.game)
        XCTAssertEqual(played.events.last?.tactics, profiles)
        XCTAssertEqual(Array(played.events.dropLast()), original.events)
        XCTAssertEqual(after.revision, two.revision + 1)
        XCTAssertEqual(try store.load(for: career), after)
    }

    func testWriteFailureExactIntentRetryAndFreshSamePlanNoWriteAfterCAS() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        var fail = false, writes = 0
        let store = ManagerWorldStore(profileURL: profile, write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let (_, start) = try ready(store, career), before = try store.startMatch(start, for: career)
        let command = try request(before), bytes = try Data(contentsOf: store.url(for: career.id)), initialWrites = writes
        fail = true; XCTAssertThrowsError(try store.setTactics(command, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes); XCTAssertEqual(writes, initialWrites)
        let saved = try store.setTactics(command, for: career), savedBytes = try Data(contentsOf: store.url(for: career.id))
        let afterWrites = writes
        XCTAssertEqual(saved.play?.activeMatch?.game.tactics?.changes.count, 1)
        XCTAssertEqual(try store.setTactics(command, for: career), saved)
        XCTAssertEqual(try store.setTactics(request(saved), for: career), saved)
        let staleSame = ManagerSetTacticsCommand(id: UUID(), expectedRevision: before.revision,
            expectedGameDate: saved.gameDate, fixtureID: command.fixtureID, expectedEventCount: command.expectedEventCount,
            batting: .contact, pitching: .attack)
        XCTAssertThrowsError(try store.setTactics(staleSame, for: career))
        let changed = ManagerSetTacticsCommand(id: command.id, expectedRevision: command.expectedRevision,
            expectedGameDate: command.expectedGameDate, fixtureID: command.fixtureID, expectedEventCount: command.expectedEventCount,
            batting: .power, pitching: .attack)
        XCTAssertThrowsError(try store.setTactics(changed, for: career))
        XCTAssertEqual(writes, afterWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), savedBytes)
    }

    func testThreePresetsKeepTheirPlansAndSelectedDefaultIsSnapshottedAtStart() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile)
        var world = try store.open(for: career)
        let originalDate = world.gameDate, originalPlay = world.play
        func setup(_ plan: ManagerTacticsPlan?, action: ManagerTacticsSetupAction? = nil, fixture: UUID? = nil) -> ManagerSaveTacticsSetup {
            ManagerSaveTacticsSetup(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate,
                fixtureID: fixture, plan: plan, action: action)
        }
        let custom = ManagerTacticsPlan(batting: .contact, pitching: .balanced)
        let first = ManagerTacticsPlan(batting: .power, pitching: .attack, defense: .left)
        let second = ManagerTacticsPlan(batting: .balanced, pitching: .lure, defense: .deep)
        let third = ManagerTacticsPlan(batting: .contact, pitching: .attack, defense: .right)
        world = try store.saveTacticsSetup(setup(custom), for: career)
        XCTAssertThrowsError(try store.saveTacticsSetup(setup(nil, action: .defaultPreset(.two)), for: career))
        for (slot, plan) in zip(ManagerTacticsPresetSlot.allCases, [first, second, third]) {
            world = try store.saveTacticsSetup(setup(plan, action: .savePreset(slot)), for: career)
        }
        XCTAssertEqual(world.preparation?.teamTacticsPlan, custom)
        let useSecond = setup(nil, action: .defaultPreset(.two))
        world = try store.saveTacticsSetup(useSecond, for: career)
        XCTAssertEqual(try store.saveTacticsSetup(useSecond, for: career), world)
        XCTAssertEqual(world.preparation?.teamTacticsPlan, second)
        XCTAssertEqual(world.preparation?.preset(.one)?.plan, first)
        XCTAssertEqual(world.preparation?.preset(.three)?.plan, third)
        XCTAssertEqual(world.gameDate, originalDate); XCTAssertEqual(world.play, originalPlay)
        let upcoming = try XCTUnwrap(world.nextFixture)
        let oneGame = setup(third, fixture: upcoming.id)
        world = try store.saveTacticsSetup(oneGame, for: career)
        XCTAssertEqual(world.preparation?.effectiveTactics(upcoming.id)?.plan, third)
        world = try store.saveTacticsSetup(setup(nil, fixture: upcoming.id), for: career)
        XCTAssertEqual(world.preparation?.effectiveTactics(upcoming.id)?.plan, second)
        let (_, preparedStart) = try ready(store, career)
        world = try store.startMatch(preparedStart, for: career)
        let initial = try XCTUnwrap(world.play?.activeMatch?.game)
        XCTAssertEqual(initial.tactics?.openingPlan, second)
        world = try store.saveTacticsSetup(setup(first, action: .savePreset(.two)), for: career)
        XCTAssertEqual(world.preparation?.teamTacticsPlan, first)
        XCTAssertEqual(world.preparation?.effectiveTactics(upcoming.id, asOf: preparedStart.expectedRevision)?.plan, second)
        XCTAssertEqual(world.play?.activeMatch?.game, initial)
        world = try store.saveTacticsSetup(setup(nil, action: .useCustom), for: career)
        XCTAssertNil(world.preparation?.defaultPreset())
        XCTAssertEqual(world.preparation?.teamTacticsPlan, custom)
        XCTAssertEqual(world.play?.activeMatch?.game, initial)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profile).load(for: career), world)
    }

    func testFixtureOnlyManualPlacementAndOnePAOrderDoNotLeakToFollowingGame() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile)
        var world = try store.open(for: career)
        let first = try XCTUnwrap(world.nextFixture)
        func setup(_ plan: ManagerTacticsPlan?, fixtureID: UUID? = nil,
                   action: ManagerTacticsSetupAction? = nil) -> ManagerSaveTacticsSetup {
            ManagerSaveTacticsSetup(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate,
                fixtureID: fixtureID, plan: plan, action: action)
        }
        let center = FieldPosition.center
        var team = ManagerTacticsPlan(batting: .balanced, pitching: .lure, defense: .deep)
        team.setFieldingPoint(FieldPoint(x: 3, y: 83), for: center)
        let preset = setup(team, action: .savePreset(.two))
        world = try store.saveTacticsSetup(preset, for: career)
        world = try store.saveTacticsSetup(setup(nil, action: .defaultPreset(.two)), for: career)

        var override = ManagerTacticsPlan(batting: .power, pitching: .attack, defense: .right)
        override.setFieldingPoint(FieldPoint(x: -5, y: 76), for: center)
        let fixtureSetup = setup(override, fixtureID: first.id)
        world = try store.saveTacticsSetup(fixtureSetup, for: career)
        let cold = ManagerWorldStore(profileURL: profile)
        XCTAssertEqual(try cold.load(for: career), world)
        XCTAssertEqual(world.preparation?.teamTacticsPlan, team)
        XCTAssertEqual(world.preparation?.effectiveTactics(first.id)?.plan, override)

        let (_, start) = try ready(cold, career)
        let started = try cold.startMatch(start, for: career)
        let opening = try XCTUnwrap(started.play?.activeMatch?.game)
        XCTAssertEqual(opening.tactics?.openingPlan, override)
        XCTAssertEqual(opening.tactics?.openingSetupID, fixtureSetup.id)
        XCTAssertEqual(opening.defendingTeam.teamID, career.teamID)
        let player = try XCTUnwrap(opening.defendingTeam.lineup.defense[center.rawValue])
        let order = ManagerFielderPositionOrder(playerID: player, position: center, alignment: .standard,
                                                location: FieldPoint(x: 5, y: 88))
        var command = try request(started, batting: override.batting, pitching: override.pitching)
        command.fielderOrder = order
        command.battingChangesCount = opening.battingChanges?.changes.count ?? 0
        let ordered = try cold.setTactics(command, for: career)
        let queued = try XCTUnwrap(ordered.play?.activeMatch?.game)
        XCTAssertEqual(queued.events, opening.events)
        XCTAssertEqual(queued.rngState, opening.rngState)
        XCTAssertEqual(queued.queuedFielderOrder, order)
        let advanced = try pa(ordered, store: cold, career: career)
        let played = try XCTUnwrap(advanced.play?.activeMatch?.game)
        let event = try XCTUnwrap(played.events.last)
        XCTAssertEqual(event.tactics?.fielderOrder, order)
        let index = try XCTUnwrap(order.index)
        XCTAssertEqual(event.tactics?.fieldingPositions[index], order.location)
        XCTAssertNil(played.queuedFielderOrder)
        XCTAssertEqual(played.currentTactics(for: career.teamID), override)

        let completed = try finish(advanced, store: cold, career: career)
        let history = try XCTUnwrap(completed.play?.matches)
        let moved = try cold.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: completed.revision,
            expectedGameDate: completed.gameDate, kind: .nextGameDate), for: career)
        let next = try XCTUnwrap(moved.nextFixture)
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertEqual(moved.preparation?.effectiveTactics(next.id)?.plan, team)
        let (_, nextStart) = try ready(cold, career)
        let nextWorld = try cold.startMatch(nextStart, for: career)
        let nextGame = try XCTUnwrap(nextWorld.play?.activeMatch?.game)
        XCTAssertEqual(nextGame.tactics?.openingPlan, team)
        XCTAssertEqual(nextGame.tactics?.openingSetupID, preset.id)
        XCTAssertNil(nextGame.queuedFielderOrder)
        XCTAssertEqual(Array(try XCTUnwrap(nextWorld.play?.matches).prefix(history.count)), history)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profile).load(for: career), nextWorld)
    }

    func testLegacyActiveAndItsAutomaticBatchStayUntouchedUntilNextNewMatch() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile), old = try legacyActive(store, career)
        let raw = try Data(contentsOf: store.url(for: career.id))
        XCTAssertThrowsError(try store.setTactics(request(old), for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), raw)
        let done = try finish(old, store: store, career: career), matches = try XCTUnwrap(done.play?.matches)
        XCTAssertEqual(matches.count, 5)
        XCTAssertTrue(matches.allSatisfy { $0.game.rules.version == 3 && $0.game.tactics == nil })
        let moved = try store.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: done.revision,
            expectedGameDate: done.gameDate, kind: .nextGameDate), for: career)
        let (_, start) = try ready(store, career), next = try store.startMatch(start, for: career)
        XCTAssertEqual(next.gameDate, moved.gameDate)
        XCTAssertEqual(next.play?.activeMatch?.game.rules.version, 6)
        XCTAssertNotNil(next.play?.activeMatch?.game.tactics)
        XCTAssertEqual(Array(try XCTUnwrap(next.play?.matches).prefix(5)), matches)
    }

    func testHistoryPrefixAndBackupRestoreUndoKeepTheSamePlanAndPAState() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile), (_, start) = try ready(store, career)
        let begun = try store.startMatch(start, for: career)
        let saved = try store.setTactics(request(begun), for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id)), match = try XCTUnwrap(saved.play?.activeMatch)
        var forged = saved; forged.revision += 1
        let index = try XCTUnwrap(forged.play?.matches.firstIndex { $0.game.fixture.id == match.game.fixture.id })
        let entry = try XCTUnwrap(match.game.tactics?.changes.first)
        forged.play?.matches[index].game.tactics?.changes[0] = ManagerTacticsChange(eventCount: entry.eventCount,
            commandID: entry.commandID, batting: .power, pitching: entry.pitching)
        XCTAssertThrowsError(try store.commit(forged, for: career, expectedRevision: saved.revision))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let service = ManagerBackupStore(profileURL: profile), archive = try service.exportData()
        let advanced = try pa(saved, store: store, career: career)
        let restored = try service.commit(service.prepareImport(archive))
        XCTAssertEqual(try ManagerWorldStore(profileURL: restored.activeProfileURL).load(for: career), saved)
        let undone = try service.commit(service.prepareUndo())
        XCTAssertEqual(try ManagerWorldStore(profileURL: undone.activeProfileURL).load(for: career), advanced)
    }
    func testCommittedThenThrownTacticsSaveRetriesFromItsReceiptWithoutAnotherWrite() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        var throwAfterWrite = false, writes = 0
        let store = ManagerWorldStore(profileURL: profile, write: { data, url in
            try data.write(to: url, options: .atomic); writes += 1
            if throwAfterWrite { throwAfterWrite = false; throw CocoaError(.fileWriteUnknown) }
        })
        let (_, start) = try ready(store, career), before = try store.startMatch(start, for: career)
        let command = try request(before), original = try XCTUnwrap(before.play?.activeMatch?.game)
        throwAfterWrite = true; XCTAssertThrowsError(try store.setTactics(command, for: career))
        let actual = try XCTUnwrap(store.load(for: career)), committed = try XCTUnwrap(actual.play?.activeMatch?.game)
        XCTAssertEqual(actual.revision, before.revision + 1)
        XCTAssertEqual(committed.events, original.events); XCTAssertEqual(committed.rngState, original.rngState)
        XCTAssertEqual(actual.play?.receipts.filter { $0.id == command.id }.count, 1)
        XCTAssertEqual(committed.tactics?.changes.filter { $0.commandID == command.id }.count, 1)
        let raw = try Data(contentsOf: store.url(for: career.id)), count = writes
        XCTAssertEqual(try store.setTactics(command, for: career), actual)
        XCTAssertEqual(writes, count); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), raw)
    }

}
