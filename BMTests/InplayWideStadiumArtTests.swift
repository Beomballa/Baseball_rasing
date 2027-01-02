import XCTest
import SpriteKit
import CryptoKit
import UIKit
@testable import BM

@MainActor final class InplayWideStadiumArtTests: XCTestCase {
    func testProjectedFenceMeetsTheWarningTrackInEveryVenue() throws {
        let catalog = try XCTUnwrap(InplayWideStadiumArt.catalog)
        let tall = try XCTUnwrap(InplayPortraitStadiumArt.catalog)
        XCTAssertEqual(Set(catalog.venues.keys), Set(tall.venues.keys))
        XCTAssertEqual(catalog.venues.count, 90)
        for id in catalog.venues.keys.sorted() + ["unregistered-home"] {
            let stadium = StadiumIdentity(homeTeamID: id)
            for layout in [InplayFieldLayout.portrait, .wide] {
                if id == "unregistered-home" && layout == .portrait { continue }
                try autoreleasepool {
                    let art = try XCTUnwrap(InplayStadiumArt.backgroundImage(for: stadium, layout: layout))
                    let pixels = try PortraitBasePixels(art)
                    XCTAssertEqual(pixels.width, layout == .portrait ? 1024 : 1536)
                    for step in -90...90 {
                        let degrees = Double(step)/2
                        let angle = degrees * .pi/180
                        let distance = FieldReviewRules.fenceDistance(direction: degrees)
                        let world = FieldPoint(x: distance*sin(angle), y: distance*cos(angle))
                        let foot = InplayFieldProjection.point(world, size: art.size)
                        let x = Int(foot.x.rounded()), y = Int(foot.y.rounded())
                        guard (0..<pixels.width).contains(x), (6..<pixels.height).contains(y) else {
                            return XCTFail("담장 밖 좌표 \(id) \(layout) \(degrees)° \(foot)")
                        }
                        // 원화의 주황색 트랙을 검사한다. 투영에서 쓰는 높이 표는 참조하지 않는다.
                        let track = (y-6...y).filter { row in
                            let i = (row*pixels.width+x)*4
                            let r = Int(pixels.values[i]), g = Int(pixels.values[i+1]), b = Int(pixels.values[i+2])
                            return r > 130 && r > g+42 && g > b+12
                        }
                        XCTAssertGreaterThanOrEqual(track.count, 3, "\(id) \(layout) \(degrees)° \(foot)")
                    }
                }
            }
        }
    }

    func testDeepOutfieldKeepsDepthAndSuwonRelayMeetsTheGloveOnTheField() throws {
        let play = DetailedFieldRules.resolveFly(half: 0, order: 0, landing: .init(x: 0, y: 100), flight: 7,
            runners: [nil, nil, FieldRunnerProfile(speed: 50)], batter: FieldRunnerProfile(speed: 60),
            outs: 0, stats: nil, defending: true, ownBatter: false, relayEnabled: true)
        try play.validate()
        let original = try JSONEncoder().encode(play)
        XCTAssertEqual(play.fielder, 7)
        XCTAssertEqual(play.pickupAt, 7)
        XCTAssertNotNil(play.relay)
        for layout in [InplayFieldLayout.portrait, .wide] {
            let size = layout.sceneSize
            for degrees in stride(from: -45, through: 45, by: 3) {
                let angle = Double(degrees) * .pi/180
                let fence = FieldReviewRules.fenceDistance(direction: Double(degrees))
                func project(_ distance: Double) -> CGPoint {
                    InplayFieldProjection.point(.init(x: distance*sin(angle), y: distance*cos(angle)), size: size)
                }
                var last = project(2*DetailedFieldRules.diagonal/cos(angle))
                for distance in stride(from: 2*DetailedFieldRules.diagonal/cos(angle)+0.25, through: fence+10, by: 0.25) {
                    let next = project(distance)
                    XCTAssertLessThan(next.y, last.y)
                    XCTAssertLessThan(hypot(next.x-last.x, next.y-last.y), 2)
                    last = next
                }
                XCTAssertLessThan(project(fence+5).y, project(fence).y)
            }
            let foot = InplayFieldProjection.point(FieldNode.sample(play.fielders[7], at: play.pickupAt), size: size)
            let ground = InplayFieldProjection.point(FieldNode.sample(play.ball, at: play.pickupAt), size: size)
            XCTAssertEqual(ground, foot)
            XCTAssertGreaterThan(foot.y/size.height, layout == .portrait ? 0.35 : 0.257)
            let contact = FieldBallPresentation.handOffset(play, time: play.pickupAt, size: size, leftIndex: nil)
            let ball = FieldBallPresentation.point(play, time: play.pickupAt, size: size, leftIndex: nil)
            XCTAssertEqual(ball.x, foot.x+contact.x, accuracy: 0.001)
            XCTAssertEqual(ball.y, foot.y+contact.y, accuracy: 0.001)
        }
        XCTAssertEqual(try JSONDecoder().decode(MatchDetailedPlay.self, from: original), play)
    }

    func testApprovedCatalogCoversSchoolsClubsAliasesAndNormalizedBoards() throws {
        let catalog=try XCTUnwrap(InplayWideStadiumArt.catalog)
        let expected=Set(SchoolCatalog.bundled.map(\.id)+ClubIdentity.all.map(\.id))
        XCTAssertEqual(Set(catalog.venues.keys),expected);XCTAssertEqual(catalog.venues.count,90)
        let aliases=CareerTeamDirectory.expandedDomesticFirstIDs+CareerTeamDirectory.japaneseExpandedFirstIDs+CareerTeamDirectory.americanExpandedFirstIDs
        XCTAssertEqual(Set(catalog.aliases.keys),Set(aliases));XCTAssertEqual(catalog.aliases.count,40)
        for (id,venue) in catalog.venues {
            XCTAssertTrue(venue.valid,id)
            for width in [320.0,390,430,600] {
                let size=CGSize(width:width,height:width*2/3),frame=venue.boardRect.topLeftFrame(in:size)
                XCTAssertTrue(CGRect(origin:.zero,size:size).contains(frame),id)
                let board=try XCTUnwrap(InplayStadiumArt.scoreboard(StadiumIdentity(homeTeamID:id),in:size))
                XCTAssertEqual(board.frame,frame,id)
            }
        }
    }
    func testAllNinetyBundledFilesMatchApprovedHashesAndAliasCache() throws {
        let url=try XCTUnwrap(Bundle.main.url(forResource:"venues",withExtension:"json",subdirectory:InplayWideStadiumArt.directory))
        func hash(_ data:Data) -> String {SHA256.hash(data:data).map {String(format:"%02x",$0)}.joined()}
        XCTAssertEqual(hash(try Data(contentsOf:url)),"8d4a202975ae633e64915cb4be227914b15682e54a62b4b0cc0cf369e9ee3411")
        let catalog=try XCTUnwrap(InplayWideStadiumArt.catalog)
        for id in catalog.venues.keys.sorted() {
            try autoreleasepool {
                let art=try XCTUnwrap(InplayWideStadiumArt.artwork(for:.init(homeTeamID:id)),id)
                XCTAssertEqual(art.canonicalID,id);XCTAssertEqual(art.image.size,CGSize(width:1536,height:1024))
                let imageURL=url.deletingLastPathComponent().appendingPathComponent(art.venue.asset)
                XCTAssertEqual(hash(try Data(contentsOf:imageURL)),art.venue.sha256,id)
            }
        }
        for (alias,id) in catalog.aliases {
            let canonical=try XCTUnwrap(InplayWideStadiumArt.artwork(for:.init(homeTeamID:id)))
            let mapped=try XCTUnwrap(InplayWideStadiumArt.artwork(for:.init(homeTeamID:alias)))
            XCTAssertTrue(canonical === mapped,alias);XCTAssertEqual(mapped.canonicalID,id)
            XCTAssertEqual(StadiumIdentity(homeTeamID:alias).pro?.club.id,id)
        }
    }
    func testUnknownHomeKeepsV240WithoutInventingVenue() throws {
        for id in ["legacy-ground","college-0","unregistered-home"] {
            let stadium=StadiumIdentity(homeTeamID:id)
            XCTAssertNil(InplayWideStadiumArt.venue(for:stadium));XCTAssertNil(InplayWideStadiumArt.artwork(for:stadium))
            XCTAssertTrue(try XCTUnwrap(InplayStadiumArt.backgroundImage(for:stadium)) === XCTUnwrap(InplayStadiumArt.image))
        }
    }
    func testActualFieldAndHomeRunScenesUseVenueBoardAndSameProjection() async throws {
        let play=try FieldVerificationScenario.single.make()
        let homeRun=try XCTUnwrap(MatchReplayFixture.make(pitcher:false).compactMap(\.homeRun).first)
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:27,ownPosition:"P",throwingHand:"right",ownTeamFielding:true)
        for replay in [InplayReplay.field(play),.homeRun(homeRun)] {
            let planned=await sprites.requests(duration:replay.duration,reduced:false,
                actorsAt:{replay.actors(sprites,time:$0,reduced:false,finished:false)})
            let requests=try XCTUnwrap(planned)
            let preparedImages=await FieldRasterArt.prepare(requests)
            let prepared=try XCTUnwrap(preparedImages)
            for id in ["hs-ref-001","hs-ref-024","kbo-0","npb-0","mlb-1"] {
                let stadium=StadiumIdentity(homeTeamID:id)
                let scene=InplayFieldScene(replay:replay,sprites:sprites,prepared:prepared,scoreText:"H 3 : 2 A",stadium:stadium)
                await scene.preload()
                let view=SKView(frame:CGRect(origin:.zero,size:scene.size));view.presentScene(scene)
                scene.display(time:replay.duration,finished:true)
                let frame=try XCTUnwrap(InplayStadiumArt.scoreboard(stadium,in:scene.size)).frame
                let board=try XCTUnwrap(scene.childNode(withName:"//inplay-scoreboard"))
                // SpriteKit 좌표 저장의 서브픽셀 반올림만 허용한다.
                XCTAssertEqual(board.position.x,frame.midX,accuracy:0.001)
                XCTAssertEqual(board.position.y,scene.size.height-frame.midY,accuracy:0.001)
                if case .homeRun = replay {
                    let banner=try XCTUnwrap(scene.childNode(withName:"//home-run-banner"))
                    XCTAssertFalse(board.calculateAccumulatedFrame().intersects(banner.calculateAccumulatedFrame()),id)
                }
                let image=UIImage(cgImage:try XCTUnwrap(view.texture(from:scene)?.cgImage()))
                let attachment=XCTAttachment(image:image)
                attachment.name="V241 \(id) \(replay.eventID) actual SpriteKit";attachment.lifetime = .keepAlways;add(attachment)
                view.presentScene(nil)
            }
        }
    }
}


@MainActor extension InplayWideStadiumArtTests {
    /// Scene의 실제 변환으로 네 모서리가 전부 보이는지 검사한다.
    private func assertWholeScene(_ scene:InplayFieldScene,in view:SKView,file:StaticString=#filePath,line:UInt=#line) {
        XCTAssertEqual(scene.scaleMode,.aspectFit,file:file,line:line)
        XCTAssertNil(scene.camera,file:file,line:line)
        let size=scene.size
        let corners=[CGPoint.zero,CGPoint(x:size.width,y:0),CGPoint(x:0,y:size.height),CGPoint(x:size.width,y:size.height)]
        let points=corners.map {view.convert($0,from:scene)}
        for point in points {XCTAssertTrue(view.bounds.insetBy(dx:-0.1,dy:-0.1).contains(point),"잘린 모서리: \(point) / \(view.bounds)",file:file,line:line)}
        let horizontal=abs(points[1].x-points[0].x)/size.width
        let vertical=abs(points[2].y-points[0].y)/size.height
        XCTAssertEqual(horizontal,vertical,accuracy:0.0001,"가로·세로 배율이 같아야 한다.",file:file,line:line)
    }
    func testWholeFieldCornersAndUniformScaleAtSmallPortraitAndWideViewports() throws {
        let play=try FieldVerificationScenario.single.make()
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:27,ownPosition:"P",throwingHand:"right",ownTeamFielding:true)
        for size in [CGSize(width:304,height:203),CGSize(width:304,height:490),CGSize(width:386,height:620),CGSize(width:414,height:276),CGSize(width:700,height:300)] {
            for layout in [InplayFieldLayout.wide,.portrait] {
                let scene=InplayFieldScene(replay:.field(play),sprites:sprites,prepared:.init(images:[:]),scoreText:"H 3 : 2 A",stadium:.init(homeTeamID:"hs-ref-001"),layout:layout)
                let view=SKView(frame:CGRect(origin:.zero,size:size));view.presentScene(scene);view.layoutIfNeeded()
                assertWholeScene(scene,in:view)
                view.presentScene(nil)
            }
        }
    }
    func testWholeFieldRunningKeepsAllBasesBallAndRunnerFeetInView() throws {
        var match=InplayIntegrationTests().makeMatch(role:.batter,isHome:true)
        match.enablePitchEvents();match.enableRunning()
        for _ in 0..<3 {InplayIntegrationTests().plate("삼진",in:&match)}
        InplayIntegrationTests().plate("볼넷",in:&match)
        var plays:[MatchDetailedPlay]=[]
        for speed in [0.0,60,100] {
            var sample=match;let original=sample.runnerProfiles?[0]
            sample.runnerProfiles?[0]=FieldRunnerProfile(speed:speed,own:true,responsiblePitcher:original?.responsiblePitcher,id:original?.id)
            plays.append(try XCTUnwrap(MatchRunningRules.play(match:sample,kind:.steal,id:"whole-\(speed)",aggressive:true)))
        }
        plays.append(try XCTUnwrap(MatchRunningRules.play(match:match,kind:.pickoff,id:"whole-pickoff")))
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:27,ownPosition:"SS",throwingHand:"right",ownTeamFielding:false)
        for play in plays {
            let scene=InplayFieldScene(play:play,sprites:sprites,prepared:.init(images:[:]),scoreText:"H 0 : 0 A")
            let view=SKView(frame:CGRect(x:0,y:0,width:304,height:203));view.presentScene(scene);view.layoutIfNeeded()
            for step in 0...20 {
                let time=play.duration*Double(step)/20;scene.display(time:time,finished:step==20)
                assertWholeScene(scene,in:view)
                let bases=Array(DetailedFieldRules.bases.prefix(4))
                let world=bases+[FieldNode.sample(play.ball,at:time)]+play.runners.map {FieldNode.sample($0.nodes,at:time)}
                for source in world {
                    let point=InplayFieldProjection.point(source,size:scene.size)
                    let visible=view.convert(CGPoint(x:point.x,y:scene.size.height-point.y),from:scene)
                    XCTAssertTrue(view.bounds.insetBy(dx:-1,dy:-1).contains(visible),"베이스/공/주자가 화면 밖에 있다: \(visible)")
                }
            }
            view.presentScene(nil)
        }
    }
    func testWholeFieldHomeRunAndFinalBannerStayInsideVisibleFrame() throws {
        let event=try XCTUnwrap(MatchReplayFixture.make(pitcher:false).compactMap(\.homeRun).first)
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:27,ownPosition:"P",throwingHand:"right",ownTeamFielding:true)
        let scene=InplayFieldScene(event:event,sprites:sprites,prepared:.init(images:[:]),scoreText:"H 3 : 2 A")
        let view=SKView(frame:CGRect(x:0,y:0,width:304,height:490));view.presentScene(scene);view.layoutIfNeeded()
        for time in [0.0,event.flight,event.duration] {
            scene.display(time:time,finished:time==event.duration);assertWholeScene(scene,in:view)
        }
        if let result=scene.childNode(withName:"//finalPlayResult") {
            let frame=result.calculateAccumulatedFrame()
            for point in [CGPoint(x:frame.minX,y:frame.minY),CGPoint(x:frame.maxX,y:frame.maxY)] {
                XCTAssertTrue(view.bounds.insetBy(dx:-1,dy:-1).contains(view.convert(point,from:scene)))
            }
        }
        view.presentScene(nil)
    }
}


@MainActor extension InplayWideStadiumArtTests {
    /// 같은 구장 원본을 공유하고 표시 높이만 바꾸는지 확인한다.
    func testPortraitReusesAllHomeVenuesAndAliasWithoutChangingWideArt() throws {
        let catalog=try XCTUnwrap(InplayPortraitStadiumArt.catalog),wideCatalog=try XCTUnwrap(InplayWideStadiumArt.catalog)
        XCTAssertEqual(Set(catalog.venues.keys),Set(wideCatalog.venues.keys));XCTAssertEqual(catalog.aliases,wideCatalog.aliases)
        for id in catalog.venues.keys.sorted() {
            try autoreleasepool {
                let stadium=StadiumIdentity(homeTeamID:id)
                XCTAssertEqual(InplayStadiumArt.layout(for:stadium),.portrait)
                let wide=try XCTUnwrap(InplayStadiumArt.backgroundImage(for:stadium,layout:.wide))
                let tall=try XCTUnwrap(InplayStadiumArt.backgroundImage(for:stadium,layout:.portrait))
                XCTAssertEqual(wide.size,CGSize(width:1536,height:1024));XCTAssertEqual(tall.size,CGSize(width:1024,height:1536))
                XCTAssertEqual(try XCTUnwrap(InplayStadiumArt.backgroundTexture(for:stadium,layout:.portrait)).size(),tall.size)
                let canvas=CGSize(width:400,height:600),board=try XCTUnwrap(InplayStadiumArt.scoreboard(stadium,in:canvas))
                XCTAssertEqual(board.frame,catalog.venues[id]!.boardRect.topLeftFrame(in:canvas),id)
            }
        }
        for (alias,id) in catalog.aliases {
            let art=try XCTUnwrap(InplayPortraitStadiumArt.artwork(for:.init(homeTeamID:alias)))
            XCTAssertEqual(art.canonicalID,id)
            let original=try XCTUnwrap(InplayPortraitStadiumArt.artwork(for:.init(homeTeamID:id)))
            XCTAssertEqual(try PortraitBasePixels(art.image).values,try PortraitBasePixels(original.image).values,alias)
        }
    }
    func testPortraitMeasuredBaseAnchorsAndPlayersStayInsideArt() throws {
        let size=CGSize(width:400,height:600),d=DetailedFieldRules.diagonal
        let samples:[(FieldPoint,CGPoint)]=[(.init(x:0,y:0),.init(x:512,y:1209)),(.init(x:d,y:d),.init(x:824,y:928)),(.init(x:0,y:2*d),.init(x:512,y:828)),(.init(x:-d,y:d),.init(x:200,y:928)),(.init(x:0,y:18),.init(x:512,y:956))]
        for (world,pixels) in samples {
            let actual=InplayFieldProjection.point(world,size:size)
            XCTAssertEqual(actual.x,pixels.x/1024*400,accuracy:0.001)
            XCTAssertEqual(actual.y,pixels.y/1536*600,accuracy:0.001)
            XCTAssertEqual(InplayFieldProjection.actorScale(world,size:size),InplayFieldProjection.actorScale(world,size:CGSize(width:400,height:400*2/3)))
        }
        for position in DetailedFieldRules.positions+DetailedFieldRules.bases {
            let point=InplayFieldProjection.point(position,size:size)
            XCTAssertTrue(CGRect(x:18,y:18,width:364,height:564).contains(point),"선수와 베이스의 여유 공간: \(point)")
        }
    }
    func testPortraitSceneContainsFieldActorsAndResultAtEveryBoundary() throws {
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:27,ownPosition:"P",throwingHand:"right",ownTeamFielding:true)
        let fieldPlays=try FieldVerificationScenario.allCases.map {try $0.make()}
        let homeRun=try XCTUnwrap(MatchReplayFixture.make(pitcher:false).compactMap(\.homeRun).first)
        for replay in fieldPlays.map(InplayReplay.field)+[.homeRun(homeRun)] {
            let scene=InplayFieldScene(replay:replay,sprites:sprites,prepared:.init(images:[:]),scoreText:"H 3 : 2 A",stadium:.init(homeTeamID:"hs-ref-001"),layout:.portrait)
            XCTAssertEqual(scene.size,CGSize(width:400,height:600));XCTAssertEqual(scene.scaleMode,.aspectFit)
            let view=SKView(frame:CGRect(x:0,y:0,width:386,height:560));view.presentScene(scene);view.layoutIfNeeded()
            let texture=(scene.childNode(withName:"//inplay-field-base") as? SKSpriteNode)?.texture
            XCTAssertEqual(texture?.size(),CGSize(width:1024,height:1536))
            for step in 0...12 {
                let time=replay.duration*Double(step)/12;scene.display(time:time,finished:step==12)
                XCTAssertTrue((scene.childNode(withName:"//inplay-field-base") as? SKSpriteNode)?.texture === texture,"플레이·주자 점유로 베이스 원화가 사라지면 안 된다.")
                for frame in scene.actorFrames {XCTAssertTrue(CGRect(x:0,y:0,width:400,height:600).insetBy(dx:-1,dy:-1).contains(frame),"\(replay.eventID) 선수 그림 잘림 \(frame)")}
                for point in scene.actorPositions {XCTAssertTrue(CGRect(x:8,y:8,width:384,height:584).contains(point),"\(replay.eventID) 선수 발 \(point)")}
                if scene.ballVisible {
                    // 원본에서도 화면 밖인 파울/뒤쪽 공을 안으로 옮기지 않는다.
                    let wideSize=CGSize(width:400,height:400*2/3)
                    let original=replay.ballPoint(time:time,size:wideSize,leftIndex:nil)
                    if CGRect(origin:.zero,size:wideSize).contains(original) {
                        XCTAssertTrue(CGRect(x:0,y:0,width:400,height:600).insetBy(dx:-1,dy:-1).contains(scene.ballPosition),"\(replay.eventID) 공 \(scene.ballPosition)")
                    }
                }
            }
            if case .field(let play)=replay,FieldReplayPresentation.confirmedHitLabel(play)==nil,
               let result=scene.childNode(withName:"//finalPlayResult"),let panel=result.children.first as? SKShapeNode {
                let height:CGFloat=(play.secondThrow?.out == true || FieldReplayPresentation.errorDetail(play,ownTeamFielding:true) != nil) ? 78:32
                let catchOnly = play.fly?.caught == true && play.targetRunner == nil && height == 32 &&
                    play.review?.ruling == nil && play.misplay == nil
                let top: CGFloat = catchOnly ? 546 : 600 * 0.38
                XCTAssertEqual(panel.position.y, 600 - (top + height / 2), accuracy: 0.01)
                if catchOnly {
                    XCTAssertFalse(result.calculateAccumulatedFrame().intersects(scene.actorFrames[play.fielder]))
                }
            }
            let frame=InplayFieldLayout.portrait.frame(in:view.bounds.size)
            XCTAssertGreaterThan(frame.height/view.bounds.height,0.9)
            for point in [CGPoint.zero,CGPoint(x:400,y:600)] {XCTAssertTrue(view.bounds.insetBy(dx:-1,dy:-1).contains(view.convert(point,from:scene)))}
            view.presentScene(nil)
        }
    }
}

@MainActor private struct PortraitBasePixels {
    let width:Int,height:Int
    let values:[UInt8]
    init(_ image:UIImage) throws {
        let cg=try XCTUnwrap(image.cgImage);width=cg.width;height=cg.height
        var values=[UInt8](repeating:0,count:width*height*4)
        values.withUnsafeMutableBytes {buffer in
            let bitmap=CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue
            let context=CGContext(data:buffer.baseAddress,width:cg.width,height:cg.height,bitsPerComponent:8,bytesPerRow:cg.width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:bitmap)!
            context.draw(cg,in:CGRect(x:0,y:0,width:cg.width,height:cg.height))
        }
        self.values=values
    }
    func white(in rect:CGRect) -> Int {
        let area=rect.integral.intersection(CGRect(x:0,y:0,width:width,height:height));guard !area.isNull else {return 0}
        var count=0
        for y in Int(area.minY)..<Int(area.maxY) {for x in Int(area.minX)..<Int(area.maxX) {
            let i=(y*width+x)*4,r=Int(values[i]),g=Int(values[i+1]),b=Int(values[i+2])
            if min(r,g,b)>205,max(r,g,b)-min(r,g,b)<40,values[i+3]>200 {count+=1}
        }}
        return count
    }
}

@MainActor extension InplayWideStadiumArtTests {
    /// 원래 와이드 원화의 베이스 픽셀과 세로 표시 좌표를 대조한다.
    func testPortraitBasePaintSurvivesAllVenuesWithoutPaintInSideMargins() throws {
        let catalog=try XCTUnwrap(InplayPortraitStadiumArt.catalog);var rows:[[String:Any]]=[]
        let marks:[(String,FieldPoint)]=[("홈",DetailedFieldRules.bases[0]),("1루",DetailedFieldRules.bases[1]),("2루",DetailedFieldRules.bases[2]),("3루",DetailedFieldRules.bases[3]),("투수판",DetailedFieldRules.positions[0])]
        for id in catalog.venues.keys.sorted() {
            try autoreleasepool {
                let stadium=StadiumIdentity(homeTeamID:id),image=try XCTUnwrap(InplayStadiumArt.backgroundImage(for:stadium,layout:.portrait)),pixels=try PortraitBasePixels(image)
                var counts:[String:Int]=[:]
                for (name,world) in marks {
                    let original=InplayFieldProjection.point(world,size:image.size),tall=InplayFieldProjection.point(world,size:CGSize(width:400,height:600))
                    let white=pixels.white(in:CGRect(x:original.x-9,y:original.y-7,width:18,height:14))
                    XCTAssertGreaterThan(white,10,"\(id) \(name) 실제 베이스 픽셀 누락")
                    XCTAssertEqual(tall.x/400,original.x/image.size.width,accuracy:0.000001)
                    XCTAssertEqual(tall.y/600,original.y/image.size.height,accuracy:0.000001);counts[name]=white
                }
                rows.append(["homeID":id,"paint":counts,"portraitSize":[pixels.width,pixels.height]])
            }
        }
        let a=XCTAttachment(data:try JSONSerialization.data(withJSONObject:rows,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        a.name="V275 ninety venue base paint audit";a.lifetime = .keepAlways;add(a)
    }
}

@MainActor extension InplayWideStadiumArtTests {
    /// 일반 타자·투수 카메라도 모든 구장의 홈·베이스·흰 선을 보존하는지 확인한다.
    func testFixedCamerasKeepOriginalPlayingPaintInAllNinetyVenues() throws {
        let catalog=try XCTUnwrap(InplayWideStadiumArt.catalog);var rows:[[String:Any]]=[]
        for role in [PlayerRole.batter,.pitcher] {
            let source=try PortraitBasePixels(XCTUnwrap(MatchArt.image(role == .batter ? "batter-field-v52":"pitcher-field-v52")))
            let start=(role == .batter ? 281:675)*source.width*4
            let protected=stride(from:start,to:source.values.count,by:4).filter {i in
                let r=Int(source.values[i]),g=Int(source.values[i+1]),b=Int(source.values[i+2])
                return min(r,g,b)>205 && max(r,g,b)-min(r,g,b)<40 && source.values[i+3]>200
            }
            XCTAssertGreaterThan(protected.count,100)
            for id in catalog.venues.keys.sorted() {
                try autoreleasepool {
                    let art=try XCTUnwrap(MatchStadiumBackdropArt.art(stadium:.init(homeTeamID:id),role:role),id)
                    let pixels=try PortraitBasePixels(art.image);XCTAssertEqual(pixels.width,source.width);XCTAssertEqual(pixels.height,source.height)
                    let lost=protected.filter {i in
                        let r=Int(pixels.values[i]),g=Int(pixels.values[i+1]),b=Int(pixels.values[i+2])
                        return min(r,g,b)<=205 || max(r,g,b)-min(r,g,b)>=40 || pixels.values[i+3]<=200
                    }.count
                    XCTAssertEqual(lost,0,"\(id) \(role.rawValue) 베이스·홈·파울선 누락")
                    rows.append(["homeID":id,"role":role.rawValue,"protectedPixels":protected.count,"lostPixels":lost])
                }
            }
        }
        let attachment=XCTAttachment(data:try JSONSerialization.data(withJSONObject:rows,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        attachment.name="Fixed camera playing paint audit";attachment.lifetime = .keepAlways;add(attachment)
    }
}

@MainActor extension InplayWideStadiumArtTests {
    func testFixedCameraBoardFacesUseActualClipAndUmpireVisibility() throws {
        let catalog=try XCTUnwrap(InplayWideStadiumArt.catalog);var rows:[[String:Any]]=[]
        for id in catalog.venues.keys.sorted() {for role in [PlayerRole.batter,.pitcher] {
            try autoreleasepool {
                let face=try XCTUnwrap(MatchStadiumBackdropArt.boardFace(stadium:.init(homeTeamID:id),role:role),id)
                let size=MatchPitchProjection(role:role).size(width:320)
                let bounds=face.sceneRect(CGRect(origin:.zero,size:face.pixels.size),in:size,mirrored:false)
                XCTAssertTrue(CGRect(origin:.zero,size:size).contains(bounds),id)
                let slots=face.slots.map {face.sceneRect($0,in:size,mirrored:false)}
                XCTAssertTrue(slots.allSatisfy {bounds.insetBy(dx:-0.01,dy:-0.01).contains($0)},id)
                for slot in slots {XCTAssertGreaterThan(slot.width,0,id);XCTAssertGreaterThan(slot.height,0,id)}
                let mask=try PortraitBasePixels(face.mask)
                let transparent=stride(from:3,to:mask.values.count,by:4).filter {mask.values[$0]<250}.count
                if id == "hs-ref-001",role == .pitcher {XCTAssertGreaterThan(transparent,0,"심판 마스크를 실제로 제외해야 한다.")}
                for slot in face.slots {
                    for y in Int(slot.minY)..<Int(slot.maxY) {for x in Int(slot.minX)..<Int(slot.maxX) {
                        XCTAssertGreaterThanOrEqual(mask.values[(y*mask.width+x)*4+3],250,"가려진 픽셀에 숫자를 배치하지 않는다.")
                    }}
                }
                rows.append(["homeID":id,"role":role.rawValue,"occludedPixels":transparent,"faceWidth":bounds.width,"faceHeight":bounds.height,"headerHeight":face.headerHeight/face.imageSize.width*320,"slots":slots.map {["width":$0.width,"height":$0.height]}])
            }
        }}
        XCTAssertNil(MatchStadiumBackdropArt.boardFace(stadium:.legacy,role:.batter))
        let attachment=XCTAttachment(data:try JSONSerialization.data(withJSONObject:rows,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        attachment.name="Fixed camera actual board geometry";attachment.lifetime = .keepAlways;add(attachment)
    }
}

@MainActor extension InplayWideStadiumArtTests {
    func testLiveStadiumBoardsKeepNumbersLogosAndUnmirroredTextInsideVisibleSlots() throws {
        let catalog=try XCTUnwrap(InplayWideStadiumArt.catalog);var rows:[[String:Any]]=[]
        for id in catalog.venues.keys.sorted() {for role in [PlayerRole.batter,.pitcher] {
            try autoreleasepool {
                let face=try XCTUnwrap(MatchStadiumBackdropArt.boardFace(stadium:.init(homeTeamID:id),role:role))
                let size=MatchPitchProjection(role:role).size(width:320)
                for mirrored in [false,true] {
                    let board=StadiumLiveScoreboardNode(face:face,size:size,mirrored:mirrored)
                    let data=StadiumBoardContent(homeID:id,awayID:"hs-ref-001",homeName:"홈 구장 실제 팀",awayName:"서울북악고",homeScore:123,awayScore:99,half:23,balls:3,strikes:2,outs:2)
                    board.setContent(data)
                    let home=try XCTUnwrap(board.childNode(withName:"//stadiumBoardScore-home") as? SKLabelNode)
                    let away=try XCTUnwrap(board.childNode(withName:"//stadiumBoardScore-away") as? SKLabelNode)
                    let slots=face.slots.map {face.sceneRect($0,in:size,mirrored:mirrored)}.sorted {$0.minX<$1.minX}
                    XCTAssertEqual(home.text,"123");XCTAssertEqual(away.text,"99")
                    XCTAssertTrue(slots[0].insetBy(dx:-0.1,dy:-0.1).contains(home.frame),"\(id) \(role) \(mirrored) home=\(home.frame) slot=\(slots[0])")
                    XCTAssertTrue(slots[1].insetBy(dx:-0.1,dy:-0.1).contains(away.frame),"\(id) \(role) \(mirrored) away=\(away.frame) slot=\(slots[1])")
                    XCTAssertGreaterThanOrEqual(home.fontSize,7,id);XCTAssertGreaterThanOrEqual(away.fontSize,7,id)
                    XCTAssertEqual(home.xScale,1);XCTAssertEqual(away.xScale,1)
                    for (index,team) in ["home","away"].enumerated() {
                        let logo=try XCTUnwrap(board.childNode(withName:"//stadiumBoardLogo-"+team) as? SKSpriteNode)
                        XCTAssertNotNil(logo.texture,id)
                        XCTAssertTrue(slots[index].insetBy(dx:-0.1,dy:-0.1).contains(logo.frame),id)
                    }
                    board.setContent(nil);XCTAssertTrue(board.isHidden);XCTAssertNil(board.content)
                    board.setContent(.init(homeID:id,awayID:"hs-ref-001",homeName:data.homeName,awayName:data.awayName,homeScore:0,awayScore:4,half:0,balls:0,strikes:0,outs:0))
                    XCTAssertFalse(board.isHidden);XCTAssertEqual(home.text,"0");XCTAssertEqual(away.text,"4")
                    rows.append(["homeID":id,"role":role.rawValue,"mirrored":mirrored,"homeFont":home.fontSize,"awayFont":away.fontSize])
                }
            }
        }}
        let attachment=XCTAttachment(data:try JSONSerialization.data(withJSONObject:rows,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        attachment.name="Live board number and logo visibility";attachment.lifetime = .keepAlways;add(attachment)
    }
    func testFixedScenesUpdateBoardWithoutChangingCameraOrCachedArtAndClearOnPractice() throws {
        for id in ["hs-ref-001","hs-ref-006","hs-ref-039","kbo-3","npb-0","mlb-14"] {
            for role in [PlayerRole.batter,.pitcher] {for hand in ["right","left"] {
                let scene=BallparkScene(size:CGSize(width:320,height:400));scene.configure(hand:hand,kit:1,role:role)
                let field=try XCTUnwrap(scene.childNode(withName:"fixedStadiumBackground") as? SKSpriteNode)
                let camera=scene.size,fieldFrame=field.frame,arrival=scene.arrivalPoint(x:0.3,y:0.6)
                MatchStadiumBackdropArt.resetCacheForValidation()
                let art=try XCTUnwrap(MatchStadiumBackdropArt.art(stadium:.init(homeTeamID:id),role:role))
                scene.setStadium(.init(homeTeamID:id))
                let board=try XCTUnwrap(scene.childNode(withName:"liveStadiumScoreboard") as? StadiumLiveScoreboardNode)
                XCTAssertTrue(board.isHidden)
                let name=CareerTeamDirectory.name(id,schools:SchoolCatalog.bundled)
                let data=StadiumBoardContent(homeID:id,awayID:"hs-ref-001",homeName:name,awayName:"서울북악고",homeScore:3,awayScore:2,half:13,balls:1,strikes:2,outs:1)
                scene.setStadiumBoard(data);XCTAssertEqual(board.content,data);XCTAssertEqual(scene.stadiumBoardContent,data)
                XCTAssertEqual(field.frame,fieldFrame);XCTAssertEqual(scene.size,camera);XCTAssertEqual(scene.arrivalPoint(x:0.3,y:0.6),arrival)
                XCTAssertTrue(art === MatchStadiumBackdropArt.art(stadium:.init(homeTeamID:id),role:role))
                let view=SKView(frame:CGRect(origin:.zero,size:camera));view.presentScene(scene);view.layoutIfNeeded()
                if let texture=view.texture(from:scene) {
                    let image=UIImage(cgImage:texture.cgImage());let picture=XCTAttachment(image:image)
                    picture.name="Live board scene \(id) \(role.rawValue) \(hand)";picture.lifetime = .keepAlways;add(picture)
                } else {XCTFail("실제 장면 캡처 실패")}
                scene.usePracticeSetting();XCTAssertNil(scene.childNode(withName:"liveStadiumScoreboard"));XCTAssertNil(scene.stadiumBoardContent)
                scene.configure(hand:hand,kit:1,role:role);scene.setStadium(.init(homeTeamID:id))
                XCTAssertNil(scene.stadiumBoardContent);XCTAssertTrue(try XCTUnwrap(scene.childNode(withName:"liveStadiumScoreboard")).isHidden)
                view.presentScene(nil)
            }}
        }
    }
}


@MainActor extension InplayWideStadiumArtTests {
    func testNaturalPortraitReviewCalibratesBasesWithoutStretchingOrChangingWideOriginal() throws {
        let url=try XCTUnwrap(Bundle.main.url(forResource:"venues",withExtension:"json",subdirectory:InplayPortraitStadiumArt.directory))
        XCTAssertEqual(SHA256.hash(data:try Data(contentsOf:url)).map {String(format:"%02x",$0)}.joined(),"7b077f8f5f967f97029599f6551e30e4d8e5b72bf0765cbb2456dd52059a964c")
        let catalog=try XCTUnwrap(InplayPortraitStadiumArt.catalog)
        for (id,v) in catalog.venues {
            let file=url.deletingLastPathComponent().appendingPathComponent(v.asset)
            XCTAssertEqual(SHA256.hash(data:try Data(contentsOf:file)).map {String(format:"%02x",$0)}.joined(),v.sha256,id)
            XCTAssertEqual(v.pixelSize.size,CGSize(width:1024,height:1536));XCTAssertTrue(v.valid)
        }
        let image=try XCTUnwrap(InplayStadiumArt.backgroundImage(for:.init(homeTeamID:"hs-ref-001"),layout:.portrait))
        XCTAssertEqual(InplayFieldLayout.portrait.sceneSize.width/image.size.width,InplayFieldLayout.portrait.sceneSize.height/image.size.height,accuracy:0.000001)
        for id in ["legacy-ground","college-0","unregistered-home"] {
            let stadium=StadiumIdentity(homeTeamID:id)
            XCTAssertNil(InplayPortraitStadiumArt.venue(for:stadium));XCTAssertEqual(InplayStadiumArt.layout(for:stadium),.wide)
            XCTAssertEqual(try XCTUnwrap(InplayStadiumArt.backgroundImage(for:stadium,layout:.portrait)).size,CGSize(width:1536,height:1024))
            let play=try FieldVerificationScenario.single.make(),sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:27,ownPosition:"P",throwingHand:"right",ownTeamFielding:true)
            let scene=InplayFieldScene(replay:.field(play),sprites:sprites,prepared:.init(images:[:]),scoreText:"H 0 : 0 A",stadium:stadium,layout:.portrait)
            XCTAssertEqual(scene.size,InplayFieldLayout.wide.sceneSize)
        }
    }
}


@MainActor extension InplayWideStadiumArtTests {
    func testAllPortraitVenuesAndAliasesRenderTheirOwnNativeTextureAndBoard() async throws {
        let catalog=try XCTUnwrap(InplayPortraitStadiumArt.catalog)
        let field=try FieldVerificationScenario.single.make(),homeRun=try XCTUnwrap(MatchReplayFixture.make(pitcher:false).compactMap(\.homeRun).first)
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:27,ownPosition:"P",throwingHand:"right",ownTeamFielding:true)
        let representatives=["hs-ref-001","hs-ref-024","hs-ref-050","kbo-3","mlb-7","mlb-14"]
        var rows:[[String:Any]]=[]
        for replay in [InplayReplay.field(field),.homeRun(homeRun)] {
            let planned=await sprites.requests(duration:replay.duration,reduced:false,layout:.portrait,actorsAt:{replay.actors(sprites,time:$0,reduced:false,finished:false)})
            let requests=try XCTUnwrap(planned)
            let images=await FieldRasterArt.prepare(requests)
            let prepared=try XCTUnwrap(images)
            let isField:Bool;if case .field = replay {isField=true}else{isField=false}
            let ids=isField ? catalog.venues.keys.sorted()+catalog.aliases.keys.sorted():representatives
            for id in ids {
                try autoreleasepool {
                    let stadium=StadiumIdentity(homeTeamID:id),art=try XCTUnwrap(InplayPortraitStadiumArt.artwork(for:stadium))
                    let scene=InplayFieldScene(replay:replay,sprites:sprites,prepared:prepared,scoreText:"H 12 : 11 A",stadium:stadium,layout:.portrait)
                    let view=SKView(frame:CGRect(origin:.zero,size:scene.size));view.presentScene(scene);scene.display(time:replay.duration,finished:true)
                    let base=try XCTUnwrap(scene.childNode(withName:"//inplay-field-base") as? SKSpriteNode),texture=try XCTUnwrap(base.texture)
                    XCTAssertEqual(texture.size(),CGSize(width:1024,height:1536))
                    XCTAssertEqual(texture.cgImage().dataProvider?.data as Data?,art.texture.cgImage().dataProvider?.data as Data?,id)
                    let frame=art.venue.boardRect.topLeftFrame(in:scene.size),board=try XCTUnwrap(scene.childNode(withName:"//inplay-scoreboard"))
                    XCTAssertEqual(board.position.x,frame.midX,accuracy:0.001);XCTAssertEqual(board.position.y,scene.size.height-frame.midY,accuracy:0.001)
                    if let result=scene.childNode(withName:"//finalPlayResult"),!result.isHidden {XCTAssertFalse(board.calculateAccumulatedFrame().intersects(result.calculateAccumulatedFrame()),id)}
                    let image=UIImage(cgImage:try XCTUnwrap(view.texture(from:scene)?.cgImage()))
                    if representatives.contains(id) {let a=XCTAttachment(image:image);a.name="V275 \(id) \(isField ? "field":"home-run") native SpriteKit";a.lifetime = .keepAlways;add(a)}
                    rows.append(["homeID":id,"canonical":art.canonicalID,"kind":isField ? "field":"home-run","board":[frame.minX,frame.minY,frame.width,frame.height]])
                    view.presentScene(nil)
                }
            }
        }
        XCTAssertEqual(rows.count,136)
        let a=XCTAttachment(data:try JSONSerialization.data(withJSONObject:rows,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        a.name="V275 native venue mapping audit";a.lifetime = .keepAlways;add(a)
    }
}
