import XCTest
@testable import BM

@MainActor final class ManagerTrainingStoreTests: XCTestCase {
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
        let result = FileManager.default.temporaryDirectory.appendingPathComponent("manager-training-store-unit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
        return result
    }

    private func career() -> ManagerCareer {
        ManagerCareer(id: UUID(), name: "한지훈", teamID: "pro-stars", leagueID: "domestic-first",
                      startDate: "2026-04-01", gameDate: "2026-04-01")
    }

    private func plan(_ focus: ManagerTrainingTeamFocus) -> ManagerTrainingPlan {
        ManagerTrainingPlan(focus: focus, overrides: [])
    }

    private func command(_ plan: ManagerTrainingPlan, in world: ManagerWorld, id: UUID = UUID()) -> ManagerSaveTrainingPlanCommand {
        ManagerSaveTrainingPlanCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate, plan: plan)
    }

    private func date(_ world: ManagerWorld, kind: ManagerAdvanceDateKind = .oneDay, id: UUID = UUID()) -> ManagerAdvanceDateCommand {
        ManagerAdvanceDateCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate, kind: kind)
    }

    /// A legacy world has an elapsed opening day, but no invented past result or training.
    private func legacyRestDay(_ store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let original = try store.open(for: career)
        var next = original; next.gameDate = "2026-04-02"; next.revision += 1
        try store.commit(next, for: career, expectedRevision: original.revision)
        return next
    }

    func testLegacyReadIsBytePreservingAndExplicitRestAdoptionDoesNotExecuteTraining() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career(), profile = directory.appendingPathComponent("profiles.json")
        let marker = Data("profile checkpoint".utf8); try marker.write(to: profile)
        var writes = 0
        let store = ManagerWorldStore(profileURL: profile, write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let initial = try store.open(for: career), url = store.url(for: career.id)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object.removeValue(forKey: "training")
        let legacy = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try legacy.write(to: url, options: .atomic)
        XCTAssertNil(try store.load(for: career)?.training)
        XCTAssertEqual(try store.open(for: career), initial)
        XCTAssertEqual(try Data(contentsOf: url), legacy); XCTAssertEqual(writes, 1)

        let saved = try store.saveTrainingPlan(command(plan(.rest), in: initial), for: career)
        XCTAssertEqual(saved.revision, initial.revision + 1); XCTAssertEqual(writes, 2)
        XCTAssertEqual(saved.training?.adoptedAt, initial.gameDate)
        XCTAssertEqual(saved.training?.initialPlayers, initial.players)
        XCTAssertEqual(saved.training?.days, [])
        XCTAssertEqual(saved.players, initial.players); XCTAssertEqual(saved.fixtures, initial.fixtures)
        XCTAssertEqual(saved.gameDate, initial.gameDate); XCTAssertEqual(saved.preparation, initial.preparation)
        XCTAssertEqual(saved.play, initial.play); XCTAssertEqual(try Data(contentsOf: profile), marker)
    }

    func testExactRetryAndNewIdenticalPlanDoNotWriteButChangedPayloadStaleRevisionAndDateConflict() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career(); var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let original = try store.open(for: career)
        let batter = try XCTUnwrap(original.roster(original.controlledClubID).first { $0.role == .batter })
        let pitcher = try XCTUnwrap(original.roster(original.controlledClubID).first { $0.role == .pitcher })
        let draft = ManagerTrainingPlan(focus: .skills, overrides: [ManagerTrainingOverride(playerID: batter.id, ability: .contact),
            ManagerTrainingOverride(playerID: pitcher.id, ability: nil)])
        let request = command(draft, in: original)
        let saved = try store.saveTrainingPlan(request, for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id)), beforeWrites = writes
        XCTAssertEqual(try store.saveTrainingPlan(request, for: career), saved)
        XCTAssertEqual(try store.saveTrainingPlan(command(request.plan, in: saved), for: career), saved)
        let reordered = ManagerTrainingPlan(focus: request.plan.focus, overrides: Array(request.plan.overrides.reversed()))
        XCTAssertEqual(try store.saveTrainingPlan(command(reordered, in: saved), for: career), saved)
        XCTAssertEqual(writes, beforeWrites); XCTAssertEqual(saved.training?.receipts.count, 1)

        let changed = ManagerSaveTrainingPlanCommand(id: request.id, expectedRevision: request.expectedRevision,
            expectedGameDate: request.expectedGameDate, plan: plan(.rest))
        XCTAssertThrowsError(try store.saveTrainingPlan(changed, for: career))
        XCTAssertThrowsError(try store.saveTrainingPlan(command(request.plan, in: original), for: career))
        let wrongDate = ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: saved.revision,
            expectedGameDate: "2026-04-02", plan: request.plan)
        XCTAssertThrowsError(try store.saveTrainingPlan(wrongDate, for: career))
        let overflow = ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: Int.max,
            expectedGameDate: saved.gameDate, plan: request.plan)
        XCTAssertThrowsError(try store.saveTrainingPlan(overflow, for: career))
        XCTAssertEqual(writes, beforeWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testWriteFailureKeepsOriginalWorldProfileAndPlayerMarkerThenSameDraftRetriesOnce() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career(), profile = directory.appendingPathComponent("profiles.json")
        let playerURL = directory.appendingPathComponent("player-checkpoint.store")
        let profileBytes = Data("profile checkpoint".utf8), playerBytes = Data("separate player checkpoint".utf8)
        try profileBytes.write(to: profile); try playerBytes.write(to: playerURL)
        var fail = false, writes = 0
        let store = ManagerWorldStore(profileURL: profile, write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let original = try store.open(for: career), bytes = try Data(contentsOf: store.url(for: career.id))
        let player = try XCTUnwrap(original.roster(original.controlledClubID).first { $0.role == .batter })
        let draft = ManagerTrainingPlan(focus: .balanced,
            overrides: [ManagerTrainingOverride(playerID: player.id, ability: .contact)])
        let request = command(draft, in: original)
        fail = true
        XCTAssertThrowsError(try store.saveTrainingPlan(request, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        XCTAssertEqual(try store.load(for: career), original); XCTAssertEqual(writes, 1)
        let saved = try store.saveTrainingPlan(request, for: career)
        XCTAssertEqual(saved.training?.plan, draft); XCTAssertEqual(saved.training?.receipts.map(\.id), [request.id])
        XCTAssertEqual(try store.saveTrainingPlan(request, for: career), saved); XCTAssertEqual(writes, 2)
        XCTAssertEqual(try Data(contentsOf: profile), profileBytes)
        XCTAssertEqual(try Data(contentsOf: playerURL), playerBytes)
    }

    func testUncertainCommittedResponseRetriesFromDiskWithoutASecondWrite() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career(); var failAfterWrite = false, writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
            if failAfterWrite { failAfterWrite = false; throw CocoaError(.fileWriteUnknown) }
        })
        let original = try store.open(for: career), request = command(plan(.conditioning), in: original)
        failAfterWrite = true
        XCTAssertThrowsError(try store.saveTrainingPlan(request, for: career))
        let bytes = try Data(contentsOf: store.url(for: career.id))
        let saved = try store.saveTrainingPlan(request, for: career)
        XCTAssertEqual(saved.revision, original.revision + 1); XCTAssertEqual(saved.training?.receipts.count, 1)
        XCTAssertEqual(writes, 2); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testPreparationAndPlayCommandIDsCannotBeReusedByTrainingOrViceVersa() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career(), store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        let original = try store.open(for: career), lineup = ManagerLineupRules.suggest(in: original)
        let defaults = ManagerSaveLineupCommand(id: UUID(), expectedRevision: original.revision,
            expectedGameDate: original.gameDate, lineup: lineup)
        let saved = try store.saveDefaults(defaults, for: career), fixture = try XCTUnwrap(saved.nextFixture)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: saved.revision,
            expectedGameDate: saved.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[0])
        let ready = try store.confirmFixture(confirmation, for: career)
        for id in [defaults.id, confirmation.id] {
            XCTAssertThrowsError(try store.saveTrainingPlan(command(plan(.skills), in: ready, id: id), for: career))
        }
        let request = command(plan(.skills), in: ready), trained = try store.saveTrainingPlan(request, for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertThrowsError(try store.saveDefaults(ManagerSaveLineupCommand(id: request.id, expectedRevision: trained.revision,
            expectedGameDate: trained.gameDate, lineup: lineup), for: career))
        XCTAssertThrowsError(try store.confirmFixture(ManagerConfirmLineupCommand(id: request.id, expectedRevision: trained.revision,
            expectedGameDate: trained.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[0]), for: career))
        XCTAssertThrowsError(try store.startMatch(ManagerStartMatchCommand(id: request.id, expectedRevision: trained.revision,
            expectedGameDate: trained.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id), for: career))
        XCTAssertThrowsError(try store.advanceDate(date(trained, id: request.id), for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testActiveMatchLocksNewPlanButExactCommittedRetryRemainsReadOnly() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career(); var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let original = try store.open(for: career), request = command(plan(.skills), in: original)
        let trained = try store.saveTrainingPlan(request, for: career), lineup = ManagerLineupRules.suggest(in: trained)
        let fixture = try XCTUnwrap(trained.nextFixture)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: trained.revision,
            expectedGameDate: trained.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[0])
        let ready = try store.confirmFixture(confirmation, for: career)
        let start = ManagerStartMatchCommand(id: UUID(), expectedRevision: ready.revision,
            expectedGameDate: ready.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id)
        let active = try store.startMatch(start, for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id)), beforeWrites = writes
        XCTAssertThrowsError(try store.saveTrainingPlan(command(plan(.rest), in: active), for: career))
        XCTAssertThrowsError(try store.saveTrainingPlan(command(plan(.skills), in: active, id: start.id), for: career))
        XCTAssertEqual(try store.saveTrainingPlan(request, for: career), active)
        XCTAssertEqual(writes, beforeWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        XCTAssertEqual(active.players, trained.players); XCTAssertEqual(active.play?.activeMatch?.game.home.players, active.roster(fixture.homeID))
        XCTAssertEqual(active.play?.activeMatch?.game.away.players, active.roster(fixture.awayID))
    }

    func testInvalidForeignDuplicateAndWrongRoleOverridesNeverCreateTraining() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career(), store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        let world = try store.open(for: career), bytes = try Data(contentsOf: store.url(for: career.id))
        let batter = try XCTUnwrap(world.roster(world.controlledClubID).first { $0.role == .batter })
        let foreign = try XCTUnwrap(world.players.first { $0.teamID != world.controlledClubID })
        let bad = [
            ManagerTrainingPlan(focus: .skills, overrides: [ManagerTrainingOverride(playerID: foreign.id, ability: nil)]),
            ManagerTrainingPlan(focus: .skills, overrides: [ManagerTrainingOverride(playerID: UUID(), ability: nil)]),
            ManagerTrainingPlan(focus: .skills, overrides: [ManagerTrainingOverride(playerID: batter.id, ability: .velocity)]),
            ManagerTrainingPlan(focus: .skills, overrides: [ManagerTrainingOverride(playerID: batter.id, ability: .contact),
                ManagerTrainingOverride(playerID: batter.id, ability: nil)])
        ]
        for value in bad { XCTAssertThrowsError(try store.saveTrainingPlan(command(value, in: world), for: career)) }
        XCTAssertNil(try store.load(for: career)?.training)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testDateJumpFailurePreservesAllDaysAndPlayersThenSameIntentAppliesEachClosedDayOnce() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career(); var fail = false, writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let legacy = try legacyRestDay(store, career: career)
        let adopted = try store.saveTrainingPlan(command(plan(.skills), in: legacy), for: career)
        let bytes = try Data(contentsOf: store.url(for: career.id)), beforeWrites = writes
        let request = date(adopted, kind: .nextGameDate)
        fail = true
        XCTAssertThrowsError(try store.advanceDate(request, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        XCTAssertEqual(try store.load(for: career), adopted); XCTAssertEqual(writes, beforeWrites)
        let saved = try store.advanceDate(request, for: career), savedBytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertEqual(saved.gameDate, "2026-04-07"); XCTAssertEqual(saved.revision, adopted.revision + 1)
        XCTAssertEqual(saved.training?.days.map(\.date), ["2026-04-02", "2026-04-03", "2026-04-04", "2026-04-05", "2026-04-06"])
        XCTAssertEqual(saved.training?.days.map { $0.players.count }, [260, 260, 260, 260, 260])
        XCTAssertEqual(saved.training?.days.map(\.resultRevision), [Int](repeating: saved.revision, count: 5))
        XCTAssertEqual(saved.training?.days.map(\.planCommandID), [UUID](repeating: try XCTUnwrap(adopted.training?.receipts.first?.id), count: 5))
        XCTAssertEqual(saved.fixtures, adopted.fixtures); XCTAssertEqual(saved.preparation, adopted.preparation)
        XCTAssertEqual(try store.advanceDate(request, for: career), saved)
        XCTAssertEqual(writes, beforeWrites + 1); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), savedBytes)
        XCTAssertThrowsError(try store.saveTrainingPlan(command(plan(.rest), in: saved, id: request.id), for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), savedBytes)
        let attachment = XCTAttachment(string: "manager=\(career.id)\nworld=\(saved.id)\nintent=\(request.id)\nfrom=\(adopted.gameDate)\ntarget=\(saved.gameDate)\nrevision=\(saved.revision)\nclosedDays=\(saved.training?.days.count ?? -1)\nplayersPerDay=260\nretryWrites=0")
        attachment.name = "manager-training-date-atomic-retry"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testBackupRestoreUndoKeepsTrainingHistoryAndContinuesTheNextDayWithoutReapplication() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let profile = directory.appendingPathComponent("profiles.json"), profiles = ManagerCareerStore(url: profile)
        var draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = "pro-stars"
        let career = try profiles.create(draft), store = ManagerWorldStore(profileURL: profile)
        let legacy = try legacyRestDay(store, career: career)
        let adopted = try store.saveTrainingPlan(command(plan(.skills), in: legacy), for: career)
        let first = try store.advanceDate(date(adopted), for: career)
        let backup = ManagerBackupStore(profileURL: profile), exported = try backup.exportData()
        let second = try store.advanceDate(date(first), for: career)
        XCTAssertEqual(first.training?.days.count, 1); XCTAssertEqual(second.training?.days.count, 2)
        let restored = try backup.commit(backup.prepareImport(exported))
        let restoredStore = ManagerWorldStore(profileURL: restored.activeProfileURL)
        let restoredWorld = try XCTUnwrap(restoredStore.load(for: career))
        XCTAssertEqual(restoredWorld.training, first.training); XCTAssertEqual(restoredWorld.players, first.players)
        XCTAssertEqual(restoredWorld.play, first.play); XCTAssertEqual(restoredWorld.gameDate, first.gameDate)
        let undone = try backup.commit(backup.prepareUndo())
        let undoStore = ManagerWorldStore(profileURL: undone.activeProfileURL)
        let undoWorld = try XCTUnwrap(undoStore.load(for: career))
        XCTAssertEqual(undoWorld.training, second.training); XCTAssertEqual(undoWorld.players, second.players)
        XCTAssertEqual(undoWorld.play, second.play); XCTAssertEqual(undoWorld.gameDate, second.gameDate)
        let next = try undoStore.advanceDate(date(undoWorld), for: career)
        XCTAssertEqual(next.gameDate, "2026-04-05"); XCTAssertEqual(next.training?.days.count, 3)
        XCTAssertEqual(next.training.map { Array($0.days.prefix(2)) }, second.training?.days)
        XCTAssertNotEqual(next.players, second.players)
        XCTAssertThrowsError(try store.saveTrainingPlan(command(plan(.rest), in: second), for: career))
    }

    func testProgressedRecoveryGenerationCanBeSelectedAgainWithoutLosingTrainingPrefix() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let profile = directory.appendingPathComponent("profiles.json"), profiles = ManagerCareerStore(url: profile)
        var draft = ManagerDraft(); draft.name = "한지훈"; draft.teamID = "pro-stars"
        let career = try profiles.create(draft), originalStore = ManagerWorldStore(profileURL: profile)
        let legacy = try legacyRestDay(originalStore, career: career)
        let adopted = try originalStore.saveTrainingPlan(command(plan(.skills), in: legacy), for: career)
        let original = try originalStore.advanceDate(date(adopted), for: career)
        let service = ManagerBackupStore(profileURL: profile)
        let source = try XCTUnwrap(service.recoveryInventory().sources.first { $0.kind == .legacy })
        let candidate = try service.prepareRecovery(sourceID: source.id)
        let first = try service.commitRecovery(candidate)
        let journal = profile.appendingPathExtension("manager-recovery-v1")
            .appendingPathComponent(candidate.operationID.uuidString).appendingPathComponent("journal.json")
        let journalBytes = try Data(contentsOf: journal)
        let firstStore = ManagerWorldStore(profileURL: first.activeProfileURL)
        let firstWorld = try XCTUnwrap(firstStore.load(for: career))
        XCTAssertEqual(firstWorld.training, original.training)
        XCTAssertEqual(firstWorld.training?.days.count, 1)
        let progressed = try firstStore.advanceDate(date(firstWorld), for: career)
        let firstBytes = try Data(contentsOf: firstStore.url(for: career.id))
        XCTAssertEqual(progressed.training?.days.count, 2)
        XCTAssertEqual(progressed.training.map { Array($0.days.prefix(1)) }, original.training?.days)

        let generationID = "generation:" + candidate.operationID.uuidString
        let inventory = try service.recoveryInventory()
        let nextSource = try XCTUnwrap(inventory.sources.first { $0.id == generationID })
        XCTAssertEqual(nextSource.summary.careers.first { $0.id == career.id }?.gameDate, progressed.gameDate)
        let nextCandidate = try service.prepareRecovery(sourceID: generationID)
        let second = try service.commitRecovery(nextCandidate)
        XCTAssertNotEqual(second.activeProfileURL, first.activeProfileURL)
        let secondStore = ManagerWorldStore(profileURL: second.activeProfileURL)
        let recovered = try XCTUnwrap(secondStore.load(for: career))
        XCTAssertEqual(recovered, progressed)
        XCTAssertEqual(try Data(contentsOf: firstStore.url(for: career.id)), firstBytes)
        XCTAssertEqual(try Data(contentsOf: journal), journalBytes)
        XCTAssertThrowsError(try firstStore.load(for: career))
        let next = try secondStore.advanceDate(date(recovered), for: career)
        XCTAssertEqual(next.gameDate, "2026-04-05"); XCTAssertEqual(next.training?.days.count, 3)
        XCTAssertEqual(next.training.map { Array($0.days.prefix(2)) }, progressed.training?.days)
    }
}
