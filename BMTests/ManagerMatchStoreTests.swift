import XCTest
@testable import BM

@MainActor final class ManagerMatchStoreTests: XCTestCase {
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

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("manager-match-unit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func career() -> ManagerCareer {
        ManagerCareer(id: UUID(), name: "한지훈", teamID: "pro-stars", leagueID: "domestic-first",
                      startDate: "2026-04-01", gameDate: "2026-04-01")
    }
    private func prepared(_ store: ManagerWorldStore, career: ManagerCareer, starterIndex: Int = 0) throws -> ManagerWorld {
        let world = try store.open(for: career), lineup = ManagerLineupRules.suggest(in: world)
        let fixture = try XCTUnwrap(world.nextFixture)
        return try store.confirmFixture(ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[starterIndex]), for: career)
    }
    private func startCommand(_ world: ManagerWorld) throws -> ManagerStartMatchCommand {
        let fixture = try XCTUnwrap(world.nextFixture)
        let confirmation = try XCTUnwrap(world.preparation?.confirmations.first { $0.fixtureID == fixture.id })
        return ManagerStartMatchCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: fixture.id, confirmationID: confirmation.id)
    }
    private func advanceCommand(_ world: ManagerWorld) throws -> ManagerAdvanceMatchCommand {
        let match = try XCTUnwrap(world.play?.activeMatch)
        return ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: match.game.fixture.id, expectedEventCount: match.game.events.count)
    }
    private func dateCommand(_ world: ManagerWorld, kind: ManagerAdvanceDateKind) -> ManagerAdvanceDateCommand {
        ManagerAdvanceDateCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate, kind: kind)
    }
    private func finish(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        var current = world
        for _ in 0..<20 {
            guard current.play?.activeMatch != nil else { return current }
            do {
                current = try store.advanceMatch(advanceCommand(current), for: career)
            } catch let advanceError {
                let active = current.play?.activeMatch?.game
                let args = ProcessInfo.processInfo.arguments
                let session = args.firstIndex(of: "-entry-session").flatMap { index in
                    args.indices.contains(index + 1) ? args[index + 1] : nil
                } ?? "missing"
                let context = XCTAttachment(string: "session=\(session)\nmanager=\(career.id)\nworld=\(current.id)\nfixture=\(active?.fixture.id.uuidString ?? "missing")\nseed=\(active.map { String($0.seed) } ?? "missing")\nhalf=\(active.map { String($0.half) } ?? "missing")\neventCount=\(active.map { String($0.events.count) } ?? "missing")\nrevision=\(current.revision)\ndate=\(current.gameDate)\nerror=\(String(reflecting: advanceError))\ndescription=\(advanceError.localizedDescription)")
                context.name = "manager-finish-failure-context"; context.lifetime = .keepAlways; add(context)
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                do {
                    let snapshot = XCTAttachment(data: try encoder.encode(current), uniformTypeIdentifier: "public.json")
                    snapshot.name = "manager-finish-failure-world"; snapshot.lifetime = .keepAlways; add(snapshot)
                    if let active {
                        let game = XCTAttachment(data: try encoder.encode(active), uniformTypeIdentifier: "public.json")
                        game.name = "manager-finish-failure-active-game"; game.lifetime = .keepAlways; add(game)
                    }
                } catch {
                    let encoding = XCTAttachment(string: "Failure evidence encoding: \(String(reflecting: error))")
                    encoding.name = "manager-finish-failure-encoding"; encoding.lifetime = .keepAlways; add(encoding)
                }
                throw advanceError
            }
        }
        throw ManagerMatchError.plateAppearanceLimit
    }
    private func nextHalfCompletes(_ world: ManagerWorld) throws -> Bool {
        var game = try XCTUnwrap(world.play?.activeMatch?.game)
        let half = game.half
        for _ in 0..<2_000 {
            try ManagerMatchEngine.advancePlateAppearance(&game)
            if game.complete || game.half != half { return game.complete }
        }
        throw ManagerMatchError.plateAppearanceLimit
    }

    func testStartRequiresTodayAndMatchingExplicitConfirmationWithoutAutomaticPreparation() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let original = try store.open(for: career), fixture = try XCTUnwrap(original.nextFixture)
        let missing = ManagerStartMatchCommand(id: UUID(), expectedRevision: original.revision, expectedGameDate: original.gameDate,
            fixtureID: fixture.id, confirmationID: UUID())
        XCTAssertThrowsError(try store.startMatch(missing, for: career))
        XCTAssertNil(try store.load(for: career)?.play); XCTAssertNil(try store.load(for: career)?.preparation)
        let ready = try prepared(store, career: career)
        let valid = try startCommand(ready)
        let wrong = ManagerStartMatchCommand(id: UUID(), expectedRevision: ready.revision, expectedGameDate: ready.gameDate,
            fixtureID: ready.controlledFixtures[1].id, confirmationID: valid.confirmationID)
        XCTAssertThrowsError(try store.startMatch(wrong, for: career))
        let started = try store.startMatch(valid, for: career)
        XCTAssertEqual(started.play?.matches.count, 1); XCTAssertEqual(started.play?.activeMatch?.game.events.count, 0)
        XCTAssertEqual(started.play?.activeMatch?.confirmation?.id, valid.confirmationID)
        XCTAssertEqual(started.play?.adoptedAt, ready.gameDate)
    }

    func testFirstHalfIsOneAtomicWriteAndReadsPreserveSnapshotDateAndOtherGames() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var writes = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let ready = try prepared(store, career: career), start = try startCommand(ready)
        let started = try store.startMatch(start, for: career), beforeWrites = writes
        let next = try store.advanceMatch(advanceCommand(started), for: career)
        XCTAssertEqual(writes, beforeWrites + 1); XCTAssertEqual(next.revision, started.revision + 1)
        XCTAssertEqual(next.play?.activeMatch?.game.half, 1)
        XCTAssertEqual(next.play?.matches.count, 1); XCTAssertEqual(next.play?.nextStarters, [:])
        XCTAssertEqual(next.gameDate, started.gameDate); XCTAssertEqual(next.players, started.players)
        XCTAssertEqual(next.fixtures, started.fixtures); XCTAssertEqual(next.preparation, started.preparation)
        let bytes = try Data(contentsOf: store.url(for: career.id)), readWrites = writes
        XCTAssertEqual(try store.load(for: career), next); XCTAssertEqual(try store.open(for: career), next)
        XCTAssertEqual(writes, readWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let game = try XCTUnwrap(next.play?.activeMatch?.game)
        let evidence = XCTAttachment(string: "manager=\(career.id)\nfixture=\(game.fixture.id)\nconfirmation=\(start.confirmationID)\nseed=\(game.seed)\nstarter=\(next.play?.activeMatch?.confirmation?.starterID.uuidString ?? "")\nevents=\(game.events.count)\nrevision=\(next.revision)\ndate=\(next.gameDate)")
        evidence.name = "manager-half-identities"; evidence.lifetime = .keepAlways; add(evidence)
    }

    func testExactStartAndHalfRetriesReturnCurrentBeforeCASWhileChangedPayloadConflicts() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var writes = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let ready = try prepared(store, career: career), start = try startCommand(ready)
        let started = try store.startMatch(start, for: career), half = try advanceCommand(started)
        let current = try store.advanceMatch(half, for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id)), oldWrites = writes
        XCTAssertEqual(try store.startMatch(start, for: career), current)
        XCTAssertEqual(try store.advanceMatch(half, for: career), current)
        let altered = ManagerAdvanceMatchCommand(id: half.id, expectedRevision: half.expectedRevision,
            expectedGameDate: half.expectedGameDate, fixtureID: half.fixtureID, expectedEventCount: half.expectedEventCount + 1)
        XCTAssertThrowsError(try store.advanceMatch(altered, for: career))
        let stale = ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: half.expectedRevision,
            expectedGameDate: half.expectedGameDate, fixtureID: half.fixtureID, expectedEventCount: half.expectedEventCount)
        XCTAssertThrowsError(try store.advanceMatch(stale, for: career))
        let cross = ManagerAdvanceDateCommand(id: start.id, expectedRevision: current.revision,
            expectedGameDate: current.gameDate, kind: .oneDay)
        XCTAssertThrowsError(try store.advanceDate(cross, for: career))
        XCTAssertEqual(writes, oldWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testCompletionCommitsExactlyFiveActualGamesAndTenFollowingStartersTogether() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let ready = try prepared(store, career: career, starterIndex: 2)
        let started = try store.startMatch(startCommand(ready), for: career)
        let done = try finish(started, store: store, career: career), play = try XCTUnwrap(done.play)
        XCTAssertNil(play.activeMatch); XCTAssertEqual(play.matches.count, 5); XCTAssertEqual(play.nextStarters.count, 10)
        XCTAssertEqual(play.completedFixtureIDs(), Set(done.fixtures.filter { $0.date == done.gameDate }.map(\.id)))
        XCTAssertEqual(Set(play.matches.compactMap(\.completedRevision)), [done.revision])
        XCTAssertEqual(Set(play.matches.flatMap { [$0.game.home.teamID, $0.game.away.teamID] }).count, 10)
        for match in play.matches {
            try match.game.validate()
            XCTAssertEqual(match.game.home.players, done.roster(match.game.home.teamID))
            XCTAssertEqual(match.game.away.players, done.roster(match.game.away.teamID))
            XCTAssertEqual(match.rotationAfter, try match.followingStarters())
        }
        let lineup = try XCTUnwrap(ready.preparation?.confirmations.first?.lineup)
        XCTAssertEqual(done.nextRotationStarter(in: lineup, teamID: career.teamID), lineup.rotation[3])
        XCTAssertEqual(done.gameDate, ready.gameDate); XCTAssertEqual(done.players, ready.players)
        XCTAssertEqual(done.fixtures, ready.fixtures); XCTAssertEqual(done.preparation, ready.preparation)
        try done.validate(for: career)
    }

    func testFifthStarterWrapsToFirstAndManualThirdChoosesFourthWithoutRotatingDefaults() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let ready = try prepared(store, career: career, starterIndex: 4)
        let started = try store.startMatch(startCommand(ready), for: career)
        let match = try XCTUnwrap(started.play?.activeMatch), lineup = try XCTUnwrap(match.confirmation?.lineup)
        XCTAssertEqual(try match.followingStarters()[career.teamID], lineup.rotation[0])
        let own = match.game.home.teamID == career.teamID ? match.game.home : match.game.away
        let third = ManagerMatchTeam(teamID: own.teamID, players: own.players, lineup: own.lineup, starterID: lineup.rotation[2])
        let replacementGame = try ManagerMatchEngine.make(fixture: match.game.fixture,
            home: own.teamID == match.game.home.teamID ? third : match.game.home,
            away: own.teamID == match.game.away.teamID ? third : match.game.away,
            rules: match.game.rules, seed: match.game.seed)
        var modified = match; modified.game = replacementGame
        XCTAssertEqual(try modified.followingStarters()[career.teamID], lineup.rotation[3])
        XCTAssertEqual(started.preparation, ready.preparation)
    }

    func testUnplayedTodayAndActiveMatchBlockBothDateCommandsWithoutChangingBytes() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let ready = try prepared(store, career: career)
        XCTAssertEqual(ManagerScheduleNextAction.resolve(ready), .prepare)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        for kind in [ManagerAdvanceDateKind.oneDay, .nextGameDate] {
            XCTAssertThrowsError(try ready.advanceDateTarget(kind: kind))
            XCTAssertThrowsError(try store.advanceDate(dateCommand(ready, kind: kind), for: career))
        }
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let started = try store.startMatch(startCommand(ready), for: career)
        let half = try store.advanceMatch(advanceCommand(started), for: career)
        XCTAssertEqual(ManagerScheduleNextAction.resolve(half), .resume(try XCTUnwrap(half.play?.activeMatch?.game.fixture.id)))
        let activeBytes = try Data(contentsOf: store.url(for: career.id))
        for kind in [ManagerAdvanceDateKind.oneDay, .nextGameDate] {
            XCTAssertThrowsError(try store.advanceDate(dateCommand(half, kind: kind), for: career))
        }
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), activeBytes)
    }

    func testExplicitOneDayAndNextGameDateKeepResultsAndPreserveClosedDateReceipts() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var writes = 0; var failBefore = false; var failAfter = false
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1
            if failBefore { failBefore = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
            if failAfter { failAfter = false; throw CocoaError(.fileWriteUnknown) }
        })
        let ready = try prepared(store, career: career)
        let done = try finish(store.startMatch(startCommand(ready), for: career), store: store, career: career)
        XCTAssertEqual(try done.advanceDateTarget(kind: .oneDay), "2026-04-02")
        XCTAssertEqual(ManagerScheduleNextAction.resolve(done), .date(.nextGameDate, "2026-04-07"))
        let day = dateCommand(done, kind: .oneDay), doneBytes = try Data(contentsOf: store.url(for: career.id))
        failBefore = true; XCTAssertThrowsError(try store.advanceDate(day, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), doneBytes)
        XCTAssertEqual(try store.load(for: career), done)
        failAfter = true; XCTAssertThrowsError(try store.advanceDate(day, for: career))
        let moved = try XCTUnwrap(store.load(for: career)), committedWrites = writes
        XCTAssertEqual(try store.advanceDate(day, for: career), moved); XCTAssertEqual(writes, committedWrites)
        XCTAssertEqual(moved.gameDate, "2026-04-02")
        XCTAssertEqual(moved.play?.receipts.last?.closedDates, ["2026-04-01"])
        XCTAssertEqual(Set(moved.play?.receipts.last?.closedFixtureIDs ?? []), done.play?.completedFixtureIDs())
        XCTAssertEqual(try moved.advanceDateTarget(kind: .nextGameDate), "2026-04-07")
        let jump = dateCommand(moved, kind: .nextGameDate), jumped = try store.advanceDate(jump, for: career)
        XCTAssertEqual(jumped.gameDate, "2026-04-07")
        XCTAssertEqual(ManagerScheduleNextAction.resolve(jumped), .prepare)
        XCTAssertEqual(jumped.play?.matches, done.play?.matches); XCTAssertEqual(jumped.play?.nextStarters, done.play?.nextStarters)
        XCTAssertEqual(jumped.play?.receipts.last?.closedDates, ["2026-04-02", "2026-04-03", "2026-04-04", "2026-04-05", "2026-04-06"])
        XCTAssertEqual(jumped.play?.receipts.last?.closedFixtureIDs, [])
        let bytes = try Data(contentsOf: store.url(for: career.id)), count = writes
        XCTAssertEqual(try store.advanceDate(day, for: career), jumped)
        XCTAssertEqual(try store.advanceDate(jump, for: career), jumped)
        XCTAssertEqual(writes, count); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        XCTAssertEqual(jumped.play?.completedFixtureIDs().count, 5)
        XCTAssertNil(jumped.play?.match(fixtureID: try XCTUnwrap(jumped.nextFixture).id))
    }

    func testAdvancedLegacyRestDayAdoptsOnlyExplicitlyWithoutInventingPastResults() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var writes = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let first = try store.open(for: career)
        var legacy = first; legacy.gameDate = "2026-04-02"; legacy.revision += 1
        try store.commit(legacy, for: career, expectedRevision: first.revision)
        let count = writes, bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertNil(try store.load(for: career)?.play); XCTAssertEqual(writes, count)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let adopted = try store.advanceDate(dateCommand(legacy, kind: .nextGameDate), for: career)
        XCTAssertEqual(adopted.play?.adoptedAt, "2026-04-02"); XCTAssertEqual(adopted.gameDate, "2026-04-07")
        XCTAssertEqual(adopted.play?.matches, []); XCTAssertEqual(adopted.play?.receipts.last?.closedFixtureIDs, [])
        XCTAssertEqual(adopted.players, first.players); XCTAssertEqual(adopted.fixtures, first.fixtures)
    }

    func testLastSeasonGameAllowsOnlyItsFollowingDayAndNoNextYear() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = ManagerCareer(id: UUID(uuidString: "A3419000-2026-4000-8000-000000000030")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let original = try store.open(for: career)
        var legacy = original; legacy.gameDate = "2026-09-21"; legacy.revision += 1
        try store.commit(legacy, for: career, expectedRevision: original.revision)
        let lastDate = try store.advanceDate(dateCommand(legacy, kind: .nextGameDate), for: career)
        XCTAssertEqual(lastDate.gameDate, "2026-09-22")
        let ready = try prepared(store, career: career)
        let done = try finish(store.startMatch(startCommand(ready), for: career), store: store, career: career)
        let final = try store.advanceDate(dateCommand(done, kind: .oneDay), for: career)
        XCTAssertEqual(final.gameDate, "2026-09-23"); XCTAssertEqual(final.play?.matches.count, 5)
        XCTAssertThrowsError(try store.advanceDate(dateCommand(final, kind: .oneDay), for: career))
        XCTAssertThrowsError(try store.advanceDate(dateCommand(final, kind: .nextGameDate), for: career))
    }

    func testFailedStartWritePreservesPreparationAndRetryCreatesOnlyOneGame() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var fail = false
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        let ready = try prepared(store, career: career), command = try startCommand(ready)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        fail = true; XCTAssertThrowsError(try store.startMatch(command, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes); XCTAssertNil(try store.load(for: career)?.play)
        let retry = try store.startMatch(command, for: career)
        XCTAssertEqual(retry.play?.matches.count, 1); XCTAssertEqual(retry.preparation, ready.preparation)
        XCTAssertEqual(try store.startMatch(command, for: career), retry)
    }

    func testFailedFinalHalfKeepsPreviousHalfOtherResultsAndAllCursorsAtomic() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var fail = false
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        let ready = try prepared(store, career: career)
        var current = try store.startMatch(startCommand(ready), for: career)
        for _ in 0..<20 {
            if try nextHalfCompletes(current) { break }
            current = try store.advanceMatch(advanceCommand(current), for: career)
        }
        XCTAssertTrue(try nextHalfCompletes(current))
        let command = try advanceCommand(current), bytes = try Data(contentsOf: store.url(for: career.id))
        fail = true; XCTAssertThrowsError(try store.advanceMatch(command, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        XCTAssertEqual(try store.load(for: career), current)
        XCTAssertEqual(current.play?.matches.count, 1); XCTAssertEqual(current.play?.nextStarters, [:])
        let retried = try store.advanceMatch(command, for: career)
        XCTAssertEqual(retried.play?.matches.count, 5); XCTAssertEqual(retried.play?.nextStarters.count, 10)
        XCTAssertEqual(try store.advanceMatch(command, for: career), retried)
    }

    func testCommittedThenThrownStartAndHalfRetryReadWithoutRecalculationOrSecondWrite() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(); var uncertain = false; var writes = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
            if uncertain { uncertain = false; throw CocoaError(.fileWriteUnknown) }
        })
        let ready = try prepared(store, career: career), start = try startCommand(ready)
        uncertain = true; XCTAssertThrowsError(try store.startMatch(start, for: career))
        let committed = try XCTUnwrap(store.load(for: career)), count = writes
        XCTAssertEqual(try store.startMatch(start, for: career), committed); XCTAssertEqual(writes, count)
        let half = try advanceCommand(committed)
        uncertain = true; XCTAssertThrowsError(try store.advanceMatch(half, for: career))
        let advanced = try XCTUnwrap(store.load(for: career)), nextCount = writes
        let bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(try store.advanceMatch(half, for: career), advanced); XCTAssertEqual(writes, nextCount)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testTamperedRuntimeFixtureReceiptCursorAndSnapshotAreRejectedWithOriginalBytesPreserved() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let ready = try prepared(store, career: career)
        _ = try store.startMatch(startCommand(ready), for: career)
        let url = store.url(for: career.id), original = try Data(contentsOf: url)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        let runtime = try XCTUnwrap(object["play"] as? [String: Any])
        var variants: [[String: Any]] = []
        var changed = runtime; changed["version"] = 99; variants.append(changed)
        changed = runtime; changed["nextStarters"] = [career.teamID: UUID().uuidString]; variants.append(changed)
        changed = runtime
        let matches = try XCTUnwrap(runtime["matches"] as? [[String: Any]])
        changed["matches"] = matches + matches; variants.append(changed)
        changed = runtime
        var receipts = try XCTUnwrap(runtime["receipts"] as? [[String: Any]])
        receipts[0]["resultRevision"] = 999; changed["receipts"] = receipts; variants.append(changed)
        changed = runtime; changed["adoptedAt"] = "2026-04-07"; variants.append(changed)
        changed = runtime
        var changedMatches = matches, game = try XCTUnwrap(matches[0]["game"] as? [String: Any])
        var home = try XCTUnwrap(game["home"] as? [String: Any])
        var players = try XCTUnwrap(home["players"] as? [[String: Any]])
        players[0]["name"] = "다른이름"; home["players"] = players; game["home"] = home
        changedMatches[0]["game"] = game; changed["matches"] = changedMatches; variants.append(changed)
        changed = runtime; changedMatches = matches
        game = try XCTUnwrap(matches[0]["game"] as? [String: Any])
        var fixture = try XCTUnwrap(game["fixture"] as? [String: Any]); fixture["id"] = UUID().uuidString
        game["fixture"] = fixture; changedMatches[0]["game"] = game; changed["matches"] = changedMatches; variants.append(changed)
        for value in variants {
            var file = object; file["play"] = value
            let corrupted = try JSONSerialization.data(withJSONObject: file, options: [.sortedKeys])
            try corrupted.write(to: url, options: .atomic)
            XCTAssertThrowsError(try store.load(for: career))
            XCTAssertEqual(try Data(contentsOf: url), corrupted)
        }
        var premature = object, prematureRuntime = runtime, prematureMatches = matches
        var confirmation = try XCTUnwrap(matches[0]["confirmation"] as? [String: Any])
        let start = try XCTUnwrap(matches[0]["startCommand"] as? [String: Any])
        let startRevision = try XCTUnwrap(start["expectedRevision"] as? Int)
        confirmation["expectedRevision"] = startRevision
        prematureMatches[0]["confirmation"] = confirmation
        prematureRuntime["matches"] = prematureMatches; premature["play"] = prematureRuntime
        var preparation = try XCTUnwrap(object["preparation"] as? [String: Any])
        var confirmations = try XCTUnwrap(preparation["confirmations"] as? [[String: Any]])
        confirmations[0]["expectedRevision"] = startRevision
        preparation["confirmations"] = confirmations; premature["preparation"] = preparation
        let uncommittedConfirmation = try JSONSerialization.data(withJSONObject: premature, options: [.sortedKeys])
        try uncommittedConfirmation.write(to: url, options: .atomic)
        XCTAssertThrowsError(try store.load(for: career))
        XCTAssertEqual(try Data(contentsOf: url), uncommittedConfirmation)
        try original.write(to: url, options: .atomic)
        XCTAssertNotNil(try store.load(for: career)?.play?.activeMatch)
    }

    func testActiveConfirmationLocksAndCommandsPreserveProfilesOtherManagerAndOriginalWorldFields() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("profiles.json"), profiles = ManagerCareerStore(url: url)
        var draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = "pro-stars"
        let career = try profiles.create(draft)
        draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = "pro-gears"
        let other = try profiles.create(draft), store = ManagerWorldStore(profileURL: url)
        let ready = try prepared(store, career: career); _ = try store.open(for: other)
        let profileBytes = try Data(contentsOf: url), otherBytes = try Data(contentsOf: store.url(for: other.id))
        let started = try store.startMatch(startCommand(ready), for: career)
        let originalConfirmation = try XCTUnwrap(ready.preparation?.confirmations.first)
        let startedBytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(try store.confirmFixture(originalConfirmation, for: career), started)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), startedBytes)
        var lineup = try XCTUnwrap(started.preparation?.confirmations.first?.lineup); lineup.battingOrder.swapAt(0, 1)
        let fixture = try XCTUnwrap(started.play?.activeMatch?.game.fixture)
        let changed = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: started.revision, expectedGameDate: started.gameDate,
            fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[1])
        XCTAssertThrowsError(try store.confirmFixture(changed, for: career))
        let advanced = try store.advanceMatch(advanceCommand(started), for: career)
        XCTAssertEqual(started.version, 4)
        XCTAssertEqual(started.battingSides?.adoptedRevision, started.revision)
        XCTAssertEqual(advanced.version, started.version)
        XCTAssertEqual(advanced.battingSides, started.battingSides)
        var restored = advanced; restored.play = ready.play; restored.revision = ready.revision
        restored.version = ready.version; restored.battingSides = ready.battingSides
        XCTAssertEqual(restored, ready)
        XCTAssertEqual(try Data(contentsOf: url), profileBytes)
        XCTAssertEqual(try Data(contentsOf: store.url(for: other.id)), otherBytes)
        let collision = ManagerAdvanceMatchCommand(id: try XCTUnwrap(ready.preparation?.confirmations.first).id,
            expectedRevision: advanced.revision, expectedGameDate: advanced.gameDate, fixtureID: fixture.id,
            expectedEventCount: try XCTUnwrap(advanced.play?.activeMatch?.game.events.count))
        XCTAssertThrowsError(try store.advanceMatch(collision, for: career))
    }

    func testSeasonValidationIndexesAreLocalAndRejectDuplicateFixturesAndChangedIdentities() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let career = self.career()
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        let ready = try prepared(store, career: career)
        let active = try store.startMatch(startCommand(ready), for: career)
        let done = try finish(active, store: store, career: career)
        let play = try XCTUnwrap(done.play)
        let first = try XCTUnwrap(play.matches.first)
        try play.validate(in: done)
        var duplicate = play
        duplicate.matches.append(first)
        XCTAssertThrowsError(try duplicate.validate(in: done))
        var bad = done
        bad.players.append(done.players[0])
        XCTAssertThrowsError(try play.validate(in: bad))
        bad = done
        bad.players[0].number += 100
        XCTAssertThrowsError(try play.validate(in: bad))
        XCTAssertThrowsError(try ManagerSeasonRecords.snapshot(in: bad))
        var changed = active
        let starter = try XCTUnwrap(active.play?.activeMatch?.game.home.starterID)
        let index = try XCTUnwrap(active.players.firstIndex { $0.id == starter })
        changed.players[index].fatigue = (active.players[index].fatigue + 1) % 101
        let ongoing = try XCTUnwrap(active.play)
        XCTAssertThrowsError(try ongoing.validate(in: changed))
        try ongoing.validate(in: active)
        try play.validate(in: done)
        XCTAssertEqual(try store.load(for: career), done)
    }

    func testCompletedSnapshotsSurviveCurrentAbilityAndFatigueCommitReopenAndSeasonReads() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = ManagerCareer(id: UUID(uuidString: "A3419000-2026-4000-8000-000000000030")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        let profileURL = folder.appendingPathComponent("profiles.json"); var writes = 0
        let store = ManagerWorldStore(profileURL: profileURL, write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let ready = try prepared(store, career: career)
        let done = try finish(store.startMatch(startCommand(ready), for: career), store: store, career: career)
        let historical = try XCTUnwrap(done.play), before = try ManagerSeasonRecords.snapshot(in: done)
        XCTAssertEqual(historical.matches.count, 5); XCTAssertNil(historical.activeMatch)
        var changed = done; changed.revision += 1
        for index in changed.players.indices {
            changed.players[index].abilities.contact = 100 - done.players[index].abilities.contact
            changed.players[index].abilities.defense = 100 - done.players[index].abilities.defense
            changed.players[index].abilities.stamina = 100 - done.players[index].abilities.stamina
            changed.players[index].abilities.control = 100 - done.players[index].abilities.control
            changed.players[index].fatigue = (done.players[index].fatigue + 17) % 101
        }
        XCTAssertNotEqual(changed.players, done.players)
        let beforeWrites = writes
        try store.commit(changed, for: career, expectedRevision: done.revision)
        XCTAssertEqual(writes, beforeWrites + 1)
        let committedBytes = try Data(contentsOf: store.url(for: career.id))
        let reopenedStore = ManagerWorldStore(profileURL: profileURL)
        let reopened = try reopenedStore.open(for: career), after = try ManagerSeasonRecords.snapshot(in: reopened)
        XCTAssertEqual(reopened, changed); XCTAssertEqual(after.players, changed.players)
        XCTAssertEqual(reopened.play, historical)
        XCTAssertEqual(reopened.play?.matches.map { $0.game.events }, historical.matches.map { $0.game.events })
        XCTAssertEqual(reopened.play?.matches.map { $0.game.rngState }, historical.matches.map { $0.game.rngState })
        XCTAssertEqual(after.standings, before.standings)
        XCTAssertEqual(after.batters.map(\.counts), before.batters.map(\.counts))
        XCTAssertEqual(after.pitchers.map(\.counts), before.pitchers.map(\.counts))
        XCTAssertEqual(after.batters.map(\.games), before.batters.map(\.games))
        XCTAssertEqual(after.pitchers.map(\.games), before.pitchers.map(\.games))
        XCTAssertEqual(after.batters.map(\.contributingFixtureIDs), before.batters.map(\.contributingFixtureIDs))
        XCTAssertEqual(after.pitchers.map(\.contributingFixtureIDs), before.pitchers.map(\.contributingFixtureIDs))
        XCTAssertEqual(after.completedMatchCount, before.completedMatchCount)
        XCTAssertEqual(reopened.gameDate, done.gameDate)
        XCTAssertEqual(try Data(contentsOf: reopenedStore.url(for: career.id)), committedBytes)
        XCTAssertEqual(writes, beforeWrites + 1)
    }

    func testActiveSnapshotRejectsCurrentAbilityOrFatigueChangesWithoutWriting() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = ManagerCareer(id: UUID(uuidString: "A3419000-2026-4000-8000-000000000031")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        var writes = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let ready = try prepared(store, career: career)
        let active = try store.startMatch(startCommand(ready), for: career)
        let participant = try XCTUnwrap(active.play?.activeMatch?.game.home.players.first)
        let index = try XCTUnwrap(active.players.firstIndex { $0.id == participant.id })
        let bytes = try Data(contentsOf: store.url(for: career.id)), beforeWrites = writes
        for changeFatigue in [false, true] {
            var changed = active; changed.revision += 1
            if changeFatigue { changed.players[index].fatigue = (participant.fatigue + 17) % 101 }
            else { changed.players[index].abilities.contact = participant.abilities.contact == 100 ? 99 : 100 }
            XCTAssertThrowsError(try store.commit(changed, for: career, expectedRevision: active.revision))
            XCTAssertEqual(writes, beforeWrites)
            XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
            XCTAssertEqual(try store.load(for: career), active)
        }
    }

    func testUnplayedPlayerPermanentIdentityCannotBeChangedThroughCommit() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = ManagerCareer(id: UUID(uuidString: "A3419000-2026-4000-8000-000000000032")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        var writes = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let original = try store.open(for: career), player = try XCTUnwrap(original.players.first)
        XCTAssertNil(original.play)
        let replacements = [
            ManagerWorldPlayer(id: player.id, name: "다른이름", birthDate: player.birthDate, number: player.number,
                teamID: player.teamID, role: player.role, position: player.position, abilities: player.abilities, fatigue: player.fatigue),
            ManagerWorldPlayer(id: player.id, name: player.name, birthDate: "1988-01-01", number: player.number,
                teamID: player.teamID, role: player.role, position: player.position, abilities: player.abilities, fatigue: player.fatigue)
        ]
        let bytes = try Data(contentsOf: store.url(for: career.id)), beforeWrites = writes
        for replacement in replacements {
            var changed = original; changed.revision += 1; changed.players[0] = replacement
            try changed.validate(for: career)
            XCTAssertThrowsError(try store.commit(changed, for: career, expectedRevision: original.revision))
            XCTAssertEqual(writes, beforeWrites)
            XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
            XCTAssertEqual(try store.open(for: career), original)
        }
    }

    func testCompletedSnapshotForeignUUIDAndIdentityTamperingAreRejectedWithoutReplacingSavedBytes() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = ManagerCareer(id: UUID(uuidString: "A3419000-2026-4000-8000-000000000030")!, name: "한지훈",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        var writes = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let ready = try prepared(store, career: career)
        let done = try finish(store.startMatch(startCommand(ready), for: career), store: store, career: career)
        let url = store.url(for: career.id), original = try Data(contentsOf: url), beforeWrites = writes
        var forged = done
        forged.revision += 1
        var forgedPlay = try XCTUnwrap(done.play)
        forgedPlay.matches[0].game.rngState ^= 1
        forged.play = forgedPlay
        XCTAssertThrowsError(try store.commit(forged, for: career, expectedRevision: done.revision)) { error in
            guard let error = error as? ManagerWorldError, case .conflict = error else {
                return XCTFail("Expected a historical ledger conflict")
            }
        }
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(writes, beforeWrites)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        let runtime = try XCTUnwrap(object["play"] as? [String: Any])
        let matches = try XCTUnwrap(runtime["matches"] as? [[String: Any]])
        XCTAssertEqual(matches.count, 5)
        for (key, value) in [("id", "A3419000-2026-4000-8000-FFFFFFFFFFFF"), ("name", "다른이름")] {
            var game = try XCTUnwrap(matches[0]["game"] as? [String: Any])
            var home = try XCTUnwrap(game["home"] as? [String: Any])
            var players = try XCTUnwrap(home["players"] as? [[String: Any]])
            players[0][key] = value; home["players"] = players; game["home"] = home
            var alteredMatches = matches; alteredMatches[0]["game"] = game
            var alteredRuntime = runtime; alteredRuntime["matches"] = alteredMatches
            var altered = object; altered["play"] = alteredRuntime
            let corrupted = try JSONSerialization.data(withJSONObject: altered, options: [.sortedKeys])
            try corrupted.write(to: url, options: .atomic)
            let decoded = try JSONDecoder().decode(ManagerWorld.self, from: corrupted)
            XCTAssertThrowsError(try store.load(for: career))
            XCTAssertThrowsError(try store.open(for: career))
            XCTAssertThrowsError(try ManagerSeasonRecords.snapshot(in: decoded))
            XCTAssertEqual(writes, beforeWrites)
            XCTAssertEqual(try Data(contentsOf: url), corrupted)
        }
        try original.write(to: url, options: .atomic)
        XCTAssertEqual(try store.load(for: career), done)
        XCTAssertEqual(writes, beforeWrites)
    }
    func testTrainingAdoptionKeepsPriorGameThenVersionsNewGameAndSettlesAllTenTeamsOnce() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let career = career(), store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"))
        let ready = try prepared(store, career: career)
        let old = try finish(store.startMatch(startCommand(ready), for: career), store: store, career: career)
        let oldMatches = try XCTUnwrap(old.play?.matches)
        XCTAssertEqual(oldMatches.count, 5)
        XCTAssertTrue(oldMatches.allSatisfy { $0.game.rules.version == 6 && $0.game.rules.battingChangeVersion == 1 && $0.game.rules.battingFatigueVersion == nil && $0.game.rules.pitchingVersion == 1 })
        let oldTable = try ManagerSeasonRecords.snapshot(in: old)
        let own = old.roster(old.controlledClubID)
        let batter = try XCTUnwrap(own.first { $0.role == .batter })
        let plan = ManagerTrainingPlan(focus: .rest,
            overrides: [ManagerTrainingOverride(playerID: batter.id, ability: .contact)])
        let adopted = try store.saveTrainingPlan(ManagerSaveTrainingPlanCommand(id: UUID(),
            expectedRevision: old.revision, expectedGameDate: old.gameDate, plan: plan), for: career)
        XCTAssertEqual(adopted.version, 4); XCTAssertEqual(adopted.players, old.players)
        XCTAssertEqual(try ManagerSeasonRecords.snapshot(in: adopted), oldTable)
        let dateRequest = dateCommand(adopted, kind: .nextGameDate)
        let advanced = try store.advanceDate(dateRequest, for: career)
        XCTAssertEqual(advanced.gameDate, "2026-04-07")
        XCTAssertEqual(advanced.training?.days.count, 6)
        XCTAssertTrue(advanced.training?.days.allSatisfy { Set($0.players.map(\.playerID)) == Set(old.players.map(\.id)) } == true)
        XCTAssertEqual(advanced.play?.matches, oldMatches)
        XCTAssertEqual(advanced.play?.nextStarters, old.play?.nextStarters)
        XCTAssertEqual(advanced.preparation, old.preparation)
        XCTAssertEqual(try store.advanceDate(dateRequest, for: career), advanced)
        let next = try prepared(store, career: career)
        let started = try store.startMatch(startCommand(next), for: career)
        let active = try XCTUnwrap(started.play?.activeMatch)
        XCTAssertEqual(active.game.rules.version, 6); XCTAssertEqual(active.game.rules.battingFatigueVersion, 1)
        XCTAssertEqual(active.game.rules.pitchingVersion, 1)
        XCTAssertEqual(active.game.home.players, started.roster(active.game.home.teamID))
        XCTAssertEqual(active.game.away.players, started.roster(active.game.away.teamID))
        let halfway = try store.advanceMatch(advanceCommand(started), for: career)
        XCTAssertEqual(try store.load(for: career), halfway)
        XCTAssertEqual(halfway.training, advanced.training)
        let finished = try finish(halfway, store: store, career: career)
        XCTAssertEqual(finished.play?.matches.count, 10)
        XCTAssertEqual(Array(try XCTUnwrap(finished.play?.matches).prefix(5)), oldMatches)
        XCTAssertTrue(finished.play?.matches.suffix(5).allSatisfy { $0.game.rules.version == 6 && $0.game.rules.battingChangeVersion == 1 && $0.game.rules.battingFatigueVersion == 1 && $0.game.rules.pitchingVersion == 1 } == true)
        XCTAssertEqual(finished.players, advanced.players)
        _ = try ManagerSeasonRecords.snapshot(in: finished)
        let afterSecondDay = try store.advanceDate(dateCommand(finished, kind: .oneDay), for: career)
        XCTAssertEqual(afterSecondDay.training?.days.count, 7)
        XCTAssertEqual(try store.load(for: career), afterSecondDay)
        let proof = XCTAttachment(data: try JSONEncoder().encode(afterSecondDay), uniformTypeIdentifier: "public.json")
        proof.name = "manager-training-legacy-and-new-match-state"; proof.lifetime = .keepAlways; add(proof)
    }


    func testTacticsSetupSeparatesDefaultAndFixtureAndNeverRewritesStartedGame() throws {
        let directory = try folder()
        let profile = directory.appendingPathComponent("manager.json"), owner = career()
        var reject = false
        let store = ManagerWorldStore(profileURL: profile) { data, target in
            if reject && target.pathExtension == "json" { throw CocoaError(.fileWriteNoPermission) }
            try data.write(to: target, options: .atomic)
        }
        let world = try prepared(store, career: owner)
        let fixture = try XCTUnwrap(world.nextFixture)
        let team = ManagerTacticsPlan(batting: .contact, pitching: .attack, defense: .left, preferredAttack: .bunt)
        let today = ManagerTacticsPlan(batting: .power, pitching: .lure, defense: .deep, preferredAttack: .aggressive)
        func command(_ world: ManagerWorld, fixture: UUID? = nil, plan: ManagerTacticsPlan?) -> ManagerSaveTacticsSetup {
            ManagerSaveTacticsSetup(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate,
                fixtureID: fixture, plan: plan)
        }
        let defaultCommand = command(world, plan: team)
        reject = true
        XCTAssertThrowsError(try store.saveTacticsSetup(defaultCommand, for: owner))
        XCTAssertEqual(try store.load(for: owner), world)
        reject = false
        let defaultSaved = try store.saveTacticsSetup(defaultCommand, for: owner)
        XCTAssertEqual(try store.saveTacticsSetup(defaultCommand, for: owner), defaultSaved)
        XCTAssertEqual(defaultSaved.preparation?.confirmations, world.preparation?.confirmations)
        let override = command(defaultSaved, fixture: fixture.id, plan: today)
        let applied = try store.saveTacticsSetup(override, for: owner)
        XCTAssertEqual(applied.preparation?.teamTacticsPlan, team)
        XCTAssertEqual(applied.preparation?.effectiveTactics(fixture.id)?.plan, today)
        let reset = try store.saveTacticsSetup(command(applied, fixture: fixture.id, plan: nil), for: owner)
        XCTAssertEqual(reset.preparation?.effectiveTactics(fixture.id)?.plan, team)
        let restoredOverride = try store.saveTacticsSetup(command(reset, fixture: fixture.id, plan: today), for: owner)
        let started = try store.startMatch(startCommand(restoredOverride), for: owner)
        let fixed = try XCTUnwrap(started.play?.activeMatch?.game)
        XCTAssertEqual(fixed.currentTactics(for: owner.teamID), today)
        XCTAssertNil(fixed.queuedAttack)
        XCTAssertThrowsError(try store.saveTacticsSetup(command(started, fixture: fixture.id, plan: nil), for: owner))
        let edited = try store.saveTacticsSetup(command(started, plan: .balanced), for: owner)
        XCTAssertEqual(edited.play, started.play)
        XCTAssertEqual(edited.preparation?.teamTacticsPlan, .balanced)
        let next = try store.advancePlateAppearance(advanceCommand(edited), for: owner)
        XCTAssertEqual(next.play?.activeMatch?.game.tactics?.openingPlan, today)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profile).load(for: owner), next)
        var removedHistory = next
        removedHistory.preparation?.tacticsSetups?.removeFirst()
        removedHistory.revision += 1
        XCTAssertThrowsError(try store.commit(removedHistory, for: owner, expectedRevision: next.revision))
        XCTAssertEqual(try ManagerWorldStore(profileURL: profile).load(for: owner), next)
    }
}
