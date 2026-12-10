import Foundation

struct ManagerMatchProjection: Equatable {
    let zoneChance: Double
    let chaseChance: Double
    let takeChance: Double
    let contactChance: Double
    let foulChance: Double
    let pitchQuality: Double
    let battedQuality: Double
    let homeRunChance: Double
}

@MainActor enum ManagerMatchEngine {
    static func make(fixture: ManagerWorldFixture, home: ManagerMatchTeam, away: ManagerMatchTeam,
                     rules: ManagerMatchRules, seed: UInt64, managedTeamID: String? = nil,
                     openingTactics: ManagerTacticsPlan? = nil, openingSetupID: UUID? = nil) throws -> ManagerMatchGame {
        try rules.validate()
        var game = ManagerMatchGame(fixture: fixture, seed: seed, rngState: seed, rules: rules,
                                   home: home, away: away, inningRuns: ManagerMatchGame.emptyInnings(rules))
        if rules.pitchingVersion == 1 { game.pitching = ManagerMatchPitching(managedTeamID: managedTeamID) }
        if rules.tacticsVersion == 1 {
            game.tactics = ManagerMatchTactics(managedTeamID: managedTeamID,
                openingPlan: openingTactics, openingSetupID: openingSetupID)
        }
        if rules.battingChangeVersion == 1 { game.battingChanges = ManagerMatchBattingChanges(managedTeamID: managedTeamID) }
        try game.validate()
        return game
    }

    /// One PA is atomic. Limits report failure; they never manufacture an out or a final score.
    static func advancePlateAppearance(_ game: inout ManagerMatchGame, maximumPitches: Int = 128,
                                       capturePresentation: Bool = false) throws {
        try game.validate()
        if game.complete { return }
        var next = game
        try advanceCheckedPlateAppearance(&next, maximumPitches: maximumPitches, capturePresentation: capturePresentation)
        game = next
    }

    /// Detached checked transitions avoid replaying the entire ledger before every PA in the same command.
    static func advanceHalfInning(_ game: inout ManagerMatchGame, maxPA: Int = 2_000) throws {
        try game.validate()
        if game.complete { return }
        guard maxPA > 0 else { throw ManagerMatchError.plateAppearanceLimit }
        var next = game
        let half = next.half
        for _ in 0..<maxPA {
            try advanceCheckedPlateAppearance(&next)
            if next.complete || next.half != half {
                try next.validate(); game = next; return
            }
        }
        throw ManagerMatchError.plateAppearanceLimit
    }

    static func applyPitcherChange(_ game: inout ManagerMatchGame, to incomingID: UUID,
                                   source: ManagerPitcherChangeSource) throws {
        try game.validate()
        var next = game
        try appendPitcherChange(&next, to: incomingID, source: source)
        try next.validate()
        game = next
    }

    static func applyTacticsChange(_ game: inout ManagerMatchGame, commandID: UUID,
                                   batting: ManagerBattingTactic, pitching: ManagerPitchingTactic,
                                   defense: ManagerDefensiveAlignment? = nil, attack: ManagerAttackOrder? = nil,
                                   batterID: UUID? = nil, fielderOrder: ManagerFielderPositionOrder? = nil,
                                   battingChangesCount: Int? = nil) throws {
        try game.validate()
        var next = game
        try next.recordTacticsChange(ManagerTacticsChange(eventCount: game.events.count,
            commandID: commandID, batting: batting, pitching: pitching, defense: defense, attack: attack,
            batterID: batterID, fielderOrder: fielderOrder, battingChangesCount: battingChangesCount))
        try next.validate()
        game = next
    }

    static func applyBatterChange(_ game: inout ManagerMatchGame, commandID: UUID, incomingID: UUID) throws {
        try game.validate()
        guard let outgoingID = game.nextBatterID, let position = game.pinchHitPosition(teamID: game.battingTeam.teamID) else {
            throw ManagerMatchError.invalidRecord
        }
        var next = game
        try next.recordBattingChange(ManagerBattingChange(eventCount: game.events.count, commandID: commandID,
            teamID: game.battingTeam.teamID, orderIndex: game.nextOrder, outgoingID: outgoingID,
            incomingID: incomingID, position: position))
        try next.validate()
        game = next
    }

    static func applyFieldSubstitution(_ game: inout ManagerMatchGame, command: ManagerChangeBatterCommand,
                                       teamID: String, target: ManagerFieldSubstitutionTarget) throws {
        try game.validate()
        guard command.target == target, command.expectedEventCount == game.events.count,
              let slot = game.fieldSubstitutionSlot(target, teamID: teamID),
              slot.orderIndex == command.expectedOrderIndex, slot.player.id == command.outgoingBatterID else {
            throw ManagerMatchError.invalidRecord
        }
        var next = game
        try next.recordBattingChange(ManagerBattingChange(eventCount: game.events.count, commandID: command.id,
            teamID: teamID, orderIndex: slot.orderIndex, outgoingID: slot.player.id,
            incomingID: command.incomingBatterID, position: slot.position, target: target,
            half: game.half, responsiblePitcherID: slot.responsiblePitcherID))
        try next.validate()
        game = next
    }

    private static func appendPitcherChange(_ game: inout ManagerMatchGame, to incomingID: UUID,
                                            source: ManagerPitcherChangeSource) throws {
        try game.recordPitcherChange(ManagerPitcherChange(eventCount: game.events.count, half: game.half,
            teamID: game.defendingTeam.teamID, outgoingID: game.currentPitcherID(for: game.defendingTeam),
            incomingID: incomingID, source: source, reason: source == .manual ? .manual : .workload))
    }

    private static func advanceCheckedPlateAppearance(_ game: inout ManagerMatchGame, maximumPitches: Int = 128,
                                                      capturePresentation: Bool = false) throws {
        if let replacement = ManagerPitchingRules.automaticCandidate(in: game) {
            try appendPitcherChange(&game, to: replacement.id, source: .ai)
        }
        guard (1...128).contains(maximumPitches),
              let storedBatter = game.battingTeam.player(game.battingTeam.lineup.battingOrder[game.nextOrder]),
              let pitcher = game.defendingTeam.player(game.currentPitcherID(for: game.defendingTeam)) else { throw ManagerMatchError.pitchLimit }
        let fatigueAdjusted = effectiveBatter(storedBatter, plateAppearances: game.battingStats(for: storedBatter.id).plateAppearances,
                                              policyVersion: game.rules.battingFatigueVersion)
        let batter = ManagerTacticsRules.effectiveBatter(fatigueAdjusted, using: game.activeTactics?.batting ?? .balanced)
        let pitchingTactic = game.activeTactics?.pitching ?? .balanced
        let attack = game.queuedAttack
        let workload = game.pitchingStats(for: pitcher.id).pitches
        let pressure = game.bases.contains { $0 != nil } || game.half >= 16
        var rng = game.rngState, balls = 0, strikes = 0
        var pitches: [ManagerMatchPitch] = []
        var outcome: ManagerMatchOutcome?
        var projection = project(batter: batter, pitcher: pitcher, pitches: workload, pressure: pressure, pitching: pitchingTactic)
        for count in 0..<maximumPitches {
            projection = project(batter: batter, pitcher: pitcher, pitches: workload + count, pressure: pressure, pitching: pitchingTactic)
            let zone = draw(&rng) < projection.zoneChance
            let swingChance = zone ? 1 - projection.takeChance : projection.chaseChance
            let initiative = attack == .aggressive ? (zone ? 0.14 : 0.07) : 0.0
            let swing = draw(&rng) < min(1, swingChance + initiative)
            let pitch: ManagerMatchPitch
            if !swing { pitch = zone ? .calledStrike : .ball }
            else if draw(&rng) >= projection.contactChance - (attack == .aggressive ? 0.035 : 0) { pitch = .swingingStrike }
            else { pitch = draw(&rng) < projection.foulChance ? .foul : .inPlay }
            pitches.append(pitch)
            switch pitch {
            case .ball: balls += 1
            case .calledStrike, .swingingStrike: strikes += 1
            case .foul: strikes = attack == .bunt ? strikes + 1 : min(2, strikes + 1)
            case .inPlay: break
            }
            if balls == 4 { outcome = .walk; break }
            if strikes == 3 { outcome = .strikeout; break }
            if pitch == .inPlay { break }
        }
        guard balls == 4 || strikes == 3 || pitches.last == .inPlay else { throw ManagerMatchError.pitchLimit }
        var event: ManagerMatchEvent
        if let outcome {
            let walk = ManagerMatchGame.walk(game.bases, batter: batter.id)
            event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter.id, pitcherID: pitcher.id,
                pitches: pitches, outcome: outcome, outsBefore: game.outs, outsAdded: outcome == .strikeout ? 1 : 0,
                basesBefore: game.bases, basesAfter: outcome == .walk ? walk.bases : game.outs == 2 ? [nil, nil, nil] : game.bases,
                scored: outcome == .walk ? walk.scored : [], retired: outcome == .strikeout ? [batter.id] : [],
                rbi: outcome == .walk ? walk.scored.count : 0, fielderID: nil, rngBefore: game.rngState, rngAfter: rng)
        } else {
            event = try fairBall(in: game, batter: batter, pitcher: pitcher, pitches: pitches,
                                 projection: projection, rng: &rng, capturePresentation: capturePresentation)
        }
        event.tactics = game.activeTactics
        if game.outs + event.outsAdded == 3 && event.outcome == .strikeout { event.thirdOut = .strikeout }
        if capturePresentation, event.presentation == nil {
            event.presentation = ManagerMatchScene(play: nil, stopAt: ManagerMatchScene.terminalDuration(for: event.outcome))
        }
        var next = game
        try next.record(event)
        game = next
    }

    static func finish(_ game: inout ManagerMatchGame, maxPA: Int = 2_000) throws {
        try game.validate()
        if game.complete { return }
        guard maxPA > 0 else { throw ManagerMatchError.plateAppearanceLimit }
        var next = game
        for _ in 0..<maxPA {
            try advanceCheckedPlateAppearance(&next)
            if next.complete { try next.validate(); game = next; return }
        }
        throw ManagerMatchError.plateAppearanceLimit
    }

    /// manager-match-v1 balance projection, not the player's pitch-type or personal-PA model.
    /// Velocity/stuff/breaking form quality; control governs zone frequency; stamina forms per-pitch workload.
    /// Contact/discipline/mental govern swings and fair contact, power the ball/HR; speed/defense/arm go to field rules.
    static func project(batter: ManagerWorldPlayer, pitcher: ManagerWorldPlayer, pitches: Int, pressure: Bool,
                        pitching: ManagerPitchingTactic = .balanced) -> ManagerMatchProjection {
        let bat = batter.abilities, arm = pitcher.abilities
        let ability = MatchAbilityStats(mental: arm.mental, velocity: arm.velocity, control: arm.control,
                                       stuff: arm.stuff, stamina: arm.stamina, fatigue: pitcher.fatigue)
        let workload = Double(pitcher.fatigue) + Double(pitches) * ability.pitchCost
        let execution = ability.execution(currentFatigue: workload, pressure: pressure)
        let pitchQuality = clamp((0.45 + (arm.velocity - 50) * 0.002 + (arm.stuff - 50) * 0.002
                                  + (arm.breaking - 50) * 0.0015) * execution, 0.05, 0.95)
        let composure = pressure ? (bat.mental - 50) * 0.0008 : 0
        let contact = clamp(0.72 + (bat.contact - 50) * 0.003 - (pitchQuality - 0.45) * 0.25 + composure, 0.35, 0.95)
        let quality = clamp(0.52 + (bat.contact - 50) * 0.003 + (bat.discipline - 50) * 0.001
                            + (ability.hitChance(quality: pitchQuality) - 0.27) * 0.7 + composure, 0.05, 0.98)
        let hr = clamp(ability.homeRunChance(quality: pitchQuality) * (0.08 + bat.power / 170), 0.005, 0.12)
        return ManagerMatchProjection(zoneChance: clamp(0.56 + (arm.control - 50) * 0.0025 + pitching.zoneAdjustment, 0.35, 0.75),
            chaseChance: clamp(0.22 - (bat.discipline - 50) * 0.002, 0.08, 0.38),
            takeChance: clamp(0.24 + (bat.discipline - 50) * 0.001, 0.12, 0.4), contactChance: contact,
            foulChance: clamp(0.24 + (pitchQuality - 0.45) * 0.08, 0.14, 0.35), pitchQuality: pitchQuality,
            battedQuality: quality, homeRunChance: hr)
    }

    /// Only newly adopted games use the batting rule; the immutable roster retains raw abilities.
    static func effectiveBatter(_ player: ManagerWorldPlayer, plateAppearances: Int, policyVersion: Int?) -> ManagerWorldPlayer {
        guard policyVersion == 1 else { return player }
        var effective = player
        let factor = ManagerTrainingRules.fatigueFactor(Double(player.fatigue) + Double(plateAppearances))
        effective.abilities.contact *= factor
        effective.abilities.power *= factor
        effective.abilities.discipline *= factor
        return effective
    }

    private static func fairBall(in game: ManagerMatchGame, batter: ManagerWorldPlayer, pitcher: ManagerWorldPlayer,
                                 pitches: [ManagerMatchPitch], projection: ManagerMatchProjection,
                                 rng: inout UInt64, capturePresentation: Bool) throws -> ManagerMatchEvent {
        let attack = game.queuedAttack
        let homeRunDraw = draw(&rng)
        let homeRunChance = projection.homeRunChance * (attack == .aggressive ? 1.2 : 1)
        if attack != .bunt, homeRunDraw < min(0.12, homeRunChance) {
            let scored = game.bases.reversed().compactMap { $0 } + [batter.id]
            return ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter.id, pitcherID: pitcher.id,
                pitches: pitches, outcome: .homeRun, outsBefore: game.outs, outsAdded: 0, basesBefore: game.bases,
                basesAfter: [nil, nil, nil], scored: scored, retired: [], rbi: scored.count, fielderID: nil,
                rngBefore: game.rngState, rngAfter: rng)
        }
        func runner(_ id: UUID) throws -> FieldRunnerProfile {
            guard let player = game.battingTeam.player(id) else { throw ManagerMatchError.invalidRecord }
            let origin = game.supportsFieldSubstitutions && id != batter.id ? (game.runnerOriginPitcher(id) ?? pitcher.id) : pitcher.id
            return FieldRunnerProfile(speed: player.abilities.speed, responsiblePitcher: origin.uuidString, id: id.uuidString)
        }
        let before = try game.bases.map { try $0.map { try runner($0) } }
        let speed = draw(&rng), angle = draw(&rng), direction = draw(&rng)
        let quality = projection.battedQuality + (attack == .aggressive ? 0.06 : 0)
        let ball = MatchBattedBall.make(quality: quality, contact: batter.abilities.contact,
            power: batter.abilities.power, bunt: attack == .bunt, offsetY: attack == .sacrificeFly ? 0.32 : 0,
            speedDraw: speed, angleDraw: angle, directionDraw: direction)
        let positions = game.activeTactics?.fieldingPositions ?? DetailedFieldRules.positions
        let defenders = try game.defendingTeam.fielders(pitcherID: pitcher.id), hitter = try runner(batter.id)
        var play = ball.kind.airborne
            ? DetailedFieldRules.resolveFly(half: game.half, order: game.nextOrder, landing: ball.landing, flight: ball.flight,
                runners: before, batter: hitter, outs: game.outs, stats: nil, defending: false, ownBatter: false,
                relayEnabled: true, npc: defenders, positions: positions)
            : DetailedFieldRules.resolve(half: game.half, order: game.nextOrder, landing: ball.landing, flight: ball.flight,
                runners: before, batter: hitter, outs: game.outs, stats: nil, defending: false, ownBatter: false,
                doublePlayEnabled: true, groundBall: ball.kind != .bunt, relayEnabled: true, npc: defenders,
                continuationEnabled: true, positions: positions)
        play.battedBall = ball
        var event = try compact(play, in: game, batter: batter.id, pitcher: pitcher.id, pitches: pitches,
                                fielder: UUID(uuidString: defenders[play.fielder].id), rngAfter: rng)
        if capturePresentation {
            play.ball = ball.nodes + play.ball.filter { $0.at > ball.flight }
            event.presentation = ManagerMatchScene(play: play,
                stopAt: try ManagerMatchScene.stopTime(for: play, event: event, in: game))
        }
        return event
    }

    static func compact(_ play: MatchDetailedPlay, in game: ManagerMatchGame, batter: UUID, pitcher: UUID,
                                pitches: [ManagerMatchPitch], fielder: UUID?, rngAfter: UInt64) throws -> ManagerMatchEvent {
        func id(_ runner: DetailedRunner) throws -> UUID {
            guard let text = runner.profile.id, let value = UUID(uuidString: text) else { throw ManagerMatchError.invalidRecord }
            return value
        }
        let retired = play.runners.filter(\.out).sorted { ($0.retiredAt ?? $0.arrival) < ($1.retiredAt ?? $1.arrival) }
        let third = game.outs + play.outsAdded == 3
        let thirdAt = retired.last.map { $0.retiredAt ?? $0.arrival } ?? .infinity
        let batterBeforeFirst = play.fly?.caught != true && play.runners.contains { $0.from == 0 && $0.out && $0.destination <= 1 }
        let cancel = third && (play.secondThrow?.out == true || (play.out && play.force) || batterBeforeFirst)
        let scored = play.runners.filter { !$0.out && $0.destination == 4 && !cancel && (!third || $0.arrival < thirdAt) }
            .sorted { $0.arrival == $1.arrival ? ($0.profile.id ?? "") < ($1.profile.id ?? "") : $0.arrival < $1.arrival }
        guard scored.count == play.runs, retired.count == play.outsAdded else { throw ManagerMatchError.invalidRecord }
        var actualScored = scored, actualRetired = retired
        var creditedHitBases = play.hitBases
        var after = try play.afterRunners.map { profile -> UUID? in
            guard let profile else { return nil }
            guard let text = profile.id, let uuid = UUID(uuidString: text) else { throw ManagerMatchError.invalidRecord }
            return uuid
        }
        if !game.half.isMultiple(of: 2), game.half >= 17, game.homeScore + scored.count > game.awayScore {
            let needed = game.awayScore - game.homeScore + 1
            actualScored = Array(scored.prefix(needed))
            let winner = actualScored.last!
            if creditedHitBases > 0 { creditedHitBases = min(creditedHitBases, max(1, 4 - winner.from)) }
            let winningAt = winner.arrival
            actualRetired = retired.filter { ($0.retiredAt ?? $0.arrival) <= winningAt }
            // The game ends at this home touch. Multiple runners can be between the same two
            // bags; their last passed bag is not a unique live occupancy to carry forward.
            after = [nil, nil, nil]
        }
        let retiredIDs = try actualRetired.map { try id($0) }, scoredIDs = try actualScored.map { try id($0) }
        let outcome: ManagerMatchOutcome
        switch creditedHitBases {
        case 1: outcome = .single
        case 2: outcome = .double
        case 3: outcome = .triple
        default:
            let sacrificeBunt = game.queuedAttack == .bunt && play.battedBall?.kind == .bunt
                && retiredIDs == [batter] && play.runners.contains { $0.from > 0 && !$0.out && $0.destination > $0.from }
            if sacrificeBunt { outcome = .sacrificeBunt }
            else if play.fly?.caught == true && !scoredIDs.isEmpty && game.outs < 2 { outcome = .sacrificeFly }
            else if retiredIDs.contains(batter) { outcome = play.fly?.caught == true ? .flyOut : .groundOut }
            else { outcome = .fieldersChoice }
        }
        var event = ManagerMatchEvent(number: game.events.count, half: game.half, batterID: batter, pitcherID: pitcher,
            pitches: pitches, outcome: outcome, outsBefore: game.outs, outsAdded: retiredIDs.count,
            basesBefore: game.bases, basesAfter: after, scored: scoredIDs, retired: retiredIDs,
            rbi: min(play.rbi, scoredIDs.count), fielderID: fielder, rngBefore: game.rngState, rngAfter: rngAfter)
        event.tactics = game.activeTactics
        let hitter = play.runners.first { $0.from == 0 }
        event.batterSafeBase = max(play.hitBases, min(3, hitter.map { $0.out ? max(0, $0.destination - 1) : $0.destination } ?? 0))
        if game.outs + retiredIDs.count == 3 {
            let last = actualRetired.last
            if cancel { event.thirdOut = batterBeforeFirst ? .batterBeforeFirst : .force }
            else if play.fly?.caught == true, try last.map({ try id($0) }) == batter { event.thirdOut = .batterBeforeFirst }
            else { event.thirdOut = .tag }
        }
        return event
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double { min(high, max(low, value)) }

    /// SplitMix64 is deterministic even when the saved seed/state is zero.
    private static func draw(_ state: inout UInt64) -> Double {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Double(value >> 11) / 9_007_199_254_740_992
    }
}
