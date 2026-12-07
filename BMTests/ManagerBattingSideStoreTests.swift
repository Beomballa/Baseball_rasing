import XCTest
@testable import BM

@MainActor final class ManagerBattingSideStoreTests: XCTestCase {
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
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manager-side-store-" + UUID().uuidString)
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

    func testExplicitStartAdoptsOnceWithAtomicSnapshotAndExactRetryAfterWriteFailure() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        var fail = false, writes = 0
        let store = ManagerWorldStore(profileURL: profile, write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let (prepared, request) = try ready(store, career), original = try Data(contentsOf: store.url(for: career.id))
        XCTAssertNil(prepared.battingSides); let count = writes
        XCTAssertEqual(try store.open(for: career), prepared); XCTAssertEqual(writes, count)
        fail = true; XCTAssertThrowsError(try store.startMatch(request, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), original)
        XCTAssertEqual(try store.load(for: career), prepared)
        let started = try store.startMatch(request, for: career)
        let sides = try XCTUnwrap(started.battingSides), active = try XCTUnwrap(started.play?.activeMatch)
        XCTAssertEqual(started.version, 4); XCTAssertEqual(sides.values.count, 260)
        XCTAssertEqual(sides.startCommandID, request.id); XCTAssertEqual(sides.adoptedRevision, started.revision)
        XCTAssertEqual(started.players, prepared.players); XCTAssertEqual(started.training, prepared.training)
        XCTAssertEqual(active.game.home.battingSides, sides.subset(for: active.game.home.players))
        XCTAssertEqual(active.game.away.battingSides, sides.subset(for: active.game.away.players))
        XCTAssertEqual(active.game.events.count, 0); XCTAssertEqual(active.game.rngState, active.game.seed)
        let saved = try Data(contentsOf: store.url(for: career.id)), afterWrites = writes
        XCTAssertEqual(try store.startMatch(request, for: career), started)
        XCTAssertEqual(try store.load(for: career), started)
        XCTAssertEqual(writes, afterWrites); XCTAssertEqual(saved, try Data(contentsOf: store.url(for: career.id)))
    }

    func testLegacyActiveAndItsFiveCompletedGamesKeepNilThenNextExplicitStartAdopts() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile), old = try legacyActive(store, career)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(try store.open(for: career), old); XCTAssertNil(try store.load(for: career)?.battingSides)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let done = try finish(old, store: store, career: career), previous = try XCTUnwrap(done.play?.matches)
        XCTAssertEqual(previous.count, 5); XCTAssertNil(done.battingSides)
        XCTAssertTrue(previous.allSatisfy { $0.game.home.battingSides == nil && $0.game.away.battingSides == nil })
        let moved = try store.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: done.revision,
            expectedGameDate: done.gameDate, kind: .nextGameDate), for: career)
        let (_, request) = try ready(store, career), started = try store.startMatch(request, for: career)
        XCTAssertEqual(started.gameDate, moved.gameDate)
        XCTAssertEqual(Array(try XCTUnwrap(started.play?.matches).prefix(5)), previous)
        XCTAssertNotNil(started.battingSides); XCTAssertEqual(started.players, old.players)
        let table = try ManagerSeasonRecords.snapshot(in: started)
        XCTAssertEqual(table.completedMatchCount, 5)
        XCTAssertTrue(ManagerBattingSideTransition.permits(from: old, to: started, singleCommand: false))
        XCTAssertFalse(ManagerBattingSideTransition.permits(from: old, to: started, singleCommand: true))
        let proof = XCTAttachment(data: try JSONEncoder().encode(started), uniformTypeIdentifier: "public.json")
        proof.name = "legacy-nil-prefix-and-new-side-snapshots"; proof.lifetime = .keepAlways; add(proof)
    }

    func testDirectionCannotBeClearedChangedOrAdoptedWithoutNewStartProof() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile), (prepared, request) = try ready(store, career)
        var forged = prepared; forged.revision += 1; forged.version = 4
        forged.battingSides = ManagerBattingSides.make(seed: prepared.seed, players: prepared.players,
            adoptedRevision: forged.revision, startCommandID: UUID())
        XCTAssertThrowsError(try store.commit(forged, for: career, expectedRevision: prepared.revision))
        let started = try store.startMatch(request, for: career), raw = try Data(contentsOf: store.url(for: career.id))
        var cleared = started; cleared.revision += 1; cleared.version = 1; cleared.battingSides = nil
        XCTAssertThrowsError(try store.commit(cleared, for: career, expectedRevision: started.revision))
        var changed = started; changed.revision += 1
        let sides = try XCTUnwrap(started.battingSides), first = try XCTUnwrap(sides.values.keys.sorted().first)
        var values = sides.values; values[first] = values[first] == .left ? .right : .left
        changed.battingSides = ManagerBattingSides(version: 1, adoptedRevision: sides.adoptedRevision,
            startCommandID: sides.startCommandID, values: values)
        XCTAssertThrowsError(try store.commit(changed, for: career, expectedRevision: started.revision))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), raw)
    }

    func testV4TrainingAIAndBackupRestoreUndoRetainDirectionsAndOriginalSnapshots() throws {
        let (folder, profile, career) = try fixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = ManagerWorldStore(profileURL: profile), (_, request) = try ready(store, career)
        let started = try store.startMatch(request, for: career), done = try finish(started, store: store, career: career)
        let plan = ManagerTrainingPlan(focus: .rest, overrides: [])
        let trained = try store.saveTrainingPlan(ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: done.revision,
            expectedGameDate: done.gameDate, plan: plan), for: career)
        let ai = try store.saveTrainingPlan(ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: trained.revision,
            expectedGameDate: trained.gameDate, plan: plan, clubAI: .v1), for: career)
        let advanced = try store.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: ai.revision,
            expectedGameDate: ai.gameDate, kind: .nextGameDate), for: career)
        XCTAssertEqual(advanced.version, 4); XCTAssertEqual(advanced.training?.version, 2)
        XCTAssertEqual(advanced.battingSides, started.battingSides); XCTAssertEqual(advanced.play?.matches, done.play?.matches)
        XCTAssertEqual(advanced.training?.days.count, 6)
        let service = ManagerBackupStore(profileURL: profile), archive = try service.exportData()
        let (newReady, newRequest) = try ready(store, career), next = try store.startMatch(newRequest, for: career)
        XCTAssertEqual(newReady.version, 4); XCTAssertEqual(next.battingSides, started.battingSides)
        _ = try service.commit(service.prepareImport(archive))
        let restoredStore = ManagerWorldStore(profileURL: try ManagerBackupStore.activeProfileURL(for: profile))
        XCTAssertEqual(try restoredStore.load(for: career), advanced)
        _ = try service.commit(service.prepareUndo())
        let undone = try ManagerWorldStore(profileURL: ManagerBackupStore.activeProfileURL(for: profile)).load(for: career)
        XCTAssertEqual(undone, next)
    }
}
