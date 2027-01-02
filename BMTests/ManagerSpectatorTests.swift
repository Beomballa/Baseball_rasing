import XCTest
@testable import BM

@MainActor final class ManagerSpectatorTests: XCTestCase {
    override func setUpWithError() throws {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", args.contains("-app-entry-verification"),
              let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil, args.contains("empty") else {
            throw XCTSkip("새 UUID empty QA 호스트가 필요합니다.")
        }
        let evidence = XCTAttachment(string: "QA host: dev.bm.career.performanceqa\n-app-entry-verification\n-entry-session "
            + args[index + 1] + "\n-entry-scenario empty")
        evidence.name = "isolated-host-arguments"; evidence.lifetime = .keepAlways; add(evidence)
    }

    private func career() -> ManagerCareer {
        ManagerCareer(id: UUID(uuidString: "A3600000-0000-4000-8000-000000000001")!, name: "관전 검사",
            teamID: "pro-stars", leagueID: "domestic-first", startDate: "2026-04-01", gameDate: "2026-04-01")
    }

    private func game(seed: UInt64 = 9, pitching: Bool = true) throws -> ManagerMatchGame {
        let world = try ManagerWorldGeneration.make(for: career())
        let fixture = try XCTUnwrap(world.controlledFixtures.first)
        func team(_ id: String) throws -> ManagerMatchTeam {
            var roster = world.roster(id)
            let lineup = ManagerLineupRules.suggest(roster: roster)
            let starter = try XCTUnwrap(lineup.rotation.first)
            for index in roster.indices where roster[index].id == starter { roster[index].fatigue = 65 }
            return ManagerMatchTeam(teamID: id, players: roster, lineup: lineup, starterID: starter)
        }
        return try ManagerMatchEngine.make(fixture: fixture, home: team(fixture.homeID), away: team(fixture.awayID),
            rules: ManagerMatchRules(version: pitching ? 3 : 1, maximumInnings: 9, pitchingVersion: pitching ? 1 : nil),
            seed: seed, managedTeamID: pitching ? world.controlledClubID : nil)
    }

    private func withoutPresentation(_ game: ManagerMatchGame) -> ManagerMatchGame {
        var result = game
        for index in result.events.indices { result.events[index].presentation = nil }
        return result
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("manager-spectator-unit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func started(_ store: ManagerWorldStore) throws -> ManagerWorld {
        let career = career(), world = try store.open(for: career)
        let lineup = ManagerLineupRules.suggest(in: world), fixture = try XCTUnwrap(world.nextFixture)
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: lineup.rotation[2])
        let ready = try store.confirmFixture(confirmation, for: career)
        return try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: ready.revision,
            expectedGameDate: ready.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id), for: career)
    }

    private func command(_ world: ManagerWorld) throws -> ManagerAdvanceMatchCommand {
        let game = try XCTUnwrap(world.play?.activeMatch?.game)
        return ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: game.fixture.id, expectedEventCount: game.events.count)
    }

    func testPresentedPAsMatchHalfInningLedgerRNGAndAutomaticPitcherChanges() throws {
        var watched = try game(), normal = watched
        while !normal.complete { try ManagerMatchEngine.advanceHalfInning(&normal) }
        while !watched.complete { try ManagerMatchEngine.advancePlateAppearance(&watched, capturePresentation: true) }
        XCTAssertEqual(withoutPresentation(watched), normal)
        XCTAssertTrue(watched.events.allSatisfy { $0.presentation != nil })
        XCTAssertTrue(normal.events.allSatisfy { $0.presentation == nil })
        XCTAssertGreaterThan(watched.pitching?.changes.filter { $0.source == .ai }.count ?? 0, 0)
        XCTAssertTrue(watched.events.contains { $0.presentation?.play?.battedBall != nil })
        try watched.validate()
    }

    func testLegacyAbsentScenesRoundTripAndNewWatchedPAExtendsWithoutChangingOldEvents() throws {
        var legacy = try game(pitching: false)
        try ManagerMatchEngine.advanceHalfInning(&legacy)
        let before = legacy
        let data = try JSONEncoder().encode(legacy)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try XCTUnwrap(json["events"] as? [[String: Any]])
        XCTAssertTrue(rows.allSatisfy { $0["presentation"] == nil })
        var decoded = try JSONDecoder().decode(ManagerMatchGame.self, from: data)
        XCTAssertEqual(decoded, before); try decoded.validate()
        try ManagerMatchEngine.advancePlateAppearance(&decoded, capturePresentation: true)
        XCTAssertEqual(Array(decoded.events.prefix(before.events.count)), before.events)
        XCTAssertNotNil(decoded.events.last?.presentation)
        XCTAssertEqual(decoded.rules, before.rules)
        let roundTrip = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(roundTrip, decoded); try roundTrip.validate()
    }

    func testSceneTimeHalfAndCompactOutcomeTamperingAreRejected() throws {
        var current = try game()
        for _ in 0..<40 {
            try ManagerMatchEngine.advancePlateAppearance(&current, capturePresentation: true)
            if current.events.last?.presentation?.play != nil { break }
        }
        let index = try XCTUnwrap(current.events.indices.last)
        XCTAssertNotNil(current.events[index].presentation?.play)
        let data = try JSONEncoder().encode(current)
        func mutated(_ edit: (inout [String: Any]) throws -> Void) throws -> ManagerMatchGame {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var events = try XCTUnwrap(json["events"] as? [[String: Any]])
            var scene = try XCTUnwrap(events[index]["presentation"] as? [String: Any])
            try edit(&scene); events[index]["presentation"] = scene; json["events"] = events
            return try JSONDecoder().decode(ManagerMatchGame.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let wrongTime = try mutated { $0["stopAt"] = 0 }
        XCTAssertThrowsError(try wrongTime.validate())
        let wrongHalf = try mutated { scene in
            var play = try XCTUnwrap(scene["play"] as? [String: Any]); play["half"] = 19; scene["play"] = play
        }
        XCTAssertThrowsError(try wrongHalf.validate())
        let wrongResult = try mutated { scene in
            var play = try XCTUnwrap(scene["play"] as? [String: Any]); play["runs"] = 4; scene["play"] = play
        }
        XCTAssertThrowsError(try wrongResult.validate())
        let wrongKind = try mutated { $0.removeValue(forKey: "play") }
        XCTAssertThrowsError(try wrongKind.validate())
        try current.validate()
    }

    func testGroundContinuationMarkerIsPreservedWhileForgedReviewIsRejected() throws {
        var current = try game(), capturedBefore: ManagerMatchGame?, capturedEvent: ManagerMatchEvent?
        for _ in 0..<80 {
            let before = current
            try ManagerMatchEngine.advancePlateAppearance(&current, capturePresentation: true)
            if current.events.last?.presentation?.play?.review != nil {
                capturedBefore = before; capturedEvent = current.events.last; break
            }
            if current.complete { break }
        }
        let before = try XCTUnwrap(capturedBefore), event = try XCTUnwrap(capturedEvent)
        let scene = try XCTUnwrap(event.presentation), play = try XCTUnwrap(scene.play)
        let marker = try XCTUnwrap(play.review)
        XCTAssertEqual(marker.version, 1)
        XCTAssertNil(marker.before); XCTAssertNil(marker.after); XCTAssertNil(marker.ruling); XCTAssertNil(marker.eventID)
        XCTAssertNotEqual(marker.heldAtSecond, false)
        try current.validate()
        try scene.validate(event: event, in: before)
        let restored = try JSONDecoder().decode(ManagerMatchGame.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(restored.events.last?.presentation?.play?.review, marker)
        try restored.validate()

        var forgedMarkers = [MatchFieldReview(version: 2), MatchFieldReview(heldAtSecond: false),
                             MatchFieldReview(eventID: "unrelated-event")]
        forgedMarkers.append(MatchFieldReview(ruling: MatchFieldRuling(kind: .fairBase, at: 0, point: .init(x: 0, y: 0))))
        for forged in forgedMarkers {
            var wrongPlay = play; wrongPlay.review = forged
            let wrongScene = ManagerMatchScene(play: wrongPlay, stopAt: scene.stopAt)
            var wrongEvent = event; wrongEvent.presentation = wrongScene
            XCTAssertThrowsError(try wrongScene.validate(event: wrongEvent, in: before))
        }
    }

    func testSinglePAWriteFailureSameIntentRetryAndCrossCommandConflictPreserveBytes() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        var writes = 0, fail = false
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            writes += 1; try data.write(to: url, options: .atomic)
        })
        let current = try started(store), intent = try command(current), beforeWrites = writes
        let bytes = try Data(contentsOf: store.url(for: career().id))
        fail = true
        XCTAssertThrowsError(try store.advancePlateAppearance(intent, for: career()))
        XCTAssertEqual(try Data(contentsOf: store.url(for: career().id)), bytes)
        XCTAssertEqual(try store.load(for: career()), current)
        fail = false
        let saved = try store.advancePlateAppearance(intent, for: career())
        XCTAssertEqual(writes, beforeWrites + 1); XCTAssertEqual(saved.revision, current.revision + 1)
        XCTAssertEqual(saved.play?.activeMatch?.game.events.count, 1)
        XCTAssertEqual(saved.play?.receipts.last?.command, .plateAppearance(intent))
        XCTAssertEqual(saved.gameDate, current.gameDate); XCTAssertEqual(saved.players, current.players)
        XCTAssertEqual(saved.fixtures, current.fixtures); XCTAssertEqual(saved.preparation, current.preparation)
        XCTAssertEqual(saved.play?.matches.count, 1); XCTAssertEqual(saved.play?.nextStarters, [:])
        XCTAssertNotNil(saved.play?.activeMatch?.game.events.last?.presentation)
        XCTAssertEqual(try store.advancePlateAppearance(intent, for: career()), saved)
        XCTAssertThrowsError(try store.advanceMatch(intent, for: career()))
        let stale = ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: intent.expectedRevision,
            expectedGameDate: intent.expectedGameDate, fixtureID: intent.fixtureID, expectedEventCount: intent.expectedEventCount)
        XCTAssertThrowsError(try store.advancePlateAppearance(stale, for: career()))
        XCTAssertEqual(writes, beforeWrites + 1)
        XCTAssertEqual(try store.load(for: career()), saved)
        let after = try Data(contentsOf: store.url(for: career().id))
        XCTAssertEqual(try store.load(for: career()), saved)
        XCTAssertEqual(try Data(contentsOf: store.url(for: career().id)), after)
    }

    func testCommittedThenThrownPARetryDoesNotCalculateOrWriteTwice() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        var throwAfter = false, writes = 0
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
            if throwAfter { throwAfter = false; throw CocoaError(.fileWriteUnknown) }
        })
        let current = try started(store), intent = try command(current), beforeWrites = writes
        throwAfter = true
        XCTAssertThrowsError(try store.advancePlateAppearance(intent, for: career()))
        let saved = try XCTUnwrap(store.load(for: career()))
        XCTAssertEqual(saved.play?.activeMatch?.game.events.count, 1)
        XCTAssertEqual(try store.advancePlateAppearance(intent, for: career()), saved)
        XCTAssertEqual(writes, beforeWrites + 1)
        XCTAssertEqual(saved.play?.receipts.filter { $0.id == intent.id }.count, 1)
    }

    func testLastWatchedPACommitsFiveGamesAndOriginalStarterRotationTogether() throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        var fail = false
        let store = ManagerWorldStore(profileURL: folder.appendingPathComponent("profiles.json"), write: { data, url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        var current = try started(store)
        for _ in 0..<20 {
            var projected = try XCTUnwrap(current.play?.activeMatch?.game)
            try ManagerMatchEngine.advanceHalfInning(&projected)
            if projected.complete { break }
            current = try store.advanceMatch(command(current), for: career())
        }
        var failedLast = false
        for _ in 0..<100 {
            guard current.play?.activeMatch != nil else { break }
            var projected = try XCTUnwrap(current.play?.activeMatch?.game)
            try ManagerMatchEngine.advancePlateAppearance(&projected, capturePresentation: true)
            let intent = try command(current)
            if projected.complete {
                let before = try Data(contentsOf: store.url(for: career().id))
                fail = true
                XCTAssertThrowsError(try store.advancePlateAppearance(intent, for: career()))
                XCTAssertEqual(try Data(contentsOf: store.url(for: career().id)), before)
                XCTAssertEqual(try store.load(for: career()), current)
                fail = false; failedLast = true
            }
            current = try store.advancePlateAppearance(intent, for: career())
        }
        XCTAssertTrue(failedLast)
        let play = try XCTUnwrap(current.play)
        XCTAssertNil(play.activeMatch); XCTAssertEqual(play.matches.count, 5)
        XCTAssertEqual(play.nextStarters.count, 10)
        XCTAssertEqual(Set(play.matches.compactMap(\.completedRevision)), [current.revision])
        XCTAssertEqual(Set(play.matches.flatMap { [$0.game.home.teamID, $0.game.away.teamID] }).count, 10)
        let own = try XCTUnwrap(play.matches.first { $0.game.fixture.includes(current.controlledClubID) })
        XCTAssertNotNil(own.game.events.last?.presentation)
        for match in play.matches {
            XCTAssertEqual(match.rotationAfter, try match.followingStarters())
            if !match.game.fixture.includes(current.controlledClubID) {
                XCTAssertTrue(match.game.events.allSatisfy { $0.presentation == nil })
            }
        }
        XCTAssertEqual(current.gameDate, "2026-04-01")
        try current.validate(for: career())
    }

    private func scripted(_ outcome: ManagerMatchOutcome, in game: inout ManagerMatchGame) throws {
        let batter = game.battingTeam.lineup.battingOrder[game.nextOrder]
        let walk = ManagerMatchGame.walk(game.bases, batter: batter)
        let pitches: [ManagerMatchPitch] = outcome == .walk ? [.ball, .ball, .ball, .ball]
            : outcome == .homeRun ? [.inPlay] : [.calledStrike, .calledStrike, .swingingStrike]
        let scored = outcome == .walk ? walk.scored : outcome == .homeRun ? game.bases.reversed().compactMap { $0 } + [batter] : []
        let out = outcome == .strikeout
        var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter,
            pitcherID: game.currentPitcherID(for: game.defendingTeam), pitches: pitches, outcome: outcome,
            outsBefore: game.outs, outsAdded: out ? 1 : 0, basesBefore: game.bases,
            basesAfter: outcome == .homeRun || (out && game.outs == 2) ? [nil, nil, nil] : outcome == .walk ? walk.bases : game.bases,
            scored: scored, retired: out ? [batter] : [], rbi: scored.count, fielderID: nil,
            rngBefore: game.rngState, rngAfter: ManagerMatchEvent.expectedRNGAfter(before: game.rngState, pitches: pitches, outcome: outcome))
        if out && game.outs == 2 { event.thirdOut = .strikeout }
        try game.record(event)
    }

    func testWalkOffSceneStopsAtWinningTouchBeforeUncreditedRunnerMotion() throws {
        let original = try game(pitching: false)
        var attackers = original.home.players, defenders = original.away.players
        let slowSecond = original.home.lineup.battingOrder[7]
        for index in attackers.indices { attackers[index].abilities.speed = attackers[index].id == slowSecond ? 0 : 100 }
        for index in defenders.indices {
            defenders[index].abilities.speed = 0; defenders[index].abilities.defense = 0; defenders[index].abilities.arm = 0
        }
        let home = ManagerMatchTeam(teamID: original.home.teamID, players: attackers, lineup: original.home.lineup, starterID: original.home.starterID)
        let away = ManagerMatchTeam(teamID: original.away.teamID, players: defenders, lineup: original.away.lineup, starterID: original.away.starterID)
        var current = try ManagerMatchEngine.make(fixture: original.fixture, home: home, away: away, rules: original.rules, seed: 0)
        try scripted(.homeRun, in: &current)
        while current.half < 17 { try scripted(.strikeout, in: &current) }
        for _ in 0..<3 { try scripted(.walk, in: &current) }
        let batter = current.battingTeam.lineup.battingOrder[current.nextOrder], pitcher = away.starterID
        func runner(_ id: UUID) throws -> FieldRunnerProfile {
            FieldRunnerProfile(speed: try XCTUnwrap(current.battingTeam.player(id)).abilities.speed,
                responsiblePitcher: pitcher.uuidString, id: id.uuidString)
        }
        let before = try current.bases.map { try $0.map { try runner($0) } }, fielders = try away.fielders()
        let ball = MatchBattedBall(kind: .ground, quality: 0.5, contact: 80, power: 80, speed: 25, angle: 0,
            direction: 0, distance: 95, flight: 6)
        var play = DetailedFieldRules.resolve(half: current.half, order: current.nextOrder,
            landing: ball.landing, flight: ball.flight, runners: before, batter: try runner(batter), outs: current.outs,
            stats: nil, defending: false, ownBatter: false, doublePlayEnabled: true, groundBall: true,
            relayEnabled: true, npc: fielders, continuationEnabled: true)
        let pitches: [ManagerMatchPitch] = [.inPlay]
        var event = try ManagerMatchEngine.compact(play, in: current, batter: batter, pitcher: pitcher, pitches: pitches,
            fielder: UUID(uuidString: fielders[play.fielder].id),
            rngAfter: ManagerMatchEvent.expectedRNGAfter(before: current.rngState, pitches: pitches, outcome: .double))
        play.battedBall = ball; play.ball = ball.nodes + play.ball.filter { $0.at > ball.flight }
        let stop = try ManagerMatchScene.stopTime(for: play, event: event, in: current)
        event.presentation = ManagerMatchScene(play: play, stopAt: stop)
        XCTAssertEqual(event.scored.count, 2)
        XCTAssertLessThan(stop, play.duration)
        let winner = try XCTUnwrap(event.scored.last)
        XCTAssertEqual(stop, play.runners.first { $0.profile.id == winner.uuidString }?.arrival)
        try current.record(event); try current.validate()
        XCTAssertTrue(current.complete); XCTAssertEqual(current.homeScore, 2); XCTAssertEqual(current.awayScore, 1)
        XCTAssertTrue(current.bases.allSatisfy { $0 == nil })
        let snapshot = current
        XCTAssertNil(InplayReaction.managerProgress(event, elapsed: stop - 0.001))
        XCTAssertNotNil(InplayReaction.managerProgress(event, elapsed: stop + 0.12))
        let greeting = try XCTUnwrap(InplayReaction.manager(current, event: event))
        XCTAssertEqual(greeting.accent, .walkOff)
        XCTAssertEqual(greeting.player.id, batter.uuidString)
        XCTAssertEqual(greeting.partner?.id, winner.uuidString)
        XCTAssertNil(InplayReaction.ending(current, event: event))
        XCTAssertEqual(current, snapshot)
        let changed = ManagerMatchScene(play: play, stopAt: play.duration)
        var wrong = event; wrong.presentation = changed
        // The intact scene is verified above; direct scene validation uses the exact before-PA ledger.
        var replay = try ManagerMatchEngine.make(fixture: original.fixture, home: home, away: away, rules: original.rules, seed: 0)
        for old in current.events.dropLast() { try replay.record(old) }
        XCTAssertThrowsError(try replay.record(wrong))
    }
}
