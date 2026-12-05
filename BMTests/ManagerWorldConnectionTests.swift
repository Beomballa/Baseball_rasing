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
}
