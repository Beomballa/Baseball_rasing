import Foundation

enum ManagerFieldSubstitutionTarget: Codable, Hashable, Identifiable {
    /// The base is one-based. Invalid decoded values are rejected at the match boundary.
    case runner(base: Int)
    case defense(FieldPosition)

    var id: String {
        switch self { case .runner(let base): "base-\(base)"; case .defense(let position): position.rawValue }
    }
    var label: String {
        switch self { case .runner(let base): "\(base)루"; case .defense(let position): position.label }
    }
    var title: String {
        switch self { case .runner: "대주자"; case .defense: "수비 교체" }
    }
}

struct ManagerFieldSubstitutionSlot: Equatable {
    let orderIndex: Int
    let player: ManagerWorldPlayer
    let position: String
    let responsiblePitcherID: UUID?
}

struct ManagerChangeBatterCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let fixtureID: UUID
    let expectedEventCount: Int
    let expectedOrderIndex: Int
    let outgoingBatterID: UUID
    let incomingBatterID: UUID
    var target: ManagerFieldSubstitutionTarget? = nil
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
    var target: ManagerFieldSubstitutionTarget? = nil
    var half: Int? = nil
    var responsiblePitcherID: UUID? = nil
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
            battingSides: initial.battingSides, registrationVersion: initial.registrationVersion)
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
        guard [5, 6].contains(rules.version), rules.battingChangeVersion == 1, let state = battingChanges, state.version == 1,
              state.managedTeamID == teamID, battingTeam.teamID == teamID,
              let outgoing = nextBatterID, !bases.contains(outgoing) else { return false }
        return !availablePinchHitters(teamID: teamID).isEmpty
    }

    var supportsFieldSubstitutions: Bool { rules.version == 6 && rules.battingChangeVersion == 1 }

    func isFieldSubstitutionWindow(_ target: ManagerFieldSubstitutionTarget, teamID: String) -> Bool {
        guard supportsFieldSubstitutions, !complete, battingChanges?.managedTeamID == teamID else { return false }
        switch target {
        case .runner(let base):
            return (1...3).contains(base) && battingTeam.teamID == teamID
        case .defense:
            return defendingTeam.teamID == teamID && outs == 0 && bases.allSatisfy { $0 == nil }
                && events.last?.half != half
        }
    }

    func fieldSubstitutionSlot(_ target: ManagerFieldSubstitutionTarget, teamID: String) -> ManagerFieldSubstitutionSlot? {
        guard isFieldSubstitutionWindow(target, teamID: teamID), let team = effectiveTeam(teamID: teamID) else { return nil }
        let outgoing: UUID?, position: String, responsible: UUID?
        switch target {
        case .runner(let base):
            guard let id = bases[base - 1], let pitcher = runnerOriginPitcher(id) else { return nil }
            outgoing = id
            position = team.lineup.defense.first { $0.value == id }?.key ?? "DH"
            responsible = pitcher
        case .defense(let slot):
            position = slot.rawValue; outgoing = team.lineup.defense[position]; responsible = nil
        }
        guard let outgoing, let player = team.player(outgoing),
              let order = team.lineup.battingOrder.firstIndex(of: outgoing) else { return nil }
        return ManagerFieldSubstitutionSlot(orderIndex: order, player: player, position: position,
                                            responsiblePitcherID: responsible)
    }

    /// Follow the original reach in this half or the responsibility retained in a prior replacement.
    func runnerOriginPitcher(_ runner: UUID) -> UUID? {
        for event in events.reversed() {
            guard event.half == half else { break }
            if event.batterID == runner, event.basesAfter.contains(runner) { return event.pitcherID }
        }
        return battingChanges?.changes.last { $0.half == half && $0.incomingID == runner }?.responsiblePitcherID
    }

    func availableFieldSubstitutes(_ target: ManagerFieldSubstitutionTarget, teamID: String) -> [ManagerWorldPlayer] {
        guard let slot = fieldSubstitutionSlot(target, teamID: teamID),
              let team = effectiveTeam(teamID: teamID) else { return [] }
        let active = Set(team.lineup.battingOrder), removed = removedBatterIDs(teamID: teamID)
        return team.players.filter {
            $0.role == .batter && !active.contains($0.id) && !removed.contains($0.id)
                && !bases.contains($0.id) && (slot.position == "DH" || $0.position == slot.position)
        }.sorted { left, right in
            let primary: (ManagerWorldPlayer) -> Double
            let secondary: (ManagerWorldPlayer) -> Double
            switch target {
            case .runner: primary = { $0.abilities.speed }; secondary = { $0.abilities.contact }
            case .defense: primary = { $0.abilities.defense }; secondary = { $0.abilities.arm }
            }
            if primary(left) != primary(right) { return primary(left) > primary(right) }
            if left.fatigue != right.fatigue { return left.fatigue < right.fatigue }
            if secondary(left) != secondary(right) { return secondary(left) > secondary(right) }
            return left.id.uuidString < right.id.uuidString
        }
    }

    mutating func recordBattingChange(_ change: ManagerBattingChange) throws {
        guard var state = battingChanges, change.eventCount == events.count,
              state.changes.last.map({ $0.eventCount <= change.eventCount }) ?? true,
              !state.changes.contains(where: { $0.commandID == change.commandID }) else { throw ManagerMatchError.invalidRecord }
        if let target = change.target {
            guard let slot = fieldSubstitutionSlot(target, teamID: change.teamID),
                  change.half == half, change.orderIndex == slot.orderIndex,
                  change.outgoingID == slot.player.id, change.position == slot.position,
                  change.responsiblePitcherID == slot.responsiblePitcherID,
                  availableFieldSubstitutes(target, teamID: change.teamID).contains(where: { $0.id == change.incomingID }) else {
                throw ManagerMatchError.invalidRecord
            }
            if case .runner(let base) = target { bases[base - 1] = change.incomingID }
        } else {
            guard change.half == nil, change.responsiblePitcherID == nil, canChangeBatter(teamID: change.teamID),
                  change.orderIndex == nextOrder, change.outgoingID == nextBatterID,
                  change.position == pinchHitPosition(teamID: change.teamID),
                  availablePinchHitters(teamID: change.teamID).contains(where: { $0.id == change.incomingID }) else {
                throw ManagerMatchError.invalidRecord
            }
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
            if battingID == teamID {
                appeared.insert(event.batterID)
                if supportsFieldSubstitutions { appeared.formUnion(event.basesBefore.compactMap { $0 }) }
            } else {
                appeared.formUnion(effectiveLineup(for: initial, throughEventCount: event.number).defense.values)
            }
        }
        return appeared
    }
}
