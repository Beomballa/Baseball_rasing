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

struct ManagerFielderPlacement: Codable, Equatable {
    let position: FieldPosition
    let point: FieldPoint
}

/// Coordinates are in the same field space as batted balls, not screen pixels.
struct ManagerFielderTerritory {
    let horizontal: ClosedRange<Double>
    let depth: ClosedRange<Double>
    var lateralOnly = false
    var foulLineLimited = false

    static func forPosition(_ position: FieldPosition) -> Self? {
        switch position {
        case .catcher: nil
        case .first: Self(horizontal: 12...24, depth: 14...26, foulLineLimited: true)
        case .third: Self(horizontal: -24 ... -12, depth: 14...26, foulLineLimited: true)
        case .second: Self(horizontal: 2...17, depth: 27...35, lateralOnly: true)
        case .shortstop: Self(horizontal: -17 ... -2, depth: 27...35, lateralOnly: true)
        case .left: Self(horizontal: -42 ... -18, depth: 53...76)
        case .center: Self(horizontal: -16...16, depth: 60...90)
        case .right: Self(horizontal: 18...42, depth: 53...76)
        }
    }

    func clamped(_ target: FieldPoint, from start: FieldPoint) -> FieldPoint? {
        guard target.x.isFinite, target.y.isFinite, start.y.isFinite else { return nil }
        let y = lateralOnly ? (start.y < depth.upperBound ? depth.lowerBound : depth.upperBound)
            : min(depth.upperBound, max(depth.lowerBound, target.y.rounded()))
        let left = foulLineLimited ? max(horizontal.lowerBound, -y) : horizontal.lowerBound
        let right = foulLineLimited ? min(horizontal.upperBound, y) : horizontal.upperBound
        return FieldPoint(x: min(right, max(left, target.x.rounded())), y: y)
    }

    func contains(_ point: FieldPoint) -> Bool { clamped(point, from: point) == point }

    /// Preview the legal lane at the current depth for a lateral-only position.
    func outline(from start: FieldPoint) -> [FieldPoint] {
        let shallow = lateralOnly ? start.y - 1 : depth.lowerBound
        let deep = lateralOnly ? start.y + 1 : depth.upperBound
        let left = horizontal.lowerBound, right = horizontal.upperBound
        if foulLineLimited {
            return [FieldPoint(x: max(left, -shallow), y: shallow), FieldPoint(x: min(right, shallow), y: shallow),
                    FieldPoint(x: right, y: max(shallow, abs(right))), FieldPoint(x: right, y: deep),
                    FieldPoint(x: left, y: deep), FieldPoint(x: left, y: max(shallow, abs(left)))]
        }
        return [FieldPoint(x: left, y: shallow), FieldPoint(x: right, y: shallow),
                FieldPoint(x: right, y: deep), FieldPoint(x: left, y: deep)]
    }
}

struct ManagerTacticsPlan: Codable, Equatable {
    var batting: ManagerBattingTactic
    var pitching: ManagerPitchingTactic
    // Optional storage keeps legacy plan bytes and equality unchanged.
    var defense: ManagerDefensiveAlignment? = nil
    var preferredAttack: ManagerAttackOrder? = nil
    var fieldingPlacements: [ManagerFielderPlacement]? = nil
    var alignment: ManagerDefensiveAlignment { defense ?? .standard }
    var recommendation: ManagerAttackOrder { preferredAttack ?? .player }
    static var balanced: Self { Self(batting: .balanced, pitching: .balanced) }

    var hasValidFieldingPlacements: Bool {
        guard let fieldingPlacements else { return true }
        return !fieldingPlacements.isEmpty && Set(fieldingPlacements.map(\.position)).count == fieldingPlacements.count
            && fieldingPlacements.allSatisfy { ManagerFielderTerritory.forPosition($0.position)?.contains($0.point) == true }
    }

    func fieldingPoint(_ position: FieldPosition) -> FieldPoint? {
        guard let index = DetailedFieldRules.names.firstIndex(of: position.rawValue) else { return nil }
        return fieldingPlacements?.first(where: { $0.position == position })?.point ?? alignment.positions[index]
    }

    mutating func setFieldingPoint(_ point: FieldPoint?, for position: FieldPosition) {
        var placements = (fieldingPlacements ?? []).filter { $0.position != position }
        if let point, ManagerFielderTerritory.forPosition(position)?.contains(point) == true {
            placements.append(ManagerFielderPlacement(position: position, point: point))
        }
        fieldingPlacements = placements.isEmpty ? nil : placements.sorted { $0.position.rawValue < $1.position.rawValue }
    }

    static func resolveFielding(alignment: ManagerDefensiveAlignment, placements: [ManagerFielderPlacement]?,
                                individual: ManagerFielderPositionOrder?) -> [FieldPoint] {
        var positions = alignment.positions
        for item in placements ?? [] {
            if let index = DetailedFieldRules.names.firstIndex(of: item.position.rawValue) {
                positions[index] = item.point
            }
        }
        if let individual, !individual.clearsOrder, let index = individual.index {
            positions[index] = individual.location ?? individual.alignment.positions[index]
        }
        return positions
    }
}

enum ManagerTacticsPresetSlot: Int, Codable, CaseIterable, Identifiable {
    case one = 1, two, three
    var id: Int { rawValue }
    var label: String { "프리셋 \(rawValue)" }
}

enum ManagerTacticsSetupAction: Codable, Equatable {
    case savePreset(ManagerTacticsPresetSlot)
    case defaultPreset(ManagerTacticsPresetSlot)
    case useCustom
}

/// An optional exact coordinate overrides the named alignment for this player only.
struct ManagerFielderPositionOrder: Codable, Equatable {
    let playerID: UUID
    let position: FieldPosition
    let alignment: ManagerDefensiveAlignment
    var location: FieldPoint? = nil

    var clearsOrder: Bool { alignment == .standard && location == nil }
    var label: String { location == nil ? alignment.label : "직접 배치" }
    var index: Int? { DetailedFieldRules.names.firstIndex(of: position.rawValue) }

    static func choices(for position: FieldPosition) -> [ManagerDefensiveAlignment] {
        guard let index = DetailedFieldRules.names.firstIndex(of: position.rawValue) else { return [] }
        return ManagerDefensiveAlignment.allCases.filter {
            $0 != .standard && $0.positions[index] != ManagerDefensiveAlignment.standard.positions[index]
        }
    }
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
    var batterID: UUID? = nil
    var fielderOrder: ManagerFielderPositionOrder? = nil
    var battingChangesCount: Int? = nil
    var instruction: ManagerTacticsChange {
        ManagerTacticsChange(eventCount: expectedEventCount, commandID: id, batting: batting,
            pitching: pitching, defense: defense, attack: attack, batterID: batterID,
            fielderOrder: fielderOrder, battingChangesCount: battingChangesCount)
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
    var batterID: UUID? = nil
    var fielderOrder: ManagerFielderPositionOrder? = nil
    var battingChangesCount: Int? = nil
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
    var batterID: UUID? = nil
    var fielderOrder: ManagerFielderPositionOrder? = nil

    var fieldingPlacements: [ManagerFielderPlacement]? = nil

    var fieldingPositions: [FieldPoint] {
        ManagerTacticsPlan.resolveFielding(alignment: defense ?? .standard, placements: fieldingPlacements, individual: fielderOrder)
    }
}

struct ManagerSaveTacticsSetup: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let fixtureID: UUID?
    /// Nil with a fixture cancels the override and restores the team default.
    let plan: ManagerTacticsPlan?
    var action: ManagerTacticsSetupAction? = nil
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

    private var liveAttackChange: ManagerTacticsChange? {
        guard let change = tactics?.changes.last(where: { $0.eventCount == events.count && $0.attack != nil }),
              change.attack != .player, change.batterID.map({ $0 == nextBatterID }) ?? true else { return nil }
        return change
    }

    var queuedAttack: ManagerAttackOrder? { liveAttackChange?.attack }

    var queuedFielderOrder: ManagerFielderPositionOrder? {
        guard let order = tactics?.changes.last(where: { $0.eventCount == events.count && $0.fielderOrder != nil })?.fielderOrder,
              !order.clearsOrder, mayQueue(order) else { return nil }
        return order
    }

    func mayQueue(_ order: ManagerFielderPositionOrder, alignment: ManagerDefensiveAlignment? = nil) -> Bool {
        guard tactics?.openingPlan != nil, defendingTeam.teamID == tactics?.managedTeamID,
              defendingTeam.lineup.defense[order.position.rawValue] == order.playerID else { return false }
        if let location = order.location {
            guard order.alignment == .standard, let region = ManagerFielderTerritory.forPosition(order.position),
                  region.contains(location) else { return false }
            if region.lateralOnly {
                var plan = currentTactics(for: defendingTeam.teamID)
                if let alignment { plan.defense = alignment }
                return plan.fieldingPoint(order.position)?.y == location.y
            }
            return true
        }
        return order.clearsOrder || ManagerFielderPositionOrder.choices(for: order.position).contains(order.alignment)
    }

    func mayQueue(_ attack: ManagerAttackOrder) -> Bool {
        attack == .player || (tactics?.openingPlan != nil && battingTeam.teamID == tactics?.managedTeamID
            && attack.allowed(outs: outs, bases: bases))
    }

    var activeTactics: ManagerEventTactics? {
        guard rules.tacticsVersion == 1, let tactics, tactics.version == 1 else { return nil }
        let offense = currentTactics(for: battingTeam.teamID), defense = currentTactics(for: defendingTeam.teamID)
        return ManagerEventTactics(battingTeamID: battingTeam.teamID, pitchingTeamID: defendingTeam.teamID,
            batting: offense.batting, pitching: defense.pitching, defense: defense.defense, attack: queuedAttack,
            batterID: liveAttackChange?.batterID, fielderOrder: queuedFielderOrder, fieldingPlacements: defense.fieldingPlacements)
    }

    func changesTactics(_ change: ManagerTacticsChange, for owner: String) -> Bool {
        let current = currentTactics(for: owner)
        let attack = change.attack == .player ? nil : change.attack
        return change.batting != current.batting || change.pitching != current.pitching
            || change.defense.map { $0 != current.alignment } == true
            || (change.attack != nil && (attack != queuedAttack || (attack != nil && change.batterID != liveAttackChange?.batterID)))
            || change.fielderOrder.map { ($0.clearsOrder ? nil : $0) != queuedFielderOrder } == true
    }

    func acceptsTacticsScope(_ change: ManagerTacticsChange, owner: String) -> Bool {
        if let count = change.battingChangesCount {
            guard tactics?.openingPlan != nil, count == (battingChanges?.changes.count ?? 0) else { return false }
        } else if change.batterID != nil || change.fielderOrder != nil { return false }
        return (change.batterID.map { change.attack != nil && $0 == nextBatterID && battingTeam.teamID == owner } ?? true)
            && (change.fielderOrder.map { mayQueue($0, alignment: change.defense) } ?? true)
    }

    mutating func recordTacticsChange(_ change: ManagerTacticsChange) throws {
        guard [4, 5, 6].contains(rules.version), rules.tacticsVersion == 1, !complete,
              var state = tactics, state.version == 1, let owner = state.managedTeamID, team(owner) != nil,
              change.eventCount == events.count,
              state.changes.last.map({ $0.eventCount <= change.eventCount }) ?? true,
              !state.changes.contains(where: { $0.commandID == change.commandID }),
              state.openingPlan != nil || (change.defense == nil && change.attack == nil),
              change.attack.map({ mayQueue($0) }) ?? true,
              acceptsTacticsScope(change, owner: owner),
              changesTactics(change, for: owner) else { throw ManagerMatchError.invalidRecord }
        state.changes.append(change); tactics = state
    }
}
