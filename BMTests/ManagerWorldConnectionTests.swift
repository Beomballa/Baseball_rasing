import XCTest
@testable import BM

@MainActor final class ManagerWorldConnectionTests: XCTestCase {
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

    private func folder() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("manager-connection-unit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
    private func career() -> ManagerCareer {
        ManagerCareer(id: UUID(), name: "연결확인", teamID: "pro-stars", leagueID: "domestic-first",
                      startDate: "2026-04-01", gameDate: "2026-04-01")
    }
    private func writeLegacy(_ world: ManagerWorld, store: ManagerWorldStore) throws -> Data {
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(world); try data.write(to: store.url(for: world.managerID), options: .atomic)
        return data
    }
    private func phase(_ store: ManagerWorldStore, career: ManagerCareer) throws -> String? {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: store.connectionURL(for: career.id))) as? [String: Any]
        return object?["phase"] as? String
    }

    func testLegacyWorldLoadsWithoutWritesThenConnectsWithoutRewritingPayload() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), file = folder.appendingPathComponent("profiles.json")
        let profileBytes = Data("preserved profile".utf8); try profileBytes.write(to: file)
        var writes = 0
        let store = ManagerWorldStore(profileURL: file, write: { _, _ in writes += 1 })
        let world = try ManagerWorldGeneration.make(for: career), bytes = try writeLegacy(world, store: store)
        XCTAssertEqual(try store.load(for: career), world)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.connectionDirectory.path))
        XCTAssertEqual(try store.open(for: career), world)
        XCTAssertEqual(try phase(store, career: career), "connected")
        let receipt = try Data(contentsOf: store.connectionURL(for: career.id))
        XCTAssertEqual(try store.open(for: career), world); XCTAssertEqual(writes, 0)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        XCTAssertEqual(try Data(contentsOf: store.connectionURL(for: career.id)), receipt)
        XCTAssertEqual(try Data(contentsOf: file), profileBytes)
    }

    func testConnectedOpeningWorldLossIsNotReinitialized() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        _ = try store.open(for: career)
        let receipt = try Data(contentsOf: store.connectionURL(for: career.id))
        try FileManager.default.removeItem(at: store.url(for: career.id))
        XCTAssertThrowsError(try store.load(for: career))
        XCTAssertThrowsError(try store.open(for: career))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: career.id).path))
        XCTAssertEqual(try Data(contentsOf: store.connectionURL(for: career.id)), receipt)
    }

    func testInterruptedInitializationRetriesSameWorldAndCompletesReceipt() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var fail = true
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, file in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: file, options: .atomic)
        })
        XCTAssertThrowsError(try store.open(for: career))
        XCTAssertEqual(try phase(store, career: career), "initializing")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: career.id).path))
        let world = try store.open(for: career)
        XCTAssertEqual(world, try ManagerWorldGeneration.make(for: career))
        XCTAssertEqual(try phase(store, career: career), "connected")
    }

    func testConnectionFailureBlocksExplicitLineupMutation() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var writes = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"),
            write: { _, _ in writes += 1 }, connectionWrite: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        let world = try ManagerWorldGeneration.make(for: career), bytes = try writeLegacy(world, store: store)
        XCTAssertThrowsError(try store.open(for: career))
        let command = ManagerSaveLineupCommand(id: UUID(), expectedRevision: 0, expectedGameDate: world.gameDate,
                                              lineup: ManagerLineupRules.suggest(in: world))
        XCTAssertThrowsError(try store.saveDefaults(command, for: career))
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        XCTAssertNil(try store.load(for: career)?.preparation)
    }

    func testConnectionCompletionFailureKeepsWorldForNoRewriteRetry() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var receiptWrites = 0, worldWrites = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"),
            write: { data, file in worldWrites += 1; try data.write(to: file, options: .atomic) },
            connectionWrite: { data, file in
                receiptWrites += 1
                if receiptWrites == 2 { throw CocoaError(.fileWriteOutOfSpace) }
                try data.write(to: file, options: .atomic)
            })
        XCTAssertThrowsError(try store.open(for: career))
        let bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(try phase(store, career: career), "initializing")
        _ = try store.open(for: career)
        XCTAssertEqual(worldWrites, 1); XCTAssertEqual(try phase(store, career: career), "connected")
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testCorruptOrWrongOwnerConnectionPreservesWorld() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        _ = try store.open(for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        var wrong = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.connectionURL(for: career.id))) as? [String: Any])
        wrong["managerID"] = UUID().uuidString
        for bad in [Data("corrupt connection".utf8), try JSONSerialization.data(withJSONObject: wrong)] {
            try bad.write(to: store.connectionURL(for: career.id), options: .atomic)
            XCTAssertThrowsError(try store.load(for: career)); XCTAssertThrowsError(try store.open(for: career))
            XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
            XCTAssertEqual(try Data(contentsOf: store.connectionURL(for: career.id)), bad)
        }
    }

    func testPreparedWorldWithMissingConnectionIsRejected() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let world = try store.open(for: career)
        _ = try store.saveDefaults(ManagerSaveLineupCommand(id: UUID(), expectedRevision: 0, expectedGameDate: world.gameDate,
            lineup: ManagerLineupRules.suggest(in: world)), for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        try FileManager.default.removeItem(at: store.connectionURL(for: career.id))
        XCTAssertThrowsError(try store.load(for: career)); XCTAssertThrowsError(try store.open(for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    #if DEBUG
    private func startGameForCache(_ store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let world = try store.open(for: career), fixture = try XCTUnwrap(world.nextFixture)
        let lineup = ManagerLineupRules.suggest(in: world)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[0])
        let prepared = try store.confirmFixture(confirmation, for: career)
        return try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: prepared.revision,
            expectedGameDate: prepared.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id), for: career)
    }

    private func nextPA(_ world: ManagerWorld) throws -> ManagerAdvanceMatchCommand {
        let game = try XCTUnwrap(world.play?.activeMatch?.game)
        return ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: game.fixture.id, expectedEventCount: game.events.count)
    }

    func testLargeActiveWorldRejectsInvalidCandidateAndRetriesExactlyOnceAfterWriteFailure() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), file = folder.appendingPathComponent("profiles.json")
        let seed = ManagerWorldStore(profileURL: file)
        let original = try startGameForCache(seed, career: career)
        let url = seed.url(for: career.id)
        // Valid JSON whitespace crosses the large-file threshold without changing the game.
        var bytes = try Data(contentsOf: url)
        bytes.append(Data(repeating: 0x20, count: 8 * 1024 * 1024))
        try bytes.write(to: url, options: .atomic)
        var attempts = 0
        let store = ManagerWorldStore(profileURL: file, write: { data, target in
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: target, options: .atomic)
        })
        var invalid = original
        invalid.revision += 1
        invalid.players[0].fatigue = 101
        ManagerSpectatorPhaseTrace.begin()
        XCTAssertThrowsError(try store.commit(invalid, for: career, expectedRevision: original.revision))
        let rejected = ManagerSpectatorPhaseTrace.end()
        XCTAssertEqual(rejected["worldValidation"]?.count, 1)
        XCTAssertNil(rejected["atomicWorldWrite"])
        XCTAssertEqual(attempts, 0)
        XCTAssertEqual(try Data(contentsOf: url), bytes)

        let command = try nextPA(original)
        XCTAssertThrowsError(try store.advancePlateAppearance(command, for: career))
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        ManagerSpectatorPhaseTrace.begin()
        let saved = try store.advancePlateAppearance(command, for: career)
        let phases = ManagerSpectatorPhaseTrace.end()
        for name in ["worldValidation", "worldEncoding", "atomicWorldWrite"] {
            XCTAssertEqual(phases[name]?.count, 1)
        }
        XCTAssertEqual(saved.revision, original.revision + 1)
        XCTAssertEqual(saved.play?.receipts.filter { $0.id == command.id }.count, 1)
        XCTAssertEqual(try ManagerWorldStore(profileURL: file).load(for: career), saved)
        XCTAssertEqual(try store.advancePlateAppearance(command, for: career), saved)
        XCTAssertEqual(attempts, 2)
    }

    func testCommittedCacheCarriesConsecutivePAsButExternalCommandStillInvalidatesAndEnforcesCAS() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), file = folder.appendingPathComponent("profiles.json")
        let store = ManagerWorldStore(profileURL: file)
        var current = try startGameForCache(store, career: career)
        XCTAssertEqual(store.fullReadValidationCount, 0)
        for _ in 0..<2 {
            let before = try XCTUnwrap(current.play?.activeMatch?.game)
            let saved = try store.advancePlateAppearance(nextPA(current), for: career)
            let after = try XCTUnwrap(saved.play?.activeMatch?.game)
            XCTAssertEqual(after.events.count, before.events.count + 1)
            XCTAssertEqual(Array(after.events.dropLast()), before.events)
            XCTAssertEqual(saved.revision, current.revision + 1)
            XCTAssertEqual(try store.load(for: career), saved)
            XCTAssertEqual(store.fullReadValidationCount, 0, "Successful commits remain verified without re-decoding their unchanged disk bytes.")
            current = saved
        }
        let stale = try nextPA(current), otherStore = ManagerWorldStore(profileURL: file)
        let external = try otherStore.advancePlateAppearance(nextPA(current), for: career)
        let externalBytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertThrowsError(try store.advancePlateAppearance(stale, for: career))
        XCTAssertEqual(store.fullReadValidationCount, 1, "An external writer changed the exact disk bytes.")
        XCTAssertEqual(try store.load(for: career), external)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), externalBytes)
        XCTAssertEqual(store.fullReadValidationCount, 1)
        let continued = try store.advancePlateAppearance(nextPA(external), for: career)
        XCTAssertEqual(continued.revision, external.revision + 1)
        XCTAssertEqual(try store.load(for: career), continued)
        XCTAssertEqual(store.fullReadValidationCount, 1)
    }

    func testFailedPersistDiscardsCacheBeforeAndAfterActualWriteThenExactRetryUsesOneReceipt() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), file = folder.appendingPathComponent("profiles.json")
        var failBeforeWrite = false, failAfterWrite = false, writes = 0
        let store = ManagerWorldStore(profileURL: file, write: { data, url in
            if failBeforeWrite { failBeforeWrite = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic); writes += 1
            if failAfterWrite { failAfterWrite = false; throw CocoaError(.fileWriteUnknown) }
        })
        let before = try startGameForCache(store, career: career), first = try nextPA(before)
        let originalBytes = try Data(contentsOf: store.url(for: career.id)), originalWrites = writes
        XCTAssertEqual(store.fullReadValidationCount, 0)
        failBeforeWrite = true
        XCTAssertThrowsError(try store.advancePlateAppearance(first, for: career))
        XCTAssertEqual(writes, originalWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), originalBytes)
        XCTAssertEqual(try store.load(for: career), before)
        XCTAssertEqual(store.fullReadValidationCount, 1, "Even an unchanged file is revalidated after a failed persist.")
        let saved = try store.advancePlateAppearance(first, for: career)
        XCTAssertEqual(try store.load(for: career), saved)
        XCTAssertEqual(store.fullReadValidationCount, 1)

        let second = try nextPA(saved)
        failAfterWrite = true
        XCTAssertThrowsError(try store.advancePlateAppearance(second, for: career))
        let actual = try XCTUnwrap(store.load(for: career)), game = try XCTUnwrap(actual.play?.activeMatch?.game)
        XCTAssertEqual(store.fullReadValidationCount, 2, "A committed-then-thrown write is established from disk, never from the attempted world.")
        XCTAssertEqual(actual.revision, saved.revision + 1)
        XCTAssertEqual(game.events.count, (saved.play?.activeMatch?.game.events.count ?? 0) + 1)
        XCTAssertEqual(actual.play?.receipts.filter { $0.id == second.id }.count, 1)
        let actualBytes = try Data(contentsOf: store.url(for: career.id)), count = writes
        XCTAssertEqual(try store.advancePlateAppearance(second, for: career), actual)
        XCTAssertEqual(writes, count); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), actualBytes)
        XCTAssertEqual(store.fullReadValidationCount, 2)
    }

    func testValidatedReadReusesExactBytesAndWholeCareerWithoutSharingMutations() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let world = try ManagerWorldGeneration.make(for: career), bytes = try writeLegacy(world, store: store)
        var changed = try XCTUnwrap(store.load(for: career))
        XCTAssertEqual(store.fullReadValidationCount, 1)
        changed.players[0].fatigue = 99
        changed.players[0].abilities.contact = 0
        changed.clubs[0].playerIDs.removeAll()
        XCTAssertEqual(try store.load(for: career), world)
        XCTAssertEqual(store.fullReadValidationCount, 1)

        var advancedProfile = career; advancedProfile.gameDate = "2026-04-02"
        XCTAssertEqual(try store.load(for: advancedProfile), world)
        XCTAssertEqual(store.fullReadValidationCount, 2, "The complete profile is part of the validated-read key.")
        XCTAssertEqual(try store.load(for: career), world)
        XCTAssertEqual(store.fullReadValidationCount, 3, "The store retains only its most recent validated read.")
        let wrongName = ManagerCareer(id: career.id, name: "다른감독", teamID: career.teamID, leagueID: career.leagueID,
                                      startDate: career.startDate, gameDate: career.gameDate)
        XCTAssertThrowsError(try store.load(for: wrongName))
        XCTAssertEqual(store.fullReadValidationCount, 4)
        XCTAssertEqual(try store.load(for: career), world)
        XCTAssertEqual(store.fullReadValidationCount, 5, "A failed validation discards the old cached value.")
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testValidatedReadObservesExternalWorldReplacementAndRejectsCorruptBytes() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let world = try store.open(for: career)
        XCTAssertEqual(try store.load(for: career), world)
        XCTAssertEqual(store.fullReadValidationCount, 0, "A successful persist supplies the exact validated-read value.")
        var replacement = world; replacement.revision += 1; replacement.gameDate = "2026-04-02"
        let replacementBytes = try writeLegacy(replacement, store: store)
        XCTAssertEqual(try store.load(for: career), replacement)
        XCTAssertEqual(store.fullReadValidationCount, 1)
        XCTAssertEqual(try store.load(for: career), replacement)
        XCTAssertEqual(store.fullReadValidationCount, 1)

        var invalid = try XCTUnwrap(JSONSerialization.jsonObject(with: replacementBytes) as? [String: Any])
        invalid["version"] = 99
        let invalidBytes = try JSONSerialization.data(withJSONObject: invalid, options: [.sortedKeys])
        try invalidBytes.write(to: store.url(for: career.id), options: .atomic)
        XCTAssertThrowsError(try store.load(for: career))
        XCTAssertEqual(store.fullReadValidationCount, 2)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), invalidBytes)
        try replacementBytes.write(to: store.url(for: career.id), options: .atomic)
        XCTAssertEqual(try store.load(for: career), replacement)
        XCTAssertEqual(store.fullReadValidationCount, 3)
    }

    func testValidatedReadStillChecksChangedAndMissingConnectionEveryTime() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let world = try store.open(for: career)
        let prepared = try store.saveDefaults(ManagerSaveLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, lineup: ManagerLineupRules.suggest(in: world)), for: career)
        XCTAssertEqual(try store.load(for: career), prepared)
        let validations = store.fullReadValidationCount
        let worldBytes = try Data(contentsOf: store.url(for: career.id))
        let connectionBytes = try Data(contentsOf: store.connectionURL(for: career.id))
        var wrong = try XCTUnwrap(JSONSerialization.jsonObject(with: connectionBytes) as? [String: Any])
        wrong["worldID"] = UUID().uuidString
        try JSONSerialization.data(withJSONObject: wrong, options: [.sortedKeys])
            .write(to: store.connectionURL(for: career.id), options: .atomic)
        XCTAssertThrowsError(try store.load(for: career))
        XCTAssertEqual(store.fullReadValidationCount, validations, "The world bytes match, but connection identity must still be checked.")
        try connectionBytes.write(to: store.connectionURL(for: career.id), options: .atomic)
        XCTAssertEqual(try store.load(for: career), prepared)
        XCTAssertEqual(store.fullReadValidationCount, validations + 1)
        try FileManager.default.removeItem(at: store.connectionURL(for: career.id))
        XCTAssertThrowsError(try store.load(for: career))
        try connectionBytes.write(to: store.connectionURL(for: career.id), options: .atomic)
        XCTAssertEqual(try store.load(for: career), prepared)
        XCTAssertEqual(store.fullReadValidationCount, validations + 2)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), worldBytes)
    }

    func testValidatedReadPreservesFailedWriteAndDoesNotMaskWorkspaceSwitch() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("profiles.json")
        var draft = ManagerDraft(); draft.name = "연결확인"; draft.teamID = "pro-stars"
        let career = try ManagerCareerStore(url: file).create(draft)
        var failWrite = false
        let store = ManagerWorldStore(profileURL: file, write: { data, url in
            if failWrite { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        let world = try store.open(for: career)
        XCTAssertEqual(try store.load(for: career), world)
        let originalBytes = try Data(contentsOf: store.url(for: career.id))
        var next = world; next.revision += 1; next.gameDate = "2026-04-02"
        failWrite = true
        XCTAssertThrowsError(try store.commit(next, for: career, expectedRevision: world.revision))
        XCTAssertEqual(try store.load(for: career), world)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), originalBytes)

        let service = ManagerBackupStore(profileURL: file)
        let switched = try service.commit(service.prepareImport(service.exportData()))
        XCTAssertNotEqual(switched.activeProfileURL, file)
        XCTAssertThrowsError(try store.load(for: career)) { error in
            guard case ManagerBackupError.staleWorkspace = error else {
                return XCTFail("Expected stale workspace, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), originalBytes)
        XCTAssertEqual(try ManagerWorldStore(profileURL: switched.activeProfileURL).load(for: career), world)
    }
    #endif
}
