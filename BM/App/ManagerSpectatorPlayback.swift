import Foundation

/// A read-only projection of the saved ledger at the displayed play. It is never committed.
enum ManagerSpectatorPlayback {
    /// The ledger stores pitch order, not pitch timestamps. Show the real count
    /// before the deciding pitch rather than dividing field animation time into pitches.
    static func countBeforeFinalPitch(_ pitches: [ManagerMatchPitch]) -> (balls: Int, strikes: Int) {
        var balls = 0, strikes = 0
        for pitch in pitches.dropLast() {
            switch pitch {
            case .ball: balls += 1
            case .calledStrike, .swingingStrike: strikes += 1
            case .foul: strikes = min(2, strikes + 1)
            case .inPlay: break
            }
        }
        return (balls, strikes)
    }

    static func duration(of event: ManagerMatchEvent?) -> Double {
        guard let event else { return 0 }
        return event.presentation?.stopAt ?? 2
    }

    static func playbackRate(for event: ManagerMatchEvent?, selectedSpeed: Int) -> Double {
        event?.presentation != nil && event?.scored.isEmpty == false ? 1 : Double(selectedSpeed)
    }

    struct ScoreboardAlertWindow: Equatable {
        let start: Double
        let lastHomeAt: Double
        var end: Double { lastHomeAt + 1.5 }

        func contains(elapsed: Double) -> Bool {
            elapsed.isFinite && elapsed >= start && elapsed < end
        }
    }

    /// Follow the visible final leg, including a home-plate out, without announcing
    /// the saved result before it is shown. A walk has no timed runner path to project.
    static func scoreboardAlert(in game: ManagerMatchGame, event: ManagerMatchEvent) -> ScoreboardAlertWindow? {
        guard let scene = event.presentation else { return nil }
        let runners: [DetailedRunner]
        let scale: Double
        if let play = scene.play {
            runners = play.runners; scale = 1
        } else if event.outcome == .homeRun {
            let visual = homeRunVisual(in: game, event: event)
            runners = visual.runners; scale = scene.stopAt / visual.duration
        } else { return nil }
        var approaches: [(start: Double, homeAt: Double)] = []
        for runner in runners where runner.destination == 4 {
            let legs = Array(zip(runner.nodes, runner.nodes.dropFirst()))
            guard let finalLeg = legs.last(where: {
                $0.0.point == DetailedFieldRules.bases[3] && $0.1.point != $0.0.point
            }) else { continue }
            let start = finalLeg.0.at * scale
            let homeAt = (runner.out ? (runner.retiredAt ?? runner.arrival) : runner.arrival) * scale
            // Walk-off scenes end at the winning touch; later runners never reach home on screen.
            guard start.isFinite, homeAt.isFinite, start >= 0, homeAt > start,
                  homeAt <= scene.stopAt + 0.000001 else { continue }
            approaches.append((start, min(scene.stopAt, homeAt)))
        }
        guard let start = approaches.map(\.start).min(), let lastHomeAt = approaches.map(\.homeAt).max() else { return nil }
        return ScoreboardAlertWindow(start: start, lastHomeAt: lastHomeAt)
    }

    /// Only officially credited scorers can update the displayed score at a home touch.
    static func visibleRuns(in game: ManagerMatchGame, event: ManagerMatchEvent, elapsed: Double) -> Int {
        guard let scene = event.presentation, elapsed.isFinite, elapsed >= 0 else { return 0 }
        if elapsed >= scene.stopAt { return event.scored.count }
        let ids = Set(event.scored.map(\.uuidString))
        let runners: [DetailedRunner]
        let time: Double
        if let play = scene.play { runners = play.runners; time = elapsed }
        else if event.outcome == .homeRun {
            let visual = homeRunVisual(in: game, event: event)
            runners = visual.runners; time = elapsed / scene.stopAt * visual.duration
        } else { return 0 }
        return runners.filter { !$0.out && $0.destination == 4 && ids.contains($0.profile.id ?? "") && $0.arrival <= time }.count
    }

    /// Cosmetic HR motion is shared with its score timing; it never advances a match RNG.
    static func homeRunVisual(in game: ManagerMatchGame, event: ManagerMatchEvent, managedTeamID: String? = nil) -> MatchHomeRun {
        let batting = event.half.isMultiple(of: 2) ? game.away : game.home
        let defending = event.half.isMultiple(of: 2) ? game.home : game.away
        let ownFielding = defending.teamID == managedTeamID
        func profile(_ id: UUID) -> FieldRunnerProfile {
            FieldRunnerProfile(speed: batting.player(id)?.abilities.speed ?? 60,
                own: batting.teamID == managedTeamID && id == event.batterID,
                responsiblePitcher: event.pitcherID.uuidString, id: id.uuidString)
        }
        let previous = game.events.prefix(event.number)
        let home = previous.filter { !$0.half.isMultiple(of: 2) }.reduce(0) { $0 + $1.scored.count }
        let away = previous.filter { $0.half.isMultiple(of: 2) }.reduce(0) { $0 + $1.scored.count }
        let speeds = DetailedFieldRules.names.map { position in
            let id = position == "P" ? event.pitcherID : defending.lineup.defense[position]
            return id.flatMap { defending.player($0)?.abilities.speed } ?? 60
        }
        return MatchHomeRun(half: event.half, order: event.number, seed: event.rngBefore,
            power: batting.player(event.batterID)?.abilities.power ?? 60, quality: 0.65, directionOffset: 0,
            before: event.basesBefore.map { $0.map(profile) }, batter: profile(event.batterID),
            defenderSpeeds: speeds, ownDefender: ownFielding ? 0 : nil, scoreBefore: .init(home: home, away: away))
    }

    static func displayedGame(_ game: ManagerMatchGame, eventNumber: Int?, finished: Bool, elapsed: Double = 0) -> ManagerMatchGame {
        guard let eventNumber, game.events.indices.contains(eventNumber) else { return game }
        let count = min(game.events.count, eventNumber + (finished ? 1 : 0))
        if count == game.events.count { return game }
        var shown = game
        shown.events = Array(game.events.prefix(count))
        shown.homeScore = shown.events.filter { !$0.half.isMultiple(of: 2) }.reduce(0) { $0 + $1.scored.count }
        shown.awayScore = shown.events.filter { $0.half.isMultiple(of: 2) }.reduce(0) { $0 + $1.scored.count }
        shown.rngState = shown.events.last?.rngAfter ?? game.seed
        shown.homeOrder = shown.events.filter { !$0.half.isMultiple(of: 2) }.count % 9
        shown.awayOrder = shown.events.filter { $0.half.isMultiple(of: 2) }.count % 9
        shown.complete = false
        if let last = shown.events.last {
            let end = last.outsBefore + last.outsAdded == 3
            shown.half = end ? last.half + 1 : last.half
            shown.outs = end ? 0 : last.outsBefore + last.outsAdded
            shown.bases = end ? [nil, nil, nil] : last.basesAfter
        } else {
            shown.half = 0; shown.outs = 0; shown.bases = [nil, nil, nil]
        }
        shown.inningRuns = [Int?](repeating: nil, count: game.inningRuns.count)
        for half in 0...min(shown.half, shown.inningRuns.count - 1) { shown.inningRuns[half] = 0 }
        for event in shown.events { shown.inningRuns[event.half] = (shown.inningRuns[event.half] ?? 0) + event.scored.count }
        if !finished {
            let event = game.events[eventNumber]
            let runs = visibleRuns(in: game, event: event, elapsed: elapsed)
            if event.half.isMultiple(of: 2) { shown.awayScore += runs } else { shown.homeScore += runs }
            shown.inningRuns[event.half] = (shown.inningRuns[event.half] ?? 0) + runs
        }
        if var pitching = shown.pitching {
            pitching.changes = pitching.changes.filter { $0.eventCount <= eventNumber }
            shown.pitching = pitching
        }
        return shown
    }
}
