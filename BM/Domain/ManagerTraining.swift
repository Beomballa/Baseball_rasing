import Foundation

enum ManagerTrainingAbility: String, Codable, CaseIterable, Equatable, Identifiable {
    case contact, power, discipline, speed, defense, arm, velocity, control, stuff, stamina
    var id: String { rawValue }
    var label: String {
        switch self {
        case .contact: "컨택"; case .power: "파워"; case .discipline: "선구안"
        case .speed: "주력"; case .defense: "수비"; case .arm: "송구"
        case .velocity: "구속 능력"; case .control: "제구"; case .stuff: "구위"; case .stamina: "지구력"
        }
    }
    static func allowed(for role: PlayerRole) -> [Self] {
        role == .batter ? [.contact, .power, .discipline, .speed, .defense, .arm] : [.velocity, .control, .stuff, .stamina]
    }
    func value(in abilities: ManagerWorldAbilities) -> Double {
        switch self {
        case .contact: abilities.contact; case .power: abilities.power; case .discipline: abilities.discipline
        case .speed: abilities.speed; case .defense: abilities.defense; case .arm: abilities.arm
        case .velocity: abilities.velocity; case .control: abilities.control; case .stuff: abilities.stuff; case .stamina: abilities.stamina
        }
    }
    func setting(_ value: Double, in abilities: inout ManagerWorldAbilities) {
        switch self {
        case .contact: abilities.contact = value; case .power: abilities.power = value; case .discipline: abilities.discipline = value
        case .speed: abilities.speed = value; case .defense: abilities.defense = value; case .arm: abilities.arm = value
        case .velocity: abilities.velocity = value; case .control: abilities.control = value; case .stuff: abilities.stuff = value
        case .stamina: abilities.stamina = value
        }
    }
}

enum ManagerTrainingTeamFocus: String, Codable, CaseIterable, Equatable, Identifiable {
    case balanced, skills, fielding, conditioning, rest
    var id: String { rawValue }
    var label: String {
        switch self {
        case .balanced: "균형"; case .skills: "기술"; case .fielding: "수비"; case .conditioning: "체력"; case .rest: "휴식"
        }
    }
}

struct ManagerTrainingOverride: Codable, Equatable, Identifiable {
    let playerID: UUID
    var ability: ManagerTrainingAbility?
    var id: UUID { playerID }
}

struct ManagerTrainingPlan: Codable, Equatable {
    var focus: ManagerTrainingTeamFocus = .rest
    var overrides: [ManagerTrainingOverride] = []

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.focus == rhs.focus && lhs.overrides.sorted { $0.playerID.uuidString < $1.playerID.uuidString }
            == rhs.overrides.sorted { $0.playerID.uuidString < $1.playerID.uuidString }
    }

    func validate(roster: [ManagerWorldPlayer]) throws {
        guard Set(roster.map(\.id)).count == roster.count,
              Set(overrides.map(\.playerID)).count == overrides.count,
              overrides.count <= roster.count else { throw ManagerTrainingError.invalidPlan }
        let players = Dictionary(uniqueKeysWithValues: roster.map { ($0.id, $0) })
        for override in overrides {
            guard let player = players[override.playerID],
                  override.ability.map({ ManagerTrainingAbility.allowed(for: player.role).contains($0) }) != false else {
                throw ManagerTrainingError.invalidPlan
            }
        }
    }
}

struct ManagerSaveTrainingPlanCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let plan: ManagerTrainingPlan
    var clubAI: ManagerClubAISettings? = nil
}

struct ManagerTrainingPlanReceipt: Codable, Equatable, Identifiable {
    let command: ManagerSaveTrainingPlanCommand
    let resultRevision: Int
    var id: UUID { command.id }
}

struct ManagerTrainingAbilityChange: Codable, Equatable {
    let ability: ManagerTrainingAbility
    let before: Double
    let after: Double
}

struct ManagerTrainingPlayerResult: Codable, Equatable, Identifiable {
    let playerID: UUID
    let beforeFatigue: Int
    let gameCost: Int
    let trainingCost: Int
    let recovery: Int
    let afterFatigue: Int
    let changes: [ManagerTrainingAbilityChange]
    var aiReason: ManagerClubAITrainingReason? = nil
    var id: UUID { playerID }
}

struct ManagerTrainingDay: Codable, Equatable {
    let date: String
    let resultRevision: Int
    let planCommandID: UUID
    let players: [ManagerTrainingPlayerResult]
    var clubAIVersion: Int? = nil
}

struct ManagerTrainingState: Codable, Equatable {
    var version = 1
    let adoptedAt: String
    let adoptedRevision: Int
    let initialPlayers: [ManagerWorldPlayer]
    var plan: ManagerTrainingPlan
    var receipts: [ManagerTrainingPlanReceipt]
    var days: [ManagerTrainingDay] = []
    var clubAI: ManagerClubAIAdoption? = nil

    func preservesPrefix(of previous: Self) -> Bool {
        let sameVersion = version == previous.version
        let adoptingAI = previous.version == 1 && version == 2 && previous.clubAI == nil && clubAI != nil
        return (sameVersion || adoptingAI)
            && adoptedAt == previous.adoptedAt && adoptedRevision == previous.adoptedRevision
            && initialPlayers == previous.initialPlayers
            && Array(receipts.prefix(previous.receipts.count)) == previous.receipts
            && Array(days.prefix(previous.days.count)) == previous.days
            && (previous.clubAI == nil || clubAI == previous.clubAI)
    }

    /// Read validation replays saved inputs, never runs match RNG or edits a legacy world.
    @MainActor func validate(in world: ManagerWorld) throws {
        func require(_ condition: Bool) throws { if !condition { throw ManagerTrainingError.invalidState } }
        let adoption = try GameDate(adoptedAt), current = try GameDate(world.gameDate)
        try require(((version == 1 && [2, 4].contains(world.version) && clubAI == nil)
                     || (version == 2 && [3, 4].contains(world.version) && clubAI != nil))
                    && adoptedRevision > 0 && adoptedRevision <= world.revision)
        try require(adoption >= GameDate(world.startDate) && adoption <= current)
        try require(initialPlayers.count == 260 && initialPlayers.map(\.id) == world.players.map(\.id))
        try require(Set(initialPlayers.map(\.id)).count == initialPlayers.count)
        try require(zip(initialPlayers, world.players).allSatisfy { pair in
            pair.0.hasSameIdentity(as: pair.1) && pair.0.teamID == pair.1.teamID
        })
        try require(initialPlayers.allSatisfy {
            (0...100).contains($0.fatigue) && $0.abilities.values.allSatisfy { $0.isFinite && (0...100).contains($0) }
        })
        try require(!receipts.isEmpty && Set(receipts.map(\.id)).count == receipts.count)
        let otherIDs = (world.preparation?.defaults.map { [$0.id] } ?? [])
            + (world.preparation?.confirmations.map(\.id) ?? []) + (world.play?.receipts.map(\.id) ?? [])
        try require(Set(receipts.map(\.id)).isDisjoint(with: Set(otherIDs)))
        let preparationRevisions = (world.preparation?.defaults.map { [$0.expectedRevision] } ?? [])
            + (world.preparation?.confirmations.map(\.expectedRevision) ?? [])
        let otherRevisions = preparationRevisions.compactMap { $0 >= 0 && $0 < Int.max ? $0 + 1 : nil }
            + (world.play?.receipts.map(\.resultRevision) ?? [])
        try require(Set(receipts.map(\.resultRevision)).isDisjoint(with: Set(otherRevisions)))
        let roster = initialPlayers.filter { $0.teamID == world.controlledClubID }
        var previousRevision = 0, previousDate = adoption
        for (index, receipt) in receipts.enumerated() {
            let command = receipt.command, date = try GameDate(receipt.command.expectedGameDate)
            try command.plan.validate(roster: roster)
            try require(command.expectedRevision >= previousRevision && command.expectedRevision < Int.max)
            try require(receipt.resultRevision == command.expectedRevision + 1 && receipt.resultRevision <= world.revision)
            try require(date >= previousDate && date >= adoption && date <= current)
            if index == 0 {
                try require(receipt.resultRevision == adoptedRevision && date == adoption)
            }
            previousRevision = receipt.resultRevision; previousDate = date
        }
        try require(plan == receipts.last?.command.plan)
        let aiReceipts = receipts.filter { $0.command.clubAI != nil }
        if let ai = clubAI {
            try ai.settings.validate()
            guard let first = aiReceipts.first else { throw ManagerTrainingError.invalidState }
            try require(ai.version == 1 && first.id == ai.commandID && first.resultRevision == ai.adoptedRevision
                        && first.command.expectedGameDate == ai.adoptedAt)
            try require(ai.adoptedRevision >= adoptedRevision && ai.adoptedRevision <= world.revision)
            try require(ai.adoptedAt >= adoptedAt && ai.adoptedAt <= world.gameDate)
            try require(aiReceipts.allSatisfy { $0.command.clubAI == ai.settings })
        } else { try require(aiReceipts.isEmpty) }
        let count = adoption.days(to: current)
        try require((0...366).contains(count) && days.count == count)
        var players = initialPlayers, adoptionPlayers = initialPlayers, priorDayRevision = adoptedRevision
        for (index, day) in days.enumerated() {
            let expectedDate = adoption.adding(days: index).description
            try require(day.date == expectedDate && day.resultRevision > adoptedRevision)
            try require(day.resultRevision >= priorDayRevision && day.resultRevision <= world.revision)
            guard let planReceipt = receipts.last(where: { $0.resultRevision < day.resultRevision }),
                  let dateReceipt = world.play?.receipts.first(where: { $0.resultRevision == day.resultRevision }),
                  case .date = dateReceipt.command else { throw ManagerTrainingError.invalidState }
            try require(planReceipt.id == day.planCommandID && planReceipt.command.expectedGameDate <= day.date)
            try require(dateReceipt.closedDates.contains(day.date))
            let aiVersion = clubAI.flatMap { day.resultRevision > $0.adoptedRevision ? 1 : nil }
            try require(day.clubAIVersion == aiVersion)
            let computed = try ManagerTrainingRules.day(date: day.date, players: players, world: world,
                                                       plan: planReceipt.command.plan, clubAIVersion: aiVersion)
            try require(computed.results == day.players)
            players = computed.players; priorDayRevision = day.resultRevision
            if let ai = clubAI, day.resultRevision <= ai.adoptedRevision { adoptionPlayers = players }
        }
        for receipt in receipts {
            let expectedDate: String
            if let day = days.last(where: { $0.resultRevision <= receipt.command.expectedRevision }) {
                expectedDate = try GameDate(day.date).adding(days: 1).description
            } else { expectedDate = adoptedAt }
            try require(receipt.command.expectedGameDate == expectedDate)
        }
        if let ai = clubAI {
            let expected = Dictionary(uniqueKeysWithValues: world.rules.teamIDs.filter { $0 != world.controlledClubID }.map { team in
                (team, ManagerLineupRules.suggest(roster: adoptionPlayers.filter { $0.teamID == team }).rotation)
            })
            try require(ai.rotations == expected)
        }
        try require(players == world.players)
    }
}

enum ManagerTrainingError: LocalizedError {
    case invalidPlan, invalidState, conflict, activeMatch
    var errorDescription: String? {
        switch self {
        case .invalidPlan: "훈련 계획의 선수와 중점을 확인해 주세요. 기존 계획은 보존했습니다."
        case .invalidState: "훈련·휴식 적용 기록을 확인할 수 없습니다. 기존 자료는 변경하지 않았습니다."
        case .conflict: "훈련 자료가 변경됐습니다. 최신 자료를 불러온 뒤 다시 확인해 주세요."
        case .activeMatch: "진행 중인 경기를 마친 뒤 훈련 계획을 변경하거나 날짜를 진행해 주세요."
        }
    }
}

@MainActor enum ManagerTrainingRules {
    static let dailyGrowth = 0.03
    static let normalTrainingCost = 4
    static let sleepRecovery = 4
    static let restRecovery = 18

    static func fatigueFactor(_ fatigue: Double) -> Double {
        max(0.7, 1 - max(0, fatigue - 40) * 0.005)
    }

    static func targets(for player: ManagerWorldPlayer, plan: ManagerTrainingPlan) -> [ManagerTrainingAbility] {
        if let override = plan.overrides.first(where: { $0.playerID == player.id }) {
            return override.ability.map { [$0] } ?? []
        }
        switch plan.focus {
        case .balanced: return ManagerTrainingAbility.allowed(for: player.role)
        case .skills: return player.role == .batter ? [.contact, .power, .discipline] : [.velocity, .control, .stuff]
        case .fielding: return [.speed, .defense, .arm]
        case .conditioning: return player.role == .batter ? [.speed] : [.stamina]
        case .rest: return []
        }
    }

    static func plannedWorld(_ command: ManagerSaveTrainingPlanCommand, in world: ManagerWorld) throws -> ManagerWorld {
        guard world.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        guard command.expectedRevision >= 0, command.expectedRevision < Int.max,
              command.expectedRevision == world.revision, command.expectedGameDate == world.gameDate else {
            throw ManagerTrainingError.conflict
        }
        try command.plan.validate(roster: world.roster(world.controlledClubID))
        try command.clubAI?.validate()
        if let existing = world.training?.clubAI, let requested = command.clubAI, existing.settings != requested {
            throw ManagerTrainingError.conflict
        }
        var next = world
        let revision = world.revision + 1
        let receipt = ManagerTrainingPlanReceipt(command: command, resultRevision: revision)
        if var training = world.training {
            guard !training.receipts.contains(where: { $0.id == command.id }) else { throw ManagerTrainingError.conflict }
            training.plan = command.plan; training.receipts.append(receipt); next.training = training
        } else {
            next.training = ManagerTrainingState(adoptedAt: world.gameDate, adoptedRevision: revision,
                initialPlayers: world.players, plan: command.plan, receipts: [receipt])
        }
        if let settings = command.clubAI, next.training?.clubAI == nil {
            let rotations = Dictionary(uniqueKeysWithValues: world.rules.teamIDs.filter { $0 != world.controlledClubID }.map { team in
                (team, ManagerLineupRules.suggest(roster: world.roster(team)).rotation)
            })
            next.training?.clubAI = ManagerClubAIAdoption(settings: settings, adoptedAt: world.gameDate,
                adoptedRevision: revision, commandID: command.id, rotations: rotations)
            next.training?.version = 2
        }
        next.version = world.version == 4 ? 4 : next.training?.clubAI == nil ? 2 : 3
        next.revision = revision
        return next
    }

    /// The caller commits this with the date receipt and target date in the same world aggregate.
    static func applyClosedDates(_ dates: [String], to world: inout ManagerWorld, resultRevision: Int) throws {
        guard var training = world.training else { return }
        guard world.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        guard resultRevision == world.revision, resultRevision > training.adoptedRevision,
              let planReceipt = training.receipts.last, planReceipt.resultRevision < resultRevision else {
            throw ManagerTrainingError.invalidState
        }
        let first = try training.days.last.map { try GameDate($0.date).adding(days: 1) } ?? GameDate(training.adoptedAt)
        let target = try GameDate(world.gameDate), count = first.days(to: target)
        guard count > 0, count <= 366,
              dates == (0..<count).map({ first.adding(days: $0).description }) else {
            throw ManagerTrainingError.invalidState
        }
        var players = world.players
        for date in dates {
            let aiVersion = training.clubAI.flatMap { resultRevision > $0.adoptedRevision ? 1 : nil }
            let computed = try day(date: date, players: players, world: world, plan: training.plan, clubAIVersion: aiVersion)
            training.days.append(ManagerTrainingDay(date: date, resultRevision: resultRevision,
                planCommandID: planReceipt.id, players: computed.results, clubAIVersion: aiVersion))
            players = computed.players
        }
        world.players = players; world.training = training
    }

    static func preview(in world: ManagerWorld) throws -> [ManagerTrainingPlayerResult] {
        guard let training = world.training else { return [] }
        guard world.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        return try day(date: world.gameDate, players: world.players, world: world, plan: training.plan,
                       clubAIVersion: training.clubAI == nil ? nil : 1).results
    }

    private struct Workload {
        var plateAppearances = 0
        var pitches = 0
        var stamina: Double?
        var fielded = false
        var participated: Bool { plateAppearances > 0 || pitches > 0 || fielded }
        var amount: Double {
            Double(plateAppearances) + Double(pitches) * (0.3 + 0.002 * (100 - (stamina ?? 100)))
        }
    }

    /// Inputs are immutable completed match snapshots, never the latest player's improved stamina.
    private static func workloads(date: String, world: ManagerWorld) throws -> [UUID: Workload] {
        var workload: [UUID: Workload] = [:]
        for match in world.play?.matches ?? [] where match.completedRevision != nil && match.game.fixture.date == date {
            let game = match.game
            guard game.complete else { throw ManagerTrainingError.invalidState }
            for team in [game.home, game.away] {
                if let ids = game.appearedBatterIDs(teamID: team.teamID) {
                    for id in ids { workload[id, default: Workload()].fielded = true }
                }
            }
            let snapshots = game.home.players + game.away.players
            guard Set(snapshots.map(\.id)).count == snapshots.count else { throw ManagerTrainingError.invalidState }
            let players = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
            for event in game.events {
                guard let batter = players[event.batterID], batter.role == .batter,
                      let pitcher = players[event.pitcherID], pitcher.role == .pitcher,
                      (0...100).contains(pitcher.abilities.stamina), event.pitchCount > 0 else {
                    throw ManagerTrainingError.invalidState
                }
                workload[batter.id, default: Workload()].plateAppearances += 1
                if let stamina = workload[pitcher.id]?.stamina, stamina != pitcher.abilities.stamina {
                    throw ManagerTrainingError.invalidState
                }
                workload[pitcher.id, default: Workload()].stamina = pitcher.abilities.stamina
                workload[pitcher.id, default: Workload()].pitches += event.pitchCount
            }
        }
        return workload
    }

    static func day(date: String, players: [ManagerWorldPlayer], world: ManagerWorld,
                     plan: ManagerTrainingPlan, clubAIVersion: Int? = nil) throws -> (players: [ManagerWorldPlayer], results: [ManagerTrainingPlayerResult]) {
        _ = try GameDate(date)
        guard Set(players.map(\.id)).count == players.count else { throw ManagerTrainingError.invalidState }
        try plan.validate(roster: players.filter { $0.teamID == world.controlledClubID })
        let workload = try workloads(date: date, world: world)
        guard clubAIVersion == nil || (clubAIVersion == 1 && world.training?.clubAI != nil) else {
            throw ManagerTrainingError.invalidState
        }
        if clubAIVersion != nil { try world.training?.clubAI?.settings.validate() }
        guard Set(workload.keys).isSubset(of: Set(players.map(\.id))) else { throw ManagerTrainingError.invalidState }
        var updated: [ManagerWorldPlayer] = [], results: [ManagerTrainingPlayerResult] = []
        for original in players {
            guard (0...100).contains(original.fatigue), original.abilities.values.allSatisfy({ $0.isFinite && (0...100).contains($0) }) else {
                throw ManagerTrainingError.invalidState
            }
            let activity = workload[original.id] ?? Workload()
            guard activity.amount.isFinite && activity.amount >= 0 && activity.amount < Double(Int.max) else {
                throw ManagerTrainingError.invalidState
            }
            let gameCost = Int(activity.amount.rounded(.toNearestOrAwayFromZero))
            let afterGame = min(100, original.fatigue + min(100, gameCost))
            let aiReason: ManagerClubAITrainingReason?
            let effectivePlan: ManagerTrainingPlan
            if original.teamID == world.controlledClubID {
                effectivePlan = plan; aiReason = nil
            } else if clubAIVersion == 1, let settings = world.training?.clubAI?.settings {
                let reason = ManagerClubAIRules.trainingReason(afterGameFatigue: afterGame, settings: settings)
                aiReason = reason
                effectivePlan = ManagerTrainingPlan(focus: reason == .recovery ? .rest : .balanced)
            } else { effectivePlan = ManagerTrainingPlan(); aiReason = nil }
            let targetAbilities = targets(for: original, plan: effectivePlan)
            let trainingCost = targetAbilities.isEmpty ? 0 : normalTrainingCost
            var player = original, changes: [ManagerTrainingAbilityChange] = []
            if !targetAbilities.isEmpty {
                let share = dailyGrowth * fatigueFactor(Double(afterGame)) / Double(targetAbilities.count)
                for ability in targetAbilities {
                    let before = ability.value(in: original.abilities), after = min(100, before + share)
                    ability.setting(after, in: &player.abilities)
                    if before != after { changes.append(ManagerTrainingAbilityChange(ability: ability, before: before, after: after)) }
                }
            }
            let afterTraining = min(100, afterGame + trainingCost)
            let recovery = min(afterTraining, sleepRecovery + (targetAbilities.isEmpty && !activity.participated ? restRecovery : 0))
            player.fatigue = afterTraining - recovery
            updated.append(player)
            results.append(ManagerTrainingPlayerResult(playerID: original.id, beforeFatigue: original.fatigue,
                gameCost: gameCost, trainingCost: trainingCost, recovery: recovery,
                afterFatigue: player.fatigue, changes: changes, aiReason: aiReason))
        }
        return (updated, results)
    }
}
