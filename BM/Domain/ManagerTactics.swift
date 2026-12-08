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

enum ManagerAttackOrder: String, Codable, CaseIterable {
    case player, aggressive, sacrificeFly, bunt

    var label: String {
        switch self {
        case .player: "선수 판단"
        case .aggressive: "강공"
        case .sacrificeFly: "희생플라이 노림"
        case .bunt: "희생 번트"
        }
    }

    var guidance: String {
        switch self {
        case .player: "별도 작전 없이 타격 성향을 사용합니다."
        case .aggressive: "다음 한 타석에서 더 적극적으로 스윙해 강한 타구를 노립니다."
        case .sacrificeFly: "2아웃 전 3루 주자가 있을 때 뜬공과 태그업을 노립니다."
        case .bunt: "2아웃 전 주자가 있을 때 번트로 진루를 노립니다."
        }
    }

    func allowed(outs: Int, bases: [UUID?]) -> Bool {
        switch self {
        case .player, .aggressive: true
        case .sacrificeFly: outs < 2 && bases[2] != nil
        case .bunt: outs < 2 && bases.contains { $0 != nil }
        }
    }
}

enum ManagerDefensiveAlignment: String, Codable, CaseIterable {
    case standard, left, right, deep, infieldIn, buntGuard

    var label: String {
        switch self {
        case .standard: "기본 수비"
        case .left: "좌측 시프트"
        case .right: "우측 시프트"
        case .deep: "외야 후퇴"
        case .infieldIn: "내야 전진"
        case .buntGuard: "번트 대비"
        }
    }

    var guidance: String {
        switch self {
        case .standard: "기본 위치에서 수비합니다."
        case .left: "3루 쪽을 보강합니다. 1·2루 사이는 넓어집니다."
        case .right: "1루 쪽을 보강합니다. 3루·유격 사이는 넓어집니다."
        case .deep: "장타 대비로 외야 세 명이 후퇴합니다. 짧은 타구 앞 공간은 넓어집니다."
        case .infieldIn: "내야 네 명이 홈 쪽으로 전진합니다."
        case .buntGuard: "1·3루수가 전진해 짧은 번트를 대비합니다."
        }
    }

    var positions: [FieldPoint] {
        if self == .standard { return DetailedFieldRules.positions }
        return DetailedFieldRules.positions.enumerated().map { index, point in
            let corner = index == 2 || index == 4
            switch self {
            case .left, .right:
                guard (2...5).contains(index) else { return point }
                return FieldPoint(x: point.x + (corner ? 2 : 7) * (self == .left ? -1 : 1), y: point.y)
            case .deep where index >= 6: return FieldPoint(x: point.x, y: point.y + 14)
            case .infieldIn where (2...5).contains(index): return FieldPoint(x: point.x * 0.75, y: point.y - 8)
            case .buntGuard where corner: return FieldPoint(x: point.x * 0.75, y: point.y - 13)
            default: return point
            }
        }
    }
}

struct ManagerTacticsPlan: Codable, Equatable {
    var batting: ManagerBattingTactic
    var pitching: ManagerPitchingTactic
    // Optional storage keeps legacy plan bytes and equality unchanged.
    var defense: ManagerDefensiveAlignment? = nil
    var preferredAttack: ManagerAttackOrder? = nil
    var alignment: ManagerDefensiveAlignment { defense ?? .standard }
    var recommendation: ManagerAttackOrder { preferredAttack ?? .player }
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
    var defense: ManagerDefensiveAlignment? = nil
    var attack: ManagerAttackOrder? = nil
    var instruction: ManagerTacticsChange {
        ManagerTacticsChange(eventCount: expectedEventCount, commandID: id, batting: batting,
                             pitching: pitching, defense: defense, attack: attack)
    }
}

/// The boundary is the next PA index, including multiple saved edits before that PA starts.
struct ManagerTacticsChange: Codable, Equatable {
    let eventCount: Int
    let commandID: UUID
    let batting: ManagerBattingTactic
    let pitching: ManagerPitchingTactic

    var defense: ManagerDefensiveAlignment? = nil
    var attack: ManagerAttackOrder? = nil
}

struct ManagerMatchTactics: Codable, Equatable {
    var version = 1
    let managedTeamID: String?
    var changes: [ManagerTacticsChange] = []
    /// Non-nil only in newly started, manually managed fixtures. Older games keep their original rules.
    var openingPlan: ManagerTacticsPlan? = nil
    var openingSetupID: UUID? = nil

    func preservesPrefix(of earlier: Self) -> Bool {
        version == earlier.version && managedTeamID == earlier.managedTeamID
            && openingPlan == earlier.openingPlan && openingSetupID == earlier.openingSetupID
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
    var defense: ManagerDefensiveAlignment? = nil
    var attack: ManagerAttackOrder? = nil
}

struct ManagerSaveTacticsSetup: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let fixtureID: UUID?
    /// Nil with a fixture cancels the override and restores the team default.
    let plan: ManagerTacticsPlan?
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
        var plan = tactics?.openingPlan ?? .balanced
        if let change = tactics?.changes.last {
            plan.batting = change.batting
            plan.pitching = change.pitching
        }
        if let defense = tactics?.changes.last(where: { $0.defense != nil })?.defense {
            plan.defense = defense
        }
        return plan
    }

    var queuedAttack: ManagerAttackOrder? {
        guard let change = tactics?.changes.last(where: { $0.eventCount == events.count && $0.attack != nil }) else { return nil }
        return change.attack == .player ? nil : change.attack
    }

    func mayQueue(_ attack: ManagerAttackOrder) -> Bool {
        attack == .player || (tactics?.openingPlan != nil && battingTeam.teamID == tactics?.managedTeamID
            && attack.allowed(outs: outs, bases: bases))
    }

    var activeTactics: ManagerEventTactics? {
        guard rules.tacticsVersion == 1, let tactics, tactics.version == 1 else { return nil }
        return ManagerEventTactics(battingTeamID: battingTeam.teamID, pitchingTeamID: defendingTeam.teamID,
            batting: currentTactics(for: battingTeam.teamID).batting,
            pitching: currentTactics(for: defendingTeam.teamID).pitching,
            defense: currentTactics(for: defendingTeam.teamID).defense, attack: queuedAttack)
    }

    func changesTactics(_ change: ManagerTacticsChange, for owner: String) -> Bool {
        let current = currentTactics(for: owner)
        let attack = change.attack == .player ? nil : change.attack
        return change.batting != current.batting || change.pitching != current.pitching
            || change.defense.map { $0 != current.alignment } == true
            || (change.attack != nil && attack != queuedAttack)
    }

    mutating func recordTacticsChange(_ change: ManagerTacticsChange) throws {
        guard [4, 5].contains(rules.version), rules.tacticsVersion == 1, !complete,
              var state = tactics, state.version == 1, let owner = state.managedTeamID, team(owner) != nil,
              change.eventCount == events.count,
              state.changes.last.map({ $0.eventCount <= change.eventCount }) ?? true,
              !state.changes.contains(where: { $0.commandID == change.commandID }),
              state.openingPlan != nil || (change.defense == nil && change.attack == nil),
              change.attack.map({ mayQueue($0) }) ?? true,
              changesTactics(change, for: owner) else { throw ManagerMatchError.invalidRecord }
        state.changes.append(change); tactics = state
    }
}
