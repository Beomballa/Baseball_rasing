import XCTest
import CryptoKit
@testable import BM

@MainActor final class ManagerRecoveryTests: XCTestCase {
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

    private struct Blob: Codable { var data: Data; var sha256: String }
    private struct Entry: Codable { var id: UUID; var world: Blob?; var connection: Blob? }
    private struct Archive: Codable { var version: Int; var profiles: Blob; var entries: [Entry]; var digest: String }
    private struct Content: Codable { let version: Int; let profiles: Blob; let entries: [Entry] }
    private struct Profiles: Codable { var version: Int; var careers: [ManagerCareer] }
    private struct Activated {
        let base: URL
        let careers: [ManagerCareer]
        let original: [String: Data]
        let singleData: Data
        let oldCandidate: ManagerBackupCandidate
        let activeProfile: URL
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("manager-recovery-unit-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url
    }
    private func base(_ folder: URL, _ name: String) -> URL {
        folder.appendingPathComponent(name, isDirectory: true).appendingPathComponent("profiles-v1.json")
    }
    private func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(value)
    }
    private func object(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func pointer(_ base: URL) -> URL { base.appendingPathExtension("active-v1.json") }
    private func seal(_ base: URL) -> URL { base.appendingPathExtension("activation-v1.json") }
    private func generation(_ base: URL, _ id: UUID) -> URL {
        base.appendingPathExtension("manager-generations-v1").appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent("profiles-v1.json")
    }
    private func preserved(_ base: URL, _ id: UUID) -> URL {
        base.appendingPathExtension("manager-preserved-v1").appendingPathComponent(id.uuidString + ".json")
    }
    private func journal(_ base: URL, _ id: UUID) -> URL {
        base.appendingPathExtension("manager-recovery-v1").appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent("journal.json")
    }
    private func workspaceFiles(_ profile: URL) throws -> [String: Data] {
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
    /// Only this test's newly created workspace directory is inspected.
    private func hashes(_ directory: URL) throws -> [String: String] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: []))
        var result: [String: String] = [:]
        for case let file as URL in enumerator {
            let relative = String(file.path.dropFirst(directory.path.count + 1))
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                result["symlink:" + relative] = try FileManager.default.destinationOfSymbolicLink(atPath: file.path)
            } else if values.isRegularFile == true { result[relative] = hash(try Data(contentsOf: file)) }
        }
        return result
    }
    private func create(_ profile: URL, count: Int = 2) throws -> [ManagerCareer] {
        let profiles = ManagerCareerStore(url: profile), worlds = ManagerWorldStore(profileURL: profile)
        var result: [ManagerCareer] = []
        for index in 0..<count {
            var draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = index == 0 ? "pro-stars" : "pro-gears"
            let career = try profiles.create(draft), world = try worlds.open(for: career)
            result.append(career)
            if index == 1 {
                var advanced = world; advanced.gameDate = "2026-04-02"; advanced.revision += 1
                try worlds.commit(advanced, for: career, expectedRevision: world.revision)
            }
        }
        return result
    }
    private func singleCareer(_ data: Data, id: UUID) throws -> Data {
        var archive = try JSONDecoder().decode(Archive.self, from: data)
        var profiles = try JSONDecoder().decode(Profiles.self, from: archive.profiles.data)
        profiles.careers = profiles.careers.filter { $0.id == id }
        let bytes = try encode(profiles)
        archive.profiles = Blob(data: bytes, sha256: hash(bytes)); archive.entries = archive.entries.filter { $0.id == id }
        archive.digest = hash(try encode(Content(version: archive.version, profiles: archive.profiles, entries: archive.entries)))
        return try encode(archive)
    }
    private func startHalf(_ profile: URL, career: ManagerCareer) throws -> ManagerWorld {
        let store = ManagerWorldStore(profileURL: profile), initial = try XCTUnwrap(store.load(for: career))
        let lineup = ManagerLineupRules.suggest(in: initial)
        let defaults = try store.saveDefaults(ManagerSaveLineupCommand(id: UUID(), expectedRevision: initial.revision,
            expectedGameDate: initial.gameDate, lineup: lineup), for: career)
        let fixture = try XCTUnwrap(defaults.nextFixture)
        let command = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: defaults.revision,
            expectedGameDate: defaults.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[2])
        let ready = try store.confirmFixture(command, for: career)
        let started = try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: ready.revision,
            expectedGameDate: ready.gameDate, fixtureID: fixture.id, confirmationID: command.id), for: career)
        return try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: started.revision,
            expectedGameDate: started.gameDate, fixtureID: fixture.id, expectedEventCount: 0), for: career)
    }
    private func activated(_ folder: URL, name: String = "target", midgame: Bool = false) throws -> Activated {
        let profile = base(folder, name), careers = try create(profile)
        if midgame { _ = try startHalf(profile, career: careers[0]) }
        let original = try workspaceFiles(profile), service = ManagerBackupStore(profileURL: profile)
        let data = try singleCareer(service.exportData(), id: careers[0].id)
        let candidate = try service.prepareImport(data), summary = try service.commit(candidate)
        return Activated(base: profile, careers: careers, original: original, singleData: data,
                         oldCandidate: candidate, activeProfile: summary.activeProfileURL)
    }
    @discardableResult private func corruptPointer(_ profile: URL) throws -> Data {
        let bytes = Data("damaged active pointer kept for recovery".utf8)
        try bytes.write(to: pointer(profile), options: .atomic); return bytes
    }
    private func source(_ service: ManagerBackupStore, kind: ManagerRecoverySourceKind, count: Int) throws -> ManagerRecoverySource {
        let matches = try service.recoveryInventory().sources.filter { $0.kind == kind && $0.summary.profileCount == count }
        XCTAssertEqual(matches.count, 1); return try XCTUnwrap(matches.first)
    }
    private func assertStale<T>(_ action: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) { error in
            guard case ManagerBackupError.staleWorkspace = error else { return XCTFail("Expected stale workspace, got \(error)", file: file, line: line) }
        }
    }

    func testCorruptPointerInventoryIsBlockedReadOnlyAndListsOwnedSourcesExplicitly() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder), service = ManagerBackupStore(profileURL: fixture.base)
        let damaged = try corruptPointer(fixture.base), before = try hashes(fixture.base.deletingLastPathComponent())
        let inventory = try service.recoveryInventory()
        XCTAssertTrue(inventory.blocked); XCTAssertFalse(inventory.reason.isEmpty)
        XCTAssertTrue(inventory.sources.contains { $0.id == "legacy" && $0.summary.profileCount == 2 })
        XCTAssertTrue(inventory.sources.contains { $0.id == "generation:" + fixture.oldCandidate.operationID.uuidString && $0.summary.profileCount == 1 })
        XCTAssertTrue(inventory.sources.contains { $0.id == "preserved:" + fixture.oldCandidate.operationID.uuidString && $0.summary.profileCount == 2 })
        XCTAssertTrue(inventory.sources.allSatisfy { $0.fingerprint.count == 64 })
        XCTAssertThrowsError(try service.currentSummary())
        XCTAssertEqual(try Data(contentsOf: pointer(fixture.base)), damaged)
        XCTAssertEqual(try hashes(fixture.base.deletingLastPathComponent()), before)
    }

    func testSelectedPreservedTwoClonesRawMidgameAndRetainsPointerJournalAndSource() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder, midgame: true), service = ManagerBackupStore(profileURL: fixture.base)
        let damaged = try corruptPointer(fixture.base), originalGeneration = try workspaceFiles(fixture.activeProfile)
        let savedSource = try Data(contentsOf: preserved(fixture.base, fixture.oldCandidate.operationID))
        let selected = try source(service, kind: .preserved, count: 2), candidate = try service.prepareRecovery(sourceID: selected.id)
        let journalURL = journal(fixture.base, candidate.operationID), journalBytes = try Data(contentsOf: journalURL)
        let raw = try object(journalURL), pointerBlob = try XCTUnwrap(raw["originalPointer"] as? [String: Any])
        XCTAssertEqual(pointerBlob["data"] as? String, damaged.base64EncodedString())
        XCTAssertEqual(raw["sourceID"] as? String, selected.id)
        let summary = try service.commitRecovery(candidate)
        XCTAssertEqual(summary.profileCount, 2); XCTAssertFalse(summary.canUndo)
        XCTAssertEqual(Set(summary.careers.map(\.id)), Set(fixture.careers.map(\.id)))
        XCTAssertNotEqual(summary.activeProfileURL, fixture.base); XCTAssertNotEqual(summary.activeProfileURL, fixture.activeProfile)
        XCTAssertEqual(try workspaceFiles(summary.activeProfileURL), fixture.original)
        XCTAssertEqual(try workspaceFiles(fixture.activeProfile), originalGeneration)
        XCTAssertEqual(try Data(contentsOf: preserved(fixture.base, fixture.oldCandidate.operationID)), savedSource)
        XCTAssertEqual(try Data(contentsOf: journalURL), journalBytes)
        let reopened = try ManagerBackupStore(profileURL: fixture.base).currentSummary()
        XCTAssertEqual(reopened, summary)
        let world = try XCTUnwrap(ManagerWorldStore(profileURL: summary.activeProfileURL).load(for: fixture.careers[0]))
        let originalWorld = try JSONDecoder().decode(ManagerWorld.self, from: XCTUnwrap(fixture.original["worlds-v1/" + fixture.careers[0].id.uuidString + ".json"]))
        XCTAssertEqual(world, originalWorld); XCTAssertNotNil(world.play?.activeMatch)
        XCTAssertEqual(world.play?.activeMatch?.game.rngState, originalWorld.play?.activeMatch?.game.rngState)
        let expectedGame = try XCTUnwrap(originalWorld.play?.activeMatch?.game)
        let progress = try XCTUnwrap(summary.careers.first { $0.id == fixture.careers[0].id }?.activeMatchSummary)
        XCTAssertEqual(progress.half, expectedGame.half)
        XCTAssertEqual(progress.awayScore, expectedGame.awayScore)
        XCTAssertEqual(progress.homeScore, expectedGame.homeScore)
        XCTAssertEqual(selected.summary.careers.first { $0.id == fixture.careers[0].id }?.activeMatchSummary, progress)
        XCTAssertEqual(candidate.summary.careers.first { $0.id == fixture.careers[0].id }?.activeMatchSummary, progress)
    }

    func testPreparedSealWithNilPointerAndLostOldCandidateRecoversChosenGeneration() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder), bytes = try workspaceFiles(fixture.activeProfile)
        try FileManager.default.removeItem(at: pointer(fixture.base))
        let prepared: [String: Any] = ["version": 1, "operationID": fixture.oldCandidate.operationID.uuidString,
            "sourceFingerprint": fixture.oldCandidate.currentFingerprint, "phase": "prepared"]
        let preparedBytes = try JSONSerialization.data(withJSONObject: prepared, options: [.sortedKeys])
        try preparedBytes.write(to: seal(fixture.base), options: .atomic)
        let recreated = ManagerBackupStore(profileURL: fixture.base), inventory = try recreated.recoveryInventory()
        XCTAssertTrue(inventory.blocked); XCTAssertThrowsError(try recreated.currentSummary())
        let selected = try source(recreated, kind: .generation, count: 1), candidate = try recreated.prepareRecovery(sourceID: selected.id)
        let raw = try object(journal(fixture.base, candidate.operationID))
        XCTAssertNil(raw["originalPointer"])
        XCTAssertEqual((raw["originalSeal"] as? [String: Any])?["data"] as? String, preparedBytes.base64EncodedString())
        let summary = try recreated.commitRecovery(candidate)
        XCTAssertEqual(summary.profileCount, 1); XCTAssertNotEqual(summary.activeProfileURL, fixture.activeProfile)
        XCTAssertEqual(try workspaceFiles(summary.activeProfileURL), bytes)
        XCTAssertEqual(try workspaceFiles(fixture.activeProfile), bytes)
        XCTAssertEqual(try ManagerBackupStore(profileURL: fixture.base).currentSummary(), summary)
    }

    func testActivatedFirstSealAllowsLaterValidPointerWithoutAssumingNewestSource() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder), service = ManagerBackupStore(profileURL: fixture.base)
        let initialSeal = try Data(contentsOf: seal(fixture.base)), next = try service.prepareImport(fixture.singleData)
        let current = try service.commit(next)
        XCTAssertEqual(try Data(contentsOf: seal(fixture.base)), initialSeal)
        XCTAssertEqual(try object(seal(fixture.base))["operationID"] as? String, fixture.oldCandidate.operationID.uuidString)
        XCTAssertEqual(try object(pointer(fixture.base))["operationID"] as? String, next.operationID.uuidString)
        XCTAssertNotEqual(next.operationID, fixture.oldCandidate.operationID)
        let before = try hashes(fixture.base.deletingLastPathComponent()), inventory = try service.recoveryInventory()
        XCTAssertFalse(inventory.blocked); XCTAssertEqual(try service.currentSummary(), current)
        XCTAssertTrue(inventory.sources.contains { $0.id == "generation:" + fixture.oldCandidate.operationID.uuidString })
        XCTAssertTrue(inventory.sources.contains { $0.id == "generation:" + next.operationID.uuidString })
        XCTAssertEqual(try hashes(fixture.base.deletingLastPathComponent()), before)
    }

    func testExistingUndoSurvivesOwnedWorkspaceParentRelocationWithoutReadingOldPaths() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder)
        let oldDirectory = fixture.base.deletingLastPathComponent()
        let movedDirectory = folder.appendingPathComponent("relocated", isDirectory: true)
        try FileManager.default.copyItem(at: oldDirectory, to: movedDirectory)
        try FileManager.default.removeItem(at: oldDirectory)
        let movedBase = movedDirectory.appendingPathComponent(fixture.base.lastPathComponent)
        let service = ManagerBackupStore(profileURL: movedBase)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.base.path))
        let oldPreserved = try Data(contentsOf: preserved(movedBase, fixture.oldCandidate.operationID))
        let current = try service.currentSummary()
        XCTAssertEqual(current.profileCount, 1); XCTAssertTrue(current.canUndo)
        let movedInventory = try service.recoveryInventory()
        XCTAssertTrue(movedInventory.sources.contains { $0.id == "generation:" + fixture.oldCandidate.operationID.uuidString })
        let candidate = try service.prepareUndo()
        XCTAssertEqual(candidate.summary.profileCount, 2)
        let summary = try service.commit(candidate)
        XCTAssertEqual(summary.profileCount, 2)
        XCTAssertEqual(try workspaceFiles(summary.activeProfileURL), fixture.original)
        XCTAssertEqual(try Data(contentsOf: preserved(movedBase, fixture.oldCandidate.operationID)), oldPreserved)
        XCTAssertEqual(try ManagerBackupStore(profileURL: movedBase).currentSummary(), summary)
    }

    func testExternalSelectedBytesRecoverUnreadableCurrentWithoutCreatingValidUndo() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let profile = base(folder, "target"), careers = try create(profile)
        let original = try workspaceFiles(profile), service = ManagerBackupStore(profileURL: profile), data = try service.exportData()
        let damaged = Data("unreadable current profiles retained".utf8)
        try damaged.write(to: profile, options: .atomic)
        try corruptPointer(profile)
        XCTAssertTrue(try service.recoveryInventory().blocked)
        let candidate = try service.prepareRecoveryImport(data)
        XCTAssertEqual(candidate.sourceID, "external:" + hash(data)); XCTAssertEqual(candidate.archiveDigest, hash(data))
        let summary = try service.commitRecovery(candidate)
        XCTAssertEqual(Set(summary.careers.map(\.id)), Set(careers.map(\.id)))
        XCTAssertEqual(try workspaceFiles(summary.activeProfileURL), original)
        XCTAssertEqual(try Data(contentsOf: profile), damaged)
        XCTAssertFalse(summary.canUndo); XCTAssertNil(try service.undoSummary())
        let raw = try object(journal(profile, candidate.operationID))
        XCTAssertEqual(raw["archiveData"] as? String, data.base64EncodedString())
        XCTAssertEqual(try ManagerBackupStore(profileURL: profile).currentSummary(), summary)
    }

    func testInvalidExternalCrossBaseCandidateAndPreviewOnlyArtifactsAreNotAccepted() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let a = base(folder, "a"), b = base(folder, "b"), careers = try create(a)
        _ = try create(b)
        let service = ManagerBackupStore(profileURL: a), single = try singleCareer(service.exportData(), id: careers[0].id)
        let preview = try service.prepareImport(single), before = try hashes(a.deletingLastPathComponent())
        let inventory = try service.recoveryInventory()
        XCTAssertEqual(inventory.sources.map(\.id), ["legacy"])
        XCTAssertFalse(inventory.sources.contains { $0.id.contains(preview.operationID.uuidString) })
        XCTAssertThrowsError(try service.prepareRecovery(sourceID: "generation:" + preview.operationID.uuidString))
        XCTAssertThrowsError(try service.prepareRecoveryImport(Data("invalid archive".utf8)))
        XCTAssertEqual(try hashes(a.deletingLastPathComponent()), before)
        let candidate = try service.prepareRecovery(sourceID: "legacy"), other = ManagerBackupStore(profileURL: b)
        let otherBefore = try hashes(b.deletingLastPathComponent())
        XCTAssertThrowsError(try other.commitRecovery(candidate)); XCTAssertThrowsError(try other.discardRecovery(candidate))
        XCTAssertEqual(try hashes(b.deletingLastPathComponent()), otherBefore)
        try service.discardRecovery(candidate)
        XCTAssertEqual(try hashes(a.deletingLastPathComponent()), before)
    }

    func testSymlinkFailsClosedAndForeignPreservedWorkspaceIsNotAnOwnedSource() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let profile = base(folder, "symlink"), careers = try create(profile)
        let sentinel = folder.appendingPathComponent("player-sentinel.bin"), sentinelBytes = Data("player save untouched".utf8)
        try sentinelBytes.write(to: sentinel)
        let world = ManagerWorldStore(profileURL: profile).url(for: careers[0].id)
        try FileManager.default.removeItem(at: world)
        try FileManager.default.createSymbolicLink(at: world, withDestinationURL: sentinel)
        XCTAssertThrowsError(try ManagerBackupStore(profileURL: profile).recoveryInventory())
        XCTAssertEqual(try Data(contentsOf: sentinel), sentinelBytes)

        let local = try activated(folder, name: "local"), foreign = try activated(folder, name: "foreign")
        let copied = preserved(local.base, foreign.oldCandidate.operationID)
        let bytes = try Data(contentsOf: preserved(foreign.base, foreign.oldCandidate.operationID))
        try bytes.write(to: copied, options: .atomic)
        let before = try hashes(local.base.deletingLastPathComponent())
        let inventory = try ManagerBackupStore(profileURL: local.base).recoveryInventory()
        XCTAssertFalse(inventory.sources.contains { $0.id == "preserved:" + foreign.oldCandidate.operationID.uuidString })
        XCTAssertTrue(inventory.sources.contains { $0.id == "preserved:" + local.oldCandidate.operationID.uuidString })
        XCTAssertEqual(try Data(contentsOf: copied), bytes)
        XCTAssertEqual(try hashes(local.base.deletingLastPathComponent()), before)
    }

    func testPreviewCASRejectsChangedSourceBytesAndKeepsDamagedPointerAndJournal() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder), service = ManagerBackupStore(profileURL: fixture.base)
        let damaged = try corruptPointer(fixture.base), selected = try source(service, kind: .preserved, count: 2)
        let candidate = try service.prepareRecovery(sourceID: selected.id), journalBytes = try Data(contentsOf: journal(fixture.base, candidate.operationID))
        let world = ManagerWorldStore(profileURL: fixture.base).url(for: fixture.careers[0].id)
        var changed = try Data(contentsOf: world); changed.append(Data("\n".utf8)); try changed.write(to: world, options: .atomic)
        XCTAssertThrowsError(try service.commitRecovery(candidate))
        XCTAssertEqual(try Data(contentsOf: world), changed)
        XCTAssertEqual(try Data(contentsOf: pointer(fixture.base)), damaged)
        XCTAssertEqual(try Data(contentsOf: journal(fixture.base, candidate.operationID)), journalBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: generation(fixture.base, candidate.operationID).path))
    }

    func testPreviewCASRejectsAddedOwnedDirectoryMembershipWithoutSwitching() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder), service = ManagerBackupStore(profileURL: fixture.base)
        let damaged = try corruptPointer(fixture.base), selected = try source(service, kind: .preserved, count: 2)
        let candidate = try service.prepareRecovery(sourceID: selected.id), addedID = UUID()
        let added = generation(fixture.base, addedID).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: added, withIntermediateDirectories: true)
        let before = try hashes(fixture.base.deletingLastPathComponent())
        XCTAssertThrowsError(try service.commitRecovery(candidate))
        XCTAssertEqual(try Data(contentsOf: pointer(fixture.base)), damaged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: added.path))
        XCTAssertEqual(try hashes(fixture.base.deletingLastPathComponent()), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: generation(fixture.base, candidate.operationID).path))
    }

    func testCancellationRemovesOnlyOwnUnstagedJournalAndNeverCommittedGeneration() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let profile = base(folder, "target"); _ = try create(profile)
        let service = ManagerBackupStore(profileURL: profile), before = try hashes(profile.deletingLastPathComponent())
        let candidate = try service.prepareRecovery(sourceID: "legacy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal(profile, candidate.operationID).path))
        XCTAssertEqual(try ManagerBackupStore.activeProfileURL(for: profile), profile)
        try service.discardRecovery(candidate)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal(profile, candidate.operationID).deletingLastPathComponent().path))
        XCTAssertEqual(try hashes(profile.deletingLastPathComponent()), before)
        XCTAssertThrowsError(try service.commitRecovery(candidate))
        let next = try service.prepareRecovery(sourceID: "legacy"), summary = try service.commitRecovery(next)
        let activeBefore = try hashes(profile.deletingLastPathComponent())
        XCTAssertThrowsError(try service.discardRecovery(next))
        XCTAssertEqual(try ManagerBackupStore.activeProfileURL(for: profile), summary.activeProfileURL)
        XCTAssertEqual(try hashes(profile.deletingLastPathComponent()), activeBefore)
    }

    func testStageFailureThenPointerBeforeWriteFailureResumeSameOperationWithoutDoubleCommit() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder), damaged = try corruptPointer(fixture.base)
        var stageFailure = true, pointerFailure = true, pointerAttempts = 0
        let service = ManagerBackupStore(profileURL: fixture.base, write: { data, url in
            if stageFailure, url.path.contains(".manager-generations-v1/"), url.lastPathComponent == "profiles-v1.json" {
                stageFailure = false; throw CocoaError(.fileWriteOutOfSpace)
            }
            try data.write(to: url, options: .atomic)
        }, pointerWrite: { data, url in
            pointerAttempts += 1
            if pointerFailure { pointerFailure = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        let selected = try source(service, kind: .preserved, count: 2), candidate = try service.prepareRecovery(sourceID: selected.id)
        let journalBytes = try Data(contentsOf: journal(fixture.base, candidate.operationID))
        XCTAssertThrowsError(try service.commitRecovery(candidate)); XCTAssertFalse(stageFailure)
        XCTAssertEqual(pointerAttempts, 0); XCTAssertEqual(try Data(contentsOf: pointer(fixture.base)), damaged)
        XCTAssertThrowsError(try service.discardRecovery(candidate))
        let afterStage = try service.prepareRecovery(sourceID: "recovery:" + candidate.operationID.uuidString)
        XCTAssertEqual(afterStage.operationID, candidate.operationID); XCTAssertEqual(afterStage.archiveDigest, candidate.archiveDigest)
        XCTAssertThrowsError(try service.commitRecovery(afterStage)); XCTAssertEqual(pointerAttempts, 1)
        XCTAssertEqual(try Data(contentsOf: pointer(fixture.base)), damaged)
        XCTAssertEqual(try object(seal(fixture.base))["phase"] as? String, "prepared")
        let recreated = ManagerBackupStore(profileURL: fixture.base, pointerWrite: { data, url in
            pointerAttempts += 1; try data.write(to: url, options: .atomic)
        })
        let resumed = try recreated.prepareRecovery(sourceID: "recovery:" + candidate.operationID.uuidString)
        XCTAssertEqual(resumed.operationID, candidate.operationID); XCTAssertEqual(resumed.archiveDigest, candidate.archiveDigest)
        let summary = try recreated.commitRecovery(resumed), beforeReplay = try hashes(fixture.base.deletingLastPathComponent())
        XCTAssertEqual(pointerAttempts, 2); XCTAssertEqual(try workspaceFiles(summary.activeProfileURL), fixture.original)
        XCTAssertEqual(try recreated.commitRecovery(resumed), summary); XCTAssertEqual(pointerAttempts, 2)
        XCTAssertEqual(try hashes(fixture.base.deletingLastPathComponent()), beforeReplay)
        XCTAssertEqual(try Data(contentsOf: journal(fixture.base, candidate.operationID)), journalBytes)
    }

    func testPointerWriteThenThrowIsReadBackAndRetryDoesNotSwitchAgain() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder); try corruptPointer(fixture.base)
        var pointerWrites = 0
        let service = ManagerBackupStore(profileURL: fixture.base, pointerWrite: { data, url in
            pointerWrites += 1; try data.write(to: url, options: .atomic); throw CocoaError(.fileWriteUnknown)
        })
        let selected = try source(service, kind: .preserved, count: 2), candidate = try service.prepareRecovery(sourceID: selected.id)
        let summary = try service.commitRecovery(candidate), before = try hashes(fixture.base.deletingLastPathComponent())
        XCTAssertEqual(pointerWrites, 1); XCTAssertEqual(try workspaceFiles(summary.activeProfileURL), fixture.original)
        XCTAssertEqual(try object(pointer(fixture.base))["operationID"] as? String, candidate.operationID.uuidString)
        XCTAssertEqual(try object(seal(fixture.base))["phase"] as? String, "activated")
        XCTAssertEqual(try service.commitRecovery(candidate), summary); XCTAssertEqual(pointerWrites, 1)
        XCTAssertEqual(try hashes(fixture.base.deletingLastPathComponent()), before)
    }

    func testPreparedAcknowledgementFailureAfterPointerResumesSameJournalWithoutRewritingPointer() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder); try corruptPointer(fixture.base)
        var failAcknowledgement = true, pointerWrites = 0
        let service = ManagerBackupStore(profileURL: fixture.base, write: { data, url in
            if failAcknowledgement, url.lastPathComponent.hasSuffix(".activation-v1.json"),
               let value = try JSONSerialization.jsonObject(with: data) as? [String: Any], value["phase"] as? String == "activated" {
                failAcknowledgement = false; throw CocoaError(.fileWriteOutOfSpace)
            }
            try data.write(to: url, options: .atomic)
        }, pointerWrite: { data, url in
            pointerWrites += 1; try data.write(to: url, options: .atomic)
        })
        let selected = try source(service, kind: .preserved, count: 2), candidate = try service.prepareRecovery(sourceID: selected.id)
        let journalBytes = try Data(contentsOf: journal(fixture.base, candidate.operationID))
        XCTAssertThrowsError(try service.commitRecovery(candidate)); XCTAssertFalse(failAcknowledgement); XCTAssertEqual(pointerWrites, 1)
        let committedPointer = try Data(contentsOf: pointer(fixture.base))
        XCTAssertEqual(try ManagerBackupStore.activeProfileURL(for: fixture.base), generation(fixture.base, candidate.operationID))
        XCTAssertEqual(try object(seal(fixture.base))["phase"] as? String, "prepared")
        let recreated = ManagerBackupStore(profileURL: fixture.base, pointerWrite: { data, url in
            pointerWrites += 1; try data.write(to: url, options: .atomic)
        })
        let interrupted = try source(recreated, kind: .interruptedRecovery, count: 2)
        XCTAssertEqual(interrupted.id, "recovery:" + candidate.operationID.uuidString)
        let resumed = try recreated.prepareRecovery(sourceID: interrupted.id)
        XCTAssertEqual(resumed.operationID, candidate.operationID)
        let summary = try recreated.commitRecovery(resumed)
        XCTAssertEqual(pointerWrites, 1); XCTAssertEqual(try Data(contentsOf: pointer(fixture.base)), committedPointer)
        XCTAssertEqual(try object(seal(fixture.base))["phase"] as? String, "activated")
        XCTAssertEqual(try Data(contentsOf: journal(fixture.base, candidate.operationID)), journalBytes)
        XCTAssertEqual(try workspaceFiles(summary.activeProfileURL), fixture.original)
    }

    func testOldGenerationWritesAreStaleWhileProgressedRecoveryGenerationCanBeSelectedAgain() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try activated(folder), oldProfiles = ManagerCareerStore(url: fixture.activeProfile)
        let oldWorlds = ManagerWorldStore(profileURL: fixture.activeProfile), oldWorld = try XCTUnwrap(oldWorlds.load(for: fixture.careers[0]))
        try corruptPointer(fixture.base)
        let service = ManagerBackupStore(profileURL: fixture.base), selected = try source(service, kind: .preserved, count: 2)
        let candidate = try service.prepareRecovery(sourceID: selected.id), first = try service.commitRecovery(candidate)
        let firstJournal = try Data(contentsOf: journal(fixture.base, candidate.operationID))
        var draft = ManagerDraft(); draft.name = "다른감독"; draft.teamID = "pro-stars"
        assertStale(try oldProfiles.load()); assertStale(try oldProfiles.create(draft))
        assertStale(try oldWorlds.load(for: fixture.careers[0])); assertStale(try oldWorlds.open(for: fixture.careers[0]))
        assertStale(try oldWorlds.commit(oldWorld, for: fixture.careers[0], expectedRevision: oldWorld.revision))
        let worlds = ManagerWorldStore(profileURL: first.activeProfileURL)
        var progressed = try XCTUnwrap(worlds.load(for: fixture.careers[0])), originalRevision = progressed.revision
        progressed.gameDate = "2026-04-03"; progressed.revision += 1
        try worlds.commit(progressed, for: fixture.careers[0], expectedRevision: originalRevision)
        let expected = try workspaceFiles(first.activeProfileURL), inventory = try service.recoveryInventory()
        let generationID = "generation:" + candidate.operationID.uuidString
        let nextSource = try XCTUnwrap(inventory.sources.first { $0.id == generationID })
        XCTAssertEqual(nextSource.summary.profileCount, 2)
        XCTAssertEqual(nextSource.summary.careers.first { $0.id == fixture.careers[0].id }?.gameDate, progressed.gameDate)
        let next = try service.prepareRecovery(sourceID: generationID), second = try service.commitRecovery(next)
        XCTAssertNotEqual(second.activeProfileURL, first.activeProfileURL)
        XCTAssertEqual(try workspaceFiles(second.activeProfileURL), expected)
        XCTAssertEqual(try workspaceFiles(first.activeProfileURL), expected)
        XCTAssertEqual(try Data(contentsOf: journal(fixture.base, candidate.operationID)), firstJournal)
        assertStale(try ManagerCareerStore(url: first.activeProfileURL).load())
        XCTAssertEqual(try ManagerBackupStore(profileURL: fixture.base).currentSummary(), second)
    }
}
