import XCTest
@testable import BM

@MainActor final class ManagerWorldTests: XCTestCase {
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

    private func profile(_ team: String = "pro-stars", id: UUID = UUID(), date: String = "2026-04-01") -> ManagerCareer {
        ManagerCareer(id: id, name: "한지훈", teamID: team, leagueID: "domestic-first", startDate: "2026-04-01", gameDate: date)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("manager-world-unit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testApprovedPopulationAndScheduleForEveryControlledClub() throws {
        for team in ManagerCareerStore.teamIDs {
            let career = profile(team)
            let world = try ManagerWorldGeneration.make(for: career)
            XCTAssertEqual(world.players.count, 260); XCTAssertEqual(world.clubs.count, 10)
            XCTAssertEqual(world.fixtures.count, 150); XCTAssertEqual(world.controlledFixtures.count, 30)
            XCTAssertEqual(world.controlledFixtures.first?.date, "2026-04-01")
            XCTAssertEqual(world.controlledFixtures.last?.date, "2026-09-22")
            XCTAssertEqual(world.revision, 0); XCTAssertEqual(world.gameDate, career.gameDate)
            for club in world.clubs {
                let roster = world.roster(club.id)
                XCTAssertEqual(roster.count, 26)
                XCTAssertEqual(roster.filter { $0.role == .pitcher }.count, 12)
                XCTAssertEqual(roster.filter { $0.role == .batter }.count, 14)
                let games = world.fixtures.filter { $0.includes(club.id) }
                XCTAssertEqual(games.filter { $0.homeID == club.id }.count, 15)
                XCTAssertEqual(games.filter { $0.awayID == club.id }.count, 15)
                let opponents = world.rules.teamIDs.filter { $0 != club.id }
                let counts = opponents.map { opponent in games.filter { $0.includes(opponent) }.count }
                XCTAssertEqual(counts.sorted(), [3,3,3,3,3,3,4,4,4])
                for opponent in opponents {
                    let pair = games.filter { $0.includes(opponent) }
                    XCTAssertLessThanOrEqual(abs(pair.filter { $0.homeID == club.id }.count - pair.filter { $0.awayID == club.id }.count), 1)
                }
            }
            for round in 1...30 {
                let games = world.fixtures.filter { $0.round == round }
                XCTAssertEqual(games.count, 5)
                XCTAssertEqual(Set(games.flatMap { [$0.homeID, $0.awayID] }).count, 10)
            }
        }
    }

    func testDeterministicRetryAndIndependentPermanentIDsWithoutGlobalRNG() throws {
        let career = profile()
        let first = try ManagerWorldGeneration.make(for: career)
        XCTAssertEqual(first, try ManagerWorldGeneration.make(for: career))
        let second = try ManagerWorldGeneration.make(for: profile())
        XCTAssertNotEqual(first.id, second.id); XCTAssertNotEqual(first.seed, second.seed)
        XCTAssertTrue(Set(first.players.map(\.id)).isDisjoint(with: Set(second.players.map(\.id))))
        XCTAssertTrue(Set(first.fixtures.map(\.id)).isDisjoint(with: Set(second.fixtures.map(\.id))))
        XCTAssertEqual(Set(first.players.map(\.id)).count, 260)
        XCTAssertTrue(first.players.allSatisfy { $0.abilities.values.allSatisfy { $0.isFinite && (0...100).contains($0) } })
    }

    func testFirstConnectionWritesOnceAndPreservesV1ProfilesAndOtherWorld() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let profileURL = directory.appendingPathComponent("profiles-v1.json")
        let profiles = ManagerCareerStore(url: profileURL)
        var draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = "pro-stars"
        let first = try profiles.create(draft)
        draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = "pro-gears"
        let second = try profiles.create(draft)
        let baseline = try Data(contentsOf: profileURL)
        var writes = 0
        let store = ManagerWorldStore(profileURL: profileURL, write: { data, url in writes += 1; try data.write(to: url, options: .atomic) })
        XCTAssertNil(try store.load(for: first)); XCTAssertEqual(writes, 0)
        let a = try store.open(for: first)
        let firstBytes = try Data(contentsOf: store.url(for: first.id))
        XCTAssertEqual(try store.open(for: first), a); XCTAssertEqual(writes, 1)
        let b = try store.open(for: second)
        XCTAssertEqual(writes, 2); XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(try Data(contentsOf: store.url(for: first.id)), firstBytes)
        XCTAssertEqual(try Data(contentsOf: profileURL), baseline)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profileURL).load(for: first), a)
        let evidence = XCTAttachment(string: "manager=\(first.id)\nworld=\(a.id)\nseed=\(a.seed)\nplayers=\(a.players.count)\nfixtures=\(a.fixtures.count)\nrevision=\(a.revision)\ndate=\(a.gameDate)")
        evidence.name = "saved-world-identity"; evidence.lifetime = .keepAlways; add(evidence)
    }

    func testFailedInitialWriteThenRetryUsesSameWorldWithoutTouchingProfile() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("profiles.json")
        let old = Data("preserved profile bytes".utf8); try old.write(to: file)
        let career = profile(); var fail = true
        let store = ManagerWorldStore(profileURL: file, write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        XCTAssertThrowsError(try store.open(for: career))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: career.id).path))
        let world = try store.open(for: career)
        XCTAssertEqual(world, try ManagerWorldGeneration.make(for: career))
        XCTAssertEqual(try Data(contentsOf: file), old)
    }

    func testUncertainCommittedInitialWriteRetriesByReadingWithoutSecondWrite() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(); var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
            throw CocoaError(.fileWriteUnknown)
        })
        XCTAssertThrowsError(try store.open(for: career))
        let bytes = try Data(contentsOf: store.url(for: career.id))
        let reopened = try store.open(for: career)
        XCTAssertEqual(writes, 1); XCTAssertEqual(reopened, try ManagerWorldGeneration.make(for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testCorruptionVersionOwnerAndReferentialFailuresDoNotRegenerate() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(); let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        _ = try store.open(for: career)
        let original = try Data(contentsOf: store.url(for: career.id))
        var version = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any]); version["version"] = 99
        var owner = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any]); owner["managerID"] = UUID().uuidString
        var missing = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any]); missing["fixtures"] = []
        for bytes in [Data("broken world".utf8), try JSONSerialization.data(withJSONObject: version),
                      try JSONSerialization.data(withJSONObject: owner), try JSONSerialization.data(withJSONObject: missing)] {
            try bytes.write(to: store.url(for: career.id), options: .atomic)
            XCTAssertThrowsError(try store.open(for: career))
            XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        }
    }

    func testRevisionAtomicFailureAndWorldDateAreAuthoritativeOnDisk() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(); let file = directory.appendingPathComponent("profiles.json")
        let profiles = Data("legacy profile checkpoint".utf8); try profiles.write(to: file)
        let store = ManagerWorldStore(profileURL: file)
        let world = try store.open(for: career), old = try Data(contentsOf: store.url(for: career.id))
        var update = world; update.revision = 1; update.gameDate = "2026-04-07"
        update.players[0].abilities.control = 82; update.players[0].fatigue = 4
        let failing = ManagerWorldStore(profileURL: file, write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        XCTAssertThrowsError(try failing.commit(update, for: career, expectedRevision: 0))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), old)
        try store.commit(update, for: career, expectedRevision: 0)
        XCTAssertThrowsError(try store.commit(update, for: career, expectedRevision: 0))
        XCTAssertEqual(try store.open(for: career), update)
        XCTAssertEqual(update.players.map(\.id), world.players.map(\.id))
        XCTAssertEqual(update.players.map(\.birthDate), world.players.map(\.birthDate))
        XCTAssertEqual(update.fixtures, world.fixtures)
        XCTAssertEqual(try Data(contentsOf: file), profiles)
        XCTAssertEqual(try store.load(for: career)?.gameDate, "2026-04-07")
    }

    func testAdvancedLegacyProfileDoesNotInventPastGamesOrWriteWorld() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(date: "2026-04-07")
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        XCTAssertThrowsError(try store.open(for: career))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
    }

    func testInvalidPlayerAndDuplicateFixtureFailValidation() throws {
        let career = profile(); let world = try ManagerWorldGeneration.make(for: career)
        var duplicate = world; duplicate.players[1] = duplicate.players[0]
        XCTAssertThrowsError(try duplicate.validate(for: career))
        var reference = world; reference.clubs[0].playerIDs.removeLast()
        XCTAssertThrowsError(try reference.validate(for: career))
        var repeated = world; repeated.clubs[0].playerIDs.append(repeated.clubs[0].playerIDs[0])
        XCTAssertThrowsError(try repeated.validate(for: career))
        var fixture = world; fixture.fixtures[1] = fixture.fixtures[0]
        XCTAssertThrowsError(try fixture.validate(for: career))
        var number = world; number.players[0].abilities.control = .nan
        XCTAssertThrowsError(try number.validate(for: career))
    }
}
