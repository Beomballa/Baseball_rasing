import XCTest
import UIKit
import SpriteKit
import SwiftUI
@testable import BM

@MainActor final class ManagerBattingSidePresentationTests: XCTestCase {
    override func setUpWithError() throws {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", args.contains("-app-entry-verification"),
              let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil, args.contains("empty") else {
            throw XCTSkip("새 UUID empty QA 호스트가 필요합니다.")
        }
        let proof = XCTAttachment(string: "QA host: dev.bm.career.performanceqa\n-app-entry-verification\n-entry-session " + args[index + 1] + "\n-entry-scenario empty")
        proof.name = "isolated-host-arguments"; proof.lifetime = .keepAlways; add(proof)
    }

    private func game(recorded: Bool) throws -> ManagerMatchGame {
        let career = ManagerCareer(id: UUID(uuidString: "A3610000-0000-4000-8000-000000000003")!, name: "타석 표시 검증",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        let world = try ManagerWorldGeneration.make(for: career), fixture = try XCTUnwrap(world.nextFixture)
        func team(_ id: String, side: ManagerBattingSide) throws -> ManagerMatchTeam {
            let players = world.roster(id), lineup = ManagerLineupRules.suggest(roster: players)
            return ManagerMatchTeam(teamID: id, players: players, lineup: lineup,
                starterID: try XCTUnwrap(lineup.rotation.first),
                battingSides: recorded ? Dictionary(uniqueKeysWithValues: players.map { ($0.id.uuidString, side) }) : nil)
        }
        return try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID, side: .left),
            away: team(fixture.awayID, side: .right), rules: ManagerMatchRules(maximumInnings: 9), seed: 17)
    }

    func testReplayUsesItsSavedBattingTeamAndLegacyKeepsTheDefaultBox() throws {
        var saved = try game(recorded: true)
        try ManagerMatchEngine.advanceHalfInning(&saved)
        let previous = try XCTUnwrap(saved.events.first)
        XCTAssertEqual(previous.half, 0); XCTAssertEqual(saved.half, 1)
        XCTAssertEqual(ManagerBatterPresentation.side(in: saved, event: previous), .right)
        XCTAssertEqual(ManagerBatterPresentation.side(in: saved, event: nil), .left)
        let right = ManagerBatterPresentation.stance(for: .right), left = ManagerBatterPresentation.stance(for: .left)
        XCTAssertEqual(left.x, -right.x); XCTAssertGreaterThan(left.x, 0); XCTAssertLessThan(right.x, 0)
        XCTAssertEqual(left.y, right.y)
        let old = try game(recorded: false)
        XCTAssertNil(ManagerBatterPresentation.side(in: old, event: nil))
        XCTAssertEqual(ManagerBatterPresentation.stance(for: nil), right)
    }

    func testActualSwingAdvancesThroughContactAndFollowThroughWithoutDuplicatingAnInPlayRunner() {
        func frame(_ phase: ManagerSpectatorPlayback.PitchPhase, _ progress: Double, _ result: ManagerMatchPitch,
                   reduced: Bool = false) -> Int {
            let pitch = ManagerSpectatorPlayback.PitchFrame(index: 0, phase: phase, balls: 0, strikes: 0,
                caption: "", localProgress: progress)
            return ManagerBatterPresentation.frame(pitch: pitch, result: result, reduced: reduced)
        }
        XCTAssertEqual([0.0, 0.7, 0.95].map { frame(.flight, $0, .foul) }, [0, 1, 2])
        XCTAssertEqual(frame(.call, 0.3, .foul), 3)
        XCTAssertEqual(frame(.call, 0.3, .swingingStrike), 3)
        XCTAssertEqual(frame(.flight, 0.95, .ball), 0)
        XCTAssertEqual(frame(.call, 0.3, .calledStrike), 0)
        XCTAssertEqual(frame(.field, 0.1, .inPlay), 0)
        XCTAssertEqual(frame(.flight, 0.95, .foul, reduced: true), 0)
        XCTAssertEqual(ManagerBatterPresentation.footY(frame: 3), 469)
    }

    func testLeftSpriteMirrorsTheActorButKeepsTheJerseyDigitsReadableAndTheOldAPIDefault() throws {
        let appearance = PlayerAppearance()
        let old = try XCTUnwrap(PlayerMotionArt.image(role: .batter, frame: 0, appearance: appearance, number: 13, hand: "right"))
        let explicit = try XCTUnwrap(PlayerMotionArt.image(role: .batter, frame: 0, appearance: appearance,
            number: 13, hand: "right", mirroredBatter: false))
        XCTAssertEqual(old.pngData(), explicit.pngData())
        let mirrored = try XCTUnwrap(PlayerMotionArt.image(role: .batter, frame: 0, appearance: appearance,
            number: 13, hand: "left", mirroredBatter: true)?.cgImage)
        let original = try XCTUnwrap(old.cgImage)
        let rightBytes = try XCTUnwrap(original.dataProvider?.data) as Data
        let leftBytes = try XCTUnwrap(mirrored.dataProvider?.data) as Data
        XCTAssertEqual(rightBytes.count, leftBytes.count)
        var alphaDifferences = 0
        for y in 0..<512 {
            for x in 0..<512 where rightBytes[(y * 512 + x) * 4 + 3] != leftBytes[(y * 512 + 511 - x) * 4 + 3] {
                alphaDifferences += 1
            }
        }
        XCTAssertEqual(alphaDifferences, 0, "반대 타석에서도 같은 원화 윤곽을 수평 반전합니다.")
        // The number's independent 3x5 mask is read left-to-right after the actor mirror.
        let digits = ["010110010010111", "111001111001111"].map(Array.init)
        let centerX = 511 - 188, centerY = 252, unit = 4, textWidth = 7 * unit
        var checked = 0
        for row in 0..<5 {
            for column in 0..<7 where column % 4 < 3 && digits[column / 4][row * 3 + column % 4] == "1" {
                let x = centerX - textWidth / 2 + column * unit + 1, y = centerY - 10 + row * unit + 1
                let i = (y * 512 + x) * 4, alpha = Int(leftBytes[i + 3])
                guard alpha > 128 else { continue }
                XCTAssertEqual(Int(leftBytes[i]), 0xf4 * alpha / 255)
                XCTAssertEqual(Int(leftBytes[i + 1]), 0xf0 * alpha / 255)
                XCTAssertEqual(Int(leftBytes[i + 2]), 0xdb * alpha / 255)
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 10)
        XCTAssertNotEqual(PlayerMotionArt.cacheKey(role: .batter, appearance: appearance, number: 13, hand: "left"),
            PlayerMotionArt.cacheKey(role: .batter, appearance: appearance, number: 13, hand: "left", mirroredBatter: true))
    }

    func testFrozenSavedFrameMatchesMovingRendererAtFullAndEarlyStopsWithoutFallbackTextures() async throws {
        var saved = try game(recorded: true)
        for _ in 0..<20 where saved.events.allSatisfy({ $0.presentation?.play == nil }) {
            try ManagerMatchEngine.advancePlateAppearance(&saved, capturePresentation: true)
        }
        let play = try XCTUnwrap(saved.events.compactMap { $0.presentation?.play }.first)
        let original = saved, replay = InplayReplay.field(play), layout = InplayFieldLayout.portrait
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 27,
            ownPosition: "P", throwingHand: "right", ownTeamFielding: true)
        let routes = replay.backupRoutes
        let planned = await sprites.requests(duration: replay.duration, reduced: false,
            layout: layout, actorsAt: { replay.actors(sprites, time: $0, reduced: false, finished: false, backupRoutes: routes) })
        let fullRequests = try XCTUnwrap(planned), rendered = await FieldRasterArt.prepare(fullRequests)
        let fullImages = try XCTUnwrap(rendered)
        for time in [play.duration, play.duration * 0.55] {
            let requested = await sprites.requests(forStill: replay, at: time, layout: layout, backupRoutes: routes)
            let poses = try XCTUnwrap(requested), images = await FieldRasterArt.prepare(poses)
            let prepared = try XCTUnwrap(images)
            for reduced in [false, true] {
                let finished = time >= play.duration
                let moving = InplayFieldScene(replay: replay, sprites: sprites, prepared: fullImages,
                    scoreText: "실제 기록", stadium: .legacy, backupRoutes: routes, layout: layout)
                let still = InplayFieldScene(replay: replay, sprites: sprites, prepared: prepared,
                    scoreText: "실제 기록", stadium: .legacy, backupRoutes: routes, layout: layout)
                moving.setReduced(reduced); still.setReduced(reduced)
                await moving.preload(displayTime: time, finished: finished)
                await still.preload(displayTime: time, finished: finished)
                XCTAssertEqual(still.actorFrames, moving.actorFrames)
                XCTAssertEqual(still.actorPositions, moving.actorPositions)
                XCTAssertEqual(still.ballPosition, moving.ballPosition)
                XCTAssertEqual(still.ballVisible, moving.ballVisible)
                XCTAssertEqual(still.resultVisible, moving.resultVisible)
                XCTAssertEqual(still.hitSafeVisible, moving.hitSafeVisible)
                XCTAssertGreaterThan(still.visibleActorCount, 0)
                XCTAssertEqual(still.fallbackTextures, 0, "The final frame must not request 0-second poses during preload.")
                XCTAssertEqual(saved, original)
            }
        }
    }

}

extension ManagerBattingSidePresentationTests {
    func testV09CareerHitAndHomerBothBoxesKeepTheSameHitterFromContactToRunning() throws {
        let fixture = InplayIntegrationTests()
        var match = fixture.makeMatch()
        for _ in 0..<3 { fixture.plate("삼진", in: &match) }
        let team = try XCTUnwrap(match.playerRecords?.home)
        let own = PlayerAppearance.creationDefault.wearing(teamID: team.teamID)
        for order in 0...1 {
            if order == 1 { fixture.plate("볼넷", in: &match) }
            let saved = match
            let id = team.lineup[order]
            let mate = InplayIdentity.teammateAtPlate(in: match).map { InplayIdentity.teammate($0, wearing: own) }
            let profile = FieldRunnerProfile(speed: 100, own: order == 0, id: id)
            let single = DetailedFieldRules.resolve(half: match.half, order: order,
                landing: FieldPoint(x: -16, y: 37), flight: 1, runners: [nil,nil,nil], batter: profile,
                outs: 0, stats: nil, defending: false, ownBatter: profile.own)
            XCTAssertEqual(single.hitBases, 1)
            let homer = MatchHomeRun(half: match.half, order: order, seed: 42, power: 80, quality: 1,
                directionOffset: 0, before: [nil,nil,nil], batter: profile, defenderSpeeds: Array(repeating: 60, count: 9))
            for hr in [false, true] {
                let live = InplayCast.career(match, half: match.half, order: match.homeOrder,
                                            runners: [], own: own, number: 24, live: true)
                let replay: InplayReplay = hr ? .homeRun(homer) : .field(single)
                let cast = InplayCast.replay(replay, in: match, own: own, number: 24)
                XCTAssertEqual(live.batterLeft, order == 1)
                XCTAssertEqual(cast.batterLeft, live.batterLeft)
                let hitter = try XCTUnwrap(cast.runners[id])
                XCTAssertEqual(hitter.number, order == 0 ? 24 : nil)
                XCTAssertEqual(InplayColors(hitter.appearance), InplayColors(mate?.appearance ?? own))
                let close = BallparkScene(size: CGSize(width: 400, height: 400))
                close.configure(hand: "left", kit: own.kit, role: .batter, appearance: own, jerseyNumber: 24,
                                cast: live, teammateBatter: mate)
                let node = try XCTUnwrap(close.childNode(withName: "animatedBatter") as? SKSpriteNode)
                let ready = try XCTUnwrap(node.texture)
                close.finishBat(action: "swing", outcome: hr ? "홈런" : "안타", reduced: false,
                                fieldPlay: hr ? nil : single, homeRun: hr ? homer : nil, completion: {})
                let now = ProcessInfo.processInfo.systemUptime
                close.advanceDelivery(at: now)
                let contact = try XCTUnwrap(HitRunArt.resolve(.swing(left: order == 1, phase: 2),
                    appearance: mate?.appearance ?? own, number: mate == nil ? 24 : -1))
                XCTAssertTrue(node.texture === contact.texture)
                close.advanceDelivery(at: now + 0.19)
                XCTAssertFalse(node.texture === ready || node.texture === contact.texture)
                close.advanceDelivery(at: now + 0.33)
                XCTAssertNotNil(close.fieldHandoff)
                XCTAssertFalse(node.texture === ready)
                let sprites = FieldReplaySprites(appearance: own, jerseyNumber: 24, ownPosition: "SS",
                    throwingHand: "left", ownTeamFielding: false, cast: cast)
                try verifyRun(replay, sprites: sprites, hitter: hitter, left: order == 1, mode: "career")
                XCTAssertEqual(match, saved)
            }
        }
    }

    func testV09ManagerRecordedSinglesAndHomersBothSidesReopenWithoutChangingLedger() throws {
        let template = try game(recorded: true)
        var seen = Set<String>()
        for seed in 17...40 where seen.count < 4 {
            var live = try ManagerMatchEngine.make(fixture: template.fixture, home: template.home, away: template.away,
                rules: template.rules, seed: UInt64(seed))
            for _ in 0..<50 where !live.complete && seen.count < 4 {
                try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
                guard let last = live.events.last, last.outcome == .single || last.outcome == .homeRun else { continue }
                let left = !last.half.isMultiple(of: 2), hr = last.outcome == .homeRun
                let key = "\(left)-\(hr)"
                if seen.contains(key) { continue }
                let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
                let event = try XCTUnwrap(saved.events.last)
                let team = left ? saved.home : saved.away
                let cast = InplayCast.manager(game: saved, event: event, batting: team,
                                              defending: left ? saved.away : saved.home)
                XCTAssertEqual(cast.batterLeft, left)
                let hitter = try XCTUnwrap(cast.runners[event.batterID.uuidString])
                let pitch = ManagerSpectatorPlayback.PitchFrame(index: event.pitches.count - 1, phase: .flight,
                    balls: 0, strikes: 0, caption: "", localProgress: 1)
                let contact = ManagerBatterPresentation.swing(pitch: pitch, result: event.pitches.last, left: left, reduced: false)
                XCTAssertEqual(contact.index, 16)
                let replay: InplayReplay
                if hr {
                    replay = .homeRun(ManagerSpectatorPlayback.homeRunVisual(in: saved, event: event, managedTeamID: team.teamID))
                } else {
                    let play = try XCTUnwrap(event.presentation?.play)
                    guard play.runners.contains(where: { $0.from == 0 && $0.destination == 1 && !$0.out }) else { continue }
                    replay = .field(play)
                }
                let sprites = FieldReplaySprites(appearance: hitter.appearance, jerseyNumber: try XCTUnwrap(hitter.number),
                    ownPosition: nil, throwingHand: "right", ownTeamFielding: false, cast: cast)
                try verifyRun(replay, sprites: sprites, hitter: hitter, left: left, mode: "manager")
                XCTAssertEqual(saved, live)
                try saved.validate()
                seen.insert(key)
            }
        }
        XCTAssertEqual(seen.count, 4)
    }


    private func verifyRun(_ replay: InplayReplay, sprites: FieldReplaySprites, hitter: InplayIdentity,
                           left: Bool, mode: String) throws {
        let runners: [DetailedRunner], hr: Bool
        switch replay {
        case .field(let play): runners = play.runners; hr = false
        case .homeRun(let event): runners = event.runners; hr = true
        }
        let runner = try XCTUnwrap(runners.first { $0.from == 0 })
        let touch = try XCTUnwrap(runner.arrival(at: 1))
        XCTAssertEqual(runner.profile.id, hitter.id)
        let routes = replay.backupRoutes
        let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: .init(images: [:]),
            scoreText: "IN PLAY", backupRoutes: routes, layout: .portrait)
        let bat = try XCTUnwrap(scene.childNode(withName: "//releasedBat"))
        let ids = scene.actorIDs
        var frames: [UIImage] = []
        let name = "v09-\(mode)-\(left ? "L" : "R")-\(hr ? "homer" : "single")"
        let release = hr ? 1.0 : 0.62
        let times = [0, 0.19, 0.4, release, release + 0.18, (release + touch) / 2, touch, touch + 0.26]
        for time in times {
            let actors = replay.actors(sprites, time: time, reduced: false, finished: false, backupRoutes: routes)
            let index = try XCTUnwrap(actors.firstIndex { $0.motion.hitRun != nil })
            XCTAssertEqual(actors.filter { $0.motion.hitRun != nil }.count, 1)
            let actor = actors[index]
            let pose = try XCTUnwrap(actor.motion.hitRun)
            XCTAssertEqual(pose.left, left)
            XCTAssertEqual(actor.number, hitter.number ?? -1)
            XCTAssertEqual(actor.colors, InplayColors(hitter.appearance))
            XCTAssertGreaterThanOrEqual(pose.index, 16)
            if time == 0 { XCTAssertEqual(pose.index, 16) }
            if time == release { XCTAssertNotNil(pose.batAge) }
            if time == touch {
                XCTAssertEqual(actor.point.x, DetailedFieldRules.bases[1].x, accuracy: 0.0001)
                XCTAssertEqual(actor.point.y, DetailedFieldRules.bases[1].y, accuracy: 0.0001)
            }
            if time > touch {
                XCTAssertEqual(actor.point.x < DetailedFieldRules.bases[1].x, hr)
                XCTAssertTrue((hr ? 91...106 : 43...58).contains(pose.index) || (!hr && pose.index == 108))
            }
            scene.display(time: time, finished: false)
            XCTAssertEqual(scene.actorIDs, ids)
            let size = scene.size, point = pose.foot(at: actor.point, size: size)
            XCTAssertEqual(scene.actorPositions[index].x, point.x, accuracy: 0.001)
            XCTAssertEqual(scene.actorPositions[index].y, size.height - point.y, accuracy: 0.001)
            XCTAssertEqual(bat.isHidden, pose.batAge == nil)
            let scale = InplayFieldProjection.actorScale(actor.point, size: size)
            XCTAssertEqual(scene.actorFrames[index].width, HitRunArt.rect(foot: point, scale: scale).width, accuracy: 0.01)
            let canvas = Canvas { context, _ in
                context.translateBy(x: 90 - point.x, y: 108 - point.y)
                _ = sprites.drawHitRun(actor, in: context, size: size)
            }.frame(width: 172, height: 132).background(Color(red: 0.35, green: 0.53, blue: 0.49))
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 3
            frames.append(try XCTUnwrap(renderer.uiImage))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let strip = UIGraphicsImageRenderer(size: CGSize(width: 688, height: 264), format: format).image { _ in
            for (i, frame) in frames.enumerated() {
                frame.draw(at: CGPoint(x: (i % 4) * 172, y: (i / 4) * 132))
            }
        }
        let proof = XCTAttachment(image: strip)
        proof.name = name; proof.lifetime = .keepAlways; add(proof)
        scene.setReduced(true)
        scene.display(time: release, finished: false)
        XCTAssertTrue(bat.isHidden)
        let reduced = replay.actors(sprites, time: release, reduced: true, finished: false, backupRoutes: routes)
        XCTAssertTrue(reduced.allSatisfy { $0.motion.hitRun == nil })
        if hr {
            var previousTouch = touch
            for base in 2...4 {
                // Home is also the batter's starting point. Only the terminal node scores.
                let at = try XCTUnwrap(base == 4 ? runner.arrival : runner.arrival(at: base))
                XCTAssertGreaterThan(at, previousTouch)
                previousTouch = at
                XCTAssertEqual(FieldNode.sample(runner.nodes, at: at), DetailedFieldRules.bases[base])
                let other = replay.actors(sprites, time: at, reduced: false, finished: false, backupRoutes: routes)
                XCTAssertTrue(other.allSatisfy { $0.motion.hitRun == nil })
                XCTAssertTrue(other.contains { $0.kind == "runner" && $0.point.distance(to: DetailedFieldRules.bases[base]) < 0.001 })
            }
        }
    }
}
