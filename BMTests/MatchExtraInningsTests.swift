import XCTest
import SwiftData
import SwiftUI
import SpriteKit
@testable import BM

@MainActor final class MatchExtraInningsTests: XCTestCase {
    func fresh(_ competition: String = "domestic-first-team", role: PlayerRole = .batter, home: Bool = false) -> CareerMatch {
        var m = CareerMatch(random: 91, isHome: home, role: role.rawValue, appearance: true,
            contact: 70, power: 60, discipline: 60, mastery: ["four-seam": 70])
        m.competition = competition; m.fieldStats = MatchFieldStats(speed: 60, defense: 60, arm: 60, position: role == .batter ? "SS" : "P")
        m.controlVersion = 2; m.battedBallVersion = 1; m.detailedFieldVersion = 5
        m.fieldPlays = []; m.runnerProfiles = [nil,nil,nil]; m.pitching = MatchPitching(); m.inningScores = MatchInningScores()
        m.npcFielders = MatchNPCFielders.make(year: 2026, competition: competition, homeID: "kbo-1", awayID: "kbo-2")
        m.npcAttack = MatchNPCAttack.makeComplete(roster: m.npcFielders!)
        m.prepareRunnerManagement(); m.enableBench()
        m.playerRecords = MatchPlayerRecords.make(match: m, careerID: UUID(uuidString: "00000000-0000-0000-0000-000000000276")!,
            fixtureID: "extra-276", trackEarnedRuns: true, trackDecisions: true, trackFielding: true, trackPlateTrace: true)
        m.pitchLog = MatchPitchLog(); m.enablePitchEvents(); m.enableRunning(); m.enableFieldReview()
        m.enableSpecialPlays(); m.enableAppeals(); m.enableOfficialReviews(); m.enableExtraInnings()
        return m
    }
    func plate(_ result: String = "삼진", in m: inout CareerMatch) {
        // 고정 타석 검증 입력의 투구 관측·조작 사용량도 실제 원장과 같은 수로 남긴다.
        let count = result == "볼넷" ? 4 : result == "삼진" ? 3 : 1
        let home = m.half.isMultiple(of:2), team = home ? m.playerRecords!.home : m.playerRecords!.away
        let id = team.pitching[m.currentPitcherIndex(home:home)].id
        let code = m.deliveryPitchCode(requested:nil), speed = m.delivery(pitchCode:code).speed
        let personal = m.appearance && (m.role == "pitcher" ? m.ownPitcherActive && !m.offense:m.ownAtBat)
        for i in 0..<count {
            let pitch = ObservedPitch(sequence:(m.pitchLog?.pitches.count ?? 0)+1,pitcherID:id,home:home,code:code,
                speed:Double(speed),balls:result == "볼넷" ? min(3,i):0,strikes:result == "삼진" ? min(2,i):0,
                x:nil,y:nil,inZone:result != "볼넷",source:"automatic-zone",outcome:result)
            m.pitchLog?.pitches.append(pitch)
            if personal {m.scoutingPerformance?.inputs?.record(direct:false)}
        }
        InplayIntegrationTests().plate(result, in: &m)
        m.prepareAutomaticRunner()
    }
    func reach(_ half: Int, in m: inout CareerMatch) {
        for _ in 0..<100 where m.half < half && !m.completed { plate(in: &m) }
        XCTAssertEqual(m.half, half)
    }
    func validate(_ m: CareerMatch) throws {
        try m.inningScores?.validate(match: m); try MatchBenchTests().validate(m)
    }
    func testOnlyNewFirstTeamRulesContinueNineAndAwayLeadStillGetsHomeAttack() throws {
        for level in MatchExtraInnings.competitions {
            var m = fresh(level); reach(18, in: &m)
            XCTAssertFalse(m.completed); XCTAssertEqual(m.displayedInnings,10); XCTAssertEqual(m.bases,[false,false,false])
            plate("홈런", in: &m); XCTAssertFalse(m.completed); XCTAssertEqual(m.half,18)
            reach(20, in: &m); XCTAssertTrue(m.completed); XCTAssertGreaterThan(m.awayScore,m.homeScore)
            XCTAssertEqual(m.extraInnings?.placements.count,0); try validate(m)
        }
        var old = fresh(); old.extraInnings = nil; old.inningScores = MatchInningScores()
        reach(18, in: &old); XCTAssertTrue(old.completed); try validate(old)
        for level in ["college","domestic-development","mlb-development"] {
            var m = fresh(level); XCTAssertNil(m.extraInnings); reach(18,in:&m); XCTAssertTrue(m.completed);try validate(m)
        }
    }
    func testTwelveBothHalvesPlaceOnceWithoutPAOrPitchAndCapTie() throws {
        var m = fresh(); reach(22,in:&m)
        XCTAssertFalse(m.completed); XCTAssertEqual(m.bases,[false,true,false]); XCTAssertEqual(m.extraInnings?.placements.count,1)
        let p = try XCTUnwrap(m.extraInnings?.placements.first)
        XCTAssertEqual(p.slot,(m.awayOrder+8)%9+1); XCTAssertEqual(m.playerRecords?.runners[1],p.runner.id)
        XCTAssertEqual(m.playerRecords?.earned?.runners[1]?.unearned,true)
        let saved = try JSONEncoder().encode(m), line=m.line, random=m.random
        m = try JSONDecoder().decode(CareerMatch.self,from:saved)
        m.prepareAutomaticRunner(); m.prepareAutomaticRunner()
        XCTAssertEqual(try JSONEncoder().encode(m).count,saved.count);XCTAssertEqual(m.line,line);XCTAssertEqual(m.random,random)
        try validate(m);reach(23,in:&m);XCTAssertFalse(m.completed);XCTAssertEqual(m.extraInnings?.placements.count,2)
        try validate(m);reach(24,in:&m);XCTAssertTrue(m.completed);XCTAssertEqual(m.homeScore,m.awayScore)
        XCTAssertEqual(m.displayedInnings,12);try validate(m)
    }
    func testAutomaticRunnerResponsibilitySurvivesReliefAndEarnedRunStaysZero() throws {
        var m=fresh();reach(22,in:&m)
        let p=try XCTUnwrap(m.extraInnings?.placements.first), original=try XCTUnwrap(p.runner.responsiblePitcher)
        m.replaceBenchPitcher(home:true,incoming:1,reason:"교체 요청")
        XCTAssertEqual(m.runnerProfiles?[1]?.responsiblePitcher,original)
        plate("홈런",in:&m)
        XCTAssertEqual(m.awayScore,2);XCTAssertFalse(m.completed)
        let records=try XCTUnwrap(m.playerRecords)
        XCTAssertEqual(records.home.pitching[0].counts.runsAllowed,1)
        XCTAssertEqual(records.home.pitching[0].counts.earnedRuns,0)
        XCTAssertEqual(records.home.pitching[1].counts.runsAllowed,1)
        XCTAssertEqual(records.home.pitching[1].counts.earnedRuns,1)
        XCTAssertEqual(records.away.batting.first {$0.id == p.runner.id}?.counts.runs,1)
        XCTAssertEqual(records.away.battingTotal.rbi,2);try validate(m)
    }
    func testAutomaticFirstTeamGamesUseSameRulesAndLegacyDecodeKeepsNil() throws {
        for level in MatchExtraInnings.competitions {
            let fixture=SeasonFixture(number:1,date:try GameDate("2026-04-01"),homeID:"kbo-1",awayID:"kbo-2")
            let m=try AutomaticLeagueStore.simulate(playerID:UUID(),fixture:fixture,competition:level)
            XCTAssertNotNil(m.extraInnings);XCTAssertTrue(m.completed);XCTAssertLessThanOrEqual(m.half,24)
            try m.validateExtraInnings();try m.inningScores?.validate(match:m)
        }
        var m=fresh();m.extraInnings=nil;m.inningScores=MatchInningScores()
        let old=try JSONEncoder().encode(m), restored=try JSONDecoder().decode(CareerMatch.self,from:old)
        XCTAssertNil(restored.extraInnings);XCTAssertEqual(m,restored)
    }
}

@MainActor extension MatchExtraInningsTests {
    func testAutomaticRunnerPinchRunnerKeepsTokenAndOriginalResponsibility() throws {
        var m=fresh();reach(22,in:&m)
        let p=try XCTUnwrap(m.extraInnings?.placements.first),id=try XCTUnwrap(p.runner.id)
        let row=try XCTUnwrap(m.playerRecords?.away.batting.first {$0.id == id})
        let incoming=try XCTUnwrap(m.bench?.away.fielders.first {$0.positions.contains(row.position)})
        let token=m.playerRecords?.earned?.runners[1]?.token
        try m.replaceBenchFielder(home:false,role:.pinchRun,outgoing:id,incoming:incoming.id,slot:row.order,
            position:row.position,reason:"교체 요청",eventID:"extra-pinch-runner")
        XCTAssertEqual(m.playerRecords?.earned?.runners[1]?.token,token)
        XCTAssertEqual(m.playerRecords?.earned?.runners[1]?.unearned,true)
        XCTAssertEqual(m.runnerProfiles?[1]?.responsiblePitcher,p.runner.responsiblePitcher)
        plate("홈런",in:&m)
        XCTAssertEqual(m.playerRecords?.away.batting.first {$0.id == incoming.id}?.counts.runs,1)
        XCTAssertEqual(m.playerRecords?.away.batting.first {$0.id == id}?.counts.runs,0)
        XCTAssertEqual(m.playerRecords?.home.pitching[0].counts.earnedRuns,1);try validate(m)
    }
    func testEveryExtraBottomWalkOffAndPitchStateRemainValid() throws {
        for half in [19,21,23] {
            var m=fresh();reach(half,in:&m);plate("홈런",in:&m)
            XCTAssertTrue(m.completed);XCTAssertEqual(m.half,half);XCTAssertGreaterThan(m.homeScore,m.awayScore)
            XCTAssertTrue(MatchPitchState(m).expectedCompletion());try validate(m)
        }
    }
    func testNewRuleCorruptionAndNineRuleCannotAcceptExtraHalf() throws {
        var m=fresh();reach(22,in:&m);m.extraInnings?.placements=[]
        XCTAssertThrowsError(try m.validateExtraInnings())
        m.extraInnings=nil;XCTAssertThrowsError(try m.validateExtraInnings())
        var unknown=fresh();unknown.extraInnings?.version=2;XCTAssertThrowsError(try unknown.validateExtraInnings())
    }
    func testProductionStartDiskReopenFailedCompletionAndRewardOnce() throws {
        enum Failure:Error {case save}
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("extra-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("career.store")
        var saved=Data(),owner=UUID()
        try autoreleasepool {
            let (store,p,s)=try CareerCalendarTests().p14FirstTeamFixture(.batter,url:url),c=store.mainContext
            owner=p.id
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let r=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertEqual(try r.snapshot().extraInnings?.version,1)
            XCTAssertTrue(try r.snapshot().scoutingEnvironment?.contains("-extra1-") == true)
            var m=try r.snapshot();prepareTwelve(&m)
            r.payload=try JSONEncoder().encode(m);r.revision += 1;try c.save();_ = try r.snapshot();saved=r.payload
        }
        try autoreleasepool {
            let store=try CareerStore.makeContainer(url:url),c=store.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == owner})
            let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == owner})
            let r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first {$0.playerID == owner && !$0.completed})
            XCTAssertEqual(r.payload,saved)
            let revision=r.revision,fatigue=p.fatigue,contact=p.contact
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:revision,input:.automatic,in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(r.payload,saved);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(p.contact,contact)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:revision,input:.automatic,in:c)
            XCTAssertTrue(r.completed);XCTAssertEqual(try r.snapshot().extraInnings?.placements.filter {$0.half == 22}.count,1)
            let payload=r.payload,growth=p.contact
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(p.contact,growth)
        }
    }
    func prepareTwelve(_ m: inout CareerMatch) {
        for _ in 0..<160 where m.half < 22 && !m.completed {
            plate(!m.half.isMultiple(of:2) && m.homeScore < m.awayScore ? "홈런":"삼진",in:&m)
        }
        XCTAssertEqual(m.half,22);XCTAssertFalse(m.completed);m.finalizeAbilityExperience()
        m.observeNPCWorkloadAtActiveDate()

    }
    func testPrepareP14OrdinaryRoleEntryFixtures() throws {
        for (index,role) in PlayerRole.allCases.enumerated() {
            let session=String(format:"B276B276-2026-4130-8000-%012d",index+1)
            let url=FileManager.default.temporaryDirectory.appendingPathComponent("live-career-"+session+".store")
            for suffix in ["","-wal","-shm"] {try? FileManager.default.removeItem(atPath:url.path+suffix)}
            let (store,p,s)=try CareerCalendarTests().p14FirstTeamFixture(role,url:url),c=store.mainContext
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            let r=try CareerMatchStore.start(player:p,state:s,in:c)
            var m=try r.snapshot();prepareTwelve(&m)
            // 투수 일반 진입도 내 수비 반이닝에서 검증한다.
            if role == .pitcher && m.offense || role == .batter && !m.offense {reach(23,in:&m)}
            m.observeNPCWorkloadAtActiveDate()
            r.payload=try JSONEncoder().encode(m);r.revision += 1;try c.save();_ = try r.snapshot()
        }
    }
}

@MainActor extension MatchExtraInningsTests {
    func testAutomaticRunnerChoiceCarriesUnearnedButIndependentBatterDoesNot() throws {
        var m=fresh();reach(22,in:&m)
        let initial=try XCTUnwrap(m.playerRecords?.earned),auto=try XCTUnwrap(initial.runners[1])
        let next=m.playerRecords!.away.batterID(order:m.awayOrder,relief:false)
        let batter=FieldRunnerProfile(speed:60,responsiblePitcher:"home-starter",id:next)
        let source=InplayIntegrationTests().fieldPlay(m,distance:30,flight:0.3,direction:-10)
        // 자책 재구성에 전달되는 확정 야수선택 입력: 기존 2루 주자 태그 아웃, 타자 1루 생존.
        let incoming=DetailedRunner(from:0,destination:1,profile:batter,nodes:[.init(at:0,point:DetailedFieldRules.bases[0]),.init(at:3,point:DetailedFieldRules.bases[1])],out:false)
        let retired=DetailedRunner(from:2,destination:3,profile:auto.profile,nodes:[.init(at:0,point:DetailedFieldRules.bases[2]),.init(at:4,point:DetailedFieldRules.bases[3])],out:true)
        let choice=MatchDetailedPlay(version:source.version,half:22,order:m.awayOrder,landing:source.landing,flight:source.flight,
            fielder:source.fielder,receiver:4,ownDefense:false,ownBatter:false,appliedTraits:[],positionDelay:0,
            pickupAt:source.pickupAt,releaseAt:source.releaseAt,ballAt:3.5,controlAt:3.6,targetBase:3,targetRunner:2,
            force:false,out:true,runnerAt:4,runners:[incoming,retired],ball:source.ball,fielders:source.fielders,
            afterRunners:[batter,nil,nil],runs:0,outsAdded:1,hitBases:0)
        let context=MatchEarnedPlay(half:22,order:m.awayOrder,initial:"범타",outs:0,batter:batter,clean:choice,stats:m.fieldStats,defending:!m.offense,npc:m.npcDefenders)
        var inherited=initial
        _ = inherited.observe(context,actual:choice,result:"범타",runs:0,relief:false)
        XCTAssertEqual(inherited.runners[0]?.unearned,true)
        var independent=initial
        let walk=MatchEarnedPlay(half:22,order:m.awayOrder,initial:"볼넷",outs:0,batter:batter,clean:nil,stats:m.fieldStats,defending:!m.offense,npc:m.npcDefenders)
        _ = independent.observe(walk,actual:nil,result:"볼넷",runs:0,relief:false)
        XCTAssertEqual(independent.runners[0]?.unearned,false);XCTAssertEqual(independent.runners[1]?.token,auto.token)
    }
    func testExtraBoardAndRunnerDetailUseOnlyDisplayedSnapshot() throws {
        var m=fresh();reach(18,in:&m)
        let nine=try XCTUnwrap(m.playerRecords?.plateTrace?.last)
        XCTAssertEqual(m.displayedInnings,10);XCTAssertNotNil(MatchBroadcastData.extraNotice(m))
        reach(22,in:&m)
        XCTAssertEqual(MatchBroadcastData.inningMark(m,home:false,inning:12),"0")
        XCTAssertEqual(MatchBroadcastData.inningMark(m,home:true,inning:12),"–")
        let detail=try XCTUnwrap(MatchRunnerDetails.current(m,careerName:"내 선수",homeName:"홈 구단",awayName:"원정 구단"))
        XCTAssertNotNil(detail.runners.first?.automatic);XCTAssertEqual(detail.runners.first?.base,2)
        let state=MatchPitchState(m)
        reach(24,in:&m)
        let past=state.displayMatch(m)
        XCTAssertFalse(past.completed);XCTAssertEqual(MatchBroadcastData.inningMark(past,home:true,inning:12),"–")
        XCTAssertFalse(MatchBroadcastData.extraNotice(past)?.contains("종료") == true)
        XCTAssertEqual(nine.afterHalf,18)
    }
}

@MainActor extension MatchExtraInningsTests {
    func testExtendedBoardKeepsDefaultHeightAndLargeTextFits() throws {
        var m=fresh();reach(22,in:&m)
        var old=fresh();old.extraInnings=nil;old.inningScores=MatchInningScores()
        for width in [320.0,390.0,430.0] {
            func height(_ match:CareerMatch,_ size:DynamicTypeSize) -> CGFloat {
                let view=MatchBroadcastBoard(match:match,homeName:"대전 코멧츠",awayName:"대구 팔콘스",date:"2026-04-01",pulse:nil,pulseAt:.distantPast)
                    .environment(\.dynamicTypeSize,size)
                let host=UIHostingController(rootView:view)
                return host.sizeThatFits(in:CGSize(width:width,height:2000)).height
            }
            let standard=height(m,.large),baseline=height(old,.large),large=height(m,.accessibility3),largest=height(m,.accessibility5)
            print("P14 board height",width,"old",baseline,"new",standard,"large",large,"largest",largest)
            XCTAssertEqual(standard,baseline,accuracy:0.5)
            XCTAssertTrue(large.isFinite);XCTAssertGreaterThan(large,standard);XCTAssertLessThan(large,600)
            XCTAssertTrue(largest.isFinite);XCTAssertGreaterThanOrEqual(largest,large);XCTAssertLessThan(largest,1200)
        }
    }
}

@MainActor extension MatchExtraInningsTests {
    func testNewExtraReferenceHasSeparateEnvironmentAndMatchingRules() throws {
        let values=try XCTUnwrap(PlayerArchetype.choices(for:.batter).first?.values)
        let roster=MatchNPCFielders.make(year:2026,competition:"domestic-first-team",homeID:"kbo-1",awayID:"kbo-2")
        let m=ScoutingReferenceSimulation.fixture(role:.batter,position:"SS",values:values,seed:93,home:false,tracked:true,
            battedBallVersion:1,npcFieldersVersion:1,assessmentRoster:roster,npcAttackVersion:2,competition:"domestic-first-team",
            pitchEventsVersion:1,runningVersion:1,fieldReviewVersion:1,specialRulesVersion:1,appealRulesVersion:1,officialReviewVersion:1,benchVersion:1,extraInningsVersion:1)
        let environment=try XCTUnwrap(m.scoutingEnvironment)
        XCTAssertTrue(environment.contains("-extra1-"))
        var old=m;old.extraInnings=nil
        XCTAssertNotEqual(old.scoutingEnvironment,environment)
        let reference=try XCTUnwrap(ScoutingReferenceSimulation.adult(environment:environment,role:.batter,position:"SS"))
        XCTAssertEqual(reference.environment,environment);try reference.validate()
    }
    func testOtherTeamCompletionUsesNewRulesAndRollbackDoesNotCreateDuplicateGames() throws {
        let (store,p,s)=try CareerCalendarTests().p14FirstTeamFixture(.batter),c=store.mainContext
        let date=try GameDate(p.gameDate),before=p.contact,fatigue=p.fatigue
        let initial=try AutomaticLeagueStore.records(playerID:p.id,year:date.year,in:c).count
        try AutomaticLeagueStore.completeDay(player:p,state:s,date:date,in:c)
        XCTAssertGreaterThan(try AutomaticLeagueStore.records(playerID:p.id,year:date.year,in:c).count,initial)
        c.rollback()
        XCTAssertEqual(try AutomaticLeagueStore.records(playerID:p.id,year:date.year,in:c).count,initial)
        try AutomaticLeagueStore.completeDay(player:p,state:s,date:date,in:c);try c.save()
        let rows=try AutomaticLeagueStore.records(playerID:p.id,year:date.year,in:c)
        let payloads=Dictionary(uniqueKeysWithValues:rows.map {($0.key,$0.payload)})
        for row in rows where row.gameDate == p.gameDate {
            let m=try row.snapshot();XCTAssertEqual(m.extraInnings?.version,1);XCTAssertTrue(m.completed)
            XCTAssertTrue(m.shouldFinish);XCTAssertEqual(m.line,MatchLine())
        }
        try AutomaticLeagueStore.completeDay(player:p,state:s,date:date,in:c)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues:try AutomaticLeagueStore.records(playerID:p.id,year:date.year,in:c).map {($0.key,$0.payload)}),payloads)
        XCTAssertEqual(p.contact,before);XCTAssertEqual(p.fatigue,fatigue)
    }
}

@MainActor extension MatchExtraInningsTests {
    func testReadySceneShowsOneAutomaticRunnerAndDoesNotChangeMatch() throws {
        var m=fresh();reach(22,in:&m)
        let saved=m
        for role in PlayerRole.allCases {
            let scene=BallparkScene(size:CGSize(width:320,height:400)),appearance=PlayerAppearance(kit:1)
            scene.configure(hand:"right",kit:1,role:role,appearance:appearance)
            scene.setAutomaticRunner(m.runnerProfiles?[1],battingOwn:true,appearance:appearance,number:1)
            scene.setAutomaticRunner(m.runnerProfiles?[1],battingOwn:true,appearance:appearance,number:1)
            XCTAssertEqual(scene.children.filter {$0.name == "automaticRunner-2"}.count,1)
            let node=try XCTUnwrap(scene.childNode(withName:"automaticRunner-2"))
            XCTAssertGreaterThan(node.frame.minX,0);XCTAssertLessThan(node.frame.maxX,scene.size.width)
            XCTAssertGreaterThan(node.frame.minY,0);XCTAssertLessThan(node.frame.maxY,scene.size.height)
            scene.setAutomaticRunner(nil,battingOwn:true,appearance:appearance,number:1)
            XCTAssertNil(scene.childNode(withName:"automaticRunner-2"));XCTAssertEqual(m,saved)
        }
    }
}
