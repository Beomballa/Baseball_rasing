import Foundation

enum ManagerPitcherChangeSource: String, Codable { case manual, ai }
enum ManagerPitcherChangeReason: String, Codable { case manual, workload }

/// The starter and five-person rotation stay in the immutable team snapshot.
struct ManagerPitcherChange: Codable, Equatable {
    let eventCount: Int
    let half: Int
    let teamID: String
    let outgoingID: UUID
    let incomingID: UUID
    let source: ManagerPitcherChangeSource
    let reason: ManagerPitcherChangeReason
}

struct ManagerMatchPitching: Codable, Equatable {
    var version = 1
    let managedTeamID: String?
    var changes: [ManagerPitcherChange] = []

    func preservesPrefix(of earlier: ManagerMatchPitching) -> Bool {
        version == earlier.version && managedTeamID == earlier.managedTeamID
            && Array(changes.prefix(earlier.changes.count)) == earlier.changes
    }
}

extension ManagerMatchGame {
    func currentPitcherID(for team: ManagerMatchTeam) -> UUID {
        pitching?.changes.last(where: { $0.teamID == team.teamID })?.incomingID ?? team.starterID
    }

    func usedPitcherIDs(teamID: String) -> Set<UUID> {
        guard let team = team(teamID) else { return [] }
        return Set([team.starterID] + (pitching?.changes.filter { $0.teamID == teamID }.map(\.incomingID) ?? []))
    }

    func availableRelievers(teamID: String) -> [ManagerWorldPlayer] {
        guard let team = team(teamID) else { return [] }
        let used = usedPitcherIDs(teamID: teamID), rotation = Set(team.lineup.rotation)
        return team.players.filter { $0.role == .pitcher && !rotation.contains($0.id) && !used.contains($0.id) }
    }

    /// A half-inning boundary contains no inherited runners. Neither team can change mid-PA or mid-half.
    func canChangePitcher(teamID: String) -> Bool {
        guard rules.pitchingVersion == 1, let pitching, !complete,
              defendingTeam.teamID == teamID, outs == 0, bases.allSatisfy({ $0 == nil }),
              events.last?.half != half,
              !pitching.changes.contains(where: { $0.half == half }),
              events.contains(where: { $0.pitcherID == currentPitcherID(for: defendingTeam) }) else { return false }
        return !availableRelievers(teamID: teamID).isEmpty
    }

    func team(_ teamID: String) -> ManagerMatchTeam? {
        if home.teamID == teamID { return home }
        if away.teamID == teamID { return away }
        return nil
    }

    @MainActor mutating func recordPitcherChange(_ change: ManagerPitcherChange) throws {
        guard var state = pitching, canChangePitcher(teamID: change.teamID),
              change.eventCount == events.count, change.half == half,
              change.outgoingID == currentPitcherID(for: defendingTeam),
              availableRelievers(teamID: change.teamID).contains(where: { $0.id == change.incomingID }),
              state.changes.last.map({ $0.eventCount < change.eventCount }) ?? true else {
            throw ManagerMatchError.invalidRecord
        }
        switch change.source {
        case .manual:
            guard state.managedTeamID == change.teamID, change.reason == .manual else {
                throw ManagerMatchError.invalidRecord
            }
        case .ai:
            guard state.managedTeamID != change.teamID, change.reason == .workload,
                  ManagerPitchingRules.automaticCandidate(in: self)?.id == change.incomingID else {
                throw ManagerMatchError.invalidRecord
            }
        }
        state.changes.append(change); pitching = state
    }
}

enum ManagerPitchingRules {
    /// Same unrounded starting fatigue + actual pitch workload used by the match execution calculation.
    static func workload(for player: ManagerWorldPlayer, in game: ManagerMatchGame) -> Double {
        let stats = player.abilities
        let ability = MatchAbilityStats(mental: stats.mental, velocity: stats.velocity, control: stats.control,
            stuff: stats.stuff, stamina: stats.stamina, fatigue: player.fatigue)
        return Double(player.fatigue) + Double(game.pitchingStats(for: player.id).pitches) * ability.pitchCost
    }

    static func automaticCandidate(in game: ManagerMatchGame) -> ManagerWorldPlayer? {
        guard let state = game.pitching, state.managedTeamID != game.defendingTeam.teamID,
              game.canChangePitcher(teamID: game.defendingTeam.teamID),
              let current = game.defendingTeam.player(game.currentPitcherID(for: game.defendingTeam)) else { return nil }
        let burden = workload(for: current, in: game)
        guard burden >= 40 else { return nil }
        return game.availableRelievers(teamID: game.defendingTeam.teamID)
            .filter { Double($0.fatigue) < burden }
            .sorted {
                if $0.fatigue != $1.fatigue { return $0.fatigue < $1.fatigue }
                if $0.abilities.stuff != $1.abilities.stuff { return $0.abilities.stuff > $1.abilities.stuff }
                if $0.abilities.control != $1.abilities.control { return $0.abilities.control > $1.abilities.control }
                return $0.id.uuidString < $1.id.uuidString
            }.first
    }
}
