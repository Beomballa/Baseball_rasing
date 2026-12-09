import XCTest
@testable import BM

@MainActor final class ManagerLineupTests: XCTestCase {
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

    private func profile(_ team: String = "pro-stars") -> ManagerCareer {
        ManagerCareer(id: UUID(), name: "한지훈", teamID: team, leagueID: "domestic-first",
                      startDate: "2026-04-01", gameDate: "2026-04-01")
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("manager-lineup-unit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func save(_ lineup: ManagerLineup, in world: ManagerWorld, id: UUID = UUID()) -> ManagerSaveLineupCommand {
        ManagerSaveLineupCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate, lineup: lineup)
    }

    private func confirm(_ lineup: ManagerLineup, in world: ManagerWorld, id: UUID = UUID()) throws -> ManagerConfirmLineupCommand {
        ManagerConfirmLineupCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: try XCTUnwrap(world.nextFixture).id, lineup: lineup, starterID: try XCTUnwrap(lineup.rotation.first))
    }

    private func reordered(_ lineup: ManagerLineup) -> ManagerLineup {
        var copy = lineup
        copy.battingOrder.swapAt(0, 1)
        copy.rotation.swapAt(0, 1)
        return copy
    }

    private func assertConflict<T>(_ action: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) { error in
            guard case ManagerWorldError.conflict = error else {
                return XCTFail("Expected conflict, got \(error)", file: file, line: line)
            }
        }
    }

    func testConditionBandsAndOnlyKnownTrends() {
        let bands: [(Int, ManagerLineupCondition.Status)] = [
            (100, .fresh), (80, .fresh), (79, .normal), (60, .normal), (59, .caution),
            (40, .caution), (39, .rest), (20, .rest), (19, .strongRest), (0, .strongRest)
        ]
        for (value, status) in bands {
            let condition = ManagerLineupCondition(fatigue: 100 - value, previousFatigue: nil)
            XCTAssertEqual(condition.value, value)
            XCTAssertEqual(condition.status, status)
            XCTAssertNil(condition.change)
        }
        XCTAssertEqual(ManagerLineupCondition(fatigue: 48, previousFatigue: 53).change, 5)
        XCTAssertEqual(ManagerLineupCondition(fatigue: 53, previousFatigue: 53).change, 0)
        XCTAssertEqual(ManagerLineupCondition(fatigue: 63, previousFatigue: 55).change, -8)
    }

    func testConditionReadsOfficialOpeningRosterWithoutChangingSave() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile()
        var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let fresh = try store.open(for: career)
        XCTAssertTrue(ManagerLineupCondition.previousFatigueByPlayer(in: fresh).isEmpty)
        var seeded = fresh
        let playerIndex = try XCTUnwrap(seeded.players.firstIndex {
            $0.teamID == seeded.controlledClubID && $0.role == .batter
        })
        let id = seeded.players[playerIndex].id
        seeded.players[playerIndex].fatigue = 43
        seeded.revision += 1
        try store.commit(seeded, for: career, expectedRevision: fresh.revision)
        let lineup = ManagerLineupRules.suggest(in: seeded)
        let confirmation = try confirm(lineup, in: seeded)
        let prepared = try store.confirmFixture(confirmation, for: career)
        var playing = try store.startMatch(.init(id: UUID(), expectedRevision: prepared.revision,
            expectedGameDate: prepared.gameDate, fixtureID: confirmation.fixtureID, confirmationID: confirmation.id), for: career)
        XCTAssertTrue(ManagerLineupCondition.previousFatigueByPlayer(in: playing).isEmpty)
        for _ in 0..<20 {
            guard let active = playing.play?.activeMatch else { break }
            playing = try store.advanceMatch(.init(id: UUID(), expectedRevision: playing.revision,
                expectedGameDate: playing.gameDate, fixtureID: confirmation.fixtureID,
                expectedEventCount: active.game.events.count), for: career)
        }
        XCTAssertNil(playing.play?.activeMatch)
        let firstGame = try XCTUnwrap(playing.play?.match(fixtureID: confirmation.fixtureID))
        XCTAssertTrue(firstGame.game.complete)
        let foreignID = try XCTUnwrap(playing.players.first { $0.teamID != playing.controlledClubID }?.id)
        let readsBefore = writes
        let url = store.url(for: career.id)
        let before = try Data(contentsOf: url)
        let loaded = try XCTUnwrap(ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json")).load(for: career))
        let previous = ManagerLineupCondition.previousFatigueByPlayer(in: loaded)
        XCTAssertEqual(previous[id], 43)
        XCTAssertEqual(previous.count, 26)
        XCTAssertNil(previous[foreignID])
        XCTAssertEqual(writes, readsBefore)
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(loaded, playing)
    }

    func testExplicitSuggestionUsesRawAbilitiesStableIDsAndNeverWrites() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(); var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let world = try store.open(for: career), bytes = try Data(contentsOf: store.url(for: career.id))
        let rawSuggestion = ManagerLineupRules.suggest(in: world), rawRoster = world.roster(world.controlledClubID)
        for position in FieldPosition.allCases {
            let selected = try XCTUnwrap(rawRoster.first { $0.id == rawSuggestion.defense[position.rawValue] })
            XCTAssertEqual(selected.abilities.defense, rawRoster.filter { $0.role == .batter && $0.position == position.rawValue }
                .map { $0.abilities.defense }.max())
        }
        let dh = try XCTUnwrap(rawRoster.first { rawSuggestion.battingOrder.contains($0.id) && !Set(rawSuggestion.defense.values).contains($0.id) })
        XCTAssertEqual(dh.abilities.contact, rawRoster.filter { $0.role == .batter && !Set(rawSuggestion.defense.values).contains($0.id) }
            .map { $0.abilities.contact }.max())
        let stamina = rawSuggestion.rotation.compactMap { id in rawRoster.first { $0.id == id }?.abilities.stamina }
        XCTAssertEqual(stamina, Array(rawRoster.filter { $0.role == .pitcher }.map { $0.abilities.stamina }.sorted(by: >).prefix(5)))
        var tied = world
        for index in tied.players.indices where tied.players[index].teamID == tied.controlledClubID {
            tied.players[index].abilities.defense = 50
            tied.players[index].abilities.contact = 50
            tied.players[index].abilities.stamina = 50
        }
        let lineup = ManagerLineupRules.suggest(in: tied)
        XCTAssertTrue(ManagerLineupRules.issues(lineup, in: tied).isEmpty)
        XCTAssertEqual(ManagerLineupRules.suggest(in: tied), lineup)
        let roster = tied.roster(tied.controlledClubID)
        for position in FieldPosition.allCases {
            let expected = roster.filter { $0.role == .batter && $0.position == position.rawValue }
                .map(\.id).sorted { $0.uuidString < $1.uuidString }.first
            XCTAssertEqual(lineup.defense[position.rawValue], expected)
        }
        let reserve = roster.filter { $0.role == .batter && !Set(lineup.defense.values).contains($0.id) }
            .map(\.id).sorted { $0.uuidString < $1.uuidString }
        XCTAssertEqual(Set(lineup.battingOrder).subtracting(lineup.defense.values), Set(reserve.prefix(1)))
        XCTAssertEqual(lineup.battingOrder, lineup.battingOrder.sorted { $0.uuidString < $1.uuidString })
        XCTAssertEqual(lineup.rotation, Array(roster.filter { $0.role == .pitcher }.map(\.id)
            .sorted { $0.uuidString < $1.uuidString }.prefix(5)))
        XCTAssertEqual(roster.filter { $0.role == .pitcher && !lineup.rotation.contains($0.id) }.count, 7)
        XCTAssertEqual(roster.filter { $0.role == .batter && !lineup.battingOrder.contains($0.id) }.count, 5)
        XCTAssertNil(world.preparation); XCTAssertEqual(writes, 1)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testLineupRejectsDuplicatesWrongRolesMissingDefenseAndPrimaryPositionConflicts() throws {
        let world = try ManagerWorldGeneration.make(for: profile()), legal = ManagerLineupRules.suggest(in: world)
        XCTAssertTrue(ManagerLineupRules.issues(legal, in: world).isEmpty)
        var bad = legal; bad.battingOrder[1] = bad.battingOrder[0]
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        bad = legal; bad.battingOrder[0] = legal.rotation[0]
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        bad = legal; bad.battingOrder.removeLast()
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        bad = legal; bad.defense.removeValue(forKey: "SS")
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        bad = legal; bad.defense["DH"] = bad.battingOrder[0]
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        bad = legal; bad.defense["SS"] = legal.defense["CF"]
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        bad = legal
        let reserve = try XCTUnwrap(world.roster(world.controlledClubID).first { $0.role == .batter && !legal.battingOrder.contains($0.id) })
        bad.defense[reserve.position] = reserve.id
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        bad = legal; bad.rotation[1] = bad.rotation[0]
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        bad = legal; bad.rotation[0] = legal.battingOrder[0]
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        bad = legal; bad.rotation.removeLast()
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
    }

    func testOtherClubAndOtherManagerIDsCannotEnterControlledLineup() throws {
        let world = try ManagerWorldGeneration.make(for: profile()), legal = ManagerLineupRules.suggest(in: world)
        let foreign = try XCTUnwrap(world.players.first { $0.teamID != world.controlledClubID && $0.role == .batter })
        var bad = legal; bad.battingOrder[0] = foreign.id
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
        let other = try ManagerWorldGeneration.make(for: profile())
        bad = legal; bad.rotation[0] = try XCTUnwrap(other.roster(other.controlledClubID).first { $0.role == .pitcher }).id
        XCTAssertFalse(ManagerLineupRules.issues(bad, in: world).isEmpty)
    }

    func testAbsentPreparationLoadsLegacyBytesWithoutWritesAndMalformedStateIsRejected() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(); var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let world = try store.open(for: career), url = store.url(for: career.id)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        old.removeValue(forKey: "preparation")
        let legacy = try JSONSerialization.data(withJSONObject: old, options: [.sortedKeys])
        try legacy.write(to: url, options: .atomic)
        XCTAssertNil(try store.load(for: career)?.preparation); XCTAssertEqual(writes, 1)
        XCTAssertEqual(try Data(contentsOf: url), legacy)
        let lineup = ManagerLineupRules.suggest(in: world)
        var saved = world; saved.revision = 1
        saved.preparation = ManagerPreparationState(defaults: save(lineup, in: world))
        try saved.validate(for: career)
        var invalid = saved; invalid.preparation?.version = 99
        XCTAssertThrowsError(try invalid.validate(for: career))
        invalid = world; invalid.preparation = ManagerPreparationState(defaults: save(lineup, in: world))
        XCTAssertThrowsError(try invalid.validate(for: career))
        invalid = saved
        invalid.preparation?.defaults = ManagerSaveLineupCommand(id: UUID(), expectedRevision: -1,
            expectedGameDate: world.gameDate, lineup: lineup)
        XCTAssertThrowsError(try invalid.validate(for: career))
        invalid = saved
        invalid.preparation?.defaults = ManagerSaveLineupCommand(id: UUID(), expectedRevision: 0,
            expectedGameDate: "2026-04-07", lineup: lineup)
        XCTAssertThrowsError(try invalid.validate(for: career))
        let encoded = try JSONEncoder().encode(saved)
        var missingVersion = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var state = try XCTUnwrap(missingVersion["preparation"] as? [String: Any]); state.removeValue(forKey: "version")
        missingVersion["preparation"] = state
        let corrupt = try JSONSerialization.data(withJSONObject: missingVersion)
        try corrupt.write(to: url, options: .atomic)
        XCTAssertThrowsError(try store.load(for: career))
        XCTAssertEqual(try Data(contentsOf: url), corrupt)
    }

    func testDefaultsUseCASAndIdempotencyBeforeRevisionComparison() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(); var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let original = try store.open(for: career), lineup = ManagerLineupRules.suggest(in: original)
        let command = save(lineup, in: original), first = try store.saveDefaults(command, for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(first.revision, 1)
        XCTAssertEqual(try store.saveDefaults(command, for: career), first); XCTAssertEqual(writes, 2)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let identical = save(lineup, in: first)
        XCTAssertNotEqual(identical.id, command.id)
        XCTAssertEqual(try store.saveDefaults(identical, for: career), first)
        XCTAssertEqual(try store.load(for: career)?.revision, 1); XCTAssertEqual(writes, 2)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let changed = ManagerSaveLineupCommand(id: command.id, expectedRevision: command.expectedRevision,
            expectedGameDate: command.expectedGameDate, lineup: reordered(lineup))
        assertConflict(try store.saveDefaults(changed, for: career))
        assertConflict(try store.saveDefaults(save(lineup, in: original), for: career))
        let wrongDate = ManagerSaveLineupCommand(id: UUID(), expectedRevision: 1, expectedGameDate: "2026-04-07", lineup: lineup)
        assertConflict(try store.saveDefaults(wrongDate, for: career))
        let crossType = try confirm(lineup, in: first, id: command.id)
        assertConflict(try store.confirmFixture(crossType, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testAtomicDefaultWriteFailurePreservesWorldAndRetriesSameDraftOnce() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(), file = directory.appendingPathComponent("profiles.json")
        let baseline = Data("profile checkpoint".utf8); try baseline.write(to: file)
        var fail = false
        let store = ManagerWorldStore(profileURL: file, write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        let world = try store.open(for: career), original = try Data(contentsOf: store.url(for: career.id))
        let command = save(ManagerLineupRules.suggest(in: world), in: world)
        fail = true
        XCTAssertThrowsError(try store.saveDefaults(command, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), original)
        XCTAssertNil(try store.load(for: career)?.preparation)
        let saved = try store.saveDefaults(command, for: career)
        XCTAssertEqual(saved.revision, 1); XCTAssertEqual(saved.preparation?.defaults, command)
        XCTAssertEqual(try store.saveDefaults(command, for: career), saved)
        let savedBytes = try Data(contentsOf: store.url(for: career.id)), confirmation = try confirm(command.lineup, in: saved)
        fail = true
        XCTAssertThrowsError(try store.confirmFixture(confirmation, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), savedBytes)
        XCTAssertEqual(try store.load(for: career)?.preparation?.confirmations, [])
        XCTAssertEqual(try store.confirmFixture(confirmation, for: career).preparation?.confirmations, [confirmation])
        XCTAssertEqual(try Data(contentsOf: file), baseline)
    }

    func testUncertainCommittedDefaultsAndConfirmationRetryReadWithoutSecondWrite() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(); var failAfterWrite = false; var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
            if failAfterWrite { failAfterWrite = false; throw CocoaError(.fileWriteUnknown) }
        })
        let world = try store.open(for: career), lineup = ManagerLineupRules.suggest(in: world)
        let defaults = save(lineup, in: world)
        failAfterWrite = true
        XCTAssertThrowsError(try store.saveDefaults(defaults, for: career))
        let defaultBytes = try Data(contentsOf: store.url(for: career.id))
        let saved = try store.saveDefaults(defaults, for: career)
        XCTAssertEqual(writes, 2); XCTAssertEqual(saved.revision, 1)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), defaultBytes)
        let confirmation = try confirm(lineup, in: saved)
        failAfterWrite = true
        XCTAssertThrowsError(try store.confirmFixture(confirmation, for: career))
        let confirmedBytes = try Data(contentsOf: store.url(for: career.id))
        let confirmed = try store.confirmFixture(confirmation, for: career)
        XCTAssertEqual(writes, 3); XCTAssertEqual(confirmed.revision, 2)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), confirmedBytes)
    }

    func testConfirmationSnapshotSurvivesDefaultsChangesAndLaterWorldDateReads() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(), store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        let original = try store.open(for: career), lineup = ManagerLineupRules.suggest(in: original)
        let defaults = try store.saveDefaults(save(lineup, in: original), for: career)
        let command = try confirm(lineup, in: defaults)
        let confirmed = try store.confirmFixture(command, for: career)
        let changed = try store.saveDefaults(save(reordered(lineup), in: confirmed), for: career)
        XCTAssertEqual(changed.preparation?.confirmations, [command])
        XCTAssertEqual(changed.preparation?.defaults?.lineup, reordered(lineup))
        XCTAssertEqual(changed.preparation?.confirmations.first?.lineup, lineup)
        var later = changed; later.gameDate = "2026-04-07"; later.revision += 1
        try store.commit(later, for: career, expectedRevision: changed.revision)
        XCTAssertEqual(try store.load(for: career)?.preparation?.confirmations, [command])
        XCTAssertEqual(try store.confirmFixture(command, for: career), later)
    }

    func testSameFixtureReconfirmationReplacesSnapshotAndOldCommandCannotReapply() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(); var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let original = try store.open(for: career), lineup = ManagerLineupRules.suggest(in: original)
        let old = try confirm(lineup, in: original), first = try store.confirmFixture(old, for: career)
        let replacement = try confirm(reordered(lineup), in: first)
        let second = try store.confirmFixture(replacement, for: career)
        XCTAssertEqual(second.preparation?.confirmations, [replacement])
        XCTAssertEqual(second.revision, 2)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(try store.confirmFixture(replacement, for: career), second)
        let identical = try confirm(replacement.lineup, in: second)
        XCTAssertNotEqual(identical.id, replacement.id)
        XCTAssertEqual(try store.confirmFixture(identical, for: career), second)
        XCTAssertEqual(try store.load(for: career)?.revision, 2); XCTAssertEqual(writes, 3)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let staleIdentical = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: first.revision,
            expectedGameDate: first.gameDate, fixtureID: replacement.fixtureID,
            lineup: replacement.lineup, starterID: replacement.starterID)
        assertConflict(try store.confirmFixture(staleIdentical, for: career))
        assertConflict(try store.confirmFixture(old, for: career))
        let altered = ManagerConfirmLineupCommand(id: replacement.id, expectedRevision: replacement.expectedRevision,
            expectedGameDate: replacement.expectedGameDate, fixtureID: replacement.fixtureID,
            lineup: replacement.lineup, starterID: replacement.lineup.rotation[1])
        assertConflict(try store.confirmFixture(altered, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testConfirmationRejectsWrongFixtureStarterAndInvalidSavedReceiptsWithoutWriting() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(), store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        let world = try store.open(for: career), lineup = ManagerLineupRules.suggest(in: world)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        let wrongFixtures = [UUID(), world.controlledFixtures[1].id,
                             try XCTUnwrap(world.fixtures.first { !$0.includes(world.controlledClubID) }).id]
        for fixtureID in wrongFixtures {
            let command = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: 0, expectedGameDate: world.gameDate,
                fixtureID: fixtureID, lineup: lineup, starterID: lineup.rotation[0])
            XCTAssertThrowsError(try store.confirmFixture(command, for: career))
        }
        let nonRotation = try XCTUnwrap(world.roster(world.controlledClubID).first { $0.role == .pitcher && !lineup.rotation.contains($0.id) })
        let invalid = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: 0, expectedGameDate: world.gameDate,
            fixtureID: try XCTUnwrap(world.nextFixture).id, lineup: lineup, starterID: nonRotation.id)
        XCTAssertThrowsError(try store.confirmFixture(invalid, for: career))
        let good = try confirm(lineup, in: world)
        var saved = world; saved.revision = 1
        saved.preparation = ManagerPreparationState(defaults: nil, confirmations: [good, good])
        XCTAssertThrowsError(try saved.validate(for: career))
        saved.preparation = ManagerPreparationState(defaults: save(lineup, in: world, id: good.id), confirmations: [good])
        XCTAssertThrowsError(try saved.validate(for: career))
        saved.preparation = ManagerPreparationState(defaults: nil, confirmations: [invalid])
        XCTAssertThrowsError(try saved.validate(for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        _ = try store.confirmFixture(good, for: career)
        let validBytes = try Data(contentsOf: store.url(for: career.id))
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: validBytes) as? [String: Any])
        var preparation = try XCTUnwrap(file["preparation"] as? [String: Any])
        var confirmations = try XCTUnwrap(preparation["confirmations"] as? [[String: Any]])
        confirmations[0]["fixtureID"] = world.controlledFixtures[1].id.uuidString
        preparation["confirmations"] = confirmations; file["preparation"] = preparation
        let tampered = try JSONSerialization.data(withJSONObject: file, options: [.sortedKeys])
        try tampered.write(to: store.url(for: career.id), options: .atomic)
        XCTAssertThrowsError(try store.load(for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), tampered)
    }

    func testMissingAndCorruptWorldsAreNeverRegeneratedByLineupCommands() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = profile(); var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let world = try ManagerWorldGeneration.make(for: career), lineup = ManagerLineupRules.suggest(in: world)
        let defaults = save(lineup, in: world), confirmation = try confirm(lineup, in: world)
        XCTAssertThrowsError(try store.saveDefaults(defaults, for: career))
        XCTAssertThrowsError(try store.confirmFixture(confirmation, for: career)); XCTAssertEqual(writes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
        _ = try store.open(for: career)
        try FileManager.default.removeItem(at: store.url(for: career.id))
        XCTAssertThrowsError(try store.saveDefaults(defaults, for: career))
        XCTAssertThrowsError(try store.confirmFixture(confirmation, for: career)); XCTAssertEqual(writes, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: career.id).path))
        let corrupt = Data("corrupt lineup world".utf8)
        try corrupt.write(to: store.url(for: career.id), options: .atomic)
        XCTAssertThrowsError(try store.saveDefaults(defaults, for: career))
        XCTAssertThrowsError(try store.confirmFixture(confirmation, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), corrupt); XCTAssertEqual(writes, 1)
    }

    func testCommandsPreservePlayersFixturesDatesRulesProfileAndOtherManagerBytes() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("profiles.json"), profiles = ManagerCareerStore(url: file)
        var draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = "pro-stars"
        let career = try profiles.create(draft)
        draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = "pro-gears"
        let other = try profiles.create(draft)
        let profileBytes = try Data(contentsOf: file), store = ManagerWorldStore(profileURL: file)
        let original = try store.open(for: career)
        _ = try store.open(for: other)
        let otherBytes = try Data(contentsOf: store.url(for: other.id))
        let lineup = ManagerLineupRules.suggest(in: original)
        let defaults = try store.saveDefaults(save(lineup, in: original), for: career)
        let result = try store.confirmFixture(try confirm(lineup, in: defaults), for: career)
        var restored = result; restored.preparation = original.preparation; restored.revision = original.revision
        XCTAssertEqual(restored, original)
        XCTAssertEqual(try Data(contentsOf: file), profileBytes)
        XCTAssertEqual(try Data(contentsOf: store.url(for: other.id)), otherBytes)
        XCTAssertEqual(try ManagerWorldStore(profileURL: file).load(for: career), result)
        let evidence = XCTAttachment(string: "manager=\(career.id)\nworld=\(result.id)\nfixture=\(try XCTUnwrap(result.nextFixture).id)\nrevision=\(result.revision)\ndate=\(result.gameDate)\nbatting=\(lineup.battingOrder.map(\.uuidString).joined(separator: ","))\nrotation=\(lineup.rotation.map(\.uuidString).joined(separator: ","))")
        evidence.name = "saved-lineup-identities"; evidence.lifetime = .keepAlways; add(evidence)
    }
}

extension ManagerLineupTests {
    func testFixedWeeklyQuoteSplitsPartialAndLeapSeasons() throws {
        let budget = ManagerTransferBalance(cash: 900_000_000, committed: 400_000_000, paid: 100_000_000,
            held: 90_000_000, heldPayroll: 60_000_000, payrollLimit: 1_000_000_000, feesIn: 0, feesOut: 0)
        let date = "2026-06-26"
        let weekly = 7_000_000
        let first = ManagerTransferAnnualQuote(year: 2026, days: 189, commitment: 189_000_000, payrollHeadroom: 351_000_000)
        let second = ManagerTransferAnnualQuote(year: 2027, days: 365, commitment: 365_000_000, payrollHeadroom: nil)
        let third = ManagerTransferAnnualQuote(year: 2028, days: 366, commitment: 366_000_000, payrollHeadroom: nil)
        for (length, expected) in [(ManagerTransferQuoteLength.current, [first]), (.twoSeasons, [first,second]),
                                   (.threeSeasons, [first,second,third])] {
            XCTAssertEqual(try ManagerTransferRules.annualQuote(weekly, from: date, length: length, currentBudget: budget), expected)
        }
        let unbudgeted = try ManagerTransferRules.annualQuote(weekly, from: date, length: .threeSeasons, currentBudget: nil)
        XCTAssertTrue(unbudgeted.allSatisfy { $0.payrollHeadroom == nil })
        XCTAssertEqual(unbudgeted.map(\.commitment), [189_000_000,365_000_000,366_000_000])
    }

    func testFixedWeeklyQuoteUsesInclusiveDatesAndWholeWonRounding() throws {
        let budget = ManagerTransferBalance(cash: 0, committed: 200, paid: 0, held: 100, heldPayroll: 100,
            payrollLimit: 250, feesIn: 0, feesOut: 0)
        let rows = try ManagerTransferRules.annualQuote(100, from: "2026-12-31", length: .threeSeasons, currentBudget: budget)
        XCTAssertEqual(rows.map(\.days), [1,365,366])
        XCTAssertEqual(rows.map(\.commitment), [15,5215,5229])
        XCTAssertEqual(rows.first?.payrollHeadroom, -65)
        XCTAssertEqual(rows.first?.commitment, try ManagerTransferRules.weeklyCommitment(100,from: "2026-12-31"))
        XCTAssertThrowsError(try ManagerTransferRules.annualQuote(0,from: "2026-06-26",length: .current,currentBudget: nil))
        XCTAssertThrowsError(try ManagerTransferRules.annualQuote(100,from: "2025-12-31",length: .current,currentBudget: nil))
    }

    func testDomesticTransferSettlementConnectsBothPayrollsAndPreservesPlayedGames() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let manager = profile()
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        var world = try store.open(for: manager)
        XCTAssertFalse(ManagerTransferRules.isOpen(world))
        func advance(_ kind: ManagerAdvanceDateKind) throws {
            world = try store.advanceDate(.init(id: UUID(),expectedRevision:world.revision,
                expectedGameDate:world.gameDate,kind:kind),for:manager)
        }
        func play() throws {
            let lineup = ManagerLineupRules.suggest(in:world)
            let command = try confirm(lineup,in:world)
            world = try store.confirmFixture(command,for:manager)
            world = try store.startMatch(.init(id: UUID(),expectedRevision:world.revision,
                expectedGameDate:world.gameDate,fixtureID:command.fixtureID,confirmationID:command.id),for:manager)
            for _ in 0..<20 {
                guard let running = world.play?.activeMatch else { break }
                world = try store.advanceMatch(.init(id:UUID(),expectedRevision:world.revision,
                    expectedGameDate:world.gameDate,fixtureID:command.fixtureID,
                    expectedEventCount:running.game.events.count),for:manager)
            }
            XCTAssertNil(world.play?.activeMatch)
        }
        func apply(_ action: ManagerTransferAction) throws {
            world = try store.transfer(.init(id:UUID(),revision:world.revision,date:world.gameDate,action:action),for:manager)
        }
        for round in 1...15 {
            try play()
            try advance(round < 15 ? .nextGameDate : .oneDay)
        }
        XCTAssertTrue(ManagerTransferRules.isOpen(world))
        let recorded = try XCTUnwrap(world.play?.matches)
        XCTAssertEqual(recorded.count,75)
        let finance = try XCTUnwrap(world.finances)
        world = try store.saveTrainingPlan(.init(id:UUID(),expectedRevision:world.revision,
            expectedGameDate:world.gameDate,plan:.init()),for:manager)
        let our = world.controlledClubID
        let sale = try XCTUnwrap(ManagerTransferRules.incoming(in:world).first)
        let priorSeller = try ManagerTransferRules.balance(in:world,team:our)
        let priorBuyer = try ManagerTransferRules.balance(in:world,team:sale.buyerID)
        let released = try ManagerTransferRules.releasedSalary(for:sale,in:world)
        let command = ManagerTransferCommand(id:UUID(),revision:world.revision,date:world.gameDate,action:.accept(sale))
        world = try store.transfer(command,for:manager)
        XCTAssertEqual(world,try store.transfer(command,for:manager))
        XCTAssertEqual(world.roster(our).count,25)
        XCTAssertFalse(world.ownedRoster(our).contains { $0.id == sale.playerID })
        XCTAssertEqual(world.roster(sale.buyerID).count,26)
        XCTAssertTrue(world.ownedRoster(sale.buyerID).contains { $0.id == sale.playerID })
        let ourSale = try ManagerTransferRules.balance(in:world,team:our)
        let theirs = try ManagerTransferRules.balance(in:world,team:sale.buyerID)
        XCTAssertEqual(ourSale.cash,priorSeller.cash+sale.fee)
        XCTAssertEqual(theirs.cash,priorBuyer.cash-sale.fee)
        XCTAssertEqual(ourSale.remaining,priorSeller.remaining-released)
        XCTAssertEqual(ourSale.paid,priorSeller.paid)
        XCTAssertEqual(theirs.paid,priorBuyer.paid)
        XCTAssertEqual(world.finances,finance)
        let candidates = world.rules.teamIDs.filter { $0 != our }.flatMap { world.roster($0) }.map {
            ManagerTransferRules.conditions(for:$0,in:world,buyer:our)
        }
        let purchase = try XCTUnwrap(candidates.first { terms in
            (try? ManagerTransferRules.proposedChanges(terms,in:world)) != nil &&
            (try? ManagerTransferRules.requireBudget(terms,in:world)) != nil
        })
        XCTAssertNil(ManagerTransferRules.offerForQuote(purchase, length: .twoSeasons, in: world))
        XCTAssertNil(ManagerTransferRules.offerForQuote(purchase, length: .threeSeasons, in: world))
        let beforeQuote = world
        let balance = try ManagerTransferRules.balance(in: world, team: our)
        let future = try ManagerTransferRules.annualQuote(purchase.weekly, from: world.gameDate,
                                                          length: .threeSeasons, currentBudget: balance)
        XCTAssertNotNil(future[0].payrollHeadroom)
        XCTAssertTrue(future.dropFirst().allSatisfy { $0.payrollHeadroom == nil })
        XCTAssertEqual(try store.load(for: manager), beforeQuote)
        let productionOffer = try XCTUnwrap(ManagerTransferRules.offerForQuote(purchase, length: .current, in: world))
        XCTAssertEqual(productionOffer, .offer(purchase))
        try apply(productionOffer)
        let offer = try XCTUnwrap(ManagerTransferRules.openOffers(in:world).first)
        let held = try ManagerTransferRules.balance(in:world,team:our)
        XCTAssertEqual(held.cash,ourSale.cash)
        XCTAssertEqual(held.held,purchase.fee + (try ManagerTransferRules.weeklyCommitment(purchase.weekly,from:world.gameDate)))
        XCTAssertThrowsError(try apply(.confirm(offer.id,reserve:nil)))
        try advance(.oneDay)
        try apply(.confirm(offer.id,reserve:nil))
        XCTAssertEqual(try ManagerTransferRules.balance(in:world,team:our).held,0)
        XCTAssertEqual(world.roster(our).count,26)
        XCTAssertTrue(world.roster(our).contains { $0.id == purchase.playerID })

        let full = world.roster(our)
        let replacement = try XCTUnwrap(world.rules.teamIDs.filter { $0 != our }.flatMap { world.roster($0) }
            .lazy.compactMap { player -> ManagerTransferTerms? in
                var terms = ManagerTransferRules.conditions(for: player,in: world,buyer: our)
                guard let reserve = full.first(where: { $0.position == player.position && $0.id != purchase.playerID }),
                      (try? ManagerTransferRules.requireBudget(terms,in: world)) != nil else { return nil }
                terms.buyerReserveID = reserve.id
                return (try? ManagerTransferRules.proposedChanges(terms,in: world)) != nil ? terms : nil
            }.first)
        let reserveID = try XCTUnwrap(replacement.buyerReserveID)
        let payrollBefore = try ManagerTransferRules.balance(in:world,team:our)
        var missingReserve = replacement
        missingReserve.buyerReserveID = nil
        let beforeInvalid = world
        XCTAssertThrowsError(try apply(.offer(missingReserve))) { error in
            XCTAssertEqual(error as? ManagerTransferError,.illegalRoster)
        }
        XCTAssertEqual(try store.load(for:manager),beforeInvalid)
        try apply(.offer(replacement))
        let fullOffer = try XCTUnwrap(ManagerTransferRules.openOffers(in:world).first)
        try advance(.oneDay)
        let additionalSalary = try ManagerTransferRules.weeklyCommitment(replacement.weekly,from:world.gameDate)
        try apply(.confirm(fullOffer.id,reserve:reserveID))
        XCTAssertEqual(world.roster(our).count,26)
        XCTAssertTrue(world.roster(our).contains { $0.id == replacement.playerID })
        XCTAssertFalse(world.roster(our).contains { $0.id == reserveID })
        XCTAssertTrue(world.ownedRoster(our).contains { $0.id == reserveID })
        XCTAssertEqual(try ManagerTransferRules.balance(in:world,team:our).committed,payrollBefore.committed + additionalSalary)
        XCTAssertEqual(world.play?.matches,recorded)
        XCTAssertEqual(try store.load(for:manager),world)
        try advance(.nextGameDate)
        try play()
        let games = try XCTUnwrap(world.play?.matches)
        XCTAssertEqual(Array(games.prefix(recorded.count)),recorded)
        XCTAssertTrue(games.suffix(5).contains {
            $0.game.fixture.includes(our) && ($0.game.home.player(purchase.playerID) != nil || $0.game.away.player(purchase.playerID) != nil)
        })
    }
}

extension ManagerLineupTests {
    func testNextSeasonBudgetOnlyFillsTheApprovedMinimum() throws {
        let band = ManagerClubFunding(teamID: "pro-stars", openingCash: 0, payrollLimit: 100, salaries: [])
        let needed = ManagerSeasonOpeningBudget.make(cash: 80, closingPayroll: 35, expectedPayroll: 75, account: band)
        XCTAssertEqual(needed.carriedCash, 45)
        XCTAssertEqual(needed.assistance, 50)
        XCTAssertEqual(needed.account.openingCash, 95)
        XCTAssertEqual(needed.account.payrollLimit, 100)
        let sufficient = ManagerSeasonOpeningBudget.make(cash: 150, closingPayroll: 15, expectedPayroll: 75, account: band)
        XCTAssertEqual(sufficient.assistance, 0)
        XCTAssertEqual(sufficient.account.openingCash, 135)
    }

    func testOfficial150GamesRollOverTo2027AndRestoreExact2026History() throws {
        executionTimeAllowance = 600
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("profiles.json")
        var draft = ManagerDraft()
        draft.name = "한지훈"; draft.teamID = "pro-stars"
        let manager = try ManagerCareerStore(url: file).create(draft)
        let store = ManagerWorldStore(profileURL: file)
        var world = try store.open(for: manager)
        let rejected = ManagerSeasonOpeningCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate)
        XCTAssertThrowsError(try store.openNextSeason(rejected, for: manager))
        func play() throws {
            let lineup = ManagerLineupRules.suggest(in: world)
            let command = try confirm(lineup, in: world)
            world = try store.confirmFixture(command, for: manager)
            world = try store.startMatch(.init(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: command.fixtureID, confirmationID: command.id), for: manager)
            for _ in 0..<20 {
                guard let active = world.play?.activeMatch else { break }
                world = try store.advanceMatch(.init(id: UUID(), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, fixtureID: command.fixtureID,
                    expectedEventCount: active.game.events.count), for: manager)
            }
            XCTAssertNil(world.play?.activeMatch)
        }
        func advance(_ kind: ManagerAdvanceDateKind) throws {
            world = try store.advanceDate(.init(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, kind: kind), for: manager)
        }
        for round in 1...30 {
            try play()
            try advance(round == 15 || round == 30 ? .oneDay : .nextGameDate)
            if round == 15 {
                let sale = try XCTUnwrap(ManagerTransferRules.incoming(in: world).first)
                world = try store.transfer(.init(id: UUID(), revision: world.revision,
                    date: world.gameDate, action: .accept(sale)), for: manager)
                try advance(.nextGameDate)
            }
            if round % 10 == 0 {
                print("SEASON_ROLLOVER_FIXTURES round=\(round) completed=\(world.play?.matches.count ?? 0)")
            }
        }
        let old = world
        XCTAssertEqual(old.play?.completedFixtureIDs().count, 150)
        XCTAssertTrue(old.canOpenNextSeason)
        let finalRecords = try ManagerSeasonRecords.snapshot(in: old)
        let oldBytes = try Data(contentsOf: store.url(for: manager.id))
        let command = ManagerSeasonOpeningCommand(id: UUID(), expectedRevision: old.revision, expectedGameDate: old.gameDate)
        let failing = ManagerWorldStore(profileURL: file, write: { _, _ in throw CocoaError(.fileWriteUnknown) })
        XCTAssertThrowsError(try failing.openNextSeason(command, for: manager))
        XCTAssertEqual(try Data(contentsOf: store.url(for: manager.id)), oldBytes)
        world = try store.openNextSeason(command, for: manager)
        let opening = world
        let bridge = try XCTUnwrap(world.seasonRollover)
        XCTAssertEqual(world.seasonYear, 2027)
        XCTAssertEqual(world.gameDate, "2027-04-01")
        XCTAssertEqual(world.revision, old.revision + 1)
        XCTAssertEqual(world.players, old.players)
        XCTAssertEqual(world.battingSides, old.battingSides)
        XCTAssertEqual(world.coachStaff, old.coachStaff)
        XCTAssertEqual(world.ownedRoster(manager.teamID), old.ownedRoster(manager.teamID))
        XCTAssertEqual(world.roster(manager.teamID), old.roster(manager.teamID))
        XCTAssertNil(world.play)
        XCTAssertEqual(world.fixtures.count, 150)
        XCTAssertTrue(Set(world.fixtures.map(\.id)).isDisjoint(with: Set(old.fixtures.map(\.id))))
        XCTAssertEqual(try bridge.archiveBytes(), oldBytes)
        XCTAssertEqual(try bridge.previousWorld(for: manager), old)
        XCTAssertEqual(try ManagerSeasonRecords.snapshot(in: bridge.previousWorld(for: manager)), finalRecords)
        XCTAssertEqual(bridge.budgets.count, 10)
        for row in bridge.budgets {
            let pre = try ManagerTransferRules.balance(in: old, team: row.account.teamID)
            XCTAssertEqual(row.carriedCash, pre.cash - pre.remaining)
            XCTAssertEqual(row.assistance, max(0, row.expectedPayroll + row.account.payrollLimit / 5 - row.carriedCash))
            XCTAssertEqual(row.account.openingCash, row.carriedCash + row.assistance)
            XCTAssertEqual(row.account.payrollLimit, pre.payrollLimit)
        }
        XCTAssertTrue(bridge.closedPayrollMonths.contains("2026-12-31"))
        XCTAssertEqual(try store.openNextSeason(command, for: manager), opening)
        let cold = ManagerWorldStore(profileURL: file)
        XCTAssertEqual(try cold.load(for: manager), opening)
        let conflict = ManagerSeasonOpeningCommand(id: UUID(), expectedRevision: old.revision, expectedGameDate: old.gameDate)
        XCTAssertThrowsError(try cold.openNextSeason(conflict, for: manager))
        try play()
        XCTAssertEqual(world.play?.completedFixtureIDs().count, 5)
        try advance(.oneDay)
        XCTAssertEqual(world.gameDate, "2027-04-02")
        XCTAssertEqual(world.seasonRollover, bridge)
        XCTAssertEqual(try cold.load(for: manager), world)
        XCTAssertEqual(try cold.openNextSeason(command, for: manager), world)
        XCTAssertEqual(try bridge.previousWorld(for: manager), old)

        let budget = try ManagerTransferRules.balance(in: opening, team: manager.teamID)
        let quote = try ManagerTransferRules.annualQuote(7_000_000, from: "2027-06-26", length: .twoSeasons,
                                                         currentBudget: budget, seasonYear: opening.seasonYear)
        XCTAssertEqual(quote.map(\.year), [2027, 2028])
        XCTAssertEqual(quote.map(\.commitment), [189_000_000, 366_000_000])
        XCTAssertNotNil(quote[0].payrollHeadroom)
        XCTAssertNil(quote[1].payrollHeadroom)

        // Export only these newly generated QA files to seed both UI checks from identical bytes.
        for (name, bytes) in [("rollover-ui-profile", try Data(contentsOf: file)),
                              ("rollover-ui-closed-world", oldBytes),
                              ("rollover-ui-connection", try Data(contentsOf: store.connectionURL(for: manager.id)))] {
            let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.json")
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
    }
}
