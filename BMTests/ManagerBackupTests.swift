import XCTest
import CryptoKit
@testable import BM

@MainActor final class ManagerBackupTests: XCTestCase {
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
    private struct Blob: Codable { var data: Data; var sha256: String }
    private struct Entry: Codable { var id: UUID; var world: Blob?; var connection: Blob? }
    private struct Archive: Codable { var version: Int; var profiles: Blob; var entries: [Entry]; var digest: String }
    private struct Content: Codable { let version: Int; let profiles: Blob; let entries: [Entry] }
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("manager-backup-unit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url
    }
    private func base(_ folder: URL, _ name: String) -> URL {
        folder.appendingPathComponent(name, isDirectory: true).appendingPathComponent("profiles-v1.json")
    }
    private func create(_ base: URL, count: Int = 1, connected: Bool = true) throws -> [ManagerCareer] {
        let profiles = ManagerCareerStore(url: base), worlds = ManagerWorldStore(profileURL: base)
        var result: [ManagerCareer] = []
        for index in 0..<count {
            var draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = index == 0 ? "pro-stars" : "pro-gears"
            let career = try profiles.create(draft); result.append(career)
            if connected {
                let world = try worlds.open(for: career)
                if index == 1 {
                    var advanced = world; advanced.gameDate = "2026-04-02"; advanced.revision += 1
                    try worlds.commit(advanced, for: career, expectedRevision: world.revision)
                }
            }
        }
        return result
    }
    private func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(value)
    }
    private func alter(_ data: Data, _ change: (inout Archive) throws -> Void) throws -> Data {
        var archive = try JSONDecoder().decode(Archive.self, from: data); try change(&archive)
        archive.digest = hash(try encode(Content(version: archive.version, profiles: archive.profiles, entries: archive.entries)))
        return try encode(archive)
    }
    private func changeJSON(_ blob: Blob, _ change: (inout [String: Any]) -> Void) throws -> Blob {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: blob.data) as? [String: Any]); change(&object)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return Blob(data: data, sha256: hash(data))
    }
    private func files(_ profile: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        if FileManager.default.fileExists(atPath: profile.path) { result["profiles"] = try Data(contentsOf: profile) }
        for suffix in ["worlds-v1", "connections-v1"] {
            let directory = profile.appendingPathExtension(suffix)
            guard FileManager.default.fileExists(atPath: directory.path) else { continue }
            for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                result[suffix + "/" + file.lastPathComponent] = try Data(contentsOf: file)
            }
        }
        return result
    }
    private func preservation(_ base: URL, _ candidate: ManagerBackupCandidate) -> URL {
        base.appendingPathExtension("manager-preserved-v1").appendingPathComponent(candidate.operationID.uuidString + ".json")
    }
    private func assertStale<T>(_ action: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) { error in
            guard case ManagerBackupError.staleWorkspace = error else {
                return XCTFail("Expected stale workspace, got \(error)", file: file, line: line)
            }
        }
    }

    func testTwoSameNameCareersRoundTripWithWorldDatesAndRawBytesWithoutExportWrites() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target")
        let careers = try create(source, count: 2), before = try files(source)
        let data = try ManagerBackupStore(profileURL: source).exportData()
        XCTAssertEqual(try files(source), before)
        let service = ManagerBackupStore(profileURL: target), candidate = try service.prepareImport(data)
        XCTAssertEqual(candidate.archiveDigest, hash(data)); XCTAssertEqual(candidate.summary.careers.map(\.name), ["한지훈", "한지훈"])
        let summary = try service.commit(candidate)
        XCTAssertEqual(summary.profileCount, 2); XCTAssertEqual(Set(summary.careers.map(\.id)), Set(careers.map(\.id)))
        XCTAssertEqual(summary.careers.first { $0.id == careers[1].id }?.gameDate, "2026-04-02")
        XCTAssertEqual(try files(summary.activeProfileURL), before); XCTAssertEqual(try files(source), before)
        XCTAssertFalse(summary.canUndo)
    }

    func testMissingProfilesAreInvalidWhileExplicitEmptyProfilesRemainDistinct() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let missing = base(folder, "missing"), empty = base(folder, "empty")
        XCTAssertThrowsError(try ManagerBackupStore(profileURL: missing).exportData())
        try FileManager.default.createDirectory(at: empty.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"version\":1,\"careers\":[]}".utf8).write(to: empty)
        XCTAssertEqual(try ManagerBackupStore(profileURL: empty).currentSummary().profileCount, 0)
        XCTAssertThrowsError(try ManagerBackupStore(profileURL: empty).exportData())
        let source = base(folder, "source"); _ = try create(source)
        let data = try alter(ManagerBackupStore(profileURL: source).exportData()) { value in
            let bytes = Data("{\"version\":1,\"careers\":[]}".utf8)
            value.profiles = Blob(data: bytes, sha256: self.hash(bytes)); value.entries = []
        }
        let service = ManagerBackupStore(profileURL: missing)
        XCTAssertEqual(try service.commit(service.prepareImport(data)).profileCount, 0)
    }

    func testUnconnectedProfilesStayUnconnectedAndPreviewDoesNotGenerateFiles() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target")
        let career = try XCTUnwrap(create(source, connected: false).first), before = try files(source)
        let service = ManagerBackupStore(profileURL: target)
        let candidate = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData())
        XCTAssertEqual(candidate.summary.careers.first?.connectionState, .unconnected)
        XCTAssertEqual(try files(source), before)
        let summary = try service.commit(candidate), worlds = ManagerWorldStore(profileURL: summary.activeProfileURL)
        XCTAssertNil(try worlds.load(for: career)); XCTAssertFalse(FileManager.default.fileExists(atPath: worlds.directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: worlds.connectionDirectory.path))
    }

    func testInterruptedInitializingReceiptIsValidatedWithoutOpeningOrNormalizing() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), career = try XCTUnwrap(create(source, connected: false).first)
        let worlds = ManagerWorldStore(profileURL: source, write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        XCTAssertThrowsError(try worlds.open(for: career))
        let before = try files(source), service = ManagerBackupStore(profileURL: source)
        XCTAssertEqual(try service.currentSummary().careers.first?.connectionState, .initializing)
        _ = try service.exportData(); XCTAssertEqual(try files(source), before)
        let invalid = try alter(service.exportData()) { value in
            value.entries[0].connection = try self.changeJSON(try XCTUnwrap(value.entries[0].connection)) { $0["seed"] = 0 }
        }
        XCTAssertThrowsError(try service.prepareImport(invalid))
    }

    func testConnectedMissingWorldAndAdvancedUnconnectedProfileAreRejectedWithoutRegeneration() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), career = try XCTUnwrap(create(source).first)
        let worlds = ManagerWorldStore(profileURL: source)
        try FileManager.default.removeItem(at: worlds.url(for: career.id))
        let before = try files(source)
        XCTAssertThrowsError(try ManagerBackupStore(profileURL: source).exportData()); XCTAssertEqual(try files(source), before)
        let advanced = base(folder, "advanced"); _ = try create(advanced, connected: false)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: advanced)) as? [String: Any])
        var careers = try XCTUnwrap(json["careers"] as? [[String: Any]]); careers[0]["gameDate"] = "2026-04-02"; json["careers"] = careers
        try JSONSerialization.data(withJSONObject: json).write(to: advanced)
        XCTAssertThrowsError(try ManagerBackupStore(profileURL: advanced).exportData())
    }

    func testLegacyWorldWithoutConnectionKeepsOriginalBytesAndDoesNotAdoptReceipt() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"), career = try XCTUnwrap(create(source).first)
        let worlds = ManagerWorldStore(profileURL: source)
        try FileManager.default.removeItem(at: worlds.connectionURL(for: career.id))
        let bytes = try files(source), service = ManagerBackupStore(profileURL: target)
        let candidate = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData())
        XCTAssertEqual(candidate.summary.careers.first?.connectionState, .legacyWorld)
        XCTAssertEqual(try files(service.commit(candidate).activeProfileURL), bytes)
        XCTAssertEqual(try files(source), bytes)
    }

    func testMidgameRNGCommandsAndRotationSurviveAsExactRawWorldBytes() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"), career = try XCTUnwrap(create(source).first)
        let store = ManagerWorldStore(profileURL: source), original = try store.open(for: career)
        let lineup = ManagerLineupRules.suggest(in: original)
        let defaults = try store.saveDefaults(ManagerSaveLineupCommand(id: UUID(), expectedRevision: original.revision,
            expectedGameDate: original.gameDate, lineup: lineup), for: career)
        let fixture = try XCTUnwrap(defaults.nextFixture)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: defaults.revision,
            expectedGameDate: defaults.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[2])
        let ready = try store.confirmFixture(confirmation, for: career)
        let started = try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: ready.revision,
            expectedGameDate: ready.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id), for: career)
        let half = try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: started.revision,
            expectedGameDate: started.gameDate, fixtureID: fixture.id, expectedEventCount: 0), for: career)
        let before = try files(source), service = ManagerBackupStore(profileURL: target)
        let candidate = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData())
        XCTAssertEqual(candidate.summary.careers.first?.activeMatchFixtureID, fixture.id)
        let summary = try service.commit(candidate), loaded = try XCTUnwrap(ManagerWorldStore(profileURL: summary.activeProfileURL).load(for: career))
        XCTAssertEqual(loaded, half); XCTAssertEqual(try files(summary.activeProfileURL), before)
        let evidence = XCTAttachment(string: "manager=\(career.id)\nfixture=\(fixture.id)\nseed=\(half.play?.activeMatch?.game.seed ?? 0)\nrevision=\(half.revision)\nevents=\(half.play?.activeMatch?.game.events.count ?? 0)\nrng=\(half.play?.activeMatch?.game.rngState ?? 0)")
        evidence.name = "manager-backup-midgame"; evidence.lifetime = .keepAlways; add(evidence)
    }

    func testHashVersionDuplicateAndOrphanArchiveEntriesAreRejected() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"); _ = try create(source)
        let service = ManagerBackupStore(profileURL: source), data = try service.exportData()
        let bad = try [alter(data) { $0.version = 99 }, alter(data) { $0.entries.append($0.entries[0]) },
            alter(data) { $0.entries[0].id = UUID() }, alter(data) { $0.profiles.sha256 = String(repeating: "0", count: 64) },
            alter(data) { $0.entries[0].world?.data = Data("broken".utf8) }]
        for bytes in bad { XCTAssertThrowsError(try service.prepareImport(bytes)) }
    }

    func testWorldOwnerAndCrossManagerDuplicateWorldIdentityAreRejected() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"); _ = try create(source, count: 2)
        let service = ManagerBackupStore(profileURL: source), data = try service.exportData()
        let owner = try alter(data) { value in
            value.entries[0].world = try self.changeJSON(try XCTUnwrap(value.entries[0].world)) { $0["managerID"] = UUID().uuidString }
        }
        XCTAssertThrowsError(try service.prepareImport(owner))
        let duplicate = try alter(data) { value in
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(value.entries[0].world).data) as? [String: Any])
            let id = try XCTUnwrap(object["id"] as? String)
            value.entries[1].world = try self.changeJSON(try XCTUnwrap(value.entries[1].world)) { $0["id"] = id }
            value.entries[1].connection = try self.changeJSON(try XCTUnwrap(value.entries[1].connection)) { $0["worldID"] = id }
        }
        XCTAssertThrowsError(try service.prepareImport(duplicate))
    }

    func testUnknownPathsSymlinkAndSparseOversizedSourceAreRejected() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"); _ = try create(source)
        let service = ManagerBackupStore(profileURL: source), data = try service.exportData()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]); json["path"] = "../../outside"
        XCTAssertThrowsError(try service.prepareImport(JSONSerialization.data(withJSONObject: json)))
        let sentinel = folder.appendingPathComponent("player-sentinel"); try Data("player untouched".utf8).write(to: sentinel)
        let linked = base(folder, "linked"); try FileManager.default.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: sentinel)
        XCTAssertThrowsError(try ManagerBackupStore(profileURL: linked).exportData())
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("player untouched".utf8))
        let large = base(folder, "large"); try FileManager.default.createDirectory(at: large.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: large.path, contents: Data()))
        let handle = try FileHandle(forWritingTo: large); try handle.truncate(atOffset: UInt64(ManagerBackupStore.maximumItemBytes) + 1); try handle.close()
        XCTAssertThrowsError(try ManagerBackupStore(profileURL: large).exportData())
    }

    func testDiscardRemovesOnlyOwnedPreviewAndCannotDeleteCommittedGeneration() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"); _ = try create(source); _ = try create(target)
        let service = ManagerBackupStore(profileURL: target), before = try files(target)
        let candidate = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData())
        try service.discard(candidate); XCTAssertEqual(try files(target), before)
        XCTAssertThrowsError(try service.commit(candidate))
        let next = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData()), active = try service.commit(next)
        let bytes = try files(active.activeProfileURL)
        XCTAssertThrowsError(try service.discard(next)); XCTAssertEqual(try files(active.activeProfileURL), bytes)
    }

    func testSourceFingerprintCASAndExactImportDataDigestRejectStalePreview() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"); _ = try create(source); _ = try create(target, connected: false)
        let data = try ManagerBackupStore(profileURL: source).exportData(), service = ManagerBackupStore(profileURL: target)
        let candidate = try service.prepareImport(data); XCTAssertEqual(candidate.archiveDigest, hash(data))
        var draft = ManagerDraft(); draft.name = "다른감독"; draft.teamID = "pro-gears"
        _ = try ManagerCareerStore(url: target).create(draft)
        let before = try files(target)
        XCTAssertThrowsError(try service.commit(candidate)); XCTAssertEqual(try files(target), before)
    }

    func testCandidateCannotBeCommittedOrDiscardedByDifferentBaseWorkspace() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), a = base(folder, "a"), b = base(folder, "b")
        _ = try create(source); _ = try create(a); _ = try create(b)
        let candidate = try ManagerBackupStore(profileURL: a).prepareImport(ManagerBackupStore(profileURL: source).exportData())
        let service = ManagerBackupStore(profileURL: b), before = try files(b)
        XCTAssertThrowsError(try service.commit(candidate)); XCTAssertThrowsError(try service.discard(candidate))
        XCTAssertEqual(try files(b), before)
    }

    func testIntermediateGenerationFailureKeepsActiveRawAndSameCandidateRetries() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"); _ = try create(source); _ = try create(target)
        var fail = true
        let service = ManagerBackupStore(profileURL: target, write: { data, url in
            if fail && url.path.contains(".manager-generations-v1/") && url.lastPathComponent == "profiles-v1.json" {
                fail = false; throw CocoaError(.fileWriteOutOfSpace)
            }
            try data.write(to: url, options: .atomic)
        })
        let candidate = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData()), before = try files(target)
        XCTAssertThrowsError(try service.commit(candidate)); XCTAssertEqual(try files(target), before)
        XCTAssertEqual(try ManagerBackupStore.activeProfileURL(for: target), target)
        XCTAssertEqual(try service.commit(candidate).profileCount, 1)
    }

    func testFirstPointerFailureRemovesOnlyOwnUncommittedSealAndPreservesLegacyAccess() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"); _ = try create(source); let careers = try create(target)
        var fail = true
        let service = ManagerBackupStore(profileURL: target, pointerWrite: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }; try data.write(to: url, options: .atomic)
        })
        let candidate = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData()), before = try files(target)
        XCTAssertThrowsError(try service.commit(candidate)); XCTAssertEqual(try files(target), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathExtension("activation-v1.json").path))
        XCTAssertEqual(try ManagerCareerStore(url: target).load(), careers)
        _ = try service.commit(candidate)
    }

    func testPointerWriteThenThrowIsReadBackAsCommittedAndRepeatedIntentDoesNotSwitchAgain() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"); _ = try create(source); _ = try create(target)
        var writes = 0
        let service = ManagerBackupStore(profileURL: target, pointerWrite: { data, url in
            writes += 1; try data.write(to: url, options: .atomic); throw CocoaError(.fileWriteUnknown)
        })
        let candidate = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData()), first = try service.commit(candidate)
        let preserved = try Data(contentsOf: preservation(target, candidate))
        let retry = try ManagerBackupStore(profileURL: target).commit(candidate)
        XCTAssertEqual(retry.activeProfileURL, first.activeProfileURL); XCTAssertEqual(writes, 1)
        XCTAssertEqual(try Data(contentsOf: preservation(target, candidate)), preserved)
    }

    func testSealWriteThenThrowAndOwnedPreparedSealRetryUseExactReadBack() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"), pending = base(folder, "pending")
        _ = try create(source); _ = try create(target); _ = try create(pending)
        let data = try ManagerBackupStore(profileURL: source).exportData(); var fail = true
        let service = ManagerBackupStore(profileURL: target, write: { bytes, url in
            try bytes.write(to: url, options: .atomic)
            if fail && url.lastPathComponent.hasSuffix(".activation-v1.json") { fail = false; throw CocoaError(.fileWriteUnknown) }
        })
        _ = try service.commit(service.prepareImport(data))
        let pendingService = ManagerBackupStore(profileURL: pending), candidate = try pendingService.prepareImport(data)
        let seal: [String: Any] = ["version": 1, "operationID": candidate.operationID.uuidString,
            "sourceFingerprint": candidate.currentFingerprint, "phase": "prepared"]
        try JSONSerialization.data(withJSONObject: seal, options: [.sortedKeys]).write(to: pending.appendingPathExtension("activation-v1.json"))
        XCTAssertThrowsError(try ManagerBackupStore.activeProfileURL(for: pending))
        XCTAssertEqual(try pendingService.commit(candidate).profileCount, 1)
    }

    func testNewIntentAcknowledgesValidPreviousPointerThenRequiresFreshPreviewAfterActivationWriteFailure() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"); _ = try create(source); _ = try create(target)
        let data = try ManagerBackupStore(profileURL: source).exportData()
        let initial = ManagerBackupStore(profileURL: target, write: { bytes, url in
            if url.lastPathComponent.hasSuffix(".activation-v1.json"),
               let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], object["phase"] as? String == "activated" {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try bytes.write(to: url, options: .atomic)
        })
        let first = try initial.prepareImport(data)
        XCTAssertThrowsError(try initial.commit(first))
        let active = try ManagerBackupStore.activeProfileURL(for: target), activeBytes = try files(active)
        let pointerURL = target.appendingPathExtension("active-v1.json"), pointer = try Data(contentsOf: pointerURL)
        let sealURL = target.appendingPathExtension("activation-v1.json"), preparedSeal = try Data(contentsOf: sealURL)
        let preserved = try Data(contentsOf: preservation(target, first))
        // The recreated service has only a new import intent, not the interrupted candidate.
        let recreated = ManagerBackupStore(profileURL: target)
        _ = try recreated.currentSummary(); _ = try recreated.exportData()
        XCTAssertEqual(try Data(contentsOf: sealURL), preparedSeal)
        let next = try recreated.prepareImport(data)
        XCTAssertThrowsError(try recreated.commit(next)) { error in
            guard case ManagerBackupError.staleCandidate = error else { return XCTFail("Expected a fresh preview request, got \(error)") }
        }
        XCTAssertEqual(try ManagerBackupStore.activeProfileURL(for: target), active)
        XCTAssertEqual(try Data(contentsOf: pointerURL), pointer); XCTAssertEqual(try files(active), activeBytes)
        XCTAssertEqual(try Data(contentsOf: preservation(target, first)), preserved)
        let acknowledged = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: sealURL)) as? [String: Any])
        XCTAssertEqual(acknowledged["phase"] as? String, "activated")
        try recreated.discard(next)
        let fresh = try recreated.prepareImport(data), restored = try recreated.commit(fresh)
        XCTAssertNotEqual(restored.activeProfileURL, active); XCTAssertEqual(try files(restored.activeProfileURL), activeBytes)
    }

    func testSuccessfulPointerDeletionFailsClosedWithoutLegacyFallbackOrOldCandidateRollback() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"); _ = try create(source); _ = try create(target)
        let service = ManagerBackupStore(profileURL: target), candidate = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData())
        let active = try service.commit(candidate), before = try files(active.activeProfileURL), legacy = try files(target)
        try FileManager.default.removeItem(at: target.appendingPathExtension("active-v1.json"))
        XCTAssertThrowsError(try ManagerBackupStore.activeProfileURL(for: target)); XCTAssertThrowsError(try ManagerCareerStore(url: target).load())
        XCTAssertThrowsError(try service.commit(candidate)); XCTAssertEqual(try files(active.activeProfileURL), before)
        XCTAssertEqual(try files(target), legacy)
    }

    func testWholeWorkspaceReplacementAndUndoCloneRestoreTwoCareersWithoutMutatingPreservedCopy() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"); let one = try create(source), two = try create(target, count: 2)
        let original = try files(target), oldProfiles = ManagerCareerStore(url: target), oldWorlds = ManagerWorldStore(profileURL: target)
        var oldWorld = try XCTUnwrap(oldWorlds.load(for: two[0])); oldWorld.revision += 1
        let service = ManagerBackupStore(profileURL: target), candidate = try service.prepareImport(ManagerBackupStore(profileURL: source).exportData())
        let active = try service.commit(candidate), preserved = try Data(contentsOf: preservation(target, candidate))
        XCTAssertEqual(try ManagerCareerStore(url: active.activeProfileURL).load().map(\.id), one.map(\.id))
        var staleDraft = ManagerDraft(); staleDraft.name = "새감독"; staleDraft.teamID = "pro-stars"
        assertStale(try oldProfiles.load()); assertStale(try oldProfiles.create(staleDraft))
        assertStale(try oldWorlds.load(for: two[0])); assertStale(try oldWorlds.open(for: two[0]))
        assertStale(try oldWorlds.commit(oldWorld, for: two[0], expectedRevision: oldWorld.revision - 1))
        let activeStore = ManagerCareerStore(url: active.activeProfileURL), undo = try service.prepareUndo(), restored = try service.commit(undo)
        XCTAssertTrue(undo.isUndo); XCTAssertNotEqual(restored.activeProfileURL, target); XCTAssertNotEqual(restored.activeProfileURL, active.activeProfileURL)
        XCTAssertEqual(try files(restored.activeProfileURL), original)
        XCTAssertEqual(try Data(contentsOf: preservation(target, candidate)), preserved)
        assertStale(try activeStore.load()); XCTAssertEqual(try files(target), original)
    }

    func testCorruptOrMissingCurrentProfilesArePreservedForRecoveryButNotOfferedAsValidUndo() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = base(folder, "source"), target = base(folder, "target"); _ = try create(source); _ = try create(target)
        let data = try ManagerBackupStore(profileURL: source).exportData(), service = ManagerBackupStore(profileURL: target)
        try Data("broken current profiles".utf8).write(to: target, options: .atomic)
        let candidate = try service.prepareImport(data), restored = try service.commit(candidate)
        XCTAssertFalse(restored.canUndo); XCTAssertNil(try service.undoSummary())
        let preserved = try XCTUnwrap(String(data: Data(contentsOf: preservation(target, candidate)), encoding: .utf8))
        XCTAssertTrue(preserved.contains(Data("broken current profiles".utf8).base64EncodedString()))
        try FileManager.default.removeItem(at: restored.activeProfileURL)
        XCTAssertThrowsError(try ManagerBackupStore.activeProfileURL(for: target))
        let missing = try service.prepareImport(data), repaired = try service.commit(missing)
        XCTAssertEqual(repaired.profileCount, 1); XCTAssertFalse(repaired.canUndo)
        XCTAssertNotEqual(repaired.activeProfileURL, restored.activeProfileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: preservation(target, missing).path))
    }
}
