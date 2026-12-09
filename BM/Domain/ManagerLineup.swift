import Foundation

struct ManagerLineup: Codable, Equatable {
    var battingOrder: [UUID]
    var defense: [String: UUID]
    var rotation: [UUID]
}

struct ManagerSaveLineupCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let lineup: ManagerLineup
}

struct ManagerConfirmLineupCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let fixtureID: UUID
    let lineup: ManagerLineup
    let starterID: UUID
}

struct ManagerPreparationState: Codable, Equatable {
    var version = 1
    var defaults: ManagerSaveLineupCommand?
    var confirmations: [ManagerConfirmLineupCommand] = []
    var tacticsSetups: [ManagerSaveTacticsSetup]? = nil

    var commandIDs: [UUID] {
        (defaults.map { [$0.id] } ?? []) + confirmations.map(\.id) + (tacticsSetups ?? []).map(\.id)
    }
    var commandRevisions: [Int] {
        (defaults.map { [$0.expectedRevision] } ?? []) + confirmations.map(\.expectedRevision)
            + (tacticsSetups ?? []).map(\.expectedRevision)
    }
    func customTactics(asOf revision: Int = .max) -> ManagerSaveTacticsSetup? {
        tacticsSetups?.last { $0.fixtureID == nil && $0.action == nil && $0.expectedRevision < revision }
    }
    func preset(_ slot: ManagerTacticsPresetSlot, asOf revision: Int = .max) -> ManagerSaveTacticsSetup? {
        tacticsSetups?.last { $0.action == .savePreset(slot) && $0.expectedRevision < revision }
    }
    func defaultPreset(asOf revision: Int = .max) -> ManagerTacticsPresetSlot? {
        let selection = tacticsSetups?.last {
            guard $0.expectedRevision < revision else { return false }
            switch $0.action { case .defaultPreset, .useCustom: return true; default: return false }
        }
        if case .defaultPreset(let slot) = selection?.action { return slot }
        return nil
    }
    func teamTactics(asOf revision: Int = .max) -> ManagerSaveTacticsSetup? {
        if let slot = defaultPreset(asOf: revision) { return preset(slot, asOf: revision) }
        return customTactics(asOf: revision)
    }
    func fixtureTactics(_ id: UUID, asOf revision: Int = .max) -> ManagerSaveTacticsSetup? {
        tacticsSetups?.last { $0.fixtureID == id && $0.expectedRevision < revision }
    }
    func effectiveTactics(_ id: UUID, asOf revision: Int = .max) -> ManagerSaveTacticsSetup? {
        if let override = fixtureTactics(id, asOf: revision), override.plan != nil { return override }
        return teamTactics(asOf: revision)
    }
    var teamTacticsPlan: ManagerTacticsPlan { teamTactics()?.plan ?? .balanced }


    @MainActor func validate(in world: ManagerWorld) throws {
        func require(_ value: Bool) throws {
            if !value { throw ManagerWorldError.invalidFile }
        }
        try require(version == 1)
        try require(Set(commandIDs).count == commandIDs.count)
        try require(Set(confirmations.map(\.fixtureID)).count == confirmations.count)
        let start = try GameDate(world.startDate), current = try GameDate(world.gameDate)
        let setupRevisions = (tacticsSetups ?? []).map(\.expectedRevision)
        let existing = (defaults.map { [$0.expectedRevision] } ?? []) + confirmations.map(\.expectedRevision)
            + (world.play?.receipts.map { $0.command.expectedRevision } ?? [])
        try require(Set(setupRevisions).count == setupRevisions.count && setupRevisions == setupRevisions.sorted())
        try require(Set(setupRevisions).isDisjoint(with: Set(existing)))
        var savedPresets = Set<ManagerTacticsPresetSlot>()
        for setup in tacticsSetups ?? [] {
            try require(setup.expectedRevision >= 0 && setup.expectedRevision < world.revision)
            try require(setup.plan?.hasValidFieldingPlacements ?? true)
            let date = try GameDate(setup.expectedGameDate)
            try require(date >= start && date <= current)
            if let action = setup.action {
                try require(setup.fixtureID == nil)
                switch action {
                case .savePreset(let slot):
                    try require(setup.plan != nil)
                    savedPresets.insert(slot)
                case .defaultPreset(let slot): try require(setup.plan == nil && savedPresets.contains(slot))
                case .useCustom: try require(setup.plan == nil)
                }
            } else if let fixtureID = setup.fixtureID {
                let completed = world.play?.completedFixtureIDs(asOfRevision: setup.expectedRevision) ?? []
                try require(world.controlledFixtures.first {
                    $0.date >= setup.expectedGameDate && !completed.contains($0.id)
                }?.id == fixtureID)
                try require(world.play?.match(fixtureID: fixtureID).map { $0.startedRevision > setup.expectedRevision } ?? true)
                try require(!(world.play?.matches.contains {
                    $0.startedRevision <= setup.expectedRevision && ($0.completedRevision ?? Int.max) > setup.expectedRevision
                } ?? false))
            } else { try require(setup.plan != nil) }
        }
        if let defaults {
            try require(defaults.expectedRevision >= 0 && defaults.expectedRevision < world.revision)
            let date = try GameDate(defaults.expectedGameDate)
            try require(date >= start && date <= current)
            try require(ManagerLineupRules.issues(defaults.lineup, roster: world.roster(world.controlledClubID, through: defaults.expectedRevision)).isEmpty)
        }
        for command in confirmations {
            try require(command.expectedRevision >= 0 && command.expectedRevision < world.revision)
            let date = try GameDate(command.expectedGameDate)
            try require(date >= start && date <= current)
            let played = world.play?.matches.first { $0.confirmation == command && $0.game.fixture.id == command.fixtureID }
            let roster: [ManagerWorldPlayer]
            if let played {
                roster = played.game.home.teamID == world.controlledClubID ? played.game.home.players : played.game.away.players
            } else {
                roster = world.roster(world.controlledClubID, through: command.expectedRevision)
            }
            try require(ManagerLineupRules.issues(command.lineup, roster: roster).isEmpty)
            try require(command.lineup.rotation.contains(command.starterID))
            let completedAtCommand = world.play?.completedFixtureIDs(asOfRevision: command.expectedRevision) ?? []
            try require(world.controlledFixtures.first {
                $0.date >= command.expectedGameDate && !completedAtCommand.contains($0.id)
            }?.id == command.fixtureID)
        }
    }
}

enum ManagerLineupError: LocalizedError {
    case invalidLineup([String]), invalidFixture, invalidStarter

    var errorDescription: String? {
        switch self {
        case .invalidLineup(let issues): issues.joined(separator: "\n")
        case .invalidFixture: "현재 구단의 다음 경기만 편성을 확정할 수 있습니다. 일정을 다시 확인해 주세요."
        case .invalidStarter: "이번 경기 선발은 저장할 5인 선발진에서 선택해 주세요."
        }
    }
}

@MainActor enum ManagerLineupRules {
    static func issues(_ lineup: ManagerLineup, in world: ManagerWorld) -> [String] {
        issues(lineup, roster: world.roster(world.controlledClubID))
    }

    static func issues(_ lineup: ManagerLineup, roster: [ManagerWorldPlayer]) -> [String] {
        let batters = Set(roster.filter { $0.role == .batter }.map(\.id))
        let pitchers = Set(roster.filter { $0.role == .pitcher }.map(\.id))
        let battingIDs = Set(lineup.battingOrder)
        let positions = Set(FieldPosition.allCases.map(\.rawValue))
        var result: [String] = []
        if lineup.battingOrder.count != 9 || battingIDs.count != 9 {
            result.append("타순은 서로 다른 야수 9명으로 편성해 주세요. 투수는 타순에 넣을 수 없습니다.")
        }
        if !battingIDs.isSubset(of: batters) {
            result.append("타순에는 현재 구단의 야수만 넣을 수 있습니다.")
        }
        if Set(lineup.defense.keys) != positions {
            result.append("포수부터 우익수까지 수비 8자리를 모두 지정해 주세요.")
        }
        if lineup.defense.count != 8 || Set(lineup.defense.values).count != 8 {
            result.append("수비 8자리는 서로 다른 야수에게 맡겨 주세요.")
        }
        for position in FieldPosition.allCases {
            guard let id = lineup.defense[position.rawValue] else { continue }
            guard let player = roster.first(where: { $0.id == id }), player.role == .batter,
                  player.position == position.rawValue, battingIDs.contains(id) else {
                result.append("\(position.label)는 해당 주 포지션의 타순 선수를 지정해 주세요.")
                continue
            }
        }
        if lineup.rotation.count != 5 || Set(lineup.rotation).count != 5 {
            result.append("선발진은 순서가 있는 서로 다른 투수 5명으로 편성해 주세요.")
        }
        if !Set(lineup.rotation).isSubset(of: pitchers) {
            result.append("선발진에는 현재 구단의 투수만 넣을 수 있습니다.")
        }
        return result
    }

    /// Raw current abilities only. Calling this never assigns or saves a lineup.
    static func suggest(in world: ManagerWorld) -> ManagerLineup {
        suggest(roster: world.roster(world.controlledClubID))
    }

    static func suggest(roster: [ManagerWorldPlayer]) -> ManagerLineup {
        func ordered(_ players: [ManagerWorldPlayer], by value: (ManagerWorldPlayer) -> Double) -> [ManagerWorldPlayer] {
            players.sorted {
                let left = value($0), right = value($1)
                return left == right ? $0.id.uuidString < $1.id.uuidString : left > right
            }
        }
        let batters = roster.filter { $0.role == .batter }
        var defense: [String: UUID] = [:]
        for position in FieldPosition.allCases {
            if let player = ordered(batters.filter { $0.position == position.rawValue }, by: { $0.abilities.defense }).first {
                defense[position.rawValue] = player.id
            }
        }
        var battingIDs = Set(defense.values)
        if let dh = ordered(batters.filter { !battingIDs.contains($0.id) }, by: { $0.abilities.contact }).first {
            battingIDs.insert(dh.id)
        }
        let order = ordered(batters.filter { battingIDs.contains($0.id) }, by: { $0.abilities.contact }).map(\.id)
        let rotation = ordered(roster.filter { $0.role == .pitcher }, by: { $0.abilities.stamina }).prefix(5).map(\.id)
        return ManagerLineup(battingOrder: order, defense: defense, rotation: rotation)
    }
}

struct ManagerLineupCondition: Equatable {
    enum Status: String {
        case fresh = "여유", normal = "보통", caution = "주의"
        case rest = "휴식 권장", strongRest = "강한 휴식 권장"
    }

    let value: Int
    let change: Int?

    init(fatigue: Int, previousFatigue: Int?) {
        value = 100 - fatigue
        change = previousFatigue.map { $0 - fatigue }
    }

    var status: Status {
        switch value {
        case 80...: .fresh
        case 60..<80: .normal
        case 40..<60: .caution
        case 20..<40: .rest
        default: .strongRest
        }
    }

    static func previousFatigueByPlayer(in world: ManagerWorld) -> [UUID: Int] {
        guard let comparisonDate = world.nextFixture?.date,
              let record = world.play?.matches.lazy.filter({
                  $0.game.fixture.includes(world.controlledClubID) && $0.completedRevision != nil
                  && $0.game.fixture.date < comparisonDate
              }).max(by: { $0.game.fixture.date < $1.game.fixture.date }) else { return [:] }
        let ourTeam = record.game.home.teamID == world.controlledClubID ? record.game.home : record.game.away
        return Dictionary(uniqueKeysWithValues: ourTeam.players.map { ($0.id, $0.fatigue) })
    }
}
