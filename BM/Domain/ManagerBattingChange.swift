import Foundation

struct ManagerChangeBatterCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let fixtureID: UUID
    let expectedEventCount: Int
    let expectedOrderIndex: Int
    let outgoingBatterID: UUID
    let incomingBatterID: UUID
}

/// Initial teams stay immutable; this boundary replaces one effective batting-order slot.
struct ManagerBattingChange: Codable, Equatable {
    let eventCount: Int
    let commandID: UUID
    let teamID: String
    let orderIndex: Int
    let outgoingID: UUID
    let incomingID: UUID
    let position: String
}

struct ManagerMatchBattingChanges: Codable, Equatable {
    var version = 1
    let managedTeamID: String?
    var changes: [ManagerBattingChange] = []

    func preservesPrefix(of earlier: Self) -> Bool {
        version == earlier.version && managedTeamID == earlier.managedTeamID
            && Array(changes.prefix(earlier.changes.count)) == earlier.changes
    }
}

extension ManagerMatchGame {
    func effectiveLineup(for team: ManagerMatchTeam, throughEventCount boundary: Int? = nil) -> ManagerLineup {
        var lineup = self.team(team.teamID)?.lineup ?? team.lineup
        let count = boundary ?? events.count
        for change in battingChanges?.changes ?? [] where change.teamID == team.teamID && change.eventCount <= count {
            guard lineup.battingOrder.indices.contains(change.orderIndex) else { continue }
            lineup.battingOrder[change.orderIndex] = change.incomingID
            if change.position != "DH" { lineup.defense[change.position] = change.incomingID }
        }
        return lineup
    }

    func effectiveTeam(teamID: String, atEventCount: Int? = nil) -> ManagerMatchTeam? {
        guard let initial = team(teamID) else { return nil }
        return ManagerMatchTeam(teamID: initial.teamID, players: initial.players,
            lineup: effectiveLineup(for: initial, throughEventCount: atEventCount), starterID: initial.starterID,
            battingSides: initial.battingSides)
    }

    var nextBatterID: UUID? {
        guard !complete, battingTeam.lineup.battingOrder.indices.contains(nextOrder) else { return nil }
        return battingTeam.lineup.battingOrder[nextOrder]
    }

    func pinchHitPosition(teamID: String) -> String? {
        guard battingTeam.teamID == teamID, let outgoing = nextBatterID else { return nil }
        return battingTeam.lineup.defense.first(where: { $0.value == outgoing })?.key ?? "DH"
    }

    func removedBatterIDs(teamID: String) -> Set<UUID> {
        Set((battingChanges?.changes ?? []).filter { $0.teamID == teamID }.map(\.outgoingID))
    }

    func availablePinchHitters(teamID: String) -> [ManagerWorldPlayer] {
        guard rules.battingChangeVersion == 1, let state = battingChanges, state.managedTeamID == teamID,
              !complete, battingTeam.teamID == teamID, let position = pinchHitPosition(teamID: teamID) else { return [] }
        let active = Set(battingTeam.lineup.battingOrder), removed = removedBatterIDs(teamID: teamID)
        return battingTeam.players.filter {
            $0.role == .batter && !active.contains($0.id) && !removed.contains($0.id)
                && !bases.contains($0.id) && (position == "DH" || $0.position == position)
        }
    }

    func canChangeBatter(teamID: String) -> Bool {
        guard rules.version == 5, rules.battingChangeVersion == 1, let state = battingChanges, state.version == 1,
              state.managedTeamID == teamID, battingTeam.teamID == teamID,
              let outgoing = nextBatterID, !bases.contains(outgoing) else { return false }
        return !availablePinchHitters(teamID: teamID).isEmpty
    }

    mutating func recordBattingChange(_ change: ManagerBattingChange) throws {
        guard var state = battingChanges, canChangeBatter(teamID: change.teamID),
              change.eventCount == events.count, change.orderIndex == nextOrder,
              change.outgoingID == nextBatterID, change.position == pinchHitPosition(teamID: change.teamID),
              availablePinchHitters(teamID: change.teamID).contains(where: { $0.id == change.incomingID }),
              state.changes.last.map({ $0.eventCount <= change.eventCount }) ?? true,
              !state.changes.contains(where: { $0.commandID == change.commandID }) else {
            throw ManagerMatchError.invalidRecord
        }
        state.changes.append(change); battingChanges = state
    }

    /// Presence requires an actual batting PA or a defensive PA in the effective eight-player field.
    /// Legacy games retain their previous appearance interpretation.
    func appearedBatterIDs(teamID: String) -> Set<UUID>? {
        guard rules.battingChangeVersion == 1, battingChanges != nil, let initial = team(teamID) else { return nil }
        var appeared = Set<UUID>()
        for event in events {
            let battingID = event.half.isMultiple(of: 2) ? away.teamID : home.teamID
            if battingID == teamID { appeared.insert(event.batterID) }
            else {
                appeared.formUnion(effectiveLineup(for: initial, throughEventCount: event.number).defense.values)
            }
        }
        return appeared
    }
}
