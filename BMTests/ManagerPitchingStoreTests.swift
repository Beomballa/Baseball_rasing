import XCTest
@testable import BM

@MainActor final class ManagerPitchingStoreTests: XCTestCase {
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

    private func directory() throws -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent("manager-pitching-store-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
        return value
    }
    private func createCareer(_ base: URL) throws -> ManagerCareer {
        var draft = ManagerDraft(); draft.name = "불펜검증"; draft.teamID = "pro-stars"
        return try ManagerCareerStore(url: base).create(draft)
    }
    private func start(_ store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let world = try store.open(for: career), fixture = try XCTUnwrap(world.nextFixture)
        let lineup = ManagerLineupRules.suggest(in: world)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[2])
        let ready = try store.confirmFixture(confirmation, for: career)
        return try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: ready.revision,
            expectedGameDate: ready.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id), for: career)
    }
    private func advance(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let game = try XCTUnwrap(world.play?.activeMatch?.game)
        return try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: game.fixture.id, expectedEventCount: game.events.count), for: career)
    }
    private func ready(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        var value = world
        for _ in 0..<4 {
            let game = try XCTUnwrap(value.play?.activeMatch?.game)
            if game.canChangePitcher(teamID: career.teamID) { return value }
            value = try advance(value, store: store, career: career)
        }
        throw ManagerPlayError.invalidTransition
    }
    private func change(_ world: ManagerWorld, career: ManagerCareer, incoming: UUID? = nil,
                        id: UUID = UUID()) throws -> ManagerChangePitcherCommand {
        let game = try XCTUnwrap(world.play?.activeMatch?.game)
        let team = game.home.teamID == career.teamID ? game.home : game.away
        let candidate = try incoming ?? XCTUnwrap(game.availableRelievers(teamID: team.teamID).first?.id)
        return ManagerChangePitcherCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: game.fixture.id, expectedEventCount: game.events.count,
            outgoingPitcherID: game.currentPitcherID(for: team), incomingPitcherID: candidate)
    }

    func testManualChangeIsOneAtomicReceiptWithoutPAOrDateAndPreservesAllOtherData() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base)
        var writes = 0
        let store = ManagerWorldStore(profileURL: base, write: { data, url in writes += 1; try data.write(to: url, options: .atomic) })
        let before = try ready(start(store, career: career), store: store, career: career)
        let old = try XCTUnwrap(before.play?.activeMatch?.game), request = try change(before, career: career), oldWrites = writes
        let after = try store.changePitcher(request, for: career), game = try XCTUnwrap(after.play?.activeMatch?.game)
        let own = game.home.teamID == career.teamID ? game.home : game.away
        XCTAssertEqual(writes, oldWrites + 1); XCTAssertEqual(after.revision, before.revision + 1)
        XCTAssertEqual(game.events, old.events); XCTAssertEqual(game.rngState, old.rngState)
        XCTAssertEqual(game.half, old.half); XCTAssertEqual(game.outs, old.outs); XCTAssertEqual(game.bases, old.bases)
        XCTAssertEqual(game.homeScore, old.homeScore); XCTAssertEqual(game.awayScore, old.awayScore)
        XCTAssertEqual(game.home, old.home); XCTAssertEqual(game.away, old.away)
        XCTAssertEqual(game.currentPitcherID(for: own), request.incomingPitcherID)
        XCTAssertEqual(after.gameDate, before.gameDate); XCTAssertEqual(after.players, before.players)
        XCTAssertEqual(after.fixtures, before.fixtures); XCTAssertEqual(after.preparation, before.preparation)
        XCTAssertEqual(after.training, before.training); XCTAssertEqual(after.play?.nextStarters, before.play?.nextStarters)
        XCTAssertEqual(after.play?.receipts.last?.command, .changePitcher(request))
        XCTAssertEqual(after.play?.receipts.last?.resultEventCount, old.events.count)
        let bytes = try Data(contentsOf: store.url(for: career.id)), readWrites = writes
        XCTAssertEqual(try store.load(for: career), after); XCTAssertEqual(try store.open(for: career), after)
        XCTAssertEqual(writes, readWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testRetryReturnsSavedCommandBeforeCASButChangedPayloadStaleAndCrossCommandIDsFail() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base)
        var writes = 0
        let store = ManagerWorldStore(profileURL: base, write: { data, url in writes += 1; try data.write(to: url, options: .atomic) })
        let before = try ready(start(store, career: career), store: store, career: career), request = try change(before, career: career)
        let saved = try store.changePitcher(request, for: career), progressed = try advance(saved, store: store, career: career)
        let bytes = try Data(contentsOf: store.url(for: career.id)), oldWrites = writes
        XCTAssertEqual(try store.changePitcher(request, for: career), progressed)
        let changed = ManagerChangePitcherCommand(id: request.id, expectedRevision: request.expectedRevision,
            expectedGameDate: request.expectedGameDate, fixtureID: request.fixtureID, expectedEventCount: request.expectedEventCount,
            outgoingPitcherID: request.outgoingPitcherID, incomingPitcherID: request.outgoingPitcherID)
        XCTAssertThrowsError(try store.changePitcher(changed, for: career))
        let stale = ManagerChangePitcherCommand(id: UUID(), expectedRevision: request.expectedRevision,
            expectedGameDate: request.expectedGameDate, fixtureID: request.fixtureID, expectedEventCount: request.expectedEventCount,
            outgoingPitcherID: request.outgoingPitcherID, incomingPitcherID: request.incomingPitcherID)
        XCTAssertThrowsError(try store.changePitcher(stale, for: career))
        XCTAssertThrowsError(try store.advanceDate(ManagerAdvanceDateCommand(id: request.id,
            expectedRevision: progressed.revision, expectedGameDate: progressed.gameDate, kind: .oneDay), for: career))
        XCTAssertEqual(writes, oldWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testFailedWriteKeepsBytesAndSameIntentRetriesOnceWithSeparatePlayerFileUntouched() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base)
        let player = folder.appendingPathComponent("separate-player.store"), playerBytes = Data("player progression checkpoint".utf8)
        try playerBytes.write(to: player)
        var fail = false, writes = 0
        let store = ManagerWorldStore(profileURL: base, write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let before = try ready(start(store, career: career), store: store, career: career), request = try change(before, career: career)
        let bytes = try Data(contentsOf: store.url(for: career.id)), oldWrites = writes
        fail = true; XCTAssertThrowsError(try store.changePitcher(request, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes); XCTAssertEqual(writes, oldWrites)
        let after = try store.changePitcher(request, for: career)
        XCTAssertEqual(try store.changePitcher(request, for: career), after); XCTAssertEqual(writes, oldWrites + 1)
        XCTAssertEqual(after.play?.receipts.filter { $0.id == request.id }.count, 1)
        XCTAssertEqual(try Data(contentsOf: player), playerBytes)
    }

    func testLostWriteResponseReadsItsReceiptAndDoesNotReplaceOrPitchTwice() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base)
        var uncertain = false, writes = 0
        let store = ManagerWorldStore(profileURL: base, write: { data, url in
            try data.write(to: url, options: .atomic); writes += 1
            if uncertain { uncertain = false; throw CocoaError(.fileWriteUnknown) }
        })
        let before = try ready(start(store, career: career), store: store, career: career), request = try change(before, career: career)
        uncertain = true; XCTAssertThrowsError(try store.changePitcher(request, for: career))
        let committed = try XCTUnwrap(store.load(for: career)), bytes = try Data(contentsOf: store.url(for: career.id)), oldWrites = writes
        XCTAssertEqual(committed.revision, before.revision + 1)
        XCTAssertEqual(committed.play?.activeMatch?.game.events, before.play?.activeMatch?.game.events)
        XCTAssertEqual(try store.changePitcher(request, for: career), committed)
        XCTAssertEqual(writes, oldWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testOnlyUnusedBullpenMemberCanReplaceTheExactCurrentPitcherAtOwnBoundary() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base), store = ManagerWorldStore(profileURL: base)
        let before = try ready(start(store, career: career), store: store, career: career)
        let game = try XCTUnwrap(before.play?.activeMatch?.game), own = game.home.teamID == career.teamID ? game.home : game.away
        let other = game.home.teamID == career.teamID ? game.away : game.home
        let invalid = [try XCTUnwrap(own.players.first { $0.role == .batter }?.id), own.lineup.rotation[0],
                       try XCTUnwrap(other.players.first { $0.role == .pitcher }?.id), UUID()]
        let bytes = try Data(contentsOf: store.url(for: career.id))
        for id in invalid { XCTAssertThrowsError(try store.changePitcher(change(before, career: career, incoming: id), for: career)) }
        let valid = try change(before, career: career)
        let wrongOutgoing = ManagerChangePitcherCommand(id: UUID(), expectedRevision: before.revision,
            expectedGameDate: before.gameDate, fixtureID: valid.fixtureID, expectedEventCount: valid.expectedEventCount,
            outgoingPitcherID: UUID(), incomingPitcherID: valid.incomingPitcherID)
        XCTAssertThrowsError(try store.changePitcher(wrongOutgoing, for: career))
        let wrongProgress = ManagerChangePitcherCommand(id: UUID(), expectedRevision: before.revision,
            expectedGameDate: before.gameDate, fixtureID: valid.fixtureID, expectedEventCount: valid.expectedEventCount + 1,
            outgoingPitcherID: valid.outgoingPitcherID, incomingPitcherID: valid.incomingPitcherID)
        XCTAssertThrowsError(try store.changePitcher(wrongProgress, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let saved = try store.changePitcher(valid, for: career)
        XCTAssertThrowsError(try store.changePitcher(change(saved, career: career), for: career))
        XCTAssertEqual(try store.load(for: career), saved)
    }

    func testRelieverActualEventsFeedRecordsAndTrainingWhileOriginalStarterAloneRotates() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base), store = ManagerWorldStore(profileURL: base)
        let initial = try store.open(for: career)
        let trained = try store.saveTrainingPlan(ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: initial.revision,
            expectedGameDate: initial.gameDate, plan: ManagerTrainingPlan()), for: career)
        let before = try ready(start(store, career: career), store: store, career: career)
        XCTAssertEqual(before.training?.initialPlayers, trained.players)
        let request = try change(before, career: career), oldGame = try XCTUnwrap(before.play?.activeMatch?.game)
        let own = oldGame.home.teamID == career.teamID ? oldGame.home : oldGame.away
        var current = try store.changePitcher(request, for: career)
        for _ in 0..<20 { if current.play?.activeMatch == nil { break }; current = try advance(current, store: store, career: career) }
        let completed = try XCTUnwrap(current.play?.match(fixtureID: request.fixtureID)), game = completed.game
        XCTAssertTrue(game.complete); XCTAssertEqual(current.play?.matches.count, 5)
        XCTAssertEqual(completed.rotationAfter[career.teamID], own.lineup.rotation[3])
        let pitches = game.events.filter { $0.pitcherID == request.incomingPitcherID }.reduce(0) { $0 + $1.pitchCount }
        XCTAssertGreaterThan(pitches, 0); XCTAssertEqual(game.pitchingStats(for: request.incomingPitcherID).pitches, pitches)
        let record = try XCTUnwrap(ManagerSeasonRecords.snapshot(in: current).pitchers.first { $0.player.id == request.incomingPitcherID })
        XCTAssertEqual(record.games, 1); XCTAssertEqual(record.counts.pitches, pitches)
        let next = try store.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: current.revision,
            expectedGameDate: current.gameDate, kind: .oneDay), for: career)
        let result = try XCTUnwrap(next.training?.days.last?.players.first { $0.playerID == request.incomingPitcherID })
        let reliever = try XCTUnwrap(own.player(request.incomingPitcherID))
        XCTAssertEqual(result.gameCost, Int((Double(pitches) * (0.3 + 0.002 * (100 - reliever.abilities.stamina))).rounded(.toNearestOrAwayFromZero)))
        XCTAssertEqual(next.play?.match(fixtureID: request.fixtureID)?.game, game)
        XCTAssertEqual(next.preparation, before.preparation)
    }

    func testBackupRestorePreservesChangeAndSameFollowingHalfWhileStaleGenerationCannotWrite() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base)
        let store = ManagerWorldStore(profileURL: base), service = ManagerBackupStore(profileURL: base)
        let before = try ready(start(store, career: career), store: store, career: career), request = try change(before, career: career)
        let changed = try store.changePitcher(request, for: career), archive = try service.exportData()
        let game = try XCTUnwrap(changed.play?.activeMatch?.game)
        let half = ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: changed.revision, expectedGameDate: changed.gameDate,
            fixtureID: game.fixture.id, expectedEventCount: game.events.count)
        let progressed = try store.advanceMatch(half, for: career)
        let restore = try service.commit(service.prepareImport(archive)), restoredStore = ManagerWorldStore(profileURL: restore.activeProfileURL)
        XCTAssertEqual(try restoredStore.load(for: career), changed)
        XCTAssertEqual(try restoredStore.changePitcher(request, for: career), changed)
        XCTAssertEqual(try restoredStore.advanceMatch(half, for: career), progressed)
        XCTAssertThrowsError(try store.advanceMatch(half, for: career))
        let undo = try service.commit(service.prepareUndo()), undoStore = ManagerWorldStore(profileURL: undo.activeProfileURL)
        XCTAssertEqual(try undoStore.load(for: career), progressed)
    }

    func testLegacyActiveGameReadsWithoutRewriteAndRejectsNewPitchingCommand() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base), store = ManagerWorldStore(profileURL: base)
        var legacy = try start(store, career: career)
        let started = try XCTUnwrap(legacy.play?.activeMatch), old = started.game
        legacy.play?.matches[0].game = try ManagerMatchEngine.make(fixture: old.fixture, home: old.home, away: old.away,
            rules: ManagerMatchRules(maximumInnings: 9), seed: old.seed)
        try legacy.validate(for: career)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(legacy); try bytes.write(to: store.url(for: career.id), options: .atomic)
        XCTAssertEqual(try store.load(for: career), legacy)
        let own = old.home.teamID == career.teamID ? old.home : old.away
        let bullpen = try XCTUnwrap(own.players.first { $0.role == .pitcher && !own.lineup.rotation.contains($0.id) })
        let request = ManagerChangePitcherCommand(id: UUID(), expectedRevision: legacy.revision, expectedGameDate: legacy.gameDate,
            fixtureID: old.fixture.id, expectedEventCount: 0, outgoingPitcherID: own.starterID, incomingPitcherID: bullpen.id)
        XCTAssertThrowsError(try store.changePitcher(request, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let advanced = try advance(legacy, store: store, career: career)
        XCTAssertNil(advanced.play?.activeMatch?.game.pitching); XCTAssertNil(advanced.play?.activeMatch?.game.rules.pitchingVersion)
    }

    func testInvalidCandidateStillFailsFullValidationBeforeChangingWorldOrConnection() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base), store = ManagerWorldStore(profileURL: base)
        let world = try store.open(for: career), data = try Data(contentsOf: store.url(for: career.id))
        let connection = try Data(contentsOf: store.connectionURL(for: career.id))
        var invalid = world; invalid.revision += 1; invalid.players[0].abilities.contact = -1
        XCTAssertThrowsError(try store.commit(invalid, for: career, expectedRevision: world.revision))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), data)
        XCTAssertEqual(try Data(contentsOf: store.connectionURL(for: career.id)), connection)
    }

    func testGenericCommitRejectsAnOtherwiseValidEarlierWorldThatDeletesSavedChangeAndReceipts() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base), store = ManagerWorldStore(profileURL: base)
        let before = try ready(start(store, career: career), store: store, career: career)
        let saved = try store.changePitcher(change(before, career: career), for: career)
        let progressed = try advance(saved, store: store, career: career)
        var rewound = before; rewound.revision = progressed.revision + 1
        try rewound.validate(for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertThrowsError(try store.commit(rewound, for: career, expectedRevision: progressed.revision))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testTwoManualReceiptsMustCorrespondToTheirTwoExactChangesInOrder() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base), store = ManagerWorldStore(profileURL: base)
        let before = try ready(start(store, career: career), store: store, career: career), first = try change(before, career: career)
        let once = try store.changePitcher(first, for: career)
        let afterOwnHalf = try advance(once, store: store, career: career)
        let next = try ready(afterOwnHalf, store: store, career: career), second = try change(next, career: career)
        let twice = try store.changePitcher(second, for: career)
        var corrupt = twice
        let index = try XCTUnwrap(corrupt.play?.receipts.firstIndex { $0.id == second.id })
        let old = try XCTUnwrap(corrupt.play?.receipts[index])
        let duplicateFields = ManagerChangePitcherCommand(id: second.id, expectedRevision: second.expectedRevision,
            expectedGameDate: second.expectedGameDate, fixtureID: second.fixtureID, expectedEventCount: second.expectedEventCount,
            outgoingPitcherID: first.outgoingPitcherID, incomingPitcherID: first.incomingPitcherID)
        corrupt.play?.receipts[index] = ManagerPlayReceipt(command: .changePitcher(duplicateFields), resultRevision: old.resultRevision,
            resultingGameDate: old.resultingGameDate, resultEventCount: old.resultEventCount,
            closedDates: old.closedDates, closedFixtureIDs: old.closedFixtureIDs)
        let decoded = try JSONDecoder().decode(ManagerWorld.self, from: JSONEncoder().encode(corrupt))
        XCTAssertThrowsError(try decoded.validate(for: career))
        XCTAssertEqual(try store.load(for: career), twice)
    }

    func testGenericCommitRejectsOtherwiseValidCompletedTeamSnapshotRewrite() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("profiles.json"), career = try createCareer(base), store = ManagerWorldStore(profileURL: base)
        var completed = try start(store, career: career)
        for _ in 0..<20 { if completed.play?.activeMatch == nil { break }; completed = try advance(completed, store: store, career: career) }
        XCTAssertNil(completed.play?.activeMatch)
        let match = try XCTUnwrap(completed.play?.matches.first)
        let pitcherIndex = try XCTUnwrap(match.game.home.players.firstIndex { $0.role == .pitcher })
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(completed)) as? [String: Any])
        var play = try XCTUnwrap(object["play"] as? [String: Any]), matches = try XCTUnwrap(play["matches"] as? [[String: Any]])
        var game = try XCTUnwrap(matches[0]["game"] as? [String: Any]), home = try XCTUnwrap(game["home"] as? [String: Any])
        var players = try XCTUnwrap(home["players"] as? [[String: Any]]), ability = try XCTUnwrap(players[pitcherIndex]["abilities"] as? [String: Any])
        let contact = match.game.home.players[pitcherIndex].abilities.contact
        ability["contact"] = contact < 100 ? contact + 0.01 : contact - 0.01
        players[pitcherIndex]["abilities"] = ability; home["players"] = players; game["home"] = home
        matches[0]["game"] = game; play["matches"] = matches; object["play"] = play
        object["revision"] = completed.revision + 1
        let altered = try JSONDecoder().decode(ManagerWorld.self, from: JSONSerialization.data(withJSONObject: object))
        try altered.validate(for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertThrowsError(try store.commit(altered, for: career, expectedRevision: completed.revision))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }
}
