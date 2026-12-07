import XCTest
@testable import BM

@MainActor final class ManagerClubAIStoreTests: XCTestCase {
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

    private func id(_ value: String) -> UUID { ManagerWorldGeneration.identity("manager-club-ai-store-v1/" + value) }
    private func folder() throws -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent("manager-club-ai-store-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
        return value
    }
    private func career(_ label: String) -> ManagerCareer {
        ManagerCareer(id: id(label), name: "한지훈", teamID: "pro-stars", leagueID: "domestic-first",
                      startDate: "2026-04-01", gameDate: "2026-04-01")
    }
    private func plan(_ focus: ManagerTrainingTeamFocus = .skills) -> ManagerTrainingPlan {
        ManagerTrainingPlan(focus: focus, overrides: [])
    }
    private func command(_ world: ManagerWorld, plan: ManagerTrainingPlan? = nil, ai: ManagerClubAISettings? = nil,
                         id: UUID = UUID()) -> ManagerSaveTrainingPlanCommand {
        ManagerSaveTrainingPlanCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate,
            plan: plan ?? world.training?.plan ?? self.plan(), clubAI: ai)
    }
    private func date(_ world: ManagerWorld, id: UUID = UUID()) -> ManagerAdvanceDateCommand {
        ManagerAdvanceDateCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate, kind: .oneDay)
    }
    /// Only a pre-training fixture is moved; all later dates use production advanceDate.
    private func legacyRestDay(_ store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let original = try store.open(for: career)
        var next = original; next.gameDate = "2026-04-02"; next.revision += 1
        try store.commit(next, for: career, expectedRevision: original.revision)
        return next
    }
    private func start(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        let lineup = ManagerLineupRules.suggest(in: world), fixture = try XCTUnwrap(world.nextFixture)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[0])
        let ready = try store.confirmFixture(confirmation, for: career)
        return try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: ready.revision,
            expectedGameDate: ready.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id), for: career)
    }
    private func finish(_ world: ManagerWorld, store: ManagerWorldStore, career: ManagerCareer) throws -> ManagerWorld {
        var current = world
        for _ in 0..<20 {
            guard let match = current.play?.activeMatch else { return current }
            current = try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: current.revision,
                expectedGameDate: current.gameDate, fixtureID: match.game.fixture.id,
                expectedEventCount: match.game.events.count), for: career)
        }
        guard current.play?.activeMatch == nil else { throw ManagerMatchError.plateAppearanceLimit }
        return current
    }

    func testExplicitAIAdoptionPreservesLegacyTrainingAndOnlyLaterDaysRunAI() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career("legacy-prefix"); var writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let legacy = try legacyRestDay(store, career: career)
        let trained = try store.saveTrainingPlan(command(legacy), for: career)
        let before = try store.advanceDate(date(trained), for: career)
        XCTAssertEqual(before.version, 2); XCTAssertEqual(before.training?.version, 1)
        XCTAssertNil(before.training?.clubAI); XCTAssertEqual(before.training?.days.count, 1)
        XCTAssertNil(before.training?.days.first?.clubAIVersion)
        let bytes = try Data(contentsOf: store.url(for: career.id)), oldWrites = writes
        XCTAssertTrue(try store.load(for: career) == before)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes); XCTAssertEqual(writes, oldWrites)
        let request = command(before, ai: .v1), adopted = try store.saveTrainingPlan(request, for: career)
        XCTAssertEqual(adopted.version, 3); XCTAssertEqual(adopted.training?.version, 2)
        XCTAssertEqual(writes, oldWrites + 1)
        XCTAssertEqual(adopted.players, before.players); XCTAssertEqual(adopted.play, before.play)
        XCTAssertEqual(adopted.fixtures, before.fixtures); XCTAssertEqual(adopted.preparation, before.preparation)
        XCTAssertEqual(adopted.gameDate, before.gameDate)
        XCTAssertEqual(adopted.training?.adoptedAt, before.training?.adoptedAt)
        XCTAssertEqual(adopted.training?.adoptedRevision, before.training?.adoptedRevision)
        XCTAssertEqual(adopted.training?.initialPlayers, before.training?.initialPlayers)
        XCTAssertEqual(adopted.training?.days, before.training?.days)
        let oldReceipts = try XCTUnwrap(before.training?.receipts)
        XCTAssertEqual(adopted.training.map { Array($0.receipts.prefix(oldReceipts.count)) }, oldReceipts)
        let ai = try XCTUnwrap(adopted.training?.clubAI)
        XCTAssertEqual(ai.commandID, request.id); XCTAssertEqual(ai.adoptedAt, before.gameDate)
        XCTAssertEqual(ai.adoptedRevision, adopted.revision); XCTAssertEqual(ai.settings, .v1)
        XCTAssertEqual(Set(ai.rotations.keys), Set(adopted.rules.teamIDs).subtracting([career.teamID]))
        for (team, rotation) in ai.rotations {
            XCTAssertEqual(rotation.count, 5); XCTAssertEqual(Set(rotation).count, 5)
            XCTAssertEqual(rotation, ManagerLineupRules.suggest(roster: before.roster(team)).rotation)
        }
        let next = try store.advanceDate(date(adopted), for: career)
        XCTAssertEqual(next.training?.days.count, 2)
        XCTAssertEqual(next.training?.days.first, before.training?.days.first)
        XCTAssertEqual(next.training?.days.last?.clubAIVersion, 1)
        let rows = try XCTUnwrap(next.training?.days.last?.players)
        let ownIDs = Set(next.roster(career.teamID).map(\.id))
        XCTAssertTrue(rows.filter { ownIDs.contains($0.playerID) }.allSatisfy { $0.aiReason == nil })
        XCTAssertTrue(rows.filter { !ownIDs.contains($0.playerID) }.allSatisfy { $0.aiReason != nil })
        let changedOwnPlan = try store.saveTrainingPlan(command(next, plan: plan(.conditioning)), for: career)
        XCTAssertEqual(changedOwnPlan.training?.clubAI, ai)
        XCTAssertEqual(changedOwnPlan.training?.days, next.training?.days)
    }

    func testAIAdoptionFailurePreservesLegacyBytesAndSameIntentRetriesOnce() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career("write-failure"), profile = directory.appendingPathComponent("profiles.json")
        let player = directory.appendingPathComponent("separate-player.store")
        let playerBytes = Data("player checkpoint".utf8); try playerBytes.write(to: player)
        var fail = false, writes = 0
        let store = ManagerWorldStore(profileURL: profile, write: { data, url in
            if fail { fail = false; throw CocoaError(.fileWriteOutOfSpace) }
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let original = try store.open(for: career), trained = try store.saveTrainingPlan(command(original), for: career)
        let request = command(trained, ai: .v1), bytes = try Data(contentsOf: store.url(for: career.id)), oldWrites = writes
        fail = true
        XCTAssertThrowsError(try store.saveTrainingPlan(request, for: career))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        XCTAssertNil(try store.load(for: career)?.training?.clubAI); XCTAssertEqual(writes, oldWrites)
        let adopted = try store.saveTrainingPlan(request, for: career)
        XCTAssertEqual(adopted.training?.clubAI?.commandID, request.id)
        XCTAssertEqual(adopted.training?.receipts.count, (trained.training?.receipts.count ?? 0) + 1)
        XCTAssertEqual(try store.saveTrainingPlan(request, for: career), adopted); XCTAssertEqual(writes, oldWrites + 1)
        XCTAssertEqual(try Data(contentsOf: player), playerBytes)
    }

    func testUncertainAdoptionRetryAndAlreadyAdoptedSamePlanAreNoWriteWhileCASStillApplies() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career("uncertain-retry"); var failAfterWrite = false, writes = 0
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
            if failAfterWrite { failAfterWrite = false; throw CocoaError(.fileWriteUnknown) }
        })
        let original = try store.open(for: career), request = command(original, ai: .v1)
        failAfterWrite = true
        XCTAssertThrowsError(try store.saveTrainingPlan(request, for: career))
        let bytes = try Data(contentsOf: store.url(for: career.id)), oldWrites = writes
        let adopted = try store.saveTrainingPlan(request, for: career)
        XCTAssertEqual(adopted.version, 3); XCTAssertEqual(adopted.training?.clubAI?.commandID, request.id)
        XCTAssertTrue(try store.saveTrainingPlan(command(adopted, ai: .v1), for: career) == adopted)
        XCTAssertTrue(try store.saveTrainingPlan(command(adopted), for: career) == adopted)
        let changed = ManagerSaveTrainingPlanCommand(id: request.id, expectedRevision: request.expectedRevision,
            expectedGameDate: request.expectedGameDate, plan: plan(.rest), clubAI: .v1)
        XCTAssertThrowsError(try store.saveTrainingPlan(changed, for: career))
        XCTAssertThrowsError(try store.saveTrainingPlan(command(original, ai: .v1), for: career))
        let wrongDate = ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: adopted.revision,
            expectedGameDate: "2026-04-02", plan: request.plan, clubAI: .v1)
        XCTAssertThrowsError(try store.saveTrainingPlan(wrongDate, for: career))
        XCTAssertThrowsError(try store.advanceDate(date(adopted, id: request.id), for: career))
        XCTAssertEqual(writes, oldWrites); XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testActiveLegacyMatchBlocksAIAdoptionAndPreservesItsOriginalDecisionBoundary() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career("active-lock"), store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        let initial = try store.open(for: career), trainingRequest = command(initial)
        let trained = try store.saveTrainingPlan(trainingRequest, for: career)
        let active = try start(trained, store: store, career: career)
        let game = try XCTUnwrap(active.play?.activeMatch?.game), bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertNil(active.play?.activeMatch?.clubAIDecisions)
        XCTAssertThrowsError(try store.saveTrainingPlan(command(active, ai: .v1), for: career))
        XCTAssertTrue(try store.saveTrainingPlan(trainingRequest, for: career) == active)
        let read = try XCTUnwrap(store.load(for: career))
        XCTAssertEqual(read.version, 4); XCTAssertEqual(read.battingSides, active.battingSides)
        XCTAssertNil(read.training?.clubAI)
        XCTAssertEqual(read.play?.activeMatch?.game, game)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
    }

    func testForcedHighFatigueStarterUsesFirstEligibleFixedRotationMemberAndAdvancesFromActualStarter() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career("forced-starter"), store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        let initial = try store.open(for: career), fixture = try XCTUnwrap(initial.nextFixture)
        let opponent = fixture.homeID == career.teamID ? fixture.awayID : fixture.homeID
        let rotation = ManagerLineupRules.suggest(roster: initial.roster(opponent)).rotation
        var fixtureWorld = initial
        for index in fixtureWorld.players.indices {
            if fixtureWorld.players[index].id == rotation[0] { fixtureWorld.players[index].fatigue = 80 }
            if fixtureWorld.players[index].id == rotation[1] { fixtureWorld.players[index].fatigue = 20 }
        }
        fixtureWorld.revision += 1
        try store.commit(fixtureWorld, for: career, expectedRevision: initial.revision)
        let adopted = try store.saveTrainingPlan(command(fixtureWorld, ai: .v1), for: career)
        XCTAssertEqual(adopted.training?.clubAI?.rotations[opponent], rotation)
        let active = try start(adopted, store: store, career: career)
        let decision = try XCTUnwrap(active.play?.activeMatch?.clubAIDecisions?.first { $0.teamID == opponent })
        XCTAssertEqual(decision.scheduledStarterID, rotation[0]); XCTAssertEqual(decision.starterID, rotation[1])
        XCTAssertEqual(active.play?.activeMatch?.rotationBefore[opponent], rotation[1])
        let done = try finish(active, store: store, career: career)
        XCTAssertEqual(done.play?.matches.count, 5)
        XCTAssertEqual(done.play?.match(fixtureID: fixture.id)?.rotationAfter[opponent], rotation[2])
        XCTAssertEqual(done.play?.nextStarters[opponent], rotation[2])
        XCTAssertEqual(done.players, adopted.players)
        let bytes = try Data(contentsOf: store.url(for: career.id))
        XCTAssertTrue(try store.load(for: career) == done)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career.id)), bytes)
        let proof = XCTAttachment(string: "case=forced-starter-policy\nmanager=\(career.id)\nfixture=\(fixture.id)\nteam=\(opponent)\nscheduled=\(rotation[0])\nactual=\(rotation[1])\nfollowing=\(rotation[2])\nnot-a-natural-season-rate=true")
        proof.name = "manager-club-ai-forced-starter"; proof.lifetime = .keepAlways; add(proof)
    }

    func testProgressedRecoveryGenerationPreservesAIAdoptionDecisionsAndTrainingPrefix() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let profile = directory.appendingPathComponent("profiles.json")
        var draft = ManagerDraft(id: id("recovery-profile")); draft.name = "한지훈"; draft.teamID = "pro-stars"
        let career = try ManagerCareerStore(url: profile).create(draft), originalStore = ManagerWorldStore(profileURL: profile)
        let legacy = try legacyRestDay(originalStore, career: career)
        let adopted = try originalStore.saveTrainingPlan(command(legacy, ai: .v1), for: career)
        let original = try originalStore.advanceDate(date(adopted), for: career)
        let service = ManagerBackupStore(profileURL: profile)
        let source = try XCTUnwrap(service.recoveryInventory().sources.first { $0.kind == .legacy })
        let candidate = try service.prepareRecovery(sourceID: source.id), first = try service.commitRecovery(candidate)
        let firstStore = ManagerWorldStore(profileURL: first.activeProfileURL)
        let firstWorld = try XCTUnwrap(firstStore.load(for: career))
        XCTAssertTrue(firstWorld == original)
        let progressed = try firstStore.advanceDate(date(firstWorld), for: career)
        let oldBytes = try Data(contentsOf: firstStore.url(for: career.id))
        let generationID = "generation:" + candidate.operationID.uuidString
        let selected = try XCTUnwrap(service.recoveryInventory().sources.first { $0.id == generationID })
        XCTAssertEqual(selected.summary.careers.first { $0.id == career.id }?.gameDate, progressed.gameDate)
        let prepared = try service.prepareRecovery(sourceID: generationID), second = try service.commitRecovery(prepared)
        let secondStore = ManagerWorldStore(profileURL: second.activeProfileURL)
        let recovered = try XCTUnwrap(secondStore.load(for: career))
        XCTAssertTrue(recovered == progressed)
        XCTAssertEqual(recovered.training?.clubAI, original.training?.clubAI)
        XCTAssertEqual(recovered.training.map { Array($0.days.prefix(1)) }, original.training?.days)
        XCTAssertEqual(try Data(contentsOf: firstStore.url(for: career.id)), oldBytes)
        XCTAssertThrowsError(try firstStore.load(for: career))
        let next = try secondStore.advanceDate(date(recovered), for: career)
        XCTAssertEqual(next.training?.days.count, 3)
        XCTAssertEqual(next.training.map { Array($0.days.prefix(2)) }, progressed.training?.days)
        XCTAssertEqual(next.training?.clubAI, original.training?.clubAI)
    }

    func testCompletedLegacyGamesAndDaysSurviveAIAdoptionWhileAlteredBoundaryEvidenceIsRejected() throws {
        let directory = try folder(); defer { try? FileManager.default.removeItem(at: directory) }
        let career = career("completed-legacy-boundary")
        let store = ManagerWorldStore(profileURL: directory.appendingPathComponent("profiles.json"))
        let initial = try store.open(for: career)
        let trained = try store.saveTrainingPlan(command(initial), for: career)
        let completed = try finish(start(trained, store: store, career: career), store: store, career: career)
        let originalMatches = try XCTUnwrap(completed.play?.matches)
        XCTAssertEqual(originalMatches.count, 5)
        XCTAssertTrue(originalMatches.allSatisfy { $0.completedRevision != nil && $0.clubAIDecisions == nil })
        let jump = ManagerAdvanceDateCommand(id: UUID(), expectedRevision: completed.revision,
            expectedGameDate: completed.gameDate, kind: .nextGameDate)
        let legacy = try store.advanceDate(jump, for: career)
        XCTAssertEqual(legacy.gameDate, "2026-04-07"); XCTAssertEqual(legacy.training?.days.count, 6)
        XCTAssertTrue(legacy.training?.days.allSatisfy { $0.clubAIVersion == nil && $0.players.allSatisfy { $0.aiReason == nil } } == true)

        let adopted = try store.saveTrainingPlan(command(legacy, ai: .v1), for: career)
        XCTAssertEqual(adopted.version, 4)
        XCTAssertEqual(adopted.players, legacy.players); XCTAssertEqual(adopted.play, legacy.play)
        XCTAssertEqual(adopted.training?.days, legacy.training?.days)
        XCTAssertEqual(adopted.training?.initialPlayers, legacy.training?.initialPlayers)
        XCTAssertTrue(try store.load(for: career) == adopted)
        let after = try finish(start(adopted, store: store, career: career), store: store, career: career)
        let matches = try XCTUnwrap(after.play?.matches)
        XCTAssertEqual(matches.count, 10)
        XCTAssertEqual(Array(matches.prefix(5)), originalMatches)
        XCTAssertTrue(matches.suffix(5).allSatisfy { $0.clubAIDecisions != nil && $0.completedRevision != nil })
        XCTAssertEqual(after.training?.days, legacy.training?.days)
        XCTAssertTrue(try store.load(for: career) == after)

        let worldURL = store.url(for: career.id), clean = try Data(contentsOf: worldURL)
        var oldDayObject = try XCTUnwrap(JSONSerialization.jsonObject(with: clean) as? [String: Any])
        var training = try XCTUnwrap(oldDayObject["training"] as? [String: Any])
        var days = try XCTUnwrap(training["days"] as? [[String: Any]])
        days[0]["clubAIVersion"] = 1
        training["days"] = days; oldDayObject["training"] = training
        let changedOldDay = try JSONSerialization.data(withJSONObject: oldDayObject, options: [.sortedKeys])
        try changedOldDay.write(to: worldURL, options: .atomic)
        XCTAssertThrowsError(try store.load(for: career))
        XCTAssertEqual(try Data(contentsOf: worldURL), changedOldDay)
        try clean.write(to: worldURL, options: .atomic)

        var decisionObject = try XCTUnwrap(JSONSerialization.jsonObject(with: clean) as? [String: Any])
        var play = try XCTUnwrap(decisionObject["play"] as? [String: Any])
        var encodedMatches = try XCTUnwrap(play["matches"] as? [[String: Any]])
        let matchIndex = try XCTUnwrap(encodedMatches.firstIndex { ($0["clubAIDecisions"] as? [[String: Any]])?.isEmpty == false })
        var decisions = try XCTUnwrap(encodedMatches[matchIndex]["clubAIDecisions"] as? [[String: Any]])
        // UUID-keyed Codable dictionaries are represented as alternating key/value arrays.
        var values = try XCTUnwrap(decisions[0]["battingValues"] as? [Any])
        XCTAssertEqual(values.count, 18)
        guard values.count >= 2 else { throw ManagerClubAIError.invalidRoster }
        let key = try XCTUnwrap(values.first as? String)
        XCTAssertNotNil(UUID(uuidString: key))
        let originalValue = try XCTUnwrap(values[1] as? Double)
        values[1] = originalValue + 0.125
        decisions[0]["battingValues"] = values
        encodedMatches[matchIndex]["clubAIDecisions"] = decisions
        play["matches"] = encodedMatches; decisionObject["play"] = play
        let changedDecision = try JSONSerialization.data(withJSONObject: decisionObject, options: [.sortedKeys])
        try changedDecision.write(to: worldURL, options: .atomic)
        XCTAssertThrowsError(try store.load(for: career))
        XCTAssertEqual(try Data(contentsOf: worldURL), changedDecision)
        try clean.write(to: worldURL, options: .atomic)
        XCTAssertTrue(try store.load(for: career) == after)
        XCTAssertEqual(try Data(contentsOf: worldURL), clean)
    }
}
