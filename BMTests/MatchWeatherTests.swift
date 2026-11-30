import XCTest
import SwiftData
import SpriteKit
import UIKit
@testable import BM

@MainActor final class MatchWeatherTests: XCTestCase {
    func planned(_ m: CareerMatch, half: Int = 2, kind: MatchWeather.Kind = .rain, second: Bool = false) -> MatchWeather {
        MatchWeather(fixtureID: m.playerRecords!.fixtureID, date: "2026-04-07", homeID: m.playerRecords!.home.teamID,
            kind: kind, onsetHalf: half, windows: second ? [.init(half: half, pitch: 1), .init(half: 12, pitch: 1)] : [.init(half: half, pitch: 1)])
    }
    func fresh() -> CareerMatch { MatchExtraInningsTests().fresh(role: .pitcher, home: true) }
    func runToStop(_ m: inout CareerMatch) {
        for _ in 0..<1500 where !m.completed && m.weatherInputAllowed { m.step(.swing, pitchCode: nil) }
        XCTAssertNotNil(m.weather?.pending)
    }
    func testVenueOperatingTableAndAllSeasonAliases() throws {
        XCTAssertEqual(MatchWeatherVenues.outdoor.count, 32)
        XCTAssertEqual(MatchWeatherVenues.indoor.count, 2); XCTAssertEqual(MatchWeatherVenues.unknown.count, 6)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "venues", withExtension: "json", subdirectory: "MatchArt/WideStadiums"))
        let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        XCTAssertEqual(value["aliases"] as? [String: String], MatchWeatherVenues.aliases)
        for (alias, id) in MatchWeatherVenues.aliases { XCTAssertEqual(MatchWeatherVenues.isOutdoor(alias), MatchWeatherVenues.isOutdoor(id)) }
        XCTAssertFalse(MatchWeatherVenues.isOutdoor("unknown")); XCTAssertFalse(MatchWeatherVenues.isOutdoor("hs-ref-001"))
    }
    func testFrozenPlanBalancedDistributionSnowDatesAndNoGameplayRNG() throws {
        var buckets = [0,0,0,0], unavailable = 0, snow = 0
        for i in 0..<10000 {
            let f = SeasonFixture(number: i+1, date: try GameDate("2026-01-07"), homeID: "kbo-1", awayID: "sample-\(i)")
            let plan = MatchWeather.make(fixture: f)
            XCTAssertEqual(plan, MatchWeather.make(fixture: f)); try plan.validate()
            buckets[plan.kind == nil ? 0 : plan.windows.isEmpty ? 1 : plan.windows.count+1] += 1
            if plan.unavailableOnLast { unavailable += 1 }; if plan.kind == .snow { snow += 1 }
        }
        for (actual, expected) in zip(buckets, [8000,1500,400,100]) { XCTAssertEqual(Double(actual), Double(expected), accuracy: 160) }
        XCTAssertEqual(Double(unavailable), 50, accuracy: 30); XCTAssertEqual(Double(snow), 200, accuracy: 80)
        for i in 0..<100 {
            let f = SeasonFixture(number: 1, date: try GameDate("2026-06-07"), homeID: "kbo-1", awayID: "sample-\(i)")
            XCTAssertNotEqual(MatchWeather.make(fixture: f).kind, .snow)
        }
    }
    func testNaturalActivationGateAndLegacyIndoorOtherLevels() throws {
        XCTAssertTrue(MatchWeather.naturalEventsEnabled)
        let f = SeasonFixture(number: 1, date: try GameDate("2026-04-07"), homeID: "pro-comets", awayID: "pro-tides")
        var m = fresh(); let random = m.random
        m.enableWeather(fixture: f, enabled: false); XCTAssertNil(m.weather)
        m.enableWeather(fixture: f, enabled: true); XCTAssertNotNil(m.weather); XCTAssertEqual(m.random, random)
        var old = fresh(); old.half = 1; old.enableWeather(fixture: f, enabled: true); XCTAssertNil(old.weather)
        var school = fresh(); school.competition = nil; school.enableWeather(fixture: f, enabled: true); XCTAssertNil(school.weather)
        var indoor = fresh(); indoor.enableWeather(fixture: .init(number: 1, date: f.date, homeID: "pro-stars", awayID: "pro-comets"), enabled: true); XCTAssertNil(indoor.weather)
    }
    func testSafeBoundarySnapshotCountRunnersResponsibilityAndResumeDoesNotPitch() throws {
        var m = fresh(); MatchExtraInningsTests().reach(2, in: &m)
        MatchExtraInningsTests().plate("2루타", in: &m)
        m.weather = planned(m); let before = MatchPitchState(m), count = m.pitchLog!.pitches.count
        try m.advance(.pitch, pitchCode: "four-seam", control: ManualMatchInput(release: 0.68))
        XCTAssertNotNil(m.weather?.pending); XCTAssertEqual(m.pitchLog!.pitches.count, count+1)
        XCTAssertNil(before.displayMatch(m).weather?.pending)
        let pending = m, id = try XCTUnwrap(m.weather?.pending?.id)
        XCTAssertThrowsError(try m.advance(.pitch, pitchCode: "four-seam"))
        XCTAssertThrowsError(try m.resumeWeather(id: id))
        try m.acknowledgeWeather(id: id)
        XCTAssertFalse(m.weatherInputAllowed)
        try m.resumeWeather(id: id)
        XCTAssertTrue(m.weatherInputAllowed)
        XCTAssertEqual(m.random, pending.random); XCTAssertEqual(m.line, pending.line)
        XCTAssertEqual(m.runnerProfiles, pending.runnerProfiles); XCTAssertEqual(m.playerRecords, pending.playerRecords)
        XCTAssertEqual(m.balls, pending.balls); XCTAssertEqual(m.strikes, pending.strikes); XCTAssertEqual(m.fatigueCost, pending.fatigueCost)
        XCTAssertEqual(try JSONDecoder().decode(CareerMatch.self, from: JSONEncoder().encode(m)), m)
        try MatchExtraInningsTests().validate(m)
    }
    func testRepeatedStopSpacingAndAutomaticDelegationNoPopupOrRNGChange() throws {
        var m = fresh(); m.weather = planned(m, second: true)
        runToStop(&m); let first = try XCTUnwrap(m.weather?.pending)
        try m.acknowledgeWeather(id: first.id); try m.resumeWeather(id: first.id)
        runToStop(&m); let second = try XCTUnwrap(m.weather?.pending)
        XCTAssertGreaterThanOrEqual(second.half, first.half+2); XCTAssertEqual(m.weather?.stops.count, 2)
        try m.advance(.automatic)
        XCTAssertTrue(m.completed)
        XCTAssertTrue(m.weather!.stops.allSatisfy(\.resumed)); try MatchExtraInningsTests().validate(m)
    }
    func testAutomaticWeatherDoesNotChangeSameInputGameplayRNGOrStats() throws {
        var weather = fresh(), control = weather
        weather.weather = planned(weather, second: true)
        try weather.advance(.automatic); try control.advance(.automatic)
        XCTAssertEqual(weather.random, control.random); XCTAssertEqual(weather.line, control.line)
        XCTAssertEqual(weather.homeScore, control.homeScore); XCTAssertEqual(weather.awayScore, control.awayScore)
    }
    func testUnavailableCandidateIsNeverConvertedToSameDayOrInfiniteAutomaticLoop() throws {
        var m = fresh(); m.weather = planned(m); m.weather?.unavailableOnLast = true
        XCTAssertThrowsError(try m.advance(.automatic))
        XCTAssertFalse(m.weatherInputAllowed); XCTAssertFalse(m.weatherSameDayEligible)
        XCTAssertFalse(m.completed); XCTAssertEqual(m.weather?.pending?.resumed, false)
        XCTAssertThrowsError(try m.resumeWeather(id: 0))
    }
    func testWeatherLocksRunningPreparationAndResumesSameReservationWithoutPitch() throws {
        var m = MatchExtraInningsTests().fresh(role: .batter, home: false)
        MatchExtraInningsTests().reach(2, in: &m)
        for _ in 0..<24 where !m.ownAtBat { MatchExtraInningsTests().plate(in: &m) }
        XCTAssertTrue(m.ownAtBat)
        MatchExtraInningsTests().plate("볼넷", in: &m)
        XCTAssertTrue(m.canPrepareRunning)
        try m.reserveRunning(true)
        let before = m.running?.reservation, random = m.random, count = m.pitchLog!.pitches.count
        m.weather = planned(m, half: m.half)
        m.observeWeather(previousHalf: m.half, previousPitches: count-1)
        XCTAssertFalse(m.canPrepareRunning)
        XCTAssertThrowsError(try m.advanceRunning())
        try m.acknowledgeWeather(id: 0); try m.resumeWeather(id: 0)
        XCTAssertTrue(m.canPrepareRunning); XCTAssertEqual(m.running?.reservation,before)
        XCTAssertEqual(m.random,random); XCTAssertEqual(m.pitchLog!.pitches.count,count)
    }
    func testCPUStopResumesWithoutPitchThenExplicitlyContinuesToOwnInput() throws {
        var m = MatchExtraInningsTests().fresh(role: .batter, home: false)
        m.weather = planned(m, half: 3)
        runToStop(&m)
        try m.acknowledgeWeather(id: 0)
        let before = m.pitchLog!.pitches.count, random = m.random
        try m.resumeWeather(id: 0)
        XCTAssertEqual(m.pitchLog!.pitches.count,before); XCTAssertEqual(m.random,random)
        XCTAssertTrue(m.canContinueWeatherCPU)
        XCTAssertThrowsError(try m.advance(.swing))
        try m.continueWeatherCPU()
        XCTAssertFalse(m.canContinueWeatherCPU); XCTAssertTrue(m.ownAtBat || m.canPrepareRunning || m.completed)
        XCTAssertGreaterThan(m.pitchLog!.pitches.count,before)
    }
    func testApprovedBatterBorderKeepsInternalGridAndPitcherColor() throws {
        func assertColor(_ color: UIColor, _ expected: [CGFloat], file: StaticString = #filePath, line: UInt = #line) {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            XCTAssertTrue(color.getRed(&red, green:&green, blue:&blue, alpha:&alpha),file:file,line:line)
            for (actual,value) in zip([red,green,blue,alpha],expected) {
                XCTAssertEqual(actual,value,accuracy:0.00001,file:file,line:line)
            }
        }
        for role in PlayerRole.allCases {
            let scene = BallparkScene(size: CGSize(width: 320, height: 400))
            scene.configure(hand: "right", kit: 1, role: role, appearance: PlayerAppearance(kit:1))
            let grid = try XCTUnwrap(scene.childNode(withName:"pitchStrikeZone") as? SKShapeNode)
            let border = try XCTUnwrap(scene.childNode(withName:"pitchStrikeZoneBorder") as? SKShapeNode)
            let white: [CGFloat] = [1,1,1,0.8]
            assertColor(grid.strokeColor,white)
            assertColor(border.strokeColor,role == .batter ? [82/255,96/255,93/255,1] : white)
            XCTAssertEqual(grid.path?.boundingBox,border.path?.boundingBox)
        }
    }
    func testPresentationWaitPausesSkipsAndDoesNotPersistSeconds() {
        var wait = MatchWeatherWait(); wait.advance(1, active: true); XCTAssertEqual(wait.remaining, 2)
        wait.advance(1000, active: false); XCTAssertEqual(wait.remaining, 2)
        wait.advance(.nan, active: true); XCTAssertEqual(wait.remaining, 2)
        wait.skip(); XCTAssertEqual(wait.remaining, 0); wait.advance(1, active: true); XCTAssertEqual(wait.remaining, 0)
    }
    func fixture(_ role: PlayerRole, url: URL? = nil, kind: MatchWeather.Kind = .rain) throws -> (ModelContainer, CareerPlayer, CareerCalendarState, CareerMatchRecord) {
        let (store,p,s) = try CareerCalendarTests().p14FirstTeamFixture(role, url: url), c = store.mainContext
        try CalendarProgression.rest(player: p, state: s, revision: s.revision, in: c)
        let record = try CareerMatchStore.start(player: p, state: s, in: c)
        var m = try record.snapshot()
        let half = role == .pitcher ? (m.isHome ? 6 : 7) : (m.isHome ? 7 : 6)
        MatchExtraInningsTests().reach(half, in: &m)
        MatchExtraInningsTests().plate("2루타", in: &m)
        m.weather = MatchWeather(fixtureID: record.fixtureID, date: record.gameDate, homeID: m.playerRecords!.home.teamID,
            kind: kind, onsetHalf: half, windows: [.init(half: half, pitch: 1)])
        m.step(.swing, pitchCode: nil); m.finalizeAbilityExperience()
        XCTAssertNotNil(m.weather?.pending)
        record.payload = try JSONEncoder().encode(m); record.revision += 1; try c.save(); _ = try record.snapshot()
        return (store,p,s,record)
    }
    func testStoreFailedNoticeResumeDiskReopenDuplicateAndRewardOnce() throws {
        enum Failure: Error { case save }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("weather-"+UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("career.store"); var saved = Data()
        try autoreleasepool {
            let (store,p,s,r) = try fixture(.pitcher, url: url), c = store.mainContext
            let revision = r.revision, payload = r.payload, fatigue = p.fatigue, date = p.gameDate, stateRevision = s.revision
            XCTAssertThrowsError(try CareerMatchStore.weatherAction(player:p,state:s,record:r,revision:revision,event:0,resume:false,in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(r.payload,payload); XCTAssertEqual(r.revision,revision); XCTAssertEqual(p.fatigue,fatigue)
            try CareerMatchStore.weatherAction(player:p,state:s,record:r,revision:revision,event:0,resume:false,in:c)
            let acknowledged = r.payload, ackRevision = r.revision
            try CareerMatchStore.weatherAction(player:p,state:s,record:r,revision:revision,event:0,resume:false,in:c)
            XCTAssertEqual(r.revision,ackRevision)
            XCTAssertThrowsError(try CareerMatchStore.weatherAction(player:p,state:s,record:r,revision:ackRevision,event:0,resume:true,in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(r.payload,acknowledged); XCTAssertEqual(p.fatigue,fatigue); XCTAssertEqual(p.gameDate,date); XCTAssertEqual(s.revision,stateRevision)
            saved = r.payload
        }
        try autoreleasepool {
            let store = try CareerStore.makeContainer(url:url), c = store.mainContext
            let p = try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first)
            let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let r = try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first { !$0.completed })
            XCTAssertEqual(r.payload,saved)
            let m = try r.snapshot(), revision = r.revision
            try CareerMatchStore.weatherAction(player:p,state:s,record:r,revision:revision,event:0,resume:true,in:c)
            let resumed = r.payload
            try CareerMatchStore.weatherAction(player:p,state:s,record:r,revision:revision,event:0,resume:true,in:c)
            XCTAssertEqual(r.payload,resumed); XCTAssertEqual(try r.snapshot().pitchLog?.pitches.count,m.pitchLog?.pitches.count)
            XCTAssertEqual(try r.snapshot().playerRecords,m.playerRecords)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            let result = r.payload, fatigue = p.fatigue, contact = p.contact
            XCTAssertTrue(r.completed)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
            XCTAssertEqual(r.payload,result); XCTAssertEqual(p.fatigue,fatigue); XCTAssertEqual(p.contact,contact)
        }
    }
    func testResumedBenchExitRepeatedGamesKeepAllLedgers() throws {
        for i in 0..<64 {
            print("P13 weather compatibility probe",i)
            try MatchBenchTests().testAdditionalProposalSaveFailureRetryDiskReopenAndDateCarryKeepOneReceipt()
        }
    }
    func testPrepareWeatherOrdinaryRoleEntryFixtures() throws {
        for (i, role) in PlayerRole.allCases.enumerated() {
            let session = String(format:"B278B278-2026-4130-8000-%012d",i+1)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-career-"+session+".store")
            for suffix in ["","-wal","-shm"] { try? FileManager.default.removeItem(atPath: url.path+suffix) }
            _ = try fixture(role,url:url,kind:role == .batter ? .rain : .snow)
        }
    }
}

@MainActor final class MatchWeatherTerminationTests: XCTestCase {
    enum Failure: Error { case save }
    func secondWindow(_ half: Int) throws -> CareerMatch {
        var m = MatchExtraInningsTests().fresh()
        m.continuationVersion = 1
        m.weather = MatchWeather(version:2,fixtureID:m.playerRecords!.fixtureID,date:"2026-04-07",homeID:"kbo-1",
            kind:.rain,onsetHalf:2,windows:[.init(half:2,pitch:1),.init(half:half,pitch:1)],unavailableOnLast:true)
        MatchWeatherTests().runToStop(&m)
        try m.acknowledgeWeather(id:0);try m.resumeWeather(id:0)
        MatchExtraInningsTests().reach(4,in:&m)
        while m.awayScore < m.homeScore { MatchExtraInningsTests().plate("홈런",in:&m) }
        MatchExtraInningsTests().reach(5,in:&m)
        while m.homeScore < m.awayScore { MatchExtraInningsTests().plate("홈런",in:&m) }
        MatchExtraInningsTests().reach(half,in:&m)
        return m
    }
    func testWeatherClosesOnlyCompletedBothTeamAttacksAndKeepsFutureInningsBlank() throws {
        for half in [13,15] {
            var m = try secondWindow(half)
            MatchExtraInningsTests().plate("홈런",in:&m)
            for _ in 0..<2 {MatchExtraInningsTests().plate(in:&m)}
            let before = m.pitchLog!.pitches.count
            MatchExtraInningsTests().plate(in:&m)
            m.observeWeather(previousHalf:half,previousPitches:before)
            XCTAssertTrue(m.completed);XCTAssertEqual(m.weather?.endedHalf,half+1)
            XCTAssertNil(m.weather?.pending);XCTAssertEqual(m.inningScores?.away[(half+1)/2],nil)
            try MatchExtraInningsTests().validate(m)
        }
    }
    func testNineCompleteTieEndsBeforeTenButMidInningAndEightTieCarry() throws {
        for half in [15,17] {
            var m = try secondWindow(half)
            for _ in 0..<2 {MatchExtraInningsTests().plate(in:&m)}
            let before=m.pitchLog!.pitches.count
            MatchExtraInningsTests().plate(in:&m);m.observeWeather(previousHalf:half,previousPitches:before)
            XCTAssertEqual(m.completed,half == 17)
            XCTAssertEqual(m.weather?.needsCarry,half == 15)
            if half == 17 { XCTAssertEqual(m.displayedInnings,9);XCTAssertEqual(m.inningScores?.away.count,9) }
            try MatchExtraInningsTests().validate(m)
        }
        var m = try secondWindow(13)
        MatchExtraInningsTests().plate("홈런",in:&m)
        let before=m.pitchLog!.pitches.count
        MatchExtraInningsTests().plate(in:&m);m.observeWeather(previousHalf:13,previousPitches:before)
        XCTAssertFalse(m.completed);XCTAssertTrue(m.weather!.needsCarry)
        let count=m.pitchLog!.pitches.count,random=m.random
        try m.advance(.automatic)
        XCTAssertEqual(m.pitchLog!.pitches.count,count);XCTAssertEqual(m.random,random)
    }
    func testNormalWalkoffWinsBeforeWeatherAndV1DoesNotAcquireTerminalRules() throws {
        var m = try secondWindow(17)
        let before=m.pitchLog!.pitches.count
        MatchExtraInningsTests().plate("홈런",in:&m);m.observeWeather(previousHalf:17,previousPitches:before)
        XCTAssertTrue(m.completed);XCTAssertNil(m.weather?.endedHalf);XCTAssertEqual(m.weather?.stops.count,1)
        var old = try secondWindow(13);old.weather?.version=1
        let data=try JSONEncoder().encode(old);XCTAssertEqual(try JSONDecoder().decode(CareerMatch.self,from:data),old)
    }
    func testWinterSnowOnlyAndRainRemainsPossibleEveryMonth() throws {
        for month in 1...12 {
            var rain=0,snow=0
            for i in 0..<500 {
                let f=SeasonFixture(number:i+1,date:try GameDate(String(format:"2026-%02d-07",month)),homeID:"kbo-1",awayID:"winter-\(i)")
                let p=MatchWeather.make(fixture:f)
                rain += p.kind == .rain ? 1:0;snow += p.kind == .snow ? 1:0
                XCTAssertEqual(p,MatchWeather.make(fixture:f))
            }
            XCTAssertGreaterThan(rain,0)
            if [11,12,1,2,3].contains(month) {XCTAssertGreaterThan(snow,0)} else {XCTAssertEqual(snow,0)}
        }
    }
    func carryFixture(_ role: PlayerRole, url: URL? = nil) throws -> (ModelContainer,CareerPlayer,CareerCalendarState,CareerMatchRecord) {
        let (store,p,s,r)=try MatchWeatherTests().fixture(role,url:url)
        var m=try r.snapshot();m.weather?.version=2;m.weather?.unavailableOnLast=true
        m.weather?.stops[0].disposition = .carry
        r.payload=try JSONEncoder().encode(m);try store.mainContext.save()
        return (store,p,s,r)
    }
    func testPersonalCarryRollbackScheduleRecoveryReopenAndRewardOnce() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("terminal-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store");var saved=Data();var resume=""
        try autoreleasepool {
            let (store,p,s,r)=try carryFixture(.pitcher,url:url),c=store.mainContext
            let old=r.payload,fatigue=p.fatigue,revision=r.revision
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:revision,input:.automatic,in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(r.payload,old);XCTAssertEqual(p.fatigue,fatigue)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            let m=try r.snapshot();XCTAssertFalse(r.completed);XCTAssertEqual(m.continuation?.phase,.scheduled)
            resume=try XCTUnwrap(m.continuation?.resumeDate);saved=r.payload
            XCTAssertTrue(try CareerMatchStore.daySettled(r,on:p.gameDate))
            XCTAssertEqual(m.weather?.pending?.disposition,.carry)
        }
        try autoreleasepool {
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first)
            let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first {!$0.completed})
            XCTAssertEqual(r.payload,saved)
            while p.gameDate < resume {try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)}
            _ = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:c)
            XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c))
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let before=try r.snapshot(),cost=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(try r.snapshot(),before);XCTAssertEqual(p.fatigue,cost)
            try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c)
            XCTAssertEqual(try r.snapshot().pitchLog,before.pitchLog);XCTAssertEqual(try r.snapshot().random,before.random)
            XCTAssertNil(try r.snapshot().weather?.pending)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            XCTAssertTrue(r.completed)
            let result=r.payload,fatigue=p.fatigue,contact=p.contact
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
            XCTAssertEqual(r.payload,result);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(p.contact,contact)
        }
    }
}

@MainActor extension MatchWeatherTerminationTests {
    func testAutomaticCarryIsPendingWithoutInventedScoreAndDaySaveRollsBack() throws {
        let (store,p,s,r)=try MatchWeatherTests().fixture(.batter),c=store.mainContext
        var own=try r.snapshot();own.weather=nil;r.payload=try JSONEncoder().encode(own);try c.save()
        try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
        let date=try GameDate(p.gameDate),plan=try s.competition(for:p,year:date.year)
        let fixture=try XCTUnwrap(plan.fixtures.first {$0.date == date && !$0.includes(plan.teamID) && MatchWeatherVenues.isOutdoor($0.homeID)})
        let weather=MatchWeather(version:2,fixtureID:fixture.id,date:fixture.date.description,homeID:fixture.homeID,
            kind:.rain,onsetHalf:2,windows:[.init(half:2,pitch:1)],unavailableOnLast:true)
        var m=try AutomaticLeagueStore.simulate(playerID:p.id,fixture:fixture,competition:plan.membership!.level,weather:weather)
        XCTAssertFalse(m.completed);XCTAssertTrue(m.weather!.needsCarry)
        _ = try m.holdWeather(fixture:fixture,date:p.gameDate,fatigue:0)
        let row=try CareerLeagueGameRecord(playerID:p.id,fixture:fixture,competition:plan.membership!.level,match:m)
        c.insert(row);try AutomaticLeagueStore.scheduleWeatherGames(player:p,state:s,date:date,in:c);try c.save()
        let scheduled=try row.snapshot(),resume=try XCTUnwrap(scheduled.continuation?.resumeDate)
        XCTAssertFalse(try AutomaticLeagueStore.records(playerID:p.id,in:c).contains {$0.key == row.key})
        while p.gameDate < resume {try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)}
        let league=try AnnualLeagueStore.load(player:p,state:s,year:date.year,in:c)
        XCTAssertTrue(league.pendingIDs.contains(fixture.id));XCTAssertFalse(league.results.contains {$0.fixture.id == fixture.id})
        let old=row.payload,oldDate=p.gameDate,fatigue=p.fatigue,revision=s.revision,contact=p.contact
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,in:c,save:{_ in throw Failure.save}))
        XCTAssertEqual(row.payload,old);XCTAssertEqual(p.gameDate,oldDate);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
        XCTAssertTrue(try row.snapshot().completed);XCTAssertEqual(row.gameDate,date.description);XCTAssertEqual(row.fixtureID,fixture.id)
        XCTAssertEqual(p.contact,contact)
        let finished=try AnnualLeagueStore.load(player:p,state:s,year:date.year,in:c)
        XCTAssertFalse(finished.pendingIDs.contains(fixture.id));XCTAssertEqual(finished.results.filter {$0.fixture.id == fixture.id}.count,1)
        XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,in:c).filter {$0.key == row.key}.count,1)
    }
    func testSavedVersionOneSnowRemainsReadableWithoutChangingNewSeasonRules() throws {
        var old=MatchWeather(fixtureID:"old",date:"2026-06-01",homeID:"kbo-1",kind:.snow,windows:[])
        try old.validate()
        old.version=2;XCTAssertThrowsError(try old.validate())
    }
}

@MainActor extension MatchWeatherTerminationTests {
    func endingFixture(_ role: PlayerRole, url: URL) throws {
        let (store,p,s,r)=try MatchWeatherTests().fixture(role,url:url),c=store.mainContext
        var m=try r.snapshot(),first=m.weather!.stops[0]
        first.noticeSeen=true;first.resumed=true
        let firstWindow=m.weather!.windows[0]
        m.weather=nil;MatchExtraInningsTests().reach(13,in:&m)
        if m.homeScore == m.awayScore {MatchExtraInningsTests().plate("홈런",in:&m)}
        for _ in 0..<2 {MatchExtraInningsTests().plate(in:&m)}
        m.weather=MatchWeather(version:2,fixtureID:r.fixtureID,date:r.gameDate,homeID:m.playerRecords!.home.teamID,
            kind:.rain,onsetHalf:firstWindow.half,windows:[firstWindow,.init(half:13,pitch:1)],unavailableOnLast:true,stops:[first])
        var selected: UInt64?
        for seed in UInt64(1)...200 {
            var probe=m;probe.random=seed
            if probe.canContinueWeatherCPU {try probe.continueWeatherCPU()} else {try probe.advance(.automatic)}
            if probe.weather?.endedHalf == 14 {selected=seed;break}
        }
        m.random=try XCTUnwrap(selected);m.finalizeAbilityExperience()
        r.payload=try JSONEncoder().encode(m);r.revision += 1;try c.save();_ = try r.snapshot()
        XCTAssertFalse(r.completed);XCTAssertTrue(s.hasAction(on:p.gameDate))
    }
    func testPrepareWeatherTerminalOrdinaryFixtures() throws {
        for (i,role) in PlayerRole.allCases.enumerated() {
            for ending in [false,true] {
                let session=String(format:ending ? "B280B280-2026-4130-8000-%012d":"B279B279-2026-4130-8000-%012d",i+1)
                let url=FileManager.default.temporaryDirectory.appendingPathComponent("live-career-"+session+".store")
                for suffix in ["","-wal","-shm"] {try? FileManager.default.removeItem(atPath:url.path+suffix)}
                if ending {try endingFixture(role,url:url)} else {
                    let (store,p,s,r)=try carryFixture(role,url:url)
                    try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:store.mainContext)
                    XCTAssertNotNil(try r.snapshot().continuation?.resumeDate)
                }
            }
        }
    }
}

@MainActor extension MatchWeatherTerminationTests {
    func testAutomaticCarryResumeKeepsSameGameplayRandomStream() throws {
        for role in PlayerRole.allCases {
            var weather=MatchExtraInningsTests().fresh(role:role,home:true),control=weather
            weather.weather=MatchWeather(version:2,fixtureID:weather.playerRecords!.fixtureID,date:"2026-04-07",homeID:"kbo-1",kind:.rain,
                onsetHalf:2,windows:[.init(half:2,pitch:1)],unavailableOnLast:true)
            try weather.advance(.automatic);XCTAssertTrue(weather.weather!.needsCarry)
            weather.resumeCarriedWeather();try weather.advance(.automatic);try control.advance(.automatic)
            XCTAssertEqual(weather.random,control.random);XCTAssertEqual(weather.line,control.line)
            XCTAssertEqual(weather.homeScore,control.homeScore);XCTAssertEqual(weather.awayScore,control.awayScore)
        }
    }
    func testAutomaticAssignmentsProtectExistingReservationsAndOriginalDateOrder() throws {
        let (store,p,s)=try CareerCalendarTests().p14FirstTeamFixture(.batter),c=store.mainContext
        let day=try GameDate(p.gameDate),plan=try s.competition(for:p,year:day.year)
        let original=try XCTUnwrap(plan.fixtures.first {$0.date == day && !$0.includes(plan.teamID) && MatchWeatherVenues.isOutdoor($0.homeID)})
        var rows:[CareerLeagueGameRecord]=[]
        for offset in [0,6] {
            let f=SeasonFixture(number:offset+1,date:day.adding(days:offset),homeID:original.homeID,awayID:original.awayID)
            let weather=MatchWeather(version:2,fixtureID:f.id,date:f.date.description,homeID:f.homeID,kind:.rain,
                onsetHalf:2,windows:[.init(half:2,pitch:1)],unavailableOnLast:true)
            var m=try AutomaticLeagueStore.simulate(playerID:p.id,fixture:f,competition:plan.membership!.level,weather:weather)
            _ = try m.holdWeather(fixture:f,date:f.date.description,fatigue:0)
            let row=try CareerLeagueGameRecord(playerID:p.id,fixture:f,competition:plan.membership!.level,match:m);c.insert(row);rows.append(row)
        }
        let today=day.adding(days:7)
        try AutomaticLeagueStore.scheduleWeatherGames(player:p,state:s,date:today,in:c)
        let first=try XCTUnwrap(rows[0].snapshot().continuation?.resumeDate),second=try XCTUnwrap(rows[1].snapshot().continuation?.resumeDate)
        XCTAssertLessThan(first,second)
        let payloads=rows.map(\.payload)
        try AutomaticLeagueStore.scheduleWeatherGames(player:p,state:s,date:today,in:c)
        XCTAssertEqual(rows.map(\.payload),payloads)
        for date in [first,second] {
            XCTAssertFalse(plan.fixtures.contains {$0.date.description == date && ($0.includes(original.homeID) || $0.includes(original.awayID))})
        }
    }
}
