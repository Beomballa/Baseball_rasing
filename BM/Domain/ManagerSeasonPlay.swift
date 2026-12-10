import Foundation

struct ManagerStartMatchCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let fixtureID: UUID
    let confirmationID: UUID
}

struct ManagerAdvanceMatchCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let fixtureID: UUID
    let expectedEventCount: Int
}

struct ManagerChangePitcherCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let fixtureID: UUID
    let expectedEventCount: Int
    let outgoingPitcherID: UUID
    let incomingPitcherID: UUID
}

enum ManagerAdvanceDateKind: String, Codable { case oneDay, nextGameDate }

struct ManagerAdvanceDateCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let kind: ManagerAdvanceDateKind
}

enum ManagerPlayCommand: Codable, Equatable {
    case start(ManagerStartMatchCommand), advance(ManagerAdvanceMatchCommand), date(ManagerAdvanceDateCommand)
    case plateAppearance(ManagerAdvanceMatchCommand)
    case changePitcher(ManagerChangePitcherCommand)
    case setTactics(ManagerSetTacticsCommand)
    case changeBatter(ManagerChangeBatterCommand)
    var id: UUID {
        switch self { case .start(let value): value.id; case .advance(let value), .plateAppearance(let value): value.id; case .date(let value): value.id; case .changePitcher(let value): value.id; case .setTactics(let value): value.id; case .changeBatter(let value): value.id }
    }
    var expectedRevision: Int {
        switch self { case .start(let value): value.expectedRevision; case .advance(let value), .plateAppearance(let value): value.expectedRevision; case .date(let value): value.expectedRevision; case .changePitcher(let value): value.expectedRevision; case .setTactics(let value): value.expectedRevision; case .changeBatter(let value): value.expectedRevision }
    }
    var expectedGameDate: String {
        switch self { case .start(let value): value.expectedGameDate; case .advance(let value), .plateAppearance(let value): value.expectedGameDate; case .date(let value): value.expectedGameDate; case .changePitcher(let value): value.expectedGameDate; case .setTactics(let value): value.expectedGameDate; case .changeBatter(let value): value.expectedGameDate }
    }
}

struct ManagerPlayReceipt: Codable, Equatable {
    let command: ManagerPlayCommand
    let resultRevision: Int
    let resultingGameDate: String
    let resultEventCount: Int?
    let closedDates: [String]
    let closedFixtureIDs: [UUID]
    var approvedFuturePayrollLimit: ManagerFuturePayrollLimit? = nil
    var id: UUID { command.id }
}

/// An approved annual ceiling, not available cash, projected payroll or a reservation.
struct ManagerFuturePayrollLimit: Codable, Equatable {
    struct Club: Codable, Equatable {
        let teamID: String
        let limitWon: Int
    }

    let year: Int
    let clubs: [Club]

    static func fromRoundCompletion(in world: ManagerWorld, command: ManagerPlayCommand,
                                    resultRevision: Int) -> Self? {
        guard world.leagueID == "domestic-first", world.seasonYear == 2027 else { return nil }
        let advance: ManagerAdvanceMatchCommand
        switch command {
        case .advance(let value), .plateAppearance(let value): advance = value
        default: return nil
        }
        guard let own = world.play?.match(fixtureID: advance.fixtureID),
              own.game.fixture.round == 15, own.game.fixture.includes(world.controlledClubID),
              own.game.fixture.date == advance.expectedGameDate, own.completedRevision == resultRevision,
              let accounts = world.finances?.accounts, accounts.map(\.teamID) == world.rules.teamIDs,
              accounts.count == 10, accounts.allSatisfy({ $0.payrollLimit > 0 }) else { return nil }
        let scheduled = world.fixtures.filter { $0.round == 15 && $0.date == own.game.fixture.date }
        let completed = world.play?.matches.filter {
            $0.game.fixture.round == 15 && $0.game.fixture.date == own.game.fixture.date
                && $0.game.complete && $0.completedRevision == resultRevision
        } ?? []
        guard scheduled.count == 5, completed.count == 5,
              Set(scheduled.map(\.id)) == Set(completed.map(\.game.fixture.id)) else { return nil }
        return Self(year: 2028, clubs: accounts.map { Club(teamID: $0.teamID, limitWon: $0.payrollLimit) })
    }
}

struct ManagerPlayedMatch: Codable, Equatable {
    var game: ManagerMatchGame
    let startCommand: ManagerStartMatchCommand?
    let confirmation: ManagerConfirmLineupCommand?
    let startedRevision: Int
    var completedRevision: Int?
    /// Actual starters used by this immutable pair of five-person rotations.
    let rotationBefore: [String: UUID]
    var rotationAfter: [String: UUID]
    var clubAIDecisions: [ManagerClubAILineupDecision]? = nil

    func followingStarters() throws -> [String: UUID] {
        var result: [String: UUID] = [:]
        for team in [game.home, game.away] {
            guard let index = team.lineup.rotation.firstIndex(of: team.starterID), team.lineup.rotation.count == 5 else {
                throw ManagerWorldError.invalidFile
            }
            result[team.teamID] = team.lineup.rotation[(index + 1) % 5]
        }
        return result
    }
}

struct ManagerSeasonPlay: Codable, Equatable {
    var version = 1
    let adoptedAt: String
    var matches: [ManagerPlayedMatch] = []
    var receipts: [ManagerPlayReceipt] = []
    var nextStarters: [String: UUID] = [:]

    var activeMatch: ManagerPlayedMatch? { matches.first { !$0.game.complete } }
    func match(fixtureID: UUID) -> ManagerPlayedMatch? { matches.first { $0.game.fixture.id == fixtureID } }
    func completedFixtureIDs(asOfRevision revision: Int = Int.max) -> Set<UUID> {
        Set(matches.filter { $0.completedRevision.map { $0 <= revision } == true }.map { $0.game.fixture.id })
    }
    func nextRotationStarter(in lineup: ManagerLineup, teamID: String) -> UUID? {
        if let next = nextStarters[teamID], lineup.rotation.contains(next) { return next }
        return lineup.rotation.first
    }

    @MainActor static func seed(world: ManagerWorld, fixture: ManagerWorldFixture) -> UInt64 {
        ManagerWorldGeneration.key("manager-match-v1/\(world.seed)/\(fixture.id.uuidString)")
    }

    @MainActor func validate(in world: ManagerWorld, reusing completedGames: ManagerValidatedCompletedGames? = nil) throws {
        func require(_ value: Bool) throws { if !value { throw ManagerWorldError.invalidFile } }
        let adopted = try GameDate(adoptedAt), current = try GameDate(world.gameDate)
        try require(version == 1 && adopted >= GameDate(world.seasonStartDate) && adopted <= current)
        try require(!receipts.isEmpty && Set(receipts.map(\.id)).count == receipts.count)
        let approvals = receipts.filter { $0.approvedFuturePayrollLimit != nil }
        try require(approvals.count <= 1)
        if let receipt = approvals.first {
            try require(receipt.approvedFuturePayrollLimit == ManagerFuturePayrollLimit.fromRoundCompletion(
                in: world, command: receipt.command, resultRevision: receipt.resultRevision))
        }
        try require(Set(matches.map { $0.game.fixture.id }).count == matches.count)
        let prepIDs = world.preparation?.commandIDs ?? []
        try require(Set(receipts.map(\.id)).isDisjoint(with: Set(prepIDs)))
        try require(Set(receipts.map(\.id)).isDisjoint(with: Set(world.training?.receipts.map(\.id) ?? [])))
        try require(matches.filter { !$0.game.complete }.count <= 1)
        var expectedCursors: [String: UUID] = [:]
        for match in matches.sorted(by: { ($0.completedRevision ?? Int.max) < ($1.completedRevision ?? Int.max) }) {
            let game = match.game
            // World/date/roster/receipt/rotation checks below still run for every game.
            if completedGames?.contains(game) != true { try game.validate() }
            try require(world.fixtures.contains(game.fixture) && game.fixture.date >= adoptedAt && game.fixture.date <= world.gameDate)
            try require(game.rules.maximumInnings == 9 && game.seed == Self.seed(world: world, fixture: game.fixture))
            let fatigueVersion = world.training.flatMap { match.startedRevision > $0.adoptedRevision ? 1 : nil }
            try require(game.rules.battingFatigueVersion == fatigueVersion)
            if let pitching = game.pitching {
                try require(pitching.managedTeamID == (game.fixture.includes(world.controlledClubID) ? world.controlledClubID : nil))
                try require(pitching.changes.filter { $0.source == .ai }.allSatisfy { $0.eventCount < game.events.count })
            }
            if let tactics = game.tactics {
                try require(tactics.managedTeamID == (game.fixture.includes(world.controlledClubID) ? world.controlledClubID : nil))
                if let plan = tactics.openingPlan {
                    guard let start = match.startCommand else { throw ManagerWorldError.invalidFile }
                    let saved = world.preparation?.effectiveTactics(game.fixture.id, asOf: start.expectedRevision)
                    try require(plan == (saved?.plan ?? .balanced) && tactics.openingSetupID == saved?.id)
                }
            }
            if let battingChanges = game.battingChanges {
                try require(battingChanges.managedTeamID == (game.fixture.includes(world.controlledClubID) ? world.controlledClubID : nil))
            }
            try game.home.validateRoster(in: world, historical: match.completedRevision != nil, startedRevision: match.startedRevision)
            try game.away.validateRoster(in: world, historical: match.completedRevision != nil, startedRevision: match.startedRevision)
            try game.home.validateBattingSideSnapshot(in: world, startedRevision: match.startedRevision)
            try game.away.validateBattingSideSnapshot(in: world, startedRevision: match.startedRevision)
            try require(match.startedRevision >= 1 && match.startedRevision <= world.revision)
            try require(match.rotationBefore == [game.home.teamID: game.home.starterID, game.away.teamID: game.away.starterID])
            if let completed = match.completedRevision {
                try require(game.complete && completed >= match.startedRevision && completed <= world.revision)
                try require(match.rotationAfter == match.followingStarters())
                for (team, next) in match.rotationAfter { expectedCursors[team] = next }
            } else {
                try require(!game.complete && match.rotationAfter.isEmpty && game.fixture.includes(world.controlledClubID))
                try require(game.fixture.date == world.gameDate)
            }
            if game.fixture.includes(world.controlledClubID) {
                guard let command = match.startCommand, let confirmation = match.confirmation else { throw ManagerWorldError.invalidFile }
                let own = game.home.teamID == world.controlledClubID ? game.home : game.away
                try require(command.fixtureID == game.fixture.id && command.expectedGameDate == game.fixture.date)
                try require(command.expectedRevision >= 0 && command.expectedRevision < Int.max && command.expectedRevision + 1 == match.startedRevision)
                try require(command.confirmationID == confirmation.id && confirmation.fixtureID == game.fixture.id)
                try require(confirmation.expectedRevision >= 0 && confirmation.expectedRevision < command.expectedRevision)
                try require(confirmation.expectedGameDate <= command.expectedGameDate && confirmation.lineup == own.lineup && confirmation.starterID == own.starterID)
                try require(world.preparation?.confirmations.contains(confirmation) == true)
                if let completed = match.completedRevision { try require(completed > match.startedRevision) }
            } else {
                try require(match.startCommand == nil && match.confirmation == nil && match.completedRevision == match.startedRevision)
            }
            let ai = world.training?.clubAI.flatMap { match.startedRevision > $0.adoptedRevision ? $0 : nil }
            var decisions: [ManagerClubAILineupDecision] = []
            for team in [game.home, game.away] where team.teamID != world.controlledClubID {
                let prior = matches.filter { other in
                    other.completedRevision.map { $0 < match.startedRevision } == true
                        && (other.game.home.teamID == team.teamID || other.game.away.teamID == team.teamID)
                }.max { ($0.completedRevision ?? 0) < ($1.completedRevision ?? 0) }
                let cursor = prior?.rotationAfter[team.teamID]
                if let ai {
                    guard let rotation = ai.rotations[team.teamID] else { throw ManagerWorldError.invalidFile }
                    let selected = try ManagerClubAIRules.select(roster: team.players, teamID: team.teamID,
                        rotation: rotation, scheduledStarterID: cursor, settings: ai.settings, flexible: team.registrationVersion == 1)
                    try require(team.lineup == selected.lineup && team.starterID == selected.starterID)
                    decisions.append(selected.decision)
                } else {
                    let proposed = ManagerLineupRules.suggest(roster: team.players)
                    let starter = cursor.flatMap { proposed.rotation.contains($0) ? $0 : nil } ?? proposed.rotation.first
                    try require(team.lineup == proposed && team.starterID == starter)
                }
            }
            try require(match.clubAIDecisions == (ai == nil ? nil : decisions.sorted { $0.teamID < $1.teamID }))
        }
        try require(nextStarters == expectedCursors)
        let completed = matches.filter { $0.completedRevision != nil }
        for date in Set(completed.map { $0.game.fixture.date }) {
            let batch = completed.filter { $0.game.fixture.date == date }
            let fixtures = world.fixtures.filter { $0.date == date }
            try require(fixtures.count == 5 && batch.count == 5 && Set(batch.map { $0.game.fixture.id }) == Set(fixtures.map(\.id)))
            try require(Set(batch.compactMap(\.completedRevision)).count == 1)
            try require(Set(batch.flatMap { [$0.game.home.teamID, $0.game.away.teamID] }).count == 10)
        }
        var previousRevision = 0, expectedDate = adoptedAt
        var progress: [UUID: Int] = [:]
        var substitutionCounts: [UUID: Int] = [:]
        var started = Set<UUID>()
        for receipt in receipts {
            let command = receipt.command
            try require(command.expectedRevision >= previousRevision && command.expectedRevision < Int.max)
            try require(receipt.resultRevision == command.expectedRevision + 1 && receipt.resultRevision <= world.revision)
            try require(command.expectedGameDate == expectedDate)
            switch command {
            case .start(let value):
                guard let match = match(fixtureID: value.fixtureID) else { throw ManagerWorldError.invalidFile }
                try require(started.insert(value.fixtureID).inserted && match.startCommand == value && match.startedRevision == receipt.resultRevision)
                try require(receipt.resultingGameDate == expectedDate && receipt.resultEventCount == nil)
                try require(receipt.closedDates.isEmpty && receipt.closedFixtureIDs.isEmpty)
                let priorCompletions = completedFixtureIDs(asOfRevision: value.expectedRevision)
                try require(world.controlledFixtures.first { $0.date >= expectedDate && !priorCompletions.contains($0.id) }?.id == value.fixtureID)
                try require(!matches.contains { $0.startedRevision <= value.expectedRevision && ($0.completedRevision ?? Int.max) > value.expectedRevision })
                progress[value.fixtureID] = 0
            case .advance(let value):
                guard let match = match(fixtureID: value.fixtureID), started.contains(value.fixtureID),
                      let count = progress[value.fixtureID], count == value.expectedEventCount,
                      match.game.events.indices.contains(count) else { throw ManagerWorldError.invalidFile }
                let half = match.game.events[count].half
                let end = match.game.events.indices.first { $0 > count && match.game.events[$0].half != half } ?? match.game.events.count
                try require(receipt.resultEventCount == end && receipt.resultingGameDate == expectedDate)
                try require(receipt.closedDates.isEmpty && receipt.closedFixtureIDs.isEmpty)
                try require(match.game.fixture.date == expectedDate && match.startedRevision <= value.expectedRevision)
                if end == match.game.events.count {
                    try require(match.game.complete || match.game.half != half)
                    if match.game.complete { try require(match.completedRevision == receipt.resultRevision) }
                }
                progress[value.fixtureID] = end
            case .plateAppearance(let value):
                guard let match = match(fixtureID: value.fixtureID), started.contains(value.fixtureID),
                      let count = progress[value.fixtureID], count == value.expectedEventCount,
                      match.game.events.indices.contains(count), match.game.events[count].presentation != nil else {
                    throw ManagerWorldError.invalidFile
                }
                let end = count + 1
                try require(receipt.resultEventCount == end && receipt.resultingGameDate == expectedDate)
                try require(receipt.closedDates.isEmpty && receipt.closedFixtureIDs.isEmpty)
                try require(match.game.fixture.date == expectedDate && match.startedRevision <= value.expectedRevision)
                try require(match.completedRevision.map { value.expectedRevision < $0 } ?? true)
                if end == match.game.events.count, match.game.complete {
                    try require(match.completedRevision == receipt.resultRevision)
                }
                progress[value.fixtureID] = end
            case .changePitcher(let value):
                guard let match = match(fixtureID: value.fixtureID), started.contains(value.fixtureID),
                      let count = progress[value.fixtureID], count == value.expectedEventCount,
                      let pitching = match.game.pitching else { throw ManagerWorldError.invalidFile }
                try require(match.game.fixture.date == expectedDate && match.startedRevision <= value.expectedRevision)
                try require(match.completedRevision.map { value.expectedRevision < $0 } ?? true)
                try require(receipt.resultingGameDate == expectedDate && receipt.resultEventCount == count)
                try require(receipt.closedDates.isEmpty && receipt.closedFixtureIDs.isEmpty)
                try require(pitching.changes.filter {
                    $0.source == .manual && $0.eventCount == count && $0.teamID == world.controlledClubID
                        && $0.outgoingID == value.outgoingPitcherID && $0.incomingID == value.incomingPitcherID
                }.count == 1)
            case .setTactics(let value):
                guard let match = match(fixtureID: value.fixtureID), started.contains(value.fixtureID),
                      let count = progress[value.fixtureID], count == value.expectedEventCount,
                      let tactics = match.game.tactics, tactics.managedTeamID == world.controlledClubID else {
                    throw ManagerWorldError.invalidFile
                }
                try require(match.game.fixture.date == expectedDate && match.startedRevision <= value.expectedRevision)
                try require(match.completedRevision.map { value.expectedRevision < $0 } ?? true)
                try require(receipt.resultingGameDate == expectedDate && receipt.resultEventCount == count)
                try require(receipt.closedDates.isEmpty && receipt.closedFixtureIDs.isEmpty)
                if let count = value.battingChangesCount { try require(count == substitutionCounts[value.fixtureID, default: 0]) }
                try require(tactics.changes.filter {
                    $0.commandID == value.id && $0.eventCount == count
                        && $0 == value.instruction
                }.count == 1)
            case .changeBatter(let value):
                guard let match = match(fixtureID: value.fixtureID), started.contains(value.fixtureID),
                      let count = progress[value.fixtureID], count == value.expectedEventCount,
                      let changes = match.game.battingChanges, changes.managedTeamID == world.controlledClubID else {
                    throw ManagerWorldError.invalidFile
                }
                try require(match.game.fixture.date == expectedDate && match.startedRevision <= value.expectedRevision)
                try require(match.completedRevision.map { value.expectedRevision < $0 } ?? true)
                try require(receipt.resultingGameDate == expectedDate && receipt.resultEventCount == count)
                try require(receipt.closedDates.isEmpty && receipt.closedFixtureIDs.isEmpty)
                try require(changes.changes.filter {
                    $0.commandID == value.id && $0.eventCount == count && $0.orderIndex == value.expectedOrderIndex
                        && $0.outgoingID == value.outgoingBatterID && $0.incomingID == value.incomingBatterID && $0.target == value.target
                }.count == 1)
                substitutionCounts[value.fixtureID, default: 0] += 1
            case .date(let value):
                let plan = try datePlan(in: world, kind: value.kind, from: value.expectedGameDate, revision: value.expectedRevision)
                try require(receipt.resultingGameDate == plan.target && receipt.closedDates == plan.dates && receipt.closedFixtureIDs == plan.fixtures)
                try require(receipt.resultEventCount == nil)
            }
            previousRevision = receipt.resultRevision; expectedDate = receipt.resultingGameDate
        }
        try require(expectedDate == world.gameDate)
        for match in matches where match.game.fixture.includes(world.controlledClubID) {
            try require(started.contains(match.game.fixture.id) && progress[match.game.fixture.id] == match.game.events.count)
            let changes = match.game.pitching?.changes.filter { $0.source == .manual } ?? []
            let commands: [ManagerChangePitcherCommand] = receipts.compactMap {
                if case .changePitcher(let value) = $0.command, value.fixtureID == match.game.fixture.id { return value }
                return nil
            }
            try require(changes.count == commands.count)
            for (change, command) in zip(changes, commands) {
                try require(change.eventCount == command.expectedEventCount && change.teamID == world.controlledClubID
                    && change.outgoingID == command.outgoingPitcherID && change.incomingID == command.incomingPitcherID)
            }
        }
        for match in matches where match.game.fixture.includes(world.controlledClubID) {
            let instructions = match.game.tactics?.changes ?? []
            let commands: [ManagerSetTacticsCommand] = receipts.compactMap {
                if case .setTactics(let value) = $0.command, value.fixtureID == match.game.fixture.id { return value }
                return nil
            }
            try require(instructions.count == commands.count)
            for (instruction, command) in zip(instructions, commands) {
                try require(instruction == command.instruction)
            }
        }
        for match in matches where match.game.fixture.includes(world.controlledClubID) {
            let changes = match.game.battingChanges?.changes ?? []
            let commands: [ManagerChangeBatterCommand] = receipts.compactMap {
                if case .changeBatter(let value) = $0.command, value.fixtureID == match.game.fixture.id { return value }
                return nil
            }
            try require(changes.count == commands.count)
            for (change, command) in zip(changes, commands) {
                try require(change.commandID == command.id && change.eventCount == command.expectedEventCount
                    && change.orderIndex == command.expectedOrderIndex && change.outgoingID == command.outgoingBatterID
                    && change.incomingID == command.incomingBatterID && change.teamID == world.controlledClubID
                    && change.target == command.target)
            }
        }
        for match in matches where !match.game.fixture.includes(world.controlledClubID) {
            try require(matches.contains { $0.game.fixture.includes(world.controlledClubID) && $0.game.fixture.date == match.game.fixture.date
                && $0.completedRevision == match.completedRevision })
        }
    }

    @MainActor func datePlan(in world: ManagerWorld, kind: ManagerAdvanceDateKind, from date: String,
                             revision: Int) throws -> (target: String, dates: [String], fixtures: [UUID]) {
        let current = try GameDate(date)
        let completed = completedFixtureIDs(asOfRevision: revision)
        guard !matches.contains(where: { $0.startedRevision <= revision && ($0.completedRevision ?? Int.max) > revision }),
              !world.controlledFixtures.contains(where: { $0.date == date && !completed.contains($0.id) }) else {
            throw ManagerPlayError.dateBlocked
        }
        guard let finalDate = world.fixtures.map(\.date).max() else { throw ManagerWorldError.invalidFile }
        let limit = try GameDate(finalDate).adding(days: 1)
        let target: GameDate
        switch kind {
        case .oneDay: target = current.adding(days: 1)
        case .nextGameDate:
            guard let next = world.controlledFixtures.first(where: { $0.date > date && !completed.contains($0.id) }) else {
                throw ManagerPlayError.seasonComplete
            }
            target = try GameDate(next.date)
        }
        guard target > current, target <= limit, target.year == world.seasonYear else { throw ManagerPlayError.seasonComplete }
        let closing = world.fixtures.filter { $0.date >= date && $0.date < target.description }
        guard closing.allSatisfy({ completed.contains($0.id) }) else { throw ManagerPlayError.dateBlocked }
        for fixtureDate in Set(closing.map(\.date)) {
            guard closing.filter({ $0.date == fixtureDate }).count == 5 else { throw ManagerWorldError.invalidFile }
        }
        var dates: [String] = [], value = current
        while value < target { dates.append(value.description); value = value.adding(days: 1) }
        return (target.description, dates, closing.map(\.id))
    }
}

extension ManagerWorld {
    func nextRotationStarter(in lineup: ManagerLineup, teamID: String) -> UUID? {
        play?.nextRotationStarter(in: lineup, teamID: teamID) ?? lineup.rotation.first
    }
    @MainActor func advanceDateTarget(kind: ManagerAdvanceDateKind) throws -> String {
        try (play ?? ManagerSeasonPlay(adoptedAt: gameDate)).datePlan(in: self, kind: kind, from: gameDate, revision: revision).target
    }
}

enum ManagerPlayError: LocalizedError {
    case invalidTransition, missingConfirmation, dateBlocked, seasonComplete
    var errorDescription: String? {
        switch self {
        case .invalidTransition: "현재 경기 진행 상태가 달라졌습니다. 다시 불러온 뒤 확인해 주세요."
        case .missingConfirmation: "오늘 경기의 편성과 선발을 명시적으로 확정한 뒤 시작해 주세요."
        case .dateBlocked: "진행 중이거나 완료하지 않은 오늘 경기가 있습니다. 날짜는 변경하지 않았습니다."
        case .seasonComplete: "이번 시즌의 마지막 경기와 다음 날까지입니다. 다음 시즌 진행은 아직 준비 중입니다."
        }
    }
}
