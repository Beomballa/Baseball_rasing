import XCTest
import SwiftData
import SwiftUI
@testable import BM

@MainActor final class MatchBenchTests: XCTestCase {
    func fresh(_ role: PlayerRole = .batter, home: Bool? = nil) -> CareerMatch {
        var match=InplayIntegrationTests().makeMatch(role:role,isHome:home)
        match.enableBench()
        match.playerRecords=MatchPlayerRecords.make(match:match,careerID:match.playerRecords!.careerID,fixtureID:"integration-205",
            trackEarnedRuns:true,trackDecisions:true,trackFielding:true,trackPlateTrace:true)
        match.enablePitchEvents();match.enableRunning();match.enableFieldReview();match.enableSpecialPlays();match.enableAppeals();match.enableOfficialReviews()
        return match
    }
    func validate(_ m: CareerMatch) throws {
        let checks: [(String, () throws -> Void)] = [
            ("pitching",{try m.validatePitching()}),("runner",{try m.validateRunnerManagement()}),
            ("records",{try m.playerRecords?.validate(match:m)}),("events",{try m.validatePitchEvents()}),
            ("running",{try m.validateRunning()}),("HR",{try m.validateHomeRuns()}),("review",{try m.validateFieldReviews()}),("special",{try m.validateSpecialPlays()}),("appeal",{try m.validateAppeals()}),("official",{try m.validateOfficialReviews()}),("field",{try m.validateDetailedField()}),("innings",{try m.inningScores?.validate(match:m)})]
        for (label,check) in checks {do {try check()} catch {print("P13 invalid",label,m.role,m.isHome,m.random,m.half,m.homeOrder,m.awayOrder);throw error}}

    }
    func testFixedThreePlusThreeAndLegacyJSONBoundary() throws {
        let legacy=InplayIntegrationTests().makeMatch(),m=fresh()
        XCTAssertNil(legacy.bench);XCTAssertEqual(legacy.playerRecords?.home.pitching.count,2)
        var oldPitcher=InplayIntegrationTests().makeMatch(role:.pitcher, isHome:true)
        oldPitcher.pitching?.homeChange = .init(half:0,outs:1,order:1,pitches:90,fatigue:0,reason:"투구 수 한도",inheritedBases:[],outsAtExit:1,runsAtExit:0)
        XCTAssertFalse(oldPitcher.ownPitcherActive);XCTAssertTrue(oldPitcher.ownFieldingActive, "옛 경기의 수비 능력 적용 경계는 소급 변경하지 않는다.")
        XCTAssertEqual(m.bench?.home.fielders.count,3);XCTAssertEqual(m.bench?.away.pitchers.count,3)
        XCTAssertEqual(m.random,legacy.random);XCTAssertEqual(m.playerRecords?.home.pitching.count,4)
        XCTAssertEqual(Set(m.bench!.home.fielders.map(\.id)+m.bench!.home.pitchers.map(\.id)).count,6)
        try validate(m)
        XCTAssertEqual(try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(m)),m)
    }
    func testCompleteGamesValidateEachRoleHomeAndAwayWithMultiplePitchers() throws {
        for role in PlayerRole.allCases { for home in [false,true] { for seed in 1...3 {
            var m=fresh(role,home:home);m.random=UInt64(seed)
            try m.advance(.automatic)
            XCTAssertTrue(m.completed);XCTAssertNotNil(m.bench);try validate(m)
        } } }
    }
    func testReservedCPUOpportunityStopsBeforeNextFirstPitchWithoutReservationDoesNotStop() throws {
        for role in PlayerRole.allCases {
            var m=fresh(role);m.settle()
            // 실제 내 입력 도중 예약한 뒤 가장 가까운 확정 타석 경계에서 대기한다.
            while m.balls == 0 && m.strikes == 0 && !m.completed {
                if m.canPrepareRunning {try m.advanceRunning()} else {try m.advance(role == .batter ? .watch:.pitch,pitchCode:"four-seam")}
            }
            let start=m
            try m.reserveBenchOpportunity()
            for _ in 0..<30 where !m.benchWindow && !m.completed {
                if m.canPrepareRunning {try m.advanceRunning()} else {try m.advance(role == .batter ? .watch:.pitch,pitchCode:"four-seam")}
            }
            XCTAssertTrue(m.benchWindow);XCTAssertEqual(m.balls,0);XCTAssertEqual(m.strikes,0)
            XCTAssertFalse(m.bench!.waitRequested)
            let paused=m;m.settle();XCTAssertEqual(m,paused);try validate(m)
            var direct=start;try direct.advance(.automatic);XCTAssertTrue(direct.completed);XCTAssertFalse(direct.bench!.waiting)
            var restored=try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(m))
            try restored.releaseBenchWindow();XCTAssertFalse(restored.bench!.waiting);try validate(restored)
        }
    }
    func testOwnVoluntaryExitPreservesSlotAndWaitsForExplicitFinish() throws {
        var m=fresh();m.settle();try m.reserveBenchOpportunity()
        let own=m.playerRecords!.careerID.uuidString,candidate=m.bench!.home.fielders[1].id
        let request=MatchBenchRequest(id:"own-exit",role:.pinchHit,outgoing:own,preferred:candidate,half:m.half,order:m.benchOrder)
        let before=m.line,pitches=m.playerRecords!.away.pitchingTotal.pitches
        XCTAssertTrue(try m.requestBench(request).accepted);XCTAssertFalse(m.ownAtBat)
        XCTAssertEqual(m.playerRecords!.home.batterID(order:0,relief:false),candidate)
        let once=m;XCTAssertEqual(try m.requestBench(request),once.bench!.responses.last);XCTAssertEqual(m,once)
        m.settle();XCTAssertEqual(m,once);XCTAssertEqual(m.line,before);XCTAssertEqual(m.playerRecords!.away.pitchingTotal.pitches,pitches)
        XCTAssertThrowsError(try m.advance(.swing));try validate(m)
        try m.advance(.automatic);XCTAssertTrue(m.completed);XCTAssertEqual(m.line,before);try validate(m)
    }
    func testUnavailablePreferredDoesNotSubstituteOrReroll() throws {
        var m=fresh();m.settle();try m.reserveBenchOpportunity()
        let before=m,request=MatchBenchRequest(id:"bad-preferred",role:.pinchHit,outgoing:m.playerRecords!.careerID.uuidString,preferred:"unknown",half:m.half,order:m.benchOrder)
        let response=try m.requestBench(request);XCTAssertFalse(response.accepted)
        XCTAssertEqual(m.playerRecords,before.playerRecords);XCTAssertEqual(m.random,before.random);XCTAssertEqual(m.bench!.changes,before.bench!.changes)
        let once=m;_ = try m.requestBench(request);XCTAssertEqual(m,once);try validate(m)
    }
    func testThreeRelieversHaveIndependentPitchCountsAndNoReentry() throws {
        var m=fresh(.pitcher,home:true);try m.reserveBenchOpportunity()
        let before=m.random
        for next in [2,1,3] {
            let active=m.playerRecords!.home.pitching[m.currentPitcherIndex(home:true)].id
            // 코치 전략과 별도로 원장의 실제 연속 구원 교체 불변식을 검증한다.
            m.replaceBenchPitcher(home:true,incoming:next,reason:"교체 요청")
            XCTAssertNotEqual(active,m.playerRecords!.home.pitching[m.currentPitcherIndex(home:true)].id)
        }
        m.replaceBenchPitcher(home:true,incoming:2,reason:"교체 요청")
        XCTAssertEqual(m.currentPitcherIndex(home:true),3);XCTAssertEqual(m.random,before)
        XCTAssertEqual(m.pitching!.exits!.count,3);try validate(m)
        try m.advance(.automatic);try validate(m)
    }
    func testRequestAndReservationSaveRollbackDuplicateAndStale() throws {
        enum Failure:Error {case save}
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        var draft=PlayerDraft();draft.name="교체검증";draft.schoolID="hs-ref-001";draft.role = .batter
        let p=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c)
        let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        print("P13 store start");let r=try CareerMatchStore.start(player:p,state:s,in:c);print("P13 store ready")
        try CareerMatchStore.benchOpportunity(player:p,state:s,record:r,revision:r.revision,reserve:true,in:c)
        let m=try r.snapshot(),request=MatchBenchRequest(id:"disk-request",role:.pinchHit,outgoing:p.id.uuidString,preferred:nil,half:m.half,order:m.benchOrder)
        let payload=r.payload,revision=r.revision,calendar=s.revision
        var probe=m;_ = try probe.requestBench(request);try validate(probe)
        try probe.eligibility?.validate(match:probe,fixture:r.fixtureID,date:r.gameDate)
        try probe.positionExperience?.validate(match:probe);try probe.abilityExperience?.validate(match:probe)
        XCTAssertThrowsError(try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:revision,request:request,in:c,save:{_ in throw Failure.save}))
        XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,revision);XCTAssertEqual(s.revision,calendar)
        XCTAssertTrue(try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:r.revision,request:request,in:c).accepted)
        let saved=r.payload,rr=r.revision
        _ = try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:revision,request:request,in:c)
        XCTAssertEqual(r.payload,saved);XCTAssertEqual(r.revision,rr)
        var stale=request;stale=MatchBenchRequest(id:"changed",role:stale.role,outgoing:stale.outgoing,preferred:nil,half:stale.half,order:stale.order)
        XCTAssertThrowsError(try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:revision,request:stale,in:c))
    }
}

@MainActor extension MatchBenchTests {
    func testPinchRunnerDuringPendingCorrectionKeepsResponsibilityAndRebuildsSameToken() throws {
        var m=fresh(.batter,home:false)
        try MatchOfficialReviewTests().errorPlate(&m)
        let old=m.playerRecords!.runners[0]!,token=m.playerRecords!.earned!.runners[0]!.token
        let pitcher=m.runnerProfiles![0]!.responsiblePitcher
        try m.reserveBenchOpportunity()
        let request=MatchBenchRequest(id:"pending-pr",role:.pinchRun,outgoing:old,preferred:nil,half:m.half,order:m.benchOrder)
        let response=try m.requestBench(request);XCTAssertTrue(response.accepted)
        XCTAssertEqual(m.playerRecords!.runners[0],response.incoming);XCTAssertEqual(m.playerRecords!.earned!.runners[0]!.token,token)
        XCTAssertEqual(m.runnerProfiles![0]!.responsiblePitcher,pitcher)
        try validate(m);try m.advance(.automatic);try validate(m)
        XCTAssertNil(m.officialReview?.pending);XCTAssertFalse(m.officialReview!.changes.isEmpty)
    }
    func testInheritedRunnerAcrossChosenRelieverAndOfficialCorrectionIsChargedToOriginalPitcher() throws {
        var m=fresh(.pitcher,home:true)
        try MatchOfficialReviewTests().errorPlate(&m)
        let runner=m.playerRecords!.runners[0]!
        try m.reserveBenchOpportunity()
        let request=MatchBenchRequest(id:"own-relief",role:.relief,outgoing:m.playerRecords!.careerID.uuidString,preferred:m.bench!.home.pitchers[1].id,half:m.half,order:m.benchOrder)
        XCTAssertTrue(try m.requestBench(request).accepted);XCTAssertEqual(m.currentPitcherIndex(home:true),2)
        XCTAssertEqual(m.playerRecords!.runners[0],runner);XCTAssertEqual(m.runnerProfiles![0]!.responsiblePitcher,"home-starter")
        let ownPitches=m.line.pitches
        InplayIntegrationTests().plate("홈런",in:&m)
        XCTAssertEqual(m.playerRecords!.home.pitching[0].counts.runsAllowed,1)
        XCTAssertEqual(m.playerRecords!.home.pitching[2].counts.runsAllowed,1)
        XCTAssertEqual(m.line.pitches,ownPitches);XCTAssertEqual(m.line.runsAllowed,1)
        try validate(m);try m.advance(.automatic);try validate(m)
    }
    func testDefensiveReplacementLineupRatingsJournalAndPastBoundary() throws {
        var m=fresh(.batter,home:true)
        try m.reserveBenchOpportunity()
        let own=m.playerRecords!.careerID.uuidString,oldHalf=m.half
        let request=MatchBenchRequest(id:"defense",role:.defense,outgoing:own,preferred:m.bench!.home.fielders[1].id,half:m.half,order:m.benchOrder)
        XCTAssertTrue(try m.requestBench(request).accepted)
        let lineup=MatchLineupComparison(match:m,fixtureID:"integration-205",careerName:"검증",homeName:"홈팀",awayName:"원정팀")
        XCTAssertEqual(lineup.home.entries[0].playerID,request.preferred);XCTAssertEqual(lineup.home.entries[0].ratings.count,6)
        let journal=MatchSubstitutionJournal(match:m,careerName:"검증",homeName:"홈팀",awayName:"원정팀")
        XCTAssertEqual(journal.count,1);XCTAssertEqual(journal.groups[0].entries[0].kind,"수비 교체")
        var historical=m;historical.half=oldHalf-1
        let past=MatchLineupComparison(match:historical,fixtureID:"integration-205",careerName:"검증",homeName:"홈팀",awayName:"원정팀")
        XCTAssertEqual(past.home.entries[0].playerID,own)
        try validate(m)
    }
    func testAutomaticLeagueUsesSameFixedRostersAndCompletesWithoutWaiting() throws {
        let fixture=SeasonFixture(number:1,date:try GameDate("2026-04-01"),homeID:"hs-ref-001",awayID:"hs-ref-002")
        let m=try AutomaticLeagueStore.simulate(playerID:UUID(),fixture:fixture,competition:"highschool")
        XCTAssertTrue(m.completed);XCTAssertEqual(m.playerRecords!.home.pitching.count,4);XCTAssertEqual(m.bench!.away.fielders.count,3)
        XCTAssertFalse(m.bench!.waiting);XCTAssertFalse(m.bench!.waitRequested)
        try m.playerRecords!.validate(match:m)
    }
    func testDiskReopenPreservesConfirmedRequestAndReadDoesNotWrite() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("bench.store")
        var payload=Data(),revision=0
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            var draft=PlayerDraft();draft.name="명단재열기";draft.schoolID="hs-ref-001";draft.role = .batter
            let p=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c)
            let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let r=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.benchOpportunity(player:p,state:s,record:r,revision:r.revision,reserve:true,in:c)
            let m=try r.snapshot(),request=MatchBenchRequest(id:"reopen",role:.pinchHit,outgoing:p.id.uuidString,preferred:nil,half:m.half,order:m.benchOrder)
            XCTAssertTrue(try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:r.revision,request:request,in:c).accepted)
            payload=r.payload;revision=r.revision
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first)
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,revision)
            let m=try r.snapshot();XCTAssertEqual(m.bench!.responses.count,1);XCTAssertEqual(m.bench!.changes.count,1);XCTAssertNotNil(m.ownBenchExit)
            XCTAssertFalse(c.hasChanges)
        }
    }
}

@MainActor extension MatchBenchTests {
    func testNativeBenchRoleFirstSmallAndLargeTypeDoesNotWriteOnOpen() throws {
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        var draft=PlayerDraft();draft.name="벤치화면";draft.schoolID="hs-ref-001";draft.role = .batter
        let p=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c)
        let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let r=try CareerMatchStore.start(player:p,state:s,in:c)
        try CareerMatchStore.benchOpportunity(player:p,state:s,record:r,revision:r.revision,reserve:true,in:c)
        let payload=r.payload,revision=r.revision
        for width in [320.0,390.0] {for size in [DynamicTypeSize.large,.accessibility3] {
            let view=MatchBenchSheet(player:p,calendar:s,record:r).modelContext(c).environment(\.dynamicTypeSize,size).frame(width:width,height:844)
            let scene=try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap {$0 as? UIWindowScene}.first)
            let previous=scene.windows.first {$0.isKeyWindow},window=UIWindow(windowScene:scene)
            window.frame=CGRect(x:0,y:0,width:width,height:844);window.rootViewController=UIHostingController(rootView:view)
            window.makeKeyAndVisible();defer {window.isHidden=true;previous?.makeKey()}
            window.rootViewController?.view.layoutIfNeeded();RunLoop.main.run(until:Date().addingTimeInterval(0.2))
            var drawn=false
            let image=UIGraphicsImageRenderer(bounds:window.bounds).image {_ in drawn=window.drawHierarchy(in:window.bounds,afterScreenUpdates:true)}
            XCTAssertTrue(drawn);let attachment=XCTAttachment(image:image);attachment.name="P13 벤치 \(Int(width)) \(size)";attachment.lifetime = .keepAlways;add(attachment)
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,revision)
        }}
    }
}

@MainActor extension MatchBenchTests {
    func testScoutingReferenceSeparatesNewBenchFromLegacyEnvironment() throws {
        let values=PlayerArchetype.choices(for:.batter)[0].values
        func fixture(_ bench: Int?) -> CareerMatch {
            ScoutingReferenceSimulation.fixture(role:.batter,position:"SS",values:values,seed:991,home:true,tracked:true,
                battedBallVersion:1,npcFieldersVersion:1,npcAttackVersion:2,pitchEventsVersion:1,runningVersion:1,
                fieldReviewVersion:1,specialRulesVersion:1,appealRulesVersion:1,officialReviewVersion:1,benchVersion:bench)
        }
        let old=fixture(nil);var current=fixture(1)
        XCTAssertTrue(try XCTUnwrap(old.scoutingEnvironment).contains("-pitching1-"))
        let key=try XCTUnwrap(current.scoutingEnvironment)
        XCTAssertTrue(key.contains("-pitching2-"));XCTAssertTrue(key.contains("-bench1-"));XCTAssertNotEqual(key,old.scoutingEnvironment)
        try current.advance(.automatic);try validate(current)
        XCTAssertEqual(current.scoutingEnvironment?.components(separatedBy:"/").dropLast(),key.components(separatedBy:"/").dropLast())
    }
}

@MainActor extension MatchBenchTests {
    func testPrepareP13NormalEntryFixtures() throws {
        for index in 0..<3 {
            let pitcher=index == 1
            let session=String(format:"B013B013-2026-4128-8000-%012d",index+1)
            let url=FileManager.default.temporaryDirectory.appendingPathComponent("live-career-"+session+".store")
            // 이 테스트가 소유한 두 QA 세션만 새로 준비한다. 사용자 저장에는 접근하지 않는다.
            for suffix in ["","-wal","-shm"] {try? FileManager.default.removeItem(atPath:url.path+suffix)}
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            var draft=PlayerDraft();draft.name=pitcher ? "불펜인수":"벤치인수";draft.schoolID="hs-ref-001";draft.role=pitcher ? .pitcher:.batter
            let p=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c)
            let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let r=try CareerMatchStore.startPrepared(player:p,state:s,choice:pitcher ? .control:.contact,date:p.gameDate,revision:s.revision,in:c)
            XCTAssertEqual(try r.snapshot().bench!.home.fielders.count,3)
            if index == 2 {
                try CareerMatchStore.benchOpportunity(player:p,state:s,record:r,revision:r.revision,reserve:true,in:c)
                let m=try r.snapshot()
                let request=MatchBenchRequest(id:"qa-first-denial",role:.pinchHit,outgoing:p.id.uuidString,preferred:"unavailable",half:m.half,order:m.benchOrder)
                XCTAssertFalse(try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:r.revision,request:request,in:c).accepted)
            }
            try c.save()
        }
    }
}

@MainActor extension MatchBenchTests {
    func testPickoffOutAfterSecondRelieverCreditsActualPitcherOnly() throws {
        var m=fresh(.pitcher,home:true)
        InplayIntegrationTests().plate("볼넷",in:&m)
        // 견제 아웃이 실제 도착 시간 비교로 발생하도록 주력 입력만 고정한다.
        let old=try XCTUnwrap(m.runnerProfiles![0])
        let slow=FieldRunnerProfile(speed:0,own:false,responsiblePitcher:old.responsiblePitcher,id:old.id)
        m.runnerProfiles?[0]=slow;m.playerRecords?.earned?.replaceRunner(old.id!,with:slow)
        m.replaceBenchPitcher(home:true,incoming:2,reason:"교체 요청")
        let before=MatchPitchState(m),prior=m.playerRecords!.home.pitching.map {$0.counts.outs}
        let play=try XCTUnwrap(MatchRunningRules.play(match:m,kind:.pickoff,id:"running:1",aggressive:true))
        XCTAssertTrue(play.out);XCTAssertEqual(play.outsAdded,1)
        m.applyRunning(play,before:before,movement:before)
        XCTAssertEqual(m.playerRecords!.home.pitching[0].counts.outs,prior[0])
        XCTAssertEqual(m.playerRecords!.home.pitching[1].counts.outs,prior[1])
        XCTAssertEqual(m.playerRecords!.home.pitching[2].counts.outs,prior[2]+1)
        try validate(m)
    }
}

@MainActor extension MatchBenchTests {
    func testAutomaticLeaguePreviouslyFailingDateSeed() throws {
        let schools=try SchoolCatalog.load()
        var draft=PlayerDraft();draft.schoolID="hs-ref-001";draft.name="XP진단"
        let p=CareerPlayer(draft:draft,school:try XCTUnwrap(schools.first {$0.id == draft.schoolID}))
        p.id=try XCTUnwrap(UUID(uuidString:"F269B0C7-A4A6-4A57-B57A-5FBFDDEA2956"))
        let s=CareerCalendarState(player:p,schools:schools,legacySave:false,currentLeagueRules:true)
        let plan=try s.competition(for:p,year:2026)
        for fixture in plan.fixtures where fixture.date.description == "2026-04-07" && !fixture.includes(plan.teamID) {
            print("P13_XP league",fixture.id)
            // 3루타 뒤 송구 실책으로 홈인한 실제 난수 경로를 보존한다.
            let m=try AutomaticLeagueStore.simulate(playerID:p.id,fixture:fixture,competition:"highschool")
            try validate(m)
            let row=try CareerLeagueGameRecord(playerID:p.id,fixture:fixture,competition:"highschool",match:m)
            _ = try row.snapshot()
        }
    }
}

@MainActor extension MatchBenchTests {
    func testOneDifferentCandidateAfterDenialCannotBeResetByNewIDOrReopen() throws {
        var m=fresh(.batter,home:true);try m.reserveBenchOpportunity()
        let outgoing=m.playerRecords!.home.pitching[0].id,candidates=m.bench!.home.pitchers.map(\.id)
        func request(_ id:String,_ candidate:String?) -> MatchBenchRequest {
            MatchBenchRequest(id:id,role:.relief,outgoing:outgoing,preferred:candidate,half:m.half,order:m.benchOrder)
        }
        let first=request("first",candidates[0]),before=m
        XCTAssertFalse(try m.requestBench(first).accepted)
        XCTAssertEqual(m.playerRecords,before.playerRecords);XCTAssertEqual(m.random,before.random)
        let once=m
        XCTAssertEqual(try m.requestBench(request("same-new-id",candidates[0])),once.bench!.responses[0])
        XCTAssertEqual(m,once)
        XCTAssertThrowsError(try m.requestBench(request("role-only-after-denial",nil)));XCTAssertEqual(m,once)
        m=try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(m))
        XCTAssertFalse(try m.requestBench(request("second",candidates[1])).accepted)
        let twice=m
        XCTAssertThrowsError(try m.requestBench(request("third",candidates[2])));XCTAssertEqual(m,twice)
        XCTAssertEqual(try m.requestBench(first),twice.bench!.responses[0]);XCTAssertEqual(m,twice)
        try validate(m)
        // 타석의 첫 공이 실제로 처리되면 새 ID로 이전 창에 소급하지 못한다.
        try m.releaseBenchWindow()
        XCTAssertThrowsError(try m.requestBench(request("expired",candidates[2])))
    }
    func testRoleOnlyDenialRecordsEvaluatedCandidateAndAllowsOneDifferentCandidate() throws {
        var m=fresh(.batter,home:true);try m.reserveBenchOpportunity()
        let outgoing=m.playerRecords!.home.pitching[0].id
        let first=MatchBenchRequest(id:"role-only",role:.relief,outgoing:outgoing,preferred:nil,half:m.half,order:m.benchOrder)
        let response=try m.requestBench(first);XCTAssertFalse(response.accepted)
        let proposed=try XCTUnwrap(response.proposed),before=m
        let same=MatchBenchRequest(id:"explicit-same",role:.relief,outgoing:outgoing,preferred:proposed,half:m.half,order:m.benchOrder)
        XCTAssertEqual(try m.requestBench(same),response);XCTAssertEqual(m,before)
        let other=try XCTUnwrap(m.bench!.home.pitchers.first {$0.id != proposed})
        let next=MatchBenchRequest(id:"different",role:.relief,outgoing:outgoing,preferred:other.id,half:m.half,order:m.benchOrder)
        XCTAssertFalse(try m.requestBench(next).accepted);XCTAssertEqual(m.bench!.responses.count,2)
        try validate(m)
        var corrupt=m
        let forged=MatchBenchRequest(id:"forged",role:first.role,outgoing:first.outgoing,preferred:proposed,half:first.half,order:first.order)
        corrupt.bench?.responses[1]=MatchBenchResponse(request:forged,accepted:false,incoming:nil,reason:"forged",proposed:proposed)
        XCTAssertThrowsError(try corrupt.validateBench())
        var legacy=m;legacy.bench?.proposalVersion=nil
        let data=try JSONEncoder().encode(legacy)
        var object=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        var bench=try XCTUnwrap(object["bench"] as? [String:Any]);bench.removeValue(forKey:"proposalVersion")
        bench["responses"]=(bench["responses"] as? [[String:Any]])?.map {row in var old=row;old.removeValue(forKey:"proposed");return old}
        object["bench"]=bench
        let restored=try JSONDecoder().decode(CareerMatch.self,from:JSONSerialization.data(withJSONObject:object))
        XCTAssertNil(restored.bench!.proposalVersion);try validate(restored)
    }
    func testCancelReservedOpportunityDoesNotPauseOrChangeNextPitch() throws {
        for role in PlayerRole.allCases {
            var m=fresh(role);m.settle()
            for _ in 0..<12 where m.balls == 0 && m.strikes == 0 {
                if m.canPrepareRunning {try m.advanceRunning()} else {try m.advance(role == .batter ? .watch:.pitch,pitchCode:"four-seam")}
            }
            XCTAssertFalse(m.balls == 0 && m.strikes == 0)
            let original=m
            try m.reserveBenchOpportunity();XCTAssertTrue(m.bench!.waitRequested)
            m.bench?.waitRequested=false
            XCTAssertEqual(m,original)
            var control=original;try m.advance(.automatic);try control.advance(.automatic)
            XCTAssertEqual(m,control);XCTAssertTrue(m.completed);try validate(m)
        }
    }
    func testAdditionalProposalSaveFailureRetryDiskReopenAndDateCarryKeepOneReceipt() throws {
        enum Failure:Error {case save}
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("bench-reproposal-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store")
        var second:MatchBenchRequest!,savedRevision=0
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            var draft=PlayerDraft();draft.name="재제안";draft.schoolID="hs-ref-001"
            let p=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c)
            let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let r=try CareerMatchStore.start(player:p,state:s,in:c)
            try CareerMatchStore.benchOpportunity(player:p,state:s,record:r,revision:r.revision,reserve:true,in:c)
            let m=try r.snapshot()
            let first=MatchBenchRequest(id:"denied",role:.pinchHit,outgoing:p.id.uuidString,preferred:"not-available",half:m.half,order:m.benchOrder)
            XCTAssertFalse(try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:r.revision,request:first,in:c).accepted)
            let payload=r.payload,revision=r.revision,calendar=s.revision
            let repeatRequest=MatchBenchRequest(id:"same-intent-new-uuid",role:first.role,outgoing:first.outgoing,preferred:first.preferred,half:first.half,order:first.order)
            _ = try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:revision,request:repeatRequest,in:c)
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,revision);XCTAssertEqual(s.revision,calendar)
            let candidate=try XCTUnwrap(m.benchCandidates(role:.pinchHit,outgoing:p.id.uuidString,home:m.isHome).first)
            second=MatchBenchRequest(id:"additional",role:first.role,outgoing:first.outgoing,preferred:candidate,half:first.half,order:first.order)
            XCTAssertThrowsError(try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:revision,request:second,in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,revision);XCTAssertEqual(s.revision,calendar)
            XCTAssertTrue(try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:revision,request:second,in:c).accepted)
            savedRevision=r.revision
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first)
            let payload=r.payload
            XCTAssertEqual(try r.snapshot().bench!.responses.count,2);XCTAssertEqual(try r.snapshot().bench!.changes.count,1)
            XCTAssertTrue(try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:savedRevision-1,request:second,in:c).accepted)
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,savedRevision);XCTAssertFalse(c.hasChanges)
            try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            try CareerMatchStore.scheduleResume(player:p,state:s,record:r,revision:r.revision,on:GameDate(p.gameDate),in:c)
            try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c)
            XCTAssertEqual(try r.snapshot().bench!.responses.count,2)
            do { try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c) }
            catch {
                var probe = try r.snapshot()
                print("P13 resume failure",p.id,probe.random,probe.weather == nil)
                let input = XCTAttachment(data:r.payload,uniformTypeIdentifier:"public.json")
                input.name = "P13 resumed failure before automatic"; input.lifetime = .keepAlways; add(input)
                try probe.advance(.automatic)
                let result = XCTAttachment(data:try JSONEncoder().encode(probe),uniformTypeIdentifier:"public.json")
                result.name = "P13 resumed failure projected automatic"; result.lifetime = .keepAlways; add(result)
                try validate(probe)
                print("P13 probe domain valid")
                try CareerMatchStore.prepareCompletionSettlement(&probe,player:p,record:r,in:c)
                try validate(probe)
                try probe.continuation?.validate(match:probe,original:r.gameDate)
                print("P13 probe continuation valid")
                try probe.positionExperience?.validate(match:probe)
                print("P13 probe position valid")
                try probe.abilityExperience?.validate(match:probe)
                print("P13 probe ability valid")
                try probe.completionSettlement?.validate(match:probe,original:r.gameDate)
                throw error
            }
            let completed=r.payload,fatigue=p.fatigue
            _ = try CareerMatchStore.requestBench(player:p,state:s,record:r,revision:savedRevision,request:second,in:c)
            XCTAssertEqual(r.payload,completed);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertEqual(try r.snapshot().bench!.changes.filter { $0.id == second.id }.count,1)
        }
    }
}

@MainActor extension MatchBenchTests {
    func testStoredCPUReservationCancelPreservesTheFollowingGame() throws {
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        var draft=PlayerDraft();draft.name="예약취소";draft.schoolID="hs-ref-001";draft.role = .pitcher
        let p=try CareerStore.create(draft,schools:SchoolCatalog.load(),in:c)
        let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        let r=try CareerMatchStore.start(player:p,state:s,in:c)
        for _ in 0..<12 {
            let m=try r.snapshot()
            if m.balls != 0 || m.strikes != 0 {break}
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.pitch,pitchCode:"four-seam",in:c)
        }
        let before=try r.snapshot(),fatigue=p.fatigue
        XCTAssertFalse(before.balls == 0 && before.strikes == 0)
        try CareerMatchStore.benchOpportunity(player:p,state:s,record:r,revision:r.revision,reserve:true,in:c)
        XCTAssertTrue(try r.snapshot().bench!.waitRequested)
        try CareerMatchStore.benchOpportunity(player:p,state:s,record:r,revision:r.revision,reserve:false,in:c)
        XCTAssertEqual(try r.snapshot(),before);XCTAssertEqual(p.fatigue,fatigue)
        var expected=before;try expected.advance(.automatic)
        try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
        let completed=try r.snapshot()
        XCTAssertTrue(completed.completed);XCTAssertEqual(completed.random,expected.random)
        XCTAssertEqual(completed.playerRecords,expected.playerRecords);XCTAssertEqual(completed.pitching,expected.pitching)
        XCTAssertEqual(completed.bench,expected.bench);try validate(completed)
    }
}
