import XCTest
import SwiftUI
import UIKit
import SpriteKit
@testable import BM

@MainActor final class MatchRunnerDetailsTests: XCTestCase {
    private func current(_ match: CareerMatch) -> MatchRunnerDetails? {
        .current(match, careerName: "내 선수", homeName: "서울북악고", awayName: "한강청운고")
    }
    private func resolved(_ play: MatchDetailedPlay, _ match: CareerMatch) -> MatchRunnerDetails? {
        .resolved(play, match: match, careerName: "내 선수", homeName: "서울북악고", awayName: "한강청운고")
    }
    private func double(role: PlayerRole = .batter) throws -> (CareerMatch, MatchDetailedPlay) {
        let scenario = InplayIntegrationTests()
        var match = try scenario.seventhInning(role: role)
        match.balls = 3; match.strikes = 0; match.random = role == .batter ? 2 : 1
        if role == .pitcher {
            try match.advance(.pitch, pitchCode: "four-seam", control: .init(release: 0, pitchTarget: .init(x: 0, y: 0)))
        } else { match.settle() }
        let play = scenario.fieldPlay(match, distance: 90, flight: 5, direction: -25)
        scenario.plate("2루타", in: &match, play: play)
        return (match, play)
    }

    func testCurrentAndResolvedKeepBaseOrderIdentityAndInheritedPitcherBothRoles() throws {
        for role in PlayerRole.allCases {
            let (match, play) = try double(role: role)
            let details = try XCTUnwrap(current(match))
            XCTAssertEqual(details.runners.map(\.base), [2, 3])
            XCTAssertEqual(details.inning, "7회 말"); XCTAssertEqual(details.team, "서울북악고")
            XCTAssertEqual(details.runners.map(\.slot), [1, 9])
            XCTAssertEqual(details.runners.last?.speed, 63)
            XCTAssertEqual(details.runners.last?.name, "대주자")
            XCTAssertEqual(details.runners.last?.origin, "최태현의 볼넷 출루 후 대주자 투입")
            XCTAssertEqual(details.runners.last?.pitcher, role == .batter ? "안승현" : "내 선수")
            XCTAssertEqual(details.runners.first?.pitcher, "손상우")
            if role == .batter {
                XCTAssertEqual(details.runners.first?.name, "내 선수")
                XCTAssertEqual(details.runners.first?.speed, 60)
            }
            XCTAssertEqual(details.runners.first?.origin, "2루타 출루")
            XCTAssertEqual(resolved(play, match), details)
        }
    }

    func testRunnerOnFirstKeepsOwnNumberWhileNextHitterUsesTeammateArt() throws {
        let fixture = InplayIntegrationTests()
        var match = fixture.makeMatch()
        match.enablePitchEvents()
        match.enableRunning()
        for _ in 0..<3 { fixture.plate("삼진", in: &match) }
        XCTAssertTrue(match.ownAtBat)
        XCTAssertNil(InplayIdentity.teammateAtPlate(in: match))
        fixture.plate("볼넷", in: &match)
        XCTAssertTrue(match.canPrepareRunning)
        let snapshot = match
        let team = try XCTUnwrap(match.playerRecords?.home)
        let own = PlayerAppearance.creationDefault.wearing(teamID: team.teamID)
        let id = try XCTUnwrap(InplayIdentity.teammateAtPlate(in: match))
        XCTAssertEqual(id, team.lineup[1])
        let next = InplayIdentity.teammate(id, wearing: own)
        let runner = try XCTUnwrap(InplayBaseRunner.career(match, own: own, name: "내 선수", number: 17).first)
        XCTAssertEqual(runner.athlete.number, 17)
        XCTAssertNotEqual(runner.athlete.id, next.id)
        XCTAssertNil(next.number)
        XCTAssertEqual(next.appearance.uniformColor, own.uniformColor)
        let scene = BallparkScene(size: CGSize(width: 320, height: 340))
        func texture(_ hitter: InplayIdentity?) throws -> SKTexture {
            scene.configure(hand: "right", kit: own.kit, role: .batter, appearance: own, jerseyNumber: 17,
                            teammateBatter: hitter)
            return try XCTUnwrap((scene.childNode(withName: "animatedBatter") as? SKSpriteNode)?.texture)
        }
        let teammate = try texture(next)
        let frames = PlayerMotionArt.textures(role: .batter, appearance: next.appearance, number: nil, hand: "right")
        XCTAssertEqual(frames.count, 6)
        XCTAssertTrue(teammate === frames.first)
        XCTAssertFalse(try texture(nil) === teammate)
        let other = try XCTUnwrap(PlayerMotionArt.image(role: .batter, frame: 0, appearance: next.appearance, number: nil, hand: "right"))
        let numbered = try XCTUnwrap(PlayerMotionArt.image(role: .batter, frame: 0, appearance: next.appearance, number: 17, hand: "right"))
        XCTAssertNotEqual(other.pngData(), numbered.pngData())
        XCTAssertEqual(match, snapshot)
    }

    func testCurrentRunnerMarkersUseSavedLookSubstituteAndRealNumbersOnly() throws {
        let (match, play) = try double()
        let before = match
        var look = PlayerAppearance.creationDefault
        look.skin = 5
        look.hairStyle = 7
        let runners = InplayBaseRunner.career(match, own: look, name: "내 선수", number: 17)
        XCTAssertEqual(runners.map(\.base), [2, 3])
        XCTAssertEqual(runners.first?.athlete.appearance, look)
        XCTAssertEqual(runners.first?.athlete.number, 17)
        XCTAssertEqual(runners.last?.name, "대주자")
        XCTAssertNil(runners.last?.athlete.number)
        let cast = InplayCast.replay(.field(play), in: match, own: look, number: 17)
        for actor in runners where play.runners.contains(where: { $0.profile.id == actor.athlete.id }) {
            XCTAssertEqual(cast.runners[actor.athlete.id], actor.athlete)
        }
        XCTAssertEqual(match, before)
    }

    func testLoadedBasesHaveThreeIndependentTargetsOutsideTheAimZone() {
        for size in [CGSize(width: 320, height: 480), CGSize(width: 354, height: 200), CGSize(width: 402, height: 603)] {
            for overhead in [true, false] {
                var frames = [CGRect]()
                for base in 1...3 {
                    let center = InplayRunnerMarkers.center(base, size: size, overhead: overhead)
                    let frame = CGRect(x: center.x - 24, y: center.y - 24, width: 48, height: 48)
                    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(frame))
                    XCTAssertFalse(frames.contains(where: { $0.intersection(frame).height > 0 && $0.intersection(frame).width > 0 }))
                    if overhead {
                        XCTAssertLessThan(frame.maxY, InplayFieldProjection.point(DetailedFieldRules.bases[base], size: size).y)
                    } else {
                        let aim = CGRect(x: size.width * 0.42, y: size.height * 0.57,
                                         width: size.width * 0.16, height: size.height * 0.22)
                        XCTAssertFalse(aim.intersects(frame))
                        XCTAssertLessThan(frame.maxY, size.height * 0.25)
                        XCTAssertLessThan(frame.maxX, size.width - 48)
                        XCTAssertEqual(center.x, 26 + CGFloat(3 - base) * 48)
                    }
                    frames.append(frame)
                }
            }
        }
    }

    func testRunnerMarkersPointAtLeadsWithoutMovingThePlayerSideRail() {
        for width in [320.0, 354.0, 402.0] {
            let size = CGSize(width: width, height: width * 1.5)
            for alignment in ManagerDefensiveAlignment.allCases {
                let positions = alignment.positions
                var frames = [CGRect]()
                for base in 1...3 {
                    let badge = InplayRunnerMarkers.center(base, size: size, overhead: true, leadFielders: positions)
                    let bag = InplayFieldProjection.point(DetailedFieldRules.bases[base], size: size)
                    let target = CGRect(x: badge.x - 24, y: badge.y - 24, width: 48, height: 48)
                    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(target))
                    XCTAssertFalse(frames.contains { $0.intersection(target).width > 0 })
                    frames.append(target)
                    let hold = BaseLead(base, windup: 0)
                    let offset = hold.fieldOffset(in: positions, size: size)
                    XCTAssertEqual(badge.x, bag.x + offset.x, accuracy: base == 2 ? 8 : 0.01)
                    XCTAssertLessThan(target.maxY, bag.y + offset.y)
                    XCTAssertEqual(InplayRunnerMarkers.center(base, size: size, overhead: false, leadFielders: positions),
                                   InplayRunnerMarkers.center(base, size: size, overhead: false))
                }
            }
        }
    }

    func testSameHalfDefensiveSubstitutionStartsOnItsOwnPlateAndKeepsThePriorReplay() throws {
        let scenario = InplayIntegrationTests()
        var match = MatchBenchTests().fresh()
        for _ in 0..<3 { scenario.plate("삼진", in: &match) }
        let first = scenario.fieldPlay(match, distance: 90, flight: 5, direction: -25)
        scenario.plate("2루타", in: &match, play: first)
        let row = try XCTUnwrap(match.playerRecords?.away.batting.first {
            $0.position != "P" && !match.benchCandidates(role: .defense, outgoing: $0.id, home: false).isEmpty
        })
        let replacement = try XCTUnwrap(match.benchCandidates(role: .defense, outgoing: row.id, home: false).first)
        try match.replaceBenchFielder(home: false, role: .defense, outgoing: row.id, incoming: replacement,
                                      slot: row.order, position: row.position, reason: "교체 요청", eventID: "field-switch")
        let live = InplayCast.career(match, half: match.half, order: match.benchOrder, runners: [],
                                     own: .creationDefault, number: 17, live: true)
        XCTAssertEqual(live.defense[row.position]?.id, replacement)
        let second = scenario.fieldPlay(match, distance: 90, flight: 5, direction: -25)
        scenario.plate("2루타", in: &match, play: second)
        let saved = try JSONDecoder().decode(CareerMatch.self, from: JSONEncoder().encode(match))
        XCTAssertEqual(first.half, second.half)
        XCTAssertEqual(second.order, first.order + 1)
        let prior = InplayCast.replay(.field(first), in: saved, own: .creationDefault, number: 17)
        let next = InplayCast.replay(.field(second), in: saved, own: .creationDefault, number: 17)
        XCTAssertEqual(prior.defense[row.position]?.id, row.id)
        XCTAssertEqual(next.defense[row.position], live.defense[row.position])
        XCTAssertEqual(saved, match)
    }

    func testOpponentNineAndReliefKeepTheirLineupFacesAcrossSavedPlays() throws {
        let (match, last) = try double()
        let saved = try JSONDecoder().decode(CareerMatch.self, from: JSONEncoder().encode(match))
        let roster = try XCTUnwrap(saved.npcAttack?.away)
        let first = try XCTUnwrap(saved.fieldPlays?.first)
        let before = InplayCast.replay(.field(first), in: saved, own: .creationDefault, number: 17)
        let after = InplayCast.replay(.field(last), in: saved, own: .creationDefault, number: 17)
        XCTAssertEqual(before.defense.count, 9)
        XCTAssertEqual(after.defense.count, 9)
        for player in roster.ordered {
            let id = player.position == "P" ? roster.starter.id : player.id
            let card = InplayIdentity.career(id, teamID: roster.teamID)
            let old = try XCTUnwrap(before.defense[player.position])
            XCTAssertEqual(old.id, card.id)
            XCTAssertEqual(InplayColors(old.appearance), InplayColors(card.appearance))
            XCTAssertTrue(old.appearance.uniformAway)
            if player.position != "P" { XCTAssertEqual(after.defense[player.position], old) }
        }
        XCTAssertEqual(after.defense["P"], .career(roster.relief.id, teamID: roster.teamID, away: true))
        XCTAssertNotEqual(before.defense["P"], after.defense["P"])
        XCTAssertEqual(saved, match)
    }

    func testSameKitPortraitBatterRunnerAndFielderAtPhoneScale() throws {
        let size = CGSize(width: 390, height: 505)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let scene = CGSize(width: 358, height: 537)
        let scale = InplayFieldProjection.actorScale(DetailedFieldRules.bases[1], size: scene)
        var artwork: [(UIImage, CGRect)] = []
        var pixels = [Set<Data>](repeating: [], count: 5)
        let camera = try XCTUnwrap(FullBodyPitcherArt.manifest?.front)
        let pose = try XCTUnwrap(camera.frames.first)
        for i in 0..<3 {
            var look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
            look.skin = [0, 5, 2][i]
            look.hair = [0, 1, 4][i]
            look.hairStyle = [1, 2, 7][i]
            let number = [17, 24, 36][i]
            let x = CGFloat(65 + 130 * i)
            let head = try XCTUnwrap(ManagementPortraitRasterV166.image(look, number: number)?.cgImage?
                .cropping(to: ManagementPortraitDetail.head.crop))
            let batter = try XCTUnwrap(PlayerMotionArt.image(role: .batter, frame: 0, appearance: look,
                                                            number: number, hand: "right"))
            artwork.append((UIImage(cgImage: head), CGRect(x: x-47, y: 38, width: 94, height: 96)))
            artwork.append((batter, CGRect(x: x-32, y: 177, width: 64, height: 64)))
            let colors = InplayColors(look)
            for kind in ["runner", "fielder"] {
                let runner = kind == "runner"
                let pose = FieldSpriteMotion(facing: runner ? .north : .south, stage: runner ? .run : .ready)
                let sample = try XCTUnwrap(FieldRasterArt.samples(pose, kind: kind, left: false).first)
                let image = try XCTUnwrap(FieldRasterArt.image(sample, kit: look.uniformColor, skin: colors.skin,
                    hair: colors.hair, number: number, back: pose.facing.back, style: look.uniformStyle, cut: colors.cut))
                let w = sample.frame.rect[2] * sample.unit * scale
                let h = sample.frame.rect[3] * sample.unit * scale
                artwork.append((image, CGRect(x: x-w/2, y: (runner ? 291.0 : 358.0)-h/2, width: w, height: h)))
            }
            let mound = try XCTUnwrap(FullBodyPitcherArt.image(frame: pose, file: camera.file, kit: look.uniformColor,
                style: look.uniformStyle, appearance: look, number: nil, mirrored: false, opponent: colors))
            let span = size.width * 0.19
            artwork.append((mound, CGRect(x: x - span / 2, y: 414, width: span, height: span)))
            for (index, item) in artwork.suffix(5).enumerated() {
                let drawn = UIGraphicsImageRenderer(size: item.1.size, format: format).image { context in
                    context.cgContext.interpolationQuality = .none
                    item.0.draw(in: CGRect(origin: .zero, size: item.1.size))
                }
                pixels[index].insert(try XCTUnwrap(drawn.pngData()))
            }
        }
        XCTAssertEqual(pixels.map(\.count), [3, 3, 3, 3, 3])
        let sheet = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.03, green: 0.14, blue: 0.21, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.interpolationQuality = .none
            for (image, rect) in artwork { image.draw(in: rect) }
            let center = NSMutableParagraphStyle()
            center.alignment = .center
            let style: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 13),
                .foregroundColor: UIColor(red: 1, green: 0.84, blue: 0.48, alpha: 1), .paragraphStyle: center]
            for (title, y) in [("같은 유니폼  ·  선수 외형", 10), ("타석", 154), ("주루", 251), ("수비", 318), ("마운드", 390)] {
                (title as NSString).draw(in: CGRect(x: 0, y: y, width: 390, height: 20), withAttributes: style)
            }
        }
        let attachment = XCTAttachment(image: sheet)
        attachment.name = "inplay-identity-390pt-3players"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSameColorBatterHairCutsRemainDistinctAtPhoneScale() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let box = CGRect(x: 0, y: 0, width: 64, height: 64)
        let renderer = UIGraphicsImageRenderer(size: box.size, format: format)
        let cuts = [3, 2, 7]
        var frames: [[UIImage]] = []
        for frame in 0..<6 {
            let poses = try cuts.map { cut -> UIImage in
                var look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
                look.hairStyle = cut
                let image = try XCTUnwrap(PlayerMotionArt.image(role: .batter, frame: frame, appearance: look,
                                                               number: 17, hand: "right"))
                return renderer.image { context in
                    context.cgContext.interpolationQuality = .none
                    image.draw(in: box)
                }
            }
            let pixels = try poses.map { try XCTUnwrap($0.pngData()) }
            XCTAssertEqual(Set(pixels).count, cuts.count, "타격 자세 \(frame)")
            frames.append(poses)
        }
        let grid = UIGraphicsImageRenderer(size: CGSize(width: 384, height: 192), format: format).image { context in
            UIColor(red: 0.03, green: 0.14, blue: 0.21, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 384, height: 192))
            context.cgContext.interpolationQuality = .none
            for (column, poses) in frames.enumerated() {
                for (row, image) in poses.enumerated() {
                    image.draw(at: CGPoint(x: column * 64, y: row * 64))
                }
            }
        }
        let attachment = XCTAttachment(image: grid)
        attachment.name = "batter-hair-same-color-6frames"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testOpponentPaletteChangesPixelsAndDoesNotLeakAcrossUniformsOrCacheHits() throws {
        let ids = (1...9).map { "lineup/\($0)" }
        let players = ids.map { InplayIdentity.career($0, teamID: "pro-stars") }
        XCTAssertEqual(Set(players.map(\.id)).count, 9)
        XCTAssertTrue(players.allSatisfy { $0.appearance.isValid && $0.number == nil })
        XCTAssertGreaterThanOrEqual(Set(players.map { InplayColors($0.appearance) }).count, 3)
        let first = players[0]
        let other = InplayIdentity.career(first.id, teamID: "pro-foxes", away: true)
        XCTAssertEqual(InplayColors(first.appearance), InplayColors(other.appearance))
        let base = InplayColors(first.appearance)
        let different = try XCTUnwrap(players.first { InplayColors($0.appearance).skin != base.skin })
        let changed = InplayColors(different.appearance)
        func pixels(_ colors: InplayColors) throws -> Data {
            try XCTUnwrap(OpponentMotionArt.image("opponent-batter-v116", frame: 0, columns: 3, rows: 2,
                                                 kit: 0x214e72, style: nil, colors: colors)?.pngData())
        }
        XCTAssertNotEqual(try pixels(base), try pixels(changed))
        func frames(_ colors: InplayColors) -> [SKTexture] {
            OpponentMotionArt.textures("opponent-batter-v116", columns: 3, rows: 2, ownKit: 0x214e72, colors: colors)
        }
        let a = try XCTUnwrap(frames(base).first)
        let b = try XCTUnwrap(frames(changed).first)
        XCTAssertFalse(a === b)
        XCTAssertTrue(a === frames(base).first)
    }

    func testOldReplayUsesItsOwnAfterRunnersInsteadOfCurrentOtherTeamRunners() throws {
        var (match, play) = try double()
        let atEvent = try XCTUnwrap(resolved(play, match))
        var foreign = play; foreign.version += 1
        XCTAssertNil(resolved(foreign, match), "같은 half/order여도 이 경기의 타구가 아니면 상세를 붙이지 않는다.")
        let scenario = InplayIntegrationTests()
        scenario.plate("삼진", in: &match)
        XCTAssertEqual(match.half, 14)
        scenario.plate("볼넷", in: &match)
        XCTAssertEqual(current(match)?.runners.map(\.base), [1])
        XCTAssertEqual(current(match)?.team, "한강청운고")
        XCTAssertEqual(resolved(play, match), atEvent)
        match.playerRecords?.plateTrace = nil
        XCTAssertNil(resolved(play, match), "원장 대응이 없는 과거 장면에 현재 주자를 붙이지 않는다.")
    }

    func testRepeatedReachAndBrokenTraceNeverReuseOldOrigin() throws {
        var (match, _) = try double()
        let own = try XCTUnwrap(match.playerRecords?.careerID.uuidString)
        for _ in 0..<9 { InplayIntegrationTests().plate("볼넷", in: &match) }
        XCTAssertEqual(match.playerRecords?.runners.first, own)
        XCTAssertEqual(current(match)?.runners.first?.origin, "볼넷 출루")
        var (broken, _) = try double()
        broken.playerRecords?.plateTrace?.removeAll { $0.half == 13 && $0.order == 26 }
        XCTAssertEqual(current(broken)?.runners.last?.origin, "대주자 투입 · 이전 출루 경위 미기록")
        XCTAssertEqual(current(broken)?.runners.first?.origin, "2루타 출루")
    }

    func testLegacyMismatchEmptyBaseAndWrongPitcherTagDoNotInventDetails() throws {
        var (match, _) = try double()
        match.runnerProfiles?[1]?.responsiblePitcher = "home-starter"
        XCTAssertNil(current(match)?.runners.first?.pitcher)
        match.runnerProfiles?[1]?.id = "wrong-player"
        XCTAssertFalse(try XCTUnwrap(current(match)?.runners.first).identified)
        XCTAssertNil(current(match)?.runners.first?.speed)
        match.playerRecords = nil
        let legacy = try XCTUnwrap(current(match))
        XCTAssertEqual(legacy.runners.map(\.name), ["2루 주자", "3루 주자"])
        XCTAssertTrue(legacy.runners.allSatisfy { !$0.identified && $0.speed == nil && $0.origin == nil && $0.pitcher == nil })
        match.bases = [false, false, false]
        XCTAssertNil(current(match))
    }

    func testPitcherRunnerUsesSavedNameInsteadOfRegeneratingIt() throws {
        var match = InplayIntegrationTests().makeMatch()
        let id = try XCTUnwrap(match.playerRecords?.away.pitching.first?.id)
        match.npcAttack?.away.starter.name = "저장된 투수 이름"
        match.bases = [true, false, false]
        match.playerRecords?.runners = [id, nil, nil]
        match.runnerProfiles = [FieldRunnerProfile(speed: 42, responsiblePitcher: "home-starter", id: id), nil, nil]
        XCTAssertEqual(current(match)?.runners.first?.name, "저장된 투수 이름")
    }

    func testThirdOutAndUnknownEventDoNotShowNextInningDetails() throws {
        var (match, _) = try double()
        let scenario = InplayIntegrationTests()
        let out = scenario.fieldPlay(match, distance: 15, flight: 0.1, direction: 0)
        XCTAssertGreaterThan(out.outsAdded, 0)
        scenario.plate("범타", in: &match, play: out)
        XCTAssertEqual(match.half, 14)
        XCTAssertNil(resolved(out, match))
    }

    func testReadAndRestoreLeaveJSONAndRandomUntouched() throws {
        let (match, play) = try double()
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let before = try encoder.encode(match)
        let restored = try JSONDecoder().decode(CareerMatch.self, from: before)
        for _ in 0..<20 {
            XCTAssertEqual(current(restored), current(match))
            XCTAssertEqual(resolved(play, restored), resolved(play, match))
        }
        XCTAssertEqual(try encoder.encode(restored), before)
    }

    func testInteractiveDiamondPreservesScoreboardPixelsAndUpdatesLockedState() throws {
        let (match, _) = try double()
        let plain = MatchBroadcastBoard(match: match, homeName: "홈", awayName: "원정", date: "2026-04-19", pulse: nil, pulseAt: .distantPast)
        var interactive = plain; interactive.onRunners = {}; interactive.runnersEnabled = true
        let a = ImageRenderer(content: plain.frame(width: 390)); let b = ImageRenderer(content: interactive.frame(width: 390))
        XCTAssertEqual(try XCTUnwrap(a.uiImage).pngData(), try XCTUnwrap(b.uiImage).pngData())
        var locked = interactive; locked.runnersEnabled = false
        XCTAssertNotEqual(interactive, locked)
    }

    func testSheetHostedAtSmallWidthAndLargestTextReadOnly() throws {
        let (match, _) = try double(); let details = try XCTUnwrap(current(match))
        for (size, viewport): (DynamicTypeSize, CGSize) in [(.large, CGSize(width: 390, height: 844)), (.large, CGSize(width: 320, height: 568)), (.accessibility5, CGSize(width: 320, height: 568))] {
            let view = NavigationStack {
                MatchRunnerDetailsView(details: details).navigationTitle("베이스 주자").navigationBarTitleDisplayMode(.inline)
            }.environment(\.dynamicTypeSize, size).preferredColorScheme(.dark).frame(width: viewport.width, height: viewport.height)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.windows.first { $0.isKeyWindow }
            let window = UIWindow(windowScene: scene); window.frame = CGRect(origin: .zero, size: viewport)
            let host = UIHostingController(rootView: view); window.rootViewController = host; window.makeKeyAndVisible()
            defer { window.isHidden = true; previous?.makeKey() }
            host.view.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            var drawn = false
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            XCTAssertTrue(drawn); XCTAssertEqual(image.size, viewport)
            let attachment = XCTAttachment(image: image); attachment.name = "P03 runners \(Int(viewport.width)) \(size)"
            attachment.lifetime = .keepAlways; add(attachment)
        }
        XCTAssertEqual(current(match), details)
    }
}
