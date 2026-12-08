import CryptoKit
import XCTest
@testable import BM

@MainActor final class ManagerSpectatorPerformanceTests: XCTestCase {
    override func setUpWithError() throws {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", args.contains("-app-entry-verification"),
              let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil, args.contains("empty") else {
            throw XCTSkip("새 UUID empty QA 호스트가 필요합니다.")
        }
        let proof = XCTAttachment(string: "QA host: dev.bm.career.performanceqa\n-app-entry-verification\n-entry-session " + args[index + 1] + "\n-entry-scenario empty")
        proof.name = "isolated-host-arguments"; proof.lifetime = .keepAlways; add(proof)
    }

    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private func sha(_ value: Data) -> String { SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined() }
    private func attach(_ value: Data, _ name: String) {
        let proof = XCTAttachment(data: value, uniformTypeIdentifier: "public.json")
        proof.name = name; proof.lifetime = .keepAlways; add(proof)
    }

    /// One restored 145-game Debug sample, not a new full-season or device benchmark.
    func testLateSeasonPresentedPAReadOnlyRetryAndBackupKeepHistoricalProgress() throws {
        executionTimeAllowance = 600
        let relative = try XCTUnwrap(ProcessInfo.processInfo.environment["BM_MANAGER_SPECTATOR_ARCHIVE_B"])
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { throw ManagerMatchError.invalidRecord }
        let archive = try Data(contentsOf: FileManager.default.temporaryDirectory.appendingPathComponent(relative))
        XCTAssertEqual(sha(archive), "578f03a996eaf9d38a1f3ab9f6b27bac056d7d812b31e7f8bd30ed106da9e260")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manager-spectator-performance-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var timings: [String: [Double]] = [:]
        func measured<T>(_ key: String, _ action: () throws -> T) rethrows -> T {
            let started = ProcessInfo.processInfo.systemUptime
            defer { timings[key, default: []].append(ProcessInfo.processInfo.systemUptime - started) }
            return try action()
        }
        let base = folder.appendingPathComponent("profiles.json"), service = ManagerBackupStore(profileURL: base)
        let preview = try service.prepareImport(archive)
        let restored = try service.commit(preview)
        let career = try XCTUnwrap(ManagerCareerStore(url: restored.activeProfileURL).load().first)
        let store = ManagerWorldStore(profileURL: restored.activeProfileURL)
        let before = try XCTUnwrap(store.load(for: career)), oldGame = try XCTUnwrap(before.play?.activeMatch?.game)
        XCTAssertEqual(before.play?.completedFixtureIDs().count, 145)
        let bytesBefore = try Data(contentsOf: store.url(for: career.id))
        for _ in 0..<3 {
            XCTAssertEqual(try measured("load") { try store.load(for: career) }, before)
        }
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytesBefore)
        let commandID = try XCTUnwrap(UUID(uuidString: "A30EC295-80FE-4FC6-BA0E-E93D74A5CF90"))
        let command = ManagerAdvanceMatchCommand(id: commandID, expectedRevision: before.revision,
            expectedGameDate: before.gameDate, fixtureID: oldGame.fixture.id, expectedEventCount: oldGame.events.count)
        ManagerSpectatorPhaseTrace.begin()
        let saved: ManagerWorld
        do {
            saved = try measured("presentedPA") { try store.advancePlateAppearance(command, for: career) }
        } catch {
            _ = ManagerSpectatorPhaseTrace.end()
            throw error
        }
        let phases = ManagerSpectatorPhaseTrace.end()
        XCTAssertEqual(phases["command"]?.count, 1)
        XCTAssertEqual(phases["worldValidation"]?.count, 1)
        XCTAssertEqual(phases["atomicWorldWrite"]?.count, 1)
        let game = try XCTUnwrap(saved.play?.activeMatch?.game), event = try XCTUnwrap(game.events.last)
        XCTAssertEqual(game.events.count, oldGame.events.count + 1); XCTAssertNotNil(event.presentation)
        var expected = oldGame; try ManagerMatchEngine.advancePlateAppearance(&expected)
        var compact = game; compact.events = compact.events.map { value in var value = value; value.presentation = nil; return value }
        XCTAssertEqual(compact, expected)
        XCTAssertEqual(saved.players, before.players); XCTAssertEqual(saved.training, before.training)
        XCTAssertEqual(saved.gameDate, before.gameDate); XCTAssertEqual(saved.fixtures, before.fixtures)
        XCTAssertEqual(saved.play?.matches.filter { $0.completedRevision != nil }, before.play?.matches.filter { $0.completedRevision != nil })
        XCTAssertEqual(saved.play?.nextStarters, before.play?.nextStarters)
        XCTAssertEqual(saved.revision, before.revision + 1)
        let bytesAfter = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(try measured("sameIntentRetry") { try store.advancePlateAppearance(command, for: career) }, saved)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytesAfter)
        let newArchive = try measured("export") { try service.exportData() }
        let destination = ManagerBackupStore(profileURL: folder.appendingPathComponent("restored.json"))
        let imported = try destination.commit(destination.prepareImport(newArchive))
        XCTAssertEqual(try ManagerWorldStore(profileURL: imported.activeProfileURL).load(for: career), saved)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytesAfter)
        let report: [String: Any] = ["archiveSHA256": sha(archive), "fixtureID": game.fixture.id.uuidString,
            "ownerID": career.id.uuidString, "completedFixtures": 145, "inputWorldBytes": bytesBefore.count,
            "outputWorldBytes": bytesAfter.count, "increaseBytes": bytesAfter.count - bytesBefore.count,
            "eventPresentationBytes": try encoded(event.presentation).count, "beforeEvents": oldGame.events.count,
            "afterEvents": game.events.count, "beforeRNG": String(oldGame.rngState), "afterRNG": String(game.rngState),
            "beforeRevision": before.revision, "afterRevision": saved.revision, "gameDate": saved.gameDate,
            "beforeWorldSHA256": sha(bytesBefore), "savedWorldSHA256": sha(bytesAfter),
            "typedCompactEqual": compact == expected, "historyEqual": saved.play?.matches.filter { $0.completedRevision != nil } == before.play?.matches.filter { $0.completedRevision != nil },
            "timingsSeconds": timings, "stageSeconds": phases, "commandID": commandID.uuidString]
        attach(try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), "manager-spectator-late-season-metrics")
        attach(try encoded(event), "manager-spectator-late-season-actual-event")
    }
}
