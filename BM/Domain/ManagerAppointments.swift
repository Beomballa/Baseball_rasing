import Foundation

struct ManagerJobOffer: Codable, Equatable, Identifiable {
    let id: UUID
    let fromClubID: String
    let clubID: String
    let openingYear: Int
    let clubRank: Int
    let managerRankRequired: Int
    let invited: Bool
}

enum ManagerJobAction: Codable, Equatable {
    case apply(String)
    case agree(UUID)
}

struct ManagerJobCommand: Codable, Equatable, Identifiable {
    let id: UUID
    let revision: Int
    let date: String
    let action: ManagerJobAction
}

struct ManagerJobReceipt: Codable, Equatable, Identifiable {
    let command: ManagerJobCommand
    let offer: ManagerJobOffer
    let successful: Bool
    var id: UUID { command.id }
}

struct ManagerAppointment: Codable, Equatable, Identifiable {
    let agreement: ManagerJobReceipt
    let appointmentDate: String
    let openingCommand: ManagerSeasonOpeningCommand
    var id: UUID { agreement.id }
    var clubID: String { agreement.offer.clubID }
}

struct ManagerJobMarket: Codable, Equatable {
    var receipts: [ManagerJobReceipt] = []

    var agreement: ManagerJobReceipt? {
        receipts.last.flatMap { receipt in
            if case .agree = receipt.command.action { return receipt }
            return nil
        }
    }

    func application(for club: String) -> ManagerJobReceipt? {
        receipts.first {
            if case let .apply(id) = $0.command.action { return id == club }
            return false
        }
    }
}

enum ManagerJobError: LocalizedError, Equatable {
    case unavailable, stale, duplicate, hasAgreement
    var errorDescription: String? {
        switch self {
        case .unavailable: "시즌 공식 마감 후 다음 시즌 개막을 지원할 때 이용할 수 있습니다."
        case .stale: "제의나 구단 운영 자료가 달라졌습니다. 다시 확인해 주세요."
        case .duplicate: "이 구단에는 이미 지원했습니다."
        case .hasAgreement: "부임 합의가 저장됐습니다. 다음 시즌 개막 전까지 현재 구단을 운영합니다."
        }
    }
}

@MainActor enum ManagerJobRules {
    static func isOpen(in world: ManagerWorld) -> Bool {
        world.canOpenNextSeason && ManagerTransferRules.openOffers(in: world).isEmpty
    }

    /// Offers and vacancies use official results, not a newly rolled scenario or the player's career.
    static func opportunities(in world: ManagerWorld) -> [ManagerJobOffer] {
        guard isOpen(in: world) else { return [] }
        let ranked = standings(in: world)
        guard let index = ranked.firstIndex(of: world.controlledClubID) else { return [] }
        let ownerRank = index + 1
        let eligible = ranked.enumerated().suffix(4).filter { item in
            item.element != world.controlledClubID &&
                ManagerTransferRules.legal(world.roster(item.element)) &&
                world.finances?.account(for: item.element) != nil
        }
        let inviter = eligible.first { $0.offset + 1 > ownerRank }?.element
        return eligible.map { rankedClub in
            let club = rankedClub.element, rank = rankedClub.offset + 1
            return .init(id: ManagerWorldGeneration.identity("manager-appointment-v1/\(world.seed)/\(world.seasonYear)/\(club)"),
                fromClubID: world.controlledClubID, clubID: club, openingYear: world.seasonYear + 1,
                clubRank: rank, managerRankRequired: min(10, rank + 1), invited: inviter == club)
        }
    }

    private static func standings(in world: ManagerWorld) -> [String] {
        guard let play = world.play else { return [] }
        var results = Dictionary(uniqueKeysWithValues: world.rules.teamIDs.map { ($0, (points: 0, runs: 0)) })
        for match in play.matches {
            let game = match.game
            let home = game.fixture.homeID, away = game.fixture.awayID
            let diff = game.homeScore - game.awayScore
            results[home]?.runs += diff; results[away]?.runs -= diff
            results[home]?.points += diff == 0 ? 1 : diff > 0 ? 2 : 0
            results[away]?.points += diff == 0 ? 1 : diff < 0 ? 2 : 0
        }
        return results.keys.sorted { a, b in
            let lhs = results[a]!, rhs = results[b]!
            if lhs.points != rhs.points { return lhs.points > rhs.points }
            if lhs.runs != rhs.runs { return lhs.runs > rhs.runs }
            return a < b
        }
    }

    private static func finalRank(in world: ManagerWorld) -> Int? {
        standings(in: world).firstIndex(of: world.controlledClubID).map { $0 + 1 }
    }

    static func commandIDs(in world: ManagerWorld) -> Set<UUID> {
        var ids = Set(world.play?.receipts.map(\.id) ?? [])
        ids.formUnion(world.preparation?.commandIDs ?? [])
        ids.formUnion(world.training?.receipts.map(\.id) ?? [])
        ids.formUnion(world.market?.receipts.map(\.id) ?? [])
        ids.formUnion(world.coachStaff?.changes.map(\.id) ?? [])
        ids.formUnion(world.coachStaff?.presetCommands?.map(\.id) ?? [])
        ids.formUnion(world.appointments?.map(\.id) ?? [])
        if let command = world.seasonRollover?.command { ids.insert(command.id) }
        return ids
    }

    static func apply(_ command: ManagerJobCommand, to world: ManagerWorld) throws -> ManagerWorld {
        var state = world.jobs ?? ManagerJobMarket()
        if let prior = state.receipts.first(where: { $0.id == command.id }) {
            guard prior.command == command else { throw ManagerJobError.stale }
            return world
        }
        guard command.revision == world.revision, (0..<Int.max).contains(command.revision),
              command.date == world.gameDate, !commandIDs(in: world).contains(command.id) else { throw ManagerJobError.stale }
        guard isOpen(in: world) else { throw ManagerJobError.unavailable }
        guard state.agreement == nil else { throw ManagerJobError.hasAgreement }
        state.receipts.append(try result(command, in: world, after: state))
        var next = world
        next.jobs = state
        next.revision += 1
        return next
    }

    private static func result(_ command: ManagerJobCommand, in world: ManagerWorld,
                               after state: ManagerJobMarket) throws -> ManagerJobReceipt {
        let options = opportunities(in: world)
        switch command.action {
        case let .apply(club):
            guard let offer = options.first(where: { $0.clubID == club && !$0.invited }),
                  let rank = finalRank(in: world) else { throw ManagerJobError.stale }
            guard state.application(for: club) == nil else { throw ManagerJobError.duplicate }
            return .init(command: command, offer: offer, successful: rank <= offer.managerRankRequired)
        case let .agree(id):
            guard let offer = options.first(where: { $0.id == id }),
                  offer.invited || state.application(for: offer.clubID)?.successful == true else { throw ManagerJobError.stale }
            return .init(command: command, offer: offer, successful: true)
        }
    }

    static func validate(_ world: ManagerWorld) throws {
        guard let state = world.jobs else { return }
        guard !state.receipts.isEmpty, isOpen(in: world),
              let completed = world.play?.receipts.last?.resultRevision else { throw ManagerWorldError.invalidFile }
        var replay = ManagerJobMarket()
        var previous = completed - 1, ids = commandIDs(in: world)
        for receipt in state.receipts {
            let command = receipt.command
            guard ids.insert(command.id).inserted, command.revision >= completed, command.revision > previous,
                  command.revision < world.revision, command.date == world.gameDate, replay.agreement == nil,
                  try result(command, in: world, after: replay) == receipt else { throw ManagerWorldError.invalidFile }
            previous = command.revision
            replay.receipts.append(receipt)
        }
    }
}

@MainActor extension ManagerWorldStore {
    func manageJob(_ command: ManagerJobCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        let next = try ManagerJobRules.apply(command, to: current)
        if next.revision != current.revision { try commit(next, for: career, expectedRevision: current.revision) }
        return next
    }
}
