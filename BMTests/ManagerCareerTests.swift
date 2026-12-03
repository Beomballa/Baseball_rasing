import XCTest
import SwiftData
@testable import BM

@MainActor final class ManagerCareerTests: XCTestCase {
    override func setUpWithError() throws {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", args.contains("-app-entry-verification"),
              let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil, args.contains("empty") else {
            throw XCTSkip("새 UUID empty entry QA 호스트가 필요합니다.")
        }
        let evidence = XCTAttachment(string: "QA host: dev.bm.career.performanceqa\n-app-entry-verification\n-entry-session " + args[index + 1] + "\n-entry-scenario empty")
        evidence.name = "isolated-host-arguments"; evidence.lifetime = .keepAlways; add(evidence)
    }

    private func draft(_ name: String = "한지훈", team: String = "pro-stars") -> ManagerDraft {
        var value = ManagerDraft(); value.name = name; value.teamID = team; return value
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("manager-unit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testDomesticTenAndFixedStartDateValidateBeforeAnyWrite() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertEqual(ManagerCareerStore.teamIDs.count, 10)
        XCTAssertEqual(Set(ManagerCareerStore.teamIDs).count, 10)
        for team in ManagerCareerStore.teamIDs {
            let store = ManagerCareerStore(url: directory.appendingPathComponent(team + ".json"))
            XCTAssertTrue(try store.load().isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
            let value = try store.create(draft("  한지훈  ", team: team))
            XCTAssertEqual(value.name, "한지훈"); XCTAssertEqual(value.teamID, team)
            XCTAssertEqual(value.leagueID, "domestic-first")
            XCTAssertEqual(value.startDate, "2026-04-01"); XCTAssertEqual(value.gameDate, value.startDate)
            XCTAssertNotNil(ClubIdentity.resolve(teamID: value.teamID))
        }
        let invalid = ManagerCareerStore(url: directory.appendingPathComponent("invalid.json"))
        for team in ["jp-pro-0", "us-pro-0", "kbo-3", "", "pro-unknown"] {
            XCTAssertThrowsError(try invalid.create(draft(team: team)))
        }
        for name in ["", "    ", String(repeating: "가", count: 13), "가\n나"] {
            XCTAssertThrowsError(try invalid.create(draft(name)))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: invalid.url.path))
    }

    func testTwoCareersAllowSameNameAndRepeatedConfirmationWithoutThirdOrOverwrite() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = ManagerCareerStore(url: directory.appendingPathComponent("profiles.json"))
        let first = draft(), second = draft(team: "pro-gears")
        let a = try store.create(first), b = try store.create(second)
        XCTAssertNotEqual(a.id, b.id); XCTAssertEqual(a.name, b.name)
        let before = try Data(contentsOf: store.url)
        XCTAssertEqual(try store.create(first), a)
        XCTAssertThrowsError(try store.create(draft("세번째")))
        var conflict = first; conflict.teamID = "pro-crowns"
        XCTAssertThrowsError(try store.create(conflict))
        XCTAssertEqual(try Data(contentsOf: store.url), before)
        let reopened = ManagerCareerStore(url: store.url)
        XCTAssertEqual(try reopened.load(), [a, b])
    }

    func testSaveFailurePreservesExistingProfileThenSameDraftRetryCommitsOnce() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("profiles.json")
        let initial = ManagerCareerStore(url: url)
        let existing = try initial.create(draft())
        let before = try Data(contentsOf: url)
        var fail = true
        let store = ManagerCareerStore(url: url, write: { data, target in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: target, options: .atomic)
        })
        let pending = draft("재시도", team: "pro-crowns")
        XCTAssertThrowsError(try store.create(pending))
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try store.load(), [existing])
        let created = try store.create(pending)
        XCTAssertEqual(created.id, pending.id)
        XCTAssertEqual(try store.create(pending), created)
        XCTAssertEqual(try ManagerCareerStore(url: url).load(), [existing, created])
    }

    func testUncertainCommittedWriteCanBeRetriedWithoutRewritingOrDuplicating() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("profiles.json")
        var writes = 0
        let store = ManagerCareerStore(url: url, write: { data, target in
            writes += 1
            try data.write(to: target, options: .atomic)
            throw CocoaError(.fileWriteUnknown)
        })
        let pending = draft()
        XCTAssertThrowsError(try store.create(pending))
        XCTAssertEqual(try store.create(pending).id, pending.id)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(try store.load().count, 1)
    }

    func testUnreadableOrInvalidManagerFileNeverBecomesEmptyAndIsNotOverwritten() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("profiles.json")
        let store = ManagerCareerStore(url: url)
        let career = try store.create(draft())
        let valid = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var future = valid; future["version"] = 2
        let entries = valid["careers"] as! [[String: Any]]
        var duplicate = valid; duplicate["careers"] = entries + entries
        for bytes in [Data("broken".utf8), try JSONSerialization.data(withJSONObject: future), try JSONSerialization.data(withJSONObject: duplicate)] {
            try bytes.write(to: url, options: .atomic)
            XCTAssertThrowsError(try store.load())
            XCTAssertThrowsError(try store.create(draft("추가")))
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        let directoryStore = ManagerCareerStore(url: directory)
        XCTAssertThrowsError(try directoryStore.load())
        XCTAssertThrowsError(try directoryStore.create(draft()))
        XCTAssertEqual(career.startDate, ManagerCareerStore.initialDate)
    }

    func testReopenPreservesProgressDateAndPlayerStoreAfterManagerCommands() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let playerURL = directory.appendingPathComponent("Career.store")
        let playerStore = try CareerStore.makeContainer(url: playerURL)
        let schools = try SchoolCatalog.load()
        var playerDraft = PlayerDraft(); playerDraft.name = "PreservedBat"; playerDraft.schoolID = schools[0].id
        let player = try CareerStore.create(playerDraft, schools: schools, in: playerStore.mainContext)
        let id = player.id, date = player.gameDate, fatigue = player.fatigue
        let url = directory.appendingPathComponent("profiles.json"), pending = draft()
        let store = ManagerCareerStore(url: url)
        _ = try store.create(pending)
        var file = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var careers = file["careers"] as! [[String: Any]]; careers[0]["gameDate"] = "2027-05-02"; file["careers"] = careers
        try JSONSerialization.data(withJSONObject: file, options: [.sortedKeys]).write(to: url, options: .atomic)
        let before = try Data(contentsOf: url)
        let repeated = try ManagerCareerStore(url: url).create(pending)
        XCTAssertEqual(repeated.gameDate, "2027-05-02"); XCTAssertEqual(repeated.startDate, "2026-04-01")
        XCTAssertEqual(try Data(contentsOf: url), before)
        let reopened = try CareerStore.makeContainer(url: playerURL)
        try withExtendedLifetime(reopened) {
            let rows = try reopened.mainContext.fetch(FetchDescriptor<CareerPlayer>())
            XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows[0].id, id)
            XCTAssertEqual(rows[0].gameDate, date); XCTAssertEqual(rows[0].fatigue, fatigue)
        }
    }
}
