import XCTest
import SwiftData
import SwiftUI
@testable import BM

@MainActor final class MatchEligibilityTests: XCTestCase {
    private func setup(in context: ModelContext) throws -> (CareerPlayer, CareerCalendarState, CareerMatchRecord) {
        var draft = PlayerDraft(); draft.name = "자격검증"; draft.schoolID = "hs-ref-001"; draft.role = .batter
        let player = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: context)
        let calendar = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
        try CalendarProgression.rest(player: player, state: calendar, revision: calendar.revision, in: context)
        let row = try CareerMatchStore.start(player: player, state: calendar, in: context)
        return (player, calendar, row)
    }
    private func sample(role: PlayerRole = .batter) -> CareerMatch {
        var match = InplayIntegrationTests().makeMatch(role: role)
        match.eligibility = MatchEligibilityJournal.make(match: match, fixtureID: "integration-205", date: "2026-04-01")
        return match
    }
    func testStartingRosterHasActualIDsRolesAndNoInventedFieldPositionForReserve() throws {
        let match = sample(), ledger = try XCTUnwrap(match.eligibility)
        XCTAssertEqual(ledger.members.count, 22)
        XCTAssertEqual(Set(ledger.members.map(\.id)).count, 22)
        XCTAssertEqual(ledger.members.first { $0.id == match.runnerManagement?.home.id }?.positions, ["PR"])
        let assessment = MatchEligibilityAssessment(match: match, on: "2026-04-01")
        XCTAssertEqual(assessment.home.status, .eligible); XCTAssertEqual(assessment.away.status, .eligible)
        XCTAssertEqual(assessment.home.roles.count, 9)
        try ledger.validate(match: match, fixture: "integration-205", date: "2026-04-01")
        XCTAssertEqual(try JSONDecoder().decode(CareerMatch.self, from: JSONEncoder().encode(match)), match)
    }
    func testRegistrationExitIsDatedAndDoesNotPretendSupplementPoolIsExhausted() throws {
        var match = sample(), ledger = try XCTUnwrap(match.eligibility)
        let own = try XCTUnwrap(match.playerRecords?.careerID.uuidString)
        ledger.observeRegistration(playerID: own, currentTeam: "other-team", on: "2026-04-03")
        ledger.observeRegistration(playerID: own, currentTeam: "other-team", on: "2026-04-04")
        XCTAssertEqual(ledger.changes.count, 1)
        XCTAssertNil(ledger.unavailable(own, on: "2026-04-02"))
        XCTAssertEqual(ledger.unavailable(own, on: "2026-04-03")?.reason, .registrationExit)
        match.eligibility = ledger
        let assessment = MatchEligibilityAssessment(match: match, on: "2026-04-03")
        XCTAssertEqual(assessment.home.status, .unknown)
        XCTAssertEqual(assessment.away.status, .eligible)
        XCTAssertTrue(assessment.home.roles.contains { !$0.available && $0.reason.contains("보충") })
        XCTAssertNotEqual(assessment.check.outcome, .exhausted)
    }
    func testActualRunnerAndPitcherExitsAreRecordedOnceAndIncomingPlayerRemainsEligible() throws {
        let integration = InplayIntegrationTests()
        var match = try integration.seventhInning(role: .batter, initial: sample())
        // 기존 인플레이와 같은 실제 볼넷 입력을 거쳐 코치 교체까지 진행한다.
        match.balls = 3; match.strikes = 0; match.random = 2
        match.settle()
        var ledger = try XCTUnwrap(match.eligibility)
        ledger.observe(match, on: "2026-04-01")
        let once = ledger
        ledger.observe(match, on: "2026-04-02")
        XCTAssertEqual(ledger, once)
        XCTAssertFalse(ledger.changes.isEmpty)
        XCTAssertTrue(ledger.changes.contains { $0.reason == .runnerExit })
        XCTAssertTrue(ledger.changes.contains { $0.reason == .pitcherExit })
        for change in ledger.changes { XCTAssertNotNil(ledger.unavailable(change.playerID, on: "2026-04-02")) }
        if let replacement = match.runnerManagement?.changes.first?.replacement {
            XCTAssertNil(ledger.unavailable(replacement, on: "2026-04-02"))
        }
        match.eligibility = ledger
        try ledger.validate(match: match, fixture: "integration-205", date: "2026-04-01")
        XCTAssertEqual(MatchEligibilityAssessment(match: match, on: "2026-04-02").check.outcome, .eligible)
    }
    func testEligibilityObservationDoesNotChangeRNGOutcomeGrowthOrWorkload() throws {
        for role in PlayerRole.allCases {
            for seed in 1...5 {
                var tracked = sample(role: role); tracked.random = UInt64(seed)
                var old = tracked; old.eligibility = nil
                try tracked.advance(.automatic); try old.advance(.automatic)
                XCTAssertEqual(tracked.random, old.random); XCTAssertEqual(tracked.fatigueCost, old.fatigueCost)
                let recorded = try XCTUnwrap(tracked.eligibility)
                try recorded.validate(match: tracked, fixture: "integration-205", date: "2026-04-01")
                tracked.eligibility = nil
                XCTAssertEqual(tracked, old)
            }
        }
    }
    func testRealRecheckAndAllocationFailureAreAtomicAndRepeatedCheckDoesNotWriteAgain() throws {
        enum Failure: Error { case save }
        let container = try CareerStore.makeContainer(inMemory: true), context = container.mainContext
        let (p,s,r) = try setup(in: context)
        try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:context)
        let payload=r.payload,revision=r.revision,calendarRevision=s.revision,fatigue=p.fatigue
        XCTAssertThrowsError(try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,
            in:context,save:{_ in throw Failure.save}))
        XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,revision);XCTAssertEqual(s.revision,calendarRevision)
        let result = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:context)
        XCTAssertEqual(result.check.outcome,.eligible)
        XCTAssertEqual(try r.snapshot().continuation?.resumeDate,"2026-04-02")
        let saved=r.payload,rr=r.revision,cr=s.revision
        _ = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:context)
        XCTAssertEqual(r.payload,saved);XCTAssertEqual(r.revision,rr);XCTAssertEqual(s.revision,cr);XCTAssertEqual(p.fatigue,fatigue)
    }
    func testResumeDayUsesFreshActualCheckAndDoesNotPitchOrChargeOnResume() throws {
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        let (p,s,r)=try setup(in:c)
        try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
        _ = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:c)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c))
        _ = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:c)
        let before=try r.snapshot(),fatigue=p.fatigue
        try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c)
        XCTAssertEqual(try r.snapshot().line,before.line);XCTAssertEqual(try r.snapshot().random,before.random)
        XCTAssertEqual(p.fatigue,fatigue)
    }
    func testLegacyNilLedgerRemainsUnknownAndIsNotRetrofitted() throws {
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        let (p,s,r)=try setup(in:c)
        var old=try r.snapshot();old.eligibility=nil;r.payload=try JSONEncoder().encode(old);try c.save()
        try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
        let result=try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:c)
        XCTAssertEqual(result.check.outcome,.unknown);XCTAssertNil(try r.snapshot().eligibility)
        XCTAssertNil(try r.snapshot().continuation?.resumeDate)
    }
    func testDiskReopenKeepsBaselineAndReservationAndReadDoesNotSave() throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:directory)}
        let url=directory.appendingPathComponent("eligibility.store")
        let saved:Data=try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let (p,s,r)=try setup(in:c)
            try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
            _ = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:c)
            return r.payload
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first)
            XCTAssertEqual(r.payload,saved)
            XCTAssertEqual(try r.snapshot().eligibility?.members.count,30)
            XCTAssertEqual(try r.snapshot().continuation?.resumeDate,"2026-04-02")
            _ = MatchEligibilityAssessment(match:try r.snapshot(),on:"2026-04-01")
            XCTAssertFalse(c.hasChanges)
        }
    }
    func testNativeRosterSheetAtSmallAndLargeTypePreservesPayloadOnOpen() throws {
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        let (p,s,r)=try setup(in:c)
        try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
        let payload=r.payload,revision=r.revision
        for width in [320.0,390.0] {
            for size in [DynamicTypeSize.large,.accessibility3] {
                let view=MatchResumeRosterSheet(player:p,calendar:s,record:r,schools:SchoolCatalog.bundled)
                    .modelContext(c).environment(\.dynamicTypeSize,size).frame(width:width,height:844)
                let scene=try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap {$0 as? UIWindowScene}.first)
                let previous=scene.windows.first {$0.isKeyWindow},window=UIWindow(windowScene:scene)
                window.frame=CGRect(x:0,y:0,width:width,height:844);window.rootViewController=UIHostingController(rootView:view)
                window.makeKeyAndVisible();defer {window.isHidden=true;previous?.makeKey()}
                window.rootViewController?.view.layoutIfNeeded();RunLoop.main.run(until:Date().addingTimeInterval(0.2))
                var drawn=false
                let image=UIGraphicsImageRenderer(bounds:window.bounds).image {_ in drawn=window.drawHierarchy(in:window.bounds,afterScreenUpdates:true)}
                XCTAssertTrue(drawn)
                let attachment=XCTAttachment(image:image);attachment.name="재개 명단 \(Int(width)) \(size)";attachment.lifetime = .keepAlways;add(attachment)
                XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,revision)
            }
        }
    }
}

@MainActor extension MatchEligibilityTests {
    func testHistoricalAssessmentDoesNotUseLaterConfirmedSubstitutions() throws {
        let integration = InplayIntegrationTests()
        var match = try integration.seventhInning(role:.batter,initial:sample())
        match.balls=3;match.strikes=0;match.random=2;match.settle()
        var ledger=try XCTUnwrap(match.eligibility)
        ledger.observe(match,on:"2026-04-03");match.eligibility=ledger
        let change=try XCTUnwrap(match.runnerManagement?.changes.first)
        let old=MatchEligibilityAssessment(match:match,on:"2026-04-02")
        let current=MatchEligibilityAssessment(match:match,on:"2026-04-03")
        XCTAssertEqual(old.home.roles.first {$0.position == change.position}?.playerID,change.original)
        XCTAssertEqual(current.home.roles.first {$0.position == change.position}?.playerID,change.replacement)
        XCTAssertEqual(old.away.roles.first {$0.position == "P"}?.playerID,match.playerRecords?.away.pitching.first?.id)
        XCTAssertEqual(current.away.roles.first {$0.position == "P"}?.playerID,match.playerRecords?.away.pitching.last?.id)
    }
    func testResumeBoardEntryKeepsNativeBoardHeight() throws {
        let match=sample()
        for width in [320.0,390.0] {
            func height(open:(() -> Void)?) -> CGFloat {
                let board=MatchBroadcastBoard(match:match,homeName:"서울북악고",awayName:"한강청운고",date:"2026-04-01",
                    pulse:nil,pulseAt:.distantPast,onResumeRoster:open).environment(\.dynamicTypeSize,.large)
                let host=UIHostingController(rootView:board)
                return host.sizeThatFits(in:CGSize(width:width,height:2000)).height
            }
            XCTAssertEqual(height(open:nil),height(open:{}),accuracy:0.5)
        }
    }
}


@MainActor extension MatchEligibilityTests {
    private func resumeSample() throws -> CareerMatch {
        var m=MatchBenchTests().fresh();m.settle()
        InplayIntegrationTests().plate("볼넷",in:&m)
        let records=try XCTUnwrap(m.playerRecords)
        m.eligibility=MatchEligibilityJournal.make(match:m,fixtureID:"integration-205",date:"2026-04-01")
        m.eligibility?.observeRegistration(playerID:records.careerID.uuidString,currentTeam:"confirmed-other-team",on:"2026-04-02")
        var continuation=MatchContinuation(originalDate:"2026-04-01",fixtureNumber:1,homeID:records.home.teamID,awayID:records.away.teamID,
            activeDate:"2026-04-01",sessionRawCost:m.fatigueCost,sessionFatigue:0)
        _ = try continuation.post(total:m.appliedFatigueCost,on:"2026-04-01")
        continuation.rosterCheck=MatchEligibilityAssessment(match:m,on:"2026-04-02").check
        m.continuation=continuation
        return m
    }
    func testV270RegistrationDoesNotPlayAndCoachPreservesRunnerTokenResponsibilityAndCount() throws {
        var m=try resumeSample(),before=m
        let candidate=try XCTUnwrap(m.resumeCandidates(home:true,position:"SS",on:"2026-04-02").first)
        let runner=try XCTUnwrap(m.playerRecords!.runners.firstIndex(of:m.playerRecords!.careerID.uuidString))
        let token=m.playerRecords!.earned!.runners[runner]!.token,responsible=m.runnerProfiles![runner]!.responsiblePitcher
        let registered=try m.registerResumeCandidate(home:true,position:"SS",incoming:candidate,on:"2026-04-02")
        XCTAssertEqual(m.playerRecords,before.playerRecords);XCTAssertEqual(m.random,before.random);XCTAssertEqual(m.line,before.line)
        XCTAssertEqual(m.bench,before.bench)
        let once=m;XCTAssertEqual(try m.registerResumeCandidate(home:true,position:"SS",incoming:candidate,on:"2026-04-02"),registered);XCTAssertEqual(m,once)
        try m.confirmResumeCandidate(registered.id,on:"2026-04-02")
        XCTAssertEqual(m.playerRecords!.runners[runner],candidate);XCTAssertEqual(m.playerRecords!.earned!.runners[runner]!.token,token)
        XCTAssertEqual(m.runnerProfiles![runner]!.responsiblePitcher,responsible)
        XCTAssertEqual(m.random,before.random);XCTAssertEqual(m.line,before.line);XCTAssertEqual(m.balls,before.balls);XCTAssertEqual(m.strikes,before.strikes)
        XCTAssertEqual(m.bench!.responses.count,0);XCTAssertEqual(m.bench!.changes.count,before.bench!.changes.count+1)
        XCTAssertEqual(MatchEligibilityAssessment(match:m,on:"2026-04-02").home.status,.eligible)
        XCTAssertEqual(MatchEligibilityAssessment(match:m,on:"2026-04-01").home.roles.first {$0.position == "SS"}?.playerID,before.playerRecords!.careerID.uuidString)
        XCTAssertEqual(m.eligibility!.changes.first {$0.reason == .runnerExit}?.date,"2026-04-02")
        let finalCheck=MatchEligibilityAssessment(match:m,on:"2026-04-02").check
        m.continuation?.rosterCheck=finalCheck
        try m.continuation!.validate(match:m,original:"2026-04-01");try MatchBenchTests().validate(m)
        before=m;XCTAssertThrowsError(try m.confirmResumeCandidate(registered.id,on:"2026-04-02"));XCTAssertEqual(m,before)
    }
    func testV270UnknownExternalAndInvalidOrUsedCandidateDoNotBecomeExhausted() throws {
        var m=try resumeSample(),before=m
        XCTAssertThrowsError(try m.registerResumeCandidate(home:true,position:"SS",incoming:"unverified-external",on:"2026-04-02"));XCTAssertEqual(m,before)
        XCTAssertThrowsError(try m.registerResumeCandidate(home:true,position:"SS",incoming:m.bench!.home.fielders[0].id,on:"2026-04-02"));XCTAssertEqual(m,before)
        XCTAssertEqual(MatchEligibilityAssessment(match:m,on:"2026-04-02").check.outcome,.unknown)
        XCTAssertNil(m.continuation!.resumeDate)
        m.bench=nil;before=m
        XCTAssertTrue(m.resumeCandidates(home:true,position:"SS",on:"2026-04-02").isEmpty);XCTAssertEqual(m,before)
    }
    func testV270CandidateRegistrationAndCoachSaveRollbackDiskReopenAndFirstFreeDate() throws {
        enum Failure:Error {case save}
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("v270-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store")
        var candidateID="",saved=Data()
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let (p,s,r)=try setup(in:c)
            try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            var m=try r.snapshot()
            // 날짜가 확인된 이적 근거만 주입하는 격리 QA 사례다. 무작위 부상·선수 생성은 하지 않는다.
            m.eligibility?.observeRegistration(playerID:p.id.uuidString,currentTeam:"verified-qa-departure",on:p.gameDate)
            r.payload=try JSONEncoder().encode(m);try c.save()
            _ = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:c)
            m=try r.snapshot()
            let incoming=try XCTUnwrap(m.resumeCandidates(home:m.isHome,position:p.positionRaw,on:p.gameDate).first)
            let payload=r.payload,revision=r.revision,calendar=s.revision
            XCTAssertThrowsError(try CareerMatchStore.registerResumeCandidate(player:p,state:s,record:r,revision:revision,home:m.isHome,position:p.positionRaw,incoming:incoming,in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,revision);XCTAssertEqual(s.revision,calendar)
            let candidate=try CareerMatchStore.registerResumeCandidate(player:p,state:s,record:r,revision:revision,home:m.isHome,position:p.positionRaw,incoming:incoming,in:c)
            candidateID=candidate.id;saved=r.payload
            XCTAssertEqual(try r.snapshot().playerRecords,m.playerRecords)
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first)
            XCTAssertEqual(r.payload,saved);let revision=r.revision,calendar=s.revision,fatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.confirmResumeCandidate(player:p,state:s,record:r,revision:revision,candidateID:candidateID,in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(r.payload,saved);XCTAssertEqual(r.revision,revision);XCTAssertEqual(s.revision,calendar);XCTAssertEqual(p.fatigue,fatigue)
            try CareerMatchStore.confirmResumeCandidate(player:p,state:s,record:r,revision:revision,candidateID:candidateID,in:c)
            let after=try r.snapshot(),payload=r.payload,rev=r.revision
            XCTAssertEqual(after.continuation!.resumeDate,p.gameDate);XCTAssertEqual(after.continuation!.rosterCheck!.outcome,.eligible)
            XCTAssertEqual(after.bench!.changes.filter {$0.id == "resume/"+candidateID}.count,1)
            try CareerMatchStore.confirmResumeCandidate(player:p,state:s,record:r,revision:revision,candidateID:candidateID,in:c)
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,rev)
            try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            XCTAssertTrue(r.completed);let complete=r.payload,finalFatigue=p.fatigue
            try CareerMatchStore.confirmResumeCandidate(player:p,state:s,record:r,revision:rev,candidateID:candidateID,in:c)
            XCTAssertEqual(r.payload,complete);XCTAssertEqual(p.fatigue,finalFatigue)
        }
    }
}


@MainActor extension MatchEligibilityTests {
    func testV270ActualTeamDepartureRequiresConfirmedReplacementThenExplicitFinishWithoutActionCost() throws {
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        let (p,s,r)=try setup(in:c)
        try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        p.schoolID=try XCTUnwrap(s.schoolIDs.first {$0 != p.schoolID});try c.save()
        XCTAssertFalse(s.hasAction(on:p.gameDate))
        _ = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:c)
        var m=try r.snapshot()
        XCTAssertEqual(m.eligibility?.unavailable(p.id.uuidString,on:p.gameDate)?.reason,.registrationExit)
        let incoming=try XCTUnwrap(m.resumeCandidates(home:m.isHome,position:p.positionRaw,on:p.gameDate).first)
        let candidate=try CareerMatchStore.registerResumeCandidate(player:p,state:s,record:r,revision:r.revision,
            home:m.isHome,position:p.positionRaw,incoming:incoming,in:c)
        XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c))
        try CareerMatchStore.confirmResumeCandidate(player:p,state:s,record:r,revision:r.revision,candidateID:candidate.id,in:c)
        m=try r.snapshot();XCTAssertNotNil(m.ownBenchExit);XCTAssertFalse(m.requiresResumePreparation)
        let line=m.line,fatigue=p.fatigue,random=m.random
        try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c)
        XCTAssertFalse(r.completed);XCTAssertEqual(try r.snapshot().random,random)
        try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
        XCTAssertTrue(r.completed);XCTAssertEqual(try r.snapshot().line,line)
        XCTAssertEqual(p.fatigue,fatigue);XCTAssertFalse(s.hasAction(on:p.gameDate))
        let payload=r.payload
        XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
        XCTAssertEqual(r.payload,payload)
    }
    func testPrepareV270AndMusicNormalEntryFixtures() throws {
        for index in 1...2 {
            let session=String(format:"B270B270-2026-4130-8000-%012d",index)
            let url=FileManager.default.temporaryDirectory.appendingPathComponent("live-career-"+session+".store")
            for suffix in ["","-wal","-shm"] {try? FileManager.default.removeItem(atPath:url.path+suffix)}
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let (p,s,r)=try setup(in:c)
            if index == 1 {
                try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
                try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
                // 원장의 가짜 이탈 대신 현재 소속 조회가 실제로 달라진 격리 QA 사례다.
                p.schoolID=try XCTUnwrap(s.schoolIDs.first {$0 != p.schoolID});try c.save()
                _ = try CareerMatchStore.recheckResumeEligibility(player:p,state:s,record:r,revision:r.revision,in:c)
                XCTAssertEqual(try r.snapshot().continuation?.rosterCheck?.outcome,.unknown)
            }
            try c.save()
        }
    }
}


@MainActor extension MatchEligibilityTests {
    func testV270MandatoryReliefPreservesMidCountPitchesAndOriginalResponsibleRunner() throws {
        var m=MatchBenchTests().fresh(.pitcher,home:true)
        InplayIntegrationTests().plate("볼넷",in:&m)
        m.balls=1;m.strikes=2
        let records=try XCTUnwrap(m.playerRecords),runner=try XCTUnwrap(records.runners[0])
        m.eligibility=MatchEligibilityJournal.make(match:m,fixtureID:"integration-205",date:"2026-04-01")
        m.eligibility?.observeRegistration(playerID:records.careerID.uuidString,currentTeam:"verified-other",on:"2026-04-02")
        var continuation=MatchContinuation(originalDate:"2026-04-01",fixtureNumber:1,homeID:records.home.teamID,awayID:records.away.teamID,
            activeDate:"2026-04-01",sessionRawCost:m.fatigueCost,sessionFatigue:0)
        _ = try continuation.post(total:m.appliedFatigueCost,on:"2026-04-01")
        continuation.rosterCheck=MatchEligibilityAssessment(match:m,on:"2026-04-02").check;m.continuation=continuation
        let pitches=m.line.pitches,random=m.random
        let incoming=m.bench!.home.pitchers[1].id
        let candidate=try m.registerResumeCandidate(home:true,position:"P",incoming:incoming,on:"2026-04-02")
        try m.confirmResumeCandidate(candidate.id,on:"2026-04-02")
        XCTAssertEqual(m.balls,1);XCTAssertEqual(m.strikes,2);XCTAssertEqual(m.line.pitches,pitches);XCTAssertEqual(m.random,random)
        XCTAssertEqual(m.currentPitcherIndex(home:true),2);XCTAssertEqual(m.playerRecords!.runners[0],runner)
        XCTAssertEqual(m.runnerProfiles![0]!.responsiblePitcher,"home-starter")
        let check=MatchEligibilityAssessment(match:m,on:"2026-04-02").check;m.continuation?.rosterCheck=check
        InplayIntegrationTests().plate("홈런",in:&m)
        XCTAssertEqual(m.playerRecords!.home.pitching[0].counts.runsAllowed,1)
        XCTAssertEqual(m.playerRecords!.home.pitching[2].counts.runsAllowed,1)
        XCTAssertEqual(m.line.pitches,pitches);XCTAssertEqual(m.line.runsAllowed,1)
        try MatchBenchTests().validate(m);try m.continuation!.validate(match:m,original:"2026-04-01")
    }
    func testV270RegisteredCandidateUsedElsewhereIsNotReplacedOrDeclaredExhausted() throws {
        var m=try resumeSample()
        let incoming=try XCTUnwrap(m.resumeCandidates(home:true,position:"SS",on:"2026-04-02").first)
        let registered=try m.registerResumeCandidate(home:true,position:"SS",incoming:incoming,on:"2026-04-02")
        let team=m.playerRecords!.home,row=try XCTUnwrap(team.batting.first {$0.position == "1B"})
        try m.replaceBenchFielder(home:true,role:.defense,outgoing:row.id,incoming:incoming,slot:row.order,position:"1B",reason:"교체 요청",eventID:"other-confirmed-change")
        let before=m
        XCTAssertThrowsError(try m.confirmResumeCandidate(registered.id,on:"2026-04-02"));XCTAssertEqual(m,before)
        XCTAssertEqual(MatchEligibilityAssessment(match:m,on:"2026-04-02").check.outcome,.unknown)
        XCTAssertNil(m.continuation?.resumeDate)
    }
}
