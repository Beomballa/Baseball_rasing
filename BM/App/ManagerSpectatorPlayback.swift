import Foundation

/// A read-only projection of the saved ledger at the displayed play. It is never committed.
enum ManagerSpectatorPlayback {
    /// A stalled frame must not consume an entire pitch or the 0.7s foul call at 4x.
    static func displayStep(from previous: Double, to now: Double, rate: Double) -> Double {
        let step = (now - previous) * rate
        return step.isFinite ? min(0.2, max(0, step)) : 0
    }

    /// Keep the last pitch visible across a cold field load. Never rewind a seek or hold a legacy record.
    static func advanceToContact(elapsed: Double, step: Double, pitchOffset: Double, waitingForField: Bool) -> Double {
        let next = elapsed + step
        guard waitingForField, pitchOffset > 0, elapsed < pitchOffset, next >= pitchOffset else { return next }
        return pitchOffset.nextDown
    }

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

    enum PitchPhase: String {
        case ready, flight, tracking, call, field, finished
    }

    struct PitchFrame: Equatable {
        let index: Int
        var number: Int { index + 1 }
        let phase: PitchPhase
        let balls: Int
        let strikes: Int
        let caption: String
        let localProgress: Double
        var foulElapsed: Double? = nil

        func callAge(in event: ManagerMatchEvent) -> Double? {
            guard phase == .call else { return nil }
            let duration = index == event.pitches.count - 1 ? ManagerSpectatorPlayback.duration(of: event)
                : ManagerSpectatorPlayback.pitchSpan - ManagerSpectatorPlayback.pitchArrival
            return localProgress * duration
        }
    }

    private static let pitchSpan = 1.6
    private static let readyDuration = 0.35
    private static let pitchArrival = 0.9

    private static func span(_ pitch: ManagerMatchPitch) -> Double {
        pitch == .foul ? pitchArrival + InplayFoulTrace.duration + InplayFoulTrace.hold : pitchSpan
    }

    private static func terminalFoul(_ event: ManagerMatchEvent) -> Bool {
        event.pitches.last == .foul && event.tactics?.attack == .bunt && event.outcome == .strikeout
    }

    /// A display timetable for recorded outcomes, not measured pitch flight or a new judgement.
    static func pitchSequenceOffset(of event: ManagerMatchEvent?) -> Double {
        guard let event, event.presentation != nil, !event.pitches.isEmpty else { return 0 }
        let prefix = event.pitches.dropLast().reduce(0.0) { $0 + span($1) }
        return prefix + pitchArrival + (terminalFoul(event) ? InplayFoulTrace.duration : 0)
    }

    static func totalDuration(of event: ManagerMatchEvent?) -> Double {
        pitchSequenceOffset(of: event) + duration(of: event)
    }

    static func pitchFrame(of event: ManagerMatchEvent?, elapsed: Double) -> PitchFrame? {
        guard let event, event.presentation != nil, !event.pitches.isEmpty,
              elapsed.isFinite, elapsed >= 0 else { return nil }
        let last = event.pitches.count - 1
        let offset = pitchSequenceOffset(of: event)
        if elapsed >= totalDuration(of: event) {
            return PitchFrame(index: last, phase: .finished, balls: 0, strikes: 0,
                              caption: event.outcome.label, localProgress: 1)
        }
        if elapsed >= offset {
            let field = event.pitches[last] == .inPlay
            let foul = terminalFoul(event)
            return PitchFrame(index: last, phase: field ? .field : .call, balls: 0, strikes: 0,
                              caption: field ? "인플레이" : foul ? "파울 번트 · " + event.outcome.label : event.outcome.label,
                              localProgress: min(1, (elapsed - offset) / max(0.001, duration(of: event))),
                              foulElapsed: foul ? elapsed - offset + InplayFoulTrace.duration : nil)
        }
        var index = 0, start = 0.0
        while index < last {
            let next = start + span(event.pitches[index])
            guard elapsed >= next else { break }
            start = next
            index += 1
        }
        let within = elapsed - start
        let foul = event.pitches[index] == .foul
        let phase: PitchPhase
        if within < readyDuration { phase = .ready }
        else if within < pitchArrival { phase = .flight }
        else if foul && within < pitchArrival + InplayFoulTrace.duration { phase = .tracking }
        else { phase = .call }
        let countThrough = index + (phase == .call ? 1 : 0)
        var balls = 0, strikes = 0
        for pitch in event.pitches.prefix(countThrough) {
            switch pitch {
            case .ball: balls += 1
            case .calledStrike, .swingingStrike: strikes += 1
            case .foul: strikes = min(2, strikes + 1)
            case .inPlay: break
            }
        }
        let caption: String
        let progress: Double
        switch phase {
        case .ready:
            caption = "\(index + 1)구 준비"; progress = within / readyDuration
        case .flight:
            caption = "\(index + 1)구 투구"; progress = (within - readyDuration) / (pitchArrival - readyDuration)
        case .tracking:
            caption = InplayFoulTrace.trackingLabel
            progress = (within - pitchArrival) / InplayFoulTrace.duration
        case .call:
            switch event.pitches[index] {
            case .ball: caption = "볼"
            case .calledStrike: caption = "루킹 스트라이크"
            case .swingingStrike: caption = "헛스윙"
            case .foul: caption = "파울"
            case .inPlay: caption = "인플레이"
            }
            progress = foul ? (within - pitchArrival - InplayFoulTrace.duration) / InplayFoulTrace.hold
                            : (within - pitchArrival) / (pitchSpan - pitchArrival)
        case .field, .finished:
            return nil
        }
        return PitchFrame(index: index, phase: phase, balls: min(3, balls), strikes: min(2, strikes),
                          caption: caption, localProgress: min(1, max(0, progress)),
                          foulElapsed: foul && (phase == .tracking || phase == .call) ? within - pitchArrival : nil)
    }

    static func parkBeats(_ event: ManagerMatchEvent, close: Bool) -> [BallparkMotion.Beat] {
        guard let scene = event.presentation, !event.pitches.isEmpty else { return [] }
        var beats = [BallparkMotion.Beat]()
        var start = 0.0
        for pitch in event.pitches {
            beats.append(.init(start + readyDuration * 0.22, .fabric))
            beats.append(.init(start + readyDuration * 0.78, .cleat))
            start += span(pitch)
        }
        if let play = scene.play, event.pitches.last == .inPlay {
            let offset = pitchSequenceOffset(of: event)
            beats += BallparkMotion.field(play, close: close, stop: scene.stopAt).map { .init(offset + $0.at, $0.sound) }
            if BallparkMotion.greatCatch(play) || (close && play.fly?.caught == true && event.outsAdded > 0) {
                beats.append(.init(offset + scene.stopAt, .applause))
            }
        }
        return beats
    }

    struct PitchCue: Identifiable, Equatable {
        enum Kind: Equatable {
            case catchBall, contact, call(UmpireCall), crowd
        }
        let id: String
        let at: Double
        let kind: Kind
    }

    /// Cue positions share the display timetable and only reuse existing bundled sounds.
    static func cues(in game: ManagerMatchGame, event: ManagerMatchEvent) -> [PitchCue] {
        guard event.presentation != nil, !event.pitches.isEmpty else { return [] }
        var cues: [PitchCue] = []
        func add(_ kind: PitchCue.Kind, index: Int, at: Double, key: String) {
            cues.append(PitchCue(id: "\(event.number):\(index):\(key)", at: at, kind: kind))
        }
        let last = event.pitches.count - 1
        var start = 0.0
        for (index, pitch) in event.pitches.enumerated() {
            let arrival = start + pitchArrival
            start += span(pitch)
            let deciding = index == last
            switch pitch {
            case .ball:
                add(.catchBall, index: index, at: arrival, key: "catch")
                add(.call(deciding && event.outcome == .walk ? .walk : .ball), index: index,
                    at: arrival + 0.08, key: "call")
            case .calledStrike, .swingingStrike:
                add(.catchBall, index: index, at: arrival, key: "catch")
                add(.call(deciding && event.outcome == .strikeout ? .strikeout : .strike), index: index,
                    at: arrival + 0.08, key: "call")
            case .foul, .inPlay:
                add(.contact, index: index, at: arrival, key: "contact")
            }
        }
        let offset = pitchSequenceOffset(of: event)
        if event.pitches.last == .inPlay, event.outsAdded > 0 {
            add(.call(.out), index: last, at: offset + duration(of: event), key: "field-out")
        }
        if event.outcome == .homeRun, let scene = event.presentation {
            let visual = homeRunVisual(in: game, event: event)
            add(.crowd, index: last, at: offset + visual.flight / visual.duration * scene.stopAt, key: "home-run")
        }
        return cues.sorted { $0.at == $1.at ? $0.id < $1.id : $0.at < $1.at }
    }

    static func cuesCrossed(_ cues: [PitchCue], previous: Double, current: Double,
                            excluding emittedIDs: Set<String> = []) -> [PitchCue] {
        guard previous.isFinite, current.isFinite, previous >= 0, current >= previous else { return [] }
        return cues.filter { $0.at > previous && $0.at <= current && !emittedIDs.contains($0.id) }
    }

    static func duration(of event: ManagerMatchEvent?) -> Double {
        guard let event else { return 0 }
        return event.presentation?.stopAt ?? 2
    }

    /// Reopening a completed fixture shows its final result; replay starts only by explicit navigation.
    static func initialElapsed(in game: ManagerMatchGame) -> Double {
        guard game.complete, let last = game.events.last else { return 0 }
        let alertEnd = scoreboardAlert(in: game, event: last).map { pitchSequenceOffset(of: last) + $0.end } ?? 0
        return max(totalDuration(of: last), alertEnd)
    }

    static func playbackRate(for event: ManagerMatchEvent?, selectedSpeed: Int) -> Double {
        event?.presentation != nil && event?.scored.isEmpty == false ? 1 : Double(selectedSpeed)
    }

    /// Match the player's home-run stages using the spectator's stored scene clock.
    static func homeRunStage(in game: ManagerMatchGame, event: ManagerMatchEvent, elapsed: Double) -> HomeRunPresentation.Stage? {
        guard event.outcome == .homeRun, let scene = event.presentation,
              elapsed.isFinite, elapsed >= 0 else { return nil }
        let visual = homeRunVisual(in: game, event: event)
        let time = min(1, elapsed / scene.stopAt) * visual.duration
        return HomeRunPresentation.stage(visual, time: time, finished: elapsed >= scene.stopAt)
    }

    typealias ScoreboardAlertWindow = InplayScoreboardTimeline.Window

    /// The manager supplies its recorded display clock, not a new simulation.
    static func scoreboardAlert(in game: ManagerMatchGame, event: ManagerMatchEvent) -> ScoreboardAlertWindow? {
        guard let scene = event.presentation else { return nil }
        if let play = scene.play {
            return InplayScoreboardTimeline(runners: play.runners, stopAt: scene.stopAt, officialRuns: event.scored.count).window
        }
        guard event.outcome == .homeRun else { return nil }
        let visual = homeRunVisual(in: game, event: event)
        return InplayScoreboardTimeline(runners: visual.runners, stopAt: scene.stopAt,
                                        scale: scene.stopAt / visual.duration, officialRuns: event.scored.count).window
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
        let initialBatting = event.half.isMultiple(of: 2) ? game.away : game.home
        let initialDefending = event.half.isMultiple(of: 2) ? game.home : game.away
        let batting = game.effectiveTeam(teamID: initialBatting.teamID, atEventCount: event.number) ?? initialBatting
        let defending = game.effectiveTeam(teamID: initialDefending.teamID, atEventCount: event.number) ?? initialDefending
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

    /// Once a change is official the live idle field has a new cast. Replays still use the recorded event.
    static func showsChangedLineup(_ game: ManagerMatchGame, atLatestBoundary: Bool) -> Bool {
        guard atLatestBoundary, !game.complete else { return false }
        let count = game.events.count
        return game.battingChanges?.changes.last?.eventCount == count || game.pitching?.changes.last?.eventCount == count
    }

    /// Use the official lineup and bases only at the latest completed display boundary. A different
    /// order saved after the field replacement at the same event count must not hide that replacement.
    static func currentFieldProjection(_ game: ManagerMatchGame, atLatestBoundary: Bool) -> ManagerMatchGame? {
        guard atLatestBoundary, game.battingChanges?.changes.reversed()
            .prefix(while: { $0.eventCount == game.events.count }).contains(where: { $0.target != nil }) == true else { return nil }
        return game
    }

    static func displayedGame(_ game: ManagerMatchGame, eventNumber: Int?, finished: Bool, elapsed: Double = 0) -> ManagerMatchGame {
        guard let eventNumber, game.events.indices.contains(eventNumber) else { return game }
        let count = min(game.events.count, eventNumber + (finished ? 1 : 0))
        var shown = game
        if var battingChanges = shown.battingChanges {
            // Finishing PA N includes its result, but never the pending substitution for PA N+1.
            battingChanges.changes = battingChanges.changes.filter { $0.eventCount <= eventNumber }
            shown.battingChanges = battingChanges
        }
        if count == game.events.count {
            if let last = game.events.last, last.half == game.half,
               (game.battingChanges?.changes.contains { change in
                   guard change.eventCount == count, let target = change.target, case .runner = target else { return false }
                   return true
               } ?? false) { shown.bases = last.basesAfter }
            return shown
        }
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

    /// Keep ledger-prefix work outside the playback clock. Only the credited score
    /// steps depend on elapsed time; these values never become an official save.
    struct PreparedProjection {
        let eventNumber: Int?
        let scoreboardAlert: ScoreboardAlertWindow?
        let cues: [PitchCue]
        let parkBeats: [BallparkMotion.Beat]
        private let before: ManagerMatchGame
        private let after: ManagerMatchGame
        private let half: Int?
        private let scoreSteps: [(at: Double, runs: Int)]

        init(game: ManagerMatchGame, eventNumber: Int?) {
            self.eventNumber = eventNumber
            before = ManagerSpectatorPlayback.displayedGame(game, eventNumber: eventNumber, finished: false, elapsed: -1)
            after = ManagerSpectatorPlayback.displayedGame(game, eventNumber: eventNumber, finished: true)
            guard let eventNumber, game.events.indices.contains(eventNumber) else {
                half = nil; scoreboardAlert = nil; cues = []; parkBeats = []; scoreSteps = []
                return
            }
            let event = game.events[eventNumber]
            half = event.half
            scoreboardAlert = ManagerSpectatorPlayback.scoreboardAlert(in: game, event: event)
            cues = ManagerSpectatorPlayback.cues(in: game, event: event)
            parkBeats = ManagerSpectatorPlayback.parkBeats(event, close: abs(before.homeScore - before.awayScore) <= 1)
            guard let scene = event.presentation else { scoreSteps = []; return }

            var boundaries: [Double] = [0, scene.stopAt]
            if let play = scene.play {
                boundaries += play.runners.map(\.arrival)
            } else if event.outcome == .homeRun {
                let visual = ManagerSpectatorPlayback.homeRunVisual(in: game, event: event)
                for runner in visual.runners {
                    var at = runner.arrival / visual.duration * scene.stopAt
                    guard at.isFinite, at >= 0, at < scene.stopAt else { continue }
                    // Match visibleRuns' division-then-multiplication at the exact
                    // representable boundary rather than shifting a touch by one ulp.
                    while at > 0, at.nextDown / scene.stopAt * visual.duration >= runner.arrival {
                        at = at.nextDown
                    }
                    while at < scene.stopAt, at / scene.stopAt * visual.duration < runner.arrival {
                        at = at.nextUp
                    }
                    boundaries.append(at)
                }
            }
            var steps: [(at: Double, runs: Int)] = []
            for at in Set(boundaries.filter { $0.isFinite && $0 >= 0 }).sorted() {
                let runs = ManagerSpectatorPlayback.visibleRuns(in: game, event: event, elapsed: at)
                if steps.last?.runs != runs { steps.append((at, runs)) }
            }
            scoreSteps = steps
        }

        func displayed(finished: Bool, elapsed: Double = 0) -> ManagerMatchGame {
            if finished { return after }
            guard let half else { return before }
            let runs = elapsed.isFinite && elapsed >= 0
                ? scoreSteps.last(where: { $0.at <= elapsed })?.runs ?? 0 : 0
            var shown = before
            if half.isMultiple(of: 2) { shown.awayScore += runs } else { shown.homeScore += runs }
            shown.inningRuns[half] = (shown.inningRuns[half] ?? 0) + runs
            return shown
        }
    }
}
