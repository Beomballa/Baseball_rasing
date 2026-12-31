import XCTest
import SwiftData
import SwiftUI
import Darwin
import SpriteKit
import CryptoKit
@testable import BM

@MainActor final class FieldTrainingTests: XCTestCase {
    func testMissReactsOnlyAtContactAndStaysLooseThroughTheRecoverySteps() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for play in [try FieldVerificationScenario.fieldError.make(ownBatter: false),
                     try FieldVerificationScenario.throwError.make(ownBatter: false),
                     misplay(relayFly(), stage: 0, position: "CF")] {
            let error = try XCTUnwrap(play.misplay)
            let start = try XCTUnwrap(FieldMisplayAnimation.recoveryStart(play))
            let bytes = try encoder.encode(play)
            let before = FieldSpriteAnimation.motion(play, index: error.fielder, time: error.at - 0.04)
            XCTAssertEqual(before.errorPose, .none)
            if error.kind == .fielding {
                let contact = FieldSpriteAnimation.motion(play, index: error.fielder, time: error.at)
                XCTAssertTrue([FieldErrorPose.spill, .reach].contains(contact.errorPose))
                XCTAssertEqual(before.stage, .catchBall)
            } else {
                XCTAssertEqual(before.stage, .windup)
                if let miss = FieldMisplayAnimation.missedReception(play), miss.at < start {
                    let reach = FieldSpriteAnimation.motion(play, index: miss.fielder, time: miss.at)
                    XCTAssertEqual(reach.errorPose, .reach)
                    XCTAssertFalse(reach.willThrow)
                }
            }
            for time in stride(from: error.at + 0.001, to: error.recoveredAt, by: 1.0 / 60) {
                let motion = FieldSpriteAnimation.motion(play, index: error.recoverer, time: time)
                XCTAssertNotEqual(motion.errorPose, .secured)
                if time < start { XCTAssertNotEqual(motion.errorPose, .scoop) }
                XCTAssertNil(FieldSpriteAnimation.ballContact(play, time: time, leftIndex: nil))
            }
            XCTAssertEqual(try encoder.encode(play), bytes)
        }
    }

    func testCoverReadsBallBrakesAndSetsWithoutClaimingTheCatch() throws {
        let play = try FieldVerificationScenario.thirdBasePopup.make(ownBatter: false)
        let routes = FieldBackupRoutes.make(play)
        XCTAssertNil(routes[play.fielder])
        XCTAssertNotNil(routes[6])
        XCTAssertNotNil(routes[7])
        for route in routes.values {
            let breakAt = route.nodes[1].at, end = try XCTUnwrap(route.nodes.last)
            let ready = route.motion(at: breakAt - 0.05)
            XCTAssertTrue(ready.bracing)
            XCTAssertFalse(route.motion(at: breakAt - 0.05, reduced: true).bracing)
            let run = route.motion(at: (breakAt + end.at) / 2)
            XCTAssertEqual(run.stage, .run)
            XCTAssertFalse(run.bracing)
            let stop = route.motion(at: end.at)
            XCTAssertTrue(stop.bracing)
            XCTAssertEqual(stop.stage, .ready)
            XCTAssertEqual(stop.facing, route.motion(at: end.at - 0.001).facing)
            XCTAssertEqual(FieldRasterArt.samples(stop, kind: "fielder", left: false).first?.frame.action, "catch")
            XCTAssertFalse(route.motion(at: end.at + 0.25).bracing)
            XCTAssertFalse(stop.willThrow)
            XCTAssertEqual(stop.baseReceive, .none)
        }
    }

    func testRunnerReadsPitcherAndAfterCatchTurnsOnlyOnTheSavedBreak() throws {
        XCTAssertEqual((1...3).map { FieldSpriteAnimation.lead(at: $0).facing }, [.west, .south, .east])
        let play = fly(speed: 100), hold = fly(speed: 0)
        let runner = try XCTUnwrap(play.runners.first { $0.from == 3 })
        let waiting = try XCTUnwrap(hold.runners.first { $0.from == 3 })
        let departure = try XCTUnwrap(zip(runner.nodes, runner.nodes.dropFirst()).first { $0.0.point != $0.1.point }).0.at
        func sample(_ t: Double) -> FieldSpriteMotion {
            let frame = FieldSpriteAnimation.runner(runner, play: play, time: t)
            XCTAssertEqual(frame.point, DetailedFieldRules.bases[3])
            return frame.motion
        }
        XCTAssertNotEqual(sample(0).facing, sample(play.flight).facing)
        XCTAssertGreaterThan(sample(departure - 0.01).runnerCompression, sample(play.flight).runnerCompression)
        XCTAssertEqual(sample(departure - 0.01).facing, sample(departure).facing)
        XCTAssertEqual(sample(departure).runnerPose, .accelerate)
        XCTAssertEqual(FieldSpriteAnimation.runner(waiting, play: hold, time: departure).motion.runnerPose, .settled)
        XCTAssertEqual(play.runs, 1)
        XCTAssertEqual(hold.runs, 0)
    }

    func testRunnerReturnWaitsForThrowAndRundownPlantsWithoutInventingABagTouch() throws {
        var match = InplayIntegrationTests().makeMatch(role: .batter)
        match.runnerProfiles = [FieldRunnerProfile(speed: 80, own: true, id: "lead-1"), nil, nil]
        let pick = try XCTUnwrap(MatchRunningRules.play(match: match, kind: .pickoff, id: "running:1"))
        let returning = try XCTUnwrap(pick.runners.first)
        let start = try XCTUnwrap(returning.nodes.dropLast().last).at
        let ready = FieldSpriteAnimation.runner(returning, play: pick, time: pick.releaseAt)
        XCTAssertEqual(ready.motion.facing, FieldSpriteAnimation.lead(at: 1).facing)
        XCTAssertNotEqual(ready.point, DetailedFieldRules.bases[1])
        let deep = FieldSpriteAnimation.runner(returning, play: pick, time: start - 0.001)
        XCTAssertEqual(deep.point, ready.point)
        XCTAssertNotEqual(deep.motion.facing, ready.motion.facing)
        XCTAssertNotEqual(deep.motion.runnerPose, .slide)
        let back = FieldSpriteAnimation.runner(returning, play: pick, time: returning.arrival)
        XCTAssertEqual(back.point, DetailedFieldRules.bases[1])
        XCTAssertEqual(back.motion.runnerPose, .slide)
        XCTAssertNil(back.motion.runnerStride)
        match.runnerProfiles = [FieldRunnerProfile(speed: 0, own: true, id: "lead-2"), nil, nil]
        let chase = try XCTUnwrap(MatchRunningRules.play(match: match, kind: .steal, id: "running:2", aggressive: true))
        let turn = try XCTUnwrap(chase.runningEvent?.turnAt), runner = try XCTUnwrap(chase.runners.first)
        let plant = FieldSpriteAnimation.runner(runner, play: chase, time: turn)
        XCTAssertEqual(plant.motion.runnerPose, .turn)
        XCTAssertLessThan(try XCTUnwrap(plant.motion.runnerStride).weight, 0.2)
        XCTAssertEqual(plant.point, FieldNode.sample(runner.nodes, at: turn))
        let last = FieldSpriteAnimation.runner(runner, play: chase, time: chase.duration)
        XCTAssertEqual(last.point, runner.nodes.last?.point)
        XCTAssertNotEqual(last.point, DetailedFieldRules.bases[1])
        try chase.validate()
        try pick.validate()
    }

    func testRunnerHomeRunRelaxesAfterLaunchWhileKeepingBasesAndMirroredFootfalls() throws {
        let event = homeRunSample()
        let runner = try XCTUnwrap(event.runners.first { $0.from == 0 })
        let touch = try XCTUnwrap(runner.arrival(at: 1))
        let lap = FieldSpriteAnimation.homeRunRunner(runner, time: touch - 0.55, reduced: false)
        XCTAssertEqual(try XCTUnwrap(lap.motion.runnerStride).weight, 0.70, accuracy: 0.001)
        for left in [false, true] {
            for (time, frames) in [(1.46, 43...58), (touch - 0.55, 59...74), (touch, 75...90), (touch + 0.30, 91...106)] {
                let sample = FieldSpriteAnimation.homeRunRunner(runner, time: time, reduced: false)
                let hit = try XCTUnwrap(HitRunFrame.field(runner, left: left, homeRun: true,
                                                        time: time, motion: sample.motion, reduced: false))
                XCTAssertTrue(frames.contains(hit.index))
                XCTAssertEqual(hit.left, left)
                XCTAssertEqual(sample.point, FieldNode.sample(runner.nodes, at: time))
            }
        }
    }


    func testRunnerOpensTowardSecondBeforeTouchButOnlyForAThroughRoute() throws {
        for scenario in [FieldVerificationScenario.single, .doubleHit] {
            let play = try scenario.make(ownBatter: true)
            let runner = try XCTUnwrap(play.runners.first { $0.from == 0 })
            let first = try XCTUnwrap(runner.arrival(at: 1))
            let t = first - 0.32
            let sample = FieldSpriteAnimation.runner(runner, play: play, time: t)
            XCTAssertEqual(sample.point, FieldNode.sample(runner.nodes, at: t))
            for left in [false, true] {
                let pose = try XCTUnwrap(HitRunFrame.field(runner, left: left, homeRun: false,
                                                         time: t, motion: sample.motion, reduced: false))
                XCTAssertTrue((runner.destination == 1 ? 43...58 : 75...90).contains(pose.index))
                XCTAssertNil(HitRunFrame.field(runner, left: left, homeRun: false,
                                                time: t, motion: sample.motion, reduced: true))
            }
        }
    }

    func testBallContrastTracksAltitudeCrowdAndUniformWithoutASecondBall() {
        let size = CGSize(width: 400, height: 600)
        func look(_ y: Double, height: Double = 0, overlap: Double = 0, left: Double = 1,
                  reduced: Bool = false) -> InplayBallLook {
            let p = CGPoint(x: 200, y: y)
            return InplayBallLook(size: size, ball: p, ground: CGPoint(x: p.x, y: p.y + height),
                                  path: [CGPoint(x: 180, y: y), p], overlap: overlap, remaining: left, reduced: reduced)
        }
        let low = look(310), high = look(310, height: 110)
        XCTAssertEqual(low.arc, 0)
        XCTAssertGreaterThan(high.arc, low.arc)
        XCTAssertLessThan(high.shadow, low.shadow)
        XCTAssertGreaterThan(look(160).arc, 0)
        XCTAssertGreaterThan(look(310, overlap: 0.8).arc, 0)
        let approach = look(160, left: 0.08)
        XCTAssertEqual(approach.arc, 0.5, accuracy: 0.001)
        XCTAssertLessThan(approach.strokes.first?.opacity ?? 1, low.strokes.first?.opacity ?? 0)
        for still in [look(160, left: 0), look(160, reduced: true)] {
            XCTAssertEqual(still.arc, 0)
            XCTAssertTrue(still.strokes.isEmpty)
            XCTAssertGreaterThanOrEqual(still.diameter, low.diameter)
        }
    }

    func testBallTrailFollowsOnlyRecentFastPositionsThroughBattedSamples() throws {
        let size = InplayFieldLayout.portrait.sceneSize
        let replay = try sixPlays()[1]
        guard case .field(let play) = replay else { return XCTFail("땅볼 없음") }
        let node = try XCTUnwrap(play.ball.first { $0.at >= 0.16 && $0.at < play.pickupAt })
        let time = node.at + 0.001
        let path = InplayBallTrail.points(replay: replay, time: time, size: size, leftIndex: nil)
        XCTAssertEqual(path.last, replay.ballPoint(time: time, size: size, leftIndex: nil))
        XCTAssertGreaterThan(path.count, 2)
        XCTAssertLessThanOrEqual(path.count, 5)
        XCTAssertEqual(try XCTUnwrap(path.dropLast().last), replay.ballPoint(time: time - 1.0 / 30, size: size, leftIndex: nil))
        let ball = CGPoint(x: 200, y: 350)
        let fast = InplayBallLook(size: size, ball: ball, ground: ball,
            path: [180, 185, 190, 195, 200].map { CGPoint(x: $0, y: 350) }, remaining: 1, reduced: false)
        XCTAssertEqual(fast.strokes.count, 4)
        XCTAssertEqual(fast.strokes.first?.from, ball)
        XCTAssertLessThan(try XCTUnwrap(fast.strokes.last?.width), try XCTUnwrap(fast.strokes.first?.width))
        XCTAssertLessThan(try XCTUnwrap(fast.strokes.last?.opacity), try XCTUnwrap(fast.strokes.first?.opacity))
        let slow = InplayBallLook(size: size, ball: ball, ground: ball,
                                  path: [CGPoint(x: 197, y: 350), ball], remaining: 1, reduced: false)
        XCTAssertTrue(slow.strokes.isEmpty)
    }

    func testBallTrailRestartsAtReleaseAndDoesNotBridgePossessionOrSeek() throws {
        var passes = 0
        for replay in try sixPlays() {
            guard case .field(let play) = replay else { continue }
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                func path(_ time: Double) -> [CGPoint] {
                    InplayBallTrail.points(replay: replay, time: time, size: size, leftIndex: nil)
                }
                for pass in FieldSpriteAnimation.throwsIn(play) where pass.receivedAt > pass.releaseAt + 0.02 {
                    passes += 1
                    let t = pass.releaseAt + 0.02
                    let after = path(t)
                    XCTAssertEqual(after.first, replay.ballPoint(time: pass.releaseAt, size: size, leftIndex: nil))
                    XCTAssertEqual(after.last, replay.ballPoint(time: t, size: size, leftIndex: nil))
                    XCTAssertTrue(path(pass.receivedAt).isEmpty)
                    XCTAssertTrue(path(pass.releaseAt).isEmpty)
                    XCTAssertEqual(path(t), after)
                }
            }
        }
        XCTAssertGreaterThanOrEqual(passes, 4)
    }

    func testBallEmphasisLeavesFenceShadowBehindAndClearsAtFoulLanding() throws {
        let size = InplayFieldLayout.portrait.sceneSize
        let hr = try XCTUnwrap(MatchReplayFixture.make(pitcher: false).compactMap(\.homeRun).first)
        let replay = InplayReplay.homeRun(hr)
        func look(_ t: Double) -> InplayBallLook {
            let p = replay.ballPoint(time: t, size: size, leftIndex: nil)
            return .frame(replay, at: t, size: size, ball: p, actors: [], leftIndex: nil, swingLeft: nil, reduced: false)
        }
        XCTAssertGreaterThan(look(hr.flight * 0.55).arc, 0)
        XCTAssertEqual(look(hr.fenceCrossedAt).shadow, 0)
        XCTAssertEqual(look(hr.flight).arc, 0)
        XCTAssertTrue(look(hr.flight).strokes.isEmpty)
        for right in [true, false] {
            let end = try XCTUnwrap(InplayFoulTrace.sample(at: InplayFoulTrace.duration,
                from: CGPoint(x: 0.5, y: 0.78), towardRight: right))
            XCTAssertEqual(end.ball, end.ground)
            XCTAssertTrue(end.trail.isEmpty)
        }
    }

    func testRunnerKitsRemainAttachedAfterScoringAndSeekingAcrossDifferentCasts() throws {
        let profiles = (0...3).map { FieldRunnerProfile(speed: 65, id: "runner-\($0)") }
        let event = MatchHomeRun(half: 0, order: 2, seed: 17, power: 78, quality: 0.9, directionOffset: 0,
                                 before: [profiles[1], profiles[2], profiles[3]], batter: profiles[0],
                                 defenderSpeeds: Array(repeating: 60, count: 9))
        var sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 7, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: false)
        for index in profiles.indices {
            let id = try XCTUnwrap(profiles[index].id)
            sprites.cast.runners[id] = InplayIdentity(id: id, appearance: .creationDefault, number: 20 + index)
        }
        let replay = InplayReplay.homeRun(event)
        let first = replay.actorSampler(sprites, backupRoutes: [:])
        sprites.cast.runners["runner-0"] = InplayIdentity(id: "pinch", appearance: PlayerAppearance(kit: 2), number: 91)
        let second = replay.actorSampler(sprites, backupRoutes: [:])
        for time in [0, event.duration, event.runners[3].arrival + 0.7, 0.1] {
            let remaining = event.runners.filter { $0.from == 0 || time <= $0.arrival + 0.6 }
            let original = first(time, false, false).filter { $0.kind == "runner" }
            let replaced = second(time, true, false).filter { $0.kind == "runner" }
            XCTAssertEqual(original.map { $0.number }, remaining.map { 20 + $0.from })
            XCTAssertEqual(replaced.map { $0.number }, remaining.map { $0.from == 0 ? 91 : 20 + $0.from })
            XCTAssertEqual(replaced.first?.colors, InplayColors(PlayerAppearance(kit: 2)))
        }
    }

    func testOpaqueFieldPoseTiesSelectTheLaterFrameForBothHands() throws {
        let cases: [(FieldSpriteStage, String, Bool, [String])] = [
            (.catchBall, "fielder", false, ["ready", "ready", "ready", "catch", "catch", "catch", "catch"]),
            (.gather, "fielder", true, ["catch", "catch", "catch", "gather", "gather", "gather", "gather"]),
            (.gather, "fielder", false, ["catch", "gather", "gather", "gather", "gather", "ready", "ready"]),
            (.windup, "fielder", false, ["gather", "windup", "windup", "windup", "windup", "release", "release"]),
            (.followThrough, "fielder", false, ["release", "followThrough", "followThrough", "followThrough", "followThrough", "ready", "ready"]),
            (.followThrough, "catcher", false, ["release", "release", "release", "ready", "ready", "ready", "ready"])
        ]
        for (stage, kind, throwing, expected) in cases {
            for left in [true, false] {
                for (p, action) in zip([0.249, 0.25, 0.499, 0.5, 0.749, 0.75, 1.0], expected) {
                    let motion = FieldSpriteMotion(facing: .south, stage: stage, progress: p, willThrow: throwing)
                    let samples = FieldRasterArt.samples(motion, kind: kind, left: left)
                    XCTAssertEqual(samples.map { $0.frame.action }, [action])
                    XCTAssertEqual(samples.map { $0.weight }, [1])
                }
            }
        }
    }

    func testReplayActorSamplingPreservesSeekingMotionPolicyAndCompleteArtKeys() async throws {
        var sprites = FieldReplaySprites(appearance: PlayerAppearance.creationDefault.wearing(teamID: "pro-stars"),
                                         jerseyNumber: 27, ownPosition: "SS", throwingHand: "left", ownTeamFielding: true)
        sprites.cast.batterLeft = true
        let plays = try sixPlays() + [.field(FieldVerificationScenario.throwError.make(ownBatter: false)),
                                     .field(FieldVerificationScenario.tagUp.make(ownBatter: true))]
        for replay in plays {
            let routes = replay.backupRoutes
            let sample = replay.actorSampler(sprites, backupRoutes: routes)
            let duration = replay.duration
            let times = [0, duration, duration / 3, 0.01, duration / 2, duration]
            for reduced in [false, true] {
                for time in times {
                    let actual = sample(time, reduced, time == duration)
                    let expected = replay.actors(sprites, time: time, reduced: reduced, finished: time == duration,
                                                 backupRoutes: routes)
                    XCTAssertEqual(actual.count, expected.count)
                    for (a, b) in zip(actual, expected) {
                        XCTAssertEqual(a.point, b.point)
                        XCTAssertEqual(a.motion.stage, b.motion.stage)
                        XCTAssertEqual(a.motion.facing, b.motion.facing)
                        XCTAssertEqual(a.motion.progress, b.motion.progress)
                        XCTAssertEqual(a.motion.gait, b.motion.gait)
                        XCTAssertEqual(a.number, b.number)
                        XCTAssertEqual(a.colors, b.colors)
                        XCTAssertEqual(a.out, b.out)
                    }
                }
            }
            // The union of isolated poses must equal the timeline even as runners leave the frame.
            var union = Set<String>()
            for time in times {
                let one = await sprites.requests(duration: 0, reduced: false) { _ in sample(time, false, false) }
                union.formUnion(try XCTUnwrap(one).keys)
            }
            let all = await sprites.requests(duration: Double(times.count - 1) / 120, reduced: false) { t in
                sample(times[Int((t * 120).rounded())], false, false)
            }
            XCTAssertFalse(union.isEmpty)
            XCTAssertEqual(Set(try XCTUnwrap(all).keys), union)
        }
    }

    func testInfieldProjectionKeepsEveryCalibrationSegmentAndHomeRunWatchEndsInPlace() throws {
        let d = DetailedFieldRules.diagonal
        let depths = [-6, 0, 18, d, 2*d]
        for layout in [InplayFieldLayout.portrait, .wide] {
            let size = layout.sceneSize
            let rows = layout == .portrait ? [0.86, 1209.0/1536, 956.0/1536, 928.0/1536, 828.0/1536]
                                           : [0.89, 0.792, 0.5535, 0.541, 0.441]
            for i in 1..<depths.count {
                for t in [0.0, 0.5, 1.0] {
                    let y = depths[i-1] + t * (depths[i] - depths[i-1])
                    let expected = rows[i-1] + t * (rows[i] - rows[i-1])
                    let point = InplayFieldProjection.point(FieldPoint(x: 0, y: y), size: size)
                    XCTAssertEqual(point.y / size.height, expected, accuracy: 0.0000001)
                }
            }
        }
        let hr = try XCTUnwrap(MatchReplayFixture.make(pitcher: false).compactMap(\.homeRun).first)
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 27, ownPosition: "SS",
                                         throwingHand: "left", ownTeamFielding: true)
        for time in [0, hr.flight * 0.5, hr.flight + 1.22, hr.duration] {
            let actors = sprites.actors(hr, time: time, reduced: false)
            for i in 0..<9 {
                XCTAssertEqual(actors[i].point, hr.defender(i, at: time))
                if i < 6 || time >= hr.flight + 1.22 {
                    XCTAssertEqual(actors[i].motion.stage, .ready)
                    XCTAssertEqual(actors[i].motion.facing, .south)
                }
            }
        }
    }

    private func sixPlays() throws -> [InplayReplay] {
        let fast = FieldRunnerProfile(speed: 100)
        let basesFull = DetailedFieldRules.resolve(half: 0, order: 0, landing: .init(x: 0, y: 27), flight: 1.2,
            runners: [fast, fast, FieldRunnerProfile(speed: 83)], batter: fast, outs: 1, stats: nil,
            defending: true, ownBatter: false, doublePlayEnabled: true, relayEnabled: true)
        let relay = DetailedFieldRules.resolveFly(half: 0, order: 0, landing: .init(x: 0, y: 100), flight: 7,
            runners: [nil, nil, FieldRunnerProfile(speed: 50)], batter: FieldRunnerProfile(speed: 60),
            outs: 0, stats: nil, defending: true, ownBatter: false, relayEnabled: true)
        let left = try FieldVerificationScenario.doubleHit.make(ownBatter: true)
        let hit = try XCTUnwrap(left.battedBall)
        let shot = MatchBattedBall(kind: .ground, quality: 0.75, contact: 60, power: 60, speed: 35, angle: 0,
            direction: -hit.direction, distance: hit.distance, flight: hit.flight)
        var right = DetailedFieldRules.resolve(half: 0, order: 0, landing: shot.landing, flight: shot.flight,
            runners: [FieldRunnerProfile(speed: 90), nil, nil], batter: FieldRunnerProfile(speed: 100, own: true),
            outs: 0, stats: nil, defending: false, ownBatter: true, doublePlayEnabled: true, relayEnabled: true)
        right.ball = shot.nodes + right.ball.filter { $0.at > shot.flight }
        right.battedBall = shot
        right.version = 5
        let attempt = try FieldVerificationScenario.doublePlay.make()
        let grounder = try XCTUnwrap(attempt.battedBall)
        var dp = DetailedFieldRules.resolve(half: 0, order: 0, landing: grounder.landing, flight: grounder.flight,
            runners: [FieldRunnerProfile(speed: 60), nil, nil], batter: FieldRunnerProfile(speed: 45),
            outs: 0, stats: nil, defending: true, ownBatter: false, doublePlayEnabled: true, relayEnabled: true)
        dp.ball = grounder.nodes + dp.ball.filter { $0.at > grounder.flight }
        dp.battedBall = grounder
        dp.version = 5
        XCTAssertEqual(dp.outsAdded, 2)
        let hr = try XCTUnwrap(MatchReplayFixture.make(pitcher: false).compactMap(\.homeRun).first)
        return [.field(left), .field(right), .field(dp), .field(relay), .field(basesFull), .homeRun(hr)]
    }

    func testOutfieldGroundersWaitAtTheLandingThenFollowTheGloveThroughRelease() throws {
        let hits = try sixPlays().prefix(2)
        for replay in hits {
            guard case .field(let play) = replay else { return XCTFail("좌우 2루타가 필요합니다") }
            let index = play.fielder
            XCTAssertGreaterThanOrEqual(index, 6)
            XCTAssertGreaterThan(play.pickupAt - play.flight, 0.2)
            for layout in [InplayFieldLayout.portrait, .wide] {
                let size = layout.sceneSize
                for left in [false, true] {
                    func ball(_ time: Double) -> CGPoint {
                        FieldBallPresentation.point(play, time: time, size: size, leftIndex: left ? index : nil)
                    }
                    let waiting = ball(play.pickupAt - 0.2)
                    let ground = InplayFieldProjection.point(play.landing, size: size)
                    XCTAssertEqual(waiting.x, ground.x, accuracy: 0.001)
                    XCTAssertEqual(waiting.y, ground.y, accuracy: 0.001)
                    for step in 0...32 {
                        let t = play.pickupAt + (play.releaseAt-play.pickupAt)*Double(step)/32
                        let foot = FieldNode.sample(play.fielders[index], at: t)
                        let origin = InplayFieldProjection.point(foot, size: size)
                        let pose = FieldSpriteAnimation.motion(play, index: index, time: t)
                        let shown = InplayFieldProjection.motion(pose, at: foot, size: size)
                        let grip = try XCTUnwrap(FieldRasterArt.contact(shown, kind: "fielder", left: left,
                                                                       hand: shown.ballInThrowingHand))
                        let scale = InplayFieldProjection.actorScale(foot, size: size)
                        let actual = ball(t)
                        XCTAssertEqual(actual.x, origin.x+(grip.x+shown.bodyOffset.x)*scale, accuracy: 0.01)
                        XCTAssertEqual(actual.y, origin.y+(grip.y+shown.bodyOffset.y)*scale, accuracy: 0.01)
                    }
                }
            }
        }
    }

    func testSixPlaysLiveKeepsBatterPathsAndHomeRunDiamondVisible() throws {
        for source in try sixPlays() {
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                let bounds = CGRect(origin: .zero, size: size)
                for i in 0...Int(ceil(source.duration * 30)) {
                    let t = min(source.duration, Double(i) / 30)
                    let transform: CGAffineTransform
                    let runners: [DetailedRunner]
                    switch source {
                    case .field(let play):
                        transform = camera(.live, play, t, size)
                        runners = play.runners
                        if play.secondThrow != nil { XCTAssertTrue(transform.isIdentity) }
                    case .homeRun(let event):
                        let ball = HomeRunPresentation.ballPoint(event, time: t, size: size)
                        transform = InplayFairCamera.live.homeRun(time: t, flight: event.flight, size: size, ball: ball)
                        runners = event.runners
                        if t <= event.flight { XCTAssertTrue(bounds.contains(ball.applying(transform))) }
                        if t >= event.flight + 0.85 { XCTAssertTrue(transform.isIdentity) }
                    }
                    for runner in runners {
                        let foot = InplayFieldProjection.point(FieldNode.sample(runner.nodes, at: t), size: size)
                        let body = CGRect(x: foot.x - 14, y: foot.y - 36, width: 28, height: 42)
                        XCTAssertTrue(bounds.contains(body.applying(transform)), "runner from \(runner.from) at \(t)")
                    }
                }
            }
        }
    }

    func testReplayFollowsActualTransferAndBothBagsWithoutMovingLiveInfield() throws {
        let sources = try sixPlays()
        for source in sources {
            guard case let .field(play) = source else { continue }
            try play.validate()
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                let bounds = CGRect(origin: .zero, size: size)
                let start: Double, stop: Double
                if let second = play.secondThrow {
                    start = play.ballAt
                    stop = second.controlAt
                } else if let relay = play.relay {
                    start = relay.receiveAt
                    stop = relay.releaseAt
                } else if play.targetBase == 4 {
                    start = play.ballAt
                    stop = play.controlAt
                } else {
                    start = play.pickupAt
                    stop = min(play.pickupAt + 0.15, play.releaseAt)
                }
                for i in 0...12 {
                    let time = start + (stop - start) * Double(i) / 12
                    let transform = camera(.replay, play, time, size)
                    XCTAssertGreaterThan(transform.a, camera(.live, play, time, size).a)
                    XCTAssertTrue(camera(.fixed, play, time, size).isIdentity)
                    if play.secondThrow != nil {
                        for base in [1,2] {
                            let foot = InplayFieldProjection.point(DetailedFieldRules.bases[base], size: size)
                            XCTAssertTrue(bounds.contains(foot.applying(transform)))
                        }
                    }
                    let ball = FieldBallPresentation.point(play, time: time, size: size, leftIndex: nil)
                    XCTAssertTrue(bounds.contains(ball.applying(transform)))
                }
            }
        }
    }

    func testShortReplayReturnsSmoothlyAndFailedDoublePlayStaysOneOut() throws {
        let attempt = try FieldVerificationScenario.doublePlay.make()
        XCTAssertFalse(try XCTUnwrap(attempt.secondThrow).out)
        XCTAssertEqual(attempt.outsAdded, 1)
        let size = InplayFieldLayout.portrait.sceneSize
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let plays = try sixPlays() + [.field(attempt)]
        for source in plays {
            guard case .field(let play) = source, play.force && (play.secondThrow != nil || play.targetBase == 4)
                else { continue }
            let saved = play
            var previous = center
            for i in 0...Int(ceil(play.duration * 30)) {
                let t = min(play.duration, Double(i) / 30)
                let current = center.applying(camera(.replay, play, t, size))
                XCTAssertLessThan(hypot(current.x - previous.x, current.y - previous.y), size.height * 0.05)
                previous = current
            }
            XCTAssertEqual(previous, center)
            XCTAssertEqual(saved, play)
        }
    }

    func testCutoffAndPivotPrepareOneGloveThenReceiveOnTheSavedFrame() throws {
        let size = InplayFieldLayout.portrait.sceneSize
        for source in try sixPlays() {
            guard case .field(let play) = source else { continue }
            let saved = play
            if play.secondThrow != nil || play.relay != nil {
                let index = play.relay?.fielder ?? play.receiver
                let time = play.relay?.receiveAt ?? play.ballAt
                let pose = FieldSpriteAnimation.motion(play, index: index, time: time - 0.16)
                XCTAssertTrue(pose.awaitingTransfer)
                XCTAssertFalse(pose.ballInThrowingHand)
                for left in [false, true] {
                    let frames = FieldRasterArt.samples(pose, kind: "fielder", left: left)
                    XCTAssertEqual(frames.count, 1)
                    XCTAssertEqual(frames.first?.frame.action, "baseReach")
                }
                XCTAssertFalse(FieldSpriteAnimation.motion(play, index: index, time: time).awaitingTransfer)
                XCTAssertEqual(FieldSpriteAnimation.ballContact(play, time: time, leftIndex: nil)?.index, index)
            }
            if play.force && play.targetBase == 4 {
                XCTAssertEqual(FieldSpriteAnimation.motion(play, index: 1, time: play.ballAt - 0.40).platePose, .platePlant)
                XCTAssertEqual(FieldSpriteAnimation.motion(play, index: 1, time: play.ballAt - 0.19).platePose, .plateReach)
                XCTAssertEqual(FieldSpriteAnimation.motion(play, index: 1, time: play.ballAt).platePose, .plateSecure)
                XCTAssertEqual(play.runs, 0)
            }
            if play.hitBases == 2 {
                let t = play.pickupAt - 0.16
                let scoop = FieldSpriteAnimation.motion(play, index: play.fielder, time: t)
                XCTAssertEqual(scoop.stage, .catchBall)
                XCTAssertLessThan(scoop.progress, 0.5)
                XCTAssertNil(FieldSpriteAnimation.ballContact(play, time: t, leftIndex: nil))
                XCTAssertTrue(CGRect(origin: .zero, size: size).contains(FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)))
            }
            XCTAssertEqual(play, saved)
        }
    }

    func testBothBoxesPlantThroughFirstAndOutfieldTracksTheFenceWithoutMovingTheRoute() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27,
                                         ownPosition: "SS", throwingHand: "right", ownTeamFielding: false)
        for source in try sixPlays() {
            let runner: DetailedRunner
            let isHomer: Bool
            switch source {
            case .field(let play):
                guard play.hitBases == 2 else { continue }
                runner = try XCTUnwrap(play.runners.first { $0.from == 0 })
                isHomer = false
            case .homeRun(let event):
                runner = try XCTUnwrap(event.runners.first { $0.from == 0 })
                isHomer = true
                let t = event.flight + 0.5
                let actors = sprites.actors(event, time: t, reduced: false)
                let target = event.ball(at: event.flight)
                for index in 6...8 {
                    let foot = event.defender(index, at: t)
                    XCTAssertEqual(actors[index].point, foot)
                    XCTAssertEqual(actors[index].motion.facing, FieldFacing.direction(dx: target.x - foot.x, dy: target.y - foot.y))
                    XCTAssertEqual(actors[index].motion.stage, .ready)
                }
            }
            let touch = try XCTUnwrap(runner.arrival(at: 1))
            for left in [false, true] {
                for offset in [-0.18, 0, 0.18, 0.27] {
                    let t = touch + offset
                    let sample = FieldSpriteAnimation.homeRunRunner(runner, time: t, reduced: false)
                    XCTAssertEqual(sample.point, FieldNode.sample(runner.nodes, at: t))
                    let frame = try XCTUnwrap(HitRunFrame.field(runner, left: left, homeRun: isHomer,
                                                               time: t, motion: sample.motion, reduced: false))
                    XCTAssertTrue((offset < 0.25 ? 75...90 : 91...106).contains(frame.index))
                    XCTAssertEqual(frame.left, left)
                    XCTAssertNil(HitRunFrame.field(runner, left: left, homeRun: isHomer, time: t, motion: sample.motion, reduced: true))
                }
            }
        }
    }

    private func cameraTagPlay() throws -> MatchDetailedPlay {
        let play = DetailedFieldRules.resolveFly(half: 0, order: 0, landing: .init(x: 10, y: 89.4), flight: 5.5,
            runners: [nil, nil, FieldRunnerProfile(speed: 60)], batter: FieldRunnerProfile(speed: 60),
            outs: 0, stats: nil, defending: true, ownBatter: false, relayEnabled: false)
        try play.validate()
        return play
    }

    private func camera(_ mode: InplayFairCamera, _ play: MatchDetailedPlay, _ time: Double, _ size: CGSize,
                        stop: Double? = nil) -> CGAffineTransform {
        let ball = FieldBallPresentation.point(play, time: time, size: size, leftIndex: nil)
        let ground = InplayFieldProjection.point(FieldNode.sample(play.ball, at: time), size: size)
        return mode.field(play, time: time, end: stop ?? play.duration, size: size, ball: ball, ground: ground)
    }

    func testFairCameraFitsRunnersAndBallInBothLayoutsAndPreservesSavedSequence() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let fixtures = try FieldVerificationScenario.allCases.map { try $0.make() } + [cameraTagPlay()]
        for original in fixtures {
            let data = try encoder.encode(original)
            let play = try JSONDecoder().decode(MatchDetailedPlay.self, from: data)
            for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                let bounds = CGRect(origin: .zero, size: size)
                for mode in [InplayFairCamera.live, .replay] {
                    for step in 0...Int(ceil(play.duration * 30)) {
                        let t = min(Double(step) / 30, play.duration)
                        let transform = camera(mode, play, t, size)
                        XCTAssertEqual(transform.a, transform.d)
                        XCTAssertTrue(bounds.applying(transform).insetBy(dx: -0.001, dy: -0.001).contains(bounds))
                        let point = FieldBallPresentation.point(play, time: t, size: size, leftIndex: nil)
                        XCTAssertTrue(bounds.contains(point.applying(transform)), "ball at \(t) in \(size)")
                        if mode == .live {
                            for runner in play.runners where runner.from != 0 {
                                let foot = InplayFieldProjection.point(FieldNode.sample(runner.nodes, at: t), size: size)
                                XCTAssertTrue(bounds.contains(foot.applying(transform)), "runner at \(t)")
                            }
                        }
                        if t <= 0.52 || t == play.duration { XCTAssertTrue(transform.isIdentity) }
                    }
                }
            }
            XCTAssertEqual(try encoder.encode(play), data)
        }
    }

    func testFairCameraDistinguishesFieldDepthReplayContactsAndExistingFouls() throws {
        let play = try cameraTagPlay()
        let size = InplayFieldLayout.portrait.sceneSize
        let ground = try FieldVerificationScenario.groundOut.make()
        let deep = try FieldVerificationScenario.doubleHit.make()
        let relay = relayFly()
        XCTAssertTrue(camera(.live, ground, ground.flight, size).isIdentity)
        XCTAssertTrue(camera(.fixed, play, play.pickupAt, size).isIdentity)
        var foul = play
        foul.review = .init(ruling: .init(kind: .foul, at: play.flight, point: play.landing))
        XCTAssertTrue(camera(.replay, foul, foul.flight, size).isIdentity)
        XCTAssertGreaterThan(camera(.live, play, 3, size).a, 1)
        XCTAssertGreaterThan(camera(.live, deep, deep.flight * 0.75, size).a, camera(.live, play, 3, size).a)
        for t in [play.pickupAt, play.controlAt] {
            XCTAssertGreaterThan(camera(.replay, play, t, size).a, camera(.live, play, t, size).a)
        }
        let receive = try XCTUnwrap(relay.relay).receiveAt
        XCTAssertGreaterThan(camera(.replay, relay, receive, size).a, camera(.live, relay, receive, size).a)
        XCTAssertTrue(camera(.live, play, 7, size, stop: 7).isIdentity)
    }

    func testFairCameraReplayOpensSmoothlyAsTheOutfielderReleasesTheThrowHome() throws {
        let play = try cameraTagPlay()
        for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func framedCenter(_ time: Double) -> CGPoint {
                center.applying(camera(.replay, play, time, size))
            }
            let left = framedCenter(play.releaseAt - 0.00001)
            let right = framedCenter(play.releaseAt + 0.00001)
            XCTAssertEqual(left.x, right.x, accuracy: 0.1)
            XCTAssertEqual(left.y, right.y, accuracy: 0.1)
            let start = floor(play.releaseAt * 30) / 30
            let x = (0...4).map { framedCenter(start + Double($0) / 30).x }
            for (a, b) in zip(x, x.dropFirst()) {
                XCTAssertLessThan(abs(a - b), size.width * 0.025)
            }
        }
    }

    func testCornerPopupCoverPassesBehindTheCatchAndReturnsToTheBag() throws {
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24,
                                         ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        for scenario in [FieldVerificationScenario.firstBasePopup, .thirdBasePopup] {
            let play = try scenario.make(ownBatter: true)
            let replay = InplayReplay.field(play)
            let routes = replay.backupRoutes
            let cover = play.fielder == 2 ? 3 : 5
            let route = try XCTUnwrap(routes[cover])
            XCTAssertTrue(route.coversBag)
            let sample = replay.actorSampler(sprites, backupRoutes: routes)
            let end = try XCTUnwrap(route.nodes.last).at
            XCTAssertEqual(sample(0, false, false)[cover].motion.waitingOffset, .zero)
            XCTAssertEqual(sample(end, false, false)[cover].motion.waitingOffset, .zero)
            for size in [CGSize(width: 400, height: 600), CGSize(width: 600, height: 400)] {
                var crossings = 0
                for t in stride(from: 0.0, through: end, by: 1.0 / 60) {
                    let actors = sample(t, false, false)
                    let helper = actors[cover], catcher = actors[play.fielder]
                    XCTAssertEqual(helper.point, FieldNode.sample(route.nodes, at: t))
                    XCTAssertEqual(catcher.motion.waitingOffset, .zero)
                    let a = InplayFieldProjection.point(helper.point, size: size)
                    let b = InplayFieldProjection.point(catcher.point, size: size)
                    let unit = InplayFieldProjection.actorScale(helper.point, size: size)
                    if abs(a.x - b.x) < 7 * unit {
                        let y = a.y + helper.motion.waitingOffset.y * unit
                        XCTAssertGreaterThan(b.y - y, 30 * unit, "\(scenario) \(size) \(t)")
                        crossings += 1
                    }
                }
                XCTAssertGreaterThan(crossings, 0)
            }
            let middle = (route.nodes[1].at + end) / 2
            let offset = sample(middle, false, false)[cover].motion.waitingOffset
            XCTAssertLessThan(offset.y, -35)
            XCTAssertEqual(sample(middle, true, false)[cover].motion.waitingOffset, offset)
        }
    }

    func testRelayHomeBackupStaysInsideTheRailsAndLeavesThirdClearForTagUp() throws {
        let play = try FieldVerificationScenario.relay.make()
        let relay = try XCTUnwrap(play.relay)
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24,
                                         ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        let replay = InplayReplay.field(play)
        let routes = replay.backupRoutes
        let behind = try XCTUnwrap(routes[0]?.nodes.last).point
        let sample = replay.actorSampler(sprites, backupRoutes: routes)
        let runner = try XCTUnwrap(play.runners.firstIndex { $0.from == 3 })
        XCTAssertLessThan(behind.y, 0)
        XCTAssertGreaterThan(behind.distance(to: DetailedFieldRules.bases[4]), 3)
        for layout in [InplayFieldLayout.portrait, .wide] {
            let size = layout.sceneSize
            let backup = InplayFieldProjection.point(behind, size: size)
            // The rails start beyond the central half of the artwork behind home.
            XCTAssertGreaterThan(backup.x, size.width * 0.25)
            XCTAssertLessThan(backup.x, size.width * 0.75)
            XCTAssertLessThan(backup.y, size.height * 0.87)
            for t in [0.0, play.flight, relay.receiveAt, relay.releaseAt, play.ballAt] {
                let actors = sample(t, false, false)
                let third = actors[4], scoring = actors[9 + runner]
                let unit = InplayFieldProjection.actorScale(third.point, size: size)
                let defender = InplayFieldProjection.point(third.point, size: size)
                let runnerFoot = InplayFieldProjection.point(scoring.point, size: size)
                XCTAssertGreaterThan(runnerFoot.y - (defender.y + third.motion.waitingOffset.y * unit), 33 * unit)
                XCTAssertEqual(scoring.point, FieldSpriteAnimation.runner(play.runners[runner], play: play, time: t).point)
                for i in [play.fielder, relay.fielder, play.receiver] {
                    XCTAssertEqual(actors[i].motion.waitingOffset, .zero)
                    XCTAssertEqual(actors[i].point, FieldNode.sample(play.fielders[i], at: t))
                }
            }
        }
    }

    func testLiveRelayIncludesBackupAndPlateThroughTheThrowAndOnSeek() async throws {
        let play = try FieldVerificationScenario.relay.make()
        let relay = try XCTUnwrap(play.relay)
        let replay = InplayReplay.field(play)
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24,
                                         ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        for layout in [InplayFieldLayout.portrait, .wide] {
            let routes = replay.backupRoutes
            let requests = await sprites.timelineRequests(for: replay, layout: layout, backupRoutes: routes)
            let images = await FieldRasterArt.prepare(try XCTUnwrap(requests))
            let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: try XCTUnwrap(images),
                scoreText: "0 : 0", stadium: .init(homeTeamID: "kbo-3"), backupRoutes: routes,
                layout: layout, hasInningBoard: true)
            await scene.preload()
            let size = scene.size
            scene.setCamera(.live)
            let start = play.pickupAt - 0.64
            for t in stride(from: start, through: relay.releaseAt, by: 1.0 / 30) {
                scene.display(time: t, finished: false)
                let camera = scene.fieldTransform
                XCTAssertGreaterThan(camera.a, 1)
                let field = CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01)
                for foot in scene.actorPositions.prefix(9) {
                    let player = CGRect(x: foot.x - 18, y: size.height - foot.y - 43, width: 36, height: 54)
                    XCTAssertTrue(field.contains(player.applying(camera)), "\(layout) \(t) \(foot)")
                }
                let ball = CGPoint(x: scene.ballPosition.x, y: size.height - scene.ballPosition.y)
                XCTAssertTrue(field.contains(ball.applying(camera)))
            }
            scene.setPreviewTime(play.pickupAt)
            let live = scene.fieldTransform, actors = scene.actorPositions, ball = scene.ballPosition
            scene.setCamera(.replay)
            XCTAssertGreaterThan(scene.fieldTransform.a, live.a)
            XCTAssertEqual(actors, scene.actorPositions)
            XCTAssertEqual(ball, scene.ballPosition)
            scene.setPreviewTime(relay.releaseAt)
            scene.setCamera(.live)
            scene.setPreviewTime(play.pickupAt)
            XCTAssertEqual(scene.fieldTransform, live)
            XCTAssertEqual(scene.actorPositions, actors)
            XCTAssertEqual(scene.ballPosition, ball)
            scene.setReduced(true)
            XCTAssertTrue(scene.fieldTransform.isIdentity)
        }
    }

    func testFairCameraSceneSeekReduceAndResetLeaveLocalBallAndActorsUnchanged() async throws {
        let play = try cameraTagPlay()
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 27,
            ownPosition: "C", throwingHand: "right", ownTeamFielding: true)
        let replay = InplayReplay.field(play)
        let preparation = FieldReplayPreparation(replay: replay, sprites: sprites, layout: .portrait)
        let images = await preparation.images(for: replay.eventID)
        let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: try XCTUnwrap(images),
            scoreText: "0 : 0", stadium: StadiumIdentity(homeTeamID: "pro-stars"), layout: .portrait)
        await scene.preload()
        let board = try XCTUnwrap(scene.childNode(withName: "//inplay-scoreboard"))
        let initialBoard = board.convert(CGPoint.zero, to: scene)
        scene.setPreviewTime(play.pickupAt)
        let ball = scene.ballPosition, actors = scene.actorPositions
        scene.setCamera(.live)
        XCTAssertGreaterThan(scene.fieldTransform.a, 1)
        scene.setCamera(.replay)
        let expected = scene.fieldTransform
        XCTAssertGreaterThan(expected.a, 2)
        scene.setPreviewTime(play.controlAt)
        scene.setPreviewTime(play.pickupAt)
        XCTAssertEqual(scene.fieldTransform, expected)
        XCTAssertEqual(scene.ballPosition, ball)
        XCTAssertEqual(scene.actorPositions, actors)
        XCTAssertEqual(board.convert(CGPoint.zero, to: scene), initialBoard)
        scene.setEffectsReduced(true)
        XCTAssertTrue(scene.fieldTransform.isIdentity)
        scene.setEffectsReduced(false)
        scene.setReduced(true)
        XCTAssertTrue(scene.fieldTransform.isIdentity)
        scene.setReduced(false)
        XCTAssertEqual(scene.fieldTransform, expected)
        scene.setFinished(true)
        XCTAssertTrue(scene.fieldTransform.isIdentity)
        scene.setFinished(false)
        scene.setCamera(.live, stop: play.pickupAt)
        XCTAssertTrue(scene.fieldTransform.isIdentity)
        scene.setPreviewTime(0)
        XCTAssertTrue(scene.fieldTransform.isIdentity)
    }

    func testFenceRingPreservesTheCrossingAndClearsTheOutfielder() {
        let crossing = CGPoint(x: 100, y: 110)
        let cap = CGRect(x: 93, y: 112, width: 14, height: 14)
        let edge = CGPoint(x: 100, y: 118)
        let top = CGPoint(x: 100, y: 102)
        let plain = MatchHomeRunRulingOverlay.fenceRing(at: crossing, avoiding: [])
        XCTAssertTrue(plain.contains(edge))
        let arc = MatchHomeRunRulingOverlay.fenceRing(at: crossing, avoiding: [cap])
        XCTAssertFalse(arc.contains(edge))
        XCTAssertTrue(arc.contains(top))
        XCTAssertFalse(arc.contains(crossing))
        let covered = MatchHomeRunRulingOverlay.fenceRing(at: crossing,
            avoiding: [CGRect(x: 88, y: 98, width: 24, height: 24)])
        XCTAssertTrue(covered.contains(CGPoint(x: 100, y: 124)))
        XCTAssertFalse(covered.contains(crossing))
    }

    func testHomeRunTracksBothCornersWithRoomForTheWaitingInfielders() {
        for layout in [InplayFieldLayout.portrait, .wide] {
            let size = layout.sceneSize
            for mode in [InplayFairCamera.live, .replay] {
                for x in stride(from: CGFloat(20), through: size.width - 20, by: 12) {
                    let ball = CGPoint(x: x, y: 0.28 * size.height)
                    let camera = mode.homeRun(time: 2.4, flight: 4, size: size, ball: ball)
                    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(ball.applying(camera)))
                    for i in [2, 4] {
                        let p = DetailedFieldRules.positions[i]
                        let foot = InplayFieldProjection.point(p, size: size)
                        let unit = InplayFieldProjection.actorScale(p, size: size)
                        let x = foot.x + FieldSpriteMotion.waitingOffset(for: i).x * unit
                        let left = (x - 12 * unit) * camera.a + camera.tx
                        let right = (x + 12 * unit) * camera.a + camera.tx
                        XCTAssertGreaterThan(left, 1)
                        XCTAssertLessThan(right, size.width - 1)
                    }
                }
            }
        }
    }

    func testFairCameraTracksHomeRunThroughTheFenceThenRestoresTheBaseRun() throws {
        let event = try XCTUnwrap(MatchReplayFixture.make(pitcher: false).compactMap(\.homeRun).first)
        for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
            for t in [0, 0.52, event.flight / 2, event.fenceCrossedAt, event.flight, event.flight + 0.85, event.duration] {
                let point = HomeRunPresentation.ballPoint(event, time: t, size: size)
                let camera = InplayFairCamera.live.homeRun(time: t, flight: event.flight, size: size, ball: point)
                XCTAssertEqual(camera.isIdentity, t <= 0.52 || t >= event.flight + 0.85)
                XCTAssertTrue(CGRect(origin: .zero, size: size).contains(point.applying(camera)))
                XCTAssertTrue(InplayFairCamera.fixed.homeRun(time: t, flight: event.flight, size: size, ball: point).isIdentity)
            }
        }
    }

    private func battedFlightDisplayCases() throws -> [(String, MatchDetailedPlay)] {
        let shot = MatchBattedBall.make(quality: 0.75, contact: 65, power: 70, bunt: false,
                                       speedDraw: 0.5, angleDraw: 0.55, directionDraw: 0.56)
        XCTAssertEqual(shot.kind, .line)
        var line = DetailedFieldRules.resolveFly(half: 0, order: 0, landing: shot.landing, flight: shot.flight,
            runners: [nil, nil, nil], batter: FieldRunnerProfile(speed: 60), outs: 0, stats: nil, defending: false, ownBatter: true)
        line.ball = shot.nodes + line.ball.filter { $0.at > shot.flight }
        line.battedBall = shot; line.version = 5
        try line.validate()
        return [("highFly", try FieldVerificationScenario.relay.make()),
                ("catch", try FieldVerificationScenario.catchBoundary.make()),
                ("line", line), ("ground", try FieldVerificationScenario.groundOut.make())]
    }

    /// The exact same diagnostic runs on the starting revision and the candidate.
    func testBattedFlightPresentationSharesSavedContactAndArrivalSamples() throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var results: [[String: Any]] = []
        for (label, play) in try battedFlightDisplayCases() {
            let rawPlay = try encoder.encode(play)
            let shot = try XCTUnwrap(play.battedBall)
            for screen in [InplayFieldLayout.portrait, .wide] {
                let size = screen.sceneSize
                let replay = InplayReplay.field(play)
                let times = (0...120).map { play.flight * Double($0) / 120 }
                let samples = times.map { time -> [String: Double] in
                    let base = FieldNode.sample(play.ball, at: time)
                    let ground = InplayFieldProjection.point(base, size: size)
                    let point = replay.ballPoint(time: time, size: size, leftIndex: nil)
                    return ["time": time, "worldX": base.x, "worldY": base.y,
                            "rawHeight": shot.height(at: time), "lift": FieldReplayPresentation.lift(play, time: time, height: size.height),
                            "groundX": ground.x, "groundY": ground.y, "displayX": point.x, "displayY": point.y]
                }
                XCTAssertTrue(samples.allSatisfy { $0.values.allSatisfy(\.isFinite) })
                XCTAssertEqual(samples.first?["lift"], 0)
                XCTAssertEqual(samples.last?["lift"] ?? -1, 0, accuracy: 0.000001)
                results.append(["kind": label, "layout": screen.rawValue, "flight": play.flight,
                    "pickup": play.pickupAt, "out": play.outAt, "duration": play.duration,
                    "caught": play.fly?.caught ?? false, "ledgerSHA": SHA256.hash(data: rawPlay).map { String(format: "%02x", $0) }.joined(),
                    "samples": samples])
            }
            XCTAssertEqual(try encoder.encode(play), rawPlay)
        }
        let data = try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys])
        let item = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        item.name = "batted-flight-rendered-time-and-points"; item.lifetime = .keepAlways; add(item)
    }

    func testHighFlyLiftHasSmoothApexWithoutMovingRecordedBoundaries() throws {
        let cases = try battedFlightDisplayCases()
        let (name, fly) = try XCTUnwrap(cases.first)
        XCTAssertEqual(name, "highFly")
        let shot = try XCTUnwrap(fly.battedBall)
        let height = 600.0
        func lift(_ t: Double) -> Double { FieldReplayPresentation.lift(fly, time: t, height: height) }
        let middle = fly.flight / 2
        let oldApex = shot.height(at: middle) * 0.009
        XCTAssertGreaterThan(oldApex, 0.28, "fixture must reach above the old flat cap")
        XCTAssertEqual(lift(0), 0)
        XCTAssertEqual(lift(fly.flight), 0)
        XCTAssertGreaterThan(lift(middle), lift(middle - 0.4))
        XCTAssertGreaterThan(lift(middle), lift(middle + 0.4))
        XCTAssertLessThan(lift(middle), height * 0.28)
        XCTAssertEqual(lift(middle - 0.8), lift(middle + 0.8), accuracy: 0.000001)
        let knee = fly.flight * (1 - sqrt(1 - 0.14 / oldApex)) / 2
        let e = 0.0001
        XCTAssertEqual((lift(knee) - lift(knee - e)) / e, (lift(knee + e) - lift(knee)) / e, accuracy: 0.1)
        XCTAssertLessThan(abs(lift(middle) - lift(middle - 0.01)), abs(lift(knee) - lift(knee - 0.01)))
        var foul = fly
        foul.review = .init(ruling: .init(kind: .foul, at: fly.flight, point: fly.landing))
        XCTAssertEqual(FieldReplayPresentation.lift(foul, time: middle, height: height), height * 0.28)
        for (name, play) in cases where name == "line" || name == "ground" {
            let batted = try XCTUnwrap(play.battedBall)
            for i in 0..<60 {
                let time = play.flight * Double(i) / 60
                XCTAssertEqual(FieldReplayPresentation.lift(play, time: time, height: height),
                    min(height * 0.28, batted.height(at: time) * height * 0.009), name)
            }
        }
    }

    func testV51UniformWorldAndTouchInversePreserveTargetsAtAllAspectRatios() {
        XCTAssertGreaterThanOrEqual(LocationDrillReplay.point(TrainingTarget(x:0,y:0),kind:.defense).y,90, "Even an edge input must remain below the fence on the ground")
        for size in [CGSize(width: 320,height: 220),CGSize(width: 280,height: 280),CGSize(width: 390,height: 170),CGSize(width: 320,height: 440)] {
            let rect = TrainingStageLayout.rect(in: size)
            XCTAssertEqual(rect.width/320,rect.height/220,accuracy:0.00001)
            for input in [TrainingTarget(x: 0,y: 0),TrainingTarget(x: 0.3,y: 0.7),TrainingTarget(x: 1,y: 1)] {
                let p = TrainingFieldArt.point(input), scale = rect.width/320
                let view = CGPoint(x: rect.minX+p.x*scale,y: rect.minY+p.y*scale)
                let actual = TrainingStageLayout.fieldInput(view,in: size)
                XCTAssertEqual(actual.x,input.x,accuracy:0.00001);XCTAssertEqual(actual.y,input.y,accuracy:0.00001)
                for kind in [TrainingKind.control,.defense] {
                    let local = LocationDrillReplay.point(input,kind: kind)
                    let touched = CGPoint(x: rect.minX+local.x*scale,y: rect.minY+local.y*scale)
                    let result = LocationDrillReplay.input(at: TrainingStageLayout.world(touched,in: size),kind:kind)
                    XCTAssertEqual(result.x,input.x,accuracy:0.00001);XCTAssertEqual(result.y,input.y,accuracy:0.00001)
                }
            }
        }
    }
    func testV51OriginalPracticeAssetsAreSeparateFromActorsAndPresentInBundle() throws {
        for room in [TrainingEnvironmentArt.Room.bullpen,.field,.running,.dugout] {
            let image = try XCTUnwrap(TrainingEnvironmentArt.image(room))
            XCTAssertEqual(image.size.width/image.size.height,1.5,accuracy:0.0001)
        }
        XCTAssertNotNil(TrainingEnvironmentArt.tee)
        XCTAssertLessThan(TirePowerScene.contactAt,TirePowerScene.duration)
    }
    func testV51GrowthProgressUsesStoredPrecisionWithoutReapplyingGrowth() {
        XCTAssertEqual(TrainingGrowthDisplay.next(64.37),64.5,accuracy:0.00001)
        XCTAssertEqual(TrainingGrowthDisplay.progress(64.37),0.2,accuracy:0.00001)
        XCTAssertEqual(TrainingGrowthDisplay.next(64.31),64.4,accuracy:0.00001)
        XCTAssertEqual(TrainingGrowthDisplay.progress(64.31),0.6,accuracy:0.00001)
        XCTAssertEqual(TrainingGrowthDisplay.next(100),100)
        XCTAssertEqual(TrainingGrowthDisplay.progress(100),1)
    }
    func testV51TeeWaitsThroughContactAndFlightAndCancelsWithoutSecondCallback() {
        let scene = TirePowerScene(size: TrainingStageLayout.size)
        var callbacks = 0
        scene.strike(score: 100,reduced: true,at: 100) { callbacks += 1 }
        scene.advance(at: 100+TirePowerScene.contactAt);XCTAssertEqual(callbacks,0)
        scene.advance(at: 100+TirePowerScene.duration-0.01);XCTAssertEqual(callbacks,0)
        scene.advance(at: 100+TirePowerScene.duration+0.01);XCTAssertEqual(callbacks,1)
        scene.advance(at: 110);XCTAssertEqual(callbacks,1)
        scene.strike(score: 27,reduced: false,at: 120) { callbacks += 1 }
        scene.cancel();scene.advance(at: 125);XCTAssertEqual(callbacks,1)
    }
    func testV30ThrowPhasesKeepTheJudgedEndpointAndWaitThroughReceive() throws {
        XCTAssertEqual(TrainingFieldMotion.flight(0.1),0)
        XCTAssertEqual(TrainingFieldMotion.flight(TrainingFieldMotion.arrival),1)
        XCTAssertFalse(TrainingFieldMotion.readyForFeedback(elapsed:TrainingFieldMotion.duration-0.001))
        XCTAssertTrue(TrainingFieldMotion.readyForFeedback(elapsed:TrainingFieldMotion.duration))
        for index in 0..<5 {
            var training=CareerTraining(playerID:UUID(),date:"2026-04-01",role:"batter",pitchCode:nil,before:60,fatigue:24,age:16,calendarRevision:0,kind:.arm)
            training.scores=Array(repeating:50,count:index)
            let base=TrainingRules.throwBase(index),target=TrainingRules.basePoint(base)
            let angle=(atan2(target.y-0.63,target.x-0.5)*180 / .pi+360).truncatingRemainder(dividingBy:360)
            let force=hypot(target.x-0.5,target.y-0.63)/0.55*100
            let endpoint=TrainingRules.throwEndpoint(angle:angle,force:force)
            XCTAssertEqual(TrainingFieldArt.point(endpoint).x,TrainingFieldArt.point(target).x,accuracy:0.00001)
            XCTAssertEqual(TrainingFieldArt.point(endpoint).y,TrainingFieldArt.point(target).y,accuracy:0.00001)
            try training.attempt(TrainingInput(force:force,angle:angle,base:base));XCTAssertEqual(training.scores.last,100)
            var wrong=training;wrong.scores.removeLast()
            try wrong.attempt(TrainingInput(force:force,angle:angle,base:base == 1 ? 2:1));XCTAssertEqual(wrong.scores.last,0)
        }
    }
    func testV29PreparedPitchFlightWaitsForActualFlightAndReceiveThenCompletesOnce() throws {
        let scene = LocationDrillScene(size: TrainingStageLayout.size)
        scene.configure(kind: .control,appearance: PlayerAppearance(),number: 8,hand: "left")
        scene.prepareDrill(phase: 0.85)
        let point = TrainingTarget(x: 0.5,y: 0.5)
        var callbacks = 0
        scene.play(LocationDrillReplay(kind: .control,target: point,input: point,score: 100),at: 100,
                   preparedRelease: true,flightDuration: 0.9,curve: 22) { callbacks += 1 }
        let ball = try XCTUnwrap(scene.childNode(withName:"locationBall")), release = ball.position
        scene.advance(at:100.8); XCTAssertEqual(callbacks,0); XCTAssertNotEqual(ball.position,release)
        scene.advance(at:100.9); XCTAssertEqual(callbacks,0)
        let destination = LocationDrillReplay.point(point,kind:.control)
        XCTAssertEqual(ball.position.x,destination.x,accuracy:0.0001)
        scene.advance(at:101.201); XCTAssertEqual(callbacks,1)
        scene.advance(at:110); XCTAssertEqual(callbacks,1)
    }
    func testV28LocationProjectionAndFeedbackKeepOriginalDistanceScores() throws {
        for kind in [TrainingKind.control, .defense] {
            for value in [0.0, 0.25, 0.5, 0.75, 1] {
                let input = TrainingTarget(x: value, y: 1 - value)
                let inverse = LocationDrillReplay.input(at: LocationDrillReplay.point(input, kind: kind), kind: kind)
                XCTAssertEqual(inverse.x, input.x, accuracy: 0.000001); XCTAssertEqual(inverse.y, input.y, accuracy: 0.000001)
            }
            var round = CareerTraining(playerID: UUID(), date: "2026-04-01", role: "pitcher", pitchCode: nil, before: 60, fatigue: 0, age: 16, calendarRevision: 0, kind: kind)
            let original = round, target = round.targets[0], input = TrainingInput(x: target.x + 0.1, y: target.y)
            try round.attempt(input)
            let score = try XCTUnwrap(round.scores.last)
            XCTAssertEqual(score, Int((max(0, 1 - 0.1 / (kind == .control ? 0.3 : 0.55)) * 100).rounded()))
            let display = LocationDrillReplay(kind: kind, target: target, input: TrainingTarget(x: input.x, y: input.y), score: score)
            XCTAssertTrue(display.comparison.contains("◇ 목표")); XCTAssertTrue(display.comparison.contains("+"))
            XCTAssertEqual(original.scores, []); XCTAssertEqual(original.targets, round.targets)
        }
    }

    func testV28LocationPlaybackEndsAtJudgedCoordinatesAndCompletesOnlyOnceAfterReceive() throws {
        for kind in [TrainingKind.control, .defense] {
            let scene = LocationDrillScene(size: TrainingStageLayout.size)
            scene.configure(kind: kind, appearance: PlayerAppearance(), number: 27, hand: "left")
            let target = TrainingTarget(x: 0.3, y: 0.6), input = TrainingTarget(x: 0.7, y: 0.4)
            let replay = LocationDrillReplay(kind: kind, target: target, input: input, score: 0)
            var completions = 0
            scene.play(replay, at: 100) { completions += 1 }
            scene.advance(at: 100 + LocationDrillReplay.windup + LocationDrillReplay.flight)
            XCTAssertEqual(completions, 0); XCTAssertFalse(scene.finished)
            scene.advance(at: 100 + LocationDrillReplay.duration + 0.001)
            XCTAssertEqual(completions, 1); XCTAssertTrue(scene.finished)
            let judged = LocationDrillReplay.point(kind == .control ? input : target, kind: kind)
            let ball = try XCTUnwrap(scene.childNode(withName: "locationBall"))
            if kind == .control {
                XCTAssertEqual(ball.position.x, judged.x, accuracy: 0.0001)
                XCTAssertEqual(ball.position.y, 220 - judged.y, accuracy: 0.0001)
            } else {
                let catchFacing = FieldFacing.direction(dx: 160 - judged.x, dy: judged.y - 216)
                let offset = try XCTUnwrap(FieldRasterArt.contact(FieldSpriteMotion(facing: catchFacing, stage: .catchBall, progress: 1, chestCatch: false), kind: "fielder", left: true, hand: false))
                XCTAssertEqual(ball.position.x, judged.x + offset.x * 1.7, accuracy: 0.0001)
                XCTAssertEqual(ball.position.y, 220 - judged.y - offset.y * 1.7, accuracy: 0.0001)
            }
            let actor = try XCTUnwrap(scene.childNode(withName: "locationActor"))
            if kind == .defense {
                let chosen = LocationDrillReplay.point(input, kind: kind)
                XCTAssertEqual(actor.position.x, chosen.x, accuracy: 0.0001); XCTAssertEqual(actor.position.y, 220 - chosen.y, accuracy: 0.0001)
            }
            scene.advance(at: 150); XCTAssertEqual(completions, 1)
            scene.play(replay, at: 200) { completions += 1 }; scene.cancel(); scene.advance(at: 250)
            XCTAssertEqual(completions, 1)
        }
    }
    func testSessionMissionUsesSavedScoresAndDoesNotRewardFailuresOrLongestStreakTwice() {
        let mixed = TrainingMissionProgress(kind: .contact, scores: [75, 80, 0, 100, 74])
        XCTAssertEqual(mixed.successes, 3); XCTAssertTrue(mixed.achieved); XCTAssertEqual(mixed.bestStreak, 2)
        XCTAssertFalse(TrainingMissionProgress(kind: .contact, scores: [74,74,74,74,74]).achieved)
        XCTAssertFalse(TrainingMissionProgress(kind: .mental, scores: [100,100,100,0,0]).achieved)
        XCTAssertTrue(TrainingMissionProgress(kind: .discipline, scores: [100,100,0,100,100]).achieved)
        XCTAssertEqual(TrainingMissionProgress(kind: .pitch, scores: [75,75,75]).bestStreak, 3)
    }
    func testSessionCoachMatchesActualPitchPowerPlacementAndWrongBase() throws {
        func round(_ kind: TrainingKind) -> CareerTraining {
            CareerTraining(playerID: UUID(), date: "2026-04-01", role: kind == .pitch ? "pitcher" : "batter",
                pitchCode: kind == .pitch ? "slider" : nil, before: 60, fatigue: 0, age: 16, calendarRevision: 0, kind: kind)
        }
        XCTAssertTrue(TrainingSessionGuide.note(round: round(.pitch), input: TrainingInput(release: 0.2), score: 0).next.contains("늦게"))
        XCTAssertTrue(TrainingSessionGuide.note(round: round(.pitch), input: TrainingInput(release: 0.95), score: 0).next.contains("일찍"))
        XCTAssertTrue(TrainingSessionGuide.note(round: round(.power), input: TrainingInput(force: 100, angle: 45), score: 0).next.contains("줄여"))
        var defense = round(.defense)
        let target = defense.targets[0]
        XCTAssertTrue(TrainingSessionGuide.note(round: defense, input: TrainingInput(x: target.x - 0.1, y: target.y), score: 50).next.contains("오른쪽"))
        XCTAssertTrue(TrainingSessionGuide.note(round: round(.arm), input: TrainingInput(force: 50, angle: 0, base: 2), score: 0).observation.contains("베이스"))
        let original = defense
        _ = TrainingSessionGuide.note(round: defense, input: TrainingInput(x: target.x, y: target.y), score: 100)
        XCTAssertEqual(defense, original)
        try defense.attempt(TrainingInput(x: target.x, y: target.y))
        XCTAssertEqual(defense.scores, [100])
    }
    func testAllSessionCoachKindsUseTheOriginalTargetAndKeepRawScoringUnchanged() throws {
        for kind in TrainingKind.allCases {
            let role = [TrainingKind.pitch,.velocity,.control,.stuff,.stamina].contains(kind) ? "pitcher" : "batter"
            var round = CareerTraining(playerID: UUID(), date: "2026-04-01", role: role, pitchCode: kind == .pitch ? "four-seam" : nil,
                before: 60, fatigue: 0, age: 16, calendarRevision: 0, kind: kind)
            let untouched = round
            let input = TrainingInput(x: 0.5, y: 0.5, timing: kind == .contact ? 0.82 : nil, release: kind == .pitch ? 0.68 : nil)
            let note = TrainingSessionGuide.note(round: round, input: input, score: 50)
            XCTAssertFalse(note.observation.isEmpty); XCTAssertFalse(note.next.isEmpty); XCTAssertEqual(round, untouched)
            round.scores = [100,0,75]
            let encoded = try JSONEncoder().encode(round), restored = try JSONDecoder().decode(CareerTraining.self, from: encoded)
            XCTAssertEqual(TrainingMissionProgress(kind: kind, scores: restored.scores),TrainingMissionProgress(kind: kind, scores: round.scores))
        }
    }
    private func setup(_ context: ModelContext, role: PlayerRole = .batter, date: String = "2026-04-01") throws -> (CareerPlayer, CareerCalendarState) {
        var draft = PlayerDraft(); draft.name = "필드훈련"; draft.schoolID = "hs-ref-001"; draft.role = role
        let player = try LegacyPlayerFixture.create(draft, schools: SchoolCatalog.load(), in: context)
        player.gameDate = date; try context.save()
        return (player, try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first))
    }
    private func input(_ training: CareerTraining) -> TrainingInput {
        let target = training.targets[training.scores.count]
        switch training.selectedKind {
        case .speed: return TrainingInput(footfalls: (0..<16).map { $0.isMultiple(of: 2) ? .left : .right })
        case .control, .defense: return TrainingInput(x: target.x, y: target.y)
        default:
            let base = TrainingRules.throwBase(training.scores.count), target = TrainingRules.basePoint(TrainingRules.throwBase(training.scores.count))
            let angle = atan2(target.y - 0.63, target.x - 0.5) * 180 / .pi
            return TrainingInput(force: hypot(target.x - 0.5, target.y - 0.63) / 0.55 * 100, angle: angle < 0 ? angle + 360 : angle, base: base)
        }
    }
    private func advance(_ player: CareerPlayer, _ state: CareerCalendarState, _ record: CareerTrainingRecord, _ context: ModelContext) throws {
        try CareerTrainingStore.attempt(player: player, state: state, record: record, revision: record.revision, input: input(record.snapshot()), in: context)
    }
    func testAlternatingStepsIgnoreRepeatedFootAndScoreZeroPartialAndCap() throws {
        XCTAssertEqual(TrainingRules.steps([.left,.left,.right,.right,.left]), 3)
        for (feet, score) in [([],0), ([SprintFoot.left,.right,.left,.right],25), ((0..<32).map { $0.isMultiple(of: 2) ? SprintFoot.left : .right },100)] {
            var training = CareerTraining(playerID: UUID(), date: "2026-04-02", role: "batter", pitchCode: nil, before: 72, fatigue: 24, age: 16, calendarRevision: 1, kind: .speed)
            try training.attempt(TrainingInput(footfalls: feet)); XCTAssertEqual(training.scores, [score])
        }
    }
    func testDefenseAndThrowScorePositionBaseDirectionAndForce() throws {
        for kind in [TrainingKind.defense,.arm] {
            var training = CareerTraining(playerID: UUID(), date: "2026-04-02", role: "pitcher", pitchCode: nil, before: 60, fatigue: 52, age: 16, calendarRevision: 1, kind: kind)
            for _ in 0..<5 { try training.attempt(input(training)) }
            XCTAssertEqual(training.scores, [100,100,100,100,100])
        }
        var arm = CareerTraining(playerID: UUID(), date: "2026-04-02", role: "batter", pitchCode: nil, before: 68, fatigue: 24, age: 16, calendarRevision: 1, kind: .arm)
        try arm.attempt(TrainingInput(force: 0.28 / 0.55 * 100, angle: 0, base: 2))
        XCTAssertEqual(arm.scores, [0])
        for bad in [TrainingInput(force: 101, angle: 0, base: 1), TrainingInput(force: 50, angle: .nan, base: 1), TrainingInput(force: 50, angle: 361, base: 1), TrainingInput(force: 50, angle: 0, base: 0), TrainingInput(timing: 0.82)] {
            XCTAssertThrowsError(try arm.attempt(bad))
        }
        XCTAssertEqual(arm.scores, [0])
    }
    func testBothRolesAllThreeGoalsGrowOnlyChosenStatAndNewMatchSnapshotsThem() throws {
        for role in PlayerRole.allCases { for kind in [TrainingKind.speed,.defense,.arm] {
            let container = try CareerStore.makeContainer(inMemory: true), context = container.mainContext
            let (player, state) = try setup(context, role: role)
            let before = [player.speed, player.defense, player.arm], pitches = Dictionary(uniqueKeysWithValues: player.pitches.map { ($0.code, $0.mastery) }), fatigue = player.fatigue
            let record = try CareerTrainingStore.start(player: player, state: state, kind: kind, in: context)
            XCTAssertEqual(record.rulesVersion, "native-training-v3")
            for _ in 0..<5 { try advance(player, state, record, context) }
            let after = try record.snapshot().after
            XCTAssertEqual([player.speed,player.defense,player.arm], [kind == .speed ? after : before[0],kind == .defense ? after : before[1],kind == .arm ? after : before[2]])
            XCTAssertEqual([player.contact,player.power,player.discipline], [65,75,60]); XCTAssertEqual(Dictionary(uniqueKeysWithValues: player.pitches.map { ($0.code, $0.mastery) }), pitches)
            XCTAssertEqual(player.fatigue, min(100,fatigue+6)); XCTAssertTrue(state.hasAction(on: player.gameDate))
            XCTAssertThrowsError(try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context))
            XCTAssertThrowsError(try CareerTrainingStore.attempt(player:player,state:state,record:record,revision:record.revision,input:TrainingInput(),in:context))
            XCTAssertEqual(try CareerTrainingStore.start(player: player,state: state,kind: .contact,in: context).key,record.key)
            let game = try CareerMatchStore.start(player: player,state: state,in: context)
            let snapshot = try game.snapshot()
            XCTAssertEqual(snapshot.fieldStats?.speed, player.speed); XCTAssertEqual(snapshot.fieldStats?.defense,player.defense); XCTAssertEqual(snapshot.fieldStats?.arm,player.arm)
            XCTAssertEqual(snapshot.fieldStats?.position, role == .pitcher ? "P" : player.positionRaw)
        } }
    }
    func testDiskResumeAllFieldKindsPreservesTasksAndPaysOnlyOnce() throws {
        for kind in [TrainingKind.speed,.defense,.arm] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("field.store")
            let payload = try autoreleasepool {
                let container = try CareerStore.makeContainer(url: url), context = container.mainContext
                let (player,state) = try setup(context,role:.pitcher,date:"2026-04-02")
                let record = try CareerTrainingStore.start(player:player,state:state,kind:kind,in:context)
                for _ in 0..<2 { try advance(player,state,record,context) }
                XCTAssertThrowsError(try CalendarProgression.rest(player:player,state:state,revision:state.revision,in:context))
                XCTAssertThrowsError(try CalendarProgression.advanceDay(player:player,state:state,revision:state.revision,in:context))
                return record.payload
            }
            try autoreleasepool {
                let container = try CareerStore.makeContainer(url:url),context=container.mainContext
                let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first), state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
                let record = try CareerTrainingStore.start(player:player,state:state,pitchCode:"four-seam",in:context)
                XCTAssertEqual(record.payload,payload); XCTAssertEqual(try record.snapshot().selectedKind,kind)
                for _ in 0..<3 { try advance(player,state,record,context) }
            }
            let container = try CareerStore.makeContainer(url:url),context=container.mainContext
            let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first),state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let record = try CareerTrainingStore.start(player:player,state:state,in:context)
            XCTAssertTrue(record.completed); XCTAssertEqual(player.fatigue,58); XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerTrainingRecord>()),1)
            XCTAssertEqual(try record.snapshot().scores,[100,100,100,100,100])
        }
    }
    func testControlTrainingDiskResumeAndCompletionAwardOnce() throws {
        enum SaveFailure: Error { case injected }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("control.store")

        let pending = try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url)
            let context = container.mainContext
            var draft = PlayerDraft()
            draft.name = "제구복원"
            draft.schoolID = "hs-ref-001"
            draft.role = .pitcher
            let player = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: context)
            // Exercise a round eligible to record a development proof.
            player.fatigue = 32
            try context.save()
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let record = try CareerTrainingStore.start(player: player, state: state, kind: .control, in: context)
            try advance(player, state, record, context)
            let next = try record.snapshot().targets[1]
            try CareerTrainingStore.attempt(player: player, state: state, record: record, revision: record.revision,
                                            input: TrainingInput(x: next.x + 0.1, y: next.y), in: context)
            let saved = try record.snapshot()
            XCTAssertEqual(saved.scores, [100, 67])
            XCTAssertFalse(state.hasAction(on: player.gameDate))
            return (payload: record.payload, snapshot: saved, revision: record.revision, lifecycle: player.lifecycleData)
        }

        let completed = try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url)
            let context = container.mainContext
            let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let record = try CareerTrainingStore.start(player: player, state: state, kind: .control, in: context,
                                                       save: { _ in XCTFail("Opening a pending round must not write") })
            let resumed = try record.snapshot()
            XCTAssertEqual(record.payload, pending.payload)
            XCTAssertEqual(resumed, pending.snapshot)
            XCTAssertEqual(record.revision, pending.revision)
            XCTAssertEqual(state.revision, pending.snapshot.calendarRevision)
            XCTAssertEqual(player.fatigue, resumed.fatigue)
            XCTAssertEqual(try CareerTrainingStore.value(player: player, code: nil, kind: .control, in: context), resumed.before)
            let thirdInput = input(resumed)
            XCTAssertThrowsError(try CareerTrainingStore.attempt(player: player, state: state, record: record,
                revision: pending.revision - 1, input: thirdInput, in: context)) { error in
                guard case TrainingError.stale = error else { return XCTFail("Unexpected error: \(error)") }
            }
            XCTAssertEqual(record.payload, pending.payload)
            XCTAssertFalse(context.hasChanges)

            for _ in 0..<2 { try advance(player, state, record, context) }
            let fourth = try record.snapshot()
            let fourthPayload = record.payload
            let fourthRevision = record.revision
            XCTAssertThrowsError(try CareerTrainingStore.attempt(player: player, state: state, record: record,
                revision: fourthRevision, input: input(fourth), in: context, save: { _ in throw SaveFailure.injected })) { error in
                guard case SaveFailure.injected = error else { return XCTFail("Unexpected error: \(error)") }
            }
            XCTAssertEqual(record.payload, fourthPayload)
            XCTAssertEqual(record.revision, fourthRevision)
            XCTAssertEqual(state.revision, fourth.calendarRevision)
            XCTAssertFalse(record.completed)
            XCTAssertFalse(state.hasAction(on: player.gameDate))
            XCTAssertEqual(player.fatigue, resumed.fatigue)
            XCTAssertEqual(player.lifecycleData, pending.lifecycle)
            XCTAssertEqual(try CareerTrainingStore.value(player: player, code: nil, kind: .control, in: context), resumed.before)
            XCTAssertFalse(context.hasChanges)

            try advance(player, state, record, context)
            let result = try record.snapshot()
            XCTAssertEqual(result.scores, [100, 67, 100, 100, 100])
            XCTAssertEqual(record.revision, fourthRevision + 1)
            XCTAssertEqual(state.revision, fourth.calendarRevision + 1)
            XCTAssertGreaterThan(result.after, result.before)
            return (payload: record.payload, snapshot: result, revision: record.revision, lifecycle: player.lifecycleData)
        }

        let container = try CareerStore.makeContainer(url: url)
        let context = container.mainContext
        let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
        let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
        let record = try CareerTrainingStore.start(player: player, state: state, kind: .control, in: context,
                                                   save: { _ in XCTFail("Reopening a saved result must not write") })
        XCTAssertThrowsError(try CareerTrainingStore.attempt(player: player, state: state, record: record,
            revision: record.revision, input: TrainingInput(), in: context)) { error in
            guard case TrainingError.finished = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertThrowsError(try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context))
        XCTAssertTrue(record.completed)
        XCTAssertEqual(record.payload, completed.payload)
        XCTAssertEqual(record.revision, completed.revision)
        XCTAssertEqual(state.revision, completed.snapshot.calendarRevision)
        XCTAssertEqual(state.actionDate, player.gameDate)
        XCTAssertEqual(player.fatigue, min(100, pending.snapshot.fatigue + TrainingRules.fatigueCost))
        XCTAssertEqual(player.lifecycleData, completed.lifecycle)
        XCTAssertEqual(try player.lifecycle.development?.proofs[TrainingKind.control.rawValue]?.map(\.key), [record.key])
        XCTAssertEqual(try CareerTrainingStore.value(player: player, code: nil, kind: .control, in: context), completed.snapshot.after)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerTrainingRecord>()), 1)
        XCTAssertFalse(context.hasChanges)
    }
    func testFieldAttemptFailureRollbackAndRetryAtEveryBoundary() throws {
        enum Injected:Error { case failure }
        for kind in [TrainingKind.speed,.defense,.arm] {
            let container = try CareerStore.makeContainer(inMemory:true),context=container.mainContext
            let(player,state) = try setup(context,date:"2026-04-02")
            XCTAssertThrowsError(try CareerTrainingStore.start(player:player,state:state,kind:kind,in:context,save:{_ in throw Injected.failure}))
            XCTAssertNil(try CareerTrainingStore.record(player:player,in:context))
            let record = try CareerTrainingStore.start(player:player,state:state,kind:kind,in:context)
            for count in 0..<5 {
                let payload=record.payload,rev=record.revision,calendarRev=state.revision,old=[player.speed,player.defense,player.arm]
                let input=try input(record.snapshot())
                XCTAssertThrowsError(try CareerTrainingStore.attempt(player:player,state:state,record:record,revision:rev,input:input,in:context,save:{_ in throw Injected.failure}))
                XCTAssertEqual(record.payload,payload); XCTAssertEqual(state.revision,calendarRev); XCTAssertEqual(record.revision,rev)
                XCTAssertEqual([player.speed,player.defense,player.arm],old); XCTAssertEqual(player.fatigue,24); XCTAssertNil(state.actionDate)
                try CareerTrainingStore.attempt(player:player,state:state,record:record,revision:rev,input:input,in:context)
                XCTAssertEqual(try record.snapshot().scores.count,count+1)
                XCTAssertThrowsError(try CareerTrainingStore.attempt(player:player,state:state,record:record,revision:rev,input:input,in:context))
            }
            XCTAssertEqual(player.fatigue,30); XCTAssertTrue(record.completed)
        }
    }
    func testFirstBaseTimesRespondIndependentlyToAllThreeStatsAndTieIsSafe() {
        let baseline=MatchFieldRules.firstBase(runnerSpeed:60,fielderSpeed:60,defense:60,arm:60,chase:12,distance:30,ownDefense:false)
        let speed=MatchFieldRules.firstBase(runnerSpeed:100,fielderSpeed:60,defense:60,arm:60,chase:12,distance:30,ownDefense:false)
        let defense=MatchFieldRules.firstBase(runnerSpeed:60,fielderSpeed:60,defense:100,arm:60,chase:12,distance:30,ownDefense:true)
        let arm=MatchFieldRules.firstBase(runnerSpeed:60,fielderSpeed:60,defense:60,arm:100,chase:12,distance:30,ownDefense:true)
        let chase=MatchFieldRules.firstBase(runnerSpeed:60,fielderSpeed:100,defense:60,arm:60,chase:12,distance:30,ownDefense:true)
        XCTAssertLessThan(speed.runnerTime,baseline.runnerTime); XCTAssertEqual(speed.ballTime,baseline.ballTime)
        for play in [defense,arm,chase] { XCTAssertLessThan(play.ballTime,baseline.ballTime); XCTAssertEqual(play.runnerTime,baseline.runnerTime) }
        XCTAssertTrue(MatchFieldPlay(runnerTime:1,ballTime:1,ownDefense:false).safe)
    }
    private func game(_ seed:Int,role:String="batter",speed:Double=60,defense:Double=60,arm:Double=60) -> CareerMatch {
        var game=CareerMatch(random:UInt64(seed),isHome:true,role:role,appearance:true,contact:65,power:0,discipline:60,mastery:["four-seam":72])
        game.half=role=="batter" ? 1:0; game.controlVersion=2; game.trainingEffectsVersion=1
        game.fieldStats=MatchFieldStats(speed:speed,defense:defense,arm:arm,position:role=="pitcher" ? "P":"CF")
        return game
    }
    func testRunnerGrowthChangesActualFairBallHitsWithSameInputs() throws {
        var lowHits=0,highHits=0
        for seed in 0..<500 {
            for speed in [0.0,100.0] {
                var state=game(seed,speed:speed);let delivery=state.delivery()
                try state.advance(.swing,control:ManualMatchInput(x:delivery.x,y:delivery.y,timing:0.82))
                if speed==0 { lowHits+=state.line.hits } else { highHits+=state.line.hits }
            }
        }
        XCTAssertGreaterThan(highHits,lowHits)
    }
    func testOwnPitcherDefenseAndArmChangeActualOutcomes() throws {
        for kind in [TrainingKind.defense,.arm] {
            var lowHits=0,highHits=0,opportunities=0
            for seed in 0..<1000 {
                for stat in [0.0,100.0] {
                    var state=game(seed,role:"pitcher",defense:kind == .defense ? stat:60,arm:kind == .arm ? stat:60)
                    try state.advance(.pitch,pitchCode:"four-seam",control:ManualMatchInput(release:0.68))
                    if state.lastFieldPlay?.ownDefense==true { opportunities+=1 }
                    if stat==0 { lowHits+=state.line.hitsAllowed } else { highHits+=state.line.hitsAllowed }
                }
            }
            XCTAssertGreaterThan(opportunities,0); XCTAssertLessThan(highHits,lowHits)
        }
    }
    func testFieldSnapshotPreservesReplayAndLegacyGamesDoNotAcquireEffects() throws {
        for role in ["batter","pitcher"] {
            for seed in 0..<12 {
                var automatic=game(seed,role:role),manual=automatic
                try automatic.advance(.automatic)
                while !manual.completed { try manual.advance(role=="batter" ? .swing:.pitch,pitchCode:role=="batter" ? nil:"four-seam") }
                XCTAssertEqual(manual,automatic)
                XCTAssertEqual(try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(automatic)),automatic)
            }
        }
        var old=game(42);old.fieldStats=nil
        let payload=try JSONEncoder().encode(old)
        var restored=try JSONDecoder().decode(CareerMatch.self,from:payload)
        XCTAssertNil(restored.fieldStats);try restored.advance(.automatic);XCTAssertNil(restored.lastFieldPlay)
    }
    private func detailed(_ x:Double = -16,_ y:Double = 37,speed:Double=60,defense:Double=60,arm:Double=60,
                          before:[FieldRunnerProfile?]=[nil,nil,nil],outs:Int=0,traits:[PlayerTrait]=[],flight:Double=1) -> MatchDetailedPlay {
        DetailedFieldRules.resolve(half:0,order:0,landing:FieldPoint(x:x,y:y),flight:flight,runners:before,
            batter:FieldRunnerProfile(speed:speed,traits:traits,own:true),outs:outs,
            stats:MatchFieldStats(version:3,speed:60,defense:defense,arm:arm,position:"SS",activeTraits:traits,positionMastery:60),defending:true,ownBatter:false)
    }
    func testDetailedRaceUsesIndependentTimesSpeedAndSingleDoubleDecisions() throws {
        let slow=detailed(speed:0),fast=detailed(speed:100)
        XCTAssertEqual(slow.fielder,5);XCTAssertEqual(slow.targetBase,1)
        XCTAssertEqual(slow.runnerAt!,0.52+27.43/5.5,accuracy:0.000001)
        let expectedPickup=0.34+0.1+sqrt(40)/5.8+0.2
        XCTAssertEqual(slow.pickupAt,expectedPickup,accuracy:0.000001)
        let expectedControl=expectedPickup+0.39+hypot(16+DetailedFieldRules.diagonal,37-DetailedFieldRules.diagonal)/28.8
        XCTAssertEqual(slow.controlAt,expectedControl,accuracy:0.000001)
        XCTAssertTrue(slow.out);XCTAssertEqual(slow.hitBases,0)
        XCTAssertFalse(fast.out);XCTAssertEqual(fast.hitBases,1)
        let deepSlow=detailed(-45,85,speed:0,flight:3.5),deepFast=detailed(-45,85,speed:100,flight:3.5)
        XCTAssertEqual(deepSlow.hitBases,1);XCTAssertEqual(deepFast.hitBases,2)
        XCTAssertEqual(deepSlow.afterRunners[0]?.speed,0);XCTAssertEqual(deepFast.afterRunners[1]?.speed,100)
        try slow.validate();try fast.validate();try deepFast.validate()
    }
    func testDetailedAbilityAndTraitsApplyToTheActualHandlerOnly() throws {
        let low=detailed(defense:0,arm:0),high=detailed(defense:100,arm:100)
        XCTAssertEqual(low.fielder,5);XCTAssertEqual(high.fielder,5)
        XCTAssertLessThan(high.pickupAt,low.pickupAt);XCTAssertLessThan(high.controlAt,low.controlAt)
        let active=detailed(traits:[.strongArm,.safeHands,.cheetah]),plain=detailed()
        XCTAssertLessThan(active.controlAt,plain.controlAt);XCTAssertTrue(active.ownDefense)
        XCTAssertEqual(Set(active.appliedTraits),Set([.strongArm,.safeHands,.cheetah]))
        let other=detailed(40,70,traits:[.strongArm,.safeHands,.cheetah],flight:2.5)
        XCTAssertFalse(other.ownDefense);XCTAssertTrue(other.appliedTraits.isEmpty)
        let none=detailed(40,70,flight:2.5)
        XCTAssertEqual(other.controlAt,none.controlAt)
    }
    func testDetailedAllOccupanciesNoCollisionAndSingleThrowForceTagThirdOut() throws {
        var targets=Set<Int>(),forceCount=0,tagCount=0,thirdForce=0
        for mask in 0..<8 {
            let before=(0..<3).map { mask & (1 << $0) != 0 ? FieldRunnerProfile(speed:60) : nil }
            for outs in 0...2 {
                for x in stride(from:-40.0,through:40.0,by:20) {
                    for y in [15.0,30,55,85] {
                        let p=detailed(x,y,before:before,outs:outs,flight:y/25)
                        try p.validate();targets.insert(p.targetBase)
                        XCTAssertEqual(p.out,p.runnerAt.map { p.controlAt < $0 } ?? false)
                        let bases=p.runners.filter { !$0.out && (1...3).contains($0.destination) }.map(\.destination)
                        XCTAssertEqual(Set(bases).count,bases.count)
                        XCTAssertEqual(p.runners.count,mask.nonzeroBitCount+1)
                        XCTAssertLessThanOrEqual(p.outsAdded,1)
                        if p.out && p.force && p.targetRunner != 0 { XCTAssertEqual(p.rbi,0) }
                        else { XCTAssertEqual(p.rbi,p.runs) }
                        if p.out && p.force { forceCount += 1 }
                        if p.out && !p.force { tagCount += 1 }
                        if p.out && p.force && outs == 2 {
                            thirdForce += 1;XCTAssertEqual(p.runs,0);XCTAssertTrue(p.afterRunners.allSatisfy { $0 == nil })
                        }
                    }
                }
            }
        }
        XCTAssertTrue(targets.contains(1));XCTAssertTrue(targets.contains(2));XCTAssertTrue(targets.contains(4))
        XCTAssertGreaterThan(forceCount,0);XCTAssertGreaterThan(tagCount,0);XCTAssertGreaterThan(thirdForce,0)
    }
    func testDetailedTimelineInterpolationAndThrowNoTeleport() throws {
        let p=detailed(speed:0)
        XCTAssertEqual(FieldNode.sample(p.ball,at:0),DetailedFieldRules.bases[0])
        XCTAssertEqual(FieldNode.sample(p.ball,at:p.flight),p.landing)
        XCTAssertEqual(FieldNode.sample(p.ball,at:p.releaseAt),p.landing)
        XCTAssertEqual(FieldNode.sample(p.ball,at:p.ballAt),DetailedFieldRules.bases[p.targetBase])
        XCTAssertEqual(FieldNode.sample(p.ball,at:(p.releaseAt+p.ballAt)/2),p.landing.towards(DetailedFieldRules.bases[p.targetBase],fraction:0.5))
        let runner=try XCTUnwrap(p.runners.first { $0.from == 0 })
        XCTAssertTrue(runner.out);XCTAssertLessThan(runner.arrival,p.runnerAt!)
        XCTAssertNotEqual(runner.nodes.last?.point,DetailedFieldRules.bases[1])
        XCTAssertEqual(try JSONDecoder().decode(MatchDetailedPlay.self,from:JSONEncoder().encode(p)),p)
    }
    func testDetailedActualEngineStatsProfilesAndXPUseSavedEventsAndLegacyIsOptIn() throws {
        for role in ["batter","pitcher"] {
            var seen=false
            for seed in 1...20 {
                var state=game(seed,role:role)
                state.detailedFieldVersion=1;state.fieldPlays=[];state.runnerProfiles=[nil,nil,nil]
                if role == "batter" {
                    state.fieldStats?.version=3;state.fieldStats?.positionMastery=60
                    state.positionExperience=MatchPositionExperience(position:.center,before:PositionSkill(mastery:60,xp:0),profileRevision:0,age:16,fatigue:24)
                }
                var manual=state
                try state.advance(.automatic)
                while !manual.completed { try manual.advance(role == "batter" ? .swing:.pitch,pitchCode:role == "batter" ? nil:"four-seam") }
                XCTAssertEqual(manual,state)
                XCTAssertEqual(try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(state)),state)
                let plays=try XCTUnwrap(state.fieldPlays)
                XCTAssertFalse(plays.isEmpty);XCTAssertEqual(Set(plays.map(\.eventID)).count,plays.count)
                for play in plays { try play.validate() }
                if let experience=state.positionExperience {
                    let defense=plays.filter(\.ownDefense)
                    XCTAssertEqual(experience.events.count,defense.count)
                    XCTAssertEqual(experience.successes,defense.filter(\.out).count)
                    try experience.validate(match:state)
                    if !defense.isEmpty {seen=true}
                } else { seen=true }
                XCTAssertEqual(state.runnerProfiles?.map { $0 != nil },state.bases)
                if seen { break }
            }
            XCTAssertTrue(seen)
        }
        var legacy=game(42);try legacy.advance(.automatic)
        XCTAssertNil(legacy.detailedFieldVersion);XCTAssertNil(legacy.fieldPlays);XCTAssertNil(legacy.runnerProfiles)
    }
    private func doublePlay(_ x:Double = -14,_ y:Double = 35,batterSpeed:Double=60,runnerSpeed:Double=60,
                            defense:Double=60,arm:Double=60,position:String="SS",outs:Int=0,
                            before:[FieldRunnerProfile?]?=nil,enabled:Bool=true,ground:Bool=true) -> MatchDetailedPlay {
        DetailedFieldRules.resolve(half:0,order:0,landing:FieldPoint(x:x,y:y),flight:1,
            runners:before ?? [FieldRunnerProfile(speed:runnerSpeed),nil,nil],batter:FieldRunnerProfile(speed:batterSpeed),outs:outs,
            stats:MatchFieldStats(version:3,speed:60,defense:defense,arm:arm,position:position,activeTraits:[],positionMastery:60),
            defending:true,ownBatter:false,doublePlayEnabled:enabled,groundBall:ground)
    }
    func testDoublePlayIndependentTwoArrivalTimesAndPivotFlight() throws {
        let play=doublePlay(),second=try XCTUnwrap(play.secondThrow)
        let pickup=0.44+4/5.8+0.2
        let first=pickup+0.39+hypot(14,DetailedFieldRules.diagonal*2-35)/28.8
        let final=first+0.39+27.43/28.8
        XCTAssertEqual(play.fielder,5);XCTAssertEqual(play.receiver,3);XCTAssertEqual(second.receiver,2)
        XCTAssertEqual(play.controlAt,first,accuracy:0.000001)
        XCTAssertEqual(second.controlAt,final,accuracy:0.000001)
        XCTAssertEqual(play.runnerAt!,0.26+27.43/7.6,accuracy:0.000001)
        XCTAssertEqual(second.runnerAt,0.4+27.43/7.6,accuracy:0.000001)
        XCTAssertTrue(play.out);XCTAssertTrue(second.out);XCTAssertEqual(play.outsAdded,2)
        XCTAssertEqual(play.hitBases,0);XCTAssertEqual(play.rbi,0);XCTAssertTrue(play.afterRunners.allSatisfy { $0 == nil })
        try play.validate()
    }
    func testDoublePlayFastBatterAndPivotDefenseArmChangeSecondOut() throws {
        let fast=doublePlay(batterSpeed:100),slow=doublePlay(batterSpeed:0)
        XCTAssertTrue(fast.out);XCTAssertFalse(try XCTUnwrap(fast.secondThrow).out)
        XCTAssertEqual(fast.outsAdded,1);XCTAssertEqual(fast.afterRunners[0]?.speed,100)
        XCTAssertEqual(fast.summary,"병살 무산 · 2루 아웃 → 1루 세이프")
        XCTAssertTrue(try XCTUnwrap(slow.secondThrow).out);XCTAssertEqual(slow.outsAdded,2)
        for (low,high) in [(doublePlay(arm:0,position:"2B"),doublePlay(arm:100,position:"2B")),
                           (doublePlay(defense:0,position:"2B"),doublePlay(defense:100,position:"2B"))] {
            XCTAssertFalse(low.ownDefense);XCTAssertTrue(low.ownParticipation)
            XCTAssertFalse(try XCTUnwrap(low.secondThrow).out);XCTAssertTrue(try XCTUnwrap(high.secondThrow).out)
            XCTAssertGreaterThan(try XCTUnwrap(low.secondThrow).controlAt,try XCTUnwrap(high.secondThrow).controlAt)
            XCTAssertEqual(low.xpPlay.safe,true);XCTAssertEqual(high.xpPlay.safe,false)
            try low.validate();try high.validate()
        }
    }
    func testDoublePlayEligibilityFirstSafeAndThirdOutCancelsRuns() throws {
        for p in [doublePlay(outs:2),doublePlay(before:[nil,nil,nil]),doublePlay(ground:false),doublePlay(-45,85),doublePlay(-30,35,runnerSpeed:100)] {
            XCTAssertNil(p.secondThrow);XCTAssertLessThanOrEqual(p.outsAdded,1);try p.validate()
        }
        let loaded=[FieldRunnerProfile(speed:60),FieldRunnerProfile(speed:60),FieldRunnerProfile(speed:60)]
        let ended=doublePlay(outs:1,before:loaded)
        XCTAssertEqual(ended.outsAdded,2);XCTAssertEqual(ended.runs,0);XCTAssertEqual(ended.rbi,0)
        XCTAssertTrue(ended.afterRunners.allSatisfy { $0 == nil });try ended.validate()
        let continuing=doublePlay(outs:0,before:loaded)
        XCTAssertEqual(continuing.outsAdded,2);XCTAssertEqual(continuing.runs,1);XCTAssertEqual(continuing.rbi,0)
        try continuing.validate()
    }
    func testDoublePlayBallWaitsAtPivotAndRunnersRetireAtDifferentTimes() throws {
        let p=doublePlay(),second=try XCTUnwrap(p.secondThrow)
        XCTAssertEqual(FieldNode.sample(p.ball,at:p.ballAt),DetailedFieldRules.bases[2])
        XCTAssertEqual(FieldNode.sample(p.ball,at:(p.controlAt+second.releaseAt)/2),DetailedFieldRules.bases[2])
        XCTAssertEqual(FieldNode.sample(p.ball,at:second.ballAt),DetailedFieldRules.bases[1])
        let middle=FieldNode.sample(p.ball,at:(second.releaseAt+second.ballAt)/2)
        XCTAssertEqual(middle.x,DetailedFieldRules.diagonal/2,accuracy:0.000000001)
        XCTAssertEqual(middle.y,DetailedFieldRules.diagonal*1.5,accuracy:0.000000001)
        XCTAssertEqual(p.runners.first { $0.from == 1 }?.retiredAt,p.controlAt)
        XCTAssertEqual(p.runners.first { $0.from == 0 }?.retiredAt,second.controlAt)
        XCTAssertLessThan(p.controlAt,second.releaseAt)
        XCTAssertEqual(p.decisionAt,second.controlAt)
        XCTAssertEqual(try JSONDecoder().decode(MatchDetailedPlay.self,from:JSONEncoder().encode(p)),p)
    }
    func testDoublePlayAllOccupanciesPreserveV1AndNeverAddMoreThanRemainingOuts() throws {
        var success=0,failed=0
        for mask in 0..<8 {
            let before=(0..<3).map { mask & (1 << $0) != 0 ? FieldRunnerProfile(speed:60) : nil }
            for outs in 0...2 { for x in [-20.0,-14,0,14,20] { for speed in [0.0,60,100] {
                let p=doublePlay(x,35,batterSpeed:speed,outs:outs,before:before)
                try p.validate();XCTAssertLessThanOrEqual(outs+p.outsAdded,3)
                let occupied=p.runners.filter { !$0.out && (1...3).contains($0.destination) }.map(\.destination)
                XCTAssertEqual(Set(occupied).count,occupied.count)
                if let second=p.secondThrow { if second.out {success += 1} else {failed += 1} }
                let old=doublePlay(x,35,batterSpeed:speed,outs:outs,before:before,enabled:false)
                XCTAssertEqual(old.version,1);XCTAssertNil(old.secondThrow);XCTAssertNil(old.outsBefore);XCTAssertNil(old.doublePlayGrounder)
                XCTAssertTrue(old.runners.allSatisfy { $0.retiredAt == nil });try old.validate()
            } } }
        }
        XCTAssertGreaterThan(success,0);XCTAssertGreaterThan(failed,0)
    }
    func testDoublePlayActualEngineRecordsBothRolesOutsRBIAndSummaryWithoutDuplicateXP() throws {
        for role in ["batter","pitcher"] {
            var observed=false
            for seed in 1...150 {
                var m=game(seed,role:role);m.detailedFieldVersion=2;m.fieldPlays=[]
                m.bases=[true,false,false];m.runnerProfiles=[FieldRunnerProfile(speed:60),nil,nil];m.outs=1
                if role == "pitcher" { m.line.pitchingOuts=1 }
                try m.advance(role == "pitcher" ? .pitch : .swing,pitchCode:role == "pitcher" ? "four-seam":nil)
                guard let p=m.fieldPlays?.first,p.secondThrow?.out == true else { continue }
                try m.validateDetailedField()
                XCTAssertEqual(p.outsAdded,2);XCTAssertEqual(p.rbi,0)
                let summary=MatchResultSummary(match:m,fatigueBefore:0,fatigueAfter:1)
                XCTAssertEqual(summary.metrics.first { $0.id == "doublePlays" }?.value,"1")
                if role == "pitcher" { XCTAssertEqual(m.line.pitchingOuts,3) }
                else { XCTAssertEqual(m.line.atBats,1);XCTAssertEqual(m.line.hits,0);XCTAssertEqual(m.line.rbi,0) }
                XCTAssertEqual(try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(m)),m)
                observed=true;break
            }
            XCTAssertTrue(observed,role)
        }
    }
    func testDoublePlayInvalidSecondThrowOrRetirementNeverFallsBackToSingleOut() throws {
        var p=doublePlay();p.outsBefore=2;XCTAssertThrowsError(try p.validate())
        p=doublePlay();p.doublePlayGrounder=false;XCTAssertThrowsError(try p.validate())
        p=doublePlay();p.version=1;XCTAssertThrowsError(try p.validate())
        p=doublePlay();p.runners[0].retiredAt = .nan;XCTAssertThrowsError(try p.validate())
    }
    private func fly(_ x:Double=0,_ y:Double=90,flight:Double=5.5,speed:Double=60,defense:Double=60,arm:Double=60,
                     outs:Int=0,before:[FieldRunnerProfile?]?=nil) -> MatchDetailedPlay {
        DetailedFieldRules.resolveFly(half:0,order:0,landing:FieldPoint(x:x,y:y),flight:flight,
            runners:before ?? [nil,nil,FieldRunnerProfile(speed:speed,own:true)],batter:FieldRunnerProfile(speed:60),outs:outs,
            stats:MatchFieldStats(version:3,speed:60,defense:defense,arm:arm,position:"CF",activeTraits:[],positionMastery:100),defending:true,ownBatter:false)
    }
    func testCaughtFlyShowsHeldRunnersAndTheFielderAboveTheCall() async throws {
        let runner = FieldRunnerProfile(speed: 60)
        let play = fly(outs: 2, before: [runner, runner, runner])
        try play.validate()
        XCTAssertTrue(play.fly?.caught == true)
        XCTAssertNil(play.targetRunner)
        XCTAssertEqual(play.outsAdded, 1)
        XCTAssertTrue(play.afterRunners.allSatisfy { $0 == nil })
        let original = try JSONDecoder().decode(MatchDetailedPlay.self, from: JSONEncoder().encode(play))
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 24,
                                         ownPosition: nil, throwingHand: "right", ownTeamFielding: false)
        for layout in [InplayFieldLayout.portrait, .wide] {
            let replay = InplayReplay.field(play)
            let routes = replay.backupRoutes
            let requests = await sprites.timelineRequests(for: replay, layout: layout, backupRoutes: routes)
            let images = await FieldRasterArt.prepare(try XCTUnwrap(requests))
            let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: try XCTUnwrap(images),
                scoreText: "11 : 6", stadium: .init(homeTeamID: "pro-stars"), backupRoutes: routes,
                layout: layout, hasInningBoard: true)
            await scene.preload()
            for reduced in [false, true] {
                scene.setReduced(reduced)
                scene.display(time: play.duration, finished: true)
                XCTAssertTrue(scene.resultVisible)
                let result = try XCTUnwrap(scene.childNode(withName: "//finalPlayResult"))
                let panel = result.calculateAccumulatedFrame()
                let frames = scene.actorFrames
                XCTAssertEqual(frames.count, 13)
                XCTAssertTrue(CGRect(origin: .zero, size: scene.size).contains(panel))
                for sprite in frames {
                    XCTAssertFalse(panel.intersects(sprite))
                }
                for (j, player) in play.runners.enumerated() where player.from > 0 {
                    let base = DetailedFieldRules.bases[player.from]
                    let foot = InplayFieldProjection.point(base, size: scene.size)
                    // Compare at the precision of the SpriteKit node after projection.
                    let actual = scene.actorPositions[j + 9]
                    XCTAssertEqual(Float(actual.x), Float(foot.x))
                    XCTAssertEqual(Float(actual.y), Float(scene.size.height - foot.y))
                    for i in 2...5 {
                        let defender = frames[i], held = frames[j + 9]
                        // Texture frames include transparent padding. Check their central silhouettes.
                        XCTAssertFalse(defender.insetBy(dx: defender.width * 0.24, dy: 0)
                            .intersects(held.insetBy(dx: held.width * 0.24, dy: 0)), "\(layout) \(i) \(player.from)")
                    }
                }
            }
        }
        let tag = fly(speed: 100)
        XCTAssertNotNil(tag.targetRunner)
        let actors = sprites.actors(tag, time: tag.controlAt, reduced: false, finished: true)
        XCTAssertTrue(actors.prefix(9).allSatisfy { $0.motion.waitingOffset == .zero })
        XCTAssertEqual(play, original)
    }

    func testFlyCatchAndTagHomeUseIndependentArrivalTimes() throws {
        let p=fly(speed:100)
        XCTAssertEqual(p.fly?.caught,true);XCTAssertEqual(p.fielder,7);XCTAssertEqual(p.targetBase,4)
        XCTAssertEqual(p.flight,5.5);XCTAssertEqual(p.fly?.reachAt ?? 0,0.34+17/5.8+0.2,accuracy:1e-9)
        XCTAssertEqual(p.controlAt,5.5+0.39+90/28.8+0.21,accuracy:1e-9)
        XCTAssertEqual(p.runnerAt ?? 0,5.5+0.18+27.43/9,accuracy:1e-9)
        XCTAssertFalse(p.force);XCTAssertFalse(p.out);XCTAssertEqual(p.outsAdded,1);XCTAssertEqual(p.runs,1)
        XCTAssertTrue(p.sacrificeFly);XCTAssertEqual(p.rbi,1);XCTAssertTrue(p.ownDefense);XCTAssertFalse(p.xpPlay.safe)
        try p.validate()
    }
    func testFlySpeedArmDefenseDetermineCatchHoldSafeAndTagOut() throws {
        let fast=fly(speed:100),caught=fly(speed:60),hold=fly(speed:0)
        XCTAssertFalse(fast.out);XCTAssertEqual(fast.runs,1)
        XCTAssertTrue(caught.out);XCTAssertEqual(caught.outsAdded,2);XCTAssertEqual(caught.runs,0)
        XCTAssertNil(hold.targetRunner);XCTAssertNotNil(hold.afterRunners[2])
        let weak=fly(speed:100,arm:0),strong=fly(speed:100,arm:100)
        XCTAssertNotNil(weak.targetRunner);XCTAssertTrue(strong.out)
        let low=fly(0,90,flight:3.5,defense:0),high=fly(0,90,flight:3.5,defense:100)
        XCTAssertEqual(low.fly?.caught,false);XCTAssertEqual(high.fly?.caught,true)
        for p in [fast,caught,hold,weak,strong,low,high] { try p.validate() }
    }
    func testFlyWaitsAtBagUntilCatchAndReplaysLoftAndSeparateRetirement() throws {
        let p=fly(speed:60),r=try XCTUnwrap(p.runners.first { $0.from == 3 })
        for t in [0,2.0,5.49,5.5] { XCTAssertEqual(FieldNode.sample(r.nodes,at:t),DetailedFieldRules.bases[3]) }
        XCTAssertEqual(p.runners.first { $0.from == 0 }?.retiredAt,p.flight)
        XCTAssertEqual(r.retiredAt,p.controlAt);XCTAssertLessThan(p.flight,p.controlAt)
        XCTAssertEqual(p.decisionAt,p.controlAt)
        XCTAssertEqual(FieldNode.sample(p.ball,at:p.flight),p.landing)
        XCTAssertEqual(FieldNode.sample(p.ball,at:p.ballAt),DetailedFieldRules.bases[4])
        XCTAssertEqual(try JSONDecoder().decode(MatchDetailedPlay.self,from:JSONEncoder().encode(p)),p)
    }
    func testFlyTwoOutCatchEndsInningAndInfieldDoesNotCreditSacrifice() throws {
        let loaded=[FieldRunnerProfile(speed:100),FieldRunnerProfile(speed:100),FieldRunnerProfile(speed:100)]
        let p=fly(outs:2,before:loaded)
        XCTAssertEqual(p.outsAdded,1);XCTAssertEqual(p.runs,0);XCTAssertNil(p.targetRunner)
        XCTAssertTrue(p.afterRunners.allSatisfy { $0 == nil });try p.validate()
        let pop=fly(0,18,flight:5,before:loaded)
        XCTAssertEqual(pop.fly?.caught,true);XCTAssertEqual(pop.fielder,0)
        XCTAssertFalse(pop.sacrificeFly);XCTAssertEqual(pop.runs,0);try pop.validate()
    }
    func testFlyAllOccupanciesNoForceCollisionOrMoreThanThreeOuts() throws {
        var tags=0,outsCount=0,drops=0
        for mask in 0..<8 { for outs in 0...2 { for y in [30.0,60,90,105] { for speed in [0.0,60,100] {
            let before=(0..<3).map { mask & (1 << $0) == 0 ? nil:FieldRunnerProfile(speed:speed) }
            let p=fly(0,y,flight:3.5,speed:speed,outs:outs,before:before)
            try p.validate();XCTAssertLessThanOrEqual(outs+p.outsAdded,3)
            let occupied=p.runners.filter { !$0.out && (1...3).contains($0.destination) }.map(\.destination)
            XCTAssertEqual(Set(occupied).count,occupied.count)
            if p.fly?.caught == true { XCTAssertFalse(p.force);if p.targetRunner != nil {tags += 1};if p.out {outsCount += 1} }
            else {drops += 1}
        } } } }
        XCTAssertGreaterThan(tags,0);XCTAssertGreaterThan(outsCount,0);XCTAssertGreaterThan(drops,0)
    }
    func testFlyActualEngineSacrificeIsPAWithoutABAndPreservesBothRolesOuts() throws {
        for role in ["batter","pitcher"] {
            var seen=false
            for seed in 1...1000 {
                var m=game(seed,role:role);m.detailedFieldVersion=3;m.fieldPlays=[]
                m.bases=[false,false,true];m.runnerProfiles=[nil,nil,FieldRunnerProfile(speed:100)];m.outs=0
                try m.advance(role == "pitcher" ? .pitch:.swing,pitchCode:role == "pitcher" ? "four-seam":nil)
                guard let p=m.fieldPlays?.first,p.sacrificeFly else {continue}
                try m.validateDetailedField();XCTAssertEqual(p.outsAdded,1)
                if role == "batter" {
                    XCTAssertEqual(m.line.plateAppearances,1);XCTAssertEqual(m.line.atBats,0);XCTAssertEqual(m.line.hits,0);XCTAssertEqual(m.line.rbi,1)
                    XCTAssertEqual(MatchResultSummary(match:m,fatigueBefore:0,fatigueAfter:0).metrics.first { $0.id == "sacrificeFlies" }?.value,"1")
                } else {XCTAssertEqual(m.line.pitchingOuts,1);XCTAssertEqual(m.line.hitsAllowed,0);XCTAssertEqual(m.line.runsAllowed,1)}
                XCTAssertEqual(try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(m)),m)
                seen=true;break
            }
            XCTAssertTrue(seen,role)
        }
    }
    func testFlyMalformedCatchVersionOrPrematureRunnerFailsValidation() throws {
        var p=fly();p.version=2;XCTAssertThrowsError(try p.validate())
        p=fly();p.fly=FieldFlyPlay(caught:true,reachAt:10);XCTAssertThrowsError(try p.validate())
        p=fly();p.outsBefore=2;XCTAssertThrowsError(try p.validate())
        p=fly();let i=try XCTUnwrap(p.runners.firstIndex { $0.from == 3 })
        p.runners[i].nodes[0]=FieldNode(at:0,point:DetailedFieldRules.bases[4]);XCTAssertThrowsError(try p.validate())
    }

    func testTagThirdOutIsTimePlayEarlierHomeRunCountsButLaterDoesNot() throws {
        let before=[nil,FieldRunnerProfile(speed:60),FieldRunnerProfile(speed:100)]
        let early=fly(40,90,flight:6,outs:1,before:before)
        XCTAssertEqual(early.fly?.caught,true);XCTAssertEqual(early.targetBase,3);XCTAssertTrue(early.out)
        XCTAssertEqual(early.outsAdded,2);XCTAssertEqual(early.runs,1);XCTAssertEqual(early.rbi,1)
        XCTAssertTrue(early.afterRunners.allSatisfy { $0 == nil });try early.validate()
        let late=fly(0,90,flight:5.5,outs:1,before:[nil,FieldRunnerProfile(speed:100),FieldRunnerProfile(speed:100)])
        XCTAssertEqual(late.targetBase,3);XCTAssertTrue(late.out);XCTAssertEqual(late.runs,0);try late.validate()
    }

    func testFlyReadyExactlyAtBallArrivalIsCatchAndOnlyOneSuccessfulXPEvent() throws {
        let reach=try XCTUnwrap(fly(before:[nil,nil,nil]).fly).reachAt
        let p=fly(flight:reach,before:[nil,nil,nil])
        XCTAssertEqual(p.fly?.caught,true);XCTAssertEqual(p.outsAdded,1)
        XCTAssertEqual(p.xpPlay.runnerTime,p.xpPlay.ballTime);XCTAssertEqual(p.xpPlay.caughtFly,true)
        XCTAssertFalse(p.xpPlay.safe);try p.validate()
    }

    func testSavedTagUpSafeAndOutRenderReadOnlyWithoutChangingLedger() throws {
        for speed in [60.0,100] {
            let original=try JSONEncoder().encode(fly(speed:speed))
            let play=try JSONDecoder().decode(MatchDetailedPlay.self,from:original)
            let renderer=ImageRenderer(content:DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),animated:false) {}
                .frame(width:390,height:300))
            renderer.scale=2
            let image=try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width,390);XCTAssertEqual(image.size.height,300)
            let attachment=XCTAttachment(image:image);attachment.name=speed == 60 ? "Tag up OUT saved board":"Tag up SAFE saved board"
            attachment.lifetime = .keepAlways;add(attachment)
            XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:original))
        }
    }

    func testV149CornerPopupsShowOutfieldBackupWithoutChangingTheCatch() throws {
        let runner = FieldRunnerProfile(speed: 60)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for (x, primary, backup, opposite) in [(-13.0, 4, 6, 8), (13.0, 2, 8, 6)] {
            let play = fly(x, 26, flight: 3.4, before: [nil, runner, nil])
            let original = try encoder.encode(play)
            try play.validate()
            XCTAssertEqual(play.fly?.caught, true)
            XCTAssertEqual(play.fielder, primary)
            XCTAssertNil(play.targetRunner)
            let routes = FieldBackupRoutes.make(play)
            let outfielder = try XCTUnwrap(routes[backup])
            let start = try XCTUnwrap(play.fielders[backup].first?.point)
            let last = try XCTUnwrap(outfielder.nodes.last)
            XCTAssertNil(routes[primary])
            XCTAssertNil(routes[opposite])
            XCTAssertEqual(outfielder.nodes.first?.point, start)
            XCTAssertEqual(outfielder.motion(at: 0).stage, .ready)
            XCTAssertEqual(outfielder.motion(at: play.flight * 0.45).stage, .run)
            XCTAssertLessThan(last.point.distance(to: play.landing), start.distance(to: play.landing))
            XCTAssertGreaterThan(last.point.y, play.landing.y, "Backup stays on the outfield side of the catch")
            XCTAssertGreaterThan(last.point.distance(to: play.landing), 3, "Backup does not collide with the catching fielder")
            XCTAssertLessThanOrEqual(last.at, play.duration)
            let center = try XCTUnwrap(routes[7])
            let centerStart = try XCTUnwrap(center.nodes.first?.point)
            let centerFinish = try XCTUnwrap(center.nodes.last?.point)
            XCTAssertGreaterThan((centerFinish.x - centerStart.x) * x, 0, "Center fielder fills behind the corner outfielder")
            XCTAssertGreaterThan(centerFinish.y, last.point.y, "The two backup fielders stay at different depths")
            let motion = FieldSpriteAnimation.motion(play, index: primary, time: play.flight)
            XCTAssertEqual(motion.stage, .catchBall)
            XCTAssertTrue(motion.airCatch)
            XCTAssertEqual(FieldNode.sample(play.fielders[primary], at: play.flight), play.landing)
            XCTAssertEqual(FieldNode.sample(play.ball, at: play.flight), play.landing)
            XCTAssertEqual(play.outsAdded, 1)
            XCTAssertEqual(try encoder.encode(play), original)
        }
        let thirdBase = fly(-13, 26, flight: 3.4, before: [nil, runner, nil])
        let shortstop = try XCTUnwrap(FieldBackupRoutes.make(thirdBase)[5]?.nodes.last?.point)
        XCTAssertLessThan(shortstop.distance(to: DetailedFieldRules.bases[3]), 3, "Shortstop covers beside the vacated bag")
    }

    func testV149BackupRespectsActiveThrowsAndExistingErrorRecovery() throws {
        let relay = relayFly()
        let cutoff = try XCTUnwrap(relay.relay)
        XCTAssertEqual(relay.fielder, 7)
        XCTAssertNotNil(relay.targetRunner)
        let relayRoutes = FieldBackupRoutes.make(relay)
        XCTAssertNil(relayRoutes[relay.fielder])
        XCTAssertNil(relayRoutes[cutoff.fielder])
        XCTAssertNil(relayRoutes[relay.receiver])
        XCTAssertTrue(relayRoutes[6] != nil || relayRoutes[8] != nil)

        let grounder = doublePlay()
        let second = try XCTUnwrap(grounder.secondThrow)
        let groundRoutes = FieldBackupRoutes.make(grounder)
        for participant in [grounder.fielder, grounder.receiver, second.receiver] {
            XCTAssertNil(groundRoutes[participant])
        }

        let error = misplay(relay, stage: 0, position: "CF")
        XCTAssertNotNil(error.misplay)
        let errorRoutes = FieldBackupRoutes.make(error)
        let errorRecovery = try XCTUnwrap(error.misplay)
        for participant in [error.fielder, errorRecovery.fielder, errorRecovery.recoverer, error.receiver, cutoff.fielder] {
            XCTAssertNil(errorRoutes[participant], "Support cannot replace a catch, throw or recovery participant")
        }
        if let miss = FieldMisplayAnimation.missedReception(error) { XCTAssertNil(errorRoutes[miss.fielder]) }
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 27, ownPosition: "CF", throwingHand: "right", ownTeamFielding: true)
        let recovery = try XCTUnwrap(error.misplay)
        let actors = InplayReplay.field(error).actors(sprites, time: recovery.recoveredAt, reduced: false, finished: false)
        XCTAssertEqual(actors[recovery.recoverer].point, FieldNode.sample(error.fielders[recovery.recoverer], at: recovery.recoveredAt))
        XCTAssertEqual(FieldNode.sample(error.ball, at: recovery.recoveredAt), recovery.loosePoint)
    }

    func testV149ThirdBasePopupBackupAppearsInPreparedSpriteKitFrames() async throws {
        let play = fly(-13, 26, flight: 3.4, before: [nil, FieldRunnerProfile(speed: 60), nil])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let original = try encoder.encode(play)
        let replay = InplayReplay.field(play)
        let backupRoutes = replay.backupRoutes
        let appearance = PlayerAppearance(kit: 1).wearing(teamID: "kbo-3")
        let sprites = FieldReplaySprites(appearance: appearance, jerseyNumber: 27, ownPosition: "3B", throwingHand: "right", ownTeamFielding: true)
        let planned = await sprites.requests(duration: replay.duration, reduced: false, actorsAt: {
            replay.actors(sprites, time: $0, reduced: false, finished: false, backupRoutes: backupRoutes)
        })
        let requests = try XCTUnwrap(planned)
        let generated = await FieldRasterArt.prepare(requests)
        let prepared = try XCTUnwrap(generated)
        let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: prepared, scoreText: "H 0 : 0 A", stadium: .legacy)
        await scene.preload()
        let view = SKView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        view.presentScene(scene)
        defer { view.presentScene(nil) }
        let route = try XCTUnwrap(backupRoutes[6])
        let actorIDs = scene.actorIDs
        for (phase, time) in [("initial", 0.0), ("backup", play.flight * 0.45), ("catch", play.flight)] {
            scene.display(time: time, finished: false)
            XCTAssertEqual(scene.actorIDs, actorIDs)
            let expected = InplayFieldProjection.point(FieldNode.sample(route.nodes, at: time), size: scene.size)
            XCTAssertEqual(scene.actorPositions[6].x, expected.x, accuracy: 0.0001)
            XCTAssertEqual(scene.actorPositions[6].y, scene.size.height - expected.y, accuracy: 0.0001)
            let primary = InplayFieldProjection.point(FieldNode.sample(play.fielders[4], at: time), size: scene.size)
            XCTAssertEqual(scene.actorPositions[4].x, primary.x, accuracy: 0.0001)
            XCTAssertEqual(scene.actorPositions[4].y, scene.size.height - primary.y, accuracy: 0.0001)
            let ball = FieldBallPresentation.point(play, time: time, size: scene.size, leftIndex: nil)
            XCTAssertEqual(scene.ballPosition.x, ball.x, accuracy: 0.0001)
            XCTAssertEqual(scene.ballPosition.y, scene.size.height - ball.y, accuracy: 0.0001)
            XCTAssertFalse(scene.resultVisible)
            let image = try XCTUnwrap(view.texture(from: scene)?.cgImage())
            let attachment = XCTAttachment(image: UIImage(cgImage: image))
            attachment.name = "v149-third-base-popup-\(phase)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        scene.setReduced(true)
        scene.display(time: play.flight * 0.45, finished: false)
        let reduced = InplayFieldProjection.point(FieldNode.sample(route.nodes, at: play.flight * 0.45), size: scene.size)
        XCTAssertEqual(scene.actorPositions[6].x, reduced.x, accuracy: 0.0001)
        XCTAssertEqual(scene.actorPositions[6].y, scene.size.height - reduced.y, accuracy: 0.0001)
        XCTAssertEqual(scene.fallbackTextures, 0)
        XCTAssertEqual(try encoder.encode(play), original)
    }

    private func relayFly(_ x:Double=0,_ y:Double=100,outs:Int=0,speed:Double=100,defense:Double=60,arm:Double=60,
                          position:String="2B",enabled:Bool=true,before:[FieldRunnerProfile?]?=nil) -> MatchDetailedPlay {
        DetailedFieldRules.resolveFly(half:0,order:0,landing:FieldPoint(x:x,y:y),flight:7,
            runners:before ?? [nil,nil,FieldRunnerProfile(speed:speed)],batter:FieldRunnerProfile(speed:60),outs:outs,
            stats:MatchFieldStats(version:3,speed:60,defense:defense,arm:arm,position:position,activeTraits:[],positionMastery:100),
            defending:true,ownBatter:false,relayEnabled:enabled)
    }
    func testRelayIndependentTwoLegTimesAndDirectComparison() throws {
        let p=relayFly(),r=try XCTUnwrap(p.relay)
        let leg=50/28.8*1.125
        XCTAssertEqual(p.fielder,7);XCTAssertEqual(r.fielder,3);XCTAssertEqual(p.targetBase,4)
        XCTAssertEqual(p.releaseAt,7.39,accuracy:1e-9)
        XCTAssertEqual(r.receiveAt,7.39+leg,accuracy:1e-9)
        XCTAssertEqual(r.releaseAt,7.39+leg+0.39,accuracy:1e-9)
        XCTAssertEqual(p.controlAt,7.39+2*leg+0.39+0.21,accuracy:1e-9)
        XCTAssertEqual(r.directAt,7.39+100/28.8*1.75+0.21,accuracy:1e-9)
        XCTAssertLessThan(p.controlAt,r.directAt);XCTAssertTrue(r.ownThrower);XCTAssertTrue(p.ownParticipation)
        XCTAssertFalse(p.ownDefense);XCTAssertNil(p.secondThrow);try p.validate()
    }
    func testRelayCutoffArmDefenseAndShortDistanceCanChooseDirect() throws {
        let weak=relayFly(defense:0,arm:0),strong=relayFly(defense:100,arm:100)
        XCTAssertNotNil(strong.relay)
        XCTAssertLessThan(strong.controlAt,weak.controlAt)
        let short=relayFly(0,65,before:[FieldRunnerProfile(speed:100),nil,nil])
        XCTAssertNil(short.relay);try short.validate()
        let weakOutfield=relayFly(0,66,arm:0,position:"CF"),strongOutfield=relayFly(0,66,arm:100,position:"CF")
        XCTAssertNotNil(weakOutfield.relay);XCTAssertNil(strongOutfield.relay)
        XCTAssertFalse(weakOutfield.out);XCTAssertTrue(strongOutfield.out)
        try weakOutfield.validate();try strongOutfield.validate()
        let old=relayFly(enabled:false)
        XCTAssertEqual(old.version,3);XCTAssertNil(old.relay);try old.validate()
    }
    func testRelayBallHoldsAtCutoffAndPlayersReachBeforeReceiving() throws {
        let p=relayFly(),r=try XCTUnwrap(p.relay)
        XCTAssertEqual(FieldNode.sample(p.ball,at:r.receiveAt),r.point)
        XCTAssertEqual(FieldNode.sample(p.ball,at:(r.receiveAt+r.releaseAt)/2),r.point)
        XCTAssertEqual(FieldNode.sample(p.ball,at:p.ballAt),DetailedFieldRules.bases[4])
        XCTAssertEqual(FieldNode.sample(p.fielders[r.fielder],at:r.receiveAt),r.point)
        XCTAssertLessThanOrEqual(r.readyAt,r.receiveAt)
        XCTAssertEqual(p,try JSONDecoder().decode(MatchDetailedPlay.self,from:JSONEncoder().encode(p)))
    }
    func testRelayAllOccupanciesGroundFlyAndOutsKeepSingleRaceAndThirdOutRules() throws {
        var relayCount=0,direct=0,outCount=0
        for mask in 0..<8 { for outs in 0...2 { for x in [-45.0,0,45] { for speed in [30.0,60,100] {
            let before=(0..<3).map { mask & (1 << $0) == 0 ? nil:FieldRunnerProfile(speed:speed) }
            for fly in [false,true] {
                let p=fly ? relayFly(x,100,outs:outs,speed:speed,before:before) : DetailedFieldRules.resolve(half:0,order:0,
                    landing:FieldPoint(x:x,y:95),flight:2,runners:before,batter:FieldRunnerProfile(speed:speed),outs:outs,stats:nil,
                    defending:false,ownBatter:true,doublePlayEnabled:true,groundBall:false,relayEnabled:true)
                try p.validate();XCTAssertLessThanOrEqual(outs+p.outsAdded,3)
                if let r=p.relay {relayCount += 1;XCTAssertLessThan(p.controlAt,r.directAt);XCTAssertNil(p.secondThrow)} else {direct += 1}
                if p.out {outCount += 1}
                let occupied=p.runners.filter { !$0.out && (1...3).contains($0.destination) }.map(\.destination)
                XCTAssertEqual(Set(occupied).count,occupied.count)
            }
        } } } }
        XCTAssertGreaterThan(relayCount,0);XCTAssertGreaterThan(direct,0);XCTAssertGreaterThan(outCount,0)
    }
    func testRelayActualEngineBothRolesResumeAndSingleEvents() throws {
        for role in ["batter","pitcher"] {
            var m=game(42,role:role);m.detailedFieldVersion=4;m.fieldPlays=[];m.runnerProfiles=[nil,nil,nil]
            var single=m;try m.advance(.automatic)
            while !single.completed {try single.advance(role == "batter" ? .swing:.pitch,pitchCode:role == "pitcher" ? "four-seam":nil)}
            XCTAssertEqual(single,m);try m.validateDetailedField()
            XCTAssertTrue(m.fieldPlays?.contains { $0.relay != nil } == true)
            XCTAssertEqual(Set(m.fieldPlays?.map(\.eventID) ?? []).count,m.fieldPlays?.count)
            XCTAssertEqual(m,try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(m)))
        }
    }
    func testRelayInvalidVersionTimingOrNodeCannotSilentlyBecomeDirect() throws {
        var p=relayFly();p.version=3;XCTAssertThrowsError(try p.validate())
        p=relayFly();let r=try XCTUnwrap(p.relay)
        p.relay=FieldRelay(fielder:r.fielder,point:r.point,readyAt:r.receiveAt+1,receiveAt:r.receiveAt,releaseAt:r.releaseAt,
            directAt:r.directAt,ownThrower:r.ownThrower,traits:r.traits,positionDelay:r.positionDelay)
        XCTAssertThrowsError(try p.validate())
        p=relayFly();p.relay=FieldRelay(fielder:p.receiver,point:r.point,readyAt:r.readyAt,receiveAt:r.receiveAt,releaseAt:r.releaseAt,
            directAt:r.directAt,ownThrower:false,traits:[],positionDelay:0);XCTAssertThrowsError(try p.validate())
    }
    private func captureRelay(_ play: MatchDetailedPlay, at times: [Double], name: (Int) -> String) async throws {
        let replay = InplayReplay.field(play)
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 1, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: nil)
        // ImageRenderer does not run the replay board's async preparation or host its SKView.
        let preparation = FieldReplayPreparation(replay: replay, sprites: sprites)
        let result = await preparation.images(for: replay.eventID)
        let prepared = try XCTUnwrap(result)
        XCTAssertFalse(prepared.images.isEmpty)
        let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: prepared,
                                     scoreText: "IN PLAY", backupRoutes: preparation.backupRoutes)
        await scene.preload()
        let view = SKView(frame: CGRect(origin: .zero, size: scene.size))
        view.presentScene(scene)
        defer { view.presentScene(nil) }
        let ids = scene.actorIDs
        for (index, time) in times.enumerated() {
            scene.display(time: time, finished: time >= play.duration)
            XCTAssertEqual(scene.actorIDs, ids)
            XCTAssertGreaterThanOrEqual(scene.visibleActorCount, play.fielders.count)
            XCTAssertTrue(scene.ballVisible)
            let ball = FieldBallPresentation.point(play, time: time, size: scene.size, leftIndex: nil)
            XCTAssertEqual(scene.ballPosition.x, ball.x, accuracy: 0.001)
            XCTAssertEqual(scene.ballPosition.y, scene.size.height - ball.y, accuracy: 0.001)
            let image = try XCTUnwrap(view.texture(from: scene)?.cgImage())
            let shot = XCTAttachment(image: UIImage(cgImage: image))
            shot.name = name(index)
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    func testSavedRelayBoardRendersReadOnly() async throws {
        let play = relayFly(), data = try JSONEncoder().encode(play)
        let saved = try JSONDecoder().decode(MatchDetailedPlay.self, from: data)
        try await captureRelay(saved, at: [saved.duration]) { _ in "Relay saved board" }
        XCTAssertEqual(saved, play)
    }

    private func misplay(_ clean:MatchDetailedPlay,stage:Int,position:String="SS",defense:Double=60,arm:Double=60) -> MatchDetailedPlay {
        var draws=Array(repeating:0.999999,count:7);draws[stage]=0
        return FieldMisplayRules.applying(to:clean,stats:MatchFieldStats(version:3,speed:60,defense:defense,arm:arm,position:position,activeTraits:[],positionMastery:100),defending:true,draws:draws)
    }
    func testMisplayProbabilityUsesDefenseArmAndSafeHandsIndependently() throws {
        XCTAssertEqual(FieldMisplayRules.probability(kind:.fielding,defense:60,arm:0,distance:0,traits:[]),0.0148,accuracy:1e-12)
        XCTAssertEqual(FieldMisplayRules.probability(kind:.throwing,defense:0,arm:60,distance:90,traits:[]),0.0274,accuracy:1e-12)
        XCTAssertLessThan(FieldMisplayRules.probability(kind:.fielding,defense:100,arm:0,distance:0,traits:[]),FieldMisplayRules.probability(kind:.fielding,defense:0,arm:100,distance:0,traits:[]))
        XCTAssertLessThan(FieldMisplayRules.probability(kind:.throwing,defense:0,arm:100,distance:70,traits:[]),FieldMisplayRules.probability(kind:.throwing,defense:100,arm:0,distance:70,traits:[]))
        XCTAssertEqual(FieldMisplayRules.probability(kind:.fielding,defense:60,arm:0,distance:0,traits:[.safeHands]),0.0148*0.7,accuracy:1e-12)
        let clean=doublePlay();var draws=Array(repeating:0.999999,count:7);draws[0]=0.01
        func apply(_ defense:Double) -> MatchDetailedPlay {FieldMisplayRules.applying(to:clean,stats:MatchFieldStats(speed:60,defense:defense,arm:60,position:"SS"),defending:true,draws:draws)}
        XCTAssertNotNil(apply(0).misplay);XCTAssertNil(apply(100).misplay)
    }
    func testDroppedFlyRemovesCatchForcesLoadedRunnersWithoutHitRBIOrSacrifice() throws {
        for outs in [0,2] {
            let clean=fly(outs:outs,before:[FieldRunnerProfile(speed:60),FieldRunnerProfile(speed:60),FieldRunnerProfile(speed:60)])
            let p=misplay(clean,stage:0,position:"CF"),e=try XCTUnwrap(p.misplay)
            XCTAssertEqual(e.kind,.fielding);XCTAssertEqual(p.outsAdded,0);XCTAssertEqual(p.hitBases,0)
            XCTAssertTrue(e.reachedOnError);XCTAssertFalse(p.sacrificeFly);XCTAssertEqual(p.rbi,0)
            XCTAssertTrue(p.afterRunners.allSatisfy {$0 != nil});XCTAssertEqual(p.runs,1)
            XCTAssertTrue(p.xpPlay.safe);XCTAssertEqual(p.xpPlay.failedFielding,true);try p.validate()
        }
    }
    func testBadThrowPreservesOrdinaryHitAndSeparatesExtraBases() throws {
        let clean=DetailedFieldRules.resolve(half:0,order:0,landing:FieldPoint(x:-45,y:90),flight:2,runners:[nil,nil,nil],batter:FieldRunnerProfile(speed:100),outs:0,stats:nil,defending:false,ownBatter:true,doublePlayEnabled:true,groundBall:false,relayEnabled:true)
        let p=misplay(clean,stage:1,position:"LF"),e=try XCTUnwrap(p.misplay)
        XCTAssertEqual(e.kind,.throwing);XCTAssertEqual(p.hitBases,clean.hitBases);XCTAssertGreaterThan(p.hitBases,0)
        XCTAssertFalse(e.reachedOnError);XCTAssertFalse(e.extraBases.isEmpty);XCTAssertEqual(p.rbi,min(clean.rbi,p.runs));try p.validate()
        XCTAssertNil(FieldReplayPresentation.confirmedHitLabel(p), "An acknowledged hit can still need the complete error ruling")
        let batter = try XCTUnwrap(p.runners.first { $0.from == 0 })
        XCTAssertNil(FieldReplayPresentation.hitSafeBase(p, time: batter.arrival, finished: false))
    }
    func testPivotBadThrowKeepsSecondBaseOutAndOnlyOneXPEvent() throws {
        let clean=doublePlay(position:"2B",outs:1),p=misplay(clean,stage:5,position:"2B"),e=try XCTUnwrap(p.misplay)
        XCTAssertEqual(p.outsAdded,1);XCTAssertEqual(p.runners.first {$0.from == 1}?.out,true)
        XCTAssertEqual(p.runners.first {$0.from == 0}?.out,false);XCTAssertNil(p.secondThrow)
        XCTAssertEqual(p.hitBases,0);XCTAssertEqual(p.rbi,0);XCTAssertTrue(e.ownError)
        XCTAssertTrue(p.ownParticipation);XCTAssertTrue(p.xpPlay.safe);try p.validate()
    }
    func testFieldingLedgerCreditsCompletedDoublePlayAndLaterReceiverError() throws {
        let roster = MatchNPCFielders.make(year: 2026, competition: "highschool", homeID: "home", awayID: "away")
        var game = CareerMatch(random: 1, isHome: true, role: "league", appearance: false, contact: 60,
                               power: 60, discipline: 60, mastery: [:])
        game.npcAttack = MatchNPCAttack.makeComplete(roster: roster)
        game.detailedFieldVersion = 5
        game.fieldPlays = []
        let initial = try XCTUnwrap(MatchPlayerRecords.make(match: game, careerID: UUID(), fixtureID: "fielding",
                                                            trackFielding: true))
        let clean = doublePlay(batterSpeed: 0)
        let failed = misplay(clean, stage: 6, position: "1B")
        XCTAssertEqual(clean.outsAdded, 2)
        XCTAssertEqual(failed.outsAdded, 1)
        XCTAssertEqual(try XCTUnwrap(failed.misplay).fielder, 2)

        func score(_ play: MatchDetailedPlay) throws -> [String: MatchFieldingRecord] {
            var records = initial
            records.recordPitch(home: true, relief: false)
            records.recordPlate(home: false, order: 0, battingRelief: false, pitchingRelief: false,
                                result: "삼진", play: nil, runs: 0, outsAdded: 1, rbi: 0, responsible: [])
            records.recordPitch(home: true, relief: false)
            records.recordPlate(home: false, order: 1, battingRelief: false, pitchingRelief: false,
                                result: play.misplay == nil ? "범타" : "실책 출루", play: play, runs: 0,
                                outsAdded: play.outsAdded, rbi: 0, responsible: [], cleanFieldingPlay: clean)
            let reopened = try JSONDecoder().decode(MatchPlayerRecords.self, from: JSONEncoder().encode(records))
            let fielding = try XCTUnwrap(reopened.home.fielding)
            XCTAssertEqual(fielding.reduce(0) { $0 + $1.putouts }, reopened.home.pitchingTotal.outs)
            return Dictionary(uniqueKeysWithValues: fielding.filter { $0.position != "P" }.map { ($0.position, $0) })
        }
        let completed = try score(clean)
        XCTAssertEqual(completed["C"]?.putouts, 1)
        XCTAssertEqual(completed["SS"]?.assists, 1)
        XCTAssertEqual(completed["2B"]?.putouts, 1)
        XCTAssertEqual(completed["2B"]?.assists, 1)
        XCTAssertEqual(completed["1B"]?.putouts, 1)
        let afterError = try score(failed)
        XCTAssertEqual(afterError["C"]?.putouts, 1)
        XCTAssertEqual(afterError["SS"]?.assists, 1)
        XCTAssertEqual(afterError["2B"]?.putouts, 1)
        XCTAssertEqual(afterError["2B"]?.assists, 1)
        XCTAssertEqual(afterError["1B"]?.putouts, 0)
        XCTAssertEqual(afterError["1B"]?.errors, 1)
    }
    func testRelayBadThrowKeepsEarlierFlyOutAndDoesNotRewardFailedCutoff() throws {
        let clean=relayFly(before:[FieldRunnerProfile(speed:60),nil,FieldRunnerProfile(speed:100)])
        let p=misplay(clean,stage:3,position:"2B"),e=try XCTUnwrap(p.misplay)
        XCTAssertEqual(p.outsAdded,1);XCTAssertEqual(p.runners.first {$0.from == 0}?.out,true)
        XCTAssertFalse(e.extraBases.isEmpty);XCTAssertTrue(e.ownError);XCTAssertTrue(p.ownParticipation);XCTAssertTrue(p.xpPlay.safe)
        XCTAssertEqual(p.rbi,min(clean.rbi,p.runs));try p.validate()
    }
    func testMisplayGridKeepsOccupancyPriorOutsAndStoredNodeOrder() throws {
        var seen=Set<Int>()
        for mask in 0..<8 {for outs in 0...2 {for x in [-35.0,0,35] {for speed in [20.0,60,100] {
            let before=(0..<3).map { mask & (1 << $0) == 0 ? nil:FieldRunnerProfile(speed:speed) }
            let clean=DetailedFieldRules.resolve(half:0,order:0,landing:FieldPoint(x:x,y:35),flight:1,runners:before,batter:FieldRunnerProfile(speed:speed),outs:outs,stats:nil,defending:false,ownBatter:true,doublePlayEnabled:true,groundBall:true,relayEnabled:true)
            for stage in FieldMisplayRules.opportunities(clean).map(\.stage) {
                let p=misplay(clean,stage:stage);try p.validate()
                if let e=p.misplay {seen.insert(e.stage);XCTAssertLessThan(outs+p.outsAdded,3);XCTAssertTrue(e.extraBases.allSatisfy {$0.value > 0 && $0.value <= ($0.key == 0 ? 2:1)})}
                let occupied=p.runners.filter {!$0.out && (1...3).contains($0.destination)}.map(\.destination)
                XCTAssertEqual(Set(occupied).count,occupied.count)
                XCTAssertEqual(p,try JSONDecoder().decode(MatchDetailedPlay.self,from:JSONEncoder().encode(p)))
            }
        }}}}
        XCTAssertTrue(seen.contains(0));XCTAssertTrue(seen.contains(1));XCTAssertTrue(seen.contains(4))
    }
    func testMisplayActualEngineBothRolesDirectAutomaticAndRecordCounts() throws {
        for role in ["batter","pitcher"] {
            var m=game(42,role:role);m.detailedFieldVersion=5;m.fieldPlays=[];m.runnerProfiles=[nil,nil,nil]
            var single=m;try m.advance(.automatic)
            while !single.completed {try single.advance(role == "batter" ? .swing:.pitch,pitchCode:role == "pitcher" ? "four-seam":nil)}
            XCTAssertEqual(single,m);try m.validateDetailedField()
            let plays=try XCTUnwrap(m.fieldPlays);XCTAssertTrue(plays.contains {$0.misplay != nil})
            let summary=MatchResultSummary(match:m,fatigueBefore:0,fatigueAfter:1)
            XCTAssertEqual(summary.metrics.first {$0.id == "fieldingErrors"}?.value,String(plays.filter {$0.misplay?.ownError == true}.count))
            XCTAssertEqual(m,try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(m)))
        }
    }
    func testMisplayDrawsReplayExactlyAndHarmlessFumbleDoesNotInventError() throws {
        let clean=doublePlay(),a=misplay(clean,stage:1),b=misplay(clean,stage:1)
        XCTAssertEqual(a,b)
        let ended=relayFly(outs:2),p=misplay(ended,stage:1)
        XCTAssertNil(p.misplay);XCTAssertEqual(p,ended)
    }
    func testMisplayMalformedVersionOrOccupancyFailsWithoutDroppingEvent() throws {
        var p=misplay(doublePlay(),stage:1);p.version=4;XCTAssertThrowsError(try p.validate())
        p=misplay(doublePlay(),stage:1);p.runners.append(p.runners[0]);XCTAssertThrowsError(try p.validate())
        p=misplay(doublePlay(),stage:1);p.runners[0].nodes.append(FieldNode(at:.nan,point:FieldPoint(x:0,y:0)));XCTAssertThrowsError(try p.validate())
    }
    func testSavedFieldingAndThrowingErrorBoardsRenderReadOnly() throws {
        for stage in [0,1] {
            let p=misplay(doublePlay(),stage:stage),data=try JSONEncoder().encode(p)
            let renderer=ImageRenderer(content:DetailedFieldReplayBoard(play:p,appearance:PlayerAppearance(),animated:false) {}.frame(width:390,height:320));renderer.scale=2
            let image=try XCTUnwrap(renderer.uiImage),a=XCTAttachment(image:image)
            a.name=stage == 0 ? "Fielding error saved board":"Throwing error saved board";a.lifetime = .keepAlways;add(a)
            XCTAssertEqual(p,try JSONDecoder().decode(MatchDetailedPlay.self,from:data))
        }
    }

    func testErrorCallMeansBaseballMisplayWithTeamPositionAndScoringExplanation() throws {
        for stage in [0,1] {
            let play=misplay(doublePlay(),stage:stage),saved=try JSONEncoder().encode(play)
            let error=try XCTUnwrap(play.misplay)
            XCTAssertEqual(FieldReplayPresentation.resultTitle(play),stage == 0 ? "포구 실책":"악송구")
            for own in [true,false] {
                let detail=try XCTUnwrap(FieldReplayPresentation.errorDetail(play,ownTeamFielding:own))
                XCTAssertTrue(detail.hasPrefix(own ? "우리 팀":"상대 팀"))
                XCTAssertTrue(detail.contains(error.reachedOnError ? "안타 제외":error.ordinaryHitBases>0 ? "안타 인정":error.extraBases.isEmpty ? "주자 생존":"추가 진루"))
            }
            XCTAssertEqual(FieldSpriteAnimation.throwsIn(play).first?.fielder,error.recoverer)
            XCTAssertEqual(FieldSpriteAnimation.motion(play,index:error.recoverer,time:play.releaseAt).stage,.release)
            let recovery=FieldSpriteAnimation.motion(play,index:error.recoverer,time:error.recoveredAt)
            XCTAssertFalse(recovery.airCatch);XCTAssertFalse(recovery.chestCatch)
            XCTAssertEqual(FieldReplayPresentation.phase(play,time:error.at,finished:false),stage == 0 ? "포구 놓침 · 공 이탈":"빗나간 송구 · 수신 시도")
            XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:saved))
        }
        XCTAssertNil(FieldReplayPresentation.errorDetail(doublePlay(),ownTeamFielding:true))
        XCTAssertFalse(FieldReplayPresentation.resultTitle(doublePlay()).contains("실책"))
    }

    func testAllReceiveAndThrowPosesAreSingleOpaqueFramesWithMatchingContacts() throws {
        for kind in ["fielder","catcher"] {for facing in FieldFacing.allCases {for left in [false,true] {
            for stage in [FieldSpriteStage.catchBall,.gather,.windup,.release,.followThrough] {for progress in [0.0,0.25,0.49,0.5,0.75,1] {
                let motion=FieldSpriteMotion(facing:facing,stage:stage,progress:progress,willThrow:true)
                let frames=FieldRasterArt.samples(motion,kind:kind,left:left)
                XCTAssertEqual(frames.count,1);XCTAssertEqual(frames.first?.weight,1)
                let sample=try XCTUnwrap(frames.first),f=sample.frame
                let anchor=stage == .release ? f.hand:f.glove
                let actual=try XCTUnwrap(FieldRasterArt.contact(motion,kind:kind,left:left,hand:stage == .release))
                XCTAssertEqual(actual.x,(anchor[0]-f.pivot[0])*sample.unit*(sample.mirrored ? -1:1),accuracy:0.00001)
                XCTAssertEqual(actual.y,(anchor[1]-f.pivot[1])*sample.unit,accuracy:0.00001)
            }}
        }}}
        let ground=FieldRasterArt.samples(.init(facing:.south,stage:.catchBall,progress:1),kind:"fielder",left:false)
        let chest=FieldRasterArt.samples(.init(facing:.south,stage:.catchBall,progress:1,chestCatch:true),kind:"fielder",left:false)
        let air=FieldRasterArt.samples(.init(facing:.south,stage:.catchBall,progress:1,airCatch:true),kind:"fielder",left:false)
        XCTAssertEqual(ground.first?.frame.action,"catch");XCTAssertEqual(chest.first?.frame.action,"gather");XCTAssertEqual(air.first?.frame.action,"airCatch")
    }

    func testCatcherStrideAndOpaqueThrowContactSheetRenders() throws {
        let view=Canvas {context,_ in
            for row in 0..<3 {for col in 0..<8 {
                let motion=FieldSpriteMotion(facing:FieldFacing.allCases[col],stage:row == 0 ? .run:row == 1 ? .windup:.catchBall,progress:0.6,gait:Double(col)*0.8,chestCatch:row == 2)
                FieldRasterArt.draw(in:context,at:CGPoint(x:35+col*65,y:70+row*85),scale:1.7,motion:motion,kind:row == 0 ? "catcher":"fielder",kit:0x316841,skin:0xba7750,hair:0x382416,number:47,left:false,selected:false,out:false)
            }}
        }.frame(width:540,height:280).background(GameTheme.board)
        let image=try XCTUnwrap(ImageRenderer(content:view).uiImage)
        let attachment=XCTAttachment(image:image);attachment.name="Opaque catcher stride chest receive and throw poses";attachment.lifetime = .keepAlways;add(attachment)
    }

    func testMisplayRestartsWaitingCheetahRunnerEarlierWithoutChangingSpeed() throws {
        func play(_ traits:[PlayerTrait]) -> MatchDetailedPlay {
            let clean=relayFly(before:[FieldRunnerProfile(speed:60,traits:traits,own:true),nil,FieldRunnerProfile(speed:100)])
            return misplay(clean,stage:3,position:"2B")
        }
        let plain=play([]),fast=play([.cheetah])
        XCTAssertNotNil(plain.misplay);XCTAssertNotNil(fast.misplay)
        let a=try XCTUnwrap(plain.runners.first {$0.from == 1}),b=try XCTUnwrap(fast.runners.first {$0.from == 1})
        XCTAssertEqual(a.profile.speed,b.profile.speed);XCTAssertEqual(a.destination,b.destination)
        XCTAssertLessThan(b.arrival,a.arrival);try fast.validate()
    }

    func testFieldPresentationWithholdsOutcomeUntilResolvedWithoutMutatingReplay() throws {
        for play in [doublePlay(), fly(), relayFly()] {
            let data=try JSONEncoder().encode(play)
            for time in [0,play.pickupAt,play.releaseAt,play.controlAt,play.duration] {
                let phase=FieldReplayPresentation.phase(play,time:time,finished:false)
                for spoiler in ["아웃","세이프","안타","OUT","SAFE"] {XCTAssertFalse(phase.contains(spoiler))}
                XCTAssertNotEqual(phase,play.summary)
            }
            XCTAssertEqual(FieldReplayPresentation.phase(play,time:play.duration,finished:true),play.summary)
            XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:data))
        }
    }

    func testHitPresentationLabelsTheResultAndMarksOnlyTheBattersDestinationAtArrival() throws {
        for (scenario, base, label) in [(FieldVerificationScenario.single, 1, "안타"), (.doubleHit, 2, "2루타")] {
            let play = try scenario.make(ownBatter: true)
            let batter = try XCTUnwrap(play.runners.first { $0.from == 0 })
            let arrival = try XCTUnwrap(batter.arrival(at: base))
            let ruling = play.targetRunner == 0 ? max(arrival, play.decisionAt) : arrival
            XCTAssertEqual(play.hitBases, base)
            XCTAssertEqual(batter.destination, base)
            XCTAssertFalse(batter.out)
            XCTAssertEqual(FieldReplayPresentation.confirmedHitLabel(play), label)

            if base == 2 {
                let firstBaseArrival = try XCTUnwrap(batter.arrival(at: 1))
                XCTAssertNil(FieldReplayPresentation.hitSafeBase(play, time: firstBaseArrival, finished: false))
            }
            XCTAssertNil(FieldReplayPresentation.hitSafeBase(play, time: arrival - 0.001, finished: false))
            XCTAssertNil(FieldReplayPresentation.hitSafeBase(play, time: ruling - 0.001, finished: false))
            XCTAssertEqual(FieldReplayPresentation.hitSafeBase(play, time: ruling, finished: false), base)
            XCTAssertEqual(FieldReplayPresentation.hitSafeBase(play, time: ruling + 0.1, finished: false), base)
            XCTAssertNil(FieldReplayPresentation.hitSafeBase(play, time: ruling + 1, finished: false))
            XCTAssertNil(FieldReplayPresentation.hitSafeBase(play, time: play.duration, finished: true))
        }
    }

    func testHitPresentationDoesNotTurnAnOutOrReachedOnErrorIntoAHit() throws {
        let out = try FieldVerificationScenario.groundOut.make(ownBatter: true)
        XCTAssertTrue(out.out)
        let basesLoaded = Array(repeating: Optional(FieldRunnerProfile(speed: 60)), count: 3)
        let reachedOnError = misplay(fly(before: basesLoaded), stage: 0, position: "CF")
        XCTAssertEqual(reachedOnError.misplay?.reachedOnError, true)
        let batter = try XCTUnwrap(reachedOnError.runners.first { $0.from == 0 })
        XCTAssertFalse(batter.out)

        for play in [out, reachedOnError] {
            XCTAssertNil(FieldReplayPresentation.confirmedHitLabel(play))
            for time in [play.controlAt, play.duration] {
                XCTAssertNil(FieldReplayPresentation.hitSafeBase(play, time: time, finished: false))
            }
        }
        XCTAssertNil(FieldReplayPresentation.hitSafeBase(reachedOnError, time: batter.arrival, finished: false))
    }

    func testFieldPresentationSeparatesGroundAirPosesAndTeamKits() {
        let ground=doublePlay(),air=fly()
        XCTAssertLessThanOrEqual(FieldReplayPresentation.lift(ground,time:ground.flight/2,height:300),3)
        XCTAssertGreaterThan(FieldReplayPresentation.lift(air,time:air.flight/2,height:300),50)
        XCTAssertEqual(FieldSpriteAnimation.motion(ground,index:ground.fielder,time:ground.pickupAt).stage,.catchBall)
        XCTAssertEqual(FieldSpriteAnimation.motion(ground,index:ground.fielder,time:ground.releaseAt).stage,.release)
        XCTAssertEqual(FieldSpriteAnimation.travel([.init(at:0,point:.init(x:0,y:0)),.init(at:1,point:.init(x:10,y:0))],time:0.5).stage,.run)
        XCTAssertEqual(FieldReplayPresentation.seconds(ground,reduced:true,animated:true),max(3,ground.duration))
        XCTAssertGreaterThanOrEqual(FieldReplayPresentation.seconds(air,reduced:false,animated:true),3)
        for color in PlayerAppearance.kitColors {XCTAssertNotEqual(FieldReplayPresentation.opponentKit(color),color)}
    }

    func testLiveFieldClockPreservesBallSpeedAndDoesNotStartAtRetiredRunner() throws {
        for play in [doublePlay(),fly(),relayFly()] {
            let saved=try JSONEncoder().encode(play)
            for reduced in [false,true] {
                XCTAssertEqual(FieldReplayPresentation.time(play,elapsed:0,reduced:reduced,animated:true),0)
                XCTAssertEqual(FieldReplayPresentation.time(play,elapsed:-1,reduced:reduced,animated:true),0)
                XCTAssertEqual(FieldReplayPresentation.seconds(play,reduced:reduced,animated:true),max(3,play.duration))
                for runner in play.runners {
                    XCTAssertFalse(FieldReplayPresentation.retired(runner,finished:false))
                    XCTAssertEqual(FieldReplayPresentation.retired(runner,finished:true),runner.out)
                }
                for moment in [play.flight,play.pickupAt,play.releaseAt,play.ballAt,play.controlAt,play.duration] {
                    XCTAssertEqual(FieldReplayPresentation.time(play,elapsed:moment,reduced:reduced,animated:true),moment)
                }
            }
            let mid=play.flight/2
            XCTAssertEqual(FieldReplayPresentation.time(play,elapsed:mid,reduced:false,animated:true),mid)
            let ball=FieldNode.sample(play.ball,at:mid)
            XCTAssertNotEqual(ball,DetailedFieldRules.bases[0])
            XCTAssertNotEqual(ball,play.landing)
            XCTAssertEqual(FieldReplayPresentation.time(play,elapsed:0,reduced:false,animated:false),play.duration)
            XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:saved))
        }
    }

    func testStaticFieldBoardDoesNotCompleteOrResolveAnActivePlayback() async throws {
        var callbacks=0
        let window=UIWindow(frame:CGRect(x:0,y:0,width:390,height:600))
        window.rootViewController=UIHostingController(rootView:DetailedFieldReplayBoard(play:doublePlay(),appearance:PlayerAppearance(),animated:false,onResolved:{callbacks+=1}) {callbacks+=1})
        window.makeKeyAndVisible()
        try await Task.sleep(for:.milliseconds(500))
        XCTAssertEqual(callbacks,0)
        window.isHidden=true;window.rootViewController=nil
    }

    func testLongFieldPlayIsNotCompressedAndReducedStillsStayInEventOrder() throws {
        let play=DetailedFieldRules.resolve(half:0,order:0,landing:FieldPoint(x:55,y:90),flight:4,
            runners:[nil,nil,nil],batter:FieldRunnerProfile(speed:70),outs:0,stats:nil,defending:false,ownBatter:true)
        try play.validate()
        XCTAssertGreaterThan(play.duration,8)
        for reduced in [false,true] {
            XCTAssertEqual(FieldReplayPresentation.seconds(play,reduced:reduced,animated:true),play.duration)
            let before=FieldReplayPresentation.time(play,elapsed:play.flight-0.01,reduced:reduced,animated:true)
            XCTAssertLessThan(before,play.flight)
            let after=FieldReplayPresentation.time(play,elapsed:play.flight,reduced:reduced,animated:true)
            XCTAssertEqual(after,play.flight)
            XCTAssertFalse(FieldReplayPresentation.phase(play,time:after,finished:false).contains("아웃"))
        }
    }

    func testRunningSpritesAreOpaqueFrameCyclesInsteadOfGhostedDissolves() {
        for kind in ["runner","fielder","catcher"] {for facing in FieldFacing.allCases {for left in [false,true] {
            var actions=Set<String>()
            for gait in [0.0,0.4,1.5,3.3,4.8,6.0] {
                let samples=FieldRasterArt.samples(FieldSpriteMotion(facing:facing,stage:.run,gait:gait),kind:kind,left:left)
                XCTAssertEqual(samples.count,1)
                XCTAssertEqual(samples.first?.weight,1)
                if let action=samples.first?.frame.action {actions.insert(action)}
            }
            XCTAssertEqual(actions,["runA","runB"])
        }}}
    }

    func testFieldPresentationRendersOwnLeftHandedNumberAndDistinctUniformsReadOnly() throws {
        let play=relayFly(),data=try JSONEncoder().encode(play)
        for ownFielding in [true,false] {
            var appearance=PlayerAppearance();appearance.kit=2;appearance.skin=4;appearance.hair=4
            let view=DetailedFieldReplayBoard(play:play,appearance:appearance,animated:false,jerseyNumber:47,
                ownPosition:"2B",throwingHand:"left",ownTeamFielding:ownFielding,scoreText:"H 2 : 1 A") {}
                .frame(width:390,height:500)
            let renderer=ImageRenderer(content:view);renderer.scale=2
            let image=try XCTUnwrap(renderer.uiImage)
            let attachment=XCTAttachment(image:image);attachment.name=ownFielding ? "Own defense pixel stadium":"Opponent defense pixel stadium"
            attachment.lifetime = .keepAlways;add(attachment)
        }
        XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:data))
    }

    func testFieldPresentationResolvesBeforeReceiptCompletionAndCancelsOnDismissal() async throws {
        var events:[String]=[]
        let resolved=expectation(description:"field completed before result receipt")
        let complete=expectation(description:"result receipt ended")
        let windowScene=try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous=windowScene.windows.first(where: \.isKeyWindow)
        let window=UIWindow(windowScene:windowScene)
        defer {window.isHidden=true;window.rootViewController=nil;previous?.makeKey()}
        let view=DetailedFieldReplayBoard(play:fly(),appearance:PlayerAppearance(),onResolved:{
            events.append("resolved");resolved.fulfill()
        }) {events.append("complete");complete.fulfill()}
        window.rootViewController=UIHostingController(rootView:view);window.makeKeyAndVisible()
        await fulfillment(of:[resolved],timeout:max(3,fly().duration)+3)
        XCTAssertEqual(events,["resolved"])
        await fulfillment(of:[complete],timeout:3)
        XCTAssertEqual(events,["resolved","complete"])
        var cancelledCallbacks=0
        let cancelView=DetailedFieldReplayBoard(play:fly(),appearance:PlayerAppearance(),onResolved:{cancelledCallbacks+=1}) {cancelledCallbacks+=1}
        window.rootViewController=UIHostingController(rootView:cancelView)
        try await Task.sleep(for:.milliseconds(100))
        window.rootViewController=UIViewController()
        try await Task.sleep(for:.seconds(9))
        XCTAssertEqual(cancelledCallbacks,0)
        window.isHidden=true;window.rootViewController=nil
    }

    func testPixelStadiumNativeResolutionAndImmersiveStageAllocation() throws {
        let image=try XCTUnwrap(InplayStadiumArt.image)
        XCTAssertEqual(image.scale,1)
        XCTAssertEqual(try XCTUnwrap(image.cgImage).width,1536)
        XCTAssertEqual(try XCTUnwrap(image.cgImage).height,1024)
        XCTAssertEqual(FieldReplayPresentation.stageHeight(width:374,available:720),597,accuracy:0.01)
        XCTAssertEqual(FieldReplayPresentation.stageHeight(width:304,available:420),320)
        XCTAssertEqual(FieldReplayPresentation.stageHeight(width:304,available:420,accessibility:true),480)
        let attachment=XCTAttachment(image:image);attachment.name="Pixel stadium native art";attachment.lifetime = .keepAlways;add(attachment)
    }

    func testFieldSpriteEightHeadingsAndStoppedRunnerPreservesLastDirection() {
        let vectors:[(Double,Double,FieldFacing)]=[(0,1,.north),(1,1,.northEast),(1,0,.east),(1,-1,.southEast),(0,-1,.south),(-1,-1,.southWest),(-1,0,.west),(-1,1,.northWest)]
        for (x,y,direction) in vectors {
            let nodes=[FieldNode(at:0,point:.init(x:0,y:0)),FieldNode(at:1,point:.init(x:x*10,y:y*10)),FieldNode(at:2,point:.init(x:x*10,y:y*10))]
            XCTAssertEqual(FieldSpriteAnimation.travel(nodes,time:0.5).facing,direction)
            XCTAssertEqual(FieldSpriteAnimation.travel(nodes,time:1.5).facing,direction)
            XCTAssertEqual(FieldSpriteAnimation.travel(nodes,time:1.5).stage,.ready)
        }
        XCTAssertEqual(FieldFacing.turn(from:.northWest,to:.northEast,fraction:0.5),.north)
        XCTAssertEqual(FieldFacing.turn(from:.northEast,to:.northWest,fraction:0.5),.north)
    }

    func testFieldSpriteTransfersFollowBothThrowsAndRelayWithoutChangingSavedPlay() throws {
        for play in [doublePlay(),relayFly()] {
            let data=try JSONEncoder().encode(play)
            for event in FieldSpriteAnimation.throwsIn(play) {
                XCTAssertEqual(FieldSpriteAnimation.motion(play,index:event.fielder,time:event.caughtAt).stage,.catchBall)
                XCTAssertEqual(FieldSpriteAnimation.motion(play,index:event.fielder,time:event.releaseAt-0.01).stage,.windup)
                XCTAssertEqual(FieldSpriteAnimation.motion(play,index:event.fielder,time:event.releaseAt).stage,.release)
                XCTAssertEqual(FieldSpriteAnimation.motion(play,index:event.fielder,time:event.releaseAt+0.15).stage,.followThrough)
                XCTAssertEqual(FieldSpriteAnimation.motion(play,index:event.receiver,time:event.receivedAt).stage,.catchBall)
            }
            XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:data))
        }
        let noThrow=fly(outs:2,before:[nil,nil,nil])
        XCTAssertTrue(FieldSpriteAnimation.throwsIn(noThrow).isEmpty)
        XCTAssertEqual(FieldSpriteAnimation.motion(noThrow,index:noThrow.fielder,time:noThrow.pickupAt).stage,.catchBall)
    }

    func testFieldSpriteHandIsContinuousAtReleaseAndReturnsAfterFollowThroughForBothHands() {
        for facing in FieldFacing.allCases {for left in [false,true] {
            let windup=FieldSpriteMotion(facing:facing,stage:.windup,progress:1)
            let release=FieldSpriteMotion(facing:facing,stage:.release)
            let follow=FieldSpriteMotion(facing:facing,stage:.followThrough,progress:0)
            XCTAssertEqual(windup.throwingHand(left:left).x,release.throwingHand(left:left).x,accuracy:0.000001)
            XCTAssertEqual(windup.throwingHand(left:left).y,release.throwingHand(left:left).y,accuracy:0.000001)
            XCTAssertEqual(follow.throwingHand(left:left),release.throwingHand(left:left))
            XCTAssertEqual(FieldSpriteMotion(facing:facing,stage:.followThrough,progress:1).glove(left:left),FieldSpriteMotion(facing:facing,stage:.ready).glove(left:left))
            XCTAssertEqual(FieldSpriteMotion(facing:facing,stage:.gather,progress:1).glove(left:left),FieldSpriteMotion(facing:facing,stage:.ready).glove(left:left))
            XCTAssertEqual(FieldSpriteMotion(facing:facing,stage:.followThrough,progress:1).throwingHand(left:left),FieldSpriteMotion(facing:facing,stage:.ready).throwingHand(left:left))
        }}
        XCTAssertNotEqual(FieldSpriteMotion(facing:.south,stage:.windup,progress:0.5).throwingHand(left:true),FieldSpriteMotion(facing:.south,stage:.windup,progress:0.5).throwingHand(left:false))
    }

    func testDirectionalSpriteContactSheetAndDugoutRender() throws {
        let view=Canvas { context,size in
            context.fill(Path(CGRect(origin:.zero,size:size)),with:.color(GameTheme.navy))
            for (i,facing) in FieldFacing.allCases.enumerated() {
                FieldActorArt.draw(in:context,at:CGPoint(x:35+i*68,y:85),scale:2,motion:.init(facing:facing,stage:.run,gait:.pi/2),kit:0x80464b,skin:0xefbe91,hair:0x68432e,number:47,left:false,selected:i==0)
                context.draw(Text(String(describing:facing)).font(.system(size:10)).foregroundStyle(.white),at:CGPoint(x:35+i*68,y:105))
            }
            let stages:[FieldSpriteStage]=[.catchBall,.gather,.windup,.release,.followThrough,.ready]
            for (i,stage) in stages.enumerated() {
                FieldActorArt.draw(in:context,at:CGPoint(x:45+i*85,y:195),scale:2,motion:.init(facing:.southEast,stage:stage,progress:stage == .windup ? 0.5:0.8),kit:0x214e72,skin:0xc88d62,hair:0x242b35,number:18,left:i%2 == 0,selected:false)
                context.draw(Text(String(describing:stage)).font(.system(size:11)).foregroundStyle(.white),at:CGPoint(x:45+i*85,y:223))
            }
        }.frame(width:550,height:250)
        let renderer=ImageRenderer(content:view);renderer.scale=2
        let image=try XCTUnwrap(renderer.uiImage),attachment=XCTAttachment(image:image)
        attachment.name="Eight-direction running and catch-transfer-throw sprites";attachment.lifetime = .keepAlways;add(attachment)
        XCTAssertEqual(image.size.width,550)
    }

    func testSavedBallUsesThrowingHandAtReleaseAndGloveAtReceiptForBothHands() throws {
        for play in [doublePlay(),relayFly()] {
            let data=try JSONEncoder().encode(play)
            for event in FieldSpriteAnimation.throwsIn(play) {for left in [false,true] {
                let release=FieldSpriteAnimation.motion(play,index:event.fielder,time:event.releaseAt)
                let hand=release.throwingHand(left:left)
                let actual=FieldSpriteAnimation.ballOffset(play,time:event.releaseAt,leftIndex:left ? event.fielder:nil)
                XCTAssertEqual(actual.x,hand.x+release.bodyOffset.x,accuracy:0.000001)
                XCTAssertEqual(actual.y,hand.y+release.bodyOffset.y,accuracy:0.000001)
                let received=FieldSpriteAnimation.motion(play,index:event.receiver,time:event.receivedAt)
                let glove=received.glove(left:left)
                let caught=FieldSpriteAnimation.ballOffset(play,time:event.receivedAt,leftIndex:left ? event.receiver:nil)
                XCTAssertEqual(caught.x,glove.x+received.bodyOffset.x,accuracy:0.000001)
                XCTAssertEqual(caught.y,glove.y+received.bodyOffset.y,accuracy:0.000001)
            }}
            XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:data))
        }
    }

    func testHomePlateProjectionExpandsInfieldAndKeepsEveryPositionVisible() throws {
        let size=CGSize(width:390,height:585)
        func point(_ p:FieldPoint) -> CGPoint {InplayFieldProjection.point(p,size:size)}
        let home=point(DetailedFieldRules.bases[0]),second=point(DetailedFieldRules.bases[2])
        XCTAssertEqual(home.y-second.y,size.height*381/1536,accuracy:0.001)
        let first=point(DetailedFieldRules.bases[1]),third=point(DetailedFieldRules.bases[3])
        XCTAssertGreaterThan(abs(first.x-third.x),size.width*0.42)
        XCTAssertGreaterThan(home.y-point(DetailedFieldRules.positions[0]).y,95)
        for p in DetailedFieldRules.positions+DetailedFieldRules.bases {
            let screen=point(p)
            XCTAssertGreaterThan(screen.x,3);XCTAssertLessThan(screen.x,size.width-3)
            XCTAssertGreaterThan(screen.y,50);XCTAssertLessThan(screen.y,size.height)
            XCTAssertEqual(point(.init(x:-p.x,y:p.y)).x,size.width-screen.x,accuracy:0.000001)
        }
        var previous=point(.init(x:0,y:-6)).y
        for depth in 0...125 {
            let next=point(.init(x:0,y:Double(depth))).y
            XCTAssertLessThan(next,previous);previous=next
        }
        for play in [doublePlay(),fly(),relayFly()] {
            let data=try JSONEncoder().encode(play)
            let view=DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),animated:false,scoreText:"H 2 : 1 A") {}
                .frame(width:390,height:500)
            let renderer=ImageRenderer(content:view);renderer.scale=2
            let attachment=XCTAttachment(image:try XCTUnwrap(renderer.uiImage))
            attachment.name="Infield home plate camera \(play.fly == nil ? "ground":"air") \(play.relay != nil ? "relay":"direct")"
            attachment.lifetime = .keepAlways;add(attachment)
            XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:data))
        }
    }

    func testArcadeBackdropLandmarksAndPerspectiveScaleMatchLiveLayers() throws {
        let size=InplayStadiumArt.size
        let landmarks:[(FieldPoint,CGPoint)]=[
            (DetailedFieldRules.bases[0],CGPoint(x:0.499*1536,y:0.792*1024)),
            (DetailedFieldRules.bases[1],CGPoint(x:0.722*1536,y:0.541*1024)),
            (DetailedFieldRules.bases[2],CGPoint(x:0.499*1536,y:0.441*1024)),
            (DetailedFieldRules.bases[3],CGPoint(x:0.276*1536,y:0.541*1024)),
            (DetailedFieldRules.positions[0],CGPoint(x:0.499*1536,y:0.5535*1024))]
        for (world,expected) in landmarks {
            let screen=InplayFieldProjection.point(world,size:size)
            let viewport=InplayFieldProjection.viewport(size)
            XCTAssertEqual(screen.x,viewport.minX+expected.x,accuracy:8)
            XCTAssertEqual(screen.y,viewport.minY+expected.y,accuracy:8)
        }
        let near=InplayFieldProjection.actorScale(.init(x:0,y:0),size:size)
        let far=InplayFieldProjection.actorScale(.init(x:0,y:80),size:size)
        XCTAssertGreaterThan(near,far)
        XCTAssertEqual(InplayFieldProjection.actorScale(.init(x:0,y:80),size:.init(width:768,height:512)),far/2,accuracy:0.000001)
        XCTAssertEqual(InplayFieldProjection.facing(.north,at:.init(x:32,y:62),size:size),.northWest)
        XCTAssertNotNil(InplayStadiumArt.image)
        let phone=CGSize(width:390,height:585)
        for feet in DetailedFieldRules.bases+DetailedFieldRules.positions {
            let point=InplayFieldProjection.point(feet,size:phone)
            let reach=FieldActorArt.horizontalReach*InplayFieldProjection.actorScale(feet,size:phone)
            XCTAssertGreaterThan(point.x-reach,0)
            XCTAssertLessThan(point.x+reach,phone.width)
        }
    }

    func testProjectedBallStaysAtHandsAndGlovesAcrossBothHandsRelayAndDoublePlay() throws {
        let size=CGSize(width:390,height:585)
        for play in [doublePlay(),relayFly()] {
            let data=try JSONEncoder().encode(play)
            for event in FieldSpriteAnimation.throwsIn(play) {for left in [false,true] {
                for (index,time,release) in [(event.fielder,event.releaseAt,true),(event.receiver,event.receivedAt,false)] {
                    let feet=FieldNode.sample(play.fielders[index],at:time)
                    let origin=InplayFieldProjection.point(feet,size:size),u=InplayFieldProjection.actorScale(feet,size:size)
                    let motion=InplayFieldProjection.motion(FieldSpriteAnimation.motion(play,index:index,time:time),at:feet,size:size)
                    let anchor=FieldRasterArt.contact(motion,kind:index == 1 ? "catcher":"fielder",left:left,hand:release) ?? (release ? motion.throwingHand(left:left):motion.glove(left:left))
                    let actual=FieldBallPresentation.point(play,time:time,size:size,leftIndex:left ? index:nil)
                    XCTAssertEqual(actual.x,origin.x+(anchor.x+motion.bodyOffset.x)*u,accuracy:0.2)
                    XCTAssertEqual(actual.y,origin.y+(anchor.y+motion.bodyOffset.y)*u,accuracy:0.2)
                    let before=FieldBallPresentation.point(play,time:max(0,time-0.00001),size:size,leftIndex:left ? index:nil)
                    XCTAssertLessThan(hypot(actual.x-before.x,actual.y-before.y),0.2)
                }
            }}
            for step in 0...100 {
                let p=FieldBallPresentation.point(play,time:play.duration*Double(step)/100,size:size,leftIndex:play.fielder)
                XCTAssertTrue(p.x.isFinite && p.y.isFinite)
            }
            XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:data))
        }
    }

    func testRasterKindsDirectionsAndPoseWeightsStayAlignedForBothHands() throws {
        let manifest=try XCTUnwrap(FieldRasterArt.manifest)
        XCTAssertEqual(Set(manifest.kinds.keys),Set(["fielder","runner","catcher"]))
        for kind in ["fielder","runner","catcher"] {for facing in FieldFacing.allCases {for left in [false,true] {
            for stage in [FieldSpriteStage.ready,.run,.catchBall,.gather,.windup,.release,.followThrough] {
                let m=FieldSpriteMotion(facing:facing,stage:stage,progress:0.4,gait:1,airCatch:kind == "fielder",willThrow:true)
                let samples=FieldRasterArt.samples(m,kind:kind,left:left)
                XCTAssertFalse(samples.isEmpty)
                XCTAssertEqual(samples.reduce(0){$0+$1.weight},1,accuracy:0.00001)
                for sample in samples {
                    let direction = left ? (8 - facing.rawValue) % 8 : facing.rawValue
                    let sheet = try XCTUnwrap(manifest.kinds[kind]?[FieldRasterArt.directions[direction]])
                    let authored = try XCTUnwrap(sheet.frames.first { $0.action == sample.frame.action })
                    let widest = sheet.frames.filter { $0.referenceHeight == authored.referenceHeight }.map { $0.rect[2] }.max()
                        ?? (authored.referenceHeight == nil ? sheet.referenceHeight : authored.rect[2])
                    XCTAssertEqual(sample.unit, min(24 / (authored.referenceHeight ?? sheet.referenceHeight), 26 / widest))
                    XCTAssertEqual(sample.frame.file, authored.file)
                    XCTAssertEqual(sample.frame.rect, authored.rect)
                    XCTAssertEqual(sample.mirrored, left != authored.sourceLeft)
                    XCTAssertEqual(sample.rearFacing, direction == 0)
                    XCTAssertLessThanOrEqual(sample.frame.rect[2]*sample.unit/2+abs(m.bodyOffset.x),FieldActorArt.horizontalReach+0.01)
                    let image=try XCTUnwrap(FieldRasterArt.image(sample,kit:0x316841,skin:0xba7750,hair:0x382416,number:47,back:facing.back))
                    XCTAssertEqual(image.cgImage?.width,Int(sample.frame.rect[2]))
                }
                let p=try XCTUnwrap(FieldRasterArt.contact(m,kind:kind,left:left,hand:stage == .release))
                XCTAssertTrue(p.x.isFinite && p.y.isFinite)
            }
        }}}
    }
    func testRasterPersonalizationAndGlovelessRunnerAreDistinct() throws {
        let runner=FieldRasterArt.samples(.init(facing:.north,stage:.ready),kind:"runner",left:false)[0]
        XCTAssertTrue(runner.frame.file.hasPrefix("runner-"))
        let catcher=FieldRasterArt.samples(.init(facing:.north,stage:.ready),kind:"catcher",left:false)[0]
        XCTAssertTrue(catcher.frame.file.hasPrefix("catcher-"))
        let normal=try XCTUnwrap(FieldRasterArt.image(runner,kit:0x316841,skin:0xba7750,hair:0x382416,number:47,back:true)?.pngData())
        let changed=try XCTUnwrap(FieldRasterArt.image(runner,kit:0x7e2835,skin:0xf5c799,hair:0x9e773d,number:12,back:true)?.pngData())
        XCTAssertNotEqual(normal,changed)
        for variant in [(0x7e2835,0xba7750,0x382416,47),(0x316841,0xf5c799,0x382416,47),(0x316841,0xba7750,0x9e773d,47),(0x316841,0xba7750,0x382416,12)] {
            let image=try XCTUnwrap(FieldRasterArt.image(runner,kit:variant.0,skin:variant.1,hair:variant.2,number:variant.3,back:true)?.pngData())
            XCTAssertNotEqual(normal,image)
        }
        let view=Canvas {context,_ in
            for (row,kind) in ["fielder","runner","catcher"].enumerated() {
                for (column,facing) in FieldFacing.allCases.enumerated() {
                    FieldRasterArt.draw(in:context,at:CGPoint(x:30+column*64,y:55+row*80),scale:1.6,motion:.init(facing:facing,stage:row == 1 ? .run:.release,progress:0.5,gait:1),kind:kind,
                        kit:row == 1 ? 0x7e2835:0x316841,skin:0xba7750,hair:0x382416,number:47,left:false,selected:false,out:false)
                }
            }
        }.frame(width:540,height:250).background(GameTheme.board)
        let renderer=ImageRenderer(content:view);renderer.scale=2
        let image=try XCTUnwrap(renderer.uiImage)
        let attachment=XCTAttachment(image:image);attachment.name="Raster fielders runners catchers eight directions";attachment.lifetime = .keepAlways;add(attachment)
    }

    func testRasterGatherToWindupAndReleaseAnchorsAreContinuous() throws {
        for kind in ["fielder","catcher"] {for facing in FieldFacing.allCases {for left in [false,true] {
            let gather=try XCTUnwrap(FieldRasterArt.contact(.init(facing:facing,stage:.gather,progress:1,willThrow:true),kind:kind,left:left,hand:false))
            let windup=try XCTUnwrap(FieldRasterArt.contact(.init(facing:facing,stage:.windup,progress:0,willThrow:true),kind:kind,left:left,hand:true))
            XCTAssertEqual(gather.x,windup.x,accuracy:0.00001);XCTAssertEqual(gather.y,windup.y,accuracy:0.00001)
            let ready=try XCTUnwrap(FieldRasterArt.contact(.init(facing:facing,stage:.ready),kind:kind,left:left,hand:false))
            let held=try XCTUnwrap(FieldRasterArt.contact(.init(facing:facing,stage:.gather,progress:1),kind:kind,left:left,hand:false))
            XCTAssertEqual(ready.x,held.x,accuracy:0.00001);XCTAssertEqual(ready.y,held.y,accuracy:0.00001)
        }}}
    }

    private func battedPlay(_ ball:MatchBattedBall,runner:Double=60,stats:MatchFieldStats?=nil) -> MatchDetailedPlay {
        var play=ball.kind.airborne ? DetailedFieldRules.resolveFly(half:0,order:0,landing:ball.landing,flight:ball.flight,
            runners:[nil,nil,nil],batter:FieldRunnerProfile(speed:runner,own:true),outs:0,stats:stats,defending:stats != nil,ownBatter:true,relayEnabled:true)
            : DetailedFieldRules.resolve(half:0,order:0,landing:ball.landing,flight:ball.flight,
            runners:[nil,nil,nil],batter:FieldRunnerProfile(speed:runner,own:true),outs:0,stats:stats,defending:stats != nil,ownBatter:true,
            doublePlayEnabled:true,groundBall:ball.kind == .ground,relayEnabled:true)
        play.version=5;play.ball=ball.nodes+play.ball.filter {$0.at>ball.flight};play.battedBall=ball
        return play
    }
    func testBattedSpeedPowerAccuracyBuntControlAndDistinctTrajectories() throws {
        func shot(_ q:Double=1,_ p:Double=60,_ draw:Double=0.5,_ bunt:Bool=false) -> MatchBattedBall {
            .make(quality:q,contact:60,power:p,bunt:bunt,speedDraw:0.5,angleDraw:draw,directionDraw:0.5)
        }
        XCTAssertGreaterThan(shot(1,100).speed,shot(1,0).speed)
        XCTAssertGreaterThan(shot(1).speed,shot(0.2).speed)
        let ground=shot(1,60,0.1),line=shot(),fly=shot(1,60,0.9),bunt=shot(1,60,0.3,true),pop=shot(0,60,0.99,true)
        XCTAssertEqual([ground.kind,line.kind,fly.kind,bunt.kind,pop.kind],[.ground,.line,.fly,.bunt,.buntPop])
        XCTAssertLessThan(bunt.speed,shot(0.2,60,0.3,true).speed)
        XCTAssertLessThan(bunt.distance,shot(0.2,60,0.3,true).distance)
        XCTAssertLessThan(bunt.distance,ground.distance)
        XCTAssertLessThan(line.height(at:line.flight/2),fly.height(at:fly.flight/2))
        let early=ground.point(at:ground.flight*0.25).distance(to:ground.point(at:ground.flight*0.125))
        let late=ground.point(at:ground.flight*0.875).distance(to:ground.point(at:ground.flight*0.75))
        XCTAssertGreaterThan(early,late)
        for ball in [ground,line,fly,bunt,pop] {
            XCTAssertEqual(ball.nodes.count,25);XCTAssertEqual(ball.nodes.first?.point,DetailedFieldRules.bases[0])
            XCTAssertEqual(ball.nodes.last!.point.distance(to:ball.landing),0,accuracy:0.000001)
            XCTAssertEqual(ball.height(at:0),0);XCTAssertEqual(ball.height(at:ball.flight),0,accuracy:0.000001)
            try battedPlay(ball).validate()
        }
    }
    func testBattedBoundaryInputsStayFiniteAndDirectionUsesContactOffsets() throws {
        for q in [0.0,0.5,1] {for p in [0.0,50,100] {for draw in [0.0,0.5,0.999999] {for bunt in [false,true] {
            let ball=MatchBattedBall.make(quality:q,contact:p,power:p,bunt:bunt,offsetX:0.2,offsetY:-0.2,timing:0.1,speedDraw:draw,angleDraw:draw,directionDraw:draw)
            XCTAssertNoThrow(try battedPlay(ball).validate(),"q=\(q) power=\(p) draw=\(draw) bunt=\(bunt) kind=\(ball.kind) speed=\(ball.speed) flight=\(ball.flight)")
            XCTAssertTrue(ball.kmh.isFinite)
        }}}}
        let left=MatchBattedBall.make(quality:0.8,contact:60,power:60,bunt:false,offsetX:-0.1,timing:-0.08,speedDraw:0.5,angleDraw:0.5,directionDraw:0.5)
        let right=MatchBattedBall.make(quality:0.8,contact:60,power:60,bunt:false,offsetX:0.1,timing:0.08,speedDraw:0.5,angleDraw:0.5,directionDraw:0.5)
        XCTAssertLessThan(left.landing.x,0);XCTAssertGreaterThan(right.landing.x,0)
    }
    func testBattedArrivalChangesSafeOutAndRunnerGrowthStillMatters() throws {
        func ball(_ speed:Double) -> MatchBattedBall {
            MatchBattedBall(kind:.ground,quality:0.8,contact:60,power:60,speed:speed,angle:0,direction:-25,distance:30,flight:30/(speed*0.68))
        }
        let fast=battedPlay(ball(30)),slow=battedPlay(ball(10))
        try fast.validate();try slow.validate()
        XCTAssertLessThan(fast.controlAt,slow.controlAt)
        XCTAssertTrue(fast.out);XCTAssertFalse(slow.out)
        let slowRunner=battedPlay(ball(30),runner:0),fastRunner=battedPlay(ball(30),runner:100)
        XCTAssertLessThan(fastRunner.runnerAt!,slowRunner.runnerAt!)
    }
    func testBattedNewGamesResumeDeterministicallyForBothRolesAndRejectCorruption() throws {
        for role in ["batter","pitcher"] {for seed in 1...12 {
            var original=game(seed,role:role);original.detailedFieldVersion=5;original.battedBallVersion=1
            original.fieldPlays=[];original.runnerProfiles=[nil,nil,nil]
            var direct=original
            try original.advance(.automatic)
            while !direct.completed {
                try direct.advance(role == "batter" ? .swing:.pitch,pitchCode:role == "pitcher" ? "four-seam":nil)
                direct=try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(direct))
                try direct.validateDetailedField()
            }
            XCTAssertEqual(direct,original)
            XCTAssertTrue(original.fieldPlays?.allSatisfy {$0.battedBall != nil} == true)
        }}
        var valid=game(9);valid.detailedFieldVersion=5;valid.battedBallVersion=1;valid.fieldPlays=[];valid.runnerProfiles=[nil,nil,nil]
        try valid.advance(.automatic);try valid.validateDetailedField()
        var corrupt=valid;corrupt.battedBallVersion=2;XCTAssertThrowsError(try corrupt.validateDetailedField())
        corrupt=valid;corrupt.fieldPlays![0].battedBall=nil;XCTAssertThrowsError(try corrupt.validateDetailedField())
        corrupt=valid;corrupt.fieldPlays![0].battedBall?.version=2;XCTAssertThrowsError(try corrupt.validateDetailedField())
        corrupt=valid;corrupt.fieldPlays![0].ball[1]=FieldNode(at:0.01,point:FieldPoint(x:999,y:999));XCTAssertThrowsError(try corrupt.validateDetailedField())
    }
    func testBattedManualAccuracyAndWatchAreUsedBeforeFairBallResolution() throws {
        for action in [MatchInput.swing,.bunt] {
            var state=game(12);state.detailedFieldVersion=5;state.battedBallVersion=1;state.fieldPlays=[];state.runnerProfiles=[nil,nil,nil]
            let delivery=state.delivery()
            var miss=state,watch=state
            try miss.advance(action,control:ManualMatchInput(x:delivery.x,y:delivery.y,timing:0))
            try watch.advance(action,control:ManualMatchInput())
            XCTAssertFalse(miss.fieldPlays!.contains {$0.ownBatter});XCTAssertFalse(watch.fieldPlays!.contains {$0.ownBatter})
            try state.advance(action,control:ManualMatchInput(x:delivery.x,y:delivery.y,timing:MatchDelivery.contactPhase))
            let ball=try XCTUnwrap(state.fieldPlays!.first {$0.ownBatter}?.battedBall)
            XCTAssertEqual(ball.quality,1,accuracy:0.000001)
            XCTAssertEqual(ball.kind == .bunt || ball.kind == .buntPop,action == .bunt)
        }
    }
    func testBattedLegacyAbsenceKeepsOldRuleAndNoMetadataIsBackfilled() throws {
        var old=game(42);old.detailedFieldVersion=5;old.fieldPlays=[];old.runnerProfiles=[nil,nil,nil]
        let data=try JSONEncoder().encode(old)
        XCTAssertNil((try JSONSerialization.jsonObject(with:data) as? [String:Any])?["battedBallVersion"])
        var copy=try JSONDecoder().decode(CareerMatch.self,from:data)
        try old.advance(.automatic);try copy.advance(.automatic)
        XCTAssertEqual(old,copy);XCTAssertNil(copy.battedBallVersion)
        XCTAssertTrue(copy.fieldPlays!.allSatisfy {$0.battedBall == nil})
        try copy.validateDetailedField()
    }

    func testRunnerMotionBaselineAndCandidateUseIdenticalSavedRoutes() throws {
        let single = detailed(speed: 100)
        let extraBases = detailed(-45, 85, speed: 100, flight: 3.5)
        let tag = fly(speed: 100)
        let homeRun = homeRunSample(before: [nil, nil, FieldRunnerProfile(speed: 75)])
        let straight = try XCTUnwrap(single.runners.first { $0.from == 0 })
        let turning = try XCTUnwrap(extraBases.runners.first { $0.from == 0 })
        let scoring = try XCTUnwrap(tag.runners.first { $0.from == 3 })
        let circling = try XCTUnwrap(homeRun.runners.first { $0.from == 0 })
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let saved = try [encoder.encode(single), encoder.encode(extraBases), encoder.encode(tag), encoder.encode(homeRun)]
        typealias Display = (Double) -> FieldSpriteAnimation.RunnerSample
        let windows: [(String, DetailedRunner, Double, Display)] = [
            ("first-straight", straight, straight.arrival - 1.25,
             { FieldSpriteAnimation.runner(straight, play: single, time: $0) }),
            ("first-turn", turning, try XCTUnwrap(turning.arrival(at: 1)) - 0.24,
             { FieldSpriteAnimation.runner(turning, play: extraBases, time: $0) }),
            ("tag-home", scoring, scoring.arrival - 0.64,
             { FieldSpriteAnimation.runner(scoring, play: tag, time: $0) }),
            ("home-run-third-turn", circling, try XCTUnwrap(circling.arrival(at: 3)) - 0.24,
             {
                 let (point, motion) = HomeRunPresentation.runner(circling, time: $0, reduced: false)
                 return .init(point: point, motion: motion)
             })
        ]
        let size = InplayFieldLayout.portrait.sceneSize
        var trace: [[String: Any]] = []
        var panels: [[FieldSpriteMotion]] = []
        for (label, runner, start, display) in windows {
            for node in runner.nodes {
                XCTAssertEqual(display(node.at).point, node.point)
            }
            let samples: [[String: Any]] = try (0...36).map { index in
                let time = start + Double(index) / 40
                let sample = display(time)
                let motion = InplayFieldProjection.motion(sample.motion, at: sample.point, size: size)
                let raster = try XCTUnwrap(FieldRasterArt.samples(motion, kind: "runner", left: false).first)
                XCTAssertEqual(raster.weight, 1)
                return ["t": time, "x": sample.point.x, "y": sample.point.y, "stage": String(describing: motion.stage),
                        "pose": String(describing: motion.runnerPose), "heading": motion.facing.rawValue,
                        "gait": motion.gait, "frame": raster.frame.action,
                        "bodyX": motion.bodyOffset.x, "bodyY": motion.bodyOffset.y]
            }
            panels.append((0..<8).map { index in
                let sample = display(start + Double(index) / 9)
                return InplayFieldProjection.motion(sample.motion, at: sample.point, size: size)
            })
            let bytes = try encoder.encode(runner)
            trace.append(["name": label, "runnerSHA": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
                          "arrival": runner.arrival, "out": runner.out, "samples": samples])
        }
        XCTAssertEqual(try [encoder.encode(single), encoder.encode(extraBases), encoder.encode(tag), encoder.encode(homeRun)], saved)
        let rows: [String: Any] = ["ledgerSHA": saved.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() },
                                   "windows": trace]
        let payload = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
        let data = XCTAttachment(data: payload, uniformTypeIdentifier: "public.json")
        data.name = "runner-motion-paired-trace"; data.lifetime = .keepAlways; add(data)
        let view = Canvas { context, _ in
            for (row, motions) in panels.enumerated() {
                let y = Double(57 + row * 72)
                for (column, motion) in motions.enumerated() {
                    let x = Double(88 + column * 58)
                    context.stroke(Path { p in
                        p.move(to: CGPoint(x: x - 21, y: y)); p.addLine(to: CGPoint(x: x + 21, y: y))
                    }, with: .color(.white.opacity(0.5)), lineWidth: 1)
                    FieldRasterArt.draw(in: context, at: CGPoint(x: x, y: y), scale: 1.6, motion: motion,
                        kind: "runner", kit: row % 2 == 0 ? 0x316841 : 0x8b3440, skin: 0xefbe91,
                        hair: 0x263b48, number: 25, left: false, selected: false, out: false)
                }
                context.draw(Text(["1B", "Turn", "Home", "HR"][row]).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white), at: CGPoint(x: 24, y: y - 15))
            }
        }.frame(width: 525, height: 300).background(GameTheme.board)
        let image = try XCTUnwrap(ImageRenderer(content: view).uiImage)
        let sheet = XCTAttachment(image: image)
        sheet.name = "runner-motion-paired-contact-sheet"; sheet.lifetime = .keepAlways; add(sheet)
    }

    func testRunnerStartAccelerationPreservesReactionAndAllSavedBaseArrivals() throws {
        let play=detailed(-45,85,speed:100,flight:3.5)
        let runner=try XCTUnwrap(play.runners.first {$0.from == 0})
        let first=try XCTUnwrap(zip(runner.nodes,runner.nodes.dropFirst()).first {$0.0.point != $0.1.point})
        let before=FieldSpriteAnimation.runner(runner,play:play,time:first.0.at-0.01)
        XCTAssertEqual(before.point,first.0.point);XCTAssertEqual(before.motion.stage,.ready)
        let moving=FieldSpriteAnimation.runner(runner,play:play,time:first.0.at+0.08)
        XCTAssertEqual(moving.motion.runnerPose,.accelerate)
        XCTAssertLessThan(first.0.point.distance(to:moving.point),first.0.point.distance(to:FieldNode.sample(runner.nodes,at:first.0.at+0.08)))
        for node in runner.nodes {
            XCTAssertEqual(FieldSpriteAnimation.runner(runner,play:play,time:node.at).point,node.point)
        }
        let saved=try JSONEncoder().encode(play)
        for t in stride(from:0.0,through:play.duration,by:0.03) {_=FieldSpriteAnimation.runner(runner,play:play,time:t)}
        XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:saved))
    }

    func testRunnerFootfallsFollowDistanceAcrossSpeedChangesAndTurnWithoutReset() throws {
        let event=homeRunSample(before:[nil,nil,FieldRunnerProfile(speed:75)])
        let runner=try XCTUnwrap(event.runners.first {$0.from == 0})
        let firstAt=try XCTUnwrap(runner.arrival(at:1))
        let thirdAt=try XCTUnwrap(runner.arrival(at:3))
        for at in [firstAt,thirdAt] {
            let (before,leading)=HomeRunPresentation.runner(runner,time:at-0.005,reduced:false)
            let (point,turn)=HomeRunPresentation.runner(runner,time:at,reduced:false)
            let (after,leaving)=HomeRunPresentation.runner(runner,time:at+0.005,reduced:false)
            XCTAssertEqual(turn.runnerPose,.turn)
            let d0=try XCTUnwrap(leading.runnerStride).distance
            let d1=try XCTUnwrap(turn.runnerStride).distance
            let d2=try XCTUnwrap(leaving.runnerStride).distance
            XCTAssertEqual(d1-d0, point.distance(to:before),accuracy:0.00001)
            XCTAssertEqual(d2-d1, point.distance(to:after),accuracy:0.00001)
            XCTAssertNotEqual(leading.facing,HomeRunPresentation.runner(runner,time:at+0.20,reduced:false).1.facing)
        }
        let tag=fly(speed:100)
        let scoring=try XCTUnwrap(tag.runners.first {$0.from == 3})
        let standing=FieldSpriteAnimation.runner(scoring,play:tag,time:tag.flight)
        XCTAssertNil(standing.motion.runnerStride);XCTAssertEqual(standing.motion.runnerPose,.tagUp)
        let from=try XCTUnwrap(zip(scoring.nodes,scoring.nodes.dropFirst()).first {$0.0.point != $0.1.point}).0.at
        let justBefore=FieldSpriteAnimation.runner(scoring,play:tag,time:from+0.3199)
        let justAfter=FieldSpriteAnimation.runner(scoring,play:tag,time:from+0.3201)
        XCTAssertEqual(try XCTUnwrap(justAfter.motion.runnerStride).distance - XCTUnwrap(justBefore.motion.runnerStride).distance,
                       justAfter.point.distance(to:justBefore.point),accuracy:0.00001)
        var slow=runner
        slow.nodes=runner.nodes.map {.init(at:$0.at*2,point:$0.point)}
        let fastTime=firstAt-0.6
        let fast=HomeRunPresentation.runner(runner,time:fastTime,reduced:false)
        let delayed=HomeRunPresentation.runner(slow,time:fastTime*2,reduced:false)
        XCTAssertEqual(fast.0,delayed.0)
        XCTAssertEqual(fast.1.gait,delayed.1.gait,accuracy:0.00001)
        XCTAssertEqual(fast.1.gait,HomeRunPresentation.runner(runner,time:fastTime,reduced:false).1.gait)
        let reduced=HomeRunPresentation.runner(runner,time:fastTime,reduced:true)
        XCTAssertEqual(reduced.0,fast.0);XCTAssertEqual(reduced.1.stage,.ready)
        XCTAssertNil(reduced.1.runnerStride);XCTAssertEqual(reduced.1.bodyOffset,.zero)
        XCTAssertEqual(HomeRunPresentation.runner(runner,time:runner.arrival,reduced:false).0,DetailedFieldRules.bases[4])
        XCTAssertEqual(HomeRunPresentation.runner(runner,time:runner.arrival,reduced:false).1.stage,.ready)
    }

    func testRunnerCleatAlignmentReducesFrameDriftInAllHeadingsWithoutMovingFielders() throws {
        for facing in FieldFacing.allCases { for left in [false,true] {
            var actions=Set<String>()
            var errors:[[Double]]=[]
            for step in [0.25,1.25] {
                let stride=FieldRunnerStride(distance:step*FieldRunnerStride.distancePerStep,weight:1)
                let motion=FieldSpriteMotion(facing:facing,stage:.run,gait:stride.angle,runnerStride:stride)
                var legacy = motion
                legacy.runnerStride = nil
                let sample=try XCTUnwrap(FieldRasterArt.samples(legacy,kind:"runner",left:left).first)
                let x=(try XCTUnwrap(sample.cleatX)-sample.frame.pivot[0])*sample.unit*(sample.mirrored ? -1:1)
                let offset=sample.bodyOffset(for:motion)
                let error=x+offset.x-motion.bodyOffset.x
                XCTAssertLessThanOrEqual(abs(error),abs(x)+0.00001)
                XCTAssertLessThanOrEqual(abs(offset.x-motion.bodyOffset.x),5)
                XCTAssertLessThanOrEqual(abs(offset.y),0.38)
                actions.insert(sample.frame.action);errors.append([x,error])
                let defense=try XCTUnwrap(FieldRasterArt.samples(motion,kind:"fielder",left:left).first)
                XCTAssertEqual(defense.bodyOffset(for:motion),motion.bodyOffset)
            }
            XCTAssertEqual(actions,["runA","runB"])
            XCTAssertLessThanOrEqual(abs(errors[0][1]-errors[1][1]),abs(errors[0][0]-errors[1][0])+0.00001)
        }}
    }

    private func flyToPlate(_ speed: Double, relay: Bool = false) -> MatchDetailedPlay {
        DetailedFieldRules.resolveFly(half: 0, order: 0,
            landing: relay ? .init(x: 0, y: 100) : .init(x: 10, y: 89.4), flight: relay ? 7 : 5.5,
            runners: [nil, nil, FieldRunnerProfile(speed: speed)], batter: FieldRunnerProfile(speed: 60),
            outs: 0, stats: nil, defending: true, ownBatter: false, relayEnabled: relay)
    }

    private func grounderToPlate(loaded: Bool) -> MatchDetailedPlay {
        let trail = loaded ? FieldRunnerProfile(speed: 100) : nil
        return DetailedFieldRules.resolve(half: 0, order: 0,
            landing: loaded ? .init(x: 0, y: 27) : .init(x: -10, y: 35), flight: loaded ? 1.2 : 1.6,
            runners: [trail, trail, FieldRunnerProfile(speed: loaded ? 83 : 63)],
            batter: FieldRunnerProfile(speed: 100), outs: 1, stats: nil,
            defending: true, ownBatter: false, doublePlayEnabled: true, relayEnabled: true)
    }

    func testPlateContactRetainsTheCatchAndFollowsTheRecordedTagForEitherGlove() throws {
        for play in [flyToPlate(70), flyToPlate(60), grounderToPlate(loaded: false)] {
            try play.validate()
            let runner = try XCTUnwrap(play.runners.first { $0.from == 3 })
            let end = max(play.controlAt, runner.retiredAt ?? play.controlAt)
            func pose(_ time: Double) -> FieldSpriteMotion {
                FieldSpriteAnimation.motion(play, index: 1, time: time)
            }
            XCTAssertEqual(pose(play.ballAt - 0.001).platePose, .plateReach)
            XCTAssertEqual(pose(play.ballAt).platePose, .plateSecure)
            XCTAssertEqual(pose(play.controlAt - 0.001).platePose, .plateTag)
            XCTAssertEqual(pose(play.controlAt).platePose, .plateHold)
            XCTAssertEqual(pose(end).platePose, .plateHold)
            XCTAssertEqual(pose(end + 0.13).platePose, .plateLift)
            XCTAssertEqual(pose(end + 0.30).platePose, .plateShow)
            for left in [false, true] {
                let size = CGSize(width: 600, height: 400)
                for time in [play.ballAt, play.controlAt, end, end + 0.13, end + 0.30] {
                    let motion = pose(time)
                    let sample = try XCTUnwrap(FieldRasterArt.samples(motion, kind: "catcher", left: left).first)
                    XCTAssertEqual(sample.frame.action, motion.platePose?.rawValue)
                    XCTAssertFalse(sample.mirrored)
                    let mitt = try XCTUnwrap(FieldRasterArt.contact(motion, kind: "catcher", left: left, hand: false))
                    let scale = InplayFieldProjection.actorScale(DetailedFieldRules.bases[4], size: size)
                    let held = FieldBallPresentation.handOffset(play, time: time, size: size, leftIndex: left ? 1 : nil)
                    XCTAssertEqual(held.x, mitt.x * scale, accuracy: 0.001)
                    XCTAssertEqual(held.y, mitt.y * scale, accuracy: 0.001)
                }
            }
        }
    }

    func testPlateContactForceAndLateRelayHoldBallWithoutSweeping() throws {
        let force = grounderToPlate(loaded: true), relay = flyToPlate(50, relay: true)
        XCTAssertTrue(force.out && force.force)
        XCTAssertNotNil(relay.relay)
        XCTAssertFalse(relay.out || relay.force)
        for play in [force, relay] {
            try play.validate()
            XCTAssertEqual(FieldSpriteAnimation.motion(play, index: 1, time: play.ballAt).platePose, .plateSecure)
            for time in stride(from: play.ballAt + 0.06, through: play.duration, by: 1.0 / 120) {
                XCTAssertEqual(FieldSpriteAnimation.motion(play, index: 1, time: time).platePose, .plateForce)
            }
        }
    }

    func testPlateContactExitsOnlyAfterHomeOrRetirementAndReplaysWithoutScoringTwice() throws {
        let cases = [flyToPlate(70), flyToPlate(60), grounderToPlate(loaded: true),
                     flyToPlate(50, relay: true), grounderToPlate(loaded: false)]
        for (index, play) in cases.enumerated() {
            let runner = try XCTUnwrap(play.runners.first { $0.from == 3 })
            let contact = runner.out ? try XCTUnwrap(runner.retiredAt) : runner.arrival
            let board = InplayScoreboardTimeline(runners: play.runners, stopAt: play.duration,
                                                 officialRuns: play.runs, homeOutAt: play.outAt)
            let runs = [0, 3].contains(index) ? 1 : 0
            let sprites = FieldReplaySprites(appearance: PlayerAppearance(kit: 2), jerseyNumber: 27,
                                             ownPosition: "C", throwingHand: "right", ownTeamFielding: true)
            let actors = sprites.actors(play, time: contact, reduced: false, finished: false)
            let catcher = try XCTUnwrap(actors.first { $0.kind == "catcher" })
            let scorer = try XCTUnwrap(actors.first { $0.motion.plateApproach > 0 })
            XCTAssertLessThan(FieldReplaySprites.depth(catcher), FieldReplaySprites.depth(scorer))
            XCTAssertEqual(scorer.point, runner.nodes.last?.point)
            XCTAssertEqual(board.visibleRuns(at: contact - 0.001), 0)
            XCTAssertEqual(board.visibleRuns(at: contact), runs)
            XCTAssertEqual(board.visibleRuns(at: play.duration), runs)
            for reduced in [false, true] {
                func motion(_ time: Double) -> FieldSpriteMotion {
                    FieldSpriteAnimation.runner(runner, play: play, time: time, reduced: reduced).motion
                }
                XCTAssertEqual(motion(contact - 0.001).homeOpacity, 1)
                XCTAssertEqual(motion(contact - 0.81).plateApproach, 0)
                XCTAssertEqual(motion(contact - 0.40).plateApproach, 0.5, accuracy: 0.001)
                XCTAssertEqual(motion(contact).plateApproach, 1, accuracy: 0.001)
                let step = try XCTUnwrap(FieldRasterArt.samples(motion(contact), kind: "runner", left: false).first)
                if [0, 1, 4].contains(index) {
                    XCTAssertEqual(step.frame.action, "slide8")
                    XCTAssertLessThanOrEqual(step.bodyOffset(for: motion(contact)).x, 0)
                } else {
                    XCTAssertEqual(step.bodyOffset(for: motion(contact)).x, -6.5, accuracy: 0.001)
                }
                XCTAssertEqual(motion(contact + 0.10).homeOpacity, 1)
                XCTAssertEqual(motion(contact + 0.27).homeOpacity, reduced ? 0 : 0.5, accuracy: 0.001)
                XCTAssertEqual(motion(play.duration).homeOpacity, 0)
                XCTAssertEqual(motion(contact).homeOpacity, 1)
            }
            XCTAssertEqual(board.visibleRuns(at: contact), runs)
        }
    }

    func testHomeTagSeparatesVisibleUpperBodiesAndKeepsTheGloveAtTheLeg() throws {
        // Measure ink above the knees. The lower band must stay free for the tag.
        func upperEdge(_ pose: FieldSpriteMotion, runner: Bool, left: Bool) throws -> Double {
            let sample = try XCTUnwrap(FieldRasterArt.samples(pose, kind: runner ? "runner" : "catcher", left: left).first)
            let image = try XCTUnwrap(FieldRasterArt.image(sample, kit: 0x174469, skin: 0xb67945, hair: 0x251928,
                                                          number: 27, back: false)?.cgImage)
            let data = try XCTUnwrap(image.dataProvider?.data)
            let pixels = try XCTUnwrap(CFDataGetBytePtr(data))
            XCTAssertEqual(image.bitsPerPixel, 32)
            let anchor = sample.frame.pivot
            let offset = sample.bodyOffset(for: pose)
            var edge = runner ? -Double.infinity : Double.infinity
            for y in 0..<image.height where (Double(y) - anchor[1]) * sample.unit + offset.y < -7 {
                for x in 0..<image.width where pixels[y * image.bytesPerRow + 4 * x + 3] > 127 {
                    let u = (Double(x) - anchor[0]) * sample.unit * (sample.mirrored ? -1 : 1) + offset.x
                    edge = runner ? max(edge, u) : min(edge, u)
                }
            }
            XCTAssertTrue(edge.isFinite)
            return edge
        }

        for play in [flyToPlate(70), flyToPlate(60), grounderToPlate(loaded: false)] {
            let original = try JSONEncoder().encode(play)
            let runner = try XCTUnwrap(play.runners.first { $0.from == play.targetRunner })
            let contact = runner.retiredAt ?? runner.arrival
            for layout in [InplayFieldLayout.portrait, .wide] {
                let size = layout.sceneSize
                let home = DetailedFieldRules.bases[4]
                let base = InplayFieldProjection.point(home, size: size)
                let scale = InplayFieldProjection.actorScale(home, size: size)
                for reduced in [false, true] {
                    for time in [contact - 0.03, contact, contact + 0.06, contact + 0.14] {
                        let sample = FieldSpriteAnimation.runner(runner, play: play, time: time, reduced: reduced)
                        XCTAssertEqual(sample.point, FieldNode.sample(runner.nodes, at: time))
                        let attack = InplayFieldProjection.motion(sample.motion, at: sample.point, size: size)
                        let catcher = FieldSpriteAnimation.motion(play, index: 1, time: time)
                        let foot = InplayFieldProjection.point(sample.point, size: size)
                        let u = InplayFieldProjection.actorScale(sample.point, size: size)
                        let helmet = foot.x + u * (try upperEdge(attack, runner: true, left: false))
                        for left in [false, true] {
                            let mask = base.x + scale * (try upperEdge(catcher, runner: false, left: left))
                            XCTAssertLessThan(helmet, mask, "\(time) / \(layout) / left \(left)")
                            if time == contact, sample.point == home, catcher.platePose == .plateHold {
                                let mitt = try XCTUnwrap(FieldRasterArt.contact(catcher, kind: "catcher", left: left, hand: false))
                                let slide = try XCTUnwrap(FieldRasterArt.samples(attack, kind: "runner", left: false).first)
                                XCTAssertEqual(slide.bodyOffset(for: attack).x, mitt.x, accuracy: 1)
                                XCTAssertGreaterThan(mitt.y, -5)
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(try JSONDecoder().decode(MatchDetailedPlay.self, from: original), play)
        }
    }

    func testHomeSlideUsesOnlyTheTargetedTagAndPreparesMovingAndFrozenPoses() async throws {
        let play = flyToPlate(70)
        let runner = try XCTUnwrap(play.runners.first { $0.from == play.targetRunner })
        let replay = InplayReplay.field(play)
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: "C",
                                         throwingHand: "left", ownTeamFielding: true)
        let routes = replay.backupRoutes
        let requests = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: routes)
        let keys = try XCTUnwrap(requests)
        for step in 0...8 {
            let time = runner.arrival - (8 - Double(step)) * 0.34 / 8 + 0.001
            let normal = FieldSpriteAnimation.runner(runner, play: play, time: time)
            let reduced = FieldSpriteAnimation.runner(runner, play: play, time: time, reduced: true)
            XCTAssertEqual(normal.motion.slideFrame, step)
            XCTAssertEqual(reduced.motion.slideFrame, 8)
            XCTAssertEqual(normal.point, reduced.point)
            let still = await sprites.requests(forStill: replay, at: time, layout: .portrait, backupRoutes: routes)
            let frames = try XCTUnwrap(still).filter { $0.value.frame.file == "runner-slide-v1.png" }
            XCTAssertEqual(Set(frames.values.map { $0.frame.action }), Set(["slide\(step)", "slide8"]))
            XCTAssertTrue(Set(frames.keys).isSubset(of: keys.keys))
        }
        for other in [grounderToPlate(loaded: true), flyToPlate(50, relay: true)] {
            let lead = try XCTUnwrap(other.runners.first { $0.from == 3 })
            let sample = FieldSpriteAnimation.runner(lead, play: other, time: lead.arrival)
            XCTAssertNil(sample.motion.slideFrame)
            XCTAssertEqual(sample.motion.plateToeReach, 0)
        }
    }

    func testBagContactSeparatesSafeAndOutAtThirdWithoutChangingTheSavedTime() throws {
        for speed in [68.0, 64.0] {
            let play = DetailedFieldRules.resolve(half: 0, order: 0, landing: .init(x: -41, y: 80),
                flight: hypot(41.0,80.0) / 23.8, runners: [.init(speed: speed), nil, nil],
                batter: .init(speed: 35), outs: 0, stats: nil, defending: true, ownBatter: false,
                doublePlayEnabled: true, relayEnabled: true)
            try play.validate()
            XCTAssertEqual(play.targetBase, 3)
            XCTAssertFalse(play.force)
            XCTAssertEqual(play.out, speed == 64)
            let runner = try XCTUnwrap(play.runners.first { $0.from == 1 })
            XCTAssertEqual(runner.arrival > play.controlAt, play.out)
            func pose(_ time: Double) -> FieldSpriteMotion {
                FieldSpriteAnimation.motion(play, index: play.receiver, time: time)
            }
            XCTAssertEqual(pose(play.ballAt).receivePose, .secure)
            XCTAssertEqual(pose(play.controlAt - 0.001).bagPose, .bagSweep)
            let tag = pose(play.controlAt)
            XCTAssertEqual(tag.facing, .northEast)
            XCTAssertEqual(tag.bagPose, .bagTag)
            XCTAssertEqual(pose(play.controlAt + 0.2).bagPose, .bagStand)
            let size = CGSize(width: 600, height: 400)
            for left in [false, true] {
                let glove = try XCTUnwrap(FieldRasterArt.contact(tag, kind: "fielder", left: left, hand: false))
                XCTAssertGreaterThan(glove.x, 0)
                XCTAssertLessThan(abs(glove.y), 4)
                let shown = FieldBallPresentation.handOffset(play, time: play.controlAt, size: size,
                                                            leftIndex: left ? play.receiver : nil)
                let scale = InplayFieldProjection.actorScale(DetailedFieldRules.bases[3], size: size)
                XCTAssertEqual(shown.x, glove.x * scale, accuracy: 0.001)
                XCTAssertEqual(shown.y, glove.y * scale, accuracy: 0.001)
                // Check the painted pocket through the whole catch, sweep and recovery.
                var previous = glove
                for delta in stride(from: 0.0, through: 0.60, by: 1.0 / 120.0) {
                    let sample = pose(play.ballAt + delta)
                    let next = try XCTUnwrap(FieldRasterArt.contact(sample, kind: "fielder", left: left, hand: false))
                    if delta > 0 {
                        XCTAssertLessThanOrEqual(hypot(next.x - previous.x, next.y - previous.y), 6,
                                                 "Keep each step within a quarter of the 24-point sprite")
                    }
                    previous = next
                }
            }
            let saved = try JSONEncoder().encode(play)
            XCTAssertEqual(try JSONDecoder().decode(MatchDetailedPlay.self, from: saved), play)
        }
    }

    func testBagContactKeepsThePlantedFootWhenRisingAndSkipsMiddleBags() throws {
        let play = try FieldVerificationScenario.doubleHit.make()
        let runner = try XCTUnwrap(play.runners.first { $0.from == 0 })
        let first = try XCTUnwrap(runner.arrival(at: 1))
        XCTAssertFalse(FieldSpriteAnimation.runner(runner, play: play, time: first).motion.plantedAfterSlide)
        for dt in [0.2, 0.26, 0.4] {
            let actor = FieldSpriteAnimation.runner(runner, play: play, time: runner.arrival + dt)
            XCTAssertEqual(actor.point, DetailedFieldRules.bases[2])
            XCTAssertNil(actor.motion.runnerStride)
            let pose = try XCTUnwrap(FieldRasterArt.samples(actor.motion, kind: "runner", left: false).first)
            XCTAssertGreaterThan(pose.bodyOffset(for: actor.motion).x, 0)
        }
        let before = FieldSpriteAnimation.motion(play, index: play.receiver, time: runner.arrival)
        XCTAssertNotNil(before.bagPose)
        XCTAssertNotEqual(before.bagPose, .bagTag)
    }

    func testBagContactKeepsForcesAndPivotFreeOfSwipeTags() throws {
        let single = try FieldVerificationScenario.single.make()
        let pivot = doublePlay()
        for play in [single, pivot] {
            XCTAssertTrue(play.force)
            for time in stride(from: play.ballAt - 0.1, through: play.duration, by: 0.03) {
                let m = FieldSpriteAnimation.motion(play, index: play.receiver, time: time)
                XCTAssertNotEqual(m.bagPose, .bagTag)
                XCTAssertNotEqual(m.bagPose, .bagSweep)
                if play.secondThrow != nil { XCTAssertNil(m.bagPose) }
            }
        }
        XCTAssertEqual(FieldSpriteAnimation.motion(single, index: single.receiver, time: single.ballAt).bagPose, .bagPull)
        let second = try XCTUnwrap(pivot.secondThrow)
        XCTAssertEqual(FieldSpriteAnimation.motion(pivot, index: pivot.receiver, time: second.releaseAt).stage, .release)
    }

    func testRunnerBaseTurnOverrunAndSlideHaveSeparatePosesWithoutInventingAdvance() throws {
        let single=detailed(speed:100),batter=try XCTUnwrap(single.runners.first {$0.from == 0})
        XCTAssertEqual(batter.destination,1);XCTAssertFalse(batter.out)
        XCTAssertEqual(FieldSpriteAnimation.runner(batter,play:single,time:batter.arrival).point,DetailedFieldRules.bases[1])
        let overrun=FieldSpriteAnimation.runner(batter,play:single,time:batter.arrival+0.18)
        XCTAssertEqual(overrun.motion.runnerPose,.decelerate)
        XCTAssertGreaterThan(overrun.point.x,DetailedFieldRules.bases[1].x)
        let stop=FieldSpriteAnimation.runner(batter,play:single,time:single.duration)
        XCTAssertEqual(stop.motion.stage,.ready);XCTAssertEqual(stop.motion.runnerPose,.settled)
        XCTAssertEqual(single.afterRunners[0],batter.profile)
        let doubleHit=detailed(-45,85,speed:100,flight:3.5)
        let second=try XCTUnwrap(doubleHit.runners.first {$0.from == 0})
        let firstAt=try XCTUnwrap(second.arrival(at:1))
        XCTAssertEqual(FieldSpriteAnimation.runner(second,play:doubleHit,time:firstAt+0.04).motion.runnerPose,.turn)
        for base in [2,3] {
            var runner=second;runner.destination=base
            runner.nodes=[.init(at:0,point:DetailedFieldRules.bases[base-1]),.init(at:3,point:DetailedFieldRules.bases[base])]
            let slide=FieldSpriteAnimation.runner(runner,play:doubleHit,time:2.9)
            XCTAssertEqual(slide.motion.runnerPose,.slide)
            XCTAssertEqual(FieldSpriteAnimation.runner(runner,play:doubleHit,time:3).point,DetailedFieldRules.bases[base])
            XCTAssertEqual(FieldSpriteAnimation.runner(runner,play:doubleHit,time:3.3).motion.runnerPose,.settled)
        }
        let outPlay=detailed(speed:0),retired=try XCTUnwrap(outPlay.runners.first {$0.from == 0})
        XCTAssertTrue(retired.out)
        let stopped=FieldSpriteAnimation.runner(retired,play:outPlay,time:outPlay.duration)
        XCTAssertEqual(stopped.point,retired.nodes.last?.point)
        XCTAssertNotEqual(stopped.motion.runnerPose,.decelerate)
        XCTAssertNotEqual(stopped.motion.runnerPose,.slide)
    }

    func testRunnerTagUpWaitAndReducedMotionUseSavedDepartureAndBagStills() throws {
        let play=fly(speed:100),runner=try XCTUnwrap(play.runners.first {$0.from == 3})
        for t in [0,play.flight-0.01,play.flight] {
            let wait=FieldSpriteAnimation.runner(runner,play:play,time:t)
            XCTAssertEqual(wait.motion.runnerPose,.tagUp);XCTAssertEqual(wait.point,DetailedFieldRules.bases[3])
        }
        let departure=try XCTUnwrap(zip(runner.nodes,runner.nodes.dropFirst()).first {$0.0.point != $0.1.point}).0.at
        XCTAssertEqual(FieldSpriteAnimation.runner(runner,play:play,time:departure+0.08).motion.runnerPose,.accelerate)
        XCTAssertEqual(FieldReplayPresentation.time(play,elapsed:departure,reduced:true,animated:true),departure)
        let single=detailed(speed:100),batter=try XCTUnwrap(single.runners.first {$0.from == 0})
        let reduced=FieldSpriteAnimation.runner(batter,play:single,time:single.duration,reduced:true)
        XCTAssertEqual(reduced.point,DetailedFieldRules.bases[1])
        XCTAssertEqual(FieldSpriteAnimation.runner(runner,play:play,time:runner.arrival).point,DetailedFieldRules.bases[4])
    }

    func testForceReceiveTagAndDoublePlayPivotKeepSavedBallContactsAndOpaqueFrames() throws {
        let force=doublePlay(),tag=fly(speed:100)
        XCTAssertEqual(FieldSpriteAnimation.motion(force,index:force.receiver,time:force.ballAt).baseReceive,.force)
        let second=try XCTUnwrap(force.secondThrow)
        XCTAssertEqual(FieldSpriteAnimation.motion(force,index:second.receiver,time:second.ballAt).baseReceive,.force)
        XCTAssertEqual(FieldSpriteAnimation.motion(force,index:force.receiver,time:second.releaseAt).stage,.release)
        XCTAssertEqual(FieldSpriteAnimation.motion(tag,index:tag.receiver,time:tag.controlAt).baseReceive,.tag)
        for play in [force,tag] {for left in [false,true] {
            let time=play.controlAt,at=FieldNode.sample(play.fielders[play.receiver],at:time),size=CGSize(width:390,height:585)
            let motion=InplayFieldProjection.motion(FieldSpriteAnimation.motion(play,index:play.receiver,time:time),at:at,size:size)
            let kind=play.receiver == 1 ? "catcher":"fielder"
            let contact=try XCTUnwrap(FieldRasterArt.contact(motion,kind:kind,left:left,hand:false))
            let offset=FieldBallPresentation.handOffset(play,time:time,size:size,leftIndex:left ? play.receiver:nil)
            let scale=InplayFieldProjection.actorScale(at,size:size)
            XCTAssertEqual(offset.x,(contact.x+motion.bodyOffset.x)*scale,accuracy:0.00001)
            XCTAssertEqual(offset.y,(contact.y+motion.bodyOffset.y)*scale,accuracy:0.00001)
            XCTAssertEqual(FieldRasterArt.samples(motion,kind:kind,left:left).count,1)
        }}
    }

    func testRunnerArrivalMotionContactSheetAndReplayRender() throws {
        let poses:[FieldRunnerPose]=[.accelerate,.turn,.decelerate,.slide,.tagUp,.settled]
        let view=Canvas {context,_ in
            for row in 0..<2 {for col in poses.indices {
                let motion=FieldSpriteMotion(facing:row == 0 ? .east:.west,stage:col<4 ? .run:.ready,gait:1,runnerPose:poses[col],arrivalProgress:0.5)
                FieldRasterArt.draw(in:context,at:CGPoint(x:42+col*78,y:80+row*90),scale:2,motion:motion,kind:"runner",kit:0x316841,skin:0xba7750,hair:0x382416,number:47,left:false,selected:false,out:false)
            }}
            for (col,style) in [FieldBaseReceive.force,.tag].enumerated() {
                let motion=FieldSpriteMotion(facing:.west,stage:.catchBall,progress:1,chestCatch:style == .force,baseReceive:style,arrivalProgress:0.5,receivePose:style == .tag ? .tag:.secure)
                FieldRasterArt.draw(in:context,at:CGPoint(x:110+col*200,y:270),scale:2,motion:motion,kind:col == 0 ? "fielder":"catcher",kit:0x8b3440,skin:0xefbe91,hair:0x263b48,number:13,left:false,selected:false,out:false)
            }
        }.frame(width:480,height:300).background(GameTheme.board)
        let image=try XCTUnwrap(ImageRenderer(content:view).uiImage)
        let attachment=XCTAttachment(image:image);attachment.name="Runner start turn overrun slide tag-up and force-tag poses";attachment.lifetime = .keepAlways;add(attachment)
    }

    func testDedicatedArrivalFramesCoverEightDirectionsBothHandsWithoutRunPoseDeformation() throws {
        for kind in ["runner","fielder","catcher"] {for facing in FieldFacing.allCases {for left in [false,true] {
            var actions=Set<String>()
            for step in 0..<3 {
                var motion=FieldSpriteMotion(facing:facing,stage:.catchBall,progress:1)
                if kind == "runner" {motion.runnerPose = .slide;motion.arrivalProgress=[0.1,0.5,0.95][step]}
                else {motion.baseReceive = .tag;motion.receivePose=[.reach,.secure,.tag][step]}
                let samples=FieldRasterArt.samples(motion,kind:kind,left:left)
                XCTAssertEqual(samples.count,1)
                let sample=try XCTUnwrap(samples.first)
                XCTAssertEqual(sample.weight,1);XCTAssertEqual(motion.bodyOffset,.zero)
                XCTAssertEqual(sample.frame.file,"\(kind)-arrival-v1.png")
                XCTAssertLessThanOrEqual(sample.frame.rect[2]*sample.unit,26.0001)
                XCTAssertNotNil(sample.frame.referenceHeight);actions.insert(sample.frame.action)
                let cg=try XCTUnwrap(FieldRasterArt.image(sample,kit:0x316841,skin:0xba7750,hair:0x382416,number:47,back:facing.back)?.cgImage)
                XCTAssertGreaterThan(cg.width,100);XCTAssertGreaterThan(cg.height,100)
                let anchor=try XCTUnwrap(FieldRasterArt.contact(motion,kind:kind,left:left,hand:false))
                XCTAssertEqual(anchor.x,(sample.frame.glove[0]-sample.frame.pivot[0])*sample.unit*(sample.mirrored ? -1:1),accuracy:0.00001)
            }
            XCTAssertEqual(actions,kind == "runner" ? ["slideEnter","slideHold","slideRecover"]:["baseReach","baseSecure","baseTag"])
        }}}
    }

    func testSavedSlideArrivalSelectsRecoveryAfterStopAndReducedMotionHoldsOnePose() throws {
        let play=try FieldVerificationScenario.doubleHit.make()
        let runner=try XCTUnwrap(play.runners.first {$0.from == 0})
        for (offset,action) in [(-0.32,"slide0"),(-0.02,"slide7"),(0,"slide8"),(0.20,"slide13")] {
            let sample=FieldSpriteAnimation.runner(runner,play:play,time:runner.arrival+offset)
            XCTAssertEqual(FieldRasterArt.samples(sample.motion,kind:"runner",left:false).first?.frame.action,action)
            let still=FieldSpriteAnimation.runner(runner,play:play,time:runner.arrival+offset,reduced:true)
            XCTAssertEqual(FieldRasterArt.samples(still.motion,kind:"runner",left:false).first?.frame.action,"slideHold")
        }
    }

    func testReceiveCatchTagRecoveryFollowSavedTimesAndDoublePlayThrowWins() throws {
        let tag=fly(speed:100),force=doublePlay()
        for play in [tag,force] {
            let before=FieldSpriteAnimation.motion(play,index:play.receiver,time:play.ballAt-0.001)
            XCTAssertEqual(before.receivePose,.reach)
            let caught=FieldSpriteAnimation.motion(play,index:play.receiver,time:play.ballAt)
            XCTAssertEqual(caught.receivePose,.secure)
        }
        for time in [tag.ballAt-0.001,tag.ballAt] {
            let at=FieldNode.sample(tag.fielders[tag.receiver],at:time)
            let incoming=FieldNode.sample(tag.ball,at:max(0,tag.ballAt-0.12))
            let motion=FieldSpriteAnimation.motion(tag,index:tag.receiver,time:time)
            XCTAssertEqual(motion.facing,FieldFacing.direction(dx:incoming.x-at.x,dy:incoming.y-at.y),"Receive before turning toward the runner")
        }
        XCTAssertEqual(FieldSpriteAnimation.motion(tag,index:tag.receiver,time:tag.controlAt).receivePose,.tag)
        XCTAssertEqual(FieldSpriteAnimation.motion(tag,index:tag.receiver,time:tag.controlAt+0.2).receivePose,.recover)
        let second=try XCTUnwrap(force.secondThrow)
        let outgoing=FieldSpriteAnimation.motion(force,index:force.receiver,time:second.releaseAt)
        XCTAssertEqual(outgoing.stage,.release);XCTAssertEqual(outgoing.baseReceive,.none)
        XCTAssertEqual(FieldRasterArt.samples(outgoing,kind:"fielder",left:false).first?.frame.action,"release")
    }

    func testDedicatedArrivalSamplingLeavesAllSavedScenariosUnchanged() throws {
        for scenario in FieldVerificationScenario.allCases {
            let play=try scenario.make(),bytes=try JSONEncoder().encode(play)
            let saved=try JSONDecoder().decode(MatchDetailedPlay.self,from:bytes)
            for time in stride(from:0.0,through:play.duration,by:0.03) {
                for index in play.fielders.indices {
                    let motion=FieldSpriteAnimation.motion(play,index:index,time:time)
                    for left in [false,true] {_ = FieldRasterArt.samples(motion,kind:index == 1 ? "catcher":"fielder",left:left)}
                }
                for runner in play.runners {
                    let display=FieldSpriteAnimation.runner(runner,play:play,time:time)
                    _ = FieldRasterArt.samples(display.motion,kind:"runner",left:false)
                }
            }
            XCTAssertEqual(play,saved);try play.validate()
        }
    }

    func testDedicatedSlideReceiveAndTagContactSheetAndActualReplayFrames() throws {
        let view=Canvas {context,_ in
            for (row,kind) in ["runner","fielder","catcher"].enumerated() {
                for column in 0..<8 {for phase in 0..<3 {
                    let facing=FieldFacing.allCases[column]
                    var motion=FieldSpriteMotion(facing:facing,stage:.catchBall,progress:1)
                    if kind == "runner" {motion.runnerPose = .slide;motion.arrivalProgress=[0.1,0.5,0.95][phase]}
                    else {motion.baseReceive = .tag;motion.receivePose=[.reach,.secure,.tag][phase]}
                    FieldRasterArt.draw(in:context,at:CGPoint(x:60+column*72,y:68+(row*3+phase)*64),scale:1.8,motion:motion,kind:kind,kit:row == 0 ? 0x316841:0x8b3440,skin:0xba7750,hair:0x382416,number:47,left:false,selected:false,out:false)
                }}
            }
        }.frame(width:640,height:590).background(GameTheme.board)
        let renderer=ImageRenderer(content:view);renderer.scale=2
        let image=try XCTUnwrap(renderer.uiImage)
        let sheet=XCTAttachment(image:image);sheet.name="Dedicated arrival frames eight directions three phases three roles";sheet.lifetime = .keepAlways;add(sheet)
        for scenario in [FieldVerificationScenario.doubleHit,.doublePlay,.tagUp] {
            let play=try scenario.make()
            let time=scenario == .doubleHit ? try XCTUnwrap(play.runners.first {$0.from == 0}).arrival:play.controlAt
            let board=DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),previewTime:time,showsContactPoints:true,complete:{}).frame(width:390,height:585)
            let r=ImageRenderer(content:board);r.scale=2
            let frame=XCTAttachment(image:try XCTUnwrap(r.uiImage));frame.name="Dedicated arrival native \(scenario.rawValue)";frame.lifetime = .keepAlways;add(frame)
        }
    }

    func testDedicatedMisplaySpritesCoverBothKindsEightDirectionsBothHandsAndFourPoses() throws {
        for kind in ["fielder","catcher"] {for facing in FieldFacing.allCases {for left in [false,true] {
            var actions=Set<String>()
            for pose in [FieldErrorPose.spill,.reach,.scoop,.secured] {
                var motion=FieldSpriteMotion(facing:facing,stage:.catchBall,progress:1);motion.errorPose=pose
                let samples=FieldRasterArt.samples(motion,kind:kind,left:left)
                XCTAssertEqual(samples.count,1)
                let sample=try XCTUnwrap(samples.first);actions.insert(sample.frame.action)
                XCTAssertEqual(sample.frame.file,"\(kind)-misplay-v1.png");XCTAssertEqual(sample.weight,1)
                XCTAssertEqual(motion.bodyOffset,.zero);XCTAssertLessThanOrEqual(sample.frame.rect[2]*sample.unit,26.0001)
                XCTAssertNotNil(FieldRasterArt.image(sample,kit:0x316841,skin:0xba7750,hair:0x382416,number:47,back:facing.back))
                let glove=try XCTUnwrap(FieldRasterArt.contact(motion,kind:kind,left:left,hand:false))
                XCTAssertEqual(glove.x,(sample.frame.glove[0]-sample.frame.pivot[0])*sample.unit*(sample.mirrored ? -1:1),accuracy:0.00001)
            }
            XCTAssertEqual(actions,["spill","missReach","scoop","scoopSecure"])
        }}}
    }

    func testLooseErrorBallIsNotAttachedToFailedFielderOrReceiverBeforeSavedRecovery() throws {
        var stages=Set<Int>()
        for clean in [doublePlay(),relayFly(before:[FieldRunnerProfile(speed:60),nil,FieldRunnerProfile(speed:100)])] {
            for stage in FieldMisplayRules.opportunities(clean).map(\.stage) {
                let play=misplay(clean,stage:stage)
                guard let e=play.misplay else {continue};stages.insert(e.stage)
                let original=play
                for time in stride(from:e.at+0.001,to:e.recoveredAt,by:0.027) {
                    XCTAssertEqual(FieldSpriteAnimation.ballOffset(play,time:time,leftIndex:e.fielder),.zero)
                    for hand in [nil,e.recoverer] {
                        XCTAssertEqual(FieldBallPresentation.handOffset(play,time:time,size:CGSize(width:390,height:585),leftIndex:hand),.zero)
                    }
                }
                for left in [false,true] {
                    let size=CGSize(width:390,height:585),at=FieldNode.sample(play.fielders[e.recoverer],at:e.recoveredAt)
                    let motion=InplayFieldProjection.motion(FieldSpriteAnimation.motion(play,index:e.recoverer,time:e.recoveredAt),at:at,size:size)
                    let anchor=try XCTUnwrap(FieldRasterArt.contact(motion,kind:e.recoverer == 1 ? "catcher":"fielder",left:left,hand:false))
                    let offset=FieldBallPresentation.handOffset(play,time:e.recoveredAt,size:size,leftIndex:left ? e.recoverer:nil)
                    let scale=InplayFieldProjection.actorScale(at,size:size)
                    XCTAssertEqual(offset.x,anchor.x*scale,accuracy:0.00001);XCTAssertEqual(offset.y,anchor.y*scale,accuracy:0.00001)
                }
                XCTAssertEqual(play,original);try play.validate()
            }
        }
        XCTAssertTrue(stages.contains(0));XCTAssertTrue(stages.contains(1));XCTAssertTrue(stages.contains(3));XCTAssertTrue(stages.contains(5))
    }

    func testErrorScoopStartsOnlyAfterArrivalAndSecuresOnlyAtSavedRecoveryThenThrows() throws {
        for stage in [0,1,5] {
            let play=misplay(doublePlay(),stage:stage),e=try XCTUnwrap(play.misplay)
            let scoop=try XCTUnwrap(FieldMisplayAnimation.recoveryStart(play))
            XCTAssertLessThanOrEqual(scoop,e.recoveredAt)
            XCTAssertEqual(FieldNode.sample(play.fielders[e.recoverer],at:scoop),e.loosePoint)
            let before=FieldSpriteAnimation.motion(play,index:e.recoverer,time:scoop-0.001)
            XCTAssertNotEqual(before.errorPose,.scoop);XCTAssertNotEqual(before.errorPose,.secured)
            XCTAssertEqual(FieldSpriteAnimation.motion(play,index:e.recoverer,time:(scoop+e.recoveredAt)/2).errorPose,.scoop)
            XCTAssertEqual(FieldSpriteAnimation.motion(play,index:e.recoverer,time:e.recoveredAt).errorPose,.scoop)
            let windup=play.releaseAt-min(0.20,(play.releaseAt-e.recoveredAt)*0.50)
            if windup>e.recoveredAt+0.09 {XCTAssertEqual(FieldSpriteAnimation.motion(play,index:e.recoverer,time:e.recoveredAt+0.09).errorPose,.secured)}
            let thrown=FieldSpriteAnimation.motion(play,index:e.recoverer,time:play.releaseAt)
            XCTAssertEqual(thrown.stage,.release);XCTAssertEqual(thrown.errorPose,.none)
            XCTAssertEqual(FieldSpriteAnimation.throwsIn(play).first?.fielder,e.recoverer)
        }
    }

    func testFastAndSlowRecoveryTransfersStillShowSecuredPoseBeforeOriginalWindup() throws {
        for arm in [0.0,60,100] {
            let play=misplay(doublePlay(),stage:1,arm:arm),e=try XCTUnwrap(play.misplay)
            let secure=try XCTUnwrap(FieldMisplayAnimation.securedAt(play))
            let windup=play.releaseAt-min(0.20,(play.releaseAt-e.recoveredAt)*0.50)
            XCTAssertGreaterThan(secure,e.recoveredAt);XCTAssertLessThan(secure,windup)
            XCTAssertEqual(FieldSpriteAnimation.motion(play,index:e.recoverer,time:secure+0.0001).errorPose,.secured)
            XCTAssertTrue(FieldMisplayAnimation.moments(play).contains {abs($0-secure-0.001)<0.00001})
        }
    }

    func testWildThrowSourceReleasesFromHandAndNearbyReactionDoesNotClaimPossession() throws {
        for stage in [1,5] {
            let play=misplay(doublePlay(),stage:stage),e=try XCTUnwrap(play.misplay)
            XCTAssertEqual(FieldSpriteAnimation.motion(play,index:e.fielder,time:e.at).stage,.release)
            XCTAssertEqual(FieldSpriteAnimation.motion(play,index:e.fielder,time:e.at-0.01).stage,.windup)
            if let miss=FieldMisplayAnimation.missedReception(play) {
                XCTAssertNotEqual(miss.fielder,e.fielder)
                XCTAssertTrue((e.at...e.scatteredAt).contains(miss.at))
                let motion=FieldSpriteAnimation.motion(play,index:miss.fielder,time:miss.at)
                XCTAssertEqual(motion.errorPose,.reach)
                XCTAssertTrue(FieldMisplayAnimation.ballIsLoose(play,time:miss.at))
            }
            for left in [false,true] {
                let at=FieldNode.sample(play.fielders[e.fielder],at:e.at),size=CGSize(width:390,height:585)
                let m=InplayFieldProjection.motion(FieldSpriteAnimation.motion(play,index:e.fielder,time:e.at),at:at,size:size)
                let anchor=try XCTUnwrap(FieldRasterArt.contact(m,kind:e.fielder == 1 ? "catcher":"fielder",left:left,hand:true))
                let offset=FieldBallPresentation.handOffset(play,time:e.at,size:size,leftIndex:left ? e.fielder:nil)
                let scale=InplayFieldProjection.actorScale(at,size:size)
                XCTAssertEqual(offset.x,(anchor.x+m.bodyOffset.x)*scale,accuracy:0.00001)
                XCTAssertEqual(offset.y,(anchor.y+m.bodyOffset.y)*scale,accuracy:0.00001)
            }
        }
    }

    func testMisplayPresentationMomentsAndBounceUseOriginalTimelineAndReducedMotion() throws {
        for stage in [0,1] {
            let play=misplay(doublePlay(),stage:stage),e=try XCTUnwrap(play.misplay)
            let times=FieldMisplayAnimation.moments(play)
            XCTAssertTrue(times.contains(try XCTUnwrap(FieldMisplayAnimation.recoveryStart(play))))
            for time in times {XCTAssertTrue(time>=0 && time<=play.duration)}
            XCTAssertGreaterThan(try XCTUnwrap(FieldMisplayAnimation.lift(play,time:(e.at+e.scatteredAt)/2,height:585)),0)
            XCTAssertEqual(FieldReplayPresentation.lift(play,time:e.recoveredAt,height:585),0,accuracy:1e-12)
            let t=try XCTUnwrap(FieldMisplayAnimation.recoveryStart(play))
            XCTAssertEqual(FieldReplayPresentation.time(play,elapsed:t,reduced:true,animated:true),t)
        }
        XCTAssertTrue(FieldMisplayAnimation.moments(doublePlay()).isEmpty)
        XCTAssertNil(FieldMisplayAnimation.motion(doublePlay(),index:0,time:0))
    }

    func testDedicatedMisplayContactSheetAndSavedErrorSequenceRenderReadOnly() throws {
        let poses:[FieldErrorPose]=[.spill,.reach,.scoop,.secured]
        let view=Canvas {context,_ in
            for (row,kind) in ["fielder","catcher"].enumerated() {
                for (column,facing) in FieldFacing.allCases.enumerated() {for (phase,pose) in poses.enumerated() {
                    var motion=FieldSpriteMotion(facing:facing,stage:.catchBall,progress:1);motion.errorPose=pose
                    FieldRasterArt.draw(in:context,at:CGPoint(x:60+column*72,y:65+(row*4+phase)*66),scale:1.8,motion:motion,kind:kind,kit:row == 0 ? 0x316841:0x8b3440,skin:0xba7750,hair:0x382416,number:47,left:false,selected:false,out:false)
                }}
            }
        }.frame(width:640,height:540).background(GameTheme.board)
        let r=ImageRenderer(content:view);r.scale=2
        let sheet=XCTAttachment(image:try XCTUnwrap(r.uiImage));sheet.name="Dedicated error miss scoop secured eight directions";sheet.lifetime = .keepAlways;add(sheet)
        for stage in [0,1] {
            let play=misplay(doublePlay(),stage:stage),e=try XCTUnwrap(play.misplay),original=play
            for (i,time) in [e.at+0.04,(e.recoveredAt+(FieldMisplayAnimation.recoveryStart(play) ?? e.recoveredAt))/2,play.releaseAt].enumerated() {
                let board=DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),previewTime:time,showsContactPoints:true,complete:{}).frame(width:390,height:585)
                let renderer=ImageRenderer(content:board);renderer.scale=2
                let shot=XCTAttachment(image:try XCTUnwrap(renderer.uiImage));shot.name="Native error sequence \(stage) phase \(i)";shot.lifetime = .keepAlways;add(shot)
            }
            XCTAssertEqual(play,original)
        }
    }

    func testCatcherRunningUsesTwoDedicatedFullBodyStridesForEightDirectionsBothHands() throws {
        for facing in FieldFacing.allCases {for left in [false,true] {
            var images=[Data](),actions=Set<String>()
            for gait in [-1.0,1] {
                let m=FieldSpriteMotion(facing:facing,stage:.run,gait:gait)
                let sample=try XCTUnwrap(FieldRasterArt.samples(m,kind:"catcher",left:left).first)
                XCTAssertEqual(sample.frame.file,"catcher-run-v1.png");XCTAssertEqual(sample.weight,1)
                XCTAssertLessThanOrEqual(sample.frame.rect[2]*sample.unit,26.0001);actions.insert(sample.frame.action)
                images.append(try XCTUnwrap(FieldRasterArt.image(sample,kit:0x316841,skin:0xba7750,hair:0x382416,number:47,back:false)?.pngData()))
            }
            XCTAssertEqual(actions,["runA","runB"]);XCTAssertNotEqual(images[0],images[1])
        }}
    }

    func testPivotContinuityKeepsForceCatchThenTurnsWithOneBallInTheThrowingHand() throws {
        let play = try FieldVerificationScenario.doublePlay.make()
        let second = try XCTUnwrap(play.secondThrow)
        let pivot = play.receiver
        let before = play
        func motion(_ fraction: Double) -> FieldSpriteMotion {
            let t = play.ballAt + (second.releaseAt - play.ballAt) * fraction
            return FieldSpriteAnimation.motion(play, index: pivot, time: t)
        }
        let caught = motion(0)
        XCTAssertEqual(caught.baseReceive, .force)
        XCTAssertEqual(caught.receivePose, .secure)
        let tucked = motion(0.27)
        XCTAssertEqual(tucked.facing, caught.facing)
        XCTAssertEqual(tucked.baseReceive, .none)
        XCTAssertFalse(tucked.ballInThrowingHand)
        for left in [false, true] {
            var actions = [String]()
            for i in 0...120 {
                let m = motion(Double(i) / 120)
                let frames = FieldRasterArt.samples(m, kind: "fielder", left: left)
                XCTAssertEqual(frames.count, 1)
                let frame = try XCTUnwrap(frames.first)
                XCTAssertEqual(frame.weight, 1)
                if frame.frame.action != actions.last { actions.append(frame.frame.action) }
                if i >= 46 { XCTAssertTrue(m.ballInThrowingHand) }
            }
            XCTAssertEqual(actions, ["baseSecure", "pivotTuck", "transferSecure", "transferExtract",
                                     "transferPlant", "windup", "armLift", "armTop", "armDrive", "armSnap", "release"])
        }
        XCTAssertEqual(play, before)
    }

    func testRelayContinuityMatchesPaintedContactForEntirePossessionInBothProjections() throws {
        for scenario in [FieldVerificationScenario.doublePlay, .relay, .groundOut] {
            let play = try scenario.make()
            let saved = try JSONEncoder().encode(play)
            for event in FieldSpriteAnimation.throwsIn(play) {
                let index = event.fielder
                for size in [CGSize(width: 600, height: 400), CGSize(width: 390, height: 585)] {
                    for left in [false, true] {
                        var previous: CGPoint?
                        var worstGap = 0.0
                        var worstStep = 0.0
                        for i in 0...120 {
                            let time = event.caughtAt + (event.releaseAt - event.caughtAt) * Double(i) / 120
                            let feet = FieldNode.sample(play.fielders[index], at: time)
                            let origin = InplayFieldProjection.point(feet, size: size)
                            let scale = InplayFieldProjection.actorScale(feet, size: size)
                            let raw = FieldSpriteAnimation.motion(play, index: index, time: time)
                            let motion = InplayFieldProjection.motion(raw, at: feet, size: size)
                            let anchor = try XCTUnwrap(FieldRasterArt.contact(motion, kind: "fielder", left: left,
                                                                             hand: motion.ballInThrowingHand))
                            let p = FieldBallPresentation.point(play, time: time, size: size, leftIndex: left ? index : nil)
                            let dx = p.x - origin.x - (anchor.x + motion.bodyOffset.x) * scale
                            let dy = p.y - origin.y - (anchor.y + motion.bodyOffset.y) * scale
                            worstGap = max(worstGap, hypot(dx, dy))
                            if let previous { worstStep = max(worstStep, hypot(p.x - previous.x, p.y - previous.y) / scale) }
                            previous = p
                        }
                        let note = "\(scenario) #\(index) \(size), left \(left)"
                        XCTAssertLessThan(worstGap, 0.2, note)
                        // One sampled step must stay below half the standing sprite height (24).
                        XCTAssertLessThan(worstStep, 12, note)
                    }
                }
            }
            XCTAssertEqual(play, try JSONDecoder().decode(MatchDetailedPlay.self, from: saved))
        }
    }

    func testRelaySecureExtractAndPlantSelectDedicatedFramesAtUnchangedSavedTimes() throws {
        let play=relayFly(),relay=try XCTUnwrap(play.relay),original=play
        let times=FieldRelayTransfer.moments(play)
        XCTAssertEqual(times.count,3)
        for (index,time) in times.enumerated() {
            let m=FieldSpriteAnimation.motion(play,index:relay.fielder,time:time)
            XCTAssertTrue(m.relayTransfer);XCTAssertEqual(m.bodyOffset,.zero)
            XCTAssertTrue(time>relay.receiveAt && time<relay.releaseAt)
            for left in [false,true] {
                let s=try XCTUnwrap(FieldRasterArt.samples(m,kind:"fielder",left:left).first)
                XCTAssertEqual(s.frame.action,["transferSecure","transferExtract","transferPlant"][index])
                XCTAssertEqual(s.frame.file,"fielder-transfer-v1.png")
            }
            XCTAssertEqual(m.ballInThrowingHand,index>0)
        }
        let released=FieldSpriteAnimation.motion(play,index:relay.fielder,time:relay.releaseAt)
        XCTAssertFalse(released.relayTransfer);XCTAssertEqual(released.stage,.release)
        XCTAssertEqual(play,original);try play.validate()
    }

    func testRelayBallTransfersFromMittToBareHandUsingSameRasterPoseForBothHands() throws {
        let play=relayFly(),relay=try XCTUnwrap(play.relay),size=CGSize(width:390,height:585)
        for time in FieldRelayTransfer.moments(play) {for left in [false,true] {
            let feet=FieldNode.sample(play.fielders[relay.fielder],at:time)
            let m=InplayFieldProjection.motion(FieldSpriteAnimation.motion(play,index:relay.fielder,time:time),at:feet,size:size)
            let contact=try XCTUnwrap(FieldRasterArt.contact(m,kind:"fielder",left:left,hand:m.ballInThrowingHand))
            let offset=FieldBallPresentation.handOffset(play,time:time,size:size,leftIndex:left ? relay.fielder:nil)
            let scale=InplayFieldProjection.actorScale(feet,size:size)
            XCTAssertEqual(offset.x,(contact.x+m.bodyOffset.x)*scale,accuracy:0.00001)
            XCTAssertEqual(offset.y,(contact.y+m.bodyOffset.y)*scale,accuracy:0.00001)
        }}
    }

    func testDedicatedTransferFramesAreOpaqueAndHandAnchorsMatchAcrossEveryFacing() throws {
        for facing in FieldFacing.allCases {for left in [false,true] {
            for (stage,p) in [(FieldSpriteStage.gather,0.25),(.gather,0.75),(.windup,0.10)] {
                var m=FieldSpriteMotion(facing:facing,stage:stage,progress:p,willThrow:true);m.relayTransfer=true
                let sample=try XCTUnwrap(FieldRasterArt.samples(m,kind:"fielder",left:left).first)
                XCTAssertEqual(sample.weight,1);XCTAssertLessThanOrEqual(sample.frame.rect[2]*sample.unit,26.0001)
                let anchor=m.ballInThrowingHand ? sample.frame.hand:sample.frame.glove
                let contact=try XCTUnwrap(FieldRasterArt.contact(m,kind:"fielder",left:left,hand:m.ballInThrowingHand))
                XCTAssertEqual(contact.x,(anchor[0]-sample.frame.pivot[0])*sample.unit*(sample.mirrored ? -1:1),accuracy:0.00001)
                XCTAssertNotNil(FieldRasterArt.image(sample,kit:0x8b3440,skin:0xba7750,hair:0x382416,number:47,back:facing.back))
            }
        }}
    }

    func testRelayPresentationStillsUseSameTransferMomentsWithoutChangingMisplaysOrDoublePlays() throws {
        let relay=relayFly()
        for time in FieldRelayTransfer.moments(relay) {
            XCTAssertEqual(FieldReplayPresentation.time(relay,elapsed:time,reduced:true,animated:true),time)
            XCTAssertTrue(FieldVerificationScenario.moments(relay).contains(time))
        }
        let error=misplay(relayFly(before:[FieldRunnerProfile(speed:60),nil,FieldRunnerProfile(speed:100)]),stage:3)
        XCTAssertNotNil(error.misplay,"The error fixture must actually cancel an out or allow an extra base")
        for play in [doublePlay(),misplay(doublePlay(),stage:1),error] {
            XCTAssertTrue(FieldRelayTransfer.moments(play).isEmpty)
            let original=play
            for time in stride(from:0.0,through:play.duration,by:0.03) {for index in play.fielders.indices {
                XCTAssertFalse(FieldSpriteAnimation.motion(play,index:index,time:time).relayTransfer)
            }}
            XCTAssertEqual(play,original)
        }
    }

    func testActualSavedCatcherMovementUsesRunningArtAndLeavesAllScenarioNodesUntouched() throws {
        var sawRun=false
        for scenario in FieldVerificationScenario.allCases {
            let play=try scenario.make(),data=try JSONEncoder().encode(play)
            for time in stride(from:0.0,through:play.duration,by:0.05) {
                let motion=FieldSpriteAnimation.motion(play,index:1,time:time)
                if motion.stage == .run {
                    sawRun=true
                    XCTAssertEqual(FieldRasterArt.samples(motion,kind:"catcher",left:false).first?.frame.file,"catcher-run-v1.png")
                }
            }
            XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:data))
        }
        XCTAssertTrue(sawRun,"The running sprite must be wired into a real saved catcher path")
    }

    func testCatcherRunningAndRelayTransferContactSheetAndNativeSequenceRenderReadOnly() async throws {
        let view=Canvas {context,_ in
            for column in 0..<8 {
                let facing=FieldFacing.allCases[column]
                for row in 0..<5 {
                    var m=FieldSpriteMotion(facing:facing,stage:row<2 ? .run:row == 4 ? .windup:.gather,progress:row == 2 ? 0.25:row == 3 ? 0.75:0.1,gait:row == 0 ? -1:1,willThrow:row>=2)
                    m.relayTransfer=row>=2
                    FieldRasterArt.draw(in:context,at:CGPoint(x:60+column*72,y:65+row*70),scale:1.8,motion:m,kind:row<2 ? "catcher":"fielder",kit:row<2 ? 0x8b3440:0x316841,skin:0xba7750,hair:0x382416,number:47,left:false,selected:false,out:false)
                }
            }
        }.frame(width:640,height:365).background(GameTheme.board)
        let r=ImageRenderer(content:view);r.scale=2
        let sheet=XCTAttachment(image:try XCTUnwrap(r.uiImage));sheet.name="Catcher running relay transfer eight directions";sheet.lifetime = .keepAlways;add(sheet)
        let play = relayFly(), original = play
        let times = FieldRelayTransfer.moments(play)
        XCTAssertEqual(times.count, 3)
        try await captureRelay(play, at: times) { "Native relay transfer phase \($0)" }
        XCTAssertEqual(play, original)
    }

    func testFirstBaseOverrunSpriteStaysInsidePhoneFieldViewport() throws {
        let play=detailed(speed:100),runner=try XCTUnwrap(play.runners.first {$0.from == 0})
        for size in [CGSize(width:320,height:480),CGSize(width:390,height:585)] {
            for time in stride(from:runner.arrival,through:play.duration,by:0.02) {
                let display=FieldSpriteAnimation.runner(runner,play:play,time:time)
                let motion=InplayFieldProjection.motion(display.motion,at:display.point,size:size)
                let point=InplayFieldProjection.point(display.point,size:size),scale=InplayFieldProjection.actorScale(display.point,size:size)
                for left in [false,true] {for sample in FieldRasterArt.samples(motion,kind:"runner",left:left) {
                    let frame=sample.frame
                    let extent=sample.mirrored ? frame.pivot[0]:frame.rect[2]-frame.pivot[0]
                    let right=point.x+extent*sample.unit*scale+motion.bodyOffset.x*scale
                    XCTAssertLessThanOrEqual(right,size.width,"First-base follow-through must not crop either handed runner")
                }}
            }
        }
    }

    func testVerificationScenariosValidateAndExposeRealBaselineOutcomesWithoutRNG() throws {
        for scenario in FieldVerificationScenario.allCases {
            for ability in [30.0,60,85] {
                let play:MatchDetailedPlay
                do {play=try scenario.make(ability:ability)}
                catch {XCTFail("QA fixture \(scenario.rawValue) ability \(ability): \(error)");throw error}
                try play.validate();XCTAssertNotNil(play.battedBall)
                XCTAssertEqual(play,try scenario.make(ability:ability))
                XCTAssertEqual(play,try JSONDecoder().decode(MatchDetailedPlay.self,from:JSONEncoder().encode(play)))
                let events=FieldVerificationScenario.moments(play)
                XCTAssertEqual(events,events.sorted());XCTAssertEqual(Set(events).count,events.count)
                XCTAssertEqual(events.first,0);XCTAssertEqual(events.last,play.duration)
                XCTAssertTrue(events.contains(play.controlAt))
            }
        }
        XCTAssertFalse(try FieldVerificationScenario.single.make().out)
        XCTAssertTrue(try FieldVerificationScenario.groundOut.make().out)
        XCTAssertEqual(try FieldVerificationScenario.doubleHit.make().runners.first {$0.from == 0}?.destination,2)
        XCTAssertNotNil(try FieldVerificationScenario.doublePlay.make().secondThrow)
        XCTAssertEqual(try FieldVerificationScenario.tagUp.make().fly?.caught,true)
        XCTAssertNotNil(try FieldVerificationScenario.relay.make().relay)
        XCTAssertEqual(try FieldVerificationScenario.fieldError.make().misplay?.kind,.fielding)
        XCTAssertEqual(try FieldVerificationScenario.throwError.make().misplay?.kind,.throwing)
        XCTAssertEqual(try FieldVerificationScenario.bunt.make().battedBall?.kind,.bunt)
    }

    func testVerificationClockPauseSpeedSeekAndEndDoNotSkipElapsedTime() {
        let start=Date(timeIntervalSince1970:1000)
        var clock=FieldVerificationClock()
        clock.play(at:start,duration:10)
        XCTAssertEqual(clock.time(at:start.addingTimeInterval(2),duration:10),2)
        clock.speed(0.25,at:start.addingTimeInterval(2),duration:10)
        XCTAssertEqual(clock.time(at:start.addingTimeInterval(6),duration:10),3)
        clock.pause(at:start.addingTimeInterval(6),duration:10)
        XCTAssertEqual(clock.time(at:start.addingTimeInterval(100),duration:10),3)
        clock.seek(9,duration:10);clock.play(at:start,duration:10)
        XCTAssertEqual(clock.time(at:start.addingTimeInterval(20),duration:10),10)
        clock.pause(at:start.addingTimeInterval(20),duration:10);clock.play(at:start.addingTimeInterval(21),duration:10)
        XCTAssertEqual(clock.time(at:start.addingTimeInterval(21),duration:10),0)
        clock.seek(-2,duration:10);XCTAssertEqual(clock.elapsed,0)
    }

    func testControlledVerificationBoardNeverFiresCareerCompletionCallbacks() async throws {
        var callbacks=0
        let play=try FieldVerificationScenario.doublePlay.make(),window=UIWindow(frame:CGRect(x:0,y:0,width:390,height:700))
        for time in [0.0,play.pickupAt,play.duration] {
            window.rootViewController=UIHostingController(rootView:DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),previewTime:time,showsContactPoints:true,onResolved:{callbacks+=1}) {callbacks+=1})
            window.makeKeyAndVisible();try await Task.sleep(for:.milliseconds(150))
            XCTAssertEqual(callbacks,0)
        }
        window.isHidden=true;window.rootViewController=nil
    }

    func testNPCProfilesAreStableByTeamSeasonPositionAndIndependentFromPitchRandom() throws {
        let first=MatchNPCFielders.make(year:2026,competition:"highschool",homeID:"hs-ref-001",awayID:"hs-ref-002")
        XCTAssertEqual(first,MatchNPCFielders.make(year:2026,competition:"highschool",homeID:"hs-ref-001",awayID:"hs-ref-002"))
        let swapped=MatchNPCFielders.make(year:2026,competition:"highschool",homeID:"hs-ref-002",awayID:"hs-ref-001")
        XCTAssertEqual(first.home,swapped.away);XCTAssertEqual(first.away,swapped.home)
        XCTAssertNotEqual(first.home.players,first.away.players)
        XCTAssertEqual(Set(first.home.players.map(\.id)).count,9)
        for (level,base) in [("highschool",54.0),("college",60.0),("domestic-development",66.0)] {
            let value=MatchNPCFielders.make(year:2026,competition:level,homeID:"team-a",awayID:"team-b")
            try value.validate()
            XCTAssertTrue((base-6...base+6).contains(value.home.strength))
            XCTAssertTrue(value.home.players.flatMap {[$0.speed,$0.defense,$0.arm]}.allSatisfy {(20...95).contains($0)})
        }
        XCTAssertNotEqual(first,MatchNPCFielders.make(year:2027,competition:"highschool",homeID:"hs-ref-001",awayID:"hs-ref-002"))
        var match=game(42);let random=match.random
        match.npcFielders=first;XCTAssertEqual(match.random,random)
        XCTAssertEqual(first,try JSONDecoder().decode(MatchNPCFielders.self,from:JSONEncoder().encode(first)))
    }

    func testNPCSkillsUseSavedValuesAndOnlyActiveOwnFielderOverridesThem() throws {
        let roster=MatchNPCFielders.make(year:2026,competition:"highschool",homeID:"a",awayID:"b")
        let stats=MatchFieldStats(speed:91,defense:92,arm:93,position:"SS",activeTraits:[.strongArm],positionMastery:80)
        let own=DetailedFieldRules.skills(stats:stats,defending:true,npc:roster.home.players)
        let opponent=DetailedFieldRules.skills(stats:stats,defending:false,npc:roster.home.players)
        for index in 0..<9 {
            XCTAssertEqual(opponent[index].speed,roster.home.players[index].speed)
            XCTAssertEqual(own[index].defense,index == 5 ? 92:roster.home.players[index].defense)
        }
        XCTAssertEqual(own[5].speed,91);XCTAssertEqual(own[5].arm,93);XCTAssertEqual(own[5].traits,[.strongArm])
        XCTAssertEqual(own[5].positionDelay,0.05,accuracy:0.000001)
        XCTAssertEqual(DetailedFieldRules.skills(stats:nil,defending:false,npc:nil).map(\.speed),Array(repeating:60,count:9))
        var match=game(42);match.npcFielders=roster
        match.half=0;XCTAssertEqual(match.npcDefenders,roster.home.players)
        match.half=1;XCTAssertEqual(match.npcDefenders,roster.away.players)
        match.homeOrder=0;match.awayOrder=0
        XCTAssertEqual(match.npcBatterSpeed,roster.home.players[7].speed)
    }

    func testNPCDefenseArmAndSpeedReachGroundFlyThrowAndErrorRules() throws {
        let base=MatchNPCFielders.make(year:2026,competition:"highschool",homeID:"a",awayID:"b").home.players
        let low=base.map {MatchNPCPlayer(id:$0.id,position:$0.position,speed:20,defense:20,arm:20)}
        let high=base.map {MatchNPCPlayer(id:$0.id,position:$0.position,speed:95,defense:95,arm:95)}
        func ground(_ npc:[MatchNPCPlayer]) -> MatchDetailedPlay {
            DetailedFieldRules.resolve(half:0,order:0,landing:.init(x:-14,y:35),flight:1,runners:[nil,nil,nil],batter:.init(speed:60),outs:0,
                stats:nil,defending:false,ownBatter:true,doublePlayEnabled:true,groundBall:true,relayEnabled:true,npc:npc)
        }
        let weak=ground(low),strong=ground(high);try weak.validate();try strong.validate()
        XCTAssertGreaterThan(weak.pickupAt,strong.pickupAt);XCTAssertGreaterThan(weak.controlAt,strong.controlAt)
        func fly(_ npc:[MatchNPCPlayer]) -> MatchDetailedPlay {
            DetailedFieldRules.resolveFly(half:0,order:0,landing:.init(x:0,y:90),flight:4,runners:[nil,nil,FieldRunnerProfile(speed:60)],
                batter:.init(speed:60),outs:0,stats:nil,defending:false,ownBatter:true,relayEnabled:true,npc:npc)
        }
        XCTAssertEqual(fly(low).fly?.caught,false);XCTAssertEqual(fly(high).fly?.caught,true)
        let clean=ground(base)
        var draws=Array(repeating:0.999999,count:7);draws[0]=0.01
        let error=FieldMisplayRules.applying(to:clean,stats:nil,defending:false,draws:draws,npc:low)
        XCTAssertNotNil(error.misplay)
        XCTAssertNil(FieldMisplayRules.applying(to:clean,stats:nil,defending:false,draws:draws,npc:high).misplay)
        try error.validate()
    }

    func testNPCBothRolesFullGamesResumeAndRejectMalformedProfiles() throws {
        for role in ["batter","pitcher"] {for seed in 1...20 {
            var match=game(seed,role:role);match.detailedFieldVersion=5;match.battedBallVersion=1
            match.fieldPlays=[];match.runnerProfiles=[nil,nil,nil]
            match.npcFielders=MatchNPCFielders.make(year:2026,competition:"highschool",homeID:"hs-ref-001",awayID:"hs-ref-002")
            let original=match.npcFielders
            var resumed=match;try match.advance(.automatic)
            while !resumed.completed {
                try resumed.advance(role == "batter" ? .swing:.pitch,pitchCode:role == "pitcher" ? "four-seam":nil)
                resumed=try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(resumed))
                try resumed.validateDetailedField()
            }
            XCTAssertEqual(resumed,match);XCTAssertEqual(match.npcFielders,original)
        }}
        var match=game(9);match.detailedFieldVersion=5;match.battedBallVersion=1;match.fieldPlays=[];match.runnerProfiles=[nil,nil,nil]
        match.npcFielders=MatchNPCFielders.make(year:2026,competition:"highschool",homeID:"a",awayID:"b")
        try match.validateDetailedField()
        var corrupt=match;corrupt.npcFielders?.version=2;XCTAssertThrowsError(try corrupt.validateDetailedField())
        corrupt=match;corrupt.npcFielders?.home.players.removeLast();XCTAssertThrowsError(try corrupt.validateDetailedField())
        corrupt=match;corrupt.npcFielders?.home.players[0].defense = .nan;XCTAssertThrowsError(try corrupt.validateDetailedField())
        corrupt=match;corrupt.battedBallVersion=nil;XCTAssertThrowsError(try corrupt.validateDetailedField())
    }

    func testRelayFloatingPointBoundaryCannotReceiveBeforeReadyInFullSeasonInput() throws {
        var match=CareerMatch(random:16_713_080_429_857_878_884,isHome:false,role:"pitcher",appearance:false,
            contact:65,power:75,discipline:60,mastery:["changeup":42,"fork":35,"four-seam":62,"slider":55])
        match.detailedFieldVersion=5;match.battedBallVersion=1;match.controlVersion=2;match.trainingEffectsVersion=1
        match.fieldPlays=[];match.runnerProfiles=[nil,nil,nil]
        match.fieldStats=MatchFieldStats(version:2,speed:55,defense:60,arm:65,position:"P",activeTraits:[.safeHands])
        match.abilityStats=MatchAbilityStats(mental:55.2226,velocity:50,control:64.4004,stuff:54.2609,stamina:56.2016,fatigue:0)
        match.pitching=MatchPitching(startingFatigue:0);match.scoutingPerformance = .tracked
        match.npcFielders=MatchNPCFielders.make(year:2026,competition:"highschool",homeID:"hs-ref-040",awayID:"hs-ref-001")
        try match.advance(.automatic);try match.validateDetailedField();try match.validatePitching()
        XCTAssertTrue(match.completed)
        let play=try XCTUnwrap(match.fieldPlays?.first {$0.half == 12 && $0.order == 33})
        let relay=try XCTUnwrap(play.relay)
        XCTAssertGreaterThanOrEqual(relay.receiveAt,relay.readyAt)
        XCTAssertEqual(FieldNode.sample(play.ball,at:relay.receiveAt),relay.point)
        for p in match.fieldPlays ?? [] {try p.validate()}
    }

    func testContactHandoffKeepsStoredPathDirectionFlightAndLegacyData() throws {
        let origin=CGPoint(x:0.51,y:0.65),size=CGSize(width:320,height:340)
        for x in [-30.0,30.0] {
            let play=relayFly(x,100),before=try JSONEncoder().encode(play)
            let start=FieldContactPresentation.sourcePoint(play,time:0,origin:origin,size:size)
            XCTAssertEqual(start.x,origin.x,accuracy:0.0001);XCTAssertEqual(start.y,origin.y,accuracy:0.0001)
            let moved=FieldContactPresentation.sourcePoint(play,time:0.28,origin:origin,size:size)
            XCTAssertEqual(moved.x>origin.x,x>0);XCTAssertLessThan(moved.y,origin.y)
            XCTAssertEqual(FieldContactPresentation.duration(play),0.28,accuracy:0.0001)
            let legacy=try JSONDecoder().decode(MatchDetailedPlay.self,from:before)
            XCTAssertEqual(FieldContactPresentation.sourcePoint(legacy,time:0.28,origin:origin,size:size),moved)
            XCTAssertEqual(play.ball,legacy.ball)
        }
        let slow=relayFly(30,100)
        let fast=DetailedFieldRules.resolveFly(half:0,order:0,landing:FieldPoint(x:30,y:100),flight:3,
            runners:[nil,nil,nil],batter:FieldRunnerProfile(speed:60),outs:0,stats:nil,defending:false,ownBatter:true)
        let a=FieldContactPresentation.sourcePoint(fast,time:0.1,origin:origin,size:size)
        let b=FieldContactPresentation.sourcePoint(slow,time:0.1,origin:origin,size:size)
        XCTAssertGreaterThan(a.x,b.x)
    }
    func testContactHandoffCameraAndReplayShareMonotonicClockAndHonorReducedMotion() {
        let h=FieldContactHandoff(startedAt:100,cutAt:100.28,sourcePoint:CGPoint(x:0.5,y:0.6),sourceFrame:CGRect(x:10,y:100,width:300,height:300))
        let canvas=CGRect(x:10,y:80,width:300,height:450),ball=CGPoint(x:150,y:350)
        let atCut=FieldContactPresentation.cameraOffset(h,fieldPoint:ball,canvas:canvas,now:h.cutAt,reduced:false)
        XCTAssertEqual(canvas.minY+ball.y+atCut.y,h.sourceFrame.minY+h.sourcePoint.y*h.sourceFrame.height,accuracy:0.0001)
        XCTAssertEqual(FieldContactPresentation.cameraOffset(h,fieldPoint:ball,canvas:canvas,now:101,reduced:false),.zero)
        XCTAssertEqual(FieldContactPresentation.cameraOffset(h,fieldPoint:ball,canvas:canvas,now:h.cutAt,reduced:true),.zero)
        XCTAssertEqual(FieldContactPresentation.cameraOffset(nil,fieldPoint:ball,canvas:canvas,now:h.cutAt,reduced:false),.zero)
        XCTAssertEqual(FieldContactPresentation.cameraOffset(h,fieldPoint:ball,canvas:.zero,now:h.cutAt,reduced:false),.zero)
        XCTAssertEqual(h.elapsed(at:99),0);XCTAssertEqual(h.elapsed(at:101),1)
        let play=relayFly()
        XCTAssertGreaterThan(FieldReplayPresentation.time(play,elapsed:h.elapsed(at:h.cutAt),reduced:false,animated:true),0)
        XCTAssertEqual(FieldReplayPresentation.time(play,elapsed:play.duration+1,reduced:false,animated:true),play.duration)
    }
    func testContactHandoffDoesNotAttachToAnotherAtBatOrWatch() {
        let play=relayFly()
        var previous=CareerMatch(random:42,isHome:false,role:"pitcher",appearance:true,contact:60,power:60,discipline:60,mastery:[:])
        previous.half=0;previous.awayOrder=0
        XCTAssertTrue(FieldContactPresentation.matches(play,previous:previous,action:"pitch"))
        XCTAssertTrue(FieldContactPresentation.matches(play,previous:previous,action:"bunt"))
        XCTAssertFalse(FieldContactPresentation.matches(play,previous:previous,action:"watch"))
        previous.awayOrder=1
        XCTAssertFalse(FieldContactPresentation.matches(play,previous:previous,action:"swing"))
        previous.awayOrder=0;previous.half=1
        XCTAssertFalse(FieldContactPresentation.matches(play,previous:previous,action:"swing"))
    }

    func testContactHandoffBoardEndsOnSharedClockAndPreviewRemainsReadOnly() async throws {
        let play=try FieldVerificationScenario.doublePlay.make()
        let windowScene=try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous=windowScene.windows.first(where: \.isKeyWindow)
        let window=UIWindow(windowScene:windowScene)
        var resolved=0,completed=0
        let resolvedEvent=expectation(description:"shared-clock resolution")
        let completedEvent=expectation(description:"receipt after resolution")
        let now=ProcessInfo.processInfo.systemUptime
        let handoff=FieldContactHandoff(startedAt:now-max(3,play.duration)+0.2,cutAt:now,sourcePoint:CGPoint(x:0.5,y:0.6),sourceFrame:CGRect(x:0,y:100,width:390,height:390))
        window.rootViewController=UIHostingController(rootView:DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),handoff:handoff,onResolved:{resolved+=1;resolvedEvent.fulfill()}) {completed+=1;completedEvent.fulfill()}.frame(width:390,height:650))
        window.makeKeyAndVisible()
        defer {window.isHidden=true;window.rootViewController=nil;previous?.makeKey()}
        await fulfillment(of:[resolvedEvent],timeout:5)
        XCTAssertEqual(resolved,1,"The outgoing contact segment is not replayed from zero")
        XCTAssertEqual(completed,0,"Result remains visible for the normal receipt interval")
        await fulfillment(of:[completedEvent],timeout:3);XCTAssertEqual(resolved,1);XCTAssertEqual(completed,1)
        window.rootViewController=UIHostingController(rootView:DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),previewTime:0.28,handoff:handoff,onResolved:{resolved+=1}) {completed+=1})
        try await Task.sleep(for:.seconds(0.3));XCTAssertEqual(resolved,1);XCTAssertEqual(completed,1)
    }

    func testContactHandoffNativeCameraFramesRenderWithoutChangingPlay() throws {
        let play=relayFly(30,100),encoded=try JSONEncoder().encode(relayFly(30,100))
        for settled in [false,true] {
            let now=ProcessInfo.processInfo.systemUptime
            let handoff=FieldContactHandoff(startedAt:now-0.28,cutAt:now-(settled ? 1:0),sourcePoint:CGPoint(x:0.55,y:0.56),sourceFrame:CGRect(x:0,y:0,width:390,height:650))
            let board=DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),previewTime:0.28,handoff:handoff) {}.frame(width:390,height:650)
            let renderer=ImageRenderer(content:board);renderer.scale=2
            let image=try XCTUnwrap(renderer.uiImage)
            let shot=XCTAttachment(image:image);shot.name=settled ? "Contact camera settled":"Contact camera entry";shot.lifetime = .keepAlways;add(shot)
            XCTAssertEqual(image.size.width,390)
        }
        let original=try JSONDecoder().decode(MatchDetailedPlay.self,from:encoded)
        XCTAssertEqual(original.ball,play.ball)
    }

    private func homeRunSample(before:[FieldRunnerProfile?]=[nil,nil,nil],power:Double=72,quality:Double=0.9) -> MatchHomeRun {
        MatchHomeRun(half:0,order:0,seed:42,power:power,quality:quality,directionOffset:0,before:before,
            batter:FieldRunnerProfile(speed:60,own:true),defenderSpeeds:Array(repeating:60,count:9))
    }
    func testHomeRunLapClearsTheInfieldWithoutChangingAnyBaseTouch() throws {
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 8,
                                         ownPosition: "C", throwingHand: "right", ownTeamFielding: true)
        for mask in 0..<8 {
            let occupied: [FieldRunnerProfile?] = (0..<3).map { index in
                mask & (1 << index) == 0 ? nil : FieldRunnerProfile(speed: 30 + Double(index) * 32)
            }
            let event = homeRunSample(before: occupied)
            let saved = try JSONEncoder().encode(event)
            let runners = event.runners
            let sample = InplayReplay.homeRun(event).actorSampler(sprites, backupRoutes: [:])
            for runner in runners {
                for node in runner.nodes.dropFirst(2) {
                    XCTAssertEqual(FieldNode.sample(runner.nodes, at: node.at), node.point)
                }
            }
            for tick in 0...Int(event.duration * 10) {
                let time = Double(tick) / 10
                let actors = sample(time, false, false)
                let active = runners.filter { $0.from == 0 || time <= $0.arrival + 0.6 }
                XCTAssertEqual(actors.count, 9 + active.count)
                for (index, runner) in active.enumerated() {
                    XCTAssertEqual(actors[9 + index].point, FieldNode.sample(runner.nodes, at: time))
                    XCTAssertEqual(actors[9 + index].motion.waitingOffset, .zero)
                }
                for size in [InplayFieldLayout.portrait.sceneSize, InplayFieldLayout.wide.sceneSize] {
                    for i in 2...5 {
                        let infielder = actors[i]
                        XCTAssertEqual(infielder.point, event.defender(i, at: time))
                        let anchor = InplayFieldProjection.point(infielder.point, size: size)
                        let step = infielder.motion.waitingOffset
                        let scale = InplayFieldProjection.actorScale(infielder.point, size: size)
                        let foot = CGPoint(x: anchor.x + step.x * scale, y: anchor.y + step.y * scale)
                        XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: 10 * scale, dy: 26 * scale).contains(foot))
                        for other in actors.dropFirst(9) {
                            let p = InplayFieldProjection.point(other.point, size: size)
                            let unit = InplayFieldProjection.actorScale(other.point, size: size)
                            XCTAssertTrue(abs(foot.x - p.x) > 20 * unit || abs(foot.y - p.y) > 36 * unit)
                        }
                    }
                }
            }
            XCTAssertEqual(try JSONDecoder().decode(MatchHomeRun.self, from: saved), event)
        }
    }

    func testManagerHomeRunBannerClearsTheTableToggleAndInfield() throws {
        let ids = try XCTUnwrap(InplayWideStadiumArt.catalog).venues.keys.sorted()
        for id in ids {
            for width: CGFloat in [280, 320, 353, 400, 600] {
                let stadium = StadiumIdentity(homeTeamID: id)
                let size = CGSize(width: width, height: 1.5 * width)
                let slot = InplayStadiumArt.scoreboard(stadium, in: size)?.frame
                    ?? InplayStadiumArt.legacyScoreFrame(in: size, homeRun: true)
                let field = CGRect(origin: .zero, size: size)
                for large in [false, true] {
                    let board = InplayScoreboardLayout(size: size, slot: slot, row: large ? 36 : 22, largeText: large)
                    let expanded = board.managerHomeRunBanner(in: size, slot: slot, compactCamera: nil)
                    XCTAssertTrue(field.contains(expanded))
                    XCTAssertFalse(expanded.intersects(board.table))
                    XCTAssertFalse(expanded.intersects(board.collapse))
                    XCTAssertGreaterThanOrEqual(expanded.width, 180)
                    for zoom in [1.0, 1.18, 1.38, 1.54] {
                        for dy in [0, (1 - zoom) * size.height] {
                            let transform = CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: 0, ty: dy)
                            let compact = board.managerHomeRunBanner(in: size, slot: slot, compactCamera: transform)
                            let target = slot.insetBy(dx: 0, dy: min(0, slot.height / 2 - 22))
                            XCTAssertTrue(field.contains(compact))
                            XCTAssertFalse(compact.intersects(target.applying(transform)))
                            XCTAssertLessThan(compact.maxY, size.height * 0.40)
                        }
                    }
                }
            }
        }
    }

    func testHomeRunCatcherClearsEveryScorerWithoutMovingThePlate() async throws {
        let runner = FieldRunnerProfile(speed: 95)
        let event = homeRunSample(before: [runner, runner, runner])
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 8,
                                         ownPosition: "C", throwingHand: "right", ownTeamFielding: true)
        let replay = InplayReplay.homeRun(event)
        let actors = sprites.actors(event, time: 0, reduced: false)
        XCTAssertEqual(actors[1].motion.waitingOffset, .zero)
        for reduced in [false, true] {
            var previous = 0.0
            for tick in 0...60 {
                let sample = sprites.actors(event, time: Double(tick) / 30, reduced: reduced)
                let step = sample[1].motion.waitingOffset.x
                XCTAssertGreaterThanOrEqual(step, previous)
                if !reduced { XCTAssertLessThan(step - previous, 1.9) }
                XCTAssertEqual(sample[1].motion.waitingOffset.y, 0)
                for i in sample.indices where i != 1 {
                    XCTAssertEqual(sample[i].motion.waitingOffset, actors[i].motion.waitingOffset)
                    if !(2...5).contains(i) { XCTAssertEqual(sample[i].motion.waitingOffset, .zero) }
                }
                previous = step
            }
            XCTAssertGreaterThan(previous, 20)
        }
        for layout in [InplayFieldLayout.portrait, .wide] {
            let requests = await sprites.timelineRequests(for: replay, layout: layout, backupRoutes: [:])
            let images = await FieldRasterArt.prepare(try XCTUnwrap(requests))
            let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: try XCTUnwrap(images),
                                         scoreText: "HOME RUN", stadium: .init(homeTeamID: "kbo-3"), layout: layout)
            await scene.preload()
            let plate = InplayFieldProjection.point(DetailedFieldRules.bases[0], size: scene.size)
            for runner in event.runners {
                for t in [runner.arrival - 0.2, runner.arrival, min(event.duration, runner.arrival + 0.2)] {
                    scene.display(time: t, finished: t >= event.duration)
                    let order = event.runners.filter { t <= $0.arrival + 0.6 || $0.from == 0 }
                    let index = 9 + (try XCTUnwrap(order.firstIndex { $0.from == runner.from }))
                    let frames = scene.actorFrames
                    XCTAssertLessThan(frames[index].maxX, frames[1].minX)
                    if t == runner.arrival {
                        XCTAssertEqual(scene.actorPositions[index].x, plate.x, accuracy: 0.001)
                        XCTAssertEqual(scene.size.height - scene.actorPositions[index].y, plate.y, accuracy: 0.001)
                    }
                }
            }
            XCTAssertEqual(scene.fallbackTextures, 0)
        }
    }

    func testHomeRunFrozenInputsDistanceFlightAndFenceProjection() throws {
        let event=homeRunSample(),copy=try JSONDecoder().decode(MatchHomeRun.self,from:JSONEncoder().encode(event))
        XCTAssertEqual(copy,event);XCTAssertEqual(copy.distance,event.distance);XCTAssertGreaterThan(Double(event.distance),event.fence)
        XCTAssertGreaterThan(homeRunSample(power:100,quality:1).distance,homeRunSample(power:0,quality:0).distance)
        let size=CGSize(width:390,height:585)
        let fence=HomeRunPresentation.ballPoint(event,time:event.flight*0.85,size:size)
        XCTAssertLessThan(fence.y/size.height,0.22,"Ball crosses above the painted outfield fence")
        for t in [0.0,event.flight/2,event.flight,event.duration] {
            let p=HomeRunPresentation.ballPoint(event,time:t,size:size)
            XCTAssertTrue(p.x.isFinite && p.y.isFinite);XCTAssertTrue((0...size.width).contains(p.x));XCTAssertTrue((0...size.height).contains(p.y))
        }
        XCTAssertEqual(event.ball(at:0),FieldPoint(x:0,y:0));XCTAssertEqual(event.height(at:0),0)
        XCTAssertEqual(event.defender(6,at:event.flight),event.defender(6,at:event.duration))
        XCTAssertNotEqual(event.defender(6,at:0),event.defender(6,at:event.flight))
    }
    func testHomeRunAllOccupanciesTouchEveryRemainingBaseBeforeCelebration() throws {
        for mask in 0..<8 {
            let before=(0..<3).map {mask & (1 << $0) == 0 ? nil:FieldRunnerProfile(speed:Double(30+$0*30))}
            let event=homeRunSample(before:before)
            try event.validate();XCTAssertEqual(event.runs,1+mask.nonzeroBitCount)
            XCTAssertEqual(event.runners.count,event.runs)
            for runner in event.runners {
                XCTAssertFalse(runner.out);XCTAssertEqual(runner.destination,4)
                XCTAssertEqual(Array(runner.nodes.dropFirst(2).map(\.point)),Array(DetailedFieldRules.bases[(runner.from+1)...4]))
                XCTAssertLessThanOrEqual(runner.arrival,event.duration)
                XCTAssertEqual(FieldNode.sample(runner.nodes,at:event.duration),DetailedFieldRules.bases[4])
            }
            XCTAssertGreaterThan(event.duration,event.flight)
            XCTAssertEqual(HomeRunPresentation.stage(event, time: event.flight - 0.001, finished: false), .flight)
            XCTAssertEqual(HomeRunPresentation.stage(event, time: event.flight, finished: false), .fence)
            XCTAssertEqual(HomeRunPresentation.stage(event, time: event.flight + 1.101, finished: false), .rounding)
            XCTAssertEqual(HomeRunPresentation.stage(event, time: event.duration, finished: true), .confirmed)
            for t in [0.0,event.flight,event.duration] {XCTAssertLessThanOrEqual(HomeRunPresentation.time(event,elapsed:t,reduced:true),t)}
        }
    }
    func testHomeRunLegacyDecodeAndMalformedMetadataAreRejectedWithoutBackfill() throws {
        let state=game(42),data=try JSONEncoder().encode(state)
        XCTAssertNil(try JSONDecoder().decode(CareerMatch.self,from:data).homeRuns)
        var stateWithRun=state;stateWithRun.half=0;stateWithRun.awayOrder=1;stateWithRun.homeRuns=[homeRunSample()]
        try stateWithRun.validateHomeRuns()
        stateWithRun.homeRuns?.append(homeRunSample());XCTAssertThrowsError(try stateWithRun.validateHomeRuns())
        stateWithRun.homeRuns=[homeRunSample()];stateWithRun.awayOrder=0;XCTAssertThrowsError(try stateWithRun.validateHomeRuns())
        var invalid=homeRunSample();invalid.version=99;XCTAssertThrowsError(try invalid.validate())
        let short=MatchHomeRun(half:0,order:0,seed:0,power:60,quality:1,directionOffset:0,before:[],batter:FieldRunnerProfile(speed:60),defenderSpeeds:[])
        XCTAssertThrowsError(try short.validate())
    }
    func testHomeRunActualBothRolesFullGameResumeAndNoDuplicateEvents() throws {
        var seen=false
        for role in ["batter","pitcher"] {
            for seed in 1...4 {
                var state=CareerMatch(random:UInt64(seed),isHome:true,role:role,appearance:true,contact:90,power:100,discipline:60,mastery:["four-seam":72])
                state.half=role == "batter" ? 1:0;state.controlVersion=2
                var restored=state
                while !state.completed {
                    try state.advance(role == "batter" ? .swing:.pitch,pitchCode:role == "pitcher" ? "four-seam":nil)
                    try restored.advance(role == "batter" ? .swing:.pitch,pitchCode:role == "pitcher" ? "four-seam":nil)
                    XCTAssertEqual(state,restored)
                    try state.validateHomeRuns()
                    restored=try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(restored))
                }
                if let events=state.homeRuns,!events.isEmpty {seen=true;XCTAssertEqual(events.count,Set(events.map(\.eventID)).count)}
                let data=try JSONEncoder().encode(state);XCTAssertThrowsError(try state.advance(.automatic));XCTAssertEqual(try JSONEncoder().encode(state).count,data.count)
            }
        }
        XCTAssertTrue(seen)
    }
    func testHomeRunNativeFramesPreserveBallAndRunnerLayers() throws {
        let event=homeRunSample(before:[FieldRunnerProfile(speed:60),nil,FieldRunnerProfile(speed:60)])
        for (name,time) in [("contact",0.28),("fence",event.flight*0.85),("bases",event.flight+2),("home",event.duration)] {
            let view=HomeRunReplayBoard(event:event,appearance:PlayerAppearance(kit:2),jerseyNumber:27,ownPosition:"CF",previewTime:time).frame(width:390,height:680)
            let renderer=ImageRenderer(content:view);renderer.scale=2
            let shot=XCTAttachment(image:try XCTUnwrap(renderer.uiImage));shot.name="Home run native \(name)";shot.lifetime = .keepAlways;add(shot)
        }
    }

    func testHomeRunBoardResolvesOnceAfterLastRunnerAndPreviewNeverRewards() async throws {
        let event = homeRunSample(before: [FieldRunnerProfile(speed: 60), nil, nil])
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = windowScene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: windowScene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        let didResolve = expectation(description: "The last runner reached home")
        let didComplete = expectation(description: "The confirmation finished presenting")
        var resolved=0,completed=0
        let now=ProcessInfo.processInfo.systemUptime
        let handoff=FieldContactHandoff(startedAt:now-event.duration+0.8,cutAt:now,sourcePoint:.zero)
        window.rootViewController = UIHostingController(rootView: HomeRunReplayBoard(event: event,
            appearance: PlayerAppearance(), handoff: handoff, onResolved: { resolved += 1; didResolve.fulfill() }) {
                completed += 1; didComplete.fulfill()
            })
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previousWindow?.makeKey() }
        try await Task.sleep(for:.seconds(0.1));XCTAssertEqual(resolved,0);XCTAssertEqual(completed,0)
        await fulfillment(of: [didResolve], timeout: 8)
        XCTAssertEqual(resolved, 1); XCTAssertEqual(completed, 0)
        await fulfillment(of: [didComplete], timeout: 5)
        XCTAssertEqual(resolved, 1); XCTAssertEqual(completed, 1)
        for time in [0.0,event.flight,event.duration] {
            window.rootViewController=UIHostingController(rootView:HomeRunReplayBoard(event:event,appearance:PlayerAppearance(),previewTime:time,onResolved:{resolved+=1}) {completed+=1})
            try await Task.sleep(for:.seconds(0.1));XCTAssertEqual(resolved,1);XCTAssertEqual(completed,1)
        }
        window.rootViewController=UIHostingController(rootView:HomeRunReplayBoard(event:event,appearance:PlayerAppearance(),onResolved:{resolved+=1}) {completed+=1})
        try await Task.sleep(for:.seconds(0.1));window.rootViewController=nil
        try await Task.sleep(for:.seconds(0.1));XCTAssertEqual(resolved,1);XCTAssertEqual(completed,1)
    }

}

@MainActor final class MatchRenderingPerformanceTests:XCTestCase {
    private func footprint() throws -> UInt64 {
        var info=task_vm_info_data_t()
        var count=mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size/MemoryLayout<integer_t>.size)
        let capacity=Int(count)
        let result=withUnsafeMutablePointer(to:&info) {pointer in
            pointer.withMemoryRebound(to:integer_t.self,capacity:capacity) {task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count)}
        }
        XCTAssertEqual(result,KERN_SUCCESS)
        return info.phys_footprint
    }
    private struct MemorySample:Codable {let seconds:Double;let footprint:UInt64;let cache:FieldCacheMetrics.Snapshot}
    private struct Report:Codable {
        let kind:String
        let optimized:Bool
        let elapsed:Double
        let memory:[MemorySample]
        let frames:[MatchRenderMetrics.Frame]
        let cache:FieldCacheMetrics.Snapshot
        let note:String
    }
    func testLiveReplayTwoCyclesFootprintCadenceAndCache() async throws {
        FieldRasterArt.resetCacheForVerification();MatchRenderMetrics.reset();MatchRenderMetrics.enabled=true
        let fixtures=try MatchReplayFixture.make(pitcher:false),pitcher=try MatchReplayFixture.make(pitcher:true)
        let cycle=fixtures.reduce(0) {$0+$1.duration+1},duration=cycle*2+1
        let windowScene=try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous=windowScene.windows.first(where:\.isKeyWindow),window=UIWindow(windowScene:windowScene)
        let started=ProcessInfo.processInfo.systemUptime
        var memory=[MemorySample(seconds:0,footprint:try footprint(),cache:FieldRasterArt.cacheMetrics.snapshot)]
        window.rootViewController=UIHostingController(rootView:MatchReplayStressView(fixtures:fixtures,pitcherFixtures:pitcher,started:started).frame(width:390,height:680))
        window.makeKeyAndVisible()
        defer {MatchRenderMetrics.enabled=false;window.isHidden=true;window.rootViewController=nil;previous?.makeKey()}
        while ProcessInfo.processInfo.systemUptime-started<duration {
            try await Task.sleep(for:.seconds(3))
            memory.append(MemorySample(seconds:ProcessInfo.processInfo.systemUptime-started,footprint:try footprint(),cache:FieldRasterArt.cacheMetrics.snapshot))
        }
        let report=Report(kind:"two real-time ten-play cycles, batter/right then pitcher/left",optimized:!_isDebugAssertConfiguration(),elapsed:ProcessInfo.processInfo.systemUptime-started,
            memory:memory,frames:MatchRenderMetrics.frames,cache:FieldRasterArt.cacheMetrics.snapshot,
            note:"iOS Simulator diagnostic build, 390x680 hosted view; command recording time/callback cadence excludes GPU presentation. Cache bytes are NSCache-owned personalized pixel costs, footprint is Mach phys_footprint of test host.")
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        let attachment=XCTAttachment(data:try encoder.encode(report),uniformTypeIdentifier:"public.json");attachment.name="match-replay-performance.json";attachment.lifetime = .keepAlways;add(attachment)
        XCTAssertGreaterThan(report.frames.count,300);XCTAssertGreaterThan(report.cache.hits,report.cache.misses)
        XCTAssertGreaterThan(report.cache.entries,0);XCTAssertGreaterThan(report.cache.bytes,0)
    }
    func testRepeatedPitcherBatterDeliveryUpdateAndFootprint() async throws {
        MatchRenderMetrics.reset();MatchRenderMetrics.enabled=true
        let windowScene=try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous=windowScene.windows.first(where:\.isKeyWindow),window=UIWindow(windowScene:windowScene),controller=UIViewController()
        let view=SKView(frame:CGRect(x:0,y:0,width:320,height:340));controller.view=view;window.rootViewController=controller;window.makeKeyAndVisible()
        defer {MatchRenderMetrics.enabled=false;view.presentScene(nil);window.isHidden=true;window.rootViewController=nil;previous?.makeKey()}
        let start=ProcessInfo.processInfo.systemUptime
        var memory=[MemorySample(seconds:0,footprint:try footprint(),cache:FieldRasterArt.cacheMetrics.snapshot)]
        for role in PlayerRole.allCases {
            let scene=BallparkScene(size:CGSize(width:320,height:340));scene.configure(hand:role == .pitcher ? "left":"right",kit:2,role:role)
            view.presentScene(scene)
            for index in 0..<4 {
                let done=expectation(description:role.rawValue+" delivery \(index)")
                XCTAssertTrue(scene.demonstrate(reduceMotion:false,flightDuration:0.65,preparedRelease:true,completion:{done.fulfill()}))
                await fulfillment(of:[done],timeout:4)
                memory.append(MemorySample(seconds:ProcessInfo.processInfo.systemUptime-start,footprint:try footprint(),cache:FieldRasterArt.cacheMetrics.snapshot))
            }
        }
        let report=Report(kind:"four repeated deliveries per role",optimized:!_isDebugAssertConfiguration(),elapsed:ProcessInfo.processInfo.systemUptime-start,memory:memory,frames:MatchRenderMetrics.frames,
            cache:FieldRasterArt.cacheMetrics.snapshot,note:"Simulator diagnostic SpriteKit update callback timing, not GPU render time or device FPS.")
        let attachment=XCTAttachment(data:try JSONEncoder().encode(report),uniformTypeIdentifier:"public.json");attachment.name="match-sprite-performance.json";attachment.lifetime = .keepAlways;add(attachment)
        XCTAssertGreaterThan(report.frames.count,100)
    }
}

@MainActor final class MatchRenderingIntegrationTests:XCTestCase {
    func testFrontRasterSharesUnpaintedNumberAndMirrorVariantsButPreservesBackDigits() throws {
        FieldRasterArt.resetCacheForVerification()
        let motion=FieldSpriteMotion(facing:.south,stage:.ready)
        let sample=try XCTUnwrap(FieldRasterArt.samples(motion,kind:"fielder",left:false).first)
        let mirrored=FieldRasterArt.Sample(frame:sample.frame,weight:sample.weight,unit:sample.unit,mirrored:!sample.mirrored)
        let first=try XCTUnwrap(FieldRasterArt.image(sample,kit:0x123456,skin:0xefbe91,hair:0x263b48,number:1,back:false))
        for number in 0..<30 {
            let other=try XCTUnwrap(FieldRasterArt.image(number%2 == 0 ? sample:mirrored,kit:0x123456,skin:0xefbe91,hair:0x263b48,number:number,back:false))
            XCTAssertTrue(first === other)
        }
        var stats=FieldRasterArt.cacheMetrics.snapshot
        XCTAssertEqual(stats.misses,1);XCTAssertEqual(stats.hits,30);XCTAssertEqual(stats.entries,1)
        XCTAssertEqual(stats.bytes,first.cgImage!.bytesPerRow*first.cgImage!.height)
        let back=try XCTUnwrap(FieldRasterArt.samples(.init(facing:.north,stage:.ready),kind:"fielder",left:false).first)
        let one=try XCTUnwrap(FieldRasterArt.image(back,kit:0x123456,skin:0xefbe91,hair:0x263b48,number:1,back:true))
        let other=try XCTUnwrap(FieldRasterArt.image(back,kit:0x123456,skin:0xefbe91,hair:0x263b48,number:99,back:true))
        XCTAssertFalse(one === other);XCTAssertNotEqual(one.pngData(),other.pngData())
        stats=FieldRasterArt.cacheMetrics.snapshot;XCTAssertEqual(stats.entries,3)
        FieldRasterArt.resetCacheForVerification();XCTAssertEqual(FieldRasterArt.cacheMetrics.snapshot.bytes,0)
    }
    func testAllPlayBoundaryFramesAreFiniteOpaqueAndPreserveSavedRules() throws {
        for pitcher in [false,true] {
            let fixtures=try MatchReplayFixture.make(pitcher:pitcher)
            XCTAssertEqual(fixtures.count, 14)
            XCTAssertEqual(fixtures.map(\.name), FieldVerificationScenario.allCases.map(\.rawValue) + ["홈런"])
            for fixture in fixtures {
                if let play=fixture.field {
                    try play.validate();let original=play
                    for left in [false,true] {for reduced in [false,true] {for size in [CGSize(width:320,height:480),CGSize(width:390,height:585)] {
                        let times=FieldVerificationScenario.moments(play).flatMap {[$0-0.001,$0,$0+0.001]}.map {max(0,min(play.duration,$0))}
                        for raw in times {
                            let time=FieldReplayPresentation.time(play,elapsed:raw,reduced:reduced,animated:true)
                            let ball=FieldBallPresentation.point(play,time:time,size:size,leftIndex:pitcher && left ? 0:nil)
                            XCTAssertTrue(ball.x.isFinite && ball.y.isFinite)
                            for index in play.fielders.indices {
                                let at=FieldNode.sample(play.fielders[index],at:time)
                                let motion=InplayFieldProjection.motion(FieldSpriteAnimation.motion(play,index:index,time:time),at:at,size:size)
                                let frames=FieldRasterArt.samples(motion,kind:index == 1 ? "catcher":"fielder",left:pitcher && left && index == 0)
                                XCTAssertEqual(frames.count,1);XCTAssertEqual(frames.first?.weight,1)
                            }
                            for runner in play.runners {
                                let display=FieldSpriteAnimation.runner(runner,play:play,time:time,reduced:reduced)
                                XCTAssertTrue(display.point.x.isFinite && display.point.y.isFinite)
                                XCTAssertFalse(FieldReplayPresentation.retired(runner,finished:false))
                            }
                            if raw<play.duration {
                                let phase=FieldReplayPresentation.phase(play,time:time,finished:false)
                                XCTAssertFalse(phase.contains("세이프"));XCTAssertFalse(phase.contains("아웃"))
                            }
                        }
                    }}}
                    XCTAssertEqual(play,original)
                } else if let event=fixture.homeRun {
                    try event.validate();let original=event
                    for raw in [0.0,event.flight/2,event.flight,event.duration-0.001,event.duration] {
                        for reduced in [false,true] {
                            let time=HomeRunPresentation.time(event,elapsed:raw,reduced:reduced)
                            for size in [CGSize(width:320,height:480),CGSize(width:390,height:585)] {
                                let p=HomeRunPresentation.ballPoint(event,time:time,size:size)
                                XCTAssertTrue((0...size.width).contains(p.x));XCTAssertTrue((0...size.height).contains(p.y))
                            }
                        }
                    }
                    XCTAssertEqual(event,original)
                }
            }
        }
    }
    func testMonotonicReplayClockMatchesContactClockAndNeverUsesWallDate() {
        let start=100.0,now=102.0
        XCTAssertEqual(FieldReplayPresentation.elapsed(start:start,handoff:nil,now:now),2)
        XCTAssertEqual(FieldReplayPresentation.elapsed(start:start,handoff:nil,now:99),0)
        XCTAssertEqual(FieldReplayPresentation.elapsed(start:nil,handoff:nil,now:now),0)
        let handoff=FieldContactHandoff(startedAt:101,cutAt:101.28,sourcePoint:.zero)
        XCTAssertEqual(FieldReplayPresentation.elapsed(start:start,handoff:handoff,now:now),1)
    }
    func testIntegratedNativeStillsBothRolesAndReducedMotionRemainReadOnly() throws {
        for pitcher in [false,true] {
            for fixture in try MatchReplayFixture.make(pitcher:pitcher) {
                let view=MatchReplaySample(sample:fixture,pitcher:pitcher,left:pitcher,time:fixture.duration*0.55,reduced:false).frame(width:320,height:600)
                let renderer=ImageRenderer(content:view);renderer.scale=1
                let shot=XCTAttachment(image:try XCTUnwrap(renderer.uiImage));shot.name="Integrated native \(pitcher ? "pitcher":"batter") \(fixture.name)";shot.lifetime = .keepAlways;add(shot)
                let reduced=MatchReplaySample(sample:fixture,pitcher:pitcher,left:!pitcher,time:fixture.duration,reduced:true).frame(width:390,height:680)
                XCTAssertNotNil(ImageRenderer(content:reduced).uiImage)
            }
        }
    }
}

@MainActor final class MatchMotionPreparationTests:XCTestCase {
    func testReplayPreparationReusesExactPixelsWithoutSharingDifferentKitsOrNumbers() async throws {
        FieldRasterArt.resetCacheForVerification()
        defer { FieldRasterArt.resetCacheForVerification() }
        let sample = try XCTUnwrap(FieldRasterArt.samples(.init(facing: .north, stage: .ready), kind: "fielder", left: false).first)
        func request(_ number: Int, _ color: Int) -> FieldRasterArt.Request {
            .init(sample: sample, kit: color, skin: 0xefbe91, hair: 0x263b48, number: number, back: true)
        }
        let a = request(17, 0x246860), b = request(23, 0x246860), c = request(17, 0x815526)
        let cold = await FieldRasterArt.prepare([a.key: a])
        let image = try XCTUnwrap(cold?.images[a.key])
        let warm = await FieldRasterArt.prepare([a.key: a, b.key: b, c.key: c])
        XCTAssertEqual(warm?.images.count, 3)
        XCTAssertTrue(warm?.images[a.key] === image)
        XCTAssertFalse(warm?.images[b.key] === image)
        XCTAssertFalse(warm?.images[c.key] === image)
        let cancelled = Task { @MainActor in await FieldRasterArt.prepare([a.key: a]) }
        cancelled.cancel()
        let result = await cancelled.value
        XCTAssertNil(result)
    }

    func testContactWaitHoldsTheLastPitchWithoutAdvancingTheFirstFieldFrame() {
        for rate in [1.0, 2.0, 4.0] {
            let step = ManagerSpectatorPlayback.displayStep(from: 0, to: 0.016, rate: rate)
            let held = ManagerSpectatorPlayback.advanceToContact(elapsed: 0.899, step: step,
                pitchOffset: 0.9, waitingForField: true)
            XCTAssertEqual(held, 0.9.nextDown)
            XCTAssertEqual(ManagerSpectatorPlayback.advanceToContact(elapsed: held, step: step,
                pitchOffset: 0.9, waitingForField: true), held)
            XCTAssertEqual(ManagerSpectatorPlayback.advanceToContact(elapsed: held, step: step,
                pitchOffset: 0.9, waitingForField: false), held + step)
            XCTAssertEqual(ManagerSpectatorPlayback.advanceToContact(elapsed: 0, step: step,
                pitchOffset: 0, waitingForField: true), step)
            XCTAssertEqual(ManagerSpectatorPlayback.advanceToContact(elapsed: 1, step: step,
                pitchOffset: 0.9, waitingForField: true), 1 + step)
        }
    }

    func testConcurrentRasterPreparationMatchesSerialPixelsAcrossTeamsAndHands() async throws {
        var requests:[String:FieldRasterArt.Request]=[:]
        var expected:[String:Data]=[:]
        for teamID in ["hs-ref-037","kbo-0","npb-4","mlb-12"] {
            let appearance=PlayerAppearance(kit:2).wearing(teamID:teamID)
            for kind in ["fielder","catcher","runner"] {
                for left in [false,true] {
                    for facing in [FieldFacing.north,.south] {
                        let motion=FieldSpriteMotion(facing:facing,stage:.run,gait:1)
                        for sample in FieldRasterArt.samples(motion,kind:kind,left:left) {
                            let request=FieldRasterArt.Request(sample:sample,kit:appearance.uniformColor,
                                skin:0xefbe91,hair:0x263b48,number:27,back:facing.back,style:appearance.uniformStyle)
                            requests[request.key]=request
                            let image=try XCTUnwrap(FieldRasterArt.image(sample,kit:request.kit,skin:request.skin,
                                hair:request.hair,number:27,back:facing.back,style:appearance.uniformStyle))
                            expected[request.key]=try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data
                        }
                    }
                }
            }
        }
        let generated=await FieldRasterArt.prepare(requests)
        let prepared=try XCTUnwrap(generated)
        XCTAssertEqual(Set(prepared.images.keys),Set(expected.keys))
        for (key,image) in prepared.images {
            XCTAssertEqual(try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data,expected[key],key)
        }
        let hashes=expected.mapValues { SHA256.hash(data:$0).map { String(format:"%02x",$0) }.joined() }
        let attachment=XCTAttachment(data:try JSONEncoder().encode(hashes),uniformTypeIdentifier:"public.json")
        attachment.name="raster-pixel-hashes";attachment.lifetime = .keepAlways;add(attachment)
        let empty=await FieldRasterArt.prepare([:])
        XCTAssertEqual(empty?.images.count,0)
    }
    func testV122EarlyPreparationReusesExactEventImagesAndRejectsCancellation() async throws {
        let play=try FieldVerificationScenario.groundOut.make(),replay=InplayReplay.field(play)
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        let before=try encoder.encode(play)
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(kit:2),jerseyNumber:27,ownPosition:"P",throwingHand:"left",ownTeamFielding:true)
        let preparation=FieldReplayPreparation(replay:replay,sprites:sprites)
        let mismatch=await preparation.images(for:"unrelated-event");XCTAssertNil(mismatch)
        let backupRoutes=replay.backupRoutes
        let planned=await sprites.requests(duration:replay.duration,reduced:false,actorsAt:{replay.actors(sprites,time:$0,reduced:false,finished:false,backupRoutes:backupRoutes)})
        let requests=try XCTUnwrap(planned),images=await preparation.images(for:play.eventID)
        let ready=try XCTUnwrap(images)
        XCTAssertEqual(Set(ready.images.keys),Set(requests.keys))
        let again=await preparation.images(for:play.eventID)
        for key in requests.keys {XCTAssertTrue(ready.images[key] === again?.images[key])}
        XCTAssertEqual(try encoder.encode(play),before)
        preparation.cancel();let cancelled=await preparation.images(for:play.eventID);XCTAssertNil(cancelled)
        let aborted=FieldReplayPreparation(replay:replay,sprites:sprites);aborted.cancel()
        let stopped=await aborted.images(for:play.eventID);XCTAssertNil(stopped)
    }
    func testPreparationCoversActualPosesAndPreservesReplayData() async throws {
        // Projection changes direction. Prepare and sample the same camera for both aspect ratios.
        for layout in [InplayFieldLayout.portrait, .wide] {
            try await checkPoseCoverage(layout)
        }
    }

    private func checkPoseCoverage(_ layout: InplayFieldLayout) async throws {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        for pitcher in [false,true] {
            let fixtures=try MatchReplayFixture.make(pitcher:pitcher)
            let sprites=FieldReplaySprites(appearance:PlayerAppearance(kit:2),jerseyNumber:27,ownPosition:pitcher ? "P":"CF",throwingHand:pitcher ? "left":"right",ownTeamFielding:pitcher)
            for fixture in [fixtures[0],fixtures[fixtures.count-2],fixtures.last!] {
                let before=try fixture.field.map {try encoder.encode($0)} ?? fixture.homeRun.map {try encoder.encode($0)}
                let backupRoutes=fixture.field.map(FieldBackupRoutes.make) ?? [:]
                let actors:(Double)->[FieldReplaySprites.Actor] = {time in
                    if let play=fixture.field {return sprites.actors(play,time:time,reduced:false,finished:time>=play.duration,backupRoutes:backupRoutes)}
                    return sprites.actors(fixture.homeRun!,time:time,reduced:false)
                }
                let planned=await sprites.requests(duration:fixture.duration,reduced:false,layout:layout,actorsAt:actors)
                let requests=try XCTUnwrap(planned)
                let generated=await FieldRasterArt.prepare(requests)
                let prepared=try XCTUnwrap(generated)
                XCTAssertEqual(prepared.images.count,requests.count)
                XCTAssertLessThan(prepared.bytes,48*1024*1024,"Per-play pinned pixels must fit the existing cache budget")
                for step in 0...Int(fixture.duration*59) {
                    for actor in actors(min(fixture.duration,(Double(step)+0.37)/59)) {
                        let motion=InplayFieldProjection.motion(actor.motion,at:actor.point,size:layout.sceneSize)
                        let ownKit=PlayerAppearance.kitColors[2]
                        for sample in FieldRasterArt.samples(motion,kind:actor.kind,left:actor.own && pitcher) {
                            let request=FieldRasterArt.Request(sample:sample,kit:actor.teamOwn ? ownKit:FieldReplayPresentation.opponentKit(ownKit),skin:actor.own ? PlayerAppearance.skinColors[0]:0xefbe91,hair:actor.own ? PlayerAppearance.hairColors[0]:0x263b48,number:actor.number,back:motion.facing.back && actor.kind != "catcher")
                            XCTAssertNotNil(prepared.images[request.key],"Missing \(layout.rawValue) \(fixture.name) \(actor.kind) \(step)")
                        }
                    }
                }
                if let request=requests.values.first {
                    let sample=FieldRasterArt.Sample(frame:request.frame,weight:1,unit:1,mirrored:request.mirrored,rearFacing:request.back)
                    let original=FieldRasterArt.image(sample,kit:request.kit,skin:request.skin,hair:request.hair,number:request.number,back:request.back)
                    XCTAssertEqual(prepared.images[request.key]?.pngData(),original?.pngData())
                }
                let after=try fixture.field.map {try encoder.encode($0)} ?? fixture.homeRun.map {try encoder.encode($0)}
                XCTAssertEqual(before,after)
            }
        }
    }
    func testPreparedHomeRunKeepsCutAndCompletesOnce() async throws {
        let event=try XCTUnwrap(MatchReplayFixture.make(pitcher:true).last?.homeRun)
        let windowScene=try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous=windowScene.windows.first(where:\.isKeyWindow),window=UIWindow(windowScene:windowScene)
        window.frame=CGRect(x:0,y:0,width:390,height:700)
        let now=ProcessInfo.processInfo.systemUptime
        var resolved=0,completed=0,resolvedAt=0.0
        MatchRenderMetrics.reset();MatchRenderMetrics.enabled=true
        defer {MatchRenderMetrics.enabled=false;window.isHidden=true;window.rootViewController=nil;previous?.makeKey()}
        let handoff=FieldContactHandoff(startedAt:now-event.duration+0.9,cutAt:now,sourcePoint:.zero)
        window.rootViewController=UIHostingController(rootView:HomeRunReplayBoard(event:event,appearance:PlayerAppearance(kit:2),jerseyNumber:27,throwingHand:"left",ownTeamFielding:true,handoff:handoff,preparesMotion:true,onResolved:{resolved+=1;resolvedAt=ProcessInfo.processInfo.systemUptime}) {completed+=1})
        window.makeKeyAndVisible()
        try await Task.sleep(for:.seconds(0.1));XCTAssertEqual(resolved,0)
        let deadline=ProcessInfo.processInfo.systemUptime+8
        while completed == 0 && ProcessInfo.processInfo.systemUptime<deadline {try await Task.sleep(for:.seconds(0.1))}
        XCTAssertEqual(resolved,1);XCTAssertEqual(completed,1)
        let preparation=try XCTUnwrap(MatchRenderMetrics.preparations.first)
        XCTAssertGreaterThan(resolvedAt-preparation.endedAt,0.6)
        let ready=try XCTUnwrap(MatchRenderMetrics.lifecycle.first {$0.name.hasPrefix("rendererReady.")})
        let clock=try XCTUnwrap(MatchRenderMetrics.lifecycle.first {$0.name == "clockStarted"})
        XCTAssertGreaterThanOrEqual(clock.at,ready.at)
        XCTAssertTrue(MatchRenderMetrics.frames.contains {$0.kind == "homeRunSprite"})
        XCTAssertEqual(MatchRenderMetrics.spriteFallbacks,0);XCTAssertEqual(MatchRenderMetrics.preparedMisses,0)
    }
    func testPreparationCancellationAndHandoffDelayPreserveCut() async throws {
        let fixture=try MatchReplayFixture.make(pitcher:false)[0]
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:1,ownPosition:"CF",throwingHand:"right",ownTeamFielding:false)
        let play=try XCTUnwrap(fixture.field),backupRoutes=FieldBackupRoutes.make(play)
        let task=Task {await sprites.requests(duration:fixture.duration,reduced:false,actorsAt:{sprites.actors(play,time:$0,reduced:false,finished:false,backupRoutes:backupRoutes)})}
        task.cancel();let cancelled=await task.value;XCTAssertNil(cancelled)
        let handoff=FieldContactHandoff(startedAt:10,cutAt:10.28,sourcePoint:CGPoint(x:0.3,y:0.4),sourceFrame:CGRect(x:1,y:2,width:3,height:4))
        let shifted=handoff.delayed(by:0.7)
        XCTAssertEqual(shifted.elapsed(at:11.1),handoff.elapsed(at:10.4),accuracy:0.000001)
        XCTAssertEqual(shifted.cutAt-shifted.startedAt,0.28,accuracy:0.000001)
        XCTAssertEqual(shifted.sourcePoint,handoff.sourcePoint);XCTAssertEqual(shifted.sourceFrame,handoff.sourceFrame)
    }
}

@MainActor final class GroundFieldSceneTests:XCTestCase {
    func testOrdinaryGroundLabelIsOnlyADiagnosticFilter() throws {
        for scenario in FieldVerificationScenario.allCases {
            let play=try scenario.make()
            XCTAssertEqual(InplayFieldScene.isOrdinaryGround(play),[FieldVerificationScenario.single,.groundOut].contains(scenario),scenario.rawValue)
        }
        var legacy=try FieldVerificationScenario.groundOut.make();legacy.battedBall=nil
        XCTAssertTrue(InplayFieldScene.isOrdinaryGround(legacy))
        var line=legacy;line.battedBall=MatchBattedBall(kind:.line,quality:0.75,contact:60,power:60,speed:110/3.6,angle:15,direction:0,distance:hypot(legacy.landing.x,legacy.landing.y),flight:legacy.flight)
        XCTAssertFalse(InplayFieldScene.isOrdinaryGround(line))
    }
    func testRetainedActorsBallAndFramesMatchCanvasGeometryAndDoNotMutatePlay() async throws {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        for pitcher in [false,true] {
            for scenario in FieldVerificationScenario.allCases {
                let play=try scenario.make(ownBatter:!pitcher),before=try encoder.encode(play)
                let sprites=FieldReplaySprites(appearance:PlayerAppearance(kit:2),jerseyNumber:27,ownPosition:pitcher ? "P":"CF",throwingHand:pitcher ? "left":"right",ownTeamFielding:pitcher)
                let backupRoutes=FieldBackupRoutes.make(play)
                let planned=await sprites.requests(duration:play.duration,reduced:false,actorsAt:{sprites.actors(play,time:$0,reduced:false,finished:false,backupRoutes:backupRoutes)})
                let requests=try XCTUnwrap(planned),generated=await FieldRasterArt.prepare(requests)
                let prepared=try XCTUnwrap(generated)
                let scene=InplayFieldScene(play:play,sprites:sprites,prepared:prepared,scoreText:"H 0 : 0 A")
                await scene.preload()
                let ids=scene.actorIDs
                let times=[0,0.28,play.pickupAt,play.releaseAt,play.ballAt,play.controlAt,play.duration]+stride(from:0.013,through:play.duration,by:1.0/60).map {$0}
                for reduced in [false,true] {
                scene.setReduced(reduced)
                for time in times {
                    scene.display(time:time,finished:time>=play.duration)
                    let expected=sprites.actors(play,time:time,reduced:reduced,finished:time>=play.duration,backupRoutes:backupRoutes)
                    XCTAssertEqual(scene.actorIDs,ids)
                    XCTAssertEqual(scene.actorPositions.count,expected.count)
                    for (position,actor) in zip(scene.actorPositions,expected) {
                        let point=InplayFieldProjection.point(actor.point,size:scene.size)
                        XCTAssertEqual(position.x,point.x,accuracy:0.0001);XCTAssertEqual(position.y,scene.size.height-point.y,accuracy:0.0001)
                    }
                    let ball=FieldBallPresentation.point(play,time:time,size:scene.size,leftIndex:pitcher ? 0:nil)
                    XCTAssertEqual(scene.ballPosition.x,ball.x,accuracy:0.0001);XCTAssertEqual(scene.ballPosition.y,scene.size.height-ball.y,accuracy:0.0001)
                    XCTAssertEqual(scene.resultVisible,time>=play.duration && FieldReplayPresentation.confirmedHitLabel(play) == nil)
                }
                }
                scene.setReduced(false)
                XCTAssertGreaterThan(scene.textureChanges,0);XCTAssertEqual(scene.fallbackTextures,0)
                XCTAssertEqual(try encoder.encode(play),before)
                let view=SKView(frame:CGRect(x:0,y:0,width:400,height:600));view.presentScene(scene)
                scene.display(time:play.releaseAt,finished:false)
                let image=try XCTUnwrap(view.texture(from:scene)?.cgImage())
                let shot=XCTAttachment(image:UIImage(cgImage:image));shot.name="SpriteKit \(pitcher ? "pitcher-left":"batter-right") \(scenario.rawValue)";shot.lifetime = .keepAlways;add(shot)
                view.presentScene(nil)
            }
        }
    }
    func testNativeHitBadgeFollowsTheRulingAndSurvivesReducedEffects() throws {
        let play = try FieldVerificationScenario.doubleHit.make(ownBatter: true)
        let batter = try XCTUnwrap(play.runners.first { $0.from == 0 })
        let arrival = try XCTUnwrap(batter.arrival(at: 2))
        let ruling = play.targetRunner == 0 ? max(arrival, play.decisionAt) : arrival
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 1, ownPosition: "CF", throwingHand: "right", ownTeamFielding: false)
        let scene = InplayFieldScene(play: play, sprites: sprites, prepared: FieldRasterArt.Prepared(images: [:]), scoreText: "H 0 : 0 A")

        scene.display(time: ruling - 0.001, finished: false)
        XCTAssertFalse(scene.hitSafeVisible)
        scene.display(time: ruling, finished: false)
        XCTAssertTrue(scene.hitSafeVisible)
        scene.setEffectsReduced(true)
        XCTAssertTrue(scene.hitSafeVisible)
        scene.setFinished(true)
        XCTAssertFalse(scene.hitSafeVisible)
        XCTAssertFalse(scene.resultVisible)
    }
    func testHomeRunBothRolesRetainSavedGeometryAndEffectsDoNotFreezeActors() async throws {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        for pitcher in [false,true] {
            let event=try XCTUnwrap(MatchReplayFixture.make(pitcher:pitcher).last?.homeRun),before=try encoder.encode(event)
            let sprites=FieldReplaySprites(appearance:PlayerAppearance(kit:2),jerseyNumber:27,ownPosition:pitcher ? "P":"CF",throwingHand:pitcher ? "left":"right",ownTeamFielding:pitcher)
            let planned=await sprites.requests(duration:event.duration,reduced:false,actorsAt:{sprites.actors(event,time:$0,reduced:false)})
            let requests=try XCTUnwrap(planned)
            let generated=await FieldRasterArt.prepare(requests)
            let prepared=try XCTUnwrap(generated)
            let scene=InplayFieldScene(event:event,sprites:sprites,prepared:prepared,scoreText:"H 0 : 0 A")
            await scene.preload()
            let ids=scene.actorIDs
            for effects in [false,true] {
                scene.setEffectsReduced(effects)
                for time in [0.123,0.143,event.flight-0.01,event.flight+0.01,event.duration] {
                    scene.display(time:time,finished:time>=event.duration)
                    XCTAssertEqual(scene.displayedTime,time)
                    XCTAssertEqual(scene.actorIDs,ids)
                    let expected=sprites.actors(event,time:time,reduced:false)
                    XCTAssertEqual(scene.visibleActorCount,expected.count,"Runners that crossed home must not leave ghost sprites at earlier bases")
                    for (position,actor) in zip(scene.actorPositions,expected) {
                        let point=InplayFieldProjection.point(actor.point,size:scene.size)
                        XCTAssertEqual(position.x,point.x,accuracy:0.0001);XCTAssertEqual(position.y,scene.size.height-point.y,accuracy:0.0001)
                    }
                    let ball=HomeRunPresentation.ballPoint(event,time:time,size:scene.size)
                    XCTAssertEqual(scene.ballPosition.x,ball.x,accuracy:0.0001);XCTAssertEqual(scene.ballPosition.y,scene.size.height-ball.y,accuracy:0.0001)
                    XCTAssertEqual(scene.ballVisible,time<=event.flight);XCTAssertEqual(scene.resultVisible,time>=event.duration)
                    if effects {XCTAssertFalse(scene.effectsVisible)}
                }
            }
            XCTAssertEqual(scene.fallbackTextures,0);XCTAssertEqual(try encoder.encode(event),before)
        }
    }
    func testEffectsReductionPreservesFieldMotionAndSecondThrowTarget() async throws {
        let play=try FieldVerificationScenario.doublePlay.make(ownBatter:true)
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:1,ownPosition:"CF",throwingHand:"right",ownTeamFielding:false)
        let backupRoutes=FieldBackupRoutes.make(play)
        let planned=await sprites.requests(duration:play.duration,reduced:false,actorsAt:{sprites.actors(play,time:$0,reduced:false,finished:false,backupRoutes:backupRoutes)})
        let requests=try XCTUnwrap(planned)
        let generated=await FieldRasterArt.prepare(requests)
        let prepared=try XCTUnwrap(generated)
        let scene=InplayFieldScene(play:play,sprites:sprites,prepared:prepared,scoreText:"H 0 : 0 A");await scene.preload()
        let second=try XCTUnwrap(play.secondThrow)
        scene.setContactPoints(true);XCTAssertEqual(scene.contactPointCount,9)
        scene.setContactPoints(false);XCTAssertEqual(scene.contactPointCount,0)
        for time in [0.123,0.143,second.releaseAt-0.01,second.releaseAt+0.01] {
            scene.setEffectsReduced(false);scene.display(time:time,finished:false)
            let positions=scene.actorPositions,ball=scene.ballPosition
            scene.setEffectsReduced(true);XCTAssertFalse(scene.effectsVisible)
            scene.display(time:time,finished:false)
            XCTAssertEqual(scene.actorPositions,positions);XCTAssertEqual(scene.ballPosition,ball);XCTAssertFalse(scene.effectsVisible)
            let target=InplayFieldProjection.point(DetailedFieldRules.bases[time>=second.releaseAt ? 1:play.targetBase],size:scene.size)
            XCTAssertEqual(scene.targetPosition.x,target.x,accuracy:0.0001);XCTAssertEqual(scene.targetPosition.y,scene.size.height-target.y,accuracy:0.0001)
        }
    }
    func testGroundCompletionAndCancellationRemainPresentationOnly() async throws {
        let play=try FieldVerificationScenario.groundOut.make(ownBatter:true)
        let windowScene=try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous=windowScene.windows.first(where:\.isKeyWindow),window=UIWindow(windowScene:windowScene)
        window.frame=CGRect(x:0,y:0,width:390,height:700)
        var resolved=0,completed=0
        let now=ProcessInfo.processInfo.systemUptime
        window.rootViewController=UIHostingController(rootView:DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),handoff:FieldContactHandoff(startedAt:now-play.duration+0.9,cutAt:now,sourcePoint:.zero),preparesMotion:true,onResolved:{resolved+=1}) {completed+=1})
        window.makeKeyAndVisible();defer {window.isHidden=true;window.rootViewController=nil;previous?.makeKey()}
        try await Task.sleep(for:.seconds(0.1));XCTAssertEqual(resolved,0);XCTAssertEqual(completed,0)
        let deadline=ProcessInfo.processInfo.systemUptime+8
        while completed == 0 && ProcessInfo.processInfo.systemUptime<deadline {try await Task.sleep(for:.seconds(0.1))}
        XCTAssertEqual(resolved,1);XCTAssertEqual(completed,1)
        window.rootViewController=UIHostingController(rootView:DetailedFieldReplayBoard(play:play,appearance:PlayerAppearance(),preparesMotion:true,onResolved:{resolved+=1}) {completed+=1})
        try await Task.sleep(for:.seconds(0.1));window.rootViewController=nil
        try await Task.sleep(for:.seconds(0.2));XCTAssertEqual(resolved,1);XCTAssertEqual(completed,1)
    }
}

@MainActor final class InplayStartupReadinessTests:XCTestCase {
    func testRequiresTwoSettledIntervalsBeforeMovementCanStart() {
        var gate=InplayStartupReadiness()
        gate.observe(at:10);XCTAssertFalse(gate.isReady)
        gate.observe(at:10+1.0/30);XCTAssertFalse(gate.isReady)
        gate.observe(at:10+2.0/30);XCTAssertTrue(gate.isReady)
        XCTAssertEqual(gate.frameCount,3);XCTAssertEqual(gate.settledIntervals,2)
    }
    func testInitial87MillisecondGapIsPreparationRatherThanMovement() {
        var gate=InplayStartupReadiness()
        for time in [0.0,0.087424,0.120757] {gate.observe(at:time);XCTAssertFalse(gate.isReady)}
        gate.observe(at:0.154090);XCTAssertTrue(gate.isReady)
        XCTAssertEqual(gate.frameCount,4)
    }
    func testSlowFramesHaveABoundedPreparationBudgetAndReadinessIsStable() {
        var gate=InplayStartupReadiness()
        for i in 0..<5 {gate.observe(at:Double(i)*0.1);XCTAssertFalse(gate.isReady)}
        gate.observe(at:0.5);XCTAssertTrue(gate.isReady);XCTAssertEqual(gate.settledIntervals,0)
        gate.observe(at:0.6);XCTAssertEqual(gate.frameCount,6)
    }
    func testCancellingAnUnmountedSceneReleasesStartupWaitWithoutAClockOrResult() async throws {
        let play=try FieldVerificationScenario.single.make(ownBatter:true)
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:1,ownPosition:"CF",throwingHand:"right",ownTeamFielding:false)
        let backupRoutes=FieldBackupRoutes.make(play)
        let planned=await sprites.requests(duration:play.duration,reduced:false,actorsAt:{sprites.actors(play,time:$0,reduced:false,finished:false,backupRoutes:backupRoutes)})
        let requests=try XCTUnwrap(planned),generated=await FieldRasterArt.prepare(requests)
        let images=try XCTUnwrap(generated),scene=InplayFieldScene(play:play,sprites:sprites,prepared:images,scoreText:"H 0 : 0 A")
        await scene.preload();scene.display(time:0.28,finished:false)
        let task=Task {await scene.waitForStartup()};await Task.yield();task.cancel()
        let ready=await task.value;XCTAssertFalse(ready)
        XCTAssertEqual(scene.displayedTime,0.28);XCTAssertFalse(scene.resultVisible)
    }
}

@MainActor final class InplayStaticAssetPreparationTests:XCTestCase {
    func testV161PrewarmReusesCurrentVenueTexturesForFieldAndHomeRunWithoutChangingReplay() async throws {
        let stadium=StadiumIdentity(homeTeamID:"hs-ref-024")
        let play=try FieldVerificationScenario.groundOut.make()
        let homeRun=try XCTUnwrap(MatchReplayFixture.make(pitcher:false).last?.homeRun)
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        let playBefore=try encoder.encode(play),homeRunBefore=try encoder.encode(homeRun)
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(kit:1),jerseyNumber:27,ownPosition:"P",throwingHand:"left",ownTeamFielding:true)
        for layout in [InplayFieldLayout.wide,.portrait] {
            let texture=try XCTUnwrap(InplayStadiumArt.backgroundTexture(for:stadium,layout:layout))
            let ready=await InplayStadiumArt.prewarm(stadium,layout:layout)
            XCTAssertTrue(ready)
            XCTAssertTrue(InplayStadiumArt.backgroundTexture(for:stadium,layout:layout) === texture)
            XCTAssertEqual(texture.filteringMode,.nearest)
            for replay in [InplayReplay.field(play),.homeRun(homeRun)] {
                let scene=InplayFieldScene(replay:replay,sprites:sprites,prepared:FieldRasterArt.Prepared(images:[:]),scoreText:"H 0 : 0 A",stadium:stadium,layout:layout)
                let baseNode=try XCTUnwrap(scene.childNode(withName:"//inplay-field-base") as? SKSpriteNode)
                XCTAssertTrue(baseNode.texture === texture)
                XCTAssertEqual(scene.size,layout.sceneSize)
                XCTAssertEqual(scene.displayedTime,0)
                XCTAssertFalse(scene.resultVisible)
                for time in [0.0,replay.duration/2,replay.duration] {
                    scene.display(time:time,finished:time==replay.duration)
                    XCTAssertTrue(baseNode.texture === texture)
                }
            }
        }
        XCTAssertEqual(try encoder.encode(play),playBefore)
        XCTAssertEqual(try encoder.encode(homeRun),homeRunBefore)
    }
    func testV161CancelledPrewarmReturnsWithoutStartingAnotherReplay() async {
        let task=Task {@MainActor in
            await Task.yield()
            return await InplayStadiumArt.prewarm(.legacy)
        }
        task.cancel()
        let ready=await task.value
        XCTAssertFalse(ready)
    }
}

@MainActor final class MatchArenaLifecycleTests:XCTestCase {
    func testDetachedArenaPausesWithoutDiscardingSceneOrActions() {
        let view=MatchArenaSKView(frame:CGRect(x:0,y:0,width:320,height:340))
        let scene=BallparkScene(size:CGSize(width:320,height:340))
        scene.run(.wait(forDuration:10),withKey:"preserved")
        view.presentScene(scene)
        view.setCovered(false)
        XCTAssertTrue(view.isPaused)
        XCTAssertTrue(view.scene === scene)
        XCTAssertNotNil(scene.action(forKey:"preserved"))
        view.setCovered(true)
        XCTAssertTrue(view.isPaused)
        XCTAssertTrue(view.scene === scene)
    }
}

@MainActor final class LiveCareerQAStoreBoundaryTests:XCTestCase {
    func testRejectsExistingProductBundleEvenWithValidSession() {
        XCTAssertThrowsError(try LiveCareerQA.storeURL(arguments:["-qa-session",UUID().uuidString],bundleID:"dev.bm.career"))
    }
    func testRejectsMissingOrPathLikeSession() {
        for args in [[],["-qa-session"],["-qa-session","../../Career.store"]] {
            XCTAssertThrowsError(try LiveCareerQA.storeURL(arguments:args,bundleID:"dev.bm.career.performanceqa"))
        }
    }
    func testSameSessionResumesSameTemporaryStoreAndNewSessionIsIndependent() throws {
        let id=UUID().uuidString,other=UUID().uuidString
        let first=try LiveCareerQA.storeURL(arguments:["-qa-session",id],bundleID:"dev.bm.career.performanceqa")
        XCTAssertEqual(first,try LiveCareerQA.storeURL(arguments:["-qa-session",id],bundleID:"dev.bm.career.performanceqa"))
        XCTAssertNotEqual(first,try LiveCareerQA.storeURL(arguments:["-qa-session",other],bundleID:"dev.bm.career.performanceqa"))
        XCTAssertEqual(first.deletingLastPathComponent().standardizedFileURL,FileManager.default.temporaryDirectory.standardizedFileURL)
    }
}

@MainActor final class InplayCadenceReadinessTests:XCTestCase {
    func testFirstFrameGateAcceptsStableThirtyAndSixtyWithoutChangingTimeBasis() {
        for rate in [30.0,60.0] {
            var gate=InplayStartupReadiness()
            gate.observe(at:100);XCTAssertFalse(gate.isReady)
            gate.observe(at:100+1/rate);XCTAssertFalse(gate.isReady)
            gate.observe(at:100+2/rate);XCTAssertTrue(gate.isReady)
            XCTAssertEqual(gate.frameCount,3)
        }
    }
}

@MainActor final class EnduranceMetricsTests:XCTestCase {
    func testMemorySamplingContinuesAfterBoundedFrameBufferFills() async throws {
        MatchRenderMetrics.reset();MatchRenderMetrics.enabled=true
        defer {MatchRenderMetrics.enabled=false;MatchRenderMetrics.reset()}
        for _ in 0..<12_000 {MatchRenderMetrics.end("probe",started:ProcessInfo.processInfo.systemUptime)}
        XCTAssertEqual(MatchRenderMetrics.frames.count,12_000)
        let before=MatchRenderMetrics.memory.count
        try await Task.sleep(for:.milliseconds(3100))
        MatchRenderMetrics.end("probe",started:ProcessInfo.processInfo.systemUptime)
        XCTAssertEqual(MatchRenderMetrics.frames.count,12_000)
        XCTAssertGreaterThan(MatchRenderMetrics.memory.count,before)
    }
}

extension FieldTrainingTests {
    private static let reviewedTurfStadiums = [
        ("hs-ref-014", "stone"),
        ("hs-ref-024", "harbor"),
        ("kbo-3", "dome"),
        ("mlb-0", "pacific")
    ]

    func testV187ApprovedTurfResolvesInAllCamerasAndSeasonAliases() throws {
        let cameras: [(StadiumSceneDress.Camera, String, CGSize)] = [
            (.batter, "batter", CGSize(width: 1254, height: 1254)),
            (.pitcher, "pitcher", CGSize(width: 1219, height: 1290))
        ]
        for (id, profile) in Self.reviewedTurfStadiums {
            let stadium = StadiumIdentity(homeTeamID: id)
            for (camera, suffix, size) in cameras {
                let name = "stadium-turf-v187-\(profile)-\(suffix)"
                XCTAssertEqual(StadiumTurfArt.name(stadium: stadium, camera: camera), name)
                let image = try XCTUnwrap(StadiumTurfArt.image(stadium: stadium, camera: camera), name)
                XCTAssertEqual(image.size, size, name)
                let overlay = try stadiumPixelBytes(image)
                let alphaSamples = stride(from: 3, to: overlay.count, by: 4 * 31).map { overlay[$0] }
                XCTAssertGreaterThan(alphaSamples.filter { $0 == 255 }.count, 30, name)
                XCTAssertGreaterThan(alphaSamples.filter { $0 == 0 }.count, 30, name)
            }
        }
        for (alias, canonical) in [("pro-stars", "kbo-3"), ("us-pro-0", "mlb-0")] {
            let stadium = StadiumIdentity(homeTeamID: alias)
            let club = StadiumIdentity(homeTeamID: canonical)
            XCTAssertEqual(stadium.pro?.club.id, canonical)
            for (camera, _, _) in cameras {
                XCTAssertEqual(StadiumTurfArt.name(stadium: stadium, camera: camera),
                               StadiumTurfArt.name(stadium: club, camera: camera), alias)
            }
        }
        let nonReviewed = StadiumIdentity(homeTeamID: "hs-ref-001")
        XCTAssertNotNil(nonReviewed.backdrop)
        for stadium in [StadiumIdentity.legacy, nonReviewed, StadiumIdentity(homeTeamID: "kbo-0")] {
            for (camera, _, _) in cameras {
                XCTAssertNil(StadiumTurfArt.name(stadium: stadium, camera: camera), stadium.key)
                XCTAssertNil(StadiumTurfArt.image(stadium: stadium, camera: camera), stadium.key)
            }
        }
    }

    func testV187FixedCamerasCompositeTurfAndKeepInfieldDirt() throws {
        let cameras: [(PlayerRole, StadiumSceneDress.Camera, String, Int)] = [
            (.batter, .batter, "batter-field-v52", 340),
            (.pitcher, .pitcher, "pitcher-field-v52", 660)
        ]
        for (id, profile) in Self.reviewedTurfStadiums {
            let stadium = StadiumIdentity(homeTeamID: id)
            for (role, camera, baseName, protectedFromY) in cameras {
                let art = try XCTUnwrap(MatchStadiumBackdropArt.art(stadium: stadium, role: role), id)
                let base = try XCTUnwrap(MatchArt.image(baseName))
                let overlay = try XCTUnwrap(StadiumTurfArt.image(stadium: stadium, camera: camera))
                XCTAssertEqual(art.image.size, base.size)
                XCTAssertEqual(overlay.size, base.size)
                XCTAssertEqual(art.texture.filteringMode, .nearest)

                let rendered = try stadiumPixelBytes(art.image)
                let original = try stadiumPixelBytes(base)
                let turf = try stadiumPixelBytes(overlay)
                let width = try XCTUnwrap(base.cgImage).width
                let height = try XCTUnwrap(base.cgImage).height
                var changedGrass = 0
                var protectedDirt = 0
                for y in stride(from: protectedFromY, to: height, by: 21) {
                    for x in stride(from: 7, to: width, by: 23) {
                        let offset = (y * width + x) * 4
                        if turf[offset + 3] == 255 {
                            let largestDifference = (0..<3).map { abs(Int(rendered[offset + $0]) - Int(turf[offset + $0])) }.max()
                            XCTAssertLessThanOrEqual(largestDifference ?? 0, 2, "\(profile) \(role.rawValue) turf at \(x),\(y)")
                            if original[offset..<(offset + 3)] != rendered[offset..<(offset + 3)] { changedGrass += 1 }
                        }
                        let red = Int(original[offset])
                        if red > Int(original[offset + 1]) + 24, red > Int(original[offset + 2]) + 24 {
                            XCTAssertEqual(turf[offset + 3], 0, "\(profile) \(role.rawValue) dirt at \(x),\(y)")
                            XCTAssertEqual(rendered[offset..<(offset + 3)], original[offset..<(offset + 3)],
                                           "\(profile) \(role.rawValue) dirt at \(x),\(y)")
                            protectedDirt += 1
                        }
                    }
                }
                XCTAssertGreaterThan(changedGrass, 20, "\(profile) \(role.rawValue)")
                XCTAssertGreaterThan(protectedDirt, 20, "\(profile) \(role.rawValue)")

                let scene = BallparkScene(size: CGSize(width: 390, height: 420))
                scene.configure(hand: "right", kit: 2, role: role)
                let background = try XCTUnwrap(scene.childNode(withName: "fixedStadiumBackground") as? SKSpriteNode)
                let originalFrame = background.frame
                scene.setStadium(stadium)
                let venueNode = try XCTUnwrap(background.childNode(withName: "clubStadiumBackdrop") as? SKSpriteNode)
                XCTAssertTrue(venueNode.texture === art.texture)
                XCTAssertEqual(background.frame, originalFrame)
                try attachStadiumFrame(scene, name: "V187 \(profile) \(role.rawValue)")
            }
        }
    }

    func testV187InplayReusesTurfForFieldAndHomeRunWithExistingGeometry() throws {
        let event=try XCTUnwrap(MatchReplayFixture.make(pitcher:false).last?.homeRun)
        for (id,_) in Self.reviewedTurfStadiums {
            for replay in [InplayReplay.field(doublePlay()),.homeRun(event)] {
                for layout in [InplayFieldLayout.wide,.portrait] {_ = try p15AssertIntegratedVenue(id,replay:replay,layout:layout)}
            }
        }
        XCTAssertNil(InplayStadiumArt.turfArt(.legacy))
        XCTAssertNil(InplayPortraitStadiumArt.venue(for:.legacy))
    }

    func testCompactBoardFollowsFairBallPanThenRestoresVenueSlot() throws {
        let camera = InplayBoardCamera()
        let size = CGSize(width: 400, height: 600)
        let screen = CGSize(width: 320, height: 480)
        let slot = CGRect(x: 120, y: 60, width: 160, height: 40)
        let pan = CGAffineTransform(a: 1.25, b: 0, c: 0, d: 1.25, tx: -80, ty: -45)
        camera.update(pan, size: size, crossing: true)
        let view = slot.applying(CGAffineTransform(scaleX: 0.8, y: 0.8))
        let moved = view.applying(camera.transform(in: screen))
        XCTAssertEqual(moved, CGRect(x: 56, y: 24, width: 160, height: 40))
        XCTAssertTrue(camera.crossesBall)
        camera.update(.identity, size: size, crossing: false)
        XCTAssertTrue(camera.transform(in: screen).isIdentity)
        XCTAssertFalse(camera.crossesBall)
    }

    func testInningBoardAndToggleClearHomeRunTitleAcrossVenues() throws {
        let ids = try XCTUnwrap(InplayWideStadiumArt.catalog).venues.keys.sorted()
        XCTAssertEqual(ids.count, 90)
        for id in ids + ["unregistered-home"] {
            let stadium = StadiumIdentity(homeTeamID: id)
            for layout in [InplayFieldLayout.portrait, .wide] {
                for width: CGFloat in [280, 320, 380, 600] {
                    let size = CGSize(width: width, height: width / layout.aspectRatio)
                    let field = CGRect(origin: .zero, size: size)
                    let slot = InplayStadiumArt.scoreboard(stadium, in: size)?.frame
                        ?? InplayStadiumArt.legacyScoreFrame(in: size, homeRun: true)
                    let title = InplayScoreboardLayout.homeRunBanner(in: size, above: slot)
                    XCTAssertTrue(field.contains(title))
                    XCTAssertFalse(title.intersects(slot))
                    for large in [false, true] {
                        let board = InplayScoreboardLayout(size: size, slot: slot, row: large ? 36 : 22, largeText: large)
                        let label = "\(id) \(size) large \(large)"
                        XCTAssertTrue(field.contains(board.table), label)
                        XCTAssertTrue(field.contains(board.collapse), label)
                        XCTAssertEqual(board.collapse.size, CGSize(width: 44, height: 44))
                        XCTAssertLessThanOrEqual(board.collapse.maxY, board.table.minY + 0.001, label)
                        XCTAssertFalse(title.intersects(board.table), label)
                        XCTAssertFalse(title.intersects(board.collapse), label)
                    }
                }
            }
        }
    }

    func testLiveHomeRunBannerStaysOnBoardWhileCameraReturnsFromFence() throws {
        let runner = FieldRunnerProfile(speed: 60)
        var event = homeRunSample(before: [runner, runner, nil])
        event.scoreBefore = .init(home: 1, away: 0)
        XCTAssertEqual(event.celebrationKind, .goAhead)
        let original = event
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 27,
                                        ownPosition: "P", throwingHand: "right", ownTeamFielding: true)
        let stadium = StadiumIdentity(homeTeamID: "pro-stars")
        for layout in [InplayFieldLayout.portrait, .wide] {
            let scene = InplayFieldScene(replay: .homeRun(event), sprites: sprites, prepared: .init(images: [:]),
                                         scoreText: "1 : 0", stadium: stadium, layout: layout, hasInningBoard: true)
            let slot = try XCTUnwrap(InplayStadiumArt.scoreboard(stadium, in: scene.size)).frame
            let frame = InplayScoreboardLayout.homeRunBanner(in: scene.size, above: slot)
            let camera = try XCTUnwrap(scene.boardCamera)
            XCTAssertNil(scene.childNode(withName: "//inplay-scoreboard"))
            let sign = try XCTUnwrap(scene.childNode(withName: "//home-run-banner"))
            let plate = try XCTUnwrap(sign.childNode(withName: "home-run-banner-plate") as? SKSpriteNode)
            let title = try XCTUnwrap(sign.childNode(withName: "home-run-banner-title") as? SKLabelNode)
            scene.setCamera(.live)
            scene.display(time: event.flight - 0.01, finished: false)
            XCTAssertTrue(sign.isHidden)
            var tracked = false
            for frameIndex in 0...30 {
                scene.display(time: event.flight + Double(frameIndex)/30, finished: false)
                tracked = tracked || !scene.fieldTransform.isIdentity
                let viewSize = CGSize(width: 320, height: 320 / layout.aspectRatio)
                let paint = try XCTUnwrap(InplayStadiumArt.scoreboard(stadium, in: viewSize)).frame
                let actual = paint.applying(camera.transform(in: viewSize))
                let expected = slot.applying(scene.fieldTransform)
                XCTAssertEqual(actual.midX, expected.midX * 320 / scene.size.width, accuracy: 0.001)
                XCTAssertEqual(actual.midY, expected.midY * 320 / scene.size.width, accuracy: 0.001)
                XCTAssertEqual(actual.width, expected.width * 320 / scene.size.width, accuracy: 0.001)
                XCTAssertFalse(sign.isHidden)
                XCTAssertEqual(title.text, "HOME RUN", "Do not announce a lead before home arrival")
                XCTAssertTrue(plate.frame.contains(title.frame))
                let center = scene.convert(CGPoint.zero, from: plate)
                XCTAssertEqual(center.x, frame.midX, accuracy: 0.001)
                XCTAssertEqual(scene.size.height - center.y, frame.midY, accuracy: 0.001)
                XCTAssertEqual(plate.size, frame.size)
            }
            XCTAssertTrue(tracked)
            XCTAssertTrue(scene.fieldTransform.isIdentity)
            scene.display(time: event.duration, finished: true)
            XCTAssertEqual(title.text, "GO-AHEAD HOME RUN")
            XCTAssertTrue(plate.frame.contains(title.frame))
            scene.display(time: event.flight, finished: false)
            XCTAssertEqual(title.text, "HOME RUN")
            scene.display(time: event.duration, finished: true)
            XCTAssertEqual(title.text, "GO-AHEAD HOME RUN")
            XCTAssertEqual(scene["//home-run-banner-accent"].count, 1)
            XCTAssertEqual(scene["//home-run-banner"].count, 1)
            XCTAssertEqual(event, original)
        }
    }

    func testV189HomeRunBannerAndFireworksClearEveryRegisteredScoreboard() throws {
        let size = InplayFieldScene.fieldSize
        let schoolIDs = try SchoolCatalog.load().map(\.id)
        let clubIDs = ClubIdentity.all.map(\.id)
        XCTAssertEqual(schoolIDs.count, 50)
        XCTAssertEqual(clubIDs.count, 40)
        let venueBoards = try (schoolIDs + clubIDs).map { id in
            let backdrop = try XCTUnwrap(StadiumIdentity(homeTeamID: id).backdrop, id)
            return (id, InplayStadiumArt.scoreboard(backdrop, in: size).frame)
        }
        let boards = venueBoards + [("legacy", InplayStadiumArt.legacyScoreFrame(in: size, homeRun: true))]
        let sceneFrame = CGRect(origin: .zero, size: size)
        let gap = StadiumSceneDress.HomeRunLayout.scoreboardClearance
        let receipt = HomeRunPresentation.resultFrame(size: size)

        for (id, board) in boards {
            let layout = StadiumSceneDress.HomeRunLayout(size: size, scoreboardFrame: board)
            let protectedBoard = board.insetBy(dx: -gap, dy: -gap)
            XCTAssertFalse(layout.bannerFrame.isEmpty, id)
            XCTAssertTrue(sceneFrame.contains(layout.bannerFrame), id)
            XCTAssertTrue(layout.bannerFrame.intersection(protectedBoard).isEmpty, "\(id) banner")
            XCTAssertTrue(receipt.intersection(protectedBoard).isEmpty, "\(id) final receipt")
            XCTAssertEqual(layout.bursts.count, 4, id)
            for (index, burst) in layout.bursts.enumerated() {
                XCTAssertFalse(burst.bounds.isEmpty, "\(id) burst \(index)")
                XCTAssertTrue(sceneFrame.contains(burst.bounds), "\(id) full burst \(index) clipped out of scene")
                XCTAssertTrue(burst.bounds.intersection(protectedBoard).isEmpty, "\(id) full burst \(index)")
                XCTAssertTrue(burst.bounds.intersection(layout.bannerFrame).isEmpty, "\(id) burst \(index) over banner")
            }
        }
    }

    func testV189HomeRunAndHighlightRenderSameVenueWithEnglishReceipt() throws {
        let event = homeRunSample()
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(kit: 1), jerseyNumber: 27,
                                        ownPosition: "CF", throwingHand: "right", ownTeamFielding: false)
        let prepared = FieldRasterArt.Prepared(images: [:])
        for id in ["pro-falcons", "jp-pro-0", "us-pro-12"] {
            let stadium = StadiumIdentity(homeTeamID: id)
            let venue = try XCTUnwrap(stadium.backdrop, id)
            let size = InplayFieldScene.fieldSize
            let boardFrame = try XCTUnwrap(InplayStadiumArt.scoreboard(stadium,in:size)).frame
            let layout = StadiumSceneDress.HomeRunLayout(size: size, scoreboardFrame: boardFrame)
            for scoreText in ["H 3 : 2 A", "REPLAY"] {
                let scene = InplayFieldScene(event: event, sprites: sprites, prepared: prepared,
                                             scoreText: scoreText, stadium: stadium)
                let label = "\(id) \(scoreText)"
                _ = try p15AssertIntegratedVenue(id,replay:.homeRun(event),layout:.wide)
                let board = try XCTUnwrap(scene.childNode(withName: "//inplay-scoreboard"), label)
                let score = try XCTUnwrap(scene.childNode(withName: "//inplay-score") as? SKLabelNode, label)
                XCTAssertEqual(score.text, scoreText, label)
                let boardCenter = scene.convert(CGPoint.zero, from: board)
                XCTAssertEqual(boardCenter.x, boardFrame.midX, accuracy: 0.001, label)
                XCTAssertEqual(size.height - boardCenter.y, boardFrame.midY, accuracy: 0.001, label)

                let dress = try XCTUnwrap(scene.childNode(withName: "//stadiumDress-*") as? StadiumSceneDress, label)
                let banner = try XCTUnwrap(scene.childNode(withName: "//home-run-banner"), label)
                let plate = try XCTUnwrap(banner.childNode(withName: "home-run-banner-plate") as? SKSpriteNode, label)
                let title = try XCTUnwrap(banner.childNode(withName: "home-run-banner-title") as? SKLabelNode, label)
                XCTAssertEqual(title.text, "HOME RUN", label)
                XCTAssertGreaterThan(title.zPosition, plate.zPosition, label)
                let bannerCenter = scene.convert(CGPoint.zero, from: plate)
                XCTAssertEqual(bannerCenter.x, layout.bannerFrame.midX, accuracy: 0.001, label)
                XCTAssertEqual(size.height - bannerCenter.y, layout.bannerFrame.midY, accuracy: 0.001, label)
                XCTAssertEqual(plate.size, layout.bannerFrame.size, label)

                scene.display(time: event.flight - 0.01, finished: false)
                XCTAssertTrue(banner.isHidden, label)
                XCTAssertEqual(dress.effectNodeCount, 0, label)
                scene.display(time: event.flight + 0.01, finished: false)
                XCTAssertFalse(banner.isHidden, label)
                XCTAssertGreaterThan(dress.effectNodeCount, 0, label)
                let cores = scene["//home-run-firework-core"]
                XCTAssertEqual(cores.count, layout.bursts.count, label)
                for node in cores {
                    let point = scene.convert(CGPoint.zero, from: node)
                    let center = CGPoint(x: point.x, y: size.height - point.y)
                    XCTAssertTrue(layout.bursts.contains { $0.bounds.contains(center) }, label)
                    XCTAssertTrue(node.hasActions(), label)
                }

                scene.setEffectsReduced(true)
                XCTAssertFalse(banner.isHidden, label)
                XCTAssertEqual(dress.effectNodeCount, 0, label)
                scene.setFinished(true)
                let receipt = try XCTUnwrap(scene.childNode(withName: "//finalPlayResult"), label)
                let receiptTitle = try XCTUnwrap(receipt.childNode(withName: "home-run-result-title") as? SKLabelNode, label)
                let distance = try XCTUnwrap(receipt.childNode(withName: "home-run-result-distance") as? SKLabelNode, label)
                XCTAssertFalse(receipt.isHidden, label)
                XCTAssertEqual(receiptTitle.text, "SOLO HOME RUN", label)
                XCTAssertEqual(distance.text, "DISTANCE \(event.distance) m", label)
            }
        }
    }

    func testV191SpecialHomeRunEffectsGrowWithoutRestartingOrFlashingInReducedMotion() throws {
        let stadium = StadiumIdentity(homeTeamID: "pro-falcons")
        let venue = try XCTUnwrap(stadium.backdrop)
        let size = InplayFieldScene.fieldSize
        let board = InplayStadiumArt.scoreboard(venue, in: size).frame
        let layout = StadiumSceneDress.HomeRunLayout(size: size, scoreboardFrame: board)
        let styles: [MatchHomeRun.CelebrationKind] = [.standard, .goAhead, .grandSlam, .walkOff]
        var previous = 0
        for style in styles {
            let dress = StadiumSceneDress(stadium: stadium, size: size, camera: .field,
                                          hasVenueBackdrop: true, scoreboardFrame: board)
            dress.celebrate(.homeRun, reduced: false, homeRunStyle: style)
            let count = dress.effectNodeCount
            XCTAssertGreaterThan(count, previous)
            previous = count
            let sign = try XCTUnwrap(dress.childNode(withName: "//home-run-banner-title") as? SKLabelNode)
            XCTAssertEqual(sign.text, style.title ?? "HOME RUN")
            XCTAssertLessThanOrEqual(sign.frame.width, layout.bannerFrame.width)
            dress.enumerateChildNodes(withName: "//home-run-firework-core") { core, _ in
                let center = CGPoint(x: core.position.x, y: size.height - core.position.y)
                XCTAssertTrue(layout.bursts.contains { $0.bounds.contains(center) })
            }
            dress.celebrate(.homeRun, reduced: false, homeRunStyle: style)
            XCTAssertEqual(dress.effectNodeCount, count)
            XCTAssertEqual(dress.celebrationCount, 1)

            let reduced = StadiumSceneDress(stadium: stadium, size: size, camera: .field,
                                            hasVenueBackdrop: true, scoreboardFrame: board)
            reduced.celebrate(.homeRun, reduced: true, homeRunStyle: style)
            XCTAssertEqual(reduced.effectNodeCount, 0)
            XCTAssertEqual(reduced.animatedLightCount, 0)
            XCTAssertEqual((reduced.childNode(withName: "//home-run-banner-title") as? SKLabelNode)?.text,
                           style.title ?? "HOME RUN")
        }
    }

    func testV189HomeRunResultTitlesMatchNumberOfRunners() {
        let titles = ["SOLO HOME RUN", "2-RUN HOME RUN", "3-RUN HOME RUN", "GRAND SLAM"]
        for (occupiedBases, title) in titles.enumerated() {
            let before: [FieldRunnerProfile?] = (0..<3).map { $0 < occupiedBases ? FieldRunnerProfile(speed: 60) : nil }
            let event = homeRunSample(before: before)
            XCTAssertEqual(event.resultTitle, title)
            XCTAssertEqual(event.resultDistance, "DISTANCE \(event.distance) m")
        }
    }

    func testV188EveryRegisteredVenueHasTurfAndSeasonAliasesKeepTheSameDesign() throws {
        let schoolIDs = try SchoolCatalog.load().map(\.id)
        XCTAssertEqual(schoolIDs.count, 50)
        let clubs = ClubIdentity.all
        let leagues: [(ClubIdentity.League, [String], Int)] = [
            (.kbo, CareerTeamDirectory.expandedDomesticFirstIDs, 10),
            (.npb, CareerTeamDirectory.japaneseExpandedFirstIDs, 15),
            (.mlb, CareerTeamDirectory.americanExpandedFirstIDs, 15)
        ]
        let reviewedIDs = Set(Self.reviewedTurfStadiums.map { $0.0 })
        var names = Set<String>()
        for id in schoolIDs + clubs.map(\.id) {
            let stadium = StadiumIdentity(homeTeamID: id)
            XCTAssertNotNil(stadium.backdrop, id)
            let name = try XCTUnwrap(InplayStadiumArt.turfName(stadium), id)
            XCTAssertTrue(names.insert(name).inserted, id)
            if reviewedIDs.contains(id) {
                XCTAssertNil(stadium.expandedAppearance, id)
                XCTAssertEqual(name, StadiumTurfArt.name(stadium: stadium, camera: .field), id)
            } else {
                let appearance = try XCTUnwrap(stadium.expandedAppearance, id)
                XCTAssertEqual(appearance.id, id)
                XCTAssertEqual(appearance.standTint, GameUniformPalette.color(teamID: id), id)
                XCTAssertTrue(name.hasPrefix("stadium-turf-v188-"), id)
            }
        }
        XCTAssertEqual(names.count, 90)

        let brickSchool = StadiumIdentity(homeTeamID: "hs-ref-037")
        let otherBrickSchool = StadiumIdentity(homeTeamID: "hs-ref-046")
        let brickDesign = try XCTUnwrap(brickSchool.expandedAppearance)
        let otherBrickDesign = try XCTUnwrap(otherBrickSchool.expandedAppearance)
        XCTAssertEqual(brickSchool.backdrop?.imageName, otherBrickSchool.backdrop?.imageName)
        XCTAssertEqual(brickDesign.family, otherBrickDesign.family)
        XCTAssertEqual(brickDesign.standTint, otherBrickDesign.standTint)
        XCTAssertNotEqual(brickDesign.baseColor, otherBrickDesign.baseColor)
        XCTAssertNotEqual(brickDesign.bandWidth, otherBrickDesign.bandWidth)

        for (league, aliases, count) in leagues {
            XCTAssertEqual(clubs.filter { $0.league == league }.count, count)
            XCTAssertEqual(aliases.count, count)
            for (index, alias) in aliases.enumerated() {
                let canonical = StadiumIdentity(homeTeamID: "\(league.id)-\(index)")
                let actual = StadiumIdentity(homeTeamID: alias)
                XCTAssertEqual(actual.pro?.club.id, canonical.key, alias)
                XCTAssertEqual(actual.expandedAppearance, canonical.expandedAppearance, alias)
                XCTAssertEqual(actual.backdrop?.imageName, canonical.backdrop?.imageName, alias)
                XCTAssertEqual(InplayStadiumArt.turfName(actual), InplayStadiumArt.turfName(canonical), alias)
            }
        }
        for id in ["legacy-ground", "dev-harbors", "us-dev-0"] {
            let stadium = StadiumIdentity(homeTeamID: id)
            XCTAssertNil(stadium.expandedAppearance, id)
            XCTAssertNil(InplayStadiumArt.turfName(stadium), id)
        }
    }

    func testV188RepresentativeVenuesKeepTheSameDesignAcrossCamerasAndPlaybackFrames() throws {
        let play = doublePlay()
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(kit: 1), jerseyNumber: 27,
                                        ownPosition: "P", throwingHand: "left", ownTeamFielding: true)
        let prepared = FieldRasterArt.Prepared(images: [:])
        for (label, id) in Self.expandedVenueExamples {
            let stadium = StadiumIdentity(homeTeamID: id)
            let venue = try XCTUnwrap(stadium.backdrop, id)
            for role in [PlayerRole.pitcher, .batter] {
                let fixed = BallparkScene(size: CGSize(width: 390, height: 420))
                fixed.configure(hand: "right", kit: 2, role: role)
                let background = try XCTUnwrap(fixed.childNode(withName: "fixedStadiumBackground") as? SKSpriteNode)
                let originalFrame = background.frame
                let art = try XCTUnwrap(MatchStadiumBackdropArt.art(stadium: stadium, role: role), id)
                fixed.setStadium(stadium)
                let node = try XCTUnwrap(background.childNode(withName: "clubStadiumBackdrop") as? SKSpriteNode)
                XCTAssertTrue(node.texture === art.texture, "\(id)/\(role)")
                XCTAssertEqual(node.texture?.filteringMode, .nearest, id)
                XCTAssertEqual(background.frame, originalFrame, id)
                try attachStadiumFrame(fixed, name: "V188 \(label) \(role.rawValue)")
            }

            for layout in [InplayFieldLayout.wide,.portrait] {
                let scene=try p15AssertIntegratedVenue(id,replay:.field(play),layout:layout)
                try attachStadiumFrame(scene,name:"Expanded \(label) \(layout)")
            }
        }
    }

    func testV188StandsAndTurfPreserveTheScoreboardChalkAndDirt() throws {
        let base = try XCTUnwrap(InplayStadiumArt.image?.cgImage)
        let originalField = try stadiumPixelBytes(UIImage(cgImage: base))
        var sampledTurfPalettes = Set<[UInt8]>()
        for (_, id) in Self.expandedVenueExamples {
            let stadium = StadiumIdentity(homeTeamID: id)
            let venue = try XCTUnwrap(stadium.backdrop)
            let rawStand = try XCTUnwrap(InplayStadiumArt.upperArt(venue)?.image)
            let styledStand = try XCTUnwrap(InplayStadiumArt.upperArt(venue, stadium: stadium)?.image)
            let turf = try XCTUnwrap(InplayStadiumArt.turfArt(stadium)?.image)
            XCTAssertEqual(styledStand.size, rawStand.size, id)
            XCTAssertEqual(turf.size, InplayStadiumArt.size, id)
            let originalStands = try stadiumPixelBytes(rawStand)
            let styledStands = try stadiumPixelBytes(styledStand)
            let overlay = try stadiumPixelBytes(turf)
            XCTAssertFalse(originalStands.elementsEqual(styledStands), id)

            let front = venue.board.insetBy(dx: 8, dy: 8)
            let standWidth = try XCTUnwrap(rawStand.cgImage).width
            let standHeight = try XCTUnwrap(rawStand.cgImage).height
            for y in stride(from: Int(front.minY), to: Int(front.maxY), by: 7) {
                for x in stride(from: Int(front.minX), to: Int(front.maxX), by: 7) {
                    let standX = x * standWidth / 1024
                    let standY = Int(CGFloat(y) * CGFloat(standHeight) / venue.height)
                    let standOffset = (standY * standWidth + standX) * 4
                    XCTAssertEqual(originalStands[standOffset..<(standOffset + 4)],
                                   styledStands[standOffset..<(standOffset + 4)], "\(id) scoreboard")
                    XCTAssertEqual(overlay[(y * base.width + x) * 4 + 3], 0, "\(id) turf on scoreboard")
                }
            }

            var turfCoverage = 0
            var protectedDirt = 0
            var protectedChalk = 0
            var leakedIntoMarks = 0
            var paletteSample: [UInt8] = []
            for y in stride(from: 520, to: base.height, by: 7) {
                for x in stride(from: 4, to: base.width, by: 7) {
                    let offset = (y * base.width + x) * 4
                    let red = Int(originalField[offset])
                    let green = Int(originalField[offset + 1])
                    let blue = Int(originalField[offset + 2])
                    let isDirt = red > green + 24 && red > blue + 24
                    let isChalk = min(red, green, blue) > 180 && max(red, green, blue) - min(red, green, blue) < 24
                    let alpha = overlay[offset + 3]
                    if isDirt { protectedDirt += 1 }
                    if isChalk { protectedChalk += 1 }
                    if (isDirt || isChalk) && alpha > 0 { leakedIntoMarks += 1 }
                    if alpha > 200 {
                        turfCoverage += 1
                        if paletteSample.count < 120 {
                            paletteSample.append(contentsOf: overlay[offset..<(offset + 3)])
                        }
                    }
                }
            }
            XCTAssertGreaterThan(protectedDirt, 100, id)
            XCTAssertGreaterThan(protectedChalk, 5, id)
            XCTAssertEqual(leakedIntoMarks, 0, id)
            XCTAssertGreaterThan(turfCoverage, 100, id)
            XCTAssertTrue(sampledTurfPalettes.insert(paletteSample).inserted, "\(id) has the same turf as another representative venue")
        }
    }

    private static let expandedVenueExamples = [
        ("school", "hs-ref-037"), ("kbo", "kbo-0"), ("npb", "npb-4"), ("mlb", "mlb-12")
    ]

    private func stadiumPixelBytes(_ image: UIImage) throws -> [UInt8] {
        let source = try XCTUnwrap(image.cgImage)
        let width = source.width
        let height = source.height
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                                                 bitsPerComponent: 8, bytesPerRow: width * 4,
                                                 space: colorSpace, bitmapInfo: info))
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    private func attachStadiumFrame(_ scene: SKScene, name: String) throws {
        let view = SKView(frame: CGRect(origin: .zero, size: scene.size))
        view.presentScene(scene)
        defer { view.presentScene(nil) }
        let rendered = try XCTUnwrap(view.texture(from: scene)?.cgImage(), name)
        let capture = XCTAttachment(image: UIImage(cgImage: rendered))
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    func testV144EverySchoolGetsItsBundledStructureAndOwnPalette() throws {
        let catalog=try SchoolCatalog.load()
        let stadiums=try catalog.map { school in
            let stadium=try XCTUnwrap(StadiumIdentity(homeTeamID:school.id).school,school.id)
            XCTAssertEqual(stadium.name,school.name)
            XCTAssertEqual(stadium.primary,try XCTUnwrap(GameUniformPalette.color(teamID:school.id)))
            return stadium
        }
        let groups=Dictionary(grouping:stadiums,by:\.structure)
        XCTAssertEqual(groups.count,10)
        XCTAssertEqual(Set(groups.values.map(\.count)),[5])
        let reviewed:[(String,SchoolStadium.Structure)] = [
            ("001",.manualWall),("002",.steelGantry),("023",.stoneTerrace),("024",.harborCorner),
            ("029",.forestTimber),("031",.canopyFascia),("037",.brickArch),("042",.schoolWall),
            ("043",.backstopCrossbeam),("050",.basaltSide)
        ]
        for (suffix,structure) in reviewed {
            let identity=StadiumIdentity(homeTeamID:"hs-ref-"+suffix)
            XCTAssertEqual(identity.school?.structure,structure)
            let venue=try XCTUnwrap(identity.backdrop)
            let art=try XCTUnwrap(InplayStadiumArt.upperArt(venue))
            XCTAssertEqual(art.image.cgImage?.width,1024)
            XCTAssertEqual(art.image.cgImage?.height,416)
            XCTAssertEqual(art.texture.filteringMode,.nearest)
            XCTAssertTrue(CGRect(x:0,y:0,width:1024,height:416).contains(structure.board))
        }
    }

    func testV144NativeFieldAndHomeRunPlaceTheScoreInTheSchoolArtAndKeepTheBase() throws {
        let homeRun=try XCTUnwrap(MatchReplayFixture.make(pitcher:false).last?.homeRun)
        for replay in [InplayReplay.field(doublePlay()),.homeRun(homeRun)] {
            for layout in [InplayFieldLayout.wide,.portrait] {
                let scene=try p15AssertIntegratedVenue("hs-ref-024",replay:replay,layout:layout)
                try attachStadiumFrame(scene,name:"School integrated \(layout)")
            }
            for id in ["legacy", "college-0"] {
                let stadium=StadiumIdentity(homeTeamID:id)
                XCTAssertNil(InplayPortraitStadiumArt.venue(for:stadium))
                XCTAssertEqual(InplayStadiumArt.layout(for:stadium),.wide)
                let scene=InplayFieldScene(replay:replay,sprites:FieldReplaySprites(appearance:PlayerAppearance(),jerseyNumber:27,ownPosition:"P",throwingHand:"right",ownTeamFielding:true),prepared:.init(images:[:]),scoreText:"REPLAY",stadium:stadium)
                XCTAssertEqual((scene.childNode(withName:"//inplay-field-base") as? SKSpriteNode)?.texture?.size(),CGSize(width:1536,height:1024))
            }
        }
    }

    func testV145AllClubVenuesAreBundledAndCalendarAliasesResolve() throws {
        var names=Set<String>()
        for club in ClubIdentity.all {
            let identity=StadiumIdentity(homeTeamID:club.id)
            let stadium=try XCTUnwrap(identity.pro,club.id)
            let venue=stadium.backdrop
            let art=try XCTUnwrap(InplayStadiumArt.upperArt(venue),club.id)
            let layout=InplayStadiumArt.scoreboard(venue,in:InplayFieldScene.fieldSize)
            XCTAssertTrue(names.insert(venue.imageName).inserted)
            XCTAssertEqual(stadium.club,club)
            XCTAssertEqual(stadium.primary,GameUniformPalette.color(teamID:club.id))
            XCTAssertEqual(venue.logoAsset,club.asset)
            XCTAssertNotNil(UIImage(named:club.asset),club.id)
            XCTAssertEqual(art.image.cgImage?.width,768)
            XCTAssertEqual(art.image.cgImage?.height,348)
            XCTAssertEqual(art.texture.filteringMode,.nearest)
            XCTAssertTrue(CGRect(x:0,y:0,width:1024,height:464).contains(venue.board))
            let logo=try XCTUnwrap(layout.logoFrame)
            XCTAssertTrue(layout.frame.contains(logo))
            XCTAssertLessThan(logo.maxX,layout.namePosition.x)
            XCTAssertLessThan(logo.maxX,layout.scorePosition.x)
            XCTAssertLessThan(try XCTUnwrap(InplayStadiumArt.scoreboard(identity,in:InplayFieldScene.fieldSize)).frame.maxY,
                              InplayFieldProjection.point(DetailedFieldRules.bases[2],size:InplayFieldScene.fieldSize).y)
        }
        XCTAssertEqual(names.count,40)
        let leagues:[(ClubIdentity.League,[String],Int)] = [
            (.kbo,CareerTeamDirectory.domesticFirstIDs,6),
            (.npb,CareerTeamDirectory.japaneseExpandedFirstIDs,15),
            (.mlb,CareerTeamDirectory.americanExpandedFirstIDs,15)
        ]
        for (league,ids,count) in leagues {
            XCTAssertEqual(ids.count,count)
            for (index,id) in ids.enumerated() {
                XCTAssertEqual(StadiumIdentity(homeTeamID:id).pro?.club.id,"\(league.id)-\(index)")
            }
        }
        XCTAssertNil(StadiumIdentity(homeTeamID:"dev-harbors").pro)
        XCTAssertNil(StadiumIdentity(homeTeamID:"us-dev-0").pro)
    }

    func testV147ExpansionClubsShareTheApprovedVenueAndHomeAwayKitsWithMatchPresentation() throws {
        let leagues: [(ClubIdentity.League, [String], Int)] = [
            (.npb, CareerTeamDirectory.japaneseExpandedFirstIDs, 8),
            (.mlb, CareerTeamDirectory.americanExpandedFirstIDs, 7)
        ]
        let base = PlayerAppearance(kit: 1)
        for (league, aliases, eastCount) in leagues {
            let clubs = ClubIdentity.all.filter { $0.league == league }
            XCTAssertEqual(clubs.filter { $0.division == .east }.count, eastCount)
            XCTAssertEqual(clubs.filter { $0.division == .west }.count, 15 - eastCount)
            let expansion = clubs.filter(\.isExpansionClub)
            XCTAssertEqual(expansion.count, 5)
            for club in expansion {
                let alias = try XCTUnwrap(aliases.dropFirst(club.index).first)
                XCTAssertEqual(CareerTeamDirectory.name(alias), club.name)
                XCTAssertFalse(try XCTUnwrap(club.city).isEmpty)
                let venue = try XCTUnwrap(StadiumIdentity(homeTeamID: alias).backdrop)
                XCTAssertEqual(venue.imageName, "pro-stadium-v147-" + club.id)
                XCTAssertEqual(venue.logoAsset, club.asset)
                let home = try XCTUnwrap(base.wearing(teamID: alias).uniformStyle)
                let away = try XCTUnwrap(base.wearing(teamID: alias, away: true).uniformStyle)
                XCTAssertEqual(home.id, club.id + ":home")
                XCTAssertEqual(away.id, club.id + ":away")
                XCTAssertNotEqual(home.body, away.body)
                XCTAssertEqual(home.mark, away.mark)
                XCTAssertTrue(home.mark.enumerated().contains { $0.offset % 4 == 3 && $0.element > 160 })
                XCTAssertEqual(GameUniformPalette.color(teamID: alias), GameUniformPalette.color(teamID: club.id))
                for isAway in [false, true] {
                    let kit = try XCTUnwrap(ClubUniformArtwork.image(club: club, away: isAway)?.cgImage)
                    XCTAssertEqual(kit.width, 768)
                    XCTAssertEqual(kit.height, 512)
                }
            }
        }
    }

    func testV145ProVenueInFieldHomeRunAndCloseUp() throws {
        let homeRun=try XCTUnwrap(MatchReplayFixture.make(pitcher:false).last?.homeRun)
        for id in ["pro-stars","jp-pro-3","us-pro-0"] {
            for replay in [InplayReplay.field(doublePlay()),.homeRun(homeRun)] {
                _ = try p15AssertIntegratedVenue(id,replay:replay,layout:.portrait)
            }
        }
        let stadium=StadiumIdentity(homeTeamID:"pro-harbors")
        for role:PlayerRole in [.batter,.pitcher] {
            let scene=BallparkScene(size:CGSize(width:320,height:340))
            scene.configure(hand:role == .pitcher ? "left":"right",kit:2,role:role)
            let background=try XCTUnwrap(scene.childNode(withName:"fixedStadiumBackground") as? SKSpriteNode)
            let originalTexture=background.texture,originalFrame=background.frame
            scene.setStadium(stadium)
            XCTAssertNotNil(scene.childNode(withName:"//match-club-logo-kbo-0"))
            XCTAssertTrue(background.texture === originalTexture)
            XCTAssertEqual(background.frame,originalFrame)
            scene.usePracticeSetting()
            XCTAssertNil(scene.childNode(withName:"//match-club-logo-kbo-0"))
        }
    }

    func testV52CustomDoublePlayAlertWaitsForFinishedAndLeavesSavedNodesUnchanged() throws {
        let play=doublePlay(),original=play
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(kit:1),jerseyNumber:27,ownPosition:"P",throwingHand:"right",ownTeamFielding:true)
        let scene=InplayFieldScene(play:play,sprites:sprites,prepared:FieldRasterArt.Prepared(images:[:]),scoreText:"H 0 : 0 A",stadium:StadiumIdentity(homeTeamID:"ground-1"))
        let result=try XCTUnwrap(scene.childNode(withName:"//finalPlayResult"))
        let dress=try XCTUnwrap(scene.childNode(withName:"//stadiumDress-*") as? StadiumSceneDress)
        scene.display(time:play.duration-0.001,finished:false)
        XCTAssertTrue(result.isHidden);XCTAssertNil(dress.celebration)
        scene.setFinished(true)
        XCTAssertFalse(result.isHidden);XCTAssertEqual(dress.celebration,.doublePlay)
        scene.setFinished(true);XCTAssertEqual(dress.celebrationCount,1)
        scene.setEffectsReduced(true);XCTAssertEqual(dress.effectNodeCount,0)
        XCTAssertEqual(play,original)
    }
}

extension FieldTrainingTests {
    func testV52FourStadiumHomeRunAndDoublePlayFinishAreReadOnlyNativeScenes() async throws {
        let windowScene=try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous=windowScene.windows.first(where: \.isKeyWindow)
        let window=UIWindow(windowScene:windowScene),controller=UIViewController()
        window.rootViewController=controller;window.makeKeyAndVisible()
        defer {window.isHidden=true;previous?.makeKey()}
        for pitcher in [false,true] {
            let homeRun=try XCTUnwrap(MatchReplayFixture.make(pitcher:pitcher).last?.homeRun)
            let dp=doublePlay(),sprites=FieldReplaySprites(appearance:PlayerAppearance(kit:2),jerseyNumber:27,ownPosition:pitcher ? "P":"CF",throwingHand:pitcher ? "left":"right",ownTeamFielding:pitcher)
            for ground in 0..<4 {for replay in [InplayReplay.homeRun(homeRun),.field(dp)] {
                let original=replay
                let backupRoutes=replay.backupRoutes
                let planned=await sprites.requests(duration:replay.duration,reduced:false,actorsAt:{replay.actors(sprites,time:$0,reduced:false,finished:false,backupRoutes:backupRoutes)})
                let requests=try XCTUnwrap(planned),images=await FieldRasterArt.prepare(requests),prepared=try XCTUnwrap(images)
                let stadium=StadiumIdentity(homeTeamID:"ground-\(ground)")
                let scene=InplayFieldScene(replay:replay,sprites:sprites,prepared:prepared,scoreText:"H 3 : 2 A",stadium:stadium)
                await scene.preload()
                let view=SKView(frame:CGRect(x:0,y:0,width:400,height:600));controller.view=view;view.presentScene(scene)
                let result=try XCTUnwrap(scene.childNode(withName:"//finalPlayResult"))
                let dress=try XCTUnwrap(scene.childNode(withName:"//stadiumDress-*") as? StadiumSceneDress)
                scene.display(time:replay.duration-0.001,finished:false);XCTAssertTrue(result.isHidden)
                if case .homeRun=replay {XCTAssertEqual(dress.celebration,.homeRun)} else {XCTAssertNil(dress.celebration)}
                scene.setFinished(true);XCTAssertFalse(result.isHidden);XCTAssertEqual(dress.celebrationCount,1)
                scene.setFinished(true);XCTAssertEqual(dress.celebrationCount,1)
                try await Task.sleep(for:.seconds(0.35))
                let image=UIImage(cgImage:try XCTUnwrap(view.texture(from:scene)?.cgImage()))
                let shot=XCTAttachment(image:image);shot.name="v52-native-\(stadium.theme.title)-\(pitcher ? "pitcher":"batter")-\(replay.metricKind)-finished";shot.lifetime = .keepAlways;add(shot)
                scene.setEffectsReduced(true);XCTAssertEqual(dress.effectNodeCount,0)
                switch (replay,original) {
                case (.field(let a),.field(let b)):XCTAssertEqual(a,b)
                case (.homeRun(let a),.homeRun(let b)):XCTAssertEqual(a,b)
                default:XCTFail("Presentation changed replay kind")
                }
                view.presentScene(nil)
            }}
        }
    }
}

extension FieldTrainingTests {
    func testV75AimBoardUsesItsOwnNormalizedCoordinatesAndClampsEdges() {
        for size in [CGSize(width: 44, height: 44), CGSize(width: 84, height: 84), CGSize(width: 390, height: 414)] {
            for value in [0.0, 0.25, 0.5, 0.75, 1] {
                let input = LocationDrillReplay.surfaceInput(at: CGPoint(x: size.width * value, y: size.height * (1-value)), in: size)
                XCTAssertEqual(input.x, value, accuracy: 0.000001)
                XCTAssertEqual(input.y, 1-value, accuracy: 0.000001)
            }
            XCTAssertEqual(LocationDrillReplay.surfaceInput(at: CGPoint(x: -20, y: 900), in: size), TrainingTarget(x: 0, y: 1))
        }
    }
    func testV75PracticeDirectionPortraitActorsAndJudgedEndpointAgree() throws {
        XCTAssertEqual(LocationDrillScene.facing(from: .zero, to: CGPoint(x: 0, y: 10)), .north)
        XCTAssertEqual(LocationDrillScene.facing(from: .zero, to: CGPoint(x: 0, y: -10)), .south)
        for hand in ["left", "right"] {
            let scene = LocationDrillScene(size: CGSize(width: 320, height: 340))
            scene.configure(kind: .control, appearance: PlayerAppearance(), number: 27, hand: hand)
            let actor = try XCTUnwrap(scene.childNode(withName: "locationActor") as? SKSpriteNode)
            XCTAssertEqual(actor.size.width, actor.size.height)
            XCTAssertEqual(actor.position.x, hand == "left" ? 61 : 259, accuracy: 0.001)
            let target = TrainingTarget(x: 0.2, y: 0.8), input = TrainingTarget(x: 0.8, y: 0.2)
            var completions = 0
            scene.play(LocationDrillReplay(kind: .control, target: target, input: input, score: 0), at: 10) { completions += 1 }
            scene.advance(at: 10 + LocationDrillReplay.windup + LocationDrillReplay.flight)
            XCTAssertEqual(completions, 0)
            let ball = try XCTUnwrap(scene.childNode(withName: "locationBall"))
            let p = LocationDrillReplay.point(input, kind: .control)
            XCTAssertEqual(ball.position.x, p.x, accuracy: 0.001)
            XCTAssertEqual(ball.position.y, 340 * (1-p.y/220), accuracy: 0.001)
            scene.advance(at: 12); scene.advance(at: 13)
            XCTAssertEqual(completions, 1)
        }
    }
}

extension FieldTrainingTests {
    func testV75ActualInplayApproachCatchThrowFramesBothRolesKeepLedger() async throws {
        let play = doublePlay(), original = try JSONEncoder().encode(doublePlay())
        for pitcher in [false, true] {
            let sprites = FieldReplaySprites(appearance: PlayerAppearance(kit: 1), jerseyNumber: 27, ownPosition: pitcher ? "P" : "SS", throwingHand: pitcher ? "left" : "right", ownTeamFielding: pitcher)
            let replay = InplayReplay.field(play)
            let backupRoutes = replay.backupRoutes
            let planned = await sprites.requests(duration: replay.duration, reduced: false, actorsAt: { replay.actors(sprites, time: $0, reduced: false, finished: false, backupRoutes: backupRoutes) })
            let requests = try XCTUnwrap(planned)
            let images = await FieldRasterArt.prepare(requests)
            let prepared = try XCTUnwrap(images)
            let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: prepared, scoreText: "연습 대진", stadium: .legacy)
            await scene.preload()
            let view = SKView(frame: CGRect(x: 0, y: 0, width: 320, height: 480)); view.presentScene(scene)
            for (label, time) in [("approach", play.pickupAt - 0.3), ("catch", play.pickupAt), ("gather", play.pickupAt + (play.releaseAt-play.pickupAt)*0.4), ("release", play.releaseAt), ("receive", play.ballAt)] {
                scene.display(time: max(0, time), finished: false)
                let image = UIImage(cgImage: try XCTUnwrap(view.texture(from: scene)?.cgImage()))
                let shot = XCTAttachment(image: image); shot.name = "v75-field-" + (pitcher ? "pitcher-" : "batter-") + label; shot.lifetime = .keepAlways; add(shot)
            }
            view.presentScene(nil)
        }
        XCTAssertEqual(play, try JSONDecoder().decode(MatchDetailedPlay.self, from: original))
    }
}

extension FieldTrainingTests {
    func testV110HomeRunFeedbackWaitsForFenceAndDoesNotReplayFromStillFrames() throws {
        for pitcher in [false,true] {for reduced in [false,true] {
            let event=try XCTUnwrap(MatchReplayFixture.make(pitcher:pitcher).last?.homeRun)
            let encoder=JSONEncoder();encoder.outputFormatting = [.sortedKeys]
            let original=try encoder.encode(event)
            let sprites=FieldReplaySprites(appearance:PlayerAppearance(kit:2),jerseyNumber:27,ownPosition:pitcher ? "P":"CF",throwingHand:"left",ownTeamFielding:pitcher)
            let scene=InplayFieldScene(replay:.homeRun(event),sprites:sprites,prepared:FieldRasterArt.Prepared(images:[:]),scoreText:"H 0 : 0 A")
            var calls=0;scene.onHomeRunFenceCrossed={calls+=1}
            scene.setEffectsReduced(reduced)
            scene.display(time:event.duration,finished:true)
            scene.emitHomeRunFeedbackIfNeeded(time:event.duration)
            XCTAssertEqual(calls,0,"Static result must be silent")
            scene.setClock(start:1,handoff:nil,reduced:false)
            scene.setPreviewTime(event.duration)
            scene.emitHomeRunFeedbackIfNeeded(time:event.duration)
            XCTAssertEqual(calls,0,"Manual preview must be silent")
            scene.setPreviewTime(nil)
            scene.emitHomeRunFeedbackIfNeeded(time:event.flight-0.001)
            XCTAssertEqual(calls,0)
            scene.emitHomeRunFeedbackIfNeeded(time:event.flight)
            scene.emitHomeRunFeedbackIfNeeded(time:event.flight+0.1)
            scene.setFinished(true);scene.emitHomeRunFeedbackIfNeeded(time:event.duration)
            XCTAssertEqual(calls,1,"Repeated frames and final result cannot repeat the cheer")
            XCTAssertEqual(try encoder.encode(event),original)
        }}
    }
}

extension FieldTrainingTests {
    func testV153HomeAndTagUpBackupsKeepThrowParticipantsAndPayloads() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 27, ownPosition: "CF", throwingHand: "left", ownTeamFielding: true)
        for play in [fly(speed: 100), relayFly()] {
            try play.validate()
            XCTAssertEqual(play.targetBase, 4)
            let bytes = try encoder.encode(play)
            let routes = FieldBackupRoutes.make(play)
            let pitcher = try XCTUnwrap(routes[0], "An idle pitcher backs up the home throw")
            let start = try XCTUnwrap(play.fielders[0].first?.point)
            let last = try XCTUnwrap(pitcher.nodes.last)
            let home = DetailedFieldRules.bases[4]
            XCTAssertEqual(pitcher.nodes.first?.point, start)
            XCTAssertLessThan(last.point.distance(to: home), start.distance(to: home))
            XCTAssertLessThan(last.point.y, home.y, "The pitcher is behind the receiver, not on the plate")
            XCTAssertGreaterThan(last.point.distance(to: home), 3)
            XCTAssertLessThanOrEqual(last.at, play.duration)
            var participants = Set([play.fielder, play.receiver])
            if let relay = play.relay { participants.insert(relay.fielder) }
            if let second = play.secondThrow { participants.insert(second.receiver) }
            for participant in participants { XCTAssertNil(routes[participant]) }
            for time in [play.flight, play.releaseAt, play.ballAt, play.controlAt] {
                let actors = sprites.actors(play, time: time, reduced: false, finished: false, backupRoutes: routes)
                let originalActors = sprites.actors(play, time: time, reduced: false, finished: false, backupRoutes: [:])
                for participant in participants { XCTAssertEqual(actors[participant].point, originalActors[participant].point) }
                XCTAssertEqual(FieldNode.sample(play.ball, at: time), FieldNode.sample(try JSONDecoder().decode(MatchDetailedPlay.self, from: bytes).ball, at: time))
            }
            XCTAssertEqual(try encoder.encode(play), bytes)
        }
    }

    func testV153DeepGapCoverUsesTwoSeparatedOutfieldersWithStaggeredReaction() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let play = relayFly(-22, 88)
        try play.validate()
        XCTAssertGreaterThanOrEqual(play.fielder, 6)
        let bytes = try encoder.encode(play)
        let routes = FieldBackupRoutes.make(play)
        let outfield = [6, 7, 8].filter { routes[$0] != nil }
        XCTAssertEqual(outfield.count, 2)
        XCTAssertNil(routes[play.fielder])
        let first = try XCTUnwrap(outfield.compactMap { routes[$0] }.min { $0.nodes[1].at < $1.nodes[1].at })
        let second = try XCTUnwrap(outfield.compactMap { routes[$0] }.max { $0.nodes[1].at < $1.nodes[1].at })
        XCTAssertLessThan(first.nodes[1].at, second.nodes[1].at)
        let a = try XCTUnwrap(first.nodes.last), b = try XCTUnwrap(second.nodes.last)
        XCTAssertGreaterThan(a.point.distance(to: b.point), 8, "Two cover paths must not converge on one spot")
        for index in outfield {
            let route = try XCTUnwrap(routes[index])
            let start = try XCTUnwrap(route.nodes.first), end = try XCTUnwrap(route.nodes.last)
            XCTAssertEqual(start.point, play.fielders[index].first?.point)
            XCTAssertLessThan(end.point.distance(to: play.landing), start.point.distance(to: play.landing))
            XCTAssertGreaterThan(end.point.distance(to: play.landing), 3)
            XCTAssertLessThanOrEqual(end.at, play.duration)
            XCTAssertEqual(route.nodes.map(\.at), route.nodes.map(\.at).sorted())
            XCTAssertTrue(route.nodes.allSatisfy { $0.at.isFinite && $0.at >= 0 && $0.at <= play.duration })
            XCTAssertEqual(route.motion(at: end.at + 0.01).stage, .ready)
            XCTAssertEqual(route.motion(at: end.at + 0.01).facing, .direction(dx: route.focus.x - end.point.x, dy: route.focus.y - end.point.y))
        }
        XCTAssertEqual(try encoder.encode(play), bytes)
    }

    func testV153MisplaySupportPreservesRecoveryAndMissedReceptionPaths() throws {
        let sprites = FieldReplaySprites(appearance: PlayerAppearance(), jerseyNumber: 27, ownPosition: "CF", throwingHand: "right", ownTeamFielding: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var sawSupport = false
        let ordinaryHit = DetailedFieldRules.resolve(half: 0, order: 0, landing: FieldPoint(x: -45, y: 90), flight: 2,
            runners: [nil, nil, nil], batter: FieldRunnerProfile(speed: 100), outs: 0, stats: nil,
            defending: false, ownBatter: true, doublePlayEnabled: true, groundBall: false, relayEnabled: true)
        let relayWithRunner = relayFly(before: [FieldRunnerProfile(speed: 60), nil, FieldRunnerProfile(speed: 100)])
        for (clean, stage, position) in [(relayFly(), 0, "CF"), (ordinaryHit, 1, "LF"),
                                         (doublePlay(position: "2B", outs: 1), 5, "2B"), (relayWithRunner, 3, "2B")] {
            let play = misplay(clean, stage: stage, position: position)
            let error = try XCTUnwrap(play.misplay)
            try play.validate()
            let bytes = try encoder.encode(play)
            let routes = FieldBackupRoutes.make(play)
            sawSupport = sawSupport || routes.values.contains { $0.focus == error.loosePoint }
            var participants = Set([play.fielder, error.fielder, error.recoverer])
            if play.ballAt > play.flight { participants.insert(play.receiver) }
            if let relay = play.relay { participants.insert(relay.fielder) }
            if let second = play.secondThrow { participants.insert(second.receiver) }
            if let miss = FieldMisplayAnimation.missedReception(play) { participants.insert(miss.fielder) }
            for participant in participants { XCTAssertNil(routes[participant]) }
            for time in [error.at, error.scatteredAt, error.recoveredAt, play.controlAt] {
                let actors = sprites.actors(play, time: time, reduced: false, finished: false, backupRoutes: routes)
                let originalActors = sprites.actors(play, time: time, reduced: false, finished: false, backupRoutes: [:])
                for participant in participants { XCTAssertEqual(actors[participant].point, originalActors[participant].point) }
            }
            for (index, route) in routes where route.focus == error.loosePoint {
                XCTAssertTrue((6...8).contains(index), "Only idle outfielders converge on the loose ball")
                XCTAssertGreaterThanOrEqual(route.nodes[1].at, error.scatteredAt)
                XCTAssertLessThanOrEqual(try XCTUnwrap(route.nodes.last).at, min(play.duration, error.recoveredAt + 0.15))
            }
            XCTAssertEqual(FieldNode.sample(play.ball, at: error.recoveredAt), error.loosePoint)
            XCTAssertEqual(try encoder.encode(play), bytes)
        }
        XCTAssertTrue(sawSupport, "At least one fixed error case must visibly receive support")
    }

    func testV153StepTimesExposeChaseAndSupportWithoutExpandingTextPhases() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let scenarios: [FieldVerificationScenario] = [.firstBasePopup, .thirdBasePopup, .deepGap, .catchBoundary]
        for scenario in scenarios {
            for ability in [30.0, 60, 85] {
                let play = try scenario.make(ability: ability)
                let bytes = try encoder.encode(play)
                try play.validate()
                XCTAssertEqual(play, try scenario.make(ability: ability), "Fixed menu cases do not redraw an outcome")
                let times = FieldReplayPresentation.stepTimes(play)
                XCTAssertEqual(times, times.sorted())
                XCTAssertEqual(times.count, Set(times).count)
                XCTAssertEqual(times.first, 0)
                XCTAssertEqual(times.last, play.duration)
                XCTAssertTrue(times.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= play.duration })
                XCTAssertTrue(times.contains(play.controlAt))
                XCTAssertEqual(FieldVerificationScenario.moments(play), times)
                let chase = play.fielders[play.fielder]
                for (start, end) in zip(chase, chase.dropFirst()) where start.point != end.point && end.at > start.at + 0.000001 {
                    let middle = (start.at + end.at) / 2
                    XCTAssertTrue(times.contains { abs($0 - middle) < 0.000001 }, "The primary chase must not jump from ready to catch")
                    XCTAssertNotEqual(FieldNode.sample(chase, at: middle), start.point)
                    XCTAssertNotEqual(FieldNode.sample(chase, at: middle), end.point)
                }
                for route in FieldBackupRoutes.make(play).values {
                    for node in route.nodes {
                        XCTAssertTrue(times.contains { abs($0 - node.at) < 0.000001 }, "Each support acceleration and arrival gets a still")
                    }
                }
                for time in times {
                    XCTAssertEqual(FieldReplayPresentation.time(play, elapsed: time, reduced: true, animated: true), time, accuracy: 0.000001)
                    XCTAssertEqual(FieldReplayPresentation.time(play, elapsed: time, reduced: false, animated: true), time)
                }
                if ability == 60, scenario == .firstBasePopup { XCTAssertEqual(play.fielder, 2) }
                if ability == 60, scenario == .thirdBasePopup { XCTAssertEqual(play.fielder, 4) }
                XCTAssertEqual(try encoder.encode(play), bytes)
            }
        }
        let popup = try FieldVerificationScenario.thirdBasePopup.make()
        let route = try XCTUnwrap(FieldBackupRoutes.make(popup)[6])
        let middle = route.nodes[2]
        XCTAssertNotEqual(FieldNode.sample(route.nodes, at: middle.at), route.nodes[0].point)
        XCTAssertNotEqual(FieldNode.sample(route.nodes, at: middle.at), route.nodes.last?.point)
        XCTAssertLessThan(FieldReplayPhaseSchedule.moments(try FieldVerificationScenario.groundOut.make()).count, 8)
        XCTAssertEqual(try FieldVerificationScenario.catchBoundary.make(ability: 0).fly?.caught, false)
        XCTAssertEqual(try FieldVerificationScenario.catchBoundary.make(ability: 100).fly?.caught, true)
    }

    func testV153PreparedNativeFramesShareSupportPositionsAtStepTimes() async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for (label, play, homeBackup) in [("home-tag-up", fly(speed: 100), true), ("deep-gap", relayFly(-22, 88), false)] {
            let bytes = try encoder.encode(play)
            let replay = InplayReplay.field(play)
            let routes = replay.backupRoutes
            let supportedIndex: Int
            if homeBackup { supportedIndex = 0 }
            else { supportedIndex = try XCTUnwrap([6, 7, 8].first { routes[$0] != nil }) }
            let route = try XCTUnwrap(routes[supportedIndex])
            let position = DetailedFieldRules.names[play.fielder]
            let sprites = FieldReplaySprites(appearance: PlayerAppearance(kit: 1).wearing(teamID: "kbo-3"), jerseyNumber: 27, ownPosition: position, throwingHand: "left", ownTeamFielding: true)
            let leftIndex = try XCTUnwrap(DetailedFieldRules.names.firstIndex(of: position))
            let requested = await sprites.requests(duration: replay.duration, reduced: false, actorsAt: {
                replay.actors(sprites, time: $0, reduced: false, finished: false, backupRoutes: routes)
            })
            let requests = try XCTUnwrap(requested)
            let generated = await FieldRasterArt.prepare(requests)
            let prepared = try XCTUnwrap(generated)
            let scene = InplayFieldScene(replay: replay, sprites: sprites, prepared: prepared, scoreText: "H 0 : 0 A", stadium: .legacy)
            await scene.preload()
            let view = SKView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
            view.presentScene(scene)
            defer { view.presentScene(nil) }
            let actorIDs = scene.actorIDs
            let steps = FieldReplayPresentation.stepTimes(play)
            for (phase, time) in [("moving", route.nodes[2].at), ("arrived", try XCTUnwrap(route.nodes.last).at)] {
                XCTAssertTrue(steps.contains { abs($0 - time) < 0.000001 })
                scene.display(time: time, finished: false)
                XCTAssertEqual(scene.actorIDs, actorIDs)
                let expected = InplayFieldProjection.point(FieldNode.sample(route.nodes, at: time), size: scene.size)
                XCTAssertEqual(scene.actorPositions[supportedIndex].x, expected.x, accuracy: 0.0001)
                XCTAssertEqual(scene.actorPositions[supportedIndex].y, scene.size.height - expected.y, accuracy: 0.0001)
                let actors = replay.actors(sprites, time: time, reduced: false, finished: false, backupRoutes: routes)
                XCTAssertEqual(actors[supportedIndex].point, FieldNode.sample(route.nodes, at: time))
                let primary = InplayFieldProjection.point(FieldNode.sample(play.fielders[play.fielder], at: time), size: scene.size)
                XCTAssertEqual(scene.actorPositions[play.fielder].x, primary.x, accuracy: 0.0001)
                XCTAssertEqual(scene.actorPositions[play.fielder].y, scene.size.height - primary.y, accuracy: 0.0001)
                let ball = FieldBallPresentation.point(play, time: time, size: scene.size, leftIndex: leftIndex)
                XCTAssertEqual(scene.ballPosition.x, ball.x, accuracy: 0.0001)
                XCTAssertEqual(scene.ballPosition.y, scene.size.height - ball.y, accuracy: 0.0001)
                XCTAssertFalse(scene.resultVisible)
                let image = try XCTUnwrap(view.texture(from: scene)?.cgImage())
                let attachment = XCTAttachment(image: UIImage(cgImage: image))
                attachment.name = "v153-\(label)-\(phase)"
                attachment.lifetime = .keepAlways
                add(attachment)
                scene.setReduced(true)
                scene.display(time: time, finished: false)
                XCTAssertEqual(scene.actorPositions[supportedIndex].x, expected.x, accuracy: 0.0001)
                XCTAssertEqual(scene.actorPositions[supportedIndex].y, scene.size.height - expected.y, accuracy: 0.0001)
                scene.setReduced(false)
            }
            XCTAssertEqual(scene.fallbackTextures, 0)
            view.presentScene(nil)
            XCTAssertEqual(try encoder.encode(play), bytes)
        }
    }
}

extension FieldTrainingTests {
    func testActiveInplayKeepsSixtyFramesAndStaticPreviewUsesThirty() {
        XCTAssertEqual(FieldReplayPresentation.framesPerSecond(finished: false, previewTime: nil, reduced: false), 60)
        XCTAssertEqual(FieldReplayPresentation.framesPerSecond(finished: true, previewTime: nil, reduced: false), 30)
        XCTAssertEqual(FieldReplayPresentation.framesPerSecond(finished: false, previewTime: 0, reduced: false), 30)
        XCTAssertEqual(FieldReplayPresentation.framesPerSecond(finished: false, previewTime: nil, reduced: true), 30)
    }

    func testCalendarTransitionRejectsDuplicateAndUnlocksAfterAction() async {
        let transition = CareerTransition()
        let finished = expectation(description: "calendar command")
        var calls = 0
        transition.perform(date: "2026-05-01", label: "날짜 진행", reduced: false) {
            calls += 1
            finished.fulfill()
        }
        transition.perform(date: "2026-05-01", label: "중복 입력", reduced: false) { calls += 1 }
        await fulfillment(of: [finished], timeout: 1)
        XCTAssertEqual(calls, 1)
        XCTAssertNil(transition.display)
    }

    func testCalendarTransitionCancellationBeforeCommitDoesNotRunAction() async {
        let transition = CareerTransition()
        var calls = 0
        transition.perform(date: "2026-05-01", label: "날짜 진행", reduced: false) { calls += 1 }
        transition.requestCancel()
        for _ in 0..<100 where transition.display != nil {try? await Task.sleep(for:.milliseconds(5))}
        XCTAssertEqual(calls, 0)
        XCTAssertNil(transition.display)
    }
}

@MainActor extension FieldTrainingTests {
    /// Compare the integrated artwork with its declared file, not obsolete stand/turf node names.
    private func p15AssertIntegratedVenue(_ id:String,replay:InplayReplay,layout:InplayFieldLayout) throws -> InplayFieldScene {
        let stadium=StadiumIdentity(homeTeamID:id)
        let sprites=FieldReplaySprites(appearance:PlayerAppearance(kit:1),jerseyNumber:27,ownPosition:"P",throwingHand:"left",ownTeamFielding:true)
        let scene=InplayFieldScene(replay:replay,sprites:sprites,prepared:.init(images:[:]),scoreText:"H 3 : 2 A",stadium:stadium,layout:layout)
        let asset:String,board:InplayWideStadiumArt.BoardRect,directory:String
        if layout == .portrait {
            let venue=try XCTUnwrap(InplayPortraitStadiumArt.venue(for:stadium))
            asset=venue.asset;board=venue.boardRect;directory=InplayPortraitStadiumArt.directory
        } else {
            let venue=try XCTUnwrap(InplayWideStadiumArt.venue(for:stadium))
            asset=venue.asset;board=venue.boardRect;directory=InplayWideStadiumArt.directory
        }
        let path=URL(fileURLWithPath:asset)
        let url=try XCTUnwrap(Bundle.main.url(forResource:path.deletingPathExtension().lastPathComponent,withExtension:path.pathExtension,subdirectory:directory+"/venues"))
        let raw=try XCTUnwrap(UIImage(contentsOfFile:url.path))
        let base=try XCTUnwrap(scene.childNode(withName:"//inplay-field-base") as? SKSpriteNode)
        let texture=try XCTUnwrap(base.texture)
        XCTAssertEqual(try stadiumPixelBytes(UIImage(cgImage:texture.cgImage())),try stadiumPixelBytes(raw),id)
        XCTAssertEqual(texture.filteringMode,.nearest);XCTAssertEqual(base.size,scene.size)
        let panel=try XCTUnwrap(scene.childNode(withName:"//inplay-scoreboard"))
        let expected=board.topLeftFrame(in:scene.size),center=scene.convert(CGPoint.zero,from:panel)
        XCTAssertEqual(center.x,expected.midX,accuracy:0.001)
        XCTAssertEqual(scene.size.height-center.y,expected.midY,accuracy:0.001)
        let score=try XCTUnwrap(scene.childNode(withName:"//inplay-score") as? SKLabelNode)
        let team=try XCTUnwrap(scene.childNode(withName:stadium.pro == nil ? "//inplay-school-name":"//inplay-club-name") as? SKLabelNode)
        XCTAssertEqual(team.text,stadium.backdrop?.name)
        let children=scene.children.count
        for time in [0.0,replay.duration/2,replay.duration] {
            scene.display(time:time,finished:time==replay.duration);scene.setScore("H 10 : 12 A")
            XCTAssertTrue(base.texture === texture);XCTAssertEqual(score.text,"H 10 : 12 A")
            XCTAssertEqual(scene.children.count,children)
        }
        return scene
    }
}

extension FieldTrainingTests {
    func testRunnerAlternatingSupportsUseTwelveOpaqueDrawingsThroughEveryHeading() throws {
        for heading in FieldFacing.allCases {
            for left in [false, true] {
                var rectangles = Set<[Double]>()
                for tick in 0...12 {
                    let stride = FieldRunnerStride(distance: Double(tick) * FieldRunnerStride.distancePerStep / 6, weight: 1)
                    let pose = FieldSpriteMotion(facing: heading, stage: .run, gait: stride.angle, runnerStride: stride)
                    let frames = FieldRasterArt.samples(pose, kind: "runner", left: left)
                    XCTAssertEqual(frames.count, 1)
                    let sample = try XCTUnwrap(frames.first)
                    XCTAssertEqual(sample.frame.file, "runner-stride-v1.png")
                    XCTAssertEqual(sample.weight, 1)
                    XCTAssertEqual(sample.mirrored, heading.horizontal < 0)
                    XCTAssertEqual(sample.rearFacing, heading == .north)
                    XCTAssertEqual(sample.bodyOffset(for: pose), pose.bodyOffset)
                    XCTAssertEqual(rectangles.insert(sample.frame.rect).inserted, tick < 12)
                    let step = (tick + (sample.mirrored ? 6 : 0)) % 12
                    XCTAssertEqual(sample.frame.action, "stride\(step)")
                    let raster = try XCTUnwrap(FieldRasterArt.image(sample, kit: 0x165336, skin: 0xdb9561,
                        hair: 0x301c18, number: 25, back: heading.back)?.cgImage)
                    XCTAssertEqual(Double(raster.width), sample.frame.rect[2])
                    XCTAssertEqual(Double(raster.height), sample.frame.rect[3])
                }
            }
        }
    }

    func testPreparedRunnerCoversMovingPhasesAndStillOnTheSameSavedRoute() async throws {
        let play = fly(speed: 100)
        let original = try JSONEncoder().encode(play)
        let replay = InplayReplay.field(play)
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: false)
        let routes = replay.backupRoutes
        let sampler = replay.actorSampler(sprites, backupRoutes: routes)
        let size = InplayFieldLayout.portrait.sceneSize
        let requests = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: routes)
        let keys = try XCTUnwrap(requests)
        var seen = Set<[Double]>()
        for tick in 0...Int(play.duration * 60) {
            let time = Double(tick) / 60
            for actor in sampler(time, false, false) where actor.kind == "runner" && actor.motion.runnerStride != nil {
                let pose = InplayFieldProjection.motion(actor.motion, at: actor.point, size: size)
                let sample = try XCTUnwrap(FieldRasterArt.samples(pose, kind: "runner", left: false).first)
                let req = FieldRasterArt.Request(sample: sample, kit: sprites.appearance.uniformColor,
                    skin: actor.colors.skin, hair: actor.colors.hair, number: actor.number, back: pose.facing.back,
                    style: sprites.appearance.uniformStyle, cut: actor.colors.cut)
                XCTAssertNotNil(keys[req.key])
                if seen.isEmpty {
                    let still = await sprites.requests(forStill: replay, at: time, layout: .portrait, backupRoutes: routes)
                    XCTAssertNotNil(still?[req.key])
                }
                seen.insert(sample.frame.rect)
            }
            XCTAssertTrue(sampler(time, true, false).allSatisfy { $0.motion.runnerStride == nil })
        }
        XCTAssertGreaterThanOrEqual(seen.count, 12)
        XCTAssertEqual(try JSONDecoder().decode(MatchDetailedPlay.self, from: original), play)
    }

    func testRunnerStrideComparisonAcrossSavedStartsStraightTurnsAndHome() throws {
        let tag = fly(speed: 100)
        let scoring = try XCTUnwrap(tag.runners.first { $0.from == 3 })
        let start = try XCTUnwrap(zip(scoring.nodes, scoring.nodes.dropFirst()).first { $0.0.point != $0.1.point }).0.at
        let lap = homeRunSample(before: [nil, nil, FieldRunnerProfile(speed: 75)])
        let hitter = try XCTUnwrap(lap.runners.first { $0.from == 0 })
        let third = try XCTUnwrap(hitter.arrival(at: 3))
        typealias Display = (Double) -> FieldSpriteAnimation.RunnerSample
        let run: Display = { FieldSpriteAnimation.runner(scoring, play: tag, time: $0) }
        let round: Display = { FieldSpriteAnimation.homeRunRunner(hitter, time: $0, reduced: false) }
        for (key, at, display) in [("push", start - 0.1, run), ("pace", start + 0.7, run),
                                   ("corner", third - 0.65, round), ("plate", scoring.arrival - 1.18, run)] {
            try baseFrames(key, start: at, display: display) { pose, _ in pose.runnerStride = nil }
        }
    }

    private func baseFrames(_ key: String, start: Double, receiving play: MatchDetailedPlay? = nil,
                              display: (Double) -> FieldSpriteAnimation.RunnerSample,
                              baseline: (inout FieldSpriteMotion, Double) -> Void) throws {
        let size = InplayFieldLayout.portrait.sceneSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let look = PlayerAppearance.creationDefault.wearing(teamID: "pro-stars")
        var path: [[Double]] = []
        var sheets: [Data] = []
        for current in [false, true] {
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 840), format: format).image { renderer in
                let c = renderer.cgContext
                for tick in 0..<60 {
                    let t = start + Double(tick) / 30
                    let actor = display(t)
                    let foot = InplayFieldProjection.point(actor.point, size: size)
                    let pose = InplayFieldProjection.motion(actor.motion, at: actor.point, size: size)
                    var row = [Double(foot.x), Double(foot.y), Double(actor.point.x), Double(actor.point.y),
                               Double(InplayFieldProjection.actorScale(actor.point, size: size)), pose.homeOpacity, t]
                    let kind = play == nil ? "runner" : "fielder"
                    if let play {
                        let t0 = min(t, play.duration)
                        let ball = FieldBallPresentation.point(play, time: t0, size: size, leftIndex: nil)
                        let bag = InplayFieldProjection.point(DetailedFieldRules.bases[play.targetBase], size: size)
                        row += [Double(ball.x), Double(ball.y), play.ballAt, Double(bag.x), Double(bag.y)]
                    }
                    if current { XCTAssertEqual(path[tick], row) } else { path.append(row) }
                    var selection = pose
                    if !current { baseline(&selection, t) }
                    guard let sample = FieldRasterArt.samples(selection, kind: kind, left: false).first,
                          let image = FieldRasterArt.image(sample, kit: look.uniformColor, skin: 0xefba8b,
                              hair: 0x271e21, number: 25, back: pose.facing.back, style: look.uniformStyle)
                    else { XCTFail("Missing base play frame"); continue }
                    let offset = sample.bodyOffset(for: selection)
                    let cell = CGRect(x: tick % 10 * 160, y: tick / 10 * 140, width: 160, height: 140)
                    c.saveGState()
                    c.clip(to: cell)
                    c.translateBy(x: cell.midX + 4 * offset.x, y: cell.maxY - 18 + 4 * offset.y)
                    c.scaleBy(x: sample.mirrored ? -4 : 4, y: 4 * (1 - pose.runnerCompression))
                    c.interpolationQuality = .none
                    let f = sample.frame, u = sample.unit
                    image.draw(in: CGRect(x: -f.pivot[0] * u, y: -f.pivot[1] * u, width: f.rect[2] * u, height: f.rect[3] * u), blendMode: .normal, alpha: pose.homeOpacity)
                    c.restoreGState()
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

extension FieldTrainingTests {
    func testSlideTimelineIncludesAllApproachAndRecoveryFramesAndStaticRequest() async throws {
        let play = try FieldVerificationScenario.doubleHit.make(ownBatter: true)
        let original = try JSONEncoder().encode(play)
        let replay = InplayReplay.field(play)
        let sprites = FieldReplaySprites(appearance: .creationDefault, jerseyNumber: 27, ownPosition: nil,
                                         throwingHand: "right", ownTeamFielding: false)
        let routes = replay.backupRoutes
        let sampler = replay.actorSampler(sprites, backupRoutes: routes)
        let size = InplayFieldLayout.portrait.sceneSize
        let requests = await sprites.timelineRequests(for: replay, layout: .portrait, backupRoutes: routes)
        let keys = try XCTUnwrap(requests)
        var seen = Set<[Double]>()
        for tick in 0...Int(play.duration * 60) {
            let time = Double(tick) / 60
            for actor in sampler(time, false, false) where actor.kind == "runner" && actor.motion.slideFrame != nil {
                let pose = InplayFieldProjection.motion(actor.motion, at: actor.point, size: size)
                let sample = try XCTUnwrap(FieldRasterArt.samples(pose, kind: "runner", left: false).first)
                let req = FieldRasterArt.Request(sample: sample, kit: sprites.appearance.uniformColor,
                    skin: actor.colors.skin, hair: actor.colors.hair, number: actor.number, back: pose.facing.back,
                    style: sprites.appearance.uniformStyle, cut: actor.colors.cut)
                XCTAssertNotNil(keys[req.key])
                if seen.isEmpty {
                    let still = await sprites.requests(forStill: replay, at: time, layout: .portrait, backupRoutes: routes)
                    XCTAssertNotNil(still?[req.key])
                }
                XCTAssertEqual(sample.frame.file, "runner-slide-v1.png")
                seen.insert(sample.frame.rect)
            }
            XCTAssertTrue(sampler(time, true, false).allSatisfy { $0.motion.slideFrame == nil })
        }
        XCTAssertGreaterThanOrEqual(seen.count, 15)
        XCTAssertEqual(try JSONDecoder().decode(MatchDetailedPlay.self, from: original), play)
    }

    func testCleatPlantsAtSavedBagAndOnlyForcesSkipTheTag() throws {
        let play = try FieldVerificationScenario.doubleHit.make()
        let batter = try XCTUnwrap(play.runners.first { $0.from == 0 })
        XCTAssertNil(FieldSpriteAnimation.runner(batter, play: play, time: try XCTUnwrap(batter.arrival(at: 1))).motion.slideFrame)
        for frame in 0..<15 {
            let offset = frame < 8 ? (Double(frame) + 0.5) * 0.34 / 8 - 0.34 : (Double(frame - 8) + 0.5) * 0.24 / 7
            let sample = FieldSpriteAnimation.runner(batter, play: play, time: batter.arrival + offset)
            XCTAssertEqual(sample.motion.slideFrame, frame)
            XCTAssertNil(sample.motion.runnerStride)
            if frame >= 8 { XCTAssertEqual(sample.point, DetailedFieldRules.bases[2]) }
            for heading in FieldFacing.allCases {
                var motion = sample.motion
                motion.facing = heading
                let art = try XCTUnwrap(FieldRasterArt.samples(motion, kind: "runner", left: false).first)
                XCTAssertEqual(art.frame.action, "slide\(frame)")
                XCTAssertEqual(art.mirrored, heading.horizontal < 0)
                let shift = frame < 12 ? 0.0 : -heading.vector.x * 4.5
                XCTAssertEqual(Double(art.bodyOffset(for: motion).x), shift, accuracy: 0.001)
            }
        }
        let force = try FieldVerificationScenario.single.make()
        for (dt, action) in [(0.0, FieldBagPose.bagPull), (0.16, .bagTurn), (0.25, .bagStand), (0.34, .bagSet)] {
            XCTAssertEqual(FieldSpriteAnimation.motion(force, index: force.receiver, time: force.controlAt + dt).bagPose, action)
        }
    }

    func testBaseArrivalComparisonForSecondThirdTagAndForce() throws {
        let second = try FieldVerificationScenario.doubleHit.make()
        let third = DetailedFieldRules.resolve(half: 0, order: 0, landing: .init(x: -41, y: 80),
            flight: hypot(41.0, 80.0) / 23.8, runners: [.init(speed: 68), nil, nil],
            batter: .init(speed: 35), outs: 0, stats: nil, defending: true, ownBatter: false,
            doublePlayEnabled: true, relayEnabled: true)
        try third.validate()
        XCTAssertFalse(third.force)
        XCTAssertFalse(third.out)
        let force = try FieldVerificationScenario.single.make()
        for (name, play, from) in [("double", second, 0), ("third", third, 1)] {
            let runner = try XCTUnwrap(play.runners.first { $0.from == from })
            try baseFrames(name, start: runner.arrival - 0.8, display: { time in
                FieldSpriteAnimation.runner(runner, play: play, time: min(time, play.duration))
            }) { pose, _ in pose.slideFrame = nil }
        }
        for (name, play) in [("tag", third), ("force", force)] {
            try baseFrames(name, start: play.controlAt - 0.8, receiving: play, display: { time in
                let t = min(time, play.duration)
                return .init(point: FieldNode.sample(play.fielders[play.receiver], at: t),
                             motion: FieldSpriteAnimation.motion(play, index: play.receiver, time: t))
            }) { pose, time in
                guard pose.bagPose != nil else { return }
                let dt = min(time, play.duration) - play.controlAt
                if play.force {
                    if time >= play.ballAt { pose.bagPose = .bagPull }
                } else if dt >= 0.12 {
                    pose.bagPose = dt < 0.19 ? .bagSweep : (dt < 0.28 ? .bagStand : .bagSet)
                }
            }
        }
        XCTAssertEqual(FieldSpriteAnimation.motion(third, index: third.receiver, time: third.controlAt + 0.16).bagPose, .bagSecure)
    }
}
