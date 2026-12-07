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
        XCTAssertEqual(store.fullReadValidationCount, 1)
        var replacement = world; replacement.revision += 1; replacement.gameDate = "2026-04-02"
        let replacementBytes = try writeLegacy(replacement, store: store)
        XCTAssertEqual(try store.load(for: career), replacement)
        XCTAssertEqual(store.fullReadValidationCount, 2)
        XCTAssertEqual(try store.load(for: career), replacement)
        XCTAssertEqual(store.fullReadValidationCount, 2)

        var invalid = try XCTUnwrap(JSONSerialization.jsonObject(with: replacementBytes) as? [String: Any])
        invalid["version"] = 99
        let invalidBytes = try JSONSerialization.data(withJSONObject: invalid, options: [.sortedKeys])
        try invalidBytes.write(to: store.url(for: career.id), options: .atomic)
        XCTAssertThrowsError(try store.load(for: career))
        XCTAssertEqual(store.fullReadValidationCount, 3)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), invalidBytes)
        try replacementBytes.write(to: store.url(for: career.id), options: .atomic)
        XCTAssertEqual(try store.load(for: career), replacement)
        XCTAssertEqual(store.fullReadValidationCount, 4)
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
