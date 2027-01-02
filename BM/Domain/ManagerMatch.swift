import Foundation

struct ManagerMatchRules: Codable, Equatable {
    var version = 1
    let maximumInnings: Int
    var battingFatigueVersion: Int? = nil
    var pitchingVersion: Int? = nil
    var tacticsVersion: Int? = nil
    var battingChangeVersion: Int? = nil

    func validate() throws {
        let legacy = pitchingVersion == nil && ((version == 1 && battingFatigueVersion == nil)
            || (version == 2 && battingFatigueVersion == 1))
        let pitching = version == 3 && pitchingVersion == 1 && (battingFatigueVersion == nil || battingFatigueVersion == 1)
        let tactics = version == 4 && tacticsVersion == 1 && pitchingVersion == 1
            && (battingFatigueVersion == nil || battingFatigueVersion == 1)
        let battingChanges = [5, 6].contains(version) && battingChangeVersion == 1 && tacticsVersion == 1 && pitchingVersion == 1
            && (battingFatigueVersion == nil || battingFatigueVersion == 1)
        guard [9, 10, 12].contains(maximumInnings),
              ((((legacy || pitching) && tacticsVersion == nil) || tactics) && battingChangeVersion == nil) || battingChanges else {
            throw ManagerMatchError.invalidRecord
        }
    }
}

/// Scoped to one validation of one immutable world. Transfers still use the roster at first pitch.
struct ManagerMatchRosterValidator {
    private let world: ManagerWorld
    private let playersByID: [UUID: ManagerWorldPlayer]

    init(_ world: ManagerWorld) {
        self.world = world
        playersByID = Dictionary(world.players.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func validate(_ match: ManagerPlayedMatch) throws {
        guard match.startedRevision >= 1 else { throw ManagerWorldError.invalidFile }
        let revision = match.startedRevision - 1
        let changed = world.hasRegistrationChanges(through: revision)
        for team in [match.game.home, match.game.away] {
            guard team.registrationVersion == (changed ? 1 : nil) else { throw ManagerWorldError.invalidFile }
            if match.completedRevision == nil {
                guard team.players == world.roster(team.teamID) else { throw ManagerWorldError.invalidFile }
                continue
            }
            let players = team.players
            guard playersByID.count == world.players.count,
                  Set(players.map(\.number)).count == players.count else { throw ManagerWorldError.invalidFile }
            let identity: [UUID: ManagerWorldPlayer]
            if changed {
                let roster = world.roster(team.teamID, through: revision)
                guard Set(players.map(\.id)) == Set(roster.map(\.id)) else { throw ManagerWorldError.invalidFile }
                identity = Dictionary(uniqueKeysWithValues: roster.map { ($0.id, $0) })
            } else {
                identity = playersByID
            }
            guard players.allSatisfy({ saved in
                identity[saved.id].map { saved.hasSameIdentity(as: $0) } == true
            }) else { throw ManagerWorldError.invalidFile }
        }
    }
}

struct ManagerMatchTeam: Codable, Equatable {
    let teamID: String
    let players: [ManagerWorldPlayer]
    let lineup: ManagerLineup
    let starterID: UUID
    let battingSides: [String: ManagerBattingSide]?
    let registrationVersion: Int?

    init(teamID: String, players: [ManagerWorldPlayer], lineup: ManagerLineup, starterID: UUID,
         battingSides: [String: ManagerBattingSide]? = nil, registrationVersion: Int? = nil) {
        self.teamID = teamID; self.players = players; self.lineup = lineup; self.starterID = starterID
        self.battingSides = battingSides; self.registrationVersion = registrationVersion
    }

    func player(_ id: UUID) -> ManagerWorldPlayer? { players.first { $0.id == id } }
    func battingSide(for id: UUID) -> ManagerBattingSide? { battingSides?[id.uuidString] }

    @MainActor func validate() throws {
        if let battingSides {
            guard battingSides.count == players.count, Set(battingSides.keys) == Set(players.map { $0.id.uuidString }) else {
                throw ManagerMatchError.invalidRecord
            }
        }
        let positions = Set(FieldPosition.allCases.map(\.rawValue))
        let batters = Set(players.filter { $0.role == .batter }.map(\.id))
        let pitchers = Set(players.filter { $0.role == .pitcher }.map(\.id))
        let legalCount = registrationVersion == 1 ? ManagerTransferRules.legal(players)
            : registrationVersion == nil && players.count == 26 && batters.count == 14 && pitchers.count == 12
        guard !teamID.isEmpty, legalCount, Set(players.map(\.id)).count == players.count,
              players.allSatisfy({ $0.teamID == teamID && !$0.name.isEmpty && (0...100).contains($0.fatigue)
                  && $0.abilities.values.allSatisfy { $0.isFinite && (0...100).contains($0) }
                  && ($0.role == .pitcher ? $0.position == "P" : positions.contains($0.position)) }),
              lineup.battingOrder.count == 9, Set(lineup.battingOrder).count == 9,
              Set(lineup.battingOrder).isSubset(of: batters),
              Set(lineup.defense.keys) == positions, Set(lineup.defense.values).count == 8,
              lineup.defense.allSatisfy({ position, id in
                  player(id)?.position == position && batters.contains(id) && lineup.battingOrder.contains(id)
              }),
              lineup.rotation.count == 5, Set(lineup.rotation).count == 5,
              Set(lineup.rotation).isSubset(of: pitchers), lineup.rotation.contains(starterID) else {
            throw ManagerMatchError.invalidRecord
        }
    }

    @MainActor func validateBattingSideSnapshot(in world: ManagerWorld, startedRevision: Int) throws {
        let expected = world.battingSides.flatMap { sides in
            startedRevision >= sides.adoptedRevision ? sides.subset(for: players, in: world) : nil
        }
        guard battingSides == expected else { throw ManagerWorldError.invalidFile }
    }

    /// The DH stays only in the separate batting order; P can be the saved current reliever.
    @MainActor func fielders(pitcherID: UUID? = nil) throws -> [MatchNPCPlayer] {
        try DetailedFieldRules.names.map { position in
            let id = position == "P" ? (pitcherID ?? starterID) : lineup.defense[position]
            guard let id, let player = player(id) else { throw ManagerMatchError.invalidRecord }
            if position == "P", player.role != .pitcher { throw ManagerMatchError.invalidRecord }
            return MatchNPCPlayer(id: id.uuidString, position: position, speed: player.abilities.speed,
                                  defense: player.abilities.defense, arm: player.abilities.arm)
        }
    }
}

enum ManagerMatchPitch: String, Codable {
    case ball, calledStrike, swingingStrike, foul, inPlay
}

enum ManagerMatchOutcome: String, Codable {
    case walk, strikeout, single, double, triple, homeRun, groundOut, flyOut, fieldersChoice, sacrificeFly, sacrificeBunt

    var hitBases: Int {
        switch self { case .single: 1; case .double: 2; case .triple: 3; case .homeRun: 4; default: 0 }
    }
    var label: String {
        switch self {
        case .walk: "볼넷"; case .strikeout: "삼진"; case .single: "안타"; case .double: "2루타"
        case .triple: "3루타"; case .homeRun: "홈런"; case .groundOut: "땅볼 아웃"
        case .flyOut: "뜬공 아웃"; case .fieldersChoice: "야수 선택"; case .sacrificeFly: "희생 플라이"
        case .sacrificeBunt: "희생 번트"
        }
    }
}

enum ManagerThirdOut: String, Codable { case none, strikeout, force, batterBeforeFirst, tag }

/// Optional presentation captures the same resolved PA; old and unattended games retain only the compact ledger.
struct ManagerMatchScene: Codable, Equatable {
    var version = 1
    let play: MatchDetailedPlay?
    let stopAt: Double

    static func terminalDuration(for outcome: ManagerMatchOutcome) -> Double {
        outcome == .homeRun ? 6 : 2
    }

    static func stopTime(for play: MatchDetailedPlay, event: ManagerMatchEvent, in game: ManagerMatchGame) throws -> Double {
        if !game.half.isMultiple(of: 2), game.half >= 17,
           game.homeScore + event.scored.count > game.awayScore {
            guard let winner = event.scored.last,
                  let runner = play.runners.first(where: { $0.profile.id == winner.uuidString && !$0.out && $0.destination == 4 }) else {
                throw ManagerMatchError.invalidRecord
            }
            return runner.arrival
        }
        return play.duration
    }

    @MainActor func validate(event: ManagerMatchEvent, in game: ManagerMatchGame) throws {
        guard version == 1, stopAt.isFinite, stopAt > 0 else { throw ManagerMatchError.invalidRecord }
        guard let play else {
            guard [.walk, .strikeout, .homeRun].contains(event.outcome),
                  stopAt == Self.terminalDuration(for: event.outcome) else { throw ManagerMatchError.invalidRecord }
            return
        }
        guard ![.walk, .strikeout, .homeRun].contains(event.outcome), play.battedBall != nil,
              play.half == game.half, play.order == game.nextOrder, play.outsBefore == game.outs,
              !play.ownDefense, !play.ownBatter, play.appliedTraits.isEmpty,
              play.pitchEvent == nil, play.runningEvent == nil,
              play.special == nil, play.appeal == nil, play.misplay == nil else {
            throw ManagerMatchError.invalidRecord
        }
        if let review = play.review {
            guard review.version == 1, review.before == nil, review.after == nil,
                  review.ruling == nil, review.eventID == nil, review.heldAtSecond != false else {
                throw ManagerMatchError.invalidRecord
            }
        }
        try play.validate()
        if let tactics = event.tactics, tactics.defense != nil || tactics.fielderOrder != nil || tactics.fieldingPlacements != nil {
            guard play.fielders.map({ $0.first?.point }) == tactics.fieldingPositions.map(Optional.some) else {
                throw ManagerMatchError.invalidRecord
            }
        }
        if event.tactics?.attack == .bunt {
            guard let kind = play.battedBall?.kind, kind == .bunt || kind == .buntPop else {
                throw ManagerMatchError.invalidRecord
            }
        }
        let defenders = try game.defendingTeam.fielders(pitcherID: event.pitcherID)
        guard defenders.indices.contains(play.fielder),
              UUID(uuidString: defenders[play.fielder].id) == event.fielderID else { throw ManagerMatchError.invalidRecord }
        for runner in play.runners {
            let expectedID = runner.from == 0 ? event.batterID : game.bases[runner.from - 1]
            guard let expectedID, runner.profile.id == expectedID.uuidString,
                  runner.profile.responsiblePitcher == (runner.from != 0 && game.supportsFieldSubstitutions
                      ? (game.runnerOriginPitcher(expectedID) ?? event.pitcherID) : event.pitcherID).uuidString,
                  runner.profile.speed == game.battingTeam.player(expectedID)?.abilities.speed else {
                throw ManagerMatchError.invalidRecord
            }
        }
        guard play.runners.count == game.bases.compactMap({ $0 }).count + 1 else { throw ManagerMatchError.invalidRecord }
        let compact = try ManagerMatchEngine.compact(play, in: game, batter: event.batterID, pitcher: event.pitcherID,
            pitches: event.pitches, fielder: event.fielderID, rngAfter: event.rngAfter)
        var recorded = event; recorded.presentation = nil
        guard recorded == compact, abs(stopAt - (try Self.stopTime(for: play, event: event, in: game))) < 0.000001 else {
            throw ManagerMatchError.invalidRecord
        }
    }
}

/// One compact, resolved PA. Presentation never supplies a new judgement or consumes match RNG.
struct ManagerMatchEvent: Codable, Equatable {
    let number: Int
    let half: Int
    let batterID: UUID
    let pitcherID: UUID
    let pitches: [ManagerMatchPitch]
    let outcome: ManagerMatchOutcome
    let outsBefore: Int
    let outsAdded: Int
    let basesBefore: [UUID?]
    let basesAfter: [UUID?]
    let scored: [UUID]
    let retired: [UUID]
    let rbi: Int
    let fielderID: UUID?
    let rngBefore: UInt64
    let rngAfter: UInt64
    var thirdOut: ManagerThirdOut = .none
    var batterSafeBase: Int = 0
    var presentation: ManagerMatchScene? = nil
    var tactics: ManagerEventTactics? = nil

    static func expectedRNGAfter(before: UInt64, pitches: [ManagerMatchPitch], outcome: ManagerMatchOutcome) -> UInt64 {
        let pitchDraws = pitches.reduce(0) { count, pitch in
            count + (pitch == .ball || pitch == .calledStrike ? 2 : pitch == .swingingStrike ? 3 : 4)
        }
        let fairDraws = pitches.last == .inPlay ? (outcome == .homeRun ? 1 : 4) : 0
        return before &+ (0x9E3779B97F4A7C15 &* UInt64(pitchDraws + fairDraws))
    }

    var pitchCount: Int { pitches.count }

    func validatePitches() throws {
        guard (1...128).contains(pitches.count) else { throw ManagerMatchError.invalidRecord }
        var balls = 0, strikes = 0
        for (index, pitch) in pitches.enumerated() {
            switch pitch {
            case .ball: balls += 1
            case .calledStrike, .swingingStrike: strikes += 1
            case .foul: strikes = tactics?.attack == .bunt ? strikes + 1 : min(2, strikes + 1)
            case .inPlay: break
            }
            let terminal = balls == 4 || strikes == 3 || pitch == .inPlay
            guard terminal == (index == pitches.count - 1), balls <= 4, strikes <= 3 else {
                throw ManagerMatchError.invalidRecord
            }
        }
        switch outcome {
        case .walk: guard balls == 4 else { throw ManagerMatchError.invalidRecord }
        case .strikeout: guard strikes == 3 else { throw ManagerMatchError.invalidRecord }
        default: guard pitches.last == .inPlay else { throw ManagerMatchError.invalidRecord }
        }
    }
}

struct ManagerMatchGame: Codable, Equatable {
    var version = 1
    let fixture: ManagerWorldFixture
    let seed: UInt64
    var rngState: UInt64
    let rules: ManagerMatchRules
    let home: ManagerMatchTeam
    let away: ManagerMatchTeam
    var half = 0
    var outs = 0
    var bases: [UUID?] = [nil, nil, nil]
    var homeOrder = 0
    var awayOrder = 0
    var homeScore = 0
    var awayScore = 0
    var inningRuns: [Int?]
    var events: [ManagerMatchEvent] = []
    var complete = false
    var pitching: ManagerMatchPitching? = nil
    var tactics: ManagerMatchTactics? = nil
    var battingChanges: ManagerMatchBattingChanges? = nil

    var battingTeam: ManagerMatchTeam {
        let initial = half.isMultiple(of: 2) ? away : home
        return effectiveTeam(teamID: initial.teamID) ?? initial
    }
    var defendingTeam: ManagerMatchTeam {
        let initial = half.isMultiple(of: 2) ? home : away
        return effectiveTeam(teamID: initial.teamID) ?? initial
    }
    var nextOrder: Int { half.isMultiple(of: 2) ? awayOrder : homeOrder }

    @MainActor func validate() throws {
        try rules.validate(); try home.validate(); try away.validate()
        guard version == 1, fixture.homeID == home.teamID, fixture.awayID == away.teamID,
              home.teamID != away.teamID, (1...30).contains(fixture.round),
              Set(home.players.map(\.id)).isDisjoint(with: Set(away.players.map(\.id))),
              events.count <= 100_000 else { throw ManagerMatchError.invalidRecord }
        _ = try GameDate(fixture.date)
        if rules.pitchingVersion == 1 {
            guard let pitching, pitching.version == 1,
                  pitching.managedTeamID.map({ $0 == home.teamID || $0 == away.teamID }) ?? true,
                  pitching.changes.count <= 14 else { throw ManagerMatchError.invalidRecord }
        } else if pitching != nil { throw ManagerMatchError.invalidRecord }
        if rules.tacticsVersion == 1 {
            guard let tactics, tactics.version == 1,
                  tactics.managedTeamID == pitching?.managedTeamID,
                  tactics.openingPlan == nil || ([5, 6].contains(rules.version) && tactics.managedTeamID != nil),
                  tactics.openingPlan?.hasValidFieldingPlacements ?? true,
                  tactics.openingSetupID == nil || tactics.openingPlan != nil else { throw ManagerMatchError.invalidRecord }
        } else if tactics != nil { throw ManagerMatchError.invalidRecord }
        if rules.battingChangeVersion == 1 {
            guard let battingChanges, battingChanges.version == 1,
                  battingChanges.managedTeamID == pitching?.managedTeamID else { throw ManagerMatchError.invalidRecord }
        } else if battingChanges != nil { throw ManagerMatchError.invalidRecord }
        var replay = ManagerMatchGame(fixture: fixture, seed: seed, rngState: seed, rules: rules,
                                     home: home, away: away, inningRuns: Self.emptyInnings(rules))
        replay.pitching = pitching.map { ManagerMatchPitching(managedTeamID: $0.managedTeamID) }
        replay.tactics = tactics.map { ManagerMatchTactics(managedTeamID: $0.managedTeamID,
            openingPlan: $0.openingPlan, openingSetupID: $0.openingSetupID) }
        replay.battingChanges = battingChanges.map { ManagerMatchBattingChanges(managedTeamID: $0.managedTeamID) }
        let changes = pitching?.changes ?? []
        let instructions = tactics?.changes ?? []
        let substitutions = battingChanges?.changes ?? []
        var changeIndex = 0, instructionIndex = 0, substitutionIndex = 0
        func applySubstitutions(upTo count: Int = .max) throws {
            while substitutionIndex < count, substitutions.indices.contains(substitutionIndex),
                  substitutions[substitutionIndex].eventCount == replay.events.count {
                try replay.recordBattingChange(substitutions[substitutionIndex]); substitutionIndex += 1
            }
        }
        func applyTacticsAndSubstitutions(legacySubstitutionsFirst: Bool) throws {
            let hasSequencedInstructions = instructions[instructionIndex...]
                .prefix { $0.eventCount == replay.events.count }.contains { $0.battingChangesCount != nil }
            if legacySubstitutionsFirst && !hasSequencedInstructions { try applySubstitutions() }
            while instructions.indices.contains(instructionIndex), instructions[instructionIndex].eventCount == replay.events.count {
                let instruction = instructions[instructionIndex]
                if let count = instruction.battingChangesCount { try applySubstitutions(upTo: count) }
                try replay.recordTacticsChange(instruction); instructionIndex += 1
            }
            try applySubstitutions()
        }
        for event in events {
            try applyTacticsAndSubstitutions(legacySubstitutionsFirst: true)
            while changes.indices.contains(changeIndex), changes[changeIndex].eventCount == replay.events.count {
                try replay.recordPitcherChange(changes[changeIndex]); changeIndex += 1
            }
            // A recorded first PA cannot silently omit the deterministic opponent decision.
            guard ManagerPitchingRules.automaticCandidate(in: replay) == nil else { throw ManagerMatchError.invalidRecord }
            try replay.record(event)
        }
        while changes.indices.contains(changeIndex), changes[changeIndex].eventCount == replay.events.count {
            try replay.recordPitcherChange(changes[changeIndex]); changeIndex += 1
        }
        try applyTacticsAndSubstitutions(legacySubstitutionsFirst: false)
        guard changeIndex == changes.count, instructionIndex == instructions.count,
              substitutionIndex == substitutions.count else { throw ManagerMatchError.invalidRecord }
        guard self == replay else { throw ManagerMatchError.invalidRecord }
    }

    static func emptyInnings(_ rules: ManagerMatchRules) -> [Int?] {
        var values = [Int?](repeating: nil, count: rules.maximumInnings * 2)
        if !values.isEmpty { values[0] = 0 }
        return values
    }

    static func walk(_ before: [UUID?], batter: UUID) -> (bases: [UUID?], scored: [UUID]) {
        var after = before
        var scored: [UUID] = []
        if before[0] != nil {
            if before[1] != nil {
                if let third = before[2] { scored.append(third) }
                after[2] = before[1]
            }
            after[1] = before[0]
        }
        after[0] = batter
        return (after, scored)
    }

    /// A shared checked transition is used by the engine and by decoded-ledger validation.
    @MainActor mutating func record(_ event: ManagerMatchEvent) throws {
        guard !complete, inningRuns.indices.contains(half), inningRuns[half] != nil,
              event.number == events.count, event.half == half, event.outsBefore == outs,
              event.basesBefore == bases, event.basesAfter.count == 3,
              event.rngBefore == rngState, event.tactics == activeTactics,
              (rules.tacticsVersion == 1) == (event.tactics != nil),
              (rules.battingChangeVersion == 1) == (battingChanges != nil),
              event.rngAfter == ManagerMatchEvent.expectedRNGAfter(before: rngState, pitches: event.pitches, outcome: event.outcome),
              battingTeam.lineup.battingOrder.indices.contains(nextOrder),
              event.batterID == battingTeam.lineup.battingOrder[nextOrder], event.pitcherID == currentPitcherID(for: defendingTeam),
              !bases.compactMap({ $0 }).contains(event.batterID),
              (0...min(2, 3 - outs)).contains(event.outsAdded), event.retired.count == event.outsAdded,
              Set(event.retired).count == event.retired.count, Set(event.scored).count == event.scored.count,
              (0...4).contains(event.scored.count), (0...event.scored.count).contains(event.rbi) else {
            throw ManagerMatchError.invalidRecord
        }
        try event.validatePitches()
        try event.presentation?.validate(event: event, in: self)
        let participants = Set(bases.compactMap { $0 } + [event.batterID])
        let retired = Set(event.retired), scored = Set(event.scored), after = event.basesAfter.compactMap { $0 }
        let wins = !half.isMultiple(of: 2) && half >= 17 && homeScore + event.scored.count > awayScore
        guard retired.isSubset(of: participants), scored.isSubset(of: participants), retired.isDisjoint(with: scored),
              after.count == Set(after).count, Set(after).isSubset(of: participants.subtracting(retired).subtracting(scored)) else {
            throw ManagerMatchError.invalidRecord
        }
        if let fielder = event.fielderID {
            guard try defendingTeam.fielders(pitcherID: currentPitcherID(for: defendingTeam)).contains(where: { $0.id == fielder.uuidString }) else {
                throw ManagerMatchError.invalidRecord
            }
        }
        let third = outs + event.outsAdded == 3
        guard third ? event.thirdOut != .none : event.thirdOut == .none else { throw ManagerMatchError.invalidRecord }
        if third {
            guard event.thirdOut == .tag || event.scored.isEmpty else { throw ManagerMatchError.invalidRecord }
            guard after.isEmpty else { throw ManagerMatchError.invalidRecord }
        } else if !wins {
            guard Set(after) == participants.subtracting(retired).subtracting(scored) else { throw ManagerMatchError.invalidRecord }
        }
        switch event.outcome {
        case .walk:
            let expected = Self.walk(bases, batter: event.batterID)
            guard event.outsAdded == 0, event.basesAfter == expected.bases, event.scored == expected.scored,
                  event.rbi == event.scored.count, event.fielderID == nil else { throw ManagerMatchError.invalidRecord }
        case .strikeout:
            guard event.retired == [event.batterID], event.scored.isEmpty, event.rbi == 0, event.fielderID == nil,
                  event.basesAfter == (outs == 2 ? [nil, nil, nil] : bases),
                  event.thirdOut == (outs == 2 ? .strikeout : .none) else { throw ManagerMatchError.invalidRecord }
        case .homeRun:
            guard event.tactics?.attack != .bunt, event.outsAdded == 0, after.isEmpty,
                  event.scored == bases.reversed().compactMap({ $0 }) + [event.batterID],
                  event.rbi == event.scored.count, event.fielderID == nil else { throw ManagerMatchError.invalidRecord }
        default:
            guard event.fielderID != nil else { throw ManagerMatchError.invalidRecord }
            if event.outcome.hitBases > 0 {
                guard (1...3).contains(event.batterSafeBase), event.outcome.hitBases <= event.batterSafeBase else {
                    throw ManagerMatchError.invalidRecord
                }
                if !wins, let base = event.basesAfter.firstIndex(where: { $0 == event.batterID }) {
                    guard base + 1 == event.batterSafeBase else { throw ManagerMatchError.invalidRecord }
                }
            }
            if event.outcome == .groundOut || event.outcome == .flyOut || event.outcome == .sacrificeFly {
                guard retired.contains(event.batterID) else { throw ManagerMatchError.invalidRecord }
            }
            if event.outcome == .sacrificeFly {
                guard !event.scored.isEmpty, outs < 2 else { throw ManagerMatchError.invalidRecord }
            }
            if event.outcome == .sacrificeBunt {
                let advanced = !event.scored.isEmpty || bases.enumerated().contains { index, id in
                    guard let id, let afterIndex = event.basesAfter.firstIndex(of: id) else { return false }
                    return afterIndex > index
                }
                guard event.tactics?.attack == .bunt, outs < 2, retired == [event.batterID], advanced else {
                    throw ManagerMatchError.invalidRecord
                }
            }
            if wins { guard event.scored.count == awayScore - homeScore + 1, after.isEmpty else { throw ManagerMatchError.invalidRecord } }
        }
        if half.isMultiple(of: 2) { awayScore += event.scored.count; awayOrder = (awayOrder + 1) % 9 }
        else { homeScore += event.scored.count; homeOrder = (homeOrder + 1) % 9 }
        inningRuns[half] = (inningRuns[half] ?? 0) + event.scored.count
        bases = event.basesAfter; outs += event.outsAdded; rngState = event.rngAfter; events.append(event)
        if outs == 3 {
            half += 1; outs = 0; bases = [nil, nil, nil]
            complete = MatchExtraInnings.finished(half: half, home: homeScore, away: awayScore,
                                                 maximum: rules.maximumInnings * 2, endedHalf: true)
            if !complete { inningRuns[half] = 0 }
        } else {
            complete = MatchExtraInnings.finished(half: half, home: homeScore, away: awayScore,
                                                 maximum: rules.maximumInnings * 2)
        }
        if complete { bases = [nil, nil, nil] }
    }

    func battingStats(for id: UUID) -> MatchBattingCounts {
        var counts = MatchBattingCounts()
        counts.runs = events.reduce(0) { $0 + $1.scored.filter { $0 == id }.count }
        for event in events where event.batterID == id {
            counts.plateAppearances += 1; counts.rbi += event.rbi
            if event.outcome == .walk { counts.walks += 1; continue }
            if event.outcome == .sacrificeFly { counts.sacrificeFlies += 1; continue }
            if event.outcome == .sacrificeBunt { counts.sacrificeBunts = (counts.sacrificeBunts ?? 0) + 1; continue }
            counts.atBats += 1
            switch event.outcome {
            case .single: counts.singles += 1
            case .double: counts.doubles += 1
            case .triple: counts.triples += 1
            case .homeRun: counts.homeRuns += 1
            case .strikeout: counts.strikeouts += 1
            case .fieldersChoice: counts.fieldersChoices += 1
            default: break
            }
        }
        return counts
    }

    func pitchingStats(for id: UUID) -> MatchPitchingCounts {
        var counts = MatchPitchingCounts()
        for event in events where event.pitcherID == id {
            counts.pitches += event.pitchCount; counts.battersFaced += 1; counts.outs += event.outsAdded
            counts.runsAllowed += event.scored.count
            if event.outcome.hitBases > 0 { counts.hits += 1 }
            if event.outcome == .homeRun { counts.homeRuns += 1 }
            if event.outcome == .walk { counts.walks += 1 }
            if event.outcome == .strikeout { counts.strikeouts += 1 }
        }
        return counts
    }
}

enum ManagerMatchError: LocalizedError {
    case invalidRecord, pitchLimit, plateAppearanceLimit
    var errorDescription: String? {
        switch self {
        case .invalidRecord: "감독 경기 자료를 확인할 수 없습니다. 기존 진행은 변경하지 않았습니다."
        case .pitchLimit: "한 타석의 안전 투구 한도를 넘었습니다. 기존 진행은 변경하지 않았습니다."
        case .plateAppearanceLimit: "경기 진행의 안전 타석 한도를 넘었습니다. 기존 진행은 변경하지 않았습니다."
        }
    }
}
