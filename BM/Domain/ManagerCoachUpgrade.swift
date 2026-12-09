import Foundation

struct ManagerCoachUpgradeRequest: Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let coachID: String
}

struct ManagerCoachUpgradeQuote: Equatable, Codable {
    let coachID: String
    let fromLevel: Int
    let targetLevel: Int
    let costWon: Int
    let baseChance: Int
    let usesProtection: Bool

    var chance: Int { usesProtection ? 100 : baseChance }
}

struct ManagerCoachUpgradeResult: Equatable, Codable {
    var version = 1
    let quote: ManagerCoachUpgradeQuote
    let levelAfter: Int

    var succeeded: Bool { levelAfter == quote.targetLevel }
}

struct ManagerCoachUpgradeProgress: Equatable {
    var level = 1
    var protected = false
}

struct ManagerCoachUpgradeBudget: Equatable {
    let seasonLimit: Int
    let spent: Int
    let operatingAvailable: Int

    var available: Int { max(0, min(seasonLimit - spent, operatingAvailable)) }
}

enum ManagerCoachUpgradeError: LocalizedError, Equatable {
    case notOwned, maxLevel, financeNotReady, matchInProgress, insufficientFunds, outdated

    var errorDescription: String? {
        switch self {
        case .notOwned: "보유한 코치만 강화할 수 있습니다."
        case .maxLevel: "이 코치는 이미 최고 레벨입니다."
        case .financeNotReady: "날짜를 진행해 구단 예산 원장을 연 뒤 강화할 수 있습니다."
        case .matchInProgress: "진행 중인 경기가 끝난 뒤 강화할 수 있습니다."
        case .insufficientFunds: "강화 가능액이 부족합니다. 선수 급여 약정은 사용할 수 없습니다."
        case .outdated: "코치 또는 구단 상태가 바뀌었습니다. 최신 조건을 다시 확인해 주세요."
        }
    }
}

enum ManagerCoachUpgradeRules {
    static func maximum(_ grade: ManagerCoachGrade) -> Int {
        switch grade {
        case .D, .C, .B: 3
        case .A: 5
        case .S, .SS: 7
        case .SSS: 8
        }
    }

    static func terms(target: Int) -> (cost: Int, chance: Int)? {
        switch target {
        case 2: (2_000_000, 100)
        case 3: (3_000_000, 100)
        case 4: (5_000_000, 85)
        case 5: (7_500_000, 75)
        case 6: (11_000_000, 65)
        case 7: (15_000_000, 55)
        case 8: (19_000_000, 40)
        default: nil
        }
    }

    static func quote(for coachID: String, state: ManagerCoachPresetState) throws -> ManagerCoachUpgradeQuote {
        guard let card = state.available.first(where: { $0.id == coachID }) else { throw ManagerCoachUpgradeError.notOwned }
        let progress = state.upgradeProgress(coachID)
        let next = progress.level + 1
        guard next <= maximum(card.grade), let terms = terms(target: next) else { throw ManagerCoachUpgradeError.maxLevel }
        return .init(coachID: coachID, fromLevel: progress.level, targetLevel: next, costWon: terms.cost,
                     baseChance: terms.chance, usesProtection: progress.protected)
    }

    static func spent(in world: ManagerWorld) -> Int {
        (world.coachStaff?.presetCommands ?? []).reduce(0) { total, command in
            if command.expectedRevision >= (world.seasonRollover?.resultRevision ?? 0),
               case let .upgrade(result) = command.action { return total + result.quote.costWon }
            return total
        }
    }

    @MainActor static func budget(in world: ManagerWorld, revision: Int, spent: Int) throws -> ManagerCoachUpgradeBudget {
        guard let finance = world.finances, finance.adoptedRevision <= revision,
              let account = finance.account(for: world.controlledClubID) else { throw ManagerCoachUpgradeError.financeNotReady }
        let opening = world.seasonRollover?.budgets.first(where: { $0.account.teamID == account.teamID })
        let baseline = opening.map { $0.expectedPayroll - ($0.preseasonPayroll ?? 0) } ?? account.payrollLimit
        let limit = ((account.openingCash - baseline) * 15 / 100 / 10_000) * 10_000
        // Paid salary and the remaining salary obligation add up to this fixed commitment.
        if world.market != nil || world.seasonRollover?.preseasonPaidThrough != nil {
            let balance = try ManagerTransferRules.balance(in: world, team: world.controlledClubID,
                through: revision, ignoringCoachSpend: true)
            return .init(seasonLimit: limit, spent: spent, operatingAvailable: balance.available - spent)
        }
        let committed = try finance.committed(for: account)
        return .init(seasonLimit: limit, spent: spent, operatingAvailable: account.openingCash - committed - spent)
    }

    static func effect(for card: ManagerCoachCard, level: Int) -> ManagerCoachEffect {
        let base = card.effect
        let steps = [3, 5, 7, 8].filter { level >= $0 }.count
        return .init(growthPercent: base.growthPercent + (level - 1), conditionCare: base.conditionCare + steps)
    }

    // Upgrade requests count only when committed. Draws, attendance and matches use their existing streams.
    static func roll(seed: UInt64, attempt: Int) -> Int {
        var state = (seed ^ 0x434f_4143_4855_5031) &+ (UInt64(attempt) &* 0x7fd1_9ca3_55b1_3533)
        let bound: UInt64 = 100, threshold = (0 &- bound) % bound
        while true {
            state &+= 0x9e37_79b9_7f4a_7c15
            let first = (state ^ (state >> 30)) &* 0xbf58_476d_1ce4_e5b9
            let second = (first ^ (first >> 27)) &* 0x94d0_49bb_1331_11eb
            let bits = second ^ (second >> 31)
            if bits >= threshold { return Int(bits % bound) }
        }
    }

    static func result(for quote: ManagerCoachUpgradeQuote, seed: UInt64, attempt: Int) -> ManagerCoachUpgradeResult {
        let level = roll(seed: seed, attempt: attempt) < quote.chance ? quote.targetLevel : quote.fromLevel
        return .init(quote: quote, levelAfter: level)
    }
}
