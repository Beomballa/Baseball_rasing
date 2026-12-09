import XCTest
@testable import BM

@MainActor final class ManagerTrainingTests: XCTestCase {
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

    private func career() -> ManagerCareer {
        ManagerCareer(id: UUID(uuidString: "A3560000-0000-4000-8000-000000000001")!, name: "한지훈", teamID: "pro-stars",
                      leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
    }

    func testDomesticCoachOpeningMatchesTheAuthoredTeamsAndSpecialtyTargets() throws {
        let clubs = ManagerCareerStore.teamIDs
        let expected = ["A-B-B--", "C-B----", "A-A-B-B", "C-B----", "B-B-C--",
                        "A-S-B-B", "B-B-C--", "B-B---C", "B-C----", "B-A---B"]
        let reserveCounts = [1, 0, 2, 0, 0, 2, 0, 0, 0, 1]
        XCTAssertEqual(clubs.count, expected.count)
        for (offset, club) in clubs.enumerated() {
            let staff = try XCTUnwrap(ManagerCoachStaff.opening(for: club))
            let actual = ManagerCoachSpecialty.allCases.map { staff.assigned(in: $0)?.grade.rawValue ?? "-" }.joined(separator: "-")
            XCTAssertEqual(actual, expected[offset], club)
            XCTAssertEqual(staff.owned.count - staff.assignmentCount, reserveCounts[offset], club)
        }
        let initial = try ManagerWorldGeneration.make(for: career())
        let roster = initial.roster(initial.controlledClubID)
        XCTAssertEqual(initial.coachStaff?.assignmentCount, 2)
        XCTAssertEqual(roster.filter(ManagerCoachSpecialty.hitting.applies).count, 14)
        XCTAssertEqual(roster.filter(ManagerCoachSpecialty.pitching.applies).count, 12)
        XCTAssertTrue(roster.filter(ManagerCoachSpecialty.outfield.applies).allSatisfy { ["LF", "CF", "RF"].contains($0.position) })
        XCTAssertEqual(roster.filter(ManagerCoachSpecialty.baserunning.applies).count, 14)
    }

    func testCoachRecruitmentWeightsAndPackUsePublishedCatalog() {
        var counts: [ManagerCoachGrade: Int] = [:]
        for roll in 0..<ManagerCoachDrawRules.oddsDenominator {
            let grade = ManagerCoachDrawRules.grade(at: roll)!
            counts[grade, default: 0] += 1
        }
        XCTAssertEqual(counts, [.D: 4000, .C: 3000, .B: 2000, .A: 800, .S: 170, .SS: 25, .SSS: 5])
        XCTAssertNil(ManagerCoachDrawRules.grade(at: -1)); XCTAssertNil(ManagerCoachDrawRules.grade(at: 10_000))
        let pack = ManagerCoachDrawRules.cards(seed: 65, after: 7, size: .ten)
        XCTAssertEqual(pack, (7..<17).flatMap { ManagerCoachDrawRules.cards(seed: 65, after: $0, size: .single) })
        XCTAssertEqual(pack, ManagerCoachDrawRules.cards(seed: 65, after: 7, size: .ten))
    }

    func testCoachPresentationKeepsFirstHighestAndExcludesOnlyItsResultSlot() {
        let cards = [ManagerCoachCard(specialty: .hitting, grade: .B),
                     ManagerCoachCard(specialty: .baserunning, grade: .S),
                     ManagerCoachCard(specialty: .pitching, grade: .S),
                     ManagerCoachCard(specialty: .outfield, grade: .C)]
            + Array(repeating: ManagerCoachCard(specialty: .hitting, grade: .B), count: 6)
        var reveal = ManagerCoachDrawPresentation(cards: cards)
        XCTAssertEqual(reveal.featuredIndex, 1)
        XCTAssertNil(reveal.shownIndex); XCTAssertNil(reveal.selectedCard)
        reveal.select(2)
        XCTAssertNil(reveal.selectedCard)
        reveal.revealNext(); reveal.revealNext(); reveal.revealNext()
        XCTAssertEqual(reveal.revealed, 3); XCTAssertEqual(reveal.shownIndex, 2)
        XCTAssertFalse(reveal.isComplete)
        reveal.revealAll()
        XCTAssertEqual(reveal.shownIndex, 1); XCTAssertEqual(reveal.selectedCard, cards[1])
        XCTAssertEqual(reveal.otherIndices, [0, 2, 3, 4, 5, 6, 7, 8, 9])
        reveal.select(2); reveal.revealAll(); reveal.revealNext()
        XCTAssertEqual(reveal.selectedCard, cards[2]); XCTAssertEqual(reveal.shownIndex, 1)
        XCTAssertEqual(reveal.cards, cards)
    }

    func testCoachPresentationReopensRecordedCardsWithoutASecondDraw() {
        let original = ManagerCoachDrawRules.cards(seed: 17, after: 0, size: .ten)
        var drawn = ManagerCoachDrawPresentation(cards: original)
        for _ in 0..<12 { drawn.revealNext() }
        let reopened = ManagerCoachDrawPresentation(cards: original, completed: true)
        XCTAssertEqual(drawn, reopened)
        let card = ManagerCoachCard(specialty: .pitching, grade: .SSS)
        var single = ManagerCoachDrawPresentation(cards: [card]); single.revealAll()
        XCTAssertTrue(single.isComplete); XCTAssertEqual(single.selectedCard, card)
        XCTAssertEqual(single.shownIndex, 0); XCTAssertTrue(single.otherIndices.isEmpty)
    }

    func testCoachCardsUsePublishedSpecialtyEffectsAndDuplicateDismissalKeepsPlacement() throws {
        let world = try ManagerWorldGeneration.make(for: career())
        let players = world.roster(world.controlledClubID)
        let outfielder = try XCTUnwrap(players.first { ["LF", "CF", "RF"].contains($0.position) })
        let pitcher = try XCTUnwrap(players.first { $0.role == .pitcher })
        let hitting = ManagerCoachCard(specialty: .hitting, grade: .S)
        let outfield = ManagerCoachCard(specialty: .outfield, grade: .A)
        let baserunning = ManagerCoachCard(specialty: .baserunning, grade: .SSS)
        let pitching = ManagerCoachCard(specialty: .pitching, grade: .SSS)
        XCTAssertEqual(ManagerCoachEffect.combined([hitting, outfield], for: outfielder), .init(growthPercent: 23, conditionCare: 12))
        XCTAssertEqual(ManagerCoachEffect.combined([hitting, outfield, baserunning], for: outfielder), .init(growthPercent: 30, conditionCare: 12))
        XCTAssertEqual(ManagerCoachEffect.combined([hitting, hitting, outfield, pitching], for: pitcher), .init(growthPercent: 17, conditionCare: 8))
        var state = ManagerCoachPresetState(owned: [hitting], assignments: [hitting], newOpening: true)
        try state.apply(.recruit(.init(size: .single, cards: [hitting])))
        XCTAssertEqual(state.available, [hitting]); XCTAssertEqual(state.ownedCount, 2)
        XCTAssertEqual(state.activeIDs, [hitting.id]); XCTAssertEqual(state.drawCount, 1)
        try state.apply(.dismiss(coachID: hitting.id))
        XCTAssertEqual(state.activeIDs, [hitting.id]); XCTAssertEqual(state.ownedCount, 1)
        try state.apply(.dismiss(coachID: hitting.id))
        XCTAssertTrue(state.available.isEmpty); XCTAssertTrue(state.activeIDs.isEmpty)
        XCTAssertEqual(state.drawCount, 1)
    }

    func testCoachRecruitmentSpendsExactlyOnceAndCreditsOnlyControlledCompletion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coach-recruit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = folder.appendingPathComponent("managers.json"), manager = career()
        let store = ManagerWorldStore(profileURL: profiles)
        let initial = try store.open(for: manager)
        XCTAssertEqual(initial.coachStaff?.recruitmentTickets(in: initial), 10)
        let request = ManagerCoachDrawCommand(id: UUID(), expectedRevision: initial.revision, expectedGameDate: initial.gameDate, size: .ten)
        let first = try store.drawCoaches(request, for: manager)
        XCTAssertEqual(first.result.cards.count, 10)
        XCTAssertEqual(first.world.coachStaff?.recruitmentTickets(in: first.world), 0)
        XCTAssertEqual(first.world.coachStaff?.presetState.ownedCount, (initial.coachStaff?.presetState.ownedCount ?? 0) + 10)
        XCTAssertEqual(first.world.coachStaff?.presetState.activeIDs, initial.coachStaff?.presetState.activeIDs)
        XCTAssertEqual(first.world.coachStaff?.presetState.presets, initial.coachStaff?.presetState.presets)
        var masked = first.world; masked.coachStaff = initial.coachStaff; masked.revision = initial.revision
        XCTAssertEqual(masked, initial)
        let cold = ManagerWorldStore(profileURL: profiles)
        XCTAssertEqual(try cold.drawCoaches(request, for: manager).world, first.world)
        XCTAssertEqual(try cold.drawCoaches(request, for: manager).result, first.result)
        let spent = ManagerCoachDrawCommand(id: UUID(), expectedRevision: first.world.revision,
                                            expectedGameDate: first.world.gameDate, size: .single)
        XCTAssertThrowsError(try cold.drawCoaches(spent, for: manager))
        var forged = first.world
        forged.coachStaff?.presetCommands = [.init(id: request.id, expectedRevision: request.expectedRevision,
            expectedGameDate: request.expectedGameDate, action: .recruit(.init(size: .ten, cards: Array(first.result.cards.dropLast()))))]
        XCTAssertThrowsError(try forged.validate(for: manager))

        let fixture = try XCTUnwrap(first.world.nextFixture), lineup = ManagerLineupRules.suggest(in: first.world)
        let confirm = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: first.world.revision,
            expectedGameDate: first.world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: try XCTUnwrap(lineup.rotation.first))
        let prepared = try store.confirmFixture(confirm, for: manager)
        var game = try store.startMatch(.init(id: UUID(), expectedRevision: prepared.revision,
            expectedGameDate: prepared.gameDate, fixtureID: fixture.id, confirmationID: confirm.id), for: manager)
        XCTAssertEqual(game.coachStaff?.recruitmentTickets(in: game), 0)
        var steps = 0
        while let active = game.play?.activeMatch, steps < 30 {
            game = try store.advanceMatch(.init(id: UUID(), expectedRevision: game.revision, expectedGameDate: game.gameDate,
                                               fixtureID: fixture.id, expectedEventCount: active.game.events.count), for: manager)
            steps += 1
        }
        XCTAssertNil(game.play?.activeMatch)
        XCTAssertEqual(game.play?.completedFixtureIDs().count, 5)
        XCTAssertEqual(game.coachStaff?.recruitmentTickets(in: game), 1)
        let second = try store.drawCoaches(.init(id: UUID(), expectedRevision: game.revision,
            expectedGameDate: game.gameDate, size: .single), for: manager)
        XCTAssertEqual(second.world.coachStaff?.recruitmentTickets(in: second.world), 0)
        XCTAssertEqual(second.world.play, game.play)
        let recruit = try XCTUnwrap(second.result.cards.first)
        let saved = try store.saveCoachPreset(presetCommand(.save(slot: .three, coachIDs: [recruit.id]), in: second.world), for: manager)
        XCTAssertEqual(saved.coachStaff?.presetState.presets[.three], [recruit.id])
        XCTAssertEqual(saved.coachStaff?.presetState.activeIDs, initial.coachStaff?.presetState.activeIDs)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profiles).load(for: manager), saved)
    }

    func testLegacyRecruitmentEnrollmentDoesNotGrantOpeningTicketsOrCoaches() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coach-recruit-legacy-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = folder.appendingPathComponent("managers.json"), manager = career()
        let store = ManagerWorldStore(profileURL: profiles)
        var legacy = try store.open(for: manager)
        legacy.coachStaff = nil
        let file = store.url(for: manager.id), before = try encoded(legacy)
        try before.write(to: file, options: .atomic)
        let cold = ManagerWorldStore(profileURL: profiles)
        XCTAssertEqual(try cold.open(for: manager), legacy)
        XCTAssertEqual(try Data(contentsOf: file), before)
        let request = ManagerCoachRecruitmentEnrollCommand(id: UUID(), expectedRevision: legacy.revision, expectedGameDate: legacy.gameDate)
        let enrolled = try cold.enrollCoachRecruitment(request, for: manager)
        XCTAssertEqual(enrolled.coachStaff?.recruitmentTickets(in: enrolled), 0)
        XCTAssertEqual(enrolled.coachStaff?.presetState.ownedCount, 0)
        XCTAssertEqual(enrolled.coachStaff?.presetState.activeIDs, [])
        XCTAssertEqual(enrolled.revision, legacy.revision + 1)
        XCTAssertEqual(try cold.enrollCoachRecruitment(request, for: manager), enrolled)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profiles).load(for: manager), enrolled)
    }

    func testCoachAttendanceUsesKSTAndKeepsThirtyDayRewardHistoryAcrossReopen() throws {
        let formatter = ISO8601DateFormatter()
        let beforeMidnight = try XCTUnwrap(formatter.date(from: "2026-12-08T14:59:59Z"))
        let midnight = try XCTUnwrap(formatter.date(from: "2026-12-08T15:00:00Z"))
        XCTAssertEqual(ManagerCoachAttendanceRules.day(for: beforeMidnight), "2026-12-08")
        XCTAssertEqual(ManagerCoachAttendanceRules.day(for: midnight), "2026-12-09")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coach-attendance-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = folder.appendingPathComponent("managers.json"), manager = career()
        let store = ManagerWorldStore(profileURL: profiles)
        let initial = try store.open(for: manager)
        var world = initial
        let expected = [1, 1, 3, 1, 1, 1, 10, 1, 1, 3, 1, 1, 1, 20, 1, 1, 3, 1, 1, 1, 30, 1, 1, 5, 1, 1, 1, 1, 1, 50]
        XCTAssertEqual(expected.reduce(0, +), 146)
        func command(for day: Date, of current: ManagerWorld) -> ManagerCoachAttendanceCommand {
            .init(id: UUID(), expectedRevision: current.revision, expectedGameDate: current.gameDate,
                  localDay: ManagerCoachAttendanceRules.day(for: day))
        }
        for (index, amount) in expected.enumerated() {
            let now = beforeMidnight.addingTimeInterval(Double(index * 2) * 86_400)
            let claim = command(for: now, of: world)
            let saved = try store.claimCoachAttendance(claim, for: manager, now: now)
            XCTAssertEqual(saved.reward.tickets, amount, "누적 \(index + 1)일")
            XCTAssertEqual(saved.world.coachStaff?.presetState.attendance.count, index + 1)
            XCTAssertThrowsError(try store.claimCoachAttendance(command(for: now, of: saved.world), for: manager, now: now))
            if index == 0 {
                XCTAssertThrowsError(try store.claimCoachAttendance(command(for: now.addingTimeInterval(-86_400), of: saved.world),
                    for: manager, now: now.addingTimeInterval(-86_400)))
                XCTAssertEqual(try ManagerWorldStore(profileURL: profiles).claimCoachAttendance(claim, for: manager, now: midnight).world, saved.world)
            }
            world = saved.world
        }
        XCTAssertEqual(world.coachStaff?.recruitmentTickets(in: world), 156)
        XCTAssertEqual(world.coachStaff?.presetState.attendance.last?.tickets, 50)
        XCTAssertThrowsError(try store.claimCoachAttendance(command(for: beforeMidnight.addingTimeInterval(60 * 86_400), of: world),
            for: manager, now: beforeMidnight.addingTimeInterval(60 * 86_400)))
        let reopened = try ManagerWorldStore(profileURL: profiles).load(for: manager)
        XCTAssertEqual(reopened, world)
        var masked = world; masked.coachStaff = initial.coachStaff; masked.revision = initial.revision
        XCTAssertEqual(masked, initial)
    }

    func testCoachPlacementPersistsOnlyOwnedSameSpecialtyAndIsIsolatedFromTrainingAndMatches() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coach-state-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = folder.appendingPathComponent("managers.json")
        let source = career()
        let manager = ManagerCareer(id: source.id, name: source.name, teamID: "pro-falcons", leagueID: source.leagueID,
                                    startDate: source.startDate, gameDate: source.gameDate)
        let store = ManagerWorldStore(profileURL: profiles)
        let started = try store.open(for: manager)
        let trained = try store.saveTrainingPlan(ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: started.revision,
            expectedGameDate: started.gameDate, plan: ManagerTrainingPlan()), for: manager)
        let pool = try XCTUnwrap(trained.coachStaff)
        XCTAssertEqual(pool.assigned(in: .pitching)?.grade, .S)
        func request(_ world: ManagerWorld, specialty: ManagerCoachSpecialty, id: String?, uuid: UUID = UUID()) -> ManagerCoachPlacementCommand {
            .init(id: uuid, expectedRevision: world.revision, expectedGameDate: world.gameDate, specialty: specialty, coachID: id)
        }
        let reserve = try XCTUnwrap(pool.choices(in: .pitching).first { $0.grade == .C })
        let wrong = request(trained, specialty: .hitting, id: reserve.id)
        XCTAssertThrowsError(try store.saveCoachPlacement(wrong, for: manager))

        let change = request(trained, specialty: .pitching, id: reserve.id)
        let saved = try store.saveCoachPlacement(change, for: manager)
        XCTAssertEqual(try store.saveCoachPlacement(change, for: manager), saved)
        XCTAssertEqual(saved.coachStaff?.assigned(in: .pitching), reserve)
        XCTAssertEqual(saved.coachStaff?.owned, pool.owned)
        var withoutCoachPatch = saved
        withoutCoachPatch.coachStaff = trained.coachStaff; withoutCoachPatch.revision = trained.revision
        XCTAssertEqual(withoutCoachPatch, trained)
        XCTAssertThrowsError(try store.saveCoachPlacement(request(trained, specialty: .pitching, id: nil), for: manager))
        XCTAssertThrowsError(try store.saveCoachPlacement(request(saved, specialty: .pitching, id: nil, uuid: change.id), for: manager))

        let unset = try store.saveCoachPlacement(request(saved, specialty: .pitching, id: nil), for: manager)
        XCTAssertNil(unset.coachStaff?.assigned(in: .pitching))
        XCTAssertEqual(unset.coachStaff?.owned, pool.owned)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profiles).load(for: manager), unset)
        let updatedPlan = try store.saveTrainingPlan(ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: unset.revision,
            expectedGameDate: unset.gameDate, plan: ManagerTrainingPlan(focus: .skills)), for: manager)
        XCTAssertEqual(updatedPlan.coachStaff, unset.coachStaff)
        let fixture = try XCTUnwrap(updatedPlan.nextFixture), lineup = ManagerLineupRules.suggest(in: updatedPlan)
        let confirm = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: updatedPlan.revision, expectedGameDate: updatedPlan.gameDate,
            fixtureID: fixture.id, lineup: lineup, starterID: try XCTUnwrap(lineup.rotation.first))
        let prepared = try store.confirmFixture(confirm, for: manager)
        let active = try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: prepared.revision,
            expectedGameDate: prepared.gameDate, fixtureID: fixture.id, confirmationID: confirm.id), for: manager)
        XCTAssertThrowsError(try store.saveCoachPlacement(request(active, specialty: .pitching, id: reserve.id), for: manager))
        XCTAssertEqual(try store.load(for: manager), active)
    }

    func testOpeningLegacyCoachlessWorldDoesNotBackfillOrRewriteIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coach-legacy-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = folder.appendingPathComponent("managers.json"), manager = career()
        let store = ManagerWorldStore(profileURL: profiles)
        var legacy = try store.open(for: manager)
        legacy.coachStaff = nil
        let file = store.url(for: manager.id), encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(legacy)
        try bytes.write(to: file, options: .atomic)
        let cold = ManagerWorldStore(profileURL: profiles)
        XCTAssertEqual(try cold.open(for: manager), legacy)
        XCTAssertNil(try cold.load(for: manager)?.coachStaff)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        let command = ManagerCoachPlacementCommand(id: UUID(), expectedRevision: legacy.revision,
            expectedGameDate: legacy.gameDate, specialty: .hitting, coachID: "hitting-C")
        XCTAssertThrowsError(try cold.saveCoachPlacement(command, for: manager))
        XCTAssertThrowsError(try cold.saveCoachPreset(presetCommand(.save(slot: .one, coachIDs: []), in: legacy), for: manager))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testCoachPresetsSaveSeparatelyFromActiveAndDismissWithExactIntent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coach-presets-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = folder.appendingPathComponent("managers.json"), manager = falconsCareer()
        let store = ManagerWorldStore(profileURL: profiles)
        let initial = try store.open(for: manager)
        let opening = try XCTUnwrap(initial.coachStaff?.presetState)
        XCTAssertEqual(opening.active, .one)
        XCTAssertEqual(opening.activeIDs.count, 3)
        XCTAssertEqual(opening.available.count, 6)
        let hitting = try XCTUnwrap(opening.available.first { $0.specialty == .hitting }).id
        let otherHitting = try XCTUnwrap(opening.available.first { $0.specialty == .hitting && $0.id != hitting }).id
        let four = ManagerCoachSpecialty.allCases.compactMap { role in opening.available.first { $0.specialty == role }?.id }
        XCTAssertEqual(four.count, 4)
        for ids in [four, [hitting, otherHitting], [hitting, hitting], ["missing-pitcher"]] {
            XCTAssertThrowsError(try store.saveCoachPreset(presetCommand(.save(slot: .two, coachIDs: ids), in: initial), for: manager))
        }
        XCTAssertThrowsError(try store.saveCoachPreset(presetCommand(.activate(.three), in: initial), for: manager))
        XCTAssertEqual(try store.load(for: manager), initial)
        let staged = try store.saveCoachPreset(presetCommand(.save(slot: .two, coachIDs: [hitting]), in: initial), for: manager)
        XCTAssertEqual(staged.coachStaff?.presetState.activeIDs, opening.activeIDs)
        XCTAssertEqual(staged.coachStaff?.presetState.presets[.two], [hitting])
        let active = try store.saveCoachPreset(presetCommand(.activate(.two), in: staged), for: manager)
        XCTAssertEqual(active.coachStaff?.presetState.activeIDs, [hitting])
        let edited = try store.saveCoachPreset(presetCommand(.save(slot: .two, coachIDs: [otherHitting]), in: active), for: manager)
        XCTAssertEqual(edited.coachStaff?.presetState.activeIDs, [hitting])
        XCTAssertEqual(edited.coachStaff?.presetState.presets[.two], [otherHitting])
        XCTAssertEqual(edited.coachStaff?.presetState.isApplied(.two), false)
        let reapplied = try store.saveCoachPreset(presetCommand(.activate(.two), in: edited), for: manager)
        XCTAssertEqual(reapplied.coachStaff?.presetState.activeIDs, [otherHitting])
        let third = try store.saveCoachPreset(presetCommand(.save(slot: .three, coachIDs: [otherHitting]), in: reapplied), for: manager)
        let dismissal = presetCommand(.dismiss(coachID: otherHitting), in: third)
        let dismissed = try store.saveCoachPreset(dismissal, for: manager)
        XCTAssertEqual(dismissed.coachStaff?.presetState.available.map(\.id), opening.available.map(\.id).filter { $0 != otherHitting })
        XCTAssertEqual(dismissed.coachStaff?.presetState.activeIDs, [])
        XCTAssertEqual(dismissed.coachStaff?.presetState.presets[.two], [])
        XCTAssertEqual(dismissed.coachStaff?.presetState.presets[.three], [])
        XCTAssertEqual(dismissed.coachStaff?.presetState.presets[.one], opening.presets[.one])
        let cold = ManagerWorldStore(profileURL: profiles)
        XCTAssertEqual(try cold.load(for: manager), dismissed)
        let disk = try Data(contentsOf: store.url(for: manager.id))
        XCTAssertEqual(try cold.saveCoachPreset(dismissal, for: manager), dismissed)
        XCTAssertThrowsError(try cold.saveCoachPreset(presetCommand(.activate(.three), in: dismissed, id: dismissal.id), for: manager))
        XCTAssertThrowsError(try cold.saveCoachPreset(presetCommand(.save(slot: .three, coachIDs: [otherHitting]), in: dismissed), for: manager))
        XCTAssertThrowsError(try cold.saveCoachPreset(presetCommand(.activate(.one), in: third), for: manager))
        XCTAssertEqual(try Data(contentsOf: store.url(for: manager.id)), disk)
        var masked = dismissed
        masked.coachStaff = initial.coachStaff; masked.revision = initial.revision
        XCTAssertEqual(masked, initial)
    }

    func testLegacyFourCoachLineupRemainsUntilSavedPresetIsApplied() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coach-legacy-four-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = folder.appendingPathComponent("managers.json"), manager = falconsCareer()
        let store = ManagerWorldStore(profileURL: profiles)
        var legacy = try store.open(for: manager)
        legacy.coachStaff = ManagerCoachStaff.opening(for: manager.teamID)
        let legacyBytes = try encoded(legacy), file = store.url(for: manager.id)
        try legacyBytes.write(to: file, options: .atomic)
        let cold = ManagerWorldStore(profileURL: profiles)
        XCTAssertEqual(try cold.open(for: manager), legacy)
        XCTAssertEqual(try Data(contentsOf: file), legacyBytes)
        let opening = try XCTUnwrap(legacy.coachStaff?.presetState)
        XCTAssertNil(opening.active)
        XCTAssertEqual(opening.activeIDs.count, 4)
        let chosen = Array(opening.activeIDs.prefix(3))
        let saved = try cold.saveCoachPreset(presetCommand(.save(slot: .one, coachIDs: chosen), in: legacy), for: manager)
        XCTAssertEqual(saved.coachStaff?.presetState.activeIDs, opening.activeIDs)
        let applied = try cold.saveCoachPreset(presetCommand(.activate(.one), in: saved), for: manager)
        XCTAssertEqual(applied.coachStaff?.presetState.activeIDs, chosen)
        XCTAssertEqual(applied.coachStaff?.presetState.available, opening.available)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profiles).load(for: manager), applied)
    }

    func testCoachEffectsStartOnNewClosingDatesWithoutRewritingLegacyOrUsingSavedDraft() throws {
        var base = try world()
        for index in base.players.indices { base.players[index].fatigue = 61 }
        let openingStaff = try XCTUnwrap(base.coachStaff)
        base.coachStaff = nil
        let planned = try save(.init(focus: .skills), in: base)
        var legacy = try close(["2026-04-02"], in: planned)
        let prefix = try encoded(legacy.training?.days)
        legacy.coachStaff = openingStaff
        let drafted = try XCTUnwrap(legacy.coachStaff)
        let draftCommand = presetCommand(.save(slot: .two, coachIDs: []), in: legacy)
        legacy.coachStaff?.presetCommands = [draftCommand]
        legacy.revision += 1
        XCTAssertNil(legacy.training?.coachEffectsAdoptedRevision)
        let beforeRead = try encoded(legacy)
        let predicted = try ManagerTrainingRules.preview(in: legacy)
        XCTAssertEqual(try encoded(legacy), beforeRead)
        let batter = try XCTUnwrap(legacy.roster(legacy.controlledClubID).first { $0.role == .batter })
        let expected = try XCTUnwrap(drafted.assigned(in: .hitting)).effect
        let next = try close(["2026-04-03"], in: legacy)
        XCTAssertEqual(next.training?.coachEffectsAdoptedRevision, next.revision)
        XCTAssertEqual(try encoded(next.training?.days.prefix(1).map { $0 }), prefix)
        let rows = try XCTUnwrap(next.training?.days.last?.players)
        XCTAssertEqual(rows, predicted)
        let result = try result(batter.id, in: rows)
        XCTAssertEqual(result.coachGrowthPercent, expected.growthPercent)
        XCTAssertEqual(result.coachRecovery, expected.conditionCare / 4 > 0 ? expected.conditionCare / 4 : nil)
        let share = 0.03 * ManagerTrainingRules.fatigueFactor(Double(batter.fatigue)) / 3
        XCTAssertEqual(try XCTUnwrap(result.changes.first).after - batter.abilities.contact,
                       share * (1 + Double(expected.growthPercent) / 100), accuracy: 1e-10)
        XCTAssertTrue(rows.filter { row in next.roster(next.controlledClubID).allSatisfy { $0.id != row.playerID } }
            .allSatisfy { $0.coachGrowthPercent == nil && $0.coachRecovery == nil })
        var switched = next
        let activate = presetCommand(.activate(.two), in: switched)
        switched.coachStaff?.presetCommands?.append(activate)
        switched.revision += 1
        let after = try close(["2026-04-04"], in: switched)
        XCTAssertEqual(after.training?.days[1], next.training?.days[1])
        XCTAssertTrue(try XCTUnwrap(after.training?.days.last?.players).allSatisfy { $0.coachGrowthPercent == nil && $0.coachRecovery == nil })
        try JSONDecoder().decode(ManagerWorld.self, from: encoded(after)).validate(for: career())
    }

    func testCoachHistoricalLegacyPlacementDoesNotReadALaterReplacement() throws {
        let manager = falconsCareer(), world = try ManagerWorldGeneration.make(for: manager)
        var staff = try XCTUnwrap(world.coachStaff)
        let original = try XCTUnwrap(staff.assigned(in: .pitching))
        let changed = try XCTUnwrap(staff.owned.first { $0.specialty == .pitching && $0.id != original.id })
        staff.changes.append(.init(id: UUID(), expectedRevision: 4, expectedGameDate: world.gameDate,
                                   specialty: .pitching, coachID: changed.id))
        XCTAssertTrue(staff.activeCards(before: 4).contains(original))
        XCTAssertFalse(staff.activeCards(before: 4).contains(changed))
        XCTAssertTrue(staff.activeCards(before: 5).contains(changed))
        XCTAssertFalse(staff.activeCards(before: 5).contains(original))
    }

    func testClubSalaryInstallmentsProrateLeapYearAndCloseExactly() throws {
        let salary = ManagerPlayerSalary(playerID: UUID(), annualWon: 127_003_001)
        let start = try GameDate("2028-02-22"), close = try GameDate("2029-01-01")
        let months = try ManagerClubFinanceRules.paymentDates(starting: start.description)
        XCTAssertEqual(months.first?.description, "2028-02-29")
        XCTAssertEqual(months.last?.description, "2028-12-31")
        let installments = try ManagerClubFinanceRules.schedule(for: salary, starting: start.description, months: months)
        XCTAssertEqual(installments[0], salary.annualWon * 8 / 366)
        XCTAssertEqual(installments.reduce(0, +), (salary.annualWon * start.days(to: close) + 365) / 366)
    }

    func testClubPayrollOnRealDateSaveIsAtomicAndNeverBackfillsOrPaysTwice() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("finance-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = folder.appendingPathComponent("managers.json"), manager = career()
        let store = ManagerWorldStore(profileURL: profiles)
        var legacy = try store.open(for: manager)
        XCTAssertNil(legacy.finances)
        legacy.gameDate = "2026-08-30"
        let url = store.url(for: manager.id)
        let bytes = try encoded(legacy)
        try bytes.write(to: url, options: .atomic)
        func advance(_ world: ManagerWorld) -> ManagerAdvanceDateCommand {
            .init(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate, kind: .oneDay)
        }
        let cold = ManagerWorldStore(profileURL: profiles)
        XCTAssertNil(try cold.load(for: manager)?.finances)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let opened = try cold.advanceDate(advance(legacy), for: manager)
        let operation = advance(opened), openedBytes = try Data(contentsOf: url)
        let shouldFail = ManagerWorldStore(profileURL: profiles, write: { _, _ in throw CocoaError(.fileWriteUnknown) })
        XCTAssertThrowsError(try shouldFail.advanceDate(operation, for: manager))
        XCTAssertEqual(try Data(contentsOf: url), openedBytes)
        let paid = try cold.advanceDate(operation, for: manager)
        let ledger = try XCTUnwrap(paid.finances)
        XCTAssertEqual(ledger.startsOn, "2026-08-30")
        XCTAssertEqual(ledger.accounts.count, 10)
        XCTAssertEqual(ledger.payroll, [.init(paidThrough: "2026-08-31", resultRevision: paid.revision)])
        let account = try XCTUnwrap(ledger.account(for: manager.teamID))
        XCTAssertEqual(account.salaries.count, 26)
        let months = try ledger.monthlyPayroll(for: account)
        let first = try XCTUnwrap(months.first)
        XCTAssertTrue(first.paid); XCTAssertGreaterThan(first.total, 0)
        XCTAssertEqual(try ledger.playerPayroll(for: account, month: first.date).values.reduce(0, +), first.total)
        XCTAssertEqual(months.reduce(0) { $0 + $1.total }, try ledger.committed(for: account))
        XCTAssertEqual(paid.players, legacy.players)
        XCTAssertEqual(try ManagerWorldStore(profileURL: profiles).advanceDate(operation, for: manager), paid)
        var corrupt = paid
        corrupt.finances?.payroll.append(try XCTUnwrap(ledger.payroll.first))
        XCTAssertThrowsError(try corrupt.validate(for: manager))
    }

    func testCoachUpgradeTermsCapsAndSeparateRollStream() throws {
        XCTAssertEqual(ManagerCoachGrade.allCases.map(ManagerCoachUpgradeRules.maximum), [3, 3, 3, 5, 7, 7, 8])
        XCTAssertEqual((2...8).compactMap { ManagerCoachUpgradeRules.terms(target: $0)?.cost },
                       [2_000_000, 3_000_000, 5_000_000, 7_500_000, 11_000_000, 15_000_000, 19_000_000])
        XCTAssertEqual((2...8).compactMap { ManagerCoachUpgradeRules.terms(target: $0)?.chance }, [100, 100, 85, 75, 65, 55, 40])
        XCTAssertNil(ManagerCoachUpgradeRules.terms(target: 9))
        let card = ManagerCoachCard(specialty: .hitting, grade: .SSS)
        XCTAssertEqual(ManagerCoachUpgradeRules.effect(for: card, level: 1), card.effect)
        XCTAssertEqual(ManagerCoachUpgradeRules.effect(for: card, level: 7), .init(growthPercent: 23, conditionCare: 11))
        XCTAssertEqual(ManagerCoachUpgradeRules.effect(for: card, level: 8), .init(growthPercent: 24, conditionCare: 12))
        let world = try ManagerWorldGeneration.make(for: upgradeCareer())
        let player = try XCTUnwrap(world.roster(world.controlledClubID).first { $0.position == "CF" })
        let outfield = ManagerCoachCard(specialty: .outfield, grade: .SSS)
        XCTAssertEqual(ManagerCoachEffect.combined([card, card, outfield], levels: [card.id: 8, outfield.id: 8],
                                                  for: player), .init(growthPercent: 30, conditionCare: 12))
        XCTAssertEqual((0..<4).map { ManagerCoachUpgradeRules.roll(seed: world.seed, attempt: $0) }, [95, 17, 86, 39])
    }

    func testDuplicateKeepsCoachingLevelAndProtectionUntilLastDismissal() throws {
        let card = ManagerCoachCard(specialty: .pitching, grade: .S)
        var staff = ManagerCoachPresetState(owned: [card], assignments: [card], newOpening: true)
        try staff.apply(.recruit(.init(size: .single, cards: [card])))
        for attempt in 0..<3 {
            let quote = try ManagerCoachUpgradeRules.quote(for: card.id, state: staff)
            let result = ManagerCoachUpgradeRules.result(for: quote, seed: 8_187_427_649_442_711_608, attempt: attempt)
            try staff.apply(.upgrade(result))
        }
        XCTAssertEqual(staff.upgradeProgress(card.id), .init(level: 3, protected: true))
        let spent = staff.upgradeSpent
        try staff.apply(.dismiss(coachID: card.id))
        XCTAssertEqual(staff.upgradeProgress(card.id), .init(level: 3, protected: true))
        XCTAssertTrue(staff.activeIDs.contains(card.id))
        try staff.apply(.dismiss(coachID: card.id))
        try staff.apply(.recruit(.init(size: .single, cards: [card])))
        XCTAssertEqual(staff.upgradeProgress(card.id), .init())
        XCTAssertEqual(staff.upgradeSpent, spent)
        XCTAssertEqual(staff.upgradeAttempts, 3)
        XCTAssertFalse(staff.activeIDs.contains(card.id))
    }

    func testCoachUpgradeStoreAtomicFailureProtectionColdReplayAndPastTraining() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coach-upgrade-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("manager.json"), manager = upgradeCareer()
        var fail = 0
        let store = ManagerWorldStore(profileURL: url, write: { data, file in
            if fail == 1 { fail = 0; throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: file, options: .atomic)
            if fail == 2 { fail = 0; throw CocoaError(.fileWriteUnknown) }
        })
        let started = try store.open(for: manager)
        let coach = try XCTUnwrap(started.coachStaff?.assigned(in: .pitching))
        XCTAssertEqual(coach.grade, .S)
        func request(_ world: ManagerWorld, coachID: String? = nil) -> ManagerCoachUpgradeRequest {
            .init(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate, coachID: coachID ?? coach.id)
        }
        func date(_ world: ManagerWorld) throws -> ManagerWorld {
            try store.advanceDate(.init(id: UUID(), expectedRevision: world.revision,
                                        expectedGameDate: world.gameDate, kind: .oneDay), for: manager)
        }
        XCTAssertThrowsError(try store.upgradeCoach(request(started), for: manager)) {
            XCTAssertEqual($0 as? ManagerCoachUpgradeError, .financeNotReady)
        }
        var rest = started; rest.gameDate = "2026-04-02"; rest.revision += 1
        try store.commit(rest, for: manager, expectedRevision: started.revision)
        let plan = try store.saveTrainingPlan(.init(id: UUID(), expectedRevision: rest.revision,
            expectedGameDate: rest.gameDate, plan: .init(focus: .skills)), for: manager)
        let baseline = try date(plan), before = try encoded(baseline)
        let file = store.url(for: manager.id)
        let usageBefore = try Data(contentsOf: file)
        let firstRequest = request(baseline)
        fail = 1
        XCTAssertThrowsError(try store.upgradeCoach(firstRequest, for: manager))
        XCTAssertEqual(try Data(contentsOf: file), usageBefore)
        XCTAssertNil(try store.savedCoachUpgrade(firstRequest, for: manager))
        let first = try store.upgradeCoach(firstRequest, for: manager)
        XCTAssertEqual(first.result.levelAfter, 2)
        let secondRequest = request(first.world)
        fail = 2
        XCTAssertThrowsError(try store.upgradeCoach(secondRequest, for: manager))
        let reread = ManagerWorldStore(profileURL: url)
        let second = try XCTUnwrap(reread.savedCoachUpgrade(secondRequest, for: manager))
        XCTAssertEqual(second.result.levelAfter, 3)
        XCTAssertEqual(try reread.upgradeCoach(secondRequest, for: manager).world, second.world)
        XCTAssertThrowsError(try reread.upgradeCoach(request(second.world, coachID: "hitting-SSS"), for: manager))
        let risky = request(second.world)
        let failed = try reread.upgradeCoach(risky, for: manager)
        XCTAssertFalse(failed.result.succeeded)
        XCTAssertEqual(failed.result.levelAfter, 3)
        XCTAssertEqual(failed.result.quote.chance, 85)
        XCTAssertEqual(failed.world.coachStaff?.presetState.upgradeSpent, 10_000_000)
        XCTAssertEqual(try reread.upgradeCoach(risky, for: manager).world, failed.world)
        let cold = ManagerWorldStore(profileURL: url)
        let frozen = try XCTUnwrap(cold.load(for: manager))
        XCTAssertEqual(frozen.coachStaff?.presetState.upgradeProgress(coach.id), .init(level: 3, protected: true))
        var tampered = frozen
        let bad = ManagerCoachUpgradeResult(quote: failed.result.quote, levelAfter: 4)
        tampered.coachStaff?.presetCommands?.removeLast()
        tampered.coachStaff?.presetCommands?.append(.init(id: risky.id, expectedRevision: risky.expectedRevision,
            expectedGameDate: risky.expectedGameDate, action: .upgrade(bad)))
        XCTAssertThrowsError(try tampered.validate(for: manager))
        let protected = try cold.upgradeCoach(request(frozen), for: manager)
        XCTAssertTrue(protected.result.quote.usesProtection)
        XCTAssertEqual(protected.result.quote.chance, 100)
        XCTAssertEqual(protected.result.levelAfter, 4)
        XCTAssertEqual(protected.world.coachStaff?.presetState.upgradeProgress(coach.id), .init(level: 4, protected: false))
        XCTAssertEqual(ManagerCoachUpgradeRules.spent(in: protected.world), 15_000_000)
        XCTAssertEqual(protected.world.finances, baseline.finances)
        let originalBudget = try ManagerCoachUpgradeRules.budget(in: baseline, revision: baseline.revision, spent: 0)
        let nextBudget = try ManagerCoachUpgradeRules.budget(in: protected.world, revision: protected.world.revision, spent: 15_000_000)
        XCTAssertEqual(originalBudget.available - nextBudget.available, 15_000_000)
        XCTAssertEqual(protected.world.play, baseline.play)
        XCTAssertEqual(protected.world.training, baseline.training)
        XCTAssertEqual(protected.world.players, baseline.players)
        XCTAssertEqual(protected.world.coachStaff?.recruitmentTickets(in: protected.world), baseline.coachStaff?.recruitmentTickets(in: baseline))
        let after = try date(protected.world)
        XCTAssertEqual(after.training?.days.first, baseline.training?.days.first)
        let pitcher = try XCTUnwrap(after.roster(after.controlledClubID).first(where: { $0.role == .pitcher }))
        XCTAssertEqual(after.training?.days.last?.players.first(where: { $0.playerID == pitcher.id })?.coachGrowthPercent, 16)
        XCTAssertEqual(try encoded(baseline), before)
        XCTAssertEqual(try ManagerWorldStore(profileURL: url).load(for: manager), after)
    }

    private func upgradeCareer() -> ManagerCareer {
        .init(id: UUID(uuidString: "A3560000-0000-4000-8000-000000000065")!, name: "한지훈", teamID: "pro-falcons",
              leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
    }

    private func falconsCareer() -> ManagerCareer {
        let original = career()
        return ManagerCareer(id: original.id, name: original.name, teamID: "pro-falcons", leagueID: original.leagueID,
                             startDate: original.startDate, gameDate: original.gameDate)
    }

    private func presetCommand(_ action: ManagerCoachPresetAction, in world: ManagerWorld, id: UUID = UUID()) -> ManagerCoachPresetCommand {
        .init(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate, action: action)
    }
    private func world(date: String = "2026-04-02") throws -> ManagerWorld {
        var world = try ManagerWorldGeneration.make(for: career())
        world.gameDate = date
        return world
    }
    private func save(_ plan: ManagerTrainingPlan, in world: ManagerWorld) throws -> ManagerWorld {
        try ManagerTrainingRules.plannedWorld(ManagerSaveTrainingPlanCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, plan: plan), in: world)
    }
    /// Builds a date receipt for training-domain replay; store integration tests exercise real date commands.
    private func close(_ dates: [String], in world: ManagerWorld) throws -> ManagerWorld {
        var next = world
        let target = try GameDate(XCTUnwrap(dates.last)).adding(days: 1).description
        let command = ManagerAdvanceDateCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, kind: dates.count == 1 ? .oneDay : .nextGameDate)
        var play = world.play ?? ManagerSeasonPlay(adoptedAt: world.gameDate)
        play.receipts.append(ManagerPlayReceipt(command: .date(command), resultRevision: world.revision + 1,
            resultingGameDate: target, resultEventCount: nil, closedDates: dates,
            closedFixtureIDs: world.fixtures.filter { dates.contains($0.date) }.map(\.id)))
        next.play = play; next.gameDate = target; next.revision += 1
        let revision = next.revision
        try ManagerTrainingRules.applyClosedDates(dates, to: &next, resultRevision: revision)
        return next
    }
    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private func result(_ id: UUID, in results: [ManagerTrainingPlayerResult]) throws -> ManagerTrainingPlayerResult {
        try XCTUnwrap(results.first { $0.playerID == id })
    }
    private func team(_ id: String, in world: ManagerWorld) throws -> ManagerMatchTeam {
        let roster = world.roster(id), lineup = ManagerLineupRules.suggest(roster: roster)
        return ManagerMatchTeam(teamID: id, players: roster, lineup: lineup, starterID: try XCTUnwrap(lineup.rotation.first))
    }
    /// A valid nine-inning tie with exactly 100 actual pitches per starter: 81 strikeout pitches plus 19 fouls.
    private func completedGame(in world: ManagerWorld) throws -> ManagerMatchGame {
        let fixture = try XCTUnwrap(world.controlledFixtures.first)
        var game = try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID, in: world),
            away: team(fixture.awayID, in: world), rules: ManagerMatchRules(maximumInnings: 9), seed: 53)
        while !game.complete {
            let batter = game.battingTeam.lineup.battingOrder[game.nextOrder]
            let first = game.events.filter { $0.pitcherID == game.defendingTeam.starterID }.isEmpty
            let pitches: [ManagerMatchPitch] = [.calledStrike, .calledStrike]
                + Array(repeating: .foul, count: first ? 19 : 0) + [.swingingStrike]
            var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter,
                pitcherID: game.defendingTeam.starterID, pitches: pitches, outcome: .strikeout,
                outsBefore: game.outs, outsAdded: 1, basesBefore: game.bases, basesAfter: [nil, nil, nil],
                scored: [], retired: [batter], rbi: 0, fielderID: nil, rngBefore: game.rngState,
                rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: .strikeout))
            if game.outs == 2 { event.thirdOut = .strikeout }
            try game.record(event)
        }
        try game.validate()
        XCTAssertEqual(game.pitchingStats(for: game.home.starterID).pitches, 100)
        XCTAssertEqual(game.pitchingStats(for: game.away.starterID).pitches, 100)
        return game
    }
    private func workloadWorld(stamina: Double = 74) throws -> ManagerWorld {
        var world = try world(date: "2026-04-01")
        for index in world.players.indices where world.players[index].role == .pitcher {
            world.players[index].abilities.stamina = stamina
        }
        let game = try completedGame(in: world)
        world.play = ManagerSeasonPlay(adoptedAt: world.gameDate)
        world.play?.matches = [ManagerPlayedMatch(game: game, startCommand: nil, confirmation: nil,
            startedRevision: 1, completedRevision: 2,
            rotationBefore: [game.home.teamID: game.home.starterID, game.away.teamID: game.away.starterID],
            rotationAfter: try ManagerPlayedMatch(game: game, startCommand: nil, confirmation: nil,
                startedRevision: 1, completedRevision: 2, rotationBefore: [:], rotationAfter: [:]).followingStarters())]
        return world
    }

    func testPlanRejectsDuplicateForeignAndWrongRoleOverrides() throws {
        let world = try world(), roster = world.roster(world.controlledClubID)
        let batter = try XCTUnwrap(roster.first { $0.role == .batter }), pitcher = try XCTUnwrap(roster.first { $0.role == .pitcher })
        try ManagerTrainingPlan(focus: .balanced, overrides: [.init(playerID: batter.id, ability: .contact),
            .init(playerID: pitcher.id, ability: nil)]).validate(roster: roster)
        for plan in [ManagerTrainingPlan(overrides: [.init(playerID: UUID(), ability: nil)]),
                     ManagerTrainingPlan(overrides: [.init(playerID: batter.id, ability: .velocity)]),
                     ManagerTrainingPlan(overrides: [.init(playerID: pitcher.id, ability: .power)]),
                     ManagerTrainingPlan(overrides: [.init(playerID: batter.id, ability: .contact), .init(playerID: batter.id, ability: nil)])] {
            XCTAssertThrowsError(try plan.validate(roster: roster))
        }
    }

    func testFocusedOneHundredDaysAccumulatesThreeWithoutRoundingTheSavedAbility() throws {
        let world = try world(), own = try XCTUnwrap(world.roster(world.controlledClubID).first { $0.role == .batter })
        var players = world.players
        let index = try XCTUnwrap(players.firstIndex { $0.id == own.id })
        players[index].abilities.contact = 84
        let plan = ManagerTrainingPlan(overrides: [.init(playerID: own.id, ability: .contact)])
        for day in 0..<100 {
            players = try ManagerTrainingRules.day(date: GameDate("2026-04-02").adding(days: day).description,
                players: players, world: world, plan: plan).players
        }
        XCTAssertEqual(players[index].abilities.contact, 87, accuracy: 0.000000001)
        XCTAssertEqual(players[index].fatigue, 0)
        XCTAssertEqual(players[index].abilities.power, own.abilities.power)
    }

    func testBalancedGrowthDividesOneBudgetAcrossSixOrFourRatherThanMultiplyingIt() throws {
        let world = try world(), before = world.roster(world.controlledClubID)
        let computed = try ManagerTrainingRules.day(date: world.gameDate, players: world.players,
                                                    world: world, plan: ManagerTrainingPlan(focus: .balanced))
        for player in before {
            let row = try result(player.id, in: computed.results)
            XCTAssertEqual(row.changes.count, player.role == .batter ? 6 : 4)
            XCTAssertEqual(row.changes.reduce(0) { $0 + $1.after - $1.before }, 0.03, accuracy: 0.000000001)
            XCTAssertEqual(row.trainingCost, 4); XCTAssertEqual(row.recovery, 4); XCTAssertEqual(row.afterFatigue, 0)
        }
    }

    func testCapsGrowthAtOneHundredWithoutRedistributingClippedGrowth() throws {
        var world = try world()
        let index = try XCTUnwrap(world.players.firstIndex { $0.teamID == world.controlledClubID && $0.role == .batter })
        world.players[index].abilities.contact = 99.999
        world.players[index].abilities.power = 100
        let plan = ManagerTrainingPlan(focus: .skills)
        let row = try result(world.players[index].id, in: ManagerTrainingRules.day(date: world.gameDate,
            players: world.players, world: world, plan: plan).results)
        XCTAssertEqual(row.changes.first { $0.ability == .contact }?.after, 100)
        XCTAssertNil(row.changes.first { $0.ability == .power })
        let discipline = try XCTUnwrap(row.changes.first { $0.ability == .discipline })
        XCTAssertEqual(discipline.after - discipline.before, 0.01, accuracy: 0.000000001)
    }

    func testActualOneHundredPitchSnapshotProducesThirtyOneThenNineAndPreservesTheGame() throws {
        let world = try workloadWorld(), match = try XCTUnwrap(world.play?.matches.first)
        let starter = match.game.home.teamID == world.controlledClubID ? match.game.home.starterID : match.game.away.starterID
        let original = try encoded(match.game)
        let first = try ManagerTrainingRules.day(date: world.gameDate, players: world.players, world: world, plan: ManagerTrainingPlan())
        let firstRow = try result(starter, in: first.results)
        XCTAssertEqual(firstRow.gameCost, 35); XCTAssertEqual(firstRow.trainingCost, 0)
        XCTAssertEqual(firstRow.recovery, 4); XCTAssertEqual(firstRow.afterFatigue, 31)
        let next = try ManagerTrainingRules.day(date: "2026-04-02", players: first.players, world: world, plan: ManagerTrainingPlan())
        let nextRow = try result(starter, in: next.results)
        XCTAssertEqual(nextRow.gameCost, 0); XCTAssertEqual(nextRow.recovery, 22); XCTAssertEqual(nextRow.afterFatigue, 9)
        XCTAssertEqual(try encoded(match.game), original)
        let evidence = XCTAttachment(string: "starter=\(starter)\npitches=100\nstamina=74\ncost=\(firstRow.gameCost)\nfatigueAfterGameDay=\(firstRow.afterFatigue)\nfatigueAfterRestDay=\(nextRow.afterFatigue)\nfixture=\(match.game.fixture.id)\nevents=\(match.game.events.count)\nrng=\(match.game.rngState)")
        evidence.name = "training-actual-pitch-workload"; evidence.lifetime = .keepAlways; add(evidence)
    }

    func testPitchCostRoundsOnceAfterTotalActualPitchCountAtHalfBoundary() throws {
        let world = try workloadWorld(stamina: 52.5), match = try XCTUnwrap(world.play?.matches.first)
        let starter = match.game.home.starterID
        let row = try result(starter, in: ManagerTrainingRules.day(date: world.gameDate, players: world.players,
                                                                  world: world, plan: ManagerTrainingPlan()).results)
        XCTAssertEqual(match.game.pitchingStats(for: starter).pitches, 100)
        XCTAssertEqual(row.gameCost, 40); XCTAssertEqual(row.afterFatigue, 36)
    }

    func testActualPlateAppearancesChargeBattersWhileUnusedBenchAndBullpenRest() throws {
        var world = try workloadWorld(), match = try XCTUnwrap(world.play?.matches.first)
        for index in world.players.indices { world.players[index].fatigue = 30 }
        let team = match.game.home.teamID == world.controlledClubID ? match.game.home : match.game.away
        let batterID = team.lineup.battingOrder[0]
        let bench = try XCTUnwrap(team.players.first { $0.role == .batter && !team.lineup.battingOrder.contains($0.id) })
        let bullpen = try XCTUnwrap(team.players.first { $0.role == .pitcher && !team.lineup.rotation.contains($0.id) })
        let computed = try ManagerTrainingRules.day(date: world.gameDate, players: world.players, world: world, plan: ManagerTrainingPlan())
        let batter = try result(batterID, in: computed.results)
        XCTAssertEqual(batter.gameCost, match.game.battingStats(for: batterID).plateAppearances)
        XCTAssertEqual(batter.recovery, 4); XCTAssertEqual(batter.afterFatigue, 29)
        for id in [bench.id, bullpen.id] {
            let row = try result(id, in: computed.results)
            XCTAssertEqual(row.gameCost, 0); XCTAssertEqual(row.recovery, 22); XCTAssertEqual(row.afterFatigue, 8)
        }
    }

    func testGrowthUsesStartFatigueAndActualWorkloadOnceWithoutChangingBaseDownward() throws {
        var world = try world()
        let index = try XCTUnwrap(world.players.firstIndex { $0.teamID == world.controlledClubID && $0.role == .batter })
        world.players[index].fatigue = 60
        let player = world.players[index], plan = ManagerTrainingPlan(overrides: [.init(playerID: player.id, ability: .contact)])
        let computed = try ManagerTrainingRules.day(date: world.gameDate, players: world.players, world: world, plan: plan)
        let row = try result(player.id, in: computed.results), change = try XCTUnwrap(row.changes.first)
        XCTAssertEqual(ManagerTrainingRules.fatigueFactor(60), 0.9, accuracy: 0.000000001)
        XCTAssertEqual(change.after - change.before, 0.027, accuracy: 0.000000001)
        XCTAssertEqual(row.afterFatigue, 60)
        XCTAssertEqual(world.players[index], player)
    }

    func testOtherClubsUseSameWorkloadAndRecoveryButDoNotInventTrainingAI() throws {
        var world = try world()
        for index in world.players.indices { world.players[index].fatigue = 30 }
        let own = world.controlledClubID
        let result = try ManagerTrainingRules.day(date: world.gameDate, players: world.players, world: world,
                                                   plan: ManagerTrainingPlan(focus: .balanced))
        for row in result.results {
            let player = try XCTUnwrap(world.players.first { $0.id == row.playerID })
            if player.teamID == own {
                XCTAssertFalse(row.changes.isEmpty); XCTAssertEqual(row.afterFatigue, 30)
            } else {
                XCTAssertTrue(row.changes.isEmpty); XCTAssertEqual(row.trainingCost, 0)
                XCTAssertEqual(row.recovery, 22); XCTAssertEqual(row.afterFatigue, 8)
            }
        }
        XCTAssertEqual(result.players.count, 260); XCTAssertEqual(Set(result.results.map(\.id)).count, 260)
    }

    func testExplicitAdoptionPreservesOldPlayersAndPastGameDataWithoutBackfilling() throws {
        let original = try world(date: "2026-04-13")
        let adopted = try save(ManagerTrainingPlan(focus: .balanced), in: original)
        XCTAssertNil(original.training); XCTAssertEqual(original.version, 1)
        XCTAssertEqual(adopted.version, 2); XCTAssertEqual(adopted.training?.adoptedAt, "2026-04-13")
        XCTAssertEqual(adopted.training?.adoptedRevision, original.revision + 1)
        XCTAssertEqual(adopted.players, original.players); XCTAssertEqual(adopted.play, original.play)
        XCTAssertEqual(adopted.preparation, original.preparation); XCTAssertEqual(adopted.fixtures, original.fixtures)
        XCTAssertEqual(adopted.seed, original.seed); XCTAssertEqual(adopted.gameDate, original.gameDate)
        XCTAssertEqual(adopted.training?.days.count, 0)
        try adopted.training?.validate(in: adopted)
    }

    func testFiveDayJumpMatchesIndividualDatesAndLeavesArrivalDateUnprocessed() throws {
        let original = try save(ManagerTrainingPlan(focus: .balanced), in: world())
        let dates = (0..<5).map { try! GameDate("2026-04-02").adding(days: $0).description }
        let bulk = try close(dates, in: original)
        var individual = original
        for date in dates { individual = try close([date], in: individual) }
        XCTAssertEqual(bulk.gameDate, "2026-04-07"); XCTAssertEqual(bulk.players, individual.players)
        XCTAssertEqual(bulk.training?.days.map(\.date), dates)
        XCTAssertEqual(bulk.training?.days.map(\.players), individual.training?.days.map(\.players))
        XCTAssertFalse(bulk.training?.days.contains { $0.date == bulk.gameDate } == true)
        try bulk.validate(for: career()); try individual.validate(for: career())
    }

    func testPlanChangeAffectsOnlyFutureUnclosedDatesAndPreviewDoesNotWriteOrGrow() throws {
        let original = try save(ManagerTrainingPlan(focus: .balanced), in: world())
        let first = try close(["2026-04-02"], in: original), firstDay = try XCTUnwrap(first.training?.days.first)
        let changed = try save(ManagerTrainingPlan(), in: first)
        let bytes = try encoded(changed)
        let preview = try ManagerTrainingRules.preview(in: changed)
        XCTAssertEqual(preview.count, 260); XCTAssertTrue(preview.allSatisfy { $0.changes.isEmpty })
        XCTAssertEqual(try encoded(changed), bytes)
        let next = try close(["2026-04-03"], in: changed)
        XCTAssertEqual(next.training?.days.first, firstDay)
        XCTAssertTrue(next.training?.days.last?.players.allSatisfy { $0.changes.isEmpty } == true)
        try next.validate(for: career())
    }

    func testLedgerRejectsMissingDuplicateDayWrongPlanAndTamperedCurrentPlayer() throws {
        let valid = try close(["2026-04-02"], in: save(ManagerTrainingPlan(focus: .balanced), in: world()))
        try valid.validate(for: career())
        var missing = valid; missing.training?.days.removeAll()
        XCTAssertThrowsError(try missing.training?.validate(in: missing))
        var duplicate = valid; duplicate.training?.days.append(try XCTUnwrap(valid.training?.days.first))
        XCTAssertThrowsError(try duplicate.training?.validate(in: duplicate))
        var current = valid; current.players[0].abilities.contact += 1
        XCTAssertThrowsError(try current.training?.validate(in: current))
        var changed = valid; changed.training?.plan.focus = .rest
        XCTAssertThrowsError(try changed.training?.validate(in: changed))
        var wrongVersion = valid; wrongVersion.training?.version = 99
        XCTAssertThrowsError(try wrongVersion.training?.validate(in: wrongVersion))
        let day = try XCTUnwrap(valid.training?.days.first)
        var wrongCommand = valid
        wrongCommand.training?.days[0] = ManagerTrainingDay(date: day.date, resultRevision: day.resultRevision,
            planCommandID: UUID(), players: day.players)
        XCTAssertThrowsError(try wrongCommand.training?.validate(in: wrongCommand))
    }

    func testLedgerRejectsTamperedFatigueGrowthAndForeignParticipant() throws {
        let valid = try close(["2026-04-02"], in: save(ManagerTrainingPlan(focus: .balanced), in: world()))
        let day = try XCTUnwrap(valid.training?.days.first)
        let index = try XCTUnwrap(day.players.firstIndex { !$0.changes.isEmpty })
        let row = day.players[index]
        for replacement in [
            ManagerTrainingPlayerResult(playerID: row.playerID, beforeFatigue: 90, gameCost: row.gameCost,
                trainingCost: row.trainingCost, recovery: row.recovery, afterFatigue: row.afterFatigue, changes: row.changes),
            ManagerTrainingPlayerResult(playerID: UUID(), beforeFatigue: row.beforeFatigue, gameCost: row.gameCost,
                trainingCost: row.trainingCost, recovery: row.recovery, afterFatigue: row.afterFatigue, changes: row.changes),
            ManagerTrainingPlayerResult(playerID: row.playerID, beforeFatigue: row.beforeFatigue, gameCost: row.gameCost,
                trainingCost: row.trainingCost, recovery: row.recovery, afterFatigue: row.afterFatigue, changes: [])] {
            var rows = day.players; rows[index] = replacement
            var corrupt = valid
            corrupt.training?.days[0] = ManagerTrainingDay(date: day.date, resultRevision: day.resultRevision,
                planCommandID: day.planCommandID, players: rows)
            XCTAssertThrowsError(try corrupt.training?.validate(in: corrupt))
        }
    }

    func testUnknownOrNonFiniteStateAndInvalidDateRangesAreRejected() throws {
        var original = try world()
        original.players[0].fatigue = 101
        XCTAssertThrowsError(try ManagerTrainingRules.day(date: original.gameDate, players: original.players,
            world: original, plan: ManagerTrainingPlan()))
        original = try world(); original.players[0].abilities.contact = .nan
        XCTAssertThrowsError(try ManagerTrainingRules.day(date: original.gameDate, players: original.players,
            world: original, plan: ManagerTrainingPlan()))
        let valid = try save(ManagerTrainingPlan(), in: world())
        var wrongTarget = valid; wrongTarget.gameDate = "2026-04-04"; wrongTarget.revision += 1
        let wrongRevision = wrongTarget.revision
        XCTAssertThrowsError(try ManagerTrainingRules.applyClosedDates(["2026-04-02"], to: &wrongTarget, resultRevision: wrongRevision))
        var backwards = valid; backwards.gameDate = "2026-04-01"; backwards.revision += 1
        let backwardsRevision = backwards.revision
        XCTAssertThrowsError(try ManagerTrainingRules.applyClosedDates(["2026-04-02"], to: &backwards, resultRevision: backwardsRevision))
    }
}
