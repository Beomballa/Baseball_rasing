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

    func testRosterIdentityFollowsThePlayerAcrossTeamsAndPreservesTheGame() throws {
        let game = try preparedGame()
        let before = game
        let original = try XCTUnwrap(game.away.players.first)
        var moved = original
        moved.teamID = game.home.teamID
        moved.number = 99
        let a = InplayIdentity.manager(original, away: true)
        let b = InplayIdentity.manager(moved)
        XCTAssertEqual(a.id, b.id)
        XCTAssertEqual(InplayColors(a.appearance), InplayColors(b.appearance))
        XCTAssertEqual(a.appearance.eyeShape, b.appearance.eyeShape)
        XCTAssertEqual(b.appearance, ManagerRosterPortrait.appearance(moved))
        XCTAssertEqual(b.number, 99)
        XCTAssertNotEqual(a.appearance.uniformTeamID, b.appearance.uniformTeamID)
        let cast = InplayCast.manager(game: game, event: nil, batting: game.away, defending: game.home)
        XCTAssertEqual(cast.defense.count, 9)
        for (position, id) in game.home.lineup.defense {
            guard position != "P" else { continue }
            let player = try XCTUnwrap(game.home.player(id))
            XCTAssertEqual(cast.defense[position]?.appearance, ManagerRosterPortrait.appearance(player))
            XCTAssertEqual(cast.defense[position]?.number, player.number)
        }
        XCTAssertEqual(game, before)
    }

    private func preparedGame() throws -> ManagerMatchGame {
        let career = ManagerCareer(id: UUID(uuidString: "A3610000-0000-4000-8000-000000000001")!, name: "표시 검증",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
        let world = try ManagerWorldGeneration.make(for: career), fixture = try XCTUnwrap(world.nextFixture)
        func team(_ id: String) throws -> ManagerMatchTeam {
            let players = world.roster(id), lineup = ManagerLineupRules.suggest(roster: players)
            return ManagerMatchTeam(teamID: id, players: players, lineup: lineup, starterID: try XCTUnwrap(lineup.rotation.first))
        }
        return try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID), away: team(fixture.awayID),
            rules: ManagerMatchRules(maximumInnings: 9), seed: 17)
    }

    private func gameBeforePinchHit() throws -> (game: ManagerMatchGame, incoming: UUID, outgoing: UUID, position: String) {
        let source = try preparedGame()
        let active = Set(source.away.lineup.battingOrder)
        let incoming = try XCTUnwrap(source.away.players.first { player in
            guard player.role == .batter, !active.contains(player.id),
                  let defenderID = source.away.lineup.defense[player.position], let defender = source.away.player(defenderID) else { return false }
            return defender.abilities.speed != player.abilities.speed
        })
        let outgoing = try XCTUnwrap(source.away.lineup.defense[incoming.position])
        let first = try XCTUnwrap(source.away.lineup.battingOrder.first { $0 != outgoing })
        var lineup = source.away.lineup
        lineup.battingOrder = [first, outgoing] + lineup.battingOrder.filter { $0 != first && $0 != outgoing }
        let away = ManagerMatchTeam(teamID: source.away.teamID, players: source.away.players, lineup: lineup,
            starterID: source.away.starterID, battingSides: source.away.battingSides)
        var game = try ManagerMatchEngine.make(fixture: source.fixture, home: source.home, away: away,
            rules: ManagerMatchRules(version: 5, maximumInnings: 9, pitchingVersion: 1,
                                     tacticsVersion: 1, battingChangeVersion: 1),
            seed: source.seed, managedTeamID: source.away.teamID)
        try recordTerminalPitch(.homeRun, in: &game)
        XCTAssertEqual(game.nextBatterID, outgoing)
        XCTAssertTrue(game.availablePinchHitters(teamID: away.teamID).contains { $0.id == incoming.id })
        return (game, incoming.id, outgoing, incoming.position)
    }

    private func finishedGame() throws -> ManagerMatchGame {
        var game = try preparedGame()
        while !game.complete { try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true) }
        return game
    }

    /// Legal controlled outcomes exercise the same checked terminal transition as generated PAs.
    private func recordTerminalPitch(_ outcome: ManagerMatchOutcome, in game: inout ManagerMatchGame,
                                     pitches supplied: [ManagerMatchPitch]? = nil) throws {
        let batter = game.battingTeam.lineup.battingOrder[game.nextOrder]
        let strikeout = outcome == .strikeout
        let walk = ManagerMatchGame.walk(game.bases, batter: batter)
        let pitches: [ManagerMatchPitch] = supplied ?? (outcome == .walk ? [.ball, .ball, .ball, .ball]
            : strikeout ? [.calledStrike, .calledStrike, .swingingStrike] : [.inPlay])
        let scored: [UUID] = outcome == .walk ? walk.scored : strikeout ? [] : game.bases.reversed().compactMap { $0 } + [batter]
        var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter,
            pitcherID: game.currentPitcherID(for: game.defendingTeam), pitches: pitches, outcome: outcome,
            outsBefore: game.outs, outsAdded: strikeout ? 1 : 0, basesBefore: game.bases,
            basesAfter: outcome == .walk ? walk.bases : strikeout && game.outs < 2 ? game.bases : [nil, nil, nil],
            scored: scored, retired: strikeout ? [batter] : [], rbi: scored.count, fielderID: nil,
            rngBefore: game.rngState,
            rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: outcome),
            presentation: ManagerMatchScene(play: nil, stopAt: ManagerMatchScene.terminalDuration(for: outcome)))
        if strikeout && game.outs == 2 { event.thirdOut = .strikeout }
        event.tactics = game.activeTactics
        try game.record(event)
    }

    private func retireUntil(_ half: Int, in game: inout ManagerMatchGame) throws {
        while game.half < half && !game.complete { try recordTerminalPitch(.strikeout, in: &game) }
    }

    private func assertCompletedDisplayStaysFinal(_ game: ManagerMatchGame,
                                                 file: StaticString = #filePath, line: UInt = #line) throws {
        try game.validate()
        XCTAssertTrue(game.complete, file: file, line: line)
        let original = game, last = try XCTUnwrap(game.events.last, file: file, line: line)
        let elapsed = ManagerSpectatorPlayback.initialElapsed(in: game)
        XCTAssertGreaterThanOrEqual(elapsed, ManagerSpectatorPlayback.duration(of: last), file: file, line: line)
        for time in [elapsed, elapsed + 1, elapsed + 10] {
            let shown = ManagerSpectatorPlayback.displayedGame(game, eventNumber: last.number, finished: true, elapsed: time)
            XCTAssertEqual(shown, original, file: file, line: line)
            XCTAssertTrue(shown.complete, file: file, line: line)
        }
        let explicitReview = ManagerSpectatorPlayback.displayedGame(game, eventNumber: last.number, finished: false)
        XCTAssertFalse(explicitReview.complete, file: file, line: line)
        XCTAssertEqual(explicitReview.outs, last.outsBefore, file: file, line: line)
        var loaded = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(game))
        try ManagerMatchEngine.advancePlateAppearance(&loaded)
        XCTAssertEqual(loaded, original, file: file, line: line)
        XCTAssertEqual(game, original, file: file, line: line)
    }

    func testBroadcastGalleryUsesOnlyRecordedPlaysAndPreservesTheOfficialGame() throws {
        let game = try finishedGame()
        let saved = game
        let clips = BroadcastClip.gallery(game, own: game.home.teamID)
        XCTAssertFalse(clips.isEmpty)
        XCTAssertEqual(clips.map(\.id).count, Set(clips.map(\.id)).count)
        XCTAssertEqual(clips.compactMap(\.eventIndex), game.events.filter {
            $0.presentation != nil && ($0.presentation?.play != nil || $0.outcome == .homeRun)
        }.map(\.number))
        for clip in clips {
            let index = try XCTUnwrap(clip.eventIndex)
            let previous = game.events.prefix(index)
            XCTAssertEqual(clip.before?.home, previous.filter { !$0.half.isMultiple(of: 2) }.reduce(0) { $0 + $1.scored.count })
            XCTAssertEqual(clip.before?.away, previous.filter { $0.half.isMultiple(of: 2) }.reduce(0) { $0 + $1.scored.count })
            XCTAssertEqual(clip.score(at: clip.duration, slow: false), clip.score(at: 0, slow: true))
        }
        XCTAssertEqual(game, saved)
        var partial = try preparedGame()
        try ManagerMatchEngine.advancePlateAppearance(&partial, capturePresentation: true)
        XCTAssertTrue(BroadcastClip.gallery(partial, own: partial.away.teamID).isEmpty)
        var compact = game
        for index in compact.events.indices { compact.events[index].presentation = nil }
        XCTAssertTrue(BroadcastClip.gallery(compact, own: game.home.teamID).isEmpty)
    }

    func testCompletedNinthLastOutReopensAtTheFinalResultWithoutRepeatingThePlateAppearance() throws {
        var game = try preparedGame()
        try retireUntil(18, in: &game)
        XCTAssertEqual(game.half, 18)
        XCTAssertEqual(game.events.last?.half, 17)
        XCTAssertEqual(game.events.last?.outsBefore, 2)
        XCTAssertEqual(game.events.last?.outsAdded, 1)
        try assertCompletedDisplayStaysFinal(game)
    }

    func testHomeLeadAfterNinthTopKeepsTheUnplayedBottomAndFinalScoreOnReopen() throws {
        var game = try preparedGame()
        try retireUntil(1, in: &game)
        try recordTerminalPitch(.homeRun, in: &game)
        try retireUntil(17, in: &game)
        XCTAssertEqual(game.half, 17)
        XCTAssertEqual(game.homeScore, 1); XCTAssertEqual(game.awayScore, 0)
        XCTAssertNil(game.inningRuns[17])
        try assertCompletedDisplayStaysFinal(game)
    }

    func testWalkOffReopensAfterTheFinalHomeTouchHoldWhileLiveScenesStillStartAtZero() throws {
        var game = try preparedGame()
        try recordTerminalPitch(.strikeout, in: &game)
        XCTAssertEqual(ManagerSpectatorPlayback.initialElapsed(in: game), 0)
        try retireUntil(17, in: &game)
        try recordTerminalPitch(.homeRun, in: &game)
        XCTAssertEqual(game.half, 17)
        let last = try XCTUnwrap(game.events.last)
        let alert = try XCTUnwrap(ManagerSpectatorPlayback.scoreboardAlert(in: game, event: last))
        let replay = try XCTUnwrap(BroadcastClip.gallery(game, own: game.home.teamID).last)
        XCTAssertEqual(replay.contacts, [.init(time: alert.lastHomeAt, label: "끝내기 · 결승 홈인")])
        XCTAssertEqual(replay.score(at: alert.lastHomeAt - 0.001, slow: false)?.home, 0)
        XCTAssertEqual(replay.score(at: alert.lastHomeAt, slow: false)?.home, 1)
        XCTAssertEqual(replay.score(at: 0, slow: true)?.home, 1)
        XCTAssertGreaterThanOrEqual(ManagerSpectatorPlayback.initialElapsed(in: game), alert.end)
        try assertCompletedDisplayStaysFinal(game)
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

    func testPlayerBoardUsesSavedHomeTouchesForBothInningAndTotalWithoutAnEarlyRun() throws {
        let first = UUID(), second = UUID(), out = UUID()
        let runners = [
            homeRunner(first, start: 1, arrival: 4),
            homeRunner(second, start: 2, arrival: 7),
            homeRunner(out, start: 3, arrival: 9, outAt: 8)
        ]
        let timeline = InplayScoreboardTimeline(runners: runners, stopAt: 9.4, officialRuns: 2,
                                               creditedIDs: Set([first.uuidString, second.uuidString]))
        let window = try XCTUnwrap(timeline.window)
        XCTAssertEqual(window.start, 1)
        XCTAssertEqual(window.lastHomeAt, 8)
        XCTAssertEqual(window.end, 9.5)
        XCTAssertFalse(window.contains(elapsed: 0.999))
        XCTAssertTrue(window.contains(elapsed: 1))
        XCTAssertTrue(window.contains(elapsed: 9.499))
        XCTAssertFalse(window.contains(elapsed: 9.5))
        let before = InplayScoreboardDisplay(away: .init(id: "away", name: "원정", total: 3),
            home: .init(id: "home", name: "홈", total: 4), half: 3, marks: ["3", "3", "0", "1", "—", "—"])
        let board = PlayerInplayScoreboard(timeline: timeline, before: before, completedScore: (away: 3, home: 6))
        for (time, runs) in [(0.0, 0), (3.999, 0), (4.0, 1), (6.999, 1), (7.0, 2), (8.0, 2), (9.5, 2)] {
            let frame = board.projection(at: time, resolved: time >= 9.4)
            XCTAssertEqual(frame.home.total, 4 + runs)
            XCTAssertEqual(frame.away.total, 3)
            XCTAssertEqual(frame.marks, ["3", "3", "0", String(1 + runs), "—", "—"])
        }
        XCTAssertEqual(board.before, before)
    }

    func testPlayerBoardLeavesUntimedRunsAndUncreditedCrossingsOutOfTheLiveScore() {
        let runner = UUID()
        let crossing = homeRunner(runner, start: 1, arrival: 3)
        let void = InplayScoreboardTimeline(runners: [crossing], stopAt: 4, officialRuns: 0)
        XCTAssertNotNil(void.window)
        XCTAssertEqual(void.visibleRuns(at: 3.5), 0)
        let walk = InplayScoreboardTimeline(runners: [], stopAt: 4, officialRuns: 1)
        XCTAssertNil(walk.window)
        XCTAssertEqual(walk.visibleRuns(at: 3.999), 0)
        XCTAssertEqual(walk.visibleRuns(at: 4), 1)
        let before = InplayScoreboardDisplay(away: .init(id: "away", name: "원정", total: 3),
            home: .init(id: "home", name: "홈", total: 0), half: 2, marks: ["—", "—", "—", "—"])
        let legacy = PlayerInplayScoreboard(timeline: nil, before: before, completedScore: (away: 4, home: 0))
        XCTAssertEqual(legacy.projection(at: 3.9, resolved: false), before)
        XCTAssertEqual(legacy.projection(at: 4, resolved: true).away.total, 4)
        XCTAssertEqual(legacy.projection(at: 4, resolved: true).marks, before.marks)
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

    func testManagerHomeRunEventStartsAtThePlayerStageAndUsesOnlyTheSavedClock() throws {
        let game = try finishedGame(), original = game
        let event = try XCTUnwrap(game.events.first { $0.outcome == .homeRun && $0.presentation != nil })
        let scene = try XCTUnwrap(event.presentation)
        let visual = ManagerSpectatorPlayback.homeRunVisual(in: game, event: event)
        let fence = visual.flight / visual.duration * scene.stopAt
        XCTAssertEqual(ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: 0), .flight)
        XCTAssertEqual(ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: fence - 0.0001), .flight)
        XCTAssertEqual(ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: fence + 0.0001), .fence)
        XCTAssertEqual(ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: scene.stopAt), .confirmed)
        XCTAssertEqual(ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: scene.stopAt + 1), .confirmed)
        XCTAssertNil(ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: .nan))
        XCTAssertNil(ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: -1))
        XCTAssertEqual(game, original)
    }

    func testNonHomeRunAndLegacyScenesNeverInventAHomeRunEvent() throws {
        let game = try finishedGame()
        let field = try XCTUnwrap(game.events.first { $0.outcome != .homeRun })
        XCTAssertNil(ManagerSpectatorPlayback.homeRunStage(in: game, event: field, elapsed: 10))
        var legacy = try XCTUnwrap(game.events.first { $0.outcome == .homeRun }); legacy.presentation = nil
        XCTAssertNil(ManagerSpectatorPlayback.homeRunStage(in: game, event: legacy, elapsed: 10))
    }

    private func sequence(_ pitches: [ManagerMatchPitch], outcome: ManagerMatchOutcome) throws
        -> (game: ManagerMatchGame, event: ManagerMatchEvent) {
        var game = try preparedGame()
        try recordTerminalPitch(outcome, in: &game, pitches: pitches)
        try game.validate()
        return (game, try XCTUnwrap(game.events.last))
    }

    func testPitchSequenceStartsAtFirstBallAndAdvancesCountsOnlyAtRecordedArrivals() throws {
        let pitches: [ManagerMatchPitch] = [.ball, .calledStrike, .foul, .foul, .ball, .inPlay]
        let sample = try sequence(pitches, outcome: .homeRun), original = sample.game
        let before = [(0, 0), (1, 0), (1, 1), (1, 2), (1, 2), (2, 2)]
        let after = [(1, 0), (1, 1), (1, 2), (1, 2), (2, 2)]
        for index in pitches.indices {
            let start = Double(index) * 1.6 + Double(pitches.prefix(index).filter { $0 == .foul }.count) * 1.2
            let ready = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: start + 0.001))
            XCTAssertEqual(ready.index, index); XCTAssertEqual(ready.number, index + 1)
            XCTAssertEqual(ready.phase, .ready)
            XCTAssertEqual(ready.balls, before[index].0); XCTAssertEqual(ready.strikes, before[index].1)
            XCTAssertFalse(ready.caption.contains("홈런"))
            let flight = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: start + 0.6))
            XCTAssertEqual(flight.phase, .flight)
            XCTAssertEqual(flight.balls, ready.balls); XCTAssertEqual(flight.strikes, ready.strikes)
            XCTAssertGreaterThan(flight.localProgress, 0); XCTAssertLessThan(flight.localProgress, 1)
            if index < pitches.count - 1 {
                let called = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: start + (pitches[index] == .foul ? 2.101 : 0.901)))
                XCTAssertEqual(called.phase, .call)
                XCTAssertEqual(called.balls, after[index].0); XCTAssertEqual(called.strikes, after[index].1)
            }
        }
        XCTAssertEqual(ManagerSpectatorPlayback.pitchSequenceOffset(of: sample.event), 11.3, accuracy: 0.000001)
        XCTAssertEqual(ManagerSpectatorPlayback.totalDuration(of: sample.event), 17.3, accuracy: 0.000001)
        XCTAssertEqual(sample.game, original)
    }

    func testRepeatedTwoStrikeFoulsKeepTwoStrikesThroughEveryDistinctPitch() throws {
        let pitches = [ManagerMatchPitch.calledStrike, .calledStrike] + Array(repeating: .foul, count: 9) + [.swingingStrike]
        let sample = try sequence(pitches, outcome: .strikeout)
        for index in 2..<pitches.count - 1 {
            let frame = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: 3.2 + Double(index - 2) * 2.8 + 2.101))
            XCTAssertEqual(frame.number, index + 1); XCTAssertEqual(frame.phase, .call)
            XCTAssertEqual(frame.balls, 0); XCTAssertEqual(frame.strikes, 2); XCTAssertEqual(frame.caption, "파울")
        }
        let cues = ManagerSpectatorPlayback.cues(in: sample.game, event: sample.event)
        XCTAssertEqual(cues.filter { $0.kind == .contact }.count, 9)
        XCTAssertEqual(cues.filter { $0.kind == .call(.strike) }.count, 2)
        XCTAssertEqual(cues.filter { $0.kind == .call(.strikeout) }.count, 1)
    }

    func testClockNeverRewindsOrJumpsOverTheFoulAtFourTimesSpeed() throws {
        let sample = try sequence([.foul, .ball, .inPlay], outcome: .homeRun)
        for rate in [1.0, 2.0, 4.0] {
            XCTAssertEqual(ManagerSpectatorPlayback.displayStep(from: 4, to: 4.016, rate: rate), 0.016 * rate, accuracy: 0.00001)
            var t = 0.89
            var samples = 0
            for _ in 0..<11 {
                t += ManagerSpectatorPlayback.displayStep(from: 4, to: 4.5, rate: rate)
                if let at = ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: t)?.foulElapsed,
                   at > 0, at < InplayFoulTrace.duration { samples += 1 }
            }
            XCTAssertGreaterThanOrEqual(samples, 2)
            XCTAssertEqual(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: t)?.number, 2)
            XCTAssertEqual(ManagerSpectatorPlayback.displayStep(from: 4, to: 3.5, rate: rate), 0)
        }
    }

    func testFoulTraceUsesOnlySavedFoulCallAndResetsAtTheNextPitch() throws {
        let sample = try sequence([.foul, .foul, .foul, .swingingStrike], outcome: .strikeout)
        let saved = sample.game
        for index in 0...2 {
            let start = Double(index) * 2.8
            let flight = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: start + 0.8))
            let tracking = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: start + 1.25))
            XCTAssertEqual(tracking.phase, .tracking)
            XCTAssertEqual(tracking.strikes, index)
            XCTAssertEqual(tracking.caption, "타구 추적")
            let call = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: start + 2.25))
            let next = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: start + 2.85))
            XCTAssertNil(flight.foulElapsed)
            XCTAssertEqual(call.phase, .call)
            XCTAssertEqual(try XCTUnwrap(call.foulElapsed), 1.35, accuracy: 0.000001)
            XCTAssertEqual(call.strikes, min(2, index + 1))
            XCTAssertEqual(next.number, index + 2); XCTAssertNil(next.foulElapsed)
        }
        let finish = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: 9.54))
        XCTAssertNil(finish.foulElapsed)

        // Terminal foul metadata is explicit. No unrelated strikeout is shown as contact.
        let event = sample.event
        var bunt = ManagerMatchEvent(number: event.number, half: event.half, batterID: event.batterID,
            pitcherID: event.pitcherID, pitches: [.calledStrike, .calledStrike, .foul], outcome: .strikeout,
            outsBefore: event.outsBefore, outsAdded: event.outsAdded, basesBefore: event.basesBefore,
            basesAfter: event.basesAfter, scored: [], retired: event.retired, rbi: 0, fielderID: nil,
            rngBefore: event.rngBefore, rngAfter: event.rngAfter, presentation: event.presentation)
        XCTAssertNil(ManagerSpectatorPlayback.pitchFrame(of: bunt, elapsed: 4.31)?.foulElapsed)
        bunt.tactics = ManagerEventTactics(battingTeamID: sample.game.away.teamID, pitchingTeamID: sample.game.home.teamID,
                                          batting: .balanced, pitching: .balanced, attack: .bunt, batterID: event.batterID)
        let tracking = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: bunt, elapsed: 4.31))
        XCTAssertEqual(tracking.phase, .tracking)
        XCTAssertEqual(tracking.strikes, 2)
        let terminal = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: bunt, elapsed: 5.51))
        XCTAssertEqual(terminal.caption, "파울 번트 · 삼진")
        XCTAssertEqual(try XCTUnwrap(terminal.foulElapsed), 1.41, accuracy: 0.000001)
        XCTAssertEqual(ManagerBatterPresentation.frame(pitch: terminal, result: .foul, reduced: true, bunt: true), 5)
        XCTAssertEqual(sample.game, saved)
    }

    func testWalkAndStrikeoutHaveOneDecidingCallWithoutFourBallsOrThreeStrikes() throws {
        let samples = [try sequence([.ball, .ball, .ball, .ball], outcome: .walk),
                       try sequence([.ball, .calledStrike, .ball, .calledStrike, .swingingStrike], outcome: .strikeout)]
        for sample in samples {
            let offset = ManagerSpectatorPlayback.pitchSequenceOffset(of: sample.event)
            let before = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: offset - 0.001))
            XCTAssertEqual(before.phase, .flight)
            XCTAssertEqual(before.balls, sample.event.outcome == .walk ? 3 : 2)
            XCTAssertEqual(before.strikes, sample.event.outcome == .walk ? 0 : 2)
            for time in [offset, offset + 0.5, ManagerSpectatorPlayback.totalDuration(of: sample.event) - 0.001] {
                let called = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: time))
                XCTAssertEqual(called.phase, .call); XCTAssertEqual(called.balls, 0); XCTAssertEqual(called.strikes, 0)
                XCTAssertEqual(called.caption, sample.event.outcome.label)
            }
            let cues = ManagerSpectatorPlayback.cues(in: sample.game, event: sample.event)
            let call: UmpireCall = sample.event.outcome == .walk ? .walk : .strikeout
            XCTAssertEqual(cues.filter { $0.kind == .call(call) }.count, 1)
            let lastPrefix = "\(sample.event.number):\(sample.event.pitches.count - 1):"
            XCTAssertEqual(cues.filter { $0.id.hasPrefix(lastPrefix) && $0.kind == .call(call) }.count, 1)
            XCTAssertFalse(cues.contains { $0.id.hasPrefix(lastPrefix) && ($0.kind == .call(.ball) || $0.kind == .call(.strike)) })
        }
    }

    func testFirstPitchInPlayStartsFieldAtContactWithoutSkippingTheDelivery() throws {
        let sample = try sequence([.inPlay], outcome: .homeRun)
        XCTAssertEqual(ManagerSpectatorPlayback.pitchSequenceOffset(of: sample.event), 0.9, accuracy: 0.000001)
        XCTAssertEqual(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: 0)?.phase, .ready)
        XCTAssertEqual(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: 0.5)?.phase, .flight)
        let contact = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: 0.9))
        XCTAssertEqual(contact.phase, .field); XCTAssertEqual(contact.localProgress, 0, accuracy: 0.000001)
        XCTAssertEqual(contact.caption, "인플레이"); XCTAssertEqual(contact.number, 1)
        let finished = try XCTUnwrap(ManagerSpectatorPlayback.pitchFrame(of: sample.event,
            elapsed: ManagerSpectatorPlayback.totalDuration(of: sample.event)))
        XCTAssertEqual(finished.phase, .finished); XCTAssertEqual(finished.caption, "홈런")
    }

    func testPitchTimelineRejectsInvalidTimesAndKeepsLegacyEventsOnTheirRecordDisplay() throws {
        let sample = try sequence([.calledStrike, .calledStrike, .swingingStrike], outcome: .strikeout)
        for time in [-1.0, .nan, .infinity, -.infinity] {
            XCTAssertNil(ManagerSpectatorPlayback.pitchFrame(of: sample.event, elapsed: time))
        }
        var legacy = sample.event; legacy.presentation = nil
        XCTAssertNil(ManagerSpectatorPlayback.pitchFrame(of: legacy, elapsed: 1))
        XCTAssertEqual(ManagerSpectatorPlayback.pitchSequenceOffset(of: legacy), 0)
        XCTAssertEqual(ManagerSpectatorPlayback.totalDuration(of: legacy), 2)
        XCTAssertTrue(ManagerSpectatorPlayback.cues(in: sample.game, event: legacy).isEmpty)
        XCTAssertNil(ManagerSpectatorPlayback.pitchFrame(of: nil, elapsed: 0))
        XCTAssertEqual(ManagerSpectatorPlayback.totalDuration(of: nil), 0)
    }

    func testAudioCueCrossingsPreserveOrderAndExcludeConsumedOrSkippedSounds() throws {
        let sample = try sequence([.ball, .ball, .ball, .ball], outcome: .walk)
        let cues = ManagerSpectatorPlayback.cues(in: sample.game, event: sample.event)
        XCTAssertEqual(cues.count, 8); XCTAssertEqual(Set(cues.map(\.id)).count, cues.count)
        XCTAssertEqual(cues.map(\.at), cues.map(\.at).sorted())
        var consumed = Set<String>(), heard: [ManagerSpectatorPlayback.PitchCue] = []
        var previous = 0.0
        for current in [1.0, 1.5, 3.0, 4.0, 7.0] {
            let next = ManagerSpectatorPlayback.cuesCrossed(cues, previous: previous, current: current, excluding: consumed)
            consumed.formUnion(next.map(\.id)); heard += next; previous = current
        }
        XCTAssertEqual(heard, cues)
        XCTAssertTrue(ManagerSpectatorPlayback.cuesCrossed(cues, previous: 0, current: 7, excluding: consumed).isEmpty)
        let skipped = Set(cues.filter { $0.at <= 5 }.map(\.id))
        let afterSkip = ManagerSpectatorPlayback.cuesCrossed(cues, previous: 0, current: 7, excluding: skipped)
        XCTAssertTrue(afterSkip.allSatisfy { $0.at > 5 })
        for (before, after) in [(2.0, 1.0), (1.0, 1.0), (-1.0, 7.0), (0.0, Double.nan), (Double.infinity, 7.0)] {
            XCTAssertTrue(ManagerSpectatorPlayback.cuesCrossed(cues, previous: before, current: after).isEmpty)
        }
    }

    func testFieldOutAndHomeRunCuesUseTheirExistingSceneClockAfterThePitchSequence() throws {
        let game = try finishedGame(), original = game
        let out = try XCTUnwrap(game.events.first { $0.presentation?.play != nil && $0.outsAdded > 0 })
        let outCues = ManagerSpectatorPlayback.cues(in: game, event: out).filter { $0.kind == .call(.out) }
        XCTAssertEqual(outCues.count, 1)
        XCTAssertEqual(try XCTUnwrap(outCues.first).at,
            ManagerSpectatorPlayback.pitchSequenceOffset(of: out) + ManagerSpectatorPlayback.duration(of: out), accuracy: 0.000001)
        let homeRun = try XCTUnwrap(game.events.first { $0.outcome == .homeRun })
        let crowd = try XCTUnwrap(ManagerSpectatorPlayback.cues(in: game, event: homeRun).first { $0.kind == .crowd })
        let visual = ManagerSpectatorPlayback.homeRunVisual(in: game, event: homeRun)
        let scene = try XCTUnwrap(homeRun.presentation)
        XCTAssertEqual(crowd.at, ManagerSpectatorPlayback.pitchSequenceOffset(of: homeRun)
            + visual.flight / visual.duration * scene.stopAt, accuracy: 0.000001)
        XCTAssertEqual(game, original)
    }

    func testCompletedFixturesInitializeAfterPitchSequenceAndHomeTouchHoldWithoutChangingSavedLedger() throws {
        let game = try finishedGame(), original = game
        let last = try XCTUnwrap(game.events.last)
        let offset = ManagerSpectatorPlayback.pitchSequenceOffset(of: last)
        let expected = max(ManagerSpectatorPlayback.totalDuration(of: last),
            ManagerSpectatorPlayback.scoreboardAlert(in: game, event: last).map { offset + $0.end } ?? 0)
        XCTAssertEqual(ManagerSpectatorPlayback.initialElapsed(in: game), expected, accuracy: 0.000001)
        let shown = ManagerSpectatorPlayback.displayedGame(game, eventNumber: last.number, finished: true,
            elapsed: ManagerSpectatorPlayback.duration(of: last))
        XCTAssertEqual(shown, original)
        for event in game.events {
            for time in [0.0, ManagerSpectatorPlayback.pitchSequenceOffset(of: event), ManagerSpectatorPlayback.totalDuration(of: event)] {
                _ = ManagerSpectatorPlayback.pitchFrame(of: event, elapsed: time)
                _ = ManagerSpectatorPlayback.cues(in: game, event: event)
            }
        }
        XCTAssertEqual(game, original)
    }

    private func assertPreparedProjection(_ game: ManagerMatchGame, eventNumber: Int?, times: [Double],
                                          file: StaticString = #filePath, line: UInt = #line) {
        let prepared = ManagerSpectatorPlayback.PreparedProjection(game: game, eventNumber: eventNumber)
        XCTAssertEqual(prepared.eventNumber, eventNumber, file: file, line: line)
        if let eventNumber, game.events.indices.contains(eventNumber) {
            let event = game.events[eventNumber]
            XCTAssertEqual(prepared.scoreboardAlert, ManagerSpectatorPlayback.scoreboardAlert(in: game, event: event), file: file, line: line)
            XCTAssertEqual(prepared.cues, ManagerSpectatorPlayback.cues(in: game, event: event), file: file, line: line)
        } else {
            XCTAssertNil(prepared.scoreboardAlert, file: file, line: line)
            XCTAssertTrue(prepared.cues.isEmpty, file: file, line: line)
        }
        for time in times {
            for finished in [false, true] {
                XCTAssertEqual(prepared.displayed(finished: finished, elapsed: time),
                    ManagerSpectatorPlayback.displayedGame(game, eventNumber: eventNumber, finished: finished, elapsed: time),
                    "event \(eventNumber.map(String.init) ?? "nil"), elapsed \(time), finished \(finished)", file: file, line: line)
            }
        }
    }

    func testPreparedProjectionKeepsSavedPlayReviewTerminalAndLegacyResultsEquivalent() throws {
        let game = try finishedGame(), original = game
        for event in game.events {
            let end = ManagerSpectatorPlayback.duration(of: event)
            assertPreparedProjection(game, eventNumber: event.number,
                times: [-1, .nan, -.infinity, .infinity, 0, end.nextDown, end, end.nextUp, end + 1])
        }
        for number in [nil, -1, game.events.count] {
            assertPreparedProjection(game, eventNumber: number, times: [-1, 0, 1, .nan, .infinity])
        }
        var legacy = game
        for index in legacy.events.indices { legacy.events[index].presentation = nil }
        for number in [legacy.events.first?.number, legacy.events.last?.number] {
            assertPreparedProjection(legacy, eventNumber: number, times: [-1, 0, 1, 2, 3, .nan, .infinity])
        }
        XCTAssertEqual(game, original)
    }

    func testPreparedProjectionUsesOnlyCreditedTouchesIncludingThirdOutAndWalkOffBoundaries() throws {
        let game = try finishedGame(), ids = Array(game.away.lineup.battingOrder.prefix(3)), original = game
        let runners = [homeRunner(ids[0], start: 1, arrival: 3),
                       homeRunner(ids[1], start: 2, arrival: 6),
                       homeRunner(ids[2], start: 3, arrival: 7, outAt: 5)]
        let scenarios: [(scored: [UUID], stop: Double)] = [(Array(ids.prefix(2)), 7.4), ([ids[0]], 3), ([], 7.4)]
        for scenario in scenarios {
            let event = try projectionEvent(in: game, runners: runners, scored: scenario.scored, stopAt: scenario.stop)
            var sample = game; sample.events[event.number] = event
            let boundaries = [0.0, 3, 5, 6, 7, scenario.stop]
            assertPreparedProjection(sample, eventNumber: event.number,
                times: boundaries.flatMap { [$0.nextDown, $0, $0.nextUp] })
        }
        let walk = try projectionEvent(in: game, runners: [], scored: [ids[0]], stopAt: 2, outcome: .walk)
        var sample = game; sample.events[walk.number] = walk
        assertPreparedProjection(sample, eventNumber: walk.number, times: [0, 1.999, 2, 2.001])
        XCTAssertEqual(game, original)
    }

    func testPreparedProjectionKeepsCompressedHomeRunTouchesAtTheSameDoubleBoundaries() throws {
        let game = try finishedGame(), source = try XCTUnwrap(game.events.first { $0.presentation?.play != nil })
        let batting = source.half.isMultiple(of: 2) ? game.away : game.home
        let others = Array(batting.lineup.battingOrder.filter { $0 != source.batterID }.prefix(3))
        let original = game
        for end in [6.0, 6.1, 6.7] {
            let event = try projectionEvent(in: game, runners: [], scored: others + [source.batterID], stopAt: end,
                outcome: .homeRun, basesBefore: others.map(Optional.some))
            var sample = game; sample.events[event.number] = event
            let visual = ManagerSpectatorPlayback.homeRunVisual(in: sample, event: event)
            var times = [0.0, end.nextDown, end, end.nextUp]
            for runner in visual.runners {
                let at = runner.arrival / visual.duration * end
                times += [at.nextDown.nextDown, at.nextDown, at, at.nextUp, at.nextUp.nextUp]
            }
            assertPreparedProjection(sample, eventNumber: event.number, times: times)
        }
        XCTAssertEqual(game, original)
    }

    func testFinishedLastSceneHidesThePendingPinchHitterForTheNextPlateAppearance() throws {
        let prepared = try gameBeforePinchHit(), before = prepared.game
        var official = before
        try ManagerMatchEngine.applyBatterChange(&official, commandID: UUID(), incomingID: prepared.incoming)
        let snapshot = official, event = try XCTUnwrap(official.events.last)
        XCTAssertEqual(official.battingChanges?.changes.last?.eventCount, event.number + 1)
        let shown = ManagerSpectatorPlayback.displayedGame(official, eventNumber: event.number, finished: true)
        XCTAssertEqual(shown, before, "최신 완료 장면에도 다음 타석용 대타를 미리 노출하지 않습니다.")
        let projection = ManagerSpectatorPlayback.PreparedProjection(game: official, eventNumber: event.number)
        XCTAssertEqual(projection.displayed(finished: true), before)
        XCTAssertEqual(projection.displayed(finished: false).battingChanges?.changes, [])
        XCTAssertEqual(official, snapshot)
    }

    func testPinchHitterSceneAndLaterHomeRunDefenseUseTheLineupAtTheirOwnEventBoundary() throws {
        let prepared = try gameBeforePinchHit()
        var official = prepared.game
        let initialAway = official.away
        try ManagerMatchEngine.applyBatterChange(&official, commandID: UUID(), incomingID: prepared.incoming)
        try ManagerMatchEngine.advancePlateAppearance(&official, capturePresentation: true)
        let played = try XCTUnwrap(official.events.last)
        XCTAssertEqual(played.batterID, prepared.incoming)
        let shown = ManagerSpectatorPlayback.displayedGame(official, eventNumber: played.number, finished: true)
        XCTAssertEqual(shown.events.last?.batterID, prepared.incoming)
        XCTAssertEqual(shown.effectiveTeam(teamID: initialAway.teamID)?.lineup.defense[prepared.position], prepared.incoming)
        let projection = ManagerSpectatorPlayback.PreparedProjection(game: official, eventNumber: played.number)
        XCTAssertEqual(projection.displayed(finished: false).nextBatterID, prepared.incoming)
        XCTAssertEqual(official.away, initialAway, "최초 편성 snapshot은 교체로 덮어쓰지 않습니다.")
        if official.half == 0 { try ManagerMatchEngine.advanceHalfInning(&official) }
        XCTAssertEqual(official.half, 1)
        try recordTerminalPitch(.homeRun, in: &official)
        let homeRun = try XCTUnwrap(official.events.last)
        let visual = ManagerSpectatorPlayback.homeRunVisual(in: official, event: homeRun)
        let defense = try XCTUnwrap(official.effectiveTeam(teamID: initialAway.teamID, atEventCount: homeRun.number))
        let expected = DetailedFieldRules.names.map { position -> Double in
            let id = position == "P" ? homeRun.pitcherID : defense.lineup.defense[position]
            return id.flatMap { defense.player($0)?.abilities.speed } ?? 60
        }
        XCTAssertEqual(visual.defenderSpeeds, expected)
        XCTAssertEqual(defense.lineup.defense[prepared.position], prepared.incoming)
        let oldDefense = try XCTUnwrap(official.effectiveTeam(teamID: initialAway.teamID, atEventCount: 0))
        XCTAssertEqual(oldDefense.lineup.defense[prepared.position], prepared.outgoing)
    }

    func testNoSubstitutionKeepsLegacyScoreCountAndRNGProjectionUnderTheNewPolicy() throws {
        var legacy = try preparedGame()
        var modern = try ManagerMatchEngine.make(fixture: legacy.fixture, home: legacy.home, away: legacy.away,
            rules: ManagerMatchRules(version: 5, maximumInnings: 9, pitchingVersion: 1,
                                     tacticsVersion: 1, battingChangeVersion: 1),
            seed: legacy.seed, managedTeamID: legacy.away.teamID)
        for _ in 0..<10 {
            try ManagerMatchEngine.advancePlateAppearance(&legacy, capturePresentation: true)
            try ManagerMatchEngine.advancePlateAppearance(&modern, capturePresentation: true)
        }
        XCTAssertTrue(modern.battingChanges?.changes.isEmpty == true)
        let originalLegacy = legacy, originalModern = modern
        for event in legacy.events {
            for finished in [false, true] {
                let old = ManagerSpectatorPlayback.displayedGame(legacy, eventNumber: event.number, finished: finished)
                let new = ManagerSpectatorPlayback.displayedGame(modern, eventNumber: event.number, finished: finished)
                XCTAssertEqual(old.homeScore, new.homeScore); XCTAssertEqual(old.awayScore, new.awayScore)
                XCTAssertEqual(old.inningRuns, new.inningRuns); XCTAssertEqual(old.rngState, new.rngState)
                XCTAssertEqual(old.half, new.half); XCTAssertEqual(old.outs, new.outs); XCTAssertEqual(old.bases, new.bases)
                XCTAssertEqual(old.homeOrder, new.homeOrder); XCTAssertEqual(old.awayOrder, new.awayOrder)
                XCTAssertEqual(old.complete, new.complete)
                XCTAssertEqual(old.events.map(\.batterID), new.events.map(\.batterID))
                XCTAssertNil(old.battingChanges)
            }
        }
        XCTAssertEqual(legacy, originalLegacy); XCTAssertEqual(modern, originalModern)
    }

}
