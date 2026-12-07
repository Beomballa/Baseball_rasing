import Foundation

enum ManagerPitchingTactic: String, Codable, CaseIterable {
    case balanced, attack, lure

    var label: String {
        switch self { case .balanced: "균형"; case .attack: "승부"; case .lure: "유인" }
    }

    var zoneAdjustment: Double {
        switch self { case .balanced: 0; case .attack: 0.025; case .lure: -0.025 }
    }
}

enum ManagerBattingTactic: String, Codable, CaseIterable {
    case balanced, contact, power

    var label: String {
        switch self { case .balanced: "균형"; case .contact: "정교형"; case .power: "장타형" }
    }
}

struct ManagerTacticsPlan: Codable, Equatable {
    let batting: ManagerBattingTactic
    let pitching: ManagerPitchingTactic
    static var balanced: Self { Self(batting: .balanced, pitching: .balanced) }
}

struct ManagerSetTacticsCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let fixtureID: UUID
    let expectedEventCount: Int
    let batting: ManagerBattingTactic
    let pitching: ManagerPitchingTactic
}

/// The boundary is the next PA index, including multiple saved edits before that PA starts.
struct ManagerTacticsChange: Codable, Equatable {
    let eventCount: Int
    let commandID: UUID
    let batting: ManagerBattingTactic
    let pitching: ManagerPitchingTactic

    var plan: ManagerTacticsPlan { ManagerTacticsPlan(batting: batting, pitching: pitching) }
}

struct ManagerMatchTactics: Codable, Equatable {
    var version = 1
    let managedTeamID: String?
    var changes: [ManagerTacticsChange] = []

    func preservesPrefix(of earlier: Self) -> Bool {
        version == earlier.version && managedTeamID == earlier.managedTeamID
            && Array(changes.prefix(earlier.changes.count)) == earlier.changes
    }
}

/// Actual PA profiles are separate from the manager's pending plan for a later PA.
struct ManagerEventTactics: Codable, Equatable {
    var version = 1
    let battingTeamID: String
    let pitchingTeamID: String
    let batting: ManagerBattingTactic
    let pitching: ManagerPitchingTactic
}

enum ManagerTacticsRules {
    /// Fatigue is already applied by the match engine; exchange only available temporary ability.
    static func effectiveBatter(_ player: ManagerWorldPlayer, using tactic: ManagerBattingTactic) -> ManagerWorldPlayer {
        guard tactic != .balanced else { return player }
        var result = player
        let contact = player.abilities.contact, power = player.abilities.power
        switch tactic {
        case .balanced: return player
        case .contact:
            let exchange = max(0, min(10, min(100 - contact, power)))
            result.abilities.contact += exchange; result.abilities.power -= exchange
        case .power:
            let exchange = max(0, min(10, min(contact, 100 - power)))
            result.abilities.contact -= exchange; result.abilities.power += exchange
        }
        return result
    }
}

extension ManagerMatchGame {
    func currentTactics(for teamID: String) -> ManagerTacticsPlan {
        guard tactics?.managedTeamID == teamID else { return .balanced }
        return tactics?.changes.last?.plan ?? .balanced
    }

    var activeTactics: ManagerEventTactics? {
        guard rules.tacticsVersion == 1, let tactics, tactics.version == 1 else { return nil }
        return ManagerEventTactics(battingTeamID: battingTeam.teamID, pitchingTeamID: defendingTeam.teamID,
            batting: currentTactics(for: battingTeam.teamID).batting,
            pitching: currentTactics(for: defendingTeam.teamID).pitching)
    }

    mutating func recordTacticsChange(_ change: ManagerTacticsChange) throws {
        guard [4, 5].contains(rules.version), rules.tacticsVersion == 1, !complete,
              var state = tactics, state.version == 1, let owner = state.managedTeamID, team(owner) != nil,
              change.eventCount == events.count,
              state.changes.last.map({ $0.eventCount <= change.eventCount }) ?? true,
              !state.changes.contains(where: { $0.commandID == change.commandID }),
              currentTactics(for: owner) != change.plan else { throw ManagerMatchError.invalidRecord }
        state.changes.append(change); tactics = state
    }
}
