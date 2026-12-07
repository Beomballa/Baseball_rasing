import XCTest
@testable import BM

@MainActor final class ManagerSpectatorPlaybackTests: XCTestCase {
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

    func testCountReadsOnlyRecordedPitchesBeforeTheDecidingBall() {
        let hit: [ManagerMatchPitch] = [.ball, .calledStrike, .foul, .foul, .ball, .inPlay]
        let count = ManagerSpectatorPlayback.countBeforeFinalPitch(hit)
        XCTAssertEqual(count.balls, 2); XCTAssertEqual(count.strikes, 2)
        let walk = ManagerSpectatorPlayback.countBeforeFinalPitch([.ball, .ball, .ball, .ball])
        XCTAssertEqual(walk.balls, 3); XCTAssertEqual(walk.strikes, 0)
        let strikeout = ManagerSpectatorPlayback.countBeforeFinalPitch([.calledStrike, .foul, .swingingStrike])
        XCTAssertEqual(strikeout.balls, 0); XCTAssertEqual(strikeout.strikes, 2)
        let first = ManagerSpectatorPlayback.countBeforeFinalPitch([.inPlay])
        XCTAssertEqual(first.balls, 0); XCTAssertEqual(first.strikes, 0)
    }

    private func finishedGame() throws -> ManagerMatchGame {
        let career = ManagerCareer(id: UUID(uuidString: "A3610000-0000-4000-8000-000000000001")!, name: "표시 검증",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        let world = try ManagerWorldGeneration.make(for: career), fixture = try XCTUnwrap(world.nextFixture)
        func team(_ id: String) throws -> ManagerMatchTeam {
            let players = world.roster(id), lineup = ManagerLineupRules.suggest(roster: players)
            return ManagerMatchTeam(teamID: id, players: players, lineup: lineup, starterID: try XCTUnwrap(lineup.rotation.first))
        }
        var game = try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID), away: team(fixture.awayID),
            rules: ManagerMatchRules(maximumInnings: 9), seed: 17)
        while !game.complete { try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true) }
        return game
    }

    func testBeforeAndAfterEachPlayHideFutureScoresOutsRunnersAndResult() throws {
        let game = try finishedGame(), official = game
        for event in game.events {
            let before = ManagerSpectatorPlayback.displayedGame(game, eventNumber: event.number, finished: false)
            XCTAssertFalse(before.complete); XCTAssertEqual(before.events.count, event.number)
            XCTAssertEqual(before.half, event.half); XCTAssertEqual(before.outs, event.outsBefore)
            XCTAssertEqual(before.bases, event.basesBefore)
            let prefix = game.events.prefix(event.number)
            XCTAssertEqual(before.awayScore, prefix.filter { $0.half.isMultiple(of: 2) }.reduce(0) { $0 + $1.scored.count })
            XCTAssertEqual(before.homeScore, prefix.filter { !$0.half.isMultiple(of: 2) }.reduce(0) { $0 + $1.scored.count })
            let after = ManagerSpectatorPlayback.displayedGame(game, eventNumber: event.number, finished: true)
            XCTAssertEqual(after.events.count, event.number + 1)
            if event.number < game.events.count - 1 { XCTAssertFalse(after.complete) }
            else { XCTAssertEqual(after, game) }
        }
        XCTAssertEqual(game, official)
    }

    func testRepeatedReviewAndSpeedDurationsDoNotMutateOfficialLedger() throws {
        let game = try finishedGame(), bytes = try JSONEncoder().encode(game)
        for _ in 0..<3 {
            for index in game.events.indices.reversed() {
                _ = ManagerSpectatorPlayback.displayedGame(game, eventNumber: index, finished: false)
                _ = ManagerSpectatorPlayback.displayedGame(game, eventNumber: index, finished: true)
                XCTAssertEqual(ManagerSpectatorPlayback.duration(of: game.events[index]), game.events[index].presentation?.stopAt)
            }
        }
        XCTAssertEqual(game, try JSONDecoder().decode(ManagerMatchGame.self, from: bytes))
        XCTAssertEqual(ManagerSpectatorPlayback.displayedGame(game, eventNumber: nil, finished: true), game)
    }

    func testLegacyMissingScenesHaveBoundedReadOnlyRecordDisplay() throws {
        var game = try finishedGame()
        for index in game.events.indices { game.events[index].presentation = nil }
        let before = game
        XCTAssertEqual(ManagerSpectatorPlayback.duration(of: game.events.first), 2)
        XCTAssertEqual(ManagerSpectatorPlayback.duration(of: nil), 0)
        let last = try XCTUnwrap(game.events.last)
        let shown = ManagerSpectatorPlayback.displayedGame(game, eventNumber: last.number, finished: false)
        XCTAssertFalse(shown.complete)
        XCTAssertEqual(game, before)
        try game.validate()
    }
    func testOnlyCreditedHomeTouchesUpdateInningAndRunTotalWhileScoringRateKeepsSelectedSpeed() throws {
        let game = try finishedGame(), original = game
        let scoring = game.events.filter { !$0.scored.isEmpty }
        XCTAssertFalse(scoring.isEmpty)
        for event in scoring {
            XCTAssertEqual(ManagerSpectatorPlayback.playbackRate(for: event, selectedSpeed: 4), 1)
            let scene = try XCTUnwrap(event.presentation)
            let credited = Set(event.scored.map(\.uuidString))
            let arrivals: [Double]
            if let play = scene.play {
                arrivals = play.runners.filter { !$0.out && $0.destination == 4 && credited.contains($0.profile.id ?? "") }.map(\.arrival)
            } else if event.outcome == .homeRun {
                let visual = ManagerSpectatorPlayback.homeRunVisual(in: game, event: event)
                let team = event.half.isMultiple(of: 2) ? game.away.teamID : game.home.teamID
                XCTAssertEqual(visual.duration, ManagerSpectatorPlayback.homeRunVisual(in: game, event: event, managedTeamID: team).duration)
                arrivals = visual.runners.filter { credited.contains($0.profile.id ?? "") }.map { $0.arrival / visual.duration * scene.stopAt }
            } else { arrivals = [scene.stopAt] }
            for arrival in arrivals {
                for time in [max(0, arrival - 0.00001), min(scene.stopAt, arrival + 0.00001)] {
                    let count = time >= scene.stopAt ? event.scored.count : arrivals.filter { $0 <= time }.count
                    XCTAssertEqual(ManagerSpectatorPlayback.visibleRuns(in: game, event: event, elapsed: time), count)
                    let before = ManagerSpectatorPlayback.displayedGame(game, eventNumber: event.number, finished: false)
                    let shown = ManagerSpectatorPlayback.displayedGame(game, eventNumber: event.number, finished: false, elapsed: time)
                    XCTAssertEqual(shown.awayScore, before.awayScore + (event.half.isMultiple(of: 2) ? count : 0))
                    XCTAssertEqual(shown.homeScore, before.homeScore + (event.half.isMultiple(of: 2) ? 0 : count))
                    XCTAssertEqual(shown.inningRuns[event.half], (before.inningRuns[event.half] ?? 0) + count)
                    XCTAssertEqual(shown.events, before.events); XCTAssertFalse(shown.complete)
                }
            }
        }
        let ordinary = try XCTUnwrap(game.events.first { $0.scored.isEmpty })
        XCTAssertEqual(ManagerSpectatorPlayback.playbackRate(for: ordinary, selectedSpeed: 4), 4)
        var legacy = try XCTUnwrap(scoring.first); legacy.presentation = nil
        XCTAssertEqual(ManagerSpectatorPlayback.playbackRate(for: legacy, selectedSpeed: 4), 4)
        XCTAssertEqual(game, original)
    }

    /// Deliberate display-only paths isolate the timing boundaries without changing a saved fixture.
    private func projectionEvent(in game: ManagerMatchGame, runners: [DetailedRunner], scored: [UUID],
                                 stopAt: Double, outcome: ManagerMatchOutcome = .single,
                                 basesBefore: [UUID?]? = nil) throws -> ManagerMatchEvent {
        let source = try XCTUnwrap(game.events.first { $0.presentation?.play != nil })
        var play = try XCTUnwrap(source.presentation?.play)
        play.runners = runners
        return ManagerMatchEvent(number: source.number, half: source.half, batterID: source.batterID,
            pitcherID: source.pitcherID, pitches: source.pitches, outcome: outcome,
            outsBefore: source.outsBefore, outsAdded: source.outsAdded,
            basesBefore: basesBefore ?? source.basesBefore, basesAfter: source.basesAfter,
            scored: scored, retired: source.retired, rbi: scored.count, fielderID: source.fielderID,
            rngBefore: source.rngBefore, rngAfter: source.rngAfter,
            presentation: ManagerMatchScene(play: outcome == .homeRun || outcome == .walk ? nil : play, stopAt: stopAt))
    }

    private func homeRunner(_ id: UUID, from: Int = 3, start: Double, arrival: Double,
                            outAt: Double? = nil) -> DetailedRunner {
        var nodes = [FieldNode(at: 0, point: DetailedFieldRules.bases[from])]
        if from < 3 { nodes.append(FieldNode(at: start - 0.2, point: DetailedFieldRules.bases[3])) }
        nodes.append(FieldNode(at: start, point: DetailedFieldRules.bases[3]))
        nodes.append(FieldNode(at: arrival, point: outAt == nil ? DetailedFieldRules.bases[4]
            : DetailedFieldRules.bases[3].towards(DetailedFieldRules.bases[4], fraction: 0.8)))
        return DetailedRunner(from: from, destination: 4,
            profile: FieldRunnerProfile(speed: 60, id: id.uuidString), nodes: nodes,
            out: outAt != nil, retiredAt: outAt)
    }

    func testScoreboardWaitsForHomeApproachAndHoldsThroughTheLastOfSeveralTouches() throws {
        let game = try finishedGame(), original = game
        let ids = Array(game.away.lineup.battingOrder.prefix(2))
        let event = try projectionEvent(in: game, runners: [
            homeRunner(ids[0], start: 2, arrival: 4),
            homeRunner(ids[1], from: 2, start: 4.3, arrival: 7)
        ], scored: ids, stopAt: 7.4)
        let alert = try XCTUnwrap(ManagerSpectatorPlayback.scoreboardAlert(in: game, event: event))
        XCTAssertEqual(alert.start, 2); XCTAssertEqual(alert.lastHomeAt, 7); XCTAssertEqual(alert.end, 8.5)
        XCTAssertFalse(alert.contains(elapsed: 1.999)); XCTAssertTrue(alert.contains(elapsed: 2))
        XCTAssertTrue(alert.contains(elapsed: 8.499)); XCTAssertFalse(alert.contains(elapsed: 8.5))
        for (time, runs) in [(1.9, 0), (3.999, 0), (4.0, 1), (6.999, 1), (7.0, 2)] {
            XCTAssertEqual(ManagerSpectatorPlayback.visibleRuns(in: game, event: event, elapsed: time), runs)
        }
        XCTAssertEqual(game, original)
    }

    func testHomeOutUsesTheRetirementClockAndDoesNotAnnounceOrAddAScore() throws {
        let game = try finishedGame(), id = game.away.lineup.battingOrder[0]
        let event = try projectionEvent(in: game,
            runners: [homeRunner(id, start: 1, arrival: 4, outAt: 2.5)], scored: [], stopAt: 4.4)
        let alert = try XCTUnwrap(ManagerSpectatorPlayback.scoreboardAlert(in: game, event: event))
        XCTAssertEqual(alert.start, 1); XCTAssertEqual(alert.lastHomeAt, 2.5); XCTAssertEqual(alert.end, 4)
        for time in [0.0, 1, 2.5, 4, 4.4] {
            XCTAssertEqual(ManagerSpectatorPlayback.visibleRuns(in: game, event: event, elapsed: time), 0)
        }
    }

    func testWalkOffExcludesLaterUnshownTouchesAndUncreditedCrossingsKeepZeroRuns() throws {
        let game = try finishedGame(), ids = Array(game.away.lineup.battingOrder.prefix(2))
        let runners = [homeRunner(ids[0], start: 1, arrival: 3), homeRunner(ids[1], start: 2, arrival: 6)]
        let winner = try projectionEvent(in: game, runners: runners, scored: [ids[0]], stopAt: 3)
        let alert = try XCTUnwrap(ManagerSpectatorPlayback.scoreboardAlert(in: game, event: winner))
        XCTAssertEqual(alert.lastHomeAt, 3); XCTAssertEqual(alert.end, 4.5)
        XCTAssertEqual(ManagerSpectatorPlayback.visibleRuns(in: game, event: winner, elapsed: 3), 1)
        let cancelled = try projectionEvent(in: game, runners: runners, scored: [], stopAt: 6.4)
        XCTAssertNotNil(ManagerSpectatorPlayback.scoreboardAlert(in: game, event: cancelled))
        XCTAssertEqual(ManagerSpectatorPlayback.visibleRuns(in: game, event: cancelled, elapsed: 6), 0)
    }

    func testHomeRunAlertUsesTheSameCompressedDisplayClockAsTheVisibleRunners() throws {
        let game = try finishedGame()
        let source = try XCTUnwrap(game.events.first { $0.presentation?.play != nil })
        let batting = source.half.isMultiple(of: 2) ? game.away : game.home
        let others = batting.lineup.battingOrder.filter { $0 != source.batterID }.prefix(3)
        let ids = Array(others) + [source.batterID]
        let event = try projectionEvent(in: game, runners: [], scored: ids, stopAt: 6,
            outcome: .homeRun, basesBefore: Array(others).map(Optional.some))
        let visual = ManagerSpectatorPlayback.homeRunVisual(in: game, event: event)
        let alert = try XCTUnwrap(ManagerSpectatorPlayback.scoreboardAlert(in: game, event: event))
        let departure = try XCTUnwrap(visual.runners.compactMap { runner in
            Array(zip(runner.nodes, runner.nodes.dropFirst())).last {
                $0.0.point == DetailedFieldRules.bases[3] && $0.1.point != $0.0.point
            }?.0.at
        }.min()) / visual.duration * 6
        XCTAssertEqual(alert.start, departure, accuracy: 0.000001)
        let lastArrival = try XCTUnwrap(visual.runners.map(\.arrival).max()) / visual.duration * 6
        XCTAssertEqual(alert.lastHomeAt, lastArrival, accuracy: 0.000001)
        XCTAssertEqual(alert.end, lastArrival + 1.5, accuracy: 0.000001)
        XCTAssertFalse(alert.contains(elapsed: max(0, departure - 0.001)))
        XCTAssertTrue(alert.contains(elapsed: lastArrival + 0.5)); XCTAssertFalse(alert.contains(elapsed: alert.end))
        XCTAssertEqual(ManagerSpectatorPlayback.visibleRuns(in: game, event: event, elapsed: 6), 4)
    }

    func testNoVisualHomePathDoesNotInventAnAlertAndReplayQueriesStayReadOnly() throws {
        let game = try finishedGame(), original = game
        var legacy = try XCTUnwrap(game.events.first); legacy.presentation = nil
        XCTAssertNil(ManagerSpectatorPlayback.scoreboardAlert(in: game, event: legacy))
        let walk = try projectionEvent(in: game, runners: [], scored: [game.away.lineup.battingOrder[0]],
            stopAt: 2, outcome: .walk)
        XCTAssertNil(ManagerSpectatorPlayback.scoreboardAlert(in: game, event: walk))
        for event in game.events {
            if let alert = ManagerSpectatorPlayback.scoreboardAlert(in: game, event: event) {
                XCTAssertFalse(alert.contains(elapsed: -.infinity))
                XCTAssertFalse(alert.contains(elapsed: .nan))
                XCTAssertFalse(alert.contains(elapsed: -1))
                for time in [alert.end, alert.start, alert.lastHomeAt, alert.start - 0.001, alert.end] {
                    XCTAssertEqual(alert.contains(elapsed: time), time >= alert.start && time < alert.end)
                }
            }
        }
        XCTAssertEqual(game, original)
    }

}
