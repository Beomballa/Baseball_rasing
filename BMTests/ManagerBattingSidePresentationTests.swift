import XCTest
import UIKit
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
