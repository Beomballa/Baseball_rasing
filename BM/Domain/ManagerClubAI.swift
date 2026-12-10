import Foundation

/// A single approved policy. Other proposed alternatives are not runtime settings.
struct ManagerClubAISettings: Codable, Equatable {
    let version: Int
    let recoveryThreshold: Int
    static let v1 = ManagerClubAISettings(version: 1, recoveryThreshold: 40)

    func validate() throws {
        guard self == .v1 else { throw ManagerClubAIError.unsupportedPolicy }
    }
}

struct ManagerClubAIAdoption: Codable, Equatable {
    var version = 1
    let settings: ManagerClubAISettings
    let adoptedAt: String
    let adoptedRevision: Int
    let commandID: UUID
    let rotations: [String: [UUID]]
}

enum ManagerClubAITrainingReason: String, Codable, Equatable {
    case balanced, recovery
    var label: String { self == .balanced ? "균형 훈련" : "피로 회복" }
}

enum ManagerClubAIStarterReason: String, Codable, Equatable {
    case scheduled, recovered, noRecovered
    var label: String {
        switch self {
        case .scheduled: "예정 선발 유지"
        case .recovered: "회복한 다음 선발"
        case .noRecovered: "회복한 선발 없어 예정 유지"
        }
    }
}

struct ManagerClubAILineupDecision: Codable, Equatable {
    let policyVersion: Int
    let teamID: String
    let scheduledStarterID: UUID
    let starterID: UUID
    let starterReason: ManagerClubAIStarterReason
    let battingValues: [UUID: Double]
}

enum ManagerClubAIError: LocalizedError {
    case unsupportedPolicy, invalidRoster, invalidRotation
    var errorDescription: String? {
        switch self {
        case .unsupportedPolicy: "지원하지 않는 타 구단 운영 기준입니다. 기존 운영 자료는 변경하지 않았습니다."
        case .invalidRoster: "타 구단 선수단을 확인할 수 없습니다. 기존 운영 자료는 보존했습니다."
        case .invalidRotation: "타 구단의 고정 선발진을 확인할 수 없습니다. 임의로 다시 편성하지 않았습니다."
        }
    }
}

@MainActor enum ManagerClubAIRules {
    /// Callers validate persisted settings and fatigue bounds before entering daily settlement.
    static func trainingReason(afterGameFatigue: Int, settings: ManagerClubAISettings) -> ManagerClubAITrainingReason {
        afterGameFatigue >= settings.recoveryThreshold ? .recovery : .balanced
    }

    static func select(roster: [ManagerWorldPlayer], teamID: String, rotation: [UUID],
                       scheduledStarterID: UUID?, settings: ManagerClubAISettings, flexible: Bool = false)
        throws -> (lineup: ManagerLineup, starterID: UUID, decision: ManagerClubAILineupDecision) {
        try settings.validate()
        try validateRoster(roster, teamID: teamID, flexible: flexible)
        let players = Dictionary(uniqueKeysWithValues: roster.map { ($0.id, $0) })
        let rotation: [UUID] = if flexible {
            Array((rotation.filter { players[$0]?.role == .pitcher } + ManagerLineupRules.suggest(roster: roster).rotation.filter { !rotation.contains($0) }).prefix(5))
        } else { rotation }
        guard rotation.count == 5, Set(rotation).count == 5,
              rotation.allSatisfy({ players[$0]?.role == .pitcher }) else { throw ManagerClubAIError.invalidRotation }
        let batters = roster.filter { $0.role == .batter }
        var defense: [String: UUID] = [:]
        for position in FieldPosition.allCases {
            guard let selected = batters.filter({ $0.position == position.rawValue }).sorted(by: defenseBefore).first else {
                throw ManagerClubAIError.invalidRoster
            }
            defense[position.rawValue] = selected.id
        }
        let defenders = Set(defense.values)
        guard defenders.count == 8,
              let dh = batters.filter({ !defenders.contains($0.id) }).sorted(by: battingBefore).first else {
            throw ManagerClubAIError.invalidRoster
        }
        let selectedIDs = defenders.union([dh.id])
        let selectedBatters = batters.filter { selectedIDs.contains($0.id) }.sorted(by: battingBefore)
        let lineup = ManagerLineup(battingOrder: selectedBatters.map(\.id), defense: defense, rotation: rotation)
        guard ManagerLineupRules.issues(lineup, roster: roster).isEmpty else { throw ManagerClubAIError.invalidRoster }
        let scheduled = scheduledStarterID.flatMap { rotation.contains($0) ? $0 : nil } ?? rotation[0]
        guard let scheduledPlayer = players[scheduled], let scheduledIndex = rotation.firstIndex(of: scheduled) else {
            throw ManagerClubAIError.invalidRotation
        }
        var starter = scheduled
        var reason = ManagerClubAIStarterReason.scheduled
        if scheduledPlayer.fatigue > settings.recoveryThreshold {
            reason = .noRecovered
            for offset in 1..<rotation.count {
                let candidate = rotation[(scheduledIndex + offset) % rotation.count]
                guard let player = players[candidate] else { throw ManagerClubAIError.invalidRotation }
                if player.fatigue <= settings.recoveryThreshold {
                    starter = candidate; reason = .recovered; break
                }
            }
        }
        let values = Dictionary(uniqueKeysWithValues: selectedBatters.map { ($0.id, battingValue($0)) })
        let decision = ManagerClubAILineupDecision(policyVersion: settings.version, teamID: teamID,
            scheduledStarterID: scheduled, starterID: starter, starterReason: reason, battingValues: values)
        return (lineup, starter, decision)
    }

    /// Frozen once on explicit adoption. Growth and later fatigue never reselect these five IDs.
    static func initialRotations(in world: ManagerWorld) throws -> [String: [UUID]] {
        let teams = world.rules.teamIDs
        guard teams == ManagerCareerStore.teamIDs, teams.contains(world.controlledClubID),
              world.domesticStartingPlayers.count == 260, Set(world.players.map(\.id)).count == world.players.count,
              Set(world.domesticStartingPlayers.map(\.teamID)) == Set(teams) else { throw ManagerClubAIError.invalidRoster }
        var rotations: [String: [UUID]] = [:]
        for teamID in teams where teamID != world.controlledClubID {
            let roster = world.roster(teamID)
            try validateRoster(roster, teamID: teamID, flexible: world.hasRegistrationChanges(through: world.revision))
            let rotation = ManagerLineupRules.suggest(roster: roster).rotation
            guard rotation.count == 5, Set(rotation).count == 5 else { throw ManagerClubAIError.invalidRotation }
            rotations[teamID] = rotation
        }
        return rotations
    }

    private static func validateRoster(_ roster: [ManagerWorldPlayer], teamID: String, flexible: Bool = false) throws {
        let positions = Set(FieldPosition.allCases.map(\.rawValue))
        let legal = flexible ? ManagerTransferRules.legal(roster)
            : roster.count == 26 && roster.filter({ $0.role == .pitcher }).count == 12 && roster.filter({ $0.role == .batter }).count == 14
        guard ManagerCareerStore.teamIDs.contains(teamID), legal, Set(roster.map(\.id)).count == roster.count,
              Set(roster.map(\.number)).count == roster.count,
              roster.allSatisfy({ $0.teamID == teamID && (1...26).contains($0.number)
                  && !$0.name.isEmpty && $0.name.count <= 12 && (0...100).contains($0.fatigue)
                  && $0.abilities.values.allSatisfy { $0.isFinite && (0...100).contains($0) }
                  && ($0.role == .pitcher ? $0.position == "P" : positions.contains($0.position)) }),
              Set(roster.filter { $0.role == .batter }.map(\.position)).isSuperset(of: positions) else {
            throw ManagerClubAIError.invalidRoster
        }
    }

    private static func defenseBefore(_ left: ManagerWorldPlayer, _ right: ManagerWorldPlayer) -> Bool {
        if left.abilities.defense != right.abilities.defense { return left.abilities.defense > right.abilities.defense }
        if left.fatigue != right.fatigue { return left.fatigue < right.fatigue }
        return left.id.uuidString < right.id.uuidString
    }

    private static func battingValue(_ player: ManagerWorldPlayer) -> Double {
        player.abilities.contact * ManagerTrainingRules.fatigueFactor(Double(player.fatigue))
    }

    private static func battingBefore(_ left: ManagerWorldPlayer, _ right: ManagerWorldPlayer) -> Bool {
        let leftValue = battingValue(left), rightValue = battingValue(right)
        if leftValue != rightValue { return leftValue > rightValue }
        if left.fatigue != right.fatigue { return left.fatigue < right.fatigue }
        return left.id.uuidString < right.id.uuidString
    }
}
