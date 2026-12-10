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

    func testOfficialSeasonsRollOverWithApprovedMultiYearOfferAndOpeningPayroll() throws {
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
        func play(verifyApprovalWriteFailure: Bool = false) throws {
            let lineup = ManagerLineupRules.suggest(in: world)
            let command = try confirm(lineup, in: world)
            world = try store.confirmFixture(command, for: manager)
            world = try store.startMatch(.init(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: command.fixtureID, confirmationID: command.id), for: manager)
            for _ in 0..<20 {
                guard let active = world.play?.activeMatch else { break }
                let advance = ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, fixtureID: command.fixtureID, expectedEventCount: active.game.events.count)
                if verifyApprovalWriteFailure {
                    var projected = active.game
                    try ManagerMatchEngine.advanceHalfInning(&projected)
                    if projected.complete {
                        let url = store.url(for: manager.id)
                        let before = try Data(contentsOf: url)
                        let previous = world
                        let failing = ManagerWorldStore(profileURL: file, write: { _, _ in
                            throw CocoaError(.fileWriteUnknown)
                        })
                        XCTAssertThrowsError(try failing.advanceMatch(advance, for: manager))
                        XCTAssertEqual(try Data(contentsOf: url), before)
                        XCTAssertEqual(try failing.load(for: manager), previous)
                        world = try store.advanceMatch(advance, for: manager)
                        XCTAssertEqual(try store.advanceMatch(advance, for: manager), world)
                        return
                    }
                }
                world = try store.advanceMatch(advance, for: manager)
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

        // Reach the official 2027 round with normal commands, not a seeded approval.
        for _ in 2...14 {
            try advance(.nextGameDate)
            try play()
        }
        XCTAssertEqual(world.play?.completedFixtureIDs().count, 70)
        XCTAssertTrue(world.play?.receipts.allSatisfy { $0.approvedFuturePayrollLimit == nil } == true)
        try advance(.nextGameDate)
        XCTAssertEqual(world.nextFixture?.round, 15)
        let financeAtRound15 = world.finances
        let availableBefore = try ManagerTransferRules.balance(in: world, team: manager.teamID).available
        try play(verifyApprovalWriteFailure: true)
        let last = try XCTUnwrap(world.play?.receipts.last)
        let limit = try XCTUnwrap(last.approvedFuturePayrollLimit)
        XCTAssertEqual(world.play?.completedFixtureIDs().count, 75)
        XCTAssertEqual(limit.year, 2028)
        XCTAssertEqual(limit.clubs, financeAtRound15?.accounts.map { .init(teamID: $0.teamID, limitWon: $0.payrollLimit) })
        XCTAssertEqual(world.finances, financeAtRound15)
        XCTAssertEqual(try ManagerTransferRules.balance(in: world, team: manager.teamID).available, availableBefore)
        XCTAssertEqual(try ManagerWorldStore(profileURL: file).load(for: manager), world)
        let transferMarketQuote = try ManagerTransferRules.annualQuote(7_000_000, from: world.gameDate,
            length: .twoSeasons, currentBudget: budget, seasonYear: world.seasonYear)
        XCTAssertNil(transferMarketQuote[1].payrollHeadroom)
        try advance(.oneDay)
        XCTAssertEqual(world.play?.receipts.compactMap(\.approvedFuturePayrollLimit), [limit])

        // Legacy bytes without a marker remain readable and are never backfilled on read or date advance.
        let worldURL = store.url(for: manager.id)
        let approvedMarketBytes = try Data(contentsOf: worldURL)
        var legacy = world
        let approvalIndex = try XCTUnwrap(legacy.play?.receipts.firstIndex { $0.id == last.id })
        legacy.play?.receipts[approvalIndex].approvedFuturePayrollLimit = nil
        let legacyBytes = try JSONEncoder().encode(legacy)
        try legacyBytes.write(to: worldURL, options: .atomic)
        XCTAssertEqual(try cold.load(for: manager), legacy)
        XCTAssertEqual(try Data(contentsOf: worldURL), legacyBytes)
        let legacyMoved = try cold.advanceDate(.init(id: UUID(), expectedRevision: legacy.revision,
            expectedGameDate: legacy.gameDate, kind: .nextGameDate), for: manager)
        XCTAssertTrue(legacyMoved.play?.receipts.allSatisfy { $0.approvedFuturePayrollLimit == nil } == true)

        let legacyState = try XCTUnwrap(cold.load(for: manager))
        XCTAssertNil(ManagerTransferRules.futureLimit(in: legacyState, team: manager.teamID))
        // Restore the exact round-15 test copy. The disposable legacy copy above never gained authority to send.
        let beforeMarket = world
        try approvedMarketBytes.write(to: worldURL, options: .atomic)
        let own = manager.teamID
        let reserve = world.roster(own).count >= 26 ? world.roster(own).last?.id : nil
        let candidates = world.rules.teamIDs.filter { $0 != own }.flatMap { world.roster($0) }
        let terms = try XCTUnwrap(candidates.lazy.compactMap { player -> ManagerTransferTerms? in
            let asking = ManagerTransferRules.conditions(for: player, in: world, buyer: own)
            guard asking.weekly <= 7_000_000 else { return nil }
            let terms = ManagerTransferTerms(playerID: asking.playerID, buyerID: asking.buyerID,
                sellerID: asking.sellerID, fee: asking.fee, weekly: 7_000_000, role: asking.role,
                buyerReserveID: reserve, guaranteeThroughYear: 2028)
            guard (try? ManagerTransferRules.proposedChanges(terms, in: world)) != nil,
                  (try? ManagerTransferRules.requireBudget(terms, in: world)) != nil else { return nil }
            return terms
        }.first)
        XCTAssertNil(ManagerTransferRules.offerForQuote(terms, length: .twoSeasons, in: legacy))
        XCTAssertNil(try ManagerTransferRules.annualQuote(for: terms, length: .twoSeasons, in: legacy,
            currentBudget: nil).last?.payrollHeadroom)
        let action = try XCTUnwrap(ManagerTransferRules.offerForQuote(terms, length: .twoSeasons, in: world))
        XCTAssertEqual(action, .offer(terms))
        let longer = try ManagerTransferRules.annualQuote(for: terms, length: .threeSeasons, in: world, currentBudget: nil)
        XCTAssertEqual(longer.last?.year, 2029)
        XCTAssertNil(longer.last?.payrollHeadroom)
        let headroom = try XCTUnwrap(ManagerTransferRules.futureHeadroom(for: terms, in: world))
        XCTAssertGreaterThanOrEqual(headroom, 0)
        XCTAssertEqual(try ManagerTransferRules.annualQuote(for: terms, length: .twoSeasons, in: world,
            currentBudget: nil).last?.commitment, 366_000_000)
        let budgetBefore = try ManagerTransferRules.balance(in: world, team: own)
        func transfer(_ action: ManagerTransferAction) throws -> ManagerTransferCommand {
            let command = ManagerTransferCommand(id: UUID(), revision: world.revision, date: world.gameDate, action: action)
            world = try store.transfer(command, for: manager)
            return command
        }
        let first = try transfer(action)
        XCTAssertEqual(try ManagerTransferRules.balance(in: world, team: own).cash, budgetBefore.cash)
        XCTAssertEqual(try ManagerTransferRules.futureHeadroom(for: terms, in: world), headroom - 366_000_000)
        XCTAssertEqual(try ManagerTransferRules.futureHeadroom(for: terms, in: world, ignoring: first.id), headroom)
        _ = try transfer(.withdraw(first.id))
        XCTAssertEqual(try ManagerTransferRules.futureHeadroom(for: terms, in: world), headroom)
        let offered = try transfer(action)
        XCTAssertEqual(try cold.load(for: manager), world)
        try advance(.oneDay)
        let confirming = ManagerTransferCommand(id: UUID(), revision: world.revision, date: world.gameDate,
                                               action: .confirm(offered.id, reserve: reserve))
        let beforeTransfer = try Data(contentsOf: worldURL)
        XCTAssertThrowsError(try failing.transfer(confirming, for: manager))
        XCTAssertEqual(try Data(contentsOf: worldURL), beforeTransfer)
        world = try store.transfer(confirming, for: manager)
        XCTAssertEqual(try store.transfer(confirming, for: manager), world)
        XCTAssertTrue(ManagerTransferRules.openOffers(in: world).isEmpty)
        XCTAssertEqual(try ManagerTransferRules.balance(in: world, team: own).cash, budgetBefore.cash - terms.fee)
        XCTAssertEqual(world.play?.matches, beforeMarket.play?.matches)
        XCTAssertEqual(ManagerTransferRules.carryContracts(in: world), [.init(dealID: confirming.id, terms: terms)])
        let expiryTerms = try XCTUnwrap(candidates.lazy.compactMap { player -> ManagerTransferTerms? in
            guard player.id != terms.playerID else { return nil }
            var candidate = ManagerTransferRules.conditions(for: player, in: world, buyer: own)
            candidate.buyerReserveID = world.roster(own).last?.id
            candidate.guaranteeThroughYear = 2028
            guard (try? ManagerTransferRules.proposedChanges(candidate, in: world)) != nil,
                  (try? ManagerTransferRules.requireBudget(candidate, in: world)) != nil else { return nil }
            return candidate
        }.first)
        let expiring = try transfer(.offer(expiryTerms))
        XCTAssertEqual(ManagerTransferRules.openOffers(in: world).map(\.id), [expiring.id])
        for round in 16...30 {
            try advance(.nextGameDate)
            if round == 17 {
                XCTAssertFalse(ManagerTransferRules.isOpen(world))
                XCTAssertTrue(ManagerTransferRules.openOffers(in: world).isEmpty)
                XCTAssertEqual(try ManagerTransferRules.balance(in: world, team: own).held, 0)
                XCTAssertEqual(ManagerTransferRules.carryContracts(in: world).map(\.dealID), [confirming.id])
            }
            try play()
            if round % 5 == 0 { print("MULTIYEAR_FIXTURES year=2027 round=\(round) completed=\(world.play?.matches.count ?? 0)") }
        }
        try advance(.oneDay)
        let closed2027 = world
        XCTAssertTrue(closed2027.canOpenNextSeason)
        let closedBytes = try Data(contentsOf: worldURL)
        let closeBalance = try ManagerTransferRules.balance(in: closed2027, team: own)
        let opening2028 = ManagerSeasonOpeningCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate)
        XCTAssertThrowsError(try failing.openNextSeason(opening2028, for: manager))
        XCTAssertEqual(try Data(contentsOf: worldURL), closedBytes)
        world = try store.openNextSeason(opening2028, for: manager)
        let opened2028 = world
        let secondBridge = try XCTUnwrap(world.seasonRollover)
        XCTAssertEqual(world.gameDate, "2028-04-01")
        XCTAssertEqual(secondBridge.preseasonPaidThrough, "2028-03-31")
        XCTAssertEqual(try secondBridge.archiveBytes(), closedBytes)
        XCTAssertEqual(try secondBridge.previousWorld(for: manager), closed2027)
        XCTAssertEqual(try secondBridge.previousWorld(for: manager).seasonRollover?.archiveBytes(), oldBytes)
        XCTAssertEqual(try cold.load(for: manager), opened2028)
        XCTAssertEqual(try cold.openNextSeason(opening2028, for: manager), opened2028)
        XCTAssertEqual(opened2028.ownedRoster(own), closed2027.ownedRoster(own))
        XCTAssertEqual(opened2028.roster(own), closed2027.roster(own))
        let item = try XCTUnwrap(secondBridge.budgets.first { $0.account.teamID == own })
        XCTAssertFalse(item.account.salaries.contains { $0.playerID == terms.playerID })
        XCTAssertEqual(item.preseasonPayroll, 91_000_000)
        XCTAssertEqual(item.carriedCash, closeBalance.cash - closeBalance.remaining)
        XCTAssertEqual(item.assistance, max(0, item.expectedPayroll + item.account.payrollLimit / 5 - item.carriedCash))
        XCTAssertEqual(item.account.openingCash, item.carriedCash + item.assistance - 91_000_000)
        let aprilStart = try ManagerTransferRules.balance(in: world, team: own)
        XCTAssertEqual(aprilStart.cash, item.account.openingCash)
        XCTAssertEqual(aprilStart.paid, 91_000_000)
        XCTAssertEqual(aprilStart.committed, item.expectedPayroll)
        XCTAssertEqual(aprilStart.feesOut, 0)
        let pay = try ManagerTransferRules.playerPayroll(in: world, team: own, month: "2028-04-30")
        XCTAssertEqual(pay[terms.playerID], 30_000_000)
        XCTAssertTrue(try ManagerTransferRules.playerPayroll(in: world, team: own, month: "2028-03-31").isEmpty)
        var annual = 91_000_000
        for month in try ManagerClubFinanceRules.paymentDates(starting: world.gameDate) {
            annual += try ManagerTransferRules.playerPayroll(in: world, team: own, month: month.description)[terms.playerID] ?? 0
        }
        XCTAssertEqual(annual, 366_000_000)
        for round in 1...6 {
            if round > 1 { try advance(.nextGameDate) }
            try play()
        }
        try advance(.oneDay)
        XCTAssertEqual(world.gameDate, "2028-05-02")
        XCTAssertEqual(world.finances?.payroll.map(\.paidThrough), ["2028-04-30"])
        let aprilPosted = try ManagerTransferRules.balance(in: world, team: own)
        XCTAssertEqual(aprilPosted.paid - aprilStart.paid, pay.values.reduce(0, +))
        XCTAssertEqual(aprilStart.cash - aprilPosted.cash, aprilPosted.paid - aprilStart.paid)
        XCTAssertEqual(try cold.load(for: manager), world)
        XCTAssertEqual(try cold.openNextSeason(opening2028, for: manager), world)

        func attach(_ label: String, _ data: Data) {
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.name = label; attachment.lifetime = .keepAlways; add(attachment)
        }
        attach("multiyear-ui-profile", try Data(contentsOf: file))
        attach("multiyear-ui-market-world", approvedMarketBytes)
        attach("multiyear-ui-closed-2027-world", closedBytes)
        attach("multiyear-ui-connection", try Data(contentsOf: store.connectionURL(for: manager.id)))
    }
}

extension ManagerLineupTests {
    /// Uses the published 2027 close, plays the full 2028 schedule, then verifies the explicit cash settlement.
    func test2028FullSeasonSettlesAllTenClubsOnceAndKeepsBothArchives() throws {
        executionTimeAllowance = 600
        let relative = try XCTUnwrap(ProcessInfo.processInfo.environment["BM_MANAGER_2028_SEED_DIRECTORY"])
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains(".."), !relative.isEmpty else {
            throw ManagerWorldError.invalidFile
        }
        let seeds = FileManager.default.temporaryDirectory.appendingPathComponent(relative)
        func seed(_ name: String, digest: String) throws -> Data {
            let bytes = try Data(contentsOf: seeds.appendingPathComponent(name))
            guard ManagerSeasonRollover.digest(bytes) == digest else { throw ManagerWorldError.invalidFile }
            return bytes
        }
        let profileBytes = try seed("profiles.json", digest: "fc14e3f570bb79263002e63c27298b90dcb9f1dcf2f930426fafc163b1175fdf")
        let worldBytes = try seed("closed-world.json", digest: "4f141bf43d903e5827d69ac5b052b357f429232046326264f6e3a90f9deae858")
        let connectionBytes = try seed("connection.json", digest: "4b7b57205bccd9c7d83e03c8614526bdae6680203358e9f61f733b02fad3cde7")
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("profiles.json")
        try profileBytes.write(to: file, options: .atomic)
        let manager = try XCTUnwrap(ManagerCareerStore(url: file).load().first)
        let store = ManagerWorldStore(profileURL: file)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: store.connectionDirectory, withIntermediateDirectories: true)
        let url = store.url(for: manager.id)
        let connectionURL = store.connectionURL(for: manager.id)
        try worldBytes.write(to: url, options: .atomic)
        try connectionBytes.write(to: connectionURL, options: .atomic)
        let closed = try XCTUnwrap(store.load(for: manager))
        XCTAssertEqual(closed.seasonYear, 2027)
        XCTAssertEqual(closed.play?.completedFixtureIDs().count, 150)
        let opening = ManagerSeasonOpeningCommand(id: UUID(), expectedRevision: closed.revision, expectedGameDate: closed.gameDate)
        var world = try store.openNextSeason(opening, for: manager)
        func settleCommand(id: UUID = UUID()) -> ManagerYearEndPayrollCommand {
            .init(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate)
        }
        let bridge = try XCTUnwrap(world.seasonRollover)
        XCTAssertEqual(try bridge.archiveBytes(), worldBytes)
        XCTAssertEqual(world.gameDate, "2028-04-01")
        let team = manager.teamID
        let carried = try XCTUnwrap(bridge.carriedContracts?.first)
        XCTAssertEqual(bridge.carriedContracts?.count, 1)
        XCTAssertEqual(carried.terms.weekly, 7_000_000)
        XCTAssertEqual(bridge.budgets.first { $0.account.teamID == team }?.preseasonPayroll, 91_000_000)
        let openingBytes = try Data(contentsOf: url)
        XCTAssertThrowsError(try store.settle2028Payroll(settleCommand(), for: manager))
        XCTAssertEqual(try Data(contentsOf: url), openingBytes)
        var milestones: [[String: Any]] = []
        func coldRead() throws {
            let bytes = try Data(contentsOf: url)
            let cold = ManagerWorldStore(profileURL: file)
            XCTAssertEqual(try cold.load(for: manager), world)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        func advance(_ kind: ManagerAdvanceDateKind) throws {
            world = try store.advanceDate(.init(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, kind: kind), for: manager)
        }
        var summerSale: ManagerTransferTerms?
        for round in 1...30 {
            let lineup = ManagerLineupRules.suggest(in: world)
            let command = try confirm(lineup, in: world)
            world = try store.confirmFixture(command, for: manager)
            world = try store.startMatch(.init(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: command.fixtureID, confirmationID: command.id), for: manager)
            if round == 30 { XCTAssertThrowsError(try store.settle2028Payroll(settleCommand(), for: manager)) }
            for _ in 0..<24 {
                guard let active = world.play?.activeMatch else { break }
                world = try store.advanceMatch(.init(id: UUID(), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, fixtureID: command.fixtureID,
                    expectedEventCount: active.game.events.count), for: manager)
            }
            XCTAssertNil(world.play?.activeMatch)
            XCTAssertEqual(world.play?.completedFixtureIDs().count, round * 5)
            if round == 30 {
                XCTAssertFalse(world.canReview2028Payroll)
                XCTAssertThrowsError(try store.settle2028Payroll(settleCommand(), for: manager))
            }
            if round == 15 {
                try advance(.oneDay)
                let officialMatches = world.play?.matches
                let sale = try XCTUnwrap(ManagerTransferRules.incoming(in: world).first {
                    $0.playerID != carried.terms.playerID
                }, "QA 표본의 별도 선수 판매가 가능해야 보장 계약과 현금 이체를 독립 대조할 수 있습니다.")
                let before = try ManagerTransferRules.balance(in: world, team: team)
                let sell = ManagerTransferCommand(id: UUID(), revision: world.revision, date: world.gameDate, action: .accept(sale))
                world = try store.transfer(sell, for: manager)
                XCTAssertEqual(try store.transfer(sell, for: manager), world)
                XCTAssertEqual(try ManagerTransferRules.balance(in: world, team: team).cash, before.cash + sale.fee)
                XCTAssertEqual(world.play?.matches, officialMatches)
                summerSale = sale
            }
            try advance(round == 30 ? .oneDay : .nextGameDate)
            if round.isMultiple(of: 10) {
                try coldRead()
                milestones.append(["round": round, "officialGames": round * 5, "date": world.gameDate, "revision": world.revision])
                print("FULL_2028_SEASON_SETTLEMENT round=\(round) completed=\(round * 5) date=\(world.gameDate)")
            }
        }
        let balance = try ManagerTransferRules.balance(in: world, team: team)
        XCTAssertEqual(world.gameDate, "2028-09-23")
        XCTAssertEqual(world.seasonRollover, bridge)
        XCTAssertNotNil(summerSale)
        let finished = try XCTUnwrap(world.play)
        XCTAssertEqual(finished.matches.count, 150)
        XCTAssertEqual(finished.matches.filter { $0.game.fixture.includes(team) }.count, 30)
        XCTAssertEqual(world.roster(team).filter { $0.id == carried.terms.playerID }.count, 1)
        let due = try ManagerTransferRules.monthlyPayroll(in: world, team: team)
        let paidMonths = due.filter(\.paid).map(\.date)
        let unpaidMonths = due.filter { !$0.paid }.map(\.date)
        XCTAssertEqual(paidMonths, ["2028-04-30", "2028-05-31", "2028-06-30", "2028-07-31", "2028-08-31"])
        XCTAssertEqual(unpaidMonths, ["2028-09-30", "2028-10-31", "2028-11-30", "2028-12-31"])
        XCTAssertEqual(balance.remaining, due.filter { !$0.paid }.reduce(0) { $0 + $1.total })
        XCTAssertGreaterThan(balance.remaining, 0)
        let contracted = try due.reduce(into: (paid: 91_000_000, unpaid: 0)) { total, month in
            let amount = try ManagerTransferRules.playerPayroll(in: world, team: team, month: month.date)[carried.terms.playerID] ?? 0
            if month.paid { total.paid += amount } else { total.unpaid += amount }
        }
        XCTAssertEqual(contracted.paid, 244_000_000)
        XCTAssertEqual(contracted.unpaid, 122_000_000)
        XCTAssertEqual(contracted.paid + contracted.unpaid, 366_000_000)
        let immutable = try Data(contentsOf: url)
        for kind in [ManagerAdvanceDateKind.oneDay, .nextGameDate] {
            let command = ManagerAdvanceDateCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, kind: kind)
            XCTAssertThrowsError(try store.advanceDate(command, for: manager)) { error in
                guard case ManagerPlayError.seasonComplete = error else { return XCTFail("Expected seasonComplete, got \(error)") }
            }
        }
        XCTAssertFalse(world.canOpenNextSeason)
        let reopen = ManagerSeasonOpeningCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate)
        XCTAssertThrowsError(try store.openNextSeason(reopen, for: manager))
        XCTAssertEqual(try Data(contentsOf: url), immutable)
        try coldRead()
        let unclosed = world
        XCTAssertTrue(unclosed.canReview2028Payroll)
        XCTAssertNil(unclosed.finances?.yearEnd)
        let beforeByClub = try Dictionary(uniqueKeysWithValues: world.rules.teamIDs.map {
            ($0, try ManagerTransferRules.balance(in: world, team: $0))
        })
        let chosen = settleCommand()
        let lastUUID = try XCTUnwrap(world.play?.receipts.last?.id)
        XCTAssertThrowsError(try store.settle2028Payroll(settleCommand(id: lastUUID), for: manager))
        let stale = ManagerYearEndPayrollCommand(id: chosen.id, expectedRevision: world.revision - 1, expectedGameDate: world.gameDate)
        XCTAssertThrowsError(try store.settle2028Payroll(stale, for: manager))
        let failing = ManagerWorldStore(profileURL: file, write: { _, _ in throw CocoaError(.fileWriteUnknown) })
        XCTAssertThrowsError(try failing.settle2028Payroll(chosen, for: manager))
        XCTAssertEqual(try Data(contentsOf: url), immutable)
        XCTAssertEqual(try failing.load(for: manager), unclosed)
        world = try store.settle2028Payroll(chosen, for: manager)
        let result = try XCTUnwrap(world.finances?.yearEnd)
        XCTAssertEqual(result.command, chosen)
        XCTAssertEqual(result.monthEnds, unpaidMonths)
        XCTAssertEqual(world.finances?.payroll.suffix(4).map(\.resultRevision), Array(repeating: world.revision, count: 4))
        XCTAssertEqual(world.revision, unclosed.revision + 1)
        var unchanged = world
        unchanged.revision = unclosed.revision
        unchanged.finances = unclosed.finances
        XCTAssertEqual(unchanged, unclosed)
        XCTAssertEqual(try world.seasonRollover?.archiveBytes(), worldBytes)
        XCTAssertEqual(try world.seasonRollover?.previousWorld(for: manager).seasonRollover?.archiveBytes(),
                       try closed.seasonRollover?.archiveBytes())
        var clubs: [[String: Any]] = []
        for club in world.rules.teamIDs {
            let before = try XCTUnwrap(beforeByClub[club])
            let after = try ManagerTransferRules.balance(in: world, team: club)
            let monthly = try ManagerTransferRules.monthlyPayroll(in: world, team: club)
            XCTAssertTrue(monthly.allSatisfy(\.paid))
            XCTAssertEqual(after.paid, before.committed)
            XCTAssertEqual(after.remaining, 0)
            XCTAssertEqual(after.cash, before.cash - before.remaining)
            XCTAssertEqual(after.available, before.available)
            XCTAssertEqual(after.feesIn, before.feesIn)
            XCTAssertEqual(after.feesOut, before.feesOut)
            let historical = try ManagerTransferRules.balance(in: world, team: club, through: unclosed.revision)
            XCTAssertEqual(historical.paid, before.paid)
            XCTAssertEqual(historical.cash, before.cash)
            clubs.append(["team": club, "annual": before.committed, "paidBefore": before.paid,
                          "settled": before.remaining, "paidAfter": after.paid, "cashAfter": after.cash])
        }
        let beforePosition = try ManagerTransferRules.monthlyPayroll(in: unclosed, team: team)
        let fixedMonths = try result.monthEnds.map { month in
            try ManagerTransferRules.playerPayroll(in: world, team: team, month: month)[carried.terms.playerID] ?? 0
        }
        XCTAssertEqual(fixedMonths, [30_000_000, 31_000_000, 30_000_000, 31_000_000])
        XCTAssertEqual(contracted.paid + fixedMonths.reduce(0, +), 366_000_000)
        XCTAssertEqual(beforePosition.filter { !$0.paid }.map(\.date), result.monthEnds)
        let settledBytes = try Data(contentsOf: url)
        XCTAssertEqual(try store.settle2028Payroll(chosen, for: manager), world)
        let reopened = ManagerWorldStore(profileURL: file)
        XCTAssertEqual(try reopened.settle2028Payroll(chosen, for: manager), world)
        XCTAssertThrowsError(try reopened.settle2028Payroll(settleCommand(), for: manager))
        XCTAssertThrowsError(try reopened.openNextSeason(.init(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate), for: manager))
        XCTAssertThrowsError(try reopened.advanceDate(.init(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, kind: .oneDay), for: manager))
        XCTAssertEqual(try Data(contentsOf: url), settledBytes)
        XCTAssertEqual(try Data(contentsOf: file), profileBytes)
        XCTAssertEqual(try Data(contentsOf: connectionURL), connectionBytes)
        try coldRead()
        let metrics: [String: Any] = [
            "milestones": milestones, "finalDate": world.gameDate, "officialGames": 150, "managedGames": 30,
            "yearOpeningPaid": 91_000_000, "paidMonths": paidMonths, "unpaidMonths": unpaidMonths,
            "contractPaid": contracted.paid, "contractUnpaid": contracted.unpaid, "contractAnnual": 366_000_000,
            "teamCash": balance.cash, "teamCommitted": balance.committed, "teamPaid": balance.paid,
            "teamUnpaid": balance.remaining, "summerSaleFee": summerSale?.fee ?? 0,
            "advanceDayRejected": true, "nextGameDateRejected": true, "open2029Rejected": true,
            "failedCommandsAndColdReadUnchanged": true,
            "closingDate": ManagerYearEndPayrollReceipt.closingDate, "settlementMonthEnds": result.monthEnds,
            "contractSettledEachMonth": fixedMonths, "clubs": clubs
        ]
        func attach(_ name: String, _ data: Data) {
            let proof = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            proof.name = name; proof.lifetime = .keepAlways; add(proof)
        }
        attach("full-2028-settlement-metrics", try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys]))
        attach("full-2028-closed-season-world", immutable)
        attach("full-2028-profile", profileBytes)
        attach("full-2028-connection", connectionBytes)
    }
}
