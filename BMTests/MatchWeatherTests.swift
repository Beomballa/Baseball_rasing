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
            let f = SeasonFixture(number: i+1, date: try GameDate("2026-04-07"), homeID: "kbo-1", awayID: "sample-\(i)")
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
        XCTAssertFalse(MatchWeather.naturalEventsEnabled)
        let f = SeasonFixture(number: 1, date: try GameDate("2026-04-07"), homeID: "pro-comets", awayID: "pro-tides")
        var m = fresh(); let random = m.random
        m.enableWeather(fixture: f); XCTAssertNil(m.weather)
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
