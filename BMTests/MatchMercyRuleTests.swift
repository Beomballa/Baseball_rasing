import XCTest
import SwiftData
@testable import BM

@MainActor final class MatchMercyRuleTests: XCTestCase {
    func fresh() -> CareerMatch {
        var m = MatchExtraInningsTests().fresh("highschool")
        m.competition = nil
        m.enableMercyRule(competition: "highschool")
        return m
    }
    func plate(_ result: String = "삼진", in m: inout CareerMatch) { MatchExtraInningsTests().plate(result, in: &m) }
    func reach(_ half: Int, in m: inout CareerMatch) { MatchExtraInningsTests().reach(half, in: &m) }
    func validate(_ m: CareerMatch) throws { try MatchExtraInningsTests().validate(m) }

    func testBothTeamsFinishSevenAndEightOnlyAtTenRunDifference() throws {
        for inning in [7, 8] { for home in [false, true] {
            var m = fresh(); reach((inning - 1) * 2 + (home ? 1 : 0), in: &m)
            for _ in 0..<10 { plate("홈런", in: &m) }
            XCTAssertFalse(m.completed)
            if !home { reach(inning * 2 - 1, in: &m) }
            plate(in: &m); plate(in: &m)
            XCTAssertFalse(m.completed); plate(in: &m)
            XCTAssertTrue(m.completed); XCTAssertEqual(m.half, inning * 2)
            XCTAssertEqual(m.mercyRule?.endedHalf, inning * 2)
            XCTAssertNil(m.inningScores?.away[inning]); try validate(m)
        } }
        var m = fresh(); reach(12, in: &m)
        for _ in 0..<10 { plate("홈런", in: &m) }
        reach(13, in: &m); plate("홈런", in: &m); reach(14, in: &m)
        XCTAssertFalse(m.completed); XCTAssertEqual(m.awayScore - m.homeScore, 9); XCTAssertNil(m.mercyRule?.endedHalf)
        try validate(m)
    }

    func testSixthAndLegacyOrNonSchoolMatchesDoNotFinishEarly() throws {
        var m = fresh(); reach(10, in: &m)
        for _ in 0..<10 { plate("홈런", in: &m) }
        reach(12, in: &m); XCTAssertFalse(m.completed); try validate(m)
        for level in ["highschool", "college", "domestic-development", "domestic-first-team"] {
            var old = MatchExtraInningsTests().fresh(level)
            if level == "highschool" { old.competition = nil }
            if level != "highschool" { old.enableMercyRule(competition: level) }
            XCTAssertNil(old.mercyRule)
            reach(12, in: &old); for _ in 0..<10 { plate("홈런", in: &old) }; reach(14, in: &old)
            XCTAssertFalse(old.completed); try validate(old)
        }
    }

    func testSnapshotReopenAndBlankFutureInningsDoNotRevealColdBeforeFinalOut() throws {
        var m = fresh(); reach(12, in: &m)
        for _ in 0..<10 { plate("홈런", in: &m) }; reach(13, in: &m); plate(in: &m); plate(in: &m)
        let before = MatchPitchState(m), rng = m.random
        XCTAssertNil(MatchBroadcastData.extraNotice(m)); plate(in: &m)
        let restored = try JSONDecoder().decode(CareerMatch.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(restored, m); XCTAssertEqual(m.random, rng)
        XCTAssertTrue(MatchPitchState(m).expectedCompletion())
        XCTAssertEqual(MatchBroadcastData.inningMark(m, home: false, inning: 8), "")
        XCTAssertEqual(MatchBroadcastData.inningDescription(m, home: true, inning: 9), "9회 미진행")
        let historical = before.displayMatch(m)
        XCTAssertFalse(historical.completed); XCTAssertNil(historical.mercyRule?.endedHalf)
        XCTAssertNil(MatchBroadcastData.extraNotice(historical)); try validate(restored)
        var invalid = restored; invalid.mercyRule?.endedHalf = 12
        XCTAssertThrowsError(try invalid.validateMercyRule())
    }

    func testOfficialCorrectionClosesBeforeMercyAndIsNotAppliedTwice() throws {
        var m = fresh(); reach(12, in: &m)
        for _ in 0..<12 { plate("홈런", in: &m) }; reach(13, in: &m)
        // 원장 분류 검사는 기존 공식 정정의 확정 타구 입력을 재사용한다.
        try MatchOfficialReviewTests().errorPlate(&m)
        XCTAssertNotNil(m.officialReview?.pending)
        plate(in: &m); plate(in: &m); plate(in: &m)
        XCTAssertTrue(m.completed); XCTAssertNil(m.officialReview?.pending)
        XCTAssertEqual(m.officialReview?.changes.count, 1)
        let saved = m; m.closeOfficialReview(); m.finishMercyHalf(); XCTAssertEqual(m, saved)
        try m.validateOfficialReviews(); try m.playerRecords?.validate(match: m)
    }

    func fixture(_ role: PlayerRole = .batter, url: URL? = nil) throws -> (ModelContainer, CareerPlayer, CareerCalendarState) {
        let store = try url.map { try CareerStore.makeContainer(url: $0) } ?? CareerStore.makeContainer(inMemory: true)
        var draft = PlayerDraft(); draft.name = "콜드선수"; draft.schoolID = "hs-ref-001"; draft.role = role
        let p = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: store.mainContext, currentLeagueRules: false)
        let s = try XCTUnwrap(store.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first)
        p.gameDate = "2026-04-01"; try store.mainContext.save()
        return (store, p, s)
    }
    func prepare(_ m: inout CareerMatch) {
        reach(12, in: &m)
        while m.awayScore - m.homeScore < 20 { plate("홈런", in: &m) }
        reach(13, in: &m); plate(in: &m); plate(in: &m); m.finalizeAbilityExperience()
        m.observeNPCWorkloadAtActiveDate()
    }
    func testProductionStartFailedCompletionRollbackDiskReopenAndRewardOnce() throws {
        enum Failure: Error { case save }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mercy-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("career.store")
        var owner = UUID(), payload = Data()
        try autoreleasepool {
            let (store,p,s) = try fixture(url:url), c = store.mainContext; owner = p.id
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let r = try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertEqual(try r.snapshot().mercyRule?.version,1)
            var m = try r.snapshot(); prepare(&m); r.payload = try JSONEncoder().encode(m); r.revision += 1; try c.save()
            _ = try r.snapshot(); payload = r.payload
            let fatigue=p.fatigue,contact=p.contact,revision=r.revision
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:revision,input:.automatic,in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(r.payload,payload); XCTAssertEqual(p.fatigue,fatigue); XCTAssertEqual(p.contact,contact)
        }
        try autoreleasepool {
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id==owner})
            let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID==owner})
            let r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first {$0.playerID==owner})
            XCTAssertEqual(r.payload,payload)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            XCTAssertTrue(r.completed); XCTAssertNotNil(try r.snapshot().mercyRule?.endedHalf)
            let saved=r.payload,growth=p.contact,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
            XCTAssertEqual(r.payload,saved); XCTAssertEqual(p.contact,growth); XCTAssertEqual(p.fatigue,fatigue)
        }
    }

    func testAutomaticSchoolAndOtherCompetitionSnapshotsUseTheirFrozenRules() throws {
        for level in ["highschool", "college", "domestic-first-team"] {
            let f=SeasonFixture(number:1,date:try GameDate("2026-04-01"),homeID:"hs-ref-001",awayID:"hs-ref-002")
            let m=try AutomaticLeagueStore.simulate(playerID:UUID(),fixture:f,competition:level)
            XCTAssertEqual(m.mercyRule != nil,level == "highschool"); XCTAssertTrue(m.completed)
            try m.validateMercyRule(); try m.inningScores?.validate(match:m)
        }
    }

    func testPrepareMercyOrdinaryRoleEntryFixtures() throws {
        for (i,role) in PlayerRole.allCases.enumerated() {
            let session=String(format:"B277B277-2026-4130-8000-%012d",i+1)
            let url=FileManager.default.temporaryDirectory.appendingPathComponent("live-career-"+session+".store")
            for suffix in ["","-wal","-shm"] {try? FileManager.default.removeItem(atPath:url.path+suffix)}
            let (store,p,s)=try fixture(role,url:url),c=store.mainContext
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let r=try CareerMatchStore.start(player:p,state:s,in:c)
            var m=try r.snapshot();prepare(&m)
            r.payload=try JSONEncoder().encode(m);r.revision += 1;try c.save();_ = try r.snapshot()
        }
    }

    func testAppealCreditChangesTenRunBoundaryBeforeMercyDecision() {
        let departure = MatchAppealDeparture(from: 3, at: 1.2, retouchedAt: nil, noticedAt: 2)
        for selected in [false, true] {
            let attempt = MatchAppealAttempt(from: 3, base: 3, receiver: 4, releaseAt: 4.55, ballAt: 4.95, at: 5.05)
            let ruling = MatchAppealRules.adjudicate(outsBefore: 1, touchedAt: 1.85,
                departures: [departure], attempts: selected ? [attempt] : [], closedAt: 8, goals: [(3, 3.7)])
            // 어필의 확정 득점을 받는 종료 경계 단위 검사다. 가짜 선수 기록을 저장하지 않는다.
            var m = fresh(); m.half = 14; m.awayScore = 10; m.homeScore = ruling.runs
            m.finishMercyHalf()
            XCTAssertEqual(m.mercyRule?.endedHalf != nil, selected)
            XCTAssertEqual(m.shouldFinish, selected)
        }
    }

    func testRunningThirdOutCanCloseMercyWithoutAnotherPlate() throws {
        var m = fresh(); reach(12, in: &m)
        for _ in 0..<10 { plate("홈런", in: &m) }; reach(13, in: &m)
        plate("볼넷", in: &m); plate(in: &m); plate(in: &m)
        let runner = try XCTUnwrap(m.runnerProfiles?[0])
        m.runnerProfiles?[0] = FieldRunnerProfile(speed: 0, responsiblePitcher: runner.responsiblePitcher, id: runner.id)
        let before = MatchPitchState(m), orders = m.homeOrder + m.awayOrder
        let play = try XCTUnwrap(MatchRunningRules.play(match: m, kind: .steal, id: "running:1", aggressive: true))
        XCTAssertEqual(play.outsAdded, 1)
        m.applyRunning(play, before: before, movement: before)
        XCTAssertTrue(m.completed); XCTAssertEqual(m.mercyRule?.endedHalf, 14)
        XCTAssertEqual(m.homeOrder + m.awayOrder, orders)
        try m.validateMercyRule(); try m.inningScores?.validate(match: m)
    }

    func testSchoolReferenceSeparatesMercyFromFrozenEnvironment() throws {
        let values = try XCTUnwrap(PlayerArchetype.choices(for: .batter).first?.values)
        let roster = MatchNPCFielders.make(year: 2026, competition: "highschool", homeID: "hs-ref-001", awayID: "hs-ref-002")
        let m = ScoutingReferenceSimulation.fixture(role: .batter, position: "SS", values: values, seed: 93, home: false,
            tracked: true, battedBallVersion: 1, npcFieldersVersion: 1, assessmentRoster: roster, npcAttackVersion: 2,
            pitchEventsVersion: 1, runningVersion: 1, fieldReviewVersion: 1, specialRulesVersion: 1,
            appealRulesVersion: 1, officialReviewVersion: 1, benchVersion: 1, mercyRuleVersion: 1)
        let environment = try XCTUnwrap(m.scoutingEnvironment)
        XCTAssertTrue(environment.contains("-mercy1-"))
        var legacy = m; legacy.mercyRule = nil
        XCTAssertNotEqual(legacy.scoutingEnvironment, environment)
        let reference = try XCTUnwrap(ScoutingReferenceSimulation.make(environment: environment, role: .batter, position: "SS"))
        XCTAssertEqual(reference.environment, environment); try reference.validate()
    }
}
