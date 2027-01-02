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

    func testCompletedGameKeepsBothFormsAndOfficialScoresAcrossEveryReplayBoundary() throws {
        var game = try game(recorded: true)
        for _ in 0..<240 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
        }
        XCTAssertTrue(game.complete)
        try game.validate()
        let reopened = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
        var home = 0, away = 0
        for event in reopened.events {
            let top = event.half.isMultiple(of: 2)
            let cast = InplayCast.manager(game: reopened, event: event, batting: top ? reopened.away : reopened.home,
                                          defending: top ? reopened.home : reopened.away)
            let batter = try XCTUnwrap(cast.runners[event.batterID.uuidString])
            let pitcher = try XCTUnwrap(cast.defense["P"])
            let original = game.events[event.number]
            XCTAssertEqual(pitcher.id, original.pitcherID.uuidString)
            XCTAssertEqual(batter.id, original.batterID.uuidString)
            XCTAssertEqual(InplayForm.pitching(pitcher.id), .pitching(original.pitcherID.uuidString))
            XCTAssertEqual(InplayForm.batting(batter.id), .batting(original.batterID.uuidString))
            XCTAssertEqual(cast.batterLeft, !top)
            if top { away += event.scored.count } else { home += event.scored.count }
            let shown = ManagerSpectatorPlayback.displayedGame(reopened, eventNumber: event.number, finished: true,
                                                                elapsed: ManagerSpectatorPlayback.duration(of: event))
            XCTAssertEqual(shown.homeScore, home)
            XCTAssertEqual(shown.awayScore, away)
        }
        XCTAssertEqual(reopened.homeScore, home)
        XCTAssertEqual(reopened.awayScore, away)
        XCTAssertGreaterThanOrEqual(ManagerSpectatorPlayback.initialElapsed(in: reopened),
                                    ManagerSpectatorPlayback.totalDuration(of: reopened.events.last))
        XCTAssertEqual(reopened, game)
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
        let original = saved, replay = InplayReplay.field(play)
        for stadium in [StadiumIdentity.legacy, StadiumIdentity(homeTeamID: "pro-stars")] {
            let layout = InplayStadiumArt.layout(for: stadium, requested: .portrait)
            XCTAssertEqual(layout, stadium == .legacy ? .wide : .portrait)
            try await checkFrozenFrame(replay, play: play, stadium: stadium, layout: layout)
            XCTAssertEqual(saved, original)
        }
    }

    private func checkFrozenFrame(_ replay: InplayReplay, play: MatchDetailedPlay,
                                  stadium: StadiumIdentity, layout: InplayFieldLayout) async throws {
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
                    scoreText: "실제 기록", stadium: stadium, backupRoutes: routes, layout: layout)
                let still = InplayFieldScene(replay: replay, sprites: sprites, prepared: prepared,
                    scoreText: "실제 기록", stadium: stadium, backupRoutes: routes, layout: layout)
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
                XCTAssertEqual(replay.duration, play.duration)
            }
        }
    }

}

extension ManagerBattingSidePresentationTests {
    func testSwingKeepsPitchedBallOnContactForBothBoxesAndClearsReachOnCancel() throws {
        let play = defensivePlay(power: 50, angle: 0.05, direction: 0.23)
        for left in [false, true] {
            let scene = BallparkScene(size: .init(width: 320, height: 320))
            scene.configure(hand: "right", kit: 1, role: .batter, cast: InplayCast(batterLeft: left))
            let node = try XCTUnwrap(scene.childNode(withName: "animatedBatter") as? SKSpriteNode)
            let ball = try XCTUnwrap(scene.childNode(withName: "baseball"))
            let foot = node.position
            let view = SKView(frame: CGRect(origin: .zero, size: scene.size))
            view.presentScene(scene)
            scene.isPaused = true
            defer { view.presentScene(nil) }
            for (index, x) in [0.15, 0.5, 0.85].enumerated() {
                let timeline = MatchInputTimeline(windup: 0.3, duration: 1)
                XCTAssertTrue(scene.demonstrate(reduceMotion: false, x: x, y: 1 - x, inputTimeline: timeline))
                scene.finishBat(action: "swing", outcome: "범타", reduced: false, fieldPlay: play, completion: {})
                scene.advanceDelivery(at: timeline.contactAt - 0.00001)
                let lastPitch = ball.position
                scene.advanceDelivery(at: timeline.contactAt)
                XCTAssertFalse(ball.isHidden)
                XCTAssertEqual(ball.position.x, lastPitch.x, accuracy: 0.05)
                XCTAssertEqual(ball.position.y, lastPitch.y, accuracy: 0.05)
                XCTAssertEqual(node.position, foot)
                XCTAssertNotNil(node.warpGeometry)
                let image = try XCTUnwrap(view.texture(from: scene)?.cgImage())
                let proof = XCTAttachment(image: UIImage(cgImage: image))
                proof.name = "swing-contact-\(left ? "L" : "R")-\(index)"
                proof.lifetime = .keepAlways
                add(proof)
                scene.cancelDelivery()
                XCTAssertNil(node.warpGeometry)
                XCTAssertNil(scene.fieldHandoff)
            }
        }
    }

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
        XCTAssertEqual(sprites.cast.battingFinish, InplayForm.battingFinish(hitter.id))
        let routes = replay.backupRoutes
        let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: .init(images: [:]),
            scoreText: "IN PLAY", backupRoutes: routes, layout: .portrait)
        let bat = try XCTUnwrap(scene.childNode(withName: "//releasedBat"))
        let ids = scene.actorIDs
        var frames: [UIImage] = []
        let name = "v09-\(mode)-\(left ? "L" : "R")-\(hr ? "homer" : "single")"
        let release = hr ? 1.0 : 0.62
        if mode == "manager" {
            XCTAssertEqual(sprites.swingContact(reduced: false), left)
            XCTAssertNil(sprites.swingContact(reduced: true))
            scene.display(time: 0, finished: false)
            let barrel = HitRunArt.fieldContact(left: left, size: scene.size)
            XCTAssertEqual(scene.ballPosition.x, barrel.x, accuracy: 0.001)
            XCTAssertEqual(scene.size.height - scene.ballPosition.y, barrel.y, accuracy: 0.001)
            let startPoint = scene.ballPosition
            scene.setEffectsReduced(true)
            XCTAssertEqual(scene.ballPosition, startPoint, "저전력 효과 제한 시에도 접촉점 유지")
            scene.setEffectsReduced(false)
            let trail = InplayBallTrail.points(replay: replay, time: 0.02, size: scene.size, leftIndex: nil, swingLeft: left)
            let first = try XCTUnwrap(trail.first)
            XCTAssertEqual(first.x, barrel.x, accuracy: 0.001)
            XCTAssertEqual(first.y, barrel.y, accuracy: 0.001)
            XCTAssertEqual(replay.ballPoint(time: 0.5, size: scene.size, leftIndex: nil, swingLeft: left),
                           replay.ballPoint(time: 0.5, size: scene.size, leftIndex: nil))
        }
        for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
            var previousX = 0.0
            var departure = [Int]()
            for tick in 0...Int(min(1.6, touch) * 120) {
                let time = Double(tick) / 120
                let actors = replay.actors(sprites, time: time, reduced: false, finished: false, backupRoutes: routes)
                let actor = try XCTUnwrap(actors.first { $0.motion.hitRun != nil })
                let pose = try XCTUnwrap(actor.motion.hitRun)
                let x = pose.foot(at: actor.point, size: size).x
                XCTAssertGreaterThanOrEqual(x + 0.0001, previousX, "\(name) at \(time)")
                previousX = x
                if (33...42).contains(pose.index), departure.last != pose.index {
                    departure.append(pose.index)
                }
            }
            XCTAssertEqual(departure, Array(33...42), "타석에서 첫 디딤까지 순서대로 재생")
        }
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
            frames.append(try replayBitmap(canvas, scale: 3))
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

extension ManagerBattingSidePresentationTests {
    private func defensivePlay(power: Double, angle: Double, direction: Double,
                               third: FieldRunnerProfile? = nil) -> MatchDetailedPlay {
        let shot = MatchBattedBall.make(quality: 0.4, contact: 50, power: power, bunt: false,
            speedDraw: 0.5, angleDraw: angle, directionDraw: direction)
        let runners: [FieldRunnerProfile?] = [nil, nil, third]
        let batter = FieldRunnerProfile(speed: 20)
        var play = shot.kind.airborne
            ? DetailedFieldRules.resolveFly(half: 0, order: 0, landing: shot.landing, flight: shot.flight,
                runners: runners, batter: batter, outs: 0, stats: nil, defending: false, ownBatter: false, relayEnabled: true)
            : DetailedFieldRules.resolve(half: 0, order: 0, landing: shot.landing, flight: shot.flight,
                runners: runners, batter: batter, outs: 0, stats: nil, defending: false, ownBatter: false, doublePlayEnabled: true)
        play.battedBall = shot
        play.version = 5
        play.ball = shot.nodes + play.ball.filter { $0.at > shot.flight }
        return play
    }

    // Draw the same SwiftUI test frames into CPU memory. The simulator's shared
    // surface notification path is unsupported during repeated Canvas captures.
    private func replayBitmap<Content: View>(_ content: Content, scale: CGFloat) throws -> UIImage {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        var output: UIImage?
        renderer.render(rasterizationScale: scale) { size, draw in
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let bitmap = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return }
            bitmap.scaleBy(x: scale, y: scale)
            draw(bitmap)
            output = bitmap.makeImage().map { UIImage(cgImage: $0, scale: scale, orientation: .up) }
        }
        return try XCTUnwrap(output)
    }

    func testFiveDefensiveClipsUseSavedClockAndProjectedContacts() async throws {
        let plays: [(FieldingMotion.Technique, MatchDetailedPlay)] = [
            (.ground, defensivePlay(power: 50, angle: 0.05, direction: 0.23)),
            (.backhand, defensivePlay(power: 30, angle: 0.05, direction: 0)),
            (.high, defensivePlay(power: 60, angle: 0.82, direction: 0.44)),
            (.slide, defensivePlay(power: 60, angle: 0.76, direction: 0.48)),
            (.dive, defensivePlay(power: 70, angle: 0.75, direction: 0.24))
        ]
        for (technique, original) in plays {
            let play = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(original))
            try play.validate()
            let catchPose = try XCTUnwrap(FieldingMotion.pose(play, time: play.pickupAt), technique.rawValue)
            XCTAssertEqual(catchPose.technique, technique)
            XCTAssertEqual(catchPose.frame, 8)
            let replay = InplayReplay.field(play), routes = replay.backupRoutes
            let sprites = FieldReplaySprites(appearance: PlayerAppearance.creationDefault.wearing(teamID: "pro-stars"),
                jerseyNumber: 27, ownPosition: DetailedFieldRules.names[play.fielder],
                throwingHand: "right", ownTeamFielding: true)
            let requests = await sprites.requests(duration: replay.duration, reduced: false, layout: .portrait,
                actorsAt: { replay.actors(sprites, time: $0, reduced: false, finished: false, backupRoutes: routes) })
            let selected = try XCTUnwrap(requests).filter { $0.value.frame.file == FieldingArt.file }
            XCTAssertGreaterThan(selected.count, 12)
            let rendered = await FieldRasterArt.prepare(selected)
            let prepared = try XCTUnwrap(rendered)
            XCTAssertEqual(prepared.images.count, selected.count)
            let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: prepared,
                scoreText: "IN PLAY", stadium: StadiumIdentity(homeTeamID: "pro-stars"), backupRoutes: routes, layout: .portrait)
            let size = scene.size
            XCTAssertEqual(size, InplayFieldLayout.portrait.sceneSize)
            let ground = play.releaseAt > play.pickupAt
            let end = min(play.duration, play.releaseAt + 0.40)
            let begin = max(0, play.pickupAt - 0.47)
            var previousFrame = -1
            var observed: [(Double, CGPoint)] = []
            for tick in 0...Int((end - begin) * 120) {
                let time = begin + Double(tick) / 120
                let motion = FieldSpriteAnimation.motion(play, index: play.fielder, time: time)
                let pose = try XCTUnwrap(motion.defense)
                XCTAssertEqual(pose.technique, technique)
                XCTAssertGreaterThanOrEqual(pose.frame, previousFrame)
                previousFrame = pose.frame
                scene.display(time: time, finished: false)
                observed.append((time, scene.ballPosition))
                guard time >= play.pickupAt, !ground || time <= play.releaseAt else { continue }
                let at = FieldNode.sample(play.fielders[play.fielder], at: time)
                let foot = InplayFieldProjection.point(at, size: size)
                let unit = InplayFieldProjection.actorScale(at, size: size)
                for left in [false, true] {
                    let contact = try XCTUnwrap(FieldRasterArt.contact(motion, kind: "fielder", left: left,
                                                                      hand: motion.ballInThrowingHand))
                    let ball = FieldBallPresentation.point(play, time: time, size: size, leftIndex: left ? play.fielder : nil)
                    XCTAssertEqual(ball.x, foot.x + contact.x * unit, accuracy: 0.01)
                    XCTAssertEqual(ball.y, foot.y + contact.y * unit, accuracy: 0.01)
                }
            }
            for (time, point) in observed.reversed() {
                scene.display(time: time, finished: false)
                XCTAssertEqual(scene.ballPosition, point)
            }
            let times = [play.pickupAt - 0.27, play.pickupAt, play.pickupAt + 0.15,
                         ground ? play.releaseAt : play.pickupAt + 0.34]
            var frames: [UIImage] = []
            for time in times {
                let actors = replay.actors(sprites, time: time, reduced: false, finished: false, backupRoutes: routes)
                let actor = actors[play.fielder], motion = actor.motion
                let sample = try XCTUnwrap(FieldRasterArt.samples(motion, kind: actor.kind, left: false).first)
                XCTAssertEqual(sample.frame.action, technique.rawValue)
                let point = InplayFieldProjection.point(actor.point, size: size)
                let scale = InplayFieldProjection.actorScale(actor.point, size: size)
                let ball = FieldBallPresentation.point(play, time: time, size: size, leftIndex: nil)
                scene.display(time: time, finished: false)
                XCTAssertEqual(scene.actorPositions[play.fielder].x, point.x, accuracy: 0.001)
                XCTAssertEqual(scene.actorPositions[play.fielder].y, size.height - point.y, accuracy: 0.001)
                XCTAssertEqual(scene.ballPosition.x, ball.x, accuracy: 0.001)
                XCTAssertEqual(scene.ballPosition.y, size.height - ball.y, accuracy: 0.001)
                if time >= play.pickupAt {
                    let throwing = ground && time >= play.pickupAt + (play.releaseAt - play.pickupAt) * 5 / 14
                    XCTAssertEqual(motion.ballInThrowingHand, throwing)
                    for left in [false, true] {
                        let offset = try XCTUnwrap(FieldRasterArt.contact(motion, kind: "fielder", left: left, hand: throwing))
                        let actual = FieldBallPresentation.point(play, time: time, size: size, leftIndex: left ? play.fielder : nil)
                        XCTAssertEqual(actual.x, point.x + offset.x * scale, accuracy: 0.01)
                        XCTAssertEqual(actual.y, point.y + offset.y * scale, accuracy: 0.01)
                    }
                }
                let projected = CGPoint(x: 96 + (ball.x - point.x) * 4 / scale, y: 136 + (ball.y - point.y) * 4 / scale)
                let canvas = Canvas { context, _ in
                    _ = FieldRasterArt.draw(in: context, at: CGPoint(x: 96, y: 136), scale: 4, motion: motion,
                        kind: "fielder", kit: 0x233976, skin: actor.colors.skin, hair: actor.colors.hair, number: 27,
                        left: false, selected: false, out: false, style: sprites.appearance.uniformStyle, prepared: prepared)
                    let ballRect = CGRect(x: projected.x - 5, y: projected.y - 5, width: 10, height: 10)
                    context.fill(Path(ellipseIn: ballRect), with: .color(.white))
                }.frame(width: 192, height: 156).background(Color(red: 0.23, green: 0.49, blue: 0.35))
                frames.append(try replayBitmap(canvas, scale: 2))
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let strip = UIGraphicsImageRenderer(size: CGSize(width: 768, height: 156), format: format).image { _ in
                for (i, frame) in frames.enumerated() { frame.draw(at: CGPoint(x: 192 * i, y: 0)) }
            }
            let proof = XCTAttachment(image: strip)
            proof.name = "defense-five-" + technique.rawValue
            proof.lifetime = .keepAlways
            add(proof)
            XCTAssertEqual(play, original)
        }
    }

    func testDefensiveClipsExcludeMissesLegacyAndTagUpThrows() throws {
        var miss = defensivePlay(power: 60, angle: 0.74, direction: 0.47)
        XCTAssertEqual(miss.fly?.caught, false)
        XCTAssertNil(FieldingMotion.pose(miss, time: miss.pickupAt))
        miss.battedBall = nil
        XCTAssertNil(FieldingMotion.pose(miss, time: miss.pickupAt))
        var ground = defensivePlay(power: 30, angle: 0.05, direction: 0)
        let before = FieldBallPresentation.point(ground, time: ground.pickupAt - 0.001, size: .init(width: 390, height: 585), leftIndex: nil)
        let caught = FieldBallPresentation.point(ground, time: ground.pickupAt, size: .init(width: 390, height: 585), leftIndex: nil)
        XCTAssertLessThan(hypot(before.x - caught.x, before.y - caught.y), 1)
        ground.battedBall = nil
        XCTAssertNil(FieldingMotion.pose(ground, time: ground.pickupAt))
        let tag = defensivePlay(power: 70, angle: 0.75, direction: 0.24, third: FieldRunnerProfile(speed: 100))
        XCTAssertGreaterThan(tag.releaseAt, tag.pickupAt)
        XCTAssertEqual(FieldingMotion.pose(tag, time: tag.pickupAt)?.technique, .high)
        XCTAssertNil(FieldingMotion.pose(tag, time: tag.releaseAt))
        let opposite = defensivePlay(power: 70, angle: 0.75, direction: 0.76)
        let pose = try XCTUnwrap(FieldingMotion.pose(opposite, time: opposite.pickupAt))
        XCTAssertEqual(pose.technique, .dive)
        XCTAssertFalse(pose.mirrored)
    }

    func testRecordedManagerFieldingPreservesGameAndReplaysSameTechnique() throws {
        let template = try game(recorded: true)
        for seed in 17...23 {
            var live = try ManagerMatchEngine.make(fixture: template.fixture, home: template.home, away: template.away,
                rules: template.rules, seed: UInt64(seed))
            for _ in 0..<48 where !live.complete {
                try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
                guard let play = live.events.last?.presentation?.play,
                      let pose = FieldingMotion.pose(play, time: play.pickupAt) else { continue }
                let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
                let event = try XCTUnwrap(saved.events.last)
                let stored = try XCTUnwrap(event.presentation?.play)
                let home = !event.half.isMultiple(of: 2)
                let cast = InplayCast.manager(game: saved, event: event, batting: home ? saved.home : saved.away,
                    defending: home ? saved.away : saved.home)
                let replay = InplayReplay.field(stored)
                let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 17,
                    ownPosition: nil, throwingHand: "right", ownTeamFielding: true, cast: cast)
                let actors = replay.actors(sprites, time: stored.pickupAt, reduced: false, finished: false, backupRoutes: replay.backupRoutes)
                XCTAssertEqual(actors[stored.fielder].motion.defense, pose)
                XCTAssertEqual(saved, live)
                try saved.validate()
                return
            }
        }
        XCTFail("저장된 감독 경기에서 적용 가능한 수비 동작을 찾지 못함")
    }
}

extension ManagerBattingSidePresentationTests {
    // Check the composited actor, before the shadow, separate ball and discarded bat
    // could hide a disconnected part. A diagonal contact alone won't survive scaling.
    private func assertSingleSilhouette(_ image: UIImage, _ name: String,
                                        file: StaticString = #filePath, line: UInt = #line) throws {
        let cg = try XCTUnwrap(image.cgImage)
        let data = try XCTUnwrap(cg.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        XCTAssertEqual(cg.bitsPerPixel, 32)
        let stride = cg.width + 2
        var mask = [Bool](repeating: false, count: stride * (cg.height + 2))
        var count = 0
        for y in 0..<cg.height {
            for x in 0..<cg.width where bytes[y * cg.bytesPerRow + 4 * x + 3] > 127 {
                mask[(y + 1) * stride + x + 1] = true
                count += 1
            }
        }
        let first = try XCTUnwrap(mask.firstIndex(of: true), name, file: file, line: line)
        var stack = [first]
        mask[first] = false
        let offsets = [-1, 1, -stride, stride]
        while let index = stack.popLast() {
            count -= 1
            for delta in offsets where mask[index + delta] {
                mask[index + delta] = false
                stack.append(index + delta)
            }
        }
        XCTAssertEqual(count, 0, "Detached sprite pixels in \(name)", file: file, line: line)
    }

    func testEveryFieldingPoseKeepsOneConnectedBody() async throws {
        var requests: [String: FieldRasterArt.Request] = [:]
        for technique in FieldingMotion.Technique.allCases {
            for frame in 0..<28 {
                let pose = FieldingMotion(technique: technique, frame: frame, mirrored: false)
                let sample = try XCTUnwrap(FieldingArt.sample(pose, left: false))
                let request = FieldRasterArt.Request(sample: sample, kit: 0x174469, skin: 0xb67945, hair: 0x251928,
                    number: 27, back: false, style: nil, cut: 0)
                requests[request.key] = request
            }
        }
        XCTAssertEqual(requests.count, 140)
        let prepared = await FieldRasterArt.prepare(requests)
        let images = try XCTUnwrap(prepared).images
        XCTAssertEqual(images.count, requests.count)
        for (key, image) in images { try assertSingleSilhouette(image, key) }
    }

    func testFieldersAndCatchersKeepConnectedBodiesAndPaintedContactsInEveryDirection() async throws {
        let manifest = try XCTUnwrap(FieldRasterArt.manifest)
        let appearance = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        let colors = InplayColors(appearance)
        var requests: [String: FieldRasterArt.Request] = [:]
        for kind in ["fielder", "catcher"] {
            for direction in FieldRasterArt.directions {
                let sheet = try XCTUnwrap(manifest.kinds[kind]?[direction])
                let rear = kind == "fielder" && direction == "n"
                for frame in sheet.frames {
                    let sample = FieldRasterArt.Sample(frame: frame, weight: 1, unit: 24 / (frame.referenceHeight ?? sheet.referenceHeight),
                                                       mirrored: false, rearFacing: rear)
                    let request = FieldRasterArt.Request(sample: sample, kit: appearance.uniformColor,
                        skin: colors.skin, hair: colors.hair, number: 27, back: rear,
                        style: appearance.uniformStyle, cut: colors.cut)
                    requests[request.key] = request
                }
            }
        }
        let fielders = 8 * 25 + 2 + 2 * 11 // Includes diagonal plants and both glove sides at the bag.
        let catchers = 8 * 14 + 2 * 12 // Includes both glove sides at home.
        XCTAssertEqual(requests.count, fielders + catchers)
        let prepared = await FieldRasterArt.prepare(requests)
        let images = try XCTUnwrap(prepared).images
        XCTAssertEqual(images.count, requests.count)
        for (key, request) in requests {
            let image = try XCTUnwrap(images[key])
            try assertSingleSilhouette(image, key)
            let cg = try XCTUnwrap(image.cgImage)
            let data = try XCTUnwrap(cg.dataProvider?.data)
            let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
            for point in [request.frame.hand, request.frame.glove] {
                let x = Int(point[0].rounded()), y = Int(point[1].rounded())
                guard (0..<cg.width).contains(x), (0..<cg.height).contains(y) else {
                    XCTFail("Contact outside frame: \(key)")
                    continue
                }
                XCTAssertGreaterThan(bytes[y * cg.bytesPerRow + 4 * x + 3], 127, key)
            }
        }
    }

    func testSwingAndRunKeepHairCollarAndUniformConnectedInBothBoxes() throws {
        var turns: [UIImage] = []
        for cut in [0, 4] {
            var look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
            look.hairStyle = cut
            for left in [false, true] {
                // 107 is the dropped bat, 108 is the settled runner.
                for index in 0...108 where index != 107 {
                    let pose = HitRunFrame(left: left, index: index)
                    let art = try XCTUnwrap(HitRunArt.resolve(pose, appearance: look, number: 24))
                    try assertSingleSilhouette(art.image, "cut \(cut), left \(left), frame \(index)")
                    if index == 16 {
                        let distant = art.pixels.sampled(.half).texture
                        XCTAssertEqual(distant.filteringMode, .nearest)
                        XCTAssertFalse(distant === art.texture)
                        XCTAssertEqual(art.texture.filteringMode, .nearest)
                    }
                    if left && (35...40).contains(index) { turns.append(art.image) }
                }
            }
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let strip = UIGraphicsImageRenderer(size: CGSize(width: 960, height: 288), format: format).image { context in
            UIColor(red: 0.24, green: 0.48, blue: 0.37, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 960, height: 288))
            context.cgContext.interpolationQuality = .none
            for (i, image) in turns.enumerated() {
                image.draw(at: CGPoint(x: (i % 6) * 160, y: (i / 6) * 144))
            }
        }
        let proof = XCTAttachment(image: strip)
        proof.name = "left-hitter-helmet-turn"
        proof.lifetime = .keepAlways
        add(proof)
    }
}

extension ManagerBattingSidePresentationTests {
    func testReactionManagerUsesOnlyEventTimeLineupScoreAndExistingReceipt() throws {
        var live = try game(recorded: true)
        for _ in 0..<90 where !live.complete {
            try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
        }
        let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
        var strikeouts = 0, hits = 0
        for event in saved.events {
            let pose = InplayReaction.manager(saved, event: event)
            let end = try XCTUnwrap(event.presentation).stopAt
            XCTAssertNil(InplayReaction.managerProgress(event, elapsed: -1))
            XCTAssertNil(InplayReaction.managerProgress(event, elapsed: end + 0.6))
            if event.outcome == .strikeout {
                strikeouts += 1
                XCTAssertNil(InplayReaction.managerProgress(event, elapsed: 0))
                XCTAssertNotNil(InplayReaction.managerProgress(event, elapsed: 1))
                XCTAssertEqual(pose?.pose, event.basesBefore.dropFirst().contains { $0 != nil } ? .frustration : .strikeout)
                XCTAssertEqual(pose?.left, !event.half.isMultiple(of: 2))
            } else if event.outcome.hitBases > 0 && (event.outcome == .homeRun || event.basesAfter.contains(event.batterID)) {
                hits += 1
                XCTAssertNil(InplayReaction.managerProgress(event, elapsed: end - 0.01))
                XCTAssertNotNil(InplayReaction.managerProgress(event, elapsed: end + 0.24))
                if let partner = pose?.partner {
                    XCTAssertTrue(event.scored.map(\.uuidString).contains(partner.id))
                    XCTAssertNotEqual(partner.id, event.batterID.uuidString)
                }
            } else {
                if event.outcome == .walk { XCTAssertNil(pose) }
                continue
            }
            XCTAssertEqual(pose?.player.id, event.batterID.uuidString)
        }
        XCTAssertGreaterThan(strikeouts, 0)
        XCTAssertGreaterThan(hits, 0)
        XCTAssertEqual(live, saved)
        try saved.validate()
    }

    func testReactionCareerRunnerAndHomerRespectScoreAndTeammateAvailability() throws {
        let own = InplayIdentity(id: "batter", appearance: .creationDefault, number: 24)
        let mate = InplayIdentity(id: "runner", appearance: .creationDefault, number: 7)
        let cast = InplayCast(runners: [own.id: own, mate.id: mate])
        let batter = FieldRunnerProfile(speed: 100, own: true, id: own.id)
        let runner = FieldRunnerProfile(speed: 100, id: mate.id)
        let hit = DetailedFieldRules.resolve(half: 1, order: 0, landing: FieldPoint(x: -16, y: 37), flight: 1,
            runners: [nil,nil,nil], batter: batter, outs: 0, stats: nil, defending: false, ownBatter: true)
        XCTAssertEqual(InplayReaction.field(hit, cast: cast)?.pose, .nod)
        XCTAssertNil(InplayReaction.field(hit, cast: InplayCast()))
        var homer = MatchHomeRun(half: 1, order: 0, seed: 42, power: 80, quality: 1, directionOffset: 0,
            before: [nil,runner,nil], batter: batter, defenderSpeeds: Array(repeating: 60, count: 9))
        XCTAssertEqual(InplayReaction.homeRun(homer, cast: cast)?.pose, .homer)
        homer.scoreBefore = .init(home: 3, away: 4)
        let reopened = try JSONDecoder().decode(MatchHomeRun.self, from: JSONEncoder().encode(homer))
        let reaction = try XCTUnwrap(InplayReaction.homeRun(reopened, cast: cast))
        XCTAssertEqual(reaction.pose, .highFive)
        XCTAssertEqual(reaction.partner, mate)
        XCTAssertEqual(InplayReaction.homeRun(homer, cast: InplayCast(runners: [own.id: own]))?.pose, .homer)
        XCTAssertEqual(reopened, homer)
    }

    func testReactionFieldErrorAndDivingCatchKeepOriginalFielderAndLedger() throws {
        let cast = InplayCast(defense: Dictionary(uniqueKeysWithValues: DetailedFieldRules.names.enumerated().map {
            ($0.element, InplayIdentity(id: $0.element, appearance: .creationDefault, number: $0.offset + 1))
        }))
        for scenario in [FieldVerificationScenario.fieldError, .throwError] {
            let play = try scenario.make()
            let error = try XCTUnwrap(play.misplay)
            let saved = play
            let reaction = try XCTUnwrap(InplayReaction.field(play, cast: cast))
            XCTAssertEqual(reaction.player.id, DetailedFieldRules.names[error.fielder])
            XCTAssertEqual(reaction.pose, error.recoverer == error.fielder ? .reset : .regroup)
            XCTAssertEqual(saved, play)
        }
        let dive = defensivePlay(power: 70, angle: 0.75, direction: 0.24)
        let result = try XCTUnwrap(InplayReaction.field(dive, cast: cast))
        XCTAssertEqual(result.pose, .catchFist)
        XCTAssertEqual(result.player.id, DetailedFieldRules.names[dive.fielder])
        XCTAssertNil(InplayReaction.field(try FieldVerificationScenario.groundOut.make(), cast: cast))
    }

    func testReactionAllDotTracksAndMirroredJerseysLoadFromBundle() throws {
        let player = InplayIdentity(id: "7", appearance: .creationDefault, number: 27)
        XCTAssertEqual(ReactionArt.turf.count, 5)
        for pose in InplayReaction.Pose.allCases {
            for frame in 0..<16 {
                let image = try XCTUnwrap(ReactionArt.cel(player, row: pose.rawValue, frame: frame, left: pose.backdrop == 2))
                XCTAssertEqual(image.size, CGSize(width: 144, height: 100))
                if let mate = pose.teammateRow { XCTAssertNotNil(ReactionArt.cel(player, row: mate, frame: frame)) }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testReactionTieNeedsActualRBIAndOnlyUsesTheScoringTeammate() throws {
        let hitter = InplayIdentity(id: "24", appearance: .creationDefault, number: 24)
        let mate = InplayIdentity(id: "7", appearance: .creationDefault, number: 7)
        let cast = InplayCast(runners: [hitter.id: hitter, mate.id: mate])
        let runner = FieldRunnerProfile(speed: 100, id: mate.id)
        var play = DetailedFieldRules.resolve(half: 1, order: 0, landing: FieldPoint(x: -16, y: 37), flight: 1,
            runners: [nil,nil,runner], batter: FieldRunnerProfile(speed: 100, own: true, id: hitter.id),
            outs: 0, stats: nil, defending: false, ownBatter: true)
        XCTAssertEqual(play.rbi, 1)
        XCTAssertEqual(InplayReaction.field(play, cast: cast)?.pose, .fist)
        var before = InplayIntegrationTests().makeMatch()
        before.half = 1
        before.awayScore = 1
        before.runnerProfiles = [nil, nil, runner]
        var after = before
        after.homeScore = 1
        after.runnerProfiles = play.afterRunners
        play.review = MatchFieldReview(before: MatchPitchState(before), after: MatchPitchState(after))
        XCTAssertEqual(InplayReaction.field(play, cast: cast), InplayReaction(pose: .salute, player: hitter, partner: mate))
        XCTAssertEqual(InplayReaction.field(play, cast: InplayCast(runners: [hitter.id: hitter]))?.pose, .fist)
        let landing = play.landing
        play.review?.ruling = MatchFieldRuling(kind: .foul, at: 1, point: landing)
        XCTAssertNil(InplayReaction.field(play, cast: cast))
    }
}

extension ManagerBattingSidePresentationTests {
    func testBallparkMotionAnchorsAndPitchCancellation() throws {
        for phase in [0.0, 1] {
            let sample = BallparkMotion(phase)
            XCTAssertEqual(sample.mitt, .zero)
            XCTAssertEqual(sample.lead(1), 0)
            XCTAssertEqual(sample.crouch(4), 0)
        }
        XCTAssertGreaterThan(BallparkMotion(0.26).sign, 0.9)
        XCTAssertNotEqual(BallparkMotion(0.51).crouch(2), BallparkMotion(0.51).crouch(4))
        XCTAssertLessThan(BallparkMotion(0.5).lead(1), 0)
        XCTAssertGreaterThan(BallparkMotion(0.5).lead(3), 0)
        XCTAssertEqual(BallparkMotion.signal(-0.05), 0)
        XCTAssertEqual(BallparkMotion.signal(0.23), 1)
        XCTAssertEqual(BallparkMotion.signal(0.63), 0)

        let scene = BallparkScene(size: CGSize(width: 320, height: 400))
        scene.configure(hand: "right", kit: 1)
        scene.enableLivePitch(reduced: false)
        let venue = StadiumIdentity(homeTeamID: "kbo-0")
        scene.setStadium(venue)
        XCTAssertFalse(try XCTUnwrap(scene.childNode(withName: "plateUmpire")).isHidden)
        let fixed = try XCTUnwrap(MatchStadiumBackdropArt.art(stadium: venue, role: .pitcher))
        let live = try XCTUnwrap(MatchStadiumBackdropArt.art(stadium: venue, role: .pitcher, separateUmpire: true))
        XCTAssertFalse(fixed === live)
        let runner = FieldRunnerProfile(speed: 70, own: true)
        scene.setLead(runner, base: 2, battingOwn: false, appearance: .init(kit: 1), number: 24)
        XCTAssertNil(scene.childNode(withName: "automaticRunner-2"))
        scene.setLead(runner, base: 1, battingOwn: true, appearance: .init(kit: 1), number: 24)
        let lead = try XCTUnwrap(scene.childNode(withName: "leadRunner-1"))
        let anchor = lead.position
        scene.preparePitch(phase: ManualMatchRules.releaseCenter * 0.5, reduced: false)
        XCTAssertNotEqual(lead.position, anchor)
        scene.cancelDelivery()
        XCTAssertEqual(lead.position, anchor)
        scene.enableLivePitch(reduced: true)
        scene.preparePitch(phase: ManualMatchRules.releaseCenter * 0.5, reduced: true)
        XCTAssertEqual(lead.position, anchor)
        XCTAssertEqual(scene.children.filter { $0.name == "plateUmpire" }.count, 1)
        scene.setLead(nil, base: 1, battingOwn: true, appearance: .init(kit: 1), number: 24)
        XCTAssertNil(scene.childNode(withName: "leadRunner-1"))
    }

    func testBroadcastAutomaticContactRequiresNormalSpeedAndANewPlay() {
        for live in [true, false] {
            for reduced in [true, false] {
                for speed in [1, 2, 4] {
                    for enabled in [true, false] {
                        XCTAssertEqual(BroadcastClip.allowsSlow(enabled: enabled, reduced: reduced, speed: speed, live: live),
                                       live && !reduced && speed == 1 && enabled)
                    }
                }
            }
        }
    }

    func testBroadcastShowsOneRunAtEachHomeTouchAndFreezesTheReplayScore() throws {
        let batting = FieldRunnerProfile(speed: 100, own: true, id: "B")
        let runner = FieldRunnerProfile(speed: 100, id: "R")
        var hr = MatchHomeRun(half: 15, order: 1, seed: 42, power: 80, quality: 1, directionOffset: 0,
            before: [nil,runner,nil], batter: batting, defenderSpeeds: Array(repeating: 60, count: 9))
        func clip() -> BroadcastClip {
            .player(row: .init(half: hr.half, order: hr.order, title: "홈런", detail: "", tags: [], play: .homeRun(hr)),
                    careerName: "김성민")
        }
        XCTAssertNil(clip().before)
        XCTAssertTrue(clip().contacts.isEmpty)
        hr.scoreBefore = .init(home: 1, away: 2)
        let replay = clip()
        let first = try XCTUnwrap(replay.clock.scoringTimes.first)
        let last = try XCTUnwrap(replay.clock.scoringTimes.last)
        XCTAssertLessThan(first, last)
        XCTAssertEqual(replay.score(at: first - 0.001, slow: false)?.home, 1)
        XCTAssertEqual(replay.score(at: first, slow: false)?.home, 2)
        XCTAssertEqual(replay.score(at: last - 0.001, slow: false)?.home, 2)
        XCTAssertEqual(replay.score(at: last, slow: false)?.home, 3)
        XCTAssertEqual(replay.contacts, [.init(time: last, label: "역전 · 홈인")])
        XCTAssertEqual(replay.score(at: 0, slow: true), replay.after)
        XCTAssertEqual(replay.contribution, "김성민 · 홈런 · 2타점")
        XCTAssertEqual(replay.after?.result(isHome: true), "승리")
        XCTAssertEqual(replay.after?.result(isHome: false), "패배")
        XCTAssertEqual(BroadcastClip.Score(away: 2, home: 2).result(isHome: false), "무승부")
    }

    func testBroadcastDoesNotAnnounceCatchBeforeTheRecordedOut() throws {
        let play = defensivePlay(power: 70, angle: 0.75, direction: 0.24)
        XCTAssertNotEqual(BroadcastClip.commentary(play, at: play.pickupAt - 0.01), "호수비로 잡아냅니다")
        XCTAssertEqual(BroadcastClip.commentary(play, at: max(play.outAt, play.pickupAt)), "호수비로 잡아냅니다")
        let error = try FieldVerificationScenario.fieldError.make()
        XCTAssertNil(BroadcastClip.commentary(error, at: error.duration))
    }

    func testBallparkConfirmedCatchAndNoFalseGlove() throws {
        let play = defensivePlay(power: 70, angle: 0.75, direction: 0.24), original = play
        XCTAssertTrue(BallparkMotion.greatCatch(play))
        let beats = BallparkMotion.field(play, close: true, stop: play.duration)
        XCTAssertEqual(beats.filter { $0.sound == .catchBall }.map(\.at), [play.pickupAt])
        XCTAssertTrue(beats.contains { $0.sound == .stands && $0.at < play.pickupAt })
        XCTAssertFalse(BallparkMotion.field(play, close: false, stop: play.duration).contains { $0.sound == .stands })
        let error = try FieldVerificationScenario.fieldError.make()
        let ground = try FieldVerificationScenario.groundOut.make()
        for other in [error, ground] {
            XCTAssertFalse(BallparkMotion.greatCatch(other))
            XCTAssertFalse(BallparkMotion.field(other, close: true, stop: other.duration).contains { $0.sound == .catchBall })
        }
        XCTAssertEqual(original, play)
    }

    func testBallparkSpritesAndAudioHeadroom() throws {
        for row in BallparkArt.Row.allCases {
            var frames = Set<Data>()
            for i in 0..<8 {
                let art = try XCTUnwrap(BallparkArt.image(row, Double(i) / 7))
                XCTAssertEqual(art.size, row.cell.size)
                frames.insert(try XCTUnwrap(art.pngData()))
            }
            XCTAssertEqual(frames.count, 8)
        }
        for cue in [GameSoundCue.cleat, .fabric, .stands, .applause] {
            let wave = try XCTUnwrap(GameSoundPCM.data(for: cue))
            XCTAssertEqual(wave, GameSoundPCM.data(for: cue))
            XCTAssertEqual(String(decoding: wave.prefix(4), as: UTF8.self), "RIFF")
            let pcm = wave.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            XCTAssertEqual(pcm.map { abs(Int($0)) }.max(), 24000)
            if cue == .applause { XCTAssertTrue(pcm.prefix(4400).allSatisfy { $0 == 0 }) }
            XCTAssertEqual(GameAudioOutput.effectVolume(0, for: cue), 0)
            XCTAssertLessThan(GameAudioOutput.effectVolume(1, for: cue), GameAudioOutput.effectVolume(1, for: .catchBall))
        }
    }

    func testBallparkSpectatorUsesOnlyPitchPrefixAndResolvedFly() throws {
        var live = try game(recorded: true)
        for _ in 0..<90 where !live.complete {
            try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
        }
        let original = live
        let events = live.events.filter { $0.presentation != nil && !$0.pitches.isEmpty }
        var caught = 0
        for event in events {
            let beats = ManagerSpectatorPlayback.parkBeats(event, close: true)
            XCTAssertEqual(beats.filter { $0.sound == .fabric }.count, event.pitches.count)
            for beat in beats {
                XCTAssertTrue(beat.crossed(from: beat.at - 0.01, to: beat.at))
                XCTAssertFalse(beat.crossed(from: beat.at, to: beat.at + 0.1))
                XCTAssertFalse(beat.crossed(from: beat.at + 0.1, to: beat.at))
                XCTAssertFalse(beat.crossed(from: 0, to: beat.at + 1))
            }
            if let play = event.presentation?.play, play.fly?.caught == true, event.outsAdded > 0 {
                let end = ManagerSpectatorPlayback.totalDuration(of: event)
                let glove = try XCTUnwrap(beats.first { $0.sound == .catchBall })
                XCTAssertLessThanOrEqual(glove.at, end)
                XCTAssertEqual(beats.filter { $0.sound == .applause }.map(\.at), [end])
                caught += 1
            } else {
                XCTAssertFalse(beats.contains { $0.sound == .applause })
            }
        }
        XCTAssertGreaterThan(caught, 0)
        XCTAssertEqual(live, original)
    }
}

extension ManagerBattingSidePresentationTests {
    func testFormsUseStableRoleIDsAndKeepUnidentifiedPlayersOnTheOriginalTrack() {
        for (last, expected) in [("3", InplayForm.basic), ("7", .compact), ("1", .loaded)] {
            let id = "AD550000-0000-4000-8000-00000000000" + last
            for team in ["kbo-0", "kbo-3"] {
                let player = InplayIdentity.career(id, teamID: team)
                XCTAssertEqual(InplayForm.pitching(player.id), expected)
                XCTAssertEqual(InplayForm.batting(player.id), expected)
            }
        }
        let id = "AD550000-0000-4000-8000-000000000002"
        XCTAssertEqual(InplayForm.pitching(id), .loaded)
        XCTAssertEqual(InplayForm.batting(id), .compact)
        XCTAssertEqual(InplayForm.pitching(nil), .basic)
        XCTAssertEqual(InplayForm.batting(""), .basic)
    }

    func testFormChangesDeliveryPixelsAndTrackingBeforePlantOnlyInBothCameras() throws {
        let look = PlayerAppearance(kit: 1).wearing(teamID: "kbo-3", away: true)
        for role in [PlayerRole.pitcher, .batter] {
            for hand in ["right", "left"] {
                let clips = try InplayForm.allCases.map { form in
                    try XCTUnwrap(FullBodyPitcherArt.prepareGame(role: role, appearance: look, number: 18,
                                                               hand: hand, opponent: nil, form: form))
                }
                let times = try XCTUnwrap(clips[0].refined).progress
                let plant = try XCTUnwrap(times.firstIndex(of: 0.88))
                let release = try XCTUnwrap(times.firstIndex(of: 1))
                let lifts = clips.map { $0.camera.frames[27].leadFoot }
                XCTAssertEqual(Set(lifts).count, 3)
                let pictures = try clips.map { try XCTUnwrap(UIImage(cgImage: $0.textures[27].cgImage()).pngData()) }
                XCTAssertEqual(Set(pictures).count, 3)
                for clip in clips.dropFirst() {
                    XCTAssertEqual(clip.refined?.progress, times)
                    for index in plant..<times.count {
                        let actual = clip.camera.frames[index], expected = clips[0].camera.frames[index]
                        XCTAssertEqual(actual.hand, expected.hand)
                        XCTAssertEqual(actual.rearFoot, expected.rearFoot)
                        XCTAssertEqual(actual.leadFoot, expected.leadFoot)
                    }
                    XCTAssertEqual(UIImage(cgImage: clip.textures[release].cgImage()).pngData(),
                                   UIImage(cgImage: clips[0].textures[release].cgImage()).pngData())
                }
            }
        }
    }

    func testManagerWindupCacheSeparatesIdenticalKitsAndKeepsReleaseAndPivot() async throws {
        let look = PlayerAppearance.creationDefault.wearing(teamID: "kbo-3")
        var deliveries: [FullBodyPitcherArt.FieldDelivery] = []
        for form in InplayForm.allCases {
            let result = await FullBodyPitcherArt.prepareField(appearance: look, form: form)
            deliveries.append(try XCTUnwrap(result))
        }
        let lifts = try deliveries.map { try XCTUnwrap($0.image(at: 0.52).pngData()) }
        XCTAssertEqual(Set(lifts).count, 3)
        for delivery in deliveries.dropFirst() {
            XCTAssertEqual(delivery.pivot, deliveries[0].pivot)
            XCTAssertEqual(delivery.release, deliveries[0].release)
            XCTAssertEqual(delivery.poses.map(\.time), deliveries[0].poses.map(\.time))
            XCTAssertEqual(delivery.image(at: 1).pngData(), deliveries[0].image(at: 1).pngData())
        }
    }

    func testBothBoxesKeepSilhouettesAndShareTheTurnContactAndRun() throws {
        for cut in [0, 4] {
            var look = PlayerAppearance.creationDefault.wearing(teamID: "kbo-0")
            look.hairStyle = cut
            for left in [false, true] {
                for index in Array(0...16) + [17, 26, 43, 108] {
                    let frame = HitRunFrame(left: left, index: index)
                    let sprites = try InplayForm.allCases.map { form in
                        try XCTUnwrap(HitRunArt.resolve(frame, appearance: look, number: 24, form: form))
                    }
                    if index < 12 {
                        for sprite in sprites {
                            try assertSingleSilhouette(sprite.image, "cut \(cut) left \(left) index \(index)")
                        }
                        if index == 6 {
                            let pixels = try sprites.map { try XCTUnwrap($0.image.pngData()) }
                            XCTAssertEqual(Set(pixels).count, 3)
                        }
                    } else {
                        // NSCache may evict the shared pose between forms. Compare what the player sees.
                        let original = try XCTUnwrap(sprites[0].image.pngData())
                        for sprite in sprites.dropFirst() {
                            XCTAssertEqual(try XCTUnwrap(sprite.image.pngData()), original,
                                           "cut \(cut) left \(left) index \(index)")
                        }
                    }
                }
            }
        }
    }

    func testChangingBattersUpdatesTheLiveSpriteAndPreservesTheSideCameraTurn() throws {
        let scene = BallparkScene(size: CGSize(width: 320, height: 320))
        let look = PlayerAppearance(kit: 1)
        for form in [InplayForm.loaded, .compact, .basic, .loaded] {
            scene.configure(hand: "right", kit: 1, role: .batter, appearance: look, jerseyNumber: 24,
                            cast: InplayCast(batterLeft: true), battingForm: form)
            let node = try XCTUnwrap(scene.childNode(withName: "animatedBatter") as? SKSpriteNode)
            let ready = try XCTUnwrap(HitRunArt.resolve(.swing(left: true, phase: 0),
                                                       appearance: look, number: 24, form: form))
            XCTAssertTrue(node.texture === ready.texture)
            for phase in [1.75, 2, 2.5, 3] {
                let original = BatterSequencePose(phase: phase)
                let pose = BatterSequencePose(phase: phase, form: form)
                XCTAssertEqual(pose.frame, original.frame)
                XCTAssertEqual(pose.plant, original.plant)
                XCTAssertEqual(pose.travel, original.travel)
            }
        }
        XCTAssertEqual(Set(InplayForm.allCases.map { BatterSequencePose(phase: 1, form: $0).travel }).count, 3)
    }

    func testFollowThroughUsesPlayerAndRoleWithoutReassigningMissingIDs() {
        XCTAssertNil(InplayForm.pitchingFinish(nil))
        XCTAssertNil(InplayForm.battingFinish(""))
        for (style, suffix) in [(InplayForm.basic, "6"), (.compact, "2"), (.loaded, "0")] {
            let id = "AD550000-0000-4000-8000-00000000000" + suffix
            XCTAssertEqual(InplayForm.pitchingFinish(id), style)
            XCTAssertEqual(InplayForm.battingFinish(id), style)
        }
        let id = "AD550000-0000-4000-8000-000000000001"
        for team in ["kbo-0", "kbo-3"] {
            let player = InplayIdentity.career(id, teamID: team)
            XCTAssertEqual(InplayForm.pitchingFinish(player.id), .compact)
            XCTAssertEqual(InplayForm.battingFinish(player.id), .basic)
        }
        for phase in [0.0, 1.75, 2, 2.24, 2.25, 2.6, 3] {
            let poses = InplayForm.allCases.map { BatterSequencePose(phase: phase, form: .loaded, finish: $0) }
            XCTAssertEqual(Set(poses.map { $0.travel }).count, phase <= 2.25 ? 1 : 3)
            XCTAssertEqual(Set(poses.map { $0.frame }).count, 1)
            XCTAssertEqual(Set(poses.map { $0.plant }).count, 1)
        }
    }

    func testPitchFinishesProtectTheReleaseAndPlantedFootInBothCameras() async throws {
        let look = PlayerAppearance.creationDefault.wearing(teamID: "kbo-3")
        for role in [PlayerRole.pitcher, .batter] {
            for hand in ["left", "right"] {
                var samples = Set<Data>()
                let base = try XCTUnwrap(FullBodyPitcherArt.prepareGame(role: role, appearance: look,
                    number: 18, hand: hand, opponent: nil, form: .compact))
                let times = try XCTUnwrap(base.refined).progress
                let release = try XCTUnwrap(times.firstIndex(of: 1))
                for finish in InplayForm.allCases {
                    let art = try XCTUnwrap(FullBodyPitcherArt.prepareGame(role: role, appearance: look,
                        number: 18, hand: hand, opponent: nil, form: .compact, finish: finish))
                    XCTAssertEqual(art.refined?.progress, times)
                    for i in times.indices {
                        let a = art.camera.frames[i], b = base.camera.frames[i]
                        XCTAssertEqual(a.leadFoot, b.leadFoot)
                        if i <= release + 2 {
                            XCTAssertEqual(a.hand, b.hand)
                            XCTAssertEqual(a.rearFoot, b.rearFoot)
                        }
                    }
                    XCTAssertEqual(UIImage(cgImage: art.textures[release].cgImage()).pngData(),
                                   UIImage(cgImage: base.textures[release].cgImage()).pngData())
                    samples.insert(try XCTUnwrap(UIImage(cgImage: art.textures[release + 20].cgImage()).pngData()))
                }
                XCTAssertEqual(samples.count, 3)
            }
        }
        var field: [FullBodyPitcherArt.FieldDelivery] = []
        for finish in [InplayForm.loaded, .basic, .compact, .loaded] {
            let delivery = await FullBodyPitcherArt.prepareField(appearance: look, form: .compact, finish: finish)
            field.append(try XCTUnwrap(delivery))
        }
        for sample in field.dropFirst() {
            XCTAssertEqual(sample.release, field[0].release)
            XCTAssertEqual(sample.pivot, field[0].pivot)
            XCTAssertEqual(sample.image(at: 1).pngData(), field[0].image(at: 1).pngData())
        }
        let gloves = try field.map { try XCTUnwrap($0.image(at: 1.63).pngData()) }
        XCTAssertEqual(Set(gloves).count, 3)
        XCTAssertEqual(gloves.first, gloves.last)
    }

    func testBatFinishesSeparateAfterBothContactFramesAndRejoinBeforeTheFirstStep() throws {
        for cut in [0, 4] {
            var look = PlayerAppearance.creationDefault.wearing(teamID: "kbo-0")
            look.hairStyle = cut
            for left in [false, true] {
                for index in 0...43 {
                    let pose = HitRunFrame(left: left, index: index)
                    let base = try XCTUnwrap(HitRunArt.resolve(pose, appearance: look, number: 24, form: .loaded))
                    let sprites = try InplayForm.allCases.map { style in
                        try XCTUnwrap(HitRunArt.resolve(pose, appearance: look, number: 24, form: .loaded, finish: style))
                    }
                    if !(18...31).contains(index) {
                        // NSCache can evict a sheet between requests. Compare rendered pixels.
                        let original = try XCTUnwrap(base.image.pngData())
                        for sprite in sprites {
                            XCTAssertEqual(try XCTUnwrap(sprite.image.pngData()), original,
                                           "cut \(cut) left \(left) index \(index)")
                        }
                    } else if index == 24 || index == 28 {
                        let pixels = try sprites.map { try XCTUnwrap($0.image.pngData()) }
                        XCTAssertEqual(Set(pixels).count, 3)
                    }
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    private func contactPlays() throws -> [(String, MatchDetailedPlay)] {
        let runner = FieldRunnerProfile(speed: 45)
        let before: [FieldRunnerProfile?] = [runner, nil, nil]
        let distance = hypot(10.0, 35.0)
        let ball = MatchBattedBall(kind: .ground, quality: 0.75, contact: 60, power: 60,
            speed: 35, angle: 0, direction: atan2(10.0, 35.0) * 180 / .pi, distance: distance,
            flight: distance / (35 * 0.68))
        var pivot = DetailedFieldRules.resolve(half: 0, order: 0, landing: ball.landing, flight: ball.flight,
            runners: before, batter: FieldRunnerProfile(speed: 20), outs: 0, stats: nil,
            defending: false, ownBatter: false, doublePlayEnabled: true, relayEnabled: true)
        pivot.ball = ball.nodes + pivot.ball.filter { $0.at > ball.flight }
        pivot.battedBall = ball
        pivot.version = 5
        let second = try XCTUnwrap(pivot.secondThrow)
        XCTAssertEqual([pivot.fielder, pivot.receiver, second.receiver], [3, 5, 2])
        XCTAssertTrue(second.out)
        let pop = MatchBattedBall.make(quality: 0.05, contact: 60, power: 60, bunt: true,
            speedDraw: 0.5, angleDraw: 0.98, directionDraw: 0.5)
        var short = DetailedFieldRules.resolveFly(half: 0, order: 0, landing: pop.landing, flight: pop.flight,
            runners: before, batter: runner, outs: 0, stats: nil, defending: false, ownBatter: false, relayEnabled: true)
        short.battedBall = pop
        short.ball = pop.nodes + short.ball.filter { $0.at > pop.flight }
        short.version = 5
        XCTAssertEqual(pop.kind, .buntPop)
        return try [
            ("ground", FieldVerificationScenario.groundOut.make()), ("pivot", pivot),
            ("choice", FieldVerificationScenario.doublePlay.make()), ("fly", FieldVerificationScenario.tagUp.make()),
            ("popup", FieldVerificationScenario.firstBasePopup.make()), ("error", FieldVerificationScenario.fieldError.make()),
            ("bunt", FieldVerificationScenario.bunt.make()), ("short", short)
        ]
    }

    func testContactExitOnlyMovesBatterArtAndHonorsTheRecordedStop() throws {
        for (name, original) in try contactPlays() {
            let play = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(original))
            try play.validate()
            let i = try XCTUnwrap(play.runners.firstIndex { $0.from == 0 })
            let runner = play.runners[i]
            let stop = runner.retiredAt ?? runner.arrival
            let bunt = play.battedBall?.kind == .bunt || play.battedBall?.kind == .buntPop
            let index = play.fielders.count + i
            let routes = FieldBackupRoutes.make(play)
            for left in [true, false] {
                let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24, ownPosition: nil,
                    throwingHand: "right", ownTeamFielding: true, cast: InplayCast(batterLeft: left, battingFinish: .loaded))
                var frames: [Int] = []
                for tick in 0...90 {
                    let time = min(stop, Double(tick) / 60)
                    let actors = sprites.actors(play, time: time, reduced: false, finished: false, backupRoutes: routes)
                    XCTAssertEqual(actors.compactMap { $0.motion.hitRun }.count, 1, name)
                    let sample = actors[index]
                    let frame = try XCTUnwrap(sample.motion.hitRun, name)
                    XCTAssertEqual(sample.point, FieldSpriteAnimation.runner(runner, play: play, time: time).point)
                    XCTAssertEqual(frame.left, left)
                    XCTAssertEqual(HitRunFrame.buntFrames.contains(frame.index), bunt && frame.batAge == nil && frame.index != 108)
                    if frames.last != frame.index { frames.append(frame.index) }
                    XCTAssertNotNil(sprites.art(sample, frame: frame))
                }
                XCTAssertEqual(frames.first, bunt ? HitRunFrame.buntFrames.lowerBound : 16)
                XCTAssertTrue(frames.contains(33), name)
                XCTAssertTrue(frames.contains(42), name)
                let final = sprites.actors(play, time: stop, reduced: false, finished: true, backupRoutes: routes)[index]
                if runner.out && runner.arrival(at: 1) == nil {
                    XCTAssertEqual(final.motion.hitRun?.index, 108)
                    XCTAssertEqual(final.point, runner.nodes.last?.point)
                    XCTAssertNotEqual(final.point, DetailedFieldRules.bases[1])
                }
                let seek = sprites.actors(play, time: 0, reduced: false, finished: false, backupRoutes: routes)
                XCTAssertEqual(seek[index].motion.hitRun?.index, frames.first)
                let reduced = sprites.actors(play, time: 0.4, reduced: true, finished: false, backupRoutes: routes)
                XCTAssertTrue(reduced.allSatisfy { $0.motion.hitRun == nil })
            }
            XCTAssertEqual(play, original)
        }
    }

    func testManagerBuntHandsOffWithoutASwingAndReplayPreservesBatterIdentity() throws {
        for result in [ManagerMatchPitch.inPlay, .foul, .swingingStrike] {
            let frames = [0.0, 0.7, 0.95].map { progress in
                let pitch = ManagerSpectatorPlayback.PitchFrame(index: 0, phase: .flight, balls: 0, strikes: 0,
                                                               caption: "", localProgress: progress)
                return ManagerBatterPresentation.frame(pitch: pitch, result: result, reduced: false, bunt: true)
            }
            XCTAssertEqual(frames, [0, 4, 5])
        }
        var live = try game(recorded: true)
        for _ in 0..<200 where !live.complete {
            try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
        }
        let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
        var sides = Set<Bool>()
        for event in saved.events {
            guard let play = event.presentation?.play, play.hitBases == 0,
                  let index = play.runners.firstIndex(where: { $0.from == 0 && $0.out }) else { continue }
            let top = event.half.isMultiple(of: 2)
            let cast = InplayCast.manager(game: saved, event: event, batting: top ? saved.away : saved.home,
                                          defending: top ? saved.home : saved.away)
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 18, ownPosition: nil,
                throwingHand: "right", ownTeamFielding: top, cast: cast)
            let actor = sprites.actors(play, time: 0.21, reduced: false, finished: false)[play.fielders.count + index]
            let pose = try XCTUnwrap(actor.motion.hitRun)
            XCTAssertEqual(pose.left, cast.batterLeft)
            XCTAssertEqual(actor.number, cast.runners[event.batterID.uuidString]?.number)
            sides.insert(pose.left)
        }
        XCTAssertEqual(sides, [false, true])
        XCTAssertEqual(saved, live)
        try saved.validate()
    }
}

extension ManagerBattingSidePresentationTests {
    func testSideTurnKeepsContactAndManagerReplaysTheSameClockForBothBoxes() throws {
        for form in InplayForm.allCases {
            for finish in InplayForm.allCases {
                let phases = (0...300).map { BatterTurn.phase(Double($0) / 100, form: form, finish: finish) }
                XCTAssertTrue(zip(phases, phases.dropFirst()).allSatisfy { $0.0 < $0.1 })
                for tick in [0, 170, 200, 225, 300] {
                    XCTAssertEqual(phases[tick], Double(tick) / 100)
                }
                let cells = (0...300).compactMap { BatterTurn.cell(Double($0) / 100, form: form, finish: finish) }
                XCTAssertEqual(Set(cells), Set(0..<12))
                XCTAssertEqual(cells, cells.sorted())
                XCTAssertNil(BatterTurn.cell(2, form: form, finish: finish))
                for left in [false, true] {
                    for tick in [0, 74, 81, 100] {
                        let progress = Double(tick) / 100
                        let pitch = ManagerSpectatorPlayback.PitchFrame(index: 0, phase: .flight, balls: 0, strikes: 0,
                            caption: "", localProgress: progress)
                        let pose = ManagerBatterPresentation.swing(pitch: pitch, result: .inPlay,
                            left: left, reduced: false, form: form, finish: finish)
                        let clock = 2 * max(0, progress - 0.48) / 0.52
                        XCTAssertEqual(pose, .swing(left: left, phase: BatterTurn.phase(clock, form: form, finish: finish)))
                        if tick == 100 { XCTAssertEqual(pose.index, 16) }
                        XCTAssertEqual(ManagerBatterPresentation.frame(pitch: pitch, result: .inPlay,
                            reduced: true, bunt: true), 0)
                        XCTAssertEqual(ManagerBatterPresentation.swing(pitch: pitch, result: .inPlay,
                            left: left, reduced: true, form: form, finish: finish).index, 0)
                    }
                }
            }
        }
    }

    func testSideTurnTexturesReachOriginalContactAndCancelWithoutChangingBatterSide() throws {
        var look = PlayerAppearance()
        look.uniformTeamID = "kbo-0"
        look.opponentUniformTeamID = "kbo-1"
        for side in OpponentBatterSide.allCases {
            let scene = BallparkScene(size: CGSize(width: 320, height: 340))
            scene.configure(hand: "right", kit: 1, appearance: look, batterSide: side,
                            battingForm: .compact, battingFinish: .loaded)
            let node = try XCTUnwrap(scene.childNode(withName: "animatedBatter") as? SKSpriteNode)
            let ready = node.texture
            let facing = node.xScale
            XCTAssertTrue(scene.demonstrate(reduceMotion: false, flightDuration: 1,
                                            outcome: "헛스윙", preparedRelease: true))
            let start = ProcessInfo.processInfo.systemUptime
            var steps = Set<ObjectIdentifier>()
            for tick in [0.82, 0.90, 0.98, 1.01, 1.13, 1.22, 1.32] {
                scene.advanceDelivery(at: start + tick)
                let texture = try XCTUnwrap(node.texture)
                XCTAssertEqual(node.xScale, facing)
                XCTAssertEqual(texture.filteringMode, .nearest)
                steps.insert(ObjectIdentifier(texture))
            }
            XCTAssertEqual(steps.count, 7)
            scene.cancelDelivery()
            XCTAssertTrue(ready === node.texture)
        }
    }

    func testTurnSheetsKeepOriginalUniformAndAllThreeFinishesDistinct() throws {
        let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func attach(_ images: [UIImage], columns: Int, width: Int, height: Int, name: String) throws {
            let size = CGSize(width: columns * width, height: (images.count / columns) * height)
            let sheet = UIGraphicsImageRenderer(size: size, format: format).image { context in
                context.cgContext.interpolationQuality = .none
                for (i, image) in images.enumerated() {
                    image.draw(in: CGRect(x: i % columns * width, y: i / columns * height, width: width, height: height))
                }
            }
            let attachment = XCTAttachment(data: try XCTUnwrap(sheet.pngData()), uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        for left in [true, false] {
            let side = left ? "left" : "right"
            let images = try (0..<30).map { i in
                try XCTUnwrap(OpponentMotionArt.image(i < 6 ? "opponent-batter-v116" : BatterTurn.sheet,
                    frame: i < 6 ? i : i - 6, columns: i < 6 ? 3 : 6, rows: i < 6 ? 2 : 4,
                    kit: look.uniformColor, style: look.uniformStyle, mirrored: !left))
            }
            try attach(images, columns: 6, width: 192, height: 192, name: "turn-side-\(side)")
            var endings = Set<Data>()
            for form in InplayForm.allCases {
                let textures = OpponentMotionArt.textures(BatterTurn.sheet, columns: 6, rows: 4,
                    ownKit: look.uniformColor, opponent: false, style: look.uniformStyle, mirrored: !left, finish: form)
                XCTAssertEqual(textures.count, 12)
                let end = try XCTUnwrap(textures.last)
                endings.insert(try XCTUnwrap(UIImage(cgImage: end.cgImage()).pngData()))
                let rear = try (0...26).map { index in
                    try XCTUnwrap(HitRunArt.resolve(HitRunFrame(left: left, index: index), appearance: look,
                        number: 24, form: form, finish: form)).image
                }
                try attach(rear, columns: 9, width: 160, height: 144, name: "turn-rear-\(form.rawValue)-\(side)")
            }
            XCTAssertEqual(endings.count, 3)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testFielderPitchUsesPlantedCornersAndTwoSplitHeightsWithoutReadingRoutes() throws {
        let expected: [FielderReadiness.Clip] = [.set, .hop, .set, .hop, .soft, .hop, .soft]
        XCTAssertNil(FielderReadiness.preparing(0, frame: 4).readiness)
        XCTAssertNil(FielderReadiness.preparing(1, frame: 4).readiness)
        for index in 2...8 {
            for frame in FielderReadiness.frames {
                let motion = FielderReadiness.preparing(index, frame: frame)
                XCTAssertEqual(motion.readiness?.clip, expected[index - 2])
                let sample = try XCTUnwrap(FieldRasterArt.samples(motion, kind: "fielder", left: false).first)
                XCTAssertEqual(sample.frame.file, FieldingArt.readyFile)
                XCTAssertEqual(sample.frame.pivot, [56, 103])
                XCTAssertEqual(motion.bodyOffset, .zero)
                XCTAssertNotNil(FieldRasterArt.image(sample, kit: 0x361865, skin: 0xffbe85, hair: 0x212125, number: 4, back: false))
            }
        }
        let scene = BallparkScene(size: CGSize(width: 320, height: 400))
        scene.configure(hand: "right", kit: 1, role: .batter)
        let outfield = try (0...2).map { try XCTUnwrap(scene.childNode(withName: "backgroundFielder-\($0)") as? SKSpriteNode) }
        let positions = outfield.map { $0.position }
        let original = outfield.map { $0.texture }
        for reduced in [false, true] {
            scene.enableLivePitch(reduced: reduced)
            let timeline = MatchInputTimeline(windup: 0.3, duration: 1)
            XCTAssertTrue(scene.demonstrate(reduceMotion: reduced, inputTimeline: timeline))
            scene.advanceDelivery(at: timeline.releaseAt + 0.6 * (timeline.contactAt - timeline.releaseAt))
            for i in outfield.indices {
                XCTAssertEqual(outfield[i].texture === original[i], reduced)
                XCTAssertEqual(outfield[i].position, positions[i])
                XCTAssertEqual(outfield[i].yScale, 1)
                XCTAssertEqual(outfield[i].zRotation, 0)
            }
            scene.cancelDelivery()
            for i in outfield.indices { XCTAssertTrue(outfield[i].texture === original[i]) }
        }
    }

    func testFielderFirstStepFollowsOnlyTheFirstRecordedLegAndKeepsGloveSide() throws {
        let origin = FieldPoint(x: 0, y: 40)
        var nodes = [FieldNode(at: 0, point: origin), FieldNode(at: 0.28, point: origin)]
        XCTAssertEqual(FielderReadiness.reaction(5, time: 0.25, nodes: nodes)?.clip, .land)
        XCTAssertNil(FielderReadiness.reaction(5, time: 0.46, nodes: nodes))
        for dx in [-5.0, 0, 5] {
            nodes = Array(nodes.prefix(2))
            nodes.append(FieldNode(at: 0.48, point: FieldPoint(x: dx, y: 45)))
            nodes.append(FieldNode(at: 0.9, point: FieldPoint(x: -dx, y: 40)))
            XCTAssertEqual(FielderReadiness.reaction(5, time: 0.05, nodes: nodes)?.clip, .land)
            let step = try XCTUnwrap(FielderReadiness.reaction(5, time: 0.36, nodes: nodes))
            XCTAssertEqual(step.clip, dx < 0 ? .left : dx > 0 ? .right : .forward)
            let right = try XCTUnwrap(FieldingArt.sample(step, left: false))
            let left = try XCTUnwrap(FieldingArt.sample(step, left: true))
            XCTAssertTrue(left.mirrored)
            XCTAssertFalse(right.mirrored)
            XCTAssertEqual(left.frame.action == right.frame.action, dx == 0)
            let profile = try XCTUnwrap(FielderReadiness.reaction(5, time: 0.39, nodes: nodes))
            let diagonal = try XCTUnwrap(FielderReadiness.reaction(5, time: 0.45, nodes: nodes))
            XCTAssertEqual(profile.turn(toward: .north), dx < 0 ? .west : .east)
            XCTAssertEqual(diagonal.turn(toward: .north), dx < 0 ? .northWest : .northEast)
            XCTAssertNil(diagonal.turn(toward: .south))
            XCTAssertNil(FielderReadiness.reaction(5, time: 0.48, nodes: nodes))
        }
    }

    func testFielderFirstStepPreservesBothFieldRoutesAndCatchFramesAfterReload() async throws {
        for original in [defensivePlay(power: 50, angle: 0.05, direction: 0.23),
                         defensivePlay(power: 30, angle: 0.05, direction: 0),
                         defensivePlay(power: 60, angle: 0.82, direction: 0.44),
                         defensivePlay(power: 70, angle: 0.75, direction: 0.24)] {
            let play = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(original))
            try play.validate()
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 17,
                ownPosition: DetailedFieldRules.names[play.fielder], throwingHand: "left", ownTeamFielding: true)
            let replay = InplayReplay.field(play), routes = replay.backupRoutes
            let sample = replay.actorSampler(sprites, backupRoutes: routes)
            let plan = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: routes)
            // The turn reuses the original profile and three-quarter run from the full plan.
            let poses = try XCTUnwrap(plan)
            XCTAssertTrue(poses.values.contains { $0.frame.file == FieldingArt.readyFile })
            let images = await FieldRasterArt.prepare(poses)
            let prepared = try XCTUnwrap(images)
            XCTAssertEqual(prepared.images.count, poses.count)
            let size = InplayFieldLayout.portrait.sceneSize
            for tick in 0...48 {
                let time = Double(tick) / 60
                let live = sample(time, false, false), still = sample(time, true, false)
                let replayed = sprites.actors(play, time: time, reduced: false, finished: false, backupRoutes: routes)
                for i in play.fielders.indices {
                    let nodes = routes[i]?.nodes ?? play.fielders[i]
                    XCTAssertEqual(live[i].point, FieldNode.sample(nodes, at: time))
                    XCTAssertEqual(still[i].point, live[i].point)
                    XCTAssertNil(still[i].motion.readiness)
                    XCTAssertEqual(live[i].motion.readiness, replayed[i].motion.readiness)
                    let actor = live[i]
                    guard actor.motion.readiness != nil else { continue }
                    XCTAssertTrue((2...8).contains(i))
                    XCTAssertNil(actor.motion.defense)
                    let motion = InplayFieldProjection.motion(actor.motion, at: actor.point, size: size)
                    let pose = try XCTUnwrap(FieldRasterArt.samples(motion, kind: actor.kind, left: actor.own).first)
                    let request = FieldRasterArt.Request(sample: pose, kit: sprites.appearance.uniformColor, skin: actor.colors.skin,
                        hair: actor.colors.hair, number: actor.number, back: motion.facing.back,
                        style: sprites.appearance.uniformStyle, cut: actor.colors.cut)
                    let turning = actor.motion.readiness?.turn(toward: motion.facing) != nil
                    XCTAssertEqual(pose.frame.file == FieldingArt.readyFile, !turning)
                    XCTAssertNotNil(poses[request.key], "Missing plan \(i) at \(time) / \(pose.frame.file)")
                    XCTAssertNotNil(prepared.images[request.key], "Missing raster \(i) at \(time) / \(pose.frame.file)")
                }
            }
            let catchMotion = sample(play.pickupAt, false, false)[play.fielder].motion
            XCTAssertNil(catchMotion.readiness)
            XCTAssertEqual(catchMotion.defense?.frame, 8)
            XCTAssertEqual(play, original)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testFielderPoseStripsChangeOnlyTheSetAndFirstStep() throws {
        let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        let sprites = FieldReplaySprites(appearance: look, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        let ground = defensivePlay(power: 50, angle: 0.05, direction: 0.23)
        let fly = defensivePlay(power: 60, angle: 0.82, direction: 0.44)
        let gap = defensivePlay(power: 70, angle: 0.75, direction: 0.24)
        let backup = try XCTUnwrap(FieldBackupRoutes.make(gap)[6])
        let departure = backup.nodes[1].at
        for offset in [-0.16, -0.08, -0.01, 0, 0.04] {
            let t = departure + offset
            let actor = sprites.actors(gap, time: t, reduced: false, finished: false)[6]
            XCTAssertEqual(actor.point, FieldNode.sample(backup.nodes, at: t))
            let readiness = try XCTUnwrap(actor.motion.readiness)
            XCTAssertEqual(readiness, FielderReadiness.reaction(6, time: t, nodes: backup.nodes))
        }
        let size = InplayFieldLayout.portrait.sceneSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for (name, index, play) in [("corner", 2, ground), ("middle", 5, ground),
                                    ("center", 7, fly), ("wing", 6, gap)] {
            let routes = FieldBackupRoutes.make(play)
            let sample = InplayReplay.field(play).actorSampler(sprites, backupRoutes: routes)
            var track: [[Double]] = []
            var sheets: [Data] = []
            for updated in [false, true] {
                let sheet = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 840), format: format).image { renderer in
                    let context = renderer.cgContext
                    for tick in 0..<60 {
                        let t = Double(tick - 30) / 30
                        let actor = sample(max(0, t), false, false)[index]
                        let position = InplayFieldProjection.point(actor.point, size: size)
                        if updated { track.append([Double(position.x), Double(position.y)]) }
                        var motion = InplayFieldProjection.motion(actor.motion, at: actor.point, size: size)
                        let windup = min(1, (t + 1) / 0.60)
                        if t < 0 {
                            let frame = FielderReadiness.pitchFrame(windup: windup, flight: 1 + t / 0.40)
                            motion = FielderReadiness.preparing(index, frame: frame)
                        }
                        if !updated { motion.readiness = nil }
                        guard let pose = FieldRasterArt.samples(motion, kind: "fielder", left: false).first,
                              let image = FieldRasterArt.image(pose, kit: look.uniformColor, skin: actor.colors.skin,
                                  hair: actor.colors.hair, number: actor.number, back: motion.facing.back,
                                  style: look.uniformStyle, cut: actor.colors.cut) else { XCTFail("Missing fielder frame"); continue }
                        let offset = pose.bodyOffset(for: motion)
                        let cell = CGRect(x: tick % 10 * 160, y: tick / 10 * 140, width: 160, height: 140)
                        context.saveGState()
                        context.clip(to: cell)
                        context.translateBy(x: cell.midX + 4 * offset.x, y: cell.maxY - 18 + 4 * offset.y)
                        let crouch = !updated && t < 0 ? BallparkMotion(windup).crouch(index) : 0
                        context.scaleBy(x: pose.mirrored ? -4 : 4, y: 4 * (1 - 0.12 * crouch))
                        context.interpolationQuality = .none
                        let f = pose.frame, u = pose.unit
                        image.draw(in: CGRect(x: -f.pivot[0] * u, y: -f.pivot[1] * u,
                                              width: f.rect[2] * u, height: f.rect[3] * u))
                        context.restoreGState()
                    }
                }
                let data = try XCTUnwrap(sheet.pngData())
                sheets.append(data)
                let proof = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                proof.name = "stance-\(name)-\(updated ? "after" : "before")"
                proof.lifetime = .keepAlways
                add(proof)
            }
            XCTAssertNotEqual(sheets.first, sheets.last)
            let last = sample(29.0 / 30, false, false)[index]
            XCTAssertNil(last.motion.readiness)
            XCTAssertEqual(last.point, FieldNode.sample(routes[index]?.nodes ?? play.fielders[index], at: 29.0 / 30))
            let trace = XCTAttachment(data: try JSONEncoder().encode(track), uniformTypeIdentifier: "public.json")
            trace.name = "path-\(name)"
            trace.lifetime = .keepAlways
            add(trace)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testPursuitStrideUsesDistanceStopsAndRespectsGloveSide() throws {
        let a = FieldPoint(x: 0, y: 10), b = FieldPoint(x: 4, y: 10), c = FieldPoint(x: 4, y: 4)
        let nodes = [FieldNode(at: 0, point: a), FieldNode(at: 1, point: b), FieldNode(at: 2, point: c)]
        func pose(_ time: Double, fly: Bool = false, dive: Bool = false) -> FielderPursuit? {
            FielderPursuit.pose(nodes, time: time, pickup: 3, airborne: fly, stretching: dive)
        }
        XCTAssertNil(pose(0))
        XCTAssertNil(pose(3))
        XCTAssertNil(FielderPursuit.pose([nodes[0]], time: 1, pickup: 2, airborne: false, stretching: false))
        XCTAssertEqual(pose(1)?.frame, Int(4.0 / 2.7 * 10) % 10)
        let slower = nodes.map { FieldNode(at: $0.at * 2, point: $0.point) }
        XCTAssertEqual(pose(1.1), FielderPursuit.pose(slower, time: 2.2, pickup: 5, airborne: false, stretching: false))
        XCTAssertEqual(pose(1.7)?.stride, .low)
        XCTAssertEqual(pose(1.7, fly: true)?.stride, .high)
        XCTAssertEqual(pose(1.7, fly: true, dive: true)?.stride, .run)
        XCTAssertEqual(pose(2), pose(2.9))
        let stride = try XCTUnwrap(pose(0.8))
        for left in [true, false] {
            let image = try XCTUnwrap(FieldingArt.sample(stride, facing: .west, left: left))
            XCTAssertEqual(image.frame.action, left ? "runRight" : "runLeft")
            XCTAssertEqual(image.mirrored, left)
            XCTAssertNil(FieldingArt.sample(stride, facing: .north, left: left))
        }
    }

    func testPursuitKeepsSavedPathsAndCatchesOnBothReplaySurfaces() async throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        for original in [defensivePlay(power: 30, angle: 0.05, direction: 0),
                         defensivePlay(power: 60, angle: 0.82, direction: 0.44),
                         defensivePlay(power: 70, angle: 0.75, direction: 0.24)] {
            let play = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(original))
            try play.validate()
            let replay = InplayReplay.field(play), routes = replay.backupRoutes
            let sample = replay.actorSampler(sprites, backupRoutes: routes)
            let plan = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: routes)
            let poses = try XCTUnwrap(plan)
            let index = play.fielder
            var steps = Set<Int>()
            for tick in (0...Int(play.pickupAt * 60)).reversed() {
                let t = Double(tick) / 60
                let actors = sample(t, false, false)
                let actor = actors[index]
                XCTAssertEqual(actor.point, FieldNode.sample(play.fielders[index], at: t))
                XCTAssertNil(sample(t, true, false)[index].motion.pursuit)
                XCTAssertNil(sample(t, false, true)[index].motion.pursuit)
                XCTAssertEqual(actor.motion.pursuit, sprites.actors(play, time: t, reduced: false, finished: false)[index].motion.pursuit)
                XCTAssertFalse(actors.indices.contains { $0 != index && actors[$0].motion.pursuit != nil })
                guard let stride = actor.motion.pursuit else { continue }
                steps.insert(stride.frame)
                XCTAssertNil(actor.motion.readiness)
                XCTAssertNil(actor.motion.defense)
                let display = InplayFieldProjection.motion(actor.motion, at: actor.point, size: InplayFieldLayout.portrait.sceneSize)
                let art = try XCTUnwrap(FieldRasterArt.samples(display, kind: "fielder", left: false).first)
                XCTAssertTrue(poses.values.contains { $0.frame.file == art.frame.file && $0.frame.rect == art.frame.rect })
            }
            XCTAssertGreaterThan(steps.count, 1)
            let contact = sample(play.pickupAt, false, false)[index].motion
            XCTAssertNil(contact.pursuit)
            XCTAssertEqual(contact.defense?.frame, 8)
            XCTAssertEqual(original, play)
        }
    }

    func testPursuitComparisonUsesTheSameRecordedFootAndBallTrack() throws {
        for (name, play) in [("infield", defensivePlay(power: 15, angle: 0.05, direction: 0.46)),
                             ("backhand", defensivePlay(power: 30, angle: 0.05, direction: 0)),
                             ("fly", defensivePlay(power: 60, angle: 0.82, direction: 0.44)),
                             ("dive", defensivePlay(power: 70, angle: 0.75, direction: 0.24))] {
            try recordFieldComparison(name, play: play, index: play.fielder, anchor: play.pickupAt, lead: 48) {
                $0.pursuit = nil
            }
        }
    }

    private func recordFieldComparison(_ name: String, play: MatchDetailedPlay, index: Int, anchor: Double,
                                       lead: Int, previous: (inout FieldSpriteMotion) -> Void) throws {
        let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        let sprites = FieldReplaySprites(appearance: look, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        let size = InplayFieldLayout.portrait.sceneSize
        let replay = InplayReplay.field(play)
        let sample = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        var track: [[Double]] = []
        var sheets: [Data] = []
        for updated in [false, true] {
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 840), format: format).image { renderer in
                let context = renderer.cgContext
                for tick in 0..<60 {
                    let t = max(0, anchor + Double(tick - lead) / 30)
                    let actor = sample(t, false, false)[index]
                    let foot = InplayFieldProjection.point(actor.point, size: size)
                    let ball = FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)
                    let row = [Double(foot.x), Double(foot.y), Double(ball.x), Double(ball.y),
                               Double(InplayFieldProjection.actorScale(actor.point, size: size)), Double(index), t]
                    if updated { XCTAssertEqual(track[tick], row) } else { track.append(row) }
                    var motion = InplayFieldProjection.motion(actor.motion, at: actor.point, size: size)
                    if !updated { previous(&motion) }
                    guard let pose = FieldRasterArt.samples(motion, kind: actor.kind, left: false).first,
                          let image = FieldRasterArt.image(pose, kit: look.uniformColor, skin: actor.colors.skin,
                            hair: actor.colors.hair, number: actor.number, back: motion.facing.back && actor.kind != "catcher",
                            style: look.uniformStyle, cut: actor.colors.cut) else { XCTFail("Missing fielder frame"); continue }
                    let offset = pose.bodyOffset(for: motion)
                    let cell = CGRect(x: tick % 10 * 160, y: tick / 10 * 140, width: 160, height: 140)
                    context.saveGState()
                    context.clip(to: cell)
                    context.translateBy(x: cell.midX + 4 * offset.x, y: cell.maxY - 18 + 4 * offset.y)
                    context.scaleBy(x: pose.mirrored ? -4 : 4, y: 4)
                    context.interpolationQuality = .none
                    let f = pose.frame, u = pose.unit
                    image.draw(in: CGRect(x: -f.pivot[0] * u, y: -f.pivot[1] * u, width: f.rect[2] * u, height: f.rect[3] * u))
                    context.restoreGState()
                }
            }
            let data = try XCTUnwrap(sheet.pngData())
            sheets.append(data)
            let proof = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            proof.name = "stance-\(name)-\(updated ? "after" : "before")"
            proof.lifetime = .keepAlways
            add(proof)
        }
        XCTAssertNotEqual(sheets.first, sheets.last)
        let trace = XCTAttachment(data: try JSONEncoder().encode(track), uniformTypeIdentifier: "public.json")
        trace.name = "path-\(name)"
        trace.lifetime = .keepAlways
        add(trace)
    }
}

extension ManagerBattingSidePresentationTests {
    func testPlantedInfielderKeepsOneHeadingWhenTheBallStopsAtHisFeet() throws {
        let play = defensivePlay(power: 15, angle: 0.05, direction: 0.46)
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        let saved = play
        let sampler = InplayReplay.field(play).actorSampler(sprites, backupRoutes: FieldBackupRoutes.make(play))
        for tick in -3...3 {
            let t = play.flight + Double(tick) / 60
            let actor = sampler(t, false, false)[play.fielder]
            XCTAssertEqual(actor.point, play.landing)
            XCTAssertTrue(actor.motion.pursuit?.planted == true)
            for left in [false, true] {
                let image = try XCTUnwrap(FieldRasterArt.samples(actor.motion, kind: "fielder", left: left).first)
                XCTAssertEqual(image.frame.action, "lowFront")
                XCTAssertEqual(actor.motion.bodyOffset, .zero)
            }
        }
        XCTAssertNil(sampler(play.pickupAt, false, false)[play.fielder].motion.pursuit)
        XCTAssertEqual(play, saved)
    }
}

extension ManagerBattingSidePresentationTests {
    func testThrowFootworkKeepsTheOriginalHandAndMittForBothArmsInEveryDirection() throws {
        var frames = Set<[Double]>()
        for facing in FieldFacing.allCases {
            for transfer in [FieldThrowTransfer.ground, .pivot, .air, .cutoff] {
                for stage in [FieldSpriteStage.gather, .windup] {
                    for tick in 0...8 {
                        var motion = FieldSpriteMotion(facing: facing, stage: stage, progress: Double(tick) / 8)
                        motion.throwTransfer = transfer
                        motion.plantedThrow = true
                        var old = motion
                        old.plantedThrow = false
                        for left in [false, true] {
                            let revised = try XCTUnwrap(FieldRasterArt.samples(motion, kind: "fielder", left: left).first)
                            let original = try XCTUnwrap(FieldRasterArt.samples(old, kind: "fielder", left: left).first)
                            XCTAssertEqual(revised.frame.action, original.frame.action)
                            XCTAssertEqual(revised.unit, original.unit)
                            XCTAssertEqual(revised.mirrored, original.mirrored)
                            if revised.frame.action == "release" {
                                XCTAssertEqual(revised.frame.rect, original.frame.rect)
                            } else {
                                XCTAssertEqual(revised.frame.file, "fielder-plant-v1.png")
                                frames.insert(revised.frame.rect)
                            }
                            for hand in [false, true] {
                                let a = try XCTUnwrap(FieldRasterArt.contact(old, kind: "fielder", left: left, hand: hand))
                                let b = try XCTUnwrap(FieldRasterArt.contact(motion, kind: "fielder", left: left, hand: hand))
                                XCTAssertEqual(a.x, b.x, accuracy: 0.0001)
                                XCTAssertEqual(a.y, b.y, accuracy: 0.0001)
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(frames.count, 100)
    }

    func testThrowFootworkFollowsOnlySavedTransfersAndLeavesReducedAndFinishedPosesAlone() async throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        for scenario in [FieldVerificationScenario.groundOut, .doublePlay, .relay, .throwError, .fieldError, .firstBasePopup] {
            let saved = try scenario.make()
            let play = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(saved))
            let events = FieldSpriteAnimation.throwsIn(play)
            let replay = InplayReplay.field(play)
            let actors = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
            let requests = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: replay.backupRoutes)
            let plan = try XCTUnwrap(requests)
            var seen = Set<Int>()
            for tick in (0...Int((play.ballAt + 0.5) * 60)).reversed() {
                let t = Double(tick) / 60
                let normal = actors(t, false, false)
                for i in play.fielders.indices where normal[i].motion.plantedThrow {
                    seen.insert(i)
                    XCTAssertTrue(events.contains { $0.fielder == i && $0.caughtAt <= t && t < $0.releaseAt + 0.07 })
                    XCTAssertEqual(normal[i].point, FieldNode.sample(play.fielders[i], at: t))
                    XCTAssertFalse(actors(t, false, true)[i].motion.plantedThrow)
                    let reduced = actors(t, true, false)[i].motion
                    XCTAssertFalse(reduced.plantedThrow)
                    for motion in [normal[i].motion, reduced] {
                        let display = InplayFieldProjection.motion(motion, at: normal[i].point, size: InplayFieldLayout.portrait.sceneSize)
                        let pose = try XCTUnwrap(FieldRasterArt.samples(display, kind: "fielder", left: false).first)
                        XCTAssertTrue(plan.values.contains { $0.frame.file == pose.frame.file && $0.frame.rect == pose.frame.rect })
                    }
                }
            }
            XCTAssertEqual(seen, play.misplay == nil ? Set(events.map(\.fielder).filter { $0 >= 2 }) : [])
            XCTAssertEqual(saved, play)
            try play.validate()
        }
    }

    func testThrowFootworkComparisonUsesTheSameRecordedFootAndBallTrack() throws {
        let ss = try FieldVerificationScenario.groundOut.make()
        let dp = try FieldVerificationScenario.doublePlay.make()
        let relay = try FieldVerificationScenario.relay.make()
        let cut = try XCTUnwrap(relay.relay)
        XCTAssertNotNil(dp.secondThrow)
        for (name, play, index, anchor) in [("short", ss, ss.fielder, ss.pickupAt),
                                             ("pivot", dp, dp.receiver, dp.ballAt),
                                             ("arm", relay, relay.fielder, relay.pickupAt),
                                             ("cut", relay, cut.fielder, cut.receiveAt)] {
            try recordFieldComparison(name, play: play, index: index, anchor: anchor, lead: 18) {
                $0.plantedThrow = false
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    private func batteryBunt(quality: Double, side: Double) throws -> MatchDetailedPlay {
        let shot = MatchBattedBall.make(quality: quality, contact: 60, power: 50, bunt: true,
                                        speedDraw: 0.5, angleDraw: 0.1, directionDraw: side)
        var play = DetailedFieldRules.resolve(half: 0, order: 0, landing: shot.landing, flight: shot.flight,
            runners: [nil, nil, nil], batter: FieldRunnerProfile(speed: 60), outs: 0, stats: nil,
            defending: false, ownBatter: false, doublePlayEnabled: true, groundBall: false, relayEnabled: true)
        play.battedBall = shot
        play.version = 5
        play.ball = shot.nodes + play.ball.filter { $0.at > shot.flight }
        try play.validate()
        return play
    }

    func testBatteryAtlasSeparatesBothGloveHandsAndRoles() throws {
        var frames = Set<[Double]>()
        for catcher in [false, true] {
            for action in BatteryTransition.Action.allCases {
                for west in [false, true] {
                    for frame in 0..<16 {
                        let pose = BatteryTransition(catcher: catcher, action: action, west: west, frame: frame)
                        let right = try XCTUnwrap(FieldingArt.sample(pose, left: false))
                        let left = try XCTUnwrap(FieldingArt.sample(pose, left: true))
                        frames.insert(right.frame.rect)
                        XCTAssertTrue(left.mirrored)
                        XCTAssertFalse(right.mirrored)
                        XCTAssertEqual(left.frame.rect == right.frame.rect, action == .brace)
                        XCTAssertEqual(right.frame.file, FieldingArt.batteryFile)
                        XCTAssertTrue(right.frame.action.hasPrefix(catcher ? "catcher" : "pitcher"))
                        if action != .brace {
                            XCTAssertTrue(right.frame.action.hasSuffix(west ? "Left" : "Right"))
                            XCTAssertTrue(left.frame.action.hasSuffix(west ? "Right" : "Left"))
                        }
                    }
                }
            }
        }
        XCTAssertEqual(frames.count, 160)
    }

    func testBatteryKeepsCatcherGearAndTurnsThroughThePitcherProfile() throws {
        let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        let style = try XCTUnwrap(look.uniformStyle)
        let gear = try XCTUnwrap(style.gear)
        XCTAssertNotEqual(style.cap, gear)
        for catcher in [false, true] {
            for west in [false, true] {
                let start = BatteryTransition(catcher: catcher, action: .turn, west: west, frame: 11)
                let side = BatteryTransition(catcher: catcher, action: .turn, west: west, frame: 12)
                let diagonal = BatteryTransition(catcher: catcher, action: .turn, west: west, frame: 14)
                XCTAssertNil(start.turn(toward: .north))
                XCTAssertNil(side.turn(toward: .south))
                if catcher {
                    XCTAssertNil(side.turn(toward: .north))
                } else {
                    XCTAssertEqual(side.turn(toward: .north), west ? .west : .east)
                    XCTAssertEqual(diagonal.turn(toward: .north), west ? .northWest : .northEast)
                }
                let pose = try XCTUnwrap(FieldingArt.sample(start, left: false))
                let request = FieldRasterArt.Request(sample: pose, kit: look.uniformColor, skin: 0, hair: 0,
                                                     number: 12, back: false, style: style)
                var pixels: [UInt8] = [0, 96, 180, 255, 0, 128, 180, 255]
                FieldingArt.tint(&pixels, request: request)
                for (offset, color) in [(0, catcher ? gear : style.cap), (4, catcher ? gear : style.sleeves)] {
                    let actual = Int(pixels[offset]) << 16 | Int(pixels[offset + 1]) << 8 | Int(pixels[offset + 2])
                    XCTAssertEqual(actual, color)
                }
            }
        }
    }

    func testBatteryReadsFairBallsButDefersToHomeCoverageAndExistingRulings() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 17, ownPosition: "P",
                                         throwingHand: "left", ownTeamFielding: true)
        func pair(_ play: MatchDetailedPlay, _ time: Double = 0.25) -> [BatteryTransition?] {
            sprites.actors(play, time: time, reduced: false, finished: false).prefix(2).map { $0.motion.battery }
        }
        let front = defensivePlay(power: 80, angle: 0.05, direction: 0.5)
        let west = defensivePlay(power: 50, angle: 0.05, direction: 0.2)
        let east = defensivePlay(power: 50, angle: 0.05, direction: 0.8)
        XCTAssertEqual(pair(front).map { $0?.action }, [.brace, .brace])
        XCTAssertEqual(pair(west, 0.04), pair(east, 0.04))
        XCTAssertEqual(pair(west).map { $0?.west }, [true, true])
        XCTAssertEqual(pair(east).map { $0?.action }, [.turn, .turn])
        XCTAssertEqual(pair(east).map { $0?.west }, [false, false])
        let home = defensivePlay(power: 70, angle: 0.75, direction: 0.24, third: FieldRunnerProfile(speed: 100))
        XCTAssertEqual(home.targetBase, 4)
        XCTAssertEqual(pair(home).map { $0?.action }, [.brace, .brace])
        XCTAssertNil(pair(home, 0.46)[0])
        XCTAssertNil(pair(home, home.ballAt)[1])
        var legacy = east
        legacy.battedBall = nil
        XCTAssertEqual(pair(legacy), [nil, nil])
        XCTAssertEqual(pair(try FieldVerificationScenario.fieldError.make()), [nil, nil])
        let homer = MatchHomeRun(half: 1, order: 0, seed: 42, power: 80, quality: 1, directionOffset: 0,
            before: [nil, nil, nil], batter: FieldRunnerProfile(speed: 55), defenderSpeeds: Array(repeating: 60, count: 9))
        for reduced in [false, true] {
            let actors = sprites.actors(homer, time: 0.32, reduced: reduced)
            XCTAssertEqual(actors.compactMap { $0.motion.battery }.count, reduced ? 0 : 2)
        }
    }

    func testBatteryCoversOnlyTheRecordedShortBallHandlerAndKeepsThePreparedReplay() async throws {
        for (handler, original) in try [(0, batteryBunt(quality: 0.25, side: 0.9)),
                                        (1, batteryBunt(quality: 1, side: 0.1))] {
            let play = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(original))
            try play.validate()
            XCTAssertEqual(play.fielder, handler)
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27,
                ownPosition: DetailedFieldRules.names[handler], throwingHand: handler == 0 ? "left" : "right",
                ownTeamFielding: true)
            let replay = InplayReplay.field(play), routes = replay.backupRoutes
            let sample = replay.actorSampler(sprites, backupRoutes: routes)
            let plan = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: routes)
            let poses = try XCTUnwrap(plan)
            let prepared = await FieldRasterArt.prepare(poses)
            let size = InplayFieldLayout.portrait.sceneSize
            for tick in (0...40).reversed() {
                let time = Double(tick) / 60
                let actors = sample(time, false, false)
                XCTAssertFalse(actors.dropFirst(2).contains { $0.motion.battery != nil })
                let actor = actors[handler]
                XCTAssertEqual(actor.point, FieldNode.sample(play.fielders[handler], at: time))
                XCTAssertNil(sample(time, true, false)[handler].motion.battery)
                XCTAssertNil(sample(time, false, true)[handler].motion.battery)
                XCTAssertEqual(actor.motion.battery, sprites.actors(play, time: time, reduced: false, finished: false)[handler].motion.battery)
                if time >= 0.08 && time < 0.64 {
                    XCTAssertEqual(actor.motion.battery?.action, .step)
                    XCTAssertNotEqual(actors[1-handler].motion.battery?.action, .step)
                }
                guard actor.motion.battery != nil else { continue }
                let display = InplayFieldProjection.motion(actor.motion, at: actor.point, size: size)
                let pose = try XCTUnwrap(FieldRasterArt.samples(display, kind: actor.kind, left: handler == 0).first)
                let request = FieldRasterArt.Request(sample: pose, kit: sprites.appearance.uniformColor, skin: actor.colors.skin,
                    hair: actor.colors.hair, number: actor.number, back: display.facing.back && actor.kind != "catcher",
                    style: sprites.appearance.uniformStyle, cut: actor.colors.cut)
                XCTAssertNotNil(prepared?.images[request.key])
            }
            for t in [play.pickupAt, play.releaseAt, play.ballAt] {
                let actor = sample(t, false, false)[handler]
                XCTAssertNil(actor.motion.battery)
                XCTAssertEqual(actor.motion.stage, FieldSpriteAnimation.motion(play, index: handler, time: t).stage)
            }
            XCTAssertEqual(original, play)
        }
    }

    func testBatteryComparisonTracksTheSameFootAndBallBeforeAndAfter() throws {
        let plays = try [
            ("batteryfront", defensivePlay(power: 80, angle: 0.05, direction: 0.5), 0),
            ("batteryturn", defensivePlay(power: 50, angle: 0.05, direction: 0.2), 0),
            ("batterymask", defensivePlay(power: 50, angle: 0.05, direction: 0.8), 1),
            ("batterystep", batteryBunt(quality: 1, side: 0.1), 1)
        ]
        for (name, play, index) in plays {
            try recordFieldComparison(name, play: play, index: index, anchor: 0, lead: 0) { $0.battery = nil }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    private func runningPlay(_ kind: MatchRunningField.Kind) throws -> MatchDetailedPlay {
        let fixture = InplayIntegrationTests()
        var match = fixture.makeMatch(role: .batter, isHome: true)
        match.enablePitchEvents()
        match.enableRunning()
        for _ in 0..<3 { fixture.plate("삼진", in: &match) }
        fixture.plate("볼넷", in: &match)
        let original = try XCTUnwrap(match.runnerProfiles?[0])
        match.runnerProfiles?[0] = FieldRunnerProfile(speed: kind == .rundown ? 0 : 100, own: true,
            responsiblePitcher: original.responsiblePitcher, id: original.id)
        let play = try XCTUnwrap(MatchRunningRules.play(match: match, kind: kind == .pickoff ? .pickoff : .steal,
            id: "running:1", pitchDuration: kind == .steal ? 1.20 : 0.90, aggressive: true))
        XCTAssertEqual(play.runningEvent?.kind, kind)
        try play.validate()
        return play
    }

    private func clubTag() throws -> MatchDetailedPlay {
        let template = try game(recorded: true)
        for seed in 17...32 {
            var live = try ManagerMatchEngine.make(fixture: template.fixture, home: template.home,
                away: template.away, rules: ManagerMatchRules(maximumInnings: 9), seed: UInt64(seed))
            for _ in 0..<240 where !live.complete {
                try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
                guard let play = live.events.last?.presentation?.play, play.runningEvent == nil,
                      !play.force, (2...3).contains(play.targetBase), (play.targetRunner ?? 0) > 0,
                      play.relay == nil, play.secondThrow == nil, play.releaseAt > play.pickupAt,
                      FieldSpriteAnimation.motion(play, index: play.receiver, time: play.controlAt).bagPose == .bagTag,
                      FieldSpriteAnimation.motion(play, index: play.fielder, time: play.releaseAt - 0.02).exchange == .earlyPlant
                else { continue }
                let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
                XCTAssertEqual(saved, live)
                try saved.validate()
                return try XCTUnwrap(saved.events.last?.presentation?.play)
            }
        }
        return try XCTUnwrap(nil, "No manager tag in deterministic fixtures")
    }

    func testDuelBreakAndThrowFollowSavedPlayerAndManagerClocks() async throws {
        for play in try [runningPlay(.pickoff), runningPlay(.steal), runningPlay(.rundown), clubTag()] {
            let original = play
            let replay = InplayReplay.field(play)
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                throwingHand: "right", ownTeamFielding: false)
            let routes = replay.backupRoutes
            let actors = replay.actorSampler(sprites, backupRoutes: routes)
            let size = InplayFieldLayout.portrait.sceneSize
            let requests = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: routes)
            let plan = try XCTUnwrap(requests)
            var steps = Set<Int>(), transfers = Set<Int>(), tags = 0
            for tick in (0...Int(60 * play.duration)).reversed() {
                let t = Double(tick) / 60
                let normal = actors(t, false, false)
                XCTAssertTrue(actors(t, true, false).allSatisfy { $0.motion.breakFrame == nil })
                for (i, actor) in normal.enumerated() {
                    let motion = actor.motion
                    guard motion.breakFrame != nil || motion.exchange != nil else { continue }
                    let pose = InplayFieldProjection.motion(motion, at: actor.point, size: size)
                    let sample = try XCTUnwrap(FieldRasterArt.samples(pose, kind: actor.kind, left: false).first)
                    XCTAssertTrue(plan.values.contains { $0.frame.file == sample.frame.file && $0.frame.rect == sample.frame.rect },
                                  "Missing prepared \(sample.frame.action) at \(t)")
                    if let step = motion.breakFrame {
                        let runner = play.runners[i - play.fielders.count]
                        XCTAssertGreaterThan(runner.from, 0)
                        if motion.slideFrame != nil {
                            XCTAssertEqual(play.runningEvent?.kind, .pickoff)
                            XCTAssertGreaterThanOrEqual(step, 18)
                        }
                        XCTAssertEqual(sample.frame.file, "runner-duels-v1.png")
                        if steps.isEmpty {
                            let still = await sprites.requests(forStill: replay, at: t, layout: .portrait, backupRoutes: routes)
                            XCTAssertTrue(still?.values.contains { $0.frame.file == sample.frame.file && $0.frame.rect == sample.frame.rect } == true)
                        }
                        steps.insert(step)
                    } else {
                        XCTAssertEqual(actor.point, FieldNode.sample(play.fielders[i], at: t))
                        if motion.willThrow { transfers.insert(i) }
                        if case .bag(.bagTag, _) = motion.exchange {
                            XCTAssertGreaterThanOrEqual(t, play.controlAt)
                            tags += 1
                        }
                    }
                }
            }
            XCTAssertFalse(steps.isEmpty)
            XCTAssertEqual(steps.contains(9), play.runningEvent?.kind == .rundown)
            XCTAssertEqual(transfers, Set(FieldSpriteAnimation.throwsIn(play).map(\.fielder)))
            if play.runningEvent != nil { XCTAssertGreaterThan(tags, 0) }
            else {
                XCTAssertEqual(0, tags)
                XCTAssertEqual(FieldSpriteAnimation.motion(play, index: play.receiver,
                    time: play.controlAt + 0.22).exchange, .bag(.bagSecure, returning: false))
            }
            XCTAssertEqual(original, play)
            try play.validate()
        }
    }

    func testDuelTagKeepsBothBodiesOnOppositeSidesOfTheSameContactPoint() throws {
        for play in try [runningPlay(.pickoff), runningPlay(.steal), runningPlay(.rundown), clubTag()] {
            let runner = try XCTUnwrap(play.runners.first { $0.from == play.targetRunner })
            let size = InplayFieldLayout.portrait.sceneSize
            let time = play.controlAt + 0.30
            let attack = FieldSpriteAnimation.runner(runner, play: play, time: time)
            let defense = FieldSpriteAnimation.motion(play, index: play.receiver, time: time)
            XCTAssertEqual(attack.point, FieldNode.sample(play.fielders[play.receiver], at: time))
            if play.runningEvent?.kind == .pickoff {
                let contact = FieldSpriteAnimation.runner(runner, play: play, time: play.controlAt)
                XCTAssertEqual(contact.point, DetailedFieldRules.bases[1])
                XCTAssertEqual(contact.motion.breakFrame, 18)
                XCTAssertEqual(attack.motion.breakFrame, 23)
            } else {
                XCTAssertEqual(attack.motion.breakFrame, 17)
            }
            func centre(_ pose: FieldSpriteMotion, kind: String) throws -> Double {
                let display = InplayFieldProjection.motion(pose, at: attack.point, size: size)
                let sample = try XCTUnwrap(FieldRasterArt.samples(display, kind: kind, left: false).first)
                let x = (sample.frame.rect[2] * 0.5 - sample.frame.pivot[0]) * sample.unit
                return (sample.mirrored ? -x : x) + sample.bodyOffset(for: display).x
            }
            let side = play.targetBase == 1 ? -1.0 : 1.0
            XCTAssertGreaterThan(try centre(attack.motion, kind: "runner") * side, 0)
            XCTAssertLessThan(try centre(defense, kind: "fielder") * side, 0)
        }
    }

    func testDuelChaseKeepsOneBallOnTheReceivingMittAndProtectsWalkOff() throws {
        let play = try runningPlay(.rundown)
        let size = InplayFieldLayout.portrait.sceneSize
        let events = FieldSpriteAnimation.throwsIn(play)
        XCTAssertEqual(events.map(\.fielder), [1, 3])
        XCTAssertEqual(events[0].receivedAt, play.runningEvent?.turnAt)
        XCTAssertEqual(events[1].receivedAt, play.ballAt)
        for t in stride(from: play.ballAt, through: play.controlAt, by: 1.0 / 60) {
            let position = FieldNode.sample(play.fielders[play.receiver], at: t)
            XCTAssertEqual(position, FieldNode.sample(play.ball, at: t))
            let foot = InplayFieldProjection.point(position, size: size)
            for left in [nil, play.receiver] as [Int?] {
                let ball = FieldBallPresentation.point(play, time: t, size: size, leftIndex: left)
                let hand = FieldBallPresentation.handOffset(play, time: t, size: size, leftIndex: left)
                XCTAssertEqual(ball.x, foot.x + hand.x, accuracy: 0.001)
                XCTAssertEqual(ball.y, foot.y + hand.y, accuracy: 0.001)
            }
        }
        let fixture = InplayIntegrationTests()
        var match = fixture.makeMatch(role: .batter, isHome: true)
        match.enablePitchEvents()
        match.enableRunning()
        for _ in 0..<3 { fixture.plate("삼진", in: &match) }
        fixture.plate("볼넷", in: &match)
        match.half = 17
        match.outs = 2
        match.homeScore = 2
        match.awayScore = 2
        let first = try XCTUnwrap(match.runnerProfiles?[0])
        match.runnerProfiles?[0] = FieldRunnerProfile(speed: 30, own: true, responsiblePitcher: first.responsiblePitcher, id: first.id)
        match.runnerProfiles?[2] = FieldRunnerProfile(speed: 100, responsiblePitcher: MatchPitching.starterID(home: false), id: "third")
        let stopped = try XCTUnwrap(MatchRunningRules.play(match: match, kind: .steal, id: "running:1", aggressive: true))
        XCTAssertNotNil(stopped.runningEvent?.walkOffAt)
        try stopped.validate()
        for t in [0.30, play.releaseAt - 0.05, try XCTUnwrap(play.runningEvent?.turnAt), play.controlAt] {
            XCTAssertNil(FieldSpriteAnimation.runner(stopped.runners[0], play: stopped, time: t).motion.breakFrame)
            for index in play.fielders.indices {
                XCTAssertNil(FieldSpriteAnimation.motion(stopped, index: index, time: t).exchange)
            }
        }
    }

    // Reconstruct only the old screen offset. Both panels use the same immutable world path.
    private func priorBall(_ play: MatchDetailedPlay, time: Double, size: CGSize) -> CGPoint {
        func offset(_ t: Double) -> CGPoint {
            guard let owner = FieldSpriteAnimation.ballContact(play, time: t, leftIndex: nil) else { return .zero }
            let foot = FieldNode.sample(play.ball, at: t)
            var pose = InplayFieldProjection.motion(FieldSpriteAnimation.motion(play, index: owner.index, time: t),
                                                     at: foot, size: size)
            pose.exchange = nil
            let scale = InplayFieldProjection.actorScale(foot, size: size)
            let hand = FieldRasterArt.contact(pose, kind: owner.index == 1 ? "catcher" : "fielder",
                                              left: false, hand: pose.ballInThrowingHand) ?? .zero
            return CGPoint(x: (hand.x + pose.bodyOffset.x) * scale, y: (hand.y + pose.bodyOffset.y) * scale)
        }
        let current = FieldBallPresentation.point(play, time: time, size: size, leftIndex: nil)
        if play.runningEvent == nil && time < play.pickupAt { return current }
        var shift = offset(time)
        var arc = FieldReplayPresentation.lift(play, time: time, height: size.height)
        for (a, b) in zip(play.ball, play.ball.dropFirst()) where a.at <= time && time < b.at && a.point != b.point {
            let start = offset(a.at), end = offset(b.at), p = (time - a.at) / (b.at - a.at)
            shift = CGPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p)
            if a.at >= play.releaseAt { arc = sin(.pi * p) * size.height * 0.035 }
        }
        let raw = InplayFieldProjection.point(FieldNode.sample(play.ball, at: time), size: size)
        return CGPoint(x: raw.x + shift.x, y: raw.y + shift.y - arc)
    }

    func testDuelComparisonUsesSavedRunnerAndBothEndsOfEveryThrow() throws {
        let plays = try [("pick", runningPlay(.pickoff)), ("steal", runningPlay(.steal)),
                         ("chase", runningPlay(.rundown)), ("club", clubTag())]
        for (key, play) in plays { try duelFrames(key, play: play) }
    }

    private func duelFrames(_ key: String, play: MatchDetailedPlay) throws {
        let runner = try XCTUnwrap(play.runners.firstIndex { $0.from == play.targetRunner })
        let slots = FieldSpriteAnimation.throwsIn(play).map(\.fielder) + [play.receiver, play.fielders.count + runner]
        let size = InplayFieldLayout.portrait.sceneSize
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27,
                                         ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        let replay = InplayReplay.field(play)
        let actors = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        var path: [[Double]] = []
        var sheets: [Data] = []
        let count = 180
        for current in [false, true] {
            let canvas = CGSize(width: 1600, height: 140 * slots.count * (count / 10))
            let sheet = UIGraphicsImageRenderer(size: canvas, format: format).image { renderer in
                let c = renderer.cgContext
                for tick in 0..<count {
                    let t = min(play.duration, Double(tick) * max(1.0 / 30, play.duration / Double(count - 1)))
                    let frame = actors(t, false, false)
                    let ball = FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)
                    let prior = priorBall(play, time: t, size: size)
                    var row = [t, play.duration, play.pickupAt, play.releaseAt, play.runningEvent?.turnAt ?? -1,
                               play.ballAt, play.controlAt, play.runners[runner].arrival, Double(play.targetBase),
                               Double(prior.x), Double(prior.y), Double(ball.x), Double(ball.y)]
                    for base in DetailedFieldRules.bases.prefix(4) {
                        let p = InplayFieldProjection.point(base, size: size)
                        row += [Double(p.x), Double(p.y)]
                    }
                    for (slot, index) in slots.enumerated() {
                        let actor = frame[index]
                        let foot = InplayFieldProjection.point(actor.point, size: size)
                        let scale = InplayFieldProjection.actorScale(actor.point, size: size)
                        row += [Double(foot.x), Double(foot.y), Double(scale)]
                        var pose = InplayFieldProjection.motion(actor.motion, at: actor.point, size: size)
                        if !current {
                            pose.breakFrame = nil
                            pose.exchange = nil
                        }
                        let kit = actor.kind == "runner" ? "pro-stars" : "pro-foxes"
                        let look = PlayerAppearance.creationDefault.wearing(teamID: kit)
                        guard let sample = FieldRasterArt.samples(pose, kind: actor.kind, left: false).first,
                              let image = FieldRasterArt.image(sample, kit: look.uniformColor, skin: actor.colors.skin,
                                  hair: actor.colors.hair, number: actor.number, back: pose.facing.back && actor.kind != "catcher",
                                  style: look.uniformStyle, cut: actor.colors.cut)
                        else { XCTFail("Missing duel pose"); continue }
                        let offset = sample.bodyOffset(for: pose)
                        let cell = CGRect(x: tick % 10 * 160, y: (tick / 10 * slots.count + slot) * 140, width: 160, height: 140)
                        c.saveGState()
                        c.clip(to: cell)
                        c.translateBy(x: cell.midX + 4 * offset.x, y: cell.maxY - 18 + 4 * offset.y)
                        c.scaleBy(x: sample.mirrored ? -4 : 4, y: 4 * (1 - pose.runnerCompression))
                        c.interpolationQuality = .none
                        let f = sample.frame, u = sample.unit
                        image.draw(in: CGRect(x: -f.pivot[0] * u, y: -f.pivot[1] * u, width: f.rect[2] * u, height: f.rect[3] * u))
                        c.restoreGState()
                    }
                    if current { XCTAssertEqual(row, path[tick]) } else { path.append(row) }
                }
            }
            let data = try XCTUnwrap(sheet.pngData())
            sheets.append(data)
            let proof = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            proof.name = "stance-\(key)-\(current ? "after" : "before")"
            proof.lifetime = .keepAlways
            add(proof)
        }
        XCTAssertNotEqual(sheets.first, sheets.last)
        let trace = XCTAttachment(data: try JSONEncoder().encode(path), uniformTypeIdentifier: "public.json")
        trace.name = "path-\(key)"
        trace.lifetime = .keepAlways
        add(trace)
    }
}

extension ManagerBattingSidePresentationTests {
    func testPlateUmpireMovesToTheEmptyBoxAndKeepsTheLegacyRightHandedDefault() {
        let catcher = DetailedFieldRules.positions[1]
        for width: CGFloat in [280, 320, 370, 402, 768] {
            let size = CGSize(width: width, height: width * 1.5)
            let foot = InplayFieldProjection.point(catcher, size: size)
            let left = ManagerBatterPresentation.umpireRect(behind: foot, side: .left, fieldWidth: width)
            let right = ManagerBatterPresentation.umpireRect(behind: foot, side: .right, fieldWidth: width)
            XCTAssertEqual(ManagerBatterPresentation.umpireRect(behind: foot, side: nil, fieldWidth: width), right)
            XCTAssertLessThan(left.maxX, foot.x)
            XCTAssertGreaterThan(right.minX, foot.x)
            XCTAssertEqual(foot.x - left.midX, right.midX - foot.x, accuracy: 0.001)
            XCTAssertEqual(left.size, right.size)
            XCTAssertEqual(left.width, min(44, width * 0.11))
            XCTAssertEqual(left.maxY, right.maxY)
            XCTAssertGreaterThan(left.maxY, foot.y)
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(left.union(right)))
        }
    }

    func testPlateUmpireSignalClearsBothBattersAndTheCatcherMittThroughoutWindup() throws {
        // Use the outermost painted columns of all eight poses, including the extended strike call.
        let mask = try XCTUnwrap(CGContext(data: nil, width: 112, height: 112, bitsPerComponent: 8,
            bytesPerRow: 448, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        mask.clear(CGRect(x: 0, y: 0, width: 112, height: 112))
        for index in 0..<8 {
            let image = try XCTUnwrap(BallparkArt.image(.plate, Double(index) / 7)?.cgImage)
            mask.draw(image, in: CGRect(x: 0, y: 0, width: 112, height: 112))
        }
        let bytes = try XCTUnwrap(mask.data).assumingMemoryBound(to: UInt8.self)
        let painted = (0..<112).filter { x in (0..<112).contains { y in bytes[y * mask.bytesPerRow + x * 4 + 3] > 0 } }
        let start = CGFloat(try XCTUnwrap(painted.first)) / 112
        let end = CGFloat(try XCTUnwrap(painted.last) + 1) / 112
        let catcher = DetailedFieldRules.positions[1]
        for width: CGFloat in [320, 402, 768] {
            let size = CGSize(width: width, height: width * 1.5)
            let foot = InplayFieldProjection.point(catcher, size: size)
            let scale = InplayFieldProjection.actorScale(catcher, size: size)
            for side in [ManagerBattingSide.left, .right] {
                let rect = ManagerBatterPresentation.umpireRect(behind: foot, side: side, fieldWidth: width)
                let arm = (rect.minX + start * rect.width)...(rect.minX + end * rect.width)
                let stance = ManagerBatterPresentation.stance(for: side)
                let box = HitRunArt.rect(foot: InplayFieldProjection.point(stance, size: size),
                                         scale: InplayFieldProjection.actorScale(stance, size: size))
                XCTAssertFalse(arm.overlaps(box.minX...box.maxX))
                for progress in [0.0, 1.0] {
                    let motion = FieldSpriteMotion(facing: .north, stage: .catchBall, progress: progress)
                    let pose = try XCTUnwrap(FieldRasterArt.samples(motion, kind: "catcher", left: false).first)
                    let unit = pose.unit * scale
                    let offset = pose.bodyOffset(for: motion).x * scale
                    let pivot = pose.mirrored ? pose.frame.rect[2] - pose.frame.pivot[0] : pose.frame.pivot[0]
                    for phase in [0.0, 0.27, 0.68, 1.0] {
                        let x = foot.x + BallparkMotion(phase).mitt.x * width * 0.27 + offset - pivot * unit
                        XCTAssertFalse(arm.overlaps(x...(x + pose.frame.rect[2] * unit)))
                    }
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testBaseContactScenesKeepEveryFootAndThrowOnTheSavedClock() async throws {
        let home = DetailedFieldRules.resolveFly(half: 0, order: 0, landing: .init(x: 10, y: 89.4), flight: 5.5,
            runners: [nil, nil, FieldRunnerProfile(speed: 70)], batter: FieldRunnerProfile(speed: 60),
            outs: 0, stats: nil, defending: true, ownBatter: false, relayEnabled: false)
        let cases = try [("first", FieldVerificationScenario.single.make()), ("steal", runningPlay(.steal)),
                         ("third", clubTag()), ("home", home), ("chase", runningPlay(.rundown)),
                         ("pick", runningPlay(.pickoff))]
        for (key, play) in cases {
            try play.validate()
            try await recordSequence(key, play: play, index: play.receiver, anchor: play.controlAt, fps: 60)
        }
    }

    // Sample the same fixed stadium camera for live and reloaded plays, including both sides of contact.
    private func recordSequence(_ key: String, play: MatchDetailedPlay, index: Int, anchor: Double, fps: Double) async throws {
        let saved = try JSONEncoder().encode(play)
        let restored = try JSONDecoder().decode(MatchDetailedPlay.self, from: saved)
        XCTAssertEqual(restored, play)
        let replay = InplayReplay.field(restored)
        let sprites = FieldReplaySprites(appearance: PlayerAppearance.creationDefault.wearing(teamID: "pro-stars"),
            jerseyNumber: 27, ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        let routes = replay.backupRoutes
        let requests = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: routes)
        let images = await FieldRasterArt.prepare(try XCTUnwrap(requests))
        let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: try XCTUnwrap(images),
            scoreText: "H 0 : 0 A", stadium: .init(homeTeamID: "kbo-3"), backupRoutes: routes, layout: .portrait)
        await scene.preload()
        let size = scene.size
        XCTAssertEqual(size, InplayFieldLayout.portrait.sceneSize)
        let view = SKView(frame: CGRect(origin: .zero, size: size))
        view.presentScene(scene)
        defer { view.presentScene(nil) }
        var trace: [[Double]] = []
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let start = max(0, min(anchor - 36 / fps, play.duration - 59 / fps))
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 10 * size.width, height: 6 * size.height), format: format)
        let data = sheet.pngData { context in
            context.cgContext.interpolationQuality = .none
            for tick in 0..<60 {
                autoreleasepool {
                    let t = min(play.duration, start + Double(tick) / fps)
                    scene.display(time: t, finished: false)
                    let ball = FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)
                    let nodes = index < play.fielders.count ? play.fielders[index]
                        : play.runners[index - play.fielders.count].nodes
                    let foot = InplayFieldProjection.point(FieldNode.sample(nodes, at: t), size: size)
                    XCTAssertEqual(scene.actorPositions[index].x, foot.x, accuracy: 0.001)
                    XCTAssertEqual(size.height - scene.actorPositions[index].y, foot.y, accuracy: 0.001)
                    XCTAssertEqual(scene.ballPosition.x, ball.x, accuracy: 0.001)
                    XCTAssertEqual(size.height - scene.ballPosition.y, ball.y, accuracy: 0.001)
                    var row: [Double] = [t, anchor, play.ballAt, play.controlAt, play.pickupAt, play.releaseAt,
                        foot.x, foot.y, ball.x, ball.y]
                    for position in scene.actorPositions { row += [position.x, size.height - position.y] }
                    trace.append(row)
                    guard let image = view.texture(from: scene, crop: CGRect(origin: .zero, size: size))?.cgImage()
                    else { XCTFail("Missing replay frame"); return }
                    UIImage(cgImage: image).draw(in: CGRect(x: CGFloat(tick % 10) * size.width,
                        y: CGFloat(tick / 10) * size.height, width: size.width, height: size.height))
                }
            }
        }
        XCTAssertEqual(trace.count, 60)
        XCTAssertEqual(restored, play)
        for (label, bytes, type) in [("sequence", data, "public.png"), ("clock", try JSONEncoder().encode(trace), "public.json")] {
            let capture = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
            capture.name = "\(label)-\(key)"
            capture.lifetime = .keepAlways
            add(capture)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testReceivingGloveWinsOnlyTheSharedFootAndLeavesAllFieldPointsIntact() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27,
            ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        for play in try [runningPlay(.pickoff), runningPlay(.steal), runningPlay(.rundown), clubTag()] {
            let t = play.controlAt
            let frames = sprites.actors(play, time: t, reduced: false, finished: false)
            let receiver = frames[play.receiver]
            let runner = try XCTUnwrap(play.runners.firstIndex { $0.from == play.targetRunner })
            let lead = frames[play.fielders.count + runner]
            XCTAssertEqual(receiver.point, FieldNode.sample(play.fielders[play.receiver], at: t))
            XCTAssertEqual(lead.point, receiver.point)
            XCTAssertLessThan(FieldReplaySprites.depth(receiver), FieldReplaySprites.depth(lead))
            XCTAssertEqual(FieldReplaySprites.depth(lead), lead.point.y)
            let early = sprites.actors(play, time: 0, reduced: false, finished: false)
            XCTAssertEqual(FieldReplaySprites.depth(early[play.receiver]), early[play.receiver].point.y)
        }
    }

    func testPocketSettlesAfterTheLastThrowAndNeverOnTheRelayOrPivot() throws {
        let plays = try [runningPlay(.pickoff), runningPlay(.steal), runningPlay(.rundown), clubTag(),
                         FieldVerificationScenario.single.make(), FieldVerificationScenario.doublePlay.make(),
                         FieldVerificationScenario.relay.make(), FieldVerificationScenario.throwError.make()]
        for play in plays {
            let throwsInPlay = FieldSpriteAnimation.throwsIn(play)
            for pass in throwsInPlay {
                for layout in [InplayFieldLayout.wide, .portrait] {
                    let size = layout.sceneSize
                    let last = pass.receivedAt == throwsInPlay.last?.receivedAt
                    for age in [-0.025, 0, 0.04, 0.08, 0.12] {
                        let t = pass.receivedAt + age
                        let p = FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)
                        let normal = InplayBallLook(size: size, ball: p, ground: InplayFieldProjection.point(
                            FieldNode.sample(play.ball, at: t), size: size), path: [], remaining: 0, reduced: true)
                        let factor = last && play.misplay == nil && age > 0 ? (age < 0.08 ? 0.81 : 0.62) : 1
                        for reduced in [true, false] {
                            let look = InplayBallLook.frame(.field(play), at: t, size: size, ball: p,
                                actors: [], leftIndex: nil, swingLeft: nil, reduced: reduced)
                            XCTAssertEqual(look.ground, normal.ground)
                            XCTAssertEqual(look.diameter, normal.diameter * factor, accuracy: 0.001)
                            if factor < 1 { XCTAssertTrue(look.strokes.isEmpty) }
                        }
                    }
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testContinuousFieldingAndTheRunnerTurnUseTheSameSavedRoutesAfterReload() async throws {
        let backhand = defensivePlay(power: 30, angle: 0.05, direction: 0)
        let high = defensivePlay(power: 70, angle: 0.75, direction: 0.24, third: .init(speed: 100))
        let dive = defensivePlay(power: 70, angle: 0.75, direction: 0.24)
        let pivot = try FieldVerificationScenario.doublePlay.make()
        let relay = try FieldVerificationScenario.relay.make()
        let club = try doubleForCorner()
        let runner = try XCTUnwrap(club.runners.firstIndex { $0.from == 0 })
        let corner = try XCTUnwrap(club.runners[runner].arrival(at: 1))
        let cut = try XCTUnwrap(relay.relay)
        XCTAssertNotNil(pivot.secondThrow)
        for (key, play, index, anchor) in [
            ("backhand", backhand, backhand.fielder, backhand.pickupAt),
            ("fly", high, high.fielder, high.pickupAt),
            ("dive", dive, dive.fielder, dive.pickupAt),
            ("pivot", pivot, pivot.receiver, pivot.ballAt),
            ("relay", relay, cut.fielder, cut.receiveAt),
            ("corner", club, club.fielders.count + runner, corner)
        ] {
            try play.validate()
            try await recordSequence(key, play: play, index: index, anchor: anchor, fps: 30)
        }
    }

    private func doubleForCorner() throws -> MatchDetailedPlay {
        let template = try game(recorded: true)
        for seed in 17...32 {
            var live = try ManagerMatchEngine.make(fixture: template.fixture, home: template.home,
                away: template.away, rules: ManagerMatchRules(maximumInnings: 9), seed: UInt64(seed))
            for _ in 0..<240 where !live.complete {
                try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
                guard let play = live.events.last?.presentation?.play, play.hitBases == 2,
                      play.runners.contains(where: { $0.from == 0 && $0.arrival(at: 1) != nil }) else { continue }
                let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
                XCTAssertEqual(saved, live)
                try saved.validate()
                return try XCTUnwrap(saved.events.last?.presentation?.play)
            }
        }
        return try XCTUnwrap(nil, "Missing recorded double")
    }
}

extension ManagerBattingSidePresentationTests {
    func testFieldingLoadProtectsPickupThrowAndHighCatchHandoff() throws {
        let ground = defensivePlay(power: 30, angle: 0.05, direction: 0)
        let fly = defensivePlay(power: 70, angle: 0.75, direction: 0.24, third: .init(speed: 100))
        let dive = defensivePlay(power: 70, angle: 0.75, direction: 0.24)
        for play in [ground, fly, dive] {
            let catchAt = play.pickupAt
            XCTAssertEqual(FieldingMotion.pose(play, time: catchAt - 0.001)?.frame, 7)
            XCTAssertEqual(FieldingMotion.pose(play, time: catchAt)?.frame, 8)
        }
        let mid = (ground.releaseAt + ground.pickupAt) / 2
        let handAt = ground.pickupAt + (ground.releaseAt - ground.pickupAt) * 5 / 14
        XCTAssertEqual(FieldingMotion.pose(ground, time: handAt - 0.001)?.throwing, false)
        XCTAssertEqual(FieldingMotion.pose(ground, time: handAt)?.frame, 13)
        XCTAssertEqual(FieldingMotion.pose(ground, time: mid)?.frame, 14)
        XCTAssertEqual(FieldingMotion.pose(ground, time: ground.releaseAt)?.frame, 22)
        let handoff = min(0.16, 0.4 * (fly.releaseAt - fly.pickupAt))
        XCTAssertGreaterThan(handoff, 0)
        XCTAssertEqual(FieldingMotion.pose(fly, time: fly.pickupAt + handoff - 0.001)?.frame, 13)
        XCTAssertNil(FieldingMotion.pose(fly, time: fly.pickupAt + handoff + 0.001))
        XCTAssertEqual(FieldingMotion.pose(dive, time: dive.pickupAt + 0.16)?.frame, 12)
        XCTAssertEqual(FieldingMotion.pose(dive, time: dive.pickupAt + 0.29)?.frame, 15)
    }

    func testPivotAndCutoffKeepTheCatchFacingUntilTheGloveIsSecured() throws {
        for scenario in [FieldVerificationScenario.doublePlay, .relay] {
            let play = try scenario.make()
            let transfer = try XCTUnwrap(FieldSpriteAnimation.throwsIn(play).last)
            let duration = transfer.releaseAt - transfer.caughtAt
            let start = transfer.caughtAt + min(0.10, duration * 0.25)
            let end = transfer.releaseAt - min(0.20, duration * 0.50)
            func pose(_ t: Double) -> FieldSpriteMotion {
                FieldSpriteAnimation.motion(play, index: transfer.fielder, time: t)
            }
            let kind: FieldThrowTransfer = scenario == .doublePlay ? .pivot : .cutoff
            let early = pose(start + (end - start) * 0.15)
            XCTAssertEqual(early.throwTransfer, kind)
            XCTAssertEqual(early.facing, pose(transfer.caughtAt).facing)
            XCTAssertEqual(kind.turnProgress(early.progress), 0)
            XCTAssertEqual(pose(end - 0.001).facing, pose(end + 0.001).facing)
            let load = pose((end + transfer.releaseAt) / 2)
            XCTAssertEqual(load.stage, .windup)
            XCTAssertLessThan(load.progress, 0.5)
            XCTAssertEqual(pose(transfer.releaseAt).stage, .release)
        }
    }

    func testRecordedDoublePlantsOnFirstWithoutReversingTheStride() throws {
        let play = try doubleForCorner()
        let runner = try XCTUnwrap(play.runners.first { $0.from == 0 })
        let at = try XCTUnwrap(runner.arrival(at: 1))
        var previous = 0.0
        for tick in -60...60 {
            let t = at + Double(tick) / 120
            let sample = FieldSpriteAnimation.runner(runner, play: play, time: t)
            XCTAssertEqual(sample.point, FieldNode.sample(runner.nodes, at: t))
            XCTAssertGreaterThan(sample.motion.gait, previous)
            previous = sample.motion.gait
            if tick == 0 {
                XCTAssertEqual(sample.motion.runnerPose, .turn)
                XCTAssertEqual(Int((sample.motion.gait * 6 / .pi).rounded()) % 6, 2)
                XCTAssertNil(FieldSpriteAnimation.runner(runner, play: play, time: t, reduced: true).motion.runnerStride)
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testWatchAndWalkReplayBothCameraAnglesWithoutReschedulingReceipt() throws {
        for (key, rear, left, outcome) in [
            ("hold", true, false, "루킹 스트라이크"), ("receive", false, true, "볼"),
            ("right", true, false, "볼넷"), ("left", true, true, "볼넷"),
            ("front", false, false, "볼넷"), ("far", false, true, "볼넷")
        ] {
            let size = CGSize(width: 360, height: 360)
            let scene = BallparkScene(size: size)
            scene.configure(hand: "right", kit: 1, role: rear ? .batter : .pitcher,
                appearance: PlayerAppearance.creationDefault.wearing(teamID: "pro-stars"), jerseyNumber: 24,
                batterSide: left ? .left : .right, cast: InplayCast(batterLeft: left))
            scene.enableLivePitch(reduced: false)
            let view = SKView(frame: CGRect(origin: .zero, size: size))
            view.presentScene(scene)
            defer { view.presentScene(nil) }
            scene.isPaused = true
            let batter = try XCTUnwrap(scene.childNode(withName: "animatedBatter"))
            let ball = try XCTUnwrap(scene.childNode(withName: "baseball"))
            let initial = batter.position
            var arrivals = 0, completions = 0
            let flight = 0.8
            let timeline = MatchInputTimeline(startedAt: ProcessInfo.processInfo.systemUptime + 30,
                windup: 0.4, duration: flight / MatchDelivery.contactPhase)
            let x = outcome == "볼" ? 0.12 : 0.58
            if rear {
                XCTAssertTrue(scene.demonstrate(reduceMotion: false, x: x, y: 0.65,
                    matchJudgment: true, inputTimeline: timeline))
            } else {
                XCTAssertTrue(scene.demonstrate(reduceMotion: false, flightDuration: flight, x: x, y: 0.65,
                    outcome: outcome, matchJudgment: true, onArrival: { arrivals += 1 }, completion: { completions += 1 }))
            }
            // Drive both cameras from an explicit release, independent of the speed of PNG encoding.
            scene.advanceDelivery(at: timeline.releaseAt)
            var trace: [[Double]] = []
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: 10 * size.width, height: 6 * size.height), format: format)
            let data = sheet.pngData { context in
                context.cgContext.interpolationQuality = .none
                for tick in 0..<60 {
                    autoreleasepool {
                        let elapsed = Double(tick - 24) / 30
                        if rear && tick == 23 {
                            scene.finishBat(action: "watch", outcome: outcome, reduced: false, matchJudgment: true,
                                onArrival: { arrivals += 1 }, completion: { completions += 1 })
                        }
                        scene.advanceDelivery(at: timeline.contactAt + elapsed + 0.00001)
                        XCTAssertEqual(arrivals, tick >= 24 ? 1 : 0)
                        XCTAssertEqual(completions, 0)
                        trace.append([elapsed, Double(arrivals), Double(completions), ball.position.x, ball.position.y,
                            ball.isHidden ? 1 : 0, batter.position.x, batter.position.y])
                        guard let image = view.texture(from: scene, crop: CGRect(origin: .zero, size: size))?.cgImage()
                        else { XCTFail("Missing plate frame"); return }
                        UIImage(cgImage: image).draw(in: CGRect(x: CGFloat(tick % 10) * size.width,
                            y: CGFloat(tick / 10) * size.height, width: size.width, height: size.height))
                    }
                }
            }
            scene.advanceDelivery(at: timeline.contactAt + 2.09)
            XCTAssertEqual(completions, 0)
            scene.advanceDelivery(at: timeline.contactAt + 2.11)
            scene.advanceDelivery(at: timeline.contactAt + 3)
            XCTAssertEqual(completions, 1)
            scene.cancelDelivery()
            XCTAssertEqual(batter.position, initial)
            XCTAssertEqual(trace.count, 60)
            for (label, bytes, type) in [("sequence", data, "public.png"), ("clock", try JSONEncoder().encode(trace), "public.json")] {
                let capture = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
                capture.name = "\(label)-\(key)"
                capture.lifetime = .keepAlways
                add(capture)
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testRecordedWalkCanvasReplaysTheSamePlateAfterDecoding() async throws {
        var game = try game(recorded: true)
        for _ in 0..<240 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
            if game.events.last?.outcome == .walk { break }
        }
        let restored = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
        let event = try XCTUnwrap(restored.events.last)
        XCTAssertEqual(event.outcome, .walk)
        XCTAssertEqual(event.pitches.last, .ball)
        XCTAssertEqual(event.basesAfter.first ?? nil, event.batterID)
        let offset = ManagerSpectatorPlayback.pitchSequenceOffset(of: event)
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = windowScene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: windowScene)
        var prepared = false
        func frame(_ time: Double) -> some View {
            ManagerInplaySceneView(game: restored, event: event, elapsed: max(0, time), width: 360,
                managedTeamID: restored.home.teamID,
                pitch: ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: offset + time),
                onPitchPreparationCompleted: { prepared = $0 == event.number })
                .frame(width: 360, height: 540)
        }
        let host = UIHostingController(rootView: frame(-0.6))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        for _ in 0..<100 where !prepared { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(prepared)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 360, height: 540)
        let tile = UIGraphicsImageRenderer(size: size, format: format)
        var samples: [UIImage] = []
        for tick in 0..<60 {
            let time = tick == 59 ? ManagerSpectatorPlayback.duration(of: event) : Double(tick - 18) / 30
            host.rootView = frame(time)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(36))
            samples.append(tile.image { _ in
                let bounds = host.view.safeAreaLayoutGuide.layoutFrame
                let rect = host.view.bounds.offsetBy(dx: 180 - bounds.midX, dy: 270 - bounds.midY)
                host.view.drawHierarchy(in: rect, afterScreenUpdates: true)
            })
        }
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 3600, height: 3240), format: format)
        let png = sheet.pngData { _ in
            for (i, sample) in samples.enumerated() {
                sample.draw(at: CGPoint(x: (i % 10) * 360, y: (i / 10) * 540))
            }
        }
        let shot = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        shot.name = "manager-walk"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertEqual(restored, game)
    }
}

extension ManagerBattingSidePresentationTests {
    func testTakesReachTheSamePlantAndOnlyWalkAfterTheLastCall() throws {
        for left in [false, true] {
            for form: InplayForm in [.basic, .loaded, .compact] {
                let plant = try XCTUnwrap(PlateTake.tracking(1, form: form))
                for age in [0.0, PlateTake.callDelay] {
                    for walk in [false, true] {
                        let hold = try XCTUnwrap(PlateTake.received(age, walk: walk, left: left))
                        XCTAssertEqual(hold.side, plant.side)
                        XCTAssertEqual(hold.pose(left: left), plant.pose(left: left))
                        XCTAssertNil(hold.batAge)
                    }
                }
            }
            let appearance = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
            for index in PlateTake.frames {
                let art = try XCTUnwrap(HitRunArt.resolve(.init(left: left, index: index), appearance: appearance, number: 24))
                XCTAssertEqual(art.texture.filteringMode, .nearest)
            }
            var previous = 0.0
            for tick in 0...120 {
                let age = Double(tick) / 60
                let step = try XCTUnwrap(PlateTake.received(age, walk: true, left: left))
                XCTAssertEqual(step.batAge != nil, age >= PlateTake.drop)
                XCTAssertGreaterThanOrEqual(step.stride, previous)
                previous = step.stride
                XCTAssertTrue((0..<24).contains(step.side))
                if age >= 0.6 { XCTAssertNil(PlateTake.received(age, walk: false, left: left)) }
            }
            XCTAssertGreaterThan(previous, 1)
        }
    }

    func testFourthBallUsesOnlyCurrentPitchAndSavedCallAcrossSeekAndReload() throws {
        var live = try game(recorded: true)
        for _ in 0..<240 where !live.complete {
            try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
        }
        let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
        var walks = 0, ordinary = 0
        for event in saved.events where event.presentation != nil {
            let offset = ManagerSpectatorPlayback.pitchSequenceOffset(of: event)
            func pose(_ time: Double, reduced: Bool = false) -> HitRunFrame? {
                let pitch = ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: time)
                return ManagerBatterPresentation.take(event: event, pitch: pitch,
                    left: true, reduced: reduced, form: .compact)?.pose(left: true)
            }
            let at = pose(offset)
            if event.outcome == .walk {
                walks += 1
                var bunt = event
                bunt.tactics = ManagerEventTactics(battingTeamID: saved.away.teamID, pitchingTeamID: saved.home.teamID,
                    batting: .balanced, pitching: .balanced, attack: .bunt, batterID: event.batterID)
                let after = ManagerSpectatorPlayback.pitchFrame(of: bunt, elapsed: offset + 1.14)
                let watched = ManagerBatterPresentation.take(event: bunt, pitch: after,
                    left: true, reduced: false, form: .compact)
                XCTAssertEqual(watched?.pose(left: true), pose(offset + 1.14))
                XCTAssertEqual(event.pitches.last, .ball)
                XCTAssertEqual(at?.index, 139)
                XCTAssertEqual(at, pose(offset + 0.07))
                XCTAssertNotEqual(at, pose(offset + 0.3))
                XCTAssertNotNil(pose(offset + 1.14))
                XCTAssertNil(pose(offset + 1.14, reduced: true))
                XCTAssertNil(pose(ManagerSpectatorPlayback.totalDuration(of: event)))
                XCTAssertEqual(at, pose(offset))
                XCTAssertTrue(ManagerSpectatorPlayback.cues(in: saved, event: event).contains {
                    $0.kind == .call(.walk) && abs($0.at - offset - PlateTake.callDelay) < 0.0001
                })
            } else if event.pitches.last != .calledStrike { XCTAssertNil(at) }
            for cue in ManagerSpectatorPlayback.cues(in: saved, event: event) where cue.kind == .call(.ball) {
                ordinary += 1
                XCTAssertEqual(pose(cue.at - 0.04)?.index, 139)
                XCTAssertNil(pose(cue.at + 0.55))
            }
        }
        XCTAssertGreaterThan(walks, 0)
        XCTAssertGreaterThan(ordinary, 0)
        XCTAssertEqual(saved, live)
    }

    func testBothBoxesExitTowardFirstAndCancellationRestoresTheOriginalTexture() throws {
        for rear in [true, false] {
            for left in [false, true] {
                let scene = BallparkScene(size: .init(width: 320, height: 340))
                scene.configure(hand: "left", kit: 1, role: rear ? .batter : .pitcher,
                    batterSide: left ? .left : .right, cast: InplayCast(batterLeft: left))
                let node = try XCTUnwrap(scene.childNode(withName: "animatedBatter") as? SKSpriteNode)
                let origin = node.position, facing = node.xScale
                func pixels() throws -> Data {
                    let texture = try XCTUnwrap(node.texture)
                    return try XCTUnwrap(UIImage(cgImage: texture.cgImage()).pngData())
                }
                // The ready art can be recreated after an NSCache eviction.
                let ready = try pixels()
                if !rear { XCTAssertNotNil(MatchArt.image(PlateTake.sideSheet)) }
                for reduced in [false, true] {
                    if rear {
                        scene.finishBat(action: "watch", outcome: "볼넷", reduced: reduced, matchJudgment: true, completion: {})
                    } else {
                        XCTAssertTrue(scene.demonstrate(reduceMotion: reduced, flightDuration: 0.5,
                            outcome: "볼넷", preparedRelease: true, matchJudgment: true))
                    }
                    let now = ProcessInfo.processInfo.systemUptime + 0.51
                    scene.advanceDelivery(at: now)
                    scene.advanceDelivery(at: now + 0.07)
                    XCTAssertEqual(node.position, origin)
                    XCTAssertNil(scene.childNode(withName: "walkBat"))
                    let marker = try XCTUnwrap(scene.childNode(withName: "receivedBaseball") as? SKSpriteNode)
                    let location = marker.position
                    XCTAssertTrue(marker.texture === PixelBaseball.texture)
                    scene.advanceDelivery(at: now + 1.1)
                    XCTAssertEqual(marker.position, location)
                    XCTAssertEqual(marker.texture === PixelBaseball.location, !rear && !reduced)
                    if reduced {
                        XCTAssertEqual(node.position, origin)
                        XCTAssertNil(scene.childNode(withName: "walkBat"))
                    } else {
                        XCTAssertGreaterThan((node.position.x - origin.x) * (rear ? 1 : -1), 0)
                        XCTAssertNotNil(scene.childNode(withName: "walkBat"))
                        XCTAssertNotEqual(try pixels(), ready)
                    }
                    scene.cancelDelivery()
                    scene.advanceDelivery(at: now + 3)
                    XCTAssertNil(scene.childNode(withName: "walkBat"))
                    XCTAssertEqual(node.position, origin)
                    XCTAssertEqual(node.xScale, facing)
                    XCTAssertEqual(try pixels(), ready)
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testAwardedBaseReplayKeepsTheTwoSecondReceiptForBothCameras() throws {
        for (key, rear, left, outcome) in [
            ("box-right", true, false, "볼넷"), ("box-left", true, true, "볼넷"),
            ("mound", false, false, "볼넷")
        ] {
            let size = CGSize(width: 360, height: 360)
            let scene = BallparkScene(size: size)
            scene.configure(hand: "right", kit: 1, role: rear ? .batter : .pitcher,
                appearance: PlayerAppearance.creationDefault.wearing(teamID: "pro-stars"), jerseyNumber: 24,
                batterSide: left ? .left : .right, cast: InplayCast(batterLeft: left))
            scene.enableLivePitch(reduced: false)
            let view = SKView(frame: CGRect(origin: .zero, size: size))
            view.presentScene(scene)
            defer { view.presentScene(nil) }
            scene.isPaused = true
            let batter = try XCTUnwrap(scene.childNode(withName: "animatedBatter"))
            let ball = try XCTUnwrap(scene.childNode(withName: "baseball"))
            let initial = batter.position
            var arrivals = 0, completions = 0
            let flight = 0.8
            let timeline = MatchInputTimeline(startedAt: ProcessInfo.processInfo.systemUptime + 30,
                windup: 0.4, duration: flight / MatchDelivery.contactPhase)
            let x = outcome == "볼" ? 0.12 : 0.58
            if rear {
                XCTAssertTrue(scene.demonstrate(reduceMotion: false, x: x, y: 0.65,
                    matchJudgment: true, inputTimeline: timeline))
            } else {
                XCTAssertTrue(scene.demonstrate(reduceMotion: false, flightDuration: flight, x: x, y: 0.65,
                    outcome: outcome, matchJudgment: true, onArrival: { arrivals += 1 }, completion: { completions += 1 }))
            }
            // Drive both cameras from an explicit release, independent of the speed of PNG encoding.
            scene.advanceDelivery(at: timeline.releaseAt)
            var trace: [[Double]] = []
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let walk = try XCTUnwrap(WalkAdvance(batter: "24", before: [nil, nil, nil], after: ["24", nil, nil], scored: []))
            let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
            var cast = InplayCast(batterLeft: left)
            cast.runners["24"] = InplayIdentity(id: "24", appearance: look, number: 24)
            let diamond = CareerWalkDiamond(advance: walk, stadium: StadiumIdentity(homeTeamID: "pro-stars"),
                look: look, cast: cast, defending: !rear, left: left)
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: 10 * size.width, height: 6 * size.height), format: format)
            let data = sheet.pngData { context in
                context.cgContext.interpolationQuality = .none
                for tick in 0..<60 {
                    autoreleasepool {
                        let elapsed = tick == 59 ? 2.04 : Double(tick) / 30
                        if tick == 0 { scene.advanceDelivery(at: timeline.contactAt - 0.03) }
                        if rear && tick == 0 {
                            scene.finishBat(action: "watch", outcome: outcome, reduced: false, matchJudgment: true,
                                onArrival: { arrivals += 1 }, completion: { completions += 1 })
                        }
                        scene.advanceDelivery(at: timeline.contactAt + elapsed + 0.00001)
                        XCTAssertEqual(arrivals, 1)
                        XCTAssertEqual(completions, 0)
                        trace.append([elapsed, Double(arrivals), Double(completions), ball.position.x, ball.position.y,
                            ball.isHidden ? 1 : 0, batter.position.x, batter.position.y])
                        guard let image = view.texture(from: scene, crop: CGRect(origin: .zero, size: size))?.cgImage()
                        else { XCTFail("Missing plate frame"); return }
                        var frame = UIImage(cgImage: image)
                        if elapsed >= WalkAdvance.cut {
                            let render = ImageRenderer(content: diamond.frame(at: elapsed).frame(width: 360, height: 360))
                            guard let field = render.uiImage else { XCTFail("Missing walk field"); return }
                            frame = field
                        }
                        frame.draw(in: CGRect(x: CGFloat(tick % 10) * size.width,
                            y: CGFloat(tick / 10) * size.height, width: size.width, height: size.height))
                    }
                }
            }
            scene.advanceDelivery(at: timeline.contactAt + 2.09)
            XCTAssertEqual(completions, 0)
            scene.advanceDelivery(at: timeline.contactAt + 2.11)
            scene.advanceDelivery(at: timeline.contactAt + 3)
            XCTAssertEqual(completions, 1)
            scene.cancelDelivery()
            XCTAssertEqual(batter.position, initial)
            XCTAssertEqual(trace.count, 60)
            for (label, bytes, type) in [("sequence", data, "public.png"), ("clock", try JSONEncoder().encode(trace), "public.json")] {
                let capture = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
                capture.name = "\(label)-\(key)"
                capture.lifetime = .keepAlways
                add(capture)
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testForcedWalkReplaysFromTheLastBallThroughHomeAndFirst() async throws {
        let initial = try game(recorded: true)
        var game = initial
        for seed in 17...48 {
            game = try ManagerMatchEngine.make(fixture: initial.fixture, home: initial.home, away: initial.away,
                                               rules: initial.rules, seed: UInt64(seed))
            for _ in 0..<240 where !game.complete {
                try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
                if game.events.last?.outcome == .walk, game.events.last?.scored.count == 1 { break }
            }
            if game.events.last?.outcome == .walk, game.events.last?.scored.count == 1 { break }
        }
        let restored = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
        let event = try XCTUnwrap(restored.events.last)
        XCTAssertEqual(event.outcome, .walk)
        XCTAssertEqual(event.pitches.last, .ball)
        XCTAssertEqual(event.basesAfter.first ?? nil, event.batterID)
        XCTAssertEqual(event.scored.first, event.basesBefore[2])
        XCTAssertEqual(event.scored.count, 1)
        let offset = ManagerSpectatorPlayback.pitchSequenceOffset(of: event)
        func walk(_ time: Double, reduced: Bool = false) -> WalkAdvance? {
            WalkAdvance.spectator(event, pitch: ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: offset + time),
                                  reduced: reduced)
        }
        XCTAssertNil(walk(-1.5))
        XCTAssertNil(walk(0.65))
        XCTAssertNil(walk(1.33, reduced: true))
        XCTAssertEqual(walk(1.33)?.legs.map(\.to), [1, 2, 3, 4])
        XCTAssertNil(walk(2.01))
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = windowScene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: windowScene)
        var prepared = false
        func frame(_ time: Double) -> some View {
            ManagerInplaySceneView(game: restored, event: event, elapsed: max(0, time), width: 360,
                managedTeamID: restored.home.teamID,
                pitch: ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: offset + time),
                onPitchPreparationCompleted: { prepared = $0 == event.number })
                .frame(width: 360, height: 540)
        }
        let host = UIHostingController(rootView: frame(-0.6))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        for _ in 0..<100 where !prepared { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(prepared)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 360, height: 540)
        let tile = UIGraphicsImageRenderer(size: size, format: format)
        var samples: [UIImage] = []
        for tick in 0..<60 {
            let time = tick == 59 ? ManagerSpectatorPlayback.duration(of: event) : Double(tick) / 30
            host.rootView = frame(time)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(36))
            samples.append(tile.image { _ in
                let bounds = host.view.safeAreaLayoutGuide.layoutFrame
                let rect = host.view.bounds.offsetBy(dx: 180 - bounds.midX, dy: 270 - bounds.midY)
                host.view.drawHierarchy(in: rect, afterScreenUpdates: true)
            })
        }
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 3600, height: 3240), format: format)
        let png = sheet.pngData { _ in
            for (i, sample) in samples.enumerated() {
                sample.draw(at: CGPoint(x: (i % 10) * 360, y: (i / 10) * 540))
            }
        }
        let shot = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        shot.name = "manager-force"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertEqual(restored, game)
    }
}

extension ManagerBattingSidePresentationTests {
    func testWalkCarriesOnlyTheRecordedForceChainForAllOccupancies() throws {
        let endings: [[String?]] = [
            ["b", nil, nil], ["b", "1", nil], ["b", "2", nil], ["b", "1", "2"],
            ["b", nil, "3"], ["b", "1", "3"], ["b", "2", "3"], ["b", "1", "2"]
        ]
        for (mask, after) in endings.enumerated() {
            let before: [String?] = (0..<3).map { mask & (1 << $0) == 0 ? nil : String($0 + 1) }
            let goals = mask == 7 ? ["3"] : []
            let walk = try XCTUnwrap(WalkAdvance(batter: "b", before: before, after: after, scored: goals))
            XCTAssertEqual(walk.legs.count, mask.nonzeroBitCount + 1)
            for leg in walk.legs {
                for left in [false, true] {
                    let end = DetailedFieldRules.bases[leg.to]
                    var distance = Double.infinity
                    for frame in 27...60 {
                        let foot = WalkAdvance.sample(leg, age: Double(frame) / 30, left: left).0
                        XCTAssertLessThanOrEqual(foot.distance(to: end), distance + 0.0001)
                        distance = foot.distance(to: end)
                        if leg.from == leg.to { XCTAssertEqual(foot, end) }
                        if leg.to == 4 && frame < 60 { XCTAssertGreaterThan(distance, 0) }
                    }
                    XCTAssertEqual(distance, 0, accuracy: 0.001)
                }
            }
        }
    }

    func testWalkRequiresMatchingLedgerIdentityAndIgnoresLaterCpuTurns() throws {
        let trace = MatchPlateTrace(half: 1, order: 12, batter: "b", pitcher: "p", result: "볼넷", outsBefore: 0,
            beforeHome: 1, beforeAway: 1, beforeRunners: ["a", nil, "c"], scoring: [], afterHalf: 1,
            afterOuts: 0, home: 1, away: 1, homeOrder: 13, awayOrder: 10, afterRunners: ["b", "a", "c"])
        var other = trace
        other.result = "삼진"
        let walk = try XCTUnwrap(WalkAdvance.recorded(in: [other, trace, other], start: 1, half: 1, order: 12))
        XCTAssertEqual(walk.legs.map(\.to), [1, 2, 3])
        XCTAssertNil(WalkAdvance.recorded(in: [other, trace], start: 0, half: 1, order: 12))
        XCTAssertNil(WalkAdvance.recorded(in: [trace], start: 0, half: 1, order: 3))
        XCTAssertNil(WalkAdvance.recorded(in: [], start: 0, half: 1, order: 12))
        XCTAssertNil(WalkAdvance(batter: "b", before: trace.beforeRunners, after: ["b", "a", nil], scored: ["c"]))
        XCTAssertNil(WalkAdvance(batter: "c", before: trace.beforeRunners, after: trace.afterRunners, scored: []))
    }
}

extension ManagerBattingSidePresentationTests {
    func testReceivedPitchHasOneArrivalAndOneCompletionDuringReturn() throws {
        for (key, rear, left, outcome) in [
            ("back", true, false, "루킹 스트라이크"),
            ("throw", false, false, "볼"), ("glove", false, true, "헛스윙")
        ] {
            let size = CGSize(width: 360, height: 360)
            let scene = BallparkScene(size: size)
            scene.configure(hand: "right", kit: 1, role: rear ? .batter : .pitcher,
                appearance: PlayerAppearance.creationDefault.wearing(teamID: "pro-stars"), jerseyNumber: 24,
                batterSide: left ? .left : .right, cast: InplayCast(batterLeft: left))
            scene.enableLivePitch(reduced: false)
            let view = SKView(frame: CGRect(origin: .zero, size: size))
            view.presentScene(scene)
            defer { view.presentScene(nil) }
            scene.isPaused = true
            let batter = try XCTUnwrap(scene.childNode(withName: "animatedBatter"))
            let ball = try XCTUnwrap(scene.childNode(withName: "baseball"))
            let initial = batter.position
            var arrivals = 0, completions = 0
            let flight = 0.8
            let timeline = MatchInputTimeline(startedAt: ProcessInfo.processInfo.systemUptime + 30,
                windup: 0.4, duration: flight / MatchDelivery.contactPhase)
            let x = outcome == "볼" ? 0.12 : 0.58
            if rear {
                XCTAssertTrue(scene.demonstrate(reduceMotion: false, x: x, y: 0.65,
                    matchJudgment: true, inputTimeline: timeline))
            } else {
                XCTAssertTrue(scene.demonstrate(reduceMotion: false, flightDuration: flight, x: x, y: 0.65,
                    outcome: outcome, matchJudgment: true, onArrival: { arrivals += 1 }, completion: { completions += 1 }))
            }
            // Drive both cameras from an explicit release, independent of the speed of PNG encoding.
            scene.advanceDelivery(at: timeline.releaseAt)
            var trace: [[Double]] = []
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: 10 * size.width, height: 6 * size.height), format: format)
            let data = sheet.pngData { context in
                context.cgContext.interpolationQuality = .none
                for tick in 0..<60 {
                    autoreleasepool {
                        let elapsed = tick == 59 ? 2.04 : Double(tick) / 30
                        if tick == 0 { scene.advanceDelivery(at: timeline.contactAt - 0.03) }
                        if rear && tick == 0 {
                            scene.finishBat(action: "watch", outcome: outcome, reduced: false, matchJudgment: true,
                                onArrival: { arrivals += 1 }, completion: { completions += 1 })
                        }
                        scene.advanceDelivery(at: timeline.contactAt + elapsed + 0.00001)
                        XCTAssertEqual(arrivals, 1)
                        XCTAssertEqual(completions, 0)
                        if tick == 31 {
                            let returning = scene.childNode(withName: "catcherReturnBall")
                            XCTAssertEqual(returning?.isHidden, false)
                            XCTAssertTrue(ball.isHidden)
                            XCTAssertTrue((scene.childNode(withName: "receivedBaseball") as? SKSpriteNode)?.texture === PixelBaseball.location)
                        }
                        if tick == 59 { XCTAssertNil(scene.childNode(withName: "catcherReturnBall")) }
                        trace.append([elapsed, Double(arrivals), Double(completions), ball.position.x, ball.position.y,
                            ball.isHidden ? 1 : 0, batter.position.x, batter.position.y])
                        guard let image = view.texture(from: scene, crop: CGRect(origin: .zero, size: size))?.cgImage()
                        else { XCTFail("Missing plate frame"); return }
                        UIImage(cgImage: image).draw(in: CGRect(x: CGFloat(tick % 10) * size.width,
                            y: CGFloat(tick / 10) * size.height, width: size.width, height: size.height))
                    }
                }
            }
            scene.advanceDelivery(at: timeline.contactAt + 2.09)
            XCTAssertEqual(completions, 0)
            scene.advanceDelivery(at: timeline.contactAt + 2.11)
            scene.advanceDelivery(at: timeline.contactAt + 3)
            XCTAssertEqual(completions, 1)
            scene.cancelDelivery()
            XCTAssertEqual(batter.position, initial)
            XCTAssertEqual(trace.count, 60)
            for (label, bytes, type) in [("sequence", data, "public.png"), ("clock", try JSONEncoder().encode(trace), "public.json")] {
                let capture = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
                capture.name = "\(label)-\(key)"
                capture.lifetime = .keepAlways
                add(capture)
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testIntermediateCatchAndResetUseTheSameRecordedNextPitch() async throws {
        var game = try game(recorded: true)
        for _ in 0..<200 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
            if let event = game.events.last, event.pitches.count > 1, event.pitches.first == .ball { break }
        }
        let restored = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
        let event = try XCTUnwrap(restored.events.last)
        XCTAssertGreaterThan(event.pitches.count, 1)
        XCTAssertEqual(event.pitches.first, .ball)
        let offset = 0.90
        let firstCall = ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: offset + 0.40)
        XCTAssertNotNil(PlateReturn.replay(event, pitch: firstCall, reduced: false)?.flight)
        XCTAssertNil(PlateReturn.replay(event, pitch: firstCall, reduced: true))
        let next = ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: 1.62)
        XCTAssertNil(PlateReturn.replay(event, pitch: next, reduced: false))
        let terminal = ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: ManagerSpectatorPlayback.pitchSequenceOffset(of: event) + 0.4)
        XCTAssertNil(PlateReturn.replay(event, pitch: terminal, reduced: false))
        let start = CGPoint(x: 178, y: 420)
        let glove = CGPoint(x: 182, y: 322)
        func location(_ time: Double) -> CGPoint? {
            let sample = ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: offset + time)
            return PlateReturn.replay(event, pitch: sample, reduced: false)?.ball(from: start, to: glove, rise: -32)
        }
        let atCatch = try XCTUnwrap(location(0.4))
        XCTAssertNil(location(0.72))
        XCTAssertNil(location(0.18))
        for speed in [1, 2, 4] {
            var position: CGPoint?
            for step in 0...(24 / speed) { position = location(Double(step * speed) / 60) }
            XCTAssertEqual(position, atCatch)
            XCTAssertEqual(location(0.4), atCatch)
        }
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = windowScene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: windowScene)
        var prepared = false
        func frame(_ time: Double) -> some View {
            ManagerInplaySceneView(game: restored, event: event, elapsed: max(0, time + offset - ManagerSpectatorPlayback.pitchSequenceOffset(of: event)), width: 360,
                managedTeamID: restored.home.teamID,
                pitch: ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: offset + time),
                onPitchPreparationCompleted: { prepared = $0 == event.number })
                .frame(width: 360, height: 540)
        }
        let host = UIHostingController(rootView: frame(-0.6))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        for _ in 0..<100 where !prepared { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(prepared)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 360, height: 540)
        let tile = UIGraphicsImageRenderer(size: size, format: format)
        var samples: [UIImage] = []
        for tick in 0..<60 {
            let time = Double(tick - 18) / 30
            host.rootView = frame(time)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(36))
            samples.append(tile.image { _ in
                let bounds = host.view.safeAreaLayoutGuide.layoutFrame
                let rect = host.view.bounds.offsetBy(dx: 180 - bounds.midX, dy: 270 - bounds.midY)
                host.view.drawHierarchy(in: rect, afterScreenUpdates: true)
            })
        }
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 3600, height: 3240), format: format)
        let png = sheet.pngData { _ in
            for (i, sample) in samples.enumerated() {
                sample.draw(at: CGPoint(x: (i % 10) * 360, y: (i / 10) * 540))
            }
        }
        let shot = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        shot.name = "manager-reset"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertEqual(restored, game)
    }
}

extension ManagerBattingSidePresentationTests {
    func testThrowBackRequiresAnOrdinaryLivePitchAndSamePlate() throws {
        for name in ["볼", "루킹 스트라이크", "헛스윙"] {
            XCTAssertTrue(PlateReturn.eligible(outcome: name, reduced: false, live: true, regular: true))
            XCTAssertFalse(PlateReturn.eligible(outcome: name, reduced: true, live: true, regular: true))
            XCTAssertFalse(PlateReturn.eligible(outcome: name, reduced: false, live: false, regular: true))
            XCTAssertFalse(PlateReturn.eligible(outcome: name, reduced: false, live: true, regular: false))
        }
        for name in ["볼넷", "삼진", "안타", "홈런", "범타", "파울", "사구", "낫아웃", "폭투"] {
            XCTAssertFalse(PlateReturn.eligible(outcome: name, reduced: false, live: true, regular: true))
        }
    }

    func testReturnFlightStartsAtTheHandAndEndsBeforeTheNextWindup() throws {
        for compact in [true, false] {
            let start = CGPoint(x: 8, y: 75)
            let target = CGPoint(x: 78, y: 21)
            let release = compact ? 0.31 : 0.83
            let caught = compact ? 0.59 : 1.48
            func point(_ t: Double) -> CGPoint? {
                PlateReturn(age: t, compact: compact).ball(from: start, to: target, rise: -20)
            }
            XCTAssertNil(point(release - 0.01))
            XCTAssertEqual(point(release), start)
            XCTAssertLessThan(try XCTUnwrap(point((release + caught) / 2)).y, 48)
            let end = try XCTUnwrap(point(caught - 0.00001))
            XCTAssertEqual(end.x, target.x, accuracy: 0.01)
            XCTAssertEqual(end.y, target.y, accuracy: 0.01)
            XCTAssertNil(point(caught))
            XCTAssertNil(point(compact ? 0.7 : 2.1))
        }
    }

    func testCancellingReturnRemovesTheBallAndDoesNotCompleteAPitch() throws {
        for hand in ["left", "right"] {
            let scene = BallparkScene(size: CGSize(width: 360, height: 360))
            scene.configure(hand: hand, kit: 1, role: .pitcher)
            scene.enableLivePitch(reduced: false)
            var completions = 0
            XCTAssertTrue(scene.demonstrate(reduceMotion: false, flightDuration: 0.5,
                outcome: "볼", preparedRelease: true, matchJudgment: true, completion: { completions += 1 }))
            let now = ProcessInfo.processInfo.systemUptime + 0.51
            scene.advanceDelivery(at: now)
            scene.advanceDelivery(at: now + 1)
            let returning = try XCTUnwrap(scene.childNode(withName: "catcherReturnBall"))
            XCTAssertFalse(returning.isHidden)
            scene.advanceDelivery(at: now + 1.479)
            let gloveX = hand == "left" ? 0.42 : 0.58
            XCTAssertEqual(returning.position.x / scene.size.width, gloveX, accuracy: 0.002)
            XCTAssertEqual(1 - returning.position.y / scene.size.height, 0.655, accuracy: 0.003)
            scene.cancelDelivery()
            scene.advanceDelivery(at: now + 3)
            XCTAssertNil(scene.childNode(withName: "catcherReturnBall"))
            XCTAssertEqual(completions, 0)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testStrikeoutChangeUsesTheOriginalReceiptAndEndsOnce() throws {
        for (key, rear, left, outcome) in [
            ("back", true, false, "삼진"),
            ("swing", true, true, "삼진"), ("pitch", false, false, "삼진")
        ] {
            let size = CGSize(width: 360, height: 360)
            let scene = BallparkScene(size: size)
            scene.configure(hand: "right", kit: 1, role: rear ? .batter : .pitcher,
                appearance: PlayerAppearance.creationDefault.wearing(teamID: "pro-stars"), jerseyNumber: 24,
                batterSide: left ? .left : .right, cast: InplayCast(batterLeft: left))
            scene.enableLivePitch(reduced: false)
            let view = SKView(frame: CGRect(origin: .zero, size: size))
            view.presentScene(scene)
            defer { view.presentScene(nil) }
            scene.isPaused = true
            let batter = try XCTUnwrap(scene.childNode(withName: "animatedBatter"))
            let ball = try XCTUnwrap(scene.childNode(withName: "baseball"))
            let initial = batter.position
            let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
            let hitter = InplayIdentity(id: "batter24", appearance: look, number: 24)
            let candidates: [String] = (0..<128).map { "teammate-\($0)" }
            let nextID: String = try XCTUnwrap(candidates.first {
                InplayForm.batting($0) == (left ? .compact : .loaded)
            })
            let next = InplayIdentity(id: nextID, appearance: InplayIdentity.teammate(nextID, wearing: look).appearance, number: 51)
            let change = PlateChange(outgoing: hitter, left: left, finish: !rear ? .neutral : left ? .swinging : .looking,
                next: rear ? .init(identity: next, name: "라이언 콜", side: left ? .right : .left) : nil, scoringPosition: false)
            var arrivals = 0, completions = 0
            let flight = 0.8
            let timeline = MatchInputTimeline(startedAt: ProcessInfo.processInfo.systemUptime + 30,
                windup: 0.4, duration: flight / MatchDelivery.contactPhase)
            let x = outcome == "볼" ? 0.12 : 0.58
            if rear {
                XCTAssertTrue(scene.demonstrate(reduceMotion: false, x: x, y: 0.65,
                    matchJudgment: true, inputTimeline: timeline))
            } else {
                XCTAssertTrue(scene.demonstrate(reduceMotion: false, flightDuration: flight, x: x, y: 0.65,
                    outcome: outcome, matchJudgment: true, onArrival: { arrivals += 1 }, completion: { completions += 1 }))
            }
            // Drive both cameras from an explicit release, independent of the speed of PNG encoding.
            scene.advanceDelivery(at: timeline.releaseAt)
            var trace: [[Double]] = []
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: 10 * size.width, height: 6 * size.height), format: format)
            var baseFrames: [UIImage] = []
            for tick in 0..<60 {
                autoreleasepool {
                    let elapsed = tick == 59 ? 2.04 : Double(tick) / 30
                    if tick == 0 { scene.advanceDelivery(at: timeline.contactAt - 0.03) }
                    if rear && tick == 0 {
                        scene.finishBat(action: left ? "swing" : "watch", outcome: outcome, reduced: false, matchJudgment: true,
                            onArrival: { arrivals += 1 }, completion: { completions += 1 })
                    }
                    scene.advanceDelivery(at: timeline.contactAt + elapsed + 0.00001)
                    XCTAssertEqual(arrivals, 1)
                    XCTAssertEqual(completions, 0)
                    trace.append([elapsed, Double(arrivals), Double(completions), ball.position.x, ball.position.y,
                        ball.isHidden ? 1 : 0, batter.position.x, batter.position.y])
                    guard let image = view.texture(from: scene, crop: CGRect(origin: .zero, size: size))?.cgImage()
                    else { XCTFail("Missing plate frame"); return }
                    baseFrames.append(UIImage(cgImage: image))
                }
            }
            XCTAssertEqual(baseFrames.count, 60)
            let reaction = InplayReaction.strikeout(hitter, scoringPosition: false, left: left)
            func comparison(previous: Bool) -> Data {
                sheet.pngData { context in
                    context.cgContext.interpolationQuality = .none
                    for (tick, base) in baseFrames.enumerated() {
                        autoreleasepool {
                            let elapsed = trace[tick][0]
                            let rect = CGRect(x: CGFloat(tick % 10) * size.width, y: CGFloat(tick / 10) * size.height,
                                              width: size.width, height: size.height)
                            base.draw(in: rect)
                            // No overlay outside the visible interval. A wholly empty renderer can reuse stale pixels.
                            let layer: UIImage?
                            if previous {
                                guard elapsed > 0, elapsed < 1.3 else { return }
                                let overlay = InplayReactionFrame(reaction: reaction, progress: elapsed / 1.3)
                                let renderer = ImageRenderer(content: overlay.frame(width: size.width, height: size.height))
                                renderer.scale = 1
                                layer = renderer.uiImage
                            } else {
                                guard elapsed >= PlateChange.cut else { return }
                                let overlay = PlateChangeFrame(change: change, age: elapsed, catcher: scene.catcherArt)
                                let renderer = ImageRenderer(content: overlay.frame(width: size.width, height: size.height))
                                renderer.scale = 1
                                layer = renderer.uiImage
                            }
                            XCTAssertNotNil(layer)
                            layer?.draw(in: rect)
                        }
                    }
                }
            }
            let data = comparison(previous: false)
            let reference = comparison(previous: true)
            let prior = XCTAttachment(data: reference, uniformTypeIdentifier: "public.png")
            prior.name = "plate-reference-" + key
            prior.lifetime = .keepAlways
            add(prior)
            scene.advanceDelivery(at: timeline.contactAt + 2.09)
            XCTAssertEqual(completions, 0)
            scene.advanceDelivery(at: timeline.contactAt + 2.11)
            scene.advanceDelivery(at: timeline.contactAt + 3)
            XCTAssertEqual(completions, 1)
            scene.cancelDelivery()
            XCTAssertEqual(batter.position, initial)
            XCTAssertEqual(trace.count, 60)
            for (label, bytes, type) in [("sequence", data, "public.png"), ("clock", try JSONEncoder().encode(trace), "public.json")] {
                let capture = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
                capture.name = "change-\(label)-\(key)"
                capture.lifetime = .keepAlways
                add(capture)
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testRecordedStrikeoutHandsOverThePlateWithoutChangingTheLedger() async throws {
        var game = try game(recorded: true)
        for _ in 0..<200 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
            if let event = game.events.last, event.outcome == .strikeout, event.outsBefore < 2 { break }
        }
        let restored = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
        let event = try XCTUnwrap(restored.events.last)
        XCTAssertEqual(event.outcome, .strikeout)
        XCTAssertLessThan(event.outsBefore, 2)
        XCTAssertNotNil(restored.nextBatterID)
        let offset = ManagerSpectatorPlayback.pitchSequenceOffset(of: event)
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = windowScene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: windowScene)
        var prepared = false
        func frame(_ time: Double) -> some View {
            ManagerInplaySceneView(game: restored, event: event, elapsed: max(0, time + offset - ManagerSpectatorPlayback.pitchSequenceOffset(of: event)), width: 360,
                managedTeamID: restored.home.teamID,
                pitch: ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: offset + time),
                onPitchPreparationCompleted: { prepared = $0 == event.number },
                reactionProgress: InplayReaction.managerProgress(event, elapsed: time))
                .frame(width: 360, height: 540)
        }
        let host = UIHostingController(rootView: frame(-0.6))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        for _ in 0..<100 where !prepared { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(prepared)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 360, height: 540)
        let tile = UIGraphicsImageRenderer(size: size, format: format)
        var samples: [UIImage] = []
        for tick in 0..<60 {
            let time = tick == 59 ? ManagerSpectatorPlayback.duration(of: event) : Double(tick) / 30
            host.rootView = frame(time)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(36))
            samples.append(tile.image { _ in
                let bounds = host.view.safeAreaLayoutGuide.layoutFrame
                let rect = host.view.bounds.offsetBy(dx: 180 - bounds.midX, dy: 270 - bounds.midY)
                host.view.drawHierarchy(in: rect, afterScreenUpdates: true)
            })
        }
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 3600, height: 3240), format: format)
        let png = sheet.pngData { _ in
            for (i, sample) in samples.enumerated() {
                sample.draw(at: CGPoint(x: (i % 10) * 360, y: (i / 10) * 540))
            }
        }
        let shot = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        shot.name = "change-manager"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertEqual(restored, game)
    }
}

extension ManagerBattingSidePresentationTests {
    func testStrikeoutHandoffUsesTheImmediateRecordOrTheLiveLineupOnly() {
        func trace(_ half: Int, _ order: Int, _ batter: String, _ outs: Int) -> MatchPlateTrace {
            MatchPlateTrace(half: half, order: order, batter: batter, pitcher: "p", result: "삼진", outsBefore: outs,
            beforeHome: 1, beforeAway: 1, beforeRunners: [nil, nil, nil], scoring: [], afterHalf: 1,
            afterOuts: outs + 1, home: 1, away: 1, homeOrder: 9, awayOrder: 10, afterRunners: [nil, nil, nil])
        }
        let first = trace(1, 8, "nine", 0)
        func next(_ rows: [MatchPlateTrace]) -> String? {
            PlateChange.successor(in: rows, start: 0, half: 1, order: 8) { "lineup" }
        }
        let second = trace(1, 9, "substitute", 1)
        XCTAssertEqual(next([first]), "lineup")
        XCTAssertEqual(next([first, second, first]), "substitute")
        XCTAssertNil(next([first, trace(2, 9, "other", 1)]))
        XCTAssertNil(next([]))
        XCTAssertNil(next([trace(1, 8, "nine", 2)]))
        var other = first
        other.result = "볼넷"
        XCTAssertNil(next([other]))
    }

    func testRecordedStrikeoutsAdvanceOnlyWithinTheirOwnHalfAndKeepTheCall() throws {
        var game = try game(recorded: true)
        for _ in 0..<240 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
        }
        XCTAssertTrue(game.complete)
        let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
        var handoffs = 0
        for event in saved.events {
            guard event.outcome == .strikeout, event.pitches.last != .foul else {
                XCTAssertNil(PlateChange.manager(saved, event: event))
                continue
            }
            let change = try XCTUnwrap(PlateChange.manager(saved, event: event))
            let top = event.half.isMultiple(of: 2)
            let batting = top ? saved.away : saved.home
            let fielding = top ? saved.home : saved.away
            let cast = InplayCast.manager(game: saved, event: event, batting: batting, defending: fielding)
            XCTAssertEqual(change.outgoing, cast.runners[event.batterID.uuidString])
            XCTAssertEqual(change.outgoing.number, batting.player(event.batterID)?.number)
            XCTAssertEqual(change.outgoing.appearance.uniformAway, top)
            XCTAssertNil(change.opponentColor)
            XCTAssertEqual(change.outgoing.id, event.batterID.uuidString)
            XCTAssertEqual(change.left, !event.half.isMultiple(of: 2))
            XCTAssertNil(change.pose(at: 0.29))
            XCTAssertEqual(change.pose(at: 0.6)?.identity, change.outgoing)
            XCTAssertEqual(change.finish, event.pitches.last == .swingingStrike ? .swinging : .looking)
            let cues = ManagerSpectatorPlayback.cues(in: saved, event: event)
            XCTAssertEqual(cues.filter { $0.kind == .call(.strikeout) }.count, 1)
            if event.outsBefore + event.outsAdded >= 3 || event.number + 1 == saved.events.count {
                XCTAssertNil(change.next)
                XCTAssertNil(change.pose(at: 1.99))
            } else {
                let next = try XCTUnwrap(change.next)
                let following = saved.events[event.number + 1]
                let castNext = InplayCast.manager(game: saved, event: following, batting: batting, defending: fielding)
                XCTAssertEqual(next.identity, castNext.runners[following.batterID.uuidString])
                XCTAssertEqual(next.identity.id, following.batterID.uuidString)
                XCTAssertEqual(next.left, change.left)
                XCTAssertEqual(change.pose(at: 1.99)?.identity, next.identity)
                XCTAssertEqual(change.pose(at: 1.99)?.travel, 0)
                let replay = try XCTUnwrap(PlateChange.manager(saved, event: event))
                XCTAssertEqual(change.pose(at: 1.38)?.frame, replay.pose(at: 1.38)?.frame)
                handoffs += 1
            }
        }
        XCTAssertGreaterThan(handoffs, 0)
        XCTAssertEqual(game, saved)
    }

    func testStrikeoutArtCoversBothBoxesAndAllFourMotionStrips() throws {
        for cut in [0, 4] {
            var look = PlayerAppearance.creationDefault
            look.hairStyle = cut
            for left in [false, true] {
                for index in PlateChange.frames {
                    let art = try XCTUnwrap(HitRunArt.resolve(HitRunFrame(left: left, index: index), appearance: look, number: 24))
                    XCTAssertEqual(art.image.cgImage?.width, 160)
                    XCTAssertEqual(art.image.cgImage?.height, 144)
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testUnrecordedSideAndMissedBuntDoNotInventAnotherSwingOrSideLabel() throws {
        var game = try game(recorded: false)
        for _ in 0..<240 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
            guard var event = game.events.last, event.outcome == .strikeout, event.outsBefore < 2,
                  event.pitches.last == .swingingStrike else { continue }
            let regular = try XCTUnwrap(PlateChange.manager(game, event: event))
            let next = try XCTUnwrap(regular.next)
            XCTAssertEqual(next.identity.id, game.nextBatterID?.uuidString)
            XCTAssertNil(next.side)
            XCTAssertFalse(next.left)
            XCTAssertEqual(regular.finish, .swinging)
            let away = event.half.isMultiple(of: 2)
            event.tactics = ManagerEventTactics(battingTeamID: away ? game.away.teamID : game.home.teamID,
                pitchingTeamID: away ? game.home.teamID : game.away.teamID,
                batting: .balanced, pitching: .balanced, attack: .bunt, batterID: event.batterID)
            let bunt = try XCTUnwrap(PlateChange.manager(game, event: event))
            XCTAssertEqual(bunt.finish, .neutral)
            XCTAssertNotEqual(regular.pose(at: 0.45)?.frame, bunt.pose(at: 0.45)?.frame)
            XCTAssertEqual(regular.pose(at: 1.85)?.frame, bunt.pose(at: 1.85)?.frame)
            return
        }
        XCTFail("Expected a swinging strikeout before the third out")
    }
}

extension ManagerBattingSidePresentationTests {
    func testOpponentSlotWorksWithEitherRecordSourceAndNeverSeedsAnUnknownFace() throws {
        for home in [true, false] {
            var game = InplayIntegrationTests().makeMatch(role: .pitcher, isHome: home)
            game.half = home ? 0 : 1
            let team = try XCTUnwrap(game.playerRecords?.homeTeam(batting: game.half))
            for order in 0..<9 {
                if home { game.awayOrder = order } else { game.homeOrder = order }
                let id = team.batterID(order: order, relief: false)
                XCTAssertEqual(InplayIdentity.opponentAtPlate(in: game), id)
                var ledgerOnly = game
                ledgerOnly.npcAttack = nil
                XCTAssertEqual(InplayIdentity.opponentAtPlate(in: ledgerOnly), id)
                var rosterOnly = game
                rosterOnly.playerRecords = nil
                XCTAssertEqual(InplayIdentity.opponentAtPlate(in: rosterOnly), id)
                rosterOnly.npcAttack = nil
                let missing = InplayIdentity.opponentAtPlate(in: rosterOnly)
                XCTAssertNil(missing)
                let unknown = InplayIdentity.opposingBatter(missing, teamID: team.teamID, away: home)
                XCTAssertEqual(unknown.appearance, PlayerAppearance().wearing(teamID: team.teamID, away: home))
                XCTAssertNil(unknown.number)
                XCTAssertNil(InplayForm.battingFinish(missing))
            }
            game.half += 1
            XCTAssertNil(InplayIdentity.opponentAtPlate(in: game))
        }
    }

    func testPitcherFacesTheRecordedBatterAcrossThreeStrikeoutsAndReopen() throws {
        var game = InplayIntegrationTests().makeMatch(role: .pitcher, isHome: true)
        let team = try XCTUnwrap(game.playerRecords?.away)
        var look = PlayerAppearance.creationDefault.wearing(teamID: game.playerRecords?.home.teamID)
        look.opponentUniformTeamID = team.teamID
        let second = game.npcLineup(home: false)[1]
        game.npcAttack?.away.batters[second].name = "차도윤"
        for order in 0..<3 {
            XCTAssertEqual(game.benchOrder, order)
            var before = game
            before.strikes = 2
            let start = try XCTUnwrap(before.playerRecords?.plateTrace?.count)
            var decided: CareerMatch?
            for seed in 1...200 {
                before.random = UInt64(seed)
                var candidate = before
                try candidate.advance(.pitch, pitchCode: "four-seam", control: ManualMatchInput(release: 0.68))
                if candidate.lastManual?.outcome == "삼진", candidate.lastManual?.pitchEventSequence == nil {
                    decided = candidate
                    break
                }
            }
            game = try XCTUnwrap(decided)
            let saved = try JSONDecoder().decode(CareerMatch.self, from: JSONEncoder().encode(game))
            let trace = try XCTUnwrap(saved.playerRecords?.plateTrace)
            let id = try XCTUnwrap(InplayIdentity.opponentAtPlate(in: before))
            XCTAssertEqual(trace[start].batter, id)
            let hitter = InplayIdentity.opposingBatter(id, teamID: team.teamID, away: true)
            let change = try XCTUnwrap(PlateChange.career(before: before, after: saved, current: hitter,
                own: look, number: 18, name: "선발"))
            XCTAssertEqual(change.finish, .neutral)
            XCTAssertEqual(change.left, before.opponentBatterSide == .left)
            XCTAssertEqual(change.outgoing, hitter)
            XCTAssertEqual(change.pose(at: 0.46)?.identity, hitter)
            XCTAssertNil(hitter.number)
            XCTAssertEqual(change.opponentColor, look.opponentUniformColor)
            XCTAssertEqual(change.outgoing.appearance.uniformStyle?.id, look.opponentUniformStyle?.id)
            if order < 2 {
                let next = try XCTUnwrap(change.next)
                let nextID = try XCTUnwrap(InplayIdentity.opponentAtPlate(in: saved))
                XCTAssertNotEqual(nextID, id)
                XCTAssertEqual(next.identity, .career(nextID, teamID: team.teamID, away: true))
                XCTAssertEqual(next.left, saved.opponentBatterSide == .left)
                XCTAssertEqual(next.name, InplayIdentity.opponentName(nextID, in: saved))
                if order == 0 { XCTAssertEqual(next.name, "차도윤") }
                XCTAssertEqual(change.pose(at: 2.04)?.identity, next.identity)
                // Mask only the presentation's NPC list. The actual pitch and trace stay intact.
                var projection = before
                projection.npcAttack = nil
                let restoredID = InplayIdentity.opponentAtPlate(in: projection)
                XCTAssertEqual(restoredID, id)
                let restored = InplayIdentity.opposingBatter(restoredID, teamID: team.teamID, away: true)
                XCTAssertEqual(restored, hitter)
                let old = InplayIdentity.career("", teamID: team.teamID, away: true)
                let reference = PlateChange(outgoing: old, left: change.left, finish: .neutral, next: next, scoringPosition: false)
                try captureRival(reference, look: look, liveID: nil, key: "before-\(order)")
                try captureRival(change, look: look, liveID: restoredID, key: "after-\(order)")
            } else {
                XCTAssertGreaterThan(saved.half, before.half)
                XCTAssertNil(change.next)
                XCTAssertNil(change.pose(at: 1.99))
            }
            XCTAssertEqual(saved, game)
        }
    }

    private func captureRival(_ change: PlateChange, look: PlayerAppearance, liveID: String?, key: String) throws {
        let size = CGSize(width: 360, height: 360)
        let scene = BallparkScene(size: size)
        let colors = liveID.map { InplayColors(InplayIdentity.career($0, teamID: look.opponentUniformTeamID ?? "", away: true).appearance) }
        scene.configure(hand: "right", kit: look.kit, role: .pitcher, appearance: look, jerseyNumber: 18,
                        batterSide: change.left ? .left : .right, opponent: colors, cast: InplayCast(batterLeft: change.left),
                        battingForm: .batting(liveID), battingFinish: InplayForm.battingFinish(liveID))
        scene.enableLivePitch(reduced: false)
        let view = SKView(frame: CGRect(origin: .zero, size: size))
        view.presentScene(scene)
        defer { view.presentScene(nil) }
        scene.isPaused = true
        var arrivals = 0, completions = 0
        let timeline = MatchInputTimeline(startedAt: ProcessInfo.processInfo.systemUptime + 30,
            windup: 0.4, duration: 0.8 / MatchDelivery.contactPhase)
        XCTAssertTrue(scene.demonstrate(reduceMotion: false, flightDuration: 0.8, x: 0.58, y: 0.65,
            outcome: "삼진", matchJudgment: true, onArrival: { arrivals += 1 }, completion: { completions += 1 }))
        scene.advanceDelivery(at: timeline.releaseAt)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 3600, height: 3240), format: format)
        let png = sheet.pngData { context in
            context.cgContext.interpolationQuality = .none
            for tick in 0..<90 {
                autoreleasepool {
                    let time = tick == 89 ? 2.04 : min(2.03, Double(tick - 24) / 30)
                    let rect = CGRect(x: (tick % 10) * 360, y: (tick / 10) * 360, width: 360, height: 360)
                    scene.advanceDelivery(at: timeline.contactAt + time + 0.00001)
                    guard let frame = view.texture(from: scene, crop: CGRect(origin: .zero, size: size))?.cgImage()
                    else { XCTFail("Missing pitching camera"); return }
                    UIImage(cgImage: frame).draw(in: rect)
                    if time >= PlateChange.cut {
                        let layer = PlateChangeFrame(change: change, age: time, catcher: scene.catcherArt)
                        let renderer = ImageRenderer(content: layer.frame(width: 360, height: 360))
                        renderer.scale = 1
                        guard let image = renderer.uiImage else { XCTFail("Missing plate change"); return }
                        image.draw(in: rect)
                    }
                }
            }
        }
        scene.advanceDelivery(at: timeline.contactAt + 2.09)
        XCTAssertEqual(arrivals, 1)
        XCTAssertEqual(completions, 0)
        scene.advanceDelivery(at: timeline.contactAt + 2.11)
        XCTAssertEqual(completions, 1)
        let capture = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        capture.name = "rival-" + key
        capture.lifetime = .keepAlways
        add(capture)
    }
}

extension ManagerBattingSidePresentationTests {
    func testCatcherUsesDefendingUniformOnBothCamerasAndKeepsLeather() throws {
        for team in ["hs-ref-001", "pro-stars"] {
            let scene = BallparkScene(size: CGSize(width: 360, height: 360))
            var own = PlayerAppearance.creationDefault.wearing(teamID: team)
            own.opponentUniformTeamID = "pro-foxes"
            for pitching in [true, false] {
                let art = try XCTUnwrap(PlateCatcherArt.resolve(own, ownFielding: pitching))
                let style = try XCTUnwrap(pitching ? own.uniformStyle : own.opponentUniformStyle)
                let color = pitching ? own.uniformColor : own.opponentUniformColor
                let expected = try XCTUnwrap(OpponentMotionArt.image("catcher-parts", frame: 1,
                    columns: 2, rows: 2, kit: color, style: style))
                XCTAssertEqual(try XCTUnwrap(art.received.pngData()), try XCTUnwrap(expected.pngData()))
                scene.configure(hand: "right", kit: own.kit, role: pitching ? .pitcher : .batter, appearance: own)
                XCTAssertTrue(scene.catcherArt === art)
                var other = PlayerAppearance.creationDefault.wearing(teamID: "pro-foxes", away: true)
                other.opponentUniformTeamID = team
                XCTAssertTrue(art === PlateCatcherArt.resolve(other, ownFielding: !pitching))
            }
            let home = try XCTUnwrap(PlateCatcherArt.resolve(own, ownFielding: true))
            let away = try XCTUnwrap(PlateCatcherArt.resolve(own, ownFielding: false))
            XCTAssertNotEqual(home.body.pngData(), away.body.pngData())
            XCTAssertEqual(home.openMitt.pngData(), away.openMitt.pngData())
            XCTAssertEqual(home.closedMitt.pngData(), away.closedMitt.pngData())
            for (column, mitt) in [home.openMitt, home.closedMitt].enumerated() {
                let raw = try XCTUnwrap(MatchArt.cell("catcher-parts", column: column, row: 1, columns: 2, rows: 2))
                XCTAssertEqual(try XCTUnwrap(mitt.pngData()), try XCTUnwrap(raw.pngData()))
            }
        }
        let legacy = PlayerAppearance(kit: 1)
        let home = try XCTUnwrap(PlateCatcherArt.resolve(legacy, ownFielding: true))
        let visitors = try XCTUnwrap(PlateCatcherArt.resolve(legacy, ownFielding: false))
        XCTAssertNotEqual(home.received.pngData(), visitors.received.pngData())
    }

    func testStrikeoutShowsOneFistAfterTheCatchAndSettlesAcrossTheCut() {
        let rect = CGRect(x: 50, y: 100, width: 112, height: 112)
        let frames = (0...90).map { StrikeoutMotion(age: Double($0) / 100) }
        XCTAssertEqual(frames[8].signal, 0)
        XCTAssertEqual(frames[10].shock, 1)
        XCTAssertTrue(frames[24...52].allSatisfy { $0.signal == 1 })
        XCTAssertEqual(frames[70].signal, 0)
        XCTAssertEqual(frames[70].drive, 0)
        XCTAssertEqual(frames[70].mittTilt, 0, accuracy: 0.0001)
        XCTAssertLessThan(frames[30].mittCenter(in: rect).y, frames[10].mittCenter(in: rect).y)
        XCTAssertLessThan(frames[65].mittCenter(in: rect).x, frames[30].mittCenter(in: rect).x)
        for (index, sample) in frames.enumerated() {
            XCTAssertEqual(sample.umpireRect(rect).maxY, rect.maxY, accuracy: 0.0001)
            let hand = sample.mittCenter(in: rect)
            XCTAssertTrue(rect.contains(hand))
            guard index > 0 else { continue }
            let prior = frames[index - 1]
            if index <= 24 { XCTAssertGreaterThanOrEqual(sample.signal, prior.signal) }
            if index >= 52 { XCTAssertLessThanOrEqual(sample.signal, prior.signal) }
            let prev = prior.mittCenter(in: rect)
            XCTAssertLessThan(hypot(prev.x - hand.x, prev.y - hand.y), 3)
        }
        // A spectator seek must not start the fist over.
        for index in [62, 13, 30, 29, 31, 76] {
            let sample = StrikeoutMotion(age: Double(index) / 100)
            XCTAssertEqual(sample.mittCenter(in: rect), frames[index].mittCenter(in: rect))
            XCTAssertEqual(sample.signal, frames[index].signal)
        }
    }

    func testThirdStrikeMittAtTheActualTargetAndCancellationClearsEverything() throws {
        for hand in ["right", "left"] {
            let scene = BallparkScene(size: CGSize(width: 360, height: 360))
            scene.configure(hand: hand, kit: 1, role: .pitcher)
            scene.enableLivePitch(reduced: false)
            let mitt = try XCTUnwrap(scene.childNode(withName: "plateMitt"))
            let catcher = try XCTUnwrap(scene.childNode(withName: "plateCatcher"))
            let umpire = try XCTUnwrap(scene.childNode(withName: "plateUmpire"))
            let ready = mitt.position, planted = catcher.position, stance = umpire.position
            let target = scene.arrivalPoint(x: 0.61, y: 0.55)
            var receipts = 0, completions = 0
            XCTAssertTrue(scene.demonstrate(reduceMotion: false, flightDuration: 0.5, x: 0.61, y: 0.55,
                outcome: "삼진", preparedRelease: true, matchJudgment: true,
                onArrival: { receipts += 1 }, completion: { completions += 1 }))
            let arrival = ProcessInfo.processInfo.systemUptime + 0.51
            scene.advanceDelivery(at: arrival)
            XCTAssertEqual(mitt.position.x, target.x, accuracy: 0.0001)
            XCTAssertEqual(mitt.position.y, target.y, accuracy: 0.0001)
            XCTAssertEqual(receipts, 1)
            scene.advanceDelivery(at: arrival + 0.1)
            XCTAssertLessThan(mitt.position.y, target.y)
            XCTAssertLessThan(catcher.position.y, planted.y)
            scene.advanceDelivery(at: arrival + PlateChange.cut)
            XCTAssertGreaterThan(umpire.yScale, 1)
            XCTAssertNotEqual(mitt.zRotation, 0)
            XCTAssertNil(scene.childNode(withName: "catcherReturnBall"))
            scene.cancelDelivery()
            scene.advanceDelivery(at: arrival + 3)
            XCTAssertEqual(umpire.position, stance)
            XCTAssertEqual(umpire.yScale, 1)
            XCTAssertEqual(catcher.position, planted)
            XCTAssertEqual(mitt.zRotation, 0)
            XCTAssertEqual(mitt.position, ready)
            XCTAssertEqual(receipts, 1)
            XCTAssertEqual(completions, 0)
            XCTAssertTrue(scene.demonstrate(reduceMotion: true, flightDuration: 0.5, outcome: "삼진",
                                            preparedRelease: true, matchJudgment: true))
            scene.advanceDelivery(at: arrival + 4)
            scene.advanceDelivery(at: arrival + 4.3)
            XCTAssertEqual(umpire.yScale, 1)
            XCTAssertEqual(mitt.zRotation, 0)
            scene.cancelDelivery()
        }
    }
}

extension ManagerBattingSidePresentationTests {
    private func flowSheet<Body: View>(_ key: String, frames: Int = 30, @ViewBuilder draw: (Double) -> Body) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 360, height: 360)
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 3600, height: (frames / 10) * 360), format: format)
        var rendered = 0
        let image = sheet.image { target in
            let context = target.cgContext
            context.clear(CGRect(x: 0, y: 0, width: 3600, height: (frames / 10) * 360))
            for tick in 0..<frames {
                autoreleasepool {
                    let content = draw(Double(tick) / 30).frame(width: size.width, height: size.height)
                    let renderer = ImageRenderer(content: content)
                    renderer.render(rasterizationScale: 1) { drawnSize, paint in
                        XCTAssertEqual(drawnSize, size)
                        context.saveGState()
                        context.translateBy(x: CGFloat(tick % 10) * 360, y: CGFloat(tick / 10 + 1) * 360)
                        context.scaleBy(x: 1, y: -1)
                        context.clip(to: CGRect(origin: .zero, size: size))
                        paint(context)
                        context.restoreGState()
                        rendered += 1
                    }
                }
            }
        }
        XCTAssertEqual(rendered, frames)
        let shot = XCTAttachment(image: image)
        shot.name = "flow-" + key
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testFlowNextBatterAndFoulUseOnlyRecordedIdentities() throws {
        var game = try game(recorded: true)
        for _ in 0..<240 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
        }
        let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
        XCTAssertTrue(saved.complete)
        var finishes = Set<String>()
        var foul: PlatePreview?
        var opening: PlatePreview?
        for event in saved.events {
            let end = ManagerSpectatorPlayback.totalDuration(of: event)
            let finished = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: end))
            let preview = PlatePreview.spectator(saved, event: event, pitch: finished, receipt: 0.27)
            let next = event.number + 1
            if event.outcome == .strikeout || event.outsBefore + event.outsAdded >= 3 ||
                !saved.events.indices.contains(next) || saved.events[next].half != event.half {
                XCTAssertNil(preview)
            } else {
                let result = try XCTUnwrap(preview)
                XCTAssertEqual(result.hitter.identity.id, saved.events[next].batterID.uuidString)
                finishes.insert(event.outcome.label)
                if opening == nil { opening = result }
            }
            XCTAssertNil(PlatePreview.spectator(saved, event: event, pitch: finished, receipt: 0.61))
            if foul == nil, event.tactics?.attack != .bunt, let index = event.pitches.dropLast().firstIndex(of: .foul) {
                let pitch = ManagerSpectatorPlayback.PitchFrame(index: index, phase: .call, balls: 0, strikes: 2,
                    caption: "파울", localProgress: 0.5, foulElapsed: InplayFoulTrace.duration + 0.35)
                foul = PlatePreview.spectator(saved, event: event, pitch: pitch, receipt: -1)
                XCTAssertEqual(foul?.hitter.identity.id, event.batterID.uuidString)
                let tracking = ManagerSpectatorPlayback.PitchFrame(index: index, phase: .tracking, balls: 0, strikes: 2,
                    caption: "파울", localProgress: 0.5, foulElapsed: 0.35)
                XCTAssertNil(PlatePreview.spectator(saved, event: event, pitch: tracking, receipt: -1))
            }
        }
        XCTAssertTrue(finishes.count >= 3)
        let entrant = try XCTUnwrap(opening).hitter
        let resetting = try XCTUnwrap(foul).hitter
        XCTAssertNotEqual(PlatePreview(hitter: entrant, kind: .next, age: 0).pose,
                          PlatePreview(hitter: entrant, kind: .next, age: 0.5).pose)
        try flowSheet("next") { time in PlatePreview(hitter: entrant, kind: .next, age: time) }
        try flowSheet("reset") { time in PlatePreview(hitter: resetting, kind: .reset, age: time) }
        XCTAssertEqual(saved, game)
    }

    func testFlowCareerWalkThenHitHonorsTheImmediateSuccessor() throws {
        func trace(_ order: Int, _ result: String, _ afterHalf: Int) -> MatchPlateTrace {
            MatchPlateTrace(half: 0, order: order, batter: "b-\(order)", pitcher: "p", result: result, outsBefore: 1,
                            beforeHome: 0, beforeAway: 0, beforeRunners: [nil, nil, nil], scoring: [], afterHalf: afterHalf,
                            afterOuts: 1, home: 0, away: 0, homeOrder: 0, awayOrder: order + 1, afterRunners: [nil, nil, nil])
        }
        let first = trace(8, "볼넷", 0), second = trace(9, "안타", 0)
        func next(_ rows: [MatchPlateTrace]) -> String? {
            PlateChange.successor(in: rows, start: 0, half: 0, order: 8) { "live" }
        }
        XCTAssertEqual(next([first, second]), "b-9")
        XCTAssertEqual(next([first]), "live")
        XCTAssertNil(next([trace(8, "범타", 1)]))
        XCTAssertNil(next([first, trace(10, "안타", 0)]))
    }
}

extension ManagerBattingSidePresentationTests {
    func testFlowTurnUsesOnlyTheCompletedHalfAndTheSavedDefense() throws {
        var live = try game(recorded: true)
        var first: InningTurn?
        for _ in 0..<240 where !live.complete {
            try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
            let event = try XCTUnwrap(live.events.last)
            let card = InningTurn.spectator(live, event: event)
            if live.complete || event.outsBefore + event.outsAdded < 3 {
                XCTAssertNil(card)
            } else {
                let entry = try XCTUnwrap(card)
                XCTAssertEqual(entry.home, live.homeScore)
                XCTAssertEqual(entry.away, live.awayScore)
                XCTAssertEqual(entry.defender?.id, (event.fielderID ?? event.pitcherID).uuidString)
                XCTAssertNotEqual(entry.defender?.id, entry.partner?.id)
                if first == nil { first = entry }
            }
        }
        XCTAssertTrue(live.complete)
        let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
        var visits = 0
        for (index, event) in saved.events.enumerated() {
            guard index + 1 < saved.events.count, saved.events[index + 1].half == event.half + 1 else {
                XCTAssertNil(InningTurn.spectator(saved, event: event))
                continue
            }
            let card = try XCTUnwrap(InningTurn.spectator(saved, event: event))
            XCTAssertEqual(card.runs, saved.events.filter { $0.half == event.half }.flatMap(\.scored).count)
            XCTAssertEqual(card.away + card.home, saved.events[...index].flatMap(\.scored).count)
            if visits == 0 {
                XCTAssertEqual(card.defender?.id, first?.defender?.id)
                XCTAssertEqual(card.nextTeam, first?.nextTeam)
            }
            visits += 1
        }
        XCTAssertGreaterThanOrEqual(visits, 16)
        let turn = try XCTUnwrap(first)
        try flowSheet("turn") { time in InningTurnFrame(turn: turn, age: time) }
        XCTAssertEqual(saved, live)
    }

    func testFlowTurnCareerTraceDoesNotLeakLaterScoresOrAnnounceAFinal() throws {
        func row(_ half: Int, _ after: Int, _ a: Int, _ b: Int) -> MatchPlateTrace {
            MatchPlateTrace(half: half, order: 8, batter: "b", pitcher: "p", result: "범타", outsBefore: 2,
                            beforeHome: 4, beforeAway: a, beforeRunners: [nil, nil, nil], scoring: [], afterHalf: after,
                            afterOuts: 0, home: 4, away: b, homeOrder: 3, awayOrder: 9, afterRunners: [nil, nil, nil])
        }
        let first = row(4, 4, 2, 3), last = row(4, 5, 3, 3), following = row(5, 5, 3, 3)
        XCTAssertNil(InningTurn.interval([first], start: 0, liveHalf: 4, complete: false))
        XCTAssertNil(InningTurn.interval([first, last], start: 1, liveHalf: 5, complete: true))
        XCTAssertNil(InningTurn.interval([last, first], start: 0, liveHalf: 4, complete: false))
        XCTAssertEqual(InningTurn.interval([first, last], start: 1, liveHalf: 5, complete: false)?.1, 1)
        XCTAssertEqual(InningTurn.interval([first, last, following], start: 1, liveHalf: 17, complete: true)?.1, 1)
    }
}

extension ManagerBattingSidePresentationTests {
    func testFlowFirstWindupAfterChangingSidesKeepsTheNewKitAndResets() throws {
        var game = try game(recorded: true)
        for _ in 0..<50 where game.half == 0 {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
        }
        let boundary = try XCTUnwrap(game.events.last)
        XCTAssertNotNil(InningTurn.spectator(game, event: boundary))
        XCTAssertEqual(game.defendingTeam.teamID, game.away.teamID)
        let size = CGSize(width: 360, height: 360)
        let scene = BallparkScene(size: size)
        var look = PlayerAppearance.creationDefault.wearing(teamID: game.away.teamID, away: true)
        look.opponentUniformTeamID = game.home.teamID
        scene.configure(hand: "right", kit: look.kit, role: .pitcher, appearance: look, jerseyNumber: 18)
        scene.enableLivePitch(reduced: false)
        XCTAssertTrue(scene.catcherArt === PlateCatcherArt.resolve(look, ownFielding: true))
        let view = SKView(frame: CGRect(origin: .zero, size: size))
        view.presentScene(scene)
        defer { view.presentScene(nil) }
        scene.isPaused = true
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let frames = UIGraphicsImageRenderer(size: CGSize(width: 3600, height: 1080), format: format)
        let image = frames.image { context in
            context.cgContext.interpolationQuality = .none
            for tick in 0..<30 {
                autoreleasepool {
                    scene.preparePitch(phase: Double(tick) / 29 * ManualMatchRules.releaseCenter, reduced: false)
                    guard let frame = view.texture(from: scene, crop: CGRect(origin: .zero, size: size))?.cgImage()
                    else { XCTFail("Missing first windup"); return }
                    UIImage(cgImage: frame).draw(in: CGRect(x: tick % 10 * 360, y: tick / 10 * 360, width: 360, height: 360))
                }
            }
        }
        scene.cancelDelivery()
        XCTAssertEqual(scene.childNode(withName: "animatedPitcher")?.yScale, 1)
        XCTAssertEqual(scene.childNode(withName: "plateCatcher")?.yScale, 1)
        let shot = XCTAttachment(image: image)
        shot.name = "flow-sign"
        shot.lifetime = .keepAlways
        add(shot)
    }
}

extension ManagerBattingSidePresentationTests {
    func testFlowBatteryWaitsForSignAndClearsBeforeRelease() {
        let phases = (0...100).map { BallparkMotion(Double($0) / 100) }
        let sign = phases.indices.max { phases[$0].sign < phases[$1].sign }!
        let answer = phases.indices.max { phases[$0].answer < phases[$1].answer }!
        let target = phases.indices.max { phases[$0].set < phases[$1].set }!
        XCTAssertLessThan(sign, answer)
        XCTAssertLessThan(answer, target)
        let foot = CGPoint(x: 180, y: 215)
        let cap = CGPoint(x: 180, y: 177)
        XCTAssertGreaterThan(cap.applying(phases[answer].pitcherResponse(at: foot, first: false, third: false)).y, cap.y)
        for motion in phases {
            let response = motion.pitcherResponse(at: foot, first: true, third: false)
            XCTAssertEqual(foot.applying(response).x, foot.x, accuracy: 0.0001)
            XCTAssertEqual(foot.applying(response).y, foot.y, accuracy: 0.0001)
            if motion.progress >= 0.63 { XCTAssertTrue(response.isIdentity) }
            XCTAssertEqual(motion.check(first: false, third: false), 0)
            XCTAssertEqual(motion.check(first: true, third: false), -motion.check(first: false, third: true))
            if motion.progress >= 0.63 { XCTAssertEqual(motion.answer, 0) }
            if motion.progress >= 0.32 { XCTAssertEqual(motion.check(first: true, third: true), 0) }
        }
        for age in [-1.0, 0, 1, 2] {
            let motion = BallparkMotion(age)
            XCTAssertEqual(motion.mitt, .zero)
            XCTAssertEqual(motion.answer, 0)
        }
    }

    func testFlowCareerMoundAndBenchShowOnlyTheNewlyCommittedPair() throws {
        for hand in ["left", "right"] {
            XCTAssertEqual(CareerGameView.exchangeOnRight(role: .pitcher, hand: hand, order: 0), hand == "left")
            for order in 0..<9 {
                let left = OpponentBatterSide.at(order: order) == .left
                XCTAssertEqual(CareerGameView.exchangeOnRight(role: .batter, hand: hand, order: order),
                               HitRunArt.barrel(left: left).x > 0)
            }
        }
        var match = MatchBenchTests().fresh(.pitcher, home: true)
        let old = try XCTUnwrap(match.bench?.changes)
        let own = PlayerAppearance.creationDefault
        try match.reserveBenchOpportunity()
        let rng = match.random
        match.replaceBenchPitcher(home: true, incoming: 2, reason: "교체 요청")
        let saved = try JSONDecoder().decode(CareerMatch.self, from: JSONEncoder().encode(match))
        let visit = try XCTUnwrap(RecordedExchange.career(saved, previous: old, own: own, number: 18, name: "선발"))
        let record = try XCTUnwrap(saved.bench?.changes.last)
        XCTAssertEqual(visit.role, .relief)
        XCTAssertEqual(visit.outgoing.id, record.outgoing)
        XCTAssertEqual(visit.incoming.id, record.incoming)
        XCTAssertEqual(visit.outgoing.number, 18)
        XCTAssertEqual(saved.random, rng)
        XCTAssertNil(RecordedExchange.career(saved, previous: [record], own: own, number: 18, name: "선발"))
        var offense = MatchBenchTests().fresh()
        offense.settle()
        try offense.reserveBenchOpportunity()
        let prior = try XCTUnwrap(offense.bench?.changes)
        let selected = try XCTUnwrap(offense.bench?.home.fielders[1].id)
        let request = MatchBenchRequest(id: "flow-visit", role: .pinchHit,
            outgoing: try XCTUnwrap(offense.playerRecords?.careerID.uuidString), preferred: selected,
            half: offense.half, order: offense.benchOrder)
        XCTAssertTrue(try offense.requestBench(request).accepted)
        let hitter = try XCTUnwrap(RecordedExchange.career(offense, previous: prior, own: own, number: 7, name: "선발"))
        XCTAssertEqual(hitter.incoming.id, selected)
        XCTAssertEqual(hitter.role, .pinchHit)
        XCTAssertEqual(hitter.outgoing.number, 7)
    }

    func testFlowManagerUsesConfirmedHitterAndPitcherOnlyAtTheirOwnBoundary() throws {
        let source = try game(recorded: true)
        let rules = ManagerMatchRules(version: 6, maximumInnings: 9, battingFatigueVersion: 1,
                                      pitchingVersion: 1, tacticsVersion: 1, battingChangeVersion: 1)
        let club = source.away.teamID
        var live = try ManagerMatchEngine.make(fixture: source.fixture, home: source.home, away: source.away,
                                               rules: rules, seed: 17, managedTeamID: club)
        for _ in 0..<120 where !live.complete && !live.canChangeBatter(teamID: club) {
            try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
        }
        let id = UUID()
        let candidate = try XCTUnwrap(live.availablePinchHitters(teamID: club).first)
        let slot = live.events.count
        let before = live.nextBatterID
        XCTAssertNil(RecordedExchange.manager(live, at: slot, half: live.half, pitcher: false, command: id))
        try ManagerMatchEngine.applyBatterChange(&live, commandID: id, incomingID: candidate.id)
        let hitter = try XCTUnwrap(RecordedExchange.manager(live, at: slot, half: live.half, pitcher: false, command: id))
        XCTAssertEqual(hitter.outgoing.id, before?.uuidString)
        XCTAssertEqual(hitter.incoming.id, candidate.id.uuidString)
        XCTAssertNil(RecordedExchange.manager(live, at: slot, half: live.half, pitcher: false, command: UUID()))
        try flowSheet("compact") { time in
            ExchangeFrame(exchange: hitter, progress: time, compact: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        try flowSheet("bench") { time in ExchangeFrame(exchange: hitter, progress: time).frame(maxHeight: .infinity, alignment: .top) }
        try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
        XCTAssertEqual(live.events.last?.batterID, candidate.id)
        for _ in 0..<140 where !live.complete && !live.canChangePitcher(teamID: club) {
            try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
        }
        let relief = try XCTUnwrap(live.availableRelievers(teamID: club).first)
        let prior = live.currentPitcherID(for: live.defendingTeam)
        try ManagerMatchEngine.applyPitcherChange(&live, to: relief.id, source: .manual)
        let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
        let visit = try XCTUnwrap(RecordedExchange.manager(saved, at: saved.events.count, half: saved.half, pitcher: true))
        XCTAssertEqual(visit.outgoing.id, prior.uuidString)
        XCTAssertEqual(visit.incoming.id, relief.id.uuidString)
        XCTAssertNil(RecordedExchange.manager(saved, at: saved.events.count, half: saved.half - 1, pitcher: true))
        try flowSheet("mound") { time in ExchangeFrame(exchange: visit, progress: time).frame(maxHeight: .infinity, alignment: .top) }
        try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
        XCTAssertEqual(live.events.last?.pitcherID, relief.id)
        XCTAssertEqual(RecordedExchange.manager(live, at: saved.events.count, half: saved.half, pitcher: true)?.id, visit.id)
    }
}

extension ManagerBattingSidePresentationTests {
    private func basesLoadedHomer() -> (MatchHomeRun, InplayCast) {
        let players = [24, 7, 16, 32].map { InplayIdentity(id: String($0), appearance: .creationDefault, number: $0) }
        let profiles = players.map { FieldRunnerProfile(speed: 75, id: $0.id) }
        let play = MatchHomeRun(half: 5, order: 3, seed: 42, power: 80, quality: 1, directionOffset: 0,
            before: Array(profiles.dropFirst()), batter: profiles[0], defenderSpeeds: Array(repeating: 60, count: 9),
            scoreBefore: .init(home: 4, away: 1))
        return (play, InplayCast(runners: Dictionary(uniqueKeysWithValues: players.map { ($0.id, $0) })))
    }

    func testFinaleHomePlateUsesOnlyTheRecordedScorers() throws {
        let (play, cast) = basesLoadedHomer()
        let saved = try JSONDecoder().decode(MatchHomeRun.self, from: JSONEncoder().encode(play))
        let reaction = try XCTUnwrap(InplayReaction.homeRun(saved, cast: cast))
        XCTAssertEqual(reaction.player.id, "24")
        try flowSheet("slam") { progress in InplayReactionFrame(reaction: reaction, progress: progress) }
        XCTAssertEqual(saved, play)
    }

    func testFinaleMissAndBodyHitKeepOneArrivalWithoutPossession() throws {
        let state = MatchPitchState(InplayIntegrationTests().makeMatch())
        let size = CGSize(width: 360, height: 360)
        for hit in [false, true] {
            let x = hit ? 0.12 : 0.84
            let event = MatchPitchEvent(sequence: 1, kind: hit ? .hitByPitch : .loose, before: state, after: state,
                movementBefore: nil, batter: "24", pitcher: "18", catcher: "2", personal: true, direct: true,
                observation: hit ? nil : MatchPitchEventRules.observation(x: x, y: 1.1, defense: 60, escape: 1),
                credit: nil, plateResult: nil)
            let scene = BallparkScene(size: size)
            scene.configure(hand: "right", kit: 1, role: .pitcher, appearance: .creationDefault, jerseyNumber: 18,
                            batterSide: .right)
            scene.enableLivePitch(reduced: false)
            let view = SKView(frame: CGRect(origin: .zero, size: size))
            view.presentScene(scene)
            defer { view.presentScene(nil) }
            scene.isPaused = true
            var arrivals = 0, completions = 0
            XCTAssertTrue(scene.demonstrate(reduceMotion: false, flightDuration: 0.8, x: x, y: hit ? 0.33 : 1.1,
                outcome: hit ? "사구" : "볼", matchJudgment: true, pitchEvent: event,
                onArrival: { arrivals += 1 }, completion: { completions += 1 }))
            let start = ProcessInfo.processInfo.systemUptime + 5
            scene.advanceDelivery(at: start)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: 3600, height: 1080), format: format)
            let image = sheet.image { context in
                context.cgContext.interpolationQuality = .none
                for tick in 0..<30 {
                    autoreleasepool {
                        scene.advanceDelivery(at: start + 0.4 + Double(tick) / 30 + 0.00001)
                        guard let frame = view.texture(from: scene, crop: CGRect(origin: .zero, size: size))?.cgImage()
                        else { XCTFail("Missing delivery"); return }
                        UIImage(cgImage: frame).draw(in: CGRect(x: tick % 10 * 360, y: tick / 10 * 360, width: 360, height: 360))
                    }
                }
            }
            scene.advanceDelivery(at: start + 5)
            XCTAssertEqual(arrivals, 1)
            XCTAssertEqual(completions, 1)
            XCTAssertEqual(scene.childNode(withName: "receivedBaseball")?.isHidden, true)
            scene.cancelDelivery()
            let shot = XCTAttachment(image: image)
            shot.name = hit ? "flow-body" : "flow-block"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testFinaleScoringOrderAndWinningBatteryAreBoundToTheLastRecordedPlay() throws {
        let (play, cast) = basesLoadedHomer()
        let greeting = try XCTUnwrap(InplayReaction.homeRun(play, cast: cast))
        XCTAssertEqual(greeting.accent, .slam)
        XCTAssertEqual(greeting.supporting.map { $0.id }, ["32", "16"])
        XCTAssertEqual(greeting.partner?.id, "7")
        var short = cast
        short.runners["32"] = nil
        XCTAssertNil(InplayReaction.homeRun(play, cast: short)?.accent)

        let fixture = InplayIntegrationTests()
        var match = fixture.makeMatch()
        fixture.plate("홈런", in: &match)
        XCTAssertNil(InplayReaction.ending(match, own: .creationDefault, number: 24))
        for _ in 0..<54 where !match.completed { fixture.plate("삼진", in: &match) }
        XCTAssertTrue(match.completed)
        let original = match
        let final = try XCTUnwrap(InplayReaction.ending(match, own: .creationDefault, number: 24))
        XCTAssertEqual(final.accent, .battery)
        XCTAssertEqual(final.player.id, match.playerRecords?.plateTrace?.last?.pitcher)
        XCTAssertNotEqual(final.player.id, final.partner?.id)
        XCTAssertEqual(final.supporting.count, 1)
        try flowSheet("ending") { progress in InplayReactionFrame(reaction: final, progress: progress) }
        XCTAssertEqual(original, match)
        var club = try game(recorded: true)
        for _ in 0..<240 where !club.complete {
            try ManagerMatchEngine.advancePlateAppearance(&club, capturePresentation: true)
        }
        let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(club))
        let last = try XCTUnwrap(saved.events.last)
        for earlier in saved.events.dropLast() { XCTAssertNil(InplayReaction.ending(saved, event: earlier)) }
        if saved.homeScore != saved.awayScore && last.scored.isEmpty {
            let pair = try XCTUnwrap(InplayReaction.ending(saved, event: last))
            XCTAssertEqual(pair.player.id, last.pitcherID.uuidString)
            XCTAssertEqual(pair.accent, .battery)
        }
        XCTAssertEqual(club, saved)
        club.homeScore = club.awayScore
        XCTAssertNil(InplayReaction.ending(club, event: last))
    }

    func testFinaleWalkOffAndRallyAreDifferentFromAnEqualizer() throws {
        let batter = InplayIdentity(id: "b", appearance: .creationDefault, number: 24)
        let runner = InplayIdentity(id: "r", appearance: .creationDefault, number: 9)
        let cast = InplayCast(runners: ["b": batter, "r": runner])
        let mate = FieldRunnerProfile(speed: 100, id: "r")
        var play = DetailedFieldRules.resolve(half: 17, order: 0, landing: FieldPoint(x: -16, y: 37), flight: 1,
            runners: [nil, nil, mate], batter: FieldRunnerProfile(speed: 100, own: true, id: "b"),
            outs: 0, stats: nil, defending: false, ownBatter: true)
        var before = InplayIntegrationTests().makeMatch()
        before.half = 17
        before.runnerProfiles = [nil, nil, mate]
        var after = before
        after.homeScore = 1
        after.completed = true
        after.runnerProfiles = play.afterRunners
        play.review = MatchFieldReview(before: MatchPitchState(before), after: MatchPitchState(after))
        let welcome = try XCTUnwrap(InplayReaction.field(play, cast: cast))
        XCTAssertEqual(welcome.accent, .walkOff)
        XCTAssertEqual(welcome.partner?.id, runner.id)
        before.awayScore = 1
        after.awayScore = 1
        after.completed = false
        play.review = MatchFieldReview(before: MatchPitchState(before), after: MatchPitchState(after))
        XCTAssertNil(InplayReaction.field(play, cast: cast)?.accent)
        let next = FieldRunnerProfile(speed: 100, id: "s")
        let second = InplayIdentity(id: "s", appearance: .creationDefault, number: 8)
        var two = cast
        two.runners["s"] = second
        var lead = DetailedFieldRules.resolve(half: 3, order: 0, landing: FieldPoint(x: -17, y: 86), flight: 2,
            runners: [nil, next, mate], batter: FieldRunnerProfile(speed: 100, own: true, id: "b"),
            outs: 0, stats: nil, defending: false, ownBatter: true)
        before.half = 3
        before.runnerProfiles = [nil, next, mate]
        after.half = 3
        after.homeScore = 2
        after.runnerProfiles = lead.afterRunners
        lead.review = MatchFieldReview(before: MatchPitchState(before), after: MatchPitchState(after))
        XCTAssertEqual(lead.runs, 2)
        XCTAssertEqual(InplayReaction.field(lead, cast: two)?.accent, .rally)
    }

    func testFinalePitchRecoveryFollowsOnlyTheActualThrowAndKeepsThePaths() throws {
        let match = InplayIntegrationTests().makeMatch()
        for kind in [MatchPitchField.Kind.hitByPitch, .loose, .uncaughtThird] {
            let play = MatchPitchEventRules.field(match: match, id: "pitch:1", kind: kind, observation: nil,
                batter: FieldRunnerProfile(speed: 65, own: true, id: "24"))
            let original = play
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24, ownPosition: nil,
                throwingHand: "right", ownTeamFielding: false)
            let sample = InplayReplay.field(play).actorSampler(sprites, backupRoutes: [:])
            XCTAssertEqual(FieldSpriteAnimation.throwsIn(play).count, kind == .uncaughtThird ? 1 : 0)
            let early = sample(0.15, false, false)[1].motion
            XCTAssertEqual(early.battery != nil, kind != .hitByPitch)
            XCTAssertNil(sample(0.15, true, false)[1].motion.battery)
            let caught = sample(play.pickupAt, false, false)[1].motion
            if kind == .hitByPitch {
                XCTAssertNil(FieldSpriteAnimation.ballContact(play, time: 0, leftIndex: nil))
                XCTAssertFalse(caught.willThrow)
            } else {
                XCTAssertEqual(caught.stage, .catchBall)
                XCTAssertEqual(caught.willThrow, kind == .uncaughtThird)
                let release = sample(play.releaseAt, false, false)
                XCTAssertEqual(release[1].motion.stage == .release, kind == .uncaughtThird)
                XCTAssertEqual(sample(play.ballAt, false, false)[2].motion.baseReceive == .force, kind == .uncaughtThird)
            }
            XCTAssertEqual(play, original)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testStandsFirstAndEighthWithSameCameraAndWarmPreparationSamples() throws {
        let size = CGSize(width: 360, height: 360)
        for evening in [false, true] {
            let name = evening ? "night" : "day"
            let scene = BallparkScene(size: size)
            let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
            let fixture = evening ? "lights-0" : "lights-1"
            var game = InplayIntegrationTests().makeMatch(role: .pitcher, homeID: "pro-stars",
                awayID: evening ? "pro-foxes" : "pro-harbors", fixtureID: fixture)
            game.half = evening ? 14 : 0
            let cast = InplayCast.career(game, half: game.half, order: 0, runners: [], own: look, number: 18, live: true)
            scene.configure(hand: "right", kit: look.kit, role: .pitcher, appearance: look, jerseyNumber: 18, cast: cast)
            scene.enableLivePitch(reduced: false)
            scene.setStadium(StadiumIdentity(homeTeamID: "pro-stars"))
            let board = StadiumBoardContent(homeID: "pro-stars", awayID: evening ? "pro-foxes" : "pro-harbors",
                homeName: "서울", awayName: evening ? "대전" : "인천",
                homeScore: evening ? 4 : 0, awayScore: evening ? 3 : 0, half: evening ? 14 : 0,
                balls: 0, strikes: 0, outs: evening ? 2 : 0)
            scene.setStadiumBoard(board)
            if evening {
                for base in [1, 3] {
                    scene.setLead(FieldRunnerProfile(speed: 70, own: false), base: base,
                                  battingOwn: false, appearance: look, number: 24)
                }
            }
            let view = SKView(frame: CGRect(origin: .zero, size: size))
            view.presentScene(scene)
            defer { view.presentScene(nil) }
            scene.isPaused = true
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: 3600, height: 1080), format: format)
            let image = sheet.image { context in
                context.cgContext.interpolationQuality = .none
                for tick in 0..<30 {
                    autoreleasepool {
                        scene.preparePitch(phase: Double(tick) / 29 * ManualMatchRules.releaseCenter, reduced: false)
                        guard let frame = view.texture(from: scene, crop: CGRect(origin: .zero, size: scene.size))?.cgImage()
                        else { XCTFail("Missing venue"); return }
                        UIImage(cgImage: frame).draw(in: CGRect(x: tick % 10 * 360 + 10, y: tick / 10 * 360, width: 340, height: 360))
                    }
                }
            }
            let shot = XCTAttachment(image: image)
            shot.name = "flow-" + name
            shot.lifetime = .keepAlways
            add(shot)
            var samples = [Double]()
            for _ in 0..<9 {
                scene.cancelDelivery()
                let start = ProcessInfo.processInfo.systemUptime
                for tick in 0..<60 {
                    scene.preparePitch(phase: Double(tick) / 59 * ManualMatchRules.releaseCenter, reduced: false)
                }
                samples.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
            }
            let data = XCTAttachment(data: try JSONEncoder().encode(samples), uniformTypeIdentifier: "public.json")
            data.name = "windup-cpu-ms-" + name
            data.lifetime = .keepAlways
            add(data)
            scene.cancelDelivery()
            XCTAssertEqual(scene.stadiumBoardContent, board)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testStandsPracticeUsesTheSameSwingCellsRegardlessOfRefreshRate() throws {
        let role = InplayIdentity.career("on-deck", teamID: "pro-foxes", away: true)
        for left in [true, false] {
            let hitter = OnDeckHitter(identity: role, left: left)
            func sequence(_ count: Int) -> [HitRunFrame] {
                var poses = [HitRunFrame]()
                for tick in 0..<count {
                    let pose = hitter.practiceFrame(Double(tick) / Double(count - 1) * 2.99 / 3)
                    if poses.last != pose { poses.append(pose) }
                }
                return poses
            }
            let thirty = sequence(30)
            XCTAssertGreaterThan(thirty.count, 12)
            XCTAssertEqual(thirty, sequence(60))
            XCTAssertEqual(thirty, sequence(120))
            XCTAssertTrue(thirty.allSatisfy { $0.left == left })
        }
    }

    func testStandsLightIsStableAndCheeringFollowsTheDisplayedInning() throws {
        let early = BallparkAtmosphere(fixture: "lights-0", half: 11, close: true)
        let late = BallparkAtmosphere(fixture: "lights-0", half: 12, close: true)
        let quiet = BallparkAtmosphere(fixture: "lights-1", half: 14, close: false)
        XCTAssertTrue(early.night)
        XCTAssertFalse(quiet.night)
        XCTAssertEqual(early.color, late.color)
        XCTAssertEqual(early.opacity, late.opacity)
        XCTAssertEqual(early.cheer(0.5), 0.5)
        XCTAssertEqual(late.cheer(0.5), 1)
        XCTAssertEqual(late.cheer(1), 0)
        XCTAssertLessThan(quiet.cheer(1), 0.3)
        for row in [BallparkArt.Row.flags, .bench] {
            let stars = try XCTUnwrap(StandArt.frame(row, 0.5, team: "pro-stars"))
            let foxes = try XCTUnwrap(StandArt.frame(row, 0.5, team: "pro-foxes"))
            XCTAssertEqual(stars.image.size, foxes.image.size)
            XCTAssertNotEqual(stars.image.pngData(), foxes.image.pngData())
        }
    }

    func testStandsUseTheNextLineupSlotIncludingWrapWithoutRewritingHistory() throws {
        let g = try game(recorded: true)
        let restored = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(g))
        for team in [restored.away, restored.home] {
            let order = team.lineup.battingOrder
            for slot in order.indices {
                let away = team.teamID == g.away.teamID
                let next = try XCTUnwrap(OnDeckHitter.manager(team: team, batter: order[slot], away: away))
                XCTAssertEqual(next.identity.id, order[(slot + 1) % 9].uuidString)
                XCTAssertEqual(next.left, !away)
                XCTAssertEqual(next.identity.appearance.uniformTeamID, team.teamID)
                XCTAssertNotNil(next.swing(0.5))
            }
            XCTAssertNil(OnDeckHitter.manager(team: team, batter: UUID(), away: true))
        }
        XCTAssertEqual(restored, g)
        var match = InplayIntegrationTests().makeMatch(role: .pitcher, isHome: true)
        match.awayOrder = 8
        let next = try XCTUnwrap(OnDeckHitter.career(match, own: .creationDefault, number: 18))
        XCTAssertEqual(next.identity.id, match.playerRecords?.away.lineup.first)
        let replay = InplayCast.career(match, half: 0, order: 8, runners: [], own: .creationDefault, number: 18)
        XCTAssertNil(replay.onDeck)
        XCTAssertEqual(replay.visitingClub, match.playerRecords?.away.teamID)
        let manager = InplayCast.manager(game: g, event: nil, batting: g.away, defending: g.home)
        XCTAssertEqual(manager.visitingClub, g.away.teamID)
    }

    func testStandsResetOnFinishReducedMotionAndReuse() throws {
        let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        let game = InplayIntegrationTests().makeMatch(role: .pitcher, homeID: "pro-stars", awayID: "pro-foxes")
        let cast = InplayCast.career(game, half: 0, order: 0, runners: [], own: look, number: 18, live: true)
        let scene = BallparkScene(size: CGSize(width: 320, height: 340))
        var board = StadiumBoardContent(homeID: "pro-stars", awayID: "pro-foxes", homeName: "서울", awayName: "대전",
            homeScore: 1, awayScore: 0, half: 0, balls: 0, strikes: 0, outs: 0)
        for (role, side) in [(PlayerRole.pitcher, OpponentBatterSide.right), (.pitcher, .left), (.batter, .left)] {
            scene.configure(hand: "right", kit: look.kit, role: role, appearance: look, batterSide: side, cast: cast)
            scene.enableLivePitch(reduced: false)
            scene.setStadium(StadiumIdentity(homeTeamID: "pro-stars"))
            board.completed = false
            scene.setStadiumBoard(board)
            let deck = try XCTUnwrap(scene.childNode(withName: "onDeck"))
            let bench = try XCTUnwrap(scene.childNode(withName: "dugout"))
            XCTAssertFalse(deck.isHidden)
            XCTAssertFalse(bench.isHidden)
            XCTAssertEqual(scene.children.filter { $0.name == "parkLight" }.count, 1)
            XCTAssertFalse(bench.frame.intersects(deck.frame))
            if role == .pitcher {
                let map = CGRect(x: side.mapOnRight ? scene.size.width - 148 : 0, y: 0,
                                 width: 148, height: scene.size.height)
                XCTAssertFalse(deck.frame.intersects(map))
                XCTAssertFalse(bench.frame.intersects(map))
            } else {
                let controls = CGRect(x: scene.size.width - 116, y: 0, width: 116, height: 170)
                XCTAssertFalse(deck.frame.intersects(controls))
            }
            XCTAssertEqual(deck.children.filter { $0.name == "onDeckCircle" }.count, 1)
            let mark = try XCTUnwrap(deck.childNode(withName: "onDeckCircle"))
            XCTAssertEqual(mark.position.x, 0)
            XCTAssertLessThan(mark.position.y, 0)
            if role == .pitcher {
                for base in [1, 3] {
                    scene.setLead(FieldRunnerProfile(speed: 70, own: false), base: base,
                                  battingOwn: false, appearance: look, number: 24)
                    let runner = try XCTUnwrap(scene.childNode(withName: "leadRunner-\(base)"))
                    for phase in [0.0, 0.3, 0.65, 1] {
                        scene.preparePitch(phase: phase * ManualMatchRules.releaseCenter, reduced: false)
                        XCTAssertLessThan(runner.frame.maxY, scene.size.height * 0.47)
                        XCTAssertTrue(CGRect(origin: .zero, size: scene.size).contains(runner.frame))
                        XCTAssertFalse(runner.frame.intersects(deck.frame))
                    }
                }
            }
            board.completed = true
            scene.setStadiumBoard(board)
            XCTAssertTrue(deck.isHidden)
            XCTAssertTrue(bench.isHidden)
            board.completed = false
            scene.enableLivePitch(reduced: true)
            scene.setStadiumBoard(board)
            XCTAssertTrue(deck.isHidden)
            XCTAssertTrue(bench.isHidden)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testDefenderStrideDrawsTwelveDistinctStepsInBothGloveOrientations() throws {
        for kind in ["fielder", "catcher"] {
            for facing in FieldFacing.allCases {
                for left in [false, true] {
                    var cells = Set<[Double]>()
                    for angle in FieldingArt.defenderAngles {
                        var motion = FieldSpriteMotion(facing: facing, stage: .run, gait: angle)
                        motion.defenderStride = true
                        let samples = FieldRasterArt.samples(motion, kind: kind, left: left)
                        XCTAssertEqual(samples.count, 1)
                        let sample = try XCTUnwrap(samples.first)
                        XCTAssertEqual(sample.frame.referenceHeight, 124)
                        XCTAssertEqual(sample.mirrored, left)
                        XCTAssertTrue(FieldingArt.usesPalette(sample.frame.file))
                        cells.insert(sample.frame.rect)
                    }
                    XCTAssertEqual(cells.count, 12)
                }
            }
        }
    }

    func testDefenseInBetweensAndGroundTransfersPrepareAsSingleBodies() async throws {
        var requests: [String: FieldRasterArt.Request] = [:]
        func include(_ sample: FieldRasterArt.Sample) {
            let request = FieldRasterArt.Request(sample: sample, kit: 0x174469, skin: 0xb67945,
                hair: 0x251928, number: 27, back: false, style: nil, cut: 0)
            requests[request.key] = request
        }
        for technique in FieldingMotion.Technique.allCases {
            for frame in 0..<27 {
                for step in 1...2 {
                    let pose = FieldingMotion(technique: technique, frame: frame, mirrored: false, inBetween: step)
                    include(try XCTUnwrap(FieldingArt.sample(pose, left: false)))
                }
            }
        }
        XCTAssertEqual(requests.count, 270)
        for drawing in [DefenderDrawing.scoop, .secure, .lift, .finish] {
            for phase in [0.0, 0.5, 1.0] {
                var motion = FieldSpriteMotion(facing: .east, stage: .catchBall)
                motion.groundDrawing = (drawing, phase)
                let sample = try XCTUnwrap(FieldRasterArt.samples(motion, kind: "fielder", left: false).first)
                XCTAssertEqual(sample.frame.file, "defense-transfer-v3.png")
                include(sample)
            }
        }
        XCTAssertEqual(requests.count, 282)
        let prepared = await FieldRasterArt.prepare(requests)
        let images = try XCTUnwrap(prepared).images
        XCTAssertEqual(images.count, requests.count)
        for (key, image) in images { try assertSingleSilhouette(image, key) }
    }
}

extension ManagerBattingSidePresentationTests {
    func testGroundDefensePreparesBothMotionPoliciesBetweenTimelineTicks() async throws {
        for scenario in [FieldVerificationScenario.single, .groundOut] {
            let play = try scenario.make()
            let replay = InplayReplay.field(play)
            let sprites = FieldReplaySprites(appearance: PlayerAppearance(kit: 2), jerseyNumber: 27,
                ownPosition: "P", throwingHand: "left", ownTeamFielding: true)
            let routes = replay.backupRoutes
            let sample = replay.actorSampler(sprites, backupRoutes: routes)
            let plan = await sprites.timelineRequests(for: replay, layout: .wide, backupRoutes: routes)
            let keys = try XCTUnwrap(plan)
            for reduced in [false, true] {
                var missing = Set<String>()
                for time in stride(from: 0.004, through: replay.duration, by: 1.0 / 120) {
                    for actor in sample(time, reduced, false) where actor.kind != "runner" {
                        let shown = InplayFieldProjection.motion(actor.motion, at: actor.point, size: InplayFieldLayout.wide.sceneSize)
                        let art = FieldRasterArt.samples(shown, kind: actor.kind, left: actor.own)
                        let pose = try XCTUnwrap(art.first)
                        let look = sprites.appearance
                        let request = FieldRasterArt.Request(sample: pose,
                            kit: actor.teamOwn ? look.uniformColor : look.opponentUniformColor,
                            skin: actor.colors.skin, hair: actor.colors.hair, number: actor.number,
                            back: shown.facing.back && actor.kind != "catcher",
                            style: actor.teamOwn ? look.uniformStyle : look.opponentUniformStyle, cut: actor.colors.cut)
                        if keys[request.key] == nil { missing.insert(request.key) }
                    }
                }
                XCTAssertTrue(missing.isEmpty, "\(scenario.rawValue) reduced=\(reduced) missing=\(missing.sorted())")
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testSavedTagAtHomeShowsTheRetirementAndManagerPlayOnTheOriginalClock() async throws {
        let out = DetailedFieldRules.resolveFly(half: 0, order: 0, landing: .init(x: 10, y: 89.4), flight: 5.5,
            runners: [nil, nil, FieldRunnerProfile(speed: 60)], batter: FieldRunnerProfile(speed: 60),
            outs: 0, stats: nil, defending: true, ownBatter: false, relayEnabled: false)
        try out.validate()
        XCTAssertTrue(out.out)
        try await recordSequence("home-out", play: out, index: out.receiver, anchor: out.controlAt, fps: 60)

        let template = try game(recorded: true)
        for seed in 17...48 {
            var live = try ManagerMatchEngine.make(fixture: template.fixture, home: template.home,
                away: template.away, rules: ManagerMatchRules(maximumInnings: 9), seed: UInt64(seed))
            for _ in 0..<240 where !live.complete {
                try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
                guard let play = live.events.last?.presentation?.play, play.targetBase == 4,
                      play.receiver == 1, !play.force,
                      FieldSpriteAnimation.motion(play, index: 1, time: play.controlAt).platePose == .plateHold,
                      let runner = play.runners.first(where: { $0.from == play.targetRunner }),
                      runner.destination == 4, let end = runner.nodes.last, end.point.distance(to: DetailedFieldRules.bases[4]) < 1
                else { continue }
                let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
                try saved.validate()
                let restored = try XCTUnwrap(saved.events.last?.presentation?.play)
                try await recordSequence("home-manager", play: restored, index: 1, anchor: restored.controlAt, fps: 60)
                XCTAssertEqual(saved, live)
                return
            }
        }
        XCTFail("Missing recorded home tag")
    }
}

extension ManagerBattingSidePresentationTests {
    func testPixelCoverageUsesPhysicalAspectFitAndSourceLevels() throws {
        let view = SKView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        view.contentScaleFactor = 2
        let size = CGSize(width: 400, height: 600)
        XCTAssertEqual(InplayPixelScale.fieldPixels(size: size, view: view), 1.5)
        view.bounds.size = CGSize(width: 800, height: 600)
        XCTAssertEqual(InplayPixelScale.fieldPixels(size: size, view: view), 2)
        let pose = HitRunFrame(left: true, index: 16)
        let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        let art = try XCTUnwrap(HitRunArt.resolve(pose, appearance: look, number: 24))
        let source = try XCTUnwrap(art.image.cgImage)
        let pixels = InplaySpritePixels.source(art.image)
        XCTAssertTrue(pixels === InplaySpritePixels.source(art.image))
        XCTAssertTrue(pixels.sampled(InplayPixelScale(coverage: 1.5)) === pixels)
        let ranges: [(CGFloat, InplayPixelScale)] = [
            (0.95, .original), (0.72, .threeQuarters), (0.34, .half),
            (0.22, .third), (0.15, .quarter), (0.11, .sixth), (0.075, .eighth)
        ]
        for (coverage, expected) in ranges.reversed() {
            let scale = InplayPixelScale(coverage: coverage)
            XCTAssertEqual(scale, expected)
            let level = pixels.sampled(scale)
            XCTAssertTrue(pixels.sampled(scale) === level)
            let image = try XCTUnwrap(level.image.cgImage)
            let ratio = Double(scale.rawValue) / Double(InplayPixelScale.original.rawValue)
            XCTAssertEqual(image.width, Int((Double(source.width) * ratio).rounded()))
            XCTAssertEqual(image.height, Int((Double(source.height) * ratio).rounded()))
            XCTAssertEqual(level.texture.filteringMode, .nearest)
            if scale == .half {
                let data = try XCTUnwrap(image.dataProvider?.data)
                let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
                var ink = 0
                for y in 0..<image.height {
                    for x in 0..<image.width {
                        let offset = y * image.bytesPerRow + 4 * x
                        if bytes[offset + 3] == 255 { ink += 1 }
                        else if bytes[offset + 3] != 0 { return XCTFail("Unresolved dot edge") }
                    }
                }
                XCTAssertGreaterThan(ink, 0)
                XCTAssertLessThan(ink, image.width * image.height)
            }
        }
        XCTAssertTrue(pixels.image === art.image)
    }

    func testOutfieldPixelLevelsAndBallKeepPickupAndReplayAnchors() async throws {
        let play = try FieldVerificationScenario.doubleHit.make()
        XCTAssertEqual(DetailedFieldRules.names[play.fielder], "LF")
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 27,
            ownPosition: "LF", throwingHand: "right", ownTeamFielding: true)
        let replay = InplayReplay.field(play)
        let preparation = FieldReplayPreparation(replay: replay, sprites: sprites, layout: .portrait)
        let images = await preparation.images(for: replay.eventID)
        let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: try XCTUnwrap(images),
            scoreText: "0 : 0", stadium: StadiumIdentity(homeTeamID: "pro-stars"), layout: .portrait)
        await scene.preload()
        scene.setCamera(.fixed)
        scene.setPreviewTime(play.pickupAt)
        let ball = scene.ballPosition, actors = scene.actorPositions
        let level = try XCTUnwrap(scene.actorPixelScales[play.fielder])
        let diameter = scene.ballDiameter
        XCTAssertGreaterThan(diameter, 2)
        XCTAssertLessThan(diameter, 5)
        scene.setCamera(.replay)
        XCTAssertGreaterThan(scene.fieldTransform.a, 1)
        let zoomed = try XCTUnwrap(scene.actorPixelScales[play.fielder])
        XCTAssertGreaterThan(zoomed.rawValue, level.rawValue)
        XCTAssertEqual(scene.actorPositions, actors)
        XCTAssertEqual(scene.ballPosition, ball)
        scene.setPreviewTime(play.ballAt)
        XCTAssertGreaterThan(scene.ballDiameter, diameter)
        scene.setCamera(.fixed)
        scene.setPreviewTime(play.pickupAt)
        XCTAssertEqual(scene.actorPixelScales[play.fielder], level)
        XCTAssertEqual(scene.actorPositions, actors)
        XCTAssertEqual(scene.ballPosition, ball)
        XCTAssertEqual(scene.ballDiameter, diameter)
    }
}

extension ManagerBattingSidePresentationTests {
    func testFlyClearsTheDisplayedCapOfNonReceivingInfieldersInLiveAndReplay() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27,
                                         ownPosition: "P", throwingHand: "right", ownTeamFielding: true)
        for scenario in [FieldVerificationScenario.firstBasePopup, .thirdBasePopup, .relay] {
            let play = try scenario.make(ownBatter: false)
            let replay = InplayReplay.field(play)
            let sample = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
            let t = (play.flight + 0.44) / 2
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                for reduced in [false, true] {
                    let actors = sample(t, reduced, false)
                    for i in 0...5 where i != play.fielder {
                        let actor = actors[i]
                        let unit = InplayFieldProjection.actorScale(actor.point, size: size)
                        let foot = InplayFieldProjection.point(actor.point, size: size)
                        let offset = actor.motion.waitingOffset
                        let cap = CGPoint(x: foot.x + offset.x * unit, y: foot.y + (offset.y - 19) * unit)
                        let look = InplayBallLook.frame(replay, at: t, size: size, ball: cap,
                            actors: actors, leftIndex: nil, swingLeft: nil, reduced: reduced)
                        XCTAssertEqual(look.ground, InplayFieldProjection.point(FieldNode.sample(play.ball, at: t), size: size))
                        XCTAssertEqual(look.arc, 0)
                        XCTAssertTrue(look.strokes.isEmpty)
                        XCTAssertGreaterThan(look.diameter, 1)
                        XCTAssertLessThan(look.diameter, 2)
                        XCTAssertGreaterThan(look.ballOpacity, 0.9)
                    }
                    let clear = InplayBallLook.frame(replay, at: t, size: size,
                        ball: CGPoint(x: size.width / 2, y: 10), actors: actors,
                        leftIndex: nil, swingLeft: nil, reduced: reduced)
                    XCTAssertGreaterThan(clear.diameter, 7)
                    if !reduced { XCTAssertGreaterThan(clear.arc, 0) }
                }
            }
        }
    }

    func testFlyMarkerClearsEveryOutfielderAndPreservesTheBallOnSeek() async throws {
        let play = try FieldVerificationScenario.catchBoundary.make()
        let replay = InplayReplay.field(play)
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 27,
            ownPosition: "CF", throwingHand: "right", ownTeamFielding: true)
        let t = play.pickupAt - 0.1
        for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
            for reduced in [false, true] {
                let actors = sprites.actors(play, time: t, reduced: reduced, finished: false)
                for index in 6...8 {
                    let p = actors[index].point
                    let foot = InplayFieldProjection.point(p, size: size)
                    let unit = InplayFieldProjection.actorScale(p, size: size)
                    func marker(_ height: Double) -> InplayBallLook {
                        InplayBallLook.frame(replay, at: t, size: size,
                            ball: CGPoint(x: foot.x, y: foot.y - unit * height),
                            actors: actors, leftIndex: nil, swingLeft: nil, reduced: reduced)
                    }
                    let head = marker(22), shoulder = marker(15)
                    XCTAssertGreaterThan(head.diameter, 1)
                    XCTAssertLessThan(head.rimRadius, 3 * unit)
                    XCTAssertEqual(head.arc, 0)
                    XCTAssertTrue(head.strokes.isEmpty)
                    XCTAssertLessThanOrEqual(head.diameter, shoulder.diameter)
                    XCTAssertGreaterThanOrEqual(head.ballOpacity, 0.6)
                    XCTAssertLessThan(head.ballOpacity, 1)
                    XCTAssertEqual(marker(5).ballOpacity, 1)
                    XCTAssertGreaterThan(marker(48).diameter, head.diameter)
                    XCTAssertGreaterThan(marker(70).diameter, marker(48).diameter)
                }
            }
        }
        let preparation = FieldReplayPreparation(replay: replay, sprites: sprites, layout: .portrait)
        let images = await preparation.images(for: replay.eventID)
        let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: try XCTUnwrap(images),
            scoreText: "0 : 0", stadium: StadiumIdentity(homeTeamID: "pro-stars"), layout: .portrait)
        await scene.preload()
        for time in [t, play.pickupAt, play.releaseAt + 0.25, t] {
            scene.setPreviewTime(time)
            let point = replay.ballPoint(time: time, size: scene.size, leftIndex: nil, swingLeft: nil)
            XCTAssertEqual(scene.ballPosition.x, point.x, accuracy: 0.001)
            XCTAssertEqual(scene.ballPosition.y, scene.size.height - point.y, accuracy: 0.001)
            XCTAssertTrue(scene.ballVisible)
            if time == t || time == play.pickupAt { XCTAssertLessThan(scene.ballDiameter, 2) }
        }
    }

    func testFirstBaseLaneSeparatesTheBatterWithoutMovingTheBagOrOtherPlays() throws {
        var sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 24,
            ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        for play in try [runningPlay(.pickoff), runningPlay(.rundown), runningPlay(.steal), clubTag()] {
            let cast = sprites.actors(play, time: play.controlAt, reduced: false, finished: false)
            XCTAssertFalse(cast.contains { $0.motion.usesFirstBaseLane })
        }
        for scenario in [FieldVerificationScenario.single, .groundOut, .doublePlay, .doubleHit, .throwError] {
            let original = try scenario.make(ownBatter: true)
            let play = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(original))
            let index = try XCTUnwrap(play.runners.firstIndex { $0.from == 0 })
            for left in [false, true] {
                sprites.cast.batterLeft = left
                for reduced in [true, false] {
                    for size in [CGSize(width: 320, height: 480), InplayFieldLayout.wide.sceneSize] {
                        checkLane(play, scenario: scenario, index: index, sprites: sprites, reduced: reduced, size: size)
                    }
                }
            }
            XCTAssertEqual(original, play)
        }
    }

    private func checkLane(_ play: MatchDetailedPlay, scenario: FieldVerificationScenario, index: Int,
                           sprites: FieldReplaySprites, reduced: Bool, size: CGSize) {
        let batter = play.runners[index]
        let arrival = batter.arrival(at: 1) ?? batter.arrival
        let force = scenario == .single || scenario == .groundOut || scenario == .doublePlay
        var previous: CGPoint?
        for tick in 0...60 {
            let time = arrival * Double(tick) / 60
            let cast = sprites.actors(play, time: time, reduced: reduced, finished: false)
            for actor in cast where actor.kind != "runner" {
                XCTAssertEqual(InplayFieldProjection.firstBaseOffset(actor, size: size), .zero)
            }
            let actor = cast[play.fielders.count + index]
            let offset = InplayFieldProjection.firstBaseOffset(actor, size: size)
            XCTAssertEqual(actor.motion.usesFirstBaseLane, force, scenario.rawValue)
            if !force || tick == 0 { XCTAssertEqual(offset, .zero) }
            if scenario != .single { continue }
            let foot = InplayFieldProjection.point(actor.point, size: size)
            let x = foot.x + offset.x
            let y = foot.y + offset.y
            if let previous {
                XCTAssertGreaterThanOrEqual(x + 0.01, previous.x)
                XCTAssertLessThanOrEqual(y, previous.y + 0.01)
            }
            previous = CGPoint(x: x, y: y)
            let unit = InplayFieldProjection.actorScale(actor.point, size: size)
            XCTAssertLessThan(x + 12 * unit, size.width)
            if tick == 60 {
                XCTAssertEqual(actor.point, DetailedFieldRules.bases[1])
                XCTAssertGreaterThan(offset.x, 8 * unit)
                XCTAssertLessThan(offset.y, 2 * unit)
                if !reduced {
                    XCTAssertEqual(actor.motion.hitRun?.index, 56)
                    // Inside heel of the planted v09 sample is 14 source pixels left of the pivot.
                    let heel = x - 14 * HitRunArt.rect(foot: .zero, scale: unit).width / 160
                    XCTAssertGreaterThan(heel, foot.x)
                    XCTAssertLessThan(heel - foot.x, 4 * unit)
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testBaseLeadsSeparateOccupiedBagsAndRespectShiftedCover() {
        let size = CGSize(width: 400, height: 600)
        let standard = DetailedFieldRules.positions
        for alignment in ManagerDefensiveAlignment.allCases {
            let positions = alignment.positions
            for base in 1...3 {
                let bag = InplayFieldProjection.point(DetailedFieldRules.bases[base], size: size)
                let hold = BaseLead(base, windup: 0)
                let cover = hold.coverIndex(in: positions)
                let set = hold.fieldOffset(in: positions, size: size)
                XCTAssertEqual(cover, base == 2 ? (alignment == .right ? 5 : 3) : base + 1)
                XCTAssertEqual(set.x.sign, base == 3 ? .plus : .minus)
                XCTAssertEqual(set.y.sign, base == 1 ? .minus : .plus)
                let foot = InplayFieldProjection.point(positions[cover], size: size)
                for tick in 0...60 {
                    let p = Double(tick) / 30
                    let sample = BaseLead(base, windup: min(1, p), flight: max(0, p - 1))
                    let offset = sample.fieldOffset(in: positions, size: size)
                    let shade = sample.coverOffset(in: positions, size: size)
                    if positions[cover] != standard[cover] { XCTAssertEqual(shade, .zero) }
                    let dx = bag.x + offset.x - foot.x - shade.x
                    let dy = bag.y + offset.y - foot.y - shade.y
                    XCTAssertGreaterThan(hypot(dx, dy), 0.045 * size.width)
                    XCTAssertGreaterThanOrEqual(abs(offset.x), abs(set.x))
                    if tick == 30 { XCTAssertGreaterThan(abs(offset.x), abs(set.x)) }
                    if tick == 60 { XCTAssertEqual(offset, set) }
                }
            }
        }
        var custom = standard
        custom[2] = FieldPoint(x: 16, y: 22)
        let customLead = BaseLead(1, windup: 0.5)
        XCTAssertEqual(customLead.coverOffset(in: custom, size: size), .zero)
        XCTAssertNotEqual(customLead.fieldOffset(in: custom, size: size),
                          customLead.fieldOffset(in: standard, size: size))
    }

    func testLiveLeadPairLifecycleReservationAndMirroredPitchCamera() throws {
        let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        let runner = FieldRunnerProfile(speed: 70, own: true)
        for role in [PlayerRole.batter, .pitcher] {
            let scene = BallparkScene(size: CGSize(width: 320, height: 320))
            scene.configure(hand: "right", kit: look.kit, role: role, appearance: look, jerseyNumber: 24)
            scene.enableLivePitch(reduced: false)
            for base in 1...3 {
                let name = base == 2 ? "automaticRunner-2" : "leadRunner-\(base)"
                let bag = "baseCover-\(base)"
                for _ in 0..<2 {
                    scene.setLead(runner, base: base, battingOwn: role == .batter, appearance: look, number: 24)
                }
                if role == .pitcher && base == 2 {
                    XCTAssertNil(scene.childNode(withName: name))
                    XCTAssertNil(scene.childNode(withName: bag))
                    continue
                }
                let waiting = try XCTUnwrap(scene.childNode(withName: name))
                let cover = try XCTUnwrap(scene.childNode(withName: bag))
                XCTAssertEqual(scene.children.filter { $0.name == bag }.count, 1)
                XCTAssertEqual(scene.children.filter { $0.name == name }.count, 1)
                XCTAssertGreaterThan(abs(waiting.position.x - cover.position.x), 0.05 * scene.size.width)
                let anchor = waiting.position
                if base == 1 && role == .batter {
                    scene.setLead(runner, base: base, battingOwn: true, appearance: look, number: 24, reserved: true)
                    XCTAssertLessThan(try XCTUnwrap(scene.childNode(withName: name)).position.x, anchor.x)
                }
                if role == .pitcher {
                    scene.preparePitch(phase: ManualMatchRules.releaseCenter * 0.8, reduced: false)
                    XCTAssertEqual(waiting.position.x > anchor.x, base == 1)
                    scene.cancelDelivery()
                    XCTAssertEqual(waiting.position, anchor)
                    scene.preparePitch(phase: ManualMatchRules.releaseCenter * 0.8, reduced: true)
                    XCTAssertEqual(waiting.position, anchor)
                    scene.cancelDelivery()
                }
                scene.setLead(nil, base: base, battingOwn: false, appearance: look, number: 24)
                XCTAssertNil(scene.childNode(withName: name))
                XCTAssertNil(scene.childNode(withName: bag))
            }
        }
    }

    func testRecordedPickAndStealStartFromTheLeadBeforeTheSavedFirstStep() throws {
        for kind in [MatchRunningField.Kind.pickoff, .steal, .rundown] {
            let play = try runningPlay(kind)
            let runner = try XCTUnwrap(play.runners.first)
            let start = runner.nodes[1].at
            let cue = kind == .pickoff ? play.releaseAt : 0
            let ready = FieldSpriteAnimation.runner(runner, play: play, time: cue)
            XCTAssertEqual(ready.motion.facing, .west)
            XCTAssertNil(ready.motion.breakFrame)
            XCTAssertEqual(ready.point, runner.nodes[0].point)
            let turn = FieldSpriteAnimation.runner(runner, play: play, time: start - 0.001)
            XCTAssertEqual(turn.point, ready.point)
            XCTAssertEqual(turn.motion.breakFrame, 2)
            XCTAssertEqual(turn.motion.facing, kind == .pickoff ? .southEast : .northWest)
            XCTAssertNil(FieldSpriteAnimation.runner(runner, play: play, time: start - 0.001, reduced: true).motion.breakFrame)
            let go = FieldSpriteAnimation.runner(runner, play: play, time: start + 0.01)
            XCTAssertNotEqual(go.point, turn.point)
            XCTAssertEqual(go.motion.breakFrame, 3)
            try play.validate()
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testTagLaneAndThrowMarkerProtectTheRunnerWithoutMovingTheBase() throws {
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 24,
            ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        for play in try [runningPlay(.pickoff), runningPlay(.steal), clubTag()] {
            let index = try XCTUnwrap(play.runners.firstIndex { $0.from == play.targetRunner })
            let runner = play.runners[index]
            let original = play
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                for reduced in [true, false] {
                    let t = max(runner.arrival, play.controlAt)
                    let actors = sprites.actors(play, time: t, reduced: reduced, finished: false)
                    let actor = actors[play.fielders.count + index]
                    let lane = InplayFieldProjection.runnerOffset(actor, size: size)
                    let scale = InplayFieldProjection.actorScale(actor.point, size: size)
                    XCTAssertEqual(actor.point, DetailedFieldRules.bases[play.targetBase])
                    XCTAssertGreaterThan(lane.x * (play.targetBase == 1 ? -1 : 1), 2 * scale)
                    XCTAssertLessThan(abs(lane.x), 6 * scale)
                    XCTAssertEqual(InplayFieldProjection.runnerOffset(actors[play.receiver], size: size), .zero)
                    let foot = InplayFieldProjection.point(actor.point, size: size)
                    let head = CGPoint(x: foot.x + lane.x, y: foot.y + lane.y - 20 * scale)
                    let marker = InplayBallLook.frame(.field(play), at: t, size: size, ball: head,
                        actors: actors, leftIndex: nil, swingLeft: nil, reduced: reduced)
                    XCTAssertGreaterThan(marker.diameter, 1)
                    XCTAssertLessThan(marker.diameter, 3 * size.width / 310)
                    XCTAssertTrue(marker.strokes.isEmpty)
                    XCTAssertEqual(marker.arc, 0)
                }
            }
            if play.runningEvent?.kind == .steal {
                let entry = FieldSpriteAnimation.runner(runner, play: play, time: runner.arrival - 0.42)
                XCTAssertGreaterThan(entry.motion.tagLane.x, 12)
            }
            XCTAssertEqual(play, original)
        }
        let pivot = try FieldVerificationScenario.doublePlay.make()
        for runner in pivot.runners {
            XCTAssertEqual(FieldSpriteAnimation.runner(runner, play: pivot, time: pivot.controlAt).motion.tagLane, .zero)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testPivotAndCutoffStepBetweenTheOriginalCatchAndReleaseAnchors() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        for scenario in [FieldVerificationScenario.doublePlay, .relay] {
            let original = try scenario.make()
            let saved = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(original))
            let events = FieldSpriteAnimation.throwsIn(saved)
            XCTAssertEqual(events.count, 2)
            let pass = try XCTUnwrap(events.last)
            let replay = InplayReplay.field(saved)
            let sample = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
            let index = pass.fielder
            let span = pass.releaseAt - pass.caughtAt
            var finishes = Set<[Double]>()
            var steps = 0
            for tick in 0...120 {
                let t = pass.caughtAt + span * Double(tick) / 120
                let actors = sample(t, false, false)
                let middle = actors[index]
                let m = middle.motion
                let prior = FieldSpriteAnimation.motion(saved, index: index, time: t)
                XCTAssertEqual(middle.point, FieldNode.sample(saved.fielders[index], at: t))
                XCTAssertEqual(m.facing, prior.facing)
                XCTAssertEqual(m.ballInThrowingHand, prior.ballInThrowingHand)
                XCTAssertEqual(m.bodyOffset, prior.bodyOffset)
                XCTAssertNil(actors[saved.fielder].motion.transferFootwork)
                XCTAssertNil(actors[pass.receiver].motion.transferFootwork)
                for left in [false, true] {
                    let current = try XCTUnwrap(FieldRasterArt.samples(m, kind: "fielder", left: left).first)
                    XCTAssertEqual(current.weight, 1)
                    for hand in [false, true] {
                        XCTAssertEqual(FieldRasterArt.contact(m, kind: "fielder", left: left, hand: hand),
                                       FieldRasterArt.contact(prior, kind: "fielder", left: left, hand: hand))
                    }
                    var fixed = m
                    fixed.transferFootwork = nil
                    let old = try XCTUnwrap(FieldRasterArt.samples(fixed, kind: "fielder", left: left).first)
                    if current.frame.rect != old.frame.rect {
                        XCTAssertEqual(m.transferFootwork, .step)
                        XCTAssertTrue(["transferExtract", "transferPlant"].contains(current.frame.action))
                        XCTAssertTrue(m.ballInThrowingHand)
                        steps += 1
                    }
                }
            }
            XCTAssertGreaterThan(steps, 0)
            for tick in 0...36 {
                let t = pass.releaseAt + 0.081 + Double(tick) / 120
                let m = sample(t, false, false)[index].motion
                if case .some(.finish(_)) = m.transferFootwork {
                    let frame = try XCTUnwrap(FieldRasterArt.samples(m, kind: "fielder", left: false).first)
                    XCTAssertEqual(frame.frame.file, "defense-transfer-v3.png")
                    finishes.insert(frame.frame.rect)
                }
            }
            XCTAssertEqual(finishes.count, 13)
            XCTAssertEqual(saved, original)
            try saved.validate()
        }
    }

    func testBothRelayViewsPrepareTheLoadStepAndFinishWithReducedFallbacks() async throws {
        for scenario in [FieldVerificationScenario.doublePlay, .relay] {
            let play = try scenario.make()
            let pass = try XCTUnwrap(FieldSpriteAnimation.throwsIn(play).last)
            let replay = InplayReplay.field(play)
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27,
                ownPosition: DetailedFieldRules.names[pass.fielder], throwingHand: "left", ownTeamFielding: true)
            let sample = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
            let t0 = pass.caughtAt - 0.15
            guard case .some(.load(_)) = sample(t0, false, false)[pass.fielder].motion.transferFootwork else {
                return XCTFail("Expected a glove lift before the incoming throw")
            }
            XCTAssertNil(sample(pass.caughtAt - 0.04, false, false)[pass.fielder].motion.transferFootwork)
            let t1 = pass.caughtAt + (pass.releaseAt - pass.caughtAt) * 0.45
            for layout in [InplayFieldLayout.wide, .portrait] {
                let requests = await sprites.timelineRequests(for: replay, layout: layout, backupRoutes: replay.backupRoutes)
                let plan = try XCTUnwrap(requests)
                for t in [t0, t1, pass.releaseAt + 0.188] {
                    XCTAssertNotNil(sample(t, false, false)[pass.fielder].motion.transferFootwork)
                    XCTAssertNil(sample(t, false, true)[pass.fielder].motion.transferFootwork)
                    XCTAssertNil(sample(t, true, false)[pass.fielder].motion.transferFootwork)
                    for reduced in [false, true] {
                        let actor = sample(t, reduced, false)[pass.fielder]
                        let motion = InplayFieldProjection.motion(actor.motion, at: actor.point, size: layout.sceneSize)
                        let pose = try XCTUnwrap(FieldRasterArt.samples(motion, kind: actor.kind, left: actor.own).first)
                        XCTAssertTrue(plan.values.contains { $0.frame.file == pose.frame.file && $0.frame.rect == pose.frame.rect })
                    }
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testRecordedManagerPivotAndCutoffReplayTheirSavedTransfersAfterReopen() throws {
        let template = try game(recorded: true)
        var seen = Set<String>()
        // Keep the ordinary lineups for the long relay. For the pivot,
        // match a slower batting order against a quick infield so a throw
        // from second is viable. The engine still decides both throws.
        var hitters = template.away.players, defenders = template.home.players
        for i in hitters.indices {
            hitters[i].abilities.speed = 10
            hitters[i].abilities.power = 12
        }
        for i in defenders.indices {
            defenders[i].abilities.speed = 95
            defenders[i].abilities.defense = 95
            defenders[i].abilities.arm = 95
        }
        func roster(_ team: ManagerMatchTeam, _ players: [ManagerWorldPlayer]) -> ManagerMatchTeam {
            ManagerMatchTeam(teamID: team.teamID, players: players, lineup: team.lineup, starterID: team.starterID,
                             battingSides: team.battingSides, registrationVersion: team.registrationVersion)
        }
        for seed in 17...32 where seen.count < 2 {
            let home = seed == 17 ? template.home : roster(template.home, defenders)
            let away = seed == 17 ? template.away : roster(template.away, hitters)
            var live = try ManagerMatchEngine.make(fixture: template.fixture, home: home, away: away,
                rules: ManagerMatchRules(maximumInnings: 9), seed: UInt64(seed))
            for _ in 0..<240 where !live.complete && seen.count < 2 {
                try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
                guard let scene = live.events.last?.presentation, let original = scene.play,
                      original.secondThrow != nil || original.relay != nil else { continue }
                let key = original.secondThrow != nil ? "pivot" : "cutoff"
                guard !seen.contains(key), let pass = FieldSpriteAnimation.throwsIn(original).last,
                      pass.releaseAt + 0.20 < scene.stopAt else { continue }
                let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
                try saved.validate()
                let event = try XCTUnwrap(saved.events.last)
                let play = try XCTUnwrap(event.presentation?.play)
                XCTAssertEqual(play, original)
                XCTAssertNil(play.runningEvent)
                XCTAssertEqual(FieldSpriteAnimation.throwsIn(play).count, 2)
                XCTAssertEqual(pass.fielder, play.relay?.fielder ?? play.receiver)
                let home = !event.half.isMultiple(of: 2)
                let cast = InplayCast.manager(game: saved, event: event, batting: home ? saved.home : saved.away,
                                             defending: home ? saved.away : saved.home)
                let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                                 throwingHand: "right", ownTeamFielding: true, cast: cast)
                let replay = InplayReplay.field(play)
                let sample = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
                let span = pass.releaseAt - pass.caughtAt
                let gather = pass.caughtAt + min(0.10, span * 0.25)
                let windup = pass.releaseAt - min(0.20, span * 0.50)
                let step = gather + (windup - gather) * 0.75
                let after = pass.releaseAt + 0.20
                XCTAssertEqual(sample(step, false, false)[pass.fielder].motion.transferFootwork, .step)
                guard case .some(.finish(_)) = sample(after, false, false)[pass.fielder].motion.transferFootwork else {
                    return XCTFail("Missing follow-through for recorded \(key)")
                }
                for time in [pass.caughtAt, step, pass.releaseAt, after, step] {
                    let before = sprites.actors(original, time: time, reduced: false, finished: false)[pass.fielder]
                    let actor = sample(time, false, false)[pass.fielder]
                    XCTAssertEqual(actor.point, FieldNode.sample(original.fielders[pass.fielder], at: time))
                    XCTAssertEqual(actor.motion.transferFootwork, before.motion.transferFootwork)
                    XCTAssertEqual(actor.motion.ballInThrowingHand, before.motion.ballInThrowingHand)
                    let size = InplayFieldLayout.portrait.sceneSize
                    XCTAssertEqual(replay.ballPoint(time: time, size: size, leftIndex: nil),
                                   FieldBallPresentation.point(original, time: time, size: size, leftIndex: nil))
                }
                XCTAssertEqual(saved, live)
                let proof = XCTAttachment(string: "seed=\(seed) event=\(event.number) fielder=\(pass.fielder) catch=\(pass.caughtAt) release=\(pass.releaseAt) stop=\(scene.stopAt) outs=\(play.outsAdded)")
                proof.name = "manager-reopen-\(key)"
                proof.lifetime = .keepAlways
                add(proof)
                seen.insert(key)
            }
        }
        XCTAssertEqual(seen, ["pivot", "cutoff"])
    }
}

extension ManagerBattingSidePresentationTests {
    func testTransferBallClearsPivotAndCutoffWithoutMovingTheCatch() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        for play in try [FieldVerificationScenario.relay.make(), FieldVerificationScenario.doublePlay.make()] {
            let transfer = try XCTUnwrap(FieldSpriteAnimation.throwsIn(play).last)
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                for t in [transfer.caughtAt, transfer.caughtAt + 0.1, transfer.releaseAt] {
                    let p = FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)
                    let actors = sprites.actors(play, time: t, reduced: false, finished: false)
                    let marker = InplayBallLook.frame(.field(play), at: t, size: size, ball: p,
                        actors: actors, leftIndex: nil, swingLeft: nil, reduced: false)
                    XCTAssertEqual(marker.ground, InplayFieldProjection.point(FieldNode.sample(play.ball, at: t), size: size))
                    XCTAssertGreaterThan(marker.diameter, 1)
                    XCTAssertLessThan(marker.diameter, 4.0 * size.width / 310)
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testVacatedBagCoverAndOutfieldBackupUseDistinctStopsWithoutACatch() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        for (scenario, cover, trail) in [(FieldVerificationScenario.firstBasePopup, 3, 8), (.thirdBasePopup, 5, 6)] {
            let play = try scenario.make()
            let saved = play
            let replay = InplayReplay.field(play), routes = replay.backupRoutes
            let sample = replay.actorSampler(sprites, backupRoutes: routes)
            XCTAssertNil(routes[play.fielder])
            for i in [cover, trail] {
                let route = try XCTUnwrap(routes[i])
                XCTAssertEqual(route.coversBag, i == cover)
                let end = try XCTUnwrap(route.nodes.last)
                var previous = 0.0
                for tick in (1...60).reversed() {
                    let t = end.at - Double(tick) / 120
                    let actor = sample(t, false, false)[i]
                    XCTAssertEqual(actor.point, FieldNode.sample(route.nodes, at: t))
                    XCTAssertGreaterThan(actor.motion.gait, previous)
                    previous = actor.motion.gait
                }
                let plant = sample(end.at - 0.001, false, false)[i].motion
                let finalFrame = Int(plant.gait * 6 / .pi) % 12
                XCTAssertTrue([3, 9].contains(finalFrame))
                let t = end.at + 0.23
                let stopped = sample(t, false, false)[i]
                let lift = try XCTUnwrap(stopped.motion.supportLift)
                if i == cover { XCTAssertGreaterThan(lift, 0.8) }
                else { XCTAssertLessThan(lift, 0.1) }
                XCTAssertEqual(stopped.point, end.point)
                XCTAssertEqual(stopped.motion.stage, .ready)
                XCTAssertEqual(stopped.motion.facing, route.motion(at: t).facing)
                XCTAssertFalse(stopped.motion.willThrow)
                XCTAssertFalse(stopped.motion.ballInThrowingHand)
                XCTAssertEqual(stopped.motion.baseReceive, .none)
                XCTAssertEqual(stopped.motion.bodyOffset, .zero)
                XCTAssertNil(sample(t, true, false)[i].motion.supportLift)
                XCTAssertNil(sample(t, false, true)[i].motion.supportLift)
                XCTAssertEqual(sample(t, false, false)[i].motion.supportLift, lift)
            }
            let catchFrame = sample(play.pickupAt, false, false)[play.fielder]
            XCTAssertNil(catchFrame.motion.supportLift)
            XCTAssertEqual(catchFrame.point, FieldNode.sample(play.fielders[play.fielder], at: play.pickupAt))
            XCTAssertEqual(play, saved)
            try play.validate()
        }
    }

    func testBackupPreparationIncludesEveryStopAndExcludesThrowAndRecoveryOwners() async throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: "LF",
                                         throwingHand: "left", ownTeamFielding: true)
        for scenario in [FieldVerificationScenario.thirdBasePopup, .deepGap, .doublePlay, .fieldError] {
            let play = try scenario.make()
            let replay = InplayReplay.field(play), routes = replay.backupRoutes
            XCTAssertNil(routes[play.fielder])
            for pass in FieldSpriteAnimation.throwsIn(play) {
                XCTAssertNil(routes[pass.fielder])
                XCTAssertNil(routes[pass.receiver])
            }
            if let error = play.misplay { XCTAssertNil(routes[error.recoverer]) }
            let actors = replay.actorSampler(sprites, backupRoutes: routes)
            let requests = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: routes)
            let plan = try XCTUnwrap(requests)
            var checked = 0
            for (index, route) in routes {
                let end = try XCTUnwrap(route.nodes.last)
                for t in stride(from: end.at + 0.004, through: min(play.duration, end.at + 0.39), by: 1.0 / 60) {
                    for reduced in [false, true] {
                        let actor = actors(t, reduced, false)[index]
                        let motion = InplayFieldProjection.motion(actor.motion, at: actor.point, size: InplayFieldLayout.portrait.sceneSize)
                        let frames = FieldRasterArt.samples(motion, kind: actor.kind, left: actor.own)
                        XCTAssertEqual(frames.count, 1)
                        let pose = try XCTUnwrap(frames.first)
                        XCTAssertEqual(actor.point, end.point)
                        XCTAssertEqual(pose.weight, 1)
                        XCTAssertNotEqual(pose.frame.action, "catch")
                        XCTAssertEqual(motion.supportLift != nil, !reduced)
                        XCTAssertTrue(plan.values.contains { $0.frame.file == pose.frame.file && $0.frame.rect == pose.frame.rect })
                        checked += 1
                    }
                }
            }
            XCTAssertGreaterThan(checked, 0, scenario.rawValue)
        }
    }

    func testManagerReopenedPlayKeepsSupportingFielderAndRecordedBall() throws {
        var game = try game(recorded: true)
        for _ in 0..<180 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
            guard let recorded = game.events.last?.presentation?.play, recorded.battedBall != nil,
                  recorded.special == nil, recorded.appeal == nil, recorded.review?.ruling?.kind != .foul else { continue }
            let routes = FieldBackupRoutes.make(recorded)
            guard let index = routes.keys.sorted().first(where: { $0 >= 2 }),
                  let end = routes[index]?.nodes.last, end.at + 0.2 < recorded.duration else { continue }
            let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
            let event = try XCTUnwrap(saved.events.last)
            let play = try XCTUnwrap(event.presentation?.play)
            let home = !event.half.isMultiple(of: 2)
            let cast = InplayCast.manager(game: saved, event: event, batting: home ? saved.home : saved.away,
                                         defending: home ? saved.away : saved.home)
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                             throwingHand: "right", ownTeamFielding: true, cast: cast)
            let t = end.at + 0.2
            let replay = InplayReplay.field(play)
            let frame = replay.actors(sprites, time: t, reduced: false, finished: false)
            XCTAssertNotNil(frame[index].motion.supportLift)
            XCTAssertEqual(frame[index].point, end.point)
            XCTAssertEqual(frame[play.fielder].point, FieldNode.sample(recorded.fielders[play.fielder], at: t))
            let size = InplayFieldLayout.portrait.sceneSize
            XCTAssertEqual(replay.ballPoint(time: t, size: size, leftIndex: nil),
                           FieldBallPresentation.point(recorded, time: t, size: size, leftIndex: nil))
            XCTAssertEqual(game, saved)
            try saved.validate()
            return
        }
        XCTFail("Expected a recorded supporting route")
    }
}

extension ManagerBattingSidePresentationTests {
    func testCornerPopupKeepsTheBallVisibleWithoutCoveringTheFieldersFace() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        for scenario in [FieldVerificationScenario.firstBasePopup, .thirdBasePopup] {
            let play = try scenario.make()
            let t = play.pickupAt - 0.1
            let replay = InplayReplay.field(play)
            XCTAssertTrue([2, 4].contains(play.fielder))
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                for reduced in [false, true] {
                    let actors = sprites.actors(play, time: t, reduced: reduced, finished: false)
                    let point = actors[play.fielder].point
                    let foot = InplayFieldProjection.point(point, size: size)
                    let unit = InplayFieldProjection.actorScale(point, size: size)
                    let head = CGPoint(x: foot.x, y: foot.y - 19 * unit)
                    let marker = InplayBallLook.frame(replay, at: t, size: size, ball: head,
                        actors: actors, leftIndex: nil, swingLeft: nil, reduced: reduced)
                    XCTAssertEqual(marker.ground, InplayFieldProjection.point(FieldNode.sample(play.ball, at: t), size: size))
                    XCTAssertGreaterThan(marker.diameter, 1)
                    XCTAssertGreaterThanOrEqual(marker.ballOpacity, 0.6)
                    XCTAssertLessThan(marker.ballOpacity, 1)
                    XCTAssertLessThan(marker.rimRadius, 3 * unit)
                    XCTAssertEqual(marker.arc, 0)
                    XCTAssertTrue(marker.strokes.isEmpty)
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testPitchSituationVariesOnlyTheReadBeforeRelease() {
        for mask in 0..<8 {
            let first = mask & 1 != 0, second = mask & 2 != 0, third = mask & 4 != 0
            for outs in 0...2 {
                let situation = PitchSituation(first: first, second: second, third: third, outs: outs)
                let ordinary = mask == 0 || (mask == 1 && outs < 2)
                XCTAssertEqual(situation.level == 0, ordinary)
                var lastLead = -1.0, lastCover = -1.0
                for tick in 0...100 {
                    let p = Double(tick) / 100
                    let lead = situation.leadPhase(p), cover = situation.fieldPhase(p)
                    XCTAssertGreaterThan(lead, lastLead)
                    XCTAssertGreaterThan(cover, lastCover)
                    lastLead = lead
                    lastCover = cover
                    let look = BallparkMotion(p).check(first: first, third: third)
                    if ordinary || tick == 0 || tick == 100 {
                        XCTAssertEqual(lead, p)
                        XCTAssertEqual(cover, p)
                    } else {
                        XCTAssertGreaterThan(lead, p)
                        XCTAssertGreaterThan(cover, lead)
                    }
                    if ordinary || tick == 0 || tick >= 43 {
                        XCTAssertEqual(situation.glance(p, ordinary: look), look)
                    }
                }
            }
        }
        let loaded = PitchSituation(first: true, second: true, third: true, outs: 0)
        let scoring = PitchSituation(first: false, second: true, third: false, outs: 0)
        let twoOut = PitchSituation(first: false, second: true, third: false, outs: 2)
        XCTAssertGreaterThan(loaded.leadPhase(0.5), twoOut.leadPhase(0.5))
        XCTAssertGreaterThan(twoOut.leadPhase(0.5), scoring.leadPhase(0.5))
        // Second alone changes the lead, but neither corner has a runner to check.
        XCTAssertEqual(scoring.glance(0.21, ordinary: 0), 0)
        XCTAssertEqual(twoOut.glance(0.21, ordinary: 0), 0)
        let windup = BallparkMotion(0.21)
        let foot = CGPoint(x: 201, y: 308)
        let transform = windup.pitcherResponse(at: foot, first: true, third: true, situation: loaded)
        XCTAssertLessThan(transform.b, 0)
        XCTAssertEqual(foot.applying(transform).x, foot.x, accuracy: 0.0001)
        XCTAssertEqual(foot.applying(transform).y, foot.y, accuracy: 0.0001)
        XCTAssertEqual(BallparkMotion(1).pitcherResponse(at: foot, first: true, third: true, situation: loaded), .identity)
    }

    func testLivePressureLeadCancelsAndResetsWithoutChangingThePlantedPositions() throws {
        let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        let scene = BallparkScene(size: CGSize(width: 320, height: 320))
        scene.configure(hand: "right", kit: look.kit, role: .pitcher, appearance: look, jerseyNumber: 24)
        scene.enableLivePitch(reduced: false)
        for base in 1...3 {
            scene.setLead(FieldRunnerProfile(speed: 70, own: false), base: base, battingOwn: false, appearance: look, number: 24)
        }
        let runner = try XCTUnwrap(scene.childNode(withName: "leadRunner-1"))
        let fielder = try XCTUnwrap(scene.childNode(withName: "baseCover-1"))
        let start = runner.position, bag = fielder.position
        let phase = ManualMatchRules.releaseCenter * 0.38
        scene.preparePitch(phase: phase, reduced: false)
        let ordinary = runner.position
        scene.cancelDelivery()
        scene.pitchSituation = PitchSituation(first: true, second: true, third: true, outs: 2)
        for _ in 0..<2 {
            scene.preparePitch(phase: ManualMatchRules.releaseCenter * 0.21, reduced: false)
            // From behind the pitcher, third base is on screen right.
            XCTAssertLessThan(try XCTUnwrap(scene.childNode(withName: "animatedPitcher")).zRotation, 0)
            scene.preparePitch(phase: phase, reduced: false)
            XCTAssertGreaterThan(runner.position.x, ordinary.x)
            scene.cancelDelivery()
            XCTAssertEqual(runner.position, start)
            XCTAssertEqual(fielder.position, bag)
            scene.preparePitch(phase: phase, reduced: true)
            XCTAssertEqual(runner.position, start)
            XCTAssertEqual(fielder.position, bag)
            scene.cancelDelivery()
        }
        scene.configure(hand: "left", kit: look.kit, role: .batter, appearance: look, jerseyNumber: 24)
        XCTAssertEqual(scene.pitchSituation.level, 0)
        XCTAssertNil(scene.childNode(withName: "leadRunner-1"))
    }
}

extension ManagerBattingSidePresentationTests {
    func testPopupCameraTracksTheCoreAndLeavesSpaceForTheCatchAndRunners() throws {
        for scenario in [FieldVerificationScenario.firstBasePopup, .thirdBasePopup, .relay, .deepGap] {
            let play = try scenario.make()
            let original = play
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                let bounds = CGRect(origin: .zero, size: size)
                func project(_ t: Double, _ mode: InplayFairCamera, stop: Double? = nil) -> CGAffineTransform {
                    mode.field(play, time: t, end: stop ?? play.duration, size: size,
                        ball: FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil),
                        ground: InplayFieldProjection.point(FieldNode.sample(play.ball, at: t), size: size))
                }
                let cut = play.pickupAt - 0.02
                XCTAssertGreaterThan(project(cut, .live).a, 1.05)
                XCTAssertTrue(project(cut, .fixed).isIdentity)
                XCTAssertTrue(project(cut, .live, stop: cut).isIdentity)
                XCTAssertTrue(project(0.52, .live).isIdentity)
                XCTAssertTrue(project(play.duration, .live).isIdentity)
                let pickup = project(cut, .live)
                for step in 1...Int(play.duration * 60) {
                    let t = Double(step) / 60
                    let transform = project(t, .live)
                    let ball = FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)
                    XCTAssertTrue(bounds.insetBy(dx: 8, dy: 8).contains(ball.applying(transform)))
                    if scenario == .thirdBasePopup || scenario == .firstBasePopup {
                        let bag = InplayFieldProjection.point(play.landing, size: size)
                        XCTAssertTrue(bounds.insetBy(dx: 15, dy: 35).contains(bag.applying(transform)))
                        for base in [1, 3] {
                            let corner = InplayFieldProjection.point(DetailedFieldRules.bases[base], size: size)
                            XCTAssertTrue(bounds.insetBy(dx: 16, dy: 8).contains(corner.applying(transform)))
                        }
                        for runner in play.runners {
                            let foot = InplayFieldProjection.point(FieldNode.sample(runner.nodes, at: t), size: size)
                            XCTAssertTrue(bounds.insetBy(dx: 12, dy: 8).contains(foot.applying(transform)))
                        }
                        let prior = project(t - 1.0 / 60, .live)
                        let center = CGPoint(x: bounds.midX, y: bounds.midY)
                        let now = center.applying(transform), then = center.applying(prior)
                        XCTAssertLessThan(hypot(now.x - then.x, now.y - then.y), 9)
                    }
                }
                XCTAssertEqual(project(cut, .live), pickup)
            }
            XCTAssertEqual(play, original)
        }
    }

    func testPopupCoreStaysReadableWhenCrossingTheCap() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        let play = try FieldVerificationScenario.thirdBasePopup.make()
        let t = play.pickupAt - 0.05
        let actors = sprites.actors(play, time: t, reduced: false, finished: false)
        let point = actors[play.fielder].point
        let size = InplayFieldLayout.portrait.sceneSize
        let foot = InplayFieldProjection.point(point, size: size)
        let height = 19 * InplayFieldProjection.actorScale(point, size: size)
        let look = InplayBallLook.frame(.field(play), at: t, size: size, ball: CGPoint(x: foot.x, y: foot.y - height),
            actors: actors, leftIndex: nil, swingLeft: nil, reduced: false)
        XCTAssertGreaterThanOrEqual(look.diameter, 1.7)
        XCTAssertGreaterThanOrEqual(look.ballOpacity, 0.8)
        XCTAssertEqual(look.arc, 0)
        XCTAssertTrue(look.strokes.isEmpty)
    }
}

extension ManagerBattingSidePresentationTests {
    private func trafficPlay() throws -> MatchDetailedPlay {
        let hit = try XCTUnwrap(FieldVerificationScenario.tagUp.make().battedBall)
        let slow = FieldRunnerProfile(speed: 15)
        var play = DetailedFieldRules.resolveFly(half: 0, order: 0, landing: hit.landing, flight: hit.flight,
            runners: [slow, slow, FieldRunnerProfile(speed: 100)], batter: FieldRunnerProfile(speed: 60), outs: 0,
            stats: .init(version: 3, speed: 60, defense: 60, arm: 60, position: "CF", activeTraits: [], positionMastery: 100),
            defending: true, ownBatter: false)
        play.ball = hit.nodes + play.ball.filter { $0.at > hit.flight }
        play.battedBall = hit
        play.version = 5
        try play.validate()
        return play
    }

    func testLoadedTagUpKeepsEveryRunnerOnTheirOwnDepartureClock() throws {
        let play = try trafficPlay()
        let original = play
        XCTAssertEqual(play.runs, 1)
        XCTAssertEqual(play.runners.count, 4)
        let lead = try XCTUnwrap(play.runners.first { $0.from == 3 })
        let start = try XCTUnwrap(lead.nodes.dropLast().last?.at)
        XCTAssertGreaterThan(start, play.flight)
        let pivot = (start + play.flight) / 2
        let load = FieldSpriteAnimation.runner(lead, play: play, time: pivot)
        XCTAssertGreaterThan(load.motion.runnerCompression, 0.18)
        XCTAssertEqual(load.point, DetailedFieldRules.bases[3])
        XCTAssertEqual(FieldSpriteAnimation.runner(lead, play: play, time: start).motion.runnerPose, .accelerate)
        for runner in play.runners where runner.from == 1 || runner.from == 2 {
            XCTAssertEqual(runner.from, runner.destination)
            for i in 0...Int(play.duration * 60) {
                let time = Double(i) / 60
                let read = FieldSpriteAnimation.runner(runner, play: play, time: time)
                XCTAssertEqual(read.point, DetailedFieldRules.bases[runner.from])
                XCTAssertNil(read.motion.runnerStride)
                XCTAssertNil(read.motion.breakFrame)
                XCTAssertEqual(read.motion.runnerPose, .settled)
            }
            let t = play.releaseAt + 0.02
            let ready = FieldSpriteAnimation.runner(runner, play: play, time: t)
            XCTAssertGreaterThan(ready.motion.runnerCompression, 0.10)
            XCTAssertEqual(FieldSpriteAnimation.runner(runner, play: play, time: t, reduced: true).motion.runnerCompression, 0.04)
            let exit = FieldSpriteAnimation.runner(runner, play: play, time: play.ballAt + 0.25)
            XCTAssertEqual(exit.motion.runnerCompression, 0.04, accuracy: 0.001)
            XCTAssertNotEqual(ready.motion.facing, exit.motion.facing)
            XCTAssertEqual(FieldSpriteAnimation.runner(runner, play: play, time: t).motion.facing, ready.motion.facing)
        }
        XCTAssertEqual(play, original)
    }

    func testWaitingRunnersClearBothCornersAndRejoinTheRecordedPath() throws {
        let play = try trafficPlay()
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: false)
        let at = play.pickupAt + 0.1
        for reduced in [false, true] {
            let actors = sprites.actors(play, time: at, reduced: reduced, finished: false)
            for (index, runner) in play.runners.enumerated() {
                let actor = actors[play.fielders.count + index]
                guard runner.from == 1 || runner.from == 3 else {
                    XCTAssertEqual(actor.motion.tagLane, .zero)
                    continue
                }
                XCTAssertEqual(actor.point, DetailedFieldRules.bases[runner.from])
                let fielder = actors[runner.from == 1 ? 2 : 4]
                for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                    let offset = InplayFieldProjection.runnerOffset(actor, size: size)
                    let runnerX = InplayFieldProjection.point(actor.point, size: size).x + offset.x
                    let coverX = InplayFieldProjection.point(fielder.point, size: size).x
                    XCTAssertGreaterThan((runnerX - coverX) * (runner.from == 1 ? 1 : -1),
                                         6 * InplayFieldProjection.actorScale(actor.point, size: size))
                }
            }
            let lead = try XCTUnwrap(play.runners.firstIndex { $0.from == 3 })
            let run = sprites.actors(play, time: play.pickupAt + 1, reduced: reduced, finished: false)
            XCTAssertEqual(run[play.fielders.count + lead].motion.tagLane, .zero)
        }
    }

    func testMultipleRunnerReadsRespectActualManagerBreaksAfterReopen() throws {
        var game = try game(recorded: true)
        for _ in 0..<200 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
            guard let original = game.events.last?.presentation?.play, original.runners.count >= 3,
                  (original.outsBefore ?? 2) < 2, original.special == nil, original.misplay == nil,
                  original.appeal == nil, original.review?.ruling == nil,
                  original.pitchEvent == nil, original.runningEvent == nil,
                  let runner = original.runners.first(where: { $0.from > 0 && $0.destination > $0.from }) else { continue }
            let reopened = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
            try reopened.validate()
            let play = try XCTUnwrap(reopened.events.last?.presentation?.play)
            let move = try XCTUnwrap(zip(runner.nodes, runner.nodes.dropFirst()).first { $0.0.point != $0.1.point })
            let start = max(play.fly?.caught == true ? play.flight : 0, move.0.at - 0.26)
            guard start < move.0.at else { continue }
            let time = (move.0.at + start) / 2
            let frame = FieldSpriteAnimation.runner(runner, play: play, time: time)
            XCTAssertEqual(frame.point, move.0.point)
            XCTAssertGreaterThan(frame.motion.runnerCompression, 0.11)
            XCTAssertEqual(FieldSpriteAnimation.runner(runner, play: play, time: move.0.at).point, move.0.point)
            for other in play.runners {
                let end = FieldSpriteAnimation.runner(other, play: play, time: other.arrival)
                XCTAssertEqual(end.point, other.nodes.last?.point)
            }
            XCTAssertEqual(reopened, game)
            XCTAssertEqual(original, play)
            return
        }
        XCTFail("Expected an actual saved multi-runner play")
    }
}

extension ManagerBattingSidePresentationTests {
    func testOverrunPlantsAndSlideSettlesWithinSavedEndWithoutMovingTheBags() throws {
        let one = try FieldVerificationScenario.single.make()
        let first = try XCTUnwrap(one.runners.first)
        XCTAssertEqual(first.destination, 1)
        let before = one
        let contact = FieldSpriteAnimation.runner(first, play: one, time: first.arrival)
        XCTAssertEqual(contact.point, DetailedFieldRules.bases[1])
        let mid = FieldSpriteAnimation.runner(first, play: one, time: first.arrival + 0.2)
        XCTAssertEqual(mid.motion.runnerPose, .decelerate)
        XCTAssertEqual(mid.motion.runnerCompression, 0.085, accuracy: 0.00001)
        let stride = try XCTUnwrap(mid.motion.runnerStride)
        XCTAssertNotEqual(stride.angle, mid.motion.gait)
        XCTAssertLessThanOrEqual(mid.point.distance(to: contact.point), 1.8)
        let quiet = FieldSpriteAnimation.runner(first, play: one, time: first.arrival + 0.2, reduced: true)
        XCTAssertEqual(quiet.point, contact.point)
        XCTAssertNil(quiet.motion.runnerStride)
        let stop = FieldSpriteAnimation.runner(first, play: one, time: one.duration)
        XCTAssertEqual(stop.motion.runnerPose, .settled)
        XCTAssertNil(stop.motion.runnerStride)
        XCTAssertEqual(one, before)

        let two = try FieldVerificationScenario.doubleHit.make()
        let runner = try XCTUnwrap(two.runners.first)
        XCTAssertEqual(runner.destination, 2)
        let turn = try XCTUnwrap(runner.arrival(at: 1))
        XCTAssertEqual(FieldSpriteAnimation.runner(runner, play: two, time: turn).motion.tagLane, .zero)
        let bag = DetailedFieldRules.bases[2]
        for i in 0...40 {
            let t = runner.arrival + Double(i) / 100
            let frame = FieldSpriteAnimation.runner(runner, play: two, time: t)
            XCTAssertEqual(frame.point, bag)
            XCTAssertGreaterThan(frame.motion.tagLane.x, 6)
            XCTAssertLessThan(frame.motion.tagLane.x, 8)
            let receiver = FieldSpriteAnimation.motion(two, index: two.receiver, time: t)
            XCTAssertEqual(receiver.tagLane, .zero)
            if i < 24 {
                XCTAssertEqual(frame.motion.runnerPose, .slide)
                XCTAssertEqual(frame.motion.runnerCompression, 0)
            } else {
                XCTAssertTrue(frame.motion.plantedAfterSlide)
                XCTAssertNil(frame.motion.slideFrame)
                XCTAssertNil(frame.motion.runnerStride)
                XCTAssertEqual(frame.motion.runnerCompression, 0.07 * pow(sin(.pi * Double(i - 24) / 16), 2), accuracy: 0.00001)
            }
        }
        let saved = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(two))
        try saved.validate()
        XCTAssertEqual(two, saved)
    }

    func testThrowerRecoversOnlyAfterReleaseAndLeavesTheFinalCatchIntact() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: false)
        for scenario in [FieldVerificationScenario.doublePlay, .relay] {
            let play = try scenario.make()
            let passes = FieldSpriteAnimation.throwsIn(play)
            let pass = try XCTUnwrap(passes.last)
            XCTAssertEqual(passes.count, 2)
            func pose(_ age: Double, reduced: Bool = false, finished: Bool = false) -> FieldSpriteMotion {
                sprites.actors(play, time: pass.releaseAt + age, reduced: reduced, finished: finished)[pass.fielder].motion
            }
            for age in [-0.01, 0, 0.20, 0.38, 0.80] { XCTAssertNil(pose(age).supportLift) }
            XCTAssertNil(pose(0.58, reduced: true).supportLift)
            XCTAssertNil(pose(0.58, finished: true).supportLift)
            let reset = try XCTUnwrap(pose(0.58).supportLift)
            XCTAssertEqual(reset, 1.0 / 3 - 0.32, accuracy: 0.00001)
            XCTAssertFalse(pose(0.58).ballInThrowingHand)
            let at = sprites.actors(play, time: pass.receivedAt, reduced: false, finished: false)
            XCTAssertNil(at[pass.receiver].motion.supportLift)
            XCTAssertEqual(at[pass.receiver].point, FieldNode.sample(play.fielders[pass.receiver], at: pass.receivedAt))
            XCTAssertEqual(pose(0.58).supportLift, reset)
            let start = try XCTUnwrap(passes.first)
            let last = sprites.actors(play, time: play.duration, reduced: false, finished: false)[start.fielder]
            let final = sprites.actors(play, time: play.duration, reduced: false, finished: true)[start.fielder]
            XCTAssertEqual(final.point, last.point)
            XCTAssertEqual(final.motion.facing, last.motion.facing)
            XCTAssertNil(final.motion.supportLift)
            try play.validate()
        }
    }

    func testActualManagerOverrunFinishesOnTheSameReopenedClock() throws {
        var live = try game(recorded: true)
        for _ in 0..<200 where !live.complete {
            try ManagerMatchEngine.advancePlateAppearance(&live, capturePresentation: true)
            guard let scene = live.events.last?.presentation, let play = scene.play, play.battedBall != nil,
                  play.misplay == nil, play.special == nil, play.runningEvent == nil,
                  let first = play.runners.first(where: { $0.from == 0 && $0.destination == 1 && !$0.out }),
                  first.nodes.last?.point == DetailedFieldRules.bases[1], scene.stopAt > first.arrival + 0.2 else { continue }
            let saved = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(live))
            try saved.validate()
            let replay = try XCTUnwrap(saved.events.last?.presentation)
            let restored = try XCTUnwrap(replay.play)
            let time = first.arrival + 0.2
            let a = FieldSpriteAnimation.runner(first, play: play, time: time)
            let b = FieldSpriteAnimation.runner(first, play: restored, time: time)
            XCTAssertEqual(a.point, b.point)
            XCTAssertGreaterThan(a.motion.runnerCompression, 0.08)
            XCTAssertEqual(a.motion.gait, b.motion.gait)
            XCTAssertEqual(a.motion.runnerCompression, b.motion.runnerCompression)
            XCTAssertEqual(replay.stopAt, scene.stopAt)
            XCTAssertEqual(saved, live)
            return
        }
        XCTFail("Expected an actual manager single with a visible overrun")
    }
}

extension ManagerBattingSidePresentationTests {
    func testLiveAndWideReplayPrepareTheGloveResetWithItsReducedPose() async throws {
        for scenario in [FieldVerificationScenario.doublePlay, .relay] {
            let play = try scenario.make()
            let pass = try XCTUnwrap(FieldSpriteAnimation.throwsIn(play).last)
            let replay = InplayReplay.field(play)
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27,
                ownPosition: DetailedFieldRules.names[pass.fielder], throwingHand: "left", ownTeamFielding: true)
            let sample = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
            for layout in [InplayFieldLayout.wide, .portrait] {
                let requests = await sprites.timelineRequests(for: replay, layout: layout, backupRoutes: replay.backupRoutes)
                let plan = try XCTUnwrap(requests)
                for i in 1..<24 {
                    let time = pass.releaseAt + 0.38 + Double(i) / 60
                    guard time < play.duration else { break }
                    for reduced in [false, true] {
                        let actor = sample(time, reduced, false)[pass.fielder]
                        let motion = InplayFieldProjection.motion(actor.motion, at: actor.point, size: layout.sceneSize)
                        XCTAssertEqual(motion.supportLift != nil, !reduced)
                        let pose = try XCTUnwrap(FieldRasterArt.samples(motion, kind: actor.kind, left: actor.own).first)
                        XCTAssertTrue(plan.values.contains { $0.frame.file == pose.frame.file && $0.frame.rect == pose.frame.rect })
                    }
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testRelayCapKeepsAContrastingCoreDuringTheTransfer() throws {
        let play = try FieldVerificationScenario.relay.make()
        let relay = try XCTUnwrap(play.relay)
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: true)
        let t = relay.receiveAt
        let actors = sprites.actors(play, time: t, reduced: false, finished: false)
        let fielder = actors[relay.fielder]
        for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
            let foot = InplayFieldProjection.point(fielder.point, size: size)
            let head = CGPoint(x: foot.x, y: foot.y - 19 * InplayFieldProjection.actorScale(fielder.point, size: size))
            let look = InplayBallLook.frame(.field(play), at: t, size: size, ball: head,
                actors: actors, leftIndex: nil, swingLeft: nil, reduced: false)
            XCTAssertEqual(look.diameter, 1.95, accuracy: 0.001)
            XCTAssertLessThan(look.diameter, 2)
            XCTAssertGreaterThan(look.rimRadius - look.diameter / 2, 0.45)
            XCTAssertGreaterThan(look.ballOpacity, 0.9)
            XCTAssertEqual(look.arc, 0)
            XCTAssertTrue(look.strokes.isEmpty)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testHomeRunJogMeetsTheCornerOnTheSameFeetAtBothSpeedLimits() throws {
        for speed in [0.0, 60.0, 100.0] {
            let play = MatchHomeRun(half: 0, order: 0, seed: 42, power: 72, quality: 0.9, directionOffset: 0,
                                    before: [nil, nil, nil], batter: FieldRunnerProfile(speed: speed, own: true),
                                    defenderSpeeds: Array(repeating: 60, count: 9))
            let runner = try XCTUnwrap(play.runners.first { $0.from == 0 })
            let touch = try XCTUnwrap(runner.arrival(at: 1))
            for left in [false, true] {
                for (offset, index) in [(-0.421, 59 + 4), (-0.419, 75), (0, 85), (0.239, 90), (0.241, 91 + 9)] {
                    let time = touch + offset
                    let sample = FieldSpriteAnimation.homeRunRunner(runner, time: time, reduced: false)
                    XCTAssertEqual(sample.point, FieldNode.sample(runner.nodes, at: time))
                    let frame = HitRunFrame.field(runner, left: left, homeRun: true, time: time,
                                                  motion: sample.motion, reduced: false)
                    XCTAssertEqual(frame?.index, index, "speed \(speed) left \(left) offset \(offset)")
                }
            }
        }
    }

    func testCornerClipPlantsOnceAtRecordedFirstAndSeeksInEitherBox() throws {
        let play = try doubleForCorner()
        let runner = try XCTUnwrap(play.runners.first { $0.from == 0 })
        let touch = try XCTUnwrap(runner.arrival(at: 1))
        for left in [false, true] {
            func frame(_ offset: Int) throws -> Int {
                let time = touch + Double(offset) / 120
                let motion = FieldSpriteAnimation.runner(runner, play: play, time: time).motion
                return try XCTUnwrap(HitRunFrame.contactExit(runner, play: play, left: left,
                    time: time, motion: motion, reduced: false)).index
            }
            let offsets = -60...48
            let frames = try offsets.map(frame)
            let corner = frames.filter { (75...90).contains($0) }
            XCTAssertEqual(corner.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } }, Array(75...90))
            XCTAssertEqual(try frame(-1), 84)
            XCTAssertEqual(try frame(0), 85)
            XCTAssertEqual(try offsets.reversed().map(frame), Array(frames.reversed()))
            let motion = FieldSpriteAnimation.runner(runner, play: play, time: touch, reduced: true).motion
            XCTAssertNil(HitRunFrame.contactExit(runner, play: play, left: left,
                time: touch, motion: motion, reduced: true))
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testRightBoxClearsCatcherWithoutChangingTheRecordedRoute() throws {
        let play = try doubleForCorner()
        let runner = try XCTUnwrap(play.runners.firstIndex { $0.from == 0 })
        let homer = MatchHomeRun(half: 0, order: 0, seed: 42, power: 72, quality: 0.9, directionOffset: 0,
                                 before: [nil, nil, nil], batter: FieldRunnerProfile(speed: 60, own: true),
                                 defenderSpeeds: Array(repeating: 60, count: 9))
        for left in [false, true] {
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24, ownPosition: nil,
                throwingHand: "right", ownTeamFielding: false, cast: InplayCast(batterLeft: left, battingFinish: .basic, startsAtBarrel: true))
            for t in [0.0, 0.66, 0.70, 0.74, 0.78, 1.68] {
                let actors = sprites.actors(play, time: t, reduced: false, finished: false)
                let catcher = actors[1], batter = actors[play.fielders.count + runner]
                XCTAssertEqual(catcher.point, FieldNode.sample(play.fielders[1], at: t))
                if left || t == 0 || t > 1.5 {
                    XCTAssertEqual(catcher.motion.waitingOffset, .zero)
                    continue
                }
                let hit = try XCTUnwrap(batter.motion.hitRun)
                for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                    let foot = InplayFieldProjection.point(catcher.point, size: size)
                    let scale = InplayFieldProjection.actorScale(catcher.point, size: size)
                    let gap = (foot.y - hit.foot(at: batter.point, size: size).y) / scale
                    XCTAssertGreaterThan(gap + catcher.motion.waitingOffset.y, 22)
                }
            }
            for (reduced, finished) in [(false, true), (true, false)] {
                let still = sprites.actors(play, time: 0.72, reduced: reduced, finished: finished)
                XCTAssertEqual(still[1].motion.waitingOffset, .zero)
            }
            let crossing = sprites.actors(homer, time: 1.12, reduced: false)[1]
            XCTAssertEqual(crossing.motion.waitingOffset.y, left ? 0 : 23)
            let clear = sprites.actors(homer, time: 2, reduced: false)[1]
            XCTAssertEqual(clear.motion.waitingOffset, CGPoint(x: 30, y: 0))
        }
        try play.validate()
    }

    func testGroundThrowKeepsOnlyTheBallCoreAcrossTheInfieldersFace() throws {
        let play = defensivePlay(power: 50, angle: 0.05, direction: 0.23)
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: "SS",
                                         throwingHand: "right", ownTeamFielding: true)
        for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
            for dt in [-0.046, -0.022, 0, 0.002, 0.026, 0.050] {
                let t = play.releaseAt + dt
                let point = FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)
                let actors = sprites.actors(play, time: t, reduced: false, finished: false)
                let marker = InplayBallLook.frame(.field(play), at: t, size: size, ball: point,
                    actors: actors, leftIndex: nil, swingLeft: nil, reduced: false)
                XCTAssertEqual(marker.ground, InplayFieldProjection.point(FieldNode.sample(play.ball, at: t), size: size))
                XCTAssertGreaterThan(marker.diameter, 1)
                XCTAssertLessThanOrEqual(marker.diameter, 2.0)
                XCTAssertGreaterThan(marker.ballOpacity, 0.9)
                XCTAssertEqual(marker.arc, 0)
                XCTAssertTrue(marker.strokes.isEmpty)
                let distant = InplayBallLook.frame(.field(play), at: t, size: size, ball: .zero,
                    actors: actors, leftIndex: nil, swingLeft: nil, reduced: false)
                XCTAssertGreaterThan(distant.diameter, 7)
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testRoundingFirstOpensTheIdleFieldersLaneWithoutChangingThePlay() throws {
        let play = try doubleForCorner()
        let original = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(play))
        let index = try XCTUnwrap(play.runners.firstIndex { $0.from == 0 })
        let first = try XCTUnwrap(play.runners[index].arrival(at: 1))
        for left in [false, true] {
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24, ownPosition: nil,
                throwingHand: "right", ownTeamFielding: false, cast: InplayCast(batterLeft: left, battingFinish: .basic))
            var previous = 0.0
            for tick in 0...240 {
                let time = first + Double(tick - 120) / 40
                let actors = sprites.actors(play, time: time, reduced: false, finished: false)
                let cover = actors[2], hitter = actors[play.fielders.count + index]
                XCTAssertEqual(cover.point, FieldNode.sample(play.fielders[2], at: time))
                let offset = cover.motion.waitingOffset
                XCTAssertEqual(offset.x, 0)
                XCTAssertLessThan(abs(offset.y - previous), 2)
                previous = offset.y
                if tick == 0 || tick == 240 { XCTAssertEqual(offset, .zero) }
                guard abs(time - first) <= 0.70 else { continue }
                XCTAssertEqual(hitter.motion.waitingOffset, .zero)
                let frame = try XCTUnwrap(hitter.motion.hitRun)
                for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                    let foot = frame.foot(at: hitter.point, size: size)
                    let defense = InplayFieldProjection.point(cover.point, size: size)
                    let unit = InplayFieldProjection.actorScale(cover.point, size: size)
                    let runnerScale = InplayFieldProjection.actorScale(hitter.point, size: size)
                    XCTAssertGreaterThan(foot.y - (defense.y + offset.y * unit), 36 * runnerScale)
                    if tick == 120 {
                        let bag = InplayFieldProjection.point(DetailedFieldRules.bases[1], size: size)
                        XCTAssertEqual(foot.x, bag.x, accuracy: 0.00001)
                        XCTAssertEqual(foot.y, bag.y, accuracy: 0.00001)
                    }
                }
            }
            let seek = sprites.actors(play, time: first, reduced: true, finished: false)
            XCTAssertLessThan(seek[2].motion.waitingOffset.y, 0)
        }
        XCTAssertEqual(play, original)
        try play.validate()
    }

    func testFirstBaseGloveKeepsItsRecordedLaneForThrowsAndTags() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 4, ownPosition: nil,
            throwingHand: "right", ownTeamFielding: true)
        let plays = try [FieldVerificationScenario.single.make(), FieldVerificationScenario.groundOut.make(),
                         FieldVerificationScenario.doublePlay.make(), runningPlay(.pickoff), runningPlay(.rundown), clubTag()]
        for play in plays {
            for t in [play.pickupAt, play.releaseAt, play.ballAt, play.controlAt] {
                let cover = sprites.actors(play, time: t, reduced: false, finished: false)[2]
                XCTAssertEqual(cover.motion.waitingOffset, .zero)
            }
        }
    }

    func testSideStrideRevealsTheRecoveringCleatPastThePlantedShin() throws {
        // Check the exposed toe outside the near leg in the 160 × 144 run tiles.
        for cut in [0, 4] {
            var look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
            look.hairStyle = cut
            for left in [false, true] {
                for index in [46, 62, 93] {
                    let pose = HitRunFrame(left: left, index: index)
                    let art = try XCTUnwrap(HitRunArt.resolve(pose, appearance: look, number: 24))
                    let image = try XCTUnwrap(art.image.cgImage)
                    let data = try XCTUnwrap(image.dataProvider?.data)
                    let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
                    let toe = index == 93 ? 62...70 : 91...99
                    var visible = 0
                    for y in 118...125 {
                        for x in toe where bytes[y * image.bytesPerRow + x * 4 + 3] > 127 {
                            visible += 1
                        }
                    }
                    XCTAssertGreaterThanOrEqual(visible, 24, "stride \(index)")
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testMiddleInfieldYieldsToTheCutoffWithoutMovingTheRelay() throws {
        let play = try doubleForCorner()
        let saved = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(play))
        let relay = try XCTUnwrap(play.relay)
        XCTAssertEqual(relay.fielder, 5)
        let hitter = try XCTUnwrap(play.runners.first { $0.from == 0 })
        let first = try XCTUnwrap(hitter.arrival(at: 1))
        let replay = InplayReplay.field(play)
        let routes = replay.backupRoutes
        XCTAssertNil(routes[3])
        for fielding in [true, false] {
            let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24,
                ownPosition: fielding ? "2B" : nil, throwingHand: "right", ownTeamFielding: fielding)
            var previous = CGPoint.zero
            for tick in 0...Int(play.duration * 40) {
                let time = Double(tick) / 40
                let actors = replay.actors(sprites, time: time, reduced: false, finished: false, backupRoutes: routes)
                let partner = actors[3], cutoff = actors[5]
                XCTAssertEqual(partner.point, FieldNode.sample(play.fielders[3], at: time))
                XCTAssertEqual(cutoff.point, FieldNode.sample(play.fielders[5], at: time))
                XCTAssertEqual(cutoff.motion.waitingOffset, .zero)
                let step = partner.motion.waitingOffset
                if time < 1 { XCTAssertEqual(step, .zero) }
                XCTAssertLessThan(hypot(step.x - previous.x, step.y - previous.y), 1.5)
                previous = step
                guard abs(time - first) < 0.49 else { continue }
                for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                    let scale = InplayFieldProjection.actorScale(partner.point, size: size)
                    let front = InplayFieldProjection.point(partner.point, size: size)
                    let back = InplayFieldProjection.point(cutoff.point, size: size)
                    XCTAssertGreaterThan(front.y + step.y * scale - back.y, 21 * scale)
                }
            }
            for time in [relay.readyAt, relay.receiveAt, relay.releaseAt, first, 0] {
                let seek = replay.actors(sprites, time: time, reduced: true, finished: false, backupRoutes: routes)
                let live = replay.actors(sprites, time: time, reduced: false, finished: false, backupRoutes: routes)
                XCTAssertEqual(seek[3].motion.waitingOffset, live[3].motion.waitingOffset)
                XCTAssertEqual(seek[5].motion.waitingOffset, .zero)
                if time >= relay.readyAt { XCTAssertEqual(seek[5].point, relay.point) }
            }
        }
        XCTAssertEqual(play, saved)
        try play.validate()
    }
}

extension ManagerBattingSidePresentationTests {
    func testBothStadiumTexturesKeepNativePixelsAndReuseTheAliasImage() async throws {
        let home = StadiumIdentity(homeTeamID: "kbo-3")
        let alias = StadiumIdentity(homeTeamID: "pro-stars")
        for layout in [InplayFieldLayout.portrait, .wide] {
            let image = try XCTUnwrap(InplayStadiumArt.backgroundImage(for: home, layout: layout))
            let texture = try XCTUnwrap(InplayStadiumArt.backgroundTexture(for: home, layout: layout))
            await withCheckedContinuation { done in SKTexture.preload([texture]) { done.resume() } }
            let expected = layout == .portrait ? CGSize(width: 1024, height: 1536) : CGSize(width: 1536, height: 1024)
            XCTAssertEqual(image.size, expected)
            XCTAssertEqual(texture.size(), expected)
            XCTAssertEqual(texture.filteringMode, .nearest)
            XCTAssertTrue(image === InplayStadiumArt.backgroundImage(for: alias, layout: layout))
            XCTAssertTrue(texture === InplayStadiumArt.backgroundTexture(for: alias, layout: layout))
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testInlineFoulReceiptRendersBothModeSizesInItsOwnEnvironment() throws {
        let identity = InplayIdentity(id: "foul-card", appearance: .creationDefault.wearing(teamID: "pro-stars"), number: 24)
        let hitter = PlateChange.Hitter(identity: identity, name: "", side: .right)
        // Exercise the inline card itself, not the next-batter overlay that wraps it.
        for size in [CGSize(width: 116, height: 40), CGSize(width: 138, height: 54)] {
            func render(_ age: Double) throws -> UIImage {
                let card = PlatePreview(hitter: hitter, kind: .reset, age: age).card
                return try replayBitmap(card.frame(width: size.width, height: size.height), scale: 2)
            }
            let visible = try render(InplayFoulTrace.hold / 2)
            let expired = try render(InplayFoulTrace.hold)
            let image = try XCTUnwrap(visible.cgImage)
            XCTAssertEqual(image.width, Int(size.width * 2))
            XCTAssertEqual(image.height, Int(size.height * 2))
            let pixels = try XCTUnwrap(image.dataProvider?.data)
            let cleared = try XCTUnwrap(expired.cgImage?.dataProvider?.data)
            // The CPU target is premultiplied BGRA. Check the interior and its removal.
            let center = image.bytesPerRow * (image.height / 2) + (image.width / 2) * 4 + 3
            XCTAssertEqual(CFDataGetBytePtr(pixels)[center], 255)
            XCTAssertEqual(CFDataGetBytePtr(cleared)[center], 0)
            let shot = XCTAttachment(image: visible)
            shot.name = "inline-foul-\(Int(size.width))"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testLoadedFlyHoldsThePlateBackupAndBothCornersThroughTheDirectThrow() async throws {
        let play = try trafficPlay()
        XCTAssertNil(play.relay)
        let replay = InplayReplay.field(play)
        let routes = replay.backupRoutes
        XCTAssertNotNil(routes[0])
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24,
                                         ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        for layout in [InplayFieldLayout.portrait, .wide] {
            let requests = await sprites.timelineRequests(for: replay, layout: layout, backupRoutes: routes)
            let art = await FieldRasterArt.prepare(try XCTUnwrap(requests))
            let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: try XCTUnwrap(art),
                scoreText: "0 : 0", stadium: .init(homeTeamID: "kbo-3"), backupRoutes: routes,
                layout: layout, hasInningBoard: true)
            await scene.preload()
            scene.setCamera(.live)
            let field = CGRect(origin: .zero, size: scene.size).insetBy(dx: -0.01, dy: -0.01)
            for t in stride(from: 0.0, through: play.controlAt, by: 1.0 / 30) {
                scene.display(time: t, finished: false)
                for foot in scene.actorPositions.prefix(2) {
                    let rect = CGRect(x: foot.x - 18, y: scene.size.height - foot.y - 43, width: 36, height: 54)
                    XCTAssertTrue(field.contains(rect.applying(scene.fieldTransform)), "time \(t)")
                }
            }
            let actors = sprites.actors(play, time: play.flight, reduced: false, finished: false)
            for corner in [2, 4] {
                XCTAssertEqual(actors[corner].point, FieldNode.sample(play.fielders[corner], at: play.flight))
                XCTAssertLessThan(actors[corner].motion.waitingOffset.y, 0)
            }
            XCTAssertEqual(actors[play.receiver].motion.waitingOffset, .zero)
            XCTAssertEqual(actors[play.fielder].motion.waitingOffset, .zero)
        }
    }

    func testTripleAndRecoveredGrounderKeepBothPlayersReadableOnTheSavedBag() throws {
        let triple = DetailedFieldRules.resolve(half: 0, order: 0, landing: .init(x: -63, y: 88), flight: 4,
            runners: [nil, nil, nil], batter: .init(speed: 100), outs: 0, stats: nil,
            defending: false, ownBatter: true, doublePlayEnabled: true, relayEnabled: true, continuationEnabled: true)
        try triple.validate()
        XCTAssertEqual(triple.hitBases, 3)
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24,
                                         ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        for play in [triple, try FieldVerificationScenario.fieldError.make()] {
            let runner = try XCTUnwrap(play.runners.first)
            for reduced in [false, true] {
                for time in [runner.arrival, play.controlAt, play.duration] {
                    let cast = sprites.actors(play, time: time, reduced: reduced, finished: time == play.duration)
                    let batter = try XCTUnwrap(cast.last)
                    XCTAssertEqual(cast[play.receiver].motion.waitingOffset, .zero)
                    XCTAssertEqual(cast[play.receiver].point, FieldNode.sample(play.fielders[play.receiver], at: time))
                    if time == runner.arrival { XCTAssertEqual(batter.point, DetailedFieldRules.bases[runner.destination]) }
                    for layout in [InplayFieldLayout.wide, .portrait] {
                        let size = layout.sceneSize
                        let offset = InplayFieldProjection.runnerOffset(batter, size: size)
                        XCTAssertGreaterThan(offset.x, 8 * InplayFieldProjection.actorScale(batter.point, size: size))
                        if runner.destination == 3 {
                            let badge = FieldReplayPresentation.hitSafeLayout(base: 3, size: size).badge
                            let foot = InplayFieldProjection.point(batter.point, size: size)
                            XCTAssertLessThan(badge.maxY, foot.y - 25 * InplayFieldProjection.actorScale(batter.point, size: size))
                            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(badge))
                            for defender in cast.prefix(9) {
                                let root = InplayFieldProjection.point(defender.point, size: size)
                                let scale = InplayFieldProjection.actorScale(defender.point, size: size)
                                let body = CGRect(x: root.x - 7 * scale, y: root.y - 24 * scale,
                                                  width: 14 * scale, height: 24 * scale)
                                XCTAssertFalse(badge.intersects(body))
                            }
                        }
                    }
                }
            }
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testRelayLeadKeepsTheNextGloveAndBallInBothLayouts() throws {
        for scenario in [FieldVerificationScenario.deepGap, .relay, .tagUp, .doublePlay] {
            let play = try scenario.make()
            let original = play
            for layout in [InplayFieldLayout.portrait, .wide] {
                let size = layout.sceneSize
                let view = CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01)
                for pass in FieldSpriteAnimation.throwsIn(play) {
                    let target = InplayFieldProjection.point(FieldNode.sample(play.ball, at: pass.receivedAt), size: size)
                    var last: CGPoint?
                    for i in 0...60 {
                        let t = pass.releaseAt + (pass.receivedAt - pass.releaseAt) * Double(i) / 60
                        let ground = InplayFieldProjection.point(FieldNode.sample(play.ball, at: t), size: size)
                        let ball = FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)
                        let transform = InplayFairCamera.live.field(play, time: t, end: play.duration,
                                                                    size: size, ball: ball, ground: ground)
                        if play.secondThrow != nil { XCTAssertTrue(transform.isIdentity) }
                        let glove = CGPoint(x: target.x, y: target.y - 16).applying(transform)
                        XCTAssertTrue(view.contains(glove))
                        XCTAssertTrue(view.contains(ball.applying(transform)))
                        if let last {
                            XCTAssertLessThan(hypot(glove.x - last.x, glove.y - last.y), size.height * 0.05)
                        }
                        last = glove
                    }
                }
            }
            XCTAssertEqual(play, original)
        }
    }

    func testTagUpReadsCatchBeforeTheBreakAndHeldRunnersStayOnBase() throws {
        for play in [try trafficPlay(), try FieldVerificationScenario.relay.make()] {
            let lead = try XCTUnwrap(play.runners.first { $0.from == 3 })
            let t = play.flight - 0.25
            let read = FieldSpriteAnimation.runner(lead, play: play, time: t)
            XCTAssertGreaterThan(read.motion.runnerCompression, 0.15)
            XCTAssertEqual(read.point, DetailedFieldRules.bases[3])
            XCTAssertNil(read.motion.runnerStride)
            let still = FieldSpriteAnimation.runner(lead, play: play, time: t, reduced: true)
            XCTAssertEqual(still.motion.runnerCompression, 0.10, accuracy: 0.0001)
            let start = try XCTUnwrap(lead.nodes.dropLast().last?.at)
            XCTAssertGreaterThanOrEqual(start, play.flight)
            XCTAssertEqual(FieldSpriteAnimation.runner(lead, play: play, time: start).motion.runnerPose, .accelerate)
            for held in play.runners where held.from > 0 && held.from == held.destination {
                let frame = FieldSpriteAnimation.runner(held, play: play, time: t)
                XCTAssertLessThan(frame.motion.runnerCompression, read.motion.runnerCompression)
                XCTAssertEqual(frame.point, DetailedFieldRules.bases[held.from])
                XCTAssertNil(frame.motion.breakFrame)
            }
        }
    }

    func testOffBallFieldersTrackBothThrowsWithoutTakingPossession() throws {
        let play = try FieldVerificationScenario.relay.make()
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24,
                                         ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        let passes = FieldSpriteAnimation.throwsIn(play)
        XCTAssertEqual(passes.count, 2)
        let replay = InplayReplay.field(play)
        let actors = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
        for pass in passes {
            let t = pass.releaseAt + 0.21
            let cast = actors(t, false, false)
            let watch = cast[2]
            XCTAssertNotNil(watch.motion.supportLift)
            XCTAssertNil(actors(t, true, false)[2].motion.supportLift)
            XCTAssertNil(actors(t, false, true)[2].motion.supportLift)
            XCTAssertFalse(watch.motion.willThrow)
            XCTAssertFalse(watch.motion.ballInThrowingHand)
            XCTAssertEqual(watch.motion.baseReceive, .none)
            XCTAssertEqual(watch.point, FieldNode.sample(play.fielders[2], at: t))
            let end = actors(pass.receivedAt, false, false)
            let target = FieldNode.sample(play.ball, at: pass.receivedAt)
            XCTAssertEqual(end[2].motion.facing, FieldFacing.direction(dx: target.x - watch.point.x,
                                                                       dy: target.y - watch.point.y))
            XCTAssertEqual(FieldSpriteAnimation.ballContact(play, time: pass.receivedAt, leftIndex: nil)?.index,
                           pass.receiver)
            XCTAssertEqual(actors(t, false, false)[2].motion.facing, watch.motion.facing)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testStraightThrowPastSecondBasemanProtectsHisFaceAfterCleanAndMissedGrounders() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: "SS",
                                         throwingHand: "right", ownTeamFielding: true)
        for scenario in [FieldVerificationScenario.groundOut, .fieldError] {
            let play = try scenario.make()
            let original = play
            XCTAssertEqual(play.receiver, 2)
            let replay = InplayReplay.field(play)
            let sample = replay.actorSampler(sprites, backupRoutes: replay.backupRoutes)
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                for reduced in [false, true] {
                    var crossings = 0
                    for i in 0...150 {
                        let t = play.releaseAt + (play.ballAt - play.releaseAt) * Double(i) / 150
                        let cast = sample(t, reduced, false)
                        let ball = replay.ballPoint(time: t, size: size, leftIndex: nil, swingLeft: nil)
                        let second = cast[3]
                        let foot = InplayFieldProjection.point(second.point, size: size)
                        let unit = InplayFieldProjection.actorScale(second.point, size: size)
                        let x = (foot.x - ball.x) / unit + second.motion.waitingOffset.x
                        let y = (foot.y - ball.y) / unit + second.motion.waitingOffset.y
                        if i == 75 {
                            let face = CGPoint(x: foot.x + second.motion.waitingOffset.x * unit,
                                               y: foot.y + (second.motion.waitingOffset.y - 16) * unit)
                            let look = InplayBallLook.frame(replay, at: t, size: size, ball: face,
                                actors: cast, leftIndex: nil, swingLeft: nil, reduced: reduced)
                            XCTAssertEqual(look.arc, 0)
                            XCTAssertLessThan(look.diameter, 2 * max(0.8, min(size.width, size.height) / 400))
                        }
                        guard abs(x) < 5, (8...21).contains(y) else { continue }
                        crossings += 1
                        let look = InplayBallLook.frame(replay, at: t, size: size, ball: ball,
                            actors: cast, leftIndex: nil, swingLeft: nil, reduced: reduced)
                        XCTAssertEqual(look.ground, InplayFieldProjection.point(FieldNode.sample(play.ball, at: t), size: size))
                        XCTAssertEqual(look.arc, 0)
                        XCTAssertTrue(look.strokes.isEmpty)
                        let scale = max(0.8, min(size.width, size.height) / 400)
                        XCTAssertEqual(look.diameter, 1.95 * scale, accuracy: 0.001)
                        let away = InplayBallLook.frame(replay, at: t, size: size, ball: .zero,
                            actors: cast, leftIndex: nil, swingLeft: nil, reduced: reduced)
                        XCTAssertGreaterThan(away.diameter, 7 * scale)
                    }
                    if size.height > size.width { XCTAssertGreaterThan(crossings, 0) }
                }
            }
            XCTAssertEqual(play, original)
        }
    }
}

extension ManagerBattingSidePresentationTests {
    func testTransitionExchangeOnlyThePitcherHandsOverTheBall() throws {
        func mound(_ t: Double) -> ExchangeMotion { .init(progress: t, role: .relief, catcher: false) }
        let hand = try XCTUnwrap(mound(0.41).ball)
        let high = try XCTUnwrap(mound(0.51).ball)
        let mitt = try XCTUnwrap(mound(0.61).ball)
        XCTAssertTrue(hand.x < high.x && high.x < mitt.x)
        XCTAssertLessThan(high.y, min(hand.y, mitt.y))
        XCTAssertNil(mound(0.40).ball)
        XCTAssertNil(mound(0.62).ball)
        XCTAssertLessThan(mound(1).oldX, 0)
        XCTAssertEqual(mound(1).newX, 0.5, accuracy: 0.001)
        for role in [MatchBenchRole.pinchHit, .pinchRun, .defense] {
            let change = ExchangeMotion(progress: 0.5, role: role, catcher: role == .defense)
            XCTAssertNil(change.ball)
            XCTAssertEqual(change.walk, role == .defense ? .catcherJog : .runnerJog)
            XCTAssertEqual(change.signal, role == .defense ? .catcherTap : .fist)
        }
    }

    func testTransitionReplayUsesTheDefenseFromEachThirdOutAndTheFinalScoreOnlyAtTheEnd() throws {
        var game = try game(recorded: true)
        for _ in 0..<240 where !game.complete {
            try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true)
        }
        let frozen = game
        var halves = Set<Int>()
        for event in game.events.dropLast() where event.outsBefore + event.outsAdded == 3 {
            let turn = try XCTUnwrap(InningTurn.spectator(game, event: event))
            XCTAssertEqual(Set(turn.defense.keys), Set(DetailedFieldRules.names))
            XCTAssertEqual(turn.defense["P"]?.id, event.pitcherID.uuidString)
            XCTAssertEqual(turn.homeID, game.home.teamID)
            let next = event.half + 1
            XCTAssertEqual(turn.nextCaption, "\(next / 2 + 1)회 \(next.isMultiple(of: 2) ? "초" : "말") · \(turn.nextTeam) 공격")
            halves.insert(event.half)
        }
        XCTAssertTrue(halves.isSuperset(of: [0, 1]))
        let last = try XCTUnwrap(game.events.last)
        XCTAssertNil(InningTurn.spectator(game, event: last))
        let finish = try XCTUnwrap(InplayReaction.ending(game, event: last))
        XCTAssertEqual(finish.closingScore, FinalBoard(awayID: game.away.teamID, homeID: game.home.teamID,
                                                       away: game.awayScore, home: game.homeScore))
        XCTAssertEqual(finish.closingDefense["P"]?.id, finish.player.id)
        XCTAssertEqual(finish.closingDefense["C"]?.id, finish.partner?.id)
        XCTAssertEqual(game, frozen)
    }

    func testTransitionCareerScoreAndBatteryRemainBoundToTheCompletedPlay() throws {
        let fixture = InplayIntegrationTests()
        var match = fixture.makeMatch()
        fixture.plate("홈런", in: &match)
        for _ in 0..<2 { fixture.plate("삼진", in: &match) }
        let prior = match
        fixture.plate("삼진", in: &match)
        let turn = try XCTUnwrap(InningTurn.career(before: prior, after: match, play: nil, own: .creationDefault, number: 24))
        XCTAssertEqual(turn.defense["P"]?.id, turn.defender?.id)
        XCTAssertEqual(turn.defense["C"]?.id, turn.partner?.id)
        XCTAssertTrue(turn.nextCaption.hasPrefix("1회 말"))
        for _ in 0..<54 where !match.completed { fixture.plate("삼진", in: &match) }
        let saved = match
        let finish = try XCTUnwrap(InplayReaction.ending(match, own: .creationDefault, number: 24))
        let board = try XCTUnwrap(finish.closingScore)
        XCTAssertEqual(board.away, match.awayScore)
        XCTAssertEqual(board.home, match.homeScore)
        XCTAssertEqual(board.winnerID, match.playerRecords?.away.teamID)
        XCTAssertEqual(finish.closingDefense["P"]?.id, finish.player.id)
        XCTAssertEqual(finish.closingDefense["C"]?.id, finish.partner?.id)
        XCTAssertNil(FinalBoard(awayID: board.awayID, homeID: board.homeID, away: 1, home: 1).winnerID)
        XCTAssertEqual(match, saved)
    }

    func testTransitionClosingFormationKeepsCapsClearOfTheBackRowAndLastOut() {
        for width in [CGFloat(320), 375, 390, 430] {
            let field = CGSize(width: width, height: width * 1.5)
            let stadium = StadiumIdentity(homeTeamID: "pro-stars")
            if let slot = InplayStadiumArt.scoreboard(stadium, in: field)?.frame {
                for row in [CGFloat(22), 36] {
                    let top = InningTurnFrame.panelTop(in: field, homeID: "pro-stars", row: row)
                    let expanded = InplayScoreboardLayout(size: field, slot: slot, row: row, largeText: row == 36)
                    XCTAssertGreaterThan(top, max(slot.maxY, expanded.table.maxY))
                    XCTAssertLessThan(top + 109, field.height * 0.68)
                }
            } else {
                XCTFail("서울 구장 전광판을 찾을 수 없습니다")
            }
            let panel = ClosingFormation.panel(in: field)
            let badgeTop = field.height * 0.78 - min(65, width * 0.16) / 2
            XCTAssertLessThan(panel.maxY, badgeTop)
            for height in [panel.height, min(185, width * 0.47)] {
                let stage = CGSize(width: width, height: height - 53)
                for sample in 0...60 {
                    let cast = ClosingFormation(size: stage, progress: Double(sample) / 60)
                    guard cast.zoom > 0.52 else { continue }
                    for lane in -3...3 {
                        let mate = cast.teammate(lane)
                        XCTAssertGreaterThan(Double(mate.foot.y) - mate.height, 0)
                        if abs(lane) <= 1 {
                            XCTAssertLessThan(Double(mate.foot.y) + mate.height * 0.06, cast.baseline - cast.batteryHeight)
                        } else {
                            let edge = abs(Double(mate.foot.x - width / 2)) - mate.height * 0.5
                            XCTAssertGreaterThan(edge, cast.batteryHeight * (0.86 + cast.zoom * 0.20))
                        }
                    }
                }
            }
        }
    }
}
