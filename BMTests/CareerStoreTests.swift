import XCTest
import SwiftData
import SQLite3
import UIKit
@testable import BM

@MainActor final class CareerStoreTests: XCTestCase {
    func testV166DetailPortraitRefreshesAcrossTeamUniformAndArtVersionWithoutChangingAppearance() throws {
        var look = PlayerAppearance()
        look.creationVersion = 1
        look.schoolKitID = "hs-ref-001"
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let original = try encoder.encode(look)
        for role in PlayerRole.allCases {
            func key(_ appearance: PlayerAppearance, number: Int = 18, hand: String = "left") -> String {
                DetailGamePortrait(role: role, appearance: appearance, number: number, hand: hand).renderingKey
            }
            let home = look.wearing(teamID: "kbo-0")
            let away = look.wearing(teamID: "kbo-0", away: true)
            let other = look.wearing(teamID: "npb-10")
            var legacy = home
            legacy.creationVersion = nil
            XCTAssertNotEqual(key(home), key(away), "Home and away uniforms must not reuse the same detail portrait.")
            XCTAssertNotEqual(key(home), key(other), "A changed affiliation must refresh the detail portrait.")
            XCTAssertNotEqual(key(home), key(legacy), "Legacy and current art must not share a cached portrait.")
            XCTAssertNotEqual(key(home), key(home, number: 27))
            XCTAssertNotEqual(key(home), key(home, hand: "right"))
            XCTAssertEqual(try encoder.encode(home), original, "Uniform render context must not rewrite the saved appearance.")
            XCTAssertEqual(try encoder.encode(away), original)
            XCTAssertEqual(try encoder.encode(other), original)
        }
        XCTAssertEqual(try encoder.encode(look), original)
    }

    func testV116OpponentUniformKeepsHelmetSeparateFromJerseyAllPoses() throws {
        let name="opponent-batter-v116"
        let style=GameUniformStyle(id:"v116-red-green",pattern:"solid",body:0xd92b24,sleeves:0xd92b24,cap:0x248b36,brim:0x248b36,trim:0xd92b24,ink:0xffffff,mark:[])
        func pixels(_ image:CGImage)->[UInt8] {
            var bytes=[UInt8](repeating:0,count:image.width*image.height*4)
            bytes.withUnsafeMutableBytes {p in
                let c=CGContext(data:p.baseAddress,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue|CGImageAlphaInfo.premultipliedLast.rawValue)
                c?.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
            };return bytes
        }
        for frame in 0..<6 {
            let source=try XCTUnwrap(MatchArt.cell(name,column:frame%3,row:frame/3,columns:3,rows:2)?.cgImage)
            let image=try XCTUnwrap(OpponentMotionArt.image(name,frame:frame,columns:3,rows:2,kit:0x1733dc,style:style)?.cgImage)
            XCTAssertEqual(source.width, 512); XCTAssertEqual(source.height, 512)
            XCTAssertEqual(image.width, source.width); XCTAssertEqual(image.height, source.height)
            guard source.width == 512, source.height == 512, image.width == 512, image.height == 512 else { return }
            let a=pixels(source),b=pixels(image),helmet=OpponentMotionArt.batterHelmet(frame:frame),shirt=OpponentMotionArt.torso(name,frame:frame)
            var head=0,body=0
            for y in 0..<512 {for x in 0..<512 {
                let n=(y*512+x)*4;guard a[n+3]>200,Int(a[n+2])>36,Double(a[n+2])>Double(a[n])*1.35,Double(a[n+2])>Double(a[n+1])*1.1 else {continue}
                let p=CGPoint(x:Double(x)/512,y:Double(y)/512)
                if helmet.contains(p) {XCTAssertGreaterThan(b[n+1],b[n]);head += 1}
                else if p.y > 0.24 && p.y < shirt.maxY {XCTAssertGreaterThan(b[n],b[n+1]);body += 1}
            }}
            XCTAssertGreaterThan(head,100);XCTAssertGreaterThan(body,100)
        }
        let follow=try XCTUnwrap(MatchArt.cell(name,column:0,row:1,columns:3,rows:2)?.cgImage),b=pixels(follow)
        XCTAssertEqual(follow.width, 512); XCTAssertEqual(follow.height, 512)
        guard follow.width == 512, follow.height == 512 else { return }
        var face=0
        for y in 143..<190 {for x in 266..<358 {
            let n=(y*512+x)*4
            if b[n+3]>200 && b[n]>160 && Double(b[n])>Double(b[n+1])*1.2 && Double(b[n+1])>Double(b[n+2])*1.2 {face += 1}
        }}
        XCTAssertGreaterThan(face,100,"팔로스루에서 등 뒤로 돌지 않고 투수 쪽 얼굴/가슴 방향 유지")
    }

    func testV107VisibleHairAndCacheIsolationPreserveAppearance() throws {
        var look = PlayerAppearance(); look.creationVersion = 1; look.schoolKitID = "hs-ref-001"
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let original = try encoder.encode(look)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        var legacy = look; legacy.creationVersion = nil
        for role in PlayerRole.allCases {
            XCTAssertNotEqual(PlayerMotionArt.cacheKey(role: role, appearance: look, number: 27, hand: "right"),
                              PlayerMotionArt.cacheKey(role: role, appearance: legacy, number: 27, hand: "right"))
            var pictures = [UIImage](), signatures = Set<Data>()
            for style in 0..<8 {
                var selected = look; selected.hairStyle = style
                pictures.append(try XCTUnwrap(CreationAvatarRaster.image(selected, role: role, number: 27, cap: false)))
                let action = try XCTUnwrap(PlayerMotionArt.image(role: role, frame: 0, appearance: selected, number: 27, hand: "right"))
                pictures.append(action); signatures.insert(try XCTUnwrap(action.pngData()))
                for frame in 0..<6 {
                    let image = try XCTUnwrap(PlayerMotionArt.image(role: role, frame: frame, appearance: selected, number: 27, hand: "left")?.cgImage)
                    XCTAssertEqual(image.width, 512); XCTAssertEqual(image.height, 512)
                }
            }
            XCTAssertEqual(signatures.count, 8, "Visible nape profiles must distinguish the selected hairstyles")
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: 1536, height: 768), format: format).image { _ in
                for (i, picture) in pictures.enumerated() {
                    picture.draw(in: CGRect(x: i % 8 * 192, y: i / 8 * 384, width: 192, height: 192))
                    picture.draw(in: CGRect(x: i % 8 * 192 + 48, y: i / 8 * 384 + 216, width: 96, height: 96))
                }
            }
            let attachment = XCTAttachment(image: sheet); attachment.name = "V107-\(role.rawValue)-visible-hair"
            attachment.lifetime = .keepAlways; add(attachment)
            let rear = try XCTUnwrap(PlayerMotionArt.image(role: role, frame: 0, appearance: look, number: 27, hand: "right")?.pngData())
            var face = look; face.expression = 5; face.eyeShape = 3; face.browShape = 3
            XCTAssertEqual(rear, PlayerMotionArt.image(role: role, frame: 0, appearance: face, number: 27, hand: "right")?.pngData(),
                           "Hidden facial features must not be painted over a rear-facing helmet")
            XCTAssertNotEqual(CreationAvatarRaster.image(look, cap: false)?.pngData(), CreationAvatarRaster.image(face, cap: false)?.pngData())
        }
        XCTAssertEqual(try encoder.encode(look), original)
    }

    func testV106UniformPoseNumbersAndTeamPortraits() throws {
        var a=PlayerAppearance();a.creationVersion=1;a.schoolKitID="hs-ref-001"
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        let original=try encoder.encode(a)
        let format=UIGraphicsImageRendererFormat();format.scale=1
        func attach(_ image:UIImage,_ name:String) {
            let item=XCTAttachment(image:image);item.name=name;item.lifetime = .keepAlways;add(item)
        }
        for role in PlayerRole.allCases {
            let poses=try (0..<6).map { f in try XCTUnwrap(PlayerMotionArt.image(role:role,frame:f,appearance:a,number:27,hand:"right")) }
            attach(UIGraphicsImageRenderer(size:CGSize(width:1536,height:1024),format:format).image { _ in
                for f in 0..<6 {poses[f].draw(in:CGRect(x:f%3*512,y:f/3*512,width:512,height:512))}
            },"V106-\(role.rawValue)-six-poses")
            for hand in ["left","right"] {for f in 0..<6 {
                let one=try XCTUnwrap(PlayerMotionArt.image(role:role,frame:f,appearance:a,number:1,hand:hand)?.cgImage)
                let ninetyNine=try XCTUnwrap(PlayerMotionArt.image(role:role,frame:f,appearance:a,number:99,hand:hand)?.cgImage)
                func pixels(_ image:CGImage)->[UInt8] {
                    var bytes=[UInt8](repeating:0,count:512*512*4)
                    bytes.withUnsafeMutableBytes { p in
                        let c=CGContext(data:p.baseAddress,width:512,height:512,bitsPerComponent:8,bytesPerRow:2048,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue|CGImageAlphaInfo.premultipliedLast.rawValue)
                        c?.draw(image,in:CGRect(x:0,y:0,width:512,height:512))
                    };return bytes
                }
                let first=pixels(one),second=pixels(ninetyNine),clip=PlayerMotionArt.pose(role:role,frame:f).numberClip
                var changes=0
                for y in 0..<512 {for x in 0..<512 {
                    let p=(y*512+x)*4
                    if first[p..<p+4] != second[p..<p+4] {
                        changes += 1
                        XCTAssertTrue(clip.contains(CGPoint(x:x,y:y)),"Number leaked outside visible back: \(role) frame \(f)")
                    }
                }}
                XCTAssertGreaterThan(changes,40)
            }}
        }
        let teams=["hs-ref-001","kbo-0","kbo-1","npb-0","npb-2","mlb-0","mlb-3"]
        var signatures=Set<Data>()
        let portraits=try teams.map { id in try XCTUnwrap(CreationAvatarRaster.image(a.wearing(teamID:id),number:27,cap:true,mode:.full)) }
        for image in portraits {signatures.insert(try XCTUnwrap(image.pngData()))}
        XCTAssertEqual(signatures.count,teams.count)
        attach(UIGraphicsImageRenderer(size:CGSize(width:1792,height:384),format:format).image { _ in
            for (i,p) in portraits.enumerated() {p.draw(in:CGRect(x:i*256,y:0,width:256,height:384))}
        },"V106-school-pro-portraits")
        for name in ["opponent-pitcher-v52","opponent-batter-v52","catcher-parts"] {
            let columns=name == "opponent-pitcher-v52" ? 4:name == "catcher-parts" ? 2:3
            let style=try XCTUnwrap(GameUniformStyles.find("kbo-0"))
            let pictures=try (0..<columns*2).map { try XCTUnwrap(OpponentMotionArt.image(name,frame:$0,columns:columns,rows:2,kit:style.sleeves,style:style)) }
            attach(UIGraphicsImageRenderer(size:CGSize(width:columns*384,height:768),format:format).image { _ in
                for (i,p) in pictures.enumerated() {p.draw(in:CGRect(x:i%columns*384,y:i/columns*384,width:384,height:384))}
            },"V106-"+name)
        }
        let clubLooks=try ClubIdentity.all.map { club in
            try XCTUnwrap(CreationAvatarRaster.image(a.wearing(teamID:club.id),number:27,cap:true,mode:.full))
        }
        attach(UIGraphicsImageRenderer(size:CGSize(width:2560,height:1152),format:format).image { _ in
            for (i,p) in clubLooks.enumerated() {p.draw(in:CGRect(x:i%10*256,y:i/10*384,width:256,height:384))}
        },"V106-thirty-club-kits")
        let style=try XCTUnwrap(GameUniformStyles.find("kbo-0"))
        var fields=[UIImage]()
        for direction in ["n","ne","nw"] {
            let sheet=try XCTUnwrap(FieldRasterArt.manifest?.kinds["fielder"]?[direction])
            for action in ["ready","gather","release"] {
                let f=try XCTUnwrap(sheet.frames.first {$0.action == action})
                let sample=FieldRasterArt.Sample(frame:f,weight:1,unit:1,mirrored:false,rearFacing:direction == "n")
                fields.append(try XCTUnwrap(FieldRasterArt.image(sample,kit:style.sleeves,skin:0xeac29c,hair:0x3f2b23,number:27,back:true,style:style)))
            }
        }
        attach(UIGraphicsImageRenderer(size:CGSize(width:1152,height:1152),format:format).image { _ in
            for (i,p) in fields.enumerated() {p.draw(in:CGRect(x:i%3*384,y:i/3*384,width:384,height:384))}
        },"V106-inplay-fielders")
        for id in teams {for away in [false,true] {
            let style=try XCTUnwrap(GameUniformStyles.find(id,away:away))
            XCTAssertEqual(style.mark.count,1024)
            XCTAssertFalse(style.mark.allSatisfy {$0 == 0})
        }}
        XCTAssertEqual(try encoder.encode(a),original)
    }

    func testV105FaceReadabilityAndRenderContextRemainReadOnly() throws {
        var a = PlayerAppearance(); a.creationVersion = 1; a.schoolKitID = "hs-ref-001"
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let before = try encoder.encode(a)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 964), format: format).image { _ in
            for hair in 0..<8 {
                a.hairStyle = hair
                for cap in [false, true] {
                    let row = hair / 4 * 2 + (cap ? 1 : 0)
                    CreationAvatarRaster.image(a, cap: cap)?.draw(in: CGRect(x: hair % 4 * 256, y: row * 241, width: 256, height: 241))
                }
            }
        }
        let attachment = XCTAttachment(image: sheet); attachment.name = "V105-eight-hair-cap-face-grid"
        attachment.lifetime = .keepAlways; add(attachment)
        a.hairStyle = 0
        a.opponentUniformTeamID = "kbo-1"
        XCTAssertEqual(try encoder.encode(a), before)
        XCTAssertNotNil(a.opponentUniformStyle)
        XCTAssertEqual(a.opponentUniformStyle?.id, GameUniformStyles.find("kbo-1", away: true)?.id)
        let other = a.wearing(teamID: "kbo-0", away: true)
        XCTAssertEqual(other.opponentUniformStyle?.id, GameUniformStyles.find("kbo-1")?.id)
        XCTAssertEqual(try encoder.encode(other), before)
        for eye in 0..<4 {
            a.eyeShape = eye
            let bare = try XCTUnwrap(CreationAvatarRaster.image(a, cap: false)?.cgImage)
            let capped = try XCTUnwrap(CreationAvatarRaster.image(a, cap: true)?.cgImage)
            let eyeRegion = CGRect(x: 105, y: 130, width: 100, height: 28)
            let bareEyes = try XCTUnwrap(bare.cropping(to: eyeRegion))
            let cappedEyes = try XCTUnwrap(capped.cropping(to: eyeRegion))
            XCTAssertEqual(UIImage(cgImage: bareEyes).pngData(), UIImage(cgImage: cappedEyes).pngData(), "Cap must not paint over the selected eyes")
        }
    }

    func testV98CreationLookDiskReopenAndLegacyPreservation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("look.store")
        var id: UUID!
        try autoreleasepool {
            let db = try CareerStore.makeContainer(url: url), c = db.mainContext
            var value = draft(.batter)
            value.appearance.hairStyle = 7; value.appearance.expression = 5
            value.appearance.eyeShape = 2; value.appearance.browShape = 3
            value.appearance.creationVersion = 1; value.appearance.schoolKitID = value.schoolID
            let player = try CareerStore.create(value, schools: SchoolCatalog.load(), in: c)
            id = player.id; XCTAssertEqual(player.appearance, value.appearance)
            XCTAssertEqual(player.gameDate, "2026-04-01")
        }
        try autoreleasepool {
            let db = try CareerStore.makeContainer(url: url), c = db.mainContext
            let p = try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first { $0.id == id })
            XCTAssertEqual(p.appearance.hairStyle, 7); XCTAssertEqual(p.appearance.expression, 5)
            XCTAssertEqual(p.appearance.eyeIndex, 2); XCTAssertEqual(p.appearance.browIndex, 3)
            XCTAssertEqual(p.appearance.schoolKitID, "hs-ref-001")
            let original = p.lifecycleData
            _ = CreationAvatarRaster.image(p.appearance, number: p.jerseyNumber, mode: .full)
            XCTAssertEqual(p.lifecycleData, original); XCTAssertFalse(c.hasChanges)
        }
        let old = PlayerAppearance(skin: 4, hair: 2, kit: 3, hairStyle: 2, expression: 1)
        let decoded = try JSONDecoder().decode(PlayerAppearance.self,
            from: Data("{\"skin\":4,\"hair\":2,\"kit\":3,\"hairStyle\":2,\"expression\":1}".utf8))
        XCTAssertEqual(old, decoded); XCTAssertNil(decoded.creationVersion)
    }
    func testV98SchoolKitsAndIndependentRasterSelections() throws {
        let schools = try SchoolCatalog.load()
        XCTAssertEqual(SchoolCreationKit.all.count, 50)
        XCTAssertEqual(Set(SchoolCreationKit.all.map(\.id)), Set(schools.map(\.id)))
        var a = PlayerAppearance(); a.creationVersion = 1; a.schoolKitID = "hs-ref-001"
        let base = try XCTUnwrap(CreationAvatarRaster.image(a, cap: false)?.pngData())
        for change in [0, 1, 2, 3] {
            var b = a
            if change == 0 { b.hairStyle = 6 }
            if change == 1 { b.eyeShape = 3 }
            if change == 2 { b.browShape = 3 }
            if change == 3 { b.expression = 3 }
            XCTAssertNotEqual(base, try XCTUnwrap(CreationAvatarRaster.image(b, cap: false)?.pngData()))
        }
        let uniform = try XCTUnwrap(CreationAvatarRaster.image(a, cap: true, mode: .full)?.pngData())
        a.schoolKitID = "hs-ref-002"
        XCTAssertNotEqual(uniform, try XCTUnwrap(CreationAvatarRaster.image(a, cap: true, mode: .full)?.pngData()))
        XCTAssertNotEqual(uniform, try XCTUnwrap(CreationAvatarRaster.image(a, role: .pitcher, cap: true, mode: .full)?.pngData()))
        a.eyeShape = 9; XCTAssertFalse(a.isValid)
    }
    func testV62EdgeObjectsKeep44PointTargetsInsideRoom() {
        for width in [320.0, 375, 390, 430] {
            let size = CGSize(width: width, height: width * 1660 / 948)
            for x in [0.08, 0.13, 0.5, 0.84, 0.94] {
                let p = ManagementPropPlacement(x: x, y: 0.54, width: 0.10, height: 0.06, kind: .roomSign)
                let rect = p.hitRect(in: size)
                XCTAssertGreaterThanOrEqual(rect.width, 44); XCTAssertGreaterThanOrEqual(rect.height, 44)
                XCTAssertGreaterThanOrEqual(rect.minX, 0); XCTAssertLessThanOrEqual(rect.maxX, size.width)
            }
        }
    }
    func testV60PropTargetsRemainSeparateAndAtLeast44Points() {
        let groups = [["clubhouse-game", "clubhouse-training", "clubhouse-career", "clubhouse-player", "clubhouse-rest", "facility-calendar"],
                      ["facility-abilities", "facility-profile", "facility-traits", "facility-records", "facility-positions"],
                      ["facility-observation", "facility-goals", "facility-observation-calendar", "facility-review", "facility-contracts"]]
        for width in [320.0, 375, 390, 430] {
            let height = width * 1660 / 948
            for ids in groups {
                let boxes = ids.map { id -> CGRect in
                    let p = ManagementPropPlacement.at(id), w = max(44, width * p.width), h = max(44, height * p.height)
                    return CGRect(x: width*p.x-w/2, y: height*p.y-h/2, width: w, height: h)
                }
                for i in boxes.indices {
                    XCTAssertGreaterThanOrEqual(boxes[i].width, 44); XCTAssertGreaterThanOrEqual(boxes[i].height, 44)
                    for j in boxes.indices where j > i {
                        let overlap = boxes[i].intersection(boxes[j])
                        XCTAssertTrue(overlap.isNull || overlap.width < 1 || overlap.height < 1, "\(width): \(ids[i])/\(ids[j])")
                    }
                }
            }
        }
    }
    func testV60PixelFontAndBundledLicenseAreAvailable() throws {
        XCTAssertNotNil(ManagementPixelFont.name)
        let data = try XCTUnwrap(NSDataAsset(name: "ManagementPixelLicenseV59")?.data)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("SIL OPEN FONT LICENSE"))
    }

    func testV50SchoolIdentitiesHaveDistinctRegionalNamesAndValidEmblems() throws {
        let schools = try SchoolCatalog.load()
        XCTAssertEqual(Set(schools.map(\.name)).count, 50)
        XCTAssertTrue(schools.allSatisfy { !$0.name.hasSuffix("체육학교") && $0.locality?.isEmpty == false })
        let emblems = try schools.map { try XCTUnwrap($0.emblem) }
        XCTAssertTrue(emblems.allSatisfy(\.isValid))
        XCTAssertEqual(Set(emblems.map(\.pixels)).count, 50)
        XCTAssertGreaterThanOrEqual(Set(emblems.map(\.style)).count, 15)
        XCTAssertGreaterThanOrEqual(Set(emblems.map(\.motif)).count, 25)
        XCTAssertGreaterThanOrEqual(emblems.filter { $0.glyph != nil }.count, 8)
        XCTAssertEqual(schools.first?.emblem?.glyph, "北")
        XCTAssertEqual(schools.first { $0.id == "hs-ref-023" }?.name, "남양주정산고")
        XCTAssertEqual(schools.filter(\.openingWorldChampion).count, 1)
    }

    func testV50ThreeFieldSchoolDecodeKeepsLegacyCompatibilityAndEmblemValidation() throws {
        let legacy = try JSONDecoder().decode(School.self, from: Data(#"{"id":"custom-school","region":"기존 지역","name":"기존 학교"}"#.utf8))
        XCTAssertNil(legacy.emblem)
        XCTAssertEqual(legacy.locationLabel, "기존 지역")
        let sample = try XCTUnwrap(SchoolCatalog.load().first?.emblem)
        let encoded = try JSONEncoder().encode(sample)
        XCTAssertEqual(try JSONDecoder().decode(SchoolEmblem.self, from: encoded), sample)
        XCTAssertFalse(SchoolEmblem(version: 1, style: "seal", motif: "hanzi", symbol: "북", glyph: "北", palette: sample.palette, pixels: ["0"]).isValid)
        XCTAssertFalse(SchoolEmblem(version: 1, style: "seal", motif: "hanzi", symbol: "북", glyph: "北", palette: [0], pixels: sample.pixels).isValid)
        XCTAssertFalse(SchoolEmblem(version: 1, style: "seal", motif: "hanzi", symbol: "북", glyph: "北", palette: sample.palette, pixels: Array(repeating: String(repeating: "z", count: 32), count: 32)).isValid)
    }

    func testV50SelectionQueriesIncludeSpecificLocalityWithoutChangingRegion() throws {
        let schools = try SchoolCatalog.load()
        let matches = SchoolCatalog.filtered(schools, query: "  종로  북악 ", region: "서울")
        XCTAssertEqual(matches.map(\.id), ["hs-ref-001"])
        XCTAssertEqual(matches.first?.name, "서울북악고")
        XCTAssertTrue(SchoolCatalog.filtered(schools, query: "북악", region: "경기").isEmpty)
    }

    func testV49FictionalSchoolsKeepIDsAndLegacyStoredIdentity() throws {
        let schools = try SchoolCatalog.load()
        XCTAssertEqual(Set(schools.map(\.name)).count, 50)
        XCTAssertEqual(schools.filter(\.openingWorldChampion).count, 1)
        XCTAssertTrue(schools.allSatisfy { (1...63).contains($0.crestNumber) })
        XCTAssertEqual(Set(schools.map(\.crestNumber)).count, 50)
        XCTAssertEqual(schools.first?.name, "서울북악고")
        XCTAssertFalse(schools.contains { $0.name == "경기고" })
        let db = try CareerStore.makeContainer(inMemory: true)
        let player = try CareerStore.create(draft(.batter), schools: schools, in: db.mainContext)
        player.schoolName = "경기고"
        try db.mainContext.save()
        let identity = player.id, pitches = player.pitches.map(\.code), date = player.gameDate
        XCTAssertEqual(player.displaySchoolName, "서울북악고")
        XCTAssertEqual(CareerTeamDirectory.name(player.schoolID), player.displaySchoolName)
        XCTAssertEqual(CareerTeamDirectory.name(player.schoolID, schools: schools), player.displaySchoolName)
        XCTAssertEqual(SchoolCatalog.displayName(id: "custom-school", fallback: "기존 사용자 학교"), "기존 사용자 학교")
        XCTAssertEqual(player.schoolName, "경기고")
        XCTAssertEqual(player.id, identity)
        XCTAssertEqual(player.pitches.map(\.code), pitches)
        XCTAssertEqual(player.gameDate, date)
        XCTAssertFalse(db.mainContext.hasChanges)
    }

    func testV49SchoolFiltersRetainOriginalIDsAndRespectRegionAndWhitespace() throws {
        let schools = try SchoolCatalog.load()
        XCTAssertEqual(SchoolCatalog.filtered(schools, query: "  \n ").map(\.id), schools.map(\.id))
        let selected = try XCTUnwrap(schools.first)
        let matches = SchoolCatalog.filtered(schools, query: "  " + selected.region + "  " + selected.name + " ", region: selected.region)
        XCTAssertTrue(matches.contains(selected))
        XCTAssertTrue(matches.allSatisfy { $0.region == selected.region })
        XCTAssertTrue(SchoolCatalog.filtered(schools, query: "no-such-school").isEmpty)
        XCTAssertTrue(SchoolCatalog.filtered(schools, query: selected.name, region: "no-such-region").isEmpty)
    }

    func testV49AbilitySummariesKeepAllPresetAndCustomBudgets() {
        for archetype in PlayerArchetype.allCases {
            var value = draft(archetype.role)
            value.archetype = archetype
            XCTAssertEqual(value.assignedAbilityPoints, value.abilityBudget)
            if value.role == .pitcher { XCTAssertEqual(value.pitchingAbilityPoints, 224) }
            let original = value.initialValues
            value.allocation = PlayerStatAllocation(role: value.role, base: original)
            value.isCustom = true
            XCTAssertEqual(value.initialValues, original)
            value.allocation?.adjust(value.role == .pitcher ? .velocity : .contact, by: -1)
            XCTAssertEqual(value.assignedAbilityPoints, value.abilityBudget - 1)
            XCTAssertEqual(value.initialAllocation.remaining, 1)
            value.allocation?.adjust(.mental, by: 1)
            XCTAssertEqual(value.assignedAbilityPoints, value.abilityBudget)
            XCTAssertTrue(value.initialAllocation.isValid)
        }
    }

    func testV49SaveFailureKeepsOtherCareerAndDraftThenRetryCreatesOnce() throws {
        enum Failure: Error { case saving }
        let schools = try SchoolCatalog.load(), db = try CareerStore.makeContainer(inMemory: true)
        let c = db.mainContext, existing = try CareerStore.create(draft(.pitcher), schools: schools, in: c)
        var value = draft(); value.isCustom = true
        value.allocation = PlayerStatAllocation(role: .batter, base: value.initialValues)
        let original = value.initialValues, appearance = value.appearance
        XCTAssertThrowsError(try CareerStore.create(value, schools: schools, in: c, save: { _ in throw Failure.saving }))
        XCTAssertEqual(value.initialValues, original); XCTAssertEqual(value.appearance, appearance)
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<CareerPlayer>()), 1)
        XCTAssertEqual(try c.fetch(FetchDescriptor<CareerPlayer>()).first?.id, existing.id)
        let created = try CareerStore.create(value, schools: schools, in: c)
        XCTAssertNotEqual(existing.id, created.id)
        XCTAssertThrowsError(try CareerStore.create(value, schools: schools, in: c))
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<CareerPlayer>()), 2)
    }
    private func draft(_ role: PlayerRole = .batter) -> PlayerDraft {
        var value = PlayerDraft()
        value.name = role == .batter ? "김타자" : "이투수"
        value.jerseyNumber = "27"; value.role = role; value.schoolID = "hs-ref-001"
        value.position = .shortstop; value.throwingHand = .left
        value.appearance = PlayerAppearance(skin: 4, hair: 2, kit: 3, hairStyle: 2, expression: 1)
        return value
    }

    #if DEBUG
    func testQARestoreLaunchSelectionRequiresValidExplicitSession() throws {
        let normal = try AppBootstrapView.storeBaseURL(arguments: [], bundleID: "dev.bm.career")
        XCTAssertEqual(normal, SaveArchiveStore.defaultURL())
        let arguments = ["-live-career-performance", "-qa-session", UUID().uuidString]
        let qa = try AppBootstrapView.storeBaseURL(arguments: arguments, bundleID: "dev.bm.career.performanceqa")
        XCTAssertNotEqual(qa, normal)
        XCTAssertEqual(qa, try LiveCareerQA.storeURL(arguments: arguments, bundleID: "dev.bm.career.performanceqa"))
        XCTAssertThrowsError(try AppBootstrapView.storeBaseURL(arguments: arguments, bundleID: "dev.bm.career"))
        XCTAssertThrowsError(try AppBootstrapView.storeBaseURL(arguments: arguments, bundleID: "other.bundle"))
        for invalid in [["-live-career-performance"], ["-live-career-performance", "-qa-session", "../../Career.store"]] {
            XCTAssertThrowsError(try AppBootstrapView.storeBaseURL(arguments: invalid, bundleID: "dev.bm.career.performanceqa"))
        }
    }
    #endif

    func testQARestoreReopenSelectsSessionGenerationAndPreservesOtherStores() throws {
        let directory = try qaRestoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try qaRestoreSeed(directory.appendingPathComponent("default-copy.store"), name: "기본원본")
        let other = try qaRestoreSeed(directory.appendingPathComponent("session-b.store"), name: "세션B")
        let protected = [original, other]
        defer { withExtendedLifetime(protected) {} }
        for session in protected {
            let backup = try SaveArchiveStore.export(container: session.container)
            try session.restore(SaveArchiveStore.prepare(backup, base: session.base))
        }
        let protectedURLs = try protected.flatMap { [$0.base, try SaveArchiveStore.activeURL(base: $0.base)] }
        let before = try qaRestoreDigests(protectedURLs)
        let session = try qaRestoreSeed(directory.appendingPathComponent("session-a.store"), name: "세션A")
        // Compare the old store while its SQLite connection remains open, before close-time checkpointing.
        let originalContainer = session.container
        defer { withExtendedLifetime(originalContainer) {} }
        let source = try qaRestoreSeed(directory.appendingPathComponent("incoming.store"), name: "복원투수", role: .pitcher)
        let player = try XCTUnwrap(source.container.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first)
        let state = try XCTUnwrap(source.container.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first)
        try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: source.container.mainContext)
        let game = try CareerMatchStore.start(player: player, state: state, in: source.container.mainContext)
        try CareerMatchStore.advance(player: player, state: state, record: game, revision: game.revision,
                                     input: .pitch, pitchCode: player.pitches[0].code, in: source.container.mainContext)
        let payload = game.payload, playerID = player.id
        XCTAssertFalse(game.completed)
        let baseBefore = try qaRestoreDigests([session.base])
        let archive = try SaveArchiveStore.export(container: source.container)
        let prepared = try SaveArchiveStore.prepare(archive, base: session.base)
        try session.restore(prepared)
        let reopened = try SaveProtection.open(base: session.base)
        XCTAssertEqual(reopened.base, session.base)
        XCTAssertEqual(reopened.container.configurations.first?.url, prepared.url)
        XCTAssertEqual(try reopened.container.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first?.id, playerID)
        XCTAssertEqual(try reopened.container.mainContext.fetch(FetchDescriptor<CareerMatchRecord>()).first?.payload, payload)
        let originalFiles = baseBefore.filter { !$0.key.hasSuffix(".active-generation") }
        XCTAssertEqual(try qaRestoreDigests([session.base]).filter { !$0.key.hasSuffix(".active-generation") }, originalFiles)
        let after = try qaRestoreDigests(protectedURLs)
        XCTAssertEqual(after, before)
        qaRestoreEvidence("QA restore protects default copy and session B", before: before, after: after)
    }

    func testQARestoreCancelValidationAndCommitFailureKeepSelectionAndBytes() throws {
        let directory = try qaRestoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = try qaRestoreSeed(directory.appendingPathComponent("session-a.store"), name: "세션A")
        let initial = try SaveArchiveStore.export(container: session.container)
        try session.restore(SaveArchiveStore.prepare(initial, base: session.base))
        let active = try SaveArchiveStore.activeURL(base: session.base)
        let before = try qaRestoreDigests([session.base, active])
        let container = session.container, generation = session.generation
        let source = try qaRestoreSeed(directory.appendingPathComponent("incoming.store"), name: "복원원본")
        let archive = try SaveArchiveStore.export(container: source.container)
        let cancelled = try SaveArchiveStore.prepare(archive, base: session.base)
        XCTAssertNotEqual(cancelled.url, active)
        XCTAssertEqual(try qaRestoreDigests([session.base, active]), before, "Preparing without confirmation must not select a generation")
        XCTAssertThrowsError(try SaveArchiveStore.prepare(Data("invalid-backup".utf8), base: session.base))
        let prepared = try SaveArchiveStore.prepare(archive, base: session.base)
        XCTAssertThrowsError(try session.restore(prepared, commit: { url, _ in
            XCTAssertEqual(url, SaveArchiveStore.pointer(session.base))
            throw SaveProtectionError.busy
        }))
        XCTAssertTrue(session.container === container)
        XCTAssertEqual(session.generation, generation)
        XCTAssertEqual(try SaveArchiveStore.activeURL(base: session.base), active)
        let after = try qaRestoreDigests([session.base, active])
        XCTAssertEqual(after, before)
        qaRestoreEvidence("QA cancel and failed commit preserve active files", before: before, after: after)
        try session.restore(prepared)
        XCTAssertEqual(try SaveArchiveStore.activeURL(base: session.base), prepared.url)
    }

    func testQARestoreRejectsOtherSessionCandidatesAcrossAllPreparePaths() async throws {
        let directory = try qaRestoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try qaRestoreSeed(directory.appendingPathComponent("session-a.store"), name: "세션A")
        let second = try qaRestoreSeed(directory.appendingPathComponent("session-b.store"), name: "세션B")
        let before = try qaRestoreDigests([second.base]), container = second.container, generation = second.generation
        let archive = try SaveArchiveStore.export(container: first.container)
        let file = directory.appendingPathComponent("incoming.bmbackup")
        try archive.write(to: file)
        let synchronous = try SaveArchiveStore.prepare(archive, base: first.base)
        let asynchronous = try await SaveArchiveStore.prepareAsync(archive, base: first.base)
        let fromFile = try await SaveArchiveStore.prepareFileAsync(file, base: first.base)
        for prepared in [synchronous, asynchronous, fromFile] {
            XCTAssertEqual(prepared.originBase, first.base)
            XCTAssertEqual(prepared.url, SaveArchiveStore.generationURL(prepared.id, base: second.base),
                           "Both session files share a parent; generation path alone cannot enforce ownership")
            XCTAssertThrowsError(try second.restore(prepared, commit: { _, _ in XCTFail("Cross-session restore reached commit") }))
            XCTAssertTrue(second.container === container)
            XCTAssertEqual(second.generation, generation)
            XCTAssertEqual(try qaRestoreDigests([second.base]), before)
        }
        try first.restore(synchronous)
        XCTAssertEqual(try SaveArchiveStore.activeURL(base: first.base), synchronous.url)
        XCTAssertEqual(try qaRestoreDigests([second.base]), before)
    }

    func testQARestoreInvalidPointerRecoveryStaysInFailedSession() throws {
        let directory = try qaRestoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try qaRestoreSeed(directory.appendingPathComponent("source.store"), name: "복원원본")
        let archive = try SaveArchiveStore.export(container: source.container)
        let base = directory.appendingPathComponent("session-a.store")
        let broken = Data("unreadable-session-original".utf8), invalidPointer = Data("invalid-generation".utf8)
        try broken.write(to: base)
        try invalidPointer.write(to: SaveArchiveStore.pointer(base))
        let other = try qaRestoreSeed(directory.appendingPathComponent("session-b.store"), name: "세션B")
        let before = try qaRestoreDigests([other.base])
        XCTAssertThrowsError(try SaveProtection.open(base: base))
        XCTAssertEqual(try Data(contentsOf: base), broken)
        XCTAssertEqual(try Data(contentsOf: SaveArchiveStore.pointer(base)), invalidPointer)
        let recovery = SaveProtection(container: try CareerStore.makeContainer(inMemory: true), base: base, recoveryOnly: true)
        let cancelled = try SaveArchiveStore.prepare(archive, base: recovery.base)
        try recovery.discard(cancelled)
        XCTAssertEqual(cancelled.state, .discarded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.url.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: SaveArchiveStore.pointer(base)), invalidPointer)
        XCTAssertEqual(try Data(contentsOf: base), broken)
        let prepared = try SaveArchiveStore.prepare(archive, base: recovery.base)
        XCTAssertThrowsError(try recovery.restore(prepared, commit: { _, _ in throw SaveProtectionError.busy }))
        XCTAssertTrue(recovery.recoveryOnly)
        XCTAssertEqual(try Data(contentsOf: SaveArchiveStore.pointer(base)), invalidPointer)
        try recovery.restore(prepared)
        XCTAssertFalse(recovery.recoveryOnly)
        let reopened = try SaveProtection.open(base: base)
        XCTAssertEqual(reopened.base, base)
        XCTAssertEqual(try reopened.container.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first?.name, "복원원본")
        XCTAssertEqual(try Data(contentsOf: base), broken)
        XCTAssertEqual(try qaRestoreDigests([other.base]), before)
        withExtendedLifetime(other) {}
    }

    func testQARestoreOpenSupportsExistingGenerationPointerLayout() throws {
        let directory = try qaRestoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try qaRestoreSeed(directory.appendingPathComponent("Career.store"), name: "옛원본")
        let source = try qaRestoreSeed(directory.appendingPathComponent("source.store"), name: "기존복원")
        let id = UUID(), folder = directory.appendingPathComponent("restored-" + id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = folder.appendingPathComponent("Career.store")
        try SaveArchiveStore.snapshot(from: source.base, to: existing)
        let pointer = original.base.appendingPathExtension("active-generation"), pointerBytes = Data(id.uuidString.utf8)
        try pointerBytes.write(to: pointer)
        let before = try qaRestoreDigests([original.base])
        let reopened = try SaveProtection.open(base: original.base)
        XCTAssertEqual(reopened.container.configurations.first?.url, existing)
        XCTAssertEqual(try reopened.container.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first?.name, "기존복원")
        XCTAssertEqual(try qaRestoreDigests([original.base]), before)
        withExtendedLifetime(original) {}
    }

    private func qaRestoreDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("qa-restore-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func qaRestoreSeed(_ base: URL, name: String, role: PlayerRole = .batter) throws -> SaveProtection {
        let session = try SaveProtection.open(base: base)
        var value = draft(role); value.name = name
        _ = try CareerStore.create(value, schools: SchoolCatalog.load(), in: session.container.mainContext)
        return session
    }

    private func qaRestoreDigests(_ stores: [URL]) throws -> [String: String] {
        var result = [String: String]()
        for store in stores {
            let files = [store, SaveArchiveStore.pointer(store), store.appendingPathExtension("v15-ready"),
                         URL(fileURLWithPath: store.path + "-wal"), URL(fileURLWithPath: store.path + "-shm")]
            for file in files {
                result[file.path] = FileManager.default.fileExists(atPath: file.path)
                    ? SaveArchiveStore.hash(try Data(contentsOf: file)) : "missing"
            }
        }
        return result
    }

    private func qaRestoreEvidence(_ name: String, before: [String: String], after: [String: String]) {
        let proof = ["before": before, "after": after]
        if let data = try? JSONSerialization.data(withJSONObject: proof, options: [.prettyPrinted, .sortedKeys]) {
            let attachment = XCTAttachment(string: String(decoding: data, as: UTF8.self))
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    func testV44ArchiveRoundTripKeepsBothPendingRecordsReportsAndOneReward() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let base=dir.appendingPathComponent("original.store")
        let db=try CareerStore.makeContainer(url:base), c=db.mainContext
        let batter=try CareerStore.create(draft(.batter),schools:SchoolCatalog.load(),in:c)
        let pitcher=try CareerStore.create(draft(.pitcher),schools:SchoolCatalog.load(),in:c)
        let states=try c.fetch(FetchDescriptor<CareerCalendarState>())
        let bs=try XCTUnwrap(states.first {$0.playerID == batter.id}), ps=try XCTUnwrap(states.first {$0.playerID == pitcher.id})
        let training=try CareerTrainingStore.start(player:batter,state:bs,in:c)
        for _ in 0..<2 {let round=try training.snapshot(),target=round.targets[round.scores.count]
            try CareerTrainingStore.attempt(player:batter,state:bs,record:training,revision:training.revision,input:TrainingInput(x:target.x,y:target.y,timing:MatchDelivery.contactPhase),in:c)}
        try CalendarProgression.rest(player:pitcher,state:ps,revision:ps.revision,in:c)
        let game=try CareerMatchStore.start(player:pitcher,state:ps,in:c)
        try CareerMatchStore.advance(player:pitcher,state:ps,record:game,revision:game.revision,input:.pitch,pitchCode:pitcher.pitches[0].code,in:c)
        if try c.fetchCount(FetchDescriptor<CareerScoutingReport>()) == 0 {
            c.insert(try CareerScoutingReport(ScoutingObservationStore.currentObservation(player:batter,calendar:bs,in:c))); try c.save()
        }
        let reports=try c.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload)
        XCTAssertFalse(reports.isEmpty)
        let originalTraining=training.payload,originalGame=game.payload
        let archive=try SaveArchiveStore.export(container:db)
        XCTAssertEqual(training.payload,originalTraining);XCTAssertEqual(game.payload,originalGame)
        let candidate=try SaveArchiveStore.prepare(archive,base:base)
        let session=SaveProtection(container:db,base:base)
        enum Failure:Error {case write}
        XCTAssertThrowsError(try session.restore(candidate,commit:{_,_ in throw Failure.write}))
        XCTAssertTrue(session.container === db);XCTAssertEqual(try SaveArchiveStore.activeURL(base:base),base)
        try session.restore(candidate)
        XCTAssertEqual(try SaveArchiveStore.activeURL(base:base),candidate.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath:base.path))
        let rc=try XCTUnwrap(candidate.container).mainContext
        XCTAssertEqual(try rc.fetch(FetchDescriptor<CareerTrainingRecord>()).first?.payload,originalTraining)
        XCTAssertEqual(try rc.fetch(FetchDescriptor<CareerMatchRecord>()).first?.payload,originalGame)
        XCTAssertEqual(try rc.fetch(FetchDescriptor<CareerScoutingReport>()).map(\.payload),reports)
        let restored=try XCTUnwrap(rc.fetch(FetchDescriptor<CareerPlayer>()).first {$0.id == pitcher.id})
        let state=try XCTUnwrap(rc.fetch(FetchDescriptor<CareerCalendarState>()).first {$0.playerID == pitcher.id})
        let row=try CareerMatchStore.start(player:restored,state:state,in:rc)
        try CareerMatchStore.advance(player:restored,state:state,record:row,revision:row.revision,input:.automatic,in:rc)
        let result=row.payload,fatigue=restored.fatigue
        XCTAssertThrowsError(try CareerMatchStore.advance(player:restored,state:state,record:row,revision:row.revision,input:.automatic,in:rc))
        XCTAssertEqual(row.payload,result);XCTAssertEqual(restored.fatigue,fatigue)
    }
    func testV44RecoveryFromUnreadableOriginalKeepsOriginalBytesAndReopensGeneration() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let source=try CareerStore.makeContainer(url:dir.appendingPathComponent("source.store"))
        let player=try CareerStore.create(draft(),schools:SchoolCatalog.load(),in:source.mainContext)
        let archive=try SaveArchiveStore.export(container:source)
        let base=dir.appendingPathComponent("broken.store"),broken=Data("broken-original".utf8)
        try broken.write(to:base)
        let candidate=try SaveArchiveStore.prepare(archive,base:base)
        let session=SaveProtection(container:try CareerStore.makeContainer(inMemory:true),base:base,recoveryOnly:true)
        try session.restore(candidate)
        XCTAssertEqual(try Data(contentsOf:base),broken)
        let reopened=try CareerStore.makeContainer(url:SaveArchiveStore.activeURL(base:base))
        XCTAssertEqual(try reopened.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first?.id,player.id)
    }

    func testV44CorruptAndUnsupportedArchiveNeverSelectOrEditOriginal() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let base=dir.appendingPathComponent("original.store"),db=try CareerStore.makeContainer(url:dir.appendingPathComponent("original.store"))
        let p=try CareerStore.create(draft(),schools:SchoolCatalog.load(),in:db.mainContext)
        let bytes=try SaveArchiveStore.export(container:db),a=try JSONDecoder().decode(CareerSaveArchive.self,from:bytes)
        for bad in [CareerSaveArchive(format:99,schema:15,created:a.created,digest:a.digest,database:a.database),CareerSaveArchive(format:1,schema:15,created:a.created,digest:"bad",database:a.database),CareerSaveArchive(format:1,schema:15,created:a.created,digest:SaveArchiveStore.hash(Data("not sqlite".utf8)),database:Data("not sqlite".utf8))] {
            XCTAssertThrowsError(try SaveArchiveStore.prepare(JSONEncoder().encode(bad),base:base))
            XCTAssertEqual(try SaveArchiveStore.activeURL(base:base),base)
            XCTAssertEqual(p.name,"김타자");XCTAssertFalse(db.mainContext.hasChanges)
        }
        p.name="unsaved"
        XCTAssertThrowsError(try SaveArchiveStore.export(container:db))
        db.mainContext.rollback()
    }

    func testBundledSchoolsRetainFiftyUniqueIDs() throws {
        let schools = try SchoolCatalog.load()
        XCTAssertEqual(schools.count, 50)
        XCTAssertEqual(schools.first?.id, "hs-ref-001")
        XCTAssertFalse(schools.contains(where: { $0.name == "부천고" || $0.name == "화순고" }))
    }

    func testInvalidDraftsNeverInsert() throws {
        let schools = try SchoolCatalog.load()
        let container = try CareerStore.makeContainer(inMemory: true)
        for invalid in ["", "   ", "1234567890123", "이름\n다음"] {
            var value = draft(); value.name = invalid
            XCTAssertThrowsError(try CareerStore.create(value, schools: schools, in: container.mainContext))
        }
        for invalid in ["-1", "100", "1.0", "A", ""] {
            var value = draft(); value.jerseyNumber = invalid
            XCTAssertThrowsError(try CareerStore.create(value, schools: schools, in: container.mainContext))
        }
        var invalid = draft(); invalid.schoolID = "unknown"
        XCTAssertThrowsError(try CareerStore.create(invalid, schools: schools, in: container.mainContext))
        invalid = draft(); invalid.appearance.skin = 6
        XCTAssertThrowsError(try CareerStore.create(invalid, schools: schools, in: container.mainContext))
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<CareerPlayer>()), 0)
    }

    func testRoleIsolationAndDuplicateRejection() throws {
        let schools = try SchoolCatalog.load()
        let container = try CareerStore.makeContainer(inMemory: true)
        let context = container.mainContext
        let batter = try CareerStore.create(draft(), schools: schools, in: context)
        let pitcher = try CareerStore.create(draft(.pitcher), schools: schools, in: context)
        XCTAssertNotEqual(batter.id, pitcher.id)
        XCTAssertEqual(batter.positionRaw, "SS")
        XCTAssertEqual(pitcher.throwingHandRaw, "left")
        XCTAssertTrue(batter.pitches.isEmpty)
        XCTAssertEqual(pitcher.pitches.count, 4)
        XCTAssertEqual(Set(pitcher.pitches.map(\.code)).count, 4)
        XCTAssertThrowsError(try CareerStore.create(draft(), schools: schools, in: context))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerPlayer>()), 2)
        XCTAssertFalse(context.hasChanges)
    }

    func testDiskSaveReopensWithIdentityAppearanceAndMastery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.store")
        let schools = try SchoolCatalog.load()
        let id: UUID = try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url)
            let saved = try CareerStore.create(draft(.pitcher), schools: schools, in: container.mainContext)
            return saved.id
        }
        let reopened = try CareerStore.makeContainer(url: url)
        let players = try reopened.mainContext.fetch(FetchDescriptor<CareerPlayer>())
        let player = try XCTUnwrap(players.first)
        XCTAssertEqual(players.count, 1)
        XCTAssertEqual(player.id, id)
        XCTAssertEqual(player.name, "이투수")
        XCTAssertEqual(player.jerseyNumber, 27)
        XCTAssertEqual(player.schoolID, "hs-ref-001")
        XCTAssertEqual(player.schoolName, schools.first { $0.id == "hs-ref-001" }?.name)
        XCTAssertEqual(player.appearance, draft(.pitcher).appearance)
        XCTAssertEqual(player.throwingHandRaw, "left")
        XCTAssertEqual(player.startAge, 16)
        XCTAssertEqual(player.gameDate, "2026-04-01")
        XCTAssertEqual(player.fatigue, 52)
        XCTAssertEqual(player.pitches.sorted { $0.order < $1.order }.map(\.mastery), [62,55,42,35])
        XCTAssertFalse(reopened.mainContext.autosaveEnabled)
    }
}

// Preserve explicit demo fixtures for old training/match regression and migration tests.
@MainActor enum LegacyPlayerFixture {
    static func create(_ draft: PlayerDraft, schools: [School], in context: ModelContext) throws -> CareerPlayer {
        let player = CareerPlayer(draft: draft, school: try XCTUnwrap(schools.first { $0.id == draft.schoolID }))
        context.insert(player)
        context.insert(CareerCalendarState(player: player, schools: schools, legacySave: false))
        try context.save()
        if context.container.schema.entities.contains(where: { $0.name == "PlayerPositions" }) {
            try PlayerPositionStore.addMissing(in: context)
        }
        return player
    }
}

extension CareerStoreTests {
    func testV31RealV1AndV14FilesMigrateKeepingIdentityMasteryAndPendingBytes() throws {
        for old in [CareerSchemaV1.self as any VersionedSchema.Type,CareerSchemaV12.self,CareerSchemaV14.self] {
            let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            defer {try? FileManager.default.removeItem(at:folder)}
            let url=folder.appendingPathComponent("old.store"),schools=try SchoolCatalog.load()
            let original=try autoreleasepool { () throws -> (UUID,Data?,Data?) in
                let schema=Schema(versionedSchema:old),db=try ModelContainer(for:schema,configurations:[ModelConfiguration("Career",schema:schema,url:url,cloudKitDatabase:.none)])
                db.mainContext.autosaveEnabled=false
                let historical=CareerSchemaV1.Player(draft:draft(.pitcher),school:schools[0])
                historical.contact=68.1234;historical.pitches[0].mastery=84.25
                db.mainContext.insert(historical)
                var trainingBytes:Data?,matchBytes:Data?
                if old.versionIdentifier != CareerSchemaV1.versionIdentifier {
                    // Construct dependent records with an uninserted player of the same identity.
                    let projection=CareerPlayer(draft:draft(.pitcher),school:schools[0]);projection.id=historical.id
                    let state=CareerCalendarState(player:projection,schools:schools,legacySave:false)
                    db.mainContext.insert(state)
                    let memory=try CareerStore.makeContainer(inMemory:true),c=memory.mainContext
                    let source=try LegacyPlayerFixture.create(draft(.pitcher),schools:schools,in:c)
                    let sourceState=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
                    let row=try CareerTrainingStore.start(player:source,state:sourceState,pitchCode:"four-seam",in:c)
                    try CareerTrainingStore.attempt(player:source,state:sourceState,record:row,revision:row.revision,input:TrainingInput(release:0.68),in:c)
                    let bytes=String(decoding:row.payload,as:UTF8.self).replacingOccurrences(of:source.id.uuidString,with:historical.id.uuidString)
                    let training=try JSONDecoder().decode(CareerTraining.self,from:Data(bytes.utf8))
                    let copy=try CareerTrainingRecord(training);copy.revision=3;db.mainContext.insert(copy);trainingBytes=copy.payload
                    let fixture=try XCTUnwrap(state.fixtures(for:projection,year:2026).first)
                    var match=CareerMatch(random:42,isHome:true,role:"pitcher",appearance:true,contact:65,power:75,discipline:60,mastery:["four-seam":72])
                    try match.advance(.automatic)
                    let saved=try CareerMatchRecord(player:projection,fixture:fixture,match:match)
                    saved.completed=true;saved.revision=17;db.mainContext.insert(saved);matchBytes=saved.payload
                }
                try db.mainContext.save();return (historical.id,trainingBytes,matchBytes)
            }
            let db=try CareerStore.makeContainer(url:url),c=db.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first)
            XCTAssertEqual(p.id,original.0);XCTAssertEqual(p.contact,68.1234);XCTAssertEqual(p.pitches.first {$0.order == 0}?.mastery,84.25)
            XCTAssertNil(p.lifecycleData);XCTAssertEqual(try c.fetchCount(FetchDescriptor<ActiveCareerSlot>()),1)
            if let bytes=original.1 {let training=try XCTUnwrap(c.fetch(FetchDescriptor<CareerTrainingRecord>()).first);XCTAssertEqual(training.payload,bytes);XCTAssertEqual(training.revision,3);XCTAssertEqual(try training.snapshot().scores.count,1)}
            if let bytes=original.2 {XCTAssertEqual(try c.fetch(FetchDescriptor<CareerMatchRecord>()).first?.payload,bytes)}
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:folder.path).contains {$0.hasPrefix("before-v15-")})
        }
    }
}


extension CareerStoreTests {
    func testV56LargeArchiveSynchronousBaseline() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("large.store"),db=try CareerStore.makeContainer(url:url)
        _ = try CareerStore.create(draft(),schools:SchoolCatalog.load(),in:db.mainContext)
        var sqlite:OpaquePointer?;defer {sqlite3_close(sqlite)}
        XCTAssertEqual(sqlite3_open(url.path,&sqlite),SQLITE_OK)
        let bytes=SaveArchiveStore.maximumBytes-512*1024
        XCTAssertEqual(sqlite3_exec(sqlite,"CREATE TABLE BM_QA_PADDING (payload BLOB); INSERT INTO BM_QA_PADDING VALUES (zeroblob(\(bytes)));",nil,nil,nil),SQLITE_OK)
        let start=ProcessInfo.processInfo.systemUptime
        let data=try SaveArchiveStore.export(container:db),exported=ProcessInfo.processInfo.systemUptime
        let archive=try JSONDecoder().decode(CareerSaveArchive.self,from:data)
        let candidate=try SaveArchiveStore.prepare(data,base:url),finished=ProcessInfo.processInfo.systemUptime
        XCTAssertLessThanOrEqual(archive.database.count,SaveArchiveStore.maximumBytes)
        XCTAssertGreaterThan(archive.database.count,63*1024*1024);XCTAssertEqual(candidate.players.count,1)
        print("V56_BASELINE dbBytes=\(archive.database.count) archiveBytes=\(data.count) exportMs=\((exported-start)*1000) decodeAndPrepareMs=\((finished-exported)*1000)")
    }
}

extension CareerStoreTests {
    func testV56RejectsSlotAndAbilityCorruptionBeforeSwitchAndRevalidatesPreview() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let base=dir.appendingPathComponent("original.store"),db=try CareerStore.makeContainer(url:base),c=db.mainContext
        let p=try CareerStore.create(draft(),schools:SchoolCatalog.load(),in:c)
        let archive=try SaveArchiveStore.export(container:db),session=SaveProtection(container:db,base:base)
        let prepared=try SaveArchiveStore.prepare(archive,base:base),pc=try XCTUnwrap(prepared.container).mainContext
        let slot=try XCTUnwrap(pc.fetch(FetchDescriptor<ActiveCareerSlot>()).first);slot.roleRaw="pitcher";try pc.save()
        XCTAssertThrowsError(try session.restore(prepared));XCTAssertTrue(session.container === db)
        XCTAssertEqual(try SaveArchiveStore.activeURL(base:base),base)
        let sourceSlot=try XCTUnwrap(c.fetch(FetchDescriptor<ActiveCareerSlot>()).first);c.delete(sourceSlot);try c.save()
        XCTAssertThrowsError(try SaveArchiveStore.prepare(SaveArchiveStore.export(container:db),base:base))
        c.insert(ActiveCareerSlot(role:p.role,playerID:p.id));try c.save()
        let abilities=try XCTUnwrap(PlayerAbilityStore.profile(playerID:p.id,in:c));abilities.mental=101;try c.save()
        XCTAssertThrowsError(try SaveArchiveStore.prepare(SaveArchiveStore.export(container:db),base:base))
        XCTAssertEqual(p.gameDate,"2026-04-01");XCTAssertEqual(try SaveArchiveStore.activeURL(base:base),base)
    }
    func testV56RecoveryCommitFailureRetryAndDuplicateRestoreIsNoOp() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let db=try CareerStore.makeContainer(url:dir.appendingPathComponent("source.store"))
        _ = try CareerStore.create(draft(),schools:SchoolCatalog.load(),in:db.mainContext)
        let base=dir.appendingPathComponent("broken.store"),bytes=Data("unreadable-original".utf8);try bytes.write(to:base)
        let prepared=try SaveArchiveStore.prepare(SaveArchiveStore.export(container:db),base:base)
        let fallback=try CareerStore.makeContainer(inMemory:true),session=SaveProtection(container:fallback,base:base,recoveryOnly:true)
        XCTAssertThrowsError(try session.restore(prepared,commit:{_,_ in throw SaveProtectionError.busy}))
        XCTAssertTrue(session.recoveryOnly);XCTAssertTrue(session.container === fallback)
        try session.restore(prepared);let generation=session.generation
        XCTAssertFalse(session.recoveryOnly);XCTAssertTrue(session.container === prepared.container)
        try session.restore(prepared,commit:{_,_ in XCTFail("duplicate pointer commit")})
        XCTAssertEqual(session.generation,generation);XCTAssertEqual(try Data(contentsOf:base),bytes)
    }
    func testV56BackgroundArchiveNearLimitAndImportFailureKeepOriginal() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("large.store"),db=try CareerStore.makeContainer(url:url)
        _ = try CareerStore.create(draft(.pitcher),schools:SchoolCatalog.load(),in:db.mainContext)
        var sqlite:OpaquePointer?;defer {sqlite3_close(sqlite)}
        XCTAssertEqual(sqlite3_open(url.path,&sqlite),SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(sqlite,"CREATE TABLE BM_QA_PADDING (payload BLOB); INSERT INTO BM_QA_PADDING VALUES (zeroblob(\(SaveArchiveStore.maximumBytes-512*1024)));",nil,nil,nil),SQLITE_OK)
        var ticks=0
        let ticker=Task { @MainActor in while !Task.isCancelled {ticks += 1;try? await Task.sleep(for:.milliseconds(10))} }
        defer {ticker.cancel()}
        let start=ProcessInfo.processInfo.systemUptime,data=try await SaveArchiveStore.exportAsync(container:db)
        let archive=try JSONDecoder().decode(CareerSaveArchive.self,from:data)
        XCTAssertGreaterThan(archive.database.count,63*1024*1024);XCTAssertLessThanOrEqual(archive.database.count,SaveArchiveStore.maximumBytes)
        let file=dir.appendingPathComponent("roundtrip.bmbackup");try data.write(to:file)
        let prepared=try await SaveArchiveStore.prepareFileAsync(file,base:url)
        XCTAssertEqual(prepared.players.count,1);XCTAssertGreaterThan(ticks,1)
        let session=SaveProtection(container:db,base:url)
        try session.restore(prepared);XCTAssertFalse(session.recoveryOnly)
        let broken=dir.appendingPathComponent("bad.bmbackup");try Data("broken".utf8).write(to:broken)
        do {_ = try await SaveArchiveStore.prepareFileAsync(broken,base:url);XCTFail("invalid file accepted")} catch {}
        XCTAssertTrue(session.container === prepared.container)
        let oversized=dir.appendingPathComponent("oversized.bmbackup");_ = FileManager.default.createFile(atPath:oversized.path,contents:nil)
        let handle=try FileHandle(forWritingTo:oversized);try handle.truncate(atOffset:UInt64(SaveArchiveStore.maximumBytes*2+1));try handle.close()
        do {_ = try await SaveArchiveStore.prepareFileAsync(oversized,base:url);XCTFail("oversized input accepted")} catch {}
        print("V56_ASYNC dbBytes=\(archive.database.count) archiveBytes=\(data.count) elapsedMs=\((ProcessInfo.processInfo.systemUptime-start)*1000) mainActorTicks=\(ticks)")
    }
    private func v56StoredColumnDigests(_ url:URL) throws -> [String:[String:[String:String]]] {
        var db:OpaquePointer?,query:OpaquePointer?;defer {sqlite3_finalize(query);sqlite3_close(db)}
        guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK else {throw SaveProtectionError.invalid}
        var tables:[String]=[]
        guard sqlite3_prepare_v2(db,"SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'Z%'",-1,&query,nil)==SQLITE_OK else {throw SaveProtectionError.invalid}
        while sqlite3_step(query)==SQLITE_ROW {if let t=sqlite3_column_text(query,0) {tables.append(String(cString:t))}}
        sqlite3_finalize(query);query=nil
        var result:[String:[String:[String:String]]]=[:]
        for table in tables {
            let name=table.replacingOccurrences(of:"\"",with:"\"\"")
            guard sqlite3_prepare_v2(db,"PRAGMA table_info(\"\(name)\")",-1,&query,nil)==SQLITE_OK else {throw SaveProtectionError.invalid}
            var columns:[String]=[]
            while sqlite3_step(query)==SQLITE_ROW {if let text=sqlite3_column_text(query,1) {columns.append(String(cString:text))}}
            sqlite3_finalize(query);query=nil
            guard columns.contains("Z_PK") else {continue}
            // Z_OPT is Core Data's optimistic-lock counter, not saved gameplay data.
            columns=columns.filter {$0 != "Z_OPT"}.sorted()
            let expressions=columns.map {"quote(\""+$0.replacingOccurrences(of:"\"",with:"\"\"")+"\")"}.joined(separator:",")
            guard sqlite3_prepare_v2(db,"SELECT Z_PK,"+expressions+" FROM \"\(name)\"",-1,&query,nil)==SQLITE_OK else {throw SaveProtectionError.invalid}
            var rows:[String:[String:String]]=[:]
            while sqlite3_step(query)==SQLITE_ROW {
                var values:[String:String]=[:]
                for (index,column) in columns.enumerated() {
                    guard let text=sqlite3_column_text(query,Int32(index+1)) else {throw SaveProtectionError.invalid}
                    values[column]=SaveArchiveStore.hash(Data(String(cString:text).utf8))
                }
                rows[String(sqlite3_column_int64(query,0))]=values
            }
            sqlite3_finalize(query);query=nil;result[table]=rows
        }
        return result
    }
    func testV56ExistingSavedCopiesReopenKeepingOriginalPayloadsAndFrozenReports() throws {
        let source=FileManager.default.temporaryDirectory.appendingPathComponent("v56-existing-copies")
        guard FileManager.default.fileExists(atPath:source.path) else {throw XCTSkip("Explicit existing-copy input not provided")}
        for name in ["normal","qa"] {
            let input=source.appendingPathComponent(name+".store"),original=try Data(contentsOf:input)
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
            let url=dir.appendingPathComponent("working.store");try SaveArchiveStore.snapshot(from:input,to:url)
            let before=try v56StoredColumnDigests(url)
            try autoreleasepool {let db=try CareerStore.makeContainer(url:url);_ = try SaveArchiveStore.validate(db)}
            let first=try v56StoredColumnDigests(url)
            for (table,rows) in before {for (key,columns) in rows {for (column,hash) in columns {
                XCTAssertEqual(first[table]?[key]?[column],hash,"original stored field changed: \(table).\(column) row \(key)")
            }}}
            try autoreleasepool {let db=try CareerStore.makeContainer(url:url);_ = try SaveArchiveStore.validate(db)}
            XCTAssertEqual(try v56StoredColumnDigests(url),first);XCTAssertEqual(try Data(contentsOf:input),original)
            print("V56_EXISTING_COPY kind=\(name) recordTables=\(before.count) preserved=true")
        }
    }
}

extension CareerStoreTests {
    func testV156DiscardPendingCandidatePreservesDefaultAndOtherSessionBytes() throws {
        let directory=try qaRestoreDirectory()
        defer {try? FileManager.default.removeItem(at:directory)}
        let original=try qaRestoreSeed(directory.appendingPathComponent("default-copy.store"),name:"기본원본")
        let other=try qaRestoreSeed(directory.appendingPathComponent("session-b.store"),name:"보호B",role:.pitcher)
        let session=try qaRestoreSeed(directory.appendingPathComponent("session-a.store"),name:"세션A")
        let protected=[original,other]
        let originalContainers=(protected+[session]).map(\.container)
        defer {withExtendedLifetime(originalContainers) {}}
        for store in protected {
            try store.restore(SaveArchiveStore.prepare(SaveArchiveStore.export(container:store.container),base:store.base))
        }
        let protectedURLs=try protected.flatMap {[$0.base,try SaveArchiveStore.activeURL(base:$0.base)]}+[session.base]
        let before=try qaRestoreDigests(protectedURLs)
        let container=session.container,generation=session.generation
        let prepared=try SaveArchiveStore.prepare(SaveArchiveStore.export(container:session.container),base:session.base)
        let candidateDirectory=prepared.url.deletingLastPathComponent()
        XCTAssertEqual(prepared.state,.pending)
        XCTAssertNotNil(prepared.container)
        XCTAssertTrue(FileManager.default.fileExists(atPath:candidateDirectory.path))
        try session.discard(prepared)
        XCTAssertEqual(prepared.state,.discarded)
        XCTAssertNil(prepared.container,"The candidate must release its owned container before deleting its directory")
        XCTAssertFalse(FileManager.default.fileExists(atPath:candidateDirectory.path))
        XCTAssertTrue(session.container === container)
        XCTAssertEqual(session.generation,generation)
        XCTAssertEqual(try SaveArchiveStore.activeURL(base:session.base),session.base)
        let after=try qaRestoreDigests(protectedURLs)
        XCTAssertEqual(after,before)
        qaRestoreEvidence("V156 discard preserves temporary default copy and session B DB WAL SHM pointers",before:before,after:after)
    }

    func testV156DiscardedCandidateCannotRestoreAndDiscardIsIdempotent() throws {
        let directory=try qaRestoreDirectory()
        defer {try? FileManager.default.removeItem(at:directory)}
        let session=try qaRestoreSeed(directory.appendingPathComponent("session.store"),name:"기존선수")
        let container=session.container,generation=session.generation
        let before=try qaRestoreDigests([session.base])
        let prepared=try SaveArchiveStore.prepare(SaveArchiveStore.export(container:container),base:session.base)
        try session.discard(prepared)
        try session.discard(prepared)
        XCTAssertEqual(prepared.state,.discarded)
        XCTAssertNil(prepared.container)
        XCTAssertFalse(FileManager.default.fileExists(atPath:prepared.url.deletingLastPathComponent().path))
        XCTAssertThrowsError(try session.restore(prepared,commit:{_,_ in XCTFail("Discarded candidate reached pointer commit")}))
        XCTAssertTrue(session.container === container)
        XCTAssertEqual(session.generation,generation)
        XCTAssertEqual(try qaRestoreDigests([session.base]),before)
        let reopened=try SaveProtection.open(base:session.base)
        XCTAssertEqual(try reopened.container.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first?.name,"기존선수")
        withExtendedLifetime(container) {}
    }

    func testV156FailedDiscardKeepsOriginalAndRetriesOnlyOwnedCandidate() throws {
        let directory=try qaRestoreDirectory()
        defer {try? FileManager.default.removeItem(at:directory)}
        let session=try qaRestoreSeed(directory.appendingPathComponent("session.store"),name:"기존선수")
        let original=session.container,generation=session.generation
        defer {withExtendedLifetime(original) {}}
        let prepared=try SaveArchiveStore.prepare(SaveArchiveStore.export(container:original),base:session.base)
        let candidateDirectory=prepared.url.deletingLastPathComponent()
        let before=try qaRestoreDigests([session.base])
        var removalAttempts=0
        XCTAssertThrowsError(try session.discard(prepared,remove:{url in
            removalAttempts += 1
            XCTAssertEqual(url,candidateDirectory)
            XCTAssertEqual(prepared.state,.discarded)
            XCTAssertNil(prepared.container,"Release the owned container even when file deletion fails")
            throw SaveProtectionError.busy
        }))
        XCTAssertEqual(removalAttempts,1)
        XCTAssertEqual(prepared.state,.discarded)
        XCTAssertNil(prepared.container)
        XCTAssertTrue(FileManager.default.fileExists(atPath:candidateDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:prepared.url.path))
        XCTAssertThrowsError(try session.restore(prepared,commit:{_,_ in XCTFail("Failed cleanup candidate reached restore commit")}))
        XCTAssertTrue(session.container === original)
        XCTAssertEqual(session.generation,generation)
        XCTAssertEqual(try SaveArchiveStore.activeURL(base:session.base),session.base)
        XCTAssertEqual(try qaRestoreDigests([session.base]),before)
        try session.discard(prepared)
        XCTAssertFalse(FileManager.default.fileExists(atPath:candidateDirectory.path))
        XCTAssertEqual(prepared.state,.discarded)
        XCTAssertNil(prepared.container)
        try session.discard(prepared,remove:{_ in XCTFail("Already removed candidate retried file deletion")})
        XCTAssertTrue(session.container === original)
        XCTAssertEqual(session.generation,generation)
        let after=try qaRestoreDigests([session.base])
        XCTAssertEqual(after,before)
        qaRestoreEvidence("V156 failed discard retry preserves original DB WAL SHM pointer",before:before,after:after)
    }

    func testV156DiscardPreservesCommittedCurrentAndPreviousGenerations() throws {
        let directory=try qaRestoreDirectory()
        defer {try? FileManager.default.removeItem(at:directory)}
        let session=try qaRestoreSeed(directory.appendingPathComponent("session.store"),name:"최초원본")
        let originalContainer=session.container
        defer {withExtendedLifetime(originalContainer) {}}
        let firstSource=try qaRestoreSeed(directory.appendingPathComponent("first-source.store"),name:"첫복원")
        let secondSource=try qaRestoreSeed(directory.appendingPathComponent("second-source.store"),name:"다음복원",role:.pitcher)
        let first=try SaveArchiveStore.prepare(SaveArchiveStore.export(container:firstSource.container),base:session.base)
        try session.restore(first)
        XCTAssertEqual(first.state,.committed)
        let second=try SaveArchiveStore.prepare(SaveArchiveStore.export(container:secondSource.container),base:session.base)
        try session.restore(second)
        XCTAssertEqual(second.state,.committed)
        XCTAssertEqual(try SaveArchiveStore.activeURL(base:session.base),second.url)
        let protectedURLs=[session.base,first.url,second.url]
        let before=try qaRestoreDigests(protectedURLs),generation=session.generation
        try session.discard(first)
        try session.discard(second)
        XCTAssertEqual(first.state,.committed)
        XCTAssertEqual(second.state,.committed)
        XCTAssertNotNil(first.container)
        XCTAssertNotNil(second.container)
        XCTAssertTrue(FileManager.default.fileExists(atPath:first.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:second.url.path))
        XCTAssertTrue(session.container === second.container)
        XCTAssertEqual(session.generation,generation)
        let after=try qaRestoreDigests(protectedURLs)
        XCTAssertEqual(after,before)
        qaRestoreEvidence("V156 discard preserves current and previous committed generations",before:before,after:after)
        let reopened=try SaveProtection.open(base:session.base)
        XCTAssertEqual(try reopened.container.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first?.name,"다음복원")
        let previous=try CareerStore.makeContainer(url:first.url)
        XCTAssertEqual(try previous.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first?.name,"첫복원")
    }

    func testV156DiscardRejectsForeignAndForgedCandidatesWithoutTouchingPaths() throws {
        let directory=try qaRestoreDirectory()
        defer {try? FileManager.default.removeItem(at:directory)}
        let first=try qaRestoreSeed(directory.appendingPathComponent("session-a.store"),name:"세션A")
        let second=try qaRestoreSeed(directory.appendingPathComponent("session-b.store"),name:"세션B",role:.pitcher)
        let prepared=try SaveArchiveStore.prepare(SaveArchiveStore.export(container:first.container),base:first.base)
        let protectedURLs=[first.base,second.base,prepared.url]
        let before=try qaRestoreDigests(protectedURLs)
        let original=first.container,other=second.container,otherGeneration=second.generation
        XCTAssertEqual(prepared.url,SaveArchiveStore.generationURL(prepared.id,base:second.base),
                       "Sibling session files share generation paths; ownership needs originBase too")
        XCTAssertThrowsError(try second.discard(prepared))
        XCTAssertThrowsError(try second.restore(prepared,commit:{_,_ in XCTFail("Foreign candidate reached pointer commit")}))
        let candidate=try XCTUnwrap(prepared.container)
        let wrongID=PreparedSave(id:UUID(),url:prepared.url,originBase:first.base,container:candidate,created:prepared.created,players:prepared.players)
        let originalPath=PreparedSave(id:prepared.id,url:first.base,originBase:first.base,container:candidate,created:prepared.created,players:prepared.players)
        for forged in [wrongID,originalPath] {
            XCTAssertThrowsError(try first.discard(forged))
            XCTAssertThrowsError(try first.restore(forged,commit:{_,_ in XCTFail("Forged path reached pointer commit")}))
            XCTAssertEqual(forged.state,.pending)
            XCTAssertTrue(forged.container === candidate)
        }
        XCTAssertEqual(prepared.state,.pending)
        XCTAssertTrue(first.container === original)
        XCTAssertTrue(second.container === other)
        XCTAssertEqual(second.generation,otherGeneration)
        let after=try qaRestoreDigests(protectedURLs)
        XCTAssertEqual(after,before)
        qaRestoreEvidence("V156 foreign ownership and forged generation paths preserve all stores",before:before,after:after)
    }

    func testV156FailedCommitKeepsCandidateForRetryAndRepeatedRestore() throws {
        let directory=try qaRestoreDirectory()
        defer {try? FileManager.default.removeItem(at:directory)}
        let session=try qaRestoreSeed(directory.appendingPathComponent("session.store"),name:"원본선수")
        let original=session.container,generation=session.generation
        defer {withExtendedLifetime(original) {}}
        let source=try qaRestoreSeed(directory.appendingPathComponent("source.store"),name:"복원선수",role:.pitcher)
        let prepared=try SaveArchiveStore.prepare(SaveArchiveStore.export(container:source.container),base:session.base)
        let before=try qaRestoreDigests([session.base])
        XCTAssertThrowsError(try session.restore(prepared,commit:{url,_ in
            XCTAssertEqual(url,SaveArchiveStore.pointer(session.base))
            XCTAssertEqual(prepared.state,.pending)
            throw SaveProtectionError.busy
        }))
        XCTAssertEqual(prepared.state,.pending)
        XCTAssertNotNil(prepared.container)
        XCTAssertTrue(FileManager.default.fileExists(atPath:prepared.url.path))
        XCTAssertTrue(session.container === original)
        XCTAssertEqual(session.generation,generation)
        XCTAssertEqual(try qaRestoreDigests([session.base]),before)
        try session.restore(prepared,commit:{url,data in
            XCTAssertEqual(prepared.state,.pending,"Only a successful pointer commit may mark the candidate committed")
            try data.write(to:url,options:.atomic)
        })
        XCTAssertEqual(prepared.state,.committed)
        let committedGeneration=session.generation,after=try qaRestoreDigests([session.base,prepared.url])
        try session.restore(prepared,commit:{_,_ in XCTFail("Repeated restore wrote the pointer again")})
        try session.discard(prepared)
        XCTAssertEqual(prepared.state,.committed)
        XCTAssertEqual(session.generation,committedGeneration)
        XCTAssertTrue(session.container === prepared.container)
        XCTAssertEqual(try qaRestoreDigests([session.base,prepared.url]),after)
        let originalFiles=before.filter {!$0.key.hasSuffix(".active-generation")}
        XCTAssertEqual(try qaRestoreDigests([session.base]).filter {!$0.key.hasSuffix(".active-generation")},originalFiles)
        let reopened=try SaveProtection.open(base:session.base)
        XCTAssertEqual(try reopened.container.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first?.name,"복원선수")
    }

    func testV156AllPreparePathsDiscardWithoutAccumulatingCopies() async throws {
        let directory=try qaRestoreDirectory()
        defer {try? FileManager.default.removeItem(at:directory)}
        let session=try qaRestoreSeed(directory.appendingPathComponent("session.store"),name:"원본선수")
        let source=try qaRestoreSeed(directory.appendingPathComponent("source.store"),name:"복원자료",role:.pitcher)
        let archive=try SaveArchiveStore.export(container:source.container)
        let file=directory.appendingPathComponent("incoming.bmbackup")
        try archive.write(to:file)
        let preservedDirectory=directory.appendingPathComponent("restored-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:preservedDirectory,withIntermediateDirectories:true)
        let preservedFile=preservedDirectory.appendingPathComponent("unowned-evidence")
        let preservedBytes=Data("must-not-scan-or-delete-other-folders".utf8)
        try preservedBytes.write(to:preservedFile)
        let originalNames=try v156GenerationDirectoryNames(directory)
        let protectedURLs=[session.base,source.base]
        let before=try qaRestoreDigests(protectedURLs)
        for cycle in 0..<3 {
            let synchronous=try SaveArchiveStore.prepare(archive,base:session.base)
            let asynchronous=try await SaveArchiveStore.prepareAsync(archive,base:session.base)
            let fromFile=try await SaveArchiveStore.prepareFileAsync(file,base:session.base)
            XCTAssertEqual(try v156GenerationDirectoryNames(directory).count,originalNames.count+3)
            for prepared in [synchronous,asynchronous,fromFile] {
                XCTAssertEqual(prepared.originBase,session.base)
                XCTAssertEqual(prepared.state,.pending)
                XCTAssertNotNil(prepared.container)
                try session.discard(prepared)
                XCTAssertEqual(prepared.state,.discarded)
                XCTAssertNil(prepared.container)
                XCTAssertFalse(FileManager.default.fileExists(atPath:prepared.url.deletingLastPathComponent().path))
            }
            XCTAssertEqual(try v156GenerationDirectoryNames(directory),originalNames,"Uncommitted copies accumulated in cycle \(cycle)")
            XCTAssertEqual(try qaRestoreDigests(protectedURLs),before)
            XCTAssertEqual(try Data(contentsOf:file),archive)
            XCTAssertEqual(try Data(contentsOf:preservedFile),preservedBytes)
        }
        qaRestoreEvidence("V156 three prepare paths three cleanup cycles preserve original DBs",before:before,after:try qaRestoreDigests(protectedURLs))
    }

    private func v156GenerationDirectoryNames(_ directory:URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
            .filter {$0.lastPathComponent.hasPrefix("restored-")}.map(\.lastPathComponent))
    }
}

extension CareerStoreTests {
    func testV201BackupCreationAndLocationFailuresChooseTheAvailableRetry() {
        let permission = CocoaError(.fileWriteNoPermission)
        let generation = SaveOperationFailure(permission, operation: .createBackup)
        let exporting = SaveOperationFailure(permission, operation: .exportFile)
        XCTAssertEqual(generation.retry(preparedState: nil, hasExport: false, hasProtection: true), .createBackup)
        XCTAssertEqual(exporting.retry(preparedState: nil, hasExport: true, hasProtection: true), .chooseExportLocation)
        XCTAssertEqual(exporting.retry(preparedState: nil, hasExport: false, hasProtection: true), .createBackup)
        XCTAssertEqual(exporting.retry(preparedState: nil, hasExport: true, hasProtection: false), .close)
    }

    func testV201RestoreFailureOnlyReusesAPendingValidCandidate() {
        let space = SaveOperationFailure(CocoaError(.fileWriteOutOfSpace), operation: .restore)
        XCTAssertEqual(space.retry(preparedState: .pending, hasExport: false, hasProtection: true), .confirmRestore)
        for state in [PreparedSave.State.discarded, nil] {
            XCTAssertEqual(space.retry(preparedState: state, hasExport: false, hasProtection: true), .chooseBackup)
        }
        XCTAssertEqual(space.retry(preparedState: .committed, hasExport: false, hasProtection: true), .close)
        let invalid = SaveOperationFailure(SaveProtectionError.invalid, operation: .restore)
        XCTAssertEqual(invalid.retry(preparedState: .pending, hasExport: false, hasProtection: true), .chooseBackup)
        let denied = SaveOperationFailure(CocoaError(.fileWriteNoPermission), operation: .restore)
        XCTAssertEqual(denied.retry(preparedState: .pending, hasExport: false, hasProtection: true), .close)
    }

    func testV201ValidationAndCleanupRetriesKeepTheirDestination() {
        let invalid = SaveOperationFailure(SaveProtectionError.invalid, operation: .validateBackup)
        XCTAssertEqual(invalid.retry(preparedState: nil, hasExport: false, hasProtection: true), .chooseAnotherBackup)
        XCTAssertFalse(invalid.explanation.contains("해시"), "The shared invalid error does not identify which validation failed.")
        let closing = SaveOperationFailure(CocoaError(.fileWriteNoPermission), operation: .discardForClose)
        let replacing = SaveOperationFailure(CocoaError(.fileWriteNoPermission), operation: .discardForSelection)
        XCTAssertEqual(closing.retry(preparedState: .discarded, hasExport: false, hasProtection: true), .discardAndClose)
        XCTAssertEqual(replacing.retry(preparedState: .discarded, hasExport: false, hasProtection: true), .discardAndChooseBackup)
    }

    func testV201RecoveryFeedbackReportsUnavailableCurrentStateAndRefreshesRepeatedErrors() {
        let unreadable = SaveOperationFailure.currentState(hasProtection: true, recoveryOnly: true)
        XCTAssertTrue(unreadable.contains("열기 확인 필요"))
        XCTAssertFalse(unreadable.contains("플레이 가능"))
        XCTAssertEqual(SaveOperationFailure.currentState(hasProtection: false, recoveryOnly: false), "저장 연결 확인 필요")
        let first = SaveOperationFailure(SaveProtectionError.busy, operation: .restore)
        let second = SaveOperationFailure(SaveProtectionError.busy, operation: .restore)
        XCTAssertNotEqual(first.id, second.id, "Repeated failures must refresh focus and scroll placement.")
    }

    func testV201FileProviderUnderlyingSpaceFailureAndUnknownErrorsUseAccurateCopy() {
        let wrapped = NSError(domain: "BM.FileProvider", code: 1,
            userInfo: [NSUnderlyingErrorKey: CocoaError(.fileWriteOutOfSpace)])
        let external = SaveOperationFailure(wrapped, operation: .exportFile)
        XCTAssertEqual(external.title, "저장 공간이 부족해요")
        XCTAssertTrue(external.explanation.contains("선택한 저장 위치"))
        let internalWrite = SaveOperationFailure(wrapped, operation: .restore)
        XCTAssertEqual(internalWrite.title, "기기 저장 공간이 부족해요")
        let unknown = SaveOperationFailure(NSError(domain: "BM.Unknown", code: 9), operation: .exportFile)
        XCTAssertFalse(unknown.explanation.contains("권한"))
        XCTAssertFalse(unknown.explanation.contains("공간"))
    }
}

extension CareerStoreTests {
    func testV201OlderBackupRestoresCalendarActionTogetherWithFatigueAcrossRetry() async throws {
        for restBeforeValidation in [true, false] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let base = directory.appendingPathComponent("Career.store")
            let original = try CareerStore.makeContainer(url: base)
            let player = try CareerStore.create(draft(.batter), schools: SchoolCatalog.load(), in: original.mainContext)
            let calendar = try XCTUnwrap(original.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let beforeFatigue = player.fatigue
            let data = try await SaveArchiveStore.exportAsync(container: original)
            func rest() throws {
                try CalendarProgression.rest(player: player, state: calendar, revision: calendar.revision, in: original.mainContext)
            }
            if restBeforeValidation { try rest() }
            let prepared = try await SaveArchiveStore.prepareAsync(data, base: base)
            if !restBeforeValidation { try rest() }
            XCTAssertTrue(calendar.hasAction(on: player.gameDate))
            let candidate = try XCTUnwrap(prepared.container)
            let candidateCalendar = try XCTUnwrap(candidate.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertNil(candidateCalendar.actionDate)
            let protection = SaveProtection(container: original, base: base)
            XCTAssertThrowsError(try protection.restore(prepared, commit: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }))
            XCTAssertTrue(protection.container === original)
            XCTAssertTrue(calendar.hasAction(on: player.gameDate))
            try protection.restore(prepared)
            let restored = try XCTUnwrap(protection.container.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first)
            let restoredCalendar = try XCTUnwrap(protection.container.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first)
            XCTAssertEqual(restored.fatigue, beforeFatigue)
            XCTAssertNil(restoredCalendar.actionDate)
            XCTAssertEqual(restoredCalendar.revision, 0)
            let generation = protection.generation
            try protection.restore(prepared, commit: { _, _ in XCTFail("Repeated restore committed again") })
            XCTAssertEqual(protection.generation, generation)
            let reopened = try SaveProtection.open(base: base)
            XCTAssertNil(try reopened.container.mainContext.fetch(FetchDescriptor<CareerCalendarState>()).first?.actionDate)
            XCTAssertEqual(try reopened.container.mainContext.fetch(FetchDescriptor<CareerPlayer>()).first?.fatigue, beforeFatigue)
        }
    }
}
