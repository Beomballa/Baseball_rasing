import CryptoKit
import XCTest
@testable import BM

/// Common old-API harness: the public baseline generates real history; the candidate reuses its exact archives.
@MainActor final class ManagerPitchingPerformanceTests: XCTestCase {
    private struct Report: Codable {
        let version: Int
        let archiveASHA256: String
        let archiveBSHA256: String
        let initialDateWorldSHA256: String
        let dateResultWorldSHA256: String
        let initialHalfWorldSHA256: String
        let halfResultWorldSHA256: String
        let dateCommand: ManagerAdvanceDateCommand
        let halfCommand: ManagerAdvanceMatchCommand
        let completedFixtures: Int
        let trainingDaysBeforeDate: Int
        let worldBytes: Int
        let beforeEventCount: Int
        let afterEventCount: Int
        let beforeRNG: UInt64
        let afterRNG: UInt64
        let timingsSeconds: [String: [Double]]
    }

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

    private func id(_ label: String) -> UUID { ManagerWorldGeneration.identity("manager-pitching-performance-v1/" + label) }
    private func folder() throws -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent("manager-pitching-performance-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
        return value
    }
    private func career(at base: URL) throws -> ManagerCareer {
        var draft = ManagerDraft(id: id("career")); draft.name = "후반저장검증"; draft.teamID = "pro-stars"
        return try ManagerCareerStore(url: base).create(draft)
    }
    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private func worldHash(_ world: ManagerWorld) throws -> String {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded(world)) as? [String: Any])
        if var play = object["play"] as? [String: Any], var matches = play["matches"] as? [[String: Any]] {
            for matchIndex in matches.indices {
                guard var decisions = matches[matchIndex]["clubAIDecisions"] as? [[String: Any]] else { continue }
                for decisionIndex in decisions.indices {
                    // Codable represents UUID-keyed dictionaries as alternating key/value arrays.
                    // Only this dictionary is unordered; event, receipt, lineup and day arrays keep their order.
                    let pairs = try XCTUnwrap(decisions[decisionIndex]["battingValues"] as? [Any])
                    guard pairs.count.isMultiple(of: 2) else { throw ManagerMatchError.invalidRecord }
                    var values: [String: Any] = [:]
                    for pairIndex in stride(from: 0, to: pairs.count, by: 2) {
                        let key = try XCTUnwrap(pairs[pairIndex] as? String)
                        let number = try XCTUnwrap(pairs[pairIndex + 1] as? NSNumber)
                        guard UUID(uuidString: key) != nil, values[key] == nil, number.doubleValue.isFinite else {
                            throw ManagerMatchError.invalidRecord
                        }
                        values[key] = number
                    }
                    decisions[decisionIndex]["battingValues"] = values
                }
                matches[matchIndex]["clubAIDecisions"] = decisions
            }
            play["matches"] = matches; object["play"] = play
        }
        return hash(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
    }
    private func attachment(_ data: Data, name: String) {
        let value = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        value.name = name; value.lifetime = .keepAlways; add(value)
    }
    private func measured<T>(_ key: String, timings: inout [String: [Double]], _ action: () throws -> T) rethrows -> T {
        let start = ProcessInfo.processInfo.systemUptime
        defer { timings[key, default: []].append(ProcessInfo.processInfo.systemUptime - start) }
        return try action()
    }
    private func halfCommand(_ world: ManagerWorld, label: String) throws -> ManagerAdvanceMatchCommand {
        let game = try XCTUnwrap(world.play?.activeMatch?.game)
        return ManagerAdvanceMatchCommand(id: id(label), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: game.fixture.id, expectedEventCount: game.events.count)
    }
    private func start(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let fixture = try XCTUnwrap(world.nextFixture), lineup = ManagerLineupRules.suggest(in: world)
        let starter = try XCTUnwrap(world.nextRotationStarter(in: lineup, teamID: career.teamID))
        let confirmation = ManagerConfirmLineupCommand(id: id("confirm/\(fixture.round)"), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: starter)
        let ready = try store.confirmFixture(confirmation, for: career)
        return try store.startMatch(ManagerStartMatchCommand(id: id("start/\(fixture.round)"), expectedRevision: ready.revision,
            expectedGameDate: ready.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id), for: career)
    }
    private func finish(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        var current = world
        for index in 0..<20 {
            guard let game = current.play?.activeMatch?.game else { return current }
            let command = try halfCommand(current, label: "half/\(game.fixture.round)/\(index)")
            current = try store.advanceMatch(command, for: career)
        }
        throw ManagerMatchError.plateAppearanceLimit
    }
    private func readOnlyLoads(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer,
                               timings: inout [String: [Double]]) throws {
        let before = try Data(contentsOf: store.url(for: career.id))
        for _ in 0..<3 {
            let loaded = try measured("load", timings: &timings) { try XCTUnwrap(store.load(for: career)) }
            XCTAssertTrue(loaded == world, "재조회한 모든 저장 필드는 원래 세계와 같아야 합니다.")
            XCTAssertEqual(try worldHash(loaded), try worldHash(world))
        }
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), before)
    }

    func testGenerateLateSeasonArchivePairAndMeasureBaseline() throws {
        executionTimeAllowance = 1_800
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("profiles.json"), career = try career(at: base)
        let store = ManagerWorldStore(profileURL: base)
        var world = try store.open(for: career), stage = "adopt", timings: [String: [Double]] = [:]
        let started = ProcessInfo.processInfo.systemUptime
        do {
            world = try store.saveTrainingPlan(ManagerSaveTrainingPlanCommand(id: id("adopt"), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, plan: ManagerTrainingPlan(focus: .balanced), clubAI: .v1), for: career)
            for round in 1...29 {
                stage = "round\(round).start"
                world = try start(world, store: store, career: career)
                stage = "round\(round).finish"
                world = try finish(world, store: store, career: career)
                XCTAssertEqual(world.play?.completedFixtureIDs().count, round * 5)
                if round < 29 {
                    stage = "round\(round).date"
                    world = try store.advanceDate(ManagerAdvanceDateCommand(id: id("date/\(round)"), expectedRevision: world.revision,
                        expectedGameDate: world.gameDate, kind: .nextGameDate), for: career)
                }
                print("PITCHING_PERF_FIXTURE_PROGRESS round=\(round) completed=\(world.play?.completedFixtureIDs().count ?? -1) date=\(world.gameDate) elapsed=\(ProcessInfo.processInfo.systemUptime - started)")
            }
            stage = "archiveA"
            XCTAssertEqual(world.play?.completedFixtureIDs().count, 145); XCTAssertNil(world.play?.activeMatch)
            let worldA = world, archiveA = try ManagerBackupStore(profileURL: base).exportData()
            attachment(archiveA, name: "manager-pitching-performance-archive-A")
            let dateCommand = ManagerAdvanceDateCommand(id: id("date/29"), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, kind: .nextGameDate)
            stage = "measure.date"
            world = try measured("advanceDate", timings: &timings) { try store.advanceDate(dateCommand, for: career) }
            let dateResultSHA = try worldHash(world)
            XCTAssertEqual(world.gameDate, "2026-09-22")
            stage = "round30.start"
            world = try start(world, store: store, career: career)
            let worldB = world, gameB = try XCTUnwrap(worldB.play?.activeMatch?.game)
            let archiveB = try ManagerBackupStore(profileURL: base).exportData()
            attachment(archiveB, name: "manager-pitching-performance-archive-B")
            let inputWorldBytes = try encoded(worldB).count
            stage = "measure.load"
            try readOnlyLoads(worldB, store: store, career: career, timings: &timings)
            let command = try halfCommand(worldB, label: "measuredHalf/30")
            stage = "measure.advanceHalf"
            let advanced = try measured("advanceHalf", timings: &timings) { try store.advanceMatch(command, for: career) }
            let game = try XCTUnwrap(advanced.play?.activeMatch?.game)
            XCTAssertEqual(game.fixture, gameB.fixture); XCTAssertEqual(game.half, gameB.half + 1)
            XCTAssertEqual(advanced.players, worldB.players); XCTAssertEqual(advanced.training, worldB.training)
            XCTAssertEqual(advanced.play?.matches.filter { $0.completedRevision != nil }, worldB.play?.matches.filter { $0.completedRevision != nil })
            let report = Report(version: 2, archiveASHA256: hash(archiveA), archiveBSHA256: hash(archiveB),
                initialDateWorldSHA256: try worldHash(worldA), dateResultWorldSHA256: dateResultSHA,
                initialHalfWorldSHA256: try worldHash(worldB), halfResultWorldSHA256: try worldHash(advanced),
                dateCommand: dateCommand, halfCommand: command, completedFixtures: 145,
                trainingDaysBeforeDate: worldA.training?.days.count ?? -1, worldBytes: inputWorldBytes,
                beforeEventCount: gameB.events.count, afterEventCount: game.events.count,
                beforeRNG: gameB.rngState, afterRNG: game.rngState, timingsSeconds: timings)
            attachment(try encoded(report), name: "manager-pitching-performance-baseline-metrics")
        } catch {
            attachment(try encoded(world), name: "manager-pitching-performance-last-successful-world")
            let proof = XCTAttachment(string: "stage=\(stage)\nerror=\(String(reflecting: error))\nelapsed=\(ProcessInfo.processInfo.systemUptime - started)")
            proof.name = "manager-pitching-performance-failure"; proof.lifetime = .keepAlways; add(proof)
            throw error
        }
    }

    /// Only the three explicitly supplied new QA input files are read; no app/provider folder is enumerated.
    func testSameLateSeasonArchivesPreserveCommandsAndMeasureCandidate() throws {
        executionTimeAllowance = 600
        try measureImportedArchives(requireCanonicalBaseline: true)
    }

    /// Reuses the already generated real history; version 1 dictionary-encoding hashes are not comparison evidence.
    func testRestoredArchivesEstablishCanonicalBaseline() throws {
        executionTimeAllowance = 600
        try measureImportedArchives(requireCanonicalBaseline: false)
    }

    private func measureImportedArchives(requireCanonicalBaseline: Bool) throws {
        func input(_ name: String) throws -> Data {
            let path = try XCTUnwrap(ProcessInfo.processInfo.environment[name], "정확한 QA 입력 파일 경로가 필요합니다: " + name)
            // Installing a new QA build can relocate its data container while retaining these files.
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
                throw ManagerMatchError.invalidRecord
            }
            return try Data(contentsOf: FileManager.default.temporaryDirectory.appendingPathComponent(path))
        }
        let archiveA = try input("BM_MANAGER_PERF_ARCHIVE_A"), archiveB = try input("BM_MANAGER_PERF_ARCHIVE_B")
        let baseline = try JSONDecoder().decode(Report.self, from: input("BM_MANAGER_PERF_BASELINE_METRICS"))
        XCTAssertEqual(baseline.version, requireCanonicalBaseline ? 2 : 1)
        XCTAssertEqual(hash(archiveA), baseline.archiveASHA256)
        XCTAssertEqual(hash(archiveB), baseline.archiveBSHA256); XCTAssertEqual(baseline.completedFixtures, 145)
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        func restore(_ data: Data, label: String) throws -> (ManagerCareer, ManagerWorldStore, ManagerWorld) {
            let folder = directory.appendingPathComponent(label)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let base = folder.appendingPathComponent("profiles.json"), career = try career(at: base)
            let service = ManagerBackupStore(profileURL: base), summary = try service.commit(service.prepareImport(data))
            let store = ManagerWorldStore(profileURL: summary.activeProfileURL)
            let world = try XCTUnwrap(store.load(for: career))
            try world.validate(for: career)
            return (career, store, world)
        }
        var timings: [String: [Double]] = [:]
        let a = try restore(archiveA, label: "date")
        XCTAssertEqual(a.2.play?.completedFixtureIDs().count, baseline.completedFixtures)
        XCTAssertEqual(a.2.training?.days.count, baseline.trainingDaysBeforeDate)
        if requireCanonicalBaseline { XCTAssertEqual(try worldHash(a.2), baseline.initialDateWorldSHA256) }
        let dated = try measured("advanceDate", timings: &timings) { try a.1.advanceDate(baseline.dateCommand, for: a.0) }
        if requireCanonicalBaseline { XCTAssertEqual(try worldHash(dated), baseline.dateResultWorldSHA256) }
        XCTAssertEqual(dated.play?.matches, a.2.play?.matches)
        XCTAssertEqual(dated.play?.nextStarters, a.2.play?.nextStarters)
        XCTAssertEqual(dated.play.map { Array($0.receipts.prefix(a.2.play?.receipts.count ?? 0)) }, a.2.play?.receipts)
        XCTAssertEqual(dated.training.map { Array($0.days.prefix(a.2.training?.days.count ?? 0)) }, a.2.training?.days)
        let b = try restore(archiveB, label: "half")
        if requireCanonicalBaseline { XCTAssertEqual(try worldHash(b.2), baseline.initialHalfWorldSHA256) }
        XCTAssertEqual(try encoded(b.2).count, baseline.worldBytes)
        try readOnlyLoads(b.2, store: b.1, career: b.0, timings: &timings)
        let before = try XCTUnwrap(b.2.play?.activeMatch?.game)
        XCTAssertEqual(before.events.count, baseline.beforeEventCount); XCTAssertEqual(before.rngState, baseline.beforeRNG)
        let advanced = try measured("advanceHalf", timings: &timings) { try b.1.advanceMatch(baseline.halfCommand, for: b.0) }
        let after = try XCTUnwrap(advanced.play?.activeMatch?.game)
        if requireCanonicalBaseline { XCTAssertEqual(try worldHash(advanced), baseline.halfResultWorldSHA256) }
        XCTAssertEqual(after.events.count, baseline.afterEventCount); XCTAssertEqual(after.rngState, baseline.afterRNG)
        XCTAssertEqual(advanced.training, b.2.training); XCTAssertEqual(advanced.players, b.2.players)
        XCTAssertEqual(advanced.play?.matches.filter { $0.completedRevision != nil }, b.2.play?.matches.filter { $0.completedRevision != nil })
        let retryBytes = try Data(contentsOf: b.1.url(for: b.0.id))
        XCTAssertEqual(try b.1.advanceMatch(baseline.halfCommand, for: b.0), advanced)
        XCTAssertEqual(try Data(contentsOf: b.1.url(for: b.0.id)), retryBytes)
        let report = Report(version: 2, archiveASHA256: hash(archiveA), archiveBSHA256: hash(archiveB),
            initialDateWorldSHA256: try worldHash(a.2), dateResultWorldSHA256: try worldHash(dated),
            initialHalfWorldSHA256: try worldHash(b.2), halfResultWorldSHA256: try worldHash(advanced),
            dateCommand: baseline.dateCommand, halfCommand: baseline.halfCommand, completedFixtures: 145,
            trainingDaysBeforeDate: a.2.training?.days.count ?? -1, worldBytes: try encoded(b.2).count,
            beforeEventCount: before.events.count, afterEventCount: after.events.count,
            beforeRNG: before.rngState, afterRNG: after.rngState, timingsSeconds: timings)
        attachment(try encoded(report), name: requireCanonicalBaseline
            ? "manager-pitching-performance-candidate-metrics" : "manager-pitching-performance-canonical-baseline-metrics")
    }
}
