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
        try m.observeNPCWorkload(on:record.gameDate)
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
        try m.observeNPCWorkload(on:r.gameDate)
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

/// 희귀 날씨의 계획 비율과 실제 달력의 도달·이월을 분리하는 선택 실행 검증이다.
@MainActor final class WeatherSeasonValidationTests: XCTestCase {
    enum Failure: Error { case save }
    let levels = ["domestic-first-team", "npb-first-team", "mlb-first-team"]
    func report(_ name: String, _ value: [String:Any]) throws {
        let data = try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])
        print("WEATHER_SEASON_REPORT " + name + " " + String(decoding:data,as:UTF8.self))
        let attachment = XCTAttachment(data:data,uniformTypeIdentifier:"public.json")
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    func mark(_ value: String) {
        print("WEATHER_SEASON_PROGRESS \(ProcessInfo.processInfo.systemUptime) \(value)"); fflush(nil)
    }
    func testPlanDistribution100000UniqueFixturesAndSeasonBoundaries() throws {
        let start = ProcessInfo.processInfo.systemUptime
        var buckets = [0,0,0,0], winterBuckets = [0,0], candidates = 0, ids = Set<String>()
        var windows = [0,0], months: [Int:[Int]] = [:]
        for i in 0..<100000 {
            let month = i % 12 + 1, year = 2026 + i / 1200
            let f = SeasonFixture(number:i+1,date:try GameDate(String(format:"%04d-%02d-%02d",year,month,1+(i/12)%28)),
                                  homeID:MatchWeatherVenues.outdoor.sorted()[i % 32],awayID:"plan-sample-\(i)")
            XCTAssertTrue(ids.insert(f.id).inserted)
            let p = MatchWeather.make(fixture:f); try p.validate()
            XCTAssertEqual(p,MatchWeather.make(fixture:f))
            let bucket = p.kind == nil ? 0 : p.windows.isEmpty ? 1 : p.windows.count+1
            buckets[bucket] += 1
            if p.unavailableOnLast { candidates += 1 }
            if p.kind != nil {
                if [11,12,1,2,3].contains(month) { winterBuckets[p.kind == .snow ? 1:0] += 1 }
                else { XCTAssertNotEqual(p.kind,.snow) }
            }
            var row = months[month] ?? [0,0,0]; row[0] += 1; row[1] += p.kind == .rain ? 1:0; row[2] += p.kind == .snow ? 1:0; months[month] = row
            for (j,w) in p.windows.enumerated() { windows[j] += 1; XCTAssertTrue((j == 0 ? 2...9:12...17).contains(w.half)) }
        }
        for (n,p) in zip(buckets,[0.80,0.15,0.04,0.01]) {
            XCTAssertEqual(Double(n)/100000,p,accuracy:5*sqrt(p*(1-p)/100000))
        }
        XCTAssertEqual(Double(candidates)/100000,0.005,accuracy:5*sqrt(0.005*0.995/100000))
        XCTAssertEqual(Double(winterBuckets[1])/Double(winterBuckets.reduce(0,+)),0.1,accuracy:0.02)
        try report("plan-100000",["scope":"synthetic independent fixture-ID plans; not played seasons","count":ids.count,
            "buckets":buckets,"unavailableCandidates":candidates,"winterRainSnow":winterBuckets,"windows":windows,
            "months":Dictionary(uniqueKeysWithValues:months.map {(String($0.key),$0.value)}),"seconds":ProcessInfo.processInfo.systemUptime-start])
    }
    func natural(_ level: String, cohort: Int, forcedTail: Bool = false,
                 audit: (([CareerMatch],Int) throws -> Void)? = nil) throws {
        guard ProcessInfo.processInfo.environment["BM_WEATHER_SEASON"] == "1" else { throw XCTSkip("Set BM_WEATHER_SEASON=1 for full daily-calendar seasons") }
        let start = ProcessInfo.processInfo.systemUptime
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WeatherSeasonValidation/\(level)-\(cohort)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let url = folder.appendingPathComponent("career.store")
        // 리그별 타자 한 시즌과 투수 아홉 시즌으로 양 역할을 확인하고 희귀 날씨 표본을 넓힌다.
        let role: PlayerRole = cohort == 0 ? .batter:.pitcher
        mark("fixture \(level) \(cohort)")
        let saved = try autoreleasepool { () throws -> (UUID,Int,Int,[String:Data],String) in
            let (store,p,s) = try CareerCalendarTests().weatherSeasonFixture(level:level,role:role,cohort:cohort,url:url), c = store.mainContext
            let year = try GameDate(p.gameDate).year, plan = try s.competition(for:p,year:year)
            let finalDay = try XCTUnwrap(plan.fixtures.map(\.date).max())
            let id = p.id
            let historical = Set(try c.fetch(FetchDescriptor<CareerMatchRecord>()).map(\.key))
            var daily: [[String:Any]] = [], maxPending = 0, slowest = 0.0, maxWait = 0
            var reservationChecks = 0
            var tailRow: CareerLeagueGameRecord?, tailEvidence: MatchEligibilityJournal?
            mark("begin \(level) \(cohort) \(year) \(id) \(folder.path)")
            for day in 0..<400 {
                let tick = ProcessInfo.processInfo.systemUptime, date = p.gameDate
                try autoreleasepool {
                    if forcedTail, date == finalDay.description {
                        let f = try XCTUnwrap(plan.fixtures.first { $0.date == finalDay && !$0.includes(plan.teamID) && MatchWeatherVenues.isOutdoor($0.homeID) })
                        let w = MatchWeather(version:2,fixtureID:f.id,date:f.date.description,homeID:f.homeID,kind:.rain,
                            onsetHalf:2,windows:[.init(half:2,pitch:1)],unavailableOnLast:true)
                        var m = try AutomaticLeagueStore.simulate(playerID:p.id,fixture:f,competition:level,weather:w)
                        _ = try m.holdWeather(fixture:f,date:date,fatigue:0)
                        tailEvidence = try XCTUnwrap(m.eligibility);m.eligibility = nil
                        let row = try CareerLeagueGameRecord(playerID:p.id,fixture:f,competition:level,match:m)
                        c.insert(row);tailRow = row;try c.save()
                    }
                    if forcedTail, date == String(format:"%04d-10-02",year), let row = tailRow {
                        var m = try row.snapshot();m.eligibility = tailEvidence;row.payload = try JSONEncoder().encode(m)
                        try AutomaticLeagueStore.scheduleWeatherGames(player:p,state:s,date:GameDate(date),in:c);try c.save()
                        XCTAssertEqual(try row.snapshot().continuation?.resumeDate,date)
                    }
                    if try CalendarProgression.hasGameToday(player:p,state:s) {
                        if !s.hasAction(on:p.gameDate) { try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c) }
                        let r = try CareerMatchStore.start(player:p,state:s,in:c)
                        if try r.snapshot().continuation?.phase == .scheduled {
                            _ = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:c)
                            try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c)
                        }
                        for _ in 0..<4 where !(try CareerMatchStore.daySettled(r,on:p.gameDate)) {
                            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
                        }
                        XCTAssertTrue(try CareerMatchStore.daySettled(r,on:p.gameDate))
                    }
                    try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
                }
                let personal = try c.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate { $0.playerID == id }))
                    .filter { !historical.contains($0.key) }
                let automatic = try AutomaticLeagueStore.records(playerID:id,year:year,includePending:true,in:c)
                let pendingOwn = personal.filter { !$0.completed }
                let weatherRows = automatic.filter { $0.rulesVersion == "native-league-weather-v2" }
                let pendingOther = try weatherRows.filter { !(try $0.snapshot()).completed }
                maxPending = max(maxPending,pendingOwn.count+pendingOther.count)
                if forcedTail, try GameDate(p.gameDate) > finalDay, !pendingOther.isEmpty {
                    XCTAssertFalse(try CareerSeasonStore.load(player:p,state:s,year:year,in:c).finalized)
                    let history = try CareerPathStore.record(player:p,calendar:s,in:c)?.snapshot(player:p,calendar:s)
                    XCTAssertNil(history?.seasonAwards?.first {$0.year == year})
                }
                var reservations: [String:Set<String>] = [:]
                let snapshots = try pendingOwn.map { try $0.snapshot() } + pendingOther.map { try $0.snapshot() }
                for m in snapshots {
                    if let v = m.continuation, let resume = v.resumeDate {
                        for team in [v.homeID,v.awayID] {
                            XCTAssertTrue(reservations[team,default:[]].insert(resume).inserted)
                            XCTAssertFalse(plan.fixtures.contains { $0.includes(team) && $0.date.description == resume })
                            reservationChecks += 1
                        }
                        maxWait = max(maxWait,try GameDate(v.originalDate).days(to:GameDate(resume)))
                    }
                }
                let elapsed = ProcessInfo.processInfo.systemUptime-tick; slowest = max(slowest,elapsed)
                daily.append(["date":date,"seconds":elapsed,"own":personal.count,"other":automatic.count,
                              "pending":pendingOwn.count+pendingOther.count])
                if day.isMultiple(of:14) || elapsed > 5 { mark("day \(level) \(cohort) \(date) \(elapsed) pending=\(pendingOwn.count+pendingOther.count)") }
                if try GameDate(p.gameDate) > finalDay, pendingOwn.isEmpty, pendingOther.isEmpty { break }
                if day == 399 { XCTFail("Season did not settle within diagnostic 400-day bound") }
            }
            let personal = try c.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate { $0.playerID == id })).filter { !historical.contains($0.key) }
            let automatic = try AutomaticLeagueStore.records(playerID:id,year:year,includePending:true,in:c)
            XCTAssertEqual(personal.count+automatic.count,plan.fixtures.count)
            XCTAssertTrue(personal.allSatisfy(\.completed))
            let summary = try CareerSeasonStore.load(player:p,state:s,year:year,in:c)
            XCTAssertTrue(summary.finalized); XCTAssertTrue(summary.league.pendingIDs.isEmpty)
            XCTAssertEqual(summary.league.results.count,plan.fixtures.count)
            let byFixture = Dictionary(uniqueKeysWithValues:plan.fixtures.map {($0.id,$0)})
            var games: [[String:Any]] = []
            var playedDates: [String:[String:String]] = [:]
            for row in personal { _ = try row.snapshot() }
            for row in automatic { _ = try row.snapshot() }
            for (key,fixtureID,bytes) in personal.map({($0.key,$0.fixtureID,$0.payload)}) + automatic.map({($0.key,$0.fixtureID,$0.payload)}) {
                let m = try JSONDecoder().decode(CareerMatch.self,from:bytes), f = try XCTUnwrap(byFixture[fixtureID])
                XCTAssertTrue(m.completed); try m.weather?.validate()
                let w = m.weather
                XCTAssertEqual(w != nil,MatchWeatherVenues.isOutdoor(f.homeID))
                if !MatchWeatherVenues.isOutdoor(f.homeID) { XCTAssertNil(w) }
                if let w { XCTAssertEqual(w.date,f.date.description);XCTAssertNotEqual(w.kind,.snow) }
                var row: [String:Any] = ["key":key,"fixtureID":fixtureID,"home":f.homeID,"away":f.awayID]
                row["weather"] = w.map { $0.kind?.rawValue ?? "dry" } ?? "excluded"
                row["plannedStops"] = w?.windows.count ?? 0; row["stops"] = w?.stops.count ?? 0
                row["unavailableCandidate"] = w?.unavailableOnLast ?? false
                row["ended"] = w?.endedHalf != nil; row["carried"] = m.continuation != nil; row["completed"] = m.completed
                row["resumeDate"] = m.continuation?.activeDate ?? ""
                row["windowHalves"] = w?.windows.map(\.half) ?? []; row["stopHalves"] = w?.stops.map(\.half) ?? []
                let dates = Set([f.date.description] + (m.continuation?.postings.map(\.date) ?? []))
                for date in dates {
                    for team in [f.homeID,f.awayID] {
                        if let previous = playedDates[date]?[team] { XCTAssertEqual(previous,fixtureID) }
                        playedDates[date,default:[:]][team] = fixtureID
                    }
                }
                row["executionDates"] = dates.sorted()
                games.append(row)
            }
            let auditMatches=try personal.map {try $0.snapshot()} + automatic.map {try $0.snapshot()}
            try audit?(auditMatches,year)
            let affiliation = try XCTUnwrap(CareerPathStore.record(player:p,calendar:s,in:c))
            let awards = try affiliation.snapshot(player:p,calendar:s).seasonAwards?.filter {$0.year == year} ?? []
            XCTAssertEqual(awards.count,1)
            let storeBytes = ["","-wal","-shm"].reduce(0) { total,suffix in
                total + ((try? FileManager.default.attributesOfItem(atPath:url.path+suffix)[.size] as? NSNumber)?.intValue ?? 0)
            }
            try report("\(forcedTail ? "boundary":"natural")-\(level)-\(cohort)",["scope":forcedTail ? "fault-injected final-day carry with October eligibility restoration; full actual daily season, excluded from occurrence rates":"prepared entry history; real current-season daily calendar, personal and automatic store paths",
                "level":level,"cohort":cohort,"role":role.rawValue,"year":year,"playerID":id.uuidString,"endDate":p.gameDate,
                "games":games,"daily":daily,"maxPending":maxPending,"maxWaitDays":maxWait,"reservationChecks":reservationChecks,
                "slowestDaySeconds":slowest,"seconds":ProcessInfo.processInfo.systemUptime-start,"sqlitePackageBytes":storeBytes])
            if forcedTail {XCTAssertEqual(p.gameDate,String(format:"%04d-10-03",year))}
            let payloads = personal.map {($0.key,$0.payload)} + automatic.map {($0.key,$0.payload)}
            return (id,year,plan.fixtures.count,Dictionary(uniqueKeysWithValues:payloads),affiliation.payload)
        }
        try autoreleasepool {
            let store = try CareerStore.makeContainer(url:url), c = store.mainContext
            let p = try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == saved.0})
            let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == saved.0})
            let summary = try CareerSeasonStore.load(player:p,state:s,year:saved.1,in:c)
            XCTAssertTrue(summary.finalized);XCTAssertEqual(summary.league.results.count,saved.2)
            let rows = try c.fetch(FetchDescriptor<CareerMatchRecord>()).filter { saved.3[$0.key] != nil }
            let automatic = try AutomaticLeagueStore.records(playerID:p.id,year:saved.1,includePending:true,in:c)
            let payloads = rows.map {($0.key,$0.payload)} + automatic.map {($0.key,$0.payload)}
            XCTAssertEqual(Dictionary(uniqueKeysWithValues:payloads),saved.3)
            XCTAssertEqual(try CareerPathStore.record(player:p,calendar:s,in:c)?.payload,saved.4)
            XCTAssertFalse(c.hasChanges)
        }
        mark("reopened \(level) \(cohort)")
    }
    func testNaturalKBO00() throws { try natural("domestic-first-team",cohort:0) }
    func testNaturalNPB00() throws { try natural("npb-first-team",cohort:0) }
    func testNaturalMLB00() throws { try natural("mlb-first-team",cohort:0) }
    func testNaturalKBO01() throws { try natural("domestic-first-team",cohort:1) }
    func testNaturalNPB01() throws { try natural("npb-first-team",cohort:1) }
    func testNaturalMLB01() throws { try natural("mlb-first-team",cohort:1) }
    func testNaturalKBO02() throws { try natural("domestic-first-team",cohort:2) }
    func testNaturalNPB02() throws { try natural("npb-first-team",cohort:2) }
    func testNaturalMLB02() throws { try natural("mlb-first-team",cohort:2) }
    func testNaturalKBO03() throws { try natural("domestic-first-team",cohort:3) }
    func testNaturalNPB03() throws { try natural("npb-first-team",cohort:3) }
    func testNaturalMLB03() throws { try natural("mlb-first-team",cohort:3) }
    func testNaturalKBO04() throws { try natural("domestic-first-team",cohort:4) }
    func testNaturalNPB04() throws { try natural("npb-first-team",cohort:4) }
    func testNaturalMLB04() throws { try natural("mlb-first-team",cohort:4) }
    func testNaturalKBO05() throws { try natural("domestic-first-team",cohort:5) }
    func testNaturalNPB05() throws { try natural("npb-first-team",cohort:5) }
    func testNaturalMLB05() throws { try natural("mlb-first-team",cohort:5) }
    func testNaturalKBO06() throws { try natural("domestic-first-team",cohort:6) }
    func testNaturalNPB06() throws { try natural("npb-first-team",cohort:6) }
    func testNaturalMLB06() throws { try natural("mlb-first-team",cohort:6) }
    func testNaturalKBO07() throws { try natural("domestic-first-team",cohort:7) }
    func testNaturalNPB07() throws { try natural("npb-first-team",cohort:7) }
    func testNaturalMLB07() throws { try natural("mlb-first-team",cohort:7) }
    func testNaturalKBO08() throws { try natural("domestic-first-team",cohort:8) }
    func testNaturalNPB08() throws { try natural("npb-first-team",cohort:8) }
    func testNaturalMLB08() throws { try natural("mlb-first-team",cohort:8) }
    func testNaturalKBO09() throws { try natural("domestic-first-team",cohort:9) }
    func testNaturalNPB09() throws { try natural("npb-first-team",cohort:9) }
    func testNaturalMLB09() throws { try natural("mlb-first-team",cohort:9) }
    func testCompleteSeasonLateCarryFinalizesAwardsOnce() throws { try natural(levels[0],cohort:0,forcedTail:true) }
}

@MainActor extension WeatherSeasonValidationTests {
    /// 자연 발생률과 별개로 실제 시즌 대진 40건을 시즌 말 보류 원장에 넣어 배정 용량을 검사한다.
    func testCapacityFortyHeldGamesTailReservationsRollbackAndReopen() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WeatherSeasonValidation/capacity-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let url = folder.appendingPathComponent("career.store"), start = ProcessInfo.processInfo.systemUptime
        var reportData: [String:Any] = [:]
        let saved = try autoreleasepool { () throws -> (UUID,Int,[String:Data],String) in
            let (store,p,s) = try CareerCalendarTests().weatherSeasonFixture(level:levels[0],role:.batter,cohort:0,url:url), c = store.mainContext
            let year = try GameDate(p.gameDate).year, plan = try s.competition(for:p,year:year)
            let last = try XCTUnwrap(plan.fixtures.map(\.date).max()), today = last.adding(days:1)
            let fixtures = Array(plan.fixtures.filter { !$0.includes(plan.teamID) && MatchWeatherVenues.isOutdoor($0.homeID) }.prefix(40))
            XCTAssertEqual(fixtures.count,40)
            var rows: [CareerLeagueGameRecord] = []
            for f in fixtures {
                let w = MatchWeather(version:2,fixtureID:f.id,date:f.date.description,homeID:f.homeID,
                    kind:.rain,onsetHalf:2,windows:[.init(half:2,pitch:1)],unavailableOnLast:true)
                var m = try AutomaticLeagueStore.simulate(playerID:p.id,fixture:f,competition:levels[0],weather:w)
                XCTAssertTrue(m.weather!.needsCarry)
                _ = try m.holdWeather(fixture:f,date:f.date.description,fatigue:0)
                let row = try CareerLeagueGameRecord(playerID:p.id,fixture:f,competition:levels[0],match:m)
                c.insert(row); rows.append(row)
            }
            p.gameDate = today.description; s.actionDate = nil; try c.save()
            let prior = rows.map(\.payload)
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c,save:{ _ in throw Failure.save }))
            XCTAssertEqual(rows.map(\.payload),prior);XCTAssertEqual(p.gameDate,today.description)
            try AutomaticLeagueStore.scheduleWeatherGames(player:p,state:s,date:today,in:c);try c.save()
            var occupied: [String:Set<String>] = [:], maxDate = today.description
            var schedule: [[String:Any]] = []
            for row in rows.sorted(by:{($0.gameDate,$0.key)<($1.gameDate,$1.key)}) {
                let value = try XCTUnwrap(row.snapshot().continuation), actual = try XCTUnwrap(value.resumeDate)
                let busy = (occupied[value.homeID] ?? []).union(occupied[value.awayID] ?? [])
                // 배정 함수를 다시 호출하지 않고 실제 대진과 선행 예약으로 첫 빈 날을 별도 계산한다.
                var expected = today
                while busy.contains(expected.description) || plan.fixtures.contains(where: {
                    $0.date == expected && ($0.includes(value.homeID) || $0.includes(value.awayID))
                }) {
                    expected = expected.adding(days:1)
                }
                XCTAssertEqual(actual,expected.description)
                for team in [value.homeID,value.awayID] {XCTAssertTrue(occupied[team,default:[]].insert(actual).inserted)}
                maxDate = max(maxDate,actual)
                schedule.append(["fixture":row.fixtureID,"resume":actual,"home":value.homeID,"away":value.awayID])
            }
            let reserved = rows.map(\.payload)
            try AutomaticLeagueStore.scheduleWeatherGames(player:p,state:s,date:today,in:c)
            XCTAssertEqual(rows.map(\.payload),reserved)
            for step in 0..<80 {
                let pending = try rows.filter { !(try $0.snapshot()).completed }
                if pending.isEmpty { break }
                let projection = try AnnualLeagueStore.load(player:p,state:s,year:year,in:c)
                XCTAssertTrue(Set(pending.map(\.fixtureID)).isSubset(of:projection.pendingIDs))
                XCTAssertFalse(try CareerSeasonStore.load(player:p,state:s,year:year,in:c).finalized)
                mark("capacity \(p.gameDate) pending=\(pending.count)")
                try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
                if step == 79 { XCTFail("Capacity backlog did not settle") }
            }
            XCTAssertTrue(try rows.allSatisfy { try $0.snapshot().completed })
            let final = try CareerSeasonStore.load(player:p,state:s,year:year,in:c)
            XCTAssertTrue(final.finalized);XCTAssertTrue(final.league.pendingIDs.isEmpty)
            let path = try XCTUnwrap(CareerPathStore.record(player:p,calendar:s,in:c))
            // 이 부하 사례에는 내 팀의 상세 시즌 원장이 없다. 시상을 임의로 만들지 않는다.
            XCTAssertNil(try path.snapshot(player:p,calendar:s).seasonAwards?.first {$0.year == year})
            reportData = ["scope":"synthetic 40-game backlog using real fixtures and actual daily store path; not natural weather rates",
                "schedule":schedule,"firstDate":today.description,"lastReservation":maxDate,"endDate":p.gameDate,
                "seconds":ProcessInfo.processInfo.systemUptime-start,"repeatedReservationsUnchanged":true,"failedDayRolledBack":true]
            return (p.id,year,Dictionary(uniqueKeysWithValues:rows.map {($0.key,$0.payload)}),path.payload)
        }
        try autoreleasepool {
            let store = try CareerStore.makeContainer(url:url), c = store.mainContext
            let p = try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == saved.0})
            let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == saved.0})
            let rows = try AutomaticLeagueStore.records(playerID:p.id,year:saved.1,includePending:true,in:c)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues:rows.filter {saved.2[$0.key] != nil}.map {($0.key,$0.payload)}),saved.2)
            XCTAssertEqual(try CareerPathStore.record(player:p,calendar:s,in:c)?.payload,saved.3)
            XCTAssertTrue(try CareerSeasonStore.load(player:p,state:s,year:saved.1,in:c).finalized)
            XCTAssertFalse(c.hasChanges)
        }
        try report("capacity-forty",reportData)
    }
}

@MainActor extension WeatherSeasonValidationTests {
    func testUnknownEligibilityDoesNotInventReservationAndKeepsSeasonOpen() throws {
        let (store,p,s) = try CareerCalendarTests().p14FirstTeamFixture(.batter), c = store.mainContext
        let year = try GameDate(p.gameDate).year, plan = try s.competition(for:p,year:year)
        let f = try XCTUnwrap(plan.fixtures.first { !$0.includes(plan.teamID) && MatchWeatherVenues.isOutdoor($0.homeID) })
        let w = MatchWeather(version:2,fixtureID:f.id,date:f.date.description,homeID:f.homeID,kind:.rain,
            onsetHalf:2,windows:[.init(half:2,pitch:1)],unavailableOnLast:true)
        var m = try AutomaticLeagueStore.simulate(playerID:p.id,fixture:f,competition:levels[0],weather:w)
        _ = try m.holdWeather(fixture:f,date:f.date.description,fatigue:0)
        let known = try XCTUnwrap(m.eligibility); m.eligibility = nil
        let row = try CareerLeagueGameRecord(playerID:p.id,fixture:f,competition:levels[0],match:m); c.insert(row)
        p.gameDate = String(format:"%04d-09-23",year);s.actionDate = nil;try c.save()
        for _ in 0..<3 {
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
            XCTAssertNil(try row.snapshot().continuation?.resumeDate)
            XCTAssertFalse(try CareerSeasonStore.load(player:p,state:s,year:year,in:c).finalized)
            XCTAssertFalse(try AnnualLeagueStore.load(player:p,state:s,year:year,in:c).results.contains {$0.fixture.id == f.id})
        }
        let confirmed = p.gameDate
        m = try row.snapshot();m.eligibility = known;row.payload = try JSONEncoder().encode(m);try c.save()
        try AutomaticLeagueStore.scheduleWeatherGames(player:p,state:s,date:GameDate(confirmed),in:c);try c.save()
        XCTAssertEqual(try row.snapshot().continuation?.resumeDate,confirmed)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
        XCTAssertTrue(try row.snapshot().completed)
        try report("eligibility-held",["scope":"fault-injected missing eligibility evidence, restored only on confirmed date",
            "original":f.date.description,"confirmed":confirmed,"completedBy":p.gameDate,"prematureReservation":false,"prematureResult":false])
    }
    func testAllocatorCrossesYearWithoutMovingExistingReservations() throws {
        let f = SeasonFixture(number:1,date:try GameDate("2032-09-22"),homeID:"pro-comets",awayID:"pro-stars")
        let value = MatchContinuation(originalDate:f.date.description,fixtureNumber:1,homeID:f.homeID,awayID:f.awayID,
            activeDate:f.date.description,sessionRawCost:0,sessionFatigue:0)
        let confirmed = try GameDate("2032-12-30"), occupied: Set<String> = ["2032-12-30","2032-12-31","2033-01-01"]
        let assigned = try MatchResumeScheduling.firstFreeDate(for:value,confirmedOn:confirmed,occupied:occupied) {
            try CareerTeamDirectory.fixtures(level:self.levels[0],year:$0,expanded:true)
        }
        XCTAssertEqual(assigned.description,"2033-01-02")
        try report("year-boundary",["scope":"allocator boundary, not a played new winter fixture","original":f.id,
            "confirmed":confirmed.description,"assigned":assigned.description,"occupied":occupied.sorted()])
    }
}

@MainActor extension WeatherSeasonValidationTests {
    func testNovemberEvaluationGatePreservesUnconfirmedBacklog() throws {
        let (store,p,s) = try CareerCalendarTests().p14FirstTeamFixture(.batter), c = store.mainContext
        // 실제 지원 등록을 마친 선수로 기존 11월 평가 창구를 검사한다.
        try OverseasContractStore.register(player:p,calendar:s,date:p.gameDate,revision:s.revision,in:c)
        XCTAssertNotNil(try ContractRegistrationStore.journal(player:p,calendar:s,in:c).overseasCareer?.registrationDate)
        let year = try GameDate(p.gameDate).year, plan = try s.competition(for:p,year:year)
        let f = try XCTUnwrap(plan.fixtures.first { !$0.includes(plan.teamID) && MatchWeatherVenues.isOutdoor($0.homeID) })
        let w = MatchWeather(version:2,fixtureID:f.id,date:f.date.description,homeID:f.homeID,kind:.rain,
            onsetHalf:2,windows:[.init(half:2,pitch:1)],unavailableOnLast:true)
        var m = try AutomaticLeagueStore.simulate(playerID:p.id,fixture:f,competition:levels[0],weather:w)
        _ = try m.holdWeather(fixture:f,date:f.date.description,fatigue:0); m.eligibility = nil
        let row = try CareerLeagueGameRecord(playerID:p.id,fixture:f,competition:levels[0],match:m);c.insert(row)
        p.gameDate = String(format:"%04d-10-31",year);s.actionDate = nil;try c.save()
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,automaticRest:true,in:c)
        XCTAssertEqual(p.gameDate,String(format:"%04d-11-01",year))
        XCTAssertTrue(try OverseasContractStore.needsEvaluation(player:p,calendar:s,in:c))
        let before = row.payload, revision = s.revision
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,automaticRest:true,in:c))
        XCTAssertEqual(row.payload,before);XCTAssertEqual(s.revision,revision)
        XCTAssertNil(try row.snapshot().continuation?.resumeDate)
        XCTAssertFalse(try CareerSeasonStore.load(player:p,state:s,year:year,in:c).finalized)
        try report("november-boundary",["scope":"fault-injected missing roster evidence; existing professional evaluation gate, not contract-policy approval",
            "date":p.gameDate,"pendingFixture":f.id,"evaluationRequired":true,"calendarHeld":true,"originalPayloadPreserved":true])
    }
}

@MainActor extension WeatherSeasonValidationTests {
    func testExtendedSeasonGoldGloveKeepsCriteriaAndUsesTwelveInningBound() throws {
        func glove(_ level: String, outs: Int) -> (LeagueGoldGlove,[String]) {
            let teams = CareerTeamDirectory.teams(level:level,expanded:true)
            var row = SeasonPlayerRecord(teamID:teams[0],id:"catcher-proof")
            row.fielding["C"] = SeasonFieldingSample(outs:outs,games:30,putouts:100,assists:5,errors:1,scoredGames:30)
            let ledger = SeasonPlayerLedger(careerID:UUID(),year:2033,competition:level,fixtureIDs:[],
                uncollectedGames:0,players:[row],teamGames:Dictionary(uniqueKeysWithValues:teams.map {($0,30)}))
            return (LeagueGoldGlove.make(ledger),teams)
        }
        for level in levels {
            for outs in [810,811,1080] {
                let (value,teams) = glove(level,outs:outs)
                try value.validate(competition:level,teamIDs:teams)
                XCTAssertEqual(value.slots.first {$0.position == .catcher}?.winner?.evidence.outs,outs)
            }
            let (invalid,teams) = glove(level,outs:1081)
            XCTAssertThrowsError(try invalid.validate(competition:level,teamIDs:teams))
        }
        let (school,teams) = glove("highschool",outs:811)
        XCTAssertThrowsError(try school.validate(competition:"highschool",teamIDs:teams))
        XCTAssertEqual(LeagueGoldGlove.criteria(.catcher,competition:levels[0]).innings,135)
    }
}

@MainActor extension WeatherSeasonValidationTests {
    func testHistoricalServiceScopeReusesOnlyIdenticalEvidenceAndClearsAfterFailure() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WeatherSeasonValidation/proof-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let (store,p,s) = try CareerCalendarTests().weatherSeasonFixture(level:levels[2],role:.batter,cohort:0,url:folder.appendingPathComponent("career.store"))
        let c = store.mainContext
        let start = ProcessInfo.processInfo.systemUptime
        let expected = try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
        for _ in 0..<2 {XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c),expected)}
        let unscoped = ProcessInfo.processInfo.systemUptime-start
        let owner = p.id, key = try XCTUnwrap(expected.overseasCareer?.service?.first?.matchKeys.first)
        let row = try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate { $0.playerID == owner })).first {$0.key == key})
        let bytes = row.payload, revision = row.revision
        let scopedStart = ProcessInfo.processInfo.systemUptime
        try ContractRegistrationStore.withEvidenceReadScope {
            for _ in 0..<3 {XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c),expected)}
        }
        let scoped = ProcessInfo.processInfo.systemUptime-scopedStart
        XCTAssertThrowsError(try ContractRegistrationStore.withEvidenceReadScope {
            _ = try ContractRegistrationStore.journal(player:p,calendar:s,in:c)
            // revision이 같아도 원문이 바뀌면 검증 근거를 재사용하지 않는다.
            row.payload = Data("{}".utf8)
            XCTAssertEqual(row.revision,revision)
            XCTAssertThrowsError(try ContractRegistrationStore.journal(player:p,calendar:s,in:c))
            c.rollback()
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c),expected)
            row.appearance = false
            XCTAssertThrowsError(try ContractRegistrationStore.journal(player:p,calendar:s,in:c))
            c.rollback()
            XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c),expected)
            throw Failure.save
        })
        XCTAssertEqual(row.payload,bytes)
        row.payload = Data("{}".utf8)
        XCTAssertThrowsError(try ContractRegistrationStore.journal(player:p,calendar:s,in:c))
        c.rollback()
        XCTAssertEqual(try ContractRegistrationStore.journal(player:p,calendar:s,in:c),expected)
        XCTAssertFalse(c.hasChanges)
        try report("historical-proof-scope",["scope":"same stored MLB entry, three identical journal reads in each mode",
            "unscopedSeconds":unscoped,"scopedSeconds":scoped,"sameRevisionChangedPayloadRejected":true,
            "rollbackPreserved":true,"failureClearedScope":true,"changedMetadataRejected":true])
    }
}


@MainActor extension WeatherSeasonValidationTests {
    func testPlacedPitcherIdentitySurvivesOtherRunnersPickoffWithoutGrantingManualRunning() throws {
        for home in [false,true] {
            var m = MatchExtraInningsTests().fresh(role:.pitcher,home:home)
            m.half = home ? 23:22
            if home {m.homeOrder=9} else {m.awayOrder=9}
            m.inningScores?.enter(half:m.half);m.prepareAutomaticRunner()
            let placement = try XCTUnwrap(m.extraInnings?.placements.first)
            XCTAssertEqual(placement.runner.id,m.playerRecords?.careerID.uuidString)
            XCTAssertTrue(placement.runner.own)
            let attack = home ? m.playerRecords!.home:m.playerRecords!.away
            let firstID = try XCTUnwrap(attack.batting.first {$0.id != placement.runner.id}?.id)
            let first = FieldRunnerProfile(speed:70,traits:[],own:false,
                responsiblePitcher:placement.runner.responsiblePitcher,id:firstID)
            // 자동주자가 3루에 있고 동료 1루 주자를 견제하는, 실패 저장의 동일한 신원 경계다.
            m.runnerProfiles=[first,nil,placement.runner];m.bases=[true,false,true]
            m.playerRecords?.runners=[firstID,nil,placement.runner.id];m.outs=1
            let before=MatchPitchState(m)
            let play=try XCTUnwrap(MatchRunningRules.play(match:m,kind:.pickoff,id:"running:1"))
            m.applyRunning(play,before:before,movement:before)
            XCTAssertFalse(m.canPrepareRunning)
            let unchanged=m
            try m.validateRunning();XCTAssertEqual(m,unchanged)
            var missing=m;missing.extraInnings?.placements.removeAll()
            XCTAssertThrowsError(try missing.validateRunning())
        }
    }
}


@MainActor extension WeatherSeasonValidationTests {
    /// 마지막 검증 수정 뒤에도 이미 완료한 시즌의 원장·결산을 읽기만 한다.
    func testCompletedCohortsReopenUnderFinalValidationWithoutWrites() throws {
        guard ProcessInfo.processInfo.environment["BM_WEATHER_SEASON"] == "1" else {throw XCTSkip("Full-season QA only")}
        struct Cohort: Decodable {let folder:String;let playerID:UUID;let year:Int;let level:String;let total:Int}
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("WeatherSeasonValidation")
        let file=root.appendingPathComponent("completed-cohorts.json")
        guard FileManager.default.fileExists(atPath:file.path) else {throw XCTSkip("Completed-cohort manifest required")}
        let cohorts=try JSONDecoder().decode([Cohort].self,from:Data(contentsOf:file))
        XCTAssertEqual(cohorts.count,30)
        var games=0
        for sample in cohorts {
            mark("final-reopen \(sample.level) \(sample.year) \(sample.folder)")
            XCTAssertEqual(URL(fileURLWithPath:sample.folder).lastPathComponent,sample.folder)
            try autoreleasepool {
                let store=try CareerStore.makeContainer(url:root.appendingPathComponent(sample.folder).appendingPathComponent("career.store")),c=store.mainContext
                let id=sample.playerID
                let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id==id})
                let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID==id})
                let own=try c.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate {$0.playerID==id})).filter {$0.gameDate.hasPrefix(String(sample.year)+"-")}
                let other=try AutomaticLeagueStore.records(playerID:id,year:sample.year,includePending:true,in:c)
                for row in own {
                    do {_ = try row.snapshot()} catch {mark("reopen-failed \(sample.folder) \(row.fixtureID)");throw error}
                    XCTAssertTrue(row.completed)
                }
                for row in other {XCTAssertTrue(try row.snapshot().completed)}
                XCTAssertEqual(own.count+other.count,sample.total);games += own.count+other.count
                let summary=try CareerSeasonStore.load(player:p,state:s,year:sample.year,in:c)
                XCTAssertTrue(summary.finalized);XCTAssertTrue(summary.league.pendingIDs.isEmpty)
                XCTAssertEqual(summary.league.results.count,sample.total)
                let history=try XCTUnwrap(CareerPathStore.record(player:p,calendar:s,in:c)).snapshot(player:p,calendar:s)
                XCTAssertEqual(history.seasonAwards?.filter {$0.year==sample.year}.count,1)
                XCTAssertFalse(c.hasChanges)
            }
        }
        XCTAssertEqual(games,6000)
        try report("final-cohort-reopen",["cohorts":cohorts.count,"games":games,"scope":"all completed original stores under final validator; no replay, no write"])
    }
}


@MainActor extension WeatherSeasonValidationTests {
    func testWalkLoosePitchBoundaryKeepsSubstitutionAfterSamePitchAndBeforeLaterPitch() throws {
        for changedBeforeMovement in [false,true] {
            var m=MatchExtraInningsTests().fresh()
            m.half=12;m.homeOrder=21;m.awayOrder=21;m.homeScore=2;m.awayScore=1
            let original=FieldRunnerProfile(speed:70,own:false,responsiblePitcher:"home-starter",id:"B")
            let replacement=FieldRunnerProfile(speed:80,own:false,responsiblePitcher:"home-starter",id:"PR")
            let third=FieldRunnerProfile(speed:90,own:false,responsiblePitcher:"home-starter",id:"R3")
            m.runnerProfiles=[changedBeforeMovement ? replacement:original,nil,third];m.bases=[true,false,true]
            let movement=MatchPitchState(m)
            let observation=MatchPitchEventRules.observation(x:0,y:0,defense:60,escape:1)
            let play=MatchPitchEventRules.field(match:m,id:"pitch:105",kind:.loose,observation:observation,batter:original,allowedOriginal:["R3"])
            XCTAssertEqual(play.runs,1)
            m.runnerProfiles=play.afterRunners;m.bases=play.afterRunners.map {$0 != nil};m.awayScore += play.runs
            let after=MatchPitchState(m)
            m.pitchEvents?.events=[MatchPitchEvent(sequence:105,kind:.loose,before:movement,after:after,movementBefore:movement,
                batter:"B",pitcher:"P",catcher:"C",personal:false,direct:false,observation:nil,credit:.wild,
                plateResult:changedBeforeMovement ? nil:"볼넷",play:play)]
            m.playerRecords?.away.runnerChanges=[MatchRunnerChange(half:12,order:21,base:1,slot:3,original:"B",replacement:"PR",position:"1B",responsiblePitcher:"home-starter")]
            let initial=MatchTraceBoundary(half:12,outs:0,home:2,away:1,homeOrder:21,awayOrder:21,runners:["B",nil,"R3"])
            let resolved=try initial.resolving(in:m)
            XCTAssertEqual(resolved.runners,["PR",nil,nil]);XCTAssertEqual(resolved.away,2)
            XCTAssertEqual(resolved.half,12);XCTAssertEqual(resolved.awayOrder,21)
            let unknown=MatchTraceBoundary(half:12,outs:0,home:2,away:1,homeOrder:21,awayOrder:21,runners:["unknown",nil,"R3"])
            XCTAssertThrowsError(try unknown.resolving(in:m))
        }
    }
}


@MainActor extension WeatherSeasonValidationTests {
    func testStoredAppealAcceptsCoordinateRoundoffButKeepsAdoptedAppealAndScoreExact() throws {
        var match=CareerMatch(random:1,isHome:false,role:"league",appearance:false,contact:60,power:60,discipline:60,mastery:[:])
        match.outs=1
        match.runnerProfiles=[.init(speed:100,responsiblePitcher:"home-starter",id:"R1"),nil,.init(speed:100,responsiblePitcher:"home-relief",id:"R3")]
        var original:MatchDetailedPlay?
        for direction in [-40.0,-20,0,20,40] where original==nil {
            var ball=MatchBattedBall(kind:.line,quality:0.9,contact:70,power:60,speed:32,angle:10,direction:direction,distance:25,flight:1.85);ball.version=2
            let context=MatchSpecialContext(before:MatchPitchState(match),ball:ball,batter:.init(speed:60,responsiblePitcher:"home-relief",id:"B1"),stats:nil,npc:nil,defending:false,ownBatter:false,discipline:["R1":0,"R3":75,"B1":60])
            if let candidate=MatchAppealRules.resolve(context),candidate.appeal?.selected.isEmpty==false {original=candidate}
        }
        let source=try XCTUnwrap(original);try source.validate()
        var restored=try JSONDecoder().decode(MatchDetailedPlay.self,from:JSONEncoder().encode(source))
        let node=try XCTUnwrap(restored.ball.last)
        restored.ball[restored.ball.count-1]=FieldNode(at:node.at,point:FieldPoint(x:node.point.x.nextUp,y:node.point.y))
        try restored.validate()
        restored.ball[restored.ball.count-1]=FieldNode(at:node.at,point:FieldPoint(x:node.point.x+0.001,y:node.point.y))
        XCTAssertThrowsError(try restored.validate())
        let data=try JSONEncoder().encode(source)
        for key in ["runs","outsAdded"] {
            var object=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any]);object[key]=(object[key] as! Int)+1
            let altered=try JSONDecoder().decode(MatchDetailedPlay.self,from:JSONSerialization.data(withJSONObject:object))
            XCTAssertThrowsError(try altered.validate())
        }
        var object=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        var appeal=try XCTUnwrap(object["appeal"] as? [String:Any]);appeal["selected"]=[];object["appeal"]=appeal
        let wrongAppeal=try JSONDecoder().decode(MatchDetailedPlay.self,from:JSONSerialization.data(withJSONObject:object))
        XCTAssertThrowsError(try wrongAppeal.validate())
    }
}

/// NPC 원장의 실제 등판일·복수 구원과 날짜별 회복을 대조한다.
@MainActor final class NPCWorkloadTests: XCTestCase {
    func testAdditionalRelieversHaveTheirOwnPitchWorkload() throws {
        var m=MatchBenchTests().fresh(.batter,home:true)
        let ids=MatchNPCReadiness.ids(attack:m.npcAttack!,bench:m.bench)
        let readiness=MatchNPCReadiness(version:2,date:"2026-09-20",players:ids.sorted().map {NPCReadinessPlayer(id:$0,fatigue:0)})
        m.npcReadiness=readiness
        m.replaceBenchPitcher(home:false,incoming:2,reason:"교체 요청")
        for _ in 0..<12 {m.step(.swing,pitchCode:nil)}
        m.replaceBenchPitcher(home:false,incoming:3,reason:"교체 요청")
        try m.advance(.automatic)
        try m.npcReadiness!.validate(match:m,date:readiness.date)
        for index in [2,3] {
            let pitcher=m.bench!.away.pitchers[index-1]
            let counts=try XCTUnwrap(m.playerRecords!.away.pitching.first {$0.id==pitcher.id})
            XCTAssertGreaterThan(counts.counts.pitches,0)
            let pitchCost=0.3+0.002*(100-pitcher.profile!.stamina)
            let expected=TrainingRules.round(Double(counts.counts.pitches)*pitchCost+Double(m.playerRecords!.away.batting.first {$0.id==pitcher.id}?.counts.plateAppearances ?? 0))
            XCTAssertEqual(readiness.cost(for:pitcher.id,match:m),expected)
            let next=try GameDate(readiness.date).adding(days:1)
            let load=try NPCSelectionStore.workload(games:[.init(key:"two-relievers",date:GameDate(readiness.date),match:m)],id:pitcher.id,on:next)
            XCTAssertEqual(load.lastCost,expected)
            XCTAssertEqual(load.fatigue,TrainingRules.round(max(0,expected-4)))
        }
    }
    func testPendingWeatherPitchingIsVisibleOnTheFollowingActualDay() throws {
        let db=try CareerStore.makeContainer(inMemory:true),c=db.mainContext,id=UUID(),day=try GameDate("2033-09-20"),level="domestic-first-team"
        let fixture=SeasonFixture(number:1,date:day,homeID:"pro-comets",awayID:"pro-tides")
        let roster=MatchNPCFielders.make(year:day.year,competition:level,homeID:fixture.homeID,awayID:fixture.awayID)
        let attack=MatchNPCAttack.makeComplete(roster:roster)
        let initial=try NPCSelectionStore.readiness(playerID:id,attack:attack,bench:MatchBenchState.make(field:roster,attack:attack),date:day,in:c)
        let readiness=MatchNPCReadiness(version:2,date:initial.date,players:initial.players.map {NPCReadinessPlayer(id:$0.id,fatigue:20)})
        let weather=MatchWeather(version:2,fixtureID:fixture.id,date:day.description,homeID:fixture.homeID,kind:.rain,onsetHalf:2,windows:[.init(half:2,pitch:1)],unavailableOnLast:true)
        var m=try AutomaticLeagueStore.simulate(playerID:id,fixture:fixture,competition:level,readiness:readiness,weather:weather)
        _ = try m.holdWeather(fixture:fixture,date:day.description,fatigue:0)
        c.insert(try CareerLeagueGameRecord(playerID:id,fixture:fixture,competition:level,match:m));try c.save()
        let pitcher=m.npcAttack!.home.starter,counts=m.playerRecords!.home.pitching.first {$0.id==pitcher.id}!.counts
        let raw=Double(counts.pitches)*(0.3+0.002*(100-pitcher.profile!.stamina))+Double(m.playerRecords!.home.batting.first {$0.id==pitcher.id}?.counts.plateAppearances ?? 0)
        let expected=TrainingRules.round(max(0,min(100,20+raw)-Double(DailyRecovery.sleep)))
        XCTAssertGreaterThan(expected,0)
        let value=try NPCSelectionStore.evidence(playerID:id,rivalID:pitcher.id,teamID:fixture.homeID,position:"P",level:level,date:day.adding(days:1),in:c)
        XCTAssertEqual(value.fatigue,expected)
    }
}

@MainActor extension NPCWorkloadTests {
    func trackedMatch(fatigue:Double=0) -> CareerMatch {
        var m=MatchBenchTests().fresh(.batter,home:true)
        let ids=MatchNPCReadiness.ids(attack:m.npcAttack!,bench:m.bench)
        m.npcReadiness=MatchNPCReadiness(version:2,date:"2026-09-20",players:ids.sorted().map {NPCReadinessPlayer(id:$0,fatigue:fatigue)})
        return m
    }
    func testActualDatesInterleaveWithoutFutureLeakOrDoubleCost() throws {
        let day=try GameDate("2026-09-20")
        var held=trackedMatch(fatigue:70)
        let id=held.npcAttack!.home.starter.id,unit=0.3+0.002*(100-held.npcAttack!.home.starter.profile!.stamina)
        held.playerRecords!.home.pitching[0].counts.pitches=100
        try held.observeNPCWorkload(on:day.description)
        let beforeResume=held
        held.playerRecords!.home.pitching[0].counts.pitches=120
        try held.observeNPCWorkload(on:day.adding(days:4).description)
        let posting=held.npcWorkload
        try held.observeNPCWorkload(on:day.adding(days:4).description)
        XCTAssertEqual(held.npcWorkload,posting)
        var other=trackedMatch();other.npcReadiness=MatchNPCReadiness(version:2,date:day.adding(days:2).description,players:other.npcReadiness!.players)
        other.playerRecords!.home.pitching[0].counts.pitches=40
        try other.observeNPCWorkload(on:day.adding(days:2).description)
        let one=NPCSelectionStore.Game(key:"held",date:day,match:held),two=NPCSelectionStore.Game(key:"other",date:day.adding(days:2),match:other)
        let early=try NPCSelectionStore.workload(games:[one,two],id:id,on:day.adding(days:2))
        let frozenEarly=try NPCSelectionStore.workload(games:[.init(key:"held",date:day,match:beforeResume)],id:id,on:day.adding(days:2))
        XCTAssertEqual(early.fatigue,frozenEarly.fatigue)
        XCTAssertEqual(early.fatigue,TrainingRules.round(max(0,min(100,70+100*unit)-4-22)))
        let afterOther=try NPCSelectionStore.workload(games:[one,two],id:id,on:day.adding(days:3))
        XCTAssertEqual(afterOther.fatigue,TrainingRules.round(max(0,min(100,early.fatigue+40*unit)-4)))
        let beforeLast=max(0,afterOther.fatigue-22)
        let final=try NPCSelectionStore.workload(games:[two,one],id:id,on:day.adding(days:5))
        XCTAssertEqual(final.fatigue,TrainingRules.round(max(0,min(100,beforeLast+20*unit)-4)))
        XCTAssertEqual(final.lastDate,day.adding(days:4).description)
        XCTAssertEqual(final.lastCost,TrainingRules.round(20*unit))
    }
    func testCumulativeFractionsCapsRestAndUnusedBenchPlayers() throws {
        let day=try GameDate("2026-09-20")
        var m=trackedMatch(fatigue:98)
        let id=m.npcAttack!.home.starter.id,bench=m.bench!.home.pitchers[2].id
        m.playerRecords!.home.pitching[0].counts.pitches=1;try m.observeNPCWorkload(on:day.description)
        m.playerRecords!.home.pitching[0].counts.pitches=2;try m.observeNPCWorkload(on:day.description)
        let game=NPCSelectionStore.Game(key:"fraction",date:day,match:m)
        let cost=m.npcReadiness!.cost(for:id,match:m)
        XCTAssertEqual(try NPCSelectionStore.workload(games:[game],id:id,on:day.adding(days:1)).fatigue,TrainingRules.round(98+cost-4))
        XCTAssertEqual(try NPCSelectionStore.workload(games:[game],id:bench,on:day.adding(days:1)).fatigue,76)
        m.playerRecords!.home.pitching[0].counts.pitches=200;try m.observeNPCWorkload(on:day.description)
        XCTAssertEqual(try NPCSelectionStore.workload(games:[.init(key:"cap",date:day,match:m)],id:id,on:day.adding(days:1)).fatigue,96)
        XCTAssertEqual(try NPCSelectionStore.workload(games:[game],id:id,on:day.adding(days:10)).fatigue,0)
    }
    func testObservedCountersRejectCorruptionAndLegacyDoesNotInventSegments() throws {
        let day=try GameDate("2026-09-20")
        var m=trackedMatch();try m.observeNPCWorkload(on:day.description)
        try m.npcReadiness!.validate(match:m,date:day.description)
        m.npcWorkload!.append(m.npcWorkload![0])
        XCTAssertThrowsError(try m.npcReadiness!.validate(match:m,date:day.description))
        m=trackedMatch();try m.observeNPCWorkload(on:day.description)
        m.playerRecords!.home.pitching[0].counts.pitches=1
        XCTAssertThrowsError(try m.npcReadiness!.validate(match:m,date:day.description))
        let ids=Set([m.npcAttack!.home,m.npcAttack!.away].flatMap {$0.batters.map(\.id)+[$0.starter.id,$0.relief.id]})
        m.npcReadiness=MatchNPCReadiness(date:day.description,players:ids.sorted().map {NPCReadinessPlayer(id:$0,fatigue:0)})
        m.npcWorkload=nil
        let bytes=try JSONEncoder().encode(m.npcReadiness)
        try m.observeNPCWorkload(on:day.adding(days:1).description)
        XCTAssertEqual(try JSONEncoder().encode(m.npcReadiness).count,bytes.count)
        let unknown=try NPCSelectionStore.workload(games:[.init(key:"old-incomplete",date:day,match:m)],id:m.npcAttack!.home.starter.id,on:day.adding(days:1))
        XCTAssertNil(unknown.trackingSince);XCTAssertNil(unknown.lastCost)
    }
    func testBenchTrackingDoesNotChangeAutomaticPitcherChoicesOrRNG() throws {
        let id=UUID(),date=try GameDate("2033-09-20"),fixture=SeasonFixture(number:1,date:date,homeID:"pro-comets",awayID:"pro-tides")
        let db=try CareerStore.makeContainer(inMemory:true),c=db.mainContext
        let roster=MatchNPCFielders.make(year:date.year,competition:"domestic-first-team",homeID:fixture.homeID,awayID:fixture.awayID),attack=MatchNPCAttack.makeComplete(roster:roster)
        let readiness=try NPCSelectionStore.readiness(playerID:id,attack:attack,bench:MatchBenchState.make(field:roster,attack:attack),date:date,in:c)
        var tracked=try AutomaticLeagueStore.simulate(playerID:id,fixture:fixture,competition:attack.competition,readiness:readiness)
        let plain=try AutomaticLeagueStore.simulate(playerID:id,fixture:fixture,competition:attack.competition)
        try tracked.npcReadiness!.validate(match:tracked,date:date.description)
        XCTAssertEqual(tracked.npcReadiness!.players.count,32)
        XCTAssertEqual(tracked.pitching,plain.pitching);XCTAssertEqual(tracked.bench,plain.bench)
        tracked.npcReadiness=nil;tracked.npcWorkload=nil;XCTAssertEqual(tracked,plain)
    }
}

@MainActor extension NPCWorkloadTests {
    func testPreparedManualCountersSaveRollbackRetryAndReopenBothRoles() async throws {
        enum Failure:Error {case save}
        for role in PlayerRole.allCases {
            let folder=FileManager.default.temporaryDirectory.appendingPathComponent("NPCWorkload-"+UUID().uuidString)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let url=folder.appendingPathComponent("career.store")
            var saved:Data!,id:UUID!
            do {
                let db=try CareerStore.makeContainer(url:url),c=db.mainContext
                var draft=PlayerDraft();draft.name="등판부담";draft.schoolID="hs-ref-001";draft.role=role
                let p=try LegacyPlayerFixture.create(draft,schools:SchoolCatalog.load(),in:c);id=p.id
                let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID==p.id})
                try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let row=try CareerMatchStore.start(player:p,state:s,in:c)
                while try row.snapshot().canPrepareRunning { _ = try CareerMatchStore.running(player:p,state:s,record:row,revision:row.revision,in:c) }
                let initial=row.payload,m=try row.snapshot(),d=m.delivery(pitchCode:"four-seam")
                let input:MatchInput=role == .batter ? .swing:.pitch
                let control=role == .batter ? ManualMatchInput(x:d.x,y:d.y,timing:MatchDelivery.contactPhase):ManualMatchInput(release:ManualMatchRules.releaseCenter)
                let prepared=try await CareerMatchStore.prepareManual(player:p,state:s,record:row,revision:row.revision,input:input,pitchCode:"four-seam",control:control)
                XCTAssertThrowsError(try CareerMatchStore.commitManual(prepared,player:p,state:s,record:row,in:c,save:{_ in throw Failure.save}))
                XCTAssertEqual(row.payload,initial)
                _ = try CareerMatchStore.commitManual(prepared,player:p,state:s,record:row,in:c)
                let updated=try row.snapshot();try updated.npcReadiness!.validate(match:updated,date:row.gameDate)
                XCTAssertEqual(updated.npcWorkload!.count,1)
                XCTAssertEqual(updated.npcWorkload!.last!.players,updated.npcReadiness!.observedCounts(match:updated))
                XCTAssertThrowsError(try CareerMatchStore.commitManual(prepared,player:p,state:s,record:row,in:c))
                saved=row.payload
            }
            let reopened=try CareerStore.makeContainer(url:url),c=reopened.mainContext,owner=id!
            let row=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate {$0.playerID==owner})).first)
            XCTAssertEqual(row.payload,saved);_ = try row.snapshot();XCTAssertFalse(c.hasChanges)
        }
    }
    func testAutomaticCarryActualResumeDateRollbackAndDiskReopen() throws {
        enum Failure:Error {case save}
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("NPCWeather-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let url=folder.appendingPathComponent("career.store")
        var saved:Data!,owner:UUID!,fixtureID:String!
        do {
            let (db,p,s)=try CareerCalendarTests().p14FirstTeamFixture(.batter,url:url),c=db.mainContext;owner=p.id
            let date=try GameDate(p.gameDate),plan=try s.competition(for:p,year:date.year),level=plan.membership!.level
            let f=try XCTUnwrap(plan.fixtures.first {$0.date==date && !$0.includes(plan.teamID) && MatchWeatherVenues.isOutdoor($0.homeID)});fixtureID=f.id
            let roster=MatchNPCFielders.make(year:date.year,competition:level,homeID:f.homeID,awayID:f.awayID),attack=MatchNPCAttack.makeComplete(roster:roster)
            let readiness=try NPCSelectionStore.readiness(playerID:p.id,attack:attack,bench:MatchBenchState.make(field:roster,attack:attack),date:date,in:c)
            let w=MatchWeather(version:2,fixtureID:f.id,date:f.date.description,homeID:f.homeID,kind:.rain,onsetHalf:2,windows:[.init(half:2,pitch:1)],unavailableOnLast:true)
            var m=try AutomaticLeagueStore.simulate(playerID:p.id,fixture:f,competition:level,readiness:readiness,weather:w)
            _ = try m.holdWeather(fixture:f,date:date.description,fatigue:0)
            let row=try CareerLeagueGameRecord(playerID:p.id,fixture:f,competition:level,match:m);c.insert(row);try c.save()
            try AutomaticLeagueStore.scheduleWeatherGames(player:p,state:s,date:date,in:c);try c.save()
            let resume=try GameDate(XCTUnwrap(row.snapshot().continuation?.resumeDate)),before=row.payload,pitcher=attack.home.starter.id
            let old=try NPCSelectionStore.evidence(playerID:p.id,rivalID:pitcher,teamID:f.homeID,position:"P",level:level,date:resume,in:c)
            XCTAssertNotNil(old.lastCost);XCTAssertTrue(try NPCSelectionStore.games(playerID:p.id,level:level,date:resume,in:c).isEmpty)
            do {try AutomaticLeagueStore.continueWeatherGames(player:p,state:s,date:resume,in:c);throw Failure.save}
            catch Failure.save {c.rollback()}
            XCTAssertEqual(row.payload,before)
            XCTAssertEqual(try NPCSelectionStore.evidence(playerID:p.id,rivalID:pitcher,teamID:f.homeID,position:"P",level:level,date:resume,in:c),old)
            try AutomaticLeagueStore.continueWeatherGames(player:p,state:s,date:resume,in:c);try c.save()
            let final=try row.snapshot(),posts=try XCTUnwrap(final.npcWorkload)
            XCTAssertEqual(posts.map(\.date),[date.description,resume.description])
            XCTAssertEqual(posts.last!.players,final.npcReadiness!.observedCounts(match:final));XCTAssertTrue(final.completed)
            XCTAssertEqual(try NPCSelectionStore.evidence(playerID:p.id,rivalID:pitcher,teamID:f.homeID,position:"P",level:level,date:resume,in:c),old)
            XCTAssertEqual(try NPCSelectionStore.games(playerID:p.id,level:level,date:resume.adding(days:1),in:c).count,1)
            saved=row.payload;try AutomaticLeagueStore.continueWeatherGames(player:p,state:s,date:resume,in:c)
            XCTAssertEqual(row.payload,saved);XCTAssertFalse(c.hasChanges)
        }
        let reopened=try CareerStore.makeContainer(url:url),c=reopened.mainContext
        let rows=try AutomaticLeagueStore.records(playerID:owner,includePending:true,in:c),row=try XCTUnwrap(rows.first {$0.fixtureID==fixtureID})
        XCTAssertEqual(row.payload,saved);_ = try row.snapshot();XCTAssertFalse(c.hasChanges)
    }
}

@MainActor extension NPCWorkloadTests {
    func auditSeason(_ matches:[CareerMatch],year:Int) throws {
        var daily:[String:[String:Double]]=[:],posts=0,relief2=0,relief3=0,carried=0
        func rounded(_ value:Double) -> Double {(value*10_000).rounded()/10_000}
        for m in matches {
            let readiness=try XCTUnwrap(m.npcReadiness),observed=try XCTUnwrap(m.npcWorkload)
            XCTAssertEqual(readiness.version,2);XCTAssertEqual(readiness.players.count,32)
            try readiness.validate(match:m,date:readiness.date)
            if m.continuation != nil {carried+=1}
            var prior:[String:Double]=[:]
            for post in observed {
                posts+=1
                for row in post.players {
                    let pitchers=[m.npcAttack!.home.starter,m.npcAttack!.away.starter]+m.bench!.home.pitchers+m.bench!.away.pitchers
                    let profile=pitchers.first {$0.id==row.id}?.profile
                    let raw=Double(row.plateAppearances)+Double(row.pitches)*(profile.map {0.3+0.002*(100-$0.stamina)} ?? 0)
                    let total=rounded(raw),delta=rounded(total-prior[row.id,default:0]);prior[row.id]=total
                    XCTAssertGreaterThanOrEqual(delta,0)
                    daily[post.date,default:[:]][row.id,default:0]+=delta
                }
            }
            for team in [m.playerRecords!.home,m.playerRecords!.away] {
                relief2+=team.pitching.filter {$0.id.hasSuffix("/bullpen/2") && $0.counts.pitches>0}.count
                relief3+=team.pitching.filter {$0.id.hasSuffix("/bullpen/3") && $0.counts.pitches>0}.count
            }
        }
        let byStart=Dictionary(grouping:matches,by:{$0.npcReadiness!.date}),allIDs=Set(matches.flatMap {$0.npcReadiness!.players.map(\.id)})
        var expected=Dictionary(uniqueKeysWithValues:allIDs.map {($0,0.0)}),checked=0
        var date=try GameDate(String(format:"%04d-04-01",year))
        let end=try GameDate(XCTUnwrap(daily.keys.max())).adding(days:1)
        while date <= end {
            for m in byStart[date.description] ?? [] {
                for row in m.npcReadiness!.players {
                    XCTAssertEqual(row.fatigue,expected[row.id,default:0],accuracy:0.00011,"\(m.playerRecords!.fixtureID)/\(row.id)")
                    checked+=1
                }
            }
            for id in allIDs {
                let load=daily[date.description]?[id] ?? 0
                expected[id]=rounded(max(0,min(100,expected[id,default:0]+load)-4-(load == 0 ? 18:0)))
            }
            date=date.adding(days:1)
        }
        let data:[String:Any]=["year":year,"matches":matches.count,"datePostings":posts,"readinessChecks":checked,"relief2Appearances":relief2,"relief3Appearances":relief3,"carried":carried,"scope":"actual stored seasons; independent dated count-cost/recovery oracle, fixed pregame readiness"]
        print("NPC_SEASON_REPORT "+String(decoding:try JSONSerialization.data(withJSONObject:data,options:[.sortedKeys]),as:UTF8.self))
    }
    func testNaturalNPCSeasonKBOBatter() throws {
        try WeatherSeasonValidationTests().natural("domestic-first-team",cohort:0,audit:auditSeason)
    }
    func testNaturalNPCSeasonNPBPitcher() throws {
        try WeatherSeasonValidationTests().natural("npb-first-team",cohort:1,audit:auditSeason)
    }
    func testNaturalNPCSeasonMLBPitcher() throws {
        try WeatherSeasonValidationTests().natural("mlb-first-team",cohort:1,audit:auditSeason)
    }
}

@MainActor extension NPCWorkloadTests {
    func testHeldGameOtherCompletedGameAndLaterResumeUseActualPitchDates() throws {
        let (db,p,s)=try CareerCalendarTests().p14FirstTeamFixture(.batter),c=db.mainContext
        let day=try GameDate(p.gameDate),plan=try s.competition(for:p,year:day.year),level=plan.membership!.level
        let f=try XCTUnwrap(plan.fixtures.first {$0.date==day && !$0.includes(plan.teamID) && MatchWeatherVenues.isOutdoor($0.homeID)})
        func readiness(_ fixture:SeasonFixture) throws -> MatchNPCReadiness {
            let field=MatchNPCFielders.make(year:day.year,competition:level,homeID:fixture.homeID,awayID:fixture.awayID),attack=MatchNPCAttack.makeComplete(roster:field)
            return try NPCSelectionStore.readiness(playerID:p.id,attack:attack,bench:MatchBenchState.make(field:field,attack:attack),date:fixture.date,in:c)
        }
        let w=MatchWeather(version:2,fixtureID:f.id,date:day.description,homeID:f.homeID,kind:.rain,onsetHalf:9,windows:[.init(half:9,pitch:1)],unavailableOnLast:true)
        var original=try AutomaticLeagueStore.simulate(playerID:p.id,fixture:f,competition:level,readiness:readiness(f),weather:w)
        _ = try original.holdWeather(fixture:f,date:day.description,fatigue:0)
        let known=original.eligibility;original.eligibility=nil
        let held=try CareerLeagueGameRecord(playerID:p.id,fixture:f,competition:level,match:original);c.insert(held);try c.save()
        let later=try XCTUnwrap(plan.fixtures.first {$0.date>day && $0.includes(f.homeID) && MatchWeatherVenues.isOutdoor($0.homeID)})
        let dry=MatchWeather(version:2,fixtureID:later.id,date:later.date.description,homeID:later.homeID,kind:nil,windows:[])
        let other=try AutomaticLeagueStore.simulate(playerID:p.id,fixture:later,competition:level,readiness:readiness(later),weather:dry)
        XCTAssertTrue(other.completed);c.insert(try CareerLeagueGameRecord(playerID:p.id,fixture:later,competition:level,match:other));try c.save()
        var resumed=try held.snapshot();resumed.eligibility=known;held.payload=try JSONEncoder().encode(resumed);try c.save()
        try AutomaticLeagueStore.scheduleWeatherGames(player:p,state:s,date:later.date.adding(days:1),in:c);try c.save()
        let resume=try GameDate(XCTUnwrap(held.snapshot().continuation?.resumeDate))
        try AutomaticLeagueStore.continueWeatherGames(player:p,state:s,date:resume,in:c);try c.save()
        let final=try held.snapshot(),posts=try XCTUnwrap(final.npcWorkload),previous=posts[0]
        let pitcher=try XCTUnwrap(posts.last!.players.first {row in
            row.id.hasPrefix("npc-v1/\(level)/\(day.year)/\(f.homeID)/P/") && row.pitches > (previous.players.first {$0.id==row.id}?.pitches ?? 0)
        })
        let profile=try XCTUnwrap(final.npcReadiness!.pitcher(pitcher.id,match:final)?.profile)
        func raw(_ count:NPCWorkloadCount) -> Double {Double(count.plateAppearances)+Double(count.pitches)*(0.3+0.002*(100-profile.stamina))}
        var loads:[String:Double]=[:],before=0.0
        for post in posts {
            let value=raw(try XCTUnwrap(post.players.first {$0.id==pitcher.id}))
            loads[post.date,default:0]+=value-before;before=value
        }
        if let count=other.npcWorkload!.last!.players.first(where:{$0.id==pitcher.id}) {loads[later.date.description,default:0]+=raw(count)}
        var expected=0.0,date=day
        let end=resume.adding(days:1)
        while date<end {
            let cost=loads[date.description,default:0]
            expected=TrainingRules.round(max(0,min(100,expected+cost)-4-(cost == 0 ? 18:0)));date=date.adding(days:1)
        }
        let result=try NPCSelectionStore.evidence(playerID:p.id,rivalID:pitcher.id,teamID:f.homeID,position:"P",level:level,date:end,in:c)
        XCTAssertEqual(result.fatigue,expected,accuracy:0.00011);XCTAssertEqual(result.lastWorkloadDate,resume.description)
        XCTAssertEqual(final.npcReadiness,original.npcReadiness)
        XCTAssertEqual(posts.map(\.date),[day.description,resume.description])
        XCTAssertFalse(try AutomaticLeagueStore.records(playerID:p.id,includePending:true,in:c).contains {try !$0.snapshot().completed})
    }
}
