import XCTest
import Dispatch
import CryptoKit
import SwiftData
@testable import BM

extension CareerCalendarTests {
    func testCompletionStepKeepsDateSeparateFromTrainingAndSavedGames() {
        func next(_ saved: CalendarSavedMatch, available: Bool = true, pending: Bool = false,
                  gameDay: Bool = true, actionUsed: Bool = true) -> CareerCompletionStep {
            CareerCompletionStep.resolve(scheduleAvailable: available, trainingPending: pending,
                                         hasFixture: gameDay, actionUsed: actionUsed, saved: saved)
        }
        XCTAssertEqual(next(.none, available: false), .checkSchedule)
        XCTAssertEqual(next(.none, pending: true), .resumeTraining)
        XCTAssertEqual(next(.none, gameDay: false), .nextDate)
        XCTAssertEqual(next(.none, actionUsed: false), .checkToday)
        XCTAssertEqual(next(.none), .prepareMatch)
        XCTAssertEqual(next(.playing(true), actionUsed: false), .resumeMatch)
        XCTAssertEqual(next(.playing(false)), .resumeMatch)
        XCTAssertEqual(next(.invalid), .checkMatch)
        XCTAssertEqual(next(.completed(false)), .nextDate)
        XCTAssertEqual(next(.completed(true)), .nextDate)
    }
}

extension CareerCalendarTests {
    func testV180CareerJournalProjectsCompletedRecordsAndExactPastKeysWithoutChanges() throws {
        let (container, player, calendar) = try fixture(date: "2026-04-01", role: .batter)
        let context = container.mainContext, schools = try SchoolCatalog.load()
        try CalendarProgression.rest(player: player, state: calendar, revision: calendar.revision, in: context)
        let match = try CareerMatchStore.start(player: player, state: calendar, in: context)
        let inProgress = try CareerJournal.load(player: player, calendar: calendar, schools: schools, in: context)
        XCTAssertFalse(inProgress.flatMap(\.entries).contains { $0.kind == .match })
        try CareerMatchStore.advance(player: player, state: calendar, record: match, revision: match.revision, input: .automatic, in: context)
        try CalendarProgression.advanceDay(player: player, state: calendar, revision: calendar.revision, in: context)
        let training = try CareerTrainingStore.start(player: player, state: calendar, kind: .contact, in: context)
        XCTAssertFalse(try CareerJournal.load(player: player, calendar: calendar, schools: schools, in: context)
            .flatMap(\.entries).contains { $0.kind == .training })
        for index in 0..<5 {
            let target = try training.snapshot().targets[index]
            try CareerTrainingStore.attempt(player: player, state: calendar, record: training, revision: training.revision,
                                            input: TrainingInput(x: target.x, y: target.y, timing: MatchDelivery.contactPhase), in: context)
        }
        try CalendarProgression.advanceDay(player: player, state: calendar, revision: calendar.revision, in: context)
        let date = player.gameDate, revision = calendar.revision, fatigue = player.fatigue, contact = player.contact
        let matchPayload = match.payload, trainingPayload = training.payload
        let days = try CareerJournal.load(player: player, calendar: calendar, schools: schools, in: context)
        let rows = days.flatMap(\.entries)
        XCTAssertEqual(days.map(\.id), ["2026-04-02", "2026-04-01"])
        guard case .match(let matchKey) = try XCTUnwrap(rows.first { $0.kind == .match }).destination,
              case .training(let trainingKey) = try XCTUnwrap(rows.first { $0.kind == .training }).destination else {
            return XCTFail("Completed activity must link to its saved record")
        }
        XCTAssertEqual(matchKey, match.key)
        XCTAssertEqual(trainingKey, training.key)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(try CareerJournal.load(player: player, calendar: calendar, schools: schools, in: context).flatMap(\.entries).map(\.id),
                       rows.map(\.id))
        XCTAssertEqual(player.gameDate, date)
        XCTAssertEqual(player.fatigue, fatigue)
        XCTAssertEqual(player.contact, contact)
        XCTAssertEqual(calendar.revision, revision)
        XCTAssertEqual(match.payload, matchPayload)
        XCTAssertEqual(training.payload, trainingPayload)
        XCTAssertFalse(context.hasChanges)
    }

    func testV180CareerJournalCombinesHistoricalObservationAndEvaluationWithoutAcknowledgingEither() async throws {
        let (container, player, calendar) = try evaluationFixture(date: "2032-07-13")
        let context = container.mainContext, schools = try SchoolCatalog.load()
        let goal = try CalendarProgression.nextObservationGoal(player: player, state: calendar)
        let result = try await CalendarProgression.advanceOffDays(player: player, state: calendar, goal: goal, in: context)
        XCTAssertEqual(result.stop, .evaluation)
        let evaluation = try XCTUnwrap(ContractEvaluationStore.unread(player: player, calendar: calendar, in: context))
        let observation = try XCTUnwrap(ScoutingObservationStore.reports(player: player, calendar: calendar, in: context).first)
        let evaluationPayload = evaluation.payload, observationPayload = observation.payload
        let days = try CareerJournal.load(player: player, calendar: calendar, schools: schools, in: context)
        let group = try XCTUnwrap(days.first)
        XCTAssertEqual(group.id, "2032-07-14")
        XCTAssertEqual(group.entries.map(\.id), ["contract/evaluation/" + evaluation.key, "scouting/" + observation.key])
        let scouting = try XCTUnwrap(group.entries.first { $0.id == "scouting/" + observation.key })
        guard case .scouting(let past) = scouting.destination else { return XCTFail("The selected saved observation must be opened") }
        let savedObservation = try observation.snapshot()
        XCTAssertEqual(scouting.date.description, savedObservation.observedDate)
        XCTAssertEqual(past.samples.first { $0.label == "표본 기간" }?.value,
                       "\(savedObservation.sampleStart) ~ 2032-07-14")
        let review = try XCTUnwrap(group.entries.first { $0.kind == .contract })
        guard case .contract(let details) = review.destination else { return XCTFail("Contract evaluation must open its structured archive") }
        XCTAssertEqual(details.status, "제의 없음")
        XCTAssertNil(details.reviewedClub)
        XCTAssertTrue(details.terms.isEmpty)
        XCTAssertEqual(details.dates, [.init(label: "평가일", date: "2032-07-14")])
        XCTAssertTrue(details.evidence.contains { $0.label == "평가 시점 표본" })
        XCTAssertTrue(details.evidence.contains { $0.label == "평가 근거" })
        XCTAssertEqual(try ContractEvaluationStore.unread(player: player, calendar: calendar, in: context)?.key, evaluation.key)
        XCTAssertEqual(evaluation.payload, evaluationPayload)
        XCTAssertEqual(observation.payload, observationPayload)
        XCTAssertFalse(context.hasChanges)
    }

    func testV182CareerJournalScoutingRetainsEachArchivedDateAndInterestStatus() throws {
        let (container, player, calendar) = try fixture(date: "2026-04-01", role: .batter)
        let context = container.mainContext, schools = try SchoolCatalog.load()
        let old = try XCTUnwrap(ScoutingObservationStore.reports(player: player, calendar: calendar, in: context).first)
        var legacy = try old.snapshot()
        legacy.version = 1
        legacy.contractFit = nil
        legacy.interests = nil
        legacy.signingBonusForecasts = nil
        legacy.evaluationPending = ScoutingObservation.pendingReasons(age: legacy.age, role: legacy.role, groups: legacy.groups)
        old.payload = try JSONEncoder().encode(legacy)

        player.contact = 75; player.power = 75; player.discipline = 75; player.defense = 75
        let abilities = try XCTUnwrap(PlayerAbilityStore.profile(playerID: player.id, in: context))
        try abilities.grow(.mental, to: 75)
        let fixtures = Array(try calendar.fixtures(for: player, year: 2026).prefix(12))
        for fixture in fixtures {
            player.gameDate = fixture.date.description
            var match = ScoutingReferenceSimulation.fixture(role: .batter, position: player.positionRaw,
                values: PlayerArchetype.initial(for: .batter).values, seed: UInt64(200 + fixture.number),
                home: fixture.homeID == player.schoolID)
            try match.advance(.automatic)
            let row = try CareerMatchRecord(player: player, fixture: fixture, match: match)
            row.completed = true; row.rulesVersion = "native-match-v2"
            context.insert(row)
        }
        player.gameDate = try XCTUnwrap(fixtures.last).date.adding(days: 28).description
        try context.save()
        try ScoutingObservationStore.ensureCurrent(player: player, calendar: calendar, in: context)
        let positive = try XCTUnwrap(ScoutingObservationStore.reports(player: player, calendar: calendar, in: context).first)
        let saved = try positive.snapshot()
        let savedClub = try XCTUnwrap(saved.interests?.entries.first)
        XCTAssertEqual(saved.totals.games, 12)

        player.gameDate = try GameDate(saved.observedDate).adding(days: 366).description
        try context.save()
        try ScoutingObservationStore.ensureCurrent(player: player, calendar: calendar, in: context)
        let reports = try ScoutingObservationStore.reports(player: player, calendar: calendar, in: context)
        let latest = try XCTUnwrap(reports.first)
        let payloads = reports.map(\.payload)
        let rows = try CareerJournal.load(player: player, calendar: calendar, schools: schools, in: context).flatMap(\.entries)
        let pastEntry = try XCTUnwrap(rows.first { $0.id == "scouting/" + positive.key })
        let currentEntry = try XCTUnwrap(rows.first { $0.id == "scouting/" + latest.key })
        let legacyEntry = try XCTUnwrap(rows.first { $0.id == "scouting/" + old.key })
        guard case .scouting(let past) = pastEntry.destination,
              case .scouting(let current) = currentEntry.destination,
              case .scouting(let archivedLegacy) = legacyEntry.destination else { return XCTFail("Expected three saved scout details") }
        XCTAssertEqual(pastEntry.date.description, saved.observedDate)
        let club = try XCTUnwrap(past.clubs.first)
        XCTAssertEqual(club.teamID, "dev-" + savedClub.id)
        XCTAssertEqual(club.name, savedClub.name)
        XCTAssertEqual(club.stage, savedClub.level)
        XCTAssertEqual(club.role, savedClub.roleLabel)
        XCTAssertEqual(past.samples.first { $0.label == "공식 경기" }?.value, "12경기")
        XCTAssertEqual(past.samples.first { $0.label == "타석" }?.value, "\(saved.totals.line.plateAppearances)타석")
        XCTAssertEqual(past.evidence.first { $0.label == savedClub.name }?.value, savedClub.reasons.joined(separator: "\n"))
        XCTAssertEqual(current.status, "구단 관심 없음")
        XCTAssertTrue(current.clubs.isEmpty)
        XCTAssertEqual(current.samples.first { $0.label == "공식 경기" }?.value, "0경기")
        XCTAssertEqual(archivedLegacy.status, "구단 관심 미기록")
        XCTAssertTrue(archivedLegacy.clubs.isEmpty)
        XCTAssertEqual(try ScoutingObservationStore.reports(player: player, calendar: calendar, in: context).map(\.payload), payloads)
        XCTAssertFalse(context.hasChanges)
    }

    func testV180CareerJournalShowsFutureContractOnlyAsPendingAndDoesNotPayBonus() throws {
        let (container, player, calendar) = try collegeProFixture(.pitcher)
        let context = container.mainContext, schools = try SchoolCatalog.load()
        let offer = try collegeProOffer(player, calendar, context)
        let transition = try XCTUnwrap(offer.collegeEntry)
        let future = transition.effectiveDate
        let beforeRegistration = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        let source = try XCTUnwrap(beforeRegistration.memberships.first { $0.offerID == transition.membershipOfferID })
        let acceptedOn = player.gameDate
        try ContractRegistrationStore.decide(player: player, calendar: calendar, offerID: offer.id,
                                             accept: true, date: acceptedOn, revision: calendar.revision, in: context)
        let decisionID = "contract/decision/" + offer.id
        let effectiveID = "contract/effective/" + offer.id
        let before = try CareerJournal.load(player: player, calendar: calendar, schools: schools, in: context)
        let decision = try XCTUnwrap(before.first { $0.id == acceptedOn }?.entries.first { $0.id == decisionID })
        XCTAssertEqual(decision.summary, "발효 예정 " + future)
        guard case .contract(let accepted) = decision.destination else { return XCTFail("Contract decision must open its structured archive") }
        let terms = try XCTUnwrap(accepted.terms.first)
        let member = try XCTUnwrap(ContractRegistrationStore.journal(player: player, calendar: calendar, in: context).memberships.first { $0.offerID == offer.id })
        XCTAssertEqual(accepted.title, "계약 수락")
        XCTAssertEqual(accepted.documentStatus, "수락 완료 · 발효 예정")
        XCTAssertEqual(accepted.terms.count, 1)
        XCTAssertEqual(terms.id, offer.id)
        XCTAssertEqual(terms.club.id, member.teamID)
        XCTAssertEqual(terms.club.name, offer.name)
        XCTAssertEqual(terms.origin, source.name)
        XCTAssertEqual(terms.role, DomesticContractOffer.roleName(offer.roleID))
        XCTAssertEqual(terms.period, "\(offer.years)년 · \(member.since) ~ \(member.economicEnd)")
        XCTAssertEqual(terms.economicIndex, offer.economicIndex)
        XCTAssertEqual(terms.signingBonusWon, offer.signingBonusWon)
        XCTAssertEqual(accepted.dates, [.init(label: "결정일", date: acceptedOn), .init(label: "발효 예정", date: future)])
        XCTAssertTrue(terms.dates.contains(.init(label: "제의일", date: offer.issuedDate)))
        XCTAssertTrue(terms.dates.contains(.init(label: "경제기간 종료일", date: member.economicEnd)))
        XCTAssertFalse(terms.dates.contains { $0.label == "제의상 발효일" })
        XCTAssertFalse(before.flatMap(\.entries).contains { $0.id == effectiveID })
        XCTAssertEqual(try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context).balanceWon, 0)
        XCTAssertFalse(context.hasChanges)

        player.gameDate = try GameDate(future).adding(days: -1).description
        try context.save()
        try CalendarProgression.advanceDay(player: player, state: calendar, revision: calendar.revision,
                                          automaticRest: true, confirmAnniversary: true, in: context)
        let expectedBalance = try XCTUnwrap(offer.signingBonusWon)
        let after = try CareerJournal.load(player: player, calendar: calendar, schools: schools, in: context)
        XCTAssertEqual(after.first { $0.id == future }?.entries.filter { $0.id == effectiveID }.count, 1)
        XCTAssertEqual(after.first { $0.id == acceptedOn }?.entries.first { $0.id == decisionID }?.summary, "발효일 " + future)
        let registered = try XCTUnwrap(after.first { $0.id == future }?.entries.first { $0.id == effectiveID })
        guard case .contract(let effective) = registered.destination else { return XCTFail("Registration event must open its structured archive") }
        XCTAssertEqual(effective.title, "계약 발효")
        XCTAssertEqual(effective.documentStatus, "발효 완료")
        XCTAssertEqual(effective.terms.first?.id, offer.id)
        XCTAssertEqual(effective.terms.first?.origin, source.name)
        XCTAssertEqual(effective.dates, [.init(label: "결정일", date: acceptedOn), .init(label: "발효일", date: future)])
        XCTAssertEqual(try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context).balanceWon, expectedBalance)
        XCTAssertFalse(context.hasChanges)
    }

    func testV162NewCareerUsesCurrentLeagueRulesAndRejectsMalformedRestoreMetadata() throws {
        for role in PlayerRole.allCases {
            let store = try CareerStore.makeContainer(inMemory: true), context = store.mainContext
            var draft = PlayerDraft(); draft.name = "신편성"; draft.schoolID = "hs-ref-001"; draft.role = role
            let player = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: context)
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertEqual(try state.domesticExpansionYear, 2026)
            XCTAssertEqual(try state.overseasExpansionYear, 2026)
            XCTAssertTrue(try state.isExpandedCompetition(level: "domestic-first-team", year: 2030))
            XCTAssertTrue(try state.isExpandedCompetition(level: "npb-first-team", year: 2030))
            XCTAssertTrue(try state.isExpandedCompetition(level: "mlb-first-team", year: 2030))
            XCTAssertFalse(try state.isExpandedCompetition(level: "college", year: 2030))
            let original = state.rulesVersion
            XCTAssertEqual(try SaveArchiveStore.validate(store).count, 1)
            for invalid in ["career-core-v1+domestic-v162:2026", original+"+domestic-v162:2027",
                            "career-core-v1+overseas-v147:2026+domestic-v162:02026",
                            "career-core-v1+overseas-v147:2026+domestic-v162:9999"] {
                state.rulesVersion = invalid; try context.save()
                XCTAssertThrowsError(try SaveArchiveStore.validate(store))
                XCTAssertEqual(player.name, "신편성")
            }
            state.rulesVersion = original; try context.save()
            XCTAssertEqual(try SaveArchiveStore.validate(store).count, 1)
        }
    }

    func testV162LegacyCutoffRollsBackAndKeepsEarlierOverseasYear() throws {
        let (store, player, state) = try fixture(date: "2026-04-02"), context = store.mainContext
        state.rulesVersion = "career-core-v1+overseas-v147:2024"; try context.save()
        let current = try state.fixtures(for: player, year: 2026)
        try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
        let rules = state.rulesVersion, revision = state.revision
        let leagueRows = try context.fetch(FetchDescriptor<CareerLeagueGameRecord>()).map(\.payload)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: revision,
            in: context, save: { _ in throw CalendarError.staleState }))
        XCTAssertEqual(state.rulesVersion, rules); XCTAssertEqual(state.revision, revision)
        XCTAssertEqual(player.gameDate, "2026-04-02")
        XCTAssertEqual(try context.fetch(FetchDescriptor<CareerLeagueGameRecord>()).map(\.payload), leagueRows)
        XCTAssertNil(try state.domesticExpansionYear)
        try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context)
        XCTAssertEqual(try state.overseasExpansionYear, 2024)
        XCTAssertEqual(try state.domesticExpansionYear, 2027)
        XCTAssertEqual(try state.fixtures(for: player, year: 2026), current)
        let fixed = state.rulesVersion
        try state.adoptProfessionalExpansion(after: GameDate("2030-03-31"))
        XCTAssertEqual(state.rulesVersion, fixed)
        let (otherStore, other, beforeApril) = try fixture(date: "2028-03-31")
        try withExtendedLifetime(otherStore) {
            try beforeApril.adoptProfessionalExpansion(after: GameDate(other.gameDate))
            XCTAssertEqual(try beforeApril.domesticExpansionYear, 2028)
            XCTAssertEqual(try beforeApril.overseasExpansionYear, 2028)
        }
    }

    func testV162LegacyDomesticSeasonAndBackupPreserveFrozenBytesAcrossExpansion() throws {
        for role in PlayerRole.allCases {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("v162-"+UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appendingPathComponent("career.store")
            let id: UUID, year: Int, fixtures: [SeasonFixture], matchBytes: [String:Data], reportBytes: [String:Data]
            do {
                let (store, player, state) = try renewalFixture(role, legacyURL: url, legacyVersion: 15)
                let context = store.mainContext
                id = player.id; year = try GameDate(player.gameDate).year
                let old = try state.competition(for: player, year: year)
                XCTAssertEqual(old.teamIDs.count, 6); XCTAssertEqual(old.fixtures.count, 90)
                fixtures = old.fixtures
                matchBytes = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<CareerMatchRecord>()).map { ($0.key,$0.payload) })
                reportBytes = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<CareerScoutingReport>()).map { ($0.key,$0.payload) })
                try state.adoptProfessionalExpansion(after: GameDate(player.gameDate)); try context.save()
                XCTAssertEqual(try state.competition(for: player, year: year).fixtures, fixtures)
                let next = try state.competition(for: player, year: year+1)
                XCTAssertEqual(next.teamIDs.count, 10); XCTAssertEqual(next.fixtures.count, 150)
                let archive = try SaveArchiveStore.export(container: store)
                let base = folder.appendingPathComponent("restore-target.store")
                let prepared = try SaveArchiveStore.prepare(archive, base: base)
                let restoredStore = try XCTUnwrap(prepared.container)
                let restored = try XCTUnwrap(restoredStore.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first)
                XCTAssertEqual(try restored.domesticExpansionYear, year+1)
                XCTAssertFalse(FileManager.default.fileExists(atPath: SaveArchiveStore.pointer(base).path))
                XCTAssertEqual(try context.fetch(FetchDescriptor<CareerMatchRecord>()).count, matchBytes.count)
            }
            let reopened = try CareerStore.makeContainer(url: url), context = reopened.mainContext
            let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == id })
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == id })
            XCTAssertEqual(try state.competition(for: player, year: year).fixtures, fixtures)
            XCTAssertEqual(try state.competition(for: player, year: year+1).teamIDs.count, 10)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<CareerMatchRecord>()).map { ($0.key,$0.payload) }), matchBytes)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<CareerScoutingReport>()).map { ($0.key,$0.payload) }), reportBytes)
            XCTAssertFalse(context.hasChanges)
        }
    }

    func testV162ExpandedOverseasPitcherUsesActualTurnAndRejectsSavedTurnTampering() throws {
        for route in [OverseasRoute.npbFirstTeam, .mlbFirstTeam] {
            let (store, player, state) = try proCareerFixture(.pitcher, seasons: route == .mlbFirstTeam ? 7:1, rating: 99), context = store.mainContext
            try state.adoptProfessionalExpansion(after: GameDate(player.gameDate)); try context.save()
            let offer = try XCTUnwrap(try professionalOffers(player,state,context).first { $0.route == route })
            try OverseasContractStore.decide(player: player, calendar: state, offerID: offer.id, accept: true,
                date: player.gameDate, revision: state.revision, in: context)
            player.gameDate = offer.effective; try context.save()
            let year = try GameDate(offer.effective).year, opening = try GameDate(offer.effective)
            XCTAssertEqual(try state.competition(for: player, year: year).teamIDs.count, 15)
            let fixture = try XCTUnwrap(try state.fixtures(for: player, year: year).first {
                $0.isAppearance(for: .pitcher) && !(opening.days(to: $0.date)/6).isMultiple(of:5)
            })
            player.gameDate = fixture.date.description; try context.save()
            try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
            let row = try CareerMatchStore.start(player: player, state: state, in: context)
            XCTAssertEqual(try row.snapshot().clubSelection?.fixtureNumber, fixture.number)
            try CareerMatchStore.advance(player: player, state: state, record: row, revision: row.revision, input: .automatic, in: context)
            let original = row.payload, fatigue = player.fatigue
            XCTAssertEqual(try CareerMatchStore.start(player: player, state: state, in: context).payload, original)
            XCTAssertEqual(player.fatigue, fatigue)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String:Any])
            var selection = try XCTUnwrap(json["clubSelection"] as? [String:Any])
            selection["fixtureNumber"] = fixture.number <= 25 ? fixture.number+5 : fixture.number-5
            json["clubSelection"] = selection; row.payload = try JSONSerialization.data(withJSONObject:json); try context.save()
            XCTAssertThrowsError(try CareerMatchStore.start(player: player, state: state, in: context))
            XCTAssertThrowsError(try AnnualLeagueStore.load(player: player, state: state, year: year, in: context))
            XCTAssertThrowsError(try SaveArchiveStore.validate(store))
            row.payload = original; try context.save()
            XCTAssertEqual(try CareerMatchStore.start(player: player, state: state, in: context).payload, original)
        }
    }
}

@MainActor final class CareerCalendarTests: XCTestCase {
    private func fixture(date: String = "2026-04-02", role: PlayerRole = .pitcher) throws -> (ModelContainer, CareerPlayer, CareerCalendarState) {
        let container = try CareerStore.makeContainer(inMemory: true)
        var draft = PlayerDraft()
        draft.name = "달력선수"; draft.schoolID = "hs-ref-001"; draft.role = role
        let player = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: container.mainContext, currentLeagueRules: false)
        let state = try XCTUnwrap(container.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first)
        player.gameDate = date
        try container.mainContext.save()
        return (container, player, state)
    }

    func testAnnualScheduleHasNinetyGamesAndBalancedOpponents() throws {
        let ids = ["A", "B", "C", "D", "E", "F"]
        for year in [2026, 2027, 2028] {
            let games = try SeasonSchedule.fixtures(year: year, schoolIDs: ids)
            XCTAssertEqual(games.count, 90)
            XCTAssertEqual(Set(games.map(\.id)).count, 90)
            XCTAssertEqual(games.first?.date.description, "\(year)-04-01")
            XCTAssertEqual(games.last?.date.description, "\(year)-09-22")
            for team in ids {
                let own = games.filter { $0.includes(team) }
                XCTAssertEqual(own.count, 30)
                XCTAssertEqual(own.filter { $0.homeID == team }.count, 15)
                XCTAssertEqual(own.filter { $0.isAppearance(for: .pitcher) }.map(\.number), [1, 6, 11, 16, 21, 26])
                XCTAssertEqual(own.filter { $0.isAppearance(for: .batter) }.count, 30)
                for opponent in ids where opponent != team {
                    XCTAssertEqual(own.filter { $0.opponent(of: team) == opponent }.count, 6)
                    XCTAssertEqual(own.filter { $0.homeID == team && $0.awayID == opponent }.count, 3)
                }
            }
            for day in Set(games.map(\.date)) {
                let sameDay = games.filter { $0.date == day }
                XCTAssertEqual(sameDay.count, 3)
                XCTAssertEqual(Set(sameDay.flatMap { [$0.homeID, $0.awayID] }).count, 6)
            }
        }
        XCTAssertThrowsError(try SeasonSchedule.fixtures(year: 2026, schoolIDs: ["A", "A"]))
    }

    func testGroupsAreStableUniqueAndContainSelectedSchool() throws {
        let schools = try SchoolCatalog.load()
        let id = UUID()
        let first = SeasonSchedule.group(for: id, schoolID: schools[0].id, schools: schools)
        XCTAssertEqual(first, SeasonSchedule.group(for: id, schoolID: schools[0].id, schools: schools))
        XCTAssertEqual(first.first, schools[0].id)
        XCTAssertEqual(Set(first).count, 6)
    }

    func testStrictDatesAndAgeOnlyOnCalendarAnniversary() throws {
        for invalid in ["2026-02-29", "2026-13-01", "2026-4-1", "garbage", "0000-01-01"] {
            XCTAssertThrowsError(try GameDate(invalid))
        }
        XCTAssertEqual(try GameDate("2028-02-28").adding(days: 1).description, "2028-02-29")
        let start = try GameDate("2026-04-01")
        let expected = [("2026-09-22", 16), ("2027-03-31", 16), ("2027-04-01", 17),
                        ("2028-04-01", 18), ("2029-04-01", 19), ("2030-04-01", 20)]
        for (date, age) in expected { XCTAssertEqual(try start.age(startingAt: 16, on: GameDate(date)), age) }
        XCTAssertEqual(SeasonSchedule.academicStatus(age: 19), "고교 졸업 · 진로준비")
        XCTAssertEqual(SeasonSchedule.academicStatus(age: 20), "성인 · 진로 선택 대기")
    }

    func testDailyRestSleepAndStaleInputCannotDoubleApply() throws {
        let (container, player, state) = try fixture()
        let context = container.mainContext
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: 0, in: context))
        try CalendarProgression.rest(player: player, state: state, revision: 0, in: context)
        XCTAssertEqual(player.fatigue, 34)
        XCTAssertThrowsError(try CalendarProgression.rest(player: player, state: state, revision: 0, in: context))
        XCTAssertThrowsError(try CalendarProgression.rest(player: player, state: state, revision: 1, in: context))
        try CalendarProgression.advanceDay(player: player, state: state, revision: 1, in: context)
        XCTAssertEqual(player.gameDate, "2026-04-03")
        XCTAssertEqual(player.fatigue, 30)
        XCTAssertFalse(state.hasAction(on: player.gameDate))
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: 1, automaticRest: true, in: context))
        XCTAssertEqual(player.fatigue, 30)
    }

    func testBulkStopsAtTeamGameEvenOnPitcherNonStartAndPreservesStats() async throws {
        let (container, player, state) = try fixture()
        let before = [player.contact, player.power, player.speed, player.defense, player.arm]
        let summary = try await CalendarProgression.advanceOffDays(player: player, state: state, in: container.mainContext)
        XCTAssertEqual(summary.days, 5)
        XCTAssertEqual(summary.restDays, 5)
        XCTAssertEqual(summary.stop, .fixture)
        XCTAssertEqual(player.gameDate, "2026-04-07")
        XCTAssertEqual(player.fatigue, 0)
        XCTAssertEqual([player.contact, player.power, player.speed, player.defense, player.arm], before)
        let next = try state.upcoming(for: player)
        XCTAssertEqual(next.first?.number, 2)
        XCTAssertEqual(next.first { $0.isAppearance(for: .pitcher) }?.date.description, "2026-05-01")
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision,
                                                               automaticRest: true, in: container.mainContext))
        XCTAssertEqual(player.gameDate, "2026-04-07")
    }

    func testV175ObservationGoalStopsForEarlierFixtureAndEvaluation() async throws {
        do {
            let (container, player, state) = try fixture()
            let context = container.mainContext
            let goal = try CalendarProgression.nextObservationGoal(player: player, state: state)
            XCTAssertEqual(goal.observationDate?.description, "2026-04-29")
            let before = try ScoutingObservationStore.reports(player: player, calendar: state, in: context).map(\.payload)

            let summary = try await CalendarProgression.advanceOffDays(player: player, state: state, goal: goal, in: context)
            XCTAssertEqual(summary.stop, .fixture)
            XCTAssertEqual(summary.goal, goal)
            XCTAssertNil(summary.observationDate)
            XCTAssertEqual(summary.days, 5)
            XCTAssertEqual(summary.lastSavedDate, "2026-04-07")
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerMatchRecord>()), 0)
            XCTAssertEqual(try ScoutingObservationStore.reports(player: player, calendar: state, in: context).map(\.payload), before)

            let revision = state.revision
            let retry = try await CalendarProgression.advanceOffDays(player: player, state: state, goal: goal, in: context,
                save: { _ in XCTFail("A fixture gate must not save another day") })
            XCTAssertEqual(retry.stop, .fixture)
            XCTAssertEqual(retry.days, 0)
            XCTAssertEqual(state.revision, revision)
        }
        for (start, target, expectedObservation) in [
            ("2030-06-30", "2030-07-17", nil as String?),
            ("2032-07-13", "2032-07-14", "2032-07-14")
        ] {
            let (container, player, state) = try evaluationFixture(date: start)
            let context = container.mainContext
            let goal = try CalendarProgression.nextObservationGoal(player: player, state: state)
            XCTAssertEqual(goal.observationDate?.description, target)
            let oldReports = try ScoutingObservationStore.reports(player: player, calendar: state, in: context).map(\.payload)

            let summary = try await CalendarProgression.advanceOffDays(player: player, state: state, goal: goal, in: context)
            XCTAssertEqual(summary.stop, .evaluation)
            XCTAssertEqual(summary.goal, goal)
            XCTAssertEqual(summary.days, 1)
            let nextDay = try GameDate(start).adding(days: 1).description
            XCTAssertEqual(summary.lastSavedDate, nextDay)
            XCTAssertEqual(summary.observationDate, expectedObservation)
            let evaluation = try XCTUnwrap(ContractEvaluationStore.unread(player: player, calendar: state, in: context))
            let reports = try ScoutingObservationStore.reports(player: player, calendar: state, in: context)
            if let expectedObservation {
                XCTAssertEqual(reports.first?.observedDate, expectedObservation)
                XCTAssertEqual(reports.dropFirst().map(\.payload), oldReports)
            } else {
                XCTAssertEqual(reports.map(\.payload), oldReports)
            }

            let payload = evaluation.payload
            let retry = try await CalendarProgression.advanceOffDays(player: player, state: state, goal: goal, in: context,
                save: { _ in XCTFail("An unread evaluation must not save another day") })
            XCTAssertEqual(retry.stop, .evaluation)
            XCTAssertEqual(retry.days, 0)
            XCTAssertEqual(try ContractEvaluationStore.records(player: player, calendar: state, in: context).count, 1)
            XCTAssertFalse(evaluation.acknowledged)
            XCTAssertEqual(evaluation.payload, payload)
        }
    }

    func testV175ObservationGoalCancelAndSaveFailureResumeWithoutDuplicates() async throws {
        enum Failure: Error { case disk }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("observation-goal.store")
        let goal: CalendarAdvanceGoal
        let baselineRevision: Int
        var savedDates: [String] = []

        do {
            let container = try CareerStore.makeContainer(url: url)
            let context = container.mainContext
            var draft = PlayerDraft()
            draft.name = "관찰일검증"
            draft.schoolID = "hs-ref-001"
            draft.role = .pitcher
            let player = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: context, currentLeagueRules: false)
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            player.gameDate = "2026-04-26"
            player.fatigue = 95
            try context.save()
            baselineRevision = state.revision
            goal = try CalendarProgression.nextObservationGoal(player: player, state: state)
            XCTAssertEqual(goal.observationDate?.description, "2026-04-29")

            let task = Task { @MainActor in
                try await CalendarProgression.advanceOffDays(player: player, state: state, goal: goal, in: context, onDaySaved: { date in
                    savedDates.append(date)
                    withUnsafeCurrentTask { $0?.cancel() }
                })
            }
            let stopped = try await task.value
            XCTAssertEqual(stopped.stop, .cancelled)
            XCTAssertEqual(stopped.goal, goal)
            XCTAssertEqual(stopped.lastSavedDate, "2026-04-27")
            XCTAssertEqual(stopped.days, 1)
            XCTAssertEqual(player.fatigue, 73)
            XCTAssertEqual(state.revision, baselineRevision + 1)
            XCTAssertNil(stopped.observationDate)
        }

        do {
            let container = try CareerStore.makeContainer(url: url)
            let context = container.mainContext
            let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertEqual(player.gameDate, "2026-04-27")
            XCTAssertEqual(player.fatigue, 73)
            do {
                _ = try await CalendarProgression.advanceOffDays(player: player, state: state, goal: goal, in: context, save: { context in
                    if player.gameDate == "2026-04-29" { throw Failure.disk }
                    try context.save()
                }, onDaySaved: { savedDates.append($0) })
                XCTFail("Expected the observation-day save to fail")
            } catch let error as CalendarAdvanceFailure {
                XCTAssertEqual(error.summary.stop, .failed)
                XCTAssertEqual(error.summary.goal, goal)
                XCTAssertEqual(error.summary.days, 1)
                XCTAssertEqual(error.summary.lastSavedDate, "2026-04-28")
                XCTAssertNil(error.summary.observationDate)
            }
            XCTAssertEqual(player.gameDate, "2026-04-28")
            XCTAssertEqual(player.fatigue, 51)
            XCTAssertEqual(state.revision, baselineRevision + 2)
            XCTAssertEqual(try ScoutingObservationStore.reports(player: player, calendar: state, in: context).map(\.period), [0])
            XCTAssertFalse(context.hasChanges)
        }

        let container = try CareerStore.makeContainer(url: url)
        let context = container.mainContext
        let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
        let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
        XCTAssertEqual(player.gameDate, "2026-04-28")
        XCTAssertEqual(player.fatigue, 51)

        let arrived = try await CalendarProgression.advanceOffDays(player: player, state: state, goal: goal, in: context,
            onDaySaved: { savedDates.append($0) })
        XCTAssertEqual(arrived.stop, .observation)
        XCTAssertEqual(arrived.observationDate, "2026-04-29")
        XCTAssertEqual(arrived.days, 1)
        XCTAssertEqual(arrived.restDays, 1)
        XCTAssertEqual(player.fatigue, 29)
        XCTAssertEqual(state.revision, baselineRevision + 3)
        XCTAssertEqual(savedDates, ["2026-04-27", "2026-04-28", "2026-04-29"])
        let reports = try ScoutingObservationStore.reports(player: player, calendar: state, in: context)
        XCTAssertEqual(reports.map(\.period), [1, 0])
        let written = try XCTUnwrap(reports.first)
        XCTAssertEqual(written.observedDate, arrived.observationDate)
        XCTAssertEqual(try XCTUnwrap(written.snapshot().interests).entries.count, 0)
        let frozen = reports.map(\.payload)

        let replay = try await CalendarProgression.advanceOffDays(player: player, state: state, goal: goal, in: context,
            save: { _ in XCTFail("Reopening a reached goal must not save another day") },
            onDaySaved: { _ in XCTFail("Reopening a reached goal must not announce another commit") })
        XCTAssertEqual(replay.stop, .observation)
        XCTAssertEqual(replay.days, 0)
        XCTAssertEqual(player.gameDate, "2026-04-29")
        XCTAssertEqual(player.fatigue, 29)
        XCTAssertEqual(state.revision, baselineRevision + 3)
        XCTAssertEqual(try ScoutingObservationStore.reports(player: player, calendar: state, in: context).map(\.payload), frozen)
        XCTAssertFalse(context.hasChanges)
    }

    func testPreparedDayNotRestedAgainDuringBulk() async throws {
        let (container, player, state) = try fixture(date: "2026-04-06")
        player.fatigue = 90
        try CalendarProgression.rest(player: player, state: state, revision: 0, in: container.mainContext)
        let summary = try await CalendarProgression.advanceOffDays(player: player, state: state, in: container.mainContext)
        XCTAssertEqual(summary.days, 1)
        XCTAssertEqual(summary.restDays, 0)
        XCTAssertEqual(player.fatigue, 68)
    }

    func testBulkLimitCancellationAndAnniversaryConfirmation() async throws {
        let (container, player, state) = try fixture(date: "2026-10-01")
        let summary = try await CalendarProgression.advanceOffDays(player: player, state: state, in: container.mainContext)
        XCTAssertEqual(summary.days, 30)
        XCTAssertEqual(summary.stop, .limit)
        XCTAssertEqual(player.gameDate, "2026-10-31")
        let task = Task { @MainActor in
            try await CalendarProgression.advanceOffDays(player: player, state: state, in: container.mainContext)
        }
        task.cancel()
        let cancelled = try await task.value
        XCTAssertEqual(cancelled.stop, .cancelled)
        XCTAssertEqual(cancelled.days, 0)
        player.gameDate = "2027-03-31"; player.fatigue = 80
        try container.mainContext.save()
        let birthday = try await CalendarProgression.advanceOffDays(player: player, state: state, in: container.mainContext)
        XCTAssertEqual(birthday.days, 0)
        XCTAssertEqual(birthday.stop, .anniversary)
        XCTAssertEqual(player.fatigue, 80)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision,
                                                               automaticRest: true, in: container.mainContext))
        try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, automaticRest: true,
                                           confirmAnniversary: true, in: container.mainContext)
        XCTAssertEqual(player.gameDate, "2027-04-01")
        XCTAssertEqual(try state.age(of: player), 17)
        XCTAssertTrue(try CalendarProgression.hasGameToday(player: player, state: state))
        XCTAssertEqual(player.fatigue, 58)
        XCTAssertTrue(try state.fixtures(for: player, year: 2029).isEmpty)
        XCTAssertTrue(try state.fixtures(for: player, year: 2030).isEmpty)
    }

    func testV1DiskMigrationRetainsPlayersAndSavedCalendarReopens() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("migration.store")
        let schools = try SchoolCatalog.load()
        let ids: [UUID] = try autoreleasepool {
            let schema = Schema(versionedSchema: CareerSchemaV1.self)
            let config = ModelConfiguration("Career", schema: schema, url: url, cloudKitDatabase: .none)
            let old = try ModelContainer(for: schema, configurations: [config])
            old.mainContext.autosaveEnabled = false
            return try PlayerRole.allCases.map { role in
                var draft = PlayerDraft(); draft.name = role == .batter ? "기존타자" : "기존투수"
                draft.schoolID = schools[0].id; draft.role = role; draft.throwingHand = .left
                draft.jerseyNumber = "42"; draft.appearance = PlayerAppearance(skin: 4, hair: 2, kit: 3, hairStyle: 2, expression: 1)
                let player = CareerSchemaV1.Player(draft: draft, school: schools[0])
                player.gameDate = "2028-04-02"; player.fatigue = 91; player.speed = 71.25
                old.mainContext.insert(player)
                try old.mainContext.save()
                return player.id
            }
        }
        // Open a real V1 SQLite store with the current migration plan, rather than constructing V2 test data.
        do {
            let migrated = try CareerStore.makeContainer(url: url)
            let context = migrated.mainContext
            let players = try context.fetch(FetchDescriptor<CareerPlayer>())
            let calendars = try context.fetch(FetchDescriptor<CareerCalendarState>())
            XCTAssertEqual(Set(players.map(\.id)), Set(ids))
            XCTAssertEqual(calendars.count, 2)
            for player in players {
                let state = try XCTUnwrap(calendars.first { $0.playerID == player.id })
                XCTAssertTrue(state.legacySave)
                XCTAssertEqual(state.originDate, "2028-04-02")
                XCTAssertEqual(try state.age(of: player), 16)
                XCTAssertEqual(player.schoolID, schools[0].id)
                XCTAssertEqual(player.jerseyNumber, 42)
                XCTAssertEqual(player.throwingHandRaw, "left")
                XCTAssertEqual(player.appearance, PlayerAppearance(skin: 4, hair: 2, kit: 3, hairStyle: 2, expression: 1))
                XCTAssertEqual(player.fatigue, 91)
                XCTAssertEqual(player.speed, 71.25)
                XCTAssertEqual(player.contact, 65); XCTAssertEqual(player.power, 75); XCTAssertEqual(player.discipline, 60)
                if player.role == .pitcher {
                    XCTAssertEqual(player.pitches.sorted { $0.order < $1.order }.map(\.mastery), [72, 65, 48, 35])
                    XCTAssertEqual(player.pitches.sorted { $0.order < $1.order }.map(\.code), ["four-seam", "slider", "changeup", "fork"])
                    let result = try await CalendarProgression.advanceOffDays(player: player, state: state, in: context)
                    XCTAssertEqual(result.days, 5)
                }
            }
        }
        let reopened = try CareerStore.makeContainer(url: url)
        let players = try reopened.mainContext.fetch(FetchDescriptor<CareerPlayer>())
        let calendars = try reopened.mainContext.fetch(FetchDescriptor<CareerCalendarState>())
        XCTAssertEqual(calendars.count, 2)
        let pitcher = try XCTUnwrap(players.first { $0.role == .pitcher })
        XCTAssertEqual(pitcher.gameDate, "2028-04-07")
        XCTAssertEqual(pitcher.fatigue, 0)
        XCTAssertEqual(calendars.first { $0.playerID == pitcher.id }?.revision, 5)
        XCTAssertEqual(players.first { $0.role == .batter }?.gameDate, "2028-04-02")
        XCTAssertEqual(players.first { $0.role == .batter }?.fatigue, 91)
    }
    func testTransitionRejectsRepeatedInputAndCancelBeforeCommitDoesNotRunAction() async throws {
        let transition = CareerTransition()
        var calls = 0
        transition.perform(date: "2026-04-02", label: "하루 진행", reduced: true) { calls += 1 }
        transition.perform(date: "2026-04-02", label: "중복 입력", reduced: true) { calls += 100 }
        XCTAssertNotNil(transition.display)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(calls, 1)
        XCTAssertNil(transition.display)
        transition.perform(date: "2026-04-03", label: "취소", reduced: true) { calls += 100 }
        transition.requestCancel()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(calls, 1)
        XCTAssertNil(transition.display)
    }

    func testAnimatedBulkNotifiesOnlySavedDaysAndStopsAfterCancellation() async throws {
        let (container, player, state) = try fixture()
        var dates: [String] = []
        let task = Task { @MainActor in
            try await CalendarProgression.advanceOffDays(player: player, state: state, in: container.mainContext, onDaySaved: { date in
                XCTAssertFalse(container.mainContext.hasChanges)
                dates.append(date)
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }
        let summary = try await task.value
        XCTAssertEqual(dates, ["2026-04-03"])
        XCTAssertEqual(summary.days, 1)
        XCTAssertEqual(summary.stop, .cancelled)
        XCTAssertEqual(player.fatigue, 30)
        XCTAssertEqual(player.gameDate, "2026-04-03")
    }

    func testScheduleLookupFailuresAreNotAnEmptyOffDayAndCannotConsumeActions() throws {
        let (container, player, state) = try fixture()
        let validIDs = state.schoolIDs
        let cases: [(String, [String])] = [
            ("invalid-date", validIDs), ("2026-04-02", Array(validIDs.prefix(3))),
            ("2026-04-02", Array(repeating: player.schoolID, count: 6)),
            ("2026-04-02", ["A", "B", "C", "D", "E", "F"])
        ]
        for (date, ids) in cases {
            player.gameDate = date; state.schoolIDs = ids
            try container.mainContext.save()
            let status = CalendarScheduleStatus(player: player, state: state)
            XCTAssertNil(status.schedule)
            XCTAssertNotNil(status.errorMessage)
            XCTAssertThrowsError(try CalendarProgression.rest(player: player, state: state, revision: 0, in: container.mainContext))
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: 0,
                                                                   automaticRest: true, in: container.mainContext))
            XCTAssertEqual(player.gameDate, date)
            XCTAssertEqual(player.fatigue, 52)
            XCTAssertNil(state.actionDate)
            XCTAssertEqual(state.revision, 0)
            XCTAssertFalse(container.mainContext.hasChanges)
        }
        player.gameDate = "2026-04-02"; state.schoolIDs = validIDs
        try container.mainContext.save()
        let retried = CalendarScheduleStatus(player: player, state: state)
        XCTAssertNil(retried.errorMessage)
        XCTAssertEqual(retried.schedule?.annual.count, 30)
        XCTAssertNil(retried.schedule?.today)
    }

    func testValidEmptyScheduleAfterGraduationIsNotALookupError() throws {
        let (container, player, state) = try fixture(date: "2029-04-02")
        let status = CalendarScheduleStatus(player: player, state: state)
        XCTAssertNil(status.errorMessage)
        XCTAssertTrue(try XCTUnwrap(status.schedule).annual.isEmpty)
        XCTAssertTrue(try XCTUnwrap(status.schedule).upcoming.isEmpty)
        XCTAssertFalse(container.mainContext.hasChanges)
    }

    func testManualAndAutomaticRestHaveIdenticalRecoveryAtFatigueBoundaries() throws {
        for role in PlayerRole.allCases {
            for fatigue in [0, 1, 4, 17, 18, 19, 52, 90, 100] {
                let (manualStore, manual, manualState) = try fixture(role: role)
                let (autoStore, automatic, autoState) = try fixture(role: role)
                manual.fatigue = fatigue; automatic.fatigue = fatigue
                try manualStore.mainContext.save(); try autoStore.mainContext.save()
                try CalendarProgression.rest(player: manual, state: manualState, revision: 0, in: manualStore.mainContext)
                try CalendarProgression.advanceDay(player: manual, state: manualState, revision: 1, in: manualStore.mainContext)
                try CalendarProgression.advanceDay(player: automatic, state: autoState, revision: 0,
                                                   automaticRest: true, in: autoStore.mainContext)
                XCTAssertEqual(manual.fatigue, max(0, fatigue - 22))
                XCTAssertEqual(automatic.fatigue, manual.fatigue)
                XCTAssertEqual(automatic.gameDate, manual.gameDate)
                XCTAssertNil(autoState.actionDate)
                XCTAssertNil(manualState.actionDate)
            }
        }
    }

    func testFirstBulkSaveFailureReportsZeroDaysAndRollsBackTheWholeDay() async throws {
        let (container, player, state) = try fixture()
        let injected = CocoaError(.fileWriteOutOfSpace)
        var notices: [String] = []
        do {
            _ = try await CalendarProgression.advanceOffDays(player: player, state: state, in: container.mainContext,
                                                             save: { _ in throw injected }, onDaySaved: { notices.append($0) })
            XCTFail("Expected an injected save failure")
        } catch let failure as CalendarAdvanceFailure {
            XCTAssertEqual(failure.summary.days, 0)
            XCTAssertEqual(failure.summary.restDays, 0)
            XCTAssertEqual(failure.summary.lastSavedDate, "2026-04-02")
            XCTAssertEqual(failure.summary.fatigueBefore, 52)
            XCTAssertEqual(failure.summary.fatigueAfter, 52)
            XCTAssertEqual(failure.summary.stop, .failed)
            XCTAssertEqual(failure.reason, injected.localizedDescription)
            XCTAssertTrue(failure.localizedDescription.contains("0일 진행"))
        }
        XCTAssertTrue(notices.isEmpty)
        XCTAssertEqual(player.gameDate, "2026-04-02")
        XCTAssertEqual(player.fatigue, 52)
        XCTAssertEqual(state.revision, 0)
        XCTAssertNil(state.actionDate)
        XCTAssertFalse(container.mainContext.hasChanges)
    }

    func testPartialBulkSaveFailurePreservesCommittedDaysOnDiskAndRetryDoesNotRepeatRecovery() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("partial.store")
        let schools = try SchoolCatalog.load()
        var playerID: UUID?
        do {
            let store = try CareerStore.makeContainer(url: url)
            var draft = PlayerDraft(); draft.name = "부분저장"; draft.schoolID = schools[0].id; draft.role = .pitcher
            let player = try CareerStore.create(draft, schools: schools, in: store.mainContext)
            draft.role = .batter
            _ = try CareerStore.create(draft, schools: schools, in: store.mainContext)
            let state = try XCTUnwrap(store.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
            player.gameDate = "2026-04-02"; player.fatigue = 90; playerID = player.id
            try store.mainContext.save()
            var calls = 0
            var notices: [String] = []
            do {
                _ = try await CalendarProgression.advanceOffDays(player: player, state: state, in: store.mainContext, save: { context in
                    calls += 1
                    if calls == 3 { throw CocoaError(.fileWriteOutOfSpace) }
                    try context.save()
                }, onDaySaved: { notices.append($0) })
                XCTFail("Expected failure on the third save")
            } catch let failure as CalendarAdvanceFailure {
                XCTAssertEqual(failure.summary.days, 2)
                XCTAssertEqual(failure.summary.restDays, 2)
                XCTAssertEqual(failure.summary.lastSavedDate, "2026-04-04")
                XCTAssertEqual(failure.summary.fatigueBefore, 90)
                XCTAssertEqual(failure.summary.fatigueAfter, 46)
                XCTAssertTrue(failure.localizedDescription.contains("2일 진행"))
                XCTAssertTrue(failure.localizedDescription.contains("마지막 저장일 2026-04-04"))
                XCTAssertTrue(failure.localizedDescription.contains("90 → 46"))
            }
            XCTAssertEqual(notices, ["2026-04-03", "2026-04-04"])
            XCTAssertEqual(player.gameDate, "2026-04-04")
            XCTAssertEqual(player.fatigue, 46)
            XCTAssertEqual(state.revision, 2)
            XCTAssertFalse(store.mainContext.hasChanges)
        }
        let reopened = try CareerStore.makeContainer(url: url)
        let players = try reopened.mainContext.fetch(FetchDescriptor<CareerPlayer>())
        let pitcher = try XCTUnwrap(players.first { $0.id == playerID })
        let state = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == pitcher.id })
        XCTAssertEqual(pitcher.gameDate, "2026-04-04")
        XCTAssertEqual(pitcher.fatigue, 46)
        XCTAssertEqual(pitcher.pitches.sorted { $0.order < $1.order }.map(\.mastery), [62, 55, 42, 35])
        let retry = try await CalendarProgression.advanceOffDays(player: pitcher, state: state, in: reopened.mainContext)
        XCTAssertEqual(retry.days, 3)
        XCTAssertEqual(retry.restDays, 3)
        XCTAssertEqual(retry.lastSavedDate, "2026-04-07")
        XCTAssertEqual(pitcher.fatigue, 0)
        XCTAssertEqual(state.revision, 5)
        XCTAssertEqual(players.first { $0.role == .batter }?.gameDate, "2026-04-01")
        XCTAssertEqual(players.first { $0.role == .batter }?.fatigue, 24)
    }

    func testFailedSleepPreservesAlreadySavedRestAndRetryOnlyAppliesSleep() async throws {
        let (container, player, state) = try fixture(date: "2026-04-06", role: .batter)
        player.fatigue = 90
        try container.mainContext.save()
        try CalendarProgression.rest(player: player, state: state, revision: 0, in: container.mainContext)
        do {
            _ = try await CalendarProgression.advanceOffDays(player: player, state: state, in: container.mainContext,
                                                             save: { _ in throw CocoaError(.fileWriteOutOfSpace) })
            XCTFail("Expected save failure")
        } catch let failure as CalendarAdvanceFailure {
            XCTAssertEqual(failure.summary.days, 0)
            XCTAssertEqual(failure.summary.fatigueAfter, 72)
        }
        XCTAssertEqual(player.fatigue, 72)
        XCTAssertEqual(state.actionDate, "2026-04-06")
        XCTAssertEqual(state.revision, 1)
        let retry = try await CalendarProgression.advanceOffDays(player: player, state: state, in: container.mainContext)
        XCTAssertEqual(retry.days, 1)
        XCTAssertEqual(retry.restDays, 0)
        XCTAssertEqual(player.fatigue, 68)
    }

    func testFailedManualRestDoesNotConsumeActionOrRecovery() throws {
        let (container, player, state) = try fixture()
        XCTAssertThrowsError(try CalendarProgression.rest(player: player, state: state, revision: 0,
                                                         in: container.mainContext, save: { _ in throw CocoaError(.fileWriteOutOfSpace) }))
        XCTAssertEqual(player.fatigue, 52)
        XCTAssertEqual(state.revision, 0)
        XCTAssertNil(state.actionDate)
        try CalendarProgression.rest(player: player, state: state, revision: 0, in: container.mainContext)
        XCTAssertEqual(player.fatigue, 34)
        XCTAssertThrowsError(try CalendarProgression.rest(player: player, state: state, revision: 1, in: container.mainContext))
    }

    private var leagueID:UUID {UUID(uuidString:"00000000-0000-0000-0000-000000000001")!}
    private var leagueTeams:[String] {["A","B","C","D","E","F"]}
    private func league(on date:String="2026-04-01",year:Int=2026,official:[LeagueOfficialResult]=[],pending:Set<String>=[],origin:String="2026-04-01") throws -> AnnualLeague {
        try AnnualLeague.make(playerID:leagueID,schoolIDs:leagueTeams,origin:GameDate(origin),startAge:16,today:GameDate(date),year:year,official:official,pending:pending)
    }
    func testLeagueInitialTodayWaitsAndPastDateSimulatesExactlyThree() throws {
        let first=try league();XCTAssertEqual(first.fixtures.count,90);XCTAssertTrue(first.results.isEmpty)
        XCTAssertTrue(first.standings.allSatisfy {$0.games == 0 && $0.rank == nil && $0.percentage == "—"})
        let next=try league(on:"2026-04-02");XCTAssertEqual(next.results.count,3);XCTAssertTrue(next.results.allSatisfy(\.automatic))
        XCTAssertTrue(next.standings.allSatisfy {$0.games == 1});XCTAssertEqual(next,try league(on:"2026-04-02"))
        XCTAssertEqual(try league(on:"2026-04-06"),next)
    }
    func testLeagueFixedVersionScoreIndependentOracleAndCareerSeed() throws {
        let f=try XCTUnwrap(SeasonSchedule.fixtures(year:2026,schoolIDs:leagueTeams).first)
        XCTAssertEqual(f.id,"2026-04-01-A-F")
        let score=AnnualLeague.automaticScore(playerID:leagueID,fixture:f)
        XCTAssertEqual(score.0,6);XCTAssertEqual(score.1,5)
        let a=try league(on:"2026-09-23")
        let b=try AnnualLeague.make(playerID:UUID(uuidString:"00000000-0000-0000-0000-000000000002")!,schoolIDs:leagueTeams,origin:GameDate("2026-04-01"),startAge:16,today:GameDate("2026-09-23"),year:2026,official:[])
        XCTAssertNotEqual(a.results,b.results)
    }
    func testLeagueActualDrawImmediatelyOverridesAutoWithoutDoubleCounting() throws {
        let id=try XCTUnwrap(league().fixtures.first?.id)
        let official=LeagueOfficialResult(fixtureID:id,homeScore:7,awayScore:7)
        let today=try league(official:[official]);XCTAssertEqual(today.results.count,1);XCTAssertFalse(try XCTUnwrap(today.results.first).automatic)
        XCTAssertEqual(today.standings.filter {$0.draws == 1}.count,2);XCTAssertEqual(today.standings.map(\.wins).reduce(0,+),0)
        let next=try league(on:"2026-04-02",official:[official]);XCTAssertEqual(next.results.count,3)
        XCTAssertEqual(next.results.filter {$0.id == id}.count,1);XCTAssertEqual(next.results.first?.homeScore,7)
        XCTAssertTrue(next.standings.allSatisfy {$0.games == 1})
    }
    func testLeagueFullAnnualScheduleConservesWinsLossesAndDraws() throws {
        for year in [2026,2027,2028] {
            let snapshot=try league(on:"\(year)-09-23",year:year)
            XCTAssertEqual(snapshot.results.count,90);XCTAssertTrue(snapshot.standings.allSatisfy {$0.games == 30})
            XCTAssertEqual(snapshot.standings.map(\.wins).reduce(0,+),snapshot.standings.map(\.losses).reduce(0,+))
            XCTAssertEqual(snapshot.standings.map(\.draws).reduce(0,+),snapshot.results.filter {$0.homeScore == $0.awayScore}.count*2)
            for row in snapshot.standings {
                let own=snapshot.results.filter {$0.fixture.includes(row.id)}
                let wins=own.filter {$0.fixture.homeID == row.id ? $0.homeScore > $0.awayScore:$0.awayScore > $0.homeScore}.count
                let draws=own.filter {$0.homeScore == $0.awayScore}.count
                XCTAssertEqual(row.wins,wins);XCTAssertEqual(row.losses,30-wins-draws);XCTAssertEqual(row.draws,draws)
            }
        }
    }
    func testLeagueExactFractionsSharedCompetitionRanksAndUndefinedStandings() {
        let teams=[LeagueStanding(id:"A",wins:1,losses:1),LeagueStanding(id:"B",wins:3,losses:3),LeagueStanding(id:"C",wins:1,losses:2),LeagueStanding(id:"D",draws:4),LeagueStanding(id:"E",wins:1),LeagueStanding(id:"F",losses:1)]
        let sorted=AnnualLeague.ordered(teams)
        XCTAssertEqual(sorted.map(\.id),["E","A","B","C","F","D"]);XCTAssertEqual(sorted.map(\.rank),[1,2,2,4,5,nil])
        let close=AnnualLeague.ordered([LeagueStanding(id:"A",wins:333,losses:667),LeagueStanding(id:"B",wins:1,losses:2)])
        XCTAssertEqual(close.map(\.percentage),["0.333","0.333"]);XCTAssertEqual(close.map(\.rank),[1,2]);XCTAssertEqual(close.first?.id,"B")
    }
    func testLeagueRejectsDuplicatesDamagedFutureAndUnfinishedPastWithoutInventingResults() throws {
        let id=try XCTUnwrap(league().fixtures.first?.id),a=LeagueOfficialResult(fixtureID:id,homeScore:1,awayScore:0)
        XCTAssertThrowsError(try league(official:[a,a]));XCTAssertThrowsError(try league(official:[LeagueOfficialResult(fixtureID:id,homeScore:-1,awayScore:0)]))
        XCTAssertThrowsError(try league(official:[a],pending:[id]));XCTAssertThrowsError(try league(on:"2026-04-02",pending:[id]))
        XCTAssertTrue(try league(pending:[id]).results.isEmpty)
        XCTAssertThrowsError(try league(on:"2026-03-31",official:[a]))
        XCTAssertThrowsError(try league(on:"2026-04-01",year:2027));XCTAssertThrowsError(try league(official:[LeagueOfficialResult(fixtureID:"missing",homeScore:0,awayScore:0)]))
    }
    func testLeagueCareerStartAgeAndYearBoundariesDoNotResetPriorResults() throws {
        let partial=try league(on:"2026-09-23",origin:"2026-07-01")
        XCTAssertTrue(partial.fixtures.allSatisfy {$0.date >= (try! GameDate("2026-07-01"))});XCTAssertLessThan(partial.fixtures.count,90)
        XCTAssertEqual(try league(on:"2027-01-01",year:2026),try league(on:"2026-09-23"))
        XCTAssertTrue(try league(on:"2027-01-01",year:2027).results.isEmpty)
        XCTAssertTrue(try league(on:"2029-10-01",year:2029).fixtures.isEmpty)
    }
    func testLeagueCompletedMatchAndDateProgressionHaveNoSecondPersonalReward() throws {
        for role in PlayerRole.allCases {
            let (container,p,s)=try fixture(date:"2026-04-01",role:role),c=container.mainContext
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let record=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertTrue(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c).results.isEmpty)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c)
            let actual=try record.snapshot(),before=record.payload,fatigue=p.fatigue,revision=s.revision
            let today=try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c)
            XCTAssertEqual(today.results.count,1);XCTAssertEqual(today.results.first?.homeScore,actual.homeScore)
            for _ in 0..<3 {XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),today)}
            XCTAssertEqual(record.payload,before);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            let next=try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c)
            XCTAssertEqual(next.results.count,3);XCTAssertEqual(next.results.filter {!$0.automatic}.count,1)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).count,1)
            XCTAssertEqual(record.payload,before);XCTAssertEqual(p.fatigue,max(0,fatigue-4))
            let own=try XCTUnwrap(next.standings.first {$0.id == p.schoolID});XCTAssertEqual(own.games,1)
        }
    }
    func testLeagueDateSaveFailureRollbackRetryAndStaleInputDoNotAddResults() throws {
        enum Failure:Error {case injected}
        let (container,p,s)=try fixture(date:"2026-04-01",role:.batter),c=container.mainContext
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let r=try CareerMatchStore.start(player:p,state:s,in:c)
        try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
        let before=try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),revision=s.revision,fatigue=p.fatigue
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,in:c,save:{_ in throw Failure.injected}))
        XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),before);XCTAssertEqual(p.fatigue,fatigue)
        try CalendarProgression.advanceDay(player:p,state:s,revision:revision,in:c)
        let after=try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c);XCTAssertEqual(after.results.count,3)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,in:c))
        XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),after)
    }
    func testLeagueSnapshotRejectsInvalidOwnRecordInsteadOfIgnoringIt() throws {
        let (container,p,s)=try fixture(date:"2026-04-01",role:.batter),c=container.mainContext
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let r=try CareerMatchStore.start(player:p,state:s,in:c)
        r.opponentID="wrong";try c.save()
        XCTAssertThrowsError(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c));XCTAssertEqual(r.opponentID,"wrong")
    }
    func testLeagueDiskReloadKeepsOriginalPayloadAndOtherRoleIndependent() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("league.store")
        let saved=try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            var draft=PlayerDraft();draft.schoolID="hs-ref-001";draft.name="LeagueBatter"
            let p=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c)
            draft.role = .pitcher;draft.name="LeaguePitch"
            let other=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c)
            let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == p.id})
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let r=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            return (p.id,other.id,r.payload,try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),p.fatigue)
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext,players=try c.fetch(FetchDescriptor<CareerPlayer>())
            let p=try XCTUnwrap(players.first {$0.id == saved.0}),other=try XCTUnwrap(players.first {$0.id == saved.1})
            let states=try c.fetch(FetchDescriptor<CareerCalendarState>()),s=try XCTUnwrap(states.first {$0.playerID == p.id}),otherState=try XCTUnwrap(states.first {$0.playerID == other.id})
            XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),saved.3)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).first?.payload,saved.2);XCTAssertEqual(p.fatigue,saved.4)
            XCTAssertEqual(other.gameDate,"2026-04-01");XCTAssertTrue(try AnnualLeagueStore.load(player:other,state:otherState,year:2026,in:c).results.isEmpty)
        }
    }

    private func finishSeason(player p: CareerPlayer, state s: CareerCalendarState, in c: ModelContext) throws -> [CareerMatchRecord] {
        let fixtures = try s.fixtures(for: p, year: GameDate(p.gameDate).year)
        var records: [CareerMatchRecord] = []
        for f in fixtures {
            while try GameDate(p.gameDate) < f.date {
                try CalendarProgression.advanceDay(player: p, state: s, revision: s.revision, automaticRest: true, in: c)
            }
            if !s.hasAction(on: p.gameDate) { try CalendarProgression.rest(player: p, state: s, revision: s.revision, in: c) }
            let r = try CareerMatchStore.start(player: p, state: s, in: c)
            try CareerMatchStore.advance(player: p, state: s, record: r, revision: r.revision, input: .automatic, in: c)
            records.append(r)
        }
        return records
    }
    func testSeasonTotalsUseAggregateDenominatorsIntegerOutsAndZeroDashes() throws {
        var totals = PersonalSeasonTotals()
        XCTAssertEqual(totals.average, "—"); XCTAssertEqual(totals.whip, "—"); XCTAssertEqual(totals.innings, "0.0")
        var a = MatchLine(); a.plateAppearances = 4; a.atBats = 3; a.hits = 2; a.homeRuns = 1; a.walks = 1
        a.pitchingOuts = 4; a.hitsAllowed = 2; a.pitchingWalks = 1
        var b = MatchLine(); b.plateAppearances = 2; b.atBats = 1; b.walks = 1; b.pitchingOuts = 5; b.pitchingWalks = 1
        try totals.add(a); try totals.add(b)
        XCTAssertEqual(totals.games, 2); XCTAssertEqual(totals.average, "0.500")
        XCTAssertEqual(totals.innings, "3.0"); XCTAssertEqual(totals.whip, "1.33")
        XCTAssertEqual(totals.line.walks, 2)
        var bad = MatchLine(); bad.hits = 1
        XCTAssertThrowsError(try totals.add(bad)); XCTAssertEqual(totals.games, 2)
        bad = MatchLine(); bad.pitches = -1; XCTAssertThrowsError(try totals.add(bad))
        bad = MatchLine(); bad.rbi = Int.max; try totals.add(bad)
        bad.rbi = 1; XCTAssertThrowsError(try totals.add(bad)); XCTAssertEqual(totals.line.rbi, Int.max)
    }
    func testSeasonBothRolesThirtyTeamGamesFinalDayPendingThenFinalAndRewardOnce() throws {
        for role in PlayerRole.allCases {
            let (container, p, s) = try fixture(date: "2026-04-01", role: role), c = container.mainContext
            let records = try finishSeason(player: p, state: s, in: c)
            let last = try XCTUnwrap(records.last)
            let unfinished = try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c)
            XCTAssertEqual(records.count, 30); XCTAssertFalse(unfinished.finalized); XCTAssertTrue(unfinished.champions.isEmpty)
            XCTAssertEqual(unfinished.league.results.count, 88)
            let personal = try records.filter(\.appearance).map { try $0.snapshot().line }
            XCTAssertEqual(unfinished.totals.games, role == .batter ? 30 : 6)
            XCTAssertEqual(unfinished.totals.line.hits, personal.reduce(0) { $0 + $1.hits })
            XCTAssertEqual(unfinished.totals.line.pitchingOuts, personal.reduce(0) { $0 + $1.pitchingOuts })
            XCTAssertEqual(unfinished.totals.line.runsAllowed, personal.reduce(0) { $0 + $1.runsAllowed })
            let payloads = records.map(\.payload), fatigue = p.fatigue, revision = s.revision
            XCTAssertThrowsError(try CareerMatchStore.advance(player: p, state: s, record: last, revision: last.revision, input: .automatic, in: c))
            XCTAssertEqual(p.fatigue, fatigue); XCTAssertEqual(s.revision, revision)
            try CalendarProgression.advanceDay(player: p, state: s, revision: s.revision, in: c)
            let final = try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c)
            XCTAssertTrue(final.finalized); XCTAssertEqual(final.league.results.count, 90)
            XCTAssertTrue(final.finalStandings.allSatisfy { $0.games == 30 })
            XCTAssertFalse(final.champions.isEmpty); XCTAssertTrue(final.champions.allSatisfy { $0.rank == 1 })
            XCTAssertEqual(final.totals, unfinished.totals); XCTAssertEqual(records.map(\.payload), payloads)
            let endFatigue = p.fatigue, endRevision = s.revision
            for _ in 0..<3 { XCTAssertEqual(try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c), final) }
            XCTAssertEqual(p.fatigue, endFatigue); XCTAssertEqual(s.revision, endRevision)
            p.gameDate = "2027-01-01"; try c.save()
            XCTAssertEqual(try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c), final)
            let next = try CareerSeasonStore.load(player: p, state: s, year: 2027, in: c)
            XCTAssertEqual(next.totals.games, 0); XCTAssertFalse(next.finalized)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).count, 30)
        }
    }
    func testSeasonIncompleteAndNonAppearanceNotPersonalAndCorruptionIsError() throws {
        let (container, p, s) = try fixture(date: "2026-04-01", role: .pitcher), c = container.mainContext
        try CalendarProgression.rest(player: p, state: s, revision: s.revision, in: c)
        let r = try CareerMatchStore.start(player: p, state: s, in: c)
        XCTAssertEqual(try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c).totals.games, 0)
        try CareerMatchStore.advance(player: p, state: s, record: r, revision: r.revision, input: .automatic, in: c)
        let payload = r.payload
        var m = try r.snapshot(); m.line.hits = -1; r.payload = try JSONEncoder().encode(m); try c.save()
        XCTAssertThrowsError(try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c))
        XCTAssertNotEqual(r.payload, payload)
        r.payload = payload; try c.save()
        XCTAssertThrowsError(try CareerSeasonStore.snapshot(player: p, state: s, year: 2026, records: [r, r]))
    }
    func testSeasonFinalTiesAllDrawsAndPartialCareerNeverClaimsThirty() throws {
        let fixtures = try SeasonSchedule.fixtures(year: 2026, schoolIDs: leagueTeams)
        let official = fixtures.map { LeagueOfficialResult(fixtureID: $0.id, homeScore: 2, awayScore: 2) }
        let allDraws = try league(on: "2026-09-23", official: official)
        let final = CareerSeasonSummary(league: allDraws, totals: PersonalSeasonTotals())
        XCTAssertTrue(final.finalized); XCTAssertEqual(final.champions.count, 6)
        XCTAssertTrue(final.finalStandings.allSatisfy { $0.rank == 1 && $0.percentage == "—" })
        let partial = CareerSeasonSummary(league: try league(on: "2026-09-23", origin: "2026-05-01"), totals: PersonalSeasonTotals())
        XCTAssertFalse(partial.finalized); XCTAssertTrue(partial.champions.isEmpty)
        let rows = AnnualLeague.ordered([LeagueStanding(id: "A", wins: 20, losses: 10), LeagueStanding(id: "B", wins: 20, losses: 10), LeagueStanding(id: "C", wins: 19, losses: 11)])
        XCTAssertEqual(rows.map(\.rank), [1, 1, 3])
    }
    func testSeasonDiskReloadPreservesFinalOriginalRecordsAndOtherRole() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("season.store")
        let saved = try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url), c = container.mainContext
            var draft = PlayerDraft(); draft.schoolID = "hs-ref-001"; draft.name = "SeasonBat"
            let p = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: c)
            draft.role = .pitcher; draft.name = "SeasonPitch"
            let other = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: c)
            let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == p.id })
            let records = try finishSeason(player: p, state: s, in: c)
            try CalendarProgression.advanceDay(player: p, state: s, revision: s.revision, in: c)
            return (p.id, other.id, Dictionary(uniqueKeysWithValues: records.map { ($0.key, $0.payload) }), try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c), p.fatigue)
        }
        try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url), c = container.mainContext
            let players = try c.fetch(FetchDescriptor<CareerPlayer>()), states = try c.fetch(FetchDescriptor<CareerCalendarState>())
            let p = try XCTUnwrap(players.first { $0.id == saved.0 }), other = try XCTUnwrap(players.first { $0.id == saved.1 })
            let s = try XCTUnwrap(states.first { $0.playerID == p.id })
            XCTAssertEqual(try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c), saved.3)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: try c.fetch(FetchDescriptor<CareerMatchRecord>()).map { ($0.key, $0.payload) }), saved.2)
            XCTAssertEqual(p.fatigue, saved.4); XCTAssertEqual(other.gameDate, "2026-04-01")
            let otherState = try XCTUnwrap(states.first { $0.playerID == other.id })
            XCTAssertEqual(try CareerSeasonStore.load(player: other, state: otherState, year: 2026, in: c).totals.games, 0)
        }
    }

    func testSeasonFinalDaySaveFailureCannotFinalizeUntilCommittedRetry() throws {
        enum Failure: Error { case injected }
        let (container, p, s) = try fixture(date: "2026-04-01", role: .pitcher), c = container.mainContext
        _ = try finishSeason(player: p, state: s, in: c)
        let before = try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c)
        let fatigue = p.fatigue, revision = s.revision
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: p, state: s, revision: revision, in: c, save: { _ in throw Failure.injected }))
        XCTAssertEqual(p.gameDate, "2026-09-22"); XCTAssertEqual(p.fatigue, fatigue); XCTAssertEqual(s.revision, revision)
        XCTAssertEqual(try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c), before)
        try CalendarProgression.advanceDay(player: p, state: s, revision: revision, in: c)
        let final = try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c)
        XCTAssertTrue(final.finalized); XCTAssertEqual(final.totals, before.totals)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: p, state: s, revision: revision, automaticRest: true, in: c))
        XCTAssertEqual(try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c), final)
    }

    private func offseasonFixture(role: PlayerRole = .pitcher, year: Int = 2026) throws -> (ModelContainer, CareerPlayer, CareerCalendarState) {
        let (container, p, s) = try fixture(date: "\(year)-04-01", role: role), c = container.mainContext
        _ = try finishSeason(player: p, state: s, in: c)
        try CalendarProgression.advanceDay(player: p, state: s, revision: s.revision, in: c)
        return (container, p, s)
    }
    private func offseasonBatch(_ p: CareerPlayer, _ s: CareerCalendarState, _ c: ModelContext, year: Int = 2026,
                                confirmed: Bool = false) async throws -> CalendarAdvanceSummary {
        try await CalendarProgression.advanceOffseason(player: p, state: s, seasonYear: year,
            revision: s.revision, expectedDate: p.gameDate, confirmAnniversary: confirmed, in: c)
    }
    func testOffseasonBothRolesDailyRecoveryThirtyDayBatchesAndOpeningPreserveGrowthAndHistory() async throws {
        for role in PlayerRole.allCases {
            let (container, p, s) = try offseasonFixture(role: role), c = container.mainContext
            let previous = try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c)
            let values = [p.contact, p.power, p.discipline, p.speed, p.defense, p.arm]
            let pitches = Dictionary(uniqueKeysWithValues: p.pitches.map { ($0.code, $0.mastery) })
            let profile = try XCTUnwrap(PlayerAbilityStore.profile(playerID: p.id, in: c))
            let initial = profile.initialValues, mental = profile.mental, velocity = profile.velocity
            let traits = try XCTUnwrap(PlayerTraitStore.profile(playerID: p.id, in: c)), traitData = traits.payload
            let positions = try PlayerPositionStore.profile(playerID: p.id, in: c), positionData = positions?.payload
            let payloads = try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            p.fatigue = 100; s.actionDate = p.gameDate; try c.save()
            let startRevision = s.revision
            var dates: [String] = [], fatigue: [Int] = []
            let first = try await CalendarProgression.advanceOffseason(player: p, state: s, seasonYear: 2026,
                revision: s.revision, expectedDate: p.gameDate, in: c, onDaySaved: { date in
                    XCTAssertFalse(c.hasChanges); dates.append(date); fatigue.append(p.fatigue)
                })
            XCTAssertEqual(first.days, 30); XCTAssertEqual(first.restDays, 29); XCTAssertEqual(first.stop, .limit)
            XCTAssertEqual(dates.count, 30); XCTAssertEqual(Set(dates).count, 30); XCTAssertEqual(fatigue.first, 96)
            XCTAssertEqual(fatigue[1], 74); XCTAssertEqual(p.fatigue, 0)
            XCTAssertEqual(try s.age(of: p), 16)
            while p.gameDate < "2027-03-31" {
                let result = try await offseasonBatch(p, s, c)
                XCTAssertLessThanOrEqual(result.days, 30); XCTAssertGreaterThan(result.days, 0)
            }
            XCTAssertEqual(p.gameDate, "2027-03-31"); XCTAssertEqual(try s.age(of: p), 16)
            let paused = try await offseasonBatch(p, s, c)
            XCTAssertEqual(paused.stop, .anniversary); XCTAssertEqual(paused.days, 0)
            let opened = try await offseasonBatch(p, s, c, confirmed: true)
            XCTAssertEqual(opened.days, 1); XCTAssertEqual(opened.stop, .seasonOpening)
            XCTAssertEqual(p.gameDate, "2027-04-01"); XCTAssertEqual(try s.age(of: p), 17)
            XCTAssertEqual(s.revision, startRevision + 190); XCTAssertNil(s.actionDate)
            XCTAssertEqual(try s.fixtures(for: p, year: 2027).count, 30)
            XCTAssertEqual(try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c), previous)
            XCTAssertEqual(try CareerSeasonStore.load(player: p, state: s, year: 2027, in: c).totals.games, 0)
            XCTAssertEqual([p.contact, p.power, p.discipline, p.speed, p.defense, p.arm], values)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: p.pitches.map { ($0.code, $0.mastery) }), pitches)
            XCTAssertEqual(profile.initialValues, initial); XCTAssertEqual(profile.mental, mental); XCTAssertEqual(profile.velocity, velocity)
            XCTAssertEqual(traits.payload, traitData); XCTAssertEqual(positions?.payload, positionData)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload), payloads)
            do { _ = try await offseasonBatch(p, s, c, confirmed: true); XCTFail("opened twice") } catch {}
            XCTAssertEqual(s.revision, startRevision + 190)
            // Opening day is a real fixture: preparation and actual completion still gate the next day.
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player: p, state: s, revision: s.revision, automaticRest: true, in: c))
        }
    }
    func testOffseasonRejectsUnfinishedStalePartialAndPendingTrainingWithoutSaving() async throws {
        let (container, p, s) = try fixture(date: "2026-04-01"), c = container.mainContext
        do { _ = try await offseasonBatch(p, s, c); XCTFail("unfinished") } catch {}
        XCTAssertEqual(p.gameDate, "2026-04-01")
        _ = try finishSeason(player: p, state: s, in: c)
        do { _ = try await offseasonBatch(p, s, c); XCTFail("last day only88") } catch {}
        try CalendarProgression.advanceDay(player: p, state: s, revision: s.revision, in: c)
        let date = p.gameDate, revision = s.revision
        for (r, d, year) in [(revision - 1, date, 2026), (revision, "2026-09-22", 2026), (revision, date, 2025)] {
            do { _ = try await CalendarProgression.advanceOffseason(player: p, state: s, seasonYear: year, revision: r, expectedDate: d, in: c); XCTFail("stale") } catch {}
        }
        _ = try CareerTrainingStore.start(player: p, state: s, pitchCode: p.pitches[0].code, in: c)
        let pendingRevision = s.revision
        do { _ = try await offseasonBatch(p, s, c); XCTFail("pending training") } catch {}
        XCTAssertEqual(p.gameDate, date); XCTAssertEqual(s.revision, pendingRevision)
        let summary = CareerSeasonSummary(league: try league(on: "2026-09-23", origin: "2026-05-01"), totals: PersonalSeasonTotals())
        XCTAssertThrowsError(try OffseasonPlan.make(summary: summary, origin: GameDate("2026-05-01"), startAge: 16, today: GameDate("2026-09-23")))
    }
    func testOffseasonCancellationBeforeAndAfterCommittedDaysCanResume() async throws {
        let (container, p, s) = try offseasonFixture(), c = container.mainContext
        p.fatigue = 100; try c.save()
        let revision = s.revision
        let before = Task { @MainActor in try await self.offseasonBatch(p, s, c) }; before.cancel()
        let zero = try await before.value; XCTAssertEqual(zero.days, 0); XCTAssertEqual(zero.stop, .cancelled)
        XCTAssertEqual(p.fatigue, 100); XCTAssertEqual(s.revision, revision)
        var dates: [String] = []
        let task = Task { @MainActor in
            try await CalendarProgression.advanceOffseason(player: p, state: s, seasonYear: 2026, revision: s.revision, expectedDate: p.gameDate, in: c, onDaySaved: { date in
                dates.append(date)
                if dates.count == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        let result = try await task.value
        XCTAssertEqual(result.stop, .cancelled); XCTAssertEqual(result.days, 3)
        XCTAssertEqual(p.gameDate, "2026-09-26"); XCTAssertEqual(p.fatigue, 34)
        let resumed = try await offseasonBatch(p, s, c)
        XCTAssertEqual(resumed.days, 30); XCTAssertEqual(p.gameDate, "2026-10-26")
    }
    func testOffseasonSaveFailureFirstMiddleAndOpeningDayRollBackOnlyFailedDay() async throws {
        enum Failure: Error { case injected }
        let (container, p, s) = try offseasonFixture(), c = container.mainContext
        p.fatigue = 100; try c.save()
        for failAt in [1, 4] {
            let start = try GameDate(p.gameDate), revision = s.revision, beforeFatigue = p.fatigue
            var calls = 0
            do {
                _ = try await CalendarProgression.advanceOffseason(player: p, state: s, seasonYear: 2026, revision: revision, expectedDate: p.gameDate, in: c, save: { context in
                    calls += 1; if calls == failAt { throw Failure.injected }; try context.save()
                }); XCTFail("save failure")
            } catch let error as CalendarAdvanceFailure {
                XCTAssertEqual(error.summary.days, failAt - 1); XCTAssertEqual(error.summary.lastSavedDate, start.adding(days: failAt - 1).description)
                XCTAssertEqual(error.summary.fatigueAfter, max(0, beforeFatigue - (failAt - 1) * 22))
            }
            XCTAssertEqual(s.revision, revision + failAt - 1)
        }
        while p.gameDate < "2027-03-31" { _ = try await offseasonBatch(p, s, c) }
        let revision = s.revision
        do {
            _ = try await CalendarProgression.advanceOffseason(player: p, state: s, seasonYear: 2026, revision: revision, expectedDate: p.gameDate, confirmAnniversary: true, in: c, save: { _ in throw Failure.injected }); XCTFail("birthday failure")
        } catch {}
        XCTAssertEqual(p.gameDate, "2027-03-31"); XCTAssertEqual(try s.age(of: p), 16); XCTAssertEqual(s.revision, revision)
        _ = try await offseasonBatch(p, s, c, confirmed: true)
        XCTAssertEqual(p.gameDate, "2027-04-01"); XCTAssertEqual(try s.age(of: p), 17)
    }
    func testOffseasonUsesLegacyAnniversaryRatherThanUnconditionallyAgingAtOpening() async throws {
        let (container, p, s) = try offseasonFixture(), c = container.mainContext
        // Seed the pre-observation legacy fixture before assigning its original anniversary.
        for report in try c.fetch(FetchDescriptor<CareerScoutingReport>()) { c.delete(report) }
        // Represent a legacy save whose origin predates the new affiliation record.
        for row in try c.fetch(FetchDescriptor<CareerAffiliationRecord>()) { c.delete(row) }
        s.originDate = "2026-02-01"; p.gameDate = "2027-01-20"; try c.save()
        try CareerPathStore.addMissing(in:c)
        let plan = try XCTUnwrap(CareerSeasonStore.offseason(player: p, state: s, in: c))
        XCTAssertEqual(plan.seasonYear, 2026); XCTAssertEqual(plan.age, 16); XCTAssertEqual(plan.targetAge, 17)
        let stopped = try await offseasonBatch(p, s, c)
        XCTAssertEqual(stopped.days, 11); XCTAssertEqual(stopped.stop, .anniversary); XCTAssertEqual(p.gameDate, "2027-01-31")
        _ = try await offseasonBatch(p, s, c, confirmed: true)
        XCTAssertEqual(try s.age(of: p), 17)
        while p.gameDate < "2027-04-01" { _ = try await offseasonBatch(p, s, c) }
        XCTAssertEqual(try s.age(of: p), 17)
    }
    func testOffseasonLeapYearGraduationAndNoAutomaticHighSchoolOrProSeasonAtNineteen() async throws {
        let (container, p, s) = try offseasonFixture(year: 2028), c = container.mainContext
        while p.gameDate < "2029-03-31" { _ = try await offseasonBatch(p, s, c, year: 2028) }
        XCTAssertEqual(try s.age(of: p), 18)
        _ = try await offseasonBatch(p, s, c, year: 2028, confirmed: true)
        XCTAssertEqual(p.gameDate, "2029-04-01"); XCTAssertEqual(try s.age(of: p), 19)
        XCTAssertTrue(try s.fixtures(for: p, year: 2029).isEmpty)
        XCTAssertEqual(p.schoolID, "hs-ref-001"); XCTAssertEqual(SeasonSchedule.academicStatus(age: 19), "고교 졸업 · 진로준비")
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).count, 30)
        let leap = try OffseasonPlan.make(summary: CareerSeasonStore.load(player: p, state: s, year: 2028, in: c), origin: GameDate(s.originDate), startAge: p.startAge, today: GameDate("2029-02-28"))
        XCTAssertEqual(leap.remainingDays, 32)
        // The preceding 2027 offseason includes February29,2028.
        let league2027 = try league(on: "2028-03-31", year: 2027)
        let leapPlan = try OffseasonPlan.make(summary: CareerSeasonSummary(league: league2027, totals: PersonalSeasonTotals()), origin: GameDate("2026-04-01"), startAge: 16, today: GameDate("2028-02-28"))
        XCTAssertEqual(leapPlan.remainingDays, 33)
    }
    func testOffseasonDiskPartialAcrossNewYearReloadPreservesRecordsAndOtherRole() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("offseason.store")
        var savedID: UUID!, oldTotals: CareerSeasonSummary!, oldPayloads: [String: Data] = [:]
        do {
            let container = try CareerStore.makeContainer(url: url), c = container.mainContext
            var draft = PlayerDraft(); draft.schoolID = "hs-ref-001"; draft.role = .pitcher; draft.name = "OffPitch"
            let p = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: c)
            draft.role = .batter; draft.name = "OffBatter"; _ = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: c)
            let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == p.id })
            _ = try finishSeason(player: p, state: s, in: c); try CalendarProgression.advanceDay(player: p, state: s, revision: s.revision, in: c)
            savedID = p.id; oldTotals = try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c)
            oldPayloads = Dictionary(uniqueKeysWithValues: try c.fetch(FetchDescriptor<CareerMatchRecord>()).map { ($0.key, $0.payload) })
            for _ in 0..<4 { _ = try await offseasonBatch(p, s, c) }
            XCTAssertEqual(p.gameDate, "2027-01-21")
        }
        let reopened = try CareerStore.makeContainer(url: url), c = reopened.mainContext
        let players = try c.fetch(FetchDescriptor<CareerPlayer>()), p = try XCTUnwrap(players.first { $0.id == savedID })
        let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == p.id })
        XCTAssertEqual(p.gameDate, "2027-01-21"); XCTAssertEqual(try CareerSeasonStore.offseason(player: p, state: s, in: c)?.seasonYear, 2026)
        while p.gameDate < "2027-03-31" { _ = try await offseasonBatch(p, s, c) }
        _ = try await offseasonBatch(p, s, c, confirmed: true)
        XCTAssertEqual(try CareerSeasonStore.load(player: p, state: s, year: 2026, in: c), oldTotals)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: try c.fetch(FetchDescriptor<CareerMatchRecord>()).map { ($0.key, $0.payload) }), oldPayloads)
        XCTAssertEqual(players.first { $0.id != p.id }?.gameDate, "2026-04-01")
    }
    func testOffseasonCannotSkipAnUnfinishedMatchFromAnotherDate() async throws {
        let (container, p, s) = try offseasonFixture(), c = container.mainContext
        let originalDate = p.gameDate
        p.gameDate = "2027-04-01"; s.actionDate = p.gameDate; try c.save()
        _ = try CareerMatchStore.start(player: p, state: s, in: c)
        p.gameDate = originalDate; s.actionDate = nil; try c.save()
        do { _ = try await offseasonBatch(p, s, c); XCTFail("future pending match") } catch {}
        XCTAssertEqual(p.gameDate, originalDate)
    }

}

extension CareerCalendarTests {
    func testCareerPathAgeRoutesDoNotCreateAdmissions() throws {
        XCTAssertEqual(CareerAffiliation.stage(age:18),.school)
        XCTAssertEqual(CareerAffiliation.stage(age:19),.preparation)
        XCTAssertEqual(CareerAffiliation.stage(age:20),.unsigned)
        XCTAssertTrue(CareerRoute.routes(age:19)[0].status.contains("20세"))
        for age in [20,23] { XCTAssertTrue(CareerRoute.routes(age:age)[0].status.contains("심사 대기")) }
        XCTAssertTrue(CareerRoute.routes(age:24)[1].status.contains("종료"))
    }
    func testCareerPathGraduationAndAdultTransitionAreAtomicAndDoNotChangePlayerValues() throws {
        let (container,player,state) = try fixture(date:"2029-03-31")
        let c = container.mainContext
        let school = player.schoolID, speed = player.speed, pitches = player.pitches.sorted {$0.code < $1.code}.map(\.mastery)
        state.actionDate = player.gameDate; try c.save()
        try CalendarProgression.advanceDay(player:player,state:state,revision:state.revision,confirmAnniversary:true,in:c)
        let row = try XCTUnwrap(CareerPathStore.record(player:player,calendar:state,in:c))
        XCTAssertEqual(try row.snapshot(player:player,calendar:state).entries.map(\.stage),[.school,.preparation])
        player.gameDate = "2030-03-31";state.actionDate = player.gameDate;try c.save()
        enum Failure: Error { case disk }
        let payload = row.payload, revision = state.revision, fatigue = player.fatigue
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:player,state:state,revision:revision,confirmAnniversary:true,in:c,save:{_ in throw Failure.disk}))
        XCTAssertEqual(player.gameDate,"2030-03-31");XCTAssertEqual(row.payload,payload);XCTAssertEqual(state.revision,revision);XCTAssertEqual(player.fatigue,fatigue)
        try CalendarProgression.advanceDay(player:player,state:state,revision:revision,confirmAnniversary:true,in:c)
        XCTAssertEqual(try row.snapshot(player:player,calendar:state).entries.map(\.stage),[.school,.preparation,.unsigned])
        XCTAssertEqual(player.schoolID,school);XCTAssertEqual(player.speed,speed);XCTAssertEqual(player.pitches.sorted {$0.code < $1.code}.map(\.mastery),pitches)
        let frozen = row.payload;try CareerPathStore.addMissing(in:c);XCTAssertEqual(row.payload,frozen)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:player,state:state,revision:revision,automaticRest:true,in:c))
    }
    func testCareerPathBatchStopsBeforeGraduation() async throws {
        let (container,player,state) = try fixture(date:"2029-03-30")
        let result = try await CalendarProgression.advanceOffDays(player:player,state:state,in:container.mainContext)
        XCTAssertEqual(result.stop,.anniversary);XCTAssertEqual(player.gameDate,"2029-03-31")
        XCTAssertEqual(try CareerPathStore.record(player:player,calendar:state,in:container.mainContext)?.snapshot(player:player,calendar:state).current.stage,.school)
    }
    func testCareerPathV8MigrationKeepsCurrentSaveAndDoesNotInventHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url = dir.appendingPathComponent("career-path.store"),schools = try SchoolCatalog.load()
        let id:UUID = try autoreleasepool {
            let schema = Schema(versionedSchema:CareerSchemaV8.self)
            let c = try ModelContainer(for:schema,configurations:[ModelConfiguration("Career",schema:schema,url:url,cloudKitDatabase:.none)])
            c.mainContext.autosaveEnabled = false
            var draft = PlayerDraft();draft.name = "진로이전";draft.schoolID = schools[0].id;draft.role = .pitcher
            let p = CareerPlayer(draft:draft,school:schools[0]);let calendar = CareerCalendarState(player:p,schools:schools,legacySave:false)
            p.gameDate = "2030-04-01";p.fatigue = 61;p.speed = 63.125;calendar.revision = 7;calendar.actionDate = p.gameDate
            c.mainContext.insert(p);c.mainContext.insert(calendar);try c.mainContext.save();return p.id
        }
        var payload = ""
        do {
            let migrated = try CareerStore.makeContainer(url:url)
            let c = migrated.mainContext
            let player = try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first)
            let calendar = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertEqual(player.id,id);XCTAssertEqual(player.speed,63.125);XCTAssertEqual(player.fatigue,61)
            XCTAssertEqual(calendar.revision,7);XCTAssertEqual(calendar.actionDate,"2030-04-01");XCTAssertEqual(player.pitches.count,4)
            let row = try XCTUnwrap(CareerPathStore.record(player:player,calendar:calendar,in:c));let history = try row.snapshot(player:player,calendar:calendar)
            XCTAssertEqual(history.source,"legacy-v1");XCTAssertEqual(history.entries.count,1);XCTAssertEqual(history.current.stage,.unsigned)
            XCTAssertEqual(history.current.since,"2030-04-01");payload = row.payload
        }
        let reopened = try CareerStore.makeContainer(url:url)
        XCTAssertEqual(try reopened.mainContext.fetch(FetchDescriptor<CareerAffiliationRecord>()).first?.payload,payload)
    }
    func testCareerPathCorruptionIsNotReset() throws {
        let (container,player,state) = try fixture()
        let c = container.mainContext,row = try XCTUnwrap(CareerPathStore.record(player:player,calendar:state,in:container.mainContext))
        row.payload = "broken";try c.save()
        XCTAssertThrowsError(try CareerPathStore.addMissing(in:c));XCTAssertEqual(row.payload,"broken")
    }
}

extension CareerCalendarTests {
    func testCareerPathV8MigrationPreservesBothPendingMatchesAndCompletionOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url = dir.appendingPathComponent("pending-career.store"),schools = try SchoolCatalog.load()
        let original:[UUID:Data] = try autoreleasepool {
            let schema = Schema(versionedSchema:CareerSchemaV8.self)
            let old = try ModelContainer(for:schema,configurations:[ModelConfiguration("Career",schema:schema,url:url,cloudKitDatabase:.none)])
            let c = old.mainContext;c.autosaveEnabled = false
            var values:[UUID:Data] = [:]
            for role in PlayerRole.allCases {
                var draft = PlayerDraft();draft.name = role == .batter ? "이어타자":"이어투수";draft.role = role;draft.schoolID = schools[0].id
                let historical = CareerSchemaV1.Player(draft: draft, school: schools[0])
                let projection = CareerPlayer(draft: draft, school: schools[0])
                projection.id = historical.id
                let state = CareerCalendarState(player: projection, schools: schools, legacySave: false)
                let fixture = try XCTUnwrap(state.fixtures(for: projection, year: 2026).first {
                    $0.date.description == historical.gameDate
                })
                XCTAssertTrue(fixture.isAppearance(for: role))
                state.actionDate = historical.gameDate
                let mastery = Dictionary(uniqueKeysWithValues: historical.pitches.map { ($0.code, $0.mastery) })
                var match = CareerMatch(random: 42, isHome: fixture.homeID == historical.schoolID,
                    role: role.rawValue, appearance: true, contact: historical.contact, power: historical.power,
                    discipline: historical.discipline, mastery: mastery)
                match.settle()
                try match.advance(role == .batter ? .watch : .pitch, pitchCode: role == .pitcher ? "four-seam" : nil)
                let record = try CareerMatchRecord(player: projection, fixture: fixture, match: match)
                record.revision = 1
                c.insert(historical)
                c.insert(state)
                c.insert(record)
                try c.save()
                values[historical.id] = record.payload
            }
            return values
        }
        let migrated = try CareerStore.makeContainer(url:url),c = migrated.mainContext
        for p in try c.fetch(FetchDescriptor<CareerPlayer>()) {
            let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == p.id })
            let r = try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first { $0.playerID == p.id })
            XCTAssertEqual(r.payload,original[p.id]);XCTAssertFalse(r.completed)
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,original[p.id])
            XCTAssertEqual(try CareerPathStore.record(player:p,calendar:s,in:c)?.snapshot(player:p,calendar:s).entries.count,1)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            let payload = r.payload, fatigue = p.fatigue, revision = s.revision
            XCTAssertTrue(r.completed)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
        }
    }
}

extension CareerCalendarTests {
    private func evaluationFixture(date:String = "2030-06-30",role:PlayerRole = .pitcher) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let (container,p,s) = try fixture(role:role),c = container.mainContext
        p.gameDate = "2029-04-01";try CareerPathStore.synchronize(player:p,calendar:s,in:c)
        p.gameDate = date;try CareerPathStore.synchronize(player:p,calendar:s,in:c);try c.save()
        return (container,p,s)
    }
    func testContractWindowBoundariesAndRouteEligibility() throws {
        for month in [4,7,11] {
            for day in [1,14] {XCTAssertEqual(ContractEvaluationWindow.containing(try GameDate(String(format:"2030-%02d-%02d",month,day)))?.month,month)}
            XCTAssertNil(ContractEvaluationWindow.containing(try GameDate(String(format:"2030-%02d-15",month))))
        }
        let april = ContractEvaluationWindow(year:2030,month:4),july = ContractEvaluationWindow(year:2030,month:7)
        XCTAssertTrue(april.routes(age:19,affiliation:.preparation).isEmpty)
        XCTAssertEqual(april.routes(age:20,affiliation:.unsigned),["국내 신인","대학 입단"])
        XCTAssertEqual(july.routes(age:23,affiliation:.unsigned),["국내 신인"])
        XCTAssertEqual(april.routes(age:24,affiliation:.unsigned),["국내 전력/검증 테스트"])
        XCTAssertTrue(ContractEvaluationWindow(year:2030,month:11).routes(age:25,affiliation:.unsigned).isEmpty)
    }
    func testContractEvaluationFreezesCurrentInputsSeparatelyFrom28DayReportsBothRoles() throws {
        for role in PlayerRole.allCases {
            let (container,p,s) = try evaluationFixture(date:"2030-04-01",role:role),c = container.mainContext
            let reports = try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload)
            XCTAssertTrue(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c));try c.save()
            let row = try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),payload = row.payload
            let saved = try row.snapshot(player:p,calendar:s)
            XCTAssertEqual(saved.routes,["국내 신인","대학 입단"]);XCTAssertEqual(saved.observation.role,role)
            p.contact += 1;p.speed += 1;try c.save()
            XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
            XCTAssertEqual(row.payload,payload)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),reports)
            XCTAssertNotNil(saved.selection);XCTAssertTrue(saved.pending.contains(where:{$0.contains("같은 창 최초 자료로 고정")}))
        }
    }
    func testContractEvaluationBulkStopsAtArrivalAndConfirmationDoesNotConsumeDay() async throws {
        let (container,p,s) = try evaluationFixture(),c = container.mainContext
        let before = p.fatigue,result = try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
        XCTAssertEqual(result.days,1);XCTAssertEqual(result.stop,.evaluation);XCTAssertEqual(p.gameDate,"2030-07-01")
        XCTAssertEqual(p.fatigue,max(0,before-22))
        let row = try XCTUnwrap(ContractEvaluationStore.unread(player:p,calendar:s,in:c)),frozen = row.payload
        XCTAssertEqual(try row.snapshot(player:p,calendar:s).routes,["국내 신인"])
        let zero = try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
        XCTAssertEqual(zero.days,0);XCTAssertEqual(zero.stop,.evaluation)
        let date = p.gameDate,fatigue = p.fatigue,revision = s.revision
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,in:c))
        try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:row.key,date:date,revision:revision,in:c)
        XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision);XCTAssertEqual(row.payload,frozen)
        try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,in:c)
        XCTAssertEqual(p.gameDate,"2030-07-02");XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).count,1)
    }
    func testContractEvaluationArrivalSaveFailureRollsBackLedgerDateAndRecovery() throws {
        let (container,p,s) = try evaluationFixture(),c = container.mainContext
        let date = p.gameDate,fatigue = p.fatigue,revision = s.revision
        enum Failure:Error {case disk}
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,in:c,save:{_ in throw Failure.disk}))
        XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
        XCTAssertTrue(try ContractEvaluationStore.records(player:p,calendar:s,in:c).isEmpty)
        try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,in:c)
        XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).count,1)
    }
    func testContractEvaluationAcknowledgeFailureAndStaleInputDoNotUnlock() throws {
        let (container,p,s) = try evaluationFixture(date:"2030-04-02"),c = container.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let row = try XCTUnwrap(ContractEvaluationStore.unread(player:p,calendar:s,in:c)),payload = row.payload
        enum Failure:Error {case disk}
        XCTAssertThrowsError(try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:row.key,date:p.gameDate,revision:s.revision,in:c,save:{_ in throw Failure.disk}))
        XCTAssertFalse(row.acknowledged);XCTAssertEqual(row.payload,payload)
        XCTAssertThrowsError(try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:row.key,date:p.gameDate,revision:s.revision+1,in:c))
        try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:row.key,date:p.gameDate,revision:s.revision,in:c)
        try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:row.key,date:p.gameDate,revision:s.revision,in:c,save:{_ in XCTFail("duplicate acknowledgement saved")})
    }
    func testContractEvaluationMissedWindowsAndNovemberDoNotInventProfessionalReviews() throws {
        let (container,p,s) = try evaluationFixture(date:"2030-04-15"),c = container.mainContext
        XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
        p.gameDate = "2030-11-01";try c.save()
        XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
        XCTAssertTrue(try ContractEvaluationStore.records(player:p,calendar:s,in:c).isEmpty)
    }
    func testContractEvaluationFirstEligibleBirthdayInsideWindow() throws {
        let (container,p,s) = try fixture(),c = container.mainContext
        for row in try c.fetch(FetchDescriptor<CareerAffiliationRecord>()) {c.delete(row)}
        s.originDate = "2026-04-10";p.gameDate = "2030-04-09";try c.save();try CareerPathStore.addMissing(in:c)
        XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,confirmAnniversary:true,in:c)
        let row = try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        XCTAssertEqual(try row.snapshot(player:p,calendar:s).evaluatedDate,"2030-04-10")
    }
    func testContractEvaluationV9DiskMigrationPreservesPendingMatchesAndFreezesOnlyCurrentWindow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url = dir.appendingPathComponent("evaluation.store"),schools = try SchoolCatalog.load()
        let payloads:[UUID:Data] = try autoreleasepool {
            let schema = Schema(versionedSchema:CareerSchemaV9.self)
            let old = try ModelContainer(for:schema,configurations:[ModelConfiguration("Career",schema:schema,url:url,cloudKitDatabase:.none)]),c = old.mainContext
            c.autosaveEnabled = false;var result:[UUID:Data] = [:]
            for role in PlayerRole.allCases {
                var draft = PlayerDraft();draft.name = "평가이전";draft.role = role;draft.schoolID = schools[0].id
                let p = try CareerStore.create(draft,schools:schools,in:c)
                let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == p.id})
                try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let r = try CareerMatchStore.start(player:p,state:s,in:c)
                try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:role == .batter ? .watch:.pitch,pitchCode:role == .pitcher ? "four-seam":nil,in:c)
                result[p.id] = r.payload
            }
            return result
        }
        let new = try CareerStore.makeContainer(url:url),c = new.mainContext
        for p in try c.fetch(FetchDescriptor<CareerPlayer>()) {
            let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == p.id})
            let r = try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first {$0.playerID == p.id})
            XCTAssertEqual(r.payload,payloads[p.id]);XCTAssertTrue(try ContractEvaluationStore.records(player:p,calendar:s,in:c).isEmpty)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            let frozen = r.payload,fatigue = p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
            XCTAssertEqual(r.payload,frozen);XCTAssertEqual(p.fatigue,fatigue)
        }
    }
    func testContractEvaluationCorruptionIsNotReplaced() throws {
        let (container,p,s) = try evaluationFixture(date:"2030-07-10"),c = container.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let row = try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        row.payload = Data("broken".utf8);try c.save()
        XCTAssertThrowsError(try ContractEvaluationStore.registerCurrent(in:c));XCTAssertEqual(row.payload,Data("broken".utf8))
    }
}

extension CareerCalendarTests {
    func testContractEvaluationV9AdultImportReopenAndNextYearKeepOriginalWindowBytes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url = dir.appendingPathComponent("adult-window.store"),schools = try SchoolCatalog.load()
        try autoreleasepool {
            let schema = Schema(versionedSchema:CareerSchemaV9.self)
            let old = try ModelContainer(for:schema,configurations:[ModelConfiguration("Career",schema:schema,url:url,cloudKitDatabase:.none)]),c = old.mainContext
            c.autosaveEnabled = false
            var draft = PlayerDraft();draft.name = "창이전";draft.schoolID = schools[0].id
            let p = try CareerStore.create(draft,schools:schools,in:c)
            let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            p.gameDate = "2029-04-01";try CareerPathStore.synchronize(player:p,calendar:s,in:c)
            p.gameDate = "2030-07-10";try CareerPathStore.synchronize(player:p,calendar:s,in:c);try c.save()
        }
        var frozen = Data()
        do {
            let store = try CareerStore.makeContainer(url:url),c = store.mainContext
            let p = try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let row = try XCTUnwrap(ContractEvaluationStore.unread(player:p,calendar:s,in:c));frozen = row.payload
            XCTAssertEqual(try row.snapshot(player:p,calendar:s).evaluatedDate,"2030-07-10")
            try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:row.key,date:p.gameDate,revision:s.revision,in:c)
            p.contact += 1;try c.save()
        }
        let store = try CareerStore.makeContainer(url:url),c = store.mainContext
        let p = try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        let previous = try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        XCTAssertEqual(previous.payload,frozen);XCTAssertTrue(previous.acknowledged)
        p.gameDate = "2031-04-01";try c.save()
        XCTAssertTrue(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c));try c.save()
        XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).count,2)
        XCTAssertEqual(previous.payload,frozen)
    }
    func testContractEvaluationBulkPartialFailureKeepsOnlyCommittedDatesAndCanRetry() async throws {
        let (store,p,s) = try evaluationFixture(date:"2030-06-29"),c = store.mainContext
        enum Failure:Error {case disk}
        do {
            _ = try await CalendarProgression.advanceOffDays(player:p,state:s,in:c,save:{c in
                if p.gameDate == "2030-07-01" {throw Failure.disk};try c.save()
            });XCTFail("expected injected save failure")
        } catch let error as CalendarAdvanceFailure {
            XCTAssertEqual(error.summary.days,1);XCTAssertEqual(error.summary.lastSavedDate,"2030-06-30")
        }
        XCTAssertTrue(try ContractEvaluationStore.records(player:p,calendar:s,in:c).isEmpty)
        let retry = try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
        XCTAssertEqual(retry.days,1);XCTAssertEqual(retry.stop,.evaluation)
        XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).count,1)
    }
}


extension CareerCalendarTests {
    private func selectionSeason(_ role:PlayerRole,modeSplit:Bool=false,count:Int?=nil,legacyURL:URL?=nil,legacyVersion:Int=10) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let store:ModelContainer
        if let legacyURL, legacyVersion == 15 {store=try CareerStore.makeContainer(url:legacyURL)}
        else if let legacyURL {
            let type:any VersionedSchema.Type
            if legacyVersion == 12 {type=CareerSchemaV12.self} else if legacyVersion == 11 {type=CareerSchemaV11.self} else {type=CareerSchemaV10.self}
            let schema=Schema(versionedSchema:type)
            store=try ModelContainer(for:schema,configurations:[ModelConfiguration("Career",schema:schema,url:legacyURL,cloudKitDatabase:.none)])
            store.mainContext.autosaveEnabled=false
        } else {store=try CareerStore.makeContainer(inMemory:true)}
        let c=store.mainContext
        var draft=PlayerDraft();draft.name="선발선수";draft.role=role;draft.schoolID="hs-ref-001"
        let p=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c,currentLeagueRules:false)
        let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        p.gameDate="2029-04-01";try CareerPathStore.synchronize(player:p,calendar:s,in:c)
        p.gameDate="2030-04-01";try CareerPathStore.synchronize(player:p,calendar:s,in:c);try c.save()
        let fixtures=try s.fixtures(for:p,year:2028).filter {$0.isAppearance(for:role)}
        for (index,fixture) in fixtures.prefix(count ?? (role == .batter ? 12:6)).enumerated() {
            p.gameDate=fixture.date.description
            var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? p.positionRaw:"P",
                values:PlayerArchetype.initial(for:role).values,seed:UInt64(700+index),home:fixture.homeID == p.schoolID,tracked:true)
            try ScoutingReferenceSimulation.run(&match,mode:modeSplit && index%2 == 1 ? .direct:.automatic)
            let row=try CareerMatchRecord(player:p,fixture:fixture,match:match);row.completed=true;row.rulesVersion="native-match-v2";c.insert(row)
        }
        p.gameDate="2030-04-01";p.contact=80;p.power=80;p.discipline=80;p.defense=80
        let abilities=try XCTUnwrap(PlayerAbilityStore.profile(playerID:p.id,in:c));try abilities.grow(.mental,to:80)
        if role == .pitcher {
            for kind in [TrainingKind.velocity,.control,.stuff,.stamina] {try abilities.grow(kind,to:80)}
            for pitch in p.pitches {pitch.mastery=80}
        }
        try c.save();return (store,p,s)
    }
    func testDomesticSelectionGraduationSourceAndBothRoutesUseEntryCriteria() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try selectionSeason(role),c=store.mainContext
            let matchBytes=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            try ContractEvaluationStore.registerCurrent(in:c)
            let row=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
            let value=try row.snapshot(player:p,calendar:s),selection=try XCTUnwrap(value.selection)
            XCTAssertEqual(value.version,2);XCTAssertEqual(selection.sample?.kind,"졸업 고교 공식시즌")
            XCTAssertTrue(value.observation.groups.isEmpty,"730일 졸업 예외와365일 관찰을 혼합하지 않는다")
            XCTAssertEqual(Set(selection.results.filter(\.selected).map(\.route)),Set([.rookie,.college]))
            XCTAssertEqual(selection.results.filter(\.selected).count,2)
            XCTAssertTrue(selection.results.allSatisfy {$0.c == DomesticSelection.minimum($0.role,route:$0.route)})
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matchBytes)
            let bytes=row.payload;p.contact=99;try c.save();try ContractEvaluationStore.registerCurrent(in:c)
            XCTAssertEqual(row.payload,bytes);XCTAssertFalse(c.hasChanges)
        }
    }
    func testDomesticSelectionMissingSamplesNeverInventAdmission() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try evaluationFixture(date:"2030-04-01",role:role),c=store.mainContext
            try ContractEvaluationStore.registerCurrent(in:c)
            let selection=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first?.snapshot(player:p,calendar:s).selection)
            XCTAssertNil(selection.sample);XCTAssertTrue(selection.results.allSatisfy {!$0.selected && $0.reasons.contains(where:{$0.contains("표본")})})
            XCTAssertTrue(selection.picks.allSatisfy {$0.candidateID.hasPrefix("npc/")})
        }
    }
    func testDomesticSelectionSourceCannotCombineModesAndAge21CannotUseGraduationException() throws {
        let (store,p,s)=try selectionSeason(.batter,modeSplit:true,count:10),c=store.mainContext
        let live=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        let selected=try ContractEvaluationStore.graduationSample(player:p,calendar:s,observation:live,in:c)
        XCTAssertNil(selected,"직접/자동 각5경기를 합쳐40PA를 충족하지 않는다")
        p.gameDate="2031-04-01";try c.save()
        let age21=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        XCTAssertEqual(age21.age,21);XCTAssertNil(try ContractEvaluationStore.graduationSample(player:p,calendar:s,observation:age21,in:c))
    }
    func testDomesticSelectionJulyCarriesAprilNPCSeatsAndBudgetWithoutReselection() throws {
        let (store,p,s)=try selectionSeason(.pitcher),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let april=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),bytes=april.payload
        let a=try XCTUnwrap(april.snapshot(player:p,calendar:s).selection)
        try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:april.key,date:p.gameDate,revision:s.revision,in:c)
        p.gameDate="2030-07-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        let july=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first?.snapshot(player:p,calendar:s).selection)
        XCTAssertEqual(july.carried,a.picks.filter {$0.seatID.hasPrefix("rookie/") && $0.candidateID.hasPrefix("npc/")})
        XCTAssertFalse(july.carried.contains {$0.candidateID.hasPrefix("player/")})
        XCTAssertTrue(july.results.allSatisfy {$0.route == .rookie})
        XCTAssertEqual(Set(july.picks.map(\.seatID)).count,july.picks.count)
        for club in Set(july.seats.filter {$0.route == .rookie}.map(\.name)) {
            let seats=july.seats.filter {$0.route == .rookie && $0.name == club}
            let picks=july.picks.filter {pick in seats.contains {$0.id == pick.seatID}}
            XCTAssertLessThanOrEqual(picks.count,3);XCTAssertLessThanOrEqual(picks.reduce(0){$0+$1.cost},seats[0].budget)
        }
        XCTAssertEqual(april.payload,bytes)
    }
    func testDomesticSelectionFieldThresholdsDifferFromProAndCollege() throws {
        let (store,p,s)=try evaluationFixture(date:"2030-04-01",role:.batter),c=store.mainContext
        var observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        // Real initial primary mastery60 and defense <70 must not inherit the pro70 gate.
        XCTAssertEqual(observation.positionMastery,60)
        XCTAssertTrue(DomesticSelection.fieldCondition("field",route:.college,observation:observation).isEmpty)
        if p.defense >= 50 {XCTAssertTrue(DomesticSelection.fieldCondition("field",route:.rookie,observation:observation).isEmpty)}
        observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        XCTAssertEqual(DomesticSelection.minimum("field",route:.rookie),50)
        XCTAssertEqual(DomesticSelection.minimum("field",route:.college),45)
        XCTAssertEqual(DomesticSelection.cost(0),100);XCTAssertEqual(DomesticSelection.cost(5),130);XCTAssertEqual(DomesticSelection.cost(100),200)
    }
    func testDomesticSelectionBudgetCompetitionAndTieOrder() throws {
        let (store,p,s)=try selectionSeason(.pitcher),c=store.mainContext
        let observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        let sample=try XCTUnwrap(ContractEvaluationStore.graduationSample(player:p,calendar:s,observation:observation,in:c))
        let h=try XCTUnwrap(observation.grades[0].score),f=h-52+sample.comparison.correction
        let seat=DomesticSelectionSeat(id:"rookie/test/1",name:"검증 구단",route:.rookie,order:0,roles:["starter"],budget:99)
        let budget=DomesticSelection.simulate(observation:observation,seats:[seat],candidates:[],carried:[],sample:sample,sampleReason:"")
        XCTAssertFalse(budget.results[0].selected);XCTAssertTrue(budget.results[0].reasons.contains {$0.contains("예산 부족")})
        let funded=DomesticSelectionSeat(id:seat.id,name:seat.name,route:.rookie,order:0,roles:seat.roles,budget:500)
        let npc=DomesticSelectionCandidate(id:"npc/first",role:"starter",h:h,p:sample.comparison.correction)
        let tied=DomesticSelection.simulate(observation:observation,seats:[funded],candidates:[npc],carried:[],sample:sample,sampleReason:"")
        XCTAssertEqual(tied.picks[0].candidateID,"npc/first");XCTAssertEqual(tied.picks[0].f,ScoutingContractFit.round(f));XCTAssertTrue(tied.results[0].reasons.contains {$0.contains("경쟁 탈락")})
        let none=DomesticSelection.simulate(observation:observation,seats:[funded],candidates:[],carried:tied.picks,sample:sample,sampleReason:"")
        XCTAssertFalse(none.results[0].selected);XCTAssertEqual(none.results[0].availableSeats,0)
    }
    func testDomesticSelectionOldV1PayloadIsNotRejudgedAndMalformedDecisionIsRejected() throws {
        let (store,p,s)=try evaluationFixture(date:"2030-04-01"),c=store.mainContext
        let observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        let old=ContractEvaluationSnapshot(rule:"contracts-window-v1",window:ContractEvaluationWindow(year:2030,month:4),evaluatedDate:p.gameDate,
            calendarRevision:s.revision,affiliation:CareerAffiliationEntry(stage:.unsigned,since:p.gameDate,schoolID:nil,schoolName:nil),routes:["국내 신인","대학 입단"],observation:observation,pending:["선발 심사 대기"])
        let row=try CareerContractEvaluation(playerID:p.id,snapshot:old);c.insert(row);try c.save();let bytes=row.payload
        try ContractEvaluationStore.registerCurrent(in:c);XCTAssertEqual(row.payload,bytes);XCTAssertNil(try row.snapshot(player:p,calendar:s).selection)
        p.gameDate="2030-07-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        let new=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),frozen=new.payload
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:frozen) as? [String:Any])
        var selection=try XCTUnwrap(json["selection"] as? [String:Any]);selection["picks"]=[];json["selection"]=selection
        new.payload=try JSONSerialization.data(withJSONObject:json);try c.save()
        XCTAssertThrowsError(try ContractEvaluationStore.registerCurrent(in:c));XCTAssertNotEqual(new.payload,frozen)
    }
}


extension CareerCalendarTests {
    func testDomesticSelectionExactSampleMinimumAndGraduation730DayBoundary() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try selectionSeason(role),c=store.mainContext
            let observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
            let old=try XCTUnwrap(ContractEvaluationStore.graduationSample(player:p,calendar:s,observation:observation,in:c))
            let ref=try XCTUnwrap(old.comparison.reference),date=try GameDate(p.gameDate),window=ContractEvaluationWindow(year:2030,month:4)
            func decision(n:Int,days:Int) -> DomesticSelection {
                var line=MatchLine(),perf=MatchScoutingPerformance.tracked
                if role == .batter {line.plateAppearances=n;line.atBats=n;line.hits=10;perf.singles=10;perf.inputs?.automatic=40}
                else {line.pitchingOuts=n;line.pitches=80;line.hitsAllowed=2;line.pitchingWalks=1;line.pitchingStrikeouts=5;perf.battersFaced=20;perf.inputs?.automatic=80}
                let totals=PersonalSeasonTotals(games:1,line:line),v=perf.contribution(line,role:role)!
                let comparison=ScoutingPerformanceComparison(id:ref.environment,totals:totals,performance:perf,reference:ref,value:v,
                    correction:ScoutingContractFit.correction(value:v,reference:ref.value!,n:perf.sample(line,role:role)),verified:true,reason:"경계 검증")
                let sample=DomesticSelectionSample(kind:"졸업 고교 공식시즌",endDate:date.adding(days:-days).description,comparison:comparison)
                let seed=p.id.uuidString+"/2030",seats=DomesticSelection.market(seed:seed),candidates=DomesticSelection.candidates(seed:seed,month:4)
                let result=DomesticSelection.simulate(observation:observation,seats:seats,candidates:candidates,carried:[],sample:sample,sampleReason:"")
                return DomesticSelection(rule:"domestic-selection-v1",seed:seed,priorMarket:"연간 신규 시장",sample:sample,sampleReason:"",seats:seats,candidates:candidates,carried:[],picks:result.picks,results:result.results)
            }
            let minimum=role == .batter ? 40:45
            XCTAssertNoThrow(try decision(n:minimum,days:730).validate(observation:observation,window:window))
            XCTAssertThrowsError(try decision(n:minimum-1,days:730).validate(observation:observation,window:window))
            XCTAssertThrowsError(try decision(n:minimum,days:731).validate(observation:observation,window:window))
        }
    }
    func testDomesticSelectionAnnualCatalogIsFixedAndDoesNotReuseProRoleMinimums() throws {
        let seed="career/2030",market=DomesticSelection.market(seed:seed)
        XCTAssertEqual(market,DomesticSelection.market(seed:seed))
        XCTAssertEqual(market.filter {$0.route == .rookie}.count,18)
        XCTAssertEqual(market.filter {$0.route == .college}.count,24)
        for route in DomesticSelectionRoute.allCases {
            for name in Set(market.filter {$0.route == route}.map(\.name)) {
                let rows=market.filter {$0.name == name}
                XCTAssertEqual(rows.count,route == .rookie ? 3:4)
                if route == .college {XCTAssertEqual(Set(rows.flatMap(\.roles)),Set(DomesticSelection.roles))}
            }
        }
        XCTAssertEqual(DomesticSelection.candidates(seed:seed,month:4),DomesticSelection.candidates(seed:seed,month:4))
        XCTAssertNotEqual(DomesticSelection.candidates(seed:seed,month:4),DomesticSelection.candidates(seed:seed,month:7))
        XCTAssertEqual(DomesticSelection.minimum("starter",route:.rookie),52)
        XCTAssertEqual(DomesticSelection.minimum("starter",route:.college),47)
    }
}


extension CareerCalendarTests {
    func testDomesticOffersIssueExactlyOnceFromBothRoleSelectionsAndFreezeTerms() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try selectionSeason(role),c=store.mainContext
            let date=p.gameDate,fatigue=p.fatigue,revision=s.revision
            try ContractEvaluationStore.registerCurrent(in:c)
            let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),raw=evaluation.payload
            let row=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first),bytes=row.payload
            let packet=try row.snapshot(evaluation:evaluation,player:p,calendar:s),snapshot=try evaluation.snapshot(player:p,calendar:s)
            XCTAssertEqual(packet.offers.count,2);XCTAssertEqual(Set(packet.offers.map(\.route)),Set([.rookie,.college]))
            for offer in packet.offers {
                let result=try XCTUnwrap(snapshot.selection?.results.first {$0.id == offer.resultID})
                XCTAssertTrue(result.selected);XCTAssertEqual(offer.economicIndex,result.cost);XCTAssertEqual(offer.f,result.f)
                XCTAssertEqual(offer.expiresDate,"2030-04-07");XCTAssertEqual(offer.issuedDate,date)
            }
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
            p.contact=99;try c.save()
            try ContractEvaluationStore.registerCurrent(in:c)
            XCTAssertFalse(try ContractOfferStore.insertCurrent(player:p,calendar:s,in:c))
            try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:evaluation.key,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(row.payload,bytes);XCTAssertEqual(evaluation.payload,raw)
            XCTAssertFalse(c.hasChanges)
        }
    }
    func testDomesticOffersInclusiveSevenDaysAndWindowEndHaveNoWallClockDependency() throws {
        let (store,p,s)=try selectionSeason(.pitcher),c=store.mainContext
        p.gameDate="2030-04-12";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        let row=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first)
        let packet=try row.snapshot(evaluation:evaluation,player:p,calendar:s),bytes=row.payload
        for offer in packet.offers {
            XCTAssertEqual(offer.expiresDate,"2030-04-14")
            XCTAssertFalse(try offer.isExpired(on:GameDate("2030-04-14")))
            XCTAssertTrue(try offer.isExpired(on:GameDate("2030-04-15")))
        }
        p.gameDate="2030-04-15";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        XCTAssertEqual(row.payload,bytes);XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).count,1)
        XCTAssertThrowsError(try DomesticOfferPacket.make(evaluation:evaluation.snapshot(player:p,calendar:s),key:evaluation.key,on:GameDate("2030-04-15")))
    }
    func testDomesticOffersNoSelectionPersistsEmptyReasonsAndCannotRerollAfterGrowth() throws {
        let (store,p,s)=try evaluationFixture(date:"2030-04-01",role:.batter),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        let row=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first),bytes=row.payload
        let packet=try row.snapshot(evaluation:evaluation,player:p,calendar:s)
        XCTAssertTrue(packet.offers.isEmpty);XCTAssertTrue(packet.emptyReasons.contains {$0.contains("표본")})
        p.contact=100;p.power=100;p.discipline=100;try c.save()
        try ContractEvaluationStore.registerCurrent(in:c);XCTAssertEqual(row.payload,bytes)
    }
    func testDomesticOffersNewEvaluationAndIssuanceRollbackTogetherWithDateAndFatigue() throws {
        let (store,p,s)=try evaluationFixture(),c=store.mainContext,date=p.gameDate,fatigue=p.fatigue
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
        XCTAssertTrue(try ContractEvaluationStore.records(player:p,calendar:s,in:c).isEmpty)
        XCTAssertTrue(try ContractOfferStore.records(player:p,calendar:s,in:c).isEmpty)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
        XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).count,1)
    }
    func testDomesticOffersSaveFailureDoesNotLeaveAnIssuedPacketAndRetryIsSingle() throws {
        let (store,p,s)=try selectionSeason(.batter),c=store.mainContext
        XCTAssertThrowsError(try ContractEvaluationStore.registerCurrent(in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertTrue(try ContractEvaluationStore.records(player:p,calendar:s,in:c).isEmpty)
        XCTAssertTrue(try ContractOfferStore.records(player:p,calendar:s,in:c).isEmpty)
        try ContractEvaluationStore.registerCurrent(in:c)
        XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).count,1)
        try ContractEvaluationStore.registerCurrent(in:c);XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).count,1)
    }
    func testDomesticOffersCorruptionAndOrphanAreErrorsAndNeverReplaced() throws {
        let (store,p,s)=try selectionSeason(.pitcher),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let row=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first),bytes=row.payload
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
        var offers=try XCTUnwrap(json["offers"] as? [[String:Any]]);offers[0]["economicIndex"]=1;json["offers"]=offers
        row.payload=try JSONSerialization.data(withJSONObject:json);try c.save();let corrupt=row.payload
        XCTAssertThrowsError(try ContractEvaluationStore.registerCurrent(in:c));XCTAssertEqual(row.payload,corrupt)
        row.payload=bytes;row.key += "-orphan";try c.save()
        XCTAssertThrowsError(try ContractOfferStore.records(player:p,calendar:s,in:c))
    }
    func testDomesticOffersV10DiskMigrationIssuesOnlyActiveFrozenSelectionAndReopenPreservesBytes() throws {
        for active in [true,false] {
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
            let url=dir.appendingPathComponent("offer-migration.store")
            var evaluationBytes=Data(),matchBytes:[String:Data]=[:],playerID=UUID()
            let original=try autoreleasepool {try v163WriteV10OfferMigrationFixture(at:url,active:active)}
            evaluationBytes=original.evaluation;matchBytes=original.matches;playerID=original.playerID
            var issuedBytes:Data?
            try autoreleasepool {
                let store=try CareerStore.makeContainer(url:url),c=store.mainContext
                let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
                XCTAssertEqual(p.id,playerID)
                let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
                XCTAssertEqual(evaluation.payload,evaluationBytes)
                XCTAssertEqual(Dictionary(uniqueKeysWithValues:try c.fetch(FetchDescriptor<CareerMatchRecord>()).map {($0.key,$0.payload)}),matchBytes)
                let rows=try ContractOfferStore.records(player:p,calendar:s,in:c)
                XCTAssertEqual(rows.count,active ? 1:0)
                if let row=rows.first {
                    issuedBytes=row.payload
                    let packet=try row.snapshot(evaluation:evaluation,player:p,calendar:s)
                    XCTAssertEqual(packet.issuedDate,"2030-04-12");XCTAssertEqual(packet.offers.count,2)
                }
            }
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).first?.payload,issuedBytes)
        }
    }
    func testDomesticOffersOldV1EvaluationDoesNotProduceOffersAndJulyCollegeIsNotInvented() throws {
        let (store,p,s)=try selectionSeason(.batter),c=store.mainContext
        let observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        let old=ContractEvaluationSnapshot(rule:"contracts-window-v1",window:ContractEvaluationWindow(year:2030,month:4),evaluatedDate:p.gameDate,
            calendarRevision:s.revision,affiliation:CareerAffiliationEntry(stage:.unsigned,since:p.gameDate,schoolID:nil,schoolName:nil),routes:["국내 신인","대학 입단"],observation:observation,pending:["당시 미기록"])
        let evaluation=try CareerContractEvaluation(playerID:p.id,snapshot:old);c.insert(evaluation);try c.save();let bytes=evaluation.payload
        try ContractEvaluationStore.registerCurrent(in:c);XCTAssertTrue(try ContractOfferStore.records(player:p,calendar:s,in:c).isEmpty)
        p.gameDate="2030-07-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        let july=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),row=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first)
        XCTAssertTrue(try row.snapshot(evaluation:july,player:p,calendar:s).offers.allSatisfy {$0.route == .rookie})
        XCTAssertEqual(evaluation.payload,bytes)
    }
}


extension CareerCalendarTests {
    private func acceptance(_ role:PlayerRole,legacyURL:URL?=nil,legacyVersion:Int=12) throws -> (ModelContainer,CareerPlayer,CareerCalendarState,DomesticOfferPacket) {
        let (store,p,s)=try selectionSeason(role,legacyURL:legacyURL,legacyVersion:legacyVersion),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        let offer=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first)
        return (store,p,s,try offer.snapshot(evaluation:evaluation,player:p,calendar:s))
    }

    func testV168DomesticSigningBonusAndBudgetCommitOnlyOnce() throws {
        let (store, player, calendar, packet) = try acceptance(.pitcher), context = store.mainContext
        let offer = try XCTUnwrap(packet.offers.first { $0.route == .rookie })
        let amount = try XCTUnwrap(offer.signingBonusWon)
        let date = player.gameDate, revision = calendar.revision
        let offerBytes = try ContractOfferStore.records(player: player, calendar: calendar, in: context).map(\.payload)
        XCTAssertGreaterThan(amount, 0)
        XCTAssertNil(packet.offers.first { $0.route == .college }?.signingBonusWon)
        XCTAssertThrowsError(try ContractRegistrationStore.decide(player: player, calendar: calendar, offerID: offer.id,
            accept: true, date: date, revision: revision, in: context, save: { _ in throw MatchError.invalidRecord }))
        XCTAssertEqual(calendar.revision, revision)
        XCTAssertEqual(try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context).balanceWon, 0)
        try ContractRegistrationStore.decide(player: player, calendar: calendar, offerID: offer.id,
            accept: true, date: date, revision: revision, in: context)
        try ContractRegistrationStore.decide(player: player, calendar: calendar, offerID: offer.id,
            accept: true, date: date, revision: revision, in: context, save: { _ in XCTFail("Duplicate acceptance wrote again") })
        let paid = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context)
        XCTAssertEqual(paid.transactions, [.init(id: offer.id, name: offer.name, date: date, amountWon: amount)])
        XCTAssertTrue(paid.pending.isEmpty)

        let allocationRevision = calendar.revision
        XCTAssertThrowsError(try ContractRegistrationStore.allocateFunds(player: player, calendar: calendar, date: date,
            revision: allocationRevision, trainingWon: amount, livingWon: 1, in: context))
        XCTAssertThrowsError(try ContractRegistrationStore.allocateFunds(player: player, calendar: calendar, date: date,
            revision: allocationRevision, trainingWon: 10_000, livingWon: 20_000, in: context,
            save: { _ in throw MatchError.invalidRecord }))
        XCTAssertEqual(calendar.revision, allocationRevision)
        XCTAssertEqual(try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context), paid)
        try ContractRegistrationStore.allocateFunds(player: player, calendar: calendar, date: date,
            revision: allocationRevision, trainingWon: 10_000, livingWon: 20_000, in: context)
        let assigned = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context)
        XCTAssertEqual(assigned.balanceWon, amount)
        XCTAssertEqual(assigned.unallocatedWon, amount - 30_000)
        XCTAssertEqual(try ContractOfferStore.records(player: player, calendar: calendar, in: context).map(\.payload), offerBytes)
        XCTAssertEqual(try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context).version, 2)
    }

    func testV168LegacyAndDeclinedDomesticOffersCreateNoBonusEntry() throws {
        for legacy in [false, true] {
            let (store, player, calendar, packet) = try acceptance(.batter), context = store.mainContext
            let row = try XCTUnwrap(ContractOfferStore.records(player: player, calendar: calendar, in: context).first)
            let evaluation = try XCTUnwrap(ContractEvaluationStore.records(player: player, calendar: calendar, in: context).first)
            if legacy {
                let old = try DomesticOfferPacket.make(evaluation: evaluation.snapshot(player: player, calendar: calendar),
                                                       key: row.key, on: GameDate(player.gameDate)).limited(to: packet.horizon)
                row.payload = try JSONEncoder().encode(old)
                try context.save()
            }
            let bytes = row.payload
            let offer = try XCTUnwrap(row.snapshot(evaluation: evaluation, player: player, calendar: calendar).offers.first { $0.route == .rookie })
            XCTAssertEqual(offer.signingBonusWon == nil, legacy)
            if !legacy {
                let offerDay = player.gameDate
                player.gameDate = try GameDate(offer.expiresDate).adding(days: 1).description
                try context.save()
                XCTAssertThrowsError(try ContractRegistrationStore.decide(player: player, calendar: calendar, offerID: offer.id,
                    accept: true, date: player.gameDate, revision: calendar.revision, in: context))
                XCTAssertNil(try ContractRegistrationStore.row(player: player, in: context))
                player.gameDate = offerDay
                try context.save()
            }
            try ContractRegistrationStore.decide(player: player, calendar: calendar, offerID: offer.id,
                accept: legacy, date: player.gameDate, revision: calendar.revision, in: context)
            let funds = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context)
            XCTAssertTrue(funds.transactions.isEmpty)
            XCTAssertTrue(funds.pending.isEmpty)
            XCTAssertEqual(row.payload, bytes)
        }
    }

    func testV168NewScoutingForecastIsFrozenAndEarlierReportStaysUnpriced() throws {
        let (store, player, calendar) = try fixture(role: .batter)
        let context = store.mainContext
        let row = try XCTUnwrap(ScoutingObservationStore.reports(player: player, calendar: calendar, in: context).first)
        var old = try row.snapshot()
        old.signingBonusForecasts = nil
        row.payload = try JSONEncoder().encode(old)
        try context.save()
        let legacyBytes = row.payload
        try ScoutingObservationStore.ensureCurrent(player: player, calendar: calendar, in: context)
        XCTAssertEqual(row.payload, legacyBytes)
        XCTAssertNil(try row.snapshot().signingBonusForecasts)

        player.gameDate = old.nextDate
        try context.save()
        try ScoutingObservationStore.ensureCurrent(player: player, calendar: calendar, in: context)
        let newest = try XCTUnwrap(ScoutingObservationStore.reports(player: player, calendar: calendar, in: context).first)
        let report = try newest.snapshot(), bytes = newest.payload
        let quotes = try XCTUnwrap(report.signingBonusForecasts)
        XCTAssertGreaterThan(Set(quotes.map(\.clubID)).count, 1)
        XCTAssertGreaterThan(Set(quotes.map(\.lowerWon)).count, 1)
        XCTAssertTrue(quotes.allSatisfy { $0.lowerWon > 0 && $0.upperWon >= $0.lowerWon })
        player.contact = 90
        try context.save()
        try ScoutingObservationStore.ensureCurrent(player: player, calendar: calendar, in: context)
        XCTAssertEqual(newest.payload, bytes)
        XCTAssertEqual(row.payload, legacyBytes)
        var malformed = report
        malformed.signingBonusForecasts = []
        XCTAssertThrowsError(try malformed.validate())
    }

    func testV168CollegeTransitionDefersBonusUntilActualEffectiveMembership() throws {
        let (store, player, calendar) = try collegeProFixture(.pitcher), context = store.mainContext
        let offer = try collegeProOffer(player, calendar, context)
        let entry = try XCTUnwrap(offer.collegeEntry)
        let amount = try XCTUnwrap(offer.signingBonusWon)
        try ContractRegistrationStore.decide(player: player, calendar: calendar, offerID: offer.id,
            accept: true, date: player.gameDate, revision: calendar.revision, in: context)
        let reserved = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context)
        XCTAssertEqual(reserved.balanceWon, 0)
        XCTAssertEqual(reserved.pending, [.init(id: offer.id, name: offer.name, date: entry.effectiveDate, amountWon: amount)])
        XCTAssertEqual(try calendar.registration(for: player)?.route, .college)
        player.gameDate = try GameDate(entry.effectiveDate).adding(days: -1).description
        try context.save()
        try CalendarProgression.advanceDay(player: player, state: calendar, revision: calendar.revision,
            automaticRest: true, confirmAnniversary: true, in: context)
        XCTAssertEqual(try calendar.registration(for: player)?.offerID, offer.id)
        XCTAssertEqual(try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context).balanceWon, amount)
    }
    func testContractAcceptanceBothRolesAndRoutesAtomicallyRegisterAndCloseOtherOffer() throws {
        for role in PlayerRole.allCases {for route in DomesticSelectionRoute.allCases {
            let (store,p,s,packet)=try acceptance(role),c=store.mainContext,offer=try XCTUnwrap(packet.offers.first {$0.route == route})
            let date=p.gameDate,fatigue=p.fatigue,revision=s.revision,school=p.schoolID
            let evalBytes=try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload)
            let offerBytes=try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload)
            let records=Dictionary(uniqueKeysWithValues:try c.fetch(FetchDescriptor<CareerMatchRecord>()).map {($0.key,$0.payload)})
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:revision,in:c)
            let value=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),member=try XCTUnwrap(value.current(on:GameDate(date)))
            XCTAssertEqual(value.decisions.filter {$0.kind == .accepted}.count,1);XCTAssertEqual(value.decisions.filter {$0.kind == .closed}.count,1)
            XCTAssertEqual(member.route,route);XCTAssertEqual(member.since,date);XCTAssertEqual(p.schoolID,school)
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision+1)
            XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload),evalBytes)
            XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload),offerBytes)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues:try c.fetch(FetchDescriptor<CareerMatchRecord>()).map {($0.key,$0.payload)}),records)
            let bytes=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:revision,in:c,save:{_ in XCTFail("duplicate save")})
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,bytes)
            let other=try XCTUnwrap(packet.offers.first {$0.id != offer.id})
            XCTAssertThrowsError(try ContractRegistrationStore.decide(player:p,calendar:s,offerID:other.id,accept:true,date:date,revision:s.revision,in:c))
            let plan=try s.competition(for:p,year:2030)
            XCTAssertEqual(plan.fixtures.count,90);XCTAssertEqual(try s.fixtures(for:p,year:2030).count,30)
            XCTAssertEqual(try s.competition(for:p,year:2028).teamID,school)
            XCTAssertTrue(try ContractEvaluationStore.unread(player:p,calendar:s,in:c) == nil)
            try ContractEvaluationStore.registerCurrent(in:c);XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).count,1)
        }}
    }
    func testContractRejectionKeepsOtherOfferAndNoAffiliationOrRecoveryReward() throws {
        let (store,p,s,packet)=try acceptance(.batter),c=store.mainContext,revision=s.revision,fatigue=p.fatigue
        for offer in packet.offers {
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:false,date:p.gameDate,revision:s.revision,in:c)
        }
        let journal=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        XCTAssertTrue(journal.memberships.isEmpty);XCTAssertEqual(journal.decisions.filter {$0.kind == .rejected}.count,2)
        XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision+2);XCTAssertTrue(try s.fixtures(for:p,year:2030).isEmpty)
        try ContractEvaluationStore.registerCurrent(in:c);XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).count,1)
    }
    func testContractAcceptSaveFailureRollsBackDecisionRegistrationAckAndRevision() throws {
        let (store,p,s,packet)=try acceptance(.pitcher),c=store.mainContext,revision=s.revision,fatigue=p.fatigue
        let offer=packet.offers[0]
        XCTAssertThrowsError(try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertNil(try ContractRegistrationStore.row(player:p,in:c));XCTAssertEqual(s.revision,revision);XCTAssertEqual(p.fatigue,fatigue)
        XCTAssertNotNil(try ContractEvaluationStore.unread(player:p,calendar:s,in:c));XCTAssertTrue(try s.fixtures(for:p,year:2030).isEmpty)
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision,in:c)
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).memberships.count,1)
    }
    func testContractRejectThenAcceptPreservesRejectedDecisionAndFailedSecondSave() throws {
        let (store,p,s,packet)=try acceptance(.batter),c=store.mainContext
        let first=packet.offers[0],second=packet.offers[1]
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:first.id,accept:false,date:p.gameDate,revision:s.revision,in:c)
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),bytes=row.payload,revision=s.revision
        XCTAssertThrowsError(try ContractRegistrationStore.decide(player:p,calendar:s,offerID:second.id,accept:true,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(row.payload,bytes);XCTAssertEqual(s.revision,revision)
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:second.id,accept:true,date:p.gameDate,revision:revision,in:c)
        let journal=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        XCTAssertEqual(journal.decisions.first {$0.offerID == first.id}?.kind,.rejected)
        XCTAssertEqual(journal.memberships.first?.route,.college)
    }
    func testContractDecisionRejectsStaleExpiredAndPendingTrainingOrMatch() throws {
        let (store,p,s,packet)=try acceptance(.batter),c=store.mainContext,offer=packet.offers[0]
        XCTAssertThrowsError(try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision+1,in:c))
        let training=try CareerTrainingStore.start(player:p,state:s,kind:.contact,in:c),trainingBytes=training.payload
        XCTAssertThrowsError(try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c))
        XCTAssertEqual(training.payload,trainingBytes);XCTAssertNil(try ContractRegistrationStore.row(player:p,in:c))
        c.delete(training);try c.save()
        let oldDate=p.gameDate,fixture=try XCTUnwrap(s.fixtures(for:p,year:2028).first)
        p.gameDate=fixture.date.description
        let match=ScoutingReferenceSimulation.fixture(role:.batter,position:p.positionRaw,values:PlayerArchetype.initial(for:.batter).values,seed:19,home:fixture.homeID == p.schoolID)
        let record=try CareerMatchRecord(player:p,fixture:fixture,match:match);c.insert(record);p.gameDate=oldDate;try c.save();let bytes=record.payload
        XCTAssertThrowsError(try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c))
        XCTAssertEqual(record.payload,bytes);c.delete(record);p.gameDate="2030-04-08";try c.save()
        XCTAssertThrowsError(try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c))
        XCTAssertNil(try ContractRegistrationStore.row(player:p,in:c))
    }
    func testRegisteredAdultMatchResumeFailureAndResultXPApplyOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,packet)=try acceptance(role),c=store.mainContext
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:packet.offers[0].id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let record=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertEqual(try record.snapshot().competition,"domestic-development")
            let npc=try XCTUnwrap(record.snapshot().npcFielders)
            XCTAssertEqual(npc.competition,"domestic-development");XCTAssertEqual(npc.year,2030)
            XCTAssertTrue((60...72).contains(npc.home.strength))
            XCTAssertTrue(try record.snapshot().scoutingEnvironment?.hasPrefix("domestic-development/") == true)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:role == .batter ? .watch:.pitch,pitchCode:role == .pitcher ? p.pitches[0].code:nil,in:c)
            let bytes=record.payload,revision=record.revision
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,bytes)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:record,revision:revision,input:.automatic,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(record.payload,bytes);XCTAssertFalse(record.completed)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:revision,input:.automatic,in:c)
            let completed=record.payload,fatigue=p.fatigue
            XCTAssertTrue(record.completed)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c))
            XCTAssertEqual(record.payload,completed);XCTAssertEqual(p.fatigue,fatigue)
            let league=try AnnualLeagueStore.load(player:p,state:s,year:2030,in:c)
            XCTAssertEqual(league.results.count,1);XCTAssertFalse(league.results[0].automatic)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            XCTAssertEqual(p.gameDate,"2030-04-02");XCTAssertEqual(try s.registration(for:p)?.level,"domestic-development")
            XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:2030,in:c).totals.games,1)
        }
    }
    func testCollegeAndDomesticTermsGraduationAndRetainedRightsAreSeparate() throws {
        for route in DomesticSelectionRoute.allCases {
            let (store,p,s,packet)=try acceptance(.batter),c=store.mainContext,offer=try XCTUnwrap(packet.offers.first {$0.route == route})
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            let member=try XCTUnwrap(s.registration(for:p))
            XCTAssertEqual(member.economicEnd,"2031-03-31")
            XCTAssertTrue(try member.contains(GameDate("2031-04-01")))
            if route == .college {XCTAssertEqual(member.enrollmentEnd,"2034-03-31");XCTAssertFalse(try member.contains(GameDate("2034-04-01")))}
            else {XCTAssertNil(member.enrollmentEnd);XCTAssertTrue(try member.contains(GameDate("2040-04-01")))}
            p.gameDate="2030-07-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
            XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).count,1,"등록 선수를 무소속으로 재심사하지 않는다")
        }
    }
    func testMidseasonRegistrationOnlySchedulesFuturePersonalGamesAndSeparatesLeagueTeams() throws {
        let (store,p,s)=try selectionSeason(.pitcher),c=store.mainContext
        p.gameDate="2030-04-12";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),row=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first)
        let offer=try XCTUnwrap(row.snapshot(evaluation:evaluation,player:p,calendar:s).offers.first)
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        let fixtures=try s.fixtures(for:p,year:2030)
        XCTAssertFalse(fixtures.isEmpty);XCTAssertTrue(fixtures.allSatisfy {$0.date >= (try! GameDate("2030-04-12"))})
        let league=try AnnualLeagueStore.load(player:p,state:s,year:2030,in:c)
        XCTAssertEqual(league.fixtures.count,90);XCTAssertEqual(league.standings.count,6)
        XCTAssertTrue(league.results.allSatisfy(\.automatic));XCTAssertTrue(league.standings.allSatisfy {$0.id.hasPrefix("dev-")})
        XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:2030,in:c).totals.games,0)
    }
    func testRegistrationCorruptionStopsScheduleAndDoesNotResetJournal() throws {
        let (store,p,s,packet)=try acceptance(.pitcher),c=store.mainContext
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:packet.offers[0].id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c));row.payload=Data("broken".utf8);try c.save()
        XCTAssertThrowsError(try s.fixtures(for:p,year:2030));XCTAssertNotNil(CalendarScheduleStatus(player:p,state:s).errorMessage)
        XCTAssertThrowsError(try ContractEvaluationStore.registerCurrent(in:c));XCTAssertEqual(row.payload,Data("broken".utf8))
    }
}


extension CareerCalendarTests {
    func testV11DiskMigrationRegistrationReopenKeepsOriginalRecordsAndTerms() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("registration.store")
        var originals:[Data]=[],offerBytes:[Data]=[],school="",journalBytes=Data()
        try autoreleasepool {
            let (store,p,s)=try selectionSeason(.pitcher,legacyURL:url,legacyVersion:11),c=store.mainContext
            try ContractEvaluationStore.registerCurrent(in:c)
            originals=try c.fetch(FetchDescriptor<CareerMatchRecord>()).sorted {$0.key < $1.key}.map(\.payload)
            offerBytes=try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload);school=p.schoolID
        }
        try autoreleasepool {
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertNil(try ContractRegistrationStore.row(player:p,in:c))
            let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),offerRow=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first)
            let offer=try XCTUnwrap(offerRow.snapshot(evaluation:evaluation,player:p,calendar:s).offers.first {$0.route == .college})
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            journalBytes=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        XCTAssertEqual(p.schoolID,school);XCTAssertEqual(try s.registration(for:p)?.route,.college)
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,journalBytes)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).sorted {$0.key < $1.key}.map(\.payload),originals)
        XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload),offerBytes)
        XCTAssertEqual(try s.fixtures(for:p,year:2030).count,30)
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let record=try CareerMatchStore.start(player:p,state:s,in:c)
        XCTAssertEqual(try record.snapshot().competition,"college")
        let npc=try XCTUnwrap(record.snapshot().npcFielders)
        XCTAssertEqual(npc.competition,"college");XCTAssertEqual(npc.year,2030)
        XCTAssertTrue((54...66).contains(npc.home.strength))
        try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c)
        XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:2030,in:c).totals.games,1)
    }
}

extension CareerCalendarTests {
    private func renewalFixture(_ role:PlayerRole,games:Bool=true,legacyURL:URL?=nil,legacyVersion:Int=12) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let (store,p,s,packet)=try acceptance(role,legacyURL:legacyURL,legacyVersion:legacyVersion),c=store.mainContext
        let offer=try XCTUnwrap(packet.offers.first {$0.route == .rookie})
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        let member=try XCTUnwrap(s.registration(for:p))
        // Find a fictional annual budget that can fund a strong player's offer; no persisted evaluations are rerolled.
        var year=2030
        for candidate in 2030...2040 {
            p.gameDate="\(candidate)-11-01";try c.save()
            let observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
            let window=ContractEvaluationWindow(year:candidate,month:11)
            let review=try DomesticRenewalReview.make(observation:observation,member:member,roleID:offer.roleID,key:CareerContractEvaluation.key(p.id,window.id),window:window)
            if review.budget >= 200 {year=candidate;break}
        }
        if games {
            for (index,fixture) in try s.fixtures(for:p,year:year).filter({$0.isAppearance(for:role)}).enumerated() {
                p.gameDate=fixture.date.description
                var values=PlayerInitialValues(contact:80,power:80,discipline:80,speed:60,defense:80,arm:65)
                values.velocity=80;values.control=80;values.stuff=80;values.stamina=80
                var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? p.positionRaw:"P",values:values,seed:UInt64(5200+index),home:fixture.homeID == member.teamID,tracked:true)
                match.competition="domestic-development";try match.advance(.automatic)
                let row=try CareerMatchRecord(player:p,fixture:fixture,match:match);row.completed=true;row.rulesVersion="native-match-v2";c.insert(row)
            }
        }
        p.gameDate="\(year)-11-01";try c.save();return (store,p,s)
    }
    func testDomesticRenewalNovemberIssuesFrozenOfferBothRolesWithoutChangingContractOrRecords() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try renewalFixture(role),c=store.mainContext
            let date=p.gameDate,fatigue=p.fatigue,revision=s.revision,registration=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            let matches=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            let reports=try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload)
            let oldOffers=try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload)
            try ContractEvaluationStore.registerCurrent(in:c)
            let row=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),value=try row.snapshot(player:p,calendar:s)
            XCTAssertEqual(value.version,3);XCTAssertNil(value.selection);XCTAssertEqual(value.routes,["국내 육성팀 재계약"])
            let review=try XCTUnwrap(value.renewal),offer=try XCTUnwrap(review.offer)
            XCTAssertEqual(review.p,0);XCTAssertTrue(review.sampleID?.hasPrefix("domestic-development/") == true)
            XCTAssertTrue(review.reasons.isEmpty);XCTAssertEqual(offer.issuedDate,date)
            XCTAssertEqual(offer.expiresDate,try GameDate(date).adding(days:6).description)
            XCTAssertEqual(offer.years,1);XCTAssertLessThanOrEqual(offer.economicIndex,review.budget)
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,registration)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matches)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),reports)
            XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload),oldOffers)
            let payload=row.payload
            p.contact=99;try c.save()
            try ContractEvaluationStore.registerCurrent(in:c,save:{_ in XCTFail("same window changed")})
            try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:row.key,date:date,revision:s.revision,in:c)
            try ContractEvaluationStore.registerCurrent(in:c,save:{_ in XCTFail("acknowledged window changed")})
            XCTAssertEqual(row.payload,payload);XCTAssertEqual(try s.registration(for:p)?.economicEnd,review.membership.economicEnd)
        }
    }
    func testDomesticRenewalNoSampleDoesNotUseGraduationStatsAndNoOfferKeepsRights() throws {
        let (store,p,s)=try renewalFixture(.batter,games:false),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let review=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first?.snapshot(player:p,calendar:s).renewal)
        XCTAssertNil(review.offer);XCTAssertNil(review.sampleID);XCTAssertEqual(review.sampleCount,0)
        XCTAssertTrue(review.reasons.contains {$0.contains("40타석")});XCTAssertNotNil(try s.registration(for:p))
        let status=try CareerContractStatus(XCTUnwrap(s.registration(for:p)),on:GameDate("2040-11-01"))
        XCTAssertTrue(status.economicExpired);XCTAssertTrue(status.rightsLabel.contains("자동 FA 아님"))
    }
    func testDomesticRenewalOnlyNovemberAndRookieMembershipCanBeEvaluated() throws {
        for route in DomesticSelectionRoute.allCases {
            let (store,p,s,packet)=try acceptance(.pitcher),c=store.mainContext
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:XCTUnwrap(packet.offers.first {$0.route == route}).id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            p.gameDate="2030-07-01";try c.save();XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
            p.gameDate="2030-11-15";try c.save();XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
            p.gameDate="2031-04-01";try c.save();XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
            if route == .college {p.gameDate="2031-11-01";try c.save();XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))}
        }
    }
    func testDomesticRenewalSaveFailureRollsBackEvaluationAndRetryIssuesExactlyOnce() throws {
        let (store,p,s)=try renewalFixture(.pitcher),c=store.mainContext
        let registration=try ContractRegistrationStore.row(player:p,in:c)?.payload,date=p.gameDate,fatigue=p.fatigue
        XCTAssertThrowsError(try ContractEvaluationStore.registerCurrent(in:c,save:{_ in throw CocoaError(.fileWriteUnknown)}))
        XCTAssertNil(try ContractEvaluationStore.records(player:p,calendar:s,in:c).first {$0.key.hasSuffix("-11")})
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,registration)
        XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
        try ContractEvaluationStore.registerCurrent(in:c)
        XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).filter {$0.key.hasSuffix("-11")}.count,1)
        try ContractEvaluationStore.registerCurrent(in:c,save:{_ in XCTFail("duplicate")})
    }
    func testDomesticRenewalBulkStopsAtNovemberAndAcknowledgementDoesNotRenew() async throws {
        let (store,p,s)=try renewalFixture(.batter),c=store.mainContext
        p.gameDate=try GameDate(p.gameDate).adding(days:-2).description;try c.save()
        let original=try ContractRegistrationStore.row(player:p,in:c)?.payload
        let result=try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
        XCTAssertEqual(result.days,2);XCTAssertTrue(p.gameDate.hasSuffix("11-01"))
        let row=try XCTUnwrap(ContractEvaluationStore.unread(player:p,calendar:s,in:c))
        XCTAssertNotNil(try row.snapshot(player:p,calendar:s).renewal)
        let date=p.gameDate,fatigue=p.fatigue,rev=s.revision
        try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:row.key,date:date,revision:rev,in:c)
        XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,rev)
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,original)
    }
    func testDomesticRenewalLateWindowExpiryCorruptionAndOldPayloadPreservation() throws {
        let (store,p,s)=try renewalFixture(.batter),c=store.mainContext
        let bytes=try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload)
        p.gameDate=try GameDate(p.gameDate).adding(days:11).description;try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        let row=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),value=try row.snapshot(player:p,calendar:s)
        XCTAssertEqual(value.renewal?.offer?.expiresDate,try GameDate(p.gameDate).adding(days:2).description)
        for data in bytes {XCTAssertTrue(try ContractEvaluationStore.records(player:p,calendar:s,in:c).contains {$0.payload == data})}
        let good=row.payload
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:good) as? [String:Any])
        var renewal=try XCTUnwrap(json["renewal"] as? [String:Any]);renewal["p"]=4;json["renewal"]=renewal
        row.payload=try JSONSerialization.data(withJSONObject:json);try c.save()
        XCTAssertThrowsError(try ContractEvaluationStore.registerCurrent(in:c))
        XCTAssertNotEqual(row.payload,good)
    }
}

extension CareerCalendarTests {
    func testDomesticRenewalV12DiskReopenPreservesRegistrationOldEvaluationsAndOfferTerms() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".sqlite")
        defer {for suffix in ["","-wal","-shm"] {try? FileManager.default.removeItem(atPath:url.path+suffix)}}
        var original:[Data]=[],registration=Data(),frozen=Data(),offer:DomesticRenewalOffer?
        do {
            let (store,p,s)=try renewalFixture(.pitcher,legacyURL:url),c=store.mainContext
            original=try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload)
            registration=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            try ContractEvaluationStore.registerCurrent(in:c)
            let row=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
            frozen=row.payload;offer=try XCTUnwrap(row.snapshot(player:p,calendar:s).renewal?.offer)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        try ContractEvaluationStore.registerCurrent(in:c,save:{_ in XCTFail("reopen changed frozen review")})
        let rows=try ContractEvaluationStore.records(player:p,calendar:s,in:c)
        XCTAssertEqual(rows.first?.payload,frozen);XCTAssertEqual(try rows.first?.snapshot(player:p,calendar:s).renewal?.offer,offer)
        XCTAssertTrue(original.allSatisfy {bytes in rows.contains {$0.payload == bytes}})
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,registration)
        XCTAssertEqual(try s.fixtures(for:p,year:GameDate(p.gameDate).year).count,30)
    }
    func testDomesticRenewalPoorAbilityFailsDespiteEnoughGamesAndKeepsCurrentContract() throws {
        let (store,p,s)=try renewalFixture(.batter),c=store.mainContext
        p.contact=5;p.power=5;p.discipline=5;p.defense=5;p.speed=5;p.arm=5
        let profile=try XCTUnwrap(PlayerAbilityStore.profile(playerID:p.id,in:c));try profile.grow(.mental,to:5);try c.save()
        let registration=try ContractRegistrationStore.row(player:p,in:c)?.payload
        try ContractEvaluationStore.registerCurrent(in:c)
        let review=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first?.snapshot(player:p,calendar:s).renewal)
        XCTAssertNotNil(review.totals);XCTAssertNil(review.offer);XCTAssertTrue(review.reasons.contains {$0.contains("기준 미달")})
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,registration)
    }
    func testContractEconomicExpiryRetainsRightsAndCollegeHasNoProfessionalRights() throws {
        for route in DomesticSelectionRoute.allCases {
            let (store,p,s,packet)=try acceptance(.pitcher),c=store.mainContext
            let offer=try XCTUnwrap(packet.offers.first {$0.route == route})
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            let member=try XCTUnwrap(s.registration(for:p)),end=try GameDate(member.economicEnd)
            XCTAssertFalse(try CareerContractStatus(member,on:end).economicExpired)
            let later=try CareerContractStatus(member,on:end.adding(days:1))
            XCTAssertTrue(later.economicExpired)
            XCTAssertTrue(later.rightsLabel.contains(route == .rookie ? "보유권리 유지":"보유권리 없음"))
            XCTAssertEqual(try CareerContractStatus(member,on:GameDate("2030-11-14")).nextReview,route == .rookie ? "2030-11-01":nil)
            XCTAssertEqual(try CareerContractStatus(member,on:GameDate("2030-11-15")).nextReview,route == .rookie ? "2031-11-01":nil)
        }
    }
}

extension CareerCalendarTests {
    func testRenewalAcceptanceBothRolesPreservesOriginalsAndAppliesOnlyEffectiveEconomics() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try renewalFixture(role),c=store.mainContext
            try ContractEvaluationStore.registerCurrent(in:c)
            let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
            let offer=try XCTUnwrap(evaluation.snapshot(player:p,calendar:s).renewal?.offer)
            let old=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            let date=p.gameDate,fatigue=p.fatigue,action=s.actionDate,revision=s.revision
            let matches=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),frozen=evaluation.payload
            try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:date,revision:revision,in:c)
            let updated=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(updated.memberships,old.memberships);XCTAssertEqual(updated.decisions,old.decisions)
            XCTAssertEqual(updated.renewals?.count,1);XCTAssertEqual(updated.revision,old.revision+1)
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.actionDate,action)
            XCTAssertEqual(s.revision,revision+1);XCTAssertTrue(evaluation.acknowledged);XCTAssertEqual(evaluation.payload,frozen)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matches)
            let applied=try XCTUnwrap(updated.current(on:GameDate(offer.effectiveDate)))
            XCTAssertEqual(applied.economicEnd,offer.economicEnd);XCTAssertEqual(applied.economicIndex,offer.economicIndex)
            XCTAssertEqual(applied.economicStart,offer.effectiveDate);XCTAssertEqual(applied.teamID,old.memberships.last?.teamID)
            XCTAssertEqual(applied.since,old.memberships.last?.since)
            XCTAssertEqual(try updated.current(on:GameDate(offer.effectiveDate).adding(days:-1)),old.memberships.last)
            try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:date,revision:revision,in:c,save:{_ in XCTFail("duplicate save")})
            XCTAssertEqual(s.revision,revision+1)
            try ContractEvaluationStore.registerCurrent(in:c,save:{_ in XCTFail("same window re-evaluation")})
            p.gameDate="\(try GameDate(date).year+1)-11-01";try c.save()
            try ContractEvaluationStore.registerCurrent(in:c)
            let next=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first?.snapshot(player:p,calendar:s).renewal)
            XCTAssertEqual(next.membership.economicEnd,offer.economicEnd)
            XCTAssertEqual(next.membership.offerID,old.memberships.last?.offerID)
        }
    }
    func testRenewalAcceptanceSaveFailureRollsBackAndRetryPaysNoMatchReward() throws {
        let (store,p,s)=try renewalFixture(.pitcher),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        let offer=try XCTUnwrap(evaluation.snapshot(player:p,calendar:s).renewal?.offer)
        let original=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,revision=s.revision,ack=evaluation.acknowledged
        XCTAssertThrowsError(try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:p.gameDate,revision:revision,in:c,save:{_ in throw CalendarError.invalidGroup}))
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,original)
        XCTAssertEqual(s.revision,revision);XCTAssertEqual(evaluation.acknowledged,ack)
        try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:p.gameDate,revision:revision,in:c)
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).renewals?.count,1)
    }
    func testRenewalAcceptanceRejectsStaleExpiredAndUnsavedChanges() throws {
        let (store,p,s)=try renewalFixture(.batter),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let review=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first?.snapshot(player:p,calendar:s).renewal)
        let offer=try XCTUnwrap(review.offer),original=try ContractRegistrationStore.row(player:p,in:c)?.payload
        XCTAssertThrowsError(try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:p.gameDate,revision:s.revision+1,in:c))
        p.fatigue += 1
        XCTAssertThrowsError(try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:p.gameDate,revision:s.revision,in:c))
        c.rollback();p.gameDate=try GameDate(offer.expiresDate).adding(days:1).description;try c.save()
        XCTAssertThrowsError(try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:p.gameDate,revision:s.revision,in:c))
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,original)
    }
    func testRenewalAcceptanceDiskReopenAndCorruptTermsAreRejected() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".sqlite")
        defer {for suffix in ["","-wal","-shm"] {try? FileManager.default.removeItem(atPath:url.path+suffix)}}
        var payload=Data(),frozen=Data()
        do {
            let (store,p,s)=try renewalFixture(.batter,legacyURL:url),c=store.mainContext
            try ContractEvaluationStore.registerCurrent(in:c)
            let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
            let offer=try XCTUnwrap(evaluation.snapshot(player:p,calendar:s).renewal?.offer)
            try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:p.gameDate,revision:s.revision,in:c)
            payload=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload;frozen=evaluation.payload
            p.gameDate=offer.effectiveDate;try c.save()
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        let journal=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        XCTAssertEqual(journal.renewals?.count,1);XCTAssertNotNil(try s.registration(for:p)?.economicStart)
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,payload)
        XCTAssertTrue(try ContractEvaluationStore.records(player:p,calendar:s,in:c).contains {$0.payload == frozen})
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c))
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:row.payload) as? [String:Any])
        var renewals=try XCTUnwrap(json["renewals"] as? [[String:Any]]),terms=try XCTUnwrap(renewals[0]["terms"] as? [String:Any])
        terms["economicIndex"]=999;renewals[0]["terms"]=terms;json["renewals"]=renewals
        row.payload=try JSONSerialization.data(withJSONObject:json);try c.save()
        XCTAssertThrowsError(try ContractRegistrationStore.journal(player:p,calendar:s,in:c))
    }
}

extension CareerCalendarTests {
    func testRenewalAcceptanceBlocksPendingTrainingAndMatchWithoutMutatingThem() throws {
        let (store,p,s)=try renewalFixture(.batter),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let offer=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first?.snapshot(player:p,calendar:s).renewal?.offer)
        let training=try CareerTrainingStore.start(player:p,state:s,kind:.contact,in:c),trainingBytes=training.payload
        XCTAssertThrowsError(try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:p.gameDate,revision:s.revision,in:c))
        XCTAssertEqual(training.payload,trainingBytes);c.delete(training);try c.save()
        let date=p.gameDate,year=try GameDate(date).year+1
        let fixture=try XCTUnwrap(s.fixtures(for:p,year:year).first)
        p.gameDate=fixture.date.description
        let match=ScoutingReferenceSimulation.fixture(role:.batter,position:p.positionRaw,values:PlayerArchetype.initial(for:.batter).values,seed:19,home:fixture.homeID == (try s.registration(for:p)?.teamID))
        let row=try CareerMatchRecord(player:p,fixture:fixture,match:match);c.insert(row);p.gameDate=date;try c.save()
        let bytes=row.payload
        XCTAssertThrowsError(try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:date,revision:s.revision,in:c))
        XCTAssertEqual(row.payload,bytes);XCTAssertNil(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).renewals)
    }
}

extension CareerCalendarTests {
    private func releaseFixture(_ role:PlayerRole,games:Bool=true,url:URL?=nil,legacyVersion:Int=12) throws -> (ModelContainer,CareerPlayer,CareerCalendarState,String) {
        let (store,p,s,packet)=try acceptance(role,legacyURL:url,legacyVersion:legacyVersion),c=store.mainContext
        let offer=try XCTUnwrap(packet.offers.first {$0.route == .rookie})
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        let member=try XCTUnwrap(s.registration(for:p)),year=2035
        p.gameDate="2035-11-01";try c.save()
        if games {
            for (i,fixture) in try s.fixtures(for:p,year:year).filter({$0.isAppearance(for:role)}).enumerated() {
                p.gameDate=fixture.date.description
                var values=PlayerInitialValues(contact:80,power:80,discipline:80,speed:60,defense:80,arm:65)
                values.velocity=80;values.control=80;values.stuff=80;values.stamina=80
                var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? p.positionRaw:"P",values:values,seed:UInt64(8100+i),home:fixture.homeID == member.teamID,tracked:true)
                match.competition="domestic-development";try match.advance(.automatic)
                let row=try CareerMatchRecord(player:p,fixture:fixture,match:match);row.completed=true;row.rulesVersion="native-match-v2";c.insert(row)
            }
        }
        p.gameDate="2035-11-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        return (store,p,s,CareerContractEvaluation.key(p.id,"2035-11"))
    }
    func testRenewalRejectionIsFinalIdempotentAndDoesNotReleaseRights() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try renewalFixture(role),c=store.mainContext
            try ContractEvaluationStore.registerCurrent(in:c)
            let row=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),bytes=row.payload
            let offer=try XCTUnwrap(row.snapshot(player:p,calendar:s).renewal?.offer),member=try s.registration(for:p)
            let date=p.gameDate,fatigue=p.fatigue,revision=s.revision
            XCTAssertThrowsError(try ContractRegistrationStore.rejectRenewal(player:p,calendar:s,offerID:offer.id,date:date,revision:revision,in:c,save:{_ in throw CalendarError.invalidGroup}))
            XCTAssertNil(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).renewalRejections)
            try ContractRegistrationStore.rejectRenewal(player:p,calendar:s,offerID:offer.id,date:date,revision:revision,in:c)
            XCTAssertEqual(try s.registration(for:p),member);XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertEqual(row.payload,bytes);XCTAssertEqual(s.revision,revision+1)
            try ContractRegistrationStore.rejectRenewal(player:p,calendar:s,offerID:offer.id,date:date,revision:revision,in:c,save:{_ in XCTFail("duplicate rejection")})
            XCTAssertThrowsError(try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:date,revision:s.revision,in:c))
        }
    }
    func testReleaseBothRolesPreservesHistoryRecordsAndAllowsAdultReentryExactlyOnce() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,key)=try releaseFixture(role),c=store.mainContext
            let old=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            let matches=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            let evaluations=try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload)
            XCTAssertNotNil(try s.registration(for:p)) // Expired economics alone never releases.
            XCTAssertThrowsError(try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:p.gameDate,revision:s.revision,in:c))
            p.gameDate="2035-11-15";try c.save();let date=p.gameDate,fatigue=p.fatigue,action=s.actionDate,revision=s.revision
            XCTAssertTrue(try XCTUnwrap(ContractRegistrationStore.releaseCandidate(player:p,calendar:s,in:c)).eligible)
            try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:date,revision:revision,in:c)
            XCTAssertNil(try s.registration(for:p));XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.actionDate,action)
            let released=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(released.memberships,old.memberships);XCTAssertEqual(released.releases?.count,1)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matches)
            XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload),evaluations)
            XCTAssertEqual(try s.fixtures(for:p,year:2035).count,30);XCTAssertTrue(try s.fixtures(for:p,year:2036).isEmpty)
            _ = try CareerSeasonStore.load(player:p,state:s,year:2035,in:c)
            try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:date,revision:revision,in:c,save:{_ in XCTFail("duplicate release")})
            p.gameDate="2036-04-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
            let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
            let snapshot=try evaluation.snapshot(player:p,calendar:s)
            XCTAssertEqual(snapshot.version,5);XCTAssertGreaterThan(snapshot.observation.age,23)
            let packet=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first).snapshot(evaluation:evaluation,player:p,calendar:s)
            let offer=try XCTUnwrap(packet.offers.first);XCTAssertEqual(offer.reentry,true)
            let frozen=evaluation.payload
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).memberships.count,2)
            XCTAssertEqual(evaluation.payload,frozen);XCTAssertNotNil(try s.registration(for:p))
            XCTAssertEqual(try s.fixtures(for:p,year:2036).count,30)
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c,save:{_ in XCTFail("duplicate readmission")})
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let record=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c)
            let final=record.payload,after=p.fatigue
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,final)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c))
            XCTAssertEqual(record.payload,final);XCTAssertEqual(p.fatigue,after)
        }
    }
    func testReleaseNoOfferRollbackPendingLockAndRetryNoSample() throws {
        let (store,p,s,key)=try releaseFixture(.batter,games:false),c=store.mainContext
        p.gameDate="2035-11-15";try c.save()
        let original=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,revision=s.revision
        XCTAssertThrowsError(try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:p.gameDate,revision:revision+1,in:c))
        XCTAssertThrowsError(try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:p.gameDate,revision:revision,in:c,save:{_ in throw CalendarError.invalidGroup}))
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,original);XCTAssertEqual(s.revision,revision)
        let training=try CareerTrainingStore.start(player:p,state:s,kind:.contact,in:c)
        XCTAssertThrowsError(try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:p.gameDate,revision:s.revision,in:c))
        c.delete(training);try c.save()
        try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:p.gameDate,revision:s.revision,in:c)
        p.gameDate="2036-04-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        let packet=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first).snapshot(evaluation:evaluation,player:p,calendar:s)
        XCTAssertTrue(packet.offers.isEmpty)
        let bytes=evaluation.payload
        try ContractEvaluationStore.registerCurrent(in:c,save:{_ in XCTFail("same-window reroll")})
        XCTAssertEqual(evaluation.payload,bytes)
    }
    func testReleaseDiskReopenPreservesOriginalMembershipAndRejectsForgedReleaseDate() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".sqlite")
        defer {for suffix in ["","-wal","-shm"] {try? FileManager.default.removeItem(atPath:url.path+suffix)}}
        var original=Data()
        do {
            let (store,p,s,key)=try releaseFixture(.pitcher,games:false,url:url,legacyVersion:15),c=store.mainContext
            p.gameDate="2035-11-15";try c.save()
            try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:p.gameDate,revision:s.revision,in:c)
            original=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        XCTAssertNil(try s.registration(for:p));XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,original)
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c))
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:row.payload) as? [String:Any]),releases=try XCTUnwrap(json["releases"] as? [[String:Any]])
        releases[0]["date"]="2035-11-01";json["releases"]=releases
        row.payload=try JSONSerialization.data(withJSONObject:json);try c.save()
        XCTAssertThrowsError(try ContractRegistrationStore.journal(player:p,calendar:s,in:c))
    }
}

extension CareerCalendarTests {
    func testAcceptedRenewalCannotBeRejectedOrReleasedAndSummerReleaseIsBlocked() throws {
        let (store,p,s)=try renewalFixture(.batter),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let row=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        let offer=try XCTUnwrap(row.snapshot(player:p,calendar:s).renewal?.offer)
        try ContractRegistrationStore.acceptRenewal(player:p,calendar:s,offerID:offer.id,date:p.gameDate,revision:s.revision,in:c)
        XCTAssertThrowsError(try ContractRegistrationStore.rejectRenewal(player:p,calendar:s,offerID:offer.id,date:p.gameDate,revision:s.revision,in:c))
        p.gameDate=try GameDate(String(format:"%04d-11-15",GameDate(p.gameDate).year)).description;try c.save()
        XCTAssertThrowsError(try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:row.key,date:p.gameDate,revision:s.revision,in:c))
        let (second,q,t,key)=try releaseFixture(.pitcher,games:false),ctx=second.mainContext
        q.gameDate="2036-04-01";try ctx.save()
        XCTAssertThrowsError(try ContractRegistrationStore.release(player:q,calendar:t,evaluationKey:key,date:q.gameDate,revision:t.revision,in:ctx))
        XCTAssertNotNil(try t.registration(for:q))
    }
}

extension CareerCalendarTests {
    private func certificationFixture(_ role:PlayerRole) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let (store,p,s,key)=try releaseFixture(role,games:false),c=store.mainContext
        p.gameDate="2035-11-15";try c.save()
        try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:p.gameDate,revision:s.revision,in:c)
        return (store,p,s)
    }
    func testCertificationBothRolesResumeCompleteOnceAndSupplyFrozenReentryReview() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try certificationFixture(role),c=store.mainContext
            let official=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            let journal=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            let profile=try XCTUnwrap(PlayerAbilityStore.profile(playerID:p.id,in:c))
            let fatigue=p.fatigue,date=p.gameDate,abilities=[profile.mental,profile.velocity ?? 0,profile.control ?? 0,profile.stuff ?? 0,profile.stamina ?? 0]
            let row=try CertificationStore.start(player:p,calendar:s,in:c)
            XCTAssertEqual(try row.snapshot().window.id,"2036-04")
            try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c)
            XCTAssertEqual(try CertificationStore.start(player:p,calendar:s,in:c).payload,row.payload)
            XCTAssertThrowsError(try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c))
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c))
            while !row.completed {try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c)}
            let certificate=try XCTUnwrap(row.snapshot().assessment),bytes=row.payload,revision=s.revision
            XCTAssertEqual(p.fatigue,min(100,fatigue+8));XCTAssertEqual(p.gameDate,date);XCTAssertEqual(s.actionDate,date)
            XCTAssertThrowsError(try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c))
            XCTAssertEqual(try CertificationStore.start(player:p,calendar:s,in:c,save:{_ in XCTFail("repeated award")}).payload,bytes)
            XCTAssertEqual(s.revision,revision)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),official)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,journal)
            XCTAssertEqual([profile.mental,profile.velocity ?? 0,profile.control ?? 0,profile.stuff ?? 0,profile.stamina ?? 0],abilities)
            p.gameDate="2036-04-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
            let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
            let snapshot=try evaluation.snapshot(player:p,calendar:s)
            XCTAssertEqual(snapshot.version,5);XCTAssertEqual(snapshot.retry?.certificate,certificate)
            let packet=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first).snapshot(evaluation:evaluation,player:p,calendar:s)
            XCTAssertEqual(packet.offers.isEmpty,!certificate.passed)
            let frozen=evaluation.payload
            try ContractEvaluationStore.registerCurrent(in:c,save:{_ in XCTFail("same-window reevaluation")})
            XCTAssertEqual(evaluation.payload,frozen)
            if let offer=packet.offers.first {
                try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
                XCTAssertNotNil(try s.registration(for:p));XCTAssertEqual(evaluation.payload,frozen);XCTAssertEqual(row.payload,bytes)
                XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).memberships.count,2)
            }
        }
    }
    func testCertificationSaveFailureRollbackLocksAndFutureWindowAfterFrozenNoOffer() throws {
        let (store,p,s)=try certificationFixture(.batter),c=store.mainContext
        let revision=s.revision
        XCTAssertThrowsError(try CertificationStore.start(player:p,calendar:s,in:c,save:{_ in throw CalendarError.invalidGroup}))
        XCTAssertTrue(try CertificationStore.records(playerID:p.id,in:c).isEmpty);XCTAssertEqual(s.revision,revision)
        p.gameDate="2036-04-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),frozen=evaluation.payload
        let row=try CertificationStore.start(player:p,calendar:s,in:c)
        XCTAssertEqual(try row.snapshot().window.id,"2036-07")
        let bytes=row.payload,before=s.revision,fatigue=p.fatigue
        XCTAssertThrowsError(try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision+1,in:c))
        XCTAssertThrowsError(try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c,save:{_ in throw CalendarError.invalidGroup}))
        XCTAssertEqual(row.payload,bytes);XCTAssertEqual(s.revision,before);XCTAssertEqual(p.fatigue,fatigue)
        while !row.completed {try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c)}
        XCTAssertEqual(evaluation.payload,frozen)
        XCTAssertNil(try evaluation.snapshot(player:p,calendar:s).retry?.certificate)
    }
    func testCertificationV15DiskReopenKeepsOriginalsAndPendingProgress() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".sqlite")
        defer {for suffix in ["","-wal","-shm"] {try? FileManager.default.removeItem(atPath:url.path+suffix)}}
        var journal=Data(),official:[Data]=[],progress=Data()
        do {
            let (store,p,s,key)=try releaseFixture(.pitcher,games:false,url:url,legacyVersion:15),c=store.mainContext
            p.gameDate="2035-11-15";try c.save()
            try ContractRegistrationStore.release(player:p,calendar:s,evaluationKey:key,date:p.gameDate,revision:s.revision,in:c)
            journal=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            official=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
        }
        do {
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,journal)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),official)
            let row=try CertificationStore.start(player:p,calendar:s,in:c)
            try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c);progress=row.payload
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        let row=try XCTUnwrap(CertificationStore.resumable(player:p,calendar:s,in:c))
        XCTAssertEqual(row.payload,progress);XCTAssertFalse(row.completed)
        try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c)
        XCTAssertTrue(row.completed)
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,journal)
    }
    func testCertificationThresholdsAndPreviousVersionFourReviewArePreserved() throws {
        let (store,p,s)=try certificationFixture(.batter),c=store.mainContext
        p.gameDate="2036-04-01";try c.save()
        let observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        let release=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).releases?.last)
        let window=ContractEvaluationWindow(year:2036,month:4)
        let old=try DomesticRetryReview.make(observation:observation,release:release,window:window)
        XCTAssertNil(old.version);XCTAssertTrue(old.results.allSatisfy {!$0.selected})
        var totals=PersonalSeasonTotals();totals.games=4;totals.line.plateAppearances=12;totals.line.atBats=12;totals.line.hits=6
        let passed=CertifiedAssessment(key:"policy-fixture",playerID:p.id,releaseOfferID:release.membershipOfferID,window:window,date:"2035-11-15",role:.batter,totals:totals,battersFaced:0,homeRunsAllowed:0)
        let updated=try DomesticRetryReview.make(observation:observation,release:release,window:window,certificate:passed,certificationEnabled:true)
        XCTAssertEqual(updated.version,2);XCTAssertTrue(updated.results.contains {$0.selected})
        totals.line.hits=0
        let failed=CertifiedAssessment(key:"policy-fixture",playerID:p.id,releaseOfferID:release.membershipOfferID,window:window,date:"2035-11-15",role:.batter,totals:totals,battersFaced:0,homeRunsAllowed:0)
        XCTAssertTrue(try DomesticRetryReview.make(observation:observation,release:release,window:window,certificate:failed,certificationEnabled:true).results.allSatisfy {!$0.selected})
    }
}

extension CareerCalendarTests {
    private func collegeProFixture(_ role:PlayerRole,games:Bool=true,legacyURL:URL?=nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let (store,p,s,packet)=try acceptance(role,legacyURL:legacyURL,legacyVersion:15),c=store.mainContext
        let offer=try XCTUnwrap(packet.offers.first {$0.route == .college})
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        let member=try XCTUnwrap(s.registration(for:p))
        if games {
            for (index,fixture) in try s.fixtures(for:p,year:2032).filter({$0.isAppearance(for:role)}).enumerated() {
                p.gameDate=fixture.date.description
                var values=PlayerInitialValues(contact:80,power:80,discipline:80,speed:60,defense:80,arm:65)
                values.velocity=80;values.control=80;values.stuff=80;values.stamina=80
                var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? p.positionRaw:"P",values:values,seed:UInt64(8200+index),home:fixture.homeID == member.teamID,tracked:true)
                match.competition="college";try match.advance(.automatic)
                let row=try CareerMatchRecord(player:p,fixture:fixture,match:match);row.completed=true;row.rulesVersion="native-match-v2";c.insert(row)
            }
        }
        p.gameDate="2032-11-01";try c.save();return (store,p,s)
    }
    private func collegeProOffer(_ p:CareerPlayer,_ s:CareerCalendarState,_ c:ModelContext) throws -> DomesticContractOffer {
        try ContractEvaluationStore.registerCurrent(in:c)
        let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        let packet=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first).snapshot(evaluation:evaluation,player:p,calendar:s)
        return try XCTUnwrap(packet.offers.first)
    }
    func testCollegeProEligibilityRejectsYoungShortEnrollmentAndWrongWindow() throws {
        let (store,p,s)=try collegeProFixture(.batter,games:false),c=store.mainContext,member=try XCTUnwrap(s.registration(for:p))
        XCTAssertFalse(try CollegeProReview.eligible(member:member,age:21,on:GameDate("2031-11-01")))
        XCTAssertFalse(try CollegeProReview.eligible(member:member,age:22,on:GameDate("2031-11-01")))
        XCTAssertFalse(try CollegeProReview.eligible(member:member,age:24,on:GameDate("2034-11-01")))
        XCTAssertTrue(try CollegeProReview.eligible(member:member,age:22,on:GameDate("2032-11-01")))
        p.gameDate="2032-07-01";try c.save();XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
        p.gameDate="2032-11-01";try c.save();try ContractEvaluationStore.registerCurrent(in:c)
        let value=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first).snapshot(player:p,calendar:s)
        XCTAssertEqual(value.version,6);XCTAssertTrue(try XCTUnwrap(value.college).results.allSatisfy {!$0.selected})
        XCTAssertTrue(value.college!.results.allSatisfy {$0.reasons.contains { $0.contains("대학 공식 성적") }})
    }
    func testCollegeProFrozenSelectionAndAcceptancePreserveAcademicRecordsBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try collegeProFixture(role),c=store.mainContext,original=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            let offer=try collegeProOffer(p,s,c),date=p.gameDate,fatigue=p.fatigue
            let frozen=try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload)
            let matches=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            XCTAssertNotNil(offer.collegeEntry);XCTAssertNil(offer.reentry);XCTAssertEqual(offer.p,0)
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:s.revision,in:c)
            let journal=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(journal.memberships.first,original.memberships.first);XCTAssertEqual(journal.collegeTransitions?.count,1)
            XCTAssertEqual(try s.registration(for:p)?.route,.college)
            XCTAssertEqual(try journal.current(on:GameDate("2033-03-31"))?.route,.college)
            XCTAssertEqual(try journal.current(on:GameDate("2033-04-01"))?.route,.rookie)
            XCTAssertEqual(journal.memberships.last?.economicEnd,"2034-03-31")
            XCTAssertEqual(journal.memberships.first?.enrollmentEnd,"2034-03-31")
            XCTAssertEqual(try s.competition(for:p,year:2032).membership?.route,.college)
            XCTAssertEqual(try s.competition(for:p,year:2033).membership?.route,.rookie)
            XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload),frozen)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matches)
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
            let bytes=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:-1,in:c,save:{_ in XCTFail("duplicate")})
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,bytes)
            XCTAssertThrowsError(try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:false,date:date,revision:s.revision,in:c))
            XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
        }
    }
    func testCollegeProAcceptanceFailureAndRejectionLeaveEnrollmentIntact() throws {
        let (store,p,s)=try collegeProFixture(.pitcher),c=store.mainContext,offer=try collegeProOffer(p,s,c)
        let bytes=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,revision=s.revision
        XCTAssertThrowsError(try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,bytes);XCTAssertEqual(s.revision,revision)
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:false,date:p.gameDate,revision:revision,in:c)
        XCTAssertEqual(try s.registration(for:p)?.route,.college)
        XCTAssertNil(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).collegeTransitions)
    }
    func testCollegeProTransitionNextSeasonMatchResumeAndOneTimeResultBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try collegeProFixture(role),c=store.mainContext,offer=try collegeProOffer(p,s,c)
            let college=try CareerSeasonStore.load(player:p,state:s,year:2032,in:c)
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            p.gameDate="2033-04-01";try c.save()
            XCTAssertEqual(try s.registration(for:p)?.route,.rookie)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let record=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:role == .batter ? .watch:.pitch,pitchCode:role == .pitcher ? p.pitches[0].code:nil,in:c)
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,record.payload)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c)
            let completed=record.payload,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c))
            XCTAssertEqual(record.payload,completed);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:2033,in:c).totals.games,1)
            XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:2032,in:c).totals.games,college.totals.games)
            p.gameDate="2033-11-01";try c.save()
            try ContractEvaluationStore.registerCurrent(in:c)
            XCTAssertNotNil(try ContractEvaluationStore.records(player:p,calendar:s,in:c).first?.snapshot(player:p,calendar:s).renewal)
        }
    }
    func testCollegeProLegacyDiskReopenPreservesOriginalsAndPendingTransition() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store")
        var id:UUID!,academic:CareerMembership!,frozen:[Data]=[],records:[Data]=[]
        do {
            let (store,p,s)=try collegeProFixture(.batter,legacyURL:url),c=store.mainContext
            id=p.id;academic=try s.registration(for:p)
            let offer=try collegeProOffer(p,s,c)
            frozen=try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload)
            records=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id})
        let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        XCTAssertEqual(try s.registration(for:p),academic)
        XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload),frozen)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),records)
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).collegeTransitions?.count,1)
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),data=row.payload
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        json.removeValue(forKey:"collegeTransitions");row.payload=try JSONSerialization.data(withJSONObject:json)
        XCTAssertThrowsError(try ContractRegistrationStore.journal(player:p,calendar:s,in:c))
        c.rollback()
    }
}


extension CareerCalendarTests {
    func testCollegeProBulkStopsAtNovemberAndRollbackCanRetry() async throws {
        let (store,p,s)=try collegeProFixture(.batter),c=store.mainContext
        p.gameDate="2032-10-31";try c.save()
        let before=s.revision
        do {
            _ = try await CalendarProgression.advanceOffDays(player:p,state:s,in:c,save:{_ in throw MatchError.invalidRecord})
            XCTFail("expected save failure")
        } catch is CalendarAdvanceFailure {}
        XCTAssertEqual(p.gameDate,"2032-10-31");XCTAssertEqual(s.revision,before)
        XCTAssertFalse(try ContractEvaluationStore.records(player:p,calendar:s,in:c).contains {$0.key.hasSuffix("2032-11")})
        let summary=try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
        XCTAssertEqual(summary.stop,.evaluation);XCTAssertEqual(summary.days,1);XCTAssertEqual(p.gameDate,"2032-11-01")
        let row=try XCTUnwrap(ContractEvaluationStore.unread(player:p,calendar:s,in:c)),bytes=row.payload
        try ContractEvaluationStore.acknowledge(player:p,calendar:s,key:row.key,date:p.gameDate,revision:s.revision,in:c)
        p.power += 1;try c.save()
        XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c));XCTAssertEqual(row.payload,bytes)
    }
}

extension CareerCalendarTests {
    func testOverseasEligibilitySeparatesCollegeDevelopmentRightsAndRecognizedService() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try collegeProFixture(role),c=store.mainContext
            let value=try OverseasEligibilityStore.current(player:p,calendar:s,in:c)
            XCTAssertEqual(value.routes.first?.status,.reviewable)
            XCTAssertEqual(value.routes.first {$0.route == .npbFirstTeam}?.status,.blocked)
            XCTAssertNil(value.evidence.recognizedForeignProSeasons)
            XCTAssertTrue(value.evidence.observedProYears.isEmpty)
            XCTAssertTrue(value.evidence.matches.contains {$0.level == "college"})
            XCTAssertFalse(value.evidence.matches.contains {$0.level == "domestic-first-team"})
        }
        let (store,p,s)=try renewalFixture(.batter),c=store.mainContext
        p.gameDate="2040-11-01";try c.save()
        let value=try OverseasEligibilityStore.current(player:p,calendar:s,in:c)
        XCTAssertTrue(value.routes.allSatisfy {$0.status == .blocked})
        XCTAssertNil(value.evidence.recognizedForeignProSeasons)
        XCTAssertTrue(value.evidence.observedProYears.isEmpty)
    }
    func testOverseasEligibilityCaptureIsIdempotentReadOnlyAndRollbackPreservesJournal() throws {
        let (store,p,s)=try collegeProFixture(.pitcher),c=store.mainContext
        let member=try s.registration(for:p),date=p.gameDate,revision=s.revision,fatigue=p.fatigue
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),before=row.payload
        XCTAssertThrowsError(try OverseasEligibilityStore.capture(player:p,calendar:s,date:date,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(row.payload,before)
        try OverseasEligibilityStore.capture(player:p,calendar:s,date:date,revision:revision,in:c)
        let bytes=row.payload
        try OverseasEligibilityStore.capture(player:p,calendar:s,date:date,revision:revision,in:c,save:{_ in XCTFail("duplicate")})
        XCTAssertEqual(row.payload,bytes)
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasEligibility?.count,1)
        XCTAssertEqual(try s.registration(for:p),member);XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
        XCTAssertThrowsError(try OverseasEligibilityStore.capture(player:p,calendar:s,date:date,revision:revision-1,in:c))
    }
    func testOverseasEligibilityPendingDomesticEntryAndUnderageAreBlocked() throws {
        let (store,p,s)=try collegeProFixture(.batter),c=store.mainContext,offer=try collegeProOffer(p,s,c)
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        let value=try OverseasEligibilityStore.current(player:p,calendar:s,in:c)
        XCTAssertTrue(value.evidence.pendingCollegeEntry);XCTAssertTrue(value.routes.allSatisfy {$0.status == .blocked})
        let (other,young,state)=try fixture(date:"2026-04-01",role:.batter)
        XCTAssertTrue(try OverseasEligibilityStore.current(player:young,calendar:state,in:other.mainContext).routes.allSatisfy {$0.status == .blocked})
    }
    func testOverseasEligibilityDiskReopenPreservesOldAcademicAndMatches() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store")
        var id:UUID!,snapshot:OverseasEligibilitySnapshot!,academic:CareerMembership!,matches:[Data]=[]
        do {
            let (store,p,s)=try collegeProFixture(.batter,legacyURL:url),c=store.mainContext
            id=p.id;academic=try s.registration(for:p);matches=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            snapshot=try OverseasEligibilityStore.current(player:p,calendar:s,in:c)
            try OverseasEligibilityStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasEligibility?.last,snapshot)
        XCTAssertEqual(try s.registration(for:p),academic)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matches)
    }
}

extension CareerCalendarTests {
    func testAdultReferenceAllInputModesBothRolesStayInTheirLevelAndValidate() throws {
        for role in PlayerRole.allCases {for level in ["college","domestic-development"] {for mode in ScoutingInputMode.allCases {
            var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? "SS":"P",values:PlayerArchetype.initial(for:role).values,seed:321,home:true,tracked:true,battedBallVersion:1,npcFieldersVersion:1)
            match.competition=level
            match.npcFielders=MatchNPCFielders.make(year:2026,competition:level,homeID:"ref-a",awayID:"ref-b")
            let prefix=try XCTUnwrap(match.scoutingEnvironment).components(separatedBy:"/").dropLast().joined(separator:"/")
            let environment=prefix+"/"+mode.suffix
            let ref=try XCTUnwrap(ScoutingReferenceSimulation.adult(environment:environment,role:role,position:role == .batter ? "SS":"P"))
            try ref.validate();XCTAssertEqual(ref.version,3);XCTAssertEqual(ref.inputMode,mode);XCTAssertTrue(ref.environment.hasPrefix(level+"/"))
            XCTAssertEqual(ref.profiles,ScoutingReferenceSimulation.adultProfiles(level:level,role:role))
            XCTAssertEqual(ref.totals.games,role == .batter ? 60:18)
            XCTAssertEqual(try ScoutingReferenceSimulation.adult(environment:environment,role:role,position:role == .batter ? "SS":"P")?.value,ref.value)
        }}}
    }
    func testOverseasProjectionsAreOrderedBoundedAndDoNotGrowActualPlayers() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try collegeProFixture(role),c=store.mainContext
            let source=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
            let contact=p.contact,power=p.power,pitches=p.pitches.map(\.mastery),revision=s.revision,fatigue=p.fatigue
            let projections=try OverseasGrowthProjection.make(observation:source)
            XCTAssertEqual(projections.map(\.roleID),source.grades.map(\.id))
            for row in projections {if let h=row.current,let low=row.conservative,let mid=row.baseline,let high=row.optimistic {
                XCTAssertGreaterThanOrEqual(low,h);XCTAssertGreaterThanOrEqual(mid,low);XCTAssertGreaterThanOrEqual(high,mid);XCTAssertLessThanOrEqual(high,100)
            } else {XCTFail("missing projection")}}
            XCTAssertEqual(p.contact,contact);XCTAssertEqual(p.power,power);XCTAssertEqual(p.pitches.map(\.mastery),pitches);XCTAssertEqual(s.revision,revision);XCTAssertEqual(p.fatigue,fatigue)
        }
    }
    func testOverseasReportFreezesOnePeriodAndRollbackDoesNotChangeOldEvaluations() throws {
        let (store,p,s)=try collegeProFixture(.batter),c=store.mainContext
        try ContractEvaluationStore.registerCurrent(in:c)
        let original=try ContractRegistrationStore.row(player:p,in:c)?.payload
        let evaluations=try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload)
        XCTAssertThrowsError(try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,original)
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let before=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c))
        XCTAssertFalse(before.comparisons.isEmpty);XCTAssertTrue(before.comparisons.allSatisfy {$0.verified})
        let bytes=try JSONEncoder().encode(before)
        p.power += 1;try c.save()
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,save:{_ in XCTFail("same period")})
        XCTAssertEqual(try OverseasReportStore.current(player:p,calendar:s,in:c)?.projections,before.projections)
        XCTAssertFalse(bytes.isEmpty);XCTAssertEqual(try ContractEvaluationStore.records(player:p,calendar:s,in:c).map(\.payload),evaluations)
        p.gameDate="2032-12-01";try c.save();try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasReports?.count,2)
    }
    func testOverseasReportLegacyDiskReopenKeepsFrozenComparisonAndOriginalMatches() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,forecasts:[OverseasGrowthProjection]=[],matches:[Data]=[]
        do {
            let (store,p,s)=try collegeProFixture(.pitcher,legacyURL:url),c=store.mainContext
            id=p.id;matches=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            forecasts=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c)).projections
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        let report=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c));XCTAssertEqual(report.projections,forecasts)
        XCTAssertTrue(report.comparisons.allSatisfy {$0.verified});XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matches)
    }
}

extension CareerCalendarTests {
    func testV147OverseasMarketExpandsOnlyNewReportsAndPreservesFrozenRows() throws {
        let encoder=JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for role in PlayerRole.allCases {
            let (store,p,s)=try collegeProFixture(role),c=store.mainContext
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let legacy=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c))
            let legacyBytes=try encoder.encode(legacy)
            XCTAssertEqual(legacy.version,3)

            let oldDate=try GameDate(p.gameDate)
            try s.adoptOverseasExpansion(after:oldDate)
            try c.save()
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try encoder.encode(XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c))),legacyBytes)

            p.gameDate=oldDate.adding(days:28).description
            try c.save()
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let report=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c))
            let market=try XCTUnwrap(report.market)
            XCTAssertEqual(report.version,4)
            XCTAssertEqual(market.version,3)
            let sameReportLegacyMarket=OverseasMarket.make(report:report,version:2)
            let grade=try XCTUnwrap(report.observation.grades.first?.id)
            for (route,count) in [(OverseasRoute.mlbDevelopment,6),(.npbFirstTeam,15),(.mlbFirstTeam,15)] {
                let rows=market.clubs.filter {$0.route == route}
                XCTAssertEqual(rows.filter {$0.roleID == grade}.count,count)
                let before=sameReportLegacyMarket.clubs.filter {$0.route == route}
                XCTAssertEqual(Array(rows.prefix(before.count)),before)
                for index in 0..<count {
                    let row=try XCTUnwrap(rows.first {$0.id == route.id+"/\(index)/"+grade})
                    let team=CareerTeamDirectory.teams(level:route == .mlbDevelopment ? "mlb-development":route == .npbFirstTeam ? "npb-first-team":"mlb-first-team",expanded:true)[index]
                    XCTAssertEqual(row.name,CareerTeamDirectory.name(team))
                }
            }
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(try encoder.encode(XCTUnwrap(owner.overseasReports?.first {$0.id == legacy.id})),legacyBytes)
            s.rulesVersion="career-core-v1"
            XCTAssertThrowsError(try ContractRegistrationStore.journal(player:p,calendar:s,in:c))
            c.rollback()
        }
    }

    func testV147ExpandedParticipationAndFAEvidenceUseSameFixtureIDs() throws {
        let year=2033,level="npb-first-team",team="jp-pro-14",id=UUID()
        let fixtures=try CareerTeamDirectory.fixtures(level:level,year:year,expanded:true)
            .filter {$0.includes(team)}.map {$0.forTeam(team)}
        let games=fixtures.map { fixture in
            ClubParticipationGame(key:CareerMatchRecord.key(id,fixture.id),fixtureID:fixture.id,
                date:fixture.date.description,rotationDay:fixture.isAppearance(for:.pitcher),appearance:nil,kind:.missing)
        }
        let basis=ClubParticipationBasis(playerID:id,membershipID:"new-club",teamID:team,level:level,playerRole:"pitcher",
            year:year,from:"2033-04-01",through:"2033-11-01",games:games,expandedSchedule:true)
        let restored=try JSONDecoder().decode(ClubParticipationBasis.self,from:JSONEncoder().encode(basis))
        XCTAssertEqual(restored,basis)
        XCTAssertNoThrow(try restored.validate())
        XCTAssertEqual(restored.turns,6)
        var legacy=restored;legacy.expandedSchedule=nil
        XCTAssertThrowsError(try legacy.validate())

        var member=CareerMembership(offerID:basis.membershipID,route:.rookie,teamID:team,name:CareerTeamDirectory.name(team),
            since:basis.from,economicEnd:"2034-03-31",enrollmentEnd:nil,economicIndex:100)
        member.competitionLevel=level
        var owner=CareerContractJournal(playerID:id);owner.memberships=[member]
        var records:[CareerMatchRecord]=[]
        var totals=PersonalSeasonTotals()
        let values=PlayerInitialValues(contact:88,power:88,discipline:88,speed:75,defense:80,arm:80)
        for (index,fixture) in fixtures.enumerated() {
            var match=ScoutingReferenceSimulation.fixture(role:.batter,position:"SS",values:values,
                seed:UInt64(3300+index),home:fixture.homeID == team,tracked:true)
            match.competition=level
            try match.advance(.automatic)
            records.append(try CareerMatchRecord(verificationPlayerID:id,teamID:team,fixture:fixture,match:match,fatigue:0))
            try totals.add(match.line)
            if totals.line.plateAppearances >= 100 {break}
        }
        let today=try GameDate(basis.through)
        let evidence=try FASeasonEvidence.collect(owner:owner,role:.batter,on:today,rows:records,expandedFrom:year)
        XCTAssertEqual(evidence,[FASeasonEvidence(year:year,sourceID:member.offerID,level:level,matchKeys:records.map(\.key).sorted())])
        XCTAssertTrue(try FASeasonEvidence.collect(owner:owner,role:.batter,on:today,rows:records,expandedFrom:year+1).isEmpty)
        var fullYear=CareerMembership(offerID:member.offerID,route:.rookie,teamID:team,name:member.name,
            since:"2033-01-01",economicEnd:member.economicEnd,enrollmentEnd:nil,economicIndex:member.economicIndex)
        fullYear.competitionLevel=level
        owner.memberships=[fullYear]
        XCTAssertEqual(try GameProSeasonEvidence.collect(owner:owner,role:.batter,today:GameDate("2034-04-01"),rows:records),
            [GameProSeasonEvidence(year:year,sourceOfferID:member.offerID,level:level,matchKeys:records.map(\.key).sorted())])
    }

    func testOverseasMarketUsesFrozenRoleDemandAndRightsWithoutCreatingOffers() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try collegeProFixture(role),c=store.mainContext
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let report=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c)),market=try XCTUnwrap(report.market)
            XCTAssertEqual(report.version,3);XCTAssertEqual(market.clubs.count,role == .batter ? 54:18)
            XCTAssertEqual(market,OverseasMarket.make(report:report,version:2));XCTAssertTrue(market.clubs.contains {$0.interest != nil})
            for row in market.clubs {
                XCTAssertGreaterThanOrEqual(row.criterion,OverseasMarket.minimum(row.route,row.roleID))
                XCTAssertEqual(row.seats,row.demand == .none ? 0:1)
                if row.route != .mlbDevelopment {XCTAssertTrue(row.blockers.contains {$0.contains("대학") || $0.contains("전력")})}
            }
            let members=try ContractRegistrationStore.journal(player:p,calendar:s,in:c).memberships
            p.power += 1;try c.save()
            XCTAssertEqual(try OverseasReportStore.current(player:p,calendar:s,in:c)?.market,market)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).memberships,members)
            let registration = try XCTUnwrap(ContractRegistrationStore.row(player: p, in: c))
            let payload = registration.payload
            let entries = try CareerJournal.load(player: p, calendar: s, schools: SchoolCatalog.load(), in: c).flatMap(\.entries)
            let archived = try XCTUnwrap(entries.first { $0.id == "scouting/" + report.id })
            guard case .scouting(let detail) = archived.destination else { return XCTFail("Expected a saved overseas scout detail") }
            XCTAssertEqual(archived.date.description, report.observation.observedDate)
            XCTAssertEqual(detail.samples.first { $0.label == "공식 경기" }?.value, "\(report.observation.totals.games)경기")
            XCTAssertEqual(Set(detail.clubs.map(\.name)), Set(market.clubs.filter { $0.interest != nil }.map(\.name)))
            let club = try XCTUnwrap(detail.clubs.first)
            let source = try XCTUnwrap(market.clubs.first { $0.id == club.id })
            XCTAssertEqual(club.stage, source.interest)
            XCTAssertTrue(detail.evidence.contains { $0.label == source.route.label })
            XCTAssertTrue(detail.evidence.contains { $0.label == club.name && $0.value.contains("적합도") })
            XCTAssertEqual(registration.payload, payload)
            XCTAssertFalse(c.hasChanges)
        }
    }
    func testOverseasOldReportDoesNotGainMarketAndCorruptMarketIsRejected() throws {
        let (store,p,s)=try collegeProFixture(.batter),c=store.mainContext
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),bytes=row.payload
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any]),reports=try XCTUnwrap(json["overseasReports"] as? [[String:Any]])
        reports[0]["market"]=nil;reports[0]["version"]=1;reports[0]["signingBonusForecasts"]=nil
        json["version"]=1;json["overseasReports"]=reports;row.payload=try JSONSerialization.data(withJSONObject:json);try c.save()
        let legacy=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c));XCTAssertNil(legacy.market)
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        XCTAssertNil(try OverseasReportStore.current(player:p,calendar:s,in:c)?.market)
        reports[0]["version"]=2;json["overseasReports"]=reports;row.payload=try JSONSerialization.data(withJSONObject:json)
        XCTAssertThrowsError(try ContractRegistrationStore.journal(player:p,calendar:s,in:c));c.rollback()
    }
}

extension CareerCalendarTests {
    private func overseasOfferFixture(_ role:PlayerRole,legacyURL:URL?=nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState,OverseasOffer) {
        let (store,p,s)=try collegeProFixture(role,legacyURL:legacyURL),c=store.mainContext
        try OverseasContractStore.register(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        try OverseasContractStore.evaluate(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let offer=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.evaluations.last?.offers.first)
        return (store,p,s,offer)
    }

    func testV168OverseasBonusCrossesEffectiveDateAfterRestoreAndSaveRetry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("finance.store")
        let (store, player, calendar, offer) = try overseasOfferFixture(.pitcher, legacyURL: base)
        let context = store.mainContext
        let amount = try XCTUnwrap(offer.signingBonusWon)
        let report = try XCTUnwrap(OverseasReportStore.current(player: player, calendar: calendar, in: context))
        let forecast = try XCTUnwrap(report.signingBonusForecast(clubID: offer.clubID, roleID: offer.roleID))
        XCTAssertTrue((forecast.lowerWon...forecast.upperWon).contains(amount))
        try OverseasContractStore.decide(player: player, calendar: calendar, offerID: offer.id,
            accept: true, date: player.gameDate, revision: calendar.revision, in: context)
        let previousDay = try GameDate(offer.effective).adding(days: -1).description
        player.gameDate = previousDay
        try context.save()
        let reserved = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context)
        XCTAssertEqual(reserved.balanceWon, 0)
        XCTAssertEqual(reserved.pending.map(\.id), [offer.id])

        let candidate = try SaveArchiveStore.prepare(SaveArchiveStore.export(container: store), base: base)
        try SaveProtection(container: store, base: base).restore(candidate)
        let restoredContext = try XCTUnwrap(candidate.container).mainContext
        let restored = try XCTUnwrap(restoredContext.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == player.id })
        let state = try XCTUnwrap(restoredContext.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
        let row = try XCTUnwrap(ContractRegistrationStore.row(player: restored, in: restoredContext))
        let before = row.payload, revision = state.revision
        XCTAssertEqual(try ContractRegistrationStore.finances(player: restored, calendar: state, in: restoredContext), reserved)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: restored, state: state, revision: revision,
            automaticRest: true, confirmAnniversary: true, in: restoredContext, save: { _ in throw MatchError.invalidRecord }))
        XCTAssertEqual(restored.gameDate, previousDay)
        XCTAssertEqual(row.payload, before)
        XCTAssertEqual(try ContractRegistrationStore.finances(player: restored, calendar: state, in: restoredContext), reserved)
        try CalendarProgression.advanceDay(player: restored, state: state, revision: revision,
            automaticRest: true, confirmAnniversary: true, in: restoredContext)
        XCTAssertEqual(restored.gameDate, offer.effective)
        XCTAssertEqual(try state.registration(for: restored)?.offerID, offer.id)
        let paid = try ContractRegistrationStore.finances(player: restored, calendar: state, in: restoredContext)
        XCTAssertEqual(paid.balanceWon, amount)
        XCTAssertEqual(paid.transactions, reserved.pending)
        XCTAssertTrue(paid.pending.isEmpty)

        let reopenedStore = try CareerStore.makeContainer(url: SaveArchiveStore.activeURL(base: base))
        try withExtendedLifetime(reopenedStore) {
            let reopened = reopenedStore.mainContext
            let reopenedPlayer = try XCTUnwrap(reopened.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == player.id })
            let reopenedState = try XCTUnwrap(reopened.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
            XCTAssertEqual(try ContractRegistrationStore.finances(player: reopenedPlayer, calendar: reopenedState, in: reopened), paid)
        }

        var corrupted = try ContractRegistrationStore.journal(player: restored, calendar: state, in: restoredContext)
        corrupted.signingFunds?.entries.removeAll()
        row.payload = try JSONEncoder().encode(corrupted)
        try restoredContext.save()
        XCTAssertThrowsError(try SaveArchiveStore.validate(XCTUnwrap(candidate.container)))
    }

    func testV168RetirementBeforeScheduledMembershipLeavesNoBonus() throws {
        let (store, player, calendar, offer) = try overseasOfferFixture(.batter), context = store.mainContext
        XCTAssertNotNil(offer.signingBonusWon)
        try OverseasContractStore.decide(player: player, calendar: calendar, offerID: offer.id,
            accept: true, date: player.gameDate, revision: calendar.revision, in: context)
        XCTAssertEqual(try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context).pending.count, 1)
        try CareerLifecycleStore.retire(player: player, state: calendar, date: player.gameDate, revision: calendar.revision, in: context)
        let wallet = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context)
        XCTAssertEqual(wallet.balanceWon, 0)
        XCTAssertTrue(wallet.pending.isEmpty)
        var journal = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        XCTAssertEqual(journal.signingFunds?.entries.count, 1)
        let row = try XCTUnwrap(ContractRegistrationStore.row(player: player, in: context))
        journal.retiredOn = nil
        row.payload = try JSONEncoder().encode(journal)
        try context.save()
        XCTAssertThrowsError(try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context))
    }
    func testOverseasDevelopmentOffersFreezeAndAcceptanceSchedulesForeignSeasonBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,offer)=try overseasOfferFixture(role),c=store.mainContext
            let original=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),college=try s.registration(for:p),date=p.gameDate,fatigue=p.fatigue
            let evaluations=try XCTUnwrap(original.overseasCareer?.evaluations)
            XCTAssertEqual(evaluations.last?.offers.count,2)
            try OverseasContractStore.evaluate(player:p,calendar:s,date:date,revision:s.revision,in:c,save:{_ in XCTFail("same window")})
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:s.revision,in:c)
            let value=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(value.overseasCareer?.evaluations,evaluations);XCTAssertEqual(try s.registration(for:p),college)
            XCTAssertEqual(value.overseasCareer?.decisions.filter {$0.kind == .closed}.count,1)
            XCTAssertEqual(value.memberships,original.memberships);XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertEqual(try s.competition(for:p,year:2032).membership?.level,"college")
            XCTAssertEqual(try s.competition(for:p,year:2033).membership?.level,"mlb-development")
            XCTAssertEqual(try s.fixtures(for:p,year:2033).count,30)
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:-1,in:c,save:{_ in XCTFail("duplicate")})
            XCTAssertThrowsError(try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:false,date:date,revision:s.revision,in:c))
        }
    }
    func testOverseasOfferFailureRejectionAndExpiryPreserveCurrentAcademic() throws {
        let (store,p,s,offer)=try overseasOfferFixture(.pitcher),c=store.mainContext,row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),before=row.payload,revision=s.revision
        XCTAssertThrowsError(try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(row.payload,before);XCTAssertEqual(s.revision,revision)
        try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:false,date:p.gameDate,revision:revision,in:c)
        XCTAssertEqual(try s.registration(for:p)?.level,"college");XCTAssertTrue(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.transitions.isEmpty == true)
        let other=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.evaluations.last?.offers.last)
        p.gameDate="2032-11-08";try c.save()
        XCTAssertThrowsError(try OverseasContractStore.decide(player:p,calendar:s,offerID:other.id,accept:true,date:p.gameDate,revision:s.revision,in:c))
    }
    func testOverseasForeignMatchResumeAndOneTimeResultKeepsOldCollegeSeasonBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,offer)=try overseasOfferFixture(role),c=store.mainContext
            let old=try CareerSeasonStore.load(player:p,state:s,year:2032,in:c).totals.games
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            p.gameDate="2033-04-01";try c.save()
            XCTAssertEqual(try s.registration(for:p)?.level,"mlb-development")
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let record=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertEqual(try record.snapshot().competition,"mlb-development")
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:role == .batter ? .watch:.pitch,pitchCode:role == .pitcher ? p.pitches[0].code:nil,in:c)
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,record.payload)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c)
            let bytes=record.payload,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c))
            XCTAssertEqual(record.payload,bytes);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:2033,in:c).totals.games,1)
            XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:2032,in:c).totals.games,old)
            XCTAssertTrue(try OverseasEligibilityStore.current(player:p,calendar:s,in:c).evidence.matches.contains {$0.level == "mlb-development"})
        }
    }
    func testOverseasOfferLegacyDiskReopenPreservesMembershipAndFrozenTerms() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,terms:OverseasOffer!,college:CareerMembership!
        do {
            let (store,p,s,offer)=try overseasOfferFixture(.batter,legacyURL:url),c=store.mainContext
            id=p.id;terms=offer;college=try s.registration(for:p)
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        let value=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        XCTAssertEqual(value.overseasCareer?.evaluations.last?.offers.first,terms)
        XCTAssertEqual(try s.registration(for:p),college)
        p.gameDate="2033-04-01";try c.save();XCTAssertEqual(try s.registration(for:p)?.teamID,terms.teamID)
    }
}

extension CareerCalendarTests {
    private func proCareerFixture(_ role:PlayerRole,seasons:Int=1,rating:Double=80,legacyURL:URL?=nil,legacyVersion:Int=12,
                                  captureFinalReport: Bool = true,
                                  batterSwingControl: ManualMatchInput? = nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let (store,p,s)=try renewalFixture(role,legacyURL:legacyURL,legacyVersion:legacyVersion),c=store.mainContext
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let promotionYear=try GameDate(p.gameDate).year
        try OverseasContractStore.promoteDomestic(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        for year in (promotionYear+1)...(promotionYear+seasons+1) {
            let plan=try s.competition(for:p,year:year)
            XCTAssertEqual(plan.membership?.level,"domestic-first-team")
            for (index,fixture) in try s.fixtures(for:p,year:year).filter({$0.isAppearance(for:role)}).enumerated() {
                p.gameDate=fixture.date.description
                var values=PlayerInitialValues(contact:88,power:88,discipline:88,speed:75,defense:80,arm:80)
                values.velocity=88;values.control=88;values.stuff=88;values.stamina=88
                var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? p.positionRaw:"P",values:values,seed:UInt64(year*100+index),home:fixture.homeID == plan.teamID,tracked:true)
                match.competition = "domestic-first-team"
                if role == .batter, let batterSwingControl {
                    while !match.completed { try match.advance(.swing, control: batterSwingControl) }
                } else {
                    try match.advance(.automatic)
                }
                let row=try CareerMatchRecord(player:p,fixture:fixture,match:match);row.completed=true;row.rulesVersion="native-match-v2";c.insert(row)
            }
        }
        p.gameDate="\(promotionYear+seasons+1)-11-01"
        if rating > 80 {
            p.contact=rating;p.power=rating;p.discipline=rating;p.speed=rating;p.defense=rating;p.arm=rating
            let profile=try XCTUnwrap(PlayerAbilityStore.profile(playerID:p.id,in:c));try profile.grow(.mental,to:rating)
            if role == .pitcher {for kind in [TrainingKind.velocity,.control,.stuff,.stamina] {try profile.grow(kind,to:rating)};for pitch in p.pitches {pitch.mastery=rating}}
        }
        try c.save()
        if captureFinalReport {
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        }
        return (store,p,s)
    }
    func testDomesticPromotionPreservesOriginalMembershipAndHistoricalLeagueBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try renewalFixture(role),c=store.mainContext,original=try ContractRegistrationStore.journal(player:p,calendar:s,in:c).memberships
            let year=try GameDate(p.gameDate).year
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let bytes=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            XCTAssertThrowsError(try OverseasContractStore.promoteDomestic(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,bytes)
            try OverseasContractStore.promoteDomestic(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try s.registration(for:p)?.level,"domestic-development")
            XCTAssertEqual(try s.competition(for:p,year:year).membership?.level,"domestic-development")
            XCTAssertEqual(try s.competition(for:p,year:year+1).membership?.level,"domestic-first-team")
            let firstTeamGames = try s.fixtures(for: p, year: year + 1)
            XCTAssertEqual(firstTeamGames.count, 30)
            for game in firstTeamGames {
                let index = try XCTUnwrap(CareerTeamDirectory.domesticFirstIDs.firstIndex(of: game.homeID))
                XCTAssertEqual(StadiumIdentity(homeTeamID: game.homeID).pro?.club.id, "kbo-\(index)")
            }
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).memberships,original)
            try OverseasContractStore.promoteDomestic(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,save:{_ in XCTFail("duplicate")})
        }
    }
    func testProServiceRequiresFullCalendarYearAndActualSamplesAndConsentKeepsRights() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try proCareerFixture(role,seasons:2),c=store.mainContext
            let member=try s.registration(for:p),fatigue=p.fatigue
            try OverseasContractStore.collectService(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let value=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(value.overseasCareer?.service?.count,1)
            XCTAssertFalse(value.overseasCareer?.service?.first?.matchKeys.isEmpty ?? true)
            try OverseasContractStore.requestConsent(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertTrue(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.consents?.last?.approved == true)
            XCTAssertEqual(try s.registration(for:p),member);XCTAssertEqual(p.fatigue,fatigue)
            try OverseasContractStore.requestConsent(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,save:{_ in XCTFail("same window")})
        }
    }
    func testProServiceProofAndPromotionSurviveDiskReopenAndRejectInventedYears() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,evidence:[GameProSeasonEvidence]=[]
        do {
            let (store,p,s)=try proCareerFixture(.batter,seasons:2,legacyURL:url),c=store.mainContext;id=p.id
            try OverseasContractStore.collectService(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            evidence=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.service)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.service,evidence)
        var value=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        value.overseasCareer?.service?.append(GameProSeasonEvidence(year:1999,sourceOfferID:evidence[0].sourceOfferID,level:"domestic-first-team",matchKeys:[]))
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c));row.payload=try JSONEncoder().encode(value)
        XCTAssertThrowsError(try ContractRegistrationStore.journal(player:p,calendar:s,in:c));c.rollback()
    }

    func testV196KBOFARequiresEightSeasonsAndAnExpiringContract() throws {
        let (store, player, calendar) = try proCareerFixture(.pitcher, seasons: 6, rating: 99)
        let context = store.mainContext
        let snapshot = try KBOTransferStore.snapshot(player: player, calendar: calendar, in: context)
        let row = try XCTUnwrap(ContractRegistrationStore.row(player: player, in: context))
        let payload = row.payload
        XCTAssertEqual(snapshot.serviceCount, 7)
        XCTAssertEqual(snapshot.requiredSeasons, 8)
        XCTAssertFalse(snapshot.canDeclare)
        XCTAssertFalse(snapshot.canEvaluate)
        XCTAssertThrowsError(try KBOTransferStore.declareFA(player: player, calendar: calendar,
            date: player.gameDate, revision: calendar.revision, in: context)) {
            guard case KBOTransferError.service(8) = $0 else { return XCTFail("Expected eight verified seasons, got \($0)") }
        }
        XCTAssertEqual(row.payload, payload)

        let owner = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        let date = try GameDate(player.gameDate)
        let member = try XCTUnwrap(snapshot.membership)
        let service = try FASeasonEvidence.collect(owner: owner, role: player.role, on: date,
            rows: context.fetch(FetchDescriptor<CareerMatchRecord>()), expandedFrom: calendar.domesticExpansionYear,
            competition: KBOFADeclaration.competition)
        var active = CareerMembership(offerID: member.offerID, route: member.route, teamID: member.teamID,
            name: member.name, since: member.since, economicEnd: try CollegeProReview.effective(after: date).description,
            enrollmentEnd: member.enrollmentEnd, economicIndex: member.economicIndex)
        active.competitionLevel = member.level
        XCTAssertThrowsError(try KBOFADeclaration.make(member: active, on: date, service: service)) {
            guard case KBOTransferError.contract = $0 else { return XCTFail("Expected a remaining contract, got \($0)") }
        }
        XCTAssertThrowsError(try KBOFADeclaration.make(member: member, on: date.adding(days: 14), service: service)) {
            guard case KBOTransferError.window = $0 else { return XCTFail("Expected a closed declaration window, got \($0)") }
        }
    }

    func testV197KBOFAStopsOnFirstEligibleDayAndDoesNotRepeatAfterDiskReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("kbo-fa-notice.store")
        let playerID: UUID, firstDay: String
        do {
            let (store, player, calendar) = try proCareerFixture(.pitcher, seasons: 7, legacyURL: url, legacyVersion: 15,
                                                                 captureFinalReport: false)
            let context = store.mainContext
            playerID = player.id
            firstDay = player.gameDate
            player.gameDate = try GameDate(firstDay).adding(days: -1).description
            try context.save()
            let first = try await CalendarProgression.advanceOffDays(player: player, state: calendar, in: context)
            XCTAssertEqual(first.stop, .kboFA)
            XCTAssertEqual(first.days, 1)
            XCTAssertEqual(first.lastSavedDate, firstDay)
            let owner = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
            XCTAssertEqual(owner.kboTransfers?.lastDeclarationNoticeDate, firstDay)
            XCTAssertEqual(owner.kboTransfers?.declarations.count, 0)
            XCTAssertEqual(owner.kboTransfers?.decisions.count, 0)
        }
        let reopened = try CareerStore.makeContainer(url: url), context = reopened.mainContext
        let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == playerID })
        let calendar = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == playerID })
        XCTAssertEqual(player.gameDate, firstDay)
        let nextDay = try GameDate(firstDay).adding(days: 1).description
        let resumed = try await Task { @MainActor in
            try await CalendarProgression.advanceOffseason(player: player, state: calendar, seasonYear: GameDate(firstDay).year,
                revision: calendar.revision, expectedDate: firstDay, in: context, onDaySaved: { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                })
        }.value
        XCTAssertEqual(resumed.days, 1)
        XCTAssertEqual(resumed.stop, .cancelled)
        XCTAssertEqual(resumed.lastSavedDate, nextDay)
        let owner = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        XCTAssertEqual(owner.kboTransfers?.lastDeclarationNoticeDate, firstDay)
        XCTAssertEqual(owner.kboTransfers?.declarations.count, 0)
        XCTAssertEqual(owner.kboTransfers?.decisions.count, 0)
    }

    func testV198KBOClubReviewUsesShortSeasonPerformanceAndMinimumSamples() throws {
        let date = try GameDate("2036-11-01")
        var source = CareerMembership(offerID: "kbo-source", route: .rookie, teamID: "pro-stars", name: "서울 스타즈 1군",
            since: "2036-04-01", economicEnd: "2037-03-31", enrollmentEnd: nil, economicIndex: 120)
        source.competitionLevel = "domestic-first-team"
        let pitches = try [(35, 0, KBOClubReview.Outcome.deferred), (36, 7, .renew), (36, 8, .release)].map { outs, runs, expected in
            var sample = PersonalSeasonTotals()
            try sample.add(MatchLine(pitchingOuts: outs, runsAllowed: runs))
            let review = try KBOClubReview.make(source: source, role: .pitcher, sample: sample, on: date, horizon: nil)
            XCTAssertEqual(review.outcome, expected)
            return review
        }
        XCTAssertEqual(pitches[1].economicEnd, "2038-03-31")
        XCTAssertEqual(pitches[1].economicIndex, 126)
        XCTAssertNil(pitches[2].economicEnd)
        var hitter = PersonalSeasonTotals()
        try hitter.add(MatchLine(plateAppearances: 40, atBats: 36, hits: 12, walks: 4))
        let review = try KBOClubReview.make(source: source, role: .batter, sample: hitter, on: date, horizon: nil)
        XCTAssertEqual(review.outcome, .renew)
        XCTAssertEqual(review.economicIndex, 138)
        XCTAssertEqual(review.economicEnd, "2039-03-31")
        XCTAssertEqual(try KBOClubReview.make(source: source, role: .batter, sample: hitter, on: date,
                                             horizon: "2038-03-01").outcome, .deferred)
    }

    func testV198KBOClubDecisionIsAtomicAndKeepsItsEffectiveDateOnDisk() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("kbo-club-review.store")
        let (store, player, calendar) = try proCareerFixture(.pitcher, seasons: 1, legacyURL: url, legacyVersion: 15)
        let context = store.mainContext, date = player.gameDate
        let source = try XCTUnwrap(calendar.registration(for: player))
        let originalBalance = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context).balanceWon
        try KBOTransferStore.reviewClub(player: player, calendar: calendar, date: date, revision: calendar.revision, in: context)
        let saved = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        let review = try XCTUnwrap(saved.kboTransfers?.clubReviews?.first)
        XCTAssertNotEqual(review.outcome, .deferred)
        XCTAssertGreaterThanOrEqual(review.count, 36)
        let revision = calendar.revision
        XCTAssertThrowsError(try KBOTransferStore.decideClub(player: player, calendar: calendar, reviewID: review.id, date: date,
            revision: revision, in: context, save: { _ in throw MatchError.invalidRecord }))
        XCTAssertEqual(calendar.revision, revision)
        XCTAssertNil(try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context).kboTransfers?.clubDecisions)
        try KBOTransferStore.decideClub(player: player, calendar: calendar, reviewID: review.id, date: date,
            revision: revision, in: context)
        try KBOTransferStore.decideClub(player: player, calendar: calendar, reviewID: review.id, date: date,
            revision: revision, in: context, save: { _ in XCTFail("Repeated decision wrote the store") })
        player.gameDate = try GameDate(review.effective).adding(days: -1).description
        try context.save()
        XCTAssertEqual(try calendar.registration(for: player), source)
        try CalendarProgression.advanceDay(player: player, state: calendar, revision: calendar.revision,
            automaticRest: true, confirmAnniversary: true, in: context)
        let reopened = try CareerStore.makeContainer(url: url), reopenedContext = reopened.mainContext
        let restored = try XCTUnwrap(reopenedContext.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == player.id })
        let state = try XCTUnwrap(reopenedContext.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
        let market = try ContractRegistrationStore.journal(player: restored, calendar: state, in: reopenedContext).kboTransfers
        XCTAssertEqual(restored.gameDate, review.effective)
        XCTAssertEqual(market?.confirmedClubReviews, [review])
        let active = try state.registration(for: restored)
        if review.outcome == .renew {
            XCTAssertEqual(active?.offerID, source.offerID)
            XCTAssertEqual(active?.economicEnd, review.economicEnd)
            XCTAssertEqual(active?.economicIndex, review.economicIndex)
        } else {
            XCTAssertNil(active)
        }
        XCTAssertEqual(try ContractRegistrationStore.finances(player: restored, calendar: state, in: reopenedContext).balanceWon, originalBalance)
        let entries = try CareerJournal.load(player: restored, calendar: state, schools: SchoolCatalog.load(), in: reopenedContext).flatMap(\.entries)
        for prefix in ["contract/evaluation/", "contract/decision/", "contract/effective/"] {
            XCTAssertEqual(entries.filter { $0.id == prefix + review.id }.count, 1)
        }
    }

    func testV198KBOReleaseOpensReentryOnlyOnOpeningDayAndPersistsOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("kbo-release.store")
        let (store, player, calendar) = try proCareerFixture(.batter, seasons: 0, legacyURL: url,
            legacyVersion: 15, captureFinalReport: false, batterSwingControl: ManualMatchInput(timing: 0))
        let context = store.mainContext
        let source = try XCTUnwrap(calendar.registration(for: player))
        let originalGames = try context.fetch(FetchDescriptor<CareerMatchRecord>()).sorted { $0.key < $1.key }.map(\.payload)
        let originalBalance = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context).balanceWon

        try KBOTransferStore.reviewClub(player: player, calendar: calendar,
            date: player.gameDate, revision: calendar.revision, in: context)
        let owner = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        let review = try XCTUnwrap(owner.kboTransfers?.clubReviews?.first)
        XCTAssertEqual(review.outcome, .release)
        XCTAssertGreaterThanOrEqual(review.count, 40)
        XCTAssertLessThan(review.performance, 0.300)
        XCTAssertNil(owner.activeRetryRelease(on: player.gameDate))
        try KBOTransferStore.decideClub(player: player, calendar: calendar, reviewID: review.id,
            date: player.gameDate, revision: calendar.revision, in: context)
        let decisionDate = player.gameDate
        let effective = try GameDate(review.effective)
        XCTAssertEqual(review.effective, "\(try GameDate(decisionDate).year + 1)-04-01")

        player.gameDate = effective.adding(days: -1).description
        try context.save()
        XCTAssertEqual(try calendar.registration(for: player), source)
        let pending = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        XCTAssertNil(pending.activeRetryRelease(on: player.gameDate))
        XCTAssertTrue(pending.kboTransfers?.hasPendingClubDecision(on: player.gameDate) == true)
        try CalendarProgression.advanceDay(player: player, state: calendar, revision: calendar.revision,
            automaticRest: true, confirmAnniversary: true, in: context)

        let reopened = try CareerStore.makeContainer(url: url), fresh = reopened.mainContext
        let restored = try XCTUnwrap(fresh.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == player.id })
        let state = try XCTUnwrap(fresh.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
        let history = try ContractRegistrationStore.journal(player: restored, calendar: state, in: fresh)
        XCTAssertEqual(restored.gameDate, review.effective)
        XCTAssertNil(try state.registration(for: restored))
        XCTAssertEqual(history.activeRetryRelease(on: restored.gameDate), DomesticRelease(
            membershipOfferID: source.offerID, date: review.effective, evaluationKey: review.id))
        XCTAssertEqual(history.kboTransfers?.clubDecisions, [KBOClubDecision(reviewID: review.id, date: decisionDate)])
        XCTAssertEqual(history.kboTransfers?.confirmedClubReviews, [review])
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CareerMatchRecord>()).sorted { $0.key < $1.key }.map(\.payload), originalGames)
        XCTAssertEqual(try ContractRegistrationStore.finances(player: restored, calendar: state, in: fresh).balanceWon, originalBalance)
        let schools = try SchoolCatalog.load()
        for _ in 0..<2 {
            let entries = try CareerJournal.load(player: restored, calendar: state, schools: schools, in: fresh).flatMap(\.entries)
            XCTAssertEqual(entries.filter { $0.id == "contract/decision/" + review.id }.map(\.date.description), [decisionDate])
            XCTAssertEqual(entries.filter { $0.id == "contract/effective/" + review.id }.map(\.date.description), [review.effective])
        }
        XCTAssertFalse(fresh.hasChanges)
    }

    func testV196KBOSignedOfferAndSalaryStandingSurviveEffectiveDayAndDiskReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("kbo-fa.store")
        let (store, player, calendar) = try proCareerFixture(.pitcher, seasons: 7, rating: 99, legacyURL: url, legacyVersion: 15)
        let context = store.mainContext, observedDate = player.gameDate
        XCTAssertNil(try calendar.domesticExpansionYear)
        let source = try XCTUnwrap(calendar.registration(for: player))
        let initialBalance = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context).balanceWon
        let initial = try KBOTransferStore.snapshot(player: player, calendar: calendar, in: context)
        XCTAssertTrue(initial.canDeclare)
        XCTAssertEqual(initial.serviceCount, 8)
        XCTAssertFalse(initial.canEvaluate)
        try KBOTransferStore.declareFA(player: player, calendar: calendar, date: observedDate, revision: calendar.revision, in: context)
        try KBOTransferStore.declareFA(player: player, calendar: calendar, date: observedDate, revision: -1, in: context,
            save: { _ in XCTFail("Repeated declaration attempted to save") })

        player.gameDate = try GameDate(observedDate).adding(days: 3).description
        try context.save()
        let decisionDate = player.gameDate
        try KBOTransferStore.evaluate(player: player, calendar: calendar, date: decisionDate, revision: calendar.revision, in: context)
        try KBOTransferStore.evaluate(player: player, calendar: calendar, date: decisionDate, revision: -1, in: context,
            save: { _ in XCTFail("Repeated evaluation attempted to save") })
        let market = try XCTUnwrap(ContractRegistrationStore.journal(player: player, calendar: calendar, in: context).kboTransfers)
        XCTAssertEqual(market.declarations.count, 1)
        XCTAssertEqual(market.evaluations.count, 1)
        XCTAssertEqual(market.evaluations.first?.expanded, true)
        XCTAssertEqual(market.evaluations.first?.observation.observedDate, observedDate)
        let offer = try XCTUnwrap(market.evaluations.first?.offers.first)
        let standing = try XCTUnwrap(offer.salaryStanding)
        let bonus = try XCTUnwrap(offer.signingBonusWon)
        XCTAssertNotEqual(offer.teamID, source.teamID)
        XCTAssertEqual(standing.teamCount, 10)
        XCTAssertEqual(standing.sampleCount, 101)
        XCTAssertTrue((1...standing.sampleCount).contains(standing.rank))
        XCTAssertTrue((1...100).contains(standing.topPercent))

        let row = try XCTUnwrap(ContractRegistrationStore.row(player: player, in: context))
        let before = row.payload, revision = calendar.revision
        XCTAssertThrowsError(try KBOTransferStore.decide(player: player, calendar: calendar, offerID: offer.id,
            accept: true, date: decisionDate, revision: revision, in: context, save: { _ in throw MatchError.invalidRecord })) {
            guard case MatchError.invalidRecord = $0 else { return XCTFail("Failed before reaching the injected save error: \($0)") }
        }
        XCTAssertEqual(row.payload, before)
        XCTAssertEqual(calendar.revision, revision)
        try KBOTransferStore.decide(player: player, calendar: calendar, offerID: offer.id, accept: true,
            date: decisionDate, revision: revision, in: context)
        try KBOTransferStore.decide(player: player, calendar: calendar, offerID: offer.id, accept: true,
            date: decisionDate, revision: -1, in: context, save: { _ in XCTFail("Repeated acceptance attempted to save") })
        let reserved = try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context)
        XCTAssertEqual(reserved.balanceWon, initialBalance)
        XCTAssertEqual(reserved.pending.filter { $0.id == offer.id }.map(\.amountWon), [bonus])

        player.gameDate = try GameDate(offer.effective).adding(days: -1).description
        try context.save()
        let eve = player.gameDate, eveRevision = calendar.revision
        XCTAssertEqual(try calendar.registration(for: player), source)
        let upcoming = try calendar.competition(for: player, year: standing.year)
        XCTAssertEqual(upcoming.teamID, offer.teamID)
        XCTAssertEqual(upcoming.teamIDs.count, 10)
        XCTAssertEqual(try calendar.fixtures(for: player, year: standing.year).count, 30)
        XCTAssertEqual(try calendar.upcoming(for: player).first?.date.description, offer.effective)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: calendar, revision: eveRevision,
            automaticRest: true, confirmAnniversary: true, in: context, save: { _ in throw MatchError.invalidRecord })) {
            guard case MatchError.invalidRecord = $0 else { return XCTFail("Failed before reaching the injected save error: \($0)") }
        }
        XCTAssertEqual(player.gameDate, eve)
        XCTAssertNil(try calendar.domesticExpansionYear)
        XCTAssertEqual(try ContractRegistrationStore.finances(player: player, calendar: calendar, in: context), reserved)
        try CalendarProgression.advanceDay(player: player, state: calendar, revision: eveRevision,
            automaticRest: true, confirmAnniversary: true, in: context)
        XCTAssertEqual(player.gameDate, offer.effective)
        XCTAssertEqual(try calendar.registration(for: player)?.teamID, offer.teamID)
        XCTAssertEqual(try calendar.domesticExpansionYear, standing.year)

        let reopened = try CareerStore.makeContainer(url: url)
        let reopenedContext = reopened.mainContext
        let restoredPlayer = try XCTUnwrap(reopenedContext.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == player.id })
        let restoredCalendar = try XCTUnwrap(reopenedContext.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
        let restoredOwner = try ContractRegistrationStore.journal(player: restoredPlayer, calendar: restoredCalendar, in: reopenedContext)
        XCTAssertEqual(restoredOwner.kboTransfers?.acceptedOffers, [offer])
        XCTAssertEqual(try restoredCalendar.registration(for: restoredPlayer), offer.membership())
        let paid = try ContractRegistrationStore.finances(player: restoredPlayer, calendar: restoredCalendar, in: reopenedContext)
        XCTAssertEqual(paid.balanceWon, initialBalance + bonus)
        XCTAssertEqual(paid.transactions.filter { $0.id == offer.id }.map(\.amountWon), [bonus])
        XCTAssertFalse(paid.pending.contains { $0.id == offer.id })

        let schools = try SchoolCatalog.load()
        let events = try CareerJournal.load(player: restoredPlayer, calendar: restoredCalendar, schools: schools, in: reopenedContext).flatMap(\.entries)
        for (id, date) in [("contract/decision/", decisionDate), ("contract/effective/", offer.effective)] {
            let entries = events.filter { $0.id == id + offer.id }
            XCTAssertEqual(entries.count, 1)
            let entry = try XCTUnwrap(entries.first)
            XCTAssertEqual(entry.date.description, date)
            guard case .contract(let detail) = entry.destination else { return XCTFail("Expected a saved contract") }
            XCTAssertEqual(detail.terms.first?.salaryStanding, standing)
        }
        XCTAssertFalse(reopenedContext.hasChanges)
    }
}

extension CareerCalendarTests {
    private func assertProStadium(_ record: CareerMatchRecord, for fixture: SeasonFixture, league: ClubIdentity.League, teamIDs: [String]) throws {
        let homeID = try XCTUnwrap(record.snapshot().playerRecords?.home.teamID)
        XCTAssertEqual(homeID, fixture.homeID)
        let index = try XCTUnwrap(teamIDs.firstIndex(of: homeID))
        XCTAssertEqual(StadiumIdentity(homeTeamID: homeID).pro?.club.id, "\(league.id)-\(index)")
    }

    private func professionalOffers(_ p:CareerPlayer,_ s:CareerCalendarState,_ c:ModelContext) throws -> [OverseasOffer] {
        try OverseasContractStore.register(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        try OverseasContractStore.collectService(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        try OverseasContractStore.requestConsent(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        try OverseasContractStore.evaluate(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        return try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.evaluations.last).offers
    }
    func testNPBProfessionalOffersAndJapaneseMatchDoNotInventMLBExemptionBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try proCareerFixture(role,seasons:1,rating:99),c=store.mainContext
            let offers=try professionalOffers(p,s,c)
            XCTAssertFalse(offers.isEmpty);XCTAssertTrue(offers.allSatisfy {$0.route == .npbFirstTeam})
            let value=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(value.overseasCareer?.service?.count,0)
            let offer=try XCTUnwrap(offers.first),oldYear=try GameDate(p.gameDate).year,old=try CareerSeasonStore.load(player:p,state:s,year:oldYear,in:c).totals.games
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            p.gameDate=offer.effective;try c.save()
            XCTAssertEqual(try s.registration(for:p)?.level,"npb-first-team");XCTAssertEqual(try s.fixtures(for:p,year:oldYear+1).count,30)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let fixture = try CareerMatchStore.today(player: p, state: s)
            let record=try CareerMatchStore.start(player:p,state:s,in:c)
            try assertProStadium(record, for: fixture, league: .npb, teamIDs: CareerTeamDirectory.japaneseFirstIDs)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c)
            XCTAssertEqual(try record.snapshot().competition,"npb-first-team")
            XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:oldYear,in:c).totals.games,old)
        }
    }
    func testMLBProfessionalSixProvenYearsAndAcceptanceAtomicResumeBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try proCareerFixture(role,seasons:7,rating:99),c=store.mainContext
            let offers=try professionalOffers(p,s,c),value=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(value.overseasCareer?.service?.count,6);XCTAssertGreaterThanOrEqual(try s.age(of:p),25)
            XCTAssertTrue(offers.contains {$0.route == .npbFirstTeam});let offer=try XCTUnwrap(offers.first {$0.route == .mlbFirstTeam})
            let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),bytes=row.payload,revision=s.revision
            XCTAssertThrowsError(try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(row.payload,bytes);XCTAssertEqual(s.revision,revision)
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision,in:c)
            p.gameDate=offer.effective;try c.save();XCTAssertEqual(try s.registration(for:p)?.level,"mlb-first-team")
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let fixture = try CareerMatchStore.today(player: p, state: s)
            let record=try CareerMatchStore.start(player:p,state:s,in:c)
            try assertProStadium(record, for: fixture, league: .mlb, teamIDs: CareerTeamDirectory.americanFirstIDs)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:role == .batter ? .watch:.pitch,pitchCode:role == .pitcher ? p.pitches[0].code:nil,in:c)
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,record.payload)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c)
            let completed=record.payload,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c))
            XCTAssertEqual(record.payload,completed);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:GameDate(p.gameDate).year,in:c).totals.games,1)
        }
    }
}

extension CareerCalendarTests {
    func testOverseasRegisteredCalendarStopsAtUnassessedWindowAndContinuesAfterEmptyResult() async throws {
        let (store,p,s,packet)=try acceptance(.batter),c=store.mainContext,offer=try XCTUnwrap(packet.offers.first {$0.route == .college})
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        try OverseasContractStore.register(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        p.gameDate="2030-07-01";try c.save()
        XCTAssertTrue(try OverseasContractStore.needsEvaluation(player:p,calendar:s,in:c))
        let stopped=try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
        XCTAssertEqual(stopped.days,0);XCTAssertEqual(stopped.stop,.evaluation)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c))
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        try OverseasContractStore.evaluate(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        XCTAssertFalse(try OverseasContractStore.needsEvaluation(player:p,calendar:s,in:c))
        XCTAssertTrue(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.evaluations.last?.offers.isEmpty == true)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
        XCTAssertEqual(p.gameDate,"2030-07-02")
    }
}

extension CareerCalendarTests {
    func testProfessionalForeignAcceptanceDiskReopenRetainsServiceAndOldLeagueRecords() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,terms:OverseasOffer!,matches:[Data]=[]
        do {
            let (store,p,s)=try proCareerFixture(.batter,seasons:2,rating:99,legacyURL:url,legacyVersion:15),c=store.mainContext
            id=p.id;terms=try XCTUnwrap(professionalOffers(p,s,c).first {$0.route == .npbFirstTeam})
            matches=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            try OverseasContractStore.decide(player:p,calendar:s,offerID:terms.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        let value=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        XCTAssertTrue(value.overseasCareer?.evaluations.last?.offers.contains(terms) == true)
        XCTAssertEqual(value.overseasCareer?.service?.count,1)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matches)
        p.gameDate=terms.effective;try c.save()
        XCTAssertEqual(try s.registration(for:p)?.level,"npb-first-team")
        XCTAssertEqual(try s.competition(for:p,year:GameDate(terms.effective).year).teamID,terms.teamID)
    }
}

extension CareerCalendarTests {
    func testAmericanOrganizationPromotionBothRolesDoesNotCreateInternationalContract() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,offer)=try overseasOfferFixture(role),c=store.mainContext
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            let year=try GameDate(offer.effective).year
            for (index,fixture) in try s.fixtures(for:p,year:year).filter({$0.isAppearance(for:role)}).enumerated() {
                p.gameDate=fixture.date.description
                var values=PlayerInitialValues(contact:88,power:88,discipline:88,speed:75,defense:80,arm:80)
                values.velocity=88;values.control=88;values.stuff=88;values.stamina=88
                var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? p.positionRaw:"P",values:values,seed:UInt64(9000+index),home:fixture.homeID == offer.teamID,tracked:true)
                match.competition="mlb-development";try match.advance(.automatic)
                let row=try CareerMatchRecord(player:p,fixture:fixture,match:match);row.completed=true;row.rulesVersion="native-match-v2";c.insert(row)
            }
            p.gameDate="\(year)-11-01";p.contact=99;p.power=99;p.discipline=99
            let profile=try XCTUnwrap(PlayerAbilityStore.profile(playerID:p.id,in:c));try profile.grow(.mental,to:99)
            if role == .pitcher {for kind in [TrainingKind.velocity,.control,.stuff,.stamina] {try profile.grow(kind,to:99)};for pitch in p.pitches {pitch.mastery=99}}
            try c.save();try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let original=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),fatigue=p.fatigue
            try OverseasContractStore.promoteAmerican(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let value=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(value.overseasCareer?.evaluations,original.overseasCareer?.evaluations);XCTAssertEqual(value.overseasCareer?.decisions,original.overseasCareer?.decisions)
            XCTAssertEqual(value.overseasCareer?.transitions,original.overseasCareer?.transitions)
            XCTAssertEqual(try s.competition(for:p,year:year).membership?.level,"mlb-development")
            XCTAssertEqual(try s.competition(for:p,year:year+1).membership?.level,"mlb-first-team")
            XCTAssertEqual(try ClubSeasonStore.role(player:p,calendar:s,in:c)?.level,"mlb-development","promotion is not applied before its effective date")
            p.gameDate="\(year+1)-04-01";try c.save()
            let member=try XCTUnwrap(s.registration(for:p));XCTAssertEqual(member.offerID,offer.id);XCTAssertEqual(member.level,"mlb-first-team")
            XCTAssertEqual(member.economicIndex,100);XCTAssertEqual(member.economicEnd,"\(year+2)-03-31");XCTAssertEqual(p.fatigue,fatigue)
            let promoted=try XCTUnwrap(ClubSeasonStore.role(player:p,calendar:s,in:c))
            XCTAssertEqual(promoted.level,"mlb-first-team");XCTAssertEqual(promoted.sourceID,value.overseasCareer?.promotions?.last?.id)
            try ClubSeasonStore.start(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let goal=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoals?.first)
            XCTAssertEqual(goal.role,promoted);XCTAssertEqual(goal.appearances,role == .batter ? 30:6)

        }
    }
}

extension CareerCalendarTests {
    func testOverseasMissingEvidenceShowsPreparationReasonWithoutMutatingJournal() throws {
        let (store,p,s)=try renewalFixture(.batter),c=store.mainContext
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),before=row.payload
        XCTAssertThrowsError(try OverseasContractStore.promoteDomestic(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)) {error in
            XCTAssertTrue(error.localizedDescription.contains("승격 조건"))
        }
        XCTAssertThrowsError(try OverseasContractStore.evaluate(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)) {error in
            XCTAssertTrue(error.localizedDescription.contains("보고서"))
        }
        XCTAssertEqual(row.payload,before);XCTAssertFalse(c.hasChanges)
    }
}

extension CareerCalendarTests {
    private func overseasRenewalFixture(_ role:PlayerRole,route:OverseasRoute = .mlbDevelopment,legacyURL:URL?=nil,fundedIncumbent:Bool=false) throws -> (ModelContainer,CareerPlayer,CareerCalendarState,OverseasOffer) {
        let store:ModelContainer,p:CareerPlayer,s:CareerCalendarState,entry:OverseasOffer
        if route == .mlbDevelopment {
            (store,p,s,entry)=try overseasOfferFixture(role,legacyURL:legacyURL)
        } else {
            (store,p,s)=try proCareerFixture(role,seasons:route == .mlbFirstTeam ? 7:1,rating:99,legacyURL:legacyURL)
            entry=try XCTUnwrap(professionalOffers(p,s,store.mainContext).first {$0.route == route})
        }
        let c=store.mainContext
        try OverseasContractStore.decide(player:p,calendar:s,offerID:entry.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        let firstYear=try GameDate(entry.economicEnd).year-1,club=entry.teamID.components(separatedBy:"-").last!
        // Select a future test window with an incumbent opening before capturing any report.
        let year=try XCTUnwrap((firstYear..<(firstYear+40)).first {year in
            let date=try! GameDate("\(year)-11-01"),period=try! ScoutingPeriod(origin:GameDate(s.originDate),today:date).index
            let seed=p.id.uuidString+"/overseas-market-v1/"+String(period)
            let bits=DomesticSelection.hash(seed+route.id+"/"+club+"/"+entry.roleID)
            // The resume test needs a funded renewal, not merely a vacant roster seat.
            return bits%5 != 0 && (!fundedIncumbent || 300+Int((bits/23)%401) >= 600)
        })
        for (index,fixture) in try s.fixtures(for:p,year:year).filter({$0.isAppearance(for:role)}).enumerated() {
            p.gameDate=fixture.date.description
            var values=PlayerInitialValues(contact:88,power:88,discipline:88,speed:75,defense:80,arm:80)
            values.velocity=88;values.control=88;values.stuff=88;values.stamina=88
            var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? p.positionRaw:"P",values:values,seed:UInt64(year*100+index),home:fixture.homeID == entry.teamID,tracked:true)
            match.competition=entry.membership().level;try match.advance(.automatic)
            let row=try CareerMatchRecord(player:p,fixture:fixture,match:match);row.completed=true;row.rulesVersion="native-match-v2";c.insert(row)
        }
        p.gameDate="\(year)-11-01";p.contact=99;p.power=99;p.discipline=99;p.speed=99;p.defense=99;p.arm=99
        let profile=try XCTUnwrap(PlayerAbilityStore.profile(playerID:p.id,in:c));try profile.grow(.mental,to:99)
        if role == .pitcher {for kind in [TrainingKind.velocity,.control,.stuff,.stamina] {try profile.grow(kind,to:99)};for pitch in p.pitches {pitch.mastery=99}}
        try c.save();try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        return (store,p,s,entry)
    }
    func testOverseasRenewalFreezeAcceptanceAndEffectiveTermsBothRolesAllRoutes() throws {
        for route in OverseasRoute.allCases {for role in PlayerRole.allCases {
            let (store,p,s,entry)=try overseasRenewalFixture(role,route:route),c=store.mainContext
            let old=try XCTUnwrap(s.registration(for:p)),original=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),fatigue=p.fatigue,date=p.gameDate
            let matchBytes=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            XCTAssertTrue(try OverseasContractStore.needsEvaluation(player:p,calendar:s,in:c))
            try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:date,revision:s.revision,in:c)
            XCTAssertFalse(try OverseasContractStore.needsEvaluation(player:p,calendar:s,in:c))
            let review=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.renewalReviews?.last)
            let offer=try XCTUnwrap(review.offer,review.reasons.joined(separator:" / "))
            try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:date,revision:-1,in:c,save:{_ in XCTFail("same window")})
            try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:s.revision,in:c)
            try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:-1,in:c,save:{_ in XCTFail("duplicate")})
            XCTAssertThrowsError(try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:false,date:date,revision:s.revision,in:c))
            XCTAssertEqual(try s.registration(for:p),old)
            let journal=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(journal.overseasCareer?.transitions,original.overseasCareer?.transitions)
            XCTAssertEqual(journal.memberships,original.memberships)
            XCTAssertEqual(journal.overseasCareer?.renewalReviews?.last,review)
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matchBytes)
            p.gameDate=offer.effective;try c.save()
            let updated=try XCTUnwrap(s.registration(for:p))
            XCTAssertEqual(updated.offerID,entry.id);XCTAssertEqual(updated.since,old.since);XCTAssertEqual(updated.teamID,old.teamID)
            XCTAssertEqual(updated.economicEnd,offer.economicEnd);XCTAssertEqual(updated.economicStart,offer.effective);XCTAssertEqual(updated.economicIndex,offer.economicIndex)
            XCTAssertEqual(try s.fixtures(for:p,year:GameDate(p.gameDate).year).count,30)
        }}
    }
    func testOverseasRenewalRollbackStaleExpiryAndRejectionRetainRights() throws {
        let (store,p,s,_)=try overseasRenewalFixture(.pitcher),c=store.mainContext
        try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),bytes=row.payload,revision=s.revision,member=try s.registration(for:p)
        let offer=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.renewalReviews?.last?.offer)
        XCTAssertThrowsError(try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision-1,in:c))
        XCTAssertThrowsError(try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(row.payload,bytes);XCTAssertEqual(s.revision,revision)
        p.gameDate=try GameDate(offer.expires).adding(days:1).description;try c.save()
        XCTAssertThrowsError(try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c))
        p.gameDate=offer.issued;try c.save()
        try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:false,date:p.gameDate,revision:s.revision,in:c)
        p.gameDate=offer.effective;try c.save()
        XCTAssertEqual(try s.registration(for:p),member)
        XCTAssertFalse(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer!.hasPendingRenewal(on:p.gameDate))
    }
    func testOverseasRenewalEmptyReportFreezeAndMultiYearIneligibility() throws {
        let (store,p,s,_)=try overseasRenewalFixture(.batter),c=store.mainContext
        // Frozen report predates lowering abilities; it must not change after training/stat changes.
        let before=try OverseasReportStore.current(player:p,calendar:s,in:c)
        p.contact=1;p.power=1;p.discipline=1;try c.save()
        try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(OverseasReportStore.current(player:p,calendar:s,in:c)),try encoder.encode(before))
        let member=try XCTUnwrap(s.registration(for:p)),date=try GameDate(p.gameDate)
        var long=CareerMembership(offerID:member.offerID,route:member.route,teamID:member.teamID,name:member.name,since:member.since,economicEnd:"\(date.year+3)-03-31",enrollmentEnd:nil,economicIndex:100)
        long.competitionLevel=member.level
        XCTAssertFalse(try OverseasRenewalReview.eligible(long,on:date))
        let report=try XCTUnwrap(before),role=try XCTUnwrap(report.observation.grades.first?.id)
        let empty=try OverseasRenewalReview.make(report:report,member:member,roleID:role,window:XCTUnwrap(ContractEvaluationWindow.containing(date)),on:date,reserved:true)
        XCTAssertNil(empty.offer);XCTAssertTrue(empty.reasons.contains {$0.contains("예약")})
    }
    func testOverseasRenewalLegacyDiskReopenPreservesRawRecords() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,terms:OverseasOffer!,raw:[Data]=[]
        do {
            let (store,p,s,_)=try overseasRenewalFixture(.pitcher,legacyURL:url),c=store.mainContext
            id=p.id;raw=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            terms=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.renewalReviews?.last?.offer)
            try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:terms.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),raw)
        XCTAssertTrue(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer!.hasPendingRenewal(on:p.gameDate))
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.marketEntries(on:p.gameDate).first {$0.id == terms.id}?.status,"수락 · 발효 대기")
        p.gameDate=terms.effective;try c.save();XCTAssertEqual(try s.registration(for:p)?.economicEnd,terms.economicEnd)
    }
}

extension CareerCalendarTests {
    func testOverseasRenewalEmptySampleFreezesAndCalendarStopsAtNovember() async throws {
        for role in PlayerRole.allCases {
            let (store,p,s,entry)=try overseasOfferFixture(role),c=store.mainContext
            try OverseasContractStore.decide(player:p,calendar:s,offerID:entry.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            let year=try GameDate(entry.effective).year
            p.gameDate="\(year)-10-31";s.actionDate=nil;try c.save()
            let summary=try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
            XCTAssertEqual(summary.stop,.evaluation);XCTAssertEqual(p.gameDate,"\(year)-11-01")
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let review=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.renewalReviews?.last)
            XCTAssertNil(review.offer);XCTAssertTrue(review.reasons.contains {$0.contains("동일 환경")})
            XCTAssertFalse(try OverseasContractStore.needsEvaluation(player:p,calendar:s,in:c))
            try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:-1,in:c,save:{_ in XCTFail("empty result also fixed")})
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.renewalReviews?.last,review)
        }
    }
    func testOverseasRenewalNextSeasonResumeAndOneTimeResultBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,_)=try overseasRenewalFixture(role,fundedIncumbent:true),c=store.mainContext
            try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let review=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.renewalReviews?.last)
            let terms=try XCTUnwrap(review.offer,review.reasons.joined(separator:" / "))
            try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:terms.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            p.gameDate=terms.effective;try c.save();try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let record=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:role == .batter ? .watch:.pitch,pitchCode:role == .pitcher ? p.pitches[0].code:nil,in:c)
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,record.payload)
            let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),before=row.payload
            XCTAssertThrowsError(try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c))
            XCTAssertEqual(row.payload,before)
            try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c)
            let bytes=record.payload,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c))
            XCTAssertEqual(record.payload,bytes);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertEqual(try CareerSeasonStore.load(player:p,state:s,year:GameDate(p.gameDate).year,in:c).totals.games,1)
        }
    }
    func testOverseasRenewalProjectionKeepsPromotionAndEconomicChronology() throws {
        let (store,p,s,_)=try overseasRenewalFixture(.pitcher),c=store.mainContext
        try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        var owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        let review=try XCTUnwrap(owner.overseasCareer?.renewalReviews?.last),terms=try XCTUnwrap(review.offer)
        try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:terms.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        XCTAssertThrowsError(try OverseasContractStore.promoteAmerican(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c))
        owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        // Projection unit test: an older minor renewal cannot overwrite a later major placement.
        let start=try GameDate(terms.effective).anniversary(in:GameDate(terms.effective).year+1)
        let promotion=CareerLevelPromotion(id:"projection-only",sourceOfferID:review.source.offerID,reportID:review.reportID,date:start.adding(days:-150).description,effective:start.description,fromLevel:"mlb-development",toLevel:"mlb-first-team",teamID:review.source.teamID.replacingOccurrences(of:"us-dev-",with:"us-pro-"),h:99,sampleCount:100,roleID:"starter")
        owner.overseasCareer?.promotions=[promotion]
        let promoted=try owner.projected(review.source,on:start)
        XCTAssertEqual(promoted.level,"mlb-first-team");XCTAssertEqual(promoted.economicStart,start.description)
        XCTAssertEqual(promoted.economicEnd,start.anniversary(in:start.year+1).adding(days:-1).description)
        XCTAssertEqual(promoted.economicIndex,100)
    }
    func testOverseasRenewalPendingTrainingAndEvaluationSaveFailureDoNotWrite() throws {
        let (store,p,s,_)=try overseasRenewalFixture(.batter),c=store.mainContext
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),before=row.payload,revision=s.revision
        XCTAssertThrowsError(try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(row.payload,before);XCTAssertEqual(s.revision,revision)
        _ = try CareerTrainingStore.start(player:p,state:s,kind:.contact,in:c)
        XCTAssertThrowsError(try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c))
        XCTAssertEqual(row.payload,before)
    }
}

extension CareerCalendarTests {
    private func overseasReleaseFixture(_ role:PlayerRole,route:OverseasRoute = .mlbDevelopment,released:Bool=true,legacyURL:URL?=nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState,CareerMembership) {
        let (store,p,s,_)=try overseasRenewalFixture(role,route:route,legacyURL:legacyURL),c=store.mainContext
        try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let member=try XCTUnwrap(s.registration(for:p)),state=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer)
        let review=try XCTUnwrap(state.renewalReviews?.last)
        if let offer=review.offer {try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:false,date:p.gameDate,revision:s.revision,in:c)}
        p.gameDate=max(review.window.end.adding(days:1),try GameDate(member.economicEnd).adding(days:1)).description
        try c.save()
        if released {try OverseasContractStore.release(player:p,calendar:s,membershipID:member.offerID,date:p.gameDate,revision:s.revision,in:c)}
        return (store,p,s,member)
    }
    func testOverseasReleaseIsExplicitAndKeepsAllRoutesHistoryAndRecords() throws {
        for route in OverseasRoute.allCases {
            let (store,p,s,member)=try overseasReleaseFixture(.pitcher,route:route,released:false),c=store.mainContext
            let before=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),bytes=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),date=p.gameDate,fatigue=p.fatigue
            XCTAssertNotNil(try s.registration(for:p));XCTAssertTrue(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer!.releases == nil)
            try OverseasContractStore.release(player:p,calendar:s,membershipID:member.offerID,date:date,revision:s.revision,in:c)
            let after=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertNil(try s.registration(for:p));XCTAssertEqual(after.overseasCareer?.transitions,before.overseasCareer?.transitions)
            XCTAssertEqual(after.overseasCareer?.renewalReviews,before.overseasCareer?.renewalReviews);XCTAssertEqual(after.memberships,before.memberships)
            XCTAssertEqual(after.membershipHistory().last?.releasedOn,date);XCTAssertEqual(after.retryReleases.last?.membershipOfferID,member.offerID)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),bytes);XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
            try OverseasContractStore.release(player:p,calendar:s,membershipID:member.offerID,date:date,revision:-1,in:c,save:{_ in XCTFail("duplicate")})
        }
    }
    func testOverseasReleaseRejectsEarlyAcceptedRenewalStaleAndSaveFailure() throws {
        let (store,p,s,_)=try overseasRenewalFixture(.batter),c=store.mainContext
        try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),member=try XCTUnwrap(s.registration(for:p)),offer=try XCTUnwrap(owner.overseasCareer?.renewalReviews?.last?.offer)
        XCTAssertThrowsError(try OverseasContractStore.release(player:p,calendar:s,membershipID:member.offerID,date:p.gameDate,revision:s.revision,in:c))
        try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        p.gameDate=try GameDate(member.economicEnd).adding(days:1).description;try c.save()
        XCTAssertThrowsError(try OverseasContractStore.release(player:p,calendar:s,membershipID:member.offerID,date:p.gameDate,revision:s.revision,in:c))
        let (other,q,t,source)=try overseasReleaseFixture(.pitcher,released:false),d=other.mainContext
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:q,in:d)),raw=row.payload,revision=t.revision
        XCTAssertThrowsError(try OverseasContractStore.release(player:q,calendar:t,membershipID:source.offerID,date:q.gameDate,revision:revision-1,in:d))
        XCTAssertThrowsError(try OverseasContractStore.release(player:q,calendar:t,membershipID:source.offerID,date:q.gameDate,revision:revision,in:d,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(row.payload,raw);XCTAssertEqual(t.revision,revision);XCTAssertEqual(try t.registration(for:q),source)
        _ = try CareerTrainingStore.start(player:q,state:t,pitchCode:q.pitches[0].code,in:d)
        XCTAssertThrowsError(try OverseasContractStore.release(player:q,calendar:t,membershipID:source.offerID,date:q.gameDate,revision:t.revision,in:d))
    }
    func testOverseasReleaseCertificationReentryAndNextMatchResumeBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,source)=try overseasReleaseFixture(role),c=store.mainContext
            let original=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            let row=try CertificationStore.start(player:p,calendar:s,in:c)
            try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c)
            XCTAssertEqual(try CertificationStore.start(player:p,calendar:s,in:c).payload,row.payload)
            while !row.completed {try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c)}
            let result=try row.snapshot(),certificate=try XCTUnwrap(result.assessment),raw=row.payload
            XCTAssertTrue(certificate.passed);XCTAssertEqual(result.releaseOfferID,source.offerID)
            p.gameDate=result.window.start.description;try c.save();try ContractEvaluationStore.registerCurrent(in:c)
            let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first {$0.key == CareerContractEvaluation.key(p.id,result.window.id)})
            let snapshot=try evaluation.snapshot(player:p,calendar:s)
            XCTAssertEqual(snapshot.retry?.certificate,certificate)
            let packet=try XCTUnwrap(ContractOfferStore.records(player:p,calendar:s,in:c).first {$0.key == evaluation.key}).snapshot(evaluation:evaluation,player:p,calendar:s)
            let offer=try XCTUnwrap(packet.offers.first)
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try s.registration(for:p)?.level,"domestic-development")
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),original);XCTAssertEqual(row.payload,raw)
            let fixture=try XCTUnwrap(s.upcoming(for:p).first {$0.isAppearance(for:role)})
            p.gameDate=fixture.date.description;s.actionDate=nil;try c.save()
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let match=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:match,revision:match.revision,input:role == .batter ? .watch:.pitch,pitchCode:role == .pitcher ? p.pitches[0].code:nil,in:c)
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,match.payload)
            try CareerMatchStore.advance(player:p,state:s,record:match,revision:match.revision,input:.automatic,in:c)
            let saved=match.payload,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:match,revision:match.revision,input:.automatic,in:c))
            XCTAssertEqual(match.payload,saved);XCTAssertEqual(p.fatigue,fatigue)
        }
    }
    func testOverseasReleaseDiskReopenKeepsSourceAndUnfinishedCertification() throws {
        var stage="fixture"
        do {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,bytes:Data!,source:CareerMembership!
        do {
            let (store,p,_,member)=try overseasReleaseFixture(.batter,legacyURL:url),c=store.mainContext
            id=p.id;source=member
            XCTAssertFalse(c.hasChanges,"foreign fixture must be saved")
        }
        // Legacy fixture is V12; open the product container to migrate to V13 before certification.
        do {
            stage="migration"
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
            stage="migrated journal"
            _ = try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            stage="certificate start"
            let row=try CertificationStore.start(player:p,calendar:s,in:c)
            stage="certificate advance"
            try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c);bytes=row.payload
        }
        stage="reopen"
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        XCTAssertFalse(c.hasChanges,"reopened context")
        let resumed=try CertificationStore.start(player:p,calendar:s,in:c)
        XCTAssertNil(try s.registration(for:p));XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.releases?.last?.source,source)
        XCTAssertEqual(resumed.payload,bytes)
        XCTAssertFalse(c.hasChanges,"read-only journal must not leave changes")
        XCTAssertEqual(try CertificationStore.start(player:p,calendar:s,in:c).payload,bytes)
        } catch {XCTFail("\(stage): \(String(reflecting:error))")}
    }
}

extension CareerCalendarTests {
    private func faFixture(_ role:PlayerRole,route:OverseasRoute = .npbFirstTeam,legacyURL:URL?=nil,
                           collectService: Bool = true) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let (store,p,s,_)=try overseasRenewalFixture(role,route:route,legacyURL:legacyURL),c=store.mainContext
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),member=try XCTUnwrap(s.registration(for:p)),start=try GameDate(p.gameDate).year+1
        let existing=try FASeasonEvidence.collect(owner:owner,role:role,on:GameDate(p.gameDate),rows:c.fetch(FetchDescriptor<CareerMatchRecord>())).filter {$0.level == member.level}.count
        let missing=FADeclaration.minimum(member.level)-existing
        for year in start..<(start+missing) {
            var totals=PersonalSeasonTotals()
            for (index,fixture) in try SeasonSchedule.fixtures(year:year,schoolIDs:CareerTeamDirectory.teams(level:member.level)).filter({$0.includes(member.teamID) && $0.isAppearance(for:role)}).enumerated() {
                p.gameDate=fixture.date.description
                var values=PlayerInitialValues(contact:88,power:88,discipline:88,speed:75,defense:80,arm:80)
                values.velocity=88;values.control=88;values.stuff=88;values.stamina=88
                var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? p.positionRaw:"P",values:values,seed:UInt64(year*100+index),home:fixture.homeID == member.teamID,tracked:true)
                match.competition=member.level;try match.advance(.automatic)
                let row=try CareerMatchRecord(verificationPlayerID:p.id,teamID:member.teamID,fixture:fixture,match:match,fatigue:p.fatigue);c.insert(row)
                try totals.add(match.line)
                if role == .batter ? totals.line.plateAppearances >= 100:totals.line.pitchingOuts >= 75 {break}
            }
        }
        p.gameDate="\(start+missing-1)-11-01";try c.save()
        if collectService {
            try OverseasContractStore.collectFAService(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        }
        return (store,p,s)
    }

    func testV198OverseasFANoticeReplacesTheWindowPauseAndResumesForBothLeagues() async throws {
        for route in [OverseasRoute.npbFirstTeam, .mlbFirstTeam] {
            let (store, player, calendar) = try faFixture(.pitcher, route: route, collectService: false)
            let context = store.mainContext
            let date = try GameDate(player.gameDate)
            let initial = try XCTUnwrap(ContractRegistrationStore.journal(player: player, calendar: calendar, in: context).overseasCareer)
            let member = try XCTUnwrap(calendar.registration(for: player))
            let row = try XCTUnwrap(ContractRegistrationStore.row(player: player, in: context))
            let original = row.payload
            let revision = calendar.revision
            let originalFatigue = player.fatigue
            XCTAssertNil(initial.faService)
            XCTAssertTrue(try OverseasContractStore.needsEvaluation(player: player, calendar: calendar, in: context))

            do {
                _ = try await CalendarProgression.advanceOffDays(player: player, state: calendar, in: context,
                    save: { _ in throw MatchError.invalidRecord })
                XCTFail("Failed notice save must not pause successfully")
            } catch let failure as CalendarAdvanceFailure {
                XCTAssertEqual(failure.summary.stop, .failed)
                XCTAssertEqual(failure.summary.lastSavedDate, date.description)
            }
            XCTAssertEqual(row.payload, original)
            XCTAssertEqual(calendar.revision, revision)

            let paused = try await CalendarProgression.advanceOffDays(player: player, state: calendar, in: context)
            XCTAssertEqual(paused.stop, .overseasFA)
            XCTAssertEqual(paused.days, 0)
            XCTAssertEqual(paused.lastSavedDate, date.description)
            XCTAssertEqual(player.fatigue, originalFatigue)

            let fresh = ModelContext(store)
            let reopenedPlayer = try XCTUnwrap(fresh.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == player.id })
            let reopenedCalendar = try XCTUnwrap(fresh.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
            let reopened = try XCTUnwrap(ContractRegistrationStore.journal(player: reopenedPlayer, calendar: reopenedCalendar,
                                                                            in: fresh).overseasCareer)
            let notice = try XCTUnwrap(OverseasContractStore.deliveredFANotice(player: reopenedPlayer, calendar: reopenedCalendar, in: fresh))
            XCTAssertEqual(reopened.faNotices, [notice])
            XCTAssertEqual(notice.level, member.level)
            XCTAssertEqual(notice.sourceOfferID, member.offerID)
            XCTAssertEqual(notice.deadline, date.adding(days: 13))
            XCTAssertEqual(reopened.faService?.filter { $0.level == member.level }.count, FADeclaration.minimum(member.level))
            XCTAssertEqual(reopened.service, initial.service)
            XCTAssertEqual(reopened.renewalReviews, initial.renewalReviews)
            XCTAssertNil(reopened.faDeclarations)
            XCTAssertFalse(try OverseasContractStore.needsEvaluation(player: reopenedPlayer, calendar: reopenedCalendar, in: fresh))
            XCTAssertFalse(try OverseasContractStore.recordFANoticeIfDue(player: reopenedPlayer, calendar: reopenedCalendar,
                in: fresh, save: { _ in XCTFail("A repeated pause must not write") }))

            let resumed = try await Task { @MainActor in
                try await CalendarProgression.advanceOffDays(player: reopenedPlayer, state: reopenedCalendar,
                    in: fresh, onDaySaved: { _ in withUnsafeCurrentTask { $0?.cancel() } })
            }.value
            XCTAssertEqual(resumed.stop, .cancelled)
            XCTAssertEqual(resumed.lastSavedDate, date.adding(days: 1).description)
            XCTAssertEqual(resumed.days, 1)
            XCTAssertFalse(try OverseasContractStore.needsEvaluation(player: reopenedPlayer, calendar: reopenedCalendar, in: fresh))

            try OverseasContractStore.declareFA(player: reopenedPlayer, calendar: reopenedCalendar,
                date: reopenedPlayer.gameDate, revision: reopenedCalendar.revision, in: fresh)
            XCTAssertTrue(try OverseasContractStore.needsEvaluation(player: reopenedPlayer, calendar: reopenedCalendar, in: fresh))
            let declared = try XCTUnwrap(ContractRegistrationStore.journal(player: reopenedPlayer,
                calendar: reopenedCalendar, in: fresh).overseasCareer?.faDeclarations?.first)
            reopenedPlayer.gameDate = try GameDate(declared.effective).adding(days: 214).description
            try fresh.save()
            XCTAssertNil(try reopenedCalendar.registration(for: reopenedPlayer))
            XCTAssertFalse(try OverseasContractStore.recordFANoticeIfDue(player: reopenedPlayer, calendar: reopenedCalendar,
                in: fresh, save: { _ in XCTFail("An unaffiliated player must not receive a league notice") }))
        }
    }

    func testFAServiceSeparatesLeaguesRequiresRegistrationSampleAndExactThreshold() throws {
        let (store,p,s)=try faFixture(.pitcher,route:.mlbFirstTeam),c=store.mainContext
        let journal=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),member=try XCTUnwrap(s.registration(for:p)),service=try XCTUnwrap(journal.overseasCareer?.faService)
        XCTAssertEqual(service.filter {$0.level == "mlb-first-team"}.count,6);XCTAssertEqual(service.filter {$0.level == "npb-first-team"}.count,0)
        XCTAssertThrowsError(try FADeclaration.make(member:member,on:GameDate(p.gameDate),service:Array(service.dropLast())))
        let all=try c.fetch(FetchDescriptor<CareerMatchRecord>())
        let withoutLast=all.filter {!$0.gameDate.hasPrefix(String(service.last!.year))}
        XCTAssertEqual(try FASeasonEvidence.collect(owner:journal,role:p.role,on:GameDate(p.gameDate),rows:withoutLast).count,5)
        XCTAssertThrowsError(try FADeclaration.make(member:member,on:GameDate("\(GameDate(p.gameDate).year)-04-01"),service:service))

        let raw=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),fatigue=p.fatigue,date=p.gameDate
        try OverseasContractStore.declareFA(player:p,calendar:s,date:date,revision:s.revision,in:c)
        XCTAssertEqual(try s.registration(for:p),member)
        let state=try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer!,fa=try XCTUnwrap(state.faDeclarations?.last)
        XCTAssertNil(state.releases);XCTAssertEqual(fa.service,service)
        try OverseasContractStore.declareFA(player:p,calendar:s,date:date,revision:-1,in:c,save:{_ in XCTFail("repeat declaration")})
        XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),raw)
        p.gameDate=fa.effective;try c.save();XCTAssertNil(try s.registration(for:p))
        XCTAssertTrue(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).retryReleases.isEmpty)
        XCTAssertNil(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).activeRetryRelease)
        XCTAssertThrowsError(try CertificationStore.start(player:p,calendar:s,in:c))

    }
    func testNPBFABothRolesCreatesFrozenProfessionalOffersAndPreservesNextMatchOnce() throws {
        for role in PlayerRole.allCases {
            var stage="fixture"
            do {
            let (store,p,s)=try faFixture(role),c=store.mainContext
            stage="journal"
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(owner.overseasCareer?.faService?.filter {$0.level == "npb-first-team"}.count,9)
            let registration=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),before=registration.payload,revision=s.revision
            XCTAssertThrowsError(try OverseasContractStore.declareFA(player:p,calendar:s,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(registration.payload,before);XCTAssertEqual(s.revision,revision)
            stage="declare"
            try OverseasContractStore.declareFA(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertTrue(try OverseasContractStore.needsEvaluation(player:p,calendar:s,in:c))
            stage="report"
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            stage="evaluation"
            try OverseasContractStore.evaluate(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let evaluation=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.evaluations.last)
            XCTAssertFalse(try OverseasContractStore.needsEvaluation(player:p,calendar:s,in:c))
            XCTAssertEqual(evaluation.version,3);XCTAssertNotNil(evaluation.mobility?.fa);XCTAssertNil(evaluation.mobility?.release)
            let offer=try XCTUnwrap(evaluation.offers.first,evaluation.reasons.joined(separator:" / "))
            try OverseasContractStore.evaluate(player:p,calendar:s,date:p.gameDate,revision:-1,in:c,save:{_ in XCTFail("same window")})
            stage="accept"
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            stage="effective"
            p.gameDate=offer.effective;try c.save()
            XCTAssertEqual(try s.registration(for:p)?.teamID,offer.teamID)
            XCTAssertEqual(try s.fixtures(for:p,year:GameDate(p.gameDate).year).count,30)
            stage="match"
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let row=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:role == .batter ? .watch:.pitch,pitchCode:role == .pitcher ? p.pitches[0].code:nil,in:c)
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,row.payload)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let raw=row.payload,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            XCTAssertEqual(row.payload,raw);XCTAssertEqual(p.fatigue,fatigue)
            } catch {XCTFail("\(role) \(stage): \(String(reflecting:error))")}
        }
    }
    func testReleasedProfessionalCanReenterWithoutReceivingFAQualification() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,source)=try overseasReleaseFixture(role,route:.npbFirstTeam),c=store.mainContext
            let date=try GameDate(p.gameDate)
            p.gameDate=try CertificationStore.target(on:date).start.description;try c.save()
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            try OverseasContractStore.collectFAService(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            try OverseasContractStore.evaluate(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let state=try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer!,evaluation=try XCTUnwrap(state.evaluations.last)
            XCTAssertEqual(evaluation.version,3);XCTAssertNil(state.faDeclarations);XCTAssertEqual(evaluation.mobility?.release?.source,source)
            XCTAssertTrue(evaluation.offers.allSatisfy {$0.route == .npbFirstTeam})
            let offer=try XCTUnwrap(evaluation.offers.first,evaluation.reasons.joined(separator:" / "))
            let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),before=row.payload,revision=s.revision
            XCTAssertThrowsError(try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(row.payload,before);XCTAssertEqual(s.revision,revision)
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:revision,in:c)
            p.gameDate=offer.effective;try c.save();XCTAssertEqual(try s.registration(for:p)?.level,"npb-first-team")
        }
    }
}

extension CareerCalendarTests {
    func testFADiskReopenPreservesDeclarationAndFrozenMobilityOffer() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,offer:OverseasOffer!,declaration:FADeclaration!,records:[Data]=[]
        do {
            let (store,p,s)=try faFixture(.pitcher,legacyURL:url),c=store.mainContext
            id=p.id;records=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            try OverseasContractStore.declareFA(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            try OverseasContractStore.evaluate(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let state=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer)
            declaration=try XCTUnwrap(state.faDeclarations?.last);offer=try XCTUnwrap(state.evaluations.last?.offers.first)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        let state=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer)
        XCTAssertEqual(state.faDeclarations?.last,declaration);XCTAssertEqual(state.evaluations.last?.offers.first,offer)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),records)
        try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        p.gameDate=offer.effective;try c.save();XCTAssertEqual(try s.registration(for:p)?.teamID,offer.teamID)
    }

    private func v201ReleasedFA(_ route: OverseasRoute, month: Int = 4)
        throws -> (ModelContainer, CareerPlayer, CareerCalendarState) {
        let (store, player, calendar) = try faFixture(.pitcher, route: route)
        let context = store.mainContext
        try OverseasContractStore.declareFA(player: player, calendar: calendar, date: player.gameDate,
            revision: calendar.revision, in: context)
        try OverseasReportStore.capture(player: player, calendar: calendar, date: player.gameDate,
            revision: calendar.revision, in: context)
        let journal = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        let declaration = try XCTUnwrap(journal.overseasCareer?.faDeclarations?.last)
        let year = try GameDate(declaration.effective).year
        player.gameDate = ContractEvaluationWindow(year: year, month: month).start.description
        calendar.actionDate = nil
        try context.save()
        XCTAssertNil(try calendar.registration(for: player))
        try OverseasReportStore.capture(player: player, calendar: calendar, date: player.gameDate,
            revision: calendar.revision, in: context)
        return (store, player, calendar)
    }

    func testV201OverseasFAOpeningDayAcceptancePaysOnceAndUnlocksFirstGameInBothLeagues() throws {
        for route in [OverseasRoute.npbFirstTeam, .mlbFirstTeam] {
            let (store, player, calendar) = try v201ReleasedFA(route)
            let context = store.mainContext
            let date = player.gameDate
            try OverseasContractStore.evaluate(player: player, calendar: calendar, date: date,
                revision: calendar.revision, in: context)
            let before = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
            let evaluation = try XCTUnwrap(before.overseasCareer?.evaluations.last)
            let offer = try XCTUnwrap(evaluation.offers.first { $0.route == route },
                evaluation.reasons.joined(separator: " / "))
            XCTAssertEqual(evaluation.version, 4)
            XCTAssertEqual(offer.startsOnAcceptance, true)
            XCTAssertEqual(offer.effective, date)
            XCTAssertNotEqual(offer.teamID, evaluation.mobility?.source.teamID)
            XCTAssertEqual(offer.salaryStanding?.year, try GameDate(date).year)
            let fee = try XCTUnwrap(offer.signingBonusWon)
            let priorBalance = try before.finances(on: GameDate(date)).balanceWon
            let row = try XCTUnwrap(ContractRegistrationStore.row(player: player, in: context))
            let payload = row.payload
            let revision = calendar.revision
            XCTAssertThrowsError(try OverseasContractStore.decide(player: player, calendar: calendar, offerID: offer.id,
                accept: true, date: date, revision: revision, in: context, save: { _ in throw MatchError.invalidRecord }))
            XCTAssertEqual(row.payload, payload)
            XCTAssertEqual(calendar.revision, revision)
            XCTAssertNil(try calendar.registration(for: player))

            try OverseasContractStore.decide(player: player, calendar: calendar, offerID: offer.id,
                accept: true, date: date, revision: revision, in: context)
            let member = try XCTUnwrap(calendar.registration(for: player))
            XCTAssertEqual(member.teamID, offer.teamID)
            XCTAssertEqual(member.since, date)
            XCTAssertEqual(member.economicEnd, offer.economicEnd)
            let fixture = try CareerMatchStore.today(player: player, state: calendar)
            XCTAssertTrue(fixture.includes(offer.teamID))
            try CalendarProgression.rest(player: player, state: calendar, revision: calendar.revision, in: context)
            let match = try CareerMatchStore.start(player: player, state: calendar, in: context)
            XCTAssertTrue(try match.snapshot().appearance)
            try CareerMatchStore.advance(player: player, state: calendar, record: match, revision: match.revision,
                input: .pitch, pitchCode: player.pitches.first?.code, in: context)
            let played = match.payload

            let reopened = ModelContext(store)
            let savedPlayer = try XCTUnwrap(reopened.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == player.id })
            let savedCalendar = try XCTUnwrap(reopened.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
            XCTAssertEqual(try savedCalendar.registration(for: savedPlayer), member)
            XCTAssertEqual(try CareerMatchStore.start(player: savedPlayer, state: savedCalendar, in: reopened).payload, played)
            try OverseasContractStore.decide(player: savedPlayer, calendar: savedCalendar, offerID: offer.id,
                accept: true, date: date, revision: -1, in: reopened, save: { _ in XCTFail("Repeated acceptance wrote the store") })
            let journal = try ContractRegistrationStore.journal(player: savedPlayer, calendar: savedCalendar, in: reopened)
            XCTAssertEqual(journal.overseasCareer?.transitions.filter { $0.offerID == offer.id }.count, 1)
            XCTAssertEqual(journal.overseasCareer?.evaluations.last, evaluation)
            let money = try journal.finances(on: GameDate(date))
            XCTAssertEqual(money.balanceWon, priorBalance + fee)
            XCTAssertEqual(money.transactions.filter { $0.id == offer.id }.map(\.date), [date])
            XCTAssertFalse(money.pending.contains { $0.id == offer.id })
            let entries = try CareerJournal.load(player: savedPlayer, calendar: savedCalendar,
                schools: SchoolCatalog.load(), in: reopened).flatMap(\.entries)
            XCTAssertFalse(entries.contains { $0.id == "contract/effective/" + offer.id })
            let decisions = entries.filter { $0.id == "contract/decision/" + offer.id }
            XCTAssertEqual(decisions.map { $0.date.description }, [date])
            guard case .contract(let decision) = try XCTUnwrap(decisions.first).destination else {
                return XCTFail("The accepted agreement must open as a contract")
            }
            XCTAssertEqual(decision.title, "계약 수락·발효")
            XCTAssertEqual(decision.documentStatus, "수락 완료 · 발효 완료")
            XCTAssertEqual(decision.dates, [.init(label: "수락·발효일", date: date)])
            XCTAssertFalse(reopened.hasChanges)
        }
    }

    func testV201OverseasFALateAcceptanceUsesDecisionDateInJuly() throws {
        let (store, player, calendar) = try v201ReleasedFA(.npbFirstTeam, month: 7)
        let context = store.mainContext
        try OverseasContractStore.evaluate(player: player, calendar: calendar, date: player.gameDate,
            revision: calendar.revision, in: context)
        let before = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        let evaluation = try XCTUnwrap(before.overseasCareer?.evaluations.last)
        let offer = try XCTUnwrap(evaluation.offers.first { $0.route == .npbFirstTeam },
            evaluation.reasons.joined(separator: " / "))
        let issuance = try GameDate(offer.issued)
        let acceptance = issuance.adding(days: 2)
        XCTAssertEqual(evaluation.version, 4)
        XCTAssertEqual(offer.effective, issuance.description)
        XCTAssertLessThanOrEqual(acceptance.description, offer.expires)
        player.gameDate = acceptance.description
        try context.save()
        try OverseasContractStore.decide(player: player, calendar: calendar, offerID: offer.id,
            accept: true, date: player.gameDate, revision: calendar.revision, in: context)

        let journal = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        XCTAssertEqual(journal.overseasCareer?.evaluations.last, evaluation)
        XCTAssertNil(try journal.current(on: issuance))
        let member = try XCTUnwrap(journal.current(on: acceptance))
        XCTAssertEqual(member.offerID, offer.id)
        XCTAssertEqual(member.since, acceptance.description)
        XCTAssertEqual(member.economicEnd, offer.economicEnd)
        XCTAssertFalse(try journal.finances(on: issuance).transactions.contains { $0.id == offer.id })
        let posted = try journal.finances(on: acceptance).transactions.filter { $0.id == offer.id }
        XCTAssertEqual(posted.map(\.date), [acceptance.description])
        let rows = try CareerJournal.load(player: player, calendar: calendar, schools: SchoolCatalog.load(), in: context)
            .flatMap(\.entries).filter { $0.id == "contract/decision/" + offer.id }
        XCTAssertEqual(rows.map { $0.date.description }, [acceptance.description])
        guard case .contract(let detail) = try XCTUnwrap(rows.first).destination else {
            return XCTFail("The accepted agreement must open as a contract")
        }
        let terms = try XCTUnwrap(detail.terms.first)
        XCTAssertEqual(terms.period, "\(offer.years)시즌 · \(acceptance.description) ~ \(offer.economicEnd)")
    }

    func testV201FrozenVersion3FAOfferAndBonusStillStartNextSeason() throws {
        let (store, player, calendar) = try v201ReleasedFA(.mlbFirstTeam)
        let context = store.mainContext
        let gameDate = try GameDate(player.gameDate)
        var journal = try ContractRegistrationStore.journal(player: player, calendar: calendar, in: context)
        let state = try XCTUnwrap(journal.overseasCareer)
        let mobility = try XCTUnwrap(state.mobility(owner: journal, on: gameDate))
        let report = try XCTUnwrap(OverseasReportStore.current(player: player, calendar: calendar, in: context))
        let evaluation = try OverseasOfferEvaluation.makeMobility(report: report,
            window: XCTUnwrap(ContractEvaluationWindow.containing(gameDate)), on: gameDate,
            registrationDate: state.registrationDate, member: nil, context: mobility, reserved: false, version: 3)
            .limited(to: CareerLifecycleStore.horizon(player: player, calendar: calendar))
            .withSigningBonuses(policy: SigningBonusPolicy.version)
        let offer = try XCTUnwrap(evaluation.offers.first { $0.route == .mlbFirstTeam },
            evaluation.reasons.joined(separator: " / "))
        XCTAssertEqual(evaluation.version, 3)
        XCTAssertNil(offer.startsOnAcceptance)
        XCTAssertEqual(offer.effective, "\(gameDate.year + 1)-04-01")
        journal.overseasCareer?.evaluations.append(evaluation)
        journal.version = 2
        let row = try XCTUnwrap(ContractRegistrationStore.row(player: player, in: context))
        row.payload = try JSONEncoder().encode(journal)
        try context.save()

        try OverseasContractStore.decide(player: player, calendar: calendar, offerID: offer.id,
            accept: true, date: player.gameDate, revision: calendar.revision, in: context)
        let reopened = ModelContext(store)
        let savedPlayer = try XCTUnwrap(reopened.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == player.id })
        let savedCalendar = try XCTUnwrap(reopened.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
        let saved = try ContractRegistrationStore.journal(player: savedPlayer, calendar: savedCalendar, in: reopened)
        XCTAssertEqual(saved.overseasCareer?.evaluations.last, evaluation)
        XCTAssertEqual(saved.overseasCareer?.transitions.last?.destination.since, offer.effective)
        XCTAssertNil(try savedCalendar.registration(for: savedPlayer))
        let pending = try saved.finances(on: gameDate)
        XCTAssertEqual(pending.pending.filter { $0.id == offer.id }.map(\.date), [offer.effective])
        XCTAssertFalse(pending.transactions.contains { $0.id == offer.id })
        let active = try saved.finances(on: GameDate(offer.effective))
        XCTAssertEqual(active.transactions.filter { $0.id == offer.id }.map(\.date), [offer.effective])
        XCTAssertFalse(active.pending.contains { $0.id == offer.id })
        XCTAssertFalse(reopened.hasChanges)
    }

    func testReleasedMajorLeaguerCanReceiveMajorOfferBeforeSixFASeasons() throws {
        let (store,p,s,_)=try overseasReleaseFixture(.pitcher,route:.mlbFirstTeam),c=store.mainContext
        p.gameDate=try CertificationStore.target(on:GameDate(p.gameDate)).start.description;try c.save()
        try OverseasContractStore.collectFAService(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        try OverseasContractStore.evaluate(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let state=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer)
        XCTAssertLessThan(state.faService?.filter {$0.level == "mlb-first-team"}.count ?? 0,6)
        XCTAssertNil(state.faDeclarations);XCTAssertNotNil(state.evaluations.last?.mobility?.release)
        XCTAssertTrue(state.evaluations.last?.offers.contains {$0.route == .mlbFirstTeam} == true)
    }
}


extension CareerCalendarTests {
    func testContractMarketProjectsRetentionDeadlineAndDecisionBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,_)=try overseasRenewalFixture(role),c=store.mainContext
            let date=p.gameDate,fatigue=p.fatigue
            let records=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:date,revision:s.revision,in:c)
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            let state=try XCTUnwrap(owner.overseasCareer),offer=try XCTUnwrap(state.renewalReviews?.last?.offer)
            let row=try XCTUnwrap(state.marketEntries(on:offer.expires).first {$0.id == offer.id})
            XCTAssertTrue(row.retention);XCTAssertEqual(row.status,"검토 가능")
            let expired=try GameDate(offer.expires).adding(days:1).description
            XCTAssertEqual(state.marketEntries(on:expired).first {$0.id == offer.id}?.status,"마감")
            var closed=state
            closed.transitions.append(OverseasTransition(offerID:"projection-only",sourceMembershipID:try owner.current(on:GameDate(date))?.offerID,acceptedDate:date,destination:offer.membership()))
            XCTAssertTrue(closed.renewalClosedByTransfer(offer,on:date))
            XCTAssertEqual(closed.marketEntries(on:date).first {$0.id == offer.id}?.status,"다른 제의 수락 · 종료")
            try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:s.revision,in:c)
            try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:true,date:date,revision:-1,in:c,save:{_ in XCTFail("duplicate")})
            let accepted=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(accepted.overseasCareer?.marketEntries(on:date).first {$0.id == offer.id}?.status,"수락 · 발효 대기")
            XCTAssertEqual(accepted.memberships,owner.memberships)
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),records)
        }
    }
    func testContractMarketEmptyProjectionDoesNotCreateOffers() {
        let state=OverseasCareerJournal()
        XCTAssertTrue(state.marketEntries(on:"2026-11-01").isEmpty)
        XCTAssertEqual(state,OverseasCareerJournal())
        XCTAssertEqual(state.nextMarketWindow(after:try! GameDate("2026-11-14"),hasMembership:true).id,"2027-11")
        XCTAssertEqual(state.nextMarketWindow(after:try! GameDate("2026-11-14"),hasMembership:false).id,"2027-04")
    }
}


extension CareerCalendarTests {
    func testUnifiedMarketDomesticBothRoutesAndDecisionWithoutMutation() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try selectionSeason(role),c=store.mainContext
            try ContractEvaluationStore.registerCurrent(in:c)
            let before=try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload),date=p.gameDate,fatigue=p.fatigue
            let entries=try ContractMarketStore.domestic(player:p,calendar:s,in:c)
            XCTAssertEqual(entries.count,2);XCTAssertTrue(entries.allSatisfy {$0.status == "검토 가능"})
            XCTAssertEqual(Set(entries.map(\.economicLabel)),Set(["연봉지수","선발 지원지수"]))
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:entries[0].id,accept:true,date:date,revision:s.revision,in:c)
            let after=try ContractMarketStore.domestic(player:p,calendar:s,in:c)
            XCTAssertEqual(after.filter {$0.status == "수락 · 발효 완료"}.count,1)
            XCTAssertEqual(after.filter {$0.status == "다른 제의 수락 · 종료"}.count,1)
            XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload),before)
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
        }
    }
}

extension CareerCalendarTests {
    func testCareerTargetsSaveFreezeRollbackAndRoleReadinessBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,_)=try overseasOfferFixture(role),c=store.mainContext
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),report=try XCTUnwrap(owner.overseasReports?.last)
            let catalog=CareerTargetClub.catalog(report),target=try XCTUnwrap(catalog.first)
            XCTAssertTrue(catalog.contains {$0.route == .npbFirstTeam});XCTAssertTrue(catalog.contains {$0.route == nil})
            let date=p.gameDate,fatigue=p.fatigue,revision=s.revision,raw=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            XCTAssertThrowsError(try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:target.id,date:date,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,raw);XCTAssertEqual(s.revision,revision)
            XCTAssertThrowsError(try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:target.id,date:date,revision:-1,in:c))
            try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:target.id,date:date,revision:revision,in:c)
            try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:target.id,date:date,revision:-1,in:c,save:{_ in XCTFail("duplicate")})
            let saved=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(saved.developmentTarget?.clubID,target.id)
            let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
            XCTAssertEqual(try encoder.encode(saved.overseasReports),try encoder.encode(owner.overseasReports))
            let live=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
            let ready=CareerTargetReadiness.make(club:target,live:live,level:"college")
            XCTAssertEqual(ready.currentH,live.grades.first {$0.id == target.roleID}?.score)
            XCTAssertEqual(ready.requiredSample,role == .batter ? 40:45)
            var invalid=saved;invalid.developmentTarget=CareerDevelopmentTarget(reportID:report.id,clubID:"missing",date:date)
            XCTAssertThrowsError(try invalid.validateDevelopment(today:GameDate(date)))
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue)
        }
    }
}

extension CareerCalendarTests {
    func testDevelopmentProjectsUseOnlyNewOfficialAndMatchingCompletedTrainingAndFreezeNextReport() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,_)=try overseasOfferFixture(role),c=store.mainContext
            p.gameDate="2033-03-28";s.actionDate=nil;try c.save()
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let report=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasReports?.last)
            let club=try XCTUnwrap(CareerTargetClub.catalog(report).first {$0.roleID == (role == .batter ? "field":"starter")})
            try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:club.id,date:p.gameDate,revision:s.revision,in:c)
            let original=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,rev=s.revision
            XCTAssertThrowsError(try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:rev,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,original);XCTAssertEqual(s.revision,rev)
            try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:rev,in:c)
            try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:-1,in:c,save:{_ in XCTFail("duplicate")})
            let project=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentProjects?.last)
            XCTAssertEqual(project.training,role == .batter ? .defense:.control)
            let another=try XCTUnwrap(CareerTargetClub.catalog(report).last)
            XCTAssertThrowsError(try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:another.id,date:p.gameDate,revision:s.revision,in:c))
            for day in [0,1,3] {
                p.gameDate=try GameDate(project.start).adding(days:day).description;s.actionDate=nil;try c.save()
                let row=try CareerTrainingStore.start(player:p,state:s,kind:project.training,in:c)
                for _ in 0..<5 {
                    let training=try row.snapshot(),target=training.targets[training.scores.count]
                    let input=TrainingInput(x:target.x,y:target.y)
                    try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:input,in:c)
                }
            }
            let member=try XCTUnwrap(s.registration(for:p))
            let fixture=try XCTUnwrap(s.fixtures(for:p,year:2033).first {$0.isAppearance(for:role) && $0.date.description >= p.gameDate && $0.date.description <= project.end})
            p.gameDate=fixture.date.description;s.actionDate=nil;try c.save()
            var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? p.positionRaw:"P",values:PlayerInitialValues(contact:80,power:80,discipline:80,speed:70,defense:80,arm:80,mental:80,velocity:80,control:80,stuff:80,stamina:80),seed:818,home:fixture.homeID == member.teamID,tracked:true)
            match.competition="college";try match.advance(.automatic)
            let record=try CareerMatchRecord(player:p,fixture:fixture,match:match);record.completed=true;record.rulesVersion="native-match-v2";c.insert(record);try c.save()
            let progress=try CareerProjectStore.progress(project,player:p,on:p.gameDate,in:c)
            XCTAssertEqual(progress.trainingKeys.count,3);XCTAssertEqual(progress.qualitySessions,3)
            XCTAssertEqual(progress.sample,role == .batter ? match.line.plateAppearances:match.line.pitchingOuts)
            XCTAssertEqual(progress.matchKeys,[record.key])
            var excluded=project
            excluded=CareerDevelopmentProject(id:project.id,target:project.target,start:project.start,end:project.end,period:project.period,role:project.role,level:"mlb-first-team",training:project.training,baselineMatches:[],baselineTrainings:progress.trainingKeys,requiredSample:project.requiredSample)
            let ignored=try CareerProjectStore.progress(excluded,player:p,on:p.gameDate,in:c)
            XCTAssertEqual(ignored.sample,0);XCTAssertEqual(ignored.trainingKeys.count,0)
            p.gameDate=try GameDate(project.end).adding(days:5).description;try c.save()
            let fatigue=p.fatigue,revision=s.revision,bytes=record.payload
            let originalJournal=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            XCTAssertThrowsError(try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,originalJournal)
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),review=try XCTUnwrap(owner.developmentReviews?.last)
            XCTAssertEqual(review.progress,progress)
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentReviews?.count,1)
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision);XCTAssertEqual(record.payload,bytes)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentReviews?.count,1)
        }
    }
    func testDevelopmentProjectCompletionBoundaryDoesNotGiveRewards() {
        let complete=CareerProjectProgress(matchKeys:["official"],trainingKeys:["a","b","c"],qualitySessions:2,sample:20,growth:0.1,requiredSample:20)
        XCTAssertTrue(complete.complete)
        XCTAssertFalse(CareerProjectProgress(matchKeys:["official"],trainingKeys:["a","b","c"],qualitySessions:1,sample:20,growth:0.1,requiredSample:20).complete)
        XCTAssertFalse(CareerProjectProgress(matchKeys:["official"],trainingKeys:["a","b","c"],qualitySessions:2,sample:19,growth:0.1,requiredSample:20).complete)
    }
}

extension CareerCalendarTests {
    func testDevelopmentTargetAndProjectV12DiskReopenPreservesAllOriginalRecords() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,target:CareerDevelopmentTarget!,project:CareerDevelopmentProject!,raw:[Data]=[]
        do {
            let (store,p,s,_)=try overseasOfferFixture(.pitcher,legacyURL:url),c=store.mainContext
            id=p.id;raw=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            let report=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasReports?.last),club=try XCTUnwrap(CareerTargetClub.catalog(report).first)
            try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:club.id,date:p.gameDate,revision:s.revision,in:c)
            try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c);target=owner.developmentTarget;project=owner.developmentProjects?.last
            XCTAssertEqual(project.requiredSample,0,"offseason is training observation; no fake official sample")
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        let restored=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        XCTAssertEqual(restored.developmentTarget,target);XCTAssertEqual(restored.developmentProjects?.last,project)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),raw)
        XCTAssertEqual(restored.activeProject(on:p.gameDate),project)
    }
}

extension CareerCalendarTests {
    func testMatchPreparationPreservesRNGResumeAndOneTimeResultsBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,packet)=try acceptance(role),c=store.mainContext
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:packet.offers[0].id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let analysis=try CareerMatchStore.opposition(player:p,state:s),date=p.gameDate,rev=s.revision,fatigue=p.fatigue
            XCTAssertEqual(analysis,try CareerMatchStore.opposition(player:p,state:s))
            let choice:MatchPlanChoice=role == .batter ? .onBase:.control
            XCTAssertThrowsError(try CareerMatchStore.startPrepared(player:p,state:s,choice:choice,date:date,revision:-1,in:c))
            XCTAssertThrowsError(try CareerMatchStore.startPrepared(player:p,state:s,choice:choice,date:date,revision:rev,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(s.revision,rev);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertNil(try CareerMatchStore.record(player:p,fixture:CareerMatchStore.today(player:p,state:s),in:c))
            let row=try CareerMatchStore.startPrepared(player:p,state:s,choice:choice,date:date,revision:rev,in:c)
            let initial=try row.snapshot();XCTAssertEqual(initial.preparation?.analysis,analysis)
            var plain=initial,planned=initial;plain.preparation=nil
            try plain.advance(.automatic);try planned.advance(.automatic);planned.preparation=nil
            XCTAssertEqual(plain,planned,"planning is a goal, not a hidden probability/RNG bonus")
            let alternative:MatchPlanChoice=role == .batter ? .power:.innings
            XCTAssertThrowsError(try CareerMatchStore.startPrepared(player:p,state:s,choice:alternative,date:date,revision:s.revision,in:c))
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:role == .batter ? .watch:.pitch,pitchCode:role == .pitcher ? p.pitches[0].code:nil,in:c)
            let bytes=row.payload
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,bytes)
            XCTAssertEqual(try CareerMatchStore.startPrepared(player:p,state:s,choice:choice,date:date,revision:-1,in:c).payload,bytes)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(row.payload,bytes)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let result=try row.snapshot(),raw=row.payload,after=p.fatigue
            XCTAssertNotNil(MatchPlanOutcome.make(match:result));XCTAssertEqual(result.preparation?.choice,choice)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            XCTAssertEqual(row.payload,raw);XCTAssertEqual(p.fatigue,after)
        }
    }
    func testGamePlanReportEvidenceFreezesOnceAndRollsBackWithReportBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,packet)=try acceptance(role),c=store.mainContext
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:packet.offers[0].id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let row=try CareerMatchStore.startPrepared(player:p,state:s,choice:role == .batter ? .contact:.strikeout,date:p.gameDate,revision:s.revision,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let raw=row.payload
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertNil(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).gamePlanReports,"same-period reports stay frozen")
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;try c.save()
            let before=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,rev=s.revision,fatigue=p.fatigue
            XCTAssertThrowsError(try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,before)
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),proof=try XCTUnwrap(owner.gamePlanReports?.first)
            XCTAssertEqual(proof.results.map(\.matchKey),[row.key])
            XCTAssertEqual(proof.results.first?.outcome,MatchPlanOutcome.make(match:try row.snapshot()))
            XCTAssertEqual(proof.results.first?.mode,.automatic)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).gamePlanReports,[proof])
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;try c.save()
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).gamePlanReports,[proof])
            XCTAssertEqual(row.payload,raw);XCTAssertEqual(s.revision,rev);XCTAssertEqual(p.fatigue,fatigue)
        }
    }
    func testGamePlanOutcomeMinimumSamplesAndAllPlanThresholds() throws {
        for role in PlayerRole.allCases {
            var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? "SS":"P",values:PlayerArchetype.initial(for:role).values,seed:101,home:true,tracked:true)
            let roster=MatchNPCFielders.make(year:2030,competition:"highschool",homeID:"home",awayID:"away")
            for choice in MatchPlanChoice.choices(role.rawValue) {
                match.preparation=MatchPreparation(version:1,fixtureID:"test",choice:choice,analysis:MatchOppositionAnalysis.make(roster:roster,isHome:true))
                match.completed=false;XCTAssertNil(MatchPlanOutcome.make(match:match))
                match.completed=true;match.line=MatchLine()
                XCTAssertEqual(MatchPlanOutcome.make(match:match)?.label,"개인 표본 부족")
                match.line.plateAppearances=3;match.line.hits=1;match.line.homeRuns=1
                match.line.pitchingOuts=18;match.line.pitchingStrikeouts=3
                XCTAssertEqual(MatchPlanOutcome.make(match:match)?.label,"계획 달성")
                match.line.strikeouts=2;match.line.pitchingWalks=2;match.line.runsAllowed=4
                XCTAssertNotEqual(MatchPlanOutcome.make(match:match)?.label,"계획 달성")
            }
        }
    }
    func testPlannedMatchV12DiskReopenKeepsSnapshotAndLegacyMigration() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store")
        // Write the old model types into V12; current CareerStore.create inserts V15 Player/PitchMastery.
        let original=try autoreleasepool { () throws -> (UUID,Data,MatchPreparation) in
            let schema=Schema(versionedSchema:CareerSchemaV12.self)
            let legacy=try ModelContainer(for:schema,configurations:[ModelConfiguration("Career",schema:schema,url:url,cloudKitDatabase:.none)])
            let context=legacy.mainContext;context.autosaveEnabled=false
            let schools=try SchoolCatalog.load();var draft=PlayerDraft();draft.role = .pitcher;draft.schoolID="hs-ref-001"
            let oldPlayer=CareerSchemaV1.Player(draft:draft,school:try XCTUnwrap(schools.first {$0.id==draft.schoolID}))
            let mastery=Dictionary(uniqueKeysWithValues:oldPlayer.pitches.map {($0.code,$0.mastery)})
            context.insert(oldPlayer)
            let projection=CareerPlayer(draft:draft,school:try XCTUnwrap(schools.first {$0.id==draft.schoolID}));projection.id=oldPlayer.id
            let state=CareerCalendarState(player:projection,schools:schools,legacySave:false)
            let fixture=try XCTUnwrap(state.fixtures(for:projection,year:2026).first {$0.isAppearance(for:.pitcher)})
            projection.gameDate=fixture.date.description;oldPlayer.gameDate=projection.gameDate;state.actionDate=projection.gameDate
            var match=CareerMatch(random:91,isHome:fixture.homeID==projection.schoolID,role:"pitcher",appearance:true,
                contact:65,power:75,discipline:60,mastery:mastery)
            let roster=MatchNPCFielders.make(year:2026,competition:"highschool",homeID:fixture.homeID,awayID:fixture.awayID)
            match.controlVersion=2;match.npcFielders=roster
            match.battedBallVersion=1;match.detailedFieldVersion=5;match.fieldPlays=[];match.runnerProfiles=[nil,nil,nil]
            let preparation=MatchPreparation(version:1,fixtureID:fixture.id,choice:.innings,
                analysis:MatchOppositionAnalysis.make(roster:roster,isHome:match.isHome,attack:nil))
            match.preparation=preparation;match.settle()
            try match.advance(.pitch,pitchCode:"four-seam",control:ManualMatchInput(release:0.68))
            XCTAssertFalse(match.completed)
            let row=try CareerMatchRecord(player:projection,fixture:fixture,match:match)
            context.insert(state);context.insert(row);try context.save()
            return (oldPlayer.id,row.payload,preparation)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,id=original.0
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id==id})
        let state=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID==id})
        let row=try CareerMatchStore.start(player:p,state:state,in:c)
        XCTAssertEqual(row.payload,original.1);XCTAssertEqual(try row.snapshot().preparation,original.2)
        try CareerMatchStore.advance(player:p,state:state,record:row,revision:row.revision,input:.automatic,in:c)
        XCTAssertNotNil(MatchPlanOutcome.make(match:try row.snapshot()))
    }
}

extension CareerCalendarTests {
    private func goalSpecialFixture(_ role:PlayerRole,legacyURL:URL?=nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let (store,p,s,_)=try overseasOfferFixture(role,legacyURL:legacyURL),c=store.mainContext
        if role == .batter {p.defense=20;p.arm=80;p.speed=80;try c.save()}
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),report=try XCTUnwrap(owner.overseasReports?.last)
        let club=try XCTUnwrap(CareerTargetClub.catalog(report).first {$0.roleID == (role == .batter ? "field":"starter")})
        try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:club.id,date:p.gameDate,revision:s.revision,in:c)
        return (store,p,s)
    }
    private func finishSpecialTraining(_ row:CareerTrainingRecord,_ p:CareerPlayer,_ s:CareerCalendarState,_ c:ModelContext) throws {
        while !row.completed {
            let value=try row.snapshot(),target=value.targets[value.scores.count]
            if value.isSkillDrill {
                let drill = value.selectedKind == .power ? SkillDrillInput(phase:0.5) : value.selectedKind == .velocity ? SkillDrillInput(beats:[0.65,1.35,2.05]) : SkillDrillInput(trace:SkillDrillRules.curve(target))
                try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(drill:drill),in:c)
                continue
            }
            try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(x:target.x,y:target.y),in:c)
        }
    }
    func testGoalSpecialTrainingAtomicResumeDailyFatigueAndGrowthOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try goalSpecialFixture(role),c=store.mainContext,date=p.gameDate,fatigue=p.fatigue,revision=s.revision
            let old=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            XCTAssertThrowsError(try GoalSpecialStore.startTraining(player:p,calendar:s,date:date,revision:-1,in:c))
            XCTAssertThrowsError(try GoalSpecialStore.startTraining(player:p,calendar:s,date:date,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,old);XCTAssertEqual(s.revision,revision);XCTAssertNil(try CareerTrainingStore.record(player:p,in:c))
            let row=try GoalSpecialStore.startTraining(player:p,calendar:s,date:date,revision:revision,in:c)
            XCTAssertEqual(try row.snapshot().selectedKind,role == .batter ? .defense:.control)
            XCTAssertEqual(try row.snapshot().calendarRevision,s.revision)
            XCTAssertEqual(try GoalSpecialStore.startTraining(player:p,calendar:s,date:date,revision:-1,in:c).key,row.key)
            XCTAssertThrowsError(try GoalSpecialStore.startAssessment(player:p,calendar:s,date:date,revision:s.revision,in:c))
            let first=try row.snapshot().targets[0]
            try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(x:first.x,y:first.y),in:c)
            XCTAssertEqual(try CareerTrainingStore.record(player:p,in:c)?.snapshot().scores.count,1)
            try finishSpecialTraining(row,p,s,c)
            let result=try row.snapshot(),raw=row.payload,after=p.fatigue
            XCTAssertEqual(result.average,100);XCTAssertTrue(result.gain>0);XCTAssertEqual(after,min(100,fatigue+6));XCTAssertTrue(s.hasAction(on:date))
            XCTAssertEqual(try CareerTrainingStore.value(player:p,code:nil,kind:result.selectedKind,in:c),result.after)
            XCTAssertThrowsError(try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(),in:c))
            _ = try GoalSpecialStore.startTraining(player:p,calendar:s,date:date,revision:s.revision,in:c)
            XCTAssertEqual(row.payload,raw);XCTAssertEqual(p.fatigue,after)
            XCTAssertThrowsError(try GoalSpecialStore.startAssessment(player:p,calendar:s,date:date,revision:s.revision,in:c))
        }
    }
    func testGoalAssessmentFixedSnapshotPendingLocksRollbackAndCompletionOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try goalSpecialFixture(role),c=store.mainContext,date=p.gameDate,rev=s.revision,fatigue=p.fatigue
            let raw=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,original=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            XCTAssertThrowsError(try GoalSpecialStore.startAssessment(player:p,calendar:s,date:date,revision:rev,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(s.revision,rev);XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,raw)
            try GoalSpecialStore.startAssessment(player:p,calendar:s,date:date,revision:rev,in:c)
            let value=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last)
            XCTAssertEqual(value.fatigue,fatigue);XCTAssertEqual(value.values.pitches,Dictionary(uniqueKeysWithValues:p.pitches.map {($0.code,$0.mastery)}))
            try GoalSpecialStore.startAssessment(player:p,calendar:s,date:date,revision:-1,in:c,save:{_ in XCTFail("duplicate")})
            XCTAssertThrowsError(try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c))
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c))
            XCTAssertThrowsError(try CareerTrainingStore.start(player:p,state:s,kind:role == .batter ? .contact:.control,in:c))
            XCTAssertThrowsError(try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:value.id,revision:s.revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last?.games.count,0)
            try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:value.id,revision:s.revision,in:c)
            var predicted=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last);XCTAssertEqual(predicted.games.count,1)
            try predicted.advance()
            let partial=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,partialRevision=s.revision
            XCTAssertThrowsError(try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:value.id,revision:s.revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,partial);XCTAssertEqual(s.revision,partialRevision)
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertFalse(s.hasAction(on:date))
            try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:value.id,revision:s.revision,in:c)
            let result=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last),after=p.fatigue
            XCTAssertEqual(result.games,predicted.games);XCTAssertTrue(result.completed);XCTAssertEqual(result.totals.games,2)
            XCTAssertTrue((0...100).contains(result.score));XCTAssertEqual(after,min(100,fatigue+8));XCTAssertTrue(s.hasAction(on:date))
            XCTAssertThrowsError(try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:value.id,revision:s.revision,in:c))
            try GoalSpecialStore.startAssessment(player:p,calendar:s,date:date,revision:-1,in:c)
            XCTAssertEqual(p.fatigue,after);XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),original)
        }
    }
    func testGoalSpecialReportsSeparateDiagnosticAndTrainingAndFreezeOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try goalSpecialFixture(role),c=store.mainContext
            let training=try GoalSpecialStore.startTraining(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            try finishSpecialTraining(training,p,s,c)
            p.gameDate=try GameDate(p.gameDate).adding(days:1).description;s.actionDate=nil;try c.save()
            try GoalSpecialStore.startAssessment(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let id=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last?.id)
            for _ in 0..<2 {try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:id,revision:s.revision,in:c)}
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertNil(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialReports)
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;try c.save()
            let before=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,fatigue=p.fatigue,revision=s.revision
            XCTAssertThrowsError(try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,before)
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let proof=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialReports?.last)
            XCTAssertEqual(proof.evidence.count,2);XCTAssertEqual(Set(proof.evidence.map(\.kind)),Set([.training,.assessment]))
            XCTAssertEqual(proof.evidence.first {$0.kind == .training}?.growth,try training.snapshot().gain)
            XCTAssertEqual(proof.evidence.first {$0.kind == .assessment}?.growth,0)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialReports,[proof])
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
        }
    }
    func testGoalSpecialV12DiskReopenKeepsPartialAssessmentTrainingAndOriginalMatches() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,assessment:GoalSpecialAssessment!,original:[Data]=[],trainingBytes:Data!
        do {
            let (store,p,s)=try goalSpecialFixture(.pitcher,legacyURL:url),c=store.mainContext;id=p.id
            let training=try GoalSpecialStore.startTraining(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c);try finishSpecialTraining(training,p,s,c);trainingBytes=training.payload
            p.gameDate=try GameDate(p.gameDate).adding(days:1).description;s.actionDate=nil;try c.save()
            try GoalSpecialStore.startAssessment(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let value=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last)
            try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:value.id,revision:s.revision,in:c)
            assessment=try ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last
            original=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last,assessment)
        XCTAssertTrue(try c.fetch(FetchDescriptor<CareerTrainingRecord>()).contains {$0.payload == trainingBytes})
        let fatigue=p.fatigue
        try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:assessment.id,revision:s.revision,in:c)
        XCTAssertEqual(p.fatigue,min(100,fatigue+8));XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),original)
    }
}

extension CareerCalendarTests {
    func testObservationReviewFrozenComparisonReadOnlyAndRecommendationsBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try goalSpecialFixture(role),c=store.mainContext
            let first=try XCTUnwrap(ObservationReviewStore.load(player:p,calendar:s,in:c))
            let source=try XCTUnwrap(first.overseas),initial=source.observation.abilities.originals
            let training=try GoalSpecialStore.startTraining(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            try finishSpecialTraining(training,p,s,c)
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;s.actionDate=nil;try c.save()
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),raw=row.payload,fatigue=p.fatigue,revision=s.revision
            let games=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),trainings=try c.fetch(FetchDescriptor<CareerTrainingRecord>()).map(\.payload)
            let value=try XCTUnwrap(ObservationReviewStore.load(player:p,calendar:s,in:c))
            XCTAssertEqual(value.previous?.observedDate,source.observation.observedDate);XCTAssertFalse(value.stale)
            XCTAssertNotNil(value.club);XCTAssertNotNil(value.readiness);XCTAssertFalse(value.missing.isEmpty);XCTAssertTrue(value.actions.contains(.market))
            if role == .batter {XCTAssertTrue(value.fieldDefenseMissing);XCTAssertTrue(value.actions.contains(.special))}
            for change in value.abilities {XCTAssertEqual(change.before,initial.first {$0.id == change.id}?.current)}
            XCTAssertTrue(value.abilities.contains {$0.difference>0});XCTAssertEqual(value.target?.clubID,first.target?.clubID)
            p.power=min(100,p.power+1);try c.save()
            let repeated=try XCTUnwrap(ObservationReviewStore.load(player:p,calendar:s,in:c))
            XCTAssertEqual(repeated.abilities.map(\.after),value.abilities.map(\.after));XCTAssertEqual(row.payload,raw)
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision);XCTAssertFalse(s.hasAction(on:p.gameDate));XCTAssertFalse(c.hasChanges)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),games)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerTrainingRecord>()).map(\.payload),trainings)
        }
    }
    func testObservationReviewFirstStaleMissingTargetAndEnvironmentBoundaries() throws {
        let (store,p,s)=try goalSpecialFixture(.batter),c=store.mainContext
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),report=try XCTUnwrap(owner.overseasReports?.last),now=report.observation
        var empty=CareerContractJournal(playerID:p.id)
        XCTAssertNil(ObservationPeriodReview.make(observations:[],owner:empty,period:now.period))
        let first=try XCTUnwrap(ObservationPeriodReview.make(observations:[now],owner:empty,period:now.period))
        XCTAssertNil(first.previous);XCTAssertTrue(first.abilities.isEmpty);XCTAssertTrue(first.samples.isEmpty);XCTAssertEqual(first.actions,[.target,.report]);XCTAssertFalse(first.canRecommendOfficialSchedule)
        let stale=try XCTUnwrap(ObservationPeriodReview.make(observations:[now],owner:empty,period:now.period+2))
        XCTAssertTrue(stale.stale);XCTAssertEqual(stale.actions,[.report,.target])
        // A copied snapshot is only a boundary fixture; the store always validates real persisted reports.
        func copy(_ value:ScoutingObservation,_ edit:(inout [String:Any])->Void) throws -> ScoutingObservation {
            var object=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(value)) as? [String:Any]);edit(&object)
            return try JSONDecoder().decode(ScoutingObservation.self,from:JSONSerialization.data(withJSONObject:object))
        }
        let old=try copy(now){$0["period"]=now.period-2}
        let shared=try XCTUnwrap(ObservationPeriodReview.make(observations:[old,now],owner:empty,period:now.period))
        XCTAssertTrue(shared.comparable)
        let changed=try copy(now){$0["position"]="C";$0["evaluationVersion"]="future-policy"}
        let incompatible=try XCTUnwrap(ObservationPeriodReview.make(observations:[old,changed],owner:empty,period:now.period))
        XCTAssertFalse(incompatible.comparable);XCTAssertTrue(incompatible.samples.isEmpty);XCTAssertTrue(incompatible.performance.isEmpty)
        let different=try copy(now){object in
            var groups=object["groups"] as? [[String:Any]] ?? []
            for index in groups.indices {groups[index]["id"]="different/"+String(index)}
            object["groups"]=groups
        }
        let separated=try XCTUnwrap(ObservationPeriodReview.make(observations:[old,different],owner:empty,period:now.period))
        XCTAssertTrue(separated.samples.isEmpty)
        empty.developmentTarget=CareerDevelopmentTarget(reportID:report.id,clubID:"missing/club/role",date:p.gameDate)
        let missing=try XCTUnwrap(ObservationPeriodReview.make(observations:[now],owner:empty,period:now.period))
        XCTAssertNil(missing.club);XCTAssertEqual(missing.actions,[.target,.report])
    }
    func testObservationReviewV12DiskReopenPreservesFrozenReportsAndMatchPayloads() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var id:UUID!,raw:Data!,games:[Data]=[]
        do {
            let (store,p,s)=try goalSpecialFixture(.pitcher,legacyURL:url),c=store.mainContext
            id=p.id;raw=try ContractRegistrationStore.row(player:p,in:c)?.payload;games=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            XCTAssertNotNil(try ObservationReviewStore.load(player:p,calendar:s,in:c));XCTAssertFalse(c.hasChanges)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        XCTAssertNotNil(try ObservationReviewStore.load(player:p,calendar:s,in:c));XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,raw)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),games);XCTAssertFalse(c.hasChanges)
    }
}

extension CareerCalendarTests {
    func testObservationReviewDomesticInterestUsesClubAndRoleAndUnknownInputsAreNotComparable() throws {
        let (store,p,s)=try goalSpecialFixture(.batter),c=store.mainContext
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),source=try XCTUnwrap(owner.overseasReports?.last)
        let target=try XCTUnwrap(owner.developmentTarget),parts=target.clubID.components(separatedBy:"/")
        XCTAssertEqual(parts.count,3)
        var current=source.observation
        current.interests=ScoutingInterests(entries:[ScoutingClubInterest(id:parts[1],name:"구단",roleID:parts[2],roleLabel:"수비 역할",level:.focused,fit:-2,reasons:[])],pendingReasons:[])
        func review(_ observation:ScoutingObservation) -> ObservationPeriodReview {
            ObservationPeriodReview(current:observation,previous:source.observation,overseas:nil,previousOverseas:nil,target:target,stale:false)
        }
        XCTAssertEqual(review(current).interestNow,ScoutingInterestLevel.focused.label)
        current.interests=ScoutingInterests(entries:[ScoutingClubInterest(id:parts[1],name:"구단",roleID:"slugger",roleLabel:"장타 역할",level:.priority,fit:1,reasons:[])],pendingReasons:[])
        XCTAssertEqual(review(current).interestNow,"다른 역할 관심 · 장타 역할")
        current.interests=nil;XCTAssertEqual(review(current).interestNow,"관심 자료 미확인")
        var object=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(source.observation)) as? [String:Any])
        var groups=object["groups"] as? [[String:Any]] ?? []
        for index in groups.indices {
            var performance=groups[index]["performance"] as? [String:Any] ?? [:];performance.removeValue(forKey:"inputs");groups[index]["performance"]=performance
        }
        object["groups"]=groups
        let unknown=try JSONDecoder().decode(ScoutingObservation.self,from:JSONSerialization.data(withJSONObject:object))
        XCTAssertTrue(review(unknown).samples.isEmpty);XCTAssertTrue(review(unknown).performance.isEmpty)
        p.contact=10;p.power=10;p.discipline=10;try c.save()
        let low=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        let fresh=try OverseasScoutingReport.make(observation:low,eligibility:source.eligibility)
        let foreign=try XCTUnwrap(CareerTargetClub.catalog(fresh).first {$0.route == .npbFirstTeam && $0.roleID == "field"})
        var changed=owner;changed.overseasReports=[fresh];changed.developmentTarget=CareerDevelopmentTarget(reportID:fresh.id,clubID:foreign.id,date:p.gameDate)
        let preparation=try XCTUnwrap(ObservationPeriodReview.make(observations:[],owner:changed,period:fresh.period))
        XCTAssertTrue(preparation.fieldAttackMissing);XCTAssertTrue(preparation.actions.contains(.training))
        XCTAssertTrue(preparation.fieldDefenseMissing);XCTAssertTrue(preparation.actions.contains(.special))
    }
}

extension CareerCalendarTests {
    // Policy-only snapshots cover branches without writing synthetic evaluations into a player store.
    private func assignmentObservation(_ source:ScoutingObservation,values:[String:Double]=[:],mastery:Double=80,sample:Int=1000) throws -> ScoutingObservation {
        let originals=source.abilities.originals.map {HomeAbilityValue(id:$0.id,label:$0.label,current:values[$0.id] ?? 80,initial:$0.initial)}
        let abilities=HomeAbilitySummary(axes:source.abilities.axes,originals:originals,pitches:source.abilities.pitches,hasInitialValues:true)
        let grades=try ScoutingRoleEvaluation.grades(role:source.role,abilities:abilities,positionMastery:mastery)
        var totals=PersonalSeasonTotals();totals.games=1
        if source.role == .batter {totals.line.plateAppearances=sample;totals.line.atBats=sample}else{totals.line.pitchingOuts=sample}
        let groups=[ScoutingSampleGroup(id:"college/policy-test",totals:totals,performance:nil)]
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(source)) as? [String:Any])
        json["abilities"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(abilities));json["grades"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(grades))
        json["groups"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(groups));json["positionMastery"]=mastery
        return try JSONDecoder().decode(ScoutingObservation.self,from:JSONSerialization.data(withJSONObject:json))
    }
    func testClubAssignmentsDifferByRoleDeficitRecruitmentAndScheduleWithoutRewards() throws {
        let (store,p,s)=try goalSpecialFixture(.batter),c=store.mainContext,report=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasReports?.last)
        func club(_ role:String,_ criterion:Double?=40,_ route:OverseasRoute?=nil) -> CareerTargetClub {
            CareerTargetClub(id:"same-club/"+role,name:"목표 구단",roleID:role,route:route,criterion:criterion,blockers:["별도 권리 확인"],fit:0,demand:criterion == nil ? "모집 없음":"주전 공석")
        }
        func plan(_ role:String,_ values:[String:Double]=[:],_ mastery:Double=80,_ sample:Int=1000,_ criterion:Double?=40,_ route:OverseasRoute?=nil,_ scheduled:Int=20) throws -> CareerProjectAssignment {
            CareerProjectAssignment.make(club:club(role,criterion,route),observation:try assignmentObservation(report.observation,values:values,mastery:mastery,sample:sample),level:"college",sampleGoal:scheduled)
        }
        XCTAssertEqual(try plan("slugger").metric,.extraBase);XCTAssertEqual(try plan("onBase").metric,.onBase)
        XCTAssertEqual(try plan("onBase").metricGoal,3)
        let position=try plan("field",[:],60);XCTAssertEqual(position.metric,.position);XCTAssertEqual(position.metricGoal,2)
        let defense=try plan("field",["homeDefense":60]);XCTAssertEqual(defense.trainingGoal,4);XCTAssertEqual(defense.metric,.field)
        let attack=try plan("field",["homeContact":10,"homePower":20,"homeDiscipline":30],80,1000,40,.npbFirstTeam)
        XCTAssertEqual(attack.training,.contact);XCTAssertEqual(attack.metric,.onBase)
        XCTAssertEqual(try plan("slugger",[:],80,0).metric,.sample)
        XCTAssertEqual(try plan("slugger",[:],80,1000,99).trainingGoal,4)
        XCTAssertEqual(try plan("slugger",["homeContact":20,"homePower":90],80,1000,99).training,.contact)
        XCTAssertEqual(try plan("slugger",[:],80,1000,40).trainingGoal,2)
        XCTAssertEqual(try plan("slugger",[:],80,1000,nil).metric,.sample)
        XCTAssertEqual(try plan("slugger",[:],80,1000,40,nil,0).metricGoal,0)
        XCTAssertEqual(try plan("field",[:],60,1000,40,nil,0).metricGoal,2)
        let (pitchStore,pitcher,calendar)=try goalSpecialFixture(.pitcher)
        let pitchReport=try XCTUnwrap(ContractRegistrationStore.journal(player:pitcher,calendar:calendar,in:pitchStore.mainContext).overseasReports?.last)
        let stuff=CareerProjectAssignment.make(club:club("starter"),observation:try assignmentObservation(pitchReport.observation,values:["homeStuff":40]),level:"college",sampleGoal:18)
        XCTAssertEqual(stuff.training,.stuff);XCTAssertEqual(stuff.metric,.strikeouts)
        let stamina=CareerProjectAssignment.make(club:club("starter"),observation:try assignmentObservation(pitchReport.observation,values:["homeStamina":40]),level:"college",sampleGoal:18)
        XCTAssertEqual(stamina.training,.stamina);XCTAssertEqual(stamina.metric,.innings)
    }
    func testClubAssignmentStartFreezeRollbackAndReportOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try goalSpecialFixture(role),c=store.mainContext
            let before=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,revision=s.revision,fatigue=p.fatigue,date=p.gameDate
            XCTAssertThrowsError(try OverseasContractStore.startProject(player:p,calendar:s,date:date,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,before);XCTAssertEqual(s.revision,revision)
            try OverseasContractStore.startProject(player:p,calendar:s,date:date,revision:revision,in:c)
            let project=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentProjects?.last),assignment=try XCTUnwrap(project.assignment)
            try OverseasContractStore.startProject(player:p,calendar:s,date:date,revision:-1,in:c,save:{_ in XCTFail("duplicate")})
            p.defense=min(100,p.defense+1);try c.save()
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentProjects?.last?.assignment,assignment)
            let originalGames=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            p.gameDate=try GameDate(project.end).adding(days:1).description;try c.save()
            let raw=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            XCTAssertThrowsError(try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,raw)
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let review=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentReviews?.last)
            XCTAssertEqual(review.progress.task?.metric,assignment.metric);XCTAssertEqual(review.progress.task?.trainingGoal,assignment.trainingGoal)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentReviews,[review])
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision+1);XCTAssertFalse(s.hasAction(on:p.gameDate))
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),originalGames)
        }
    }
}

extension CareerCalendarTests {
    func testClubAssignmentPositionTrainingAndRoleMetricsUseCompletedSourcesOnly() throws {
        let (store,p,s)=try goalSpecialFixture(.batter),c=store.mainContext
        let report=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasReports?.last)
        let club=try XCTUnwrap(CareerTargetClub.catalog(report).first {$0.roleID == "field" && $0.criterion != nil})
        try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:club.id,date:p.gameDate,revision:s.revision,in:c)
        try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let project=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentProjects?.last)
        XCTAssertEqual(project.assignment?.metric,.position)
        let position=try XCTUnwrap(FieldPosition(rawValue:project.assignment?.position ?? ""))
        let normal=try CareerTrainingStore.start(player:p,state:s,kind:project.training,in:c);try finishSpecialTraining(normal,p,s,c)
        var positionKeys:[String]=[]
        for day in 1...3 {
            p.gameDate=try GameDate(project.start).adding(days:day).description;s.actionDate=nil;try c.save()
            let selected=day == 3 ? (position == .catcher ? FieldPosition.shortstop:.catcher):position
            let row=try CareerTrainingStore.start(player:p,state:s,position:selected,in:c)
            while !row.completed {
                let training=try row.snapshot(),target=training.targets[training.scores.count]
                try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(x:target.x,y:target.y,force:0,angle:0,base:selected.targetBase),in:c)
            }
            if day<3 {positionKeys.append(row.key)}
        }
        let raw=try c.fetch(FetchDescriptor<CareerTrainingRecord>()).map(\.payload),fatigue=p.fatigue
        let progress=try CareerProjectStore.progress(project,player:p,on:p.gameDate,in:c)
        XCTAssertEqual(progress.trainingKeys,[normal.key]);XCTAssertEqual(progress.task?.value,2);XCTAssertEqual(progress.task?.keys,positionKeys.sorted());XCTAssertFalse(progress.complete)
        var boundary=CareerProjectProgress(matchKeys:[],trainingKeys:["1","2","3"],qualitySessions:2,sample:project.requiredSample,growth:0,requiredSample:project.requiredSample)
        boundary.task=CareerProjectTaskProgress(metric:.position,value:1,goal:2,keys:["position1"],trainingGoal:3,qualityGoal:2);XCTAssertFalse(boundary.complete)
        boundary.task=CareerProjectTaskProgress(metric:.position,value:2,goal:2,keys:["position1","position2"],trainingGoal:3,qualityGoal:2);XCTAssertTrue(boundary.complete)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerTrainingRecord>()).map(\.payload),raw);XCTAssertEqual(p.fatigue,fatigue);XCTAssertFalse(c.hasChanges)
        var match=ScoutingReferenceSimulation.fixture(role:.pitcher,position:"P",values:PlayerArchetype.initial(for:.pitcher).values,seed:17,home:true)
        match.line.pitchingOuts=9;match.line.pitchingWalks=1;match.line.pitchingStrikeouts=2
        XCTAssertEqual(CareerProjectMetric.control.value(in:match),1);XCTAssertEqual(CareerProjectMetric.strikeouts.value(in:match),0)
        match.line.pitchingStrikeouts=3;match.line.pitchingWalks=2
        XCTAssertEqual(CareerProjectMetric.control.value(in:match),0);XCTAssertEqual(CareerProjectMetric.strikeouts.value(in:match),1)
        match.line.pitchingOuts=17;XCTAssertEqual(CareerProjectMetric.innings.value(in:match),0)
        match.line.pitchingOuts=18;XCTAssertEqual(CareerProjectMetric.innings.value(in:match),1)
        match.line.hits=2;match.line.walks=1;match.line.homeRuns=1;match.scoutingPerformance=MatchScoutingPerformance.tracked;match.scoutingPerformance?.doubles=2
        XCTAssertEqual(CareerProjectMetric.onBase.value(in:match),3);XCTAssertEqual(CareerProjectMetric.extraBase.value(in:match),3)
    }
    func testClubAssignmentsAndLegacyNilProjectDiskReopenPreservesOriginals() throws {
        for legacy in [false,true] {
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
            let url=dir.appendingPathComponent("career.store");var id:UUID!,bytes:Data!,games:[Data]=[]
            do {
                let (store,p,s)=try goalSpecialFixture(.pitcher,legacyURL:url),c=store.mainContext
                try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
                let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c))
                if legacy {
                    var owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
                    owner.developmentProjects?[0].assignment=nil
                    row.payload=try JSONEncoder().encode(owner);try c.save()
                }
                id=p.id;bytes=row.payload;games=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            }
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
            let project=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentProjects?.last)
            XCTAssertEqual(project.assignment == nil,legacy)
            try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:-1,in:c,save:{_ in XCTFail("must not regenerate")})
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,bytes)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),games);XCTAssertFalse(c.hasChanges)
        }
    }
}

extension CareerCalendarTests {
    private func interactiveAssessment(_ role:PlayerRole,legacyURL:URL?=nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState,String) {
        let (store,p,s)=try goalSpecialFixture(role),c=store.mainContext
        try GoalSpecialStore.startAssessment(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,interactive:true)
        let id=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last?.id)
        return (store,p,s,id)
    }
    private func assessmentInput(_ role:PlayerRole) -> (MatchInput,ManualMatchInput) {
        role == .pitcher ? (.pitch,ManualMatchInput(release:0.68)):(.watch,ManualMatchInput())
    }
    func testInteractiveAssessmentPitchResumeRollbackDetachedDisplayAndCompletionOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,id)=try interactiveAssessment(role),c=store.mainContext,fatigue=p.fatigue,date=p.gameDate
            let official=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            let original=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,revision=s.revision
            XCTAssertThrowsError(try GoalSpecialStore.preparePlay(player:p,calendar:s,id:id,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,original);XCTAssertEqual(s.revision,revision)
            try GoalSpecialStore.preparePlay(player:p,calendar:s,id:id,revision:s.revision,in:c)
            let before=try GoalSpecialStore.displayRecord(player:p,calendar:s,id:id,in:c),initial=try before.snapshot()
            XCTAssertNil(before.modelContext);XCTAssertTrue(before.key.hasPrefix("assessment-display/"));XCTAssertEqual(before.playerID,p.id)
            let prepared=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,preparedRevision=s.revision
            try GoalSpecialStore.preparePlay(player:p,calendar:s,id:id,revision:s.revision,in:c,save:{_ in XCTFail("duplicate prepare")})
            XCTAssertEqual(s.revision,preparedRevision)
            XCTAssertThrowsError(try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:id,revision:s.revision,in:c))
            let (input,control)=assessmentInput(role),code=role == .pitcher ? p.pitches[0].code:nil
            var expected=initial;try expected.advance(input,pitchCode:code,control:control)
            XCTAssertThrowsError(try GoalSpecialStore.advancePlay(player:p,calendar:s,id:id,revision:s.revision,input:input,pitchCode:code,control:control,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,prepared);XCTAssertEqual(s.revision,preparedRevision)
            try GoalSpecialStore.advancePlay(player:p,calendar:s,id:id,revision:s.revision,input:input,pitchCode:code,control:control,in:c)
            let resumed=try GoalSpecialStore.displayRecord(player:p,calendar:s,id:id,in:c)
            XCTAssertEqual(try resumed.snapshot(),expected);XCTAssertNotNil(expected.lastManual);XCTAssertGreaterThan(expected.scoutingPerformance?.inputs?.direct ?? 0,0)
            XCTAssertThrowsError(try GoalSpecialStore.advancePlay(player:p,calendar:s,id:id,revision:preparedRevision,input:input,pitchCode:code,control:control,in:c))
            XCTAssertThrowsError(try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c))
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c))
            try GoalSpecialStore.advancePlay(player:p,calendar:s,id:id,revision:s.revision,input:.automatic,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last?.games.count,1)
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertFalse(s.hasAction(on:date))
            try GoalSpecialStore.preparePlay(player:p,calendar:s,id:id,revision:s.revision,in:c)
            let partial=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,lastRevision=s.revision
            XCTAssertThrowsError(try GoalSpecialStore.advancePlay(player:p,calendar:s,id:id,revision:s.revision,input:.automatic,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,partial);XCTAssertEqual(s.revision,lastRevision);XCTAssertEqual(p.fatigue,fatigue)
            try GoalSpecialStore.advancePlay(player:p,calendar:s,id:id,revision:s.revision,input:.automatic,in:c)
            let completed=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last)
            XCTAssertTrue(completed.completed);XCTAssertTrue(completed.inputSummary.contains("직접+자동"));XCTAssertTrue(completed.inputSummary.contains("2경기 자동"))
            XCTAssertEqual(p.fatigue,min(100,fatigue+8));XCTAssertEqual(p.gameDate,date);XCTAssertTrue(s.hasAction(on:date))
            let finished=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            XCTAssertThrowsError(try GoalSpecialStore.advancePlay(player:p,calendar:s,id:id,revision:s.revision,input:.automatic,in:c))
            try GoalSpecialStore.startAssessment(player:p,calendar:s,date:date,revision:-1,in:c,interactive:false)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,finished)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),official);XCTAssertFalse(c.hasChanges)
        }
    }
    func testInteractiveAssessmentRoleDiagnosisAndNextReportFreezeSeparateFromOfficialBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,id)=try interactiveAssessment(role),c=store.mainContext
            for game in 0..<2 {
                try GoalSpecialStore.preparePlay(player:p,calendar:s,id:id,revision:s.revision,in:c)
                if game == 0 {
                    let (input,control)=assessmentInput(role)
                    try GoalSpecialStore.advancePlay(player:p,calendar:s,id:id,revision:s.revision,input:input,pitchCode:role == .pitcher ? p.pitches[0].code:nil,control:control,in:c)
                }
                try GoalSpecialStore.advancePlay(player:p,calendar:s,id:id,revision:s.revision,input:.automatic,in:c)
            }
            let result=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last)
            XCTAssertFalse(result.roleDiagnosis.isEmpty)
            if role == .batter {
                var noChance=result
                for index in noChance.games.indices {noChance.games[index].fieldPlays=[]}
                XCTAssertTrue(noChance.roleDiagnosis.joined().contains("수비 진단 보류"))
            } else {XCTAssertTrue(result.roleDiagnosis.joined().contains("선발 관찰"))}
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;s.actionDate=nil;try c.save()
            let raw=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,fatigue=p.fatigue,revision=s.revision
            XCTAssertThrowsError(try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,raw)
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let proof=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialReports?.last)
            XCTAssertEqual(proof.evidence.count,1);XCTAssertEqual(proof.evidence[0].growth,0);XCTAssertTrue(proof.evidence[0].summary.contains("선택형"));XCTAssertTrue(proof.evidence[0].summary.contains(result.inputSummary))
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialReports,[proof]);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
        }
    }
    func testInteractiveAssessmentV12DiskReopenKeepsUnfinishedBallAndLegacyAutomaticMode() throws {
        for interactive in [false,true] {
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
            let url=dir.appendingPathComponent("career.store");var id:UUID!,assessment:GoalSpecialAssessment!,raw:Data!,official:[Data]=[]
            do {
                let (store,p,s)=try goalSpecialFixture(.pitcher,legacyURL:url),c=store.mainContext
                try GoalSpecialStore.startAssessment(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,interactive:interactive)
                if interactive {
                    let key=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last?.id)
                    try GoalSpecialStore.preparePlay(player:p,calendar:s,id:key,revision:s.revision,in:c)
                    try GoalSpecialStore.advancePlay(player:p,calendar:s,id:key,revision:s.revision,input:.pitch,pitchCode:p.pitches[0].code,control:ManualMatchInput(release:0.68),in:c)
                }
                id=p.id;assessment=try ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last
                raw=try ContractRegistrationStore.row(player:p,in:c)?.payload;official=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            }
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
            let restored=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).specialAssessments?.last)
            XCTAssertEqual(restored,assessment);XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,raw)
            if interactive {
                let record=try GoalSpecialStore.displayRecord(player:p,calendar:s,id:restored.id,in:c)
                XCTAssertEqual(try record.snapshot(),assessment.currentGame);XCTAssertNil(record.modelContext)
                try GoalSpecialStore.advancePlay(player:p,calendar:s,id:restored.id,revision:s.revision,input:.automatic,in:c)
            } else {
                XCTAssertNil(restored.playVersion);XCTAssertNil(restored.currentGame)
                try GoalSpecialStore.advanceAssessment(player:p,calendar:s,id:restored.id,revision:s.revision,in:c)
            }
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),official)
        }
    }
}


extension CareerCalendarTests {
    func testPlanGuidanceUsesFrozenAnalysisAndLiveProgressDoesNotFinalize() throws {
        for role in PlayerRole.allCases {
            var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? "SS":"P",values:PlayerArchetype.initial(for:role).values,seed:101,home:true,tracked:true)
            let analysis=MatchOppositionAnalysis.make(roster:MatchNPCFielders.make(year:2030,competition:"highschool",homeID:"home",awayID:"away"),isHome:true)
            for choice in MatchPlanChoice.choices(role.rawValue) {
                XCTAssertFalse(analysis.reason(for:choice).isEmpty);XCTAssertFalse(choice.executionHint.isEmpty)
                match.preparation=MatchPreparation(version:1,fixtureID:"test",choice:choice,analysis:analysis)
                match.completed=false
                let before=try JSONEncoder().encode(match)
                XCTAssertNotNil(MatchPlanOutcome.make(match:match,includingLive:true))
                XCTAssertNil(MatchPlanOutcome.make(match:match))
                XCTAssertEqual(try JSONEncoder().encode(match).count,before.count)
                XCTAssertFalse(match.completed)
                XCTAssertEqual(try JSONDecoder().decode(CareerMatch.self,from:before),match)
            }
        }
    }
}

extension CareerCalendarTests {
    func testClubRoleReadsAcceptedOfferAndKeepsScheduleAndOriginalSaves() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,packet)=try acceptance(role),c=store.mainContext
            let offer=try XCTUnwrap(packet.offers.first {$0.route == .rookie})
            XCTAssertNil(try ClubSeasonStore.role(player:p,calendar:s,in:c))
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            let date=p.gameDate,fatigue=p.fatigue,revision=s.revision
            let payload=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            let value=try XCTUnwrap(ClubSeasonStore.role(player:p,calendar:s,in:c))
            XCTAssertEqual(value.roleID,offer.roleID);XCTAssertEqual(value.sourceID,offer.id)
            XCTAssertEqual(value.level,"domestic-development")
            let games=try s.fixtures(for:p,year:GameDate(date).year)
            XCTAssertEqual(games.filter {$0.isAppearance(for:role)}.count,role == .batter ? 30:6)
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,payload)
            var owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            let member=try XCTUnwrap(owner.current(on:GameDate(date)))
            owner.decisions=[]
            XCTAssertNil(CareerClubRole.make(member:member,owner:owner,offers:packet.offers,on:date).roleID,"unaccepted source cannot invent a role")
        }
    }
}

extension CareerCalendarTests {
    func testClubSeasonGoalFreezesOnceProgressUsesOnlyNewOfficialGamesAndRollsBack() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,packet)=try acceptance(role),c=store.mainContext
            let offer=try XCTUnwrap(packet.offers.first {$0.route == .rookie})
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            let payload=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            let date=p.gameDate,fatigue=p.fatigue,revision=s.revision
            XCTAssertThrowsError(try ClubSeasonStore.start(player:p,calendar:s,date:date,revision:-1,in:c))
            XCTAssertThrowsError(try ClubSeasonStore.start(player:p,calendar:s,date:date,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(s.revision,revision);XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,payload)
            try ClubSeasonStore.start(player:p,calendar:s,date:date,revision:revision,in:c)
            let goal=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoals?.first)
            XCTAssertEqual(goal.appearances,role == .batter ? 30:6)
            XCTAssertEqual(goal.role.roleID,offer.roleID)
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(p.gameDate,date);XCTAssertNil(s.actionDate)
            let fixed=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            try ClubSeasonStore.start(player:p,calendar:s,date:date,revision:-1,in:c)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,fixed)
            XCTAssertEqual(try ClubSeasonStore.progress(goal,player:p,in:c).matchKeys.count,0)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let game=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertThrowsError(try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c))
            try CareerMatchStore.advance(player:p,state:s,record:game,revision:game.revision,input:.automatic,in:c)
            let progress=try ClubSeasonStore.progress(goal,player:p,in:c)
            XCTAssertEqual(progress.matchKeys,[game.key]);XCTAssertEqual(progress.values.first,role == .batter ? try game.snapshot().line.plateAppearances:try game.snapshot().line.pitchingOuts)
            XCTAssertEqual(try ClubSeasonStore.progress(goal,player:p,in:c),progress)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoals?.first,goal)
            XCTAssertThrowsError(try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c),"unfinished 30-game league cannot be finalized")
            let snapshot=try game.snapshot(),before=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:game,revision:game.revision,input:.automatic,in:c))
            XCTAssertEqual(try game.snapshot(),snapshot);XCTAssertEqual(p.fatigue,before)
        }
    }
    func testClubSeasonGoalLegacyDecodeAndRoleSpecificTargetsRemainStable() throws {
        let owner=CareerContractJournal(playerID:UUID())
        XCTAssertNil(try JSONDecoder().decode(CareerContractJournal.self,from:JSONEncoder().encode(owner)).seasonGoals)
        let roles=["slugger","onBase","field","starter"]
        for id in roles {
            let role=CareerClubRole(membershipID:"source",teamID:"dev-harbors",level:"domestic-development",roleID:id,sourceID:"source")
            let kind=id == "starter" ? "pitcher":"batter"
            let targets=ClubSeasonGoal.targets(role:role,playerRole:kind,appearances:6)
            XCTAssertEqual(targets.count,2);XCTAssertTrue(targets.allSatisfy {$0.target > 0})
            XCTAssertEqual(targets,ClubSeasonGoal.targets(role:role,playerRole:kind,appearances:6))
            var match=ScoutingReferenceSimulation.fixture(role:kind == "pitcher" ? .pitcher:.batter,position:kind == "pitcher" ? "P":"SS",values:PlayerArchetype.initial(for:kind == "pitcher" ? .pitcher:.batter).values,seed:11,home:true)
            match.completed=true;match.line.plateAppearances=4;match.line.hits=2;match.line.homeRuns=1;match.line.pitchingOuts=12;match.line.pitchingStrikeouts=4
            let goal=ClubSeasonGoal(id:"test",year:2030,started:"2030-04-01",role:role,playerRole:kind,fixtureIDs:[],excludedKeys:["old"],appearances:6,targets:targets)
            let progress=goal.progress(matches:[("old",match),("new",match),("new",match)])
            XCTAssertEqual(progress.matchKeys,["new"])
            XCTAssertEqual(progress.values[0],kind == "pitcher" ? 12:4)
        }
    }
}

extension CareerCalendarTests {
    func testClubSeasonGoalSettlementOnceDiskReopenAndNextYearKeepsOriginalRecords() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("club.store")
        var playerID:UUID!,goal:ClubSeasonGoal!,matchPayload:Data!
        do {
            let (store,p,s,packet)=try acceptance(.pitcher,legacyURL:url,legacyVersion:15),c=store.mainContext;playerID=p.id
            let offer=try XCTUnwrap(packet.offers.first {$0.route == .rookie})
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            try ClubSeasonStore.start(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            goal=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoals?.first)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let row=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            matchPayload=row.payload
            // Synthetic calendar fixture: unplayed past team games use the existing automatic league policy.
            p.gameDate="2030-09-23";try c.save()
            XCTAssertTrue(try CareerSeasonStore.load(player:p,state:s,year:2030,in:c).finalized)
            let raw=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,revision=s.revision,fatigue=p.fatigue
            XCTAssertThrowsError(try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,raw);XCTAssertEqual(s.revision,revision)
            try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:p.gameDate,revision:revision,in:c)
            goal=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoals?.first)
            XCTAssertNotNil(goal.result);XCTAssertEqual(goal.result?.matchKeys,[row.key])
            let fixed=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,rev=s.revision
            try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:"old",revision:-1,in:c)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,fixed);XCTAssertEqual(s.revision,rev);XCTAssertEqual(p.fatigue,fatigue)
            p.gameDate="2031-04-01";s.actionDate=nil;try c.save()
            try ClubSeasonStore.start(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoals?.count,2)
            XCTAssertEqual(row.payload,matchPayload)
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == playerID})
        let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == playerID})
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        XCTAssertEqual(owner.seasonGoals?.first,goal);XCTAssertEqual(owner.seasonGoals?.count,2)
        XCTAssertEqual(try ClubSeasonStore.progress(goal,player:p,in:c),goal.result)
        XCTAssertTrue(try c.fetch(FetchDescriptor<CareerMatchRecord>()).contains {$0.payload == matchPayload})
    }
}

extension CareerCalendarTests {
    private func goalObservationFixture(_ role:PlayerRole,legacyURL:URL?=nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState,ClubSeasonGoal,CareerMatchRecord) {
        let (store,p,s,packet)=try acceptance(role,legacyURL:legacyURL,legacyVersion:15),c=store.mainContext
        let offer=try XCTUnwrap(packet.offers.first {$0.route == .rookie})
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
        try ClubSeasonStore.start(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let goal=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoals?.first)
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let game=try CareerMatchStore.start(player:p,state:s,in:c)
        try CareerMatchStore.advance(player:p,state:s,record:game,revision:game.revision,input:.automatic,in:c)
        return (store,p,s,goal,game)
    }
    func testSeasonGoalObservationBothRolesFreezesRollsBackAndDeduplicatesReportPaths() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,goal,game)=try goalObservationFixture(role),c=store.mainContext,bytes=game.payload
            let oldReports=try ScoutingObservationStore.reports(player:p,calendar:s,in:c).map(\.payload)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertNil(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoalReports,"existing same-period report is never backfilled")
            XCTAssertEqual(try ScoutingObservationStore.reports(player:p,calendar:s,in:c).map(\.payload),oldReports)
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;try c.save()
            let raw=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,rev=s.revision,fatigue=p.fatigue
            XCTAssertThrowsError(try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,raw);XCTAssertEqual(s.revision,rev)
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let report=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoalReports?.first)
            let item=try XCTUnwrap(report.items.first)
            XCTAssertEqual(item.goalID,goal.id);XCTAssertEqual(item.progress.matchKeys,[game.key]);XCTAssertEqual(item.newMatchKeys,[game.key]);XCTAssertNil(item.change);XCTAssertFalse(item.final);XCTAssertEqual(p.fatigue,fatigue)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoalReports,[report])
            let upcoming=try XCTUnwrap(s.fixtures(for:p,year:GameDate(p.gameDate).year).first {$0.date.description >= p.gameDate && $0.isAppearance(for:role)})
            p.gameDate=upcoming.date.description;s.actionDate=nil;try c.save()
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let next=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:next,revision:next.revision,input:.automatic,in:c)
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;try c.save()
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let rows=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoalReports)
            XCTAssertEqual(rows.first,report)
            let added=try XCTUnwrap(rows.last?.items.first)
            XCTAssertEqual(added.previousReportID,report.reportID);XCTAssertEqual(added.newMatchKeys,[next.key]);XCTAssertEqual(added.progress.matchKeys.count,2)
            XCTAssertEqual(added.change?.first,role == .batter ? try next.snapshot().line.plateAppearances:try next.snapshot().line.pitchingOuts)
            XCTAssertEqual(game.payload,bytes)
        }
    }
    func testSeasonGoalObservationForeignFirstAndCutoffExcludesLaterGame() throws {
        let (store,p,s,goal,game)=try goalObservationFixture(.batter),c=store.mainContext
        p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;try c.save()
        let before=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
        XCTAssertThrowsError(try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,before)
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let fixed=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoalReports?.first)
        try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoalReports,[fixed])
        XCTAssertEqual(try ClubSeasonStore.progress(goal,player:p,on:"2030-03-31",in:c).matchKeys,[])
        XCTAssertEqual(try ClubSeasonStore.progress(goal,player:p,on:game.gameDate,in:c).matchKeys,[game.key])
        var owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        owner.seasonGoalReports?.append(fixed)
        var sources=Dictionary(uniqueKeysWithValues:(owner.overseasReports ?? []).map {($0.id,($0.period,$0.observation.observedDate))})
        for row in try ScoutingObservationStore.reports(player:p,calendar:s,in:c) {let v=try row.snapshot();sources[row.key]=(v.period,v.observedDate)}
        XCTAssertThrowsError(try owner.validateSeasonObservations(origin:s.originDate,today:GameDate(p.gameDate),reports:sources))
    }
}

extension CareerCalendarTests {
    func testClubSeasonReviewBothRolesAtomicSettlementEvidenceAndLegacyRetry() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,goal,game)=try goalObservationFixture(role),c=store.mainContext
            p.gameDate="2030-09-23";try c.save();try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let reports=try ScoutingObservationStore.reports(player:p,calendar:s,in:c).map(\.payload),raw=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            let date=p.gameDate,fatigue=p.fatigue,rev=s.revision,gameBytes=game.payload
            XCTAssertThrowsError(try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:date,revision:rev,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,raw);XCTAssertEqual(s.revision,rev)
            try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:date,revision:rev,in:c)
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),review=try XCTUnwrap(owner.seasonReviews?.first),closed=try XCTUnwrap(owner.seasonGoals?.first)
            XCTAssertEqual(review.result,closed.result);XCTAssertEqual(review.advice,.sampleNeeded);XCTAssertNotNil(review.basis)
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(game.payload,gameBytes)
            XCTAssertEqual(try ScoutingObservationStore.reports(player:p,calendar:s,in:c).map(\.payload),reports)
            let saved=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload,revision=s.revision
            try ClubSeasonStore.review(goal.id,player:p,calendar:s,date:"stale",revision:-1,in:c)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,saved);XCTAssertEqual(s.revision,revision)
            // Represent a pre-feature settled goal: retain its original result and omit only the new optional review.
            var legacy=owner;legacy.seasonReviews=nil
            let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c));row.payload=try JSONEncoder().encode(legacy);try c.save()
            XCTAssertThrowsError(try ClubSeasonStore.review(goal.id,player:p,calendar:s,date:date,revision:s.revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertNil(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonReviews)
            try ClubSeasonStore.review(goal.id,player:p,calendar:s,date:date,revision:s.revision,in:c)
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoals?.first,closed)
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(date)).next.description;try c.save();try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let later=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(later.seasonReviews?.first,review);XCTAssertEqual(later.seasonGoalReports?.last?.items.first?.final,true)
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;try c.save();try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            XCTAssertTrue(try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).seasonGoalReports?.last).items.isEmpty)
        }
    }
    func testClubNextRoleAdviceDistinguishesSamplesGoalsAndVerifiedEvidence() throws {
        for role in PlayerRole.allCases {
            let source=CareerClubRole(membershipID:"m",teamID:"dev-harbors",level:"domestic-development",roleID:role == .batter ? "slugger":"starter",sourceID:"m")
            var goal=ClubSeasonGoal(id:"g",year:2030,started:"2030-04-01",role:source,playerRole:role.rawValue,fixtureIDs:[],excludedKeys:[],appearances:30,targets:ClubSeasonGoal.targets(role:source,playerRole:role.rawValue,appearances:30))
            goal.result=ClubSeasonProgress(matchKeys:[],values:[0,0]);goal.settledOn="2030-09-23"
            XCTAssertEqual(try ClubSeasonReview.make(goal:goal,on:"2030-09-23",basis:nil).advice,.sampleNeeded)
            goal.result=ClubSeasonProgress(matchKeys:[],values:[goal.targets[0].target,0])
            XCTAssertEqual(try ClubSeasonReview.make(goal:goal,on:"2030-09-23",basis:nil).advice,.rolePractice)
            goal.result=ClubSeasonProgress(matchKeys:[],values:goal.targets.map(\.target))
            XCTAssertEqual(try ClubSeasonReview.make(goal:goal,on:"2030-09-23",basis:nil).advice,.evidenceNeeded)
            let basis=ClubSeasonReviewBasis(reportID:"source",date:"2030-09-01",period:3,h:75,environment:"verified",sample:role == .batter ? 40:45)
            XCTAssertEqual(try ClubSeasonReview.make(goal:goal,on:"2030-09-23",basis:basis).advice,.roleDiscussion)
        }
    }
    func testClubSeasonFeedbackDiskReopenPreservesReportsAndUnfinishedNextSeasonGame() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("review.store");var id:UUID!,review:ClubSeasonReview!,report:[ClubSeasonObservation]!,key:String!,bytes:Data!
        do {
            let (store,p,s,goal,_)=try goalObservationFixture(.pitcher,legacyURL:url),c=store.mainContext;id=p.id
            p.gameDate="2030-09-23";try c.save();try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c);review=try XCTUnwrap(owner.seasonReviews?.first);report=owner.seasonGoalReports
            p.gameDate="2031-04-01";s.actionDate=nil;try c.save()
            try ClubSeasonStore.start(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let game=try CareerMatchStore.start(player:p,state:s,in:c);try CareerMatchStore.advance(player:p,state:s,record:game,revision:game.revision,input:.pitch,pitchCode:p.pitches[0].code,in:c)
            key=game.key;bytes=game.payload
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),game=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first {$0.key == key})
        XCTAssertEqual(owner.seasonReviews?.first,review);XCTAssertEqual(owner.seasonGoalReports,report);XCTAssertEqual(game.payload,bytes)
        let membershipID=try XCTUnwrap(owner.seasonGoals?.first).role.membershipID
        XCTAssertEqual(owner.latestSeasonReview(membershipID:membershipID,through:2031)?.review,review)
        try CareerMatchStore.advance(player:p,state:s,record:game,revision:game.revision,input:.automatic,in:c)
        let after=p.fatigue,saved=game.payload
        XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:game,revision:game.revision,input:.automatic,in:c))
        XCTAssertEqual(game.payload,saved);XCTAssertEqual(p.fatigue,after)
    }
}

extension CareerCalendarTests {
    func testNPCAttackProfilesAreDeterministicRoleCompleteAndValidated() throws {
        for level in ["highschool","college","domestic-development","mlb-development","domestic-first-team","npb-first-team","mlb-first-team"] {
            let roster=MatchNPCFielders.make(year:2030,competition:level,homeID:"A",awayID:"B"),attack=MatchNPCAttack.make(roster:roster)
            XCTAssertEqual(attack,MatchNPCAttack.make(roster:roster));try attack.validate(roster:roster)
            XCTAssertEqual(attack.home,MatchNPCAttack.make(roster:MatchNPCFielders.make(year:2030,competition:level,homeID:"B",awayID:"A")).away)
            XCTAssertEqual(attack.home.ordered.count,9)
            XCTAssertTrue((3...4).contains(attack.away.starter.pitches.count))
            XCTAssertGreaterThan(attack.home.starter.fastball,attack.home.starter.speed("changeup"))
            var bad=attack;bad.home.starter.control = .nan;XCTAssertThrowsError(try bad.validate(roster:roster))
            bad=attack;bad.away.batters.removeLast();XCTAssertThrowsError(try bad.validate(roster:roster))
            bad=attack;bad.version=2;XCTAssertThrowsError(try bad.validate(roster:roster))
        }
    }
    func testNPCAttackPreviewFreezeBothRolesResumeAndResultOnce() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,packet)=try acceptance(role),c=store.mainContext
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:packet.offers[0].id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let analysis=try CareerMatchStore.opposition(player:p,state:s),revision=s.revision,fatigue=p.fatigue
            let choice:MatchPlanChoice=role == .batter ? .contact:.control
            XCTAssertThrowsError(try CareerMatchStore.startPrepared(player:p,state:s,choice:choice,date:p.gameDate,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
            let row=try CareerMatchStore.startPrepared(player:p,state:s,choice:choice,date:p.gameDate,revision:s.revision,in:c)
            let before=try row.snapshot(),attack=try XCTUnwrap(before.npcAttack)
            XCTAssertEqual(before.preparation?.version,2);XCTAssertEqual(before.preparation?.analysis,analysis)
            let code=before.deliveryPitchCode(requested:p.pitches.first?.code),ball=before.delivery(pitchCode:code)
            let control=role == .batter ? ManualMatchInput():ManualMatchInput(release:ManualMatchRules.releaseCenter)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:role == .batter ? .watch:.pitch,pitchCode:code,control:control,in:c)
            let after=try row.snapshot();XCTAssertEqual(after.npcAttack,attack);XCTAssertEqual(after.lastManual?.pitchCode,code);XCTAssertEqual(after.lastManual?.speed,ball.speed)
            let bytes=row.payload;XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,bytes)
            var invalid=after
            if after.isHome {invalid.npcAttack?.away.starter.control += 1} else {invalid.npcAttack?.home.starter.control += 1}
            row.payload=try JSONEncoder().encode(invalid);XCTAssertThrowsError(try row.snapshot());c.rollback()
            XCTAssertEqual(row.payload,bytes)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let saved=row.payload,earned=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            XCTAssertEqual(row.payload,saved);XCTAssertEqual(p.fatigue,earned)
        }
    }
    func testNPCAttackChangesPitchFlightAndActualBattingOutcomesAndRelief() throws {
        var game=ScoutingReferenceSimulation.fixture(role:.batter,position:"SS",values:PlayerArchetype.initial(for:.batter).values,seed:11,home:false,tracked:true,battedBallVersion:1,npcFieldersVersion:1,npcAttackVersion:1)
        let chosen=game.deliveryPitchCode(requested:"unowned-code")
        let pitcher=try XCTUnwrap(game.npcActivePitcher)
        XCTAssertTrue(pitcher.pitches.contains(chosen));XCTAssertEqual(game.delivery().exactSpeed,pitcher.speed(chosen))
        XCTAssertEqual(game.delivery(pitchCode:"slider"),game.delivery(pitchCode:"fork"),"batter cannot choose the opponent's pitch")
        game.pitching?.homePitches=200;game.finishPitcherPlate(home:true,previousHalf:game.half)
        XCTAssertEqual(game.npcActivePitcher?.id,game.npcAttack?.home.relief.id)
        var lowHits=0,highHits=0,lowFaced=0,highFaced=0
        for seed in 1...64 {
            var low=ScoutingReferenceSimulation.fixture(role:.pitcher,position:"P",values:PlayerArchetype.initial(for:.pitcher).values,seed:UInt64(seed),home:true,tracked:true,battedBallVersion:1,npcFieldersVersion:1,npcAttackVersion:1)
            var high=low
            for i in 0..<9 {
                low.npcAttack?.away.batters[i].contact=25;low.npcAttack?.away.batters[i].power=25;low.npcAttack?.away.batters[i].discipline=25
                high.npcAttack?.away.batters[i].contact=90;high.npcAttack?.away.batters[i].power=90;high.npcAttack?.away.batters[i].discipline=90
            }
            XCTAssertLessThan(try XCTUnwrap(high.npcBatter).swingChance(inZone:false),try XCTUnwrap(low.npcBatter).swingChance(inZone:false))
            try low.advance(.automatic);try high.advance(.automatic)
            lowHits += low.line.hitsAllowed;highHits += high.line.hitsAllowed
            lowFaced += low.scoutingPerformance!.battersFaced;highFaced += high.scoutingPerformance!.battersFaced
        }
        XCTAssertGreaterThan(Double(highHits)/Double(highFaced),Double(lowHits)/Double(lowFaced),"fixed paired seeds must show actual lineup impact")
    }
    func testNPCAttackLegacyDecodeRetainsOldRulesAndStandardRoutesRemainEquivalent() throws {
        for role in PlayerRole.allCases {
            let initial=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? "SS":"P",values:PlayerArchetype.initial(for:role).values,seed:312,home:true,tracked:true,battedBallVersion:1,npcFieldersVersion:1)
            var json=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(initial)) as? [String:Any]);json.removeValue(forKey:"npcAttack")
            var old=try JSONDecoder().decode(CareerMatch.self,from:JSONSerialization.data(withJSONObject:json)),copy=initial
            XCTAssertNil(old.npcAttack);XCTAssertFalse(old.scoutingEnvironment!.contains("-attack"))
            try old.advance(.automatic);try copy.advance(.automatic);XCTAssertEqual(old,copy)
            var modern=initial;modern.npcAttack=MatchNPCAttack.make(roster:try XCTUnwrap(modern.npcFielders))
            var auto=modern,direct=modern,mixed=modern
            try ScoutingReferenceSimulation.run(&auto,mode:.automatic);try ScoutingReferenceSimulation.run(&direct,mode:.direct);try ScoutingReferenceSimulation.run(&mixed,mode:.mixed)
            XCTAssertEqual(auto.random,direct.random);XCTAssertEqual(auto.random,mixed.random)
            XCTAssertEqual(auto.line,direct.line);XCTAssertEqual(auto.line,mixed.line);XCTAssertEqual(auto.fieldPlays,direct.fieldPlays)
            XCTAssertTrue(auto.scoutingEnvironment!.contains("-attack1-"))
            let reference=try XCTUnwrap(ScoutingReferenceSimulation.make(environment:auto.scoutingEnvironment!,role:role,position:role == .batter ? "SS":"P"));try reference.validate()
            let roster=MatchNPCFielders.make(year:2026,competition:"domestic-development",homeID:"dev-harbors",awayID:"dev-comets")
            let adult=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? "SS":"P",values:PlayerArchetype.initial(for:role).values,seed:13,home:true,tracked:true,battedBallVersion:1,npcFieldersVersion:1,assessmentRoster:roster,npcAttackVersion:1,competition:"domestic-development")
            let adultRef=try XCTUnwrap(ScoutingReferenceSimulation.adult(environment:adult.scoutingEnvironment!,role:role,position:role == .batter ? "SS":"P"));try adultRef.validate()
        }
    }
}


extension CareerCalendarTests {
    func testNPCAttackDiskReopenAndLegacyStoredMatchNeverBackfills() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("opponent.store");var id:UUID!,bytes:Data!,saved:CareerMatch!
        do {
            let (store,p,s,packet)=try acceptance(.batter,legacyURL:url,legacyVersion:15),c=store.mainContext;id=p.id
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:packet.offers[0].id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let row=try CareerMatchStore.startPrepared(player:p,state:s,choice:.contact,date:p.gameDate,revision:s.revision,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.watch,control:ManualMatchInput(),in:c)
            bytes=row.payload;saved=try row.snapshot()
        }
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        let row=try CareerMatchStore.start(player:p,state:s,in:c)
        XCTAssertEqual(row.payload,bytes);XCTAssertEqual(try row.snapshot(),saved)
        XCTAssertEqual(try row.snapshot().delivery(),saved.delivery())
        // Existing pre-feature games are not rewritten when a player resumes them.
        var legacy=saved!;legacy.npcAttack=nil;legacy.playerRecords=nil;legacy.pitchLog=nil;legacy.npcReadiness=nil
        let prep=try XCTUnwrap(legacy.preparation)
        legacy.preparation=MatchPreparation(version:1,fixtureID:prep.fixtureID,choice:prep.choice,analysis:MatchOppositionAnalysis.make(roster:try XCTUnwrap(legacy.npcFielders),isHome:legacy.isHome))
        row.payload=try JSONEncoder().encode(legacy);try c.save();let raw=row.payload
        XCTAssertEqual(try CareerMatchStore.startPrepared(player:p,state:s,choice:.contact,date:p.gameDate,revision:-1,in:c).payload,raw)
        XCTAssertNil(try row.snapshot().npcAttack);XCTAssertEqual(try row.snapshot().preparation?.version,1)
        // Restore the new saved snapshot and finish it only once after disk reopen.
        row.payload=bytes;try c.save()
        try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
        let complete=row.payload,fatigue=p.fatigue
        XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
        XCTAssertEqual(row.payload,complete);XCTAssertEqual(p.fatigue,fatigue)
    }
}

extension CareerCalendarTests {
    func testOpponentVisualPitchSharesMatchSelectorWithoutChangingSavedProfile() throws {
        var game=ScoutingReferenceSimulation.fixture(role:.batter,position:"SS",values:PlayerArchetype.initial(for:.batter).values,seed:11,home:false,tracked:true,battedBallVersion:1,npcFieldersVersion:1,npcAttackVersion:1)
        for _ in 0..<2 {
            let pitcher=try XCTUnwrap(game.npcActivePitcher),before=game
            var observed=[String:Int]()
            for draw in 0..<100 {var sample=game;sample.random=UInt64(draw)<<16;observed[sample.deliveryPitchCode(requested:nil),default:0] += 1}
            XCTAssertEqual(pitcher.selectionShares.reduce(0,+),100)
            XCTAssertEqual(pitcher.pitches.map {observed[$0,default:0]},pitcher.selectionShares)
            XCTAssertEqual(game,before)
            game.pitching?.homePitches=200;game.finishPitcherPlate(home:true,previousHalf:game.half)
        }
        XCTAssertNotNil(MatchArt.opponentPortrait,"approved portrait must be present in the native bundle")
    }
}

extension CareerCalendarTests {
    private func recordedGame(_ role:PlayerRole,seed:UInt64,home:Bool) -> CareerMatch {
        let template=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? "SS":"P",values:PlayerArchetype.initial(for:role).values,seed:seed,home:home,tracked:true,battedBallVersion:1,npcFieldersVersion:1)
        var game=CareerMatch(random:seed,isHome:home,role:role.rawValue,appearance:true,contact:template.contact,power:template.power,discipline:template.discipline,mastery:template.mastery)
        game.controlVersion=2;game.trainingEffectsVersion=1;game.detailedFieldVersion=5;game.battedBallVersion=1
        game.fieldStats=template.fieldStats;game.abilityStats=template.abilityStats;game.npcFielders=template.npcFielders
        game.npcAttack=MatchNPCAttack.make(roster:template.npcFielders!)
        game.pitching=MatchPitching(startingFatigue:24);game.fieldPlays=[];game.runnerProfiles=[nil,nil,nil];game.scoutingPerformance = .tracked
        game.playerRecords=MatchPlayerRecords.make(match:game,careerID:UUID(uuidString:"11111111-1111-4111-8111-111111111111")!,fixtureID:"records-test")
        return game
    }
    func testPlayerRecordsObserveBothRolesHomeAwayWithoutChangingAnyJudgmentOrRNG() throws {
        for role in PlayerRole.allCases {for home in [false,true] {for seed in 1...8 {
            var game=recordedGame(role,seed:UInt64(seed),home:home),old=game
            old.playerRecords=nil
            game.settle();old.settle();try game.playerRecords?.validate(match:game)
            for _ in 0..<7 where !game.completed {
                let code=game.deliveryPitchCode(requested:game.mastery.keys.sorted().first)
                let input:MatchInput=role == .pitcher ? .pitch:.swing
                let delivery=game.delivery(pitchCode:code)
                let control=role == .pitcher ? ManualMatchInput(release:0.68):ManualMatchInput(x:delivery.x,y:delivery.y,timing:0.82)
                try game.advance(input,pitchCode:code,control:control);try old.advance(input,pitchCode:code,control:control)
                try game.playerRecords?.validate(match:game)
                var projected=game;projected.playerRecords=nil;XCTAssertEqual(projected,old)
            }
            if !game.completed {try game.advance(.automatic);try old.advance(.automatic)}
            let ledger=try XCTUnwrap(game.playerRecords);try ledger.validate(match:game)
            game.playerRecords=nil;XCTAssertEqual(game,old)
            XCTAssertEqual(ledger.home.battingTotal.runs,game.homeScore);XCTAssertEqual(ledger.away.battingTotal.runs,game.awayScore)
            XCTAssertTrue(ledger.home.batting.allSatisfy {$0.counts.plateAppearances > 0})
            XCTAssertTrue(ledger.away.batting.allSatisfy {$0.counts.plateAppearances > 0})
            let own=home ? ledger.home:ledger.away,id=ledger.careerID.uuidString
            if role == .batter {
                let b=try XCTUnwrap(own.batting.first {$0.id == id}).counts
                XCTAssertEqual(b.plateAppearances,game.line.plateAppearances);XCTAssertEqual(b.atBats,game.line.atBats)
                XCTAssertEqual(b.hits,game.line.hits);XCTAssertEqual(b.homeRuns,game.line.homeRuns);XCTAssertEqual(b.rbi,game.line.rbi)
            } else {
                let p=try XCTUnwrap(own.pitching.first {$0.id == id}).counts
                XCTAssertEqual(p.pitches,game.line.pitches);XCTAssertEqual(p.outs,game.line.pitchingOuts)
                XCTAssertEqual(p.runsAllowed,game.line.runsAllowed);XCTAssertEqual(p.hits,game.line.hitsAllowed)
            }
        }}}
    }
    func testPlayerRecordClassificationsKeepErrorsChoicesAndInheritedRunsSeparate() throws {
        let game=recordedGame(.batter,seed:10,home:true)
        var records=try XCTUnwrap(game.playerRecords)
        records.recordPitch(home:false,relief:true)
        for result in ["안타","2루타","3루타","실책 출루","야수 선택","삼진"] {
            records.recordPlate(home:true,order:0,battingRelief:false,pitchingRelief:true,result:result,play:nil,runs:0,outsAdded:result == "삼진" ? 1:0,rbi:0,responsible:[])
        }
        let b=records.home.batting[0].counts,p=records.away.pitching[1].counts
        XCTAssertEqual(b.hits,3);XCTAssertEqual(b.doubles,1);XCTAssertEqual(b.triples,1)
        XCTAssertEqual(b.reachedOnError,1);XCTAssertEqual(b.fieldersChoices,1);XCTAssertEqual(p.hits,3)
        records.runners=[records.home.batting[1].id,nil,nil]
        records.recordPlate(home:true,order:0,battingRelief:false,pitchingRelief:true,result:"홈런",play:nil,runs:2,outsAdded:0,rbi:2,responsible:["away-starter","away-relief"])
        XCTAssertEqual(records.home.batting[1].counts.runs,1);XCTAssertEqual(records.home.batting[0].counts.runs,1)
        XCTAssertEqual(records.away.pitching[0].counts.runsAllowed,1);XCTAssertEqual(records.away.pitching[1].counts.runsAllowed,1)
        XCTAssertEqual(records.away.pitching[1].counts.homeRuns,1)
        // The P batting slot switches identity on relief without changing the existing P ability model.
        let order=try XCTUnwrap(records.home.batting.first {$0.position == "P"}).order-1
        records.recordPlate(home:true,order:order,battingRelief:true,pitchingRelief:true,result:"범타",play:nil,runs:0,outsAdded:2,rbi:0,responsible:[])
        XCTAssertEqual(records.home.batting.last?.id,records.home.pitching[1].id)
        XCTAssertEqual(records.away.pitching[1].counts.outs,3)
    }
    func testPlayerRecordsOfficialAtomicCompletionResumeAndSeasonReadCountOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try fixture(date:"2026-04-01",role:role),c=store.mainContext
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let rev=s.revision
            XCTAssertThrowsError(try CareerMatchStore.start(player:p,state:s,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(s.revision,rev)
            let row=try CareerMatchStore.start(player:p,state:s,in:c),start=try row.snapshot()
            XCTAssertNotNil(start.playerRecords)
            XCTAssertTrue(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c).players.isEmpty)
            let code=p.pitches.first?.code
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:role == .batter ? .watch:.pitch,pitchCode:code,control:role == .batter ? ManualMatchInput():ManualMatchInput(release:0.68),in:c)
            let partial=row.payload,revision=row.revision,fatigue=p.fatigue,calendar=s.revision
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,partial)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:revision,input:.automatic,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(row.payload,partial);XCTAssertEqual(row.revision,revision);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,calendar)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let bytes=row.payload,reward=p.fatigue,ledger=try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c)
            XCTAssertEqual(ledger.fixtureIDs,[row.fixtureID]);XCTAssertEqual(ledger.uncollectedGames,0);XCTAssertGreaterThanOrEqual(ledger.players.count,20)
            XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",records:[row,row]),ledger)
            XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c),ledger)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            XCTAssertEqual(row.payload,bytes);XCTAssertEqual(p.fatigue,reward)
            XCTAssertTrue(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2027,competition:"highschool",in:c).players.isEmpty)
            XCTAssertTrue(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"college",in:c).players.isEmpty)
            XCTAssertTrue(try CareerMatchStore.seasonPlayerRecords(playerID:UUID(),year:2026,competition:"highschool",records:[row]).players.isEmpty)
            XCTAssertTrue(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",through:GameDate("2026-03-31"),in:c).players.isEmpty)
        }
    }
    func testPlayerRecordsDiskReopenAndLegacyNilNeverBackfillsBothRoles() throws {
        for role in PlayerRole.allCases {
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
            let url=dir.appendingPathComponent("player-records.store");var id:UUID!,bytes:Data!
            do {
                let store=try CareerStore.makeContainer(url:url),c=store.mainContext
                var d=PlayerDraft();d.name="원장검증";d.schoolID="hs-ref-001";d.role=role
                let p=try CareerStore.create(d,schools:SchoolCatalog.load(),in:c),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
                id=p.id;try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let row=try CareerMatchStore.start(player:p,state:s,in:c);bytes=row.payload
            }
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
            let row=try CareerMatchStore.start(player:p,state:s,in:c);XCTAssertEqual(row.payload,bytes)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let complete=row.payload,sum=try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c)
            c.rollback();XCTAssertEqual(row.payload,complete);XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c),sum)
            let reopened=try CareerStore.makeContainer(url:url),rc=reopened.mainContext
            let rp=try XCTUnwrap(rc.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),rs=try XCTUnwrap(rc.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
            let rr=try CareerMatchStore.start(player:rp,state:rs,in:rc),fatigue=rp.fatigue
            XCTAssertEqual(rr.payload,complete);XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:id,year:2026,competition:"highschool",in:rc),sum)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:rp,state:rs,record:rr,revision:rr.revision,input:.automatic,in:rc))
            XCTAssertEqual(rp.fatigue,fatigue)
            // A current game depends on its records. Reject that corrupt combination, then use the pre-collector engine state.
            var missingRecords=try row.snapshot();missingRecords.playerRecords=nil
            row.payload=try JSONEncoder().encode(missingRecords)
            XCTAssertThrowsError(try row.snapshot())
            var old=CareerMatch(random:91,isHome:missingRecords.isHome,role:role.rawValue,appearance:true,
                contact:65,power:75,discipline:60,mastery:["four-seam":72])
            try old.advance(.automatic)
            row.rulesVersion="native-match-v1";row.completed=old.completed
            row.payload=try JSONEncoder().encode(old);try c.save();let original=row.payload
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,original)
            let missing=try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c)
            XCTAssertEqual(missing.uncollectedGames,1);XCTAssertTrue(missing.players.isEmpty)
        }
    }
    func testPlayerRecordsValidationRejectsMismatchedTotalsMetadataAndRunnerIdentity() throws {
        var game=recordedGame(.pitcher,seed:27,home:true);game.settle()
        let records=try XCTUnwrap(game.playerRecords);try records.validate(match:game)
        game.playerRecords?.away.batting[0].counts.singles += 1
        XCTAssertThrowsError(try game.playerRecords?.validate(match:game))
        game.playerRecords=records;game.playerRecords?.home.pitching[0].counts.runsAllowed += 1
        XCTAssertThrowsError(try game.playerRecords?.validate(match:game))
        game.playerRecords=records;game.playerRecords?.runners=["not-a-player",nil,nil]
        XCTAssertThrowsError(try game.playerRecords?.validate(match:game))
        game.playerRecords=records;game.playerRecords?.version=2
        XCTAssertThrowsError(try game.playerRecords?.validate(match:game))
        let (store,p,s)=try fixture(date:"2026-04-01",role:.batter),c=store.mainContext
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let row=try CareerMatchStore.start(player:p,state:s,in:c)
        row.fixtureID="mismatched-fixture";XCTAssertThrowsError(try row.snapshot());c.rollback()
    }
    func testPlayerRecordsNonAppearanceCollectsOnlyAfterExplicitTeamGameAndOldPendingRemainsNil() throws {
        let (store,p,s)=try fixture(date:"2026-04-07",role:.pitcher),c=store.mainContext
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let row=try CareerMatchStore.start(player:p,state:s,in:c)
        XCTAssertFalse(row.appearance);XCTAssertFalse(row.completed)
        XCTAssertEqual(try row.snapshot().playerRecords?.home.battingTotal.plateAppearances,0)
        var collected=try row.snapshot();try collected.advance(.automatic);try collected.playerRecords?.validate(match:collected)
        XCTAssertGreaterThan(collected.playerRecords!.home.battingTotal.plateAppearances,0)
        XCTAssertFalse([collected.playerRecords!.home,collected.playerRecords!.away].flatMap(\.batting).contains {$0.id == p.id.uuidString})
        var old=try row.snapshot();old.playerRecords=nil;row.payload=try JSONEncoder().encode(old);try c.save()
        XCTAssertNil(try CareerMatchStore.start(player:p,state:s,in:c).snapshot().playerRecords)
        try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
        XCTAssertNil(try row.snapshot().playerRecords)
        XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c).uncollectedGames,1)
    }
}

extension CareerCalendarTests {
    func testPlayerRecordsSeasonAddsTwoCompletedGamesAndRejectsConflictingDuplicate() throws {
        var first=recordedGame(.batter,seed:41,home:false),second=first
        let careerID=first.playerRecords!.careerID,roster=first.npcFielders!
        let a=SeasonFixture(number:1,date:try GameDate("2026-04-01"),homeID:roster.home.teamID,awayID:roster.away.teamID)
        let b=SeasonFixture(number:2,date:try GameDate("2026-04-07"),homeID:roster.home.teamID,awayID:roster.away.teamID)
        first.playerRecords=MatchPlayerRecords.make(match:first,careerID:careerID,fixtureID:a.id)
        second.random=42;second.playerRecords=MatchPlayerRecords.make(match:second,careerID:careerID,fixtureID:b.id)
        try first.advance(.automatic);try second.advance(.automatic)
        let r1=try CareerMatchRecord(verificationPlayerID:careerID,teamID:roster.away.teamID,fixture:a,match:first,fatigue:24)
        let r2=try CareerMatchRecord(verificationPlayerID:careerID,teamID:roster.away.teamID,fixture:b,match:second,fatigue:24)
        let total=try CareerMatchStore.seasonPlayerRecords(playerID:careerID,year:2026,competition:"highschool",records:[r1,r2,r1])
        XCTAssertEqual(total.fixtureIDs,[a.id,b.id].sorted())
        let own=try XCTUnwrap(total.players.first {$0.id == careerID.uuidString})
        XCTAssertEqual(own.battingGames,2);XCTAssertEqual(own.batting.hits,first.line.hits+second.line.hits)
        XCTAssertEqual(own.batting.atBats,first.line.atBats+second.line.atBats)
        let earlier=try CareerMatchStore.seasonPlayerRecords(playerID:careerID,year:2026,competition:"highschool",through:a.date,records:[r1,r2])
        XCTAssertEqual(earlier.fixtureIDs,[a.id])
        var conflict=second
        conflict.playerRecords=MatchPlayerRecords(version:1,careerID:careerID,fixtureID:a.id,year:2026,competition:"highschool",home:second.playerRecords!.home,away:second.playerRecords!.away,runners:second.playerRecords!.runners)
        let r3=try CareerMatchRecord(verificationPlayerID:careerID,teamID:roster.away.teamID,fixture:a,match:conflict,fatigue:24)
        XCTAssertThrowsError(try CareerMatchStore.seasonPlayerRecords(playerID:careerID,year:2026,competition:"highschool",records:[r1,r3]))
    }
}

extension CareerCalendarTests {
    private func completeLeagueOpening(_ role:PlayerRole) throws -> (ModelContainer,CareerPlayer,CareerCalendarState,CareerMatchRecord) {
        let (store,p,s)=try fixture(date:"2026-04-01",role:role),c=store.mainContext
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let row=try CareerMatchStore.start(player:p,state:s,in:c)
        try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
        return (store,p,s,row)
    }
    func testAutomaticLeagueSimulatesDeterministicCompleteNPCBoxScoreAcrossLevels() throws {
        let id=UUID(uuidString:"22222222-2222-4222-8222-222222222222")!
        for level in ["highschool","college","domestic-development","mlb-development","domestic-first-team","npb-first-team","mlb-first-team"] {
            let teams=level == "highschool" ? ["hs-ref-001","hs-ref-002"]:CareerTeamDirectory.teams(level:level)
            let f=SeasonFixture(number:1,date:try GameDate("2026-04-01"),homeID:teams[0],awayID:teams[1])
            let a=try AutomaticLeagueStore.simulate(playerID:id,fixture:f,competition:level)
            XCTAssertEqual(a,try AutomaticLeagueStore.simulate(playerID:id,fixture:f,competition:level))
            XCTAssertTrue(a.completed);XCTAssertFalse(a.appearance);XCTAssertEqual(a.line,MatchLine());XCTAssertEqual(a.fatigueCost,0)
            XCTAssertNil(a.abilityExperience);XCTAssertNil(a.positionExperience);XCTAssertNil(a.scoutingPerformance)
            XCTAssertEqual(a.fieldPlays,[]);XCTAssertNil(a.homeRuns)
            let box=try XCTUnwrap(a.playerRecords)
            XCTAssertEqual(box.home.battingTotal.runs,a.homeScore);XCTAssertEqual(box.away.battingTotal.runs,a.awayScore)
            XCTAssertGreaterThan(box.home.battingTotal.plateAppearances,0);XCTAssertGreaterThan(box.away.battingTotal.plateAppearances,0)
            XCTAssertEqual(box.home.pitchingTotal.runsAllowed,a.awayScore)
            XCTAssertFalse((box.home.batting+box.away.batting).contains {$0.id == id.uuidString})
            let row=try CareerLeagueGameRecord(playerID:id,fixture:f,competition:level,match:a)
            XCTAssertEqual(try row.snapshot(),a)
        }
    }
    func testAutomaticLeagueDateSaveAddsTwoOtherGamesAndSeasonRecordsOnlyOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,own)=try completeLeagueOpening(role),c=store.mainContext
            let original=own.payload,rev=s.revision,fatigue=p.fatigue
            let reports=try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload)
            XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c).results.count,1)
            XCTAssertTrue(try AutomaticLeagueStore.records(playerID:p.id,in:c).isEmpty)
            // A repeated staging call must not create duplicate fixtures or commit the date.
            try AutomaticLeagueStore.completeDay(player:p,state:s,date:GameDate(p.gameDate),in:c)
            try AutomaticLeagueStore.completeDay(player:p,state:s,date:GameDate(p.gameDate),in:c)
            XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,in:c).count,2);c.rollback()
            try CalendarProgression.advanceDay(player:p,state:s,revision:rev,in:c)
            let rows=try AutomaticLeagueStore.records(playerID:p.id,in:c),payloads=Dictionary(uniqueKeysWithValues:rows.map {($0.key,$0.payload)})
            XCTAssertEqual(rows.count,2);XCTAssertEqual(p.gameDate,"2026-04-02");XCTAssertEqual(p.fatigue,max(0,fatigue-4))
            let league=try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c)
            XCTAssertEqual(league.results.count,3);XCTAssertEqual(league.results.filter(\.automatic).count,2)
            for row in rows {
                let m=try row.snapshot(),score=try XCTUnwrap(league.results.first {$0.id == row.fixtureID})
                XCTAssertEqual(score.homeScore,m.homeScore);XCTAssertEqual(score.awayScore,m.awayScore)
                XCTAssertFalse(score.fixture.includes(p.schoolID))
            }
            let totals=try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c)
            XCTAssertEqual(totals.fixtureIDs.count,3);XCTAssertEqual(totals.uncollectedGames,0)
            XCTAssertEqual(totals.teamGames.count, 6); XCTAssertTrue(totals.teamGames.values.allSatisfy { $0 == 1 })
            XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",records:[own],automatic:rows+rows),totals)
            for _ in 0..<2 {
                XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),league)
                XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c),totals)
            }
            XCTAssertEqual(own.payload,original);XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).count,1)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),reports)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues:try AutomaticLeagueStore.records(playerID:p.id,in:c).map {($0.key,$0.payload)}),payloads)
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:rev,automaticRest:true,in:c))
        }
    }
    func testAutomaticLeagueFailedDayRollsBackGamesCountersDateAndRetryIsDeterministic() throws {
        let (store,p,s,own)=try completeLeagueOpening(.batter),c=store.mainContext
        let original=own.payload,rev=s.revision,fatigue=p.fatigue,before=try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c)
        var staged=[String:CareerMatch]()
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:rev,in:c,save:{context in
            staged=try Dictionary(uniqueKeysWithValues:AutomaticLeagueStore.records(playerID:p.id,in:context).map {($0.fixtureID,try $0.snapshot())})
            throw MatchError.invalidRecord
        }))
        XCTAssertEqual(staged.count,2);XCTAssertEqual(p.gameDate,"2026-04-01");XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,rev)
        XCTAssertTrue(try AutomaticLeagueStore.records(playerID:p.id,in:c).isEmpty);XCTAssertEqual(own.payload,original)
        XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),before)
        try CalendarProgression.advanceDay(player:p,state:s,revision:rev,in:c)
        XCTAssertEqual(try Dictionary(uniqueKeysWithValues:AutomaticLeagueStore.records(playerID:p.id,in:c).map {($0.fixtureID,try $0.snapshot())}),staged)
    }
    func testAutomaticLeagueBulkStopsBeforeFutureFixtureAndPendingGameBlocksWithoutRows() async throws {
        let (store,p,s,own)=try completeLeagueOpening(.batter),c=store.mainContext
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        let rows=try AutomaticLeagueStore.records(playerID:p.id,in:c).map(\.payload)
        let batch=try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
        XCTAssertEqual(batch.stop,.fixture);XCTAssertEqual(p.gameDate,"2026-04-07")
        XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,in:c).map(\.payload),rows)
        XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c).fixtureIDs.count,3)
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let pending=try CareerMatchStore.start(player:p,state:s,in:c),raw=pending.payload
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c))
        XCTAssertEqual(pending.payload,raw);XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,in:c).count,2)
        try CareerMatchStore.advance(player:p,state:s,record:pending,revision:pending.revision,input:.automatic,in:c)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,in:c).count,4);XCTAssertTrue(own.completed)
    }
    func testAutomaticLeagueRejectsDamagedFutureAndOwnFixtureRowsWithoutResettingThem() throws {
        let (store,p,s,own)=try completeLeagueOpening(.batter),c=store.mainContext
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        let row=try XCTUnwrap(AutomaticLeagueStore.records(playerID:p.id,in:c).first),raw=row.payload
        var m=try row.snapshot();m.homeScore += 1;row.payload=try JSONEncoder().encode(m)
        XCTAssertThrowsError(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c))
        XCTAssertThrowsError(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c));c.rollback()
        XCTAssertEqual(row.payload,raw)
        let plan=try s.competition(for:p,year:2026)
        let f=try XCTUnwrap(plan.fixtures.first {$0.date > (try! GameDate(p.gameDate)) && !$0.includes(plan.teamID)})
        c.insert(try CareerLeagueGameRecord(playerID:p.id,fixture:f,competition:"highschool",match:AutomaticLeagueStore.simulate(playerID:p.id,fixture:f,competition:"highschool")))
        XCTAssertThrowsError(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c));c.rollback()
        let ownFixture=try XCTUnwrap(plan.fixtures.first {$0.id == own.fixtureID})
        c.insert(try CareerLeagueGameRecord(playerID:p.id,fixture:ownFixture,competition:"highschool",match:AutomaticLeagueStore.simulate(playerID:p.id,fixture:ownFixture,competition:"highschool")))
        XCTAssertThrowsError(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c))
        XCTAssertThrowsError(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c));c.rollback()
        XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,in:c).count,2)
    }
    func testAutomaticLeagueFullThirtyGameSeasonKeepsNinetyUniqueScoresAndCounters() throws {
        let (store,p,s)=try fixture(date:"2026-04-01",role:.pitcher),c=store.mainContext
        let fixtures=try s.fixtures(for:p,year:2026)
        for fixture in fixtures {
            p.gameDate=fixture.date.description;try c.save()
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let own=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:own,revision:own.revision,input:.automatic,in:c)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        }
        let league=try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c)
        XCTAssertEqual(league.results.count,90);XCTAssertTrue(league.standings.allSatisfy {$0.games == 30})
        XCTAssertEqual(league.standings.map(\.wins).reduce(0,+),league.standings.map(\.losses).reduce(0,+))
        XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,in:c).count,60)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).count,30)
        let stats=try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c)
        XCTAssertEqual(stats.fixtureIDs.count,90);XCTAssertEqual(Set(stats.fixtureIDs).count,90)
        let own=try XCTUnwrap(stats.players.first {$0.id == p.id.uuidString});XCTAssertEqual(own.pitchingGames,6)
        p.gameDate="2027-04-01";try CareerPathStore.synchronize(player:p,calendar:s,in:c);try c.save()
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let next=try CareerMatchStore.start(player:p,state:s,in:c)
        try CareerMatchStore.advance(player:p,state:s,record:next,revision:next.revision,input:.automatic,in:c)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,year:2026,in:c).count,60)
        XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,year:2027,in:c).count,2)
        XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c),stats)
        XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),league)
        XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2027,competition:"highschool",in:c).fixtureIDs.count,3)
    }
    func testAutomaticLeagueV13MigrationKeepsPastScoresPendingRecordsAndOtherCareer() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("auto-league-v13.store")
        let original=try await {() async throws -> (UUID,UUID,[String:Data],AnnualLeague,[Data]) in
            let schema=Schema(versionedSchema:CareerSchemaV13.self)
            let store=try ModelContainer(for:schema,configurations:[ModelConfiguration("Career",schema:schema,url:url,cloudKitDatabase:.none)]),c=store.mainContext;c.autosaveEnabled=false
            var d=PlayerDraft();d.schoolID="hs-ref-001";d.name="자동기록타자"
            let p=try CareerStore.create(d,schools:SchoolCatalog.load(),in:c)
            d.role = .pitcher;d.name="독립투수";let other=try CareerStore.create(d,schools:SchoolCatalog.load(),in:c)
            let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == p.id}),os=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == other.id})
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let first=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:first,revision:first.revision,input:.automatic,in:c)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            _ = try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c);_ = try CareerMatchStore.start(player:p,state:s,in:c)
            try CalendarProgression.rest(player:other,state:os,revision:os.revision,in:c);_ = try CareerMatchStore.start(player:other,state:os,in:c)
            let rows=try c.fetch(FetchDescriptor<CareerMatchRecord>())
            return (p.id,other.id,Dictionary(uniqueKeysWithValues:rows.map {($0.key,$0.payload)}),try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload))
        }()
        let store=try CareerStore.makeContainer(url:url),c=store.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == original.0}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == p.id})
        XCTAssertEqual(Dictionary(uniqueKeysWithValues:try c.fetch(FetchDescriptor<CareerMatchRecord>()).map {($0.key,$0.payload)}),original.2)
        XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c),original.3)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),original.4)
        XCTAssertTrue(try AutomaticLeagueStore.records(playerID:p.id,in:c).isEmpty)
        let pending=try CareerMatchStore.start(player:p,state:s,in:c)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c))
        try CareerMatchStore.advance(player:p,state:s,record:pending,revision:pending.revision,input:.automatic,in:c)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        let saved=try AnnualLeagueStore.load(player:p,state:s,year:2026,in:c)
        for old in original.3.results {XCTAssertEqual(saved.results.first {$0.id == old.id},old)}
        XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,in:c).count,2)
        XCTAssertTrue(try AutomaticLeagueStore.records(playerID:original.1,in:c).isEmpty)
        let again=try CareerStore.makeContainer(url:url),rc=again.mainContext
        let rp=try XCTUnwrap(rc.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == original.0}),rs=try XCTUnwrap(rc.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == rp.id})
        XCTAssertEqual(try AnnualLeagueStore.load(player:rp,state:rs,year:2026,in:rc),saved)
        XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c),try CareerMatchStore.seasonPlayerRecords(playerID:rp.id,year:2026,competition:"highschool",in:rc))
        let other=try XCTUnwrap(rc.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == original.1})
        XCTAssertEqual(other.gameDate,"2026-04-01")
        let otherRows=try rc.fetch(FetchDescriptor<CareerMatchRecord>()).filter {$0.playerID == other.id}
        XCTAssertEqual(otherRows.count,1);XCTAssertEqual(otherRows[0].payload,original.2[otherRows[0].key])
    }
}

extension CareerCalendarTests {
    func testAutomaticLeagueAdultRegistrationUsesItsOwnCompetitionAndNoSchoolCounters() throws {
        for role in PlayerRole.allCases {
            let (store,p,s,offers)=try acceptance(role),c=store.mainContext
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offers.offers[0].id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let row=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let year=try GameDate(p.gameDate).year,plan=try s.competition(for:p,year:year),level=try XCTUnwrap(plan.membership?.level)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            let automatic=try AutomaticLeagueStore.records(playerID:p.id,in:c)
            XCTAssertEqual(automatic.count,2);XCTAssertTrue(automatic.allSatisfy {$0.competition == level})
            XCTAssertEqual(try AnnualLeagueStore.load(player:p,state:s,year:year,in:c).results.count,3)
            XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:year,competition:level,in:c).fixtureIDs.count,3)
            XCTAssertTrue(try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:year,competition:"highschool",in:c).players.isEmpty)
            XCTAssertFalse(try automatic.map {try $0.snapshot().playerRecords!.home.teamID}.contains(p.schoolID))
        }
    }
}

extension CareerCalendarTests {
    private func earnedContext(_ order:Int,_ initial:String,outs:Int=0,relief:Bool=false,clean:MatchDetailedPlay?=nil,speed:Double=60) -> MatchEarnedPlay {
        MatchEarnedPlay(half:0,order:order,initial:initial,outs:outs,batter:FieldRunnerProfile(speed:speed,responsiblePitcher:relief ? "home-relief":"home-starter"),clean:clean,stats:nil,defending:false,npc:nil)
    }
    private func earnedError(outs:Int,runners:[FieldRunnerProfile?]=[nil,nil,nil]) throws -> (MatchDetailedPlay,MatchDetailedPlay) {
        let clean=DetailedFieldRules.resolve(half:0,order:2,landing:FieldPoint(x:0,y:10),flight:0.6,runners:runners,
            batter:FieldRunnerProfile(speed:60,responsiblePitcher:"home-starter"),outs:outs,stats:nil,defending:false,ownBatter:false,doublePlayEnabled:false,groundBall:true,relayEnabled:true)
        let error=FieldMisplayRules.applying(to:clean,stats:nil,defending:false,draws:[0,0.999,0.999,0.999,0.999,0.999,0.999])
        XCTAssertEqual(clean.outsAdded,1);XCTAssertEqual(error.outsAdded,0);XCTAssertEqual(error.misplay?.reachedOnError,true)
        return (clean,error)
    }
    func testStatRatesUseWholeCountsCorrectDenominatorsAndNoPrematureRounding() throws {
        let a=MatchBattingCounts(plateAppearances:12,atBats:8,singles:1,doubles:1,triples:1,homeRuns:1,walks:3,strikeouts:1,sacrificeFlies:1)
        try a.validate();XCTAssertEqual(a.average!,0.5,accuracy:1e-12);XCTAssertEqual(a.onBasePercentage!,7.0/12,accuracy:1e-12)
        XCTAssertEqual(a.totalBases,10);XCTAssertEqual(a.sluggingPercentage!,1.25,accuracy:1e-12);XCTAssertEqual(a.ops!,7.0/12+1.25,accuracy:1e-12)
        var sum=MatchBattingCounts();sum.add(a);sum.add(MatchBattingCounts(plateAppearances:2,atBats:1,walks:1))
        XCTAssertEqual(sum.average!,4.0/9,accuracy:1e-12);XCTAssertEqual(sum.onBasePercentage!,8.0/14,accuracy:1e-12)
        XCTAssertNil(MatchBattingCounts().average);XCTAssertNil(MatchBattingCounts().ops)
        let walks=MatchBattingCounts(plateAppearances:2,walks:2);XCTAssertEqual(walks.onBasePercentage,1);XCTAssertNil(walks.ops)
        let p=MatchPitchingCounts(pitches:23,battersFaced:7,outs:5,runsAllowed:2,earnedRuns:1)
        XCTAssertEqual(p.innings,"1.2");XCTAssertEqual(p.era!,5.4,accuracy:1e-12)
        XCTAssertNil(MatchPitchingCounts(runsAllowed:1,earnedRuns:1).era)
    }
    func testEarnedRunsMissedThirdOutClosesStarterButRelieverGetsFreshActualOuts() throws {
        for relief in [false,true] {
            var state=MatchEarnedState(half:0)
            _ = state.observe(earnedContext(0,"삼진"),actual:nil,result:"삼진",runs:0,relief:false)
            _ = state.observe(earnedContext(1,"삼진",outs:1),actual:nil,result:"삼진",runs:0,relief:false)
            let (clean,error)=try earnedError(outs:2)
            _ = state.observe(earnedContext(2,"범타",outs:2,clean:clean),actual:error,result:"실책 출루",runs:0,relief:false)
            XCTAssertEqual(state.views.first?.outs,3)
            let bytes=try JSONEncoder().encode(state);var resumed=try JSONDecoder().decode(MatchEarnedState.self,from:bytes)
            let ctx=earnedContext(3,"홈런",outs:2,relief:relief)
            let credits=state.observe(ctx,actual:nil,result:"홈런",runs:2,relief:relief)
            XCTAssertEqual(resumed.observe(ctx,actual:nil,result:"홈런",runs:2,relief:relief),credits);XCTAssertEqual(resumed,state)
            XCTAssertEqual(state.observedRuns,2);XCTAssertEqual(credits,relief ? ["home-relief":1]:[:])
            XCTAssertFalse(state.awarded.contains("0/2"),"error entrant is always unearned")
        }
    }
    func testEarnedRunsInheritedRunnerAndFieldersChoiceStayWithOriginalPitcher() throws {
        for choice in [false,true] {
            var state=MatchEarnedState(half:0)
            _ = state.observe(earnedContext(0,"볼넷",speed:0),actual:nil,result:"볼넷",runs:0,relief:false)
            var outs=0
            if choice {
                var candidate:MatchDetailedPlay?
                for x in [-15.0,0,15] {for y in [10.0,20,30,40] {for flight in [0.1,0.5,1.0] where candidate == nil {
                    let play=DetailedFieldRules.resolve(half:0,order:1,landing:FieldPoint(x:x,y:y),flight:flight,runners:state.runners.map {$0?.profile},
                        batter:earnedContext(1,"범타",relief:true,speed:100).batter,outs:0,stats:nil,defending:false,ownBatter:false,doublePlayEnabled:false,groundBall:true,relayEnabled:true)
                    if play.runners.contains(where:{$0.from == 1 && $0.out}),play.runners.contains(where:{$0.from == 0 && !$0.out}) {candidate=play}
                }}}
                var clean=try XCTUnwrap(candidate);MatchPitching.transferChoiceResponsibility(&clean)
                _ = state.observe(earnedContext(1,"범타",relief:true,clean:clean,speed:100),actual:clean,result:"야수 선택",runs:clean.runs,relief:true)
                outs=clean.outsAdded
            }
            let credits=state.observe(earnedContext(2,"홈런",outs:outs,relief:true),actual:nil,result:"홈런",runs:2,relief:true)
            XCTAssertEqual(credits,["home-starter":1,"home-relief":1])
        }
    }
    func testEarnedRunsExtraAdvanceOnErrorCanBecomeEarnedOnLaterLegalHit() throws {
        let profile=FieldRunnerProfile(speed:30,responsiblePitcher:"home-starter")
        // Canonical scoring fixture: a single leaves the lead runner on third; the error sends him home.
        func movement(_ destination:Int) -> MatchDetailedPlay {
            let bases=DetailedFieldRules.bases
            let batter=DetailedRunner(from:0,destination:1,profile:profile,nodes:[FieldNode(at:0,point:bases[0]),FieldNode(at:5,point:bases[1])])
            let lead=DetailedRunner(from:2,destination:destination,profile:profile,nodes:[FieldNode(at:0,point:bases[2]),FieldNode(at:6,point:bases[destination])])
            return MatchDetailedPlay(version:4,half:0,order:1,landing:FieldPoint(x:20,y:40),flight:1.5,fielder:8,receiver:2,
                ownDefense:false,ownBatter:false,appliedTraits:[],positionDelay:0,pickupAt:3,releaseAt:4,ballAt:5,controlAt:5,
                targetBase:1,targetRunner:0,force:false,out:false,runnerAt:5,runners:[batter,lead],ball:[],fielders:[],
                afterRunners:[profile,nil,destination == 3 ? profile:nil],runs:destination == 4 ? 1:0,outsAdded:0,hitBases:1)
        }
        let clean=movement(3),error=movement(4)
        let runner=EarnedRunner(token:"0/0",profile:profile)
        var state=MatchEarnedState(half:0,runners:[nil,runner,nil])
        let first=state.observe(earnedContext(1,"안타",clean:clean),actual:error,result:error.misplay?.reachedOnError == true ? "실책 출루":"안타",runs:1,relief:false)
        XCTAssertNil(first["home-starter"]);XCTAssertFalse(state.awarded.contains("0/0"))
        let count=state.runners.compactMap {$0}.count+1
        let later=state.observe(earnedContext(2,"홈런",outs:error.outsAdded),actual:nil,result:"홈런",runs:count,relief:false)
        XCTAssertEqual(later["home-starter"],3);XCTAssertTrue(state.awarded.contains("0/0"))
    }
    func testEarnedTrackingBothRolesPreservesJudgmentsRNGAndRatesStayBounded() throws {
        var errors=0,unearned=0
        for role in PlayerRole.allCases {for home in [false,true] {for seed in 1...8 {
            var game=recordedGame(role,seed:UInt64(seed),home:home),old=game
            let id=game.playerRecords!.careerID
            game.playerRecords=MatchPlayerRecords.make(match:game,careerID:id,fixtureID:"records-test",trackEarnedRuns:true)
            old.playerRecords=nil;game.settle();old.settle()
            for _ in 0..<4 where !game.completed {
                let code=game.mastery.keys.sorted().first,input:MatchInput=role == .batter ? .watch:.pitch
                let control=role == .batter ? ManualMatchInput():ManualMatchInput(release:0.68)
                try game.advance(input,pitchCode:code,control:control);try old.advance(input,pitchCode:code,control:control)
                try game.playerRecords?.validate(match:game)
            }
            if !game.completed {try game.advance(.automatic);try old.advance(.automatic)}
            let records=try XCTUnwrap(game.playerRecords);try records.validate(match:game)
            errors += game.fieldPlays!.filter {$0.misplay != nil}.count
            for team in [records.home,records.away] {for row in team.pitching {
                let er=try XCTUnwrap(row.counts.earnedRuns);XCTAssertLessThanOrEqual(er,row.counts.runsAllowed)
                unearned += row.counts.runsAllowed-er
            }}
            game.playerRecords=nil;XCTAssertEqual(game,old)
        }}}
        XCTAssertGreaterThan(errors,0);XCTAssertGreaterThan(unearned,0)
    }
    func testEarnedSeasonMixedLegacyCoverageDoesNotTreatUnknownRunsAsZero() throws {
        var first=recordedGame(.pitcher,seed:41,home:true),second=first
        let id=first.playerRecords!.careerID,roster=first.npcFielders!
        let a=SeasonFixture(number:1,date:try GameDate("2026-04-01"),homeID:roster.home.teamID,awayID:roster.away.teamID)
        let b=SeasonFixture(number:6,date:try GameDate("2026-05-01"),homeID:roster.home.teamID,awayID:roster.away.teamID)
        first.playerRecords=MatchPlayerRecords.make(match:first,careerID:id,fixtureID:a.id)
        second.playerRecords=MatchPlayerRecords.make(match:second,careerID:id,fixtureID:b.id,trackEarnedRuns:true)
        try first.advance(.automatic);try second.advance(.automatic)
        let r1=try CareerMatchRecord(verificationPlayerID:id,teamID:roster.home.teamID,fixture:a,match:first,fatigue:24)
        let r2=try CareerMatchRecord(verificationPlayerID:id,teamID:roster.home.teamID,fixture:b,match:second,fatigue:24)
        let sum=try CareerMatchStore.seasonPlayerRecords(playerID:id,year:2026,competition:"highschool",records:[r1,r2])
        let own=try XCTUnwrap(sum.players.first {$0.id == id.uuidString})
        XCTAssertEqual(own.pitchingGames,2);XCTAssertEqual(own.earnedRunGames,1);XCTAssertEqual(own.unscoredPitchingGames,1)
        XCTAssertNil(own.pitching.earnedRuns);XCTAssertNil(own.pitching.era)
        let only=try CareerMatchStore.seasonPlayerRecords(playerID:id,year:2026,competition:"highschool",records:[r2])
        XCTAssertNotNil(only.players.first {$0.id == id.uuidString}?.pitching.era)
    }
    func testEarnedDiskResumeAtomicCompletionAndLegacyNilRemainUnchangedBothRoles() throws {
        for role in PlayerRole.allCases {
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
            let url=dir.appendingPathComponent("earned.store");var id:UUID!,bytes:Data!
            do {
                let store=try CareerStore.makeContainer(url:url),c=store.mainContext
                var d=PlayerDraft();d.schoolID="hs-ref-001";d.name="자책점검증";d.role=role
                let p=try CareerStore.create(d,schools:SchoolCatalog.load(),in:c),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
                id=p.id;try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let row=try CareerMatchStore.start(player:p,state:s,in:c)
                try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:role == .batter ? .watch:.pitch,pitchCode:p.pitches.first?.code,control:role == .batter ? ManualMatchInput():ManualMatchInput(release:0.68),in:c)
                XCTAssertNotNil(try row.snapshot().playerRecords?.earned);bytes=row.payload
            }
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
            let row=try CareerMatchStore.start(player:p,state:s,in:c);XCTAssertEqual(row.payload,bytes)
            let rev=row.revision,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:rev,input:.automatic,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(row.payload,bytes);XCTAssertEqual(p.fatigue,fatigue)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:rev,input:.automatic,in:c)
            let finished=row.payload,sum=try CareerMatchStore.seasonPlayerRecords(playerID:p.id,year:2026,competition:"highschool",in:c)
            XCTAssertTrue(sum.players.filter {$0.pitchingGames > 0}.allSatisfy {$0.pitching.earnedRuns != nil})
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            XCTAssertEqual(row.payload,finished)
            let reopened=try CareerStore.makeContainer(url:url)
            XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID:id,year:2026,competition:"highschool",in:reopened.mainContext),sum)
            var legacy=try row.snapshot();legacy.playerRecords?.earned=nil
            for i in legacy.playerRecords!.home.pitching.indices {legacy.playerRecords?.home.pitching[i].counts.earnedRuns=nil}
            for i in legacy.playerRecords!.away.pitching.indices {legacy.playerRecords?.away.pitching[i].counts.earnedRuns=nil}
            row.payload=try JSONEncoder().encode(legacy);try c.save();let raw=row.payload
            XCTAssertNil(try CareerMatchStore.start(player:p,state:s,in:c).snapshot().playerRecords?.earned);XCTAssertEqual(row.payload,raw)
        }
    }
    func testEarnedAutomaticCompactRecordPersistsKnownRatesAndOldOptionalDecode() throws {
        let id=UUID(),f=SeasonFixture(number:1,date:try GameDate("2026-04-01"),homeID:"hs-ref-001",awayID:"hs-ref-002")
        let match=try AutomaticLeagueStore.simulate(playerID:id,fixture:f,competition:"highschool")
        let row=try CareerLeagueGameRecord(playerID:id,fixture:f,competition:"highschool",match:match)
        let saved=try row.snapshot();XCTAssertNotNil(saved.playerRecords?.earned)
        for team in [saved.playerRecords!.home,saved.playerRecords!.away] {
            XCTAssertNotNil(team.battingTotal.ops)
            for p in team.pitching where p.counts.outs > 0 {XCTAssertNotNil(p.counts.era)}
        }
        let old=try JSONDecoder().decode(MatchPitchingCounts.self,from:Data("{\"pitches\":1,\"battersFaced\":0,\"outs\":0,\"hits\":0,\"homeRuns\":0,\"walks\":0,\"strikeouts\":0,\"runsAllowed\":0}".utf8))
        XCTAssertNil(old.earnedRuns)
    }
}


extension CareerCalendarTests {
    func testV30TrainingProjectReceiptFreezesActualContributionAndReopenNeverReaggregates() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try goalSpecialFixture(role),c=store.mainContext
            try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let owner=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),original=owner.payload
            let project=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).activeProject(on:p.gameDate))
            let row=try CareerTrainingStore.start(player:p,state:s,kind:project.training,in:c)
            try finishSpecialTraining(row,p,s,c)
            let training=try row.snapshot(),receipt=try XCTUnwrap(training.projectFeedback),payload=row.payload
            XCTAssertEqual(receipt.project,project);XCTAssertEqual(receipt.trainingContribution,1);XCTAssertEqual(receipt.qualityContribution,1)
            XCTAssertEqual(receipt.taskContribution,0);XCTAssertEqual(receipt.after?.sample,receipt.before?.sample)
            XCTAssertEqual(owner.payload,original)
            let fatigue=p.fatigue,revision=s.revision
            XCTAssertThrowsError(try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(),in:c))
            XCTAssertEqual(row.payload,payload);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
            p.gameDate=try GameDate(p.gameDate).adding(days:1).description;s.actionDate=nil;try c.save()
            let next=try CareerTrainingStore.start(player:p,state:s,kind:project.training,in:c);try finishSpecialTraining(next,p,s,c)
            XCTAssertEqual(try row.snapshot().projectFeedback,receipt);XCTAssertEqual(row.payload,payload)
            XCTAssertEqual(try next.snapshot().projectFeedback?.after?.trainingKeys.count,2)
        }
    }
    func testV30ProjectFeedbackFinalFailureRollsBackAndRetriesOnce() throws {
        let (store,p,s)=try goalSpecialFixture(.batter),c=store.mainContext
        try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let project=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).activeProject(on:p.gameDate))
        let row=try CareerTrainingStore.start(player:p,state:s,kind:project.training,in:c)
        for _ in 0..<4 {let t=try row.snapshot(),goal=t.targets[t.scores.count];try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(x:goal.x,y:goal.y),in:c)}
        let payload=row.payload,fatigue=p.fatigue,revision=s.revision,ability=p.defense,recordRevision=row.revision
        let t=try row.snapshot(),goal=t.targets[4],input=TrainingInput(x:goal.x,y:goal.y)
        XCTAssertThrowsError(try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:recordRevision,input:input,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(row.payload,payload);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(p.defense,ability);XCTAssertEqual(s.revision,revision);XCTAssertNil(try row.snapshot().projectFeedback)
        try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:recordRevision,input:input,in:c)
        XCTAssertEqual(try row.snapshot().projectFeedback?.trainingContribution,1);XCTAssertEqual(p.fatigue,fatigue+6)
    }
    func testV30ProjectReceiptSeparatesUnrelatedTrainingAndPositionTask() throws {
        let (store,p,s)=try goalSpecialFixture(.batter),c=store.mainContext
        try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let project=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).activeProject(on:p.gameDate))
        let unrelated=try CareerTrainingStore.start(player:p,state:s,kind:.mental,in:c)
        while !unrelated.completed {let t=try unrelated.snapshot(),q=RawTrainingRules.question(targets:t.targets,round:t.scores.count);try CareerTrainingStore.attempt(player:p,state:s,record:unrelated,revision:unrelated.revision,input:TrainingInput(choice:q.answer),in:c)}
        XCTAssertEqual(try unrelated.snapshot().projectFeedback?.trainingContribution,0)
        XCTAssertEqual(try unrelated.snapshot().projectFeedback?.qualityContribution,0)
        if let raw=project.assignment?.position,let position=FieldPosition(rawValue:raw) {
            p.gameDate=try GameDate(p.gameDate).adding(days:1).description;s.actionDate=nil;try c.save()
            let row=try CareerTrainingStore.start(player:p,state:s,position:position,in:c)
            while !row.completed {let t=try row.snapshot(),goal=t.targets[t.scores.count];try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(x:goal.x,y:goal.y,force:0,angle:0,base:position.targetBase),in:c)}
            let receipt=try XCTUnwrap(row.snapshot().projectFeedback)
            XCTAssertEqual(receipt.trainingContribution,0);XCTAssertEqual(receipt.qualityContribution,0);XCTAssertEqual(receipt.taskContribution,1)
        } else {XCTFail("fixture must retain the position assignment")}
    }
}

extension CareerCalendarTests {
    func testV31MatchProjectReceiptUsesOfficialCompletionAndStaysFrozenAfterReopen() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try goalSpecialFixture(role),c=store.mainContext
            p.gameDate="2033-03-28";s.actionDate=nil;try c.save()
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let report=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasReports?.last)
            let club=try XCTUnwrap(CareerTargetClub.catalog(report).first {$0.roleID == (role == .batter ? "field":"starter")})
            try OverseasContractStore.selectTarget(player:p,calendar:s,reportID:report.id,clubID:club.id,date:p.gameDate,revision:s.revision,in:c)
            try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let project=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).activeProject(on:p.gameDate))
            p.gameDate="2033-04-01";s.actionDate=p.gameDate;try c.save()
            let owner=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            let row=try CareerMatchStore.start(player:p,state:s,in:c),original=row.payload,revision=row.revision,fatigue=p.fatigue,calendarRevision=s.revision
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:revision,input:.automatic,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(row.payload,original);XCTAssertEqual(s.revision,calendarRevision);XCTAssertEqual(p.fatigue,fatigue)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:revision,input:.automatic,in:c)
            let match=try row.snapshot(),feedback=try XCTUnwrap(match.projectFeedback),payload=row.payload
            XCTAssertEqual(feedback.project,project)
            XCTAssertEqual(feedback.sampleContribution,role == .batter ? match.line.plateAppearances:match.line.pitchingOuts)
            XCTAssertEqual(feedback.after?.matchKeys,[row.key]);XCTAssertEqual(feedback.before?.trainingKeys,feedback.after?.trainingKeys)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,owner)
            let afterFatigue=p.fatigue,afterRevision=s.revision
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            XCTAssertEqual(try row.snapshot().projectFeedback,feedback);XCTAssertEqual(row.payload,payload);XCTAssertEqual(p.fatigue,afterFatigue);XCTAssertEqual(s.revision,afterRevision)
        }
    }
    func testV31HighSchoolProjectRecognizesNilCompetitionWithoutChangingFrozenReviews() throws {
        var match=CareerMatch(random:8,isHome:true,role:"batter",appearance:true,contact:60,power:60,discipline:60,mastery:[:])
        match.completed=true;match.line.plateAppearances=4
        let project=CareerDevelopmentProject(id:"qa-project",target:CareerDevelopmentTarget(reportID:"qa-report",clubID:"qa-club",date:"2026-04-01"),start:"2026-04-01",end:"2026-04-28",period:0,role:.batter,level:"highschool",training:.contact,baselineMatches:[],baselineTrainings:[],requiredSample:4)
        let before=CareerProjectProgress(matchKeys:[],trainingKeys:[],qualitySessions:0,sample:0,growth:0,requiredSample:4)
        let after=MatchProjectFeedback.projected(before,project:project,match:match,key:"game")
        XCTAssertEqual(after.sample,4);XCTAssertEqual(after.matchKeys,["game"])
        match.competition="college"
        XCTAssertEqual(MatchProjectFeedback.projected(before,project:project,match:match,key:"game"),before)
    }
}

extension CareerCalendarTests {
    func testV31PitchHistoryObservesAllPitchesWithoutChangingTheSimulation() throws {
        let (store,p,s)=try fixture(date:"2026-04-01",role:.batter),c=store.mainContext
        s.actionDate=p.gameDate;try c.save()
        let record=try CareerMatchStore.start(player:p,state:s,in:c)
        let initial=try record.snapshot();var control=initial;control.pitchLog=nil
        try control.advance(.automatic)
        try CareerMatchStore.advance(player:p,state:s,record:record,revision:record.revision,input:.automatic,in:c)
        var observed=try record.snapshot();let log=try XCTUnwrap(observed.pitchLog)
        XCTAssertFalse(log.pitches.isEmpty);try log.validate(match:observed)
        XCTAssertEqual(observed.random,control.random);XCTAssertEqual(observed.line,control.line);XCTAssertEqual(observed.fieldPlays,control.fieldPlays);XCTAssertEqual(observed.homeScore,control.homeScore);XCTAssertEqual(observed.awayScore,control.awayScore)
        XCTAssertTrue(log.pitches.contains {$0.x != nil});XCTAssertTrue(log.pitches.contains {$0.x == nil})
        XCTAssertTrue(log.pitches.filter {$0.source == "automatic-zone"}.allSatisfy {$0.x == nil && $0.y == nil})
        let fixture=try XCTUnwrap(s.fixtures(for:p,year:2026).first)
        let opponent=fixture.opponent(of:p.schoolID)
        let history=try CareerMatchStore.opponentPitchHistory(playerID:p.id,year:2026,competition:"highschool",teamID:opponent,through:GameDate(p.gameDate),in:c)
        XCTAssertEqual(history.reduce(0,{$0+$1.total}),log.pitches.filter {$0.home != observed.isHome}.count)
        for h in history {try h.validate();XCTAssertLessThanOrEqual(h.located,h.total)}
        observed.pitchLog?.pitches.removeLast();XCTAssertThrowsError(try observed.pitchLog?.validate(match:observed))
    }
    func testV31AutomaticPitchLogCountsBothTeamsAndLegacyHistoryStaysUnknown() throws {
        let fixture=try XCTUnwrap(SeasonSchedule.fixtures(year:2026,schoolIDs:["A","B","C","D","E","F"]).first)
        let match=try AutomaticLeagueStore.simulate(playerID:UUID(),fixture:fixture,competition:"highschool")
        let log=try XCTUnwrap(match.pitchLog);try log.validate(match:match)
        XCTAssertEqual(log.pitches.count,try XCTUnwrap(match.playerRecords).home.pitchingTotal.pitches+XCTUnwrap(match.playerRecords).away.pitchingTotal.pitches)
        XCTAssertTrue(log.pitches.allSatisfy {$0.x == nil && $0.source == "automatic-zone"})
        var old=match;old.pitchLog=nil
        let encoded=try JSONEncoder().encode(old);let restored=try JSONDecoder().decode(CareerMatch.self,from:encoded)
        XCTAssertNil(restored.pitchLog);XCTAssertEqual(restored.random,match.random)
    }
}

extension CareerCalendarTests {
    func testV31LongCareerGrowthScenariosUseActualRulesWithoutSaturatingAllAbilities() throws {
        var evidence:[String:[CareerBalanceYear]]=[:]
        for archetype in PlayerArchetype.allCases {
            let low=try CareerBalanceSimulation.run(archetype:archetype,score:50,fatigue:60)
            let base=try CareerBalanceSimulation.run(archetype:archetype)
            let high=try CareerBalanceSimulation.run(archetype:archetype,score:100,fatigue:0)
            XCTAssertEqual(base.map(\.age),Array(16...40))
            for index in base.indices {
                for key in base[index].values.keys {XCTAssertLessThanOrEqual(low[index].values[key]!,base[index].values[key]!);XCTAssertLessThanOrEqual(base[index].values[key]!,high[index].values[key]!)}
                XCTAssertTrue(base[index].values.values.allSatisfy {$0.isFinite && (0...100).contains($0)})
            }
            XCTAssertFalse(try XCTUnwrap(base.last).values.values.allSatisfy {$0 == 100})
            evidence[archetype.rawValue+"-conservative"]=low;evidence[archetype.rawValue+"-baseline"]=base;evidence[archetype.rawValue+"-optimistic"]=high
        }
        let data=try JSONEncoder().encode(evidence),attachment=XCTAttachment(data:data,uniformTypeIdentifier:"public.json")
        attachment.name="v31-long-career-growth-scenarios.json";attachment.lifetime = .keepAlways;add(attachment)
    }
}

extension CareerCalendarTests {
    func testV31AgingUsesBirthdayOnceAndRollsBackWithDayFailure() throws {
        let (db,p,s)=try fixture(date:"2041-03-31"),c=db.mainContext
        var legacy=try p.lifecycle;legacy.development=nil;p.lifecycleData=try JSONEncoder().encode(legacy);try c.save()
        p.gameDate="2029-04-01";try CareerPathStore.synchronize(player:p,calendar:s,in:c);p.gameDate="2041-03-31";try CareerPathStore.synchronize(player:p,calendar:s,in:c);try c.save()
        let before=try CareerLifecycleStore.values(player:p,in:c),revision=s.revision,fatigue=p.fatigue
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,confirmAnniversary:true,in:c,save:{_ in throw CalendarError.staleState}))
        XCTAssertEqual(p.gameDate,"2041-03-31");XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(try CareerLifecycleStore.values(player:p,in:c),before);XCTAssertTrue(try p.lifecycle.aging.isEmpty)
        try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,confirmAnniversary:true,in:c)
        let event=try XCTUnwrap(p.lifecycle.aging.first)
        XCTAssertEqual(event.age,31);XCTAssertEqual(event.after["speed"],before["speed"]!-0.25);XCTAssertEqual(event.after["control"],before["control"]!-0.10);XCTAssertEqual(event.after["mental"],before["mental"])
        try CareerLifecycleStore.advance(player:p,state:s,previous:GameDate("2041-03-31"),in:c);try c.save()
        XCTAssertEqual(try p.lifecycle.aging.count,1)
        XCTAssertEqual(CareerAgingRules.value(0,kind:.speed,age:40),0)
        XCTAssertEqual(CareerAgingRules.value(55,kind:.arm,age:34),54.5)
        XCTAssertEqual(CareerAgingRules.value(55,kind:.control,age:37),54.6)
    }
    func testV31TraitRetentionCountsCalendarDaysAndRecoveryResetsRisk() async throws {
        let (db,p,s)=try fixture(date:"2026-10-01",role:.batter),c=db.mainContext
        let profile=try XCTUnwrap(PlayerTraitStore.profile(playerID:p.id,in:c))
        profile.payload=try JSONEncoder().encode(TraitLoadout(owned:[.cheetah],active:[.cheetah],progress:[PlayerTrait.cheetah.rawValue:100]));p.speed=57;try c.save()
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
        XCTAssertEqual(try p.lifecycle.traitRisk[PlayerTrait.cheetah.rawValue],"2026-10-02")
        let summary=try await CalendarProgression.advanceOffDays(player:p,state:s,in:c)
        XCTAssertEqual(summary.stop,.traitChange);XCTAssertEqual(p.gameDate,"2026-10-14")
        p.speed=58;try c.save();try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
        XCTAssertTrue(try p.lifecycle.traitRisk.isEmpty)
        p.speed=57;try c.save()
        for _ in 0..<28 {try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)}
        let loadout=try profile.snapshot()
        XCTAssertTrue(loadout.owned.isEmpty);XCTAssertTrue(loadout.active.isEmpty);XCTAssertEqual(loadout.progress[PlayerTrait.cheetah.rawValue],0);XCTAssertEqual(try p.lifecycle.losses.count,1)
    }
    func testV31RetirementPreservesCareerAndAllowsOneNewActiveSameRoleOnDisk() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:folder)}
        let url=folder.appendingPathComponent("archive.store"),schools=try SchoolCatalog.load()
        let ids=try autoreleasepool {() throws -> [UUID] in
            let db=try CareerStore.makeContainer(url:url),c=db.mainContext
            var draft=PlayerDraft();draft.name="기록선수";draft.schoolID=schools[0].id;draft.role = .pitcher
            let p=try CareerStore.create(draft,schools:schools,in:c),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertThrowsError(try CareerLifecycleStore.retire(player:p,state:s,date:p.gameDate,revision:s.revision,in:c))
            p.gameDate="2030-10-01";try c.save()
            let before=try CareerLifecycleStore.values(player:p,in:c),date=p.gameDate,fatigue=p.fatigue,revision=s.revision
            XCTAssertThrowsError(try CareerLifecycleStore.retire(player:p,state:s,date:date,revision:revision,in:c,save:{_ in throw CalendarError.staleState}))
            XCTAssertFalse(p.isRetired);XCTAssertEqual(try c.fetchCount(FetchDescriptor<ActiveCareerSlot>()),1)
            try CareerLifecycleStore.retire(player:p,state:s,date:date,revision:revision,in:c)
            let journal=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),payload=try XCTUnwrap(p.lifecycleData)
            XCTAssertEqual(journal.retiredOn,date);XCTAssertNil(try journal.current(on:GameDate(date)))
            XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(try CareerLifecycleStore.values(player:p,in:c),before)
            try CareerLifecycleStore.retire(player:p,state:s,date:date,revision:revision,in:c);XCTAssertEqual(p.lifecycleData,payload)
            XCTAssertThrowsError(try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c))
            let new=try CareerStore.create(draft,schools:schools,in:c);XCTAssertNotEqual(new.id,p.id)
            XCTAssertThrowsError(try CareerStore.create(draft,schools:schools,in:c))
            XCTAssertEqual(try c.fetchCount(FetchDescriptor<CareerPlayer>()),2);XCTAssertEqual(try c.fetchCount(FetchDescriptor<ActiveCareerSlot>()),1)
            return [p.id,new.id]
        }
        let reopened=try CareerStore.makeContainer(url:url),c=reopened.mainContext,players=try c.fetch(FetchDescriptor<CareerPlayer>())
        XCTAssertEqual(Set(players.map(\.id)),Set(ids));XCTAssertTrue(try XCTUnwrap(players.first {$0.id == ids[0]}).isRetired);XCTAssertFalse(try XCTUnwrap(players.first {$0.id == ids[1]}).isRetired)
    }
    func testV31AgeLimitAndPendingTrainingPreventUnexpectedCareerChanges() throws {
        let (db,p,s)=try fixture(date:"2051-03-31"),c=db.mainContext
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,confirmAnniversary:true,in:c)
        XCTAssertTrue(p.isRetired);XCTAssertEqual(try p.lifecycle.retirement?.reason,"age-limit");XCTAssertEqual(p.gameDate,"2051-04-01")
        let (db2,p2,s2)=try fixture(date:"2030-10-01"),c2=db2.mainContext
        let row=try CareerTrainingStore.start(player:p2,state:s2,pitchCode:"four-seam",in:c2)
        let bytes=row.payload
        XCTAssertThrowsError(try CareerLifecycleStore.retire(player:p2,state:s2,date:p2.gameDate,revision:s2.revision,in:c2))
        XCTAssertEqual(row.payload,bytes);XCTAssertFalse(p2.isRetired)
        XCTAssertThrowsError(try CareerLifecycleStore.requireContractEnd("2051-04-01",player:p2,calendar:s2))
        XCTAssertNoThrow(try CareerLifecycleStore.requireContractEnd("2051-03-31",player:p2,calendar:s2))
    }
}

extension CareerCalendarTests {
    func testV31RetirementKeepsAcceptedOverseasAndDomesticProofsAndOfferHorizonIsFrozen() throws {
        for role in PlayerRole.allCases {
            let (db,p,s,offer)=try overseasOfferFixture(role),c=db.mainContext
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            let before=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            try CareerLifecycleStore.retire(player:p,state:s,date:p.gameDate,revision:s.revision,in:c)
            let after=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            XCTAssertEqual(after.decisions,before.decisions);XCTAssertEqual(after.memberships,before.memberships);XCTAssertEqual(after.overseasCareer,before.overseasCareer)
            XCTAssertNil(try after.current(on:GameDate(p.gameDate)));XCTAssertEqual(after.retiredOn,p.gameDate)
            let evaluation=try XCTUnwrap(before.overseasCareer?.evaluations.last)
            let limited=try evaluation.limited(to:offer.effective)
            XCTAssertTrue(limited.offers.isEmpty);XCTAssertTrue(limited.reasons.contains {$0.contains("41세")})
            XCTAssertEqual(try evaluation.limited(to:nil),evaluation)
        }
    }
}

extension CareerCalendarTests {
    func testV32WeeklySelectionThresholdTieAndFourteenDayHold() throws {
        let monday=try GameDate("2030-04-01")
        XCTAssertEqual(monday.monday.description,"2030-04-01")
        XCTAssertEqual(monday.adding(days:6).monday,monday)
        func candidate(_ id:String,_ h:Double) -> ClubSelectionCandidate {
            ClubSelectionCandidate(id:id,h:h,p:0,readiness:100,evidence:nil,note:"게임 기준")
        }
        func review(_ date:GameDate,_ own:Double,_ rival:Double,_ previous:ClubSelectionReview?=nil) throws -> ClubSelectionReview {
            try ClubSelectionReview.make(context:"m/team/domestic-development/2030/SS",membershipID:"m",teamID:"team",level:"domestic-development",position:"SS",roleID:"field",date:date,own:candidate("me",own),rival:candidate("npc",rival),previous:previous)
        }
        let tie=try review(monday,60,60);XCTAssertTrue(tie.isStarter)
        let close=try review(monday,60,68);XCTAssertTrue(close.isStarter)
        let changed=try review(monday,60,70);XCTAssertFalse(changed.isStarter)
        XCTAssertEqual(changed.holdUntil,"2030-04-15")
        let held=try review(monday.adding(days:7),100,20,changed);XCTAssertFalse(held.isStarter)
        let recovered=try review(monday.adding(days:14),100,20,held);XCTAssertTrue(recovered.isStarter)
        XCTAssertEqual(recovered.holdUntil,"2030-04-29")
        XCTAssertEqual(candidate("me",60).score,63.5,accuracy:0.0001)
    }
    private func v32Fixture(_ role:PlayerRole,url:URL?=nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let (store,p,s,packet)=try acceptance(role,legacyURL:url,legacyVersion:15),c=store.mainContext
        let offer=try XCTUnwrap(packet.offers.first {$0.route == .rookie})
        try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        p.gameDate="2030-04-01";s.actionDate=nil
        p.contact=20;p.power=20;p.discipline=20;p.speed=20;p.defense=20;p.arm=20
        let profile=try XCTUnwrap(PlayerAbilityStore.profile(playerID:p.id,in:c));profile.mental=20
        if role == .pitcher {profile.velocity=20;profile.control=20;profile.stuff=20;profile.stamina=20;for pitch in p.pitches {pitch.mastery=20}}
        try c.save()
        return (store,p,s)
    }
    func testV32ProjectionIsReadOnlyStableNPCAndBenchMatchIsFrozenOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try v32Fixture(role),c=store.mainContext
            let owner=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),before=owner.payload
            let review=try XCTUnwrap(ClubSelectionStore.projection(player:p,calendar:s,in:c))
            XCTAssertFalse(review.isStarter);XCTAssertEqual(review.own.p,0);XCTAssertNil(review.own.evidence)
            XCTAssertEqual(review,try ClubSelectionStore.projection(player:p,calendar:s,in:c));XCTAssertEqual(owner.payload,before);XCTAssertFalse(c.hasChanges)
            let plan=try s.competition(for:p,year:2030),other=try XCTUnwrap(plan.teamIDs.first {$0 != plan.teamID})
            let roster=MatchNPCFielders.make(year:2030,competition:review.level,homeID:plan.teamID,awayID:other)
            let attack=MatchNPCAttack.make(roster:roster).home
            XCTAssertEqual(review.rival.id,role == .pitcher ? attack.starter.id:roster.home.players.first {$0.position == p.positionRaw}?.id)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let fatigue=p.fatigue,abilities=HomeAbilitySummary(player:p,abilities:try PlayerAbilityStore.profile(playerID:p.id,in:c))
            let fixture=try CareerMatchStore.today(player:p,state:s)
            XCTAssertThrowsError(try CareerMatchStore.start(player:p,state:s,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(owner.payload,before);XCTAssertNil(try CareerMatchStore.record(player:p,fixture:fixture,in:c))
            let row=try CareerMatchStore.start(player:p,state:s,in:c),frozen=try row.snapshot().clubSelection
            XCTAssertFalse(row.appearance);XCTAssertNotNil(frozen)
            let selectionBytes=owner.payload
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).key,row.key);XCTAssertEqual(owner.payload,selectionBytes)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let match=try row.snapshot();XCTAssertEqual(match.clubSelection,frozen);XCTAssertEqual(match.line,MatchLine())
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertNil(match.abilityExperience)
            XCTAssertEqual(try HomeAbilitySummary(player:p,abilities:PlayerAbilityStore.profile(playerID:p.id,in:c)).originals.map(\.current),abilities.originals.map(\.current))
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            let opportunities=try ClubSelectionStore.opportunities(player:p,through:p.gameDate,in:c)
            XCTAssertEqual(opportunities.bench,1);XCTAssertEqual(opportunities.starts,0)
            let reports=try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload)
            XCTAssertFalse(try row.snapshot().playerRecords!.home.batting.contains {$0.id == p.id.uuidString})
            XCTAssertFalse(try row.snapshot().playerRecords!.away.batting.contains {$0.id == p.id.uuidString})
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            XCTAssertEqual(p.gameDate,"2030-04-02");XCTAssertEqual(try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),reports)
        }
    }
    func testV32WeeklyCaptureRollbackAndDayAdvanceAreAtomic() throws {
        let (store,p,s)=try v32Fixture(.batter),c=store.mainContext
        p.gameDate="2030-04-14";try c.save()
        let owner=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c))
        _=try ClubSelectionStore.capture(player:p,calendar:s,in:c);try c.save()
        let initial=owner.payload
        XCTAssertEqual(try ClubSelectionStore.capture(player:p,calendar:s,in:c)?.week,"2030-04-08");XCTAssertEqual(owner.payload,initial)
        let date=p.gameDate,fatigue=p.fatigue,revision=s.revision
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,in:c,save:{_ in throw MatchError.invalidRecord}))
        XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision);XCTAssertEqual(owner.payload,initial)
        try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,in:c)
        let journal=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        XCTAssertEqual(journal.clubSelections?.count,2);XCTAssertEqual(journal.clubSelections?.last?.week,"2030-04-15")
        XCTAssertEqual(journal.clubSelections?.last?.own.readiness,Double(100-p.fatigue))
    }
    func testV32HighschoolAndOldMatchesKeepTheirExistingAppearance() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try fixture(date:"2026-04-01",role:role),c=store.mainContext
            XCTAssertNil(try ClubSelectionStore.projection(player:p,calendar:s,in:c))
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let row=try CareerMatchStore.start(player:p,state:s,in:c),bytes=row.payload
            XCTAssertTrue(row.appearance);XCTAssertNil(try row.snapshot().clubSelection)
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,bytes)
        }
    }
}

extension CareerCalendarTests {
    func testV32PerformanceUsesFrozenSameLevelVerifiedSampleAndNeverRewritesReport() throws {
        let (store,p,s)=try v32Fixture(.batter),c=store.mainContext
        p.contact=99;p.power=99;p.discipline=99;p.speed=99;p.defense=99;p.arm=99
        try PlayerAbilityStore.profile(playerID:p.id,in:c)!.grow(.mental,to:99);try c.save()
        for fixture in try s.fixtures(for:p,year:2030).prefix(12) {
            p.gameDate=fixture.date.description;p.fatigue=0;s.actionDate=p.gameDate;try c.save()
            let row=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertTrue(row.appearance)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
        }
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        let report=try XCTUnwrap(owner.overseasReports?.last)
        let bytes=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
        let result=try ClubSelectionStore.frozenPerformance(player:p,calendar:s,level:"domestic-development",owner:owner,in:c)
        let expected=ScoutingContractFit.selected(report.comparisons.filter {$0.id.hasPrefix("domestic-development/") && $0.totals.line.plateAppearances >= 40},role:.batter)
        XCTAssertNotNil(expected);XCTAssertNotNil(result.source);XCTAssertEqual(result.p,expected?.correction)
        let different=try ClubSelectionStore.frozenPerformance(player:p,calendar:s,level:"npb-first-team",owner:owner,in:c)
        XCTAssertEqual(different.p,0);XCTAssertNil(different.source);XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,bytes)
        p.gameDate=try GameDate(p.gameDate).adding(days:366).description;try c.save()
        let stale=try ClubSelectionStore.frozenPerformance(player:p,calendar:s,level:"domestic-development",owner:owner,in:c)
        XCTAssertEqual(stale.p,0);XCTAssertNil(stale.source)
    }
    func testV32SelectionOptionalJSONKeepsLegacyMatchAndJournalFields() throws {
        let (store,p,s)=try v32Fixture(.pitcher),c=store.mainContext
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),old=try JSONDecoder().decode(CareerContractJournal.self,from:row.payload)
        XCTAssertNil(old.clubSelections)
        _=try ClubSelectionStore.capture(player:p,calendar:s,in:c);try c.save()
        let reopened=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        XCTAssertEqual(reopened.memberships,old.memberships);XCTAssertEqual(reopened.decisions,old.decisions)
        XCTAssertEqual(reopened.clubSelections?.count,1)
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let game=try CareerMatchStore.start(player:p,state:s,in:c),frozen=game.payload
        let decoded=try JSONDecoder().decode(CareerMatch.self,from:frozen)
        XCTAssertEqual(decoded,try game.snapshot())
        let summary=try ClubSelectionStore.opportunities(player:p,through:p.gameDate,in:c)
        XCTAssertTrue(summary.keys.isEmpty,"진행 중 팀 경기는 관찰 표본에 넣지 않음")
    }
}

extension CareerCalendarTests {
    func testV32DiskResumeKeepsSelectionAndCompletesBenchOnlyOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
            let url=dir.appendingPathComponent("selection.store")
            var id:UUID!,pending:Data!,ownerBytes:Data!,pitches:[String:Double]=[:]
            do {
                let (store,p,s)=try v32Fixture(role,url:url),c=store.mainContext;id=p.id
                pitches=Dictionary(uniqueKeysWithValues:p.pitches.map {($0.code,$0.mastery)})
                try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let row=try CareerMatchStore.start(player:p,state:s,in:c);pending=row.payload
                ownerBytes=try ContractRegistrationStore.row(player:p,in:c)?.payload
            }
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
            XCTAssertEqual(Dictionary(uniqueKeysWithValues:p.pitches.map {($0.code,$0.mastery)}),pitches)
            let row=try CareerMatchStore.start(player:p,state:s,in:c);XCTAssertEqual(row.payload,pending)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,ownerBytes)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let final=row.payload,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            let disk=try CareerStore.makeContainer(url:url),d=disk.mainContext
            let restored=try XCTUnwrap(d.fetch(FetchDescriptor<CareerMatchRecord>()).first {$0.playerID == id && $0.gameDate == "2030-04-01"})
            XCTAssertEqual(restored.payload,final);XCTAssertTrue(restored.completed)
            XCTAssertEqual(try d.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}?.fatigue,fatigue)
        }
    }
}


extension CareerCalendarTests {
    func testV33CompleteNPCProfilesKeepOldAbilitiesAndHaveStableValidatedExtras() throws {
        for level in ["highschool","college","domestic-development","mlb-development","domestic-first-team","npb-first-team","mlb-first-team"] {
            let roster=MatchNPCFielders.make(year:2030,competition:level,homeID:"A",awayID:"B"),legacy=MatchNPCAttack.make(roster:roster),full=MatchNPCAttack.makeComplete(roster:roster)
            XCTAssertEqual(full,MatchNPCAttack.makeComplete(roster:roster));try full.validate(roster:roster)
            XCTAssertEqual(full.home,MatchNPCAttack.makeComplete(roster:MatchNPCFielders.make(year:2030,competition:level,homeID:"B",awayID:"A")).away)
            XCTAssertEqual(full.version,2);XCTAssertEqual(legacy.version,1)
            for home in [true,false] {
                let old=legacy.team(home:home),team=full.team(home:home)
                XCTAssertEqual(team.starter.id,old.starter.id);XCTAssertEqual(team.starter.velocity,old.starter.velocity);XCTAssertEqual(team.starter.control,old.starter.control);XCTAssertEqual(team.starter.pitches,old.starter.pitches)
                let profile=try XCTUnwrap(team.starter.profile)
                XCTAssertEqual(Set(profile.mastery.keys),Set(team.starter.pitches));XCTAssertGreaterThan(Set(profile.mastery.values).count,1)
                for (before,after) in zip(old.batters,team.batters) {
                    XCTAssertEqual(before.id,after.id);XCTAssertEqual(before.contact,after.contact);XCTAssertEqual(before.power,after.power);XCTAssertEqual(before.discipline,after.discipline)
                    XCTAssertNotNil(after.profile);XCTAssertNil(before.profile)
                }
            }
            var bad=full;bad.home.starter.profile=nil;XCTAssertThrowsError(try bad.validate(roster:roster))
            bad=full;bad.version=1;XCTAssertThrowsError(try bad.validate(roster:roster))
            bad=full;let profile=try XCTUnwrap(bad.away.relief.profile)
            bad.away.relief.profile=MatchNPCPitchingProfile(mental:profile.mental,stuff:profile.stuff,stamina:profile.stamina,mastery:[:]);XCTAssertThrowsError(try bad.validate(roster:roster))
        }
    }
    func testV33NewAbilitiesUseExistingPitchAndFieldRulesWithoutExtraRandomDraws() throws {
        var game=ScoutingReferenceSimulation.fixture(role:.batter,position:"CF",values:PlayerArchetype.initial(for:.batter).values,seed:91,home:false,tracked:true,battedBallVersion:1,npcFieldersVersion:1,npcAttackVersion:2)
        let original=try XCTUnwrap(game.npcAttack?.home.starter),random=game.random
        var low=original,high=original
        low.profile=MatchNPCPitchingProfile(mental:20,stuff:20,stamina:20,mastery:Dictionary(uniqueKeysWithValues:original.pitches.map {($0,20.0)}))
        high.profile=MatchNPCPitchingProfile(mental:90,stuff:90,stamina:90,mastery:Dictionary(uniqueKeysWithValues:original.pitches.map {($0,90.0)}))
        XCTAssertGreaterThan(low.hitAdjustment(code:"four-seam",pressure:true),high.hitAdjustment(code:"four-seam",pressure:true))
        XCTAssertGreaterThan(low.homeRunAdjustment(code:"four-seam",pressure:true),high.homeRunAdjustment(code:"four-seam",pressure:true))
        XCTAssertLessThan(low.zoneChance(pressure:true),high.zoneChance(pressure:true))
        XCTAssertEqual(low.speed("four-seam"),high.speed("four-seam"),"이번 범위에서 구속/비행 규칙은 재산정하지 않음")
        _=game.delivery();XCTAssertEqual(game.random,random)
        var strong=game
        game.npcAttack?.home.starter=low;strong.npcAttack?.home.starter=high
        game.pitching?.homePitches=90;strong.pitching?.homePitches=90
        game.finishPitcherPlate(home:true,previousHalf:0);strong.finishPitcherPlate(home:true,previousHalf:0)
        XCTAssertNotNil(game.pitching?.homeChange);XCTAssertNil(strong.pitching?.homeChange)
        let raw=try XCTUnwrap(strong.npcDefenders)
        let skills=DetailedFieldRules.skills(stats:nil,defending:false,npc:raw)
        for i in raw.indices {XCTAssertEqual(skills[i].positionDelay,0.25*(1-raw[i].positionMastery!/100),accuracy:0.00001)}
        XCTAssertEqual(game.random,random);XCTAssertEqual(strong.random,random)
    }
    func testV33SelectionUsesSavedNPCAbilityBasisAndKeepsPreviousWeeklyReview() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try v32Fixture(role),c=store.mainContext
            let review=try XCTUnwrap(ClubSelectionStore.projection(player:p,calendar:s,in:c)),basis=try XCTUnwrap(review.rivalAbilities)
            try review.validateRivalBasis();XCTAssertNotNil(review.rivalPositionMastery)
            let plan=try s.competition(for:p,year:2030),other=try XCTUnwrap(plan.teamIDs.first {$0 != plan.teamID})
            let roster=MatchNPCFielders.make(year:2030,competition:review.level,homeID:plan.teamID,awayID:other),team=MatchNPCAttack.makeComplete(roster:roster).home
            if role == .pitcher {XCTAssertEqual(basis.stuff,team.starter.profile?.stuff);XCTAssertEqual(basis.pitches,team.starter.profile?.mastery)}
            else {XCTAssertEqual(basis.mental,team.batters.first {$0.id == review.rival.id}?.profile?.mental)}
            var legacy=review;legacy.rivalAbilities=nil;legacy.rivalPositionMastery=nil
            var owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c);owner.clubSelections=[legacy]
            let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c));row.payload=try JSONEncoder().encode(owner);try c.save();let bytes=row.payload
            XCTAssertEqual(try ClubSelectionStore.projection(player:p,calendar:s,in:c),legacy);XCTAssertEqual(row.payload,bytes)
            p.gameDate="2030-04-08";try c.save()
            let next=try XCTUnwrap(ClubSelectionStore.projection(player:p,calendar:s,in:c))
            XCTAssertNotNil(next.rivalAbilities);XCTAssertEqual(next.incumbent,legacy.selected);XCTAssertEqual(row.payload,bytes)
        }
    }
    func testV33CompleteProfileDiskResumeAndCompletionOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
            let url=dir.appendingPathComponent("npc-full.store");var id:UUID!,bytes:Data!,reports:[Data]=[]
            do {
                let (store,p,s)=try v32Fixture(role,url:url),c=store.mainContext;id=p.id
                p.contact=99;p.power=99;p.discipline=99;p.speed=99;p.defense=99;p.arm=99
                let abilities=try PlayerAbilityStore.profile(playerID:p.id,in:c)!
                abilities.mental=99
                if role == .pitcher {abilities.velocity=99;abilities.control=99;abilities.stuff=99;abilities.stamina=99;for pitch in p.pitches {pitch.mastery=99}}
                try c.save();try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let row=try CareerMatchStore.startPrepared(player:p,state:s,choice:role == .batter ? .contact:.control,date:p.gameDate,revision:s.revision,in:c)
                XCTAssertTrue(row.appearance);XCTAssertEqual(try row.snapshot().npcAttack?.version,2)
                try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:role == .batter ? .watch:.pitch,pitchCode:p.pitches.first?.code,control:role == .batter ? ManualMatchInput():ManualMatchInput(release:0.68),in:c)
                bytes=row.payload;reports=try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload)
            }
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
            let row=try CareerMatchStore.start(player:p,state:s,in:c);XCTAssertEqual(row.payload,bytes)
            let attack=try row.snapshot().npcAttack
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(row.payload,bytes)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            XCTAssertEqual(try row.snapshot().npcAttack,attack)
            let final=row.payload,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            XCTAssertEqual(row.payload,final);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),reports)
        }
    }
    func testV33ReferencesSeparateCompleteProfilesAndKeepStandardInputRoutesEquivalent() throws {
        for role in PlayerRole.allCases {for level in ["highschool","domestic-development"] {
            let ids=level == "highschool" ? ["hs-ref-001","hs-ref-002"]:Array(CareerTeamDirectory.teams(level:level).prefix(2))
            let roster=MatchNPCFielders.make(year:2026,competition:level,homeID:ids[0],awayID:ids[1])
            let game=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? "CF":"P",values:PlayerArchetype.initial(for:role).values,seed:77,home:true,tracked:true,battedBallVersion:1,npcFieldersVersion:1,assessmentRoster:roster,npcAttackVersion:2,competition:level == "highschool" ? nil:level)
            let environment=try XCTUnwrap(game.scoutingEnvironment);XCTAssertTrue(environment.contains("-attack2-"))
            var references:[ScoutingReference]=[]
            for mode in ScoutingInputMode.allCases {
                let key=environment.replacingOccurrences(of:ScoutingInputMode.automatic.suffix,with:mode.suffix)
                let reference=try XCTUnwrap(level == "highschool" ? ScoutingReferenceSimulation.make(environment:key,role:role,position:game.fieldStats!.position):ScoutingReferenceSimulation.adult(environment:key,role:role,position:game.fieldStats!.position))
                try reference.validate();XCTAssertEqual(reference.environment,key);references.append(reference)
            }
            XCTAssertEqual(references[0].totals,references[1].totals);XCTAssertEqual(references[0].totals,references[2].totals)
        }}
    }
}


extension CareerCalendarTests {
    func testV33LegacyGamesMatchV32GoldenEventAndRNGHashes() throws {
        let expected:[String:String] = [
            "batter|highschool|automatic|0":"699ea6894c91dac895b7b25c93deabaf657fe7efd616c655361764a079594f03",
            "batter|highschool|automatic|1":"4aeaebf182cd69466baaefc0ff53e14268217ae9dac23f4ef249aacdf8cea162",
            "batter|highschool|mixed|0":"9b8b3d1bf6e8a05d42bfe8817bcbe8f8214977a57fcfb2f58373a93853d33781",
            "batter|highschool|mixed|1":"ce10c0b3a26412fb059a19ee1cb837f0c2e40f9ed320adb11428595535f00cab",
            "batter|domestic-development|automatic|0":"8ae971ad86391720f07e84e7a6990e3cf383c05e16fc7a5d0066371f8b94953f",
            "batter|domestic-development|automatic|1":"80b49b99a13cb6bc8211cdcc39f4110ea5788632a1ad7f26d9616d2757017922",
            "batter|domestic-development|mixed|0":"e2880c3ced6a49b69c67733b28aa8ca432c62179ae3f98de7084e63ad3d759b2",
            "batter|domestic-development|mixed|1":"afd3a92696d8579d3c3dde087e83bcfdea8813e630aabfcd3400dc51d764e060",
            "pitcher|highschool|automatic|0":"fc93fb451d555512d384b84f9c8aed55d4285c73e33f312932b438cbb385c009",
            "pitcher|highschool|automatic|1":"e4c94f408777b4fda28e6edc95b3296d3f57d3edad258106760411a2be505dd3",
            "pitcher|highschool|mixed|0":"d824012c46f5014d38d3aebb7ad24955069f93ea202184d7289fedf92caab80e",
            "pitcher|highschool|mixed|1":"dd672f4e9e4ed85d6972e86d46bc967f2cd3d6e2f64a46b8bdfbe3d0aaed5ed5",
            "pitcher|domestic-development|automatic|0":"ff7bc4140b7d35fe2b8be3beb60afec2b779e2af2792c88f1dd80ace4a1cca1a",
            "pitcher|domestic-development|automatic|1":"37c7a1cb3d39942a4d229bd008109be91a4999bd3cd983d1cdd93d561cf81e0b",
            "pitcher|domestic-development|mixed|0":"2c0a7761f450e6596f99340b6a7f6274b206c4102efa26884d6750844e13d500",
            "pitcher|domestic-development|mixed|1":"c45ab0714bf9d672405d153ea6421fc65b07750bb473b64ed87a9557ab061026"
        ]
        for role in PlayerRole.allCases {for level in ["highschool","domestic-development"] {for mode in [ScoutingInputMode.automatic,.mixed] {for version in [0,1] {
            let ids=level == "highschool" ? ["hs-ref-001","hs-ref-002"]:Array(CareerTeamDirectory.teams(level:level).prefix(2))
            let roster=MatchNPCFielders.make(year:2026,competition:level,homeID:ids[0],awayID:ids[1])
            var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? "CF":"P",values:PlayerArchetype.initial(for:role).values,seed:771234,home:true,tracked:true,battedBallVersion:1,npcFieldersVersion:1,assessmentRoster:roster,npcAttackVersion:version == 1 ? 1:nil,competition:level == "highschool" ? nil:level)
            try ScoutingReferenceSimulation.run(&match,mode:mode)
            let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
            let hash=SHA256.hash(data:try encoder.encode(match)).map {String(format:"%02x",$0)}.joined()
            let key="\(role.rawValue)|\(level)|\(mode.rawValue)|\(version)"
            XCTAssertEqual(hash,expected[key],key)
        }}}}
    }
}


extension CareerCalendarTests {
    func testV34ObservedContributionThresholdShrinkageAndEvidenceValidation() throws {
        let good=MatchBattingCounts(plateAppearances:40,atBats:32,singles:12,doubles:4,homeRuns:2,walks:8,strikeouts:3)
        let peers=MatchBattingCounts(plateAppearances:80,atBats:72,singles:8,doubles:2,walks:8,strikeouts:24)
        let data=NPCSelectionPerformance(environment:"npc-selection-v1/domestic-development/engine/SS",fixtures:["a","b"],games:2,batting:good,pitching:MatchPitchingCounts(),peerBatting:peers,peerPitching:MatchPitchingCounts(),peerPlayers:2)
        try data.validate();XCTAssertTrue(data.enough)
        let own=(8*0.7+12*0.9+4*1.3+2*2-3*0.25)/40.0
        let other=(8*0.7+8*0.9+2*1.3-24*0.25)/80.0
        XCTAssertEqual(data.correction,ScoutingContractFit.correction(value:own,reference:other,n:40));XCTAssertGreaterThan(data.correction,0)
        let short=NPCSelectionPerformance(environment:data.environment,fixtures:data.fixtures,games:2,batting:MatchBattingCounts(plateAppearances:39,atBats:39,singles:39),pitching:data.pitching,peerBatting:peers,peerPitching:data.peerPitching,peerPlayers:2)
        XCTAssertFalse(short.enough);XCTAssertEqual(short.correction,0)
        let pitcher=NPCSelectionPerformance(environment:"npc-selection-v1/domestic-development/engine/P",fixtures:["a","b"],games:2,batting:MatchBattingCounts(),pitching:MatchPitchingCounts(pitches:180,battersFaced:60,outs:45,hits:10,homeRuns:1,walks:2,strikeouts:24),peerBatting:MatchBattingCounts(),peerPitching:MatchPitchingCounts(pitches:400,battersFaced:120,outs:90,hits:24,homeRuns:6,walks:20,strikeouts:12),peerPlayers:2)
        try pitcher.validate();XCTAssertTrue(pitcher.enough);XCTAssertGreaterThan(pitcher.correction,0)
    }
    func testV34WorkloadCountsRecoveryAndNoChangesToEventsOrRNG() throws {
        let id=UUID(),date=try GameDate("2030-04-01"),fixture=SeasonFixture(number:1,date:date,homeID:"A",awayID:"B")
        let original=try AutomaticLeagueStore.simulate(playerID:id,fixture:fixture,competition:"domestic-development")
        let attack=try XCTUnwrap(original.npcAttack)
        let ids=Set([attack.home,attack.away].flatMap {$0.batters.map(\.id)+[$0.starter.id,$0.relief.id]})
        let readiness=MatchNPCReadiness(date:date.description,players:ids.sorted().map {NPCReadinessPlayer(id:$0,fatigue:12)})
        var tracked=try AutomaticLeagueStore.simulate(playerID:id,fixture:fixture,competition:"domestic-development",readiness:readiness)
        try readiness.validate(match:tracked,date:date.description)
        let npc=attack.home.starter,record=try XCTUnwrap(tracked.playerRecords?.home.pitching.first {$0.id == npc.id})
        let cost=TrainingRules.round(Double(record.counts.pitches)*(0.3+0.002*(100-npc.profile!.stamina))+Double(tracked.playerRecords!.home.batting.first {$0.id == npc.id}?.counts.plateAppearances ?? 0))
        XCTAssertEqual(readiness.cost(for:npc.id,match:tracked),cost)
        XCTAssertEqual(try readiness.fatigue(for:npc.id,match:tracked,on:date.adding(days:1)),TrainingRules.round(max(0,min(100,12+cost)-4)))
        XCTAssertEqual(try readiness.fatigue(for:npc.id,match:tracked,on:date.adding(days:3)),TrainingRules.round(max(0,min(100,12+cost)-4-44)))
        let absent=attack.home.batters.first {$0.position == "P"}!.id
        XCTAssertEqual(readiness.cost(for:absent,match:tracked),0)
        XCTAssertEqual(try readiness.fatigue(for:absent,match:tracked,on:date.adding(days:1)),0)
        tracked.npcReadiness=nil;XCTAssertEqual(tracked,original)
        var corrupt=readiness
        corrupt=MatchNPCReadiness(date:date.description,players:[NPCReadinessPlayer(id:npc.id,fatigue:Double.nan)])
        XCTAssertThrowsError(try corrupt.validate(match:original,date:date.description))
    }
    func testV34PerformanceSeparatesRoutesLevelsLegacyAndNeverInventsBenchedStats() throws {
        let id=UUID(),date=try GameDate("2030-04-01"),fixture=SeasonFixture(number:1,date:date,homeID:"A",awayID:"B")
        let match=try AutomaticLeagueStore.simulate(playerID:id,fixture:fixture,competition:"domestic-development")
        let rival=match.npcAttack!.home.batters.first {$0.position == "SS"}!.id
        let game=NPCSelectionStore.Game(key:"one",date:date,match:match)
        let data=try XCTUnwrap(NPCSelectionStore.performance(games:[game],rivalID:rival,teamID:"A",position:"SS",level:"domestic-development"))
        XCTAssertEqual(data.games,1);XCTAssertEqual(data.batting,match.playerRecords!.home.batting.first {$0.id == rival}!.counts)
        XCTAssertEqual(data.correction,0);XCTAssertFalse(data.enough)
        var legacy=match;legacy.npcAttack=MatchNPCAttack.make(roster:match.npcFielders!)
        XCTAssertNil(try NPCSelectionStore.performance(games:[.init(key:"old",date:date,match:legacy)],rivalID:rival,teamID:"A",position:"SS",level:"domestic-development"))
        var missing=match;missing.playerRecords=nil
        XCTAssertNil(try NPCSelectionStore.performance(games:[.init(key:"missing",date:date,match:missing)],rivalID:rival,teamID:"A",position:"SS",level:"domestic-development"))
        var direct=match
        // Only routing metadata differs here; the raw observed NPC counts stay identical.
        direct=CareerMatch(random:1,isHome:true,role:"batter",appearance:false,contact:60,power:60,discipline:60,mastery:[:])
        direct.npcAttack=match.npcAttack;direct.playerRecords=match.playerRecords;direct.controlVersion=2;direct.detailedFieldVersion=5;direct.battedBallVersion=1
        direct.scoutingPerformance = .tracked;direct.scoutingPerformance?.inputs=ScoutingInputUsage(direct:1,automatic:0)
        let separated=try XCTUnwrap(NPCSelectionStore.performance(games:[game,.init(key:"direct",date:date,match:direct)],rivalID:rival,teamID:"A",position:"SS",level:"domestic-development"))
        XCTAssertEqual(separated.games,1);XCTAssertEqual(separated.fixtures.count,1)
        XCTAssertNil(try NPCSelectionStore.performance(games:[game],rivalID:id.uuidString,teamID:"A",position:"SS",level:"domestic-development"))
    }
    func testV34OfficialAndAutomaticWorkloadRollbackAndWeeklyFreezeBothRoles() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try v32Fixture(role),c=db.mainContext
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let row=try CareerMatchStore.start(player:p,state:s,in:c),start=try row.snapshot(),bytes=row.payload
            XCTAssertNotNil(start.npcReadiness)
            XCTAssertTrue(start.npcReadiness!.players.allSatisfy {$0.fatigue == 0})
            let owner=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),ownerBytes=owner.payload
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(row.payload,bytes);XCTAssertEqual(owner.payload,ownerBytes)
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            let frozen=try row.snapshot(),next=try GameDate(p.gameDate).adding(days:1),rival=frozen.clubSelection!.review.rival.id,team=frozen.clubSelection!.review.teamID
            let data=try NPCSelectionStore.evidence(playerID:p.id,rivalID:rival,teamID:team,position:role == .pitcher ? "P":p.positionRaw,level:"domestic-development",date:next,in:c)
            XCTAssertNotNil(data.trackingSince);XCTAssertNotNil(data.performance);XCTAssertGreaterThan(data.lastCost ?? 0,0)
            XCTAssertEqual(data,try NPCSelectionStore.evidence(playerID:p.id,rivalID:rival,teamID:team,position:role == .pitcher ? "P":p.positionRaw,level:"domestic-development",date:next,in:c))
            let final=row.payload,ownFatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
            XCTAssertEqual(row.payload,final);XCTAssertEqual(p.fatigue,ownFatigue)
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertTrue(try AutomaticLeagueStore.records(playerID:p.id,in:c).isEmpty);XCTAssertEqual(row.payload,final)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            let autos=try AutomaticLeagueStore.records(playerID:p.id,in:c);XCTAssertEqual(autos.count,2)
            XCTAssertTrue(try autos.allSatisfy {try $0.snapshot().npcReadiness != nil})
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,ownerBytes)
            XCTAssertEqual(try ClubSelectionStore.projection(player:p,calendar:s,in:c),frozen.clubSelection?.review)
            XCTAssertEqual(try NPCSelectionStore.games(playerID:p.id,level:"domestic-development",date:next,in:c).count,3)
            XCTAssertTrue(try NPCSelectionStore.games(playerID:p.id,level:"npb-first-team",date:next,in:c).isEmpty)
            XCTAssertEqual(try row.snapshot().clubSelection,frozen.clubSelection)
        }
    }
    func testV34SelectionStoresObservedSampleAndProtectsFrozenReports() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try v32Fixture(role),c=db.mainContext
            let plan=try s.competition(for:p,year:2030),fixtures=Array(plan.fixtures.filter {$0.includes(plan.teamID)}.prefix(15))
            let reportBytes=try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload)
            for fixture in fixtures {
                p.gameDate=fixture.date.description;s.actionDate=p.gameDate;try c.save()
                let row=try CareerMatchStore.start(player:p,state:s,in:c)
                try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
                try AutomaticLeagueStore.completeDay(player:p,state:s,date:fixture.date,in:c);try c.save()
            }
            let last=try XCTUnwrap(fixtures.last);p.gameDate=last.date.adding(days:1).monday.adding(days:7).description;try c.save()
            let before=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            let review=try XCTUnwrap(ClubSelectionStore.projection(player:p,calendar:s,in:c)),evidence=try XCTUnwrap(review.rivalEvidence)
            XCTAssertTrue(evidence.performance?.enough == true);XCTAssertNotNil(review.rival.evidence)
            XCTAssertEqual(review.rival.p,evidence.performance!.correction);XCTAssertEqual(review.rival.readiness,100-evidence.fatigue)
            XCTAssertEqual(review.own.p,0);try review.validateRivalBasis()
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,before)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),reportBytes)
            _=try ClubSelectionStore.capture(player:p,calendar:s,in:c);try c.save()
            let fixed=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
            p.fatigue=99;try c.save();XCTAssertEqual(try ClubSelectionStore.projection(player:p,calendar:s,in:c),review)
            XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,fixed)
        }
    }
    func testV34DiskResumePreservesConditioningAndCompletesOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
            let url=dir.appendingPathComponent("npc-performance.store");var id:UUID!,bytes:Data!
            do {
                let (db,p,s)=try v32Fixture(role,url:url),c=db.mainContext;id=p.id
                try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                bytes=try CareerMatchStore.start(player:p,state:s,in:c).payload
            }
            let db=try CareerStore.makeContainer(url:url),c=db.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
            let row=try CareerMatchStore.start(player:p,state:s,in:c);XCTAssertEqual(row.payload,bytes)
            let readiness=try row.snapshot().npcReadiness
            try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            XCTAssertEqual(try row.snapshot().npcReadiness,readiness)
            let final=row.payload
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c));XCTAssertEqual(row.payload,final)
        }
    }
}


extension CareerCalendarTests {
    func testV34LegacyUntrackedFatigueIsNotReconstructedAndCutoffExcludesToday() throws {
        let (db,p,s)=try v32Fixture(.batter),c=db.mainContext
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let row=try CareerMatchStore.start(player:p,state:s,in:c)
        let today=try GameDate(p.gameDate),next=today.adding(days:1)
        XCTAssertTrue(try NPCSelectionStore.games(playerID:p.id,level:"domestic-development",date:next,in:c).isEmpty)
        try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
        var legacy=try row.snapshot();legacy.npcReadiness=nil
        row.payload=try JSONEncoder().encode(legacy);try c.save();let bytes=row.payload
        let review=try XCTUnwrap(legacy.clubSelection?.review)
        let evidence=try NPCSelectionStore.evidence(playerID:p.id,rivalID:review.rival.id,teamID:review.teamID,position:p.positionRaw,level:review.level,date:next,in:c)
        XCTAssertNotNil(evidence.performance);XCTAssertNil(evidence.trackingSince);XCTAssertEqual(evidence.fatigue,0)
        XCTAssertTrue(try NPCSelectionStore.games(playerID:p.id,level:review.level,date:today,in:c).isEmpty)
        XCTAssertEqual(try NPCSelectionStore.games(playerID:p.id,level:review.level,date:next,in:c).count,1)
        XCTAssertTrue(try NPCSelectionStore.games(playerID:p.id,level:review.level,date:GameDate("2031-04-01"),in:c).isEmpty)
        XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,bytes)
        XCTAssertNil(try row.snapshot().npcReadiness)
    }
    func testV34CorruptEvidenceIsRejectedAndChangesOnlyNewWeeklyDecisions() throws {
        let (db,p,s)=try v32Fixture(.pitcher),c=db.mainContext
        let review=try XCTUnwrap(ClubSelectionStore.projection(player:p,calendar:s,in:c)),evidence=try XCTUnwrap(review.rivalEvidence)
        var damaged=review
        damaged.rivalEvidence=NPCSelectionEvidence(through:evidence.through,performance:evidence.performance,fatigue:50,trackingSince:nil,lastWorkloadKey:nil,lastWorkloadDate:nil,lastCost:nil)
        XCTAssertThrowsError(try damaged.validateRivalBasis())
        var legacy=review;legacy.rivalEvidence=nil
        var owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c);owner.clubSelections=[legacy]
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c));row.payload=try JSONEncoder().encode(owner);try c.save();let bytes=row.payload
        XCTAssertEqual(try ClubSelectionStore.projection(player:p,calendar:s,in:c),legacy);XCTAssertEqual(row.payload,bytes)
        p.gameDate="2030-04-08";try c.save()
        XCTAssertNotNil(try ClubSelectionStore.projection(player:p,calendar:s,in:c)?.rivalEvidence);XCTAssertEqual(row.payload,bytes)
    }
}


extension CareerCalendarTests {
    private func coachReview(role:PlayerRole = .batter,roleID:String="field",date:String="2030-04-01",reference:PlayerInitialValues?=nil) throws -> ClubSelectionReview {
        let actual=role == .pitcher ? "starter":roleID,position=role == .pitcher ? "P":"SS"
        let h=try reference.flatMap {try ScoutingRoleEvaluation.grades(role:role,abilities:ScoutingClubCatalog.abilities($0,role:role),positionMastery:60).first {$0.id == actual}?.score} ?? 80
        return try ClubSelectionReview.make(context:"m/team/domestic-development/2030/"+position,membershipID:"m",teamID:"team",level:"domestic-development",position:position,roleID:actual,date:GameDate(date),
            own:ClubSelectionCandidate(id:"me",h:20,p:0,readiness:50,evidence:nil,note:"고정 평가"),rival:ClubSelectionCandidate(id:"npc",h:h,p:0,readiness:100,evidence:nil,note:"고정 평가"),previous:nil,rivalAbilities:reference,rivalPositionMastery:reference == nil ? nil:60)
    }
    func testV35WeeklyHoldAndOffseasonDatesFollowExistingEvaluationWindows() throws {
        let review=try coachReview(date:"2030-04-03")
        let dates=try ClubCoachFeedback.dates(review:review,on:GameDate("2030-04-03"))
        XCTAssertEqual(dates.next,"2030-04-08");XCTAssertEqual(dates.change,"2030-04-22")
        XCTAssertEqual(review.holdUntil,"2030-04-17")
        let late=try coachReview(date:"2030-09-22")
        XCTAssertEqual(try ClubCoachFeedback.dates(review:late,on:GameDate("2030-09-23")).next,"2031-04-01")
        XCTAssertEqual(try ClubCoachFeedback.dates(review:late,on:GameDate("2031-02-01")).next,"2031-04-01")
        XCTAssertThrowsError(try ClubCoachFeedback.dates(review:review,on:GameDate("2030-03-31")))
    }
    func testV35DeficitsReuseRoleFormulaAndShowOnlyRelevantTrainableAbilities() throws {
        var reference=PlayerInitialValues(contact:80,power:80,discipline:80,speed:80,defense:80,arm:80,mental:80,velocity:80,control:80,stuff:80,stamina:80)
        reference.pitches=["four-seam":80,"slider":80,"changeup":80]
        var own=PlayerInitialValues(contact:20,power:20,discipline:20,speed:20,defense:20,arm:20,mental:20,velocity:20,control:20,stuff:20,stamina:20)
        own.pitches=reference.pitches
        for (role,id,expected) in [(PlayerRole.batter,"field",TrainingKind.defense),(.batter,"slugger",.power),(.batter,"onBase",.contact),(.pitcher,"starter",.control)] {
            let review=try coachReview(role:role,roleID:id,reference:reference)
            let feedback=try ClubCoachFeedback.make(review:review,abilities:ScoutingClubCatalog.abilities(own,role:role),role:role,mastery:60,on:GameDate(review.date))
            XCTAssertEqual(feedback.deficits.first?.kind,expected);XCTAssertEqual(feedback.deficits.count,3)
            XCTAssertTrue(feedback.deficits.allSatisfy {$0.kind.allows(role.rawValue) && $0.reference == 80 && $0.current == 20 && $0.roleImpact>0})
            XCTAssertEqual(feedback.scoreGap,review.own.score-review.rival.score);XCTAssertEqual(feedback.pointsToChallenge,max(0,review.rival.score+5-review.own.score))
        }
    }
    func testV35LegacyMissingBasisAndNoDeficitsNeverFabricateAbilityTargets() throws {
        let values=PlayerArchetype.contact.values,summary=ScoutingClubCatalog.abilities(values,role:.batter)
        let legacy=try coachReview()
        let unknown=try ClubCoachFeedback.make(review:legacy,abilities:summary,role:.batter,mastery:60,on:GameDate(legacy.date))
        XCTAssertFalse(unknown.hasAbilityBasis);XCTAssertTrue(unknown.deficits.isEmpty)
        let equal=try coachReview(reference:values)
        let result=try ClubCoachFeedback.make(review:equal,abilities:summary,role:.batter,mastery:60,on:GameDate(equal.date))
        XCTAssertTrue(result.hasAbilityBasis);XCTAssertTrue(result.deficits.isEmpty)
        XCTAssertThrowsError(try ClubCoachFeedback.make(review:equal,abilities:summary,role:.pitcher,mastery:60,on:GameDate(equal.date)))
    }
    func testV35FeedbackReadsLiveAbilitiesButNeverRewritesSavedEvaluationOrReports() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try v32Fixture(role),c=db.mainContext
            let review=try XCTUnwrap(ClubSelectionStore.capture(player:p,calendar:s,in:c));try c.save()
            let owner=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),bytes=owner.payload
            let reports=try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),date=p.gameDate,fatigue=p.fatigue,revision=s.revision
            let first=try ClubCoachStore.feedback(player:p,calendar:s,review:review,in:c)
            XCTAssertEqual(ClubCoachStore.actions(player:p,calendar:s,in:c),.available);XCTAssertFalse(c.hasChanges)
            XCTAssertEqual(try ClubCoachStore.feedback(player:p,calendar:s,review:review,in:c).deficits,first.deficits)
            XCTAssertEqual(owner.payload,bytes);XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
            if role == .batter {p.defense=99} else {try PlayerAbilityStore.profile(playerID:p.id,in:c)!.grow(.control,to:99)}
            try c.save()
            let updated=try ClubCoachStore.feedback(player:p,calendar:s,review:review,in:c)
            XCTAssertFalse(updated.deficits.contains {$0.kind == (role == .batter ? .defense:.control)})
            XCTAssertEqual(updated.scoreGap,first.scoreGap);XCTAssertEqual(owner.payload,bytes)
            XCTAssertEqual(try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),reports)
        }
    }
    func testV35PendingTrainingTakesPriorityAndRewardsRemainOnceBothRoles() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try v32Fixture(role),c=db.mainContext
            let kind:TrainingKind=role == .batter ? .contact:.control
            let row=try CareerTrainingStore.start(player:p,state:s,kind:kind,in:c)
            try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(x:0.5,y:0.5,timing:role == .batter ? 0.5:nil),in:c)
            let before=row.payload
            XCTAssertEqual(ClubCoachStore.actions(player:p,calendar:s,in:c),.resume)
            XCTAssertThrowsError(try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c));XCTAssertEqual(row.payload,before)
            XCTAssertEqual(try CareerTrainingStore.start(player:p,state:s,kind:role == .batter ? .power:.stamina,in:c).payload,before)
            for _ in 1..<5 {try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(x:0.5,y:0.5,timing:role == .batter ? 0.5:nil),in:c)}
            let done=row.payload,fatigue=p.fatigue
            XCTAssertEqual(ClubCoachStore.actions(player:p,calendar:s,in:c),.used)
            XCTAssertThrowsError(try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(),in:c))
            XCTAssertEqual(row.payload,done);XCTAssertEqual(p.fatigue,fatigue)
        }
    }
    func testV35RestFailureRetryAndFixedSelectionStayIndependentBothRoles() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try v32Fixture(role),c=db.mainContext
            p.fatigue=55;let review=try XCTUnwrap(ClubSelectionStore.capture(player:p,calendar:s,in:c));try c.save()
            let owner=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),bytes=owner.payload,revision=s.revision
            XCTAssertThrowsError(try CalendarProgression.rest(player:p,state:s,revision:revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(p.fatigue,55);XCTAssertEqual(ClubCoachStore.actions(player:p,calendar:s,in:c),.available)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            XCTAssertEqual(p.fatigue,37);XCTAssertEqual(ClubCoachStore.actions(player:p,calendar:s,in:c),.used)
            let feedback=try ClubCoachStore.feedback(player:p,calendar:s,review:review,in:c)
            XCTAssertEqual(feedback.review.own.readiness,45);XCTAssertEqual(owner.payload,bytes)
            XCTAssertThrowsError(try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c));XCTAssertEqual(p.fatigue,37)
            let game=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertEqual(try game.snapshot().clubSelection?.review,review)
            let gameBytes=game.payload
            _=try ClubCoachStore.feedback(player:p,calendar:s,review:review,in:c)
            XCTAssertEqual(game.payload,gameBytes);XCTAssertEqual(owner.payload,bytes)
        }
    }
    func testV35CoachResumeAfterDiskReopenKeepsStoredAttemptAndReview() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("coach.store");var id:UUID!,bytes:Data!,review:ClubSelectionReview!
        do {
            let (db,p,s)=try v32Fixture(.batter,url:url),c=db.mainContext;id=p.id
            review=try ClubSelectionStore.capture(player:p,calendar:s,in:c);try c.save()
            let row=try CareerTrainingStore.start(player:p,state:s,kind:.contact,in:c)
            try CareerTrainingStore.attempt(player:p,state:s,record:row,revision:row.revision,input:TrainingInput(x:0.5,y:0.5,timing:0.5),in:c);bytes=row.payload
        }
        let db=try CareerStore.makeContainer(url:url),c=db.mainContext
        let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        XCTAssertEqual(ClubCoachStore.actions(player:p,calendar:s,in:c),.resume)
        _=try ClubCoachStore.feedback(player:p,calendar:s,review:review,in:c)
        XCTAssertEqual(try CareerTrainingStore.record(player:p,in:c)?.payload,bytes);XCTAssertFalse(c.hasChanges)
    }
}


extension CareerCalendarTests {
    private func v36Basis(_ role:PlayerRole,kind:ClubParticipationKind = .bench) throws -> ClubParticipationBasis {
        let team=CareerTeamDirectory.teams(level:"domestic-development")[0],id=UUID()
        let fixtures=try SeasonSchedule.fixtures(year:2030,schoolIDs:CareerTeamDirectory.teams(level:"domestic-development")).filter {$0.includes(team)}
        let games=fixtures.map {fixture -> ClubParticipationGame in
            let turn=fixture.isAppearance(for:role)
            let value:ClubParticipationKind = [.legacy,.missing].contains(kind) ? kind:turn ? kind:.rotationRest
            return ClubParticipationGame(key:CareerMatchRecord.key(id,fixture.id),fixtureID:fixture.id,date:fixture.date.description,rotationDay:turn,appearance:value == .missing ? nil:value == .start,kind:value)
        }
        let basis=ClubParticipationBasis(playerID:id,membershipID:"membership",teamID:team,level:"domestic-development",playerRole:role.rawValue,year:2030,from:"2030-04-01",through:"2030-09-23",games:games)
        try basis.validate();return basis
    }
    func testV36FindingsSeparateBenchShortfallSampleShortfallAndPerformance() throws {
        for role in PlayerRole.allCases {
            let bench=try v36Basis(role),starts=try v36Basis(role,kind:.start),legacy=try v36Basis(role,kind:.legacy)
            XCTAssertEqual(ClubParticipationFeedback.make(basis:bench,sample:0,required:40,performanceBelow:true).finding,.opportunityLimited)
            XCTAssertEqual(ClubParticipationFeedback.make(basis:starts,sample:1,required:40,performanceBelow:true).finding,.sampleNeeded)
            XCTAssertEqual(ClubParticipationFeedback.make(basis:legacy,sample:0,required:40).finding,.unavailable)
            XCTAssertEqual(ClubParticipationFeedback.make(basis:nil,sample:100,required:40,performanceBelow:true).finding,.unavailable)
            XCTAssertEqual(ClubParticipationFeedback.make(basis:starts,sample:40,required:40,performanceBelow:true).finding,.performanceBelow)
            XCTAssertEqual(ClubParticipationFeedback.make(basis:starts,sample:40,required:40,roleBelow:true).finding,.roleCriteria)
            XCTAssertEqual(ClubParticipationFeedback.make(basis:starts,sample:40,required:40,goalMet:true).finding,.onTrack)
            XCTAssertEqual(bench.rotationRest,role == .pitcher ? 24:0);XCTAssertEqual(bench.bench,role == .pitcher ? 6:30)
        }
    }
    func testV36SeasonContextKeepsOriginalTargetsAdviceAndLegacyNil() throws {
        for role in PlayerRole.allCases {
            let basis=try v36Basis(role),club=CareerClubRole(membershipID:basis.membershipID,teamID:basis.teamID,level:basis.level,roleID:role == .pitcher ? "starter":"slugger",sourceID:"source")
            var goal=ClubSeasonGoal(id:ClubSeasonGoal.key(club,year:2030),year:2030,started:basis.from,role:club,playerRole:role.rawValue,fixtureIDs:basis.games.map(\.fixtureID),excludedKeys:[],appearances:basis.turns,targets:ClubSeasonGoal.targets(role:club,playerRole:role.rawValue,appearances:basis.turns))
            goal.settledOn=basis.through;goal.result=ClubSeasonProgress(matchKeys:[],values:[0,0])
            let old=try ClubSeasonReview.make(goal:goal,on:basis.through,basis:nil),new=try ClubSeasonReview.make(goal:goal,on:basis.through,basis:nil,participation:basis)
            XCTAssertEqual(new.advice,old.advice);XCTAssertEqual(new.result,old.result)
            XCTAssertEqual(ClubParticipationFeedback.season(new,goal:goal).finding,.opportunityLimited)
            XCTAssertEqual(ClubParticipationFeedback.season(old,goal:goal).finding,.unavailable)
            let decoded=try JSONDecoder().decode(ClubSeasonReview.self,from:JSONEncoder().encode(old));XCTAssertNil(decoded.participation)
            goal.result=ClubSeasonProgress(matchKeys:[],values:[goal.targets[0].target,0])
            let low=try ClubSeasonReview.make(goal:goal,on:basis.through,basis:nil,participation:basis)
            XCTAssertEqual(low.advice,.rolePractice);XCTAssertEqual(ClubParticipationFeedback.season(low,goal:goal).finding,.performanceBelow)
        }
    }
    func testV36ParticipationRejectsDuplicateSourcesWrongDatesAndMembership() throws {
        let basis=try v36Basis(.pitcher)
        let bad=ClubParticipationBasis(playerID:basis.playerID,membershipID:basis.membershipID,teamID:basis.teamID,level:basis.level,playerRole:basis.playerRole,year:basis.year,from:basis.from,through:basis.through,games:basis.games+[basis.games[0]])
        XCTAssertThrowsError(try bad.validate())
        let wrong=CareerMembership(offerID:"other",route:.rookie,teamID:basis.teamID,name:"team",since:basis.from,economicEnd:"2031-03-31",enrollmentEnd:nil,economicIndex:100)
        XCTAssertNil(basis.matching(wrong))
        let scope=ClubParticipationBasis(playerID:basis.playerID,membershipID:basis.membershipID,teamID:basis.teamID,level:basis.level,playerRole:basis.playerRole,year:basis.year,from:"2030-05-01",through:basis.through,games:basis.games)
        XCTAssertThrowsError(try scope.validate())
    }
    func testV36ActualSameAffiliationCountsFreezeInNextReportBothRoles() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try v32Fixture(role),c=db.mainContext
            let fixtures=Array(try s.fixtures(for:p,year:2030).prefix(3))
            for fixture in fixtures {
                p.gameDate=fixture.date.description;s.actionDate=p.gameDate;try c.save()
                let row=try CareerMatchStore.start(player:p,state:s,in:c)
                try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
            }
            p.gameDate=try ScoutingPeriod(origin:GameDate(s.originDate),today:GameDate(p.gameDate)).next.description;s.actionDate=nil;try c.save()
            let matches=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            let live=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c),scope=try XCTUnwrap(live.clubParticipation)
            XCTAssertEqual(scope.starts,0);XCTAssertEqual(scope.bench,role == .pitcher ? 1:3);XCTAssertEqual(scope.rotationRest,role == .pitcher ? 2:0)
            XCTAssertTrue(scope.games.contains {$0.kind == .missing});XCTAssertFalse(c.hasChanges)
            try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            let row=try XCTUnwrap(ScoutingObservationStore.reports(player:p,calendar:s,in:c).first),bytes=row.payload
            XCTAssertEqual(try row.snapshot().clubParticipation,scope)
            p.fatigue=80;try c.save();try ScoutingObservationStore.ensureCurrent(player:p,calendar:s,in:c)
            XCTAssertEqual(row.payload,bytes);XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matches)
        }
    }
    func testV36SeasonSettlementContextSharesRollbackAndDoesNotRewriteExistingReview() throws {
        for role in PlayerRole.allCases {
            let (db,p,s,goal,game)=try goalObservationFixture(role),c=db.mainContext
            p.gameDate="2030-09-23";try c.save()
            let owner=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),bytes=owner.payload,gameBytes=game.payload
            XCTAssertThrowsError(try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,save:{_ in throw MatchError.invalidRecord}))
            XCTAssertEqual(owner.payload,bytes);XCTAssertEqual(game.payload,gameBytes)
            try ClubSeasonStore.settle(goal.id,player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let journal=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),review=try XCTUnwrap(journal.seasonReviews?.last),settled=try XCTUnwrap(journal.seasonGoals?.first {$0.id == goal.id})
            try XCTUnwrap(review.participation).validate(goal:settled)
            XCTAssertEqual(ClubParticipationFeedback.season(review,goal:settled).finding,.unavailable)
            let final=owner.payload
            try ClubSeasonStore.review(goal.id,player:p,calendar:s,date:"stale",revision:-1,in:c)
            XCTAssertEqual(owner.payload,final);XCTAssertEqual(game.payload,gameBytes)
            var legacy=journal;legacy.seasonReviews![legacy.seasonReviews!.count-1].participation=nil
            owner.payload=try JSONEncoder().encode(legacy);try c.save();let old=owner.payload
            try ClubSeasonStore.review(goal.id,player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(owner.payload,old)
        }
    }
    func testV36DomesticContextNeverChangesOfferReasonsOrUsesBattersFacedAsInnings() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try renewalFixture(role),c=db.mainContext
            var observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
            let member=try XCTUnwrap(s.registration(for:p)),owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            let offers=try ContractOfferStore.records(player:p,calendar:s,in:c)
            let packet=try offers[0].snapshot(evaluation:ContractEvaluationStore.records(player:p,calendar:s,in:c)[0],player:p,calendar:s)
            let roleID=try XCTUnwrap(packet.offers.first {$0.id == member.offerID}?.roleID)
            let window=try XCTUnwrap(ContractEvaluationWindow.containing(GameDate(p.gameDate))),key=CareerContractEvaluation.key(p.id,window.id)
            let new=try DomesticRenewalReview.make(observation:observation,member:member,roleID:roleID,key:key,window:window)
            observation.clubParticipation=nil
            let old=try DomesticRenewalReview.make(observation:observation,member:member,roleID:roleID,key:key,window:window)
            var stripped=new;stripped.participation=nil;XCTAssertEqual(old,stripped)
            let feedback=ClubParticipationFeedback.domestic(new,role:role)
            XCTAssertEqual(feedback.sample,role == .batter ? new.totals?.line.plateAppearances ?? 0:new.totals?.line.pitchingOuts ?? 0)
            XCTAssertEqual(feedback.required,role == .batter ? 40:45);XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).decisions,owner.decisions)
        }
    }
    func testV36OverseasContextNeverChangesFrozenRenewalDecisionInputs() throws {
        for role in PlayerRole.allCases {
            let (db,p,s,_)=try overseasRenewalFixture(role),c=db.mainContext
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),member=try XCTUnwrap(owner.current(on:GameDate(p.gameDate)))
            let report=try XCTUnwrap(owner.overseasReports?.last)
            let original=report.observation.clubParticipation
            let roleID=role == .batter ? "slugger":"starter",window=try XCTUnwrap(ContractEvaluationWindow.containing(GameDate(p.gameDate)))
            let new=try OverseasRenewalReview.make(report:report,member:member,roleID:roleID,window:window,on:GameDate(p.gameDate),reserved:false)
            var oldObservation=report.observation;oldObservation.clubParticipation=nil
            var oldReport=OverseasScoutingReport(version:report.version,period:report.period,eligibility:report.eligibility,observation:oldObservation,comparisons:report.comparisons,projections:report.projections)
            oldReport.market=report.market
            let old=try OverseasRenewalReview.make(report:oldReport,member:member,roleID:roleID,window:window,on:GameDate(p.gameDate),reserved:false)
            var stripped=new;stripped.participation=nil;XCTAssertEqual(stripped,old)
            XCTAssertEqual(new.participation,original?.matching(member))
        }
    }
}

// Bounded balance diagnostics: growth curves are not a simulated contract probability.
private struct V37BalanceYear:Codable {
    let archetype:String,policy:String,roleID:String
    let age:Int,trainings:Int
    let h:Double,minimum:Double,maximum:Double
    let saturated:Int
    let grades:[String:Double]
}
private struct V37SelectionProbe:Codable {
    let archetype:String,policy:String,level:String,team:String,roleID:String
    let age:Int
    let h:Double,rivalH:Double,entryMargin:Double,returnMargin:Double
    let wouldKeepStart:Bool,wouldRegainStart:Bool
}
extension CareerCalendarTests {
    private func v37Values(_ initial:PlayerInitialValues) -> [TrainingKind:Double] {
        var result:[TrainingKind:Double]=[.contact:initial.contact,.power:initial.power,.discipline:initial.discipline,.speed:initial.speed,.defense:initial.defense,.arm:initial.arm,.mental:initial.mental]
        if let v=initial.velocity {result[.velocity]=v};if let v=initial.control {result[.control]=v};if let v=initial.stuff {result[.stuff]=v};if let v=initial.stamina {result[.stamina]=v}
        return result
    }
    private func v37Grades(_ values:[TrainingKind:Double],pitches:[String:Double],role:PlayerRole) throws -> [String:Double] {
        let summary=HomeAbilitySummary(axes:[],originals:values.map {HomeAbilityValue(id:CareerAgingRules.homeIDs[$0.key]!,label:$0.key.label,current:$0.value,initial:nil)},pitches:pitches.map {HomeAbilityValue(id:$0.key,label:$0.key,current:$0.value,initial:nil)},hasInitialValues:false)
        return Dictionary(uniqueKeysWithValues:try ScoutingRoleEvaluation.grades(role:role,abilities:summary,positionMastery:60).compactMap {g in g.score.map {(g.id,$0)}})
    }
    private func v37Rival(level:String,teamID:String,role:PlayerRole,roleID:String) throws -> Double {
        let ids=CareerTeamDirectory.teams(level:level),opponent=try XCTUnwrap(ids.first {$0 != teamID})
        let roster=MatchNPCFielders.make(year:2030,competition:level,homeID:teamID,awayID:opponent),attack=MatchNPCAttack.makeComplete(roster:roster).home
        let field=try XCTUnwrap(roster.home.players.first {$0.position == (role == .pitcher ? "P":"CF")}),bat=try XCTUnwrap(attack.batters.first {$0.id == field.id})
        var values=PlayerInitialValues(contact:bat.contact,power:bat.power,discipline:bat.discipline,speed:field.speed,defense:field.defense,arm:field.arm,mental:try XCTUnwrap(bat.profile).mental)
        if role == .pitcher {
            let p=attack.starter,profile=try XCTUnwrap(p.profile)
            values.velocity=p.velocity;values.control=p.control;values.stuff=profile.stuff;values.stamina=profile.stamina;values.mental=profile.mental;values.pitches=profile.mastery
        }
        return try XCTUnwrap(v37Grades(v37Values(values),pitches:values.pitches,role:role)[roleID])
    }
    func testV37GrowthAndLeagueSelectionMatrixUsesActualRulesAndSeparatesContractGates() throws {
        var years:[V37BalanceYear]=[],probes:[V37SelectionProbe]=[]
        for archetype in PlayerArchetype.allCases {
            let role=archetype.role,roleID=role == .pitcher ? "starter":archetype == .slugger ? "slugger":"onBase"
            for (policy,count,score,focused) in [("conservative",90,50.0,false),("balanced",180,75.0,false),("role-focused",180,90.0,true)] {
                var values=v37Values(archetype.values),pitches=archetype.values.pitches,fatigue=24,round=0
                let kinds=TrainingKind.allCases.filter {role == .batter ? [.contact,.power,.discipline,.speed,.defense,.arm,.mental].contains($0):[.velocity,.control,.stuff,.stamina,.mental].contains($0)}
                let keys=pitches.keys.sorted()
                for age in 16...40 {
                    for kind in values.keys {values[kind]=CareerAgingRules.value(values[kind]!,kind:kind,age:age)}
                    for code in keys {pitches[code]=CareerAgingRules.value(pitches[code]!,kind:.pitch,age:age,pitch:true)}
                    var trained=0
                    for day in 0..<365 {
                        if (day+1)*count/365 > day*count/365 {
                            let choices=kinds.map {($0.rawValue,$0,false)}+keys.map {($0,TrainingKind.pitch,true)}
                            let selected:Int
                            if focused {
                                let current=try XCTUnwrap(v37Grades(values,pitches:pitches,role:role)[roleID])
                                let deltas=try choices.map {code,kind,pitch -> Double in
                                    var v=values,p=pitches
                                    if pitch {p[code]=TrainingRules.growth(before:p[code]!,score:score,fatigue:fatigue,age:age,pitch:true)}
                                    else {v[kind]=TrainingRules.growth(before:v[kind]!,score:score,fatigue:fatigue,age:age,pitch:false)}
                                    return try XCTUnwrap(v37Grades(v,pitches:p,role:role)[roleID])-current
                                }
                                selected=try XCTUnwrap(deltas.indices.max {deltas[$0] == deltas[$1] ? $0>$1:deltas[$0]<deltas[$1]})
                            } else {selected=round%choices.count}
                            let (code,kind,pitch)=choices[selected]
                            if pitch {pitches[code]=TrainingRules.growth(before:pitches[code]!,score:score,fatigue:fatigue,age:age,pitch:true)}
                            else {values[kind]=TrainingRules.growth(before:values[kind]!,score:score,fatigue:fatigue,age:age,pitch:false)}
                            fatigue=min(100,fatigue+TrainingRules.fatigueCost);trained += 1;round += 1
                        } else {fatigue=DailyRecovery.recover(fatigue,by:DailyRecovery.rest)}
                        fatigue=DailyRecovery.recover(fatigue,by:DailyRecovery.sleep)
                    }
                    XCTAssertEqual(trained,count);XCTAssertTrue(values.values.allSatisfy {$0.isFinite && (0...100).contains($0)})
                    let grades=try v37Grades(values,pitches:pitches,role:role),h=try XCTUnwrap(grades[roleID])
                    years.append(V37BalanceYear(archetype:archetype.rawValue,policy:policy,roleID:roleID,age:age,trainings:trained,h:h,minimum:values.values.min()!,maximum:values.values.max()!,saturated:values.values.filter {$0>=99}.count,grades:grades))
                    if [19,23,27,30,35,40].contains(age) {
                        for level in ["domestic-development","npb-first-team","mlb-first-team"] {
                            for team in CareerTeamDirectory.teams(level:level) {
                                let rival=try v37Rival(level:level,teamID:team,role:role,roleID:roleID)
                                let ownScore=ClubSelectionCandidate(id:"probe-own",h:h,p:0,readiness:100,evidence:nil,note:"diagnostic neutral").score
                                let rivalScore=ClubSelectionCandidate(id:"probe-rival",h:rival,p:0,readiness:100,evidence:nil,note:"diagnostic neutral").score
                                probes.append(V37SelectionProbe(archetype:archetype.rawValue,policy:policy,level:level,team:team,roleID:roleID,age:age,h:h,rivalH:rival,entryMargin:ownScore-rivalScore+5,returnMargin:ownScore-rivalScore-5,wouldKeepStart:rivalScore<ownScore+5,wouldRegainStart:ownScore>=rivalScore+5))
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(years.count,450);XCTAssertFalse(years.filter {$0.age==40}.contains {$0.saturated>=7})
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        for (name,data) in [("v37-growth-curves.json",try encoder.encode(years)),("v37-neutral-selection-probes.json",try encoder.encode(probes))] {
            let attachment=XCTAttachment(data:data,uniformTypeIdentifier:"public.json");attachment.name=name;attachment.lifetime = .keepAlways;add(attachment)
        }
    }
    private func v37SetRating(_ rating:Double,player:CareerPlayer,in context:ModelContext) throws {
        var values=PlayerInitialValues(contact:rating,power:rating,discipline:rating,speed:rating,defense:rating,arm:rating,mental:rating)
        if player.role == .pitcher {values.velocity=rating;values.control=rating;values.stuff=rating;values.stamina=rating}
        PlayerAbilityStore.apply(values,to:player)
        let p=try XCTUnwrap(PlayerAbilityStore.profile(playerID:player.id,in:context));p.mental=rating
        if player.role == .pitcher {p.velocity=rating;p.control=rating;p.stuff=rating;p.stamina=rating;for pitch in player.pitches {pitch.mastery=rating}}
    }
    func testV37ActualFullTeamSeasonSeparatesBenchFromStrongParticipationAndCapsRewardsBothRoles() throws {
        var summary:[[String:String]]=[]
        for role in PlayerRole.allCases {for rating in [20.0,90.0] {
            let (db,p,s)=try v32Fixture(role),c=db.mainContext
            try v37SetRating(rating,player:p,in:c);p.fatigue=0;try c.save()
            let fixtures=try s.fixtures(for:p,year:2030);var starts=0,bench=0,rotation=0
            for fixture in fixtures {
                // Independent annual fixture probe; skipped days are not claimed as a full career playthrough.
                p.gameDate=fixture.date.description;s.actionDate=nil;try c.save()
                try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let row=try CareerMatchStore.start(player:p,state:s,in:c)
                try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
                let match=try row.snapshot()
                if match.appearance {starts += 1} else if match.clubSelection?.rotationDay == true {bench += 1} else {rotation += 1}
                let bytes=row.payload,fatigue=p.fatigue
                XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
                XCTAssertEqual(row.payload,bytes);XCTAssertEqual(p.fatigue,fatigue)
            }
            let xp=try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2030,in:c),season=try CareerSeasonStore.load(player:p,state:s,year:2030,in:c)
            XCTAssertLessThanOrEqual(xp,MatchAbilityExperience.annualCap)
            XCTAssertEqual(starts+bench+rotation,30);XCTAssertEqual(season.totals.games,starts)
            if rating==20 {XCTAssertEqual(starts,0);XCTAssertEqual(xp,0)} else {XCTAssertGreaterThan(starts,0);XCTAssertGreaterThan(xp,0)}
            summary.append(["role":role.rawValue,"rating":String(rating),"starts":String(starts),"bench":String(bench),"rotationRest":String(rotation),"pa":String(season.totals.line.plateAppearances),"outs":String(season.totals.line.pitchingOuts),"rawXP":String(xp)])
        }}
        let a=XCTAttachment(data:try JSONEncoder().encode(summary),uniformTypeIdentifier:"public.json");a.name="v37-actual-season-probes.json";a.lifetime = .keepAlways;add(a)
    }
    func testV37TemporaryFatigueBenchCanRecoverThroughRealRestAndWeeklyHoldBothRoles() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try v32Fixture(role),c=db.mainContext
            let rival=try XCTUnwrap(ClubSelectionStore.projection(player:p,calendar:s,in:c)).rival
            try v37SetRating(min(95,rival.h+12.5),player:p,in:c);p.fatigue=100;try c.save()
            let training=try CareerTrainingStore.start(player:p,state:s,kind:.mental,in:c)
            for _ in 0..<5 {
                let t=try training.snapshot();let answer=RawTrainingRules.question(targets:t.targets,round:t.scores.count).answer
                try CareerTrainingStore.attempt(player:p,state:s,record:training,revision:training.revision,input:TrainingInput(x:0.5,y:0.5,choice:answer),in:c)
            }
            let game=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertFalse(try game.snapshot().appearance)
            try CareerMatchStore.advance(player:p,state:s,record:game,revision:game.revision,input:.automatic,in:c)
            let frozenGame=game.payload,trainingBytes=training.payload
            while p.gameDate < "2030-04-15" {
                if try CalendarProgression.hasGameToday(player:p,state:s),try !CareerMatchStore.isCompleted(player:p,fixture:CareerMatchStore.today(player:p,state:s),in:c) {
                    if !s.hasAction(on:p.gameDate) {try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)}
                    let row=try CareerMatchStore.start(player:p,state:s,in:c);try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
                }
                try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
            }
            let recovered=try XCTUnwrap(ClubSelectionStore.projection(player:p,calendar:s,in:c))
            XCTAssertTrue(recovered.isStarter);XCTAssertEqual(recovered.date,"2030-04-15")
            XCTAssertEqual(game.payload,frozenGame);XCTAssertEqual(training.payload,trainingBytes)
            XCTAssertGreaterThan(recovered.own.readiness,90)
        }
    }
}

extension CareerCalendarTests {
    func testV37GrownHighschoolEntryUsesCurrentGameEvidenceWithoutInventedAdmissionOrRerolls() throws {
        var results:[[String:String]]=[]
        for (index,archetype) in PlayerArchetype.allCases.enumerated() {
            let db=try CareerStore.makeContainer(inMemory:true),c=db.mainContext
            var draft=PlayerDraft();draft.name="경로검증";draft.schoolID="hs-ref-001";draft.role=archetype.role;draft.archetype=archetype
            let p=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            s.schoolIDs=(1...6).map {String(format:"hs-ref-%03d",$0)};try c.save()
            let curve=try CareerBalanceSimulation.run(archetype:archetype)
            let senior=try XCTUnwrap(curve.first {$0.age == 17}),entry=try XCTUnwrap(curve.first {$0.age == 19})
            func raw(_ year:CareerBalanceYear) -> [String:Double] {
                var value=Dictionary(uniqueKeysWithValues:CareerAgingRules.homeIDs.compactMap {kind,id in year.values[id].map {(kind.rawValue,$0)}})
                for (code,n) in year.pitches {value["pitch/"+code]=n};return value
            }
            try CareerLifecycleStore.apply(raw(senior),player:p,in:c)
            var values=archetype.values
            values=PlayerInitialValues(contact:p.contact,power:p.power,discipline:p.discipline,speed:p.speed,defense:p.defense,arm:p.arm,mental:senior.values["homeMental"]!,velocity:senior.values["homeVelocity"],control:senior.values["homeControl"],stuff:senior.values["homeStuff"],stamina:senior.values["homeStamina"],pitches:senior.pitches)
            for (i,fixture) in try s.fixtures(for:p,year:2028).filter({$0.isAppearance(for:p.role)}).enumerated() {
                p.gameDate=fixture.date.description
                let roster=MatchNPCFielders.make(year:2028,competition:"highschool",homeID:fixture.homeID,awayID:fixture.awayID)
                var match=ScoutingReferenceSimulation.fixture(role:p.role,position:p.role == .batter ? p.positionRaw:"P",values:values,seed:UInt64(370_000+index*1000+i),home:fixture.homeID == p.schoolID,tracked:true,battedBallVersion:1,assessmentRoster:roster,npcAttackVersion:2)
                try match.advance(.automatic)
                let row=try CareerMatchRecord(player:p,fixture:fixture,match:match);row.completed=true;row.rulesVersion="native-match-v2";c.insert(row)
            }
            p.gameDate="2029-04-01";try CareerPathStore.synchronize(player:p,calendar:s,in:c)
            p.gameDate="2030-04-01";try CareerPathStore.synchronize(player:p,calendar:s,in:c)
            try CareerLifecycleStore.apply(raw(entry),player:p,in:c);try c.save()
            let oldReports=try ScoutingObservationStore.reports(player:p,calendar:s,in:c).map(\.payload),matches=try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)
            try ContractEvaluationStore.registerCurrent(in:c)
            let row=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first),bytes=row.payload
            let evaluation=try row.snapshot(player:p,calendar:s),selection=try XCTUnwrap(evaluation.selection),sample=try XCTUnwrap(selection.sample)
            XCTAssertEqual(evaluation.observation.age,20)
            XCTAssertGreaterThanOrEqual(p.role == .batter ? sample.comparison.totals.line.plateAppearances:sample.comparison.totals.line.pitchingOuts,p.role == .batter ? 40:45)
            XCTAssertTrue(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).memberships.isEmpty)
            try ContractEvaluationStore.registerCurrent(in:c,save:{_ in XCTFail("same window rerolled")})
            XCTAssertEqual(row.payload,bytes);XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload),matches)
            let nowReports=try ScoutingObservationStore.reports(player:p,calendar:s,in:c).map(\.payload)
            XCTAssertTrue(oldReports.allSatisfy {nowReports.contains($0)})
            results.append(["archetype":archetype.rawValue,"source":"age18 current-engine season; balanced training-only age20 boundary","pa":String(sample.comparison.totals.line.plateAppearances),"outs":String(sample.comparison.totals.line.pitchingOuts),"rookieSelected":String(selection.results.contains {$0.route == .rookie && $0.selected}),"collegeSelected":String(selection.results.contains {$0.route == .college && $0.selected}),"selectedRoles":selection.results.filter(\.selected).map(\.role).joined(separator:","),"blockedReasons":Set(selection.results.filter {!$0.selected}.flatMap(\.reasons)).sorted().joined(separator:" / ")])
        }
        let a=XCTAttachment(data:try JSONEncoder().encode(results),uniformTypeIdentifier:"public.json");a.name="v37-grown-entry-boundaries.json";a.lifetime = .keepAlways;add(a)
    }
}

extension CareerCalendarTests {
    func testV38ProfessionalPositionSwitchIsOffseasonOnlyAndKeepsFrozenReports() throws {
        let (db,p,s)=try v32Fixture(.batter),c=db.mainContext
        try DevelopmentStore.adopt(player:p,calendar:s,in:c)
        let to:FieldPosition=p.positionRaw == "SS" ? .center:.shortstop
        let profile=try XCTUnwrap(PlayerPositionStore.profile(playerID:p.id,in:c));var positions=try profile.snapshot();positions.skills[to.rawValue]=PositionSkill(mastery:45,xp:20);profile.payload=try JSONEncoder().encode(positions);try c.save()
        let reports=try ScoutingObservationStore.reports(player:p,calendar:s,in:c).map(\.payload),registration=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)).payload
        XCTAssertTrue(try XCTUnwrap(DevelopmentStore.switchReason(player:p,calendar:s,to:to,in:c)).contains("오프시즌"))
        XCTAssertThrowsError(try DevelopmentStore.changePosition(player:p,calendar:s,to:to,date:p.gameDate,revision:s.revision,in:c))
        p.gameDate="2030-10-01";s.actionDate=nil;try c.save()
        XCTAssertNil(try DevelopmentStore.switchReason(player:p,calendar:s,to:to,in:c))
        try DevelopmentStore.changePosition(player:p,calendar:s,to:to,date:p.gameDate,revision:s.revision,in:c)
        XCTAssertEqual(p.positionRaw,to.rawValue);XCTAssertEqual(try profile.snapshot(),positions)
        XCTAssertEqual(try ScoutingObservationStore.reports(player:p,calendar:s,in:c).map(\.payload),reports)
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,registration)
    }
    func testV38GrowthCurveComparisonUsesBothPoliciesAndSeparatesTrainingFromContracts() throws {
        var output:[[String:String]]=[]
        for archetype in PlayerArchetype.allCases {
            let role=archetype.role,roleID=role == .pitcher ? "starter":archetype == .slugger ? "slugger":"onBase"
            for timing in [nil]+DevelopmentTiming.allCases.map(Optional.some) {
                for focused in [false,true] {
                    var values=v37Values(archetype.values),pitches=archetype.values.pitches,round=0,fatigue=24
                    let kinds=TrainingKind.allCases.filter {role == .batter ? [.contact,.power,.discipline,.speed,.defense,.arm,.mental].contains($0):[.velocity,.control,.stuff,.stamina,.mental].contains($0)}
                    let choices=kinds.map {($0.rawValue,$0,false)}+pitches.keys.sorted().map {($0,TrainingKind.pitch,true)}
                    for age in 16...40 {
                        for kind in values.keys {values[kind]=timing == nil ? CareerAgingRules.value(values[kind]!,kind:kind,age:age):DevelopmentRules.aged(values[kind]!,kind:kind,age:age,pitch:false)}
                        for code in pitches.keys {pitches[code]=timing == nil ? CareerAgingRules.value(pitches[code]!,kind:.pitch,age:age,pitch:true):DevelopmentRules.aged(pitches[code]!,kind:.pitch,age:age,pitch:true)}
                        func grown(_ before:Double,pitch:Bool) -> Double {if let timing {return DevelopmentRules.growth(before:before,score:focused ? 90:75,fatigue:fatigue,age:age,pitch:pitch,timing:timing)};return TrainingRules.growth(before:before,score:focused ? 90:75,fatigue:fatigue,age:age,pitch:pitch)}
                        for day in 0..<365 {
                            if (day+1)*180/365 > day*180/365 {
                                let selected:Int
                                if focused {
                                    let h=try XCTUnwrap(v37Grades(values,pitches:pitches,role:role)[roleID])
                                    let deltas=try choices.map {code,kind,pitch -> Double in var v=values,p=pitches;if pitch {p[code]=grown(p[code]!,pitch:true)} else {v[kind]=grown(v[kind]!,pitch:false)};return try XCTUnwrap(v37Grades(v,pitches:p,role:role)[roleID])-h}
                                    selected=try XCTUnwrap(deltas.indices.max {deltas[$0] == deltas[$1] ? $0>$1:deltas[$0]<deltas[$1]})
                                } else {selected=round%choices.count}
                                let (code,kind,pitch)=choices[selected]
                                if pitch {pitches[code]=grown(pitches[code]!,pitch:true)} else {values[kind]=grown(values[kind]!,pitch:false)}
                                round += 1;fatigue=min(100,fatigue+TrainingRules.fatigueCost)
                            } else {fatigue=DailyRecovery.recover(fatigue,by:DailyRecovery.rest)}
                            fatigue=DailyRecovery.recover(fatigue,by:DailyRecovery.sleep)
                        }
                        XCTAssertTrue(values.values.allSatisfy {$0.isFinite && (0...100).contains($0)});XCTAssertTrue(pitches.values.allSatisfy {$0.isFinite && (0...100).contains($0)})
                        output.append(["archetype":archetype.rawValue,"policy":timing?.rawValue ?? "legacy-v1","distribution":focused ? "role-focused":"balanced","age":String(age),"roleH":String(try XCTUnwrap(v37Grades(values,pitches:pitches,role:role)[roleID])),"maximum":String(values.values.max()!),"speed":String(values[.speed]!),"power":String(values[.power]!),"scope":"180 completed sets/year; actual fatigue/rest/growth/aging formulas; no matches, breakthroughs or contract selection"])
                    }
                }
            }
        }
        XCTAssertEqual(output.count,1200)
        let a=XCTAttachment(data:try JSONEncoder().encode(output),uniformTypeIdentifier:"public.json");a.name="v38-growth-policy-comparison.json";a.lifetime = .keepAlways;add(a)
    }
}

extension CareerCalendarTests {
    func testV39GrowthForecastUsesFrozenTimingAgingAndNoFutureBreakthrough() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try collegeProFixture(role,games:false),c=db.mainContext
            let observation=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
            let before=p.lifecycleData,stats=try CareerLifecycleStore.values(player:p,in:c),revision=s.revision
            let balanced=OverseasGrowthPolicy(development:PlayerDevelopment(adopted:p.gameDate,timing:.balanced))
            let late=OverseasGrowthPolicy(development:PlayerDevelopment(adopted:p.gameDate,timing:.late))
            let old=try OverseasGrowthProjection.make(observation:observation),new=try OverseasGrowthProjection.make(observation:observation,policy:balanced)
            XCTAssertNotEqual(new,old);XCTAssertNotEqual(new,try OverseasGrowthProjection.make(observation:observation,policy:late))
            for row in new {XCTAssertLessThanOrEqual(try XCTUnwrap(row.conservative),try XCTUnwrap(row.baseline));XCTAssertLessThanOrEqual(try XCTUnwrap(row.baseline),try XCTUnwrap(row.optimistic))}
            var prepared=balanced.development
            prepared.proofs[TrainingKind.control.rawValue]=[DevelopmentProof(key:CareerTrainingRecord.key(p.id,p.gameDate),date:p.gameDate)]
            XCTAssertEqual(new,try OverseasGrowthProjection.make(observation:observation,policy:OverseasGrowthPolicy(development:prepared)))
            let day=try GameDate(p.gameDate)
            let sources=(0..<8).map {i -> DevelopmentProof in let date=day.adding(days:(i-7)*2).description;return DevelopmentProof(key:CareerTrainingRecord.key(p.id,date),date:date)}
            var active=PlayerDevelopment(adopted:"2026-04-01",timing:.balanced)
            active.windows=[DevelopmentWindow(id:sources.last!.key+"/growth-window-v2",kind:role == .pitcher ? .control:.contact,opened:p.gameDate,expires:day.adding(days:27).description,sources:sources)]
            let boosted=OverseasGrowthPolicy(development:active),roleID=role == .pitcher ? "starter":"onBase",key=role == .pitcher ? "homeControl":"homeContact"
            let normalValues=try balanced.values(observation:observation,roleID:roleID,score:75,fatigue:40)
            let boostedValues=try boosted.values(observation:observation,roleID:roleID,score:75,fatigue:40)
            XCTAssertGreaterThan(try XCTUnwrap(boostedValues.0[key]),try XCTUnwrap(normalValues.0[key]))
            XCTAssertLessThanOrEqual(boostedValues.0[key]!-normalValues.0[key]!,0.6001)
            var bad=balanced;bad.version=99;XCTAssertThrowsError(try bad.values(observation:observation,roleID:observation.grades[0].id,score:75,fatigue:40))
            XCTAssertEqual(p.lifecycleData,before);XCTAssertEqual(try CareerLifecycleStore.values(player:p,in:c),stats);XCTAssertEqual(s.revision,revision);XCTAssertFalse(c.hasChanges)
        }
    }
    func testV39ReportAdoptionRollbackSamePeriodAndDiskReopenKeepOldBytes() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:folder)}
        let url=folder.appendingPathComponent("forecast.store");var id:UUID!,bytes:Data!
        try autoreleasepool {
            let (db,p,s)=try collegeProFixture(.pitcher,games:false,legacyURL:url),c=db.mainContext;id=p.id
            var legacy=try p.lifecycle;legacy.development=nil;p.lifecycleData=try JSONEncoder().encode(legacy);try c.save()
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let old=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c));XCTAssertNil(old.growthPolicy)
            let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys;let oldBytes=try encoder.encode(old)
            try DevelopmentStore.adopt(player:p,calendar:s,in:c)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c,save:{_ in XCTFail("same window")})
            XCTAssertEqual(try encoder.encode(XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c))),oldBytes)
            p.gameDate="2032-12-01";try c.save();let owner=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),original=owner.payload,life=p.lifecycleData,revision=s.revision
            XCTAssertThrowsError(try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:revision,in:c,save:{_ in throw TrainingError.stale}))
            XCTAssertEqual(owner.payload,original);XCTAssertEqual(p.lifecycleData,life);XCTAssertEqual(s.revision,revision)
            try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let report=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c));XCTAssertEqual(report.growthPolicy?.version,2)
            XCTAssertEqual(try encoder.encode(ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasReports!.first!),oldBytes)
            var corrupt=report;corrupt.growthPolicy=nil;XCTAssertThrowsError(try corrupt.validate(playerID:p.id,today:GameDate(p.gameDate)))
            bytes=owner.payload
        }
        let db=try CareerStore.makeContainer(url:url),c=db.mainContext,p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == id}),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == id})
        XCTAssertEqual(try ContractRegistrationStore.row(player:p,in:c)?.payload,bytes)
        let report=try XCTUnwrap(OverseasReportStore.current(player:p,calendar:s,in:c));try report.validate(playerID:p.id,today:GameDate(p.gameDate));XCTAssertEqual(report.growthPolicy?.version,2)
    }
}

extension CareerCalendarTests {
    func testV39AgingAndCareerHorizonApplyWithoutEditingPlayer() throws {
        let (db,p,s)=try fixture(role:.pitcher),c=db.mainContext
        p.gameDate="2037-03-31";p.speed=100
        let abilities=try XCTUnwrap(PlayerAbilityStore.profile(playerID:p.id,in:c));abilities.velocity=100;try c.save()
        let o=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        let policy=OverseasGrowthPolicy(development:PlayerDevelopment(adopted:"2026-04-01",timing:.balanced))
        let result=try policy.values(observation:o,roleID:"starter",score:0,fatigue:100)
        XCTAssertLessThan(try XCTUnwrap(result.0["homeVelocity"]),100);XCTAssertEqual(p.speed,100);XCTAssertEqual(abilities.velocity,100)
        p.gameDate="2051-04-01";try c.save()
        let retired=try ScoutingObservationStore.currentObservation(player:p,calendar:s,in:c)
        let capped=try policy.values(observation:retired,roleID:"starter",score:100,fatigue:0)
        XCTAssertEqual(capped.0["homeVelocity"],100);XCTAssertEqual(capped.1,Dictionary(uniqueKeysWithValues:retired.abilities.pitches.map {($0.id,$0.current)}))
    }
}

extension CareerCalendarTests {
    private func v40Review(_ own:ClubSelectionCandidate,_ rival:ClubSelectionCandidate,date:String,previous:ClubSelectionReview?,neutral:Bool?) throws -> ClubSelectionReview {
        try ClubSelectionReview.make(context:"entry/team/npb-first-team/2030/CF",membershipID:"entry",teamID:"team",level:"npb-first-team",position:"CF",roleID:"field",date:GameDate(date),own:own,rival:rival,previous:previous,neutralPerformance:neutral)
    }
    func testV40MissingSampleNeutralComparisonUnlocksAbilityReturnWithoutChangingRawEvidence() throws {
        let rival=ClubSelectionCandidate(id:"npc",h:90,p:4,readiness:100,evidence:"actual-npc",note:"actual")
        let weak=ClubSelectionCandidate(id:"me",h:20,p:0,readiness:100,evidence:nil,note:"missing")
        let before=try v40Review(weak,rival,date:"2030-04-01",previous:nil,neutral:nil)
        XCTAssertFalse(before.isStarter)
        let strong=ClubSelectionCandidate(id:"me",h:99,p:0,readiness:100,evidence:nil,note:"missing")
        let legacy=try v40Review(strong,rival,date:"2030-04-22",previous:before,neutral:nil)
        let fair=try v40Review(strong,rival,date:"2030-04-22",previous:before,neutral:true)
        XCTAssertFalse(legacy.isStarter);XCTAssertTrue(fair.isStarter);XCTAssertEqual(fair.holdUntil,"2030-05-06")
        XCTAssertEqual(fair.rival,rival);XCTAssertEqual(fair.own,strong);XCTAssertGreaterThanOrEqual(fair.ownScore-fair.rivalScore,5)
        XCTAssertFalse(try v40Review(strong,rival,date:"2030-04-08",previous:before,neutral:true).isStarter)
        let tired=ClubSelectionCandidate(id:"me",h:99,p:0,readiness:50,evidence:nil,note:"missing")
        XCTAssertFalse(try v40Review(tired,rival,date:"2030-04-22",previous:before,neutral:true).isStarter)
        let qualified=ClubSelectionCandidate(id:"me",h:99,p:1,readiness:100,evidence:"official-report",note:"verified")
        XCTAssertThrowsError(try v40Review(qualified,rival,date:"2030-04-22",previous:before,neutral:true))
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        let bytes=try encoder.encode(before);XCTAssertNil(try JSONDecoder().decode(ClubSelectionReview.self,from:bytes).neutralPerformance)
        XCTAssertEqual(try encoder.encode(before),bytes)
    }
    func testV40NeutralPolicyRequiresOverseasAndKeepsDomesticLegacy() throws {
        let me=ClubSelectionCandidate(id:"me",h:80,p:0,readiness:100,evidence:nil,note:"missing"),npc=ClubSelectionCandidate(id:"npc",h:70,p:4,readiness:100,evidence:"actual",note:"actual")
        var value=try v40Review(me,npc,date:"2030-04-01",previous:nil,neutral:true)
        value.neutralPerformance=false;XCTAssertThrowsError(try value.validate(previous:nil))
        value.neutralPerformance=true;value=try v40Review(me,npc,date:"2030-04-01",previous:nil,neutral:true)
        XCTAssertEqual(value.ownScore,75.5);XCTAssertEqual(value.rivalScore,69.5)
        XCTAssertEqual(value.rival.score,79.5)
        let (db,p,s)=try v32Fixture(.batter),c=db.mainContext
        XCTAssertNil(try ClubSelectionStore.projection(player:p,calendar:s,in:c)?.neutralPerformance)
    }
    func testV40ActualOverseasProjectionFreezesAndParentSaveRollsBackBothRoles() throws {
        for role in PlayerRole.allCases {
            let (db,p,s,offer)=try overseasOfferFixture(role),c=db.mainContext
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            p.gameDate=offer.effective;try c.save()
            let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),before=row.payload
            let review=try XCTUnwrap(ClubSelectionStore.projection(player:p,calendar:s,in:c));XCTAssertEqual(review.neutralPerformance,true);XCTAssertNil(review.own.evidence)
            XCTAssertEqual(row.payload,before);XCTAssertFalse(c.hasChanges)
            _=try ClubSelectionStore.capture(player:p,calendar:s,in:c);c.rollback();XCTAssertEqual(row.payload,before)
            _=try ClubSelectionStore.capture(player:p,calendar:s,in:c);try c.save();let saved=row.payload
            p.fatigue=100;try c.save();XCTAssertEqual(try ClubSelectionStore.projection(player:p,calendar:s,in:c),review);XCTAssertEqual(row.payload,saved)
            let encoded=try JSONEncoder().encode(review),decoded=try JSONDecoder().decode(ClubSelectionReview.self,from:encoded);XCTAssertEqual(decoded,review)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let match=try CareerMatchStore.start(player:p,state:s,in:c);XCTAssertEqual(try match.snapshot().clubSelection?.review,review)
            try CareerMatchStore.advance(player:p,state:s,record:match,revision:match.revision,input:.automatic,in:c)
            let final=match.payload,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:match,revision:match.revision,input:.automatic,in:c));XCTAssertEqual(match.payload,final);XCTAssertEqual(p.fatigue,fatigue)
        }
    }
}

extension CareerCalendarTests {
    func testV54PreparationDistinguishesAgeRegistrationAndPendingWithoutEligibilityAwards() throws {
        let today=try GameDate("2030-04-01"),adult=try GameDate("2030-04-01")
        let young=ContractPreparationGuide.entry(age:19,adultDate:adult,member:nil,hasProfessionalHistory:false,pending:false)
        XCTAssertTrue(young.title.contains("심사 전"));XCTAssertTrue(young.timing.contains("2030-04-01"))
        let adultGuide=ContractPreparationGuide.entry(age:20,adultDate:adult,member:nil,hasProfessionalHistory:false,pending:false)
        XCTAssertTrue(adultGuide.title.contains("나이 조건"));XCTAssertTrue(adultGuide.action.contains("입단 확정은 아닙니다"))
        let retiredRoute=ContractPreparationGuide.entry(age:24,adultDate:adult,member:nil,hasProfessionalHistory:false,pending:false)
        XCTAssertTrue(retiredRoute.title.contains("나이 종료"))
        let retry=ContractPreparationGuide.entry(age:24,adultDate:adult,member:nil,hasProfessionalHistory:true,pending:false)
        XCTAssertTrue(retry.title.contains("재도전"))
        let pending=ContractPreparationGuide.entry(age:20,adultDate:adult,member:nil,hasProfessionalHistory:false,pending:true)
        XCTAssertTrue(pending.title.contains("예약"))
        XCTAssertEqual(ContractEvaluationWindow.nextStart(after:today,months:[4,7])?.description,"2030-07-01")
        XCTAssertEqual(ContractEvaluationWindow.nextStart(after:try GameDate("2030-11-14"),months:[11])?.description,"2031-11-01")
        XCTAssertNil(ContractEvaluationWindow.nextStart(after:today,months:[5]))
    }
    func testV54SelectionReasonsPreserveUnknownAndSeparatePreparationFromMarket() {
        let raw=["기량 여유 F -1.0 · 기준0 필요","동일 환경 대학 공식 성적40타석/15이닝 필요","연간 모집 자리 충원 완료","예산 부족 · 필요200/잔여0지수","후보 경쟁 탈락 · F 내림차순/고정 ID 순","기존 미분류 사유 보존"]
        let groups=ContractSelectionReasons(raw)
        XCTAssertEqual(groups.preparation,Array(raw.prefix(2)));XCTAssertEqual(groups.market,Array(raw[2...4]))
        XCTAssertEqual(groups.other,[raw[5]])
        XCTAssertEqual(Set(groups.preparation+groups.market+groups.other),Set(raw))
        let criterion=ContractSelectionReasons(["국내 역할/고정 후보 경쟁 기준 미달 · F 0 필요"])
        XCTAssertEqual(criterion.preparation.count,1);XCTAssertTrue(criterion.market.isEmpty)
    }
    func testV54CollegeReservationReadOnlyThenEffectiveDoesNotRewriteHistoryBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try collegeProFixture(role),c=store.mainContext
            let offer=try collegeProOffer(p,s,c),before=try XCTUnwrap(s.registration(for:p))
            try ContractRegistrationStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
            let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),raw=row.payload,revision=s.revision,fatigue=p.fatigue
            let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            let reserved=try ContractRegistrationPresentation(owner:owner,on:GameDate(p.gameDate))
            XCTAssertTrue(reserved.current.contains(before.name));XCTAssertFalse(reserved.reserved.contains("없음"))
            XCTAssertTrue(reserved.effective.contains(offer.collegeEntry!.effectiveDate))
            let effective=try ContractRegistrationPresentation(owner:owner,on:GameDate(offer.collegeEntry!.effectiveDate))
            XCTAssertTrue(effective.current.contains(offer.name));XCTAssertTrue(effective.reserved.contains("없음"))
            XCTAssertEqual(row.payload,raw);XCTAssertEqual(s.revision,revision);XCTAssertEqual(p.fatigue,fatigue);XCTAssertFalse(c.hasChanges)
        }
    }
    func testV54OverseasRenewalPresentationKeepsAffiliationSeparateFromEconomicEffectiveDate() throws {
        let (store,p,s,_)=try overseasRenewalFixture(.pitcher,route:.npbFirstTeam,fundedIncumbent:true),c=store.mainContext
        try OverseasContractStore.evaluateRenewal(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),offer=try XCTUnwrap(owner.overseasCareer?.renewalReviews?.last?.offer)
        try OverseasContractStore.decideRenewal(player:p,calendar:s,offerID:offer.id,accept:true,date:p.gameDate,revision:s.revision,in:c)
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),raw=row.payload
        let value=try ContractRegistrationPresentation(owner:ContractRegistrationStore.journal(player:p,calendar:s,in:c),on:GameDate(p.gameDate))
        XCTAssertTrue(value.reserved.contains("경제 조건 갱신"));XCTAssertTrue(value.effective.contains(offer.effective));XCTAssertTrue(value.effective.contains("소속/권리 유지"))
        XCTAssertEqual(raw,row.payload);XCTAssertFalse(c.hasChanges)
    }
    func testV54CertificationResumeReadDoesNotStartAdvanceOrPayAgainBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store,p,s)=try certificationFixture(role),c=store.mainContext
            XCTAssertNil(try CertificationStore.resumable(player:p,calendar:s,in:c));XCTAssertFalse(c.hasChanges)
            let row=try CertificationStore.start(player:p,calendar:s,in:c)
            try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c)
            let raw=row.payload,revision=s.revision,date=p.gameDate,fatigue=p.fatigue,action=s.actionDate
            for _ in 0..<2 {XCTAssertEqual(try CertificationStore.resumable(player:p,calendar:s,in:c)?.payload,raw)}
            XCTAssertEqual(s.revision,revision);XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.actionDate,action);XCTAssertFalse(c.hasChanges)
            while !row.completed {try CertificationStore.advance(player:p,calendar:s,row:row,revision:row.revision,in:c)}
            let completed=row.payload,completedFatigue=p.fatigue,completedRevision=s.revision
            XCTAssertEqual(try CertificationStore.resumable(player:p,calendar:s,in:c)?.payload,completed)
            XCTAssertEqual(p.fatigue,completedFatigue);XCTAssertEqual(s.revision,completedRevision);XCTAssertFalse(c.hasChanges)
        }
    }
    func testV54FAGuideUsesExistingDeclarationRulesAndKeepsUnverifiedDistinctFromZero() throws {
        let (store,p,s)=try faFixture(.pitcher,route:.mlbFirstTeam),c=store.mainContext
        let owner=try ContractRegistrationStore.journal(player:p,calendar:s,in:c),member=try XCTUnwrap(s.registration(for:p)),date=try GameDate(p.gameDate)
        let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),raw=row.payload
        let valid=FAQualificationPresentation(member:member,service:owner.overseasCareer?.faService,on:date)
        XCTAssertTrue(valid.canDeclare);XCTAssertTrue(valid.timing.contains("6/6"))
        let unknown=FAQualificationPresentation(member:member,service:nil,on:date)
        XCTAssertFalse(unknown.canDeclare);XCTAssertTrue(unknown.title.contains("미확인"));XCTAssertFalse(unknown.timing.contains("0/6"))
        let zero=FAQualificationPresentation(member:member,service:[],on:date)
        XCTAssertFalse(zero.canDeclare);XCTAssertTrue(zero.timing.contains("0/6"))
        let offWindow=FAQualificationPresentation(member:member,service:owner.overseasCareer?.faService,on:try GameDate("\(date.year)-10-31"))
        XCTAssertFalse(offWindow.canDeclare);XCTAssertEqual(row.payload,raw);XCTAssertFalse(c.hasChanges)
    }
    func testV54MarketOrderPrioritizesLiveDeadlineThenPendingWithoutCurrencyRanking() {
        let items=[("수락 · 발효 대기","2030-04-02","pending",999),("만료","2030-04-01","old",500),("검토 가능","2030-04-07","late",999),("검토 가능","2030-04-03","soon",10)]
        let sorted=items.sorted {ContractMarketOrder.precedes(status:$0.0,expires:$0.1,id:$0.2,otherStatus:$1.0,otherExpires:$1.1,otherID:$1.2)}
        XCTAssertEqual(sorted.map {$0.2},["soon","late","pending","old"])
    }
}

extension CareerCalendarTests {
    func testV54OldPendingGuidanceRemainsFrozenWithoutReissuingOffers() throws {
        let (store,p,s)=try evaluationFixture(date:"2030-04-01",role:.batter),c=store.mainContext
        _ = try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c);try c.save()
        let row=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:c).first)
        var object=try XCTUnwrap(JSONSerialization.jsonObject(with:row.payload) as? [String:Any])
        object["pending"]=["실제 제의 발행·수락/등록·성인 소속/일정 전환은 후속입니다."]
        row.payload=try JSONSerialization.data(withJSONObject:object);try c.save()
        let raw=row.payload,offers=try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload)
        XCTAssertTrue(try row.snapshot(player:p,calendar:s).pending[0].contains("후속"))
        XCTAssertFalse(try ContractEvaluationStore.captureIfDue(player:p,calendar:s,in:c))
        XCTAssertEqual(row.payload,raw);XCTAssertEqual(try ContractOfferStore.records(player:p,calendar:s,in:c).map(\.payload),offers)
        XCTAssertFalse(c.hasChanges)
    }
}

extension CareerCalendarTests {
    func testV55ProjectRecommendationUsesSavedCountersAndNeverCreatesProgressBothRoles() throws {
        for role in PlayerRole.allCases {
            let (db,p,s)=try goalSpecialFixture(role),c=db.mainContext
            try OverseasContractStore.startProject(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
            let row=try XCTUnwrap(ContractRegistrationStore.row(player:p,in:c)),raw=row.payload
            let project=try XCTUnwrap(ContractRegistrationStore.journal(player:p,calendar:s,in:c).developmentProjects?.last)
            let progress=try CareerProjectStore.progress(project,player:p,on:p.gameDate,in:c)
            let date=p.gameDate,fatigue=p.fatigue,revision=s.revision
            XCTAssertEqual(CareerProjectNextAction.make(project:project,progress:progress,on:date,actionUsed:false),.training)
            XCTAssertEqual(CareerProjectNextAction.make(project:project,progress:progress,on:date,actionUsed:true),.nextDay)
            XCTAssertEqual(CareerProjectNextAction.make(project:project,progress:progress,on:try GameDate(project.end).adding(days:1).description,actionUsed:false),.report)
            let required=project.requiredSample
            var remaining=CareerProjectProgress(matchKeys:[],trainingKeys:(0..<3).map(String.init),qualitySessions:2,sample:0,growth:0,requiredSample:required)
            remaining.task=CareerProjectTaskProgress(metric:.position,value:0,goal:2,keys:[],trainingGoal:3,qualityGoal:2)
            XCTAssertEqual(CareerProjectNextAction.make(project:project,progress:remaining,on:date,actionUsed:false),.position)
            remaining.task=CareerProjectTaskProgress(metric:.position,value:2,goal:2,keys:[],trainingGoal:3,qualityGoal:2)
            XCTAssertEqual(CareerProjectNextAction.make(project:project,progress:remaining,on:date,actionUsed:false),required>0 ? .officialGame:.report)
            let complete=CareerProjectProgress(matchKeys:[],trainingKeys:(0..<3).map(String.init),qualitySessions:2,sample:required,growth:0,requiredSample:required)
            XCTAssertEqual(CareerProjectNextAction.make(project:project,progress:complete,on:date,actionUsed:true),.report)
            XCTAssertEqual(row.payload,raw);XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision);XCTAssertFalse(c.hasChanges)
        }
    }
    func testV55PlanFocusPreservesAllExistingThresholdsAndOutcomeBytes() throws {
        for role in PlayerRole.allCases {
            var match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? "SS":"P",values:PlayerArchetype.initial(for:role).values,seed:101,home:true,tracked:true)
            let roster=MatchNPCFielders.make(year:2030,competition:"highschool",homeID:"home",awayID:"away")
            for choice in MatchPlanChoice.choices(role.rawValue) {
                match.preparation=MatchPreparation(version:1,fixtureID:"focus",choice:choice,analysis:MatchOppositionAnalysis.make(roster:roster,isHome:true))
                match.completed=true;match.line.plateAppearances=3;match.line.pitchingOuts=18
                let before=try JSONEncoder().encode(match),outcome=try XCTUnwrap(MatchPlanOutcome.make(match:match))
                XCTAssertFalse(choice.primaryMeasure.isEmpty);XCTAssertTrue(choice.criteria.contains(choice.primaryMeasure))
                XCTAssertFalse(choice.primaryMeasure.contains(" / "));XCTAssertEqual(outcome.checks.count,2)
                let after=try JSONEncoder().encode(match)
                XCTAssertEqual(try JSONSerialization.jsonObject(with:before) as? NSDictionary,try JSONSerialization.jsonObject(with:after) as? NSDictionary)
            }
        }
    }
}


extension CareerCalendarTests {
    func testV68LobbyRoutesKeepExistingStatePriority() throws {
        let fixture = SeasonFixture(number: 1, date: try GameDate("2026-04-01"), homeID: "a", awayID: "b")
        func action(_ available: Bool = true, _ training: Bool = false, _ season: Bool = false,
                    _ today: SeasonFixture? = nil, _ saved: CalendarSavedMatch = .none, _ title: String = "오늘") -> GameLobbyAction {
            GameLobbyAction.resolve(scheduleAvailable: available, trainingPending: training, seasonComplete: season, fixture: today, saved: saved, entry: title)
        }
        XCTAssertEqual(action(false, true, true), .unavailable)
        XCTAssertEqual(action(true, true, false, fixture), .training)
        XCTAssertEqual(action(), .schedule)
        XCTAssertEqual(action(true, false, false, fixture, .none, "오늘 경기 준비"), .game("오늘 경기 준비"))
        XCTAssertEqual(action(true, false, true, fixture, .playing(true), "경기 이어하기"), .game("경기 이어하기"))
        XCTAssertEqual(action(true, false, false, fixture, .completed(true), "경기 결과 보기"), .schedule)
        XCTAssertEqual(action(true, false, false, fixture, .completed(false), "팀 경기 결과"), .schedule)
        XCTAssertEqual(action(true, false, false, fixture, .invalid, "경기 기록 확인"), .game("경기 기록 확인"))
        XCTAssertEqual(action(true, false, true), .season)
    }
}

extension CareerCalendarTests {
    @MainActor func testV69RestFramesReuseMatchArtAndPersonalizeUniform() throws {
        let base = RestPlayerArt.frames(appearance: PlayerAppearance(), number: 12)
        var changed = PlayerAppearance(); changed.kit = 2; changed.skin = 2; changed.hair = 3
        let alternate = RestPlayerArt.frames(appearance: changed, number: 44)
        XCTAssertEqual(base.count, RestPlayerPose.allCases.count)
        XCTAssertEqual(alternate.count, base.count)
        for i in base.indices {
            XCTAssertEqual(base[i].size, CGSize(width: 160, height: 170))
            XCTAssertNotEqual(base[i].pngData(), alternate[i].pngData())
            let attachment = XCTAttachment(image: base[i]); attachment.name = "v69-rest-pose-\(i)"; attachment.lifetime = .keepAlways; add(attachment)
        }
        XCTAssertNotEqual(base[RestPlayerPose.standing.rawValue].pngData(), base[RestPlayerPose.seated.rawValue].pngData())
        XCTAssertNotEqual(base[RestPlayerPose.seated.rawValue].pngData(), base[RestPlayerPose.drink.rawValue].pngData())
    }
}

extension CareerCalendarTests {
    func testV147ExpandedScheduleBalancesDivisionsAndPreservesPersonalRotation() throws {
        for eastCount in [7, 8] {
            let east = (0..<eastCount).map { "east-\($0)" }
            let west = (0..<(15 - eastCount)).map { "west-\($0)" }
            let fixtures = try SeasonSchedule.expandedFixtures(year: 2036, east: east, west: west)
            XCTAssertEqual(fixtures, try SeasonSchedule.expandedFixtures(year: 2036, east: east, west: west))
            XCTAssertEqual(fixtures.count, 225)
            XCTAssertEqual(Set(fixtures.map(\.id)).count, 225)
            XCTAssertEqual(fixtures.first?.date.description, "2036-04-01")
            XCTAssertEqual(fixtures.last?.date.description, "2036-09-22")
            let days = Dictionary(grouping: fixtures, by: \.date)
            XCTAssertEqual(days.count, 35)
            for games in days.values {
                let playing = games.flatMap { [$0.homeID, $0.awayID] }
                XCTAssertEqual(Set(playing).count, playing.count)
            }
            for division in [east, west] {
                for team in division {
                    let own = fixtures.filter { $0.includes(team) }.map { $0.forTeam(team) }
                    XCTAssertEqual(own.map(\.number), Array(1...30))
                    XCTAssertEqual(own.filter { $0.homeID == team }.count, 15)
                    XCTAssertEqual(own.filter { $0.awayID == team }.count, 15)
                    XCTAssertEqual(own.filter { $0.isAppearance(for: .pitcher) }.map(\.number), [1, 6, 11, 16, 21, 26])
                    let cross = own.filter { !division.contains($0.opponent(of: team)) }
                    XCTAssertEqual(cross.count, 15 - division.count)
                    XCTAssertEqual(Set(cross.map { $0.opponent(of: team) }).count, cross.count)
                }
            }
        }
        XCTAssertThrowsError(try SeasonSchedule.expandedFixtures(year: 2036, east: ["same"], west: ["same"]))
    }

    func testV147ExpandedStandingsAndSeasonCompletionUseAllFifteenTeams() throws {
        let east = (0..<8).map { "east-\($0)" }, west = (0..<7).map { "west-\($0)" }
        let fixtures = try SeasonSchedule.expandedFixtures(year: 2036, east: east, west: west)
        let origin = try GameDate("2026-04-01")
        let date = try GameDate("2036-09-22")
        let opening = try AnnualLeague.make(playerID: UUID(), schoolIDs: east + west, origin: origin,
            startAge: 16, today: date, year: 2036, official: [], competitionFixtures: fixtures)
        XCTAssertTrue(opening.hasFullSchedule)
        XCTAssertFalse(opening.isComplete)
        let draws = fixtures.map { LeagueOfficialResult(fixtureID: $0.id, homeScore: 2, awayScore: 2) }
        let completed = try AnnualLeague.make(playerID: UUID(), schoolIDs: east + west, origin: origin,
            startAge: 16, today: date.adding(days: 1), year: 2036, official: draws, competitionFixtures: fixtures)
        XCTAssertTrue(completed.isComplete)
        XCTAssertEqual(completed.results.count, 225)
        XCTAssertEqual(completed.displayStandings(for: Set(east)).map(\.rank), Array(repeating: 1, count: 8))
        XCTAssertEqual(completed.displayStandings(for: Set(west)).map(\.rank), Array(repeating: 1, count: 7))
        let off = try OffseasonPlan.make(summary: CareerSeasonSummary(league: completed, totals: PersonalSeasonTotals()),
            origin: origin, startAge: 16, today: date.adding(days: 1))
        XCTAssertEqual(off.target.description, "2037-04-01")
    }

    func testV147OverseasCutoffUsesOnlyCommittedDateAdvanceAndNextApril() throws {
        let (store, player, state) = try fixture(date: "2026-04-02")
        let context = store.mainContext
        let current = try state.fixtures(for: player, year: 2026)
        XCTAssertNil(try state.overseasExpansionYear)
        try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
        XCTAssertNil(try state.overseasExpansionYear)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision,
            in: context, save: { _ in throw CalendarError.staleState }))
        XCTAssertNil(try state.overseasExpansionYear)
        XCTAssertEqual(player.gameDate, "2026-04-02")
        try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context)
        XCTAssertEqual(try state.overseasExpansionYear, 2027)
        XCTAssertEqual(try state.fixtures(for: player, year: 2026), current)
        try state.adoptOverseasExpansion(after: GameDate("2037-05-01"))
        XCTAssertEqual(try state.overseasExpansionYear, 2027)
        let (otherStore, other, old) = try fixture(date: "2028-03-31")
        try withExtendedLifetime(otherStore) {
            try old.adoptOverseasExpansion(after: GameDate(other.gameDate))
            XCTAssertEqual(try old.overseasExpansionYear, 2028)
            old.rulesVersion = "career-core-v1+overseas-v147:02028"
            XCTAssertThrowsError(try old.overseasExpansionYear)
        }
    }

    func testV147LegacyOverseasSeasonAndNewVenueGameSurviveDiskReopen() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("career.store")
        let savedPlayerID: UUID, legacyYear: Int, legacyFixtures: [SeasonFixture], oldFixture: SeasonFixture, legacyPayload: Data
        do {
            let (store, player, state) = try proCareerFixture(.batter, seasons: 1, rating: 99, legacyURL: url, legacyVersion: 15)
            let context = store.mainContext
            let offer = try XCTUnwrap(professionalOffers(player, state, context).first)
            try OverseasContractStore.decide(player: player, calendar: state, offerID: offer.id, accept: true,
                date: player.gameDate, revision: state.revision, in: context)
            player.gameDate = offer.effective
            try context.save()
            savedPlayerID = player.id
            legacyYear = try GameDate(offer.effective).year
            let legacy = try state.competition(for: player, year: legacyYear)
            XCTAssertEqual(legacy.teamIDs.count, 6)
            XCTAssertEqual(legacy.fixtures.count, 90)
            legacyFixtures = legacy.fixtures
            try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
            oldFixture = try CareerMatchStore.today(player: player, state: state)
            let match = try CareerMatchStore.start(player: player, state: state, in: context)
            let pendingPayload = match.payload
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context)) {
                XCTAssertEqual($0 as? CalendarError, .fixturePending)
            }
            XCTAssertNil(try state.overseasExpansionYear)
            XCTAssertEqual(try CareerMatchStore.start(player: player, state: state, in: context).payload, pendingPayload)
            try CareerMatchStore.advance(player: player, state: state, record: match, revision: match.revision, input: .automatic, in: context)
            legacyPayload = match.payload
            try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context)
            XCTAssertEqual(try state.overseasExpansionYear, legacyYear + 1)
        }
        let store = try CareerStore.makeContainer(url: url), context = store.mainContext
        let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == savedPlayerID })
        let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == savedPlayerID })
        XCTAssertEqual(try state.overseasExpansionYear, legacyYear + 1)
        XCTAssertEqual(try state.competition(for: player, year: legacyYear).fixtures, legacyFixtures)
        XCTAssertEqual(try CareerMatchStore.record(player: player, fixture: oldFixture, in: context)?.payload, legacyPayload)
        XCTAssertEqual(try AnnualLeagueStore.load(player: player, state: state, year: legacyYear, in: context).standings.count, 6)
        let expanded = try state.competition(for: player, year: legacyYear + 1)
        XCTAssertEqual(expanded.teamIDs.count, 15)
        XCTAssertEqual(expanded.fixtures.count, 225)
        let newTeamIDs = Set(CareerTeamDirectory.japaneseExpandedFirstIDs.dropFirst(10))
        let newVenue = try XCTUnwrap(try state.fixtures(for: player, year: legacyYear + 1).first { newTeamIDs.contains($0.homeID) })
        player.gameDate = newVenue.date.description
        try context.save()
        try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
        let match = try CareerMatchStore.start(player: player, state: state, in: context)
        XCTAssertEqual(match.fixtureID, newVenue.id)
        XCTAssertEqual(try match.snapshot().npcFielders?.home.teamID, newVenue.homeID)
        try CareerMatchStore.advance(player: player, state: state, record: match, revision: match.revision, input: .automatic, in: context)
        let completedPayload = match.payload
        XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: match, revision: match.revision,
            input: .automatic, in: context))
        XCTAssertEqual(match.payload, completedPayload)
        XCTAssertEqual(try CareerMatchStore.record(player: player, fixture: oldFixture, in: context)?.payload, legacyPayload)
    }
}

extension CareerCalendarTests {
    func testV151CurrentUniformCollegeProBoundaryKeepsSeasonAndFrozenBytesBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store, player, state) = try collegeProFixture(role), context = store.mainContext
            let offer = try collegeProOffer(player, state, context)
            try ContractRegistrationStore.decide(player: player, calendar: state, offerID: offer.id, accept: true,
                date: player.gameDate, revision: state.revision, in: context)
            try setCurrentAffiliationCreationLook(player, in: context)
            let march = try GameDate("2033-03-31"), april = try GameDate("2033-04-01")
            let college = try XCTUnwrap(state.registration(for: player, on: march))
            let professional = try XCTUnwrap(state.registration(for: player, on: april))
            XCTAssertEqual(college.route, .college); XCTAssertEqual(professional.route, .rookie)
            XCTAssertNotEqual(college.teamID, professional.teamID)
            let original = try currentAffiliationFrozenBytes(player: player, state: state, in: context)
            let oldFixtures = try state.fixtures(for: player, year: 2032)
            let newFixtures = try state.fixtures(for: player, year: 2033)
            XCTAssertFalse(oldFixtures.isEmpty); XCTAssertFalse(newFixtures.isEmpty)
            let originalDate = player.gameDate
            let collegeLook = try state.presentationAppearance(for: player, on: march)
            let professionalLook = try state.presentationAppearance(for: player, on: april)
            XCTAssertEqual(collegeLook.uniformTeamID, college.teamID)
            XCTAssertEqual(professionalLook.uniformTeamID, professional.teamID)
            // The same year has a fixed professional schedule, even while the player is still in college in March.
            XCTAssertEqual(try state.teamID(for: player, on: march), professional.teamID)
            XCTAssertEqual(try state.teamID(for: player, on: april), professional.teamID)
            for (date, team) in [(march, college.teamID), (april, professional.teamID)] {
                XCTAssertEqual(try state.displayTeamID(for: player, on: date), team)
            }
            XCTAssertEqual(player.gameDate, originalDate, "Reading a training or preview date must not advance the player")
            XCTAssertEqual(try currentAffiliationFrozenBytes(player: player, state: state, in: context), original)
            for (date, team) in [(march, college.teamID), (april, professional.teamID)] {
                player.gameDate = date.description; try context.save()
                let before = try currentAffiliationFrozenBytes(player: player, state: state, in: context)
                XCTAssertEqual(try state.registration(for: player)?.teamID, team)
                XCTAssertEqual(try state.displayTeamID(for: player, on: GameDate(player.gameDate)), team)
                _ = try state.presentationAppearance(for: player, on: GameDate(player.gameDate))
                XCTAssertEqual(try currentAffiliationFrozenBytes(player: player, state: state, in: context), before)
                XCTAssertFalse(context.hasChanges)
            }
            XCTAssertEqual(try state.fixtures(for: player, year: 2032), oldFixtures)
            XCTAssertEqual(try state.fixtures(for: player, year: 2033), newFixtures)
            XCTAssertEqual(try currentAffiliationFrozenBytes(player: player, state: state, in: context), original)
            let collegeImage = try XCTUnwrap(CreationAvatarRaster.image(collegeLook, role: role, number: player.jerseyNumber,
                cap: true, mode: .portrait))
            let professionalImage = try XCTUnwrap(CreationAvatarRaster.image(professionalLook, role: role, number: player.jerseyNumber,
                cap: true, mode: .portrait))
            XCTAssertNotEqual(collegeImage.pngData(), professionalImage.pngData())
            for (label, image) in [("college-0331", collegeImage), ("professional-0401", professionalImage)] {
                let attachment = XCTAttachment(image: image)
                attachment.name = "V151-current-uniform-" + role.rawValue + "-" + label
                attachment.lifetime = .keepAlways; add(attachment)
            }
        }
    }

    func testV151CurrentUniformReleaseDayKeepsHistoricalSeasonBothRoles() throws {
        for role in PlayerRole.allCases {
            let (store, player, state, key) = try releaseFixture(role, legacyVersion: 15), context = store.mainContext
            try setCurrentAffiliationCreationLook(player, in: context)
            let team = try XCTUnwrap(state.registration(for: player)?.teamID)
            let previousFixtures = try state.fixtures(for: player, year: 2035)
            player.gameDate = "2035-11-15"; try context.save()
            try ContractRegistrationStore.release(player: player, calendar: state, evaluationKey: key,
                date: player.gameDate, revision: state.revision, in: context)
            let original = try currentAffiliationFrozenBytes(player: player, state: state, in: context)
            let priorDay = try GameDate("2035-11-14")
            XCTAssertEqual(try state.registration(for: player, on: priorDay)?.teamID, team)
            XCTAssertEqual(try state.displayTeamID(for: player, on: priorDay), team)
            let previousLook = try state.presentationAppearance(for: player, on: priorDay)
            XCTAssertEqual(previousLook.uniformTeamID, team)
            for date in [try GameDate("2035-11-15"), try GameDate("2035-11-16")] {
                XCTAssertNil(try state.registration(for: player, on: date))
                XCTAssertNil(try state.displayTeamID(for: player, on: date))
                let look = try state.presentationAppearance(for: player, on: date)
                XCTAssertNil(look.uniformTeamID); XCTAssertNil(look.schoolKitID); XCTAssertNil(look.uniformStyle)
                XCTAssertEqual(look.kit, player.kit)
                XCTAssertEqual(look.uniformColor, PlayerAppearance.kitColors[player.kit])
                XCTAssertEqual(try state.teamID(for: player, on: date), team)
            }
            XCTAssertEqual(try state.fixtures(for: player, year: 2035), previousFixtures)
            XCTAssertEqual(try currentAffiliationFrozenBytes(player: player, state: state, in: context), original)
            XCTAssertEqual(player.gameDate, "2035-11-15"); XCTAssertFalse(context.hasChanges)
            let personalLook = try state.presentationAppearance(for: player, on: GameDate("2035-11-16"))
            let teamImage = try XCTUnwrap(CreationAvatarRaster.image(previousLook, role: role, number: player.jerseyNumber,
                cap: true, mode: .portrait))
            let personalImage = try XCTUnwrap(CreationAvatarRaster.image(personalLook, role: role, number: player.jerseyNumber,
                cap: true, mode: .portrait))
            XCTAssertNotEqual(teamImage.pngData(), personalImage.pngData())
            for (label, image) in [("before-release", teamImage), ("unaffiliated", personalImage)] {
                let attachment = XCTAttachment(image: image)
                attachment.name = "V151-current-uniform-" + role.rawValue + "-" + label
                attachment.lifetime = .keepAlways; add(attachment)
            }
        }
    }

    func testV151CurrentUniformUnaffiliatedKeepsCreationLookAndExplicitOverride() throws {
        for role in PlayerRole.allCases {
            let (store, player, state) = try fixture(date: "2030-04-01", role: role), context = store.mainContext
            try setCurrentAffiliationCreationLook(player, in: context)
            let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
            let originalAppearance = player.appearance, encoded = try encoder.encode(originalAppearance)
            let frozen = try currentAffiliationFrozenBytes(player: player, state: state, in: context)
            XCTAssertEqual(originalAppearance.schoolKitID, player.schoolID)
            XCTAssertNotNil(originalAppearance.wearing(teamID: nil).uniformStyle, "Legacy nil still falls back to the creation school kit")
            let schoolDate = try GameDate("2026-04-01"), adultDate = try GameDate(player.gameDate)
            XCTAssertEqual(try state.displayTeamID(for: player, on: schoolDate), player.schoolID)
            XCTAssertEqual(try state.presentationAppearance(for: player, on: schoolDate).uniformTeamID, player.schoolID)
            XCTAssertNil(try state.displayTeamID(for: player, on: adultDate))
            let personal = try state.presentationAppearance(for: player, on: adultDate)
            XCTAssertNil(personal.uniformTeamID); XCTAssertNil(personal.schoolKitID); XCTAssertNil(personal.uniformStyle)
            XCTAssertEqual(personal.uniformColor, PlayerAppearance.kitColors[originalAppearance.kit])
            XCTAssertEqual(personal.skin, originalAppearance.skin); XCTAssertEqual(personal.hair, originalAppearance.hair)
            XCTAssertEqual(personal.eyeIndex, originalAppearance.eyeIndex); XCTAssertEqual(personal.browIndex, originalAppearance.browIndex)
            let override = try state.presentationAppearance(for: player, on: adultDate, uniformTeamID: "pro-harbors")
            XCTAssertEqual(override.uniformTeamID, "pro-harbors"); XCTAssertNotNil(override.uniformStyle)
            XCTAssertEqual(try encoder.encode(player.appearance), encoded)
            XCTAssertEqual(try currentAffiliationFrozenBytes(player: player, state: state, in: context), frozen)
            XCTAssertEqual(player.gameDate, "2030-04-01"); XCTAssertFalse(context.hasChanges)
        }
    }

    func testV151CurrentUniformBoundariesSurviveDiskReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("current-affiliation-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for released in [false, true] {
            let url = directory.appendingPathComponent(released ? "released-batter.store" : "college-pitcher.store")
            var playerID: UUID!, expected: [String: [Data]] = [:], fixtureIDs: [String] = [], previousTeam = "", nextTeam: String?
            do {
                let store: ModelContainer, player: CareerPlayer, state: CareerCalendarState
                if released {
                    let fixture = try releaseFixture(.batter, games: false, url: url, legacyVersion: 15)
                    (store, player, state) = (fixture.0, fixture.1, fixture.2)
                    previousTeam = try XCTUnwrap(state.registration(for: player)?.teamID)
                    player.gameDate = "2035-11-15"; try store.mainContext.save()
                    try ContractRegistrationStore.release(player: player, calendar: state, evaluationKey: fixture.3,
                        date: player.gameDate, revision: state.revision, in: store.mainContext)
                } else {
                    (store, player, state) = try collegeProFixture(.pitcher, legacyURL: url)
                    let context = store.mainContext, offer = try collegeProOffer(player, state, context)
                    try ContractRegistrationStore.decide(player: player, calendar: state, offerID: offer.id, accept: true,
                        date: player.gameDate, revision: state.revision, in: context)
                    previousTeam = try XCTUnwrap(state.registration(for: player, on: GameDate("2033-03-31"))?.teamID)
                    nextTeam = try XCTUnwrap(state.registration(for: player, on: GameDate("2033-04-01"))?.teamID)
                    player.gameDate = "2033-03-31"; try context.save()
                }
                try setCurrentAffiliationCreationLook(player, in: store.mainContext)
                playerID = player.id
                expected = try currentAffiliationFrozenBytes(player: player, state: state, in: store.mainContext)
                fixtureIDs = try state.fixtures(for: player, year: released ? 2035 : 2033).map(\.id)
            }
            let reopened = try CareerStore.makeContainer(url: url), context = reopened.mainContext
            let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == playerID })
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == playerID })
            let date = try GameDate(player.gameDate)
            XCTAssertEqual(try state.displayTeamID(for: player, on: date), released ? nil : previousTeam)
            let later = try GameDate(released ? "2035-11-16" : "2033-04-01")
            XCTAssertEqual(try state.displayTeamID(for: player, on: later), nextTeam)
            XCTAssertEqual(try state.presentationAppearance(for: player, on: later).uniformTeamID, nextTeam)
            XCTAssertEqual(try state.teamID(for: player, on: date), released ? previousTeam : nextTeam)
            XCTAssertEqual(try state.fixtures(for: player, year: released ? 2035 : 2033).map(\.id), fixtureIDs)
            XCTAssertEqual(try currentAffiliationFrozenBytes(player: player, state: state, in: context), expected)
            XCTAssertFalse(context.hasChanges)
        }
    }

    private func setCurrentAffiliationCreationLook(_ player: CareerPlayer, in context: ModelContext) throws {
        var lifecycle = try player.lifecycle
        lifecycle.creationLook = PlayerCreationLook(eye: 1, brow: 2, schoolKitID: player.schoolID)
        player.lifecycleData = try JSONEncoder().encode(lifecycle); player.kit = 4
        try context.save()
    }

    private func currentAffiliationFrozenBytes(player: CareerPlayer, state: CareerCalendarState,
                                               in context: ModelContext) throws -> [String: [Data]] {
        func sorted(_ payloads: [Data]) -> [Data] { payloads.sorted { $0.lexicographicallyPrecedes($1) } }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return [
            "matches": sorted(try context.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.payload)),
            "reports": sorted(try context.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload)),
            "evaluations": sorted(try context.fetch(FetchDescriptor<CareerContractEvaluation>()).map(\.payload)),
            "offers": sorted(try context.fetch(FetchDescriptor<CareerContractOffer>()).map(\.payload)),
            "registrations": sorted(try context.fetch(FetchDescriptor<CareerContractRegistration>()).map(\.payload)),
            "training": sorted(try context.fetch(FetchDescriptor<CareerTrainingRecord>()).map(\.payload)),
            "creation": player.lifecycleData.map { [$0] } ?? [],
            "appearance": [try encoder.encode(player.appearance)],
            "calendar": [Data("\(state.revision)|\(String(describing: state.actionDate))|\(state.rulesVersion)|\(player.fatigue)".utf8)]
        ]
    }
}

extension CareerCalendarTests {
    func testV157RepresentativeSeasonQueriesStayReadOnlyAndRecordTimingsBothRoles() throws {
        struct StoredBytes: Equatable {
            let matchKeys: [String]
            let matchPayloads: [Data]
            let reportKeys: [String]
            let reportPayloads: [Data]
            let leagueKeys: [String]
            let leaguePayloads: [Data]
        }
        struct QueryTiming: Codable {
            let query: String
            let warmupCount: Int
            let samplesMilliseconds: [Double]
            let medianMilliseconds: Double
            let maximumMilliseconds: Double
        }
        struct RoleProbe: Codable {
            let role: String
            let storage: String
            let platform: String
            let simulatorModel: String
            let operatingSystem: String
            let fixtureYear: Int
            let fixtureTeamCount: Int
            let seasonFixtureCount: Int
            let seasonResultCount: Int
            let automaticallyCompletedCareerMatches: Int
            let personalAppearances: Int
            let automaticOtherLeagueRecords: Int
            let storedObservationReports: Int
            let queries: [QueryTiming]
            let limitation: String
        }
        @MainActor func storedBytes(in context: ModelContext) throws -> StoredBytes {
            let matches = try context.fetch(FetchDescriptor<CareerMatchRecord>()).sorted { $0.key < $1.key }
            let reports = try context.fetch(FetchDescriptor<CareerScoutingReport>()).sorted { $0.key < $1.key }
            let league = try context.fetch(FetchDescriptor<CareerLeagueGameRecord>()).sorted { $0.key < $1.key }
            return StoredBytes(matchKeys: matches.map(\.key), matchPayloads: matches.map(\.payload),
                               reportKeys: reports.map(\.key), reportPayloads: reports.map(\.payload),
                               leagueKeys: league.map(\.key), leaguePayloads: league.map(\.payload))
        }
        @MainActor func measure<Value>(_ query: String, operation: () throws -> Value,
                                      check: (Value, Value) throws -> Void) throws -> (timing: QueryTiming, value: Value) {
            let reference = try operation()
            try check(operation(), reference)
            var samples: [Double] = []
            for _ in 0..<5 {
                let start = DispatchTime.now().uptimeNanoseconds
                let value = try operation()
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                samples.append(Double(elapsed) / 1_000_000)
                // Validation is deliberately outside the measured API call.
                try check(value, reference)
            }
            let ordered = samples.sorted()
            return (QueryTiming(query: query, warmupCount: 2, samplesMilliseconds: samples,
                                medianMilliseconds: ordered[ordered.count / 2], maximumMilliseconds: ordered.last ?? 0), reference)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        @MainActor func scoutBytes(_ value: ScoutingReportSnapshot) throws -> [Data] {
            [Data("\(value.date.description)|\(value.start.description)|\(value.age)|\(value.pending)".utf8),
             try encoder.encode(value.abilities), try encoder.encode(value.groups), try encoder.encode(value.totals)]
        }
        var probes: [RoleProbe] = []
        for role in PlayerRole.allCases {
            let (container, player, state) = try fixture(date: "2026-04-01", role: role)
            let context = container.mainContext
            let records = try finishSeason(player: player, state: state, in: context)
            try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context)
            XCTAssertFalse(context.hasChanges)
            let original = try storedBytes(in: context)
            XCTAssertEqual(original.matchKeys.count, 30)
            XCTAssertFalse(original.reportKeys.isEmpty, "Report preservation must compare actual stored observations")
            let date = player.gameDate, fatigue = player.fatigue, action = state.actionDate, revision = state.revision
            let seasonProbe = try measure("CareerSeasonStore.load", operation: {
                try CareerSeasonStore.load(player: player, state: state, year: 2026, in: context)
            }, check: { XCTAssertEqual($0, $1) })
            let annualProbe = try measure("AnnualLeagueStore.load", operation: {
                try AnnualLeagueStore.load(player: player, state: state, year: 2026, in: context)
            }, check: { XCTAssertEqual($0, $1) })
            let scoutProbe = try measure("ScoutingReportSnapshot.load", operation: {
                try ScoutingReportSnapshot.load(player: player, calendar: state, in: context)
            }, check: { XCTAssertEqual(try scoutBytes($0), try scoutBytes($1)) })
            XCTAssertTrue(seasonProbe.value.finalized)
            XCTAssertEqual(annualProbe.value.results.count, 90)
            XCTAssertEqual(scoutProbe.value.totals, seasonProbe.value.totals)
            XCTAssertEqual(scoutProbe.value.pending, 0)
            let timings = [seasonProbe.timing, annualProbe.timing, scoutProbe.timing]
            XCTAssertEqual(player.gameDate, date)
            XCTAssertEqual(player.fatigue, fatigue)
            XCTAssertEqual(state.actionDate, action)
            XCTAssertEqual(state.revision, revision)
            XCTAssertEqual(try storedBytes(in: context), original)
            XCTAssertFalse(context.hasChanges)
            #if targetEnvironment(simulator)
            let platform = "iOS Simulator"
            #else
            let platform = "XCTest host; not a display-performance probe"
            #endif
            probes.append(RoleProbe(role: role.rawValue, storage: "SwiftData in-memory generated fixture",
                                    platform: platform,
                                    simulatorModel: ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "not supplied",
                                    operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                                    fixtureYear: 2026, fixtureTeamCount: state.schoolIDs.count,
                                    seasonFixtureCount: annualProbe.value.fixtures.count, seasonResultCount: annualProbe.value.results.count,
                                    automaticallyCompletedCareerMatches: records.count,
                                    personalAppearances: records.filter(\.appearance).count,
                                    automaticOtherLeagueRecords: original.leagueKeys.count,
                                    storedObservationReports: original.reportKeys.count, queries: timings,
                                    limitation: "Two warmups and five timed reads per API on the same completed one-season memory fixture. Setup completes all 30 career matches automatically and generates other league results through date progression. No manual play, user save, cold-disk profile, large-history benchmark, performance threshold, physical-device FPS or improvement claim."))
            withExtendedLifetime(container) {}
        }
        let attachment = XCTAttachment(data: try encoder.encode(probes), uniformTypeIdentifier: "public.json")
        attachment.name = "v157-representative-season-readonly-query-timings.json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension CareerCalendarTests {
    private var v159Root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("v159-query-168182AF-B950-41F3-B40C-EBF89BB052D3", isDirectory: true)
    }
    private struct V159StoredRow: Codable, Equatable {
        let key: String
        let payload: Data
    }
    private struct V159FixtureIdentity: Codable, Equatable {
        let role: String
        let playerUUID: String
        let archiveSHA256: String
        let archiveBytes: Int
        let matchSHA256: String
        let leagueSHA256: String
        let reportSHA256: String
        let stateSHA256: String
        let careerRecordCount: Int
        let personalAppearances: Int
        let otherLeagueRecordCount: Int
        let observationReportCount: Int
    }
    private struct V159FrozenManifest: Codable {
        let version: Int
        let sessionUUID: String
        let entries: [V159FixtureIdentity]
    }
    private struct V159Timing: Codable {
        let query: String
        let warmupCount: Int
        let samplesMilliseconds: [Double]
        let medianMilliseconds: Double
        let maximumMilliseconds: Double
        let resultSHA256: String
    }
    private struct V159RoleProbe: Codable {
        let identity: V159FixtureIdentity
        let restoredStore: String
        let queries: [V159Timing]
    }
    private struct V159PhaseProbe: Codable {
        let phase: String
        let fixtureManifestSHA256: String
        let fixtureDirectory: String
        let simulatorModel: String
        let operatingSystem: String
        let configuration: String
        let roles: [V159RoleProbe]
        let limitations: String
    }
    private func v159Encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        return try encoder.encode(value)
    }
    private func v159Object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: v159Encode(value))
    }
    private func v159JSON(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
    private func v159Optional<T>(_ value: T?) -> Any { value.map { $0 as Any } ?? NSNull() }
    private func v159FixtureJSON(_ fixture: SeasonFixture) -> [String: Any] {
        ["number":fixture.number,"date":fixture.date.description,"homeID":fixture.homeID,"awayID":fixture.awayID,
         "homeNumber":v159Optional(fixture.homeNumber),"awayNumber":v159Optional(fixture.awayNumber)]
    }
    private func v159StandingJSON(_ standing: LeagueStanding) -> [String: Any] {
        ["id":standing.id,"wins":standing.wins,"losses":standing.losses,"draws":standing.draws,"rank":v159Optional(standing.rank)]
    }
    private func v159LeagueJSON(_ league: AnnualLeague) -> [String: Any] {
        ["year":league.year,"fixtures":league.fixtures.map {v159FixtureJSON($0)},
         "results":league.results.map { ["fixture":v159FixtureJSON($0.fixture),"homeScore":$0.homeScore,
                                        "awayScore":$0.awayScore,"automatic":$0.automatic] as [String:Any] },
         "standings":league.standings.map {v159StandingJSON($0)},"pendingIDs":league.pendingIDs.sorted()]
    }
    private func v159SeasonJSON(_ summary: CareerSeasonSummary) throws -> Data {
        var coverage: Any=NSNull()
        if let value=summary.coverage {
            coverage=["games":value.games,"collectedGames":value.collectedGames,"earnedRunGames":value.earnedRunGames,
                      "unscoredPitchingGames":value.unscoredPitchingGames,"wins":value.wins,"losses":value.losses,
                      "decisionGames":value.decisionGames,"batting":try v159Object(value.batting),
                      "pitching":try v159Object(value.pitching)] as [String:Any]
        }
        return try v159JSON(["league":v159LeagueJSON(summary.league),"totals":try v159Object(summary.totals),
                             "coverage":coverage,"finalized":summary.finalized,
                             "finalStandings":summary.finalStandings.map {v159StandingJSON($0)},
                             "champions":summary.champions.map {v159StandingJSON($0)}] as [String:Any])
    }
    private func v159ScoutJSON(_ report: ScoutingReportSnapshot) throws -> Data {
        try v159JSON(["date":report.date.description,"start":report.start.description,"age":report.age,
                      "abilities":try v159Object(report.abilities),"groups":try v159Object(report.groups),
                      "totals":try v159Object(report.totals),"pending":report.pending] as [String:Any])
    }
    private func v159Identity(player: CareerPlayer, state: CareerCalendarState, archive: Data,
                              in context: ModelContext) throws -> V159FixtureIdentity {
        let matches=try context.fetch(FetchDescriptor<CareerMatchRecord>()).sorted {$0.key < $1.key}
        let league=try context.fetch(FetchDescriptor<CareerLeagueGameRecord>()).sorted {$0.key < $1.key}
        let reports=try context.fetch(FetchDescriptor<CareerScoutingReport>()).sorted {$0.key < $1.key}
        let status=try v159JSON(["playerUUID":player.id.uuidString,"role":player.roleRaw,"date":player.gameDate,
                                "fatigue":player.fatigue,"actionDate":v159Optional(state.actionDate),"revision":state.revision,
                                "originDate":state.originDate,"schoolIDs":state.schoolIDs,"rulesVersion":state.rulesVersion] as [String:Any])
        return V159FixtureIdentity(role:player.roleRaw,playerUUID:player.id.uuidString,archiveSHA256:SaveArchiveStore.hash(archive),
            archiveBytes:archive.count,
            matchSHA256:SaveArchiveStore.hash(try v159Encode(matches.map {V159StoredRow(key:$0.key,payload:$0.payload)})),
            leagueSHA256:SaveArchiveStore.hash(try v159Encode(league.map {V159StoredRow(key:$0.key,payload:$0.payload)})),
            reportSHA256:SaveArchiveStore.hash(try v159Encode(reports.map {V159StoredRow(key:$0.key,payload:$0.payload)})),
            stateSHA256:SaveArchiveStore.hash(status),careerRecordCount:matches.count,
            personalAppearances:matches.filter(\.appearance).count,otherLeagueRecordCount:league.count,observationReportCount:reports.count)
    }

    func testV159CreateFrozenQueryFixtureAndMeasureBaseline() throws {
        guard ProcessInfo.processInfo.environment["BM_QUERY_BENCHMARK_PHASE"] == "before" else {
            throw XCTSkip("V159 benchmark requires explicit before phase via BM_QUERY_BENCHMARK_PHASE.")
        }
        continueAfterFailure=false
        let files=FileManager.default,root=v159Root
        guard !files.fileExists(atPath:root.path) else {
            XCTFail("Frozen QA fixture already exists. Preserve it; use the after-measurement test or explicitly choose a new test session.")
            return
        }
        try files.createDirectory(at:root,withIntermediateDirectories:false)
        var entries:[V159FixtureIdentity]=[]
        for role in PlayerRole.allCases {
            let source=root.appendingPathComponent("source-"+role.rawValue,isDirectory:true)
            try files.createDirectory(at:source,withIntermediateDirectories:false)
            let container=try CareerStore.makeContainer(url:source.appendingPathComponent("Career.store")),context=container.mainContext
            var draft=PlayerDraft();draft.name=role == .batter ? "V159Bat":"V159Pitch";draft.schoolID="hs-ref-001";draft.role=role
            let player=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:context)
            let state=try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            player.gameDate="2026-04-01";try context.save()
            let records=try finishSeason(player:player,state:state,in:context)
            try CalendarProgression.advanceDay(player:player,state:state,revision:state.revision,in:context)
            XCTAssertEqual(records.count,30);XCTAssertFalse(context.hasChanges)
            let archive=try SaveArchiveStore.export(container:container)
            let entry=try v159Identity(player:player,state:state,archive:archive,in:context)
            XCTAssertEqual(entry.careerRecordCount,30);XCTAssertEqual(entry.otherLeagueRecordCount,60)
            XCTAssertEqual(entry.observationReportCount,7);XCTAssertEqual(entry.personalAppearances,role == .batter ? 30:6)
            try archive.write(to:root.appendingPathComponent(role.rawValue+".bmbackup"),options:.withoutOverwriting)
            entries.append(entry)
            let attachment=XCTAttachment(data:archive,uniformTypeIdentifier:"public.data")
            attachment.name="v159-frozen-"+role.rawValue+".bmbackup";attachment.lifetime = .keepAlways;add(attachment)
            withExtendedLifetime(container) {}
        }
        let manifest=V159FrozenManifest(version:1,sessionUUID:"168182AF-B950-41F3-B40C-EBF89BB052D3",entries:entries)
        let data=try v159Encode(manifest)
        try data.write(to:root.appendingPathComponent("frozen-manifest.json"),options:.withoutOverwriting)
        let attachment=XCTAttachment(data:data,uniformTypeIdentifier:"public.json")
        attachment.name="v159-frozen-manifest.json";attachment.lifetime = .keepAlways;add(attachment)
        try v159MeasureFrozen(phase:"before")
    }

    func testV159MeasureFrozenQueryFixtureAfter() throws {
        guard ProcessInfo.processInfo.environment["BM_QUERY_BENCHMARK_PHASE"] == "after" else {
            throw XCTSkip("V159 benchmark requires explicit after phase via BM_QUERY_BENCHMARK_PHASE.")
        }
        continueAfterFailure=false
        try v159MeasureFrozen(phase:"after")
    }

    private func v159MeasureFrozen(phase: String) throws {
        let root=v159Root,manifestURL=root.appendingPathComponent("frozen-manifest.json")
        let manifestData=try Data(contentsOf:manifestURL)
        let manifest=try JSONDecoder().decode(V159FrozenManifest.self,from:manifestData)
        XCTAssertEqual(manifest.version,1);XCTAssertEqual(manifest.sessionUUID,"168182AF-B950-41F3-B40C-EBF89BB052D3")
        XCTAssertEqual(Set(manifest.entries.map(\.role)),Set(PlayerRole.allCases.map(\.rawValue)))
        let measurement=root.appendingPathComponent("measure-"+phase+"-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:measurement,withIntermediateDirectories:false)
        var probes:[V159RoleProbe]=[]
        for entry in manifest.entries {
            let archive=try Data(contentsOf:root.appendingPathComponent(entry.role+".bmbackup"))
            XCTAssertEqual(SaveArchiveStore.hash(archive),entry.archiveSHA256);XCTAssertEqual(archive.count,entry.archiveBytes)
            let folder=measurement.appendingPathComponent(entry.role,isDirectory:true)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
            let candidate=try SaveArchiveStore.prepare(archive,base:folder.appendingPathComponent("QA-base.store"))
            let container=try XCTUnwrap(candidate.container),context=container.mainContext
            let player=try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
            let state=try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerPlayer>()),1)
            let original=try v159Identity(player:player,state:state,archive:archive,in:context)
            XCTAssertEqual(original,entry);XCTAssertFalse(context.hasChanges)
            @MainActor func measure<Value>(_ name:String,operation:() throws -> Value,project:(Value) throws -> Data) throws -> V159Timing {
                let referenceURL=root.appendingPathComponent("baseline-"+entry.role+"-"+name+".json")
                let reference=try project(operation())
                if phase == "after" {XCTAssertEqual(reference,try Data(contentsOf:referenceURL),name+" differs from frozen baseline")}
                XCTAssertEqual(try project(operation()),reference,name+" warm reads differ")
                var samples:[Double]=[]
                for _ in 0..<5 {
                    let start=DispatchTime.now().uptimeNanoseconds
                    let result=try operation()
                    let elapsed=DispatchTime.now().uptimeNanoseconds-start
                    samples.append(Double(elapsed)/1_000_000)
                    // Serialization and complete-output comparisons are outside the API timing interval.
                    XCTAssertEqual(try project(result),reference,name+" timed read differs")
                }
                if phase == "before" {try reference.write(to:referenceURL,options:.withoutOverwriting)}
                let ordered=samples.sorted()
                return V159Timing(query:name,warmupCount:2,samplesMilliseconds:samples,
                                  medianMilliseconds:ordered[2],maximumMilliseconds:ordered[4],resultSHA256:SaveArchiveStore.hash(reference))
            }
            let season=try measure("CareerSeasonStore.load",operation:{
                try CareerSeasonStore.load(player:player,state:state,year:2026,in:context)
            },project:{try v159SeasonJSON($0)})
            let annual=try measure("AnnualLeagueStore.load",operation:{
                try AnnualLeagueStore.load(player:player,state:state,year:2026,in:context)
            },project:{try v159JSON(v159LeagueJSON($0))})
            let scout=try measure("ScoutingReportSnapshot.load",operation:{
                try ScoutingReportSnapshot.load(player:player,calendar:state,in:context)
            },project:{try v159ScoutJSON($0)})
            XCTAssertEqual(try v159Identity(player:player,state:state,archive:archive,in:context),original)
            XCTAssertFalse(context.hasChanges)
            XCTAssertEqual(try Data(contentsOf:root.appendingPathComponent(entry.role+".bmbackup")),archive)
            probes.append(V159RoleProbe(identity:original,restoredStore:candidate.url.path,queries:[season,annual,scout]))
            withExtendedLifetime((candidate,container)) {}
        }
        XCTAssertEqual(try Data(contentsOf:manifestURL),manifestData)
        let report=V159PhaseProbe(phase:phase,fixtureManifestSHA256:SaveArchiveStore.hash(manifestData),fixtureDirectory:root.path,
            simulatorModel:ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "not supplied",
            operatingSystem:ProcessInfo.processInfo.operatingSystemVersionString,configuration:"BM-QA QA / DEBUG / -Onone",
            roles:probes,limitations:"Same immutable archives, player UUIDs and ordered payload hashes in both phases; each phase restores into new UUID QA paths. Two warmups and five timed API calls. Fixture career games are 100% automatic, no human play. No user saves, physical-device display performance, cold-disk/large-history or speed pass threshold. Query identity, ledger bytes and all baseline result fields are compared outside timing. QA measurement directories are retained.")
        let data=try v159Encode(report)
        try data.write(to:measurement.appendingPathComponent("phase-report.json"),options:.withoutOverwriting)
        let attachment=XCTAttachment(data:data,uniformTypeIdentifier:"public.json")
        attachment.name="v159-query-"+phase+".json";attachment.lifetime = .keepAlways;add(attachment)
    }
}

extension CareerCalendarTests {
    private struct V163MarketInput: Codable {
        let id: String
        let seedIndex: Int
        let archetype: String
        let strength: String
        let offset: Double
        let month: Int
        let seed: String
        let observation: ScoutingObservation
        let sample: DomesticSelectionSample
        var cohort: String { "\(seedIndex)/\(archetype)/\(strength)" }
    }
    private struct V163MarketInputs: Codable {
        let version: Int
        let matrix: String
        let source: String
        let limitations: String
        let inputs: [V163MarketInput]
    }
    private struct V163MarketMetrics: Codable {
        let rookieSeats: Int
        let rookieFilled: Int
        let rookieNPCFilled: Int
        let rookieVacant: Int
        let rookieSelected: Bool
        let collegeSelected: Bool?
        let carriedCount: Int
        let candidateCount: Int
        let candidateRoles: [String:Int]
        let rookieSeatRoles: [String:Int]
        let rookiePickRoles: [String:Int]
        let rookiePicksByClub: [String:Int]
        let rookieCostByClub: [String:Int]
        let playerBlockers: [String:Int]
        let collegePicksSHA256: String
        let collegeResultsSHA256: String
    }
    private struct V163MarketRow: Codable {
        let inputID: String
        let variant: String
        let seedIndex: Int
        let archetype: String
        let strength: String
        let role: String
        let month: Int
        let inputSHA256: String
        let selectionSHA256: String
        let aprilSelectionSHA256: String?
        let metrics: V163MarketMetrics
        let selection: DomesticSelection
    }

    private func v163MarketEncode<T: Encodable>(_ value: T) throws -> Data {
        let encoder=JSONEncoder(); encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    private func v163MarketHash<T: Encodable>(_ value: T) throws -> String {
        SaveArchiveStore.hash(try v163MarketEncode(value))
    }
    private func v163MarketOutput() throws -> URL {
        guard let session=ProcessInfo.processInfo.environment["BM_MARKET_BALANCE_SESSION"],
              let id=UUID(uuidString:session),id.uuidString == session.uppercased() else {
            throw XCTSkip("Set BM_MARKET_BALANCE_SESSION to an explicit fresh QA UUID.")
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("domestic-market-v163-"+id.uuidString,isDirectory:true)
    }
    private func v163MarketWrite<T: Encodable>(_ value:T,name:String,in folder:URL) throws {
        let data=try v163MarketEncode(value)
        try data.write(to:folder.appendingPathComponent(name),options:.withoutOverwriting)
        let attachment=XCTAttachment(data:data,uniformTypeIdentifier:"public.json")
        attachment.name="v163-market-"+name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func v163MarketAbilities(_ archetype:PlayerArchetype,offset:Double,school:School) throws -> HomeAbilitySummary {
        let base=archetype.values
        func shifted(_ value:Double) -> Double { max(0,min(100,value+offset)) }
        var values=PlayerInitialValues(contact:shifted(base.contact),power:shifted(base.power),discipline:shifted(base.discipline),
            speed:shifted(base.speed),defense:shifted(base.defense),arm:shifted(base.arm),
            velocity:base.velocity.map(shifted),control:base.control.map(shifted),stuff:base.stuff.map(shifted),
            stamina:base.stamina.map(shifted),pitches:base.pitches.mapValues(shifted))
        values.mental=shifted(base.mental)
        var draft=PlayerDraft(); draft.name="A01 통제 능력"; draft.schoolID=school.id; draft.role=archetype.role
        let player=CareerPlayer(draft:draft,school:school)
        PlayerAbilityStore.apply(values,to:player)
        let profile=try PlayerAbilities(player:player,archetype:archetype,customValues:values)
        return HomeAbilitySummary(player:player,abilities:profile)
    }
    private func v163MarketObservation(template:ScoutingObservation,id:UUID,date:GameDate,abilities:HomeAbilitySummary) throws -> ScoutingObservation {
        let cycle=try ScoutingPeriod(origin:GameDate(template.origin),today:date)
        let mastery=template.role == .batter ? 70.0:nil
        let grades=try ScoutingRoleEvaluation.grades(role:template.role,abilities:abilities,positionMastery:mastery)
        let observation=ScoutingObservation(playerID:id,origin:template.origin,period:cycle.index,
            periodStart:cycle.start.description,observedDate:date.description,nextDate:cycle.next.description,
            name:"A01 통제 선수",number:template.number,school:template.school,role:template.role,position:template.position,
            hand:template.hand,appearance:template.appearance,age:20,sampleStart:max(try GameDate(template.origin),date.adding(days:-364)).description,
            abilities:abilities,groups:template.groups,totals:template.totals,pending:template.pending,positionMastery:mastery,
            grades:grades,evaluationPending:ScoutingObservation.pendingReasons(age:20,role:template.role,groups:template.groups),
            contractFit:nil,interests:nil)
        try observation.validate()
        return observation
    }
    private func v163MakeMarketInputs() throws -> V163MarketInputs {
        let school=try XCTUnwrap(SchoolCatalog.load().first {$0.id == "hs-ref-001"})
        var cases:[V163MarketInput]=[]
        for role in PlayerRole.allCases {
            let (store,player,calendar)=try selectionSeason(role)
            let template=try ScoutingObservationStore.currentObservation(player:player,calendar:calendar,in:store.mainContext)
            let sample=try XCTUnwrap(ContractEvaluationStore.graduationSample(player:player,calendar:calendar,observation:template,in:store.mainContext))
            XCTAssertEqual(sample.kind,"졸업 고교 공식시즌")
            XCTAssertTrue(sample.comparison.verified)
            for archetype in PlayerArchetype.choices(for:role) {
                for (strength,offset) in [("weak",-6.0),("middle",0.0),("strong",6.0)] {
                    let abilities=try v163MarketAbilities(archetype,offset:offset,school:school)
                    for seedIndex in 0..<32 {
                        let id=try XCTUnwrap(UUID(uuidString:String(format:"00000000-0163-4000-8000-%012d",seedIndex+1)))
                        for month in [4,7] {
                            let date=try GameDate(String(format:"2030-%02d-01",month))
                            let observation=try v163MarketObservation(template:template,id:id,date:date,abilities:abilities)
                            cases.append(V163MarketInput(id:"\(seedIndex)/\(archetype.id)/\(strength)/\(month)",seedIndex:seedIndex,
                                archetype:archetype.id,strength:strength,offset:offset,month:month,seed:id.uuidString+"/2030",
                                observation:observation,sample:sample))
                        }
                    }
                }
            }
        }
        XCTAssertEqual(cases.count,1152)
        return V163MarketInputs(version:1,matrix:"6 archetypes x 3 ability offsets(-6/0/+6) x 32 fixed UUID/seeds x April/July = 1152 paired inputs",
            source:"Production selectionSeason generated a valid automatic high-school graduation sample for each role. HomeAbilitySummary and ScoutingRoleEvaluation create controlled detached observations. Each market receives identical observation/sample/UUID/seed bytes.",
            limitations:"Ability offsets are QA controls around production-v1 archetypes, not a learned player population. Position mastery is fixed70 for batters. Within each role the same verified automatic graduation statistics/correction is reused for every archetype and strength. All source fixtures are100% automatic, human0. No UI, physical-device, general career probability or performance-speed claim.",inputs:cases)
    }
    private func v163MarketMetrics(input:V163MarketInput,selection:DomesticSelection) throws -> V163MarketMetrics {
        let seats=selection.seats.filter {$0.route == .rookie}
        let byID=Dictionary(uniqueKeysWithValues:selection.seats.map {($0.id,$0)})
        let rookie=selection.picks.filter {$0.seatID.hasPrefix("rookie/")}
        var candidateRoles:[String:Int]=[:],seatRoles:[String:Int]=[:],pickRoles:[String:Int]=[:]
        var clubs:[String:Int]=[:],costs:[String:Int]=[:],blockers:[String:Int]=[:]
        for candidate in selection.candidates {candidateRoles[candidate.role,default:0]+=1}
        for seat in seats {for role in seat.roles {seatRoles[role,default:0]+=1}}
        for pick in rookie {
            let team=pick.seatID.components(separatedBy:"/")[1]
            pickRoles[pick.role,default:0]+=1; clubs[team,default:0]+=1; costs[team,default:0]+=pick.cost
        }
        for result in selection.results where result.route == .rookie {
            for reason in result.reasons {blockers[reason,default:0]+=1}
        }
        for route in DomesticSelectionRoute.allCases {
            let picks=selection.picks.filter {byID[$0.seatID]?.route == route}
            XCTAssertEqual(Set(picks.map(\.seatID)).count,picks.count)
            XCTAssertEqual(Set(picks.map(\.candidateID)).count,picks.count)
            for name in Set(picks.compactMap {byID[$0.seatID]?.name}) {
                let own=picks.filter {byID[$0.seatID]?.name == name}
                XCTAssertLessThanOrEqual(own.reduce(0){$0+$1.cost},try XCTUnwrap(selection.seats.first {$0.name == name}).budget)
            }
        }
        if input.month == 7 {
            XCTAssertTrue(selection.carried.allSatisfy {$0.candidateID.hasPrefix("npc/4/") && $0.seatID.hasPrefix("rookie/")})
            XCTAssertFalse(selection.carried.contains {$0.candidateID.hasPrefix("player/")})
        }
        let collegePicks=selection.picks.filter {$0.seatID.hasPrefix("college/")}
        let collegeRows=selection.results.filter {$0.route == .college}
        return V163MarketMetrics(rookieSeats:seats.count,rookieFilled:rookie.count,
            rookieNPCFilled:rookie.filter {$0.candidateID.hasPrefix("npc/")}.count,rookieVacant:seats.count-rookie.count,
            rookieSelected:selection.results.contains {$0.route == .rookie && $0.selected},
            collegeSelected:input.month == 4 ? selection.results.contains {$0.route == .college && $0.selected}:nil,
            carriedCount:selection.carried.count,candidateCount:selection.candidates.count,candidateRoles:candidateRoles,
            rookieSeatRoles:seatRoles,rookiePickRoles:pickRoles,rookiePicksByClub:clubs,rookieCostByClub:costs,playerBlockers:blockers,
            collegePicksSHA256:try v163MarketHash(collegePicks),collegeResultsSHA256:try v163MarketHash(collegeRows))
    }
    private func v163RunLegacyMarkets(_ frozen:V163MarketInputs) throws -> [V163MarketRow] {
        var rows:[V163MarketRow]=[],april:[String:DomesticSelection]=[:]
        for input in frozen.inputs {
            var firstCollege:V163MarketMetrics?
            for expanded in [false,true] {
                let variant=expanded ? "v2-ten":"v1-six",key=input.cohort+"/"+variant
                let seats=DomesticSelection.market(seed:input.seed,expanded:expanded)
                let source=input.month == 7 ? try XCTUnwrap(april[key]):nil
                let carried=input.month == 7 ? DomesticSelection.carried(seed:input.seed,april:source,expanded:expanded):[]
                let candidates=DomesticSelection.candidates(seed:input.seed,month:input.month)
                let simulated=DomesticSelection.simulate(observation:input.observation,
                    seats:input.month == 7 ? seats.filter {$0.route == .rookie}:seats,
                    candidates:candidates,carried:carried,sample:input.sample,sampleReason:"")
                let selection=DomesticSelection(rule:expanded ? "domestic-selection-v2":"domestic-selection-v1",seed:input.seed,
                    priorMarket:input.month == 4 ? "연간 신규 시장":"4월 고정 NPC 충원 이월 · 미수락 내 예약 해제",
                    sample:input.sample,sampleReason:"",seats:seats,candidates:candidates,carried:carried,picks:simulated.picks,results:simulated.results)
                try selection.validate(observation:input.observation,window:ContractEvaluationWindow(year:2030,month:input.month))
                if input.month == 4 {april[key]=selection}
                let metrics=try v163MarketMetrics(input:input,selection:selection)
                if let firstCollege {
                    XCTAssertEqual(metrics.collegePicksSHA256,firstCollege.collegePicksSHA256)
                    XCTAssertEqual(metrics.collegeResultsSHA256,firstCollege.collegeResultsSHA256)
                } else {firstCollege=metrics}
                rows.append(V163MarketRow(inputID:input.id,variant:variant,seedIndex:input.seedIndex,archetype:input.archetype,
                    strength:input.strength,role:input.observation.role.rawValue,month:input.month,
                    inputSHA256:try v163MarketHash(input),selectionSHA256:try v163MarketHash(selection),
                    aprilSelectionSHA256:try source.map {try v163MarketHash($0)},metrics:metrics,selection:selection))
            }
        }
        XCTAssertEqual(rows.count,2304)
        return rows
    }

    func testV163MeasureDomesticMarketBefore() throws {
        guard ProcessInfo.processInfo.environment["BM_MARKET_BALANCE_PHASE"] == "before" else {
            throw XCTSkip("A01 market probe requires explicit BM_MARKET_BALANCE_PHASE=before.")
        }
        let folder=try v163MarketOutput()
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let frozen=try v163MakeMarketInputs()
        try v163MarketWrite(frozen,name:"frozen-inputs.json",in:folder)
        let rows=try v163RunLegacyMarkets(frozen)
        try v163MarketWrite(rows,name:"before-rows.json",in:folder)
        let proof:[String:String]=["phase":"before","inputs":"1152","rows":"2304",
            "frozenSHA256":try v163MarketHash(frozen),"legacyRowsSHA256":try v163MarketHash(rows),
            "outputDirectory":folder.path,
            "scope":"Production market/candidates/simulate and validation; fixed paired inputs; source game fixtures automatic100%, human0; no user saves."]
        try v163MarketWrite(proof,name:"before-proof.json",in:folder)
    }
}

extension CareerCalendarTests {
    private func v163RunCompetitiveMarket(_ frozen:V163MarketInputs,baseline:[V163MarketRow]) throws -> [V163MarketRow] {
        let old=Dictionary(uniqueKeysWithValues:baseline.filter {$0.variant == "v2-ten"}.map {($0.inputID,$0)})
        var rows:[V163MarketRow]=[],april:[String:DomesticSelection]=[:]
        for input in frozen.inputs {
            let previous=try XCTUnwrap(old[input.id])
            XCTAssertEqual(try v163MarketHash(input),previous.inputSHA256)
            let seats=DomesticSelection.market(seed:input.seed,expanded:true)
            let source=input.month == 7 ? try XCTUnwrap(april[input.cohort]):nil
            let carried=input.month == 7 ? DomesticSelection.carried(seed:input.seed,april:source,rule:"domestic-selection-v3"):[]
            let legacy=DomesticSelection.candidates(seed:input.seed,month:input.month)
            let candidates=DomesticSelection.competitiveCandidates(seed:input.seed,month:input.month)
            XCTAssertEqual(Array(candidates.prefix(legacy.count)),legacy)
            XCTAssertTrue(candidates.prefix(legacy.count).allSatisfy {$0.route == nil})
            XCTAssertTrue(candidates.dropFirst(legacy.count).allSatisfy {$0.route == .rookie})
            XCTAssertEqual(Set(candidates.map(\.id)).count,candidates.count)
            let expected=input.month == 4 ? ["slugger":9,"onBase":8,"field":8,"starter":9]:["slugger":4,"onBase":3,"field":3,"starter":4]
            XCTAssertEqual(Dictionary(grouping:candidates,by:\.role).mapValues(\.count),expected)
            let simulated=DomesticSelection.simulate(observation:input.observation,
                seats:input.month == 7 ? seats.filter {$0.route == .rookie}:seats,
                candidates:candidates,carried:carried,sample:input.sample,sampleReason:"")
            let selection=DomesticSelection(rule:"domestic-selection-v3",seed:input.seed,
                priorMarket:input.month == 4 ? "연간 신규 시장":"4월 고정 NPC 충원 이월 · 미수락 내 예약 해제",
                sample:input.sample,sampleReason:"",seats:seats,candidates:candidates,carried:carried,picks:simulated.picks,results:simulated.results)
            try selection.validate(observation:input.observation,window:ContractEvaluationWindow(year:2030,month:input.month))
            if input.month == 4 {april[input.cohort]=selection}
            if let source {
                XCTAssertEqual(carried,source.picks.filter {$0.seatID.hasPrefix("rookie/") && $0.candidateID.hasPrefix("npc/")})
                for pick in carried {XCTAssertEqual(selection.picks.filter {$0.seatID == pick.seatID},[pick])}
            }
            let metrics=try v163MarketMetrics(input:input,selection:selection)
            XCTAssertEqual(metrics.collegePicksSHA256,previous.metrics.collegePicksSHA256)
            XCTAssertEqual(metrics.collegeResultsSHA256,previous.metrics.collegeResultsSHA256)
            rows.append(V163MarketRow(inputID:input.id,variant:"v3-ten-balanced",seedIndex:input.seedIndex,archetype:input.archetype,
                strength:input.strength,role:input.observation.role.rawValue,month:input.month,
                inputSHA256:try v163MarketHash(input),selectionSHA256:try v163MarketHash(selection),
                aprilSelectionSHA256:try source.map {try v163MarketHash($0)},metrics:metrics,selection:selection))
        }
        XCTAssertEqual(rows.count,1152)
        return rows
    }

    func testV163MeasureDomesticMarketAfter() throws {
        guard ProcessInfo.processInfo.environment["BM_MARKET_BALANCE_PHASE"] == "after" else {
            throw XCTSkip("A01 market probe requires explicit BM_MARKET_BALANCE_PHASE=after.")
        }
        let folder=try v163MarketOutput()
        let frozenData=try Data(contentsOf:folder.appendingPathComponent("frozen-inputs.json"))
        let beforeData=try Data(contentsOf:folder.appendingPathComponent("before-rows.json"))
        let proofData=try Data(contentsOf:folder.appendingPathComponent("before-proof.json"))
        let decoder=JSONDecoder()
        let beforeProof=try decoder.decode([String:String].self,from:proofData)
        let frozenSHA=SaveArchiveStore.hash(frozenData),beforeSHA=SaveArchiveStore.hash(beforeData)
        let expectedFrozen="07d532ea7a7d72f9818e5c5c99efdd6f5b0af4f39230e8321239655bdfc0a827"
        let expectedBefore="7546154d3c77ce52e5339c651b148df763695a62fed9f58aa946acde3dec43e2"
        XCTAssertEqual(beforeProof["phase"],"before")
        XCTAssertEqual(frozenSHA,expectedFrozen)
        XCTAssertEqual(frozenSHA,beforeProof["frozenSHA256"])
        XCTAssertEqual(beforeSHA,expectedBefore)
        XCTAssertEqual(beforeSHA,beforeProof["legacyRowsSHA256"])
        guard frozenSHA == expectedFrozen,beforeSHA == expectedBefore else {
            throw NSError(domain:"A01 frozen probe",code:1,userInfo:[NSLocalizedDescriptionKey:"Frozen input or baseline bytes changed; refusing replacement or regeneration."])
        }
        let frozen=try decoder.decode(V163MarketInputs.self,from:frozenData)
        let baseline=try decoder.decode([V163MarketRow].self,from:beforeData)
        XCTAssertEqual(frozen.inputs.count,1152)
        XCTAssertEqual(baseline.count,2304)
        let legacy=try v163RunLegacyMarkets(frozen)
        let legacySHA=try v163MarketHash(legacy)
        XCTAssertEqual(legacySHA,expectedBefore)
        let competitive=try v163RunCompetitiveMarket(frozen,baseline:baseline)
        let rows=legacy+competitive
        XCTAssertEqual(rows.count,3456)
        try v163MarketWrite(rows,name:"after-rows.json",in:folder)
        let proof:[String:String]=["phase":"after","inputs":"1152","rows":"3456","frozenSHA256":frozenSHA,
            "beforeRowsSHA256":beforeSHA,"legacyRowsSHA256":legacySHA,"legacyUnchanged":String(legacySHA == beforeSHA),
            "collegeUnchanged":String(competitive.allSatisfy {row in
                guard let prior=baseline.first(where:{$0.inputID == row.inputID && $0.variant == "v2-ten"}) else {return false}
                return row.metrics.collegePicksSHA256 == prior.metrics.collegePicksSHA256 && row.metrics.collegeResultsSHA256 == prior.metrics.collegeResultsSHA256
            }),"afterRowsSHA256":try v163MarketHash(rows),"outputDirectory":folder.path,
            "scope":"Frozen before input bytes; unchanged v1/v2; v3 rookie-only additional candidates; actual April NPC carry; source fixtures automatic100%, human0; no user saves."]
        try v163MarketWrite(proof,name:"after-proof.json",in:folder)
    }
}

extension CareerCalendarTests {
    private func v163WriteV10OfferMigrationFixture(at url:URL,active:Bool) throws -> (evaluation:Data,matches:[String:Data],playerID:UUID) {
        let (memory,p,s)=try selectionSeason(.pitcher),source=memory.mainContext
        try ContractEvaluationStore.registerCurrent(in:source)
        let evaluation=try XCTUnwrap(ContractEvaluationStore.records(player:p,calendar:s,in:source).first)
        let snapshot=try evaluation.snapshot(player:p,calendar:s)
        XCTAssertEqual(snapshot.selection?.rule,"domestic-selection-v1")
        let matches=try source.fetch(FetchDescriptor<CareerMatchRecord>())
        let expectedMatches=Dictionary(uniqueKeysWithValues:matches.map {($0.key,$0.payload)})
        let schools=try SchoolCatalog.load(),school=try XCTUnwrap(schools.first {$0.id == p.schoolID})
        var draft=PlayerDraft();draft.name=p.name;draft.role=p.role;draft.schoolID=p.schoolID
        let historical=CareerSchemaV1.Player(draft:draft,school:school)
        historical.id=p.id;historical.roleRaw=p.roleRaw;historical.name=p.name;historical.jerseyNumber=p.jerseyNumber
        historical.schoolID=p.schoolID;historical.schoolName=p.schoolName;historical.positionRaw=p.positionRaw
        historical.throwingHandRaw=p.throwingHandRaw;historical.skin=p.skin;historical.hair=p.hair;historical.kit=p.kit
        historical.hairStyle=p.hairStyle;historical.expression=p.expression;historical.startAge=p.startAge
        historical.gameDate=active ? "2030-04-12":"2030-04-15";historical.fatigue=p.fatigue
        historical.contact=p.contact;historical.power=p.power;historical.discipline=p.discipline
        historical.speed=p.speed;historical.defense=p.defense;historical.arm=p.arm;historical.createdAt=p.createdAt
        historical.pitches=p.pitches.map {CareerSchemaV1.PitchMastery(code:$0.code,name:$0.name,mastery:$0.mastery,order:$0.order)}

        let calendar=CareerCalendarState(player:p,schools:schools,legacySave:s.legacySave)
        calendar.playerID=s.playerID;calendar.originDate=s.originDate;calendar.schoolIDs=s.schoolIDs;calendar.actionDate=s.actionDate
        calendar.revision=s.revision;calendar.legacySave=s.legacySave;calendar.rulesVersion=s.rulesVersion
        let oldEvaluation=try CareerContractEvaluation(playerID:p.id,snapshot:snapshot)
        oldEvaluation.key=evaluation.key;oldEvaluation.playerID=evaluation.playerID
        oldEvaluation.payload=evaluation.payload;oldEvaluation.acknowledged=evaluation.acknowledged

        let schema=Schema(versionedSchema:CareerSchemaV10.self)
        let store=try ModelContainer(for:schema,configurations:[ModelConfiguration("Career",schema:schema,url:url,cloudKitDatabase:.none)])
        let c=store.mainContext;c.autosaveEnabled=false
        XCTAssertFalse(c.container.schema.entities.contains {$0.name == "ContractOffer"})
        XCTAssertFalse(c.container.schema.entities.contains {$0.name == "ActiveCareerSlot"})
        c.insert(historical);c.insert(calendar);c.insert(oldEvaluation)
        if let profile=try PlayerAbilityStore.profile(playerID:p.id,in:source) {
            let copy=try PlayerAbilities(player:p,archetype:nil)
            copy.archetypeRaw=profile.archetypeRaw;copy.productionPresetVersion=profile.productionPresetVersion
            copy.initialValues=profile.initialValues;copy.mental=profile.mental;copy.velocity=profile.velocity
            copy.control=profile.control;copy.stuff=profile.stuff;copy.stamina=profile.stamina;c.insert(copy)
        }
        if let row=try PlayerTraitStore.profile(playerID:p.id,in:source) {
            let copy=try PlayerTraits(playerID:p.id,loadout:row.snapshot(),source:row.source)
            copy.payload=row.payload;copy.revision=row.revision;c.insert(copy)
        }
        if let row=try CareerPathStore.record(player:p,calendar:s,in:source) {
            let copy=try CareerAffiliationRecord(row.snapshot(player:p,calendar:s));copy.payload=row.payload;c.insert(copy)
        }
        for row in try source.fetch(FetchDescriptor<CareerScoutingReport>()) {
            let copy=try CareerScoutingReport(row.snapshot());copy.payload=row.payload;c.insert(copy)
        }
        let fixtures=Dictionary(uniqueKeysWithValues:try s.fixtures(for:p,year:2028).map {($0.id,$0)})
        for row in matches {
            let copy=try CareerMatchRecord(player:p,fixture:XCTUnwrap(fixtures[row.fixtureID]),match:row.snapshot())
            copy.key=row.key;copy.playerID=row.playerID;copy.fixtureID=row.fixtureID;copy.gameDate=row.gameDate
            copy.opponentID=row.opponentID;copy.appearance=row.appearance;copy.payload=row.payload
            copy.revision=row.revision;copy.completed=row.completed;copy.fatigueBefore=row.fatigueBefore
            copy.fatigueAfter=row.fatigueAfter;copy.rulesVersion=row.rulesVersion;c.insert(copy)
        }
        try c.save()
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<CareerSchemaV1.Player>()),1)
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<CareerSchemaV1.PitchMastery>()),historical.pitches.count)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerContractEvaluation>()).first?.payload,evaluation.payload)
        return (evaluation.payload,expectedMatches,p.id)
    }
}

extension CareerCalendarTests {
    private struct A02ReleaseSeasonFixture: Codable {
        let id: String
        let role: String
        let level: String
        let year: Int
        let date: String
        let nextOpening: String
        let playerID: String
        let playerName: String
        let teamID: String
        let teams: Int
        let teamIDs: [String]
        let leagueFixtures: Int
        let confirmedLeagueResults: Int
        let teamGameRecords: Int
        let personalGames: Int
        let champions: [String]
        let seasonSHA256: String
        let destinationRelativePath: String
        let storePath: String
        let storeSHA256: String
        let archivePath: String
        let archiveSHA256: String
        let sourceDirectory: String
        let storeFilename: String
        let files: [String:String]
        let automaticScope: String
        let preparation: String
    }

    private struct A02ReleaseSeasonIndex: Codable {
        let format: Int
        let session: String
        let schema: Int
        let source: String
        let scope: String
        let fixtures: [A02ReleaseSeasonFixture]
    }

    private func a02WriteJSON<T:Encodable>(_ value:T,to url:URL,attachment:String) throws {
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        let bytes=try encoder.encode(value)
        try bytes.write(to:url,options:.withoutOverwriting)
        let evidence=XCTAttachment(data:bytes,uniformTypeIdentifier:"public.json")
        evidence.name=attachment;evidence.lifetime = .keepAlways;add(evidence)
    }

    private func a02ReleaseSeasonFixture(level:String,role:PlayerRole,folder:URL,destination:String) throws -> A02ReleaseSeasonFixture {
        let source=folder.appendingPathComponent("source",isDirectory:true)
        let delivery=folder.appendingPathComponent("delivery",isDirectory:true)
        try FileManager.default.createDirectory(at:source,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:delivery,withIntermediateDirectories:true)
        let url=source.appendingPathComponent("Career.store")
        let (container,player,state)=try proCareerFixture(role,seasons:level == "mlb-first-team" ? 7:1,
            rating:99,legacyURL:url,legacyVersion:15)
        let context=container.mainContext
        try state.adoptProfessionalExpansion(after:GameDate(player.gameDate));try context.save()
        let targetYear:Int
        if level == "domestic-first-team" {
            targetYear=try GameDate(player.gameDate).year+1
            player.gameDate=String(format:"%04d-04-01",targetYear)
        } else {
            let route:OverseasRoute=level == "npb-first-team" ? .npbFirstTeam:.mlbFirstTeam
            let offer=try XCTUnwrap(try professionalOffers(player,state,context).first {$0.route == route})
            try OverseasContractStore.decide(player:player,calendar:state,offerID:offer.id,accept:true,
                date:player.gameDate,revision:state.revision,in:context)
            player.gameDate=offer.effective
            targetYear=try GameDate(offer.effective).year
        }
        player.name="A02 "+(level == "domestic-first-team" ? "KBO":level == "npb-first-team" ? "NPB":"MLB")+" "+(role == .batter ? "B":"P")
        try context.save()
        let plan=try state.competition(for:player,year:targetYear)
        XCTAssertEqual(plan.membership?.level,level)
        XCTAssertEqual(plan.teamIDs.count,level == "domestic-first-team" ? 10:15)
        XCTAssertEqual(plan.fixtures.count,level == "domestic-first-team" ? 150:225)
        XCTAssertEqual(try state.fixtures(for:player,year:targetYear).count,30)

        // These are UI starting data. Model simulation supplies personal lines; daily save/reward and NPC detail collection are separate tests.
        let annual=try state.fixtures(for:player,year:targetYear)
        var current:[CareerMatchRecord]=[]
        for fixture in annual {
            player.gameDate=fixture.date.description
            let seed=DomesticSelection.hash(player.id.uuidString+"/a02-season/"+fixture.id)
            var match:CareerMatch
            if fixture.isAppearance(for:role) {
                match=ScoutingReferenceSimulation.fixture(role:role,position:role == .batter ? player.positionRaw:"P",
                    values:PlayerArchetype.initial(for:role).values,seed:seed,home:fixture.homeID == plan.teamID,
                    tracked:true,competition:level)
            } else {
                match=CareerMatch(random:seed,isHome:fixture.homeID == plan.teamID,role:role.rawValue,
                    appearance:false,contact:player.contact,power:player.power,discipline:player.discipline,mastery:[:])
                match.competition=level;match.controlVersion=2
            }
            try match.advance(.automatic)
            // Automatic QA history does not need replay geometry; preserve the generated result and personal counters.
            match.fieldPlays=match.detailedFieldVersion == nil ? nil:[];match.homeRuns=nil
            let row=try CareerMatchRecord(player:player,fixture:fixture,match:match)
            row.completed=true;row.rulesVersion="native-match-v2";context.insert(row)
            _ = try row.snapshot();current.append(row)
        }
        XCTAssertEqual(current.count,30);XCTAssertTrue(current.allSatisfy(\.completed))
        let last=try XCTUnwrap(plan.fixtures.map(\.date).max())
        player.gameDate=last.adding(days:1).description
        try CareerPathStore.synchronize(player:player,calendar:state,in:context);try context.save()
        let completed=try CareerSeasonStore.load(player:player,state:state,year:targetYear,in:context)
        XCTAssertTrue(completed.finalized)
        XCTAssertEqual(completed.league.results.count,plan.fixtures.count)
        XCTAssertTrue(completed.finalStandings.allSatisfy {$0.games == 30})
        let seasonBytes=try v159SeasonJSON(completed)
        let oldMatches=Dictionary(uniqueKeysWithValues:try context.fetch(FetchDescriptor<CareerMatchRecord>()).map {($0.key,$0.payload)})

        // Prepare a one-day UI acceptance boundary, not a claim of playing the whole offseason.
        player.gameDate=String(format:"%04d-03-31",targetYear+1)
        try CareerPathStore.synchronize(player:player,calendar:state,in:context);try context.save()
        let off=try XCTUnwrap(CareerSeasonStore.offseason(player:player,state:state,in:context))
        XCTAssertEqual(off.seasonYear,targetYear);XCTAssertEqual(off.remainingDays,1)
        XCTAssertEqual(try v159SeasonJSON(CareerSeasonStore.load(player:player,state:state,year:targetYear,in:context)),seasonBytes)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues:try context.fetch(FetchDescriptor<CareerMatchRecord>()).map {($0.key,$0.payload)}),oldMatches)
        XCTAssertNil(try ContractEvaluationStore.unread(player:player,calendar:state,in:context))
        XCTAssertFalse(try OverseasContractStore.needsEvaluation(player:player,calendar:state,in:context))
        XCTAssertEqual(try SaveArchiveStore.validate(container).count,1)

        let archive=try SaveArchiveStore.export(container:container)
        let decoded=try JSONDecoder().decode(CareerSaveArchive.self,from:archive)
        XCTAssertEqual(decoded.schema,15);XCTAssertEqual(SaveArchiveStore.hash(decoded.database),decoded.digest)
        let store=delivery.appendingPathComponent("Career.store")
        let archiveURL=delivery.appendingPathComponent("season.bmcareer")
        try decoded.database.write(to:store,options:.withoutOverwriting)
        try archive.write(to:archiveURL,options:.withoutOverwriting)
        try SaveArchiveStore.checkSQLite(store)
        let prepared=try SaveArchiveStore.prepare(archive,base:folder.appendingPathComponent("validation.store"))
        let restored=try XCTUnwrap(prepared.container),restoredContext=restored.mainContext
        let copy=try XCTUnwrap(restoredContext.fetch(FetchDescriptor<CareerPlayer>()).first)
        let copyState=try XCTUnwrap(restoredContext.fetch(FetchDescriptor<CareerCalendarState>()).first)
        XCTAssertEqual(copy.id,player.id);XCTAssertEqual(copy.gameDate,player.gameDate)
        XCTAssertEqual(try v159SeasonJSON(CareerSeasonStore.load(player:copy,state:copyState,year:targetYear,in:restoredContext)),seasonBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath:SaveArchiveStore.pointer(folder.appendingPathComponent("validation.store")).path))
        XCTAssertEqual(try restoredContext.fetch(FetchDescriptor<ActiveCareerSlot>()).first?.playerID,player.id)

        let id=(level == "domestic-first-team" ? "kbo":level == "npb-first-team" ? "npb":"mlb")+"-"+role.rawValue
        let result=A02ReleaseSeasonFixture(id:id,role:role.rawValue,level:level,year:targetYear,date:player.gameDate,
            nextOpening:off.target.description,playerID:player.id.uuidString,playerName:player.name,teamID:plan.teamID,
            teams:plan.teamIDs.count,teamIDs:plan.teamIDs,leagueFixtures:plan.fixtures.count,
            confirmedLeagueResults:completed.league.results.count,teamGameRecords:current.count,personalGames:completed.totals.games,
            champions:completed.champions.map(\.id),seasonSHA256:SaveArchiveStore.hash(seasonBytes),destinationRelativePath:destination,
            storePath:store.path,storeSHA256:decoded.digest,archivePath:archiveURL.path,archiveSHA256:SaveArchiveStore.hash(archive),
            sourceDirectory:delivery.path,storeFilename:"Career.store",files:["Career.store":decoded.digest],
            automaticScope:"Source career and target-team 30 game records use model automatic simulation; personal appearances follow the role rotation. Other-team \(plan.fixtures.count-30) missing historical results use the existing AnnualLeague automaticScore projection. Full NPC-engine season, consecutive daily saves, growth/rewards and human play are not executed by this preparation. Human play 0.",
            preparation:"Valid existing proCareerFixture, real overseas offer acceptance for NPB/MLB, expanded schedule. Model-automatic own-team records are batch-inserted as validated UI starting data; unused replay geometry omitted. Date is prepared after season end, then at next March31. Existing league fallback projects other-team results. The full NPC-detail engine, consecutive dates/growth/rewards and the whole offseason are not tested by this preparation.")
        try a02WriteJSON(result,to:folder.appendingPathComponent("fixture.json"),attachment:"a02-release-season-"+id)
        return result
    }

    func testA02ExportReleaseSeasonFixtures() throws {
        let environment=ProcessInfo.processInfo.environment
        guard let raw=environment["BM_A02_FIXTURE_EXPORT_SESSION"] else {
            throw XCTSkip("Explicit UUID opt-in required; no fixture directory or user store opened.")
        }
        guard let session=UUID(uuidString:raw) else {throw SaveProtectionError.invalid}
        let home=URL(fileURLWithPath:NSHomeDirectory(),isDirectory:true).standardizedFileURL.path+"/"
        let normal=SaveArchiveStore.defaultURL().standardizedFileURL.path
        guard normal.hasPrefix(home) else {throw SaveProtectionError.invalid}
        let destination=String(normal.dropFirst(home.count))
        XCTAssertTrue(destination.hasPrefix("Library/"));XCTAssertFalse(destination.contains(".."))
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("a02-release-fixtures-"+session.uuidString,isDirectory:true)
        guard !FileManager.default.fileExists(atPath:folder.path) else {throw SaveProtectionError.busy}
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var fixtures:[A02ReleaseSeasonFixture]=[]
        for level in ["domestic-first-team","npb-first-team","mlb-first-team"] {
            for role in PlayerRole.allCases {
                let item=folder.appendingPathComponent(level+"-"+role.rawValue,isDirectory:true)
                let fixture=try autoreleasepool {try a02ReleaseSeasonFixture(level:level,role:role,folder:item,destination:destination)}
                fixtures.append(fixture)
            }
        }
        XCTAssertEqual(fixtures.count,6);XCTAssertEqual(Set(fixtures.map(\.id)).count,6)
        let index=A02ReleaseSeasonIndex(format:1,session:session.uuidString,schema:15,
            source:"Same V163 product source; QA fixture preparation executes in BM-QA, then unmodified public Release opens a snapshot on a fresh owned simulator.",
            scope:"No user save or default database is opened by this exporter. Only new UUID QA directories. Product flags, source, RNG and stored historical payloads are not changed.",fixtures:fixtures)
        try a02WriteJSON(index,to:folder.appendingPathComponent("index.json"),attachment:"a02-release-season-index")
    }
}

// Validate immutable payloads exported only from the new owned public Release simulator.
// No SwiftData container or SQLite file is opened by this audit.
extension CareerCalendarTests {
    private struct A02ReadonlyLedgerInput: Decodable {
        let version: Int
        let session: UUID
        let bundleIdentifier: String
        let build: String
        let sourceManifestSHA256: String
        let simulatorUDID: UUID
        let sqliteSnapshotSHA256: String
        let cases: [A02ReadonlyLedgerCase]
    }
    private struct A02ReadonlyLedgerCase: Decodable {
        let role: String
        let playerID: UUID
        let playerTrainingRowCount: Int
        let playerMatchRowCount: Int
        let training: A02ReadonlyTrainingRow
        let match: A02ReadonlyMatchRow
    }
    private struct A02ReadonlyTrainingRow: Decodable {
        let key: String
        let playerID: UUID
        let gameDate: String
        let revision: Int
        let completed: Bool
        let rulesVersion: String
        let payloadJSON: String
        let payloadSHA256: String
    }
    private struct A02ReadonlyMatchRow: Decodable {
        let key: String
        let playerID: UUID
        let fixtureID: String
        let gameDate: String
        let completed: Bool
        let rulesVersion: String
        let payloadJSON: String
        let payloadSHA256: String
    }

    @MainActor func testA02ReadOnlyPublicReleaseTrainingFeedsFrozenFirstMatch() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["BM_A02_LEDGER_AUDIT"] == "1" else {
            throw XCTSkip("Explicit exported public-Release ledger payload audit only.")
        }
        let session = try XCTUnwrap(environment["BM_A02_LEDGER_SESSION"].flatMap(UUID.init(uuidString:)))
        let expectedInputSHA = try XCTUnwrap(environment["BM_A02_LEDGER_INPUT_SHA256"])
        let expectedSourceSHA = try XCTUnwrap(environment["BM_A02_SOURCE_SHA256"])
        let expectedBuild = try XCTUnwrap(environment["BM_A02_BUILD"])
        let expectedSimulator = try XCTUnwrap(environment["BM_A02_PUBLIC_SIMULATOR_UDID"].flatMap(UUID.init(uuidString:)))
        let isSHA: (String) -> Bool = { $0.count == 64 && $0.allSatisfy { "0123456789abcdef".contains($0) } }
        XCTAssertTrue(isSHA(expectedInputSHA)); XCTAssertTrue(isSHA(expectedSourceSHA))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("a02-ledger-" + session.uuidString, isDirectory: true)
        let inputURL = folder.appendingPathComponent("input.json")
        let inputBytes = try Data(contentsOf: inputURL)
        XCTAssertEqual(SaveArchiveStore.hash(inputBytes), expectedInputSHA)
        let input = try JSONDecoder().decode(A02ReadonlyLedgerInput.self, from: inputBytes)
        XCTAssertEqual(input.version, 1); XCTAssertEqual(input.session, session)
        XCTAssertEqual(input.bundleIdentifier, "dev.bm.career")
        XCTAssertEqual(input.build, expectedBuild)
        XCTAssertEqual(input.sourceManifestSHA256, expectedSourceSHA)
        XCTAssertEqual(input.simulatorUDID, expectedSimulator)
        XCTAssertTrue(isSHA(input.sqliteSnapshotSHA256))
        XCTAssertEqual(input.cases.count, 2)
        XCTAssertEqual(Set(input.cases.map(\.role)), Set(["batter", "pitcher"]))
        XCTAssertEqual(Set(input.cases.map(\.playerID)).count, 2)
        var results: [[String: Any]] = []

        for entry in input.cases {
            let trainingBytes = Data(entry.training.payloadJSON.utf8)
            let matchBytes = Data(entry.match.payloadJSON.utf8)
            XCTAssertEqual(SaveArchiveStore.hash(trainingBytes), entry.training.payloadSHA256)
            XCTAssertEqual(SaveArchiveStore.hash(matchBytes), entry.match.payloadSHA256)
            let training = try JSONDecoder().decode(CareerTraining.self, from: trainingBytes)
            let match = try JSONDecoder().decode(CareerMatch.self, from: matchBytes)
            XCTAssertEqual(entry.playerTrainingRowCount, 1)
            XCTAssertEqual(entry.playerMatchRowCount, 1)
            XCTAssertEqual(entry.training.playerID, entry.playerID)
            XCTAssertEqual(entry.match.playerID, entry.playerID)
            XCTAssertEqual(training.playerID, entry.playerID)
            XCTAssertEqual(training.role, entry.role); XCTAssertEqual(match.role, entry.role)
            XCTAssertEqual(training.date, entry.training.gameDate)
            XCTAssertEqual(entry.training.key, CareerTrainingRecord.key(entry.playerID, training.date))
            XCTAssertEqual(entry.match.key, CareerMatchRecord.key(entry.playerID, entry.match.fixtureID))
            XCTAssertEqual(training.date, entry.match.gameDate, "This A02 flow trains and starts its first game on the same day.")
            _ = try GameDate(training.date)
            XCTAssertTrue(entry.training.completed); XCTAssertTrue(training.completed)
            XCTAssertEqual(training.scores.count, 5)
            XCTAssertEqual(entry.training.revision, 5, "Exactly five saved training inputs; no extra reward write.")
            XCTAssertEqual(training.targets.count, 5)
            XCTAssertTrue(training.scores.allSatisfy { (0...100).contains($0) })
            XCTAssertTrue(training.before.isFinite && (0..<100).contains(training.before))
            XCTAssertNil(training.trait); XCTAssertNil(training.position); XCTAssertNil(training.pitchStudy)
            try training.growthPolicy?.validate(training: training)
            XCTAssertTrue(entry.match.completed); XCTAssertTrue(match.completed); XCTAssertTrue(match.appearance)
            XCTAssertEqual(entry.match.rulesVersion, "native-match-v2")
            let stats = try XCTUnwrap(match.abilityStats)
            let experience = try XCTUnwrap(match.abilityExperience)
            try experience.validate(match: match)

            let frozenAfter: Double
            if entry.role == "batter" {
                XCTAssertEqual(training.selectedKind, .mental)
                XCTAssertEqual(entry.training.rulesVersion, "native-training-v4")
                XCTAssertNil(training.pitchCode)
                frozenAfter = stats.mental
                XCTAssertEqual(try XCTUnwrap(experience.before["mental"]), frozenAfter, accuracy: 0.000000001)
            } else {
                XCTAssertEqual(training.selectedKind, .pitch)
                XCTAssertEqual(entry.training.rulesVersion, "native-training-v1")
                XCTAssertEqual(training.pitchCode, "four-seam")
                frozenAfter = try XCTUnwrap(match.mastery["four-seam"])
            }
            XCTAssertGreaterThan(training.gain, 0)
            XCTAssertEqual(training.after, frozenAfter, accuracy: 0.000000001,
                           "Completed training's production-computed after must equal the first match's frozen starting value.")
            results.append([
                "role": entry.role, "playerID": entry.playerID.uuidString,
                "trainingKey": entry.training.key, "matchKey": entry.match.key,
                "trainingRule": entry.training.rulesVersion, "growthPolicyVersion": training.growthPolicy.map { String($0.version) } ?? "nil",
                "trainingBefore": training.before, "scores": training.scores, "average": training.average,
                "productionGain": training.gain, "productionAfter": training.after,
                "frozenMatchAfter": frozenAfter, "completedTrainingInputs": training.scores.count,
                "trainingPayloadSHA256": entry.training.payloadSHA256,
                "matchPayloadSHA256": entry.match.payloadSHA256
            ])
        }
        let report: [String: Any] = [
            "session": session.uuidString, "inputSHA256": expectedInputSHA,
            "publicSourceSHA256": input.sourceManifestSHA256, "publicBuild": input.build,
            "publicSimulatorUDID": input.simulatorUDID.uuidString,
            "sqliteSnapshotSHA256": input.sqliteSnapshotSHA256, "results": results,
            "scope": "Read-only payloads from a new owned public-Release simulator SQLite snapshot, decoded and calculated by production value types in the QA test process. No model context, store mutation, user save, device, frame-performance or human-feel validation."
        ]
        let bytes = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try bytes.write(to: folder.appendingPathComponent("result.json"), options: .withoutOverwriting)
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.json")
        attachment.name = "A02 read-only public-Release training-to-first-match propagation"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension CareerCalendarTests {
    private struct V164SeasonQueryInput: Codable {
        let version: Int
        let session: UUID
        let fixtures: [V164SeasonQueryFixture]
    }
    private struct V164SeasonQueryFixture: Codable {
        let id: String
        let year: Int
        let playerID: UUID
        let teamID: String
        let teams: Int
        let storeSHA256: String
        let relativeStorePath: String
    }
    private struct V164SeasonQuerySample: Codable {
        let contextRead: String
        let loadMilliseconds: Double
        let identityReadMilliseconds: Double
        let totalMilliseconds: Double
        let identityReadCount: Int
        let resultSHA256: String
    }
    private struct V164SeasonQueryProbe: Codable {
        let fixture: V164SeasonQueryFixture
        let workingStore: String
        let copiedStoreSHA256BeforeOpen: String
        let protectedStateSHA256: String
        let samples: [V164SeasonQuerySample]
    }
    private struct V164SeasonQueryReport: Codable {
        let phase: String
        let session: UUID
        let inputSHA256: String
        let compiledPath: String
        let probes: [V164SeasonQueryProbe]
        let scope: String
    }

    private func v164ProtectedSeasonState(player: CareerPlayer, state: CareerCalendarState,
                                           context: ModelContext) throws -> Data {
        let matches = try context.fetch(FetchDescriptor<CareerMatchRecord>()).sorted { $0.key < $1.key }
        let matchMetadata: [[String: Any]] = matches.map {
            ["key": $0.key, "playerID": $0.playerID.uuidString, "fixtureID": $0.fixtureID,
             "date": $0.gameDate, "opponent": $0.opponentID, "appearance": $0.appearance,
             "completed": $0.completed, "revision": $0.revision, "rule": $0.rulesVersion,
             "fatigueBefore": $0.fatigueBefore, "fatigueAfter": $0.fatigueAfter,
             "payloadSHA256": SaveArchiveStore.hash($0.payload)]
        }
        let league = try context.fetch(FetchDescriptor<CareerLeagueGameRecord>()).sorted { $0.key < $1.key }
        let reports = try context.fetch(FetchDescriptor<CareerScoutingReport>()).sorted { $0.key < $1.key }
        let evaluations = try context.fetch(FetchDescriptor<CareerContractEvaluation>()).sorted { $0.key < $1.key }
        let offers = try context.fetch(FetchDescriptor<CareerContractOffer>()).sorted { $0.key < $1.key }
        let registration = try context.fetch(FetchDescriptor<CareerContractRegistration>()).sorted { $0.playerID.uuidString < $1.playerID.uuidString }
        let training = try context.fetch(FetchDescriptor<CareerTrainingRecord>()).sorted { $0.key < $1.key }
        let payloadRows: [String: Any] = [
            "matches": matchMetadata,
            "league": try v159Object(league.map { V159StoredRow(key: $0.key, payload: $0.payload) }),
            "reports": try v159Object(reports.map { V159StoredRow(key: $0.key, payload: $0.payload) }),
            "evaluations": try v159Object(evaluations.map { V159StoredRow(key: $0.key, payload: $0.payload) }),
            "offers": try v159Object(offers.map { V159StoredRow(key: $0.key, payload: $0.payload) }),
            "registration": try v159Object(registration.map { V159StoredRow(key: $0.playerID.uuidString, payload: $0.payload) }),
            "training": try v159Object(training.map { V159StoredRow(key: $0.key, payload: $0.payload) }),
            "player": ["id": player.id.uuidString, "date": player.gameDate, "role": player.roleRaw,
                       "fatigue": player.fatigue, "school": player.schoolID, "position": player.positionRaw,
                       "contact": player.contact, "power": player.power, "discipline": player.discipline,
                       "speed": player.speed, "defense": player.defense, "arm": player.arm,
                       "lifecycle": player.lifecycleData.map { SaveArchiveStore.hash($0) } ?? "nil"],
            "calendar": ["origin": state.originDate, "actionDate": v159Optional(state.actionDate),
                         "revision": state.revision, "schoolIDs": state.schoolIDs, "rules": state.rulesVersion]
        ]
        return try v159JSON(payloadRows)
    }

    func testV164FrozenSeasonDisplayQueriesBeforeAfter() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let phase = environment["BM_DEF039_PHASE"] else {
            throw XCTSkip("DEF-039 query probe requires an explicit before/after phase and independent copied QA input.")
        }
        continueAfterFailure = false
        XCTAssertTrue(["before", "after"].contains(phase))
        #if BM_DEF039_AFTER
        XCTAssertEqual(phase, "after")
        let compiledPath = "loadDisplaySnapshot + stored teamID reads"
        #else
        XCTAssertEqual(phase, "before")
        let compiledPath = "legacy load + repeated competition identity getter"
        #endif
        let session = try XCTUnwrap(environment["BM_DEF039_SESSION"].flatMap(UUID.init(uuidString:)))
        let expectedInputSHA = try XCTUnwrap(environment["BM_DEF039_INPUT_SHA256"])
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("def039-" + session.uuidString, isDirectory: true)
        let inputURL = root.appendingPathComponent("input.json")
        let inputBytes = try Data(contentsOf: inputURL)
        XCTAssertEqual(SaveArchiveStore.hash(inputBytes), expectedInputSHA)
        let input = try JSONDecoder().decode(V164SeasonQueryInput.self, from: inputBytes)
        XCTAssertEqual(input.version, 1); XCTAssertEqual(input.session, session)
        XCTAssertEqual(Set(input.fixtures.map(\.id)), Set(["kbo-batter", "npb-batter", "mlb-batter"]))
        XCTAssertEqual(input.fixtures.count, 3)
        let run = root.appendingPathComponent("runs", isDirectory: true)
            .appendingPathComponent(phase + "-" + UUID().uuidString, isDirectory: true)
        XCTAssertFalse(files.fileExists(atPath: run.path))
        try files.createDirectory(at: run, withIntermediateDirectories: true)
        var probes: [V164SeasonQueryProbe] = []

        for fixture in input.fixtures.sorted(by: { $0.id < $1.id }) {
            XCTAssertEqual(fixture.teams, fixture.id == "kbo-batter" ? 10 : 15)
            XCTAssertEqual(fixture.relativeStorePath, "inputs/" + fixture.id + "/Career.store")
            let source = root.appendingPathComponent(fixture.relativeStorePath).resolvingSymlinksInPath()
            XCTAssertTrue(source.path.hasPrefix(root.resolvingSymlinksInPath().path + "/inputs/"))
            let sourceBytes = try Data(contentsOf: source)
            XCTAssertEqual(SaveArchiveStore.hash(sourceBytes), fixture.storeSHA256)
            let folder = run.appendingPathComponent(fixture.id, isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            let workingStore = folder.appendingPathComponent("Career.store")
            try files.copyItem(at: source, to: workingStore)
            let copiedSHA = SaveArchiveStore.hash(try Data(contentsOf: workingStore))
            XCTAssertEqual(copiedSHA, fixture.storeSHA256)
            let container = try CareerStore.makeContainer(url: workingStore), context = container.mainContext
            XCTAssertFalse(context.autosaveEnabled)
            let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerPlayer>()), 1)
            XCTAssertEqual(player.id, fixture.playerID); XCTAssertEqual(state.playerID, fixture.playerID)
            XCTAssertEqual(player.roleRaw, "batter")
            XCTAssertEqual(player.gameDate, String(format: "%04d-03-31", fixture.year + 1))
            let protectedBefore = try v164ProtectedSeasonState(player: player, state: state, context: context)
            XCTAssertFalse(context.hasChanges)
            let readCount = fixture.teams * 3 + 1
            var samples: [V164SeasonQuerySample] = []

            for sample in 0..<2 {
                let start = DispatchTime.now().uptimeNanoseconds
                #if BM_DEF039_AFTER
                let display = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: fixture.year, in: context)
                let summary = display.summary
                #else
                let summary = try CareerSeasonStore.load(player: player, state: state, year: fixture.year, in: context)
                #endif
                let loaded = DispatchTime.now().uptimeNanoseconds
                var identities: [String] = []
                identities.reserveCapacity(readCount)
                for _ in 0..<readCount {
                    #if BM_DEF039_AFTER
                    identities.append(display.teamID)
                    #else
                    identities.append((try? state.competition(for: player, year: summary.league.year).teamID) ?? player.schoolID)
                    #endif
                }
                let finished = DispatchTime.now().uptimeNanoseconds
                XCTAssertEqual(summary.league.year, fixture.year)
                XCTAssertEqual(summary.finalStandings.count, fixture.teams)
                XCTAssertTrue(summary.finalized)
                XCTAssertEqual(Set(identities), Set([fixture.teamID]))
                let canonical: [String: Any] = ["summary": try JSONSerialization.jsonObject(with: v159SeasonJSON(summary)),
                                              "teamIDs": identities]
                let resultSHA = SaveArchiveStore.hash(try v159JSON(canonical))
                if let first = samples.first { XCTAssertEqual(resultSHA, first.resultSHA256) }
                samples.append(V164SeasonQuerySample(
                    contextRead: sample == 0 ? "first-query-new-model-context" : "second-query-same-model-context",
                    loadMilliseconds: Double(loaded - start) / 1_000_000,
                    identityReadMilliseconds: Double(finished - loaded) / 1_000_000,
                    totalMilliseconds: Double(finished - start) / 1_000_000,
                    identityReadCount: readCount, resultSHA256: resultSHA))
                XCTAssertFalse(context.hasChanges)
                XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), protectedBefore)
            }
            XCTAssertEqual(SaveArchiveStore.hash(try Data(contentsOf: source)), fixture.storeSHA256)
            probes.append(V164SeasonQueryProbe(fixture: fixture, workingStore: workingStore.path,
                copiedStoreSHA256BeforeOpen: copiedSHA,
                protectedStateSHA256: SaveArchiveStore.hash(protectedBefore), samples: samples))
            withExtendedLifetime(container) {}
        }
        XCTAssertEqual(try Data(contentsOf: inputURL), inputBytes)
        let report = V164SeasonQueryReport(phase: phase, session: session, inputSHA256: expectedInputSHA,
            compiledPath: compiledPath, probes: probes,
            scope: "Native main-actor query model: production season load followed by 31/46 display identity accesses (three per standing plus header). Backend validation remains intact; access count is not total journal/decoder invocations. Each fixture has a new-context first read and same-context second read; these are not guaranteed disk-cold/warm states. Copy/open, canonical output encoding and preservation checks are outside timings. This is not actual SwiftUI body, frame/GPU/display latency, physical-device or human acceptance. All stores are new UUID QA copies; original inputs and prior records are preserved.")
        try a02WriteJSON(report, to: run.appendingPathComponent("result.json"),
                        attachment: "DEF039 V164 frozen season query " + phase)
    }

    #if BM_DEF039_AFTER
    func testV164SeasonDisplayMatchesValidatedSummaryAndRefreshesDateRevisionYear() throws {
        let (store, player, state) = try fixture(date: "2026-04-02", role: .batter), context = store.mainContext
        let original = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: 2026, in: context)
        XCTAssertEqual(original.summary, try CareerSeasonStore.load(player: player, state: state, year: 2026, in: context))
        XCTAssertEqual(original.teamID, player.schoolID)
        let revision = state.revision
        try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
        XCTAssertGreaterThan(state.revision, revision)
        let sameDate = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: 2026, in: context)
        XCTAssertEqual(sameDate.summary, try CareerSeasonStore.load(player: player, state: state, year: 2026, in: context))
        try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context)
        XCTAssertEqual(player.gameDate, "2026-04-03")
        let current = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: 2026, in: context)
        XCTAssertEqual(current.summary, try CareerSeasonStore.load(player: player, state: state, year: 2026, in: context))
        let beforeFutureQuery = try v164ProtectedSeasonState(player: player, state: state, context: context)
        XCTAssertThrowsError(try CareerSeasonStore.load(player: player, state: state, year: 2027, in: context)) { error in
            guard case LeagueError.invalidRecord = error else { XCTFail("Expected the existing future-year rejection, got \(error)"); return }
        }
        XCTAssertThrowsError(try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: 2027, in: context)) { error in
            guard case LeagueError.invalidRecord = error else { XCTFail("Display read must preserve future-year rejection, got \(error)"); return }
        }
        XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), beforeFutureQuery)
        XCTAssertFalse(context.hasChanges)
        // Prepare a QA year boundary; this does not simulate the intervening year.
        player.gameDate = "2027-04-01"; state.revision += 1; try context.save()
        let prepared = try v164ProtectedSeasonState(player: player, state: state, context: context)
        let next = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: 2027, in: context)
        XCTAssertEqual(next.summary, try CareerSeasonStore.load(player: player, state: state, year: 2027, in: context))
        XCTAssertEqual(next.summary.league.year, 2027); XCTAssertEqual(next.summary.totals.games, 0)
        XCTAssertEqual(next.teamID, try state.competition(for: player, year: 2027).teamID)
        let past = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: 2026, in: context)
        XCTAssertEqual(past.summary, try CareerSeasonStore.load(player: player, state: state, year: 2026, in: context))
        XCTAssertEqual(original.summary.league.year, 2026)
        XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), prepared)
        XCTAssertFalse(context.hasChanges)
    }

    func testV164SeasonDisplayFreshReadRejectsCorruptMatchAndPreservesEvidence() throws {
        let (store, player, state) = try fixture(date: "2026-04-01", role: .pitcher), context = store.mainContext
        try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
        let record = try CareerMatchStore.start(player: player, state: state, in: context)
        try CareerMatchStore.advance(player: player, state: state, record: record, revision: record.revision, input: .automatic, in: context)
        let display = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: 2026, in: context)
        let valid = record.payload, broken = Data("def039-corrupt-match".utf8)
        record.payload = broken; try context.save()
        let protectedBroken = try v164ProtectedSeasonState(player: player, state: state, context: context)
        XCTAssertThrowsError(try CareerSeasonStore.load(player: player, state: state, year: 2026, in: context))
        XCTAssertThrowsError(try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: 2026, in: context))
        XCTAssertEqual(record.payload, broken)
        XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), protectedBroken)
        XCTAssertFalse(context.hasChanges)
        record.payload = valid; try context.save()
        let recovered = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: 2026, in: context)
        XCTAssertEqual(recovered.summary, display.summary); XCTAssertEqual(recovered.teamID, display.teamID)
    }

    func testV164SeasonDisplayFreshReadRejectsCorruptRegistrationAndPreservesEvidence() throws {
        let (store, player, state, packet) = try acceptance(.batter), context = store.mainContext
        let offer = try XCTUnwrap(packet.offers.first)
        try ContractRegistrationStore.decide(player: player, calendar: state, offerID: offer.id, accept: true,
            date: player.gameDate, revision: state.revision, in: context)
        let year = try GameDate(player.gameDate).year
        let display = try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: year, in: context)
        XCTAssertEqual(display.teamID, try state.competition(for: player, year: year).teamID)
        let row = try XCTUnwrap(ContractRegistrationStore.row(player: player, in: context))
        let valid = row.payload, broken = Data("def039-corrupt-registration".utf8)
        row.payload = broken; try context.save()
        let protectedBroken = try v164ProtectedSeasonState(player: player, state: state, context: context)
        XCTAssertThrowsError(try CareerSeasonStore.load(player: player, state: state, year: year, in: context))
        XCTAssertThrowsError(try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: year, in: context))
        XCTAssertEqual(row.payload, broken)
        XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), protectedBroken)
        XCTAssertFalse(context.hasChanges)
        row.payload = valid; try context.save()
        XCTAssertEqual(try CareerSeasonStore.loadDisplaySnapshot(player: player, state: state, year: year, in: context).teamID, display.teamID)
    }
    #endif
}

#if BM_DEF039_AFTER
extension CareerCalendarTests {
    private func v165AssertHomeSnapshotMatchesLegacy(_ snapshot: HomeDisplaySnapshot, player: CareerPlayer,
                                                     state: CareerCalendarState, records: [CareerMatchRecord]) throws {
        let status = CalendarScheduleStatus(player: player, state: state)
        XCTAssertEqual(snapshot.calendarStatus.errorMessage, status.errorMessage)
        XCTAssertEqual(snapshot.calendarStatus.schedule?.annual, status.schedule?.annual)
        XCTAssertEqual(snapshot.calendarStatus.schedule?.upcoming, status.schedule?.upcoming)
        XCTAssertEqual(snapshot.calendarStatus.schedule?.today, status.schedule?.today)
        let saved = status.schedule?.today.flatMap { fixture in
            records.first { $0.playerID == player.id && $0.fixtureID == fixture.id }
        }
        XCTAssertEqual(snapshot.saved, CalendarSavedMatch.read(saved))
        let complete = (try? GameDate(player.gameDate).year).flatMap { year in
            try? AnnualLeagueStore.snapshot(player: player, state: state, year: year, records: records).isComplete
        } ?? false
        XCTAssertEqual(snapshot.seasonComplete, complete)
        let member = try state.registration(for: player)
        let age = (try? state.age(of: player)) ?? player.startAge
        let current = member?.name ?? (age <= 18 ? player.displaySchoolName : "무소속")
        XCTAssertEqual(snapshot.currentAffiliation, current)
        XCTAssertEqual(snapshot.affiliation, current == player.displaySchoolName ? current : current + " · 출신 " + player.displaySchoolName)
        XCTAssertEqual(snapshot.appearance, try state.presentationAppearance(for: player, on: GameDate(player.gameDate)))
        var visible = Array((status.schedule?.upcoming ?? []).prefix(3))
        if let today = status.schedule?.today { visible.append(today) }
        for fixture in visible {
            XCTAssertEqual(snapshot.teamIDs[fixture.date.description], try state.teamID(for: player, on: fixture.date))
        }
    }

    func testV165HomeDisplaySnapshotMatchesLegacyAndUsesLatestSelectionWithoutReload() throws {
        for role in PlayerRole.allCases {
            let (store, player, state) = try fixture(date: "2026-04-01", role: role), context = store.mainContext
            let records = try context.fetch(FetchDescriptor<CareerMatchRecord>())
            let protected = try v164ProtectedSeasonState(player: player, state: state, context: context)
            let snapshot = HomeDisplaySnapshot.load(player: player, calendar: state, records: records)
            try v165AssertHomeSnapshotMatchesLegacy(snapshot, player: player, state: state, records: records)
            let todayFixture = try XCTUnwrap(snapshot.calendarStatus.schedule?.today)
            let starters: [Bool?] = [nil, true, false]
            for starter in starters {
                for selectionFailed in [false, true] {
                    for actionUsed in [false, true] {
                        for trainingPending in [false, true] {
                            let expectedDay = CalendarDayPresentation(role: role, fixture: todayFixture, saved: snapshot.saved,
                                starter: starter, selectionFailed: selectionFailed, actionUsed: actionUsed, trainingPending: trainingPending)
                            XCTAssertEqual(snapshot.day(role: role, starter: starter, selectionFailed: selectionFailed,
                                actionUsed: actionUsed, trainingPending: trainingPending), expectedDay)
                            let expectedAction = GameLobbyAction.resolve(scheduleAvailable: true, trainingPending: trainingPending,
                                seasonComplete: snapshot.seasonComplete, fixture: todayFixture, saved: snapshot.saved, entry: expectedDay.entry)
                            XCTAssertEqual(snapshot.action(role: role, starter: starter, selectionFailed: selectionFailed,
                                actionUsed: actionUsed, trainingPending: trainingPending), expectedAction)
                        }
                    }
                }
            }
            let unavailable = HomeDisplaySnapshot.load(player: player, calendar: nil, records: records)
            XCTAssertNil(unavailable.calendarStatus.schedule)
            XCTAssertNotNil(unavailable.calendarStatus.errorMessage)
            XCTAssertEqual(unavailable.saved, .none)
            XCTAssertEqual(unavailable.currentAffiliation, player.displaySchoolName)
            XCTAssertEqual(unavailable.appearance, player.appearance.wearing(teamID: player.schoolID))
            XCTAssertEqual(unavailable.action(role: role, starter: nil, selectionFailed: false,
                actionUsed: false, trainingPending: false), .unavailable)
            XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), protected)
            XCTAssertFalse(context.hasChanges)
        }
    }

    func testV165HomeDisplaySnapshotRefreshesAfterRegistrationDateAndRevisionWithoutWriting() throws {
        let (store, player, state, packet) = try acceptance(.batter), context = store.mainContext
        let records = try context.fetch(FetchDescriptor<CareerMatchRecord>())
        let before = HomeDisplaySnapshot.load(player: player, calendar: state, records: records)
        XCTAssertEqual(before.currentAffiliation, "무소속")
        XCTAssertNil(before.appearance.uniformTeamID)
        XCTAssertNil(before.appearance.schoolKitID)
        try v165AssertHomeSnapshotMatchesLegacy(before, player: player, state: state, records: records)
        let offer = try XCTUnwrap(packet.offers.first)
        try ContractRegistrationStore.decide(player: player, calendar: state, offerID: offer.id, accept: true,
            date: player.gameDate, revision: state.revision, in: context)
        let member = try XCTUnwrap(state.registration(for: player))
        let registeredState = try v164ProtectedSeasonState(player: player, state: state, context: context)
        let registered = HomeDisplaySnapshot.load(player: player, calendar: state, records: records)
        XCTAssertEqual(registered.currentAffiliation, member.name)
        XCTAssertEqual(registered.appearance.uniformTeamID, member.teamID)
        XCTAssertEqual(before.currentAffiliation, "무소속", "The earlier value snapshot must remain independent of later registration.")
        try v165AssertHomeSnapshotMatchesLegacy(registered, player: player, state: state, records: records)
        XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), registeredState)
        XCTAssertFalse(context.hasChanges)

        // Prepare a later QA year boundary; intervening daily progression is not simulated.
        player.gameDate = "2031-04-01"; state.revision += 1; try context.save()
        let prepared = try v164ProtectedSeasonState(player: player, state: state, context: context)
        let next = HomeDisplaySnapshot.load(player: player, calendar: state, records: records)
        try v165AssertHomeSnapshotMatchesLegacy(next, player: player, state: state, records: records)
        XCTAssertEqual(next.calendarStatus.schedule?.today?.date.description, player.gameDate)
        XCTAssertNotEqual(next.calendarStatus.schedule?.annual.map(\.id), registered.calendarStatus.schedule?.annual.map(\.id))
        XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), prepared)
        XCTAssertFalse(context.hasChanges)
    }

    func testV165HomeDisplaySnapshotKeepsRegistrationAndCurrentMatchCorruptionVisible() throws {
        do {
            let (store, player, state, packet) = try acceptance(.batter), context = store.mainContext
            let offer = try XCTUnwrap(packet.offers.first)
            try ContractRegistrationStore.decide(player: player, calendar: state, offerID: offer.id, accept: true,
                date: player.gameDate, revision: state.revision, in: context)
            let records = try context.fetch(FetchDescriptor<CareerMatchRecord>())
            let original = HomeDisplaySnapshot.load(player: player, calendar: state, records: records)
            XCTAssertNotNil(original.calendarStatus.schedule)
            let row = try XCTUnwrap(ContractRegistrationStore.row(player: player, in: context))
            let valid = row.payload, broken = Data("def039-home-corrupt-registration".utf8)
            row.payload = broken; try context.save()
            let protected = try v164ProtectedSeasonState(player: player, state: state, context: context)
            let invalid = HomeDisplaySnapshot.load(player: player, calendar: state, records: records)
            XCTAssertNil(invalid.calendarStatus.schedule)
            XCTAssertNotNil(invalid.calendarStatus.errorMessage)
            XCTAssertEqual(invalid.currentAffiliation, "소속 조회 오류")
            var neutral = player.appearance.wearing(teamID: nil); neutral.schoolKitID = nil
            XCTAssertEqual(invalid.appearance, neutral)
            XCTAssertEqual(invalid.action(role: player.role, starter: nil, selectionFailed: true,
                actionUsed: false, trainingPending: false), .unavailable)
            XCTAssertEqual(row.payload, broken)
            XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), protected)
            XCTAssertFalse(context.hasChanges)
            row.payload = valid; try context.save()
            let recovered = HomeDisplaySnapshot.load(player: player, calendar: state, records: records)
            XCTAssertEqual(recovered.currentAffiliation, original.currentAffiliation)
            XCTAssertEqual(recovered.appearance, original.appearance)
        }
        do {
            let (store, player, state) = try fixture(date: "2026-04-01", role: .pitcher), context = store.mainContext
            try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
            let row = try CareerMatchStore.start(player: player, state: state, in: context)
            let records = try context.fetch(FetchDescriptor<CareerMatchRecord>())
            let original = HomeDisplaySnapshot.load(player: player, calendar: state, records: records)
            XCTAssertEqual(original.saved, CalendarSavedMatch.read(row))
            let valid = row.payload, broken = Data("def039-home-corrupt-current-match".utf8)
            row.payload = broken; try context.save()
            let protected = try v164ProtectedSeasonState(player: player, state: state, context: context)
            let invalid = HomeDisplaySnapshot.load(player: player, calendar: state, records: records)
            XCTAssertEqual(invalid.saved, .invalid)
            XCTAssertNotNil(invalid.calendarStatus.schedule?.today)
            XCTAssertEqual(row.payload, broken)
            XCTAssertEqual(try v164ProtectedSeasonState(player: player, state: state, context: context), protected)
            XCTAssertFalse(context.hasChanges)
            row.payload = valid; try context.save()
            XCTAssertEqual(HomeDisplaySnapshot.load(player: player, calendar: state, records: records).saved, original.saved)
        }
    }
}
#endif

extension CareerCalendarTests {
    func testP02SeasonAwardFailureRetryAndDiskReopenPersistOneAward() throws {
        enum InjectedFailure: Error { case beforeSave }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("p02-awards.store")
        let schools = try SchoolCatalog.load()
        let saved = try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url)
            let context = container.mainContext
            var draft = PlayerDraft()
            draft.name = "시상 검증"
            draft.schoolID = "hs-ref-001"
            draft.role = .batter
            let player = try CareerStore.create(draft, schools: schools, in: context)
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            _ = try finishSeason(player: player, state: state, in: context)
            let revision = state.revision
            let affiliation = try XCTUnwrap(CareerPathStore.record(player: player, calendar: state, in: context))
            let before = affiliation.payload
            let closingDay = player.gameDate
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: revision,
                in: context, save: { _ in
                    let history = try affiliation.snapshot(player: player, calendar: state)
                    XCTAssertEqual(history.seasonAwards?.count, 1)
                    throw InjectedFailure.beforeSave
                }))
            XCTAssertEqual(affiliation.payload, before)
            XCTAssertEqual(player.gameDate, closingDay)
            XCTAssertEqual(state.revision, revision)
            try CalendarProgression.advanceDay(player: player, state: state, revision: revision, in: context)
            let history = try affiliation.snapshot(player: player, calendar: state)
            XCTAssertEqual(history.seasonAwards?.count, 1)
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state,
                revision: revision, in: context))
            return (player.id, affiliation.payload)
        }
        try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url)
            let context = container.mainContext
            let players = try context.fetch(FetchDescriptor<CareerPlayer>())
            let player = try XCTUnwrap(players.first { $0.id == saved.0 })
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
            let affiliation = try XCTUnwrap(CareerPathStore.record(player: player, calendar: state, in: context))
            XCTAssertEqual(affiliation.payload, saved.1)
            for _ in 0..<2 {
                let journal = try CareerJournal.load(player: player, calendar: state, schools: schools, in: context)
                XCTAssertEqual(journal.flatMap(\.entries).filter { $0.kind == .award }.count, 1)
            }
            XCTAssertEqual(affiliation.payload, saved.1)
            XCTAssertFalse(context.hasChanges)
        }
    }
}

extension CareerCalendarTests {
    private func acceptanceNaturalSeason(_ level: String, role: PlayerRole) throws {
        guard ProcessInfo.processInfo.environment["BM_ACCEPTANCE_NATURAL_SEASONS"] == "1" else {
            throw XCTSkip("Full daily-calendar seasons require BM_ACCEPTANCE_NATURAL_SEASONS=1 in the test action environment.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("natural-season.store")
        let saved = try autoreleasepool { () throws -> (UUID, Int, [String: Data], String, Int) in
            let store: ModelContainer
            let player: CareerPlayer
            let state: CareerCalendarState
            if level == "highschool" {
                store = try CareerStore.makeContainer(url: url)
                var draft = PlayerDraft(); draft.name = "시즌검증"; draft.role = role; draft.schoolID = "hs-ref-001"
                player = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: store.mainContext)
                state = try XCTUnwrap(store.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first)
            } else {
                (store, player, state) = try proCareerFixture(role, seasons: level == "mlb-first-team" ? 7 : 1,
                    rating: 99, legacyURL: url, legacyVersion: 15)
                try state.adoptProfessionalExpansion(after: GameDate(player.gameDate))
                try store.mainContext.save()
                if level == "domestic-first-team" {
                    player.gameDate = "\(try GameDate(player.gameDate).year + 1)-04-01"
                } else {
                    let route: OverseasRoute = level == "npb-first-team" ? .npbFirstTeam : .mlbFirstTeam
                    let offer = try XCTUnwrap(try professionalOffers(player, state, store.mainContext).first { $0.route == route })
                    try OverseasContractStore.decide(player: player, calendar: state, offerID: offer.id,
                        accept: true, date: player.gameDate, revision: state.revision, in: store.mainContext)
                    player.gameDate = offer.effective
                }
                try store.mainContext.save()
            }
            let context = store.mainContext
            let year = try GameDate(player.gameDate).year
            let plan = try state.competition(for: player, year: year)
            XCTAssertEqual(plan.membership?.level ?? "highschool", level)
            let records = try finishSeason(player: player, state: state, in: context)
            XCTAssertEqual(records.count, 30)
            XCTAssertEqual(Set(records.map(\.key)).count, 30)
            let lastLeagueDate = try XCTUnwrap(plan.fixtures.map(\.date).max())
            while try GameDate(player.gameDate) <= lastLeagueDate {
                try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision,
                    automaticRest: true, in: context)
            }
            let summary = try CareerSeasonStore.load(player: player, state: state, year: year, in: context)
            XCTAssertTrue(summary.finalized)
            XCTAssertEqual(summary.league.results.count, plan.fixtures.count)
            XCTAssertTrue(summary.finalStandings.allSatisfy { $0.games == 30 })
            XCTAssertEqual(summary.totals.games, records.filter(\.appearance).count)
            let affiliation = try XCTUnwrap(CareerPathStore.record(player: player, calendar: state, in: context))
            let awards = try affiliation.snapshot(player: player, calendar: state).seasonAwards?.filter { $0.year == year } ?? []
            XCTAssertEqual(awards.count, 1)
            let bytes = affiliation.payload
            let payloads = Dictionary(uniqueKeysWithValues: records.map { ($0.key, $0.payload) })
            let last = try XCTUnwrap(records.last)
            XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: last,
                revision: last.revision, input: .automatic, in: context))
            for _ in 0..<2 {
                _ = try CareerJournal.load(player: player, calendar: state, schools: SchoolCatalog.load(), in: context)
                XCTAssertEqual(try CareerSeasonStore.load(player: player, state: state, year: year, in: context), summary)
            }
            XCTAssertEqual(affiliation.payload, bytes)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: records.map { ($0.key, $0.payload) }), payloads)
            let report: [String: Any] = ["level": level, "role": role.rawValue, "year": year,
                "calendarEnd": player.gameDate, "teamGames": records.count, "personalGames": summary.totals.games,
                "leagueResults": summary.league.results.count, "seasonAwardRecords": awards.count,
                "scope": "Prepared career entry/contract history, then actual daily CalendarProgression and CareerMatchStore automatic games through one full season. No in-season date jumps or batch-inserted current-season results. Not manual UI play or full lifetime balance."]
            let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
            attachment.name = "natural-calendar-season-" + level + "-" + role.rawValue
            attachment.lifetime = .keepAlways; add(attachment)
            return (player.id, year, payloads, bytes, summary.totals.games)
        }
        try autoreleasepool {
            let store = try CareerStore.makeContainer(url: url), context = store.mainContext
            let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == saved.0 })
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == saved.0 })
            let affiliation = try XCTUnwrap(CareerPathStore.record(player: player, calendar: state, in: context))
            XCTAssertEqual(affiliation.payload, saved.3)
            let records = try context.fetch(FetchDescriptor<CareerMatchRecord>()).filter { saved.2[$0.key] != nil }
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: records.map { ($0.key, $0.payload) }), saved.2)
            XCTAssertEqual(try CareerSeasonStore.load(player: player, state: state, year: saved.1, in: context).totals.games, saved.4)
            for _ in 0..<2 { _ = try CareerJournal.load(player: player, calendar: state, schools: SchoolCatalog.load(), in: context) }
            XCTAssertEqual(affiliation.payload, saved.3)
            XCTAssertFalse(context.hasChanges)
        }
    }
    func testAcceptanceNaturalSeasonHighschoolBatter() throws { try acceptanceNaturalSeason("highschool", role: .batter) }
    func testAcceptanceNaturalSeasonHighschoolPitcher() throws { try acceptanceNaturalSeason("highschool", role: .pitcher) }
    func testAcceptanceNaturalSeasonKBOBatter() throws { try acceptanceNaturalSeason("domestic-first-team", role: .batter) }
    func testAcceptanceNaturalSeasonKBOPitcher() throws { try acceptanceNaturalSeason("domestic-first-team", role: .pitcher) }
    func testAcceptanceNaturalSeasonNPBBatter() throws { try acceptanceNaturalSeason("npb-first-team", role: .batter) }
    func testAcceptanceNaturalSeasonNPBPitcher() throws { try acceptanceNaturalSeason("npb-first-team", role: .pitcher) }
    func testAcceptanceNaturalSeasonMLBBatter() throws { try acceptanceNaturalSeason("mlb-first-team", role: .batter) }
    func testAcceptanceNaturalSeasonMLBPitcher() throws { try acceptanceNaturalSeason("mlb-first-team", role: .pitcher) }
}

@MainActor extension CareerCalendarTests {
    /// 실제 제의 수락·승격 원장을 거쳐 P14 신규 1군 경기의 저장/UI 검증 자료를 만든다.
    func p14FirstTeamFixture(_ role: PlayerRole, url: URL? = nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let (store,p,s)=try renewalFixture(role,legacyURL:url,legacyVersion:15),c=store.mainContext
        try OverseasReportStore.capture(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        let year=try GameDate(p.gameDate).year
        try OverseasContractStore.promoteDomestic(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        p.gameDate="\(year+1)-04-01";s.actionDate=nil;try c.save()
        return (store,p,s)
    }

    /// 입단 이력만 준비하고, 검증 대상 시즌은 실제 달력·경기 저장 경로로 진행한다.
    func weatherSeasonFixture(level: String, role: PlayerRole, cohort: Int, url: URL) throws -> (ModelContainer,CareerPlayer,CareerCalendarState) {
        let result: (ModelContainer,CareerPlayer,CareerCalendarState)
        if level == "domestic-first-team" {
            result = try p14FirstTeamFixture(role, url: url)
        } else {
            result = try proCareerFixture(role, seasons: level == "mlb-first-team" ? 7 : 1,
                                          rating: 99, legacyURL: url, legacyVersion: 15)
            let (store,p,s) = result
            try s.adoptProfessionalExpansion(after: GameDate(p.gameDate)); try store.mainContext.save()
            let route: OverseasRoute = level == "npb-first-team" ? .npbFirstTeam : .mlbFirstTeam
            let offer = try XCTUnwrap(try professionalOffers(p,s,store.mainContext).first { $0.route == route })
            try OverseasContractStore.decide(player:p,calendar:s,offerID:offer.id,accept:true,
                date:p.gameDate,revision:s.revision,in:store.mainContext)
            p.gameDate = offer.effective
        }
        let (store,p,s) = result
        let openingYear = level == "mlb-first-team" ? 2040 : level == "npb-first-team" ? 2034 : 2033
        let year = max(try GameDate(p.gameDate).year, openingYear + cohort)
        try s.adoptProfessionalExpansion(after: GameDate(String(format: "%04d-03-31", year)))
        p.gameDate = String(format: "%04d-04-01", year); s.actionDate = nil
        try store.mainContext.save()
        XCTAssertEqual(try s.competition(for:p,year:year).membership?.level,level)
        XCTAssertEqual(try s.competition(for:p,year:year).fixtures.count,level == "domestic-first-team" ? 150:225)
        return result
    }
}
